use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

struct ModeSpec {
    id: &'static str,
    xml_profile: &'static str,
    extra_flags: &'static [&'static str],
    headphone_virtualizer: bool,
}

const SPEAKER_MODES: &[ModeSpec] = &[
    ModeSpec {
        id: "dynamic",
        xml_profile: "dynamic",
        extra_flags: &["--enable", "virtual-bass"],
        headphone_virtualizer: false,
    },
    ModeSpec {
        id: "movie",
        xml_profile: "movie",
        extra_flags: &["--enable", "virtual-bass", "--enable", "autogain"],
        headphone_virtualizer: false,
    },
    ModeSpec {
        id: "music",
        xml_profile: "music",
        extra_flags: &["--enable", "virtual-bass"],
        headphone_virtualizer: false,
    },
    ModeSpec {
        id: "game",
        xml_profile: "game",
        extra_flags: &["--enable", "virtual-bass", "--enable", "autogain"],
        headphone_virtualizer: false,
    },
    ModeSpec {
        id: "voice",
        xml_profile: "voice",
        extra_flags: &["--enable", "dialog"],
        headphone_virtualizer: false,
    },
];

const HEADPHONE_MODES: &[ModeSpec] = &[
    ModeSpec {
        id: "dynamic",
        xml_profile: "dynamic",
        extra_flags: &["--enable", "autogain"],
        headphone_virtualizer: false,
    },
    ModeSpec {
        id: "movie",
        xml_profile: "movie",
        extra_flags: &["--enable", "autogain"],
        headphone_virtualizer: true,
    },
    ModeSpec {
        id: "music",
        xml_profile: "music",
        extra_flags: &["--enable", "autogain"],
        headphone_virtualizer: false,
    },
    ModeSpec {
        id: "game",
        xml_profile: "game",
        extra_flags: &["--enable", "autogain"],
        headphone_virtualizer: true,
    },
    ModeSpec {
        id: "voice",
        xml_profile: "voice",
        extra_flags: &["--enable", "dialog"],
        headphone_virtualizer: false,
    },
];

fn json_escape(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn extract_filter_graph(spa_json: &str) -> Result<String, String> {
    let marker = "\"filter.graph\"";
    let key_pos = spa_json
        .find(marker)
        .ok_or_else(|| "missing filter.graph key in spa-json-dump output".to_string())?;
    let after_key = &spa_json[key_pos + marker.len()..];
    let brace_offset = after_key
        .find('{')
        .ok_or_else(|| "missing opening brace for filter.graph".to_string())?;
    let slice = &after_key[brace_offset..];

    let mut depth = 0usize;
    let mut in_string = false;
    let mut escaped = false;
    let mut compact = String::with_capacity(slice.len());

    for ch in slice.chars() {
        if in_string {
            compact.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                in_string = false;
            }
            continue;
        }

        if ch.is_ascii_whitespace() {
            continue;
        }
        compact.push(ch);
        match ch {
            '"' => in_string = true,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if depth == 0 {
                    return Ok(compact);
                }
            }
            _ => {}
        }
    }

    Err("unterminated filter.graph JSON object".to_string())
}

// Multiply `g_in` inside `"name":"limiter"` before the ALR peak limiter so
// overdrive (+25% / +50%) stays peak-protected at -1 dBFS with zero DAC clipping.
fn scale_limiter_gin(compact_graph: &str, gain_db: f64) -> Result<String, String> {
    if gain_db.abs() < f64::EPSILON {
        return Ok(compact_graph.to_string());
    }
    let limiter_pos = compact_graph
        .find("\"name\":\"limiter\"")
        .ok_or_else(|| "missing limiter node in filter.graph".to_string())?;
    let after_limiter = &compact_graph[limiter_pos..];
    let gin_key = "\"g_in\":";
    let gin_rel = after_limiter
        .find(gin_key)
        .ok_or_else(|| "missing g_in control on limiter node".to_string())?;
    let val_start = limiter_pos + gin_rel + gin_key.len();
    let rest = &compact_graph[val_start..];
    let val_len = rest
        .find(|c: char| matches!(c, ',' | '}'))
        .ok_or_else(|| "malformed g_in number on limiter node".to_string())?;
    let base_gin: f64 = rest[..val_len]
        .trim()
        .parse()
        .map_err(|e| format!("invalid g_in float '{}': {e}", &rest[..val_len]))?;
    let scaled = base_gin * 10_f64.powf(gain_db / 20.0);
    let formatted = format!("{scaled:.9}")
        .trim_end_matches('0')
        .trim_end_matches('.')
        .to_string();

    let mut out = String::with_capacity(compact_graph.len() + 12);
    out.push_str(&compact_graph[..val_start]);
    out.push_str(&formatted);
    out.push_str(&compact_graph[val_start + val_len..]);
    Ok(out)
}

// Re-tune upstream autogain (-20 LUFS) for headphones so loud tracks are not
// attenuated below bypass while quiet audio scales quickly up to -10 LUFS.
fn tune_headphone_loudness(compact_graph: &str) -> Result<String, String> {
    let mut patched = compact_graph.to_string();
    if let Some(ag_pos) = patched.find("\"name\":\"autogain\"") {
        let rest = &patched[ag_pos..];
        let ctrl_rel = rest
            .find("\"control\":{")
            .ok_or_else(|| "missing autogain control block".to_string())?;
        let ctrl_start = ag_pos + ctrl_rel + "\"control\":{".len();
        let ctrl_end_rel = patched[ctrl_start..]
            .find('}')
            .ok_or_else(|| "malformed autogain control block".to_string())?;
        let replacement = "\"level\":-10,\"silence\":-80,\"weight\":5,\"lkahead\":0,\
\"qamp\":1,\"max_on\":1,\"max_amp\":18,\"tgrow_l\":800,\"tfall_l\":350";
        patched.replace_range(ctrl_start..ctrl_start + ctrl_end_rel, replacement);
    }
    scale_limiter_gin(&patched, 4.0)
}

fn headphone_virtualizer_graph(sofa_path: &Path) -> String {
    let sofa = json_escape(&sofa_path.to_string_lossy());
    format!(
        "{{\"nodes\":[{{\"type\":\"builtin\",\"name\":\"in_l\",\"label\":\"copy\"}},\
{{\"type\":\"builtin\",\"name\":\"in_r\",\"label\":\"copy\"}},\
{{\"type\":\"sofa\",\"name\":\"virt_l\",\"label\":\"spatializer\",\"config\":{{\"filename\":{sofa}}},\"control\":{{\"Azimuth\":30,\"Elevation\":0,\"Radius\":1.4}}}},\
{{\"type\":\"sofa\",\"name\":\"virt_r\",\"label\":\"spatializer\",\"config\":{{\"filename\":{sofa}}},\"control\":{{\"Azimuth\":330,\"Elevation\":0,\"Radius\":1.4}}}},\
{{\"type\":\"builtin\",\"name\":\"mix_l\",\"label\":\"mixer\",\"control\":{{\"Gain 1\":0.62,\"Gain 2\":0.38,\"Gain 3\":0.38}}}},\
{{\"type\":\"builtin\",\"name\":\"mix_r\",\"label\":\"mixer\",\"control\":{{\"Gain 1\":0.62,\"Gain 2\":0.38,\"Gain 3\":0.38}}}}],\
\"links\":[{{\"output\":\"in_l:Out\",\"input\":\"virt_l:In\"}},\
{{\"output\":\"in_r:Out\",\"input\":\"virt_r:In\"}},\
{{\"output\":\"in_l:Out\",\"input\":\"mix_l:In 1\"}},\
{{\"output\":\"virt_l:Out L\",\"input\":\"mix_l:In 2\"}},\
{{\"output\":\"virt_r:Out L\",\"input\":\"mix_l:In 3\"}},\
{{\"output\":\"in_r:Out\",\"input\":\"mix_r:In 1\"}},\
{{\"output\":\"virt_l:Out R\",\"input\":\"mix_r:In 2\"}},\
{{\"output\":\"virt_r:Out R\",\"input\":\"mix_r:In 3\"}}],\
\"inputs\":[\"in_l:In\",\"in_r:In\"],\
\"outputs\":[\"mix_l:Out\",\"mix_r:Out\"]}}"
    )
}

fn find_single_by_ext(dir: &Path, ext: &str) -> Result<PathBuf, String> {
    let mut matches = fs::read_dir(dir)
        .map_err(|e| format!("read_dir {}: {e}", dir.display()))?
        .filter_map(|entry| entry.ok().map(|e| e.path()))
        .filter(|p| p.extension().and_then(|s| s.to_str()) == Some(ext))
        .collect::<Vec<_>>();
    matches.sort();
    if matches.len() != 1 {
        return Err(format!(
            "expected 1 .{ext} file in {}, found {}",
            dir.display(),
            matches.len()
        ));
    }
    Ok(matches.remove(0))
}

fn generate_mode_graph(
    tool_script: &Path,
    xml_path: &Path,
    endpoint: &str,
    mode: &ModeSpec,
    stage_dir: &Path,
    sofa_path: &Path,
) -> Result<Vec<String>, String> {
    fs::create_dir_all(stage_dir)
        .map_err(|e| format!("create_dir_all {}: {e}", stage_dir.display()))?;

    let status = Command::new("python3")
        .arg(tool_script)
        .args([
            "--endpoint",
            endpoint,
            "--profile",
            mode.xml_profile,
            "--target-sink",
            "",
            "--pipewire-confd-dir",
            &stage_dir.to_string_lossy(),
            "--no-activate",
            "--no-validate",
        ])
        .args(mode.extra_flags)
        .arg(xml_path)
        .status()
        .map_err(|e| format!("failed to run dolby_to_pipewire.py: {e}"))?;

    if !status.success() {
        return Err(format!(
            "dolby_to_pipewire.py exited {status} for {endpoint}/{}",
            mode.id
        ));
    }

    let conf_path = find_single_by_ext(stage_dir, "conf")?;
    let dump = Command::new("spa-json-dump")
        .arg(&conf_path)
        .output()
        .map_err(|e| format!("failed to run spa-json-dump: {e}"))?;

    if !dump.status.success() {
        return Err(format!(
            "spa-json-dump failed on {}: {}",
            conf_path.display(),
            String::from_utf8_lossy(&dump.stderr)
        ));
    }

    let spa_json = String::from_utf8(dump.stdout)
        .map_err(|e| format!("non-utf8 spa-json-dump output: {e}"))?;
    let mut main_graph = extract_filter_graph(&spa_json)?;
    if endpoint == "headphone" {
        main_graph = tune_headphone_loudness(&main_graph)?;
    }

    let mut graphs = vec![main_graph];
    if mode.headphone_virtualizer {
        // PipeWire runs audioconvert.filter-graph slots from highest to lowest,
        // placing this virtualizer before autogain + limiter.
        graphs.push(headphone_virtualizer_graph(sofa_path));
    }
    Ok(graphs)
}

fn format_endpoint_json(entries: &[(String, Vec<String>)]) -> String {
    let mut parts = Vec::with_capacity(entries.len());
    for (mode_id, graphs) in entries {
        let escaped_graphs = graphs
            .iter()
            .map(|g| json_escape(g))
            .collect::<Vec<_>>()
            .join(",");
        parts.push(format!("{}:[{escaped_graphs}]", json_escape(mode_id)));
    }
    format!("{{{}}}", parts.join(","))
}

const OVERDRIVE_TIERS: &[(&str, f64)] = &[("off", 0.0), ("25", 3.5), ("50", 6.0)];

fn expand_overdrive_entries(
    mode_id: &str,
    graphs: Vec<String>,
    out: &mut Vec<(String, Vec<String>)>,
) -> Result<(), String> {
    for &(tier, gain_db) in OVERDRIVE_TIERS {
        let mut tier_graphs = graphs.clone();
        tier_graphs[0] = scale_limiter_gin(&tier_graphs[0], gain_db)?;
        let key = if tier == "off" {
            mode_id.to_string()
        } else {
            format!("{mode_id}:{tier}")
        };
        out.push((key, tier_graphs));
    }
    Ok(())
}

fn main() -> Result<(), String> {
    let args: Vec<PathBuf> = env::args_os().skip(1).map(PathBuf::from).collect();
    if args.len() != 5 {
        return Err(
            "usage: dolby-graphs <repo_dir> <speaker_xml> <headphone_xml> <sofa_path> <out_dir>"
                .to_string(),
        );
    }

    let tool_script = args[0].join("dolby_to_pipewire.py");
    let speaker_xml = &args[1];
    let headphone_xml = &args[2];
    let sofa_path = &args[3];
    let out_dir = &args[4];

    let chains_dir = out_dir.join("chains");
    fs::create_dir_all(&chains_dir)
        .map_err(|e| format!("create_dir_all {}: {e}", chains_dir.display()))?;

    let mut speaker_entries = Vec::with_capacity(SPEAKER_MODES.len() * OVERDRIVE_TIERS.len());
    for mode in SPEAKER_MODES {
        let stage = chains_dir.join(format!("speaker_{}", mode.id));
        let graphs = generate_mode_graph(
            &tool_script,
            speaker_xml,
            "internal_speaker",
            mode,
            &stage,
            sofa_path,
        )?;
        expand_overdrive_entries(mode.id, graphs, &mut speaker_entries)?;
    }

    let mut headphone_entries = Vec::with_capacity(HEADPHONE_MODES.len() * OVERDRIVE_TIERS.len());
    for mode in HEADPHONE_MODES {
        let stage = chains_dir.join(format!("headphone_{}", mode.id));
        let graphs = generate_mode_graph(
            &tool_script,
            headphone_xml,
            "headphone",
            mode,
            &stage,
            sofa_path,
        )?;
        expand_overdrive_entries(mode.id, graphs, &mut headphone_entries)?;
    }

    let conf_dir = out_dir.join("share/wireplumber/wireplumber.conf.d");
    fs::create_dir_all(&conf_dir)
        .map_err(|e| format!("create_dir_all {}: {e}", conf_dir.display()))?;

    let conf_body = format!(
        "doty.audio.speaker = {}\ndoty.audio.headphone = {}\n",
        format_endpoint_json(&speaker_entries),
        format_endpoint_json(&headphone_entries)
    );

    fs::write(conf_dir.join("61-doty-dolby-graphs.conf"), conf_body)
        .map_err(|e| format!("write 61-doty-dolby-graphs.conf: {e}"))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_compact_filter_graph_ignoring_braces_in_strings() {
        let sample = r#"{
          "args": {
            "filter.graph": {
              "nodes": [ { "name": "n{1}", "gain": 1 } ],
              "inputs": [ "n{1}:In" ],
              "outputs": [ "n{1}:Out" ]
            }
          }
        }"#;
        let extracted = extract_filter_graph(sample).unwrap();
        assert_eq!(
            extracted,
            r#"{"nodes":[{"name":"n{1}","gain":1}],"inputs":["n{1}:In"],"outputs":["n{1}:Out"]}"#
        );
    }

    #[test]
    fn builds_valid_headphone_virtualizer_json_stage() {
        let stage = headphone_virtualizer_graph(Path::new("/nix/store/test.sofa"));
        assert!(stage.contains("\"Azimuth\":30"));
        assert!(stage.contains("\"Azimuth\":330"));
        assert!(stage.contains("/nix/store/test.sofa"));
    }

    #[test]
    fn scales_limiter_gin_cleanly() {
        let graph = r#"{"nodes":[{"name":"limiter","control":{"g_in":1,"th":0.891}}]}"#;
        let boosted = scale_limiter_gin(graph, 6.0).unwrap();
        assert!(boosted.contains("\"g_in\":1.995262315"));
        assert!(boosted.contains("\"th\":0.891"));
    }

    #[test]
    fn tunes_headphone_autogain_and_baseline_gain() {
        let graph = r#"{"nodes":[{"name":"autogain","control":{"level":-20,"silence":-50,"weight":5,"lkahead":0,"tgrow_l":5000,"tfall_l":2000}},{"name":"limiter","control":{"g_in":1.584893192,"th":0.89125}}]}"#;
        let tuned = tune_headphone_loudness(graph).unwrap();
        assert!(tuned.contains("\"level\":-10"));
        assert!(tuned.contains("\"qamp\":1"));
        assert!(tuned.contains("\"max_amp\":18"));
        assert!(tuned.contains("\"g_in\":2.511886"));
    }
}
