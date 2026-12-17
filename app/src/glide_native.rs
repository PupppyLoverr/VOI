//! In-process bridge to the Glide computer-use engine (`src/glide/`, Zig).
//!
//! The engine is linked into this binary with the rest of the Zig core. Each
//! call is one JSON request and one JSON reply; see `docs/glide-engine.md`.
//! Calls are serialized behind one mutex because the engine keeps the last
//! snapshot (element ids refer to it). Every reply gets `ms`, the wall time of
//! the call, so callers can show and log latency.

use serde_json::{Value, json};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

unsafe extern "C" {
    fn vouy_glide_call(req: *const u8, req_len: usize, out_len: *mut usize) -> *mut u8;
    fn vouy_glide_free(reply: *mut u8, len: usize);
}

static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
static PROBE: OnceLock<Value> = OnceLock::new();
/// The latest probe and when it ran; see `capabilities`.
static CAPS: OnceLock<Mutex<(Instant, Value)>> = OnceLock::new();
/// How long a probe that found something missing is trusted. The user may
/// grant a permission (macOS Accessibility) while the app runs.
const REPROBE_AFTER: Duration = Duration::from_secs(30);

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
    let ms = ms_since(started);
    let mut value: Value = serde_json::from_slice(&reply).map_err(|e| format!("Glide engine reply: {e}"))?;
    if let Some(obj) = value.as_object_mut() {
        obj.insert("ms".into(), json!(ms));
    }
    Ok(value)
}

/// Like `call`, but a failed call becomes an engine-style failure reply
/// (`"code": "internal"`), so callers can treat both the same way.
pub fn call_or_fail(req: &Value) -> Value {
    call(req).unwrap_or_else(|e| json!({"ok": false, "code": "internal", "error": e}))
}

/// Milliseconds since `started`, rounded to two decimals like engine replies.
pub fn ms_since(started: Instant) -> f64 {
    (started.elapsed().as_secs_f64() * 100_000.0).round() / 100.0
}

/// The engine's capabilities as first probed in this process. Use
/// `tree_available`, `input_available` or `probe_summary` for the current
/// state, which picks up permissions granted later.
pub fn probe() -> &'static Value {
    PROBE.get_or_init(run_probe)
}

fn run_probe() -> Value {
    call(&json!({"op": "probe"})).unwrap_or_else(|e| json!({"ok": false, "error": e}))
}

/// The latest probe. A probe that found everything is kept; one that found a
/// gap is repeated after `REPROBE_AFTER`. The engine runs outside the lock.
fn capabilities() -> Value {
    let caps = CAPS.get_or_init(|| Mutex::new((Instant::now(), probe().clone())));
    {
        let cached = caps.lock().unwrap_or_else(|p| p.into_inner());
        if complete(&cached.1) || cached.0.elapsed() < REPROBE_AFTER {
            return cached.1.clone();
        }
    }
    let fresh = run_probe();
    *caps.lock().unwrap_or_else(|p| p.into_inner()) = (Instant::now(), fresh.clone());
    fresh
}

fn complete(p: &Value) -> bool {
    ["tree", "actions", "input"].iter().all(|k| p[*k].as_bool() == Some(true))
}

/// True when the accessibility tree can be read natively.
pub fn tree_available() -> bool {
    capabilities()["tree"].as_bool().unwrap_or(false)
}

/// True when synthetic input can be posted natively.
pub fn input_available() -> bool {
    capabilities()["input"].as_bool().unwrap_or(false)
}

/// True when the reply reports success.
pub fn ok(reply: &Value) -> bool {
    reply["ok"].as_bool().unwrap_or(false)
}

/// The failure code of a reply (`unsupported`, `permission`, ...), or "".
pub fn code(reply: &Value) -> &str {
    reply["code"].as_str().unwrap_or("")
}

/// The probe fields a model or a status line needs.
pub fn probe_summary() -> Value {
    summarize_probe(&capabilities())
}

fn summarize_probe(p: &Value) -> Value {
    let reason = p["reason"].as_str().filter(|r| !r.is_empty()).or_else(|| p["error"].as_str()).unwrap_or("");
    json!({
        "backend": p["backend"].as_str().unwrap_or("none"),
        "tree": p["tree"].as_bool().unwrap_or(false),
        "actions": p["actions"].as_bool().unwrap_or(false),
        "input": p["input"].as_bool().unwrap_or(false),
        "reason": reason,
    })
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    #[test]
    fn probe_summary_reads_capabilities_and_falls_back_to_the_error() {
        let full = super::summarize_probe(&json!({"ok": true, "backend": "atspi+xtest", "tree": true, "actions": true, "input": false, "reason": "no XTest"}));
        assert_eq!(full, json!({"backend": "atspi+xtest", "tree": true, "actions": true, "input": false, "reason": "no XTest"}));
        let failed = super::summarize_probe(&json!({"ok": false, "code": "internal", "error": "not implemented"}));
        assert_eq!(failed["backend"], "none");
        assert_eq!(failed["tree"], false);
        assert_eq!(failed["reason"], "not implemented");
    }

    #[test]
    fn only_a_probe_with_every_capability_is_kept_for_good() {
        assert!(super::complete(&json!({"ok": true, "tree": true, "actions": true, "input": true})));
        assert!(!super::complete(&json!({"ok": true, "tree": true, "actions": true, "input": false})));
        assert!(!super::complete(&json!({"ok": false, "code": "internal", "error": "not implemented"})));
    }

    #[test]
    fn code_is_empty_when_missing() {
        assert_eq!(super::code(&json!({"ok": false, "code": "permission"})), "permission");
        assert_eq!(super::code(&json!({"ok": true})), "");
    }
}
