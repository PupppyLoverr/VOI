//! Byte streams for the CDP client: a TCP connection to 127.0.0.1 (the
//! browser's `--remote-debugging-port`) or a pair of pipe file descriptors
//! (`--remote-debugging-pipe`, for browsers Vouy launches itself).
//!
//! POSIX uses libc (`std.c`). Windows has no libc sockets in the engine's
//! link, so ws2_32 is opened from System32 on first use and its functions
//! found by name, as `platform/windows_sys.zig` does for user32; a missing
//! DLL degrades to `error.Unsupported`.
//!
//! Sockets and the engine's pipe ends are non-blocking, and every connect,
//! read and write waits with `poll` up to a deadline, so a hung browser can
//! never hang the engine.

const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;

pub const Error = error{ Unsupported, ConnectFailed, Timeout, Closed, Io };

/// A socket or pipe descriptor.
pub const Fd = if (is_windows) usize else std.c.fd_t;

pub const Stream = struct {
    rfd: Fd,
    wfd: Fd,
    kind: Kind,

    pub const Kind = enum { socket, pipe };

    /// Writes all of `bytes`, waiting for room until `deadline` (a
    /// `nowMs` value).
    pub fn writeAll(s: Stream, bytes: []const u8, deadline: i64) Error!void {
        var off: usize = 0;
        while (off < bytes.len) {
            try waitFd(s.wfd, false, deadline);
            const n = try rawWrite(s, bytes[off..]);
            off += n;
        }
    }

    /// Reads at least one byte into `buf`, waiting until `deadline`.
    pub fn read(s: Stream, buf: []u8, deadline: i64) Error!usize {
        try waitFd(s.rfd, true, deadline);
        return rawRead(s, buf);
    }

    pub fn close(s: Stream) void {
        if (is_windows) {
            if (s.kind == .socket) if (ws()) |w| {
                _ = w.closesocket(s.rfd);
            };
            return;
        }
        _ = std.c.close(s.rfd);
        if (s.wfd != s.rfd) _ = std.c.close(s.wfd);
    }
};

/// Milliseconds on a monotonic clock.
pub fn nowMs() i64 {
    if (is_windows) {
        var f: i64 = 0;
        var c: i64 = 0;
        _ = QueryPerformanceFrequency(&f);
        _ = QueryPerformanceCounter(&c);
        if (f <= 0) return 0;
        return @intCast(@divTrunc(@as(i128, c) * 1000, f));
    }
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, @intCast(ts.sec)) * 1000 + @divTrunc(@as(i64, @intCast(ts.nsec)), 1_000_000);
}

/// Nanoseconds on a monotonic clock, for measurements.
pub fn nowNs() u64 {
    if (is_windows) return @intCast(@max(0, nowMs()) * 1_000_000);
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) * 1_000_000_000 + @as(u64, @intCast(ts.nsec));
}

/// Fills `buf` from the OS random source, falling back to a hash of the
/// clock and a counter (enough for a WebSocket key and masks on localhost).
pub fn randomBytes(buf: []u8) void {
    if (osRandom(buf)) return;
    const S = struct {
        var n: u64 = 0;
    };
    var i: usize = 0;
    while (i < buf.len) : (i += 8) {
        S.n +%= 1;
        const v = std.hash.Wyhash.hash(S.n, std.mem.asBytes(&[_]u64{ nowNs(), @intFromPtr(buf.ptr), S.n }));
        const b = std.mem.asBytes(&v);
        const take = @min(8, buf.len - i);
        @memcpy(buf[i..][0..take], b[0..take]);
    }
}

fn osRandom(buf: []u8) bool {
    switch (builtin.os.tag) {
        .linux => {
            var off: usize = 0;
            while (off < buf.len) {
                const rc = std.os.linux.getrandom(buf[off..].ptr, buf.len - off, 0);
                if (std.os.linux.errno(rc) != .SUCCESS) return false;
                off += rc;
            }
            return true;
        },
        .macos, .ios, .freebsd, .openbsd, .netbsd => {
            std.c.arc4random_buf(buf.ptr, buf.len);
            return true;
        },
        .windows => {
            const f = advapiRandom() orelse return false;
            return f(buf.ptr, @intCast(buf.len)) != 0;
        },
        else => return false,
    }
}

/// Connects to 127.0.0.1:`port`. Only loopback: the CDP endpoint is never
/// reached over the network. The connect waits at most until `deadline`: a
/// listener whose accept queue is full (a hung or stopped browser, or some
/// other service on a stale port) leaves it pending, not refused. The
/// socket stays non-blocking; reads and writes wait with `poll`.
pub fn connectLoopback(port: u16, deadline: i64) Error!Stream {
    if (is_windows) {
        const w = ws() orelse return error.Unsupported;
        const s = w.socket(2, 1, 6); // AF_INET, SOCK_STREAM, IPPROTO_TCP
        if (s == ~@as(usize, 0)) return error.ConnectFailed;
        errdefer _ = w.closesocket(s);
        var on: u32 = 1;
        if (w.ioctlsocket(s, fionbio, &on) != 0) return error.ConnectFailed;
        var sa: WinSockaddrIn = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
        if (w.connect(s, &sa, @sizeOf(WinSockaddrIn)) != 0) {
            if (w.WSAGetLastError() != wsa_would_block) return error.ConnectFailed;
            try waitFd(s, false, deadline);
            var err: i32 = 0;
            var len: i32 = @sizeOf(i32);
            if (w.getsockopt(s, 0xffff, 0x1007, @ptrCast(&err), &len) != 0 or err != 0) return error.ConnectFailed; // SOL_SOCKET, SO_ERROR
        }
        return .{ .rfd = s, .wfd = s, .kind = .socket };
    }
    const fd = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM | cloexec, 0);
    if (fd < 0) return error.ConnectFailed;
    errdefer _ = std.c.close(fd);
    setNonblock(fd);
    var sa: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    if (builtin.os.tag.isDarwin()) {
        // No SIGPIPE when Chrome closes first (Linux uses MSG_NOSIGNAL).
        const one: c_int = 1;
        _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.NOSIGPIPE, &one, @sizeOf(c_int));
    }
    const one: c_int = 1;
    _ = std.c.setsockopt(fd, std.c.IPPROTO.TCP, 1, &one, @sizeOf(c_int)); // TCP_NODELAY
    if (std.c.connect(fd, @ptrCast(&sa), @sizeOf(std.c.sockaddr.in)) != 0) {
        switch (std.posix.errno(-1)) {
            // An interrupted connect goes on in the background, as a pending one does.
            .INPROGRESS, .AGAIN, .INTR => {
                try waitFd(fd, false, deadline);
                var err: c_int = 0;
                var len: std.c.socklen_t = @sizeOf(c_int);
                if (std.c.getsockopt(fd, std.c.SOL.SOCKET, std.c.SO.ERROR, &err, &len) != 0 or err != 0) return error.ConnectFailed;
            },
            else => return error.ConnectFailed,
        }
    }
    return .{ .rfd = fd, .wfd = fd, .kind = .socket };
}

/// Sets `O_NONBLOCK` on a descriptor (POSIX).
pub fn setNonblock(fd: std.c.fd_t) void {
    if (is_windows) return;
    const fl = std.c.fcntl(fd, std.c.F.GETFL);
    if (fl < 0) return;
    _ = std.c.fcntl(fd, std.c.F.SETFL, fl | @as(c_int, @bitCast(std.c.O{ .NONBLOCK = true })));
}

/// Wraps two pipe descriptors (POSIX only): `wfd` carries commands to the
/// browser's fd 3 and `rfd` reads replies from its fd 4.
pub fn fromPipes(rfd: Fd, wfd: Fd) Stream {
    return .{ .rfd = rfd, .wfd = wfd, .kind = .pipe };
}

const cloexec: c_uint = if (builtin.os.tag == .linux) std.c.SOCK.CLOEXEC else 0;

fn waitFd(fd: Fd, for_read: bool, deadline: i64) Error!void {
    while (true) {
        const left = deadline - nowMs();
        if (left <= 0) return error.Timeout;
        const t: c_int = @intCast(@min(left, 60_000));
        if (is_windows) {
            const w = ws() orelse return error.Unsupported;
            var p = [1]WinPollfd{.{ .fd = fd, .events = if (for_read) 0x100 else 0x10, .revents = 0 }};
            const rc = w.WSAPoll(&p, 1, t);
            if (rc < 0) return error.Io;
            if (rc == 0) continue;
            return;
        }
        var p = [1]std.c.pollfd{.{ .fd = fd, .events = if (for_read) std.c.POLL.IN else std.c.POLL.OUT, .revents = 0 }};
        const rc = std.c.poll(&p, 1, t);
        if (rc < 0) {
            if (std.posix.errno(rc) == .INTR) continue;
            return error.Io;
        }
        if (rc == 0) continue;
        // Readable data may still be pending alongside a hangup; the read
        // reports the close.
        return;
    }
}

fn rawRead(s: Stream, buf: []u8) Error!usize {
    if (is_windows) {
        const w = ws() orelse return error.Unsupported;
        const n = w.recv(s.rfd, buf.ptr, @intCast(@min(buf.len, std.math.maxInt(i32))), 0);
        if (n == 0) return error.Closed;
        if (n < 0) return if (w.WSAGetLastError() == wsa_would_block) 0 else error.Io;
        return @intCast(n);
    }
    while (true) {
        const n = if (s.kind == .socket) std.c.recv(s.rfd, buf.ptr, buf.len, 0) else std.c.read(s.rfd, buf.ptr, buf.len);
        if (n == 0) return error.Closed;
        if (n < 0) {
            const e = std.posix.errno(n);
            if (e == .INTR) continue;
            if (e == .AGAIN) return 0;
            return error.Io;
        }
        return @intCast(n);
    }
}

fn rawWrite(s: Stream, bytes: []const u8) Error!usize {
    if (is_windows) {
        const w = ws() orelse return error.Unsupported;
        const n = w.send(s.wfd, bytes.ptr, @intCast(@min(bytes.len, std.math.maxInt(i32))), 0);
        if (n < 0 and w.WSAGetLastError() == wsa_would_block) return 0;
        if (n <= 0) return error.Io;
        return @intCast(n);
    }
    while (true) {
        const n = if (s.kind == .socket) std.c.send(s.wfd, bytes.ptr, bytes.len, nosignal) else std.c.write(s.wfd, bytes.ptr, bytes.len);
        if (n < 0) {
            const e = std.posix.errno(n);
            if (e == .INTR) continue;
            if (e == .AGAIN) return 0;
            return error.Closed;
        }
        return @intCast(n);
    }
}

const nosignal: u32 = if (builtin.os.tag == .linux) std.c.MSG.NOSIGNAL else 0;

// ---- Windows: ws2_32 opened at run time ----

const WinSockaddrIn = extern struct { family: u16 = 2, port: u16, addr: u32, zero: [8]u8 = @splat(0) };
const WinPollfd = extern struct { fd: usize, events: i16, revents: i16 };

const WinApi = if (is_windows) std.builtin.CallingConvention.winapi else std.builtin.CallingConvention.c;

const Ws2 = struct {
    WSAStartup: *const fn (u16, *[512]u8) callconv(WinApi) i32,
    socket: *const fn (i32, i32, i32) callconv(WinApi) usize,
    connect: *const fn (usize, *const WinSockaddrIn, i32) callconv(WinApi) i32,
    send: *const fn (usize, [*]const u8, i32, i32) callconv(WinApi) i32,
    recv: *const fn (usize, [*]u8, i32, i32) callconv(WinApi) i32,
    closesocket: *const fn (usize) callconv(WinApi) i32,
    WSAPoll: *const fn ([*]WinPollfd, u32, i32) callconv(WinApi) i32,
    ioctlsocket: *const fn (usize, i32, *u32) callconv(WinApi) i32,
    getsockopt: *const fn (usize, i32, i32, [*]u8, *i32) callconv(WinApi) i32,
    WSAGetLastError: *const fn () callconv(WinApi) i32,
};

/// `FIONBIO` and `WSAEWOULDBLOCK`.
const fionbio: i32 = @bitCast(@as(u32, 0x8004667E));
const wsa_would_block: i32 = 10035;

const win = if (is_windows) struct {
    extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?*anyopaque, flags: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    extern "kernel32" fn QueryPerformanceCounter(c: *i64) callconv(.winapi) i32;
    extern "kernel32" fn QueryPerformanceFrequency(f: *i64) callconv(.winapi) i32;
} else struct {};

fn QueryPerformanceCounter(c: *i64) i32 {
    return if (is_windows) win.QueryPerformanceCounter(c) else 0;
}
fn QueryPerformanceFrequency(f: *i64) i32 {
    return if (is_windows) win.QueryPerformanceFrequency(f) else 0;
}

const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x800;

var ws_state: enum(u8) { unknown, ok, missing } = .unknown;
var ws_fns: Ws2 = undefined;

/// ws2_32, loaded and started once. The engine's calls are serialized by
/// its call lock, so no further locking is needed.
fn ws() ?*const Ws2 {
    if (!is_windows) return null;
    switch (ws_state) {
        .ok => return &ws_fns,
        .missing => return null,
        .unknown => {},
    }
    ws_state = .missing;
    const h = win.LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("ws2_32.dll"), null, LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return null;
    inline for (@typeInfo(Ws2).@"struct".field_names) |name| {
        const p = win.GetProcAddress(h, name) orelse return null;
        @field(ws_fns, name) = @ptrCast(@alignCast(p));
    }
    var data: [512]u8 = undefined;
    if (ws_fns.WSAStartup(0x0202, &data) != 0) return null;
    ws_state = .ok;
    return &ws_fns;
}

fn advapiRandom() ?*const fn ([*]u8, u32) callconv(WinApi) u8 {
    if (!is_windows) return null;
    const S = struct {
        var f: ?*const fn ([*]u8, u32) callconv(WinApi) u8 = null;
        var tried = false;
    };
    if (!S.tried) {
        S.tried = true;
        if (win.LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("advapi32.dll"), null, LOAD_LIBRARY_SEARCH_SYSTEM32)) |h| {
            // RtlGenRandom.
            if (win.GetProcAddress(h, "SystemFunction036")) |p| S.f = @ptrCast(@alignCast(p));
        }
    }
    return S.f;
}

test "connect keeps its deadline when the listener never accepts" {
    if (is_windows) return error.SkipZigTest;
    const ls = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    try std.testing.expect(ls >= 0);
    defer _ = std.c.close(ls);
    var sa: std.c.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    try std.testing.expectEqual(@as(c_int, 0), std.c.bind(ls, @ptrCast(&sa), @sizeOf(std.c.sockaddr.in)));
    try std.testing.expectEqual(@as(c_int, 0), std.c.listen(ls, 1));
    var len: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
    try std.testing.expectEqual(@as(c_int, 0), std.c.getsockname(ls, @ptrCast(&sa), &len));
    const port = std.mem.bigToNative(u16, sa.port);
    // Nothing accepts: the queue fills, and later connects stay pending.
    var held: [6]?Stream = @splat(null);
    defer for (held) |h| if (h) |x| x.close();
    var timeouts: usize = 0;
    const t0 = nowMs();
    for (&held) |*h| {
        h.* = connectLoopback(port, nowMs() + 100) catch |e| blk: {
            try std.testing.expectEqual(error.Timeout, e);
            timeouts += 1;
            break :blk null;
        };
    }
    try std.testing.expect(timeouts > 0);
    try std.testing.expect(nowMs() - t0 < 6 * 100 + 1000);
    // A closed port is refused at once.
    var free: std.c.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    const tmp = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    try std.testing.expectEqual(@as(c_int, 0), std.c.bind(tmp, @ptrCast(&free), @sizeOf(std.c.sockaddr.in)));
    len = @sizeOf(std.c.sockaddr.in);
    _ = std.c.getsockname(tmp, @ptrCast(&free), &len);
    _ = std.c.close(tmp);
    const t1 = nowMs();
    try std.testing.expectError(error.ConnectFailed, connectLoopback(std.mem.bigToNative(u16, free.port), nowMs() + 2000));
    try std.testing.expect(nowMs() - t1 < 500);
}

test "socket pair I/O with deadlines" {
    if (is_windows) return error.SkipZigTest;
    var fds: [2]std.c.fd_t = undefined;
    try std.testing.expectEqual(@as(c_int, 0), std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &fds));
    const a: Stream = .{ .rfd = fds[0], .wfd = fds[0], .kind = .socket };
    const b: Stream = .{ .rfd = fds[1], .wfd = fds[1], .kind = .socket };
    defer a.close();
    try a.writeAll("hello", nowMs() + 1000);
    var buf: [16]u8 = undefined;
    const n = try b.read(&buf, nowMs() + 1000);
    try std.testing.expectEqualStrings("hello", buf[0..n]);
    // Nothing more to read: the deadline fires.
    const t0 = nowMs();
    try std.testing.expectError(error.Timeout, b.read(&buf, nowMs() + 30));
    try std.testing.expect(nowMs() - t0 >= 25);
    b.close();
    // The peer closed.
    try std.testing.expectError(error.Closed, a.read(&buf, nowMs() + 1000));
    var r: [32]u8 = undefined;
    randomBytes(&r);
    try std.testing.expect(!std.mem.allEqual(u8, &r, 0));
}
