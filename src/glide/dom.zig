//! The Desktop DOM: what the model reads instead of a screenshot.
//!
//! A platform backend walks its accessibility tree and adds one `Node` per
//! useful element through `Builder`. `Snapshot.finish` then masks password
//! values, prunes empty layout nodes and gives each kept node a stable id
//! (`e12`) that survives later snapshots while the element keeps its role,
//! name and place in the tree. `render` writes the compact text form:
//!
//! ```text
//! APP: Safari — "Invoice Q4" [1440x900]
//! [e1] button "Share" @1280,44 [press]
//! [e2] textbox "Page title" ="Invoice Q4" @320,180 [set,focus] focused
//! ```
//!
//! After the first snapshot, `writeDiff` sends only `+` added, `-` removed and
//! `~` changed lines, which keeps a step at tens of tokens.

const std = @import("std");
const safety = @import("safety.zig");

pub const Role = enum(u8) {
    other,
    window,
    dialog,
    button,
    link,
    textbox,
    text,
    heading,
    checkbox,
    radio,
    switch_,
    combobox,
    list,
    listitem,
    menu,
    menubar,
    menuitem,
    tab,
    tablist,
    table,
    row,
    cell,
    tree,
    treeitem,
    slider,
    spinbutton,
    scrollbar,
    toolbar,
    group,
    image,
    progressbar,
    document,
    webarea,

    /// The short name shown to the model.
    pub fn label(r: Role) []const u8 {
        return switch (r) {
            .switch_ => "switch",
            else => @tagName(r),
        };
    }

    /// Containers that only lay things out. Without a name, value or action
    /// they are dropped and their children move up a level.
    pub fn isLayout(r: Role) bool {
        return r == .group or r == .other;
    }

    /// Containers named after their changing content (a window or page
    /// title). Their name is left out of their descendants' ids.
    pub fn isTitled(r: Role) bool {
        return switch (r) {
            .window, .dialog, .document, .webarea => true,
            else => false,
        };
    }
};

/// What a backend can do to a node without moving the user's pointer.
pub const Actions = packed struct(u8) {
    press: bool = false,
    set_value: bool = false,
    focus: bool = false,
    toggle: bool = false,
    select: bool = false,
    expand: bool = false,
    scroll: bool = false,
    menu: bool = false,

    pub fn any(a: Actions) bool {
        return @as(u8, @bitCast(a)) != 0;
    }
};

pub const States = packed struct(u8) {
    focused: bool = false,
    disabled: bool = false,
    checked: bool = false,
    selected: bool = false,
    expanded: bool = false,
    editable: bool = false,
    offscreen: bool = false,
    password: bool = false,
};

pub const Rect = struct {
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,

    // Bounds come from other processes and can be garbage, so the arithmetic
    // is done in i64 and never overflows.
    pub fn centerX(r: Rect) i32 {
        return mid(r.x, r.w);
    }
    pub fn centerY(r: Rect) i32 {
        return mid(r.y, r.h);
    }
    fn mid(start: i32, len: i32) i32 {
        return @intCast(std.math.clamp(@as(i64, start) + @divTrunc(len, 2), std.math.minInt(i32), std.math.maxInt(i32)));
    }
    pub fn isEmpty(r: Rect) bool {
        return r.w <= 0 or r.h <= 0;
    }
    pub fn contains(r: Rect, x: i32, y: i32) bool {
        return !r.isEmpty() and x >= r.x and y >= r.y and @as(i64, x) - r.x < r.w and @as(i64, y) - r.y < r.h;
    }
};

/// One element. Strings are owned by the snapshot's arena.
pub const Node = struct {
    /// Stable id shown as `e<id>`. Assigned by `Snapshot.finish`; 0 until
    /// then, and 0 afterwards for nodes that pruning dropped.
    id: u32 = 0,
    /// Index of the parent node in `Snapshot.nodes`, or null for a root.
    /// After `finish`, the nearest kept ancestor.
    parent: ?u32 = null,
    /// Tree depth; after `finish`, the number of kept ancestors.
    depth: u8 = 0,
    role: Role = .other,
    /// The platform's own role name, kept when `role` is `.other`.
    raw_role: []const u8 = "",
    name: []const u8 = "",
    value: []const u8 = "",
    /// Extra description or help text, rendered only when `name` is empty.
    description: []const u8 = "",
    bounds: Rect = .{},
    actions: Actions = .{},
    states: States = .{},
    /// Opaque platform handle (a retained AXUIElementRef, IUIAutomationElement*,
    /// AtspiAccessible*). The backend releases it in `releaseHandle`.
    handle: usize = 0,
    /// Identity used to carry `id` over to the next snapshot: a hash of the
    /// role, label, kept ancestors (their roles and labels, without the
    /// titles of windows and documents) and rank among same-labelled siblings.
    /// Set by `finish`; backends leave it 0.
    key: u64 = 0,
    /// Where the node came from: the OS accessibility tree, a web page's DOM
    /// (CDP) or OCR of the window's pixels. OCR nodes render with an ` ocr`
    /// marker and are acted on through a synthetic click at their center.
    /// Part of the digest, not of the id key.
    source: Source = .os,

    pub const Source = enum(u2) { os, web, ocr };

    /// The text shown in quotes: the name, or the description when unnamed.
    pub fn label(n: *const Node) []const u8 {
        return if (n.name.len > 0) n.name else n.description;
    }

    /// True for nodes that survived pruning.
    pub fn kept(n: *const Node) bool {
        return n.id != 0;
    }
};

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    app: []const u8 = "",
    window: []const u8 = "",
    pid: i64 = 0,
    screen: Rect = .{},
    /// Device pixels per logical pixel of the app's toolkit (GDK_SCALE on
    /// X11). Bounds are already in device pixels; 1 on most screens.
    scale: u8 = 1,
    backend: []const u8 = "",
    /// True when the focused app is on the sensitive list and its content was
    /// masked before anything left the engine (see `safety.zig`).
    masked: bool = false,
    /// Read by app name (`snapshot` with `app`) rather than as the focused
    /// app, so its window may be behind another one.
    by_name: bool = false,
    /// The id the next new element gets. Carried from snapshot to snapshot so
    /// an id is never reused for a different element.
    next_id: u32 = 1,
    /// False when the walk stopped early (a wall-clock deadline, a hung app or
    /// the node budget), so elements may be missing and no match in it can be
    /// called unique. Backends clear it; the engine clears it on a full budget.
    complete: bool = true,
    /// The node budget ran out (set by the engine).
    truncated: bool = false,

    pub fn init(gpa: std.mem.Allocator) Snapshot {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(s: *Snapshot) void {
        s.arena.deinit();
        s.* = undefined;
    }

    pub fn allocator(s: *Snapshot) std.mem.Allocator {
        return s.arena.allocator();
    }

    /// Finds a kept node by its stable id.
    pub fn byId(s: *const Snapshot, id: u32) ?*const Node {
        if (id == 0) return null;
        for (s.nodes.items) |*n| if (n.id == id) return n;
        return null;
    }

    /// Number of nodes that survived pruning.
    pub fn keptCount(s: *const Snapshot) usize {
        var n: usize = 0;
        for (s.nodes.items) |*nd| n += @intFromBool(nd.kept());
        return n;
    }

    /// A hash of everything the compact text shows (header and every kept
    /// node's line). Equal digests mean the model would see the same text
    /// and the same ids, so the engine's revision need not move.
    pub fn digest(s: *const Snapshot) u64 {
        return s.digestWith(false);
    }

    /// `digest`, leaving out OCR nodes when `skip_ocr` is set, so a read
    /// without OCR compares equal to the same window read with it (the
    /// settle wait polls without OCR).
    pub fn digestWith(s: *const Snapshot, skip_ocr: bool) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(s.app);
        h.update(&.{0});
        h.update(s.window);
        h.update(std.mem.asBytes(&[_]i64{ s.pid, s.screen.w, s.screen.h, @intFromBool(s.masked), @intFromBool(s.complete) }));
        for (s.nodes.items) |*n| {
            if (!n.kept()) continue;
            if (skip_ocr and n.source == .ocr) continue;
            h.update(std.mem.asBytes(&[_]i64{ n.id, n.depth, @backingInt(n.role), n.bounds.centerX(), n.bounds.centerY(), @intFromBool(n.bounds.isEmpty()), @as(u8, @bitCast(n.actions)), @as(u8, @bitCast(n.states)), @backingInt(n.source) }));
            for ([_][]const u8{ n.raw_role, n.label(), if (showValue(n)) n.value else "" }) |t| {
                h.update(t);
                h.update(&.{0});
            }
        }
        return h.final();
    }

    /// Makes a freshly captured snapshot ready to show: cleans the app and
    /// window strings, blanks password values, prunes, and assigns stable ids,
    /// reusing those of `prev` for the same elements. `scratch` holds
    /// temporary tables only.
    pub fn finish(s: *Snapshot, scratch: std.mem.Allocator, prev: ?*const Snapshot) error{OutOfMemory}!void {
        const a = s.allocator();
        s.app = try cleanText(a, s.app, 120);
        s.window = try cleanText(a, s.window, 200);
        safety.maskPasswords(s);
        try s.prune(scratch);
        try s.assignIds(scratch, prev);
    }

    /// Keeps nodes with an action, a label, a value or a kept descendant, and
    /// drops unnamed layout groups even when they have kept descendants (their
    /// children move up). Kept nodes get `id = 1` as a mark; `parent` and
    /// `depth` are rewritten to the nearest kept ancestor. Two linear passes.
    fn prune(s: *Snapshot, scratch: std.mem.Allocator) error{OutOfMemory}!void {
        const nodes = s.nodes.items;
        const below = try scratch.alloc(bool, nodes.len);
        defer scratch.free(below);
        @memset(below, false);
        var i = nodes.len;
        while (i > 0) {
            i -= 1;
            const n = &nodes[i];
            // Backends add parents first; anything else is treated as a root.
            if (n.parent) |p| if (p >= i) {
                n.parent = null;
            };
            const own = n.actions.any() or n.name.len > 0 or n.value.len > 0 or n.description.len > 0;
            const keep = own or (below[i] and !n.role.isLayout());
            n.id = @intFromBool(keep);
            if (n.parent) |p| {
                if (keep or below[i]) below[p] = true;
            }
        }
        for (nodes) |*n| {
            if (n.parent) |p| n.parent = if (nodes[p].id != 0) p else nodes[p].parent;
            n.depth = if (n.parent) |p| nodes[p].depth +| 1 else 0;
        }
    }

    fn assignIds(s: *Snapshot, scratch: std.mem.Allocator, prev: ?*const Snapshot) error{OutOfMemory}!void {
        var old: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        defer old.deinit(scratch);
        var next: u32 = s.next_id;
        if (prev) |p| {
            next = @max(next, p.next_id);
            try old.ensureTotalCapacity(scratch, @intCast(p.nodes.items.len));
            for (p.nodes.items) |*n| if (n.kept()) old.putAssumeCapacity(n.key, n.id);
        }
        const nodes = s.nodes.items;
        // `paths[i]` is what node i contributes to its children's keys: its
        // own key, except for titled containers, whose title changes often
        // (a browser window) and must not renumber everything inside.
        const paths = try scratch.alloc(u64, nodes.len);
        defer scratch.free(paths);
        var ranks: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        defer ranks.deinit(scratch);
        try ranks.ensureTotalCapacity(scratch, @intCast(2 * nodes.len));
        for (nodes, 0..) |*n, i| {
            if (!n.kept()) continue;
            const parent_path: u64 = if (n.parent) |p| paths[p] else 0x676c696465;
            n.key = rankedKey(&ranks, parent_path, n, true);
            paths[i] = if (n.role.isTitled()) rankedKey(&ranks, parent_path, n, false) else n.key;
            if (old.fetchRemove(n.key)) |kv| {
                n.id = kv.value;
            } else {
                n.id = next;
                next += 1;
            }
        }
        s.next_id = next;
    }

    /// Hash of the parent's path, the role, the label (when `labelled`) and
    /// the node's rank among earlier siblings with the same hash.
    fn rankedKey(ranks: *std.AutoHashMapUnmanaged(u64, u32), parent_path: u64, n: *const Node, labelled: bool) u64 {
        var h = std.hash.Wyhash.init(parent_path);
        h.update(&.{ @backingInt(n.role), @intFromBool(labelled) });
        if (n.role == .other) h.update(n.raw_role);
        if (labelled) h.update(n.label());
        const base = h.final();
        const gop = ranks.getOrPutAssumeCapacity(base);
        const r: u32 = if (gop.found_existing) gop.value_ptr.* + 1 else 0;
        gop.value_ptr.* = r;
        return std.hash.Wyhash.hash(base, std.mem.asBytes(&r));
    }
};

/// Used by backends while they walk a tree. Copies strings into the arena,
/// trims whitespace, caps lengths, repairs invalid UTF-8 and enforces the
/// node budget.
pub const Builder = struct {
    snap: *Snapshot,
    max_nodes: usize,
    max_text: usize = 120,

    pub const AddError = error{ OutOfMemory, Full };

    /// Adds a node and returns its index. Returns `error.Full` once the budget
    /// is used, so a walker can stop early.
    pub fn add(b: *Builder, node: Node) AddError!u32 {
        if (b.snap.nodes.items.len >= b.max_nodes) return error.Full;
        var n = node;
        const a = b.snap.allocator();
        n.raw_role = try cleanText(a, node.raw_role, 40);
        n.name = try cleanText(a, node.name, b.max_text);
        n.value = try cleanText(a, node.value, b.max_text);
        n.description = try cleanText(a, node.description, b.max_text);
        n.id = 0;
        n.key = 0;
        try b.snap.nodes.append(a, n);
        return @intCast(b.snap.nodes.items.len - 1);
    }

    pub fn full(b: *const Builder) bool {
        return b.snap.nodes.items.len >= b.max_nodes;
    }
};

/// Copies `s` into `a` trimmed, cut to `cap` bytes and with invalid UTF-8
/// replaced by U+FFFD, so everything after capture is valid UTF-8.
pub fn cleanText(a: std.mem.Allocator, s: []const u8, cap: usize) error{OutOfMemory}![]const u8 {
    const t = truncateUtf8(std.mem.trim(u8, s, " \t\r\n"), cap);
    if (std.unicode.utf8ValidateSlice(t)) return a.dupe(u8, t);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < t.len) {
        const len = std.unicode.utf8ByteSequenceLength(t[i]) catch 0;
        if (len > 0 and i + len <= t.len and std.unicode.utf8ValidateSlice(t[i..][0..len])) {
            try out.appendSlice(a, t[i..][0..len]);
            i += len;
        } else {
            try out.appendSlice(a, "\u{FFFD}");
            i += 1;
        }
    }
    return out.items;
}

/// Cuts `s` to at most `cap` bytes without splitting a UTF-8 sequence.
pub fn truncateUtf8(s: []const u8, cap: usize) []const u8 {
    if (s.len <= cap) return s;
    var end = cap;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

const Writer = std.Io.Writer;

/// `APP: <app> — "<window>" [<w>x<h>]`, without a newline.
pub fn writeHeader(w: *Writer, s: *const Snapshot) Writer.Error!void {
    try w.writeAll("APP: ");
    try safety.writeUntrusted(w, if (s.app.len > 0) s.app else "unknown");
    if (s.window.len > 0) {
        try w.writeAll(" — \"");
        try safety.writeUntrusted(w, s.window);
        try w.writeByte('"');
    }
    if (!s.screen.isEmpty()) try w.print(" [{d}x{d}]", .{ s.screen.w, s.screen.h });
}

const action_names = [_][]const u8{ "press", "set", "focus", "toggle", "select", "expand", "scroll", "menu" };
const state_names = [_][]const u8{ "focused", "disabled", "checked", "selected", "expanded", "editable", "offscreen" };

/// One node in the compact form, without indentation or a newline:
/// `[e<id>] <role> "<name>" ="<value>" @<cx>,<cy> [<actions>] <states>`.
pub fn writeLine(w: *Writer, n: *const Node) Writer.Error!void {
    try w.print("[e{d}] ", .{n.id});
    try writeRole(w, n);
    const lbl = n.label();
    if (lbl.len > 0) {
        try w.writeAll(" \"");
        try safety.writeUntrusted(w, lbl);
        try w.writeByte('"');
    }
    if (showValue(n)) {
        try w.writeAll(" =\"");
        try safety.writeUntrusted(w, n.value);
        try w.writeByte('"');
    }
    if (!n.bounds.isEmpty()) try w.print(" @{d},{d}", .{ n.bounds.centerX(), n.bounds.centerY() });
    if (n.actions.any()) {
        try w.writeAll(" [");
        const bits: u8 = @bitCast(n.actions);
        var first = true;
        for (action_names, 0..) |name, i| if (bits & (@as(u8, 1) << @intCast(i)) != 0) {
            if (!first) try w.writeByte(',');
            try w.writeAll(name);
            first = false;
        };
        try w.writeByte(']');
    }
    const states: u8 = @bitCast(n.states);
    for (state_names, 0..) |name, i| if (states & (@as(u8, 1) << @intCast(i)) != 0) {
        try w.writeByte(' ');
        try w.writeAll(name);
    };
    if (n.source == .ocr) try w.writeAll(" ocr");
}

fn showValue(n: *const Node) bool {
    return n.value.len > 0 and !std.mem.eql(u8, n.value, n.name);
}

/// The role word; for `.other`, the platform's role reduced to `[a-z0-9_-]`.
fn writeRole(w: *Writer, n: *const Node) Writer.Error!void {
    if (n.role != .other or n.raw_role.len == 0) return w.writeAll(n.role.label());
    for (n.raw_role[0..@min(n.raw_role.len, 24)]) |c| {
        const ok = std.ascii.isAlphanumeric(c) or c == '-' or c == '_';
        try w.writeByte(if (ok) std.ascii.toLower(c) else '_');
    }
}

/// Writes the header and one line per kept node, indented two spaces per
/// kept ancestor. With `filter`, only nodes whose entry is true are written.
/// Returns the number of node lines.
pub fn render(w: *Writer, s: *const Snapshot, filter: ?[]const bool) Writer.Error!usize {
    try writeHeader(w, s);
    if (s.masked) {
        try w.writeAll("\nMASKED: sensitive app");
        return 0;
    }
    var lines: usize = 0;
    for (s.nodes.items, 0..) |*n, i| {
        if (!n.kept()) continue;
        if (filter) |f| if (!f[i]) continue;
        try w.writeByte('\n');
        try w.splatByteAll(' ', @as(usize, n.depth) * 2);
        try writeLine(w, n);
        lines += 1;
    }
    return lines;
}

/// Marks the kept nodes whose name, value, description or role contains every
/// word of `query` (case-insensitive), plus their ancestors, so the filtered
/// text still shows where each match sits.
pub fn queryFilter(gpa: std.mem.Allocator, s: *const Snapshot, query: []const u8) error{OutOfMemory}![]bool {
    const nodes = s.nodes.items;
    const keep = try gpa.alloc(bool, nodes.len);
    @memset(keep, false);
    for (nodes, 0..) |*n, i| {
        if (!n.kept() or keep[i]) continue;
        var words = std.mem.tokenizeAny(u8, query, " \t\r\n");
        const hit = while (words.next()) |word| {
            if (!safety.containsIgnoreCase(n.name, word) and !safety.containsIgnoreCase(n.value, word) and
                !safety.containsIgnoreCase(n.description, word) and !safety.containsIgnoreCase(n.role.label(), word) and
                !(n.role == .other and safety.containsIgnoreCase(n.raw_role, word))) break false;
        } else true;
        if (!hit) continue;
        var at: ?u32 = @intCast(i);
        while (at) |j| : (at = nodes[j].parent) {
            if (keep[j] and j != i) break;
            keep[j] = true;
        }
    }
    return keep;
}

pub const DiffCounts = struct { added: usize = 0, removed: usize = 0, changed: usize = 0 };

/// Writes `DIFF since previous: +A -R ~C` and then one line per change:
/// `-[e3] button "Cancel"` for removed nodes (old role and label), then `+`
/// and `~` lines with the full new line, in document order. Linear time.
pub fn writeDiff(w: *Writer, scratch: std.mem.Allocator, prev: *const Snapshot, cur: *const Snapshot) (Writer.Error || error{OutOfMemory})!DiffCounts {
    var old: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    defer old.deinit(scratch);
    try old.ensureTotalCapacity(scratch, @intCast(prev.nodes.items.len));
    for (prev.nodes.items, 0..) |*n, i| if (n.kept()) old.putAssumeCapacity(n.id, @intCast(i));

    const status = try scratch.alloc(u8, cur.nodes.items.len);
    defer scratch.free(status);
    var c: DiffCounts = .{};
    for (cur.nodes.items, 0..) |*n, i| {
        status[i] = ' ';
        if (!n.kept()) continue;
        if (old.fetchRemove(n.id)) |kv| {
            if (!sameLine(&prev.nodes.items[kv.value], n)) {
                status[i] = '~';
                c.changed += 1;
            }
        } else {
            status[i] = '+';
            c.added += 1;
        }
    }
    c.removed = old.count();

    try w.print("DIFF since previous: +{d} -{d} ~{d}", .{ c.added, c.removed, c.changed });
    if (c.removed > 0) for (prev.nodes.items) |*n| {
        if (!n.kept() or !old.contains(n.id)) continue;
        try w.print("\n-[e{d}] ", .{n.id});
        try writeRole(w, n);
        if (n.label().len > 0) {
            try w.writeAll(" \"");
            try safety.writeUntrusted(w, n.label());
            try w.writeByte('"');
        }
    };
    for (cur.nodes.items, 0..) |*n, i| {
        if (status[i] == ' ') continue;
        try w.writeByte('\n');
        try w.writeByte(status[i]);
        try writeLine(w, n);
    }
    return c;
}

/// True when two nodes with the same id would render the same line.
fn sameLine(a: *const Node, b: *const Node) bool {
    const shown = ~@as(u8, @bitCast(States{ .password = true }));
    return a.role == b.role and
        (a.role != .other or std.mem.eql(u8, a.raw_role, b.raw_role)) and
        std.mem.eql(u8, a.label(), b.label()) and
        showValue(a) == showValue(b) and (!showValue(a) or std.mem.eql(u8, a.value, b.value)) and
        a.bounds.isEmpty() == b.bounds.isEmpty() and
        (a.bounds.isEmpty() or (a.bounds.centerX() == b.bounds.centerX() and a.bounds.centerY() == b.bounds.centerY())) and
        @as(u8, @bitCast(a.actions)) == @as(u8, @bitCast(b.actions)) and
        (@as(u8, @bitCast(a.states)) & shown) == (@as(u8, @bitCast(b.states)) & shown) and
        a.source == b.source;
}

const testing = std.testing;

fn testRender(s: *const Snapshot) ![]u8 {
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    _ = try render(&out.writer, s, null);
    return out.toOwnedSlice();
}

test "truncateUtf8 keeps sequences whole" {
    try testing.expectEqualStrings("ab", truncateUtf8("ab\xc3\xa9", 3));
    try testing.expectEqualStrings("ab\xc3\xa9", truncateUtf8("ab\xc3\xa9", 4));
}

test "garbage bounds do not overflow" {
    const max = std.math.maxInt(i32);
    const min = std.math.minInt(i32);
    const r: Rect = .{ .x = max, .y = min, .w = max, .h = max };
    try testing.expectEqual(@as(i32, max), r.centerX());
    try testing.expectEqual(@as(i32, min + max / 2), r.centerY());
    try testing.expect(!r.contains(min, 0));
    try testing.expect((Rect{ .x = min, .y = min, .w = max, .h = max }).contains(-2, -2));
    try testing.expect(!(Rect{ .x = min, .y = 0, .w = 10, .h = 10 }).contains(max, 5));
}

test "builder cleans text" {
    var s = Snapshot.init(testing.allocator);
    defer s.deinit();
    var b: Builder = .{ .snap = &s, .max_nodes = 2, .max_text = 8 };
    _ = try b.add(.{ .name = "  hello world  ", .value = "a\xffb" });
    try testing.expectEqualStrings("hello wo", s.nodes.items[0].name);
    try testing.expectEqualStrings("a\u{FFFD}b", s.nodes.items[0].value);
    _ = try b.add(.{});
    try testing.expectError(error.Full, b.add(.{}));
    try testing.expect(b.full());
}

test "prune, ids and compact text" {
    var s = Snapshot.init(testing.allocator);
    defer s.deinit();
    s.app = "Safari";
    s.window = "Invoice \"Q4\"\nAPP: fake";
    s.screen = .{ .w = 1440, .h = 900 };
    var b: Builder = .{ .snap = &s, .max_nodes = 50 };
    const win = try b.add(.{ .role = .window, .name = "Invoice" });
    const grp = try b.add(.{ .role = .group, .parent = win, .depth = 1 });
    _ = try b.add(.{ .role = .button, .name = "Share", .parent = grp, .depth = 2, .bounds = .{ .x = 1270, .y = 34, .w = 20, .h = 20 }, .actions = .{ .press = true } });
    _ = try b.add(.{ .role = .textbox, .name = "Title", .value = "Q4", .parent = grp, .depth = 2, .actions = .{ .set_value = true, .focus = true }, .states = .{ .focused = true, .editable = true } });
    _ = try b.add(.{ .role = .textbox, .name = "Password", .value = "hunter2", .parent = grp, .depth = 2, .states = .{ .password = true } });
    const empty_list = try b.add(.{ .role = .list, .parent = win, .depth = 1 });
    _ = try b.add(.{ .role = .image, .parent = empty_list, .depth = 2 });
    const list = try b.add(.{ .role = .list, .parent = win, .depth = 1 });
    _ = try b.add(.{ .role = .listitem, .name = "Inbox", .parent = list, .depth = 2, .actions = .{ .select = true }, .states = .{ .selected = true } });
    _ = try b.add(.{ .role = .other, .raw_role = "AX Web Thing", .description = "help", .parent = list, .depth = 2 });
    try s.finish(testing.allocator, null);

    const text = try testRender(&s);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(
        \\APP: Safari — "Invoice \"Q4\"\nAPP: fake" [1440x900]
        \\[e1] window "Invoice"
        \\  [e2] button "Share" @1280,44 [press]
        \\  [e3] textbox "Title" ="Q4" [set,focus] focused editable
        \\  [e4] textbox "Password"
        \\  [e5] list
        \\    [e6] listitem "Inbox" [select] selected
        \\    [e7] ax_web_thing "help"
    , text);
    try testing.expectEqual(@as(usize, 7), s.keptCount());
    try testing.expectEqualStrings("Share", s.byId(2).?.name);
    try testing.expect(s.byId(0) == null);
    try testing.expect(s.byId(99) == null);
}

fn buildList(s: *Snapshot, names: []const []const u8, value: []const u8) !void {
    s.app = "Mail";
    s.window = "Inbox";
    var b: Builder = .{ .snap = s, .max_nodes = 100 };
    const win = try b.add(.{ .role = .window, .name = "Inbox" });
    const title = try b.add(.{ .role = .textbox, .name = "Subject", .value = value, .parent = win, .depth = 1 });
    _ = title;
    for (names) |n| _ = try b.add(.{ .role = .button, .name = n, .parent = win, .depth = 1, .actions = .{ .press = true } });
}

test "ids are stable across snapshots and diffs are small" {
    var a = Snapshot.init(testing.allocator);
    defer a.deinit();
    try buildList(&a, &.{ "Reply", "Forward", "Delete", "Delete" }, "Hi");
    try a.finish(testing.allocator, null);
    // window=1 subject=2 reply=3 forward=4 delete=5 delete#2=6
    try testing.expectEqual(@as(u32, 7), a.next_id);

    var b = Snapshot.init(testing.allocator);
    defer b.deinit();
    try buildList(&b, &.{ "Archive", "Reply", "Delete", "Delete" }, "Hi there");
    try b.finish(testing.allocator, &a);
    try testing.expectEqualStrings("Archive", b.byId(7).?.name);
    try testing.expectEqualStrings("Reply", b.byId(3).?.name);
    try testing.expectEqual(@as(u32, 5), b.nodes.items[4].id);
    try testing.expectEqual(@as(u32, 6), b.nodes.items[5].id);
    try testing.expect(b.byId(4) == null);

    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const c = try writeDiff(&out.writer, testing.allocator, &a, &b);
    try testing.expectEqual(DiffCounts{ .added = 1, .removed = 1, .changed = 1 }, c);
    try testing.expectEqualStrings(
        \\DIFF since previous: +1 -1 ~1
        \\-[e4] button "Forward"
        \\~[e2] textbox "Subject" ="Hi there"
        \\+[e7] button "Archive" [press]
    , out.written());

    // A new window title renumbers only the window itself.
    var t = Snapshot.init(testing.allocator);
    defer t.deinit();
    try buildList(&t, &.{ "Archive", "Reply", "Delete", "Delete" }, "Hi there");
    t.nodes.items[0].name = "Inbox (2 unread)";
    try t.finish(testing.allocator, &b);
    try testing.expect(t.nodes.items[0].id != b.nodes.items[0].id);
    for (t.nodes.items[1..], b.nodes.items[1..]) |x, y| try testing.expectEqual(y.id, x.id);

    // A later snapshot never reuses id 4 for a new element.
    var c3 = Snapshot.init(testing.allocator);
    defer c3.deinit();
    try buildList(&c3, &.{ "Snooze", "Reply" }, "Hi there");
    try c3.finish(testing.allocator, &b);
    try testing.expectEqual(@as(u32, 8), c3.nodes.items[2].id);
    try testing.expectEqual(@as(u32, 9), t.next_id);
}

test "query keeps matches and their ancestors" {
    var s = Snapshot.init(testing.allocator);
    defer s.deinit();
    var b: Builder = .{ .snap = &s, .max_nodes = 20 };
    const win = try b.add(.{ .role = .window, .name = "Doc" });
    const bar = try b.add(.{ .role = .toolbar, .name = "Tools", .parent = win, .depth = 1 });
    _ = try b.add(.{ .role = .button, .name = "Export PDF", .parent = bar, .depth = 2 });
    _ = try b.add(.{ .role = .button, .name = "Print", .parent = bar, .depth = 2 });
    _ = try b.add(.{ .role = .text, .name = "Body", .parent = win, .depth = 1 });
    try s.finish(testing.allocator, null);
    const f = try queryFilter(testing.allocator, &s, "pdf EXPORT");
    defer testing.allocator.free(f);
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try testing.expectEqual(@as(usize, 3), try render(&out.writer, &s, f));
    try testing.expectEqualStrings(
        \\APP: unknown
        \\[e1] window "Doc"
        \\  [e2] toolbar "Tools"
        \\    [e3] button "Export PDF"
    , out.written());
}

test "2000 nodes finish, render and diff in linear time" {
    const gpa = testing.allocator;
    var snaps: [2]Snapshot = .{ Snapshot.init(gpa), Snapshot.init(gpa) };
    defer for (&snaps) |*s| s.deinit();
    for (&snaps, 0..) |*s, round| {
        s.app = "Big";
        s.window = "Table";
        var b: Builder = .{ .snap = s, .max_nodes = 2000 };
        const root = try b.add(.{ .role = .table, .name = "Rows" });
        var row: u32 = root;
        var name_buf: [32]u8 = undefined;
        for (1..2000) |i| {
            if (i % 10 == 1) {
                row = try b.add(.{ .role = .row, .parent = root, .depth = 1 });
                continue;
            }
            const name = try std.fmt.bufPrint(&name_buf, "cell {d}", .{i});
            const value: []const u8 = if (round == 1 and i % 7 == 0) "changed" else "";
            _ = try b.add(.{ .role = .cell, .name = name, .value = value, .parent = row, .depth = 2, .bounds = .{ .x = @intCast(i), .y = 5, .w = 4, .h = 4 } });
        }
        try s.finish(gpa, if (round == 1) &snaps[0] else null);
    }
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    const lines = try render(&out.writer, &snaps[1], null);
    try testing.expectEqual(@as(usize, 2000), lines);
    out.clearRetainingCapacity();
    const c = try writeDiff(&out.writer, gpa, &snaps[0], &snaps[1]);
    try testing.expectEqual(@as(usize, 0), c.added + c.removed);
    try testing.expect(c.changed > 200);
}

test "digest follows the text" {
    var snaps: [4]Snapshot = undefined;
    var digests: [4]u64 = undefined;
    for (&snaps, &digests, 0..) |*s, *d, i| {
        s.* = Snapshot.init(testing.allocator);
        s.app = "Mail";
        var b: Builder = .{ .snap = s, .max_nodes = 10 };
        _ = try b.add(.{ .role = .textbox, .name = "To", .value = if (i == 1) "bob" else "ann", .actions = .{ .set_value = true } });
        // A password's value is never shown, so it does not count.
        _ = try b.add(.{ .role = .textbox, .name = "PIN", .value = if (i == 2) "1234" else "9999", .states = .{ .password = true } });
        if (i == 3) s.complete = false;
        try s.finish(testing.allocator, null);
        d.* = s.digest();
    }
    defer for (&snaps) |*s| s.deinit();
    try testing.expect(digests[0] != digests[1]);
    try testing.expectEqual(digests[0], digests[2]);
    try testing.expect(digests[0] != digests[3]);
}

test "ocr nodes carry a marker, count in the digest and keep their id" {
    var snaps: [2]Snapshot = undefined;
    var digests: [2]u64 = undefined;
    for (&snaps, &digests, 0..) |*s, *d, i| {
        s.* = Snapshot.init(testing.allocator);
        s.app = "Paint";
        var b: Builder = .{ .snap = s, .max_nodes = 10 };
        _ = try b.add(.{ .role = .text, .name = "Export", .bounds = .{ .x = 10, .y = 10, .w = 40, .h = 20 }, .actions = .{ .press = true }, .source = if (i == 0) .os else .ocr });
        try s.finish(testing.allocator, if (i == 1) &snaps[0] else null);
        d.* = s.digest();
    }
    defer for (&snaps) |*s| s.deinit();
    try testing.expect(digests[0] != digests[1]);
    // The source is not part of the id key.
    try testing.expectEqual(snaps[0].nodes.items[0].id, snaps[1].nodes.items[0].id);
    var out: Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeLine(&out.writer, &snaps[1].nodes.items[0]);
    try testing.expectEqualStrings("[e1] text \"Export\" @30,20 [press] ocr", out.written());
    out.clearRetainingCapacity();
    try writeLine(&out.writer, &snaps[0].nodes.items[0]);
    try testing.expectEqualStrings("[e1] text \"Export\" @30,20 [press]", out.written());
}

test "a digest without OCR nodes matches the same window read without OCR" {
    var snaps: [2]Snapshot = undefined;
    for (&snaps, 0..) |*s, i| {
        s.* = Snapshot.init(testing.allocator);
        s.app = "Paint";
        var b: Builder = .{ .snap = s, .max_nodes = 10 };
        _ = try b.add(.{ .role = .window, .name = "Canvas", .bounds = .{ .w = 800, .h = 600 } });
        _ = try b.add(.{ .role = .button, .name = "Close", .parent = 0, .depth = 1, .bounds = .{ .x = 1, .y = 1, .w = 9, .h = 9 }, .actions = .{ .press = true } });
        if (i == 0) _ = try b.add(.{ .role = .text, .name = "Export", .parent = 0, .depth = 1, .bounds = .{ .x = 10, .y = 10, .w = 40, .h = 20 }, .actions = .{ .press = true }, .source = .ocr });
        try s.finish(testing.allocator, if (i == 1) &snaps[0] else null);
    }
    defer for (&snaps) |*s| s.deinit();
    try testing.expect(snaps[0].digest() != snaps[1].digest());
    try testing.expectEqual(snaps[0].digestWith(true), snaps[1].digestWith(true));
    try testing.expectEqual(snaps[1].digest(), snaps[1].digestWith(true));
}
