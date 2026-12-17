//! A scripted desktop for tests. It implements the whole platform contract
//! from module-level state that a test sets up and then inspects:
//!
//! ```zig
//! fake.reset();
//! fake.nodes = &.{ .{ .role = .button, .name = "Send", .actions = .{ .press = true } } };
//! fake.action_errors.set(.set_value, error.Unsupported);
//! // ... drive Engine(fake) ...
//! try std.testing.expectEqualStrings("perform press \"Send\"\n", fake.logged());
//! ```
//!
//! Every perform, input and open is appended to `log` as one line. Handles
//! encode the capture generation and node index, so a test can make handles
//! from older captures stale (`stale_old_handles`) and check that the engine
//! releases every handle it was given (`retained == released`).

const std = @import("std");
const backend = @import("../backend.zig");
const dom = @import("../dom.zig");
const ocr_words = @import("../ocr.zig");

pub const name = "fake";

pub var probe_result: backend.Probe = .{ .tree = true, .actions = true, .input = true };
pub var app: []const u8 = "Fake";
pub var window: []const u8 = "Window";
pub var pid: i64 = 42;
pub var screen: dom.Rect = .{ .w = 1920, .h = 1080 };
/// What `capture` reports, parents before children.
pub var nodes: []const dom.Node = &.{};
pub var capture_error: ?backend.Error = null;
/// `capture` fails with `NotFound` while `now_ns` is in this range (no front
/// window for a moment).
pub var capture_gap: ?struct { from: u64, to: u64 } = null;
/// Errors `perform` returns, per action.
pub var action_errors: std.EnumArray(backend.Action, ?backend.Error) = .initFill(null);
pub var input_error: ?backend.Error = null;
pub var open_error: ?backend.Error = null;
/// When set, `perform` on a handle from an earlier capture returns `NotFound`.
pub var stale_old_handles: bool = false;
/// When set, `capture` reports a walk cut short (`complete = false`).
pub var partial: bool = false;
/// Called after each successful `perform`, e.g. to press a stop button
/// half-way through a batch.
pub var on_perform: ?*const fn () void = null;
/// Called at the end of each successful `capture` (a stop pressed while a
/// slow window is read).
pub var on_capture: ?*const fn () void = null;
/// Called after each successful `input`.
pub var on_input: ?*const fn () void = null;
/// The `deadline_ms` of the last capture.
pub var last_deadline_ms: u32 = 0;
/// What `readValue` returns: the last value set (`echo`), nothing, or this.
pub var readback: union(enum) { echo, none, fixed: []const u8 } = .echo;
var last_set: [256]u8 = undefined;
var last_set_len: usize = 0;

// ---- optional hooks: a virtual clock, settle events, user input, ghost
// input, menu shortcuts, the overlay and OCR ----

/// The virtual clock the engine reads (`testClockNs`). `testSleepNs`
/// advances it, so a settle that waits 120 ms takes no real time.
pub var now_ns: u64 = 0;
/// Virtual time a capture takes.
pub var capture_cost_ns: u64 = 0;
/// When false, `changes` returns null (no event source): the engine polls.
pub var events: bool = true;
/// Virtual times (ns since `watch`) at which the watched app changes.
pub var change_at: []const u64 = &.{};
/// Each frame replaces `nodes` from its virtual time on (absolute `now_ns`).
pub const Frame = struct { at_ns: u64, nodes: []const dom.Node };
pub var frames: []const Frame = &.{};
pub var watched: ?i64 = null;
/// The pid of the last `watch`, kept after `unwatch`.
pub var last_watched: ?i64 = null;
var watch_ns: u64 = 0;
pub var watch_calls: usize = 0;
pub var unwatch_calls: usize = 0;
/// Called on each `changes` (a stop pressed while the engine settles).
pub var on_changes: ?*const fn () void = null;
/// What `userInputs` returns; null means unknown.
pub var user_inputs: ?u64 = null;
/// Called on each `userInputs`, e.g. to keep the user typing.
pub var on_user: ?*const fn () void = null;
pub var ghost_error: ?backend.Error = null;
/// Menu items `menuShortcut` and `menuShortcutFind` know, per shortcut.
pub const MenuItem = struct { key: []const u8, mods: backend.Modifiers, title: []const u8 };
pub var menu_items: []const MenuItem = &.{};
/// This many `menuShortcut` calls find nothing, as when the item the lookup
/// found changed before the press.
pub var menu_press_misses: usize = 0;
/// What `listApps` reports, and the error it returns instead.
pub var apps: []const backend.AppWindow = &.{};
pub var apps_error: ?backend.Error = null;
/// When false, `overlay` is absent in effect: calls are not logged.
pub var overlay_log: bool = true;
/// Words `ocr` recognizes, in window-relative pixels.
pub var ocr_result: []const ocr_words.Word = &.{};
pub var ocr_error: ?backend.Error = null;
pub var ocr_calls: usize = 0;
/// `ocr` reads only the app's own window pixels (as macOS does), so the
/// engine may OCR a window read by name. A var so a test can turn it off.
pub var ocr_reads_window: bool = true;

pub var captures: usize = 0;
pub var retained: usize = 0;
pub var released: usize = 0;
pub var log_buf: [8192]u8 = undefined;
pub var log_len: usize = 0;

/// Restores the default desktop and clears the log and counters.
pub fn reset() void {
    probe_result = .{ .tree = true, .actions = true, .input = true };
    app = "Fake";
    window = "Window";
    pid = 42;
    screen = .{ .w = 1920, .h = 1080 };
    nodes = &.{};
    capture_error = null;
    capture_gap = null;
    apps = &.{};
    apps_error = null;
    action_errors = .initFill(null);
    input_error = null;
    open_error = null;
    stale_old_handles = false;
    partial = false;
    on_perform = null;
    on_capture = null;
    on_input = null;
    readback = .echo;
    last_set_len = 0;
    now_ns = 0;
    capture_cost_ns = 0;
    events = true;
    change_at = &.{};
    frames = &.{};
    watched = null;
    last_watched = null;
    watch_ns = 0;
    watch_calls = 0;
    unwatch_calls = 0;
    on_changes = null;
    user_inputs = null;
    on_user = null;
    ghost_error = null;
    menu_items = &.{};
    menu_press_misses = 0;
    overlay_log = true;
    ocr_result = &.{};
    ocr_error = null;
    ocr_calls = 0;
    ocr_reads_window = true;
    captures = 0;
    retained = 0;
    released = 0;
    log_len = 0;
}

pub fn logged() []const u8 {
    return log_buf[0..log_len];
}

pub fn clearLog() void {
    log_len = 0;
}

fn record(comptime fmt: []const u8, args: anytype) void {
    const out = std.fmt.bufPrint(log_buf[log_len..], fmt ++ "\n", args) catch return;
    log_len += out.len;
}

const per_capture = 100_000;

pub fn probe() backend.Probe {
    return probe_result;
}

pub fn capture(b: *dom.Builder, opts: backend.CaptureOptions) backend.Error!void {
    if (capture_error) |e| return e;
    if (capture_gap) |g| if (now_ns >= g.from and now_ns < g.to) return error.NotFound;
    if (opts.app.len > 0 and !containsIgnoreCase(app, opts.app)) return error.NotFound;
    captures += 1;
    last_deadline_ms = opts.deadline_ms;
    b.snap.app = app;
    b.snap.window = window;
    b.snap.pid = pid;
    b.snap.screen = screen;
    if (partial) b.snap.complete = false;
    now_ns += capture_cost_ns;
    for (frames) |f| if (f.at_ns <= now_ns) {
        nodes = f.nodes;
    };
    for (nodes, 0..) |n, i| {
        var node = n;
        node.handle = captures * per_capture + i + 1;
        _ = b.add(node) catch |e| switch (e) {
            error.Full => break,
            error.OutOfMemory => return error.OutOfMemory,
        };
        retained += 1;
    }
    if (on_capture) |f| f();
}

pub fn perform(handle: usize, action: backend.Action, value: []const u8) backend.Error!void {
    if (handle == 0) return error.NotFound;
    const gen = handle / per_capture;
    const index = handle % per_capture - 1;
    if (stale_old_handles and gen != captures) return error.NotFound;
    if (action_errors.get(action)) |e| return e;
    const label = if (index < nodes.len) nodes[index].name else "?";
    if (action == .set_value) {
        last_set_len = @min(value.len, last_set.len);
        @memcpy(last_set[0..last_set_len], value[0..last_set_len]);
    }
    if (value.len > 0) {
        record("perform {t} \"{s}\" = \"{s}\"", .{ action, label, value });
    } else {
        record("perform {t} \"{s}\"", .{ action, label });
    }
    if (on_perform) |f| f();
}

pub fn input(ev: backend.InputEvent) backend.Error!void {
    if (input_error) |e| return e;
    switch (ev) {
        .move => |m| record("input move {d},{d}", .{ m.x, m.y }),
        .click => |c| record("input click {d},{d} {t} {d}", .{ c.x, c.y, c.button, c.count }),
        .drag => |d| record("input drag {d},{d} {d},{d}", .{ d.x, d.y, d.to_x, d.to_y }),
        .scroll => |s| record("input scroll {d},{d} {d},{d}", .{ s.x, s.y, s.dx, s.dy }),
        .key => |k| record("input key {s}{s}{s}{s}{s}", .{
            if (k.mods.ctrl) "ctrl+" else "",
            if (k.mods.alt) "alt+" else "",
            if (k.mods.shift) "shift+" else "",
            if (k.mods.super) "super+" else "",
            k.key,
        }),
        .text => |t| record("input text \"{s}\"", .{t}),
    }
    if (on_input) |f| f();
}

/// Cuts to fit on a character boundary, as the real backends do.
pub fn readValue(handle: usize, buf: []u8) ?[]const u8 {
    if (handle == 0) return null;
    const v = dom.truncateUtf8(switch (readback) {
        .echo => last_set[0..last_set_len],
        .none => return null,
        .fixed => |f| f,
    }, buf.len);
    @memcpy(buf[0..v.len], v);
    return buf[0..v.len];
}

pub fn releaseHandle(handle: usize) void {
    if (handle != 0) released += 1;
}

pub fn openApp(name_or_path: []const u8) backend.Error!void {
    if (open_error) |e| return e;
    record("open_app {s}", .{name_or_path});
}

pub fn listApps(a: std.mem.Allocator, out: *std.ArrayList(backend.AppWindow)) backend.Error!void {
    if (apps_error) |e| return e;
    try out.appendSlice(a, apps);
}

pub fn openUrl(url: []const u8) backend.Error!void {
    if (open_error) |e| return e;
    record("open_url {s}", .{url});
}

pub fn testClockNs() u64 {
    return now_ns;
}

pub fn testSleepNs(ns: u64) void {
    now_ns += ns;
}

pub fn watch(target: i64) void {
    watch_calls += 1;
    if (watched != target) watch_ns = now_ns;
    watched = target;
    last_watched = target;
}

pub fn changes() ?u64 {
    if (on_changes) |f| f();
    if (!events) return null;
    var n: u64 = 0;
    for (change_at) |t| n += @intFromBool(watched != null and watch_ns + t <= now_ns);
    return n;
}

pub fn unwatch() void {
    unwatch_calls += 1;
    watched = null;
}

pub fn userInputs() ?u64 {
    if (on_user) |f| f();
    return user_inputs;
}

pub fn ghostInput(ev: backend.InputEvent, target: i64) backend.Error!void {
    if (ghost_error) |e| return e;
    switch (ev) {
        .click => |c| record("ghost click {d},{d} pid {d}", .{ c.x, c.y, target }),
        .move => |m| record("ghost move {d},{d} pid {d}", .{ m.x, m.y, target }),
        .text => |t| record("ghost text \"{s}\" pid {d}", .{ t, target }),
        .key => |k| record("ghost key {s} pid {d}", .{ k.key, target }),
        else => return error.Unsupported,
    }
}

fn findMenu(key: backend.Key, mods: backend.Modifiers) ?[]const u8 {
    for (menu_items) |m| {
        if (std.ascii.eqlIgnoreCase(m.key, key) and @as(u8, @bitCast(m.mods)) == @as(u8, @bitCast(mods))) return m.title;
    }
    return null;
}

pub fn menuShortcutFind(target: i64, key: backend.Key, mods: backend.Modifiers, title_buf: []u8) backend.Error!?[]const u8 {
    _ = target;
    const t = findMenu(key, mods) orelse return null;
    const n = @min(t.len, title_buf.len);
    @memcpy(title_buf[0..n], t[0..n]);
    return title_buf[0..n];
}

pub fn menuShortcut(target: i64, key: backend.Key, mods: backend.Modifiers, title_buf: []u8) backend.Error!?[]const u8 {
    if (menu_press_misses > 0) {
        menu_press_misses -= 1;
        return null;
    }
    const t = (try menuShortcutFind(target, key, mods, title_buf)) orelse return null;
    record("menu \"{s}\" pid {d}", .{ t, target });
    return t;
}

pub fn overlay(cmd: backend.Overlay) void {
    if (!overlay_log) return;
    switch (cmd) {
        .config => |c| record("overlay config {} #{x:0>6}", .{ c.enable, c.accent }),
        .point => |p| record("overlay {s} {d},{d}{s}", .{ if (p.press) "press" else "point", p.x, p.y, if (p.ghost) " ghost" else "" }),
        .drag => |d| record("overlay drag {d},{d} {d},{d}", .{ d.x, d.y, d.to_x, d.to_y }),
        .ring => |r| record("overlay ring {d},{d} {d}x{d} \"{s}\"", .{ r.x, r.y, r.w, r.h, r.label }),
        .hide => record("overlay hide", .{}),
    }
}

pub fn overlayPause(on: bool) void {
    if (overlay_log) record("overlay pause {}", .{on});
}

pub fn ocr(b: *dom.Builder, window_rect: dom.Rect, target: i64) backend.Error!void {
    _ = target;
    ocr_calls += 1;
    if (ocr_error) |e| return e;
    _ = try ocr_words.addWords(b, ocr_result, .{ .origin_x = window_rect.x, .origin_y = window_rect.y });
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    for (0..haystack.len - needle.len + 1) |i| {
        if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    }
    return false;
}

test "fake desktop records what it is asked to do" {
    reset();
    defer reset();
    nodes = &.{
        .{ .role = .window, .name = "Main" },
        .{ .role = .button, .name = "Send", .parent = 0, .depth = 1, .actions = .{ .press = true } },
    };
    var s = dom.Snapshot.init(std.testing.allocator);
    defer s.deinit();
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 1 };
    try capture(&b, .{});
    try std.testing.expectEqual(@as(usize, 1), s.nodes.items.len);
    try std.testing.expectError(error.NotFound, capture(&b, .{ .app = "Other" }));
    try perform(per_capture + 2, .press, "");
    try input(.{ .key = .{ .key = "s", .mods = .{ .ctrl = true } } });
    try input(.{ .click = .{ .x = 3, .y = 4 } });
    action_errors.set(.toggle, error.Unsupported);
    try std.testing.expectError(error.Unsupported, perform(per_capture + 2, .toggle, ""));
    try std.testing.expectEqualStrings("perform press \"Send\"\ninput key ctrl+s\ninput click 3,4 left 1\n", logged());
    releaseHandle(s.nodes.items[0].handle);
    try std.testing.expectEqual(retained, released);
}
