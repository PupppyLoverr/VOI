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
//!
//! // Settle: count UI change events from the OS for one app. `watch` starts
//! // or retargets counting for `pid`; it is idempotent and never blocks long.
//! // `changes` returns a monotonically increasing count for the watched pid
//! // and pumps the OS event queue without blocking (at most ~2 ms); null means
//! // there is no event source, so the engine polls the tree digest instead.
//! pub fn watch(pid: i64) void;
//! pub fn changes() ?u64;
//! pub fn unwatch() void;
//!
//! // Takeover: a monotonically increasing count of user key presses, button
//! // presses and pointer moves over 12 px that are not the engine's own
//! // tagged input. Pumps without blocking; null means unknown.
//! pub fn userInputs() ?u64;
//!
//! // Ghost pointer and keys: deliver to the app without moving the user's
//! // pointer or stealing focus. error.Unsupported when this target cannot.
//! pub fn ghostInput(ev: InputEvent, pid: i64) Error!void;
//!
//! // macOS: press the enabled menu item bound to a shortcut (works in the
//! // background). Returns the item title (a slice of `title_buf`) or null
//! // when no item matches.
//! pub fn menuShortcut(pid: i64, key: Key, mods: Modifiers, title_buf: []u8) Error!?[]const u8;
//! // The title `menuShortcut` would press, without pressing it, so the
//! // engine can gate a destructive item ("Move to Trash") first. Without it
//! // the engine gates well-known destructive combinations instead.
//! pub fn menuShortcutFind(pid: i64, key: Key, mods: Modifiers, title_buf: []u8) Error!?[]const u8;
//!
//! // On-screen agent cursor, halo, target ring and callout (Linux X11 and
//! // Windows; macOS keeps the Swift HUD). Non-blocking, never fails, copies
//! // any strings it keeps.
//! pub fn overlay(cmd: Overlay) void;
//! // Takes the overlay off the screen (`on`) or puts it back, for the app's
//! // own screenshots. Counted: as many resumes as pauses. Returns once the
//! // overlay is gone from the screen (at most about 0.1 s).
//! pub fn overlayPause(on: bool) void;
//!
//! // OCR for apps that expose nothing: append text nodes found by OS OCR
//! // inside `window`. Nodes: role .text, source .ocr, actions.press = true,
//! // handle 0, parent = the window node, bounds in screen pixels. Use
//! // `ocr.zig` to turn recognized words into nodes. The engine passes a
//! // window node's rectangle, never the whole screen.
//! pub fn ocr(b: *dom.Builder, window: dom.Rect, pid: i64) Error!void;
//! // Set when `ocr` reads only `pid`'s own window pixels (macOS, Linux
//! // X11, Windows), not the screen, where another app's window (a masked
//! // password manager) may cover it. Without it the engine OCRs only front-window snapshots,
//! // never a window read by name that may sit behind others.
//! pub const ocr_reads_window = true;
//! // Why `ocr` cannot run here (a missing OCR library, no display), or
//! // null. The engine puts it in `ocr_reason` instead of a generic text.
//! pub fn ocrUnavailableReason() ?[]const u8;
//!
//! // Why `ghostInput` returns error.Unsupported on this system. The engine
//! // puts it in the `unsupported` reply instead of a generic text.
//! pub const ghost_input_reason: []const u8;
//!
//! // The front app's pid from a cheap lookup (Linux X11: the active
//! // window's _NET_WM_PID), or null when unknown. Arming a settle wait and
//! // aiming keys use it instead of a tree read.
//! pub fn frontPid() ?i64;
//!
//! // The user's open top-level app windows for the `apps` op: front window
//! // first, then z-order (top to bottom). Skip the engine's own windows,
//! // tool windows and popups, windows DWM or the window manager hides, and
//! // windows with no title. `app` is the process or app display name, kept
//! // short; `title` is the window title. Strings are allocated from `a`
//! // (the request's arena) and may be longer than the reply allows: the
//! // engine cleans them, blanks a masked app's title and caps the list.
//! pub fn listApps(a: std.mem.Allocator, out: *std.ArrayList(AppWindow)) Error!void;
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

/// One entry of the `listApps` hook.
pub const AppWindow = struct {
    app: []const u8,
    title: []const u8,
    front: bool = false,
    minimized: bool = false,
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

/// A command for the on-screen agent cursor (`overlay` hook). Colours are
/// 0xRRGGBB. Backends copy any string they keep.
pub const Overlay = union(enum) {
    /// Turns the overlay on or off and sets its colours.
    config: struct { enable: bool, accent: u32, bg: u32, fg: u32, reduce_motion: bool },
    /// Moves the agent cursor; `press` shows a click ripple; `ghost` marks
    /// input that does not move the user's pointer.
    point: struct { x: i32, y: i32, press: bool, ghost: bool },
    drag: struct { x: i32, y: i32, to_x: i32, to_y: i32 },
    /// A box around the target plus a short callout.
    ring: struct { x: i32, y: i32, w: i32, h: i32, label: []const u8 },
    hide,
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
