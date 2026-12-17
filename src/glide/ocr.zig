//! OCR words to Desktop DOM nodes. Pure Zig, no OS calls: each platform's
//! OCR engine (Tesseract, Vision, Windows.Media.Ocr) recognizes words in a
//! window and hands them to `addWords`, which turns them into clickable text
//! nodes. The engine calls a backend's `ocr` hook only for windows that
//! expose almost nothing (see `api.zig`).
//!
//! Rules:
//! - Words below `min_conf` are dropped.
//! - Words are grouped by line, sorted left to right, and a line is split
//!   where the horizontal gap is wider than `gap_factor` times the line
//!   height, so two toolbar buttons on one baseline become two nodes.
//! - A segment whose centre lies inside a named control or text node with
//!   the same text (or whose label holds it as whole words) is skipped: the
//!   OS tree already has it. Containers named after their content (windows,
//!   documents, lists) do not count.
//! - Each segment becomes a node with role `text`, source `ocr`,
//!   `actions.press`, handle 0 and the window node as parent.

const std = @import("std");
const dom = @import("dom.zig");

/// One recognized word. `box` is in screen pixels (or relative to `origin`).
pub const Word = struct {
    text: []const u8,
    box: dom.Rect,
    /// 0..1.
    conf: f32 = 1,
    /// Words with the same line id sit on one text line.
    line: u32 = 0,
};

pub const Options = struct {
    min_conf: f32 = 0.6,
    /// A gap wider than this times the line height starts a new segment.
    gap_factor: f32 = 0.9,
    /// Added to every box (the capture origin when the engine reports
    /// window-relative boxes).
    origin_x: i32 = 0,
    origin_y: i32 = 0,
    /// At most this many words are read.
    max_words: usize = 4000,
};

/// Appends one text node per segment to `b` and returns how many it added.
/// Stops quietly when the node budget is full.
pub fn addWords(b: *dom.Builder, words: []const Word, opts: Options) error{OutOfMemory}!usize {
    const a = b.snap.allocator();
    const n = @min(words.len, opts.max_words);
    // Indices of the words kept, sorted by line, then left edge.
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(a);
    for (words[0..n], 0..) |w, i| {
        if (!(w.conf >= opts.min_conf) or w.box.isEmpty()) continue;
        if (std.mem.trim(u8, w.text, " \t\r\n").len == 0) continue;
        try order.append(a, @intCast(i));
    }
    std.mem.sort(u32, order.items, words, lessThan);

    const os_count = b.snap.nodes.items.len;
    const parent = windowIndex(b.snap);
    const depth: u8 = if (parent) |p| b.snap.nodes.items[p].depth +| 1 else 0;

    var added: usize = 0;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var i: usize = 0;
    while (i < order.items.len) {
        // One line: the run of words with the same line id.
        var end = i + 1;
        while (end < order.items.len and words[order.items[end]].line == words[order.items[i]].line) end += 1;
        var height: i32 = 0;
        for (order.items[i..end]) |k| height = @max(height, words[k].box.h);
        const max_gap: i64 = @intFromFloat(@as(f32, @floatFromInt(height)) * opts.gap_factor);
        var seg_start = i;
        var j = i + 1;
        while (j <= end) : (j += 1) {
            const split = j == end or blk: {
                const prev = words[order.items[j - 1]].box;
                const cur = words[order.items[j]].box;
                break :blk @as(i64, cur.x) - (@as(i64, prev.x) + prev.w) > max_gap;
            };
            if (!split) continue;
            const seg = order.items[seg_start..j];
            seg_start = j;
            text.clearRetainingCapacity();
            var box: ?dom.Rect = null;
            for (seg) |k| {
                const w = words[k];
                if (text.items.len > 0) try text.append(a, ' ');
                try text.appendSlice(a, std.mem.trim(u8, w.text, " \t\r\n"));
                const r: dom.Rect = .{ .x = w.box.x +| opts.origin_x, .y = w.box.y +| opts.origin_y, .w = w.box.w, .h = w.box.h };
                box = if (box) |u| unite(u, r) else r;
            }
            const r = box orelse continue;
            if (duplicate(b.snap, os_count, text.items, r)) continue;
            _ = b.add(.{
                .role = .text,
                .name = text.items,
                .bounds = r,
                .actions = .{ .press = true },
                .parent = parent,
                .depth = depth,
                .source = .ocr,
            }) catch |e| switch (e) {
                error.Full => return added,
                error.OutOfMemory => return error.OutOfMemory,
            };
            added += 1;
        }
        i = end;
    }
    return added;
}

fn lessThan(words: []const Word, l: u32, r: u32) bool {
    const a = words[l];
    const b = words[r];
    if (a.line != b.line) return a.line < b.line;
    return a.box.x < b.box.x;
}

/// The first window or dialog node, which OCR nodes hang under.
fn windowIndex(s: *const dom.Snapshot) ?u32 {
    for (s.nodes.items, 0..) |*n, i| if (n.role == .window or n.role == .dialog) return @intCast(i);
    return null;
}

fn unite(a: dom.Rect, b: dom.Rect) dom.Rect {
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    const x1 = @max(@as(i64, a.x) + a.w, @as(i64, b.x) + b.w);
    const y1 = @max(@as(i64, a.y) + a.h, @as(i64, b.y) + b.h);
    return .{ .x = x0, .y = y0, .w = @intCast(std.math.clamp(x1 - x0, 0, std.math.maxInt(i32))), .h = @intCast(std.math.clamp(y1 - y0, 0, std.math.maxInt(i32))) };
}

/// True when a named node (from the OS, the first `os_count`, or an OCR
/// segment added before) already shows this text at this place. Only a
/// control or text node counts, not a container named after its content (a
/// window, a document titled "Design File - Figma", a list), and only
/// with bounds that hold the segment's centre. The node's label must equal
/// the text or hold it as a run of whole words, so "file" is not inside
/// "Profile".
fn duplicate(s: *const dom.Snapshot, os_count: usize, text: []const u8, r: dom.Rect) bool {
    var want_buf: [128]u8 = undefined;
    const want = normalize(text, &want_buf);
    if (want.len == 0) return true;
    var want_words_buf: [130]u8 = undefined;
    const want_words = spaced(text, &want_words_buf);
    const cx = r.centerX();
    const cy = r.centerY();
    for (s.nodes.items, 0..) |*n, i| {
        const lbl = n.label();
        if (lbl.len == 0 or !n.bounds.contains(cx, cy)) continue;
        var have_buf: [128]u8 = undefined;
        const have = normalize(lbl, &have_buf);
        if (have.len == 0) continue;
        if (i >= os_count) {
            // An earlier OCR segment: only an exact repeat at the same place.
            if (std.mem.eql(u8, have, want)) return true;
            continue;
        }
        if (container(n.role)) continue;
        if (std.mem.eql(u8, have, want)) return true;
        var have_words_buf: [130]u8 = undefined;
        if (want_words.len > 2 and std.mem.indexOf(u8, spaced(lbl, &have_words_buf), want_words) != null) return true;
    }
    return false;
}

/// Roles whose name describes what they hold rather than text drawn on
/// them, so OCR text inside one is not the same text.
fn container(r: dom.Role) bool {
    if (r.isTitled() or r.isLayout()) return true;
    return switch (r) {
        .list, .table, .tree, .tablist, .toolbar, .menubar, .menu, .scrollbar => true,
        else => false,
    };
}

/// One character of `s` from byte `i.*`: its bytes, and whether it only
/// separates words (ASCII punctuation and spaces, and Unicode punctuation,
/// symbols and spaces such as "\u{2026}", dashes and curly quotes). Bytes that
/// are not valid UTF-8 count as letters, one at a time.
const Unit = struct { bytes: []const u8, sep: bool };

fn nextUnit(s: []const u8, i: *usize) Unit {
    const ch = s[i.*];
    if (ch < 0x80) {
        i.* += 1;
        return .{ .bytes = s[i.* - 1 .. i.*], .sep = !std.ascii.isAlphanumeric(ch) };
    }
    const len = std.unicode.utf8ByteSequenceLength(ch) catch 1;
    if (len == 1 or i.* + len > s.len) {
        i.* += 1;
        return .{ .bytes = s[i.* - 1 .. i.*], .sep = false };
    }
    const bytes = s[i.*..][0..len];
    const cp = std.unicode.utf8Decode(bytes) catch {
        i.* += 1;
        return .{ .bytes = s[i.* - 1 .. i.*], .sep = false };
    };
    i.* += len;
    const sep = switch (cp) {
        // Latin-1 spaces, punctuation and signs (not its letters), × and ÷.
        0xA0...0xBF, 0xD7, 0xF7 => true,
        // General punctuation, arrows, technical symbols (⌘ ⇧ ⌥), shapes.
        0x2000...0x206F, 0x2190...0x23FF, 0x25A0...0x27BF => true,
        // CJK symbols and punctuation, full-width forms' punctuation.
        0x3000...0x303F, 0xFF01...0xFF0F => true,
        else => false,
    };
    return .{ .bytes = bytes, .sep = sep };
}

/// The words of `s` (see `nextUnit`), ASCII lowercased, as " w1 w2 ... "
/// with a space before and after each word, so a substring search matches
/// whole words only. A word cut by the end of `buf` is dropped.
fn spaced(s: []const u8, buf: []u8) []const u8 {
    std.debug.assert(buf.len >= 2);
    var n: usize = 1;
    buf[0] = ' ';
    var i: usize = 0;
    while (i < s.len) {
        const u = nextUnit(s, &i);
        if (u.sep) {
            if (buf[n - 1] == ' ') continue;
            if (n == buf.len) break;
            buf[n] = ' ';
            n += 1;
            continue;
        }
        if (n + u.bytes.len >= buf.len) {
            // No room for this character and the closing space.
            while (n > 1 and buf[n - 1] != ' ') n -= 1;
            return buf[0..n];
        }
        for (u.bytes) |b| {
            buf[n] = std.ascii.toLower(b);
            n += 1;
        }
    }
    if (buf[n - 1] != ' ') {
        if (n == buf.len) {
            while (n > 1 and buf[n - 1] != ' ') n -= 1;
        } else {
            buf[n] = ' ';
            n += 1;
        }
    }
    return buf[0..n];
}

/// The letters and digits of `s` only (see `nextUnit`), ASCII lowercased,
/// so "Save\u{2026}" and "save" match.
fn normalize(s: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const u = nextUnit(s, &i);
        if (u.sep) continue;
        if (n + u.bytes.len > buf.len) break;
        for (u.bytes) |b| {
            buf[n] = std.ascii.toLower(b);
            n += 1;
        }
    }
    return buf[0..n];
}

const testing = std.testing;

fn testSnap(s: *dom.Snapshot, os: []const dom.Node) !dom.Builder {
    var b: dom.Builder = .{ .snap = s, .max_nodes = 100 };
    for (os) |n| _ = try b.add(n);
    return b;
}

test "words become segments: low confidence dropped, wide gaps split" {
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var b = try testSnap(&s, &.{.{ .role = .window, .name = "Paint", .bounds = .{ .w = 800, .h = 600 } }});
    const words = [_]Word{
        // Out of order on purpose: sorted by line, then x.
        .{ .text = "File", .box = .{ .x = 60, .y = 10, .w = 30, .h = 14 }, .line = 1 },
        .{ .text = "Save", .box = .{ .x = 10, .y = 10, .w = 30, .h = 14 }, .line = 1 },
        // 4 px gap from "File": same segment.
        .{ .text = "As", .box = .{ .x = 94, .y = 10, .w = 16, .h = 14 }, .line = 1 },
        // 200 px gap: a second button on the same baseline.
        .{ .text = "Export", .box = .{ .x = 310, .y = 10, .w = 50, .h = 14 }, .line = 1 },
        .{ .text = "noise", .box = .{ .x = 10, .y = 40, .w = 30, .h = 14 }, .conf = 0.3, .line = 2 },
        .{ .text = "Hello world", .box = .{ .x = 10, .y = 70, .w = 90, .h = 16 }, .line = 3 },
        .{ .text = "  ", .box = .{ .x = 10, .y = 90, .w = 9, .h = 9 }, .line = 4 },
    };
    // "Save" and "File" are 20 px apart (> 0.9 * 14): two segments.
    const added = try addWords(&b, &words, .{});
    try testing.expectEqual(@as(usize, 4), added);
    const n = s.nodes.items;
    try testing.expectEqualStrings("Save", n[1].name);
    try testing.expectEqualStrings("File As", n[2].name);
    try testing.expectEqual(@as(i32, 60), n[2].bounds.x);
    try testing.expectEqual(@as(i32, 50), n[2].bounds.w);
    try testing.expectEqualStrings("Export", n[3].name);
    try testing.expectEqualStrings("Hello world", n[4].name);
    for (n[1..]) |x| {
        try testing.expectEqual(dom.Node.Source.ocr, x.source);
        try testing.expectEqual(dom.Role.text, x.role);
        try testing.expect(x.actions.press);
        try testing.expectEqual(@as(usize, 0), x.handle);
        try testing.expectEqual(@as(?u32, 0), x.parent);
        try testing.expectEqual(@as(u8, 1), x.depth);
    }
}

test "segments the OS tree already has are skipped" {
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var b = try testSnap(&s, &.{
        .{ .role = .window, .name = "Save", .bounds = .{ .w = 800, .h = 600 } },
        .{ .role = .button, .name = "Save…", .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 0, .w = 100, .h = 40 } },
        .{ .role = .button, .name = "Open recent file", .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 100, .w = 200, .h = 40 } },
    });
    const words = [_]Word{
        .{ .text = "save", .box = .{ .x = 10, .y = 10, .w = 30, .h = 14 }, .line = 1 },
        // The window is named "Save" too, but windows do not count.
        .{ .text = "recent", .box = .{ .x = 50, .y = 110, .w = 40, .h = 14 }, .line = 2 },
        // Same text elsewhere on screen: not a duplicate.
        .{ .text = "Save", .box = .{ .x = 400, .y = 400, .w = 30, .h = 14 }, .line = 3 },
        // Repeated by the engine on the same spot.
        .{ .text = "Save", .box = .{ .x = 400, .y = 400, .w = 30, .h = 14 }, .line = 4 },
    };
    try testing.expectEqual(@as(usize, 1), try addWords(&b, &words, .{ .origin_x = 0 }));
    try testing.expectEqual(@as(i32, 400), s.nodes.items[3].bounds.x);
}

test "origin offset and a full budget" {
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 1 };
    const words = [_]Word{
        .{ .text = "A", .box = .{ .x = 1, .y = 2, .w = 10, .h = 10 }, .line = 1 },
        .{ .text = "B", .box = .{ .x = 1, .y = 30, .w = 10, .h = 10 }, .line = 2 },
    };
    try testing.expectEqual(@as(usize, 1), try addWords(&b, &words, .{ .origin_x = 100, .origin_y = 200 }));
    try testing.expectEqual(@as(i32, 101), s.nodes.items[0].bounds.x);
    try testing.expectEqual(@as(i32, 202), s.nodes.items[0].bounds.y);
    try testing.expectEqual(@as(?u32, null), s.nodes.items[0].parent);
}

test "a container's name does not hide text inside it, and only whole words match" {
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var b = try testSnap(&s, &.{
        .{ .role = .window, .name = "Figma", .bounds = .{ .w = 800, .h = 600 } },
        .{ .role = .document, .name = "Design File - Figma", .parent = 0, .depth = 1, .bounds = .{ .w = 800, .h = 600 } },
        .{ .role = .button, .name = "Profile", .parent = 1, .depth = 2, .bounds = .{ .x = 700, .y = 0, .w = 100, .h = 40 } },
        .{ .role = .button, .name = "Save As\u{2026}", .parent = 1, .depth = 2, .bounds = .{ .x = 0, .y = 500, .w = 100, .h = 40 } },
        // No bounds: it holds nothing on screen.
        .{ .role = .button, .name = "Share", .parent = 1, .depth = 2 },
    });
    const words = [_]Word{
        .{ .text = "File", .box = .{ .x = 10, .y = 10, .w = 30, .h = 14 }, .line = 1 },
        .{ .text = "file", .box = .{ .x = 710, .y = 10, .w = 30, .h = 14 }, .line = 2 },
        .{ .text = "Save", .box = .{ .x = 10, .y = 510, .w = 30, .h = 14 }, .line = 3 },
        .{ .text = "As", .box = .{ .x = 44, .y = 510, .w = 16, .h = 14 }, .line = 3 },
        .{ .text = "Share", .box = .{ .x = 300, .y = 300, .w = 40, .h = 14 }, .line = 4 },
    };
    try testing.expectEqual(@as(usize, 3), try addWords(&b, &words, .{}));
    try testing.expectEqualStrings("File", s.nodes.items[5].name);
    try testing.expectEqualStrings("file", s.nodes.items[6].name);
    try testing.expectEqualStrings("Share", s.nodes.items[7].name);
    var buf: [12]u8 = undefined;
    try testing.expectEqualStrings(" save as ", spaced("Save As\u{2026}", &buf));
    try testing.expectEqualStrings(" open ", spaced("Open recent", &buf));
    try testing.expectEqualStrings(" caf\u{e9} ", spaced("Caf\u{e9}!", &buf));
    try testing.expectEqualStrings("save", normalize("Save\u{2026}", &buf));
}
