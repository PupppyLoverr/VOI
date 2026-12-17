//! Loads tables of C functions from OS libraries with `std.DynLib`, so the
//! Linux backend links nothing at build time.

const std = @import("std");

/// Opens the first library in `names` that loads. Handles are kept for the
/// life of the process; the engine never unloads an OS library.
pub fn open(names: []const [:0]const u8) ?std.DynLib {
    for (names) |n| return std.DynLib.openZ(n) catch continue;
    return null;
}

/// Fills a struct of function pointers by field name, searching `libs` in
/// order. Optional fields may be missing (newer API); any other missing symbol
/// fails the whole table.
pub fn bind(comptime T: type, libs: []std.DynLib) ?T {
    var t: T = undefined;
    const s = @typeInfo(T).@"struct";
    inline for (s.field_names, s.field_types) |field, F| {
        const info = @typeInfo(F);
        const Fn = if (info == .optional) info.optional.child else F;
        var found: ?Fn = null;
        for (libs) |*l| {
            found = l.lookup(Fn, field);
            if (found != null) break;
        }
        if (info == .optional) {
            @field(t, field) = found;
        } else {
            @field(t, field) = found orelse return null;
        }
    }
    return t;
}
