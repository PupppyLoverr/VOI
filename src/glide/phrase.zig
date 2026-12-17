//! Tier 0: turns common spoken or typed commands into actions with no model.
//!
//! `parse` returns a typed `Command`, or null when the text needs a model
//! ("summarize this page", "reply to Sam saying I'm late"). Tier 0 commands
//! (open an app or URL, scroll, key combinations, typing, platform shortcuts)
//! run directly. Tier 1 shapes (`<verb> <target>`, `set <target> to <value>`,
//! `enter <value> in <target>`) come back as `.target` for `resolve.zig` to
//! match against the Desktop DOM.
//!
//! Matching is case-insensitive and ignores politeness ("please", "can you")
//! and articles. Typed text keeps its original case. Anything that looks like
//! more than one step ("open Safari and go to github.com") goes to the model.
//!
//! When in doubt a phrase goes to the model: a slow answer costs less than
//! typing a request into a field. Only `type <text>` (or quoted text after
//! `write`) types, and text that describes what to write rather than being
//! it ("write an email to Bob", "type a reply to Sam", "enter my email in
//! the email field") is a request for the model.

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom.zig");
const backend = @import("backend.zig");

pub const Verb = enum { click, select, check, uncheck, toggle, focus, open, expand, collapse, set };

pub const Combo = struct {
    /// A canonical key name from `backend.Key` ("enter", "f5", "s"). Static memory.
    key: []const u8,
    mods: backend.Modifiers = .{},
};

pub const Target = struct {
    verb: Verb,
    /// What to look for, e.g. "export pdf". A slice of the input.
    text: []const u8,
    /// For `.set`: the value to enter.
    value: []const u8 = "",
    /// A role named in the phrase ("the send button").
    role: ?dom.Role = null,
};

pub const Command = union(enum) {
    /// Open or focus an app. `or_element` is set for "open <x>", which acts
    /// on a matching element when one exists and opens the app otherwise.
    open_app: struct { name: []const u8, or_element: bool = false },
    /// A URL or bare domain, as written; add a scheme before opening.
    open_url: []const u8,
    /// Wheel notches as `backend.InputEvent.scroll` takes them: `dy > 0`
    /// scrolls up (content moves down), `dy < 0` down, `dx > 0` right,
    /// `dx < 0` left.
    scroll: struct { dx: i32 = 0, dy: i32 = 0 },
    key: Combo,
    type_text: []const u8,
    /// The platform find shortcut, then the text.
    find: []const u8,
    target: Target,
};

const is_mac = builtin.os.tag == .macos;
/// The platform's shortcut modifier: Command on macOS, Control elsewhere.
pub const primary: backend.Modifiers = if (is_mac) .{ .super = true } else .{ .ctrl = true };

/// Platform shortcut by name ("copy", "redo", "new tab", ...).
pub fn shortcut(name: []const u8) ?Combo {
    if (std.mem.eql(u8, name, "redo")) return switch (builtin.os.tag) {
        .macos => .{ .key = "z", .mods = .{ .super = true, .shift = true } },
        .windows => .{ .key = "y", .mods = .{ .ctrl = true } },
        else => .{ .key = "z", .mods = .{ .ctrl = true, .shift = true } },
    };
    for (shortcuts) |s| if (std.mem.eql(u8, s[0], name)) return .{ .key = s[1], .mods = primary };
    return null;
}

const shortcuts = [_][2][]const u8{
    .{ "copy", "c" },       .{ "cut", "x" },    .{ "paste", "v" },   .{ "undo", "z" },
    .{ "select all", "a" }, .{ "save", "s" },   .{ "new tab", "t" }, .{ "close tab", "w" },
    .{ "new window", "n" }, .{ "reload", "r" }, .{ "refresh", "r" }, .{ "find", "f" },
};

const aliases = [_][2][]const u8{
    .{ "select everything", "select all" }, .{ "open new tab", "new tab" },
    .{ "open new window", "new window" },   .{ "redo", "redo" },
};

/// Parses `cmd+shift+t`, `ctrl shift t`, `control plus s`, `the enter key`.
/// `cmd` means Command on macOS and Control elsewhere; `super`, `win` and
/// `meta` mean the Windows / Super key. Exactly one non-modifier key is required.
pub fn parseCombo(text: []const u8) ?Combo {
    var mods: backend.Modifiers = .{};
    var key: ?[]const u8 = null;
    var buf: [16][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, text, " +\t");
    while (it.next()) |tok| {
        if (tok.len > 1 and std.mem.indexOfScalar(u8, tok, '-') != null) {
            var parts = std.mem.tokenizeScalar(u8, tok, '-');
            while (parts.next()) |p| {
                if (n == buf.len) return null;
                buf[n] = p;
                n += 1;
            }
        } else {
            if (n == buf.len) return null;
            buf[n] = tok;
            n += 1;
        }
    }
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var lw: [16]u8 = undefined;
        if (buf[i].len > lw.len) return null;
        const t = std.ascii.lowerString(&lw, buf[i]);
        // Not "button": "press the delete button" names an on-screen control,
        // not the Delete key.
        if (oneOf(t, &.{ "the", "key", "keys", "and", "plus", "arrow" })) continue;
        if (modifier(t)) |m| {
            mods = @bitCast(@as(u8, @bitCast(mods)) | @as(u8, @bitCast(m)));
            continue;
        }
        var k = keyName(t);
        if (std.mem.eql(u8, t, "page") and i + 1 < n) {
            var lw2: [16]u8 = undefined;
            if (buf[i + 1].len <= lw2.len) {
                const nx = std.ascii.lowerString(&lw2, buf[i + 1]);
                if (std.mem.eql(u8, nx, "up")) k = "pageup";
                if (std.mem.eql(u8, nx, "down")) k = "pagedown";
                if (k != null) i += 1;
            }
        }
        if (k == null or key != null) return null;
        key = k;
    }
    return .{ .key = key orelse return null, .mods = mods };
}

fn modifier(t: []const u8) ?backend.Modifiers {
    if (oneOf(t, &.{ "cmd", "command", "\u{2318}" })) return if (is_mac) .{ .super = true } else .{ .ctrl = true };
    if (oneOf(t, &.{ "ctrl", "control", "ctl", "\u{2303}" })) return .{ .ctrl = true };
    if (oneOf(t, &.{ "alt", "option", "opt", "\u{2325}" })) return .{ .alt = true };
    if (oneOf(t, &.{ "shift", "\u{21e7}" })) return .{ .shift = true };
    if (oneOf(t, &.{ "super", "win", "windows", "meta" })) return .{ .super = true };
    return null;
}

const key_aliases = [_][2][]const u8{
    .{ "enter", "enter" },   .{ "return", "enter" },        .{ "tab", "tab" },           .{ "escape", "escape" },
    .{ "esc", "escape" },    .{ "backspace", "backspace" }, .{ "delete", "delete" },     .{ "del", "delete" },
    .{ "space", "space" },   .{ "spacebar", "space" },      .{ "up", "up" },             .{ "down", "down" },
    .{ "left", "left" },     .{ "right", "right" },         .{ "home", "home" },         .{ "end", "end" },
    .{ "pageup", "pageup" }, .{ "pgup", "pageup" },         .{ "pagedown", "pagedown" }, .{ "pgdn", "pagedown" },
    .{ "minus", "-" },       .{ "equals", "=" },            .{ "equal", "=" },           .{ "comma", "," },
    .{ "period", "." },      .{ "dot", "." },               .{ "slash", "/" },           .{ "backslash", "\\" },
    .{ "semicolon", ";" },   .{ "apostrophe", "'" },        .{ "backtick", "`" },
};
const function_keys = [_][]const u8{ "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12" };
const singles = "abcdefghijklmnopqrstuvwxyz0123456789`-=[]\\;',./";

/// Canonical key name for a lowercase word, or null.
fn keyName(t: []const u8) ?[]const u8 {
    for (key_aliases) |a| if (std.mem.eql(u8, a[0], t)) return a[1];
    for (function_keys) |f| if (std.mem.eql(u8, f, t)) return f;
    if (t.len == 1) if (std.mem.indexOfScalar(u8, singles, t[0])) |i| return singles[i..][0..1];
    return null;
}

/// Words of the input with positions, matched lowercase, sliced in original case.
const Words = struct {
    src: []const u8,
    low: []const u8,
    start: [max]u16 = undefined,
    end: [max]u16 = undefined,
    len: usize = 0,

    const max = 64;

    fn init(src: []const u8, low: []const u8) ?Words {
        var w: Words = .{ .src = src, .low = low };
        var i: usize = 0;
        while (i < low.len) {
            while (i < low.len and std.ascii.isWhitespace(low[i])) i += 1;
            if (i == low.len) break;
            const s = i;
            while (i < low.len and !std.ascii.isWhitespace(low[i])) i += 1;
            var e = i;
            while (e > s and std.mem.indexOfScalar(u8, ",.!?;:", low[e - 1]) != null) e -= 1;
            if (e == s) continue;
            if (w.len == max) return null;
            w.start[w.len] = @intCast(s);
            w.end[w.len] = @intCast(e);
            w.len += 1;
        }
        return w;
    }

    fn at(w: *const Words, i: usize) []const u8 {
        return w.low[w.start[i]..w.end[i]];
    }

    /// Original-case text of words `[from, to)`.
    fn span(w: *const Words, from: usize, to: usize) []const u8 {
        if (from >= to) return "";
        return w.src[w.start[from]..w.end[to - 1]];
    }

    /// Original-case text from word `from` to the end of the input, untrimmed
    /// of punctuation (for typed text).
    fn tail(w: *const Words, from: usize) []const u8 {
        if (from >= w.len) return "";
        return std.mem.trim(u8, w.src[w.start[from]..], " \t\r\n");
    }

    /// If words from `from` spell `phrase` (space-separated), the index after it.
    fn match(w: *const Words, from: usize, to: usize, phrase: []const u8) ?usize {
        var i = from;
        var it = std.mem.tokenizeScalar(u8, phrase, ' ');
        while (it.next()) |p| : (i += 1) {
            if (i >= to or !std.mem.eql(u8, w.at(i), p)) return null;
        }
        return i;
    }

    fn find(w: *const Words, from: usize, to: usize, word: []const u8) ?usize {
        if (from >= to) return null;
        for (from..to) |i| if (std.mem.eql(u8, w.at(i), word)) return i;
        return null;
    }
};

const lead_fillers = [_][]const u8{
    "please",  "pls",       "kindly",    "just",     "hey",   "ok",           "okay",      "now",
    "can you", "could you", "would you", "will you", "can u", "go ahead and", "i want to", "i'd like to",
    "you can",
};
const trail_fillers = [_][]const u8{ "please", "for me", "now", "thanks", "thank you" };
const step_verbs = [_][]const u8{
    "open",   "launch", "start", "click",   "press",  "tap",    "hit",    "type", "write",  "enter",
    "select", "choose", "check", "uncheck", "toggle", "go",     "scroll", "send", "save",   "copy",
    "paste",  "close",  "find",  "search",  "reply",  "delete", "fill",   "set",  "switch", "focus",
    "expand", "submit",
};
const app_stop = [_][]const u8{
    "for",  "with", "about", "from", "to",  "in", "on",   "at", "by", "saying", "that", "which", "who", "where",
    "when", "what", "how",   "why",  "and", "or", "then", "if", "me", "a",      "an",   "some",  "my",  "your",
    "i",    "it",
};
const relational = [_][]const u8{
    "that",    "which", "who", "where", "saying", "says",  "with", "near", "below", "above", "under", "beside",
    "between", "and",   "or",  "from",  "for",    "about", "to",
};
const ordinals = [_][]const u8{ "first", "second", "third", "fourth", "fifth", "1st", "2nd", "3rd", "4th", "5th", "last" };
/// First words of text that describe what to write instead of being it:
/// "a reply to Sam", "my address", "the password", "it again".
const describers = [_][]const u8{
    "a",     "an",   "my",       "your",    "his",        "her",         "their", "our",
    "some",  "me",   "up",       "out",     "the",        "this",        "that",  "these",
    "those", "what", "whatever", "today's", "tomorrow's", "yesterday's",
} ++ vague;
/// Words that alone name text instead of being it: "type it", "enter that".
const vague = [_][]const u8{ "it", "this", "that", "them", "something", "anything", "everything", "whatever" };
/// Words that describe what to open instead of naming an app: "switch to
/// the next tab", "open the latest invoice", "start over".
const not_app = [_][]const u8{
    "next", "previous",  "prev",     "latest",     "recent", "new",   "other", "another",
    "this", "that",      "these",    "those",      "over",   "again", "tab",   "tabs",
    "mode", "something", "anything", "everything",
} ++ ordinals;
/// Last words of "open <x>" that name a part of a window, not an app.
/// Not "panel": "Control Panel" is an app.
const ui_words = [_][]const u8{
    "menu",    "submenu", "menubar", "tab",     "tabs",    "dialog", "dialogue", "window",
    "pane",    "sidebar", "toolbar", "popup",   "popover", "drawer", "sheet",    "inspector",
    "palette", "section", "screen",  "overlay",
};
/// What "find <text> on this page" can name.
const page_words = [_][]const u8{ "page", "document", "doc", "file", "tab", "site", "website", "webpage" };

/// Parses one command. Returned slices point into `text`.
pub fn parse(text: []const u8) ?Command {
    const src = std.mem.trim(u8, text, " \t\r\n");
    var low_buf: [512]u8 = undefined;
    if (src.len == 0 or src.len > low_buf.len) return null;
    const low = std.ascii.lowerString(&low_buf, src);
    var w = Words.init(src, low) orelse return null;

    var from: usize = 0;
    outer: while (from < w.len) {
        for (lead_fillers) |f| if (w.match(from, w.len, f)) |next| {
            from = next;
            continue :outer;
        };
        break;
    }
    var to = w.len;
    trail: while (to > from + 1) {
        for (trail_fillers) |f| {
            const n = std.mem.count(u8, f, " ") + 1;
            if (to - from > n and w.match(to - n, to, f) != null) {
                to -= n;
                continue :trail;
            }
        }
        break;
    }
    if (from >= to) return null;
    const verb = w.at(from);

    // Typing keeps the rest of the input verbatim; quoted text is never split.
    // "write" types only quoted text: unquoted it asks for writing.
    if (oneOf(verb, &.{ "type", "write" }) and from + 1 < w.len) {
        const typing = std.mem.eql(u8, verb, "type");
        var at = from + 1;
        // "type in hello" types "hello".
        if (typing and at + 1 < w.len and std.mem.eql(u8, w.at(at), "in")) at += 1;
        if (unquote(w.tail(at))) |q| return .{ .type_text = q };
        if (multiStep(&w, at, w.len)) return null;
        // Text with an "into <field>" that cannot be used is not typed whole.
        if (intoAt(&w, at, to, verb)) |i| return if (valueInTarget(&w, at, i, to, verb)) |t| .{ .target = t } else null;
        if (!typing or describesText(&w, at, w.len)) return null;
        return .{ .type_text = w.tail(at) };
    }
    if (multiStep(&w, from, to)) return null;

    if (shortcutPhrase(&w, from, to)) |c| return .{ .key = c };
    if (from + 1 == to or isComboish(w.at(from))) {
        if (parseCombo(w.span(from, to))) |c| if (isNamedOrModified(c)) return .{ .key = c };
    }

    if (std.mem.eql(u8, verb, "scroll")) return scrollPhrase(&w, from + 1, to);
    if (w.match(from, to, "page up") != null and to - from == 2) return .{ .key = .{ .key = "pageup" } };
    if (w.match(from, to, "page down") != null and to - from == 2) return .{ .key = .{ .key = "pagedown" } };

    if (oneOf(verb, &.{ "press", "hit", "tap" }) and from + 1 < to) {
        if (parseCombo(w.span(from + 1, to))) |c| return .{ .key = c };
    }

    if (w.match(from, to, "go to")) |at| {
        const x = w.span(at, to);
        return if (at < to and to - at == 1 and isUrl(x)) .{ .open_url = x } else null;
    }
    if (w.match(from, to, "switch to")) |at| {
        return if (appName(&w, at, to)) |n| .{ .open_app = .{ .name = n } } else null;
    }
    if (oneOf(verb, &.{ "open", "launch", "start" }) and from + 1 < to) {
        var at = from + 1;
        // "open up Safari".
        if (at + 1 < to and std.mem.eql(u8, w.at(at), "up") and !std.mem.eql(u8, verb, "start")) at += 1;
        if (to - at == 1 and isUrl(w.span(at, to))) return .{ .open_url = w.span(at, to) };
        // "start recording", "start typing": an activity, not an app. Only
        // for "start": "open Snipping Tool" and "open Mailspring" are apps.
        if (std.mem.eql(u8, verb, "start") and std.mem.endsWith(u8, w.at(at), "ing")) return null;
        // "open the file menu", "open the Display tab", "open the print
        // dialog": a part of the window, not an app. Tier 1 looks for an
        // element by that name; "launch" or "start" one goes to the model.
        if (oneOf(w.at(to - 1), &ui_words)) {
            if (!std.mem.eql(u8, verb, "open")) return null;
            return if (targetOf(&w, at, to, .open)) |t| .{ .target = t } else null;
        }
        const n = appName(&w, at, to) orelse return null;
        return .{ .open_app = .{ .name = n, .or_element = std.mem.eql(u8, verb, "open") } };
    }

    if (oneOf(verb, &.{ "find", "search" })) return findPhrase(&w, from, to);

    // Tier 1: set <target> to <value>, fill <target> with <value>,
    // enter|fill|put <value> in|into <target>, <verb> <target>.
    if (std.mem.eql(u8, verb, "set")) {
        const at = w.find(from + 2, to, "to") orelse return null;
        if (at + 1 >= to) return null;
        var t = targetOf(&w, from + 1, at, .set) orelse return null;
        t.value = literalValue(&w, at + 1, w.len) orelse return null;
        return .{ .target = t };
    }
    if (oneOf(verb, &.{ "enter", "fill", "put" })) {
        if (std.mem.eql(u8, verb, "fill")) {
            var s = from + 1;
            if (s < to and std.mem.eql(u8, w.at(s), "in")) s += 1;
            if (w.find(s + 1, to, "with")) |at| if (at + 1 < to) {
                var t = targetOf(&w, s, at, .set) orelse return null;
                t.value = literalValue(&w, at + 1, w.len) orelse return null;
                return .{ .target = t };
            };
        }
        const i = intoAt(&w, from + 1, to, verb) orelse return null;
        return if (valueInTarget(&w, from + 1, i, to, verb)) |t| .{ .target = t } else null;
    }
    const tv = tierOneVerb(&w, from, to) orelse return null;
    return .{ .target = targetOf(&w, tv.next, to, tv.verb) orelse return null };
}

fn tierOneVerb(w: *const Words, from: usize, to: usize) ?struct { verb: Verb, next: usize } {
    const table = [_]struct { []const u8, Verb }{
        .{ "click on", .click },   .{ "click", .click },       .{ "press", .click },    .{ "tap on", .click },
        .{ "tap", .click },        .{ "hit", .click },         .{ "select", .select },  .{ "choose", .select },
        .{ "pick", .select },      .{ "check", .check },       .{ "tick", .check },     .{ "enable", .check },
        .{ "turn on", .check },    .{ "uncheck", .uncheck },   .{ "untick", .uncheck }, .{ "disable", .uncheck },
        .{ "turn off", .uncheck }, .{ "toggle", .toggle },     .{ "focus on", .focus }, .{ "focus", .focus },
        .{ "expand", .expand },    .{ "collapse", .collapse },
    };
    for (table) |e| if (w.match(from, to, e[0])) |next| return .{ .verb = e[1], .next = next };
    return null;
}

/// Where `<value> in|into <target>` splits: the index of the last "in" or
/// "into". For type/write, " in " splits only before a field-like word ("in
/// the search box"), so "type I'm in the office" types.
fn intoAt(w: *const Words, from: usize, to: usize, verb: []const u8) ?usize {
    const typing = oneOf(verb, &.{ "type", "write" });
    var i = to;
    while (i > from + 1) {
        i -= 1;
        const word = w.at(i);
        const into = std.mem.eql(u8, word, "into");
        if (!into and !std.mem.eql(u8, word, "in")) continue;
        if (typing and !into and !oneOf(w.at(to - 1), &.{ "field", "box", "textbox", "input", "bar", "area" })) continue;
        return i;
    }
    return null;
}

/// `<value> in|into <target>` split at word `i`; null when the target or
/// the value cannot be used. "write" takes only a quoted value.
fn valueInTarget(w: *const Words, from: usize, i: usize, to: usize, verb: []const u8) ?Target {
    var t = targetOf(w, i + 1, to, .set) orelse return null;
    if (std.mem.eql(u8, verb, "write") and unquote(w.span(from, i)) == null) return null;
    t.value = literalValue(w, from, i) orelse return null;
    return t;
}

/// Words `[from, to)` as a value to enter: unquoted, or null when they
/// describe the value instead of being it ("my email", "a short bio").
fn literalValue(w: *const Words, from: usize, to: usize) ?[]const u8 {
    const v = w.span(from, to);
    if (unquote(v)) |q| return q;
    return if (describesText(w, from, to)) null else v;
}

/// More than one word, starting with a word like "a", "the" or "my"; or a
/// single word like "it" or "something".
fn describesText(w: *const Words, from: usize, to: usize) bool {
    if (to == from + 1) return oneOf(w.at(from), &vague);
    return to > from + 1 and oneOf(w.at(from), &describers);
}

/// The target words `[from, to)` with articles and a trailing role word
/// removed. "my" goes only before a field ("in my email field"): "click my
/// account" names "My Account".
fn targetOf(w: *const Words, from_: usize, to_: usize, verb: Verb) ?Target {
    var from = from_;
    var to = to_;
    if (from >= to) return null;
    // "set a reminder to ...", "fill a form with ...", "set up my account
    // to ...": no particular field.
    if (verb == .set and oneOf(w.at(from), &.{ "a", "an", "up" })) return null;
    // "check out the docs", "check on the build", "check my email", "check
    // if it passed": plain English, not a check box.
    const not_a_box = [_][]const u8{ "out", "on", "for", "in", "up", "to", "that", "my", "your", "if", "whether", "how", "what", "why" };
    if ((verb == .check or verb == .uncheck) and oneOf(w.at(from), &not_a_box)) return null;
    while (from < to and (oneOf(w.at(from), &.{ "the", "a", "an", "on" }) or (verb == .set and std.mem.eql(u8, w.at(from), "my")))) from += 1;
    if (from >= to) return null;
    if (to - from >= 2 and oneOf(w.at(from), &ordinals)) return null;
    var role: ?dom.Role = null;
    const roles = [_]struct { []const u8, ?dom.Role }{
        .{ "radio button", .radio }, .{ "check box", .checkbox }, .{ "text box", .textbox },
        .{ "text field", .textbox }, .{ "menu item", .menuitem }, .{ "combo box", .combobox },
        .{ "drop down", .combobox }, .{ "button", .button },      .{ "link", .link },
        .{ "tab", .tab },            .{ "checkbox", .checkbox },  .{ "field", .textbox },
        .{ "textbox", .textbox },    .{ "input", .textbox },      .{ "menu", .menu },
        .{ "switch", .switch_ },     .{ "toggle", .switch_ },     .{ "radio", .radio },
        .{ "dropdown", .combobox },  .{ "combobox", .combobox },  .{ "box", null },
        .{ "icon", null },           .{ "option", null },         .{ "item", null },
    };
    for (roles) |r| {
        const n = std.mem.count(u8, r[0], " ") + 1;
        if (to - from > n and w.match(to - n, to, r[0]) != null) {
            role = r[1];
            to -= n;
            break;
        }
    }
    const n = to - from;
    if (n > 8) return null;
    if (n >= 2) for (from + 1..to) |i| if (oneOf(w.at(i), &relational)) return null;
    return .{ .verb = verb, .text = w.span(from, to), .role = role };
}

fn shortcutPhrase(w: *const Words, from: usize, to: usize) ?Combo {
    var buf: [64]u8 = undefined;
    var n: usize = 0;
    var last_obj = false;
    for (from..to) |i| {
        const word = w.at(i);
        if (oneOf(word, &.{ "the", "this", "that", "it", "a", "an", "current", "last" })) continue;
        last_obj = oneOf(word, &.{ "page", "file", "document", "selection", "text", "everything", "here", "change" });
        if (n + word.len + 1 > buf.len) return null;
        if (n > 0) {
            buf[n] = ' ';
            n += 1;
        }
        @memcpy(buf[n..][0..word.len], word);
        n += word.len;
    }
    var phrase: []const u8 = buf[0..n];
    for (aliases) |a| if (std.mem.eql(u8, phrase, a[0])) return shortcut(a[1]);
    if (shortcut(phrase)) |c| return c;
    if (last_obj) if (std.mem.lastIndexOfScalar(u8, phrase, ' ')) |sp| {
        phrase = phrase[0..sp];
        if (!std.mem.eql(u8, phrase, "find")) if (shortcut(phrase)) |c| return c;
    };
    return null;
}

fn scrollPhrase(w: *const Words, from: usize, to: usize) ?Command {
    var dx: i32 = 0;
    var dy: i32 = -1;
    var amount: i32 = 5;
    var i = from;
    while (i < to) : (i += 1) {
        const word = w.at(i);
        if (oneOf(word, &.{ "the", "a", "all", "way", "to" })) {
            if (oneOf(word, &.{ "all", "way" })) amount = 50;
            continue;
        }
        if (std.mem.eql(u8, word, "up") or std.mem.eql(u8, word, "top")) {
            dy = 1;
            if (word[0] == 't') amount = 50;
        } else if (std.mem.eql(u8, word, "down") or std.mem.eql(u8, word, "bottom")) {
            dy = -1;
            if (word[0] == 'b') amount = 50;
        } else if (std.mem.eql(u8, word, "left") or std.mem.eql(u8, word, "right")) {
            dy = 0;
            dx = if (word[0] == 'l') -1 else 1;
        } else if (oneOf(word, &.{ "lot", "lots", "far", "more" })) {
            amount = 15;
        } else if (oneOf(word, &.{ "bit", "little", "slightly" })) {
            amount = 2;
        } else if (std.fmt.parseInt(i32, word, 10)) |v| {
            if (v < 1 or v > 50) return null;
            amount = v;
            if (i + 1 < to and oneOf(w.at(i + 1), &.{ "times", "lines", "notches" })) i += 1;
        } else |_| return null;
    }
    return .{ .scroll = .{ .dx = dx * amount, .dy = dy * amount } };
}

fn appName(w: *const Words, from_: usize, to_: usize) ?[]const u8 {
    var from = from_;
    var to = to_;
    if (from < to and std.mem.eql(u8, w.at(from), "the")) from += 1;
    if (to > from + 1 and oneOf(w.at(to - 1), &.{ "app", "application" })) to -= 1;
    if (from >= to or to - from > 4) return null;
    for (from..to) |i| if (oneOf(w.at(i), &app_stop) or oneOf(w.at(i), &not_app)) return null;
    return w.span(from, to);
}

/// Find in page, only when the phrase says so: `find "<text>"`, `find <text>
/// on this page`, `find on the page <text>`, `search this page for <text>`,
/// `search for <text> in the document`. A bare "find cheap flights" or
/// "search for cats" is a request for the model. "find" alone and "find on
/// this page" press the find shortcut.
fn findPhrase(w: *const Words, from: usize, to: usize) ?Command {
    const search = std.mem.eql(u8, w.at(from), "search");
    var s = from + 1;
    var e = to;
    var on_page = false;
    if (search) {
        // "search this page for <text>"
        if (pageRef(w, s, to)) |after| if (after < to and std.mem.eql(u8, w.at(after), "for")) {
            s = after + 1;
            on_page = true;
        };
        if (!on_page) {
            if (s >= to or !std.mem.eql(u8, w.at(s), "for")) return null;
            s += 1;
        }
    } else if (s < to and oneOf(w.at(s), &.{ "on", "in" })) {
        // "find on this page <text>", "find in page <text>"
        if (pageRef(w, s + 1, to)) |after| {
            s = after;
            on_page = true;
        }
    }
    if (!on_page) {
        // "<text> on|in this page" at the end.
        var i = e;
        while (i > s) {
            i -= 1;
            if (!oneOf(w.at(i), &.{ "on", "in" })) continue;
            if (pageRef(w, i + 1, to) == to) {
                e = i;
                on_page = true;
            }
            break;
        }
    }
    if (s >= e) return if (on_page and !search) .{ .key = shortcut("find").? } else null;
    const text = w.span(s, e);
    // Quotes mark text to look for, but "search for" may mean the web.
    if (!search and e == to) if (unquote(w.tail(s))) |q| return .{ .find = q };
    if (unquote(text)) |q| return if (on_page) .{ .find = q } else null;
    if (!on_page or e - s > 8 or describesText(w, s, e)) return null;
    if (e - s > 1 and oneOf(w.at(s), &.{ "the", "all" })) return null;
    return .{ .find = text };
}

/// If words from `from` are "[this|the|current] page" (or document, tab,
/// ...), the index after them.
fn pageRef(w: *const Words, from: usize, to: usize) ?usize {
    var i = from;
    if (i < to and oneOf(w.at(i), &.{ "this", "the", "current" })) i += 1;
    if (i < to and oneOf(w.at(i), &page_words)) return i + 1;
    return null;
}

/// "and"/"then" followed by another command verb means several steps.
fn multiStep(w: *const Words, from: usize, to: usize) bool {
    var i = from;
    while (i + 1 < to) : (i += 1) {
        if (oneOf(w.at(i), &.{ "and", "then", "also" }) and oneOf(w.at(i + 1), &step_verbs)) return true;
        if (i + 2 < to and std.mem.eql(u8, w.at(i), "and") and std.mem.eql(u8, w.at(i + 1), "then")) return true;
    }
    return false;
}

fn isComboish(first: []const u8) bool {
    return modifier(first) != null or std.mem.indexOfScalar(u8, first, '+') != null;
}

fn isNamedOrModified(c: Combo) bool {
    return @as(u8, @bitCast(c.mods)) != 0 or c.key.len > 1;
}

pub fn isUrl(x: []const u8) bool {
    if (x.len == 0 or x.len > 200 or std.mem.indexOfAny(u8, x, " \t\"<>") != null) return false;
    if (std.ascii.startsWithIgnoreCase(x, "http://") or std.ascii.startsWithIgnoreCase(x, "https://")) return x.len > 8;
    const host_end = std.mem.indexOfAny(u8, x, "/?#") orelse x.len;
    var host = x[0..host_end];
    if (std.mem.lastIndexOfScalar(u8, host, ':')) |c| {
        _ = std.fmt.parseInt(u16, host[c + 1 ..], 10) catch return false;
        host = host[0..c];
    }
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return true;
    const dot = std.mem.lastIndexOfScalar(u8, host, '.') orelse return false;
    if (dot == 0) return false;
    const tld = host[dot + 1 ..];
    if (tld.len < 2 or tld.len > 24) return false;
    for (tld) |c| if (!std.ascii.isAlphabetic(c)) return false;
    for (host) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-') return false;
    var lt: [24]u8 = undefined;
    return !oneOf(std.ascii.lowerString(&lt, tld), &file_exts);
}

/// Extensions that make "open report.pdf" a file or app bundle, not a domain.
const file_exts = [_][]const u8{
    "txt", "pdf",  "doc",  "docx",  "xls",     "xlsx", "ppt",  "pptx", "png", "jpg",  "jpeg", "gif", "zip",
    "md",  "csv",  "json", "mp3",   "mp4",     "mov",  "exe",  "app",  "dmg", "sh",   "py",   "zig", "rs",
    "js",  "html", "key",  "pages", "numbers", "svg",  "heic", "wav",  "log", "toml", "yaml", "yml",
};

fn unquote(s: []const u8) ?[]const u8 {
    const pairs = [_][2][]const u8{ .{ "\"", "\"" }, .{ "'", "'" }, .{ "\u{201c}", "\u{201d}" }, .{ "\u{2018}", "\u{2019}" }, .{ "`", "`" } };
    for (pairs) |p| {
        if (s.len >= p[0].len + p[1].len + 1 and std.mem.startsWith(u8, s, p[0]) and std.mem.endsWith(u8, s, p[1])) {
            return s[p[0].len .. s.len - p[1].len];
        }
    }
    return null;
}

fn oneOf(word: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, word, x)) return true;
    return false;
}

const testing = std.testing;

fn expectApp(text: []const u8, name: []const u8, or_element: bool) !void {
    const c = parse(text) orelse return error.TestExpectedCommand;
    try testing.expectEqualStrings(name, c.open_app.name);
    try testing.expectEqual(or_element, c.open_app.or_element);
}

fn expectKey(text: []const u8, key: []const u8, mods: backend.Modifiers) !void {
    const c = parse(text) orelse return error.TestExpectedCommand;
    try testing.expectEqualStrings(key, c.key.key);
    try testing.expectEqual(@as(u8, @bitCast(mods)), @as(u8, @bitCast(c.key.mods)));
}

fn expectTarget(text: []const u8, verb: Verb, target: []const u8, value: []const u8, role: ?dom.Role) !void {
    const c = parse(text) orelse return error.TestExpectedCommand;
    try testing.expectEqual(verb, c.target.verb);
    try testing.expectEqualStrings(target, c.target.text);
    try testing.expectEqualStrings(value, c.target.value);
    try testing.expectEqual(role, c.target.role);
}

test "open a menu, tab or dialog is tier 1, not an app" {
    try expectTarget("open the file menu", .open, "file", "", .menu);
    try expectTarget("open the File menu", .open, "File", "", .menu);
    try expectTarget("open the Display tab", .open, "Display", "", .tab);
    try expectTarget("open the print dialog", .open, "print dialog", "", null);
    try expectTarget("open up the settings window", .open, "settings window", "", null);
    try testing.expect(parse("launch the file menu") == null);
    try testing.expect(parse("start the print dialog") == null);
    // Apps still open, also ones named like a part of a window.
    try expectApp("open Control Panel", "Control Panel", true);
    try expectApp("open Safari", "Safari", true);
    try expectKey("open a new tab", "t", primary);
}

test "open apps and urls" {
    try expectApp("open Safari", "Safari", true);
    try expectApp("Please launch the Calculator app", "Calculator", false);
    try expectApp("can you start Visual Studio Code?", "Visual Studio Code", false);
    try expectApp("switch to Slack", "Slack", false);
    try expectApp("open report.pdf", "report.pdf", true);
    try expectApp("open Safari.app", "Safari.app", true);
    try testing.expectEqualStrings("github.com", parse("go to github.com").?.open_url);
    try testing.expectEqualStrings("https://example.com/a?b=1", parse("go to https://example.com/a?b=1").?.open_url);
    try testing.expectEqualStrings("news.ycombinator.com", parse("Open news.ycombinator.com please").?.open_url);
    try testing.expectEqualStrings("localhost:3000", parse("go to localhost:3000").?.open_url);
    try testing.expect(isUrl("docs.zig-lang.org/x"));
    try testing.expect(!isUrl("notes.txt"));
    try testing.expect(!isUrl("1.5"));
    try testing.expect(!isUrl("settings"));
}

test "keys, combos and shortcuts" {
    const p = primary;
    try expectKey("press cmd+s", "s", p);
    try expectKey("press ctrl shift t", "t", .{ .ctrl = true, .shift = true });
    try expectKey("Press Control plus Alt plus Delete", "delete", .{ .ctrl = true, .alt = true });
    try expectKey("hit enter", "enter", .{});
    try expectKey("press the escape key", "escape", .{});
    try expectKey("press option-shift-k", "k", .{ .alt = true, .shift = true });
    try expectKey("press win+d", "d", .{ .super = true });
    try expectKey("press meta+l", "l", .{ .super = true });
    try expectKey("press f5", "f5", .{});
    try expectKey("press page down", "pagedown", .{});
    try expectKey("press up arrow", "up", .{});
    try expectKey("enter", "enter", .{});
    try expectKey("tab", "tab", .{});
    try expectKey("ctrl+c", "c", .{ .ctrl = true });
    try expectKey("copy", "c", p);
    try expectKey("copy that", "c", p);
    try expectKey("please paste", "v", p);
    try expectKey("undo", "z", p);
    try expectKey("select all", "a", p);
    try expectKey("select all text", "a", p);
    try expectKey("save the file", "s", p);
    try expectKey("open a new tab", "t", p);
    try expectKey("close this tab", "w", p);
    try expectKey("reload the page", "r", p);
    try expectKey("find", "f", p);
    const redo = shortcut("redo").?;
    try expectKey("redo", redo.key, redo.mods);
    try testing.expectEqual(if (is_mac) backend.Modifiers{ .super = true } else backend.Modifiers{ .ctrl = true }, parseCombo("cmd+s").?.mods);
    try testing.expect(parseCombo("ctrl+s+t") == null);
    try testing.expect(parseCombo("hello") == null);
    try testing.expectEqualStrings("-", parseCombo("ctrl -").?.key);
}

test "scroll, type and find" {
    try testing.expectEqual(@as(i32, -5), parse("scroll down").?.scroll.dy);
    try testing.expectEqual(@as(i32, 15), parse("scroll up a lot").?.scroll.dy);
    try testing.expectEqual(@as(i32, -2), parse("scroll left a bit").?.scroll.dx);
    try testing.expectEqual(@as(i32, 0), parse("scroll left a bit").?.scroll.dy);
    try testing.expectEqual(@as(i32, -3), parse("scroll down 3 times").?.scroll.dy);
    try testing.expectEqual(@as(i32, 50), parse("scroll to the top").?.scroll.dy);
    try testing.expectEqual(@as(i32, -5), parse("scroll").?.scroll.dy);
    try testing.expect(parse("scroll through the list slowly") == null);
    try testing.expectEqualStrings("Hello World", parse("type Hello World").?.type_text);
    try testing.expectEqualStrings("thank you", parse("type thank you").?.type_text);
    try testing.expectEqualStrings("I'm in the office", parse("type I'm in the office").?.type_text);
    try testing.expectEqualStrings("a and then click", parse("type \"a and then click\"").?.type_text);
    try testing.expectEqualStrings("hello world", parse("write \"hello world\"").?.type_text);
    try testing.expectEqualStrings("hello", parse("type hello").?.type_text);
    try testing.expectEqualStrings("hello", parse("type in hello").?.type_text);
    try testing.expectEqualStrings("a", parse("type a").?.type_text);
    try testing.expectEqualStrings("my name is Sam", parse("type \"my name is Sam\"").?.type_text);
    try testing.expectEqualStrings("Budget 2024", parse("find \"Budget 2024\"").?.find);
    try testing.expectEqualStrings("Budget 2024", parse("find Budget 2024 on this page").?.find);
    try testing.expectEqualStrings("flights to Paris", parse("find flights to Paris on the page").?.find);
    try testing.expectEqualStrings("budget", parse("find in page budget").?.find);
    try testing.expectEqualStrings("budget", parse("search this page for budget").?.find);
    try testing.expectEqualStrings("budget", parse("search for budget in the document").?.find);
    try testing.expectEqualStrings("x y", parse("find \"x y\" on this page").?.find);
    try testing.expectEqualStrings("f", parse("find on this page").?.key.key);
}

test "requests to write or find go to the model" {
    const model = [_][]const u8{
        // Writing: a model composes the text.
        "write an email to Bob about the invoice",
        "write email to Bob about the invoice",
        "write to Bob about the invoice",
        "write Bob a thank you note",
        "write hello world",
        "write hello into the search box",
        "type a reply to Sam saying I'm late",
        "type me a poem",
        "type up the meeting notes",
        "type out something nice",
        "type my email address in the email field",
        "type hello into the field below the title",
        "enter my email in the email field",
        "enter a short bio in the about field",
        "fill the form with my details",
        "set the title to something catchy",
        "set a reminder to call Bob",
        "set up my account to use 2FA",
        "type the password",
        "type in the password",
        "type the answer to question 3",
        "type today's date",
        "type what I said",
        "type it",
        "type it again",
        "type that please",
        "type something",
        "enter the password in the password field",
        "put the date in the field",
        "set the name to the address",
        "fill in the name with that",
        // Searching: a web search or a question, not find in page.
        "find Budget 2024",
        "find cheap flights",
        "find restaurants nearby",
        "find the cheapest flight on this page",
        "search for cats",
        "search for \"cats\"",
        "search the web for cats",
        "search",
        // Checking and opening as plain English.
        "check my email",
        "check out the new menu",
        "check on the build",
        "check if the build passed",
        "check for updates",
        "start recording",
        "start over",
        "switch to dark mode",
        "switch to the next tab",
        "open the latest invoice",
        "open something fun",
        "launch the next one",
    };
    for (model) |m| {
        if (parse(m)) |c| {
            std.debug.print("unexpected command for \"{s}\": {any}\n", .{ m, c });
            return error.TestExpectedNull;
        }
    }
    // The obvious commands still run without a model.
    try testing.expectEqualStrings("hello", parse("type hello").?.type_text);
    try expectKey("press cmd+s", "s", primary);
    try testing.expectEqual(@as(i32, -5), parse("scroll down").?.scroll.dy);
    try expectApp("open Safari", "Safari", true);
    try expectApp("open up Safari", "Safari", true);
    try expectApp("open Screen Sharing", "Screen Sharing", true);
    try expectApp("open Snipping Tool", "Snipping Tool", true);
    try expectApp("open Mailspring", "Mailspring", true);
    try expectApp("launch Messaging", "Messaging", false);
    try testing.expectEqualStrings("I'm in the office", parse("type I'm in the office").?.type_text);
    try testing.expectEqualStrings("the end", parse("type \"the end\"").?.type_text);
    try expectTarget("enter John in the name field", .set, "name", "John", .textbox);
    try testing.expectEqualStrings("example.com", parse("go to example.com").?.open_url);
    try expectTarget("click Export PDF", .click, "Export PDF", "", null);
    try expectTarget("click my account", .click, "my account", "", null);
    try expectTarget("write \"hi\" into the search box", .set, "search", "hi", null);
    try expectTarget("enter \"my email\" in the email field", .set, "email", "my email", .textbox);
    try expectTarget("type hello in my search box", .set, "search", "hello", null);
    try expectTarget("click how it works", .click, "how it works", "", null);
    try expectTarget("set the title to \"A Tale of Two Cities\"", .set, "title", "A Tale of Two Cities", null);
}

test "tier 1 targets" {
    try expectTarget("click Export PDF", .click, "Export PDF", "", null);
    try expectTarget("please click on the Send button", .click, "Send", "", .button);
    try expectTarget("press OK", .click, "OK", "", null);
    try expectTarget("press the Delete button", .click, "Delete", "", .button);
    try expectTarget("tap Next", .click, "Next", "", null);
    try expectTarget("check Remember me", .check, "Remember me", "", null);
    try expectTarget("uncheck the newsletter checkbox", .uncheck, "newsletter", "", .checkbox);
    try expectTarget("turn on Wi-Fi", .check, "Wi-Fi", "", null);
    try expectTarget("toggle dark mode", .toggle, "dark mode", "", null);
    try expectTarget("select Inbox", .select, "Inbox", "", null);
    try expectTarget("choose the PDF option", .select, "PDF", "", null);
    try expectTarget("expand Advanced", .expand, "Advanced", "", null);
    try expectTarget("focus the search field", .focus, "search", "", .textbox);
    try expectTarget("set the title to Invoice Q4 Final", .set, "title", "Invoice Q4 Final", null);
    try expectTarget("set Volume to 50%", .set, "Volume", "50%", null);
    try expectTarget("enter sam@example.com in the email field", .set, "email", "sam@example.com", .textbox);
    try expectTarget("fill the name box with Sam Smith", .set, "name", "Sam Smith", null);
    try expectTarget("type hello into the search box", .set, "search", "hello", null);
    try expectTarget("type hello in the search field", .set, "search", "hello", .textbox);
}

test "things that need a model" {
    const model = [_][]const u8{
        "summarize this page",
        "reply to Sam saying I'm late",
        "what's on my screen",
        "open Safari and go to github.com",
        "type hello and press enter",
        "start a timer for 5 minutes",
        "go to the next page",
        "find a cheap flight to Paris",
        "find out how to export",
        "write an email to Sam",
        "click the third link",
        "press the button that says hello",
        "send the email",
        "delete this file",
        "open the file I was working on yesterday",
        "copy this text and paste it in notes",
        "how do I export a pdf",
        "can you help me",
        "enter full screen",
        "",
        "   ",
        "please",
        "set the title",
        "click",
        // Verbs with nothing after them once crashed the parser.
        "set",
        "set to",
        "fill",
        "fill in",
        "put",
    };
    for (model) |m| {
        if (parse(m)) |c| {
            std.debug.print("unexpected command for \"{s}\": {any}\n", .{ m, c });
            return error.TestExpectedNull;
        }
    }
}
