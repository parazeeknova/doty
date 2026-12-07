mod clipboard;
mod composer;
mod extras;
mod feedback;
mod keyboard;
mod neural;
mod personal;
mod predictor;
mod renderer;
mod stream;
mod tone;
mod wayland;

use std::{path::PathBuf, time::Instant};

use anyhow::{Context, Result, bail};

struct Options {
    qml: PathBuf,
    imports: Option<PathBuf>,
    model: Option<PathBuf>,
    personal: Option<PathBuf>,
    tab_center: bool,
    pass_through: bool,
    trace: bool,
}

fn main() -> Result<()> {
    let mut args = std::env::args_os().skip(1).peekable();

    match args
        .peek()
        .map(|arg| arg.as_os_str())
        .and_then(std::ffi::OsStr::to_str)
    {
        Some("--compose") => {
            args.next();
            return composer::edit(args.next().context("Expected a prompt file")?.into());
        }
        Some("--compose-tmux") => {
            args.next();
            return composer::tmux(
                args.next().context("Expected a tmux socket")?.into(),
                args.next().context("Expected a tmux pane")?,
            );
        }
        Some("--predict-stream") => return stream::run(),
        _ => {}
    }
    let mut qml = std::env::var_os("APOS_CARET_QML").map(PathBuf::from);
    let mut imports = std::env::var_os("APOS_CARET_QML_IMPORTS").map(PathBuf::from);
    let mut model: Option<PathBuf> = None;
    let mut personal = None;
    let mut tab_center = false;
    let mut pass_through = false;
    let mut trace = false;
    let mut predict = None;
    while let Some(arg) = args.next() {
        let arg = arg.to_str().context("Option is not UTF-8")?;
        let mut argument = || {
            args.next()
                .with_context(|| format!("{arg} needs an argument"))
        };
        match arg {
            "--qml" => qml = Some(argument()?.into()),
            "--qml-imports" => imports = Some(argument()?.into()),
            "--model" => model = Some(argument()?.into()),
            "--learn" => personal = Some(argument()?.into()),
            "--tab-center" => tab_center = true,
            "--no-keyboard-shortcuts" => pass_through = true,
            "--trace" => trace = true,
            "--predict" => {
                predict = Some(
                    argument()?
                        .into_string()
                        .map_err(|_| anyhow::anyhow!("Text is not UTF-8"))?,
                )
            }
            "--help" | "-h" => {
                println!(
                    "apos-caret [--qml FILE] [--qml-imports DIR] [--model DIR] [--learn DB] [--tab-center] [--no-keyboard-shortcuts] [--trace]\n          [--predict TEXT]\n          [--predict-stream]\n          [--compose FILE]\n          [--compose-tmux SOCKET PANE]"
                );
                return Ok(());
            }
            _ => bail!("Unknown option {arg}"),
        }
    }
    if let Some(text) = predict {
        let snapshot = predictor::Surrounding {
            cursor: text.len(),
            anchor: text.len(),
            text,
        };
        let request = predictor::Request::new(&snapshot).context("No usable completion context")?;
        let predictor = predictor::Predictor::new();
        let start = Instant::now();
        let slots = predictor.predict(&request, &predictor::PersonalWords::default());
        println!(
            "Local in {} µs: {:?}",
            start.elapsed().as_micros(),
            slots.map(|slot| slot.map(|s| s.label))
        );
        if let Some(path) = model {
            let mut model = neural::Model::open(&path)?;
            for label in ["first", "cached"] {
                let start = Instant::now();
                let result = model.predict(request.context, request.prefix, &[])?;
                println!(
                    "Neural {label} in {} µs: {result:?}",
                    start.elapsed().as_micros()
                );
            }
        }
        return Ok(());
    }
    wayland::run(Options {
        qml: qml.context("--qml or APOS_CARET_QML must point to the Quickshell component")?,
        imports,
        model,
        personal,
        tab_center,
        pass_through,
        trace,
    })
}
