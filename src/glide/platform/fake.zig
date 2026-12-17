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

pub const name = "fake";

pub var probe_result: backend.Probe = .{ .tree = true, .actions = true, .input = true };
pub var app: []const u8 = "Fake";
pub var window: []const u8 = "Window";
pub var pid: i64 = 42;
pub var screen: dom.Rect = .{ .w = 1920, .h = 1080 };
/// What `capture` reports, parents before children.
pub var nodes: []const dom.Node = &.{};
pub var capture_error: ?backend.Error = null;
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
    if (opts.app.len > 0 and !containsIgnoreCase(app, opts.app)) return error.NotFound;
    captures += 1;
    last_deadline_ms = opts.deadline_ms;
    b.snap.app = app;
    b.snap.window = window;
    b.snap.pid = pid;
    b.snap.screen = screen;
    if (partial) b.snap.complete = false;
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

pub fn openUrl(url: []const u8) backend.Error!void {
    if (open_error) |e| return e;
    record("open_url {s}", .{url});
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
