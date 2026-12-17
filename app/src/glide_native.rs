//! In-process bridge to the Glide computer-use engine (`src/glide/`, Zig).
//!
//! The engine is linked into this binary with the rest of the Zig core. Each
//! call is one JSON request and one JSON reply; see `docs/glide-engine.md`.
//! Calls are serialized behind one mutex because the engine keeps the last
//! snapshot (element ids refer to it). Every reply gets `ms`, the wall time of
//! the call, so callers can show and log latency. `halt` is the exception: it
//! skips the mutex (see `halt`).

use serde_json::{Value, json};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

unsafe extern "C" {
    fn vouy_glide_call(req: *const u8, req_len: usize, out_len: *mut usize) -> *mut u8;
    fn vouy_glide_free(reply: *mut u8, len: usize);
}

static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
/// The app's copy of the engine's emergency stop, set by `halt` and cleared
/// by `resume_for`. The per-OS paths in `computer.rs` act without the engine, so
/// they check this instead.
static HALTED: AtomicBool = AtomicBool::new(false);
/// Counts stops, so a resume for a request made before the latest stop does
/// nothing (see `resume_for`).
static STOPS: AtomicU64 = AtomicU64::new(0);
/// Held only while the latch flips, never during a call, so `halt` never
/// waits long. It keeps a stop from landing between a resume's check and
/// its flip.
static FLIP: Mutex<()> = Mutex::new(());
const HALT_REQUEST: &[u8] = br#"{"op":"halt"}"#;
const RESUME_REQUEST: &[u8] = br#"{"op":"resume"}"#;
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
    let mut value = engine_call(&bytes)?;
    if let Some(obj) = value.as_object_mut() {
        obj.insert("ms".into(), json!(ms_since(started)));
    }
    Ok(value)
}

/// One request to the engine, without the lock.
fn engine_call(req: &[u8]) -> Result<Value, String> {
    let mut len = 0usize;
    // SAFETY: `req` outlives the call; the engine returns a buffer it
    // allocated, which we copy and hand back with the same length.
    let reply = unsafe {
        let ptr = vouy_glide_call(req.as_ptr(), req.len(), &mut len);
        if ptr.is_null() {
            return Err("Glide engine is out of memory".into());
        }
        let out = std::slice::from_raw_parts(ptr, len).to_vec();
        vouy_glide_free(ptr, len);
        out
    };
    serde_json::from_slice(&reply).map_err(|e| format!("Glide engine reply: {e}"))
}

/// Turns on the engine's emergency stop: until `resume_for`, `act`, `do`,
/// `input` and `batch` fail at once with code `halted`, and a call under way
/// stops at its next check (docs/glide-engine.md, "halt and resume").
///
/// This skips the call lock on purpose. `call` holds that lock for a whole
/// call, so a halt sent through it would wait behind the very action it should
/// stop. The engine allows it: `halt` and `resume` only flip an atomic flag
/// and touch no other engine state. Returns false if the engine did not
/// confirm (the app's own copy is set either way).
pub fn halt() -> bool {
    let _flip = FLIP.lock().unwrap_or_else(|p| p.into_inner());
    STOPS.fetch_add(1, Ordering::SeqCst);
    HALTED.store(true, Ordering::SeqCst);
    latch(HALT_REQUEST)
}

/// How many stops there have been. Read it when the user makes a request and
/// pass it to `resume_for`.
pub fn stops() -> u64 {
    STOPS.load(Ordering::SeqCst)
}

/// Turns the emergency stop off for a request the user made when `stops`
/// read `seen`. Call it only for a new request from the user, off the UI
/// thread: it waits for the call in flight, so an action that started before
/// the stop ends at its next check instead of carrying on unstopped. Does
/// nothing and returns false if the user stopped again since `seen`.
pub fn resume_for(seen: u64) -> bool {
    let lock = LOCK.get_or_init(|| Mutex::new(()));
    let _guard = lock.lock().unwrap_or_else(|p| p.into_inner());
    let _flip = FLIP.lock().unwrap_or_else(|p| p.into_inner());
    if STOPS.load(Ordering::SeqCst) != seen {
        return false;
    }
    lift()
}

/// Clears the stop in the engine and the app's copy. Hold `FLIP`.
fn lift() -> bool {
    let ok = latch(RESUME_REQUEST);
    HALTED.store(false, Ordering::SeqCst);
    ok
}

/// True while the emergency stop is on. Reads the app's copy, so it is cheap
/// and never waits for the engine.
pub fn is_halted() -> bool {
    HALTED.load(Ordering::SeqCst)
}

fn latch(req: &[u8]) -> bool {
    engine_call(req).is_ok_and(|reply| ok(&reply))
}

/// Serializes tests that use the process-wide emergency stop, and turns the
/// stop off again when dropped, also after a failed assert.
#[cfg(test)]
pub struct TestLatch(#[allow(dead_code)] std::sync::MutexGuard<'static, ()>);

#[cfg(test)]
impl Drop for TestLatch {
    fn drop(&mut self) {
        let _flip = FLIP.lock().unwrap_or_else(|p| p.into_inner());
        lift();
    }
}

#[cfg(test)]
pub fn test_latch() -> TestLatch {
    static TEST_LOCK: Mutex<()> = Mutex::new(());
    TestLatch(TEST_LOCK.lock().unwrap_or_else(|p| p.into_inner()))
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

    #[test]
    fn latch_requests_are_the_engine_ops() {
        let halt: serde_json::Value = serde_json::from_slice(super::HALT_REQUEST).unwrap();
        let resume: serde_json::Value = serde_json::from_slice(super::RESUME_REQUEST).unwrap();
        assert_eq!(halt, json!({"op": "halt"}));
        assert_eq!(resume, json!({"op": "resume"}));
    }

    #[test]
    fn halt_refuses_actions_until_resume() {
        let _latch = super::test_latch();
        // No snapshot is taken, so the engine never reaches the desktop:
        // without the stop this act fails with not_found.
        let act = json!({"op": "act", "id": "e1", "action": "press", "ghost": true});
        assert!(super::halt());
        assert!(super::is_halted());
        let reply = super::call(&act).unwrap();
        assert_eq!(super::code(&reply), "halted", "{reply}");
        assert_eq!(reply["delivery"], "not_delivered");
        assert!(super::resume_for(super::stops()));
        assert!(!super::is_halted());
        let reply = super::call(&act).unwrap();
        assert!(!super::ok(&reply));
        assert_ne!(super::code(&reply), "halted", "{reply}");
    }

    #[test]
    fn halt_does_not_wait_for_the_call_lock() {
        let _latch = super::test_latch();
        let lock = super::LOCK.get_or_init(|| std::sync::Mutex::new(()));
        let held = lock.lock().unwrap_or_else(|p| p.into_inner());
        // `call` is blocked while the lock is held; halt is not.
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send((super::halt(), super::is_halted()));
        });
        let done = rx.recv_timeout(std::time::Duration::from_secs(5));
        drop(held);
        assert_eq!(done, Ok((true, true)));
    }

    #[test]
    fn resume_waits_for_the_call_in_flight_and_loses_to_a_later_stop() {
        let _latch = super::test_latch();
        super::halt();
        let seen = super::stops();
        let lock = super::LOCK.get_or_init(|| std::sync::Mutex::new(()));
        let held = lock.lock().unwrap_or_else(|p| p.into_inner());
        let waiter = std::thread::spawn(move || super::resume_for(seen));
        std::thread::sleep(std::time::Duration::from_millis(100));
        // The call in flight started before the stop, so it still runs halted.
        assert!(super::is_halted());
        drop(held);
        assert!(waiter.join().unwrap());
        assert!(!super::is_halted());

        // A stop after the request was made wins over that request's resume.
        let seen = super::stops();
        super::halt();
        assert!(!super::resume_for(seen));
        assert!(super::is_halted());
        let reply = super::call(&json!({"op": "act", "id": "e1", "action": "press", "ghost": true})).unwrap();
        assert_eq!(super::code(&reply), "halted", "{reply}");
    }
}
