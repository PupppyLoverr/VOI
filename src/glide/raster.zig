//! A small anti-aliased rasterizer for Glide's on-screen overlay: the agent
//! cursor, its halo, a target ring, a click ripple and a short callout pill.
//! Pure Zig with no OS calls, shared by the X11 overlay
//! (`platform/overlay_x11.zig`) and the Windows overlay.
//!
//! Pixels are premultiplied ARGB32 (`0xAARRGGBB` in a `u32`, so B is the
//! lowest byte in memory on little-endian): what X11 `XPutImage` on a 32-bit
//! visual and Win32 `UpdateLayeredWindow` with `ULW_ALPHA` both take as is.
//!
//! Coordinates are canvas pixels as `f32`; a pixel's centre is at
//! `(x + 0.5, y + 0.5)`. Every shape is drawn from a signed distance (negative
//! inside) with about 1 px of anti-aliasing, and composited source-over.
//!
//! ```zig
//! var px: [64 * 64]u32 = undefined;
//! const c = raster.Canvas.init(&px, 64, 64);
//! c.clear();
//! raster.glow(c, 32, 32, 10, 24, .{ .rgb = 0x2563eb, .a = 0.35 });
//! raster.cursor(c, 30, 28, 1.5, raster.cursor_fill, raster.cursor_outline);
//! raster.strokeCircle(c, 32, 32, 12, 2, .{ .rgb = 0x2563eb });
//! raster.ripple(c, 32, 32, 6, 22, 0.4, .{ .rgb = 0x2563eb });
//! const s = raster.pillSize("Export PDF", 1);
//! raster.pill(c, 0, 0, "Export PDF", 1, .{ .rgb = 0x0a0e17, .a = 0.92 }, .{ .rgb = 0xf0f4fa }, .{ .rgb = 0x2563eb });
//! _ = s;
//! ```
//!
//! The label font is the X11 misc-fixed 6x13 bold face (public domain:
//! "Public domain font. Share and enjoy."), printable ASCII only, plus a
//! middle dot. Labels are UTF-8: Latin letters with accents draw as their
//! base letter, common punctuation as its ASCII look-alike, and a run of
//! any other characters as one middle dot (`labelCells`).

const std = @import("std");

/// A straight (not premultiplied) colour: `rgb` is 0xRRGGBB, `a` 0..1.
pub const Color = struct {
    rgb: u32,
    a: f32 = 1,

    pub fn alpha(self: Color, a: f32) Color {
        return .{ .rgb = self.rgb, .a = self.a * a };
    }
};

/// The agent cursor's default fill (near black) and outline (near white).
pub const cursor_fill: Color = .{ .rgb = 0x111418 };
pub const cursor_outline: Color = .{ .rgb = 0xfafbfc };

/// A premultiplied ARGB32 pixel buffer. It does not own `px`.
pub const Canvas = struct {
    px: []u32,
    w: u32,
    h: u32,

    pub fn init(px: []u32, w: u32, h: u32) Canvas {
        std.debug.assert(px.len >= @as(usize, w) * h);
        return .{ .px = px[0 .. @as(usize, w) * h], .w = w, .h = h };
    }

    /// Makes every pixel fully transparent.
    pub fn clear(self: Canvas) void {
        @memset(self.px, 0);
    }

    /// The premultiplied pixel at (x, y), or 0 outside the canvas.
    pub fn get(self: Canvas, x: i32, y: i32) u32 {
        if (x < 0 or y < 0 or x >= self.w or y >= self.h) return 0;
        return self.px[@as(usize, @intCast(y)) * self.w + @as(usize, @intCast(x))];
    }

    /// Composites `color` at `coverage` (0..1) over the pixel at (x, y).
    pub fn blend(self: Canvas, x: i32, y: i32, color: Color, coverage: f32) void {
        if (x < 0 or y < 0 or x >= self.w or y >= self.h) return;
        const sa = std.math.clamp(color.a * coverage, 0, 1);
        if (sa <= 0) return;
        const i = @as(usize, @intCast(y)) * self.w + @as(usize, @intCast(x));
        self.px[i] = over(self.px[i], color.rgb, sa);
    }
};

/// Source-over of a straight colour with alpha `sa` onto a premultiplied pixel.
pub fn over(dst: u32, rgb: u32, sa: f32) u32 {
    const inv = 1 - sa;
    var out: u32 = 0;
    inline for (.{ 0, 8, 16 }) |shift| {
        const s: f32 = @floatFromInt((rgb >> shift) & 0xff);
        const d: f32 = @floatFromInt((dst >> shift) & 0xff);
        out |= channel(s * sa + d * inv) << shift;
    }
    const da: f32 = @floatFromInt(dst >> 24);
    out |= channel(255 * sa + da * inv) << 24;
    return out;
}

fn channel(v: f32) u32 {
    return @intFromFloat(std.math.clamp(@round(v), 0, 255));
}

/// Premultiplies a straight colour into one ARGB32 pixel.
pub fn premul(color: Color) u32 {
    return over(0, color.rgb, std.math.clamp(color.a, 0, 1));
}

/// Coverage of a pixel whose centre is `d` px from an edge (negative inside),
/// with an anti-aliased band `aa` px wide.
fn cover(d: f32, aa: f32) f32 {
    return std.math.clamp(0.5 - d / aa, 0, 1);
}

fn smoothstep(e0: f32, e1: f32, x: f32) f32 {
    const t = std.math.clamp((x - e0) / (e1 - e0), 0, 1);
    return t * t * (3 - 2 * t);
}

/// Ease-out cubic for 0..1 animations.
pub fn easeOut(t: f32) f32 {
    const u = 1 - std.math.clamp(t, 0, 1);
    return 1 - u * u * u;
}

const Box = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

fn bounds(c: Canvas, x0: f32, y0: f32, x1: f32, y1: f32) Box {
    const fw: f32 = @floatFromInt(c.w);
    const fh: f32 = @floatFromInt(c.h);
    return .{
        .x0 = @intFromFloat(std.math.clamp(@floor(x0), 0, fw)),
        .y0 = @intFromFloat(std.math.clamp(@floor(y0), 0, fh)),
        .x1 = @intFromFloat(std.math.clamp(@ceil(x1), 0, fw)),
        .y1 = @intFromFloat(std.math.clamp(@ceil(y1), 0, fh)),
    };
}

/// Calls `sdf.dist(px, py)` for every pixel in the box and blends the coverage.
fn paint(c: Canvas, box: Box, sdf: anytype, color: Color, aa: f32) void {
    var y = box.y0;
    while (y < box.y1) : (y += 1) {
        var x = box.x0;
        while (x < box.x1) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            const cv = cover(sdf.dist(px, py), aa);
            if (cv > 0) c.blend(x, y, color, cv);
        }
    }
}

const CircleSdf = struct {
    cx: f32,
    cy: f32,
    r: f32,
    fn dist(s: CircleSdf, x: f32, y: f32) f32 {
        return std.math.hypot(x - s.cx, y - s.cy) - s.r;
    }
};

const RingSdf = struct {
    cx: f32,
    cy: f32,
    r: f32,
    half: f32,
    fn dist(s: RingSdf, x: f32, y: f32) f32 {
        return @abs(std.math.hypot(x - s.cx, y - s.cy) - s.r) - s.half;
    }
};

/// A filled disc.
pub fn fillCircle(c: Canvas, cx: f32, cy: f32, r: f32, color: Color) void {
    paint(c, bounds(c, cx - r - 1, cy - r - 1, cx + r + 1, cy + r + 1), CircleSdf{ .cx = cx, .cy = cy, .r = r }, color, 1);
}

/// A ring of radius `r` (to the middle of the stroke) and stroke `width`.
pub fn strokeCircle(c: Canvas, cx: f32, cy: f32, r: f32, width: f32, color: Color) void {
    const o = r + width / 2 + 1;
    paint(c, bounds(c, cx - o, cy - o, cx + o, cy + o), RingSdf{ .cx = cx, .cy = cy, .r = r, .half = width / 2 }, color, 1);
}

/// A soft halo: full `color.a` inside `r_in`, fading smoothly to 0 at `r_out`.
pub fn glow(c: Canvas, cx: f32, cy: f32, r_in: f32, r_out: f32, color: Color) void {
    const box = bounds(c, cx - r_out, cy - r_out, cx + r_out, cy + r_out);
    var y = box.y0;
    while (y < box.y1) : (y += 1) {
        var x = box.x0;
        while (x < box.x1) : (x += 1) {
            const d = std.math.hypot(@as(f32, @floatFromInt(x)) + 0.5 - cx, @as(f32, @floatFromInt(y)) + 0.5 - cy);
            const k = 1 - smoothstep(r_in, r_out, d);
            if (k > 0) c.blend(x, y, color, k);
        }
    }
}

/// One frame of a click ripple at progress `t` (0..1): a ring growing from
/// `r0` to `r1` with an ease-out while it fades.
pub fn ripple(c: Canvas, cx: f32, cy: f32, r0: f32, r1: f32, t: f32, color: Color) void {
    const k = easeOut(t);
    const r = r0 + (r1 - r0) * k;
    const width = 2.5 - 1.5 * k;
    strokeCircle(c, cx, cy, r, width, color.alpha(1 - std.math.clamp(t, 0, 1)));
}

const RoundRectSdf = struct {
    cx: f32,
    cy: f32,
    hw: f32,
    hh: f32,
    r: f32,
    fn dist(s: RoundRectSdf, x: f32, y: f32) f32 {
        const qx = @abs(x - s.cx) - (s.hw - s.r);
        const qy = @abs(y - s.cy) - (s.hh - s.r);
        const ox = @max(qx, 0);
        const oy = @max(qy, 0);
        return std.math.hypot(ox, oy) + @min(@max(qx, qy), 0) - s.r;
    }
};

fn roundRectSdf(x: f32, y: f32, w: f32, h: f32, radius: f32) RoundRectSdf {
    const hw = w / 2;
    const hh = h / 2;
    return .{ .cx = x + hw, .cy = y + hh, .hw = hw, .hh = hh, .r = std.math.clamp(radius, 0, @min(hw, hh)) };
}

/// The pixels of `outer` whose centres lie at least `band` inside every
/// edge of the rectangle (x, y, w, h); empty when there are none.
fn innerBox(c: Canvas, outer: Box, x: f32, y: f32, w: f32, h: f32, band: f32) Box {
    var b = bounds(c, @ceil(x + band), @ceil(y + band), @floor(x + w - band), @floor(y + h - band));
    b.x0 = std.math.clamp(b.x0, outer.x0, outer.x1);
    b.x1 = std.math.clamp(b.x1, b.x0, outer.x1);
    b.y0 = std.math.clamp(b.y0, outer.y0, outer.y1);
    b.y1 = std.math.clamp(b.y1, b.y0, outer.y1);
    return b;
}

/// `paint` over `outer` minus `inner`: four boxes that do not overlap.
fn paintFrame(c: Canvas, outer: Box, inner: Box, sdf: anytype, color: Color) void {
    if (inner.x0 >= inner.x1 or inner.y0 >= inner.y1) return paint(c, outer, sdf, color, 1);
    paint(c, .{ .x0 = outer.x0, .y0 = outer.y0, .x1 = outer.x1, .y1 = inner.y0 }, sdf, color, 1);
    paint(c, .{ .x0 = outer.x0, .y0 = inner.y1, .x1 = outer.x1, .y1 = outer.y1 }, sdf, color, 1);
    paint(c, .{ .x0 = outer.x0, .y0 = inner.y0, .x1 = inner.x0, .y1 = inner.y1 }, sdf, color, 1);
    paint(c, .{ .x0 = inner.x1, .y0 = inner.y0, .x1 = outer.x1, .y1 = inner.y1 }, sdf, color, 1);
}

/// A filled rounded rectangle with its top-left corner at (x, y). Only the
/// band along the edge (as deep as the corner radius) needs the distance
/// field; the inside is fully covered.
pub fn fillRoundRect(c: Canvas, x: f32, y: f32, w: f32, h: f32, radius: f32, color: Color) void {
    const sdf = roundRectSdf(x, y, w, h, radius);
    const outer = bounds(c, x - 1, y - 1, x + w + 1, y + h + 1);
    const inner = innerBox(c, outer, x, y, w, h, sdf.r + 1);
    paintFrame(c, outer, inner, sdf, color);
    var py = inner.y0;
    while (py < inner.y1) : (py += 1) {
        var px = inner.x0;
        while (px < inner.x1) : (px += 1) c.blend(px, py, color, 1);
    }
}

const StrokeSdf = struct {
    inner: RoundRectSdf,
    half: f32,
    fn dist(s: StrokeSdf, x: f32, y: f32) f32 {
        return @abs(s.inner.dist(x, y)) - s.half;
    }
};

/// The outline of a rounded rectangle; the stroke is centred on the edge of
/// the rectangle at (x, y, w, h).
/// Only the bands along the edges are painted: pixels deeper inside than the
/// corner radius plus the stroke are never covered, so a large box costs
/// its perimeter, not its area.
pub fn strokeRoundRect(c: Canvas, x: f32, y: f32, w: f32, h: f32, radius: f32, width: f32, color: Color) void {
    const o = width / 2 + 1;
    const sdf = StrokeSdf{ .inner = roundRectSdf(x, y, w, h, radius), .half = width / 2 };
    const outer = bounds(c, x - o, y - o, x + w + o, y + h + o);
    paintFrame(c, outer, innerBox(c, outer, x, y, w, h, sdf.inner.r + o), sdf, color);
}

/// The arrow outline in units, tip at (0, 0). About 11 x 18 units.
const arrow = [_][2]f32{
    .{ 0, 0 },      .{ 0, 15.6 },   .{ 3.7, 12.3 },  .{ 6.3, 18.1 },
    .{ 8.7, 17.1 }, .{ 6.2, 11.4 }, .{ 11.0, 11.4 },
};

const PolySdf = struct {
    pts: []const [2]f32,
    ox: f32,
    oy: f32,
    k: f32,
    grow: f32,
    /// Signed distance to a closed polygon (negative inside), after the
    /// polygon is scaled by `k`, moved to (ox, oy) and grown by `grow`.
    fn dist(s: PolySdf, x: f32, y: f32) f32 {
        const px = (x - s.ox) / s.k;
        const py = (y - s.oy) / s.k;
        var d = std.math.floatMax(f32);
        var sign: f32 = 1;
        var j = s.pts.len - 1;
        for (s.pts, 0..) |vi, i| {
            const vj = s.pts[j];
            j = i;
            const ex = vj[0] - vi[0];
            const ey = vj[1] - vi[1];
            const wx = px - vi[0];
            const wy = py - vi[1];
            const t = std.math.clamp((wx * ex + wy * ey) / (ex * ex + ey * ey), 0, 1);
            const bx = wx - ex * t;
            const by = wy - ey * t;
            d = @min(d, bx * bx + by * by);
            const c1 = py >= vi[1];
            const c2 = py < vj[1];
            const c3 = ex * wy > ey * wx;
            if ((c1 and c2 and c3) or (!c1 and !c2 and !c3)) sign = -sign;
        }
        return sign * @sqrt(d) * s.k - s.grow;
    }
};

/// The size in pixels of the box `cursor` may touch right and below its tip,
/// including outline and shadow.
pub fn cursorSize(scale: f32) struct { w: u32, h: u32 } {
    return .{ .w = @intFromFloat(@ceil(12.5 * scale + 6)), .h = @intFromFloat(@ceil(19.5 * scale + 6)) };
}

/// The agent cursor: a dark arrow with a light outline and a soft shadow,
/// its tip at (x, y). `scale` 1 is about 11 x 18 px; 1.4 suits a 1x screen.
pub fn cursor(c: Canvas, x: f32, y: f32, scale: f32, fill: Color, outline: Color) void {
    const ow = 1.3 * @max(scale, 1);
    const w = 12.5 * scale + 6;
    const h = 19.5 * scale + 6;
    const box = bounds(c, x - ow - 2, y - ow - 2, x + w, y + h);
    // Shadow: the outlined shape, moved down and blurred.
    paint(c, box, PolySdf{ .pts = &arrow, .ox = x + 0.6 * scale, .oy = y + 1.4 * scale, .k = scale, .grow = ow }, .{ .rgb = 0x000000, .a = 0.32 * fill.a }, 3.2);
    paint(c, box, PolySdf{ .pts = &arrow, .ox = x, .oy = y, .k = scale, .grow = ow }, outline, 1);
    paint(c, box, PolySdf{ .pts = &arrow, .ox = x, .oy = y, .k = scale, .grow = 0 }, fill, 1);
}

/// Glyph cell size of the label font at scale 1.
pub const glyph_w = 6;
pub const glyph_h = 13;

/// 6x13 bold, rows top to bottom, bit 5 = leftmost column, ASCII 32..126.
const font = [_]u8{
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // ' '
    0x00, 0x00, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x00, 0x0c, 0x00, 0x00, // '!'
    0x00, 0x00, 0x36, 0x36, 0x36, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // '"'
    0x00, 0x00, 0x00, 0x1e, 0x1e, 0x3f, 0x1e, 0x3f, 0x1e, 0x1e, 0x00, 0x00, 0x00, // '#'
    0x00, 0x00, 0x00, 0x0c, 0x1e, 0x3c, 0x1e, 0x0f, 0x1e, 0x0c, 0x00, 0x00, 0x00, // '$'
    0x00, 0x00, 0x1b, 0x3f, 0x1e, 0x06, 0x0c, 0x18, 0x1e, 0x3f, 0x36, 0x00, 0x00, // '%'
    0x00, 0x00, 0x00, 0x00, 0x18, 0x3c, 0x3c, 0x18, 0x3f, 0x36, 0x1f, 0x00, 0x00, // '&'
    0x00, 0x00, 0x0c, 0x0c, 0x0c, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // "'"
    0x00, 0x06, 0x0c, 0x0c, 0x18, 0x18, 0x18, 0x18, 0x18, 0x0c, 0x0c, 0x06, 0x00, // '('
    0x00, 0x18, 0x0c, 0x0c, 0x06, 0x06, 0x06, 0x06, 0x06, 0x0c, 0x0c, 0x18, 0x00, // ')'
    0x00, 0x00, 0x00, 0x00, 0x33, 0x1e, 0x3f, 0x1e, 0x33, 0x00, 0x00, 0x00, 0x00, // '*'
    0x00, 0x00, 0x00, 0x00, 0x0c, 0x0c, 0x3f, 0x0c, 0x0c, 0x00, 0x00, 0x00, 0x00, // '+'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0e, 0x0c, 0x18, 0x00, // ','
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // '-'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0c, 0x1e, 0x0c, 0x00, // '.'
    0x00, 0x00, 0x03, 0x03, 0x06, 0x06, 0x0c, 0x18, 0x18, 0x30, 0x30, 0x00, 0x00, // '/'
    0x00, 0x00, 0x0c, 0x1e, 0x33, 0x33, 0x33, 0x33, 0x33, 0x1e, 0x0c, 0x00, 0x00, // '0'
    0x00, 0x00, 0x0c, 0x1c, 0x3c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x3f, 0x00, 0x00, // '1'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x03, 0x06, 0x0c, 0x18, 0x30, 0x3f, 0x00, 0x00, // '2'
    0x00, 0x00, 0x3f, 0x03, 0x06, 0x0c, 0x1e, 0x03, 0x03, 0x33, 0x1e, 0x00, 0x00, // '3'
    0x00, 0x00, 0x06, 0x06, 0x0e, 0x1e, 0x16, 0x36, 0x3f, 0x06, 0x06, 0x00, 0x00, // '4'
    0x00, 0x00, 0x3f, 0x30, 0x30, 0x3e, 0x3b, 0x03, 0x03, 0x33, 0x1e, 0x00, 0x00, // '5'
    0x00, 0x00, 0x0e, 0x18, 0x30, 0x30, 0x3e, 0x3b, 0x33, 0x33, 0x1e, 0x00, 0x00, // '6'
    0x00, 0x00, 0x3f, 0x03, 0x06, 0x06, 0x0c, 0x0c, 0x18, 0x18, 0x18, 0x00, 0x00, // '7'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x33, 0x1e, 0x33, 0x33, 0x33, 0x1e, 0x00, 0x00, // '8'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x37, 0x1f, 0x03, 0x03, 0x06, 0x1c, 0x00, 0x00, // '9'
    0x00, 0x00, 0x00, 0x0c, 0x1e, 0x0c, 0x00, 0x00, 0x0c, 0x1e, 0x0c, 0x00, 0x00, // ':'
    0x00, 0x00, 0x00, 0x00, 0x0c, 0x1e, 0x0c, 0x00, 0x00, 0x0e, 0x0c, 0x18, 0x00, // ';'
    0x00, 0x00, 0x03, 0x06, 0x0c, 0x18, 0x30, 0x18, 0x0c, 0x06, 0x03, 0x00, 0x00, // '<'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x3f, 0x00, 0x00, 0x00, 0x00, // '='
    0x00, 0x00, 0x30, 0x18, 0x0c, 0x06, 0x03, 0x06, 0x0c, 0x18, 0x30, 0x00, 0x00, // '>'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x03, 0x06, 0x0c, 0x0c, 0x00, 0x0c, 0x00, 0x00, // '?'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x37, 0x3f, 0x3f, 0x3e, 0x30, 0x1f, 0x00, 0x00, // '@'
    0x00, 0x00, 0x0c, 0x1e, 0x33, 0x33, 0x33, 0x3f, 0x33, 0x33, 0x33, 0x00, 0x00, // 'A'
    0x00, 0x00, 0x3e, 0x1b, 0x1b, 0x1b, 0x1e, 0x1b, 0x1b, 0x1b, 0x3e, 0x00, 0x00, // 'B'
    0x00, 0x00, 0x1e, 0x33, 0x30, 0x30, 0x30, 0x30, 0x30, 0x33, 0x1e, 0x00, 0x00, // 'C'
    0x00, 0x00, 0x3e, 0x1b, 0x1b, 0x1b, 0x1b, 0x1b, 0x1b, 0x1b, 0x3e, 0x00, 0x00, // 'D'
    0x00, 0x00, 0x3f, 0x30, 0x30, 0x30, 0x3e, 0x30, 0x30, 0x30, 0x3f, 0x00, 0x00, // 'E'
    0x00, 0x00, 0x3f, 0x30, 0x30, 0x30, 0x3e, 0x30, 0x30, 0x30, 0x30, 0x00, 0x00, // 'F'
    0x00, 0x00, 0x1e, 0x33, 0x30, 0x30, 0x30, 0x37, 0x33, 0x33, 0x1e, 0x00, 0x00, // 'G'
    0x00, 0x00, 0x33, 0x33, 0x33, 0x33, 0x3f, 0x33, 0x33, 0x33, 0x33, 0x00, 0x00, // 'H'
    0x00, 0x00, 0x1e, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x1e, 0x00, 0x00, // 'I'
    0x00, 0x00, 0x0f, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0x33, 0x1e, 0x00, 0x00, // 'J'
    0x00, 0x00, 0x33, 0x33, 0x36, 0x3c, 0x38, 0x3c, 0x36, 0x33, 0x33, 0x00, 0x00, // 'K'
    0x00, 0x00, 0x30, 0x30, 0x30, 0x30, 0x30, 0x30, 0x30, 0x30, 0x3f, 0x00, 0x00, // 'L'
    0x00, 0x00, 0x33, 0x33, 0x3f, 0x3f, 0x3f, 0x33, 0x33, 0x33, 0x33, 0x00, 0x00, // 'M'
    0x00, 0x00, 0x33, 0x3b, 0x3b, 0x3f, 0x3f, 0x37, 0x37, 0x33, 0x33, 0x00, 0x00, // 'N'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x1e, 0x00, 0x00, // 'O'
    0x00, 0x00, 0x3e, 0x33, 0x33, 0x33, 0x3e, 0x30, 0x30, 0x30, 0x30, 0x00, 0x00, // 'P'
    0x00, 0x00, 0x1e, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x3f, 0x1e, 0x03, 0x00, // 'Q'
    0x00, 0x00, 0x3e, 0x33, 0x33, 0x33, 0x3e, 0x3c, 0x36, 0x33, 0x33, 0x00, 0x00, // 'R'
    0x00, 0x00, 0x1e, 0x33, 0x30, 0x30, 0x1e, 0x03, 0x03, 0x33, 0x1e, 0x00, 0x00, // 'S'
    0x00, 0x00, 0x3f, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x00, 0x00, // 'T'
    0x00, 0x00, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x33, 0x1e, 0x00, 0x00, // 'U'
    0x00, 0x00, 0x33, 0x33, 0x33, 0x33, 0x1e, 0x1e, 0x1e, 0x0c, 0x0c, 0x00, 0x00, // 'V'
    0x00, 0x00, 0x33, 0x33, 0x33, 0x33, 0x3f, 0x3f, 0x3f, 0x3f, 0x33, 0x00, 0x00, // 'W'
    0x00, 0x00, 0x33, 0x33, 0x1e, 0x1e, 0x0c, 0x1e, 0x1e, 0x33, 0x33, 0x00, 0x00, // 'X'
    0x00, 0x00, 0x33, 0x33, 0x1e, 0x1e, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x00, 0x00, // 'Y'
    0x00, 0x00, 0x3f, 0x03, 0x06, 0x06, 0x0c, 0x18, 0x18, 0x30, 0x3f, 0x00, 0x00, // 'Z'
    0x00, 0x1e, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x18, 0x1e, 0x00, // '['
    0x00, 0x00, 0x30, 0x30, 0x18, 0x18, 0x0c, 0x06, 0x06, 0x03, 0x03, 0x00, 0x00, // '\\'
    0x00, 0x1e, 0x06, 0x06, 0x06, 0x06, 0x06, 0x06, 0x06, 0x06, 0x06, 0x1e, 0x00, // ']'
    0x00, 0x00, 0x0c, 0x1e, 0x33, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // '^'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3f, 0x00, // '_'
    0x00, 0x18, 0x0c, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // '`'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1e, 0x03, 0x1f, 0x33, 0x37, 0x1b, 0x00, 0x00, // 'a'
    0x00, 0x00, 0x30, 0x30, 0x30, 0x36, 0x3b, 0x33, 0x33, 0x3b, 0x36, 0x00, 0x00, // 'b'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1e, 0x33, 0x30, 0x30, 0x33, 0x1e, 0x00, 0x00, // 'c'
    0x00, 0x00, 0x03, 0x03, 0x03, 0x1b, 0x37, 0x33, 0x33, 0x37, 0x1b, 0x00, 0x00, // 'd'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1e, 0x33, 0x3f, 0x30, 0x30, 0x1e, 0x00, 0x00, // 'e'
    0x00, 0x00, 0x0e, 0x1b, 0x18, 0x18, 0x3e, 0x18, 0x18, 0x18, 0x18, 0x00, 0x00, // 'f'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1f, 0x36, 0x36, 0x1c, 0x30, 0x1e, 0x33, 0x1e, // 'g'
    0x00, 0x00, 0x30, 0x30, 0x30, 0x36, 0x3b, 0x33, 0x33, 0x33, 0x33, 0x00, 0x00, // 'h'
    0x00, 0x00, 0x0c, 0x0c, 0x00, 0x1c, 0x0c, 0x0c, 0x0c, 0x0c, 0x1e, 0x00, 0x00, // 'i'
    0x00, 0x00, 0x06, 0x06, 0x00, 0x0e, 0x06, 0x06, 0x06, 0x06, 0x36, 0x36, 0x1c, // 'j'
    0x00, 0x00, 0x30, 0x30, 0x30, 0x36, 0x3c, 0x38, 0x3c, 0x36, 0x33, 0x00, 0x00, // 'k'
    0x00, 0x00, 0x1c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x1e, 0x00, 0x00, // 'l'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x3e, 0x3f, 0x3f, 0x3f, 0x3f, 0x33, 0x00, 0x00, // 'm'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x36, 0x3b, 0x33, 0x33, 0x33, 0x33, 0x00, 0x00, // 'n'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1e, 0x33, 0x33, 0x33, 0x33, 0x1e, 0x00, 0x00, // 'o'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x36, 0x3b, 0x33, 0x3b, 0x36, 0x30, 0x30, 0x30, // 'p'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1b, 0x37, 0x33, 0x37, 0x1b, 0x03, 0x03, 0x03, // 'q'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x36, 0x3b, 0x30, 0x30, 0x30, 0x30, 0x00, 0x00, // 'r'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x1e, 0x33, 0x1c, 0x06, 0x33, 0x1e, 0x00, 0x00, // 's'
    0x00, 0x00, 0x00, 0x18, 0x18, 0x3e, 0x18, 0x18, 0x18, 0x1b, 0x0e, 0x00, 0x00, // 't'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0x33, 0x33, 0x33, 0x37, 0x1b, 0x00, 0x00, // 'u'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0x33, 0x33, 0x1e, 0x1e, 0x0c, 0x00, 0x00, // 'v'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0x33, 0x3f, 0x3f, 0x3f, 0x12, 0x00, 0x00, // 'w'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0x1e, 0x0c, 0x0c, 0x1e, 0x33, 0x00, 0x00, // 'x'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0x33, 0x33, 0x37, 0x1b, 0x03, 0x33, 0x1e, // 'y'
    0x00, 0x00, 0x00, 0x00, 0x00, 0x3f, 0x06, 0x0c, 0x18, 0x30, 0x3f, 0x00, 0x00, // 'z'
    0x00, 0x0e, 0x18, 0x18, 0x18, 0x0c, 0x38, 0x0c, 0x18, 0x18, 0x18, 0x0e, 0x00, // '{'
    0x00, 0x00, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x0c, 0x00, 0x00, // '|'
    0x00, 0x38, 0x0c, 0x0c, 0x0c, 0x18, 0x0e, 0x18, 0x0c, 0x0c, 0x0c, 0x38, 0x00, // '}'
    0x00, 0x00, 0x1a, 0x3e, 0x24, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, // '~'
};

/// The cell `labelCells` uses for a character the font lacks.
pub const dot_cell: u8 = 0x7f;
const middle_dot = [glyph_h]u8{ 0, 0, 0, 0, 0, 0x0c, 0x0c, 0, 0, 0, 0, 0, 0 };

fn glyph(ch: u8) []const u8 {
    if (ch == dot_cell) return &middle_dot;
    const c = if (ch >= 32 and ch <= 126) ch else '?';
    const i = @as(usize, c - 32) * glyph_h;
    return font[i .. i + glyph_h];
}

/// The width and height in pixels of `text` (font cells) at integer `scale`.
pub fn textSize(text: []const u8, scale: u32) struct { w: u32, h: u32 } {
    return .{ .w = @intCast(text.len * glyph_w * scale), .h = glyph_h * scale };
}

/// Base letters of U+00C0..U+00FF.
const latin1 = "AAAAAAACEEEEIIIIDNOOOOOxOUUUUYTsaaaaaaaceeeeiiiidnooooo/ouuuuyty";
/// Base letters of U+0100..U+017F (Latin Extended-A).
const latin_a = "AaAaAaCcCcCcCcDdDdEeEeEeEeEeGgGgGgGgHhHhIiIiIiIiIiIiJjKkkLlLlLlLlLlNnNnNnnNnOoOoOoOoRrRrRrSsSsSsSsTtTtTtUuUuUuUuUuUuWwYyYZzZzZzs";

comptime {
    std.debug.assert(latin1.len == 64);
    std.debug.assert(latin_a.len == 128);
}

/// The font cell for code point `cp`, or null when the font has no look-alike.
fn cellOf(cp: u21) ?u8 {
    return switch (cp) {
        32...126 => @intCast(cp),
        '\t', 0xa0, 0x2000...0x200a, 0x202f => ' ',
        0xc0...0xff => latin1[cp - 0xc0],
        0x100...0x17f => latin_a[cp - 0x100],
        0x2010...0x2015, 0x2212 => '-',
        0x2018, 0x2019, 0x201a, 0x2032 => '\'',
        0x201c, 0x201d, 0x201e, 0x2033 => '"',
        0x2022, 0x00b7, 0x2027 => dot_cell,
        0x2039 => '<',
        0x203a => '>',
        0xab => '<',
        0xbb => '>',
        else => null,
    };
}

/// A label as font cells, at most `max_label`; `cut` when the text was
/// longer. "…" (U+2026) counts as a cut.
pub const Cells = struct {
    buf: [max_label]u8 = undefined,
    len: usize = 0,
    cut: bool = false,

    pub fn slice(self: *const Cells) []const u8 {
        return self.buf[0..self.len];
    }
};

/// Turns UTF-8 `text` into font cells, never one cell per byte: accented
/// Latin letters become their base letter, and a run of characters the
/// font lacks (with the spaces between them) becomes one middle dot.
/// Invalid or cut-off UTF-8 counts as such a character.
pub fn labelCells(text: []const u8) Cells {
    var out: Cells = .{};
    var i: usize = 0;
    while (i < text.len) {
        var cp: u21 = 0xfffd;
        var n: usize = 1;
        if (std.unicode.utf8ByteSequenceLength(text[i])) |len| {
            if (i + len <= text.len) {
                if (std.unicode.utf8Decode(text[i .. i + len])) |c| {
                    cp = c;
                    n = len;
                } else |_| {}
            }
        } else |_| {}
        i += n;
        if (cp == 0x2026) {
            out.cut = true;
            break;
        }
        const cell = cellOf(cp) orelse dot_cell;
        if (cell == dot_cell) {
            // One dot for a run: "Открыть файл" is one dot, not two.
            if (out.len > 0 and out.buf[out.len - 1] == dot_cell) continue;
            if (out.len > 1 and out.buf[out.len - 1] == ' ' and out.buf[out.len - 2] == dot_cell) {
                out.len -= 1;
                continue;
            }
        }
        if (out.len == max_label) {
            out.cut = true;
            break;
        }
        out.buf[out.len] = cell;
        out.len += 1;
    }
    while (out.len > 0 and out.buf[out.len - 1] == ' ') out.len -= 1;
    return out;
}

/// Draws `text` with its top-left corner at (x, y), each font pixel a
/// `scale` x `scale` block.
pub fn drawText(c: Canvas, x: i32, y: i32, text: []const u8, scale: u32, color: Color) void {
    const s: i32 = @intCast(@max(scale, 1));
    for (text, 0..) |ch, n| {
        const gx = x + @as(i32, @intCast(n)) * glyph_w * s;
        for (glyph(ch), 0..) |row, ry| {
            var col: u3 = 0;
            while (col < glyph_w) : (col += 1) {
                if ((row >> (glyph_w - 1 - col)) & 1 == 0) continue;
                var dy: i32 = 0;
                while (dy < s) : (dy += 1) {
                    var dx: i32 = 0;
                    while (dx < s) : (dx += 1) c.blend(gx + @as(i32, col) * s + dx, y + @as(i32, @intCast(ry)) * s + dy, color, 1);
                }
            }
        }
    }
}

/// Longest label `pill` draws, in font cells; longer text is cut and ends
/// in "..".
pub const max_label = 48;

/// The size in pixels of a callout pill holding `label` (UTF-8).
pub fn pillSize(label: []const u8, scale: u32) struct { w: u32, h: u32 } {
    const s = @max(scale, 1);
    const cells = labelCells(label);
    const t = textSize(cells.slice(), s);
    return .{ .w = t.w + 26 * s, .h = t.h + 10 * s };
}

/// A callout: a rounded pill in `bg` with a thin `accent` edge, an accent dot
/// and `label` (UTF-8, see `labelCells`) in `fg`, its top-left corner at (x, y).
pub fn pill(c: Canvas, x: f32, y: f32, label: []const u8, scale: u32, bg: Color, fg: Color, accent: Color) void {
    const s = @max(scale, 1);
    const fs: f32 = @floatFromInt(s);
    const size = pillSize(label, s);
    const w: f32 = @floatFromInt(size.w);
    const h: f32 = @floatFromInt(size.h);
    fillRoundRect(c, x, y, w, h, h / 2, bg);
    strokeRoundRect(c, x + 0.5, y + 0.5, w - 1, h - 1, (h - 1) / 2, 1, accent.alpha(0.55));
    fillCircle(c, x + 10 * fs, y + h / 2, 3 * fs, accent);
    const cells = labelCells(label);
    const text = cells.slice();
    drawText(c, @intFromFloat(@round(x + 18 * fs)), @intFromFloat(@round(y + 5 * fs)), text, s, fg);
    if (cells.cut and text.len >= 2) {
        const dot_x = x + 18 * fs + @as(f32, @floatFromInt(text.len * glyph_w * s));
        fillRoundRect(c, dot_x - 12 * fs, y + 2, 12 * fs, h - 4, 0, bg);
        drawText(c, @intFromFloat(@round(dot_x - 12 * fs)), @intFromFloat(@round(y + 5 * fs)), "..", s, fg);
    }
}

/// Copies a label into `dst` (at least 4 bytes) for a later `pill`. A label
/// longer than `dst` is cut at a character boundary and ends in "…", so
/// the pill shows it was cut and never draws half a character.
pub fn copyLabel(dst: []u8, src: []const u8) usize {
    if (src.len <= dst.len) {
        @memcpy(dst[0..src.len], src);
        return src.len;
    }
    const ellipsis = "\u{2026}";
    var n = dst.len - ellipsis.len;
    // Back off over continuation bytes (10xxxxxx) to a character start.
    while (n > 0 and src[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(dst[0..n], src[0..n]);
    @memcpy(dst[n..][0..ellipsis.len], ellipsis);
    return n + ellipsis.len;
}

/// Whether every pixel's colour is the same (alpha ignored): an image with
/// nothing on it, such as a window that could not be drawn off screen.
pub fn flat(px: []const u32) bool {
    if (px.len == 0) return true;
    const first = px[0] & 0xffffff;
    for (px) |p| if (p & 0xffffff != first) return false;
    return true;
}

/// WCAG 2 relative luminance of 0xRRGGBB, 0..1.
pub fn luminance(rgb: u32) f32 {
    var l: f32 = 0;
    inline for (.{ 16, 8, 0 }, .{ 0.2126, 0.7152, 0.0722 }) |sh, k| {
        const v = @as(f32, @floatFromInt((rgb >> sh) & 0xff)) / 255;
        const lin = if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
        l += k * lin;
    }
    return l;
}

/// WCAG 2 contrast ratio of two colours, 1..21.
pub fn contrast(a: u32, b: u32) f32 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

/// The thin edge drawn along accent strokes: dark or light, whichever
/// contrasts more with `accent` (always 3:1 or more), so a ring in a grey
/// theme accent still shows on any background.
pub fn edgeFor(accent: u32) Color {
    return if (contrast(accent, cursor_fill.rgb) >= contrast(accent, cursor_outline.rgb)) cursor_fill else cursor_outline;
}

/// `strokeRoundRect` in `color` with an `edge`-wide line in `edgeFor` on
/// both sides of it.
pub fn strokeRoundRectEdged(c: Canvas, x: f32, y: f32, w: f32, h: f32, radius: f32, width: f32, edge: f32, color: Color) void {
    strokeRoundRect(c, x, y, w, h, radius, width + 2 * edge, edgeFor(color.rgb).alpha(color.a));
    strokeRoundRect(c, x, y, w, h, radius, width, color);
}

/// `fillCircle` with an `edge`-wide rim in `edgeFor` around it.
pub fn fillCircleEdged(c: Canvas, cx: f32, cy: f32, r: f32, edge: f32, color: Color) void {
    fillCircle(c, cx, cy, r + edge, edgeFor(color.rgb).alpha(color.a));
    fillCircle(c, cx, cy, r, color);
}

/// `strokeCircle` with an `edge`-wide line in `edgeFor` on both sides.
pub fn strokeCircleEdged(c: Canvas, cx: f32, cy: f32, r: f32, width: f32, edge: f32, color: Color) void {
    strokeCircle(c, cx, cy, r, width + 2 * edge, edgeFor(color.rgb).alpha(color.a));
    strokeCircle(c, cx, cy, r, width, color);
}

/// Where a callout pill `pw` x `ph` goes for a target `box` (x, y, w, h,
/// the ring drawn around it) with the agent cursor's tip at `tip` (its arrow
/// `arrow_w` x `arrow_h` reaches right and down from the tip), on a
/// `screen` (x, y, w, h): right of the arrow and below the box, flipped
/// above the box near the bottom and left of the tip near the right edge,
/// beside the box when it is as tall as the screen, and kept on the screen.
/// It covers neither the target nor the cursor whenever there is room.
pub fn calloutPos(box: [4]i32, tip: [2]i32, arrow_w: u32, arrow_h: u32, pw: u32, ph: u32, gap: i32, screen: [4]i32) [2]i32 {
    const sx0: i64 = screen[0];
    const sy0: i64 = screen[1];
    const sx1: i64 = sx0 + screen[2];
    const sy1: i64 = sy0 + screen[3];
    const bx0: i64 = box[0];
    const by0: i64 = box[1];
    const bx1: i64 = bx0 + box[2];
    const by1: i64 = by0 + box[3];
    const w: i64 = pw;
    const h: i64 = ph;
    const g: i64 = gap;
    var x: i64 = @as(i64, tip[0]) + arrow_w + g;
    if (x + w > sx1) x = @as(i64, tip[0]) - g - w;
    var y: i64 = by1 + g;
    if (y + h > sy1) y = by0 - g - h;
    if (y < sy0) {
        // No room above or below: beside the box, level with the tip.
        y = @as(i64, tip[1]) + arrow_h + g;
        if (y + h > sy1) y = @as(i64, tip[1]) - g - h;
        x = bx1 + g;
        if (x + w > sx1) x = bx0 - g - w;
    }
    x = std.math.clamp(x, sx0, @max(sx1 - w, sx0));
    y = std.math.clamp(y, sy0, @max(sy1 - h, sy0));
    return .{ @intCast(x), @intCast(y) };
}

fn alphaOf(p: u32) u32 {
    return p >> 24;
}

fn rgbOf(p: u32) [3]u32 {
    return .{ (p >> 16) & 0xff, (p >> 8) & 0xff, p & 0xff };
}

fn expectPremultiplied(c: Canvas) !void {
    for (c.px) |p| {
        const a = alphaOf(p);
        for (rgbOf(p)) |ch| try std.testing.expect(ch <= a);
    }
}

test "blend is premultiplied source-over" {
    try std.testing.expectEqual(@as(u32, 0xff2563eb), premul(.{ .rgb = 0x2563eb }));
    try std.testing.expectEqual(@as(u32, 0), premul(.{ .rgb = 0xffffff, .a = 0 }));
    const half = premul(.{ .rgb = 0xffffff, .a = 0.5 });
    try std.testing.expectEqual(@as(u32, 0x80808080), half);
    // Opaque black over half white stays opaque black.
    try std.testing.expectEqual(@as(u32, 0xff000000), over(half, 0x000000, 1));
}

test "circle, ring and halo coverage" {
    var px: [40 * 40]u32 = undefined;
    const c = Canvas.init(&px, 40, 40);
    c.clear();
    fillCircle(c, 20, 20, 8, .{ .rgb = 0xff0000 });
    try std.testing.expectEqual(@as(u32, 0xffff0000), c.get(20, 20));
    try std.testing.expectEqual(@as(u32, 0), c.get(0, 0));
    // A pixel straddling the edge is partly covered.
    const edge = alphaOf(c.get(27, 20));
    try std.testing.expect(edge > 40 and edge < 255);

    c.clear();
    strokeCircle(c, 20, 20, 10, 2, .{ .rgb = 0x00ff00 });
    try std.testing.expectEqual(@as(u32, 0), c.get(20, 20));
    try std.testing.expect(alphaOf(c.get(29, 19)) > 200 or alphaOf(c.get(30, 19)) > 200);
    try std.testing.expectEqual(@as(u32, 0), c.get(35, 20));

    c.clear();
    glow(c, 20, 20, 4, 16, .{ .rgb = 0x0000ff, .a = 0.5 });
    const inner = alphaOf(c.get(20, 20));
    const mid = alphaOf(c.get(29, 20));
    try std.testing.expect(inner >= 126 and inner <= 129);
    try std.testing.expect(mid > 0 and mid < inner);
    try std.testing.expectEqual(@as(u32, 0), c.get(37, 20));
    try expectPremultiplied(c);
}

test "ripple grows and fades" {
    var px: [64 * 64]u32 = undefined;
    const c = Canvas.init(&px, 64, 64);
    c.clear();
    ripple(c, 32, 32, 6, 26, 0, .{ .rgb = 0xffffff });
    try std.testing.expect(alphaOf(c.get(38, 31)) > 150);
    c.clear();
    ripple(c, 32, 32, 6, 26, 1, .{ .rgb = 0xffffff });
    for (c.px) |p| try std.testing.expectEqual(@as(u32, 0), p);
    c.clear();
    ripple(c, 32, 32, 6, 26, 0.5, .{ .rgb = 0xffffff });
    try std.testing.expectEqual(@as(u32, 0), c.get(38, 31));
    var seen: u32 = 0;
    var x: i32 = 50;
    while (x < 64) : (x += 1) seen = @max(seen, alphaOf(c.get(x, 31)));
    try std.testing.expect(seen > 40 and seen < 160);
}

test "rounded rectangle fill and outline" {
    var px: [40 * 30]u32 = undefined;
    const c = Canvas.init(&px, 40, 30);
    c.clear();
    fillRoundRect(c, 2, 2, 36, 26, 10, .{ .rgb = 0x123456 });
    try std.testing.expectEqual(@as(u32, 0xff123456), c.get(20, 15));
    try std.testing.expectEqual(@as(u32, 0), c.get(2, 2)); // the rounded corner is cut
    try std.testing.expectEqual(@as(u32, 0xff123456), c.get(20, 2));
    c.clear();
    strokeRoundRect(c, 4, 4, 32, 22, 6, 2, .{ .rgb = 0xffffff });
    try std.testing.expectEqual(@as(u32, 0), c.get(20, 15));
    try std.testing.expect(alphaOf(c.get(20, 4)) > 200);
    try std.testing.expect(alphaOf(c.get(4, 15)) > 200);
    try expectPremultiplied(c);
}

test "rounded rectangles painted by bands match the full distance field" {
    // Inside the canvas, past its edges, and at fractional positions.
    const cases = [_][5]f32{
        .{ 4, 4, 52, 40, 6 },           .{ 3.3, 2.7, 50.5, 41.2, 9.5 },
        .{ -30, -20, 100, 50, 8 },      .{ 10, 5, 12, 10, 8 },
        .{ -500, -400, 1000, 900, 16 },
    };
    var a: [64 * 48]u32 = undefined;
    var b: [64 * 48]u32 = undefined;
    const ca = Canvas.init(&a, 64, 48);
    const cb = Canvas.init(&b, 64, 48);
    const color: Color = .{ .rgb = 0x2563eb, .a = 0.9 };
    for (cases) |r| {
        ca.clear();
        cb.clear();
        strokeRoundRect(ca, r[0], r[1], r[2], r[3], r[4], 2, color);
        const o: f32 = 2;
        paint(cb, bounds(cb, r[0] - o, r[1] - o, r[0] + r[2] + o, r[1] + r[3] + o), StrokeSdf{ .inner = roundRectSdf(r[0], r[1], r[2], r[3], r[4]), .half = 1 }, color, 1);
        try std.testing.expectEqualSlices(u32, &b, &a);
        ca.clear();
        cb.clear();
        fillRoundRect(ca, r[0], r[1], r[2], r[3], r[4], color);
        paint(cb, bounds(cb, r[0] - 1, r[1] - 1, r[0] + r[2] + 1, r[1] + r[3] + 1), roundRectSdf(r[0], r[1], r[2], r[3], r[4]), color, 1);
        try std.testing.expectEqualSlices(u32, &b, &a);
    }
}

test "cursor: dark body, light outline, nothing left of the tip" {
    var px: [48 * 48]u32 = undefined;
    const c = Canvas.init(&px, 48, 48);
    c.clear();
    cursor(c, 10, 6, 2, cursor_fill, cursor_outline);
    // Inside the arrow body: the dark fill.
    const body = c.get(14, 22);
    try std.testing.expect(alphaOf(body) == 255);
    for (rgbOf(body)) |ch| try std.testing.expect(ch < 0x30);
    // Just outside the left edge: the light outline.
    const rim = c.get(9, 20);
    try std.testing.expect(alphaOf(rim) > 200);
    for (rgbOf(rim)) |ch| try std.testing.expect(ch > 0xa0);
    // Well left of and above the tip: untouched.
    try std.testing.expectEqual(@as(u32, 0), c.get(2, 2));
    // Right of the wing, low down: only a faint shadow at most.
    try std.testing.expect(alphaOf(c.get(40, 44)) < 40);
    try expectPremultiplied(c);
    const s = cursorSize(2);
    try std.testing.expect(s.w >= 25 and s.h >= 39);
}

test "text and pill" {
    try std.testing.expectEqual(@as(u32, 12), textSize("Hi", 1).w);
    var px: [120 * 30]u32 = undefined;
    const c = Canvas.init(&px, 120, 30);
    c.clear();
    drawText(c, 0, 0, "A", 1, .{ .rgb = 0xffffff });
    // 'A' row 2 is ..##.. ; row 4 is ##..##.
    try std.testing.expectEqual(@as(u32, 0xffffffff), c.get(2, 2));
    try std.testing.expectEqual(@as(u32, 0), c.get(0, 2));
    try std.testing.expectEqual(@as(u32, 0xffffffff), c.get(0, 4));
    try std.testing.expectEqual(@as(u32, 0), c.get(2, 4));
    // Scale 2 doubles every pixel.
    c.clear();
    drawText(c, 0, 0, "A", 2, .{ .rgb = 0xffffff });
    try std.testing.expectEqual(@as(u32, 0xffffffff), c.get(5, 5));
    try std.testing.expectEqual(@as(u32, 0), c.get(1, 5));

    c.clear();
    const size = pillSize("Save", 1);
    try std.testing.expectEqual(@as(u32, 24 + 26), size.w);
    try std.testing.expectEqual(@as(u32, 23), size.h);
    pill(c, 0, 0, "Save", 1, .{ .rgb = 0x0a0e17 }, .{ .rgb = 0xf0f4fa }, .{ .rgb = 0x2563eb });
    try std.testing.expectEqual(@as(u32, 0), c.get(0, 0)); // round end
    try std.testing.expectEqual(@as(u32, 0xff2563eb), c.get(10, 11)); // accent dot
    // Some label pixel is the light foreground.
    var light = false;
    var y: i32 = 5;
    while (y < 18) : (y += 1) {
        var x: i32 = 18;
        while (x < 42) : (x += 1) {
            if (c.get(x, y) == 0xfff0f4fa) light = true;
        }
    }
    try std.testing.expect(light);
    try std.testing.expectEqual(@as(u32, 0), c.get(60, 11)); // past the pill
    // Long labels are cut.
    const long = "x" ++ ("abcdefghij" ++ "abcdefghij" ++ "abcdefghij" ++ "abcdefghij" ++ "abcdefghij" ++ "abcdefghij");
    try std.testing.expectEqual(pillSize(long[0..max_label], 1).w, pillSize(long, 1).w);
    try expectPremultiplied(c);
}

test "drawing outside the canvas is clipped" {
    var px: [8 * 8]u32 = undefined;
    const c = Canvas.init(&px, 8, 8);
    c.clear();
    fillCircle(c, -50, -50, 10, .{ .rgb = 0xffffff });
    cursor(c, 100, 100, 3, cursor_fill, cursor_outline);
    pill(c, -500, 3, "far away", 1, .{ .rgb = 0 }, .{ .rgb = 0xffffff }, .{ .rgb = 0xff0000 });
    for (c.px) |p| try std.testing.expectEqual(@as(u32, 0), p);
}

test "labels are decoded as UTF-8, never drawn per byte" {
    const t = std.testing;
    try t.expectEqualStrings("Cafe creme", labelCells("Café crème").slice());
    try t.expectEqualStrings("Zurich - Lodz", labelCells("Zürich – Łódź").slice());
    try t.expectEqualStrings("'Save' \"as\"", labelCells("\u{2018}Save\u{2019} \u{201c}as\u{201d}").slice());
    // A run of characters the font lacks is one middle dot.
    const ru = labelCells("Открыть файл");
    try t.expectEqual(@as(usize, 1), ru.len);
    try t.expectEqual(dot_cell, ru.buf[0]);
    var mixed = labelCells("Save в PDF");
    try t.expectEqualStrings("Save \x7f PDF", mixed.slice());
    mixed = labelCells("保存 file");
    try t.expectEqualStrings("\x7f file", mixed.slice());
    // Invalid and cut-off UTF-8 is a dot too, one per run.
    try t.expectEqualStrings("a\x7fb", labelCells("a\xff\xfeb").slice());
    try t.expectEqualStrings("ok \x7f", labelCells("ok \xd0").slice());
    // The ellipsis or a label past max_label cells is cut.
    try t.expect(labelCells("Export\u{2026}").cut);
    try t.expectEqualStrings("Export", labelCells("Export\u{2026}").slice());
    var long: [120]u8 = undefined;
    for (0..60) |i| long[2 * i ..][0..2].* = "\u{e9}".*;
    const cells = labelCells(&long);
    try t.expect(cells.cut);
    try t.expectEqual(@as(usize, max_label), cells.len);
    // Width counts cells, not bytes.
    try t.expectEqual(pillSize("Cafe", 1).w, pillSize("Café", 1).w);
    // The dot glyph has pixels in the middle only.
    var px: [6 * 13]u32 = undefined;
    const c = Canvas.init(&px, 6, 13);
    c.clear();
    drawText(c, 0, 0, &.{dot_cell}, 1, .{ .rgb = 0xffffff });
    try t.expectEqual(@as(u32, 0xffffffff), c.get(2, 5));
    try t.expectEqual(@as(u32, 0), c.get(2, 0));
    try t.expectEqual(@as(u32, 0), c.get(0, 5));
}

test "the ring edge contrasts 3:1 with any accent" {
    const t = std.testing;
    const accents = [_]u32{ 0x808080, 0x767676, 0x9a9a9a, 0x2563eb, 0xffffff, 0x000000, 0xffd400, 0x00ff00, 0xe5e5e5, 0x333333, 0x5a5a5a };
    for (accents) |a| try t.expect(contrast(edgeFor(a).rgb, a) >= 3);
    try t.expectEqual(cursor_fill.rgb, edgeFor(0xd0d0d0).rgb);
    try t.expectEqual(cursor_outline.rgb, edgeFor(0x202020).rgb);
    try t.expectApproxEqAbs(@as(f32, 21), contrast(0xffffff, 0), 0.01);
    // The edge shows on both sides of the stroke.
    var px: [40 * 40]u32 = undefined;
    const c = Canvas.init(&px, 40, 40);
    c.clear();
    strokeRoundRectEdged(c, 5, 5, 30, 30, 4, 2, 1, .{ .rgb = 0x808080 });
    try t.expectEqual(@as(u32, 0xff808080), c.get(20, 5));
    const outside = c.get(20, 3);
    try t.expect(outside >> 24 > 0x80 and (outside & 0xff) < 0x30);
    const inside = c.get(20, 6);
    try t.expect(inside >> 24 > 0x80 and (inside & 0xff) < 0x30);
}

test "the callout covers neither the target nor the cursor" {
    const t = std.testing;
    const screen = [4]i32{ 0, 0, 1920, 1080 };
    const Geo = struct {
        fn meets(a: [4]i32, b: [4]i32) bool {
            return a[0] < b[0] + b[2] and b[0] < a[0] + a[2] and a[1] < b[1] + b[3] and b[1] < a[1] + a[3];
        }
    };
    const cases = [_][4]i32{
        .{ 94, 94, 212, 62 }, // a button
        .{ 400, 300, 36, 24 }, // a small checkbox
        .{ 1800, 500, 100, 40 }, // near the right edge
        .{ 300, 1040, 120, 30 }, // near the bottom
        .{ 0, 0, 900, 1080 }, // as tall as the screen
    };
    for (cases) |b| {
        const tip = [2]i32{ b[0] + @divTrunc(b[2], 2), b[1] + @divTrunc(b[3], 2) };
        const at = calloutPos(b, tip, 26, 36, 120, 23, 4, screen);
        const pill_box = [4]i32{ at[0], at[1], 120, 23 };
        try t.expect(!Geo.meets(pill_box, b));
        try t.expect(!Geo.meets(pill_box, .{ tip[0], tip[1], 26, 36 }));
        try t.expect(at[0] >= 0 and at[0] + 120 <= 1920 and at[1] >= 0 and at[1] + 23 <= 1080);
    }
    // Below the box and right of the arrow.
    try t.expectEqual([2]i32{ 200 + 26 + 4, 156 + 4 }, calloutPos(.{ 94, 94, 212, 62 }, .{ 200, 125 }, 26, 36, 120, 23, 4, screen));
    // Above near the bottom of the screen.
    try t.expectEqual(@as(i32, 1040 - 4 - 23), calloutPos(.{ 300, 1040, 120, 30 }, .{ 360, 1055 }, 26, 36, 120, 23, 4, screen)[1]);
    // Left of the tip near the right edge.
    try t.expectEqual(@as(i32, 1850 - 4 - 120), calloutPos(.{ 1800, 500, 100, 40 }, .{ 1850, 520 }, 26, 36, 120, 23, 4, screen)[0]);
}

test "a label copy is cut at a character and marked" {
    const t = std.testing;
    var buf: [8]u8 = undefined;
    try t.expectEqualStrings("Save", buf[0..copyLabel(&buf, "Save")]);
    // Five letters are 10 bytes; 5 bytes fit before the ellipsis, so two
    // whole letters stay.
    const n = copyLabel(&buf, "\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}");
    try t.expectEqualStrings("\u{e9}\u{e9}\u{2026}", buf[0..n]);
    const cells = labelCells(buf[0..n]);
    try t.expect(cells.cut);
    try t.expectEqualStrings("ee", cells.slice());
}

test "a flat image has one colour" {
    try std.testing.expect(flat(&.{ 0xff000000, 0x00000000, 0xff000000 }));
    try std.testing.expect(!flat(&.{ 0xff000000, 0xff000001 }));
    try std.testing.expect(flat(&.{}));
}
