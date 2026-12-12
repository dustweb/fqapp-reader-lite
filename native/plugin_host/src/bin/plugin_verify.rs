use fq_plugin_host::{load_plugin_zip, DEFAULT_FUEL};
use std::env;

fn main() {
    let zip_path = env::args().nth(1).expect("usage: plugin_verify <plugin.zip>");
    let mut plugin = load_plugin_zip(&zip_path).expect("load_plugin_zip failed");

    println!("=== fq_plugin_host Verification (wasmi, no-JIT) ===");
    println!("Plugin: {} ({} v{})", plugin.manifest.name, plugin.manifest.id, plugin.manifest.version);
    println!("WASM size: {} bytes", plugin.wasm_size);

    let discover_req = r#"{"channel":"short_drama","category":"all","filters":{"genre":"都市","region":"大陆","year":"2026","status":"1","sort":"hot","payType":"free"},"cursor":null,"limit":50}"#;

    let (meta_out, meta_fuel, meta_dt) = plugin.invoke("meta", "{}", DEFAULT_FUEL).expect("meta");
    assert!(meta_out.contains("\"ok\":true"));
    println!("op=meta             time={:.3} ms fuel={} ok=true", meta_dt.as_secs_f64() * 1000.0, meta_fuel);

    let (disc_out, disc_fuel, disc_dt) = plugin.invoke("discover", discover_req, DEFAULT_FUEL).expect("discover");
    assert!(disc_out.contains("\"ok\":true"));
    assert!(disc_out.contains("sd_0000"));
    println!("op=discover         time={:.3} ms fuel={} resp_len={} mem={} KiB ok=true",
        disc_dt.as_secs_f64() * 1000.0, disc_fuel, disc_out.len(), plugin.memory_bytes() / 1024);

    let (kv_out, _, _) = plugin.invoke("test_storage", "{}", DEFAULT_FUEL).expect("storage");
    assert!(kv_out.contains("urban"));
    println!("op=test_storage     ok=true");

    let (blk_out, _, _) = plugin.invoke("test_http_blocked", "{}", DEFAULT_FUEL).expect("http_blocked");
    assert!(blk_out.contains("HOST_NOT_ALLOWED"));
    println!("op=http_blocked     blocked=true");

    // Trigger signed_http_request burst (10 allowed, 11th rate-limited)
    let mut throttled = false;
    for _ in 0..12 {
        let (out, _, _) = plugin.invoke("test_signed_http", "{}", DEFAULT_FUEL).expect("signed_http");
        if out.contains("RATE_LIMITED") {
            throttled = true;
            break;
        }
    }
    assert!(throttled, "signed_http_request rate limiter must trigger");
    println!("op=signed_ratelimit throttled=true");

    let fuel_trap = plugin.invoke("stress_fuel", "{}", 100_000);
    assert!(fuel_trap.is_err(), "stress_fuel must trap on fuel exhaustion");
    println!("sandbox=fuel_trap   {:?}", fuel_trap.err().unwrap());

    let mem_trap = plugin.invoke("stress_mem", "{}", DEFAULT_FUEL);
    assert!(mem_trap.is_err(), "stress_mem must trap on 16 MiB memory limit");
    println!("sandbox=mem_trap    {:?}", mem_trap.err().unwrap());

    println!("ALL VERIFICATION CHECKS PASSED!");
}
