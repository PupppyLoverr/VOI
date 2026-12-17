//! Windows backend: UI Automation (COM) for the tree and element actions,
//! SendInput for synthetic input, ShellExecuteEx to open apps and URLs.
//!
//! `capture` reads the whole front window in one cross-process round trip:
//! a single cache request (TreeScope_Subtree, control view, every property
//! the Desktop DOM needs) passed to ElementFromHandleBuildCache. The walk that
//! follows only reads that cache. Popups the app has open above the window
//! (menus, dropdowns, flyouts) are separate top-level windows that UIA puts
//! under the desktop, so each gets its own round trip and comes first. Each
//! kept node holds a reference to its IUIAutomationElement as its handle;
//! `perform` asks it for a pattern (InvokePattern, ValuePattern, ...) at
//! action time.
//!
//! COM is initialized for the multithreaded apartment on whichever thread
//! calls in; a thread that is already single-threaded keeps its apartment.
//! The engine serializes calls, so the shared automation object needs no lock.
//! While capturing or posting input the thread is made per-monitor DPI aware,
//! so UIA rectangles, monitor sizes and SendInput all use physical pixels.
//!
//! Scrolling follows the wheel: `dy > 0` scrolls up, `dy < 0` down, `dx > 0`
//! right, in wheel notches.

const std = @import("std");
const builtin = @import("builtin");
const backend = @import("../backend.zig");
const dom = @import("../dom.zig");
const w = @import("windows_sys.zig");
const tables = @import("windows_tables.zig");
const overlay_win32 = @import("overlay_win32.zig");
const ocr_winrt = @import("ocr_winrt.zig");

const Error = backend.Error;

pub const name = "uia+sendinput";

/// `dwExtraInfo` of every INPUT this backend sends ("VOUY"), so a low-level
/// hook can tell Vouy's input from the user's. The same value tags macOS
/// events; XTest events cannot carry one.
pub const input_tag: usize = 0x564F5559;

/// Wall-clock budget of one capture when the request names none.
var default_deadline_ms: u64 = 250;

var automation: ?*w.Automation = null;
/// The whole subtree, for snapshots.
var deep_request: ?*w.CacheRequest = null;
/// An element and its children. Captures of at most `shallow_max_nodes`
/// (the engine's look at the screen and the window's centre) fetch one
/// level at a time with it instead of paying for a whole web page.
var shallow_request: ?*w.CacheRequest = null;
const shallow_max_nodes = 16;

/// Loads the Windows libraries the backend calls (see `windows_sys.zig`).
fn sys() Error!void {
    if (!w.load()) return error.Unsupported;
}

/// Joins this thread to a COM apartment. The first successful call on a
/// thread stays in effect; repeat calls undo their own reference count.
fn comInit() bool {
    const hr = w.api.CoInitializeEx(null, w.COINIT_MULTITHREADED);
    if (hr == w.S_FALSE) w.api.CoUninitialize();
    return hr >= 0 or hr == w.RPC_E_CHANGED_MODE;
}

/// Properties fetched for every element in the one cache round trip.
const cached_properties = [_]i32{
    w.P_Name,                                w.P_ControlType,                      w.P_BoundingRectangle,
    w.P_IsEnabled,                           w.P_HasKeyboardFocus,                 w.P_IsOffscreen,
    w.P_IsKeyboardFocusable,                 w.P_IsPassword,                       w.P_HelpText,
    w.P_ValueValue,                          w.P_ValueIsReadOnly,                  w.P_RangeValueValue,
    w.P_IsInvokePatternAvailable,            w.P_IsValuePatternAvailable,          w.P_IsTogglePatternAvailable,
    w.P_IsSelectionItemPatternAvailable,     w.P_IsExpandCollapsePatternAvailable, w.P_IsScrollItemPatternAvailable,
    w.P_IsLegacyIAccessiblePatternAvailable, w.P_ToggleState,                      w.P_ExpandCollapseState,
    w.P_SelectionItemIsSelected,             w.P_IsDialog,
};

const Uia = struct { a: *w.Automation, deep: *w.CacheRequest, shallow: *w.CacheRequest };

/// Returns the shared IUIAutomation object and the tree cache requests,
/// creating them on first use.
fn uia() Error!Uia {
    try sys();
    if (!comInit()) return error.Unsupported;
    if (automation) |a| return .{ .a = a, .deep = deep_request.?, .shallow = shallow_request.? };

    var obj: ?*anyopaque = null;
    if (w.api.CoCreateInstance(&w.CLSID_CUIAutomation8, null, w.CLSCTX_INPROC_SERVER, &w.IID_IUIAutomation, &obj) < 0 and
        w.api.CoCreateInstance(&w.CLSID_CUIAutomation, null, w.CLSCTX_INPROC_SERVER, &w.IID_IUIAutomation, &obj) < 0)
        return error.Unsupported;
    const a: *w.Automation = @ptrCast(@alignCast(obj orelse return error.Unsupported));
    errdefer w.release(a);
    // Ghost mode: pattern calls must not pull the target window to the front.
    // A hung app costs a connection 1.5 s and a call 1 s instead of UIA's
    // default 2 s and 20 s. A window too big to cache in one call is then
    // read level by level (see `capture`); an action that times out was
    // still delivered (see `done`).
    var a2: ?*anyopaque = null;
    if (a.vt.unk.QueryInterface(a, &w.IID_IUIAutomation2, &a2) >= 0) if (a2) |p| {
        defer releaseUnknown(p);
        _ = w.slot(w.FnI32, p, w.automation2_put_auto_set_focus)(p, 0);
        _ = w.slot(w.FnI32, p, w.automation2_put_connection_timeout)(p, 1500);
        _ = w.slot(w.FnI32, p, w.automation2_put_transaction_timeout)(p, 1000);
    };

    var cond: ?*w.Condition = null;
    if (a.vt.get_ControlViewCondition(a, &cond) < 0) return error.Unsupported;
    const c = cond orelse return error.Unsupported;
    defer w.release(c);
    const deep = try cacheRequest(a, c, w.TreeScope_Subtree);
    errdefer w.release(deep);
    const shallow = try cacheRequest(a, c, w.TreeScope_ElementAndChildren);

    automation = a;
    deep_request = deep;
    shallow_request = shallow;
    return .{ .a = a, .deep = deep, .shallow = shallow };
}

fn cacheRequest(a: *w.Automation, filter: *w.Condition, scope: i32) Error!*w.CacheRequest {
    var req_opt: ?*w.CacheRequest = null;
    if (a.vt.CreateCacheRequest(a, &req_opt) < 0) return error.Unsupported;
    const req = req_opt orelse return error.Unsupported;
    errdefer w.release(req);
    // A property this Windows version does not know (IsDialog before 1809)
    // fails to add; the walk then reads it as absent.
    for (cached_properties) |p| _ = req.vt.AddProperty(req, p);
    if (req.vt.put_TreeFilter(req, filter) < 0 or
        req.vt.put_TreeScope(req, scope) < 0 or
        req.vt.put_AutomationElementMode(req, w.AutomationElementMode_Full) < 0)
        return error.Unsupported;
    return req;
}

fn hresultError(hr: w.HRESULT) Error {
    return switch (hr) {
        w.UIA_E_ELEMENTNOTAVAILABLE => error.NotFound,
        w.E_ACCESSDENIED => error.PermissionDenied,
        else => error.ActionFailed,
    };
}

/// Makes this thread per-monitor DPI aware and returns the context to
/// restore, or 0 when Windows is too old to say (before 10 1607).
fn dpiAware() isize {
    const set = w.api.SetThreadDpiAwarenessContext orelse return 0;
    const old = set(w.dpi_per_monitor_v2);
    return if (old != 0) old else set(w.dpi_per_monitor);
}

fn dpiRestore(old: isize) void {
    if (old != 0) _ = w.api.SetThreadDpiAwarenessContext.?(old);
}

pub fn probe() backend.Probe {
    if (!w.load()) return .{ .reason = "user32, ole32 or oleaut32 could not be loaded" };
    _ = uia() catch return .{ .input = true, .reason = "UI Automation is not available (CoCreateInstance failed)" };
    return .{ .tree = true, .actions = true, .input = true };
}

// Capture.

pub fn capture(b: *dom.Builder, opts: backend.CaptureOptions) Error!void {
    const u = try uia();
    const dpi = dpiAware();
    defer dpiRestore(dpi);
    const hwnd = (if (opts.app.len > 0) findWindow(opts.app) else frontWindow()) orelse return error.NotFound;
    if (hung(hwnd)) return error.ActionFailed;
    var req = if (opts.max_nodes <= shallow_max_nodes) u.shallow else u.deep;
    const root = elementOf(u.a, hwnd, req) catch |e| blk: {
        // A tree too big to cache within the transaction timeout is read
        // level by level instead, within the deadline.
        if (req == u.shallow or e != error.ActionFailed or hung(hwnd)) return e;
        req = u.shallow;
        break :blk try elementOf(u.a, hwnd, req);
    };
    defer w.release(root);

    const snap = b.snap;
    const arena = snap.allocator();
    var pid: u32 = 0;
    _ = w.api.GetWindowThreadProcessId(hwnd, &pid);
    var title_buf: [512]u8 = undefined;
    const title = cachedString(root, .name, &title_buf);
    snap.pid = pid;
    snap.window = try arena.dupe(u8, title);
    var exe_buf: [512]u8 = undefined;
    const exe = processName(pid, &exe_buf);
    // Store apps run inside ApplicationFrameHost; their title names the app.
    snap.app = try arena.dupe(u8, if (exe.len == 0 or std.ascii.eqlIgnoreCase(exe, "ApplicationFrameHost")) title else exe);
    snap.screen = monitorOf(hwnd);

    var freq: i64 = 0;
    _ = w.QueryPerformanceFrequency(&freq);
    const budget: i64 = @intCast(@min(deadlineMs(opts), 600_000));
    var walker: Walker = .{ .b = b, .opts = opts, .deadline = ticks() +| @divTrunc(budget * freq, 1000) };
    defer if (walker.cut) {
        snap.complete = false;
        // The lazy read budget grows with `max_nodes`: running out of it
        // reports a full node budget, so the engine may read again with more.
        if (walker.lazy != null and walker.fetches == 0) b.max_nodes = snap.nodes.items.len;
    };
    if (req == u.shallow) {
        walker.lazy = req;
        walker.fetches = @intCast(@min(2 * opts.max_nodes, std.math.maxInt(u32)));
    }
    var tops: [4]w.HWND = undefined;
    const n = if (req == u.deep) popups(hwnd, pid, &tops) else 0;
    walk: {
        // Open menus first: they are what the user is busy with, and a big
        // window must not use up the node budget before them.
        for (tops[0..n]) |top| {
            if (ticks() > walker.deadline) {
                walker.cut = true;
                break;
            }
            const el = elementOf(u.a, top, req) catch |e| {
                // An open menu that did not answer in time is missing.
                if (e == error.ActionFailed) walker.cut = true;
                continue;
            };
            defer w.release(el);
            walker.visit(el, null, 0, 0, 0) catch |err| switch (err) {
                error.Full => {
                    walker.cut = true;
                    break :walk;
                },
                error.OutOfMemory => return error.OutOfMemory,
            };
        }
        walker.visit(root, null, 0, 0, 0) catch |err| switch (err) {
            error.Full => walker.cut = true,
            error.OutOfMemory => return error.OutOfMemory,
        };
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

fn ticks() i64 {
    var t: i64 = 0;
    _ = w.QueryPerformanceCounter(&t);
    return t;
}

fn hung(hwnd: w.HWND) bool {
    const f = w.api.IsHungAppWindow orelse return false;
    return f(hwnd) != 0;
}

/// The window's element with `req` cached. A provider rebuilding its tree
/// (a window that has just opened) can fail once or twice with E_FAIL, so
/// that is retried; a timeout means the app is hung and is final.
fn elementOf(a: *w.Automation, hwnd: w.HWND, req: *w.CacheRequest) Error!*w.Element {
    var tries: u8 = 1;
    while (true) : (tries += 1) {
        var el: ?*w.Element = null;
        const hr = a.vt.ElementFromHandleBuildCache(a, hwnd, req, &el);
        if (hr >= 0) return el orelse error.NotFound;
        const err = hresultError(hr);
        if (tries == 3 or err != error.ActionFailed or hr == w.UIA_E_TIMEOUT) return err;
        w.Sleep(30);
    }
}

/// The monitor the window is on, in virtual-desktop coordinates.
fn monitorOf(hwnd: w.HWND) dom.Rect {
    var mi: w.MONITORINFO = .{};
    if (w.api.MonitorFromWindow(hwnd, w.MONITOR_DEFAULTTONEAREST)) |m| if (w.api.GetMonitorInfoW(m, &mi) != 0) {
        const r = mi.rcMonitor;
        return tables.rectFromLtrb(r.left, r.top, r.right, r.bottom);
    };
    return .{ .w = w.api.GetSystemMetrics(w.SM_CXSCREEN), .h = w.api.GetSystemMetrics(w.SM_CYSCREEN) };
}

/// Fills `out` with the visible popups of process `pid` above `main` in
/// z-order: menus (class #32768) and windows `main` owns (dropdowns,
/// flyouts, XAML popups). Returns how many.
fn popups(main: w.HWND, pid: u32, out: []w.HWND) usize {
    const Search = struct {
        main: w.HWND,
        pid: u32,
        out: []w.HWND,
        n: usize = 0,

        fn each(hwnd: w.HWND, lparam: isize) callconv(.winapi) w.BOOL {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            // Windows below `main` cannot cover it.
            if (hwnd == s.main) return 0;
            if (w.api.IsWindowVisible(hwnd) == 0 or cloaked(hwnd)) return 1;
            var p: u32 = 0;
            _ = w.api.GetWindowThreadProcessId(hwnd, &p);
            if (p != s.pid) return 1;
            if (w.api.GetWindow(hwnd, w.GW_OWNER) != s.main) {
                var cls: [8]u16 = undefined;
                const len = w.api.GetClassNameW(hwnd, &cls, cls.len);
                const menu = std.unicode.utf8ToUtf16LeStringLiteral("#32768");
                if (len != menu.len or !std.mem.eql(u16, cls[0..menu.len], menu)) return 1;
            }
            s.out[s.n] = hwnd;
            s.n += 1;
            return @intFromBool(s.n < s.out.len);
        }
    };
    var s: Search = .{ .main = main, .pid = pid, .out = out };
    _ = w.api.EnumWindows(Search.each, @bitCast(@intFromPtr(&s)));
    return s.n;
}

/// True for a window DWM hides although it is "visible": a suspended Store
/// app, or one on another virtual desktop.
fn cloaked(hwnd: w.HWND) bool {
    const get = w.api.DwmGetWindowAttribute orelse return false;
    var v: u32 = 0;
    return get(hwnd, w.DWMWA_CLOAKED, &v, @sizeOf(u32)) >= 0 and v != 0;
}

const Walker = struct {
    b: *dom.Builder,
    opts: backend.CaptureOptions,
    /// Set when only the root and its children were cached: deeper levels
    /// are fetched per element, at most `fetches` more round trips.
    lazy: ?*w.CacheRequest = null,
    fetches: u32 = 0,
    /// QueryPerformanceCounter value after which no more round trips are made.
    deadline: i64,
    /// Set when the deadline or a budget left part of the tree unread.
    cut: bool = false,
    name_buf: [512]u8 = undefined,
    value_buf: [512]u8 = undefined,
    desc_buf: [512]u8 = undefined,

    /// Recursion bound, however deep layout containers nest.
    const max_raw_depth = 160;

    /// Adds `el` (unless it is hidden) and then its cached children, depth
    /// first. A hidden element's children attach to the nearest kept ancestor.
    /// `depth` counts only kept nodes that are not empty layout containers,
    /// since those are pruned later; web pages nest dozens of them.
    fn visit(wk: *Walker, el: *w.Element, parent: ?u32, kept_depth: u8, depth: u8, raw: u8) dom.Builder.AddError!void {
        if (wk.b.full()) return error.Full;
        // The cheap properties first: a long scrolled list has thousands of
        // offscreen items, and they need nothing else.
        var ct: i32 = 0;
        _ = el.vt.get_CachedControlType(el, &ct);
        const info = tables.controlTypeRole(ct);
        var rc: w.RECT = .{};
        _ = el.vt.get_CachedBoundingRectangle(el, &rc);
        const bounds = tables.rectFromLtrb(rc.left, rc.top, rc.right, rc.bottom);
        const offscreen = getBool(el, el.vt.get_CachedIsOffscreen);
        var me = parent;
        var child_kept_depth = kept_depth;
        var child_depth = depth;
        if (raw == 0 or !(wk.opts.visible_only and (offscreen or bounds.isEmpty()))) {
            var node = wk.read(el, info, bounds, offscreen);
            const layout = (node.role == .group or node.role == .other) and
                node.name.len == 0 and node.value.len == 0 and !node.actions.any();
            if (!layout) child_depth = depth +| 1;
            node.parent = parent;
            node.depth = kept_depth;
            node.handle = @intFromPtr(el);
            me = try wk.b.add(node);
            _ = el.vt.unk.AddRef(el);
            child_kept_depth = kept_depth +| 1;
        }
        if (child_depth > wk.opts.max_depth or raw >= max_raw_depth) return;
        // A scroll bar's arrows, pages and thumb cost tokens and add nothing
        // that scroll input does not do better.
        if (info.role == .scrollbar) return;

        var src = el;
        var fetched: ?*w.Element = null;
        defer if (fetched) |f| w.release(f);
        if (raw > 0) if (wk.lazy) |req| {
            // Each level read lazily is a round trip: bounded by count and time.
            if (wk.fetches == 0 or ticks() > wk.deadline) {
                wk.cut = true;
                return;
            }
            wk.fetches -= 1;
            const hr = el.vt.BuildUpdatedCache(el, req, &fetched);
            if (hr == w.UIA_E_TIMEOUT) wk.cut = true;
            if (hr < 0) return;
            src = fetched orelse return;
        };
        var arr_opt: ?*w.ElementArray = null;
        if (src.vt.GetCachedChildren(src, &arr_opt) < 0) return;
        const arr = arr_opt orelse return;
        defer w.release(arr);
        var len: i32 = 0;
        if (arr.vt.get_Length(arr, &len) < 0) return;
        var i: i32 = 0;
        while (i < len) : (i += 1) {
            var child: ?*w.Element = null;
            if (arr.vt.GetElement(arr, i, &child) < 0) continue;
            const c = child orelse continue;
            defer w.release(c);
            try wk.visit(c, me, child_kept_depth, child_depth, raw + 1);
        }
    }

    /// Builds a node from the element's cached properties. Strings point into
    /// the walker's buffers until `Builder.add` copies them.
    fn read(wk: *Walker, el: *w.Element, info: tables.RoleInfo, bounds: dom.Rect, offscreen: bool) dom.Node {
        var role = info.role;
        if (role == .window and cachedBool(el, w.P_IsDialog)) role = .dialog;

        const password = getBool(el, el.vt.get_CachedIsPassword);
        const has_value = cachedBool(el, w.P_IsValuePatternAvailable);
        const writable = has_value and !cachedBool(el, w.P_ValueIsReadOnly);
        const has_toggle = cachedBool(el, w.P_IsTogglePatternAvailable);
        const has_expand = cachedBool(el, w.P_IsExpandCollapsePatternAvailable);
        const has_select = cachedBool(el, w.P_IsSelectionItemPatternAvailable);
        const expand_state = if (has_expand) cachedI32(el, w.P_ExpandCollapseState) else 3; // 3: LeafNode

        var value: []const u8 = "";
        if (password or role == .link) {
            // Never read what a password field holds. A link's value is its
            // URL, which would double the text of a web page.
        } else if (has_value) {
            value = cachedVariantString(el, w.P_ValueValue, &wk.value_buf);
        } else if (role == .slider or role == .progressbar or role == .scrollbar or role == .spinbutton) {
            value = cachedNumber(el, w.P_RangeValueValue, &wk.value_buf);
        }

        const clickable = role == .button or role == .link or role == .menuitem;
        const editable_role = role == .textbox or role == .combobox or role == .document or role == .slider or role == .spinbutton;
        return .{
            .role = role,
            .raw_role = if (role == .other) info.raw else "",
            .name = cachedString(el, .name, &wk.name_buf),
            .description = cachedString(el, .help, &wk.desc_buf),
            .value = value,
            .bounds = bounds,
            .actions = .{
                .press = cachedBool(el, w.P_IsInvokePatternAvailable) or
                    (clickable and cachedBool(el, w.P_IsLegacyIAccessiblePatternAvailable)),
                .set_value = writable,
                .focus = getBool(el, el.vt.get_CachedIsKeyboardFocusable) and (writable or editable_role),
                .toggle = has_toggle,
                .select = has_select,
                .expand = has_expand and expand_state != 3,
                // Every item in a scrollable list supports ScrollItem; it only
                // matters for the ones out of view.
                .scroll = offscreen and cachedBool(el, w.P_IsScrollItemPatternAvailable),
            },
            .states = .{
                .focused = getBool(el, el.vt.get_CachedHasKeyboardFocus),
                .disabled = !getBool(el, el.vt.get_CachedIsEnabled),
                .checked = has_toggle and cachedI32(el, w.P_ToggleState) == 1,
                .selected = has_select and cachedBool(el, w.P_SelectionItemIsSelected),
                .expanded = expand_state == 1 or expand_state == 2,
                .editable = writable,
                .offscreen = offscreen,
                .password = password,
            },
        };
    }
};

fn getBool(el: *w.Element, getter: *const fn (w.This, *w.BOOL) callconv(.winapi) w.HRESULT) bool {
    var v: w.BOOL = 0;
    return getter(el, &v) >= 0 and v != 0;
}

/// Reads a cached BSTR property (name or help text) as UTF-8 into `buf`.
fn cachedString(el: *w.Element, which: enum { name, help }, buf: []u8) []const u8 {
    var s: ?w.BSTR = null;
    const hr = switch (which) {
        .name => el.vt.get_CachedName(el, &s),
        .help => el.vt.get_CachedHelpText(el, &s),
    };
    if (hr < 0) return "";
    defer w.api.SysFreeString(s);
    return bstrToUtf8(s, buf);
}

fn bstrToUtf8(s: ?w.BSTR, buf: []u8) []const u8 {
    const p = s orelse return "";
    // A UTF-16 unit takes at most 3 bytes; the builder caps text well below this.
    var n = @min(w.api.SysStringLen(s), buf.len / 3);
    if (n > 0 and p[n - 1] >= 0xD800 and p[n - 1] <= 0xDBFF) n -= 1;
    return tables.utf16ToUtf8(buf, p[0..n]);
}

/// Reads a cached property as a VARIANT. The caller clears it.
fn cachedVariant(el: *w.Element, prop: i32) w.VARIANT {
    var v: w.VARIANT = .{};
    if (el.vt.GetCachedPropertyValue(el, prop, &v) < 0) return .{};
    return v;
}

/// A VT_BOOL property; false when absent, unsupported or of another type.
fn cachedBool(el: *w.Element, prop: i32) bool {
    var v = cachedVariant(el, prop);
    defer _ = w.api.VariantClear(&v);
    return v.vt == w.VT_BOOL and v.v.b != 0;
}

/// A VT_I4 property (an enum such as ToggleState); -1 when absent.
fn cachedI32(el: *w.Element, prop: i32) i32 {
    var v = cachedVariant(el, prop);
    defer _ = w.api.VariantClear(&v);
    return if (v.vt == w.VT_I4) v.v.i4 else -1;
}

/// A VT_BSTR property as UTF-8; empty when absent. An unsupported property
/// comes back as UIA's "not supported" object, which this also skips.
fn cachedVariantString(el: *w.Element, prop: i32, buf: []u8) []const u8 {
    var v = cachedVariant(el, prop);
    defer _ = w.api.VariantClear(&v);
    return if (v.vt == w.VT_BSTR) bstrToUtf8(v.v.bstr, buf) else "";
}

/// A VT_R8 property (RangeValue.Value) as a short number.
fn cachedNumber(el: *w.Element, prop: i32, buf: []u8) []const u8 {
    var v = cachedVariant(el, prop);
    defer _ = w.api.VariantClear(&v);
    return if (v.vt == w.VT_R8) tables.formatNumber(buf, v.v.r8) else "";
}

/// The exe name of a process without ".exe", or "" when it cannot be read.
fn processName(pid: u32, buf: []u8) []const u8 {
    const h = w.OpenProcess(w.PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) orelse return "";
    defer _ = w.CloseHandle(h);
    var path: [520]u16 = undefined;
    var len: u32 = path.len;
    if (w.QueryFullProcessImageNameW(h, 0, &path, &len) == 0) return "";
    const full = path[0..@min(len, path.len)];
    const base = if (std.mem.lastIndexOfScalar(u16, full, '\\')) |i| full[i + 1 ..] else full;
    return tables.fileStem(tables.utf16ToUtf8(buf, base));
}

/// The frontmost top-level window whose process name or title matches
/// `app`: best a process name that equals, starts with or has a word
/// starting with `app`, then a title word, then `app` anywhere in either.
fn findWindow(app: []const u8) ?w.HWND {
    const Search = struct {
        needle: []const u8,
        best: ?w.HWND = null,
        score: u8 = 0,

        fn each(hwnd: w.HWND, lparam: isize) callconv(.winapi) w.BOOL {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            if (w.api.IsWindowVisible(hwnd) == 0 or w.api.GetWindow(hwnd, w.GW_OWNER) != null or cloaked(hwnd)) return 1;
            if (@as(u32, @bitCast(w.api.GetWindowLongW(hwnd, w.GWL_EXSTYLE))) & w.WS_EX_TOOLWINDOW != 0) return 1;
            var wide: [256]u16 = undefined;
            const n = w.api.GetWindowTextW(hwnd, &wide, wide.len);
            if (n <= 0) return 1;
            var title_buf: [768]u8 = undefined;
            var exe_buf: [512]u8 = undefined;
            var pid: u32 = 0;
            _ = w.api.GetWindowThreadProcessId(hwnd, &pid);
            const exe = processName(pid, &exe_buf);
            const title = tables.utf16ToUtf8(&title_buf, wide[0..@intCast(n)]);
            const by_exe = tables.matchScore(exe, s.needle);
            const score: u8 = if (by_exe > 0)
                by_exe + 2
            else if (tables.matchScore(title, s.needle) > 0)
                2
            else
                @intFromBool(std.ascii.findIgnoreCase(exe, s.needle) != null or std.ascii.findIgnoreCase(title, s.needle) != null);
            if (score > s.score) {
                s.score = score;
                s.best = hwnd;
            }
            return @intFromBool(score < 5); // stop at an exact process name
        }
    };
    var s: Search = .{ .needle = app };
    _ = w.api.EnumWindows(Search.each, @bitCast(@intFromPtr(&s)));
    return s.best;
}

/// The window a request with no `app` reads: the foreground window, unless
/// it is the engine's own (Glide runs in Vouy's window, which is in front
/// while the user types). Then it is the frontmost app window of another
/// process below it in z-order (EnumWindows order), or none. Always-on-top
/// windows above it are passed over.
fn frontWindow() ?w.HWND {
    const fg = w.api.GetForegroundWindow() orelse return null;
    const self = w.GetCurrentProcessId();
    var fg_pid: u32 = 0;
    _ = w.api.GetWindowThreadProcessId(fg, &fg_pid);
    if (tables.foregroundIsTarget(fg_pid, self)) return fg;
    const Search = struct {
        self: u32,
        fg: w.HWND,
        /// Set once the enumeration has passed the foreground window.
        below: bool = false,
        found: ?w.HWND = null,

        fn each(hwnd: w.HWND, lparam: isize) callconv(.winapi) w.BOOL {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            if (hwnd == s.fg) {
                s.below = true;
                return 1;
            }
            var pid: u32 = 0;
            _ = w.api.GetWindowThreadProcessId(hwnd, &pid);
            if (pid == s.self) return 1;
            var title: [2]u16 = undefined;
            const facts: tables.WindowFacts = .{
                .pid = pid,
                .visible = w.api.IsWindowVisible(hwnd) != 0,
                .owned = w.api.GetWindow(hwnd, w.GW_OWNER) != null,
                .tool = @as(u32, @bitCast(w.api.GetWindowLongW(hwnd, w.GWL_EXSTYLE))) & w.WS_EX_TOOLWINDOW != 0,
                .cloaked = cloaked(hwnd),
                .iconic = w.api.IsIconic(hwnd) != 0,
                .titled = w.api.GetWindowTextW(hwnd, &title, title.len) > 0,
                .above = !s.below,
            };
            if (!tables.standsIn(facts, s.self)) return 1;
            s.found = hwnd;
            return 0;
        }
    };
    var s: Search = .{ .self = self, .fg = fg };
    _ = w.api.EnumWindows(Search.each, @bitCast(@intFromPtr(&s)));
    return s.found;
}

/// The open app windows for the `apps` op, in z-order (EnumWindows order,
/// topmost first), the foreground window marked `front`. Compile-checked
/// only. Titles and process names are copied into `a`.
pub fn listApps(a: std.mem.Allocator, out: *std.ArrayList(backend.AppWindow)) Error!void {
    const Collect = struct {
        a: std.mem.Allocator,
        out: *std.ArrayList(backend.AppWindow),
        self: u32,
        fg: ?w.HWND,
        failed: bool = false,

        fn each(hwnd: w.HWND, lparam: isize) callconv(.winapi) w.BOOL {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            var pid: u32 = 0;
            _ = w.api.GetWindowThreadProcessId(hwnd, &pid);
            var wide: [256]u16 = undefined;
            const n = w.api.GetWindowTextW(hwnd, &wide, wide.len);
            const facts: tables.WindowFacts = .{
                .pid = pid,
                .visible = w.api.IsWindowVisible(hwnd) != 0,
                .owned = w.api.GetWindow(hwnd, w.GW_OWNER) != null,
                .tool = @as(u32, @bitCast(w.api.GetWindowLongW(hwnd, w.GWL_EXSTYLE))) & w.WS_EX_TOOLWINDOW != 0,
                .cloaked = cloaked(hwnd),
                .iconic = w.api.IsIconic(hwnd) != 0,
                .titled = n > 0,
            };
            if (!tables.listed(facts, s.self)) return 1;
            var title_buf: [768]u8 = undefined;
            var exe_buf: [512]u8 = undefined;
            const title = tables.utf16ToUtf8(&title_buf, wide[0..@intCast(n)]);
            const exe = processName(pid, &exe_buf);
            const entry: backend.AppWindow = .{
                .app = s.a.dupe(u8, exe) catch {
                    s.failed = true;
                    return 0;
                },
                .title = s.a.dupe(u8, title) catch {
                    s.failed = true;
                    return 0;
                },
                .front = s.fg != null and hwnd == s.fg.?,
                .minimized = facts.iconic,
            };
            s.out.append(s.a, entry) catch {
                s.failed = true;
                return 0;
            };
            return 1;
        }
    };
    try sys();
    var c: Collect = .{ .a = a, .out = out, .self = w.GetCurrentProcessId(), .fg = w.api.GetForegroundWindow() };
    _ = w.api.EnumWindows(Collect.each, @bitCast(@intFromPtr(&c)));
    if (c.failed) return error.OutOfMemory;
}

/// ValuePattern.CurrentValue as UTF-8, to check a `set_value`; null when the
/// element has no ValuePattern.
pub fn readValue(handle: usize, buf: []u8) ?[]const u8 {
    if (handle == 0) return null;
    sys() catch return null;
    _ = comInit();
    const p = (pattern(@ptrFromInt(handle), w.set_value) catch return null) orelse return null;
    defer releaseUnknown(p);
    var s: ?w.BSTR = null;
    // IUIAutomationValuePattern::get_CurrentValue, the slot after SetValue.
    if (w.slot(*const fn (w.This, *?w.BSTR) callconv(.winapi) w.HRESULT, p, w.set_value.slot + 1)(p, &s) < 0) return null;
    defer w.api.SysFreeString(s);
    const units = s orelse return "";
    return tables.utf16ToUtf8(buf, units[0..w.api.SysStringLen(s)]);
}

pub fn releaseHandle(handle: usize) void {
    if (handle == 0) return;
    const el: *w.Element = @ptrFromInt(handle);
    w.release(el);
}

// Element actions.

pub fn perform(handle: usize, action: backend.Action, value: []const u8) Error!void {
    if (handle == 0) return error.NotFound;
    try sys();
    _ = comInit();
    const el: *w.Element = @ptrFromInt(handle);
    // Patterns to try, in order. Press keeps the legacy default action last:
    // on a list item it is often "Double Click", which opens the item.
    const chain: []const w.Method = switch (action) {
        .press => &.{ w.invoke, w.toggle, w.select, w.legacy_default_action },
        .toggle => &.{ w.toggle, w.invoke },
        .select => &.{w.select},
        .expand => &.{w.expand},
        .collapse => &.{w.collapse},
        .scroll_into_view => &.{w.scroll_into_view},
        .set_value => return setValue(el, value),
        .show_menu => return showMenu(el),
        .focus => {
            const hr = el.vt.SetFocus(el);
            if (hr < 0) return hresultError(hr);
            return;
        },
    };
    for (chain) |m| if (try call(el, m)) return;
    // SELFLAG_TAKEFOCUS | SELFLAG_TAKESELECTION, for MSAA-only lists.
    if (action == .select and try callI32(el, w.legacy_select, 3)) return;
    return error.ActionFailed;
}

/// Gets pattern `m` from the element, or null when it does not support it.
fn pattern(el: *w.Element, m: w.Method) Error!?*anyopaque {
    var p: ?*anyopaque = null;
    const hr = el.vt.GetCurrentPatternAs(el, m.pattern, m.iid, &p);
    if (hr == w.UIA_E_ELEMENTNOTAVAILABLE) return error.NotFound;
    if (hr == w.UIA_E_TIMEOUT) return error.ActionFailed; // the app is not responding
    if (hr < 0) return null;
    return p;
}

/// Whether a pattern method did its job. A timeout counts: the app got the
/// call and is busy, usually in a modal dialog the action opened, and trying
/// another way would act twice.
fn done(hr: w.HRESULT) Error!bool {
    if (hr == w.UIA_E_ELEMENTNOTAVAILABLE) return error.NotFound;
    return hr >= 0 or hr == w.UIA_E_TIMEOUT;
}

fn releaseUnknown(p: *anyopaque) void {
    _ = w.slot(*const fn (w.This) callconv(.winapi) u32, p, 2)(p);
}

/// Runs a pattern method that takes no arguments. False when the element
/// lacks the pattern or the method fails, so the caller can try the next.
fn call(el: *w.Element, m: w.Method) Error!bool {
    const p = try pattern(el, m) orelse return false;
    defer releaseUnknown(p);
    return done(w.slot(w.Fn0, p, m.slot)(p));
}

fn callI32(el: *w.Element, m: w.Method, arg: i32) Error!bool {
    const p = try pattern(el, m) orelse return false;
    defer releaseUnknown(p);
    return done(w.slot(w.FnI32, p, m.slot)(p, arg));
}

/// ValuePattern.SetValue, or LegacyIAccessible.SetValue for older controls.
fn setValue(el: *w.Element, value: []const u8) Error!void {
    var len: u32 = 0;
    var it: tables.Utf16Iter = .{ .s = value };
    while (it.next()) |_| len += 1;
    const bstr = w.api.SysAllocStringLen(null, len) orelse return error.OutOfMemory;
    defer w.api.SysFreeString(bstr);
    it = .{ .s = value };
    var i: usize = 0;
    while (it.next()) |u| : (i += 1) bstr[i] = u;
    bstr[len] = 0; // the allocation always has room for the terminator

    for ([_]w.Method{ w.set_value, w.legacy_set_value }) |m| {
        const p = try pattern(el, m) orelse continue;
        defer releaseUnknown(p);
        if (try done(w.slot(w.FnBstr, p, m.slot)(p, bstr))) return;
    }
    return error.ActionFailed;
}

/// IUIAutomationElement3::ShowContextMenu (Windows 8.1+). No synthetic
/// Shift+F10 here: input belongs to the engine's fallback, which honours
/// `ghost`, the read-by-name rule and the emergency stop and reports
/// `via=input`, so a failure is returned for it to decide.
fn showMenu(el: *w.Element) Error!void {
    var e3: ?*anyopaque = null;
    if (el.vt.unk.QueryInterface(el, &w.IID_IUIAutomationElement3, &e3) < 0) return error.Unsupported;
    const p = e3 orelse return error.Unsupported;
    defer releaseUnknown(p);
    if (!try done(w.slot(w.Fn0, p, w.element3_show_context_menu)(p))) return error.ActionFailed;
}

// Synthetic input.

/// A fixed batch of INPUT records, sent with as few SendInput calls as fit.
const Batch = struct {
    items: [64]w.INPUT = undefined,
    len: usize = 0,
    /// Where the last absolute move leaves the pointer, in screen pixels.
    to: ?[2]i32 = null,

    fn push(bt: *Batch, in: w.INPUT) Error!void {
        if (bt.len == bt.items.len) try bt.flush();
        var tagged = in;
        if (in.type == w.INPUT_MOUSE) tagged.u.mi.dwExtraInfo = input_tag else tagged.u.ki.dwExtraInfo = input_tag;
        bt.items[bt.len] = tagged;
        bt.len += 1;
    }

    fn flush(bt: *Batch) Error!void {
        if (bt.len == 0) return;
        const n = bt.len;
        bt.len = 0;
        const sent = w.GetTickCount();
        const done_n = w.api.SendInput(@intCast(n), &bt.items, @sizeOf(w.INPUT));
        if (done_n > 0) noteOwnInput(sent, bt.to);
        // Another desktop (UAC, the lock screen) in front refuses input.
        if (done_n != n) return error.PermissionDenied;
    }

    fn mouse(bt: *Batch, flags: u32, dx: i32, dy: i32, data: i32) Error!void {
        try bt.push(.{ .type = w.INPUT_MOUSE, .u = .{ .mi = .{ .dx = dx, .dy = dy, .mouseData = @bitCast(data), .dwFlags = flags } } });
    }

    /// An absolute move over the whole virtual desktop.
    fn moveTo(bt: *Batch, x: i32, y: i32) Error!void {
        const vx = w.api.GetSystemMetrics(w.SM_XVIRTUALSCREEN);
        const vy = w.api.GetSystemMetrics(w.SM_YVIRTUALSCREEN);
        const cx = w.api.GetSystemMetrics(w.SM_CXVIRTUALSCREEN);
        const cy = w.api.GetSystemMetrics(w.SM_CYVIRTUALSCREEN);
        try bt.mouse(w.MOUSEEVENTF_MOVE | w.MOUSEEVENTF_ABSOLUTE | w.MOUSEEVENTF_VIRTUALDESK, tables.absCoord(x, vx, cx), tables.absCoord(y, vy, cy), 0);
        bt.to = .{ std.math.clamp(x, vx, vx +| @max(cx, 1) - 1), std.math.clamp(y, vy, vy +| @max(cy, 1) - 1) };
    }

    fn key(bt: *Batch, vk: tables.Vk, up: bool) Error!void {
        var flags: u32 = if (up) w.KEYEVENTF_KEYUP else 0;
        if (vk.ext) flags |= w.KEYEVENTF_EXTENDEDKEY;
        const scan: u16 = @truncate(w.api.MapVirtualKeyW(vk.code, 0) & 0xFF); // MAPVK_VK_TO_VSC
        try bt.push(.{ .type = w.INPUT_KEYBOARD, .u = .{ .ki = .{ .wVk = vk.code, .wScan = scan, .dwFlags = flags } } });
    }

    fn unit(bt: *Batch, u: u16) Error!void {
        for ([_]u32{ 0, w.KEYEVENTF_KEYUP }) |up| {
            try bt.push(.{ .type = w.INPUT_KEYBOARD, .u = .{ .ki = .{ .wScan = u, .dwFlags = w.KEYEVENTF_UNICODE | up } } });
        }
    }

    /// Presses `vk` with modifiers held, in one batch.
    fn combo(bt: *Batch, vk: tables.Vk, mods: backend.Modifiers) Error!void {
        const mod_keys = [_]struct { bool, tables.Vk }{
            .{ mods.ctrl, .{ .code = tables.vk_control } },
            .{ mods.alt, .{ .code = tables.vk_menu } },
            .{ mods.shift, .{ .code = tables.vk_shift } },
            .{ mods.super, .{ .code = tables.vk_lwin, .ext = true } },
        };
        for (mod_keys) |m| if (m[0]) try bt.key(m[1], false);
        try bt.key(vk, false);
        try bt.key(vk, true);
        var i = mod_keys.len;
        while (i > 0) {
            i -= 1;
            if (mod_keys[i][0]) try bt.key(mod_keys[i][1], true);
        }
    }
};

fn buttonFlags(button: backend.Button) [2]u32 {
    return switch (button) {
        .left => .{ w.MOUSEEVENTF_LEFTDOWN, w.MOUSEEVENTF_LEFTUP },
        .right => .{ w.MOUSEEVENTF_RIGHTDOWN, w.MOUSEEVENTF_RIGHTUP },
        .middle => .{ w.MOUSEEVENTF_MIDDLEDOWN, w.MOUSEEVENTF_MIDDLEUP },
    };
}

pub fn input(ev: backend.InputEvent) Error!void {
    try sys();
    const dpi = dpiAware();
    defer dpiRestore(dpi);
    var bt: Batch = .{};
    switch (ev) {
        .move => |m| try bt.moveTo(m.x, m.y),
        .click => |c| {
            const f = buttonFlags(c.button);
            try bt.moveTo(c.x, c.y);
            for (0..std.math.clamp(c.count, 1, 3)) |_| {
                try bt.mouse(f[0], 0, 0, 0);
                try bt.mouse(f[1], 0, 0, 0);
            }
        },
        .drag => |d| {
            // Drag-and-drop loops poll the button state, so give the target
            // time to see the press and the motion before the release.
            try bt.moveTo(d.x, d.y);
            try bt.mouse(w.MOUSEEVENTF_LEFTDOWN, 0, 0, 0);
            try bt.flush();
            errdefer {
                bt.len = 0;
                bt.mouse(w.MOUSEEVENTF_LEFTUP, 0, 0, 0) catch {};
                bt.flush() catch {};
            }
            w.Sleep(40);
            const steps = 12;
            for (1..steps + 1) |i| {
                try bt.moveTo(tables.lerp(d.x, d.to_x, @intCast(i), steps), tables.lerp(d.y, d.to_y, @intCast(i), steps));
                try bt.flush();
                w.Sleep(8);
            }
            w.Sleep(40);
            try bt.mouse(w.MOUSEEVENTF_LEFTUP, 0, 0, 0);
        },
        .scroll => |s| {
            try bt.moveTo(s.x, s.y);
            const lim = 1000; // notches; keeps the delta inside an i32
            if (s.dy != 0) try bt.mouse(w.MOUSEEVENTF_WHEEL, 0, 0, std.math.clamp(s.dy, -lim, lim) * w.WHEEL_DELTA);
            if (s.dx != 0) try bt.mouse(w.MOUSEEVENTF_HWHEEL, 0, 0, std.math.clamp(s.dx, -lim, lim) * w.WHEEL_DELTA);
        },
        .key => |k| try keyCombo(&bt, k.key, k.mods),
        .text => |t| {
            var it: tables.Utf16Iter = .{ .s = t };
            while (it.next()) |u| switch (u) {
                '\r' => {},
                '\n' => try bt.combo(.{ .code = tables.vk_return }, .{}),
                '\t' => try bt.combo(.{ .code = tables.vk_tab }, .{}),
                else => try bt.unit(u),
            };
        },
    }
    try bt.flush();
}

/// A named key or a single character. Characters use the current layout's
/// key (VkKeyScanW), adding the Shift, Ctrl or Alt it needs. A character the
/// layout cannot type is sent as a Unicode character, but only on its own:
/// with modifiers that would insert it instead of running the shortcut.
fn keyCombo(bt: *Batch, key: []const u8, mods: backend.Modifiers) Error!void {
    if (tables.namedKey(key)) |vk| return bt.combo(vk, mods);
    var it: tables.Utf16Iter = .{ .s = key };
    const first = it.next() orelse return error.ActionFailed;
    const second = it.next();
    if (second != null and !(first >= 0xD800 and first <= 0xDBFF and it.next() == null)) return error.ActionFailed;
    // "ctrl+A" means Ctrl+A, not Ctrl+Shift+A.
    const ch: u16 = if (first < 0x80) std.ascii.toLower(@intCast(first)) else first;
    const scan = if (second == null) w.api.VkKeyScanW(ch) else -1;
    if (scan == -1) {
        if (@as(u8, @bitCast(mods)) != 0) return error.ActionFailed;
        try bt.unit(first);
        if (second) |s| try bt.unit(s);
        return;
    }
    const bits: u8 = @intCast((scan >> 8) & 0xFF);
    var m = mods;
    m.shift = m.shift or bits & 1 != 0;
    m.ctrl = m.ctrl or bits & 2 != 0;
    m.alt = m.alt or bits & 4 != 0;
    try bt.combo(.{ .code = @intCast(scan & 0xFF) }, m);
}

// Ghost input: window messages posted to one control.

/// Delivers `ev` to the control under the point (pointer events) or the
/// focused control (keys, text) of `pid`'s window as posted window messages,
/// so the user's pointer, the keyboard focus and the foreground window stay
/// as they are. Only classic Win32 controls take this reliably (see
/// `tables.ghostClass`); others return `error.Unsupported`. A control that
/// reads `GetKeyState` or raw input may still ignore it. Modifier combos are
/// not offered: posted messages cannot hold Ctrl or Alt down. Keys and text
/// need the app to be active (see `focusTarget`), and text must not hold a
/// tab or newline. Pointer events need Windows 10 1607 or later, which can
/// tell a window's DPI. Compile-checked only.
pub fn ghostInput(ev: backend.InputEvent, pid: i64) Error!void {
    try sys();
    const g = w.ghost() orelse return error.Unsupported;
    const dpi = dpiAware();
    defer dpiRestore(dpi);
    switch (ev) {
        .move => |m| {
            const t = try pointTarget(g, pid, m.x, m.y);
            const p = t.client(m.x, m.y);
            try post(g, t.hwnd, tables.wm_mousemove, 0, tables.pointLparam(p[0], p[1]));
        },
        .click => |c| {
            const t = try pointTarget(g, pid, c.x, c.y);
            const p = t.client(c.x, c.y);
            var msgs: [7]tables.Msg = undefined;
            const dbl = g.GetClassLongW(t.hwnd, w.GCL_STYLE) & w.CS_DBLCLKS != 0;
            const n = tables.clickMessages(&msgs, c.button, p[0], p[1], c.count, dbl);
            for (msgs[0..n]) |m| try post(g, t.hwnd, m.msg, m.wparam, m.lparam);
        },
        .drag => |d| {
            // After the press the control has the pointer, so every point
            // is in its client coordinates, inside it or not.
            const t = try pointTarget(g, pid, d.x, d.y);
            const p = t.client(d.x, d.y);
            try post(g, t.hwnd, tables.wm_mousemove, 0, tables.pointLparam(p[0], p[1]));
            try post(g, t.hwnd, tables.wm_lbuttondown, tables.mk_lbutton, tables.pointLparam(p[0], p[1]));
            const steps = 12;
            for (1..steps + 1) |i| {
                const q = t.client(tables.lerp(d.x, d.to_x, @intCast(i), steps), tables.lerp(d.y, d.to_y, @intCast(i), steps));
                try post(g, t.hwnd, tables.wm_mousemove, tables.mk_lbutton, tables.pointLparam(q[0], q[1]));
            }
            const end = t.client(d.to_x, d.to_y);
            try post(g, t.hwnd, tables.wm_lbuttonup, 0, tables.pointLparam(end[0], end[1]));
        },
        .scroll => |sc| {
            // Wheel messages carry screen coordinates, which a control that
            // is not per-monitor DPI aware reads in its own pixels.
            const t = try pointTarget(g, pid, sc.x, sc.y);
            var pt: w.POINT = .{ .x = sc.x, .y = sc.y };
            if (t.dpi.scaled()) {
                const logical = g.PhysicalToLogicalPointForPerMonitorDPI orelse return error.Unsupported;
                if (logical(t.hwnd, &pt) == 0) return error.Unsupported;
            }
            const lp = tables.pointLparam(pt.x, pt.y);
            if (sc.dy != 0) try post(g, t.hwnd, tables.wm_mousewheel, tables.wheelWparam(sc.dy), lp);
            if (sc.dx != 0) try post(g, t.hwnd, tables.wm_mousehwheel, tables.wheelWparam(sc.dx), lp);
        },
        .key => |k| {
            if (@as(u8, @bitCast(k.mods)) != 0) return error.Unsupported;
            const hwnd = try focusTarget(g, pid);
            if (tables.namedKey(k.key)) |vk| {
                // The app's TranslateMessage makes the WM_CHAR of Enter,
                // Tab, Backspace and Escape from the key-down.
                const scan: u16 = @truncate(w.api.MapVirtualKeyW(vk.code, 0));
                try post(g, hwnd, tables.wm_keydown, vk.code, tables.keyLparam(scan, vk.ext, false));
                try post(g, hwnd, tables.wm_keyup, vk.code, tables.keyLparam(scan, vk.ext, true));
                return;
            }
            var it: tables.Utf16Iter = .{ .s = k.key };
            const first = it.next() orelse return error.ActionFailed;
            const second = it.next();
            if (second != null and !(first >= 0xD800 and first <= 0xDBFF and it.next() == null)) return error.ActionFailed;
            try post(g, hwnd, tables.wm_char, first, 1);
            if (second) |u| try post(g, hwnd, tables.wm_char, u, 1);
        },
        .text => |t| {
            // Typed, a tab or newline moves the focus or presses the default
            // button, which posted characters cannot follow: the caller sends
            // those as keys.
            if (!tables.ghostTextAllowed(t)) return error.Unsupported;
            const hwnd = try focusTarget(g, pid);
            var it: tables.Utf16Iter = .{ .s = t };
            while (it.next()) |u| {
                if (u != '\r') try post(g, hwnd, tables.wm_char, u, 1);
            }
        },
    }
}

fn post(g: *const w.Ghost, hwnd: w.HWND, msg: u32, wparam: usize, lparam: isize) Error!void {
    if (g.PostMessageW(hwnd, msg, wparam, lparam) != 0) return;
    // Gone, or a process at a higher integrity level (UIPI).
    return if (g.IsWindow(hwnd) == 0) error.NotFound else error.PermissionDenied;
}

/// A control to post pointer messages to.
const GhostTarget = struct {
    hwnd: w.HWND,
    /// The top-left corner of its client area, in screen pixels.
    ox: i32,
    oy: i32,
    dpi: tables.DpiScale,

    /// Screen point (x, y) in the control's client coordinates, in its own
    /// pixels: Windows does not rescale posted messages for a control that
    /// is not per-monitor DPI aware, as it does the input it routes.
    fn client(t: GhostTarget, x: i32, y: i32) [2]i32 {
        return .{ t.dpi.apply(@as(i64, x) - t.ox), t.dpi.apply(@as(i64, y) - t.oy) };
    }
};

/// The deepest child window under screen point (x, y) inside `pid`'s
/// topmost window there. Refused unless real input would reach it too (it
/// and its ancestors are enabled, and it is not a Static or group box that
/// real clicks pass through) and it and its ancestors pass
/// `tables.ghostAllowed`.
fn pointTarget(g: *const w.Ghost, pid: i64, x: i32, y: i32) Error!GhostTarget {
    const top = topWindowAt(g, pid, x, y) orelse return error.NotFound;
    var hit = top;
    for (0..16) |_| {
        var pt: w.POINT = .{ .x = x, .y = y };
        if (g.ScreenToClient(hit, &pt) == 0) return error.NotFound;
        const child = g.RealChildWindowFromPoint(hit, pt) orelse break;
        if (child == hit) break;
        hit = child;
    }
    // Windows routes no mouse input to a disabled window (an owner behind a
    // modal dialog among them), and classic controls do not check again.
    var cur = hit;
    for (0..64) |_| {
        if (g.IsWindowEnabled(cur) == 0) return error.Unsupported;
        if (cur == top) break;
        cur = g.GetAncestor(cur, w.GA_PARENT) orelse break;
    }
    var cb: [128]u8 = undefined;
    const style: u32 = @bitCast(w.api.GetWindowLongW(hit, w.GWL_STYLE));
    if (tables.ghostHitPassesThrough(className(hit, &cb), style)) return error.Unsupported;
    try checkGhostClass(g, hit, top);
    var pt: w.POINT = .{ .x = x, .y = y };
    if (g.ScreenToClient(hit, &pt) == 0) return error.NotFound;
    return .{
        .hwnd = hit,
        .ox = @intCast(std.math.clamp(@as(i64, x) - pt.x, std.math.minInt(i32), std.math.maxInt(i32))),
        .oy = @intCast(std.math.clamp(@as(i64, y) - pt.y, std.math.minInt(i32), std.math.maxInt(i32))),
        .dpi = try dpiOf(g, hit),
    };
}

/// The DPI `hwnd` draws at and its monitor's. Unsupported before Windows 10
/// 1607, which cannot tell a window's DPI.
fn dpiOf(g: *const w.Ghost, hwnd: w.HWND) Error!tables.DpiScale {
    const for_window = g.GetDpiForWindow orelse return error.Unsupported;
    const for_monitor = g.GetDpiForMonitor orelse return error.Unsupported;
    const mon = w.api.MonitorFromWindow(hwnd, w.MONITOR_DEFAULTTONEAREST) orelse return error.Unsupported;
    const wd = for_window(hwnd);
    var mx: u32 = 0;
    var my: u32 = 0;
    if (wd == 0 or for_monitor(mon, 0, &mx, &my) < 0 or mx == 0) return error.Unsupported;
    return .{ .window = wd, .monitor = mx };
}

/// The control with the keyboard focus in `pid`'s front window, from its
/// thread's input state. Only an active app has one: when another app is
/// activated, Windows clears the old thread's focus (dialog boxes save and
/// restore their own), so keys for an app in the background are refused
/// rather than sent to its top-level window. A dialog box itself is refused
/// too: it reads characters as mnemonics.
fn focusTarget(g: *const w.Ghost, pid: i64) Error!w.HWND {
    const top = (if (pid > 0) topWindowOf(g, pid, null) else frontWindow()) orelse return error.NotFound;
    var top_pid: u32 = 0;
    // Thread 0 would mean the foreground thread: `top` has just closed.
    const tid = w.api.GetWindowThreadProcessId(top, &top_pid);
    if (tid == 0 or (pid > 0 and top_pid != pid)) return error.NotFound;
    var info: w.GUITHREADINFO = .{};
    if (g.GetGUIThreadInfo(tid, &info) == 0) return error.Unsupported;
    const focus = info.hwndFocus orelse return error.Unsupported;
    var owner: u32 = 0;
    if (w.api.GetWindowThreadProcessId(focus, &owner) == 0 or owner != top_pid) return error.NotFound;
    var cb: [128]u8 = undefined;
    if (!tables.ghostFocusAllowed(className(focus, &cb))) return error.Unsupported;
    // A focus in another top-level window of the thread is still the app's.
    const root = g.GetAncestor(focus, w.GA_ROOT) orelse top;
    try checkGhostClass(g, focus, root);
    return focus;
}

/// Refuses unless `hit` is a class that takes posted input and neither its
/// nearest ancestors nor its top-level window `top` is a refused one.
fn checkGhostClass(g: *const w.Ghost, hit: w.HWND, top: w.HWND) Error!void {
    var bufs: [9][128]u8 = undefined;
    var chain: [8][]const u8 = undefined;
    var n: usize = 0;
    const hit_class = className(hit, &bufs[8]);
    var cur = hit;
    while (cur != top and n < 7) {
        cur = g.GetAncestor(cur, w.GA_PARENT) orelse break;
        chain[n] = className(cur, &bufs[n]);
        n += 1;
    }
    // Deeper than that: the top-level window is still checked.
    if (cur != top) {
        chain[n] = className(top, &bufs[n]);
        n += 1;
    }
    if (!tables.ghostAllowed(hit_class, chain[0..n])) return error.Unsupported;
}

fn className(hwnd: w.HWND, buf: *[128]u8) []const u8 {
    var wide: [128]u16 = undefined;
    const n = w.api.GetClassNameW(hwnd, &wide, wide.len);
    return if (n > 0) tables.utf16ToUtf8(buf, wide[0..@intCast(n)]) else "";
}

/// `pid`'s topmost shown window that contains screen point (x, y), or with
/// `pid` 0 the engine's front window when it contains the point.
fn topWindowAt(g: *const w.Ghost, pid: i64, x: i32, y: i32) ?w.HWND {
    if (pid <= 0) {
        const fw = frontWindow() orelse return null;
        return if (contains(g, fw, x, y)) fw else null;
    }
    return topWindowOf(g, pid, .{ .x = x, .y = y });
}

fn contains(g: *const w.Ghost, hwnd: w.HWND, x: i32, y: i32) bool {
    var r: w.RECT = .{};
    if (g.GetWindowRect(hwnd, &r) == 0) return false;
    return x >= r.left and x < r.right and y >= r.top and y < r.bottom;
}

/// The first shown, uncloaked, unminimized top-level window of `pid` in
/// z-order, optionally the first one containing `at`.
fn topWindowOf(g: *const w.Ghost, pid: i64, at: ?w.POINT) ?w.HWND {
    if (pid <= 0 or pid > std.math.maxInt(u32)) return null;
    const Search = struct {
        g: *const w.Ghost,
        pid: u32,
        at: ?w.POINT,
        found: ?w.HWND = null,

        fn each(hwnd: w.HWND, lparam: isize) callconv(.winapi) w.BOOL {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            var owner: u32 = 0;
            _ = w.api.GetWindowThreadProcessId(hwnd, &owner);
            if (owner != s.pid or w.api.IsWindowVisible(hwnd) == 0 or w.api.IsIconic(hwnd) != 0 or cloaked(hwnd)) return 1;
            if (s.at) |p| if (!contains(s.g, hwnd, p.x, p.y)) return 1;
            s.found = hwnd;
            return 0;
        }
    };
    var s: Search = .{ .g = g, .pid = @intCast(pid), .at = at };
    _ = w.api.EnumWindows(Search.each, @bitCast(@intFromPtr(&s)));
    return s.found;
}

// Takeover: user input that is not the engine's own.

var user_input: tables.UserInput = .{};

fn inputState(g: *const w.Ghost) ?struct { tick: u32, x: i32, y: i32 } {
    var li: w.LASTINPUTINFO = .{};
    var pt: w.POINT = .{};
    if (g.GetLastInputInfo(&li) == 0 or g.GetCursorPos(&pt) == 0) return null;
    return .{ .tick = li.dwTime, .x = pt.x, .y = pt.y };
}

/// After each SendInput, whose events land a little later (see
/// `tables.UserInput.own_ms`): `sent` is GetTickCount() from just before
/// the call, `to` where the input leaves the pointer.
fn noteOwnInput(sent: u32, to: ?[2]i32) void {
    const g = w.ghost() orelse return;
    const st = inputState(g) orelse return;
    user_input.ownSent(sent, st.tick, st.x, st.y, to);
}

/// Counts user input from the session's last-input tick (GetLastInputInfo)
/// and the pointer, leaving out the engine's own SendInput: an input whose
/// tick is within 64 ms after the engine's last SendInput is taken as the
/// engine's. A new tick counts as a key or button press when the pointer
/// has not moved since the previous sample, and as a move once the pointer
/// is 12 px from where the last counted move left it. Ghost input never
/// changes the tick. Several presses between two samples count once.
/// Compile-checked only.
pub fn userInputs() ?u64 {
    sys() catch return null;
    const g = w.ghost() orelse return null;
    // The same DPI awareness as `input`, so positions compare.
    const dpi = dpiAware();
    defer dpiRestore(dpi);
    const st = inputState(g) orelse return null;
    return user_input.sample(st.tick, st.x, st.y);
}

// Settle: WinEvents from the watched app.

/// Out-of-context WinEvent hooks are delivered through the message queue of
/// the thread that set them, and the engine runs on whichever thread the
/// app calls from (possibly a GPUI thread, whose window messages must not
/// be pumped here). So a helper thread of our own sets the hooks, pumps its
/// queue in `GetMessageW` and counts changes into an atomic. `changes` only
/// reads the count. Compile-checked only.
const Watch = struct {
    var count = std.atomic.Value(u64).init(0);
    var want = std.atomic.Value(i64).init(0);
    /// Published by the helper thread: the pid whose hooks are set, or
    /// minus the pid when they could not be set (the process is gone).
    var hooked = std.atomic.Value(i64).init(0);
    var state = std.atomic.Value(u8).init(idle);
    var thread_id: u32 = 0;
    var ack: ?w.HANDLE = null;

    const idle = 0;
    const running = 1;
    const failed = 2;
    const wm_retarget = w.WM_APP + 0x47;

    fn onEvent(_: ?w.HANDLE, event: u32, _: ?w.HWND, id_object: i32, id_child: i32, _: u32, _: u32) callconv(.winapi) void {
        if (tables.uiChange(event, id_object, id_child)) _ = count.fetchAdd(1, .monotonic);
    }

    fn main(_: ?*anyopaque) callconv(.winapi) u32 {
        const m = w.msgs().?; // loaded by `watch` before the thread starts
        var msg: w.MSG = .{};
        _ = m.PeekMessageW(&msg, null, 0, 0, w.PM_NOREMOVE); // creates the queue
        var hooks: [2]?w.HANDLE = .{ null, null };
        var current: i64 = 0;
        while (true) {
            const pid = want.load(.acquire);
            if (pid != current) {
                for (&hooks) |*h| if (h.*) |x| {
                    _ = m.UnhookWinEvent(x);
                    h.* = null;
                };
                current = pid;
                if (pid > 0) {
                    const id: u32 = @intCast(pid);
                    hooks[0] = m.SetWinEventHook(tables.event_system_foreground, tables.event_system_dialogend, null, onEvent, id, 0, w.WINEVENT_OUTOFCONTEXT | w.WINEVENT_SKIPOWNPROCESS);
                    hooks[1] = m.SetWinEventHook(tables.event_object_create, tables.event_object_end, null, onEvent, id, 0, w.WINEVENT_OUTOFCONTEXT | w.WINEVENT_SKIPOWNPROCESS);
                }
                hooked.store(if (pid > 0 and hooks[1] == null) -pid else pid, .release);
                if (ack) |e| _ = w.SetEvent(e);
            }
            // Hook callbacks run inside GetMessageW.
            if (m.GetMessageW(&msg, null, 0, 0) <= 0) break;
            _ = m.DispatchMessageW(&msg);
        }
        return 0;
    }
};

/// Starts or retargets UI change counting for `pid`. Waits up to 50 ms (in
/// practice well under 1 ms) for the helper thread to set the hooks, so the
/// first `changes` already counts.
pub fn watch(pid: i64) void {
    if (pid <= 0 or pid > std.math.maxInt(u32)) return;
    if (Watch.state.load(.acquire) == Watch.failed) return;
    if (Watch.want.load(.acquire) == pid and @abs(Watch.hooked.load(.acquire)) == pid) return;
    sys() catch return;
    const m = w.msgs() orelse {
        Watch.state.store(Watch.failed, .release);
        return;
    };
    if (Watch.ack == null) Watch.ack = w.CreateEventW(null, 0, 0, null);
    Watch.want.store(pid, .release);
    if (Watch.state.load(.acquire) == Watch.idle) {
        const h = w.CreateThread(null, 64 * 1024, Watch.main, null, 0, &Watch.thread_id) orelse {
            Watch.state.store(Watch.failed, .release);
            return;
        };
        _ = w.CloseHandle(h);
        Watch.state.store(Watch.running, .release);
    } else {
        // Before the thread has its queue this fails; it reads `want` after
        // making the queue, so nothing is lost.
        _ = m.PostThreadMessageW(Watch.thread_id, Watch.wm_retarget, 0, 0);
    }
    const e = Watch.ack orelse return;
    const start = w.GetTickCount();
    while (@abs(Watch.hooked.load(.acquire)) != pid) {
        const spent = w.GetTickCount() -% start;
        if (spent >= 50 or w.WaitForSingleObject(e, 50 - spent) == w.WAIT_TIMEOUT) break;
    }
}

/// The number of UI changes seen in the watched app so far, or null when
/// no hook could be set (the engine then polls the tree instead).
pub fn changes() ?u64 {
    if (Watch.state.load(.acquire) != Watch.running) return null;
    const want = Watch.want.load(.acquire);
    if (want <= 0 or Watch.hooked.load(.acquire) != want) return null;
    return Watch.count.load(.monotonic);
}

/// Stops counting. The helper thread stays, idle in GetMessageW.
pub fn unwatch() void {
    if (Watch.state.load(.acquire) != Watch.running) return;
    Watch.want.store(0, .release);
    const m = w.msgs() orelse return;
    _ = m.PostThreadMessageW(Watch.thread_id, Watch.wm_retarget, 0, 0);
}

// On-screen agent cursor.

/// The agent cursor, halo, ripple and target ring (see `overlay_win32.zig`).
/// Never blocks and never fails. Compile-checked only.
pub fn overlay(cmd: backend.Overlay) void {
    overlay_win32.command(cmd);
}

// OCR for windows that expose almost nothing.

/// Reads `pid`'s window `window` with Windows.Media.Ocr and appends the
/// words as text nodes (see `ocr_winrt.zig`). The window's own pixels are
/// printed (PrintWindow), so a window in front of it (another app, Vouy's
/// own window, a masked app) is never read. When printing fails the screen
/// is read instead, with every window above it that overlaps it blanked
/// first. Unsupported when no window of `pid` has that rectangle, before
/// Windows 10, or without an OCR language. Compile-checked only.
pub fn ocr(b: *dom.Builder, window: dom.Rect, pid: i64) Error!void {
    try sys();
    const g = w.ghost() orelse return error.Unsupported;
    if (!comInit()) return error.Unsupported;
    const dpi = dpiAware();
    defer dpiRestore(dpi);
    var covers: [64]dom.Rect = undefined;
    const found = try coveringWindows(g, pid, window, &covers);
    return ocr_winrt.recognize(b, window, found.hwnd, found.rect, covers[0..found.n], 1500);
}

/// `ocr` reads only the app's own window pixels (see above).
pub const ocr_reads_window = true;

/// The rectangles of the shown windows above `pid`'s window `window` in
/// z-order that overlap it, of any process. The overlay's windows are left
/// out while they are kept out of captures. Unsupported when no window of
/// `pid` has that rectangle, or when more windows cover it than `out` holds.
/// Also gives that window and its GetWindowRect.
fn coveringWindows(g: *const w.Ghost, pid: i64, window: dom.Rect, out: []dom.Rect) Error!struct { n: usize, hwnd: w.HWND, rect: dom.Rect } {
    if (pid <= 0 or pid > std.math.maxInt(u32)) return error.Unsupported;
    const Search = struct {
        g: *const w.Ghost,
        pid: u32,
        self: u32,
        window: dom.Rect,
        out: []dom.Rect,
        skip_overlay: bool,
        n: usize = 0,
        found: ?w.HWND = null,
        found_rect: dom.Rect = .{},
        full: bool = false,

        fn each(hwnd: w.HWND, lparam: isize) callconv(.winapi) w.BOOL {
            const s: *@This() = @ptrFromInt(@as(usize, @bitCast(lparam)));
            if (w.api.IsWindowVisible(hwnd) == 0 or w.api.IsIconic(hwnd) != 0 or cloaked(hwnd)) return 1;
            var r: w.RECT = .{};
            if (s.g.GetWindowRect(hwnd, &r) == 0) return 1;
            const rect = tables.rectFromLtrb(r.left, r.top, r.right, r.bottom);
            var owner: u32 = 0;
            _ = w.api.GetWindowThreadProcessId(hwnd, &owner);
            if (owner == s.pid and tables.sameWindow(rect, s.window)) {
                s.found = hwnd;
                s.found_rect = rect;
                return 0;
            }
            if (!tables.rectsMeet(rect, s.window)) return 1;
            if (s.skip_overlay and owner == s.self) {
                var cb: [128]u8 = undefined;
                if (std.mem.eql(u8, className(hwnd, &cb), overlay_win32.class)) return 1;
            }
            if (s.n == s.out.len) {
                s.full = true;
                return 0;
            }
            s.out[s.n] = rect;
            s.n += 1;
            return 1;
        }
    };
    var s: Search = .{
        .g = g,
        .pid = @intCast(pid),
        .self = w.GetCurrentProcessId(),
        .window = window,
        .out = out,
        .skip_overlay = tables.excludesFromCapture(w.osBuild()) and !overlay_win32.capturable.load(.acquire),
    };
    _ = w.api.EnumWindows(Search.each, @bitCast(@intFromPtr(&s)));
    const hwnd = s.found orelse return error.Unsupported;
    if (s.full) return error.Unsupported;
    return .{ .n = s.n, .hwnd = hwnd, .rect = s.found_rect };
}

// Opening apps and URLs.

/// ShellExecuteEx with "open", without error dialogs. The shell runs any
/// registered protocol handler and fetches network paths, so `target` must
/// pass `tables.shellTargetAllowed`.
fn shellOpen(target: []const u8) Error!bool {
    if (!tables.shellTargetAllowed(target)) return error.ActionFailed;
    var buf: [4096]u16 = undefined;
    const file = tables.toUtf16z(&buf, target) orelse return error.ActionFailed;
    return shellOpenW(file);
}

fn shellOpenW(file: [*:0]const u16) Error!bool {
    try sys();
    const exec = w.shellExecute() orelse return error.Unsupported;
    _ = comInit(); // the shell may hand off to COM-based handlers
    var info: w.SHELLEXECUTEINFOW = .{
        .fMask = w.SEE_MASK_NOASYNC | w.SEE_MASK_FLAG_NO_UI,
        .lpVerb = std.unicode.utf8ToUtf16LeStringLiteral("open"),
        .lpFile = file,
        .nShow = w.SW_SHOWNORMAL,
    };
    return exec(&info) != 0;
}

/// Opens an app by path, by a name the shell knows (App Paths, PATH), or
/// by a Start menu shortcut whose name matches.
pub fn openApp(name_or_path: []const u8) Error!void {
    const target = std.mem.trim(u8, name_or_path, " \t\r\n");
    if (target.len == 0) return error.NotFound;
    if (try shellOpen(tables.appAlias(target))) return;
    if (std.mem.indexOfAny(u8, target, "\\/") != null) return error.NotFound;
    var best: Shortcut = .{ .needle = target };
    for ([_][:0]const u16{
        std.unicode.utf8ToUtf16LeStringLiteral("%APPDATA%\\Microsoft\\Windows\\Start Menu\\Programs"),
        std.unicode.utf8ToUtf16LeStringLiteral("%ProgramData%\\Microsoft\\Windows\\Start Menu\\Programs"),
    }) |dir| {
        var path: [520]u16 = undefined;
        const n = w.ExpandEnvironmentStringsW(dir, &path, path.len);
        if (n == 0 or n > path.len) continue;
        best.search(&path, n - 1, 0);
    }
    if (best.score == 0 or !try shellOpenW(@ptrCast(&best.path))) return error.NotFound;
}

/// The best-matching `.lnk` under a Start menu folder.
const Shortcut = struct {
    needle: []const u8,
    path: [520]u16 = undefined,
    score: u8 = 0,

    /// Searches the folder whose NUL-free path is `dir[0..len]`, three levels deep.
    fn search(sc: *Shortcut, dir: *[520]u16, len: usize, level: u8) void {
        const glob = [_]u16{ '\\', '*', 0 };
        if (len + glob.len > dir.len) return;
        @memcpy(dir[len..][0..glob.len], &glob);
        var fd: w.WIN32_FIND_DATAW = undefined;
        const h = w.FindFirstFileW(@ptrCast(dir), &fd);
        if (h == w.INVALID_HANDLE_VALUE) return;
        defer _ = w.FindClose(h);
        while (true) {
            const fname = std.mem.sliceTo(&fd.cFileName, 0);
            const full = len + 1 + fname.len;
            if (fname.len > 0 and fname[0] != '.' and full < dir.len) {
                @memcpy(dir[len + 1 ..][0..fname.len], fname);
                dir[full] = 0;
                if (fd.dwFileAttributes & w.FILE_ATTRIBUTE_DIRECTORY != 0) {
                    if (level < 3) sc.search(dir, full, level + 1);
                } else {
                    sc.consider(dir[0 .. full + 1], fname);
                }
            }
            if (w.FindNextFileW(h, &fd) == 0) break;
        }
    }

    fn consider(sc: *Shortcut, full_z: []const u16, fname: []const u16) void {
        var buf: [780]u8 = undefined;
        const base = tables.utf16ToUtf8(&buf, fname);
        if (!std.ascii.endsWithIgnoreCase(base, ".lnk") or std.ascii.findIgnoreCase(base, "uninstall") != null) return;
        const score = tables.matchScore(tables.fileStem(base), sc.needle);
        if (score <= sc.score) return;
        sc.score = score;
        @memcpy(sc.path[0..full_z.len], full_z);
    }
};

/// Opens a web or mail URL in the default handler. A bare domain gets
/// `https://`.
pub fn openUrl(url: []const u8) Error!void {
    const u = std.mem.trim(u8, url, " \t\r\n");
    if (u.len == 0) return error.NotFound;
    var buf: [4096]u8 = undefined;
    const target = if (tables.urlScheme(u) != null) u else std.fmt.bufPrint(&buf, "https://{s}", .{u}) catch return error.ActionFailed;
    if (!try shellOpen(target)) return error.ActionFailed;
}

test {
    _ = tables;
    // Compiling the tests for a Windows target type-checks every entry point.
    // Elsewhere only the pure tables are tested.
    if (builtin.os.tag == .windows) std.testing.refAllDecls(@This());
}
