use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use anyhow::{Context, Result, anyhow, ensure};
use image::{Rgb, RgbImage, imageops};
use ort::environment::Environment;
use ort::ep::{ArenaExtendStrategy, CUDA, cuda::ConvAlgorithmSearch};
use ort::session::Session;
use ort::value::Tensor;
use serde::Deserialize;
use tokenizers::{PaddingParams, PaddingStrategy, Tokenizer, TruncationParams};

use crate::models;
use crate::policy::{ATTRIBUTES, Anime, CATEGORIES, DETAILS, General, SEMANTICS, Scores};

fn open_session(path: &Path, cuda: bool) -> Result<Session> {
    static ENVIRONMENT: Mutex<Option<Environment>> = Mutex::new(None);
    let environment = {
        let mut shared = ENVIRONMENT
            .lock()
            .map_err(|_| anyhow!("ONNX Runtime initialization was interrupted"))?;
        if let Some(environment) = shared.as_ref() {
            environment.clone()
        } else {
            let library = if cuda {
                "STASH_ORT_CUDA"
            } else {
                "STASH_ORT_CPU"
            };
            let builder = if let Some(path) = std::env::var_os(library) {
                let path = Path::new(&path);
                ensure!(
                    !path.is_absolute() || path.is_file(),
                    "ONNX Runtime library is missing at {}",
                    path.display()
                );
                ort::init_from(path)?
            } else {
                ort::init()
            };
            shared.insert(builder.build()?).clone()
        }
    };
    let mut builder = Session::builder(&environment)?
        .with_intra_threads(2)
        .map_err(|err| anyhow!("{err}"))?;
    if cuda {
        let provider = CUDA::default()
            .with_arena_extend_strategy(ArenaExtendStrategy::SameAsRequested)
            .with_conv_algorithm_search(ConvAlgorithmSearch::Heuristic)
            .build()
            .error_on_failure();
        builder = builder
            .with_execution_providers([provider])
            .map_err(|err| anyhow!("{err}"))?;
    }
    Ok(builder.commit_from_file(path)?)
}

fn load(path: &Path) -> Result<RgbImage> {
    Ok(image::open(path)?.to_rgb8())
}

fn nchw(image: &RgbImage) -> Vec<f32> {
    (0..3)
        .flat_map(|c| {
            image
                .pixels()
                .map(move |rgb| f32::from(rgb[c]) / 127.5 - 1.0)
        })
        .collect()
}

fn resize(image: &RgbImage, size: u32) -> RgbImage {
    imageops::resize(image, size, size, imageops::FilterType::CatmullRom)
}

const EMBEDDING_SIZE: usize = 768;
// The pretrained SigLIP 2 Base 224 checkpoint's logit scale (exponentiated) and bias.
const SIGLIP_SCALE: f32 = 112.6689;
const SIGLIP_BIAS: f32 = -16.771_725;

fn embeddings(
    out: &ort::session::SessionOutputs<'_>,
    name: &str,
    count: usize,
) -> Result<Vec<f32>> {
    let value = out
        .get(name)
        .with_context(|| format!("SigLIP export missing {name}"))?;
    let (_, data) = value.try_extract_tensor::<f32>()?;
    ensure!(
        data.len() == EMBEDDING_SIZE * count,
        "unexpected SigLIP embedding dimensions"
    );
    let mut data = data.to_vec();
    for values in data.chunks_exact_mut(EMBEDDING_SIZE) {
        let norm = values.iter().map(|v| v * v).sum::<f32>().sqrt();
        ensure!(norm.is_finite() && norm > 0.0, "invalid SigLIP embedding");
        for value in values {
            *value /= norm;
        }
    }
    Ok(data)
}

fn encode_text(dir: &Path, prompts: &[String]) -> Result<Vec<f32>> {
    models::install(dir, "siglip-text")?;
    let mut session = open_session(&dir.join(models::SIGLIP_TEXT), false)?;
    let mut tokenizer =
        Tokenizer::from_file(dir.join(models::SIGLIP_TOKENIZER)).map_err(|err| anyhow!(err))?;
    tokenizer.with_padding(Some(PaddingParams {
        strategy: PaddingStrategy::Fixed(64),
        ..Default::default()
    }));
    tokenizer
        .with_truncation(Some(TruncationParams {
            max_length: 64,
            ..Default::default()
        }))
        .map_err(|err| anyhow!(err))?;
    let mut vectors = Vec::new();
    for group in prompts.chunks(16) {
        let encoded = tokenizer
            .encode_batch(group.to_vec(), true)
            .map_err(|err| anyhow!(err))?;
        let ids: Vec<i64> = encoded
            .iter()
            .flat_map(|item| item.get_ids())
            .map(|id| i64::from(*id))
            .collect();
        let mask: Vec<i64> = encoded
            .iter()
            .flat_map(|item| item.get_attention_mask())
            .map(|id| i64::from(*id))
            .collect();
        let inputs = ort::inputs![
            "input_ids" => Tensor::from_array(([group.len(), 64], ids))?,
            "attention_mask" => Tensor::from_array(([group.len(), 64], mask))?,
        ];
        let expected = session.inputs();
        let inputs: Vec<_> = inputs
            .into_iter()
            .filter(|(key, _)| expected.iter().any(|input| input.name() == key.as_ref()))
            .collect();
        vectors.extend(embeddings(
            &session.run(inputs)?,
            "pooler_output",
            group.len(),
        )?);
    }
    Ok(vectors)
}

fn prompt_embeddings(dir: &Path, prompts: &[String]) -> Result<Vec<f32>> {
    let cached = dir.join(format!("{}.f32", models::SIGLIP_VERSION));
    if let Ok(data) = fs::read(&cached)
        && data.len() == prompts.len() * EMBEDDING_SIZE * 4
    {
        let values: Vec<_> = data
            .as_chunks::<4>()
            .0
            .iter()
            .map(|bytes| f32::from_le_bytes(*bytes))
            .collect();
        if values.iter().all(|v| v.is_finite()) {
            return Ok(values);
        }
    }
    let values = encode_text(dir, prompts)?;
    let data: Vec<_> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
    apos::state_file::atomic_write(&cached, &data)?;
    Ok(values)
}

pub fn siglip(dir: &Path, paths: &[PathBuf]) -> Result<Vec<General>> {
    let prompts: Vec<_> = CATEGORIES
        .iter()
        .map(|(_, prompt)| *prompt)
        .chain(DETAILS.iter().map(|(_, _, prompt)| *prompt))
        .chain(ATTRIBUTES.iter().map(|(_, prompt)| *prompt))
        .chain(SEMANTICS.iter().map(|(_, _, prompt, _)| *prompt))
        .map(|prompt| format!("This is {}.", prompt.to_lowercase()))
        .collect();
    let text = prompt_embeddings(dir, &prompts)?;
    models::install(dir, "siglip-vision")?;
    let mut session = open_session(&dir.join(models::SIGLIP_VISION), false)?;
    let mut classified = Vec::new();
    for group in paths.chunks(4) {
        let images = group
            .iter()
            .map(|path| Ok(resize(&load(path)?, 224)))
            .collect::<Result<Vec<_>>>()?;
        let pixels: Vec<_> = images.iter().flat_map(nchw).collect();
        let out = session.run(ort::inputs!["pixel_values" => Tensor::from_array(([group.len(), 3, 224, 224], pixels))?])?;
        let embeddings = embeddings(&out, "pooler_output", group.len())?;
        for (vector, image) in embeddings.chunks_exact(EMBEDDING_SIZE).zip(&images) {
            let mut values = text.chunks_exact(EMBEDDING_SIZE).map(|prompt| {
                let cosine = vector.iter().zip(prompt).map(|(a, b)| a * b).sum::<f32>();
                cosine * SIGLIP_SCALE + SIGLIP_BIAS
            });
            let mut categories = Scores::new();
            for ((name, _), score) in CATEGORIES.iter().zip(&mut values) {
                categories
                    .entry(name.to_string())
                    .and_modify(|previous| *previous = previous.max(score))
                    .or_insert(score);
            }
            let details = DETAILS
                .iter()
                .zip(&mut values)
                .map(|((_, name, _), v)| (name.to_string(), v))
                .collect();
            let attributes = ATTRIBUTES
                .iter()
                .zip(&mut values)
                .map(|((name, _), v)| (name.to_string(), v))
                .collect();
            let semantic = SEMANTICS
                .iter()
                .zip(values)
                .map(|((_, _, prompt, _), v)| (prompt.to_string(), v))
                .collect();
            classified.push(General {
                categories,
                details,
                attributes,
                semantic,
                color: dominant_color(image).into(),
                embedding: vector.to_vec(),
            });
        }
    }
    Ok(classified)
}

pub fn text_embedding(dir: &Path, text: &str) -> Result<Vec<f32>> {
    encode_text(dir, &[text.trim().to_lowercase()])
}

#[derive(Deserialize)]
struct Labels {
    tags: Vec<String>,
    tags_split: Vec<(String, usize)>,
    category_best_threshold: Scores,
}

fn padded(image: &RgbImage) -> RgbImage {
    pad_square(
        image,
        1008,
        Rgb([0, 0, 0]),
        imageops::FilterType::CatmullRom,
    )
}

fn pad_square(
    image: &RgbImage,
    size: u32,
    color: Rgb<u8>,
    filter: imageops::FilterType,
) -> RgbImage {
    let ratio = f64::from(size) / f64::from(image.width().max(image.height()));
    let width = (f64::from(image.width()) * ratio).round().max(1.0) as u32;
    let height = (f64::from(image.height()) * ratio).round().max(1.0) as u32;
    let resized = imageops::resize(image, width, height, filter);
    let mut square = RgbImage::from_pixel(size, size, color);
    imageops::replace(
        &mut square,
        &resized,
        i64::from((size - width) / 2),
        i64::from((size - height) / 2),
    );
    square
}

#[derive(Deserialize)]
struct CamieMetadata {
    dataset_info: CamieDataset,
}

#[derive(Deserialize)]
struct CamieDataset {
    total_tags: usize,
    tag_mapping: CamieTags,
}

#[derive(Deserialize)]
struct CamieTags {
    idx_to_tag: BTreeMap<usize, String>,
    tag_to_category: BTreeMap<String, String>,
}

pub fn camie(dir: &Path, paths: &[PathBuf]) -> Result<Vec<Anime>> {
    models::install(dir, "camie")?;
    let mut session = open_session(&dir.join(models::CAMIE_MODEL), false)?;
    let metadata: CamieMetadata =
        serde_json::from_reader(fs::File::open(dir.join(models::CAMIE_LABELS))?)?;
    let labels = metadata.dataset_info.tag_mapping;
    let identities: Vec<_> = labels
        .idx_to_tag
        .iter()
        .filter_map(|(&index, tag)| {
            let category = labels.tag_to_category.get(tag)?.as_str();
            matches!(category, "character" | "copyright").then_some((index, tag, category))
        })
        .collect();

    let mut tag_view = |image: &RgbImage, evidence: &mut Anime| -> Result<()> {
        let square = pad_square(
            image,
            512,
            Rgb([124, 116, 104]),
            imageops::FilterType::Lanczos3,
        );
        let mean = [0.485, 0.456, 0.406];
        let std = [0.229, 0.224, 0.225];
        let pixels: Vec<_> = (0..3)
            .flat_map(|channel| {
                square.pixels().map(move |rgb| {
                    (f32::from(rgb[channel]) / 255.0 - mean[channel]) / std[channel]
                })
            })
            .collect();
        let out = session.run(ort::inputs![Tensor::from_array((
            [1, 3, 512, 512],
            pixels
        ))?])?;
        let (_, logits) = out
            .get("refined_predictions")
            .context("Camie output missing refined predictions")?
            .try_extract_tensor::<f32>()?;
        ensure!(
            logits.len() == metadata.dataset_info.total_tags,
            "unexpected Camie output size"
        );
        for &(index, tag, category) in &identities {
            let logit = *logits.get(index).context("invalid Camie tag index")?;
            ensure!(logit.is_finite(), "non-finite Camie prediction");
            let probability = 1.0 / (1.0 + (-logit).exp());
            if probability >= 0.30 {
                evidence
                    .tags
                    .entry(category.into())
                    .or_default()
                    .entry(tag.clone())
                    .and_modify(|previous| *previous = previous.max(probability))
                    .or_insert(probability);
            }
        }
        Ok(())
    };
    paths
        .iter()
        .map(|path| {
            let image = load(path)?;
            let mut evidence = Anime::default();
            tag_view(&image, &mut evidence)?;
            let short = image.width().min(image.height());
            if image.width().max(image.height()) as f32 / short as f32 >= 1.4 {
                // Wide compositions may have a small central character.
                let crop = imageops::crop_imm(
                    &image,
                    (image.width() - short) / 2,
                    (image.height() - short) / 2,
                    short,
                    short,
                )
                .to_image();
                tag_view(&crop, &mut evidence)?;
            }
            Ok(evidence)
        })
        .collect()
}

pub fn pixai(dir: &Path, paths: &[PathBuf], gpu_ready: Option<&Path>) -> Result<Vec<Anime>> {
    models::install(dir, "pixai")?;
    let coordinator = apos::gpu::Coordinator::for_current_user();
    let lease = if let Some(ready) = gpu_ready {
        let _request = coordinator.request_stash()?;
        let lease = loop {
            crate::power::require_ac()?;
            if let Some(lease) = coordinator.try_acquire_for_stash()? {
                break lease;
            }
            std::thread::sleep(std::time::Duration::from_millis(200));
        };
        fs::write(ready, [])?;
        Some(lease)
    } else {
        None
    };
    let mut session = open_session(&dir.join(models::PIXAI_MODEL), lease.is_some())?;
    let labels: Labels = serde_json::from_slice(&fs::read(dir.join(models::PIXAI_LABELS))?)?;
    ensure!(
        labels.tags.len()
            == labels
                .tags_split
                .iter()
                .map(|(_, count)| count)
                .sum::<usize>(),
        "invalid PixAI labels"
    );
    let mut tagged = Vec::with_capacity(paths.len());
    for path in paths {
        let pixels = nchw(&padded(&load(path)?));
        let out = session.run(
            ort::inputs!["pixel_values" => Tensor::from_array(([1, 3, 1008, 1008], pixels))?],
        )?;
        let (_, probs) = out
            .get("probs")
            .context("PixAI output missing probs")?
            .try_extract_tensor::<f32>()?;
        ensure!(
            probs.len() == labels.tags.len() && probs.iter().all(|v| v.is_finite()),
            "invalid PixAI probabilities"
        );
        let mut offset = 0;
        let mut result = Anime::default();
        for (group, count) in &labels.tags_split {
            let end = offset + count;
            let threshold = labels
                .category_best_threshold
                .get(group)
                .copied()
                .unwrap_or(0.17);
            let scores = labels.tags[offset..end]
                .iter()
                .zip(&probs[offset..end])
                .filter(|(_, score)| group == "rating" || **score >= threshold)
                .map(|(name, score)| (name.clone(), *score))
                .collect();
            result.tags.insert(group.clone(), scores);
            offset = end;
        }
        tagged.push(result);
        if lease.is_some() && coordinator.tutor_requested()? {
            break;
        }
    }
    Ok(tagged)
}

pub fn marqo(dir: &Path, paths: &[PathBuf]) -> Result<Vec<f32>> {
    models::install(dir, "marqo")?;
    let mut session = open_session(&dir.join(models::MARQO_MODEL), false)?;
    paths
        .iter()
        .map(|path| {
            let pixels = nchw(&resize(&load(path)?, 384));
            let out = session.run(
                ort::inputs!["pixel_values" => Tensor::from_array(([1, 3, 384, 384], pixels))?],
            )?;
            let (_, logits) = out
                .get("logits")
                .context("Marqo output missing logits")?
                .try_extract_tensor::<f32>()?;
            ensure!(
                logits.len() == 2 && logits.iter().all(|v| v.is_finite()),
                "invalid Marqo logits"
            );
            Ok(1.0 / (1.0 + (logits[1] - logits[0]).exp()))
        })
        .collect()
}

fn dominant_color(image: &RgbImage) -> &'static str {
    const COLORS: &[(&str, [i32; 3])] = &[
        ("black", [22, 22, 22]),
        ("gray", [122, 122, 122]),
        ("white", [231, 231, 231]),
        ("red", [176, 43, 45]),
        ("orange", [218, 124, 55]),
        ("yellow", [214, 199, 84]),
        ("green", [77, 132, 64]),
        ("cyan", [64, 155, 163]),
        ("blue", [60, 96, 172]),
        ("purple", [121, 75, 155]),
        ("pink", [204, 119, 156]),
        ("brown", [100, 67, 46]),
    ];
    let mut counts = [0; COLORS.len()];
    for pixel in image.pixels().step_by(8) {
        let nearest = COLORS.iter().enumerate().min_by_key(|(_, (_, rgb))| {
            rgb.iter()
                .zip(pixel.0)
                .map(|(&a, b)| (a - i32::from(b)).pow(2))
                .sum::<i32>()
        });
        if let Some((index, _)) = nearest {
            counts[index] += 1;
        }
    }
    COLORS[counts
        .iter()
        .enumerate()
        .max_by_key(|(_, count)| *count)
        .map_or(0, |(i, _)| i)]
    .0
}
