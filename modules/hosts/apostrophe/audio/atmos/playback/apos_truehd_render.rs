use spatial_audio_core::{decode::Core, render::Layout};
use std::io::{self, BufWriter, Read, Write};
use std::process::ExitCode;

fn render(rate: u32, mut input: impl Read, output: impl Write) -> Result<(), String> {
    let mut decoder = Core::new(1, Layout::SevenOneFour).map_err(|err| err.to_string())?;
    let mut output = BufWriter::new(output);
    let mut input_buffer = [0; 8192];
    let mut pcm_bytes = Vec::new();
    loop {
        let length = input
            .read(&mut input_buffer)
            .map_err(|err| err.to_string())?;
        decoder
            .push(&input_buffer[..length], length == 0, &mut |pcm| {
                if pcm.rate != rate || pcm.channels != 12 {
                    return Err(format!(
                        "expected 12 channels at {rate} Hz, got {} channels at {} Hz",
                        pcm.channels, pcm.rate
                    ));
                }
                pcm_bytes.clear();
                pcm_bytes.extend(pcm.data.iter().flat_map(|sample| sample.to_le_bytes()));
                output.write_all(&pcm_bytes).map_err(|err| err.to_string())
            })
            .map_err(|err| err.to_string())?;
        if length == 0 {
            break;
        }
    }
    if !decoder.is_spatial() {
        return Err("no TrueHD object audio found".to_owned());
    }
    output.flush().map_err(|err| err.to_string())
}

fn main() -> ExitCode {
    let Some(rate) = std::env::args()
        .nth(1)
        .and_then(|arg| arg.parse::<u32>().ok())
    else {
        eprintln!("usage: apos-truehd-render SAMPLE_RATE < input.thd > output.f32le");
        return ExitCode::FAILURE;
    };
    match render(rate, io::stdin().lock(), io::stdout().lock()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(err) => {
            eprintln!("TrueHD Atmos: {err}");
            ExitCode::FAILURE
        }
    }
}
