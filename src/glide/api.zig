//! JSON request dispatcher. See docs/glide-engine.md for the format.
//! Filled in by the core implementation; this stub answers every request
//! with an error so the ABI is linkable from day one.

const std = @import("std");

pub fn handle(gpa: std.mem.Allocator, req: []const u8) error{OutOfMemory}![]u8 {
    _ = req;
    return gpa.dupe(u8, "{\"ok\":false,\"code\":\"internal\",\"error\":\"not implemented\"}");
}
