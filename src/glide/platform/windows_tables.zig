//! Pure tables and conversions for the Windows backend: UI Automation control
//! types to roles, key names to virtual-key codes, UTF-16 text, SendInput
//! coordinates and a few string rules. Nothing here calls Windows, so the
//! tests run on every host.

const std = @import("std");
const dom = @import("../dom.zig");
const Button = @import("../backend.zig").Button;
const raster = @import("../raster.zig");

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

/// Whether a window is listed by the `apps` op: what Alt+Tab shows (shown,
/// titled, unowned, not a tool window, not cloaked), minimized ones too, but
/// never the engine's own process (Vouy's windows).
pub fn listed(f: WindowFacts, self_pid: u32) bool {
    return f.pid != self_pid and f.visible and f.titled and !f.owned and !f.tool and !f.cloaked;
}

test "apps lists what Alt+Tab shows, minimized too, never Vouy's own" {
    const self: u32 = 4242;
    try std.testing.expect(listed(.{ .pid = 7 }, self));
    try std.testing.expect(listed(.{ .pid = 7, .iconic = true }, self));
    try std.testing.expect(listed(.{ .pid = 7, .above = true }, self));
    try std.testing.expect(!listed(.{ .pid = self }, self));
    try std.testing.expect(!listed(.{ .pid = 7, .visible = false }, self));
    try std.testing.expect(!listed(.{ .pid = 7, .titled = false }, self));
    try std.testing.expect(!listed(.{ .pid = 7, .owned = true }, self));
    try std.testing.expect(!listed(.{ .pid = 7, .tool = true }, self));
    try std.testing.expect(!listed(.{ .pid = 7, .cloaked = true }, self));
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

// Ghost input: window messages posted to one control.

/// Whether a window class takes posted mouse and key messages the way the
/// user's input would drive it.
pub const GhostClass = enum {
    /// A classic Win32 control: its window procedure reads the message's
    /// own coordinates and key codes.
    allow,
    /// Known to ignore posted input or to read it elsewhere (raw input,
    /// DirectComposition hosts, `GetKeyState`).
    refuse,
    /// Not tested on Windows yet. Refused until it is.
    unverified,
};

/// Classes that take posted input: the common controls and dialog boxes.
/// Prefix entries end in `*`.
const ghost_allow = [_][]const u8{
    "Button",          "Edit",              "RichEdit*",         "RICHEDIT*",
    "#32770",          "SysListView32",     "SysTreeView32",     "ComboBox",
    "ComboBoxEx32",    "ComboLBox",         "ListBox",           "Static",
    "SysTabControl32", "msctls_trackbar32", "msctls_updown32",   "SysHeader32",
    "ToolbarWindow32", "SysLink",           "SysDateTimePick32", "SysMonthCal32",
};

/// Classes that never take posted input usefully.
const ghost_refuse = [_][]const u8{
    // WPF reads input through its own HwndSource hooks and raw input.
    "HwndWrapper*",
    // UWP and WinUI: input arrives through CoreWindow and the
    // DirectComposition input sink, not window messages.
    "Windows.UI.Core.CoreWindow",
    "ApplicationFrameInputSinkWindow",
    "ApplicationFrameWindow",
    "DesktopChildSiteBridge",
    "Microsoft.UI.Content.DesktopChildSiteBridge",
    "InputSite*",
    // Chromium and Electron render widgets use their own input pipeline.
    "Chrome_RenderWidgetHostHWND",
    "Chrome_WidgetWin_*",
    "Intermediate D3D Window",
    // Java and Office ribbons.
    "SunAwt*",
    "NetUIHWND",
    // Firefox and Qt: not tested.
    "MozillaWindowClass",
    "Qt*",
};

fn classMatches(class: []const u8, pattern: []const u8) bool {
    if (pattern.len > 0 and pattern[pattern.len - 1] == '*')
        return std.ascii.startsWithIgnoreCase(class, pattern[0 .. pattern.len - 1]);
    return std.ascii.eqlIgnoreCase(class, pattern);
}

/// How ghost input treats one window class.
pub fn ghostClass(class: []const u8) GhostClass {
    if (class.len == 0) return .unverified;
    for (ghost_refuse) |p| if (classMatches(class, p)) return .refuse;
    for (ghost_allow) |p| if (classMatches(class, p)) return .allow;
    return .unverified;
}

/// Whether ghost input may go to the control of class `hit`, given the
/// classes of its ancestors up to the top-level window (`chain`, nearest
/// first). The control must be allowed and no ancestor refused: an Edit
/// hosted inside a WPF or Chromium window is not a classic dialog.
pub fn ghostAllowed(hit: []const u8, chain: []const []const u8) bool {
    if (ghostClass(hit) != .allow) return false;
    for (chain) |c| if (ghostClass(c) == .refuse) return false;
    return true;
}

pub const ss_notify: u32 = 0x0100;
pub const bs_typemask: u32 = 0x000F;
pub const bs_groupbox: u32 = 0x0007;

/// Whether real pointer input passes through a control of this class and
/// window style to the window below it (the control answers `WM_NCHITTEST`
/// with `HTTRANSPARENT`): a Static without `SS_NOTIFY`, or a group box.
/// A posted click would stop at the control instead, so ghost input
/// refuses it.
pub fn ghostHitPassesThrough(class: []const u8, style: u32) bool {
    if (std.ascii.eqlIgnoreCase(class, "Static")) return style & ss_notify == 0;
    if (std.ascii.eqlIgnoreCase(class, "Button")) return style & bs_typemask == bs_groupbox;
    return false;
}

/// Whether keys and characters may be posted to a focused window of this
/// class. A dialog box itself has the focus only when none of its controls
/// does, and it reads characters as mnemonics: "n" would press "Do&n't Save".
pub fn ghostFocusAllowed(class: []const u8) bool {
    return !std.ascii.eqlIgnoreCase(class, "#32770");
}

/// Whether ghost text can carry `t`. Typed, a tab or a newline moves the
/// focus or presses the default button. Posted, every character goes to
/// the one control found before the first, so the text meant for the next
/// field would land in this one. The caller sends those as key presses.
pub fn ghostTextAllowed(t: []const u8) bool {
    return std.mem.findAny(u8, t, "\t\n") == null;
}

/// A window's DPI and its monitor's. Windows scales the pixels of a window
/// that is not per-monitor DPI aware, and the coordinates of the input it
/// routes to it, but not the coordinates of posted messages. So a client
/// point in physical pixels is scaled to the window's own pixels first.
pub const DpiScale = struct {
    window: u32 = 96,
    monitor: u32 = 96,

    pub fn scaled(s: DpiScale) bool {
        return s.window != s.monitor and s.window != 0 and s.monitor != 0;
    }

    /// `v` physical pixels in the window's pixels, rounded to the nearest
    /// (as MulDiv does).
    pub fn apply(s: DpiScale, v: i64) i32 {
        const lim = 1 << 40;
        const c = std.math.clamp(v, -lim, lim);
        if (!s.scaled()) return @intCast(std.math.clamp(c, std.math.minInt(i32), std.math.maxInt(i32)));
        const n = c * s.window;
        const d: i64 = s.monitor;
        const half = @divTrunc(d, 2);
        const q = @divTrunc(if (n >= 0) n + half else n - half, d);
        return @intCast(std.math.clamp(q, std.math.minInt(i32), std.math.maxInt(i32)));
    }
};

pub const wm_mousemove: u32 = 0x0200;
pub const wm_lbuttondown: u32 = 0x0201;
pub const wm_lbuttonup: u32 = 0x0202;
pub const wm_lbuttondblclk: u32 = 0x0203;
pub const wm_rbuttondown: u32 = 0x0204;
pub const wm_rbuttonup: u32 = 0x0205;
pub const wm_rbuttondblclk: u32 = 0x0206;
pub const wm_mbuttondown: u32 = 0x0207;
pub const wm_mbuttonup: u32 = 0x0208;
pub const wm_mbuttondblclk: u32 = 0x0209;
pub const wm_mousewheel: u32 = 0x020A;
pub const wm_mousehwheel: u32 = 0x020E;
pub const wm_keydown: u32 = 0x0100;
pub const wm_keyup: u32 = 0x0101;
pub const wm_char: u32 = 0x0102;
pub const mk_lbutton: usize = 0x0001;
pub const mk_rbutton: usize = 0x0002;
pub const mk_mbutton: usize = 0x0010;

/// A posted message: the id and its two parameters.
pub const Msg = struct { msg: u32, wparam: usize, lparam: isize };

/// `MAKELPARAM(x, y)` for client coordinates. Each half is a signed
/// 16-bit value; points outside that range are clamped.
pub fn pointLparam(x: i32, y: i32) isize {
    const cx: u16 = @bitCast(@as(i16, @intCast(std.math.clamp(x, -32768, 32767))));
    const cy: u16 = @bitCast(@as(i16, @intCast(std.math.clamp(y, -32768, 32767))));
    return @bitCast(@as(usize, cx) | (@as(usize, cy) << 16));
}

/// Message ids for a button: down, up and double-click.
pub fn buttonMessages(button: Button) [3]u32 {
    return switch (button) {
        .left => .{ wm_lbuttondown, wm_lbuttonup, wm_lbuttondblclk },
        .right => .{ wm_rbuttondown, wm_rbuttonup, wm_rbuttondblclk },
        .middle => .{ wm_mbuttondown, wm_mbuttonup, wm_mbuttondblclk },
    };
}

pub fn buttonMask(button: Button) usize {
    return switch (button) {
        .left => mk_lbutton,
        .right => mk_rbutton,
        .middle => mk_mbutton,
    };
}

/// The messages of `count` clicks at client point (x, y): a move, then
/// down and up for each click. The second click of a double-click is the
/// double-click message when the class asks for them (`CS_DBLCLKS`), as
/// Windows itself would send it. Returns how many entries of `out` it
/// filled (at most 7).
pub fn clickMessages(out: *[7]Msg, button: Button, x: i32, y: i32, count: u8, dblclks: bool) usize {
    const ids = buttonMessages(button);
    const mask = buttonMask(button);
    const lp = pointLparam(x, y);
    var n: usize = 0;
    out[n] = .{ .msg = wm_mousemove, .wparam = 0, .lparam = lp };
    n += 1;
    for (0..std.math.clamp(count, 1, 3)) |i| {
        const down = if (i == 1 and dblclks) ids[2] else ids[0];
        out[n] = .{ .msg = down, .wparam = mask, .lparam = lp };
        out[n + 1] = .{ .msg = ids[1], .wparam = 0, .lparam = lp };
        n += 2;
    }
    return n;
}

/// `WM_MOUSEWHEEL` and `WM_MOUSEHWHEEL` carry the delta in the high word of
/// wParam and the point in screen coordinates.
pub fn wheelWparam(notches: i32) usize {
    const delta: i16 = @intCast(std.math.clamp(notches, -270, 270) * 120);
    return @as(usize, @as(u16, @bitCast(delta))) << 16;
}

/// lParam of a posted `WM_KEYDOWN` (`up` false) or `WM_KEYUP`: a repeat
/// count of 1, the scan code, the extended-key bit, and for a release the
/// previous-state and transition bits.
pub fn keyLparam(scan: u16, ext: bool, up: bool) isize {
    var v: u32 = 1 | (@as(u32, scan & 0xFF) << 16);
    if (ext) v |= 1 << 24;
    if (up) v |= 0xC000_0000;
    return @as(i32, @bitCast(v));
}

// User input that is not the engine's own.

/// Counts user input from the system's last-input tick (GetLastInputInfo)
/// and the pointer position. The engine records its own input with
/// `ownSent`, so only input after it counts.
pub const UserInput = struct {
    count: u64 = 0,
    started: bool = false,
    last_tick: u32 = 0,
    /// Where the last counted move, or the engine's own input, left the
    /// pointer: moves are measured from here.
    x: i32 = 0,
    y: i32 = 0,
    /// The pointer at the previous sample.
    px: i32 = 0,
    py: i32 = 0,
    /// Set from the engine's SendInput until a sample sees an input that
    /// came after it: GetTickCount() before the first and the last call of
    /// that input (a drag or a long text takes several).
    own_pending: bool = false,
    own_first: u32 = 0,
    own_last: u32 = 0,
    /// A sample has already taken the engine's input as its own.
    own_seen: bool = false,
    /// Where the engine's input leaves the pointer, when it moves it.
    own_to: ?[2]i32 = null,

    /// Pointer motion below this many pixels is jitter.
    pub const min_move: i32 = 12;
    /// SendInput only queues its events. The raw input thread applies them,
    /// and sets the last-input tick and the pointer, a little later, and the
    /// tick moves in steps of 10 to 16 ms. So an input whose tick is at most
    /// this long after the engine's last SendInput is taken as the engine's
    /// own; user input in that time is missed.
    pub const own_ms: u32 = 64;

    /// Takes the current state as the baseline.
    pub fn ownInput(u: *UserInput, tick: u32, x: i32, y: i32) void {
        u.started = true;
        u.last_tick = tick;
        u.x = x;
        u.y = y;
        u.px = x;
        u.py = y;
    }

    /// The engine sent input with SendInput. `sent` is GetTickCount() read
    /// just before the call, (tick, x, y) the state read just after it
    /// (its events may not have landed yet), and `to` where the input
    /// leaves the pointer when it moves it.
    pub fn ownSent(u: *UserInput, sent: u32, tick: u32, x: i32, y: i32, to: ?[2]i32) void {
        // Calls less than `own_ms` apart are parts of one input.
        const joins = u.own_pending and sent -% u.own_last <= own_ms;
        if (!joins) {
            u.own_first = sent;
            u.own_seen = false;
        }
        u.own_last = sent;
        u.own_pending = true;
        u.own_to = if (joins) to orelse u.own_to else to;
        u.ownInput(tick, x, y);
    }

    /// One sample: the last-input tick and the pointer position now.
    /// Counts a new tick with the pointer where the previous sample saw it
    /// (a key or button press), or with the pointer at least `min_move`
    /// pixels from where the last counted move left it. Smaller moves are
    /// jitter: they count once they add up to `min_move`.
    pub fn sample(u: *UserInput, tick: u32, x: i32, y: i32) u64 {
        if (!u.started) {
            u.ownInput(tick, x, y);
            return u.count;
        }
        defer {
            u.px = x;
            u.py = y;
        }
        if (tick == u.last_tick) return u.count;
        u.last_tick = tick;
        var still = x == u.px and y == u.py;
        if (u.own_pending) {
            if (tick -% u.own_first <= (u.own_last -% u.own_first) +| own_ms) {
                // The newest input came with the engine's own: take it as
                // the engine's.
                u.x = x;
                u.y = y;
                u.own_seen = true;
                return u.count;
            }
            // The engine's input landed before this newer one, which is the
            // user's. Unless a sample saw it land, start from where it left
            // the pointer (to a pixel: SendInput's absolute coordinates).
            u.own_pending = false;
            if (!u.own_seen) if (u.own_to) |p| {
                u.x = p[0];
                u.y = p[1];
                still = @abs(@as(i64, x) - p[0]) <= 1 and @abs(@as(i64, y) - p[1]) <= 1;
            };
        }
        const dx: i64 = @as(i64, x) - u.x;
        const dy: i64 = @as(i64, y) - u.y;
        if (still) {
            u.count += 1;
        } else if (dx * dx + dy * dy >= min_move * min_move) {
            u.count += 1;
            u.x = x;
            u.y = y;
        }
        return u.count;
    }
};

// OCR grabs and the overlay's capture exclusion.

/// `WDA_EXCLUDEFROMCAPTURE` works from Windows 10 2004 (build 19041).
/// Earlier builds take it as `WDA_MONITOR`, which shows the window as a
/// black box in every capture.
pub fn excludesFromCapture(build: u32) bool {
    return build >= 19041;
}

/// Whether two rectangles overlap.
pub fn rectsMeet(a: dom.Rect, b: dom.Rect) bool {
    if (a.isEmpty() or b.isEmpty()) return false;
    return @as(i64, a.x) < @as(i64, b.x) + b.w and @as(i64, b.x) < @as(i64, a.x) + a.w and
        @as(i64, a.y) < @as(i64, b.y) + b.h and @as(i64, b.y) < @as(i64, a.y) + a.h;
}

/// How far apart a window's rectangle and the one UI Automation gave for
/// it may be, per edge: some versions leave out the invisible resize
/// borders (7 px at 96 DPI).
pub const window_slack: i64 = 32;

/// Whether `a` (GetWindowRect) is the window UI Automation reported as `b`.
pub fn sameWindow(a: dom.Rect, b: dom.Rect) bool {
    if (a.isEmpty() or b.isEmpty()) return false;
    const edges = [_][2]i64{
        .{ a.x, b.x },
        .{ a.y, b.y },
        .{ @as(i64, a.x) + a.w, @as(i64, b.x) + b.w },
        .{ @as(i64, a.y) + a.h, @as(i64, b.y) + b.h },
    };
    for (edges) |e| if (@abs(e[0] - e[1]) > window_slack) return false;
    return true;
}

pub const GrabSpan = struct { x: u32, y: u32, w: u32, h: u32 };

/// The part of screen rectangle `r` inside a grab of `w` x `h` pixels whose
/// top-left corner is screen point (gx, gy), in grab pixels; null when they
/// do not meet.
pub fn grabClip(gx: i32, gy: i32, w: u32, h: u32, r: dom.Rect) ?GrabSpan {
    if (r.isEmpty() or w == 0 or h == 0) return null;
    const x0 = @max(@as(i64, r.x) - gx, 0);
    const y0 = @max(@as(i64, r.y) - gy, 0);
    const x1 = @min(@as(i64, r.x) + r.w - gx, w);
    const y1 = @min(@as(i64, r.y) + r.h - gy, h);
    if (x0 >= x1 or y0 >= y1) return null;
    return .{ .x = @intCast(x0), .y = @intCast(y0), .w = @intCast(x1 - x0), .h = @intCast(y1 - y0) };
}

// UI change events (SetWinEventHook).

pub const event_system_foreground: u32 = 0x0003;
pub const event_system_menustart: u32 = 0x0004;
pub const event_system_menupopupend: u32 = 0x0007;
pub const event_system_dialogstart: u32 = 0x0010;
pub const event_system_dialogend: u32 = 0x0011;
pub const event_object_create: u32 = 0x8000;
pub const event_object_locationchange: u32 = 0x800B;
pub const event_object_end: u32 = 0x80FF;
pub const objid_window: i32 = 0;
pub const objid_caret: i32 = -8;
pub const objid_cursor: i32 = -9;

/// Whether a WinEvent means the app's UI changed. Caret and pointer
/// events and the location changes of anything but a whole window are
/// noise: a blinking caret or a moving pointer must not keep settle busy.
pub fn uiChange(event: u32, id_object: i32, id_child: i32) bool {
    if (id_object == objid_caret or id_object == objid_cursor) return false;
    if (event == event_object_locationchange) return id_object == objid_window and id_child == 0;
    return (event >= event_object_create and event <= event_object_end) or
        (event >= event_system_foreground and event <= event_system_menupopupend) or
        event == event_system_dialogstart or event == event_system_dialogend;
}

test "ghost input goes only to classic controls" {
    try std.testing.expectEqual(GhostClass.allow, ghostClass("Button"));
    try std.testing.expectEqual(GhostClass.allow, ghostClass("edit"));
    try std.testing.expectEqual(GhostClass.allow, ghostClass("RichEdit20W"));
    try std.testing.expectEqual(GhostClass.allow, ghostClass("RICHEDIT50W"));
    try std.testing.expectEqual(GhostClass.allow, ghostClass("#32770"));
    try std.testing.expectEqual(GhostClass.refuse, ghostClass("HwndWrapper[App;;4f1c]"));
    try std.testing.expectEqual(GhostClass.refuse, ghostClass("Windows.UI.Core.CoreWindow"));
    try std.testing.expectEqual(GhostClass.refuse, ghostClass("Chrome_RenderWidgetHostHWND"));
    try std.testing.expectEqual(GhostClass.refuse, ghostClass("Chrome_WidgetWin_1"));
    try std.testing.expectEqual(GhostClass.refuse, ghostClass("Qt5152QWindowIcon"));
    try std.testing.expectEqual(GhostClass.unverified, ghostClass("Notepad"));
    try std.testing.expectEqual(GhostClass.unverified, ghostClass(""));
    // Prefix entries need the whole prefix.
    try std.testing.expectEqual(GhostClass.unverified, ghostClass("Rich"));
    try std.testing.expect(ghostAllowed("Edit", &.{"Notepad"}));
    try std.testing.expect(ghostAllowed("Button", &.{"#32770"}));
    try std.testing.expect(!ghostAllowed("Edit", &.{"HwndWrapper[x]"}));
    try std.testing.expect(!ghostAllowed("Edit", &.{ "Static", "Chrome_WidgetWin_1" }));
    try std.testing.expect(!ghostAllowed("Notepad", &.{}));
    try std.testing.expect(!ghostAllowed("Chrome_RenderWidgetHostHWND", &.{"Chrome_WidgetWin_1"}));
}

test "posted mouse and key messages" {
    try std.testing.expectEqual(@as(isize, 0x0014_000A), pointLparam(10, 20));
    // Negative client coordinates keep their 16-bit two's complement.
    try std.testing.expectEqual(@as(isize, 0xFFFE_FFFF), pointLparam(-1, -2));
    try std.testing.expectEqual(@as(isize, 0x8000_7FFF), pointLparam(100_000, -100_000));
    var out: [7]Msg = undefined;
    var n = clickMessages(&out, .left, 5, 6, 1, true);
    try std.testing.expectEqual(@as(usize, 3), n);
    try std.testing.expectEqual(wm_mousemove, out[0].msg);
    try std.testing.expectEqual(wm_lbuttondown, out[1].msg);
    try std.testing.expectEqual(mk_lbutton, out[1].wparam);
    try std.testing.expectEqual(wm_lbuttonup, out[2].msg);
    try std.testing.expectEqual(@as(usize, 0), out[2].wparam);
    n = clickMessages(&out, .right, 5, 6, 2, true);
    try std.testing.expectEqual(@as(usize, 5), n);
    try std.testing.expectEqual(wm_rbuttondblclk, out[3].msg);
    n = clickMessages(&out, .left, 5, 6, 2, false);
    try std.testing.expectEqual(wm_lbuttondown, out[3].msg);
    n = clickMessages(&out, .middle, 0, 0, 9, false);
    try std.testing.expectEqual(@as(usize, 7), n);
    try std.testing.expectEqual(@as(usize, 0x0078_0000), wheelWparam(1));
    try std.testing.expectEqual(@as(usize, 0xFF88_0000), wheelWparam(-1));
    try std.testing.expectEqual(wheelWparam(270), wheelWparam(100_000));
    try std.testing.expectEqual(@as(isize, 0x001C_0001), keyLparam(0x1C, false, false));
    try std.testing.expectEqual(@as(isize, @as(i32, @bitCast(@as(u32, 0xC11C_0001)))), keyLparam(0x1C, true, true));
}

test "user input excludes the engine's own and pointer jitter" {
    var u: UserInput = .{};
    try std.testing.expectEqual(@as(u64, 0), u.sample(100, 50, 50));
    try std.testing.expectEqual(@as(u64, 0), u.sample(100, 50, 50));
    // A key press: the tick moves, the pointer does not.
    try std.testing.expectEqual(@as(u64, 1), u.sample(140, 50, 50));
    // Jitter of a few pixels is not counted.
    try std.testing.expectEqual(@as(u64, 1), u.sample(150, 53, 52));
    // A real move is.
    try std.testing.expectEqual(@as(u64, 2), u.sample(160, 80, 50));
    // The engine's own input resets the baseline, so it never counts.
    u.ownInput(170, 400, 300);
    try std.testing.expectEqual(@as(u64, 2), u.sample(170, 400, 300));
    try std.testing.expectEqual(@as(u64, 3), u.sample(171, 400, 300));
}

test "user input after a small drift still counts" {
    var u: UserInput = .{};
    u.ownInput(100, 500, 300);
    // A hand on the mouse nudges it 5 px: jitter, not counted.
    const c = u.sample(110, 505, 300);
    try std.testing.expectEqual(@as(u64, 0), c);
    // Then every key press with the pointer resting there counts.
    try std.testing.expectEqual(c + 1, u.sample(120, 505, 300));
    try std.testing.expectEqual(c + 2, u.sample(130, 505, 300));
    // Small drifts add up to a move from where the last counted one ended.
    try std.testing.expectEqual(c + 2, u.sample(140, 510, 300));
    try std.testing.expectEqual(c + 3, u.sample(150, 513, 300));
}

test "the engine's input lands after SendInput returns" {
    var u: UserInput = .{};
    u.ownInput(900, 200, 200);
    // A click at (900, 500): SendInput returned, nothing has landed yet.
    u.ownSent(1000, 900, 200, 200, .{ 900, 500 });
    try std.testing.expectEqual(@as(u64, 0), u.sample(900, 200, 200));
    // It lands: the tick moves and the pointer jumps 700 px. Not the user.
    try std.testing.expectEqual(@as(u64, 0), u.sample(1016, 900, 500));
    try std.testing.expectEqual(@as(u64, 0), u.sample(1016, 900, 500));
    // A key press later, pointer still, is the user's.
    try std.testing.expectEqual(@as(u64, 1), u.sample(1400, 900, 500));

    // Landed while nobody sampled, then the user pressed a key: the key
    // counts, the jump does not.
    u = .{};
    u.ownInput(900, 200, 200);
    u.ownSent(1000, 900, 200, 200, .{ 900, 500 });
    try std.testing.expectEqual(@as(u64, 0), u.sample(900, 200, 200));
    try std.testing.expectEqual(@as(u64, 1), u.sample(1500, 900, 500));
    // The same with a 3 px nudge instead: jitter.
    u = .{};
    u.ownInput(900, 200, 200);
    u.ownSent(1000, 900, 200, 200, .{ 900, 500 });
    try std.testing.expectEqual(@as(u64, 0), u.sample(1500, 903, 500));
    // A real move after it counts.
    try std.testing.expectEqual(@as(u64, 1), u.sample(1600, 930, 500));

    // Keys (no pointer move) in three back-to-back SendInput calls: one
    // input, whichever call's events set the tick.
    u = .{};
    u.ownInput(500, 10, 10);
    u.ownSent(1000, 500, 10, 10, null);
    u.ownSent(1001, 500, 10, 10, null);
    u.ownSent(1003, 500, 10, 10, null);
    try std.testing.expectEqual(@as(u64, 0), u.sample(1000, 10, 10));
    try std.testing.expectEqual(@as(u64, 0), u.sample(1016, 10, 10));
    try std.testing.expectEqual(@as(u64, 1), u.sample(1200, 10, 10));
    // A later input starts a new window; the tick wraps around safely.
    u.ownSent(0xFFFF_FFF0, 1200, 10, 10, null);
    try std.testing.expectEqual(@as(u64, 1), u.sample(0x0000_0010, 10, 10));
    try std.testing.expectEqual(@as(u64, 2), u.sample(0x0000_0100, 10, 10));
}

test "ghost input refuses what real input would not reach" {
    // A plain Static and a group box let real clicks through; a Static
    // with SS_NOTIFY and other buttons take them.
    try std.testing.expect(ghostHitPassesThrough("Static", 0x5000_0000));
    try std.testing.expect(ghostHitPassesThrough("STATIC", 0x0000_0012)); // SS_ETCHEDFRAME
    try std.testing.expect(!ghostHitPassesThrough("Static", ss_notify));
    try std.testing.expect(ghostHitPassesThrough("Button", 0x5000_0007));
    try std.testing.expect(!ghostHitPassesThrough("Button", 0x5001_0000)); // BS_PUSHBUTTON
    try std.testing.expect(!ghostHitPassesThrough("Button", 0x0000_0003)); // BS_AUTOCHECKBOX
    try std.testing.expect(!ghostHitPassesThrough("Edit", 0));
    // Keys never go to a dialog box itself.
    try std.testing.expect(!ghostFocusAllowed("#32770"));
    try std.testing.expect(ghostFocusAllowed("Edit"));
    // Tab and newline need key presses.
    try std.testing.expect(ghostTextAllowed("alice"));
    try std.testing.expect(ghostTextAllowed(""));
    try std.testing.expect(!ghostTextAllowed("alice\tsecret"));
    try std.testing.expect(!ghostTextAllowed("done\n"));
}

test "ghost client points in the window's own DPI" {
    // A DPI-unaware control on a 150% monitor: physical 180 is its 120.
    const unaware: DpiScale = .{ .window = 96, .monitor = 144 };
    try std.testing.expect(unaware.scaled());
    try std.testing.expectEqual(@as(i32, 120), unaware.apply(180));
    try std.testing.expectEqual(@as(i32, 121), unaware.apply(181));
    try std.testing.expectEqual(@as(i32, -2), unaware.apply(-3));
    // System aware at 144 DPI on a 96 DPI monitor: the other way.
    try std.testing.expectEqual(@as(i32, 150), (DpiScale{ .window = 144, .monitor = 96 }).apply(100));
    // Per-monitor aware: unchanged.
    const same: DpiScale = .{ .window = 144, .monitor = 144 };
    try std.testing.expect(!same.scaled());
    try std.testing.expectEqual(@as(i32, 181), same.apply(181));
    // Huge values stay in range.
    try std.testing.expectEqual(@as(i32, std.math.maxInt(i32)), (DpiScale{ .window = 480, .monitor = 96 }).apply(std.math.maxInt(i64)));
    try std.testing.expectEqual(@as(i32, std.math.minInt(i32)), same.apply(std.math.minInt(i64)));
}

test "ocr blanks the windows over its target" {
    try std.testing.expect(!excludesFromCapture(17763)); // 10 1809
    try std.testing.expect(!excludesFromCapture(18363)); // 10 1909
    try std.testing.expect(excludesFromCapture(19041));
    try std.testing.expect(excludesFromCapture(22631));
    try std.testing.expect(!excludesFromCapture(0));

    const target: dom.Rect = .{ .x = 100, .y = 100, .w = 800, .h = 600 };
    // The window rectangle with or without the invisible borders.
    try std.testing.expect(sameWindow(target, target));
    try std.testing.expect(sameWindow(.{ .x = 93, .y = 100, .w = 814, .h = 607 }, target));
    try std.testing.expect(!sameWindow(.{ .x = 100, .y = 100, .w = 400, .h = 600 }, target));
    try std.testing.expect(!sameWindow(.{}, .{}));

    try std.testing.expect(rectsMeet(target, .{ .x = 850, .y = 650, .w = 100, .h = 100 }));
    try std.testing.expect(!rectsMeet(target, .{ .x = 900, .y = 100, .w = 100, .h = 100 })); // touching
    try std.testing.expect(!rectsMeet(target, .{ .x = 0, .y = 0, .w = 0, .h = 50 }));

    // A window over the grab's bottom-right corner, in grab pixels.
    const s = grabClip(100, 100, 800, 600, .{ .x = 850, .y = 650, .w = 100, .h = 100 }).?;
    try std.testing.expectEqual(GrabSpan{ .x = 750, .y = 550, .w = 50, .h = 50 }, s);
    // One covering it all.
    try std.testing.expectEqual(GrabSpan{ .x = 0, .y = 0, .w = 800, .h = 600 }, grabClip(100, 100, 800, 600, .{ .x = -5000, .y = -5000, .w = 20000, .h = 20000 }).?);
    try std.testing.expect(grabClip(100, 100, 800, 600, .{ .x = 0, .y = 0, .w = 100, .h = 100 }) == null);
    try std.testing.expect(grabClip(0, 0, 0, 600, .{ .x = 0, .y = 0, .w = 100, .h = 100 }) == null);
    const far = grabClip(std.math.minInt(i32), 0, 10, 10, .{ .x = std.math.maxInt(i32), .y = 0, .w = std.math.maxInt(i32), .h = 5 });
    try std.testing.expect(far == null);
}

test "win events that count as UI changes" {
    try std.testing.expect(uiChange(event_object_create, 5, 0));
    try std.testing.expect(uiChange(0x800C, 0, 3)); // name change
    try std.testing.expect(uiChange(event_system_foreground, 0, 0));
    try std.testing.expect(uiChange(0x0006, 0, 0)); // popup menu start
    try std.testing.expect(uiChange(event_object_locationchange, objid_window, 0));
    try std.testing.expect(!uiChange(event_object_locationchange, objid_window, 4));
    try std.testing.expect(!uiChange(event_object_locationchange, -4, 0));
    try std.testing.expect(!uiChange(0x800E, objid_caret, 0));
    try std.testing.expect(!uiChange(event_object_create, objid_cursor, 0));
    try std.testing.expect(!uiChange(0x0001, 0, 0)); // sound
    try std.testing.expect(!uiChange(0x4E00, 0, 0)); // outside both ranges
}

// The on-screen agent cursor (overlay_win32.zig): timing, layout and
// drawing. Pure, so it is tested here; the overlay thread only moves
// windows and hands these pixels to UpdateLayeredWindow.

// The same timing and sizes as the X11 overlay (overlay_x11.zig).
pub const overlay_move_ms: i64 = 180;
pub const overlay_drag_move_ms: i64 = 420;
pub const overlay_ripple_ms: i64 = 420;
pub const overlay_fade_ms: i64 = 220;
pub const overlay_ring_ms: i64 = 3000;
pub const overlay_drag_ms: i64 = 1400;
/// The cursor fades out this long after the last command.
pub const overlay_idle_ms: i64 = 12000;

pub const OverlayColors = struct { accent: u32 = 0x2563eb, bg: u32 = 0x0a0e17, fg: u32 = 0xf0f4fa };

/// The point `elapsed` ms into a glide of `dur` ms from (x0, y0) to
/// (x1, y1), eased out.
pub fn glidePoint(x0: i32, y0: i32, x1: i32, y1: i32, elapsed: i64, dur: i64) [2]i32 {
    if (dur <= 0 or elapsed >= dur) return .{ x1, y1 };
    const t = raster.easeOut(@as(f32, @floatFromInt(@max(elapsed, 0))) / @as(f32, @floatFromInt(dur)));
    const fx: f32 = @floatFromInt(x0);
    const fy: f32 = @floatFromInt(y0);
    return .{
        @intFromFloat(@round(fx + (@as(f32, @floatFromInt(x1)) - fx) * t)),
        @intFromFloat(@round(fy + (@as(f32, @floatFromInt(y1)) - fy) * t)),
    };
}

/// Constant alpha (0..255) of a surface that starts fading `fade_at` ms
/// after it was shown; null once it is gone.
pub fn fadeAlpha(elapsed: i64, fade_at: i64, reduce_motion: bool) ?u8 {
    if (elapsed < fade_at) return 255;
    if (reduce_motion) return null;
    const into = elapsed - fade_at;
    if (into >= overlay_fade_ms) return null;
    return @intCast(255 - @divTrunc(into * 255, overlay_fade_ms));
}

/// The arrow's size at 96 DPI (`raster.cursor` scale).
const cursor_scale: f32 = 1.55;

/// Half the side of the square cursor surface; the hot spot is its centre.
pub fn cursorHalf(scale: f32) u32 {
    const arrow = raster.cursorSize(cursor_scale * scale);
    const ring: u32 = @intFromFloat(@ceil(36 * scale));
    return @max(@max(arrow.w, arrow.h), ring) + 2;
}

/// Draws the agent cursor with its tip at the canvas centre: an accent halo
/// and ring, a click ripple at progress `ripple` (0..1, null for none) and a
/// dark arrow with a light outline. Ghost input (the user's pointer stays)
/// outlines the arrow in the accent instead.
pub fn drawCursor(c: raster.Canvas, scale: f32, colors: OverlayColors, ripple: ?f32, ghost: bool) void {
    c.clear();
    const cx: f32 = @floatFromInt(c.w / 2);
    const cy: f32 = @floatFromInt(c.h / 2);
    raster.glow(c, cx, cy, 3 * scale, 26 * scale, .{ .rgb = colors.accent, .a = 0.30 });
    raster.strokeCircleEdged(c, cx, cy, 13 * scale, 1.6 * scale, 0.8 * scale, .{ .rgb = colors.accent, .a = 0.85 });
    if (ripple) |t| raster.ripple(c, cx, cy, 8 * scale, 34 * scale, t, .{ .rgb = colors.accent });
    const outline: raster.Color = if (ghost) .{ .rgb = colors.accent } else raster.cursor_outline;
    raster.cursor(c, cx, cy, cursor_scale * scale, raster.cursor_fill, outline);
}

pub const Rect = struct { x: i32, y: i32, w: i32, h: i32 };

/// Where a target ring and its callout go: `win` in screen pixels, `box`
/// and the pill's top-left corner relative to `win`.
pub const RingLayout = struct {
    win: Rect,
    box: Rect,
    pill_x: i32,
    pill_y: i32,
    font: u32,
};

/// Lays out a ring around the target (x, y, w, h), cut to the monitor
/// `mon`, with a callout below-right of the cursor at its centre, or above
/// the box when there is no room below.
/// The box is at least 24 px and at most 4096 px a side.
pub fn ringLayout(tx: i32, ty: i32, tw: i32, th: i32, label: []const u8, scale: f32, mon: Rect) RingLayout {
    const x0 = std.math.clamp(@as(i64, tx), mon.x, @as(i64, mon.x) + mon.w);
    const y0 = std.math.clamp(@as(i64, ty), mon.y, @as(i64, mon.y) + mon.h);
    const x: i32 = @intCast(x0);
    const y: i32 = @intCast(y0);
    const w: i32 = @intCast(std.math.clamp(@as(i64, tx) + @max(tw, 0), x0, @as(i64, mon.x) + mon.w) - x0);
    const h: i32 = @intCast(std.math.clamp(@as(i64, ty) + @max(th, 0), y0, @as(i64, mon.y) + mon.h) - y0);
    const m: i32 = @intFromFloat(@ceil(6 * scale));
    const min: i32 = @intFromFloat(@ceil(24 * scale));
    const bw = std.math.clamp(w, min, 4096) + 2 * m;
    const bh = std.math.clamp(h, min, 4096) + 2 * m;
    const bx = x + @divTrunc(w, 2) - @divTrunc(bw, 2);
    const by = y + @divTrunc(h, 2) - @divTrunc(bh, 2);
    const font: u32 = @max(1, @as(u32, @intFromFloat(@round(scale))));
    const has_label = label.len > 0;
    const ps = raster.pillSize(label, font);
    const pw: i32 = if (has_label) @intCast(ps.w) else 0;
    const ph: i32 = if (has_label) @intCast(ps.h) else 0;
    const gap: i32 = if (has_label) @intFromFloat(@ceil(4 * scale)) else 0;
    // The pill goes right of the agent cursor's arrow (its tip at the
    // target's centre) and below the box, or above it near the bottom of
    // the monitor, on the monitor: it covers neither the target nor the
    // cursor (`raster.calloutPos`).
    const arrow = raster.cursorSize(cursor_scale * scale);
    const at = raster.calloutPos(.{ bx, by, bw, bh }, .{ bx + @divTrunc(bw, 2), by + @divTrunc(bh, 2) }, arrow.w, arrow.h, @intCast(pw), @intCast(ph), gap, .{ mon.x, mon.y, mon.w, mon.h });
    const px = if (has_label) at[0] else bx;
    const py = if (has_label) at[1] else by;
    const left = @min(bx, px);
    const top = @min(by, py);
    const right = @max(bx + bw, px + pw);
    const bottom = @max(by + bh, py + ph);
    return .{
        .win = .{ .x = left, .y = top, .w = right - left, .h = bottom - top },
        .box = .{ .x = bx - left, .y = by - top, .w = bw, .h = bh },
        .pill_x = px - left,
        .pill_y = py - top,
        .font = font,
    };
}

/// Draws a ring layout: a rounded box in the accent (faint fill, strong
/// edge) and the callout pill.
pub fn drawRing(c: raster.Canvas, l: RingLayout, label: []const u8, scale: f32, colors: OverlayColors) void {
    c.clear();
    const b = l.box;
    const fx: f32 = @floatFromInt(b.x);
    const fy: f32 = @floatFromInt(b.y);
    const fw: f32 = @floatFromInt(b.w);
    const fh: f32 = @floatFromInt(b.h);
    const r = 8 * scale;
    const sw = 2 * scale;
    raster.fillRoundRect(c, fx + sw, fy + sw, fw - 2 * sw, fh - 2 * sw, r, .{ .rgb = colors.accent, .a = 0.10 });
    raster.strokeRoundRectEdged(c, fx + sw, fy + sw, fw - 2 * sw, fh - 2 * sw, r, sw, scale, .{ .rgb = colors.accent, .a = 0.9 });
    if (label.len > 0) raster.pill(c, @floatFromInt(l.pill_x), @floatFromInt(l.pill_y), label, l.font, .{ .rgb = colors.bg, .a = 0.94 }, .{ .rgb = colors.fg }, .{ .rgb = colors.accent });
}

/// The window for a drag from (x, y) to (to_x, to_y): both points plus a
/// margin, clamped to 4096 px a side.
pub fn dragRect(x: i32, y: i32, to_x: i32, to_y: i32, scale: f32) Rect {
    const m: i32 = @intFromFloat(@ceil(14 * scale));
    const left = @min(x, to_x) - m;
    const top = @min(y, to_y) - m;
    return .{ .x = left, .y = top, .w = @min(@max(x, to_x) + m - left, 4096), .h = @min(@max(y, to_y) + m - top, 4096) };
}

/// A dotted accent path from (x0, y0) to (x1, y1) (canvas pixels), a dot at
/// the start and a ring at the end.
pub fn drawDrag(c: raster.Canvas, x0: f32, y0: f32, x1: f32, y1: f32, scale: f32, colors: OverlayColors) void {
    c.clear();
    const accent: raster.Color = .{ .rgb = colors.accent, .a = 0.85 };
    const len = std.math.hypot(x1 - x0, y1 - y0);
    const step = 7 * scale;
    const n: u32 = @intFromFloat(@min(@floor(len / step), 2000));
    var i: u32 = 1;
    while (i < n) : (i += 1) {
        const t = @as(f32, @floatFromInt(i)) * step / len;
        raster.fillCircleEdged(c, x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, 1.6 * scale, 0.7 * scale, accent);
    }
    raster.fillCircleEdged(c, x0, y0, 3.5 * scale, 0.8 * scale, accent);
    raster.strokeCircleEdged(c, x1, y1, 8 * scale, 2 * scale, 0.8 * scale, accent);
}

test "overlay timing" {
    try std.testing.expectEqual([2]i32{ 0, 0 }, glidePoint(0, 0, 100, 50, 0, 140));
    try std.testing.expectEqual([2]i32{ 100, 50 }, glidePoint(0, 0, 100, 50, 140, 140));
    try std.testing.expectEqual([2]i32{ 100, 50 }, glidePoint(0, 0, 100, 50, 5, 0));
    const mid = glidePoint(0, 0, 100, 0, 70, 140);
    // Eased out: past halfway at half time.
    try std.testing.expect(mid[0] > 50 and mid[0] < 100);
    try std.testing.expectEqual(@as(?u8, 255), fadeAlpha(10, 100, false));
    try std.testing.expectEqual(@as(?u8, 255), fadeAlpha(100, 100, false));
    try std.testing.expect(fadeAlpha(100 + overlay_fade_ms / 2, 100, false).? < 200);
    try std.testing.expectEqual(@as(?u8, null), fadeAlpha(100 + overlay_fade_ms, 100, false));
    try std.testing.expectEqual(@as(?u8, null), fadeAlpha(101, 100, true));
}

test "overlay cursor pixels" {
    const half = cursorHalf(1);
    const side = 2 * half;
    var px: [96 * 96]u32 = undefined;
    try std.testing.expect(side <= 96);
    const c = raster.Canvas.init(&px, side, side);
    drawCursor(c, 1, .{}, null, false);
    // The arrow body just right of and below the tip is dark and opaque.
    const body = c.get(@intCast(half + 3), @intCast(half + 9));
    try std.testing.expectEqual(@as(u32, 0xff), body >> 24);
    try std.testing.expect((body & 0xff) < 0x40);
    // A corner is transparent.
    try std.testing.expectEqual(@as(u32, 0), c.get(0, 0));
    // Up-left of the tip only the accent halo shows: partly transparent, blue.
    const halo = c.get(@intCast(half - 6), @intCast(half - 6));
    try std.testing.expect(halo >> 24 > 0 and halo >> 24 < 0xff);
    try std.testing.expect((halo & 0xff) > ((halo >> 16) & 0xff));
    // A ripple adds a ring well outside the halo.
    drawCursor(c, 1, .{}, 0.5, false);
    var ring_found = false;
    for (0..half) |i| {
        if (c.get(@intCast(half - i), @intCast(half)) >> 24 > 0x30 and i > 18) ring_found = true;
    }
    try std.testing.expect(ring_found);
}

test "overlay callout covers neither the target nor the cursor" {
    const mon: Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    const arrow = raster.cursorSize(cursor_scale);
    for ([_][4]i32{ .{ 400, 300, 120, 30 }, .{ 400, 300, 16, 16 }, .{ 1880, 500, 30, 20 }, .{ 400, 1060, 120, 18 } }) |t| {
        const l = ringLayout(t[0], t[1], t[2], t[3], "Export PDF", 1, mon);
        const ps = raster.pillSize("Export PDF", 1);
        const pill = [4]i32{ l.win.x + l.pill_x, l.win.y + l.pill_y, @intCast(ps.w), @intCast(ps.h) };
        const box = [4]i32{ l.win.x + l.box.x, l.win.y + l.box.y, l.box.w, l.box.h };
        const tip = [2]i32{ box[0] + @divTrunc(box[2], 2), box[1] + @divTrunc(box[3], 2) };
        const cur = [4]i32{ tip[0], tip[1], @intCast(arrow.w), @intCast(arrow.h) };
        for ([_][4]i32{ box, cur }) |o| {
            const meet = pill[0] < o[0] + o[2] and o[0] < pill[0] + pill[2] and pill[1] < o[1] + o[3] and o[1] < pill[1] + pill[3];
            try std.testing.expect(!meet);
        }
        try std.testing.expect(pill[0] >= 0 and pill[0] + pill[2] <= 1920 and pill[1] >= 0 and pill[1] + pill[3] <= 1080);
    }
    // A grey theme accent still gets a ring edge that shows.
    var px: [200 * 120]u32 = undefined;
    const l = ringLayout(40, 30, 60, 24, "", 1, mon);
    const c = raster.Canvas.init(px[0..@intCast(l.win.w * l.win.h)], @intCast(l.win.w), @intCast(l.win.h));
    drawRing(c, l, "", 1, .{ .accent = 0x808080 });
    var dark = false;
    for (c.px) |p| {
        if (p >> 24 > 0xc0 and (p & 0xff) < 0x30) dark = true;
    }
    try std.testing.expect(dark);
}

test "overlay ring layout and pixels" {
    const mon: Rect = .{ .x = 0, .y = 0, .w = 1920, .h = 1080 };
    var l = ringLayout(400, 300, 120, 30, "Export", 1, mon);
    // Callout below the box, the box centred on the target.
    try std.testing.expect(l.pill_y > l.box.y);
    try std.testing.expectEqual(@as(i32, 400 + 60), l.win.x + l.box.x + @divTrunc(l.box.w, 2));
    try std.testing.expectEqual(@as(i32, 300 + 15), l.win.y + l.box.y + @divTrunc(l.box.h, 2));
    // At the bottom of the screen it goes above.
    l = ringLayout(400, 1060, 120, 18, "Export", 1, mon);
    try std.testing.expect(l.pill_y < l.box.y);
    // Near the right edge the pill stays on the monitor.
    l = ringLayout(1900, 500, 10, 10, "A long label here", 1, mon);
    try std.testing.expect(l.win.x + l.pill_x + @as(i32, @intCast(raster.pillSize("A long label here", 1).w)) <= 1920);
    // Tiny targets get a box of at least 24 px; no label, no pill.
    l = ringLayout(10, 500, 2, 2, "", 1, mon);
    try std.testing.expect(l.box.w >= 24 and l.box.h >= 24);
    try std.testing.expectEqual(l.box.w, l.win.w);
    // Hostile sizes stay bounded.
    l = ringLayout(0, 0, std.math.maxInt(i32) / 4, -5, "x", 2, mon);
    try std.testing.expect(l.win.w <= 4096 + 64 and l.win.h <= 4096 + 128);

    l = ringLayout(400, 300, 60, 24, "Save", 1, mon);
    const w: u32 = @intCast(l.win.w);
    const h: u32 = @intCast(l.win.h);
    var px: [200 * 120]u32 = undefined;
    try std.testing.expect(w * h <= px.len);
    const c = raster.Canvas.init(&px, w, h);
    drawRing(c, l, "Save", 1, .{});
    // The box edge is strong accent; its middle is a faint tint.
    const edge = c.get(l.box.x + 2, l.box.y + @divTrunc(l.box.h, 2));
    try std.testing.expect(edge >> 24 > 0x90);
    const mid = c.get(l.box.x + @divTrunc(l.box.w, 2), l.box.y + @divTrunc(l.box.h, 2));
    try std.testing.expect(mid >> 24 > 0 and mid >> 24 < 0x40);
    // The pill is nearly opaque and dark.
    const pill = c.get(l.pill_x + 4, l.pill_y + @divTrunc(@as(i32, @intCast(raster.pillSize("Save", 1).h)), 2));
    try std.testing.expect(pill >> 24 > 0xd0);
}

test "overlay drag pixels" {
    const r = dragRect(100, 100, 160, 120, 1);
    try std.testing.expectEqual(@as(i32, 86), r.x);
    try std.testing.expectEqual(@as(i32, 60 + 28), r.w);
    var px: [100 * 60]u32 = undefined;
    const c = raster.Canvas.init(&px, @intCast(r.w), @intCast(r.h));
    drawDrag(c, 14, 14, 74, 34, 1, .{});
    try std.testing.expect(c.get(14, 14) >> 24 > 0xc0);
    try std.testing.expect(c.get(74 + 8, 34) >> 24 > 0x80);
    try std.testing.expectEqual(@as(u32, 0), c.get(0, @intCast(r.h - 1)));
    // A zero-length drag draws without dividing by zero.
    drawDrag(c, 20, 20, 20, 20, 1, .{});
}

// OCR (ocr_winrt.zig).

/// Where row 0 starts and how far apart rows are in a locked SoftwareBitmap
/// plane, or null when the plane does not hold `w` x `h` BGRA pixels inside
/// the `cap` bytes Windows handed out.
pub fn ocrRowCopy(start: i32, stride: i32, plane_h: i32, w: u32, h: u32, cap: u32) ?struct { start: usize, stride: usize } {
    if (start < 0 or stride <= 0 or plane_h < 0 or @as(u32, @intCast(plane_h)) < h or w == 0 or h == 0) return null;
    const st: u64 = @intCast(stride);
    if (st < @as(u64, w) * 4) return null;
    const end = @as(u64, @intCast(start)) + st * (h - 1) + @as(u64, w) * 4;
    if (end > cap or start & 3 != 0 or stride & 3 != 0) return null;
    return .{ .start = @intCast(start), .stride = @intCast(st) };
}

/// A word's box from OCR (float pixels in the bitmap) as a whole-pixel
/// rectangle; nonsense values give an empty one.
pub fn ocrBox(x: f32, y: f32, w: f32, h: f32) dom.Rect {
    const lim: f32 = 1 << 20;
    if (!(std.math.isFinite(x) and std.math.isFinite(y) and std.math.isFinite(w) and std.math.isFinite(h))) return .{};
    if (@abs(x) > lim or @abs(y) > lim or w <= 0 or h <= 0 or w > lim or h > lim) return .{};
    return .{ .x = @intFromFloat(@round(x)), .y = @intFromFloat(@round(y)), .w = @intFromFloat(@max(@round(w), 1)), .h = @intFromFloat(@max(@round(h), 1)) };
}

test "ocr bitmap rows and word boxes" {
    const r = ocrRowCopy(0, 400, 50, 100, 50, 400 * 50).?;
    try std.testing.expectEqual(@as(usize, 400), r.stride);
    try std.testing.expect(ocrRowCopy(0, 400, 50, 100, 50, 400 * 50 - 1) == null);
    try std.testing.expect(ocrRowCopy(0, 396, 50, 100, 50, 1 << 20) == null); // rows overlap
    try std.testing.expect(ocrRowCopy(-4, 400, 50, 100, 50, 1 << 20) == null);
    try std.testing.expect(ocrRowCopy(0, 400, 49, 100, 50, 1 << 20) == null);
    try std.testing.expect(ocrRowCopy(2, 400, 50, 100, 50, 1 << 20) == null); // misaligned
    try std.testing.expect(ocrRowCopy(16, 512, 50, 100, 50, 16 + 512 * 49 + 400).?.start == 16);
    const b = ocrBox(10.4, 20.6, 30.5, 0.4);
    try std.testing.expectEqual(@as(i32, 10), b.x);
    try std.testing.expectEqual(@as(i32, 21), b.y);
    try std.testing.expectEqual(@as(i32, 31), b.w);
    try std.testing.expectEqual(@as(i32, 1), b.h);
    try std.testing.expect(ocrBox(std.math.nan(f32), 0, 1, 1).isEmpty());
    try std.testing.expect(ocrBox(0, 0, -1, 1).isEmpty());
    try std.testing.expect(ocrBox(1e30, 0, 1, 1).isEmpty());
}
