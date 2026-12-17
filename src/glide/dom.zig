//! The Desktop DOM: what the model reads instead of a screenshot.
//!
//! A platform backend walks its accessibility tree and adds one `Node` per
//! useful element through `Builder`. The engine then gives each node a stable
//! id (`e12`) that survives later snapshots when the element is the same, and
//! renders the compact text form:
//!
//! ```text
//! APP: Safari - "Invoice Q4" [1440x900]
//! [e1] button "Share" @1280,44 [press]
//! [e2] textbox "Page title" ="Invoice Q4" @320,180 [set,focus] focused
//! ```
//!
//! After the first snapshot, `diff` sends only `+` added, `-` removed and `~`
//! changed lines, which keeps a step at tens of tokens.

const std = @import("std");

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

    pub fn centerX(r: Rect) i32 {
        return r.x + @divTrunc(r.w, 2);
    }
    pub fn centerY(r: Rect) i32 {
        return r.y + @divTrunc(r.h, 2);
    }
    pub fn isEmpty(r: Rect) bool {
        return r.w <= 0 or r.h <= 0;
    }
};

/// One element. Strings are owned by the snapshot's arena.
pub const Node = struct {
    /// Stable id shown as `e<id>`. Assigned by `Snapshot.assignIds`; 0 until then.
    id: u32 = 0,
    /// Index of the parent node in `Snapshot.nodes`, or null for a root.
    parent: ?u32 = null,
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
};

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    nodes: std.ArrayList(Node) = .empty,
    app: []const u8 = "",
    window: []const u8 = "",
    pid: i64 = 0,
    screen: Rect = .{},
    backend: []const u8 = "",
    /// True when the focused app is on the sensitive list and its content was
    /// masked before anything left the engine (see `safety.zig`).
    masked: bool = false,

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

    /// Finds a node by its stable id.
    pub fn byId(s: *const Snapshot, id: u32) ?*const Node {
        for (s.nodes.items) |*n| if (n.id == id) return n;
        return null;
    }
};

/// Used by backends while they walk a tree. Copies strings into the arena,
/// trims whitespace, caps lengths and enforces the node budget.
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
        n.raw_role = try b.dupe(a, node.raw_role, 40);
        n.name = try b.dupe(a, node.name, b.max_text);
        n.value = try b.dupe(a, node.value, b.max_text);
        n.description = try b.dupe(a, node.description, b.max_text);
        n.id = 0;
        try b.snap.nodes.append(a, n);
        return @intCast(b.snap.nodes.items.len - 1);
    }

    pub fn full(b: *const Builder) bool {
        return b.snap.nodes.items.len >= b.max_nodes;
    }

    fn dupe(_: *Builder, a: std.mem.Allocator, s: []const u8, cap: usize) error{OutOfMemory}![]const u8 {
        const t = std.mem.trim(u8, s, " \t\r\n");
        return a.dupe(u8, truncateUtf8(t, cap));
    }
};

/// Cuts `s` to at most `cap` bytes without splitting a UTF-8 sequence.
pub fn truncateUtf8(s: []const u8, cap: usize) []const u8 {
    if (s.len <= cap) return s;
    var end = cap;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

// The rest of this file (stable ids, pruning, the compact text form and
// diffs) is filled in by the core implementation; see the task brief in
// `docs/glide-engine.md`.

test "truncateUtf8 keeps sequences whole" {
    try std.testing.expectEqualStrings("ab", truncateUtf8("ab\xc3\xa9", 3));
    try std.testing.expectEqualStrings("ab\xc3\xa9", truncateUtf8("ab\xc3\xa9", 4));
}
