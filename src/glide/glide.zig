//! Glide engine: native, vision-free computer use.
//!
//! This folder is a self-contained module. It imports only `std`, `builtin`
//! and its own files, so it builds and tests on its own
//! (`zig build glide-test`, `zig build glide-lib`) and adds well under 1 MB to
//! the app. The app calls it in-process through the C ABI in `abi.zig`: one
//! JSON request in, one JSON reply out, no child process and no Python.
//!
//! Layers:
//! - `dom.zig`: the Desktop DOM. Nodes from any accessibility tree, stable
//!   element ids (`e12`), the compact text form sent to a model, and diffs.
//! - `phrase.zig`: tier 0. Parses common commands ("open Safari", "scroll
//!   down", "press cmd+s") into actions with no model at all.
//! - `resolve.zig`: tier 1. Fuzzy-matches a spoken target ("click Export
//!   PDF") against the live Desktop DOM.
//! - `safety.zig`: sensitive-window masking and the destructive-action gate.
//! - `plan.zig`: validates a model's action batch before anything runs.
//! - `ocr.zig`: turns words from an OS OCR engine into text nodes for apps
//!   that expose no accessibility tree.
//! - `backend.zig`: picks the platform backend at comptime (`platform/`).
//! - `api.zig`: the JSON request dispatcher behind the C ABI.

pub const dom = @import("dom.zig");
pub const phrase = @import("phrase.zig");
pub const resolve = @import("resolve.zig");
pub const safety = @import("safety.zig");
pub const plan = @import("plan.zig");
pub const ocr = @import("ocr.zig");
pub const backend = @import("backend.zig");
pub const api = @import("api.zig");

pub const version = "0.1.0";

test {
    _ = dom;
    _ = phrase;
    _ = resolve;
    _ = safety;
    _ = plan;
    _ = ocr;
    _ = backend;
    _ = api;
    _ = @import("abi.zig");
    _ = @import("mcp.zig");
    _ = @import("bench.zig");
    _ = @import("web/web.zig");
}
