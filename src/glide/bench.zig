//! Glide replay bench. Replays the task set in `bench_tasks.zig` through the
//! engine's JSON entry point and reports how long each step takes.
//!
//! ```
//! zig build glide-bench -- --backend fake --runs 50
//! scripts/glide-bench.sh --runs 20          # live: Xvfb + AT-SPI + gtk3-widget-factory
//! ```
//!
//! The runner calls `Engine(P).handle`, the function `vouy_glide_call` reaches
//! through `api.handle`, with the platform `P` wrapped in `Traced`. The shim
//! forwards every call and notes when the first action of a request (an
//! element action, synthetic or ghost input, a menu item or an open) has been
//! delivered, and how many window reads the request made.
//!
//! Per step it records:
//! - first action: from the start of `handle` to the return of the first
//!   action call (the OS has taken the action);
//! - total: the whole `handle` call, reply included;
//! - effect (live only): from the start of `handle` to the end of the first
//!   read-back that shows the expected change;
//! - settle: the engine's own settle time when the request asked for it;
//! - tier, via and delivery from the reply, and success by read-back.
//!
//! Cold runs use a new engine (no snapshot); warm runs reuse one. The report
//! gives p50, p95 and max, and marks tier 0 and 1 steps whose first-action
//! p95 is over the 100 ms target. It reports Vouy's numbers only.
//!
//! Nothing here is linked into the app or `libvouy_glide.a`: `abi.zig` does not
//! import this file.

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom.zig");
const backend = @import("backend.zig");
const api = @import("api.zig");
const glide = @import("glide.zig");
const tasks_mod = @import("bench_tasks.zig");
const fake = @import("platform/fake.zig");

const Task = tasks_mod.Task;
const Allocator = std.mem.Allocator;

/// The first-action target for steps Glide handles without a model.
pub const target_ms: f64 = 100;
pub const target_note = "Target: first action within 100 ms for steps handled without a model (tier 0 and 1). " ++
    "This is 5 times the about 500 ms screen-change-to-click figure published for Skydive. " ++
    "These are Vouy's own numbers only; no comparison was run.";

// ---- statistics ----

pub const Summary = struct {
    n: usize = 0,
    p50: f64 = 0,
    p95: f64 = 0,
    max: f64 = 0,
    min: f64 = 0,
};

/// Nearest-rank percentile of sorted values: the smallest value with at
/// least `p` percent of the values at or below it.
pub fn percentile(sorted: []const f64, p: f64) f64 {
    if (sorted.len == 0) return 0;
    const rank = @ceil(p / 100.0 * @as(f64, @floatFromInt(sorted.len)));
    const i: usize = @intFromFloat(@max(rank, 1) - 1);
    return sorted[@min(i, sorted.len - 1)];
}

/// Sorts `values` in place and summarizes them.
pub fn summarize(values: []f64) Summary {
    if (values.len == 0) return .{};
    std.mem.sort(f64, values, {}, std.sort.asc(f64));
    return .{
        .n = values.len,
        .p50 = percentile(values, 50),
        .p95 = percentile(values, 95),
        .max = values[values.len - 1],
        .min = values[0],
    };
}

// ---- the tracing shim ----

/// Timing state of the request being run. Single-threaded, like the engine.
pub const Trace = struct {
    t0: u64 = 0,
    first_dispatch: ?u64 = null,
    first_action: ?u64 = null,
    actions: u32 = 0,
    captures: u32 = 0,
    capture_ns: u64 = 0,

    pub var cur: Trace = .{};
    pub var io: ?std.Io = null;
    /// Forward the backend's user input count (`--no-takeover` turns it off).
    pub var user_inputs: bool = true;

    pub fn now() u64 {
        const i = io orelse return 0;
        const ts = std.Io.Clock.awake.now(i);
        return @intCast(@max(ts.nanoseconds, 0));
    }

    pub fn begin() void {
        cur = .{ .t0 = now() };
    }

    fn dispatch() void {
        if (cur.first_dispatch == null) cur.first_dispatch = now();
    }

    fn delivered() void {
        if (cur.first_action == null) cur.first_action = now();
        cur.actions += 1;
    }
};

/// The platform `P` with every call forwarded and actions timed. Optional
/// hooks are always declared; when `P` lacks one, the shim answers as the
/// engine treats a missing hook (no events, no user input, no ghost input,
/// no overlay, no OCR, no read-back). One difference: a cmd combination
/// tries a menu item first and finds none, which costs one small window read.
/// When the engine learns a new optional hook, add it here too, or the bench
/// runs as if the backend lacked it.
pub fn Traced(comptime P: type) type {
    return struct {
        pub const name = P.name;

        pub fn probe() backend.Probe {
            return P.probe();
        }

        pub fn capture(b: *dom.Builder, opts: backend.CaptureOptions) backend.Error!void {
            const t = Trace.now();
            defer {
                Trace.cur.captures += 1;
                Trace.cur.capture_ns += Trace.now() -| t;
            }
            return P.capture(b, opts);
        }

        pub fn perform(handle: usize, action: backend.Action, value: []const u8) backend.Error!void {
            Trace.dispatch();
            try P.perform(handle, action, value);
            Trace.delivered();
        }

        pub fn input(ev: backend.InputEvent) backend.Error!void {
            Trace.dispatch();
            try P.input(ev);
            Trace.delivered();
        }

        pub fn releaseHandle(handle: usize) void {
            P.releaseHandle(handle);
        }

        pub fn openApp(name_or_path: []const u8) backend.Error!void {
            Trace.dispatch();
            try P.openApp(name_or_path);
            Trace.delivered();
        }

        pub fn openUrl(url: []const u8) backend.Error!void {
            Trace.dispatch();
            try P.openUrl(url);
            Trace.delivered();
        }

        pub fn readValue(handle: usize, buf: []u8) ?[]const u8 {
            if (comptime !@hasDecl(P, "readValue")) return null;
            return P.readValue(handle, buf);
        }

        pub fn watch(pid: i64) void {
            if (comptime @hasDecl(P, "watch")) P.watch(pid);
        }

        pub fn changes() ?u64 {
            if (comptime !@hasDecl(P, "changes")) return null;
            return P.changes();
        }

        pub fn unwatch() void {
            if (comptime @hasDecl(P, "unwatch")) P.unwatch();
        }

        pub fn userInputs() ?u64 {
            if (comptime !@hasDecl(P, "userInputs")) return null;
            if (!Trace.user_inputs) return null;
            return P.userInputs();
        }

        pub fn ghostInput(ev: backend.InputEvent, pid: i64) backend.Error!void {
            if (comptime !@hasDecl(P, "ghostInput")) return error.Unsupported;
            Trace.dispatch();
            try P.ghostInput(ev, pid);
            Trace.delivered();
        }

        pub fn menuShortcutFind(pid: i64, key: backend.Key, mods: backend.Modifiers, title_buf: []u8) backend.Error!?[]const u8 {
            if (comptime !@hasDecl(P, "menuShortcutFind")) return null;
            return P.menuShortcutFind(pid, key, mods, title_buf);
        }

        pub fn menuShortcut(pid: i64, key: backend.Key, mods: backend.Modifiers, title_buf: []u8) backend.Error!?[]const u8 {
            if (comptime !@hasDecl(P, "menuShortcut")) return null;
            Trace.dispatch();
            const t = try P.menuShortcut(pid, key, mods, title_buf);
            if (t != null) Trace.delivered();
            return t;
        }

        pub fn overlay(cmd: backend.Overlay) void {
            if (comptime @hasDecl(P, "overlay")) P.overlay(cmd);
        }

        pub fn overlayPause(on: bool) void {
            if (comptime @hasDecl(P, "overlayPause")) P.overlayPause(on);
        }

        /// Fixed when the shim is made: the fake backend's switch is not
        /// followed (the bench reads no window by name for OCR).
        pub const ocr_reads_window = @hasDecl(P, "ocr_reads_window");

        /// Why ghost input cannot reach an app; "" when P says nothing.
        pub const ghost_input_reason: []const u8 = if (@hasDecl(P, "ghost_input_reason")) P.ghost_input_reason else "";

        pub fn ocrUnavailableReason() ?[]const u8 {
            if (comptime !@hasDecl(P, "ocrUnavailableReason")) return null;
            return P.ocrUnavailableReason();
        }

        pub fn listApps(a: std.mem.Allocator, out: *std.ArrayList(backend.AppWindow)) backend.Error!void {
            if (comptime !@hasDecl(P, "listApps")) return error.Unsupported;
            return P.listApps(a, out);
        }

        pub fn frontPid() ?i64 {
            if (comptime !@hasDecl(P, "frontPid")) return null;
            return P.frontPid();
        }

        pub fn ocr(b: *dom.Builder, window: dom.Rect, pid: i64) backend.Error!void {
            if (comptime !@hasDecl(P, "ocr")) return error.Unsupported;
            return P.ocr(b, window, pid);
        }

        /// The fake backend's virtual clock, else the real one.
        pub fn testClockNs() u64 {
            if (comptime @hasDecl(P, "testClockNs")) return P.testClockNs();
            return Trace.now();
        }

        pub fn testSleepNs(ns: u64) void {
            if (comptime @hasDecl(P, "testSleepNs")) return P.testSleepNs(ns);
            const i = Trace.io orelse return;
            std.Io.sleep(i, .fromNanoseconds(@intCast(ns)), .awake) catch {};
        }
    };
}

// ---- one step ----

/// What one timed request did.
pub const Run = struct {
    cold: bool,
    /// From the request to the call of the first action (the engine's own
    /// share); `first_action_ms` adds the time the OS took to take it.
    dispatch_ms: ?f64 = null,
    first_action_ms: ?f64 = null,
    total_ms: f64 = 0,
    effect_ms: ?f64 = null,
    settle_ms: ?f64 = null,
    captures: u32 = 0,
    capture_ms: f64 = 0,
    tier: ?u8 = null,
    via: []const u8 = "",
    delivery: []const u8 = "",
    code: []const u8 = "",
    /// The read-back showed the change; null when there was none to make.
    seen: ?bool = null,
    /// The reply matched the expectation and the read-back passed.
    ok: bool = false,
    /// Why not, for the report.
    why: []const u8 = "",
};

/// The fields of a reply the bench reads.
pub const Reply = struct {
    ok: bool = false,
    tier: ?u8 = null,
    done: ?bool = null,
    code: []const u8 = "",
    detail: []const u8 = "",
    via: []const u8 = "",
    delivery: []const u8 = "",
    settle_ms: ?f64 = null,
    say: []const u8 = "",
};

fn num(v: ?std.json.Value) ?f64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn str(v: ?std.json.Value) []const u8 {
    const x = v orelse return "";
    return if (x == .string) x.string else "";
}

/// Reads the fields the bench needs from a reply. Strings live in `a`.
pub fn parseReply(a: Allocator, text: []const u8) Reply {
    const v = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch return .{ .code = "bad_reply" };
    if (v != .object) return .{ .code = "bad_reply" };
    const o = v.object;
    var r: Reply = .{};
    if (o.get("ok")) |x| r.ok = x == .bool and x.bool;
    if (num(o.get("tier"))) |t| r.tier = @intFromFloat(@max(0, @min(t, 9)));
    if (o.get("done")) |x| r.done = if (x == .bool) x.bool else null;
    r.code = str(o.get("code"));
    r.detail = str(o.get("detail"));
    r.delivery = str(o.get("delivery"));
    r.say = str(o.get("say"));
    r.via = str(o.get("via"));
    if (r.via.len == 0) if (o.get("steps")) |s| if (s == .array and s.array.items.len > 0 and s.array.items[0] == .object) {
        r.via = str(s.array.items[0].object.get("via"));
    };
    if (o.get("settle")) |s| if (s == .object) {
        r.settle_ms = num(s.object.get("ms"));
    };
    return r;
}

/// Why a reply does not match what the task expects, or null when it does.
pub fn mismatch(e: tasks_mod.Expect, r: Reply) ?[]const u8 {
    if (r.ok != e.ok) return if (r.ok) "expected a refusal" else "the request failed";
    if (e.code) |c| if (!std.mem.eql(u8, c, r.code)) return "wrong refusal code";
    if (e.tier) |t| if (r.tier == null or r.tier.? != t) return "wrong tier";
    if (e.done) |d| if (r.done == null or r.done.? != d) return "wrong done";
    if (e.detail_has) |d| if (std.mem.indexOf(u8, r.detail, d) == null) return "hand-off detail differs";
    if (e.acts and e.ok and r.delivery.len == 0) return "no delivery in the reply";
    if (!e.acts and std.mem.eql(u8, r.delivery, "delivered")) return "an action was delivered";
    return null;
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}

// ---- the runner ----

pub const Options = struct {
    backend: enum { fake, live } = .fake,
    runs: usize = 20,
    cold: usize = 5,
    settle: bool = false,
    filter: []const u8 = "",
    json_path: []const u8 = "",
    md_path: []const u8 = "",
    /// Live: the app the read-back reads by name.
    app: []const u8 = "widget",
    /// Skip the backend's user input count (takeover detection).
    no_takeover: bool = false,
};

pub const TaskResult = struct {
    task: *const Task,
    phrase: []const u8,
    runs: []Run,
    /// Fake backend: handles retained and never released.
    leaked: ?usize = null,
};

fn Runner(comptime P: type) type {
    const T = Traced(P);
    const E = api.Engine(T);
    return struct {
        const Self = @This();

        gpa: Allocator,
        a: Allocator,
        io: std.Io,
        opts: Options,
        engine: E = .{},
        synthetic: [3][]dom.Node = .{ &.{}, &.{}, &.{} },

        fn deinit(self: *Self) void {
            self.engine.deinit(self.gpa);
        }

        fn call(self: *Self, req: []const u8) ![]u8 {
            return self.engine.handle(self.gpa, req);
        }

        /// Runs an untimed request and drops the reply.
        fn quiet(self: *Self, req: []const u8) !void {
            self.gpa.free(try self.call(req));
        }

        /// Sets the fake desktop up for a scene.
        fn scene(self: *Self, s: tasks_mod.Scene) !void {
            if (comptime P != fake) return;
            fake.reset();
            fake.app = "Editor";
            fake.window = "Invoice";
            switch (s) {
                .editor => fake.nodes = &tasks_mod.editor_nodes,
                .dialog => {
                    fake.app = "Mail";
                    fake.window = "New message";
                    fake.nodes = &tasks_mod.dialog_nodes;
                },
                .tree300, .tree1000, .tree2000 => {
                    const i = tasks_mod.treeIndex(s).?;
                    const n = tasks_mod.scene_sizes[i];
                    if (self.synthetic[i].len == 0) self.synthetic[i] = try tasks_mod.syntheticTree(self.a, n);
                    fake.app = "Catalog";
                    fake.window = "Catalog";
                    fake.nodes = self.synthetic[i];
                },
                .gtk, .chromium => {},
            }
        }

        /// The phrase or request of a task, as text for the report.
        fn phraseOf(self: *Self, t: *const Task) ![]const u8 {
            return switch (t.req) {
                .do => |d| if (d.len == 0 or d[0] != '@') d else blk: {
                    const n = tasks_mod.scene_sizes[tasks_mod.treeIndex(t.scene) orelse return error.BadTask];
                    const item = if (std.mem.eql(u8, d, "@near")) tasks_mod.near_item else tasks_mod.lastItem(n);
                    var buf: [64]u8 = undefined;
                    break :blk try std.fmt.allocPrint(self.a, "click {s}", .{tasks_mod.itemName(&buf, item)});
                },
                .act => |x| try std.fmt.allocPrint(self.a, "act {s} on {s} \"{s}\"", .{ x.action, x.at.role.label(), x.at.name }),
                .raw => |r| r,
            };
        }

        /// The id of a target in the engine's current snapshot, after a
        /// fresh one is taken.
        fn idOf(self: *Self, at: tasks_mod.Target) !?u32 {
            try self.quiet("{\"op\":\"snapshot\",\"max_nodes\":2000}");
            const s = self.engine.snap orelse return null;
            const n = tasks_mod.findTarget(s.nodes.items, at) orelse return null;
            return n.id;
        }

        /// Runs a prep or reset request; `"@role:name"` ids are looked up.
        fn helper(self: *Self, req: []const u8) !void {
            const at = std.mem.indexOf(u8, req, "\"@") orelse return self.quiet(req);
            const end = std.mem.indexOfScalarPos(u8, req, at + 2, '"') orelse return self.quiet(req);
            const spec = req[at + 2 .. end];
            const colon = std.mem.indexOfScalar(u8, spec, ':') orelse spec.len;
            const role = std.meta.stringToEnum(dom.Role, spec[0..colon]) orelse return error.BadTarget;
            const nm = if (colon < spec.len) spec[colon + 1 ..] else "";
            const id = (try self.idOf(.{ .role = role, .name = nm })) orelse return;
            const out = try std.fmt.allocPrint(self.a, "{s}\"e{d}\"{s}", .{ req[0..at], id, req[end + 1 ..] });
            try self.quiet(out);
        }

        /// The timed request of a task (after any untimed snapshot an `act`
        /// needs for its id).
        fn request(self: *Self, t: *const Task, phrase: []const u8) !?[]const u8 {
            const settle = if (self.opts.settle) ",\"settle\":true" else "";
            return switch (t.req) {
                .do => blk: {
                    var w: std.Io.Writer.Allocating = .init(self.a);
                    try w.writer.writeAll("{\"op\":\"do\",\"text\":");
                    try std.json.Stringify.encodeJsonString(phrase, .{}, &w.writer);
                    try w.writer.print("{s}}}", .{settle});
                    break :blk w.written();
                },
                .act => |x| blk: {
                    const id = (try self.idOf(x.at)) orelse break :blk null;
                    break :blk try std.fmt.allocPrint(self.a, "{{\"op\":\"act\",\"id\":\"e{d}\",\"action\":\"{s}\"{s}}}", .{ id, x.action, settle });
                },
                .raw => |r| r,
            };
        }

        /// Live read-back: reads the app by name until the check passes or
        /// 2 s pass. Returns the time the passing read ended.
        fn readBack(self: *Self, check: tasks_mod.Check, expect_ok: bool) !?u64 {
            const deadline = Trace.now() + 2 * std.time.ns_per_s;
            // A refusal must leave the UI as it was: one read after 150 ms.
            if (!expect_ok) try std.Io.sleep(self.io, .fromMilliseconds(150), .awake);
            while (true) {
                if (try self.checkOnce(check)) return Trace.now();
                if (!expect_ok or Trace.now() > deadline) return null;
                try std.Io.sleep(self.io, .fromMilliseconds(5), .awake);
            }
        }

        fn checkOnce(self: *Self, check: tasks_mod.Check) !bool {
            var s = dom.Snapshot.init(self.gpa);
            defer s.deinit();
            defer for (s.nodes.items) |n| P.releaseHandle(n.handle);
            var b: dom.Builder = .{ .snap = &s, .max_nodes = 2000 };
            P.capture(&b, .{ .app = self.opts.app, .max_nodes = 2000 }) catch return false;
            var scratch = std.heap.ArenaAllocator.init(self.gpa);
            defer scratch.deinit();
            try s.finish(scratch.allocator(), null);
            switch (check) {
                .reply, .log => return true,
                .state => |x| {
                    const n = tasks_mod.findTarget(s.nodes.items, x.at) orelse return false;
                    return tasks_mod.stateOf(n, x.field) == x.want;
                },
                .value => |x| {
                    const n = tasks_mod.findTarget(s.nodes.items, x.at) orelse return false;
                    if (x.contains) return std.mem.indexOf(u8, n.value, x.want) != null;
                    return std.mem.eql(u8, n.value, x.want);
                },
            }
        }

        /// Runs the reset and, live, waits for the state it restores; runs
        /// it once more when the state does not show.
        fn undo(self: *Self, t: *const Task) !void {
            for (0..2) |_| {
                for (t.reset) |rr| try self.helper(rr);
                if (comptime P == fake) return;
                const want = t.undo orelse {
                    if (t.reset.len > 0) try std.Io.sleep(self.io, .fromMilliseconds(60), .awake);
                    return;
                };
                if (try self.readBack(want, true) != null) return;
            }
            std.debug.print("{s}: the reset did not restore the state\n", .{t.id});
        }

        fn runTask(self: *Self, t: *const Task) !TaskResult {
            try self.scene(t.scene);
            const phrase = try self.phraseOf(t);
            const total = self.opts.cold + self.opts.runs;
            const runs = try self.a.alloc(Run, total);
            // One untimed run warms caches for the warm runs.
            for (0..total + 1) |i| {
                const cold = i < self.opts.cold;
                if (cold or i == self.opts.cold) {
                    self.engine.deinit(self.gpa);
                    self.engine = .{};
                }
                if (comptime P == fake) fake.clearLog();
                for (t.prep) |r| try self.helper(r);
                const req = (try self.request(t, phrase)) orelse {
                    const miss: Run = .{ .cold = cold, .why = "target not found" };
                    if (i < self.opts.cold) runs[i] = miss else if (i > self.opts.cold) runs[i - 1] = miss;
                    continue;
                };
                Trace.begin();
                const out = try self.call(req);
                const t1 = Trace.now();
                const tr = Trace.cur;
                defer self.gpa.free(out);
                var run: Run = .{
                    .cold = cold,
                    .total_ms = ms(t1 -| tr.t0),
                    .captures = tr.captures,
                    .capture_ms = ms(tr.capture_ns),
                };
                if (tr.first_action) |f| run.first_action_ms = ms(f -| tr.t0);
                if (tr.first_dispatch) |f| run.dispatch_ms = ms(f -| tr.t0);
                const r = parseReply(self.a, out);
                run.tier = r.tier;
                run.via = try self.a.dupe(u8, r.via);
                run.delivery = try self.a.dupe(u8, r.delivery);
                run.code = try self.a.dupe(u8, r.code);
                run.settle_ms = r.settle_ms;
                run.why = mismatch(t.expect, r) orelse "";
                if (run.why.len == 0 and t.expect.acts and run.first_action_ms == null) run.why = "no action reached the backend";
                if (run.why.len == 0) switch (t.check) {
                    .reply => {},
                    .log => |want| if (comptime P == fake) {
                        if (std.mem.indexOf(u8, fake.logged(), want) == null) run.why = "the fake log lacks the action";
                    },
                    .state, .value => if (comptime P != fake) {
                        if (try self.readBack(t.check, t.expect.ok)) |at| {
                            run.seen = true;
                            if (t.expect.ok) run.effect_ms = ms(at -| tr.t0);
                        } else {
                            run.seen = false;
                            if (t.strict) run.why = "read-back did not show the change";
                        }
                    },
                };
                if (run.why.len > 0) run.why = try std.fmt.allocPrint(self.a, "{s} (reply {s})", .{ run.why, dom.truncateUtf8(out, 300) });
                run.ok = run.why.len == 0;
                try self.undo(t);
                // Run `cold` is the untimed warm-up.
                if (i < self.opts.cold) runs[i] = run else if (i > self.opts.cold) runs[i - 1] = run;
            }
            // Fake: every handle the engine was given must be released once
            // its engine is gone.
            var leaked: ?usize = null;
            if (comptime P == fake) {
                self.engine.deinit(self.gpa);
                self.engine = .{};
                leaked = fake.retained -| fake.released;
            }
            return .{ .task = t, .phrase = phrase, .runs = runs, .leaked = leaked };
        }
    };
}

// ---- the report ----

pub const Side = struct {
    dispatch_ms: Summary = .{},
    first_action_ms: Summary = .{},
    total_ms: Summary = .{},
    effect_ms: Summary = .{},
    settle_ms: Summary = .{},
    captures_per_step: f64 = 0,
    capture_ms: Summary = .{},
};

pub const TaskReport = struct {
    id: []const u8,
    kind: []const u8,
    scene: []const u8,
    phrase: []const u8,
    note: []const u8,
    expected_tier: ?u8,
    expected_code: ?[]const u8,
    tier: ?u8,
    via: []const u8,
    delivery: []const u8,
    runs: usize,
    passed: usize,
    /// Runs whose read-back showed the change, of those that had one.
    seen: usize,
    checked: usize,
    cold: Side,
    warm: Side,
    /// Tier 0 or 1 with an action: whether the warm first-action p95 is
    /// within the target. Null for hand-offs and refusals.
    within_target: ?bool,
    status: []const u8,
    failures: []const []const u8,
    /// Fake backend: element handles the engine kept and never released.
    leaked_handles: ?usize,
};

pub const Report = struct {
    bench: []const u8 = "glide-replay",
    engine_version: []const u8 = glide.version,
    backend: []const u8,
    os: []const u8 = @tagName(builtin.os.tag),
    arch: []const u8 = @tagName(builtin.cpu.arch),
    optimize: []const u8 = @tagName(builtin.mode),
    cpus: usize,
    load_avg_1m: ?f64,
    settle: bool,
    takeover: bool,
    cold_runs: usize,
    warm_runs: usize,
    startup_ms: ?f64,
    peak_rss_kb: ?i64,
    target_first_action_ms: f64 = target_ms,
    target_note: []const u8 = target_note,
    tasks: []TaskReport,
};

fn side(a: Allocator, runs: []const Run, cold: bool) !Side {
    var dis: std.ArrayList(f64) = .empty;
    var fa: std.ArrayList(f64) = .empty;
    var tot: std.ArrayList(f64) = .empty;
    var eff: std.ArrayList(f64) = .empty;
    var set: std.ArrayList(f64) = .empty;
    var cap: std.ArrayList(f64) = .empty;
    var reads: f64 = 0;
    var n: f64 = 0;
    for (runs) |r| {
        if (r.cold != cold or !r.ok) continue;
        if (r.first_action_ms) |x| try fa.append(a, x);
        if (r.dispatch_ms) |x| try dis.append(a, x);
        try tot.append(a, r.total_ms);
        if (r.effect_ms) |x| try eff.append(a, x);
        if (r.settle_ms) |x| try set.append(a, x);
        try cap.append(a, r.capture_ms);
        reads += @floatFromInt(r.captures);
        n += 1;
    }
    return .{
        .dispatch_ms = summarize(dis.items),
        .first_action_ms = summarize(fa.items),
        .total_ms = summarize(tot.items),
        .effect_ms = summarize(eff.items),
        .settle_ms = summarize(set.items),
        .captures_per_step = if (n > 0) reads / n else 0,
        .capture_ms = summarize(cap.items),
    };
}

pub fn taskReport(a: Allocator, res: TaskResult) !TaskReport {
    const t = res.task;
    var passed: usize = 0;
    var fails: std.ArrayList([]const u8) = .empty;
    var tier: ?u8 = null;
    var via: []const u8 = "";
    var delivery: []const u8 = "";
    var seen: usize = 0;
    var checked: usize = 0;
    for (res.runs) |r| {
        if (r.seen) |x| {
            checked += 1;
            seen += @intFromBool(x);
        }
        if (r.ok) {
            passed += 1;
            tier = r.tier;
            if (r.via.len > 0) via = r.via;
            if (r.delivery.len > 0) delivery = r.delivery;
        } else if (fails.items.len < 3) try fails.append(a, r.why);
    }
    const warm = try side(a, res.runs, false);
    const cold = try side(a, res.runs, true);
    const local = t.expect.acts and t.expect.ok and (t.expect.tier orelse 1) <= 1;
    const within: ?bool = if (local and warm.first_action_ms.n > 0) warm.first_action_ms.p95 <= target_ms else null;
    if (res.leaked) |n| if (n > 0) try fails.append(a, try std.fmt.allocPrint(a, "{d} element handles were never released", .{n}));
    const all = passed == res.runs.len and res.runs.len > 0 and (res.leaked orelse 0) == 0;
    return .{
        .id = t.id,
        .kind = @tagName(t.kind),
        .scene = @tagName(t.scene),
        .phrase = res.phrase,
        .note = t.note,
        .expected_tier = t.expect.tier,
        .expected_code = t.expect.code,
        .tier = tier,
        .via = via,
        .delivery = delivery,
        .runs = res.runs.len,
        .passed = passed,
        .seen = seen,
        .checked = checked,
        .cold = cold,
        .warm = warm,
        .within_target = within,
        .status = if (!all) "fail" else if (within == false) "over target" else if (seen < checked) "pass, change not seen" else "pass",
        .failures = fails.items,
        .leaked_handles = res.leaked,
    };
}

fn cell(w: *std.Io.Writer, s: Summary) !void {
    if (s.n == 0) return w.writeAll(" – |");
    try w.print(" {d:.2} / {d:.2} / {d:.2} |", .{ s.p50, s.p95, s.max });
}

/// The markdown report.
pub fn writeMarkdown(w: *std.Io.Writer, r: Report) !void {
    try w.print("# Glide replay bench: {s} backend\n\n", .{r.backend});
    try w.print("{s}\n\n", .{r.target_note});
    try w.print("Engine {s}, {s}-{s} {s}, {d} CPUs", .{ r.engine_version, r.os, r.arch, r.optimize, r.cpus });
    if (r.load_avg_1m) |l| try w.print(", load {d:.2}", .{l});
    try w.print(". {d} cold and {d} warm runs per task", .{ r.cold_runs, r.warm_runs });
    if (r.settle) try w.writeAll(", with settle");
    if (!r.takeover) try w.writeAll(", without the user input count");
    try w.writeAll(".");
    if (r.startup_ms) |s| try w.print(" First request in the process (backend start-up): {d:.2} ms.", .{s});
    if (r.peak_rss_kb) |k| try w.print(" Peak memory {d} KB.", .{k});
    try w.writeAll("\n\nTimes are milliseconds, shown as p50 / p95 / max. Dispatch: from the request to the call of the first action (the engine's share). " ++
        "First action: from the request to the return of that call (the OS has taken the action). " ++
        "Total: the whole engine call. Effect (live): from the request to the end of the first read-back that shows the change. " ++
        "Reads: window reads per step. Seen: runs whose read-back showed the change.\n\n");
    try w.writeAll("| Task | Phrase | Tier | Via | Delivery | Passed | Seen | Dispatch warm | First action warm | First action cold | Total warm | Total cold | Effect warm | Reads | Status |\n");
    try w.writeAll("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |\n");
    for (r.tasks) |t| {
        try w.print("| {s} | {s} | ", .{ t.id, t.phrase });
        if (t.tier) |x| try w.print("{d}", .{x}) else if (t.expected_code) |c| try w.writeAll(c) else try w.writeAll("–");
        try w.print(" | {s} | {s} | {d}/{d} |", .{ if (t.via.len > 0) t.via else "–", if (t.delivery.len > 0) t.delivery else "–", t.passed, t.runs });
        if (t.checked > 0) try w.print(" {d}/{d} |", .{ t.seen, t.checked }) else try w.writeAll(" – |");
        try cell(w, t.warm.dispatch_ms);
        try cell(w, t.warm.first_action_ms);
        try cell(w, t.cold.first_action_ms);
        try cell(w, t.warm.total_ms);
        try cell(w, t.cold.total_ms);
        try cell(w, t.warm.effect_ms);
        try w.print(" {d:.1} | {s} |\n", .{ t.warm.captures_per_step, t.status });
    }
    var settled = false;
    for (r.tasks) |t| settled = settled or t.warm.settle_ms.n > 0;
    if (settled) {
        try w.writeAll("\nSettle (engine wait until the app stops changing), warm p50 / p95 / max:\n\n");
        for (r.tasks) |t| if (t.warm.settle_ms.n > 0) {
            try w.print("- {s}: {d:.2} / {d:.2} / {d:.2}\n", .{ t.id, t.warm.settle_ms.p50, t.warm.settle_ms.p95, t.warm.settle_ms.max });
        };
    }
    var failed = false;
    for (r.tasks) |t| failed = failed or t.failures.len > 0;
    if (failed) {
        try w.writeAll("\nFailures:\n\n");
        for (r.tasks) |t| for (t.failures) |f| try w.print("- {s}: {s}\n", .{ t.id, f });
    }
    var notes = false;
    for (r.tasks) |t| notes = notes or t.note.len > 0;
    if (notes) {
        try w.writeAll("\nNotes:\n\n");
        for (r.tasks) |t| if (t.note.len > 0) try w.print("- {s}: {s}\n", .{ t.id, t.note });
    }
}

// ---- main ----

fn usage() noreturn {
    std.debug.print(
        \\usage: glide-bench [--backend fake|live] [--runs N] [--cold N] [--settle]
        \\                   [--task PREFIX] [--json PATH] [--md PATH] [--app NAME]
        \\                   [--no-takeover]
        \\
    , .{});
    std.process.exit(2);
}

fn parseArgs(args: []const [:0]const u8) Options {
    var o: Options = .{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        const next = if (i + 1 < args.len) args[i + 1] else "";
        if (std.mem.eql(u8, a, "--backend")) {
            o.backend = std.meta.stringToEnum(@TypeOf(o.backend), next) orelse usage();
            i += 1;
        } else if (std.mem.eql(u8, a, "--runs")) {
            o.runs = std.fmt.parseInt(usize, next, 10) catch usage();
            i += 1;
        } else if (std.mem.eql(u8, a, "--cold")) {
            o.cold = std.fmt.parseInt(usize, next, 10) catch usage();
            i += 1;
        } else if (std.mem.eql(u8, a, "--task")) {
            o.filter = next;
            i += 1;
        } else if (std.mem.eql(u8, a, "--json")) {
            o.json_path = next;
            i += 1;
        } else if (std.mem.eql(u8, a, "--md")) {
            o.md_path = next;
            i += 1;
        } else if (std.mem.eql(u8, a, "--app")) {
            o.app = next;
            i += 1;
        } else if (std.mem.eql(u8, a, "--settle")) {
            o.settle = true;
        } else if (std.mem.eql(u8, a, "--no-takeover")) {
            o.no_takeover = true;
        } else usage();
    }
    if (o.runs == 0 and o.cold == 0) usage();
    return o;
}

fn loadAvg(io: std.Io) ?f64 {
    if (builtin.os.tag != .linux) return null;
    var buf: [128]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(io, "/proc/loadavg", &buf) catch return null;
    const end = std.mem.indexOfScalar(u8, text, ' ') orelse return null;
    return std.fmt.parseFloat(f64, text[0..end]) catch null;
}

fn peakRssKb() ?i64 {
    if (builtin.os.tag == .windows) return null;
    const ru = std.posix.getrusage(0);
    // Linux reports kilobytes, macOS bytes.
    return if (builtin.os.tag.isDarwin()) @divTrunc(ru.maxrss, 1024) else ru.maxrss;
}

fn runAll(comptime P: type, gpa: Allocator, a: Allocator, io: std.Io, opts: Options) !Report {
    const R = Runner(P);
    var r: R = .{ .gpa = gpa, .a = a, .io = io, .opts = opts };
    defer r.deinit();
    var startup: ?f64 = null;
    if (comptime P != fake) {
        Trace.begin();
        const out = try r.call("{\"op\":\"probe\"}");
        defer gpa.free(out);
        startup = ms(Trace.now() -| Trace.cur.t0);
        std.debug.print("probe: {s}\n", .{out});
    }
    var reports: std.ArrayList(TaskReport) = .empty;
    for (&tasks_mod.tasks) |*t| {
        if (t.scene.live() != (opts.backend == .live)) continue;
        // The Chromium scene is a hook with no harness yet (docs/glide-bench.md).
        if (t.scene == .chromium) continue;
        if (!std.mem.startsWith(u8, t.id, opts.filter)) continue;
        const res = try r.runTask(t);
        const rep = try taskReport(a, res);
        std.debug.print("{s}: {d}/{d} {s}, first action warm p50 {d:.2} ms p95 {d:.2} ms\n", .{ rep.id, rep.passed, rep.runs, rep.status, rep.warm.first_action_ms.p50, rep.warm.first_action_ms.p95 });
        try reports.append(a, rep);
    }
    return .{
        .backend = if (P == fake) "fake" else P.name,
        .cpus = std.Thread.getCpuCount() catch 0,
        .load_avg_1m = loadAvg(io),
        .settle = opts.settle,
        .takeover = !opts.no_takeover,
        .cold_runs = opts.cold,
        .warm_runs = opts.runs,
        .startup_ms = startup,
        .peak_rss_kb = peakRssKb(),
        .tasks = reports.items,
    };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = std.heap.c_allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    Trace.io = io;
    const args = try init.minimal.args.toSlice(a);
    const opts = parseArgs(args);
    Trace.user_inputs = !opts.no_takeover;

    const report = switch (opts.backend) {
        .fake => try runAll(fake, gpa, a, io, opts),
        .live => try runAll(backend.Platform, gpa, a, io, opts),
    };

    var md: std.Io.Writer.Allocating = .init(a);
    try writeMarkdown(&md.writer, report);
    const json = try std.json.Stringify.valueAlloc(a, report, .{ .whitespace = .indent_2 });
    if (opts.md_path.len > 0) try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = opts.md_path, .data = md.written() });
    if (opts.json_path.len > 0) try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = opts.json_path, .data = json });
    try std.Io.File.stdout().writeStreamingAll(io, md.written());
    var failed = false;
    for (report.tasks) |t| failed = failed or !std.mem.startsWith(u8, t.status, "pass");
    if (failed) std.process.exit(1);
}

// ---- tests (pure helpers; run in glide-test) ----

const testing = std.testing;

test "percentile is nearest rank" {
    var v = [_]f64{ 5, 1, 4, 2, 3, 10, 9, 8, 7, 6 };
    const s = summarize(&v);
    try testing.expectEqual(@as(usize, 10), s.n);
    try testing.expectEqual(@as(f64, 5), s.p50);
    try testing.expectEqual(@as(f64, 10), s.p95);
    try testing.expectEqual(@as(f64, 10), s.max);
    try testing.expectEqual(@as(f64, 1), s.min);
    const one = [_]f64{7};
    try testing.expectEqual(@as(f64, 7), percentile(&one, 95));
    try testing.expectEqual(@as(f64, 0), percentile(&.{}, 50));
    var none = [_]f64{};
    try testing.expectEqual(@as(usize, 0), summarize(&none).n);
}

test "parseReply reads tier, via, delivery and settle" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = parseReply(a, "{\"ok\":true,\"done\":true,\"tier\":1,\"steps\":[{\"action\":\"press\",\"id\":\"e5\",\"via\":\"element\"}],\"delivery\":\"delivered\",\"settle\":{\"ms\":42.5,\"changes\":3,\"timed_out\":false}}");
    try testing.expect(r.ok);
    try testing.expectEqual(@as(?u8, 1), r.tier);
    try testing.expectEqual(@as(?bool, true), r.done);
    try testing.expectEqualStrings("element", r.via);
    try testing.expectEqualStrings("delivered", r.delivery);
    try testing.expectEqual(@as(?f64, 42.5), r.settle_ms);
    const g = parseReply(a, "{\"ok\":false,\"code\":\"needs_confirmation\",\"delivery\":\"not_delivered\"}");
    try testing.expect(!g.ok);
    try testing.expectEqualStrings("needs_confirmation", g.code);
    try testing.expectEqualStrings("bad_reply", parseReply(a, "nope").code);
}

test "mismatch checks every expectation" {
    const tier1: tasks_mod.Expect = .{ .tier = 1, .done = true };
    try testing.expect(mismatch(tier1, .{ .ok = true, .tier = 1, .done = true, .delivery = "delivered" }) == null);
    try testing.expectEqualStrings("wrong tier", mismatch(tier1, .{ .ok = true, .tier = 2, .done = true, .delivery = "delivered" }).?);
    try testing.expectEqualStrings("no delivery in the reply", mismatch(tier1, .{ .ok = true, .tier = 1, .done = true }).?);
    const gate: tasks_mod.Expect = .{ .ok = false, .code = "needs_confirmation", .acts = false };
    try testing.expect(mismatch(gate, .{ .code = "needs_confirmation", .delivery = "not_delivered" }) == null);
    try testing.expectEqualStrings("expected a refusal", mismatch(gate, .{ .ok = true }).?);
    const hand: tasks_mod.Expect = .{ .tier = 2, .done = false, .detail_has = "5 elements", .acts = false };
    try testing.expect(mismatch(hand, .{ .ok = true, .tier = 2, .done = false, .detail = "5 elements match" }) == null);
    try testing.expectEqualStrings("hand-off detail differs", mismatch(hand, .{ .ok = true, .tier = 2, .done = false }).?);
}

test "a task report marks local steps over the target" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var runs = [_]Run{
        .{ .cold = true, .ok = true, .first_action_ms = 30, .total_ms = 31, .tier = 1, .via = "element", .delivery = "delivered" },
        .{ .cold = false, .ok = true, .first_action_ms = 20, .total_ms = 21, .tier = 1, .via = "element", .delivery = "delivered" },
        .{ .cold = false, .ok = true, .first_action_ms = 120, .total_ms = 121, .tier = 1, .via = "element", .delivery = "delivered" },
    };
    const rep = try taskReport(a, .{ .task = &tasks_mod.tasks[0], .phrase = "click Export PDF", .runs = &runs });
    try testing.expectEqual(@as(usize, 3), rep.passed);
    try testing.expectEqual(@as(?bool, false), rep.within_target);
    try testing.expectEqualStrings("over target", rep.status);
    try testing.expectEqual(@as(f64, 30), rep.cold.first_action_ms.p50);
    runs[2].first_action_ms = 40;
    const ok = try taskReport(a, .{ .task = &tasks_mod.tasks[0], .phrase = "click Export PDF", .runs = &runs, .leaked = 0 });
    try testing.expectEqualStrings("pass", ok.status);
    const leak = try taskReport(a, .{ .task = &tasks_mod.tasks[0], .phrase = "click Export PDF", .runs = &runs, .leaked = 2 });
    try testing.expectEqualStrings("fail", leak.status);
    try testing.expectEqualStrings("2 element handles were never released", leak.failures[0]);
    var md: std.Io.Writer.Allocating = .init(a);
    try writeMarkdown(&md.writer, .{ .backend = "fake", .cpus = 4, .load_avg_1m = null, .settle = false, .takeover = true, .cold_runs = 1, .warm_runs = 2, .startup_ms = null, .peak_rss_kb = null, .tasks = @constCast(&[_]TaskReport{ok}) });
    try testing.expect(std.mem.indexOf(u8, md.written(), "| fake.click | click Export PDF | 1 | element | delivered | 3/3 | – | – | 20.00 / 40.00 / 40.00 |") != null);
    try testing.expect(std.mem.indexOf(u8, md.written(), "100 ms") != null);
}

test "the traced fake engine times the first action" {
    fake.reset();
    defer fake.reset();
    fake.nodes = &tasks_mod.editor_nodes;
    Trace.io = testing.io;
    defer Trace.io = null;
    var e: api.Engine(Traced(fake)) = .{};
    defer e.deinit(testing.allocator);
    Trace.begin();
    const out = try e.handle(testing.allocator, "{\"op\":\"do\",\"text\":\"click Export PDF\"}");
    defer testing.allocator.free(out);
    try testing.expect(std.mem.indexOf(u8, out, "\"tier\":1") != null);
    try testing.expect(Trace.cur.first_action != null);
    try testing.expectEqual(@as(u32, 1), Trace.cur.actions);
    try testing.expect(Trace.cur.captures >= 1);
    try testing.expect(std.mem.indexOf(u8, fake.logged(), "perform press \"Export PDF\"") != null);
}

test "the timing shim declares every optional hook the engine looks for" {
    const src = @embedFile("api.zig");
    const decls = @typeInfo(Traced(fake)).@"struct".decl_names;
    const needle = "@hasDecl(P, \"";
    var i: usize = 0;
    var hooks: usize = 0;
    while (std.mem.indexOfPos(u8, src, i, needle)) |at| : (hooks += 1) {
        const start = at + needle.len;
        const end = std.mem.indexOfScalarPos(u8, src, start, '"') orelse break;
        const name = src[start..end];
        var found = false;
        inline for (decls) |d| found = found or std.mem.eql(u8, d, name);
        if (!found) {
            std.debug.print("bench.zig Traced does not forward the hook \"{s}\"; add it\n", .{name});
            return error.TestUnexpectedResult;
        }
        i = end;
    }
    try testing.expect(hooks >= 10);
}

test {
    _ = tasks_mod;
}
