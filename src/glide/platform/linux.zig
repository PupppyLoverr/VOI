//! Linux backend: AT-SPI 2 for the tree and element actions, XTest for
//! synthetic input on X11. Every library is opened with `std.DynLib` on first
//! use (`linux_atspi.zig`, `linux_x11.zig`, `linux_dbus.zig`), so a desktop
//! without them degrades to `Unsupported` and the app falls back to its older
//! path.
//!
//! A capture reads the app's whole cache with one D-Bus call, then asks for
//! extents, action names and values in pipelined bursts (`linux_dbus.zig`);
//! libatspi's one-call-per-property path is the fallback.
//!
//! Handles stored in nodes are `AtspiAccessible*` with one reference each;
//! `releaseHandle` drops it.

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("../backend.zig");
const dom = @import("../dom.zig");
const at = @import("linux_atspi.zig");
const x11 = @import("linux_x11.zig");
const launch = @import("linux_launch.zig");
const dbus = @import("linux_dbus.zig");

pub const name = "atspi+xtest";

/// The tag macOS and Windows put on every injected event ("VOUY"). XTest
/// events carry no user data and reach clients as real input, so on X11
/// Vouy's own events cannot be told from the user's.
pub const input_tag: u32 = 0x564F5559;

/// Wall-clock budget of one capture when the request names none.
var default_deadline_ms: u64 = 250;

const Acc = at.Acc;
const Fns = at.Fns;
const S = at.State;

var bus: enum { untried, ok, missing } = .untried;
var desktop: ?*Acc = null;
/// The window of the last focused-app capture, checked first next time.
var last: ?Target = null;
/// Read trees with one GetItems call per capture when the app supports it.
/// The live test turns it off to compare against the per-element walk.
var use_bulk = true;

/// libatspi with a connection to the accessibility bus, set up once.
/// libatspi cannot retry a failed `atspi_init`, so neither does this.
fn atspi() backend.Error!*const Fns {
    const f = at.load() orelse return error.Unsupported;
    switch (bus) {
        .ok => return f,
        .missing => return error.PermissionDenied,
        .untried => {},
    }
    bus = .missing;
    // 0: connected; 1: already initialised elsewhere in this process; 2: no bus.
    if (f.atspi_init() > 1) return error.PermissionDenied;
    // Keep the 800 ms call timeout but drop the 15 s one libatspi uses for
    // an app it met less than 15 s ago. It counts from when this process
    // first saw the app, so every app is "new" on the first capture, and a
    // hung one would stall that capture for 15 s.
    if (f.atspi_set_timeout) |set| set(800, -1);
    desktop = f.atspi_get_desktop(0) orelse return error.PermissionDenied;
    bus = .ok;
    return f;
}

fn has(ss: *at.StateSet, f: *const Fns, state: c_int) bool {
    return f.atspi_state_set_contains(ss, state) != 0;
}

fn childCount(f: *const Fns, obj: *Acc) c_int {
    var err: at.Err = null;
    const n = f.atspi_accessible_get_child_count(obj, &err);
    return if (f.failed(&err)) 0 else n;
}

fn child(f: *const Fns, obj: *Acc, i: c_int) ?*Acc {
    var err: at.Err = null;
    const c = f.atspi_accessible_get_child_at_index(obj, i, &err);
    _ = f.failed(&err);
    return c;
}

fn roleOf(f: *const Fns, obj: *Acc) ?at.Role {
    var err: at.Err = null;
    const r = f.atspi_accessible_get_role(obj, &err);
    return if (f.failed(&err)) null else at.Role.of(r);
}

/// Screen-coordinate extents, or an empty rect without a Component
/// interface. Not checking the interface first saves a round trip per
/// element: on a non-component the call itself fails.
fn extents(f: *const Fns, obj: *Acc) dom.Rect {
    var err: at.Err = null;
    const r = f.atspi_component_get_extents(obj, at.coord_screen, &err);
    defer if (r) |p| f.g_free(p);
    if (f.failed(&err)) return .{};
    const e = r orelse return .{};
    return .{ .x = e.x, .y = e.y, .w = e.width, .h = e.height };
}

const intersects = dbus.intersects;

/// The part of `clip` inside `r`, or `clip` when `r` is empty or outside it.
fn narrow(clip: dom.Rect, r: dom.Rect) dom.Rect {
    if (r.isEmpty() or !intersects(r, clip)) return clip;
    if (clip.isEmpty()) return r;
    const x0 = @max(@as(i64, r.x), clip.x);
    const y0 = @max(@as(i64, r.y), clip.y);
    const x1 = @min(@as(i64, r.x) + r.w, @as(i64, clip.x) + clip.w);
    const y1 = @min(@as(i64, r.y) + r.h, @as(i64, clip.y) + clip.h);
    return .{ .x = @intCast(x0), .y = @intCast(y0), .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
}

/// Points down the left edge of `clip`, where a list's rows start.
fn probes(clip: dom.Rect) [8][2]i32 {
    var out: [8][2]i32 = undefined;
    const x = @as(i64, clip.x) + @min(8, @divTrunc(@max(clip.w, 0), 2));
    for (&out, 0..) |*p, k| {
        const y = @as(i64, clip.y) + @divTrunc(@as(i64, @max(clip.h, 0)) * @as(i64, @intCast(k)), out.len);
        p.* = .{ clamp32(x), clamp32(y) };
    }
    return out;
}

fn clamp32(v: i64) i32 {
    return @intCast(std.math.clamp(v, std.math.minInt(i32), std.math.maxInt(i32)));
}

pub fn probe() backend.Probe {
    var p: backend.Probe = .{};
    if (atspi()) |f| {
        if (childCount(f, desktop.?) > 0) {
            p.tree = true;
            p.actions = true;
        } else p.reason = "no apps on the AT-SPI bus: enable accessibility";
    } else |e| p.reason = if (e == error.Unsupported)
        "libatspi.so.0 not found: install at-spi2-core"
    else
        "no AT-SPI bus: enable accessibility";
    if (x11.connect()) |_| {
        p.input = true;
    } else |_| if (p.reason.len == 0) {
        p.reason = x11.unavailableReason();
    }
    return p;
}

/// An application and one of its top-level windows, each with a reference.
const Target = struct {
    app: *Acc,
    window: *Acc,

    fn release(t: Target, f: *const Fns) void {
        f.unref(t.app);
        f.unref(t.window);
    }
};

/// The window state of one top-level child.
const Top = enum { hidden, shown, active };

fn topState(f: *const Fns, win: *Acc) Top {
    const ss = f.atspi_accessible_get_state_set(win) orelse return .hidden;
    defer f.unref(ss);
    if (!has(ss, f, S.showing) or !has(ss, f, S.visible) or has(ss, f, S.defunct)) return .hidden;
    return if (has(ss, f, S.active)) .active else .shown;
}

const Front = struct { win: *Acc, active: bool };

/// The app's active window, else its first shown frame or dialog, else its
/// first shown top-level. With `only_active`, inactive windows are ignored.
fn frontWindow(f: *const Fns, app: *Acc, only_active: bool) ?Front {
    var best: ?*Acc = null;
    var best_rank: u8 = 0;
    const n = childCount(f, app);
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const w = child(f, app, i) orelse continue;
        const rank: u8 = switch (topState(f, w)) {
            .hidden => 0,
            .active => 3,
            .shown => if (only_active) 0 else switch (roleOf(f, w) orelse .window) {
                .frame, .dialog, .alert, .file_chooser => 2,
                else => 1,
            },
        };
        if (rank > best_rank) {
            if (best) |b| f.unref(b);
            best = w;
            best_rank = rank;
            if (rank == 3) break;
        } else f.unref(w);
    }
    return .{ .win = best orelse return null, .active = best_rank == 3 };
}

fn nameMatches(f: *const Fns, obj: *Acc, want: []const u8) bool {
    var err: at.Err = null;
    var own: at.Owned = .{};
    defer own.free(f);
    const n = f.take(&own, f.atspi_accessible_get_name(obj, &err), &err);
    return std.ascii.findIgnoreCase(n, want) != null;
}

/// The first shown top-level of `app` whose title contains `want`.
fn titledWindow(f: *const Fns, app: *Acc, want: []const u8) ?*Acc {
    const n = childCount(f, app);
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const w = child(f, app, i) orelse continue;
        if (topState(f, w) != .hidden and nameMatches(f, w, want)) return w;
        f.unref(w);
    }
    return null;
}

/// Finds the window to read: the app named by `want` (app name first, then
/// window title), else the active window, else the newest app's shown frame.
/// Apps are scanned newest first.
fn findTarget(f: *const Fns, want: []const u8) backend.Error!Target {
    const desk = desktop.?;
    const n = childCount(f, desk);
    if (n <= 0) return error.PermissionDenied;
    if (want.len > 0) {
        var skipped = false;
        for (0..2) |pass| {
            var i = n;
            while (i > 0) {
                i -= 1;
                const app = child(f, desk, i) orelse continue;
                const pid = pidOf(f, app);
                const t0 = nowNs();
                if (stalls.skips(pid, t0)) {
                    skipped = true;
                    f.unref(app);
                    continue;
                }
                const win = if (pass == 1)
                    titledWindow(f, app, want)
                else if (nameMatches(f, app, want))
                    if (frontWindow(f, app, false)) |fw| fw.win else null
                else
                    null;
                stalls.note(pid, t0, nowNs(), win != null);
                if (win) |w| return .{ .app = app, .window = w };
                f.unref(app);
            }
        }
        // The app asked for may be the one that is not answering.
        return if (skipped) error.ActionFailed else error.NotFound;
    }
    if (last) |t| {
        const t0 = nowNs();
        if (topState(f, t.window) == .active) {
            _ = f.g_object_ref(t.app);
            _ = f.g_object_ref(t.window);
            return t;
        }
        stalls.note(pidOf(f, t.app), t0, nowNs(), false);
    }
    var fallback: ?Target = null;
    var i = n;
    while (i > 0) {
        i -= 1;
        const app = child(f, desk, i) orelse continue;
        // Vouy itself registers on AT-SPI (accesskit); it is never the target.
        const pid = pidOf(f, app);
        const t0 = nowNs();
        if ((pid > 0 and pid == std.c.getpid()) or stalls.skips(pid, t0)) {
            f.unref(app);
            continue;
        }
        const scanned = frontWindow(f, app, fallback != null);
        stalls.note(pid, t0, nowNs(), scanned != null);
        const fw = scanned orelse {
            f.unref(app);
            continue;
        };
        const t: Target = .{ .app = app, .window = fw.win };
        if (fw.active) {
            if (fallback) |fb| fb.release(f);
            return remember(f, t);
        }
        if (fallback == null) fallback = t else t.release(f);
    }
    const fb = fallback orelse return error.NotFound;
    if (!fallbackIsFocused(x11.activeWindow(), pidOf(f, fb.app))) {
        fb.release(f);
        return error.NotFound;
    }
    return remember(f, fb);
}

fn pidOf(f: *const Fns, app: *Acc) i32 {
    var err: at.Err = null;
    const pid = f.atspi_accessible_get_process_id(app, &err);
    if (f.failed(&err)) return 0;
    return @bitCast(pid);
}

/// Apps that timed out while the engine scanned for the target. Each is
/// skipped for `skip_ns`, so one hung app costs a 0.8 s timeout every few
/// seconds instead of on every capture. Keyed by pid: asking the bus for an
/// app's pid does not call the app.
const Stalls = struct {
    list: [8]struct { pid: i32 = 0, until: u64 = 0 } = @splat(.{}),

    /// A scan of one app this slow hit at least one 0.8 s call timeout.
    const slow_ns: u64 = 700 * std.time.ns_per_ms;
    const skip_ns: u64 = 5 * std.time.ns_per_s;

    fn skips(st: *const Stalls, pid: i32, now: u64) bool {
        if (pid <= 0) return false;
        for (st.list) |e| if (e.pid == pid and now < e.until) return true;
        return false;
    }

    /// An app that answered (`found`) is not hung, only slow, as on its
    /// first AT-SPI calls after launch: skipping it would fail the next
    /// captures of an app that works.
    fn note(st: *Stalls, pid: i32, start: u64, now: u64, found: bool) void {
        if (found or pid <= 0 or now -| start < slow_ns) return;
        var slot = &st.list[0];
        for (&st.list) |*e| {
            if (e.pid == pid) {
                slot = e;
                break;
            }
            if (e.until < slot.until) slot = e;
        }
        slot.* = .{ .pid = pid, .until = now +| skip_ns };
    }
};
var stalls: Stalls = .{};

/// Whether the newest app's shown window may stand in for the focused one
/// when no AT-SPI window is ACTIVE. The focused window is often not on
/// AT-SPI (a terminal, a game) or its app stopped answering; reading another
/// app then would let tier 1 and synthetic clicks act in a window the user
/// is not looking at. So the window manager's focused window must be the
/// same app's, or unknown (no EWMH window manager, a Wayland session).
fn fallbackIsFocused(active: x11.Active, app_pid: i32) bool {
    return switch (active) {
        .unknown => true,
        .no_pid => false,
        .pid => |p| app_pid > 0 and p == app_pid,
    };
}

/// Caches the focused-app target so the next capture checks it first.
fn remember(f: *const Fns, t: Target) Target {
    if (last) |l| l.release(f);
    _ = f.g_object_ref(t.app);
    _ = f.g_object_ref(t.window);
    last = t;
    return t;
}

/// The capture's wall-clock budget: `deadline_ms` when the request has one.
fn deadlineMs(opts: backend.CaptureOptions) u64 {
    if (@hasField(backend.CaptureOptions, "deadline_ms")) {
        const v = opts.deadline_ms;
        const n: u64 = if (@typeInfo(@TypeOf(v)) == .optional) v orelse 0 else v;
        if (n > 0) return n;
    }
    return default_deadline_ms;
}

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) *% std.time.ns_per_s +% @as(u64, @intCast(ts.nsec));
}

pub fn capture(b: *dom.Builder, opts: backend.CaptureOptions) backend.Error!void {
    const f = try atspi();
    const t = try findTarget(f, opts.app);
    defer t.release(f);
    // The walk's budget starts once the target is found: a hung app met
    // while scanning for it must not leave the walk no time at all.
    const deadline = nowNs() +| deadlineMs(opts) *| std.time.ns_per_ms;
    const s = b.snap;
    const a = s.allocator();
    var own: at.Owned = .{};
    defer own.free(f);
    var err: at.Err = null;
    s.app = try a.dupe(u8, f.take(&own, f.atspi_accessible_get_name(t.app, &err), &err));
    s.window = try a.dupe(u8, f.take(&own, f.atspi_accessible_get_name(t.window, &err), &err));
    s.pid = f.atspi_accessible_get_process_id(t.app, &err);
    _ = f.failed(&err);
    s.backend = name;
    // The registry's desktop size is a placeholder on some systems; X knows.
    s.screen = x11.screenSize() orelse extents(f, desktop.?);

    var w: Walker = .{ .f = f, .b = b, .opts = opts, .clip = extents(f, t.window), .budget = opts.max_nodes *| 4 +| 64, .deadline = deadline };
    defer w.mark();
    if (!intersects(w.clip, s.screen)) w.clip = s.screen;
    if (builtin.is_test) if (test_before_items) |hook| hook();
    var bulk = w.startBulk(t.app);
    defer if (bulk) |*items| items.deinit();
    if (bulk) |*items| {
        if (builtin.is_test) if (test_after_items) |hook| hook();
        w.items = items;
        w.prefetch(t.app, t.window);
    }
    w.walk(t.app, t.window) catch |e| switch (e) {
        error.Full => {},
        error.OutOfMemory => return error.OutOfMemory,
        // The engine releases the handles of the nodes added so far.
        error.Stalled => return error.ActionFailed,
    };
}

/// Called between GetItems and the prefetch; the live test stops the app here.
var test_after_items: ?*const fn () void = null;
/// Called after the target is found, before GetItems.
var test_before_items: ?*const fn () void = null;

/// What the walker knows about an element before describing it: read from
/// the bulk cache when the app has one, else asked call by call.
const Props = struct {
    /// AT-SPI states as a bit set (state n is bit n).
    states: u64,
    role: at.Role,
    ifaces: dbus.Ifaces,
    item: ?*const dbus.Item,

    fn has(p: Props, state: u6) bool {
        return p.states & (@as(u64, 1) << state) != 0;
    }

    fn of(f: *const Fns, obj: *Acc, item: ?*const dbus.Item) ?Props {
        if (item) |it| return .{ .states = it.states, .role = .of(it.role), .ifaces = it.ifaces, .item = it };
        const ss = f.atspi_accessible_get_state_set(obj) orelse return null;
        defer f.unref(ss);
        var states: u64 = 0;
        for (0..64) |i| if (f.atspi_state_set_contains(ss, @intCast(i)) != 0) {
            states |= @as(u64, 1) << @intCast(i);
        };
        return .{
            .states = states,
            .role = roleOf(f, obj) orelse return null,
            .ifaces = .{
                .action = f.has(f.atspi_accessible_get_action_iface, obj),
                .component = f.has(f.atspi_accessible_get_component_iface, obj),
                .text = f.has(f.atspi_accessible_get_text_iface, obj),
                .editable_text = f.has(f.atspi_accessible_get_editable_text_iface, obj),
                .value = f.has(f.atspi_accessible_get_value_iface, obj),
            },
            .item = null,
        };
    }
};

const Walker = struct {
    f: *const Fns,
    b: *dom.Builder,
    opts: backend.CaptureOptions,
    clip: dom.Rect,
    /// Objects left to visit, kept or not, so huge lists stay bounded.
    budget: usize,
    /// Monotonic time (ns) at which the walk stops, and whether it did.
    deadline: u64,
    cut: bool = false,
    /// The app's GetItems reply, when it answered, and its connection.
    items: ?*dbus.Items = null,
    conn: *anyopaque = undefined,
    bus_name: [*:0]const u8 = "",
    num: [32]u8 = undefined,

    const Error = error{ OutOfMemory, Full, Stalled };

    /// The window as the first root, as on the other platforms, then the
    /// app's shown menus, combo lists and popovers (separate top-levels),
    /// each as its own root.
    fn walk(w: *Walker, app: *Acc, window: *Acc) Error!void {
        try w.live();
        _ = w.f.g_object_ref(window);
        const before = w.b.snap.nodes.items.len;
        try w.visit(window, w.item(window), null, 0);
        // A window that did not answer is not an empty window.
        if (w.b.snap.nodes.items.len == before) w.cut = true;
        w.clip = w.b.snap.screen;
        try w.popups(app, window);
    }

    /// Fails once a burst has timed out: falling back to libatspi would then
    /// cost a timeout per element.
    fn live(w: *const Walker) Error!void {
        if (w.items) |items| if (items.stalled) return error.Stalled;
    }

    fn startBulk(w: *Walker, app: *Acc) ?dbus.Items {
        if (!use_bulk or w.f._atspi_ref_accessible == null) return null;
        const conn = at.busOf(app) orelse return null;
        w.conn = conn.conn;
        w.bus_name = conn.name;
        return dbus.getItems(std.heap.c_allocator, conn.conn, conn.name);
    }

    /// Fetches extents, action names, values and text for the cached part
    /// of the window and its popups in two bursts, ahead of the walk.
    fn prefetch(w: *Walker, app: *Acc, window: *Acc) void {
        const items = w.items.?;
        var wants: std.ArrayList(dbus.Want) = .empty;
        defer wants.deinit(std.heap.c_allocator);
        const win = items.by_path.get(at.pathOf(window) orelse return) orelse return;
        w.plan(&wants, win, 0) catch return;
        if (w.item(app)) |root| for (root.kids) |k| {
            const top = &items.list[k];
            if (k != win and shown(top.states) and at.Role.of(top.role).popup()) w.plan(&wants, k, 0) catch return;
        };
        dbus.prefetch(items, w.conn, w.bus_name, wants.items);
    }

    /// Lists the cached items the walk can reach from `idx`, within budget.
    /// Kids of incomplete items are listed too: the walk asks for those
    /// children one by one but still finds them in the cache.
    fn plan(w: *const Walker, wants: *std.ArrayList(dbus.Want), idx: u32, depth: u8) error{OutOfMemory}!void {
        const it = &w.items.?.list[idx];
        if (wants.items.len >= w.budget or depth > w.opts.max_depth or it.has(S.defunct)) return;
        if (w.opts.visible_only and !shown(it.states)) return;
        try wants.append(std.heap.c_allocator, want(it));
        for (it.kids) |k| try w.plan(wants, k, depth + 1);
    }

    /// What `describe` and `visit` will ask an item, so `prefetch` asks first.
    fn want(it: *dbus.Item) dbus.Want {
        const role = at.Role.of(it.role);
        return .{
            .item = it,
            .extents = it.ifaces.component and it.rect == null,
            .actions = it.ifaces.action and !role.pressable(),
            .value = role.ranged() and it.ifaces.value,
            .text = !(role.ranged() and it.ifaces.value) and role.textual() and it.ifaces.text,
        };
    }

    fn item(w: *const Walker, obj: *Acc) ?*const dbus.Item {
        const items = w.items orelse return null;
        return items.find(at.pathOf(obj) orelse return null);
    }

    /// Visits the children of `obj`, from the cache when it holds all of them.
    fn children(w: *Walker, obj: *Acc, it: ?*const dbus.Item, parent: ?u32, depth: u8) Error!void {
        if (depth >= w.opts.max_depth) return;
        if (it) |i| if (i.complete()) {
            for (i.kids) |k| {
                const kid = &w.items.?.list[k];
                // Hidden subtrees are skipped before creating a handle.
                if (w.opts.visible_only and !shown(kid.states)) continue;
                try w.spend();
                const c = w.f._atspi_ref_accessible.?(w.bus_name, kid.path) orelse continue;
                try w.visit(c, kid, parent, depth);
            }
            return;
        };
        try w.inTime();
        const n = childCount(w.f, obj);
        if (try w.fetchKids(obj, n, parent, depth)) return;
        var i: c_int = 0;
        while (i < n) : (i += 1) {
            try w.inTime();
            try w.spend();
            const c = child(w.f, obj, i) orelse continue;
            try w.visit(c, w.item(c), parent, depth);
        }
    }

    /// Children the cache lacks (table cells, tree rows), read a chunk at a
    /// time in bursts. False when bursts are unavailable.
    ///
    /// Children out of view cost `max_hidden_scan` rather than the capture's
    /// budget, so a long list cannot use the budget up and cut off the rest
    /// of the window. A list scrolled down is entered at the rows in view.
    fn fetchKids(w: *Walker, obj: *Acc, n: c_int, parent: ?u32, depth: u8) Error!bool {
        const items = w.items orelse return false;
        const path = at.pathOf(obj) orelse return false;
        const chunk = 64;
        const total: usize = @intCast(@max(n, 0));
        const clip: ?dom.Rect = if (w.opts.visible_only) w.clip else null;
        var first: usize = 0;
        var seen = false;
        var jumped = false;
        var scan: usize = max_hidden_scan;
        while (first < total) {
            const len = @min(total - first, chunk);
            if (first > 0) try w.inTime();
            const kids = dbus.fetchChildren(items, w.conn, w.bus_name, path, first, len, clip) orelse
                return first > 0;
            var wants: [chunk]dbus.Want = undefined;
            var k: usize = 0;
            for (kids) |kid| if (!kid.fetched and w.inView(kid)) {
                wants[k] = want(kid);
                k += 1;
            };
            dbus.prefetch(items, w.conn, w.bus_name, wants[0..k]);
            try w.live();
            var any = false;
            for (kids) |kid| {
                if (!w.inView(kid)) continue;
                try w.spend();
                any = true;
                const c = w.f._atspi_ref_accessible.?(w.bus_name, kid.path) orelse continue;
                try w.visit(c, kid, parent, depth);
            }
            // Nothing in view after a chunk with something: past the view.
            if (seen and !any) break;
            seen = seen or any;
            // Counted by index, so children that fail to resolve still end
            // the scan of a list that claims millions.
            if (!any) {
                scan -|= len;
                if (scan == 0) break;
            }
            first += len;
            // A chunk ending out of view may be a list scrolled down, whose
            // hidden rows GTK places all at one far-off point: ask which rows
            // are at points down the view and jump there, a chunk early.
            if (clip != null and !jumped and kids.len > 0 and !w.inView(kids[kids.len - 1])) {
                jumped = true;
                if (dbus.childAt(items, w.conn, w.bus_name, path, &probes(w.clip))) |i| if (i > first) {
                    first = @max(first, @min(i, total) -| chunk);
                    seen = false;
                };
            }
        }
        return true;
    }

    fn inView(w: *const Walker, it: *const dbus.Item) bool {
        return !w.opts.visible_only or dbus.visible(it, w.clip);
    }

    /// Children of one list read past its hidden start before giving up.
    const max_hidden_scan = 1024;

    fn spend(w: *Walker) Error!void {
        if (w.budget == 0) return w.stop();
        w.budget -= 1;
    }

    /// Stops the walk before another call to the app once the deadline has
    /// passed. Items already in the bulk cache cost no call, so they are
    /// walked whatever the time: the deadline bounds the round trips.
    fn inTime(w: *Walker) Error!void {
        if (nowNs() > w.deadline) return w.stop();
    }

    fn stop(w: *Walker) Error {
        w.cut = true;
        return error.Full;
    }

    /// Marks a walk the deadline or the budget cut short as incomplete. The
    /// budget grows with `max_nodes`, so running out of it also reports a
    /// full node budget (`truncated`), and the engine may read again with more.
    fn mark(w: *const Walker) void {
        if (!w.cut) return;
        w.b.snap.complete = false;
        if (w.budget == 0) w.b.max_nodes = w.b.snap.nodes.items.len;
    }

    /// The app's shown popup top-levels other than `window`, each a root.
    fn popups(w: *Walker, app: *Acc, window: *Acc) Error!void {
        const n = childCount(w.f, app);
        var i: c_int = 0;
        while (i < n) : (i += 1) {
            const p = child(w.f, app, i) orelse continue;
            const props = Props.of(w.f, p, w.item(p));
            if (p == window or props == null or !shown(props.?.states) or !props.?.role.popup()) {
                w.f.unref(p);
                continue;
            }
            try w.visit(p, props.?.item, null, 0);
        }
    }

    /// Adds `obj` and its subtree. Takes over the caller's reference.
    fn visit(w: *Walker, obj: *Acc, it: ?*const dbus.Item, parent: ?u32, depth: u8) Error!void {
        const f = w.f;
        var kept = false;
        defer if (!kept) f.unref(obj);
        const p = Props.of(f, obj, it) orelse return;
        if (p.has(S.defunct)) return;
        const visible = shown(p.states);
        if (w.opts.visible_only and !visible) return;
        const fetched: ?dom.Rect = if (p.item) |i| i.rect else null;
        const rect: dom.Rect = if (!p.ifaces.component) .{} else fetched orelse extents(f, obj);
        const outside = !rect.isEmpty() and !intersects(rect, w.clip);
        if (w.opts.visible_only) {
            if (outside) return;
            // Zero-sized wrappers are skipped but their children kept.
            if (rect.isEmpty()) return w.children(obj, it, parent, depth);
        }
        var own: at.Owned = .{};
        defer own.free(f);
        var node = w.describe(obj, p, &own);
        node.bounds = rect;
        node.states.offscreen = !visible or outside;
        node.actions.scroll = node.states.offscreen and !rect.isEmpty();
        node.parent = parent;
        node.depth = depth;
        node.handle = @intFromPtr(obj);
        const idx = try w.b.add(node);
        kept = true;
        // A table or tree draws only the rows inside its own bounds.
        const saved = w.clip;
        defer w.clip = saved;
        if (p.has(S.manages_descendants)) w.clip = narrow(w.clip, rect);
        try w.children(obj, it, idx, depth + 1);
    }

    /// Name, value, states and actions of one element.
    fn describe(w: *Walker, obj: *Acc, p: Props, own: *at.Owned) dom.Node {
        const f = w.f;
        var err: at.Err = null;
        const role = p.role;
        const editable = p.has(S.editable) and !p.has(S.read_only);
        var n: dom.Node = .{ .role = role.toDom(editable) };
        if (n.role == .other) {
            const raw = if (role != .extended and f.atspi_role_get_name != null)
                f.atspi_role_get_name.?(@backingInt(role))
            else
                f.atspi_accessible_get_role_name(obj, &err);
            n.raw_role = f.take(own, raw, &err);
        }
        n.name = if (p.item) |i| i.name else f.take(own, f.atspi_accessible_get_name(obj, &err), &err);
        n.states = .{
            .focused = p.has(S.focused),
            .disabled = !p.has(S.enabled),
            .checked = p.has(S.checked) or (role == .toggle_button and p.has(S.pressed)),
            .selected = p.has(S.selected),
            .expanded = p.has(S.expanded),
            .editable = editable,
            .password = role == .password_text,
        };

        var acts: dom.Actions = .{};
        if (p.ifaces.action) {
            // Buttons, check boxes, links and menu items always have a press
            // action; skip asking for their names.
            if (role.pressable()) {
                acts.press = true;
            } else if (if (p.item) |i| i.actions else null) |names| {
                for (names) |a| addAction(&acts, role, a);
            } else w.actionNames(obj, role, &acts);
        }
        if (acts.press and (role.checkable() or p.has(S.checkable))) acts.toggle = true;
        if (p.has(S.expandable)) acts.expand = true;
        if (p.has(S.focusable)) acts.focus = true;
        if (p.has(S.selectable)) acts.select = true;
        if (editable and p.ifaces.editable_text) acts.set_value = true;

        const fetched = if (p.item) |i| i.fetched else false;
        if (role.ranged() and p.ifaces.value) {
            const v = if (fetched) p.item.?.value else blk: {
                const v = f.atspi_value_get_current_value(obj, &err);
                break :blk if (f.failed(&err)) null else v;
            };
            if (v) |x| n.value = formatNumber(&w.num, x);
            if (role != .progress_bar and role != .level_bar and !n.states.disabled) acts.set_value = true;
        } else if (role.textual() and p.ifaces.text) {
            n.value = if (fetched) p.item.?.text orelse "" else f.take(own, f.atspi_text_get_text(obj, 0, dbus.max_text, &err), &err);
        }
        if (n.name.len == 0 and (acts.any() or n.role == .image)) n.description = if (p.item) |i|
            i.description
        else
            f.take(own, f.atspi_accessible_get_description(obj, &err), &err);
        n.actions = acts;
        return n;
    }

    fn actionNames(w: *Walker, obj: *Acc, role: at.Role, acts: *dom.Actions) void {
        const f = w.f;
        var err: at.Err = null;
        const k = f.atspi_action_get_n_actions(obj, &err);
        _ = f.failed(&err);
        var i: c_int = 0;
        while (i < @min(k, dbus.max_actions)) : (i += 1) {
            const s = f.atspi_action_get_action_name(obj, i, &err);
            _ = f.failed(&err);
            const name_z = s orelse continue;
            defer f.g_free(name_z);
            addAction(acts, role, std.mem.span(name_z));
        }
    }
};

fn addAction(acts: *dom.Actions, role: at.Role, action_name: []const u8) void {
    switch (at.actionKind(action_name)) {
        .press => acts.press = true,
        .toggle => acts.toggle = true,
        // Table cells and list rows offer it whether or not they can
        // expand; their EXPANDABLE state says which.
        .expand => if (!role.item()) {
            acts.expand = true;
        },
        .menu => acts.menu = true,
        .focus => acts.focus = true,
        .other => {},
    }
}

const shown = dbus.shown;

/// Formats a Value-interface number compactly ("50", "0.25"); empty when it
/// does not fit.
fn formatNumber(buf: []u8, v: f64) []const u8 {
    const r = @round(v * 1000) / 1000;
    if (!std.math.isFinite(r)) return "";
    return std.fmt.bufPrint(buf, "{d}", .{r}) catch "";
}

/// A finite number typed for a slider or spin button, or null for text
/// ("nan" and "inf" parse as floats but no control accepts them).
fn parseNumber(value: []const u8) ?f64 {
    const v = std.fmt.parseFloat(f64, std.mem.trim(u8, value, " ")) catch return null;
    return if (std.math.isFinite(v)) v else null;
}

pub fn perform(handle: usize, action: backend.Action, value: []const u8) backend.Error!void {
    const f = try atspi();
    if (handle == 0) return error.NotFound;
    const obj: *Acc = @ptrFromInt(handle);
    const ss = f.atspi_accessible_get_state_set(obj) orelse return error.NotFound;
    defer f.unref(ss);
    if (has(ss, f, S.defunct)) return error.NotFound;
    var err: at.Err = null;
    switch (action) {
        .press => try doAction(f, obj, &.{.press}, true),
        .toggle => try doAction(f, obj, &.{ .toggle, .press }, false),
        .expand, .collapse => {
            const want = action == .expand;
            const expandable = has(ss, f, S.expandable);
            if (expandable and has(ss, f, S.expanded) == want) return;
            try doAction(f, obj, expandKinds(expandable), false);
        },
        .show_menu => try doAction(f, obj, &.{.menu}, false),
        .focus => {
            if (!f.has(f.atspi_accessible_get_component_iface, obj)) return error.ActionFailed;
            try check(f, obj, f.atspi_component_grab_focus(obj, &err), &err);
        },
        .scroll_into_view => {
            const scroll = f.atspi_component_scroll_to orelse return error.Unsupported;
            if (!f.has(f.atspi_accessible_get_component_iface, obj)) return error.ActionFailed;
            try check(f, obj, scroll(obj, at.scroll_anywhere, &err), &err);
        },
        .set_value => try setValue(f, obj, value),
        .select => try select(f, obj),
    }
}

/// The actions that may expand or collapse an element. Only an EXPANDABLE
/// element (an expander, a combo box) may fall back to its press action: on
/// any other element "click" is a plain press, and expand is never gated
/// for confirmation, so `expand` on a "Delete" button must fail instead.
fn expandKinds(expandable: bool) []const at.ActionKind {
    return if (expandable) &.{ .expand, .press } else &.{.expand};
}

/// Maps a failed AT-SPI call to `NotFound` when the element is gone, else
/// `ActionFailed`.
fn check(f: *const Fns, obj: *Acc, ok: c_int, err: *at.Err) backend.Error!void {
    const failed = f.failed(err);
    if (ok != 0 and !failed) return;
    if (roleOf(f, obj) == null) return error.NotFound;
    return error.ActionFailed;
}

/// Runs the first action whose kind appears earliest in `kinds`. With
/// `any`, an element whose actions are all unknown runs its first one.
fn doAction(f: *const Fns, obj: *Acc, kinds: []const at.ActionKind, any: bool) backend.Error!void {
    if (!f.has(f.atspi_accessible_get_action_iface, obj)) return error.ActionFailed;
    var err: at.Err = null;
    const n = f.atspi_action_get_n_actions(obj, &err);
    if (f.failed(&err)) return check(f, obj, 0, &err);
    var best: ?c_int = null;
    var best_rank = kinds.len;
    var i: c_int = 0;
    while (i < n) : (i += 1) {
        const s = f.atspi_action_get_action_name(obj, i, &err);
        _ = f.failed(&err);
        const p = s orelse continue;
        defer f.g_free(p);
        const kind = at.actionKind(std.mem.span(p));
        const rank = std.mem.indexOfScalar(at.ActionKind, kinds, kind) orelse continue;
        if (rank < best_rank) {
            best = i;
            best_rank = rank;
        }
    }
    if (best == null and any and n > 0) best = 0;
    const idx = best orelse return error.ActionFailed;
    try check(f, obj, f.atspi_action_do_action(obj, idx, &err), &err);
}

/// Sets text through EditableText, or a number through Value for sliders
/// and spin buttons.
fn setValue(f: *const Fns, obj: *Acc, value: []const u8) backend.Error!void {
    var err: at.Err = null;
    const num = parseNumber(value);
    const ranged = if (roleOf(f, obj)) |r| r.ranged() else return error.NotFound;
    const text = f.has(f.atspi_accessible_get_editable_text_iface, obj);
    if (num != null and (ranged or !text) and f.has(f.atspi_accessible_get_value_iface, obj))
        return check(f, obj, f.atspi_value_set_current_value(obj, num.?, &err), &err);
    if (!text) return error.ActionFailed;
    const z = try std.heap.c_allocator.dupeSentinel(u8, value, 0);
    defer std.heap.c_allocator.free(z);
    try check(f, obj, f.atspi_editable_text_set_text_contents(obj, z, &err), &err);
}

/// Selects through the parent's Selection interface, else presses.
fn select(f: *const Fns, obj: *Acc) backend.Error!void {
    var err: at.Err = null;
    if (f.atspi_accessible_get_parent(obj, &err)) |parent| {
        defer f.unref(parent);
        if (f.has(f.atspi_accessible_get_selection_iface, parent)) {
            const i = f.atspi_accessible_get_index_in_parent(obj, &err);
            if (!f.failed(&err) and i >= 0)
                return check(f, obj, f.atspi_selection_select_child(parent, i, &err), &err);
        }
    }
    _ = f.failed(&err);
    try doAction(f, obj, &.{.press}, false);
}

/// The element's current text or number, read the way `setValue` writes
/// it, to check a `set_value`; null when it has neither.
pub fn readValue(handle: usize, buf: []u8) ?[]const u8 {
    const f = atspi() catch return null;
    if (handle == 0) return null;
    const obj: *Acc = @ptrFromInt(handle);
    var err: at.Err = null;
    const role = roleOf(f, obj) orelse return null;
    // Never read what a password field holds, whatever the caller checked.
    if (role == .password_text) return null;
    const value = f.has(f.atspi_accessible_get_value_iface, obj);
    const text = f.has(f.atspi_accessible_get_text_iface, obj);
    if (value and (role.ranged() or !text)) {
        const v = f.atspi_value_get_current_value(obj, &err);
        return if (f.failed(&err)) null else formatNumber(buf, v);
    }
    if (!text) return null;
    var own: at.Owned = .{};
    defer own.free(f);
    const raw = f.atspi_text_get_text(obj, 0, @intCast(@min(buf.len, 1 << 20)), &err);
    own.put(raw);
    if (f.failed(&err)) return null;
    const cut = dom.truncateUtf8(if (raw) |r| std.mem.span(r) else "", buf.len);
    @memcpy(buf[0..cut.len], cut);
    return buf[0..cut.len];
}

pub fn input(ev: backend.InputEvent) backend.Error!void {
    return x11.input(ev);
}

pub fn releaseHandle(handle: usize) void {
    if (handle == 0) return;
    const f = at.load() orelse return;
    f.unref(@as(*Acc, @ptrFromInt(handle)));
}

pub fn openApp(name_or_path: []const u8) backend.Error!void {
    return launch.openApp(name_or_path);
}

pub fn openUrl(url: []const u8) backend.Error!void {
    return launch.openUrl(url);
}

test {
    _ = at;
    _ = x11;
    _ = launch;
    _ = dbus;
}

test "the walk stops at its deadline or budget and is marked cut" {
    var snap = dom.Snapshot.init(std.testing.allocator);
    defer snap.deinit();
    var b: dom.Builder = .{ .snap = &snap, .max_nodes = 10 };
    _ = try b.add(.{ .role = .button, .name = "OK" });
    var w: Walker = .{ .f = undefined, .b = &b, .opts = .{}, .clip = .{}, .budget = 1, .deadline = std.math.maxInt(u64) };
    try w.inTime();
    try w.spend();
    w.mark();
    try std.testing.expect(!w.cut and snap.complete and !b.full());
    try std.testing.expectError(error.Full, w.spend());
    try std.testing.expect(w.cut);
    // Out of budget: incomplete, and reported as a full node budget.
    w.mark();
    try std.testing.expect(!snap.complete and b.full());
    // Out of time: incomplete only; more nodes would not help.
    b.max_nodes = 10;
    snap.complete = true;
    w.cut = false;
    w.budget = 5;
    w.deadline = 0;
    try std.testing.expectError(error.Full, w.inTime());
    try std.testing.expect(w.cut);
    w.mark();
    try std.testing.expect(!snap.complete and !b.full());
    try std.testing.expectEqual(@as(u64, 250), deadlineMs(.{}));
    if (@hasField(backend.CaptureOptions, "deadline_ms")) try std.testing.expectEqual(@as(u64, 40), deadlineMs(.{ .deadline_ms = 40 }));
}

test "expand never falls back to a press on a non-expandable element" {
    try std.testing.expectEqualSlices(at.ActionKind, &.{.expand}, expandKinds(false));
    try std.testing.expectEqualSlices(at.ActionKind, &.{ .expand, .press }, expandKinds(true));
}

test "an app that timed out is skipped for a while" {
    var st: Stalls = .{};
    const ms_ = std.time.ns_per_ms;
    st.note(10, 0, 100 * ms_, false);
    try std.testing.expect(!st.skips(10, 100 * ms_));
    st.note(10, 0, 900 * ms_, true);
    try std.testing.expect(!st.skips(10, 1000 * ms_));
    st.note(10, 0, 900 * ms_, false);
    try std.testing.expect(st.skips(10, 1000 * ms_));
    try std.testing.expect(!st.skips(11, 1000 * ms_));
    try std.testing.expect(!st.skips(10, 900 * ms_ + Stalls.skip_ns));
    try std.testing.expect(!st.skips(0, 0));
    // A full list replaces the entry that expires first.
    for (0..9) |k| st.note(@intCast(20 + k), 0, (1000 + k) * ms_, false);
    try std.testing.expect(!st.skips(10, 1000 * ms_));
    try std.testing.expect(st.skips(28, 1000 * ms_));
}

test "the focus fallback needs the window manager to agree" {
    try std.testing.expect(fallbackIsFocused(.unknown, 42));
    try std.testing.expect(fallbackIsFocused(.{ .pid = 42 }, 42));
    try std.testing.expect(!fallbackIsFocused(.{ .pid = 7 }, 42));
    try std.testing.expect(!fallbackIsFocused(.{ .pid = 42 }, 0));
    try std.testing.expect(!fallbackIsFocused(.no_pid, 42));
}

test "formatNumber and parseNumber" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("50", formatNumber(&buf, 50));
    try std.testing.expectEqualStrings("0.25", formatNumber(&buf, 0.25));
    try std.testing.expectEqualStrings("0.333", formatNumber(&buf, 1.0 / 3.0));
    // v * 1000 overflows to inf; too long for the buffer.
    try std.testing.expectEqualStrings("", formatNumber(&buf, std.math.floatMax(f64)));
    try std.testing.expectEqualStrings("", formatNumber(&buf, 1e40));
    try std.testing.expectEqualStrings("", formatNumber(&buf, std.math.nan(f64)));
    try std.testing.expectEqual(@as(?f64, 75), parseNumber(" 75 "));
    try std.testing.expectEqual(@as(?f64, null), parseNumber("nan"));
    try std.testing.expectEqual(@as(?f64, null), parseNumber("inf"));
    try std.testing.expectEqual(@as(?f64, null), parseNumber("1e999"));
    try std.testing.expectEqual(@as(?f64, null), parseNumber("hello"));
}

test "narrow and probes" {
    const view: dom.Rect = .{ .x = 0, .y = 100, .w = 600, .h = 400 };
    try std.testing.expectEqual(dom.Rect{ .x = 10, .y = 150, .w = 590, .h = 350 }, narrow(view, .{ .x = 10, .y = 150, .w = 2000, .h = 2000 }));
    try std.testing.expectEqual(view, narrow(view, .{ .x = 0, .y = 900, .w = 10, .h = 10 }));
    try std.testing.expectEqual(view, narrow(view, .{}));
    const max = std.math.maxInt(i32);
    try std.testing.expectEqual(view, narrow(view, .{ .x = std.math.minInt(i32), .y = std.math.minInt(i32), .w = max, .h = max }));
    const p = probes(view);
    try std.testing.expectEqual([2]i32{ 8, 100 }, p[0]);
    try std.testing.expectEqual([2]i32{ 8, 450 }, p[7]);
    const q = probes(.{ .x = max, .y = max, .w = max, .h = max });
    try std.testing.expectEqual([2]i32{ max, max }, q[0]);
}

test "intersects with garbage extents" {
    const max = std.math.maxInt(i32);
    const min = std.math.minInt(i32);
    const screen: dom.Rect = .{ .w = 1280, .h = 800 };
    try std.testing.expect(intersects(.{ .x = 10, .y = 10, .w = 5, .h = 5 }, screen));
    try std.testing.expect(!intersects(.{ .x = max, .y = max, .w = max, .h = max }, screen));
    try std.testing.expect(!intersects(.{ .x = min, .y = min, .w = 1, .h = 1 }, screen));
    try std.testing.expect(intersects(.{ .x = min, .y = min, .w = max, .h = max }, .{ .x = -10, .y = -10, .w = max, .h = max }));
    try std.testing.expect(!intersects(.{ .x = 0, .y = 0, .w = 5, .h = 5 }, .{ .x = max, .y = max, .w = max, .h = max }));
    try std.testing.expect(intersects(screen, .{}));
}

// Live test against a running desktop. Skipped unless GLIDE_LIVE_TEST=1; run
// it under an X server with an AT-SPI bus and gtk3-widget-factory open:
//   xvfb-run -a -s "-screen 0 1280x800x24" dbus-run-session -- sh -c \
//     'export NO_AT_BRIDGE=0 GTK_MODULES=gail:atk-bridge;
//      /usr/libexec/at-spi-bus-launcher --launch-immediately & sleep 1;
//      gtk3-widget-factory & sleep 3; GLIDE_LIVE_TEST=1 zig build glide-test'
test "live: gtk3-widget-factory over AT-SPI and XTest" {
    if (std.c.getenv("GLIDE_LIVE_TEST") == null) return error.SkipZigTest;
    const io = std.testing.io;
    const t = std.testing;
    const p = probe();
    std.debug.print("\nprobe: tree={} actions={} input={} reason=\"{s}\"\n", .{ p.tree, p.actions, p.input, p.reason });
    try t.expect(p.tree and p.actions);

    var s = try Live.capture(io);
    defer s.deinit();
    std.debug.print("capture: {d} nodes in {d:.2} ms (app \"{s}\", window \"{s}\", pid {d}, screen {d}x{d})\n", .{ s.snap.nodes.items.len, s.ms, s.snap.app, s.snap.window, s.snap.pid, s.snap.screen.w, s.snap.screen.h });
    for (0..3) |_| {
        var again = try Live.capture(io);
        std.debug.print("capture again: {d} nodes in {d:.2} ms\n", .{ again.snap.nodes.items.len, again.ms });
        again.deinit();
    }
    // The bulk read (GetItems) and the per-element walk must agree.
    {
        use_bulk = false;
        defer use_bulk = true;
        var slow = try Live.capture(io);
        defer slow.deinit();
        std.debug.print("capture without GetItems: {d} nodes in {d:.2} ms\n", .{ slow.snap.nodes.items.len, slow.ms });
        try t.expectEqual(s.snap.nodes.items.len, slow.snap.nodes.items.len);
        for (s.snap.nodes.items, slow.snap.nodes.items) |x, y| {
            try t.expectEqualStrings(x.name, y.name);
            try t.expectEqual(x.role, y.role);
            try t.expectEqual(x.depth, y.depth);
            try t.expectEqual(x.actions, y.actions);
            try t.expectEqual(x.states, y.states);
        }
    }
    try t.expectEqual(dom.Role.window, s.snap.nodes.items[0].role);
    try t.expect(s.find(.button, "Close", false) != null);
    try t.expect(s.find(.radio, "Page 1", false) != null);

    // Element action: toggle an enabled check box and back, watching its state.
    const box = s.find(.checkbox, "checkbutton", true) orelse return error.NoCheckbox;
    for ([_]bool{ !box.states.checked, box.states.checked }) |want| {
        const t0 = std.Io.Clock.awake.now(io);
        try perform(box.handle, .toggle, "");
        std.debug.print("perform toggle: {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
        try t.expect(try Live.waitFor(io, box, "checked", want));
    }

    // Element action: set an entry's text and read it back.
    const entry = s.findEntry() orelse return error.NoEntry;
    var original: [128]u8 = undefined;
    const original_len = @min(entry.value.len, original.len);
    @memcpy(original[0..original_len], entry.value[0..original_len]);
    defer perform(entry.handle, .set_value, original[0..original_len]) catch {};
    var t0 = std.Io.Clock.awake.now(io);
    try perform(entry.handle, .set_value, "glide 123");
    std.debug.print("perform set_value: {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
    try t.expect(try Live.waitValue(io, entry, "glide 123"));
    var rb: [64]u8 = undefined;
    try t.expectEqualStrings("glide 123", readValue(entry.handle, &rb) orelse "(none)");
    try t.expectEqualStrings("glide", readValue(entry.handle, rb[0..5]) orelse "(none)");

    // Slider through the Value interface.
    if (s.find(.slider, "", true)) |slider| {
        try perform(slider.handle, .set_value, "75");
        try t.expect(try Live.waitValue(io, slider, "75"));
        try t.expectEqualStrings("75", readValue(slider.handle, &rb) orelse "(none)");
    }

    // Selection: pick the second tab of the first notebook, then the first.
    const tab2 = s.find(.tab, "page 2", false) orelse return error.NoTab;
    const tab1 = s.find(.tab, "page 1", false) orelse return error.NoTab;
    try perform(tab2.handle, .select, "");
    try t.expect(try Live.waitFor(io, tab2, "selected", true));
    try perform(tab1.handle, .select, "");
    try t.expect(try Live.waitFor(io, tab1, "selected", true));

    // An app that hangs mid-capture fails the capture after one burst
    // timeout instead of costing a timeout per element.
    {
        Live.stop_pid = @intCast(s.snap.pid);
        test_after_items = Live.stopApp;
        defer _ = std.c.kill(Live.stop_pid, .CONT);
        defer test_after_items = null;
        t0 = std.Io.Clock.awake.now(io);
        try t.expectError(error.ActionFailed, Live.capture(io));
        std.debug.print("capture of a hung app failed after {d:.0} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
    }
    var after = try Live.capture(io);
    try t.expectEqual(s.snap.nodes.items.len, after.snap.nodes.items.len);
    after.deinit();

    // An app that hangs before GetItems never reads as an empty, complete
    // window.
    {
        Live.stop_pid = @intCast(s.snap.pid);
        test_before_items = Live.stopApp;
        defer _ = std.c.kill(Live.stop_pid, .CONT);
        defer test_before_items = null;
        t0 = std.Io.Clock.awake.now(io);
        if (Live.capture(io)) |hung| {
            var h = hung;
            defer h.deinit();
            std.debug.print("capture of an app hung before GetItems: {d} nodes, complete={}\n", .{ h.snap.nodes.items.len, h.snap.complete });
            try t.expect(!h.snap.complete);
        } else |e| try t.expectEqual(error.ActionFailed, e);
        std.debug.print("  after {d:.0} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
    }
    // A hung app costs its call timeouts once, then is skipped while the
    // engine scans for the target.
    {
        Live.stop_pid = @intCast(s.snap.pid);
        Live.stopApp();
        defer stalls = .{};
        defer _ = std.c.kill(Live.stop_pid, .CONT);
        if (Live.capture(io)) |first| {
            var l = first;
            l.deinit();
        } else |_| {}
        t0 = std.Io.Clock.awake.now(io);
        const second = Live.capture(io);
        const took = ms(t0, std.Io.Clock.awake.now(io));
        std.debug.print("second capture of a hung app: {d:.0} ms\n", .{took});
        if (second) |l| {
            var ll = l;
            ll.deinit();
            return error.HungAppRead;
        } else |e| try t.expectEqual(error.ActionFailed, e);
        try t.expect(took < 500);
    }
    // Expand on a plain toggle button fails instead of pressing it.
    {
        const tb = s.find(.button, "togglebutton", true) orelse return error.NoToggle;
        try t.expectError(error.ActionFailed, perform(tb.handle, .expand, ""));
        try t.expectError(error.ActionFailed, perform(tb.handle, .collapse, ""));
        var l = try Live.capture(io);
        defer l.deinit();
        try t.expectEqual(tb.states.checked, (l.same(tb, tb.role) orelse return error.NoToggle).states.checked);
    }

    // A capture that runs out of time keeps what it read, marked incomplete.
    // The deadline bounds calls to the app, so it shows on the per-element
    // walk; the bulk cache is walked whole.
    if (@hasField(backend.CaptureOptions, "deadline_ms") and @hasField(dom.Snapshot, "complete")) {
        use_bulk = false;
        defer use_bulk = true;
        var snap = dom.Snapshot.init(t.allocator);
        defer {
            for (snap.nodes.items) |n| releaseHandle(n.handle);
            snap.deinit();
        }
        var b: dom.Builder = .{ .snap = &snap, .max_nodes = 2000 };
        try backendCapture(&b, .{ .app = "widget", .max_nodes = 2000, .deadline_ms = 1 });
        std.debug.print("capture with a 1 ms deadline: {d} nodes, complete={}\n", .{ snap.nodes.items.len, snap.complete });
        try t.expect(!snap.complete and snap.nodes.items.len < s.snap.nodes.items.len);
        try t.expect(s.snap.complete);
    }

    // Launching: a command on PATH spawns detached; an unknown app is NotFound.
    try openApp("true");
    try t.expectError(error.NotFound, openApp("no-such-app-glide-test"));
    try t.expectError(error.NotFound, openApp("--help"));

    if (!p.input) return;
    // Synthetic input: click a toggle button at its centre.
    const toggle = s.find(.button, "togglebutton", true) orelse return error.NoToggle;
    for ([_]bool{ !toggle.states.checked, toggle.states.checked }) |want| {
        t0 = std.Io.Clock.awake.now(io);
        try input(.{ .click = .{ .x = toggle.bounds.centerX(), .y = toggle.bounds.centerY() } });
        std.debug.print("input click: {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
        try t.expect(try Live.waitFor(io, toggle, "checked", want));
    }

    // Wheel: over a horizontal scale, dx > 0 scrolls right (the value goes
    // up) and dx < 0 left, as on the other backends.
    if (s.find(.slider, "", true)) |scale| if (scale.bounds.w > scale.bounds.h) {
        const cx = scale.bounds.centerX();
        const cy = scale.bounds.centerY();
        try perform(scale.handle, .set_value, "50");
        try t.expect(try Live.waitValue(io, scale, "50"));
        try input(.{ .scroll = .{ .x = cx, .y = cy, .dx = 1 } });
        try t.expect(try Live.waitNumber(io, scale.handle, 50, .above));
        try perform(scale.handle, .set_value, "50");
        try t.expect(try Live.waitValue(io, scale, "50"));
        try input(.{ .scroll = .{ .x = cx, .y = cy, .dx = -1 } });
        try t.expect(try Live.waitNumber(io, scale.handle, 50, .below));
        std.debug.print("input scroll right and left: ok\n", .{});
    };

    // Keys and text into the focused entry, including characters the US
    // layout lacks (remapped onto a spare keycode).
    try perform(entry.handle, .focus, "");
    try input(.{ .key = .{ .key = "a", .mods = .{ .ctrl = true } } });
    t0 = std.Io.Clock.awake.now(io);
    try input(.{ .text = "Hi é€!" });
    std.debug.print("input text (6 chars): {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
    try t.expect(try Live.waitValue(io, entry, "Hi é€!"));
    try input(.{ .key = .{ .key = "backspace" } });
    try t.expect(try Live.waitValue(io, entry, "Hi é€"));

    // A key right after text typed through a scratch keycode keeps the text.
    try input(.{ .key = .{ .key = "a", .mods = .{ .ctrl = true } } });
    try input(.{ .text = "aé" });
    try input(.{ .key = .{ .key = "end" } });
    try t.expect(try Live.waitValue(io, entry, "aé"));

    // More distinct off-layout characters than spare keycodes.
    const cyr = "абвгдежзийклмнопрстуфхцчшщъыьэю";
    try input(.{ .key = .{ .key = "a", .mods = .{ .ctrl = true } } });
    t0 = std.Io.Clock.awake.now(io);
    try input(.{ .text = cyr });
    std.debug.print("input text (31 Cyrillic): {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
    try t.expect(try Live.waitValue(io, entry, cyr));

    // CapsLock does not change typed text.
    {
        const x = try x11.connect();
        _ = x.f.XkbLockModifiers(x.dpy, 0x100, 2, 2);
        _ = x.f.XSync(x.dpy, 0);
        defer {
            _ = x.f.XkbLockModifiers(x.dpy, 0x100, 2, 0);
            _ = x.f.XSync(x.dpy, 0);
        }
        try input(.{ .key = .{ .key = "a", .mods = .{ .ctrl = true } } });
        try input(.{ .text = "Hello" });
        try t.expect(try Live.waitValue(io, entry, "Hello"));
    }

    // A _NET_ACTIVE_WINDOW naming a closed window must not end the process
    // (Xlib's default error handler exits), and under Wayland the XWayland
    // root is not asked at all.
    {
        const E = struct {
            extern "c" fn setenv([*:0]const u8, [*:0]const u8, c_int) c_int;
            extern "c" fn unsetenv([*:0]const u8) c_int;
        };
        const x = try x11.connect();
        const root = x.f.XDefaultRootWindow(x.dpy);
        const atom = x.f.XInternAtom(x.dpy, "_NET_ACTIVE_WINDOW", 0);
        defer {
            _ = x.f.XDeleteProperty(x.dpy, root, atom);
            _ = x.f.XSync(x.dpy, 0);
        }
        const gone = [1]c_ulong{0x7ffffff0};
        _ = x.f.XChangeProperty(x.dpy, root, atom, 33, 32, 0, @ptrCast(&gone), 1);
        _ = x.f.XSync(x.dpy, 0);
        try t.expect(x11.activeWindow() == .no_pid);
        _ = E.setenv("WAYLAND_DISPLAY", "wayland-glide-test", 1);
        defer _ = E.unsetenv("WAYLAND_DISPLAY");
        try t.expect(x11.activeWindow() == .unknown);
    }
}

const backendCapture = capture;

fn ms(a: std.Io.Timestamp, b: std.Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(a.durationTo(b).nanoseconds)) / 1e6;
}

/// Snapshot helpers for the live test.
const Live = struct {
    snap: dom.Snapshot,
    ms: f64,

    var stop_pid: std.c.pid_t = 0;
    fn stopApp() void {
        _ = std.c.kill(stop_pid, .STOP);
    }

    fn capture(io: std.Io) !Live {
        var l: Live = .{ .snap = dom.Snapshot.init(std.testing.allocator), .ms = 0 };
        errdefer l.deinit();
        var b: dom.Builder = .{ .snap = &l.snap, .max_nodes = 2000 };
        const t0 = std.Io.Clock.awake.now(io);
        try backendCapture(&b, .{ .app = "widget", .max_nodes = 2000 });
        l.ms = ms(t0, std.Io.Clock.awake.now(io));
        return l;
    }

    fn deinit(l: *Live) void {
        for (l.snap.nodes.items) |n| releaseHandle(n.handle);
        l.snap.deinit();
    }

    fn find(l: *const Live, role: dom.Role, nm: []const u8, enabled: bool) ?dom.Node {
        for (l.snap.nodes.items) |n| {
            if (n.role == role and std.mem.eql(u8, n.name, nm) and !(enabled and n.states.disabled)) return n;
        }
        return null;
    }

    /// An enabled single-line entry outside a combo box.
    fn findEntry(l: *const Live) ?dom.Node {
        const nodes = l.snap.nodes.items;
        for (nodes) |n| {
            if (n.role != .textbox or !n.states.editable or n.states.disabled or n.bounds.h > 60) continue;
            if (n.parent) |p| if (nodes[p].role == .combobox) continue;
            return n;
        }
        return null;
    }

    /// The node at the same place as `old` in a fresh snapshot.
    fn same(l: *const Live, old: dom.Node, role: dom.Role) ?dom.Node {
        for (l.snap.nodes.items) |n| if (n.role == role and n.bounds.x == old.bounds.x and n.bounds.y == old.bounds.y) return n;
        return null;
    }

    /// Re-captures until state `field` of `old` is `want`.
    fn waitFor(io: std.Io, old: dom.Node, comptime field: []const u8, want: bool) !bool {
        const t0 = std.Io.Clock.awake.now(io);
        for (0..40) |_| {
            var l = try Live.capture(io);
            defer l.deinit();
            if (l.same(old, old.role)) |n| if (@field(n.states, field) == want) {
                std.debug.print("  state visible after {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
                return true;
            };
            try std.Io.sleep(io, .fromMicroseconds(10_000), .awake);
        }
        return false;
    }

    /// Re-reads the value of `handle` until it is a number above or below `from`.
    fn waitNumber(io: std.Io, handle: usize, from: f64, want: enum { above, below }) !bool {
        var buf: [64]u8 = undefined;
        for (0..40) |_| {
            if (readValue(handle, &buf)) |v| if (parseNumber(v)) |x| {
                if (if (want == .above) x > from else x < from) return true;
            };
            try std.Io.sleep(io, .fromMicroseconds(10_000), .awake);
        }
        return false;
    }

    /// Re-captures until `old`'s value is `value`.
    fn waitValue(io: std.Io, old: dom.Node, value: []const u8) !bool {
        const t0 = std.Io.Clock.awake.now(io);
        var last_value: [128]u8 = undefined;
        var last_len: usize = 0;
        for (0..40) |_| {
            var l = try Live.capture(io);
            defer l.deinit();
            if (l.same(old, old.role)) |n| {
                if (std.mem.eql(u8, n.value, value)) {
                    std.debug.print("  value visible after {d:.2} ms\n", .{ms(t0, std.Io.Clock.awake.now(io))});
                    return true;
                }
                last_len = @min(n.value.len, last_value.len);
                @memcpy(last_value[0..last_len], n.value[0..last_len]);
            }
            try std.Io.sleep(io, .fromMicroseconds(10_000), .awake);
        }
        std.debug.print("  value stayed \"{s}\", wanted \"{s}\"\n", .{ last_value[0..last_len], value });
        return false;
    }
};
