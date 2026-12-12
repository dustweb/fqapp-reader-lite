use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

const MAX_KV_ENTRIES: usize = 256;
const MAX_VALUE_BYTES: usize = 64 * 1024;

#[derive(Debug, Default, Serialize, Deserialize)]
struct NamespaceData {
    #[serde(default)]
    kv: BTreeMap<String, String>,
    #[serde(default)]
    session: BTreeMap<String, String>,
}

fn storage_root_cell() -> &'static Mutex<Option<PathBuf>> {
    static ROOT: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();
    ROOT.get_or_init(|| Mutex::new(None))
}

pub fn set_storage_root(root: Option<PathBuf>) {
    *storage_root_cell().lock().unwrap() = root;
}

/// Deterministic, collision-resistant directory name scoped by both `plugin_id`
/// and `publisher_key` (Ed25519 public key hex for signed plugins, or
/// `"unsigned"` for unsigned third-party plugins).
pub fn namespace_hash(plugin_id: &str, publisher_key: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(plugin_id.trim().as_bytes());
    hasher.update(b"::");
    let pub_norm = if publisher_key.trim().is_empty() {
        "unsigned"
    } else {
        publisher_key.trim()
    };
    hasher.update(pub_norm.as_bytes());
    hex_encode(&hasher.finalize())
}

fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

fn namespace_file(root: &Path, plugin_id: &str, publisher_key: &str) -> PathBuf {
    let ns = namespace_hash(plugin_id, publisher_key);
    root.join(ns).join("private_store.json")
}

fn load_ns(path: &Path) -> NamespaceData {
    fs::read_to_string(path)
        .ok()
        .and_then(|s| serde_json::from_str::<NamespaceData>(&s).ok())
        .unwrap_or_default()
}

fn save_ns(path: &Path, data: &NamespaceData) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("create storage dir: {e}"))?;
    }
    let json = serde_json::to_string_pretty(data).map_err(|e| format!("encode storage: {e}"))?;
    fs::write(path, json).map_err(|e| format!("write storage: {e}"))
}

pub fn kv_get_in(root: &Path, plugin_id: &str, publisher_key: &str, key: &str) -> Option<String> {
    let path = namespace_file(root, plugin_id, publisher_key);
    load_ns(&path).kv.get(key).cloned()
}

pub fn kv_set_in(
    root: &Path,
    plugin_id: &str,
    publisher_key: &str,
    key: &str,
    value: &str,
) -> Result<(), String> {
    if key.is_empty() || key.len() > 128 {
        return Err("invalid kv key length".to_string());
    }
    if value.len() > MAX_VALUE_BYTES {
        return Err("kv value exceeds 64KiB limit".to_string());
    }
    let path = namespace_file(root, plugin_id, publisher_key);
    let mut data = load_ns(&path);
    if !data.kv.contains_key(key) && data.kv.len() >= MAX_KV_ENTRIES {
        return Err("kv entry limit reached".to_string());
    }
    data.kv.insert(key.to_string(), value.to_string());
    save_ns(&path, &data)
}

pub fn session_get_in(
    root: &Path,
    plugin_id: &str,
    publisher_key: &str,
    key: &str,
) -> Option<String> {
    let path = namespace_file(root, plugin_id, publisher_key);
    load_ns(&path).session.get(key).cloned()
}

pub fn session_set_in(
    root: &Path,
    plugin_id: &str,
    publisher_key: &str,
    key: &str,
    value: &str,
) -> Result<(), String> {
    if key.is_empty() || key.len() > 128 {
        return Err("invalid session key length".to_string());
    }
    if value.len() > MAX_VALUE_BYTES {
        return Err("session value exceeds 64KiB limit".to_string());
    }
    let path = namespace_file(root, plugin_id, publisher_key);
    let mut data = load_ns(&path);
    data.session.insert(key.to_string(), value.to_string());
    save_ns(&path, &data)
}

pub fn clear_namespace_in(root: &Path, plugin_id: &str, publisher_key: &str) -> Result<(), String> {
    let dir = root.join(namespace_hash(plugin_id, publisher_key));
    if dir.exists() {
        fs::remove_dir_all(&dir).map_err(|e| format!("clear namespace: {e}"))?;
    }
    Ok(())
}

pub fn kv_get(plugin_id: &str, publisher_key: &str, key: &str) -> Option<Option<String>> {
    let root = storage_root_cell().lock().unwrap().clone()?;
    Some(kv_get_in(&root, plugin_id, publisher_key, key))
}

pub fn kv_set(
    plugin_id: &str,
    publisher_key: &str,
    key: &str,
    value: &str,
) -> Option<Result<(), String>> {
    let root = storage_root_cell().lock().unwrap().clone()?;
    Some(kv_set_in(&root, plugin_id, publisher_key, key, value))
}

pub fn session_get(plugin_id: &str, publisher_key: &str, key: &str) -> Option<Option<String>> {
    let root = storage_root_cell().lock().unwrap().clone()?;
    Some(session_get_in(&root, plugin_id, publisher_key, key))
}

pub fn session_set(
    plugin_id: &str,
    publisher_key: &str,
    key: &str,
    value: &str,
) -> Option<Result<(), String>> {
    let root = storage_root_cell().lock().unwrap().clone()?;
    Some(session_set_in(&root, plugin_id, publisher_key, key, value))
}

pub fn clear_namespace(plugin_id: &str, publisher_key: &str) -> Result<(), String> {
    let root = storage_root_cell()
        .lock()
        .unwrap()
        .clone()
        .ok_or_else(|| "plugin storage root not configured".to_string())?;
    clear_namespace_in(&root, plugin_id, publisher_key)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_root(tag: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("fq_plugin_iso_{tag}_{nanos}"))
    }

    #[test]
    fn isolates_kv_and_session_by_plugin_and_publisher() {
        let root = temp_root("iso");
        kv_set_in(&root, "org.example.book", "pub_official_a", "token", "secret_a").unwrap();
        kv_set_in(&root, "org.example.book", "unsigned", "token", "secret_unsigned").unwrap();
        kv_set_in(&root, "org.example.other", "pub_official_a", "token", "secret_other").unwrap();

        session_set_in(&root, "org.example.book", "pub_official_a", "cookie", "sid=1").unwrap();
        session_set_in(&root, "org.example.book", "unsigned", "cookie", "sid=2").unwrap();

        assert_eq!(
            kv_get_in(&root, "org.example.book", "pub_official_a", "token").as_deref(),
            Some("secret_a")
        );
        assert_eq!(
            kv_get_in(&root, "org.example.book", "unsigned", "token").as_deref(),
            Some("secret_unsigned")
        );
        assert_eq!(
            kv_get_in(&root, "org.example.other", "pub_official_a", "token").as_deref(),
            Some("secret_other")
        );
        assert_eq!(
            session_get_in(&root, "org.example.book", "pub_official_a", "cookie").as_deref(),
            Some("sid=1")
        );
        assert_eq!(
            session_get_in(&root, "org.example.book", "unsigned", "cookie").as_deref(),
            Some("sid=2")
        );

        clear_namespace_in(&root, "org.example.book", "unsigned").unwrap();
        assert_eq!(kv_get_in(&root, "org.example.book", "unsigned", "token"), None);
        assert_eq!(
            session_get_in(&root, "org.example.book", "unsigned", "cookie"),
            None
        );
        // Official publisher namespace remains untouched.
        assert_eq!(
            kv_get_in(&root, "org.example.book", "pub_official_a", "token").as_deref(),
            Some("secret_a")
        );

        let _ = fs::remove_dir_all(&root);
    }
}
