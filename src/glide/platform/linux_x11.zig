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
};

const ErrorHandler = ?*const fn (*Display, *anyopaque) callconv(.c) c_int;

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

/// The pid behind _NET_ACTIVE_WINDOW, read when AT-SPI shows no active
/// window, to tell whether the focused window belongs to another app.
pub fn activeWindow() Active {
    // Under Wayland the XWayland root names only X11 windows, and may keep
    // naming one after a native window took the focus.
    if (onWayland()) return .unknown;
    const x = display() orelse return .unknown;
    // _NET_ACTIVE_WINDOW can name a window that just closed. Reading its
    // property then fails with BadWindow, and Xlib's default error handler
    // exits the process. Both reads are round trips, so their errors are
    // handled before the old handler is back.
    const old = x.f.XSetErrorHandler(&ignoreXError);
    defer _ = x.f.XSetErrorHandler(old);
    const win = prop32(x, x.f.XDefaultRootWindow(x.dpy), "_NET_ACTIVE_WINDOW") orelse return .unknown;
    if (win == 0) return .unknown;
    const pid = prop32(x, win, "_NET_WM_PID") orelse return .no_pid;
    return .{ .pid = @intCast(pid & 0x7fffffff) };
}

pub fn input(ev: backend.InputEvent) backend.Error!void {
    const x = try connect();
    defer _ = x.f.XSync(x.dpy, 0);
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

fn namedKeysym(name: []const u8) ?KeySym {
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
