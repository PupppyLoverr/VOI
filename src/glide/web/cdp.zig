//! Chrome DevTools Protocol sessions: one browser-level connection per
//! browser process, flat sessions attached to page targets, an isolated
//! JavaScript world per page for the walker, and trusted input through the
//! `Input` domain (which never moves the OS pointer or takes focus).
//!
//! Before a TCP endpoint is used, the OS must say that the window's own
//! process holds the listening socket (`owner.zig`), and the browser must
//! then report that same process as its one browser process. The walker's
//! functions live under names that hold a random token made per
//! connection, so nothing else in the isolated world can guess them.

const std = @import("std");
const builtin = @import("builtin");
const ws = @import("ws.zig");
const sock = @import("sock.zig");
const walker = @import("walker.zig");
const discover = @import("discover.zig");
const owner = @import("owner.zig");

pub const Error = ws.Error || error{ Cdp, BadReply, NoTarget, Provenance, Stale };

const Value = std.json.Value;

/// A parsed CDP reply. `result()` is its `result` object. Parsed the same
/// way as the engine's requests (`parseFromSliceLeaky` into an arena), so
/// the JSON parser is linked once.
pub const Reply = struct {
    arena: *std.heap.ArenaAllocator,
    value: Value,

    pub fn result(r: *const Reply) ?Value {
        if (r.value != .object) return null;
        return r.value.object.get("result");
    }

    pub fn deinit(r: *Reply) void {
        const gpa = r.arena.child_allocator;
        r.arena.deinit();
        gpa.destroy(r.arena);
    }
};

pub fn field(v: ?Value, name: []const u8) ?Value {
    const x = v orelse return null;
    if (x != .object) return null;
    return x.object.get(name);
}

pub fn fieldStr(v: ?Value, name: []const u8) []const u8 {
    const x = field(v, name) orelse return "";
    return if (x == .string) x.string else "";
}

pub fn fieldNum(v: ?Value, name: []const u8) ?f64 {
    const x = field(v, name) orelse return null;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |t| @floatFromInt(std.fmt.parseInt(i64, t, 10) catch return null),
        else => null,
    };
}

/// Appends `s` as a JSON string literal.
pub fn jsonStr(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) error{OutOfMemory}!void {
    try out.append(gpa, '"');
    for (s) |c| switch (c) {
        '"' => try out.appendSlice(gpa, "\\\""),
        '\\' => try out.appendSlice(gpa, "\\\\"),
        '\n' => try out.appendSlice(gpa, "\\n"),
        '\r' => try out.appendSlice(gpa, "\\r"),
        '\t' => try out.appendSlice(gpa, "\\t"),
        0...8, 11, 12, 14...0x1f => {
            var b: [6]u8 = undefined;
            try out.appendSlice(gpa, std.fmt.bufPrint(&b, "\\u{x:0>4}", .{c}) catch unreachable);
        },
        else => try out.append(gpa, c),
    };
    try out.append(gpa, '"');
}

/// A page target with an attached flat session.
pub const Target = struct {
    id_buf: [64]u8 = undefined,
    id_len: u8 = 0,
    session_buf: [64]u8 = undefined,
    session_len: u8 = 0,
    /// The isolated world's execution context, 0 when none yet.
    ctx: i64 = 0,
    /// `define_js` ran in `ctx`.
    defined: bool = false,
    /// The last read generations whose elements this page holds.
    gens: [4]u64 = @splat(0),
    gen_next: u8 = 0,

    pub fn id(t: *const Target) []const u8 {
        return t.id_buf[0..t.id_len];
    }
    pub fn session(t: *const Target) []const u8 {
        return t.session_buf[0..t.session_len];
    }
    pub fn holds(t: *const Target, gen: u64) bool {
        return gen != 0 and std.mem.indexOfScalar(u64, &t.gens, gen) != null;
    }
    fn noteGen(t: *Target, gen: u64) void {
        t.gens[t.gen_next] = gen;
        t.gen_next = @intCast((t.gen_next + 1) % t.gens.len);
    }
};

fn copyInto(buf: []u8, len: *u8, s: []const u8) bool {
    if (s.len > buf.len) return false;
    @memcpy(buf[0..s.len], s);
    len.* = @intCast(s.len);
    return true;
}

pub const Candidate = struct { id: []const u8, len: usize };

/// Page targets for a window titled `window_title`, best first: pages whose
/// title starts the window title, longest title first; when none does,
/// every page in list order. At most `out.len` are kept.
pub fn rankPages(infos: []const Value, window_title: []const u8, out: []Candidate) usize {
    var n: usize = 0;
    var best: usize = 0;
    for (infos) |ti| {
        if (!std.mem.eql(u8, fieldStr(ti, "type"), "page")) continue;
        const id = fieldStr(ti, "targetId");
        if (id.len == 0) continue;
        const title = fieldStr(ti, "title");
        const len = if (title.len > 0 and std.mem.startsWith(u8, window_title, title)) title.len else 0;
        if (len == 0 and best > 0) continue;
        if (len > 0 and best == 0) n = 0; // the first match drops the unmatched pages
        best = @max(best, len);
        // Insert in order of length, longest first; the shortest falls off.
        var i = n;
        if (n == out.len) {
            if (out.len == 0 or out[out.len - 1].len >= len) continue;
            i = out.len - 1;
        } else n += 1;
        while (i > 0 and out[i - 1].len < len) : (i -= 1) out[i] = out[i - 1];
        out[i] = .{ .id = id, .len = len };
    }
    return n;
}

pub const Browser = struct {
    gpa: std.mem.Allocator,
    client: ws.Client,
    /// The browser process id, verified against the browser itself.
    pid: i64,
    /// Set when Vouy launched this browser; it is stopped on `close`.
    child: i64 = 0,
    next_id: u32 = 1,
    product_buf: [64]u8 = undefined,
    product_len: u8 = 0,
    targets: [8]Target = undefined,
    n_targets: u8 = 0,
    err_buf: [200]u8 = undefined,
    err_len: u8 = 0,
    out: std.ArrayList(u8) = .empty,
    /// Random hex for this connection; the walker's names start with
    /// `__vouy_` and this token.
    tok: [32]u8 = @splat('0'),

    pub fn product(b: *const Browser) []const u8 {
        return b.product_buf[0..b.product_len];
    }

    /// The last CDP error message.
    pub fn lastError(b: *const Browser) []const u8 {
        return b.err_buf[0..b.err_len];
    }

    pub fn close(b: *Browser) void {
        const gpa = b.gpa;
        b.client.deinit();
        b.out.deinit(gpa);
        if (builtin.os.tag != .windows and b.child > 0) {
            // Closing the pipes already asks it to quit; give it 2 s, then kill.
            const child: std.c.pid_t = @intCast(b.child);
            _ = std.c.kill(child, .TERM);
            var st: c_int = 0;
            var waited: u32 = 0;
            while (std.c.waitpid(child, &st, std.c.W.NOHANG) == 0) : (waited += 10) {
                if (waited >= 2000) {
                    _ = std.c.kill(child, .KILL);
                    _ = std.c.waitpid(child, &st, 0);
                    break;
                }
                var ts: std.c.timespec = .{ .sec = 0, .nsec = 10_000_000 };
                _ = std.c.nanosleep(&ts, null);
            }
        }
        gpa.destroy(b);
    }

    /// Sends `method` with `params` (a JSON object, or "" for none) to the
    /// browser, or to `t`'s session, and waits for its reply. Events are
    /// skipped.
    pub fn call(b: *Browser, method: []const u8, params: []const u8, t: ?*const Target, deadline: i64) Error!Reply {
        return b.wait(try b.post(method, params, t, deadline), deadline);
    }

    /// Sends a command without waiting; returns its id for `wait`.
    pub fn post(b: *Browser, method: []const u8, params: []const u8, t: ?*const Target, deadline: i64) Error!u32 {
        const gpa = b.gpa;
        const want = b.next_id;
        b.next_id +%= 1;
        b.out.clearRetainingCapacity();
        var nb: [16]u8 = undefined;
        try b.out.appendSlice(gpa, "{\"id\":");
        try b.out.appendSlice(gpa, std.fmt.bufPrint(&nb, "{d}", .{want}) catch unreachable);
        try b.out.appendSlice(gpa, ",\"method\":\"");
        try b.out.appendSlice(gpa, method);
        try b.out.append(gpa, '"');
        if (params.len > 0) {
            try b.out.appendSlice(gpa, ",\"params\":");
            try b.out.appendSlice(gpa, params);
        }
        if (t) |x| {
            try b.out.appendSlice(gpa, ",\"sessionId\":\"");
            try b.out.appendSlice(gpa, x.session());
            try b.out.append(gpa, '"');
        }
        try b.out.append(gpa, '}');
        try b.client.send(b.out.items, deadline);
        return want;
    }

    /// Waits for the reply to command `want`, skipping events and the
    /// replies to earlier commands.
    pub fn wait(b: *Browser, want: u32, deadline: i64) Error!Reply {
        const gpa = b.gpa;
        while (true) {
            const msg = try b.client.recv(deadline);
            const pre = "{\"id\":";
            if (!std.mem.startsWith(u8, msg, pre)) continue;
            var end: usize = pre.len;
            while (end < msg.len and std.ascii.isDigit(msg[end])) end += 1;
            const got = std.fmt.parseInt(u32, msg[pre.len..end], 10) catch continue;
            if (got != want) continue;
            const arena = try gpa.create(std.heap.ArenaAllocator);
            arena.* = .init(gpa);
            var r: Reply = .{ .arena = arena, .value = .null };
            errdefer r.deinit();
            const a = arena.allocator();
            // `msg` is reused by the next receive; the values point into this copy.
            const copy = try a.dupe(u8, msg);
            // A lone surrogate escape (page text cut mid-pair) would fail
            // the whole reply; it becomes U+FFFD.
            fixSurrogates(copy);
            r.value = std.json.parseFromSliceLeaky(Value, a, copy, .{ .duplicate_field_behavior = .use_last, .parse_numbers = false }) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.BadReply,
            };
            if (r.value == .object) if (r.value.object.get("error")) |e| {
                const m = fieldStr(e, "message");
                const n = @min(m.len, b.err_buf.len);
                @memcpy(b.err_buf[0..n], m[0..n]);
                b.err_len = @intCast(n);
                return error.Cdp;
            };
            return r;
        }
    }

    /// Checks that the browser at the other end is process `pid`
    /// (`SystemInfo.getProcessInfo`), and reads its product name.
    fn verify(b: *Browser, pid: i64, deadline: i64) Error!void {
        var r = try b.call("SystemInfo.getProcessInfo", "", null, deadline);
        defer r.deinit();
        if (!browserIs(r.result(), pid)) return error.Provenance;
        var v = try b.call("Browser.getVersion", "", null, deadline);
        defer v.deinit();
        _ = copyInto(&b.product_buf, &b.product_len, fieldStr(v.result(), "product"));
    }

    fn findTarget(b: *Browser, id: []const u8) ?*Target {
        for (b.targets[0..b.n_targets]) |*t| if (std.mem.eql(u8, t.id(), id)) return t;
        return null;
    }

    pub fn targetHolding(b: *Browser, gen: u64) ?*Target {
        for (b.targets[0..b.n_targets]) |*t| if (t.holds(gen)) return t;
        return null;
    }

    fn dropTarget(b: *Browser, t: *Target) void {
        const i = (@intFromPtr(t) - @intFromPtr(&b.targets[0])) / @sizeOf(Target);
        var j = i;
        while (j + 1 < b.n_targets) : (j += 1) b.targets[j] = b.targets[j + 1];
        b.n_targets -= 1;
    }

    fn attach(b: *Browser, id: []const u8, deadline: i64) Error!*Target {
        if (b.findTarget(id)) |t| return t;
        var p: std.ArrayList(u8) = .empty;
        defer p.deinit(b.gpa);
        try p.appendSlice(b.gpa, "{\"targetId\":");
        try jsonStr(b.gpa, &p, id);
        try p.appendSlice(b.gpa, ",\"flatten\":true}");
        var r = try b.call("Target.attachToTarget", p.items, null, deadline);
        defer r.deinit();
        const sid = fieldStr(r.result(), "sessionId");
        if (b.n_targets == b.targets.len) {
            // Drop the oldest session, and tell the browser so it does not
            // keep it (the reply is skipped by a later wait).
            const old = &b.targets[0];
            var dp: std.ArrayList(u8) = .empty;
            defer dp.deinit(b.gpa);
            try dp.appendSlice(b.gpa, "{\"sessionId\":");
            try jsonStr(b.gpa, &dp, old.session());
            try dp.append(b.gpa, '}');
            _ = b.post("Target.detachFromTarget", dp.items, null, deadline) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {},
            };
            b.dropTarget(old);
        }
        const t = &b.targets[b.n_targets];
        t.* = .{};
        if (!copyInto(&t.id_buf, &t.id_len, id) or !copyInto(&t.session_buf, &t.session_len, sid) or sid.len == 0) return error.BadReply;
        b.n_targets += 1;
        return t;
    }

    /// The page target shown in the browser window titled `window_title`.
    /// Pages whose title starts the window title are tried longest title
    /// first (all pages when none matches), and the first whose document
    /// is visible is it. Visibility is read in the isolated world, where
    /// the page cannot fake `document.visibilityState`. No visible page is
    /// `error.NoTarget`.
    pub fn pickTarget(b: *Browser, window_title: []const u8, deadline: i64) Error!*Target {
        var r = try b.call("Target.getTargets", "", null, deadline);
        defer r.deinit();
        const infos = field(r.result(), "targetInfos") orelse return error.NoTarget;
        if (infos != .array) return error.NoTarget;
        var cand: [8]Candidate = undefined;
        const n = rankPages(infos.array.items, window_title, &cand);
        for (cand[0..n]) |c| {
            // `attach` may move earlier targets; only the newest is held.
            const t = b.attach(c.id, deadline) catch |e| switch (e) {
                error.Cdp, error.BadReply => continue,
                else => return e,
            };
            var v = b.run(t, "document.visibilityState", deadline) catch |e| switch (e) {
                error.Cdp, error.BadReply => continue,
                else => return e,
            };
            defer v.deinit();
            if (std.mem.eql(u8, fieldStr(field(v.result(), "result"), "value"), "visible")) return t;
        }
        return error.NoTarget;
    }

    fn ensureWorld(b: *Browser, t: *Target, deadline: i64) Error!void {
        if (t.ctx == 0) {
            var p: std.ArrayList(u8) = .empty;
            defer p.deinit(b.gpa);
            try p.appendSlice(b.gpa, "{\"frameId\":");
            try jsonStr(b.gpa, &p, t.id());
            try p.appendSlice(b.gpa, ",\"worldName\":\"vouy\"}");
            // A page target's id is its main frame's id.
            var r = b.call("Page.createIsolatedWorld", p.items, t, deadline) catch |e| {
                if (e != error.Cdp) return e;
                return b.ensureWorldFromTree(t, deadline);
            };
            defer r.deinit();
            const c = fieldNum(r.result(), "executionContextId") orelse return error.BadReply;
            t.ctx = @intFromFloat(c);
            t.defined = false;
        }
        if (!t.defined) {
            var e: std.ArrayList(u8) = .empty;
            defer e.deinit(b.gpa);
            try e.appendSlice(b.gpa, walker.define_js);
            try e.appendSlice(b.gpa, "(\"__vouy_");
            try e.appendSlice(b.gpa, &b.tok);
            try e.appendSlice(b.gpa, "\")");
            var r = try b.evaluate(t, e.items, false, deadline);
            r.deinit();
            t.defined = true;
        }
    }

    fn ensureWorldFromTree(b: *Browser, t: *Target, deadline: i64) Error!void {
        var tree = try b.call("Page.getFrameTree", "", t, deadline);
        defer tree.deinit();
        const fid = fieldStr(field(field(tree.result(), "frameTree"), "frame"), "id");
        var p: std.ArrayList(u8) = .empty;
        defer p.deinit(b.gpa);
        try p.appendSlice(b.gpa, "{\"frameId\":");
        try jsonStr(b.gpa, &p, fid);
        try p.appendSlice(b.gpa, ",\"worldName\":\"vouy\"}");
        var r = try b.call("Page.createIsolatedWorld", p.items, t, deadline);
        defer r.deinit();
        t.ctx = @intFromFloat(fieldNum(r.result(), "executionContextId") orelse return error.BadReply);
        t.defined = false;
    }

    /// `Runtime.evaluate` in `t`'s isolated world. A thrown exception is an
    /// error; the caller reads `result.result.value`.
    fn evaluate(b: *Browser, t: *Target, expr: []const u8, by_value: bool, deadline: i64) Error!Reply {
        var p: std.ArrayList(u8) = .empty;
        defer p.deinit(b.gpa);
        try p.appendSlice(b.gpa, "{\"expression\":");
        try jsonStr(b.gpa, &p, expr);
        var nb: [24]u8 = undefined;
        try p.appendSlice(b.gpa, ",\"contextId\":");
        try p.appendSlice(b.gpa, std.fmt.bufPrint(&nb, "{d}", .{t.ctx}) catch unreachable);
        if (by_value) try p.appendSlice(b.gpa, ",\"returnByValue\":true");
        try p.append(b.gpa, '}');
        var r = try b.call("Runtime.evaluate", p.items, t, deadline);
        if (field(r.result(), "exceptionDetails") != null) {
            const d = fieldStr(field(field(r.result(), "exceptionDetails"), "exception"), "description");
            const n = @min(d.len, b.err_buf.len);
            @memcpy(b.err_buf[0..n], d[0..n]);
            b.err_len = @intCast(n);
            r.deinit();
            return error.Cdp;
        }
        return r;
    }

    /// Evaluates `expr` in the isolated world, re-creating the world once
    /// when the page navigated (its context is gone) or lost the walker.
    pub fn run(b: *Browser, t: *Target, expr: []const u8, deadline: i64) Error!Reply {
        var tries: u8 = 0;
        while (true) : (tries += 1) {
            if (b.ensureWorld(t, deadline)) {
                if (b.evaluate(t, expr, true, deadline)) |r| return r else |e| {
                    if (e != error.Cdp or tries > 0) return e;
                }
            } else |e| {
                if (e != error.Cdp or tries > 0) return e;
            }
            t.ctx = 0;
            t.defined = false;
        }
    }

    /// Reads the page's viewport elements under generation `gen`. The page
    /// result is the reply's `result.result.value`.
    pub fn walk(b: *Browser, t: *Target, max: usize, gen: u64, deadline: i64) Error!Reply {
        var eb: [128]u8 = undefined;
        const expr = std.fmt.bufPrint(&eb, "window['__vouy_{s}W']({d},{d})", .{ &b.tok, max, gen }) catch unreachable;
        const r = try b.run(t, expr, deadline);
        t.noteGen(gen);
        return r;
    }

    /// Runs the walker's act function on element `index` of read `gen`.
    /// An element the page no longer holds is `error.Stale`; any other
    /// refusal (covered, hidden, no focus, no such option) is `error.Cdp`
    /// with the reason in `lastError`.
    pub fn act(b: *Browser, t: *Target, gen: u64, index: u32, kind: []const u8, arg: []const u8, deadline: i64) Error!Reply {
        var e: std.ArrayList(u8) = .empty;
        defer e.deinit(b.gpa);
        var nb: [128]u8 = undefined;
        try e.appendSlice(b.gpa, std.fmt.bufPrint(&nb, "window['__vouy_{s}A']({d},{d},", .{ &b.tok, gen, index }) catch unreachable);
        try jsonStr(b.gpa, &e, kind);
        try e.append(b.gpa, ',');
        try jsonStr(b.gpa, &e, arg);
        try e.append(b.gpa, ')');
        // The world must still be the one that holds the elements.
        if (t.ctx == 0) return error.Stale;
        var r = b.evaluate(t, e.items, true, deadline) catch |err| {
            if (err == error.Cdp) {
                t.ctx = 0;
                t.defined = false;
                return error.Stale;
            }
            return err;
        };
        const why = fieldStr(field(field(r.result(), "result"), "value"), "err");
        if (why.len > 0) {
            defer r.deinit();
            if (std.mem.eql(u8, why, "stale")) return error.Stale;
            const n = @min(why.len, b.err_buf.len);
            @memcpy(b.err_buf[0..n], why[0..n]);
            b.err_len = @intCast(n);
            return error.Cdp;
        }
        return r;
    }

    /// A trusted left (or right) click at CSS pixel (x, y) of the page. The
    /// move, press and release are sent together and the last reply is
    /// awaited: Chrome handles a session's commands in order, and waiting
    /// for each would cost a frame per event.
    pub fn click(b: *Browser, t: *Target, x: f64, y: f64, button: []const u8, deadline: i64) Error!void {
        var p: [200]u8 = undefined;
        const types = [_][]const u8{ "mouseMoved", "mousePressed", "mouseReleased" };
        var id: u32 = 0;
        const fx = Tenths.of(x);
        const fy = Tenths.of(y);
        for (types, 0..) |ty, i| {
            const s = if (i == 0)
                std.fmt.bufPrint(&p, "{{\"type\":\"{s}\",\"x\":{f},\"y\":{f}}}", .{ ty, fx, fy }) catch unreachable
            else
                std.fmt.bufPrint(&p, "{{\"type\":\"{s}\",\"x\":{f},\"y\":{f},\"button\":\"{s}\",\"buttons\":{d},\"clickCount\":1}}", .{ ty, fx, fy, button, @as(u8, if (i == 1) (if (std.mem.eql(u8, button, "right")) 2 else 1) else 0) }) catch unreachable;
            id = try b.post("Input.dispatchMouseEvent", s, t, deadline);
        }
        var r = try b.wait(id, deadline);
        r.deinit();
    }

    /// Wheel input at CSS pixel (x, y); positive `dy` scrolls down.
    pub fn wheel(b: *Browser, t: *Target, x: f64, y: f64, dx: f64, dy: f64, deadline: i64) Error!void {
        var p: [200]u8 = undefined;
        const s = std.fmt.bufPrint(&p, "{{\"type\":\"mouseWheel\",\"x\":{f},\"y\":{f},\"deltaX\":{f},\"deltaY\":{f}}}", .{ Tenths.of(x), Tenths.of(y), Tenths.of(dx), Tenths.of(dy) }) catch unreachable;
        var r = try b.call("Input.dispatchMouseEvent", s, t, deadline);
        r.deinit();
    }

    /// Inserts text at the caret, replacing the selection.
    pub fn insertText(b: *Browser, t: *Target, text: []const u8, deadline: i64) Error!void {
        var p: std.ArrayList(u8) = .empty;
        defer p.deinit(b.gpa);
        try p.appendSlice(b.gpa, "{\"text\":");
        try jsonStr(b.gpa, &p, text);
        try p.append(b.gpa, '}');
        var r = try b.call("Input.insertText", p.items, t, deadline);
        r.deinit();
    }

    /// Presses and releases one key with modifiers (CDP bits: alt 1,
    /// ctrl 2, meta 4, shift 8).
    pub fn key(b: *Browser, t: *Target, name: []const u8, mods: u8, deadline: i64) Error!void {
        const k = keyInfo(name) orelse return error.Cdp;
        const plain = mods & 0b0111 == 0;
        var p: std.ArrayList(u8) = .empty;
        defer p.deinit(b.gpa);
        var id: u32 = 0;
        for ([_]bool{ true, false }) |down| {
            p.clearRetainingCapacity();
            const typed = down and plain and k.text.len > 0;
            try p.appendSlice(b.gpa, if (!down) "{\"type\":\"keyUp\"" else if (typed) "{\"type\":\"keyDown\"" else "{\"type\":\"rawKeyDown\"");
            try p.appendSlice(b.gpa, ",\"key\":");
            const shown = if (plain and mods & 8 != 0 and k.text.len == 1) &[_]u8{std.ascii.toUpper(k.text[0])} else k.key;
            try jsonStr(b.gpa, &p, shown);
            try p.appendSlice(b.gpa, ",\"code\":");
            try jsonStr(b.gpa, &p, k.code);
            var nb: [64]u8 = undefined;
            try p.appendSlice(b.gpa, std.fmt.bufPrint(&nb, ",\"windowsVirtualKeyCode\":{d},\"modifiers\":{d}", .{ k.vk, mods }) catch unreachable);
            if (typed) {
                try p.appendSlice(b.gpa, ",\"text\":");
                try jsonStr(b.gpa, &p, if (mods & 8 != 0 and k.text.len == 1) &[_]u8{std.ascii.toUpper(k.text[0])} else k.text);
            }
            try p.append(b.gpa, '}');
            id = try b.post("Input.dispatchKeyEvent", p.items, t, deadline);
        }
        var r = try b.wait(id, deadline);
        r.deinit();
    }
};

/// A number printed with one decimal through integer formatting, so the
/// float formatter is not linked.
pub const Tenths = struct {
    v: i64,

    pub fn of(x: f64) Tenths {
        if (!std.math.isFinite(x)) return .{ .v = 0 };
        return .{ .v = @intFromFloat(std.math.clamp(@round(x * 10), -1e12, 1e12)) };
    }

    pub fn format(t: Tenths, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const a = @abs(t.v);
        if (t.v < 0) try w.writeByte('-');
        try w.print("{d}.{d}", .{ a / 10, a % 10 });
    }
};

pub const KeyInfo = struct { key: []const u8, code: []const u8, vk: u16, text: []const u8 = "" };

/// CDP key fields for an engine key name ("enter", "a", "f5").
pub fn keyInfo(name: []const u8) ?KeyInfo {
    const named = [_]struct { []const u8, KeyInfo }{
        .{ "enter", .{ .key = "Enter", .code = "Enter", .vk = 13, .text = "\r" } },
        .{ "return", .{ .key = "Enter", .code = "Enter", .vk = 13, .text = "\r" } },
        .{ "tab", .{ .key = "Tab", .code = "Tab", .vk = 9 } },
        .{ "escape", .{ .key = "Escape", .code = "Escape", .vk = 27 } },
        .{ "esc", .{ .key = "Escape", .code = "Escape", .vk = 27 } },
        .{ "backspace", .{ .key = "Backspace", .code = "Backspace", .vk = 8 } },
        .{ "delete", .{ .key = "Delete", .code = "Delete", .vk = 46 } },
        .{ "space", .{ .key = " ", .code = "Space", .vk = 32, .text = " " } },
        .{ "up", .{ .key = "ArrowUp", .code = "ArrowUp", .vk = 38 } },
        .{ "down", .{ .key = "ArrowDown", .code = "ArrowDown", .vk = 40 } },
        .{ "left", .{ .key = "ArrowLeft", .code = "ArrowLeft", .vk = 37 } },
        .{ "right", .{ .key = "ArrowRight", .code = "ArrowRight", .vk = 39 } },
        .{ "home", .{ .key = "Home", .code = "Home", .vk = 36 } },
        .{ "end", .{ .key = "End", .code = "End", .vk = 35 } },
        .{ "pageup", .{ .key = "PageUp", .code = "PageUp", .vk = 33 } },
        .{ "pagedown", .{ .key = "PageDown", .code = "PageDown", .vk = 34 } },
    };
    for (named) |e| if (std.ascii.eqlIgnoreCase(e[0], name)) return e[1];
    if (name.len >= 2 and name.len <= 3 and (name[0] == 'f' or name[0] == 'F')) {
        const n = std.fmt.parseInt(u8, name[1..], 10) catch return null;
        if (n < 1 or n > 12) return null;
        const codes = [_][]const u8{ "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12" };
        return .{ .key = codes[n - 1], .code = codes[n - 1], .vk = 111 + @as(u16, n) };
    }
    if (name.len == 1) {
        const c = name[0];
        const S = struct {
            const letters = blk: {
                var a: [26][4]u8 = undefined;
                for (&a, 0..) |*x, i| x.* = .{ 'K', 'e', 'y', 'A' + i };
                break :blk a;
            };
            const digits = blk: {
                var a: [10][6]u8 = undefined;
                for (&a, 0..) |*x, i| x.* = .{ 'D', 'i', 'g', 'i', 't', '0' + i };
                break :blk a;
            };
            const chars = blk: {
                var a: [128]u8 = undefined;
                for (&a, 0..) |*x, i| x.* = i;
                break :blk a;
            };
        };
        if (c >= 128) return null;
        const t = S.chars[c..][0..1];
        if (std.ascii.isAlphabetic(c)) {
            const l = std.ascii.toLower(c);
            return .{ .key = S.chars[l..][0..1], .code = &S.letters[l - 'a'], .vk = std.ascii.toUpper(c), .text = S.chars[l..][0..1] };
        }
        if (std.ascii.isDigit(c)) return .{ .key = t, .code = &S.digits[c - '0'], .vk = c, .text = t };
        if (std.ascii.isPrint(c)) return .{ .key = t, .code = "", .vk = 0, .text = t };
    }
    return null;
}

fn newToken() [32]u8 {
    var raw: [16]u8 = undefined;
    sock.randomBytes(&raw);
    return std.fmt.bytesToHex(raw, .lower);
}

/// True when a `SystemInfo.getProcessInfo` result lists exactly one
/// browser process and it is `pid`.
pub fn browserIs(result: ?Value, pid: i64) bool {
    if (pid <= 0) return false;
    const list = field(result, "processInfo") orelse return false;
    if (list != .array) return false;
    var browsers: usize = 0;
    var ok = false;
    for (list.array.items) |p| {
        if (!std.mem.eql(u8, fieldStr(p, "type"), "browser")) continue;
        browsers += 1;
        const id = fieldNum(p, "id") orelse return false;
        ok = id == @as(f64, @floatFromInt(pid));
    }
    return browsers == 1 and ok;
}

/// Rewrites each `\uD800`-`\uDFFF` escape in JSON text that is not half
/// of a pair to `\ufffd`, in place. Escaped backslashes are skipped, so
/// `\\ud800` (a backslash, then text) is left alone.
pub fn fixSurrogates(text: []u8) void {
    var i: usize = 0;
    while (i + 1 < text.len) {
        if (text[i] != '\\') {
            i += 1;
            continue;
        }
        if (text[i + 1] != 'u' or i + 6 > text.len) {
            i += 2;
            continue;
        }
        const u = std.fmt.parseInt(u16, text[i + 2 .. i + 6], 16) catch {
            i += 2;
            continue;
        };
        if (u >= 0xd800 and u <= 0xdbff and i + 12 <= text.len and text[i + 6] == '\\' and text[i + 7] == 'u') {
            const lo = std.fmt.parseInt(u16, text[i + 8 .. i + 12], 16) catch 0;
            if (lo >= 0xdc00 and lo <= 0xdfff) {
                i += 12;
                continue;
            }
        }
        if (u >= 0xd800 and u <= 0xdfff) @memcpy(text[i + 2 .. i + 6], "fffd");
        i += 6;
    }
}

/// Connects to a DevTools endpoint and accepts it only if the browser there
/// is process `pid`.
pub fn connect(gpa: std.mem.Allocator, ep: discover.Endpoint, pid: i64, deadline: i64) Error!*Browser {
    var e = ep;
    // Nothing is sent to a port the window's browser does not hold: a
    // stale DevToolsActivePort file, or a port another local account took
    // first, would otherwise get the request.
    if (!owner.listenerOwnedBy(e.port, pid)) return error.Provenance;
    if (e.path_len == 0) {
        var buf: [4096]u8 = undefined;
        const body = try ws.httpGet(e.port, "/json/version", &buf, deadline);
        if (!discover.pathFromVersion(body, &e)) return error.BadReply;
    }
    var client = try ws.connect(gpa, e.port, e.path(), deadline);
    const b = gpa.create(Browser) catch {
        client.deinit();
        return error.OutOfMemory;
    };
    // From here the browser owns the client (its buffers may grow).
    b.* = .{ .gpa = gpa, .client = client, .pid = pid, .tok = newToken() };
    b.verify(pid, deadline) catch |err| {
        b.close();
        return err;
    };
    return b;
}

/// Launches a Chromium browser with `--remote-debugging-pipe` and a profile
/// of its own (POSIX). No TCP port is opened, so no other local user can
/// drive it. `args` are extra switches (for example `--headless=new`), then
/// the URL.
pub fn launchPipe(gpa: std.mem.Allocator, exe: []const u8, user_data_dir: []const u8, args: []const []const u8, deadline: i64) Error!*Browser {
    if (builtin.os.tag == .windows) return error.Unsupported;
    var cmd: [2]std.c.fd_t = undefined; // we write cmd[1]; the browser reads fd 3
    var rep: [2]std.c.fd_t = undefined; // the browser writes fd 4; we read rep[0]
    if (std.c.pipe(&cmd) != 0) return error.Io;
    if (std.c.pipe(&rep) != 0) {
        _ = std.c.close(cmd[0]);
        _ = std.c.close(cmd[1]);
        return error.Io;
    }
    const c_alloc = std.heap.c_allocator;
    var argv: [24:null]?[*:0]const u8 = @splat(null);
    var made: usize = 0;
    defer for (argv[0..made]) |p| c_alloc.free(std.mem.span(p.?));
    var udd: [1100]u8 = undefined;
    const fixed = [_][]const u8{
        exe,
        std.fmt.bufPrint(&udd, "--user-data-dir={s}", .{user_data_dir}) catch return error.Io,
        "--remote-debugging-pipe",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-background-networking",
        "--disable-sync",
    };
    for (fixed ++ [_][]const u8{}) |a| {
        argv[made] = (c_alloc.dupeSentinel(u8, a, 0) catch return error.OutOfMemory).ptr;
        made += 1;
    }
    for (args) |a| {
        if (made + 1 >= argv.len) break;
        argv[made] = (c_alloc.dupeSentinel(u8, a, 0) catch return error.OutOfMemory).ptr;
        made += 1;
    }
    const pid = std.c.fork();
    if (pid < 0) return error.Io;
    if (pid == 0) {
        // Move the pipe ends out of the way, then onto fds 3 and 4.
        const r = std.c.fcntl(cmd[0], std.c.F.DUPFD, @as(c_int, 10));
        const w = std.c.fcntl(rep[1], std.c.F.DUPFD, @as(c_int, 10));
        _ = std.c.dup2(r, 3);
        _ = std.c.dup2(w, 4);
        const null_fd = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
        if (null_fd >= 0) for (0..3) |fd| {
            _ = std.c.dup2(null_fd, @intCast(fd));
        };
        var fd: c_int = 5;
        while (fd < 1024) : (fd += 1) _ = std.c.close(fd);
        _ = std.c.execve(argv[0].?, &argv, std.c.environ);
        std.c._exit(127);
    }
    _ = std.c.close(cmd[0]);
    _ = std.c.close(rep[1]);
    _ = std.c.fcntl(cmd[1], std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
    _ = std.c.fcntl(rep[0], std.c.F.SETFD, @as(c_int, std.c.FD_CLOEXEC));
    // Reads and writes wait with poll up to their deadline; a blocking
    // write to a browser that stopped reading would not.
    sock.setNonblock(cmd[1]);
    sock.setNonblock(rep[0]);
    const b = gpa.create(Browser) catch {
        _ = std.c.kill(pid, .TERM);
        return error.OutOfMemory;
    };
    b.* = .{ .gpa = gpa, .client = ws.pipeClient(gpa, rep[0], cmd[1]), .pid = pid, .child = pid, .tok = newToken() };
    b.verify(pid, deadline) catch |err| {
        b.close();
        return err;
    };
    return b;
}

test "tenths" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("12.3 -0.5 0.0", try std.fmt.bufPrint(&b, "{f} {f} {f}", .{ Tenths.of(12.34), Tenths.of(-0.5), Tenths.of(std.math.nan(f64)) }));
}

test "key info" {
    const a = keyInfo("a").?;
    try std.testing.expectEqualStrings("KeyA", a.code);
    try std.testing.expectEqual(@as(u16, 'A'), a.vk);
    try std.testing.expectEqualStrings("Enter", keyInfo("Enter").?.key);
    try std.testing.expectEqual(@as(u16, 116), keyInfo("f5").?.vk);
    try std.testing.expectEqualStrings("Digit7", keyInfo("7").?.code);
    try std.testing.expect(keyInfo("hyper") == null);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try jsonStr(std.testing.allocator, &out, "a\"b\\c\n\x01");
    try std.testing.expectEqualStrings("\"a\\\"b\\\\c\\n\\u0001\"", out.items);
}

// ---- tests over a socket pair standing in for the browser's pipes ----

const Peer = struct {
    fds: [2]std.c.fd_t,

    fn init() !Peer {
        var fds: [2]std.c.fd_t = undefined;
        if (std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, &fds) != 0) return error.SkipZigTest;
        sock.setNonblock(fds[0]);
        sock.setNonblock(fds[1]);
        return .{ .fds = fds };
    }

    fn browser(p: Peer, gpa: std.mem.Allocator) !*Browser {
        const b = try gpa.create(Browser);
        b.* = .{ .gpa = gpa, .client = ws.pipeClient(gpa, p.fds[0], p.fds[0]), .pid = 1, .tok = newToken() };
        return b;
    }

    /// Queues replies the browser side "sends", NUL-framed.
    fn say(p: Peer, msgs: []const []const u8) void {
        for (msgs) |m| {
            _ = std.c.write(p.fds[1], m.ptr, m.len);
            _ = std.c.write(p.fds[1], "\x00", 1);
        }
    }

    /// Everything the client sent so far.
    fn heard(p: Peer, buf: []u8) []const u8 {
        var n: usize = 0;
        while (n < buf.len) {
            const r = std.c.read(p.fds[1], buf[n..].ptr, buf.len - n);
            if (r <= 0) break;
            n += @intCast(r);
        }
        return buf[0..n];
    }

    fn deinit(p: Peer) void {
        _ = std.c.close(p.fds[1]);
    }
};

test "provenance: exactly one browser process, and it is the window's" {
    const gpa = std.testing.allocator;
    const cases = [_]struct { []const u8, bool }{
        .{ "{\"processInfo\":[{\"type\":\"browser\",\"id\":42},{\"type\":\"renderer\",\"id\":43}]}", true },
        .{ "{\"processInfo\":[{\"type\":\"browser\",\"id\":41}]}", false },
        // A second browser entry (a proxy reporting two) is refused.
        .{ "{\"processInfo\":[{\"type\":\"browser\",\"id\":42},{\"type\":\"browser\",\"id\":7}]}", false },
        .{ "{\"processInfo\":[{\"type\":\"browser\",\"id\":7},{\"type\":\"browser\",\"id\":42}]}", false },
        .{ "{\"processInfo\":[{\"type\":\"browser\"}]}", false },
        .{ "{\"processInfo\":[]}", false },
        .{ "{}", false },
    };
    for (cases) |c| {
        const parsed = try std.json.parseFromSlice(Value, gpa, c[0], .{ .parse_numbers = false });
        defer parsed.deinit();
        try std.testing.expectEqual(c[1], browserIs(parsed.value, 42));
    }
}

test "lone surrogate escapes become U+FFFD; pairs and escaped backslashes stay" {
    var text = "{\"a\":\"x\\ud800y\\ud83d\\ude00z\\udc00\\\\ud800\\ud83d\"}".*;
    fixSurrogates(&text);
    try std.testing.expectEqualStrings("{\"a\":\"x\\ufffdy\\ud83d\\ude00z\\ufffd\\\\ud800\\ufffd\"}", &text);
    const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, &text, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("x\u{fffd}y\u{1f600}z\u{fffd}\\ud800\u{fffd}", parsed.value.object.get("a").?.string);
}

test "page ranking: longest matching title first, unmatched pages only when nothing matches" {
    const gpa = std.testing.allocator;
    const json =
        \\[{"type":"page","targetId":"A","title":"Foo"},{"type":"iframe","targetId":"F","title":"Foo Bar"},
        \\{"type":"page","targetId":"B","title":"Other"},{"type":"page","targetId":"C","title":"Foo Bar"},
        \\{"type":"page","targetId":"D","title":""}]
    ;
    const parsed = try std.json.parseFromSlice(Value, gpa, json, .{});
    defer parsed.deinit();
    var out: [8]Candidate = undefined;
    const n = rankPages(parsed.value.array.items, "Foo Bar - Chromium", &out);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("C", out[0].id);
    try std.testing.expectEqualStrings("A", out[1].id);
    const m = rankPages(parsed.value.array.items, "Something else", &out);
    try std.testing.expectEqual(@as(usize, 4), m);
    try std.testing.expectEqualStrings("A", out[0].id);
    try std.testing.expectEqualStrings("D", out[3].id);
    var two: [2]Candidate = undefined;
    try std.testing.expectEqual(@as(usize, 2), rankPages(parsed.value.array.items, "Foo Bar - Chromium", &two));
    try std.testing.expectEqualStrings("C", two[0].id);
}

test "pickTarget: a hidden page is passed over, visibility is read in the isolated world, none visible is NoTarget" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const p = try Peer.init();
    defer p.deinit();
    const b = try p.browser(gpa);
    defer b.close();
    const targets = "{\"id\":1,\"result\":{\"targetInfos\":[{\"type\":\"page\",\"targetId\":\"T1\",\"title\":\"Mail\"},{\"type\":\"page\",\"targetId\":\"T2\",\"title\":\"Mail - Inbox\"}]}}";
    p.say(&.{
        targets,
        "{\"id\":2,\"result\":{\"sessionId\":\"S2\"}}",
        "{\"id\":3,\"result\":{\"executionContextId\":5}}",
        "{\"id\":4,\"result\":{\"result\":{\"type\":\"number\",\"value\":1}}}",
        "{\"id\":5,\"result\":{\"result\":{\"type\":\"string\",\"value\":\"hidden\"}}}",
        "{\"id\":6,\"result\":{\"sessionId\":\"S1\"}}",
        "{\"id\":7,\"result\":{\"executionContextId\":6}}",
        "{\"id\":8,\"result\":{\"result\":{\"type\":\"number\",\"value\":1}}}",
        "{\"id\":9,\"result\":{\"result\":{\"type\":\"string\",\"value\":\"visible\"}}}",
    });
    const dl = sock.nowMs() + 2000;
    const t = try b.pickTarget("Mail - Inbox - Chromium", dl);
    try std.testing.expectEqualStrings("T1", t.id());
    var buf: [64 * 1024]u8 = undefined;
    const sent = p.heard(&buf);
    // The longer title was tried first; both reads ran in the isolated world.
    try std.testing.expect(std.mem.indexOf(u8, sent, "{\"targetId\":\"T2\"").? < std.mem.indexOf(u8, sent, "{\"targetId\":\"T1\"").?);
    try std.testing.expect(std.mem.indexOf(u8, sent, "\"expression\":\"document.visibilityState\",\"contextId\":5") != null);
    try std.testing.expect(std.mem.indexOf(u8, sent, "\"expression\":\"document.visibilityState\",\"contextId\":6") != null);
    // The walker's names carry this connection's token.
    try std.testing.expect(std.mem.indexOf(u8, sent, "(\\\"__vouy_") != null);
    try std.testing.expect(std.mem.indexOf(u8, sent, &b.tok) != null);
    try std.testing.expect(std.mem.indexOf(u8, sent, "__vouyWalk") == null);

    // Both pages hidden (their worlds already exist): no target.
    p.say(&.{
        "{\"id\":10,\"result\":{\"targetInfos\":[{\"type\":\"page\",\"targetId\":\"T1\",\"title\":\"Mail\"},{\"type\":\"page\",\"targetId\":\"T2\",\"title\":\"Mail - Inbox\"}]}}",
        "{\"id\":11,\"result\":{\"result\":{\"type\":\"string\",\"value\":\"hidden\"}}}",
        "{\"id\":12,\"result\":{\"result\":{\"type\":\"string\",\"value\":\"hidden\"}}}",
    });
    try std.testing.expectError(error.NoTarget, b.pickTarget("Mail - Inbox - Chromium", dl));
}

test "attach: the oldest session is detached when all eight slots are full" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const p = try Peer.init();
    defer p.deinit();
    const b = try p.browser(gpa);
    defer b.close();
    for (0..8) |i| {
        const t = &b.targets[i];
        t.* = .{};
        var nb: [8]u8 = undefined;
        _ = copyInto(&t.id_buf, &t.id_len, std.fmt.bufPrint(&nb, "T{d}", .{i}) catch unreachable);
        _ = copyInto(&t.session_buf, &t.session_len, std.fmt.bufPrint(&nb, "S{d}", .{i}) catch unreachable);
    }
    b.n_targets = 8;
    p.say(&.{"{\"id\":1,\"result\":{\"sessionId\":\"S8\"}}"});
    const t = try b.attach("T8", sock.nowMs() + 2000);
    try std.testing.expectEqualStrings("S8", t.session());
    try std.testing.expectEqual(@as(u8, 8), b.n_targets);
    try std.testing.expectEqualStrings("T1", b.targets[0].id());
    try std.testing.expect(b.findTarget("T0") == null);
    var buf: [4096]u8 = undefined;
    const sent = p.heard(&buf);
    try std.testing.expect(std.mem.indexOf(u8, sent, "{\"id\":2,\"method\":\"Target.detachFromTarget\",\"params\":{\"sessionId\":\"S0\"}}") != null);
}

test "act: only a stale element is Stale; other refusals keep their reason" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const p = try Peer.init();
    defer p.deinit();
    const b = try p.browser(gpa);
    defer b.close();
    const t = &b.targets[0];
    t.* = .{ .ctx = 3, .defined = true };
    _ = copyInto(&t.id_buf, &t.id_len, "T");
    _ = copyInto(&t.session_buf, &t.session_len, "S");
    b.n_targets = 1;
    p.say(&.{
        "{\"id\":1,\"result\":{\"result\":{\"type\":\"object\",\"value\":{\"err\":\"covered\"}}}}",
        "{\"id\":2,\"result\":{\"result\":{\"type\":\"object\",\"value\":{\"err\":\"stale\"}}}}",
        "{\"id\":3,\"result\":{\"result\":{\"type\":\"object\",\"value\":{\"x\":10,\"y\":20}}}}",
    });
    const dl = sock.nowMs() + 2000;
    try std.testing.expectError(error.Cdp, b.act(t, 1, 0, "point", "", dl));
    try std.testing.expectEqualStrings("covered", b.lastError());
    try std.testing.expectError(error.Stale, b.act(t, 1, 0, "point", "", dl));
    var r = try b.act(t, 1, 0, "point", "", dl);
    r.deinit();
    var buf: [4096]u8 = undefined;
    const sent = p.heard(&buf);
    try std.testing.expect(std.mem.indexOf(u8, sent, "window['__vouy_") != null);
}
