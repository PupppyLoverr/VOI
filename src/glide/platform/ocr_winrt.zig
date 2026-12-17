//! OCR on Windows with Windows.Media.Ocr (Windows 10+), for windows whose
//! UI Automation tree is nearly empty. Compile-checked only: no call has run
//! on Windows yet. The IIDs, vtable slots, parameter orders and enum values
//! below were checked against the bindings windows-rs generates from the
//! Windows SDK metadata (Windows.Media.Ocr, Windows.Graphics.Imaging,
//! Windows.Foundation, IVectorView, IAsyncOperation, and
//! IMemoryBufferByteAccess from Win32), and IAsyncInfo against MinGW's
//! asyncinfo.h. Each slot constant names the methods that come before it.
//!
//! Steps: PrintWindow(PW_RENDERFULLCONTENT) the target's own top-level
//! window into a 32-bit top-down DIB, which holds only its pixels even where
//! other windows cover it. When that fails (Windows before 8.1, or an empty
//! image), BitBlt the window's screen rectangle instead and paint the parts
//! that other windows cover one flat colour (the caller lists them: a screen
//! grab shows whatever is in front of the target, and that text must not
//! pass for the target's). Either way no other window's text is read. Copy
//! the rows into a
//! `SoftwareBitmap` (Bgra8) through
//! `IMemoryBufferByteAccess`; `OcrEngine.TryCreateFromUserProfileLanguages`
//! then `RecognizeAsync`, polled until it completes or the deadline passes;
//! read lines, words, their text and bounding boxes; hand the words to
//! `ocr.addWords`, which makes the text nodes.
//!
//! WinRT is reached through combase's `RoGetActivationFactory` with HSTRING
//! class names; every interface is IInspectable, so its own methods start at
//! slot 6. The engine and the bitmap factory are created once and kept.

const std = @import("std");
const backend = @import("../backend.zig");
const dom = @import("../dom.zig");
const ocr = @import("../ocr.zig");
const w = @import("windows_sys.zig");
const tables = @import("windows_tables.zig");
const raster = @import("../raster.zig");

const Error = backend.Error;
const This = *anyopaque;
const HRESULT = w.HRESULT;

fn guid(a: u32, b: u16, c: u16, d: [8]u8) w.GUID {
    return .{ .a = a, .b = b, .c = c, .d = d };
}

const IID_IOcrEngineStatics = guid(0x5bffa85a, 0x3384, 0x3540, .{ 0x99, 0x40, 0x69, 0x91, 0x20, 0xd4, 0x28, 0xa8 });
const IID_ISoftwareBitmapFactory = guid(0xc99feb69, 0x2d62, 0x4d47, .{ 0xa6, 0xb3, 0x4f, 0xdb, 0x6a, 0x07, 0xfd, 0xf8 });
const IID_IAsyncInfo = guid(0x00000036, 0x0000, 0x0000, .{ 0xc0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46 });
const IID_IMemoryBuffer = guid(0xfbc4dd2a, 0x245b, 0x11e4, .{ 0xaf, 0x98, 0x68, 0x94, 0x23, 0x26, 0x0c, 0xf8 });
const IID_IMemoryBufferByteAccess = guid(0x5b0d3235, 0x4dba, 0x4d44, .{ 0x86, 0x5e, 0x8f, 0x1d, 0x0e, 0x4f, 0xd0, 0x4d });
const IID_IClosable = guid(0x30d5a829, 0x7fa4, 0x4026, .{ 0x83, 0xbb, 0xd7, 0x5b, 0xae, 0x4e, 0xa9, 0x9e });

// Vtable slots. IUnknown has 3, IInspectable adds 3 (GetIids,
// GetRuntimeClassName, GetTrustLevel).
const slot_release = 2;
const slot_query = 0;
/// IOcrEngineStatics: MaxImageDimension, AvailableRecognizerLanguages,
/// IsLanguageSupported, TryCreateFromLanguage, TryCreateFromUserProfileLanguages.
const ocr_statics_max_dimension = 6;
const ocr_statics_from_user_languages = 10;
/// IOcrEngine: RecognizeAsync, RecognizerLanguage.
const ocr_engine_recognize = 6;
/// IAsyncInfo: Id, Status, ErrorCode, Cancel, Close.
const async_info_status = 7;
const async_info_cancel = 9;
/// IAsyncOperation<T>: put_Completed, get_Completed, GetResults.
const async_op_results = 8;
/// IOcrResult: Lines, TextAngle, Text. IOcrLine: Words, Text.
/// IOcrWord: BoundingRect, Text.
const result_lines = 6;
const line_words = 6;
const word_rect = 6;
const word_text = 7;
/// IVectorView<T>: GetAt, Size, IndexOf, GetMany.
const vector_get_at = 6;
const vector_size = 7;
/// ISoftwareBitmapFactory: Create, CreateWithAlpha.
const bitmap_factory_create_with_alpha = 7;
/// ISoftwareBitmap: BitmapPixelFormat, BitmapAlphaMode, PixelWidth,
/// PixelHeight, IsReadOnly, DpiX (put, get), DpiY (put, get), LockBuffer.
const bitmap_lock_buffer = 15;
/// IBitmapBuffer: GetPlaneCount, GetPlaneDescription.
const bitmap_buffer_plane = 7;
/// IMemoryBuffer: CreateReference. IClosable: Close.
const memory_buffer_reference = 6;
const closable_close = 6;
/// IMemoryBufferByteAccess (classic COM): GetBuffer.
const byte_access_get_buffer = 3;

const pixel_bgra8: i32 = 87;
const alpha_ignore: i32 = 2;
const access_write: i32 = 2;
const status_started: i32 = 0;
const status_completed: i32 = 1;

/// Windows.Foundation.Rect.
const RectF = extern struct { x: f32, y: f32, w: f32, h: f32 };
/// Windows.Graphics.Imaging.BitmapPlaneDescription.
const Plane = extern struct { start: i32, width: i32, height: i32, stride: i32 };

fn call(comptime F: type, obj: *anyopaque, index: usize) F {
    return w.slot(F, obj, index);
}

fn release(obj: ?*anyopaque) void {
    if (obj) |o| _ = call(*const fn (This) callconv(.winapi) u32, o, slot_release)(o);
}

fn query(obj: *anyopaque, iid: *const w.GUID) ?*anyopaque {
    var out: ?*anyopaque = null;
    if (call(*const fn (This, *const w.GUID, *?*anyopaque) callconv(.winapi) HRESULT, obj, slot_query)(obj, iid, &out) < 0) return null;
    return out;
}

/// A method that returns one interface pointer.
fn getObj(obj: *anyopaque, index: usize) ?*anyopaque {
    var out: ?*anyopaque = null;
    if (call(*const fn (This, *?*anyopaque) callconv(.winapi) HRESULT, obj, index)(obj, &out) < 0) return null;
    return out;
}

fn close(obj: *anyopaque) void {
    const c = query(obj, &IID_IClosable) orelse return;
    defer release(c);
    _ = call(*const fn (This) callconv(.winapi) HRESULT, c, closable_close)(c);
}

fn factory(rt: *const w.WinRt, class: []const u16, iid: *const w.GUID) ?*anyopaque {
    var name: ?w.HSTRING = null;
    if (rt.WindowsCreateString(class.ptr, @intCast(class.len), &name) < 0) return null;
    defer _ = rt.WindowsDeleteString(name);
    var out: ?*anyopaque = null;
    if (rt.RoGetActivationFactory(name orelse return null, iid, &out) < 0) return null;
    return out;
}

var engine: ?*anyopaque = null;
var bitmaps: ?*anyopaque = null;
var max_dimension: u32 = 0;
var unavailable = false;

/// The OCR engine for the user's languages and the SoftwareBitmap factory,
/// made on first use. Unsupported when Windows has neither (before 10, or
/// no OCR language installed).
fn setup(rt: *const w.WinRt) Error!void {
    if (engine != null and bitmaps != null) return;
    if (unavailable) return error.Unsupported;
    unavailable = true;
    const statics = factory(rt, std.unicode.utf8ToUtf16LeStringLiteral("Windows.Media.Ocr.OcrEngine"), &IID_IOcrEngineStatics) orelse return error.Unsupported;
    defer release(statics);
    var max: u32 = 0;
    if (call(*const fn (This, *u32) callconv(.winapi) HRESULT, statics, ocr_statics_max_dimension)(statics, &max) < 0 or max == 0) max = 4096;
    const eng = getObj(statics, ocr_statics_from_user_languages) orelse return error.Unsupported;
    errdefer release(eng);
    const bf = factory(rt, std.unicode.utf8ToUtf16LeStringLiteral("Windows.Graphics.Imaging.SoftwareBitmap"), &IID_ISoftwareBitmapFactory) orelse return error.Unsupported;
    engine = eng;
    bitmaps = bf;
    max_dimension = max;
    unavailable = false;
}

/// What a covered part of the grab is painted: one flat colour has no text.
const blank_pixel: u32 = 0xff80_8080;

/// user32's PrintWindow (Windows XP+; PW_RENDERFULLCONTENT needs 8.1+).
const Print = struct {
    PrintWindow: *const fn (w.HWND, w.HDC, u32) callconv(.winapi) w.BOOL,
};
const print = w.Lib(Print, &.{"user32.dll"}).get;
/// Renders DirectComposition and hardware-accelerated content too.
const pw_renderfullcontent: u32 = 0x2;

/// Pixels of a screen rectangle or of one window, top-down BGRA.
const Grab = struct {
    g: *const w.Gdi,
    dc: w.HDC,
    bmp: w.HGDIOBJ,
    old: ?w.HGDIOBJ,
    bits: [*]u32,
    w: u32,
    h: u32,

    /// An empty DIB of `r`'s size (at most `max` a side) in a memory DC.
    fn dib(g: *const w.Gdi, r: dom.Rect, max: u32) Error!Grab {
        const width: u32 = @intCast(std.math.clamp(r.w, 0, @as(i32, @intCast(@min(max, 8192)))));
        const height: u32 = @intCast(std.math.clamp(r.h, 0, @as(i32, @intCast(@min(max, 8192)))));
        if (width < 8 or height < 8) return error.NotFound;
        const dc = g.CreateCompatibleDC(null) orelse return error.OutOfMemory;
        errdefer _ = g.DeleteDC(dc);
        const info: w.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = @intCast(width), .biHeight = -@as(i32, @intCast(height)) } };
        var bits: ?*anyopaque = null;
        const bmp = g.CreateDIBSection(dc, &info, w.DIB_RGB_COLORS, &bits, null, 0) orelse return error.OutOfMemory;
        errdefer _ = g.DeleteObject(bmp);
        const px = bits orelse return error.OutOfMemory;
        const old = g.SelectObject(dc, bmp);
        return .{ .g = g, .dc = dc, .bmp = bmp, .old = old, .bits = @ptrCast(@alignCast(px)), .w = width, .h = height };
    }

    /// The screen inside `r`: whatever is in front of the target too, so
    /// the caller blanks the covered parts.
    fn take(g: *const w.Gdi, r: dom.Rect, max: u32) Error!Grab {
        var gr = try dib(g, r, max);
        errdefer gr.free();
        const screen = g.GetDC(null) orelse return error.PermissionDenied;
        defer _ = g.ReleaseDC(null, screen);
        // The overlay's windows are kept out of captures (Windows 10 2004+)
        // or are among the windows the caller has blanked.
        if (g.BitBlt(gr.dc, 0, 0, @intCast(gr.w), @intCast(gr.h), screen, r.x, r.y, w.SRCCOPY) == 0) {
            return error.PermissionDenied; // another desktop (UAC, lock screen)
        }
        // GDI may batch the copy; it must be done before the bits are read.
        if (g.GdiFlush) |flush| _ = flush();
        return gr;
    }

    /// Window `hwnd`'s own pixels (its GetWindowRect `r`), not what covers
    /// it. Null when PrintWindow fails or draws one flat colour (Windows
    /// before 8.1 cannot render some windows off screen).
    fn takeWindow(g: *const w.Gdi, hwnd: w.HWND, r: dom.Rect, max: u32) Error!?Grab {
        const p = print() orelse return null;
        var gr = try dib(g, r, max);
        if (p.PrintWindow(hwnd, gr.dc, pw_renderfullcontent) == 0) {
            gr.free();
            return null;
        }
        if (g.GdiFlush) |flush| _ = flush();
        if (raster.flat(gr.bits[0 .. @as(usize, gr.w) * gr.h])) {
            gr.free();
            return null;
        }
        return gr;
    }

    /// Paints the parts of screen rectangles `covers` inside the grab, whose
    /// top-left corner is screen point (x, y), with `blank_pixel`.
    fn blank(gr: *Grab, x: i32, y: i32, covers: []const dom.Rect) void {
        for (covers) |c| {
            const s = tables.grabClip(x, y, gr.w, gr.h, c) orelse continue;
            for (s.y..s.y + s.h) |row| @memset(gr.bits[row * gr.w + s.x ..][0..s.w], blank_pixel);
        }
    }

    fn free(gr: *Grab) void {
        if (gr.old) |o| _ = gr.g.SelectObject(gr.dc, o);
        _ = gr.g.DeleteObject(gr.bmp);
        _ = gr.g.DeleteDC(gr.dc);
    }
};

/// A SoftwareBitmap (Bgra8, alpha ignored) holding the grab.
fn toBitmap(gr: *const Grab) Error!*anyopaque {
    const bf = bitmaps.?;
    var bmp: ?*anyopaque = null;
    const create = call(*const fn (This, i32, i32, i32, i32, *?*anyopaque) callconv(.winapi) HRESULT, bf, bitmap_factory_create_with_alpha);
    if (create(bf, pixel_bgra8, @intCast(gr.w), @intCast(gr.h), alpha_ignore, &bmp) < 0) return error.OutOfMemory;
    const bitmap = bmp orelse return error.OutOfMemory;
    errdefer release(bitmap);
    // The buffer must be closed before the bitmap is used again.
    var buf_opt: ?*anyopaque = null;
    if (call(*const fn (This, i32, *?*anyopaque) callconv(.winapi) HRESULT, bitmap, bitmap_lock_buffer)(bitmap, access_write, &buf_opt) < 0) return error.ActionFailed;
    const buf = buf_opt orelse return error.ActionFailed;
    defer {
        close(buf);
        release(buf);
    }
    var plane: Plane = undefined;
    if (call(*const fn (This, i32, *Plane) callconv(.winapi) HRESULT, buf, bitmap_buffer_plane)(buf, 0, &plane) < 0) return error.ActionFailed;
    const mem = query(buf, &IID_IMemoryBuffer) orelse return error.ActionFailed;
    defer release(mem);
    const ref = getObj(mem, memory_buffer_reference) orelse return error.ActionFailed;
    defer {
        close(ref);
        release(ref);
    }
    const access = query(ref, &IID_IMemoryBufferByteAccess) orelse return error.ActionFailed;
    defer release(access);
    var data: ?[*]u8 = null;
    var cap: u32 = 0;
    if (call(*const fn (This, *?[*]u8, *u32) callconv(.winapi) HRESULT, access, byte_access_get_buffer)(access, &data, &cap) < 0) return error.ActionFailed;
    const dst = data orelse return error.ActionFailed;
    const row = tables.ocrRowCopy(plane.start, plane.stride, plane.height, gr.w, gr.h, cap) orelse return error.ActionFailed;
    for (0..gr.h) |y| {
        const out: [*]u32 = @ptrCast(@alignCast(dst + row.start + y * row.stride));
        for (0..gr.w) |x| out[x] = gr.bits[y * gr.w + x] | 0xff00_0000;
    }
    return bitmap;
}

/// Waits for an IAsyncOperation to finish, up to `deadline_ms`, polling
/// its status every millisecond. Cancels it when time runs out.
fn wait(op: *anyopaque, deadline_ms: u32) Error!void {
    const info = query(op, &IID_IAsyncInfo) orelse return error.ActionFailed;
    defer release(info);
    const status = call(*const fn (This, *i32) callconv(.winapi) HRESULT, info, async_info_status);
    const start = w.GetTickCount();
    while (true) {
        var st: i32 = status_started;
        if (status(info, &st) < 0) return error.ActionFailed;
        if (st == status_completed) return;
        if (st != status_started) return error.ActionFailed;
        if (w.GetTickCount() -% start >= deadline_ms) {
            _ = call(*const fn (This) callconv(.winapi) HRESULT, info, async_info_cancel)(info);
            return error.ActionFailed;
        }
        w.Sleep(1);
    }
}

fn vectorSize(v: *anyopaque) u32 {
    var n: u32 = 0;
    if (call(*const fn (This, *u32) callconv(.winapi) HRESULT, v, vector_size)(v, &n) < 0) return 0;
    return n;
}

fn vectorAt(v: *anyopaque, i: u32) ?*anyopaque {
    var out: ?*anyopaque = null;
    if (call(*const fn (This, u32, *?*anyopaque) callconv(.winapi) HRESULT, v, vector_get_at)(v, i, &out) < 0) return null;
    return out;
}

/// Reads the app's top-level window `hwnd` (screen rectangle `win`, from
/// GetWindowRect) with Windows OCR and appends its words as text nodes.
/// When the window cannot be printed, reads `window` (screen pixels)
/// instead, with `covers` (the screen rectangles of the windows in front of
/// it) blanked first. The caller has joined COM and made the thread
/// per-monitor DPI aware.
pub fn recognize(b: *dom.Builder, window: dom.Rect, hwnd: w.HWND, win: dom.Rect, covers: []const dom.Rect, deadline_ms: u32) Error!void {
    const rt = w.winrt() orelse return error.Unsupported;
    const g = w.gdi() orelse return error.Unsupported;
    try setup(rt);
    var origin = win;
    var gr = try Grab.takeWindow(g, hwnd, win, max_dimension) orelse blk: {
        origin = window;
        var sg = try Grab.take(g, window, max_dimension);
        sg.blank(window.x, window.y, covers);
        break :blk sg;
    };
    defer gr.free();
    const bitmap = try toBitmap(&gr);
    defer {
        close(bitmap);
        release(bitmap);
    }

    const eng = engine.?;
    var op_opt: ?*anyopaque = null;
    if (call(*const fn (This, *anyopaque, *?*anyopaque) callconv(.winapi) HRESULT, eng, ocr_engine_recognize)(eng, bitmap, &op_opt) < 0) return error.ActionFailed;
    const op = op_opt orelse return error.ActionFailed;
    defer release(op);
    try wait(op, deadline_ms);
    const result = getObj(op, async_op_results) orelse return error.ActionFailed;
    defer release(result);
    const lines = getObj(result, result_lines) orelse return error.ActionFailed;
    defer release(lines);

    const a = b.snap.allocator();
    var words: std.ArrayList(ocr.Word) = .empty;
    const n_lines = @min(vectorSize(lines), 2000);
    var li: u32 = 0;
    while (li < n_lines) : (li += 1) {
        const line = vectorAt(lines, li) orelse continue;
        defer release(line);
        const ws = getObj(line, line_words) orelse continue;
        defer release(ws);
        const n_words = @min(vectorSize(ws), 400);
        var wi: u32 = 0;
        while (wi < n_words) : (wi += 1) {
            const word = vectorAt(ws, wi) orelse continue;
            defer release(word);
            var r: RectF = undefined;
            if (call(*const fn (This, *RectF) callconv(.winapi) HRESULT, word, word_rect)(word, &r) < 0) continue;
            var hs: ?w.HSTRING = null;
            if (call(*const fn (This, *?w.HSTRING) callconv(.winapi) HRESULT, word, word_text)(word, &hs) < 0) continue;
            defer _ = rt.WindowsDeleteString(hs);
            var len: u32 = 0;
            const units = rt.WindowsGetStringRawBuffer(hs, &len) orelse continue;
            var buf: [256]u8 = undefined;
            const text = tables.utf16ToUtf8(&buf, units[0..@min(len, 80)]);
            if (text.len == 0) continue;
            // Windows OCR reports no confidence per word.
            try words.append(a, .{ .text = try a.dupe(u8, text), .box = tables.ocrBox(r.x, r.y, r.w, r.h), .line = li });
        }
    }
    _ = try ocr.addWords(b, words.items, .{ .origin_x = origin.x, .origin_y = origin.y });
}

comptime {
    std.debug.assert(@sizeOf(RectF) == 16);
    std.debug.assert(@sizeOf(Plane) == 16);
}
