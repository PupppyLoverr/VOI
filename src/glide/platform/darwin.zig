//! macOS backend: `AXUIElement` (ApplicationServices) reads the tree and acts
//! on elements; `CGEvent` (CoreGraphics) posts input. CoreFoundation,
//! ApplicationServices and CoreGraphics are opened with `std.DynLib` on first
//! use and never linked, so the engine cross-compiles without an SDK.
//!
//! Speed: each element costs one `AXUIElementCopyMultipleAttributeValues`
//! round trip for every attribute a node needs. Action names and settability
//! are asked only for roles where they matter, tables and outlines walk their
//! visible rows only (the content of a scroll area never has its full child
//! list read in the batch), and empty layout groups are walked through
//! without spending the node budget. Reads time out after 0.25 s, and the
//! walk stops after a few timeouts, so a hung app cannot stall a snapshot.
//! Open context menus hang off the application, not the window, and are
//! read first.
//!
//! Ownership follows the CoreFoundation Create/Copy rule: whatever a Create or
//! Copy call returns is released here; values read out of arrays and
//! dictionaries are borrowed. A node's handle is a retained AXUIElementRef,
//! released by `releaseHandle`.

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("../backend.zig");
const dom = @import("../dom.zig");
const tables = @import("darwin_tables.zig");

pub const name = "ax+cgevent";

/// Every event `input` posts carries this in kCGEventSourceUserData ("VOUY"),
/// so a listen-only event tap can tell Vouy's events from the user's. The
/// same value is `dwExtraInfo` on Windows; XTest events cannot carry one.
pub const input_tag: i64 = 0x564F5559;

const Error = backend.Error;

/// Any CoreFoundation object: CFTypeRef, CFStringRef, AXUIElementRef, CGEventRef.
const Ref = *anyopaque;
const CFIndex = isize;
const CFTypeID = c_ulong;
/// The C `Boolean` (unsigned char), not `bool`.
const Boolean = u8;
const AXError = i32;
const CGPoint = extern struct { x: f64, y: f64 };
const CGSize = extern struct { width: f64, height: f64 };
const CGRect = extern struct { origin: CGPoint, size: CGSize };
const CFRange = extern struct { location: CFIndex, length: CFIndex };

const kCFStringEncodingUTF8: u32 = 0x08000100;
const kCFNumberDoubleType: CFIndex = 13;
const kAXValueCGPointType: u32 = 1;
const kAXValueCGSizeType: u32 = 2;
const kAXValueAXErrorType: u32 = 5;

const kAXErrorInvalidUIElement: AXError = -25202;
const kAXErrorCannotComplete: AXError = -25204;
const kAXErrorActionUnsupported: AXError = -25206;
const kAXErrorAPIDisabled: AXError = -25211;

const kCGHIDEventTap: u32 = 0;
const kCGEventLeftMouseDown: u32 = 1;
const kCGEventLeftMouseUp: u32 = 2;
const kCGEventRightMouseDown: u32 = 3;
const kCGEventRightMouseUp: u32 = 4;
const kCGEventMouseMoved: u32 = 5;
const kCGEventLeftMouseDragged: u32 = 6;
const kCGEventOtherMouseDown: u32 = 25;
const kCGEventOtherMouseUp: u32 = 26;
const kCGMouseButtonLeft: u32 = 0;
const kCGMouseButtonRight: u32 = 1;
const kCGMouseButtonCenter: u32 = 2;
const kCGMouseEventClickState: u32 = 1;
const kCGScrollEventUnitLine: u32 = 1;
const kCGWindowListOptionOnScreenOnly: u32 = 1 << 0;
const kCGWindowListExcludeDesktopElements: u32 = 1 << 4;
const kCGEventSourceStateHIDSystemState: i32 = 1;
const kCGEventSourceUserData: u32 = 42;

/// Reads give up after this long; a hung app costs at most a few of them.
const timeout_read: f32 = 0.25;
/// Actions run app code, so they get longer before their reply times out.
const timeout_act: f32 = 1.0;
/// Read timeouts tolerated in one snapshot before the walk stops.
const max_timeouts = 3;
/// Wall-clock budget of one capture when the request names none. Longer than
/// on Linux and Windows, which get most of the tree in one call: here every
/// element is its own round trip.
var default_deadline_ms: u64 = 1000;
/// UTF-16 units per text event; CGEventKeyboardSetUnicodeString keeps only 20.
const max_units = 20;

const grant = "grant Accessibility to Vouy in System Settings → Privacy & Security";

/// CoreFoundation.framework. Field names are the C symbol names.
const Cf = struct {
    CFRetain: *const fn (Ref) callconv(.c) Ref,
    CFRelease: *const fn (Ref) callconv(.c) void,
    CFGetTypeID: *const fn (Ref) callconv(.c) CFTypeID,
    CFEqual: *const fn (Ref, Ref) callconv(.c) Boolean,
    CFStringGetTypeID: *const fn () callconv(.c) CFTypeID,
    CFNumberGetTypeID: *const fn () callconv(.c) CFTypeID,
    CFBooleanGetTypeID: *const fn () callconv(.c) CFTypeID,
    CFArrayGetTypeID: *const fn () callconv(.c) CFTypeID,
    CFStringCreateWithCString: *const fn (?Ref, [*:0]const u8, u32) callconv(.c) ?Ref,
    CFStringCreateWithBytes: *const fn (?Ref, [*]const u8, CFIndex, u32, Boolean) callconv(.c) ?Ref,
    CFStringGetLength: *const fn (Ref) callconv(.c) CFIndex,
    CFStringGetBytes: *const fn (Ref, CFRange, u32, u8, Boolean, ?[*]u8, CFIndex, ?*CFIndex) callconv(.c) CFIndex,
    CFNumberCreate: *const fn (?Ref, CFIndex, *const anyopaque) callconv(.c) ?Ref,
    CFNumberGetValue: *const fn (Ref, CFIndex, *anyopaque) callconv(.c) Boolean,
    CFBooleanGetValue: *const fn (Ref) callconv(.c) Boolean,
    CFArrayCreate: *const fn (?Ref, [*]const ?*const anyopaque, CFIndex, ?*const anyopaque) callconv(.c) ?Ref,
    CFArrayGetCount: *const fn (Ref) callconv(.c) CFIndex,
    CFArrayGetValueAtIndex: *const fn (Ref, CFIndex) callconv(.c) ?Ref,
    CFDictionaryGetValue: *const fn (Ref, ?*const anyopaque) callconv(.c) ?Ref,
    /// For the keyboard layout id (`layoutId`); thread-safe, unlike Text Input Sources.
    CFPreferencesCopyAppValue: ?*const fn (Ref, Ref) callconv(.c) ?Ref,
    CFPreferencesAppSynchronize: ?*const fn (Ref) callconv(.c) Boolean,
    /// Data symbols: the address of a `const CFBooleanRef`.
    kCFBooleanTrue: *const Ref,
    kCFBooleanFalse: *const Ref,
};

/// libproc in libSystem.
const Proc = struct {
    proc_pidpath: *const fn (c_int, [*]u8, u32) callconv(.c) c_int,
};

/// ApplicationServices.framework (HIServices).
const Ax = struct {
    AXIsProcessTrusted: *const fn () callconv(.c) Boolean,
    AXUIElementCreateSystemWide: *const fn () callconv(.c) ?Ref,
    AXUIElementCreateApplication: *const fn (i32) callconv(.c) ?Ref,
    AXUIElementGetTypeID: *const fn () callconv(.c) CFTypeID,
    AXUIElementCopyAttributeValue: *const fn (Ref, Ref, *?Ref) callconv(.c) AXError,
    /// A slice of an array attribute: (element, attribute, index, maxValues, out).
    AXUIElementCopyAttributeValues: *const fn (Ref, Ref, CFIndex, CFIndex, *?Ref) callconv(.c) AXError,
    AXUIElementCopyMultipleAttributeValues: *const fn (Ref, Ref, u32, *?Ref) callconv(.c) AXError,
    AXUIElementCopyActionNames: *const fn (Ref, *?Ref) callconv(.c) AXError,
    AXUIElementIsAttributeSettable: *const fn (Ref, Ref, *Boolean) callconv(.c) AXError,
    AXUIElementSetAttributeValue: *const fn (Ref, Ref, Ref) callconv(.c) AXError,
    AXUIElementPerformAction: *const fn (Ref, Ref) callconv(.c) AXError,
    AXUIElementGetPid: *const fn (Ref, *i32) callconv(.c) AXError,
    AXUIElementSetMessagingTimeout: *const fn (Ref, f32) callconv(.c) AXError,
    AXValueGetTypeID: *const fn () callconv(.c) CFTypeID,
    AXValueGetType: *const fn (Ref) callconv(.c) u32,
    AXValueGetValue: *const fn (Ref, u32, *anyopaque) callconv(.c) Boolean,
};

/// CoreGraphics.framework.
const Cg = struct {
    CGMainDisplayID: *const fn () callconv(.c) u32,
    /// Returns a CGRect by value; Zig's C calling convention handles the
    /// aarch64 HFA return and the x86_64 hidden result pointer.
    CGDisplayBounds: *const fn (u32) callconv(.c) CGRect,
    CGGetActiveDisplayList: *const fn (u32, ?[*]u32, *u32) callconv(.c) i32,
    CGWindowListCopyWindowInfo: *const fn (u32, u32) callconv(.c) ?Ref,
    CGEventCreateMouseEvent: *const fn (?Ref, u32, CGPoint, u32) callconv(.c) ?Ref,
    CGEventCreateKeyboardEvent: *const fn (?Ref, u16, bool) callconv(.c) ?Ref,
    /// The fixed-argument form of the variadic CGEventCreateScrollWheelEvent
    /// (macOS 10.13+), so no variadic call is needed on either arch.
    CGEventCreateScrollWheelEvent2: *const fn (?Ref, u32, u32, i32, i32, i32) callconv(.c) ?Ref,
    CGEventSetIntegerValueField: *const fn (Ref, u32, i64) callconv(.c) void,
    CGEventSetFlags: *const fn (Ref, u64) callconv(.c) void,
    CGEventSetLocation: *const fn (Ref, CGPoint) callconv(.c) void,
    /// `UniCharCount` is `unsigned long`.
    CGEventKeyboardSetUnicodeString: *const fn (Ref, c_ulong, [*]const u16) callconv(.c) void,
    CGEventPost: *const fn (u32, Ref) callconv(.c) void,
    kCGWindowOwnerPID: *const Ref,
    kCGWindowOwnerName: *const Ref,
    kCGWindowLayer: *const Ref,
    /// macOS 10.15+; older systems fall back to the Accessibility check.
    CGPreflightPostEventAccess: ?*const fn () callconv(.c) bool,
    /// macOS 10.15+. On macOS 26 an app without Screen Recording can get
    /// only the menu bar and app wrappers from AXChildren.
    CGPreflightScreenCaptureAccess: ?*const fn () callconv(.c) bool,
    CGEventSourceCreate: *const fn (i32) callconv(.c) ?Ref,
    CGEventSourceSetLocalEventsSuppressionInterval: ?*const fn (Ref, f64) callconv(.c) void,
};

/// AX attribute and action names, created as CFStrings once.
const N = enum {
    // Read for every element in one CopyMultipleAttributeValues call, in this order.
    AXRole,
    AXSubrole,
    AXTitle,
    AXDescription,
    AXValue,
    AXHelp,
    AXPlaceholderValue,
    AXPosition,
    AXSize,
    AXEnabled,
    AXFocused,
    AXSelected,
    AXExpanded,
    AXDisclosing,
    AXTitleUIElement,
    // Last, so the batch without it (`fetch_lite`) is a prefix.
    AXChildren,
    // Read on demand.
    AXFocusedApplication,
    AXFocusedWindow,
    AXMainWindow,
    AXWindows,
    AXVisibleRows,
    AXVisibleChildren,
    AXHeader,
    AXFrontmost,
    AXManualAccessibility,
    // Actions.
    AXPress,
    AXPick,
    AXShowMenu,
    AXScrollToVisible,
    AXRaise,
};
const fetch_len = @backingInt(N.AXChildren) + 1;
const n_names = @backingInt(N.AXRaise) + 1;

const Lib = struct {
    cf: Cf,
    ax: Ax,
    cg: Cg,
    /// libproc, for the executable path behind a pid; null when missing.
    proc: ?Proc,
    names: [n_names]Ref,
    /// CFArray of the first `fetch_len` names, and the same without AXChildren.
    fetch: Ref,
    fetch_lite: Ref,
    system: Ref,
    /// Source of every posted event, so they carry `input_tag`.
    source: ?Ref,
    t_string: CFTypeID,
    t_number: CFTypeID,
    t_bool: CFTypeID,
    t_array: CFTypeID,
    t_value: CFTypeID,
    t_element: CFTypeID,

    fn nm(l: *const Lib, n: N) Ref {
        return l.names[@backingInt(n)];
    }
    fn release(l: *const Lib, r: Ref) void {
        l.cf.CFRelease(r);
    }
    fn is(l: *const Lib, r: Ref, t: CFTypeID) bool {
        return l.cf.CFGetTypeID(r) == t;
    }
};

var state: union(enum) { unloaded, failed, ready: Lib } = .unloaded;

/// Loads the frameworks once. Calls are serialized by the engine's caller.
fn lib() Error!*const Lib {
    switch (state) {
        .ready => |*l| return l,
        .failed => return error.Unsupported,
        .unloaded => {
            state = if (load()) |l| .{ .ready = l } else .failed;
            return lib();
        },
    }
}

fn load() ?Lib {
    const fw = "/System/Library/Frameworks/";
    var l: Lib = undefined;
    l.cf = resolve(Cf, fw ++ "CoreFoundation.framework/CoreFoundation") orelse return null;
    // The AX functions live in HIServices; the umbrella re-exports them.
    l.ax = resolve(Ax, fw ++ "ApplicationServices.framework/ApplicationServices") orelse
        resolve(Ax, fw ++ "ApplicationServices.framework/Frameworks/HIServices.framework/HIServices") orelse return null;
    l.cg = resolve(Cg, fw ++ "CoreGraphics.framework/CoreGraphics") orelse return null;
    l.proc = resolve(Proc, "/usr/lib/libSystem.B.dylib");
    for (&l.names, 0..) |*slot, i| {
        const s = @tagName(@as(N, @fromBackingInt(@intCast(i))));
        slot.* = l.cf.CFStringCreateWithCString(null, s.ptr, kCFStringEncodingUTF8) orelse return null;
    }
    // No callbacks: the names live for the whole process and are not retained.
    l.fetch = l.cf.CFArrayCreate(null, @ptrCast(&l.names), fetch_len, null) orelse return null;
    l.fetch_lite = l.cf.CFArrayCreate(null, @ptrCast(&l.names), fetch_len - 1, null) orelse return null;
    l.system = l.ax.AXUIElementCreateSystemWide() orelse return null;
    // On the system-wide element the timeout applies to every element this process reads.
    _ = l.ax.AXUIElementSetMessagingTimeout(l.system, timeout_read);
    l.source = l.cg.CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    // The user's own mouse and keys must keep working while Vouy types: they
    // are how the app sees the user take over.
    if (l.source) |src| if (l.cg.CGEventSourceSetLocalEventsSuppressionInterval) |f| f(src, 0);
    l.t_string = l.cf.CFStringGetTypeID();
    l.t_number = l.cf.CFNumberGetTypeID();
    l.t_bool = l.cf.CFBooleanGetTypeID();
    l.t_array = l.cf.CFArrayGetTypeID();
    l.t_value = l.ax.AXValueGetTypeID();
    l.t_element = l.ax.AXUIElementGetTypeID();
    return l;
}

/// Opens a framework and fills `T` with its symbols by field name. Optional
/// fields may be missing; any other missing symbol fails the load. The
/// library stays open for the life of the process.
fn resolve(comptime T: type, path: [:0]const u8) ?T {
    var dl = std.DynLib.openZ(path) catch return null;
    var out: T = undefined;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |field, F| {
        switch (@typeInfo(F)) {
            .optional => |o| @field(out, field) = dl.lookup(o.child, field),
            else => @field(out, field) = dl.lookup(F, field) orelse return null,
        }
    }
    return out;
}

pub fn probe() backend.Probe {
    const l = lib() catch return .{ .reason = "ApplicationServices or CoreGraphics could not be loaded" };
    const post = canPost(l);
    if (l.ax.AXIsProcessTrusted() == 0) return .{ .input = post, .reason = grant };
    const screen = if (l.cg.CGPreflightScreenCaptureAccess) |f| f() else true;
    return .{ .tree = true, .actions = true, .input = post, .reason = if (!post)
        grant
    else if (!screen) "grant Screen Recording for full window contents (System Settings → Privacy & Security)" else "" };
}

fn canPost(l: *const Lib) bool {
    if (l.cg.CGPreflightPostEventAccess) |f| return f();
    return l.ax.AXIsProcessTrusted() != 0;
}

// ---- Reading CF values ----

/// UTF-8 of a CFString, trimmed and cut to `buf` without splitting a
/// character. Long values (a whole document) are never converted in full.
fn text(l: *const Lib, r: ?Ref, buf: []u8) []const u8 {
    const s = r orelse return "";
    if (!l.is(s, l.t_string)) return "";
    var used: CFIndex = 0;
    const range: CFRange = .{ .location = 0, .length = l.cf.CFStringGetLength(s) };
    _ = l.cf.CFStringGetBytes(s, range, kCFStringEncodingUTF8, '?', 0, buf.ptr, @intCast(buf.len), &used);
    return std.mem.trim(u8, buf[0..@intCast(used)], " \t\r\n");
}

/// A CFNumber or CFBoolean as a double.
fn number(l: *const Lib, r: ?Ref) ?f64 {
    const v = r orelse return null;
    if (l.is(v, l.t_bool)) return if (l.cf.CFBooleanGetValue(v) != 0) 1 else 0;
    if (!l.is(v, l.t_number)) return null;
    var d: f64 = 0;
    _ = l.cf.CFNumberGetValue(v, kCFNumberDoubleType, &d);
    return d;
}

fn flag(l: *const Lib, r: ?Ref) ?bool {
    return (number(l, r) orelse return null) != 0;
}

/// AXValue as text: strings as they are, numbers formatted, booleans spelled.
fn valueText(l: *const Lib, r: ?Ref, buf: []u8) []const u8 {
    const v = r orelse return "";
    if (l.is(v, l.t_string)) return text(l, v, buf);
    if (l.is(v, l.t_number)) return tables.formatNumber(number(l, v).?, buf);
    if (l.is(v, l.t_bool)) return if (l.cf.CFBooleanGetValue(v) != 0) "true" else "false";
    return "";
}

/// Unpacks an AXValueRef (CGPoint, CGSize) into `out`, only when it holds
/// that type, so a larger struct (CGRect) is never written into `out`.
fn axValue(l: *const Lib, r: ?Ref, kind: u32, out: *anyopaque) bool {
    const v = r orelse return false;
    return l.is(v, l.t_value) and l.ax.AXValueGetType(v) == kind and l.ax.AXValueGetValue(v, kind, out) != 0;
}

/// `r` when it is an AXUIElementRef (borrowed).
fn elementOf(l: *const Lib, r: ?Ref) ?Ref {
    const v = r orelse return null;
    return if (l.is(v, l.t_element)) v else null;
}

/// Copies one attribute; the caller releases the result.
fn copy(l: *const Lib, el: Ref, attr: N) ?Ref {
    var v: ?Ref = null;
    if (l.ax.AXUIElementCopyAttributeValue(el, l.nm(attr), &v) != 0) return null;
    return v;
}

/// Copies an attribute that holds an element; the caller releases it.
fn copyElement(l: *const Lib, el: Ref, attr: N) ?Ref {
    const v = copy(l, el, attr) orelse return null;
    if (l.is(v, l.t_element)) return v;
    l.release(v);
    return null;
}

fn copyText(l: *const Lib, el: Ref, attr: N, buf: []u8) []const u8 {
    const v = copy(l, el, attr) orelse return "";
    defer l.release(v);
    return text(l, v, buf);
}

fn copyFlag(l: *const Lib, el: Ref, attr: N) ?bool {
    const v = copy(l, el, attr) orelse return null;
    defer l.release(v);
    return flag(l, v);
}

fn settable(l: *const Lib, el: Ref, attr: N) bool {
    var b: Boolean = 0;
    return l.ax.AXUIElementIsAttributeSettable(el, l.nm(attr), &b) == 0 and b != 0;
}

/// The values of one CopyMultipleAttributeValues call, indexed by `N`. A
/// failed attribute comes back as an AXValue of kAXValueAXErrorType and
/// reads as null.
const Attrs = struct {
    l: *const Lib,
    arr: Ref,
    len: CFIndex,

    fn get(a: Attrs, k: N) ?Ref {
        const i: CFIndex = @backingInt(k);
        if (i >= a.len) return null;
        const v = a.l.cf.CFArrayGetValueAtIndex(a.arr, i) orelse return null;
        if (a.l.is(v, a.l.t_value) and a.l.ax.AXValueGetType(v) == kAXValueAXErrorType) return null;
        return v;
    }
};

// ---- Capture ----

pub fn capture(b: *dom.Builder, opts: backend.CaptureOptions) Error!void {
    return captureWith(try lib(), b, opts);
}

fn captureWith(l: *const Lib, b: *dom.Builder, opts: backend.CaptureOptions) Error!void {
    if (l.ax.AXIsProcessTrusted() == 0) return error.PermissionDenied;
    var owner_buf: [128]u8 = undefined;
    var name_buf: [256]u8 = undefined;
    const target = try appElement(l, opts.app, &owner_buf);
    const app = target.el;
    defer l.release(app);
    _ = l.ax.AXUIElementSetMessagingTimeout(app, timeout_read);
    var pid: i32 = 0;
    _ = l.ax.AXUIElementGetPid(app, &pid);
    enableWebTree(l, app, pid);

    const snap = b.snap;
    snap.backend = name;
    snap.pid = pid;
    // Masking sensitive apps keys on this name, so it must not come back
    // empty because one read timed out: fall back to the window owner's name.
    var app_name = copyText(l, app, .AXTitle, &name_buf);
    if (app_name.len == 0) app_name = target.name;
    if (app_name.len == 0) app_name = if (windowOwner(l, .{ .pid = pid }, &name_buf)) |o| o.name else "";
    // These names are localized ("Schlüsselbundverwaltung"); the executable
    // name is not, so a sensitive app is still masked on any language.
    var exe_buf: [4096]u8 = undefined;
    snap.app = try snap.allocator().dupe(u8, tables.maskName(app_name, exePath(l, pid, &exe_buf)));

    // An app with no window (Finder over the desktop) shows only its menus.
    const win = frontWindow(l, app);
    defer if (win) |x| l.release(x);
    snap.screen = windowScreen(l, win);
    const all = desktop(l);
    var w: Walker = .{
        .l = l,
        .b = b,
        .visible_only = opts.visible_only,
        .max_depth = @min(opts.max_depth, 48),
        .desktop = all,
        .clip = all,
        .max_visits = b.max_nodes * 6 + 200,
        .deadline = nowNs() +| deadlineMs(opts) *| std.time.ns_per_ms,
    };
    defer {
        // A read that timed out dropped that element's subtree.
        if (w.timeouts > 0) markPartial(snap);
        // The read budget grows with `max_nodes`: report it as the node
        // budget, so the engine may read again with more.
        if (w.visits > w.max_visits) b.max_nodes = snap.nodes.items.len;
    }
    w.menus(app, win) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Full, error.Stop => return markPartial(snap),
    };
    const first = snap.nodes.items.len;
    w.visit(win orelse return, null, 0, 0, false, false) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Full, error.Stop => markPartial(snap),
    };
    // The window's title was read with its other attributes.
    if (snap.nodes.items.len > first and snap.nodes.items[first].role != .group) {
        snap.window = snap.nodes.items[first].name;
    }
}

/// The capture's wall-clock budget: `deadline_ms` when the request has one.
fn deadlineMs(opts: backend.CaptureOptions) u64 {
    if (@hasField(backend.CaptureOptions, "deadline_ms")) {
        const v = opts.deadline_ms;
        const n: u64 = if (@typeInfo(@TypeOf(v)) == .optional) v orelse 0 else v;
        if (n > 0) return n;
    }
    return default_deadline_ms;
}

fn nowNs() u64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(u64, @intCast(ts.sec)) *% std.time.ns_per_s +% @as(u64, @intCast(ts.nsec));
}

/// A walk cut short by its deadline or budget: the tree may lack elements,
/// so no match in it can be called unique.
fn markPartial(s: *dom.Snapshot) void {
    if (@hasField(dom.Snapshot, "complete")) s.complete = false;
}

const Target = struct { el: Ref, name: []const u8 = "" };

/// The app to read: the one named by `wanted`, else the focused app. When
/// Vouy itself is focused (the user is talking to it), the app behind it.
/// `name` is the owner name when it was looked up, written to `buf`.
fn appElement(l: *const Lib, wanted: []const u8, buf: []u8) Error!Target {
    const self_pid: i32 = std.c.getpid();
    if (wanted.len == 0) if (copyElement(l, l.system, .AXFocusedApplication)) |app| {
        var pid: i32 = 0;
        if (l.ax.AXUIElementGetPid(app, &pid) != 0 or pid != self_pid) return .{ .el = app };
        l.release(app);
    };
    const m: Match = if (wanted.len > 0) .{ .name = wanted } else .{ .not_pid = self_pid };
    const o = windowOwner(l, m, buf) orelse return error.NotFound;
    return .{ .el = l.ax.AXUIElementCreateApplication(o.pid) orelse return error.NotFound, .name = o.name };
}

const Match = union(enum) { name: []const u8, pid: i32, not_pid: i32 };
const Owner = struct { pid: i32, name: []const u8 };

/// The owner of the frontmost normal (layer 0) window that matches `m`: an
/// owner name containing the text (case-insensitive), a pid, or any pid but
/// the given one. Its name is written to `buf`. Needs no AppKit and no
/// Screen Recording: owner names and pids are public. Except for `not_pid`,
/// hidden windows are searched too, after the on-screen ones.
fn windowOwner(l: *const Lib, m: Match, buf: []u8) ?Owner {
    const passes = [_]u32{
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements,
        kCGWindowListExcludeDesktopElements,
    };
    for (passes, 0..) |opt, pass| {
        if (pass == 1 and m == .not_pid) break;
        const list = l.cg.CGWindowListCopyWindowInfo(opt, 0) orelse continue;
        defer l.release(list);
        const n = l.cf.CFArrayGetCount(list);
        var i: CFIndex = 0;
        while (i < n) : (i += 1) {
            const d = l.cf.CFArrayGetValueAtIndex(list, i) orelse continue;
            if ((number(l, l.cf.CFDictionaryGetValue(d, l.cg.kCGWindowLayer.*)) orelse 1) != 0) continue;
            const pid_f = number(l, l.cf.CFDictionaryGetValue(d, l.cg.kCGWindowOwnerPID.*)) orelse continue;
            if (!(pid_f >= 1 and pid_f <= std.math.maxInt(i32))) continue;
            const pid: i32 = @intFromFloat(pid_f);
            const owner = text(l, l.cf.CFDictionaryGetValue(d, l.cg.kCGWindowOwnerName.*), buf);
            const hit = switch (m) {
                .name => |s| std.ascii.findIgnoreCase(owner, s) != null,
                .pid => |p| pid == p,
                .not_pid => |p| pid != p,
            };
            if (hit) return .{ .pid = pid, .name = owner };
        }
    }
    return null;
}

/// The app's focused window, else its main window, else its first window.
fn frontWindow(l: *const Lib, app: Ref) ?Ref {
    if (copyElement(l, app, .AXFocusedWindow)) |w| return w;
    if (copyElement(l, app, .AXMainWindow)) |w| return w;
    const wins = copy(l, app, .AXWindows) orelse return null;
    defer l.release(wins);
    if (!l.is(wins, l.t_array) or l.cf.CFArrayGetCount(wins) == 0) return null;
    const w = elementOf(l, l.cf.CFArrayGetValueAtIndex(wins, 0)) orelse return null;
    return l.cf.CFRetain(w);
}

var web_tree_pid: i32 = 0;

/// Chromium and Electron build their accessibility tree only for assistive
/// apps. AXManualAccessibility asks for it without the window side effects of
/// AXEnhancedUserInterface; other apps ignore it. Set once per app.
fn enableWebTree(l: *const Lib, app: Ref, pid: i32) void {
    if (pid == web_tree_pid) return;
    web_tree_pid = pid;
    _ = l.ax.AXUIElementSetAttributeValue(app, l.nm(.AXManualAccessibility), l.cf.kCFBooleanTrue.*);
}

/// The union of all active displays, in global points (top-left origin).
fn desktop(l: *const Lib) dom.Rect {
    var ids: [16]u32 = undefined;
    var n: u32 = 0;
    if (l.cg.CGGetActiveDisplayList(ids.len, &ids, &n) != 0 or n == 0) {
        return rectOf(l.cg.CGDisplayBounds(l.cg.CGMainDisplayID()));
    }
    var u = rectOf(l.cg.CGDisplayBounds(ids[0]));
    for (ids[1..@min(n, ids.len)]) |id| u = tables.unionRect(u, rectOf(l.cg.CGDisplayBounds(id)));
    return u;
}

/// The executable path of `pid`, or "" when libproc cannot tell.
fn exePath(l: *const Lib, pid: i32, buf: *[4096]u8) []const u8 {
    const p = l.proc orelse return "";
    if (pid <= 0) return "";
    const n = p.proc_pidpath(pid, buf, buf.len);
    if (n <= 0) return "";
    return buf[0..@min(@as(usize, @intCast(n)), buf.len)];
}

/// The display the window is on (most of it), else the main display. Input
/// and batch points are checked against `snap.screen`, so a window on a
/// second display needs that display.
fn windowScreen(l: *const Lib, win: ?Ref) dom.Rect {
    const main = rectOf(l.cg.CGDisplayBounds(l.cg.CGMainDisplayID()));
    const w = win orelse return main;
    var frame: ?dom.Rect = null;
    if (copy(l, w, .AXPosition)) |pv| {
        defer l.release(pv);
        if (copy(l, w, .AXSize)) |sv| {
            defer l.release(sv);
            var pos: CGPoint = undefined;
            var size: CGSize = undefined;
            if (axValue(l, pv, kAXValueCGPointType, &pos) and axValue(l, sv, kAXValueCGSizeType, &size))
                frame = .{ .x = tables.px(pos.x), .y = tables.px(pos.y), .w = tables.px(size.width), .h = tables.px(size.height) };
        }
    }
    var ids: [16]u32 = undefined;
    var n: u32 = 0;
    if (l.cg.CGGetActiveDisplayList(ids.len, &ids, &n) != 0) return main;
    var rects: [16]dom.Rect = undefined;
    const count = @min(n, ids.len);
    for (ids[0..count], rects[0..count]) |id, *r| r.* = rectOf(l.cg.CGDisplayBounds(id));
    return tables.displayFor(frame, rects[0..count], main);
}

fn rectOf(r: CGRect) dom.Rect {
    return .{ .x = tables.px(r.origin.x), .y = tables.px(r.origin.y), .w = tables.px(r.size.width), .h = tables.px(r.size.height) };
}

const Walker = struct {
    l: *const Lib,
    b: *dom.Builder,
    visible_only: bool,
    max_depth: u8,
    /// The union of the displays.
    desktop: dom.Rect,
    /// Elements entirely outside are offscreen. The displays, narrowed to the
    /// window frame inside the window and widened back for menus and popovers,
    /// which can hang outside it.
    clip: dom.Rect,
    timeouts: u8 = 0,
    /// Elements read so far, and the most to read. Walked-through wrappers do
    /// not spend the node budget, so this bounds the round trips instead.
    visits: usize = 0,
    max_visits: usize,
    /// Monotonic time (ns) at which the walk stops.
    deadline: u64,

    const WalkError = error{ OutOfMemory, Full, Stop };

    /// Open context menus are children of the application, not of a window.
    /// While one is up it is what the user is looking at, so it goes first.
    fn menus(w: *Walker, app: Ref, win: ?Ref) WalkError!void {
        const l = w.l;
        const kids = copy(l, app, .AXChildren) orelse return;
        defer l.release(kids);
        if (!l.is(kids, l.t_array)) return;
        const n = @min(l.cf.CFArrayGetCount(kids), 16);
        var i: CFIndex = 0;
        while (i < n) : (i += 1) {
            const c = elementOf(l, l.cf.CFArrayGetValueAtIndex(kids, i)) orelse continue;
            if (win) |x| if (l.cf.CFEqual(c, x) != 0) continue;
            var buf: [16]u8 = undefined;
            if (!std.mem.eql(u8, copyText(l, c, .AXRole, &buf), "AXMenu")) continue;
            try w.visit(c, null, 0, 1, false, false);
        }
    }

    /// Adds `el` and its subtree. `depth` is the depth `el` gets if it is
    /// added; `level` is its depth in the AX tree, for `max_depth`. `big`
    /// marks the content of a scroll area, which can be a table with
    /// thousands of rows, so its children are not part of the batch read.
    fn visit(w: *Walker, el: Ref, parent: ?u32, depth: u8, level: u8, in_web_above: bool, big: bool) WalkError!void {
        const l = w.l;
        w.visits += 1;
        if (w.visits > w.max_visits or nowNs() > w.deadline) return error.Stop;
        var out: ?Ref = null;
        const err = l.ax.AXUIElementCopyMultipleAttributeValues(el, if (big) l.fetch_lite else l.fetch, 0, &out);
        if (err == kAXErrorCannotComplete) {
            w.timeouts += 1;
            if (w.timeouts >= max_timeouts) return error.Stop;
        }
        if (err != 0) return;
        const vals = out orelse return;
        defer l.release(vals);
        const a: Attrs = .{ .l = l, .arr = vals, .len = l.cf.CFArrayGetCount(vals) };
        var own_kids: ?Ref = null;
        defer if (own_kids) |k| l.release(k);

        var role_buf: [64]u8 = undefined;
        var sub_buf: [64]u8 = undefined;
        const raw = text(l, a.get(.AXRole), &role_buf);
        const sub = text(l, a.get(.AXSubrole), &sub_buf);
        // Columns repeat the cells their rows already hold.
        if (std.mem.eql(u8, raw, "AXColumn")) return;
        const role = tables.roleFor(raw, sub);
        const in_web = in_web_above or role == .webarea;
        const scroller = std.mem.eql(u8, raw, "AXScrollArea");
        const saved_clip = w.clip;
        defer w.clip = saved_clip;
        if (role == .menu or role == .dialog) w.clip = w.desktop;

        var node: dom.Node = .{ .parent = parent, .depth = depth, .role = role };
        var pos: CGPoint = undefined;
        var size: CGSize = undefined;
        if (axValue(l, a.get(.AXPosition), kAXValueCGPointType, &pos) and
            axValue(l, a.get(.AXSize), kAXValueCGSizeType, &size))
        {
            node.bounds = .{ .x = tables.px(pos.x), .y = tables.px(pos.y), .w = tables.px(size.width), .h = tables.px(size.height) };
            if (level == 0) {
                if (tables.intersect(w.clip, node.bounds)) |c| w.clip = c;
            } else if (node.bounds.isEmpty() or tables.intersect(w.clip, node.bounds) == null) {
                if (w.visible_only) {
                    // Zero-sized wrappers can still hold visible children.
                    if (node.bounds.isEmpty()) return w.walk(w.children(el, a, big, &own_kids), parent, depth, level, in_web, scroller);
                    return;
                }
                node.states.offscreen = true;
            }
        }

        var title_buf: [256]u8 = undefined;
        var desc_buf: [256]u8 = undefined;
        var value_buf: [256]u8 = undefined;
        var label_buf: [256]u8 = undefined;
        node.name = text(l, a.get(.AXTitle), &title_buf);
        node.description = text(l, a.get(.AXDescription), &desc_buf);
        if (node.description.len == 0) node.description = text(l, a.get(.AXHelp), &desc_buf);
        if (node.description.len == 0) node.description = text(l, a.get(.AXPlaceholderValue), &desc_buf);
        node.states.password = tables.isPassword(raw, sub);
        const value = a.get(.AXValue);
        if (!node.states.password) node.value = valueText(l, value, &value_buf);

        switch (role) {
            // Static text keeps its words in AXValue; show them as the name.
            // A web heading's AXValue is its level, a number: drop it.
            .text, .heading => if (value == null or !l.is(value.?, l.t_string)) {
                node.value = "";
            } else if (node.name.len == 0) {
                node.name = node.value;
                node.value = "";
            },
            .checkbox, .switch_, .radio => if (number(l, value)) |v| {
                node.states.checked = v == 1;
                node.value = if (v == 0 or v == 1) "" else "mixed";
            },
            .tab => if (number(l, value)) |v| {
                node.states.selected = v != 0;
                node.value = "";
            },
            else => {},
        }
        // Web links and buttons repeat their words in a static text child.
        if (role == .text and node.name.len > 0) if (parent) |p| {
            if (std.mem.eql(u8, w.b.snap.nodes.items[p].label(), dom.truncateUtf8(node.name, w.b.max_text))) return;
        };
        if (std.mem.eql(u8, raw, "AXDisclosureTriangle")) {
            node.actions.expand = true;
            if (number(l, value)) |v| {
                node.states.expanded = v != 0;
                node.value = "";
            }
        }
        // Form controls are often labelled by a separate text element.
        if (node.name.len == 0 and node.description.len == 0 and tables.wantsLabel(role)) {
            if (elementOf(l, a.get(.AXTitleUIElement))) |te| {
                node.name = copyText(l, te, .AXValue, &label_buf);
                if (node.name.len == 0) node.name = copyText(l, te, .AXTitle, &label_buf);
            }
        }

        if (!(flag(l, a.get(.AXEnabled)) orelse true)) node.states.disabled = true;
        if (flag(l, a.get(.AXFocused)) orelse false) node.states.focused = true;
        const selected = flag(l, a.get(.AXSelected));
        if (selected orelse false) node.states.selected = true;
        if (flag(l, a.get(.AXExpanded)) orelse flag(l, a.get(.AXDisclosing))) |e| {
            node.states.expanded = e;
            node.actions.expand = true;
        }

        // Web links, buttons and form controls always take AXPress, and web
        // content has hundreds of them: save the round trip there.
        if (in_web and tables.alwaysPress(role)) {
            node.actions.press = true;
        } else if (tables.wantsActions(role)) {
            w.readActions(el, &node.actions, in_web);
        }
        switch (role) {
            .checkbox, .switch_ => node.actions.toggle = node.actions.press,
            .radio, .tab => node.actions.select = node.actions.press,
            .row, .listitem, .treeitem, .cell => node.actions.select = selected != null,
            .textbox, .combobox, .slider, .spinbutton => {
                const typed = role == .textbox or role == .combobox;
                if (settable(l, el, .AXValue)) {
                    node.actions.set_value = true;
                    node.states.editable = typed;
                }
                if (typed and settable(l, el, .AXFocused)) node.actions.focus = true;
            },
            else => {},
        }

        // Empty layout groups are dropped by pruning anyway; skip them here
        // so they spend neither the node budget nor a retained handle.
        if (level > 0 and role.isLayout() and node.name.len == 0 and node.value.len == 0 and
            node.description.len == 0 and !node.actions.any())
        {
            return w.walk(w.children(el, a, big, &own_kids), parent, depth, level, in_web, scroller);
        }

        if (role == .other) node.raw_role = tables.stripAx(raw);
        const idx = try w.b.add(node);
        w.b.snap.nodes.items[idx].handle = @intFromPtr(l.cf.CFRetain(el));
        if (tables.isLeaf(role)) return;
        if (w.visible_only and !in_web and (role == .table or role == .tree or role == .list)) {
            if (try w.walkVisible(el, role, idx, depth +| 1, level, in_web)) return;
        }
        return w.walk(w.children(el, a, big, &own_kids), idx, depth +| 1, level, in_web, scroller);
    }

    /// The children to walk: from the batch or, for a `big` element, a read
    /// of their own capped at the visits left, stored in `own` for the
    /// caller to release.
    fn children(w: *Walker, el: Ref, a: Attrs, big: bool, own: *?Ref) ?Ref {
        if (!big) return a.get(.AXChildren);
        const l = w.l;
        const cap: CFIndex = @intCast(@max(w.max_visits -| w.visits, 1));
        const err = l.ax.AXUIElementCopyAttributeValues(el, l.nm(.AXChildren), 0, cap, own);
        if (err != 0) own.* = if (err == kAXErrorCannotComplete) null else copy(l, el, .AXChildren);
        return own.*;
    }

    fn walk(w: *Walker, kids_arr: ?Ref, parent: ?u32, depth: u8, level: u8, in_web: bool, big: bool) WalkError!void {
        const l = w.l;
        const arr = kids_arr orelse return;
        if (!l.is(arr, l.t_array) or level >= w.max_depth) return;
        const n = l.cf.CFArrayGetCount(arr);
        var i: CFIndex = 0;
        while (i < n) : (i += 1) {
            const c = elementOf(l, l.cf.CFArrayGetValueAtIndex(arr, i)) orelse continue;
            try w.visit(c, parent, depth, level + 1, in_web, big);
        }
    }

    /// Tables and outlines can hold thousands of rows: walk the header and
    /// the visible rows only. Returns false to walk all children instead.
    fn walkVisible(w: *Walker, el: Ref, role: dom.Role, parent: u32, depth: u8, level: u8, in_web: bool) WalkError!bool {
        const l = w.l;
        const rows = copy(l, el, if (role == .list) .AXVisibleChildren else .AXVisibleRows) orelse return false;
        defer l.release(rows);
        if (!l.is(rows, l.t_array) or l.cf.CFArrayGetCount(rows) == 0) return false;
        if (role != .list and level < w.max_depth) {
            if (copyElement(l, el, .AXHeader)) |h| {
                defer l.release(h);
                try w.visit(h, parent, depth, level + 1, in_web, false);
            }
        }
        try w.walk(rows, parent, depth, level, in_web, false);
        return true;
    }

    /// AXPress or AXPick means press. Web content offers AXShowMenu and
    /// AXScrollToVisible on every element, so they are listed only outside it.
    fn readActions(w: *Walker, el: Ref, acts: *dom.Actions, in_web: bool) void {
        const l = w.l;
        var out: ?Ref = null;
        if (l.ax.AXUIElementCopyActionNames(el, &out) != 0) return;
        const names = out orelse return;
        defer l.release(names);
        const n = l.cf.CFArrayGetCount(names);
        var i: CFIndex = 0;
        while (i < n) : (i += 1) {
            const s = l.cf.CFArrayGetValueAtIndex(names, i) orelse continue;
            if (eq(l, s, .AXPress) or eq(l, s, .AXPick)) {
                acts.press = true;
            } else if (!in_web and eq(l, s, .AXShowMenu)) {
                acts.menu = true;
            } else if (!in_web and eq(l, s, .AXScrollToVisible)) {
                acts.scroll = true;
            }
        }
    }
};

fn eq(l: *const Lib, s: Ref, n: N) bool {
    return l.cf.CFEqual(s, l.nm(n)) != 0;
}

// ---- Actions ----

pub fn perform(handle: usize, action: backend.Action, value: []const u8) Error!void {
    const l = try lib();
    if (handle == 0) return error.NotFound;
    const el: Ref = @ptrFromInt(handle);
    // Per element, so reads of other elements keep the short timeout.
    _ = l.ax.AXUIElementSetMessagingTimeout(el, timeout_act);
    switch (action) {
        .press, .toggle => try press(l, el),
        .show_menu => try act(l, el, .AXShowMenu),
        .scroll_into_view => try act(l, el, .AXScrollToVisible),
        .set_value => try setValue(l, el, value),
        .focus => {
            // Keyboard focus only counts in the frontmost app.
            activate(l, el);
            setFlag(l, el, .AXFocused, true) catch |e| {
                if (e != error.ActionFailed) return e;
                try act(l, el, .AXRaise);
            };
        },
        .select => setFlag(l, el, .AXSelected, true) catch |e| {
            if (e != error.ActionFailed) return e;
            try press(l, el);
        },
        .expand, .collapse => {
            const on = action == .expand;
            setFlag(l, el, .AXExpanded, on) catch |e| {
                if (e != error.ActionFailed) return e;
                setFlag(l, el, .AXDisclosing, on) catch |e2| {
                    if (e2 != error.ActionFailed) return e2;
                    // A read-only state or a disclosure triangle: press it,
                    // unless it is already where it should be.
                    const cur = copyFlag(l, el, .AXExpanded) orelse copyFlag(l, el, .AXValue);
                    if (cur) |c| if (c == on) return;
                    try press(l, el);
                };
            };
        },
    }
}

/// AXPress, or AXPick for items that only offer it. Not AXConfirm: on a text
/// field that is Return, which could submit a form the caller only meant to
/// click into; failing lets the engine click instead.
fn press(l: *const Lib, el: Ref) Error!void {
    const err = l.ax.AXUIElementPerformAction(el, l.nm(.AXPress));
    if (err != kAXErrorActionUnsupported) return actResult(err);
    return act(l, el, .AXPick);
}

fn act(l: *const Lib, el: Ref, n: N) Error!void {
    return actResult(l.ax.AXUIElementPerformAction(el, l.nm(n)));
}

/// An action whose reply timed out was still delivered: that is what happens
/// when it opens a modal dialog, a sheet or a context menu, which keep the
/// app from answering until they close.
fn actResult(err: AXError) Error!void {
    if (err == kAXErrorCannotComplete) return;
    return axCheck(err);
}

fn axCheck(err: AXError) Error!void {
    return switch (err) {
        0 => {},
        kAXErrorAPIDisabled => error.PermissionDenied,
        kAXErrorInvalidUIElement => error.NotFound,
        else => error.ActionFailed,
    };
}

fn setFlag(l: *const Lib, el: Ref, attr: N, on: bool) Error!void {
    const v = if (on) l.cf.kCFBooleanTrue.* else l.cf.kCFBooleanFalse.*;
    return axCheck(l.ax.AXUIElementSetAttributeValue(el, l.nm(attr), v));
}

/// Sets AXValue as a CFNumber for numeric controls (sliders, steppers,
/// checkboxes) and as a CFString otherwise.
fn setValue(l: *const Lib, el: Ref, value: []const u8) Error!void {
    var role_buf: [64]u8 = undefined;
    var v: ?Ref = null;
    if (tables.isNumericRole(copyText(l, el, .AXRole, &role_buf))) {
        // parseFloat also takes "nan" and "inf", which no control wants.
        if (std.fmt.parseFloat(f64, std.mem.trim(u8, value, " ")) catch null) |d| if (std.math.isFinite(d)) {
            v = l.cf.CFNumberCreate(null, kCFNumberDoubleType, &d);
        };
    }
    if (v == null) v = l.cf.CFStringCreateWithBytes(null, value.ptr, @intCast(value.len), kCFStringEncodingUTF8, 0);
    const cf = v orelse return error.ActionFailed;
    defer l.release(cf);
    return axCheck(l.ax.AXUIElementSetAttributeValue(el, l.nm(.AXValue), cf));
}

/// Brings the element's app to the front; failures are ignored.
fn activate(l: *const Lib, el: Ref) void {
    var pid: i32 = 0;
    if (l.ax.AXUIElementGetPid(el, &pid) != 0) return;
    const app = l.ax.AXUIElementCreateApplication(pid) orelse return;
    defer l.release(app);
    _ = l.ax.AXUIElementSetAttributeValue(app, l.nm(.AXFrontmost), l.cf.kCFBooleanTrue.*);
}

/// The element's AXValue as text, to check a `set_value`; null when it has
/// none.
pub fn readValue(handle: usize, buf: []u8) ?[]const u8 {
    const l = lib() catch return null;
    if (handle == 0) return null;
    const v = copy(l, @ptrFromInt(handle), .AXValue) orelse return null;
    defer l.release(v);
    if (!l.is(v, l.t_string) and !l.is(v, l.t_number)) return null;
    return valueText(l, v, buf);
}

pub fn releaseHandle(handle: usize) void {
    if (handle == 0) return;
    switch (state) {
        .ready => |*l| l.release(@ptrFromInt(handle)),
        else => {},
    }
}

// ---- Input ----

pub fn input(ev: backend.InputEvent) Error!void {
    const l = try lib();
    if (!canPost(l)) return error.PermissionDenied;
    switch (ev) {
        .move => |m| try mouse(l, kCGEventMouseMoved, m.x, m.y, kCGMouseButtonLeft, 0),
        .click => |c| {
            const down: u32, const up: u32, const button: u32 = switch (c.button) {
                .left => .{ kCGEventLeftMouseDown, kCGEventLeftMouseUp, kCGMouseButtonLeft },
                .right => .{ kCGEventRightMouseDown, kCGEventRightMouseUp, kCGMouseButtonRight },
                .middle => .{ kCGEventOtherMouseDown, kCGEventOtherMouseUp, kCGMouseButtonCenter },
            };
            try mouse(l, kCGEventMouseMoved, c.x, c.y, kCGMouseButtonLeft, 0);
            // The click state makes the second click of a pair a double click.
            const count = std.math.clamp(c.count, 1, 3);
            var i: u8 = 1;
            while (i <= count) : (i += 1) {
                try mouse(l, down, c.x, c.y, button, i);
                try mouse(l, up, c.x, c.y, button, i);
            }
        },
        .drag => |d| {
            const steps = 12;
            try mouse(l, kCGEventMouseMoved, d.x, d.y, kCGMouseButtonLeft, 0);
            try mouse(l, kCGEventLeftMouseDown, d.x, d.y, kCGMouseButtonLeft, 1);
            pause(30);
            for (1..steps + 1) |s| {
                const x = tables.lerp(d.x, d.to_x, s, steps);
                const y = tables.lerp(d.y, d.to_y, s, steps);
                try mouse(l, kCGEventLeftMouseDragged, x, y, kCGMouseButtonLeft, 1);
                pause(8);
            }
            try mouse(l, kCGEventLeftMouseUp, d.to_x, d.to_y, kCGMouseButtonLeft, 1);
        },
        .scroll => |s| try scroll(l, s.x, s.y, s.dx, s.dy),
        .key => |k| try keyCombo(l, k.key, k.mods),
        .text => |t| try typeText(l, t),
    }
}

/// Tags an event as Vouy's and posts it to the HID tap.
fn postTagged(l: *const Lib, e: Ref) void {
    l.cg.CGEventSetIntegerValueField(e, kCGEventSourceUserData, input_tag);
    l.cg.CGEventPost(kCGHIDEventTap, e);
}

fn point(x: i32, y: i32) CGPoint {
    return .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
}

fn mouse(l: *const Lib, kind: u32, x: i32, y: i32, button: u32, clicks: u8) Error!void {
    const e = l.cg.CGEventCreateMouseEvent(l.source, kind, point(x, y), button) orelse return error.ActionFailed;
    defer l.release(e);
    if (clicks > 0) l.cg.CGEventSetIntegerValueField(e, kCGMouseEventClickState, clicks);
    postTagged(l, e);
}

/// Wheel events go to the window under the pointer, so the pointer moves
/// there first. In wheel lines, positive `dy` scrolls up and positive `dx`
/// scrolls right (`backend.InputEvent.scroll`); CGEvent's horizontal wheel
/// is positive to the left, so `dx` is negated. Big amounts go out 10
/// lines at a time because some apps cap what one event can move.
fn scroll(l: *const Lib, x: i32, y: i32, dx: i32, dy: i32) Error!void {
    try mouse(l, kCGEventMouseMoved, x, y, kCGMouseButtonLeft, 0);
    var rx: i64 = -@as(i64, dx);
    var ry: i64 = dy;
    var n: u8 = 0;
    while ((rx != 0 or ry != 0) and n < 50) : (n += 1) {
        const sx = std.math.clamp(rx, -10, 10);
        const sy = std.math.clamp(ry, -10, 10);
        rx -= sx;
        ry -= sy;
        const e = l.cg.CGEventCreateScrollWheelEvent2(l.source, kCGScrollEventUnitLine, 2, @intCast(sy), @intCast(sx), 0) orelse return error.ActionFailed;
        defer l.release(e);
        l.cg.CGEventSetLocation(e, point(x, y));
        postTagged(l, e);
        if (rx != 0 or ry != 0) pause(10);
    }
}

/// Presses a key with modifiers: each modifier key goes down (with the flags
/// held so far), then the key, then the modifiers come up in reverse. Apps
/// that watch modifier keys (Cmd+Tab) and apps that read flags both see it.
fn keyCombo(l: *const Lib, key_name: []const u8, mods: backend.Modifiers) Error!void {
    const k = tables.keyFor(key_name) orelse {
        // One character outside the ANSI layout ("é", "€") is typed instead,
        // but not under Command, Control or Option: that is a shortcut, and
        // typing the bare character would insert it.
        if (key_name.len == 0 or mods.super or mods.ctrl or mods.alt) return error.ActionFailed;
        const len = std.unicode.utf8ByteSequenceLength(key_name[0]) catch 0;
        if (len == key_name.len) return typeText(l, key_name);
        return error.ActionFailed;
    };
    // A character key under Command, Control or Option is a shortcut, and
    // apps read it through the active layout: the ANSI key code of "a" is
    // Cmd+Q on AZERTY. Refuse where the layout may move the key. Checked on
    // the resolved key code, so no spelling of a key name gets past it.
    if (mods.super or mods.ctrl or mods.alt) if (tables.shortcutChar(key_name, k)) |c| {
        var id_buf: [128]u8 = undefined;
        if (!tables.shortcutSafe(layoutId(l, &id_buf), c)) return error.Unsupported;
    };
    var m = mods;
    if (k.shift) m.shift = true;
    var held: [4]tables.ModKey = undefined;
    const n = tables.modKeys(m, &held);
    var flags: u64 = 0;
    var ok = true;
    for (held[0..n]) |h| {
        flags |= h.flag;
        ok = key(l, h.code, true, flags) and ok;
    }
    const own = flags | tables.keyFlags(k.code);
    ok = key(l, k.code, true, own) and ok;
    ok = key(l, k.code, false, own) and ok;
    var i = n;
    while (i > 0) {
        i -= 1;
        flags &= ~held[i].flag;
        ok = key(l, held[i].code, false, flags) and ok;
    }
    if (!ok) return error.ActionFailed;
}

/// The id of the active keyboard layout ("com.apple.keylayout.French"), or
/// null when it cannot be read. Text Input Sources would be exact but must run
/// on the main thread on recent macOS; the HIToolbox preference is readable
/// from any thread.
fn layoutId(l: *const Lib, buf: []u8) ?[]const u8 {
    const copyValue = l.cf.CFPreferencesCopyAppValue orelse return null;
    const domain = l.cf.CFStringCreateWithCString(null, "com.apple.HIToolbox", kCFStringEncodingUTF8) orelse return null;
    defer l.release(domain);
    const k = l.cf.CFStringCreateWithCString(null, "AppleCurrentKeyboardLayoutInputSourceID", kCFStringEncodingUTF8) orelse return null;
    defer l.release(k);
    if (l.cf.CFPreferencesAppSynchronize) |sync| _ = sync(domain);
    const v = copyValue(k, domain) orelse return null;
    defer l.release(v);
    const id = text(l, v, buf);
    return if (id.len == 0) null else id;
}

fn key(l: *const Lib, code: u16, down: bool, flags: u64) bool {
    const e = l.cg.CGEventCreateKeyboardEvent(l.source, code, down) orelse return false;
    defer l.release(e);
    l.cg.CGEventSetFlags(e, flags);
    postTagged(l, e);
    return true;
}

/// Types Unicode text as key events carrying strings, at most 20 UTF-16
/// units each. Newlines and tabs are sent as Return and Tab keys, which apps
/// handle more reliably than the characters.
fn typeText(l: *const Lib, s: []const u8) Error!void {
    const view = std.unicode.Utf8View.init(s) catch return error.ActionFailed;
    var it = view.iterator();
    var units: [max_units]u16 = undefined;
    var n: usize = 0;
    var prev: u21 = 0;
    while (it.nextCodepoint()) |cp| : (prev = cp) {
        if (cp == '\n' or cp == '\r' or cp == '\t') {
            try sendText(l, units[0..n]);
            n = 0;
            if (cp == '\n' and prev == '\r') continue;
            const code: u16 = if (cp == '\t') 0x30 else 0x24;
            if (!key(l, code, true, 0) or !key(l, code, false, 0)) return error.ActionFailed;
            continue;
        }
        const need: usize = if (cp >= 0x10000) 2 else 1;
        if (n + need > units.len) {
            try sendText(l, units[0..n]);
            n = 0;
        }
        if (need == 2) {
            const v = cp - 0x10000;
            units[n] = @intCast(0xD800 + (v >> 10));
            units[n + 1] = @intCast(0xDC00 + (v & 0x3FF));
        } else {
            units[n] = @intCast(cp);
        }
        n += need;
    }
    try sendText(l, units[0..n]);
}

fn sendText(l: *const Lib, units: []const u16) Error!void {
    if (units.len == 0) return;
    for ([_]bool{ true, false }) |down| {
        const e = l.cg.CGEventCreateKeyboardEvent(l.source, 0, down) orelse return error.ActionFailed;
        defer l.release(e);
        l.cg.CGEventSetFlags(e, 0);
        l.cg.CGEventKeyboardSetUnicodeString(e, @intCast(units.len), units.ptr);
        postTagged(l, e);
    }
    pause(2);
}

fn pause(ms: u32) void {
    const ts: std.c.timespec = .{ .sec = 0, .nsec = @intCast(@as(u64, ms) * 1_000_000) };
    _ = std.c.nanosleep(&ts, null);
}

// ---- Launching ----

pub fn openApp(name_or_path: []const u8) Error!void {
    return runOpen(true, std.mem.trim(u8, name_or_path, " \t\r\n"));
}

pub fn openUrl(url: []const u8) Error!void {
    const u = std.mem.trim(u8, url, " \t\r\n");
    if (!tables.safeUrl(u)) return error.ActionFailed;
    return runOpen(false, u);
}

/// Runs `/usr/bin/open -a <app>` or `/usr/bin/open <url>` without a shell and
/// waits for it: `open` exits once Launch Services has the request, and
/// fails for an app it cannot find. Arguments that look like options are
/// refused so they cannot change what `open` does.
fn runOpen(app: bool, arg: []const u8) Error!void {
    var buf: [4096]u8 = undefined;
    if (arg.len == 0 or arg.len >= buf.len or arg[0] == '-' or std.mem.indexOfScalar(u8, arg, 0) != null) {
        return if (app) error.NotFound else error.ActionFailed;
    }
    @memcpy(buf[0..arg.len], arg);
    buf[arg.len] = 0;
    const z: [*:0]const u8 = @ptrCast(&buf);
    const argv_app = [_:null]?[*:0]const u8{ "/usr/bin/open", "-a", z };
    const argv_url = [_:null]?[*:0]const u8{ "/usr/bin/open", z };
    const argv: [*:null]const ?[*:0]const u8 = if (app) &argv_app else &argv_url;
    var pid: std.c.pid_t = 0;
    if (std.c.posix_spawn(&pid, "/usr/bin/open", null, null, argv, @ptrCast(std.c.environ)) != 0) {
        return error.ActionFailed;
    }
    var status: c_int = 0;
    while (std.c.waitpid(pid, &status, 0) < 0) {
        // Interrupted: try again. Anything else: the request went out.
        if (std.posix.errno(@as(c_int, -1)) != .INTR) return;
    }
    const st: u32 = @bitCast(status);
    if (!std.c.W.IFEXITED(st) or std.c.W.EXITSTATUS(st) != 0) {
        return if (app) error.NotFound else error.ActionFailed;
    }
}

test {
    // Type-checks every function here on `glide-check` for macOS, whether or
    // not the API calls it yet, and runs the pure table tests there too.
    if (builtin.os.tag.isDarwin()) std.testing.refAllDecls(@This());
    _ = tables;
}

// ---- Tests ----

const testing = std.testing;

/// A fake CoreFoundation and AX world, so the walker runs on any host. Every
/// object is counted: a test checks that each Create or Copy was released
/// exactly once and nothing was released twice.
const Fake = struct {
    const Kind = enum(u8) { string = 1, number, boolean, array, value, element };
    const Val = union(enum) { s: []const u8, n: f64 };
    const El = struct {
        role: []const u8,
        subrole: []const u8 = "",
        title: []const u8 = "",
        value: ?Val = null,
        frame: [4]f64 = .{ 0, 0, 0, 0 },
        kids: []const El = &.{},
        /// AXVisibleRows.
        visible: []const El = &.{},
        actions: []const []const u8 = &.{},
        settable: bool = false,
    };
    const Obj = struct {
        kind: Kind,
        rc: i32 = 1,
        str: []const u8 = "",
        num: f64 = 0,
        items: []Ref = &.{},
        vtype: u32 = 0,
        xy: [2]f64 = .{ 0, 0 },
        el: ?*const El = null,
    };

    var all: std.ArrayList(*Obj) = .empty;
    var live: i32 = 0;
    var bad: bool = false;
    /// Full AXChildren reads of a table, and ranged reads of any element.
    var table_reads: usize = 0;
    var ranged_reads: usize = 0;
    var system: El = .{ .role = "AXSystemWide" };
    var app: *const El = undefined;
    var yes: Ref = undefined;

    fn o(r: Ref) *Obj {
        return @ptrCast(@alignCast(r));
    }
    fn new(v: Obj) Ref {
        const p = testing.allocator.create(Obj) catch @panic("OOM");
        p.* = v;
        all.append(testing.allocator, p) catch @panic("OOM");
        live += 1;
        return p;
    }
    fn str(s: []const u8) Ref {
        return new(.{ .kind = .string, .str = s });
    }
    fn elem(e: *const El) Ref {
        return new(.{ .kind = .element, .el = e });
    }
    /// An array that owns `items` and releases them with itself.
    fn array(items: []Ref) Ref {
        return new(.{ .kind = .array, .items = items });
    }
    fn elems(es: []const El) Ref {
        const items = testing.allocator.alloc(Ref, es.len) catch @panic("OOM");
        for (es, items) |*e, *slot| slot.* = elem(e);
        return array(items);
    }
    fn deinit() void {
        for (all.items) |p| {
            if (p.kind == .array) testing.allocator.free(p.items);
            testing.allocator.destroy(p);
        }
        all.deinit(testing.allocator);
        all = .empty;
    }

    fn retain(r: Ref) callconv(.c) Ref {
        o(r).rc += 1;
        return r;
    }
    fn release(r: Ref) callconv(.c) void {
        const p = o(r);
        if (p.rc <= 0) {
            bad = true;
            return;
        }
        p.rc -= 1;
        if (p.rc > 0) return;
        live -= 1;
        for (p.items) |i| release(i);
    }
    fn typeId(r: Ref) callconv(.c) CFTypeID {
        return @backingInt(o(r).kind);
    }
    fn equal(a: Ref, b: Ref) callconv(.c) Boolean {
        const x = o(a);
        const y = o(b);
        if (x.kind == .string and y.kind == .string) return @intFromBool(std.mem.eql(u8, x.str, y.str));
        if (x.kind == .element and y.kind == .element) return @intFromBool(x.el == y.el);
        return @intFromBool(a == b);
    }
    fn length(s: Ref) callconv(.c) CFIndex {
        return @intCast(o(s).str.len);
    }
    fn getBytes(s: Ref, _: CFRange, _: u32, _: u8, _: Boolean, buf: ?[*]u8, max: CFIndex, used: ?*CFIndex) callconv(.c) CFIndex {
        const src = o(s).str;
        const n = @min(src.len, @as(usize, @intCast(max)));
        @memcpy(buf.?[0..n], src[0..n]);
        used.?.* = @intCast(n);
        return @intCast(n);
    }
    fn numberValue(v: Ref, _: CFIndex, out: *anyopaque) callconv(.c) Boolean {
        @as(*f64, @ptrCast(@alignCast(out))).* = o(v).num;
        return 1;
    }
    fn boolValue(v: Ref) callconv(.c) Boolean {
        return @intFromBool(o(v).num != 0);
    }
    fn count(a: Ref) callconv(.c) CFIndex {
        return @intCast(o(a).items.len);
    }
    fn at(a: Ref, i: CFIndex) callconv(.c) ?Ref {
        return o(a).items[@intCast(i)];
    }

    /// One attribute of a fake element, as a new object, or null when the
    /// element has none.
    fn attr(e: *const El, n: []const u8) ?Ref {
        const eql = std.mem.eql;
        if (eql(u8, n, "AXRole")) return str(e.role);
        if (eql(u8, n, "AXSubrole")) return if (e.subrole.len > 0) str(e.subrole) else null;
        if (eql(u8, n, "AXTitle")) return if (e.title.len > 0) str(e.title) else null;
        if (eql(u8, n, "AXValue")) return switch (e.value orelse return null) {
            .s => |s| str(s),
            .n => |x| new(.{ .kind = .number, .num = x }),
        };
        if (eql(u8, n, "AXPosition")) return new(.{ .kind = .value, .vtype = kAXValueCGPointType, .xy = e.frame[0..2].* });
        if (eql(u8, n, "AXSize")) return new(.{ .kind = .value, .vtype = kAXValueCGSizeType, .xy = e.frame[2..4].* });
        if (eql(u8, n, "AXChildren")) {
            if (eql(u8, e.role, "AXTable")) table_reads += 1;
            return elems(e.kids);
        }
        if (eql(u8, n, "AXVisibleRows")) return if (e.visible.len > 0) elems(e.visible) else null;
        if (eql(u8, n, "AXFocusedApplication")) return elem(app);
        if (eql(u8, n, "AXFocusedWindow")) return if (e.kids.len > 0) elem(&e.kids[0]) else null;
        return null;
    }
    fn copyAttr(r: Ref, n: Ref, out: *?Ref) callconv(.c) AXError {
        out.* = attr(o(r).el.?, o(n).str) orelse return -25205;
        return 0;
    }
    fn copyRange(r: Ref, n: Ref, index: CFIndex, max: CFIndex, out: *?Ref) callconv(.c) AXError {
        const e = o(r).el.?;
        if (!std.mem.eql(u8, o(n).str, "AXChildren")) return -25205;
        ranged_reads += 1;
        const from: usize = @intCast(index);
        out.* = elems(e.kids[@min(from, e.kids.len)..@min(from + @as(usize, @intCast(max)), e.kids.len)]);
        return 0;
    }
    fn copyMultiple(r: Ref, names: Ref, _: u32, out: *?Ref) callconv(.c) AXError {
        const e = o(r).el.?;
        const ns = o(names).items;
        const items = testing.allocator.alloc(Ref, ns.len) catch @panic("OOM");
        for (ns, items) |n, *slot| slot.* = attr(e, o(n).str) orelse new(.{ .kind = .value, .vtype = kAXValueAXErrorType });
        out.* = array(items);
        return 0;
    }
    fn actionNames(r: Ref, out: *?Ref) callconv(.c) AXError {
        const e = o(r).el.?;
        const items = testing.allocator.alloc(Ref, e.actions.len) catch @panic("OOM");
        for (e.actions, items) |s, *slot| slot.* = str(s);
        out.* = array(items);
        return 0;
    }
    fn isSettable(r: Ref, _: Ref, b: *Boolean) callconv(.c) AXError {
        b.* = @intFromBool(o(r).el.?.settable);
        return 0;
    }
    fn setAttr(_: Ref, _: Ref, _: Ref) callconv(.c) AXError {
        return -25205;
    }
    fn getPid(_: Ref, pid: *i32) callconv(.c) AXError {
        pid.* = 4242;
        return 0;
    }
    fn setTimeout(_: Ref, _: f32) callconv(.c) AXError {
        return 0;
    }
    fn trusted() callconv(.c) Boolean {
        return 1;
    }
    fn valueType(v: Ref) callconv(.c) u32 {
        return o(v).vtype;
    }
    fn valueGet(v: Ref, kind: u32, out: *anyopaque) callconv(.c) Boolean {
        if (o(v).vtype != kind) return 0;
        @as(*[2]f64, @ptrCast(@alignCast(out))).* = o(v).xy;
        return 1;
    }
    fn mainDisplay() callconv(.c) u32 {
        return 1;
    }
    fn displayBounds(_: u32) callconv(.c) CGRect {
        return .{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = 1440, .height = 900 } };
    }
    fn displays(_: u32, ids: ?[*]u32, n: *u32) callconv(.c) i32 {
        ids.?[0] = 1;
        n.* = 1;
        return 0;
    }
    fn windowList(_: u32, _: u32) callconv(.c) ?Ref {
        return null;
    }

    /// A `Lib` over the fake. Functions the walker never calls stay undefined.
    fn fakeLib() Lib {
        var l: Lib = undefined;
        l.cf = undefined;
        l.ax = undefined;
        l.cg = undefined;
        l.cf.CFRetain = &retain;
        l.cf.CFRelease = &release;
        l.cf.CFPreferencesCopyAppValue = null;
        l.cf.CFPreferencesAppSynchronize = null;
        l.cf.CFGetTypeID = &typeId;
        l.cf.CFEqual = &equal;
        l.cf.CFStringGetLength = &length;
        l.cf.CFStringGetBytes = &getBytes;
        l.cf.CFNumberGetValue = &numberValue;
        l.cf.CFBooleanGetValue = &boolValue;
        l.cf.CFArrayGetCount = &count;
        l.cf.CFArrayGetValueAtIndex = &at;
        yes = new(.{ .kind = .boolean, .num = 1 });
        l.cf.kCFBooleanTrue = &yes;
        l.ax.AXIsProcessTrusted = &trusted;
        l.ax.AXUIElementCopyAttributeValue = &copyAttr;
        l.ax.AXUIElementCopyAttributeValues = &copyRange;
        l.ax.AXUIElementCopyMultipleAttributeValues = &copyMultiple;
        l.ax.AXUIElementCopyActionNames = &actionNames;
        l.ax.AXUIElementIsAttributeSettable = &isSettable;
        l.ax.AXUIElementSetAttributeValue = &setAttr;
        l.ax.AXUIElementGetPid = &getPid;
        l.ax.AXUIElementSetMessagingTimeout = &setTimeout;
        l.ax.AXValueGetType = &valueType;
        l.ax.AXValueGetValue = &valueGet;
        l.cg.CGMainDisplayID = &mainDisplay;
        l.cg.CGDisplayBounds = &displayBounds;
        l.cg.CGGetActiveDisplayList = &displays;
        l.cg.CGWindowListCopyWindowInfo = &windowList;
        for (&l.names, 0..) |*slot, i| slot.* = str(@tagName(@as(N, @fromBackingInt(@intCast(i)))));
        const lite = testing.allocator.dupe(Ref, l.names[0 .. fetch_len - 1]) catch @panic("OOM");
        const full = testing.allocator.dupe(Ref, l.names[0..fetch_len]) catch @panic("OOM");
        // The fetch arrays do not own the names: give each name one more count.
        for (lite) |n| _ = retain(n);
        for (full) |n| _ = retain(n);
        l.fetch_lite = array(lite);
        l.fetch = array(full);
        l.system = elem(&system);
        l.source = null;
        l.proc = null;
        l.t_string = @backingInt(Kind.string);
        l.t_number = @backingInt(Kind.number);
        l.t_bool = @backingInt(Kind.boolean);
        l.t_array = @backingInt(Kind.array);
        l.t_value = @backingInt(Kind.value);
        l.t_element = @backingInt(Kind.element);
        return l;
    }
};

test "the walker reads menus, skips what is hidden and releases every copy" {
    const F = Fake;
    defer F.deinit();
    var rows: [500]F.El = undefined;
    for (&rows, 0..) |*r, i| r.* = .{ .role = "AXRow", .frame = .{ 0, 40 + 20 * @as(f64, @floatFromInt(i)), 800, 20 } };
    const visible = [_]F.El{
        .{ .role = "AXRow", .frame = .{ 0, 40, 800, 20 }, .kids = &.{.{ .role = "AXCell", .frame = .{ 0, 40, 800, 20 }, .kids = &.{.{ .role = "AXStaticText", .value = .{ .s = "Q4 report" }, .frame = .{ 0, 40, 200, 20 } }} }} },
        .{ .role = "AXRow", .frame = .{ 0, 60, 800, 20 }, .kids = &.{.{ .role = "AXCell", .frame = .{ 0, 60, 800, 20 }, .kids = &.{.{ .role = "AXStaticText", .value = .{ .s = "Q3 report" }, .frame = .{ 0, 60, 200, 20 } }} }} },
    };
    const page = [_]F.El{
        .{ .role = "AXHeading", .title = "Intro", .value = .{ .n = 2 }, .frame = .{ 0, 300, 200, 30 } },
        .{ .role = "AXLink", .title = "Home", .frame = .{ 0, 340, 100, 20 }, .kids = &.{.{ .role = "AXStaticText", .value = .{ .s = "Home" }, .frame = .{ 0, 340, 100, 20 } }} },
        .{ .role = "AXButton", .title = "Go", .frame = .{ 0, 370, 50, 20 } },
        .{ .role = "AXTextField", .subrole = "AXSecureTextField", .title = "Password", .value = .{ .s = "hunter2" }, .frame = .{ 0, 400, 200, 20 }, .settable = true },
        .{ .role = "AXLink", .title = "Below the fold", .frame = .{ 0, 5000, 100, 20 } },
    };
    const window = F.El{
        .role = "AXWindow",
        .title = "Doc",
        .frame = .{ 0, 0, 800, 600 },
        .kids = &.{
            .{ .role = "AXGroup", .frame = .{ 0, 0, 800, 40 }, .kids = &.{
                .{ .role = "AXButton", .title = "Save", .frame = .{ 10, 10, 60, 20 }, .actions = &.{ "AXPress", "AXShowMenu" } },
            } },
            .{ .role = "AXButton", .title = "Off the window", .frame = .{ 1000, 10, 60, 20 }, .actions = &.{"AXPress"} },
            .{ .role = "AXScrollArea", .frame = .{ 0, 40, 800, 250 }, .kids = &.{
                .{ .role = "AXTable", .frame = .{ 0, 40, 800, 10000 }, .kids = &rows, .visible = &visible },
            } },
            .{ .role = "AXScrollArea", .frame = .{ 0, 300, 800, 300 }, .kids = &.{
                .{ .role = "AXWebArea", .title = "Page", .frame = .{ 0, 300, 800, 300 }, .kids = &page },
            } },
            // An open pop-up menu hangs below the window's bottom edge.
            .{ .role = "AXPopUpButton", .title = "Format", .value = .{ .s = "PDF" }, .frame = .{ 600, 560, 100, 20 }, .kids = &.{
                .{ .role = "AXMenu", .frame = .{ 600, 580, 100, 40 }, .kids = &.{
                    .{ .role = "AXMenuItem", .title = "PNG", .frame = .{ 600, 600, 100, 20 }, .actions = &.{"AXPress"} },
                } },
            } },
        },
    };
    // An open context menu hangs off the application, outside the window.
    const app = F.El{ .role = "AXApplication", .title = "Fake", .kids = &.{
        window,
        .{ .role = "AXMenu", .frame = .{ 900, 100, 120, 40 }, .kids = &.{
            .{ .role = "AXMenuItem", .title = "Copy", .frame = .{ 900, 100, 120, 20 }, .actions = &.{"AXPress"} },
        } },
    } };
    F.app = &app;
    const l = F.fakeLib();
    const baseline = F.live;

    var s = dom.Snapshot.init(testing.allocator);
    defer s.deinit();
    var b: dom.Builder = .{ .snap = &s, .max_nodes = 100 };
    try captureWith(&l, &b, .{ .max_nodes = 100 });
    try testing.expectEqualStrings("Fake", s.app);
    try testing.expectEqualStrings("Doc", s.window);
    try testing.expectEqual(@as(i64, 4242), s.pid);
    try s.finish(testing.allocator, null);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    _ = try dom.render(&out.writer, &s, null);
    try testing.expectEqualStrings(
        \\APP: Fake — "Doc" [1440x900]
        \\[e1] menu @960,120
        \\  [e2] menuitem "Copy" @960,110 [press]
        \\[e3] window "Doc" @400,300
        \\  [e4] button "Save" @40,20 [press,menu]
        \\  [e5] table @400,5040
        \\    [e6] row @400,50
        \\      [e7] cell @400,50
        \\        [e8] text "Q4 report" @100,50
        \\    [e9] row @400,70
        \\      [e10] cell @400,70
        \\        [e11] text "Q3 report" @100,70
        \\  [e12] webarea "Page" @400,450
        \\    [e13] heading "Intro" @100,315
        \\    [e14] link "Home" @50,350 [press]
        \\    [e15] button "Go" @25,380 [press]
        \\    [e16] textbox "Password" @100,410 [set,focus] editable
        \\  [e17] combobox "Format" ="PDF" @650,570
        \\    [e18] menu @650,600
        \\      [e19] menuitem "PNG" @650,610 [press]
    , out.written());
    // The table's thousands of rows were never listed, only the visible ones.
    try testing.expectEqual(@as(usize, 0), F.table_reads);
    try testing.expectEqual(@as(usize, 1), F.ranged_reads);

    for (s.nodes.items) |n| if (n.handle != 0) l.release(@ptrFromInt(n.handle));
    try testing.expect(!F.bad);
    try testing.expectEqual(baseline, F.live);
}
