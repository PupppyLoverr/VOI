//! macOS OCR: Vision's `VNRecognizeTextRequest` on a CGImage, called through
//! the Objective-C runtime. libobjc, Foundation and Vision are opened with
//! `std.DynLib` on first use and never linked, like the rest of the macOS
//! backend. Each recognized word comes back with its text, its line, the
//! line's confidence and a box normalized to the image (origin at the bottom
//! left, from `boundingBoxForRange:`); `darwin.zig` maps the box onto the
//! screen and turns words into nodes with `ocr.zig`, which splits a line
//! where words are far apart (two toolbar labels on one baseline).
//!
//! `objc_msgSend` is cast to each method's own C signature. A method that
//! returns a struct larger than 16 bytes (`boundingBox`, a CGRect) goes
//! through `objc_msgSend_stret` on x86_64; arm64 has no stret variant.
//!
//! Compile-checked only: not yet run on a Mac.

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("../backend.zig");
const tables = @import("darwin_tables.zig");

const Error = backend.Error;

/// Any Objective-C object, class or selector.
const Id = *anyopaque;
const CGPoint = extern struct { x: f64, y: f64 };
const CGSize = extern struct { width: f64, height: f64 };
const CGRect = extern struct { origin: CGPoint, size: CGSize };
const NSRange = extern struct { location: usize, length: usize };

/// VNRequestTextRecognitionLevel: 0 accurate, 1 fast. Fast keeps a sparse
/// window to tens of milliseconds.
const recognition_fast: isize = 1;
/// Lines and words read from one image at most.
const max_lines = 400;
const max_words = 2000;

/// One recognized word. `text` is valid only during the sink call.
pub const Line = struct {
    text: []const u8,
    /// Words of one recognized line share this.
    line: u32,
    /// Normalized to the image, origin at the bottom left.
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    /// 0..1.
    conf: f32,
};

const Objc = struct {
    objc_getClass: *const fn ([*:0]const u8) callconv(.c) ?Id,
    sel_registerName: *const fn ([*:0]const u8) callconv(.c) ?Id,
    objc_msgSend: *const fn () callconv(.c) void,
    /// x86_64 only.
    objc_msgSend_stret: ?*const fn () callconv(.c) void,
    objc_autoreleasePoolPush: *const fn () callconv(.c) ?*anyopaque,
    objc_autoreleasePoolPop: *const fn (?*anyopaque) callconv(.c) void,
};

const Sel = enum {
    alloc,
    init,
    release,
    dictionary,
    arrayWithObject_,
    initWithCGImage_options_,
    setRecognitionLevel_,
    setUsesLanguageCorrection_,
    performRequests_error_,
    results,
    count,
    objectAtIndex_,
    topCandidates_,
    firstObject,
    string,
    UTF8String,
    confidence,
    boundingBox,
    boundingBoxForRange_error_,
};
const n_sels = @backingInt(Sel.boundingBoxForRange_error_) + 1;

const Vn = struct {
    objc: Objc,
    sels: [n_sels]Id,
    NSDictionary: Id,
    NSArray: Id,
    VNImageRequestHandler: Id,
    VNRecognizeTextRequest: Id,

    fn sel(v: *const Vn, s: Sel) Id {
        return v.sels[@backingInt(s)];
    }

    /// `objc_msgSend` as a function of type `F`.
    fn msg(v: *const Vn, comptime F: type) F {
        return @ptrCast(v.objc.objc_msgSend);
    }
};

var state: union(enum) { unloaded, failed, ready: Vn } = .unloaded;

fn lib() Error!*const Vn {
    switch (state) {
        .ready => |*v| return v,
        .failed => return error.Unsupported,
        .unloaded => {
            state = if (load()) |v| .{ .ready = v } else .failed;
            return lib();
        },
    }
}

fn load() ?Vn {
    var v: Vn = undefined;
    v.objc = resolve(Objc, "/usr/lib/libobjc.A.dylib") orelse return null;
    if (builtin.cpu.arch == .x86_64 and v.objc.objc_msgSend_stret == null) return null;
    // Loading the frameworks registers their classes with the runtime.
    _ = std.DynLib.openZ("/System/Library/Frameworks/Foundation.framework/Foundation") catch return null;
    _ = std.DynLib.openZ("/System/Library/Frameworks/Vision.framework/Vision") catch return null;
    for (&v.sels, 0..) |*slot, i| {
        var buf: [64]u8 = undefined;
        const name = selName(@tagName(@as(Sel, @fromBackingInt(@intCast(i)))), &buf);
        slot.* = v.objc.sel_registerName(name) orelse return null;
    }
    v.NSDictionary = v.objc.objc_getClass("NSDictionary") orelse return null;
    v.NSArray = v.objc.objc_getClass("NSArray") orelse return null;
    // macOS 10.15 and later.
    v.VNImageRequestHandler = v.objc.objc_getClass("VNImageRequestHandler") orelse return null;
    v.VNRecognizeTextRequest = v.objc.objc_getClass("VNRecognizeTextRequest") orelse return null;
    return v;
}

/// A selector name from its `Sel` tag: each `_` is a `:` ("objectAtIndex_"
/// is "objectAtIndex:"). No selector used here has an underscore of its own.
fn selName(tag: []const u8, buf: *[64]u8) [*:0]const u8 {
    for (tag, 0..) |c, i| buf[i] = if (c == '_') ':' else c;
    buf[tag.len] = 0;
    return @ptrCast(buf);
}

fn resolve(comptime T: type, path: [:0]const u8) ?T {
    var dl = std.DynLib.openZ(path) catch return null;
    var out: T = undefined;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |field, F| {
        switch (@typeInfo(F)) {
            .optional => |o| @field(out, field) = dl.lookup(o.child, field),
            else => @field(out, field) = dl.lookup(F, field) orelse return null,
        }
    }
    return out;
}

/// Recognizes the text lines in `image` (a CGImageRef) and calls
/// `sink(ctx, line)` for each, inside one autorelease pool.
pub fn recognize(image: *anyopaque, ctx: anytype, comptime sink: fn (@TypeOf(ctx), Line) Error!void) Error!void {
    const v = try lib();
    const pool = v.objc.objc_autoreleasePoolPush();
    defer v.objc.objc_autoreleasePoolPop(pool);

    const send0 = v.msg(*const fn (Id, Id) callconv(.c) ?Id);
    const sendObj = v.msg(*const fn (Id, Id, ?Id) callconv(.c) ?Id);
    const sendIndex = v.msg(*const fn (Id, Id, usize) callconv(.c) ?Id);
    const sendInt = v.msg(*const fn (Id, Id, isize) callconv(.c) void);
    const sendBool = v.msg(*const fn (Id, Id, u8) callconv(.c) void);
    const sendCount = v.msg(*const fn (Id, Id) callconv(.c) usize);
    const sendInitImage = v.msg(*const fn (Id, Id, *anyopaque, ?Id) callconv(.c) ?Id);
    const sendPerform = v.msg(*const fn (Id, Id, Id, ?*?Id) callconv(.c) u8);
    const sendFloat = v.msg(*const fn (Id, Id) callconv(.c) f32);
    const sendCString = v.msg(*const fn (Id, Id) callconv(.c) ?[*:0]const u8);

    const options = send0(v.NSDictionary, v.sel(.dictionary)) orelse return error.ActionFailed;
    const handler_raw = send0(v.VNImageRequestHandler, v.sel(.alloc)) orelse return error.OutOfMemory;
    const handler = sendInitImage(handler_raw, v.sel(.initWithCGImage_options_), image, options) orelse return error.ActionFailed;
    defer _ = send0(handler, v.sel(.release));
    const req_raw = send0(v.VNRecognizeTextRequest, v.sel(.alloc)) orelse return error.OutOfMemory;
    const req = send0(req_raw, v.sel(.init)) orelse return error.ActionFailed;
    defer _ = send0(req, v.sel(.release));
    sendInt(req, v.sel(.setRecognitionLevel_), recognition_fast);
    sendBool(req, v.sel(.setUsesLanguageCorrection_), 0);

    const reqs = sendObj(v.NSArray, v.sel(.arrayWithObject_), req) orelse return error.OutOfMemory;
    if (sendPerform(handler, v.sel(.performRequests_error_), reqs, null) == 0) return error.ActionFailed;
    const sendRange = v.msg(*const fn (Id, Id, NSRange, ?*?Id) callconv(.c) ?Id);
    const results = send0(req, v.sel(.results)) orelse return;
    const n = @min(sendCount(results, v.sel(.count)), max_lines);
    var words: usize = 0;
    for (0..n) |i| {
        const obs = sendIndex(results, v.sel(.objectAtIndex_), i) orelse continue;
        const cands = sendIndex(obs, v.sel(.topCandidates_), 1) orelse continue;
        const best = send0(cands, v.sel(.firstObject)) orelse continue;
        const str = send0(best, v.sel(.string)) orelse continue;
        const text = std.mem.span(sendCString(str, v.sel(.UTF8String)) orelse continue);
        const conf = sendFloat(best, v.sel(.confidence));
        const line = boundingBox(v, obs);
        // UTF-16 length of the line, for the fallback box of a word.
        var end: usize = 0;
        var len16: usize = 0;
        while (tables.nextWord(text, &end, &len16)) |_| {}
        var pos: usize = 0;
        var pos16: usize = 0;
        while (tables.nextWord(text, &pos, &pos16)) |w| {
            if (words >= max_words) return;
            words += 1;
            // The word's own box; else its share of the line by position.
            var r = line;
            if (sendRange(best, v.sel(.boundingBoxForRange_error_), .{ .location = w.loc, .length = w.len }, null)) |box| {
                r = boundingBox(v, box);
            } else if (len16 > 0) {
                const f0: f64 = @as(f64, @floatFromInt(w.loc)) / @as(f64, @floatFromInt(len16));
                const f1: f64 = @as(f64, @floatFromInt(w.len)) / @as(f64, @floatFromInt(len16));
                r.origin.x = line.origin.x + line.size.width * f0;
                r.size.width = line.size.width * f1;
            }
            try sink(ctx, .{
                .text = w.text,
                .line = @intCast(i),
                .x = r.origin.x,
                .y = r.origin.y,
                .w = r.size.width,
                .h = r.size.height,
                .conf = conf,
            });
        }
    }
}

/// `[observation boundingBox]` (a VNRecognizedTextObservation or the
/// VNRectangleObservation of a word): a CGRect (32 bytes) is returned in memory on
/// x86_64, so that arch needs `objc_msgSend_stret`; arm64 returns it in
/// registers through plain `objc_msgSend`.
fn boundingBox(v: *const Vn, obs: Id) CGRect {
    const F = *const fn (Id, Id) callconv(.c) CGRect;
    const f: F = if (builtin.cpu.arch == .x86_64) @ptrCast(v.objc.objc_msgSend_stret.?) else @ptrCast(v.objc.objc_msgSend);
    return f(obs, v.sel(.boundingBox));
}

test {
    if (builtin.os.tag.isDarwin()) std.testing.refAllDecls(@This());
}

test "selector names" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("initWithCGImage:options:", std.mem.span(selName("initWithCGImage_options_", &buf)));
    try std.testing.expectEqualStrings("UTF8String", std.mem.span(selName("UTF8String", &buf)));
}
