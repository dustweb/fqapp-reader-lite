use crate::{load_plugin_zip, set_core_proxy_base_url, LoadedPlugin, DEFAULT_FUEL};
use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::sync::{Mutex, OnceLock};

fn registry() -> &'static Mutex<HashMap<String, LoadedPlugin>> {
    static REG: OnceLock<Mutex<HashMap<String, LoadedPlugin>>> = OnceLock::new();
    REG.get_or_init(|| Mutex::new(HashMap::new()))
}

fn cstr_to_str(ptr: *const c_char) -> Result<String, String> {
    if ptr.is_null() {
        return Err("null pointer".into());
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .map(|s| s.to_string())
        .map_err(|e| format!("invalid utf8: {e}"))
}

fn to_cstring_ptr(s: String) -> *mut c_char {
    CString::new(s)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"nul byte in response"}"#).unwrap())
        .into_raw()
}

#[no_mangle]
pub extern "C" fn fq_plugin_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

/// Configure the local `fqapi_core` signing proxy base URL (e.g. `http://127.0.0.1:9999`).
#[no_mangle]
pub extern "C" fn fq_plugin_set_core_proxy(base_url: *const c_char) -> i32 {
    match cstr_to_str(base_url) {
        Ok(url) if !url.is_empty() => {
            set_core_proxy_base_url(Some(url));
            0
        }
        _ => {
            set_core_proxy_base_url(None);
            0
        }
    }
}

/// Inspect a ZIP package (validates ZIP safety, manifest, API version, SHA-256)
/// and returns JSON: `{"ok":true,"manifest":{...},"wasmSize":...,"trustLevel":"unsigned_third_party"}`.
#[no_mangle]
pub extern "C" fn fq_plugin_inspect_zip(zip_path: *const c_char) -> *mut c_char {
    let path = match cstr_to_str(zip_path) {
        Ok(p) => p,
        Err(e) => return to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    };
    match load_plugin_zip(&path) {
        Ok(plugin) => to_cstring_ptr(
            serde_json::json!({
                "ok": true,
                "manifest": plugin.manifest,
                "wasmSize": plugin.wasm_size,
                "trustLevel": plugin.trust_level,
                "publisher": plugin.publisher_key
            })
            .to_string(),
        ),
        Err(e) => to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    }
}

/// Load a ZIP plugin into the active host registry keyed by `manifest.id`.
#[no_mangle]
pub extern "C" fn fq_plugin_load(zip_path: *const c_char) -> *mut c_char {
    let path = match cstr_to_str(zip_path) {
        Ok(p) => p,
        Err(e) => return to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    };
    match load_plugin_zip(&path) {
        Ok(plugin) => {
            let id = plugin.manifest.id.clone();
            let manifest = plugin.manifest.clone();
            let mut reg = registry().lock().unwrap();
            reg.insert(id, plugin);
            to_cstring_ptr(serde_json::json!({"ok": true, "manifest": manifest}).to_string())
        }
        Err(e) => to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    }
}

/// Unload a plugin by `plugin_id`.
#[no_mangle]
pub extern "C" fn fq_plugin_unload(plugin_id: *const c_char) -> i32 {
    if let Ok(id) = cstr_to_str(plugin_id) {
        let mut reg = registry().lock().unwrap();
        reg.remove(&id);
        0
    } else {
        1
    }
}

/// Invoke a standard op (`meta`, `discover`, etc.) on a loaded plugin.
#[no_mangle]
pub extern "C" fn fq_plugin_invoke(
    plugin_id: *const c_char,
    op: *const c_char,
    req_json: *const c_char,
) -> *mut c_char {
    let id = match cstr_to_str(plugin_id) {
        Ok(v) => v,
        Err(e) => return to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    };
    let op_str = match cstr_to_str(op) {
        Ok(v) => v,
        Err(e) => return to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    };
    let req_str = match cstr_to_str(req_json) {
        Ok(v) => v,
        Err(e) => return to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    };
    let mut reg = registry().lock().unwrap();
    let Some(plugin) = reg.get_mut(&id) else {
        return to_cstring_ptr(
            serde_json::json!({"ok": false, "error": format!("plugin not loaded: {id}")})
                .to_string(),
        );
    };
    match plugin.invoke(&op_str, &req_str, DEFAULT_FUEL) {
        Ok((resp, fuel, dt)) => to_cstring_ptr(
            serde_json::json!({
                "ok": true,
                "response": resp,
                "fuel": fuel,
                "elapsedMs": dt.as_secs_f64() * 1000.0
            })
            .to_string(),
        ),
        Err(e) => to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    }
}

/// Return recent host logs (including blocked/rate-limited events) for a loaded plugin.
#[no_mangle]
pub extern "C" fn fq_plugin_get_logs(plugin_id: *const c_char) -> *mut c_char {
    let id = match cstr_to_str(plugin_id) {
        Ok(v) => v,
        Err(e) => return to_cstring_ptr(serde_json::json!({"ok": false, "error": e}).to_string()),
    };
    let reg = registry().lock().unwrap();
    let logs = reg
        .get(&id)
        .map(|p| p.logs().to_vec())
        .unwrap_or_default();
    to_cstring_ptr(serde_json::json!({"ok": true, "logs": logs}).to_string())
}

/// Configure the root directory for plugin private storage and isolated session
/// namespaces (`(plugin_id, publisher_key)`).
#[no_mangle]
pub extern "C" fn fq_plugin_set_storage_root(root_dir: *const c_char) -> i32 {
    if root_dir.is_null() {
        crate::storage::set_storage_root(None);
        return 0;
    }
    match cstr_to_str(root_dir) {
        Ok(s) if !s.trim().is_empty() => {
            crate::storage::set_storage_root(Some(std::path::PathBuf::from(s.trim())));
            0
        }
        _ => {
            crate::storage::set_storage_root(None);
            0
        }
    }
}

/// Clear all isolated private KV storage and session data for a specific
/// `(plugin_id, publisher_key)` namespace.
#[no_mangle]
pub extern "C" fn fq_plugin_clear_private_data(
    plugin_id: *const c_char,
    publisher_key: *const c_char,
) -> i32 {
    let Ok(id) = cstr_to_str(plugin_id) else {
        return -1;
    };
    let pub_key = cstr_to_str(publisher_key).unwrap_or_else(|_| "unsigned".to_string());
    if crate::storage::clear_namespace(&id, &pub_key).is_ok() {
        0
    } else {
        -2
    }
}

/// Write a value into the isolated `(plugin_id, publisher_key)` KV namespace.
#[no_mangle]
pub extern "C" fn fq_plugin_kv_set(
    plugin_id: *const c_char,
    publisher_key: *const c_char,
    key: *const c_char,
    value: *const c_char,
) -> i32 {
    let (Ok(id), Ok(k), Ok(v)) = (cstr_to_str(plugin_id), cstr_to_str(key), cstr_to_str(value))
    else {
        return -1;
    };
    let pub_key = cstr_to_str(publisher_key).unwrap_or_else(|_| "unsigned".to_string());
    match crate::storage::kv_set(&id, &pub_key, &k, &v) {
        Some(Ok(())) => 0,
        _ => -2,
    }
}

/// Read a value from the isolated `(plugin_id, publisher_key)` KV namespace.
/// Returns JSON: `{"ok":true,"value":...,"namespaceHash":"..."}`.
#[no_mangle]
pub extern "C" fn fq_plugin_kv_get(
    plugin_id: *const c_char,
    publisher_key: *const c_char,
    key: *const c_char,
) -> *mut c_char {
    let (Ok(id), Ok(k)) = (cstr_to_str(plugin_id), cstr_to_str(key)) else {
        return to_cstring_ptr(
            serde_json::json!({"ok": false, "error": "invalid args"}).to_string(),
        );
    };
    let pub_key = cstr_to_str(publisher_key).unwrap_or_else(|_| "unsigned".to_string());
    let ns = crate::storage::namespace_hash(&id, &pub_key);
    let val = crate::storage::kv_get(&id, &pub_key, &k).flatten();
    to_cstring_ptr(serde_json::json!({"ok": true, "value": val, "namespaceHash": ns}).to_string())
}
