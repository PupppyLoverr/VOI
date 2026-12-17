//! Synthetic input on X11 through XTest (libX11 + libXtst opened with
//! `std.DynLib`). Used for "live" mode and as the fallback when an element
//! cannot be driven through AT-SPI. Wayland sessions have no global input
//! injection without a portal: XTest through XWayland reaches only X11
//! clients, so there (XDG_SESSION_TYPE=wayland, or WAYLAND_DISPLAY set) this
//! returns `Unsupported` even when DISPLAY is set, and the app falls back to
//! its portal path.

const std = @import("std");
const backend = @import("../backend.zig");
const dom = @import("../dom.zig");
const dl = @import("linux_dl.zig");

const Display = opaque {};
const KeySym = c_ulong;
const no_symbol: KeySym = 0;

const Fns = struct {
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,
    XStringToKeysym: *const fn ([*:0]const u8) callconv(.c) KeySym,
    XDisplayKeycodes: *const fn (*Display, *c_int, *c_int) callconv(.c) c_int,
    XGetKeyboardMapping: *const fn (*Display, u8, c_int, *c_int) callconv(.c) ?[*]KeySym,
    XChangeKeyboardMapping: *const fn (*Display, c_int, c_int, [*]const KeySym, c_int) callconv(.c) c_int,
    XFree: *const fn (?*anyopaque) callconv(.c) c_int,
    XDefaultScreen: *const fn (*Display) callconv(.c) c_int,
    XDisplayWidth: *const fn (*Display, c_int) callconv(.c) c_int,
    XDisplayHeight: *const fn (*Display, c_int) callconv(.c) c_int,
    XTestQueryExtension: *const fn (*Display, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
    XTestFakeMotionEvent: *const fn (*Display, c_int, c_int, c_int, c_ulong) callconv(.c) c_int,
    XTestFakeButtonEvent: *const fn (*Display, c_uint, c_int, c_ulong) callconv(.c) c_int,
    XTestFakeKeyEvent: *const fn (*Display, c_uint, c_int, c_ulong) callconv(.c) c_int,
    XDefaultRootWindow: *const fn (*Display) callconv(.c) c_ulong,
    XInternAtom: *const fn (*Display, [*:0]const u8, c_int) callconv(.c) c_ulong,
    XGetWindowProperty: *const fn (*Display, c_ulong, c_ulong, c_long, c_long, c_int, c_ulong, *c_ulong, *c_int, *c_ulong, *c_ulong, *?[*]u8) callconv(.c) c_int,
    XkbGetState: *const fn (*Display, c_uint, *XkbState) callconv(.c) c_int,
    XkbLockGroup: *const fn (*Display, c_uint, c_uint) callconv(.c) c_int,
    XkbLockModifiers: *const fn (*Display, c_uint, c_uint, c_uint) callconv(.c) c_int,
    XSetErrorHandler: *const fn (ErrorHandler) callconv(.c) ErrorHandler,
    XChangeProperty: *const fn (*Display, c_ulong, c_ulong, c_ulong, c_int, c_int, [*]const u8, c_int) callconv(.c) c_int,
    XDeleteProperty: *const fn (*Display, c_ulong, c_ulong) callconv(.c) c_int,
    // Window geometry, for the HiDPI scale (optional: never fails the table).
    XQueryTree: ?*const fn (*Display, c_ulong, *c_ulong, *c_ulong, *?[*]c_ulong, *c_uint) callconv(.c) c_int,
    XGetWindowAttributes: ?*const fn (*Display, c_ulong, *WindowAttributes) callconv(.c) c_int,
    XTranslateCoordinates: ?*const fn (*Display, c_ulong, c_ulong, c_int, c_int, *c_int, *c_int, *c_ulong) callconv(.c) c_int,
    // XSETTINGS owner, for the scale GTK takes from Gdk/WindowScalingFactor.
    XGetSelectionOwner: ?*const fn (*Display, c_ulong) callconv(.c) c_ulong,
    // The window keys go to without a window manager (`focusPid`).
    XGetInputFocus: ?*const fn (*Display, *c_ulong, *c_int) callconv(.c) c_int,
    XQueryPointer: ?*const fn (*Display, c_ulong, *c_ulong, *c_ulong, *c_int, *c_int, *c_int, *c_int, *c_uint) callconv(.c) c_int,
};

/// XWindowAttributes from Xlib.h.
pub const WindowAttributes = extern struct {
    x: c_int,
    y: c_int,
    width: c_int,
    height: c_int,
    border_width: c_int,
    depth: c_int,
    visual: ?*anyopaque,
    root: c_ulong,
    class: c_int,
    bit_gravity: c_int,
    win_gravity: c_int,
    backing_store: c_int,
    backing_planes: c_ulong,
    backing_pixel: c_ulong,
    save_under: c_int,
    colormap: c_ulong,
    map_installed: c_int,
    map_state: c_int,
    all_event_masks: c_long,
    your_event_mask: c_long,
    do_not_propagate_mask: c_long,
    override_redirect: c_int,
    screen: ?*anyopaque,
};

const ErrorHandler = ?*const fn (*Display, *anyopaque) callconv(.c) c_int;

/// Xlib's default error handler exits the process, and the handler is
/// process-wide. Reads of windows that may have just closed (BadWindow) are
/// expected here, so every X module installs an equivalent no-op handler
/// when it opens its display and never restores the old one: a save and
/// restore pair on one thread could put the default back while another
/// thread (the overlay) relies on the no-op.
fn ignoreXError(_: *Display, _: *anyopaque) callconv(.c) c_int {
    return 0;
}

/// XkbStateRec from XKBstr.h.
const XkbState = extern struct {
    group: u8,
    locked_group: u8,
    base_group: u16,
    latched_group: u16,
    mods: u8,
    base_mods: u8,
    latched_mods: u8,
    locked_mods: u8,
    compat_state: u8,
    grab_mods: u8,
    compat_grab_mods: u8,
    lookup_mods: u8,
    compat_lookup_mods: u8,
    ptr_buttons: u16,
};
const xkb_use_core_kbd: c_uint = 0x0100;
const lock_mask: c_uint = 1 << 1;

const X = struct {
    f: Fns,
    dpy: *Display,
    min_code: c_int,
    max_code: c_int,
    xtest: bool,
};

/// Libraries and display are tried once; failures are permanent.
var state: enum { untried, ok, no_libs, no_display } = .untried;
var conn: X = undefined;

/// Keycodes remapped to keysyms the layout lacks (xdotool's technique).
/// XSync only says the server has queued the events; the client translates
/// them later, through the keymap as it is then. So a scratch keycode is
/// never remapped or restored until `settle_ns` after its last use: a later
/// batch reuses the mappings it finds, a batch with more distinct characters
/// than spare keycodes pauses before recycling them, and the keycodes go back
/// to NoSymbol only at a batch that starts after `restore_ns`.
var scratch: [64]struct { code: u8, sym: KeySym } = undefined;
var scratch_n: usize = 0;
/// Monotonic time of the last batch that typed through a scratch keycode.
var scratch_used_ns: u64 = 0;
const settle_ns: u64 = 100 * std.time.ns_per_ms;
const restore_ns: u64 = 1000 * std.time.ns_per_ms;

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) *% std.time.ns_per_s +% @as(u64, @intCast(ts.nsec));
}

fn sleepNs(ns: u64) void {
    var ts: std.c.timespec = .{ .sec = @intCast(ns / std.time.ns_per_s), .nsec = @intCast(ns % std.time.ns_per_s) };
    _ = std.c.nanosleep(&ts, null);
}

/// Whether this is a Wayland session, where XTest reaches XWayland clients
/// only and native windows never see the events.
fn waylandSession(session_type: ?[]const u8, wayland_display: ?[]const u8) bool {
    if (session_type) |t| if (std.ascii.eqlIgnoreCase(t, "wayland")) return true;
    return wayland_display != null and wayland_display.?.len > 0;
}

fn envSlice(name: [*:0]const u8) ?[]const u8 {
    return if (std.c.getenv(name)) |v| std.mem.span(v) else null;
}

fn onWayland() bool {
    return waylandSession(envSlice("XDG_SESSION_TYPE"), envSlice("WAYLAND_DISPLAY"));
}

/// Whether this is a Wayland session (see `waylandSession`).
pub fn isWayland() bool {
    return onWayland();
}

/// Why `connect` failed, for `probe`.
pub fn unavailableReason() []const u8 {
    if (std.c.getenv("DISPLAY") == null) {
        return if (std.c.getenv("WAYLAND_DISPLAY") != null)
            "Wayland without XWayland: synthetic input uses the portal fallback"
        else
            "no X display: synthetic input is unavailable";
    }
    if (onWayland()) return "Wayland session: XTest reaches only XWayland windows, synthetic input needs the portal";
    return switch (state) {
        .no_libs => "libXtst.so.6 not found: install libxtst6 for synthetic input",
        .no_display => "cannot open the X display: synthetic input is unavailable",
        else => "the X server lacks the XTest extension: synthetic input is unavailable",
    };
}

/// Opens the X display once, only when DISPLAY is set.
fn display() ?*X {
    if (state == .untried) {
        state = .no_display;
        if (std.c.getenv("DISPLAY") == null) return null;
        state = .no_libs;
        var libs: [2]std.DynLib = undefined;
        libs[0] = dl.open(&.{ "libX11.so.6", "libX11.so" }) orelse return null;
        libs[1] = dl.open(&.{ "libXtst.so.6", "libXtst.so" }) orelse return null;
        const f = dl.bind(Fns, &libs) orelse return null;
        state = .no_display;
        const dpy = f.XOpenDisplay(null) orelse return null;
        _ = f.XSetErrorHandler(&ignoreXError);
        var a: c_int = 0;
        var b: c_int = 0;
        var c: c_int = 0;
        var d: c_int = 0;
        var lo: c_int = 8;
        var hi: c_int = 255;
        _ = f.XDisplayKeycodes(dpy, &lo, &hi);
        conn = .{ .f = f, .dpy = dpy, .min_code = lo, .max_code = hi, .xtest = f.XTestQueryExtension(dpy, &a, &b, &c, &d) != 0 };
        state = .ok;
    }
    return if (state == .ok) &conn else null;
}

/// The display, when it can take synthetic input.
pub fn connect() backend.Error!*X {
    if (onWayland()) return error.Unsupported;
    const x = display() orelse return error.Unsupported;
    return if (x.xtest) x else error.Unsupported;
}

/// The X screen size, when a display is open.
pub fn screenSize() ?dom.Rect {
    const x = display() orelse return null;
    const s = x.f.XDefaultScreen(x.dpy);
    return .{ .w = x.f.XDisplayWidth(x.dpy, s), .h = x.f.XDisplayHeight(x.dpy, s) };
}

/// The window manager's view of the focused X11 window (EWMH).
pub const Active = union(enum) {
    /// No display, no EWMH window manager, or no window focused.
    unknown,
    /// A focused window that does not say whose it is (_NET_WM_PID).
    no_pid,
    pid: i32,
};

/// One CARDINAL/WINDOW value of a 32-bit property, when set.
fn prop32(x: *X, win: c_ulong, atom_name: [*:0]const u8) ?c_ulong {
    const atom = x.f.XInternAtom(x.dpy, atom_name, 1);
    if (atom == 0) return null;
    var kind: c_ulong = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: ?[*]u8 = null;
    // AnyPropertyType is 0; Success is 0.
    if (x.f.XGetWindowProperty(x.dpy, win, atom, 0, 1, 0, 0, &kind, &format, &n, &after, &data) != 0) return null;
    const d = data orelse return null;
    defer _ = x.f.XFree(d);
    if (format != 32 or n < 1) return null;
    // Format-32 data comes back as an array of C longs.
    return @as([*]align(1) const c_ulong, @ptrCast(d))[0];
}

/// The pid of the X window that takes key input when no window manager
/// names an active window: the input focus window, or under PointerRoot
/// focus the top-level window under the pointer, walked up to the first
/// window with _NET_WM_PID. A few round trips; null on Wayland or when no
/// window says whose it is.
pub fn focusPid() ?i64 {
    if (onWayland()) return null;
    const x = display() orelse return null;
    const f = x.f;
    const get_focus = f.XGetInputFocus orelse return null;
    const query_pointer = f.XQueryPointer orelse return null;
    const query_tree = f.XQueryTree orelse return null;
    // Installed for good, never restored (see `ignoreXError`).
    _ = f.XSetErrorHandler(&ignoreXError);
    const root = f.XDefaultRootWindow(x.dpy);
    var win: c_ulong = 0;
    var revert: c_int = 0;
    _ = get_focus(x.dpy, &win, &revert);
    // None (0): keys go nowhere. PointerRoot (1): to the window under the
    // pointer.
    if (win == 0) return null;
    if (win == 1 or win == root) {
        var r: c_ulong = 0;
        var child: c_ulong = 0;
        var rx: c_int = 0;
        var ry: c_int = 0;
        var wx: c_int = 0;
        var wy: c_int = 0;
        var m: c_uint = 0;
        if (query_pointer(x.dpy, root, &r, &child, &rx, &ry, &wx, &wy, &m) == 0 or child == 0) return null;
        win = child;
    }
    var depth: usize = 0;
    while (win != 0 and win != root and depth < 16) : (depth += 1) {
        if (prop32(x, win, "_NET_WM_PID")) |pid| return @intCast(pid & 0x7fffffff);
        var r: c_ulong = 0;
        var parent: c_ulong = 0;
        var kids: ?[*]c_ulong = null;
        var count: c_uint = 0;
        if (query_tree(x.dpy, win, &r, &parent, &kids, &count) == 0) return null;
        if (kids) |k| _ = f.XFree(k);
        win = parent;
    }
    return null;
}

/// The pid behind _NET_ACTIVE_WINDOW, read when AT-SPI shows no active
/// window, to tell whether the focused window belongs to another app.
pub fn activeWindow() Active {
    // Under Wayland the XWayland root names only X11 windows, and may keep
    // naming one after a native window took the focus.
    if (onWayland()) return .unknown;
    const x = display() orelse return .unknown;
    // _NET_ACTIVE_WINDOW can name a window that just closed. Reading its
    // property then fails with BadWindow, which the no-op handler installed
    // in `display` swallows (set again here in case the app replaced it).
    _ = x.f.XSetErrorHandler(&ignoreXError);
    const win = prop32(x, x.f.XDefaultRootWindow(x.dpy), "_NET_ACTIVE_WINDOW") orelse return .unknown;
    if (win == 0) return .unknown;
    const pid = prop32(x, win, "_NET_WM_PID") orelse return .no_pid;
    return .{ .pid = @intCast(pid & 0x7fffffff) };
}

/// One mapped top-level X window of an app, in device pixels: the client
/// area, and the frame a reparenting window manager draws around it (title
/// bar and borders, from _NET_FRAME_EXTENTS; equal to `client` without one).
/// GTK 3 reports a server-decorated window's AT-SPI extents with the frame.
pub const PidWindow = struct { client: dom.Rect, frame: dom.Rect };

/// The mapped top-level X windows whose _NET_WM_PID is `pid`, at most
/// `out.len`. Reads _NET_CLIENT_LIST, or without a window manager the
/// root's children and grandchildren.
pub fn windowsOfPid(pid: i64, out: []PidWindow) []PidWindow {
    if (onWayland() or pid <= 0) return out[0..0];
    const x = display() orelse return out[0..0];
    const f = x.f;
    if (f.XQueryTree == null or f.XGetWindowAttributes == null or f.XTranslateCoordinates == null) return out[0..0];
    // A listed window can close while it is read (BadWindow).
    _ = f.XSetErrorHandler(&ignoreXError);
    const root = f.XDefaultRootWindow(x.dpy);
    var n: usize = 0;
    var list: [256]c_ulong = undefined;
    const clients = propWindows(x, root, "_NET_CLIENT_LIST", &list);
    if (clients.len > 0) {
        for (clients) |w| addPidWindow(x, root, w, pid, out, &n);
        return out[0..n];
    }
    var kids: [256]c_ulong = undefined;
    for (children(x, root, &kids)) |w| {
        addPidWindow(x, root, w, pid, out, &n);
        var grand: [8]c_ulong = undefined;
        for (children(x, w, &grand)) |g| addPidWindow(x, root, g, pid, out, &n);
    }
    return out[0..n];
}

fn addPidWindow(x: *X, root: c_ulong, w: c_ulong, pid: i64, out: []PidWindow, n: *usize) void {
    if (n.* >= out.len) return;
    const p = prop32(x, w, "_NET_WM_PID") orelse return;
    if (@as(i64, @intCast(p & 0x7fffffff)) != pid) return;
    var a: WindowAttributes = undefined;
    if (x.f.XGetWindowAttributes.?(x.dpy, w, &a) == 0) return;
    // IsViewable is 2.
    if (a.map_state != 2 or a.width <= 1 or a.height <= 1) return;
    var rx: c_int = 0;
    var ry: c_int = 0;
    var child: c_ulong = 0;
    if (x.f.XTranslateCoordinates.?(x.dpy, w, root, 0, 0, &rx, &ry, &child) == 0) return;
    var ext: [4]c_ulong = undefined;
    const gtk = propLongs(x, w, "_GTK_FRAME_EXTENTS", &ext) == 4;
    var frame: [4]c_ulong = undefined;
    const wm = propLongs(x, w, "_NET_FRAME_EXTENTS", &frame) == 4;
    out[n.*] = pidWindow(.{ .x = rx, .y = ry, .w = a.width, .h = a.height }, if (gtk) ext else null, if (wm) frame else null);
    n.* += 1;
}

/// The bytes of a property of any type (WM_NAME, _NET_WM_NAME, WM_CLASS),
/// copied into `a`; at most `cap` bytes. Null when unset or not 8-bit.
fn propBytes(x: *X, a: std.mem.Allocator, win: c_ulong, atom_name: [*:0]const u8, cap: usize) ?[]u8 {
    const atom = x.f.XInternAtom(x.dpy, atom_name, 1);
    if (atom == 0) return null;
    var kind: c_ulong = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: ?[*]u8 = null;
    if (x.f.XGetWindowProperty(x.dpy, win, atom, 0, @intCast((cap + 3) / 4), 0, 0, &kind, &format, &n, &after, &data) != 0) return null;
    const d = data orelse return null;
    defer _ = x.f.XFree(d);
    if (format != 8 or n == 0) return null;
    return a.dupe(u8, d[0..@min(n, cap)]) catch null;
}

/// The app name in a WM_CLASS value (`instance\0Class\0`): the class, else
/// the instance.
pub fn classOf(wm_class: []const u8) []const u8 {
    const first_end = std.mem.indexOfScalar(u8, wm_class, 0) orelse return wm_class;
    const rest = wm_class[first_end + 1 ..];
    const second = rest[0 .. std.mem.indexOfScalar(u8, rest, 0) orelse rest.len];
    return if (second.len > 0) second else wm_class[0..first_end];
}

fn atomIn(list: []const c_ulong, atom: c_ulong) bool {
    return atom != 0 and std.mem.indexOfScalar(c_ulong, list, atom) != null;
}

/// The user's open app windows for the `apps` op, front window first, then
/// top to bottom. Reads _NET_CLIENT_LIST_STACKING (else _NET_CLIENT_LIST;
/// with no window manager the root's children and grandchildren). Skips the
/// engine's own windows (`self_pid`), transient dialogs, windows that are
/// not NORMAL (docks, menus, tooltips), `_NET_WM_STATE_SKIP_TASKBAR`
/// windows and untitled ones. A window the window manager reports hidden is
/// minimized. Null on Wayland or without a display.
pub fn listApps(a: std.mem.Allocator, out: *std.ArrayList(backend.AppWindow), self_pid: i64) backend.Error!void {
    if (onWayland()) return error.Unsupported;
    const x = display() orelse return error.Unsupported;
    const f = x.f;
    if (f.XQueryTree == null or f.XGetWindowAttributes == null) return error.Unsupported;
    _ = f.XSetErrorHandler(&ignoreXError);
    const root = f.XDefaultRootWindow(x.dpy);
    var list: [256]c_ulong = undefined;
    var wins: []c_ulong = propWindows(x, root, "_NET_CLIENT_LIST_STACKING", &list);
    var managed = wins.len > 0;
    if (!managed) {
        wins = propWindows(x, root, "_NET_CLIENT_LIST", &list);
        managed = wins.len > 0;
    }
    // Both lists run bottom to top (mapping order for the plain one).
    var flat: [256]c_ulong = undefined;
    var nflat: usize = 0;
    if (managed) {
        for (0..wins.len) |i| {
            flat[nflat] = wins[wins.len - 1 - i];
            nflat += 1;
        }
    } else {
        var kids: [128]c_ulong = undefined;
        const top = children(x, root, &kids);
        for (0..top.len) |i| {
            const w = top[top.len - 1 - i];
            flat[nflat] = w;
            nflat += 1;
            var grand: [4]c_ulong = undefined;
            for (children(x, w, &grand)) |g| if (nflat < flat.len) {
                flat[nflat] = g;
                nflat += 1;
            };
            if (nflat + 5 >= flat.len) break;
        }
    }
    const active = prop32(x, root, "_NET_ACTIVE_WINDOW") orelse 0;
    const atom = struct {
        fn of(xx: *X, name: [*:0]const u8) c_ulong {
            return xx.f.XInternAtom(xx.dpy, name, 1);
        }
    }.of;
    const a_normal = atom(x, "_NET_WM_WINDOW_TYPE_NORMAL");
    const a_hidden = atom(x, "_NET_WM_STATE_HIDDEN");
    const a_skip = atom(x, "_NET_WM_STATE_SKIP_TASKBAR");
    for (flat[0..nflat]) |w| {
        var attrs: WindowAttributes = undefined;
        if (f.XGetWindowAttributes.?(x.dpy, w, &attrs) == 0) continue;
        if (attrs.override_redirect != 0) continue;
        // IsViewable is 2; a managed window may be minimized (unmapped).
        const viewable = attrs.map_state == 2 and attrs.width > 1 and attrs.height > 1;
        var state_buf: [32]c_ulong = undefined;
        const wm_state = state_buf[0..propLongs(x, w, "_NET_WM_STATE", &state_buf)];
        const hidden = atomIn(wm_state, a_hidden);
        if (!viewable and !(managed and hidden)) continue;
        if (atomIn(wm_state, a_skip)) continue;
        if (prop32(x, w, "WM_TRANSIENT_FOR") != null) continue;
        var type_buf: [8]c_ulong = undefined;
        const types = type_buf[0..propLongs(x, w, "_NET_WM_WINDOW_TYPE", &type_buf)];
        if (types.len > 0 and !atomIn(types, a_normal)) continue;
        const pid: i64 = if (prop32(x, w, "_NET_WM_PID")) |p| @intCast(p & 0x7fffffff) else 0;
        if (pid != 0 and pid == self_pid) continue;
        const title = propBytes(x, a, w, "_NET_WM_NAME", 400) orelse propBytes(x, a, w, "WM_NAME", 400) orelse continue;
        const app = if (propBytes(x, a, w, "WM_CLASS", 200)) |c| classOf(c) else "";
        try out.append(a, .{ .app = app, .title = title, .front = w == active and active != 0, .minimized = hidden });
    }
}

/// A window at `r` (the X window): GTK windows with client-side decorations
/// draw their shadow inside it, `gtk` (_GTK_FRAME_EXTENTS: left, right, top,
/// bottom) says how much; a window manager's frame `wm` (_NET_FRAME_EXTENTS,
/// same order) lies outside it.
fn pidWindow(r: dom.Rect, gtk: ?[4]c_ulong, wm: ?[4]c_ulong) PidWindow {
    var client = r;
    if (gtk) |e| {
        const l: i32 = @intCast(@min(e[0], 512));
        const rt: i32 = @intCast(@min(e[1], 512));
        const t: i32 = @intCast(@min(e[2], 512));
        const b: i32 = @intCast(@min(e[3], 512));
        if (l + rt < r.w and t + b < r.h) client = .{ .x = r.x + l, .y = r.y + t, .w = r.w - l - rt, .h = r.h - t - b };
    }
    var frame = client;
    if (wm) |e| {
        const l: i32 = @intCast(@min(e[0], 512));
        const rt: i32 = @intCast(@min(e[1], 512));
        const t: i32 = @intCast(@min(e[2], 512));
        const b: i32 = @intCast(@min(e[3], 512));
        frame = .{ .x = client.x - l, .y = client.y - t, .w = client.w + l + rt, .h = client.h + t + b };
    }
    return .{ .client = client, .frame = frame };
}

/// The window scale GTK takes from XSETTINGS (Gdk/WindowScalingFactor,
/// 1 to 4), which Xfce, Cinnamon, MATE and GNOME on Xorg set instead of
/// GDK_SCALE. Null when no settings manager runs or it sets no factor.
pub fn xsettingsScale() ?u8 {
    if (onWayland()) return null;
    const x = display() orelse return null;
    const owner_of = x.f.XGetSelectionOwner orelse return null;
    _ = x.f.XSetErrorHandler(&ignoreXError);
    var name: [32]u8 = undefined;
    const sel = std.fmt.bufPrint(&name, "_XSETTINGS_S{d}\x00", .{x.f.XDefaultScreen(x.dpy)}) catch return null;
    const sel_atom = x.f.XInternAtom(x.dpy, @ptrCast(sel.ptr), 1);
    if (sel_atom == 0) return null;
    const owner = owner_of(x.dpy, sel_atom);
    if (owner == 0) return null;
    const atom = x.f.XInternAtom(x.dpy, "_XSETTINGS_SETTINGS", 1);
    if (atom == 0) return null;
    var kind: c_ulong = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: ?[*]u8 = null;
    // Up to 64 KiB (the length is in 32-bit units); AnyPropertyType is 0.
    if (x.f.XGetWindowProperty(x.dpy, owner, atom, 0, 16384, 0, 0, &kind, &format, &n, &after, &data) != 0) return null;
    const d = data orelse return null;
    defer _ = x.f.XFree(d);
    if (format != 8) return null;
    const v = xsettingsInt(d[0..n], "Gdk/WindowScalingFactor") orelse return null;
    return if (v >= 1 and v <= 4) @intCast(v) else null;
}

/// The integer setting `name` in an _XSETTINGS_SETTINGS blob, or null.
fn xsettingsInt(data: []const u8, name: []const u8) ?i32 {
    if (data.len < 12) return null;
    const endian: std.builtin.Endian = if (data[0] == 0) .little else .big;
    const count = std.mem.readInt(u32, data[8..12], endian);
    var at: usize = 12;
    var i: u32 = 0;
    while (i < count) : (i += 1) {
        if (at + 4 > data.len) return null;
        const kind = data[at];
        const name_len: usize = std.mem.readInt(u16, data[at + 2 ..][0..2], endian);
        at += 4;
        const name_end = at + name_len;
        if (name_end > data.len) return null;
        const this = data[at..name_end];
        // The name is padded to 4 bytes; then the last-change serial.
        at = std.mem.alignForward(usize, name_end, 4) + 4;
        switch (kind) {
            0 => {
                if (at + 4 > data.len) return null;
                const v = std.mem.readInt(i32, data[at..][0..4], endian);
                if (std.mem.eql(u8, this, name)) return v;
                at += 4;
            },
            1 => {
                if (at + 4 > data.len) return null;
                const len: usize = std.mem.readInt(u32, data[at..][0..4], endian);
                at = std.mem.alignForward(usize, at + 4 + len, 4);
            },
            2 => at += 8,
            else => return null,
        }
    }
    return null;
}

/// Up to `out.len` values of a 32-bit property; returns how many were read.
fn propLongs(x: *X, win: c_ulong, atom_name: [*:0]const u8, out: []c_ulong) usize {
    const atom = x.f.XInternAtom(x.dpy, atom_name, 1);
    if (atom == 0) return 0;
    var kind: c_ulong = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: ?[*]u8 = null;
    if (x.f.XGetWindowProperty(x.dpy, win, atom, 0, @intCast(out.len), 0, 0, &kind, &format, &n, &after, &data) != 0) return 0;
    const d = data orelse return 0;
    defer _ = x.f.XFree(d);
    if (format != 32) return 0;
    const m = @min(n, out.len);
    const src = @as([*]align(1) const c_ulong, @ptrCast(d));
    for (0..m) |i| out[i] = src[i];
    return m;
}

/// The children of `w`, at most `out.len`.
fn children(x: *X, w: c_ulong, out: []c_ulong) []c_ulong {
    var root: c_ulong = 0;
    var parent: c_ulong = 0;
    var kids: ?[*]c_ulong = null;
    var count: c_uint = 0;
    if (x.f.XQueryTree.?(x.dpy, w, &root, &parent, &kids, &count) == 0) return out[0..0];
    const k = kids orelse return out[0..0];
    defer _ = x.f.XFree(k);
    const m = @min(count, out.len);
    @memcpy(out[0..m], k[0..m]);
    return out[0..m];
}

/// A WINDOW-array property such as _NET_CLIENT_LIST, at most `out.len`.
fn propWindows(x: *X, win: c_ulong, atom_name: [*:0]const u8, out: []c_ulong) []c_ulong {
    return out[0..propLongs(x, win, atom_name, out)];
}

pub fn input(ev: backend.InputEvent) backend.Error!void {
    const x = try connect();
    defer _ = x.f.XSync(x.dpy, 0);
    // Takeover: the user's motion queued before this move is judged where
    // the pointer was; after it, the pointer is where Vouy left it.
    const end = pointerEnd(ev);
    if (end != null) takeoverAnchor(null);
    defer if (end) |p| {
        _ = x.f.XSync(x.dpy, 0);
        takeoverAnchor(p);
    };
    switch (ev) {
        .move => |m| motion(x, m.x, m.y),
        .click => |c| {
            motion(x, c.x, c.y);
            const btn: c_uint = switch (c.button) {
                .left => 1,
                .middle => 2,
                .right => 3,
            };
            for (0..@max(c.count, 1)) |_| clickButton(x, btn);
        },
        .drag => |d| {
            motion(x, d.x, d.y);
            _ = x.f.XTestFakeButtonEvent(x.dpy, 1, 1, 0);
            // Intermediate motion so toolkits pass their drag threshold.
            const steps = 8;
            for (1..steps + 1) |i| motion(x, lerp(d.x, d.to_x, i, steps), lerp(d.y, d.to_y, i, steps));
            _ = x.f.XTestFakeButtonEvent(x.dpy, 1, 0, 0);
        },
        .scroll => |s| {
            // One unit is one wheel notch: a click of button 4 (up), 5
            // (down), 6 (left) or 7 (right).
            motion(x, s.x, s.y);
            wheel(x, s.dy, wheelButton(.vertical, s.dy));
            wheel(x, s.dx, wheelButton(.horizontal, s.dx));
        },
        .key => |k| {
            // A CapsLock press must toggle CapsLock, not be undone by the
            // restore.
            const saved = if (keepsLayout(keysymForName(x, k.key))) Layout{} else neutralLayout(x);
            defer restoreLayout(x, saved);
            try keyCombo(x, k.key, k.mods);
        },
        .text => |t| {
            const saved = neutralLayout(x);
            defer restoreLayout(x, saved);
            try typeText(x, t);
        },
    }
}

/// Where a pointer event leaves the pointer; null for keys and text.
fn pointerEnd(ev: backend.InputEvent) ?[2]c_int {
    return switch (ev) {
        .move => |m| .{ m.x, m.y },
        .click => |c| .{ c.x, c.y },
        .drag => |d| .{ d.to_x, d.to_y },
        .scroll => |sc| .{ sc.x, sc.y },
        .key, .text => null,
    };
}

/// Step `i` of `n` from `a` to `b`, in i64 so far-apart points cannot overflow.
fn lerp(a: i32, b: i32, i: usize, n: usize) i32 {
    const d = (@as(i64, b) - a) * @as(i64, @intCast(i));
    return @intCast(a + @divTrunc(d, @as(i64, @intCast(n))));
}

fn motion(x: *X, px: i32, py: i32) void {
    _ = x.f.XTestFakeMotionEvent(x.dpy, -1, px, py, 0);
}

fn clickButton(x: *X, btn: c_uint) void {
    _ = x.f.XTestFakeButtonEvent(x.dpy, btn, 1, 0);
    _ = x.f.XTestFakeButtonEvent(x.dpy, btn, 0, 0);
}

/// The X wheel button for `delta` on an axis, following
/// `backend.InputEvent.scroll`: `dy > 0` is up (4), `dy < 0` down (5),
/// `dx < 0` left (6), `dx > 0` right (7).
fn wheelButton(axis: enum { vertical, horizontal }, delta: i32) c_uint {
    return switch (axis) {
        .vertical => if (delta > 0) 4 else 5,
        .horizontal => if (delta > 0) 7 else 6,
    };
}

fn wheel(x: *X, delta: i32, button: c_uint) void {
    const n = @min(@abs(delta), 100);
    for (0..n) |_| clickButton(x, button);
}

/// The locked XKB group and Lock modifier before a keyboard batch.
const Layout = struct { group: u8 = 0, caps: bool = false };

/// Locks the first group and releases CapsLock for a keyboard batch: keycodes
/// are looked up in group 1 without Lock, and XTest events go through the
/// current XKB state, so a second layout or CapsLock would change every
/// typed character (xdotool's --clearmodifiers).
fn neutralLayout(x: *X) Layout {
    var st: XkbState = std.mem.zeroes(XkbState);
    if (x.f.XkbGetState(x.dpy, xkb_use_core_kbd, &st) != 0) return .{};
    const saved: Layout = .{ .group = st.locked_group, .caps = st.locked_mods & lock_mask != 0 };
    if (saved.group != 0) _ = x.f.XkbLockGroup(x.dpy, xkb_use_core_kbd, 0);
    if (saved.caps) _ = x.f.XkbLockModifiers(x.dpy, xkb_use_core_kbd, lock_mask, 0);
    return saved;
}

/// Keys that change the lock state themselves: CapsLock and Shift Lock.
fn keepsLayout(sym: ?KeySym) bool {
    const s = sym orelse return false;
    return s == 0xffe5 or s == 0xffe6;
}

/// Puts back what `neutralLayout` changed. The server applies it after the
/// batch's key events, which already carry the neutral state.
fn restoreLayout(x: *X, saved: Layout) void {
    if (saved.group != 0) _ = x.f.XkbLockGroup(x.dpy, xkb_use_core_kbd, saved.group);
    if (saved.caps) _ = x.f.XkbLockModifiers(x.dpy, xkb_use_core_kbd, lock_mask, lock_mask);
}

fn key(x: *X, code: u8, down: bool) void {
    _ = x.f.XTestFakeKeyEvent(x.dpy, code, @intFromBool(down), 0);
}

/// The server's keyboard mapping, fetched once per keyboard batch.
const Keymap = struct {
    syms: [*]KeySym,
    per: usize,
    min: c_int,
    count: usize,

    fn load(x: *X) backend.Error!Keymap {
        const count = x.max_code - x.min_code + 1;
        var per: c_int = 0;
        const syms = x.f.XGetKeyboardMapping(x.dpy, @intCast(x.min_code), count, &per) orelse return error.ActionFailed;
        return .{ .syms = syms, .per = @intCast(@max(per, 1)), .min = x.min_code, .count = @intCast(count) };
    }

    fn free(km: Keymap, x: *X) void {
        _ = x.f.XFree(km.syms);
    }

    fn row(km: Keymap, i: usize) []const KeySym {
        return km.syms[i * km.per ..][0..km.per];
    }

    /// The keycode producing `sym` on the first group, and whether that
    /// needs Shift (column 1).
    /// Scratch keycodes are skipped: their mapping may have changed since
    /// the keymap was loaded.
    fn find(km: Keymap, sym: KeySym) ?struct { code: u8, shift: bool } {
        for (0..km.count) |i| {
            const r = km.row(i);
            const code: u8 = @intCast(km.min + @as(c_int, @intCast(i)));
            if (isScratch(code)) continue;
            if (r[0] == sym) return .{ .code = code, .shift = false };
            if (r.len > 1 and r[1] == sym) return .{ .code = code, .shift = true };
        }
        return null;
    }

    /// A keycode with no symbols at all, not already in use as scratch.
    fn spare(km: Keymap) ?u8 {
        var i = km.count;
        outer: while (i > 0) {
            i -= 1;
            for (km.row(i)) |s| if (s != no_symbol) continue :outer;
            const code: u8 = @intCast(km.min + @as(c_int, @intCast(i)));
            for (scratch[0..scratch_n]) |s| if (s.code == code) continue :outer;
            return code;
        }
        return null;
    }
};

fn markScratchUse() void {
    if (scratch_n > 0) scratch_used_ns = nowNs();
}

fn isScratch(code: u8) bool {
    for (scratch[0..scratch_n]) |s| if (s.code == code) return true;
    return false;
}

/// Puts every scratch keycode back to NoSymbol, once the client has had
/// `restore_ns` to translate the last events that used them.
fn restoreScratch(x: *X) void {
    if (scratch_n == 0 or nowNs() -| scratch_used_ns < restore_ns) return;
    const none = [2]KeySym{ no_symbol, no_symbol };
    for (scratch[0..scratch_n]) |s| _ = x.f.XChangeKeyboardMapping(x.dpy, s.code, 2, &none, 1);
    scratch_n = 0;
}

/// How `codeFor` gets a keycode for a keysym.
const Pick = union(enum) {
    /// On the layout, or already on a scratch keycode.
    have: struct { u8, bool },
    /// Scratch slot `i` is free to map.
    slot: usize,
    /// Every scratch slot holds a character typed recently.
    full,
    /// No layout key and no spare keycode at all.
    none,
};

fn pick(km: Keymap, sym: KeySym) Pick {
    for (scratch[0..scratch_n]) |s| if (s.sym == sym) return .{ .have = .{ s.code, false } };
    if (km.find(sym)) |k| return .{ .have = .{ k.code, k.shift } };
    for (scratch[0..scratch_n], 0..) |s, i| if (s.sym == no_symbol) return .{ .slot = i };
    if (scratch_n < scratch.len) if (km.spare()) |code| {
        scratch[scratch_n] = .{ .code = code, .sym = no_symbol };
        scratch_n += 1;
        return .{ .slot = scratch_n - 1 };
    };
    return if (scratch_n == 0) .none else .full;
}

/// Returns a keycode for `sym`, remapping a spare keycode when the layout
/// has none, plus whether Shift is needed.
fn codeFor(x: *X, km: Keymap, sym: KeySym) backend.Error!struct { u8, bool } {
    const i = switch (pick(km, sym)) {
        .have => |h| return h,
        .slot => |i| i,
        .none => return error.ActionFailed,
        // Out of spare keycodes: let the client translate what it has, then
        // free every slot at once, so long text pauses once per slot count.
        .full => blk: {
            _ = x.f.XSync(x.dpy, 0);
            sleepNs(settle_ns);
            for (scratch[0..scratch_n]) |*s| s.sym = no_symbol;
            break :blk 0;
        },
    };
    scratch[i].sym = sym;
    const both = [2]KeySym{ sym, sym };
    _ = x.f.XChangeKeyboardMapping(x.dpy, scratch[i].code, 2, &both, 1);
    return .{ scratch[i].code, false };
}

fn tap(x: *X, code: u8, shift_code: ?u8) void {
    if (shift_code) |s| key(x, s, true);
    key(x, code, true);
    key(x, code, false);
    if (shift_code) |s| key(x, s, false);
}

fn typeText(x: *X, text: []const u8) backend.Error!void {
    if (!std.unicode.utf8ValidateSlice(text)) return error.ActionFailed;
    restoreScratch(x);
    const km = try Keymap.load(x);
    defer km.free(x);
    const shift = km.find(0xffe1);
    defer markScratchUse();
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |cp| {
        const k = try codeFor(x, km, keysymOf(cp));
        tap(x, k[0], if (k[1]) (if (shift) |s| s.code else null) else null);
    }
}

fn keyCombo(x: *X, name: []const u8, mods: backend.Modifiers) backend.Error!void {
    const sym = keysymForName(x, name) orelse return error.ActionFailed;
    restoreScratch(x);
    const km = try Keymap.load(x);
    defer km.free(x);
    const k = try codeFor(x, km, sym);
    defer markScratchUse();
    var buf: [4]u8 = undefined;
    const held = modifierCodes(km, mods, k[1], &buf) orelse return error.ActionFailed;
    for (held) |c| key(x, c, true);
    key(x, k[0], true);
    key(x, k[0], false);
    var n = held.len;
    while (n > 0) {
        n -= 1;
        key(x, held[n], false);
    }
}

/// The keycodes of the modifiers to hold, all found before any is pressed so
/// a missing one cannot leave the others stuck down. Null when one is missing.
fn modifierCodes(km: Keymap, mods: backend.Modifiers, shift: bool, out: *[4]u8) ?[]const u8 {
    const want = [4]struct { bool, [2]KeySym }{
        .{ mods.shift or shift, .{ 0xffe1, 0xffe2 } }, // Shift_L, Shift_R
        .{ mods.ctrl, .{ 0xffe3, 0xffe4 } }, // Control_L, Control_R
        .{ mods.alt, .{ 0xffe9, 0xffea } }, // Alt_L, Alt_R
        .{ mods.super, .{ 0xffeb, 0xffec } }, // Super_L, Super_R
    };
    var n: usize = 0;
    for (want) |w| if (w[0]) {
        const m = km.find(w[1][0]) orelse km.find(w[1][1]) orelse return null;
        out[n] = m.code;
        n += 1;
    };
    return out[0..n];
}

/// The keysym for one Unicode codepoint: Latin-1 maps directly, control
/// characters to their keys, everything else to the Unicode keysym range.
pub fn keysymOf(cp: u21) KeySym {
    return switch (cp) {
        '\n', '\r' => 0xff0d,
        '\t' => 0xff09,
        0x08 => 0xff08,
        0x1b => 0xff1b,
        0x20...0x7e, 0xa0...0xff => cp,
        else => 0x01000000 | @as(KeySym, cp),
    };
}

/// A key name from `backend.Key` to a keysym. Unknown names go through
/// XStringToKeysym, so X names like "XF86AudioMute" also work.
fn keysymForName(x: *X, name: []const u8) ?KeySym {
    if (name.len == 0) return null;
    if (namedKeysym(name)) |s| return s;
    if (std.unicode.utf8ValidateSlice(name) and (std.unicode.utf8CountCodepoints(name) catch 0) == 1) {
        const cp = std.unicode.utf8Decode(name) catch return null;
        return keysymOf(cp);
    }
    var buf: [64]u8 = undefined;
    if (name.len >= buf.len) return null;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    const s = x.f.XStringToKeysym(buf[0..name.len :0]);
    return if (s == no_symbol) null else s;
}

pub fn namedKeysym(name: []const u8) ?KeySym {
    const table = [_]struct { []const u8, KeySym }{
        .{ "enter", 0xff0d },  .{ "return", 0xff0d },   .{ "tab", 0xff09 },
        .{ "escape", 0xff1b }, .{ "esc", 0xff1b },      .{ "backspace", 0xff08 },
        .{ "delete", 0xffff }, .{ "del", 0xffff },      .{ "space", 0x20 },
        .{ "up", 0xff52 },     .{ "down", 0xff54 },     .{ "left", 0xff51 },
        .{ "right", 0xff53 },  .{ "home", 0xff50 },     .{ "end", 0xff57 },
        .{ "pageup", 0xff55 }, .{ "pagedown", 0xff56 }, .{ "insert", 0xff63 },
        .{ "menu", 0xff67 },   .{ "capslock", 0xffe5 }, .{ "printscreen", 0xff61 },
        .{ "shift", 0xffe1 },  .{ "ctrl", 0xffe3 },     .{ "control", 0xffe3 },
        .{ "alt", 0xffe9 },    .{ "super", 0xffeb },    .{ "cmd", 0xffeb },
        .{ "win", 0xffeb },    .{ "meta", 0xffeb },
    };
    for (table) |e| if (std.ascii.eqlIgnoreCase(name, e[0])) return e[1];
    if (name.len >= 2 and name.len <= 3 and (name[0] == 'f' or name[0] == 'F')) {
        const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (n >= 1 and n <= 24) return 0xffbe + @as(KeySym, n - 1);
    }
    return null;
}

test "WM_CLASS gives the class, else the instance" {
    try std.testing.expectEqualStrings("Gnome-calculator", classOf("gnome-calculator\x00Gnome-calculator\x00"));
    try std.testing.expectEqualStrings("xterm", classOf("xterm\x00\x00"));
    try std.testing.expectEqualStrings("lonely", classOf("lonely"));
    try std.testing.expectEqualStrings("", classOf(""));
}

test "drag steps and modifier lookup cannot misbehave" {
    const max = std.math.maxInt(i32);
    const min = std.math.minInt(i32);
    try std.testing.expectEqual(@as(i32, max), lerp(min, max, 8, 8));
    try std.testing.expectEqual(@as(i32, -1), lerp(min, max, 4, 8));
    try std.testing.expectEqual(@as(i32, 15), lerp(10, 50, 1, 8));
    // A keymap with Shift and Control (keycodes 8 and 9) but no Super.
    var syms = [_]KeySym{ 0xffe1, 0, 0xffe4, 0, 'a', 'A' };
    const km: Keymap = .{ .syms = &syms, .per = 2, .min = 8, .count = 3 };
    var buf: [4]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{ 8, 9 }, modifierCodes(km, .{ .ctrl = true }, true, &buf).?);
    try std.testing.expectEqual(@as(?[]const u8, null), modifierCodes(km, .{ .ctrl = true, .super = true }, false, &buf));
    try std.testing.expectEqual(@as(usize, 0), modifierCodes(km, .{}, false, &buf).?.len);
}

test "wheel buttons follow the scroll convention" {
    try std.testing.expectEqual(@as(c_uint, 4), wheelButton(.vertical, 3));
    try std.testing.expectEqual(@as(c_uint, 5), wheelButton(.vertical, -3));
    try std.testing.expectEqual(@as(c_uint, 7), wheelButton(.horizontal, 2));
    try std.testing.expectEqual(@as(c_uint, 6), wheelButton(.horizontal, -2));
}

test "keysyms for text and key names" {
    try std.testing.expectEqual(@as(KeySym, 'a'), keysymOf('a'));
    try std.testing.expectEqual(@as(KeySym, 0xe9), keysymOf(0xe9));
    try std.testing.expectEqual(@as(KeySym, 0x010020ac), keysymOf(0x20ac));
    try std.testing.expectEqual(@as(KeySym, 0xff0d), keysymOf('\n'));
    try std.testing.expectEqual(@as(KeySym, 0xff0d), namedKeysym("Enter").?);
    try std.testing.expectEqual(@as(KeySym, 0xffc9), namedKeysym("f12").?);
    try std.testing.expectEqual(@as(?KeySym, null), namedKeysym("f0"));
}

test "Wayland sessions report no XTest input" {
    try std.testing.expect(waylandSession("wayland", null));
    try std.testing.expect(waylandSession("x11", "wayland-0"));
    try std.testing.expect(!waylandSession("x11", null));
    try std.testing.expect(!waylandSession(null, ""));
}

test "scratch keycodes are reused, never remapped while in use" {
    defer scratch_n = 0;
    scratch_n = 0;
    // Keycodes 8..11: 'a' on 8, then three empty ones.
    var syms = [_]KeySym{ 'a', 'A', 0, 0, 0, 0, 0, 0 };
    const km: Keymap = .{ .syms = &syms, .per = 2, .min = 8, .count = 4 };
    try std.testing.expectEqual(@as(u8, 8), pick(km, 'a').have[0]);
    // A new character takes the highest spare keycode.
    const first = pick(km, 0xe9).slot;
    scratch[first].sym = 0xe9;
    try std.testing.expectEqual(@as(u8, 11), scratch[first].code);
    // A later batch reuses it while it is still mapped (the server map now
    // has it, but `find` skips scratch keycodes).
    syms[6] = 0xe9;
    syms[7] = 0xe9;
    try std.testing.expectEqual(@as(u8, 11), pick(km, 0xe9).have[0]);
    const second = pick(km, 0xea).slot;
    scratch[second].sym = 0xea;
    const third = pick(km, 0xeb).slot;
    scratch[third].sym = 0xeb;
    // All three in use: the caller must pause before recycling.
    try std.testing.expect(pick(km, 0xec) == .full);
    // Freed slots are taken in order.
    for (scratch[0..scratch_n]) |*s| s.sym = no_symbol;
    try std.testing.expectEqual(@as(usize, 0), pick(km, 0xec).slot);
    scratch[0].sym = 0xec;
    // The batch's keymap still says keycode 11 types U+00E9; it no longer does.
    try std.testing.expectEqual(@as(usize, 1), pick(km, 0xe9).slot);
}

test "a CapsLock key is not undone by the layout restore" {
    try std.testing.expect(keepsLayout(namedKeysym("capslock")));
    try std.testing.expect(!keepsLayout(namedKeysym("end")));
    try std.testing.expect(!keepsLayout('a'));
    try std.testing.expect(!keepsLayout(null));
}

test "XkbStateRec layout" {
    try std.testing.expectEqual(@as(usize, 18), @sizeOf(XkbState));
    try std.testing.expectEqual(@as(usize, 9), @offsetOf(XkbState, "locked_mods"));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(XkbState, "ptr_buttons"));
}

// ---------------------------------------------------------------------------
// Takeover: the user's own keyboard and pointer, told apart from Vouy's XTest
// input. XInput 2 raw events on the root window (a second display, so the
// input display never queues events) carry the slave device that produced
// them; XTest input comes from the "XTEST" slave devices and is skipped.

const XIEventMask = extern struct { deviceid: c_int, mask_len: c_int, mask: [*]u8 };
const XIDeviceInfo = extern struct {
    deviceid: c_int,
    name: ?[*:0]const u8,
    use: c_int,
    attachment: c_int,
    enabled: c_int,
    num_classes: c_int,
    classes: ?*anyopaque,
};
/// XGenericEventCookie, inside the 24-long XEvent union.
const Cookie = extern struct {
    type: c_int,
    serial: c_ulong,
    send_event: c_int,
    display: ?*Display,
    extension: c_int,
    evtype: c_int,
    cookie: c_uint,
    data: ?*anyopaque,
};
/// The head of XIRawEvent, up to `sourceid`.
const RawEvent = extern struct {
    type: c_int,
    serial: c_ulong,
    send_event: c_int,
    display: ?*Display,
    extension: c_int,
    evtype: c_int,
    time: c_ulong,
    deviceid: c_int,
    sourceid: c_int,
    detail: c_int,
};

const XiFns = struct {
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XCloseDisplay: *const fn (*Display) callconv(.c) c_int,
    XConnectionNumber: *const fn (*Display) callconv(.c) c_int,
    XDefaultRootWindow: *const fn (*Display) callconv(.c) c_ulong,
    XQueryExtension: *const fn (*Display, [*:0]const u8, *c_int, *c_int, *c_int) callconv(.c) c_int,
    XPending: *const fn (*Display) callconv(.c) c_int,
    XNextEvent: *const fn (*Display, *[24]c_long) callconv(.c) c_int,
    XGetEventData: *const fn (*Display, *Cookie) callconv(.c) c_int,
    XFreeEventData: *const fn (*Display, *Cookie) callconv(.c) void,
    XFlush: *const fn (*Display) callconv(.c) c_int,
    XQueryPointer: *const fn (*Display, c_ulong, *c_ulong, *c_ulong, *c_int, *c_int, *c_int, *c_int, *c_uint) callconv(.c) c_int,
    XIQueryVersion: *const fn (*Display, *c_int, *c_int) callconv(.c) c_int,
    XISelectEvents: *const fn (*Display, c_ulong, [*]XIEventMask, c_int) callconv(.c) c_int,
    XIQueryDevice: *const fn (*Display, c_int, *c_int) callconv(.c) ?[*]XIDeviceInfo,
    XIFreeDeviceInfo: *const fn ([*]XIDeviceInfo) callconv(.c) void,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,
    XSetErrorHandler: *const fn (ErrorHandler) callconv(.c) ErrorHandler,
};

const xi_raw_key_press = 13;
const xi_raw_button_press = 15;
const xi_raw_motion = 17;
const xi_raw_touch_begin = 22;
const xi_hierarchy_changed = 11;
/// A pointer move counts once it is this far from the last counted place.
const move_px = 12;
/// While input arrives, the pump thread reads it at most this often, so a
/// 1000 Hz mouse wakes it 50 times a second and costs one pointer query
/// per batch.
const pump_batch_ns: u64 = 20 * std.time.ns_per_ms;

/// The server sends raw events to an XI 2.0 client only while no device is
/// grabbed, so a 2.0 client misses every drag (the implicit grab of a held
/// button), open menus and window moves. From 2.1 on they always arrive.
fn xiVersionUsable(major: c_int, minor: c_int) bool {
    return major > 2 or (major == 2 and minor >= 1);
}

const Takeover = struct {
    f: XiFns,
    dpy: *Display,
    root: c_ulong,
    opcode: c_int,
    /// Held for every use of `dpy`: by the pump thread and the engine.
    mu: std.c.pthread_mutex_t = .{},
    /// False once the connection is gone; `dpy` is not touched again.
    alive: bool = true,
    /// Slave device ids of the XTest devices; their events are Vouy's.
    xtest: [8]c_int = @splat(-1),
    count: u64 = 0,
    /// Where the pointer was at the last counted move, or where Vouy's own
    /// input left it.
    anchor: ?[2]c_int = null,
    /// Raw motion read since the pointer was last queried, Vouy's and the
    /// user's. The pointer is queried once per batch (`settle`).
    xtest_moved: bool = false,
    user_moved: bool = false,
    /// Every raw event read, Vouy's included, and the XI version the server
    /// agreed to (for the live test).
    raw_seen: u64 = 0,
    version: [2]c_int = .{ 0, 0 },

    fn lock(t: *Takeover) void {
        _ = std.c.pthread_mutex_lock(&t.mu);
    }

    fn unlock(t: *Takeover) void {
        _ = std.c.pthread_mutex_unlock(&t.mu);
    }

    fn isXtest(t: *const Takeover, id: c_int) bool {
        for (t.xtest) |x| if (x == id) return true;
        return false;
    }

    fn learnDevices(t: *Takeover) void {
        t.xtest = @splat(-1);
        var n: c_int = 0;
        // XIAllDevices is 0.
        const list = t.f.XIQueryDevice(t.dpy, 0, &n) orelse return;
        defer t.f.XIFreeDeviceInfo(list);
        var k: usize = 0;
        for (list[0..@intCast(@max(n, 0))]) |d| {
            const name = std.mem.span(d.name orelse continue);
            if (std.mem.indexOf(u8, name, "XTEST") == null or k >= t.xtest.len) continue;
            t.xtest[k] = d.deviceid;
            k += 1;
        }
    }

    /// Counts one raw event; returns true when it counted. Motion is only
    /// noted here and settled against the pointer after the batch.
    fn note(t: *Takeover, evtype: c_int, sourceid: c_int) bool {
        t.raw_seen +%= 1;
        if (evtype == xi_raw_motion) {
            if (t.isXtest(sourceid)) t.xtest_moved = true else t.user_moved = true;
            return false;
        }
        if (t.isXtest(sourceid)) return false;
        switch (evtype) {
            xi_raw_key_press, xi_raw_button_press, xi_raw_touch_begin => {
                t.count +%= 1;
                return true;
            },
            else => return false,
        }
    }

    /// Settles the motion noted since the last query, the pointer now at
    /// `pos`. When Vouy moved the pointer, that place is the new anchor and
    /// nothing counts (user motion in the same batch cannot be told apart
    /// and is dropped); otherwise a user move counts at `move_px` from the
    /// anchor. Returns true when it counted.
    fn settle(t: *Takeover, pos: ?[2]c_int) bool {
        defer {
            t.xtest_moved = false;
            t.user_moved = false;
        }
        const p = pos orelse return false;
        if (t.xtest_moved) {
            t.anchor = p;
            return false;
        }
        return t.user_moved and t.moved(p[0], p[1]);
    }

    fn moved(t: *Takeover, x: c_int, y: c_int) bool {
        const a = t.anchor orelse {
            t.anchor = .{ x, y };
            return false;
        };
        const dx = @abs(@as(i64, x) - a[0]);
        const dy = @abs(@as(i64, y) - a[1]);
        if (dx * dx + dy * dy < move_px * move_px) return false;
        t.anchor = .{ x, y };
        t.count +%= 1;
        return true;
    }

    fn pointer(t: *Takeover) ?[2]c_int {
        var rr: c_ulong = 0;
        var cw: c_ulong = 0;
        var rx: c_int = 0;
        var ry: c_int = 0;
        var wx: c_int = 0;
        var wy: c_int = 0;
        var m: c_uint = 0;
        if (t.f.XQueryPointer(t.dpy, t.root, &rr, &cw, &rx, &ry, &wx, &wy, &m) == 0) return null;
        return .{ rx, ry };
    }

    /// Reads every queued event, querying the pointer once per round that
    /// saw motion. Holds `mu`. Ends with Xlib's queue empty (the query's
    /// reply can pull more events in, so it loops), so the pump's `poll`
    /// wakes for whatever comes next.
    fn drain(t: *Takeover) void {
        if (!t.alive) return;
        var rounds: usize = 0;
        while (rounds < 64) : (rounds += 1) {
            while (t.f.XPending(t.dpy) > 0) {
                var ev: [24]c_long = undefined;
                _ = t.f.XNextEvent(t.dpy, &ev);
                const c: *Cookie = @ptrCast(&ev);
                // GenericEvent is 35.
                if (c.type != 35 or c.extension != t.opcode) continue;
                if (t.f.XGetEventData(t.dpy, c) == 0) continue;
                defer t.f.XFreeEventData(t.dpy, c);
                if (c.evtype == xi_hierarchy_changed) {
                    t.learnDevices();
                    continue;
                }
                const raw: *const RawEvent = @ptrCast(@alignCast(c.data orelse continue));
                _ = t.note(c.evtype, raw.sourceid);
            }
            if (!t.xtest_moved and !t.user_moved) return;
            _ = t.settle(t.pointer());
        }
    }

    /// The pump thread: reads raw events as they arrive, so the server never
    /// holds a backlog for this connection while no Glide call runs and
    /// `userInputs` only reads what came since the last batch.
    fn pump(t: *Takeover) void {
        const fd = t.f.XConnectionNumber(t.dpy);
        while (true) {
            t.lock();
            t.drain();
            t.unlock();
            var fds = [1]std.c.pollfd{.{ .fd = fd, .events = std.c.POLL.IN, .revents = 0 }};
            // The timeout only backs up the empty-queue rule of `drain`.
            const r = std.c.poll(&fds, 1, 1000);
            if (r > 0 and fds[0].revents & (std.c.POLL.HUP | std.c.POLL.ERR | std.c.POLL.NVAL) != 0) {
                // The X server is gone; reading would call Xlib's I/O error
                // handler.
                t.lock();
                t.alive = false;
                t.unlock();
                return;
            }
            if (r > 0) sleepNs(pump_batch_ns);
        }
    }
};

var takeover_state: enum { untried, ok, missing } = .untried;
var takeover: Takeover = undefined;

fn takeoverOpen() ?*Takeover {
    switch (takeover_state) {
        .ok => return &takeover,
        .missing => return null,
        .untried => {},
    }
    takeover_state = .missing;
    if (onWayland() or std.c.getenv("DISPLAY") == null) return null;
    var libs: [2]std.DynLib = undefined;
    libs[0] = dl.open(&.{ "libX11.so.6", "libX11.so" }) orelse return null;
    libs[1] = dl.open(&.{ "libXi.so.6", "libXi.so" }) orelse return null;
    const f = dl.bind(XiFns, &libs) orelse return null;
    const dpy = f.XOpenDisplay(null) orelse return null;
    _ = f.XSetErrorHandler(&ignoreXError);
    var opcode: c_int = 0;
    var ev: c_int = 0;
    var er: c_int = 0;
    // 2.2 also names the raw touch events selected below.
    var major: c_int = 2;
    var minor: c_int = 2;
    if (f.XQueryExtension(dpy, "XInputExtension", &opcode, &ev, &er) == 0 or
        f.XIQueryVersion(dpy, &major, &minor) != 0 or !xiVersionUsable(major, minor))
    {
        _ = f.XCloseDisplay(dpy);
        return null;
    }
    const root = f.XDefaultRootWindow(dpy);
    var raw = [4]u8{ 0, 0, 0, 0 };
    for ([_]u5{ xi_raw_key_press, xi_raw_button_press, xi_raw_motion, xi_raw_touch_begin }) |b| raw[b / 8] |= @as(u8, 1) << @intCast(b % 8);
    var hier = [4]u8{ 0, 0, 0, 0 };
    hier[xi_hierarchy_changed / 8] |= @as(u8, 1) << @intCast(xi_hierarchy_changed % 8);
    // Raw events on XIAllMasterDevices (1): one per input, the slave in
    // sourceid. Device changes only on XIAllDevices (0).
    var mask = [2]XIEventMask{
        .{ .deviceid = 1, .mask_len = raw.len, .mask = &raw },
        .{ .deviceid = 0, .mask_len = hier.len, .mask = &hier },
    };
    _ = f.XISelectEvents(dpy, root, &mask, 2);
    _ = f.XSync(dpy, 0);
    takeover = .{ .f = f, .dpy = dpy, .root = root, .opcode = opcode, .version = .{ major, minor } };
    takeover.learnDevices();
    takeover_state = .ok;
    // Without the thread, events are read on demand by `userInputs`. The
    // default stack: glibc refuses a small one (EINVAL) when the process's
    // static TLS is large, and pages are only touched as used.
    if (std.Thread.spawn(.{}, Takeover.pump, .{&takeover})) |th| th.detach() else |_| {}
    return &takeover;
}

/// Before (`at` null) and after one of Vouy's pointer events: reads what
/// the user did so far, then anchors the move threshold where Vouy left the
/// pointer, so later user motion is measured from there.
fn takeoverAnchor(at: ?[2]c_int) void {
    if (takeover_state != .ok) return;
    const t = &takeover;
    t.lock();
    defer t.unlock();
    t.drain();
    if (at) |p| t.anchor = p;
}

/// The count of the user's key presses, button presses and pointer moves of
/// `move_px` or more, never Vouy's own XTest input. Null when unknown
/// (Wayland, no XInput 2.1).
pub fn userInputs() ?u64 {
    const t = takeoverOpen() orelse return null;
    t.lock();
    defer t.unlock();
    if (!t.alive) return null;
    t.drain();
    return t.count;
}

// XI 2.0 clients get no raw events while any client holds a pointer grab;
// the counter asks for 2.2, so Vouy's own XTest moves under a grab must
// still reach it (and still not count).
test "live: raw events reach the takeover counter during a pointer grab" {
    if (std.c.getenv("GLIDE_LIVE_TEST") == null) return error.SkipZigTest;
    const x = connect() catch return error.SkipZigTest;
    const base = userInputs() orelse return error.NoXInput2;
    try std.testing.expect(xiVersionUsable(takeover.version[0], takeover.version[1]));
    var lib = dl.open(&.{ "libX11.so.6", "libX11.so" }) orelse return error.NoX11;
    const Grab = *const fn (*Display, c_ulong, c_int, c_uint, c_int, c_int, c_ulong, c_ulong, c_ulong) callconv(.c) c_int;
    const grab = lib.lookup(Grab, "XGrabPointer") orelse return error.NoX11;
    const ungrab = lib.lookup(*const fn (*Display, c_ulong) callconv(.c) c_int, "XUngrabPointer") orelse return error.NoX11;
    // An active grab by the input connection (GrabModeAsync 1, no events,
    // CurrentTime 0); GrabSuccess is 0.
    try std.testing.expectEqual(@as(c_int, 0), grab(x.dpy, x.f.XDefaultRootWindow(x.dpy), 0, 0, 1, 1, 0, 0, 0));
    defer {
        _ = ungrab(x.dpy, 0);
        _ = x.f.XSync(x.dpy, 0);
    }
    _ = x.f.XSync(x.dpy, 0);
    takeover.lock();
    const seen = takeover.raw_seen;
    takeover.unlock();
    try input(.{ .move = .{ .x = 40, .y = 40 } });
    try input(.{ .move = .{ .x = 300, .y = 260 } });
    sleepNs(100 * std.time.ns_per_ms);
    const after = userInputs().?;
    takeover.lock();
    const seen_after = takeover.raw_seen;
    const anchor = takeover.anchor;
    takeover.unlock();
    std.debug.print("\ntakeover under a grab: XI {d}.{d}, raw events {d} -> {d}, count {d} -> {d}\n", .{ takeover.version[0], takeover.version[1], seen, seen_after, base, after });
    try std.testing.expect(seen_after > seen);
    try std.testing.expectEqual(base, after);
    try std.testing.expectEqual(@as(?[2]c_int, .{ 300, 260 }), anchor);
}

test "takeover skips XTest devices and small moves" {
    var t: Takeover = .{ .f = undefined, .dpy = undefined, .root = 0, .opcode = 0 };
    t.xtest = .{ 4, 5, -1, -1, -1, -1, -1, -1 };
    try std.testing.expect(!t.note(xi_raw_key_press, 4));
    try std.testing.expect(!t.note(xi_raw_button_press, 5));
    try std.testing.expect(t.note(xi_raw_key_press, 9));
    try std.testing.expect(t.note(xi_raw_button_press, 10));
    try std.testing.expectEqual(@as(u64, 2), t.count);
    try std.testing.expect(!t.moved(100, 100));
    try std.testing.expect(!t.moved(105, 105));
    try std.testing.expect(t.moved(110, 110));
    try std.testing.expectEqual(@as(u64, 3), t.count);
    // XIRawEvent on 64-bit: sourceid after time (8) and deviceid (4).
    try std.testing.expectEqual(@as(usize, 48), @offsetOf(RawEvent, "deviceid"));
    try std.testing.expectEqual(@as(usize, 52), @offsetOf(RawEvent, "sourceid"));
    try std.testing.expectEqual(@as(usize, 40), @offsetOf(Cookie, "cookie"));
}

test "takeover motion is settled once per batch and re-anchored by Vouy's moves" {
    var t: Takeover = .{ .f = undefined, .dpy = undefined, .root = 0, .opcode = 0 };
    t.xtest = .{ 4, 5, -1, -1, -1, -1, -1, -1 };
    t.anchor = .{ 100, 100 };
    // Motion is never counted or queried per event.
    try std.testing.expect(!t.note(xi_raw_motion, 9));
    try std.testing.expect(!t.note(xi_raw_motion, 9));
    try std.testing.expect(t.user_moved and !t.xtest_moved);
    // Vouy's XTest move to (600, 500), with the user's 1 px of jitter in the
    // same batch: the anchor follows the pointer and nothing counts.
    _ = t.note(xi_raw_motion, 4);
    try std.testing.expect(!t.settle(.{ 601, 500 }));
    try std.testing.expectEqual(@as(?[2]c_int, .{ 601, 500 }), t.anchor);
    try std.testing.expect(!t.user_moved and !t.xtest_moved);
    // Jitter after the move is measured from where Vouy left the pointer.
    _ = t.note(xi_raw_motion, 9);
    try std.testing.expect(!t.settle(.{ 603, 501 }));
    try std.testing.expectEqual(@as(u64, 0), t.count);
    // A real move counts once.
    _ = t.note(xi_raw_motion, 9);
    try std.testing.expect(t.settle(.{ 640, 520 }));
    try std.testing.expectEqual(@as(u64, 1), t.count);
    // No motion noted: a query result changes nothing.
    try std.testing.expect(!t.settle(.{ 900, 900 }));
    // A failed query drops the batch.
    _ = t.note(xi_raw_motion, 9);
    try std.testing.expect(!t.settle(null));
    try std.testing.expect(!t.user_moved);
    try std.testing.expectEqual(@as(u64, 1), t.count);
}

test "takeover needs XI 2.1 for raw events during grabs" {
    try std.testing.expect(!xiVersionUsable(2, 0));
    try std.testing.expect(xiVersionUsable(2, 1));
    try std.testing.expect(xiVersionUsable(2, 2));
    try std.testing.expect(xiVersionUsable(3, 0));
    try std.testing.expect(!xiVersionUsable(1, 5));
}

test "pointer events say where they leave the pointer" {
    try std.testing.expectEqual(@as(?[2]c_int, .{ 3, 4 }), pointerEnd(.{ .move = .{ .x = 3, .y = 4 } }));
    try std.testing.expectEqual(@as(?[2]c_int, .{ 9, 8 }), pointerEnd(.{ .drag = .{ .x = 1, .y = 2, .to_x = 9, .to_y = 8 } }));
    try std.testing.expectEqual(@as(?[2]c_int, .{ 5, 6 }), pointerEnd(.{ .scroll = .{ .x = 5, .y = 6, .dy = -1 } }));
    try std.testing.expectEqual(@as(?[2]c_int, null), pointerEnd(.{ .text = "hi" }));
}

test "window frames from _NET_FRAME_EXTENTS and _GTK_FRAME_EXTENTS" {
    // A server-decorated window: 4 px borders, a 60 px title bar.
    const w = pidWindow(.{ .x = 8, .y = 68, .w = 1600, .h = 1200 }, null, .{ 4, 4, 60, 4 });
    try std.testing.expectEqual(dom.Rect{ .x = 8, .y = 68, .w = 1600, .h = 1200 }, w.client);
    try std.testing.expectEqual(dom.Rect{ .x = 4, .y = 8, .w = 1608, .h = 1264 }, w.frame);
    // A client-side-decorated GTK window: the shadow comes off, no frame.
    const g = pidWindow(.{ .x = 0, .y = 0, .w = 1000, .h = 800 }, .{ 20, 20, 10, 30 }, null);
    try std.testing.expectEqual(dom.Rect{ .x = 20, .y = 10, .w = 960, .h = 760 }, g.client);
    try std.testing.expectEqual(g.client, g.frame);
}

test "XSETTINGS integer settings in both byte orders" {
    inline for (.{ std.builtin.Endian.little, std.builtin.Endian.big }) |e| {
        var buf: [128]u8 = @splat(0);
        var at: usize = 0;
        buf[0] = if (e == .little) 0 else 1;
        std.mem.writeInt(u32, buf[8..12], 3, e);
        at = 12;
        // A string setting "Net/ThemeName" = "Adwaita".
        buf[at] = 1;
        std.mem.writeInt(u16, buf[at + 2 ..][0..2], 13, e);
        @memcpy(buf[at + 4 ..][0..13], "Net/ThemeName");
        at = std.mem.alignForward(usize, at + 4 + 13, 4) + 4;
        std.mem.writeInt(u32, buf[at..][0..4], 7, e);
        @memcpy(buf[at + 4 ..][0..7], "Adwaita");
        at = std.mem.alignForward(usize, at + 4 + 7, 4);
        // A colour setting.
        buf[at] = 2;
        std.mem.writeInt(u16, buf[at + 2 ..][0..2], 4, e);
        @memcpy(buf[at + 4 ..][0..4], "Clr/");
        at = at + 8 + 4 + 8;
        // The integer.
        const name = "Gdk/WindowScalingFactor";
        buf[at] = 0;
        std.mem.writeInt(u16, buf[at + 2 ..][0..2], name.len, e);
        @memcpy(buf[at + 4 ..][0..name.len], name);
        at = std.mem.alignForward(usize, at + 4 + name.len, 4) + 4;
        std.mem.writeInt(i32, buf[at..][0..4], 2, e);
        at += 4;
        try std.testing.expectEqual(@as(?i32, 2), xsettingsInt(buf[0..at], name));
        try std.testing.expectEqual(@as(?i32, null), xsettingsInt(buf[0..at], "Gdk/UnscaledDPI"));
        // Cut short: no read past the end.
        try std.testing.expectEqual(@as(?i32, null), xsettingsInt(buf[0 .. at - 2], name));
    }
}
