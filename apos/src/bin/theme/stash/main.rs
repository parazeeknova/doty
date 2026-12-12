mod activity;
mod duplicates;
mod files;
mod gallery;
mod identity;
mod index;
mod inference;
mod models;
mod notices;
mod pipeline;
mod policy;
mod power;
mod wallhaven;

use std::env;
use std::fs::{self, File, OpenOptions};
use std::path::PathBuf;
use std::process::Command;

use anyhow::{Context, Result, bail, ensure};
use apos::wallpaper::stash_index::database_path;

struct Settings {
    inbox: PathBuf,
    stash: PathBuf,
    database: PathBuf,
    models: PathBuf,
    marqo: bool,
    camie: bool,
    cuda: bool,
}

impl Settings {
    fn read() -> Self {
        let home = apos::home_dir();
        let data = path("XDG_DATA_HOME", home.join(".local/share"));
        Self {
            inbox: path("WALLPAPER_STASH_INPUT", home.join("Downloads/Input")),
            stash: path("WALLPAPER_STASH_OUTPUT", home.join("Pictures/Stash")),
            database: database_path(),
            models: path(
                "WALLPAPER_STASH_MODELS",
                data.join("apos/wallpaper-stash/models"),
            ),
            marqo: env::var("STASH_MARQO").as_deref() != Ok("0"),
            camie: env::var("STASH_CAMIE").as_deref() != Ok("0"),
            cuda: env::var_os("STASH_ORT_CUDA").is_some(),
        }
    }

    fn lock(&self) -> Result<File> {
        self.lock_file("pipeline.lock")
    }

    fn lock_import(&self) -> Result<File> {
        self.lock_file("import.lock")
    }

    fn lock_file(&self, name: &str) -> Result<File> {
        let directory = self.database.parent().context("missing state directory")?;
        fs::create_dir_all(directory)?;
        let file = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(false)
            .open(directory.join(name))?;
        file.lock()?;
        Ok(file)
    }

    fn initialize(&mut self) -> Result<()> {
        for directory in [&self.inbox, &self.stash] {
            ensure!(
                directory.is_absolute(),
                "inbox and stash must be absolute paths"
            );
            fs::create_dir_all(directory)?;
        }
        self.inbox = self.inbox.canonicalize()?;
        self.stash = self.stash.canonicalize()?;
        ensure!(
            !self.inbox.starts_with(&self.stash) && !self.stash.starts_with(&self.inbox),
            "inbox and stash must be separate directory trees"
        );
        for category in [
            "Anime",
            "Paintings",
            "Nature",
            "Photography",
            "Abstract",
            "Other",
            "Review",
        ] {
            fs::create_dir_all(self.stash.join(category))?;
        }
        Ok(())
    }
}

fn path(variable: &str, fallback: PathBuf) -> PathBuf {
    env::var_os(variable).map(PathBuf::from).unwrap_or(fallback)
}

fn usage() {
    println!("wallpaper-stash <watch|once|retry|add-wallhaven|models|list|show|find|search|similar|duplicates|cleanup-duplicates|gallery|pick|rotate|copy|open|undo|reclassify|confirm-identity>
  watch               Watch the inbox and process settled downloads
  once                Process settled files and exit
  retry               Retry queued imports and report the result
  add-wallhaven ID [TITLE]
                     Download a Wallhaven original and queue it with source tags
  activity [watch|thumbnails]
                     Report active downloads and inbox processing
  models              Download and verify the enabled models
  audit-ratings [--apply]
                     Recheck existing anime ratings with Marqo and optionally update the index
  list                List indexed images and IDs
  show ID             Print dimensions, paths, scores, and model versions
  find TERM...        Match all metadata terms, including character names
  search TEXT         Search using SigLIP text and image embeddings
  similar ID          Find semantically similar images
  duplicates          Index the library and report exact and near duplicates
  cleanup-duplicates [--apply]
                     Preview exact duplicates, or move them to Trash with --apply
  gallery             Browse with separate NSFW and Unrated filters, parallel thumbnails, and live updates in Quickshell
  gallery copy KEY    Copy a desktop wallpaper to ~/Pictures/Wallpapers
  gallery mark-nsfw KEY
                     Mark a Stash image NSFW and move it to its NSFW folder
  gallery trash KEY   Move a gallery file to Trash
  gallery watch       Refresh when gallery sources change or the watcher reconnects
  pick [CATEGORY]     Print an eligible desktop wallpaper path
  rotate [CATEGORY]   Apply an eligible wallpaper through Apostrophe's setter
  copy ID             Copy a safe desktop wallpaper to modules/backgrounds
  open ID             Open the folder containing an indexed image
  undo ID             Restore the original file name and location
  reclassify ID       Return an image to the inbox for classification
  confirm-identity ID FRANCHISE [CHARACTER]
                     Record a verified identity and use it as a local reference

  A sidecar named image.ext.json can supply tag_string_copyright and tag_string_character.");
}

fn id(args: &[String]) -> Result<i64> {
    ensure!(args.len() == 1, "provide exactly one image ID");
    Ok(args[0].parse()?)
}

fn execute() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    let command = args.first().map_or("--help", String::as_str);
    let values = args.get(1..).unwrap_or_default();
    let mut settings = Settings::read();
    match command {
        "--help" | "-h" | "help" => usage(),
        "activity" => activity::run(&settings, values)?,
        "add-wallhaven" => {
            ensure!(
                (1..=2).contains(&values.len()),
                "provide a Wallhaven ID and optional title"
            );
            match wallhaven::enqueue(&settings, &values[0], values.get(1).map(String::as_str)) {
                Ok(path) => println!("{}", path.display()),
                Err(error) => {
                    notices::wallhaven_failed(&format!("{error:#}"));
                    return Err(error);
                }
            }
        }
        "watch" | "once" | "retry" => {
            let result = settings
                .initialize()
                .and_then(|()| pipeline::watch(&settings, command != "watch"));
            if let Err(error) = &result
                && !error.is::<pipeline::ReportedFailure>()
                && !error.is::<power::AcRequired>()
            {
                notices::failure(
                    "Wallpaper import failed",
                    &format!("{error:#}"),
                    "retry",
                    None,
                );
            }
            result?;
        }
        "gallery" => gallery::run(&mut settings, values)?,
        "audit-ratings" => {
            ensure!(
                values.is_empty() || values == ["--apply"],
                "use audit-ratings [--apply]"
            );
            let _lock = settings.lock()?;
            pipeline::audit_ratings(
                &settings,
                &index::open(&settings.database)?,
                !values.is_empty(),
            )?;
        }
        "confirm-identity" => {
            ensure!(
                (2..=3).contains(&values.len()),
                "provide an image ID, franchise and optional character"
            );
            let id = values[0].parse()?;
            let identity = identity::Identity::new(
                &values[1],
                values.get(2).map(String::as_str),
                identity::Origin::Confirmed,
            )?;
            let _lock = settings.lock()?;
            index::confirm_identity(&index::open(&settings.database)?, id, &identity)?;
        }
        "models" => {
            let _lock = settings.lock()?;
            pipeline::download_models()?;
        }
        "__worker" => pipeline::worker(&settings, values)?,
        "copy" | "open" | "open-dotfiles" | "open-stash" => {
            let image_id = if matches!(command, "open-dotfiles" | "open-stash") {
                None
            } else {
                Some(id(values)?)
            };
            let library = apos::dotfiles_dir().join("modules/backgrounds");
            let result = (|| -> Result<()> {
                if command == "open-stash" {
                    return open_folder(&settings.stash);
                }
                if command == "open-dotfiles" {
                    return open_folder(&library);
                }
                let id = image_id.context("missing image ID")?;
                let db = index::open(&settings.database)?;
                if command == "copy" {
                    let path = index::copy_to_apos(&db, id, &library)?;
                    notices::copied(id, &path);
                    println!("{}", path.display());
                } else {
                    let path = index::saved_path(&db, id)?;
                    open_folder(path.parent().context("missing wallpaper folder")?)?;
                }
                Ok(())
            })();
            if let Err(error) = &result {
                let title = if command == "copy" {
                    "Could not copy wallpaper"
                } else {
                    "Could not open wallpaper folder"
                };
                notices::failure(title, &format!("{error:#}"), command, image_id);
            }
            result?;
        }
        "cleanup-duplicates" => {
            ensure!(
                values.is_empty() || values == ["--apply"],
                "use cleanup-duplicates [--apply]"
            );
            let _lock = settings.lock()?;
            let db = index::open(&settings.database)?;
            index::cleanup_exact_duplicates(&db, &settings.stash, !values.is_empty())?;
        }
        "duplicates" => {
            power::watch(None)?;
            power::require_ac()?;
            let _lock = settings.lock()?;
            let db = index::open(&settings.database)?;
            index::duplicate_report(&db)?;
        }
        "list" | "show" | "find" | "search" | "similar" | "pick" | "rotate" | "undo"
        | "reclassify" => {
            let db = index::open(&settings.database)?;
            match command {
                "list" | "find" => index::list(&db, values)?,
                "show" => index::show(&db, id(values)?)?,
                "search" => {
                    let _lock = settings.lock()?;
                    let text = values.join(" ");
                    ensure!(!text.trim().is_empty(), "provide a text query");
                    let embedding = pipeline::text_embedding(&text)?;
                    index::nearest(&db, &embedding, models::SIGLIP_VERSION, None)?;
                }
                "similar" => index::similar(&db, id(values)?)?,
                "pick" | "rotate" => {
                    if command == "rotate" && !power::on_ac() {
                        return Ok(());
                    }
                    ensure!(values.len() <= 1, "provide at most one category");
                    let current =
                        apos::read_trimmed(&apos::home_dir().join(".cache/last_wallpaper"));
                    let path = index::pick(
                        &db,
                        values.first().map_or("", String::as_str),
                        current.as_deref().map(std::ffi::OsStr::new),
                    )?;
                    if command == "rotate" {
                        let setter = apos::dotfiles_dir().join("modules/scripts/set_wallpaper");
                        ensure!(
                            Command::new(setter)
                                .arg("--commit")
                                .arg(&path)
                                .status()?
                                .success(),
                            "wallpaper setter failed"
                        );
                    }
                    println!("{}", path.display());
                }
                _ => {
                    let _lock = settings.lock()?;
                    index::recover(&db)?;
                    index::restore(&db, id(values)?, command == "reclassify")?;
                }
            }
        }
        _ => bail!("unknown command {command}; run wallpaper-stash --help"),
    }
    Ok(())
}

fn open_folder(folder: &std::path::Path) -> Result<()> {
    ensure!(
        folder.is_dir(),
        "folder is unavailable: {}",
        folder.display()
    );
    ensure!(
        Command::new("xdg-open").arg(folder).status()?.success(),
        "file manager could not open {}",
        folder.display()
    );
    Ok(())
}

fn main() {
    if let Err(error) = execute() {
        eprintln!("wallpaper-stash: {error:#}");
        std::process::exit(1);
    }
}
