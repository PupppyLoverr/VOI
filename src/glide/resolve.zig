//! Tier 1: fuzzy-matches a spoken target ("export pdf") against the Desktop
//! DOM and decides whether the best match is safe to act on without a model.
//!
//! A node's score (0..1) is the best of: normalized exact match (1.0), the
//! target as a leading or inner run of whole words, token-set overlap with
//! typo-tolerant tokens, and a small edit distance on short strings. It is
//! then weighted by how well the role fits the verb ("check" wants a checkbox,
//! "set" a text box, "click" a button, link, menu item or tab) and lowered for
//! disabled or offscreen nodes. `accept` applies the contract's rule: the best
//! score is at least 0.8 and the runner-up trails by at least 0.1.

const std = @import("std");
const dom = @import("dom.zig");
const phrase = @import("phrase.zig");

pub const Options = struct {
    verb: ?phrase.Verb = null,
    /// A role named in the phrase ("the send button").
    role: ?dom.Role = null,
};

pub const Match = struct {
    /// Index into `Snapshot.nodes`.
    index: u32,
    score: f32,
};

pub const accept_score: f32 = 0.8;
pub const accept_margin: f32 = 0.1;

/// The best match when it is good and unambiguous enough to act on.
pub fn accept(top: []const Match) ?Match {
    if (top.len == 0 or top[0].score < accept_score - 1e-4) return null;
    if (top.len > 1 and top[0].score - top[1].score < accept_margin - 1e-4) return null;
    return top[0];
}

/// When `accept` refuses a good best match because the runner-up is too
/// close, the score a match must beat to count as a tie with the best.
/// Null when `accept` takes the best or nothing matches well enough.
pub fn tieFloor(top: []const Match) ?f32 {
    if (top.len < 2 or top[0].score < accept_score - 1e-4) return null;
    const floor = top[0].score - accept_margin + 1e-4;
    return if (top[1].score > floor) floor else null;
}

/// How many nodes score above `floor` for `target`.
pub fn countAbove(snap: *const dom.Snapshot, target: []const u8, opts: Options, floor: f32) usize {
    var tbuf: [128]u8 = undefined;
    const t = normalize(target, &tbuf);
    if (t.len == 0) return 0;
    var n: usize = 0;
    for (0..snap.nodes.items.len) |i| {
        if ((candidate(snap.nodes.items, i, t, opts) orelse continue) > floor) n += 1;
    }
    return n;
}

/// Node `i`'s score for the normalized target `t`, or null when it is not a
/// candidate.
fn candidate(nodes: []const dom.Node, i: usize, t: []const u8, opts: Options) ?f32 {
    const node = &nodes[i];
    if (!node.kept()) return null;
    // A static text inside a button with the same label is the button.
    // A control inside a same-named container (a "Settings" link in a
    // "Settings" window or nav group) is still the control.
    if (node.parent) |p| {
        const up = &nodes[p];
        if (node.label().len > 0 and (up.actions.any() or !node.actions.any()) and
            std.ascii.eqlIgnoreCase(node.label(), up.label())) return null;
    }
    const s = scoreNode(t, node, opts);
    return if (s < 0.3) null else s;
}

/// Scores every kept node against `target` and writes the best `out.len` to
/// `out`, best first. Returns the filled part. Linear in the number of nodes.
pub fn rank(snap: *const dom.Snapshot, target: []const u8, opts: Options, out: []Match) []Match {
    var tbuf: [128]u8 = undefined;
    const t = normalize(target, &tbuf);
    if (t.len == 0 or out.len == 0) return out[0..0];
    var n: usize = 0;
    for (0..snap.nodes.items.len) |i| {
        const s = candidate(snap.nodes.items, i, t, opts) orelse continue;
        // Insert into the sorted top list.
        var j = @min(n, out.len - 1);
        if (n == out.len and s <= out[j].score) continue;
        while (j > 0 and out[j - 1].score < s) : (j -= 1) out[j] = out[j - 1];
        out[j] = .{ .index = @intCast(i), .score = s };
        if (n < out.len) n += 1;
    }
    return out[0..n];
}

/// Score of one node for a normalized target.
pub fn scoreNode(t: []const u8, node: *const dom.Node, opts: Options) f32 {
    var lbuf: [128]u8 = undefined;
    var s = scoreText(t, normalize(node.label(), &lbuf));
    if (node.value.len > 0 and !node.states.password) {
        var vbuf: [128]u8 = undefined;
        s = @max(s, 0.85 * scoreText(t, normalize(node.value, &vbuf)));
    }
    if (s == 0) return 0;
    s *= roleFit(opts.verb, node);
    if (opts.role) |r| {
        if (!roleLike(node.role, r)) s *= 0.92;
    }
    if (node.states.disabled) s *= 0.7;
    if (node.states.offscreen) s *= 0.85;
    return s;
}

fn roleLike(have: dom.Role, want: dom.Role) bool {
    if (have == want) return true;
    return switch (want) {
        .checkbox => have == .switch_,
        .switch_ => have == .checkbox,
        .menu => have == .menuitem or have == .menubar,
        .textbox => have == .combobox,
        .combobox => have == .textbox,
        else => false,
    };
}

fn checkable(n: *const dom.Node) bool {
    return switch (n.role) {
        .checkbox, .switch_, .radio => true,
        else => n.actions.toggle,
    };
}

fn settable(n: *const dom.Node) bool {
    return switch (n.role) {
        .textbox, .combobox, .spinbutton, .slider => true,
        else => n.actions.set_value or n.states.editable,
    };
}

/// How well the node's role fits the verb, as a factor.
fn roleFit(verb: ?phrase.Verb, n: *const dom.Node) f32 {
    const v = verb orelse return 1.0;
    // A window or page title names the content, not something to act on.
    if (n.role.isTitled() and v != .focus) return 0.5;
    return switch (v) {
        .check, .uncheck => if (checkable(n)) 1.0 else 0.5,
        .set => if (settable(n)) 1.0 else 0.5,
        .toggle => if (checkable(n) or n.actions.expand) 1.0 else 0.88,
        .focus => if (settable(n) or n.actions.focus) 1.0 else 0.88,
        .expand, .collapse => if (n.actions.expand or n.role == .treeitem or n.role == .combobox or n.role == .menuitem) 1.0 else 0.88,
        .select => switch (n.role) {
            .listitem, .menuitem, .tab, .radio, .treeitem, .row, .cell, .combobox => 1.0,
            else => if (n.actions.select) 1.0 else 0.88,
        },
        .click => switch (n.role) {
            .button, .link, .menuitem, .tab, .checkbox, .radio, .switch_, .combobox => 1.0,
            else => if (n.actions.press) 1.0 else 0.88,
        },
        // "open X" falls back to opening an app, so it only takes clear hits.
        .open => switch (n.role) {
            .button, .link, .menuitem, .tab => 1.0,
            else => if (n.actions.press) 0.88 else 0.75,
        },
    };
}

/// Text similarity of two normalized strings (lowercase words separated by
/// single spaces), 0..1.
pub fn scoreText(t: []const u8, l: []const u8) f32 {
    if (t.len == 0 or l.len == 0) return 0;
    if (std.mem.eql(u8, t, l)) return 1.0;
    var best: f32 = 0;
    const cov: f32 = @as(f32, @floatFromInt(@min(t.len, l.len))) / @as(f32, @floatFromInt(@max(t.len, l.len)));
    if (std.mem.startsWith(u8, l, t) and l[t.len] == ' ') {
        best = 0.82 + 0.1 * cov;
    } else if (wordRun(l, t)) {
        best = 0.76 + 0.12 * cov;
    }
    best = @max(best, tokenScore(t, l));
    if (t.len <= 16 and l.len <= 16 and @min(t.len, l.len) >= 4) {
        const d = editDistance(t, l);
        if (d == 1) best = @max(best, 0.9) else if (d == 2 and @min(t.len, l.len) >= 7) best = @max(best, 0.82);
    }
    return best;
}

/// `t` appears in `l` as a run of whole words, not at the start.
fn wordRun(l: []const u8, t: []const u8) bool {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, l, i, t)) |at| : (i = at + 1) {
        if (at > 0 and l[at - 1] == ' ' and (at + t.len == l.len or l[at + t.len] == ' ')) return true;
    }
    return false;
}

/// Token-set overlap: each target word takes its best label word (exact 1.0,
/// typo 0.85, prefix 0.75). Recall counts more than precision.
fn tokenScore(t: []const u8, l: []const u8) f32 {
    var lt: [24][]const u8 = undefined;
    var used: [24]bool = @splat(false);
    var nl: usize = 0;
    var li = std.mem.tokenizeScalar(u8, l, ' ');
    while (li.next()) |w| {
        if (nl == lt.len) break;
        lt[nl] = w;
        nl += 1;
    }
    var nt: usize = 0;
    var got: f32 = 0;
    var ti = std.mem.tokenizeScalar(u8, t, ' ');
    while (ti.next()) |w| {
        nt += 1;
        var best: f32 = 0;
        var at: usize = 0;
        for (lt[0..nl], 0..) |x, k| {
            if (used[k]) continue;
            const s = wordSim(w, x);
            if (s > best) {
                best = s;
                at = k;
            }
        }
        if (best > 0) {
            used[at] = true;
            got += best;
        }
    }
    if (nt == 0 or nl == 0 or got == 0) return 0;
    const recall = got / @as(f32, @floatFromInt(nt));
    const precision = got / @as(f32, @floatFromInt(nl));
    return 0.95 * (0.7 * @min(recall, 1.0) + 0.3 * @min(precision, 1.0));
}

fn wordSim(a: []const u8, b: []const u8) f32 {
    if (std.mem.eql(u8, a, b)) return 1.0;
    const short = @min(a.len, b.len);
    if (short >= 4 and a.len <= 16 and b.len <= 16) {
        const d = editDistance(a, b);
        if (d == 1 or (d == 2 and short >= 8)) return 0.85;
    }
    if (short >= 3 and (std.mem.startsWith(u8, b, a) or std.mem.startsWith(u8, a, b))) return 0.75;
    return 0;
}

/// Optimal string alignment distance (Levenshtein plus adjacent swaps) for
/// strings of at most 16 bytes.
pub fn editDistance(a: []const u8, b: []const u8) usize {
    std.debug.assert(a.len <= 16 and b.len <= 16);
    var rows: [3][17]usize = undefined;
    for (0..b.len + 1) |j| rows[1][j] = j;
    for (1..a.len + 1) |i| {
        const cur = &rows[(i + 1) % 3];
        const prev = &rows[i % 3];
        const prev2 = &rows[(i + 2) % 3];
        cur[0] = i;
        for (1..b.len + 1) |j| {
            const cost: usize = @intFromBool(a[i - 1] != b[j - 1]);
            var v = @min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost);
            if (i > 1 and j > 1 and a[i - 1] == b[j - 2] and a[i - 2] == b[j - 1]) v = @min(v, prev2[j - 2] + 1);
            cur[j] = v;
        }
    }
    return rows[(a.len + 1) % 3][b.len];
}

/// Lowercases ASCII, turns punctuation into spaces and collapses runs of
/// spaces. Non-ASCII bytes are kept (they are part of words); "…" is dropped.
pub fn normalize(s: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len and n < buf.len) : (i += 1) {
        const c = s[i];
        if (c == 0xE2 and i + 2 < s.len and s[i + 1] == 0x80 and s[i + 2] == 0xA6) {
            i += 2;
            if (n > 0 and buf[n - 1] != ' ') {
                buf[n] = ' ';
                n += 1;
            }
            continue;
        }
        if (std.ascii.isAlphanumeric(c) or c >= 0x80) {
            // Stop before a UTF-8 sequence that would not fit.
            if (c >= 0xC0) {
                const len = std.unicode.utf8ByteSequenceLength(c) catch 1;
                if (n + len > buf.len) break;
            }
            buf[n] = std.ascii.toLower(c);
            n += 1;
        } else if (n > 0 and buf[n - 1] != ' ') {
            buf[n] = ' ';
            n += 1;
        }
    }
    while (n > 0 and buf[n - 1] == ' ') n -= 1;
    return buf[0..n];
}

const testing = std.testing;

test "a control inside a same-named container is still found" {
    var s = try testSnap(testing.allocator, &.{
        .{ .role = .window, .name = "Settings" },
        .{ .role = .toolbar, .name = "Inbox", .parent = 0 },
        .{ .role = .button, .name = "Inbox", .parent = 1, .actions = .{ .press = true } },
        .{ .role = .text, .name = "Inbox", .parent = 2 },
        .{ .role = .link, .name = "Settings", .parent = 0, .actions = .{ .press = true } },
    });
    defer s.deinit();
    var out: [4]Match = undefined;
    try testing.expectEqual(dom.Role.link, s.nodes.items[accept(rank(&s, "settings", .{ .verb = .click }, &out)).?.index].role);
    try testing.expectEqual(dom.Role.button, s.nodes.items[accept(rank(&s, "inbox", .{ .verb = .click }, &out)).?.index].role);
}

fn testSnap(gpa: std.mem.Allocator, nodes: []const dom.Node) !dom.Snapshot {
    var s = dom.Snapshot.init(gpa);
    errdefer s.deinit();
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 100 };
    for (nodes) |n| _ = try b.add(n);
    try s.finish(gpa, null);
    return s;
}

fn bestName(s: *const dom.Snapshot, target: []const u8, opts: Options) ?[]const u8 {
    var out: [5]Match = undefined;
    const m = accept(rank(s, target, opts, &out)) orelse return null;
    return s.nodes.items[m.index].name;
}

test "normalize and edit distance" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("export as pdf", normalize("  Export as PDF…", &buf));
    try testing.expectEqualStrings("inbox 3", normalize("Inbox (3)", &buf));
    try testing.expectEqualStrings("wi fi", normalize("Wi-Fi", &buf));
    try testing.expectEqual(@as(usize, 1), editDistance("exprot", "export"));
    try testing.expectEqual(@as(usize, 1), editDistance("seach", "search"));
    try testing.expectEqual(@as(usize, 3), editDistance("abc", ""));
    try testing.expectEqual(@as(usize, 0), editDistance("same", "same"));
}

test "text scores" {
    try testing.expectEqual(@as(f32, 1.0), scoreText("save", "save"));
    try testing.expect(scoreText("save", "save as") < 0.9);
    try testing.expect(scoreText("save", "save as") >= 0.8);
    try testing.expect(scoreText("pdf export", "export pdf") >= 0.9);
    try testing.expect(scoreText("exprot pdf", "export pdf") >= 0.8);
    try testing.expect(scoreText("export pdf", "export as pdf") >= 0.8);
    try testing.expect(scoreText("seach", "search") >= 0.85);
    try testing.expect(scoreText("cancel", "save") < 0.3);
    try testing.expect(scoreText("pre", "preferences") < 0.8);
}

test "resolve picks clear winners and refuses ties" {
    var s = try testSnap(testing.allocator, &.{
        .{ .role = .window, .name = "Editor" },
        .{ .role = .button, .name = "Save", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .text, .name = "Save", .parent = 1 },
        .{ .role = .menuitem, .name = "Save As…", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .button, .name = "Export PDF", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .button, .name = "Export PNG", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .checkbox, .name = "Remember me", .parent = 0, .actions = .{ .toggle = true } },
        .{ .role = .text, .name = "Remember me", .parent = 0 },
        .{ .role = .textbox, .name = "Search", .parent = 0, .actions = .{ .set_value = true } },
        .{ .role = .button, .name = "Search", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .button, .name = "Delete", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .button, .name = "Delete", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .button, .name = "Archive", .parent = 0, .actions = .{ .press = true }, .states = .{ .disabled = true } },
        .{ .role = .heading, .name = "Settings", .parent = 0 },
        .{ .role = .link, .name = "Settings", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .listitem, .name = "Safari", .parent = 0, .actions = .{ .select = true } },
    });
    defer s.deinit();
    try testing.expectEqualStrings("Save", bestName(&s, "save", .{ .verb = .click }).?);
    try testing.expectEqualStrings("Save As…", bestName(&s, "save as", .{ .verb = .click }).?);
    try testing.expectEqualStrings("Export PDF", bestName(&s, "export pdf", .{ .verb = .click }).?);
    try testing.expectEqualStrings("Export PDF", bestName(&s, "exprot pdf", .{ .verb = .click }).?);
    try testing.expect(bestName(&s, "export", .{ .verb = .click }) == null);
    try testing.expectEqual(dom.Role.checkbox, s.nodes.items[6].role);
    try testing.expectEqualStrings("Remember me", bestName(&s, "remember me", .{ .verb = .check }).?);
    var out: [5]Match = undefined;
    const top = rank(&s, "search", .{ .verb = .set }, &out);
    try testing.expectEqual(dom.Role.textbox, s.nodes.items[accept(top).?.index].role);
    const top2 = rank(&s, "search", .{ .verb = .click }, &out);
    try testing.expectEqual(dom.Role.button, s.nodes.items[accept(top2).?.index].role);
    try testing.expect(bestName(&s, "delete", .{ .verb = .click }) == null);
    try testing.expect(bestName(&s, "archive", .{ .verb = .click }) == null);
    try testing.expectEqualStrings("Settings", bestName(&s, "settings", .{ .verb = .click }).?);
    try testing.expect(bestName(&s, "safari", .{ .verb = .open }) == null);
    try testing.expectEqualStrings("Safari", bestName(&s, "safari", .{ .verb = .select }).?);
    try testing.expect(bestName(&s, "remember me", .{ .verb = .check, .role = .button }) != null);
    try testing.expect(bestName(&s, "nothing like this", .{}) == null);
    try testing.expect(rank(&s, "", .{}, &out).len == 0);
    // The window's own title is never the click target.
    try testing.expect(bestName(&s, "editor", .{ .verb = .click }) == null);
    const all = rank(&s, "export", .{}, &out);
    try testing.expect(all.len >= 2);
    for (all[1..], 0..) |m, i| try testing.expect(m.score <= all[i].score);
}

test "a refused tie says how many match" {
    var s = try testSnap(testing.allocator, &.{
        .{ .role = .window, .name = "Widgets" },
        .{ .role = .radio, .name = "Page 2", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .tab, .name = "page 2", .parent = 0, .actions = .{ .select = true } },
        .{ .role = .tab, .name = "page 2", .parent = 0, .actions = .{ .select = true } },
        .{ .role = .tab, .name = "Page 1", .parent = 0, .actions = .{ .select = true } },
        .{ .role = .button, .name = "Export PDF", .parent = 0, .actions = .{ .press = true } },
        .{ .role = .button, .name = "Export PNG", .parent = 0, .actions = .{ .press = true } },
    });
    defer s.deinit();
    var out: [5]Match = undefined;
    const opts: Options = .{ .verb = .click };
    const top = rank(&s, "page 2", opts, &out);
    try testing.expect(accept(top) == null);
    const floor = tieFloor(top).?;
    try testing.expectEqual(@as(usize, 3), countAbove(&s, "page 2", opts, floor));
    try testing.expectEqual(@as(usize, 2), countAbove(&s, "export", opts, tieFloor(rank(&s, "export", opts, &out)).?));
    // A clear winner and a weak best are not ties.
    try testing.expect(tieFloor(rank(&s, "export pdf", opts, &out)) == null);
    try testing.expect(tieFloor(rank(&s, "page 1", opts, &out)) == null);
    try testing.expect(tieFloor(rank(&s, "nothing like this", opts, &out)) == null);
}
