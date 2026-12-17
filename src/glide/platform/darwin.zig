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
const vision = @import("ocr_vision.zig");
const ocr_words = @import("../ocr.zig");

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
    /// Local, no IPC: keys the menu cache on the menu bar's items.
    CFHash: *const fn (Ref) callconv(.c) c_ulong,
    /// The keyboard layout's `uchr` bytes.
    CFDataGetBytePtr: ?*const fn (Ref) callconv(.c) ?[*]const u8,
    /// Pumping AXObserver notifications on the engine's thread (`changes`).
    CFRunLoopGetCurrent: ?*const fn () callconv(.c) ?Ref,
    CFRunLoopAddSource: ?*const fn (Ref, Ref, Ref) callconv(.c) void,
    CFRunLoopRemoveSource: ?*const fn (Ref, Ref, Ref) callconv(.c) void,
    CFRunLoopRunInMode: ?*const fn (Ref, f64, Boolean) callconv(.c) i32,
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
    /// UI change notifications for `watch`/`changes`; all optional.
    AXObserverCreate: ?*const fn (i32, *const ObserverCallback, *?Ref) callconv(.c) AXError,
    AXObserverAddNotification: ?*const fn (Ref, Ref, Ref, ?*anyopaque) callconv(.c) AXError,
    AXObserverGetRunLoopSource: ?*const fn (Ref) callconv(.c) ?Ref,
};

const ObserverCallback = fn (Ref, Ref, Ref, ?*anyopaque) callconv(.c) void;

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
    /// Ghost input: events to one process, not the HID stream (macOS 10.11+).
    CGEventPostToPid: ?*const fn (i32, Ref) callconv(.c) void,
    /// Takeover: how many events of a type the HID system has seen.
    CGEventSourceCounterForEventType: ?*const fn (i32, u32) callconv(.c) u32,
    /// The pointer location: `CGEventGetLocation(CGEventCreate(NULL))`.
    CGEventCreate: ?*const fn (?Ref) callconv(.c) ?Ref,
    CGEventGetLocation: ?*const fn (Ref) callconv(.c) CGPoint,
    CGEventGetType: ?*const fn (Ref) callconv(.c) u32,
    /// OCR: the pixels of one window. Deprecated, and may be missing on
    /// recent macOS; OCR then reports Unsupported.
    CGWindowListCreateImage: ?*const fn (CGRect, u32, u32, u32) callconv(.c) ?Ref,
    CGImageRelease: ?*const fn (?Ref) callconv(.c) void,
    CGRectMakeWithDictionaryRepresentation: ?*const fn (Ref, *CGRect) callconv(.c) bool,
    kCGWindowNumber: ?*const Ref,
    kCGWindowBounds: ?*const Ref,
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
    // Menu shortcuts.
    AXMenuBar,
    AXMenuItemCmdChar,
    AXMenuItemCmdModifiers,
    AXMenuItemCmdVirtualKey,
    AXMenuItemCmdGlyph,
    // Notifications `watch` counts, in this order, last.
    AXValueChanged,
    AXUIElementDestroyed,
    AXFocusedUIElementChanged,
    AXCreated,
    AXWindowCreated,
    AXTitleChanged,
    AXMenuOpened,
    AXSelectedChildrenChanged,
};
const fetch_len = @backingInt(N.AXChildren) + 1;
const n_names = @backingInt(N.AXSelectedChildrenChanged) + 1;
/// Read for every menu item in one call, in this order.
const menu_attrs = [_]N{ .AXMenuItemCmdChar, .AXMenuItemCmdModifiers, .AXMenuItemCmdVirtualKey, .AXMenuItemCmdGlyph, .AXChildren };
/// Read for the matched item just before it is pressed.
/// Read again before an item is chosen: its state and title change with the
/// selection ("Undo Typing"), and an app may move its shortcut at run time.
const press_attrs = [_]N{ .AXEnabled, .AXTitle, .AXMenuItemCmdChar, .AXMenuItemCmdModifiers, .AXMenuItemCmdVirtualKey, .AXMenuItemCmdGlyph };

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
    /// CFArrays of `menu_attrs` and `press_attrs`.
    menu_fetch: Ref,
    press_fetch: Ref,
    /// A private run loop mode for the AXObserver source, so pumping it runs
    /// no other source of the calling thread (a GUI main loop).
    observe_mode: Ref,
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
    var menu_names: [menu_attrs.len]Ref = undefined;
    for (menu_attrs, &menu_names) |a, *slot| slot.* = l.names[@backingInt(a)];
    l.menu_fetch = l.cf.CFArrayCreate(null, @ptrCast(&menu_names), menu_names.len, null) orelse return null;
    var press_names: [press_attrs.len]Ref = undefined;
    for (press_attrs, &press_names) |a, *slot| slot.* = l.names[@backingInt(a)];
    l.press_fetch = l.cf.CFArrayCreate(null, @ptrCast(&press_names), press_names.len, null) orelse return null;
    l.observe_mode = l.cf.CFStringCreateWithCString(null, "VouyGlideObserve", kCFStringEncodingUTF8) orelse return null;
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
    return inputWith(l, ev);
}

fn inputWith(l: *const Lib, ev: backend.InputEvent) Error!void {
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

/// Tags an event as Vouy's and posts it to the HID tap, or only to the
/// process `ghost_pid` during `ghostInput`.
fn postTagged(l: *const Lib, e: Ref) void {
    l.cg.CGEventSetIntegerValueField(e, kCGEventSourceUserData, input_tag);
    if (ghost_pid > 0) {
        if (l.cg.CGEventPostToPid) |f| f(ghost_pid, e);
        return;
    }
    noteOwn(l, e);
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
    const ansi_k = tables.keyFor(key_name) orelse {
        // One character outside the ANSI layout ("é", "€") is typed instead,
        // but not under Command, Control or Option: that is a shortcut, and
        // typing the bare character would insert it.
        if (key_name.len == 0 or mods.super or mods.ctrl or mods.alt) return error.ActionFailed;
        const len = std.unicode.utf8ByteSequenceLength(key_name[0]) catch 0;
        if (len == key_name.len) return typeText(l, key_name);
        return error.ActionFailed;
    };
    // A character key is read through the active layout: the ANSI key code
    // of "a" is Cmd+Q on AZERTY. The layout's own tables give the right key;
    // without them, refuse a shortcut where the layout may move the key and
    // type a plain character as text. Checked on the resolved key code, so
    // no spelling of a key name gets past it.
    var k = ansi_k;
    var option = false;
    const shortcut = mods.super or mods.ctrl or mods.alt;
    if (tables.shortcutChar(key_name, ansi_k)) |c0| {
        const c = if (!shortcut and mods.shift and std.ascii.isLower(c0)) std.ascii.toUpper(c0) else c0;
        var id_buf: [128]u8 = undefined;
        const id = layoutId(l, &id_buf);
        if (layoutTable(l, id)) |t| {
            if (shortcut) {
                const s = tables.shortcutSlot(t, c) orelse return error.Unsupported;
                k = .{ .code = s.code, .shift = s.shift };
            } else {
                const s = t.text[c];
                if (!s.ok) return typeText(l, &[_]u8{c});
                k = .{ .code = s.code, .shift = s.shift };
                option = s.option;
            }
        } else if (!tables.shortcutSafe(id, c)) {
            if (shortcut) return error.Unsupported;
            return typeText(l, &[_]u8{c});
        }
    }
    var m = mods;
    if (k.shift) m.shift = true;
    if (option) m.alt = true;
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

// ---- Keyboard layout ----

/// HIToolbox Text Input Sources. On recent macOS these calls must run on the
/// main thread.
const Tis = struct {
    TISCopyCurrentKeyboardLayoutInputSource: *const fn () callconv(.c) ?Ref,
    TISCopyCurrentASCIICapableKeyboardLayoutInputSource: ?*const fn () callconv(.c) ?Ref,
    TISGetInputSourceProperty: *const fn (Ref, Ref) callconv(.c) ?Ref,
    kTISPropertyUnicodeKeyLayoutData: *const Ref,
    LMGetKbdType: ?*const fn () callconv(.c) u8,
};

/// CoreServices (CarbonCore). Pure translation over the layout bytes; any
/// thread may call it.
const Uc = struct {
    UCKeyTranslate: *const fn (*const anyopaque, u16, u16, u32, u32, u32, *u32, c_ulong, *c_ulong, [*]u16) callconv(.c) i32,
};

/// libdispatch and pthread in libSystem: the hop to the main queue.
const Dispatch = struct {
    dispatch_async_f: *const fn (*anyopaque, ?*anyopaque, *const fn (?*anyopaque) callconv(.c) void) callconv(.c) void,
    dispatch_semaphore_create: *const fn (isize) callconv(.c) ?*anyopaque,
    dispatch_semaphore_wait: *const fn (*anyopaque, u64) callconv(.c) isize,
    dispatch_semaphore_signal: *const fn (*anyopaque) callconv(.c) isize,
    dispatch_time: *const fn (u64, i64) callconv(.c) u64,
    pthread_main_np: *const fn () callconv(.c) c_int,
    /// A data symbol: the main queue object itself.
    _dispatch_main_q: *anyopaque,
};

/// How long a layout read waits for the main thread. A busy or blocked main
/// thread costs this once per layout change; the shortcut is then refused
/// as before, never deadlocked.
const main_wait_ns: i64 = 250 * std.time.ns_per_ms;

const Kb = struct { tis: Tis, uc: Uc, dsp: Dispatch, sem: *anyopaque };
var kb_state: union(enum) { unloaded, failed, ready: Kb } = .unloaded;
/// The tables of the layout `kb_id` names.
var kb_table: tables.Layout = .{};
var kb_id: [128]u8 = undefined;
var kb_id_len: usize = 0;
var kb_built = false;
/// Set by the main thread: a retained CFData of the layout's `uchr`, and
/// the keyboard type.
var kb_data: std.atomic.Value(?*anyopaque) = .init(null);
var kb_type: std.atomic.Value(u32) = .init(0);
/// A fetch is queued on the main thread and has not run yet.
var kb_pending: std.atomic.Value(bool) = .init(false);

fn kbLib() ?*const Kb {
    switch (kb_state) {
        .ready => |*k| return k,
        .failed => return null,
        .unloaded => {
            kb_state = if (kbLoad()) |k| .{ .ready = k } else .failed;
            return kbLib();
        },
    }
}

fn kbLoad() ?Kb {
    const fw = "/System/Library/Frameworks/";
    var k: Kb = undefined;
    k.tis = resolve(Tis, fw ++ "Carbon.framework/Frameworks/HIToolbox.framework/HIToolbox") orelse return null;
    k.uc = resolve(Uc, fw ++ "CoreServices.framework/CoreServices") orelse
        resolve(Uc, fw ++ "CoreServices.framework/Frameworks/CarbonCore.framework/CarbonCore") orelse return null;
    k.dsp = resolve(Dispatch, "/usr/lib/libSystem.B.dylib") orelse return null;
    k.sem = k.dsp.dispatch_semaphore_create(0) orelse return null;
    return k;
}

/// Runs on the main thread: copies the current layout's `uchr` data into
/// `kb_data`. `ctx` is non-null when a waiting caller is to be signalled.
fn kbFetch(ctx: ?*anyopaque) callconv(.c) void {
    const k = switch (kb_state) {
        .ready => |*x| x,
        else => return,
    };
    // Signal before clearing `kb_pending`: a caller that then sees no fetch
    // pending drains this signal before it queues its own.
    defer {
        if (ctx != null) _ = k.dsp.dispatch_semaphore_signal(k.sem);
        kb_pending.store(false, .release);
    }
    const l = switch (state) {
        .ready => |*x| x,
        else => return,
    };
    var data = layoutData(l, k, k.tis.TISCopyCurrentKeyboardLayoutInputSource);
    // Input methods (Japanese, Chinese) have no layout data of their own.
    if (data == null) if (k.tis.TISCopyCurrentASCIICapableKeyboardLayoutInputSource) |f| {
        data = layoutData(l, k, f);
    };
    if (k.tis.LMGetKbdType) |f| kb_type.store(f(), .release);
    if (kb_data.swap(data, .acq_rel)) |old| l.release(old);
}

fn layoutData(l: *const Lib, k: *const Kb, copySource: *const fn () callconv(.c) ?Ref) ?Ref {
    const src = copySource() orelse return null;
    defer l.release(src);
    const data = k.tis.TISGetInputSourceProperty(src, k.tis.kTISPropertyUnicodeKeyLayoutData.*) orelse return null;
    return l.cf.CFRetain(data);
}

/// The active layout's tables, built once per layout id `id` (read from the
/// preferences, which any thread may do). Null when Text Input Sources
/// cannot be read: the frameworks are missing or the main thread did not
/// answer in time.
fn layoutTable(l: *const Lib, id: ?[]const u8) ?*const tables.Layout {
    const want = id orelse "";
    if (kb_built and std.mem.eql(u8, kb_id[0..kb_id_len], want)) return &kb_table;
    if (want.len > kb_id.len) return null;
    const k = kbLib() orelse return null;
    const bytesOf = l.cf.CFDataGetBytePtr orelse return null;
    if (k.dsp.pthread_main_np() != 0) {
        kbFetch(null);
    } else {
        // An earlier fetch is still queued: the main thread is busy or runs
        // no dispatch queue (a command-line host). Refuse now instead of
        // waiting again on every key.
        if (kb_pending.swap(true, .acq_rel)) return null;
        // Drop what an earlier fetch that timed out left behind, so this
        // wait reads only the answer it asked for.
        while (k.dsp.dispatch_semaphore_wait(k.sem, 0) == 0) {}
        if (kb_data.swap(null, .acq_rel)) |old| l.release(old);
        k.dsp.dispatch_async_f(k.dsp._dispatch_main_q, k.sem, kbFetch);
        _ = k.dsp.dispatch_semaphore_wait(k.sem, k.dsp.dispatch_time(0, main_wait_ns));
    }
    const data = kb_data.swap(null, .acq_rel) orelse return null;
    defer l.release(data);
    const bytes = bytesOf(data) orelse return null;
    const tr: Translator = .{ .uc = &k.uc, .layout = bytes, .kbd = kb_type.load(.acquire) };
    kb_table = tables.buildLayout(tr, Translator.translate);
    @memcpy(kb_id[0..want.len], want);
    kb_id_len = want.len;
    kb_built = true;
    return &kb_table;
}

const Translator = struct {
    uc: *const Uc,
    layout: [*]const u8,
    kbd: u32,

    /// The one character `code` types in modifier state `mods`, or null for
    /// none, more than one, or a dead key (it would start a composition).
    fn translate(t: Translator, code: u16, mods: u32) ?u21 {
        const key_down: u16 = 0;
        var dead: u32 = 0;
        var len: c_ulong = 0;
        var out: [4]u16 = undefined;
        if (t.uc.UCKeyTranslate(t.layout, code, key_down, mods, t.kbd, 0, &dead, out.len, &len, &out) != 0) return null;
        if (dead != 0 or len != 1 or (out[0] >= 0xD800 and out[0] < 0xE000)) return null;
        return out[0];
    }
};

// ---- Menu shortcuts ----

/// Menu items read per walk, menu levels below the bar, shortcuts kept.
const max_menu_items = 600;
const max_menu_depth = 3;
const max_shortcuts = 256;
/// A walk stops after this long and keeps what it found.
const menu_walk_ns: u64 = 400 * std.time.ns_per_ms;
/// A shortcut missing from the cache re-reads the menus at most this often,
/// for items added since (a recent file, a plug-in's menu).
const menu_miss_ns: u64 = 10 * std.time.ns_per_s;

const MenuEntry = struct { el: Ref, key: tables.MenuKey };
/// The shortcuts of one app's menus, with retained items.
var menu_pid: i32 = 0;
var menu_stamp: u64 = 0;
var menu_built_ns: u64 = 0;
var menu_len: usize = 0;
var menu_items: [max_shortcuts]MenuEntry = undefined;

/// The answer of the last `menuShortcutFind`: the app and shortcut it was
/// asked for, the item it returned (retained; null when it found none) and
/// that item's title. `menuShortcut` for the same request presses that item
/// only, and only while it is enabled, has the shortcut and shows that
/// title: the engine gated that title, so nothing else may be pressed.
var menu_asked = false;
var menu_asked_pid: i32 = 0;
var menu_asked_want: tables.MenuKey = .{};
var menu_found: ?Ref = null;
var menu_found_title: [256]u8 = undefined;
var menu_found_len: usize = 0;

fn menuForget(l: *const Lib) void {
    if (menu_found) |r| l.release(r);
    menu_asked = false;
    menu_found = null;
    menu_found_len = 0;
}

/// Presses the enabled menu item bound to `key` + `mods` in the app `pid`
/// (the focused app when 0) with AXPress, which works while the app is in
/// the background and does not depend on the keyboard layout. Returns the
/// item's title, or null when no item was pressed. After a
/// `menuShortcutFind` for the same app and shortcut, only the item it found
/// is pressed (null when it found none, or when that item has since been
/// disabled, retitled, rebound or removed); without one, the first enabled
/// item with the shortcut, as AppKit would.
pub fn menuShortcut(pid: i64, key_name: backend.Key, mods: backend.Modifiers, title_buf: []u8) Error!?[]const u8 {
    return menuItem(try lib(), pid, key_name, mods, title_buf, true);
}

/// The title of the item `menuShortcut` would press, without pressing it, so
/// the engine can gate the title before anything happens.
pub fn menuShortcutFind(pid: i64, key_name: backend.Key, mods: backend.Modifiers, title_buf: []u8) Error!?[]const u8 {
    return menuItem(try lib(), pid, key_name, mods, title_buf, false);
}

fn menuItem(l: *const Lib, pid: i64, key_name: backend.Key, mods: backend.Modifiers, title_buf: []u8, do_press: bool) Error!?[]const u8 {
    // A press uses up the find before it; a find replaces it.
    const asked = do_press and menu_asked;
    const asked_pid = menu_asked_pid;
    const asked_want = menu_asked_want;
    const found = menu_found;
    const found_title = menu_found_title[0..menu_found_len];
    menu_found = null;
    defer if (found) |f| l.release(f);
    menuForget(l);
    if (l.ax.AXIsProcessTrusted() == 0) return error.PermissionDenied;
    const want = tables.menuWant(key_name, mods) orelse return null;
    const p = try targetPid(l, pid);
    if (asked) {
        if (asked_pid != p or !std.meta.eql(asked_want, want)) return null;
        return menuPressFound(l, found orelse return null, want, found_title, title_buf);
    }
    if (!do_press) {
        menu_asked = true;
        menu_asked_pid = p;
        menu_asked_want = want;
    }
    const app = l.ax.AXUIElementCreateApplication(p) orelse return error.NotFound;
    defer l.release(app);
    _ = l.ax.AXUIElementSetMessagingTimeout(app, timeout_read);
    const stamp = menuStamp(l, app) orelse return null;
    var fresh = false;
    if (menu_pid != p or menu_stamp != stamp) {
        menuRebuild(l, app, p, stamp);
        fresh = true;
    }
    // Titles are read at one length, so the press compares like with like.
    var tbuf: [menu_found_title.len]u8 = undefined;
    var round: u8 = 0;
    outer: while (round < 2) : (round += 1) {
        var matched = false;
        for (menu_items[0..menu_len]) |e| {
            if (!tables.menuMatch(e.key, want)) continue;
            matched = true;
            switch (try menuTry(l, e.el, want, &tbuf)) {
                .done => |t| {
                    if (!do_press) {
                        menu_found = l.cf.CFRetain(e.el);
                        menu_found_len = t.len;
                        @memcpy(menu_found_title[0..t.len], t);
                        return copyTitle(t, title_buf);
                    }
                    if (try menuPress(l, e.el)) return copyTitle(t, title_buf);
                    if (fresh) return null;
                    menuRebuild(l, app, p, stamp);
                    fresh = true;
                    continue :outer;
                },
                // AppKit takes the first enabled item with the key.
                .disabled => {},
                // An earlier item AppKit may take cannot be read (the app is
                // busy): never pass it for a later one. The caller decides.
                .unreadable => return null,
                .stale => {
                    if (fresh) return null;
                    menuRebuild(l, app, p, stamp);
                    fresh = true;
                    continue :outer;
                },
            }
        }
        if (matched or fresh or nowNs() -% menu_built_ns < menu_miss_ns) return null;
        menuRebuild(l, app, p, stamp);
        fresh = true;
    }
    return null;
}

/// Presses `el`, the item the last find returned, when it still is what the
/// engine gated: enabled, bound to `want` and titled `gated`.
fn menuPressFound(l: *const Lib, el: Ref, want: tables.MenuKey, gated: []const u8, title_buf: []u8) Error!?[]const u8 {
    var buf: [menu_found_title.len]u8 = undefined;
    switch (try menuTry(l, el, want, &buf)) {
        .done => |t| {
            if (!std.mem.eql(u8, t, gated)) return null;
            if (!try menuPress(l, el)) return null;
            return copyTitle(t, title_buf);
        },
        .disabled, .unreadable, .stale => return null,
    }
}

/// `t` copied into `buf`, cut on a character boundary.
fn copyTitle(t: []const u8, buf: []u8) []const u8 {
    const cut = dom.truncateUtf8(t, buf.len);
    @memcpy(buf[0..cut.len], cut);
    return buf[0..cut.len];
}

/// AXPress on a menu item; false when the item is gone.
fn menuPress(l: *const Lib, el: Ref) Error!bool {
    _ = l.ax.AXUIElementSetMessagingTimeout(el, timeout_act);
    const e = l.ax.AXUIElementPerformAction(el, l.nm(.AXPress));
    if (e == kAXErrorInvalidUIElement) return false;
    try actResult(e);
    return true;
}

/// `pid`, or the focused app's pid when `pid` is 0 or out of range.
fn targetPid(l: *const Lib, pid: i64) Error!i32 {
    if (pid > 0 and pid <= std.math.maxInt(i32)) return @intCast(pid);
    const app = copyElement(l, l.system, .AXFocusedApplication) orelse return error.NotFound;
    defer l.release(app);
    var p: i32 = 0;
    if (l.ax.AXUIElementGetPid(app, &p) != 0 or p <= 0) return error.NotFound;
    return p;
}

const MenuOutcome = union(enum) { done: []const u8, disabled, stale, unreadable };

/// Re-reads the item's enabled state, title and key equivalent. `stale`
/// when the element is gone or no longer has the shortcut `want` (the app
/// moved it since the walk), `unreadable` when the read failed (a busy app).
fn menuTry(l: *const Lib, el: Ref, want: tables.MenuKey, title_buf: []u8) Error!MenuOutcome {
    var out: ?Ref = null;
    const err = l.ax.AXUIElementCopyMultipleAttributeValues(el, l.press_fetch, 0, &out);
    if (err == kAXErrorInvalidUIElement) return .stale;
    if (err == kAXErrorAPIDisabled) return error.PermissionDenied;
    if (err != 0) return .unreadable;
    const vals = out orelse return .stale;
    defer l.release(vals);
    var cbuf: [16]u8 = undefined;
    const now_key = tables.menuItemKey(
        rawText(l, batchAt(l, vals, 2), &cbuf),
        small(u16, number(l, batchAt(l, vals, 4))),
        small(u32, number(l, batchAt(l, vals, 5))),
        small(u8, number(l, batchAt(l, vals, 3))) orelse 0,
    );
    if (now_key == null or !tables.menuMatch(now_key.?, want)) return .stale;
    if ((flag(l, batchAt(l, vals, 0)) orelse false) == false) return .disabled;
    return .{ .done = text(l, batchAt(l, vals, 1), title_buf) };
}

/// Item `i` of a CopyMultipleAttributeValues result; null when missing or
/// when the attribute failed (an AXValue of the error type).
fn batchAt(l: *const Lib, arr: Ref, i: CFIndex) ?Ref {
    if (i >= l.cf.CFArrayGetCount(arr)) return null;
    const v = l.cf.CFArrayGetValueAtIndex(arr, i) orelse return null;
    if (l.is(v, l.t_value) and l.ax.AXValueGetType(v) == kAXValueAXErrorType) return null;
    return v;
}

/// A cheap key for an app's menus: the menu bar's items, by count and
/// CFHash (computed locally). Two reads. Null when there is no menu bar.
fn menuStamp(l: *const Lib, app: Ref) ?u64 {
    const bar = copyElement(l, app, .AXMenuBar) orelse return null;
    defer l.release(bar);
    const kids = copy(l, bar, .AXChildren) orelse return null;
    defer l.release(kids);
    if (!l.is(kids, l.t_array)) return null;
    const n = l.cf.CFArrayGetCount(kids);
    var h = std.hash.Wyhash.init(@bitCast(@as(i64, n)));
    var i: CFIndex = 0;
    while (i < n) : (i += 1) {
        const c = l.cf.CFArrayGetValueAtIndex(kids, i) orelse continue;
        const v: u64 = l.cf.CFHash(c);
        h.update(std.mem.asBytes(&v));
    }
    return h.final() | 1;
}

fn menuClear(l: *const Lib) void {
    for (menu_items[0..menu_len]) |e| l.release(e.el);
    menu_len = 0;
    menu_pid = 0;
    menu_stamp = 0;
}

/// Reads every shortcut in the app's menus into the cache.
fn menuRebuild(l: *const Lib, app: Ref, pid: i32, stamp: u64) void {
    menuClear(l);
    menu_pid = pid;
    menu_stamp = stamp;
    menu_built_ns = nowNs();
    const bar = copyElement(l, app, .AXMenuBar) orelse return;
    defer l.release(bar);
    const tops = copy(l, bar, .AXChildren) orelse return;
    defer l.release(tops);
    if (!l.is(tops, l.t_array)) return;
    var w: MenuWalk = .{ .l = l, .deadline = nowNs() +| menu_walk_ns };
    const n = l.cf.CFArrayGetCount(tops);
    // Index 0 is the Apple menu (Log Out, Lock Screen): never pressed from
    // here. Index 1 is the app menu, whose submenu (Services) is long and
    // never what a shortcut means, so it is read one level deep.
    var i: CFIndex = 1;
    while (i < n) : (i += 1) {
        const top = elementOf(l, l.cf.CFArrayGetValueAtIndex(tops, i)) orelse continue;
        const menus = copy(l, top, .AXChildren) orelse continue;
        defer l.release(menus);
        w.menus(menus, 1, i != 1) catch return;
    }
}

const MenuWalk = struct {
    l: *const Lib,
    deadline: u64,
    visits: usize = 0,

    /// Walks the AXMenu elements in `list` at menu level `depth`.
    fn menus(w: *MenuWalk, list: Ref, depth: u8, descend: bool) error{Stop}!void {
        const l = w.l;
        if (!l.is(list, l.t_array)) return;
        const n = l.cf.CFArrayGetCount(list);
        var i: CFIndex = 0;
        while (i < n) : (i += 1) {
            const menu = elementOf(l, l.cf.CFArrayGetValueAtIndex(list, i)) orelse continue;
            const list_items = copy(l, menu, .AXChildren) orelse continue;
            defer l.release(list_items);
            try w.items(list_items, depth, descend);
        }
    }

    /// One batch read per item: its key equivalent and its submenu.
    fn items(w: *MenuWalk, list: Ref, depth: u8, descend: bool) error{Stop}!void {
        const l = w.l;
        if (!l.is(list, l.t_array)) return;
        const n = l.cf.CFArrayGetCount(list);
        var i: CFIndex = 0;
        while (i < n) : (i += 1) {
            w.visits += 1;
            if (w.visits > max_menu_items or nowNs() > w.deadline) return error.Stop;
            const item = elementOf(l, l.cf.CFArrayGetValueAtIndex(list, i)) orelse continue;
            var out: ?Ref = null;
            if (l.ax.AXUIElementCopyMultipleAttributeValues(item, l.menu_fetch, 0, &out) != 0) continue;
            const vals = out orelse continue;
            defer l.release(vals);
            var cbuf: [16]u8 = undefined;
            const ch = rawText(l, batchAt(l, vals, 0), &cbuf);
            const mods = small(u8, number(l, batchAt(l, vals, 1))) orelse 0;
            const vkey = small(u16, number(l, batchAt(l, vals, 2)));
            const glyph = small(u32, number(l, batchAt(l, vals, 3)));
            if (tables.menuItemKey(ch, vkey, glyph, mods)) |k| if (menu_len < max_shortcuts) {
                menu_items[menu_len] = .{ .el = l.cf.CFRetain(item), .key = k };
                menu_len += 1;
            };
            if (descend and depth < max_menu_depth) if (batchAt(l, vals, 4)) |kids| {
                try w.menus(kids, depth + 1, true);
            };
        }
    }
};

/// A CFString as UTF-8 without trimming (a menu key can be a space).
fn rawText(l: *const Lib, r: ?Ref, buf: []u8) []const u8 {
    const s = r orelse return "";
    if (!l.is(s, l.t_string)) return "";
    var used: CFIndex = 0;
    const range: CFRange = .{ .location = 0, .length = @min(l.cf.CFStringGetLength(s), 4) };
    _ = l.cf.CFStringGetBytes(s, range, kCFStringEncodingUTF8, 0, 0, buf.ptr, @intCast(buf.len), &used);
    return buf[0..@intCast(used)];
}

/// A non-negative whole number that fits `T`, else null.
fn small(comptime T: type, v: ?f64) ?T {
    const d = v orelse return null;
    if (!(d >= 0 and d <= std.math.maxInt(T)) or d != @trunc(d)) return null;
    return @intFromFloat(d);
}

// ---- Ghost input ----

/// While set, `postTagged` sends events to this process only.
var ghost_pid: i32 = 0;

/// Posts `ev` to the process `pid` only (`CGEventPostToPid`): the user's
/// pointer does not move and focus does not change. Keys and text reach the
/// app's key window. Whether a background app acts on a posted click
/// depends on the app; this is compile-checked only, not yet run on a Mac.
pub fn ghostInput(ev: backend.InputEvent, pid: i64) Error!void {
    return ghostWith(try lib(), ev, pid);
}

fn ghostWith(l: *const Lib, ev: backend.InputEvent, pid: i64) Error!void {
    if (l.cg.CGEventPostToPid == null) return error.Unsupported;
    if (pid <= 0 or pid > std.math.maxInt(i32)) return error.NotFound;
    if (!canPost(l)) return error.PermissionDenied;
    ghost_pid = @intCast(pid);
    defer ghost_pid = 0;
    return inputWith(l, ev);
}

// ---- Takeover ----

const kCGEventKeyDown: u32 = 10;
/// Presses `userInputs` counts.
const press_types = [_]u32{ kCGEventKeyDown, kCGEventLeftMouseDown, kCGEventRightMouseDown, kCGEventOtherMouseDown };
/// A pointer move counts as the user's when it is longer than this.
const user_move_pt: f64 = 12;

/// Presses Vouy posted to the HID stream, and where it last put the pointer.
var own_presses: u64 = 0;
var own_x: f64 = -1e9;
var own_y: f64 = -1e9;

fn noteOwn(l: *const Lib, e: Ref) void {
    const t = (l.cg.CGEventGetType orelse return)(e);
    for (press_types) |p| if (t == p) {
        own_presses +%= 1;
    };
    switch (t) {
        1...7, 22, 25...27 => if (l.cg.CGEventGetLocation) |f| {
            const p = f(e);
            own_x = p.x;
            own_y = p.y;
        },
        else => {},
    }
}

var user_started = false;
var user_raw: u64 = 0;
var user_own: u64 = 0;
var user_count: u64 = 0;
var user_x: f64 = 0;
var user_y: f64 = 0;
/// Vouy's own presses the HID counter has not shown yet, and when the last
/// was posted.
var user_pending: u64 = 0;
var user_pending_ns: u64 = 0;

/// User input that Vouy did not post: key and button presses from the HID
/// system's event counters, less Vouy's own presses (carried until the
/// counter shows them, at most a second: posting is asynchronous), plus
/// pointer moves over 12 points that did not end within 12 points of where
/// Vouy put the pointer. Whether the counters include posted events is
/// unverified; if they leave them out, a user press made while Vouy posts
/// may be missed. The count only grows. Null when CoreGraphics lacks the
/// counters.
pub fn userInputs() ?u64 {
    return userInputsWith(lib() catch return null);
}

fn userInputsWith(l: *const Lib) ?u64 {
    const counter = l.cg.CGEventSourceCounterForEventType orelse return null;
    var raw: u64 = 0;
    for (press_types) |t| raw += counter(kCGEventSourceStateHIDSystemState, t);
    const pos = pointerAt(l);
    if (!user_started) {
        user_started = true;
        user_raw = raw;
        user_own = own_presses;
        user_pending = 0;
        if (pos) |p| {
            user_x = p.x;
            user_y = p.y;
        }
        return user_count;
    }
    const posted = own_presses -% user_own;
    if (posted > 0) {
        user_pending +|= posted;
        user_pending_ns = nowNs();
    }
    const seen = raw -| user_raw;
    const mine = @min(seen, user_pending);
    user_pending -= mine;
    user_count += seen - mine;
    // A posted press shows in the counter within moments, or never (if the
    // counter leaves posted events out): forget the rest after a second.
    // Matched first, so a late sample still matches.
    if (user_pending > 0 and nowNs() -% user_pending_ns > std.time.ns_per_s) user_pending = 0;
    user_raw = raw;
    user_own = own_presses;
    if (pos) |p| {
        // Near where Vouy put the pointer: its own move, also when the last
        // sample was taken before the window server applied it.
        const ours = !tables.movedFar(own_x, own_y, p.x, p.y, user_move_pt);
        if (!ours and tables.movedFar(user_x, user_y, p.x, p.y, user_move_pt)) user_count += 1;
        user_x = p.x;
        user_y = p.y;
    }
    return user_count;
}

fn pointerAt(l: *const Lib) ?CGPoint {
    const create = l.cg.CGEventCreate orelse return null;
    const loc = l.cg.CGEventGetLocation orelse return null;
    const e = create(null) orelse return null;
    defer l.release(e);
    return loc(e);
}

// ---- Settle: UI change notifications ----

/// The AXObserver of the watched app. Its run loop source sits in a private
/// mode (`observe_mode`) on the run loop of the thread that last pumped it.
var obs_pid: i32 = 0;
var obs_ref: ?Ref = null;
var obs_app: ?Ref = null;
/// Borrowed from the observer.
var obs_source: ?Ref = null;
/// Retained.
var obs_loop: ?Ref = null;
var obs_count: u64 = 0;

fn onChange(_: Ref, _: Ref, _: Ref, _: ?*anyopaque) callconv(.c) void {
    obs_count +%= 1;
}

/// Starts counting UI changes of the app `pid`: values, titles, focus,
/// selection, created and destroyed elements, new windows, opened menus.
/// Idempotent; does nothing when AXObserver is missing.
pub fn watch(pid: i64) void {
    watchWith(lib() catch return, pid);
}

fn watchWith(l: *const Lib, pid: i64) void {
    if (pid <= 0 or pid > std.math.maxInt(i32)) return unwatchWith(l);
    const p: i32 = @intCast(pid);
    if (obs_ref != null and obs_pid == p) {
        _ = attachHere(l);
        return;
    }
    unwatchWith(l);
    const create = l.ax.AXObserverCreate orelse return;
    const add = l.ax.AXObserverAddNotification orelse return;
    const sourceOf = l.ax.AXObserverGetRunLoopSource orelse return;
    if (l.cf.CFRunLoopGetCurrent == null or l.cf.CFRunLoopAddSource == null or
        l.cf.CFRunLoopRemoveSource == null or l.cf.CFRunLoopRunInMode == null) return;
    var o: ?Ref = null;
    if (create(p, &onChange, &o) != 0) return;
    const observer = o orelse return;
    const app = l.ax.AXUIElementCreateApplication(p) orelse return l.release(observer);
    _ = l.ax.AXUIElementSetMessagingTimeout(app, timeout_read);
    var added: usize = 0;
    var i: usize = @backingInt(N.AXValueChanged);
    while (i < n_names) : (i += 1) {
        const err = add(observer, app, l.names[i], null);
        if (err == 0) added += 1;
        // A hung app costs one read timeout here, not one per notification.
        if (err == kAXErrorCannotComplete) break;
    }
    const source = sourceOf(observer);
    if (added == 0 or source == null) {
        l.release(app);
        l.release(observer);
        return;
    }
    obs_ref = observer;
    obs_app = app;
    obs_source = source;
    obs_pid = p;
    _ = attachHere(l);
}

/// Puts the observer's source on the calling thread's run loop, moving it
/// off another thread's.
fn attachHere(l: *const Lib) bool {
    const src = obs_source orelse return false;
    const here = l.cf.CFRunLoopGetCurrent.?() orelse return false;
    if (obs_loop) |cur| {
        if (cur == here) return true;
        l.cf.CFRunLoopRemoveSource.?(cur, src, l.observe_mode);
        l.release(cur);
        obs_loop = null;
    }
    l.cf.CFRunLoopAddSource.?(here, src, l.observe_mode);
    obs_loop = l.cf.CFRetain(here);
    return true;
}

/// The number of UI changes seen so far for the watched app. Delivers what
/// is queued by running only the observer's private run loop mode, for at
/// most 2 ms. Null when nothing is watched.
pub fn changes() ?u64 {
    return changesWith(lib() catch return null);
}

fn changesWith(l: *const Lib) ?u64 {
    if (obs_ref == null or !attachHere(l)) return null;
    const run = l.cf.CFRunLoopRunInMode.?;
    const handled_source = 4;
    const end = nowNs() +| 2 * std.time.ns_per_ms;
    while (run(l.observe_mode, 0, 1) == handled_source and nowNs() < end) {}
    return obs_count;
}

pub fn unwatch() void {
    switch (state) {
        .ready => |*l| unwatchWith(l),
        else => {},
    }
}

fn unwatchWith(l: *const Lib) void {
    if (obs_loop) |loop| {
        if (obs_source) |src| l.cf.CFRunLoopRemoveSource.?(loop, src, l.observe_mode);
        l.release(loop);
    }
    if (obs_app) |a| l.release(a);
    if (obs_ref) |o| l.release(o);
    obs_loop = null;
    obs_app = null;
    obs_ref = null;
    obs_source = null;
    obs_pid = 0;
}

// ---- OCR ----

const kCGWindowListOptionIncludingWindow: u32 = 1 << 3;
const kCGWindowImageBoundsIgnoreFraming: u32 = 1 << 0;
const kCGWindowImageNominalResolution: u32 = 1 << 4;
const vision_min_conf: f32 = 0.3;

/// `ocr` grabs only `pid`'s own window (`kCGWindowListOptionIncludingWindow`),
/// never what covers it, so the engine may OCR a window read by name.
pub const ocr_reads_window = true;

/// Appends text nodes that Vision finds in the pixels of `pid`'s window at
/// `window` (screen points). Needs Screen Recording. Compile-checked only.
pub fn ocr(b: *dom.Builder, window: dom.Rect, pid: i64) Error!void {
    const l = try lib();
    if (window.isEmpty()) return error.NotFound;
    if (l.cg.CGPreflightScreenCaptureAccess) |f| if (!f()) return error.PermissionDenied;
    const grab = l.cg.CGWindowListCreateImage orelse return error.Unsupported;
    const free = l.cg.CGImageRelease orelse return error.Unsupported;
    const p: i32 = if (pid > 0 and pid <= std.math.maxInt(i32)) @intCast(pid) else return error.NotFound;
    // The image covers only the part of `window` the window really has, so
    // boxes are mapped onto that part.
    const w = cgWindow(l, p, window) orelse return error.NotFound;
    const rect: CGRect = .{
        .origin = .{ .x = @floatFromInt(w.area.x), .y = @floatFromInt(w.area.y) },
        .size = .{ .width = @floatFromInt(w.area.w), .height = @floatFromInt(w.area.h) },
    };
    const img = grab(rect, kCGWindowListOptionIncludingWindow, w.number, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution) orelse return error.PermissionDenied;
    defer free(img);
    var sink: OcrSink = .{ .b = b, .window = w.area };
    try vision.recognize(img, &sink, OcrSink.line);
    // Vision's fast level reports coarse confidences (0.3, 0.5, 1); its
    // lines are already filtered, so a lower floor than Tesseract's.
    _ = try ocr_words.addWords(b, sink.words.items, .{ .min_conf = vision_min_conf });
}

/// Collects Vision's words as `ocr.Word`s, with their text copied into the
/// snapshot's arena.
const OcrSink = struct {
    b: *dom.Builder,
    window: dom.Rect,
    words: std.ArrayList(ocr_words.Word) = .empty,

    fn line(s: *OcrSink, l: vision.Line) Error!void {
        const a = s.b.snap.allocator();
        const t = try a.dupe(u8, l.text);
        try s.words.append(a, .{
            .text = t,
            .box = tables.visionRect(s.window, l.x, l.y, l.w, l.h),
            .conf = l.conf,
            .line = l.line,
        });
    }
};

/// `pid`'s on-screen normal window that overlaps `want` the most: its window
/// number and the overlap.
fn cgWindow(l: *const Lib, pid: i32, want: dom.Rect) ?struct { number: u32, area: dom.Rect } {
    const k_num = l.cg.kCGWindowNumber orelse return null;
    const k_bounds = l.cg.kCGWindowBounds orelse return null;
    const rectFrom = l.cg.CGRectMakeWithDictionaryRepresentation orelse return null;
    const list = l.cg.CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, 0) orelse return null;
    defer l.release(list);
    var best: ?u32 = null;
    var best_rect: dom.Rect = .{};
    var best_area: i64 = 0;
    const n = l.cf.CFArrayGetCount(list);
    var i: CFIndex = 0;
    while (i < n) : (i += 1) {
        const d = l.cf.CFArrayGetValueAtIndex(list, i) orelse continue;
        if ((number(l, l.cf.CFDictionaryGetValue(d, l.cg.kCGWindowLayer.*)) orelse 1) != 0) continue;
        if ((number(l, l.cf.CFDictionaryGetValue(d, l.cg.kCGWindowOwnerPID.*)) orelse -1) != @as(f64, @floatFromInt(pid))) continue;
        const num = small(u32, number(l, l.cf.CFDictionaryGetValue(d, k_num.*))) orelse continue;
        const bd = l.cf.CFDictionaryGetValue(d, k_bounds.*) orelse continue;
        var r: CGRect = undefined;
        if (!rectFrom(bd, &r)) continue;
        const hit = tables.intersect(rectOf(r), want) orelse continue;
        const area = @as(i64, hit.w) * hit.h;
        if (area > best_area) {
            best_area = area;
            best = num;
            best_rect = hit;
        }
    }
    return .{ .number = best orelse return null, .area = best_rect };
}

test {
    // Type-checks every function here on `glide-check` for macOS, whether or
    // not the API calls it yet, and runs the pure table tests there too.
    if (builtin.os.tag.isDarwin()) std.testing.refAllDecls(@This());
    _ = tables;
    _ = vision;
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
        /// Menu items: AXMenuItemCmdChar and AXMenuItemCmdModifiers, and
        /// AXEnabled when set.
        cmd: []const u8 = "",
        cmd_mods: f64 = 0,
        enabled: ?bool = null,
        /// Applications: AXMenuBar.
        menubar: ?*const El = null,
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
        /// Events: flags and the user-data tag.
        flags: u64 = 0,
        tag: i64 = 0,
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
    /// AXPress calls and the element last pressed.
    var presses: usize = 0;
    var pressed: ?*const El = null;
    /// HID event counters by event type, and the pointer.
    var hid: [32]u32 = @splat(0);
    var pointer: CGPoint = .{ .x = 0, .y = 0 };
    /// Events posted: to the HID tap (pid 0) or to one process.
    const Posted = struct { pid: i32, kind: u32, code: u16, flags: u64, tag: i64 };
    var posted: std.ArrayList(Posted) = .empty;
    /// The layout id the preferences report.
    var layout_id: []const u8 = "com.apple.keylayout.US";
    /// AXObserver: the callback, notifications registered, notifications
    /// waiting to be delivered, and sources on a run loop.
    var observer_cb: ?*const ObserverCallback = null;
    var notes: usize = 0;
    var queued: usize = 0;
    var attached: i32 = 0;
    var run_loop: Ref = undefined;
    var loop_source: Ref = undefined;
    /// Batch reads of this element fail (the app is busy) this many times.
    var busy_el: ?*const El = null;
    var busy_reads: usize = 0;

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
        posted.deinit(testing.allocator);
        posted = .empty;
        observer_cb = null;
        notes = 0;
        queued = 0;
        attached = 0;
        busy_el = null;
        busy_reads = 0;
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
        if (eql(u8, n, "AXMenuBar")) return if (e.menubar) |m| elem(m) else null;
        if (eql(u8, n, "AXMenuItemCmdChar")) return if (e.cmd.len > 0) str(e.cmd) else null;
        if (eql(u8, n, "AXMenuItemCmdModifiers")) return if (e.cmd.len > 0) new(.{ .kind = .number, .num = e.cmd_mods }) else null;
        if (eql(u8, n, "AXEnabled")) return if (e.enabled) |on| new(.{ .kind = .boolean, .num = @floatFromInt(@intFromBool(on)) }) else null;
        return null;
    }
    fn performAction(r: Ref, action: Ref) callconv(.c) AXError {
        if (!std.mem.eql(u8, o(action).str, "AXPress")) return kAXErrorActionUnsupported;
        presses += 1;
        pressed = o(r).el;
        return 0;
    }
    fn hash(r: Ref) callconv(.c) c_ulong {
        return if (o(r).el) |e| @intFromPtr(e) else @intFromPtr(r);
    }
    fn createApp(_: i32) callconv(.c) ?Ref {
        return elem(app);
    }
    fn counter(_: i32, t: u32) callconv(.c) u32 {
        return if (t < hid.len) hid[t] else 0;
    }
    fn createEvent(_: ?Ref) callconv(.c) ?Ref {
        return new(.{ .kind = .value });
    }
    fn location(e: Ref) callconv(.c) CGPoint {
        // A posted event has a type; CGEventCreate(NULL) reads the pointer.
        if (o(e).vtype != 0) return .{ .x = o(e).xy[0], .y = o(e).xy[1] };
        return pointer;
    }
    fn mouseEvent(_: ?Ref, t: u32, p: CGPoint, _: u32) callconv(.c) ?Ref {
        return new(.{ .kind = .value, .vtype = t, .xy = .{ p.x, p.y } });
    }
    fn keyEvent(_: ?Ref, code: u16, down: bool) callconv(.c) ?Ref {
        return new(.{ .kind = .value, .vtype = if (down) 10 else 11, .num = @floatFromInt(code) });
    }
    fn setField(e: Ref, f: u32, v: i64) callconv(.c) void {
        if (f == kCGEventSourceUserData) o(e).tag = v;
    }
    fn setFlags(e: Ref, f: u64) callconv(.c) void {
        o(e).flags = f;
    }
    fn setUnicode(_: Ref, _: c_ulong, _: [*]const u16) callconv(.c) void {}
    fn eventType(e: Ref) callconv(.c) u32 {
        return o(e).vtype;
    }
    fn record(pid: i32, e: Ref) void {
        const x = o(e);
        posted.append(testing.allocator, .{ .pid = pid, .kind = x.vtype, .code = @intFromFloat(x.num), .flags = x.flags, .tag = x.tag }) catch @panic("OOM");
    }
    fn postHid(_: u32, e: Ref) callconv(.c) void {
        record(0, e);
    }
    fn postPid(pid: i32, e: Ref) callconv(.c) void {
        record(pid, e);
    }
    fn cstring(_: ?Ref, s: [*:0]const u8, _: u32) callconv(.c) ?Ref {
        return str(std.mem.span(s));
    }
    fn prefValue(_: Ref, _: Ref) callconv(.c) ?Ref {
        return str(layout_id);
    }
    fn observerCreate(_: i32, cb: *const ObserverCallback, out: *?Ref) callconv(.c) AXError {
        observer_cb = cb;
        out.* = new(.{ .kind = .value });
        return 0;
    }
    fn addNote(_: Ref, _: Ref, _: Ref, _: ?*anyopaque) callconv(.c) AXError {
        notes += 1;
        return 0;
    }
    fn sourceOf(_: Ref) callconv(.c) ?Ref {
        return loop_source;
    }
    fn currentLoop() callconv(.c) ?Ref {
        return run_loop;
    }
    fn addSource(_: Ref, _: Ref, _: Ref) callconv(.c) void {
        attached += 1;
    }
    fn removeSource(_: Ref, _: Ref, _: Ref) callconv(.c) void {
        attached -= 1;
    }
    fn runInMode(_: Ref, _: f64, _: Boolean) callconv(.c) i32 {
        if (queued == 0) return 3;
        queued -= 1;
        observer_cb.?(loop_source, loop_source, loop_source, null);
        return 4;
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
        if (busy_el == e and busy_reads > 0) {
            busy_reads -= 1;
            return kAXErrorCannotComplete;
        }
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
        // Optional symbols are missing unless a test sets them.
        inline for (.{ &l.cf, &l.ax, &l.cg }) |part| {
            const info = @typeInfo(@TypeOf(part.*)).@"struct";
            inline for (info.field_names, info.field_types) |f, T| {
                if (@typeInfo(T) == .optional) @field(part.*, f) = null;
            }
        }
        l.cf.CFHash = &hash;
        l.ax.AXUIElementPerformAction = &performAction;
        l.ax.AXUIElementCreateApplication = &createApp;
        l.cg.CGEventSourceCounterForEventType = &counter;
        l.cg.CGEventCreate = &createEvent;
        l.cg.CGEventGetLocation = &location;
        l.cg.CGEventGetType = &eventType;
        l.cg.CGEventCreateMouseEvent = &mouseEvent;
        l.cg.CGEventCreateKeyboardEvent = &keyEvent;
        l.cg.CGEventSetIntegerValueField = &setField;
        l.cg.CGEventSetFlags = &setFlags;
        l.cg.CGEventKeyboardSetUnicodeString = &setUnicode;
        l.cg.CGEventPost = &postHid;
        l.cg.CGEventPostToPid = &postPid;
        l.cf.CFStringCreateWithCString = &cstring;
        l.ax.AXObserverCreate = &observerCreate;
        l.ax.AXObserverAddNotification = &addNote;
        l.ax.AXObserverGetRunLoopSource = &sourceOf;
        l.cf.CFRunLoopGetCurrent = &currentLoop;
        l.cf.CFRunLoopAddSource = &addSource;
        l.cf.CFRunLoopRemoveSource = &removeSource;
        l.cf.CFRunLoopRunInMode = &runInMode;
        run_loop = new(.{ .kind = .value });
        loop_source = new(.{ .kind = .value });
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
        inline for (.{ .{ &l.menu_fetch, &menu_attrs }, .{ &l.press_fetch, &press_attrs } }) |pair| {
            const names = testing.allocator.alloc(Ref, pair[1].len) catch @panic("OOM");
            for (pair[1], names) |a, *slot| slot.* = retain(l.names[@backingInt(a)]);
            pair[0].* = array(names);
        }
        l.observe_mode = str("VouyGlideObserve");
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

test "menu shortcuts press the first enabled item and release every copy" {
    const F = Fake;
    defer F.deinit();
    defer F.presses = 0;
    const apple = [_]F.El{.{ .role = "AXMenu", .kids = &.{
        .{ .role = "AXMenuItem", .title = "Log Out", .cmd = "Q", .cmd_mods = 1, .enabled = true },
    } }};
    const app_menu = [_]F.El{.{ .role = "AXMenu", .kids = &.{
        .{ .role = "AXMenuItem", .title = "Quit Fake", .cmd = "Q", .enabled = true },
        .{ .role = "AXMenuItem", .title = "Services", .kids = &.{.{ .role = "AXMenu", .kids = &.{
            .{ .role = "AXMenuItem", .title = "Make Sticky", .cmd = "Y", .cmd_mods = 1, .enabled = true },
        } }} },
    } }};
    const file_menu = [_]F.El{.{ .role = "AXMenu", .kids = &.{
        .{ .role = "AXMenuItem", .title = "New", .cmd = "N", .enabled = true },
        .{ .role = "AXMenuItem", .title = "Save", .cmd = "S", .enabled = true },
        .{ .role = "AXMenuItem", .title = "Save As…", .cmd = "S", .cmd_mods = 1, .enabled = true },
        .{ .role = "AXMenuItem", .title = "Export", .kids = &.{.{ .role = "AXMenu", .kids = &.{
            .{ .role = "AXMenuItem", .title = "PDF", .cmd = "E", .cmd_mods = 3, .enabled = true },
        } }} },
    } }};
    const edit_menu = [_]F.El{.{ .role = "AXMenu", .kids = &.{
        .{ .role = "AXMenuItem", .title = "Undo", .cmd = "Z", .enabled = false },
        .{ .role = "AXMenuItem", .title = "Paste", .cmd = "V", .enabled = false },
        .{ .role = "AXMenuItem", .title = "Paste and Match Style", .cmd = "V", .enabled = true },
    } }};
    const bar = F.El{ .role = "AXMenuBar", .kids = &.{
        .{ .role = "AXMenuBarItem", .title = "Apple", .kids = &apple },
        .{ .role = "AXMenuBarItem", .title = "Fake", .kids = &app_menu },
        .{ .role = "AXMenuBarItem", .title = "File", .kids = &file_menu },
        .{ .role = "AXMenuBarItem", .title = "Edit", .kids = &edit_menu },
    } };
    const app = F.El{ .role = "AXApplication", .title = "Fake", .menubar = &bar };
    F.app = &app;
    const l = F.fakeLib();
    const baseline = F.live;
    defer {
        menuForget(&l);
        menuClear(&l);
    }

    var buf: [64]u8 = undefined;
    const cmd: backend.Modifiers = .{ .super = true };
    try testing.expectEqualStrings("Save", (try menuItem(&l, 4242, "s", cmd, &buf, true)).?);
    try testing.expectEqualStrings("Save", F.pressed.?.title);
    try testing.expectEqualStrings("Save As…", (try menuItem(&l, 4242, "S", cmd, &buf, true)).?);
    // Submenus are read, but not the app menu's (Services).
    try testing.expectEqualStrings("PDF", (try menuItem(&l, 4242, "e", .{ .super = true, .shift = true, .alt = true }, &buf, true)).?);
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "y", .{ .super = true, .shift = true }, &buf, true));
    // The Apple menu is never pressed; the app menu is.
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "q", .{ .super = true, .shift = true }, &buf, true));
    try testing.expectEqualStrings("Quit Fake", (try menuItem(&l, 4242, "q", cmd, &buf, false)).?);
    // (A press now would press only that item; the presses below are not
    // preceded by a find.)
    menuForget(&l);
    // A disabled item is skipped for the next enabled one with the key, and
    // when none is enabled the caller posts the keys instead.
    try testing.expectEqualStrings("Paste and Match Style", (try menuItem(&l, 4242, "v", cmd, &buf, true)).?);
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "z", cmd, &buf, true));
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "k", cmd, &buf, true));
    // Find reads the title without pressing.
    const before = F.presses;
    try testing.expectEqualStrings("New", (try menuItem(&l, 4242, "n", cmd, &buf, false)).?);
    try testing.expectEqual(before, F.presses);
    try testing.expectEqual(@as(usize, 4), F.presses);
    // Every shortcut outside the Apple menu and Services is cached.
    try testing.expectEqual(@as(usize, 8), menu_len);
    menuForget(&l);
    menuClear(&l);
    try testing.expectEqual(baseline, F.live);
    try testing.expect(!F.bad);
}

test "a menu press after a find presses only the item found, as it was gated" {
    const F = Fake;
    defer F.deinit();
    defer F.presses = 0;
    var items = [_]F.El{
        .{ .role = "AXMenuItem", .title = "Delete", .cmd = "X", .enabled = true },
        .{ .role = "AXMenuItem", .title = "Cut", .cmd = "X", .enabled = true },
    };
    const edit_menu = [_]F.El{.{ .role = "AXMenu", .kids = &items }};
    const bar = F.El{ .role = "AXMenuBar", .kids = &.{
        .{ .role = "AXMenuBarItem", .title = "Apple" },
        .{ .role = "AXMenuBarItem", .title = "Fake" },
        .{ .role = "AXMenuBarItem", .title = "Edit", .kids = &edit_menu },
    } };
    const app = F.El{ .role = "AXApplication", .title = "Fake", .menubar = &bar };
    F.app = &app;
    const l = F.fakeLib();
    const baseline = F.live;
    defer {
        menuForget(&l);
        menuClear(&l);
    }
    var buf: [64]u8 = undefined;
    const cmd: backend.Modifiers = .{ .super = true };

    // Find, then press: the item found.
    try testing.expectEqualStrings("Delete", (try menuItem(&l, 4242, "x", cmd, &buf, false)).?);
    try testing.expectEqualStrings("Delete", (try menuItem(&l, 4242, "x", cmd, &buf, true)).?);
    try testing.expectEqual(@as(usize, 1), F.presses);
    // The item found is disabled before the press: nothing is pressed, not
    // the next item with the key, whose title was never gated.
    try testing.expectEqualStrings("Delete", (try menuItem(&l, 4242, "x", cmd, &buf, false)).?);
    items[0].enabled = false;
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "x", cmd, &buf, true));
    try testing.expectEqual(@as(usize, 1), F.presses);
    // Retitled between find and press: nothing either.
    items[0].enabled = true;
    try testing.expectEqualStrings("Delete", (try menuItem(&l, 4242, "x", cmd, &buf, false)).?);
    items[0].title = "Delete All";
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "x", cmd, &buf, true));
    items[0].title = "Delete";
    try testing.expectEqual(@as(usize, 1), F.presses);
    // The first item cannot be read during the find (the app is busy): the
    // find stops there, and the press after it presses nothing, though the
    // item reads fine by then.
    F.busy_el = &items[0];
    F.busy_reads = 1;
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "x", cmd, &buf, false));
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "x", cmd, &buf, true));
    try testing.expectEqual(@as(usize, 1), F.presses);
    // A press for another shortcut than the find's presses nothing.
    try testing.expectEqualStrings("Delete", (try menuItem(&l, 4242, "x", cmd, &buf, false)).?);
    try testing.expectEqual(@as(?[]const u8, null), try menuItem(&l, 4242, "x", .{ .super = true, .shift = true }, &buf, true));
    // Without a find, the first enabled item, as AppKit does.
    items[0].enabled = false;
    try testing.expectEqualStrings("Cut", (try menuItem(&l, 4242, "x", cmd, &buf, true)).?);
    try testing.expectEqual(@as(usize, 2), F.presses);
    menuForget(&l);
    menuClear(&l);
    try testing.expectEqual(baseline, F.live);
    try testing.expect(!F.bad);
}

test "a shortcut the app moved since the walk is looked up again" {
    const F = Fake;
    defer F.deinit();
    defer F.presses = 0;
    var items = [_]F.El{
        .{ .role = "AXMenuItem", .title = "Close Window", .cmd = "W", .enabled = true },
        .{ .role = "AXMenuItem", .title = "Close Tab", .enabled = true },
    };
    const file_menu = [_]F.El{.{ .role = "AXMenu", .kids = &items }};
    const bar = F.El{ .role = "AXMenuBar", .kids = &.{
        .{ .role = "AXMenuBarItem", .title = "Apple" },
        .{ .role = "AXMenuBarItem", .title = "Fake" },
        .{ .role = "AXMenuBarItem", .title = "File", .kids = &file_menu },
    } };
    const app = F.El{ .role = "AXApplication", .title = "Fake", .menubar = &bar };
    F.app = &app;
    const l = F.fakeLib();
    const baseline = F.live;
    defer {
        menuForget(&l);
        menuClear(&l);
    }
    var buf: [64]u8 = undefined;
    const cmd: backend.Modifiers = .{ .super = true };
    try testing.expectEqualStrings("Close Window", (try menuItem(&l, 4242, "w", cmd, &buf, false)).?);
    // A second tab opens: cmd+W moves to Close Tab, under the same menu bar.
    items[0].cmd_mods = 1;
    items[1].cmd = "W";
    try testing.expectEqualStrings("Close Tab", (try menuItem(&l, 4242, "w", cmd, &buf, false)).?);
    try testing.expectEqualStrings("Close Tab", (try menuItem(&l, 4242, "w", cmd, &buf, true)).?);
    try testing.expectEqualStrings("Close Tab", F.pressed.?.title);
    try testing.expectEqual(@as(usize, 1), F.presses);
    menuForget(&l);
    menuClear(&l);
    try testing.expectEqual(baseline, F.live);
    try testing.expect(!F.bad);
}

test "user input counts presses and far pointer moves, not Vouy's own" {
    const F = Fake;
    defer F.deinit();
    const l = F.fakeLib();
    defer {
        F.hid = @splat(0);
        F.pointer = .{ .x = 0, .y = 0 };
        user_started = false;
        user_count = 0;
    }
    const start = userInputsWith(&l).?;
    // The user presses a key and clicks.
    F.hid[kCGEventKeyDown] += 1;
    F.hid[kCGEventLeftMouseDown] += 1;
    try testing.expectEqual(start + 2, userInputsWith(&l).?);
    // Vouy posts two presses: they are not the user's.
    F.hid[kCGEventKeyDown] += 2;
    own_presses += 2;
    try testing.expectEqual(start + 2, userInputsWith(&l).?);
    // A small move is not a takeover; a far one is.
    F.pointer = .{ .x = 5, .y = 5 };
    try testing.expectEqual(start + 2, userInputsWith(&l).?);
    F.pointer = .{ .x = 300, .y = 200 };
    try testing.expectEqual(start + 3, userInputsWith(&l).?);
    // The pointer moved to where Vouy put it.
    own_x = 600;
    own_y = 400;
    F.pointer = .{ .x = 600, .y = 400 };
    try testing.expectEqual(start + 3, userInputsWith(&l).?);
    // Without the counters, takeover is unknown.
    var none = l;
    none.cg.CGEventSourceCounterForEventType = null;
    try testing.expectEqual(@as(?u64, null), userInputsWith(&none));
}

test "user input: Vouy's presses the counter shows late, and pointer moves near Vouy's spot" {
    const F = Fake;
    defer F.deinit();
    const l = F.fakeLib();
    defer {
        F.hid = @splat(0);
        F.pointer = .{ .x = 0, .y = 0 };
        user_started = false;
        user_count = 0;
        own_x = -1e9;
        own_y = -1e9;
    }
    const start = userInputsWith(&l).?;
    // Vouy posts two key presses; the counter has not counted them yet.
    own_presses += 2;
    try testing.expectEqual(start, userInputsWith(&l).?);
    // Now it has: still Vouy's own.
    F.hid[kCGEventKeyDown] += 2;
    try testing.expectEqual(start, userInputsWith(&l).?);
    // A press of the user's own counts.
    F.hid[kCGEventKeyDown] += 1;
    try testing.expectEqual(start + 1, userInputsWith(&l).?);
    // Vouy clicks 300 pt away while the cursor still shows the old spot...
    try inputWith(&l, .{ .click = .{ .x = 300, .y = 300 } });
    try testing.expectEqual(start + 1, userInputsWith(&l).?);
    // ...then the hand nudges the mouse 4 pt from Vouy's spot: not a takeover.
    F.pointer = .{ .x = 304, .y = 300 };
    try testing.expectEqual(start + 1, userInputsWith(&l).?);
    // The counter catches up with the click's press.
    F.hid[kCGEventLeftMouseDown] += 1;
    try testing.expectEqual(start + 1, userInputsWith(&l).?);
    // A real move away from it counts.
    F.pointer = .{ .x = 500, .y = 100 };
    try testing.expectEqual(start + 2, userInputsWith(&l).?);
}

test "ghost input goes to the app only, tagged, and is not counted as Vouy's HID input" {
    const F = Fake;
    defer F.deinit();
    const l = F.fakeLib();
    const baseline = F.live;
    const presses = own_presses;
    try ghostWith(&l, .{ .click = .{ .x = 10, .y = 20 } }, 4242);
    // Move, down, up: all to the app, none to the HID tap.
    try testing.expectEqual(@as(usize, 3), F.posted.items.len);
    for (F.posted.items) |e| {
        try testing.expectEqual(@as(i32, 4242), e.pid);
        try testing.expectEqual(input_tag, e.tag);
    }
    try testing.expectEqual(presses, own_presses);
    try testing.expectEqual(@as(i32, 0), ghost_pid);
    // Live input goes to the HID tap and counts as Vouy's own press.
    try inputWith(&l, .{ .click = .{ .x = 10, .y = 20 } });
    try testing.expectEqual(@as(usize, 6), F.posted.items.len);
    try testing.expectEqual(@as(i32, 0), F.posted.items[5].pid);
    try testing.expectEqual(presses + 1, own_presses);
    try testing.expectEqual(@as(f64, 10), own_x);
    try ghostWith(&l, .{ .text = "hi" }, 4242);
    try testing.expectEqual(@as(i32, 4242), F.posted.items[F.posted.items.len - 1].pid);
    // No process, or no CGEventPostToPid.
    try testing.expectError(error.NotFound, ghostWith(&l, .{ .move = .{ .x = 1, .y = 1 } }, 0));
    var old = l;
    old.cg.CGEventPostToPid = null;
    try testing.expectError(error.Unsupported, ghostWith(&old, .{ .move = .{ .x = 1, .y = 1 } }, 4242));
    try testing.expectEqual(baseline, F.live);
    try testing.expect(!F.bad);
}

/// AZERTY in brief: a and q swapped, z and w swapped, digits under Shift
/// and under Command.
const FakeAzerty = struct {
    fn translate(_: FakeAzerty, code: u16, mods: u32) ?u21 {
        const shift = mods & tables.uc_shift != 0;
        const command = mods & tables.uc_command != 0;
        if (mods & tables.uc_option != 0) return null;
        return switch (code) {
            0x00 => if (shift) 'Q' else 'q',
            0x0C => if (shift) 'A' else 'a',
            0x06 => if (shift) 'W' else 'w',
            0x0D => if (shift) 'Z' else 'z',
            0x12 => if (shift or command) '1' else '&',
            else => null,
        };
    }
};

test "shortcuts and keys use the layout's own key codes" {
    const F = Fake;
    defer F.deinit();
    var l = F.fakeLib();
    l.cf.CFPreferencesCopyAppValue = &F.prefValue;
    const id = "com.apple.keylayout.French";
    F.layout_id = id;
    defer F.layout_id = "com.apple.keylayout.US";
    kb_table = tables.buildLayout(FakeAzerty{}, FakeAzerty.translate);
    @memcpy(kb_id[0..id.len], id);
    kb_id_len = id.len;
    kb_built = true;
    defer kb_built = false;
    const baseline = F.live;
    const cmd: backend.Modifiers = .{ .super = true };

    // Cmd+A: Command down, the AZERTY "a" key (ANSI q), Command up.
    try keyCombo(&l, "a", cmd);
    try testing.expectEqual(@as(usize, 4), F.posted.items.len);
    try testing.expectEqual(@as(u16, 0x37), F.posted.items[0].code);
    try testing.expectEqual(@as(u16, 0x0C), F.posted.items[1].code);
    try testing.expectEqual(tables.flag_command, F.posted.items[1].flags);
    // Cmd+1 takes the Command layer: the digit key without Shift.
    F.posted.clearRetainingCapacity();
    try keyCombo(&l, "1", cmd);
    try testing.expectEqual(@as(u16, 0x12), F.posted.items[1].code);
    try testing.expectEqual(tables.flag_command, F.posted.items[1].flags);
    // Cmd+Shift+Z.
    F.posted.clearRetainingCapacity();
    try keyCombo(&l, "Z", cmd);
    try testing.expectEqual(@as(u16, 0x0D), F.posted.items[2].code);
    try testing.expectEqual(tables.flag_command | tables.flag_shift, F.posted.items[2].flags);
    // Not on this layout: refused, nothing posted.
    F.posted.clearRetainingCapacity();
    try testing.expectError(error.Unsupported, keyCombo(&l, "x", cmd));
    try testing.expectEqual(@as(usize, 0), F.posted.items.len);
    // A plain key is the layout's key; one the layout lacks is typed as text.
    try keyCombo(&l, "q", .{});
    try testing.expectEqual(@as(u16, 0x00), F.posted.items[0].code);
    F.posted.clearRetainingCapacity();
    try keyCombo(&l, "x", .{});
    try testing.expectEqual(@as(u16, 0), F.posted.items[0].code);
    try testing.expectEqual(@as(usize, 2), F.posted.items.len);
    // Named keys never need the layout.
    F.posted.clearRetainingCapacity();
    try keyCombo(&l, "enter", .{});
    try testing.expectEqual(@as(u16, 0x24), F.posted.items[0].code);
    try testing.expectEqual(baseline, F.live);
    try testing.expect(!F.bad);
}

test "settle counts AXObserver notifications on the calling thread" {
    const F = Fake;
    defer F.deinit();
    const l = F.fakeLib();
    const baseline = F.live;
    defer obs_count = 0;
    watchWith(&l, 4242);
    try testing.expectEqual(@as(usize, 8), F.notes);
    try testing.expectEqual(@as(i32, 1), F.attached);
    const start = changesWith(&l).?;
    F.queued = 3;
    try testing.expectEqual(start + 3, changesWith(&l).?);
    try testing.expectEqual(start + 3, changesWith(&l).?);
    // The same app again: nothing is registered twice.
    watchWith(&l, 4242);
    try testing.expectEqual(@as(usize, 8), F.notes);
    // Another app: the old observer goes, a new one comes.
    watchWith(&l, 77);
    try testing.expectEqual(@as(usize, 16), F.notes);
    try testing.expectEqual(@as(i32, 1), F.attached);
    unwatchWith(&l);
    try testing.expectEqual(@as(i32, 0), F.attached);
    try testing.expectEqual(@as(?u64, null), changesWith(&l));
    // Without AXObserver there is no event source: the engine polls.
    var old = l;
    old.ax.AXObserverCreate = null;
    watchWith(&old, 4242);
    try testing.expectEqual(@as(?u64, null), changesWith(&old));
    try testing.expectEqual(baseline, F.live);
    try testing.expect(!F.bad);
}
