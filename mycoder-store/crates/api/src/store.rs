//! File-backed account store: hashed API keys and an append-only ledger.
//!
//! Balances are derived from the ledger and rebuilt on startup. A single
//! process-wide mutex makes "check idempotency, append, update balance"
//! atomic for this deployment shape.

use std::collections::{HashMap, HashSet, VecDeque};
use std::fmt;
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::util::{constant_time_eq, now_secs, random_hex, sha256_hex};

/// Id of the embedded demo/check key. It is never issued over the API and
/// never persisted: `authenticate` recognises it in memory on every boot.
pub const EMBEDDED_CHECK_KEY_ID: &str = "key_embedded_check";

/// SHA-256 of the embedded check key's plaintext (the plaintext itself is
/// deliberately not in the binary; the store only ever holds hashes).
/// This key exists so anyone can paste it into `/check` and exercise the
/// real `/v1/models` call. It is locked at $0: the store rejects every
/// ledger append for it, so it can neither be topped up nor charged.
const EMBEDDED_CHECK_KEY_HASH: &str =
    "53e78f3689bead65568a4a05de2f0dacbfd2c7df76d74403113acacdd8b91476";

/// The synthetic record returned for the embedded check key.
fn embedded_check_record() -> KeyRecord {
    KeyRecord {
        id: EMBEDDED_CHECK_KEY_ID.to_string(),
        name: "embedded check key ($0, read-only)".to_string(),
        hash: EMBEDDED_CHECK_KEY_HASH.to_string(),
        prefix: "mc_live_26d2".to_string(),
        created_at: 0,
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct KeyRecord {
    pub id: String,
    pub name: String,
    /// SHA-256 of the plaintext key. The plaintext is never stored.
    pub hash: String,
    /// Display prefix, e.g. `mc_live_ab12`.
    pub prefix: String,
    pub created_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LedgerEntry {
    pub id: u64,
    pub key_id: String,
    /// `topup`, `usage`, `refund` or `adjustment`.
    pub kind: String,
    /// Signed micro-USD: positive credit, negative charge.
    pub amount_micro: i64,
    pub balance_after: i64,
    #[serde(default)]
    pub idempotency_key: Option<String>,
    #[serde(default)]
    pub meta: Value,
    pub created_at: u64,
}

#[derive(Debug)]
pub enum StoreError {
    Io(std::io::Error),
    Json(serde_json::Error),
    Duplicate,
    KeyNotFound,
    Lock,
    /// The embedded check key is read-only: no top-ups, no charges, ever.
    ProtectedKey,
}

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            StoreError::Io(err) => write!(f, "store io: {err}"),
            StoreError::Json(err) => write!(f, "store json: {err}"),
            StoreError::Duplicate => write!(f, "duplicate idempotency key"),
            StoreError::KeyNotFound => write!(f, "api key not found"),
            StoreError::Lock => write!(f, "store lock poisoned"),
            StoreError::ProtectedKey => {
                write!(f, "embedded check key is read-only and always $0")
            }
        }
    }
}

impl std::error::Error for StoreError {}

impl From<std::io::Error> for StoreError {
    fn from(value: std::io::Error) -> Self {
        StoreError::Io(value)
    }
}

impl From<serde_json::Error> for StoreError {
    fn from(value: serde_json::Error) -> Self {
        StoreError::Json(value)
    }
}

#[derive(Default)]
struct Inner {
    keys: Vec<KeyRecord>,
    by_hash: HashMap<String, String>,
    by_id: HashMap<String, KeyRecord>,
    balances: HashMap<String, i64>,
    /// The newest entries of each key, at most `RECENT_PER_KEY`. The full
    /// history stays on disk only, so memory and `/v1/usage` no longer grow
    /// with the whole ledger (audit 2026-12-11, F62).
    recent: HashMap<String, VecDeque<LedgerEntry>>,
    idempotency: HashSet<String>,
    next_ledger_id: u64,
}

/// How many entries per key `recent` can return (`/v1/usage` asks for 50).
const RECENT_PER_KEY: usize = 100;

impl Inner {
    fn remember(&mut self, entry: LedgerEntry) {
        let entries = self.recent.entry(entry.key_id.clone()).or_default();
        entries.push_back(entry);
        if entries.len() > RECENT_PER_KEY {
            entries.pop_front();
        }
    }
}

#[derive(Clone)]
pub struct Store {
    inner: Arc<Mutex<Inner>>,
    keys_path: PathBuf,
    ledger_path: PathBuf,
}

/// Parses `ledger.jsonl`. Returns the entries and how many leading bytes
/// hold them. Only the final line may be broken (a crash mid-append); it is
/// left out of the count. A broken line anywhere else is real corruption
/// and stays an error.
fn parse_ledger(raw: &[u8]) -> Result<(Vec<LedgerEntry>, usize), StoreError> {
    let mut entries = Vec::new();
    let mut offset = 0;
    let mut good_len = 0;
    while offset < raw.len() {
        let end = raw[offset..]
            .iter()
            .position(|byte| *byte == b'\n')
            .map_or(raw.len(), |pos| offset + pos + 1);
        let line = &raw[offset..end];
        let is_last = end == raw.len();
        let text = String::from_utf8_lossy(line);
        if text.trim().is_empty() {
            offset = end;
            good_len = end;
            continue;
        }
        match serde_json::from_str::<LedgerEntry>(text.trim()) {
            Ok(entry) => {
                entries.push(entry);
                good_len = end;
            }
            Err(_) if is_last => break,
            Err(err) => return Err(err.into()),
        }
        offset = end;
    }
    Ok((entries, good_len))
}

impl Store {
    pub fn open(dir: impl Into<PathBuf>) -> Result<Store, StoreError> {
        let dir = dir.into();
        fs::create_dir_all(&dir)?;
        let keys_path = dir.join("keys.json");
        let ledger_path = dir.join("ledger.jsonl");

        let mut inner = Inner::default();
        let mut removed_embedded = false;
        if keys_path.exists() {
            let keys: Vec<KeyRecord> = serde_json::from_slice(&fs::read(&keys_path)?)?;
            for key in keys {
                // An older deployment may have issued the embedded check
                // key as a normal record. Drop it: the key is recognised
                // in memory (see `authenticate`) and must stay out of the
                // persisted, mutable key set.
                if key.hash == EMBEDDED_CHECK_KEY_HASH {
                    removed_embedded = true;
                    continue;
                }
                inner.by_hash.insert(key.hash.clone(), key.id.clone());
                inner.by_id.insert(key.id.clone(), key.clone());
                inner.keys.push(key);
            }
        }
        if ledger_path.exists() {
            let raw = fs::read(&ledger_path)?;
            let (entries, good_len) = parse_ledger(&raw)?;
            if good_len < raw.len() || (!raw.is_empty() && !raw.ends_with(b"\n")) {
                /* A crash mid-append left a partial last line. Drop it, or
                 * the API would refuse to start and the next append would
                 * be glued onto the broken line (audit 2026-12-11, F41). */
                if good_len < raw.len() {
                    eprintln!(
                        "ledger: dropping {} bytes of a partial last line",
                        raw.len() - good_len
                    );
                }
                let mut file = OpenOptions::new().write(true).open(&ledger_path)?;
                file.set_len(good_len as u64)?;
                if good_len > 0 && raw[good_len - 1] != b'\n' {
                    /* The last entry is whole but unterminated: end it, so
                     * the next append starts on its own line. */
                    use std::io::{Seek, SeekFrom};
                    file.seek(SeekFrom::End(0))?;
                    file.write_all(b"\n")?;
                }
                file.sync_data()?;
            }
            for entry in entries {
                let balance = inner.balances.entry(entry.key_id.clone()).or_insert(0);
                *balance += entry.amount_micro;
                if let Some(idem) = &entry.idempotency_key {
                    inner.idempotency.insert(idem.clone());
                }
                inner.next_ledger_id = inner.next_ledger_id.max(entry.id);
                inner.remember(entry);
            }
        }

        let store = Store {
            inner: Arc::new(Mutex::new(inner)),
            keys_path,
            ledger_path,
        };
        if removed_embedded {
            let keys = { store.lock()?.keys.clone() };
            store.persist_keys(&keys)?;
        }
        Ok(store)
    }

    fn lock(&self) -> Result<std::sync::MutexGuard<'_, Inner>, StoreError> {
        self.inner.lock().map_err(|_| StoreError::Lock)
    }

    fn persist_keys(&self, keys: &[KeyRecord]) -> Result<(), StoreError> {
        let tmp = self.keys_path.with_extension("json.tmp");
        fs::write(&tmp, serde_json::to_vec_pretty(keys)?)?;
        fs::rename(&tmp, &self.keys_path)?;
        Ok(())
    }

    fn append_to_disk(&self, entry: &LedgerEntry) -> Result<(), StoreError> {
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&self.ledger_path)?;
        writeln!(file, "{}", serde_json::to_string(entry)?)?;
        file.sync_data()?;
        Ok(())
    }

    /// Creates a key and returns the plaintext exactly once.
    pub fn create_key(&self, name: &str) -> Result<(String, KeyRecord), StoreError> {
        let plaintext = format!("mc_live_{}", random_hex::<24>());
        let record = KeyRecord {
            id: String::new(),
            name: name.to_string(),
            hash: sha256_hex(plaintext.as_bytes()),
            prefix: plaintext.chars().take(12).collect(),
            created_at: now_secs(),
        };

        let mut record = record;
        let mut inner = self.lock()?;
        /* 128 random bits, and never an id that is already taken: two keys
         * sharing an id would share one balance (audit 2026-12-11, F14). */
        record.id = loop {
            let id = format!("key_{}", random_hex::<16>());
            if !inner.by_id.contains_key(&id) && id != EMBEDDED_CHECK_KEY_ID {
                break id;
            }
        };
        let mut keys = inner.keys.clone();
        keys.push(record.clone());
        self.persist_keys(&keys)?;

        inner.by_hash.insert(record.hash.clone(), record.id.clone());
        inner.by_id.insert(record.id.clone(), record.clone());
        inner.keys = keys;
        Ok((plaintext, record))
    }

    /// Returns the key record for a valid plaintext key.
    pub fn authenticate(&self, plaintext: &str) -> Option<KeyRecord> {
        let hash = sha256_hex(plaintext.as_bytes());
        // Embedded demo/check key: recognised from the binary itself, so it
        // works on a fresh data dir and survives every redeploy.
        if constant_time_eq(hash.as_bytes(), EMBEDDED_CHECK_KEY_HASH.as_bytes()) {
            return Some(embedded_check_record());
        }
        let inner = self.inner.lock().ok()?;
        let id = inner.by_hash.get(&hash)?;
        inner.by_id.get(id).cloned()
    }

    pub fn balance(&self, key_id: &str) -> i64 {
        // The embedded check key is $0 by construction, whatever the ledger
        // on disk might say about any legacy record for the same plaintext.
        if key_id == EMBEDDED_CHECK_KEY_ID {
            return 0;
        }
        self.inner
            .lock()
            .map(|inner| inner.balances.get(key_id).copied().unwrap_or(0))
            .unwrap_or(0)
    }

    /// Appends one ledger entry atomically.
    pub fn append(
        &self,
        key_id: &str,
        kind: &str,
        amount_micro: i64,
        idempotency_key: Option<String>,
        meta: Value,
    ) -> Result<LedgerEntry, StoreError> {
        // No top-ups, charges or adjustments for the embedded check key:
        // this single guard covers the CLI, checkout webhooks and usage
        // charging alike, because they all funnel through `append`.
        if key_id == EMBEDDED_CHECK_KEY_ID {
            return Err(StoreError::ProtectedKey);
        }
        let mut inner = self.lock()?;
        if let Some(idem) = &idempotency_key {
            if inner.idempotency.contains(idem) {
                return Err(StoreError::Duplicate);
            }
        }
        if !inner.by_id.contains_key(key_id) {
            return Err(StoreError::KeyNotFound);
        }

        let balance_after = inner.balances.get(key_id).copied().unwrap_or(0) + amount_micro;
        let entry = LedgerEntry {
            id: inner.next_ledger_id + 1,
            key_id: key_id.to_string(),
            kind: kind.to_string(),
            amount_micro,
            balance_after,
            idempotency_key: idempotency_key.clone(),
            meta,
            created_at: now_secs(),
        };

        self.append_to_disk(&entry)?;

        inner.next_ledger_id += 1;
        inner.balances.insert(key_id.to_string(), balance_after);
        inner.remember(entry.clone());
        if let Some(idem) = idempotency_key {
            inner.idempotency.insert(idem);
        }
        Ok(entry)
    }

    /// Credits once per idempotency key. Returns `None` when it was already
    /// applied (webhook retries, double clicks).
    pub fn credit_once(
        &self,
        key_id: &str,
        amount_micro: i64,
        idempotency_key: String,
        meta: Value,
    ) -> Result<Option<LedgerEntry>, StoreError> {
        match self.append(key_id, "topup", amount_micro, Some(idempotency_key), meta) {
            Ok(entry) => Ok(Some(entry)),
            Err(StoreError::Duplicate) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// Most recent entries for one key, newest first.
    pub fn recent(&self, key_id: &str, limit: usize) -> Vec<LedgerEntry> {
        if key_id == EMBEDDED_CHECK_KEY_ID {
            return Vec::new();
        }
        let Ok(inner) = self.inner.lock() else {
            return Vec::new();
        };
        inner
            .recent
            .get(key_id)
            .map(|entries| entries.iter().rev().take(limit).cloned().collect())
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_partial_last_ledger_line_is_dropped_on_open() {
        let dir = tempfile::tempdir().unwrap();
        let key_id = {
            let store = Store::open(dir.path()).unwrap();
            let (_, key) = store.create_key("test").unwrap();
            store.append(&key.id, "topup", 5_000_000, None, Value::Null).unwrap();
            key.id
        };
        let ledger = dir.path().join("ledger.jsonl");
        let mut file = OpenOptions::new().append(true).open(&ledger).unwrap();
        file.write_all(b"{\"id\":2,\"key_id\":\"").unwrap();
        drop(file);

        let store = Store::open(dir.path()).unwrap();
        assert_eq!(store.balance(&key_id), 5_000_000);
        store.append(&key_id, "usage", -1_000_000, None, Value::Null).unwrap();
        drop(store);
        let reopened = Store::open(dir.path()).unwrap();
        assert_eq!(reopened.balance(&key_id), 4_000_000);
    }

    #[test]
    fn a_broken_line_in_the_middle_is_still_an_error() {
        let raw = b"{broken}\n{\"also\":1}\n";
        assert!(parse_ledger(raw).is_err());
    }

    #[test]
    fn key_ids_carry_128_random_bits() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, record) = store.create_key("test").unwrap();
        assert_eq!(record.id.len(), "key_".len() + 32);
    }

    #[test]
    fn keys_authenticate_and_reject_garbage() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (plaintext, record) = store.create_key("test").unwrap();
        assert!(plaintext.starts_with("mc_live_"));
        assert_eq!(record.prefix, plaintext[..12]);
        assert_eq!(store.authenticate(&plaintext).unwrap().id, record.id);
        assert!(store.authenticate("mc_live_nope").is_none());
    }

    #[test]
    fn credits_and_charges_move_the_balance() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        assert_eq!(store.balance(&key.id), 0);
        store.append(&key.id, "topup", 10_000_000, None, Value::Null).unwrap();
        store.append(&key.id, "usage", -1_000_000, None, Value::Null).unwrap();
        assert_eq!(store.balance(&key.id), 9_000_000);
    }

    #[test]
    fn idempotent_credit_applies_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        let first = store.credit_once(&key.id, 5_000_000, "stripe:cs_1".into(), Value::Null).unwrap();
        let second = store.credit_once(&key.id, 5_000_000, "stripe:cs_1".into(), Value::Null).unwrap();
        assert!(first.is_some());
        assert!(second.is_none());
        assert_eq!(store.balance(&key.id), 5_000_000);
    }

    #[test]
    fn balance_survives_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let id = {
            let store = Store::open(dir.path()).unwrap();
            let (_, key) = store.create_key("test").unwrap();
            store.append(&key.id, "topup", 25_000_000, None, Value::Null).unwrap();
            key.id
        };
        let reopened = Store::open(dir.path()).unwrap();
        assert_eq!(reopened.balance(&id), 25_000_000);
    }

    #[test]
    fn ledger_is_append_only_and_ordered() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let (_, key) = store.create_key("test").unwrap();
        store.append(&key.id, "topup", 1_000_000, None, Value::Null).unwrap();
        store.append(&key.id, "topup", 2_000_000, None, Value::Null).unwrap();
        let recent = store.recent(&key.id, 10);
        assert_eq!(recent.len(), 2);
        assert_eq!(recent[0].amount_micro, 2_000_000);
        assert_eq!(recent[1].amount_micro, 1_000_000);
    }

    /// The demo key users paste into `/check`. Embedded in the binary and
    /// permanently locked at $0 by the store itself.
    const EMBEDDED_CHECK_KEY: &str =
        "mc_live_26d20c94e45f1a05d668a99ceaa731297327bd922c0d166a";

    #[test]
    fn embedded_check_key_authenticates_on_a_fresh_store() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let record = store
            .authenticate(EMBEDDED_CHECK_KEY)
            .expect("embedded check key must authenticate without any seeding");
        assert_eq!(record.id, "key_embedded_check");
        assert_eq!(store.balance(&record.id), 0);
        assert!(store.recent(&record.id, 10).is_empty());
    }

    #[test]
    fn embedded_check_key_can_never_be_topped_up_or_charged() {
        let dir = tempfile::tempdir().unwrap();
        let id = {
            let store = Store::open(dir.path()).unwrap();
            let record = store.authenticate(EMBEDDED_CHECK_KEY).unwrap();
            assert!(store
                .append(&record.id, "topup", 10_000_000, None, Value::Null)
                .is_err());
            assert!(store
                .append(&record.id, "usage", -1_000_000, None, Value::Null)
                .is_err());
            assert!(store
                .credit_once(
                    &record.id,
                    10_000_000,
                    "stripe:cs_check".into(),
                    Value::Null,
                )
                .is_err());
            assert_eq!(store.balance(&record.id), 0);
            record.id
        };
        // Still $0 and still read-only after a restart against the same files.
        let reopened = Store::open(dir.path()).unwrap();
        assert_eq!(reopened.balance(&id), 0);
        assert!(reopened
            .append(&id, "topup", 10_000_000, None, Value::Null)
            .is_err());
    }

    #[test]
    fn legacy_record_for_the_embedded_key_is_replaced_on_open() {
        let dir = tempfile::tempdir().unwrap();
        // A record created by the old create-flow for the same plaintext,
        // with a random id, plus a stray credit against it.
        let legacy = KeyRecord {
            id: "key_legacy_embedded".into(),
            name: "api".into(),
            hash: sha256_hex(EMBEDDED_CHECK_KEY.as_bytes()),
            prefix: EMBEDDED_CHECK_KEY[..12].to_string(),
            created_at: 1,
        };
        fs::write(
            dir.path().join("keys.json"),
            serde_json::to_vec_pretty(&vec![legacy]).unwrap(),
        )
        .unwrap();

        let store = Store::open(dir.path()).unwrap();
        let record = store.authenticate(EMBEDDED_CHECK_KEY).unwrap();
        assert_eq!(record.id, "key_embedded_check");
        assert_eq!(store.balance(&record.id), 0);
        let persisted = fs::read_to_string(dir.path().join("keys.json")).unwrap();
        assert!(!persisted.contains("key_legacy_embedded"), "{persisted}");
    }

    #[test]
    fn charging_an_unknown_key_fails() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        assert!(matches!(
            store.append("key_nope", "usage", -1, None, Value::Null),
            Err(StoreError::KeyNotFound)
        ));
    }
}
