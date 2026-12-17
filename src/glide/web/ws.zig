//! A small WebSocket client (RFC 6455) for the Chrome DevTools Protocol, and
//! the NUL-delimited framing of `--remote-debugging-pipe`.
//!
//! Client frames are masked FIN text frames. Received frames may use 7, 16
//! or 64-bit lengths and continuation frames; pings are answered with pongs
//! and a close is answered and reported as `error.Closed`. A message is
//! capped at 16 MiB. No Origin header is sent: Chrome refuses WebSocket
//! upgrades from origins it does not allow, and a client without one is
//! treated as a local tool.

const std = @import("std");
const sock = @import("sock.zig");

pub const max_message = 16 << 20;

pub const Error = sock.Error || error{ OutOfMemory, Protocol, TooBig, Handshake };

pub const Op = struct {
    pub const continuation: u4 = 0;
    pub const text: u4 = 1;
    pub const binary: u4 = 2;
    pub const close: u4 = 8;
    pub const ping: u4 = 9;
    pub const pong: u4 = 10;
};

const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/// `Sec-WebSocket-Accept` for a `Sec-WebSocket-Key`: base64(SHA-1(key ++ GUID)).
pub fn acceptKey(key: []const u8, out: *[28]u8) []const u8 {
    var msg: [119]u8 = undefined;
    const n = @min(key.len, msg.len - guid.len);
    @memcpy(msg[0..n], key[0..n]);
    @memcpy(msg[n..][0..guid.len], guid);
    var d: [20]u8 = undefined;
    sha1(msg[0 .. n + guid.len], &d);
    return base64(out, &d);
}

/// SHA-1 of a message of at most 119 bytes (two blocks), as a rolled loop:
/// it only checks the handshake, and `std.crypto`'s unrolled version is
/// several KB larger.
fn sha1(msg: []const u8, out: *[20]u8) void {
    std.debug.assert(msg.len <= 119);
    var h = [5]u32{ 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0 };
    var buf: [128]u8 = @splat(0);
    @memcpy(buf[0..msg.len], msg);
    buf[msg.len] = 0x80;
    const blocks: usize = if (msg.len + 9 <= 64) 1 else 2;
    std.mem.writeInt(u64, buf[blocks * 64 - 8 ..][0..8], @as(u64, msg.len) * 8, .big);
    for (0..blocks) |bi| {
        var w: [80]u32 = undefined;
        for (0..16) |i| w[i] = std.mem.readInt(u32, buf[bi * 64 + i * 4 ..][0..4], .big);
        for (16..80) |i| w[i] = std.math.rotl(u32, w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        var v = h;
        for (0..80) |i| {
            const b = v[1];
            const c = v[2];
            const d = v[3];
            const f: u32, const k: u32 = if (i < 20)
                .{ (b & c) | (~b & d), 0x5A827999 }
            else if (i < 40)
                .{ b ^ c ^ d, 0x6ED9EBA1 }
            else if (i < 60)
                .{ (b & c) | (b & d) | (c & d), 0x8F1BBCDC }
            else
                .{ b ^ c ^ d, 0xCA62C1D6 };
            const a = v[0];
            const t = std.math.rotl(u32, a, 5) +% f +% v[4] +% k +% w[i];
            // Read everything before writing: `v = .{...}` stores in place.
            v = .{ t, a, std.math.rotl(u32, b, 30), c, d };
        }
        for (&h, v) |*x, y| x.* +%= y;
    }
    for (h, 0..) |x, i| std.mem.writeInt(u32, out[i * 4 ..][0..4], x, .big);
}

/// Standard base64 with padding; `out` must hold 4 * ceil(n / 3) bytes.
fn base64(out: []u8, in: []const u8) []const u8 {
    const tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    var o: usize = 0;
    var i: usize = 0;
    while (i < in.len) : (i += 3) {
        const left = in.len - i;
        const v: u32 = @as(u32, in[i]) << 16 | @as(u32, if (left > 1) in[i + 1] else 0) << 8 | @as(u32, if (left > 2) in[i + 2] else 0);
        out[o] = tbl[v >> 18 & 63];
        out[o + 1] = tbl[v >> 12 & 63];
        out[o + 2] = if (left > 1) tbl[v >> 6 & 63] else '=';
        out[o + 3] = if (left > 2) tbl[v & 63] else '=';
        o += 4;
    }
    return out[0..o];
}

/// Appends one frame. Client frames must be masked (`mask` set).
pub fn encodeFrame(gpa: std.mem.Allocator, out: *std.ArrayList(u8), op: u4, fin: bool, payload: []const u8, mask: ?[4]u8) error{OutOfMemory}!void {
    try out.ensureUnusedCapacity(gpa, payload.len + 14);
    out.appendAssumeCapacity(@as(u8, if (fin) 0x80 else 0) | op);
    const m: u8 = if (mask != null) 0x80 else 0;
    if (payload.len < 126) {
        out.appendAssumeCapacity(m | @as(u8, @intCast(payload.len)));
    } else if (payload.len <= 0xffff) {
        out.appendAssumeCapacity(m | 126);
        out.appendSliceAssumeCapacity(&std.mem.toBytes(std.mem.nativeToBig(u16, @intCast(payload.len))));
    } else {
        out.appendAssumeCapacity(m | 127);
        out.appendSliceAssumeCapacity(&std.mem.toBytes(std.mem.nativeToBig(u64, payload.len)));
    }
    if (mask) |k| {
        out.appendSliceAssumeCapacity(&k);
        const start = out.items.len;
        out.appendSliceAssumeCapacity(payload);
        for (out.items[start..], 0..) |*b, i| b.* ^= k[i & 3];
    } else out.appendSliceAssumeCapacity(payload);
}

pub const Header = struct {
    fin: bool,
    op: u4,
    /// Bytes before the payload.
    size: usize,
    len: u64,
    mask: ?[4]u8,
};

/// Parses a frame header at the start of `buf`, or null when more bytes
/// are needed.
pub fn parseHeader(buf: []const u8) error{ Protocol, TooBig }!?Header {
    if (buf.len < 2) return null;
    const b0 = buf[0];
    const b1 = buf[1];
    if (b0 & 0x70 != 0) return error.Protocol; // no extensions were negotiated
    var h: Header = .{ .fin = b0 & 0x80 != 0, .op = @truncate(b0), .size = 2, .len = b1 & 0x7f, .mask = null };
    if (h.len == 126) {
        if (buf.len < 4) return null;
        h.len = std.mem.readInt(u16, buf[2..4], .big);
        h.size = 4;
    } else if (h.len == 127) {
        if (buf.len < 10) return null;
        h.len = std.mem.readInt(u64, buf[2..10], .big);
        h.size = 10;
    }
    if (h.len > max_message) return error.TooBig;
    if (h.op >= 8 and (h.len > 125 or !h.fin)) return error.Protocol;
    if (b1 & 0x80 != 0) {
        if (buf.len < h.size + 4) return null;
        h.mask = buf[h.size..][0..4].*;
        h.size += 4;
    }
    return h;
}

/// A CDP connection: WebSocket frames, or NUL-delimited messages on pipes.
pub const Client = struct {
    gpa: std.mem.Allocator,
    stream: sock.Stream,
    pipe: bool,
    /// Received bytes not yet consumed, from `head`.
    in: std.ArrayList(u8) = .empty,
    head: usize = 0,
    /// The message being assembled (WebSocket fragments).
    msg: std.ArrayList(u8) = .empty,
    out: std.ArrayList(u8) = .empty,
    closed: bool = false,

    pub fn deinit(c: *Client) void {
        c.stream.close();
        c.in.deinit(c.gpa);
        c.msg.deinit(c.gpa);
        c.out.deinit(c.gpa);
        c.* = undefined;
    }

    /// Sends one text message.
    pub fn send(c: *Client, text: []const u8, deadline: i64) Error!void {
        if (c.closed) return error.Closed;
        c.out.clearRetainingCapacity();
        if (c.pipe) {
            try c.out.ensureUnusedCapacity(c.gpa, text.len + 1);
            c.out.appendSliceAssumeCapacity(text);
            c.out.appendAssumeCapacity(0);
        } else {
            var k: [4]u8 = undefined;
            sock.randomBytes(&k);
            try encodeFrame(c.gpa, &c.out, Op.text, true, text, k);
        }
        c.stream.writeAll(c.out.items, deadline) catch |e| {
            c.closed = true;
            return e;
        };
    }

    /// Receives the next whole message. The slice is valid until the next
    /// call.
    pub fn recv(c: *Client, deadline: i64) Error![]const u8 {
        if (c.closed) return error.Closed;
        return (if (c.pipe) c.recvPipe(deadline) else c.recvWs(deadline)) catch |e| {
            if (e != error.Timeout) c.closed = true;
            return e;
        };
    }

    fn pending(c: *Client) []u8 {
        return c.in.items[c.head..];
    }

    fn consume(c: *Client, n: usize) void {
        c.head += n;
        if (c.head == c.in.items.len) {
            c.in.clearRetainingCapacity();
            c.head = 0;
        }
    }

    fn fill(c: *Client, deadline: i64) Error!void {
        if (c.head > 0 and c.head * 2 >= c.in.items.len) {
            const rest = c.in.items.len - c.head;
            std.mem.copyForwards(u8, c.in.items[0..rest], c.in.items[c.head..]);
            c.in.shrinkRetainingCapacity(rest);
            c.head = 0;
        }
        if (c.in.items.len - c.head > max_message + 16) return error.TooBig;
        try c.in.ensureUnusedCapacity(c.gpa, 64 * 1024);
        const n = try c.stream.read(c.in.unusedCapacitySlice(), deadline);
        c.in.items.len += n;
    }

    fn recvPipe(c: *Client, deadline: i64) Error![]const u8 {
        var scanned: usize = 0;
        while (true) {
            const p = c.pending();
            if (std.mem.indexOfScalarPos(u8, p, scanned, 0)) |i| {
                c.msg.clearRetainingCapacity();
                try c.msg.appendSlice(c.gpa, p[0..i]);
                c.consume(i + 1);
                return c.msg.items;
            }
            scanned = p.len;
            if (scanned > max_message) return error.TooBig;
            try c.fill(deadline);
        }
    }

    fn recvWs(c: *Client, deadline: i64) Error![]const u8 {
        var in_message = false;
        c.msg.clearRetainingCapacity();
        while (true) {
            const h = (try parseHeader(c.pending())) orelse {
                try c.fill(deadline);
                continue;
            };
            const total = h.size + @as(usize, @intCast(h.len));
            if (c.pending().len < total) {
                try c.fill(deadline);
                continue;
            }
            const payload = c.pending()[h.size..total];
            if (h.mask) |k| for (payload, 0..) |*b, i| {
                b.* ^= k[i & 3];
            };
            switch (h.op) {
                Op.ping => {
                    var pong: std.ArrayList(u8) = .empty;
                    defer pong.deinit(c.gpa);
                    var k: [4]u8 = undefined;
                    sock.randomBytes(&k);
                    try encodeFrame(c.gpa, &pong, Op.pong, true, payload, k);
                    c.consume(total);
                    try c.stream.writeAll(pong.items, deadline);
                    continue;
                },
                Op.pong => {
                    c.consume(total);
                    continue;
                },
                Op.close => {
                    c.consume(total);
                    var bye: std.ArrayList(u8) = .empty;
                    defer bye.deinit(c.gpa);
                    var k: [4]u8 = undefined;
                    sock.randomBytes(&k);
                    encodeFrame(c.gpa, &bye, Op.close, true, "", k) catch {};
                    c.stream.writeAll(bye.items, @min(deadline, sock.nowMs() + 100)) catch {};
                    return error.Closed;
                },
                Op.text, Op.binary, Op.continuation => {
                    if ((h.op == Op.continuation) != in_message) return error.Protocol;
                    if (c.msg.items.len + payload.len > max_message) return error.TooBig;
                    try c.msg.appendSlice(c.gpa, payload);
                    c.consume(total);
                    if (h.fin) return c.msg.items;
                    in_message = true;
                },
                else => return error.Protocol,
            }
        }
    }
};

/// Opens a WebSocket to `ws://127.0.0.1:<port><path>`.
pub fn connect(gpa: std.mem.Allocator, port: u16, path: []const u8, deadline: i64) Error!Client {
    if (path.len == 0 or path[0] != '/' or std.mem.indexOfAny(u8, path, " \r\n") != null) return error.Handshake;
    const stream = try sock.connectLoopback(port, deadline);
    var c: Client = .{ .gpa = gpa, .stream = stream, .pipe = false };
    errdefer c.deinit();
    var raw: [16]u8 = undefined;
    sock.randomBytes(&raw);
    var key: [24]u8 = undefined;
    _ = base64(&key, &raw);
    var req: [512]u8 = undefined;
    const r = std.fmt.bufPrint(&req, "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\n\r\n", .{ path, port, &key }) catch return error.Handshake;
    try stream.writeAll(r, deadline);
    // Read the reply headers; anything after them is the first frame.
    while (true) {
        if (std.mem.indexOf(u8, c.in.items, "\r\n\r\n")) |end| {
            var want: [28]u8 = undefined;
            try checkUpgrade(c.in.items[0 .. end + 2], acceptKey(&key, &want));
            c.consume(end + 4);
            return c;
        }
        if (c.in.items.len > 16 * 1024) return error.Handshake;
        try c.fill(deadline);
    }
}

/// Checks a `101 Switching Protocols` reply and its accept key.
pub fn checkUpgrade(head: []const u8, want_accept: []const u8) Error!void {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    const status = lines.next() orelse return error.Handshake;
    if (!std.mem.startsWith(u8, status, "HTTP/1.1 101")) return error.Handshake;
    var ok = false;
    while (lines.next()) |l| {
        const colon = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, l[0..colon], " "), "sec-websocket-accept"))
            ok = std.mem.eql(u8, std.mem.trim(u8, l[colon + 1 ..], " \t"), want_accept);
    }
    if (!ok) return error.Handshake;
}

/// Wraps pipes opened for `--remote-debugging-pipe`.
pub fn pipeClient(gpa: std.mem.Allocator, rfd: sock.Fd, wfd: sock.Fd) Client {
    return .{ .gpa = gpa, .stream = sock.fromPipes(rfd, wfd), .pipe = true };
}

/// A plain `GET <path>` on loopback (`/json/version`). The body is written
/// to `buf`. Chrome keeps the connection open whatever `Connection` says, so
/// the reply ends at its `Content-Length`, not when the peer closes.
pub fn httpGet(port: u16, path: []const u8, buf: []u8, deadline: i64) Error![]const u8 {
    const s = try sock.connectLoopback(port, deadline);
    defer s.close();
    var req: [256]u8 = undefined;
    const r = std.fmt.bufPrint(&req, "GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nConnection: close\r\n\r\n", .{ path, port }) catch return error.Protocol;
    try s.writeAll(r, deadline);
    var n: usize = 0;
    var want: ?usize = null;
    while (n < buf.len) {
        if (want == null) if (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n")) |end| {
            if (!std.mem.startsWith(u8, buf[0..n], "HTTP/1.1 200")) return error.Protocol;
            want = end + 4 + (contentLength(buf[0..end]) orelse std.math.maxInt(usize) - end - 4);
        };
        if (want) |w| if (n >= w) break;
        const got = s.read(buf[n..], deadline) catch |e| if (e == error.Closed) break else return e;
        n += got;
    }
    const end = std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") orelse return error.Protocol;
    if (!std.mem.startsWith(u8, buf[0..n], "HTTP/1.1 200")) return error.Protocol;
    return buf[end + 4 .. @min(n, want orelse n)];
}

/// The `Content-Length` of an HTTP reply head, if it has a valid one.
pub fn contentLength(head: []const u8) ?usize {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    _ = lines.next();
    while (lines.next()) |l| {
        const colon = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, l[0..colon], " \t"), "content-length")) continue;
        return std.fmt.parseInt(usize, std.mem.trim(u8, l[colon + 1 ..], " \t"), 10) catch null;
    }
    return null;
}

// ---- tests ----

const testing = std.testing;

test "httpGet ends at Content-Length while the server keeps the connection open" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const ls = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    try testing.expect(ls >= 0);
    defer _ = std.c.close(ls);
    var sa: std.c.sockaddr.in = .{ .port = 0, .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    try testing.expectEqual(@as(c_int, 0), std.c.bind(ls, @ptrCast(&sa), @sizeOf(std.c.sockaddr.in)));
    try testing.expectEqual(@as(c_int, 0), std.c.listen(ls, 4));
    var len: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
    try testing.expectEqual(@as(c_int, 0), std.c.getsockname(ls, @ptrCast(&sa), &len));
    const Srv = struct {
        fn run(l: std.c.fd_t) void {
            const c = std.c.accept(l, null, null);
            if (c < 0) return;
            var b: [1024]u8 = undefined;
            _ = std.c.read(c, &b, b.len);
            const body = "{\"webSocketDebuggerUrl\": \"ws://127.0.0.1:1/devtools/browser/x\"}";
            var head: [128]u8 = undefined;
            const h = std.fmt.bufPrint(&head, "HTTP/1.1 200 OK\r\ncontent-length: {d}\r\nContent-Type: application/json\r\n\r\n", .{body.len}) catch return;
            _ = std.c.write(c, h.ptr, h.len);
            _ = std.c.write(c, body.ptr, body.len);
            // Keep the connection open, as Chrome does, then close.
            var ts: std.c.timespec = .{ .sec = 1, .nsec = 0 };
            _ = std.c.nanosleep(&ts, null);
            _ = std.c.close(c);
        }
    };
    const t = try std.Thread.spawn(.{}, Srv.run, .{ls});
    defer t.join();
    var buf: [4096]u8 = undefined;
    const t0 = sock.nowMs();
    const body = try httpGet(std.mem.bigToNative(u16, sa.port), "/json/version", &buf, sock.nowMs() + 800);
    try testing.expect(sock.nowMs() - t0 < 500);
    try testing.expectEqualStrings("{\"webSocketDebuggerUrl\": \"ws://127.0.0.1:1/devtools/browser/x\"}", body);
    try testing.expectEqual(@as(?usize, 12), contentLength("HTTP/1.1 200 OK\r\nX: y\r\nContent-Length:  12 \r\n"));
    try testing.expectEqual(@as(?usize, null), contentLength("HTTP/1.1 200 OK\r\nContent-Length: x\r\n"));
}

test "sha1 and base64 match std" {
    var r: [119]u8 = undefined;
    for (&r, 0..) |*b, i| b.* = @truncate(i *% 37 +% 11);
    for ([_]usize{ 0, 1, 2, 3, 55, 56, 60, 63, 64, 119 }) |n| {
        var mine: [20]u8 = undefined;
        sha1(r[0..n], &mine);
        var want: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(r[0..n], &want, .{});
        try testing.expectEqualSlices(u8, &want, &mine);
        var a: [160]u8 = undefined;
        var b: [160]u8 = undefined;
        try testing.expectEqualStrings(std.base64.standard.Encoder.encode(&b, r[0..n]), base64(&a, r[0..n]));
    }
}

test "accept key: the RFC 6455 example" {
    var out: [28]u8 = undefined;
    try testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", acceptKey("dGhlIHNhbXBsZSBub25jZQ==", &out));
    try checkUpgrade("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nsec-websocket-accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    try testing.expectError(error.Handshake, checkUpgrade("HTTP/1.1 101 OK\r\nSec-WebSocket-Accept: nope\r\n", "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="));
    try testing.expectError(error.Handshake, checkUpgrade("HTTP/1.1 403 Forbidden\r\n", "x"));
}

fn roundTrip(len: usize) !void {
    const gpa = testing.allocator;
    const payload = try gpa.alloc(u8, len);
    defer gpa.free(payload);
    for (payload, 0..) |*b, i| b.* = @truncate(i *% 31);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try encodeFrame(gpa, &out, Op.text, true, payload, .{ 1, 2, 3, 4 });
    const h = (try parseHeader(out.items)).?;
    try testing.expectEqual(@as(u64, len), h.len);
    try testing.expectEqual(@as(usize, if (len < 126) 6 else if (len <= 0xffff) 8 else 14), h.size);
    const body = out.items[h.size..];
    try testing.expectEqual(len, body.len);
    for (body, 0..) |*b, i| b.* ^= h.mask.?[i & 3];
    try testing.expectEqualSlices(u8, payload, body);
    // A truncated header asks for more bytes.
    try testing.expectEqual(@as(?Header, null), try parseHeader(out.items[0 .. h.size - 1]));
}

test "frame lengths: 125, 126, 65535, 65536" {
    for ([_]usize{ 0, 125, 126, 65535, 65536 }) |n| try roundTrip(n);
}

test "oversize and malformed frames" {
    var hdr = [_]u8{ 0x81, 127, 0, 0, 0, 0, 2, 0, 0, 0 }; // 32 MiB
    try testing.expectError(error.TooBig, parseHeader(&hdr));
    try testing.expectError(error.Protocol, parseHeader(&[_]u8{ 0xC1, 0 })); // RSV1
    try testing.expectError(error.Protocol, parseHeader(&[_]u8{ 0x09, 0 })); // fragmented ping
}

test "client: fragments, a ping in the middle, close; pipe framing" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const gpa = testing.allocator;
    var fds: [2]std.c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &fds));
    var c: Client = .{ .gpa = gpa, .stream = .{ .rfd = fds[0], .wfd = fds[0], .kind = .socket }, .pipe = false };
    defer c.deinit();
    const server: sock.Stream = .{ .rfd = fds[1], .wfd = fds[1], .kind = .socket };
    defer server.close();
    var srv: std.ArrayList(u8) = .empty;
    defer srv.deinit(gpa);
    // Server frames are unmasked: "Hel" + ping + "lo" + a 300-byte message.
    try encodeFrame(gpa, &srv, Op.text, false, "Hel", null);
    try encodeFrame(gpa, &srv, Op.ping, true, "p", null);
    try encodeFrame(gpa, &srv, Op.continuation, true, "lo", null);
    const big: [300]u8 = @splat('x');
    try encodeFrame(gpa, &srv, Op.text, true, &big, null);
    try encodeFrame(gpa, &srv, Op.close, true, "", null);
    const dl = sock.nowMs() + 2000;
    try server.writeAll(srv.items, dl);
    try testing.expectEqualStrings("Hello", try c.recv(dl));
    // The client answered the ping with a masked pong.
    var buf: [64]u8 = undefined;
    const n = try server.read(&buf, dl);
    const h = (try parseHeader(buf[0..n])).?;
    try testing.expectEqual(Op.pong, h.op);
    try testing.expect(h.mask != null);
    try testing.expectEqual(@as(usize, 300), (try c.recv(dl)).len);
    try testing.expectError(error.Closed, c.recv(dl));
    try testing.expectError(error.Closed, c.send("x", dl));

    // Pipe mode: NUL-delimited, split across reads.
    var p: [2]std.c.fd_t = undefined;
    try testing.expectEqual(@as(c_int, 0), std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &p));
    var pc = pipeClient(gpa, p[0], p[0]);
    pc.stream.kind = .socket;
    defer pc.deinit();
    const ps: sock.Stream = .{ .rfd = p[1], .wfd = p[1], .kind = .socket };
    defer ps.close();
    try ps.writeAll("{\"id\":1}\x00{\"id\"", dl);
    try testing.expectEqualStrings("{\"id\":1}", try pc.recv(dl));
    try ps.writeAll(":2}\x00", dl);
    try testing.expectEqualStrings("{\"id\":2}", try pc.recv(dl));
    try pc.send("{\"id\":3}", dl);
    const m = try ps.read(&buf, dl);
    try testing.expectEqualStrings("{\"id\":3}\x00", buf[0..m]);
}
