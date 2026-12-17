//! Browser DOM bridge: reads and drives web pages in Chromium browsers
//! through the Chrome DevTools Protocol, alongside the OS accessibility tree.
//!
//! When the front window belongs to a Chromium browser whose DevTools
//! endpoint is found and verified (the OS must report the window's process
//! as the port's owner, and the browser's own pid must equal the
//! window's), `graft` replaces the OS nodes inside the page's web area with
//! the page's own elements (source `.web`), read by one evaluate of a small
//! viewport walker in an isolated JavaScript world. Their handles carry bit
//! 63 (`isHandle`), so `perform` and `readValue` can route them here, where
//! actions become trusted CDP input events at the element: they never move
//! the user's pointer or take focus, so they are allowed in Ghost mode.
//!
//! Files: `sock.zig` (sockets and pipes), `ws.zig` (WebSocket and pipe
//! framing), `discover.zig` (finding the endpoint), `owner.zig` (which
//! process holds a loopback port), `cdp.zig` (sessions, isolated world,
//! input) and `walker.zig` (the page walker and node mapping).

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("../dom.zig");
const backend = @import("../backend.zig");
pub const sock = @import("sock.zig");
pub const ws = @import("ws.zig");
pub const discover = @import("discover.zig");
pub const cdp = @import("cdp.zig");
pub const walker = @import("walker.zig");
pub const owner = @import("owner.zig");

pub const Mode = enum { auto, off };

pub const Options = struct {
    mode: Mode = .auto,
    /// Vouy-managed user-data dirs, tried before the browser's own.
    profiles: []const []const u8 = &.{},
    /// Budget for connecting and reading, in milliseconds.
    deadline_ms: u32 = 600,
    /// Releases the OS handles of the page nodes the graft replaces
    /// (`Platform.releaseHandle`).
    release: ?*const fn (usize) void = null,
    /// Most page elements to add.
    max_nodes: usize = 300,
};

/// What `graft` did, for the snapshot reply's `"web"` object.
pub const Info = struct {
    /// The front window is a Chromium browser and a read was tried.
    ran: bool = false,
    /// Page elements added.
    nodes: usize = 0,
    ms: u64 = 0,
    /// Screen coordinates come from the OS web area (exact) or from the
    /// page's window metrics (estimated).
    exact: bool = false,
    /// Browser product (`Chrome/131.0...`), page URL and title. URL and
    /// title are untrusted page text. Valid until the next graft.
    browser: []const u8 = "",
    url: []const u8 = "",
    title: []const u8 = "",
    /// Why no page was read, when `ran` and `nodes == 0`.
    reason: []const u8 = "",
};

const gpa = std.heap.c_allocator;

/// Connected browsers, one per browser process.
var browsers: [4]?*cdp.Browser = @splat(null);
/// Browsers whose endpoint was missing or failed, retried after a pause.
var failed: [4]struct { pid: i64 = 0, until: i64 = 0 } = @splat(.{});
var gen_counter: u64 = 0;
/// The last grafted page: its read generation and coordinate mapping.
var last: struct { pid: i64 = 0, gen: u64 = 0, map: walker.Mapping = .{ .ox = 0, .oy = 0, .scale = 1, .exact = false }, vw: f64 = 0, vh: f64 = 0 } = .{};
var info_buf: struct { browser: [64]u8 = undefined, url: [512]u8 = undefined, title: [200]u8 = undefined } = .{};

/// True for a handle that `graft` made.
pub fn isHandle(h: usize) bool {
    return walker.isWebHandle(h);
}

/// Web handles hold nothing to release.
pub fn releaseHandle(_: usize) void {}

fn browserFor(pid: i64, app: []const u8, opts: Options, deadline: i64, reason: *[]const u8) ?*cdp.Browser {
    for (browsers) |b| if (b) |x| if (x.pid == pid) return x;
    const now = sock.nowMs();
    for (failed) |f| if (f.pid == pid and now < f.until) {
        reason.* = "Chrome is running without remote debugging; Glide can open pages in its own browser profile";
        return null;
    };
    var eps: [6]discover.Endpoint = undefined;
    const n = discover.findEndpoints(pid, app, opts.profiles, &eps);
    if (n == 0) {
        noteFailure(pid, now);
        reason.* = "Chrome is running without remote debugging; Glide can open pages in its own browser profile";
        return null;
    }
    // A stale file or another browser's endpoint fails fast (the port's
    // owner is checked before anything is sent); the next one is tried.
    var last_err: cdp.Error = error.Provenance;
    for (eps[0..n]) |ep| {
        const b = cdp.connect(gpa, ep, pid, deadline) catch |e| {
            last_err = e;
            if (e == error.Timeout) break;
            continue;
        };
        remember(b);
        return b;
    }
    noteFailure(pid, now);
    reason.* = switch (last_err) {
        error.Provenance => "the debugging endpoint belongs to another browser process",
        error.Timeout => "the browser did not answer in time",
        else => "could not connect to the browser's debugging endpoint",
    };
    return null;
}

fn noteFailure(pid: i64, now: i64) void {
    var slot = &failed[0];
    for (&failed) |*f| {
        if (f.pid == pid or f.until < slot.until) slot = f;
    }
    slot.* = .{ .pid = pid, .until = now + 3000 };
}

fn remember(b: *cdp.Browser) void {
    for (&browsers) |*s| if (s.* == null) {
        s.* = b;
        return;
    };
    browsers[0].?.close();
    browsers[0] = b;
}

fn forget(b: *cdp.Browser) void {
    for (&browsers) |*s| if (s.* == b) {
        s.* = null;
    };
    b.close();
}

/// Closes every browser connection (and stops browsers Vouy launched).
pub fn reset() void {
    for (&browsers) |*s| if (s.*) |b| {
        b.close();
        s.* = null;
    };
    failed = @splat(.{});
    last = .{};
}

/// Launches a Chromium browser with its own profile and pipe transport
/// (POSIX), and keeps it as a managed browser. Returns its pid.
pub fn launch(exe: []const u8, profile_dir: []const u8, args: []const []const u8) backend.Error!i64 {
    const b = cdp.launchPipe(gpa, exe, profile_dir, args, sock.nowMs() + 8000) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unsupported => error.Unsupported,
        else => error.ActionFailed,
    };
    remember(b);
    return b.pid;
}

/// True for the URLs Glide's own browser may open: http, https and
/// about:blank.
pub fn safePageUrl(url: []const u8) bool {
    const u = std.mem.trim(u8, url, " ");
    if (u.len == 0 or u.len > 4096 or std.mem.indexOfAny(u8, u, " \r\n\x00") != null) return false;
    if (std.ascii.eqlIgnoreCase(u, "about:blank")) return true;
    for ([_][]const u8{ "https://", "http://" }) |p| {
        if (u.len > p.len and std.ascii.eqlIgnoreCase(u[0..p.len], p)) return true;
    }
    return false;
}

/// The first Chromium browser installed in a usual place (POSIX).
pub fn findChromium(buf: []u8) ?[]const u8 {
    switch (builtin.os.tag) {
        .macos => {
            const apps = [_][]const u8{
                "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                "/Applications/Chromium.app/Contents/MacOS/Chromium",
                "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
                "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
            };
            for (apps) |a| {
                const z = std.fmt.bufPrintSentinel(buf, "{s}", .{a}, 0) catch continue;
                if (std.c.access(z, std.c.X_OK) == 0) return z;
            }
            return null;
        },
        .linux, .freebsd, .openbsd, .netbsd => {
            const cmds = [_][]const u8{ "google-chrome", "google-chrome-stable", "chromium", "chromium-browser", "microsoft-edge", "brave-browser", "vivaldi" };
            const path = if (std.c.getenv("PATH")) |p| std.mem.span(p) else "/usr/local/bin:/usr/bin:/bin";
            for (cmds) |cmd| {
                var it = std.mem.tokenizeScalar(u8, path, ':');
                while (it.next()) |dir| {
                    const z = std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, cmd }, 0) catch continue;
                    if (std.c.access(z, std.c.X_OK) == 0) return z;
                }
            }
            return null;
        },
        else => return null,
    }
}

/// Opens `url` in Glide's own browser: a new tab when a browser Vouy
/// launched is running, else a new browser (`exe`, or the first Chromium
/// found) with the profile in `profile_dir` and the pipe transport. Only
/// http, https and about:blank. Returns the browser's pid.
pub fn openPage(url: []const u8, exe: []const u8, profile_dir: []const u8) backend.Error!i64 {
    if (!safePageUrl(url)) return error.ActionFailed;
    for (browsers) |x| if (x) |b| if (b.child > 0) {
        var p: std.ArrayList(u8) = .empty;
        defer p.deinit(gpa);
        p.appendSlice(gpa, "{\"url\":") catch return error.OutOfMemory;
        cdp.jsonStr(gpa, &p, std.mem.trim(u8, url, " ")) catch return error.OutOfMemory;
        p.append(gpa, '}') catch return error.OutOfMemory;
        var r = b.call("Target.createTarget", p.items, null, sock.nowMs() + 2000) catch |e| return mapErr(b, e);
        r.deinit();
        return b.pid;
    };
    if (builtin.os.tag == .windows) return error.Unsupported;
    if (profile_dir.len == 0) return error.ActionFailed;
    var eb: [512]u8 = undefined;
    const path = if (exe.len > 0) exe else findChromium(&eb) orelse return error.Unsupported;
    return launch(path, profile_dir, &.{std.mem.trim(u8, url, " ")});
}

/// Removes every descendant of node `parent` in one compaction pass,
/// remapping the parent indices of later nodes and releasing the removed
/// nodes' handles.
pub fn dropDescendants(s: *dom.Snapshot, parent: u32, release: ?*const fn (usize) void) error{OutOfMemory}!void {
    const nodes = s.nodes.items;
    const a = s.allocator();
    const gone = try a.alloc(bool, nodes.len);
    const to = try a.alloc(u32, nodes.len);
    for (nodes, 0..) |*n, i| {
        gone[i] = false;
        if (i <= parent) continue;
        if (n.parent) |p| gone[i] = p == parent or (p < i and gone[p]);
    }
    var j: u32 = 0;
    for (nodes, 0..) |n, i| {
        if (gone[i]) {
            if (n.handle != 0) if (release) |r| r(n.handle);
            continue;
        }
        var m = n;
        if (m.parent) |p| m.parent = if (p < i) to[p] else null;
        to[i] = j;
        nodes[j] = m;
        j += 1;
    }
    s.nodes.shrinkRetainingCapacity(j);
}

/// The OS node that holds the page: the largest web area or document.
fn findWebArea(s: *const dom.Snapshot) ?u32 {
    var best: ?u32 = null;
    var area: i64 = 0;
    for (s.nodes.items, 0..) |*n, i| {
        if (n.role != .webarea and n.role != .document) continue;
        if (n.source != .os or n.bounds.isEmpty()) continue;
        const a2 = @as(i64, n.bounds.w) * n.bounds.h;
        if (a2 > area) {
            area = a2;
            best = @intCast(i);
        }
    }
    return best;
}

fn copyInfo(buf: []u8, s: []const u8) []const u8 {
    const t = dom.truncateUtf8(s, buf.len);
    @memcpy(buf[0..t.len], t);
    return buf[0..t.len];
}

/// Reads the front browser page into the snapshot under its web area.
/// Does nothing for windows that are not a Chromium browser, for masked
/// windows and for tiny reads. Never fails the capture: problems go to
/// `info.reason`.
pub fn graft(b: *dom.Builder, opts: Options, info: *Info) error{OutOfMemory}!void {
    const s = b.snap;
    if (opts.mode == .off or s.masked or s.pid <= 0) return;
    // Tiny reads (a front-window check) never touch the browser.
    if (b.max_nodes < 16) return;
    if (!discover.isChromium(s.pid, s.app)) return;
    info.ran = true;
    const t0 = sock.nowNs();
    defer info.ms = (sock.nowNs() -| t0 + 500_000) / 1_000_000;
    const deadline = sock.nowMs() + @max(50, opts.deadline_ms);
    const br = browserFor(s.pid, s.app, opts, deadline, &info.reason) orelse return;
    info.browser = copyInfo(&info_buf.browser, br.product());
    const t = br.pickTarget(s.window, deadline) catch |e| {
        info.reason = if (e == error.NoTarget) "no visible page matches the browser window" else "the browser connection failed";
        if (e != error.NoTarget and e != error.Cdp and e != error.Timeout) forget(br);
        return;
    };
    gen_counter += 1;
    const gen = gen_counter;
    var reply = br.walk(t, @min(opts.max_nodes, b.max_nodes), gen, deadline) catch |e| {
        info.reason = switch (e) {
            error.Timeout => "the page did not answer in time",
            error.Cdp, error.TooBig, error.BadReply => "the page could not be read",
            else => "the browser connection failed",
        };
        // A page whose reply cannot be read would fail the same way on
        // every capture; wait a little before trying it again.
        if (e == error.TooBig or e == error.BadReply) noteFailure(s.pid, sock.nowMs());
        if (e != error.Timeout and e != error.Cdp) forget(br);
        return;
    };
    defer reply.deinit();
    const value = cdp.field(reply.result(), "result") orelse return;
    const page = walker.parsePage(s.allocator(), cdp.field(value, "value") orelse return) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.BadPage => {
            info.reason = "the page could not be read";
            return;
        },
    };
    info.url = copyInfo(&info_buf.url, page.url);
    info.title = copyInfo(&info_buf.title, page.title);
    // The page went to the background between the pick and the walk.
    if (!page.visible) {
        info.reason = "no visible page matches the browser window";
        return;
    }
    var parent: u32 = 0;
    var area_rect: ?dom.Rect = null;
    if (findWebArea(s)) |wa| {
        area_rect = s.nodes.items[wa].bounds;
        try dropDescendants(s, wa, opts.release);
        parent = wa;
    } else if (s.nodes.items.len == 0) {
        parent = b.add(.{ .role = .webarea, .name = page.title }) catch return;
    } else {
        for (s.nodes.items, 0..) |*n, i| if (n.role == .window or n.role == .dialog) {
            parent = @intCast(i);
            break;
        };
    }
    const map = walker.mapping(&page, area_rect, builtin.os.tag == .macos);
    info.exact = map.exact;
    info.nodes = walker.append(b, &page, parent, map) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Full => 0,
    };
    last = .{ .pid = s.pid, .gen = gen, .map = map, .vw = page.vw, .vh = page.vh };
}

fn locate(gen: u64) ?struct { b: *cdp.Browser, t: *cdp.Target } {
    for (browsers) |x| if (x) |b| if (b.targetHolding(gen)) |t| return .{ .b = b, .t = t };
    return null;
}

/// Why the page refused the last `perform`, in Glide's own words (never
/// page text); empty when it did not refuse.
var refusal_text: []const u8 = "";

pub fn refusal() []const u8 {
    return refusal_text;
}

/// The walker's refusal codes, as sentences for the reply.
pub fn refusalFor(code: []const u8) []const u8 {
    const table = [_]struct { []const u8, []const u8 }{
        .{ "covered", "something else on the page covers the element" },
        .{ "hidden", "the element is not visible" },
        .{ "focus", "the field does not keep focus, so the text could land elsewhere" },
        .{ "option", "the list has no such option" },
    };
    for (table) |t| if (std.mem.eql(u8, t[0], code)) return t[1];
    return "";
}

fn mapErr(b: *cdp.Browser, e: cdp.Error) backend.Error {
    if (e == error.Cdp) refusal_text = refusalFor(b.lastError());
    return switch (e) {
        error.Stale, error.NoTarget => error.NotFound,
        error.Cdp, error.BadReply, error.Provenance => error.ActionFailed,
        error.OutOfMemory => error.OutOfMemory,
        else => blk: {
            if (e != error.Timeout) forget(b);
            break :blk error.ActionFailed;
        },
    };
}

/// Acts on a web element. A handle from a read the page no longer holds
/// (navigation, more than four reads ago) is `error.NotFound`.
pub fn perform(h: usize, action: backend.Action, value: []const u8) backend.Error!void {
    refusal_text = "";
    if (!isHandle(h)) return error.NotFound;
    const gen = walker.handleGen(h);
    const idx = walker.handleIndex(h);
    const at = locate(gen) orelse return error.NotFound;
    const b = at.b;
    const t = at.t;
    const deadline = sock.nowMs() + 1000;
    switch (action) {
        .press, .toggle, .select, .expand, .collapse, .show_menu => {
            var r = b.act(t, gen, idx, "point", "", deadline) catch |e| return mapErr(b, e);
            defer r.deinit();
            const v = cdp.field(cdp.field(r.result(), "result"), "value");
            // Tenths of a CSS pixel.
            const x = (cdp.fieldNum(v, "x") orelse return error.ActionFailed) / 10;
            const y = (cdp.fieldNum(v, "y") orelse return error.ActionFailed) / 10;
            b.click(t, x, y, if (action == .show_menu) "right" else "left", deadline) catch |e| return mapErr(b, e);
        },
        .focus => {
            var r = b.act(t, gen, idx, "focus", "", deadline) catch |e| return mapErr(b, e);
            r.deinit();
        },
        .scroll_into_view => {
            var r = b.act(t, gen, idx, "scroll", "", deadline) catch |e| return mapErr(b, e);
            r.deinit();
        },
        .set_value => {
            var r = b.act(t, gen, idx, "select_all", "", deadline) catch |e| return mapErr(b, e);
            const is_select = cdp.fieldNum(cdp.field(cdp.field(r.result(), "result"), "value"), "select") != null;
            r.deinit();
            if (is_select) {
                // No such option is `error.Cdp`, so ActionFailed.
                var o = b.act(t, gen, idx, "option", value, deadline) catch |e| return mapErr(b, e);
                o.deinit();
            } else if (value.len == 0) {
                b.key(t, "backspace", 0, deadline) catch |e| return mapErr(b, e);
            } else {
                b.insertText(t, value, deadline) catch |e| return mapErr(b, e);
            }
        },
    }
}

/// Re-reads a web element's value (text inputs, selects, editable text).
/// Never for password inputs.
pub fn readValue(h: usize, buf: []u8) ?[]const u8 {
    if (!isHandle(h)) return null;
    const gen = walker.handleGen(h);
    const at = locate(gen) orelse return null;
    var r = at.b.act(at.t, gen, walker.handleIndex(h), "value", "", sock.nowMs() + 500) catch return null;
    defer r.deinit();
    const v = cdp.field(cdp.field(r.result(), "result"), "value");
    const s = cdp.field(v, "v") orelse return null;
    if (s != .string) return null;
    const t = dom.truncateUtf8(s.string, buf.len);
    @memcpy(buf[0..t.len], t);
    return buf[0..t.len];
}

/// The last grafted page, when the snapshot's window is still it.
pub fn hasPage(pid: i64) bool {
    return last.gen != 0 and last.pid == pid and locate(last.gen) != null;
}

/// Ghost input to the last grafted page: keys and text go to the focused
/// element, pointer events to the page at the mapped point. Nothing moves
/// the user's pointer. `error.Unsupported` when there is no grafted page.
pub fn input(ev: backend.InputEvent) backend.Error!void {
    const at = locate(last.gen) orelse return error.Unsupported;
    const b = at.b;
    const t = at.t;
    const deadline = sock.nowMs() + 1000;
    const m = last.map;
    const css = struct {
        fn x(mm: walker.Mapping, v: i32) f64 {
            return (@as(f64, @floatFromInt(v)) - mm.ox) / mm.scale;
        }
        fn y(mm: walker.Mapping, v: i32) f64 {
            return (@as(f64, @floatFromInt(v)) - mm.oy) / mm.scale;
        }
    };
    const inside = struct {
        fn f(mm: walker.Mapping, x: i32, y: i32) bool {
            const cx = css.x(mm, x);
            const cy = css.y(mm, y);
            return cx >= 0 and cy >= 0 and cx < last.vw and cy < last.vh;
        }
    };
    switch (ev) {
        // Pointer input outside the page (the browser's own UI) is not ours.
        .click => |c| if (!inside.f(m, c.x, c.y)) return error.Unsupported,
        .scroll => |c| if (!inside.f(m, c.x, c.y)) return error.Unsupported,
        else => {},
    }
    switch (ev) {
        .text => |s| b.insertText(t, s, deadline) catch |e| return mapErr(b, e),
        .key => |k| {
            const mods: u8 = @as(u8, @intFromBool(k.mods.alt)) | @as(u8, @intFromBool(k.mods.ctrl)) << 1 |
                @as(u8, @intFromBool(k.mods.super)) << 2 | @as(u8, @intFromBool(k.mods.shift)) << 3;
            if (cdp.keyInfo(k.key) == null) return error.Unsupported;
            b.key(t, k.key, mods, deadline) catch |e| return mapErr(b, e);
        },
        .scroll => |s| b.wheel(t, css.x(m, s.x), css.y(m, s.y), @floatFromInt(-s.dx * -100), @floatFromInt(-s.dy * 100), deadline) catch |e| return mapErr(b, e),
        .click => |c| {
            if (c.count != 1) return error.Unsupported;
            b.click(t, css.x(m, c.x), css.y(m, c.y), switch (c.button) {
                .left => "left",
                .right => "right",
                .middle => "middle",
            }, deadline) catch |e| return mapErr(b, e);
        },
        .move, .drag => return error.Unsupported,
    }
}

// ---- tests ----

const testing = std.testing;

test {
    _ = sock;
    _ = ws;
    _ = discover;
    _ = cdp;
    _ = walker;
    _ = owner;
    // Compile every entry point on every target, live or not.
    _ = &graft;
    _ = &perform;
    _ = &readValue;
    _ = &input;
    _ = &launch;
    _ = &openPage;
    _ = &hasPage;
    _ = &ws.httpGet;
}

test "page refusals become fixed sentences, never page text" {
    try testing.expectEqualStrings("something else on the page covers the element", refusalFor("covered"));
    try testing.expectEqualStrings("", refusalFor("Uncaught TypeError: <page text>"));
    try testing.expectEqualStrings("", refusal());
}

test "page URLs Glide's browser may open" {
    try testing.expect(safePageUrl("https://example.com/a?b=1"));
    try testing.expect(safePageUrl("HTTP://localhost:8080"));
    try testing.expect(safePageUrl("about:blank"));
    try testing.expect(!safePageUrl("file:///etc/passwd"));
    try testing.expect(!safePageUrl("javascript:alert(1)"));
    try testing.expect(!safePageUrl("chrome://settings"));
    try testing.expect(!safePageUrl("https://"));
    try testing.expect(!safePageUrl("https://a b"));
}

test "dropDescendants keeps the browser UI and remaps parents" {
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 50 };
    const win = try b.add(.{ .role = .window, .name = "T" });
    const tabs = try b.add(.{ .role = .tablist, .parent = win, .depth = 1 });
    _ = try b.add(.{ .role = .tab, .name = "T", .parent = tabs, .depth = 2, .handle = 11 });
    const area = try b.add(.{ .role = .webarea, .parent = win, .depth = 1, .bounds = .{ .w = 10, .h = 10 } });
    const p = try b.add(.{ .role = .group, .parent = area, .depth = 2, .handle = 12 });
    _ = try b.add(.{ .role = .button, .name = "Old", .parent = p, .depth = 3, .handle = 13 });
    const bar = try b.add(.{ .role = .toolbar, .parent = win, .depth = 1 });
    _ = try b.add(.{ .role = .button, .name = "Back", .parent = bar, .depth = 2, .handle = 14 });
    const R = struct {
        var n: usize = 0;
        fn release(h: usize) void {
            n += h;
        }
    };
    try dropDescendants(&s, area, R.release);
    try testing.expectEqual(@as(usize, 25), R.n);
    try testing.expectEqual(@as(usize, 6), s.nodes.items.len);
    try testing.expectEqual(dom.Role.toolbar, s.nodes.items[4].role);
    try testing.expectEqual(@as(?u32, 0), s.nodes.items[4].parent);
    try testing.expectEqual(@as(?u32, 4), s.nodes.items[5].parent);
    try testing.expectEqual(@as(?u32, 3), findWebArea(&s));
}

/// Starts a browser with `--remote-debugging-port=0` (test helper).
fn spawnPort(exe: []const u8, udd: []const u8, url: []const u8) !std.c.pid_t {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var a: [1100]u8 = undefined;
    const udd_arg = try std.fmt.bufPrintSentinel(&a, "--user-data-dir={s}", .{udd}, 0);
    var ub: [4096]u8 = undefined;
    const url_z = try std.fmt.bufPrintSentinel(&ub, "{s}", .{url}, 0);
    var eb: [512]u8 = undefined;
    const exe_z = try std.fmt.bufPrintSentinel(&eb, "{s}", .{exe}, 0);
    var argv = [_:null]?[*:0]const u8{ exe_z, udd_arg, "--remote-debugging-port=0", "--no-first-run", "--no-default-browser-check", "--no-sandbox", "--disable-gpu", "--window-size=1000,700", "--window-position=0,0", url_z, null };
    const pid = std.c.fork();
    if (pid == 0) {
        const null_fd = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
        for (0..3) |fd| _ = std.c.dup2(null_fd, @intCast(fd));
        _ = std.c.execve(exe_z, &argv, std.c.environ);
        std.c._exit(127);
    }
    return pid;
}

fn findNode(s: *const dom.Snapshot, role: dom.Role, name: []const u8) ?*const dom.Node {
    for (s.nodes.items) |*n| if (n.source == .web and n.role == role and std.mem.indexOf(u8, n.name, name) != null) return n;
    return null;
}

const test_page = "data:text/html,<title>Glide Web Test</title><h1>Order</h1>" ++
    "<label>Title <input id=t value=Draft></label><label><input type=checkbox id=c> Remember</label>" ++
    "<select id=s aria-label=Size><option>One</option><option>Two</option></select>" ++
    "<button id=b onclick=\"document.getElementById('out').textContent='Clicked '+(++n)\">Export PDF</button>" ++
    "<output id=out>Idle</output><input type=password aria-label=Secret value=hunter2><script>var n=0</script>";

fn readPage(pid: i64, info: *Info, s: *dom.Snapshot) !void {
    return readPageTitled(pid, "Glide Web Test - Chromium", info, s);
}

fn readPageTitled(pid: i64, window: []const u8, info: *Info, s: *dom.Snapshot) !void {
    var b: dom.Builder = .{ .snap = s, .max_nodes = 400 };
    s.pid = pid;
    s.app = "chromium";
    s.window = window;
    _ = try b.add(.{ .role = .window, .name = s.window });
    info.* = .{};
    try graft(&b, .{ .deadline_ms = 2000 }, info);
}

fn waitForPage(pid: i64) !void {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const until = sock.nowMs() + 15000;
    while (sock.nowMs() < until) {
        var s = dom.Snapshot.init(testing.allocator);
        defer s.deinit();
        var info: Info = .{};
        try readPage(pid, &info, &s);
        if (findNode(&s, .button, "Export PDF") != null) return;
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 100_000_000 };
        _ = std.c.nanosleep(&ts, null);
    }
    return error.PageNeverLoaded;
}

fn liveExe() ?[]const u8 {
    if (builtin.os.tag != .linux) return null;
    const on = std.c.getenv("GLIDE_WEB_LIVE") orelse return null;
    if (on[0] != '1') return null;
    if (std.c.getenv("GLIDE_WEB_CHROME")) |p| return std.mem.span(p);
    return "/opt/pw-browsers/chromium-1243/chrome-linux64/chrome";
}

fn tmpDir(name: []const u8, buf: []u8) ![]const u8 {
    const base = if (std.c.getenv("GLIDE_WEB_TMP")) |p| std.mem.span(p) else "/tmp";
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ base, name });
}

test "live web: pipe launch, read, click, set value, toggle, select, stale" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const exe = liveExe() orelse return error.SkipZigTest;
    defer reset();
    var db: [512]u8 = undefined;
    const pid = try launch(exe, try tmpDir("glide-web-pipe", &db), &.{ "--no-sandbox", "--disable-gpu", "--window-size=1000,700", "--window-position=0,0", test_page });
    try waitForPage(pid);

    var reads: [5]u64 = undefined;
    for (&reads) |*r| {
        var s = dom.Snapshot.init(testing.allocator);
        defer s.deinit();
        var info: Info = .{};
        const t0 = sock.nowNs();
        try readPage(pid, &info, &s);
        r.* = sock.nowNs() - t0;
    }
    std.mem.sort(u64, &reads, {}, std.sort.asc(u64));
    // Let the new browser settle, then measure steady-state reads and presses.
    var ts: std.c.timespec = .{ .sec = 1, .nsec = 0 };
    _ = std.c.nanosleep(&ts, null);
    var reads20: [20]u64 = undefined;
    for (&reads20) |*r| {
        var sx = dom.Snapshot.init(testing.allocator);
        defer sx.deinit();
        var ix: Info = .{};
        const t = sock.nowNs();
        try readPage(pid, &ix, &sx);
        r.* = sock.nowNs() - t;
    }
    std.mem.sort(u64, &reads20, {}, std.sort.asc(u64));
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var info: Info = .{};
    try readPage(pid, &info, &s);
    try testing.expect(info.nodes >= 6);
    try testing.expect(std.mem.startsWith(u8, info.url, "data:text/html"));
    try testing.expectEqualStrings("Glide Web Test", info.title);
    const btn = findNode(&s, .button, "Export PDF").?;
    const out = findNode(&s, .text, "Idle").?;
    _ = out;
    const box = findNode(&s, .textbox, "Title").?;
    try testing.expectEqualStrings("Draft", box.value);
    const secret = findNode(&s, .textbox, "Secret").?;
    try testing.expect(secret.states.password);
    try testing.expectEqualStrings("", secret.value);
    try testing.expect(!btn.bounds.isEmpty());

    var presses: [9]u64 = undefined;
    var t0: u64 = 0;
    for (&presses) |*pr| {
        t0 = sock.nowNs();
        try perform(btn.handle, .press, "");
        pr.* = sock.nowNs() - t0;
    }
    std.mem.sort(u64, &presses, {}, std.sort.asc(u64));
    const press_ns = presses[4];
    t0 = sock.nowNs();
    try perform(box.handle, .set_value, "Hello web");
    const set_ns = sock.nowNs() - t0;
    var vb: [64]u8 = undefined;
    try testing.expectEqualStrings("Hello web", readValue(box.handle, &vb).?);
    try testing.expect(readValue(secret.handle, &vb) == null);
    try perform(findNode(&s, .checkbox, "Remember").?.handle, .toggle, "");
    try perform(findNode(&s, .combobox, "Size").?.handle, .set_value, "Two");
    try testing.expectError(error.ActionFailed, perform(findNode(&s, .combobox, "Size").?.handle, .set_value, "Nine"));

    var s2 = dom.Snapshot.init(testing.allocator);
    defer s2.deinit();
    try readPage(pid, &info, &s2);
    try testing.expect(findNode(&s2, .text, "Clicked 9") != null);
    try testing.expect(findNode(&s2, .checkbox, "Remember").?.states.checked);
    try testing.expectEqualStrings("Two", findNode(&s2, .combobox, "Size").?.value);
    try testing.expectEqualStrings("Hello web", findNode(&s2, .textbox, "Title").?.value);

    // Ghost keys to the focused field, then Enter does nothing harmful.
    try perform(findNode(&s2, .textbox, "Title").?.handle, .focus, "");
    try input(.{ .key = .{ .key = "end" } });
    try input(.{ .text = "!" });
    try testing.expectEqualStrings("Hello web!", readValue(findNode(&s2, .textbox, "Title").?.handle, &vb).?);

    // A bigger page: 400 rows of text, a link and a button each (about 1,200
    // interactive elements, a viewport's worth read).
    {
        const at = locate(last.gen).?;
        const grow = "{\"expression\":\"for(let i=0;i<400;i++){const d=document.createElement('div');d.innerHTML=`<span>Row ${i}</span> <a href='#r${i}'>Open ${i}</a> <button>Delete ${i}</button> <p>Some text for row ${i}.</p>`;document.body.appendChild(d)}\"}";
        var r = try at.b.call("Runtime.evaluate", grow, at.t, sock.nowMs() + 2000);
        r.deinit();
        var big: [11]u64 = undefined;
        var big_nodes: usize = 0;
        for (&big) |*x| {
            var sx = dom.Snapshot.init(testing.allocator);
            defer sx.deinit();
            var ix: Info = .{};
            const t = sock.nowNs();
            try readPage(pid, &ix, &sx);
            x.* = sock.nowNs() - t;
            big_nodes = ix.nodes;
        }
        std.mem.sort(u64, &big, {}, std.sort.asc(u64));
        std.debug.print("\n[web live pipe] 1,600-element page: read median {d:.2} ms (min {d:.2}, max {d:.2}), {d} nodes in the viewport\n", .{
            @as(f64, @floatFromInt(big[5])) / 1e6, @as(f64, @floatFromInt(big[0])) / 1e6, @as(f64, @floatFromInt(big[10])) / 1e6, big_nodes,
        });
    }

    // Four more reads push the first read's generation out.
    for (0..4) |_| {
        var s3 = dom.Snapshot.init(testing.allocator);
        defer s3.deinit();
        try readPage(pid, &info, &s3);
    }
    try testing.expectError(error.NotFound, perform(btn.handle, .press, ""));

    // A second page in the managed browser opens as a new tab.
    try testing.expectEqual(pid, try openPage("about:blank", "", ""));
    try testing.expectError(error.ActionFailed, openPage("file:///etc/passwd", "", ""));
    {
        const at = locate(last.gen).?;
        var r = try at.b.call("Target.getTargets", "", null, sock.nowMs() + 2000);
        defer r.deinit();
        var pages: usize = 0;
        for (cdp.field(r.result(), "targetInfos").?.array.items) |ti| pages += @intFromBool(std.mem.eql(u8, cdp.fieldStr(ti, "type"), "page"));
        try testing.expectEqual(@as(usize, 2), pages);
    }

    std.debug.print("\n[web live pipe] first 5 reads median {d:.2} ms; steady reads median {d:.2} ms (min {d:.2}, p90 {d:.2}), {d} nodes; press median {d:.2} ms (min {d:.2}, max {d:.2}); set_value {d:.2} ms; {s}\n", .{
        @as(f64, @floatFromInt(reads[2])) / 1e6,   @as(f64, @floatFromInt(reads20[10])) / 1e6,
        @as(f64, @floatFromInt(reads20[0])) / 1e6, @as(f64, @floatFromInt(reads20[18])) / 1e6,
        info.nodes,                                @as(f64, @floatFromInt(press_ns)) / 1e6,
        @as(f64, @floatFromInt(presses[0])) / 1e6, @as(f64, @floatFromInt(presses[8])) / 1e6,
        @as(f64, @floatFromInt(set_ns)) / 1e6,     info.browser,
    });
}

/// A page that tries to break or mislead the bridge: text the JSON parser
/// would refuse, a 17 MB role, a covered button, a see-through decoy,
/// secret fields and a field that throws focus away.
const hostile_page = "data:text/html,<title>Glide Hostile Test</title>" ++
    "<button id=lone>Lone</button> <button id=emoji>Emoji</button> " ++
    "<span style='position:relative;display:inline-block'><button style='width:200px;height:40px' onclick=\"hit('covered')\">Covered</button>" ++
    "<i style='position:absolute;left:0;top:0;right:0;bottom:0;background:white'></i></span> " ++
    "<span style='position:relative;display:inline-block'><button style='width:200px;height:40px' onclick=\"hit('part')\">Partly covered</button>" ++
    "<i style='position:absolute;left:80px;top:0;width:40px;height:40px;background:red'></i></span> " ++
    "<button style='opacity:0' onclick=\"hit('decoy')\">Decoy</button> " ++
    "<label><input type=checkbox id=fancy aria-label=Fancy style='opacity:0'>Fancy box</label> " ++
    "<input aria-label=PIN style='-webkit-text-security:disc' value=1234> " ++
    "<input aria-label=Code autocomplete=one-time-code value=987654> " ++
    "<input aria-label=Blurry value=keep onfocus='this.blur()'> " ++
    "<div id=big>Big</div><output>none</output>" ++
    "<script>function hit(w){document.querySelector('output').textContent='hit '+w}" ++
    "document.getElementById('lone').setAttribute('aria-label','A\\uD800B');" ++
    "document.getElementById('emoji').setAttribute('aria-label','x'+'\\uD83D\\uDE00'.repeat(100));" ++
    "const g=document.getElementById('big');g.setAttribute('role','r'.repeat(17000000));g.setAttribute('aria-valuenow','9'.repeat(17000000))</script>";

test "live web: a hostile page cannot break the read or steer a press" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const exe = liveExe() orelse return error.SkipZigTest;
    defer reset();
    var db: [512]u8 = undefined;
    const pid = try launch(exe, try tmpDir("glide-web-hostile", &db), &.{ "--no-sandbox", "--disable-gpu", "--window-size=1000,700", "--window-position=0,0", hostile_page });
    const title = "Glide Hostile Test - Chromium";
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var info: Info = .{};
    const until = sock.nowMs() + 15000;
    while (true) {
        s.deinit();
        s = dom.Snapshot.init(testing.allocator);
        try readPageTitled(pid, title, &info, &s);
        if (findNode(&s, .button, "Partly covered") != null) break;
        if (sock.nowMs() > until) {
            std.debug.print("\n[web live hostile] no page: {s}\n", .{info.reason});
            return error.PageNeverLoaded;
        }
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 100_000_000 };
        _ = std.c.nanosleep(&ts, null);
    }
    // A lone surrogate and an emoji cut in half arrive as U+FFFD; the read
    // did not fail.
    try testing.expect(findNode(&s, .button, "A\u{FFFD}B") != null);
    const emoji = findNode(&s, .button, "x\u{1F600}").?;
    try testing.expect(std.unicode.utf8ValidateSlice(emoji.name));
    // The 17 MB role and value come back cut to 40 characters.
    var big: ?*const dom.Node = null;
    for (s.nodes.items) |*n| if (n.source == .web and std.mem.startsWith(u8, n.raw_role, "rrrr")) {
        big = n;
    };
    try testing.expectEqual(@as(usize, 40), big.?.raw_role.len);
    try testing.expectEqual(@as(usize, 40), big.?.value.len);
    // Secret fields: no value in the read, and none on request.
    var vb: [64]u8 = undefined;
    for ([_][]const u8{ "PIN", "Code" }) |name| {
        const f = findNode(&s, .textbox, name).?;
        try testing.expect(f.states.password);
        try testing.expectEqualStrings("", f.value);
        try testing.expect(readValue(f.handle, &vb) == null);
    }
    // A press that would land on a cover, or on something see-through, is
    // refused; a partly covered button is pressed where it shows.
    try testing.expectError(error.ActionFailed, perform(findNode(&s, .button, "Covered").?.handle, .press, ""));
    try testing.expectEqualStrings(refusalFor("covered"), refusal());
    try testing.expectError(error.ActionFailed, perform(findNode(&s, .button, "Decoy").?.handle, .press, ""));
    try testing.expectEqualStrings(refusalFor("hidden"), refusal());
    try perform(findNode(&s, .button, "Partly covered").?.handle, .press, "");
    // A see-through checkbox is pressed through its visible label.
    try perform(findNode(&s, .checkbox, "Fancy").?.handle, .toggle, "");
    // A field that throws focus away takes no text (it would go elsewhere).
    const blurry = findNode(&s, .textbox, "Blurry").?;
    try testing.expectError(error.ActionFailed, perform(blurry.handle, .set_value, "typed"));
    try testing.expectEqualStrings(refusalFor("focus"), refusal());
    try testing.expectEqualStrings("keep", readValue(blurry.handle, &vb).?);

    var s2 = dom.Snapshot.init(testing.allocator);
    defer s2.deinit();
    try readPageTitled(pid, title, &info, &s2);
    try testing.expect(findNode(&s2, .text, "hit part") != null);
    try testing.expect(findNode(&s2, .checkbox, "Fancy").?.states.checked);

    // The walker's names are not the old fixed ones, in its world or the
    // page's.
    const at = locate(last.gen).?;
    const dl = sock.nowMs() + 2000;
    var r = try at.b.run(at.t, "typeof window.__vouyWalk+','+typeof window.__vouyAct+','+typeof window.__vouyM", dl);
    defer r.deinit();
    try testing.expectEqualStrings("undefined,undefined,undefined", cdp.fieldStr(cdp.field(r.result(), "result"), "value"));
    var m = try at.b.call("Runtime.evaluate", "{\"expression\":\"String(Object.keys(window).filter(k=>k.indexOf('__vouy')==0).length)\",\"returnByValue\":true}", at.t, dl);
    defer m.deinit();
    try testing.expectEqualStrings("0", cdp.fieldStr(cdp.field(m.result(), "result"), "value"));
    std.debug.print("\n[web live hostile] read {d} nodes; covered and see-through presses refused; secret fields hidden\n", .{info.nodes});
}

test "live web: discovery through DevToolsActivePort and provenance" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const exe = liveExe() orelse return error.SkipZigTest;
    defer reset();
    var db: [512]u8 = undefined;
    const udd = try tmpDir("glide-web-port", &db);
    const pid = try spawnPort(exe, udd, test_page);
    defer {
        _ = std.c.kill(pid, .TERM);
        var st: c_int = 0;
        _ = std.c.waitpid(pid, &st, 0);
    }
    // Wait for the browser to write its port file.
    const until = sock.nowMs() + 15000;
    var ep: ?discover.Endpoint = null;
    while (sock.nowMs() < until) : ({
        var ts: std.c.timespec = .{ .sec = 0, .nsec = 50_000_000 };
        _ = std.c.nanosleep(&ts, null);
    }) {
        ep = discover.findEndpoint(pid, &.{});
        if (ep != null) break;
    }
    try testing.expect(ep != null);
    // The wrong pid is refused.
    try testing.expectError(error.Provenance, cdp.connect(gpa, ep.?, pid + 100000, sock.nowMs() + 3000));
    failed = @splat(.{});
    const t0 = sock.nowNs();
    try waitForPage(pid);
    const first_ns = sock.nowNs() - t0;
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var info: Info = .{};
    const t1 = sock.nowNs();
    try readPage(pid, &info, &s);
    const read_ns = sock.nowNs() - t1;
    const btn = findNode(&s, .button, "Export PDF").?;
    const t2 = sock.nowNs();
    try perform(btn.handle, .press, "");
    const press_ns = sock.nowNs() - t2;
    var s2 = dom.Snapshot.init(testing.allocator);
    defer s2.deinit();
    try readPage(pid, &info, &s2);
    try testing.expect(findNode(&s2, .text, "Clicked 1") != null);
    std.debug.print("\n[web live port] first read incl. connect+verify {d:.2} ms; read {d:.2} ms, {d} nodes; press {d:.2} ms; estimated mapping: button at {d},{d}\n", .{
        @as(f64, @floatFromInt(first_ns)) / 1e6, @as(f64, @floatFromInt(read_ns)) / 1e6, info.nodes,
        @as(f64, @floatFromInt(press_ns)) / 1e6, btn.bounds.centerX(),                   btn.bounds.centerY(),
    });
}
