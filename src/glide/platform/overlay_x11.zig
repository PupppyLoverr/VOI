//! The on-screen agent cursor on X11: a dark arrow with a light outline and
//! an accent halo where Glide acts, a click ripple, a ring around the target
//! and a short callout pill. Drawn by `raster.zig`.
//!
//! It runs on its own thread with its own X connection, so it never blocks
//! an engine call: `command` copies the request, wakes the thread through a
//! pipe and returns. The thread ticks every 16 ms only while something
//! animates and otherwise sleeps in `poll`.
//!
//! Four small override-redirect windows (cursor, ring, callout, drag path) instead of
//! one full-screen surface, so a move is a window move and a redraw touches a
//! few kilobytes. Input passes through them (an empty XFixes input shape).
//! With a compositor they use a 32-bit ARGB visual; without one the window
//! shape is cut from the drawing's alpha (aliased edges, no soft halo).
//! The windows are not on AT-SPI, never take focus, and are unmapped while
//! the OCR grab reads the screen (`pause`).

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("../backend.zig");
const raster = @import("../raster.zig");
const dl = @import("linux_dl.zig");

const Display = opaque {};
const Visual = opaque {};
const XImage = opaque {};
const GC = ?*anyopaque;

const VisualInfo = extern struct {
    visual: ?*Visual = null,
    visualid: c_ulong = 0,
    screen: c_int = 0,
    depth: c_int = 0,
    class: c_int = 0,
    red_mask: c_ulong = 0,
    green_mask: c_ulong = 0,
    blue_mask: c_ulong = 0,
    colormap_size: c_int = 0,
    bits_per_rgb: c_int = 0,
};

const SetWindowAttributes = extern struct {
    background_pixmap: c_ulong = 0,
    background_pixel: c_ulong = 0,
    border_pixmap: c_ulong = 0,
    border_pixel: c_ulong = 0,
    bit_gravity: c_int = 0,
    win_gravity: c_int = 0,
    backing_store: c_int = 0,
    backing_planes: c_ulong = 0,
    backing_pixel: c_ulong = 0,
    save_under: c_int = 0,
    event_mask: c_long = 0,
    do_not_propagate_mask: c_long = 0,
    override_redirect: c_int = 0,
    colormap: c_ulong = 0,
    cursor: c_ulong = 0,
};

const XRectangle = extern struct { x: i16, y: i16, width: u16, height: u16 };
const ClassHint = extern struct { res_name: [*:0]const u8, res_class: [*:0]const u8 };

const Fns = struct {
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XCloseDisplay: *const fn (*Display) callconv(.c) c_int,
    XDefaultScreen: *const fn (*Display) callconv(.c) c_int,
    XRootWindow: *const fn (*Display, c_int) callconv(.c) c_ulong,
    XDisplayWidth: *const fn (*Display, c_int) callconv(.c) c_int,
    XDisplayHeight: *const fn (*Display, c_int) callconv(.c) c_int,
    XDefaultVisual: *const fn (*Display, c_int) callconv(.c) ?*Visual,
    XDefaultDepth: *const fn (*Display, c_int) callconv(.c) c_int,
    XMatchVisualInfo: *const fn (*Display, c_int, c_int, c_int, *VisualInfo) callconv(.c) c_int,
    XCreateColormap: *const fn (*Display, c_ulong, *Visual, c_int) callconv(.c) c_ulong,
    XCreateWindow: *const fn (*Display, c_ulong, c_int, c_int, c_uint, c_uint, c_uint, c_int, c_uint, ?*Visual, c_ulong, *SetWindowAttributes) callconv(.c) c_ulong,
    XMapRaised: *const fn (*Display, c_ulong) callconv(.c) c_int,
    XUnmapWindow: *const fn (*Display, c_ulong) callconv(.c) c_int,
    XMoveResizeWindow: *const fn (*Display, c_ulong, c_int, c_int, c_uint, c_uint) callconv(.c) c_int,
    XRaiseWindow: *const fn (*Display, c_ulong) callconv(.c) c_int,
    XCreateGC: *const fn (*Display, c_ulong, c_ulong, ?*anyopaque) callconv(.c) GC,
    XCreateImage: *const fn (*Display, ?*Visual, c_uint, c_int, c_int, [*]u8, c_uint, c_uint, c_int, c_int) callconv(.c) ?*XImage,
    XDestroyImage: *const fn (*XImage) callconv(.c) c_int,
    XPutImage: *const fn (*Display, c_ulong, GC, *XImage, c_int, c_int, c_int, c_int, c_uint, c_uint) callconv(.c) c_int,
    XFlush: *const fn (*Display) callconv(.c) c_int,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,
    XPending: *const fn (*Display) callconv(.c) c_int,
    XNextEvent: *const fn (*Display, *[24]c_long) callconv(.c) c_int,
    XConnectionNumber: *const fn (*Display) callconv(.c) c_int,
    XInternAtom: *const fn (*Display, [*:0]const u8, c_int) callconv(.c) c_ulong,
    XGetSelectionOwner: *const fn (*Display, c_ulong) callconv(.c) c_ulong,
    XChangeProperty: *const fn (*Display, c_ulong, c_ulong, c_ulong, c_int, c_int, [*]const u8, c_int) callconv(.c) c_int,
    XSetClassHint: *const fn (*Display, c_ulong, *ClassHint) callconv(.c) c_int,
    XFixesCreateRegion: *const fn (*Display, ?[*]const XRectangle, c_int) callconv(.c) c_ulong,
    XFixesDestroyRegion: *const fn (*Display, c_ulong) callconv(.c) void,
    XFixesSetWindowShapeRegion: *const fn (*Display, c_ulong, c_int, c_int, c_int, c_ulong) callconv(.c) void,
    XFixesQueryExtension: *const fn (*Display, *c_int, *c_int) callconv(.c) c_int,
    XFixesQueryVersion: *const fn (*Display, *c_int, *c_int) callconv(.c) c_int,
    XFixesSelectSelectionInput: *const fn (*Display, c_ulong, c_ulong, c_ulong) callconv(.c) void,
    XQueryExtension: *const fn (*Display, [*:0]const u8, *c_int, *c_int, *c_int) callconv(.c) c_int,
    XSetErrorHandler: *const fn (ErrorHandler) callconv(.c) ErrorHandler,
};

const ErrorHandler = ?*const fn (*Display, *anyopaque) callconv(.c) c_int;

/// Xlib's default handler exits the process on any X error, and the handler
/// is process-wide. The overlay thread can meet an error at any time (a
/// window gone during a server reset, BadAlloc for a large window), so a
/// handler that logs nothing and returns stays installed once the overlay
/// starts. The other X modules install an equivalent one and never restore
/// the previous handler, so no interleaving of threads puts Xlib's back.
fn ignoreXError(_: *Display, _: *anyopaque) callconv(.c) c_int {
    return 0;
}

const shape_bounding: c_int = 0;
const shape_input: c_int = 2;

// ---------------------------------------------------------------------------
// The shared request, written by the engine thread, read by the overlay.

const Shared = struct {
    enable: bool = false,
    accent: u32 = 0x2563eb,
    bg: u32 = 0x0a0e17,
    fg: u32 = 0xf0f4fa,
    reduce_motion: bool = false,
    /// Bumped for every point/drag; the thread animates toward the newest.
    point_seq: u32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    ghost: bool = false,
    press: bool = false,
    /// A drag ends here (only when `drag`).
    drag: bool = false,
    to_x: i32 = 0,
    to_y: i32 = 0,
    ring_seq: u32 = 0,
    ring: [4]i32 = .{ 0, 0, 0, 0 },
    label: [raster.max_label + 8]u8 = undefined,
    label_len: usize = 0,
    hide_seq: u32 = 0,
    /// Nonzero while an OCR grab wants the windows off screen.
    paused: u32 = 0,
};

var lock: std.atomic.Value(bool) = .init(false);
var shared: Shared = .{};
/// The thread's count of requests applied; `pause` waits for it.
var applied: std.atomic.Value(u32) = .init(0);
var requests: std.atomic.Value(u32) = .init(0);

fn acquire() void {
    while (lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
}

fn release() void {
    lock.store(false, .release);
}

const ThreadState = enum(u8) { none, starting, running, failed };
/// Commands come from any app thread (abi.zig), so the first enable claims
/// the start: only one thread opens the display and spawns the overlay.
var thread_state: std.atomic.Value(ThreadState) = .init(.none);
var wake_fds: [2]std.c.fd_t = .{ -1, -1 };
/// Whether a compositor draws the screen, for `pause` on the engine thread.
var screen_composited: std.atomic.Value(bool) = .init(false);
/// Set by the overlay thread when a pause actually took a window off the
/// screen, so `pause` waits for the screen to be repainted under it.
var unmapped_any: std.atomic.Value(bool) = .init(false);

/// Applies one overlay command. Never blocks and never fails; copies the label.
pub fn command(cmd: backend.Overlay) void {
    switch (thread_state.load(.acquire)) {
        .failed => return,
        .running => {},
        .none, .starting => {
            const enabling = switch (cmd) {
                .config => |c| c.enable,
                else => false,
            };
            if (!enabling) return;
            if (thread_state.cmpxchgStrong(.none, .starting, .acq_rel, .acquire) == null) {
                if (!start()) return;
            } else {
                // Another thread is starting it (about a millisecond).
                var waited: u32 = 0;
                while (thread_state.load(.acquire) == .starting and waited < 1000) : (waited += 1) sleepMs(1);
                if (thread_state.load(.acquire) != .running) return;
            }
        },
    }
    acquire();
    switch (cmd) {
        .config => |c| {
            shared.enable = c.enable;
            shared.accent = c.accent & 0xffffff;
            shared.bg = c.bg & 0xffffff;
            shared.fg = c.fg & 0xffffff;
            shared.reduce_motion = c.reduce_motion;
        },
        .point => |p| {
            shared.point_seq +%= 1;
            shared.x = p.x;
            shared.y = p.y;
            shared.ghost = p.ghost;
            shared.press = p.press;
            shared.drag = false;
        },
        .drag => |d| {
            shared.point_seq +%= 1;
            shared.x = d.x;
            shared.y = d.y;
            shared.to_x = d.to_x;
            shared.to_y = d.to_y;
            shared.ghost = false;
            shared.press = true;
            shared.drag = true;
        },
        .ring => |r| {
            shared.ring_seq +%= 1;
            shared.ring = .{ r.x, r.y, r.w, r.h };
            shared.label_len = raster.copyLabel(&shared.label, r.label);
        },
        .hide => shared.hide_seq +%= 1,
    }
    release();
    wake();
}

/// Takes the overlay off the screen (`on`) or puts it back, and waits up to
/// 80 ms until the X server has done it. For the OCR grab.
pub fn pause(on: bool) void {
    if (thread_state.load(.acquire) != .running) return;
    if (on) unmapped_any.store(false, .release);
    acquire();
    if (on) shared.paused += 1 else shared.paused -|= 1;
    release();
    const want = requests.fetchAdd(1, .acq_rel) + 1;
    wake();
    var waited: u32 = 0;
    while (applied.load(.acquire) -% want > std.math.maxInt(u32) / 2 and waited < 80) : (waited += 1) sleepMs(1);
    if (on and unmapped_any.load(.acquire)) sleepMs(repaintWaitMs(screen_composited.load(.acquire)));
}

/// How long the screen under an unmapped window takes to be right again: a
/// compositor repaints a frame later. Without one, the window below gets an
/// Expose and redraws itself; GTK 3 windows have no X background, so until
/// then the screen still holds the overlay's pixels.
fn repaintWaitMs(with_compositor: bool) u64 {
    return if (with_compositor) 20 else 35;
}

/// Whether the overlay thread is up (for the live test).
pub fn running() bool {
    return thread_state.load(.acquire) == .running;
}

/// Whether the overlay draws for a compositor right now (for the live test).
pub fn composited() bool {
    return screen_composited.load(.acquire);
}

fn wake() void {
    if (wake_fds[1] < 0) return;
    const b = [1]u8{1};
    _ = std.c.write(wake_fds[1], &b, 1);
}

fn sleepMs(n: u64) void {
    var ts: std.c.timespec = .{ .sec = @intCast(n / 1000), .nsec = @intCast((n % 1000) * std.time.ns_per_ms) };
    _ = std.c.nanosleep(&ts, null);
}

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) *% std.time.ns_per_s +% @as(u64, @intCast(ts.nsec));
}

fn onWayland() bool {
    if (std.c.getenv("XDG_SESSION_TYPE")) |t| if (std.ascii.eqlIgnoreCase(std.mem.span(t), "wayland")) return true;
    if (std.c.getenv("WAYLAND_DISPLAY")) |w| if (std.mem.span(w).len > 0) return true;
    return false;
}

/// Why the overlay cannot show, or null when it can (or has not tried yet).
pub fn unavailableReason() ?[]const u8 {
    if (onWayland()) return "Wayland session: the agent cursor needs X11";
    if (std.c.getenv("DISPLAY") == null) return "no X display";
    if (thread_state.load(.acquire) == .failed) return "cannot open the X display, or it lacks the XFIXES/SHAPE extensions the agent cursor needs";
    return null;
}

var ui: Ui = undefined;

/// Called once, by the thread that claimed `.starting`.
fn start() bool {
    if (!startThread()) {
        thread_state.store(.failed, .release);
        return false;
    }
    thread_state.store(.running, .release);
    return true;
}

fn startThread() bool {
    if (onWayland() or std.c.getenv("DISPLAY") == null) return false;
    var libs: [2]std.DynLib = undefined;
    libs[0] = dl.open(&.{ "libX11.so.6", "libX11.so" }) orelse return false;
    libs[1] = dl.open(&.{ "libXfixes.so.3", "libXfixes.so" }) orelse return false;
    const f = dl.bind(Fns, &libs) orelse return false;
    const dpy = f.XOpenDisplay(null) orelse return false;
    _ = f.XSetErrorHandler(&ignoreXError);
    // Click-through needs XFixes regions (2.0) and SHAPE's input shapes;
    // without them libXfixes skips the call or the server refuses it, and
    // the windows would take every click at the point Glide clicks.
    var ev: c_int = 0;
    var er: c_int = 0;
    var op: c_int = 0;
    var maj: c_int = 5;
    var min: c_int = 0;
    if (f.XFixesQueryExtension(dpy, &ev, &er) == 0 or f.XFixesQueryVersion(dpy, &maj, &min) == 0 or maj < 2 or
        f.XQueryExtension(dpy, "SHAPE", &op, &ev, &er) == 0)
    {
        _ = f.XCloseDisplay(dpy);
        return false;
    }
    if (std.c.pipe(&wake_fds) != 0) {
        _ = f.XCloseDisplay(dpy);
        return false;
    }
    ui = Ui.init(f, dpy);
    const t = std.Thread.spawn(.{}, Ui.run, .{&ui}) catch {
        _ = f.XCloseDisplay(dpy);
        return false;
    };
    t.detach();
    return true;
}

// ---------------------------------------------------------------------------
// The overlay thread.

/// One small override-redirect window and its pixel buffer.
const Win = struct {
    id: c_ulong = 0,
    img: ?*XImage = null,
    px: []u32 = &.{},
    w: u32 = 0,
    h: u32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    mapped: bool = false,
};

/// Durations, in ns.
const travel_ns: u64 = 180 * std.time.ns_per_ms;
const drag_ns: u64 = 420 * std.time.ns_per_ms;
const ripple_ns: u64 = 420 * std.time.ns_per_ms;
const fade_ns: u64 = 220 * std.time.ns_per_ms;
/// The ring and callout fade this long after their command.
const ring_ttl_ns: u64 = 3 * std.time.ns_per_s;
/// A drag's dotted path fades this long after the drag.
const drag_ttl_ns: u64 = 1400 * std.time.ns_per_ms;
/// The cursor fades this long after the last point.
const cursor_ttl_ns: u64 = 12 * std.time.ns_per_s;

const Ui = struct {
    f: Fns,
    dpy: *Display,
    root: c_ulong,
    visual: ?*Visual = null,
    depth: c_int = 24,
    colormap: c_ulong = 0,
    gc: GC = null,
    argb: bool = false,
    composited: bool = false,
    /// _NET_WM_CM_S<screen>, whose owner is the compositor; its changes come
    /// as XFixes selection events (`fixes_ev`).
    cm_atom: c_ulong = 0,
    fixes_ev: c_int = -1,
    scale: u32 = 1,
    screen_w: i32 = 0,
    screen_h: i32 = 0,

    cur: Win = .{},
    box: Win = .{},
    tag: Win = .{},
    path: Win = .{},
    drag_on: bool = false,
    drag_ns: u64 = 0,
    drag_pts: [4]i32 = .{ 0, 0, 0, 0 },

    s: Shared = .{},
    seen_point: u32 = 0,
    seen_ring: u32 = 0,
    seen_hide: u32 = 0,
    seen_requests: u32 = 0,

    // Cursor animation.
    cx: f32 = 0,
    cy: f32 = 0,
    from_x: f32 = 0,
    from_y: f32 = 0,
    to_x: f32 = 0,
    to_y: f32 = 0,
    move_ns: u64 = 0,
    move_len: u64 = travel_ns,
    press_ns: u64 = 0,
    pressing: bool = false,
    point_ns: u64 = 0,
    cursor_on: bool = false,
    ghost: bool = false,
    // Ring and callout.
    ring_on: bool = false,
    ring_ns: u64 = 0,
    /// The opacity the ring and callout were last drawn at (-1: not drawn),
    /// so they are redrawn only when it changes, not on every cursor frame.
    box_alpha: f32 = -1,
    tag_alpha: f32 = -1,
    // A hide request fades everything from this time.
    hide_ns: u64 = 0,

    fn init(f: Fns, dpy: *Display) Ui {
        const scr = f.XDefaultScreen(dpy);
        var u: Ui = .{ .f = f, .dpy = dpy, .root = f.XRootWindow(dpy, scr) };
        u.screen_w = f.XDisplayWidth(dpy, scr);
        u.screen_h = f.XDisplayHeight(dpy, scr);
        u.scale = if (u.screen_h >= 1800) 2 else 1;
        var vi: VisualInfo = .{};
        // TrueColor is 4.
        if (f.XMatchVisualInfo(dpy, scr, 32, 4, &vi) != 0 and vi.visual != null) {
            u.argb = true;
            u.visual = vi.visual;
            u.depth = 32;
            u.colormap = f.XCreateColormap(dpy, u.root, vi.visual.?, 0);
        } else {
            u.visual = f.XDefaultVisual(dpy, scr);
            u.depth = f.XDefaultDepth(dpy, scr);
        }
        var name: [32]u8 = undefined;
        const sel = std.fmt.bufPrint(&name, "_NET_WM_CM_S{d}\x00", .{scr}) catch "_NET_WM_CM_S0\x00";
        u.cm_atom = f.XInternAtom(dpy, @ptrCast(sel.ptr), 0);
        u.composited = u.argb and f.XGetSelectionOwner(dpy, u.cm_atom) != 0;
        screen_composited.store(u.composited, .release);
        // A compositor can stop or start later (picom restarted, xfwm4's
        // compositing switched off): watch who owns the selection.
        var ev: c_int = 0;
        var er: c_int = 0;
        if (f.XFixesQueryExtension(dpy, &ev, &er) != 0) {
            u.fixes_ev = ev;
            // SetSelectionOwner, SelectionWindowDestroy, SelectionClientClose.
            f.XFixesSelectSelectionInput(dpy, u.root, u.cm_atom, 0b111);
        }
        return u;
    }

    /// Follows the compositor starting or stopping. Without one the X
    /// server ignores alpha, so ARGB windows drawn for a compositor would
    /// show every transparent pixel black. Returns true when it changed.
    fn recheckComposite(u: *Ui) bool {
        const comp = u.argb and u.f.XGetSelectionOwner(u.dpy, u.cm_atom) != 0;
        if (comp == u.composited) return false;
        u.composited = comp;
        screen_composited.store(comp, .release);
        // A compositor blends the alpha: the bounding shapes cut without one
        // come off (None is 0). Without it, `show` cuts them again.
        if (comp) inline for (.{ &u.cur, &u.box, &u.tag, &u.path }) |w| {
            if (w.id != 0) u.f.XFixesSetWindowShapeRegion(u.dpy, w.id, shape_bounding, 0, 0, 0);
        };
        return true;
    }

    fn run(u: *Ui) void {
        const xfd = u.f.XConnectionNumber(u.dpy);
        while (true) {
            const now = nowNs();
            const timeout: c_int = if (u.animating(now)) 16 else u.nextDeadlineMs(now);
            var fds = [2]std.c.pollfd{
                .{ .fd = wake_fds[0], .events = std.c.POLL.IN, .revents = 0 },
                .{ .fd = xfd, .events = std.c.POLL.IN, .revents = 0 },
            };
            _ = std.c.poll(&fds, 2, timeout);
            if (fds[0].revents != 0) {
                var buf: [64]u8 = undefined;
                _ = std.c.read(wake_fds[0], &buf, buf.len);
            }
            var expose = false;
            while (u.f.XPending(u.dpy) > 0) {
                var ev: [24]c_long = undefined;
                _ = u.f.XNextEvent(u.dpy, &ev);
                const kind: c_int = @truncate(ev[0]);
                // Expose is 12; XFixesSelectionNotify is the XFixes event base.
                if (kind == 12) expose = true;
                if (kind == u.fixes_ev and u.recheckComposite()) expose = true;
            }
            u.step(nowNs(), expose);
        }
    }

    fn animating(u: *const Ui, now: u64) bool {
        if (!u.s.enable or u.s.paused > 0) return false;
        if (u.cursor_on and now -| u.move_ns < u.move_len) return true;
        if (u.pressing and now -| u.press_ns < ripple_ns) return true;
        if (u.hide_ns != 0 and now -| u.hide_ns < fade_ns) return true;
        if (u.ring_on and now -| u.ring_ns >= ring_ttl_ns and now -| u.ring_ns < ring_ttl_ns + fade_ns) return true;
        if (u.drag_on and now -| u.drag_ns < drag_ttl_ns + fade_ns) return true;
        if (u.cursor_on and now -| u.point_ns >= cursor_ttl_ns and now -| u.point_ns < cursor_ttl_ns + fade_ns) return true;
        return false;
    }

    /// Milliseconds until the next timed fade starts, or -1 (sleep until woken).
    fn nextDeadlineMs(u: *const Ui, now: u64) c_int {
        var next: u64 = std.math.maxInt(u64);
        if (u.ring_on) next = @min(next, (u.ring_ns + ring_ttl_ns) -| now);
        if (u.cursor_on) next = @min(next, (u.point_ns + cursor_ttl_ns) -| now);
        if (next == std.math.maxInt(u64)) return -1;
        return @intCast(@min(next / std.time.ns_per_ms + 1, 60_000));
    }

    /// Reads the shared request, advances the animation and redraws.
    fn step(u: *Ui, now: u64, expose: bool) void {
        // The request count is read before the state, so an acknowledged
        // request's state is always the one drawn.
        const req = requests.load(.acquire);
        acquire();
        const s = shared;
        release();
        const was_paused = u.s.paused > 0;
        const fresh = s.point_seq != u.seen_point or s.ring_seq != u.seen_ring;
        u.s = s;
        if (s.point_seq != u.seen_point) {
            u.seen_point = s.point_seq;
            const fx: f32 = @floatFromInt(s.x);
            const fy: f32 = @floatFromInt(s.y);
            const visible_before = u.cursor_on and u.hide_ns == 0;
            u.from_x = if (visible_before and !s.reduce_motion) u.cx else fx;
            u.from_y = if (visible_before and !s.reduce_motion) u.cy else fy;
            u.to_x = fx;
            u.to_y = fy;
            u.move_len = travel_ns;
            if (s.drag) {
                // Travel to the start, then the press drags to the end.
                u.from_x = fx;
                u.from_y = fy;
                u.to_x = @floatFromInt(s.to_x);
                u.to_y = @floatFromInt(s.to_y);
                u.move_len = if (s.reduce_motion) 0 else drag_ns;
                u.drag_on = true;
                u.drag_ns = now;
                u.drag_pts = .{ s.x, s.y, s.to_x, s.to_y };
            }
            u.move_ns = now;
            u.ghost = s.ghost;
            u.pressing = s.press and !s.reduce_motion;
            u.press_ns = now;
            u.point_ns = now;
            u.cursor_on = true;
            u.hide_ns = 0;
        }
        if (s.ring_seq != u.seen_ring) {
            u.seen_ring = s.ring_seq;
            u.ring_on = true;
            u.ring_ns = now;
            u.hide_ns = 0;
        }
        if (s.hide_seq != u.seen_hide) {
            u.seen_hide = s.hide_seq;
            u.hide_ns = if (s.reduce_motion) now -| fade_ns else now;
        }
        if (!s.enable or s.paused > 0) {
            if (u.unmapAll()) unmapped_any.store(true, .release);
            if (!s.enable) {
                u.cursor_on = false;
                u.ring_on = false;
                u.drag_on = false;
            }
        } else {
            u.draw(now, expose or was_paused or fresh);
        }
        _ = u.f.XSync(u.dpy, 0);
        if (req != u.seen_requests) {
            u.seen_requests = req;
            applied.store(req, .release);
        }
    }

    /// Returns true when a window was on screen.
    fn unmapAll(u: *Ui) bool {
        var any = false;
        inline for (.{ &u.cur, &u.box, &u.tag, &u.path }) |w| any = u.unmap(w) or any;
        return any;
    }

    fn unmap(u: *Ui, w: *Win) bool {
        if (w == &u.box) u.box_alpha = -1;
        if (w == &u.tag) u.tag_alpha = -1;
        if (!w.mapped) return false;
        _ = u.f.XUnmapWindow(u.dpy, w.id);
        w.mapped = false;
        return true;
    }

    /// Opacity 0..1 of something shown at `since` with lifetime `ttl`, after
    /// any hide request.
    fn fade(u: *const Ui, now: u64, since: u64, ttl: u64) f32 {
        var a: f32 = 1;
        const age = now -| since;
        if (age >= ttl) a = 1 - @as(f32, @floatFromInt(@min(age - ttl, fade_ns))) / @as(f32, @floatFromInt(fade_ns));
        if (u.hide_ns != 0) {
            const h = now -| u.hide_ns;
            a = @min(a, 1 - @as(f32, @floatFromInt(@min(h, fade_ns))) / @as(f32, @floatFromInt(fade_ns)));
        }
        if (u.s.reduce_motion and a < 1) a = 0;
        return @max(a, 0);
    }

    fn draw(u: *Ui, now: u64, force: bool) void {
        const accent: raster.Color = .{ .rgb = u.s.accent };
        const k: f32 = @floatFromInt(u.scale);
        // The cursor window: halo, ripple and arrow, the tip at the centre.
        if (u.cursor_on) {
            const a = u.fade(now, u.point_ns, cursor_ttl_ns);
            if (a <= 0) {
                u.cursor_on = false;
                _ = u.unmap(&u.cur);
            } else {
                const t = if (u.move_len == 0) 1 else @min(@as(f32, @floatFromInt(now -| u.move_ns)) / @as(f32, @floatFromInt(u.move_len)), 1);
                const e = raster.easeOut(t);
                u.cx = u.from_x + (u.to_x - u.from_x) * e;
                u.cy = u.from_y + (u.to_y - u.from_y) * e;
                const size: u32 = 96 * u.scale;
                const half: f32 = @floatFromInt(size / 2);
                if (u.ensure(&u.cur, size, size)) {
                    const c = raster.Canvas.init(u.cur.px, size, size);
                    c.clear();
                    if (u.composited) {
                        raster.glow(c, half, half, 3 * k, 26 * k, accent.alpha(0.30 * a));
                    }
                    raster.strokeCircleEdged(c, half, half, 13 * k, 1.6 * k, 0.8 * k, accent.alpha(0.85 * a));
                    if (u.pressing) {
                        const rt = @as(f32, @floatFromInt(now -| u.press_ns)) / @as(f32, @floatFromInt(ripple_ns));
                        if (rt < 1) raster.ripple(c, half, half, 8 * k, 34 * k, rt, accent.alpha(a)) else u.pressing = false;
                    }
                    const outline: raster.Color = if (u.ghost) accent else raster.cursor_outline;
                    raster.cursor(c, half, half, 1.55 * k, raster.cursor_fill.alpha(a), outline.alpha(a));
                    const wx: i32 = @as(i32, @intFromFloat(@round(u.cx))) - @as(i32, @intCast(size / 2));
                    const wy: i32 = @as(i32, @intFromFloat(@round(u.cy))) - @as(i32, @intCast(size / 2));
                    u.show(&u.cur, wx, wy, force);
                }
            }
        }
        // The drag path: dots from the start to a ring at the end.
        if (u.drag_on) {
            const a = u.fade(now, u.drag_ns, drag_ttl_ns);
            if (a <= 0) {
                u.drag_on = false;
                _ = u.unmap(&u.path);
            } else {
                const p = u.drag_pts;
                const m: i32 = @intCast(14 * u.scale);
                const left = @min(p[0], p[2]) - m;
                const top = @min(p[1], p[3]) - m;
                const pw: u32 = @intCast(std.math.clamp(@max(p[0], p[2]) + m - left, 1, 4096));
                const ph: u32 = @intCast(std.math.clamp(@max(p[1], p[3]) + m - top, 1, 4096));
                if (u.ensure(&u.path, pw, ph)) {
                    const c = raster.Canvas.init(u.path.px, pw, ph);
                    c.clear();
                    const x0: f32 = @floatFromInt(p[0] - left);
                    const y0: f32 = @floatFromInt(p[1] - top);
                    const x1: f32 = @floatFromInt(p[2] - left);
                    const y1: f32 = @floatFromInt(p[3] - top);
                    const dot = accent.alpha(0.85 * a);
                    const len = std.math.hypot(x1 - x0, y1 - y0);
                    const gap = 7 * k;
                    const n: u32 = if (len > 0) @intFromFloat(@min(@floor(len / gap), 2000)) else 0;
                    var i: u32 = 1;
                    while (i < n) : (i += 1) {
                        const t = @as(f32, @floatFromInt(i)) * gap / len;
                        raster.fillCircleEdged(c, x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, 1.6 * k, 0.7 * k, dot);
                    }
                    raster.fillCircleEdged(c, x0, y0, 3.5 * k, 0.8 * k, dot);
                    raster.strokeCircleEdged(c, x1, y1, 8 * k, 2 * k, 0.8 * k, dot);
                    u.show(&u.path, left, top, force);
                }
            }
        }
        // The ring window: the target box with a margin, cut to the screen.
        // It and the callout are drawn again only when their opacity changes
        // or a new command, an expose or a pause forces it.
        if (u.ring_on) {
            const a = u.fade(now, u.ring_ns, ring_ttl_ns);
            if (a <= 0) {
                u.ring_on = false;
                _ = u.unmap(&u.box);
                _ = u.unmap(&u.tag);
            } else {
                const r = u.s.ring;
                const m: i32 = @intCast(6 * u.scale);
                if (ringBox(r, m, u.screen_w, u.screen_h)) |b| {
                    if ((force or a != u.box_alpha) and u.ensure(&u.box, b.w, b.h)) {
                        const c = raster.Canvas.init(u.box.px, b.w, b.h);
                        c.clear();
                        // The whole box at its true offset: edges off the
                        // screen are simply not drawn.
                        const inset = 2 * k;
                        const ox = @as(f32, @floatFromInt(b.ox)) + inset;
                        const oy = @as(f32, @floatFromInt(b.oy)) + inset;
                        const fw = @as(f32, @floatFromInt(b.fw)) - 2 * inset;
                        const fh = @as(f32, @floatFromInt(b.fh)) - 2 * inset;
                        if (u.composited) raster.fillRoundRect(c, ox, oy, fw, fh, 8 * k, accent.alpha(0.10 * a));
                        raster.strokeRoundRectEdged(c, ox, oy, fw, fh, 8 * k, 2 * k, 1 * k, accent.alpha(0.9 * a));
                        u.show(&u.box, b.x, b.y, force);
                        u.box_alpha = a;
                    }
                } else _ = u.unmap(&u.box);
                const label = u.s.label[0..u.s.label_len];
                if (label.len == 0) {
                    _ = u.unmap(&u.tag);
                } else {
                    const ps = raster.pillSize(label, u.scale);
                    if ((force or a != u.tag_alpha) and u.ensure(&u.tag, ps.w, ps.h)) {
                        const c = raster.Canvas.init(u.tag.px, ps.w, ps.h);
                        c.clear();
                        raster.pill(c, 0, 0, label, u.scale, .{ .rgb = u.s.bg, .a = 0.94 * a }, .{ .rgb = u.s.fg, .a = a }, accent.alpha(a));
                        const tip: ?[2]i32 = if (u.cursor_on) .{ @intFromFloat(std.math.clamp(@round(u.to_x), -1e9, 1e9)), @intFromFloat(std.math.clamp(@round(u.to_y), -1e9, 1e9)) } else null;
                        const at = calloutAt(r, m, ps.w, ps.h, u.scale, u.screen_w, u.screen_h, tip);
                        u.show(&u.tag, at[0], at[1], force);
                        u.tag_alpha = a;
                    }
                }
            }
        }
        _ = u.f.XFlush(u.dpy);
    }

    /// Creates `w` or resizes its buffer to `width` x `height`.
    fn ensure(u: *Ui, w: *Win, width: u32, height: u32) bool {
        if (w.id == 0) {
            var attrs: SetWindowAttributes = .{ .override_redirect = 1, .colormap = u.colormap, .event_mask = 1 << 15 }; // ExposureMask
            // CWBackPixel | CWBorderPixel | CWOverrideRedirect | CWEventMask | CWColormap
            var mask: c_ulong = (1 << 1) | (1 << 3) | (1 << 9) | (1 << 11);
            if (u.argb) mask |= 1 << 13;
            w.id = u.f.XCreateWindow(u.dpy, u.root, 0, 0, 1, 1, 0, u.depth, 1, u.visual, mask, &attrs);
            if (w.id == 0) return false;
            // Input passes through: an empty input shape.
            const empty = u.f.XFixesCreateRegion(u.dpy, null, 0);
            u.f.XFixesSetWindowShapeRegion(u.dpy, w.id, shape_input, 0, 0, empty);
            u.f.XFixesDestroyRegion(u.dpy, empty);
            var hint: ClassHint = .{ .res_name = "vouy-glide-overlay", .res_class = "Vouy" };
            _ = u.f.XSetClassHint(u.dpy, w.id, &hint);
            const kind = u.f.XInternAtom(u.dpy, "_NET_WM_WINDOW_TYPE", 0);
            const dnd = u.f.XInternAtom(u.dpy, "_NET_WM_WINDOW_TYPE_DND", 0);
            // XA_ATOM is 4.
            _ = u.f.XChangeProperty(u.dpy, w.id, kind, 4, 32, 0, @ptrCast(&dnd), 1);
            if (u.gc == null) u.gc = u.f.XCreateGC(u.dpy, w.id, 0, null);
        }
        if (w.img != null and w.w == width and w.h == height) return true;
        if (w.img) |img| _ = u.f.XDestroyImage(img);
        w.img = null;
        const bytes = @as(usize, width) * height * 4;
        const mem: [*]u8 = @ptrCast(std.c.malloc(bytes) orelse return false);
        // XDestroyImage frees `mem`.
        w.img = u.f.XCreateImage(u.dpy, u.visual, @intCast(u.depth), 2, 0, mem, width, height, 32, @intCast(width * 4)) orelse {
            std.c.free(mem);
            return false;
        };
        w.px = @as([*]u32, @ptrCast(@alignCast(mem)))[0 .. @as(usize, width) * height];
        w.w = width;
        w.h = height;
        return true;
    }

    /// Puts `w`'s buffer on screen at (x, y).
    /// `raise` puts it back on top, for a new command: windows mapped since
    /// may cover it.
    fn show(u: *Ui, w: *Win, x: i32, y: i32, raise: bool) void {
        if (!u.composited) u.cutShape(w);
        if (!u.argb or !u.composited) unpremultiply(w.px);
        _ = u.f.XMoveResizeWindow(u.dpy, w.id, x, y, w.w, w.h);
        w.x = x;
        w.y = y;
        if (!w.mapped) {
            _ = u.f.XMapRaised(u.dpy, w.id);
            w.mapped = true;
        } else if (raise) {
            _ = u.f.XRaiseWindow(u.dpy, w.id);
        }
        _ = u.f.XPutImage(u.dpy, w.id, u.gc, w.img.?, 0, 0, 0, 0, w.w, w.h);
    }

    /// Without a compositor, alpha is ignored: cut the window to the
    /// pixels that are at least half covered, every row of them (a ring as
    /// tall as the screen has two runs per row).
    fn cutShape(u: *Ui, w: *Win) void {
        const n = opaqueRuns(w.px, w.w, w.h, null);
        const mem = std.c.malloc(@max(n, 1) * @sizeOf(XRectangle)) orelse return;
        defer std.c.free(mem);
        const rects = @as([*]XRectangle, @ptrCast(@alignCast(mem)))[0..n];
        _ = opaqueRuns(w.px, w.w, w.h, rects);
        const region = u.f.XFixesCreateRegion(u.dpy, rects.ptr, @intCast(n));
        u.f.XFixesSetWindowShapeRegion(u.dpy, w.id, shape_bounding, 0, 0, region);
        u.f.XFixesDestroyRegion(u.dpy, region);
    }
};

/// The runs of pixels at least half covered, one rectangle per run and row,
/// written to `out` when given (it must hold them all); returns the count.
fn opaqueRuns(px: []const u32, width: u32, height: u32, out: ?[]XRectangle) usize {
    var n: usize = 0;
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        const row = px[@as(usize, y) * width ..][0..width];
        var x: u32 = 0;
        while (x < width) {
            while (x < width and row[x] >> 24 < 128) x += 1;
            const x0 = x;
            while (x < width and row[x] >> 24 >= 128) x += 1;
            if (x > x0) {
                if (out) |o| o[n] = .{ .x = @intCast(x0), .y = @intCast(y), .width = @intCast(x - x0), .height = 1 };
                n += 1;
            }
        }
    }
    return n;
}

/// The on-screen part of a ring window: the window (`x`, `y`, `w`, `h`), and
/// the whole box's offset from it (`ox`, `oy`, zero or negative) and size.
const RingBox = struct { x: i32, y: i32, w: u32, h: u32, ox: i32, oy: i32, fw: i32, fh: i32 };

/// The box around `ring` (x, y, w, h) with margin `m`, cut to a `sw` x `sh`
/// screen; null when none of it is on the screen. A target can report
/// bounds far larger than the screen (a scrolled list's full height).
fn ringBox(ring: [4]i32, m: i32, sw: i32, sh: i32) ?RingBox {
    const fx = @as(i64, ring[0]) - m;
    const fy = @as(i64, ring[1]) - m;
    const fw = @as(i64, std.math.clamp(ring[2], 4, 1 << 20)) + 2 * @as(i64, m);
    const fh = @as(i64, std.math.clamp(ring[3], 4, 1 << 20)) + 2 * @as(i64, m);
    const x0 = @max(fx, 0);
    const y0 = @max(fy, 0);
    const x1 = @min(fx + fw, sw);
    const y1 = @min(fy + fh, sh);
    if (x1 <= x0 or y1 <= y0) return null;
    return .{
        .x = @intCast(x0),
        .y = @intCast(y0),
        .w = @intCast(x1 - x0),
        .h = @intCast(y1 - y0),
        .ox = @intCast(fx - x0),
        .oy = @intCast(fy - y0),
        .fw = @intCast(fw),
        .fh = @intCast(fh),
    };
}

/// Where the callout pill goes: right of the agent cursor's arrow (its tip
/// at `tip` when that is inside the ring, else the target's centre) and below the ring, above it near the
/// bottom of the screen, kept on the screen (`raster.calloutPos`). It never
/// covers the target or the cursor when there is room.
fn calloutAt(ring: [4]i32, m: i32, pw: u32, ph: u32, scale: u32, sw: i32, sh: i32, tip: ?[2]i32) [2]i32 {
    const box = [4]i32{ ring[0] -| m, ring[1] -| m, std.math.clamp(ring[2], 4, 1 << 20) + 2 * m, std.math.clamp(ring[3], 4, 1 << 20) + 2 * m };
    const centre = [2]i32{ ring[0] +| @divTrunc(box[2], 2) -| m, ring[1] +| @divTrunc(box[3], 2) -| m };
    // The cursor's tip counts only inside the ring: elsewhere it is still
    // on its way from an earlier target, and will end at the centre.
    const t = if (tip) |p| (if (@as(i64, p[0]) >= box[0] and @as(i64, p[0]) < @as(i64, box[0]) + box[2] and @as(i64, p[1]) >= box[1] and @as(i64, p[1]) < @as(i64, box[1]) + box[3]) p else centre) else centre;
    const arrow = raster.cursorSize(1.55 * @as(f32, @floatFromInt(scale)));
    return raster.calloutPos(box, t, arrow.w, arrow.h, pw, ph, @intCast(4 * scale), .{ 0, 0, sw, sh });
}

/// Straight colours for a server that shows pixels without blending.
fn unpremultiply(px: []u32) void {
    for (px) |*p| {
        const a = p.* >> 24;
        if (a == 0 or a == 255) continue;
        var out: u32 = 0xff000000;
        inline for (.{ 0, 8, 16 }) |sh| {
            const c: u32 = (p.* >> sh) & 0xff;
            const v: u32 = @min(c * 255 / a, 255);
            out |= v << sh;
        }
        p.* = out;
    }
}

test "the ring is cut to the screen" {
    // A list 800 x 24000 inside a 1920 x 1080 screen, from y = 100.
    const b = ringBox(.{ 300, 100, 800, 24000 }, 6, 1920, 1080).?;
    try std.testing.expectEqual(@as(i32, 294), b.x);
    try std.testing.expectEqual(@as(i32, 94), b.y);
    try std.testing.expectEqual(@as(u32, 812), b.w);
    try std.testing.expectEqual(@as(u32, 1080 - 94), b.h);
    try std.testing.expectEqual(@as(i32, 0), b.oy);
    try std.testing.expectEqual(@as(i32, 24012), b.fh);
    // Off the top left: the window starts at 0 and the box at its offset.
    const c = ringBox(.{ -500, -40, 600, 100 }, 6, 1920, 1080).?;
    try std.testing.expectEqual(@as(i32, 0), c.x);
    try std.testing.expectEqual(@as(i32, -506), c.ox);
    try std.testing.expectEqual(@as(i32, -46), c.oy);
    try std.testing.expectEqual(@as(u32, 106), c.w);
    // Wholly off screen, and extreme values.
    try std.testing.expectEqual(@as(?RingBox, null), ringBox(.{ 3000, 10, 50, 50 }, 6, 1920, 1080));
    try std.testing.expectEqual(@as(?RingBox, null), ringBox(.{ std.math.minInt(i32), 0, std.math.maxInt(i32), 50 }, 6, 1920, 1080));
    try std.testing.expect(ringBox(.{ std.math.maxInt(i32), std.math.maxInt(i32), 10, 10 }, 6, 1920, 1080) == null);
    // The callout stays on the screen under a target taller than it.
    const at = calloutAt(.{ 300, 100, 800, 24000 }, 6, 120, 30, 1, 1920, 1080, null);
    try std.testing.expect(at[0] >= 0 and at[0] + 120 <= 1920);
    try std.testing.expect(at[1] >= 0 and at[1] + 30 <= 1080);
    // Below the ring, right of the cursor's arrow at the target's centre.
    const arrow = raster.cursorSize(1.55);
    try std.testing.expectEqual([2]i32{ 200 + @as(i32, @intCast(arrow.w)) + 4, 100 + 50 + 6 + 4 }, calloutAt(.{ 100, 100, 200, 50 }, 6, 120, 30, 1, 1920, 1080, null));
    // Right of where the cursor is, when it is inside the ring; a cursor
    // still elsewhere counts as at the centre.
    try std.testing.expectEqual(@as(i32, 150 + @as(i32, @intCast(arrow.w)) + 4), calloutAt(.{ 100, 100, 200, 50 }, 6, 120, 30, 1, 1920, 1080, .{ 150, 120 })[0]);
    try std.testing.expectEqual(calloutAt(.{ 100, 100, 200, 50 }, 6, 120, 30, 1, 1920, 1080, null), calloutAt(.{ 100, 100, 200, 50 }, 6, 120, 30, 1, 1920, 1080, .{ 900, 700 }));
}

test "the window shape keeps every row" {
    // A 4 x 600 hollow box: two runs on each inner row.
    var px: [4 * 600]u32 = @splat(0);
    for (0..600) |y| {
        px[y * 4] = 0xff000000;
        px[y * 4 + 3] = 0xff000000;
        if (y == 0 or y == 599) for (0..4) |x| {
            px[y * 4 + x] = 0xff000000;
        };
    }
    const n = opaqueRuns(&px, 4, 600, null);
    try std.testing.expectEqual(@as(usize, 2 * 598 + 2), n);
    var rects: [2 * 598 + 2]XRectangle = undefined;
    try std.testing.expectEqual(n, opaqueRuns(&px, 4, 600, &rects));
    try std.testing.expectEqual(@as(i16, 599), rects[n - 1].y);
    try std.testing.expectEqual(@as(u16, 4), rects[n - 1].width);
}

fn stubUnmap(_: *Display, _: c_ulong) callconv(.c) c_int {
    return 1;
}

test "a pause reports whether it took a window off the screen" {
    var u: Ui = .{ .f = undefined, .dpy = undefined, .root = 0 };
    u.f.XUnmapWindow = &stubUnmap;
    try std.testing.expect(!u.unmapAll());
    u.box.mapped = true;
    u.box_alpha = 1;
    try std.testing.expect(u.unmapAll());
    try std.testing.expect(!u.box.mapped);
    // The ring is drawn again when it comes back.
    try std.testing.expectEqual(@as(f32, -1), u.box_alpha);
    try std.testing.expect(!u.unmapAll());
}

test "unpremultiply restores straight colour" {
    var px = [_]u32{ 0x80404040, 0x00000000, 0xff123456 };
    unpremultiply(&px);
    try std.testing.expectEqual(@as(u32, 0xff7f7f7f), px[0]);
    try std.testing.expectEqual(@as(u32, 0), px[1]);
    try std.testing.expectEqual(@as(u32, 0xff123456), px[2]);
}

test "commands before enable are ignored and never start the thread" {
    if (thread_state.load(.acquire) != .none) return;
    command(.{ .point = .{ .x = 1, .y = 2, .press = false, .ghost = false } });
    command(.hide);
    try std.testing.expectEqual(.none, thread_state.load(.acquire));
}

test "a pause waits for the repaint in both modes" {
    try std.testing.expect(repaintWaitMs(false) > repaintWaitMs(true));
    try std.testing.expect(repaintWaitMs(true) >= 16);
}

// A callout with a grey theme accent and a UTF-8 label, for a screenshot:
// GLIDE_OVERLAY_SHOT2=<png path> with the live test.
test "live: callout with a grey accent and a UTF-8 label" {
    if (std.c.getenv("GLIDE_LIVE_TEST") == null) return error.SkipZigTest;
    const path = std.c.getenv("GLIDE_OVERLAY_SHOT2") orelse return error.SkipZigTest;
    if (unavailableReason() != null) return error.SkipZigTest;
    const E = struct {
        extern "c" fn _exit(code: c_int) noreturn;
        fn spawn(argv: [*:null]const ?[*:0]const u8) std.c.pid_t {
            const pid = std.c.fork();
            if (pid == 0) {
                _ = std.c.execve(argv[0].?, argv, std.c.environ);
                _exit(127);
            }
            return pid;
        }
    };
    const comp_argv = [_:null]?[*:0]const u8{ "/usr/bin/xcompmgr", null };
    const comp = if (std.c.access("/usr/bin/xcompmgr", 1) == 0) E.spawn(&comp_argv) else 0;
    defer if (comp > 0) {
        _ = std.c.kill(comp, .TERM);
        var st: c_int = 0;
        _ = std.c.waitpid(comp, &st, 0);
    };
    sleepMs(400);
    command(.{ .config = .{ .enable = true, .accent = 0x8a8a8a, .bg = 0x18181b, .fg = 0xfafafa, .reduce_motion = false } });
    command(.{ .point = .{ .x = 640, .y = 320, .press = false, .ghost = false } });
    command(.{ .ring = .{ .x = 560, .y = 300, .w = 160, .h = 40, .label = "Ouvrir le café – файл «Zürich»" } });
    sleepMs(400);
    const argv = [_:null]?[*:0]const u8{ "/usr/bin/import", "-window", "root", path, null };
    const pid = E.spawn(&argv);
    var st: c_int = 0;
    if (pid > 0) _ = std.c.waitpid(pid, &st, 0);
    std.debug.print("\nscreenshot {s}: {}\n", .{ path, pid > 0 and st == 0 });
    command(.{ .config = .{ .enable = false, .accent = 0x8a8a8a, .bg = 0x18181b, .fg = 0xfafafa, .reduce_motion = false } });
    sleepMs(100);
}
