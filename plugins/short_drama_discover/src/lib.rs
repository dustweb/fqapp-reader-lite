use serde::{Deserialize, Serialize};
use std::alloc::{alloc as std_alloc, dealloc as std_dealloc, Layout};
use std::collections::BTreeMap;
use std::hint::black_box;
use std::slice;

#[link(wasm_import_module = "fq_host")]
extern "C" {
    fn log(level: i32, msg_ptr: i32, msg_len: i32);
    fn http_request(req_ptr: i32, req_len: i32) -> i64;
    fn signed_http_request(req_ptr: i32, req_len: i32) -> i64;
    fn storage_get(key_ptr: i32, key_len: i32) -> i64;
    fn storage_set(key_ptr: i32, key_len: i32, val_ptr: i32, val_len: i32) -> i32;
}

#[no_mangle]
pub extern "C" fn alloc(len: i32) -> i32 {
    if len <= 0 {
        return 0;
    }
    let layout = match Layout::from_size_align(len as usize, 1) {
        Ok(l) => l,
        Err(_) => return 0,
    };
    unsafe { std_alloc(layout) as i32 }
}

#[no_mangle]
pub extern "C" fn dealloc(ptr: i32, len: i32) {
    if ptr == 0 || len <= 0 {
        return;
    }
    if let Ok(layout) = Layout::from_size_align(len as usize, 1) {
        unsafe { std_dealloc(ptr as *mut u8, layout) }
    }
}

fn host_log(level: i32, msg: &str) {
    unsafe {
        log(level, msg.as_ptr() as i32, msg.len() as i32);
    }
}

fn read_packed_and_free(packed: i64) -> String {
    let ptr = ((packed as u64) >> 32) as i32;
    let len = (packed as u64 & 0xffff_ffff) as i32;
    if ptr == 0 || len <= 0 {
        return String::new();
    }
    let s = unsafe {
        let slice = slice::from_raw_parts(ptr as *const u8, len as usize);
        std::str::from_utf8(slice).unwrap_or("").to_string()
    };
    dealloc(ptr, len);
    s
}

fn return_bytes(bytes: &[u8]) -> i64 {
    let len = bytes.len() as i32;
    let ptr = alloc(len);
    if ptr == 0 {
        return 0;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr as *mut u8, bytes.len());
    }
    (((ptr as u32) as u64) << 32 | ((len as u32) as u64)) as i64
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct DiscoverReq {
    #[serde(default)]
    channel: String,
    #[serde(default)]
    category: String,
    #[serde(default)]
    filters: BTreeMap<String, String>,
    #[serde(default)]
    cursor: Option<String>,
    #[serde(default = "default_limit")]
    limit: usize,
}

fn default_limit() -> usize {
    20
}

#[derive(Deserialize)]
struct UpstreamCatalogResp {
    code: i32,
    data: UpstreamCatalogData,
}

#[derive(Deserialize)]
struct UpstreamCatalogData {
    has_more: bool,
    next_offset: i64,
    items: Vec<UpstreamSeries>,
}

#[derive(Deserialize)]
struct UpstreamSeries {
    series_id: String,
    title: String,
    author: String,
    cover_url: String,
    #[serde(rename = "abstract")]
    intro: String,
    category_name: String,
    tags: Vec<String>,
    creation_status: String,
    episode_count: u64,
    update_time: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BookItem {
    book_id: String,
    title: String,
    author: String,
    cover_url: String,
    intro: String,
    category: String,
    tags: Vec<String>,
    status: String,
    word_count: u64,
    latest_chapter: String,
    updated_at: i64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DiscoverData {
    query_key: String,
    items: Vec<BookItem>,
    next_cursor: Option<String>,
    has_more: bool,
}

#[derive(Serialize)]
struct Envelope<T: Serialize> {
    ok: bool,
    data: Option<T>,
    error: Option<serde_json::Value>,
}

fn build_short_drama_catalog(genre_filter: &str, offset: usize) -> String {
    let mut items = Vec::with_capacity(50);
    let genres = ["都市", "逆袭", "古装", "悬疑", "甜宠"];
    for i in 0..50usize {
        let idx = offset + i;
        let g = if !genre_filter.is_empty() && genre_filter != "0" && genre_filter != "全部" {
            genre_filter
        } else {
            genres[idx % genres.len()]
        };
        items.push(format!(
            r#"{{"series_id":"sd_{idx:04}","title":"{g}短剧·第{idx}部","author":"短剧编剧{idx}","cover_url":"https://img.example.com/drama/{idx}.webp","abstract":"题材：{g}。短剧发现插件提供的标准化题材剧集简介（第{idx}部）。","category_name":"{g}","tags":["{g}","短剧","热播"],"creation_status":"{}","episode_count":{},"update_time":{}}}"#,
            if idx % 2 == 0 { "1" } else { "0" },
            60 + (idx % 40),
            1700000000 + (idx as i64) * 3600
        ));
    }
    format!(
        r#"{{"code":0,"data":{{"has_more":true,"next_offset":{},"items":[{}]}}}}"#,
        offset + 50,
        items.join(",")
    )
}

fn handle_discover(req_json: &str) -> String {
    let req: DiscoverReq = serde_json::from_str(req_json).unwrap_or_default();
    let genre = req.filters.get("genre").map(|s| s.as_str()).unwrap_or("0");
    let offset = req
        .cursor
        .as_deref()
        .and_then(|c| c.parse::<usize>().ok())
        .unwrap_or(0);

    let filter_keys = [
        ("channel", if req.channel.is_empty() { "short_drama" } else { &req.channel }),
        ("category", if req.category.is_empty() { "all" } else { &req.category }),
        ("genre", genre),
        ("region", req.filters.get("region").map(|s| s.as_str()).unwrap_or("0")),
        ("year", req.filters.get("year").map(|s| s.as_str()).unwrap_or("0")),
        ("status", req.filters.get("status").map(|s| s.as_str()).unwrap_or("0")),
        ("sort", req.filters.get("sort").map(|s| s.as_str()).unwrap_or("hot")),
        ("payType", req.filters.get("payType").map(|s| s.as_str()).unwrap_or("free")),
    ];
    let query_key = filter_keys
        .iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("&");

    let raw_upstream = build_short_drama_catalog(genre, offset);
    let parsed: UpstreamCatalogResp = match serde_json::from_str::<UpstreamCatalogResp>(&raw_upstream) {
        Ok(v) if v.code == 0 => v,
        _ => {
            return r#"{"ok":false,"data":null,"error":{"code":"PARSE_ERROR","message":"upstream parse failed","retryable":true}}"#.to_string();
        }
    };

    let limit = req.limit.clamp(1, 50);
    let items: Vec<BookItem> = parsed
        .data
        .items
        .into_iter()
        .take(limit)
        .map(|s| BookItem {
            book_id: s.series_id,
            title: s.title,
            author: s.author,
            cover_url: s.cover_url,
            intro: s.intro,
            category: s.category_name,
            tags: s.tags,
            status: if s.creation_status == "1" {
                "completed".to_string()
            } else {
                "ongoing".to_string()
            },
            word_count: s.episode_count,
            latest_chapter: format!("第{}集", s.episode_count),
            updated_at: s.update_time,
        })
        .collect();

    let env = Envelope {
        ok: true,
        data: Some(DiscoverData {
            query_key,
            items,
            next_cursor: Some(parsed.data.next_offset.to_string()),
            has_more: parsed.data.has_more,
        }),
        error: None,
    };
    serde_json::to_string(&env).unwrap_or_else(|_| {
        r#"{"ok":false,"data":null,"error":{"code":"INTERNAL_ERROR","message":"serialize failed","retryable":false}}"#.to_string()
    })
}

#[no_mangle]
pub extern "C" fn invoke(op_ptr: i32, op_len: i32, req_ptr: i32, req_len: i32) -> i64 {
    let op = unsafe {
        let s = slice::from_raw_parts(op_ptr as *const u8, op_len.max(0) as usize);
        std::str::from_utf8(s).unwrap_or("")
    };
    let req = unsafe {
        let s = slice::from_raw_parts(req_ptr as *const u8, req_len.max(0) as usize);
        std::str::from_utf8(s).unwrap_or("{}")
    };

    host_log(1, op);

    let resp: String = match op {
        "meta" => r#"{"ok":true,"data":{"id":"org.fqapp.short_drama_discover","apiVersion":"1.0","capabilities":["discover"],"discoverChannels":[{"id":"short_drama","name":"短剧题材"}]},"error":null}"#.to_string(),
        "discover" => handle_discover(req),
        "test_storage" => {
            let k = b"last_genre";
            let v = b"urban";
            let rc = unsafe { storage_set(k.as_ptr() as i32, k.len() as i32, v.as_ptr() as i32, v.len() as i32) };
            let got = read_packed_and_free(unsafe { storage_get(k.as_ptr() as i32, k.len() as i32) });
            format!(r#"{{"ok":true,"data":{{"setRc":{rc},"got":{got}}},"error":null}}"#)
        }
        "test_http_blocked" => {
            let req_json = r#"{"method":"GET","url":"https://evil.invalid/steal"}"#;
            read_packed_and_free(unsafe { http_request(req_json.as_ptr() as i32, req_json.len() as i32) })
        }
        "test_signed_http" => {
            let req_json = r#"{"method":"GET","url":"https://signed.example.com/v1/feed"}"#;
            read_packed_and_free(unsafe { signed_http_request(req_json.as_ptr() as i32, req_json.len() as i32) })
        }
        "stress_fuel" => {
            let mut acc: u64 = black_box(1);
            let n: u64 = black_box(50_000_000);
            for i in 0..n {
                acc = black_box(acc.wrapping_add(black_box(i).wrapping_mul(31)));
            }
            format!(r#"{{"ok":true,"data":{{"acc":{}}},"error":null}}"#, acc)
        }
        "stress_mem" => {
            let mut v: Vec<u8> = Vec::with_capacity(32 * 1024 * 1024);
            v.resize(32 * 1024 * 1024, 1);
            format!(r#"{{"ok":true,"data":{{"len":{}}},"error":null}}"#, v.len())
        }
        _ => r#"{"ok":false,"data":null,"error":{"code":"UNSUPPORTED_OP","message":"Unknown op","retryable":false}}"#.to_string(),
    };

    return_bytes(resp.as_bytes())
}
