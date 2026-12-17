//! Validates an action batch from a model before any step runs, so a bad
//! plan fails whole instead of half-way: at most 32 steps, known ops and
//! actions only, required fields present, element ids present in the current
//! snapshot, coordinates on screen (or fractions in 0..1), and no identical
//! step more than 3 times. Also holds the request-field helpers `api.zig`
//! shares with it.

const std = @import("std");
const dom = @import("dom.zig");
const backend = @import("backend.zig");
const phrase = @import("phrase.zig");

const Value = std.json.Value;
const Object = std.json.ObjectMap;

pub const max_steps = 32;
pub const max_repeat = 3;
/// Ops a batch may contain. `config` and nested `batch` are not allowed, so a
/// model cannot turn off confirmations from inside a plan.
pub const batch_ops = [_][]const u8{ "act", "input", "do", "find", "snapshot", "classify", "probe", "settle" };

pub const InputKind = enum { click, move, drag, scroll, key, text };

/// Parses an element id: `"e5"`, `"E5"`, `"5"` or `5`.
pub fn parseId(v: Value) ?u32 {
    switch (v) {
        .integer => |i| return if (i > 0 and i <= std.math.maxInt(u32)) @intCast(i) else null,
        .number_string => |s| return std.fmt.parseInt(u32, s, 10) catch null,
        .string => |s| {
            const digits = if (s.len > 1 and (s[0] == 'e' or s[0] == 'E')) s[1..] else s;
            const id = std.fmt.parseInt(u32, digits, 10) catch return null;
            return if (id > 0) id else null;
        },
        else => return null,
    }
}

pub fn parseAction(s: []const u8) ?backend.Action {
    return std.meta.stringToEnum(backend.Action, s);
}

pub fn getStr(o: *const Object, name: []const u8) ?[]const u8 {
    const v = o.get(name) orelse return null;
    return if (v == .string) v.string else null;
}

/// A non-empty string field.
pub fn hasText(o: *const Object, name: []const u8) bool {
    const s = getStr(o, name) orelse return false;
    return s.len > 0;
}

pub fn getBool(o: *const Object, name: []const u8) bool {
    const v = o.get(name) orelse return false;
    return v == .bool and v.bool;
}

/// A finite number within ±1e6, or null when missing or not a number.
pub fn getNum(o: *const Object, name: []const u8) ?f64 {
    const v = o.get(name) orelse return null;
    const f: f64 = switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| parseNumber(s) orelse return null,
        else => return null,
    };
    return if (std.math.isFinite(f) and @abs(f) <= 1e6) f else null;
}

/// Parses a JSON number. `api.zig` reads requests with `parse_numbers =
/// false` and uses this instead of std's float parser, whose tables would add
/// about 25 KB to the library. Exact for integers and short decimals, which is
/// all that coordinates and counts need.
pub fn parseNumber(s: []const u8) ?f64 {
    var i: usize = 0;
    const neg = s.len > 0 and s[0] == '-';
    if (neg) i += 1;
    var mant: u64 = 0;
    var sig: u32 = 0;
    var exp: i32 = 0;
    var digits: usize = 0;
    var frac = false;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if (ch == '.' and !frac) {
            frac = true;
            continue;
        }
        if (ch < '0' or ch > '9') break;
        digits += 1;
        if (sig < 18) {
            mant = mant * 10 + (ch - '0');
            if (mant != 0) sig += 1;
            if (frac) exp -= 1;
        } else if (!frac) exp += 1;
    }
    if (digits == 0) return null;
    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        const e_neg = i < s.len and s[i] == '-';
        if (i < s.len and (s[i] == '-' or s[i] == '+')) i += 1;
        if (i == s.len or s.len - i > 4) return null;
        const e = std.fmt.parseInt(i32, s[i..], 10) catch return null;
        exp += if (e_neg) -e else e;
        i = s.len;
    }
    if (i != s.len) return null;
    var f: f64 = @floatFromInt(mant);
    while (exp > 0 and f < 1e300) : (exp -= 1) f *= 10;
    while (exp < 0 and f != 0) : (exp += 1) f /= 10;
    return if (neg) -f else f;
}

/// Both coordinates in 0..1 are fractions of the screen.
pub fn isFraction(x: f64, y: f64) bool {
    return x >= 0 and x <= 1 and y >= 0 and y <= 1;
}

/// Checks a point against the screen. Null when fine, else the problem.
pub fn checkPoint(x: f64, y: f64, screen: dom.Rect) ?[]const u8 {
    if (isFraction(x, y) or screen.isEmpty()) return null;
    const sx: f64 = @floatFromInt(screen.x);
    const sy: f64 = @floatFromInt(screen.y);
    if (x < sx or y < sy or x >= sx + @as(f64, @floatFromInt(screen.w)) or y >= sy + @as(f64, @floatFromInt(screen.h)))
        return "is off screen";
    return null;
}

/// "point 5000,10 is off screen", printed without float formatting (which
/// would add its tables to the library).
pub fn offScreen(arena: std.mem.Allocator, x: f64, y: f64, why: []const u8) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(arena, "point {d},{d} {s}", .{ @as(i64, @intFromFloat(x)), @as(i64, @intFromFloat(y)), why });
}

/// Returns null when `steps` is a valid batch, else a message naming the
/// first bad step. `snap` is the current snapshot, if any.
pub fn validate(arena: std.mem.Allocator, steps: ?Value, snap: ?*const dom.Snapshot) error{OutOfMemory}!?[]const u8 {
    const list = steps orelse return "steps is required";
    if (list != .array) return "steps must be an array";
    const items = list.array.items;
    if (items.len == 0) return "steps is empty";
    if (items.len > max_steps) return try std.fmt.allocPrint(arena, "a batch has at most {d} steps, got {d}", .{ max_steps, items.len });
    var seen: std.AutoHashMapUnmanaged(u64, u8) = .empty;
    for (items, 1..) |step, n| {
        if (try checkStep(arena, step, snap)) |why| return try std.fmt.allocPrint(arena, "step {d}: {s}", .{ n, why });
        // A plain wait between distinct actions repeats by design.
        if (std.mem.eql(u8, getStr(&step.object, "op").?, "settle")) continue;
        const gop = try seen.getOrPut(arena, stepHash(step));
        gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
        if (gop.value_ptr.* > max_repeat)
            return try std.fmt.allocPrint(arena, "step {d} repeats an identical step more than {d} times", .{ n, max_repeat });
    }
    return null;
}

fn checkStep(arena: std.mem.Allocator, step: Value, snap: ?*const dom.Snapshot) error{OutOfMemory}!?[]const u8 {
    if (step != .object) return "must be an object";
    const o = &step.object;
    const op = getStr(o, "op") orelse return "needs an op";
    for (batch_ops) |k| {
        if (std.mem.eql(u8, k, op)) break;
    } else return try std.fmt.allocPrint(arena, "op \"{s}\" is not allowed in a batch", .{dom.truncateUtf8(op, 32)});

    // Fields any step may carry are checked here too, so a bad one fails
    // the whole batch before an earlier step acts.
    const eql = std.mem.eql;
    if (eql(u8, op, "act") or eql(u8, op, "input") or eql(u8, op, "do")) {
        if (checkSettle(o)) |why| return why;
        if (checkMode(o)) |why| return why;
    }
    if (eql(u8, op, "do") or eql(u8, op, "find") or eql(u8, op, "snapshot")) {
        if (checkOcr(o)) |why| return why;
    }
    if (eql(u8, op, "settle")) {
        if (checkTiming(o)) |why| return why;
    }

    if (std.mem.eql(u8, op, "act")) {
        const id = parseId(o.get("id") orelse return "act needs an id") orelse return "id must look like \"e5\"";
        const s = snap orelse return "no snapshot yet; take one before acting on ids";
        if (s.byId(id) == null) return try std.fmt.allocPrint(arena, "no element e{d} in the current snapshot", .{id});
        const action = parseAction(getStr(o, "action") orelse return "act needs an action") orelse return "unknown action";
        if (action == .set_value and getStr(o, "value") == null) return "set_value needs a string value";
    } else if (std.mem.eql(u8, op, "input")) {
        const kind = std.meta.stringToEnum(InputKind, getStr(o, "kind") orelse return "input needs a kind") orelse return "unknown input kind";
        const screen = if (snap) |s| s.screen else dom.Rect{};
        switch (kind) {
            .click, .move, .drag => {
                const x = getNum(o, "x") orelse return "needs numeric x and y";
                const y = getNum(o, "y") orelse return "needs numeric x and y";
                if (checkPoint(x, y, screen)) |why| return try offScreen(arena, x, y, why);
                if (kind == .drag) {
                    const tx = getNum(o, "to_x") orelse return "drag needs numeric to_x and to_y";
                    const ty = getNum(o, "to_y") orelse return "drag needs numeric to_x and to_y";
                    if (checkPoint(tx, ty, screen)) |why| return try offScreen(arena, tx, ty, why);
                }
            },
            .scroll => {
                if (o.get("x") != null or o.get("y") != null) {
                    const x = getNum(o, "x") orelse return "needs numeric x and y";
                    const y = getNum(o, "y") orelse return "needs numeric x and y";
                    if (checkPoint(x, y, screen)) |why| return try offScreen(arena, x, y, why);
                }
                if (o.get("dx") != null and getNum(o, "dx") == null) return "dx must be a number";
                if (o.get("dy") != null and getNum(o, "dy") == null) return "dy must be a number";
            },
            .key => _ = phrase.parseCombo(getStr(o, "combo") orelse return "key needs a combo") orelse return "combo is not a key combination",
            .text => if (getStr(o, "text") == null) return "text needs a string text",
        }
    } else if (std.mem.eql(u8, op, "do")) {
        if (!hasText(o, "text")) return "do needs text";
    } else if (std.mem.eql(u8, op, "find")) {
        if (!hasText(o, "query")) return "find needs a query";
    } else if (std.mem.eql(u8, op, "classify")) {
        if (getStr(o, "text") == null) return "classify needs text";
    }
    return null;
}

/// The settle timing fields, when present, must be numbers.
pub fn checkTiming(o: *const Object) ?[]const u8 {
    inline for (.{ "timeout_ms", "quiet_ms", "idle_ms" }) |name| {
        if (o.get(name) != null and getNum(o, name) == null) return name ++ " must be a number";
    }
    return null;
}

/// `"settle"`: true (timing fields beside it), false, null or an object
/// holding the timing fields.
fn checkSettle(o: *const Object) ?[]const u8 {
    const v = o.get("settle") orelse return null;
    return switch (v) {
        .null => null,
        .bool => |b| if (b) checkTiming(o) else null,
        .object => |*m| checkTiming(m),
        else => "settle must be true, false or an object",
    };
}

/// `"ocr"`: "auto", "on", "off" (or empty, or null).
fn checkOcr(o: *const Object) ?[]const u8 {
    const v = o.get("ocr") orelse return null;
    switch (v) {
        .null => return null,
        .string => |s| if (s.len == 0 or std.meta.stringToEnum(enum { off, auto, on }, s) != null) return null,
        else => {},
    }
    return "ocr must be \"auto\", \"on\" or \"off\"";
}

/// `"ghost"` and `"live"` must be booleans: a mistyped ghost must not turn
/// into real input that moves the user's pointer.
pub fn checkMode(o: *const Object) ?[]const u8 {
    inline for (.{ "ghost", "live" }) |k| if (o.get(k)) |v| {
        if (v != .bool and v != .null) return k ++ " must be true or false";
    };
    if (getBool(o, "ghost") and getBool(o, "live")) return "live and ghost cannot both be set";
    return null;
}

/// Hash of a step's top-level fields. Nested values count by type and size
/// only, so a hostile deeply nested value costs nothing.
fn stepHash(step: Value) u64 {
    var h = std.hash.Wyhash.init(0);
    if (step != .object) return 0;
    var it = step.object.iterator();
    while (it.next()) |e| {
        h.update(e.key_ptr.*);
        h.update(&[_]u8{ 0, @backingInt(std.meta.activeTag(e.value_ptr.*)) });
        switch (e.value_ptr.*) {
            .string, .number_string => |s| h.update(s),
            .integer => |i| h.update(std.mem.asBytes(&i)),
            .float => |f| h.update(std.mem.asBytes(&f)),
            .bool => |b| h.update(&.{@intFromBool(b)}),
            .array => |a| h.update(std.mem.asBytes(&a.items.len)),
            .object => |m| h.update(std.mem.asBytes(&m.count())),
            .null => {},
        }
    }
    return h.final();
}

const testing = std.testing;

fn check(json: []const u8, snap: ?*const dom.Snapshot) !?[]const u8 {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try std.json.parseFromSliceLeaky(Value, a, json, .{});
    const r = try validate(a, v, snap) orelse return null;
    // Copy out of the arena for the caller.
    return try testing.allocator.dupe(u8, r);
}

fn expectError(json: []const u8, snap: ?*const dom.Snapshot, want: []const u8) !void {
    const got = (try check(json, snap)) orelse return error.TestExpectedError;
    defer testing.allocator.free(got);
    testing.expect(std.mem.indexOf(u8, got, want) != null) catch |e| {
        std.debug.print("got \"{s}\", want \"{s}\"\n", .{ got, want });
        return e;
    };
}

test "numbers without the float parser" {
    try testing.expectEqual(@as(?f64, 640), parseNumber("640"));
    try testing.expectEqual(@as(?f64, -5), parseNumber("-5"));
    try testing.expectEqual(@as(?f64, 0.5), parseNumber("0.5"));
    try testing.expectEqual(@as(?f64, 0.25), parseNumber("0.25"));
    try testing.expectEqual(@as(?f64, 1500), parseNumber("1.5e3"));
    try testing.expectEqual(@as(?f64, 0.015), parseNumber("1.5E-2"));
    try testing.expect(parseNumber("1e300").? > 1e6);
    try testing.expect(parseNumber("123456789012345678901234").? > 1e20);
    try testing.expectEqual(@as(?f64, 0), parseNumber("0.000"));
    try testing.expect(parseNumber("") == null);
    try testing.expect(parseNumber("-") == null);
    try testing.expect(parseNumber("1e") == null);
    try testing.expect(parseNumber("1e99999") == null);
    try testing.expect(parseNumber("12a") == null);
}

test "ids and actions" {
    try testing.expectEqual(@as(?u32, 5), parseId(.{ .string = "e5" }));
    try testing.expectEqual(@as(?u32, 5), parseId(.{ .string = "5" }));
    try testing.expectEqual(@as(?u32, 5), parseId(.{ .integer = 5 }));
    try testing.expectEqual(@as(?u32, null), parseId(.{ .string = "e" }));
    try testing.expectEqual(@as(?u32, null), parseId(.{ .string = "e0" }));
    try testing.expectEqual(@as(?u32, null), parseId(.{ .integer = -1 }));
    try testing.expectEqual(@as(?u32, null), parseId(.{ .bool = true }));
    try testing.expectEqual(backend.Action.set_value, parseAction("set_value").?);
    try testing.expect(parseAction("explode") == null);
}

test "batch validation" {
    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    s.screen = .{ .w = 1920, .h = 1080 };
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 10 };
    _ = try b.add(.{ .role = .button, .name = "OK", .actions = .{ .press = true } });
    try s.finish(testing.allocator, null);

    try testing.expect((try check(
        \\[{"op":"act","id":"e1","action":"press"},{"op":"input","kind":"click","x":0.5,"y":0.5},
        \\ {"op":"input","kind":"key","combo":"cmd+s"},{"op":"input","kind":"text","text":"hi"},
        \\ {"op":"input","kind":"drag","x":1,"y":1,"to_x":100,"to_y":100},{"op":"input","kind":"scroll","dy":-3},
        \\ {"op":"do","text":"scroll down"},{"op":"find","query":"ok"},{"op":"snapshot"}]
    , &s)) == null);
    try expectError("{}", &s, "steps must be an array");
    try expectError("[]", &s, "steps is empty");
    try expectError("[1]", &s, "step 1: must be an object");
    try expectError("[{\"id\":1}]", &s, "step 1: needs an op");
    try expectError("[{\"op\":\"config\",\"confirm_destructive\":false}]", &s, "not allowed in a batch");
    try expectError("[{\"op\":\"batch\",\"steps\":[]}]", &s, "not allowed in a batch");
    try expectError("[{\"op\":\"act\",\"id\":\"e9\",\"action\":\"press\"}]", &s, "no element e9");
    try expectError("[{\"op\":\"act\",\"id\":\"e1\"}]", &s, "needs an action");
    try expectError("[{\"op\":\"act\",\"id\":\"e1\",\"action\":\"fly\"}]", &s, "unknown action");
    try expectError("[{\"op\":\"act\",\"id\":\"e1\",\"action\":\"set_value\"}]", &s, "needs a string value");
    try expectError("[{\"op\":\"act\",\"id\":\"e1\",\"action\":\"press\"}]", null, "no snapshot");
    try expectError("[{\"op\":\"input\",\"kind\":\"click\",\"x\":5000,\"y\":10}]", &s, "off screen");
    try expectError("[{\"op\":\"input\",\"kind\":\"click\",\"x\":\"a\",\"y\":10}]", &s, "numeric x");
    try expectError("[{\"op\":\"input\",\"kind\":\"drag\",\"x\":1,\"y\":1}]", &s, "to_x");
    try expectError("[{\"op\":\"input\",\"kind\":\"key\",\"combo\":\"hello\"}]", &s, "not a key combination");
    try expectError("[{\"op\":\"input\",\"kind\":\"warp\"}]", &s, "unknown input kind");
    try expectError("[{\"op\":\"do\"}]", &s, "do needs text");
    const press = "{\"op\":\"act\",\"id\":\"e1\",\"action\":\"press\"}";
    try expectError("[" ++ press ++ "," ++ press ++ "," ++ press ++ "," ++ press ++ "]", &s, "step 4 repeats");
    try testing.expect((try check("[" ++ press ++ "," ++ press ++ "," ++ press ++ "]", &s)) == null);
    // New fields are checked before anything runs.
    try expectError("[" ++ press ++ ",{\"op\":\"act\",\"id\":\"e1\",\"action\":\"press\",\"settle\":\"yes\"}]", &s, "step 2: settle must be true, false or an object");
    try expectError("[{\"op\":\"act\",\"id\":\"e1\",\"action\":\"press\",\"settle\":{\"idle_ms\":\"x\"}}]", &s, "idle_ms must be a number");
    try expectError("[{\"op\":\"input\",\"kind\":\"text\",\"text\":\"a\",\"settle\":true,\"timeout_ms\":[]}]", &s, "timeout_ms must be a number");
    try expectError("[{\"op\":\"do\",\"text\":\"click ok\",\"ocr\":1}]", &s, "ocr must be");
    try expectError("[{\"op\":\"find\",\"query\":\"ok\",\"ocr\":\"maybe\"}]", &s, "ocr must be");
    try expectError("[{\"op\":\"settle\",\"quiet_ms\":\"x\"}]", &s, "quiet_ms must be a number");
    try expectError("[{\"op\":\"input\",\"kind\":\"click\",\"x\":1,\"y\":1,\"ghost\":\"true\"}]", &s, "ghost must be true or false");
    try expectError("[{\"op\":\"act\",\"id\":\"e1\",\"action\":\"press\",\"ghost\":true,\"live\":true}]", &s, "cannot both be set");
    try testing.expect((try check(
        \\[{"op":"act","id":"e1","action":"press","settle":{"idle_ms":30}},{"op":"do","text":"click ok","ocr":"auto","ghost":false},
        \\ {"op":"settle","idle_ms":5},{"op":"snapshot","ocr":"off"},{"op":"input","kind":"key","combo":"tab","settle":true,"quiet_ms":10}]
    , &s)) == null);
    // Settle steps between distinct actions do not count as repeats.
    try testing.expect((try check(
        \\[{"op":"act","id":"e1","action":"press"},{"op":"settle"},{"op":"act","id":"e1","action":"focus"},{"op":"settle"},
        \\ {"op":"input","kind":"key","combo":"tab"},{"op":"settle"},{"op":"do","text":"click ok"},{"op":"settle"}]
    , &s)) == null);
    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(testing.allocator);
    try many.append(testing.allocator, '[');
    for (0..33) |i| {
        if (i > 0) try many.append(testing.allocator, ',');
        try many.print(testing.allocator, "{{\"op\":\"find\",\"query\":\"q{d}\"}}", .{i});
    }
    try many.append(testing.allocator, ']');
    try expectError(many.items, &s, "at most 32 steps");
}
