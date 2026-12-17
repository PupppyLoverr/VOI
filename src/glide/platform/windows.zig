//! Filled in by the windows backend implementation. Until then it behaves like none.zig.

const none = @import("none.zig");
pub const name = none.name;
pub const probe = none.probe;
pub const capture = none.capture;
pub const perform = none.perform;
pub const input = none.input;
pub const releaseHandle = none.releaseHandle;
pub const openApp = none.openApp;
pub const openUrl = none.openUrl;
