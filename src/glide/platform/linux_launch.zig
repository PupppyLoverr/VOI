//! Opens apps and URLs on Linux without a shell: resolves a desktop entry
//! (`gtk-launch <id>`, else `gio launch <file>`) or a command on PATH, or
//! hands a URL to `xdg-open`, and spawns it detached with a double fork so it
//! outlives nothing and never becomes our zombie.

const std = @import("std");
const backend = @import("../backend.zig");

const max_path = 1024;

/// Rejects arguments a launcher could take as an option or that cannot
/// cross `execve`.
fn argOk(s: []const u8) bool {
    return s.len > 0 and s.len < max_path and s[0] != '-' and std.mem.indexOfScalar(u8, s, 0) == null;
}

/// Commands that act on the whole system when run with no arguments, so
/// "open reboot" must not reach them through the PATH fallback: logind lets
/// the local user power off without a password on most desktops.
fn systemCommand(path: []const u8) bool {
    const deny = [_][]const u8{ "shutdown", "poweroff", "reboot", "halt", "init", "telinit", "killall5", "kexec" } ++
        [_][]const u8{ "pm-hibernate", "pm-suspend", "pm-suspend-hybrid", "s2ram", "s2disk", "s2both" } ++
        // These log out after a 60 s countdown when nobody answers.
        [_][]const u8{ "gnome-session-quit", "cinnamon-session-quit" };
    const base = std.fs.path.basename(path);
    for (deny) |d| if (std.ascii.eqlIgnoreCase(base, d)) return true;
    return false;
}

pub fn openUrl(url: []const u8) backend.Error!void {
    const u = std.mem.trim(u8, url, " \t\r\n");
    if (!argOk(u)) return error.ActionFailed;
    var buf: [max_path]u8 = undefined;
    if (findInPath("xdg-open", &buf)) |p| return spawn(&.{ p, u });
    if (findInPath("gio", &buf)) |p| return spawn(&.{ p, "open", u });
    return error.Unsupported;
}

pub fn openApp(name_or_path: []const u8) backend.Error!void {
    const n = std.mem.trim(u8, name_or_path, " \t\r\n");
    if (!argOk(n)) return error.NotFound;
    var buf: [max_path]u8 = undefined;
    var entry: [max_path]u8 = undefined;
    const desktop_file = if (std.mem.indexOfScalar(u8, n, '/') != null)
        if (std.mem.endsWith(u8, n, ".desktop")) n else null
    else
        findDesktopEntry(n, &entry);
    if (desktop_file) |path| {
        const explicit = path.ptr == n.ptr;
        if (explicit) {
            // The spawn cannot see the launcher fail, so check the file here.
            const z = std.fmt.bufPrintSentinel(&entry, "{s}", .{path}, 0) catch return error.NotFound;
            if (std.c.access(z, std.c.R_OK) != 0) return error.NotFound;
        }
        var gbuf: [max_path]u8 = undefined;
        var args: [3][]const u8 = undefined;
        const cmd = desktopCommand(path, explicit, findInPath("gtk-launch", &buf), findInPath("gio", &gbuf), &args) orelse
            return if (explicit) error.Unsupported else error.NotFound;
        return spawn(cmd);
    }
    if (systemCommand(n)) return error.NotFound;
    if (std.mem.indexOfScalar(u8, n, '/') != null) {
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{n}, 0) catch return error.NotFound;
        if (std.c.access(z, std.c.X_OK) != 0) return error.NotFound;
        return spawn(&.{n});
    }
    if (findInPath(n, &buf)) |p| return spawn(&.{p});
    var lower: [max_path]u8 = undefined;
    if (findInPath(std.ascii.lowerString(&lower, n), &buf)) |p| return spawn(&.{p});
    return error.NotFound;
}

/// The launcher command for a desktop entry. `gtk-launch` takes only a
/// desktop id and looks it up in the XDG data dirs, so a file given by path
/// goes to `gio launch <path>`: by id it would not launch, or would launch
/// another entry with the same id.
fn desktopCommand(path: []const u8, explicit: bool, gtk_launch: ?[]const u8, gio: ?[]const u8, out: *[3][]const u8) ?[]const []const u8 {
    const base = std.fs.path.basename(path);
    const id = base[0 .. base.len - ".desktop".len];
    if (!explicit and argOk(id)) if (gtk_launch) |p| {
        out[0] = p;
        out[1] = id;
        return out[0..2];
    };
    const g = gio orelse return null;
    out.* = .{ g, "launch", path };
    return out[0..3];
}

/// The executable `cmd` in PATH, written to `buf`.
fn findInPath(cmd: []const u8, buf: []u8) ?[]const u8 {
    if (cmd.len == 0 or std.mem.indexOfScalar(u8, cmd, '/') != null) return null;
    const path = if (std.c.getenv("PATH")) |p| std.mem.span(p) else "/usr/local/bin:/usr/bin:/bin";
    var it = std.mem.tokenizeScalar(u8, path, ':');
    while (it.next()) |dir| {
        const z = std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, cmd }, 0) catch continue;
        if (std.c.access(z, std.c.X_OK) == 0) return z;
    }
    return null;
}

/// Data directories in XDG order: $XDG_DATA_HOME, then $XDG_DATA_DIRS.
const DataDirs = struct {
    home: [max_path]u8 = undefined,
    list: [2][]const u8 = .{ "", "" },

    fn init(d: *DataDirs) void {
        if (std.c.getenv("XDG_DATA_HOME")) |h| {
            d.list[0] = std.mem.span(h);
        } else if (std.c.getenv("HOME")) |h| {
            d.list[0] = std.fmt.bufPrint(&d.home, "{s}/.local/share", .{std.mem.span(h)}) catch "";
        }
        d.list[1] = if (std.c.getenv("XDG_DATA_DIRS")) |p| std.mem.span(p) else "/usr/local/share:/usr/share";
    }
};

/// How well a desktop entry matches the requested app; higher is better.
const Match = enum(u8) { none, name_part, id_part, name, id };

/// Finds the desktop entry for an app name: an exact file id
/// ("firefox.desktop"), an exact Name= ("Text Editor"), then a part of
/// either ("nautilus" in "org.gnome.Nautilus.desktop"). Writes its path
/// to `out`.
fn findDesktopEntry(app: []const u8, out: *[max_path]u8) ?[]const u8 {
    var dirs: DataDirs = .{};
    dirs.init();
    var best: Match = .none;
    var best_len: usize = 0;
    var path: [max_path]u8 = undefined;
    var text: [4096]u8 = undefined;
    for (dirs.list) |list| {
        var it = std.mem.tokenizeScalar(u8, list, ':');
        while (it.next()) |root| {
            const dir_z = std.fmt.bufPrintSentinel(&path, "{s}/applications", .{root}, 0) catch continue;
            const dir = std.c.opendir(dir_z) orelse continue;
            defer _ = std.c.closedir(dir);
            while (std.c.readdir(dir)) |ent| {
                const file = std.mem.sliceTo(&ent.name, 0);
                if (!std.mem.endsWith(u8, file, ".desktop")) continue;
                const id = file[0 .. file.len - ".desktop".len];
                var m: Match = if (std.ascii.eqlIgnoreCase(id, app))
                    .id
                else if (std.ascii.findIgnoreCase(id, app) != null) .id_part else .none;
                if (@backingInt(m) < @backingInt(Match.name) and @backingInt(best) < @backingInt(Match.name)) {
                    const full = std.fmt.bufPrintSentinel(&path, "{s}/applications/{s}", .{ root, file }, 0) catch continue;
                    const entry = readEntry(full, &text) orelse continue;
                    if (entry.hidden) continue;
                    if (std.ascii.eqlIgnoreCase(entry.name, app)) {
                        m = .name;
                    } else if (m == .none and std.ascii.findIgnoreCase(entry.name, app) != null) m = .name_part;
                }
                if (@backingInt(m) <= @backingInt(best)) continue;
                best = m;
                best_len = (std.fmt.bufPrint(out, "{s}/applications/{s}", .{ root, file }) catch continue).len;
                if (m == .id) return out[0..best_len];
            }
        }
    }
    return if (best == .none) null else out[0..best_len];
}

const Entry = struct { name: []const u8, hidden: bool };

/// Reads the Name= and NoDisplay=/Hidden= keys of a desktop entry.
fn readEntry(path: [:0]const u8, buf: []u8) ?Entry {
    const fd = std.c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return null;
    defer _ = std.c.close(fd);
    const len = std.c.read(fd, buf.ptr, buf.len);
    if (len <= 0) return null;
    return parseEntry(buf[0..@intCast(len)]);
}

fn parseEntry(text: []const u8) Entry {
    var e: Entry = .{ .name = "", .hidden = false };
    var lines = std.mem.splitScalar(u8, text, '\n');
    var in_main = false;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len > 0 and line[0] == '[') {
            in_main = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_main) continue;
        if (e.name.len == 0 and std.mem.startsWith(u8, line, "Name=")) e.name = line[5..];
        if (std.mem.eql(u8, line, "NoDisplay=true") or std.mem.eql(u8, line, "Hidden=true")) e.hidden = true;
    }
    return e;
}

/// Runs `args` (args[0] an absolute path) in a new session, detached: the
/// intermediate child exits at once and the program is reparented to init.
/// Only async-signal-safe calls run between fork and exec.
fn spawn(args: []const []const u8) backend.Error!void {
    const gpa = std.heap.c_allocator;
    var argv: [8:null]?[*:0]const u8 = @splat(null);
    std.debug.assert(args.len < argv.len);
    var made: usize = 0;
    defer for (argv[0..made]) |p| gpa.free(std.mem.span(p.?));
    for (args) |a| {
        argv[made] = (try gpa.dupeSentinel(u8, a, 0)).ptr;
        made += 1;
    }
    const pid = std.c.fork();
    if (pid < 0) return error.ActionFailed;
    if (pid == 0) {
        _ = std.c.setsid();
        if (std.c.fork() == 0) {
            const null_fd = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
            if (null_fd >= 0) for (0..3) |fd| {
                _ = std.c.dup2(null_fd, @intCast(fd));
            };
            // Our D-Bus and X sockets must not leak into the app; kernels
            // before 5.9 lack close_range.
            const rc = std.os.linux.close_range(3, std.math.maxInt(std.c.fd_t), .{ .UNSHARE = false, .CLOEXEC = false });
            if (std.os.linux.errno(rc) != .SUCCESS) {
                var fd: c_int = 3;
                while (fd < 4096) : (fd += 1) _ = std.c.close(fd);
            }
            // Ignored signals and the blocked mask survive exec; Rust hosts
            // ignore SIGPIPE, which breaks pipelines in a launched terminal.
            var none: std.c.sigset_t = undefined;
            _ = std.c.sigemptyset(&none);
            _ = std.c.sigprocmask(std.c.SIG.SETMASK, &none, null);
            const dfl: std.c.Sigaction = .{ .handler = .{ .handler = std.c.SIG.DFL }, .mask = none, .flags = 0 };
            _ = std.c.sigaction(.PIPE, &dfl, null);
            _ = std.c.execve(argv[0].?, &argv, std.c.environ);
            std.c._exit(127);
        }
        std.c._exit(0);
    }
    var status: c_int = 0;
    while (true) {
        const rc = std.c.waitpid(pid, &status, 0);
        if (rc >= 0 or std.posix.errno(rc) != .INTR) break;
    }
}

test "desktop entry parsing" {
    const e = parseEntry("[Desktop Entry]\nType=Application\nName=Text Editor\nName[de]=Texteditor\n" ++
        "[Desktop Action new]\nName=New Window\nNoDisplay=true\n");
    try std.testing.expectEqualStrings("Text Editor", e.name);
    try std.testing.expect(!e.hidden);
    try std.testing.expect(parseEntry("[Desktop Entry]\nName=X\nNoDisplay=true\n").hidden);
    try std.testing.expect(!argOk("--help"));
    try std.testing.expect(argOk("https://example.com"));
    try std.testing.expect(systemCommand("poweroff") and systemCommand("Reboot") and systemCommand("/usr/sbin/shutdown"));
    try std.testing.expect(!systemCommand("firefox") and !systemCommand("true"));
}

test "a desktop file given by path is launched by path" {
    var out: [3][]const u8 = undefined;
    const by_path = desktopCommand("/home/u/Downloads/tool.desktop", true, "/usr/bin/gtk-launch", "/usr/bin/gio", &out).?;
    try std.testing.expectEqual(@as(usize, 3), by_path.len);
    try std.testing.expectEqualStrings("launch", by_path[1]);
    try std.testing.expectEqualStrings("/home/u/Downloads/tool.desktop", by_path[2]);
    try std.testing.expectEqual(@as(?[]const []const u8, null), desktopCommand("/x/tool.desktop", true, "/usr/bin/gtk-launch", null, &out));
    const by_id = desktopCommand("/usr/share/applications/org.gnome.Calculator.desktop", false, "/usr/bin/gtk-launch", "/usr/bin/gio", &out).?;
    try std.testing.expectEqualStrings("org.gnome.Calculator", by_id[1]);
}
