//! Finding a Chromium browser's DevTools endpoint for a window's process.
//!
//! A window is a Chromium candidate when its process executable (Linux
//! `/proc/<pid>/exe`) or its app name (macOS, Windows) is a known Chromium
//! browser. `findEndpoints` then lists the places its endpoint may be, best
//! first: the `DevToolsActivePort` file in the process's own
//! `--user-data-dir=`, its `--remote-debugging-port=` (both from Linux
//! `/proc/<pid>/cmdline`), the default profile directory of that browser
//! (by executable or app name; skipped when the process names its own
//! profile), and Vouy-managed profiles. The caller tries each in turn:
//! a stale file or another browser's profile must not hide the right one.
//!
//! An endpoint found here is not trusted yet: `cdp.zig` connects only when
//! the OS says the window's process holds the port, and accepts it only
//! when the browser's own process id equals the window's.

const std = @import("std");
const builtin = @import("builtin");

pub const Endpoint = struct {
    port: u16 = 0,
    /// The browser WebSocket path, e.g. `/devtools/browser/<uuid>`; empty
    /// when only the port is known (then `/json/version` names it).
    path_buf: [160]u8 = undefined,
    path_len: usize = 0,

    pub fn path(e: *const Endpoint) []const u8 {
        return e.path_buf[0..e.path_len];
    }

    pub fn setPath(e: *Endpoint, p: []const u8) bool {
        if (p.len == 0 or p.len > e.path_buf.len or p[0] != '/') return false;
        @memcpy(e.path_buf[0..p.len], p);
        e.path_len = p.len;
        return true;
    }
};

/// Executable basenames (without `.exe`) and macOS app names of Chromium
/// browsers that speak CDP. Firefox is absent: its CDP was removed.
const names = [_][]const u8{
    "chrome",                "chromium",               "chromium-browser",     "google-chrome",      "google-chrome-stable",
    "google-chrome-beta",    "google-chrome-unstable", "chrome-linux64",       "msedge",             "microsoft-edge",
    "microsoft-edge-stable", "brave",                  "brave-browser",        "vivaldi",            "vivaldi-bin",
    "opera",                 "Google Chrome",          "Google Chrome Canary", "Google Chrome Beta", "Chromium",
    "Microsoft Edge",        "Brave Browser",          "Arc",                  "Vivaldi",            "Opera",
    "Thorium",               "thorium",
};

/// True for a Chromium browser's executable path, basename or app name.
pub fn isChromiumName(name_or_path: []const u8) bool {
    var n = name_or_path;
    if (std.mem.lastIndexOfAny(u8, n, "/\\")) |i| n = n[i + 1 ..];
    if (n.len > 4 and std.ascii.eqlIgnoreCase(n[n.len - 4 ..], ".exe")) n = n[0 .. n.len - 4];
    if (n.len > 4 and std.ascii.eqlIgnoreCase(n[n.len - 4 ..], ".app")) n = n[0 .. n.len - 4];
    for (names) |c| if (std.ascii.eqlIgnoreCase(c, n)) return true;
    return false;
}

/// Parses a `DevToolsActivePort` file: the port on the first line, the
/// browser WebSocket path on the second.
pub fn parseActivePort(text: []const u8) ?Endpoint {
    var it = std.mem.tokenizeAny(u8, text, "\r\n");
    const port_s = it.next() orelse return null;
    const port = std.fmt.parseInt(u16, std.mem.trim(u8, port_s, " "), 10) catch return null;
    if (port == 0) return null;
    var e: Endpoint = .{ .port = port };
    if (it.next()) |p| _ = e.setPath(std.mem.trim(u8, p, " "));
    return e;
}

/// Debugging switches from a NUL-separated command line.
pub const Switches = struct {
    port: ?u16 = null,
    /// A slice of the command line passed in.
    user_data_dir: []const u8 = "",
    pipe: bool = false,
};

pub fn parseCmdline(cmdline: []const u8) Switches {
    var s: Switches = .{};
    const body = std.mem.trimEnd(u8, cmdline, "\x00");
    // Chrome rewrites its process title after start, and /proc then shows
    // one space-joined string. A value then runs up to the next " --".
    if (std.mem.indexOfScalar(u8, body, 0) == null) {
        if (std.mem.indexOf(u8, body, "--user-data-dir=")) |i| {
            const v = body[i + "--user-data-dir=".len ..];
            s.user_data_dir = v[0 .. std.mem.indexOf(u8, v, " --") orelse v.len];
        }
        if (std.mem.indexOf(u8, body, "--remote-debugging-port=")) |i| {
            const v = body[i + "--remote-debugging-port=".len ..];
            s.port = std.fmt.parseInt(u16, v[0 .. std.mem.indexOfScalar(u8, v, ' ') orelse v.len], 10) catch null;
        }
        s.pipe = std.mem.indexOf(u8, body, "--remote-debugging-pipe") != null;
        return s;
    }
    var it = std.mem.splitScalar(u8, body, 0);
    while (it.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--remote-debugging-port=")) {
            s.port = std.fmt.parseInt(u16, arg["--remote-debugging-port=".len..], 10) catch null;
        } else if (std.mem.startsWith(u8, arg, "--user-data-dir=")) {
            s.user_data_dir = arg["--user-data-dir=".len..];
        } else if (std.mem.eql(u8, arg, "--remote-debugging-pipe")) {
            s.pipe = true;
        }
    }
    return s;
}

/// Reads a small file into `buf` (POSIX and Windows).
pub fn readFile(path: []const u8, buf: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) return readFileWin(path, buf);
    var z: [1024]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return null;
    const fd = std.c.open(p, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return null;
    defer _ = std.c.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const r = std.c.read(fd, buf[n..].ptr, buf.len - n);
        if (r <= 0) break;
        n += @intCast(r);
    }
    return buf[0..n];
}

const k32 = if (builtin.os.tag == .windows) struct {
    extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: u32, share: u32, sa: ?*anyopaque, disp: u32, flags: u32, tmpl: ?*anyopaque) callconv(.winapi) isize;
    extern "kernel32" fn ReadFile(h: isize, buf: [*]u8, n: u32, got: *u32, ov: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn CloseHandle(h: isize) callconv(.winapi) i32;
    extern "kernel32" fn GetEnvironmentVariableW(name: [*:0]const u16, buf: [*]u16, n: u32) callconv(.winapi) u32;
} else struct {};

fn readFileWin(path: []const u8, buf: []u8) ?[]const u8 {
    if (builtin.os.tag != .windows) return null;
    var w: [1024:0]u16 = undefined;
    const n = std.unicode.utf8ToUtf16Le(&w, path) catch return null;
    if (n >= w.len) return null;
    w[n] = 0;
    // GENERIC_READ, share read/write/delete (Chrome keeps the file open), OPEN_EXISTING.
    const h = k32.CreateFileW(&w, 0x80000000, 7, null, 3, 0, null);
    if (h == -1) return null;
    defer _ = k32.CloseHandle(h);
    var got: u32 = 0;
    if (k32.ReadFile(h, buf.ptr, @intCast(@min(buf.len, 1 << 20)), &got, null) == 0) return null;
    return buf[0..got];
}

fn env(name: [:0]const u8, buf: []u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        var wn: [64:0]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(&wn, name) catch return null;
        wn[n] = 0;
        var wv: [512]u16 = undefined;
        const got = k32.GetEnvironmentVariableW(&wn, &wv, wv.len);
        if (got == 0 or got >= wv.len) return null;
        const m = std.unicode.utf16LeToUtf8(buf, wv[0..got]) catch return null;
        return buf[0..m];
    }
    const v = std.c.getenv(name) orelse return null;
    const s = std.mem.span(v);
    if (s.len == 0 or s.len > buf.len) return null;
    @memcpy(buf[0..s.len], s);
    return buf[0..s.len];
}

/// The endpoint in `<dir>/DevToolsActivePort`, if the file is there.
pub fn activePortIn(dir: []const u8) ?Endpoint {
    if (dir.len == 0) return null;
    var pbuf: [1024]u8 = undefined;
    const sep: u8 = if (builtin.os.tag == .windows) '\\' else '/';
    const p = std.fmt.bufPrint(&pbuf, "{s}{c}DevToolsActivePort", .{ dir, sep }) catch return null;
    var fbuf: [512]u8 = undefined;
    return parseActivePort(readFile(p, &fbuf) orelse return null);
}

/// Linux: the executable of `pid`, written to `buf`.
pub fn exeOfPid(pid: i64, buf: []u8) ?[]const u8 {
    if (builtin.os.tag != .linux or pid <= 0) return null;
    var z: [64]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&z, "/proc/{d}/exe", .{pid}, 0) catch return null;
    const n = std.c.readlink(p, buf.ptr, buf.len);
    if (n <= 0) return null;
    var s = buf[0..@intCast(n)];
    if (std.mem.endsWith(u8, s, " (deleted)")) s = s[0 .. s.len - " (deleted)".len];
    return s;
}

/// True when the window's process is a Chromium browser.
pub fn isChromium(pid: i64, app: []const u8) bool {
    var buf: [1024]u8 = undefined;
    if (exeOfPid(pid, &buf)) |exe| return isChromiumName(exe);
    return isChromiumName(app);
}

/// Default profile directories, relative to the config root of each OS
/// (Linux `$XDG_CONFIG_HOME` or `~/.config`, macOS `~`, Windows
/// `%LOCALAPPDATA%`), by executable basename or app name. Linux Chrome
/// channels share the basename `chrome` and are told apart by their
/// install directory.
const DefaultDir = struct { name: []const u8, dirs: []const []const u8 };

const default_dirs = switch (builtin.os.tag) {
    .macos => [_]DefaultDir{
        .{ .name = "Google Chrome", .dirs = &.{"Library/Application Support/Google/Chrome"} },
        .{ .name = "Google Chrome Beta", .dirs = &.{"Library/Application Support/Google/Chrome Beta"} },
        .{ .name = "Google Chrome Canary", .dirs = &.{"Library/Application Support/Google/Chrome Canary"} },
        .{ .name = "Chromium", .dirs = &.{"Library/Application Support/Chromium"} },
        .{ .name = "Microsoft Edge", .dirs = &.{"Library/Application Support/Microsoft Edge"} },
        .{ .name = "Brave Browser", .dirs = &.{"Library/Application Support/BraveSoftware/Brave-Browser"} },
        .{ .name = "Arc", .dirs = &.{"Library/Application Support/Arc/User Data"} },
        .{ .name = "Vivaldi", .dirs = &.{"Library/Application Support/Vivaldi"} },
    },
    .windows => [_]DefaultDir{
        // Chrome and Chromium both run chrome.exe.
        .{ .name = "chrome", .dirs = &.{ "Google\\Chrome\\User Data", "Chromium\\User Data" } },
        .{ .name = "msedge", .dirs = &.{"Microsoft\\Edge\\User Data"} },
        .{ .name = "brave", .dirs = &.{"BraveSoftware\\Brave-Browser\\User Data"} },
        .{ .name = "vivaldi", .dirs = &.{"Vivaldi\\User Data"} },
    },
    else => [_]DefaultDir{
        .{ .name = "/google/chrome/", .dirs = &.{"google-chrome"} },
        .{ .name = "/google/chrome-beta/", .dirs = &.{"google-chrome-beta"} },
        .{ .name = "/google/chrome-unstable/", .dirs = &.{"google-chrome-unstable"} },
        .{ .name = "google-chrome", .dirs = &.{"google-chrome"} },
        .{ .name = "google-chrome-stable", .dirs = &.{"google-chrome"} },
        .{ .name = "google-chrome-beta", .dirs = &.{"google-chrome-beta"} },
        .{ .name = "google-chrome-unstable", .dirs = &.{"google-chrome-unstable"} },
        .{ .name = "chromium", .dirs = &.{"chromium"} },
        .{ .name = "chromium-browser", .dirs = &.{"chromium"} },
        .{ .name = "msedge", .dirs = &.{"microsoft-edge"} },
        .{ .name = "microsoft-edge", .dirs = &.{"microsoft-edge"} },
        .{ .name = "microsoft-edge-stable", .dirs = &.{"microsoft-edge"} },
        .{ .name = "brave", .dirs = &.{"BraveSoftware/Brave-Browser"} },
        .{ .name = "brave-browser", .dirs = &.{"BraveSoftware/Brave-Browser"} },
        .{ .name = "vivaldi", .dirs = &.{"vivaldi"} },
        .{ .name = "vivaldi-bin", .dirs = &.{"vivaldi"} },
    },
};

/// The default profile directories of the browser with this executable
/// path, basename or app name; empty when it is not known.
pub fn defaultDirsFor(exe_or_app: []const u8) []const []const u8 {
    // An install directory (a name with slashes) matches anywhere in the path.
    for (default_dirs) |d| if (std.mem.indexOfScalar(u8, d.name, '/') != null and
        std.mem.indexOf(u8, exe_or_app, d.name) != null) return d.dirs;
    var n = exe_or_app;
    if (std.mem.lastIndexOfAny(u8, n, "/\\")) |i| n = n[i + 1 ..];
    if (n.len > 4 and std.ascii.eqlIgnoreCase(n[n.len - 4 ..], ".exe")) n = n[0 .. n.len - 4];
    if (n.len > 4 and std.ascii.eqlIgnoreCase(n[n.len - 4 ..], ".app")) n = n[0 .. n.len - 4];
    for (default_dirs) |d| if (std.ascii.eqlIgnoreCase(d.name, n)) return d.dirs;
    return &.{};
}

/// Where to look, as `collect` takes it.
pub const Sources = struct {
    /// The process's own switches (empty off Linux).
    switches: Switches = .{},
    /// The config root the default dirs are relative to; empty for none.
    root: []const u8 = "",
    /// Default dirs of the window's browser (`defaultDirsFor`).
    defaults: []const []const u8 = &.{},
    /// Vouy-managed user-data dirs.
    profiles: []const []const u8 = &.{},
};

/// Fills `out` with endpoints, best first, and returns how many: the
/// process's own `--user-data-dir` file, its `--remote-debugging-port`,
/// its browser's default dirs (only when it names no profile of its own),
/// then Vouy's profiles. Duplicates are left out.
pub fn collect(src: Sources, out: []Endpoint) usize {
    var n: usize = 0;
    const add = struct {
        fn f(o: []Endpoint, k: *usize, e: Endpoint) void {
            if (k.* >= o.len) return;
            for (o[0..k.*]) |x| if (x.port == e.port and std.mem.eql(u8, x.path(), e.path())) return;
            o[k.*] = e;
            k.* += 1;
        }
    }.f;
    const sw = src.switches;
    if (sw.user_data_dir.len > 0) if (activePortIn(sw.user_data_dir)) |e| add(out, &n, e);
    if (sw.port) |port| if (port != 0) add(out, &n, .{ .port = port });
    if (sw.user_data_dir.len == 0 and src.root.len > 0) {
        const sep: u8 = if (builtin.os.tag == .windows) '\\' else '/';
        for (src.defaults) |d| {
            var dbuf: [1024]u8 = undefined;
            const dir = std.fmt.bufPrint(&dbuf, "{s}{c}{s}", .{ src.root, sep, d }) catch continue;
            if (activePortIn(dir)) |e| add(out, &n, e);
        }
    }
    for (src.profiles) |d| if (activePortIn(d)) |e| add(out, &n, e);
    return n;
}

/// Endpoints that may belong to the browser process `pid` whose window's
/// app name is `app`, best first (see `collect`). Unverified until
/// `cdp.zig` checks the port's owner and the browser's pid.
pub fn findEndpoints(pid: i64, app: []const u8, profiles: []const []const u8, out: []Endpoint) usize {
    var src: Sources = .{ .profiles = profiles };
    var cbuf: [16 * 1024]u8 = undefined;
    var ebuf: [1024]u8 = undefined;
    var exe: []const u8 = app;
    if (builtin.os.tag == .linux and pid > 0) {
        var z: [64]u8 = undefined;
        if (std.fmt.bufPrint(&z, "/proc/{d}/cmdline", .{pid})) |p| {
            if (readFile(p, &cbuf)) |cmd| src.switches = parseCmdline(cmd);
        } else |_| {}
        if (exeOfPid(pid, &ebuf)) |x| exe = x;
    }
    src.defaults = defaultDirsFor(exe);
    var root_buf: [512]u8 = undefined;
    src.root = switch (builtin.os.tag) {
        .windows => env("LOCALAPPDATA", &root_buf),
        .macos => env("HOME", &root_buf),
        else => env("XDG_CONFIG_HOME", &root_buf) orelse blk: {
            var hb: [480]u8 = undefined;
            const h = env("HOME", &hb) orelse break :blk null;
            break :blk std.fmt.bufPrint(&root_buf, "{s}/.config", .{h}) catch null;
        },
    } orelse "";
    return collect(src, out);
}

/// The best endpoint for `pid` (`findEndpoints` with no app name).
pub fn findEndpoint(pid: i64, profiles: []const []const u8) ?Endpoint {
    var out: [1]Endpoint = undefined;
    return if (findEndpoints(pid, "", profiles, &out) > 0) out[0] else null;
}

/// Pulls the browser WebSocket path out of a `/json/version` body
/// (`"webSocketDebuggerUrl": "ws://127.0.0.1:9222/devtools/browser/<id>"`).
pub fn pathFromVersion(body: []const u8, e: *Endpoint) bool {
    const key = "\"webSocketDebuggerUrl\"";
    const k = std.mem.indexOf(u8, body, key) orelse return false;
    const q1 = std.mem.indexOfScalarPos(u8, body, k + key.len, '"') orelse return false;
    const q2 = std.mem.indexOfScalarPos(u8, body, q1 + 1, '"') orelse return false;
    const url = body[q1 + 1 .. q2];
    const scheme = "ws://";
    if (!std.mem.startsWith(u8, url, scheme)) return false;
    const slash = std.mem.indexOfScalarPos(u8, url, scheme.len, '/') orelse return false;
    return e.setPath(url[slash..]);
}

const testing = std.testing;

test "chromium names" {
    try testing.expect(isChromiumName("/opt/pw-browsers/chromium-1243/chrome-linux64/chrome"));
    try testing.expect(isChromiumName("C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe"));
    try testing.expect(isChromiumName("msedge.exe"));
    try testing.expect(isChromiumName("Google Chrome"));
    try testing.expect(isChromiumName("Brave Browser.app"));
    try testing.expect(!isChromiumName("firefox"));
    try testing.expect(!isChromiumName("gtk3-widget-factory"));
}

test "DevToolsActivePort, command line and /json/version" {
    const e = parseActivePort("41235\n/devtools/browser/0b6c-11\n").?;
    try testing.expectEqual(@as(u16, 41235), e.port);
    try testing.expectEqualStrings("/devtools/browser/0b6c-11", e.path());
    try testing.expect(parseActivePort("x\n") == null);
    try testing.expect(parseActivePort("0\n/a\n") == null);
    const sw = parseCmdline("/usr/bin/chrome\x00--user-data-dir=/tmp/p q\x00--remote-debugging-port=9222\x00about:blank\x00");
    try testing.expectEqual(@as(?u16, 9222), sw.port);
    try testing.expectEqualStrings("/tmp/p q", sw.user_data_dir);
    try testing.expect(!sw.pipe);
    // The rewritten process title: one space-joined string.
    const t = parseCmdline("/opt/chrome --user-data-dir=/tmp/my profile --remote-debugging-port=0 --no-first-run data:text/html,x");
    try testing.expectEqualStrings("/tmp/my profile", t.user_data_dir);
    try testing.expectEqual(@as(?u16, 0), t.port);
    var v: Endpoint = .{ .port = 9222 };
    try testing.expect(pathFromVersion("{\"Browser\": \"Chrome/1\", \"webSocketDebuggerUrl\": \"ws://127.0.0.1:9222/devtools/browser/abc\"}", &v));
    try testing.expectEqualStrings("/devtools/browser/abc", v.path());
}

test "default dirs by executable or app name" {
    switch (builtin.os.tag) {
        .linux => {
            try testing.expectEqualStrings("google-chrome-beta", defaultDirsFor("/opt/google/chrome-beta/chrome")[0]);
            try testing.expectEqualStrings("google-chrome", defaultDirsFor("/opt/google/chrome/chrome")[0]);
            try testing.expectEqualStrings("BraveSoftware/Brave-Browser", defaultDirsFor("/opt/brave.com/brave/brave")[0]);
            try testing.expectEqualStrings("microsoft-edge", defaultDirsFor("/opt/microsoft/msedge/msedge")[0]);
            try testing.expectEqualStrings("chromium", defaultDirsFor("/usr/lib/chromium/chromium")[0]);
            // A test build in its own folder has no default profile.
            try testing.expectEqual(@as(usize, 0), defaultDirsFor("/opt/pw-browsers/chromium-1243/chrome-linux64/chrome").len);
        },
        .macos => try testing.expectEqualStrings("Library/Application Support/BraveSoftware/Brave-Browser", defaultDirsFor("Brave Browser")[0]),
        .windows => try testing.expectEqual(@as(usize, 2), defaultDirsFor("chrome.exe").len),
        else => {},
    }
    try testing.expectEqual(@as(usize, 0), defaultDirsFor("firefox").len);
}

test "endpoint candidates: own profile, own port, own browser's default dir, then Vouy profiles" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    for ([_][]const u8{ "own", "root/brave", "root/chrome", "vouy" }) |d| try tmp.dir.createDirPath(io, d);
    try tmp.dir.writeFile(io, .{ .sub_path = "own/DevToolsActivePort", .data = "1111\n/devtools/browser/own\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "root/brave/DevToolsActivePort", .data = "2222\n/devtools/browser/brave\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "root/chrome/DevToolsActivePort", .data = "3333\n/devtools/browser/chrome\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "vouy/DevToolsActivePort", .data = "4444\n/devtools/browser/vouy\n" });
    var base_buf: [512]u8 = undefined;
    const base = try std.fmt.bufPrint(&base_buf, ".zig-cache/tmp/{s}", .{&tmp.sub_path});
    var b1: [600]u8 = undefined;
    var b2: [600]u8 = undefined;
    var b3: [600]u8 = undefined;
    const own = try std.fmt.bufPrint(&b1, "{s}/own", .{base});
    const root = try std.fmt.bufPrint(&b2, "{s}/root", .{base});
    const vouy = try std.fmt.bufPrint(&b3, "{s}/vouy", .{base});
    var out: [6]Endpoint = undefined;

    // The window's own profile and port come first; another browser's
    // default dir is not looked at, and no default dir when the process
    // names its own profile.
    var n = collect(.{ .switches = .{ .user_data_dir = own, .port = 9222 }, .root = root, .defaults = &.{"brave"}, .profiles = &.{vouy} }, &out);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqual(@as(u16, 1111), out[0].port);
    try testing.expectEqual(@as(u16, 9222), out[1].port);
    try testing.expectEqual(@as(u16, 4444), out[2].port);

    // No switches: the window's browser's default dir, then Vouy's.
    n = collect(.{ .root = root, .defaults = &.{"brave"}, .profiles = &.{ vouy, vouy } }, &out);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(@as(u16, 2222), out[0].port);
    try testing.expectEqual(@as(u16, 4444), out[1].port);

    // An unknown browser: only Vouy's profiles.
    n = collect(.{ .root = root, .profiles = &.{vouy} }, &out);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqualStrings("/devtools/browser/vouy", out[0].path());
}
