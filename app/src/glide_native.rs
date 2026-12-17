//! In-process bridge to the Glide computer-use engine (`src/glide/`, Zig).
//!
//! The engine is linked into this binary with the rest of the Zig core. Each
//! call is one JSON request and one JSON reply; see `docs/glide-engine.md`.
//! Calls are serialized behind one mutex because the engine keeps the last
//! snapshot (element ids refer to it). Every reply gets `ms`, the wall time of
//! the call, so callers can show and log latency.

use serde_json::{Value, json};
use std::sync::{Mutex, OnceLock};
use std::time::Instant;

unsafe extern "C" {
    fn vouy_glide_call(req: *const u8, req_len: usize, out_len: *mut usize) -> *mut u8;
    fn vouy_glide_free(reply: *mut u8, len: usize);
}

static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
static PROBE: OnceLock<Value> = OnceLock::new();

/// Runs one engine request. Errors are engine replies with `"ok": false`
/// passed through as `Ok`; `Err` means the call itself failed.
pub fn call(req: &Value) -> Result<Value, String> {
    let bytes = serde_json::to_vec(req).map_err(|e| e.to_string())?;
    let lock = LOCK.get_or_init(|| Mutex::new(()));
    let _guard = lock.lock().unwrap_or_else(|p| p.into_inner());
    let started = Instant::now();
    let mut len = 0usize;
    // SAFETY: `bytes` outlives the call; the engine returns a buffer it
    // allocated, which we copy and hand back with the same length.
    let reply = unsafe {
        let ptr = vouy_glide_call(bytes.as_ptr(), bytes.len(), &mut len);
        if ptr.is_null() {
            return Err("Glide engine is out of memory".into());
        }
        let out = std::slice::from_raw_parts(ptr, len).to_vec();
        vouy_glide_free(ptr, len);
        out
    };
    let ms = started.elapsed().as_secs_f64() * 1000.0;
    let mut value: Value = serde_json::from_slice(&reply).map_err(|e| format!("Glide engine reply: {e}"))?;
    if let Some(obj) = value.as_object_mut() {
        obj.insert("ms".into(), json!((ms * 100.0).round() / 100.0));
    }
    Ok(value)
}

/// The engine's capabilities on this machine, probed once.
pub fn probe() -> &'static Value {
    PROBE.get_or_init(|| call(&json!({"op": "probe"})).unwrap_or_else(|e| json!({"ok": false, "error": e})))
}

/// True when the accessibility tree can be read natively.
pub fn tree_available() -> bool {
    probe()["tree"].as_bool().unwrap_or(false)
}

/// True when synthetic input can be posted natively.
pub fn input_available() -> bool {
    probe()["input"].as_bool().unwrap_or(false)
}

/// True when the reply reports success.
pub fn ok(reply: &Value) -> bool {
    reply["ok"].as_bool().unwrap_or(false)
}
