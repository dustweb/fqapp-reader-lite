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
                "trustLevel": "unsigned_third_party"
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
