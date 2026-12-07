use console::{Term, measure_text_width, strip_ansi_codes, style};
use std::fs;
use std::io::{self, BufRead, Write};

fn compact_wordmark(lines: &[&str], width: usize) -> Vec<String> {
    let pixels: Vec<Vec<bool>> = lines
        .iter()
        .flat_map(|line| {
            ['▀', '▄'].map(|half| line.chars().map(|c| c == '█' || c == half).collect())
        })
        .collect();
    pixels
        .chunks(4)
        .map(|rows| {
            (0..width)
                .step_by(2)
                .map(|column| {
                    let mut cell = 0x2800;
                    for (row, masks) in rows.iter().zip([[1, 8], [2, 16], [4, 32], [64, 128]]) {
                        for (x, mask) in masks.into_iter().enumerate() {
                            if row.get(column + x) == Some(&true) {
                                cell |= mask;
                            }
                        }
                    }
                    if cell == 0x2800 {
                        ' '
                    } else {
                        char::from_u32(cell).unwrap()
                    }
                })
                .collect()
        })
        .collect()
}

fn header(out: &mut impl Write, wordmark: &str, title: &str, columns: usize) -> io::Result<()> {
    let lines: Vec<_> = wordmark.lines().collect();
    let width = lines
        .iter()
        .map(|line| measure_text_width(line))
        .max()
        .unwrap_or(0);
    let compact;
    let displayed = if width > 0 && width + 2 <= columns {
        lines
    } else if width > 0 && width.div_ceil(2) + 2 <= columns {
        compact = compact_wordmark(&lines, width);
        compact.iter().map(String::as_str).collect()
    } else {
        vec!["APOSTROPHE"]
    };
    let mark_width = displayed
        .iter()
        .map(|line| measure_text_width(line))
        .max()
        .unwrap();
    let padding = columns.saturating_sub(mark_width) / 2;
    writeln!(out)?;
    for line in displayed {
        writeln!(
            out,
            "{:padding$}{}",
            "",
            style(line.trim_end()).cyan().bold()
        )?;
    }
    writeln!(out, "\n  {} {title}", style("󰆍").cyan().bold())?;
    let rule = "─".repeat(columns.saturating_sub(4));
    writeln!(out, "  {}\n", style(rule).dim())
}

fn render_line(out: &mut impl Write, line: &str) -> io::Result<()> {
    let plain = strip_ansi_codes(
        line.trim_end_matches('\r')
            .rsplit('\r')
            .next()
            .unwrap_or(line),
    );
    let clean: String = plain
        .chars()
        .filter(|c| !c.is_control() || *c == '\t')
        .collect();
    if clean.trim().is_empty() {
        return writeln!(out);
    }
    if let Some(step) = clean.strip_prefix("apos  ") {
        if let Some(error) = step.strip_prefix("error: ") {
            return writeln!(out, "\n  {}", style(format!("✗  {error}")).red().bold());
        }
        if step.starts_with("Done in ") {
            return writeln!(out, "\n  {}", style(format!("✓  {step}")).green().bold());
        }
        return writeln!(out, "\n  {}", style(format!("▸  {step}")).cyan().bold());
    }

    write!(out, "  {} ", style("│").dim())?;
    let message = if let Some((package, message)) = clean.split_once("> ")
        && !package.is_empty()
        && package
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b".+_-".contains(&c))
    {
        write!(out, "{}  ", style(package).blue())?;
        message
    } else {
        &clean
    };
    let summary = message.trim_start();
    let level = summary
        .strip_prefix("evaluation ")
        .unwrap_or(summary)
        .split([':', '['])
        .next()
        .unwrap_or_default();
    if level.eq_ignore_ascii_case("warning") {
        writeln!(out, "{} {message}", style("!").yellow().bold())
    } else if level.eq_ignore_ascii_case("error") || level.eq_ignore_ascii_case("fatal") {
        writeln!(out, "{} {message}", style("✗").red().bold())
    } else {
        writeln!(out, "{message}")
    }
}

fn run() -> io::Result<()> {
    let mut args = std::env::args_os().skip(1);
    let wordmark = args
        .next()
        .and_then(|path| fs::read_to_string(path).ok())
        .unwrap_or_default();
    let title = args.next().unwrap_or_else(|| "System maintenance".into());
    let columns = usize::from(Term::stdout().size().1);
    let mut out = io::stdout().lock();
    header(&mut out, &wordmark, &title.to_string_lossy(), columns)?;
    out.flush()?;
    for line in io::stdin().lock().split(b'\n') {
        render_line(&mut out, &String::from_utf8_lossy(&line?))?;
        out.flush()?;
    }
    Ok(())
}

fn main() -> io::Result<()> {
    match run() {
        Err(error) if error.kind() == io::ErrorKind::BrokenPipe => Ok(()),
        result => result,
    }
}
