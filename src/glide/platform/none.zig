//! Backend for systems without a supported accessibility API.

const backend = @import("../backend.zig");
const dom = @import("../dom.zig");

pub const name = "none";

pub fn probe() backend.Probe {
    return .{ .reason = "computer use is not supported on this system" };
}

pub fn capture(b: *dom.Builder, opts: backend.CaptureOptions) backend.Error!void {
    _ = b;
    _ = opts;
    return error.Unsupported;
}

pub fn perform(handle: usize, action: backend.Action, value: []const u8) backend.Error!void {
    _ = handle;
    _ = action;
    _ = value;
    return error.Unsupported;
}

pub fn input(ev: backend.InputEvent) backend.Error!void {
    _ = ev;
    return error.Unsupported;
}

pub fn releaseHandle(handle: usize) void {
    _ = handle;
}

pub fn openApp(name_or_path: []const u8) backend.Error!void {
    _ = name_or_path;
    return error.Unsupported;
}

pub fn openUrl(url: []const u8) backend.Error!void {
    _ = url;
    return error.Unsupported;
}
