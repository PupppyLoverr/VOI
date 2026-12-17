//! Pure tables and conversions for the Windows backend: UI Automation control
//! types to roles, key names to virtual-key codes, UTF-16 text, SendInput
//! coordinates and a few string rules. Nothing here calls Windows, so the
//! tests run on every host.

const std = @import("std");
const dom = @import("../dom.zig");

pub const RoleInfo = struct { role: dom.Role, raw: []const u8 };

/// Maps a UIA control type id (UIA_ButtonControlTypeId = 50000 ...
/// UIA_AppBarControlTypeId = 50040) to a role. `raw` is the UIA name, kept as
/// `Node.raw_role` when `role` is `.other`.
pub fn controlTypeRole(id: i32) RoleInfo {
    const i = id - 50000;
    if (i < 0 or i >= control_types.len) return .{ .role = .other, .raw = "unknown" };
    return control_types[@intCast(i)];
}

/// Indexed by control type id - 50000, in UIAutomationClient.h order.
const control_types = [_]RoleInfo{
    .{ .role = .button, .raw = "button" },
    .{ .role = .other, .raw = "calendar" },
    .{ .role = .checkbox, .raw = "checkbox" },
    .{ .role = .combobox, .raw = "combobox" },
    .{ .role = .textbox, .raw = "edit" },
    .{ .role = .link, .raw = "hyperlink" },
    .{ .role = .image, .raw = "image" },
    .{ .role = .listitem, .raw = "listitem" },
    .{ .role = .list, .raw = "list" },
    .{ .role = .menu, .raw = "menu" },
    .{ .role = .menubar, .raw = "menubar" }, // 50010
    .{ .role = .menuitem, .raw = "menuitem" },
    .{ .role = .progressbar, .raw = "progressbar" },
    .{ .role = .radio, .raw = "radiobutton" },
    .{ .role = .scrollbar, .raw = "scrollbar" },
    .{ .role = .slider, .raw = "slider" },
    .{ .role = .spinbutton, .raw = "spinner" },
    .{ .role = .other, .raw = "statusbar" },
    .{ .role = .tablist, .raw = "tab" },
    .{ .role = .tab, .raw = "tabitem" },
    .{ .role = .text, .raw = "text" }, // 50020
    .{ .role = .toolbar, .raw = "toolbar" },
    .{ .role = .other, .raw = "tooltip" },
    .{ .role = .tree, .raw = "tree" },
    .{ .role = .treeitem, .raw = "treeitem" },
    .{ .role = .other, .raw = "custom" },
    .{ .role = .group, .raw = "group" },
    .{ .role = .other, .raw = "thumb" },
    .{ .role = .table, .raw = "datagrid" },
    .{ .role = .row, .raw = "dataitem" },
    .{ .role = .document, .raw = "document" }, // 50030
    .{ .role = .button, .raw = "splitbutton" },
    .{ .role = .window, .raw = "window" },
    .{ .role = .group, .raw = "pane" },
    .{ .role = .other, .raw = "header" },
    .{ .role = .other, .raw = "headeritem" },
    .{ .role = .table, .raw = "table" },
    .{ .role = .other, .raw = "titlebar" },
    .{ .role = .other, .raw = "separator" },
    .{ .role = .other, .raw = "semanticzoom" },
    .{ .role = .toolbar, .raw = "appbar" }, // 50040
};

comptime {
    std.debug.assert(control_types.len == 41);
}

/// A virtual-key code. `ext` keys need KEYEVENTF_EXTENDEDKEY, or Windows reads
/// them as their numeric keypad twins.
pub const Vk = struct { code: u8, ext: bool = false };

pub const vk_shift: u8 = 0x10;
pub const vk_control: u8 = 0x11;
pub const vk_menu: u8 = 0x12; // Alt
pub const vk_lwin: u8 = 0x5B;
pub const vk_return: u8 = 0x0D;
pub const vk_tab: u8 = 0x09;
pub const vk_f10: u8 = 0x79;

const named_keys = [_]struct { []const u8, Vk }{
    .{ "enter", .{ .code = vk_return } },               .{ "return", .{ .code = vk_return } },
    .{ "tab", .{ .code = vk_tab } },                    .{ "space", .{ .code = 0x20 } },
    .{ "escape", .{ .code = 0x1B } },                   .{ "esc", .{ .code = 0x1B } },
    .{ "backspace", .{ .code = 0x08 } },                .{ "delete", .{ .code = 0x2E, .ext = true } },
    .{ "del", .{ .code = 0x2E, .ext = true } },         .{ "forwarddelete", .{ .code = 0x2E, .ext = true } },
    .{ "insert", .{ .code = 0x2D, .ext = true } },      .{ "ins", .{ .code = 0x2D, .ext = true } },
    .{ "up", .{ .code = 0x26, .ext = true } },          .{ "arrowup", .{ .code = 0x26, .ext = true } },
    .{ "down", .{ .code = 0x28, .ext = true } },        .{ "arrowdown", .{ .code = 0x28, .ext = true } },
    .{ "left", .{ .code = 0x25, .ext = true } },        .{ "arrowleft", .{ .code = 0x25, .ext = true } },
    .{ "right", .{ .code = 0x27, .ext = true } },       .{ "arrowright", .{ .code = 0x27, .ext = true } },
    .{ "home", .{ .code = 0x24, .ext = true } },        .{ "end", .{ .code = 0x23, .ext = true } },
    .{ "pageup", .{ .code = 0x21, .ext = true } },      .{ "pgup", .{ .code = 0x21, .ext = true } },
    .{ "pagedown", .{ .code = 0x22, .ext = true } },    .{ "pgdn", .{ .code = 0x22, .ext = true } },
    .{ "capslock", .{ .code = 0x14 } },                 .{ "numlock", .{ .code = 0x90, .ext = true } },
    .{ "scrolllock", .{ .code = 0x91 } },               .{ "pause", .{ .code = 0x13 } },
    .{ "printscreen", .{ .code = 0x2C, .ext = true } }, .{ "prtsc", .{ .code = 0x2C, .ext = true } },
    .{ "menu", .{ .code = 0x5D, .ext = true } },        .{ "apps", .{ .code = 0x5D, .ext = true } },
    .{ "contextmenu", .{ .code = 0x5D, .ext = true } }, .{ "shift", .{ .code = vk_shift } },
    .{ "ctrl", .{ .code = vk_control } },               .{ "control", .{ .code = vk_control } },
    .{ "alt", .{ .code = vk_menu } },                   .{ "option", .{ .code = vk_menu } },
    .{ "win", .{ .code = vk_lwin, .ext = true } },      .{ "windows", .{ .code = vk_lwin, .ext = true } },
    .{ "super", .{ .code = vk_lwin, .ext = true } },    .{ "meta", .{ .code = vk_lwin, .ext = true } },
    .{ "cmd", .{ .code = vk_lwin, .ext = true } },      .{ "command", .{ .code = vk_lwin, .ext = true } },
    .{ "plus", .{ .code = 0xBB } },                     .{ "minus", .{ .code = 0xBD } },
    .{ "volumeup", .{ .code = 0xAF, .ext = true } },    .{ "volumedown", .{ .code = 0xAE, .ext = true } },
    .{ "mute", .{ .code = 0xAD, .ext = true } },        .{ "volumemute", .{ .code = 0xAD, .ext = true } },
    .{ "playpause", .{ .code = 0xB3, .ext = true } },   .{ "mediastop", .{ .code = 0xB2, .ext = true } },
    .{ "nexttrack", .{ .code = 0xB0, .ext = true } },   .{ "prevtrack", .{ .code = 0xB1, .ext = true } },
    .{ "browserback", .{ .code = 0xA6, .ext = true } }, .{ "browserforward", .{ .code = 0xA7, .ext = true } },
};

/// Looks up a named key ("enter", "pagedown", "f5", ...), ignoring case.
/// Single characters are not named keys; the backend maps them with
/// VkKeyScanW for the current keyboard layout.
pub fn namedKey(name: []const u8) ?Vk {
    for (named_keys) |e| if (std.ascii.eqlIgnoreCase(e[0], name)) return e[1];
    if (name.len >= 2 and name.len <= 3 and (name[0] == 'f' or name[0] == 'F')) {
        const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (n >= 1 and n <= 24) return .{ .code = 0x6F + n }; // VK_F1 = 0x70
    }
    return null;
}

/// Converts UTF-16 to UTF-8 into `out`, stopping at a character boundary when
/// `out` is full. Unpaired surrogates become U+FFFD.
pub fn utf16ToUtf8(out: []u8, w: []const u16) []u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < w.len) {
        var cp: u21 = w[i];
        i += 1;
        if (cp >= 0xD800 and cp <= 0xDBFF and i < w.len and w[i] >= 0xDC00 and w[i] <= 0xDFFF) {
            cp = 0x10000 + ((cp - 0xD800) << 10) + (w[i] - 0xDC00);
            i += 1;
        } else if (cp >= 0xD800 and cp <= 0xDFFF) {
            cp = 0xFFFD;
        }
        const len = std.unicode.utf8CodepointSequenceLength(cp) catch unreachable;
        if (n + len > out.len) break;
        _ = std.unicode.utf8Encode(cp, out[n..]) catch unreachable;
        n += len;
    }
    return out[0..n];
}

/// Walks UTF-8 text as UTF-16 code units. Invalid bytes become U+FFFD.
pub const Utf16Iter = struct {
    s: []const u8,
    i: usize = 0,
    low: u16 = 0,

    pub fn next(it: *Utf16Iter) ?u16 {
        if (it.low != 0) {
            defer it.low = 0;
            return it.low;
        }
        if (it.i >= it.s.len) return null;
        const cp = it.codepoint();
        if (cp < 0x10000) return @intCast(cp);
        const v = cp - 0x10000;
        it.low = @intCast(0xDC00 + (v & 0x3FF));
        return @intCast(0xD800 + (v >> 10));
    }

    fn codepoint(it: *Utf16Iter) u21 {
        if (std.unicode.utf8ByteSequenceLength(it.s[it.i])) |n| {
            if (it.i + n <= it.s.len) {
                if (std.unicode.utf8Decode(it.s[it.i..][0..n])) |cp| {
                    it.i += n;
                    return cp;
                } else |_| {}
            }
        } else |_| {}
        it.i += 1;
        return 0xFFFD;
    }
};

/// Writes `s` as NUL-terminated UTF-16 into `buf`. Returns null when it does
/// not fit.
pub fn toUtf16z(buf: []u16, s: []const u8) ?[:0]u16 {
    var it: Utf16Iter = .{ .s = s };
    var n: usize = 0;
    while (it.next()) |u| {
        if (n + 1 >= buf.len) return null;
        buf[n] = u;
        n += 1;
    }
    if (n >= buf.len) return null;
    buf[n] = 0;
    return buf[0..n :0];
}

/// Maps a screen pixel to SendInput's absolute range (0..65535 across
/// `size` pixels starting at `origin`). It aims at the pixel's centre, so
/// Windows lands on that pixel whether it rounds or truncates back.
pub fn absCoord(p: i32, origin: i32, size: i32) i32 {
    const s: i64 = @max(size, 1);
    const v = @divFloor((2 * (@as(i64, p) - origin) + 1) * 65536, 2 * s);
    return @intCast(std.math.clamp(v, 0, 65535));
}

/// Point `i` of `n` on the way from `a` to `b`, without overflow for any
/// pair of coordinates.
pub fn lerp(a: i32, b: i32, i: u32, n: u32) i32 {
    const d = (@as(i64, b) - a) * i;
    return @intCast(a + @divTrunc(d, @max(n, 1)));
}

/// A UIA bounding rectangle as a `dom.Rect`. Coordinates are clamped to
/// +-2^24 so a provider reporting absurd values cannot overflow the width or
/// a centre point later.
pub fn rectFromLtrb(l: i32, t: i32, r: i32, b: i32) dom.Rect {
    const lim = 1 << 24;
    const x = std.math.clamp(l, -lim, lim);
    const y = std.math.clamp(t, -lim, lim);
    return .{ .x = x, .y = y, .w = std.math.clamp(r, -lim, lim) - x, .h = std.math.clamp(b, -lim, lim) - y };
}

/// A RangeValue such as a slider position: at most two decimals, no
/// trailing zeros, and no float formatting code in the library. Empty for
/// NaN, infinities and magnitudes past 10^13.
pub fn formatNumber(buf: []u8, v: f64) []const u8 {
    if (!(@abs(v) < 1e13)) return "";
    const c: i64 = @intFromFloat(@round(v * 100));
    const sign: []const u8 = if (c < 0) "-" else "";
    const m = @abs(c);
    const r = if (m % 100 == 0)
        std.fmt.bufPrint(buf, "{s}{d}", .{ sign, m / 100 })
    else if (m % 10 == 0)
        std.fmt.bufPrint(buf, "{s}{d}.{d}", .{ sign, m / 100, m % 100 / 10 })
    else
        std.fmt.bufPrint(buf, "{s}{d}.{d:0>2}", .{ sign, m / 100, m % 100 });
    return r catch "";
}

/// Whether the shell may open `target`: no UNC or device path (`\\host\x`,
/// `//host/x`, `\\?\`), which would fetch and run code from elsewhere, and
/// no URL scheme outside `allowedScheme`. The shell reads any
/// `[alnum+.-]{2,}:` prefix as a scheme whatever follows the colon
/// (`search-ms:0&crumb=...` too), and a local path only ever has its colon
/// at index 1, so any other colon must follow an allowed scheme.
pub fn shellTargetAllowed(target: []const u8) bool {
    const t = std.mem.trimStart(u8, target, " \t\r\n");
    // `\??\UNC\host\x` is the NT form of a UNC path, which Win32 path calls
    // pass through, so `\?` is refused with `\\`.
    if (t.len >= 2 and (t[0] == '\\' or t[0] == '/') and (t[1] == '\\' or t[1] == '/' or t[1] == '?')) return false;
    const colon = std.mem.indexOfScalar(u8, t, ':') orelse return true;
    if (colon == 1 and std.ascii.isAlphabetic(t[0])) return true; // a drive letter
    if (shellScheme(t)) |scheme| return allowedScheme(scheme);
    return false;
}

/// The scheme the shell sees in `target` ("search-ms" in "search-ms:0"):
/// a letter, then letters, digits, `+`, `.` or `-`, then a colon at index 2
/// or later. Null when there is none.
pub fn shellScheme(target: []const u8) ?[]const u8 {
    const colon = std.mem.indexOfScalar(u8, target, ':') orelse return null;
    if (colon < 2 or !std.ascii.isAlphabetic(target[0])) return null;
    for (target[1..colon]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '.' and c != '-') return null;
    }
    return target[0..colon];
}

/// The scheme of a URL ("https" in "https://x"), or null when there is none,
/// for `openUrl`'s choice whether to add `https://`: `host:8080` is a port,
/// not a scheme. Not a safety check: use `shellTargetAllowed` for that.
pub fn urlScheme(url: []const u8) ?[]const u8 {
    const scheme = shellScheme(url) orelse return null;
    if (scheme.len + 1 < url.len and std.ascii.isDigit(url[scheme.len + 1])) return null;
    return scheme;
}

/// Schemes `openUrl` passes to the shell. Others (file:, search-ms:,
/// ms-msdt: and other protocol handlers) can run code, so they are refused.
pub fn allowedScheme(scheme: []const u8) bool {
    for ([_][]const u8{ "http", "https", "mailto", "ms-settings" }) |s| {
        if (std.ascii.eqlIgnoreCase(s, scheme)) return true;
    }
    return false;
}

/// Spoken app names that are not what the shell knows them by.
const app_aliases = [_]struct { []const u8, []const u8 }{
    .{ "calculator", "calc" },         .{ "settings", "ms-settings:" },
    .{ "file explorer", "explorer" },  .{ "files", "explorer" },
    .{ "terminal", "wt" },             .{ "windows terminal", "wt" },
    .{ "command prompt", "cmd" },      .{ "paint", "mspaint" },
    .{ "word", "winword" },            .{ "microsoft word", "winword" },
    .{ "powerpoint", "powerpnt" },     .{ "task manager", "taskmgr" },
    .{ "control panel", "control" },   .{ "edge", "msedge" },
    .{ "microsoft edge", "msedge" },   .{ "google chrome", "chrome" },
    .{ "vs code", "code" },            .{ "vscode", "code" },
    .{ "visual studio code", "code" }, .{ "snipping tool", "snippingtool" },
};

/// The shell name for a spoken app name ("calculator" -> "calc"), or the
/// name itself.
pub fn appAlias(name: []const u8) []const u8 {
    for (app_aliases) |a| if (std.ascii.eqlIgnoreCase(a[0], name)) return a[1];
    return name;
}

/// How well `candidate` (a window title, an exe or shortcut name) matches a
/// requested app name: 3 equal, 2 prefix, 1 at the start of a later word
/// ("Adobe Photoshop 2025" for "photoshop", but not "Barcode" for "code"),
/// 0 none. Ignores ASCII case.
pub fn matchScore(candidate: []const u8, needle: []const u8) u8 {
    if (needle.len == 0) return 0;
    if (std.ascii.eqlIgnoreCase(candidate, needle)) return 3;
    if (std.ascii.startsWithIgnoreCase(candidate, needle)) return 2;
    var from: usize = 1;
    while (std.ascii.findIgnoreCasePos(candidate, from, needle)) |i| : (from = i + 1) {
        if (!std.ascii.isAlphanumeric(candidate[i - 1])) return 1;
    }
    return 0;
}

/// The file name of a path without its directory and extension:
/// `C:\Program Files\Mozilla Firefox\firefox.exe` -> `firefox`.
pub fn fileStem(path: []const u8) []const u8 {
    const start = if (std.mem.lastIndexOfAny(u8, path, "\\/")) |i| i + 1 else 0;
    const base = path[start..];
    const dot = std.mem.lastIndexOfScalar(u8, base, '.') orelse return base;
    return if (dot == 0) base else base[0..dot];
}

/// What picking a target needs to know about a top-level window.
pub const WindowFacts = struct {
    pid: u32,
    visible: bool = true,
    /// Has an owner window (a dialog or popup of another window).
    owned: bool = false,
    /// `WS_EX_TOOLWINDOW`: palettes, the taskbar.
    tool: bool = false,
    /// DWM hides it: a suspended Store app, another virtual desktop.
    cloaked: bool = false,
    /// Minimized.
    iconic: bool = false,
    /// Has a non-empty title.
    titled: bool = true,
    /// Above the foreground window in z-order: an always-on-top window (a
    /// picture-in-picture, a pinned tool) the user was not working in.
    above: bool = false,
};

/// Whether a request with no `app` reads the foreground window of process
/// `fg_pid`: not when it is the engine's own (`self_pid`), since Glide runs
/// in Vouy's window, which is in front while the user types.
pub fn foregroundIsTarget(fg_pid: u32, self_pid: u32) bool {
    return fg_pid != self_pid;
}

/// Whether a window stands in for the engine's own foreground window: a
/// shown, titled, unowned app window of another process below it in
/// z-order, as Alt+Tab would list it.
pub fn standsIn(f: WindowFacts, self_pid: u32) bool {
    return f.pid != self_pid and !f.above and f.visible and f.titled and
        !f.owned and !f.tool and !f.cloaked and !f.iconic;
}

test "the engine's own window is never the target" {
    const self: u32 = 4242;
    try std.testing.expect(!foregroundIsTarget(self, self));
    try std.testing.expect(foregroundIsTarget(7, self));
    try std.testing.expect(foregroundIsTarget(0, self));
    try std.testing.expect(!standsIn(.{ .pid = self }, self));
    try std.testing.expect(standsIn(.{ .pid = 7 }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .visible = false }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .owned = true }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .tool = true }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .cloaked = true }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .iconic = true }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .titled = false }, self));
    try std.testing.expect(!standsIn(.{ .pid = 7, .above = true }, self));
    // In z-order the first window below ours that stands in wins: an
    // always-on-top window and the taskbar above ours, and ours, are passed
    // over; the minimized one below it is not reached.
    const z = [_]WindowFacts{ .{ .pid = 5, .above = true }, .{ .pid = 9, .tool = true, .above = true }, .{ .pid = self }, .{ .pid = self, .owned = true }, .{ .pid = 7 }, .{ .pid = 8, .iconic = true } };
    var pick: ?usize = null;
    for (z, 0..) |f, i| if (standsIn(f, self)) {
        pick = i;
        break;
    };
    try std.testing.expectEqual(@as(?usize, 4), pick);
}

test "control types map to roles" {
    try std.testing.expectEqual(dom.Role.button, controlTypeRole(50000).role);
    try std.testing.expectEqual(dom.Role.textbox, controlTypeRole(50004).role);
    try std.testing.expectEqual(dom.Role.menuitem, controlTypeRole(50011).role);
    try std.testing.expectEqual(dom.Role.tab, controlTypeRole(50019).role);
    try std.testing.expectEqual(dom.Role.tablist, controlTypeRole(50018).role);
    try std.testing.expectEqual(dom.Role.window, controlTypeRole(50032).role);
    try std.testing.expectEqual(dom.Role.group, controlTypeRole(50033).role);
    try std.testing.expectEqual(dom.Role.toolbar, controlTypeRole(50040).role);
    try std.testing.expectEqualStrings("titlebar", controlTypeRole(50037).raw);
    try std.testing.expectEqual(dom.Role.other, controlTypeRole(50041).role);
    try std.testing.expectEqual(dom.Role.other, controlTypeRole(0).role);
    try std.testing.expectEqual(dom.Role.other, controlTypeRole(-1).role);
}

test "key names map to virtual keys" {
    try std.testing.expectEqual(Vk{ .code = 0x0D }, namedKey("Enter").?);
    try std.testing.expectEqual(Vk{ .code = 0x22, .ext = true }, namedKey("pagedown").?);
    try std.testing.expectEqual(Vk{ .code = 0x25, .ext = true }, namedKey("LEFT").?);
    try std.testing.expectEqual(Vk{ .code = 0x2E, .ext = true }, namedKey("delete").?);
    try std.testing.expectEqual(Vk{ .code = 0x5B, .ext = true }, namedKey("cmd").?);
    try std.testing.expectEqual(Vk{ .code = 0x70 }, namedKey("f1").?);
    try std.testing.expectEqual(Vk{ .code = 0x7B }, namedKey("F12").?);
    try std.testing.expectEqual(Vk{ .code = 0x87 }, namedKey("f24").?);
    try std.testing.expect(namedKey("f0") == null);
    try std.testing.expect(namedKey("f25") == null);
    try std.testing.expect(namedKey("a") == null);
    try std.testing.expect(namedKey("") == null);
    try std.testing.expect(namedKey("fx") == null);
}

test "utf16 to utf8 handles pairs, lone surrogates and a full buffer" {
    var buf: [16]u8 = undefined;
    const w = [_]u16{ 'h', 0xE9, 0xD83D, 0xDE00, 0xD800, 'x' };
    try std.testing.expectEqualStrings("h\xc3\xa9\xf0\x9f\x98\x80\xef\xbf\xbdx", utf16ToUtf8(&buf, &w));
    var small: [4]u8 = undefined;
    try std.testing.expectEqualStrings("h\xc3\xa9", utf16ToUtf8(&small, &w));
}

test "utf8 walks as utf16 code units" {
    var it: Utf16Iter = .{ .s = "a\xc3\xa9\xf0\x9f\x98\x80\xffb" };
    const want = [_]u16{ 'a', 0xE9, 0xD83D, 0xDE00, 0xFFFD, 'b' };
    for (want) |u| try std.testing.expectEqual(u, it.next().?);
    try std.testing.expect(it.next() == null);
    var buf: [4]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 'a', 'b', 'c' }, toUtf16z(&buf, "abc").?);
    try std.testing.expect(toUtf16z(&buf, "abcd") == null);
}

test "absolute coordinates land on the same pixel" {
    for ([_][2]i32{ .{ 0, 1920 }, .{ -1280, 3200 }, .{ 0, 7680 } }) |c| {
        var p = c[0];
        while (p < c[0] + c[1]) : (p += 1) {
            const n: i64 = absCoord(p, c[0], c[1]);
            try std.testing.expectEqual(p, c[0] + @as(i32, @intCast(@divFloor(n * c[1], 65536))));
        }
    }
    try std.testing.expectEqual(@as(i32, 0), absCoord(-50, 0, 1920));
    try std.testing.expectEqual(@as(i32, 65535), absCoord(5000, 0, 1920));
}

test "hostile rectangles, drags and numbers stay in range" {
    const big = std.math.maxInt(i32);
    const small = std.math.minInt(i32);
    const r = rectFromLtrb(small, small, big, big);
    try std.testing.expectEqual(@as(i32, 1 << 25), r.w);
    _ = r.centerX() + r.centerY();
    try std.testing.expect(rectFromLtrb(big, 0, small, 10).isEmpty());
    try std.testing.expectEqual(dom.Rect{ .x = 10, .y = 20, .w = 30, .h = 40 }, rectFromLtrb(10, 20, 40, 60));
    try std.testing.expectEqual(big, lerp(small, big, 12, 12));
    try std.testing.expectEqual(small, lerp(small, big, 0, 12));
    try std.testing.expectEqual(@as(i32, -1), lerp(small, big, 6, 12));
    try std.testing.expectEqual(@as(i32, 25), lerp(0, 100, 3, 12));
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("37.5", formatNumber(&buf, 37.5));
    try std.testing.expectEqualStrings("-33.33", formatNumber(&buf, -100.0 / 3.0));
    try std.testing.expectEqualStrings("0.05", formatNumber(&buf, 0.05));
    try std.testing.expectEqualStrings("100", formatNumber(&buf, 100));
    try std.testing.expectEqualStrings("0", formatNumber(&buf, -0.001));
    try std.testing.expectEqualStrings("", formatNumber(&buf, std.math.nan(f64)));
    try std.testing.expectEqualStrings("", formatNumber(&buf, -std.math.inf(f64)));
    try std.testing.expectEqualStrings("", formatNumber(&buf, 1e300));
}

test "the shell opens only local targets and safe schemes" {
    try std.testing.expect(shellTargetAllowed("notepad"));
    try std.testing.expect(shellTargetAllowed("C:\\Program Files\\App\\app.exe"));
    try std.testing.expect(shellTargetAllowed("https://example.com"));
    try std.testing.expect(shellTargetAllowed("ms-settings:"));
    try std.testing.expect(!shellTargetAllowed("\\\\evil.example\\share\\setup.exe"));
    try std.testing.expect(!shellTargetAllowed("//evil.example/share/setup.exe"));
    try std.testing.expect(!shellTargetAllowed("\\\\?\\C:\\x.exe"));
    try std.testing.expect(!shellTargetAllowed("search-ms:query=x"));
    try std.testing.expect(!shellTargetAllowed("file:///C:/x.exe"));
    try std.testing.expect(!shellTargetAllowed("shell:::{20D04FE0-3AEA-1069-A2D8-08002B30309D}"));
    // A digit after the colon is still a scheme to the shell.
    try std.testing.expect(!shellTargetAllowed("search-ms:0&crumb=location:\\\\evil.example\\share"));
    try std.testing.expect(!shellTargetAllowed("ms-msdt:0/id"));
    try std.testing.expect(!shellTargetAllowed("file:0"));
    try std.testing.expect(!shellTargetAllowed(" search-ms:query=x"));
    try std.testing.expect(!shellTargetAllowed("ms msdt:0")); // not a path either
    try std.testing.expect(!shellTargetAllowed("\\??\\UNC\\evil.example\\share\\x.exe"));
    try std.testing.expect(shellTargetAllowed("\\Tools\\app.exe"));
    try std.testing.expect(shellTargetAllowed("https://localhost:8080/x"));
    try std.testing.expect(shellTargetAllowed("D:\\Tools\\app.exe"));
}

test "url schemes and app names" {
    try std.testing.expectEqualStrings("https", urlScheme("https://example.com").?);
    try std.testing.expectEqualStrings("mailto", urlScheme("mailto:a@b.c").?);
    try std.testing.expect(urlScheme("example.com") == null);
    try std.testing.expect(urlScheme("C:\\x\\y.exe") == null);
    try std.testing.expect(urlScheme("localhost:8080/x") == null);
    try std.testing.expect(allowedScheme("HTTPS"));
    try std.testing.expect(!allowedScheme("file"));
    try std.testing.expect(!allowedScheme("ms-msdt"));
    try std.testing.expectEqualStrings("calc", appAlias("Calculator"));
    try std.testing.expectEqualStrings("Firefox", appAlias("Firefox"));
    try std.testing.expectEqual(@as(u8, 3), matchScore("firefox", "Firefox"));
    try std.testing.expectEqual(@as(u8, 2), matchScore("Microsoft Edge", "microsoft"));
    try std.testing.expectEqual(@as(u8, 1), matchScore("Invoice - Notepad", "notepad"));
    try std.testing.expectEqual(@as(u8, 1), matchScore("Adobe Photoshop 2025", "photoshop"));
    try std.testing.expectEqual(@as(u8, 0), matchScore("Barcode Studio", "code"));
    try std.testing.expectEqual(@as(u8, 1), matchScore("Barcode - Code", "code"));
    try std.testing.expectEqual(@as(u8, 0), matchScore("Notepad", ""));
    try std.testing.expectEqual(@as(u8, 0), matchScore("ab", "abc"));
    try std.testing.expectEqualStrings("firefox", fileStem("C:\\Program Files\\Mozilla Firefox\\firefox.exe"));
    try std.testing.expectEqualStrings("Word", fileStem("C:/x/Word.lnk"));
    try std.testing.expectEqualStrings("README", fileStem("README"));
}
