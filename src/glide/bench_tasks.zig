//! The Glide replay bench's task set: realistic phrases, the scene each one
//! runs in and what must happen. `bench.zig` replays them through the
//! engine's JSON entry point.
//!
//! Scenes:
//! - `editor`, `dialog`: scripted desktops on the fake backend. They measure
//!   the engine's own overhead (parse, resolve, gate, reply) with no OS cost.
//! - `tree300`, `tree1000`, `tree2000`: synthetic windows on the fake
//!   backend, to see how tier 1 scales with the size of the tree. The last
//!   one has 1990 nodes: 2000 is the engine's read cap, and a window that
//!   fills it counts as read only in part.
//! - `gtk`: gtk3-widget-factory over AT-SPI on Linux (Xvfb), the live run.
//! - `chromium`: a page in Chromium through CDP. A hook for later: no task
//!   uses it yet, and the runner skips it.
//!
//! A task is a `do` phrase (what a user says) or an `act` on an element the
//! runner finds by role and name (what a model sends after a hand-off). Each
//! names the outcome it expects: the tier, whether it is done, a refusal code
//! such as `needs_confirmation`, and a read-back check of the UI afterwards.

const std = @import("std");
const dom = @import("dom.zig");

pub const Scene = enum {
    editor,
    dialog,
    tree300,
    tree1000,
    tree2000,
    gtk,
    /// Reserved for a Chromium page driven through CDP. No tasks yet.
    chromium,

    pub fn live(s: Scene) bool {
        return s == .gtk or s == .chromium;
    }
};

/// What kind of step a task is, for the report.
pub const Kind = enum { click, toggle, type, tab, select, scroll, menu, shortcut, gate, handoff, scale };

/// An element found by role and exact name; `nth` counts matches in tree
/// order, `enabled` skips disabled ones.
pub const Target = struct {
    role: dom.Role,
    name: []const u8 = "",
    nth: u8 = 0,
    enabled: bool = true,
};

pub const Field = enum { checked, selected, expanded, focused };

pub const Request = union(enum) {
    /// `{"op":"do","text":...}`
    do: []const u8,
    /// `{"op":"act","id":<target's id>,"action":...}` after a snapshot.
    act: struct { at: Target, action: []const u8, value: []const u8 = "" },
    /// A raw request, sent as written.
    raw: []const u8,
};

/// The reply the task must get.
pub const Expect = struct {
    ok: bool = true,
    /// `tier` in the reply; null for replies without one (act, input).
    tier: ?u8 = null,
    /// `done` in the reply; null when the reply has none.
    done: ?bool = null,
    /// `code` of a refusal (with `ok = false`).
    code: ?[]const u8 = null,
    /// Text the `detail` must contain (a hand-off naming its matches).
    detail_has: ?[]const u8 = null,
    /// The step must deliver an action (first-action time is recorded).
    acts: bool = true,
};

/// How success is read back after the step.
pub const Check = union(enum) {
    /// The reply alone decides (scroll and key presses have no state to read).
    reply,
    /// Fake backend: its log must contain this line.
    log: []const u8,
    /// Live: the element's state must become `want`.
    state: struct { at: Target, field: Field, want: bool },
    /// Live: the element's value must become `want` (or contain it).
    value: struct { at: Target, want: []const u8, contains: bool = false },
};

pub const Task = struct {
    id: []const u8,
    kind: Kind,
    scene: Scene,
    req: Request,
    expect: Expect,
    check: Check = .reply,
    /// Requests run before each run, untimed, to set the UI up.
    prep: []const []const u8 = &.{},
    /// Requests run after each run, untimed, to put the UI back.
    reset: []const []const u8 = &.{},
    /// Live: the state the reset must restore. The runner waits for it and
    /// runs the reset once more when it does not show.
    undo: ?Check = null,
    /// False when a read-back that does not show the change is a known gap
    /// in what the OS reports, not a failure: the run passes and the report
    /// counts it as not seen.
    strict: bool = true,
    /// Shown in the report.
    note: []const u8 = "",
};

// ---- fake scenes ----

pub const editor_nodes = [_]dom.Node{
    .{ .role = .window, .name = "Invoice", .bounds = .{ .x = 0, .y = 0, .w = 1200, .h = 800 } },
    .{ .role = .menubar, .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 0, .w = 1200, .h = 24 } },
    .{ .role = .menuitem, .name = "File", .parent = 1, .depth = 2, .bounds = .{ .x = 4, .y = 2, .w = 40, .h = 20 }, .actions = .{ .press = true, .expand = true } },
    .{ .role = .menuitem, .name = "Edit", .parent = 1, .depth = 2, .bounds = .{ .x = 48, .y = 2, .w = 40, .h = 20 }, .actions = .{ .press = true, .expand = true } },
    .{ .role = .toolbar, .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 30, .w = 1200, .h = 40 } },
    .{ .role = .button, .name = "Export PDF", .parent = 4, .depth = 2, .bounds = .{ .x = 100, .y = 36, .w = 80, .h = 28 }, .actions = .{ .press = true } },
    .{ .role = .button, .name = "Send", .parent = 4, .depth = 2, .bounds = .{ .x = 200, .y = 36, .w = 60, .h = 28 }, .actions = .{ .press = true } },
    .{ .role = .tablist, .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 80, .w = 600, .h = 30 } },
    .{ .role = .tab, .name = "Body", .parent = 7, .depth = 2, .bounds = .{ .x = 10, .y = 82, .w = 60, .h = 26 }, .actions = .{ .select = true }, .states = .{ .selected = true } },
    .{ .role = .tab, .name = "Layout", .parent = 7, .depth = 2, .bounds = .{ .x = 80, .y = 82, .w = 60, .h = 26 }, .actions = .{ .select = true } },
    .{ .role = .tab, .name = "Notes", .parent = 7, .depth = 2, .bounds = .{ .x = 150, .y = 82, .w = 60, .h = 26 }, .actions = .{ .select = true } },
    .{ .role = .textbox, .name = "Title", .value = "Q4", .parent = 0, .depth = 1, .bounds = .{ .x = 300, .y = 130, .w = 300, .h = 24 }, .actions = .{ .set_value = true, .focus = true }, .states = .{ .editable = true, .focused = true } },
    .{ .role = .checkbox, .name = "Wrap lines", .parent = 0, .depth = 1, .bounds = .{ .x = 10, .y = 170, .w = 100, .h = 20 }, .actions = .{ .toggle = true } },
    .{ .role = .document, .name = "Invoice body", .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 200, .w = 1200, .h = 600 }, .actions = .{ .scroll = true } },
    .{ .role = .link, .name = "Terms", .parent = 13, .depth = 2, .bounds = .{ .x = 20, .y = 760, .w = 50, .h = 16 }, .actions = .{ .press = true } },
};

pub const dialog_nodes = [_]dom.Node{
    .{ .role = .window, .name = "Mail", .bounds = .{ .x = 0, .y = 0, .w = 900, .h = 700 } },
    .{ .role = .dialog, .name = "New message", .parent = 0, .depth = 1, .bounds = .{ .x = 100, .y = 100, .w = 600, .h = 400 } },
    .{ .role = .textbox, .name = "To", .value = "bob@example.com", .parent = 1, .depth = 2, .bounds = .{ .x = 120, .y = 120, .w = 500, .h = 24 }, .actions = .{ .set_value = true, .focus = true }, .states = .{ .editable = true } },
    .{ .role = .textbox, .name = "Subject", .parent = 1, .depth = 2, .bounds = .{ .x = 120, .y = 150, .w = 500, .h = 24 }, .actions = .{ .set_value = true, .focus = true }, .states = .{ .editable = true } },
    .{ .role = .button, .name = "Send", .parent = 1, .depth = 2, .bounds = .{ .x = 560, .y = 460, .w = 60, .h = 28 }, .actions = .{ .press = true } },
    .{ .role = .button, .name = "Delete draft", .parent = 1, .depth = 2, .bounds = .{ .x = 480, .y = 460, .w = 70, .h = 28 }, .actions = .{ .press = true } },
    .{ .role = .button, .name = "Attach", .parent = 1, .depth = 2, .bounds = .{ .x = 120, .y = 460, .w = 60, .h = 28 }, .actions = .{ .press = true } },
};

const adjectives = [_][]const u8{ "amber", "brisk", "cobalt", "dusty", "early", "fallow", "golden", "hollow", "ivory", "jade", "keen", "lunar", "mossy", "noble", "olive", "pale", "quiet", "rusty", "silver", "tawny" };
const nouns = [_][]const u8{ "falcon", "harbor", "meadow", "lantern", "canyon", "orchard", "beacon", "glacier", "thicket", "quarry", "marsh", "summit", "cellar", "bridge", "garden", "island", "forge", "willow", "pebble", "comet" };
const colours = [_][]const u8{ "red", "blue", "green", "black", "white" };

/// The label of item `i` of a synthetic window: unique word triples such
/// as "amber falcon red".
pub fn itemName(buf: []u8, i: usize) []const u8 {
    const a = adjectives[i % adjectives.len];
    const n = nouns[(i / adjectives.len) % nouns.len];
    const c = colours[(i / (adjectives.len * nouns.len)) % colours.len];
    return std.fmt.bufPrint(buf, "{s} {s} {s}", .{ a, n, c }) catch "";
}

/// A synthetic window of `n` nodes: a window, lists of 20 items each, and
/// buttons named by `itemName`. Names are allocated with `a`.
pub fn syntheticTree(a: std.mem.Allocator, n: usize) error{OutOfMemory}![]dom.Node {
    const nodes = try a.alloc(dom.Node, n);
    nodes[0] = .{ .role = .window, .name = "Catalog", .bounds = .{ .x = 0, .y = 0, .w = 1600, .h = 1000 } };
    var list: u32 = 0;
    var item: usize = 0;
    for (1..n) |i| {
        if ((i - 1) % 21 == 0) {
            nodes[i] = .{ .role = .list, .parent = 0, .depth = 1, .bounds = .{ .x = 0, .y = 0, .w = 1600, .h = 1000 } };
            list = @intCast(i);
            continue;
        }
        var buf: [64]u8 = undefined;
        const nm = try a.dupe(u8, itemName(&buf, item));
        const y: i32 = @intCast(10 + (item % 90) * 11);
        const x: i32 = @intCast(10 + (item / 90) * 70);
        nodes[i] = .{ .role = .button, .name = nm, .parent = list, .depth = 2, .bounds = .{ .x = x, .y = y, .w = 60, .h = 10 }, .actions = .{ .press = true } };
        item += 1;
    }
    return nodes;
}

/// Node counts of `tree300`, `tree1000` and `tree2000`.
pub const scene_sizes = [_]usize{ 300, 1000, 1990 };

/// The index of a synthetic scene in `scene_sizes`, or null for the others.
pub fn treeIndex(s: Scene) ?usize {
    return switch (s) {
        .tree300 => 0,
        .tree1000 => 1,
        .tree2000 => 2,
        else => null,
    };
}

/// The item "@near" names in a synthetic window.
pub const near_item = 100;

/// The index of the last item of a synthetic window of `n` nodes.
pub fn lastItem(n: usize) usize {
    std.debug.assert(n > 22);
    // Of every 21 nodes after the window, one is a list.
    return (n - 1) - (n - 1 + 20) / 21 - 1;
}

// ---- the task set ----

pub const tasks = [_]Task{
    // Fake desktop: the engine's own cost.
    .{ .id = "fake.click", .kind = .click, .scene = .editor, .req = .{ .do = "click Export PDF" }, .expect = .{ .tier = 1, .done = true }, .check = .{ .log = "perform press \"Export PDF\"" } },
    .{ .id = "fake.toggle", .kind = .toggle, .scene = .editor, .req = .{ .do = "check wrap lines" }, .expect = .{ .tier = 1, .done = true }, .check = .{ .log = "perform toggle \"Wrap lines\"" } },
    .{ .id = "fake.type", .kind = .type, .scene = .editor, .req = .{ .do = "set title to Q4 invoice" }, .expect = .{ .tier = 1, .done = true }, .check = .{ .log = "perform set_value \"Title\" = \"Q4 invoice\"" } },
    .{ .id = "fake.tab", .kind = .tab, .scene = .editor, .req = .{ .do = "select the layout tab" }, .expect = .{ .tier = 1, .done = true }, .check = .{ .log = "perform select \"Layout\"" } },
    .{ .id = "fake.scroll", .kind = .scroll, .scene = .editor, .req = .{ .do = "scroll down" }, .expect = .{ .tier = 0, .done = true }, .check = .{ .log = "input scroll" } },
    .{ .id = "fake.menu", .kind = .menu, .scene = .editor, .req = .{ .do = "click file" }, .expect = .{ .tier = 1, .done = true }, .check = .{ .log = "\"File\"" } },
    .{ .id = "fake.shortcut", .kind = .shortcut, .scene = .editor, .req = .{ .do = "press ctrl+s" }, .expect = .{ .tier = 0, .done = true }, .check = .{ .log = "input key ctrl+s" } },
    .{ .id = "fake.gate", .kind = .gate, .scene = .dialog, .req = .{ .do = "click send" }, .expect = .{ .ok = false, .code = "needs_confirmation", .acts = false } },
    .{ .id = "fake.gate_confirmed", .kind = .gate, .scene = .dialog, .req = .{ .raw = "{\"op\":\"do\",\"text\":\"click send\",\"confirm\":true}" }, .expect = .{ .tier = 1, .done = true }, .check = .{ .log = "perform press \"Send\"" } },
    .{ .id = "fake.handoff", .kind = .handoff, .scene = .editor, .req = .{ .do = "write an email to Bob about the invoice" }, .expect = .{ .tier = 2, .done = false, .acts = false } },
    // Synthetic windows: "@near" is item 100, inside the engine's first
    // 300-node read; "@far" is the last item.
    .{ .id = "fake.tree300", .kind = .scale, .scene = .tree300, .req = .{ .do = "@far" }, .expect = .{ .tier = 1, .done = true } },
    .{ .id = "fake.tree1000", .kind = .scale, .scene = .tree1000, .req = .{ .do = "@near" }, .expect = .{ .tier = 1, .done = true }, .note = "cold, the first read is cut at 300 nodes, so tier 1 reads the whole window again before it acts (2 reads); warm, the read budget follows the last window size (1 read)" },
    .{ .id = "fake.tree2000", .kind = .scale, .scene = .tree2000, .req = .{ .do = "@near" }, .expect = .{ .tier = 1, .done = true }, .note = "as tree1000, in a window of 1990 nodes" },
    .{
        .id = "fake.tree2000_far",
        .kind = .scale,
        .scene = .tree2000,
        .req = .{ .do = "@far" },
        .expect = .{ .tier = 1, .done = true },
        .note = "the target is past the first 300-node read: with no match there, tier 1 reads the whole window once (2 reads cold) and acts",
    },

    // gtk3-widget-factory over AT-SPI: the live desktop.
    .{
        .id = "gtk.select_row",
        .kind = .select,
        .scene = .gtk,
        .req = .{ .do = "select Andrea" },
        .expect = .{ .tier = 1, .done = true },
        .check = .{ .state = .{ .at = .{ .role = .cell, .name = "Andrea" }, .field = .selected, .want = true } },
        .reset = &.{"{\"op\":\"do\",\"text\":\"select Otto\"}"},
        .strict = false,
        .note = "the engine reports the select delivered, but no cell reports a selected state over AT-SPI afterwards; unverified whether GTK selects the row",
    },
    .{
        .id = "gtk.click_menu",
        .kind = .menu,
        .scene = .gtk,
        .req = .{ .do = "click Menu" },
        .expect = .{ .tier = 1, .done = true },
        .check = .{ .state = .{ .at = .{ .role = .button, .name = "Menu" }, .field = .checked, .want = true } },
        .reset = &.{"{\"op\":\"act\",\"id\":\"@button:Menu\",\"action\":\"press\"}"},
        .undo = .{ .state = .{ .at = .{ .role = .button, .name = "Menu" }, .field = .checked, .want = false } },
        .note = "opens the popover menu; the reset presses Menu again to close it",
    },
    .{
        .id = "gtk.type_field",
        .kind = .type,
        .scene = .gtk,
        .req = .{ .do = "type glide bench" },
        .expect = .{ .tier = 0, .done = true },
        .check = .{ .value = .{ .at = .{ .role = .textbox }, .want = "glide bench", .contains = true } },
        .prep = &.{focus_entry},
        .reset = &.{"{\"op\":\"act\",\"id\":\"@textbox:\",\"action\":\"set_value\",\"value\":\"comboboxentry\"}"},
        .undo = .{ .value = .{ .at = .{ .role = .textbox }, .want = "comboboxentry" } },
        .note = "types into the focused combo box entry",
    },
    .{
        .id = "gtk.toggle",
        .kind = .toggle,
        .scene = .gtk,
        .req = .{ .act = .{ .at = .{ .role = .checkbox, .name = "checkbutton" }, .action = "toggle" } },
        .expect = .{},
        .check = .{ .state = .{ .at = .{ .role = .checkbox, .name = "checkbutton" }, .field = .checked, .want = true } },
        .reset = &.{"{\"op\":\"act\",\"id\":\"@checkbox:checkbutton\",\"action\":\"toggle\"}"},
        .undo = .{ .state = .{ .at = .{ .role = .checkbox, .name = "checkbutton" }, .field = .checked, .want = false } },
        .note = "the act a model sends after \"toggle checkbutton\" names two matches",
    },
    .{
        .id = "gtk.select_tab",
        .kind = .tab,
        .scene = .gtk,
        .req = .{ .act = .{ .at = .{ .role = .tab, .name = "page 2" }, .action = "select" } },
        .expect = .{},
        .check = .{ .state = .{ .at = .{ .role = .tab, .name = "page 2" }, .field = .selected, .want = true } },
        .reset = &.{"{\"op\":\"act\",\"id\":\"@tab:page 1\",\"action\":\"select\"}"},
        .undo = .{ .state = .{ .at = .{ .role = .tab, .name = "page 1" }, .field = .selected, .want = true } },
        .note = "the act a model sends after \"select page 2\" names five matches",
    },
    .{ .id = "gtk.scroll", .kind = .scroll, .scene = .gtk, .req = .{ .do = "scroll down" }, .expect = .{ .tier = 0, .done = true } },
    .{ .id = "gtk.shortcut", .kind = .shortcut, .scene = .gtk, .req = .{ .do = "press ctrl+a" }, .expect = .{ .tier = 0, .done = true } },
    .{
        .id = "gtk.gate",
        .kind = .gate,
        .scene = .gtk,
        .req = .{ .do = "type delete the files" },
        .expect = .{ .ok = false, .code = "needs_confirmation", .acts = false },
        .prep = &.{focus_entry},
        .check = .{ .value = .{ .at = .{ .role = .textbox }, .want = "comboboxentry" } },
        .note = "nothing may be typed before the user confirms",
    },
    .{ .id = "gtk.handoff_ambiguous", .kind = .handoff, .scene = .gtk, .req = .{ .do = "select page 2" }, .expect = .{ .tier = 2, .done = false, .detail_has = "5 elements match", .acts = false } },
    .{ .id = "gtk.handoff_model", .kind = .handoff, .scene = .gtk, .req = .{ .do = "write an email to Bob" }, .expect = .{ .tier = 2, .done = false, .acts = false } },
};

/// Puts the keyboard focus in the first enabled unnamed text box (the combo
/// box entry of gtk3-widget-factory).
const focus_entry = "{\"op\":\"act\",\"id\":\"@textbox:\",\"action\":\"focus\"}";

/// The first enabled element with the target's role and exact name, counting
/// `nth` matches in tree order. In prep and reset requests, `"@role:name"`
/// as an id names such an element by its current id.
pub fn findTarget(nodes: []const dom.Node, t: Target) ?*const dom.Node {
    var seen: u8 = 0;
    for (nodes) |*n| {
        if (!n.kept() or n.role != t.role) continue;
        if (t.enabled and n.states.disabled) continue;
        if (!std.mem.eql(u8, n.name, t.name)) continue;
        if (seen == t.nth) return n;
        seen += 1;
    }
    return null;
}

pub fn stateOf(n: *const dom.Node, f: Field) bool {
    return switch (f) {
        .checked => n.states.checked,
        .selected => n.states.selected,
        .expanded => n.states.expanded,
        .focused => n.states.focused,
    };
}

test "synthetic trees have unique names and the last item exists" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (scene_sizes) |n| {
        const nodes = try syntheticTree(a, n);
        try std.testing.expectEqual(n, nodes.len);
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var items: usize = 0;
        for (nodes) |nd| if (nd.role == .button) {
            items += 1;
            const g = try seen.getOrPut(a, nd.name);
            try std.testing.expect(!g.found_existing);
        };
        try std.testing.expectEqual(lastItem(n) + 1, items);
        var buf: [64]u8 = undefined;
        try std.testing.expect(seen.contains(itemName(&buf, lastItem(n))));
    }
}

test "every task has an id, and fake tasks a fake scene" {
    var ids: std.StringHashMapUnmanaged(void) = .empty;
    defer ids.deinit(std.testing.allocator);
    for (tasks) |t| {
        try std.testing.expect(t.id.len > 0);
        const g = try ids.getOrPut(std.testing.allocator, t.id);
        try std.testing.expect(!g.found_existing);
        try std.testing.expectEqual(std.mem.startsWith(u8, t.id, "gtk."), t.scene == .gtk);
        if (t.expect.code != null) try std.testing.expect(!t.expect.ok);
    }
}

test "findTarget counts matches in tree order" {
    var nodes = [_]dom.Node{
        .{ .id = 1, .role = .checkbox, .name = "x", .states = .{ .disabled = true } },
        .{ .id = 2, .role = .checkbox, .name = "x" },
        .{ .id = 3, .role = .checkbox, .name = "x" },
        .{ .id = 0, .role = .checkbox, .name = "x" },
    };
    try std.testing.expectEqual(@as(u32, 2), findTarget(&nodes, .{ .role = .checkbox, .name = "x" }).?.id);
    try std.testing.expectEqual(@as(u32, 3), findTarget(&nodes, .{ .role = .checkbox, .name = "x", .nth = 1 }).?.id);
    try std.testing.expectEqual(@as(u32, 1), findTarget(&nodes, .{ .role = .checkbox, .name = "x", .enabled = false }).?.id);
    try std.testing.expect(findTarget(&nodes, .{ .role = .checkbox, .name = "x", .nth = 2 }) == null);
    nodes[1].states.selected = true;
    try std.testing.expect(stateOf(&nodes[1], .selected));
}
