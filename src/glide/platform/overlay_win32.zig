//! Glide's on-screen agent cursor on Windows: a dark arrow with a light
//! outline and an accent halo that glides to each target, a click ripple, a
//! target ring with a short callout, and a dotted drag path. The pixels come
//! from `raster.zig` through `windows_tables.zig` (the same look as the
//! Linux overlay); this file only owns the windows. Compile-checked only.
//!
//! Each piece is a small layered window (`WS_EX_LAYERED | WS_EX_TRANSPARENT
//! | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE`): clicks pass
//! through, it never takes focus, and Alt+Tab, the taskbar and the engine's
//! own window search skip it. `UpdateLayeredWindow` takes the premultiplied
//! ARGB pixels as they are. From Windows 10 2004 the windows are excluded
//! from screen captures, so OCR grabs and screenshots do not see them.
//! Older builds would show them as black boxes in every capture instead, so
//! there they stay capturable, and the OCR grab blanks them like any other
//! window over its target.
//!
//! A helper thread of our own owns the windows: `command` copies the
//! request into a small queue and wakes it, so the engine never waits on a
//! redraw. The thread is per-monitor DPI aware, so its coordinates are the
//! engine's physical pixels, and it redraws every 16 ms only while
//! something moves or fades; otherwise it sleeps in
//! `MsgWaitForMultipleObjectsEx`.

const std = @import("std");
const backend = @import("../backend.zig");
const raster = @import("../raster.zig");
const w = @import("windows_sys.zig");
const tables = @import("windows_tables.zig");

const label_cap = raster.max_label + 8;

/// One queued request, with its label copied.
const Cmd = struct {
    kind: std.meta.Tag(backend.Overlay),
    a: [4]i32 = .{ 0, 0, 0, 0 },
    press: bool = false,
    ghost: bool = false,
    enable: bool = false,
    reduce_motion: bool = false,
    colors: tables.OverlayColors = .{},
    label: [label_cap]u8 = undefined,
    label_len: u8 = 0,
};

/// Guards everything below. `command` may run on any thread: the engine
/// shows the cursor under its call lock, while the app's `overlay` op skips
/// that lock.
var lock: w.SRWLOCK = .{};
var queue: [32]Cmd = undefined;
var queue_head: usize = 0;
var queue_len: usize = 0;
var thread_id: u32 = 0;
var enabled = false;
var state: enum { idle, running, failed } = .idle;

const wm_wake = w.WM_APP + 0x48;
/// The window class of every overlay window (the OCR grab looks for it).
pub const class = "VouyGlideOverlay";
const class_name = std.unicode.utf8ToUtf16LeStringLiteral(class);
/// Set when an overlay window could not be kept out of captures, so the
/// OCR grab must blank it like any other window.
pub var capturable = std.atomic.Value(bool).init(false);

/// The `overlay` hook: queues `cmd` for the overlay thread and returns at
/// once. Commands are dropped until a `config` enables the overlay.
pub fn command(cmd: backend.Overlay) void {
    var c: Cmd = .{ .kind = cmd };
    switch (cmd) {
        .config => |cf| {
            c.enable = cf.enable;
            c.reduce_motion = cf.reduce_motion;
            c.colors = .{ .accent = cf.accent & 0xffffff, .bg = cf.bg & 0xffffff, .fg = cf.fg & 0xffffff };
        },
        .point => |p| {
            c.a = .{ p.x, p.y, 0, 0 };
            c.press = p.press;
            c.ghost = p.ghost;
        },
        .drag => |d| c.a = .{ d.x, d.y, d.to_x, d.to_y },
        .ring => |r| {
            c.a = .{ r.x, r.y, r.w, r.h };
            c.label_len = @intCast(raster.copyLabel(&c.label, r.label));
        },
        .hide => {},
    }
    w.AcquireSRWLockExclusive(&lock);
    if (cmd == .config) {
        enabled = c.enable;
        if (c.enable) _ = start();
    }
    if (state != .running or (!enabled and cmd != .config)) {
        w.ReleaseSRWLockExclusive(&lock);
        return;
    }
    const tid = thread_id;
    if (queue_len == queue.len) {
        // Full: the oldest request is stale anyway.
        queue_head = (queue_head + 1) % queue.len;
        queue_len -= 1;
    }
    queue[(queue_head + queue_len) % queue.len] = c;
    queue_len += 1;
    w.ReleaseSRWLockExclusive(&lock);
    // Before the thread has its queue this fails; it drains the request
    // queue as soon as it starts.
    if (w.msgs()) |m| _ = m.PostThreadMessageW(tid, wm_wake, 0, 0);
}

/// Starts the overlay thread once, with `lock` held. Loads the tables it
/// uses first, so a missing DLL fails here and not on the thread.
fn start() bool {
    switch (state) {
        .running => return true,
        .failed => return false,
        .idle => {},
    }
    state = .failed;
    if (!w.load()) return false;
    _ = w.msgs() orelse return false;
    _ = w.gdi() orelse return false;
    const h = w.CreateThread(null, 256 * 1024, main, null, 0, &thread_id) orelse return false;
    _ = w.CloseHandle(h);
    state = .running;
    return true;
}

fn take(out: *Cmd) bool {
    w.AcquireSRWLockExclusive(&lock);
    defer w.ReleaseSRWLockExclusive(&lock);
    if (queue_len == 0) return false;
    out.* = queue[queue_head];
    queue_head = (queue_head + 1) % queue.len;
    queue_len -= 1;
    return true;
}

fn nowMs() i64 {
    var freq: i64 = 0;
    var t: i64 = 0;
    _ = w.QueryPerformanceFrequency(&freq);
    _ = w.QueryPerformanceCounter(&t);
    return @divTrunc(t, @max(@divTrunc(freq, 1000), 1));
}

fn wndProc(hwnd: w.HWND, msg: u32, wp: usize, lp: isize) callconv(.winapi) isize {
    if (msg == w.WM_NCHITTEST) return w.HTTRANSPARENT;
    return w.gdi().?.DefWindowProcW(hwnd, msg, wp, lp);
}

/// One layered window and the DIB it shows.
const Surface = struct {
    hwnd: ?w.HWND = null,
    dc: ?w.HDC = null,
    bmp: ?w.HGDIOBJ = null,
    old: ?w.HGDIOBJ = null,
    bits: ?[*]u32 = null,
    w: u32 = 0,
    h: u32 = 0,
    shown: bool = false,
    /// Put it back on top at the next present: a newer topmost window may
    /// have covered it.
    raise: bool = false,

    /// Makes the window and a `width` x `height` DIB; false when Windows
    /// refuses either.
    fn ensure(s: *Surface, g: *const w.Gdi, width: u32, height: u32) bool {
        if (width == 0 or height == 0) return false;
        if (s.hwnd == null) {
            const ex = w.WS_EX_LAYERED | w.WS_EX_TRANSPARENT | w.WS_EX_TOPMOST | w.WS_EX_TOOLWINDOW | w.WS_EX_NOACTIVATE;
            const hwnd = g.CreateWindowExW(ex, class_name, std.unicode.utf8ToUtf16LeStringLiteral("Vouy Glide"), w.WS_POPUP, 0, 0, 1, 1, null, null, w.GetModuleHandleW(null), null) orelse return false;
            // Before 10 2004 this value means WDA_MONITOR: a black box in
            // every screen share, recording and screenshot.
            const excluded = tables.excludesFromCapture(w.osBuild()) and
                if (g.SetWindowDisplayAffinity) |f| f(hwnd, w.WDA_EXCLUDEFROMCAPTURE) != 0 else false;
            if (!excluded) capturable.store(true, .release);
            s.hwnd = hwnd;
        }
        if (s.dc == null) s.dc = g.CreateCompatibleDC(null) orelse return false;
        if (s.bits != null and s.w == width and s.h == height) return true;
        if (s.bmp) |b| {
            _ = g.SelectObject(s.dc.?, s.old.?);
            _ = g.DeleteObject(b);
            s.bmp = null;
            s.bits = null;
        }
        const info: w.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = @intCast(width), .biHeight = -@as(i32, @intCast(height)) } };
        var bits: ?*anyopaque = null;
        const bmp = g.CreateDIBSection(s.dc, &info, w.DIB_RGB_COLORS, &bits, null, 0) orelse return false;
        s.old = g.SelectObject(s.dc.?, bmp);
        s.bmp = bmp;
        s.bits = @ptrCast(@alignCast(bits orelse return false));
        s.w = width;
        s.h = height;
        return true;
    }

    fn canvas(s: *Surface) raster.Canvas {
        return raster.Canvas.init(s.bits.?[0 .. @as(usize, s.w) * s.h], s.w, s.h);
    }

    /// Shows the DIB at screen point (x, y) with constant `alpha`, above
    /// other topmost windows, without activating anything.
    fn present(s: *Surface, g: *const w.Gdi, x: i32, y: i32, alpha: u8) void {
        const hwnd = s.hwnd orelse return;
        const dst: w.POINT = .{ .x = x, .y = y };
        const src: w.POINT = .{};
        const size: w.SIZE = .{ .cx = @intCast(s.w), .cy = @intCast(s.h) };
        const blend: w.BLENDFUNCTION = .{ .SourceConstantAlpha = alpha, .AlphaFormat = w.AC_SRC_ALPHA };
        _ = g.UpdateLayeredWindow(hwnd, null, &dst, &size, s.dc, &src, 0, &blend, w.ULW_ALPHA);
        if (!s.shown) _ = g.ShowWindow(hwnd, w.SW_SHOWNOACTIVATE);
        if (!s.shown or s.raise) _ = g.SetWindowPos(hwnd, w.HWND_TOPMOST, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE);
        s.shown = true;
        s.raise = false;
    }

    fn hide(s: *Surface, g: *const w.Gdi) void {
        if (!s.shown) return;
        if (s.hwnd) |h| _ = g.ShowWindow(h, w.SW_HIDE);
        s.shown = false;
    }
};

/// The monitor rectangle and scale (1 at 96 DPI) at a screen point.
fn monitorAt(g: *const w.Gdi, x: i32, y: i32) struct { rect: tables.Rect, scale: f32 } {
    var out: tables.Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    var scale: f32 = 1;
    if (g.MonitorFromPoint(.{ .x = x, .y = y }, w.MONITOR_DEFAULTTONEAREST)) |mon| {
        var info: w.MONITORINFO = .{};
        if (w.api.GetMonitorInfoW(mon, &info) != 0) {
            const r = info.rcMonitor;
            out = .{ .x = r.left, .y = r.top, .w = r.right - r.left, .h = r.bottom - r.top };
        }
        if (g.GetDpiForMonitor) |f| {
            var dx: u32 = 96;
            var dy: u32 = 96;
            if (f(mon, 0, &dx, &dy) >= 0 and dx > 0) scale = std.math.clamp(@as(f32, @floatFromInt(dx)) / 96, 1, 4);
        }
    }
    return .{ .rect = out, .scale = scale };
}

/// The overlay thread's state.
const Overlay = struct {
    g: *const w.Gdi,
    colors: tables.OverlayColors = .{},
    reduce_motion: bool = false,

    cursor: Surface = .{},
    cur_on: bool = false,
    from: [2]i32 = .{ 0, 0 },
    to: [2]i32 = .{ 0, 0 },
    pos: [2]i32 = .{ 0, 0 },
    move_at: i64 = 0,
    move_ms: i64 = tables.overlay_move_ms,
    press_at: ?i64 = null,
    ghost: bool = false,
    last_cmd: i64 = 0,
    /// The cursor pixels must be drawn again (colours, scale, ghost, ripple).
    dirty: bool = true,
    scale: f32 = 0,
    cur_alpha: u8 = 0,

    ring: Surface = .{},
    ring_at: ?i64 = null,
    ring_pos: [2]i32 = .{ 0, 0 },
    ring_alpha: u8 = 0,

    drag: Surface = .{},
    drag_at: ?i64 = null,
    drag_pos: [2]i32 = .{ 0, 0 },
    drag_alpha: u8 = 0,

    fn apply(o: *Overlay, c: *const Cmd, now: i64) void {
        switch (c.kind) {
            .config => {
                o.colors = c.colors;
                o.reduce_motion = c.reduce_motion;
                o.dirty = true;
                if (!c.enable) o.hideAll();
            },
            .point => o.pointTo(c.a[0], c.a[1], c.press, c.ghost, now, tables.overlay_move_ms),
            .drag => {
                o.showDrag(c.a[0], c.a[1], c.a[2], c.a[3], now);
                o.pointTo(c.a[0], c.a[1], false, false, now, 0);
                o.pointTo(c.a[2], c.a[3], false, false, now, tables.overlay_drag_move_ms);
            },
            .ring => o.showRing(c.a, c.label[0..c.label_len], now),
            .hide => o.hideAll(),
        }
    }

    fn pointTo(o: *Overlay, x: i32, y: i32, press: bool, ghost: bool, now: i64, dur: i64) void {
        // The cursor first appears at its target; after that it glides
        // from wherever it is drawn now.
        o.from = if (o.cur_on) o.pos else .{ x, y };
        o.to = .{ x, y };
        o.move_at = now;
        o.move_ms = if (o.reduce_motion) 0 else dur;
        if (o.move_ms == 0) o.pos = o.to;
        if (press) o.press_at = now;
        if (ghost != o.ghost) o.dirty = true;
        o.ghost = ghost;
        o.last_cmd = now;
        o.cur_on = true;
        o.cursor.raise = true;
    }

    fn showRing(o: *Overlay, a: [4]i32, label: []const u8, now: i64) void {
        const mon = monitorAt(o.g, a[0] +| @divTrunc(a[2], 2), a[1] +| @divTrunc(a[3], 2));
        const l = tables.ringLayout(a[0], a[1], a[2], a[3], label, mon.scale, mon.rect);
        if (!o.ring.ensure(o.g, @intCast(l.win.w), @intCast(l.win.h))) return;
        tables.drawRing(o.ring.canvas(), l, label, mon.scale, o.colors);
        o.ring_pos = .{ l.win.x, l.win.y };
        o.ring_at = now;
        o.ring_alpha = 0;
        o.ring.raise = true;
        o.last_cmd = now;
    }

    fn showDrag(o: *Overlay, x: i32, y: i32, to_x: i32, to_y: i32, now: i64) void {
        const scale = monitorAt(o.g, x, y).scale;
        const r = tables.dragRect(x, y, to_x, to_y, scale);
        if (!o.drag.ensure(o.g, @intCast(r.w), @intCast(r.h))) return;
        const f = struct {
            fn rel(v: i32, base: i32) f32 {
                return @floatFromInt(v - base);
            }
        }.rel;
        tables.drawDrag(o.drag.canvas(), f(x, r.x), f(y, r.y), f(to_x, r.x), f(to_y, r.y), scale, o.colors);
        o.drag_pos = .{ r.x, r.y };
        o.drag_at = now;
        o.drag_alpha = 0;
        o.drag.raise = true;
    }

    fn hideAll(o: *Overlay) void {
        o.cursor.hide(o.g);
        o.ring.hide(o.g);
        o.drag.hide(o.g);
        o.cur_on = false;
        o.press_at = null;
        o.ring_at = null;
        o.drag_at = null;
    }

    /// Advances every animation to `now` and returns how long the thread
    /// may sleep before the next frame or deadline.
    fn tick(o: *Overlay, now: i64) u32 {
        var wait: i64 = std.math.maxInt(i64);
        if (o.cur_on) wait = @min(wait, o.tickCursor(now));
        if (o.ring_at) |at| wait = @min(wait, tickFade(&o.ring, o.g, &o.ring_at, &o.ring_alpha, o.ring_pos, now - at, tables.overlay_ring_ms, o.reduce_motion));
        if (o.drag_at) |at| wait = @min(wait, tickFade(&o.drag, o.g, &o.drag_at, &o.drag_alpha, o.drag_pos, now - at, tables.overlay_drag_ms, o.reduce_motion));
        if (wait == std.math.maxInt(i64)) return w.INFINITE;
        return @intCast(std.math.clamp(wait, 1, 60_000));
    }

    fn tickCursor(o: *Overlay, now: i64) i64 {
        const scale = monitorAt(o.g, o.to[0], o.to[1]).scale;
        if (scale != o.scale) {
            o.scale = scale;
            o.dirty = true;
        }
        const half = tables.cursorHalf(scale);
        if (!o.cursor.ensure(o.g, 2 * half, 2 * half)) {
            o.cur_on = false;
            return std.math.maxInt(i64);
        }
        var ripple: ?f32 = null;
        if (o.press_at) |at| {
            const t = now - at;
            if (o.reduce_motion or t >= tables.overlay_ripple_ms) {
                o.press_at = null;
                o.dirty = true;
            } else {
                ripple = @as(f32, @floatFromInt(t)) / @as(f32, @floatFromInt(tables.overlay_ripple_ms));
            }
        }
        if (ripple != null or o.dirty) {
            tables.drawCursor(o.cursor.canvas(), scale, o.colors, ripple, o.ghost);
            o.dirty = ripple != null;
        }
        const elapsed = now - o.move_at;
        const p = tables.glidePoint(o.from[0], o.from[1], o.to[0], o.to[1], elapsed, o.move_ms);
        const alpha = tables.fadeAlpha(now - o.last_cmd, tables.overlay_idle_ms, o.reduce_motion) orelse {
            o.cursor.hide(o.g);
            o.cur_on = false;
            return std.math.maxInt(i64);
        };
        const moving = elapsed < o.move_ms;
        if (moving or ripple != null or alpha != o.cur_alpha or p[0] != o.pos[0] or p[1] != o.pos[1] or !o.cursor.shown) {
            const hs: i32 = @intCast(half);
            o.cursor.present(o.g, p[0] - hs, p[1] - hs, alpha);
        }
        o.pos = p;
        o.cur_alpha = alpha;
        if (moving or ripple != null or alpha < 255) return 16;
        return tables.overlay_idle_ms - (now - o.last_cmd);
    }
};

/// Shows a still surface until `ttl` ms, then fades it out.
fn tickFade(s: *Surface, g: *const w.Gdi, at: *?i64, last: *u8, pos: [2]i32, elapsed: i64, ttl: i64, reduce_motion: bool) i64 {
    const alpha = tables.fadeAlpha(elapsed, ttl, reduce_motion) orelse {
        s.hide(g);
        at.* = null;
        return std.math.maxInt(i64);
    };
    if (alpha != last.* or !s.shown) s.present(g, pos[0], pos[1], alpha);
    last.* = alpha;
    return if (alpha < 255) 16 else ttl - elapsed;
}

fn main(_: ?*anyopaque) callconv(.winapi) u32 {
    const m = w.msgs().?; // loaded by `start`
    const g = w.gdi().?;
    var msg: w.MSG = .{};
    _ = m.PeekMessageW(&msg, null, 0, 0, w.PM_NOREMOVE); // creates the queue
    if (w.api.SetThreadDpiAwarenessContext) |set| {
        if (set(w.dpi_per_monitor_v2) == 0) _ = set(w.dpi_per_monitor);
    }
    const wc: w.WNDCLASSEXW = .{ .lpfnWndProc = wndProc, .hInstance = w.GetModuleHandleW(null), .lpszClassName = class_name };
    _ = g.RegisterClassExW(&wc); // fails harmlessly if a previous thread registered it

    var o: Overlay = .{ .g = g };
    // Zero first: requests queued before the thread had a message queue
    // woke nobody, so drain them before the first real wait.
    var timeout: u32 = 0;
    while (true) {
        _ = m.MsgWaitForMultipleObjectsEx(0, null, timeout, w.QS_ALLINPUT, w.MWMO_INPUTAVAILABLE);
        while (m.PeekMessageW(&msg, null, 0, 0, w.PM_REMOVE) != 0) {
            if (msg.hwnd != null) _ = m.DispatchMessageW(&msg);
        }
        const now = nowMs();
        var c: Cmd = undefined;
        while (take(&c)) o.apply(&c, now);
        timeout = o.tick(now);
    }
}
