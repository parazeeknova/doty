use std::collections::{BTreeMap, BTreeSet};
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;

use crate::{Result, checked};

pub const QUICKSHELL: &str = "modules/features/wm/quickshell";
const GTK_THEME: &str = "modules/features/wm/theming";

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub enum Rule {
    Rust,
    Rebuild,
    Apos,
    Hook,
    Qml,
    Nix,
    Lua,
    Shell,
    Fish,
    Cxx,
    Biome,
    Python,
    Taplo,
    Toml,
    Json,
    Yaml,
    Xml,
    Workflow,
}

fn name(path: &Path) -> &str {
    path.file_name()
        .and_then(|name| name.to_str())
        .unwrap_or_default()
}

fn extension(path: &Path) -> &str {
    path.extension()
        .and_then(|name| name.to_str())
        .unwrap_or_default()
}

fn snake_case(name: &str) -> bool {
    name.starts_with(|ch: char| ch.is_ascii_lowercase())
        && name.split('_').all(|word| {
            !word.is_empty()
                && word
                    .bytes()
                    .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit())
        })
}

pub fn naming_error(path: &Path) -> Option<&'static str> {
    if let Ok(relative) = path.strip_prefix(QUICKSHELL) {
        if relative.parent().is_some_and(|dir| {
            dir.iter()
                .any(|part| !part.to_str().is_some_and(snake_case))
        }) {
            return Some("Quickshell directories must use snake_case");
        }
        if extension(path) == "qml" && name(path) != "Theme.qml" {
            let stem = name(path).trim_end_matches(".qml");
            if !snake_case(stem) {
                return Some("Quickshell QML filenames must use snake_case");
            }
        }
        if name(path)
            .strip_suffix(".qml.template")
            .is_some_and(|stem| !snake_case(stem))
        {
            return Some("QML templates must use snake_case");
        }
        if !name(path).starts_with('.') && extension(path).is_empty() && !snake_case(name(path)) {
            return Some("Quickshell helpers must use snake_case");
        }
    }

    if path.starts_with("modules/features/applications/zen/fx-autoconfig") {
        return None;
    }
    // Vendored snapshot of lennette's packaging/hyprland flake; filenames are
    // upstream's, kept verbatim so re-vendoring is a plain copy.
    if path.starts_with("vendor/lennette-private") {
        return None;
    }
    if (matches!(
        extension(path),
        "rs" | "nix" | "lua" | "py" | "sh" | "fish" | "js" | "mjs" | "ts" | "cpp" | "hpp"
    ) || path.parent() == Some(Path::new("apos/presets")))
        && !path
            .file_stem()
            .and_then(|stem| stem.to_str())
            .is_some_and(|stem| {
                // A leading underscore keeps a private Nix module out of import-tree.
                let stem = if extension(path) == "nix" {
                    stem.strip_prefix('_').unwrap_or(stem)
                } else {
                    stem
                };
                snake_case(stem)
            })
    {
        return Some("source filenames must use snake_case");
    }
    None
}

pub fn qml_context(path: &Path) -> bool {
    matches!(extension(path), "qml" | "js" | "qmltypes")
        || name(path).ends_with(".qml.template")
        || name(path) == "qmldir"
}

fn interpreter(text: &str) -> Option<&str> {
    let shebang = text.lines().next()?.strip_prefix("#!")?;
    shebang
        .split_ascii_whitespace()
        .filter_map(|word| word.rsplit('/').next())
        .find(|word| {
            matches!(
                *word,
                "bash" | "dash" | "sh" | "ksh" | "mksh" | "bats" | "fish"
            )
        })
}

fn shell_dialect<'a>(path: &Path, text: &'a str) -> Option<&'a str> {
    interpreter(text).or_else(|| {
        if name(path) == ".envrc" {
            Some("bash")
        } else if extension(path) == "sh" {
            Some("auto")
        } else {
            None
        }
    })
}

pub fn rule_for(path: &Path, text: &str) -> Option<Rule> {
    if extension(path) == "fish" || interpreter(text) == Some("fish") {
        return Some(Rule::Fish);
    }
    if shell_dialect(path, text).is_some() {
        return Some(Rule::Shell);
    }
    if path.starts_with(QUICKSHELL)
        && (extension(path) == "js" || name(path).ends_with(".qml.template"))
    {
        return Some(Rule::Qml);
    }
    if matches!(
        path.to_str()?,
        ".tack/pins.lock.json"
            | "modules/features/shell/nvim/config/lazy-lock.json"
            | "modules/features/wm/quickshell/emoji_popup/emojis.json"
            | "apos/src/bin/time/world_clock/coastlines.json"
    ) {
        return Some(Rule::Json);
    }
    if matches!(path.to_str()?, ".tack/pins.toml" | "apos/Cargo.lock") {
        return Some(Rule::Toml);
    }
    Some(match extension(path) {
        "rs" => Rule::Rust,
        "qml" => Rule::Qml,
        "nix" | "nix-inc" => Rule::Nix,
        "lua" => Rule::Lua,
        "py" => Rule::Python,
        "c" | "h" | "cpp" | "hpp" => Rule::Cxx,
        "toml" => Rule::Taplo,
        "yaml" | "yml" if path.starts_with(".github/workflows") => Rule::Workflow,
        "yaml" | "yml" => Rule::Yaml,
        "xml" | "svg" | "tmTheme" => Rule::Xml,
        "js" | "mjs" | "cjs" | "ts" | "tsx" | "json" | "jsonc" => Rule::Biome,
        "css" if !path.starts_with(GTK_THEME) => Rule::Biome,
        _ => return None,
    })
}

impl Rule {
    fn tools(self) -> &'static [&'static str] {
        match self {
            Self::Rust => &["rustfmt"],
            Self::Rebuild | Self::Hook => &["rustc"],
            Self::Apos => &["cargo", "cargo-clippy"],
            Self::Qml => &["qmlformat", "qmllint"],
            Self::Nix => &["nixfmt", "nix-instantiate", "statix"],
            Self::Lua => &["stylua", "luacheck"],
            Self::Shell => &["shfmt", "shellcheck"],
            Self::Fish => &["fish", "fish_indent"],
            Self::Cxx => &["clang-format"],
            Self::Biome => &["biome"],
            Self::Python => &["ruff"],
            Self::Taplo | Self::Toml => &["taplo"],
            Self::Json => &["jq"],
            Self::Yaml => &["yq"],
            Self::Xml => &["xmllint"],
            Self::Workflow => &["actionlint", "shellcheck"],
        }
    }
}

pub fn missing_tools(rules: impl Iterator<Item = Rule>) -> BTreeSet<&'static str> {
    rules
        .flat_map(Rule::tools)
        .copied()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .filter(|tool| {
            if *tool == "yq" {
                return !Command::new(tool)
                    .arg("--version")
                    .output()
                    .is_ok_and(|output| {
                        output.status.success()
                            && String::from_utf8_lossy(&output.stdout).contains("mikefarah/yq")
                    });
            }
            if matches!(*tool, "rustc" | "rustfmt" | "cargo-clippy") {
                return !Command::new(tool)
                    .arg("--version")
                    .output()
                    .is_ok_and(|output| output.status.success());
            }
            !env::var_os("PATH")
                .is_some_and(|path| env::split_paths(&path).any(|dir| dir.join(tool).is_file()))
        })
        .collect()
}

fn tool(root: &Path, program: &str, args: &[&str], files: &[PathBuf]) -> Result<()> {
    checked(
        Command::new(program)
            .current_dir(root)
            .args(args)
            .args(files),
        None,
    )?;
    Ok(())
}

fn each(root: &Path, program: &str, args: &[&str], paths: &[PathBuf]) -> Result<()> {
    for path in paths {
        tool(root, program, args, std::slice::from_ref(path))?;
    }
    Ok(())
}

fn render_theme(root: &Path, scratch: &Path) -> Result<Vec<PathBuf>> {
    let quickshell = root.join(QUICKSHELL);
    let cache = scratch.join(".cache/quickshell");
    fs::create_dir_all(&cache)?;
    let mut rendered = Vec::new();
    for (name, target) in [
        ("colors", cache.join("Colors.qml")),
        ("theme", quickshell.join("Theme.qml")),
    ] {
        let template = quickshell.join(format!("{name}.qml.template"));
        if !template.is_file() || fs::symlink_metadata(&target).is_ok() {
            continue;
        }
        let source = fs::read_to_string(template)?
            .replace("{{home}}", &scratch.to_string_lossy())
            .replace("{{glass_enabled}}", "false");
        let mut text = String::new();
        let mut rest = source.as_str();
        while let Some((prefix, token)) = rest.split_once("{{") {
            text.push_str(prefix);
            let Some((_, suffix)) = token.split_once("}}") else {
                rest = &rest[prefix.len()..];
                break;
            };
            text.push_str("#000000");
            rest = suffix;
        }
        text.push_str(rest);
        fs::write(&target, text)?;
        rendered.push(target);
    }
    Ok(rendered)
}

fn qml(root: &Path, scratch: &Path, paths: &[PathBuf]) -> Result<()> {
    let mut sources: Vec<_> = paths
        .iter()
        .filter(|path| extension(path) != "template")
        .cloned()
        .collect();
    let mut format = sources.clone();
    let theme = Path::new(QUICKSHELL).join("theme.qml.template");
    let temporary_theme = scratch.join("theme.qml");
    if paths.contains(&theme) {
        fs::copy(root.join(&theme), &temporary_theme)?;
        format.push(temporary_theme.clone());
    }
    if !format.is_empty() {
        tool(root, "qmlformat", &["--ignore-settings", "-i"], &format)?;
    }
    if paths.contains(&theme) {
        fs::copy(&temporary_theme, root.join(&theme))?;
    }
    if paths.iter().any(|path| path.starts_with(QUICKSHELL)) {
        sources.extend(render_theme(root, scratch)?);
    }
    if !sources.is_empty() {
        tool(
            root,
            "qmllint",
            &[
                "--ignore-settings",
                "--only-explicit-categories",
                "-E",
                "--syntax",
                "error",
                "--duplicate-property-binding",
                "error",
                "--duplicated-name",
                "error",
                "--unreachable-code",
                "error",
                "--assignment-in-condition",
                "error",
            ],
            &sources,
        )?;
    }
    Ok(())
}

fn shell(root: &Path, paths: &[PathBuf]) -> Result<()> {
    for path in paths {
        let source = fs::read_to_string(root.join(path))?;
        let dialect = shell_dialect(path, &source).unwrap_or("auto");
        let format_dialect = match dialect {
            "sh" | "dash" => "posix",
            other => other,
        };
        let files = std::slice::from_ref(path);
        tool(
            root,
            "shfmt",
            &["-w", "-i", "4", "-ln", format_dialect],
            files,
        )?;
        let mut args = vec!["--severity=error"];
        if dialect != "auto" {
            args.extend([
                "-s",
                match dialect {
                    "mksh" => "ksh",
                    "bats" => "bash",
                    other => other,
                },
            ]);
        }
        tool(root, "shellcheck", &args, files)?;
    }
    Ok(())
}

fn run_rule(
    rule: Rule,
    root: &Path,
    scratch: &Path,
    target: &Path,
    paths: &[PathBuf],
) -> Result<()> {
    match rule {
        Rule::Rust => tool(
            root,
            "rustfmt",
            &["--edition", "2024", "--config", "skip_children=true"],
            paths,
        ),
        Rule::Apos => {
            let result = checked(
                Command::new("cargo")
                    .current_dir(root)
                    .args([
                        "clippy",
                        "--locked",
                        "--workspace",
                        "--all-targets",
                        "--quiet",
                        "--manifest-path",
                        "apos/Cargo.toml",
                        "--target-dir",
                    ])
                    .arg(target)
                    .args(["--", "-D", "clippy::correctness"]),
                None,
            )?;
            if !result.stderr.is_empty() {
                eprint!("{}", String::from_utf8_lossy(&result.stderr));
            }
            Ok(())
        }
        Rule::Rebuild | Rule::Hook => {
            let entry = if rule == Rule::Rebuild {
                "apos/rebuild.rs"
            } else {
                ".githooks/pre_commit.rs"
            };
            let result = scratch.join(if rule == Rule::Rebuild {
                "rebuild.rmeta"
            } else {
                "hook.rmeta"
            });
            checked(
                Command::new("rustc")
                    .current_dir(root)
                    .args(["--edition=2024", "--emit=metadata", entry, "-o"])
                    .arg(result),
                None,
            )?;
            Ok(())
        }
        Rule::Qml => qml(root, scratch, paths),
        Rule::Nix => {
            tool(root, "nixfmt", &[], paths)?;
            each(root, "nix-instantiate", &["--parse"], paths)?;
            let config = scratch.join("statix.toml");
            // Apostrophe uses dotted attributes and explicit module arguments throughout.
            fs::write(
                &config,
                r#"disabled = ["repeated_keys", "manual_inherit", "manual_inherit_from", "useless_parens", "empty_pattern"]"#,
            )?;
            for path in paths {
                checked(
                    Command::new("statix")
                        .current_dir(root)
                        .args(["check", "--config"])
                        .arg(&config)
                        .arg(path),
                    None,
                )?;
            }
            Ok(())
        }
        Rule::Lua => {
            tool(root, "stylua", &[], paths)?;
            tool(
                root,
                "luacheck",
                &[
                    "--no-config",
                    "--globals",
                    "vim",
                    "hl",
                    "Snacks",
                    "apos_clipboard_paste",
                    "--only",
                    "0",
                    "111",
                    "112",
                    "113",
                    "--",
                ],
                paths,
            )
        }
        Rule::Shell => shell(root, paths),
        Rule::Fish => {
            each(root, "fish", &["--no-config", "--no-execute"], paths)?;
            tool(root, "fish_indent", &["--write"], paths)
        }
        Rule::Cxx => tool(
            root,
            "clang-format",
            &["-i", "--style={BasedOnStyle: LLVM, IndentWidth: 4}"],
            paths,
        ),
        Rule::Biome => {
            let vscode = Path::new(".vscode/settings.json");
            let (settings, ordinary): (Vec<_>, Vec<_>) =
                paths.iter().cloned().partition(|path| path == vscode);
            let args = [
                "check",
                "--write",
                "--assist-enabled=false",
                "--indent-style=space",
                "--indent-width=2",
                "--diagnostic-level=error",
            ];
            if !ordinary.is_empty() {
                tool(root, "biome", &args, &ordinary)?;
            }
            if !settings.is_empty() {
                let mut args = args.to_vec();
                args.extend([
                    "--json-parse-allow-comments=true",
                    "--json-parse-allow-trailing-commas=true",
                ]);
                tool(root, "biome", &args, &settings)?;
            }
            Ok(())
        }
        Rule::Python => {
            tool(root, "ruff", &["check", "--fix", "--no-cache"], paths)?;
            tool(root, "ruff", &["format", "--no-cache"], paths)
        }
        Rule::Taplo => {
            tool(root, "taplo", &["format"], paths)?;
            tool(root, "taplo", &["lint"], paths)
        }
        Rule::Toml => tool(root, "taplo", &["lint"], paths),
        Rule::Json => each(
            root,
            "jq",
            &["--slurp", "--exit-status", "length == 1"],
            paths,
        ),
        Rule::Yaml => each(root, "yq", &["eval-all", "."], paths),
        Rule::Xml => tool(root, "xmllint", &["--nonet", "--noout"], paths),
        Rule::Workflow => tool(root, "actionlint", &["-no-color"], paths),
    }
}

pub fn run_checks(
    root: &Path,
    scratch: &Path,
    target: &Path,
    rules: &BTreeMap<Rule, Vec<PathBuf>>,
) -> Result<()> {
    let (compile, format): (Vec<_>, Vec<_>) = rules
        .iter()
        .partition(|(rule, _)| matches!(rule, Rule::Apos | Rule::Rebuild | Rule::Hook));
    for batch in [&format, &compile] {
        let mut errors = Vec::new();
        for chunk in batch.chunks(4) {
            thread::scope(|scope| {
                let jobs: Vec<_> = chunk
                    .iter()
                    .map(|(rule, paths)| {
                        (
                            rule,
                            scope.spawn(move || run_rule(**rule, root, scratch, target, paths)),
                        )
                    })
                    .collect();
                for (rule, job) in jobs {
                    if let Err(error) = job.join().expect("quality check worker panicked") {
                        errors.push(format!("{rule:?}: {error}"));
                    }
                }
            });
        }
        if !errors.is_empty() {
            return Err(errors.join("\n").into());
        }
    }
    Ok(())
}
