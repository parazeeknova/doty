use crate::state_file::{atomic_write_json, read_json};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::HashSet;
use std::fs::{self, OpenOptions};
use std::io;
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

/// Active notifications remain in Active for 4 hours after toast expiry before moving to History.
pub const ACTIVE_TTL_SECS: f64 = 4.0 * 3600.0;
/// History notifications are retained for 24 hours before automatic cleanup.
pub const HISTORY_TTL_SECS: f64 = 86400.0;
pub const MAX_ACTIVE: usize = 100;
pub const MAX_HISTORY: usize = 100;

#[derive(Debug, Clone, Serialize, Deserialize, Default, PartialEq, Eq)]
pub struct QuietState {
    #[serde(default)]
    pub dnd: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct NotifRecord {
    #[serde(default)]
    pub key: String,
    #[serde(rename = "originalId", alias = "id", default)]
    pub original_id: i64,
    #[serde(default)]
    pub app: String,
    #[serde(rename = "appIcon", alias = "app_icon", default)]
    pub app_icon: String,
    #[serde(default)]
    pub summary: String,
    #[serde(default)]
    pub body: String,
    #[serde(rename = "rawBody", default)]
    pub raw_body: String,
    #[serde(default)]
    pub source: String,
    #[serde(default)]
    pub glyph: String,
    #[serde(default)]
    pub image: String,
    #[serde(default)]
    pub code: String,
    #[serde(default)]
    pub codes: String,
    #[serde(default)]
    pub link: String,
    #[serde(default = "default_urgency")]
    pub urgency: Value,
    #[serde(default)]
    pub ts: f64,
    #[serde(default)]
    pub restored_ts: f64,
    #[serde(default)]
    pub closed_ts: f64,
    #[serde(default)]
    pub closed_reason: String,
    #[serde(rename = "toastExpired", default)]
    pub toast_expired: bool,
    #[serde(default)]
    pub sticky: bool,
    #[serde(flatten)]
    pub extra: Map<String, Value>,
}

fn default_urgency() -> Value {
    Value::from(1)
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct StoreSnapshot {
    pub live: Vec<NotifRecord>,
    pub history: Vec<NotifRecord>,
    pub quiet: QuietState,
}

#[derive(Debug, Clone, Deserialize, Default)]
pub struct WriteRequest {
    pub live: Option<Vec<NotifRecord>>,
    pub history: Option<Vec<NotifRecord>>,
    pub quiet: Option<QuietState>,
}

struct FileLock {
    _file: fs::File,
}

impl FileLock {
    fn acquire(dir: &Path) -> io::Result<Self> {
        fs::create_dir_all(dir)?;
        let file = OpenOptions::new()
            .create(true)
            .read(true)
            .write(true)
            .truncate(false)
            .open(dir.join(".lock"))?;
        let rc = unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) };
        if rc != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(Self { _file: file })
    }
}

pub fn default_state_dir() -> PathBuf {
    crate::home_dir()
        .join(".local")
        .join("state")
        .join("apos")
        .join("notifications")
}

pub fn now_secs() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
}

pub fn active_timestamp(record: &NotifRecord) -> f64 {
    record.ts.max(record.restored_ts)
}

fn sanitize_record(record: &mut NotifRecord, now_sec: f64) {
    if record.ts <= 0.0 {
        record.ts = now_sec;
    }
    if record.image.starts_with("image://qsimage/") {
        record.image.clear();
    }
    if !record.code.is_empty()
        || (record.summary == "Verification notification" && record.body == "[redacted]")
    {
        record.summary = "Verification notification".to_string();
        record.body = "[redacted]".to_string();
        record.raw_body = "[redacted]".to_string();
        record.code.clear();
        record.codes.clear();
        record.image.clear();
        record.extra.remove("senderPid");
        record.extra.remove("execArgv");
        record.extra.remove("execActions");
        record.extra.remove("actionsJson");
        record.extra.remove("bodyRich");
        record.extra.remove("bodyLine");
    }
}

fn dedupe_prepend(history: &mut Vec<NotifRecord>, item: NotifRecord) {
    history.retain(|entry| entry.key != item.key);
    history.insert(0, item);
}

/// Moves aged-out active entries (>= 4h) into history and removes history entries (>= 24h).
/// Returns `(live_changed, history_changed)`.
pub fn prune_state(
    live: &mut Vec<NotifRecord>,
    history: &mut Vec<NotifRecord>,
    now_sec: f64,
) -> (bool, bool) {
    let mut live_changed = false;
    let mut history_changed = false;

    let mut kept_live = Vec::with_capacity(live.len());
    let mut aged_out = Vec::new();
    let mut seen_live = HashSet::new();

    for mut rec in live.drain(..) {
        if rec.key.is_empty() || !seen_live.insert(rec.key.clone()) {
            live_changed = true;
            continue;
        }
        let age = now_sec - active_timestamp(&rec);
        let expired_active = rec.ts > 0.0 && age >= ACTIVE_TTL_SECS;
        if expired_active {
            rec.toast_expired = false;
            rec.closed_ts = now_sec;
            if rec.closed_reason.is_empty() {
                rec.closed_reason = "expired".to_string();
            }
            sanitize_record(&mut rec, now_sec);
            aged_out.push(rec);
            live_changed = true;
        } else {
            kept_live.push(rec);
        }
    }

    if kept_live.len() > MAX_ACTIVE {
        kept_live.truncate(MAX_ACTIVE);
        live_changed = true;
    }
    *live = kept_live;

    for item in aged_out.into_iter().rev() {
        dedupe_prepend(history, item);
        history_changed = true;
    }

    let orig_hist_len = history.len();
    let mut seen_hist = HashSet::new();
    history.retain(|entry| {
        if entry.key.is_empty() && entry.summary.is_empty() {
            return false;
        }
        if !entry.key.is_empty() && !seen_hist.insert(entry.key.clone()) {
            return false;
        }
        let closed_at = if entry.closed_ts > 0.0 {
            entry.closed_ts
        } else if entry.ts > 0.0 {
            entry.ts
        } else {
            now_sec
        };
        (now_sec - closed_at) < HISTORY_TTL_SECS
    });
    if history.len() != orig_hist_len {
        history_changed = true;
    }
    if history.len() > MAX_HISTORY {
        history.truncate(MAX_HISTORY);
        history_changed = true;
    }

    (live_changed, history_changed)
}

fn read_state_unlocked(dir: &Path) -> StoreSnapshot {
    let live: Vec<NotifRecord> = read_json(&dir.join("live.json")).unwrap_or_default();
    let history: Vec<NotifRecord> = read_json(&dir.join("history.json")).unwrap_or_default();
    let quiet: QuietState = read_json(&dir.join("quiet.json")).unwrap_or_default();
    StoreSnapshot {
        live,
        history,
        quiet,
    }
}

pub fn load_and_prune(dir: &Path, persist_if_changed: bool) -> io::Result<StoreSnapshot> {
    let _lock = FileLock::acquire(dir)?;
    let mut state = read_state_unlocked(dir);
    let now_sec = now_secs();
    let (live_changed, history_changed) =
        prune_state(&mut state.live, &mut state.history, now_sec);

    if persist_if_changed {
        if live_changed {
            atomic_write_json(&dir.join("live.json"), &state.live)?;
        }
        if history_changed {
            atomic_write_json(&dir.join("history.json"), &state.history)?;
        }
    }

    Ok(state)
}

pub fn commit_and_prune(dir: &Path, req: WriteRequest) -> io::Result<StoreSnapshot> {
    let _lock = FileLock::acquire(dir)?;
    let mut state = read_state_unlocked(dir);
    let now_sec = now_secs();

    let mut write_live = req.live.is_some();
    let mut write_history = req.history.is_some();
    let write_quiet = req.quiet.is_some();

    if let Some(mut live) = req.live {
        for item in &mut live {
            sanitize_record(item, now_sec);
        }
        state.live = live;
    }
    if let Some(mut history) = req.history {
        for item in &mut history {
            item.toast_expired = false;
            if item.closed_ts <= 0.0 {
                item.closed_ts = now_sec;
            }
            if item.closed_reason.is_empty() {
                item.closed_reason = "dismissed".to_string();
            }
            sanitize_record(item, now_sec);
        }
        state.history = history;
    }
    if let Some(quiet) = req.quiet {
        state.quiet = quiet;
    }

    let (live_pruned, hist_pruned) = prune_state(&mut state.live, &mut state.history, now_sec);
    write_live |= live_pruned;
    write_history |= hist_pruned;

    if write_live {
        atomic_write_json(&dir.join("live.json"), &state.live)?;
    }
    if write_history {
        atomic_write_json(&dir.join("history.json"), &state.history)?;
    }
    if write_quiet {
        atomic_write_json(&dir.join("quiet.json"), &state.quiet)?;
    }

    Ok(state)
}

pub fn format_age(ts_sec: f64, now_sec: f64) -> String {
    if ts_sec <= 0.0 {
        return String::new();
    }
    let elapsed = (now_sec - ts_sec).max(0.0);
    if elapsed < 60.0 {
        "now".to_string()
    } else if elapsed < 3600.0 {
        format!("{}m", (elapsed / 60.0).round() as u64)
    } else if elapsed < 86400.0 {
        format!("{}h", (elapsed / 3600.0).floor() as u64)
    } else {
        format!("{}d", (elapsed / 86400.0).floor() as u64)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(key: &str, ts: f64) -> NotifRecord {
        NotifRecord {
            key: key.to_string(),
            original_id: 1,
            app: "kitty".to_string(),
            summary: format!("Summary {key}"),
            body: format!("Body {key}"),
            ts,
            ..Default::default()
        }
    }

    #[test]
    fn keeps_recent_active_and_moves_after_four_hours() {
        let now = 1_700_000_000.0;
        let mut recent = sample("recent", now - 3600.0);
        recent.toast_expired = true;
        let mut old = sample("old", now - ACTIVE_TTL_SECS - 10.0);
        old.toast_expired = true;

        let mut live = vec![recent, old];
        let mut history = Vec::new();
        let (lc, hc) = prune_state(&mut live, &mut history, now);

        assert!(lc);
        assert!(hc);
        assert_eq!(live.len(), 1);
        assert_eq!(live[0].key, "recent");
        assert_eq!(history.len(), 1);
        assert_eq!(history[0].key, "old");
        assert_eq!(history[0].closed_reason, "expired");
    }

    #[test]
    fn restored_ts_keeps_item_active_after_original_age() {
        let now = 1_700_000_000.0;
        let mut rec = sample("restored", now - ACTIVE_TTL_SECS - 600.0);
        rec.toast_expired = true;
        rec.restored_ts = now - 60.0;

        let mut live = vec![rec];
        let mut history = Vec::new();
        prune_state(&mut live, &mut history, now);

        assert_eq!(live.len(), 1);
        assert!(history.is_empty());
    }

    #[test]
    fn prunes_history_older_than_one_day() {
        let now = 1_700_000_000.0;
        let mut fresh = sample("fresh_h", now - 7200.0);
        fresh.closed_ts = now - 3600.0;
        let mut stale = sample("stale_h", now - HISTORY_TTL_SECS - 100.0);
        stale.closed_ts = now - HISTORY_TTL_SECS - 5.0;

        let mut live = Vec::new();
        let mut history = vec![fresh, stale];
        let (_, hc) = prune_state(&mut live, &mut history, now);

        assert!(hc);
        assert_eq!(history.len(), 1);
        assert_eq!(history[0].key, "fresh_h");
    }

    #[test]
    fn redacts_otp_records_on_sanitize() {
        let now = 1_700_000_000.0;
        let mut otp = sample("otp1", now);
        otp.code = "482910".to_string();
        otp.body = "Your OTP code is 482910".to_string();
        otp.extra.insert("senderPid".to_string(), Value::from(42));
        sanitize_record(&mut otp, now);

        assert_eq!(otp.summary, "Verification notification");
        assert_eq!(otp.body, "[redacted]");
        assert!(otp.code.is_empty());
        assert!(!otp.extra.contains_key("senderPid"));
    }

    #[test]
    fn commit_and_load_roundtrip_under_lock() {
        let dir = tempfile::tempdir().expect("tempdir");
        let now = now_secs();
        let mut rec = sample("k1", now - 10.0);
        rec.toast_expired = true;
        let saved = commit_and_prune(
            dir.path(),
            WriteRequest {
                live: Some(vec![rec]),
                history: Some(vec![]),
                quiet: Some(QuietState { dnd: true }),
            },
        )
        .expect("commit");
        assert_eq!(saved.live.len(), 1);
        assert!(saved.quiet.dnd);

        let loaded = load_and_prune(dir.path(), false).expect("load");
        assert_eq!(loaded.live.len(), 1);
        assert_eq!(loaded.live[0].key, "k1");
        assert!(loaded.quiet.dnd);
    }
}
