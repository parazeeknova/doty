use std::{
    collections::{HashMap, HashSet},
    io::{Read, Write},
    os::{
        fd::{AsRawFd, RawFd},
        unix::net::UnixStream,
    },
    path::{Path, PathBuf},
    sync::{Arc, Condvar, Mutex},
    thread,
    time::{Duration, Instant},
};

use anyhow::{Context, Result, anyhow, ensure};
use ort::{
    session::{Session, SessionInputValue},
    value::{DynValue, Tensor},
};
use tokenizers::Tokenizer;

use crate::predictor::{Candidate, Request, learnable};

const WINDOW: usize = 64;
// Bound the interval in which a visible pair may change. Cold inference can
// still warm the next request when its tokens share the same prefix.
const LIFETIME: Duration = Duration::from_millis(35);

struct Job {
    revision: u64,
    context: String,
    prefix: String,
    lexical: Vec<String>,
    born: Instant,
}

pub struct Suggestions {
    pub revision: u64,
    pub words: Vec<String>,
}

enum Command {
    Score(Job),
    Clear,
    Stop,
}

#[derive(Default)]
struct Mailbox {
    job: Option<Command>,
    result: Option<Suggestions>,
}

pub struct Worker {
    mailbox: Arc<(Mutex<Mailbox>, Condvar)>,
    signal: UnixStream,
    signal_closed: bool,
}

impl Worker {
    pub fn start(model: PathBuf) -> Result<Self> {
        ensure!(
            model.join("model_q4.onnx").is_file()
                && model.join("model_q4.onnx_data").is_file()
                && model.join("tokenizer.json").is_file(),
            "Model directory needs model_q4.onnx, model_q4.onnx_data, and tokenizer.json"
        );
        let (signal, mut notify) = UnixStream::pair()?;
        signal.set_nonblocking(true)?;
        notify.set_nonblocking(true)?;
        let mailbox = Arc::<(Mutex<Mailbox>, Condvar)>::default();
        let shared = Arc::clone(&mailbox);
        thread::Builder::new()
            .name("caret-onnx".into())
            .spawn(move || {
                if let Err(error) = run_worker(&model, &shared, &mut notify) {
                    eprintln!("Neural suggestions unavailable: {error:#}");
                }
            })?;
        Ok(Self {
            mailbox,
            signal,
            signal_closed: false,
        })
    }

    pub fn suggest(&self, revision: u64, req: &Request<'_>, slots: &[Option<Candidate>; 3]) {
        if req.prefix.starts_with(':') || req.context.trim().is_empty() {
            return;
        }
        let cutoff = req.context.len().saturating_sub(384);
        let cutoff = (cutoff..=req.context.len())
            .find(|&i| req.context.is_char_boundary(i))
            .unwrap();
        self.send(Command::Score(Job {
            revision,
            context: req.context[cutoff..].to_owned(),
            prefix: req.prefix.to_lowercase(),
            lexical: slots
                .iter()
                .flatten()
                .filter(|item| !item.correction)
                .map(|item| item.label.to_lowercase())
                .collect(),
            born: Instant::now(),
        }));
    }

    pub fn clear(&self) {
        self.send(Command::Clear);
    }

    fn send(&self, command: Command) {
        let mut mailbox = self.mailbox.0.lock().unwrap();
        mailbox.job = Some(command);
        mailbox.result = None;
        self.mailbox.1.notify_one();
    }

    pub fn poll_fd(&self) -> RawFd {
        if self.signal_closed {
            -1
        } else {
            self.signal.as_raw_fd()
        }
    }

    pub fn result(&mut self) -> Option<Suggestions> {
        if self.signal_closed {
            return None;
        }
        let mut bytes = [0; 128];
        loop {
            match self.signal.read(&mut bytes) {
                Ok(0) => {
                    self.signal_closed = true;
                    break;
                }
                Ok(_) => {}
                Err(_) => break,
            }
        }
        self.mailbox.0.lock().unwrap().result.take()
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.send(Command::Stop);
    }
}

fn run_worker(
    path: &Path,
    pair: &(Mutex<Mailbox>, Condvar),
    notify: &mut UnixStream,
) -> Result<()> {
    let mut model = Model::open(path)?;
    loop {
        let command = pair
            .1
            .wait_while(pair.0.lock().unwrap(), |mail| mail.job.is_none())
            .unwrap()
            .job
            .take()
            .unwrap();
        let job = match command {
            Command::Score(job) => job,
            Command::Clear => {
                model.clear();
                continue;
            }
            Command::Stop => return Ok(()),
        };
        let words = model.predict(&job.context, &job.prefix, &job.lexical)?;
        let mut mail = pair.0.lock().unwrap();
        if mail.job.is_none() && !words.is_empty() && job.born.elapsed() <= LIFETIME {
            mail.result = Some(Suggestions {
                revision: job.revision,
                words,
            });
            let _ = notify.write(&[1]);
        }
    }
}

pub struct Model {
    session: Session,
    tokenizer: Tokenizer,
    inputs: Vec<(String, String)>,
    accepted: HashSet<&'static str>,
    tokens: Vec<i64>,
    kv: HashMap<String, DynValue>,
    logits: Vec<f32>,
}

impl Model {
    pub fn open(path: &Path) -> Result<Self> {
        let environment = match std::env::var_os("APOS_CARET_ORT") {
            Some(library) => ort::init_from(Path::new(&library))?,
            None => ort::init(),
        }
        .build()?;
        let session = Session::builder(&environment)?
            .with_intra_threads(2)
            .map_err(|err| anyhow!("{err}"))?
            .with_intra_op_spinning(false)
            .map_err(|err| anyhow!("{err}"))?
            .commit_from_file(path.join("model_q4.onnx"))?;
        let tokenizer =
            Tokenizer::from_file(path.join("tokenizer.json")).map_err(|err| anyhow!("{err}"))?;
        let inputs: Vec<_> = session
            .inputs()
            .iter()
            .filter_map(|item| {
                item.name()
                    .strip_prefix("past_key_values.")
                    .map(|suffix| (item.name().to_owned(), format!("present.{suffix}")))
            })
            .collect();
        ensure!(
            inputs.len() == 60,
            "Expected the SmolLM2-135M export with 30 KV layers"
        );
        let accepted = include_str!("../data/en_words.txt")
            .trim_start_matches('\u{feff}')
            .lines()
            .filter_map(|line| line.split_once(' ').map(|(word, _)| word))
            .collect();
        // Validate the graph while it loads in the background. The first useful
        // request then pays no graph initialization cost.
        let mut model = Self {
            session,
            tokenizer,
            inputs,
            accepted,
            tokens: Vec::new(),
            kv: HashMap::new(),
            logits: Vec::new(),
        };
        model.forward(&[0])?;
        Ok(model)
    }

    fn clear(&mut self) {
        self.tokens.clear();
        self.kv.clear();
        self.logits.clear();
    }

    fn encode(&self, text: &str) -> Result<Vec<i64>> {
        let encoded = self
            .tokenizer
            .encode(text, false)
            .map_err(|err| anyhow!("{err}"))?;
        Ok(encoded.get_ids().iter().copied().map(i64::from).collect())
    }

    fn forward(&mut self, tokens: &[i64]) -> Result<()> {
        if tokens == self.tokens {
            return Ok(());
        }
        if !tokens.starts_with(&self.tokens) {
            self.clear();
        }
        let past = self.tokens.len();
        let suffix = &tokens[past..];
        let mut input =
            Vec::<(String, SessionInputValue<'_>)>::with_capacity(3 + self.inputs.len());
        input.push((
            "input_ids".into(),
            Tensor::from_array(([1, suffix.len()], suffix.to_vec()))?.into(),
        ));
        for (name, data) in [
            ("attention_mask", vec![1_i64; tokens.len()]),
            ("position_ids", (past as i64..tokens.len() as i64).collect()),
        ] {
            if self.session.inputs().iter().any(|item| item.name() == name) {
                input.push((
                    name.into(),
                    Tensor::from_array(([1, data.len()], data))?.into(),
                ));
            }
        }
        for (name, _) in &self.inputs {
            if let Some(value) = self.kv.get(name) {
                input.push((name.clone(), value.view().into()));
            } else {
                input.push((
                    name.clone(),
                    Tensor::<f32>::new(&ort::memory::Allocator::default(), [1_i64, 3, 0, 64])?
                        .into(),
                ));
            }
        }
        let mut outputs = self.session.run(input)?;
        let (shape, logits) = outputs
            .get("logits")
            .context("No logits in ONNX graph")?
            .try_extract_tensor::<f32>()?;
        let vocab = usize::try_from(*shape.last().context("Missing vocabulary dimension")?)?;
        ensure!(
            vocab > 0 && vocab <= logits.len(),
            "Invalid output vocabulary shape"
        );
        self.logits = logits[logits.len() - vocab..].to_vec();
        self.kv = self
            .inputs
            .iter()
            .map(|(input, output)| {
                Ok((
                    input.clone(),
                    outputs
                        .remove(output)
                        .with_context(|| format!("Missing {output}"))?,
                ))
            })
            .collect::<Result<_>>()?;
        self.tokens = tokens.to_vec();
        Ok(())
    }

    pub fn predict(
        &mut self,
        context: &str,
        prefix: &str,
        lexical: &[String],
    ) -> Result<Vec<String>> {
        let mut tokens = self.encode(context.trim_end())?;
        if tokens.is_empty() {
            tokens.push(0);
        }
        if tokens.len() > WINDOW {
            tokens.drain(..tokens.len() - WINDOW);
        }
        self.forward(&tokens)?;

        let mut order: Vec<usize> = (0..self.logits.len()).collect();
        let top = 96.min(order.len() - 1);
        order.select_nth_unstable_by(top, |&a, &b| self.logits[b].total_cmp(&self.logits[a]));
        let mut words = HashMap::<String, f32>::new();
        for &token in &order[..top] {
            let decoded = self
                .tokenizer
                .decode(&[token as u32], true)
                .map_err(|err| anyhow!("{err}"))?;
            let word = decoded.trim();
            if decoded.starts_with(char::is_whitespace)
                && word.starts_with(prefix)
                && word != prefix
                && self.accepted.contains(word)
                && learnable(word)
            {
                words.insert(word.to_owned(), self.logits[token]);
            }
        }
        for word in lexical {
            let encoded = self.encode(&format!(" {word}"))?;
            if let Some(&token) = encoded.first()
                && let Some(&logit) = self.logits.get(token as usize)
            {
                // A multi-token completion is only ranked by its first token.
                words
                    .entry(word.to_owned())
                    .or_insert(logit - if encoded.len() > 1 { 1.5 } else { 0.0 });
            }
        }
        let mut words: Vec<_> = words.into_iter().collect();
        words.sort_unstable_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        Ok(words.into_iter().take(3).map(|(word, _)| word).collect())
    }
}
