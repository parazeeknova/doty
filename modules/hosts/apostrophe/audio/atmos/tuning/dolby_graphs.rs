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

#[derive(Clone, Copy, PartialEq, Eq)]
enum FilterKind {
    Peaking,
    LowShelf,
    HighShelf,
    LowPass,
    HighPass,
    Notch,
}

impl FilterKind {
    fn label(self) -> &'static str {
        match self {
            Self::Peaking => "bq_peaking",
            Self::LowShelf => "bq_lowshelf",
            Self::HighShelf => "bq_highshelf",
            Self::LowPass => "bq_lowpass",
            Self::HighPass => "bq_highpass",
            Self::Notch => "bq_notch",
        }
    }
}

struct EqBand {
    kind: FilterKind,
    freq: f64,
    gain: f64,
    q: f64,
}

fn db_to_linear(db: f64) -> String {
    let val = 10_f64.powf(db / 20.0);
    format!("{val:.6}")
        .trim_end_matches('0')
        .trim_end_matches('.')
        .to_string()
}

fn format_float(v: f64) -> String {
    let s = format!("{v:.4}")
        .trim_end_matches('0')
        .trim_end_matches('.')
        .to_string();
    if s == "-0" { "0".to_string() } else { s }
}

fn parse_autoeq_txt(contents: &str) -> Result<(f64, Vec<EqBand>), String> {
    let mut preamp_db = 0.0;
    let mut bands = Vec::new();
    for raw_line in contents.lines() {
        let line = raw_line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        if let Some(rest) = line.strip_prefix("Preamp:") {
            let val = rest.trim().trim_end_matches("dB").trim();
            if let Ok(parsed) = val.parse::<f64>() {
                preamp_db = parsed;
            }
            continue;
        }
        if !line.starts_with("Filter") {
            continue;
        }
        let tokens: Vec<&str> = line.split_whitespace().collect();
        let Some(on_pos) = tokens.iter().position(|&t| t == "ON" || t == "OFF") else {
            continue;
        };
        if tokens[on_pos] != "ON" || on_pos + 1 >= tokens.len() {
            continue;
        }
        let kind = match tokens[on_pos + 1] {
            "PK" | "PEQ" => FilterKind::Peaking,
            "LS" | "LSC" => FilterKind::LowShelf,
            "HS" | "HSC" => FilterKind::HighShelf,
            "LP" | "LPQ" => FilterKind::LowPass,
            "HP" | "HPQ" => FilterKind::HighPass,
            "NO" => FilterKind::Notch,
            _ => continue,
        };
        let mut freq = None;
        let mut gain = 0.0;
        let mut q = 0.7071;
        let mut idx = on_pos + 2;
        while idx + 1 < tokens.len() {
            match tokens[idx] {
                "Fc" => freq = tokens[idx + 1].parse::<f64>().ok(),
                "Gain" => gain = tokens[idx + 1].parse::<f64>().unwrap_or(0.0),
                "Q" => q = tokens[idx + 1].parse::<f64>().unwrap_or(0.7071),
                _ => {}
            }
            idx += 2;
        }
        if let Some(f) = freq
            && f > 0.0
        {
            bands.push(EqBand {
                kind,
                freq: f,
                gain,
                q: q.max(0.05),
            });
        }
    }
    if bands.is_empty() {
        return Err("no enabled AutoEQ filter bands found".to_string());
    }
    Ok((preamp_db, bands))
}

fn build_stereo_peq_graph(preamp_db: f64, bands: &[EqBand]) -> String {
    let mut nodes = Vec::with_capacity((bands.len() + 1) * 2);
    let mut links = Vec::with_capacity(bands.len() * 2);
    let gain_lin = db_to_linear(preamp_db);

    for (ch_idx, ch) in ["l", "r"].iter().enumerate() {
        let in_port = ch_idx + 1;
        let pre_name = format!("pre_{ch}");
        nodes.push(format!(
            "{{\"type\":\"builtin\",\"name\":{},\"label\":\"mixer\",\"control\":{{\"Gain 1\":{gain_lin}}}}}",
            json_escape(&pre_name)
        ));
        let mut prev_out = format!("{pre_name}:Out");
        for (band_idx, band) in bands.iter().enumerate() {
            let bname = format!("eq_{ch}_{band_idx}");
            nodes.push(format!(
                "{{\"type\":\"builtin\",\"name\":{},\"label\":{},\"control\":{{\"Freq\":{},\"Q\":{},\"Gain\":{}}}}}",
                json_escape(&bname),
                json_escape(band.kind.label()),
                format_float(band.freq),
                format_float(band.q),
                format_float(band.gain),
            ));
            links.push(format!(
                "{{\"output\":{},\"input\":{}}}",
                json_escape(&prev_out),
                json_escape(&format!("{bname}:In"))
            ));
            prev_out = format!("{bname}:Out");
        }
        let _ = in_port;
    }

    let out_l = format!("eq_l_{}:Out", bands.len() - 1);
    let out_r = format!("eq_r_{}:Out", bands.len() - 1);
    format!(
        "{{\"nodes\":[{}],\"links\":[{}],\"inputs\":[\"pre_l:In 1\",\"pre_r:In 1\"],\"outputs\":[{},{}]}}",
        nodes.join(","),
        links.join(","),
        json_escape(&out_l),
        json_escape(&out_r),
    )
}

fn build_bluetooth_limiter_graph(gain_db: f64) -> String {
    let g_in = db_to_linear(gain_db);
    format!(
        "{{\"nodes\":[{{\"type\":\"lv2\",\"name\":\"limiter\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/limiter_stereo\",\"control\":{{\"mode\":0,\"g_in\":{g_in},\"g_out\":1,\"th\":0.8912509381,\"lk\":1,\"at\":1,\"rt\":5,\"slink\":100,\"alr\":1,\"alr_at\":10,\"alr_rt\":200,\"knee\":1.995262315,\"smooth\":-5,\"boost\":0}}}}],\"inputs\":[\"limiter:in_l\",\"limiter:in_r\"],\"outputs\":[\"limiter:out_l\",\"limiter:out_r\"]}}"
    )
}

fn build_enhancers_json(auto_eq_path: Option<&Path>) -> Result<String, String> {
    let mut entries: Vec<(String, String)> = vec![
        (
            "crossfeed".to_string(),
            "{\"nodes\":[{\"type\":\"lv2\",\"name\":\"bs2b\",\"plugin\":\"http://bs2b.sourceforge.net/plugins/bs2b\",\"control\":{\"fcut\":700.0,\"feed\":4.5}}],\"inputs\":[\"bs2b:in0\",\"bs2b:in1\"],\"outputs\":[\"bs2b:out0\",\"bs2b:out1\"]}".to_string(),
        ),
        (
            "loudness_contour".to_string(),
            "{\"nodes\":[{\"type\":\"lv2\",\"name\":\"loud\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/loud_comp_stereo\",\"control\":{\"enabled\":1,\"mode\":1,\"std\":4,\"approx\":2,\"volume\":-12.0,\"comp\":0,\"hclip\":0}}],\"inputs\":[\"loud:in_l\",\"loud:in_r\"],\"outputs\":[\"loud:out_l\",\"loud:out_r\"]}".to_string(),
        ),
        (
            "sidetone".to_string(),
            "{\"nodes\":[{\"type\":\"builtin\",\"name\":\"gain\",\"label\":\"mixer\",\"control\":{\"Gain 1\":0.28}}],\"inputs\":[\"gain:In 1\"],\"outputs\":[\"gain:Out\"]}".to_string(),
        ),
        (
            "loudness_night".to_string(),
            "{\"nodes\":[{\"type\":\"lv2\",\"name\":\"night\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/autogain_stereo\",\"control\":{\"enabled\":1,\"level\":-12.0,\"silence\":-72.0,\"weight\":5,\"lkahead\":0,\"qamp\":1,\"max_on\":1,\"max_amp\":14.0,\"tgrow_l\":700.0,\"tfall_l\":300.0}}],\"inputs\":[\"night:in_l\",\"night:in_r\"],\"outputs\":[\"night:out_l\",\"night:out_r\"]}".to_string(),
        ),
        ("bt_off".to_string(), build_bluetooth_limiter_graph(0.0)),
        ("bt_25".to_string(), build_bluetooth_limiter_graph(3.5)),
        ("bt_50".to_string(), build_bluetooth_limiter_graph(6.0)),
        (
            "autoeq_harman".to_string(),
            build_stereo_peq_graph(
                -2.5,
                &[
                    EqBand { kind: FilterKind::LowShelf, freq: 105.0, gain: 2.5, q: 0.71 },
                    EqBand { kind: FilterKind::Peaking, freq: 240.0, gain: -1.5, q: 1.0 },
                    EqBand { kind: FilterKind::Peaking, freq: 3200.0, gain: 1.8, q: 1.4 },
                    EqBand { kind: FilterKind::HighShelf, freq: 10000.0, gain: 1.5, q: 0.71 },
                ],
            ),
        ),
        (
            "autoeq_iem".to_string(),
            build_stereo_peq_graph(
                -3.0,
                &[
                    EqBand { kind: FilterKind::LowShelf, freq: 90.0, gain: 3.5, q: 0.71 },
                    EqBand { kind: FilterKind::Peaking, freq: 200.0, gain: -1.2, q: 1.1 },
                    EqBand { kind: FilterKind::Peaking, freq: 3000.0, gain: -1.8, q: 1.6 },
                    EqBand { kind: FilterKind::HighShelf, freq: 11000.0, gain: 1.5, q: 0.71 },
                ],
            ),
        ),
        (
            "autoeq_clarity".to_string(),
            build_stereo_peq_graph(
                -2.5,
                &[
                    EqBand { kind: FilterKind::LowShelf, freq: 80.0, gain: 1.5, q: 0.71 },
                    EqBand { kind: FilterKind::Peaking, freq: 220.0, gain: -2.2, q: 1.1 },
                    EqBand { kind: FilterKind::Peaking, freq: 2800.0, gain: 2.0, q: 1.3 },
                    EqBand { kind: FilterKind::HighShelf, freq: 8000.0, gain: 2.5, q: 0.71 },
                ],
            ),
        ),
    ];

    if let Some(path) = auto_eq_path {
        let body = fs::read_to_string(path)
            .map_err(|e| format!("failed to read AutoEQ file {}: {e}", path.display()))?;
        let (preamp, bands) = parse_autoeq_txt(&body)?;
        entries.push((
            "autoeq_custom".to_string(),
            build_stereo_peq_graph(preamp, &bands),
        ));
    }

    let parts = entries
        .into_iter()
        .map(|(k, v)| format!("{}:{}", json_escape(&k), json_escape(&v)))
        .collect::<Vec<_>>();
    Ok(format!("{{{}}}", parts.join(",")))
}

fn build_mic_graph(denoise: &str, voice: bool) -> String {
    let mut nodes = vec![
        "{\"type\":\"builtin\",\"name\":\"hpf\",\"label\":\"bq_highpass\",\"control\":{\"Freq\":90.0,\"Q\":0.7071}}".to_string(),
    ];
    let mut io_chain: Vec<(String, String)> = vec![("hpf:In".to_string(), "hpf:Out".to_string())];

    match denoise {
        "deepfilter" => {
            nodes.push(
                "{\"type\":\"ladspa\",\"name\":\"denoise\",\"plugin\":\"libdeep_filter_ladspa\",\"label\":\"deep_filter_mono\",\"control\":{\"Attenuation Limit (dB)\":75.0,\"Post Filter Beta\":0.02}}".to_string(),
            );
            io_chain.push((
                "denoise:Audio In".to_string(),
                "denoise:Audio Out".to_string(),
            ));
        }
        "rnnoise" => {
            nodes.push(
                "{\"type\":\"ladspa\",\"name\":\"denoise\",\"plugin\":\"librnnoise_ladspa\",\"label\":\"noise_suppressor_mono\",\"control\":{\"VAD Threshold (%)\":50.0,\"VAD Grace Period (ms)\":200.0,\"Retroactive VAD Grace (ms)\":50.0}}".to_string(),
            );
            io_chain.push(("denoise:Input".to_string(), "denoise:Output".to_string()));
        }
        _ => {}
    }

    if voice {
        nodes.push(
            "{\"type\":\"lv2\",\"name\":\"gate\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/gate_mono\",\"control\":{\"enabled\":1,\"g_in\":1.0,\"g_out\":1.0,\"gt\":0.007943,\"gr\":0.125893,\"at\":5.0,\"rt\":180.0,\"hold\":40.0}}".to_string(),
        );
        io_chain.push(("gate:in".to_string(), "gate:out".to_string()));

        nodes.push(
            "{\"type\":\"builtin\",\"name\":\"veq_warmth\",\"label\":\"bq_peaking\",\"control\":{\"Freq\":160.0,\"Q\":1.1,\"Gain\":1.5}}".to_string(),
        );
        io_chain.push(("veq_warmth:In".to_string(), "veq_warmth:Out".to_string()));

        nodes.push(
            "{\"type\":\"builtin\",\"name\":\"veq_debox\",\"label\":\"bq_peaking\",\"control\":{\"Freq\":580.0,\"Q\":1.3,\"Gain\":-2.5}}".to_string(),
        );
        io_chain.push(("veq_debox:In".to_string(), "veq_debox:Out".to_string()));

        nodes.push(
            "{\"type\":\"builtin\",\"name\":\"veq_presence\",\"label\":\"bq_peaking\",\"control\":{\"Freq\":2800.0,\"Q\":1.2,\"Gain\":2.0}}".to_string(),
        );
        io_chain.push((
            "veq_presence:In".to_string(),
            "veq_presence:Out".to_string(),
        ));

        nodes.push(
            "{\"type\":\"lv2\",\"name\":\"deess\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/deesser_mono\",\"control\":{\"enabled\":1,\"g_in\":1.0,\"g_out\":1.0,\"xsplit\":2,\"slope\":1,\"split\":2500.0,\"hpf_s\":1,\"hpf_f\":3500.0,\"pk1_on\":1,\"pk1_f\":5800.0,\"pk1_g\":1.584893,\"pk1_q\":2.5,\"thresh\":0.089125,\"att\":3.0,\"rel\":35.0,\"ratio\":4.0,\"knee\":0.50118}}".to_string(),
        );
        io_chain.push(("deess:in".to_string(), "deess:out".to_string()));

        nodes.push(
            "{\"type\":\"lv2\",\"name\":\"comp\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/compressor_mono\",\"control\":{\"enabled\":1,\"cm\":0,\"g_in\":1.0,\"g_out\":1.0,\"al\":0.1,\"cr\":2.5,\"at\":10.0,\"rt\":110.0,\"kn\":0.50118,\"mk\":1.258925}}".to_string(),
        );
        io_chain.push(("comp:in".to_string(), "comp:out".to_string()));

        nodes.push(
            "{\"type\":\"lv2\",\"name\":\"limit\",\"plugin\":\"http://lsp-plug.in/plugins/lv2/limiter_mono\",\"control\":{\"enabled\":1,\"mode\":0,\"g_in\":1.0,\"g_out\":1.0,\"th\":0.841395,\"lk\":2.0,\"at\":2.0,\"rt\":25.0,\"alr\":1,\"alr_at\":10.0,\"alr_rt\":200.0,\"boost\":0}}".to_string(),
        );
        io_chain.push(("limit:in".to_string(), "limit:out".to_string()));
    }

    let mut links = Vec::with_capacity(io_chain.len().saturating_sub(1));
    for pair in io_chain.windows(2) {
        links.push(format!(
            "{{\"output\":{},\"input\":{}}}",
            json_escape(&pair[0].1),
            json_escape(&pair[1].0)
        ));
    }

    let first_in = &io_chain[0].0;
    let last_out = &io_chain[io_chain.len() - 1].1;
    format!(
        "{{\"nodes\":[{}],\"links\":[{}],\"inputs\":[{}],\"outputs\":[{}]}}",
        nodes.join(","),
        links.join(","),
        json_escape(first_in),
        json_escape(last_out),
    )
}

fn build_mic_graphs_json() -> String {
    let variants = [
        ("deepfilter", "deepfilter", false),
        ("rnnoise", "rnnoise", false),
        ("voice", "off", true),
        ("deepfilter_voice", "deepfilter", true),
        ("rnnoise_voice", "rnnoise", true),
    ];
    let parts = variants
        .into_iter()
        .map(|(key, denoise, voice)| {
            format!(
                "{}:{}",
                json_escape(key),
                json_escape(&build_mic_graph(denoise, voice))
            )
        })
        .collect::<Vec<_>>();
    format!("{{{}}}", parts.join(","))
}

fn main() -> Result<(), String> {
    let args: Vec<PathBuf> = env::args_os().skip(1).map(PathBuf::from).collect();
    if args.len() != 6 {
        return Err(
            "usage: dolby-graphs <repo_dir> <speaker_xml> <headphone_xml> <sofa_path> <auto_eq_path|none> <out_dir>"
                .to_string(),
        );
    }

    let tool_script = args[0].join("dolby_to_pipewire.py");
    let speaker_xml = &args[1];
    let headphone_xml = &args[2];
    let sofa_path = &args[3];
    let auto_eq_arg = &args[4];
    let auto_eq_path = (auto_eq_arg != Path::new("none")).then_some(auto_eq_arg.as_path());
    let out_dir = &args[5];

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

    let enhancers_json = build_enhancers_json(auto_eq_path)?;
    let mic_json = build_mic_graphs_json();

    let conf_dir = out_dir.join("share/wireplumber/wireplumber.conf.d");
    fs::create_dir_all(&conf_dir)
        .map_err(|e| format!("create_dir_all {}: {e}", conf_dir.display()))?;

    let conf_body = format!(
        "doty.audio.speaker = {}\ndoty.audio.headphone = {}\ndoty.audio.enhancers = {}\ndoty.audio.mic = {}\n",
        format_endpoint_json(&speaker_entries),
        format_endpoint_json(&headphone_entries),
        enhancers_json,
        mic_json,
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

    #[test]
    fn parses_autoeq_parametric_txt_and_builds_peq() {
        let txt = "\
Preamp: -5.4 dB
Filter 1: ON LSC Fc 105 Hz Gain 4.5 dB Q 0.70
Filter 2: ON PK Fc 2400 Hz Gain -3.2 dB Q 1.80
Filter 3: OFF PK Fc 5000 Hz Gain 2.0 dB Q 1.00
";
        let (preamp, bands) = parse_autoeq_txt(txt).unwrap();
        assert!((preamp + 5.4).abs() < 1e-6);
        assert_eq!(bands.len(), 2);
        let graph = build_stereo_peq_graph(preamp, &bands);
        assert!(graph.contains("\"label\":\"bq_lowshelf\""));
        assert!(graph.contains("\"label\":\"bq_peaking\""));
        assert!(graph.contains("\"eq_l_1:Out\",\"eq_r_1:Out\""));
    }

    #[test]
    fn builds_mic_filter_chain_variants() {
        let df_voice = build_mic_graph("deepfilter", true);
        assert!(df_voice.contains("libdeep_filter_ladspa"));
        assert!(df_voice.contains("\"denoise:Audio Out\",\"input\":\"gate:in\""));
        assert!(df_voice.contains("veq_debox"));
        assert!(df_voice.contains("\"deess:out\",\"input\":\"comp:in\""));
        assert!(df_voice.contains("\"limit:out\""));

        let rn = build_mic_graph("rnnoise", false);
        assert!(rn.contains("librnnoise_ladspa"));
        assert!(rn.contains("\"outputs\":[\"denoise:Output\"]"));
    }
}
