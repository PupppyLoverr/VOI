//! Words on screen through Tesseract's C API, opened with `dlopen`
//! (libtesseract.so.5, then .so.4), so the engine links nothing and a desktop
//! without Tesseract reports OCR as unavailable. One `TessBaseAPI` is kept
//! for the process; the engine's call lock keeps it single-threaded.
//!
//! Small windows (under `upscale_below` pixels tall, dialogs and toolbars)
//! are doubled before recognition and the boxes halved again: small UI text
//! reads better, and the cost is low at that size. A 1280 x 800 screen reads
//! in about 0.6 s on one thread.

const std = @import("std");
const dom = @import("../dom.zig");
const ocr = @import("../ocr.zig");
const dl = @import("linux_dl.zig");
const grab = @import("grab_x11.zig");

const Api = opaque {};
const ResultIt = opaque {};
const PageIt = opaque {};

const Fns = struct {
    TessBaseAPICreate: *const fn () callconv(.c) ?*Api,
    TessBaseAPIInit3: *const fn (*Api, ?[*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    TessBaseAPISetPageSegMode: *const fn (*Api, c_int) callconv(.c) void,
    TessBaseAPISetImage: *const fn (*Api, [*]const u8, c_int, c_int, c_int, c_int) callconv(.c) void,
    TessBaseAPISetSourceResolution: *const fn (*Api, c_int) callconv(.c) void,
    TessBaseAPIRecognize: *const fn (*Api, ?*anyopaque) callconv(.c) c_int,
    TessBaseAPIGetIterator: *const fn (*Api) callconv(.c) ?*ResultIt,
    TessBaseAPIClear: *const fn (*Api) callconv(.c) void,
    TessResultIteratorGetPageIterator: *const fn (*ResultIt) callconv(.c) ?*PageIt,
    TessResultIteratorGetUTF8Text: *const fn (*const ResultIt, c_int) callconv(.c) ?[*:0]u8,
    TessResultIteratorConfidence: *const fn (*const ResultIt, c_int) callconv(.c) f32,
    TessResultIteratorNext: *const fn (*ResultIt, c_int) callconv(.c) c_int,
    TessResultIteratorDelete: *const fn (*ResultIt) callconv(.c) void,
    TessPageIteratorBoundingBox: *const fn (*const PageIt, c_int, *c_int, *c_int, *c_int, *c_int) callconv(.c) c_int,
    TessPageIteratorIsAtBeginningOf: *const fn (*const PageIt, c_int) callconv(.c) c_int,
    TessDeleteText: *const fn ([*:0]u8) callconv(.c) void,
    /// From libgomp when Tesseract is built with OpenMP. Its worker threads
    /// spin while waiting, which makes recognition many times slower on a
    /// busy machine, so the engine asks for one thread.
    omp_set_num_threads: ?*const fn (c_int) callconv(.c) void,
};

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

const ril_textline: c_int = 2;
const ril_word: c_int = 3;
/// PSM_SPARSE_TEXT: as much text as possible, in no particular order.
const psm_sparse_text: c_int = 11;
const upscale_below: u32 = 400;

var state: enum { untried, ok, missing } = .untried;
var fns: Fns = undefined;
var api: *Api = undefined;

fn load() bool {
    switch (state) {
        .ok => return true,
        .missing => return false,
        .untried => {},
    }
    state = .missing;
    // Tesseract built with OpenMP asks for 4 threads per LSTM step, and
    // libgomp's waiting threads spin: on a busy machine one screen took 85 s
    // instead of 0.6 s. libgomp reads OMP_THREAD_LIMIT once, when it loads
    // with Tesseract, so it is set (unless the user set it) just before the
    // first dlopen. This is the only environment write in the engine, and it
    // happens once.
    _ = setenv("OMP_THREAD_LIMIT", "1", 0);
    var libs: [1]std.DynLib = .{dl.open(&.{ "libtesseract.so.5", "libtesseract.so.4", "libtesseract.so" }) orelse return false};
    fns = dl.bind(Fns, &libs) orelse return false;
    api = fns.TessBaseAPICreate() orelse return false;
    const lang: [*:0]const u8 = std.c.getenv("VOUY_OCR_LANG") orelse "eng";
    // A null data path uses TESSDATA_PREFIX or the build's default.
    if (fns.TessBaseAPIInit3(api, null, lang) != 0) return false;
    fns.TessBaseAPISetPageSegMode(api, psm_sparse_text);
    state = .ok;
    return true;
}

/// Why OCR cannot run, or null when it can.
pub fn unavailableReason() ?[]const u8 {
    if (load()) return null;
    return "Tesseract not found: install tesseract-ocr and tesseract-ocr-eng for OCR";
}

/// Recognizes the words in `img` and appends them to `out` (boxes relative
/// to the image's top-left corner). Word text lives in `a`.
pub fn recognize(a: std.mem.Allocator, img: grab.Gray, out: *std.ArrayList(ocr.Word)) error{ OutOfMemory, Unsupported }!void {
    if (!load()) return error.Unsupported;
    const f = &fns;
    var k: u32 = 1;
    var px = img.px;
    var w = img.w;
    var h = img.h;
    if (img.h < upscale_below and img.w < 2000) {
        k = 2;
        px = try a.alloc(u8, @as(usize, img.w) * 2 * img.h * 2);
        upscale2(px, img.px, img.w, img.h);
        w = img.w * 2;
        h = img.h * 2;
    }
    if (f.omp_set_num_threads) |set| set(1);
    f.TessBaseAPISetImage(api, px.ptr, @intCast(w), @intCast(h), 1, @intCast(w));
    f.TessBaseAPISetSourceResolution(api, @intCast(96 * k));
    defer f.TessBaseAPIClear(api);
    if (f.TessBaseAPIRecognize(api, null) != 0) return;
    const it = f.TessBaseAPIGetIterator(api) orelse return;
    defer f.TessResultIteratorDelete(it);
    const page = f.TessResultIteratorGetPageIterator(it) orelse return;
    var line: u32 = 0;
    var first = true;
    while (true) {
        if (!first and f.TessPageIteratorIsAtBeginningOf(page, ril_textline) != 0) line += 1;
        first = false;
        var l: c_int = 0;
        var t: c_int = 0;
        var r: c_int = 0;
        var b: c_int = 0;
        if (f.TessPageIteratorBoundingBox(page, ril_word, &l, &t, &r, &b) != 0) {
            if (f.TessResultIteratorGetUTF8Text(it, ril_word)) |s| {
                defer f.TessDeleteText(s);
                const text = std.mem.trim(u8, std.mem.span(s), " \t\r\n");
                if (text.len > 0) try out.append(a, .{
                    .text = try a.dupe(u8, text),
                    .box = .{ .x = @divTrunc(l, @as(c_int, @intCast(k))), .y = @divTrunc(t, @as(c_int, @intCast(k))), .w = @divTrunc(r - l, @as(c_int, @intCast(k))), .h = @divTrunc(b - t, @as(c_int, @intCast(k))) },
                    .conf = f.TessResultIteratorConfidence(it, ril_word) / 100,
                    .line = line,
                });
            }
        }
        if (f.TessResultIteratorNext(it, ril_word) == 0) break;
    }
}

/// Doubles a grey image with bilinear filtering.
fn upscale2(out: []u8, in: []const u8, w: u32, h: u32) void {
    const ow = w * 2;
    for (0..h * 2) |oy| {
        const sy = @as(f32, @floatFromInt(oy)) / 2 - 0.25;
        const y0: usize = @intFromFloat(std.math.clamp(@floor(sy), 0, @as(f32, @floatFromInt(h - 1))));
        const y1 = @min(y0 + 1, h - 1);
        const fy = std.math.clamp(sy - @as(f32, @floatFromInt(y0)), 0, 1);
        for (0..ow) |ox| {
            const sx = @as(f32, @floatFromInt(ox)) / 2 - 0.25;
            const x0: usize = @intFromFloat(std.math.clamp(@floor(sx), 0, @as(f32, @floatFromInt(w - 1))));
            const x1 = @min(x0 + 1, w - 1);
            const fx = std.math.clamp(sx - @as(f32, @floatFromInt(x0)), 0, 1);
            const p00: f32 = @floatFromInt(in[y0 * w + x0]);
            const p01: f32 = @floatFromInt(in[y0 * w + x1]);
            const p10: f32 = @floatFromInt(in[y1 * w + x0]);
            const p11: f32 = @floatFromInt(in[y1 * w + x1]);
            const top = p00 + (p01 - p00) * fx;
            const bot = p10 + (p11 - p10) * fx;
            out[oy * ow + ox] = @intFromFloat(std.math.clamp(@round(top + (bot - top) * fy), 0, 255));
        }
    }
}

test "upscale keeps flat areas and edges" {
    const in = [_]u8{ 0, 0, 255, 255, 0, 0, 255, 255 };
    var out: [32]u8 = undefined;
    upscale2(&out, &in, 4, 2);
    try std.testing.expectEqual(@as(u8, 0), out[0]);
    try std.testing.expectEqual(@as(u8, 255), out[7]);
    try std.testing.expect(out[3] > 0 and out[3] < 255 or out[4] > 0 and out[4] < 255);
}
