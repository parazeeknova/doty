use std::{
    collections::{BTreeMap, HashMap, HashSet},
    env,
    error::Error,
    fs::File,
    io::{BufRead, BufReader, BufWriter, Write},
    path::{Path, PathBuf},
};

type Counts = HashMap<String, usize>;

fn tokens(text: &str) -> Vec<String> {
    text.split_whitespace()
        .filter(|word| {
            !word.contains(['@', '#', '/']) && !word.bytes().any(|byte| byte.is_ascii_digit())
        })
        .map(|word| word.trim_matches(|ch: char| !ch.is_ascii_alphabetic()))
        .filter(|word| {
            !word.is_empty()
                && word.len() <= 32
                && word
                    .bytes()
                    .all(|byte| byte.is_ascii_alphabetic() || byte == b'\'')
        })
        .map(str::to_ascii_lowercase)
        .collect()
}

fn count_sample(words: &[String], counts: &mut Counts) {
    let mut features: HashSet<_> = words.iter().cloned().collect();
    features.extend(
        words
            .windows(2)
            .map(|pair| format!("{} {}", pair[0], pair[1])),
    );
    for feature in features {
        *counts.entry(feature).or_default() += 1;
    }
}

fn count_business(path: &Path) -> Result<Counts, Box<dyn Error>> {
    let mut counts = Counts::new();
    let mut seen = HashSet::new();
    for line in BufReader::new(File::open(path)?).lines() {
        let row: serde_json::Value = serde_json::from_str(&line?)?;
        let message = row["output"]
            .as_str()
            .ok_or("Missing business email body")?;
        if !seen.insert(message.to_owned()) {
            continue;
        }
        for line in message
            .lines()
            .filter(|line| !line.to_ascii_lowercase().starts_with("subject:"))
        {
            for sample in tokens(line).chunks(24) {
                count_sample(sample, &mut counts);
            }
        }
    }
    Ok(counts)
}

fn count_chats(path: &Path) -> Result<Counts, Box<dyn Error>> {
    let mut counts = Counts::new();
    let mut reader = csv::Reader::from_path(path)?;
    let column = reader
        .headers()?
        .iter()
        .position(|header| header == "Sentence")
        .ok_or("Missing PHINC sentence column")?;
    for row in reader.records() {
        let row = row?;
        let mut words = tokens(row.get(column).ok_or("Missing PHINC sentence")?);
        words.truncate(24);
        count_sample(&words, &mut counts);
    }
    Ok(counts)
}

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<_> = env::args_os().skip(1).map(PathBuf::from).collect();
    let [business_path, chat_path, output_path] = args.as_slice() else {
        return Err("Usage: apos-tone-index BUSINESS.jsonl PHINC.csv OUTPUT.tsv".into());
    };
    let formal = count_business(business_path)?;
    let casual = count_chats(chat_path)?;
    let formal_total = formal.values().sum::<usize>() as f64;
    let casual_total = casual.values().sum::<usize>() as f64;
    let vocabulary: HashSet<_> = [
        include_str!("../../../en_words.txt"),
        include_str!("../../../hinglish.txt"),
    ]
    .into_iter()
    .flat_map(|data| data.trim_start_matches('\u{feff}').lines())
    .filter_map(|line| line.split_once(' ').map(|(word, _)| word))
    .collect();
    let mut output = BTreeMap::new();
    for feature in formal.keys().chain(casual.keys()) {
        if !feature
            .split_whitespace()
            .all(|word| vocabulary.contains(word))
        {
            continue;
        }
        let f = formal.get(feature).copied().unwrap_or(0);
        let c = casual.get(feature).copied().unwrap_or(0);
        if f.max(c) < if feature.contains(' ') { 20 } else { 22 } {
            continue;
        }
        let contrast = (((f + 8) as f64 * casual_total) / ((c + 8) as f64 * formal_total)).log2();
        if contrast.abs() >= 1.65 {
            output.insert(feature, (contrast * 2.0).round().clamp(-8.0, 8.0) as i8);
        }
    }
    let mut target = BufWriter::new(File::create(output_path)?);
    for (feature, weight) in output {
        writeln!(target, "{feature}\t{weight}")?;
    }
    target.flush()?;
    Ok(())
}
