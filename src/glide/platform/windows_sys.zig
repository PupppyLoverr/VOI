//! Win32 and UI Automation declarations for the Windows backend, limited to
//! what it calls.
//!
//! Only kernel32, which every Windows program imports, is linked. user32,
//! ole32, oleaut32, dwmapi and shell32 are opened from System32 on first use
//! (`load`, `shellExecute`) and their functions found by name, so the engine
//! adds no import library to the app's link and a missing one degrades to
//! `Unsupported`. (`std.DynLib` has no Windows implementation.)
//!
//! COM vtables follow UIAutomationClient.h exactly: IUnknown's three methods,
//! then each interface's methods in header order. Slots the backend never
//! calls are `Gap` placeholders, and the comptime block at the end pins the
//! slot index of every method it does call.

const std = @import("std");

pub const HRESULT = i32;
pub const BOOL = i32;
pub const HWND = *opaque {};
pub const HANDLE = *opaque {};
pub const BSTR = [*:0]u16;
pub const This = *anyopaque;
const Gap = ?*const anyopaque;

pub const GUID = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

pub const S_FALSE: HRESULT = 1;
pub const RPC_E_CHANGED_MODE: HRESULT = @bitCast(@as(u32, 0x80010106));
pub const E_ACCESSDENIED: HRESULT = @bitCast(@as(u32, 0x80070005));
pub const UIA_E_ELEMENTNOTAVAILABLE: HRESULT = @bitCast(@as(u32, 0x80040201));
pub const UIA_E_TIMEOUT: HRESULT = @bitCast(@as(u32, 0x80131505));
pub const COINIT_MULTITHREADED: u32 = 0;
pub const CLSCTX_INPROC_SERVER: u32 = 1;

/// CUIAutomation8 (Windows 8+) is the one that implements IUIAutomation2
/// and copes better with hung providers; CUIAutomation is the fallback.
pub const CLSID_CUIAutomation8 = GUID{ .a = 0xe22ad333, .b = 0xb25f, .c = 0x460c, .d = .{ 0x83, 0xd0, 0x05, 0x81, 0x10, 0x73, 0x95, 0xc9 } };
pub const CLSID_CUIAutomation = GUID{ .a = 0xff48dba4, .b = 0x60ef, .c = 0x4201, .d = .{ 0xaa, 0x87, 0x54, 0x10, 0x3e, 0xef, 0x59, 0x4e } };
pub const IID_IUIAutomation = GUID{ .a = 0x30cbe57d, .b = 0xd9d0, .c = 0x452a, .d = .{ 0xab, 0x13, 0x7a, 0xc5, 0xac, 0x48, 0x25, 0xee } };
pub const IID_IUIAutomation2 = GUID{ .a = 0x34723aff, .b = 0x0c9d, .c = 0x49d0, .d = .{ 0x98, 0x96, 0x7a, 0xb5, 0x2d, 0xf8, 0xcd, 0x8a } };
pub const IID_IUIAutomationElement3 = GUID{ .a = 0x8471df34, .b = 0xaee0, .c = 0x4a01, .d = .{ 0xa7, 0xde, 0x7d, 0xb9, 0xaf, 0x12, 0xc2, 0x96 } };
pub const IID_InvokePattern = GUID{ .a = 0xfb377fbe, .b = 0x8ea6, .c = 0x46d5, .d = .{ 0x9c, 0x73, 0x64, 0x99, 0x64, 0x2d, 0x30, 0x59 } };
pub const IID_ValuePattern = GUID{ .a = 0xa94cd8b1, .b = 0x0844, .c = 0x4cd6, .d = .{ 0x9d, 0x2d, 0x64, 0x05, 0x37, 0xab, 0x39, 0xe9 } };
pub const IID_TogglePattern = GUID{ .a = 0x94cf8058, .b = 0x9b8d, .c = 0x4ab9, .d = .{ 0x8b, 0xfd, 0x4c, 0xd0, 0xa3, 0x3c, 0x8c, 0x70 } };
pub const IID_SelectionItemPattern = GUID{ .a = 0xa8efa66a, .b = 0x0fda, .c = 0x421a, .d = .{ 0x91, 0x94, 0x38, 0x02, 0x1f, 0x35, 0x78, 0xea } };
pub const IID_ExpandCollapsePattern = GUID{ .a = 0x619be086, .b = 0x1f4e, .c = 0x4ee4, .d = .{ 0xba, 0xfa, 0x21, 0x01, 0x28, 0x73, 0x87, 0x30 } };
pub const IID_ScrollItemPattern = GUID{ .a = 0xb488300f, .b = 0xd015, .c = 0x4f19, .d = .{ 0x9c, 0x29, 0xbb, 0x59, 0x5e, 0x36, 0x45, 0xef } };
pub const IID_LegacyIAccessiblePattern = GUID{ .a = 0x828055ad, .b = 0x355b, .c = 0x4435, .d = .{ 0x86, 0xd5, 0x3b, 0x51, 0xc1, 0x4a, 0x9b, 0x1b } };

// Property ids (UIA_*PropertyId).
pub const P_BoundingRectangle = 30001;
pub const P_ControlType = 30003;
pub const P_Name = 30005;
pub const P_HasKeyboardFocus = 30008;
pub const P_IsKeyboardFocusable = 30009;
pub const P_IsEnabled = 30010;
pub const P_HelpText = 30013;
pub const P_IsPassword = 30019;
pub const P_IsOffscreen = 30022;
pub const P_IsExpandCollapsePatternAvailable = 30028;
pub const P_IsInvokePatternAvailable = 30031;
pub const P_IsScrollItemPatternAvailable = 30035;
pub const P_IsSelectionItemPatternAvailable = 30036;
pub const P_IsTogglePatternAvailable = 30041;
pub const P_IsValuePatternAvailable = 30043;
pub const P_ValueValue = 30045;
pub const P_ValueIsReadOnly = 30046;
pub const P_RangeValueValue = 30047;
pub const P_ExpandCollapseState = 30070;
pub const P_SelectionItemIsSelected = 30079;
pub const P_ToggleState = 30086;
pub const P_IsLegacyIAccessiblePatternAvailable = 30090;
pub const P_IsDialog = 30174; // Windows 10 1809+; ignored where unknown

// Pattern ids (UIA_*PatternId).
pub const PAT_Invoke = 10000;
pub const PAT_Value = 10002;
pub const PAT_ExpandCollapse = 10005;
pub const PAT_SelectionItem = 10010;
pub const PAT_Toggle = 10015;
pub const PAT_ScrollItem = 10017;
pub const PAT_LegacyIAccessible = 10018;

pub const TreeScope_ElementAndChildren: i32 = 3;
pub const TreeScope_Subtree: i32 = 7;
pub const AutomationElementMode_Full: i32 = 1;

pub const VT_EMPTY: u16 = 0;
pub const VT_I4: u16 = 3;
pub const VT_R8: u16 = 5;
pub const VT_BSTR: u16 = 8;
pub const VT_BOOL: u16 = 11;

/// 16 bytes on 32-bit, 24 on 64-bit: the union is as wide as two pointers
/// (BRECORD), and UIA may write all of it.
pub const VARIANT = extern struct {
    vt: u16 = VT_EMPTY,
    r1: u16 = 0,
    r2: u16 = 0,
    r3: u16 = 0,
    v: extern union { i4: i32, b: i16, r8: f64, bstr: ?BSTR, rec: [2]usize } = .{ .rec = .{ 0, 0 } },
};

pub const RECT = extern struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };

pub const IUnknownVtbl = extern struct {
    QueryInterface: *const fn (This, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    AddRef: *const fn (This) callconv(.winapi) u32,
    Release: *const fn (This) callconv(.winapi) u32,
};

pub const Automation = extern struct {
    vt: *const Vtbl,
    pub const Vtbl = extern struct {
        unk: IUnknownVtbl,
        _3: [7]Gap, // CompareElements .. GetRootElementBuildCache
        ElementFromHandleBuildCache: *const fn (This, HWND, *CacheRequest, *?*Element) callconv(.winapi) HRESULT,
        _11: [7]Gap, // ElementFromPointBuildCache .. get_RawViewCondition
        get_ControlViewCondition: *const fn (This, *?*Condition) callconv(.winapi) HRESULT,
        _19: [1]Gap, // get_ContentViewCondition
        CreateCacheRequest: *const fn (This, *?*CacheRequest) callconv(.winapi) HRESULT,
    };
};

pub const Condition = extern struct {
    vt: *const extern struct { unk: IUnknownVtbl },
};

pub const CacheRequest = extern struct {
    vt: *const Vtbl,
    pub const Vtbl = extern struct {
        unk: IUnknownVtbl,
        AddProperty: *const fn (This, i32) callconv(.winapi) HRESULT,
        _4: [3]Gap, // AddPattern, Clone, get_TreeScope
        put_TreeScope: *const fn (This, i32) callconv(.winapi) HRESULT,
        _8: [1]Gap, // get_TreeFilter
        put_TreeFilter: *const fn (This, *Condition) callconv(.winapi) HRESULT,
        _10: [1]Gap, // get_AutomationElementMode
        put_AutomationElementMode: *const fn (This, i32) callconv(.winapi) HRESULT,
    };
};

pub const ElementArray = extern struct {
    vt: *const Vtbl,
    pub const Vtbl = extern struct {
        unk: IUnknownVtbl,
        get_Length: *const fn (This, *i32) callconv(.winapi) HRESULT,
        GetElement: *const fn (This, i32, *?*Element) callconv(.winapi) HRESULT,
    };
};

/// IUIAutomationElement. The cached getters read values fetched by the
/// cache request, so they never leave this process.
pub const Element = extern struct {
    vt: *const Vtbl,
    pub const Vtbl = extern struct {
        unk: IUnknownVtbl,
        SetFocus: *const fn (This) callconv(.winapi) HRESULT,
        _4: [5]Gap, // GetRuntimeId .. FindAllBuildCache
        BuildUpdatedCache: *const fn (This, *CacheRequest, *?*Element) callconv(.winapi) HRESULT,
        _10: [2]Gap, // GetCurrentPropertyValue, GetCurrentPropertyValueEx
        GetCachedPropertyValue: *const fn (This, i32, *VARIANT) callconv(.winapi) HRESULT,
        _13: [1]Gap, // GetCachedPropertyValueEx
        GetCurrentPatternAs: *const fn (This, i32, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
        _15: [4]Gap, // GetCachedPatternAs, GetCurrentPattern, GetCachedPattern, GetCachedParent
        GetCachedChildren: *const fn (This, *?*ElementArray) callconv(.winapi) HRESULT,
        _20: [33]Gap, // get_CurrentProcessId .. get_CachedProcessId
        get_CachedControlType: *const fn (This, *i32) callconv(.winapi) HRESULT,
        _54: [1]Gap, // get_CachedLocalizedControlType
        get_CachedName: *const fn (This, *?BSTR) callconv(.winapi) HRESULT,
        _56: [2]Gap, // get_CachedAcceleratorKey, get_CachedAccessKey
        get_CachedHasKeyboardFocus: *const fn (This, *BOOL) callconv(.winapi) HRESULT,
        get_CachedIsKeyboardFocusable: *const fn (This, *BOOL) callconv(.winapi) HRESULT,
        get_CachedIsEnabled: *const fn (This, *BOOL) callconv(.winapi) HRESULT,
        _61: [2]Gap, // get_CachedAutomationId, get_CachedClassName
        get_CachedHelpText: *const fn (This, *?BSTR) callconv(.winapi) HRESULT,
        _64: [3]Gap, // get_CachedCulture, get_CachedIsControlElement, get_CachedIsContentElement
        get_CachedIsPassword: *const fn (This, *BOOL) callconv(.winapi) HRESULT,
        _68: [2]Gap, // get_CachedNativeWindowHandle, get_CachedItemType
        get_CachedIsOffscreen: *const fn (This, *BOOL) callconv(.winapi) HRESULT,
        _71: [4]Gap, // get_CachedOrientation .. get_CachedItemStatus
        get_CachedBoundingRectangle: *const fn (This, *RECT) callconv(.winapi) HRESULT,
    };
};

/// Pattern interfaces are called by slot (see `Method`): each one the
/// backend uses takes no argument besides `this`, or one BSTR or LONG.
pub const Fn0 = *const fn (This) callconv(.winapi) HRESULT;
pub const FnBstr = *const fn (This, ?BSTR) callconv(.winapi) HRESULT;
pub const FnI32 = *const fn (This, i32) callconv(.winapi) HRESULT;

/// Returns entry `index` of a COM object's vtable as a function of type `F`.
pub fn slot(comptime F: type, obj: *anyopaque, index: usize) F {
    const vt: *const [*]const F = @ptrCast(@alignCast(obj));
    return vt.*[index];
}

/// A pattern method: which pattern to ask the element for, and the slot of
/// the method in that pattern's vtable.
pub const Method = struct { pattern: i32, iid: *const GUID, slot: u8 };

pub const invoke = Method{ .pattern = PAT_Invoke, .iid = &IID_InvokePattern, .slot = 3 }; // Invoke
pub const set_value = Method{ .pattern = PAT_Value, .iid = &IID_ValuePattern, .slot = 3 }; // SetValue(BSTR)
pub const toggle = Method{ .pattern = PAT_Toggle, .iid = &IID_TogglePattern, .slot = 3 }; // Toggle
pub const select = Method{ .pattern = PAT_SelectionItem, .iid = &IID_SelectionItemPattern, .slot = 3 }; // Select
pub const expand = Method{ .pattern = PAT_ExpandCollapse, .iid = &IID_ExpandCollapsePattern, .slot = 3 }; // Expand
pub const collapse = Method{ .pattern = PAT_ExpandCollapse, .iid = &IID_ExpandCollapsePattern, .slot = 4 }; // Collapse
pub const scroll_into_view = Method{ .pattern = PAT_ScrollItem, .iid = &IID_ScrollItemPattern, .slot = 3 }; // ScrollIntoView
pub const legacy_select = Method{ .pattern = PAT_LegacyIAccessible, .iid = &IID_LegacyIAccessiblePattern, .slot = 3 }; // Select(LONG flags)
pub const legacy_default_action = Method{ .pattern = PAT_LegacyIAccessible, .iid = &IID_LegacyIAccessiblePattern, .slot = 4 }; // DoDefaultAction
pub const legacy_set_value = Method{ .pattern = PAT_LegacyIAccessible, .iid = &IID_LegacyIAccessiblePattern, .slot = 5 }; // SetValue(LPCWSTR)
/// IUIAutomationElement3::ShowContextMenu: 85 inherited slots, 6 from
/// IUIAutomationElement2, then this one.
pub const element3_show_context_menu: usize = 91;
/// IUIAutomation2 (Windows 8+) adds six slots after IUIAutomation's 58: a
/// get and a put for AutoSetFocus (BOOL), ConnectionTimeout and
/// TransactionTimeout (DWORD milliseconds).
pub const automation2_put_auto_set_focus: usize = 59;
pub const automation2_put_connection_timeout: usize = 61;
pub const automation2_put_transaction_timeout: usize = 63;

// Input.

pub const INPUT_MOUSE: u32 = 0;
pub const INPUT_KEYBOARD: u32 = 1;
pub const MOUSEEVENTF_MOVE: u32 = 0x0001;
pub const MOUSEEVENTF_LEFTDOWN: u32 = 0x0002;
pub const MOUSEEVENTF_LEFTUP: u32 = 0x0004;
pub const MOUSEEVENTF_RIGHTDOWN: u32 = 0x0008;
pub const MOUSEEVENTF_RIGHTUP: u32 = 0x0010;
pub const MOUSEEVENTF_MIDDLEDOWN: u32 = 0x0020;
pub const MOUSEEVENTF_MIDDLEUP: u32 = 0x0040;
pub const MOUSEEVENTF_WHEEL: u32 = 0x0800;
pub const MOUSEEVENTF_HWHEEL: u32 = 0x1000;
pub const MOUSEEVENTF_VIRTUALDESK: u32 = 0x4000;
pub const MOUSEEVENTF_ABSOLUTE: u32 = 0x8000;
pub const KEYEVENTF_EXTENDEDKEY: u32 = 0x0001;
pub const KEYEVENTF_KEYUP: u32 = 0x0002;
pub const KEYEVENTF_UNICODE: u32 = 0x0004;
pub const WHEEL_DELTA: i32 = 120;

pub const MOUSEINPUT = extern struct { dx: i32 = 0, dy: i32 = 0, mouseData: u32 = 0, dwFlags: u32 = 0, time: u32 = 0, dwExtraInfo: usize = 0 };
pub const KEYBDINPUT = extern struct { wVk: u16 = 0, wScan: u16 = 0, dwFlags: u32 = 0, time: u32 = 0, dwExtraInfo: usize = 0 };
pub const INPUT = extern struct { type: u32, u: extern union { mi: MOUSEINPUT, ki: KEYBDINPUT } };

pub const MONITORINFO = extern struct { cbSize: u32 = @sizeOf(MONITORINFO), rcMonitor: RECT = .{}, rcWork: RECT = .{}, dwFlags: u32 = 0 };
pub const MONITOR_DEFAULTTONEAREST: u32 = 2;
/// DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 (-4) and _PER_MONITOR_AWARE (-3).
pub const dpi_per_monitor_v2: isize = -4;
pub const dpi_per_monitor: isize = -3;
pub const DWMWA_CLOAKED: u32 = 14;

pub const SM_CXSCREEN = 0;
pub const SM_CYSCREEN = 1;
pub const SM_XVIRTUALSCREEN = 76;
pub const SM_YVIRTUALSCREEN = 77;
pub const SM_CXVIRTUALSCREEN = 78;
pub const SM_CYVIRTUALSCREEN = 79;
pub const GW_OWNER: u32 = 4;
pub const GWL_EXSTYLE: i32 = -20;
pub const GWL_STYLE: i32 = -16;
pub const WS_EX_TOOLWINDOW: u32 = 0x80;
pub const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
pub const INVALID_HANDLE_VALUE: usize = std.math.maxInt(usize);
pub const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;

pub const SHELLEXECUTEINFOW = extern struct {
    cbSize: u32 = @sizeOf(SHELLEXECUTEINFOW),
    fMask: u32 = 0,
    hwnd: ?HWND = null,
    lpVerb: ?[*:0]const u16 = null,
    lpFile: ?[*:0]const u16 = null,
    lpParameters: ?[*:0]const u16 = null,
    lpDirectory: ?[*:0]const u16 = null,
    nShow: i32 = 0,
    hInstApp: usize = 0,
    lpIDList: ?*anyopaque = null,
    lpClass: ?[*:0]const u16 = null,
    hkeyClass: ?*anyopaque = null,
    dwHotKey: u32 = 0,
    hIcon: ?*anyopaque = null,
    hProcess: ?HANDLE = null,
};
pub const SEE_MASK_NOASYNC: u32 = 0x100;
pub const SEE_MASK_FLAG_NO_UI: u32 = 0x400;
pub const SW_SHOWNORMAL: i32 = 1;

pub const WIN32_FIND_DATAW = extern struct {
    dwFileAttributes: u32,
    times: [6]u32, // creation, last access, last write FILETIMEs
    nFileSizeHigh: u32,
    nFileSizeLow: u32,
    dwReserved0: u32,
    dwReserved1: u32,
    cFileName: [260]u16,
    cAlternateFileName: [14]u16,
};

pub const WNDENUMPROC = *const fn (HWND, isize) callconv(.winapi) BOOL;

pub extern "kernel32" fn LoadLibraryExW(name: [*:0]const u16, file: ?HANDLE, flags: u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn GetProcAddress(module: HANDLE, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
pub extern "kernel32" fn OpenProcess(access: u32, inherit: BOOL, pid: u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn QueryFullProcessImageNameW(process: HANDLE, flags: u32, name: [*]u16, size: *u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
pub extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;
pub extern "kernel32" fn ExpandEnvironmentStringsW(src: [*:0]const u16, dst: [*]u16, size: u32) callconv(.winapi) u32;
pub extern "kernel32" fn FindFirstFileW(pattern: [*:0]const u16, data: *WIN32_FIND_DATAW) callconv(.winapi) usize;
pub extern "kernel32" fn FindNextFileW(find: usize, data: *WIN32_FIND_DATAW) callconv(.winapi) BOOL;
pub extern "kernel32" fn FindClose(find: usize) callconv(.winapi) BOOL;
pub extern "kernel32" fn QueryPerformanceCounter(count: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn QueryPerformanceFrequency(freq: *i64) callconv(.winapi) BOOL;

const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x800;

/// Functions found by name in user32, ole32, oleaut32 and dwmapi. Optional
/// ones may be missing (older Windows); the backend checks before calling.
pub const Api = struct {
    CoInitializeEx: *const fn (?*anyopaque, u32) callconv(.winapi) HRESULT,
    CoUninitialize: *const fn () callconv(.winapi) void,
    CoCreateInstance: *const fn (*const GUID, ?*anyopaque, u32, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    SysAllocStringLen: *const fn (?[*]const u16, u32) callconv(.winapi) ?BSTR,
    SysFreeString: *const fn (?BSTR) callconv(.winapi) void,
    SysStringLen: *const fn (?BSTR) callconv(.winapi) u32,
    VariantClear: *const fn (*VARIANT) callconv(.winapi) HRESULT,
    GetForegroundWindow: *const fn () callconv(.winapi) ?HWND,
    EnumWindows: *const fn (WNDENUMPROC, isize) callconv(.winapi) BOOL,
    IsWindowVisible: *const fn (HWND) callconv(.winapi) BOOL,
    IsIconic: *const fn (HWND) callconv(.winapi) BOOL,
    GetWindow: *const fn (HWND, u32) callconv(.winapi) ?HWND,
    GetWindowLongW: *const fn (HWND, i32) callconv(.winapi) i32,
    GetWindowTextW: *const fn (HWND, [*]u16, i32) callconv(.winapi) i32,
    GetClassNameW: *const fn (HWND, [*]u16, i32) callconv(.winapi) i32,
    GetWindowThreadProcessId: *const fn (HWND, ?*u32) callconv(.winapi) u32,
    GetSystemMetrics: *const fn (i32) callconv(.winapi) i32,
    MonitorFromWindow: *const fn (HWND, u32) callconv(.winapi) ?HANDLE,
    GetMonitorInfoW: *const fn (HANDLE, *MONITORINFO) callconv(.winapi) BOOL,
    SendInput: *const fn (u32, [*]const INPUT, i32) callconv(.winapi) u32,
    VkKeyScanW: *const fn (u16) callconv(.winapi) i16,
    MapVirtualKeyW: *const fn (u32, u32) callconv(.winapi) u32,
    /// True when the window has not pumped messages for 5 s.
    IsHungAppWindow: ?*const fn (HWND) callconv(.winapi) BOOL,
    /// Windows 10 1607+.
    SetThreadDpiAwarenessContext: ?*const fn (isize) callconv(.winapi) isize,
    /// dwmapi: tells cloaked windows (suspended Store apps, other desktops).
    DwmGetWindowAttribute: ?*const fn (HWND, u32, *anyopaque, u32) callconv(.winapi) HRESULT,
};

/// The functions, valid once `load` has returned true.
pub var api: Api = undefined;
var load_state = std.atomic.Value(u8).init(unloaded);

/// Opens the DLLs and fills `api` on the first call; later calls return the
/// first result. The DLLs stay loaded for the life of the process. Safe to
/// call from any thread (the overlay hook may run outside the engine lock).
pub fn load() bool {
    return once(&load_state, Api, &api, &.{ "user32.dll", "ole32.dll", "oleaut32.dll", "dwmapi.dll" });
}

const unloaded: u8 = 0;
const ready: u8 = 1;
const failed: u8 = 2;
var load_lock: SRWLOCK = .{};

/// Fills `out` from `dlls` the first time, under a lock; every later call
/// returns the first result without locking.
fn once(state: *std.atomic.Value(u8), comptime T: type, out: *T, comptime dlls: []const []const u8) bool {
    switch (state.load(.acquire)) {
        ready => return true,
        failed => return false,
        else => {},
    }
    AcquireSRWLockExclusive(&load_lock);
    defer ReleaseSRWLockExclusive(&load_lock);
    switch (state.load(.monotonic)) {
        ready => return true,
        failed => return false,
        else => {},
    }
    const ok = fill(T, out, dlls);
    state.store(if (ok) ready else failed, .release);
    return ok;
}

/// Finds every function of `T` by name in the System32 DLLs `dlls`. False
/// when a non-optional one is missing.
fn fill(comptime T: type, out: *T, comptime dlls: []const []const u8) bool {
    var mods: [dlls.len]?HANDLE = undefined;
    inline for (&mods, dlls) |*m, dll| m.* = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral(dll), null, LOAD_LIBRARY_SEARCH_SYSTEM32);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |field, F| {
        var found: ?*const anyopaque = null;
        for (mods) |m| if (m) |h| {
            found = GetProcAddress(h, field);
            if (found != null) break;
        };
        @field(out.*, field) = if (@typeInfo(F) == .optional) @ptrCast(@alignCast(found)) else @ptrCast(@alignCast(found orelse return false));
    }
    return true;
}

pub const ShellExecuteExFn = *const fn (*SHELLEXECUTEINFOW) callconv(.winapi) BOOL;
var shell_execute: ?ShellExecuteExFn = null;

/// shell32's ShellExecuteExW, loaded on first use: shell32 pulls in much of
/// the shell, which only opening apps and URLs needs.
pub fn shellExecute() ?ShellExecuteExFn {
    if (shell_execute == null) {
        const h = LoadLibraryExW(std.unicode.utf8ToUtf16LeStringLiteral("shell32.dll"), null, LOAD_LIBRARY_SEARCH_SYSTEM32) orelse return null;
        shell_execute = @ptrCast(@alignCast(GetProcAddress(h, "ShellExecuteExW")));
    }
    return shell_execute;
}

// Window messages, ghost input, input idle time and WinEvents (user32),
// the overlay's layered windows (user32, gdi32) and WinRT (combase). Each
// group is its own table, loaded on first use by `Lib`, so a group the
// engine never uses costs no lookups.

pub const HDC = *opaque {};
pub const HGDIOBJ = *opaque {};
pub const HSTRING = *opaque {};
/// `HWND_TOPMOST` for SetWindowPos.
pub const HWND_TOPMOST: HWND = @ptrFromInt(std.math.maxInt(usize));

pub const POINT = extern struct { x: i32 = 0, y: i32 = 0 };
pub const SIZE = extern struct { cx: i32 = 0, cy: i32 = 0 };
pub const LASTINPUTINFO = extern struct { cbSize: u32 = @sizeOf(LASTINPUTINFO), dwTime: u32 = 0 };
pub const MSG = extern struct {
    hwnd: ?HWND = null,
    message: u32 = 0,
    wParam: usize = 0,
    lParam: isize = 0,
    time: u32 = 0,
    pt: POINT = .{},
    lPrivate: u32 = 0,
};
pub const GUITHREADINFO = extern struct {
    cbSize: u32 = @sizeOf(GUITHREADINFO),
    flags: u32 = 0,
    hwndActive: ?HWND = null,
    hwndFocus: ?HWND = null,
    hwndCapture: ?HWND = null,
    hwndMenuOwner: ?HWND = null,
    hwndMoveSize: ?HWND = null,
    hwndCaret: ?HWND = null,
    rcCaret: RECT = .{},
};
pub const WNDPROC = *const fn (HWND, u32, usize, isize) callconv(.winapi) isize;
pub const WNDCLASSEXW = extern struct {
    cbSize: u32 = @sizeOf(WNDCLASSEXW),
    style: u32 = 0,
    lpfnWndProc: WNDPROC,
    cbClsExtra: i32 = 0,
    cbWndExtra: i32 = 0,
    hInstance: ?HANDLE = null,
    hIcon: ?HANDLE = null,
    hCursor: ?HANDLE = null,
    hbrBackground: ?HANDLE = null,
    lpszMenuName: ?[*:0]const u16 = null,
    lpszClassName: [*:0]const u16,
    hIconSm: ?HANDLE = null,
};
pub const BITMAPINFOHEADER = extern struct {
    biSize: u32 = @sizeOf(BITMAPINFOHEADER),
    biWidth: i32 = 0,
    /// Negative for a top-down bitmap.
    biHeight: i32 = 0,
    biPlanes: u16 = 1,
    biBitCount: u16 = 32,
    biCompression: u32 = 0, // BI_RGB
    biSizeImage: u32 = 0,
    biXPelsPerMeter: i32 = 0,
    biYPelsPerMeter: i32 = 0,
    biClrUsed: u32 = 0,
    biClrImportant: u32 = 0,
};
pub const BITMAPINFO = extern struct { bmiHeader: BITMAPINFOHEADER = .{}, bmiColors: [1]u32 = .{0} };
pub const BLENDFUNCTION = extern struct { BlendOp: u8 = 0, BlendFlags: u8 = 0, SourceConstantAlpha: u8 = 255, AlphaFormat: u8 = 1 };
pub const WINEVENTPROC = *const fn (?HANDLE, u32, ?HWND, i32, i32, u32, u32) callconv(.winapi) void;
pub const THREADPROC = *const fn (?*anyopaque) callconv(.winapi) u32;

pub const GA_PARENT: u32 = 1;
pub const GA_ROOT: u32 = 2;
pub const GCL_STYLE: i32 = -26;
pub const CS_DBLCLKS: u32 = 0x0008;
pub const PM_NOREMOVE: u32 = 0;
pub const PM_REMOVE: u32 = 1;
pub const WM_APP: u32 = 0x8000;
pub const WM_NCHITTEST: u32 = 0x0084;
pub const HTTRANSPARENT: isize = -1;
pub const WINEVENT_OUTOFCONTEXT: u32 = 0;
pub const WINEVENT_SKIPOWNPROCESS: u32 = 2;
pub const INFINITE: u32 = 0xFFFF_FFFF;
pub const WAIT_TIMEOUT: u32 = 258;
pub const WS_POPUP: u32 = 0x8000_0000;
pub const WS_EX_TOPMOST: u32 = 0x0000_0008;
pub const WS_EX_TRANSPARENT: u32 = 0x0000_0020;
pub const WS_EX_LAYERED: u32 = 0x0008_0000;
pub const WS_EX_NOACTIVATE: u32 = 0x0800_0000;
pub const SW_HIDE: i32 = 0;
pub const SW_SHOWNOACTIVATE: i32 = 4;
pub const SWP_NOSIZE: u32 = 0x0001;
pub const SWP_NOMOVE: u32 = 0x0002;
pub const SWP_NOACTIVATE: u32 = 0x0010;
pub const SWP_SHOWWINDOW: u32 = 0x0040;
pub const ULW_ALPHA: u32 = 0x0002;
pub const AC_SRC_ALPHA: u8 = 1;
pub const DIB_RGB_COLORS: u32 = 0;
pub const SRCCOPY: u32 = 0x00CC_0020;
pub const CAPTUREBLT: u32 = 0x4000_0000;
/// SetWindowDisplayAffinity: keep the window out of screen captures.
/// Windows 10 2004 (build 19041) and later only: older builds take this
/// value as WDA_MONITOR and show the window as a black box in every
/// capture, so check `osBuild` first.
pub const WDA_EXCLUDEFROMCAPTURE: u32 = 0x11;

pub extern "kernel32" fn GetTickCount() callconv(.winapi) u32;
pub extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn CreateThread(attrs: ?*anyopaque, stack: usize, start: THREADPROC, param: ?*anyopaque, flags: u32, id: ?*u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn CreateEventW(attrs: ?*anyopaque, manual: BOOL, initial: BOOL, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn SetEvent(h: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: u32) callconv(.winapi) u32;
pub const SRWLOCK = extern struct { ptr: ?*anyopaque = null };
pub extern "kernel32" fn AcquireSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
pub extern "kernel32" fn ReleaseSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
pub const QS_ALLINPUT: u32 = 0x04FF;
pub const MWMO_INPUTAVAILABLE: u32 = 0x0004;

/// Posting input to one control, the input idle time and the pointer.
pub const Ghost = struct {
    PostMessageW: *const fn (HWND, u32, usize, isize) callconv(.winapi) BOOL,
    RealChildWindowFromPoint: *const fn (HWND, POINT) callconv(.winapi) ?HWND,
    ScreenToClient: *const fn (HWND, *POINT) callconv(.winapi) BOOL,
    GetGUIThreadInfo: *const fn (u32, *GUITHREADINFO) callconv(.winapi) BOOL,
    GetAncestor: *const fn (HWND, u32) callconv(.winapi) ?HWND,
    GetClassLongW: *const fn (HWND, i32) callconv(.winapi) u32,
    GetWindowRect: *const fn (HWND, *RECT) callconv(.winapi) BOOL,
    IsWindow: *const fn (HWND) callconv(.winapi) BOOL,
    IsWindowEnabled: *const fn (HWND) callconv(.winapi) BOOL,
    GetCursorPos: *const fn (*POINT) callconv(.winapi) BOOL,
    GetLastInputInfo: *const fn (*LASTINPUTINFO) callconv(.winapi) BOOL,
    /// Windows 10 1607+: the DPI a window draws at (96 when it is not DPI
    /// aware, the system DPI when it is system aware).
    GetDpiForWindow: ?*const fn (HWND) callconv(.winapi) u32,
    /// Windows 8.1+: a screen point in a window's own (logical) pixels.
    PhysicalToLogicalPointForPerMonitorDPI: ?*const fn (?HWND, *POINT) callconv(.winapi) BOOL,
    /// shcore, Windows 8.1+: a monitor's effective DPI (type 0).
    GetDpiForMonitor: ?*const fn (HANDLE, i32, *u32, *u32) callconv(.winapi) HRESULT,
};

/// A helper thread's message loop and WinEvent hooks.
pub const Msgs = struct {
    SetWinEventHook: *const fn (u32, u32, ?HANDLE, WINEVENTPROC, u32, u32, u32) callconv(.winapi) ?HANDLE,
    UnhookWinEvent: *const fn (HANDLE) callconv(.winapi) BOOL,
    GetMessageW: *const fn (*MSG, ?HWND, u32, u32) callconv(.winapi) BOOL,
    PeekMessageW: *const fn (*MSG, ?HWND, u32, u32, u32) callconv(.winapi) BOOL,
    DispatchMessageW: *const fn (*const MSG) callconv(.winapi) isize,
    PostThreadMessageW: *const fn (u32, u32, usize, isize) callconv(.winapi) BOOL,
    MsgWaitForMultipleObjectsEx: *const fn (u32, ?[*]const HANDLE, u32, u32, u32) callconv(.winapi) u32,
};

/// The overlay's layered windows and the screen grab for OCR.
pub const Gdi = struct {
    RegisterClassExW: *const fn (*const WNDCLASSEXW) callconv(.winapi) u16,
    CreateWindowExW: *const fn (u32, [*:0]const u16, ?[*:0]const u16, u32, i32, i32, i32, i32, ?HWND, ?HANDLE, ?HANDLE, ?*anyopaque) callconv(.winapi) ?HWND,
    DefWindowProcW: WNDPROC,
    DestroyWindow: *const fn (HWND) callconv(.winapi) BOOL,
    ShowWindow: *const fn (HWND, i32) callconv(.winapi) BOOL,
    SetWindowPos: *const fn (HWND, ?HWND, i32, i32, i32, i32, u32) callconv(.winapi) BOOL,
    UpdateLayeredWindow: *const fn (HWND, ?HDC, ?*const POINT, ?*const SIZE, ?HDC, ?*const POINT, u32, ?*const BLENDFUNCTION, u32) callconv(.winapi) BOOL,
    GetDC: *const fn (?HWND) callconv(.winapi) ?HDC,
    ReleaseDC: *const fn (?HWND, HDC) callconv(.winapi) i32,
    CreateCompatibleDC: *const fn (?HDC) callconv(.winapi) ?HDC,
    CreateDIBSection: *const fn (?HDC, *const BITMAPINFO, u32, *?*anyopaque, ?HANDLE, u32) callconv(.winapi) ?HGDIOBJ,
    SelectObject: *const fn (HDC, HGDIOBJ) callconv(.winapi) ?HGDIOBJ,
    DeleteObject: *const fn (HGDIOBJ) callconv(.winapi) BOOL,
    DeleteDC: *const fn (HDC) callconv(.winapi) BOOL,
    BitBlt: *const fn (HDC, i32, i32, i32, i32, ?HDC, i32, i32, u32) callconv(.winapi) BOOL,
    /// Finishes GDI's batched drawing before a DIB's bits are read.
    GdiFlush: ?*const fn () callconv(.winapi) BOOL,
    MonitorFromPoint: *const fn (POINT, u32) callconv(.winapi) ?HANDLE,
    /// Windows 7+; the overlay shows in captures without it.
    SetWindowDisplayAffinity: ?*const fn (HWND, u32) callconv(.winapi) BOOL,
    /// shcore, Windows 8.1+: a monitor's effective DPI (type 0).
    GetDpiForMonitor: ?*const fn (HANDLE, i32, *u32, *u32) callconv(.winapi) HRESULT,
};

/// WinRT activation and strings (Windows 8+).
pub const WinRt = struct {
    RoGetActivationFactory: *const fn (HSTRING, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    WindowsCreateString: *const fn ([*]const u16, u32, *?HSTRING) callconv(.winapi) HRESULT,
    WindowsDeleteString: *const fn (?HSTRING) callconv(.winapi) HRESULT,
    WindowsGetStringRawBuffer: *const fn (?HSTRING, ?*u32) callconv(.winapi) ?[*]const u16,
};

/// A table of functions `T` found by name in the System32 DLLs `dlls` on
/// the first `get`, from any thread. Every non-optional function must be
/// found, or `get` returns null from then on.
pub fn Lib(comptime T: type, comptime dlls: []const []const u8) type {
    return struct {
        var fns: T = undefined;
        var state = std.atomic.Value(u8).init(unloaded);

        pub fn get() ?*const T {
            return if (once(&state, T, &fns, dlls)) &fns else null;
        }
    };
}

pub const ghost = Lib(Ghost, &.{ "user32.dll", "shcore.dll" }).get;
pub const msgs = Lib(Msgs, &.{"user32.dll"}).get;
pub const gdi = Lib(Gdi, &.{ "user32.dll", "gdi32.dll", "shcore.dll" }).get;
pub const winrt = Lib(WinRt, &.{"combase.dll"}).get;

pub const RTL_OSVERSIONINFOW = extern struct {
    dwOSVersionInfoSize: u32 = @sizeOf(RTL_OSVERSIONINFOW),
    dwMajorVersion: u32 = 0,
    dwMinorVersion: u32 = 0,
    dwBuildNumber: u32 = 0,
    dwPlatformId: u32 = 0,
    szCSDVersion: [128]u16 = @splat(0),
};

var os_build = std.atomic.Value(u32).init(0);

/// The Windows build number (19041 is Windows 10 2004), from ntdll's
/// RtlGetVersion, which no compatibility manifest changes; 0 when it cannot
/// be read. ntdll is in every process, so it is found, not loaded.
pub fn osBuild() u32 {
    const known = os_build.load(.monotonic);
    if (known != 0) return known;
    const nt = GetModuleHandleW(std.unicode.utf8ToUtf16LeStringLiteral("ntdll.dll")) orelse return 0;
    const sym = GetProcAddress(nt, "RtlGetVersion") orelse return 0;
    const get: *const fn (*RTL_OSVERSIONINFOW) callconv(.winapi) i32 = @ptrCast(@alignCast(sym));
    var v: RTL_OSVERSIONINFOW = .{};
    if (get(&v) != 0) return 0;
    os_build.store(v.dwBuildNumber, .monotonic);
    return v.dwBuildNumber;
}

/// Releases any COM object declared here.
pub fn release(obj: anytype) void {
    _ = obj.vt.unk.Release(obj);
}

fn slotOf(comptime V: type, comptime field: []const u8) usize {
    return @offsetOf(V, field) / @sizeOf(usize);
}

comptime {
    const ptr = @sizeOf(usize);
    std.debug.assert(@sizeOf(VARIANT) == 8 + 2 * ptr);
    std.debug.assert(@sizeOf(INPUT) == if (ptr == 8) 40 else 28);
    std.debug.assert(@sizeOf(SHELLEXECUTEINFOW) == if (ptr == 8) 112 else 60);
    std.debug.assert(@sizeOf(WIN32_FIND_DATAW) == 592);
    std.debug.assert(@sizeOf(MSG) == if (ptr == 8) 48 else 32);
    std.debug.assert(@sizeOf(GUITHREADINFO) == if (ptr == 8) 72 else 48);
    std.debug.assert(@sizeOf(WNDCLASSEXW) == if (ptr == 8) 80 else 48);
    std.debug.assert(@sizeOf(BITMAPINFOHEADER) == 40);
    std.debug.assert(@sizeOf(BLENDFUNCTION) == 4);
    std.debug.assert(@sizeOf(RTL_OSVERSIONINFOW) == 276);
    std.debug.assert(slotOf(IUnknownVtbl, "Release") == 2);
    std.debug.assert(slotOf(Automation.Vtbl, "ElementFromHandleBuildCache") == 10);
    std.debug.assert(slotOf(Automation.Vtbl, "get_ControlViewCondition") == 18);
    std.debug.assert(slotOf(Automation.Vtbl, "CreateCacheRequest") == 20);
    std.debug.assert(slotOf(CacheRequest.Vtbl, "AddProperty") == 3);
    std.debug.assert(slotOf(CacheRequest.Vtbl, "put_TreeScope") == 7);
    std.debug.assert(slotOf(CacheRequest.Vtbl, "put_TreeFilter") == 9);
    std.debug.assert(slotOf(CacheRequest.Vtbl, "put_AutomationElementMode") == 11);
    std.debug.assert(slotOf(ElementArray.Vtbl, "get_Length") == 3);
    std.debug.assert(slotOf(ElementArray.Vtbl, "GetElement") == 4);
    std.debug.assert(slotOf(Element.Vtbl, "SetFocus") == 3);
    std.debug.assert(slotOf(Element.Vtbl, "BuildUpdatedCache") == 9);
    std.debug.assert(slotOf(Element.Vtbl, "GetCachedPropertyValue") == 12);
    std.debug.assert(slotOf(Element.Vtbl, "GetCurrentPatternAs") == 14);
    std.debug.assert(slotOf(Element.Vtbl, "GetCachedChildren") == 19);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedControlType") == 53);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedName") == 55);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedHasKeyboardFocus") == 58);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedIsKeyboardFocusable") == 59);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedIsEnabled") == 60);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedHelpText") == 63);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedIsPassword") == 67);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedIsOffscreen") == 70);
    std.debug.assert(slotOf(Element.Vtbl, "get_CachedBoundingRectangle") == 75);
}
