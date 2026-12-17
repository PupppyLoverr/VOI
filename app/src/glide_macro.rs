//! Glide shortcuts ("macros").
//!
//! A request the model solved twice with the same steps is saved as a
//! shortcut and replayed next time without a model (tier 0). `/record <name>`
//! saves the next run at once, and "remember that as <name>" saves the last
//! one.
//!
//! Elements are stored as locators (role, label and the roles and labels of
//! the ancestors), never as engine ids. Replay finds each element again with
//! the engine's `find` op (and a filtered `snapshot` when several elements
//! share the role and label) and acts on the id it finds. Replay never sets
//! `confirm`: a gated step stops and asks, like any other step. A locator that
//! does not resolve fails closed; the caller then falls back to the normal
//! loop, and two failures in a row turn the shortcut off.
//!
//! Storage is the `glide_macros` table (db.rs migration 4). A promoted
//! shortcut also gets a memory row in category `glide_macro`, which is the
//! user's switch in Settings -> Memory. memory.rs keeps that category out of
//! every prompt and out of the model's memory tool.
#![allow(dead_code)]

use std::sync::Mutex;
use std::time::Instant;

use serde_json::{Value, json};

use crate::db::{GlideMacroRow, Store};

/// Memory category of promoted shortcuts. Never shown to a model.
pub const CATEGORY: &str = "glide_macro";
/// Successful runs with the same steps before a candidate becomes a shortcut.
pub const PROMOTE_AFTER: i64 = 2;
/// Failed replays in a row before a shortcut is turned off.
pub const DEMOTE_AFTER: i64 = 2;
/// Longer runs are not recorded.
pub const MAX_STEPS: usize = 32;
/// Matches asked of `find` when re-resolving a locator.
const FIND_LIMIT: usize = 10;
/// How long a later step may wait for its element to appear.
const APPEAR_MS: u64 = 1500;
/// Poll interval when the engine has no `settle` op.
const POLL_MS: u64 = 40;

/// Words that point at something on screen or in the conversation. A phrase
/// with one of them means something different each time, so it is never
/// recorded or looked up.
const DEICTIC: &[&str] = &[
    "it", "this", "that", "them", "these", "those", "again", "next", "previous", "same", "here", "there", "last", "above",
    "below", "other", "he", "she", "him", "her", "they",
];

/// Window-like roles whose title changes with the document; only their role
/// goes into a locator path.
const TITLE_ROLES: &[&str] = &["window", "document", "webarea"];

// ---- phrases ----------------------------------------------------------------

/// The lookup key for what the user said: lower case, spaces collapsed, end
/// punctuation and a leading or trailing "please" removed. `None` for empty
/// or very long text, text that looks like a secret, and deictic phrases.
pub fn phrase_key(text: &str) -> Option<String> {
    let lower = text.trim().to_lowercase();
    let mut words: Vec<&str> = lower.split_whitespace().collect();
    if words.first() == Some(&"please") {
        words.remove(0);
    }
    let mut key = words.join(" ");
    loop {
        let trimmed = key.trim_end_matches(['.', '!', '?', ',', ' ']).to_string();
        let trimmed = trimmed.strip_suffix(" please").map(str::to_string).unwrap_or(trimmed);
        if trimmed == key {
            break;
        }
        key = trimmed;
    }
    if key.is_empty() || key.len() > 200 || crate::memory::contains_secret(&key) {
        return None;
    }
    if key.split(|c: char| !c.is_alphanumeric()).any(|w| DEICTIC.contains(&w)) {
        return None;
    }
    Some(key)
}

// ---- snapshot text ----------------------------------------------------------

/// One element line of the engine's compact snapshot text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TreeNode {
    pub id: String,
    pub role: String,
    pub label: String,
    pub depth: usize,
    pub parent: Option<usize>,
}

/// Parses `[e12] role "name" ...` (with optional indentation, two spaces per
/// level, and an optional diff mark `+`, `-` or `~`). Returns the depth, the
/// diff mark (or ' '), id, role and name.
pub fn parse_line(line: &str) -> Option<(usize, char, String, String, String)> {
    let indent = line.len() - line.trim_start_matches(' ').len();
    let mut rest = &line[indent..];
    let mark = match rest.chars().next()? {
        c @ ('+' | '-' | '~') => {
            rest = &rest[1..];
            c
        }
        _ => ' ',
    };
    let rest = rest.strip_prefix('[')?;
    let close = rest.find(']')?;
    let id = &rest[..close];
    if !id.starts_with('e') || id.len() < 2 || !id[1..].bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let rest = rest[close + 1..].trim_start();
    let role_end = rest.find(' ').unwrap_or(rest.len());
    let role = &rest[..role_end];
    if role.is_empty() {
        return None;
    }
    let rest = &rest[role_end..];
    let label = rest.strip_prefix(" \"").map(read_quoted).unwrap_or_default();
    Some((indent / 2, mark, id.to_string(), role.to_string(), label))
}

/// Reads an escaped string up to its closing quote.
fn read_quoted(s: &str) -> String {
    let mut out = String::new();
    let mut chars = s.chars();
    while let Some(c) = chars.next() {
        match c {
            '"' => break,
            '\\' => match chars.next() {
                Some('n') => out.push('\n'),
                Some('t') => out.push('\t'),
                Some(other) => out.push(other),
                None => break,
            },
            c => out.push(c),
        }
    }
    out
}

/// Parses a full (not diff) snapshot text into nodes with parents.
pub fn parse_tree(text: &str) -> Vec<TreeNode> {
    let mut out: Vec<TreeNode> = Vec::new();
    // Index of the latest node at each depth.
    let mut stack: Vec<usize> = Vec::new();
    for line in text.lines() {
        let Some((depth, mark, id, role, label)) = parse_line(line) else { continue };
        if mark != ' ' {
            continue;
        }
        stack.truncate(depth);
        let parent = stack.last().copied();
        out.push(TreeNode { id, role, label, depth, parent });
        let idx = out.len() - 1;
        if stack.len() == depth {
            stack.push(idx);
        }
    }
    out
}

// ---- locators ---------------------------------------------------------------

/// One ancestor in a locator path.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Seg {
    pub role: String,
    pub label: String,
}

/// How replay finds an element again. `path` is `None` when the element was
/// only seen in a diff (no ancestors known): replay then needs it to be the
/// only element with that role and label. `rank` and `of` tell identical
/// elements under the same path apart (the `rank`-th of `of`). `all` counts
/// the elements with this role and label anywhere in the window when it was
/// recorded: `find` alone may decide only when that was 1.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Locator {
    pub role: String,
    pub label: String,
    pub path: Option<Vec<Seg>>,
    pub rank: u32,
    pub of: u32,
    pub all: u32,
}

fn same(a: &str, b: &str) -> bool {
    a.trim().eq_ignore_ascii_case(b.trim()) || a.trim().to_lowercase() == b.trim().to_lowercase()
}

fn seg_of(n: &TreeNode) -> Seg {
    let label = if TITLE_ROLES.contains(&n.role.as_str()) { String::new() } else { n.label.trim().to_string() };
    Seg { role: n.role.clone(), label }
}

/// Ancestors of `idx`, outermost first.
pub fn path_of(tree: &[TreeNode], idx: usize) -> Vec<Seg> {
    let mut out = Vec::new();
    let mut at = tree[idx].parent;
    while let Some(p) = at {
        out.push(seg_of(&tree[p]));
        at = tree[p].parent;
    }
    out.reverse();
    out
}

fn path_eq(a: &[Seg], b: &[Seg]) -> bool {
    a.len() == b.len() && a.iter().zip(b).all(|(x, y)| x.role == y.role && same(&x.label, &y.label))
}

/// The recorded path's nearest labelled ancestor also encloses the candidate.
/// True when the path has no labelled ancestor.
fn loose_path_eq(recorded: &[Seg], found: &[Seg]) -> bool {
    match recorded.iter().rev().find(|s| !s.label.is_empty()) {
        None => true,
        Some(anchor) => found.iter().any(|s| s.role == anchor.role && same(&s.label, &anchor.label)),
    }
}

fn is_target(n: &TreeNode, role: &str, label: &str) -> bool {
    n.role == role && same(&n.label, label)
}

/// A locator for element `id` in a full tree. `None` when the element is not
/// there or has no label (an unlabelled element cannot be found again safely).
pub fn locator_for(tree: &[TreeNode], id: &str) -> Option<Locator> {
    let idx = tree.iter().position(|n| n.id == id)?;
    let node = &tree[idx];
    if node.label.trim().is_empty() {
        return None;
    }
    let path = path_of(tree, idx);
    let twins: Vec<usize> = (0..tree.len())
        .filter(|&i| is_target(&tree[i], &node.role, &node.label) && path_eq(&path_of(tree, i), &path))
        .collect();
    let rank = twins.iter().position(|&i| i == idx).unwrap_or(0) as u32;
    let all = tree.iter().filter(|n| is_target(n, &node.role, &node.label)).count() as u32;
    Some(Locator { role: node.role.clone(), label: node.label.trim().to_string(), path: Some(path), rank, of: twins.len() as u32, all })
}

/// What a resolution found.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Resolved {
    Found(String),
    /// Several elements fit and the locator cannot tell them apart.
    Ambiguous(usize),
    Missing,
}

/// Finds a locator in a full (or query-filtered) tree.
pub fn resolve_in_tree(loc: &Locator, tree: &[TreeNode]) -> Resolved {
    let cands: Vec<usize> = (0..tree.len()).filter(|&i| is_target(&tree[i], &loc.role, &loc.label)).collect();
    if cands.is_empty() {
        return Resolved::Missing;
    }
    let Some(path) = &loc.path else {
        return if cands.len() == 1 { Resolved::Found(tree[cands[0]].id.clone()) } else { Resolved::Ambiguous(cands.len()) };
    };
    let exact: Vec<usize> = cands.iter().copied().filter(|&i| path_eq(&path_of(tree, i), path)).collect();
    let of = loc.of.max(1) as usize;
    if exact.len() == 1 && of == 1 {
        return Resolved::Found(tree[exact[0]].id.clone());
    }
    if exact.len() > 1 && exact.len() == of && (loc.rank as usize) < of {
        return Resolved::Found(tree[exact[loc.rank as usize]].id.clone());
    }
    if exact.is_empty() && cands.len() == 1 && of == 1 && loose_path_eq(path, &path_of(tree, cands[0])) {
        return Resolved::Found(tree[cands[0]].id.clone());
    }
    if exact.is_empty() && cands.len() == 1 {
        return Resolved::Missing;
    }
    Resolved::Ambiguous(exact.len().max(cands.len()))
}

/// Reads a `find` reply. `Some(Found)` only when exactly one match has the
/// locator's role and label, the list is complete and not cut by `limit`, and
/// the element was the only one with that role and label when recorded (so
/// its path cannot be what tells it apart). `Some(Missing)` when a complete,
/// uncut list has no such match. `None` means "look at the tree".
pub fn resolve_from_find(loc: &Locator, reply: &Value, limit: usize) -> Option<Resolved> {
    let matches = reply["matches"].as_array()?;
    let complete = reply["complete"].as_bool().unwrap_or(true);
    let cut = matches.len() >= limit;
    let exact: Vec<String> = matches
        .iter()
        .filter_map(|m| parse_line(m["line"].as_str().unwrap_or("")))
        .filter(|(_, _, _, role, label)| *role == loc.role && same(label, &loc.label))
        .map(|(_, _, id, _, _)| id)
        .collect();
    if !complete || cut {
        return None;
    }
    match exact.len() {
        0 => Some(Resolved::Missing),
        1 if loc.of <= 1 && loc.all <= 1 => Some(Resolved::Found(exact[0].clone())),
        _ => None,
    }
}

// ---- steps ------------------------------------------------------------------

/// One recorded step.
#[derive(Clone, Debug, PartialEq)]
pub enum MacroStep {
    /// An element action (`press`, `set_value`, `toggle`, ...).
    Act { at: Locator, action: String, value: Option<String> },
    /// A tier 0/1 phrase the engine ran by itself.
    Do { text: String },
    /// Keys, text or a scroll at the window centre (never coordinates).
    Input { input: Value },
}

impl MacroStep {
    /// Short label for the step rows, such as "press Export PDF".
    pub fn label(&self) -> String {
        match self {
            MacroStep::Act { at, action, .. } => format!("{} {}", action.replace('_', " "), at.label),
            MacroStep::Do { text } => text.clone(),
            MacroStep::Input { input } => match input["kind"].as_str().unwrap_or("") {
                "key" => format!("press {}", input["combo"].as_str().unwrap_or("")),
                "text" => "type text".to_string(),
                "scroll" => "scroll".to_string(),
                other => other.to_string(),
            },
        }
    }

    pub fn to_json(&self) -> Value {
        match self {
            MacroStep::Act { at, action, value } => {
                let path = at.path.as_ref().map(|p| p.iter().map(|s| json!([s.role, s.label])).collect::<Vec<_>>());
                json!({"kind": "act", "role": at.role, "label": at.label, "path": path, "rank": at.rank, "of": at.of, "all": at.all, "action": action, "value": value})
            }
            MacroStep::Do { text } => json!({"kind": "do", "text": text}),
            MacroStep::Input { input } => json!({"kind": "input", "input": input}),
        }
    }

    pub fn from_json(v: &Value) -> Option<MacroStep> {
        match v["kind"].as_str()? {
            "act" => {
                let path = match &v["path"] {
                    Value::Null => None,
                    Value::Array(items) => Some(
                        items
                            .iter()
                            .map(|s| Some(Seg { role: s[0].as_str()?.to_string(), label: s[1].as_str()?.to_string() }))
                            .collect::<Option<Vec<_>>>()?,
                    ),
                    _ => return None,
                };
                let at = Locator {
                    role: v["role"].as_str()?.to_string(),
                    label: v["label"].as_str()?.to_string(),
                    path,
                    rank: v["rank"].as_u64().unwrap_or(0) as u32,
                    of: v["of"].as_u64().unwrap_or(1) as u32,
                    all: v["all"].as_u64().unwrap_or(2) as u32,
                };
                Some(MacroStep::Act { at, action: v["action"].as_str()?.to_string(), value: v["value"].as_str().map(str::to_string) })
            }
            "do" => Some(MacroStep::Do { text: v["text"].as_str()?.to_string() }),
            "input" => v["input"].is_object().then(|| MacroStep::Input { input: v["input"].clone() }),
            _ => None,
        }
    }
}

pub fn steps_to_json(steps: &[MacroStep]) -> String {
    Value::Array(steps.iter().map(MacroStep::to_json).collect()).to_string()
}

pub fn steps_from_json(text: &str) -> Option<Vec<MacroStep>> {
    serde_json::from_str::<Value>(text).ok()?.as_array()?.iter().map(MacroStep::from_json).collect()
}

/// Signature of a step list: equal steps, equal signature.
pub fn signature(steps: &[MacroStep]) -> String {
    let text = steps_to_json(steps);
    let h = text.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ b as u64).wrapping_mul(0x0100_0000_01b3));
    format!("{h:016x}")
}

// ---- recording --------------------------------------------------------------

/// A finished recording, ready to store.
#[derive(Clone, Debug, PartialEq)]
pub struct Recording {
    pub phrase: String,
    pub key: String,
    pub app: String,
    pub steps: Vec<MacroStep>,
}

/// Collects the steps of one Glide run. Feed it every snapshot reply
/// (`observe`) and every executed action with its reply (`action`); call
/// `abandon` for anything that makes the run unrepeatable.
#[derive(Clone, Debug, Default)]
pub struct Recorder {
    phrase: String,
    key: Option<String>,
    app: String,
    tree: Vec<TreeNode>,
    /// Elements seen only in diffs or `find` replies: id -> (role, label).
    loose: std::collections::HashMap<String, (String, String)>,
    steps: Vec<MacroStep>,
    abandoned: Option<String>,
}

impl Recorder {
    pub fn new(text: &str) -> Recorder {
        let key = phrase_key(text);
        let abandoned = key.is_none().then(|| "phrase".to_string());
        Recorder { phrase: text.trim().to_string(), key, abandoned, ..Default::default() }
    }

    /// Records under another phrase (`/record <name>`).
    pub fn named(name: &str) -> Recorder {
        Recorder::new(name)
    }

    pub fn abandoned(&self) -> Option<&str> {
        self.abandoned.as_deref()
    }

    pub fn steps(&self) -> &[MacroStep] {
        &self.steps
    }

    pub fn abandon(&mut self, why: &str) {
        if self.abandoned.is_none() {
            self.abandoned = Some(why.to_string());
        }
    }

    /// A `snapshot` reply (full or diff), or a `find` reply.
    pub fn observe(&mut self, reply: &Value) {
        if reply["masked"].as_bool() == Some(true) {
            self.abandon("masked");
            return;
        }
        if let Some(app) = reply["app"].as_str().map(str::trim).filter(|a| !a.is_empty())
            && self.app.is_empty()
        {
            self.app = app.to_string();
        }
        if let Some(matches) = reply["matches"].as_array() {
            for m in matches {
                if let Some((_, _, id, role, label)) = parse_line(m["line"].as_str().unwrap_or("")) {
                    self.loose.entry(id).or_insert((role, label));
                }
            }
            return;
        }
        let text = reply["text"].as_str().unwrap_or("");
        if reply["diff"].as_bool() == Some(true) {
            for line in text.lines() {
                let Some((_, mark, id, role, label)) = parse_line(line) else { continue };
                if mark == '-' {
                    self.loose.remove(&id);
                    self.tree.retain(|n| n.id != id);
                } else {
                    self.loose.insert(id, (role, label));
                }
            }
            // Parents in `tree` may now point at removed lines: rebuild the
            // indexes by id order is not possible, so drop the tree's paths
            // for anything that moved by keeping only unchanged ids.
            self.reindex();
        } else if !text.is_empty() {
            self.tree = parse_tree(text);
            self.loose.clear();
        }
    }

    /// Fixes parent indexes after lines were removed from `tree`.
    fn reindex(&mut self) {
        // Removing lines shifts indexes; parents are rebuilt from depths.
        let mut stack: Vec<usize> = Vec::new();
        for i in 0..self.tree.len() {
            let depth = self.tree[i].depth;
            stack.truncate(depth);
            self.tree[i].parent = stack.last().copied();
            if stack.len() == depth {
                stack.push(i);
            }
        }
    }

    fn locator(&self, id: &str) -> Option<Locator> {
        // A changed line (`~`) may carry a new label: the loose entry wins.
        if let Some((role, label)) = self.loose.get(id) {
            if label.trim().is_empty() {
                return None;
            }
            if let Some(mut loc) = locator_for(&self.tree, id)
                && loc.role == *role
                && same(&loc.label, label)
            {
                loc.label = label.trim().to_string();
                return Some(loc);
            }
            return Some(Locator { role: role.clone(), label: label.trim().to_string(), path: None, rank: 0, of: 1, all: 1 });
        }
        locator_for(&self.tree, id)
    }

    /// One executed action (as sent, after the mode was applied) and its reply.
    pub fn action(&mut self, sent: &Value, reply: &Result<Value, String>) {
        if self.abandoned.is_some() {
            return;
        }
        let op = sent["op"].as_str().unwrap_or("");
        let reply = match reply {
            Ok(r) => r,
            Err(_) => return self.abandon("failed"),
        };
        if matches!(op, "snapshot" | "find") {
            if crate::glide_native::ok(reply) {
                self.observe(reply);
            }
            return;
        }
        // A wait or a check changes nothing; replay settles on its own.
        if matches!(op, "settle" | "classify") {
            return;
        }
        if !crate::glide_native::ok(reply) {
            return self.abandon("failed");
        }
        let step = match op {
            "act" => {
                let id = sent["id"].as_str().map(str::to_string).or_else(|| sent["id"].as_u64().map(|n| format!("e{n}"))).unwrap_or_default();
                let id = id.as_str();
                let action = sent["action"].as_str().unwrap_or("press").to_string();
                let value = sent["value"].as_str().map(str::to_string);
                let Some(at) = self.locator(id) else { return self.abandon("element") };
                if value.as_deref().is_some_and(crate::memory::contains_secret) {
                    return self.abandon("secret");
                }
                let lower = at.label.to_lowercase();
                if value.is_some() && ["password", "passcode", "passphrase", "pin code", "secret"].iter().any(|w| lower.contains(w)) {
                    return self.abandon("password");
                }
                MacroStep::Act { at, action, value }
            }
            "do" => {
                if reply["done"].as_bool() != Some(true) {
                    return self.abandon("handed off");
                }
                MacroStep::Do { text: sent["text"].as_str().unwrap_or("").to_string() }
            }
            "input" => {
                let kind = sent["kind"].as_str().unwrap_or("");
                if !matches!(kind, "key" | "text" | "scroll") || ["x", "y", "to_x", "to_y"].iter().any(|k| !sent[*k].is_null()) {
                    return self.abandon("coordinates");
                }
                if sent["text"].as_str().is_some_and(crate::memory::contains_secret) {
                    return self.abandon("secret");
                }
                let mut input = sent.clone();
                if let Some(obj) = input.as_object_mut() {
                    for k in ["confirm", "rev", "ghost", "live", "settle", "observe"] {
                        obj.remove(k);
                    }
                }
                MacroStep::Input { input }
            }
            _ => return self.abandon("legacy"),
        };
        self.steps.push(step);
        if self.steps.len() > MAX_STEPS {
            self.abandon("too long");
        }
    }

    /// The recording, or `None` when abandoned or empty.
    pub fn finish(self) -> Option<Recording> {
        if self.abandoned.is_some() || self.steps.is_empty() {
            return None;
        }
        Some(Recording { phrase: self.phrase, key: self.key?, app: self.app, steps: self.steps })
    }
}

// ---- storage ----------------------------------------------------------------

/// A stored shortcut, ready to replay.
#[derive(Clone, Debug, PartialEq)]
pub struct Macro {
    pub key: String,
    pub phrase: String,
    pub app: String,
    pub steps: Vec<MacroStep>,
    pub memory_id: i64,
    pub failures: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RecordOutcome {
    /// First success (or steps changed): kept hidden.
    Candidate,
    /// Saved as a shortcut; the memory row id is the user's switch.
    Promoted(i64),
    /// An existing shortcut ran the same way again.
    Reinforced,
    Skipped,
}

/// The memory row text for a shortcut, such as
/// `Glide shortcut: "export the invoice" in Firefox: press Export PDF, then press Save.`
pub fn describe(rec: &Recording) -> String {
    let steps: Vec<String> = rec.steps.iter().map(MacroStep::label).collect();
    let place = if rec.app.is_empty() { String::new() } else { format!(" in {}", rec.app) };
    let mut text = format!("Glide shortcut: \"{}\"{place}: {}.", rec.key, steps.join(", then "));
    if text.len() > 400 {
        let mut cut = 397;
        while !text.is_char_boundary(cut) {
            cut -= 1;
        }
        text.truncate(cut);
        text.push_str("...");
    }
    text
}

fn promote(store: &Store, rec: &Recording, row: &mut GlideMacroRow) -> Result<i64, String> {
    let mem = store.add_memory("global", "", CATEGORY, &describe(rec), "glide")?;
    row.memory_id = Some(mem.id);
    row.memory_enabled = Some(true);
    Ok(mem.id)
}

/// Stores a successful run. A second success with the same key, app and
/// steps promotes it; different steps replace the candidate. `named` (from
/// `/record` or "remember that as") promotes at once.
pub fn record_in(store: &Store, rec: &Recording, named: bool) -> Result<RecordOutcome, String> {
    if rec.steps.is_empty() || rec.steps.len() > MAX_STEPS {
        return Ok(RecordOutcome::Skipped);
    }
    let sig = signature(&rec.steps);
    let steps = steps_to_json(&rec.steps);
    let existing = store.glide_macro(&rec.key);
    let same_run = existing.as_ref().is_some_and(|r| r.sig == sig && same(&r.app, &rec.app));
    let mut row = match existing {
        Some(r) if same_run => r,
        Some(r) => {
            // The steps changed: drop the old switch and start over.
            if let Some(id) = r.memory_id {
                let _ = store.delete_memory(id);
            }
            GlideMacroRow { id: r.id, created_ms: r.created_ms, ..Default::default() }
        }
        None => GlideMacroRow::default(),
    };
    let promoted = row.memory_id.is_some() && row.memory_enabled.is_some();
    // The user deleted the shortcut's memory row: start over.
    let deleted = row.memory_id.is_some() && row.memory_enabled.is_none();
    row.phrase_key = rec.key.clone();
    row.phrase = rec.phrase.clone();
    row.app = rec.app.clone();
    row.steps = steps;
    row.sig = sig;
    row.successes = if same_run && !deleted { row.successes + 1 } else { 1 };
    row.failures = 0;
    if !promoted {
        // A memory row the user deleted leaves a dangling id.
        row.memory_id = None;
    }
    let outcome = if promoted {
        RecordOutcome::Reinforced
    } else if named || row.successes >= PROMOTE_AFTER {
        RecordOutcome::Promoted(promote(store, rec, &mut row)?)
    } else {
        RecordOutcome::Candidate
    };
    store.put_glide_macro(&row)?;
    Ok(outcome)
}

/// The shortcut for `key`, if it is promoted and its memory row is on.
/// `front_app`, when known, must match the app it was recorded in.
pub fn lookup_in(store: &Store, key: &str, front_app: Option<&str>) -> Option<Macro> {
    let row = store.glide_macro(key)?;
    if row.memory_id.is_none() || row.memory_enabled != Some(true) {
        return None;
    }
    if let Some(app) = front_app
        && !row.app.is_empty()
        && !same(app, &row.app)
    {
        return None;
    }
    Some(Macro {
        key: row.phrase_key,
        phrase: row.phrase,
        app: row.app,
        steps: steps_from_json(&row.steps)?,
        memory_id: row.memory_id?,
        failures: row.failures,
    })
}

/// Updates counters after a replay. Returns true when this failure turned
/// the shortcut off.
pub fn note_result_in(store: &Store, key: &str, ok: bool) -> bool {
    let Some(mut row) = store.glide_macro(key) else { return false };
    if ok {
        row.successes += 1;
        row.failures = 0;
        row.last_used_ms = crate::crew::now_ms();
        let _ = store.put_glide_macro(&row);
        return false;
    }
    row.failures += 1;
    let demote = row.failures >= DEMOTE_AFTER;
    if demote && let Some(id) = row.memory_id {
        let _ = store.set_memory_enabled(id, false);
    }
    let _ = store.put_glide_macro(&row);
    demote
}

/// Deletes a shortcut and its memory row ("Undo" on the saved notice).
pub fn forget_in(store: &Store, key: &str) -> Result<(), String> {
    if let Some(row) = store.glide_macro(key)
        && let Some(id) = row.memory_id
    {
        let _ = store.delete_memory(id);
    }
    store.delete_glide_macro(key)
}

// ---- app-wide wrappers ------------------------------------------------------

static ARMED: Mutex<Option<String>> = Mutex::new(None);
static LAST: Mutex<Option<Recording>> = Mutex::new(None);

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// What the user typed, when it is a shortcut command.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Command {
    /// `/record <name>`: save the next run as `<name>`.
    Record(String),
    /// `/record off` or `/record cancel`.
    Cancel,
    /// `/record` alone.
    Usage,
    /// "remember that as <name>" / "save that as <name>": save the last run.
    RememberLast(String),
}

pub fn parse_command(text: &str) -> Option<Command> {
    let t = text.trim();
    if let Some(rest) = t.strip_prefix("/record") {
        if !rest.is_empty() && !rest.starts_with(char::is_whitespace) {
            return None;
        }
        let name = rest.trim().trim_matches(['"', '\'']).trim();
        return Some(match name.to_lowercase().as_str() {
            "" => Command::Usage,
            "off" | "cancel" | "stop" => Command::Cancel,
            _ => Command::Record(name.to_string()),
        });
    }
    let lower = t.to_lowercase();
    for prefix in ["remember how you just did that as ", "remember how you did that as ", "remember that as ", "save that as ", "save this as "] {
        if let Some(rest) = lower.strip_prefix(prefix) {
            let name = t[t.len() - rest.len()..].trim().trim_end_matches(['.', '!']).trim_matches(['"', '\'']).trim();
            if !name.is_empty() {
                return Some(Command::RememberLast(name.to_string()));
            }
        }
    }
    None
}

/// Arms `/record <name>`: the next run is saved under `name`.
pub fn arm(name: &str) {
    *lock(&ARMED) = Some(name.trim().to_string());
}

pub fn disarm() {
    *lock(&ARMED) = None;
}

/// The armed name, taken (the next run consumes it).
pub fn take_armed() -> Option<String> {
    lock(&ARMED).take()
}

pub fn armed() -> Option<String> {
    lock(&ARMED).clone()
}

/// Shortcuts follow the memory master switch.
pub fn active() -> bool {
    crate::memory::enabled()
}

/// Stores a finished run (call off the UI thread). `named` is the `/record`
/// name for this run, if one was armed.
pub fn record(rec: Recording, named: Option<&str>) -> RecordOutcome {
    if !active() {
        return RecordOutcome::Skipped;
    }
    *lock(&LAST) = Some(rec.clone());
    let rec = match named.and_then(phrase_key) {
        Some(key) => Recording { phrase: named.unwrap_or_default().trim().to_string(), key, ..rec },
        None => rec,
    };
    record_in(crate::db::shared(), &rec, named.is_some()).unwrap_or(RecordOutcome::Skipped)
}

/// Saves the last successful run under `name` ("remember that as ...").
pub fn remember_last(name: &str) -> Result<RecordOutcome, String> {
    let last = lock(&LAST).clone().ok_or_else(|| "There is no finished Glide run to save yet.".to_string())?;
    let key = phrase_key(name).ok_or_else(|| "Pick a short name without words like \"this\" or \"that\".".to_string())?;
    record_in(crate::db::shared(), &Recording { phrase: name.trim().to_string(), key, ..last }, true)
}

pub fn lookup(text: &str, front_app: Option<&str>) -> Option<Macro> {
    if !active() {
        return None;
    }
    lookup_in(crate::db::shared(), &phrase_key(text)?, front_app)
}

pub fn note_result(key: &str, ok: bool) -> bool {
    note_result_in(crate::db::shared(), key, ok)
}

pub fn forget(key: &str) -> Result<(), String> {
    forget_in(crate::db::shared(), key)
}

// ---- replay -----------------------------------------------------------------

/// How replay reaches the engine. `call` takes the same JSON as
/// `computer::glide_step`.
pub trait Driver {
    fn call(&mut self, req: &Value) -> Result<Value, String>;
    /// True when the user stopped or the request was replaced.
    fn stopped(&mut self) -> bool {
        false
    }
    /// Waits between polls (only when the engine has no `settle` op).
    fn wait_ms(&mut self, ms: u64) {
        std::thread::sleep(std::time::Duration::from_millis(ms));
    }
}

/// Drives the real engine through `computer::glide_step`. Wrap it with the
/// lease (glide_lease::Leases::call) at the call site when several owners run.
pub struct NativeDriver<F: FnMut() -> bool> {
    pub stop: F,
}

impl<F: FnMut() -> bool> Driver for NativeDriver<F> {
    fn call(&mut self, req: &Value) -> Result<Value, String> {
        crate::computer::glide_step(req)
    }

    fn stopped(&mut self) -> bool {
        crate::glide_native::is_halted() || (self.stop)()
    }
}

/// Runs another driver's calls under the input lease as `owner` (a teammate
/// or agent session replaying a shortcut). Busy and halted replies come back
/// as engine-shaped failures, so replay stops cleanly.
pub struct LeasedDriver<'a, D: Driver> {
    pub leases: &'a crate::glide_lease::Leases,
    pub owner: crate::glide_lease::Owner,
    pub name: String,
    pub inner: D,
    /// The stop check while waiting for the lease: `glide_native::is_halted`.
    pub halted: fn() -> bool,
}

impl<D: Driver> Driver for LeasedDriver<'_, D> {
    fn call(&mut self, req: &Value) -> Result<Value, String> {
        let inner = &mut self.inner;
        // The element id is the lease target while all owners share one engine.
        let id = req["id"].as_str().filter(|_| req["op"] == "act").map(str::to_string);
        let target = id.as_deref().map(|k| crate::glide_lease::Target { key: k, label: k });
        self.leases.call(&self.owner, &self.name, req, target, &self.halted, |sent| inner.call(sent))
    }

    fn stopped(&mut self) -> bool {
        self.inner.stopped()
    }

    fn wait_ms(&mut self, ms: u64) {
        self.inner.wait_ms(ms)
    }
}

/// One replayed step, for the step rows (tier 0).
#[derive(Clone, Debug, PartialEq)]
pub struct ReplayStep {
    pub label: String,
    pub ms: f64,
    pub ok: bool,
    pub via: String,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ReplayEnd {
    Done,
    /// The front app is not the one the shortcut was made in. Nothing ran;
    /// not counted as a failure.
    WrongApp(String),
    /// Step `index` is gated. `request` is the resolved request, without
    /// `confirm`; run it with `"confirm": true` once the user says yes, then
    /// call `replay` again from `index + 1`.
    NeedsConfirm { index: usize, request: Value, message: String },
    Stopped,
    /// Step `index` failed. When `index` is the first step nothing ran and the
    /// caller should fall back to the normal loop.
    Failed { index: usize, error: String },
}

#[derive(Clone, Debug, PartialEq)]
pub struct ReplayReport {
    pub end: ReplayEnd,
    pub steps: Vec<ReplayStep>,
    /// Milliseconds from the start to the first action sent.
    pub first_action_ms: Option<f64>,
}

impl ReplayReport {
    /// True when the caller should run the normal loop instead.
    pub fn fall_back(&self, start: usize) -> bool {
        match &self.end {
            ReplayEnd::WrongApp(_) => true,
            ReplayEnd::Failed { index, .. } => *index == start,
            _ => false,
        }
    }
}

fn ms_since(t: Instant) -> f64 {
    (t.elapsed().as_secs_f64() * 1000.0 * 100.0).round() / 100.0
}

fn reply_ok(r: &Value) -> bool {
    r["ok"].as_bool() == Some(true)
}

fn reply_code(r: &Value) -> &str {
    r["code"].as_str().unwrap_or("")
}

enum Found {
    Id { id: String, rev: Option<u64>, app: Option<String> },
    Ambiguous(usize),
    Missing,
    Error(String),
    Halted,
}

/// One resolution attempt: `find` first, a filtered `snapshot` when `find`
/// cannot decide or when the front app must be read.
fn resolve_once(at: &Locator, need_app: bool, d: &mut dyn Driver) -> Found {
    if !need_app {
        let req = json!({"op": "find", "query": at.label, "limit": FIND_LIMIT});
        match d.call(&req) {
            Ok(r) if reply_ok(&r) => match resolve_from_find(at, &r, FIND_LIMIT) {
                Some(Resolved::Found(id)) => return Found::Id { id, rev: r["rev"].as_u64(), app: None },
                Some(Resolved::Missing) => return Found::Missing,
                _ => {}
            },
            Ok(r) if reply_code(&r) == "halted" => return Found::Halted,
            Ok(r) => return Found::Error(r["error"].as_str().unwrap_or("find failed").to_string()),
            Err(e) => return Found::Error(e),
        }
    }
    let req = json!({"op": "snapshot", "query": at.label, "max_nodes": 300});
    match d.call(&req) {
        Ok(r) if reply_ok(&r) => {
            if r["masked"].as_bool() == Some(true) {
                return Found::Error("The front app is masked.".into());
            }
            let app = r["app"].as_str().map(str::to_string);
            match resolve_in_tree(at, &parse_tree(r["text"].as_str().unwrap_or(""))) {
                Resolved::Found(id) => Found::Id { id, rev: r["rev"].as_u64(), app },
                Resolved::Ambiguous(n) => Found::Ambiguous(n),
                Resolved::Missing if need_app => Found::Id { id: String::new(), rev: None, app },
                Resolved::Missing => Found::Missing,
            }
        }
        Ok(r) if reply_code(&r) == "halted" => Found::Halted,
        Ok(r) => Found::Error(r["error"].as_str().unwrap_or("snapshot failed").to_string()),
        Err(e) => Found::Error(e),
    }
}

/// Reads the front app (for a shortcut whose first step is not an element).
fn front_app(d: &mut dyn Driver) -> Option<String> {
    let r = d.call(&json!({"op": "snapshot", "max_nodes": 1})).ok()?;
    r["app"].as_str().map(str::to_string)
}

/// Waits for the screen to settle once, then polls, until `at` resolves or
/// `APPEAR_MS` passes.
fn resolve_waiting(at: &Locator, d: &mut dyn Driver, wait: bool) -> Found {
    let first = resolve_once(at, false, d);
    if !wait || !matches!(first, Found::Missing) {
        return first;
    }
    let started = Instant::now();
    let settle = d.call(&json!({"op": "settle", "timeout_ms": APPEAR_MS, "quiet_ms": 50}));
    let has_settle = matches!(&settle, Ok(r) if reply_ok(r));
    let mut tries = 0u64;
    loop {
        if d.stopped() {
            return Found::Halted;
        }
        let found = resolve_once(at, false, d);
        if !matches!(found, Found::Missing) {
            return found;
        }
        tries += 1;
        if has_settle || started.elapsed().as_millis() as u64 >= APPEAR_MS || tries * POLL_MS >= APPEAR_MS {
            return Found::Missing;
        }
        d.wait_ms(POLL_MS);
    }
}

/// Builds the engine request for a resolved element step.
fn act_request(id: &str, rev: Option<u64>, action: &str, value: &Option<String>, ghost: bool) -> Value {
    let mut req = json!({"op": "act", "id": id, "action": action});
    if let Some(v) = value {
        req["value"] = json!(v);
    }
    if let Some(rev) = rev {
        req["rev"] = json!(rev);
    }
    if ghost {
        req["ghost"] = json!(true);
    }
    req
}

/// Replays `m` from step `start`. `ghost` is the current mode. Requests never
/// carry `confirm`. See `ReplayEnd` for how it ends.
pub fn replay(m: &Macro, start: usize, ghost: bool, d: &mut dyn Driver) -> ReplayReport {
    let started = Instant::now();
    let mut report = ReplayReport { end: ReplayEnd::Done, steps: Vec::new(), first_action_ms: None };
    let fail = |index: usize, error: String| ReplayEnd::Failed { index, error };
    for (index, step) in m.steps.iter().enumerate().skip(start) {
        if d.stopped() {
            report.end = ReplayEnd::Stopped;
            return report;
        }
        let check_app = index == start && start == 0 && !m.app.is_empty();
        let t = Instant::now();
        let request = match step {
            MacroStep::Act { at, action, value } => {
                let mut found = if check_app { resolve_once(at, true, d) } else { resolve_waiting(at, d, index > 0) };
                if let Found::Id { app: Some(app), .. } = &found
                    && check_app
                    && !same(app, &m.app)
                {
                    report.end = ReplayEnd::WrongApp(app.clone());
                    return report;
                }
                if let Found::Id { id, .. } = &found
                    && id.is_empty()
                {
                    found = Found::Missing;
                }
                match found {
                    Found::Id { id, rev, .. } => act_request(&id, rev, action, value, ghost),
                    Found::Halted => {
                        report.end = ReplayEnd::Stopped;
                        return report;
                    }
                    Found::Ambiguous(n) => {
                        report.end = fail(index, format!("{n} elements match \"{}\"", at.label));
                        return report;
                    }
                    Found::Missing => {
                        report.end = fail(index, format!("\"{}\" is not on screen", at.label));
                        return report;
                    }
                    Found::Error(e) => {
                        report.end = fail(index, e);
                        return report;
                    }
                }
            }
            MacroStep::Do { text } => {
                if check_app && let Some(app) = front_app(d).filter(|a| !same(a, &m.app)) {
                    report.end = ReplayEnd::WrongApp(app);
                    return report;
                }
                let mut req = json!({"op": "do", "text": text});
                if ghost {
                    req["ghost"] = json!(true);
                }
                req
            }
            MacroStep::Input { input } => {
                if ghost {
                    report.end = fail(index, "Ghost mode is on, so keys and typing are off.".into());
                    return report;
                }
                if check_app && let Some(app) = front_app(d).filter(|a| !same(a, &m.app)) {
                    report.end = ReplayEnd::WrongApp(app);
                    return report;
                }
                let mut req = input.clone();
                req["op"] = json!("input");
                req
            }
        };
        if d.stopped() {
            report.end = ReplayEnd::Stopped;
            return report;
        }
        report.first_action_ms.get_or_insert_with(|| ms_since(started));
        let reply = d.call(&request);
        let label = step.label();
        let ms = ms_since(t);
        match reply {
            Ok(r) if reply_code(&r) == "needs_confirmation" => {
                let message = r["error"].as_str().unwrap_or("").to_string();
                // A `do` step resumes exactly the element the engine gated,
                // in the step's own mode, not the phrase matched again.
                let request = if request["op"] == "do" { crate::computer::resume_gated_for(&request, &r).unwrap_or(request) } else { request };
                report.end = ReplayEnd::NeedsConfirm { index, request, message };
                return report;
            }
            Ok(r) if reply_code(&r) == "halted" => {
                report.steps.push(ReplayStep { label, ms, ok: false, via: String::new() });
                report.end = ReplayEnd::Stopped;
                return report;
            }
            Ok(r) => {
                let ok = reply_ok(&r) && (!matches!(step, MacroStep::Do { .. }) || r["done"].as_bool() == Some(true));
                report.steps.push(ReplayStep { label, ms: r["ms"].as_f64().unwrap_or(ms), ok, via: r["via"].as_str().unwrap_or("").to_string() });
                if !ok {
                    let error = r["error"].as_str().or(r["detail"].as_str()).unwrap_or("The step did not run.").to_string();
                    report.end = fail(index, error);
                    return report;
                }
            }
            Err(e) => {
                report.steps.push(ReplayStep { label, ms, ok: false, via: String::new() });
                report.end = fail(index, e);
                return report;
            }
        }
    }
    report
}

/// Runs a gated step after the user said yes. The only place replay sends
/// `confirm`, and only for the request the engine itself gated.
pub fn run_confirmed(request: &Value, d: &mut dyn Driver) -> Result<Value, String> {
    let mut req = request.clone();
    req["confirm"] = json!(true);
    d.call(&req)
}

#[cfg(test)]
mod tests {
    use super::*;

    const TREE: &str = r#"APP: Firefox — "Invoice Q4 — Mozilla Firefox" [1920x1080]
[e1] window "Invoice Q4 — Mozilla Firefox"
  [e2] toolbar "Navigation"
    [e3] button "Back" @10,10 [press]
  [e4] dialog "Export"
    [e5] button "Export PDF" @100,20 [press]
    [e6] textbox "File name" ="q4.pdf" @100,40 [set]
    [e7] list "Rows"
      [e8] button "Delete" @10,60 [press]
      [e9] button "Delete" @10,80 [press]
  [e10] button "Save" @200,20 [press]
  [e11] group "Footer"
    [e12] button "Save" @200,90 [press]"#;

    #[test]
    fn phrase_keys_normalise_and_refuse_deictic() {
        assert_eq!(phrase_key("  Export   the Invoice!! ").as_deref(), Some("export the invoice"));
        assert_eq!(phrase_key("Please export the invoice.").as_deref(), Some("export the invoice"));
        assert_eq!(phrase_key("export the invoice please?").as_deref(), Some("export the invoice"));
        assert_eq!(phrase_key("EXPORT THE INVOICE"), phrase_key("export the invoice"));
        assert_eq!(phrase_key("do it again"), None);
        assert_eq!(phrase_key("open that"), None);
        assert_eq!(phrase_key("close the next tab"), None);
        assert_eq!(phrase_key("   "), None);
        assert_eq!(phrase_key("use sk-proj-abcdefghijklmnopqrstuvwxyz123456"), None);
        // "item" and "settings" contain deictic letters but are not deictic words.
        assert_eq!(phrase_key("open settings item").as_deref(), Some("open settings item"));
    }

    #[test]
    fn parses_lines_and_tree() {
        assert_eq!(
            parse_line("    [e6] textbox \"File \\\"name\\\"\" =\"x\" @1,2 [set]"),
            Some((2, ' ', "e6".into(), "textbox".into(), "File \"name\"".into()))
        );
        assert_eq!(parse_line("+[e8] button \"Share\""), Some((0, '+', "e8".into(), "button".into(), "Share".into())));
        assert_eq!(parse_line("-[e3] group"), Some((0, '-', "e3".into(), "group".into(), String::new())));
        assert_eq!(parse_line("APP: Firefox"), None);
        assert_eq!(parse_line("[x1] button"), None);
        let tree = parse_tree(TREE);
        assert_eq!(tree.len(), 12);
        let e5 = tree.iter().find(|n| n.id == "e5").unwrap();
        assert_eq!(tree[e5.parent.unwrap()].id, "e4");
        let e12 = tree.iter().find(|n| n.id == "e12").unwrap();
        assert_eq!(tree[e12.parent.unwrap()].id, "e11");
        assert_eq!(tree[0].parent, None);
    }

    #[test]
    fn locators_use_role_label_and_path_never_ids() {
        let tree = parse_tree(TREE);
        let loc = locator_for(&tree, "e5").unwrap();
        assert_eq!(loc.role, "button");
        assert_eq!(loc.label, "Export PDF");
        // The window title is dropped: it changes with the document.
        assert_eq!(
            loc.path,
            Some(vec![Seg { role: "window".into(), label: String::new() }, Seg { role: "dialog".into(), label: "Export".into() }])
        );
        assert_eq!((loc.rank, loc.of), (0, 1));
        let json = MacroStep::Act { at: loc.clone(), action: "press".into(), value: None }.to_json();
        assert!(!json.to_string().contains("e5"), "no raw id in {json}");
        // Twins under one path get a rank.
        let second = locator_for(&tree, "e9").unwrap();
        assert_eq!((second.rank, second.of), (1, 2));
        // Unlabelled elements get no locator.
        let bare = parse_tree("[e1] window \"W\"\n  [e2] textbox @1,1 [set]");
        assert_eq!(locator_for(&bare, "e2"), None);
        assert_eq!(locator_for(&tree, "e99"), None);
    }

    #[test]
    fn locators_resolve_after_ids_change() {
        let tree = parse_tree(TREE);
        let export = locator_for(&tree, "e5").unwrap();
        let delete2 = locator_for(&tree, "e9").unwrap();
        let footer_save = locator_for(&tree, "e12").unwrap();
        // Same window read later: every id changed, a new element came first,
        // and the document title changed.
        let later = TREE
            .replace("Invoice Q4", "Invoice Q5")
            .replace("[e1]", "[e21]")
            .replace("[e2]", "[e22]")
            .replace("[e3]", "[e23]")
            .replace("[e4]", "[e24]")
            .replace("[e5]", "[e25]")
            .replace("[e6]", "[e26]")
            .replace("[e7]", "[e27]")
            .replace("[e8]", "[e28]")
            .replace("[e9]", "[e29]")
            .replace("[e10]", "[e30]")
            .replace("[e11]", "[e31]")
            .replace("[e12]", "[e32]");
        let later = parse_tree(&later);
        assert_eq!(resolve_in_tree(&export, &later), Resolved::Found("e25".into()));
        assert_eq!(resolve_in_tree(&delete2, &later), Resolved::Found("e29".into()));
        assert_eq!(resolve_in_tree(&footer_save, &later), Resolved::Found("e32".into()));
    }

    #[test]
    fn resolution_fails_closed() {
        let tree = parse_tree(TREE);
        let delete2 = locator_for(&tree, "e9").unwrap();
        // One "Delete" row gone: rank 1 of 2 no longer says which one.
        let one_row = parse_tree(&TREE.replace("      [e9] button \"Delete\" @10,80 [press]\n", ""));
        assert_eq!(resolve_in_tree(&delete2, &one_row), Resolved::Ambiguous(1));
        // Three rows now: rank cannot be trusted.
        let three = parse_tree(&TREE.replace("      [e9] button \"Delete\" @10,80 [press]", "      [e9] button \"Delete\" @10,80 [press]\n      [e13] button \"Delete\" @10,99 [press]"));
        assert!(matches!(resolve_in_tree(&delete2, &three), Resolved::Ambiguous(3)));
        // Gone entirely.
        let export = locator_for(&tree, "e5").unwrap();
        assert_eq!(resolve_in_tree(&export, &parse_tree("[e1] window \"W\"\n  [e2] button \"Cancel\"")), Resolved::Missing);
        // Moved out of its dialog into another one: the anchor no longer fits.
        let moved = parse_tree("[e1] window \"W\"\n  [e2] dialog \"Print\"\n    [e3] button \"Export PDF\"");
        assert_eq!(resolve_in_tree(&export, &moved), Resolved::Missing);
        // Still inside the "Export" dialog, one wrapper deeper: accepted.
        let wrapped = parse_tree("[e1] window \"W\"\n  [e2] dialog \"Export\"\n    [e3] group \"Body\"\n      [e4] button \"Export PDF\"");
        assert_eq!(resolve_in_tree(&export, &wrapped), Resolved::Found("e4".into()));
        // A pathless locator (seen only in a diff) needs a unique match.
        let loose = Locator { role: "button".into(), label: "save".into(), path: None, rank: 0, of: 1, all: 1 };
        assert_eq!(resolve_in_tree(&loose, &tree), Resolved::Ambiguous(2));
        let loose = Locator { label: "back".into(), ..loose };
        assert_eq!(resolve_in_tree(&loose, &tree), Resolved::Found("e3".into()));
        // Role must match too.
        let wrong_role = Locator { role: "link".into(), ..export };
        assert_eq!(resolve_in_tree(&wrong_role, &tree), Resolved::Missing);
    }

    #[test]
    fn find_replies_decide_only_when_certain() {
        let export = Locator { role: "button".into(), label: "Export PDF".into(), path: Some(vec![]), rank: 0, of: 1, all: 1 };
        let one = json!({"ok": true, "rev": 4, "complete": true, "matches": [
            {"id": "e5", "score": 0.97, "line": "[e5] button \"Export PDF\" @1340,44 [press]"},
            {"id": "e9", "score": 0.6, "line": "[e9] menuitem \"Export PDF\" @1,1 [press]"},
            {"id": "e7", "score": 0.5, "line": "[e7] button \"Export\" @1,1 [press]"}]});
        assert_eq!(resolve_from_find(&export, &one, 10), Some(Resolved::Found("e5".into())));
        let two = json!({"ok": true, "complete": true, "matches": [
            {"line": "[e5] button \"Export PDF\""}, {"line": "[e6] button \"export pdf\""}]});
        assert_eq!(resolve_from_find(&export, &two, 10), None);
        let none = json!({"ok": true, "complete": true, "matches": [{"line": "[e7] button \"Export\""}]});
        assert_eq!(resolve_from_find(&export, &none, 10), Some(Resolved::Missing));
        let partial = json!({"ok": true, "complete": false, "matches": [{"line": "[e5] button \"Export PDF\""}]});
        assert_eq!(resolve_from_find(&export, &partial, 10), None);
        let cut = json!({"ok": true, "complete": true, "matches": [{"line": "[e5] button \"Export PDF\""}]});
        assert_eq!(resolve_from_find(&export, &cut, 1), None);
        let twin = Locator { rank: 1, of: 2, ..export.clone() };
        assert_eq!(resolve_from_find(&twin, &one, 10), None);
        // Another element shared the label when recorded: find alone cannot
        // tell which one is left.
        let elsewhere = Locator { all: 2, ..export };
        assert_eq!(resolve_from_find(&elsewhere, &one, 10), None);
    }

    fn ok(v: Value) -> Result<Value, String> {
        let mut v = v;
        v["ok"] = json!(true);
        Ok(v)
    }

    #[test]
    fn recorder_keeps_locators_and_abandons_unsafe_runs() {
        let mut rec = Recorder::new("Export the invoice");
        rec.observe(&json!({"ok": true, "app": "Firefox", "diff": false, "text": TREE}));
        rec.action(&json!({"op": "act", "id": "e5", "action": "press"}), &ok(json!({"via": "element"})));
        rec.action(&json!({"op": "snapshot", "diff": true}), &ok(json!({"diff": true, "text": "DIFF since previous: +1 -0 ~0\n+[e40] button \"Confirm export\""})));
        rec.action(&json!({"op": "act", "id": "e40", "action": "press", "ghost": true}), &ok(json!({})));
        rec.action(&json!({"op": "input", "kind": "key", "combo": "ctrl+s", "rev": 3}), &ok(json!({})));
        rec.action(&json!({"op": "do", "text": "scroll down"}), &ok(json!({"done": true})));
        let done = rec.finish().unwrap();
        assert_eq!(done.key, "export the invoice");
        assert_eq!(done.app, "Firefox");
        assert_eq!(done.steps.len(), 4);
        assert!(matches!(&done.steps[1], MacroStep::Act { at, .. } if at.path.is_none() && at.label == "Confirm export"));
        assert_eq!(done.steps[2], MacroStep::Input { input: json!({"op": "input", "kind": "key", "combo": "ctrl+s"}) });
        // Round trip through storage text.
        assert_eq!(steps_from_json(&steps_to_json(&done.steps)).unwrap(), done.steps);

        let cases: Vec<(Value, Result<Value, String>, &str)> = vec![
            (json!({"op": "input", "kind": "click", "x": 5, "y": 5}), ok(json!({})), "coordinates"),
            (json!({"op": "act", "id": "e5", "action": "press"}), ok(json!({"ok": false})).map(|mut v| { v["ok"] = json!(false); v }), "failed"),
            (json!({"op": "act", "id": "e6", "action": "set_value", "value": "ghp_1234567890abcdefghij"}), ok(json!({})), "secret"),
            (json!({"op": "click", "x": 1, "y": 1}), ok(json!({})), "legacy"),
            (json!({"op": "do", "text": "write an email"}), ok(json!({"done": false})), "handed off"),
            (json!({"op": "act", "id": "e77", "action": "press"}), ok(json!({})), "element"),
        ];
        for (sent, reply, why) in cases {
            let mut rec = Recorder::new("export the invoice");
            rec.observe(&json!({"ok": true, "app": "Firefox", "text": TREE}));
            rec.action(&sent, &reply);
            assert_eq!(rec.abandoned(), Some(why), "{sent}");
            assert!(rec.finish().is_none());
        }
        let mut rec = Recorder::new("log in");
        rec.observe(&json!({"ok": true, "app": "Site", "text": "[e1] window \"W\"\n  [e2] textbox \"Password\" @1,1 [set]"}));
        rec.action(&json!({"op": "act", "id": "e2", "action": "set_value", "value": "hunter2"}), &ok(json!({})));
        assert_eq!(rec.abandoned(), Some("password"));
        let mut rec = Recorder::new("log in");
        rec.observe(&json!({"ok": true, "masked": true, "text": "MASKED"}));
        assert_eq!(rec.abandoned(), Some("masked"));
        assert_eq!(Recorder::new("do that again").abandoned(), Some("phrase"));
        let mut long = Recorder::new("scroll a lot");
        for _ in 0..=MAX_STEPS {
            long.action(&json!({"op": "input", "kind": "scroll", "dy": -5}), &ok(json!({})));
        }
        assert_eq!(long.abandoned(), Some("too long"));
    }

    fn recording(key: &str, label: &str) -> Recording {
        let at = Locator { role: "button".into(), label: label.into(), path: Some(vec![]), rank: 0, of: 1, all: 1 };
        Recording { phrase: key.into(), key: key.into(), app: "Firefox".into(), steps: vec![MacroStep::Act { at, action: "press".into(), value: None }] }
    }

    #[test]
    fn promotes_after_two_matching_successes() {
        let store = Store::memory().unwrap();
        let rec = recording("export the invoice", "Export PDF");
        assert_eq!(record_in(&store, &rec, false).unwrap(), RecordOutcome::Candidate);
        assert_eq!(lookup_in(&store, "export the invoice", None), None, "a candidate is hidden");
        assert!(store.list_memories().is_empty(), "no memory row for a candidate");
        // Different steps replace the candidate instead of promoting.
        assert_eq!(record_in(&store, &recording("export the invoice", "Export"), false).unwrap(), RecordOutcome::Candidate);
        assert_eq!(record_in(&store, &rec, false).unwrap(), RecordOutcome::Candidate);
        let RecordOutcome::Promoted(mem) = record_in(&store, &rec, false).unwrap() else { panic!("not promoted") };
        let rows = store.list_memories();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, mem);
        assert_eq!(rows[0].category, CATEGORY);
        assert!(rows[0].content.contains("press Export PDF"), "{}", rows[0].content);
        let m = lookup_in(&store, "export the invoice", Some("firefox")).unwrap();
        assert_eq!(m.steps, rec.steps);
        assert_eq!(lookup_in(&store, "export the invoice", Some("Safari")), None, "another app skips it");
        assert_eq!(record_in(&store, &rec, false).unwrap(), RecordOutcome::Reinforced);
        // Named recordings promote at once.
        assert!(matches!(record_in(&store, &recording("morning setup", "Start"), true).unwrap(), RecordOutcome::Promoted(_)));
        assert!(lookup_in(&store, "morning setup", None).is_some());
    }

    #[test]
    fn user_switch_and_demotion() {
        let store = Store::memory().unwrap();
        let rec = recording("export the invoice", "Export PDF");
        record_in(&store, &rec, true).unwrap();
        let mem = store.list_memories()[0].id;
        store.set_memory_enabled(mem, false).unwrap();
        assert_eq!(lookup_in(&store, "export the invoice", None), None, "off in Settings means off");
        store.set_memory_enabled(mem, true).unwrap();
        assert!(!note_result_in(&store, "export the invoice", false));
        assert!(lookup_in(&store, "export the invoice", None).is_some(), "one failure keeps it");
        assert!(!note_result_in(&store, "export the invoice", true), "a success resets the count");
        assert!(!note_result_in(&store, "export the invoice", false));
        assert!(note_result_in(&store, "export the invoice", false), "two in a row turn it off");
        assert_eq!(lookup_in(&store, "export the invoice", None), None);
        assert!(!store.list_memories()[0].enabled);
        // Deleting the memory row removes the shortcut; the next runs start over.
        store.delete_memory(mem).unwrap();
        assert_eq!(lookup_in(&store, "export the invoice", None), None);
        assert_eq!(record_in(&store, &rec, false).unwrap(), RecordOutcome::Candidate);
        forget_in(&store, "export the invoice").unwrap();
        assert!(store.glide_macro("export the invoice").is_none());
    }

    #[test]
    fn parses_record_commands() {
        assert_eq!(parse_command("/record morning setup"), Some(Command::Record("morning setup".into())));
        assert_eq!(parse_command("/record \"Export invoice\""), Some(Command::Record("Export invoice".into())));
        assert_eq!(parse_command("/record"), Some(Command::Usage));
        assert_eq!(parse_command("/record cancel"), Some(Command::Cancel));
        assert_eq!(parse_command("/recorder x"), None);
        assert_eq!(parse_command("Remember how you just did that as Morning Setup."), Some(Command::RememberLast("Morning Setup".into())));
        assert_eq!(parse_command("save that as 'export'"), Some(Command::RememberLast("export".into())));
        assert_eq!(parse_command("export the invoice"), None);
    }

    /// A scripted engine: answers by op, logs every request.
    struct Fake {
        log: Vec<Value>,
        snapshot: String,
        app: String,
        gate: Option<&'static str>,
        halt_after: Option<usize>,
        /// Call numbers (from 1) that see an empty window.
        missing_calls: Vec<usize>,
        calls: usize,
    }

    impl Fake {
        fn new(text: &str) -> Fake {
            Fake { log: vec![], snapshot: text.into(), app: "Firefox".into(), gate: None, halt_after: None, missing_calls: vec![], calls: 0 }
        }
    }

    impl Driver for Fake {
        fn call(&mut self, req: &Value) -> Result<Value, String> {
            self.calls += 1;
            self.log.push(req.clone());
            let tree = if self.missing_calls.contains(&self.calls) { String::new() } else { self.snapshot.clone() };
            match req["op"].as_str().unwrap() {
                "find" => {
                    let q = req["query"].as_str().unwrap().to_lowercase();
                    let matches: Vec<Value> = tree
                        .lines()
                        .filter_map(|l| parse_line(l).map(|p| (l.trim().to_string(), p)))
                        .filter(|(_, p)| p.4.to_lowercase().contains(&q))
                        .map(|(l, p)| json!({"id": p.2, "line": l}))
                        .collect();
                    Ok(json!({"ok": true, "rev": 7, "complete": true, "matches": matches}))
                }
                "snapshot" => Ok(json!({"ok": true, "rev": 7, "app": self.app, "text": tree})),
                "settle" => Ok(json!({"ok": true, "settle": {"ms": 3}})),
                "act" | "do" | "input" => {
                    if self.halt_after.is_some_and(|n| self.log.iter().filter(|r| r["op"] == "act").count() > n) {
                        return Ok(json!({"ok": false, "code": "halted", "error": "stopped"}));
                    }
                    if let Some(label) = self.gate
                        && req["op"] == "act"
                        && req["confirm"] != json!(true)
                        && self.snapshot.lines().any(|l| l.contains(&format!("[{}]", req["id"].as_str().unwrap())) && l.contains(label))
                    {
                        return Ok(json!({"ok": false, "code": "needs_confirmation", "error": "\"Send\" sends a message. Confirm to continue."}));
                    }
                    Ok(json!({"ok": true, "via": "element", "done": true, "ms": 1.5}))
                }
                _ => Ok(json!({"ok": false, "error": "unknown op"})),
            }
        }

        fn wait_ms(&mut self, _ms: u64) {}
    }

    fn sample() -> Macro {
        let tree = parse_tree(TREE);
        Macro {
            key: "export the invoice".into(),
            phrase: "Export the invoice".into(),
            app: "Firefox".into(),
            steps: vec![
                MacroStep::Act { at: locator_for(&tree, "e5").unwrap(), action: "press".into(), value: None },
                MacroStep::Act { at: locator_for(&tree, "e6").unwrap(), action: "set_value".into(), value: Some("q4.pdf".into()) },
                MacroStep::Act { at: locator_for(&tree, "e12").unwrap(), action: "press".into(), value: None },
            ],
            memory_id: 1,
            failures: 0,
        }
    }

    #[test]
    fn replay_resolves_by_locator_and_never_confirms() {
        let renumbered = TREE.replace("[e5]", "[e55]").replace("[e6]", "[e66]").replace("[e12]", "[e120]");
        let mut fake = Fake::new(&renumbered);
        let report = replay(&sample(), 0, true, &mut fake);
        assert_eq!(report.end, ReplayEnd::Done);
        assert_eq!(report.steps.len(), 3);
        assert!(report.first_action_ms.is_some());
        let acts: Vec<&Value> = fake.log.iter().filter(|r| r["op"] == "act").collect();
        assert_eq!(acts[0]["id"], "e55");
        assert_eq!(acts[1]["id"], "e66");
        assert_eq!(acts[1]["value"], "q4.pdf");
        assert_eq!(acts[2]["id"], "e120", "the footer Save, told apart by its path");
        assert!(acts.iter().all(|a| a["ghost"] == json!(true) && a["confirm"].is_null()));
        // Step 0 reads the app through a snapshot; step 1 resolves through find.
        assert_eq!(fake.log[0]["op"], "snapshot");
        assert!(fake.log.iter().any(|r| r["op"] == "find"));
    }

    #[test]
    fn replay_stops_at_gates_and_resumes_after_yes() {
        let mut fake = Fake::new(&TREE.replace("Export PDF", "Send"));
        let mut m = sample();
        if let MacroStep::Act { at, .. } = &mut m.steps[0] {
            at.label = "Send".into();
        }
        fake.gate = Some("Send");
        let report = replay(&m, 0, false, &mut fake);
        let ReplayEnd::NeedsConfirm { index, request, .. } = report.end.clone() else { panic!("{:?}", report.end) };
        assert_eq!(index, 0);
        assert!(request["confirm"].is_null());
        assert_eq!(fake.log.iter().filter(|r| r["op"] == "act").count(), 1, "nothing after the gate ran");
        assert!(!report.fall_back(0));
        let yes = run_confirmed(&request, &mut fake).unwrap();
        assert_eq!(yes["ok"], true);
        let rest = replay(&m, index + 1, false, &mut fake);
        assert_eq!(rest.end, ReplayEnd::Done);
        assert_eq!(rest.steps.len(), 2);
    }

    #[test]
    fn replay_fails_closed_and_falls_back() {
        // Wrong app: nothing runs, not a failure.
        let mut fake = Fake::new(TREE);
        fake.app = "Safari".into();
        let report = replay(&sample(), 0, false, &mut fake);
        assert_eq!(report.end, ReplayEnd::WrongApp("Safari".into()));
        assert!(report.fall_back(0));
        assert!(fake.log.iter().all(|r| r["op"] != "act"));
        // First locator missing: fall back.
        let mut fake = Fake::new("[e1] window \"W\"\n  [e2] button \"Cancel\"");
        let report = replay(&sample(), 0, false, &mut fake);
        assert!(matches!(report.end, ReplayEnd::Failed { index: 0, .. }), "{:?}", report.end);
        assert!(report.fall_back(0));
        // A later step missing: stop, say which ran, no fall back.
        let mut fake = Fake::new(&TREE.replace("[e12] button \"Save\"", "[e12] button \"Close\""));
        let report = replay(&sample(), 0, false, &mut fake);
        assert!(matches!(report.end, ReplayEnd::Failed { index: 2, .. }), "{:?}", report.end);
        assert_eq!(report.steps.len(), 2);
        assert!(!report.fall_back(0));
        assert!(fake.log.iter().any(|r| r["op"] == "settle"), "waited for the screen once");
        // Halt mid-way.
        let mut fake = Fake::new(TREE);
        fake.halt_after = Some(1);
        let report = replay(&sample(), 0, false, &mut fake);
        assert_eq!(report.end, ReplayEnd::Stopped);
        // Ghost mode refuses recorded keys.
        let mut m = sample();
        m.steps.insert(1, MacroStep::Input { input: json!({"kind": "key", "combo": "ctrl+s"}) });
        let mut fake = Fake::new(TREE);
        let report = replay(&m, 0, true, &mut fake);
        assert!(matches!(report.end, ReplayEnd::Failed { index: 1, .. }));
        let mut fake = Fake::new(TREE);
        let report = replay(&m, 0, false, &mut fake);
        assert_eq!(report.end, ReplayEnd::Done);
        assert!(fake.log.iter().any(|r| r["op"] == "input" && r["combo"] == "ctrl+s"));
    }

    #[test]
    fn recorder_skips_waits_and_checks() {
        let mut r = Recorder::new("export the invoice");
        r.observe(&json!({"ok": true, "app": "Firefox", "text": TREE}));
        // The model's `wait` (settle) and a gate check change nothing.
        r.action(&json!({"op": "settle", "timeout_ms": 500}), &Ok(json!({"ok": true, "settle": {"ms": 3}})));
        r.action(&json!({"op": "classify", "text": "Send"}), &Ok(json!({"ok": true})));
        assert!(r.abandoned().is_none(), "{:?}", r.abandoned());
        assert!(r.steps().is_empty());
    }

    #[test]
    fn teammate_replay_goes_ghost_beside_the_user() {
        // Replay checks the stop between steps; a halt from another test must
        // not land in the middle of this one.
        let _latch = crate::glide_native::test_latch();
        use crate::glide_lease::{Leases, Owner};
        let leases = Leases::with(std::sync::Arc::new(Instant::now), crate::glide_lease::IDLE, std::time::Duration::from_millis(50));
        // The user is typing (holds the Live lease).
        drop(leases.begin(&Owner::User, "You", &json!({"op": "input", "kind": "text", "text": "hi"}), None, &|| false).unwrap());
        let mut d = LeasedDriver { leases: &leases, owner: Owner::Crew("ada".into()), name: "Ada".into(), inner: Fake::new(TREE), halted: || false };
        let report = replay(&sample(), 0, false, &mut d);
        assert_eq!(report.end, ReplayEnd::Done);
        let acts: Vec<&Value> = d.inner.log.iter().filter(|r| r["op"] == "act").collect();
        assert_eq!(acts.len(), 3);
        assert!(acts.iter().all(|a| a["ghost"] == json!(true)), "element actions only beside the user");
        // Recorded keys need the keyboard: the teammate gets busy, naming the user.
        let mut m = sample();
        m.steps.insert(0, MacroStep::Input { input: json!({"kind": "key", "combo": "ctrl+s"}) });
        m.app = String::new();
        let mut d = LeasedDriver { leases: &leases, owner: Owner::Crew("ada".into()), name: "Ada".into(), inner: Fake::new(TREE), halted: || false };
        let report = replay(&m, 0, false, &mut d);
        assert!(matches!(&report.end, ReplayEnd::Failed { index: 0, error } if error.contains("You is using the keyboard")), "{:?}", report.end);
        assert!(report.fall_back(0));
    }

    /// Live: gtk3-widget-factory under Xvfb with AT-SPI (see the report for
    /// the harness). Records locators for two tree cells from a real
    /// snapshot, then replays them in Ghost mode by locator.
    #[test]
    #[ignore]
    fn live_gtk_locators_replay() {
        struct Raw(Vec<Value>);
        impl Driver for Raw {
            fn call(&mut self, req: &Value) -> Result<Value, String> {
                self.0.push(req.clone());
                crate::glide_native::call(req)
            }
        }
        let mut d = Raw(Vec::new());
        let snap = d.call(&json!({"op": "snapshot", "max_nodes": 300})).unwrap();
        assert_eq!(snap["ok"], true, "{snap}");
        let tree = parse_tree(snap["text"].as_str().unwrap());
        let id_of = |label: &str| tree.iter().find(|n| n.label == label).map(|n| n.id.clone()).unwrap_or_else(|| panic!("no {label} in {}", snap["text"]));
        let (andrea, otto) = (id_of("Andrea"), id_of("Otto"));
        let loc_a = locator_for(&tree, &andrea).unwrap();
        let loc_o = locator_for(&tree, &otto).unwrap();
        eprintln!("locators: {loc_a:?} / {loc_o:?}");
        let m = Macro {
            key: "select otto then andrea".into(),
            phrase: "select Otto then Andrea".into(),
            app: snap["app"].as_str().unwrap_or("").to_string(),
            steps: vec![
                MacroStep::Act { at: loc_o, action: "select".into(), value: None },
                MacroStep::Act { at: loc_a, action: "select".into(), value: None },
            ],
            memory_id: 1,
            failures: 0,
        };
        let stored = steps_from_json(&steps_to_json(&m.steps)).unwrap();
        assert_eq!(stored, m.steps);
        let t0 = Instant::now();
        let report = replay(&m, 0, true, &mut d);
        let total = ms_since(t0);
        eprintln!("replay: {:?} first_action_ms={:?} total_ms={total} steps={:?}", report.end, report.first_action_ms, report.steps);
        assert_eq!(report.end, ReplayEnd::Done);
        let acted: Vec<String> = d.0.iter().filter(|r| r["op"] == "act").map(|r| r["id"].as_str().unwrap().to_string()).collect();
        assert!(d.0.iter().filter(|r| r["op"] == "act").all(|r| r["ghost"] == json!(true) && r["confirm"].is_null()));
        // Parity with the engine's own tier 1 matcher: `do "select X"` picks
        // the same elements the locators resolved to.
        let picked = |text: &str| {
            let r = crate::glide_native::call(&json!({"op": "do", "text": text, "ghost": true})).unwrap();
            eprintln!("do {text}: {r}");
            r["steps"][0]["id"].as_str().unwrap_or("").to_string()
        };
        assert_eq!(acted, vec![picked("select Otto"), picked("select Andrea")]);
        // A wrong app is skipped without acting.
        let other = Macro { app: "Some Other App".into(), ..m };
        assert!(matches!(replay(&other, 0, true, &mut d).end, ReplayEnd::WrongApp(_)));
    }

    #[test]
    fn replay_waits_for_late_elements() {
        // Call 1 is step 0's snapshot and call 2 its act. Step 1's first find
        // (call 3) sees an empty window; after `settle` the field is there.
        let mut fake = Fake::new(TREE);
        fake.missing_calls = vec![3];
        let report = replay(&sample(), 0, false, &mut fake);
        assert_eq!(report.end, ReplayEnd::Done);
        let ops: Vec<&str> = fake.log.iter().map(|r| r["op"].as_str().unwrap()).collect();
        assert_eq!(&ops[..5], &["snapshot", "act", "find", "settle", "find"]);
    }
}
