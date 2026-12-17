//! Bulk tree read for the Linux backend: one `org.a11y.atspi.Cache.GetItems`
//! call over libdbus returns name, role, states, interfaces and tree position
//! for every object an app has registered, replacing six or seven D-Bus round
//! trips per element through libatspi. GTK 3/4, Qt, Firefox and Chromium
//! implement it. `prefetch` then asks for extents and action names in bursts.
//! Anything missing falls back to the per-element walk.

const std = @import("std");
const dom = @import("../dom.zig");
const dl = @import("linux_dl.zig");

const Conn = opaque {};
const Msg = opaque {};
const Pending = opaque {};
/// `DBusMessageIter`: 72 bytes on 64-bit targets; oversized to be safe.
const Iter = extern struct { d: [16]u64 = @splat(0) };
const Error = extern struct { name: ?[*:0]const u8 = null, message: ?[*:0]const u8 = null, dummy: c_uint = 0, padding: ?*anyopaque = null };

const Fns = struct {
    dbus_error_init: *const fn (*Error) callconv(.c) void,
    dbus_error_free: *const fn (*Error) callconv(.c) void,
    dbus_message_new_method_call: *const fn ([*:0]const u8, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) ?*Msg,
    dbus_connection_send_with_reply_and_block: *const fn (*Conn, *Msg, c_int, *Error) callconv(.c) ?*Msg,
    dbus_message_unref: *const fn (*Msg) callconv(.c) void,
    dbus_message_iter_init: *const fn (*Msg, *Iter) callconv(.c) u32,
    dbus_message_iter_get_arg_type: *const fn (*Iter) callconv(.c) c_int,
    dbus_message_iter_recurse: *const fn (*Iter, *Iter) callconv(.c) void,
    dbus_message_iter_next: *const fn (*Iter) callconv(.c) u32,
    dbus_message_iter_get_basic: *const fn (*Iter, *anyopaque) callconv(.c) void,
    dbus_message_iter_init_append: *const fn (*Msg, *Iter) callconv(.c) void,
    dbus_message_iter_append_basic: *const fn (*Iter, c_int, *const anyopaque) callconv(.c) u32,
    dbus_message_get_type: *const fn (*Msg) callconv(.c) c_int,
    dbus_message_get_error_name: *const fn (*Msg) callconv(.c) ?[*:0]const u8,
    dbus_connection_send_with_reply: *const fn (*Conn, *Msg, *?*Pending, c_int) callconv(.c) u32,
    dbus_pending_call_block: *const fn (*Pending) callconv(.c) void,
    dbus_pending_call_steal_reply: *const fn (*Pending) callconv(.c) ?*Msg,
    dbus_pending_call_unref: *const fn (*Pending) callconv(.c) void,
    dbus_pending_call_cancel: *const fn (*Pending) callconv(.c) void,
};

const timeout_ms = 2000;
const no_reply = "org.freedesktop.DBus.Error.NoReply";

var lib_state: enum { untried, ok, missing } = .untried;
var lib_fns: Fns = undefined;

fn load() ?*const Fns {
    switch (lib_state) {
        .ok => return &lib_fns,
        .missing => return null,
        .untried => {},
    }
    lib_state = .missing;
    var libs: [1]std.DynLib = .{dl.open(&.{ "libdbus-1.so.3", "libdbus-1.so" }) orelse return null};
    lib_fns = dl.bind(Fns, &libs) orelse return null;
    lib_state = .ok;
    return &lib_fns;
}

/// Which AT-SPI interfaces an object implements.
pub const Ifaces = packed struct(u8) {
    action: bool = false,
    component: bool = false,
    text: bool = false,
    editable_text: bool = false,
    value: bool = false,
    selection: bool = false,
    _pad: u2 = 0,

    fn add(i: *Ifaces, name: []const u8) void {
        const prefix = "org.a11y.atspi.";
        if (!std.mem.startsWith(u8, name, prefix)) return;
        const n = name[prefix.len..];
        if (std.mem.eql(u8, n, "Action")) i.action = true;
        if (std.mem.eql(u8, n, "Component")) i.component = true;
        if (std.mem.eql(u8, n, "Text")) i.text = true;
        if (std.mem.eql(u8, n, "EditableText")) i.editable_text = true;
        if (std.mem.eql(u8, n, "Value")) i.value = true;
        if (std.mem.eql(u8, n, "Selection")) i.selection = true;
    }
};

pub const Item = struct {
    path: [:0]const u8,
    parent_path: []const u8,
    index: i32,
    child_count: i32,
    ifaces: Ifaces,
    name: []const u8,
    role: c_int,
    description: []const u8,
    /// AT-SPI states as a bit set (state n is bit n).
    states: u64,
    /// Indexes of the cached children, in order.
    kids: []u32 = &.{},
    /// Screen extents, once `prefetch` has them.
    rect: ?Rect = null,
    /// Action names, once `prefetch` has them.
    actions: ?[]const [:0]const u8 = null,
    /// Value-interface number and leading text, once `prefetch` has them.
    value: ?f64 = null,
    text: ?[:0]const u8 = null,
    /// `prefetch` has asked for what its `Want` named.
    fetched: bool = false,

    pub fn has(i: *const Item, state: u6) bool {
        return i.states & (@as(u64, 1) << state) != 0;
    }

    /// True when every child the object reports is in the cache, in a
    /// known order. Objects that manage their descendants (tables, trees)
    /// report -1 and are walked call by call.
    pub fn complete(i: *const Item) bool {
        return i.child_count >= 0 and i.kids.len == i.child_count;
    }
};

/// True when a state set has SHOWING (25) and VISIBLE (30).
pub fn shown(states: u64) bool {
    const want = (@as(u64, 1) << 25) | (@as(u64, 1) << 30);
    return states & want == want;
}

/// Shown, and not wholly outside `clip` when its extents are known. GTK
/// marks every cell of a tree view shown, scrolled into view or not.
pub fn visible(it: *const Item, clip: Rect) bool {
    if (!shown(it.states)) return false;
    const r = it.rect orelse return true;
    return r.isEmpty() or intersects(r, clip);
}

/// Extents come from other processes and can be garbage, so the sums are
/// done in i64 and cannot overflow. An empty clip clips nothing.
pub fn intersects(a: Rect, clip: Rect) bool {
    if (clip.isEmpty()) return true;
    const ax: i64 = a.x;
    const ay: i64 = a.y;
    const cx: i64 = clip.x;
    const cy: i64 = clip.y;
    return ax < cx + clip.w and cx < ax + a.w and ay < cy + clip.h and cy < ay + a.h;
}

pub const Rect = dom.Rect;

/// The parsed reply. Strings point into the reply message, which lives
/// until `deinit`.
pub const Items = struct {
    arena: std.heap.ArenaAllocator,
    reply: *Msg,
    list: []Item,
    by_path: std.StringHashMapUnmanaged(u32),
    /// A burst call timed out: the app is hung or swamped, and asking it
    /// element by element instead would take a timeout per call.
    stalled: bool = false,

    pub fn deinit(it: *Items) void {
        lib_fns.dbus_message_unref(it.reply);
        it.arena.deinit();
    }

    pub fn find(it: *const Items, path: []const u8) ?*const Item {
        const i = it.by_path.get(path) orelse return null;
        return &it.list[i];
    }
};

/// Calls GetItems on the app behind `conn`/`bus_name`. Null when libdbus is
/// missing, the app does not implement the cache, or the reply has the old
/// (pre-2.x) layout.
pub fn getItems(gpa: std.mem.Allocator, conn: *anyopaque, bus_name: [*:0]const u8) ?Items {
    const f = load() orelse return null;
    const msg = f.dbus_message_new_method_call(bus_name, "/org/a11y/atspi/cache", "org.a11y.atspi.Cache", "GetItems") orelse return null;
    defer f.dbus_message_unref(msg);
    var err: Error = .{};
    f.dbus_error_init(&err);
    const reply = f.dbus_connection_send_with_reply_and_block(@ptrCast(conn), msg, timeout_ms, &err) orelse {
        f.dbus_error_free(&err);
        return null;
    };
    var items: Items = .{ .arena = .init(gpa), .reply = reply, .list = &.{}, .by_path = .empty };
    parse(f, &items) catch {
        items.deinit();
        return null;
    };
    return items;
}

/// What `prefetch` asks one item for. `text` reads up to `max_text` chars.
pub const Want = struct { item: *Item, extents: bool = false, actions: bool = false, value: bool = false, text: bool = false };

pub const max_text = 120;

/// Most action names read per element.
pub const max_actions = 8;
/// Calls in flight at once, so a huge window cannot queue without bound.
const max_burst = 1024;

const accessible = "org.a11y.atspi.Accessible";
const properties = "org.freedesktop.DBus.Properties";

/// Asks the items in `wants` for extents, action names, values and text. All
/// calls of a burst go out before any reply is read, so a window costs about
/// two round trips instead of one to ten per element. What fails stays null
/// and is asked again through libatspi.
pub fn prefetch(items: *Items, conn: *anyopaque, bus_name: [*:0]const u8, wants: []const Want) void {
    const f = load() orelse return;
    const a = items.arena.allocator();
    var rest = wants;
    while (rest.len > 0 and !items.stalled) {
        const chunk = rest[0..@min(rest.len, max_burst / max_actions)];
        rest = rest[chunk.len..];
        const counts = a.alloc(u8, chunk.len) catch return;
        var b = Burst.init(f, conn, bus_name, items, chunk.len * max_actions) orelse return;
        defer b.deinit();
        // Slots per item: extents, action count, value, text.
        for (chunk, 0..) |w, i| {
            const path = w.item.path;
            if (w.extents) b.call(i * 4, path, "org.a11y.atspi.Component", "GetExtents", .{ .uint = 0 });
            if (w.actions) b.call(i * 4 + 1, path, properties, "Get", .{ .prop = .{ "org.a11y.atspi.Action", "NActions" } });
            if (w.value) b.call(i * 4 + 2, path, properties, "Get", .{ .prop = .{ "org.a11y.atspi.Value", "CurrentValue" } });
            if (w.text) b.call(i * 4 + 3, path, "org.a11y.atspi.Text", "GetText", .{ .range = .{ 0, max_text } });
        }
        for (chunk, counts, 0..) |w, *n, i| {
            const it = w.item;
            it.fetched = true;
            if (b.read(i * 4, a, Rect, readRect)) |r| it.rect = r;
            const count = b.read(i * 4 + 1, a, i32, readBasic(i32, 'i'));
            n.* = @intCast(std.math.clamp(count orelse 0, 0, max_actions));
            if (count != null) it.actions = &.{};
            it.value = b.read(i * 4 + 2, a, f64, readBasic(f64, 'd'));
            it.text = b.read(i * 4 + 3, a, [:0]const u8, readText);
        }
        // Names need the counts: a second burst.
        for (chunk, counts, 0..) |w, n, i| for (0..n) |k| {
            b.call(i * max_actions + k, w.item.path, "org.a11y.atspi.Action", "GetName", .{ .int = @intCast(k) });
        };
        for (chunk, counts, 0..) |w, n, i| {
            if (n == 0) continue;
            const names = a.alloc([:0]const u8, n) catch continue;
            var got: usize = 0;
            for (0..n) |k| if (b.read(i * max_actions + k, a, [:0]const u8, readText)) |name| {
                names[got] = name;
                got += 1;
            };
            w.item.actions = names[0..got];
        }
    }
}

/// Reads children `first..first+n` of `parent`, describing those missing
/// from the cache the way GetItems would: three bursts for the whole range
/// instead of about eight round trips per child. With a `clip`, children
/// that are not `visible` in it get only their states and extents, which is
/// all the walk reads of them. Tables and trees keep their cells out of the
/// cache. Null when libdbus is missing or memory runs out.
pub fn fetchChildren(items: *Items, conn: *anyopaque, bus_name: [*:0]const u8, parent: [*:0]const u8, first: usize, n: usize, clip: ?Rect) ?[]*Item {
    const f = load() orelse return null;
    const a = items.arena.allocator();
    const out = a.alloc(*Item, n) catch return null;
    const fresh = a.alloc(Item, n) catch return null;
    const per = 5;
    var b = Burst.init(f, conn, bus_name, items, n * per) orelse return null;
    defer b.deinit();
    for (0..n) |i| b.call(i, parent, accessible, "GetChildAtIndex", .{ .int = @intCast(first + i) });
    var got: usize = 0;
    var new: usize = 0;
    for (0..n) |i| {
        const path = b.read(i, a, [:0]const u8, readRef) orelse continue;
        if (std.mem.eql(u8, path, "/org/a11y/atspi/null")) continue;
        if (items.by_path.get(path)) |cached| {
            out[got] = &items.list[cached];
        } else {
            fresh[new] = .{ .path = path, .parent_path = "", .index = @intCast(first + i), .child_count = -1, .ifaces = .{}, .name = "", .role = 0, .description = "", .states = 0 };
            out[got] = &fresh[new];
            new += 1;
        }
        got += 1;
    }
    for (fresh[0..new], 0..) |k, i| {
        b.call(i * 2, k.path, accessible, "GetState", .none);
        b.call(i * 2 + 1, k.path, "org.a11y.atspi.Component", "GetExtents", .{ .uint = 0 });
    }
    for (fresh[0..new], 0..) |*k, i| {
        // An object that cannot say its state is gone: mark it DEFUNCT (6).
        k.states = b.read(i * 2, a, u64, readStateSet) orelse 1 << 6;
        k.rect = b.read(i * 2 + 1, a, Rect, readRect);
    }
    for (fresh[0..new], 0..) |*k, i| if (if (clip) |c| visible(k, c) else true) {
        b.call(i * per, k.path, accessible, "GetRole", .none);
        b.call(i * per + 1, k.path, accessible, "GetInterfaces", .none);
        b.call(i * per + 2, k.path, properties, "Get", .{ .prop = .{ accessible, "Name" } });
        b.call(i * per + 3, k.path, properties, "Get", .{ .prop = .{ accessible, "Description" } });
        b.call(i * per + 4, k.path, properties, "Get", .{ .prop = .{ accessible, "ChildCount" } });
    };
    for (fresh[0..new], 0..) |*k, i| {
        k.role = @intCast(@min(b.read(i * per, a, u32, readBasic(u32, 'u')) orelse 0, std.math.maxInt(c_int)));
        k.ifaces = b.read(i * per + 1, a, Ifaces, readIfaceList) orelse .{};
        k.name = b.read(i * per + 2, a, [:0]const u8, readText) orelse "";
        k.description = b.read(i * per + 3, a, [:0]const u8, readText) orelse "";
        k.child_count = b.read(i * per + 4, a, i32, readBasic(i32, 'i')) orelse -1;
    }
    return out[0..got];
}

/// The lowest index among the children of `parent` found at `points`
/// (screen pixels), for jumping to the rows a long list shows. Hits that are
/// not children of `parent` are ignored. Two bursts.
pub fn childAt(items: *Items, conn: *anyopaque, bus_name: [*:0]const u8, parent: [:0]const u8, points: []const [2]i32) ?usize {
    const f = load() orelse return null;
    const a = items.arena.allocator();
    var b = Burst.init(f, conn, bus_name, items, points.len * 2) orelse return null;
    defer b.deinit();
    for (points, 0..) |p, i| b.call(i, parent, "org.a11y.atspi.Component", "GetAccessibleAtPoint", .{ .point = p });
    const hits = a.alloc(?[:0]const u8, points.len) catch return null;
    for (hits, 0..) |*h, i| h.* = b.read(i, a, [:0]const u8, readRef);
    for (hits, 0..) |h, i| if (h) |path| {
        b.call(i * 2, path, accessible, "GetIndexInParent", .none);
        b.call(i * 2 + 1, path, properties, "Get", .{ .prop = .{ accessible, "Parent" } });
    };
    var best: ?usize = null;
    for (hits, 0..) |h, i| {
        if (h == null) continue;
        const index = b.read(i * 2, a, i32, readBasic(i32, 'i')) orelse continue;
        const up = b.read(i * 2 + 1, a, [:0]const u8, readRef) orelse continue;
        if (index < 0 or !std.mem.eql(u8, up, parent)) continue;
        const k: usize = @intCast(index);
        if (best == null or k < best.?) best = k;
    }
    return best;
}

fn Reader(comptime T: type) type {
    return fn (*const Fns, *Msg, std.mem.Allocator) ParseError!T;
}

const Arg = union(enum) { none, uint: u32, int: i32, range: [2]i32, prop: [2][*:0]const u8, point: [2]i32 };

/// Calls sent together and answered together: every call goes out before
/// any reply is read, so a burst costs about one round trip.
///
/// libdbus starts a call's timeout when we begin waiting on it, not when it
/// was sent, so a hung app would cost one full timeout per call: after the
/// first timeout the rest are cancelled and nothing more is sent.
const Burst = struct {
    f: *const Fns,
    c: *Conn,
    bus_name: [*:0]const u8,
    pend: []?*Pending,
    items: *Items,

    fn init(f: *const Fns, conn: *anyopaque, bus_name: [*:0]const u8, items: *Items, n: usize) ?Burst {
        const pend = items.arena.allocator().alloc(?*Pending, n) catch return null;
        @memset(pend, null);
        return .{ .f = f, .c = @ptrCast(conn), .bus_name = bus_name, .pend = pend, .items = items };
    }

    /// Sends one call into `slot` without waiting.
    fn call(b: *Burst, slot: usize, path: [*:0]const u8, iface: [*:0]const u8, method: [*:0]const u8, arg: Arg) void {
        const f = b.f;
        if (b.items.stalled) return;
        const msg = f.dbus_message_new_method_call(b.bus_name, path, iface, method) orelse return;
        defer f.dbus_message_unref(msg);
        var it: Iter = .{};
        f.dbus_message_iter_init_append(msg, &it);
        const ok = switch (arg) {
            .none => 1,
            .uint => |v| f.dbus_message_iter_append_basic(&it, 'u', &v),
            .int => |v| f.dbus_message_iter_append_basic(&it, 'i', &v),
            .range => |r| f.dbus_message_iter_append_basic(&it, 'i', &r[0]) & f.dbus_message_iter_append_basic(&it, 'i', &r[1]),
            // x, y and ATSPI_COORD_TYPE_SCREEN.
            .point => |p| f.dbus_message_iter_append_basic(&it, 'i', &p[0]) & f.dbus_message_iter_append_basic(&it, 'i', &p[1]) &
                f.dbus_message_iter_append_basic(&it, 'u', &@as(u32, 0)),
            .prop => |names| f.dbus_message_iter_append_basic(&it, 's', @ptrCast(&names[0])) &
                f.dbus_message_iter_append_basic(&it, 's', @ptrCast(&names[1])),
        };
        if (ok != 0) _ = f.dbus_connection_send_with_reply(b.c, msg, &b.pend[slot], timeout_ms);
    }

    /// Waits for the reply in `slot`. Null for an error reply or none; a
    /// timeout marks the items stalled.
    fn get(b: *Burst, slot: usize) ?*Msg {
        const p = b.pend[slot] orelse return null;
        b.pend[slot] = null;
        defer b.f.dbus_pending_call_unref(p);
        if (b.items.stalled) {
            b.f.dbus_pending_call_cancel(p);
            return null;
        }
        b.f.dbus_pending_call_block(p);
        const m = b.f.dbus_pending_call_steal_reply(p) orelse return null;
        if (b.f.dbus_message_get_type(m) == 2) return m; // METHOD_RETURN
        if (b.f.dbus_message_get_error_name(m)) |e| if (std.mem.orderZ(u8, e, no_reply) == .eq) {
            b.items.stalled = true;
        };
        b.f.dbus_message_unref(m);
        return null;
    }

    /// The reply in `slot` passed through `r`, or null.
    fn read(b: *Burst, slot: usize, a: std.mem.Allocator, comptime T: type, comptime r: Reader(T)) ?T {
        const m = b.get(slot) orelse return null;
        defer b.f.dbus_message_unref(m);
        return r(b.f, m, a) catch null;
    }

    /// Waits for every reply not read, so none is left in flight.
    fn deinit(b: *Burst) void {
        for (0..b.pend.len) |i| if (b.get(i)) |m| b.f.dbus_message_unref(m);
    }
};

/// A reply's first argument, unwrapped when it is a variant (as from
/// Properties.Get).
fn arg0(f: *const Fns, m: *Msg) ParseError!Iter {
    var it: Iter = .{};
    if (f.dbus_message_iter_init(m, &it) == 0) return error.BadReply;
    return if (f.dbus_message_iter_get_arg_type(&it) == 'v') enter(f, &it, 'v') else it;
}

// Reply readers for `Burst.read`. Strings are copied into `a`.

fn readBasic(comptime T: type, comptime kind: u8) Reader(T) {
    return struct {
        fn r(f: *const Fns, m: *Msg, _: std.mem.Allocator) ParseError!T {
            var top = try arg0(f, m);
            return basic(f, &top, kind, T);
        }
    }.r;
}

fn readText(f: *const Fns, m: *Msg, a: std.mem.Allocator) ParseError![:0]const u8 {
    var top = try arg0(f, m);
    return a.dupeSentinel(u8, try string(f, &top, 's'), 0);
}

/// The path of an `(so)` reply.
fn readRef(f: *const Fns, m: *Msg, a: std.mem.Allocator) ParseError![:0]const u8 {
    var top = try arg0(f, m);
    return a.dupeSentinel(u8, try refPath(f, &top), 0);
}

fn readRect(f: *const Fns, m: *Msg, _: std.mem.Allocator) ParseError!Rect {
    var top = try arg0(f, m);
    var r = try enter(f, &top, 'r');
    var v: [4]i32 = undefined;
    for (&v, 0..) |*x, i| {
        if (i > 0) _ = f.dbus_message_iter_next(&r);
        x.* = try basic(f, &r, 'i', i32);
    }
    return .{ .x = v[0], .y = v[1], .w = v[2], .h = v[3] };
}

fn readStateSet(f: *const Fns, m: *Msg, _: std.mem.Allocator) ParseError!u64 {
    var top = try arg0(f, m);
    return readStates(f, &top);
}

fn readIfaceList(f: *const Fns, m: *Msg, _: std.mem.Allocator) ParseError!Ifaces {
    var top = try arg0(f, m);
    return readIfaces(f, &top);
}

/// An `au` state set as a bit set (state n is bit n).
fn readStates(f: *const Fns, it: *Iter) ParseError!u64 {
    var sa = try enter(f, it, 'a');
    var states: u64 = 0;
    var word: u6 = 0;
    while (f.dbus_message_iter_get_arg_type(&sa) == 'u' and word < 2) : (word += 1) {
        states |= @as(u64, try basic(f, &sa, 'u', u32)) << (word * 32);
        _ = f.dbus_message_iter_next(&sa);
    }
    return states;
}

fn readIfaces(f: *const Fns, it: *Iter) ParseError!Ifaces {
    var ifaces: Ifaces = .{};
    var ia = try enter(f, it, 'a');
    while (f.dbus_message_iter_get_arg_type(&ia) == 's') : (_ = f.dbus_message_iter_next(&ia)) ifaces.add(try string(f, &ia, 's'));
    return ifaces;
}

const ParseError = error{ BadReply, OutOfMemory };

fn parse(f: *const Fns, items: *Items) ParseError!void {
    const a = items.arena.allocator();
    var top: Iter = .{};
    if (f.dbus_message_iter_init(items.reply, &top) == 0) return error.BadReply;
    var arr = try enter(f, &top, 'a');
    var list: std.ArrayList(Item) = .empty;
    while (f.dbus_message_iter_get_arg_type(&arr) == 'r') : (_ = f.dbus_message_iter_next(&arr)) {
        var st = try enter(f, &arr, 'r');
        const path = try refPath(f, &st);
        _ = f.dbus_message_iter_next(&st); // application
        _ = f.dbus_message_iter_next(&st);
        const parent_path = try refPath(f, &st);
        _ = f.dbus_message_iter_next(&st);
        const index = try basic(f, &st, 'i', i32);
        _ = f.dbus_message_iter_next(&st);
        const count = try basic(f, &st, 'i', i32);
        _ = f.dbus_message_iter_next(&st);
        const ifaces = try readIfaces(f, &st);
        _ = f.dbus_message_iter_next(&st);
        const name = try string(f, &st, 's');
        _ = f.dbus_message_iter_next(&st);
        const role = try basic(f, &st, 'u', u32);
        _ = f.dbus_message_iter_next(&st);
        const desc = try string(f, &st, 's');
        _ = f.dbus_message_iter_next(&st);
        const states = try readStates(f, &st);
        try list.append(a, .{
            .path = path,
            .parent_path = parent_path,
            .index = index,
            .child_count = count,
            .ifaces = ifaces,
            .name = name,
            .role = @intCast(@min(role, std.math.maxInt(c_int))),
            .description = desc,
            .states = states,
        });
    }
    items.list = list.items;
    try items.by_path.ensureTotalCapacity(a, @intCast(list.items.len));
    for (list.items, 0..) |it, i| items.by_path.putAssumeCapacity(it.path, @intCast(i));

    // Children lists, ordered by index in parent.
    const counts = try a.alloc(u32, list.items.len);
    @memset(counts, 0);
    for (list.items) |it| if (items.by_path.get(it.parent_path)) |p| {
        counts[p] += 1;
    };
    for (list.items, counts) |*it, n| {
        it.kids = try a.alloc(u32, n);
        it.kids.len = 0;
    }
    for (list.items, 0..) |it, i| if (items.by_path.get(it.parent_path)) |p| {
        const kids = &list.items[p].kids;
        kids.len += 1;
        kids.*[kids.len - 1] = @intCast(i);
    };
    for (list.items) |*it| {
        std.mem.sort(u32, it.kids, list.items, struct {
            fn lt(all: []Item, x: u32, y: u32) bool {
                return all[x].index < all[y].index;
            }
        }.lt);
        // Indexes must be exactly 0..n-1, or the order is unknown.
        for (it.kids, 0..) |k, n| if (list.items[k].index != n) {
            it.child_count = -1;
            break;
        };
    }
}

fn enter(f: *const Fns, it: *Iter, kind: u8) ParseError!Iter {
    if (f.dbus_message_iter_get_arg_type(it) != kind) return error.BadReply;
    var sub: Iter = .{};
    f.dbus_message_iter_recurse(it, &sub);
    return sub;
}

fn basic(f: *const Fns, it: *Iter, kind: u8, comptime T: type) ParseError!T {
    if (f.dbus_message_iter_get_arg_type(it) != kind) return error.BadReply;
    var v: T = 0;
    f.dbus_message_iter_get_basic(it, @ptrCast(&v));
    return v;
}

fn string(f: *const Fns, it: *Iter, kind: u8) ParseError![:0]const u8 {
    if (f.dbus_message_iter_get_arg_type(it) != kind) return error.BadReply;
    var p: [*:0]const u8 = undefined;
    f.dbus_message_iter_get_basic(it, @ptrCast(&p));
    return std.mem.span(p);
}

/// The object path of an `(so)` reference.
fn refPath(f: *const Fns, it: *Iter) ParseError![:0]const u8 {
    var r = try enter(f, it, 'r');
    _ = f.dbus_message_iter_next(&r);
    return string(f, &r, 'o');
}

test "interface names" {
    var i: Ifaces = .{};
    i.add("org.a11y.atspi.Action");
    i.add("org.a11y.atspi.EditableText");
    i.add("org.a11y.atspi.Accessible");
    try std.testing.expect(i.action and i.editable_text and !i.text and !i.component);
}
