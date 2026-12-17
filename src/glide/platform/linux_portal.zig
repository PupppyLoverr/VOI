//! Live input on Wayland through the xdg-desktop-portal RemoteDesktop
//! interface (`org.freedesktop.portal.Desktop` on the session bus). XTest
//! reaches only XWayland windows, so on a Wayland session Live pointer and
//! key input goes through a portal session instead.
//!
//! Setting up a session can show the system consent dialog, so it never runs
//! on the engine's thread: the first `input` without a session starts a
//! thread that walks CreateSession, SelectDevices, ScreenCast.SelectSources
//! and Start. The first `input` waits at most `begin_wait_ns` for the
//! portal to answer CreateSession, so a missing portal is reported at once,
//! then returns `PermissionDenied` with `reason()` saying what to do. Once
//! the session is active, input goes straight through. A declined dialog is
//! remembered until the restore token file changes or the process restarts,
//! so the user is not asked on every action.
//!
//! xdg-desktop-portal runs each RemoteDesktop method call on its own thread
//! from a pool, so calls that are in flight together can reach the
//! compositor in any order. Every Notify call therefore waits for its reply
//! before the next one goes out.
//!
//! Every portal call follows the Request pattern: the reply names a Request
//! object, and the result arrives later as its `Response` signal. The match
//! rule for the predicted Request path is added before the call, so the
//! signal cannot be missed.
//!
//! libdbus is opened with `std.DynLib`, like the rest of the Linux backend.

const std = @import("std");
const backend = @import("../backend.zig");
const dl = @import("linux_dl.zig");
const x11 = @import("linux_x11.zig");

const Conn = opaque {};
const Msg = opaque {};
/// `DBusMessageIter`: 72 bytes on 64-bit targets; oversized to be safe.
const Iter = extern struct { d: [16]u64 = @splat(0) };
const DError = extern struct { name: ?[*:0]const u8 = null, message: ?[*:0]const u8 = null, dummy: c_uint = 0, padding: ?*anyopaque = null };

const Fns = struct {
    dbus_error_init: *const fn (*DError) callconv(.c) void,
    dbus_error_free: *const fn (*DError) callconv(.c) void,
    dbus_bus_get_private: *const fn (c_int, *DError) callconv(.c) ?*Conn,
    dbus_bus_get_unique_name: *const fn (*Conn) callconv(.c) ?[*:0]const u8,
    dbus_bus_add_match: *const fn (*Conn, [*:0]const u8, ?*DError) callconv(.c) void,
    dbus_bus_remove_match: *const fn (*Conn, [*:0]const u8, ?*DError) callconv(.c) void,
    dbus_connection_set_exit_on_disconnect: *const fn (*Conn, u32) callconv(.c) void,
    dbus_connection_close: *const fn (*Conn) callconv(.c) void,
    dbus_connection_unref: *const fn (*Conn) callconv(.c) void,
    dbus_connection_read_write: *const fn (*Conn, c_int) callconv(.c) u32,
    dbus_connection_pop_message: *const fn (*Conn) callconv(.c) ?*Msg,
    dbus_connection_send_with_reply_and_block: *const fn (*Conn, *Msg, c_int, *DError) callconv(.c) ?*Msg,
    dbus_message_new_method_call: *const fn ([*:0]const u8, [*:0]const u8, [*:0]const u8, [*:0]const u8) callconv(.c) ?*Msg,
    dbus_message_unref: *const fn (*Msg) callconv(.c) void,
    dbus_message_get_type: *const fn (*Msg) callconv(.c) c_int,
    dbus_message_get_member: *const fn (*Msg) callconv(.c) ?[*:0]const u8,
    dbus_message_get_interface: *const fn (*Msg) callconv(.c) ?[*:0]const u8,
    dbus_message_get_path: *const fn (*Msg) callconv(.c) ?[*:0]const u8,
    dbus_message_iter_init: *const fn (*Msg, *Iter) callconv(.c) u32,
    dbus_message_iter_get_arg_type: *const fn (*Iter) callconv(.c) c_int,
    dbus_message_iter_recurse: *const fn (*Iter, *Iter) callconv(.c) void,
    dbus_message_iter_next: *const fn (*Iter) callconv(.c) u32,
    dbus_message_iter_get_basic: *const fn (*Iter, *anyopaque) callconv(.c) void,
    dbus_message_iter_init_append: *const fn (*Msg, *Iter) callconv(.c) void,
    dbus_message_iter_append_basic: *const fn (*Iter, c_int, *const anyopaque) callconv(.c) u32,
    dbus_message_iter_open_container: *const fn (*Iter, c_int, ?[*:0]const u8, *Iter) callconv(.c) u32,
    dbus_message_iter_close_container: *const fn (*Iter, *Iter) callconv(.c) u32,
};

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

const bus_name = "org.freedesktop.portal.Desktop";
const desktop_path = "/org/freedesktop/portal/desktop";
const remote_iface = "org.freedesktop.portal.RemoteDesktop";
const screencast_iface = "org.freedesktop.portal.ScreenCast";
const session_iface = "org.freedesktop.portal.Session";
const request_iface = "org.freedesktop.portal.Request";

/// What a failed `input` tells the user while the dialog is open.
pub const pending_reason = "Allow Vouy to control the screen in the system dialog, then try again";
/// Before the portal has answered CreateSession: no dialog is promised yet.
pub const connecting_reason = "Vouy is connecting to the desktop portal for screen control. Try again in a moment";
pub const denied_reason = "Screen control was declined in the system dialog. Restart Vouy to be asked again";
pub const no_start_reason = "the desktop portal could not start remote control";
/// Text or a key that may not be on the keyboard layout: refused, not sent.
pub const layout_reason = "Wayland typing goes through the desktop portal, which drops characters that are not on the keyboard layout. Vouy sends only ASCII there. Use an element action for this text";

/// How long a call may wait for its Response, and the consent dialog.
const call_timeout_ms = 5000;
const response_timeout_ns: u64 = 10 * std.time.ns_per_s;
/// Start waits for the user; after this the session is dropped and the next
/// input asks again. A variable so the test can shorten it.
var consent_timeout_ns: u64 = 180 * std.time.ns_per_s;
/// A failed setup (not a decline) is retried this long after it failed. A
/// variable so the test can shorten it.
var retry_ns: u64 = 10 * std.time.ns_per_s;
/// How long the first `input` waits for the portal to answer CreateSession.
const begin_wait_ns: u64 = 200 * std.time.ns_per_ms;
/// How long one Notify call may wait for its reply.
const notify_timeout_ms = 1000;

// ---------------------------------------------------------------------------
// Pure parts: object paths, keysyms, stream coordinates, the token file.

/// The object path the portal will use for a request or session made by
/// `unique` (the caller's unique bus name) with `token`: the leading ':'
/// is dropped and '.' becomes '_'.
pub fn handlePath(buf: []u8, kind: []const u8, unique: []const u8, token: []const u8) ?[:0]const u8 {
    const name = if (std.mem.startsWith(u8, unique, ":")) unique[1..] else unique;
    var w: std.Io.Writer = .fixed(buf);
    w.print("{s}/{s}/", .{ desktop_path, kind }) catch return null;
    for (name) |c| w.writeByte(if (c == '.') '_' else c) catch return null;
    w.print("/{s}\x00", .{token}) catch return null;
    const out = w.buffered();
    return out[0 .. out.len - 1 :0];
}

/// The keysym for one typed codepoint: Latin-1 as itself, other Unicode as
/// 0x01000000 + codepoint, newline and tab as their keys.
pub fn textKeysym(cp: u21) u32 {
    return @intCast(x11.keysymOf(cp));
}

/// Whether the portal path sends this codepoint. The compositor looks a
/// keysym up in the active keyboard layout only (GNOME's mutter drops it
/// with a log line, and the D-Bus call still succeeds), so only ASCII,
/// which common Latin layouts carry, and the control keys are sent.
pub fn typable(cp: u21) bool {
    return switch (cp) {
        0x20...0x7e, '\n', '\r', '\t', 0x08, 0x1b => true,
        else => false,
    };
}

/// A key name from `backend.Key` ("enter", "f5", "a") to a keysym.
pub fn keyKeysym(name: []const u8) ?u32 {
    if (name.len == 0) return null;
    if (x11.namedKeysym(name)) |s| return @intCast(s);
    if (!std.unicode.utf8ValidateSlice(name)) return null;
    if ((std.unicode.utf8CountCodepoints(name) catch 0) != 1) return null;
    return textKeysym(std.unicode.utf8Decode(name) catch return null);
}

/// Whether a key name is a named key or one typable character.
fn keyTypable(name: []const u8) bool {
    if (x11.namedKeysym(name) != null) return true;
    const cp = std.unicode.utf8Decode(name) catch return false;
    return typable(cp);
}

/// One portal stream: a PipeWire node and the part of the compositor's
/// logical space it shows. A size of 0 means the portal did not say.
pub const Stream = struct { node: u32 = 0, x: i32 = 0, y: i32 = 0, w: i32 = 0, h: i32 = 0 };

pub const StreamPoint = struct { node: u32, x: f64, y: f64 };

/// A screen point in the stream that contains it, in that stream's own
/// coordinates. Null when no stream shows the point (the user shared
/// another monitor), so nothing is sent to the wrong place. A stream
/// without a size never matches: xdg-desktop-portal checks every absolute
/// position against the stream sizes, takes 0 for a missing size, and
/// rejects the motion.
pub fn toStream(streams: []const Stream, x: i32, y: i32) ?StreamPoint {
    for (streams) |s| {
        if (s.w <= 0 or s.h <= 0) continue;
        const lx = @as(i64, x) - s.x;
        const ly = @as(i64, y) - s.y;
        if (lx < 0 or ly < 0 or lx >= s.w or ly >= s.h) continue;
        return .{ .node = s.node, .x = @floatFromInt(lx), .y = @floatFromInt(ly) };
    }
    return null;
}

pub const token_max = 256;

/// `$HOME/.vouy/glide`, where the restore token lives.
fn tokenDir(buf: []u8) ?[]const u8 {
    const home = std.mem.span(std.c.getenv("HOME") orelse return null);
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buf, "{s}/.vouy/glide", .{home}) catch null;
}

fn pathZ(buf: []u8, dir: []const u8, leaf: []const u8) ?[*:0]const u8 {
    const s = std.fmt.bufPrint(buf, "{s}/{s}\x00", .{ dir, leaf }) catch return null;
    return @ptrCast(s.ptr);
}

/// A token is printable ASCII without spaces; anything else is ignored.
fn validToken(t: []const u8) bool {
    if (t.len == 0 or t.len >= token_max) return false;
    for (t) |c| if (c <= ' ' or c > '~') return false;
    return true;
}

/// The saved restore token in `dir`, or null.
pub fn loadToken(dir: []const u8, buf: *[token_max]u8) ?[]const u8 {
    var pb: [1024]u8 = undefined;
    const p = pathZ(&pb, dir, "portal-token") orelse return null;
    const fd = std.c.open(p, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return null;
    defer _ = std.c.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const r = std.c.read(fd, buf[n..].ptr, buf.len - n);
        if (r <= 0) break;
        n += @intCast(r);
    }
    const t = std.mem.trim(u8, buf[0..n], " \t\r\n");
    return if (validToken(t)) t else null;
}

/// Writes `token` to `dir/portal-token` with mode 0600, creating `dir` and
/// its parent with mode 0700. Written to a temporary file and renamed, so a
/// reader never sees half a token.
pub fn saveToken(dir: []const u8, token: []const u8) bool {
    if (!validToken(token)) return false;
    var pb: [1024]u8 = undefined;
    if (std.fs.path.dirname(dir)) |parent| {
        const pp = pathZ(&pb, parent, "") orelse return false;
        _ = std.c.mkdir(pp, 0o700);
    }
    var db: [1024]u8 = undefined;
    const dz = std.fmt.bufPrint(&db, "{s}\x00", .{dir}) catch return false;
    _ = std.c.mkdir(@ptrCast(dz.ptr), 0o700);
    var tb: [1024]u8 = undefined;
    const tmp = pathZ(&tb, dir, "portal-token.tmp") orelse return false;
    const fd = std.c.open(tmp, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, @as(std.c.mode_t, 0o600));
    if (fd < 0) return false;
    _ = std.c.fchmod(fd, 0o600);
    var ok = std.c.write(fd, token.ptr, token.len) == token.len;
    ok = ok and std.c.write(fd, "\n", 1) == 1;
    _ = std.c.close(fd);
    const final = pathZ(&pb, dir, "portal-token") orelse return false;
    if (!ok or std.c.rename(tmp, final) != 0) {
        _ = std.c.unlink(tmp);
        return false;
    }
    return true;
}

pub fn clearToken(dir: []const u8) void {
    var pb: [1024]u8 = undefined;
    const p = pathZ(&pb, dir, "portal-token") orelse return;
    _ = std.c.unlink(p);
}

// ---------------------------------------------------------------------------
// Message building and reading.

const Val = union(enum) { s: [*:0]const u8, u: u32, b: bool };
const Opt = struct { [*:0]const u8, Val };
const Arg = union(enum) { o: [*:0]const u8, s: [*:0]const u8, u: u32, i: i32, d: f64, dict: []const Opt };

fn newCall(f: *const Fns, path: [*:0]const u8, iface: [*:0]const u8, method: [*:0]const u8, args: []const Arg) ?*Msg {
    const m = f.dbus_message_new_method_call(bus_name, path, iface, method) orelse return null;
    var it: Iter = .{};
    f.dbus_message_iter_init_append(m, &it);
    for (args) |a| if (!appendArg(f, &it, a)) {
        f.dbus_message_unref(m);
        return null;
    };
    return m;
}

fn appendArg(f: *const Fns, it: *Iter, a: Arg) bool {
    return switch (a) {
        .o => |v| f.dbus_message_iter_append_basic(it, 'o', @ptrCast(&v)) != 0,
        .s => |v| f.dbus_message_iter_append_basic(it, 's', @ptrCast(&v)) != 0,
        .u => |v| f.dbus_message_iter_append_basic(it, 'u', &v) != 0,
        .i => |v| f.dbus_message_iter_append_basic(it, 'i', &v) != 0,
        .d => |v| f.dbus_message_iter_append_basic(it, 'd', &v) != 0,
        .dict => |opts| appendDict(f, it, opts),
    };
}

fn appendDict(f: *const Fns, it: *Iter, opts: []const Opt) bool {
    var arr: Iter = .{};
    if (f.dbus_message_iter_open_container(it, 'a', "{sv}", &arr) == 0) return false;
    for (opts) |o| {
        var e: Iter = .{};
        if (f.dbus_message_iter_open_container(&arr, 'e', null, &e) == 0) return false;
        _ = f.dbus_message_iter_append_basic(&e, 's', @ptrCast(&o[0]));
        var v: Iter = .{};
        const sig: [*:0]const u8 = switch (o[1]) {
            .s => "s",
            .u => "u",
            .b => "b",
        };
        if (f.dbus_message_iter_open_container(&e, 'v', sig, &v) == 0) return false;
        switch (o[1]) {
            .s => |s| _ = f.dbus_message_iter_append_basic(&v, 's', @ptrCast(&s)),
            .u => |u| _ = f.dbus_message_iter_append_basic(&v, 'u', &u),
            .b => |b| _ = f.dbus_message_iter_append_basic(&v, 'b', &@as(u32, @intFromBool(b))),
        }
        _ = f.dbus_message_iter_close_container(&e, &v);
        _ = f.dbus_message_iter_close_container(&arr, &e);
    }
    return f.dbus_message_iter_close_container(it, &arr) != 0;
}

/// Walks an `a{sv}`, giving each key and an iterator inside its variant.
const Dict = struct {
    f: *const Fns,
    arr: Iter,

    fn init(f: *const Fns, it: *Iter) ?Dict {
        if (f.dbus_message_iter_get_arg_type(it) != 'a') return null;
        var d: Dict = .{ .f = f, .arr = .{} };
        f.dbus_message_iter_recurse(it, &d.arr);
        return d;
    }

    fn next(d: *Dict) ?struct { key: []const u8, val: Iter } {
        const f = d.f;
        if (f.dbus_message_iter_get_arg_type(&d.arr) != 'e') return null;
        var e: Iter = .{};
        f.dbus_message_iter_recurse(&d.arr, &e);
        _ = f.dbus_message_iter_next(&d.arr);
        if (f.dbus_message_iter_get_arg_type(&e) != 's') return null;
        var k: [*:0]const u8 = undefined;
        f.dbus_message_iter_get_basic(&e, @ptrCast(&k));
        _ = f.dbus_message_iter_next(&e);
        if (f.dbus_message_iter_get_arg_type(&e) != 'v') return null;
        var v: Iter = .{};
        f.dbus_message_iter_recurse(&e, &v);
        return .{ .key = std.mem.span(k), .val = v };
    }
};

fn getU32(f: *const Fns, it: *Iter) ?u32 {
    if (f.dbus_message_iter_get_arg_type(it) != 'u') return null;
    var v: u32 = 0;
    f.dbus_message_iter_get_basic(it, @ptrCast(&v));
    return v;
}

fn getStr(f: *const Fns, it: *Iter, kind: u8) ?[]const u8 {
    if (f.dbus_message_iter_get_arg_type(it) != kind) return null;
    var p: [*:0]const u8 = undefined;
    f.dbus_message_iter_get_basic(it, @ptrCast(&p));
    return std.mem.span(p);
}

/// An `(ii)` pair.
fn getPair(f: *const Fns, it: *Iter) ?[2]i32 {
    if (f.dbus_message_iter_get_arg_type(it) != 'r') return null;
    var r: Iter = .{};
    f.dbus_message_iter_recurse(it, &r);
    var out: [2]i32 = undefined;
    for (&out, 0..) |*v, i| {
        if (i > 0) _ = f.dbus_message_iter_next(&r);
        if (f.dbus_message_iter_get_arg_type(&r) != 'i') return null;
        f.dbus_message_iter_get_basic(&r, @ptrCast(v));
    }
    return out;
}

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) *% std.time.ns_per_s +% @as(u64, @intCast(ts.nsec));
}

fn sleepNs(ns: u64) void {
    var ts: std.c.timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    _ = std.c.nanosleep(&ts, null);
}

// ---------------------------------------------------------------------------
// Session setup, on its own thread.

const max_streams = 4;

const Session = struct {
    conn: *Conn,
    handle_buf: [192]u8 = undefined,
    handle_len: usize = 0,
    streams: [max_streams]Stream = @splat(.{}),
    n_streams: usize = 0,

    fn handle(s: *const Session) [:0]const u8 {
        return s.handle_buf[0..s.handle_len :0];
    }

    fn setHandle(s: *Session, path: []const u8) bool {
        if (path.len >= s.handle_buf.len) return false;
        @memcpy(s.handle_buf[0..path.len], path);
        s.handle_buf[path.len] = 0;
        s.handle_len = path.len;
        return true;
    }
};

pub const Status = enum(u8) { idle, starting, active, denied, failed, missing };

var status: std.atomic.Value(u8) = .init(0);
var cancel: std.atomic.Value(bool) = .init(false);
/// Set by the setup thread once the portal has answered its first call
/// (CreateSession), so a dialog can now appear.
var replied: std.atomic.Value(bool) = .init(false);
/// Written by the setup thread before it publishes a status; static text.
var why: []const u8 = "";
/// The session, owned by the setup thread until the status is `active`,
/// then by the engine thread.
var sess: Session = undefined;
var failed_at: u64 = 0;
/// The token file's contents when the dialog was declined.
var denied_token: [token_max]u8 = undefined;
var denied_token_len: usize = 0;
var seq: u32 = 0;
/// Why the last input was refused while the session is active (static
/// text), or empty.
var refused: []const u8 = "";
/// Calls made by the setup thread, for the test.
pub var test_creates: u32 = 0;

pub fn current() Status {
    return @fromBackingInt(@intCast(status.load(.acquire)));
}

fn publish(s: Status) void {
    status.store(@backingInt(s), .release);
}

/// Why Live input cannot go through right now, or null.
pub fn reason() ?[]const u8 {
    return switch (current()) {
        .idle => null,
        .active => if (refused.len > 0) refused else null,
        .starting => if (replied.load(.acquire)) pending_reason else connecting_reason,
        .denied => denied_reason,
        .failed, .missing => why,
    };
}

/// For `probe` when no portal is on the session bus.
pub const no_portal_reason = "no desktop portal on this session: install xdg-desktop-portal and your desktop's portal backend";

var on_bus = false;
var bus_asked_ns: ?u64 = null;

/// Whether a desktop portal is on the session bus, running or started on
/// demand (D-Bus activation). Once found it is kept; a miss is asked again
/// after `retry_ns`, so a portal that starts later is found. Shows no
/// dialog and starts nothing. Engine thread only, like `input`.
pub fn onBus() bool {
    if (on_bus) return true;
    const now = nowNs();
    if (bus_asked_ns) |at| if (now -% at < retry_ns) return false;
    bus_asked_ns = now;
    on_bus = askBus();
    return on_bus;
}

fn askBus() bool {
    const f = load() orelse return false;
    var err: DError = .{};
    f.dbus_error_init(&err);
    // DBUS_BUS_SESSION is 0.
    const conn = f.dbus_bus_get_private(0, &err) orelse {
        f.dbus_error_free(&err);
        return false;
    };
    f.dbus_connection_set_exit_on_disconnect(conn, 0);
    defer {
        f.dbus_connection_close(conn);
        f.dbus_connection_unref(conn);
    }
    return busHas(f, conn, "NameHasOwner") or busHas(f, conn, "ListActivatableNames");
}

/// Asks the bus daemon `NameHasOwner(bus_name)`, or whether
/// `ListActivatableNames` holds `bus_name`.
fn busHas(f: *const Fns, conn: *Conn, method: [*:0]const u8) bool {
    const m = f.dbus_message_new_method_call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", method) orelse return false;
    defer f.dbus_message_unref(m);
    const owner = std.mem.eql(u8, std.mem.span(method), "NameHasOwner");
    if (owner) {
        var it: Iter = .{};
        f.dbus_message_iter_init_append(m, &it);
        if (!appendArg(f, &it, .{ .s = bus_name })) return false;
    }
    var err: DError = .{};
    f.dbus_error_init(&err);
    const reply = f.dbus_connection_send_with_reply_and_block(conn, m, 500, &err) orelse {
        f.dbus_error_free(&err);
        return false;
    };
    defer f.dbus_message_unref(reply);
    var it: Iter = .{};
    if (f.dbus_message_iter_init(reply, &it) == 0) return false;
    if (owner) {
        if (f.dbus_message_iter_get_arg_type(&it) != 'b') return false;
        var v: u32 = 0;
        f.dbus_message_iter_get_basic(&it, @ptrCast(&v));
        return v != 0;
    }
    if (f.dbus_message_iter_get_arg_type(&it) != 'a') return false;
    var arr: Iter = .{};
    f.dbus_message_iter_recurse(&it, &arr);
    while (getStr(f, &arr, 's')) |n| : (_ = f.dbus_message_iter_next(&arr)) {
        if (std.mem.eql(u8, n, bus_name)) return true;
    }
    return false;
}

const Outcome = union(enum) { active, denied, timeout, cancelled, failed: []const u8, missing: []const u8 };

/// One portal conversation on a private session-bus connection.
const Setup = struct {
    f: *const Fns,
    conn: *Conn,
    unique: []const u8,
    /// The last call failed with org.freedesktop.portal.Error.InvalidArgument.
    invalid_arg: bool = false,

    fn token(s: *Setup, buf: []u8, kind: []const u8) [:0]const u8 {
        _ = s;
        seq +%= 1;
        const pid: u32 = @bitCast(std.c.getpid());
        const t = std.fmt.bufPrint(buf, "vouy_{s}{d}_{d}\x00", .{ kind, pid, seq }) catch unreachable;
        return t[0 .. t.len - 1 :0];
    }

    /// Makes one Request-pattern call and waits for its Response. The
    /// match rule is in place before the call goes out. Returns the signal
    /// (positioned by the caller) or the outcome that ends the setup.
    fn request(s: *Setup, path: [*:0]const u8, iface: [*:0]const u8, method: [*:0]const u8, args: []const Arg, tok: []const u8, timeout_ns: u64) union(enum) { msg: *Msg, end: Outcome } {
        const f = s.f;
        var pb: [256]u8 = undefined;
        const want = handlePath(&pb, "request", s.unique, tok) orelse return .{ .end = .{ .failed = "the portal request path is too long" } };
        var rb: [384]u8 = undefined;
        const rule = matchRule(&rb, want) orelse return .{ .end = .{ .failed = "the portal request path is too long" } };
        var err: DError = .{};
        f.dbus_error_init(&err);
        f.dbus_bus_add_match(s.conn, rule, &err);
        if (err.name != null) {
            f.dbus_error_free(&err);
            return .{ .end = .{ .failed = "the session bus refused a match rule" } };
        }
        defer f.dbus_bus_remove_match(s.conn, rule, null);

        const m = newCall(f, path, iface, method, args) orelse return .{ .end = .{ .failed = "out of memory" } };
        defer f.dbus_message_unref(m);
        s.invalid_arg = false;
        const reply = f.dbus_connection_send_with_reply_and_block(s.conn, m, call_timeout_ms, &err) orelse {
            defer f.dbus_error_free(&err);
            const name = if (err.name) |n| std.mem.span(n) else "";
            if (std.mem.endsWith(u8, name, ".ServiceUnknown") or std.mem.endsWith(u8, name, ".UnknownMethod") or
                std.mem.endsWith(u8, name, ".UnknownInterface") or std.mem.endsWith(u8, name, ".UnknownObject"))
                return .{ .end = .{ .missing = "no desktop portal with RemoteDesktop on this session: install xdg-desktop-portal and your desktop's portal backend" } };
            s.invalid_arg = std.mem.eql(u8, name, "org.freedesktop.portal.Error.InvalidArgument");
            return .{ .end = .{ .failed = "the desktop portal refused remote control" } };
        };
        defer f.dbus_message_unref(reply);
        replied.store(true, .release);
        // Older portals may answer with another path: follow it too.
        var ob: [256]u8 = undefined;
        var got: [:0]const u8 = want;
        var it: Iter = .{};
        if (f.dbus_message_iter_init(reply, &it) != 0) if (getStr(f, &it, 'o')) |p| if (p.len < ob.len and !std.mem.eql(u8, p, want)) {
            @memcpy(ob[0..p.len], p);
            ob[p.len] = 0;
            got = ob[0..p.len :0];
            var rb2: [384]u8 = undefined;
            if (matchRule(&rb2, got)) |r2| f.dbus_bus_add_match(s.conn, r2, null);
        };
        const deadline = nowNs() +| timeout_ns;
        while (true) {
            if (cancel.load(.acquire)) return .{ .end = .cancelled };
            const now = nowNs();
            if (now >= deadline) return .{ .end = .timeout };
            const wait_ms: c_int = @intCast(@min((deadline - now) / std.time.ns_per_ms + 1, 100));
            if (f.dbus_connection_read_write(s.conn, wait_ms) == 0) return .{ .end = .{ .failed = "the session bus closed" } };
            while (f.dbus_connection_pop_message(s.conn)) |sig| {
                if (isSignal(f, sig, request_iface, "Response", got)) return .{ .msg = sig };
                f.dbus_message_unref(sig);
            }
        }
    }
};

fn matchRule(buf: []u8, path: []const u8) ?[*:0]const u8 {
    const r = std.fmt.bufPrint(buf, "type='signal',interface='{s}',member='Response',path='{s}'\x00", .{ request_iface, path }) catch return null;
    return @ptrCast(r.ptr);
}

fn isSignal(f: *const Fns, m: *Msg, iface: []const u8, member: []const u8, path: []const u8) bool {
    if (f.dbus_message_get_type(m) != 4) return false; // SIGNAL
    const i = std.mem.span(f.dbus_message_get_interface(m) orelse return false);
    const n = std.mem.span(f.dbus_message_get_member(m) orelse return false);
    const p = std.mem.span(f.dbus_message_get_path(m) orelse return false);
    return std.mem.eql(u8, i, iface) and std.mem.eql(u8, n, member) and std.mem.eql(u8, p, path);
}

/// The response code of a `Response(u, a{sv})` signal, and its results.
fn response(f: *const Fns, m: *Msg) ?struct { code: u32, results: ?Dict } {
    var it: Iter = .{};
    if (f.dbus_message_iter_init(m, &it) == 0) return null;
    const code = getU32(f, &it) orelse return null;
    _ = f.dbus_message_iter_next(&it);
    return .{ .code = code, .results = Dict.init(f, &it) };
}

fn establish(f: *const Fns, out: *Session) Outcome {
    var err: DError = .{};
    f.dbus_error_init(&err);
    // DBUS_BUS_SESSION is 0.
    const conn = f.dbus_bus_get_private(0, &err) orelse {
        f.dbus_error_free(&err);
        return .{ .missing = "no session bus: Live input on Wayland needs the desktop portal" };
    };
    f.dbus_connection_set_exit_on_disconnect(conn, 0);
    out.* = .{ .conn = conn };
    const r = converse(f, out);
    if (r != .active) {
        if (out.handle_len > 0) closeSession(f, out);
        f.dbus_connection_close(conn);
        f.dbus_connection_unref(conn);
    }
    return r;
}

fn converse(f: *const Fns, out: *Session) Outcome {
    const conn = out.conn;
    var s: Setup = .{ .f = f, .conn = conn, .unique = std.mem.span(f.dbus_bus_get_unique_name(conn) orelse return .{ .failed = "the session bus gave no name" }) };
    f.dbus_bus_add_match(conn, "type='signal',interface='org.freedesktop.portal.Session',member='Closed'", null);

    // CreateSession.
    var tb: [64]u8 = undefined;
    var sb: [64]u8 = undefined;
    const tok = s.token(&tb, "r");
    const stok = s.token(&sb, "s");
    test_creates +%= 1;
    switch (s.request(desktop_path, remote_iface, "CreateSession", &.{.{ .dict = &.{ .{ "handle_token", .{ .s = tok.ptr } }, .{ "session_handle_token", .{ .s = stok.ptr } } } }}, tok, response_timeout_ns)) {
        .end => |e| return e,
        .msg => |m| {
            defer f.dbus_message_unref(m);
            const r = response(f, m) orelse return .{ .failed = "the portal sent a bad response" };
            if (r.code != 0) return .{ .failed = "the desktop portal could not create a remote desktop session" };
            var pb: [192]u8 = undefined;
            var handle: []const u8 = handlePath(&pb, "session", s.unique, stok) orelse return .{ .failed = "the portal session path is too long" };
            if (r.results) |d0| {
                var d = d0;
                while (d.next()) |e| if (std.mem.eql(u8, e.key, "session_handle")) {
                    var v = e.val;
                    if (getStr(f, &v, 's') orelse getStr(f, &v, 'o')) |h| handle = h;
                };
            }
            if (!out.setHandle(handle)) return .{ .failed = "the portal session path is too long" };
        },
    }
    const session = out.handle();

    // SelectDevices: keyboard and pointer, kept until revoked, with the
    // saved token so a granted session comes back without a dialog.
    var dir_buf: [1024]u8 = undefined;
    const dir = tokenDir(&dir_buf);
    var saved_buf: [token_max]u8 = undefined;
    var saved_z: [token_max + 1]u8 = undefined;
    const saved: ?[*:0]const u8 = if (dir) |d| if (loadToken(d, &saved_buf)) |t| blk: {
        @memcpy(saved_z[0..t.len], t);
        saved_z[t.len] = 0;
        break :blk @ptrCast(&saved_z);
    } else null else null;
    // A token the portal rejects (xdg-desktop-portal accepts only
    // [A-Za-z0-9_] or a UUID, and answers InvalidArgument) is deleted, and
    // SelectDevices is asked once more without it, so the user sees the
    // dialog instead of a failure on every retry.
    var send_token = saved != null;
    while (true) {
        const t2 = s.token(&tb, "r");
        const with_token = [_]Opt{ .{ "handle_token", .{ .s = t2.ptr } }, .{ "types", .{ .u = 3 } }, .{ "persist_mode", .{ .u = 2 } }, .{ "restore_token", .{ .s = saved orelse "" } } };
        const opts: []const Opt = if (send_token) &with_token else with_token[0..3];
        switch (s.request(desktop_path, remote_iface, "SelectDevices", &.{ .{ .o = session.ptr }, .{ .dict = opts } }, t2, response_timeout_ns)) {
            .end => |e| {
                if (send_token and s.invalid_arg) {
                    if (dir) |d| clearToken(d);
                    send_token = false;
                    continue;
                }
                return e;
            },
            .msg => |m| {
                defer f.dbus_message_unref(m);
                const r = response(f, m) orelse return .{ .failed = "the portal sent a bad response" };
                // No dialog here: any code but 0 is a failure, not a decline.
                if (r.code != 0) return .{ .failed = no_start_reason };
            },
        }
        break;
    }
    // ScreenCast.SelectSources on the same session: absolute pointer motion
    // is given in a stream's coordinates, so one monitor is shared.
    {
        const t3 = s.token(&tb, "r");
        switch (s.request(desktop_path, screencast_iface, "SelectSources", &.{ .{ .o = session.ptr }, .{ .dict = &.{ .{ "handle_token", .{ .s = t3.ptr } }, .{ "types", .{ .u = 1 } }, .{ "multiple", .{ .b = false } } } } }, t3, response_timeout_ns)) {
            .end => |e| return e,
            .msg => |m| {
                defer f.dbus_message_unref(m);
                const r = response(f, m) orelse return .{ .failed = "the portal sent a bad response" };
                if (r.code != 0) return .{ .failed = no_start_reason };
            },
        }
    }
    // Start: shows the consent dialog unless the token restored the grant.
    const t4 = s.token(&tb, "r");
    switch (s.request(desktop_path, remote_iface, "Start", &.{ .{ .o = session.ptr }, .{ .s = "" }, .{ .dict = &.{.{ "handle_token", .{ .s = t4.ptr } }} } }, t4, consent_timeout_ns)) {
        .end => |e| return e,
        .msg => |m| {
            defer f.dbus_message_unref(m);
            const r = response(f, m) orelse return .{ .failed = "the portal sent a bad response" };
            // 1 is the user cancelling the dialog. 2 means it ended in some
            // other way: xdg-desktop-portal sends 2 when a backend call
            // fails, so that is retried later, not remembered as a decline.
            if (r.code == 1) return .denied;
            if (r.code != 0) return .{ .failed = no_start_reason };
            var new_token: ?[]const u8 = null;
            if (r.results) |d0| {
                var d = d0;
                while (d.next()) |e| {
                    var v = e.val;
                    if (std.mem.eql(u8, e.key, "restore_token")) {
                        new_token = getStr(f, &v, 's');
                    } else if (std.mem.eql(u8, e.key, "streams")) {
                        readStreams(f, &v, out);
                    }
                }
            }
            if (out.n_streams == 0) return .{ .failed = "the desktop portal shared no screen, so pointer positions cannot be sent" };
            // Tokens are single use: keep the new one, or none.
            if (dir) |dd| {
                if (new_token) |t| {
                    if (!saveToken(dd, t)) clearToken(dd);
                } else clearToken(dd);
            }
        },
    }
    return .active;
}

/// Start's `streams`: `a(ua{sv})` with position and size per stream.
fn readStreams(f: *const Fns, it: *Iter, out: *Session) void {
    if (f.dbus_message_iter_get_arg_type(it) != 'a') return;
    var arr: Iter = .{};
    f.dbus_message_iter_recurse(it, &arr);
    while (f.dbus_message_iter_get_arg_type(&arr) == 'r' and out.n_streams < max_streams) : (_ = f.dbus_message_iter_next(&arr)) {
        var st: Iter = .{};
        f.dbus_message_iter_recurse(&arr, &st);
        var s: Stream = .{ .node = getU32(f, &st) orelse continue };
        _ = f.dbus_message_iter_next(&st);
        if (Dict.init(f, &st)) |d0| {
            var d = d0;
            while (d.next()) |e| {
                var v = e.val;
                if (std.mem.eql(u8, e.key, "position")) {
                    if (getPair(f, &v)) |p| {
                        s.x = p[0];
                        s.y = p[1];
                    }
                } else if (std.mem.eql(u8, e.key, "size")) {
                    if (getPair(f, &v)) |p| {
                        s.w = p[0];
                        s.h = p[1];
                    }
                }
            }
        }
        out.streams[out.n_streams] = s;
        out.n_streams += 1;
    }
}

fn closeSession(f: *const Fns, s: *const Session) void {
    const m = f.dbus_message_new_method_call(bus_name, s.handle().ptr, session_iface, "Close") orelse return;
    defer f.dbus_message_unref(m);
    var err: DError = .{};
    f.dbus_error_init(&err);
    if (f.dbus_connection_send_with_reply_and_block(s.conn, m, 1000, &err)) |r| f.dbus_message_unref(r) else f.dbus_error_free(&err);
}

fn run(f: *const Fns) void {
    var s: Session = undefined;
    const out = establish(f, &s);
    switch (out) {
        .active => {
            sess = s;
            publish(.active);
        },
        .denied => {
            var buf: [token_max]u8 = undefined;
            var db: [1024]u8 = undefined;
            const t = if (tokenDir(&db)) |d| loadToken(d, &buf) orelse "" else "";
            @memcpy(denied_token[0..t.len], t);
            denied_token_len = t.len;
            publish(.denied);
        },
        // Nobody answered or the engine is closing: ask again next time.
        .timeout, .cancelled => publish(.idle),
        .failed => |r| {
            why = r;
            failed_at = nowNs();
            publish(.failed);
        },
        .missing => |r| {
            why = r;
            publish(.missing);
        },
    }
}

/// Starts the setup thread and waits at most `begin_wait_ns` for the
/// portal to answer CreateSession, so a missing portal is reported by this
/// call. The input that asked is never sent: `Unsupported` when there is no
/// portal, else `PermissionDenied`, with `reason()` saying what to do.
fn begin(f: *const Fns) backend.Error {
    cancel.store(false, .release);
    replied.store(false, .release);
    publish(.starting);
    const t = std.Thread.spawn(.{}, run, .{f}) catch {
        why = "could not start the portal thread";
        failed_at = nowNs();
        publish(.failed);
        return error.PermissionDenied;
    };
    t.detach();
    const t0 = nowNs();
    while (current() == .starting and !replied.load(.acquire) and nowNs() -| t0 < begin_wait_ns) sleepNs(50 * std.time.ns_per_us);
    return if (current() == .missing) error.Unsupported else error.PermissionDenied;
}

/// Whether the token file differs from when the dialog was declined.
fn tokenChanged() bool {
    var buf: [token_max]u8 = undefined;
    var db: [1024]u8 = undefined;
    const t = if (tokenDir(&db)) |d| loadToken(d, &buf) orelse "" else "";
    return !std.mem.eql(u8, t, denied_token[0..denied_token_len]);
}

/// Reads what the portal sent since the last call without blocking. False
/// when the session was closed (revoked by the user) or the bus went away.
fn pump(f: *const Fns) bool {
    if (f.dbus_connection_read_write(sess.conn, 0) == 0) return false;
    var alive = true;
    while (f.dbus_connection_pop_message(sess.conn)) |m| {
        if (isSignal(f, m, session_iface, "Closed", sess.handle())) alive = false;
        f.dbus_message_unref(m);
    }
    return alive;
}

fn dropSession(f: *const Fns, close: bool) void {
    if (close) closeSession(f, &sess);
    f.dbus_connection_close(sess.conn);
    f.dbus_connection_unref(sess.conn);
    publish(.idle);
}

/// Sends one input event through the portal session, starting one first
/// when there is none. Never waits for the consent dialog.
pub fn input(ev: backend.InputEvent) backend.Error!void {
    const f = load() orelse return error.Unsupported;
    switch (current()) {
        .active => {},
        .starting => return error.PermissionDenied,
        .idle => return begin(f),
        .denied => return if (tokenChanged()) begin(f) else error.PermissionDenied,
        .failed => return if (nowNs() -| failed_at >= retry_ns) begin(f) else error.PermissionDenied,
        .missing => return error.Unsupported,
    }
    refused = "";
    if (!pump(f)) {
        dropSession(f, false);
        return begin(f);
    }
    send(f, &sess, ev) catch |e| switch (e) {
        // The portal no longer knows the session (it restarted): start a
        // new one, restored from the token without a dialog.
        error.SessionGone => {
            dropSession(f, false);
            return begin(f);
        },
        else => |be| return be,
    };
}

/// Closes the portal session (and stops a setup in progress).
pub fn deinit() void {
    if (lib_state != .ok) return;
    const f = &lib_fns;
    if (current() == .starting) {
        cancel.store(true, .release);
        var waited: u64 = 0;
        while (current() == .starting and waited < 2 * std.time.ns_per_s) : (waited += 5 * std.time.ns_per_ms) sleepNs(5 * std.time.ns_per_ms);
    }
    if (current() == .active) dropSession(f, true);
}

// ---------------------------------------------------------------------------
// Input.

const btn_left: i32 = 0x110;
const btn_right: i32 = 0x111;
const btn_middle: i32 = 0x112;

/// D-Bus errors that mean the portal no longer knows the session: a
/// restarted xdg-desktop-portal answers "Invalid session" (AccessDenied),
/// and no Session.Closed is sent.
fn sessionGone(name: []const u8) bool {
    const gone = [_][]const u8{ ".AccessDenied", ".ServiceUnknown", ".UnknownObject", ".UnknownMethod", ".NameHasNoOwner", ".Disconnected" };
    for (gone) |g| if (std.mem.endsWith(u8, name, g)) return true;
    return false;
}

const SendError = backend.Error || error{SessionGone};

/// Sends the calls of one input event one at a time, each waiting for its
/// reply before the next goes out. xdg-desktop-portal runs RemoteDesktop
/// calls on a thread pool, so calls in flight together can reach the
/// compositor out of order, and a release that overtakes its press leaves
/// the key or button held. The portal passes a call on to its backend
/// before it replies, so waiting keeps the order all the way through.
/// After a failed call no more presses, motion or scrolling go out, but
/// every key and button that was pressed is still released.
const Sender = struct {
    f: *const Fns,
    s: *const Session,
    failed: bool = false,
    /// The last failed call got no answer in time, so it may still land.
    no_answer: bool = false,
    gone: bool = false,
    /// Keys and buttons pressed and not yet released, as kind << 32 | code.
    held: [8]u64 = undefined,
    n_held: usize = 0,

    fn call(x: *Sender, method: [*:0]const u8, args: []const Arg) bool {
        const f = x.f;
        const m = newCall(f, desktop_path, remote_iface, method, args) orelse {
            x.failed = true;
            return false;
        };
        defer f.dbus_message_unref(m);
        var err: DError = .{};
        f.dbus_error_init(&err);
        const reply = f.dbus_connection_send_with_reply_and_block(x.s.conn, m, notify_timeout_ms, &err) orelse {
            defer f.dbus_error_free(&err);
            const name = if (err.name) |n| std.mem.span(n) else "";
            x.failed = true;
            x.no_answer = std.mem.endsWith(u8, name, ".NoReply") or std.mem.endsWith(u8, name, ".Timeout");
            if (sessionGone(name)) x.gone = true;
            return false;
        };
        f.dbus_message_unref(reply);
        return true;
    }

    /// A press or release. A release goes out only for something this
    /// event pressed, even after a failure.
    fn change(x: *Sender, id: u64, down: bool, method: [*:0]const u8, args: []const Arg) void {
        if (down) {
            if (x.failed) return;
            if (x.n_held == x.held.len) {
                x.failed = true;
                return;
            }
            if (x.call(method, args) or x.no_answer) {
                x.held[x.n_held] = id;
                x.n_held += 1;
            }
            return;
        }
        const i = std.mem.indexOfScalar(u64, x.held[0..x.n_held], id) orelse return;
        x.n_held -= 1;
        x.held[i] = x.held[x.n_held];
        if (!x.gone) _ = x.call(method, args);
    }

    fn finish(x: *const Sender) SendError!void {
        if (x.gone) return error.SessionGone;
        if (x.failed) return error.ActionFailed;
    }

    fn motion(x: *Sender, p: StreamPoint) void {
        if (x.failed) return;
        _ = x.call("NotifyPointerMotionAbsolute", &.{ .{ .o = x.s.handle().ptr }, .{ .dict = &.{} }, .{ .u = p.node }, .{ .d = p.x }, .{ .d = p.y } });
    }

    fn button(x: *Sender, code: i32, down: bool) void {
        const id = (@as(u64, 1) << 32) | @as(u32, @bitCast(code));
        x.change(id, down, "NotifyPointerButton", &.{ .{ .o = x.s.handle().ptr }, .{ .dict = &.{} }, .{ .i = code }, .{ .u = @intFromBool(down) } });
    }

    fn axis(x: *Sender, which: u32, steps: i32) void {
        if (steps == 0 or x.failed) return;
        _ = x.call("NotifyPointerAxisDiscrete", &.{ .{ .o = x.s.handle().ptr }, .{ .dict = &.{} }, .{ .u = which }, .{ .i = steps } });
    }

    fn key(x: *Sender, sym: u32, down: bool) void {
        x.change(sym, down, "NotifyKeyboardKeysym", &.{ .{ .o = x.s.handle().ptr }, .{ .dict = &.{} }, .{ .i = @bitCast(sym) }, .{ .u = @intFromBool(down) } });
    }
};

fn point(s: *const Session, x: i32, y: i32) backend.Error!StreamPoint {
    return toStream(s.streams[0..s.n_streams], x, y) orelse error.ActionFailed;
}

fn lerp(a: i32, b: i32, i: usize, n: usize) i32 {
    const d = (@as(i64, b) - a) * @as(i64, @intCast(i));
    return @intCast(a + @divTrunc(d, @as(i64, @intCast(n))));
}

fn send(f: *const Fns, s: *const Session, ev: backend.InputEvent) SendError!void {
    var x: Sender = .{ .f = f, .s = s };
    switch (ev) {
        .move => |m| x.motion(try point(s, m.x, m.y)),
        .click => |c| {
            const p = try point(s, c.x, c.y);
            const code = switch (c.button) {
                .left => btn_left,
                .middle => btn_middle,
                .right => btn_right,
            };
            x.motion(p);
            for (0..@max(c.count, 1)) |_| {
                x.button(code, true);
                x.button(code, false);
            }
        },
        .drag => |d| {
            const steps = 8;
            // Every point is checked before anything is sent.
            var pts: [steps + 1]StreamPoint = undefined;
            pts[0] = try point(s, d.x, d.y);
            for (1..steps + 1) |i| pts[i] = try point(s, lerp(d.x, d.to_x, i, steps), lerp(d.y, d.to_y, i, steps));
            x.motion(pts[0]);
            x.button(btn_left, true);
            for (pts[1..]) |p| x.motion(p);
            x.button(btn_left, false);
        },
        .scroll => |sc| {
            // `dy > 0` is up; the portal's positive steps go down and right.
            x.motion(try point(s, sc.x, sc.y));
            x.axis(0, -std.math.clamp(sc.dy, -100, 100));
            x.axis(1, std.math.clamp(sc.dx, -100, 100));
        },
        .key => |k| {
            const sym = keyKeysym(k.key) orelse return error.ActionFailed;
            if (!keyTypable(k.key)) {
                refused = layout_reason;
                return error.Unsupported;
            }
            const mods = [4]struct { bool, u32 }{
                .{ k.mods.shift, 0xffe1 }, .{ k.mods.ctrl, 0xffe3 }, .{ k.mods.alt, 0xffe9 }, .{ k.mods.super, 0xffeb },
            };
            for (mods) |m| if (m[0]) x.key(m[1], true);
            x.key(sym, true);
            x.key(sym, false);
            var i: usize = mods.len;
            while (i > 0) {
                i -= 1;
                if (mods[i][0]) x.key(mods[i][1], false);
            }
        },
        .text => |t| {
            if (!std.unicode.utf8ValidateSlice(t)) return error.ActionFailed;
            // Nothing is sent when any character could be dropped.
            var check = std.unicode.Utf8View.initUnchecked(t).iterator();
            while (check.nextCodepoint()) |cp| if (!typable(cp)) {
                refused = layout_reason;
                return error.Unsupported;
            };
            var it = std.unicode.Utf8View.initUnchecked(t).iterator();
            while (it.nextCodepoint()) |cp| {
                const sym = textKeysym(cp);
                x.key(sym, true);
                x.key(sym, false);
            }
        },
    }
    return x.finish();
}

// ---------------------------------------------------------------------------
// Tests.

test "portal request and session paths from the unique name and token" {
    var buf: [256]u8 = undefined;
    try std.testing.expectEqualStrings("/org/freedesktop/portal/desktop/request/1_42/vouy_r7_1", handlePath(&buf, "request", ":1.42", "vouy_r7_1").?);
    try std.testing.expectEqualStrings("/org/freedesktop/portal/desktop/session/1_3_9/tok", handlePath(&buf, "session", ":1.3.9", "tok").?);
    var small: [20]u8 = undefined;
    try std.testing.expectEqual(@as(?[:0]const u8, null), handlePath(&small, "request", ":1.42", "t"));
}

test "portal keysyms for ASCII, Latin-1, other Unicode and named keys" {
    try std.testing.expectEqual(@as(u32, 'a'), textKeysym('a'));
    try std.testing.expectEqual(@as(u32, 'Z'), textKeysym('Z'));
    try std.testing.expectEqual(@as(u32, 0xe9), textKeysym(0xe9)); // é
    try std.testing.expectEqual(@as(u32, 0x010020ac), textKeysym(0x20ac)); // €
    try std.testing.expectEqual(@as(u32, 0x01000416), textKeysym(0x416)); // Ж
    try std.testing.expectEqual(@as(u32, 0xff0d), textKeysym('\n'));
    try std.testing.expectEqual(@as(u32, 0xff0d), keyKeysym("Enter").?);
    try std.testing.expectEqual(@as(u32, 0xff1b), keyKeysym("esc").?);
    try std.testing.expectEqual(@as(u32, 0xffc2), keyKeysym("f5").?);
    try std.testing.expectEqual(@as(u32, 'k'), keyKeysym("k").?);
    try std.testing.expectEqual(@as(u32, 0x010020ac), keyKeysym("€").?);
    try std.testing.expectEqual(@as(?u32, null), keyKeysym("nosuchkey"));
    try std.testing.expectEqual(@as(?u32, null), keyKeysym(""));
}

test "portal points map into stream coordinates" {
    const two = [_]Stream{ .{ .node = 40, .x = 0, .y = 0, .w = 1280, .h = 800 }, .{ .node = 44, .x = 1280, .y = 0, .w = 1920, .h = 1080 } };
    const a = toStream(&two, 1400, 300).?;
    try std.testing.expectEqual(@as(u32, 44), a.node);
    try std.testing.expectEqual(@as(f64, 120), a.x);
    try std.testing.expectEqual(@as(f64, 300), a.y);
    const b = toStream(&two, 10, 20).?;
    try std.testing.expectEqual(@as(u32, 40), b.node);
    try std.testing.expectEqual(@as(f64, 10), b.x);
    // Below the first monitor and left of the second: no stream shows it.
    try std.testing.expectEqual(@as(?StreamPoint, null), toStream(&two, 100, 900));
    try std.testing.expectEqual(@as(?StreamPoint, null), toStream(&two, -5, 10));
    try std.testing.expectEqual(@as(?StreamPoint, null), toStream(&two, std.math.maxInt(i32), std.math.minInt(i32)));
    // A stream without a size takes no point: the portal would reject
    // every absolute motion on it.
    const one = [_]Stream{.{ .node = 7, .x = 100, .y = 50 }};
    try std.testing.expectEqual(@as(?StreamPoint, null), toStream(&one, 105, 60));
    try std.testing.expectEqual(@as(?StreamPoint, null), toStream(&one, 99, 60));
    const mixed = [_]Stream{ .{ .node = 7, .x = 0, .y = 0, .h = 800 }, .{ .node = 8, .x = 0, .y = 0, .w = 640, .h = 480 } };
    try std.testing.expectEqual(@as(u32, 8), toStream(&mixed, 10, 10).?.node);
    try std.testing.expectEqual(@as(?StreamPoint, null), toStream(&.{}, 1, 1));
}

test "portal types only ASCII and control keys" {
    try std.testing.expect(typable('a') and typable('~') and typable(' ') and typable('\n') and typable('\t'));
    try std.testing.expect(!typable(0xe9) and !typable(0x20ac) and !typable(0x416) and !typable(0x7f));
    try std.testing.expect(keyTypable("enter") and keyTypable("f5") and keyTypable("k") and keyTypable("@"));
    try std.testing.expect(!keyTypable("\u{e9}") and !keyTypable("\u{20ac}"));
}

test "portal errors that mean the session is gone" {
    try std.testing.expect(sessionGone("org.freedesktop.DBus.Error.AccessDenied"));
    try std.testing.expect(sessionGone("org.freedesktop.DBus.Error.ServiceUnknown"));
    try std.testing.expect(!sessionGone("org.freedesktop.DBus.Error.Failed"));
    try std.testing.expect(!sessionGone("org.freedesktop.DBus.Error.NoReply"));
}

/// Permission bits of `path`, for the tests.
fn modeOf(path: [*:0]const u8) u32 {
    const linux = std.os.linux;
    var st: linux.Statx = undefined;
    if (linux.statx(linux.AT.FDCWD, path, 0, .{ .MODE = true }, &st) != 0) return 0xffff_ffff;
    return @as(u32, st.mode) & 0o777;
}

test "portal restore token file: 0600 in a 0700 directory, trimmed, replaced" {
    const E = struct {
        extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
    };
    var tmpl = "/tmp/vouy-portal-test-XXXXXX".*;
    const base = std.mem.span(E.mkdtemp(&tmpl) orelse return error.NoTempDir);
    var db: [256]u8 = undefined;
    const dir = try std.fmt.bufPrint(&db, "{s}/.vouy/glide", .{base});
    var buf: [token_max]u8 = undefined;
    try std.testing.expectEqual(@as(?[]const u8, null), loadToken(dir, &buf));
    try std.testing.expect(saveToken(dir, "3f1c-token-A"));
    try std.testing.expectEqualStrings("3f1c-token-A", loadToken(dir, &buf).?);
    try std.testing.expect(saveToken(dir, "token-B"));
    try std.testing.expectEqualStrings("token-B", loadToken(dir, &buf).?);
    try std.testing.expect(!saveToken(dir, "has space"));
    try std.testing.expect(!saveToken(dir, ""));

    var pb: [300]u8 = undefined;
    try std.testing.expectEqual(@as(u32, 0o600), modeOf(pathZ(&pb, dir, "portal-token").?));
    const dz = try std.fmt.bufPrintSentinel(&pb, "{s}", .{dir}, 0);
    try std.testing.expectEqual(@as(u32, 0o700), modeOf(dz));

    clearToken(dir);
    try std.testing.expectEqual(@as(?[]const u8, null), loadToken(dir, &buf));
    _ = std.c.rmdir(dz);
    const parent = try std.fmt.bufPrintSentinel(&pb, "{s}/.vouy", .{base}, 0);
    _ = std.c.rmdir(parent);
    const bz = try std.fmt.bufPrintSentinel(&pb, "{s}", .{base}, 0);
    _ = std.c.rmdir(bz);
}

// End to end against a fake portal on a private session bus. The runner
// (outside the repository) starts dbus-daemon and the fake, then runs this
// test with GLIDE_PORTAL_PHASE = approve, restore, deny, fail and missing
// (the last on a second bus with no portal), HOME set to a scratch
// directory and XDG_SESSION_TYPE=wayland. GLIDE_PORTAL_MODE names the
// fake's mode file.
test "live: Wayland input through the portal (fake portal)" {
    if (std.c.getenv("GLIDE_PORTAL_TEST") == null) return error.SkipZigTest;
    const t = std.testing;
    const linux = @import("linux.zig");
    const phase = std.mem.span(std.c.getenv("GLIDE_PORTAL_PHASE") orelse "approve");
    const log_path = std.c.getenv("GLIDE_PORTAL_LOG") orelse return error.NoLogPath;
    try t.expect(x11.isWayland());
    consent_timeout_ns = 10 * std.time.ns_per_s;
    var db: [1024]u8 = undefined;
    const dir = tokenDir(&db) orelse return error.NoHome;
    var tb: [token_max]u8 = undefined;

    if (std.mem.eql(u8, phase, "missing")) {
        // No portal on this bus: `probe` reports no input, the first input
        // says why, with no dialog promised, and so does every later one.
        const tb0 = nowNs();
        try t.expect(!onBus());
        const bus_ms = msSince(tb0);
        try t.expect(!linux.probe().input);
        const t0 = nowNs();
        try t.expectError(error.Unsupported, linux.input(.{ .click = .{ .x = 1500, .y = 500 } }));
        const first_ms = msSince(t0);
        try t.expectEqual(Status.missing, current());
        try t.expect(std.mem.indexOf(u8, linux.probe().reason, "no desktop portal") != null);
        try t.expectError(error.Unsupported, linux.input(.{ .text = "x" }));
        try t.expect(!linux.probe().input);
        std.debug.print("portal missing: bus check {d:.2} ms, first call {d:.2} ms\n", .{ bus_ms, first_ms });
        return;
    }
    if (std.mem.eql(u8, phase, "fail")) {
        // Start answers 2 (a backend call failed): not a decline. The
        // engine waits retry_ns, then sets up a new session.
        const mode_path = std.c.getenv("GLIDE_PORTAL_MODE") orelse return error.NoModePath;
        try t.expectError(error.PermissionDenied, linux.input(.{ .click = .{ .x = 1500, .y = 500 } }));
        try waitFor(.failed);
        try t.expectEqualStrings(no_start_reason, reason().?);
        const creates = test_creates;
        try t.expectError(error.PermissionDenied, linux.input(.{ .text = "x" }));
        try t.expectEqual(creates, test_creates);
        try writeFile(mode_path, "approve 0\n");
        retry_ns = 0;
        try t.expectError(error.PermissionDenied, linux.input(.{ .text = "x" }));
        try waitFor(.active);
        try t.expectEqual(creates + 1, test_creates);
        const tc = nowNs();
        try linux.input(.{ .click = .{ .x = 1500, .y = 500 } });
        std.debug.print("portal fail: retried after Start answered 2, click {d:.2} ms\n", .{msSince(tc)});
        deinit();
        const log = try readLog(log_path);
        defer t.allocator.free(log);
        try expectInOrder(log, &.{ "CreateSession", "consent asked fail", "Session.Close own", "CreateSession", "consent asked approve", "issued token=", "NotifyPointerButton button=0x110 state=0", "Session.Close own" });
        try t.expect(std.mem.indexOf(u8, log, "error") == null);
        return;
    }

    if (std.mem.eql(u8, phase, "approve")) {
        const E = struct {
            extern "c" fn setenv([*:0]const u8, [*:0]const u8, c_int) c_int;
            extern "c" fn unsetenv([*:0]const u8) c_int;
        };
        // Before any input: `input` is true, since a portal is on the bus,
        // and with no AT-SPI here the tree's reason comes first. The off
        // switch refuses without starting a session.
        const p = linux.probe();
        try t.expect(p.input);
        try t.expect(onBus());
        try t.expect(p.reason.len > 0);
        _ = E.setenv("VOUY_GLIDE_PORTAL", "0", 1);
        try t.expectError(error.Unsupported, linux.input(.{ .text = "x" }));
        _ = E.unsetenv("VOUY_GLIDE_PORTAL");
        try t.expectEqual(Status.idle, current());
    }
    // The first input starts the session and returns at once.
    var t0 = nowNs();
    try t.expectError(error.PermissionDenied, linux.input(.{ .click = .{ .x = 1500, .y = 500 } }));
    const first_ms = msSince(t0);
    try t.expect(first_ms < 50);
    try t.expect(current() == .starting or std.mem.eql(u8, phase, "restore"));

    if (std.mem.eql(u8, phase, "deny")) {
        try waitFor(.denied);
        try t.expectEqualStrings(denied_reason, reason().?);
        try t.expectError(error.PermissionDenied, linux.input(.{ .text = "x" }));
        try t.expectEqualStrings(denied_reason, linux.probe().reason);
        // The portal is there, so `input` stays true; the reason says why
        // it cannot go through.
        try t.expect(linux.probe().input);
        // Not asked again: no new session, and the call returns at once.
        const creates = test_creates;
        t0 = nowNs();
        try t.expectError(error.PermissionDenied, linux.input(.{ .click = .{ .x = 1500, .y = 500 } }));
        const again_ms = msSince(t0);
        try t.expect(again_ms < 5);
        try t.expectEqual(creates, test_creates);
        try t.expectEqual(Status.denied, current());
        // A new restore token (from another run) lifts the memory.
        try t.expect(saveToken(dir, "token_from_elsewhere"));
        try t.expectError(error.PermissionDenied, linux.input(.{ .text = "x" }));
        try t.expectEqual(Status.starting, current());
        try waitFor(.denied);
        try t.expectEqual(creates + 1, test_creates);
        // A token the portal rejects (not [A-Za-z0-9_] or a UUID) is
        // deleted, and the dialog is shown without it.
        try t.expect(saveToken(dir, "token-from-elsewhere"));
        try t.expectError(error.PermissionDenied, linux.input(.{ .text = "x" }));
        try waitFor(.denied);
        try t.expectEqual(creates + 2, test_creates);
        try t.expectEqual(@as(?[]const u8, null), loadToken(dir, &tb));
        std.debug.print("portal deny: first call {d:.2} ms, call after decline {d:.3} ms\n", .{ first_ms, again_ms });
        const log = try readLog(log_path);
        defer t.allocator.free(log);
        try expectInOrder(log, &.{
            "CreateSession",
            "consent asked deny",
            "CreateSession",
            "restore_token=token_from_elsewhere",
            "consent asked deny",
            "CreateSession",
            "restore_token=token-from-elsewhere",
            "error Restore token is not valid",
            "SelectDevices types=3 persist_mode=2 restore_token=-",
            "consent asked deny",
        });
        try t.expect(std.mem.indexOf(u8, log, "Notify") == null);
        return;
    }

    if (std.mem.eql(u8, phase, "approve")) {
        // A call made while the dialog is open returns at once, and the
        // engine's reason says what to do.
        t0 = nowNs();
        try t.expectError(error.PermissionDenied, linux.input(.{ .text = "early" }));
        const pending_ms = msSince(t0);
        try t.expect(pending_ms < 5);
        try t.expectEqual(Status.starting, current());
        try t.expectEqualStrings(pending_reason, linux.probe().reason);
        std.debug.print("portal approve: first call {d:.2} ms, call while pending {d:.3} ms\n", .{ first_ms, pending_ms });
    }
    try waitFor(.active);

    t0 = nowNs();
    try linux.input(.{ .move = .{ .x = 1400, .y = 300 } });
    const move_ms = msSince(t0);
    t0 = nowNs();
    try linux.input(.{ .click = .{ .x = 1500, .y = 500 } });
    const click_ms = msSince(t0);
    std.debug.print("portal {s}: move {d:.2} ms, click {d:.2} ms\n", .{ phase, move_ms, click_ms });

    if (std.mem.eql(u8, phase, "approve")) {
        try linux.input(.{ .click = .{ .x = 2000, .y = 1000, .button = .right } });
        // Not on the shared monitor: refused, nothing sent.
        try t.expectError(error.ActionFailed, linux.input(.{ .click = .{ .x = 100, .y = 100 } }));
        try linux.input(.{ .scroll = .{ .x = 1300, .y = 10, .dy = 2 } });
        // Characters that may not be on the keyboard layout are refused
        // with a reason, and nothing is sent.
        try t.expectError(error.Unsupported, linux.input(.{ .text = "aé€\n" }));
        try t.expectEqualStrings(layout_reason, linux.probe().reason);
        try t.expectError(error.Unsupported, linux.input(.{ .key = .{ .key = "€" } }));
        t0 = nowNs();
        try linux.input(.{ .text = "aB@\n" });
        const text_ms = msSince(t0);
        try t.expectEqual(@as(?[]const u8, null), reason());
        try linux.input(.{ .key = .{ .key = "a", .mods = .{ .ctrl = true } } });
        std.debug.print("portal approve: text of 4 characters (8 calls) {d:.2} ms\n", .{text_ms});
        // A window at 0,0 that does not fill the screen reports
        // window-relative positions: pointer input is refused with a
        // reason, keys still go through.
        linux.noteWaylandWindow(.{ .w = 800, .h = 600 }, .{ .w = 3200, .h = 1080 });
        try t.expectError(error.Unsupported, linux.input(.{ .click = .{ .x = 1500, .y = 500 } }));
        try t.expectEqualStrings(linux.window_relative_reason, linux.probe().reason);
        try linux.input(.{ .key = .{ .key = "tab" } });
        linux.noteWaylandWindow(.{ .x = 1300, .y = 40, .w = 800, .h = 600 }, .{ .w = 3200, .h = 1080 });
    }
    if (std.mem.eql(u8, phase, "restore")) {
        // The portal restarts and forgets the session without a signal:
        // the next input gets "Invalid session", starts again (restored by
        // the token, no dialog) and returns at once.
        try fakeControl("Forget");
        try t.expectError(error.PermissionDenied, linux.input(.{ .click = .{ .x = 1700, .y = 700 } }));
        try waitFor(.active);
        try linux.input(.{ .click = .{ .x = 1700, .y = 700 } });
        // The user stops sharing: the next input notices Session.Closed,
        // starts again (restored by the token, no dialog) and returns at once.
        try fakeControl("Revoke");
        sleepNs(20 * std.time.ns_per_ms);
        try t.expectError(error.PermissionDenied, linux.input(.{ .click = .{ .x = 1500, .y = 500 } }));
        try waitFor(.active);
        try linux.input(.{ .click = .{ .x = 1600, .y = 600, .button = .middle } });
    }
    const saved = loadToken(dir, &tb) orelse return error.NoTokenSaved;
    deinit();
    try t.expectEqual(Status.idle, current());

    const log = try readLog(log_path);
    defer t.allocator.free(log);
    // The token on disk is the one the portal issued last.
    var want_buf: [token_max + 16]u8 = undefined;
    try t.expect(std.mem.indexOf(u8, log, try std.fmt.bufPrint(&want_buf, "issued token={s}", .{saved})) != null);
    if (std.mem.eql(u8, phase, "restore")) {
        try expectInOrder(log, &.{
            "CreateSession",
            "SelectDevices types=3 persist_mode=2 restore_token=tok_",
            "SelectSources types=1 multiple=False",
            "Start devices=True sources=True",
            "consent restored",
            "issued token=",
            "NotifyPointerMotionAbsolute stream=44 x=220 y=500",
            "NotifyPointerButton button=0x110 state=1",
            "NotifyPointerButton button=0x110 state=0",
            "forget no signal",
            "error Invalid session",
            "CreateSession",
            "consent restored",
            "issued token=",
            "NotifyPointerMotionAbsolute stream=44 x=420 y=700",
            "NotifyPointerButton button=0x110 state=1",
            "NotifyPointerButton button=0x110 state=0",
            "revoke Session.Closed",
            "CreateSession",
            "consent restored",
            "NotifyPointerMotionAbsolute stream=44 x=320 y=600",
            "NotifyPointerButton button=0x112 state=1",
            "NotifyPointerButton button=0x112 state=0",
            "Session.Close own",
        });
        try t.expect(std.mem.indexOf(u8, log, "consent asked") == null);
        try t.expect(std.mem.indexOf(u8, log, "overlap") == null);
        // The refused click after the restart sent nothing but its motion.
        try t.expectEqual(@as(usize, 1), std.mem.count(u8, log, "error"));
        return;
    }
    try expectInOrder(log, &.{
        "CreateSession handle_token=vouy_r",
        "SelectDevices types=3 persist_mode=2 restore_token=-",
        "SelectSources types=1 multiple=False",
        "Start devices=True sources=True parent=''",
        "consent asked approve",
        "issued token=",
        "NotifyPointerMotionAbsolute stream=44 x=120 y=300",
        "NotifyPointerMotionAbsolute stream=44 x=220 y=500",
        "NotifyPointerButton button=0x110 state=1",
        "NotifyPointerButton button=0x110 state=0",
        "NotifyPointerMotionAbsolute stream=44 x=720 y=1000",
        "NotifyPointerButton button=0x111 state=1",
        "NotifyPointerButton button=0x111 state=0",
        "NotifyPointerMotionAbsolute stream=44 x=20 y=10",
        "NotifyPointerAxisDiscrete axis=0 steps=-2",
        "NotifyKeyboardKeysym keysym=0x61 state=1",
        "NotifyKeyboardKeysym keysym=0x61 state=0",
        "NotifyKeyboardKeysym keysym=0x42 state=1",
        "NotifyKeyboardKeysym keysym=0x42 state=0",
        "NotifyKeyboardKeysym keysym=0x40 state=1",
        "NotifyKeyboardKeysym keysym=0x40 state=0",
        "NotifyKeyboardKeysym keysym=0xff0d state=1",
        "NotifyKeyboardKeysym keysym=0xff0d state=0",
        "NotifyKeyboardKeysym keysym=0xffe3 state=1",
        "NotifyKeyboardKeysym keysym=0x61 state=1",
        "NotifyKeyboardKeysym keysym=0x61 state=0",
        "NotifyKeyboardKeysym keysym=0xffe3 state=0",
        "NotifyKeyboardKeysym keysym=0xff09 state=1",
        "NotifyKeyboardKeysym keysym=0xff09 state=0",
        "Session.Close own",
    });
    // Exactly the calls above: no motion for the refused click, no keys
    // for the refused text, no errors and no overlapping Notify calls.
    try t.expectEqual(@as(usize, 4), std.mem.count(u8, log, "NotifyPointerMotionAbsolute"));
    try t.expectEqual(@as(usize, 4), std.mem.count(u8, log, "NotifyPointerButton"));
    try t.expectEqual(@as(usize, 14), std.mem.count(u8, log, "NotifyKeyboardKeysym"));
    try t.expect(std.mem.indexOf(u8, log, "error") == null);
}

/// Calls a control method of the fake portal.
fn fakeControl(method: [*:0]const u8) !void {
    const f = load().?;
    var err: DError = .{};
    f.dbus_error_init(&err);
    const conn = f.dbus_bus_get_private(0, &err) orelse return error.NoBus;
    defer {
        f.dbus_connection_close(conn);
        f.dbus_connection_unref(conn);
    }
    const m = newCall(f, desktop_path, "org.vouy.FakePortal", method, &.{}).?;
    defer f.dbus_message_unref(m);
    f.dbus_message_unref(f.dbus_connection_send_with_reply_and_block(conn, m, 1000, &err) orelse {
        f.dbus_error_free(&err);
        return error.NoFakeControl;
    });
}

fn writeFile(path: [*:0]const u8, data: []const u8) !void {
    const fd = std.c.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, @as(std.c.mode_t, 0o644));
    if (fd < 0) return error.NoFile;
    defer _ = std.c.close(fd);
    if (std.c.write(fd, data.ptr, data.len) != data.len) return error.ShortWrite;
}

fn msSince(t0: u64) f64 {
    return @as(f64, @floatFromInt(nowNs() - t0)) / std.time.ns_per_ms;
}

fn waitFor(want: Status) !void {
    var waited: u64 = 0;
    while (current() != want) : (waited += 5 * std.time.ns_per_ms) {
        if (waited > 8 * std.time.ns_per_s) {
            std.debug.print("portal status {s}, wanted {s} ({s})\n", .{ @tagName(current()), @tagName(want), reason() orelse "" });
            return error.PortalTimeout;
        }
        sleepNs(5 * std.time.ns_per_ms);
    }
}

fn readLog(path: [*:0]const u8) ![]u8 {
    const fd = std.c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return error.NoLog;
    defer _ = std.c.close(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(std.testing.allocator);
    var buf: [4096]u8 = undefined;
    while (true) {
        const r = std.c.read(fd, &buf, buf.len);
        if (r <= 0) break;
        try out.appendSlice(std.testing.allocator, buf[0..@intCast(r)]);
    }
    return out.toOwnedSlice(std.testing.allocator);
}

fn expectInOrder(log: []const u8, parts: []const []const u8) !void {
    var at: usize = 0;
    for (parts) |p| {
        const i = std.mem.indexOfPos(u8, log, at, p) orelse {
            std.debug.print("portal log is missing \"{s}\" after byte {d}:\n{s}\n", .{ p, at, log });
            return error.LogMismatch;
        };
        at = i + p.len;
    }
}
