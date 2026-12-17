const engine_main = @import("main.zig");
const builtin = @import("builtin");
pub const std_options_FilePermissions: ?type = if (builtin.os.tag == .windows) @import("win_permissions.zig").Permissions else null;

pub const vouy_embedded = true;

// The Glide computer-use engine exports its C ABI from here (src/glide/abi.zig).
comptime {
    _ = @import("glide/abi.zig");
}

export fn vouy_entry_env(argc: c_int, argv: [*][*:0]c_char, envp: [*:null]?[*:0]c_char) c_int {
    return engine_main.main(argc, argv, envp);
}

const empty_env = [_:null]?[*:0]c_char{};
const unix_env = if (builtin.os.tag == .windows) struct {} else struct {
    extern var environ: [*:null]?[*:0]c_char;
};

export fn vouy_entry(argc: c_int, argv: [*][*:0]c_char) c_int {
    const envp: [*:null]?[*:0]c_char = if (comptime builtin.os.tag == .windows)
        @constCast(&empty_env)
    else
        unix_env.environ;
    return engine_main.main(argc, argv, envp);
}
