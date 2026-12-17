//! AT-SPI 2 bindings for the Linux backend: libatspi, libgobject and libglib
//! opened with `std.DynLib` on first use. Signatures and enum values follow
//! `/usr/include/at-spi-2.0/atspi` (at-spi2-core 2.52); the enums have been
//! stable since 2.0 apart from new roles appended at the end.

const std = @import("std");
const dom = @import("../dom.zig");
const dl = @import("linux_dl.zig");

/// An `AtspiAccessible`. Every AT-SPI interface (`AtspiAction`,
/// `AtspiComponent`, ...) is the same GObject, so one opaque type serves all.
pub const Acc = opaque {};
pub const StateSet = opaque {};
pub const GError = extern struct { domain: u32, code: c_int, message: ?[*:0]const u8 };
pub const Err = ?*GError;
pub const Rect = extern struct { x: c_int, y: c_int, width: c_int, height: c_int };

const Str = ?[*:0]u8;

pub const Fns = struct {
    atspi_init: *const fn () callconv(.c) c_int,
    atspi_get_desktop: *const fn (c_int) callconv(.c) ?*Acc,
    atspi_set_timeout: ?*const fn (c_int, c_int) callconv(.c) void,
    atspi_role_get_name: ?*const fn (c_int) callconv(.c) Str,
    atspi_accessible_get_name: *const fn (*Acc, *Err) callconv(.c) Str,
    atspi_accessible_get_description: *const fn (*Acc, *Err) callconv(.c) Str,
    atspi_accessible_get_role: *const fn (*Acc, *Err) callconv(.c) c_int,
    atspi_accessible_get_role_name: *const fn (*Acc, *Err) callconv(.c) Str,
    atspi_accessible_get_child_count: *const fn (*Acc, *Err) callconv(.c) c_int,
    atspi_accessible_get_child_at_index: *const fn (*Acc, c_int, *Err) callconv(.c) ?*Acc,
    atspi_accessible_get_index_in_parent: *const fn (*Acc, *Err) callconv(.c) c_int,
    atspi_accessible_get_parent: *const fn (*Acc, *Err) callconv(.c) ?*Acc,
    atspi_accessible_get_process_id: *const fn (*Acc, *Err) callconv(.c) c_uint,
    atspi_accessible_get_state_set: *const fn (*Acc) callconv(.c) ?*StateSet,
    atspi_accessible_get_action_iface: *const fn (*Acc) callconv(.c) ?*Acc,
    atspi_accessible_get_component_iface: *const fn (*Acc) callconv(.c) ?*Acc,
    atspi_accessible_get_text_iface: *const fn (*Acc) callconv(.c) ?*Acc,
    atspi_accessible_get_editable_text_iface: *const fn (*Acc) callconv(.c) ?*Acc,
    atspi_accessible_get_value_iface: *const fn (*Acc) callconv(.c) ?*Acc,
    atspi_accessible_get_selection_iface: *const fn (*Acc) callconv(.c) ?*Acc,
    atspi_state_set_contains: *const fn (*StateSet, c_int) callconv(.c) c_int,
    atspi_action_get_n_actions: *const fn (*Acc, *Err) callconv(.c) c_int,
    atspi_action_get_action_name: *const fn (*Acc, c_int, *Err) callconv(.c) Str,
    atspi_action_do_action: *const fn (*Acc, c_int, *Err) callconv(.c) c_int,
    atspi_component_get_extents: *const fn (*Acc, c_int, *Err) callconv(.c) ?*Rect,
    atspi_component_grab_focus: *const fn (*Acc, *Err) callconv(.c) c_int,
    /// Since at-spi2-core 2.30.
    atspi_component_scroll_to: ?*const fn (*Acc, c_int, *Err) callconv(.c) c_int,
    atspi_text_get_text: *const fn (*Acc, c_int, c_int, *Err) callconv(.c) Str,
    atspi_editable_text_set_text_contents: *const fn (*Acc, [*:0]const u8, *Err) callconv(.c) c_int,
    atspi_value_get_current_value: *const fn (*Acc, *Err) callconv(.c) f64,
    atspi_value_set_current_value: *const fn (*Acc, f64, *Err) callconv(.c) c_int,
    atspi_selection_select_child: *const fn (*Acc, c_int, *Err) callconv(.c) c_int,
    /// Exported but private: the accessible for a bus name and object path,
    /// with a new reference. Used by the bulk read; optional.
    _atspi_ref_accessible: ?*const fn ([*:0]const u8, [*:0]const u8) callconv(.c) ?*Acc,
    g_free: *const fn (?*anyopaque) callconv(.c) void,
    g_clear_error: *const fn (*Err) callconv(.c) void,
    g_object_ref: *const fn (*anyopaque) callconv(.c) ?*anyopaque,
    g_object_unref: *const fn (*anyopaque) callconv(.c) void,

    /// Drops a reference to an accessible or state set.
    pub fn unref(f: *const Fns, p: anytype) void {
        f.g_object_unref(@ptrCast(p));
    }

    /// True when `obj` implements the interface `get` asks for. libatspi
    /// caches an object's interface list, so this is one D-Bus call per
    /// object at most.
    pub fn has(f: *const Fns, get: *const fn (*Acc) callconv(.c) ?*Acc, obj: *Acc) bool {
        const i = get(obj) orelse return false;
        f.unref(i);
        return true;
    }

    /// Clears `err`, reporting whether one was set.
    pub fn failed(f: *const Fns, err: *Err) bool {
        if (err.* == null) return false;
        f.g_clear_error(err);
        return true;
    }

    /// Takes a string libatspi returned (transfer full) into `out`, which
    /// frees it later. Errors become an empty string.
    pub fn take(f: *const Fns, out: *Owned, s: Str, err: *Err) []const u8 {
        _ = f.failed(err);
        out.put(s);
        return if (s) |p| std.mem.span(p) else "";
    }
};

// The instance structs below mirror the public headers atspi-object.h and
// atspi-application.h (unchanged since at-spi2-core 2.0).
const GObject = extern struct { instance: ?*anyopaque, ref_count: c_uint, qdata: ?*anyopaque };
const Object = extern struct { parent: GObject, app: ?*const Application, path: ?[*:0]const u8 };
const Application = extern struct { parent: GObject, hash: ?*anyopaque, bus_name: ?[*:0]const u8, bus: ?*anyopaque };

/// The D-Bus object path of an accessible.
pub fn pathOf(obj: *Acc) ?[:0]const u8 {
    const o: *const Object = @ptrCast(@alignCast(obj));
    return if (o.path) |p| std.mem.span(p) else null;
}

/// The bus name of an accessible's application and the D-Bus connection
/// libatspi uses for it (peer-to-peer when the app offered one).
pub fn busOf(obj: *Acc) ?struct { name: [*:0]const u8, conn: *anyopaque } {
    const o: *const Object = @ptrCast(@alignCast(obj));
    const app = o.app orelse return null;
    return .{ .name = app.bus_name orelse return null, .conn = app.bus orelse return null };
}

/// Up to four strings from libatspi, released together with `g_free`.
pub const Owned = struct {
    items: [4]Str = @splat(null),
    n: usize = 0,

    pub fn put(o: *Owned, s: Str) void {
        if (s == null) return;
        std.debug.assert(o.n < o.items.len);
        o.items[o.n] = s;
        o.n += 1;
    }

    pub fn free(o: *Owned, f: *const Fns) void {
        for (o.items[0..o.n]) |s| f.g_free(@ptrCast(s));
        o.n = 0;
    }
};

var lib_state: enum { untried, ok, missing } = .untried;
var lib_fns: Fns = undefined;

/// The AT-SPI function table, loaded on first use. Null when libatspi or
/// GLib is not installed.
pub fn load() ?*const Fns {
    switch (lib_state) {
        .ok => return &lib_fns,
        .missing => return null,
        .untried => {},
    }
    lib_state = .missing;
    var libs: [3]std.DynLib = undefined;
    libs[0] = dl.open(&.{ "libatspi.so.0", "libatspi.so" }) orelse return null;
    libs[1] = dl.open(&.{ "libgobject-2.0.so.0", "libgobject-2.0.so" }) orelse return null;
    libs[2] = dl.open(&.{ "libglib-2.0.so.0", "libglib-2.0.so" }) orelse return null;
    lib_fns = dl.bind(Fns, &libs) orelse return null;
    lib_state = .ok;
    return &lib_fns;
}

/// `AtspiStateType` values used here.
pub const State = struct {
    pub const active = 1;
    pub const checked = 4;
    pub const defunct = 6;
    pub const editable = 7;
    pub const enabled = 8;
    pub const expandable = 9;
    pub const expanded = 10;
    pub const focusable = 11;
    pub const focused = 12;
    pub const pressed = 20;
    pub const selectable = 22;
    pub const selected = 23;
    pub const showing = 25;
    pub const visible = 30;
    pub const manages_descendants = 31;
    pub const checkable = 41;
    pub const read_only = 43;
};

pub const coord_screen = 0; // ATSPI_COORD_TYPE_SCREEN
pub const scroll_anywhere = 6; // ATSPI_SCROLL_ANYWHERE

/// `AtspiRole` values the backend maps or tests. Others pass through as
/// `.other` with their AT-SPI role name.
pub const Role = enum(c_int) {
    alert = 2,
    animation = 3,
    check_box = 7,
    check_menu_item = 8,
    color_chooser = 9,
    column_header = 10,
    combo_box = 11,
    dial = 15,
    dialog = 16,
    file_chooser = 19,
    filler = 20,
    font_chooser = 22,
    frame = 23,
    html_container = 25,
    icon = 26,
    image = 27,
    internal_frame = 28,
    label = 29,
    layered_pane = 30,
    list = 31,
    list_item = 32,
    menu = 33,
    menu_bar = 34,
    menu_item = 35,
    option_pane = 36,
    page_tab = 37,
    page_tab_list = 38,
    panel = 39,
    password_text = 40,
    popup_menu = 41,
    progress_bar = 42,
    push_button = 43,
    radio_button = 44,
    radio_menu_item = 45,
    root_pane = 46,
    row_header = 47,
    scroll_bar = 48,
    scroll_pane = 49,
    slider = 51,
    spin_button = 52,
    split_pane = 53,
    status_bar = 54,
    table = 55,
    table_cell = 56,
    table_column_header = 57,
    table_row_header = 58,
    tearoff_menu_item = 59,
    terminal = 60,
    text = 61,
    toggle_button = 62,
    tool_bar = 63,
    tree = 65,
    tree_table = 66,
    viewport = 68,
    window = 69,
    extended = 70,
    header = 71,
    footer = 72,
    paragraph = 73,
    application = 75,
    editbar = 77,
    embedded = 78,
    entry = 79,
    caption = 81,
    document_frame = 82,
    heading = 83,
    section = 85,
    form = 87,
    link = 88,
    table_row = 90,
    tree_item = 91,
    document_spreadsheet = 92,
    document_presentation = 93,
    document_text = 94,
    document_web = 95,
    document_email = 96,
    list_box = 98,
    grouping = 99,
    image_map = 100,
    info_bar = 102,
    level_bar = 103,
    block_quote = 105,
    article = 109,
    landmark = 110,
    static = 116,
    push_button_menu = 129,
    /// Since at-spi2-core 2.56.
    switch_ = 130,
    _,

    pub fn of(r: c_int) Role {
        return @fromBackingInt(@intCast(r));
    }

    /// Maps an AT-SPI role to the Desktop DOM role.
    pub fn toDom(r: Role, editable: bool) dom.Role {
        return switch (r) {
            .frame, .window => .window,
            .dialog, .alert, .file_chooser, .color_chooser, .font_chooser => .dialog,
            .push_button, .push_button_menu, .toggle_button => .button,
            .link => .link,
            .entry, .password_text, .editbar, .terminal => .textbox,
            .text => if (editable) .textbox else .text,
            .label, .static, .caption, .paragraph => .text,
            .heading => .heading,
            .check_box => .checkbox,
            .switch_ => .switch_,
            .radio_button => .radio,
            .combo_box => .combobox,
            .list, .list_box => .list,
            .list_item => .listitem,
            .menu, .popup_menu => .menu,
            .menu_bar => .menubar,
            .menu_item, .check_menu_item, .radio_menu_item, .tearoff_menu_item => .menuitem,
            .page_tab => .tab,
            .page_tab_list => .tablist,
            .table, .tree_table => .table,
            .table_row => .row,
            .table_cell, .column_header, .row_header, .table_column_header, .table_row_header => .cell,
            .tree => .tree,
            .tree_item => .treeitem,
            .slider, .dial => .slider,
            .spin_button => .spinbutton,
            .scroll_bar => .scrollbar,
            .tool_bar => .toolbar,
            .panel, .filler, .grouping, .section, .form, .landmark, .article, .block_quote, .scroll_pane, .viewport, .split_pane, .layered_pane, .root_pane, .option_pane, .internal_frame, .header, .footer, .status_bar, .info_bar, .embedded => .group,
            .image, .icon, .animation, .image_map => .image,
            .progress_bar, .level_bar => .progressbar,
            .document_frame, .document_text, .document_spreadsheet, .document_presentation, .document_email => .document,
            .document_web, .html_container => .webarea,
            else => .other,
        };
    }

    /// Roles whose state can be checked; their press action toggles.
    pub fn checkable(r: Role) bool {
        return switch (r) {
            .check_box, .radio_button, .toggle_button, .switch_, .check_menu_item, .radio_menu_item => true,
            else => false,
        };
    }

    /// Roles whose Action interface always includes a press-like action.
    pub fn pressable(r: Role) bool {
        return switch (r) {
            .push_button, .push_button_menu, .toggle_button, .switch_, .check_box, .radio_button, .menu_item, .check_menu_item, .radio_menu_item, .link, .combo_box => true,
            else => false,
        };
    }

    /// Rows and cells of lists, tables and trees.
    pub fn item(r: Role) bool {
        return switch (r) {
            .list_item, .table_cell, .table_row, .tree_item => true,
            else => false,
        };
    }

    /// Roles whose Value interface holds the element's value.
    pub fn ranged(r: Role) bool {
        return switch (r) {
            .slider, .dial, .spin_button, .scroll_bar, .progress_bar, .level_bar => true,
            else => false,
        };
    }

    /// Roles whose Text interface holds a value distinct from the name.
    pub fn textual(r: Role) bool {
        return switch (r) {
            .entry, .text, .editbar, .terminal, .combo_box, .spin_button, .document_text => true,
            else => false,
        };
    }

    /// Top-level transient windows (menus, popovers) shown above the front window.
    pub fn popup(r: Role) bool {
        return switch (r) {
            .window, .menu, .popup_menu => true,
            else => false,
        };
    }
};

/// What an AT-SPI action name does, by the names GTK, Qt, Firefox and
/// Chromium use.
pub const ActionKind = enum { press, toggle, expand, menu, focus, other };

pub fn actionKind(name: []const u8) ActionKind {
    const table = [_]struct { []const u8, ActionKind }{
        .{ "click", .press },               .{ "press", .press },
        .{ "activate", .press },            .{ "jump", .press },
        .{ "open", .press },                .{ "invoke", .press },
        .{ "toggle", .toggle },             .{ "expand or contract", .expand },
        .{ "expand or collapse", .expand }, .{ "expand", .expand },
        .{ "collapse", .expand },           .{ "showmenu", .menu },
        .{ "show menu", .menu },            .{ "menu", .menu },
        .{ "popup", .menu },                .{ "context menu", .menu },
        .{ "setfocus", .focus },
    };
    for (table) |e| if (std.ascii.eqlIgnoreCase(name, e[0])) return e[1];
    return .other;
}

test "role and action mapping" {
    try std.testing.expectEqual(dom.Role.button, Role.of(43).toDom(false));
    try std.testing.expectEqual(dom.Role.textbox, Role.of(61).toDom(true));
    try std.testing.expectEqual(dom.Role.text, Role.of(61).toDom(false));
    try std.testing.expectEqual(dom.Role.other, Role.of(50).toDom(false)); // separator
    try std.testing.expectEqual(dom.Role.other, Role.of(500).toDom(false));
    try std.testing.expectEqual(dom.Role.switch_, Role.of(130).toDom(false));
    try std.testing.expectEqual(ActionKind.press, actionKind("Click"));
    try std.testing.expectEqual(ActionKind.expand, actionKind("expand or contract"));
    try std.testing.expectEqual(ActionKind.menu, actionKind("ShowMenu"));
    try std.testing.expectEqual(ActionKind.other, actionKind("increase"));
}
