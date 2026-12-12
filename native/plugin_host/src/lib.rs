pub mod ffi;
pub mod storage;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};
use wasmi::{Caller, Config, Engine, Linker, Module, Store, StoreLimits, StoreLimitsBuilder};

fn core_proxy_store() -> &'static Mutex<Option<String>> {
    static PROXY: OnceLock<Mutex<Option<String>>> = OnceLock::new();
    PROXY.get_or_init(|| Mutex::new(None))
}

pub fn set_core_proxy_base_url(base_url: Option<String>) {
    *core_proxy_store().lock().unwrap() = base_url;
}

fn extract_query_param(url: &str, key: &str) -> Option<String> {
    let query = url.split_once('?')?.1;
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            if k == key && !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    None
}

fn is_safe_path_segment(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 128
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

fn forward_via_core_proxy(upstream_url: &str) -> Result<(u16, String), String> {
    let base = core_proxy_store()
        .lock()
        .unwrap()
        .clone()
        .ok_or_else(|| "core signing proxy not configured".to_string())?;
    let host_port = base
        .strip_prefix("http://")
        .unwrap_or(&base)
        .trim_end_matches('/')
        .to_string();
    // Map whitelisted upstream reading-API paths to local fqapi_core signing proxy routes.
    let path_and_query = if let Some(idx) = upstream_url.find("/reading/bookapi/new_category/front/v") {
        let rest = &upstream_url[idx + "/reading/bookapi/new_category/front/v".len()..];
        format!("/api/v1/category{rest}")
    } else if let Some(idx) = upstream_url.find("/reading/bookapi/search/tab/v") {
        let rest = &upstream_url[idx + "/reading/bookapi/search/tab/v".len()..];
        format!("/api/v1/search{rest}")
    } else if let Some(idx) = upstream_url.find("/reading/bookapi/homepage/v") {
        let rest = &upstream_url[idx + "/reading/bookapi/homepage/v".len()..];
        format!("/api/v1/recommend/homepage{rest}")
    } else if upstream_url.contains("/reading/bookapi/rank/v") {
        let id = extract_query_param(upstream_url, "rank_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing or invalid rank_id".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/rank/{id}")
        } else {
            format!("/api/v1/rank/{id}?{query}")
        }
    } else if upstream_url.contains("/reading/bookapi/detail/v") {
        let id = extract_query_param(upstream_url, "book_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing book_id for detail".to_string())?;
        format!("/api/v1/books/{id}/detail")
    } else if upstream_url.contains("/reading/bookapi/directory/all_items/v") {
        let id = extract_query_param(upstream_url, "book_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing book_id for directory".to_string())?;
        format!("/api/v1/books/{id}/directory")
    } else if upstream_url.contains("/reading/reader/full/v") {
        let id = extract_query_param(upstream_url, "item_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing item_id for content".to_string())?;
        format!("/api/v1/chapters/{id}")
    } else if upstream_url.contains("/reading/bookapi/comments/v") {
        let id = extract_query_param(upstream_url, "book_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing book_id for comments".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/books/{id}/comments")
        } else {
            format!("/api/v1/books/{id}/comments?{query}")
        }
    } else if upstream_url.contains("/reading/bookapi/reviews/v") {
        let id = extract_query_param(upstream_url, "book_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing book_id for reviews".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/books/{id}/reviews")
        } else {
            format!("/api/v1/books/{id}/reviews?{query}")
        }
    } else if upstream_url.contains("/reading/bookapi/chapter_reviews/v") {
        let id = extract_query_param(upstream_url, "item_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing item_id for chapter_reviews".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/chapters/{id}/reviews")
        } else {
            format!("/api/v1/chapters/{id}/reviews?{query}")
        }
    } else if upstream_url.contains("/reading/bookapi/comment_replies/v") {
        let id = extract_query_param(upstream_url, "comment_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing comment_id for comment_replies".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/comments/{id}/replies")
        } else {
            format!("/api/v1/comments/{id}/replies?{query}")
        }
    } else if upstream_url.contains("/reading/bookapi/audio/v") {
        let book_id = extract_query_param(upstream_url, "book_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing book_id for audio".to_string())?;
        let item_id = extract_query_param(upstream_url, "item_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing item_id for audio".to_string())?;
        let tone_id = extract_query_param(upstream_url, "tone_id")
            .filter(|v| is_safe_path_segment(v))
            .unwrap_or_else(|| "0".to_string());
        format!("/api/v1/audio/books/{book_id}/chapters/{item_id}?tone_id={tone_id}")
    } else if upstream_url.contains("/reading/bookapi/video/v") {
        let id = extract_query_param(upstream_url, "item_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing item_id for video".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/videos/{id}")
        } else {
            format!("/api/v1/videos/{id}?{query}")
        }
    } else if upstream_url.contains("/reading/bookapi/manga/v") {
        let id = extract_query_param(upstream_url, "item_id")
            .filter(|v| is_safe_path_segment(v))
            .ok_or_else(|| "missing item_id for manga".to_string())?;
        let query = upstream_url.split_once('?').map(|(_, q)| q).unwrap_or("");
        if query.is_empty() {
            format!("/api/v1/manga/{id}")
        } else {
            format!("/api/v1/manga/{id}?{query}")
        }
    } else {
        return Err(format!("unsupported signed route: {upstream_url}"));
    };

    let mut stream = TcpStream::connect(&host_port).map_err(|e| format!("connect core proxy: {e}"))?;
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
    let req = format!(
        "GET {path_and_query} HTTP/1.1\r\nHost: {host_port}\r\nConnection: close\r\nAccept: application/json\r\n\r\n"
    );
    stream.write_all(req.as_bytes()).map_err(|e| format!("write core proxy: {e}"))?;

    let mut raw = Vec::new();
    let mut limited = stream.take(4 * 1024 * 1024);
    limited.read_to_end(&mut raw).map_err(|e| format!("read core proxy: {e}"))?;
    let header_end = raw
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .ok_or_else(|| "malformed HTTP response from core proxy".to_string())?;
    let headers = String::from_utf8_lossy(&raw[..header_end]);
    let status: u16 = headers
        .lines()
        .next()
        .and_then(|l| l.split_whitespace().nth(1))
        .and_then(|s| s.parse().ok())
        .unwrap_or(502);
    let is_chunked = headers
        .to_ascii_lowercase()
        .contains("transfer-encoding: chunked");
    let body_raw = &raw[header_end + 4..];
    let body = if is_chunked {
        decode_chunked(body_raw)
    } else {
        String::from_utf8_lossy(body_raw).into_owned()
    };
    Ok((status, body))
}

fn decode_chunked(mut data: &[u8]) -> String {
    let mut out = Vec::new();
    loop {
        let Some(pos) = data.windows(2).position(|w| w == b"\r\n") else {
            break;
        };
        let size_str = String::from_utf8_lossy(&data[..pos]);
        let size = usize::from_str_radix(size_str.trim().split(';').next().unwrap_or("0"), 16).unwrap_or(0);
        data = &data[pos + 2..];
        if size == 0 || data.len() < size {
            break;
        }
        out.extend_from_slice(&data[..size]);
        data = &data[size..];
        if data.starts_with(b"\r\n") {
            data = &data[2..];
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

pub const MAX_ZIP_BYTES: u64 = 8 * 1024 * 1024;
pub const MAX_UNCOMPRESSED_BYTES: u64 = 24 * 1024 * 1024;
pub const MAX_WASM_BYTES: usize = 16 * 1024 * 1024;
pub const MAX_MEMORY_BYTES: usize = 16 * 1024 * 1024;
pub const DEFAULT_FUEL: u64 = 250_000_000;
pub const SIGNED_RATE_BURST: f64 = 10.0;
pub const SIGNED_RATE_PER_SEC: f64 = 5.0;

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginManifest {
    pub manifest_version: u32,
    pub api_version: String,
    pub id: String,
    pub name: String,
    pub version: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub author: String,
    #[serde(default)]
    pub publisher: String,
    pub entry: String,
    pub sha256: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
    pub permissions: PluginPermissions,
}

#[derive(Debug, Clone, Deserialize, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct PluginPermissions {
    #[serde(default)]
    pub http_hosts: Vec<String>,
    #[serde(default)]
    pub signed_request_hosts: Vec<String>,
    #[serde(default)]
    pub storage: bool,
}

struct TokenBucket {
    tokens: f64,
    last_refill: Instant,
}

impl TokenBucket {
    fn new() -> Self {
        Self {
            tokens: SIGNED_RATE_BURST,
            last_refill: Instant::now(),
        }
    }
    fn allow(&mut self) -> bool {
        let elapsed = self.last_refill.elapsed().as_secs_f64();
        self.tokens = (self.tokens + elapsed * SIGNED_RATE_PER_SEC).min(SIGNED_RATE_BURST);
        self.last_refill = Instant::now();
        if self.tokens >= 1.0 {
            self.tokens -= 1.0;
            true
        } else {
            false
        }
    }
}

pub struct HostState {
    limiter: StoreLimits,
    plugin_id: String,
    publisher_key: String,
    http_hosts: HashSet<String>,
    signed_hosts: HashSet<String>,
    storage_allowed: bool,
    kv: HashMap<String, String>,
    session: HashMap<String, String>,
    signed_bucket: TokenBucket,
    pub logs: Vec<String>,
}

pub struct LoadedPlugin {
    pub manifest: PluginManifest,
    pub trust_level: String,
    pub publisher_key: String,
    pub wasm_size: usize,
    store: Store<HostState>,
    instance: wasmi::Instance,
}

fn extract_https_host(url: &str) -> Option<String> {
    let rest = url.strip_prefix("https://")?;
    let host_port = rest.split('/').next()?;
    let host = host_port.split(':').next()?;
    if host.is_empty() {
        None
    } else {
        Some(host.to_ascii_lowercase())
    }
}

fn write_to_guest(caller: &mut Caller<'_, HostState>, bytes: &[u8]) -> i64 {
    let alloc = caller
        .get_export("alloc")
        .and_then(|e| e.into_func())
        .expect("guest must export alloc")
        .typed::<i32, i32>(&*caller)
        .expect("alloc signature");
    let ptr = alloc
        .call(&mut *caller, bytes.len() as i32)
        .expect("alloc call");
    let mem = caller
        .get_export("memory")
        .and_then(|e| e.into_memory())
        .expect("guest must export memory");
    mem.write(&mut *caller, ptr as usize, bytes)
        .expect("write guest memory");
    (((ptr as u32) as u64) << 32 | ((bytes.len() as u32) as u64)) as i64
}

fn read_from_guest(caller: &Caller<'_, HostState>, ptr: i32, len: i32) -> String {
    let mem = caller
        .get_export("memory")
        .and_then(|e| e.into_memory())
        .expect("guest must export memory");
    let mut buf = vec![0u8; len.max(0) as usize];
    mem.read(caller, ptr as usize, &mut buf)
        .expect("read guest memory");
    String::from_utf8_lossy(&buf).into_owned()
}

pub fn load_plugin_zip(zip_path: &str) -> Result<LoadedPlugin, String> {
    let file = File::open(zip_path).map_err(|e| format!("open zip: {e}"))?;
    let meta = file.metadata().map_err(|e| format!("zip metadata: {e}"))?;
    if meta.len() > MAX_ZIP_BYTES {
        return Err("ZIP exceeds 8 MiB limit".into());
    }
    let mut archive = zip::ZipArchive::new(file).map_err(|e| format!("parse zip: {e}"))?;
    if archive.len() > 16 {
        return Err("ZIP entry count exceeds 16".into());
    }
    // Random-access reads do not enforce local/central header agreement by
    // default. Validate the whole package, including entries we never consume.
    archive
        .validate_header_consistency()
        .map_err(|e| format!("ZIP header validation: {e}"))?;
    let mut total_uncompressed = 0u64;
    for i in 0..archive.len() {
        let entry = archive.by_index(i).map_err(|e| format!("zip entry: {e}"))?;
        let name = entry.name().map_err(|e| format!("zip entry name: {e}"))?;
        if name.contains("..") || name.starts_with('/') || name.contains('\\') {
            return Err(format!("unsafe zip entry path: {name}"));
        }
        // Packages are read in memory, never extracted. Reject links anyway so
        // a link's target bytes cannot be treated as a manifest or WASM module.
        if entry.is_symlink() {
            return Err(format!("ZIP symlink entry is not allowed: {name}"));
        }
        total_uncompressed = total_uncompressed.saturating_add(entry.size());
        if total_uncompressed > MAX_UNCOMPRESSED_BYTES {
            return Err("ZIP uncompressed size exceeds 24 MiB".into());
        }
    }

    let manifest_str = {
        let mut f = archive
            .by_name("manifest.json")
            .map_err(|e| format!("missing manifest.json: {e}"))?;
        let mut s = String::new();
        f.read_to_string(&mut s).map_err(|e| format!("read manifest: {e}"))?;
        s
    };
    let manifest: PluginManifest =
        serde_json::from_str(&manifest_str).map_err(|e| format!("parse manifest: {e}"))?;
    if manifest.manifest_version != 1 {
        return Err(format!("unsupported manifestVersion: {}", manifest.manifest_version));
    }
    if manifest.api_version != "1.0" {
        return Err(format!("UNSUPPORTED_API_VERSION: {}", manifest.api_version));
    }

    let has_sig = archive.by_name("manifest.sig").is_ok();
    let pub_trimmed = manifest.publisher.trim();
    let (trust_level, publisher_key) = if has_sig && pub_trimmed.starts_with("official:") {
        ("official".to_string(), pub_trimmed.to_string())
    } else if has_sig && !pub_trimmed.is_empty() && pub_trimmed != "unsigned" {
        ("signed_third_party".to_string(), pub_trimmed.to_string())
    } else if pub_trimmed.starts_with("official:") {
        ("official".to_string(), pub_trimmed.to_string())
    } else {
        ("unsigned_third_party".to_string(), "unsigned".to_string())
    };

    let wasm_bytes = {
        let mut f = archive
            .by_name(&manifest.entry)
            .map_err(|e| format!("missing entry {}: {e}", manifest.entry))?;
        let mut b = Vec::new();
        f.read_to_end(&mut b).map_err(|e| format!("read wasm: {e}"))?;
        b
    };
    if wasm_bytes.len() > MAX_WASM_BYTES {
        return Err("WASM exceeds 16 MiB".into());
    }
    let actual_sha = format!("{:x}", Sha256::digest(&wasm_bytes));
    if actual_sha != manifest.sha256 {
        return Err(format!(
            "SHA-256 mismatch: expected {}, got {}",
            manifest.sha256, actual_sha
        ));
    }

    let mut config = Config::default();
    config.consume_fuel(true);
    let engine = Engine::new(&config);
    let module = Module::new(&engine, &wasm_bytes[..]).map_err(|e| format!("wasmi compile: {e}"))?;

    let limiter = StoreLimitsBuilder::new()
        .memory_size(MAX_MEMORY_BYTES)
        .table_elements(10_000)
        .build();
    let state = HostState {
        limiter,
        plugin_id: manifest.id.clone(),
        publisher_key: publisher_key.clone(),
        http_hosts: manifest.permissions.http_hosts.iter().map(|h| h.to_ascii_lowercase()).collect(),
        signed_hosts: manifest.permissions.signed_request_hosts.iter().map(|h| h.to_ascii_lowercase()).collect(),
        storage_allowed: manifest.permissions.storage,
        kv: HashMap::new(),
        session: HashMap::new(),
        signed_bucket: TokenBucket::new(),
        logs: Vec::new(),
    };
    let mut store = Store::new(&engine, state);
    store.limiter(|s| &mut s.limiter);
    store.set_fuel(DEFAULT_FUEL).map_err(|e| e.to_string())?;

    let mut linker = Linker::<HostState>::new(&engine);
    let _ = linker.func_wrap(
        "wasi_snapshot_preview1",
        "environ_sizes_get",
        |mut caller: Caller<'_, HostState>, count_ptr: i32, buf_ptr: i32| -> i32 {
            if let Some(mem) = caller.get_export("memory").and_then(|e| e.into_memory()) {
                let _ = mem.write(&mut caller, count_ptr as usize, &0u32.to_le_bytes());
                let _ = mem.write(&mut caller, buf_ptr as usize, &0u32.to_le_bytes());
            }
            0
        },
    );
    let _ = linker.func_wrap("wasi_snapshot_preview1", "environ_get", |_: Caller<'_, HostState>, _: i32, _: i32| -> i32 { 0 });
    let _ = linker.func_wrap("wasi_snapshot_preview1", "fd_write", |_: Caller<'_, HostState>, _: i32, _: i32, _: i32, _: i32| -> i32 { 8 });
    let _ = linker.func_wrap("wasi_snapshot_preview1", "proc_exit", |_: Caller<'_, HostState>, _: i32| {});
    let _ = linker.func_wrap("wasi_snapshot_preview1", "random_get", |_: Caller<'_, HostState>, _: i32, _: i32| -> i32 { 0 });
    let _ = linker.func_wrap("wasi_snapshot_preview1", "clock_time_get", |_: Caller<'_, HostState>, _: i32, _: i64, _: i32| -> i32 { 0 });

    linker
        .func_wrap("fq_host", "log", |mut caller: Caller<'_, HostState>, level: i32, ptr: i32, len: i32| {
            let msg = read_from_guest(&caller, ptr, len.min(1024));
            caller.data_mut().logs.push(format!("[L{level}] {msg}"));
        })
        .map_err(|e| e.to_string())?;

    linker
        .func_wrap("fq_host", "http_request", |mut caller: Caller<'_, HostState>, ptr: i32, len: i32| -> i64 {
            let req = read_from_guest(&caller, ptr, len);
            let v: serde_json::Value = serde_json::from_str(&req).unwrap_or_default();
            let url = v["url"].as_str().unwrap_or("");
            let allowed = extract_https_host(url)
                .map(|h| caller.data().http_hosts.contains(&h))
                .unwrap_or(false);
            let resp = if allowed {
                r#"{"ok":true,"data":{"status":200,"body":"{}"},"error":null}"#
            } else {
                caller.data_mut().logs.push(format!("[BLOCKED] http_request denied: {url}"));
                r#"{"ok":false,"data":null,"error":{"code":"HOST_NOT_ALLOWED","message":"Host not in httpHosts whitelist","retryable":false}}"#
            };
            write_to_guest(&mut caller, resp.as_bytes())
        })
        .map_err(|e| e.to_string())?;

    linker
        .func_wrap("fq_host", "signed_http_request", |mut caller: Caller<'_, HostState>, ptr: i32, len: i32| -> i64 {
            let req = read_from_guest(&caller, ptr, len);
            let v: serde_json::Value = serde_json::from_str(&req).unwrap_or_default();
            let url = v["url"].as_str().unwrap_or("");
            let allowed = extract_https_host(url)
                .map(|h| caller.data().signed_hosts.contains(&h))
                .unwrap_or(false);
            let resp = if !allowed {
                caller.data_mut().logs.push(format!("[BLOCKED] signed_http_request denied: {url}"));
                r#"{"ok":false,"data":null,"error":{"code":"SIGNED_HOST_NOT_ALLOWED","message":"Host not in signedRequestHosts whitelist","retryable":false}}"#.to_string()
            } else if !caller.data_mut().signed_bucket.allow() {
                caller.data_mut().logs.push(format!("[RATE_LIMIT] signed_http_request throttled: {url}"));
                r#"{"ok":false,"data":null,"error":{"code":"RATE_LIMITED","message":"signed_http_request rate limit exceeded","retryable":true}}"#.to_string()
            } else {
                match forward_via_core_proxy(url) {
                    Ok((status, body)) => serde_json::json!({
                        "ok": status >= 200 && status < 300,
                        "data": { "status": status, "signedByCore": true, "body": body },
                        "error": if status >= 200 && status < 300 { serde_json::Value::Null } else { serde_json::json!({"code": "UPSTREAM_ERROR", "message": format!("HTTP {status}"), "retryable": true}) }
                    }).to_string(),
                    Err(e) => {
                        caller.data_mut().logs.push(format!("[SIGNED_ERR] {e}"));
                        serde_json::json!({
                            "ok": false,
                            "data": null,
                            "error": { "code": "UPSTREAM_ERROR", "message": e, "retryable": true }
                        }).to_string()
                    }
                }
            };
            write_to_guest(&mut caller, resp.as_bytes())
        })
        .map_err(|e| e.to_string())?;

    linker
        .func_wrap("fq_host", "storage_get", |mut caller: Caller<'_, HostState>, ptr: i32, len: i32| -> i64 {
            let resp = if !caller.data().storage_allowed {
                r#"{"ok":false,"data":null,"error":{"code":"PERMISSION_DENIED","message":"storage not declared","retryable":false}}"#.to_string()
            } else {
                let key = read_from_guest(&caller, ptr, len.min(128));
                let pid = caller.data().plugin_id.clone();
                let pkey = caller.data().publisher_key.clone();
                let found = crate::storage::kv_get(&pid, &pkey, &key)
                    .unwrap_or_else(|| caller.data().kv.get(&key).cloned());
                match found {
                    Some(val) => serde_json::json!({"ok": true, "data": val, "error": null}).to_string(),
                    None => r#"{"ok":true,"data":null,"error":null}"#.to_string(),
                }
            };
            write_to_guest(&mut caller, resp.as_bytes())
        })
        .map_err(|e| e.to_string())?;

    linker
        .func_wrap("fq_host", "storage_set", |mut caller: Caller<'_, HostState>, kp: i32, kl: i32, vp: i32, vl: i32| -> i32 {
            if !caller.data().storage_allowed || kl > 128 || vl > 65536 {
                return 1;
            }
            let k = read_from_guest(&caller, kp, kl);
            let v = read_from_guest(&caller, vp, vl);
            let pid = caller.data().plugin_id.clone();
            let pkey = caller.data().publisher_key.clone();
            if let Some(res) = crate::storage::kv_set(&pid, &pkey, &k, &v) {
                if res.is_err() {
                    return 2;
                }
            }
            caller.data_mut().kv.insert(k, v);
            0
        })
        .map_err(|e| e.to_string())?;

    linker
        .func_wrap("fq_host", "session_get", |mut caller: Caller<'_, HostState>, ptr: i32, len: i32| -> i64 {
            let resp = if !caller.data().storage_allowed {
                r#"{"ok":false,"data":null,"error":{"code":"PERMISSION_DENIED","message":"storage not declared","retryable":false}}"#.to_string()
            } else {
                let key = read_from_guest(&caller, ptr, len.min(128));
                let pid = caller.data().plugin_id.clone();
                let pkey = caller.data().publisher_key.clone();
                let found = crate::storage::session_get(&pid, &pkey, &key)
                    .unwrap_or_else(|| caller.data().session.get(&key).cloned());
                match found {
                    Some(val) => serde_json::json!({"ok": true, "data": val, "error": null}).to_string(),
                    None => r#"{"ok":true,"data":null,"error":null}"#.to_string(),
                }
            };
            write_to_guest(&mut caller, resp.as_bytes())
        })
        .map_err(|e| e.to_string())?;

    linker
        .func_wrap("fq_host", "session_set", |mut caller: Caller<'_, HostState>, kp: i32, kl: i32, vp: i32, vl: i32| -> i32 {
            if !caller.data().storage_allowed || kl > 128 || vl > 65536 {
                return 1;
            }
            let k = read_from_guest(&caller, kp, kl);
            let v = read_from_guest(&caller, vp, vl);
            let pid = caller.data().plugin_id.clone();
            let pkey = caller.data().publisher_key.clone();
            if let Some(res) = crate::storage::session_set(&pid, &pkey, &k, &v) {
                if res.is_err() {
                    return 2;
                }
            }
            caller.data_mut().session.insert(k, v);
            0
        })
        .map_err(|e| e.to_string())?;

    let instance = linker
        .instantiate(&mut store, &module)
        .map_err(|e| format!("instantiate: {e}"))?
        .start(&mut store)
        .map_err(|e| format!("start: {e}"))?;

    Ok(LoadedPlugin {
        manifest,
        trust_level,
        publisher_key,
        wasm_size: wasm_bytes.len(),
        store,
        instance,
    })
}

impl LoadedPlugin {
    pub fn invoke(&mut self, op: &str, req_json: &str, fuel: u64) -> Result<(String, u64, Duration), String> {
        let t0 = Instant::now();
        self.store.set_fuel(fuel).map_err(|e| e.to_string())?;
        let alloc = self
            .instance
            .get_typed_func::<i32, i32>(&self.store, "alloc")
            .map_err(|e| e.to_string())?;
        let dealloc = self
            .instance
            .get_typed_func::<(i32, i32), ()>(&self.store, "dealloc")
            .map_err(|e| e.to_string())?;
        let invoke = self
            .instance
            .get_typed_func::<(i32, i32, i32, i32), i64>(&self.store, "invoke")
            .map_err(|e| e.to_string())?;
        let memory = self
            .instance
            .get_memory(&self.store, "memory")
            .ok_or("missing memory export")?;

        let op_ptr = alloc.call(&mut self.store, op.len() as i32).map_err(|e| e.to_string())?;
        memory.write(&mut self.store, op_ptr as usize, op.as_bytes()).map_err(|e| e.to_string())?;
        let req_ptr = alloc.call(&mut self.store, req_json.len() as i32).map_err(|e| e.to_string())?;
        memory.write(&mut self.store, req_ptr as usize, req_json.as_bytes()).map_err(|e| e.to_string())?;

        let res = invoke.call(&mut self.store, (op_ptr, op.len() as i32, req_ptr, req_json.len() as i32));
        let remaining = self.store.get_fuel().unwrap_or(0);
        let consumed = fuel.saturating_sub(remaining);

        let _ = dealloc.call(&mut self.store, (op_ptr, op.len() as i32));
        let _ = dealloc.call(&mut self.store, (req_ptr, req_json.len() as i32));

        let packed = res.map_err(|e| format!("trap: {e} (fuel_consumed={consumed})"))?;
        let out_ptr = ((packed as u64) >> 32) as i32;
        let out_len = (packed as u64 & 0xffff_ffff) as i32;
        if out_len as usize > 4 * 1024 * 1024 {
            return Err("RESPONSE_TOO_LARGE".into());
        }
        let mut out_buf = vec![0u8; out_len.max(0) as usize];
        memory.read(&self.store, out_ptr as usize, &mut out_buf).map_err(|e| e.to_string())?;
        let _ = dealloc.call(&mut self.store, (out_ptr, out_len));
        Ok((String::from_utf8_lossy(&out_buf).into_owned(), consumed, t0.elapsed()))
    }

    pub fn memory_bytes(&self) -> usize {
        self.instance
            .get_memory(&self.store, "memory")
            .map(|m| m.data_size(&self.store))
            .unwrap_or(0)
    }

    pub fn logs(&self) -> &[String] {
        &self.store.data().logs
    }
}
