//! Pure tables for the macOS backend: AX role names to `dom.Role`, key names
//! to macOS virtual key codes, modifier flags and number formatting. Nothing
//! here calls the OS, so it compiles and tests on every host.

const std = @import("std");
const dom = @import("../dom.zig");
const backend = @import("../backend.zig");
const safety = @import("../safety.zig");

/// AX roles (`kAX...Role`) that map to a Desktop DOM role.
const roles = std.StaticStringMap(dom.Role).initComptime(.{
    .{ "AXWindow", .window },                  .{ "AXSheet", .dialog },
    .{ "AXDialog", .dialog },                  .{ "AXPopover", .dialog },
    .{ "AXDrawer", .group },                   .{ "AXButton", .button },
    .{ "AXMenuButton", .button },              .{ "AXDisclosureTriangle", .button },
    .{ "AXColorWell", .button },               .{ "AXDockItem", .button },
    .{ "AXLink", .link },                      .{ "AXTextField", .textbox },
    .{ "AXTextArea", .textbox },               .{ "AXSecureTextField", .textbox },
    .{ "AXSearchField", .textbox },            .{ "AXDateField", .textbox },
    .{ "AXTimeField", .textbox },              .{ "AXStaticText", .text },
    .{ "AXHeading", .heading },                .{ "AXCheckBox", .checkbox },
    .{ "AXRadioButton", .radio },              .{ "AXPopUpButton", .combobox },
    .{ "AXComboBox", .combobox },              .{ "AXList", .list },
    .{ "AXBrowser", .list },                   .{ "AXOutline", .tree },
    .{ "AXTable", .table },                    .{ "AXGrid", .table },
    .{ "AXRow", .row },                        .{ "AXCell", .cell },
    .{ "AXMenu", .menu },                      .{ "AXMenuBar", .menubar },
    .{ "AXMenuItem", .menuitem },              .{ "AXMenuBarItem", .menuitem },
    .{ "AXTabGroup", .tablist },               .{ "AXSlider", .slider },
    .{ "AXIncrementor", .spinbutton },         .{ "AXScrollBar", .scrollbar },
    .{ "AXToolbar", .toolbar },                .{ "AXGroup", .group },
    .{ "AXRadioGroup", .group },               .{ "AXSplitGroup", .group },
    .{ "AXScrollArea", .group },               .{ "AXLayoutArea", .group },
    .{ "AXLayoutItem", .group },               .{ "AXImage", .image },
    .{ "AXWebArea", .webarea },                .{ "AXProgressIndicator", .progressbar },
    .{ "AXBusyIndicator", .progressbar },      .{ "AXLevelIndicator", .progressbar },
    .{ "AXRelevanceIndicator", .progressbar },
});

/// AX subroles that refine the role they sit on.
const subroles = std.StaticStringMap(dom.Role).initComptime(.{
    .{ "AXSecureTextField", .textbox },       .{ "AXSearchField", .textbox },
    .{ "AXSwitch", .switch_ },                .{ "AXTabButton", .tab },
    .{ "AXOutlineRow", .treeitem },           .{ "AXDialog", .dialog },
    .{ "AXSystemDialog", .dialog },           .{ "AXApplicationDialog", .dialog },
    .{ "AXApplicationAlertDialog", .dialog }, .{ "AXDocument", .document },
    .{ "AXTextLink", .link },                 .{ "AXContentList", .list },
    .{ "AXDefinitionList", .list },           .{ "AXIncrementArrow", .button },
    .{ "AXDecrementArrow", .button },         .{ "AXIncrementPage", .button },
    .{ "AXDecrementPage", .button },          .{ "AXSortButton", .button },
});

/// Maps an AX role and subrole to a Desktop DOM role. Unknown roles are `.other`.
pub fn roleFor(role: []const u8, subrole: []const u8) dom.Role {
    if (subroles.get(subrole)) |r| return r;
    return roles.get(role) orelse .other;
}

/// Secure text fields never expose their value.
pub fn isPassword(role: []const u8, subrole: []const u8) bool {
    return std.mem.eql(u8, role, "AXSecureTextField") or std.mem.eql(u8, subrole, "AXSecureTextField");
}

/// The role name without the `AX` prefix, for `Node.raw_role`.
pub fn stripAx(role: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, role, "AX")) role[2..] else role;
}

/// Whether reading an element's action names is worth one more round trip.
/// Containers, images and plain text rarely carry an action the model needs,
/// and they are most of a page; a click at their centre still works.
pub fn wantsActions(role: dom.Role) bool {
    return switch (role) {
        .text, .heading, .window, .dialog, .webarea, .document, .toolbar, .list, .table, .tree, .tablist, .menubar, .menu, .scrollbar, .progressbar, .row, .cell, .group, .image => false,
        else => true,
    };
}

/// Roles that always take AXPress in web content, so their action names
/// need not be read.
pub fn alwaysPress(role: dom.Role) bool {
    return switch (role) {
        .button, .link, .checkbox, .radio, .switch_, .tab, .menuitem, .combobox => true,
        else => false,
    };
}

/// Children of these roles are parts of one control (thumbs, arrows, value
/// indicators) and are not walked.
pub fn isLeaf(role: dom.Role) bool {
    return switch (role) {
        .scrollbar, .slider, .progressbar, .spinbutton => true,
        else => false,
    };
}

/// Controls whose label may live in a separate element (AXTitleUIElement).
pub fn wantsLabel(role: dom.Role) bool {
    return switch (role) {
        .textbox, .combobox, .slider, .spinbutton, .checkbox, .radio, .switch_, .list, .table, .tree => true,
        else => false,
    };
}

/// Roles whose AXValue is a CFNumber, so `set_value` sends a number.
pub fn isNumericRole(role: []const u8) bool {
    const numeric = [_][]const u8{ "AXSlider", "AXIncrementor", "AXScrollBar", "AXLevelIndicator", "AXProgressIndicator", "AXCheckBox", "AXRadioButton", "AXValueIndicator", "AXDisclosureTriangle" };
    for (numeric) |r| if (std.mem.eql(u8, r, role)) return true;
    return false;
}

/// Rounds a CGFloat coordinate to whole points, safe for NaN and huge values.
pub fn px(v: f64) i32 {
    if (std.math.isNan(v)) return 0;
    return @intFromFloat(std.math.clamp(@round(v), -1e9, 1e9));
}

/// The overlap of two rectangles, or null when they do not overlap.
pub fn intersect(a: dom.Rect, b: dom.Rect) ?dom.Rect {
    const x0 = @max(a.x, b.x);
    const y0 = @max(a.y, b.y);
    const x1 = @min(@as(i64, a.x) + a.w, @as(i64, b.x) + b.w);
    const y1 = @min(@as(i64, a.y) + a.h, @as(i64, b.y) + b.h);
    if (x1 <= x0 or y1 <= y0) return null;
    return .{ .x = x0, .y = y0, .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
}

/// The app name to report: the localized `display` name, unless the
/// executable at `exe_path` is on the sensitive list and that name is not
/// ("Schlüsselbundverwaltung" is Keychain Access in German). Then the
/// executable name, so masking does not depend on the system language.
pub fn maskName(display: []const u8, exe_path: []const u8) []const u8 {
    const exe = std.fs.path.basenamePosix(exe_path);
    if (exe.len == 0 or safety.isSensitiveApp(display, "", &.{})) return display;
    return if (safety.isSensitiveApp(exe, "", &.{})) exe else display;
}

/// The display a window is on: the one its frame overlaps most, else `main`
/// (no window, or a frame on no display). Input coordinates are checked
/// against it, so a window on a second display must not get the main one.
pub fn displayFor(frame: ?dom.Rect, displays: []const dom.Rect, main: dom.Rect) dom.Rect {
    const f = frame orelse return main;
    var best = main;
    var best_area: i64 = 0;
    for (displays) |d| {
        const c = intersect(f, d) orelse continue;
        const area = @as(i64, c.w) * @as(i64, c.h);
        if (area > best_area) {
            best = d;
            best_area = area;
        }
    }
    return best;
}

/// The smallest rectangle holding both.
pub fn unionRect(a: dom.Rect, b: dom.Rect) dom.Rect {
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    const x1 = @max(@as(i64, a.x) + a.w, @as(i64, b.x) + b.w);
    const y1 = @max(@as(i64, a.y) + a.h, @as(i64, b.y) + b.h);
    return .{ .x = x0, .y = y0, .w = @intCast(@min(x1 - x0, std.math.maxInt(i32))), .h = @intCast(@min(y1 - y0, std.math.maxInt(i32))) };
}

/// Step `s` of `steps` on the way from `a` to `b`.
pub fn lerp(a: i32, b: i32, s: usize, steps: usize) i32 {
    const d = (@as(i64, b) - a) * @as(i64, @intCast(s));
    return @intCast(a + @divTrunc(d, @as(i64, @intCast(steps))));
}

/// A macOS virtual key code (HIToolbox `kVK_*`) and whether the character
/// needs Shift on the US ANSI layout.
pub const Key = struct { code: u16, shift: bool = false };

/// Unshifted characters of the ANSI layout; the index is the key code. Zero
/// bytes mark codes that are not character keys (ISO section, return, tab).
const ansi = "asdfhgzxcv\x00bqweryt123465=97-80]ou[ip\x00lj'k;\\,/nm.\x00 `";
/// Shifted characters and the unshifted characters on the same keys.
const shifted = "~!@#$%^&*()_+{}|:\"<>?";
const unshifted = "`1234567890-=[]\\;',./";

const named = std.StaticStringMap(Key).initComptime(.{
    .{ "enter", Key{ .code = 0x24 } },               .{ "return", Key{ .code = 0x24 } },
    .{ "tab", Key{ .code = 0x30 } },                 .{ "space", Key{ .code = 0x31 } },
    .{ "backspace", Key{ .code = 0x33 } },           .{ "delete", Key{ .code = 0x75 } },
    .{ "del", Key{ .code = 0x75 } },                 .{ "forwarddelete", Key{ .code = 0x75 } },
    .{ "escape", Key{ .code = 0x35 } },              .{ "esc", Key{ .code = 0x35 } },
    .{ "left", Key{ .code = 0x7B } },                .{ "right", Key{ .code = 0x7C } },
    .{ "down", Key{ .code = 0x7D } },                .{ "up", Key{ .code = 0x7E } },
    .{ "arrowleft", Key{ .code = 0x7B } },           .{ "arrowright", Key{ .code = 0x7C } },
    .{ "arrowdown", Key{ .code = 0x7D } },           .{ "arrowup", Key{ .code = 0x7E } },
    .{ "home", Key{ .code = 0x73 } },                .{ "end", Key{ .code = 0x77 } },
    .{ "pageup", Key{ .code = 0x74 } },              .{ "pgup", Key{ .code = 0x74 } },
    .{ "pagedown", Key{ .code = 0x79 } },            .{ "pgdn", Key{ .code = 0x79 } },
    .{ "help", Key{ .code = 0x72 } },                .{ "insert", Key{ .code = 0x72 } },
    .{ "capslock", Key{ .code = 0x39 } },            .{ "fn", Key{ .code = 0x3F } },
    .{ "cmd", Key{ .code = 0x37 } },                 .{ "command", Key{ .code = 0x37 } },
    .{ "super", Key{ .code = 0x37 } },               .{ "meta", Key{ .code = 0x37 } },
    .{ "shift", Key{ .code = 0x38 } },               .{ "alt", Key{ .code = 0x3A } },
    .{ "option", Key{ .code = 0x3A } },              .{ "ctrl", Key{ .code = 0x3B } },
    .{ "control", Key{ .code = 0x3B } },             .{ "volumeup", Key{ .code = 0x48 } },
    .{ "volumedown", Key{ .code = 0x49 } },          .{ "mute", Key{ .code = 0x4A } },
    .{ "plus", Key{ .code = 0x18, .shift = true } }, .{ "minus", Key{ .code = 0x1B } },
    .{ "comma", Key{ .code = 0x2B } },               .{ "period", Key{ .code = 0x2F } },
    .{ "slash", Key{ .code = 0x2C } },               .{ "f1", Key{ .code = 0x7A } },
    .{ "f2", Key{ .code = 0x78 } },                  .{ "f3", Key{ .code = 0x63 } },
    .{ "f4", Key{ .code = 0x76 } },                  .{ "f5", Key{ .code = 0x60 } },
    .{ "f6", Key{ .code = 0x61 } },                  .{ "f7", Key{ .code = 0x62 } },
    .{ "f8", Key{ .code = 0x64 } },                  .{ "f9", Key{ .code = 0x65 } },
    .{ "f10", Key{ .code = 0x6D } },                 .{ "f11", Key{ .code = 0x67 } },
    .{ "f12", Key{ .code = 0x6F } },                 .{ "f13", Key{ .code = 0x69 } },
    .{ "f14", Key{ .code = 0x6B } },                 .{ "f15", Key{ .code = 0x71 } },
    .{ "f16", Key{ .code = 0x6A } },                 .{ "f17", Key{ .code = 0x40 } },
    .{ "f18", Key{ .code = 0x4F } },                 .{ "f19", Key{ .code = 0x50 } },
    .{ "f20", Key{ .code = 0x5A } },
});

/// Layouts (`com.apple.keylayout.` ids) whose keys give the ANSI characters.
const ansi_layouts = [_][]const u8{ "US", "ABC", "USExtended", "USInternational-PC", "Australian" };
/// Layouts whose letters and digits sit on the ANSI keys; punctuation moves.
const qwerty_layouts = [_][]const u8{
    "British",       "British-PC", "Canadian",    "Irish",     "IrishExtended",
    "Dutch",         "Spanish",    "Spanish-ISO", "Swedish",   "Swedish-Pro",
    "Norwegian",     "Danish",     "Finnish",     "Brazilian", "Brazilian-ABNT2",
    "Brazilian-Pro", "Portuguese", "Italian-Pro", "PolishPro",
};

/// The character key `name` (resolved by `keyFor` to `k`) stands for when the
/// layout decides what its key code types: the character asked for, or for
/// a named key ("minus", "Mi_nus", "plus") the ANSI character on its key.
/// Decided by key code, so every spelling `keyFor` accepts is covered. Null
/// for keys every layout keeps in place (enter, arrows, F-keys, space).
pub fn shortcutChar(name: []const u8, k: Key) ?u8 {
    if (k.code >= ansi.len or ansi[k.code] == 0 or ansi[k.code] == ' ') return null;
    if (name.len == 1) return name[0];
    const c = ansi[k.code];
    if (!k.shift) return c;
    const i = std.mem.indexOfScalar(u8, unshifted, c) orelse return std.ascii.toUpper(c);
    return shifted[i];
}

/// Whether a Command, Control or Option shortcut on character `c`, posted
/// with the ANSI key code, reaches that character under the keyboard layout
/// `layout` (an input source id). Unknown layouts (AZERTY, QWERTZ, Dvorak,
/// third-party ones) are not safe: Cmd+A would be Cmd+Q on AZERTY. When the
/// id cannot be read at all (null), the ANSI table is used as before.
pub fn shortcutSafe(layout: ?[]const u8, c: u8) bool {
    const id = layout orelse return true;
    const prefix = "com.apple.keylayout.";
    if (!std.mem.startsWith(u8, id, prefix)) return false;
    const name = id[prefix.len..];
    for (ansi_layouts) |x| if (std.mem.eql(u8, x, name)) return true;
    if (!std.ascii.isAlphanumeric(c)) return false;
    for (qwerty_layouts) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

/// Looks up a key by name (see `backend.Key`): one ASCII character, or a
/// named key in any case, with `_`, `-` and spaces ignored ("Page_Up").
pub fn keyFor(name: []const u8) ?Key {
    if (name.len == 1) return charKey(name[0]);
    var buf: [16]u8 = undefined;
    var n: usize = 0;
    for (name) |c| {
        if (c == '_' or c == '-' or c == ' ') continue;
        if (n == buf.len) return null;
        buf[n] = std.ascii.toLower(c);
        n += 1;
    }
    return named.get(buf[0..n]);
}

fn charKey(c: u8) ?Key {
    if (c == 0) return null;
    if (std.ascii.isUpper(c)) return .{ .code = indexIn(ansi, std.ascii.toLower(c)).?, .shift = true };
    if (indexIn(ansi, c)) |code| return .{ .code = code };
    const i = indexIn(shifted, c) orelse return null;
    return .{ .code = indexIn(ansi, unshifted[i]).?, .shift = true };
}

fn indexIn(s: []const u8, c: u8) ?u16 {
    return @intCast(std.mem.indexOfScalar(u8, s, c) orelse return null);
}

/// `CGEventFlags` masks for the modifiers.
pub const flag_shift: u64 = 0x20000;
pub const flag_control: u64 = 0x40000;
pub const flag_alternate: u64 = 0x80000;
pub const flag_command: u64 = 0x100000;
pub const flag_numpad: u64 = 0x200000;
pub const flag_fn: u64 = 0x800000;

/// Flags a real keyboard sets by itself on a key: Fn on the function and
/// navigation keys, and NumericPad as well on the arrows. Some apps read them.
pub fn keyFlags(code: u16) u64 {
    return switch (code) {
        0x7B...0x7E => flag_fn | flag_numpad,
        0x40, 0x4F, 0x50, 0x5A, 0x60...0x6F, 0x71...0x7A => flag_fn,
        else => 0,
    };
}

/// Whether `open` may be given this URL: web, mail and System Settings
/// links only. Other schemes (file:, ssh:, vnc:, smb:, app handlers) can run
/// a script, open a terminal or mount a share.
pub fn safeUrl(url: []const u8) bool {
    const colon = std.mem.indexOfScalar(u8, url, ':') orelse return false;
    for ([_][]const u8{ "http", "https", "mailto", "x-apple.systempreferences" }) |s| {
        if (std.ascii.eqlIgnoreCase(s, url[0..colon])) return true;
    }
    return false;
}

/// A modifier key to hold during a combination: its key code and flag.
pub const ModKey = struct { code: u16, flag: u64 };

/// The modifier keys of `m` in press order (Command, Control, Option, Shift).
/// Returns how many of `out` are filled.
pub fn modKeys(m: backend.Modifiers, out: *[4]ModKey) usize {
    var n: usize = 0;
    const all = [_]struct { on: bool, key: ModKey }{
        .{ .on = m.super, .key = .{ .code = 0x37, .flag = flag_command } },
        .{ .on = m.ctrl, .key = .{ .code = 0x3B, .flag = flag_control } },
        .{ .on = m.alt, .key = .{ .code = 0x3A, .flag = flag_alternate } },
        .{ .on = m.shift, .key = .{ .code = 0x38, .flag = flag_shift } },
    };
    for (all) |e| {
        if (!e.on) continue;
        out[n] = e.key;
        n += 1;
    }
    return n;
}

/// Formats an AX number value compactly: integers without a fraction, other
/// values with at most two decimals ("0.5", "42", "-3.25").
pub fn formatNumber(v: f64, buf: []u8) []const u8 {
    if (std.math.isNan(v) or std.math.isInf(v)) return "";
    if (v == @trunc(v) and @abs(v) < 1e15) {
        return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(v))}) catch "";
    }
    var s = std.fmt.bufPrint(buf, "{d:.2}", .{v}) catch return "";
    while (s.len > 0 and s[s.len - 1] == '0') s = s[0 .. s.len - 1];
    if (s.len > 0 and s[s.len - 1] == '.') s = s[0 .. s.len - 1];
    return s;
}

test "roleFor maps AX roles and subroles" {
    const t = std.testing;
    try t.expectEqual(dom.Role.button, roleFor("AXButton", ""));
    try t.expectEqual(dom.Role.link, roleFor("AXLink", ""));
    try t.expectEqual(dom.Role.textbox, roleFor("AXTextField", ""));
    try t.expectEqual(dom.Role.textbox, roleFor("AXTextArea", ""));
    try t.expectEqual(dom.Role.text, roleFor("AXStaticText", ""));
    try t.expectEqual(dom.Role.checkbox, roleFor("AXCheckBox", ""));
    try t.expectEqual(dom.Role.switch_, roleFor("AXCheckBox", "AXSwitch"));
    try t.expectEqual(dom.Role.radio, roleFor("AXRadioButton", ""));
    try t.expectEqual(dom.Role.tab, roleFor("AXRadioButton", "AXTabButton"));
    try t.expectEqual(dom.Role.combobox, roleFor("AXPopUpButton", ""));
    try t.expectEqual(dom.Role.combobox, roleFor("AXComboBox", ""));
    try t.expectEqual(dom.Role.list, roleFor("AXList", ""));
    try t.expectEqual(dom.Role.tree, roleFor("AXOutline", ""));
    try t.expectEqual(dom.Role.row, roleFor("AXRow", ""));
    try t.expectEqual(dom.Role.treeitem, roleFor("AXRow", "AXOutlineRow"));
    try t.expectEqual(dom.Role.cell, roleFor("AXCell", ""));
    try t.expectEqual(dom.Role.menu, roleFor("AXMenu", ""));
    try t.expectEqual(dom.Role.menubar, roleFor("AXMenuBar", ""));
    try t.expectEqual(dom.Role.menuitem, roleFor("AXMenuItem", ""));
    try t.expectEqual(dom.Role.tablist, roleFor("AXTabGroup", ""));
    try t.expectEqual(dom.Role.table, roleFor("AXTable", ""));
    try t.expectEqual(dom.Role.slider, roleFor("AXSlider", ""));
    try t.expectEqual(dom.Role.toolbar, roleFor("AXToolbar", ""));
    try t.expectEqual(dom.Role.group, roleFor("AXGroup", ""));
    try t.expectEqual(dom.Role.group, roleFor("AXScrollArea", ""));
    try t.expectEqual(dom.Role.image, roleFor("AXImage", ""));
    try t.expectEqual(dom.Role.webarea, roleFor("AXWebArea", ""));
    try t.expectEqual(dom.Role.heading, roleFor("AXHeading", ""));
    try t.expectEqual(dom.Role.dialog, roleFor("AXSheet", ""));
    try t.expectEqual(dom.Role.dialog, roleFor("AXWindow", "AXDialog"));
    try t.expectEqual(dom.Role.window, roleFor("AXWindow", "AXStandardWindow"));
    try t.expectEqual(dom.Role.document, roleFor("AXGroup", "AXDocument"));
    try t.expectEqual(dom.Role.textbox, roleFor("AXTextField", "AXSecureTextField"));
    try t.expectEqual(dom.Role.other, roleFor("AXSplitter", ""));
    try t.expectEqual(dom.Role.other, roleFor("", ""));
    try t.expect(isPassword("AXTextField", "AXSecureTextField"));
    try t.expect(isPassword("AXSecureTextField", ""));
    try t.expect(!isPassword("AXTextField", "AXSearchField"));
    try t.expectEqualStrings("Splitter", stripAx("AXSplitter"));
}

test "keyFor covers the ANSI layout and named keys" {
    const t = std.testing;
    const expectKey = struct {
        fn f(name: []const u8, code: u16, shift: bool) !void {
            const k = keyFor(name) orelse return error.TestUnexpectedResult;
            try t.expectEqual(code, k.code);
            try t.expectEqual(shift, k.shift);
        }
    }.f;
    try expectKey("a", 0x00, false);
    try expectKey("s", 0x01, false);
    try expectKey("z", 0x06, false);
    try expectKey("b", 0x0B, false);
    try expectKey("q", 0x0C, false);
    try expectKey("t", 0x11, false);
    try expectKey("o", 0x1F, false);
    try expectKey("l", 0x25, false);
    try expectKey("m", 0x2E, false);
    try expectKey("1", 0x12, false);
    try expectKey("5", 0x17, false);
    try expectKey("6", 0x16, false);
    try expectKey("9", 0x19, false);
    try expectKey("0", 0x1D, false);
    try expectKey("=", 0x18, false);
    try expectKey("-", 0x1B, false);
    try expectKey("]", 0x1E, false);
    try expectKey("[", 0x21, false);
    try expectKey("'", 0x27, false);
    try expectKey(";", 0x29, false);
    try expectKey("\\", 0x2A, false);
    try expectKey(",", 0x2B, false);
    try expectKey("/", 0x2C, false);
    try expectKey(".", 0x2F, false);
    try expectKey("`", 0x32, false);
    try expectKey(" ", 0x31, false);
    try expectKey("A", 0x00, true);
    try expectKey("!", 0x12, true);
    try expectKey("?", 0x2C, true);
    try expectKey("~", 0x32, true);
    try expectKey("\"", 0x27, true);
    try expectKey("_", 0x1B, true);
    try expectKey("enter", 0x24, false);
    try expectKey("Return", 0x24, false);
    try expectKey("tab", 0x30, false);
    try expectKey("space", 0x31, false);
    try expectKey("backspace", 0x33, false);
    try expectKey("delete", 0x75, false);
    try expectKey("escape", 0x35, false);
    try expectKey("up", 0x7E, false);
    try expectKey("down", 0x7D, false);
    try expectKey("left", 0x7B, false);
    try expectKey("right", 0x7C, false);
    try expectKey("home", 0x73, false);
    try expectKey("end", 0x77, false);
    try expectKey("Page_Up", 0x74, false);
    try expectKey("pagedown", 0x79, false);
    try expectKey("f1", 0x7A, false);
    try expectKey("F5", 0x60, false);
    try expectKey("f12", 0x6F, false);
    try expectKey("plus", 0x18, true);
    try t.expect(keyFor("") == null);
    try t.expect(keyFor("nosuchkey") == null);
    try t.expect(keyFor("\x00") == null);
    try t.expect(keyFor("é") == null);
    // Every printable ASCII character has a key.
    var c: u8 = 0x20;
    while (c < 0x7F) : (c += 1) try t.expect(keyFor(&.{c}) != null);
}

test "modKeys orders and flags modifiers" {
    var out: [4]ModKey = undefined;
    const n = modKeys(.{ .shift = true, .super = true }, &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqual(@as(u16, 0x37), out[0].code);
    try std.testing.expectEqual(flag_command, out[0].flag);
    try std.testing.expectEqual(@as(u16, 0x38), out[1].code);
    try std.testing.expectEqual(@as(usize, 0), modKeys(.{}, &out));
}

test "formatNumber" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("42", formatNumber(42, &buf));
    try std.testing.expectEqualStrings("-3", formatNumber(-3, &buf));
    try std.testing.expectEqualStrings("0.5", formatNumber(0.5, &buf));
    try std.testing.expectEqualStrings("0.33", formatNumber(1.0 / 3.0, &buf));
    try std.testing.expectEqualStrings("", formatNumber(std.math.nan(f64), &buf));
}

test "geometry helpers" {
    const t = std.testing;
    try t.expectEqual(@as(i32, 3), px(2.6));
    try t.expectEqual(@as(i32, 0), px(std.math.nan(f64)));
    try t.expectEqual(@as(i32, 1_000_000_000), px(1e300));
    const r = intersect(.{ .x = 0, .y = 0, .w = 100, .h = 100 }, .{ .x = 50, .y = -10, .w = 100, .h = 30 }).?;
    try t.expectEqual(dom.Rect{ .x = 50, .y = 0, .w = 50, .h = 20 }, r);
    try t.expect(intersect(.{ .x = 0, .y = 0, .w = 10, .h = 10 }, .{ .x = 10, .y = 0, .w = 5, .h = 5 }) == null);
    const u = unionRect(.{ .x = 0, .y = 0, .w = 1440, .h = 900 }, .{ .x = -1920, .y = 0, .w = 1920, .h = 1080 });
    try t.expectEqual(dom.Rect{ .x = -1920, .y = 0, .w = 3360, .h = 1080 }, u);
    try t.expectEqual(@as(i32, 10), lerp(10, 300, 0, 12));
    try t.expectEqual(@as(i32, 300), lerp(10, 300, 12, 12));
    try t.expectEqual(@as(i32, 155), lerp(10, 300, 6, 12));
    try t.expect(isNumericRole("AXSlider"));
    try t.expect(!isNumericRole("AXTextField"));
}

test "wantsActions and isLeaf" {
    try std.testing.expect(wantsActions(.button));
    try std.testing.expect(wantsActions(.link));
    try std.testing.expect(!wantsActions(.text));
    try std.testing.expect(!wantsActions(.group));
    try std.testing.expect(isLeaf(.scrollbar));
    try std.testing.expect(!isLeaf(.group));
    try std.testing.expect(alwaysPress(.link));
    try std.testing.expect(alwaysPress(.combobox));
    try std.testing.expect(!alwaysPress(.textbox));
    try std.testing.expect(!alwaysPress(.group));
}

test "keyFlags match what a keyboard sends" {
    const t = std.testing;
    try t.expectEqual(flag_fn | flag_numpad, keyFlags(keyFor("up").?.code));
    try t.expectEqual(flag_fn | flag_numpad, keyFlags(keyFor("left").?.code));
    try t.expectEqual(flag_fn, keyFlags(keyFor("home").?.code));
    try t.expectEqual(flag_fn, keyFlags(keyFor("pagedown").?.code));
    try t.expectEqual(flag_fn, keyFlags(keyFor("delete").?.code));
    try t.expectEqual(flag_fn, keyFlags(keyFor("f1").?.code));
    try t.expectEqual(flag_fn, keyFlags(keyFor("f15").?.code));
    try t.expectEqual(flag_fn, keyFlags(keyFor("f20").?.code));
    try t.expectEqual(@as(u64, 0), keyFlags(keyFor("a").?.code));
    try t.expectEqual(@as(u64, 0), keyFlags(keyFor("enter").?.code));
    try t.expectEqual(@as(u64, 0), keyFlags(keyFor("backspace").?.code));
    try t.expectEqual(@as(u64, 0), keyFlags(keyFor("escape").?.code));
}

test "safeUrl passes web and mail links only" {
    const t = std.testing;
    try t.expect(safeUrl("https://example.com/a?b=c"));
    try t.expect(safeUrl("HTTP://example.com"));
    try t.expect(safeUrl("mailto:a@b.c"));
    try t.expect(safeUrl("x-apple.systempreferences:com.apple.preference.security"));
    try t.expect(!safeUrl("file:///Users/me/Downloads/run.command"));
    try t.expect(!safeUrl("ssh://host"));
    try t.expect(!safeUrl("vnc://host"));
    try t.expect(!safeUrl("smb://host/share"));
    try t.expect(!safeUrl("/Applications/Calculator.app"));
    try t.expect(!safeUrl("example.com"));
    try t.expect(!safeUrl(""));
    try t.expect(!safeUrl("https"));
}

test "the screen is the display the window is on" {
    const t = std.testing;
    const main: dom.Rect = .{ .x = 0, .y = 0, .w = 1440, .h = 900 };
    const ext: dom.Rect = .{ .x = 1440, .y = 0, .w = 2560, .h = 1440 };
    const both = [_]dom.Rect{ main, ext };
    try t.expectEqual(ext, displayFor(.{ .x = 2000, .y = 100, .w = 800, .h = 600 }, &both, main));
    // Straddling: the display with more of the window wins.
    try t.expectEqual(ext, displayFor(.{ .x = 1300, .y = 100, .w = 800, .h = 600 }, &both, main));
    try t.expectEqual(main, displayFor(.{ .x = 100, .y = 100, .w = 800, .h = 600 }, &both, main));
    try t.expectEqual(main, displayFor(null, &both, main));
    try t.expectEqual(main, displayFor(.{ .x = -5000, .y = 0, .w = 10, .h = 10 }, &both, main));
}

test "sensitive apps are named by their executable on any language" {
    const t = std.testing;
    const kc = "/System/Applications/Utilities/Keychain Access.app/Contents/MacOS/Keychain Access";
    try t.expectEqualStrings("Keychain Access", maskName("Schlüsselbundverwaltung", kc));
    try t.expectEqualStrings("Passwords", maskName("Passwörter", "/System/Applications/Passwords.app/Contents/MacOS/Passwords"));
    try t.expect(safety.isSensitiveApp(maskName("Trousseau d’accès", kc), "", &.{}));
    // Other apps keep their localized name; so does an unreadable path.
    try t.expectEqualStrings("Notizen", maskName("Notizen", "/System/Applications/Notes.app/Contents/MacOS/Notes"));
    try t.expectEqualStrings("Schlüsselbundverwaltung", maskName("Schlüsselbundverwaltung", ""));
    try t.expectEqualStrings("1Password", maskName("1Password", "/Applications/1Password.app/Contents/MacOS/1Password"));
}

test "shortcuts are refused on layouts that move the ANSI keys" {
    const t = std.testing;
    try t.expect(shortcutSafe("com.apple.keylayout.US", 'a'));
    try t.expect(shortcutSafe("com.apple.keylayout.ABC", '='));
    try t.expect(shortcutSafe("com.apple.keylayout.British", 'z'));
    try t.expect(shortcutSafe("com.apple.keylayout.Swedish-Pro", 'W'));
    try t.expect(!shortcutSafe("com.apple.keylayout.British", '/'));
    // AZERTY: the ANSI "a" key types q, so Cmd+A would quit the app.
    try t.expect(!shortcutSafe("com.apple.keylayout.French", 'a'));
    try t.expect(!shortcutSafe("com.apple.keylayout.German", 'z'));
    try t.expect(!shortcutSafe("com.apple.keylayout.Dvorak", 'w'));
    try t.expect(!shortcutSafe("org.sil.ukelele.keyboardlayout.x", 'a'));
    try t.expect(shortcutSafe(null, 'a'));
    try t.expectEqual(@as(?u8, 'a'), shortcutChar("a", keyFor("a").?));
    try t.expectEqual(@as(?u8, 'A'), shortcutChar("A", keyFor("A").?));
    try t.expectEqual(@as(?u8, '@'), shortcutChar("@", keyFor("@").?));
    try t.expectEqual(@as(?u8, '-'), shortcutChar("Minus", keyFor("Minus").?));
    // Every spelling keyFor accepts is checked, not only the plain name.
    try t.expectEqual(@as(?u8, '-'), shortcutChar("mi_nus", keyFor("mi_nus").?));
    try t.expectEqual(@as(?u8, '.'), shortcutChar("Period ", keyFor("Period ").?));
    try t.expectEqual(@as(?u8, '+'), shortcutChar("plus", keyFor("plus").?));
    try t.expect(!shortcutSafe("com.apple.keylayout.British", shortcutChar("com-ma", keyFor("com-ma").?).?));
    try t.expectEqual(@as(?u8, null), shortcutChar("enter", keyFor("enter").?));
    try t.expectEqual(@as(?u8, null), shortcutChar(" ", keyFor(" ").?));
    try t.expectEqual(@as(?u8, null), shortcutChar("space", keyFor("space").?));
    try t.expectEqual(@as(?u8, null), shortcutChar("f5", keyFor("f5").?));
}
