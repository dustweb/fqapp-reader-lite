use fq_plugin_host::{load_plugin_zip, MAX_UNCOMPRESSED_BYTES, MAX_WASM_BYTES, MAX_ZIP_BYTES};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{Cursor, Write};
use tempfile::NamedTempFile;
use zip::{write::SimpleFileOptions, CompressionMethod, ZipWriter};

const WASM: &[u8] = b"\0asm\x01\0\0\0";

fn manifest(wasm: &[u8]) -> Value {
    json!({
        "manifestVersion": 1, "apiVersion": "1.0", "id": "test.zip.safety",
        "name": "ZIP safety", "version": "1.0.0", "entry": "plugin.wasm",
        "sha256": format!("{:x}", Sha256::digest(wasm)), "permissions": {}
    })
}

fn package(manifest: Value, wasm: &[u8], extras: &[(&str, &[u8], bool)]) -> Vec<u8> {
    let mut writer = ZipWriter::new(Cursor::new(Vec::new()));
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    writer.start_file("manifest.json", options).unwrap();
    writer.write_all(manifest.to_string().as_bytes()).unwrap();
    writer.start_file("plugin.wasm", options).unwrap();
    writer.write_all(wasm).unwrap();
    for (name, content, symlink) in extras {
        if *symlink {
            writer.add_symlink(*name, "../../outside", options).unwrap();
        } else {
            writer.start_file(*name, options).unwrap();
            writer.write_all(content).unwrap();
        }
    }
    writer.finish().unwrap().into_inner()
}

fn error(bytes: &[u8]) -> String {
    let mut file = NamedTempFile::new().unwrap();
    file.write_all(bytes).unwrap();
    match load_plugin_zip(file.path().to_str().unwrap()) {
        Ok(_) => panic!("malicious or invalid ZIP was accepted"),
        Err(error) => error,
    }
}

fn central_header(bytes: &[u8], name: &[u8]) -> usize {
    bytes
        .windows(4)
        .enumerate()
        .find_map(|(offset, magic)| {
            (magic == b"PK\x01\x02"
                && bytes.get(offset + 46..offset + 46 + name.len()) == Some(name))
            .then_some(offset)
        })
        .unwrap()
}

#[test]
fn valid_deflated_plugin_loads() {
    let bytes = package(manifest(WASM), WASM, &[]);
    let mut file = NamedTempFile::new().unwrap();
    file.write_all(&bytes).unwrap();
    let plugin = load_plugin_zip(file.path().to_str().unwrap()).unwrap();
    assert_eq!(plugin.manifest.id, "test.zip.safety");
    assert_eq!(plugin.wasm_size, WASM.len());
}

#[test]
fn rejects_dual_header_filename_cloaking_even_in_unused_entry() {
    let mut bytes = package(manifest(WASM), WASM, &[("hidden.sh", b"payload", false)]);
    let header = central_header(&bytes, b"hidden.sh");
    bytes[header + 46..header + 55].copy_from_slice(b"benign.md");
    let result = error(&bytes);
    assert!(result.contains("header inconsistency"), "{result}");
}

#[test]
fn rejects_symlink_even_in_unused_entry() {
    let bytes = package(manifest(WASM), WASM, &[("link", b"", true)]);
    let result = error(&bytes);
    assert!(result.contains("symlink"), "{result}");
}

#[test]
fn rejects_manifest_or_wasm_marked_as_symlink() {
    for name in [b"manifest.json".as_slice(), b"plugin.wasm".as_slice()] {
        let mut bytes = package(manifest(WASM), WASM, &[]);
        let header = central_header(&bytes, name);
        bytes[header + 5] = 3; // Unix creator, S_IFLNK | 0777.
        bytes[header + 38..header + 42].copy_from_slice(&0xa1ff_0000u32.to_le_bytes());
        let result = error(&bytes);
        assert!(result.contains("symlink"), "{result}");
    }
}

#[test]
fn rejects_dual_header_compression_mismatch() {
    let mut bytes = package(manifest(WASM), WASM, &[]);
    bytes[8..10].copy_from_slice(&0u16.to_le_bytes());
    let result = error(&bytes);
    assert!(result.contains("header inconsistency"), "{result}");
}

#[test]
fn rejects_symlink_with_huge_declared_target_without_allocation() {
    let mut bytes = package(manifest(WASM), WASM, &[("link", b"", true)]);
    let header = central_header(&bytes, b"link");
    // The high-severity advisory trusts the symlink's uncompressed size when
    // allocating. The host must reject the entry without reading its target.
    let local =
        u32::from_le_bytes(bytes[header + 42..header + 46].try_into().unwrap()) as usize;
    bytes[header + 24..header + 28].copy_from_slice(&0x7fff_ffffu32.to_le_bytes());
    bytes[local + 22..local + 26].copy_from_slice(&0x7fff_ffffu32.to_le_bytes());
    let result = error(&bytes);
    assert!(result.contains("symlink"), "{result}");
}

#[test]
fn rejects_unsafe_paths() {
    for name in [
        "../outside",
        "/absolute",
        "dir\\outside",
        "nested/../outside",
    ] {
        let result = error(&package(manifest(WASM), WASM, &[(name, b"", false)]));
        assert!(result.contains("unsafe zip entry path"), "{name}: {result}");
    }
}

#[test]
fn rejects_excess_entries() {
    let names: Vec<_> = (0..15).map(|i| format!("extra{i}")).collect();
    let extras: Vec<_> = names
        .iter()
        .map(|name| (name.as_str(), &b""[..], false))
        .collect();
    assert!(error(&package(manifest(WASM), WASM, &extras)).contains("entry count exceeds 16"));
}

#[test]
fn rejects_oversized_zip_before_parsing() {
    let file = NamedTempFile::new().unwrap();
    file.as_file().set_len(MAX_ZIP_BYTES + 1).unwrap();
    let result = load_plugin_zip(file.path().to_str().unwrap())
        .err()
        .unwrap();
    assert!(result.contains("ZIP exceeds 8 MiB"), "{result}");
}

#[test]
fn rejects_excess_uncompressed_bytes() {
    let padding = vec![0; MAX_UNCOMPRESSED_BYTES as usize];
    let bytes = package(manifest(WASM), WASM, &[("padding", &padding, false)]);
    assert!(bytes.len() < MAX_ZIP_BYTES as usize);
    assert!(error(&bytes).contains("uncompressed size exceeds 24 MiB"));
}

#[test]
fn rejects_oversized_wasm() {
    let wasm = vec![0; MAX_WASM_BYTES + 1];
    assert!(error(&package(manifest(&wasm), &wasm, &[])).contains("WASM exceeds 16 MiB"));
}

#[test]
fn rejects_manifest_and_api_version_changes() {
    let mut value = manifest(WASM);
    value["manifestVersion"] = json!(2);
    assert!(error(&package(value, WASM, &[])).contains("unsupported manifestVersion"));
    let mut value = manifest(WASM);
    value["apiVersion"] = json!("2.0");
    assert!(error(&package(value, WASM, &[])).contains("UNSUPPORTED_API_VERSION"));
}

#[test]
fn rejects_wasm_hash_mismatch() {
    let mut value = manifest(WASM);
    value["sha256"] = json!("00".repeat(32));
    assert!(error(&package(value, WASM, &[])).contains("SHA-256 mismatch"));
}

#[test]
fn rejects_encrypted_entries_without_enabling_decryption() {
    let mut bytes = package(manifest(WASM), WASM, &[("encrypted", b"ciphertext", false)]);
    let header = central_header(&bytes, b"encrypted");
    let local = u32::from_le_bytes(bytes[header + 42..header + 46].try_into().unwrap()) as usize;
    bytes[header + 8] |= 1;
    bytes[local + 6] |= 1;
    let result = error(&bytes);
    assert!(result.contains("Password required"), "{result}");
}
