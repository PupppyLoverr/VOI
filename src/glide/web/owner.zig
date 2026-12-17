//! Who listens on a loopback TCP port. A DevTools endpoint found on disk is
//! only a port number: a `DevToolsActivePort` file stays behind after the
//! browser exits, and a fixed `--remote-debugging-port` can be taken by
//! another local account before the browser starts. So before connecting,
//! the OS is asked which process holds the listening socket that a connect
//! to 127.0.0.1:`port` would reach, and it must be the window's browser.
//!
//! Linux reads `/proc/net/tcp` and `tcp6` and the process's open sockets.
//! Windows asks `GetExtendedTcpTable` (iphlpapi, loaded at run time) and
//! macOS lists the process's sockets with `proc_pidinfo`; both are
//! compile-checked only.

const std = @import("std");
const builtin = @import("builtin");

/// True when every listening socket that would take a connect to
/// 127.0.0.1:`port` belongs to process `pid` (and, on Linux, to this user),
/// and there is at least one.
pub fn listenerOwnedBy(port: u16, pid: i64) bool {
    if (pid <= 0 or port == 0) return false;
    return switch (builtin.os.tag) {
        .linux => linuxOwned(port, pid),
        .windows => windowsOwned(port, pid),
        .macos => macosOwned(port, pid),
        else => false,
    };
}

// ---- Linux ----

/// A `/proc/net/tcp` row that would accept a connect to 127.0.0.1.
const Row = struct { uid: u32, inode: u64 };

/// Local addresses (as `/proc/net/tcp*` prints them) that take a connect
/// to 127.0.0.1: itself and the IPv4 wildcard, and in tcp6 the wildcard
/// (dual-stack) and the IPv4-mapped forms.
const v4_hits = [_][]const u8{ "0100007F", "00000000" };
const v6_hits = [_][]const u8{ "00000000000000000000000000000000", "0000000000000000FFFF00000100007F", "0000000000000000FFFF000000000000" };

/// Parses one `/proc/net/tcp*` line; null when it is not a listener on
/// `port` at one of `hits`.
pub fn parseRow(line: []const u8, port: u16, hits: []const []const u8) ?Row {
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    _ = it.next() orelse return null; // "sl:"
    const local = it.next() orelse return null;
    _ = it.next() orelse return null; // remote
    const st = it.next() orelse return null;
    if (!std.mem.eql(u8, st, "0A")) return null; // LISTEN
    const colon = std.mem.indexOfScalar(u8, local, ':') orelse return null;
    const p = std.fmt.parseInt(u16, local[colon + 1 ..], 16) catch return null;
    if (p != port) return null;
    var hit = false;
    for (hits) |h| hit = hit or std.ascii.eqlIgnoreCase(h, local[0..colon]);
    if (!hit) return null;
    _ = it.next() orelse return null; // tx_queue:rx_queue
    _ = it.next() orelse return null; // tr:tm->when
    _ = it.next() orelse return null; // retrnsmt
    const uid = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
    _ = it.next() orelse return null; // timeout
    const inode = std.fmt.parseInt(u64, it.next() orelse return null, 10) catch return null;
    return .{ .uid = uid, .inode = inode };
}

/// Appends the listeners on `port` from one `/proc/net` table.
fn scanTable(path: [*:0]const u8, port: u16, hits: []const []const u8, out: []Row, n: *usize) bool {
    const fd = std.c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return true; // no IPv6, for example
    defer _ = std.c.close(fd);
    var buf: [16 * 1024]u8 = undefined;
    var have: usize = 0;
    while (true) {
        const r = std.c.read(fd, buf[have..].ptr, buf.len - have);
        if (r < 0) return false;
        have += @intCast(r);
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, buf[0..have], start, '\n')) |nl| {
            if (parseRow(buf[start..nl], port, hits)) |row| {
                if (n.* == out.len) return false;
                out[n.*] = row;
                n.* += 1;
            }
            start = nl + 1;
        }
        if (r == 0) return true;
        // Keep the partial last line; a line longer than the buffer is not a row.
        std.mem.copyForwards(u8, buf[0 .. have - start], buf[start..have]);
        have -= start;
        if (have == buf.len) have = 0;
    }
}

fn linuxOwned(port: u16, pid: i64) bool {
    if (builtin.os.tag != .linux) return false;
    var rows: [16]Row = undefined;
    var n: usize = 0;
    if (!scanTable("/proc/net/tcp", port, &v4_hits, &rows, &n)) return false;
    if (!scanTable("/proc/net/tcp6", port, &v6_hits, &rows, &n)) return false;
    if (n == 0) return false;
    const me = std.os.linux.getuid();
    for (rows[0..n]) |r| if (r.uid != me) return false;
    // Every listener's socket must be open in the process.
    var found: [16]bool = @splat(false);
    var z: [64]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&z, "/proc/{d}/fd", .{pid}, 0) catch return false;
    const dfd = std.c.open(dir, .{ .ACCMODE = .RDONLY, .DIRECTORY = true, .CLOEXEC = true });
    if (dfd < 0) return false;
    defer _ = std.c.close(dfd);
    var ents: [8192]u8 align(8) = undefined;
    while (true) {
        const got = std.os.linux.getdents64(dfd, &ents, ents.len);
        if (std.os.linux.errno(got) != .SUCCESS) return false;
        if (got == 0) break;
        var off: usize = 0;
        while (off < got) {
            const reclen = std.mem.readInt(u16, ents[off + 16 ..][0..2], .little);
            if (reclen == 0) return false;
            const name = std.mem.sliceTo(ents[off + 19 .. off + reclen], 0);
            off += reclen;
            if (name.len == 0 or name[0] == '.') continue;
            var lz: [96]u8 = undefined;
            const link = std.fmt.bufPrintSentinel(&lz, "/proc/{d}/fd/{s}", .{ pid, name }, 0) catch continue;
            var target: [64]u8 = undefined;
            const tl = std.c.readlink(link, &target, target.len);
            if (tl <= 0) continue;
            const t = target[0..@intCast(tl)];
            if (!std.mem.startsWith(u8, t, "socket:[") or t[t.len - 1] != ']') continue;
            const inode = std.fmt.parseInt(u64, t["socket:[".len .. t.len - 1], 10) catch continue;
            for (rows[0..n], 0..) |r, i| if (r.inode == inode) {
                found[i] = true;
            };
        }
    }
    for (found[0..n]) |f| if (!f) return false;
    return true;
}

// ---- Windows (compile-checked only) ----

const win = if (builtin.os.tag == .windows) struct {
    extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
} else struct {};

const WinApi = if (builtin.os.tag == .windows) std.builtin.CallingConvention.winapi else std.builtin.CallingConvention.c;

/// `GetExtendedTcpTable(table, size, order, af, class, reserved)`.
const GetExtendedTcpTable = *const fn (?*anyopaque, *u32, i32, u32, u32, u32) callconv(WinApi) u32;

fn tcpTableFn() ?GetExtendedTcpTable {
    if (builtin.os.tag != .windows) return null;
    const S = struct {
        var f: ?GetExtendedTcpTable = null;
        var tried = false;
    };
    if (!S.tried) {
        S.tried = true;
        // LOAD_LIBRARY_SEARCH_SYSTEM32
        if (win.LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("iphlpapi.dll"), null, 0x800)) |h| {
            if (win.GetProcAddress(h, "GetExtendedTcpTable")) |p| S.f = @ptrCast(@alignCast(p));
        }
    }
    return S.f;
}

/// Reads one listener table (`af` 2 or 23, TCP_TABLE_OWNER_PID_LISTENER)
/// into `buf`; null when it does not fit or the call fails.
fn winTable(f: GetExtendedTcpTable, af: u32, buf: []align(4) u8) ?[]const u8 {
    var size: u32 = @intCast(buf.len);
    if (f(buf.ptr, &size, 0, af, 3, 0) != 0) return null;
    return buf[0..size];
}

fn windowsOwned(port: u16, pid: i64) bool {
    const f = tcpTableFn() orelse return false;
    const buf = std.heap.c_allocator.alignedAlloc(u8, .@"4", 256 * 1024) catch return false;
    defer std.heap.c_allocator.free(buf);
    var n: usize = 0;
    // IPv4 rows: state, local addr, local port, remote addr, remote port, pid.
    const t4 = winTable(f, 2, buf) orelse return false;
    if (t4.len < 4) return false;
    const rows4 = std.mem.readInt(u32, t4[0..4], .little);
    var i: usize = 0;
    while (i < rows4) : (i += 1) {
        const off = 4 + i * 24;
        if (off + 24 > t4.len) return false;
        const r = t4[off..][0..24];
        const addr = std.mem.readInt(u32, r[4..8], .big);
        const p = std.mem.readInt(u16, r[8..10], .big);
        if (p != port or (addr != 0x7f000001 and addr != 0)) continue;
        if (std.mem.readInt(u32, r[20..24], .little) != pid) return false;
        n += 1;
    }
    // IPv6 rows (56 bytes): a dual-stack wildcard or mapped 127.0.0.1 also
    // takes the connect.
    if (winTable(f, 23, buf)) |t6| if (t6.len >= 4) {
        const rows6 = std.mem.readInt(u32, t6[0..4], .little);
        i = 0;
        while (i < rows6) : (i += 1) {
            const off = 4 + i * 56;
            if (off + 56 > t6.len) return false;
            const r = t6[off..][0..56];
            const p = std.mem.readInt(u16, r[20..22], .big);
            if (p != port) continue;
            const a = r[0..16];
            const any = std.mem.allEqual(u8, a, 0);
            const mapped = std.mem.allEqual(u8, a[0..10], 0) and a[10] == 0xff and a[11] == 0xff and
                (std.mem.eql(u8, a[12..16], &.{ 127, 0, 0, 1 }) or std.mem.allEqual(u8, a[12..16], 0));
            if (!any and !mapped) continue;
            if (std.mem.readInt(u32, r[52..56], .little) != pid) return false;
            n += 1;
        }
    };
    return n > 0;
}

// ---- macOS (compile-checked only) ----

const libproc = if (builtin.os.tag == .macos) struct {
    extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: ?*anyopaque, size: c_int) c_int;
    extern "c" fn proc_pidfdinfo(pid: c_int, fd: c_int, flavor: c_int, buffer: ?*anyopaque, size: c_int) c_int;
} else struct {};

/// Offsets in `struct socket_fdinfo` (sys/proc_info.h): `psi` starts at
/// 24; its TCP part (`soi_proto.pri_tcp`) at 24 + 240.
const mac = struct {
    const family = 24 + 160;
    const kind = 24 + 232;
    const tcp = 24 + 240;
    const lport = tcp + 4;
    const laddr4 = tcp + 48 + 12;
    const state = tcp + 80;
    const size = 1024;
};

fn macosOwned(port: u16, pid: i64) bool {
    if (builtin.os.tag != .macos) return false;
    const p: c_int = std.math.cast(c_int, pid) orelse return false;
    // proc_fdinfo: { int32 proc_fd; uint32 proc_fdtype }.
    var fds: [4096][2]u32 = undefined;
    const got = libproc.proc_pidinfo(p, 1, 0, &fds, @sizeOf(@TypeOf(fds))); // PROC_PIDLISTFDS
    if (got <= 0) return false;
    const count: usize = @intCast(@divTrunc(got, 8));
    for (fds[0..count]) |fd| {
        if (fd[1] != 2) continue; // PROX_FDTYPE_SOCKET
        var info: [mac.size]u8 align(8) = undefined;
        const n = libproc.proc_pidfdinfo(p, @bitCast(fd[0]), 3, &info, mac.size); // PROC_PIDFDSOCKETINFO
        if (n < mac.state + 4) continue;
        if (std.mem.readInt(i32, info[mac.kind..][0..4], .little) != 2) continue; // SOCKINFO_TCP
        if (std.mem.readInt(i32, info[mac.family..][0..4], .little) != 2) continue; // AF_INET
        if (std.mem.readInt(i32, info[mac.state..][0..4], .little) != 1) continue; // TSI_S_LISTEN
        const lp = std.mem.readInt(u16, info[mac.lport..][0..2], .big);
        if (lp != port) continue;
        // Only 127.0.0.1 itself: a more specific bind by someone else would
        // take connects from a wildcard listener.
        if (std.mem.readInt(u32, info[mac.laddr4..][0..4], .big) == 0x7f000001) return true;
    }
    return false;
}

// ---- tests ----

const testing = std.testing;

test "proc net rows" {
    const line = "   3: 0100007F:2328 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 41234 1 0000000000000000 100 0 0 10 0";
    const r = parseRow(line, 0x2328, &v4_hits).?;
    try testing.expectEqual(@as(u32, 1000), r.uid);
    try testing.expectEqual(@as(u64, 41234), r.inode);
    try testing.expect(parseRow(line, 0x2329, &v4_hits) == null);
    // Established, not listening.
    try testing.expect(parseRow("   4: 0100007F:2328 0100007F:9A3C 01 0 0 0 1000 0 7", 0x2328, &v4_hits) == null);
    // Another address does not take a connect to 127.0.0.1.
    try testing.expect(parseRow("   5: 0200007F:2328 00000000:0000 0A 0 0 0 1000 0 7", 0x2328, &v4_hits) == null);
    try testing.expect(parseRow("  sl  local_address rem_address   st tx_queue rx_queue", 0x2328, &v4_hits) == null);
}

test "the listener on a loopback port belongs to its process" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const ls = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    try testing.expect(ls >= 0);
    var sa: std.c.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    try testing.expectEqual(@as(c_int, 0), std.c.bind(ls, @ptrCast(&sa), @sizeOf(std.c.sockaddr.in)));
    var len: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
    try testing.expectEqual(@as(c_int, 0), std.c.getsockname(ls, @ptrCast(&sa), &len));
    const port = std.mem.bigToNative(u16, sa.port);
    // Bound but not listening yet: nobody takes a connect.
    try testing.expect(!listenerOwnedBy(port, std.c.getpid()));
    try testing.expectEqual(@as(c_int, 0), std.c.listen(ls, 4));
    try testing.expect(listenerOwnedBy(port, std.c.getpid()));
    // Another process (here pid 1) does not hold it.
    try testing.expect(!listenerOwnedBy(port, 1));
    try testing.expect(!listenerOwnedBy(port, std.c.getpid() + 1_000_000));
    _ = std.c.close(ls);
    try testing.expect(!listenerOwnedBy(port, std.c.getpid()));
}
