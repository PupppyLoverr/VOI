//! The platform contract. Each file in `platform/` implements the same set of
//! declarations; `Platform` picks one at comptime. Backends load OS libraries
//! with `std.DynLib` at first use instead of linking them, so the engine adds
//! no link-time dependency and a missing library degrades to `Unsupported`.
//!
//! Every platform module provides:
//!
//! ```zig
//! pub const name: []const u8;                       // "atspi+xtest", "ax+cgevent", "uia+sendinput"
//! pub fn probe() Probe;                             // what works right now, cheap, cached by the caller
//! pub fn capture(b: *dom.Builder, opts: CaptureOptions) Error!void;
//! pub fn perform(handle: usize, action: Action, value: []const u8) Error!void;
//! pub fn input(ev: InputEvent) Error!void;
//! pub fn releaseHandle(handle: usize) void;
//! pub fn openApp(name_or_path: []const u8) Error!void;
//! pub fn openUrl(url: []const u8) Error!void;
//! ```
//!
//! `capture` fills `b.snap` with the focused application's front window
//! (`app`, `window`, `pid`, `screen`) and its nodes, depth first, parents
//! before children. It retains each handle it stores; the engine calls
//! `releaseHandle` for every node of a snapshot it drops.
//!
//! `perform` acts on an element directly (AXPress, InvokePattern, AT-SPI
//! do_action), which works on background windows and never moves the pointer
//! ("ghost" mode). `input` posts synthetic pointer and keyboard events
//! ("live" mode) for apps whose elements cannot be driven directly.
//!
//! A walk that stops early (`opts.deadline_ms` or its own deadline, a hung
//! app) sets `b.snap.complete = false`. Optional, found with `@hasDecl`:
//!
//! ```zig
//! // Re-reads an element's current value into `buf` (cut to fit on a
//! // character boundary), or null when it cannot be read. Used to verify
//! // `set_value`.
//! pub fn readValue(handle: usize, buf: []u8) ?[]const u8;
//! ```

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom.zig");

pub const Error = error{
    /// This OS, display server or library is not supported.
    Unsupported,
    /// The OS refused: Accessibility / Screen Recording not granted, no AT-SPI bus.
    PermissionDenied,
    /// The element is gone or the handle is stale.
    NotFound,
    /// The element exists but refused this action.
    ActionFailed,
    OutOfMemory,
};

pub const Action = enum {
    press,
    set_value,
    focus,
    toggle,
    select,
    expand,
    collapse,
    scroll_into_view,
    show_menu,
};

pub const Button = enum { left, right, middle };

pub const Modifiers = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    /// Command on macOS, the Windows key elsewhere.
    super: bool = false,
    _pad: u4 = 0,
};

/// A key by name: a single character ("a", "1", "/") or a named key
/// ("enter", "tab", "escape", "backspace", "delete", "space", "up", "down",
/// "left", "right", "home", "end", "pageup", "pagedown", "f1".."f12").
pub const Key = []const u8;

pub const InputEvent = union(enum) {
    move: struct { x: i32, y: i32 },
    click: struct { x: i32, y: i32, button: Button = .left, count: u8 = 1 },
    drag: struct { x: i32, y: i32, to_x: i32, to_y: i32 },
    /// Wheel input at a point. One unit is one wheel notch (a line):
    /// `dy > 0` scrolls up, `dy < 0` down, `dx > 0` right, `dx < 0` left.
    /// Every backend maps this to its own sign (CGEvent's horizontal wheel
    /// is positive to the left; X11 uses buttons 4 up, 5 down, 6 left,
    /// 7 right; Windows `MOUSEEVENTF_HWHEEL` is positive to the right).
    scroll: struct { x: i32, y: i32, dx: i32 = 0, dy: i32 = 0 },
    key: struct { key: Key, mods: Modifiers = .{} },
    /// Types literal text (Unicode), not a key combination.
    text: []const u8,
};

pub const CaptureOptions = struct {
    max_nodes: usize = 400,
    max_depth: u8 = 24,
    /// Skip nodes that are offscreen or zero-sized.
    visible_only: bool = true,
    /// Capture this app (by name, case-insensitive substring) instead of the focused one.
    app: []const u8 = "",
    /// Wall-clock budget for the walk in milliseconds; 0 means the backend's
    /// own default. A walk cut short sets `complete = false` on the snapshot.
    deadline_ms: u32 = 0,
};

pub const Probe = struct {
    /// The accessibility tree can be read.
    tree: bool = false,
    /// Elements can be acted on directly.
    actions: bool = false,
    /// Synthetic input can be posted.
    input: bool = false,
    /// A human-readable reason when something is false, e.g.
    /// "grant Accessibility in System Settings" or "no AT-SPI bus". It may
    /// also be set while everything is true, as a hint: macOS without Screen
    /// Recording, where some windows read nearly empty.
    reason: []const u8 = "",
};

pub const Platform = switch (builtin.os.tag) {
    .linux => @import("platform/linux.zig"),
    .macos => @import("platform/darwin.zig"),
    .windows => @import("platform/windows.zig"),
    else => @import("platform/none.zig"),
};

test {
    _ = Platform;
    _ = @import("platform/none.zig");
    _ = @import("platform/fake.zig");
    // The pure tables of the other OSes' backends run on every host.
    _ = @import("platform/darwin_tables.zig");
    _ = @import("platform/windows_tables.zig");
}
