use std::{
    fs,
    os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt},
    path::Path,
    sync::mpsc,
    thread,
};

use anyhow::{Context, Result};
use rusqlite::{Connection, params};

use crate::{
    extras::email_address,
    feedback,
    predictor::{PersonalWords, learnable, valid_phrase_context},
    tone::Tone,
};

const LIMIT: i64 = 3_000;

pub struct Storage(mpsc::SyncSender<(String, String, u32)>);

pub fn learnable_entry(previous: &str, word: &str) -> bool {
    (previous == "@email" && email_address(word))
        || (previous == "@ignore" && (learnable(word) || email_address(word)))
        || (learnable(word)
            && (previous.is_empty()
                || learnable(previous)
                || previous.strip_prefix("@fix:").is_some_and(learnable)
                || previous
                    .strip_prefix("@phrase:")
                    .is_some_and(valid_phrase_context)
                || Tone::from_key(previous).is_some()))
        || feedback::can_record(previous, word)
}

fn open(path: &Path) -> Result<Connection> {
    let dir = path
        .parent()
        .context("Personal dictionary requires a parent directory")?;
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir)?;
    let file = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(path)?;
    file.set_permissions(fs::Permissions::from_mode(0o600))?;
    let db = Connection::open(path)?;
    db.busy_timeout(std::time::Duration::from_millis(500))?;
    db.execute_batch(
        "PRAGMA journal_mode=WAL;
         CREATE TABLE IF NOT EXISTS learned (
             previous TEXT NOT NULL,
             word TEXT NOT NULL,
             count INTEGER NOT NULL,
             updated INTEGER NOT NULL,
             PRIMARY KEY (previous, word)
         ) WITHOUT ROWID;",
    )?;
    Ok(db)
}

impl Storage {
    pub fn start(path: &Path) -> Result<(Self, PersonalWords)> {
        let mut db = open(path)?;
        let mut words = PersonalWords::default();
        {
            let mut query = db.prepare(
                "SELECT previous, word, max(1, count / (1 + max(0, unixepoch() - updated) / 2592000))
                 FROM learned ORDER BY updated DESC, previous, word",
            )?;
            let entries = query.query_map([], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, u32>(2)?,
                ))
            })?;
            for entry in entries {
                let (previous, word, count) = entry?;
                if learnable_entry(&previous, &word) {
                    words.add(&previous, &word, count);
                }
            }
        }

        let (sender, receiver) = mpsc::sync_channel::<(String, String, u32)>(128);
        thread::Builder::new().name("caret-personalization".into()).spawn(move || {
            while let Ok(first) = receiver.recv() {
                let write = (|| -> rusqlite::Result<()> {
                    let tx = db.transaction()?;
                    {
                        let mut upsert = tx.prepare_cached(
                            "INSERT INTO learned VALUES (?1, ?2, ?3, unixepoch())
                             ON CONFLICT(previous, word) DO UPDATE SET
                               count = min(100, max(1, count / (1 + max(0, unixepoch() - updated) / 2592000)) + excluded.count),
                               updated = unixepoch()",
                        )?;
                        let mut forget = tx.prepare_cached(
                            "DELETE FROM learned WHERE previous != '@ignore' AND (
                               lower(word) = ?1 OR previous IN (?1, '@fix:' || ?1, '@tone:formal:' || ?1, '@tone:casual:' || ?1)
                               OR (previous LIKE '@phrase:%'
                                   AND instr(' ' || substr(previous, 9) || ' ', ' ' || ?1 || ' ') > 0)
                               OR (previous GLOB '@choice:*'
                                   AND instr(substr(previous, 9), ':' || ?1 || ':') > 0)
                             )",
                        )?;
                        for (previous, word, weight) in std::iter::once(first).chain(receiver.try_iter().take(63)) {
                            if previous == "@ignore" {
                                forget.execute([&word])?;
                            }
                            upsert.execute(params![previous, word, weight])?;
                        }
                    }
                    tx.execute(
                        "DELETE FROM learned WHERE (previous, word) IN (
                           SELECT previous, word FROM (
                             SELECT previous, word, bucket, row_number() OVER (
                               PARTITION BY bucket
                               ORDER BY updated DESC, count DESC, previous, word
                             ) AS position FROM (
                               SELECT *, CASE
                                 WHEN previous IN ('@email', '@ignore') THEN previous
                                 WHEN previous GLOB '@tone:formal:*' THEN '@tone:formal'
                                 WHEN previous GLOB '@tone:casual:*' THEN '@tone:casual'
                                 WHEN previous GLOB '@choice:*' THEN '@choice'
                                 ELSE ''
                               END AS bucket FROM learned
                             )
                           ) WHERE position > CASE bucket
                             WHEN '@email' THEN 128 WHEN '@ignore' THEN 256
                             WHEN '@tone:formal' THEN 1000 WHEN '@tone:casual' THEN 1000
                             WHEN '@choice' THEN 1000
                             ELSE ?1 END
                         )", [LIMIT],
                    )?;
                    tx.commit()
                })();
                if let Err(error) = write {
                    eprintln!("Personal dictionary write failed: {}", error.sqlite_error_code().map_or("other", |_| "SQLite"));
                }
            }
        })?;
        Ok((Self(sender), words))
    }

    pub fn record(&self, previous: &str, word: &str) {
        self.record_weighted(previous, word, 1);
    }

    pub fn record_weighted(&self, previous: &str, word: &str, weight: u32) {
        let value = if previous == "@email" {
            word.to_owned()
        } else {
            word.to_lowercase()
        };
        let _ = self.0.try_send((previous.to_owned(), value, weight));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::predictor::{Predictor, Request, Surrounding};
    use std::time::{Duration, Instant};

    #[test]
    fn learned_words_survive_reopening_the_database() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("private").join("words.db");
        let (storage, _) = Storage::start(&path)?;
        storage.record("welcome", "dotyword");
        drop(storage);

        let deadline = Instant::now() + Duration::from_secs(2);
        let db = Connection::open(&path)?;
        loop {
            let count: i64 = db.query_row(
                "SELECT count(*) FROM learned WHERE word = 'dotyword'",
                [],
                |row| row.get(0),
            )?;
            if count == 1 {
                break;
            }
            assert!(
                Instant::now() < deadline,
                "The personalization writer did not flush the queued word"
            );
            thread::sleep(Duration::from_millis(10));
        }
        let (_storage, learned) = Storage::start(&path)?;
        let text = "welcome doty";
        let snapshot = Surrounding {
            text: text.into(),
            cursor: text.len(),
            anchor: text.len(),
        };
        let slots = Predictor::new().predict(&Request::new(&snapshot).unwrap(), &learned);
        assert_eq!(slots[1].as_ref().unwrap().label, "dotyword");
        assert_eq!(fs::metadata(path)?.permissions().mode() & 0o777, 0o600);
        Ok(())
    }

    #[test]
    fn tone_profiles_and_completion_preferences_survive_restart() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("words.db");
        let (storage, _) = Storage::start(&path)?;
        for (tone, word) in [(Tone::Formal, "zemreview"), (Tone::Casual, "zembuddy")] {
            storage.record_weighted(&tone.key("file").unwrap(), word, 2);
        }
        let key = crate::feedback::key(Tone::Neutral, "", "kel");
        storage.record(&key, "kela");
        storage.record(&key, "kela");
        drop(storage);

        let db = Connection::open(&path)?;
        let deadline = Instant::now() + Duration::from_secs(2);
        while db.query_row(
            "SELECT COALESCE(sum(count), 0) FROM learned WHERE previous GLOB '@tone:*' OR previous GLOB '@choice:*'",
            [],
            |row| row.get::<_, i64>(0),
        )? != 6
        {
            assert!(Instant::now() < deadline, "Tone preferences were not saved");
            thread::sleep(Duration::from_millis(10));
        }
        let (_storage, learned) = Storage::start(&path)?;
        assert!(learned.preferred_completion(Tone::Neutral, "", "kel", "kela"));
        let predictor = Predictor::new();
        for (draft, word) in [
            ("Dear Priya, please file zem", "zemreview"),
            ("arey yaar kya file zem", "zembuddy"),
        ] {
            let snapshot = Surrounding {
                text: draft.into(),
                cursor: draft.len(),
                anchor: draft.len(),
            };
            let result = predictor.predict(&Request::new(&snapshot).unwrap(), &learned);
            assert_eq!(result[1].as_ref().unwrap().label, word);
        }
        Ok(())
    }
}
