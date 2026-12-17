//! Input lease for several agents on one desktop: the Glide panel (the
//! user), coding agent sessions and Crew teammates.
//!
//! - Live input (synthetic keys and pointer, opening apps, anything that can
//!   move focus) is exclusive. The first Live call takes the lease; each call
//!   renews it; it ends with `release(owner)` (end of a turn, stop, halt) or
//!   after `IDLE` without a call. Another owner waits up to `WAIT`, watching
//!   the stop, then gets a `busy` reply naming the holder. The user preempts
//!   teammates and agent sessions, never the other way round.
//! - Element actions in Ghost mode run in parallel. An owner that does not
//!   hold the Live lease has its element actions sent with `"ghost": true`, so
//!   they never fall back to input.
//! - Two owners never act on the same element at once, and a field one owner
//!   is filling stays theirs until their turn ends.
//! - Reads (snapshot, find, probe, ...) never wait.
#![allow(dead_code)]

use std::collections::HashMap;
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

/// Idle time after which a Live lease or a field claim lapses.
pub const IDLE: Duration = Duration::from_secs(8);
/// How long a competing owner waits for the Live lease.
pub const WAIT: Duration = Duration::from_millis(1500);
/// Longest single wait between stop checks.
const TICK: Duration = Duration::from_millis(25);

/// Who drives the desktop. The engine session name follows the same split.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Owner {
    /// The Glide panel and HUD: the user's own requests.
    User,
    /// A coding agent session, by session id.
    Chat(String),
    /// A Crew teammate, by teammate id.
    Crew(String),
    /// A paired device driving this computer through `remote_server`, by a
    /// short hash of its token.
    Remote(String),
}

impl Owner {
    /// Engine session name: `glide`, `chat:<sid>`, `crew:<id>` or `remote:<id>`.
    pub fn session(&self) -> String {
        match self {
            Owner::User => "glide".into(),
            Owner::Chat(sid) => format!("chat:{sid}"),
            Owner::Crew(id) => format!("crew:{id}"),
            Owner::Remote(id) => format!("remote:{id}"),
        }
    }

    pub fn is_user(&self) -> bool {
        matches!(self, Owner::User)
    }
}

/// How a request uses the desktop.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Class {
    /// Reads and display only.
    Read,
    /// An element action that cannot fall back to input (`"ghost": true`).
    Element,
    /// Synthetic input, or anything that can move focus or open things.
    Live,
}

const READ_OPS: &[&str] = &[
    "snapshot", "find", "apps", "locate", "probe", "classify", "read_ui", "inspect_state", "screenshot", "clipboard_get", "wait",
    "overlay", "settle", "takeover", "config", "halt", "resume", "halo", "activity", "end_session",
];

/// Element actions that move keyboard focus or open menus: Live even in Ghost.
const FOCUS_ACTIONS: &[&str] = &["focus", "show_menu", "expand"];

/// Read steps a batch may carry beside element actions.
const BATCH_READS: &[&str] = &["snapshot", "find", "apps", "locate", "classify", "probe", "settle", "wait", "screenshot", "read_ui", "inspect_state"];

/// The op of a request or batch step. The engine shape names it in `op`; the
/// `computer_use` shape names it in `action`.
fn op_of(req: &Value) -> &str {
    req["op"].as_str().or(req["action"].as_str()).unwrap_or("")
}

/// The element action of an `act`. The engine shape puts it in `action`; the
/// `computer_use` shape puts it in `element_action` (its `action` is `act`).
fn verb_of(req: &Value) -> &str {
    if let Some(v) = req["element_action"].as_str().filter(|v| !v.trim().is_empty()) {
        return v;
    }
    match req["action"].as_str() {
        Some(v) if req["op"].is_string() && v != "act" && !v.trim().is_empty() => v,
        _ if !req["value"].is_null() => "set_value",
        _ => "press",
    }
}

/// An `act` that can run as an element action without input or focus.
fn element_act(req: &Value) -> bool {
    op_of(req) == "act" && req["ghost"] == json!(true) && !FOCUS_ACTIONS.contains(&verb_of(req))
}

/// The class of an engine or legacy `computer_use` request.
///
/// `do` is always Live: in Ghost mode the engine still opens apps and links
/// and runs menu shortcuts, and each of these can move focus. A batch is an
/// element action only when it has steps and every step is a Ghost `act` (or
/// a read). The batch's own `ghost` flag does not count: neither the engine
/// nor `computer_use` passes it on to the steps. Both shapes are read: engine
/// (`steps`, `action`) and `computer_use` (`actions`, `element_action`).
pub fn classify(req: &Value) -> Class {
    let op = op_of(req);
    if READ_OPS.contains(&op) {
        return Class::Read;
    }
    match op {
        "act" => {
            if element_act(req) {
                Class::Element
            } else {
                Class::Live
            }
        }
        "batch" => {
            let steps = req["steps"].as_array().or(req["actions"].as_array()).map(Vec::as_slice).unwrap_or(&[]);
            let element = !steps.is_empty() && steps.iter().all(|s| BATCH_READS.contains(&op_of(s)) || element_act(s));
            if element { Class::Element } else { Class::Live }
        }
        // do, input, the legacy pointer and keyboard ops, open_app,
        // open_url, focus_window, window_action, browser, applescript,
        // clipboard_set and anything unknown.
        _ => Class::Live,
    }
}

/// True when a Live request can run as an element action instead. Only an
/// `act` that does not move focus: a `do` may open apps or links.
fn downgradable(req: &Value) -> bool {
    op_of(req) == "act" && !FOCUS_ACTIONS.contains(&verb_of(req))
}

fn with_ghost(req: &Value) -> Value {
    let mut out = req.clone();
    if let Some(obj) = out.as_object_mut() {
        obj.remove("live");
        obj.insert("ghost".into(), json!(true));
    }
    out
}

/// A refused request: who holds what.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Busy {
    pub holder: String,
    /// The field or element the holder is using, when that is the conflict.
    pub field: Option<String>,
    /// The user stopped while this request waited.
    pub halted: bool,
}

impl Busy {
    pub fn message(&self) -> String {
        if self.halted {
            return "Stopped.".into();
        }
        match &self.field {
            Some(label) => format!("{} is using \"{label}\". Pick another element or wait.", self.holder),
            None => format!("{} is using the keyboard and pointer. Use element actions or wait.", self.holder),
        }
    }

    /// The engine-shaped reply.
    pub fn reply(&self) -> Value {
        let code = if self.halted { "halted" } else { "busy" };
        json!({"ok": false, "code": code, "error": self.message(), "holder": self.holder, "delivery": "not_delivered"})
    }
}

/// An element target: a stable identity (such as `"<pid>:<key>"` from the
/// engine's `locate`, or `"<pid>:<id>"` while every owner shares one engine
/// snapshot) and a label for messages.
#[derive(Clone, Copy, Debug)]
pub struct Target<'a> {
    pub key: &'a str,
    pub label: &'a str,
}

struct LiveLease {
    owner: Owner,
    name: String,
    until: Instant,
}

struct Claim {
    owner: Owner,
    name: String,
    label: String,
    /// Kept until the owner's turn ends (a field being filled).
    held: bool,
    /// Requests on this element in flight.
    inflight: usize,
}

#[derive(Default)]
struct State {
    live: Option<LiveLease>,
    claims: HashMap<String, Claim>,
    seen: HashMap<Owner, Instant>,
}

type Clock = Arc<dyn Fn() -> Instant + Send + Sync>;

pub struct Leases {
    state: Mutex<State>,
    cv: Condvar,
    clock: Clock,
    idle: Duration,
    wait: Duration,
}

/// Permission for one request. Dropping it ends the element's in-flight
/// claim (a held field claim stays until `release`).
pub struct Ticket<'a> {
    leases: &'a Leases,
    target: Option<String>,
    pub class: Class,
    /// Send the request with `"ghost": true`.
    pub ghost: bool,
}

impl Ticket<'_> {
    /// The request as it should be sent.
    pub fn apply(&self, req: &Value) -> Value {
        if self.ghost { with_ghost(req) } else { req.clone() }
    }
}

impl Drop for Ticket<'_> {
    fn drop(&mut self) {
        let Some(key) = self.target.take() else { return };
        let mut st = self.leases.lock();
        if let Some(c) = st.claims.get_mut(&key) {
            c.inflight = c.inflight.saturating_sub(1);
            if c.inflight == 0 && !c.held {
                st.claims.remove(&key);
            }
        }
        drop(st);
        self.leases.cv.notify_all();
    }
}

impl Default for Leases {
    fn default() -> Self {
        Leases::new()
    }
}

impl Leases {
    pub fn new() -> Leases {
        Leases::with(Arc::new(Instant::now), IDLE, WAIT)
    }

    /// With an injected clock (for expiry) and limits, for tests.
    pub fn with(clock: Clock, idle: Duration, wait: Duration) -> Leases {
        Leases { state: Mutex::new(State::default()), cv: Condvar::new(), clock, idle, wait }
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Drops a lapsed Live lease and the claims of owners idle too long.
    fn expire(&self, st: &mut State, now: Instant) {
        if st.live.as_ref().is_some_and(|l| l.until <= now) {
            st.live = None;
        }
        let idle = self.idle;
        let stale: Vec<Owner> = st.seen.iter().filter(|(_, t)| now.saturating_duration_since(**t) >= idle).map(|(o, _)| o.clone()).collect();
        for owner in stale {
            st.seen.remove(&owner);
            st.claims.retain(|_, c| c.owner != owner || c.inflight > 0);
        }
    }

    /// Checks and records the element claim for `owner`.
    fn claim(st: &mut State, owner: &Owner, name: &str, target: Target<'_>, held: bool) -> Result<(), Busy> {
        if let Some(c) = st.claims.get_mut(target.key) {
            if c.owner != *owner {
                return Err(Busy { holder: c.name.clone(), field: Some(c.label.clone()), halted: false });
            }
            c.inflight += 1;
            c.held |= held;
            return Ok(());
        }
        st.claims.insert(
            target.key.to_string(),
            Claim { owner: owner.clone(), name: name.to_string(), label: target.label.to_string(), held, inflight: 1 },
        );
        Ok(())
    }

    /// Asks to run `req` as `owner` (shown to others as `name`). `target`
    /// names the element an `act` touches. `halted` is polled while waiting.
    pub fn begin(&self, owner: &Owner, name: &str, req: &Value, target: Option<Target<'_>>, halted: &dyn Fn() -> bool) -> Result<Ticket<'_>, Busy> {
        let mut class = classify(req);
        if class == Class::Read {
            return Ok(Ticket { leases: self, target: None, class, ghost: false });
        }
        let held = op_of(req) == "act" && matches!(verb_of(req), "set_value" | "focus");
        let started = Instant::now();
        let mut st = self.lock();
        loop {
            let now = (self.clock)();
            self.expire(&mut st, now);
            st.seen.insert(owner.clone(), now);
            let mut ghost = false;
            if class == Class::Live {
                let free = match &st.live {
                    None => true,
                    Some(l) => l.owner == *owner || (owner.is_user() && !l.owner.is_user()),
                };
                if free {
                    if let Some(t) = target {
                        Self::claim(&mut st, owner, name, t, held)?;
                    }
                    st.live = Some(LiveLease { owner: owner.clone(), name: name.to_string(), until: now + self.idle });
                    return Ok(Ticket { leases: self, target: target.map(|t| t.key.to_string()), class, ghost: false });
                }
                if downgradable(req) {
                    class = Class::Element;
                    ghost = true;
                } else {
                    let holder = st.live.as_ref().map(|l| l.name.clone()).unwrap_or_default();
                    if halted() {
                        return Err(Busy { holder, field: None, halted: true });
                    }
                    let left = self.wait.saturating_sub(started.elapsed());
                    if left.is_zero() {
                        return Err(Busy { holder, field: None, halted: false });
                    }
                    st = self.cv.wait_timeout(st, left.min(TICK)).unwrap_or_else(|e| e.into_inner()).0;
                    continue;
                }
            }
            // Element: parallel, unless another owner is on the same element.
            // An owner without the Live lease never falls back to input.
            let holds_live = st.live.as_ref().is_some_and(|l| l.owner == *owner);
            ghost |= !holds_live && req["ghost"] != json!(true);
            if let Some(t) = target {
                Self::claim(&mut st, owner, name, t, held)?;
            }
            if holds_live && let Some(l) = st.live.as_mut() {
                l.until = now + self.idle;
            }
            return Ok(Ticket { leases: self, target: target.map(|t| t.key.to_string()), class, ghost });
        }
    }

    /// Keeps a field for `owner` until `release` (before typing into it).
    pub fn hold_field(&self, owner: &Owner, name: &str, target: Target<'_>) -> Result<(), Busy> {
        let mut st = self.lock();
        let now = (self.clock)();
        self.expire(&mut st, now);
        st.seen.insert(owner.clone(), now);
        Self::claim(&mut st, owner, name, target, true)?;
        if let Some(c) = st.claims.get_mut(target.key) {
            c.inflight -= 1;
        }
        Ok(())
    }

    /// Ends `owner`'s turn: its Live lease and every element it holds.
    pub fn release(&self, owner: &Owner) {
        let mut st = self.lock();
        if st.live.as_ref().is_some_and(|l| l.owner == *owner) {
            st.live = None;
        }
        st.claims.retain(|_, c| c.owner != *owner);
        st.seen.remove(owner);
        drop(st);
        self.cv.notify_all();
    }

    /// The user's stop: everything is released and waiters give up.
    pub fn release_all(&self) {
        *self.lock() = State::default();
        self.cv.notify_all();
    }

    /// Who holds the Live lease now (for the place label, "Ada · Live").
    pub fn live_holder(&self) -> Option<(Owner, String)> {
        let mut st = self.lock();
        let now = (self.clock)();
        self.expire(&mut st, now);
        st.live.as_ref().map(|l| (l.owner.clone(), l.name.clone()))
    }

    /// Runs `f` with the lease: a `busy` reply instead when refused.
    pub fn call(
        &self,
        owner: &Owner,
        name: &str,
        req: &Value,
        target: Option<Target<'_>>,
        halted: &dyn Fn() -> bool,
        f: impl FnOnce(&Value) -> Result<Value, String>,
    ) -> Result<Value, String> {
        match self.begin(owner, name, req, target, halted) {
            Ok(ticket) => {
                let sent = ticket.apply(req);
                let out = f(&sent);
                drop(ticket);
                out
            }
            Err(busy) => Ok(busy.reply()),
        }
    }
}

static GLOBAL: OnceLock<Leases> = OnceLock::new();

/// The app-wide lease manager.
pub fn global() -> &'static Leases {
    GLOBAL.get_or_init(Leases::new)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
    use std::thread;

    fn never() -> bool {
        false
    }

    fn fast() -> Leases {
        Leases::with(Arc::new(Instant::now), IDLE, Duration::from_millis(150))
    }

    fn ada() -> Owner {
        Owner::Crew("ada".into())
    }

    fn bo() -> Owner {
        Owner::Crew("bo".into())
    }

    fn key(combo: &str) -> Value {
        json!({"op": "input", "kind": "key", "combo": combo})
    }

    #[test]
    fn classifies_requests() {
        assert_eq!(classify(&json!({"op": "snapshot"})), Class::Read);
        assert_eq!(classify(&json!({"op": "find", "query": "x"})), Class::Read);
        assert_eq!(classify(&json!({"action": "screenshot"})), Class::Read);
        assert_eq!(classify(&json!({"op": "act", "id": "e1", "action": "press", "ghost": true})), Class::Element);
        assert_eq!(classify(&json!({"op": "act", "id": "e1", "action": "focus", "ghost": true})), Class::Live);
        assert_eq!(classify(&json!({"op": "act", "id": "e1", "action": "press"})), Class::Live);
        // A Ghost `do` can still open apps and links: Live.
        assert_eq!(classify(&json!({"op": "do", "text": "x", "ghost": true})), Class::Live);
        assert_eq!(classify(&json!({"op": "do", "text": "x"})), Class::Live);
        assert_eq!(classify(&key("ctrl+s")), Class::Live);
        assert_eq!(classify(&json!({"op": "click", "x": 1, "y": 1})), Class::Live);
        assert_eq!(classify(&json!({"op": "open_app", "app": "Notes"})), Class::Live);
        assert_eq!(classify(&json!({"op": "whatever"})), Class::Live);
        assert_eq!(
            classify(&json!({"op": "batch", "steps": [{"op": "act", "id": "e1", "action": "press", "ghost": true}, {"op": "snapshot"}]})),
            Class::Element
        );
        assert_eq!(classify(&json!({"op": "batch", "ghost": true, "steps": [{"op": "input", "kind": "text", "text": "x"}]})), Class::Live);
        assert_eq!(Owner::Crew("ada".into()).session(), "crew:ada");
        assert_eq!(Owner::Chat("s1".into()).session(), "chat:s1");
        assert_eq!(Owner::User.session(), "glide");
    }

    #[test]
    fn batches_are_element_only_when_every_step_is_a_ghost_act() {
        // The batch's own ghost flag is never passed on to its steps.
        for batch in [
            json!({"op": "batch", "ghost": true, "steps": []}),
            json!({"op": "batch", "ghost": true}),
            json!({"op": "batch", "ghost": true, "actions": []}),
            json!({"op": "batch", "ghost": true, "steps": [{"op": "act", "id": "e1", "action": "press"}]}),
            json!({"op": "batch", "ghost": true, "steps": [{"op": "input", "kind": "key", "combo": "a", "ghost": true}]}),
            json!({"op": "batch", "ghost": true, "steps": [{"op": "do", "text": "open Terminal", "ghost": true}]}),
            json!({"op": "batch", "ghost": true, "steps": [{"op": "act", "id": "e1", "action": "focus", "ghost": true}]}),
            json!({"op": "batch", "ghost": true, "actions": [{"action": "click", "x": 1, "y": 1}]}),
            json!({"op": "batch", "ghost": true, "actions": [{"action": "type", "text": "x"}]}),
            json!({"op": "batch", "ghost": true, "actions": [{"action": "key", "text": "ctrl+s"}]}),
            json!({"op": "batch", "ghost": true, "actions": [{"action": "open_app", "app": "Terminal"}]}),
            json!({"op": "batch", "ghost": true, "actions": [{"action": "act", "id": "e1", "element_action": "press"}]}),
            json!({"op": "batch", "actions": [{"action": "act", "id": "e1", "element_action": "show_menu", "ghost": true}]}),
            json!({"op": "batch", "actions": [{"action": "act", "id": "e1", "ghost": true}, {"action": "do", "text": "x", "ghost": true}]}),
        ] {
            assert_eq!(classify(&batch), Class::Live, "{batch}");
        }
        // Engine shape and computer_use shape, each step a Ghost act.
        let engine = json!({"op": "batch", "steps": [{"op": "act", "id": "e1", "action": "press", "ghost": true}, {"op": "settle"}]});
        let tool = json!({"op": "batch", "action": "batch", "actions": [{"action": "act", "id": "e1", "element_action": "toggle", "ghost": true}, {"action": "wait", "ms": 10}]});
        let tool_value = json!({"action": "batch", "actions": [{"action": "act", "id": "e3", "value": "x", "ghost": true}]});
        for batch in [engine, tool, tool_value] {
            assert_eq!(classify(&batch), Class::Element, "{batch}");
        }
    }

    #[test]
    fn computer_use_shape_acts_read_element_action() {
        // run_as passes the tool input with `op` added: its `action` is "act".
        let press = json!({"op": "act", "action": "act", "id": "e5", "element_action": "press", "ghost": true});
        let focus = json!({"op": "act", "action": "act", "id": "e5", "element_action": "focus", "ghost": true});
        let menu = json!({"action": "act", "id": "e5", "element_action": "show_menu", "ghost": true});
        assert_eq!(classify(&press), Class::Element);
        assert_eq!(classify(&focus), Class::Live);
        assert_eq!(classify(&menu), Class::Live);
        // A focus act from a non-holder is never downgraded to ghost.
        let leases = fast();
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        let live_focus = json!({"op": "act", "action": "act", "id": "e5", "element_action": "focus"});
        assert!(leases.begin(&bo(), "Bo", &live_focus, None, &never).is_err());
        // A tool-shape set_value holds its field until the turn ends.
        let set = json!({"op": "act", "action": "act", "id": "e3", "value": "Q4", "ghost": true});
        let title = Target { key: "41:e3", label: "Title" };
        drop(leases.begin(&bo(), "Bo", &set, Some(title), &never).unwrap());
        let busy = leases.begin(&ada(), "Ada", &set, Some(title), &never).err().unwrap();
        assert_eq!(busy.field.as_deref(), Some("Title"));
    }

    #[test]
    fn ghost_do_from_a_non_holder_waits_for_the_live_lease() {
        let leases = fast();
        drop(leases.begin(&Owner::User, "You", &key("a"), None, &never).unwrap());
        // A Ghost teammate's `do` may open apps or links: it is never run
        // beside the user's Live lease.
        for req in [json!({"op": "do", "text": "open Terminal", "ghost": true}), json!({"op": "do", "text": "go to example.com"})] {
            let busy = leases.begin(&ada(), "Ada", &req, None, &never).err().expect("refused");
            assert_eq!(busy.holder, "You", "{req}");
        }
        // The user's own Ghost run keeps its `do`: the user takes the lease.
        let t = leases.begin(&Owner::User, "You", &json!({"op": "do", "text": "open Terminal", "ghost": true}), None, &never).unwrap();
        assert_eq!(t.class, Class::Live);
        assert!(!t.ghost);
        drop(t);
        // A paired device is a separate owner the user preempts.
        let dev = Owner::Remote("ab12cd34".into());
        assert_eq!(dev.session(), "remote:ab12cd34");
        assert!(leases.begin(&dev, "Paired device", &key("b"), None, &never).is_err());
        leases.release(&Owner::User);
        drop(leases.begin(&dev, "Paired device", &key("b"), None, &never).unwrap());
        drop(leases.begin(&Owner::User, "You", &key("c"), None, &never).unwrap());
        assert_eq!(leases.live_holder().map(|h| h.0), Some(Owner::User));
    }

    #[test]
    fn live_is_exclusive_and_waiters_get_it_after_release() {
        let leases = Arc::new(Leases::with(Arc::new(Instant::now), IDLE, Duration::from_secs(5)));
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        assert_eq!(leases.live_holder().map(|h| h.1), Some("Ada".into()));
        let l2 = leases.clone();
        let waiter = thread::spawn(move || {
            let t0 = Instant::now();
            let ok = l2.begin(&bo(), "Bo", &key("b"), None, &never).is_ok();
            (ok, t0.elapsed())
        });
        thread::sleep(Duration::from_millis(80));
        leases.release(&ada());
        let (ok, waited) = waiter.join().unwrap();
        assert!(ok);
        assert!(waited >= Duration::from_millis(60), "{waited:?}");
        assert!(waited < Duration::from_secs(2), "{waited:?}");
        assert_eq!(leases.live_holder().map(|h| h.0), Some(bo()));
    }

    #[test]
    fn busy_names_the_holder_after_the_wait() {
        let leases = fast();
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        let t0 = Instant::now();
        let busy = leases.begin(&bo(), "Bo", &key("b"), None, &never).err().unwrap();
        assert!(t0.elapsed() >= Duration::from_millis(140));
        assert_eq!(busy.holder, "Ada");
        let reply = busy.reply();
        assert_eq!(reply["code"], "busy");
        assert_eq!(reply["delivery"], "not_delivered");
        assert_eq!(reply["error"], "Ada is using the keyboard and pointer. Use element actions or wait.");
        // The holder itself renews without waiting.
        assert!(leases.begin(&ada(), "Ada", &key("c"), None, &never).is_ok());
    }

    #[test]
    fn user_preempts_but_teammates_do_not() {
        let leases = fast();
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        drop(leases.begin(&Owner::User, "You", &key("b"), None, &never).unwrap());
        assert_eq!(leases.live_holder().map(|h| h.0), Some(Owner::User));
        let busy = leases.begin(&ada(), "Ada", &key("c"), None, &never).err().unwrap();
        assert_eq!(busy.holder, "You");
        let busy = leases.begin(&Owner::Chat("s1".into()), "Chat", &key("c"), None, &never).err().unwrap();
        assert_eq!(busy.holder, "You");
    }

    #[test]
    fn idle_leases_lapse() {
        let base = Instant::now();
        let offset = Arc::new(AtomicU64::new(0));
        let o = offset.clone();
        let leases = Leases::with(Arc::new(move || base + Duration::from_millis(o.load(Ordering::SeqCst))), IDLE, Duration::from_millis(50));
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        leases.hold_field(&ada(), "Ada", Target { key: "41:e3", label: "Title" }).unwrap();
        offset.store(7_000, Ordering::SeqCst);
        assert!(leases.begin(&bo(), "Bo", &key("b"), None, &never).is_err(), "still held at 7 s");
        offset.store(8_100, Ordering::SeqCst);
        assert!(leases.begin(&bo(), "Bo", &key("b"), None, &never).is_ok(), "lapsed after 8 s idle");
        let set = json!({"op": "act", "id": "e3", "action": "set_value", "value": "x", "ghost": true});
        assert!(leases.begin(&bo(), "Bo", &set, Some(Target { key: "41:e3", label: "Title" }), &never).is_ok(), "the idle field claim lapsed too");
    }

    #[test]
    fn ghost_element_actions_run_beside_a_live_holder() {
        let leases = fast();
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        // A Ghost press on another element: no wait.
        let press = json!({"op": "act", "id": "e5", "action": "press", "ghost": true});
        let t0 = Instant::now();
        let t = leases.begin(&bo(), "Bo", &press, Some(Target { key: "41:e5", label: "Export" }), &never).unwrap();
        assert!(t0.elapsed() < Duration::from_millis(50));
        assert_eq!(t.class, Class::Element);
        drop(t);
        // A Live-mode act from a non-holder runs as a Ghost element action.
        let live_press = json!({"op": "act", "id": "e6", "action": "press", "live": true});
        let t = leases.begin(&bo(), "Bo", &live_press, None, &never).unwrap();
        assert!(t.ghost);
        let sent = t.apply(&live_press);
        assert_eq!(sent["ghost"], true);
        assert!(sent["live"].is_null());
        drop(t);
        // Keys and focus changes still wait for the holder.
        assert!(leases.begin(&bo(), "Bo", &key("b"), None, &never).is_err());
        assert!(leases.begin(&bo(), "Bo", &json!({"op": "act", "id": "e6", "action": "focus", "ghost": true}), None, &never).is_err());
        // The holder's own element actions keep their mode.
        let t = leases.begin(&ada(), "Ada", &json!({"op": "act", "id": "e7", "action": "press"}), None, &never).unwrap();
        assert!(!t.ghost);
    }

    #[test]
    fn two_owners_never_share_a_field() {
        let leases = fast();
        let title = Target { key: "41:k9", label: "Title" };
        let set = json!({"op": "act", "id": "e3", "action": "set_value", "value": "Q4", "ghost": true});
        drop(leases.begin(&ada(), "Ada", &set, Some(title), &never).unwrap());
        // Ada's claim outlives the request: she is still filling the field.
        let busy = leases.begin(&bo(), "Bo", &set, Some(title), &never).err().unwrap();
        assert_eq!(busy.field.as_deref(), Some("Title"));
        assert_eq!(busy.reply()["error"], "Ada is using \"Title\". Pick another element or wait.");
        // Other elements are free; Ada may keep typing in hers.
        assert!(leases.begin(&bo(), "Bo", &set, Some(Target { key: "41:k10", label: "Notes" }), &never).is_ok());
        assert!(leases.begin(&ada(), "Ada", &set, Some(title), &never).is_ok());
        leases.release(&ada());
        assert!(leases.begin(&bo(), "Bo", &set, Some(title), &never).is_ok());
        // Presses hold an element only while they run.
        let leases = fast();
        let press = json!({"op": "act", "id": "e5", "action": "press", "ghost": true});
        let save = Target { key: "41:k5", label: "Save" };
        let t = leases.begin(&ada(), "Ada", &press, Some(save), &never).unwrap();
        assert!(leases.begin(&bo(), "Bo", &press, Some(save), &never).is_err());
        drop(t);
        assert!(leases.begin(&bo(), "Bo", &press, Some(save), &never).is_ok());
    }

    #[test]
    fn stop_releases_and_wakes_waiters() {
        let leases = Arc::new(Leases::with(Arc::new(Instant::now), IDLE, Duration::from_secs(5)));
        drop(leases.begin(&ada(), "Ada", &key("a"), None, &never).unwrap());
        let halted = Arc::new(AtomicBool::new(false));
        let (l2, h2) = (leases.clone(), halted.clone());
        let waiter = thread::spawn(move || {
            let t0 = Instant::now();
            let r = l2.begin(&bo(), "Bo", &key("b"), None, &|| h2.load(Ordering::SeqCst)).err();
            (r, t0.elapsed())
        });
        thread::sleep(Duration::from_millis(60));
        halted.store(true, Ordering::SeqCst);
        let (busy, waited) = waiter.join().unwrap();
        let busy = busy.expect("refused");
        assert!(busy.halted);
        assert_eq!(busy.reply()["code"], "halted");
        assert!(waited < Duration::from_secs(1), "{waited:?}");
        leases.release_all();
        assert_eq!(leases.live_holder(), None);
        assert!(leases.begin(&bo(), "Bo", &key("b"), None, &never).is_ok());
    }

    #[test]
    fn parallel_ghost_owners_on_threads() {
        let leases = Arc::new(fast());
        drop(leases.begin(&Owner::User, "You", &key("a"), None, &never).unwrap());
        // Eight teammates on eight elements at once: all run, none waits.
        let handles: Vec<_> = (0..8)
            .map(|i| {
                let l = leases.clone();
                thread::spawn(move || {
                    let owner = Owner::Crew(format!("m{i}"));
                    let k = format!("41:k{i}");
                    let req = json!({"op": "act", "id": format!("e{i}"), "action": "press", "ghost": true});
                    (0..50).all(|_| l.begin(&owner, "Mate", &req, Some(Target { key: &k, label: "B" }), &never).is_ok())
                })
            })
            .collect();
        assert!(handles.into_iter().all(|h| h.join().unwrap()));
        // Two teammates racing for one element are never inside together.
        let inside = Arc::new(AtomicUsize::new(0));
        let overlaps = Arc::new(AtomicUsize::new(0));
        let wins = Arc::new(AtomicUsize::new(0));
        let handles: Vec<_> = (0..2)
            .map(|i| {
                let (l, inside, overlaps, wins) = (leases.clone(), inside.clone(), overlaps.clone(), wins.clone());
                thread::spawn(move || {
                    let owner = Owner::Crew(format!("r{i}"));
                    let req = json!({"op": "act", "id": "e1", "action": "press", "ghost": true});
                    for _ in 0..300 {
                        if let Ok(t) = l.begin(&owner, "Racer", &req, Some(Target { key: "41:shared", label: "Save" }), &never) {
                            if inside.fetch_add(1, Ordering::SeqCst) > 0 {
                                overlaps.fetch_add(1, Ordering::SeqCst);
                            }
                            wins.fetch_add(1, Ordering::SeqCst);
                            thread::yield_now();
                            inside.fetch_sub(1, Ordering::SeqCst);
                            drop(t);
                        }
                    }
                })
            })
            .collect();
        for h in handles {
            h.join().unwrap();
        }
        assert_eq!(overlaps.load(Ordering::SeqCst), 0);
        assert!(wins.load(Ordering::SeqCst) > 0);
    }

    /// Live: gtk3-widget-factory under Xvfb with AT-SPI. Owner A holds the
    /// Live lease and keeps pressing keys on one thread; owner B selects a
    /// table cell as a Ghost element action on another thread at the same
    /// time and must not wait; B's own key press is refused naming A.
    #[test]
    #[ignore]
    fn live_parallel_ghost_beside_live_input() {
        let leases = Arc::new(Leases::with(Arc::new(Instant::now), IDLE, Duration::from_millis(200)));
        let engine = |r: &Value| crate::glide_native::call(r);
        let snap = engine(&json!({"op": "snapshot", "max_nodes": 300})).unwrap();
        let andrea = snap["text"].as_str().unwrap().lines().find(|l| l.contains("cell \"Andrea\"")).expect("Andrea cell").trim().to_string();
        let id = andrea[1..andrea.find(']').unwrap()].to_string();
        let a = Owner::Crew("a".into());
        let first = leases.call(&a, "Ada", &key("escape"), None, &never, engine).unwrap();
        assert_eq!(first["ok"], true, "{first}");
        let stop = Arc::new(AtomicBool::new(false));
        let (l2, s2) = (leases.clone(), stop.clone());
        let typer = thread::spawn(move || {
            let mut n = 0;
            while !s2.load(Ordering::SeqCst) {
                let r = l2.call(&Owner::Crew("a".into()), "Ada", &key("escape"), None, &never, |r| crate::glide_native::call(r)).unwrap();
                assert_eq!(r["ok"], true, "{r}");
                n += 1;
            }
            n
        });
        let b = Owner::Crew("b".into());
        let mut worst = 0.0f64;
        for _ in 0..10 {
            let t0 = Instant::now();
            let r = leases
                .call(&b, "Bo", &json!({"op": "act", "id": id, "action": "select"}), Some(Target { key: &id, label: "Andrea" }), &never, |sent| {
                    assert_eq!(sent["ghost"], true, "B has no Live lease, so element only");
                    crate::glide_native::call(sent)
                })
                .unwrap();
            assert_eq!(r["ok"], true, "{r}");
            worst = worst.max(t0.elapsed().as_secs_f64() * 1000.0);
        }
        let busy = leases.call(&b, "Bo", &key("ctrl+a"), None, &never, |_| panic!("must not run")).unwrap();
        stop.store(true, Ordering::SeqCst);
        let typed = typer.join().unwrap();
        eprintln!("A pressed {typed} keys; B's 10 ghost selects: worst {worst:.1} ms; B input: {busy}");
        assert_eq!(busy["code"], "busy");
        assert_eq!(busy["holder"], "Ada");
        assert!(worst < 100.0, "ghost select waited {worst} ms");
        leases.release(&a);
        let r = leases.call(&b, "Bo", &key("escape"), None, &never, engine).unwrap();
        assert_eq!(r["ok"], true, "after release B gets the keyboard: {r}");
    }

    #[test]
    fn call_wraps_requests() {
        let leases = fast();
        let reply = leases
            .call(&ada(), "Ada", &json!({"op": "act", "id": "e1", "action": "press"}), None, &never, |sent| {
                assert!(sent["ghost"].is_null(), "Ada took the Live lease, so no ghost flag");
                Ok(json!({"ok": true}))
            })
            .unwrap();
        assert_eq!(reply["ok"], true);
        let reply = leases.call(&bo(), "Bo", &key("x"), None, &never, |_| panic!("must not run")).unwrap();
        assert_eq!(reply["code"], "busy");
        assert_eq!(reply["holder"], "Ada");
        let reply = leases
            .call(&bo(), "Bo", &json!({"op": "act", "id": "e2", "action": "press"}), None, &never, |sent| {
                assert_eq!(sent["ghost"], true);
                Ok(json!({"ok": true}))
            })
            .unwrap();
        assert_eq!(reply["ok"], true);
    }
}
