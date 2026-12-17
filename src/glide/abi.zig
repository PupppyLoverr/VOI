//! C ABI for the desktop app. The app links this module into the same binary
//! (through `src/app_entry.zig`) and calls it on a background thread:
//!
//! ```c
//! // Runs one JSON request. Returns a malloc'd JSON reply and its length, or
//! // NULL when out of memory. Never panics on bad input: errors come back as
//! // {"ok":false,"error":"..."}.
//! uint8_t *vouy_glide_call(const uint8_t *req, size_t req_len, size_t *out_len);
//! void vouy_glide_free(uint8_t *reply, size_t len);
//! const char *vouy_glide_version(void);
//! ```
//!
//! `halt`, `resume` and `overlay` requests may be sent from any thread at
//! any time, without the app's call lock, also while another call runs: they
//! only touch an atomic latch (and, for `overlay`, the backend's overlay,
//! which queues the command for its own thread). All other calls must not overlap; the app
//! serializes them behind one mutex. The request format is in
//! `docs/glide-engine.md` and `api.zig`.

const std = @import("std");
const api = @import("api.zig");
const glide = @import("glide.zig");

const gpa = std.heap.c_allocator;

export fn vouy_glide_call(req: ?[*]const u8, req_len: usize, out_len: ?*usize) ?[*]u8 {
    // Without somewhere to put the length the reply could never be freed.
    const len = out_len orelse return null;
    const reply = api.handle(gpa, if (req) |p| p[0..req_len] else "") catch {
        len.* = 0;
        return null;
    };
    len.* = reply.len;
    return reply.ptr;
}

export fn vouy_glide_free(reply: ?[*]u8, len: usize) void {
    if (reply) |p| gpa.free(p[0..len]);
}

export fn vouy_glide_version() [*:0]const u8 {
    return glide.version;
}

test "abi round trip on a bad request" {
    var len: usize = 0;
    const req = "not json";
    const out = vouy_glide_call(req.ptr, req.len, &len) orelse return error.TestUnexpectedResult;
    defer vouy_glide_free(out, len);
    try std.testing.expect(std.mem.indexOf(u8, out[0..len], "\"ok\":false") != null);
    const empty = vouy_glide_call(null, 0, &len) orelse return error.TestUnexpectedResult;
    defer vouy_glide_free(empty, len);
    try std.testing.expect(std.mem.indexOf(u8, empty[0..len], "\"code\":\"bad_request\"") != null);
    try std.testing.expect(vouy_glide_call(req.ptr, req.len, null) == null);
}
