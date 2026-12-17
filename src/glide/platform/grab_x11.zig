//! Reads an app's window pixels on X11 for OCR, on a display connection of
//! its own, converted to 8-bit grey (what Tesseract reads fastest). The
//! caller takes the agent cursor off the screen first (`overlay_x11.pause`).
//! Wayland has no X windows to read: null.
//!
//! `grabWindow` reads only the target process's own window: it finds the
//! top-level window whose _NET_WM_PID is the pid, `XGetImage`s that window
//! (not the root), and paints every part that another top-level window
//! above it covers one flat grey before OCR. X11 without a compositor keeps
//! no pixels for a covered part, so a covered part would show the window in
//! front (a masked password manager, say). The server is grabbed while the
//! stacking order is read and the pixels copied, so no window can appear in
//! between. A window covered whole is refused with a reason.

const std = @import("std");
const dom = @import("../dom.zig");
const dl = @import("linux_dl.zig");

const Display = opaque {};

/// The head of Xlib's XImage, up to the masks.
const XImage = extern struct {
    width: c_int,
    height: c_int,
    xoffset: c_int,
    format: c_int,
    data: ?[*]u8,
    byte_order: c_int,
    bitmap_unit: c_int,
    bitmap_bit_order: c_int,
    bitmap_pad: c_int,
    depth: c_int,
    bytes_per_line: c_int,
    bits_per_pixel: c_int,
    red_mask: c_ulong,
    green_mask: c_ulong,
    blue_mask: c_ulong,
};

const ErrorHandler = ?*const fn (*Display, *anyopaque) callconv(.c) c_int;

/// Installed for good, never restored: a restore on this thread could put
/// Xlib's exiting default back while the overlay thread relies on a no-op
/// (see `overlay_x11.ignoreXError`).
fn ignoreXError(_: *Display, _: *anyopaque) callconv(.c) c_int {
    return 0;
}

const Fns = struct {
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XDefaultRootWindow: *const fn (*Display) callconv(.c) c_ulong,
    XDefaultScreen: *const fn (*Display) callconv(.c) c_int,
    XDisplayWidth: *const fn (*Display, c_int) callconv(.c) c_int,
    XDisplayHeight: *const fn (*Display, c_int) callconv(.c) c_int,
    XGetImage: *const fn (*Display, c_ulong, c_int, c_int, c_uint, c_uint, c_ulong, c_int) callconv(.c) ?*XImage,
    XDestroyImage: *const fn (*XImage) callconv(.c) c_int,
    XSetErrorHandler: *const fn (ErrorHandler) callconv(.c) ErrorHandler,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,
    // The stacking order and window owners, for `grabWindow`.
    XQueryTree: *const fn (*Display, c_ulong, *c_ulong, *c_ulong, *?[*]c_ulong, *c_uint) callconv(.c) c_int,
    XGetWindowAttributes: *const fn (*Display, c_ulong, *WindowAttributes) callconv(.c) c_int,
    XTranslateCoordinates: *const fn (*Display, c_ulong, c_ulong, c_int, c_int, *c_int, *c_int, *c_ulong) callconv(.c) c_int,
    XInternAtom: *const fn (*Display, [*:0]const u8, c_int) callconv(.c) c_ulong,
    XGetWindowProperty: *const fn (*Display, c_ulong, c_ulong, c_long, c_long, c_int, c_ulong, *c_ulong, *c_int, *c_ulong, *c_ulong, *?[*]u8) callconv(.c) c_int,
    XFree: *const fn (?*anyopaque) callconv(.c) c_int,
    XGrabServer: *const fn (*Display) callconv(.c) c_int,
    XUngrabServer: *const fn (*Display) callconv(.c) c_int,
    XGetSelectionOwner: *const fn (*Display, c_ulong) callconv(.c) c_ulong,
};

/// XWindowAttributes from Xlib.h.
const WindowAttributes = extern struct {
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

/// An 8-bit grey image; `x`, `y` is its top-left corner on the screen.
pub const Gray = struct {
    px: []u8,
    w: u32,
    h: u32,
    x: i32,
    y: i32,

    pub fn deinit(g: Gray, gpa: std.mem.Allocator) void {
        gpa.free(g.px);
    }
};

var state: enum { untried, ok, missing } = .untried;
var fns: Fns = undefined;
var dpy: *Display = undefined;

fn open() bool {
    switch (state) {
        .ok => return true,
        .missing => return false,
        .untried => {},
    }
    state = .missing;
    if (std.c.getenv("DISPLAY") == null) return false;
    if (std.c.getenv("WAYLAND_DISPLAY")) |w| if (std.mem.span(w).len > 0) return false;
    var libs: [1]std.DynLib = .{dl.open(&.{ "libX11.so.6", "libX11.so" }) orelse return false};
    fns = dl.bind(Fns, &libs) orelse return false;
    dpy = fns.XOpenDisplay(null) orelse return false;
    _ = fns.XSetErrorHandler(&ignoreXError);
    state = .ok;
    return true;
}

/// Why `grab` returns null, for the engine's reply.
pub fn unavailableReason() []const u8 {
    if (std.c.getenv("WAYLAND_DISPLAY") != null) return "Wayland session: OCR needs to read the screen through X11";
    if (std.c.getenv("DISPLAY") == null) return "no X display to read for OCR";
    return "cannot read the screen";
}

/// A shown top-level window (a root child) in stacking order: its outer
/// rectangle on the screen, the process that owns it (_NET_WM_PID on it or
/// on the client window inside a window manager's frame; 0 when it does not
/// say), and that client window with its rectangle.
pub const Top = struct { rect: dom.Rect, pid: i64, client: c_ulong = 0, client_rect: dom.Rect };

/// What to read for OCR: the target's client window (index into the
/// tops), the part of the screen to read, and the parts of that the windows
/// above it cover.
pub const Plan = struct {
    target: usize,
    region: dom.Rect,
    covers: [max_covers]dom.Rect = undefined,
    n: usize = 0,
    /// One window above covers the whole region.
    covered: bool = false,
};
const max_covers = 32;

fn meet(a: dom.Rect, b: dom.Rect) ?dom.Rect {
    const x0 = @max(@as(i64, a.x), b.x);
    const y0 = @max(@as(i64, a.y), b.y);
    const x1 = @min(@as(i64, a.x) + a.w, @as(i64, b.x) + b.w);
    const y1 = @min(@as(i64, a.y) + a.h, @as(i64, b.y) + b.h);
    if (x1 <= x0 or y1 <= y0) return null;
    return .{ .x = @intCast(x0), .y = @intCast(y0), .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
}

fn area(r: dom.Rect) i64 {
    return @as(i64, r.w) * r.h;
}

/// Picks `pid`'s window that shares the most of `rect` (the higher one on a
/// tie), reads `rect` clipped to it and to `screen`, and lists the parts of
/// that the windows of other processes above it cover. Null when no window
/// of `pid` meets `rect`, or more windows cover it than a plan holds.
pub fn plan(tops: []const Top, rect: dom.Rect, screen: dom.Rect, pid: i64) ?Plan {
    if (pid <= 0) return null;
    var best: ?usize = null;
    var best_area: i64 = 0;
    for (tops, 0..) |t, i| {
        if (t.pid != pid) continue;
        const m = meet(t.client_rect, rect) orelse continue;
        if (area(m) >= best_area) {
            best = i;
            best_area = area(m);
        }
    }
    const target = best orelse return null;
    const region = meet(meet(rect, tops[target].client_rect) orelse return null, screen) orelse return null;
    var p: Plan = .{ .target = target, .region = region };
    for (tops[target + 1 ..]) |t| {
        if (t.pid == pid) continue;
        const c = meet(t.rect, region) orelse continue;
        if (c.x == region.x and c.y == region.y and c.w == region.w and c.h == region.h) p.covered = true;
        if (p.n == max_covers) return null;
        p.covers[p.n] = c;
        p.n += 1;
    }
    return p;
}

/// What `grabWindow` got.
pub const Grabbed = union(enum) {
    image: Gray,
    /// Why nothing was read, for the engine's reply.
    refused: []const u8,
};

/// `pid`'s own window pixels inside `rect`, in grey, with the parts other
/// windows cover painted flat (see the file comment).
pub fn grabWindow(gpa: std.mem.Allocator, rect: dom.Rect, pid: i64) Grabbed {
    if (!open()) return .{ .refused = unavailableReason() };
    const f = &fns;
    _ = f.XSetErrorHandler(&ignoreXError);
    const scr = f.XDefaultScreen(dpy);
    const screen: dom.Rect = .{ .w = f.XDisplayWidth(dpy, scr), .h = f.XDisplayHeight(dpy, scr) };
    _ = f.XGrabServer(dpy);
    defer {
        _ = f.XUngrabServer(dpy);
        _ = f.XSync(dpy, 0);
    }
    var buf: [512]Top = undefined;
    const tops = listTops(&buf, screen, composited(scr));
    const p = plan(tops, rect, screen, pid) orelse return .{ .refused = "no window of the app is shown there, or too many windows cover it" };
    if (p.covered) return .{ .refused = "another window covers the app's window" };
    if (p.region.w < 8 or p.region.h < 8) return .{ .refused = "the app's window is too small to read" };
    const t = tops[p.target];
    const w: u32 = @intCast(p.region.w);
    const h: u32 = @intCast(p.region.h);
    // AllPlanes, ZPixmap (2); coordinates inside the client window.
    const img = f.XGetImage(dpy, t.client, p.region.x - t.client_rect.x, p.region.y - t.client_rect.y, w, h, ~@as(c_ulong, 0), 2);
    _ = f.XSync(dpy, 0);
    const im = img orelse return .{ .refused = "cannot read the app's window" };
    defer _ = f.XDestroyImage(im);
    if (im.bits_per_pixel != 32 or im.data == null or im.width != w or im.height != h) return .{ .refused = "cannot read the app's window" };
    const px = gpa.alloc(u8, @as(usize, w) * h) catch return .{ .refused = "out of memory" };
    toGray(px, im.data.?, w, h, @intCast(im.bytes_per_line), im.red_mask == 0xff0000);
    blank(px, w, p.region, p.covers[0..p.n]);
    return .{ .image = .{ .px = px, .w = w, .h = h, .x = p.region.x, .y = p.region.y } };
}

/// What a covered part is painted: one flat grey has no text.
const blank_grey: u8 = 128;

/// Paints the parts of `covers` (screen rectangles inside `region`) in a
/// grey image of `region` flat.
fn blank(px: []u8, w: u32, region: dom.Rect, covers: []const dom.Rect) void {
    for (covers) |c| {
        const x0: usize = @intCast(c.x - region.x);
        const y0: usize = @intCast(c.y - region.y);
        for (y0..y0 + @as(usize, @intCast(c.h))) |y| @memset(px[y * w + x0 ..][0..@intCast(c.w)], blank_grey);
    }
}

/// Whether a compositing manager runs on screen `scr` (it owns the
/// _NET_WM_CM_S<scr> selection). Then every top-level window is drawn off
/// screen first, and `XGetImage` of a window gives its own pixels.
fn composited(scr: c_int) bool {
    var name: [32]u8 = undefined;
    const z = std.fmt.bufPrint(&name, "_NET_WM_CM_S{d}\x00", .{scr}) catch return false;
    return fns.XGetSelectionOwner(dpy, fns.XInternAtom(dpy, @ptrCast(z.ptr), 0)) != 0;
}

/// Whether a shown top-level window is a compositor's overlay window (the
/// Composite extension's, which mutter, KWin and picom draw the whole
/// screen into): with a compositor running, an override-redirect window of
/// no process that covers the whole screen. It is not a cover: windows are
/// read from their own off-screen pixels then. Unverified with such a
/// compositor here (only xcompmgr, which draws to the root, is installed).
pub fn isCompositorOverlay(t: Top, override_redirect: bool, screen: dom.Rect, with_compositor: bool) bool {
    if (!with_compositor or !override_redirect or t.pid != 0) return false;
    const r = t.rect;
    return r.x <= screen.x and r.y <= screen.y and @as(i64, r.x) + r.w >= @as(i64, screen.x) + screen.w and @as(i64, r.y) + r.h >= @as(i64, screen.y) + screen.h;
}

/// The shown top-level windows, bottom first, at most `out.len`.
fn listTops(out: []Top, screen: dom.Rect, with_compositor: bool) []Top {
    const f = &fns;
    const root = f.XDefaultRootWindow(dpy);
    var kids: [1024]c_ulong = undefined;
    var n: usize = 0;
    for (children(root, &kids)) |win| {
        if (n == out.len) break;
        var a: WindowAttributes = undefined;
        if (f.XGetWindowAttributes(dpy, win, &a) == 0) continue;
        // IsViewable is 2; InputOnly (class 2) windows draw nothing.
        if (a.map_state != 2 or a.class == 2) continue;
        const rect: dom.Rect = .{ .x = a.x, .y = a.y, .w = a.width + 2 * a.border_width, .h = a.height + 2 * a.border_width };
        var top: Top = .{ .rect = rect, .pid = 0, .client = win, .client_rect = .{ .x = a.x + a.border_width, .y = a.y + a.border_width, .w = a.width, .h = a.height } };
        if (pidOf(win)) |pid| {
            top.pid = pid;
        } else if (findClient(win, 2)) |c| {
            top.pid = c.pid;
            top.client = c.win;
            top.client_rect = c.rect;
        }
        if (isCompositorOverlay(top, a.override_redirect != 0, screen, with_compositor)) continue;
        out[n] = top;
        n += 1;
    }
    return out[0..n];
}

/// The first viewable window under `win` (a window manager's frame), at
/// most `depth` levels down, that has _NET_WM_PID.
fn findClient(win: c_ulong, depth: u32) ?struct { win: c_ulong, pid: i64, rect: dom.Rect } {
    if (depth == 0) return null;
    const f = &fns;
    var kids: [32]c_ulong = undefined;
    for (children(win, &kids)) |k| {
        if (pidOf(k)) |pid| {
            var a: WindowAttributes = undefined;
            if (f.XGetWindowAttributes(dpy, k, &a) == 0 or a.map_state != 2) continue;
            var rx: c_int = 0;
            var ry: c_int = 0;
            var child: c_ulong = 0;
            if (f.XTranslateCoordinates(dpy, k, f.XDefaultRootWindow(dpy), 0, 0, &rx, &ry, &child) == 0) continue;
            return .{ .win = k, .pid = pid, .rect = .{ .x = rx, .y = ry, .w = a.width, .h = a.height } };
        }
        if (findClient(k, depth - 1)) |c| return c;
    }
    return null;
}

fn children(win: c_ulong, out: []c_ulong) []c_ulong {
    var root: c_ulong = 0;
    var parent: c_ulong = 0;
    var kids: ?[*]c_ulong = null;
    var count: c_uint = 0;
    if (fns.XQueryTree(dpy, win, &root, &parent, &kids, &count) == 0) return out[0..0];
    const k = kids orelse return out[0..0];
    defer _ = fns.XFree(k);
    const m = @min(count, out.len);
    @memcpy(out[0..m], k[0..m]);
    return out[0..m];
}

var pid_atom: c_ulong = 0;

/// _NET_WM_PID of `win`, or null.
fn pidOf(win: c_ulong) ?i64 {
    const f = &fns;
    if (pid_atom == 0) pid_atom = f.XInternAtom(dpy, "_NET_WM_PID", 0);
    var actual: c_ulong = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: ?[*]u8 = null;
    // XA_CARDINAL is 6.
    if (f.XGetWindowProperty(dpy, win, pid_atom, 0, 1, 0, 6, &actual, &format, &n, &after, &data) != 0) return null;
    const d = data orelse return null;
    defer _ = f.XFree(d);
    if (format != 32 or n < 1) return null;
    const v = @as(*align(1) const c_ulong, @ptrCast(d)).*;
    const pid: i64 = @intCast(v & 0x7fffffff);
    return if (pid > 0) pid else null;
}

/// 32-bit pixels (B, G, R, X in memory when `bgr`) to luma.
fn toGray(out: []u8, data: [*]const u8, w: u32, h: u32, stride: usize, bgr: bool) void {
    for (0..h) |y| {
        const row = data + y * stride;
        for (0..w) |x| {
            const p = row + x * 4;
            const r: u32 = if (bgr) p[2] else p[0];
            const g: u32 = p[1];
            const b: u32 = if (bgr) p[0] else p[2];
            out[y * w + x] = @intCast((r * 77 + g * 150 + b * 29) >> 8);
        }
    }
}

test "grey conversion" {
    const data = [_]u8{ 0, 0, 255, 0, 255, 255, 255, 0, 0, 0, 0, 0, 255, 0, 0, 0 };
    var out: [4]u8 = undefined;
    toGray(&out, &data, 2, 2, 8, true);
    try std.testing.expectEqual(@as(u8, 76), out[0]); // pure red
    try std.testing.expectEqual(@as(u8, 255), out[1]); // white
    try std.testing.expectEqual(@as(u8, 0), out[2]); // black
    try std.testing.expectEqual(@as(u8, 28), out[3]); // pure blue
    try std.testing.expectEqual(@as(usize, 48), @offsetOf(XImage, "bits_per_pixel"));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(XImage, "data"));
}

test "window grab plan: only the app's window, covered parts listed" {
    const t = std.testing;
    const screen: dom.Rect = .{ .w = 1000, .h = 800 };
    const app: Top = .{ .rect = .{ .x = 100, .y = 100, .w = 400, .h = 300 }, .pid = 7, .client_rect = .{ .x = 100, .y = 120, .w = 400, .h = 280 } };
    const below: Top = .{ .rect = .{ .x = 0, .y = 0, .w = 1000, .h = 800 }, .pid = 9, .client_rect = .{ .w = 1000, .h = 800 } };
    const dialog: Top = .{ .rect = .{ .x = 150, .y = 150, .w = 50, .h = 50 }, .pid = 7, .client_rect = .{ .x = 150, .y = 150, .w = 50, .h = 50 } };
    const vault: Top = .{ .rect = .{ .x = 450, .y = 350, .w = 200, .h = 200 }, .pid = 11, .client_rect = .{ .x = 450, .y = 350, .w = 200, .h = 200 } };
    const tops = [_]Top{ below, app, dialog, vault };
    const p = plan(&tops, .{ .x = 90, .y = 90, .w = 420, .h = 320 }, screen, 7).?;
    try t.expectEqual(@as(usize, 1), p.target);
    // Clipped to the client window (no title bar from the frame).
    try t.expectEqual(dom.Rect{ .x = 100, .y = 120, .w = 400, .h = 280 }, p.region);
    // The window below and the app's own dialog are not covers; the other
    // app's window above is, clipped to the region.
    try t.expectEqual(@as(usize, 1), p.n);
    try t.expectEqual(dom.Rect{ .x = 450, .y = 350, .w = 50, .h = 50 }, p.covers[0]);
    try t.expect(!p.covered);
    // Covered whole by a window above.
    const full: Top = .{ .rect = .{ .w = 1000, .h = 800 }, .pid = 11, .client_rect = .{ .w = 1000, .h = 800 } };
    try t.expect(plan(&[_]Top{ app, full }, app.client_rect, screen, 7).?.covered);
    // No window of the pid there.
    try t.expect(plan(&tops, .{ .x = 700, .y = 600, .w = 50, .h = 50 }, screen, 7) == null);
    try t.expect(plan(&tops, app.rect, screen, 8) == null);
    // Off screen parts are not read.
    try t.expectEqual(@as(i32, 600), plan(&[_]Top{.{ .rect = .{ .x = 400, .w = 900, .h = 100 }, .pid = 7, .client_rect = .{ .x = 400, .w = 900, .h = 100 } }}, .{ .x = 400, .w = 900, .h = 100 }, screen, 7).?.region.w);
}

test "a compositor's overlay window is not a cover" {
    const t = std.testing;
    const screen: dom.Rect = .{ .w = 1920, .h = 1080 };
    const cow: Top = .{ .rect = .{ .w = 1920, .h = 1080 }, .pid = 0, .client_rect = .{ .w = 1920, .h = 1080 } };
    try t.expect(isCompositorOverlay(cow, true, screen, true));
    // Not without a compositor, not a window of a process, not a normal
    // window, not one that leaves part of the screen.
    try t.expect(!isCompositorOverlay(cow, true, screen, false));
    try t.expect(!isCompositorOverlay(.{ .rect = cow.rect, .pid = 42, .client_rect = cow.rect }, true, screen, true));
    try t.expect(!isCompositorOverlay(cow, false, screen, true));
    try t.expect(!isCompositorOverlay(.{ .rect = .{ .w = 1920, .h = 1000 }, .pid = 0, .client_rect = cow.rect }, true, screen, true));
}

test "window grab blanks covered parts" {
    var px: [6 * 4]u8 = @splat(0);
    blank(&px, 6, .{ .x = 10, .y = 20, .w = 6, .h = 4 }, &.{.{ .x = 14, .y = 22, .w = 2, .h = 2 }});
    try std.testing.expectEqual(@as(u8, 0), px[2 * 6 + 3]);
    try std.testing.expectEqual(blank_grey, px[2 * 6 + 4]);
    try std.testing.expectEqual(blank_grey, px[3 * 6 + 5]);
    try std.testing.expectEqual(@as(u8, 0), px[1 * 6 + 5]);
}

/// Windows the live test maps over the app.
const TestFns = struct {
    XCreateSimpleWindow: *const fn (*Display, c_ulong, c_int, c_int, c_uint, c_uint, c_uint, c_ulong, c_ulong) callconv(.c) c_ulong,
    XMapRaised: *const fn (*Display, c_ulong) callconv(.c) c_int,
    XDestroyWindow: *const fn (*Display, c_ulong) callconv(.c) c_int,
};

fn sleepMs(n: u64) void {
    var ts: std.c.timespec = .{ .sec = @intCast(n / 1000), .nsec = @intCast((n % 1000) * std.time.ns_per_ms) };
    _ = std.c.nanosleep(&ts, null);
}

// A window of another process mapped over the app is never read: a part it
// covers comes back flat grey, and a window covered whole is refused.
test "live: OCR grab reads only the app's own window" {
    if (std.c.getenv("GLIDE_LIVE_TEST") == null) return error.SkipZigTest;
    const t = std.testing;
    if (!open()) return error.SkipZigTest;
    var libs: [1]std.DynLib = .{dl.open(&.{ "libX11.so.6", "libX11.so" }) orelse return error.SkipZigTest};
    const tf = dl.bind(TestFns, &libs) orelse return error.SkipZigTest;
    // The largest window that says whose it is (the widget factory).
    var buf: [512]Top = undefined;
    var app: ?Top = null;
    for (listTops(&buf, .{ .w = 1 << 20, .h = 1 << 20 }, false)) |top| if (top.pid > 0 and (app == null or area(top.client_rect) > area(app.?.client_rect))) {
        app = top;
    };
    const a = app orelse return error.SkipZigTest;
    const r = a.client_rect;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // Unobstructed: the window's own pixels, not all flat.
    const clear = grabWindow(arena.allocator(), r, a.pid);
    try t.expect(clear == .image);
    try t.expect(std.mem.indexOfNone(u8, clear.image.px, &.{blank_grey}) != null);
    // A white window of no process over the top-left quarter.
    const root = fns.XDefaultRootWindow(dpy);
    const qw: u32 = @intCast(@divTrunc(r.w, 4));
    const qh: u32 = @intCast(@divTrunc(r.h, 4));
    const cover = tf.XCreateSimpleWindow(dpy, root, r.x + 10, r.y + 10, qw, qh, 0, 0, 0xffffff);
    defer {
        _ = tf.XDestroyWindow(dpy, cover);
        _ = fns.XSync(dpy, 0);
    }
    _ = tf.XMapRaised(dpy, cover);
    _ = fns.XSync(dpy, 0);
    sleepMs(100);
    const part = grabWindow(arena.allocator(), r, a.pid);
    try t.expect(part == .image);
    const g = part.image;
    // Inside the cover: flat grey, not the white window.
    for (20..@as(usize, qh)) |y| for (20..@as(usize, qw)) |x| {
        try t.expectEqual(blank_grey, g.px[y * g.w + x]);
    };
    try t.expect(std.mem.indexOfNone(u8, g.px[(@as(usize, qh) + 20) * g.w ..], &.{blank_grey}) != null);
    // Covered whole: refused.
    const full = tf.XCreateSimpleWindow(dpy, root, r.x - 5, r.y - 5, @intCast(r.w + 10), @intCast(r.h + 10), 0, 0, 0xffffff);
    defer {
        _ = tf.XDestroyWindow(dpy, full);
        _ = fns.XSync(dpy, 0);
    }
    _ = tf.XMapRaised(dpy, full);
    _ = fns.XSync(dpy, 0);
    sleepMs(100);
    const none = grabWindow(arena.allocator(), r, a.pid);
    try t.expect(none == .refused);
    std.debug.print("\nOCR grab of pid {d}: covered whole -> \"{s}\"\n", .{ a.pid, none.refused });
}
