use std::path::Path;

use anyhow::Result;
use wabi::wallpaper::models::download_verified;

const SIGLIP: &str =
    "onnx-community/siglip2-base-patch16-224-ONNX/resolve/ba1f3b0843f24bc5417d38e19c37b287d719b2f4";
const PIXAI: &str =
    "nocturna/pixai-tagger-v1.0-onnx/resolve/2d0a6a9e85c0152212e07d0c6529bda4ccac21f4";
const MARQO: &str =
    "kasimtmc/nsfw-image-detection-384-onnx/resolve/8a2d1b7d93d38688c6f9a38767c16acd7de4280b";

pub const SIGLIP_VERSION: &str = "siglip2-base-224-int8-ba1f3b0-prompts6";
pub const PIXAI_VERSION: &str = "pixai-tagger-v1.0-fp16-2d0a6a9";
pub const MARQO_VERSION: &str = "marqo-nsfw-384-int8-8a2d1b7";

pub const SIGLIP_VISION: &str = "siglip-vision.onnx";
pub const SIGLIP_TEXT: &str = "siglip-text.onnx";
pub const SIGLIP_TOKENIZER: &str = "siglip-tokenizer.json";
pub const PIXAI_MODEL: &str = "pixai.onnx";
pub const PIXAI_LABELS: &str = "pixai-labels.json";
pub const MARQO_MODEL: &str = "marqo.onnx";

pub fn install(dir: &Path, stage: &str) -> Result<()> {
    let files = match stage {
        "siglip-vision" => &[(
            SIGLIP_VISION,
            SIGLIP,
            "onnx/vision_model_quantized.onnx",
            94_553_333,
            "5f2b401c1a4fc095702a5d45348e17ad46c4f87064085365b43c6e8eaa5c0070",
        )][..],
        "siglip-text" => &[
            (
                SIGLIP_TEXT,
                SIGLIP,
                "onnx/text_model_quantized.onnx",
                283_438_275,
                "3a0603d3a00c05a80a6ded4743c16aaac7b1e62cdcc7e362e7ce418659b96400",
            ),
            (
                SIGLIP_TOKENIZER,
                SIGLIP,
                "tokenizer.json",
                34_363_039,
                "cb9140fae3ac5122c972d37adf83e1248471a38147ad76f8215c8872c6fd8322",
            ),
        ][..],
        "pixai" => &[
            (
                PIXAI_MODEL,
                PIXAI,
                "model.onnx",
                982_084_976,
                "b92931bb37dc464697be6e79c963d4cb456dc260936e936a040b0a79845df31c",
            ),
            (
                PIXAI_LABELS,
                PIXAI,
                "config.json",
                693_918,
                "f8a19b38661c37dc5fd519f2137be70f6f897972021b4ebc17b7d35a0e27b9dd",
            ),
        ],
        "marqo" => &[(
            MARQO_MODEL,
            MARQO,
            "nsfw_vit_tiny_384_int8.onnx",
            6_661_897,
            "20cc99a8986320972273253325975203f2a647ca0010a1ac9c869a0dbb9eb77d",
        )],
        _ => anyhow::bail!("unknown model stage {stage}"),
    };
    for &(name, repo, file, size, hash) in files {
        download_verified(
            dir,
            name,
            &format!("https://huggingface.co/{repo}/{file}"),
            size,
            hash,
        )?;
    }
    Ok(())
}
