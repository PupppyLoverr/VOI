const std = @import("std");
const agents = @import("core/agents/agents.zig");
const wait = @import("core/wait/wait.zig");
const builtin = @import("builtin");
pub const std_options_FilePermissions: ?type = if (@import("builtin").os.tag == .windows) @import("win_permissions.zig").Permissions else null;
const build_options = @import("build_options");
const io_mod = @import("core/shared/io.zig");
const hooks_host = @import("core/hooks_host/hooks_host.zig");
const self_exe = @import("core/shared/self_exe.zig");
const profile_paths = @import("core/shared/profile_paths.zig");
const i18n = @import("core/i18n/i18n.zig");
const terminal_env = @import("core/shared/terminal_env.zig");
const env_settings = @import("core/config/env_settings.zig");
const pgso_inflate = @import("core/shared/pgso_inflate.zig");

comptime {
    if (!build_options.libvouy) {
        _ = &pgso_inflate.__pgso_inflate_once;
        _ = &pgso_inflate.__pgso_inflate_once_ro;
        _ = &pgso_inflate.__pgso_patch_ptrs;
    }
}

pub const version = @import("version.zig").version;

/// Panics save a crash record for `/trace`, except in tests, which keep the
/// default handler. Debug and test builds keep formatted safety-panic messages;
/// release builds use static messages with `pc_offset` in the crash record.
pub const panic = if (builtin.is_test)
    std.debug.FullPanic(std.debug.defaultPanic)
else if (builtin.optimize == .debug)
    std.debug.FullPanic(crash_panic.handle)
else
    crash_panic.SimplePanic(crash_panic.handle);
/// Zig's segfault handler calls this override. It saves the crash record and then
/// calls Zig's default handler, which prints the signal and its address, adds a
/// stack trace only in builds with debug info, and aborts. Test builds keep that
/// default handler.
pub const debug = struct {
    pub const handleSegfault = if (builtin.is_test) std.debug.defaultHandleSegfault else crash_panic.handleSegfault;
};

const app_lifecycle = @import("core/app/app_lifecycle.zig");
const provider_runtime = @import("core/app/provider_runtime.zig");
const auth_runtime = @import("core/auth/auth_runtime.zig");
const command_auth = if (build_options.libvouy) struct {} else @import("core/auth/command_auth.zig");
const api_key_validator = @import("core/auth/api_key_validator.zig");
const oauth_transport = @import("core/auth/oauth_transport.zig");
const js_host_auth = @import("core/auth/js_host_auth.zig");
const js_host_clipboard = @import("core/hosts/js_host_clipboard.zig");
const credentials = @import("core/auth/credentials.zig");
const secret = @import("core/auth/secret.zig");
const model_cache_runtime = @import("core/app/model_cache_runtime.zig");
const personal_shortcut_runtime = @import("core/app/personal_shortcut_runtime.zig");
const usage = @import("usage/usage.zig");
const usage_host = @import("core/app/usage_host.zig");
const credits_lookup = @import("core/gateway/credits_lookup.zig");
const token_pass_check = @import("core/gateway/token_pass_check.zig");
const token_pass_runtime = @import("core/app/token_pass_runtime.zig");
const app_auth_runtime = @import("core/app/app_auth_runtime.zig");
const app_host_config_runtime = @import("core/app/app_host_config_runtime.zig");
const app_entry_runtime = @import("core/app/app_entry_runtime.zig");
const crash_panic = @import("core/app/crash_panic.zig");
const acp_runner = @import("core/cli/acp_runner.zig");
const closer = @import("core/agent/runtime/closer.zig");
const acp_server = @import("acp/server.zig");
const app_input_runtime = @import("core/app/app_input_runtime.zig");
const input_full_transcript_runtime = @import("core/app/input_full_transcript_runtime.zig");
const input_submit_runtime = @import("core/app/input_submit_runtime.zig");
const core_input_runtime = @import("core/input/runtime.zig");
const app_bootstrap_runtime = @import("core/app/app_bootstrap_runtime.zig");
const sandbox_policy = @import("core/runner/runner.zig");
const rex_rename = @import("core/rex_rename/rex_rename.zig");
const app_notification_runtime = @import("core/app/app_notification_runtime.zig");
const app_permission_runtime = @import("core/app/app_permission_runtime.zig");
const app_process_runtime = @import("core/app/app_process_runtime.zig");
const prompt_history_runtime = @import("core/app/prompt_history_runtime.zig");
const app_agent_runtime = @import("core/app/app_agent_runtime.zig");
const skill_loading = @import("core/skills/skill_loading.zig");
const app_render_runtime = @import("core/app/app_render_runtime.zig");
const app_session_runtime = @import("core/app/app_session_runtime.zig");
const app_upgrade_runtime = @import("core/app/app_upgrade_runtime.zig");
const app_worker_runtime = @import("core/app/app_worker_runtime.zig");
const app_agents_runtime = @import("core/app/app_agents_runtime.zig");
const app_monitor_runtime = @import("core/app/app_monitor_runtime.zig");
const monitor_mod = @import("core/monitor/monitor.zig");
const tides_cli = @import("core/monitor/tides_cli.zig");
const crew_cli = @import("core/crew/crew_cli.zig");
const glide_mcp = @import("glide/mcp.zig");
const render_input = @import("ui/footer/render_input.zig");
const app_profile_runtime = @import("core/app/app_profile_runtime.zig");
const app_theme_runtime = @import("core/app/app_theme_runtime.zig");
const app_instances_runtime = @import("core/app/app_instances_runtime.zig");
const app_control_runtime = @import("core/app/app_control_runtime.zig");
const profiles = @import("core/profiles/profiles.zig");
const app_workspace_runtime = @import("core/app/app_workspace_runtime.zig");
const terminal_clipboard_runtime = @import("core/app/terminal_clipboard_runtime.zig");
const app_callbacks = @import("core/app/app_callbacks.zig");
const app_commands = @import("core/app/app_commands.zig");
const trace_report = @import("core/app/trace_report.zig");
const context_contract = @import("core/workspace/context_contract.zig");
const statusline_identity = @import("core/workspace/statusline_identity.zig");
const agent_steps = @import("core/config/agent_steps.zig");
const config_runtime = @import("core/config/config_runtime.zig");
const model_provider = @import("core/config/model_provider.zig");
const js_host_prompt_history = @import("core/session/js_host_prompt_history.zig");
const model_capabilities = @import("core/config/model_capabilities.zig");
const prompt_policy = @import("core/config/prompt_policy.zig");
const builtin_commands = @import("builtins/commands.zig");
const command_specs = @import("core/slash_commands/command_specs.zig");
const builtin_context = @import("builtins/context.zig");
const builtin_gateway = @import("builtins/gateway.zig");
const builtin_providers = @import("builtins/providers.zig");
const gateway_provider = @import("core/gateway/gateway_provider.zig");
const provider_set = @import("core/gateway/provider_set.zig");
const provider_catalog = @import("core/auth/provider_catalog.zig");
const woozlit_model_policy = @import("gateway/woozlit_model_policy.zig");
const model_catalog = @import("core/gateway/model_catalog.zig");
const agent_stream_provider = @import("core/agent/stream_provider.zig");
const builtin_hooks = @import("builtins/hooks.zig");
const builtin_mcp = @import("builtins/mcp.zig");
const builtin_modes = @import("builtins/modes.zig");
const builtin_skills = @import("builtins/skills.zig");
const host = @import("core/hosts/host.zig");
const host_runtime_profile = @import("core/hosts/runtime_profile.zig");
const js_host_url_opener = @import("core/hosts/js_host_url_opener.zig");
const js_host_workspace = @import("core/hosts/js_host_workspace.zig");
const host_target = @import("core/hosts/target.zig");
const native_host = @import("core/hosts/native.zig");
const debug_trace = @import("core/shared/debug_trace.zig");
const display_width = @import("core/shared/display_width.zig");
const file_index_mod = @import("core/workspace/file_index.zig");
const mcp_host = @import("core/mcp_host/host.zig");
const mcp_access_policy = @import("core/mcp/access_policy.zig");
const app_mcp_runtime = @import("core/app/app_mcp_runtime.zig");
const app_hook_job_runtime = @import("core/app/app_hook_job_runtime.zig");
const app_trace_job_runtime = @import("core/app/app_trace_job_runtime.zig");
const app_folder_trust_runtime = @import("core/app/app_folder_trust_runtime.zig");
const app_hook_gate_runtime = @import("core/app/app_hook_gate_runtime.zig");
const app_mods_runtime = if (build_options.libvouy) struct {} else @import("core/app/app_mods_runtime.zig");
const skill_commands = @import("core/skills/skill_commands.zig");
const skill_runtime = @import("core/skills/skill_runtime.zig");
const cli_surface = @import("core/cli/cli_surface.zig");
const hooks = @import("core/hooks/hooks.zig");
const subagent_domain = @import("core/subagent/domain.zig");
const subagent_execution = @import("core/subagent/execution.zig");
const subagent_reports = @import("core/subagent/reports.zig");
const agent_frame = @import("core/shared/agent_frame.zig");
const subagent_tool_host = @import("core/subagent/tool_host.zig");
const types = @import("core/shared/types.zig");
const text_utils = @import("core/shared/text_utils.zig");
const image_attachments = @import("core/images/image_attachments.zig");
const clipboard_read_mod = @import("core/images/clipboard_read.zig");
const permissions = @import("core/permissions/permissions.zig");
const shell_snapshot = @import("core/terminal/shell_snapshot.zig");
const command_runner = @import("core/execution/command_runner.zig");
const command_admission = @import("core/permissions/command_admission.zig");
const permission_auto_classifier = @import("core/permissions/auto_classifier.zig");
const agent_runtime = @import("core/agent/agent_runtime.zig");
const assistant_presentation = @import("core/agent/assistant_presentation.zig");
const auto_upgrade = @import("core/upgrade/auto_upgrade.zig");
const update_target = @import("core/upgrade/update_target.zig");

const compiled_update_channel = update_target.Channel.parse(build_options.update_channel) orelse
    @compileError("invalid compiled update channel");
const shell_process_provider = @import("tools/shell/process_provider.zig");
const process_provider = @import("core/execution/process_provider.zig");
const terminal_client_runtime = @import("core/terminal/client.zig");
const terminal_native_session = @import("core/terminal/native_session.zig");
const mcp_owner = mcp_host.owner;
const session_runtime = @import("core/session/session.zig");
const session_codec = @import("core/session/session_codec.zig");
const session_child_store = @import("core/session/session_child_store.zig");
const builtin_tools = @import("builtins/tools.zig");
const shell_projection = @import("builtins/shell_projection.zig");
const browser_workspace_tools = @import("builtins/browser_workspace_tools.zig");
const browser_capabilities = @import("core/hosts/browser_capabilities.zig");
const tool_admission = @import("core/tooling/tool_admission.zig");
const tool_projection = @import("core/tooling/tool_projection.zig");
const command_output_content = @import("core/tooling/command_output_content.zig");
const tool_dispatch = @import("core/tooling/tool_dispatch.zig");
const tool_set_contract = @import("core/tooling/tool_set.zig");
const tool_mcp_runtime = @import("core/tooling/tool_mcp_runtime.zig");
const tool_runtime = @import("core/tooling/tool_runtime.zig");
const web_fetch_runtime = @import("core/tooling/web_fetch_runtime.zig");
const web_search_runtime = @import("core/tooling/web_search_runtime.zig");
const worker_runtime = @import("core/agent/worker_runtime.zig");
const continuation = @import("core/continuation/continuation.zig");
const question_prompt = @import("core/agent/question_prompt.zig");
const wait_card = @import("core/agent/wait_card.zig");
const input_completion_runtime = @import("core/app/input_completion_runtime.zig");
const gateway_client = @import("gateway/client.zig");
const http_pool = @import("core/shared/http_pool.zig");
const js_host_stream_provider = @import("gateway/js_host_stream_provider.zig");
const js_host_model_catalog = @import("gateway/js_host_model_catalog.zig");
const url_opener = @import("core/hosts/url_opener.zig");
const event_loop = @import("ui/event_loop.zig");
const loop_timeout = @import("ui/loop_timeout.zig");
const footer_runtime = @import("ui/footer/runtime.zig");
const ui_input = @import("ui/input/runtime.zig");
const input_action = @import("core/input/input_action.zig");
const paste_framing = @import("core/input/paste_framing.zig");
const registered_entities = @import("core/input/registered_entities.zig");
const ui_render = @import("ui/render.zig");
const shell_runtime = @import("ui/shell_runtime.zig");
const cursor_probe = @import("ui/terminal/cursor_probe.zig");
const ui_program_status = @import("ui/terminal/program_status.zig");
const ui_program_resume = @import("ui/terminal/program_resume.zig");
const ui_terminal = @import("ui/terminal/terminal.zig");
const ui_terminal_progress = @import("ui/terminal/terminal_progress.zig");
const rex_rule = @import("core/rex_rule/rex_rule.zig");
const transcript_runtime = @import("ui/transcript/runtime.zig");
const resume_projection = @import("ui/transcript/resume_projection.zig");
const assistant_pacer = @import("ui/assistant/pacer.zig");
const approval_prompt = @import("core/permissions/approval_prompt.zig");
const permission_request = @import("core/permissions/permission_request.zig");

const Allocator = std.mem.Allocator;
const Layout = types.Layout;
const Metrics = types.Metrics;
const StreamState = types.StreamState;
const ToolCall = types.ToolCall;
const ChatMessage = types.ChatMessage;
const PermissionMode = types.PermissionMode;
const ReasoningEffort = types.ReasoningEffort;
const ToolPermissionDecision = types.ToolPermissionDecision;
const PermissionGrant = types.PermissionGrant;
const PermissionEngine = permissions.PermissionEngine;
const QueuedPrompt = worker_runtime.QueuedPrompt;
const WorkItem = worker_runtime.WorkItem;
const WorkerRuntime = worker_runtime.WorkerRuntime;
const SessionRuntime = session_runtime.SessionRuntime;
const PromptHistoryRuntime = prompt_history_runtime.PromptHistoryRuntime;
const ToolExecutionResult = agent_runtime.ToolExecutionResult;
const ApprovalPrompt = approval_prompt.ApprovalPrompt;
const ApprovalScreenState = footer_runtime.ApprovalScreenState;
const QuestionPrompt = question_prompt.QuestionPrompt;
const InputRuntime = core_input_runtime.Runtime;
const TerminalInputRuntime = ui_input.Runtime;
const TerminalState = shell_runtime.TerminalState;
const TranscriptRuntime = transcript_runtime.TranscriptRuntime;
const ResumeProjection = resume_projection.ResumeProjection;
const RawEnviron = io_mod.RawEnviron;

const footer_rows: u16 = 4;
const resize_debounce_ms: i64 = 100;
const max_transcript_bytes: usize = 256 * 1024;
const default_max_agent_steps: usize = agent_steps.default_max_agent_steps;
const native_gateway_provider = builtin_gateway.provider;
const max_history_turns = agents.max_history_turns;
const max_list_entries: usize = 100;
const max_read_file_bytes: usize = 50 * 1024;
const max_read_file_lines: usize = 400;
const max_read_file_line_len: usize = 2000;
const max_command_output_bytes: usize = 64 * 1024;
const input_escape_timeout_ms: i64 = 30;

const max_prompt_history: usize = 100;

const ignored_list_entries = [_][]const u8{
    ".git",
    ".zig-cache",
    "zig-out",
    "node_modules",
    ".next",
    "dist",
    "build",
    "coverage",
};

fn dupeUniqueSkillBindingsFromTokens(
    alloc: Allocator,
    skill_tokens: []const registered_entities.SkillTokenSpan,
) ![]worker_runtime.SkillBinding {
    if (skill_tokens.len == 0) return &.{};

    var bindings: std.ArrayList(worker_runtime.SkillBinding) = .empty;
    errdefer {
        for (bindings.items) |binding| {
            alloc.free(binding.name);
            alloc.free(binding.path);
        }
        bindings.deinit(alloc);
    }

    for (skill_tokens) |token| {
        if (token.name.len == 0 or token.path.len == 0) continue;
        if (skillBindingPathSeen(bindings.items, token.path)) continue;

        const name_copy = try alloc.dupe(u8, token.name);
        var path_copy: []u8 = &.{};
        var appended = false;
        errdefer if (!appended) {
            alloc.free(name_copy);
            if (path_copy.len > 0) alloc.free(path_copy);
        };

        path_copy = try alloc.dupe(u8, token.path);
        try bindings.append(alloc, .{
            .name = name_copy,
            .path = path_copy,
        });
        appended = true;
    }

    if (bindings.items.len == 0) {
        bindings.deinit(alloc);
        return &.{};
    }
    return try bindings.toOwnedSlice(alloc);
}

fn skillBindingPathSeen(bindings: []const worker_runtime.SkillBinding, path: []const u8) bool {
    for (bindings) |binding| {
        if (std.mem.eql(u8, binding.path, path)) return true;
    }
    return false;
}

fn dupeSkillDisplaySpansFromTokens(
    alloc: Allocator,
    skill_tokens: []const registered_entities.SkillTokenSpan,
) ![]worker_runtime.SkillDisplaySpan {
    if (skill_tokens.len == 0) return &.{};

    var spans: std.ArrayList(worker_runtime.SkillDisplaySpan) = .empty;
    errdefer {
        for (spans.items) |span| {
            alloc.free(span.name);
            alloc.free(span.path);
        }
        spans.deinit(alloc);
    }

    for (skill_tokens) |token| {
        if (token.name.len == 0 or token.path.len == 0) continue;

        const name_copy = try alloc.dupe(u8, token.name);
        var path_copy: []u8 = &.{};
        var appended = false;
        errdefer if (!appended) {
            alloc.free(name_copy);
            if (path_copy.len > 0) alloc.free(path_copy);
        };

        path_copy = try alloc.dupe(u8, token.path);
        try spans.append(alloc, .{
            .raw_start = token.raw_start,
            .raw_end = token.raw_end,
            .name = name_copy,
            .path = path_copy,
            .display_source = token.display_source,
            .owns_trailing_separator = token.owns_trailing_separator,
        });
        appended = true;
    }

    if (spans.items.len == 0) {
        spans.deinit(alloc);
        return &.{};
    }
    return try spans.toOwnedSlice(alloc);
}

fn promptCardSkillTokensFromDisplaySpans(
    alloc: Allocator,
    skill_display_spans: []const worker_runtime.SkillDisplaySpan,
) ![]registered_entities.SkillTokenSpan {
    if (skill_display_spans.len == 0) return &.{};
    const tokens = try alloc.alloc(registered_entities.SkillTokenSpan, skill_display_spans.len);
    errdefer alloc.free(tokens);
    for (skill_display_spans, 0..) |span, i| {
        tokens[i] = .{
            .raw_start = span.raw_start,
            .raw_end = span.raw_end,
            .name = span.name,
            .path = span.path,
            .display_source = span.display_source,
            .owns_trailing_separator = span.owns_trailing_separator,
        };
    }
    return tokens;
}

var resize_interlock = shell_runtime.ResizeApprovalInterlock{};
const default_context_registry = context_contract.Registry{ .default_provider = builtin_context.provider };
const WorkspaceHostRuntime = if (host_target.is_wasm) js_host_workspace.Runtime else struct {};
const UserHooksSlot = if (host_target.is_wasm) void else ?hooks_host.Runtime;
const selected_host_profile = host_runtime_profile.host;
const app_api_key_validator = if (host_target.is_wasm)
    api_key_validator.unavailable_provider
else
    builtin_gateway.api_key_validator;
const app_oauth_transport = if (selected_host_profile.js_host_auth)
    js_host_auth.oauth_provider
else if (selected_host_profile.native_auth)
    builtin_gateway.oauth_transport_provider
else
    oauth_transport.unavailable_provider;
const app_secret_store = if (host_target.is_wasm)
    host.unavailable_secret_store
else
    native_host.secret_store;
const wasm_skill_root_policy: @import("core/skills/skill_contract.zig").RootPolicy = .{
    .managed_root_source = null,
};
fn currentBuild() update_target.CurrentBuild {
    return .{
        .channel = compiled_update_channel,
        .version = version,
        .revision = build_options.git_commit,
        .build = build_options.build_number,
    };
}

const App = struct {
    pub const app_version = version;
    pub const host_profile = selected_host_profile;
    pub const input_limits = paste_framing.default_input_limits;
    pub const build_update_channel = compiled_update_channel;
    pub const build_revision = build_options.git_commit;
    /// vouy's own AI Gateway model, for a resume that picks its model as a new
    /// run does (`config_runtime.settingsModelFor`).
    pub const default_gateway_model = builtin_gateway.default_model;
    const Self = @This();
    const AgentAppRuntime = app_agent_runtime.Runtime(Self);
    const AuthAppRuntime = app_auth_runtime.Runtime(Self);
    const TokenPassCheckRuntime = token_pass_runtime.Runtime(Self);
    const HostConfigAppRuntime = app_host_config_runtime.Runtime(Self);
    const BootstrapAppRuntime = app_bootstrap_runtime.Runtime(Self);
    const ProfileAppRuntime = app_profile_runtime.Runtime(Self);
    const InputAppRuntime = app_input_runtime.Runtime(Self);
    const InputFullTranscriptRuntime = input_full_transcript_runtime.Runtime(Self);
    const InputSubmitRuntime = input_submit_runtime.SubmitRuntime(Self);
    const NotificationAppRuntime = app_notification_runtime.Runtime(
        Self,
        builtin_hooks.notifications.provider(Self),
    );
    const HerdrAppRuntime = builtin_hooks.Runtime(Self);
    const RenderAppRuntime = app_render_runtime.Runtime(Self);
    const SessionAppRuntime = app_session_runtime.Runtime(Self);
    const UpgradeAppRuntime = app_upgrade_runtime.Runtime(Self);
    const WorkerAppRuntime = app_worker_runtime.Runtime(Self);
    const AgentsAppRuntime = app_agents_runtime.Runtime(Self);
    const MonitorAppRuntime = app_monitor_runtime.Runtime(Self);
    const InstancesAppRuntime = app_instances_runtime.Runtime(Self);
    const ControlAppRuntime = app_control_runtime.Runtime(Self);
    const WorkspaceAppRuntime = app_workspace_runtime.Runtime(Self);
    const TerminalClipboardAppRuntime = terminal_clipboard_runtime.Runtime(Self);

    /// Ctrl+V and `/paste` call this where vouy cannot read the clipboard itself.
    pub fn requestTerminalClipboardImage(self: *Self) !void {
        if (comptime host_target.is_wasm) {
            return;
        } else {
            try TerminalClipboardAppRuntime.request(self);
        }
    }

    /// Whether the terminal has shown paste-event support, which Ctrl+V needs
    /// before it asks the terminal for an image on local Linux.
    pub fn terminalPasteEventsProven(self: *const Self) bool {
        return self.terminal_input_runtime.pasteEventsProven();
    }

    pub fn contextRegistry(self: *const Self) context_contract.Registry {
        var registry = default_context_registry;
        if (comptime host_profile.js_host_workspace) {
            registry.instruction_files = self.workspace_host.instructionFiles();
        }
        return registry;
    }

    pub fn workspaceHostInfo(self: *const Self) ?*const js_host_workspace.Info {
        if (comptime host_profile.js_host_workspace) return self.workspace_host.info();
        return null;
    }

    pub fn workspaceExecutor(self: *const Self) ?js_host_workspace.Executor {
        if (comptime host_profile.js_host_workspace) return self.workspace_host.executor();
        return null;
    }

    pub fn promptPolicy(_: *const Self, agent: *const agents.Agent) prompt_policy.Policy {
        var policy = builtin_context.prompt_policy;
        if (agent.profile.system_prompt) |system_prompt| policy.system_prompt = system_prompt;
        return policy;
    }

    pub fn slashRegistry(self: *const Self) command_specs.SlashRegistry {
        var registry = builtin_commands.slashRegistry();
        if (!self.monitor_enabled) registry = registry.withoutMonitorInMenu();
        registry.argument_groups = .{ self.mcp.host_completion, self.launch_completion.entries, self.theme_catalog.completions() };
        return registry;
    }

    pub fn skillsCommandProvider(_: *const Self) skill_commands.Provider {
        return builtin_skills.command_provider;
    }

    pub fn urlOpener(_: *const Self) host.UrlOpener {
        return if (comptime host_profile.url_opening)
            url_opener.native_opener
        else if (comptime host_profile.js_host_url_open)
            js_host_url_opener.opener
        else
            host.unavailable_url_opener;
    }

    /// Saves the crash report for `err`. The caller owns the path and frees it
    /// with `app.alloc`; an error means the report was not saved.
    pub fn writeCrashReport(self: *Self, err: anyerror) anyerror!trace_report.SavedCrashReport {
        return trace_report.writeCrashReport(self, err);
    }

    /// The credits lookup of the instance on show, for `/credits`. The Token
    /// Pass check asks AI Gateway's own (`providerCredits(.gateway)`).
    pub fn creditsProvider(self: *const Self) gateway_provider.CreditsProvider {
        return self.providerSet()
            .select(provider_runtime.provider(self))
            .credits orelse gateway_provider.unavailable_credits_provider;
    }

    /// The stream provider of `agent`'s provider. Each instance runs on its
    /// own provider, so this never reads the first instance's.
    pub fn agentStreamProvider(self: *const Self, agent: *const agents.Agent) agent_stream_provider.Provider {
        return self.providerSet()
            .select(provider_runtime.providerOf(self, agent))
            .agent_stream_or_unavailable();
    }

    /// Fixed low-cost model `agent`'s provider uses for session title
    /// generation; null when the provider does not support generated titles.
    pub fn sessionTitleModel(self: *const Self, agent: *const agents.Agent) ?[]const u8 {
        return self.providerSet()
            .select(provider_runtime.providerOf(self, agent))
            .title_model;
    }

    pub fn providerCatalog(self: *Self, provider: model_provider.ProviderId) ?model_catalog.Provider {
        return self.providerSet().select(provider).model_catalog;
    }

    pub fn providerCredits(self: *const Self, provider: model_provider.ProviderId) ?gateway_provider.CreditsProvider {
        return self.providerSet().select(provider).credits;
    }

    pub fn cooperativeTransportPulse(self: *Self, agent: *agents.Agent) !void {
        if (comptime !host_target.is_wasm) return;
        // The turn runs on this stack, so vouy exits only once it returns. Each
        // step below can ask to exit, by input or by a command it replays,
        // so the turn stops whichever step asked, as a native exit's
        // `requestShutdown` does.
        defer if (self.should_exit) agent.worker.requestShutdown();
        try self.endHeldTerminalReplies();
        if (try event_loop.pump_ready_input(
            self.terminal,
            &self.should_exit,
            RenderAppRuntime.eventLoopCallbacks(self),
        )) |exit_cause| {
            if (exit_cause == .input_closed) self.should_exit = true;
            return;
        }
        // As the loop's fact collection does: armed gestures expire, a stalled
        // paste ends, and the decoder ends a quiet sequence, such as a lone Esc.
        const input_now_ms = io_mod.milliTimestamp();
        try InputAppRuntime.expireTerminalInputGestures(self, self.screenAgent(), input_now_ms);
        try InputAppRuntime.endStalledContinuation(self, self.screenAgent(), input_now_ms);
        try self.routeTerminalInputIngress(InputAppRuntime.flushQuietTerminalAction(
            self,
            input_now_ms,
            input_escape_timeout_ms,
        ));
        try WorkerAppRuntime.tick(
            self,
            agent,
            app_callbacks.Bindings(App).workerEventHandlers(agent),
        );
        try self.flushRequestedFrame();
    }

    /// The loop's fact collection waits for a cooperative turn to return, so
    /// the turn's pulse ends the waits for terminal replies that it would
    /// end: bytes the theme monitor or the native clear probe held as the
    /// start of a reply, such as a lone Esc, go back to input.
    fn endHeldTerminalReplies(self: *Self) !void {
        self.noteOwnBackground();
        InputAppRuntime.pollThemeMonitor(self, io_mod.milliTimestamp());
        const probe = &self.terminal_input_runtime.native_clear_probe;
        if (probe.active() or probe.awaitingLateResponse()) try self.collectNativeClearProbeFacts();
    }

    pub fn secretStore(self: *const Self) host.SecretStore {
        return self.auth.secret_store;
    }

    pub fn clipboard(_: *const Self) host.Clipboard {
        return if (comptime host_profile.clipboard)
            native_host.clipboard
        else if (comptime host_profile.js_host_clipboard)
            js_host_clipboard.clipboard
        else
            host.unavailable_clipboard;
    }

    /// The title goes through the shell's one tty writer, after any bytes a
    /// busy terminal is still owed (`TranscriptRuntime.writeTerminalTitle`).
    pub fn terminalTitle(self: *const Self) host.TerminalTitle {
        return .{ .context = @constCast(self), .set_fn = setTerminalTitle, .clear_fn = clearTerminalTitle };
    }

    fn setTerminalTitle(context: ?*anyopaque, label: []const u8) void {
        const self: *Self = @ptrCast(@alignCast(context.?));
        var buffer: ui_render.TerminalTitleBuffer = undefined;
        self.shell.writeTerminalTitle(&self.metrics, ui_render.terminalTitleSequence(&buffer, label));
    }

    fn clearTerminalTitle(context: ?*anyopaque) void {
        const self: *Self = @ptrCast(@alignCast(context.?));
        self.shell.writeTerminalTitle(&self.metrics, ui_render.terminal_title_clear_sequence);
    }

    pub fn hasProgramResumeToken() bool {
        return ui_program_resume.keptToken() != null;
    }

    pub fn putProgramResumeToken(environ: *std.process.Environ.Map) !bool {
        return ui_program_resume.putToken(environ);
    }

    pub fn programResumeToken() ?[]const u8 {
        return ui_program_resume.keptToken();
    }

    /// The name the terminal runs to resume: the bare name vouy was started with,
    /// else the path of this binary written into `buffer`.
    pub fn programResumeExecutable(buffer: []u8) ?[]const u8 {
        if (ui_program_resume.programName()) |name| return name;
        var fixed = std.heap.FixedBufferAllocator.init(buffer);
        return self_exe.pathForPeerReexec(fixed.allocator()) catch null;
    }

    pub fn writeProgramStatus(self: *Self, report: []const u8) void {
        self.shell.writeProgramStatus(&self.metrics, report);
    }

    pub fn writeTerminalProgress(self: *Self, report: []const u8) void {
        self.shell.writeTerminalProgress(&self.metrics, report);
    }

    pub fn writeProgramResume(self: *Self, report: []const u8) void {
        self.shell.writeProgramResume(&self.metrics, report);
    }

    /// Flushes pending monitor record changes while the session still holds its
    /// writer lock, keeping the record and logs when monitors were active.
    pub fn flushMonitorRecordForSession(self: *Self, agent: *agents.Agent, session_id: []const u8) void {
        if (comptime !host_target.is_wasm) {
            if (self.runsMonitors(agent)) {
                MonitorAppRuntime.flushForClose(self, agent, session_id);
            }
        }
    }

    pub fn clearProgramResume(self: *Self) void {
        SessionAppRuntime.clearProgramResume(self);
    }

    alloc: Allocator,
    /// Where `init` built the app before it returned a copy; zero for an app
    /// built any other way. `rebindAfterInit` checks that no field still
    /// points into that dead local (`checkNoPointerIntoInitLocal`).
    init_address: usize = 0,
    terminal: TerminalState = .{},

    auth: auth_runtime.Runtime = auth_runtime.Runtime.init(
        app_api_key_validator,
        app_oauth_transport,
        app_secret_store,
    ),
    /// Names the Rex session after the main chat's title, in a Rex tab.
    rex_rename: rex_rename.Renamer = .{},
    provider_selection: provider_runtime.Runtime = provider_runtime.Runtime.init(std.heap.c_allocator),
    model_cache: model_cache_runtime.Runtime = model_cache_runtime.Runtime.init(std.heap.c_allocator, builtin_gateway.models_path),
    /// Personal keyboard shortcuts from the profile, reloaded at turn ends.
    personal_shortcuts: personal_shortcut_runtime.State = .{},
    /// Replaced in `init` with the real home directory.
    usage_dashboard: usage.Dashboard = usage.Dashboard.init(std.heap.c_allocator, usage_host.unset),
    /// The `/credits` lookup in flight, if any.
    credits_lookup: credits_lookup.Lookup = .{},
    /// Whether the credential's team has Token Pass: the check that asks.
    token_pass_check: token_pass_check.State = .{},
    workspace_root: []u8 = &.{},
    workspace_identity: statusline_identity.Runtime = .{},
    workspace_host: WorkspaceHostRuntime = .{},
    workspace: app_workspace_runtime.State = .{},
    permission_engine: PermissionEngine = .{},
    permission_state: app_permission_runtime.State = .{},
    agent_step_limit: usize = default_max_agent_steps,
    web_fetch_runtime: web_fetch_runtime.Runtime = web_fetch_runtime.Runtime.init(.{}),
    web_search_runtime: web_search_runtime.Runtime = web_search_runtime.Runtime.init(.{
        .provider = if (host_profile.web_search) builtin_providers.native.gateway.vouy_search else null,
    }),
    web_search_models_path: []const u8 = builtin_gateway.models_path,
    lifecycle_runtime: hooks.Runtime = hooks.Runtime.init(std.heap.c_allocator),
    lifecycle_view: hooks.RuntimeView = hooks.RuntimeView.empty(),
    /// The user's hooks runtime for this process, or null when hooks are off or on Wasm.
    user_hooks: UserHooksSlot = if (host_target.is_wasm) {} else null,
    notifications: builtin_hooks.notifications.State = .{},
    herdr: builtin_hooks.Client = .{},
    program_status: ui_program_status.Reporter = .{},
    terminal_progress: ui_terminal_progress.Reporter = .{},
    program_resume: ui_program_resume.Reporter = .{},
    rex_rule: rex_rule.Installer = .{},

    prompt_history: PromptHistoryRuntime = .{},
    requested_resume: ?cli_surface.ResumeTarget = null,
    approval_screen: ApprovalScreenState = .{},

    should_exit: bool = false,
    /// The notices no frame has shown yet, which the exit writes if it comes first.
    owed_notices: app_lifecycle.OwedNotices = .{},
    /// The restart the picker's folder question asked for, which the exit runs.
    session_folder_relaunch: ?app_session_runtime.FolderRelaunch = null,
    /// This launch's flags as argv words, for the restart in a session's
    /// folder (`LaunchModifiers.relaunch_args`, D112). Owned.
    launch_args: [][]u8 = &.{},
    /// The permission mode this launch named (`--permission-mode` and its
    /// shortcuts), which wins over a profile's own mode, as `--model` wins
    /// over a profile's model. The folder restart names the mode in use, so
    /// a mode the person narrowed stays narrowed (D112).
    launch_permission_override: ?PermissionMode = null,
    input_runtime: InputRuntime = .{},
    terminal_input_runtime: TerminalInputRuntime = .{},
    control: app_control_runtime.State = .{},
    /// The clipboard image read for /paste and Ctrl+V, off the input loop.
    clipboard_read: clipboard_read_mod.Runtime = .{},
    /// The main conversation's own state.
    main_agent: agents.Agent = .{},
    /// The agent the main loop is working for. Null means main, so `App` can
    /// move by value before the loop starts; a visit to main while a
    /// subagent is on screen points it at `main_agent`. Read only through
    /// `screenAgent`.
    screen_owner: ?*agents.Agent = null,
    /// Every agent the app runs besides the first instance: the other
    /// instances, in launch order, and the subagents, in the order they
    /// started, each marked by its role. Owned by
    /// `app_agents_runtime`.
    child_agents: std.ArrayList(*app_agents_runtime.ChildAgent) = .empty,
    /// The `screen_id` the next agent in `child_agents` gets; 0 is the
    /// first instance's. Owned by `app_agents_runtime`; main loop only, like
    /// the writes to `child_agents`.
    next_screen_id: u64 = 1,
    /// Whether an upgrade's restart waits for the turns to stop (Ctrl+G):
    /// the one fact every agent's worker reads, from when the agent comes to
    /// exist (`AgentsAppRuntime.shareRestartPhase`). Asked and taken back
    /// on the main loop by `app_agents_runtime` (`requestYields`,
    /// `cancelYields`).
    restart_phase: worker_runtime.RestartPhase = .{},
    /// What every instance starts from, and how many startup opens. Owned
    /// by `app_instances_runtime`.
    instances: app_instances_runtime.State = .{},
    /// The subagent on screen, or null while main is. Owned by
    /// `app_agents_runtime.zig`, which moves screens between agents.
    agent_on_screen: ?*app_agents_runtime.ChildAgent = null,
    /// Main's transcript, paced text, and draft while a subagent is on screen.
    main_screen: app_agents_runtime.ScreenSlot = .{},
    /// The subagent whose question main's prompt holds, while main is on
    /// screen. Owned by `app_agents_runtime.zig`.
    question_lender: ?*app_agents_runtime.ChildAgent = null,
    /// The subagent whose approval main's prompt holds, while main is on
    /// screen. Owned by `app_agents_runtime.zig`.
    approval_lender: ?*app_agents_runtime.ChildAgent = null,
    /// The subagent whose wait only the person can continue, while a view
    /// shows it as a card. Owned by `app_agents_runtime.zig`.
    wait_card_lender: ?*app_agents_runtime.ChildAgent = null,
    /// The Enter that answers a card is followed by one more, which must not
    /// submit the draft the card hid. Owned by `app_input_runtime.zig`.
    wait_card_enter_guard: wait_card.EnterGuard = .{},
    /// The agent the open model picker changes, while a view opened it for a
    /// subagent's wait. Owned by `app_agents_runtime.zig`.
    model_choice_target: ?*agents.Agent = null,
    /// How many subagent prompts have been asked, which orders them for the
    /// instance's screen. Owned by `app_agents_runtime.zig`.
    prompt_order: u64 = 0,
    /// Runs the subagent host hands to child agents. Owned by
    /// `app_agents_runtime`.
    child_handoffs: app_agents_runtime.Handoffs = .{},
    shell: TranscriptRuntime = .{},
    /// The sandbox policy for shell commands, loaded at startup when
    /// `experimental.sandbox_execution` is on. Null when it is off, or when the
    /// load ran out of memory. Destroyed at teardown, after the agents.
    sandbox_policy: ?*sandbox_policy.Policy = null,
    /// `experimental.monitor`, read once at startup. While it is off the
    /// monitor tool is not offered, the loop looks at no monitor, and no
    /// record or file of one is kept.
    monitor_enabled: bool = false,
    /// Inline `/monitor` catalog menu state, owned by `app_monitor_runtime.zig`.
    monitor_menu: monitor_mod.menu.State = .{},
    pacer: assistant_pacer.AssistantPacer = .{},

    terminal_client: terminal_client_runtime.Runtime = .{},

    upgrader: auto_upgrade.AutoUpgrade = .{},
    mcp: app_mcp_runtime.State = .{},
    /// What the last `/trust` listed, for `/trust yes` (app_folder_trust_runtime.zig).
    folder_trust: app_folder_trust_runtime.State = .{},
    /// The `/hook` verbs, run off the UI thread (app_hook_job_runtime.zig).
    hook_job: app_hook_job_runtime.State = .{},
    /// The `/trace` job: git, `ps`, the file write, and the clipboard copy, off the UI thread
    /// (app_trace_job_runtime.zig).
    trace_job: app_trace_job_runtime.State = .{},
    /// A setting change waiting for its ConfigChange hooks (app_hook_gate_runtime.zig).
    hook_gate: app_hook_gate_runtime.State = .{},
    mods: if (build_options.libvouy) struct {} else app_mods_runtime.State = .{},
    theme_source: @import("core/themes/themes.zig").Source = .{},
    /// Every theme `/theme` and live mode flips applied, kept until exit
    /// (app_render_runtime.zig `redrawInTheme`).
    applied_themes: @import("core/shared/theme.zig").AppliedThemes = .{},
    /// The profiles `/launch` completes.
    launch_completion: app_profile_runtime.LaunchCompletion = .{},
    /// The themes `/theme` lists and completes.
    theme_catalog: @import("core/themes/themes.zig").Live = .{},
    /// What the live check last saw of the profile's theme.
    theme_sync: app_theme_runtime.State = .{},
    skills: skill_runtime.Runtime = .{},
    file_index: file_index_mod.FileIndex = .{},
    context_enabled: bool = true,
    context_limits: config_runtime.context_limits.Values = .{},
    /// Where built-in tools are offered, from the settings files.
    tool_placement: config_runtime.tool_placement.Overrides = .{},
    /// The built-in tools offered through toolbox, fixed for the process, so
    /// a conversation's tools never change while it runs.
    toolbox_behind: config_runtime.tool_placement.Behind = config_runtime.tool_placement.behindToolbox(.{}, &.{}),
    fast_mode: bool = false,
    auto_upgrade_enabled: bool = true,
    rex_resume_rule_enabled: bool = true,

    statusline_context: bool = false,
    statusline_session: bool = false,
    /// Resolved `session_titles` preference: generate a model-written session
    /// title from the first prompt of a fresh session.
    session_title_generation: bool = true,
    /// Resolved `rex_session_rename` preference: name the Rex session after
    /// the main chat's title when Rex lets agents rename sessions.
    rex_session_rename_enabled: bool = true,
    /// Resolved `cache_warming` preference: ping a waiting Claude
    /// conversation's prompt cache so it stays alive.
    cache_warming: bool = true,

    metrics: Metrics = .{},
    pub fn screenAgent(self: anytype) @TypeOf(&self.main_agent) {
        agents.assertLoopThread(@returnAddress());
        return self.screen_owner orelse &self.main_agent;
    }

    pub fn anyMenuOrPickerActive(self: *const Self, agent: *const agents.Agent) bool {
        return RenderAppRuntime.anyMenuOrPickerActive(self, agent);
    }

    pub fn init(
        alloc: Allocator,
        launch: *cli_surface.InteractiveLaunch,
        auth_mode: credentials.AuthMode,
    ) !Self {
        var app = Self{
            .alloc = alloc,
            .auth = undefined,
            .usage_dashboard = undefined,
            .input_runtime = undefined,
            .shell = TranscriptRuntime.init(),
            .lifecycle_runtime = hooks.Runtime.init(alloc),
            .terminal_client = terminal_client_runtime.Runtime.init(if (comptime host_target.is_wasm)
                process_provider.unavailable_provider
            else
                shell_process_provider.provider),

            .main_agent = .{ .session_persistence = undefined, .session = undefined },
        };
        auth_runtime.Runtime.initIntoWithMode(
            &app.auth,
            app_api_key_validator,
            app_oauth_transport,
            app_secret_store,
            auth_mode,
        );
        app.usage_dashboard = usage.Dashboard.init(
            std.heap.c_allocator,
            usage_host.host(io_mod.homeDir() orelse ""),
        );
        app_session_runtime.initPersistence(&app.main_agent.session_persistence);
        InputRuntime.initInto(&app.input_runtime);
        SessionRuntime.initInto(&app.main_agent.session, max_history_turns);
        app.main_agent.worker.trace_agent = "main";
        if (comptime host_profile.js_host_workspace) {
            app.workspace_host = js_host_workspace.Runtime.init(alloc) catch |err| blk: {
                if (err != error.WorkspaceUnavailable) {
                    debug_trace.logf("workspace", "js host workspace unavailable err={s}", .{@errorName(err)});
                }
                break :blk .{};
            };
        }
        if (comptime host_profile.js_host_prompt_history) {
            if (js_host_prompt_history.available()) {
                _ = app.prompt_history.initializeWithProvider(
                    app.prompt_history.enabled,
                    js_host_prompt_history.provider,
                );
            }
        }
        app.shell.notebook.max_transcript_bytes = max_transcript_bytes;
        if (launch.requested_resume) |target| {
            app.requested_resume = target;
            launch.requested_resume = null;
        }
        errdefer if (app.requested_resume) |*target| target.deinit(alloc);
        // A copy: a failed init runs again on the same launch.
        app.launch_args = try cli_surface.dupeArgs(alloc, launch.modifiers.relaunch_args);
        errdefer cli_surface.freeArgs(alloc, app.launch_args);
        if (comptime !host_target.is_wasm) {
            try app.control.configure(alloc, launch.modifiers.control_dir, launch.modifiers.control_key_input);
            ControlAppRuntime.adoptHandoffState(&app);
        }
        errdefer app.control.deinit(alloc);
        // The `vouy "<prompt>"` prompt is the first instance's.
        app.main_agent.submission.launch_prompt = launch.initial_prompt;
        app.main_agent.submission.launch_prompt_has_session = if (app.requested_resume) |target| target != .pick else true;
        launch.initial_prompt = null;
        errdefer if (app.main_agent.submission.launch_prompt) |prompt| alloc.free(prompt);

        if (launch.modifiers.profile_name) |name| {
            if (comptime host_profile.tools) {
                try ProfileAppRuntime.applyLaunchProfile(&app, name, builtin_context.prompt_policy.system_prompt, builtin_tools.advertisement_set);
            }
        }
        const launch_profile = &app.main_agent.profile.profile;
        const launch_model = app_profile_runtime.launchModel(
            launch.modifiers.model_override,
            launch.modifiers.provider_override != null,
            config_runtime.modelEnvOverride(),
            launch_profile.model,
        );
        app.init_address = @intFromPtr(&app);
        app.terminal_progress.enabled = ui_terminal_progress.supported();
        try BootstrapAppRuntime.bootstrap(
            &app,
            &app.main_agent,
            footer_rows,
            builtin_gateway.default_model,
            default_max_agent_steps,
            handle_sigwinch,
            .{
                .load_mcp_host = if (comptime host_target.is_wasm) null else builtin_mcp.loadHost,
                .skill_root_policy = if (comptime host_target.is_wasm) wasm_skill_root_policy else builtin_skills.root_policy,
                .terminal_title = app.terminalTitle(),
            },
            .{
                .provider = launch.modifiers.provider_override,
                .model = launch_model,
                .effort = launch.modifiers.effort_override orelse launch_profile.effort,
                .model_from_profile = launch.modifiers.model_override == null and launch_model != null,
                .effort_from_profile = launch.modifiers.effort_override == null and launch_profile.effort != null,
                .fast = launch.modifiers.fast_override,
                .ultrafast = launch.modifiers.ultrafast_override,
                .provider_order = launch.modifiers.provider_order_override,
                .provider_strict = launch.modifiers.provider_strict_override,
                .permission_mode = launch.modifiers.permission_override,
                .upgrade_relaunch = launch.upgrade_relaunch != null,
            },
        );
        errdefer app.deinit();
        app.launch_permission_override = launch.modifiers.permission_override;
        if (launch.modifiers.profile_name != null) try ProfileAppRuntime.applyLaunchMode(&app);
        // The first instance is launched; startup opens the rest once the
        // app has its final address.
        try app.instances.seed.captureProfile(alloc, launch.modifiers.profile_name);
        app.instances.launched = 1;
        app.instances.startup_count = launch.modifiers.instances orelse app_instances_runtime.testHookCount();
        try WorkspaceAppRuntime.applyLaunch(
            &app,
            launch.modifiers.additional_directories,
            launch.modifiers.saved_directories_suppressed,
        );
        if (comptime !host_target.is_wasm) {
            app.provider_selection.ensureGatewayHttpPool();
            if (app.provider_selection.selection().provider == .gateway) {
                if (app.provider_selection.gateway_http_pool) |pool| {
                    pool.warmAsync(gateway_client.resolveChatUrlForWarmup(builtin_gateway.agentChatUrl()));
                }
            }
        }
        app.context_limits.applyCommandLine(launch.modifiers.context_limit_overrides);
        app.toolbox_behind = config_runtime.tool_placement.behindToolbox(app.tool_placement, launch.modifiers.tool_placement_overrides);
        // The launch profile narrowed main's tools before the tools behind
        // toolbox were placed; a tool it lists that now sits there needs
        // toolbox.
        if (launch.modifiers.profile_name != null) {
            if (comptime host_profile.tools) {
                try ProfileAppRuntime.narrowProfileTools(&app, &app.main_agent, builtin_tools.advertisement_set);
            }
        }
        if (comptime host_profile.durable_sessions or host_profile.js_host_sessions) {
            if (app.requested_resume != null) {
                const resumed = if (launch.upgrade_relaunch != null)
                    SessionAppRuntime.resumeRequestedSessionAfterUpgrade(
                        &app,
                        &app.main_agent,
                        app_version,
                        build_update_channel,
                        launch.upgrade_relaunch.?.previous_revision orelse "",
                        build_revision,
                    )
                else
                    SessionAppRuntime.resumeRequestedSession(&app, &app.main_agent);
                const group_restore = resumed catch |err| {
                    // Why a v1 session could not be converted, for the exit message (D61).
                    launch.resume_refusal = SessionAppRuntime.conversionRefusal(&app.main_agent, alloc, err);
                    return err;
                };
                // Resuming brings the session's whole host back:
                // with the startup instances, or once the picker has chosen.
                switch (group_restore) {
                    .at_startup => app.instances.restore_pending = true,
                    .on_pick => app.instances.restore_on_pick = true,
                }
                SessionAppRuntime.syncTerminalTitle(&app, &app.main_agent);
            } else if (launch.upgrade_relaunch) |relaunch| {
                SessionAppRuntime.writeUpgradeNotice(&app, app_version, build_update_channel, relaunch.previous_revision orelse "", build_revision) catch |err|
                    debug_trace.logf("session", "event=upgrade_notice_unavailable err={s}", .{@errorName(err)});
            } else {
                SessionAppRuntime.queueInterruptedTurnHint(&app);
            }
        }
        const env_disabled = env_settings.autoUpgradeEnvOff();
        if (env_disabled or !auto_upgrade.shouldEnableForCurrentExecutable()) {
            app.auto_upgrade_enabled = false;
        }
        if (comptime !host_profile.auto_upgrade) app.auto_upgrade_enabled = false;
        try HostConfigAppRuntime.restore(&app, &app.main_agent, builtin_modes.registry);
        SessionAppRuntime.syncTerminalTitle(&app, &app.main_agent);
        return app;
    }

    pub fn persistAcceptedModel(self: *App, model: []const u8) !void {
        HostConfigAppRuntime.persistModel(self, model);
    }

    pub fn persistAcceptedPermissionMode(self: *App, mode: PermissionMode) !void {
        HostConfigAppRuntime.persistPermissionMode(self, mode);
    }

    pub fn configureNotifications(self: *App, agent: *agents.Agent) !void {
        // Register herdr hooks before NotificationAppRuntime.configure freezes
        // the lifecycle runtime (its call to freeze() is the sole freeze site).
        try HerdrAppRuntime.configure(self, SessionAppRuntime.activeSessionId(agent));
        try NotificationAppRuntime.configure(self);
    }

    pub fn installCooperativePulse(_: *App, agent: *agents.Agent) void {
        app_callbacks.Bindings(App).installCooperativePulse(agent);
    }

    pub fn rebindAfterInit(self: *App, agent: *agents.Agent) void {
        SessionAppRuntime.rebindAfterMove(self, agent);
        // The phase lives in the app, so main's worker can point at it only
        // at the app's final address.
        AgentsAppRuntime.shareRestartPhase(self, agent);
        // The pulse points at main's agent, so it waits for the final address too.
        self.installCooperativePulse(agent);
        self.auth.picker_opening = .{ .context = self, .run = closeComposerMenusForAuthPicker };
        // The bootstrap set the one tty writer on `init`'s local app. Left
        // there, every terminal query, mode, and title would change the
        // queue of a stack frame that is gone.
        if (self.terminal.tty_writer != null) {
            self.terminal.tty_writer = .{ .shell = &self.shell, .metrics = &self.metrics };
        }
        // The WebAssembly terminal runs `/usage` fetches in its event loop,
        // which they pulse through the app while they wait.
        if (comptime host_target.is_wasm) {
            self.usage_dashboard.host = usage_host.cooperativeHost(App, self, self.usage_dashboard.host.home);
        }
        self.checkNoPointerIntoInitLocal();
    }

    /// Debug builds: panics when a word of the app still points into the
    /// local `init` built it in, which is gone once `init` returns. Each such
    /// pointer must be set again in `rebindAfterInit`. The check reads only
    /// the app's own bytes, not memory the app points to.
    fn checkNoPointerIntoInitLocal(self: *const App) void {
        if (comptime builtin.optimize != .debug) return;
        var first: InitLocalPointer = undefined;
        if (self.pointersIntoInitLocal(&first) == 0) return;
        std.debug.panic("app field {s} (+{d}) still points into the app init built, at its {s}; rebind it in rebindAfterInit", .{ appFieldAt(first.offset), first.offset, appFieldAt(first.target) });
    }

    /// A word of the app at `offset` that holds the address of `target`
    /// bytes into the local `init` built the app in.
    const InitLocalPointer = struct { offset: usize, target: usize };

    /// Reads a value by its type for addresses inside the old local's
    /// `old_len` bytes at `old`. It reads each pointer, the pointer of a
    /// slice, the payload of a non-null optional and of an error union that
    /// holds no error, the active payload of a tagged union, each element of
    /// an array, and each field of a struct. Padding and data such as an
    /// integer are never read, so stale stack bytes in them cannot count
    /// (FXC-3333). Where the type cannot say which bytes are a live pointer,
    /// in an untagged or extern union, a packed struct or union, a vector of
    /// pointers, or an array of bytes or words, it reads every aligned word,
    /// as the old check read the whole app.
    const InitLocalScan = struct {
        base: usize,
        old: usize,
        old_len: usize,
        first: ?*InitLocalPointer,
        found: usize = 0,

        fn address(scan: *InitLocalScan, at: usize, word: usize) void {
            if (word < scan.old or word >= scan.old + scan.old_len) return;
            if (scan.found == 0) if (scan.first) |out| {
                out.* = .{ .offset = at - scan.base, .target = word - scan.old };
            };
            scan.found += 1;
        }

        fn everyWord(scan: *InitLocalScan, bytes: []const u8) void {
            const end = @intFromPtr(bytes.ptr) + bytes.len;
            var at = std.mem.alignForward(usize, @intFromPtr(bytes.ptr), @alignOf(usize));
            while (at + @sizeOf(usize) <= end) : (at += @sizeOf(usize)) {
                scan.address(at, @as(*const usize, @ptrFromInt(at)).*);
            }
        }

        fn value(scan: *InitLocalScan, comptime T: type, v: *const T) void {
            if (comptime !mayHoldPointer(T)) return;
            switch (@typeInfo(T)) {
                .pointer => |info| {
                    const word = if (info.size == .slice) @intFromPtr(v.ptr) else @intFromPtr(v.*);
                    scan.address(@intFromPtr(v), word);
                },
                .optional => |info| if (v.*) |*payload| scan.value(info.child, payload),
                .error_union => |info| if (v.*) |*payload| scan.value(info.payload, payload) else |_| {},
                .array => |info| {
                    if (comptime isRawWords(info.child)) return scan.everyWord(std.mem.asBytes(v));
                    for (v) |*item| scan.value(info.child, item);
                },
                .@"struct" => |info| {
                    if (info.layout == .@"packed") return scan.everyWord(std.mem.asBytes(v));
                    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
                        if (attrs.@"comptime") continue;
                        scan.value(Field, &@field(v.*, name));
                    }
                },
                .@"union" => |info| {
                    const Tag = info.tag_type orelse return scan.everyWord(std.mem.asBytes(v));
                    const active: Tag = v.*;
                    inline for (info.field_names, info.field_types) |name, Field| {
                        if (active == @field(Tag, name)) scan.value(Field, &@field(v.*, name));
                    }
                },
                .vector => scan.everyWord(std.mem.asBytes(v)),
                else => {},
            }
        }

        fn mayHoldPointer(comptime T: type) bool {
            @setEvalBranchQuota(100_000);
            if (@sizeOf(T) < @sizeOf(usize)) return false;
            return switch (@typeInfo(T)) {
                .pointer => true,
                .optional => |info| mayHoldPointer(info.child),
                .error_union => |info| mayHoldPointer(info.payload),
                .array => |info| isRawWords(info.child) or mayHoldPointer(info.child),
                .vector => |info| @typeInfo(info.child) == .pointer,
                inline .@"struct", .@"union" => |info| inline for (info.field_types) |Field| {
                    if (mayHoldPointer(Field)) break true;
                } else false,
                else => false,
            };
        }

        fn isRawWords(comptime T: type) bool {
            return T == u8 or T == usize;
        }
    };

    /// How many pointers of the app hold an address inside the local `init`
    /// built it in; `first`, when given, gets the first of them.
    fn pointersIntoInitLocal(self: *const App, first: ?*InitLocalPointer) usize {
        const old = self.init_address;
        if (old == 0 or old == @intFromPtr(self)) return 0;
        var scan: InitLocalScan = .{ .base = @intFromPtr(self), .old = old, .old_len = @sizeOf(App), .first = first };
        scan.value(App, self);
        return scan.found;
    }

    fn appFieldAt(offset: usize) []const u8 {
        const info = @typeInfo(App).@"struct";
        inline for (info.field_names, info.field_types) |name, Field| {
            const start = @offsetOf(App, name);
            if (offset >= start and offset < start + @sizeOf(Field)) return name;
        }
        return "(padding)";
    }

    pub fn setNotificationPreferences(
        self: *App,
        turn_end: bool,
        attention_required: bool,
        max: bool,
    ) void {
        NotificationAppRuntime.setPreferences(self, .{
            .turn_end = turn_end,
            .attention_required = attention_required,
            .max = max,
        });
    }

    /// Applies a `theme` setting value now; see `applyThemeSetting` in
    /// app_render_runtime.zig.
    pub fn applyThemeSetting(self: *App, value: ?[]const u8) !bool {
        return RenderAppRuntime.applyThemeSetting(self, value);
    }

    /// Whether a frame drawn outside the render loop, as the `/new`
    /// scrollback handoff's, keeps the terminal's background; see
    /// `keepsTerminalBackground` in app_render_runtime.zig.
    pub fn keepsTerminalBackground(self: *App) bool {
        return RenderAppRuntime.keepsTerminalBackground(self);
    }

    pub fn notificationPreferences(self: *const App) app_notification_runtime.Preferences {
        return NotificationAppRuntime.preferences(self);
    }

    pub fn soundMaxEnabled(self: *const App) bool {
        return NotificationAppRuntime.maxEnabled(self);
    }

    pub fn queueNotification(
        self: *App,
        notification: app_notification_runtime.Notification,
    ) void {
        NotificationAppRuntime.queue(self, notification);
    }

    /// Plays turn-end cues once the reply is shown and the work on screen is done.
    fn releaseHeldNotifications(self: *App) void {
        NotificationAppRuntime.presentationFinished(self);
    }

    pub fn flushNotifications(self: *App) void {
        NotificationAppRuntime.flush(self);
    }

    pub fn playStartupSound(self: *App) void {
        NotificationAppRuntime.playCue(self, .bloom);
    }

    pub fn playCancelSound(self: *App) void {
        NotificationAppRuntime.playCue(self, .press);
    }

    pub fn playInteractionSound(self: *App) void {
        NotificationAppRuntime.playCue(self, .click);
    }

    pub fn playInputClearedSound(self: *App) void {
        NotificationAppRuntime.playMaxCue(self, .release);
    }

    pub fn playSlashMenuSound(self: *App) void {
        NotificationAppRuntime.playMaxCue(self, .toggle);
    }

    /// What the busiest open agent is doing, for herdr's pane state.
    pub fn agentsBusiest(self: *App) app_agents_runtime.Busiest {
        return AgentsAppRuntime.busiest(self);
    }

    /// Whether any agent's turn began or went on since the last call.
    pub fn agentsBeganWork(self: *App) bool {
        return AgentsAppRuntime.takeBeganWork(self);
    }

    /// An agent other than the one on screen that waits for the user, which
    /// an upgrade's restart must not stop. Its name may use `buf`.
    pub fn needsUserElsewhere(self: *App, buf: []u8) ?app_agents_runtime.BusyAgent {
        return AgentsAppRuntime.needsUserElsewhere(self, buf);
    }

    pub fn queuedWorkElsewhere(self: *App, buf: []u8) ?[]const u8 {
        return AgentsAppRuntime.queuedWorkElsewhere(self, buf);
    }

    /// Asks the running turns of every agent to stop at their next step
    /// boundary, for an upgrade's restart, an agent that comes to exist
    /// while the restart waits too (`AgentsAppRuntime.requestYields`).
    pub fn requestTurnYields(self: *App) void {
        AgentsAppRuntime.requestYields(self);
    }

    /// Lets the turns held for an upgrade's restart return.
    pub fn releaseTurnYields(self: *App) void {
        AgentsAppRuntime.releaseYields(self);
    }

    /// Takes back `requestTurnYields` when the upgrade's restart is cancelled.
    pub fn cancelTurnYields(self: *App) void {
        AgentsAppRuntime.cancelYields(self);
    }

    /// Whether a turn runs that the restart has not already held at its step boundary.
    pub fn anyTurnUnheld(self: *App) bool {
        return AgentsAppRuntime.anyTurnUnheld(self);
    }

    /// Whether any agent's turn still runs, which an upgrade's restart waits for.
    pub fn anyTurnRunning(self: *App) bool {
        return AgentsAppRuntime.anyTurnRunning(self);
    }

    pub fn screenSubagentsWorking(self: *App) bool {
        return AgentsAppRuntime.screenSubagentsWorking(self);
    }

    pub fn screenWorkGoing(self: *App) bool {
        return AgentsAppRuntime.screenWorkGoing(self);
    }

    /// Logs the queued work vouy drops as it exits for an upgrade's restart.
    pub fn logHeldWorkForRestart(self: *App) void {
        AgentsAppRuntime.logHeldWork(self);
    }

    /// `agent`'s turn needs the user: an approval or a question.
    pub fn dispatchAttentionRequired(
        self: *App,
        agent: *agents.Agent,
        turn_id: u64,
        kind: hooks.AttentionKind,
    ) void {
        NotificationAppRuntime.dispatchAttentionRequired(self, SessionAppRuntime.activeSessionId(agent), turn_id, kind);
    }

    /// Must be called after init() returns so the AutoUpgrade thread
    /// captures a pointer to the final App location (not a temporary).
    pub fn startAutoUpgrade(self: *App) void {
        if (self.auto_upgrade_enabled) {
            self.upgrader.start(self.alloc, currentBuild());
        }
    }

    pub fn applyReadyUpgradeShortcut(self: *App, agent: *agents.Agent) !void {
        try UpgradeAppRuntime.applyReadyUpgrade(self, agent);
    }

    pub fn prepareResumeHandoffForUpgrade(_: *App, agent: *agents.Agent) !void {
        try SessionAppRuntime.prepareResumeHandoff(agent);
    }

    pub fn requestUpgradeRelaunch(
        self: *App,
        executable_path: []const u8,
    ) !void {
        try self.upgrader.requestRelaunch(executable_path);
    }

    pub fn requestResumeHandoffForUpgrade(_: *App, agent: *agents.Agent) void {
        SessionAppRuntime.requestUpgradeResumeHandoff(agent);
    }

    pub fn cancelResumeHandoffForUpgrade(_: *App, agent: *agents.Agent) void {
        SessionAppRuntime.cancelUpgradeResumeHandoff(agent);
    }

    pub fn takeUpgradeRelaunchRequest(
        self: *App,
    ) ?auto_upgrade.RelaunchRequest {
        return UpgradeAppRuntime.takeRelaunchForExit(self);
    }

    /// Reads `--control-key-fd` once, before the app starts: a start can run
    /// twice, and the fd is closed after the read.
    pub fn readControlKeyInput(alloc: std.mem.Allocator, modifiers: *cli_surface.LaunchModifiers) !void {
        if (comptime host_target.is_wasm) return;
        const fd = modifiers.control_key_fd orelse return;
        if (modifiers.control_key_input != null) return;
        modifiers.control_key_input = try app_control_runtime.readKeyInputAtStartup(alloc, fd);
    }

    /// The control dir's handoff to the vouy an upgrade relaunch starts.
    pub fn takeControlHandoff(self: *App) app_control_runtime.HandoffResult {
        if (comptime host_target.is_wasm) return .off;
        return ControlAppRuntime.prepareHandoff(self);
    }

    pub fn takeSessionFolderRelaunch(self: *App) ?app_session_runtime.FolderRelaunch {
        const relaunch = self.session_folder_relaunch;
        self.session_folder_relaunch = null;
        return relaunch;
    }

    /// Native interactive exit. Runs only the work whose effects outlive the
    /// process: restoring the terminal, persisting the session, finishing
    /// durable credential saves, and terminating child processes. Memory and
    /// threads that hold no durable state are left for process exit, so a
    /// thread blocked on the network or a disk scan cannot hold the prompt.
    /// The caller must end the process without further teardown; the returned
    /// handoff is owned by the caller.
    pub fn shutdownForProcessExit(self: *App) app_session_runtime.ShutdownOutcome {
        // The process ends here, so every session closed below reports exit, whatever brought it here. A hangup
        // closes without setting should_exit, and its SessionEnd hooks would otherwise run as a switch.
        self.should_exit = true;
        // The notices the input pass that ended vouy wrote, which no frame showed. Taken before the exit writes its
        // own, which its last words already say.
        const owed_notices = self.owed_notices.take();
        // Shutdown is main's own; its subagents stop in stopChildren and
        // shutdownChildren. Main is named here, not found as the agent on
        // screen, so quitting from a subagent's screen stops main.
        const main_agent = &self.main_agent;
        var shutdown_trace = app_lifecycle.ShutdownStageTrace.init();
        // First, so a /trace job whose git ends during the stages below writes no file; `trace_job_wait` waits for it
        // within the exit's deadline.
        self.trace_job.cancel();
        // First too, so an MCP reload changes no host from here on; `mcp_children_terminate` awaits it.
        self.mcp.cancelReload();
        // Failed startups (no TTY, too small) never earn a shutdown report.
        const was_interactive = self.holdsTerminal();
        // The exit's last words are a fact of its start, so all they depend
        // on is decided here, before the closer can see the exit
        // (`tests/tla/tui_close/TuiClose.tla` LastWords). The resume request
        // moves from a subagent's screen to its instance, and from an
        // instance that saved nothing to one that saved a turn.
        AgentsAppRuntime.liftResumeIntent(self);
        // Counted now, so every end of the exit, a cut too, says how many
        // prompts had not started (R3.8). No worker takes them from here on:
        // only the event loop, which the exit ended, sends a waiting prompt.
        const unsent_prompts = InputSubmitRuntime.discardSubmissions(self, main_agent, "shutdown") +
            AgentsAppRuntime.discardChildSubmissions(self);
        var resume_line_buffer: [512]u8 = undefined;
        // One deadline bounds the whole exit. Each wait below ends by its
        // handover, and past it the closer cuts the exit: it saves and stops,
        // and the turn this exit did not finish stays open for the next
        // launch (`closer.beginExit`, `tests/tla/tui_close/TuiClose.tla`
        // KeyExit, ExitWithinBudget, SessionResumable). Nothing below joins a
        // thread that can wait past it, and nothing is freed: the process
        // ends next. A cut from here on, also one while the terminal is given
        // back, ends with these words.
        app_lifecycle.beginExit(.{
            .owed_notices = owed_notices,
            .unsent_prompts = unsent_prompts,
            .resume_line = self.exitResumeLine(&resume_line_buffer),
        });
        const handover_ms = closer.exitHandoverMs() orelse io_mod.awakeMilliTimestamp();
        if (comptime !host_target.is_wasm) {
            if (self.user_hooks) |*rt| rt.setExitDeadline(handover_ms);
        }
        // Hand the terminal back first; nothing below renders. Keep close
        // handlers installed until the exit's own save and stop
        // (`TuiClose.tla` CloseSavesRequest).
        self.releaseTerminalTraced(&shutdown_trace);
        app_lifecycle.noteTerminalGivenBack();
        defer app_lifecycle.uninstallAbnormalExitHandlers();

        shutdown_trace.begin("background_stops");
        // Exit never waits, not even for a sign-in refresh, which is never cut
        // off: a preparation or prompt refresh still running ends with the
        // process.
        self.auth.leaveProviderPreparationForExit();
        self.auth.leavePromptRefreshesForExit();
        // Client.deinit releases the herdr pane (clear agent + label) when enabled.
        self.herdr.deinit();
        self.stopStream(main_agent);
        main_agent.worker.requestShutdown();
        SessionAppRuntime.requestPersistenceShutdown(main_agent);
        self.upgrader.stopForProcessExit();
        self.rex_rule.stopForProcessExit();
        self.rex_rename.stopForProcessExit();
        self.file_index.requestStop();
        WorkspaceAppRuntime.requestStop(self);
        // Its commands' requests stop waiting for this thread first, so the stop below never waits on them.
        main_agent.mcp_call.end();
        main_agent.managed_executions.terminateForProcessExit();
        // Kills an osascript still exporting the clipboard and joins its worker.
        self.clipboard_read.deinit(self.alloc);
        ControlAppRuntime.deinit(self);
        shutdown_trace.begin("terminals_end");
        // Terminals belong to this process and end with it, with no prompt.
        // Subagents share this client, so theirs end here too. Ending them
        // also releases a worker waiting on one.
        self.terminal_client.closeOwnedTerminals();
        shutdown_trace.begin("children_stop");
        // Main's worker can be waiting on a subagent call. A child or main's
        // worker that does not end by the handover leaves its turn to the
        // closer's save: nothing below may write the sessions they still use.
        if (!AgentsAppRuntime.stopChildrenForExit(self, handover_ms)) return self.cutProcessExit(&shutdown_trace);

        shutdown_trace.begin("worker_join");
        // The worker mutates session state, so it stops before persistence.
        if (!main_agent.waitWorkerEnded(io_mod.getIo(), handover_ms)) return self.cutProcessExit(&shutdown_trace);
        shutdown_trace.begin("finished_prompts_settle");
        WorkerAppRuntime.settleFinishedPromptsForShutdown(self, main_agent) catch |err| {
            SessionAppRuntime.recordShutdownFailure(main_agent, err);
        };
        // Cancel a /usage or /credits fetch in flight before shutdown continues.
        self.usage_dashboard.deinit();
        self.credits_lookup.leaveForExit();
        // The Token Pass check never renews a sign-in, so stopping it
        // returns at once.
        self.token_pass_check.deinit();
        InputSubmitRuntime.discardLaunchPrompt(self, "shutdown");
        // Process exit skips the model cache's deinit, so a waiting
        // `/model <name>` is dropped and traced here.
        self.model_cache.dropHeldModelQuery("shutdown");
        shutdown_trace.begin("children_close");
        // Children close first: they borrow main's session store.
        AgentsAppRuntime.shutdownChildren(self);
        shutdown_trace.begin("session_close");
        // The resume command is the first instance's, or the launched
        // instance's the user quit from, which its teardown kept.
        const resume_handoff = SessionAppRuntime.finalizePersistenceWithResumeHandoff(self, main_agent) orelse
            self.instances.takeExitHandoff();
        const shutdown_failure = main_agent.session_persistence.shutdown_failure;
        // These delete image snapshots and log discarded drafts.
        main_agent.worker.deinit(std.heap.c_allocator);
        self.clearPendingImages(main_agent);
        shutdown_trace.begin("transcript_loads_stop");
        // Full-detail loads read saved results through the session store,
        // so their threads end before it closes.
        self.shell.stopBackgroundLoads();
        shutdown_trace.begin("persistence_finalize");
        SessionAppRuntime.deinitPersistenceForProcessExit(self, main_agent);
        main_agent.question_prompt.deinit(self.alloc);

        shutdown_trace.begin("credentials_save");
        // An API key save and the sign-out revocations in flight get until
        // the handover.
        self.auth.waitForExit(self.alloc, handover_ms);
        shutdown_trace.begin("hook_job_join");
        self.hook_gate.deinit();
        if (comptime !host_target.is_wasm) {
            // The check above holds the hook runtime, so the runtime ends after it. Its deinit ends the SessionEnd
            // hooks of the sessions still open, within the exit's deadline, and stops the hook processes still
            // running, such as a SessionEnd hook from /new (R3.9).
            if (self.user_hooks) |*rt| rt.deinit();
            self.user_hooks = null;
        }
        self.hook_job.deinit();
        // The `/trace` job that its cancel above did not end gets until the
        // handover, then is left: its git and `ps` stop with every other
        // child below, and the close latch holds its write.
        shutdown_trace.begin("trace_job_wait");
        self.trace_job.leaveForExit(handover_ms);
        // No turn runs now, so nothing reads the named theme: the resume line
        // the exit prints next takes vouy's own dim style.
        RenderAppRuntime.releaseAppliedThemes(self);
        // The MCP host signals its servers and waits for none
        // (`tests/tla/mcp_host/HostLifecycle.tla` Quit). The save and stop
        // below gives them a moment to end on their own, then kills any that
        // is left (`closer.stopEveryChild`).
        shutdown_trace.begin("mcp_servers_signal");
        self.mcp.deinitForProcessExit();
        // The `/mods` jobs' commands and every other child stop here by how
        // each stops (`process_group.stopEvery`).
        shutdown_trace.begin("save_and_stop");
        _ = closer.finishExit();
        if (was_interactive) app_lifecycle.writeLastShutdownReport(self.alloc, &shutdown_trace);
        return .{ .handoff = resume_handoff, .failure = shutdown_failure, .unsent_prompts = unsent_prompts };
    }

    pub fn formatResumeHandoff(buffer: []u8, session_id: []const u8) ![]const u8 {
        return ui_render.formatResumeHandoff(buffer, session_id);
    }

    /// Full teardown for hosts that keep running after the shell ends, such as
    /// the cooperative host. Native interactive exit uses
    /// `shutdownForProcessExit`.
    pub fn deinit(self: *App) void {
        // Shutdown is main's own; its subagents stop in stopChildren and
        // shutdownChildren. Main is named here, not found as the agent on
        // screen, so quitting from a subagent's screen stops main.
        const main_agent = &self.main_agent;
        var shutdown_trace = app_lifecycle.ShutdownStageTrace.init();
        // First, so a /trace job whose git ends during the stages below writes no file; `trace_job_join` awaits it.
        self.trace_job.cancel();
        // First too, so an MCP reload changes no host from here on; the MCP stop awaits it.
        self.mcp.cancelReload();
        // Only real interactive sessions earn a shutdown report; failed
        // startups (no TTY, too small) reach deinit through errdefer and must
        // not write to the profile directory.
        const was_interactive = self.holdsTerminal();
        shutdown_trace.begin("stream_stop");
        self.auth.stopProviderPreparation();
        // Client.deinit releases the herdr pane (clear agent + label) when enabled.
        self.herdr.deinit();
        self.stopStream(main_agent);

        shutdown_trace.begin("background_stops");
        main_agent.worker.requestShutdown();
        SessionAppRuntime.requestPersistenceShutdown(main_agent);
        // Its commands' requests stop waiting for this thread first, so the stop below never waits on them.
        main_agent.mcp_call.end();
        main_agent.managed_executions.shutdown();
        self.terminal_client.closeOwnedTerminals();
        self.upgrader.stop();
        self.rex_rule.deinit();
        self.rex_rename.deinit();
        self.file_index.requestStop();
        WorkspaceAppRuntime.requestStop(self);

        if (self.holdsTerminal()) shutdown_trace.begin("terminal_release");
        self.releaseTerminal();
        shutdown_trace.begin("children_stop");
        // Main's worker can be waiting on a subagent call.
        AgentsAppRuntime.stopChildren(self, .cooperative);
        shutdown_trace.begin("worker_join");
        if (main_agent.worker_thread) |thread| thread.join();
        shutdown_trace.begin("cache_warmer_close");
        // No agent turn can arm the warmer now, and its pings must stop
        // before the providers they use are released below. Each other
        // agent's session closed its own warmer with it.
        main_agent.session.closeCacheWarmer();
        shutdown_trace.begin("finished_prompts_settle");
        WorkerAppRuntime.settleFinishedPromptsForShutdown(self, main_agent) catch |err| {
            SessionAppRuntime.recordShutdownFailure(main_agent, err);
        };
        shutdown_trace.begin("background_runtimes_end");
        self.terminal_client.deinit();
        main_agent.managed_executions.deinit();
        main_agent.monitors.deinit();
        self.clipboard_read.deinit(self.alloc);
        ControlAppRuntime.deinit(self);
        self.model_cache.deinit();
        self.monitor_menu.deinit(self.alloc);
        self.usage_dashboard.deinit();
        self.credits_lookup.deinit();
        self.token_pass_check.deinit();
        _ = InputSubmitRuntime.discardSubmissions(self, main_agent, "shutdown");
        // Before the children close, as process exit does: a child its slot thread keeps is closed but never
        // freed, and its prompts and their image snapshots go here (R3.9).
        _ = AgentsAppRuntime.discardChildSubmissions(self);
        InputSubmitRuntime.discardLaunchPrompt(self, "shutdown");
        shutdown_trace.begin("children_close");
        // Children close first: they borrow main's session store.
        AgentsAppRuntime.shutdownChildren(self);
        shutdown_trace.begin("session_close");
        SessionAppRuntime.finalizePersistence(self, main_agent);
        main_agent.worker.deinit(std.heap.c_allocator);
        self.web_fetch_runtime.deinit(self.alloc);
        self.web_search_runtime.deinit();
        self.prompt_history.deinit(self.alloc);
        self.clearPendingImages(main_agent);
        main_agent.pending_images.deinit(self.alloc);
        self.input_runtime.deinit(self.alloc);
        self.terminal_input_runtime.deinit(self.alloc);
        shutdown_trace.begin("transcript_loads_stop");
        self.shell.deinit(self.alloc);
        AgentsAppRuntime.deinitChildren(self);
        // Every agent and worker that could place a command has ended, so the policy can go.
        if (self.sandbox_policy) |loaded| loaded.destroy();
        self.sandbox_policy = null;
        self.instances.deinit(self.alloc);
        self.pacer.deinit(self.alloc);
        main_agent.session_title.deinit(self.alloc);
        shutdown_trace.begin("persistence_finalize");
        SessionAppRuntime.deinitPersistence(self, main_agent);
        self.provider_selection.deinit();
        if (self.requested_resume) |*target| {
            target.deinit(self.alloc);
            self.requested_resume = null;
        }
        if (self.session_folder_relaunch) |*relaunch| relaunch.deinit(self.alloc);
        self.session_folder_relaunch = null;
        cli_surface.freeArgs(self.alloc, self.launch_args);
        self.launch_args = &.{};
        main_agent.session.deinit(self.alloc);
        self.permission_engine.deinit(self.alloc);
        app_permission_runtime.Runtime(App).deinitSessionGrants(self, main_agent);
        main_agent.approval_prompt.deinit(self.alloc);
        main_agent.question_prompt.deinit(self.alloc);

        main_agent.change_tracker.deinit(std.heap.c_allocator);
        for (main_agent.diff_entries.items) |*entry| entry.deinit(std.heap.c_allocator);
        main_agent.diff_entries.deinit(std.heap.c_allocator);
        shutdown_trace.begin("hook_job_join");
        self.hook_job.deinit();
        shutdown_trace.begin("trace_job_join");
        self.trace_job.deinit();
        shutdown_trace.begin("folder_trust_stop");
        self.folder_trust.deinit();
        shutdown_trace.begin("mcp_children_terminate");
        self.mcp.deinit();
        if (comptime !build_options.libvouy) {
            // It waits up to 2 s for the `/mods` jobs that run on their own threads, such as a git fetch, to
            // stop. Mod MCP servers stop in the MCP step above.
            shutdown_trace.begin("mods_stop");
            self.mods.deinit();
            self.theme_source.deinit(self.alloc);
        }
        RenderAppRuntime.releaseAppliedThemes(self);
        self.launch_completion.deinit();
        self.theme_catalog.deinit(self.alloc);
        self.skills.deinit(std.heap.c_allocator);
        main_agent.context_snapshot.deinit(self.alloc);
        self.main_agent.profile.deinit();
        shutdown_trace.begin("file_index_join");
        self.file_index.deinit(std.heap.c_allocator);
        shutdown_trace.begin("hook_runtimes_stop");
        self.lifecycle_runtime.deinit();
        if (comptime !host_target.is_wasm) {
            // The check holds the hook runtime, so it ends first (cancel, then join).
            self.hook_gate.deinit();
            if (self.user_hooks) |*rt| rt.deinit();
        }

        shutdown_trace.begin("credentials_save");
        self.auth.deinit(self.alloc);
        // It joins the directory completion thread.
        shutdown_trace.begin("workspace_stop");
        WorkspaceAppRuntime.deinit(self);
        self.workspace_identity.deinit(self.alloc);
        if (self.workspace_root.len > 0) self.alloc.free(self.workspace_root);
        if (was_interactive) app_lifecycle.writeLastShutdownReport(self.alloc, &shutdown_trace);
    }

    /// Ends vouy as a closed window while any agent's turn runs: main's,
    /// another instance's, or a subagent's (`app_lifecycle.closeOnHangup`);
    /// returns when no turn is running. A closed window writes no trace: the
    /// `/trace` job stops before its write, and the shutdown awaits it. An
    /// MCP reload stops too and changes no host.
    pub fn closeOnHangup(self: *App) void {
        self.trace_job.cancel();
        self.mcp.cancelReload();
        app_lifecycle.closeOnHangup(AgentsAppRuntime.anyTurnProcessing(self));
    }

    /// Whether vouy still holds the terminal: its raw mode or its signal handlers, which a release gives back.
    fn holdsTerminal(self: *const App) bool {
        return self.terminal.raw_enabled or self.terminal.signal_handler_installed;
    }

    pub fn releaseTerminal(self: *App) void {
        if (!self.holdsTerminal()) return;
        app_lifecycle.shutdownInteractiveShell(
            &self.terminal,
            &self.shell,
            &self.metrics,
            self.terminalTitle(),
        );
    }

    /// The resume line a cut of the exit writes, formatted into `buffer`:
    /// the saved session of the instance that holds the resume request, as
    /// its own close would name it, in vouy's own theme, as the exit prints it
    /// once it released a named one (`releaseAppliedThemes`). Null when that
    /// close would name none.
    fn exitResumeLine(self: *App, buffer: []u8) ?[]const u8 {
        const holder = AgentsAppRuntime.resumeIntentHolder(self) orelse return null;
        const id = SessionAppRuntime.exitResumeSessionId(holder) orelse return null;
        return ui_render.formatOwnResumeHandoff(buffer, id) catch null;
    }

    /// A wait of the exit ran out at its handover: the closer cuts the exit
    /// now, as at its deadline, and ends vouy (`closer.cutExit`).
    fn cutProcessExit(self: *App, shutdown_trace: *app_lifecycle.ShutdownStageTrace) app_session_runtime.ShutdownOutcome {
        _ = self;
        shutdown_trace.begin("exit_cut");
        closer.cutExit();
        return .{};
    }

    /// Process exit's first step: hands the terminal back, and names the step in the trace before it can wait.
    /// A terminal an error path already gave back leaves nothing to wait for, so no second begin is written.
    fn releaseTerminalTraced(self: *App, shutdown_trace: *app_lifecycle.ShutdownStageTrace) void {
        if (self.holdsTerminal()) shutdown_trace.begin("terminal_release");
        self.releaseTerminalForProcessExit();
    }

    pub fn releaseTerminalForProcessExit(self: *App) void {
        if (!self.holdsTerminal()) return;
        app_lifecycle.shutdownInteractiveShellForProcessExit(
            &self.terminal,
            &self.shell,
            &self.metrics,
            self.terminalTitle(),
        );
    }

    pub fn flushBeforeBlockingExternalWork(self: *App) !void {
        try self.flushRequestedFrame();
    }

    pub fn suspendToJobControl(self: *App) !void {
        try self.flushBeforeBlockingExternalWork();
        // Suspending clears vouy's terminal title and status records; report
        // them again on resume.
        self.terminalTitle().clear();
        defer SessionAppRuntime.syncTerminalTitle(self, agents.screenAgentOf(self));
        defer self.terminal_progress.invalidate();
        defer self.program_status.invalidate();
        defer AgentsAppRuntime.invalidateSubagentStatus(self);
        try SessionAppRuntime.suspendToJobControl(self, footer_rows);
        // The suspend restore turned theme notifications off, and the theme
        // may have changed while vouy was stopped.
        self.terminal_input_runtime.terminal_theme_monitor.requestRearm();
    }

    pub fn ensurePromptCredential(self: *App, agent: *agents.Agent) !bool {
        return AuthAppRuntime.admitPromptCredential(self, agent);
    }

    pub fn admitQueuedPromptCredential(self: *App, agent: *agents.Agent) !bool {
        return AuthAppRuntime.admitQueuedPromptCredential(self, agent);
    }

    pub fn adoptRenewedCredential(self: *App, renewed: *const credentials.Credential) !void {
        try AuthAppRuntime.adoptRenewedCredential(self, renewed);
    }

    pub fn restoreSessionCredential(self: *App, previous_provider: model_provider.ProviderId) !void {
        try AuthAppRuntime.restoreSessionCredential(self, previous_provider);
    }

    pub fn startPromptCredentialPrewarm(self: *App) void {
        if (comptime !host_target.is_wasm) {
            AuthAppRuntime.startPromptCredentialPrewarm(self);
        }
    }

    pub fn collectPendingPromptCredential(
        self: *App,
        agent: *agents.Agent,
    ) !app_auth_runtime.PendingPromptCredentialReadiness {
        return AuthAppRuntime.collectPendingPromptCredential(self, agent);
    }

    pub fn waitingPromptCredentialHolds(self: *App, agent: *agents.Agent, view: input_submit_runtime.PromptView) bool {
        return AuthAppRuntime.waitingPromptCredentialHolds(self, agent, view);
    }

    pub fn retryPendingPromptCredential(
        self: *App,
        agent: *agents.Agent,
    ) !app_auth_runtime.PendingPromptCredentialReadiness {
        return AuthAppRuntime.retryPendingPromptCredential(self, agent);
    }

    pub fn runProviderCommand(self: *App, agent: *agents.Agent) !void {
        try AuthAppRuntime.runProviderCommand(self, agent);
    }

    pub fn requestPromptRetryAfterAuth(_: *App, agent: *agents.Agent) void {
        InputSubmitRuntime.requestPromptRetryAfterAuth(agent);
    }

    pub fn cancelPromptRetryAfterAuth(self: *App, agent: *agents.Agent) void {
        InputSubmitRuntime.cancelPromptRetryAfterAuth(self, agent);
    }

    pub fn resumePromptAfterAuth(self: *App, agent: *agents.Agent) !void {
        try InputSubmitRuntime.resumePromptAfterAuth(self, agent, max_prompt_history);
    }

    pub fn beginRecoverySignIn(self: *App, agent: *agents.Agent) !void {
        try AuthAppRuntime.beginRecoverySignIn(self, agent);
    }

    pub fn closeRecoverySignInForStoredLogin(self: *App, source: credentials.Source) !void {
        try AuthAppRuntime.closeRecoverySignInForStoredLogin(self, source);
    }

    pub fn runLoginCommand(self: *App, agent: *agents.Agent) !void {
        try AuthAppRuntime.runLoginCommand(self, agent);
    }

    pub fn runLogoutCommand(self: *App, agent: *agents.Agent, target: []const u8) !void {
        try AuthAppRuntime.runLogoutCommand(self, agent, target);
    }

    pub fn applyAuthPickerChoice(self: *App, agent: *agents.Agent, choice: auth_runtime.Choice) !void {
        try AuthAppRuntime.applyPickerChoice(self, agent, choice);
    }

    pub fn selectCredentialSource(self: *App, source: credentials.Source) !bool {
        return AuthAppRuntime.selectCredentialSource(self, source);
    }

    pub fn run(self: *App) !void {
        const callbacks = RenderAppRuntime.eventLoopCallbacks(self);
        // A command's `vouy mcp call` asks the loop to build its context, so it
        // wakes the loop instead of waiting for its idle poll.
        agents.setMcpCallWake(shell_runtime.wakeLoop);
        // An MCP config reload that ends off the loop wakes it the same way.
        self.mcp.wakeLoopOnReload(shell_runtime.wakeLoop);
        while (true) {
            const exit_cause = try event_loop.run(
                self.terminal,
                &self.should_exit,
                loop_timeout.active_ms,
                callbacks,
            );
            switch (exit_cause) {
                .requested_exit => return,
                .input_closed => return error.TerminalInputClosed,
            }
        }
    }

    pub fn loopOwedOutputHandle(ctx: *anyopaque) ?std.posix.fd_t {
        const self: *App = @ptrCast(@alignCast(ctx));
        return self.shell.owedOutputHandle();
    }

    pub fn loopPollTimeoutMs(ctx: *anyopaque, default_timeout_ms: i32) i32 {
        const self: *App = @ptrCast(@alignCast(ctx));
        if (comptime !host_target.is_wasm) {
            return loop_timeout.timeoutMs(self.loopTimeoutFacts());
        }
        return if (self.pacer.hasPending()) default_timeout_ms else loop_timeout.idle_wasm_ms;
    }

    fn loopTimeoutFacts(self: *App) loop_timeout.Facts {
        return .{
            .next_iteration_due = self.takeDrainContinuationDue() or
                self.screenAgent().session_persistence.session_picker_open.replayDue(),
            .first_frame_pending = self.shell.render_requests.hasReason(.first_frame),
            .auth_refresh_active = self.auth.sourceInventoryRefreshActive(),
            .skills_refresh_active = self.skills.refreshActive(),
            .transcript_page_work_active = self.fullTranscriptFocusedWorkActive(),
            .file_listing_hold_pending = InputAppRuntime.fileListingHoldPending(self, app_permission_runtime.monotonicMillis()),
            .pending_input_restore_active = self.pendingInputRestoreActive(),
            .render_pending = self.shell.render_requests.hasPending(),
            .animation_visible = self.shell.render_requests.animation_visible,
            .pacer_pending = self.pacer.hasPending(),
            .agent_active = self.anyAgentLoopActive(),
            .input_pending = self.terminal_input_runtime.hasPendingTerminalInput() or
                self.terminal_input_runtime.native_clear_probe.active() or
                InputAppRuntime.terminalPasteActive(self),
            .gesture_armed = self.anyInputGestureArmed(),
            .resize_pending = resize_interlock.resizePending() or !shell_runtime.resizeLifecycleIdle(&self.shell),
            .open_ui_waiting = self.openUiWaitingForBackground(),
            .wait_row_wake_ms = self.shell.render_requests.waitRowWakeMs(io_mod.milliTimestamp()),
        };
    }

    /// A theme change waits while any agent's picker open replays or
    /// finalizes a transcript, since the worker's finalize reads the theme
    /// (`SessionPickerOpen.holdsTheme`).
    fn sessionPickerOpenHoldsTheme(self: *App) bool {
        if (self.main_agent.session_persistence.session_picker_open.holdsTheme()) return true;
        for (self.child_agents.items) |child| {
            if (child.agent.session_persistence.session_picker_open.holdsTheme()) return true;
        }
        return false;
    }

    fn anyAgentLoopActive(self: *App) bool {
        if (AgentsAppRuntime.firstOpen(self) and agentLoopActive(&self.main_agent)) return true;
        for (self.child_agents.items) |child| {
            if (agentLoopActive(&child.agent)) return true;
        }
        return false;
    }

    fn agentLoopActive(agent: *agents.Agent) bool {
        return agent.stream.active or agent.worker.isProcessing() or agent.worker.hasPendingEvents();
    }

    fn anyInputGestureArmed(self: *const App) bool {
        const gestures = self.input_runtime.gestures;
        return gestures.ctrlCExitArmed() or
            gestures.escapeClearArmed() or
            gestures.escapeInterruptArmed();
    }

    fn openUiWaitingForBackground(self: *App) bool {
        const picker = &self.input_runtime.picker.draft.file_completion;
        const file_listing_in_flight = picker.active and !picker.indexed and picker.directory_request != null;
        // A held `/model <name>` applies as soon as its load ends.
        const model_loading = (self.model_cache.menu.active or self.model_cache.holdsModelQuery()) and self.model_cache.isLoading();
        const mcp_loading = self.mcp.host_menu.active and self.mcp.host_menu_tools == .loading;
        const session_picker = &self.screenAgent().session_persistence.session_picker;
        const session_loading = session_picker.isLoading() or
            (session_picker.active and session_picker.loading_more) or
            self.screenAgent().session_persistence.session_picker_open.working();
        return self.input_runtime.usage_menu.active or
            file_listing_in_flight or
            model_loading or
            mcp_loading or
            session_loading;
    }

    /// Whether any agent's budgeted drain put events back for the loop's next
    /// turn, which then polls without waiting. Takes every agent's flag.
    fn takeDrainContinuationDue(self: *App) bool {
        var due = self.main_agent.worker.takeDrainContinuationDue();
        for (self.child_agents.items) |child| {
            if (child.agent.worker.takeDrainContinuationDue()) due = true;
        }
        return due;
    }

    fn fullTranscriptFocusedWorkActive(self: *App) bool {
        return self.shell.fullTranscriptFocusedWorkActive() or
            (self.shell.fullTranscriptOpenOrOpening() and
                self.screenAgent().session_persistence.transcript_archive_read.busy());
    }

    fn pendingInputRestoreActive(self: *App) bool {
        if (comptime !host_profile.durable_sessions) return false;
        return self.screenAgent().session_persistence.pending_input_restore.needsFastPoll();
    }

    fn processNextCooperativePrompt(self: *App, agent: *agents.Agent) !void {
        if (comptime !host_target.is_wasm) return;
        defer SessionAppRuntime.finishDeferredSessionInputReplay(self, agent);
        try app_process_runtime.Runtime(App).processNextCooperativePrompt(
            self,
            agent,
            app_callbacks.Bindings(App).workerEventHandlers(agent),
            flushRequestedFrame,
        );
        try SessionAppRuntime.settlePendingLiveSessionTransition(self, agent);
    }

    fn flushRequestedFrame(self: *App) !void {
        try RenderAppRuntime.flushRequestedFrame(self, self.screenAgent());
    }

    pub fn handleCommand(self: *App, cmd: []const u8) !void {
        try app_commands.Handlers(App).route(self, cmd);
    }

    pub fn clearPendingImages(self: *App, agent: *agents.Agent) void {
        InputAppRuntime.clearPendingImages(self, agent);
    }

    pub fn releasePendingImages(self: *App, agent: *agents.Agent) void {
        InputAppRuntime.releasePendingImages(self, agent);
    }

    pub fn nextImageId(_: *App, agent: *agents.Agent) usize {
        return image_attachments.allocateImageId(&agent.next_image_id);
    }

    pub fn peekNextImageId(_: *const App, agent: *const agents.Agent) usize {
        return agent.next_image_id;
    }

    pub fn captureImageAttachment(self: *App, agent: *agents.Agent, attachment: *types.ImageAttachment) !void {
        try SessionAppRuntime.captureImageAttachment(self, agent, attachment);
    }

    pub fn enqueuePrompt(self: *App, agent: *agents.Agent, prompt: []const u8) !bool {
        return self.enqueuePromptWithSkillBindings(agent, prompt, &.{});
    }

    pub fn enqueuePromptWithSkillBindings(self: *App, agent: *agents.Agent, prompt: []const u8, skill_tokens: []const registered_entities.SkillTokenSpan) !bool {
        // The user typed it, on this agent's screen.
        return self.enqueueAuthoredPrompt(agent, prompt, skill_tokens, .user);
    }

    /// Queues the message a subagent's parent sent to start its run. The
    /// parent wrote it, so the turn trusts only the user's words the run
    /// carries from the parent, never this text (R4.4).
    pub fn enqueueParentMessage(self: *App, agent: *agents.Agent, message: []const u8) !bool {
        return self.enqueueAuthoredPrompt(agent, message, &.{}, .parent);
    }

    fn enqueueAuthoredPrompt(
        self: *App,
        agent: *agents.Agent,
        prompt: []const u8,
        skill_tokens: []const registered_entities.SkillTokenSpan,
        author: types.MessageAuthor,
    ) !bool {
        try AgentAppRuntime.refreshProjectContext(self, agent);
        self.noteModelCatalogActivity();
        agent.session.setConversationLanguageFromUserMessage(prompt);

        if (debug_trace.isScopeEnabled("prompt")) {
            debug_trace.logf(
                "prompt",
                "enqueue bytes={d} stream_active={s} queued_before={d} preview=\"{s}\"",
                .{
                    prompt.len,
                    if (agent.stream.active) "true" else "false",
                    agent.worker.queuedPromptCount(),
                    debug_trace.preview(prompt, 120),
                },
            );
        }
        if (!try self.snapshotAndAdmitInteractivePromptWithSkillBindings(
            agent,
            prompt,
            skill_tokens,
            author,
        )) return false;
        WorkerAppRuntime.syncState(
            self,
            agent,
            app_callbacks.Bindings(App).worker_tool_lifecycle_presenter(agent),
        );
        return true;
    }

    /// A prompt the user submitted, or a `/compact`, is activity, so a stale,
    /// failed, or reset model catalog refetches in the background. Only these
    /// submission paths call it: a recovery continuation can queue during
    /// startup, before the App reaches the address a fetch thread may hold.
    /// Cooperative hosts fetch inline and skip it.
    fn noteModelCatalogActivity(self: *App) void {
        if (comptime !host_profile.cooperative_agent) self.startModelCacheWarmup();
    }

    pub fn adoptPendingUserPrompt(
        self: *App,
        agent: *agents.Agent,
        draft: *const input_submit_runtime.PendingPromptDraft,
    ) !void {
        try self.writeUserPromptCardWithSkillBindings(
            agent,
            .{ .text = draft.prompt, .images = draft.images },
            &.{},
            draft.skill_display_spans,
        );
    }

    pub fn finalizePendingSubmission(
        self: *App,
        agent: *agents.Agent,
        draft: *const input_submit_runtime.PendingPromptDraft,
    ) !void {
        try AgentAppRuntime.refreshProjectContext(self, agent);
        self.noteModelCatalogActivity();
        agent.session.setConversationLanguageFromUserMessage(draft.prompt);

        const skill_tokens = try promptCardSkillTokensFromDisplaySpans(
            self.alloc,
            draft.skill_display_spans,
        );
        defer if (skill_tokens.len > 0) self.alloc.free(skill_tokens);
        if (!try self.snapshotAndQueuePrompt(
            agent,
            draft.prompt,
            skill_tokens,
            null,
            draft.images,
            draft.turn_id,
            draft.input_id,
            true,
        )) return error.PendingPromptQueueRejected;
        WorkerAppRuntime.syncState(
            self,
            agent,
            app_callbacks.Bindings(App).worker_tool_lifecycle_presenter(agent),
        );
    }

    /// Admits a prompt that waited behind the pending one, in the same tick that queued that one, so the
    /// project context and model catalog it refreshed hold for this one too. Like a prompt typed during a turn,
    /// a plain one joins the pending prompt's turn, and one with images or a skill runs as its own turn after it.
    pub fn admitHeldPrompt(
        self: *App,
        agent: *agents.Agent,
        draft: *const input_submit_runtime.PendingPromptDraft,
    ) !void {
        agent.session.setConversationLanguageFromUserMessage(draft.prompt);

        const skill_tokens = try promptCardSkillTokensFromDisplaySpans(
            self.alloc,
            draft.skill_display_spans,
        );
        defer if (skill_tokens.len > 0) self.alloc.free(skill_tokens);
        var queued = try self.snapshotPrompt(
            agent,
            draft.prompt,
            .user,
            skill_tokens,
            null,
            draft.images,
            draft.turn_id,
            false,
        );
        // The record the submit gate wrote goes on with the prompt.
        queued.input_id = draft.input_id;
        errdefer releaseUnadmittedPrompt(agent, queued);
        try agent.worker.admitInteractivePrompt(std.heap.c_allocator, queued);
        WorkerAppRuntime.syncState(
            self,
            agent,
            app_callbacks.Bindings(App).worker_tool_lifecycle_presenter(agent),
        );
    }

    pub fn notePendingFrameCommitted(self: *App, agent: *agents.Agent) void {
        InputSubmitRuntime.noteCommittedFrame(self, agent);
    }

    pub fn acceptPresentedPrompt(self: *App, agent: *agents.Agent, turn_id: u64) !void {
        try InputSubmitRuntime.acceptPresentedPrompt(self, agent, turn_id);
    }

    pub fn cancelPendingSubmission(self: *App, agent: *agents.Agent) bool {
        return InputSubmitRuntime.cancelPendingSubmission(self, agent);
    }

    pub fn clearPendingSubmission(self: *App, agent: *agents.Agent, reason: []const u8) void {
        InputSubmitRuntime.clearPendingSubmission(self, agent, reason);
    }

    pub fn clearPendingSubmissionForSessionTransition(self: *App, agent: *agents.Agent) usize {
        return InputSubmitRuntime.clearPendingSubmissionForSessionTransition(self, agent);
    }

    pub fn writeUserPromptCard(self: *App, agent: *agents.Agent, user: types.UserTurn) !void {
        try self.writeUserPromptCardWithSpacing(user, agent.session.historyLen() > 0);
    }

    pub fn writeUserPromptCardWithSkillBindings(
        self: *App,
        agent: *agents.Agent,
        user: types.UserTurn,
        skill_bindings: []const worker_runtime.SkillBinding,
        skill_display_spans: []const worker_runtime.SkillDisplaySpan,
    ) !void {
        _ = skill_bindings;
        const skill_tokens = try promptCardSkillTokensFromDisplaySpans(self.alloc, skill_display_spans);
        defer if (skill_tokens.len > 0) self.alloc.free(skill_tokens);
        try self.writeUserPromptCardWithSpacingAndSkillTokens(user, agent.session.historyLen() > 0, skill_tokens);
    }

    pub fn writeUserPromptCardWithSpacing(self: *App, user: types.UserTurn, has_prior_turns: bool) !void {
        try self.writeUserPromptCardWithSpacingAndSkillTokens(user, has_prior_turns, &.{});
    }

    fn writeUserPromptCardWithSpacingAndSkillTokens(
        self: *App,
        user: types.UserTurn,
        has_prior_turns: bool,
        skill_tokens: []const registered_entities.SkillTokenSpan,
    ) !void {
        // A turn a subagent's report or message started is not the user's
        // words, so it shows as a finished subagent call, as the parent's
        // own calls do.
        if (try subagent_reports.row(self.alloc, user)) |shown| {
            defer shown.deinit(self.alloc);
            const entry_id = try self.writeCompletedToolStatusReturningEntryId(shown.outcome, shown.status, true);
            try self.shell.attachSubagentReportDetail(self.alloc, entry_id, subagent_reports.Row.call, shown.result(io_mod.milliTimestamp()));
            return;
        }
        _ = try self.shell.writeUserPromptCard(
            self.alloc,
            &self.metrics,
            user,
            has_prior_turns,
            skill_tokens,
        );
    }

    pub fn stopStream(self: *App, agent: *agents.Agent) void {
        agent.stream = .{};
        self.shell.resetCommandOutputDisplay(self.alloc, "stream stopped");
        self.shell.render_requests.request(.footer);
    }

    pub fn clearSession(self: *App, agent: *agents.Agent) !void {
        try SessionAppRuntime.clearSession(self, agent);
    }

    pub fn newSession(self: *App, agent: *agents.Agent) !void {
        try SessionAppRuntime.newSession(self, agent);
    }

    pub fn resetSession(self: *App, agent: *agents.Agent) !void {
        try SessionAppRuntime.resetSession(self, agent);
    }

    pub fn prepareLiveSessionResume(self: *App, agent: *agents.Agent) !void {
        try SessionAppRuntime.prepareLiveSessionResume(self, agent);
    }

    pub fn finishLiveSessionResume(self: *App) !void {
        try SessionAppRuntime.finishLiveSessionResume(self);
    }

    pub fn startResumedSessionWarmup(self: *App) void {
        SessionAppRuntime.startResumedSessionWarmup(self);
    }

    /// Sends the request a resumed session left unfinished, once the worker
    /// runs.
    pub fn startPendingResume(self: *App, agent: *agents.Agent) void {
        SessionAppRuntime.startPendingResume(self, agent);
    }

    /// Answers the question a stopped turn left open with an answer waiting
    /// in the control dir, before the turn goes on.
    pub fn takeResumedAskAnswer(self: *App, agent: *agents.Agent, execution: *types.ExecutionMemory) ?app_control_runtime.ResumedAnswer {
        if (comptime host_target.is_wasm) return null;
        return ControlAppRuntime.takeResumedAnswer(self, agent, execution);
    }

    pub fn settleResumedAskAnswer(self: *App, answer: app_control_runtime.ResumedAnswer, applied: bool) void {
        if (comptime host_target.is_wasm) return;
        ControlAppRuntime.settleResumedAnswer(self, answer, applied);
    }

    /// Queues the turn that continues one a previous vouy process stopped: one
    /// that yielded between steps for an upgrade's restart, or one a crash or
    /// a close stopped. It goes on from `checkpoint` as the same turn; the
    /// model reads the resume notice in the checkpoint's steering, if the stop
    /// left one, and no `<session_resumed>` note. The transcript shows the
    /// resume line instead of a user card. `resumed` lets the recovery module
    /// decide how the first request goes (`tests/tla/recovery/Resume.tla`).
    pub fn queueContinuedTurn(
        self: *App,
        agent: *agents.Agent,
        checkpoint: *const session_codec.RecoveryCheckpoint,
        resumed: types.RecoveryResume,
        kind: continuation.Stop,
    ) !void {
        // The same project instructions the turn sent before the restart, so
        // the prompt before each signed thinking block is unchanged. This runs
        // in a fresh process, whose context snapshot is still empty.
        try AgentAppRuntime.refreshProjectContext(self, agent);
        // The turn keeps who opened it. One a subagent's report opened stays
        // the subagent's, so its text never stands as the user's request in
        // auto mode's review (R4.4).
        var queued = try self.snapshotPrompt(agent, checkpoint.user.text, checkpoint.user.author, &.{}, checkpoint, null, 0, false);
        errdefer releaseUnadmittedPrompt(agent, queued);
        queued.resumed.request = resumed;
        queued.resumed.stop = kind;
        try agent.worker.enqueuePrompt(std.heap.c_allocator, queued);
        WorkerAppRuntime.syncState(
            self,
            agent,
            app_callbacks.Bindings(App).worker_tool_lifecycle_presenter(agent),
        );
    }

    pub fn resumeSelectedSession(self: *App, agent: *agents.Agent) !bool {
        return SessionAppRuntime.resumeSelectedSession(self, agent);
    }

    /// As the picker's open installs its session: whether this is the
    /// startup picker, which resumes a whole host, where an in-app
    /// `/resume` brings back only the session chosen. Asked once. A
    /// conversation that saves no session also has none, so only one
    /// before any conversation began is the startup picker's.
    pub fn takeStartupPickerGroupRestore(self: *App, agent: *agents.Agent) bool {
        const startup_pick = self.instances.restore_on_pick and agent == &self.main_agent and
            SessionAppRuntime.activeSessionId(agent) == null and agent.session_persistence.conversation == 0;
        if (agent == &self.main_agent) self.instances.restore_on_pick = false;
        return startup_pick;
    }

    pub fn restoreStartupPickerGroup(self: *App) void {
        InstancesAppRuntime.restoreGroup(self);
    }

    pub fn submitForkMenu(self: *App, agent: *agents.Agent, bring: ?bool) !?[]u8 {
        return SessionAppRuntime.submitForkMenu(self, agent, bring);
    }

    pub fn loadMoreSessionPicker(self: *App, agent: *agents.Agent) !bool {
        return SessionAppRuntime.loadMoreSessionPicker(self, agent);
    }

    pub fn beginResumeProjection(self: *App, agent: *agents.Agent) !ResumeProjection {
        return ResumeProjection.init(
            self.alloc,
            &self.shell,
            io_mod.milliTimestamp(),
            agent.next_diff_id,
        );
    }

    pub fn installResumeProjection(
        self: *App,
        agent: *agents.Agent,
        projection: *ResumeProjection,
        holds_previous_cycle: bool,
    ) !void {
        return self.installResumeProjectionInto(agent, projection, &self.shell, holds_previous_cycle);
    }

    /// `installResumeProjection` into `target`: the agent in context takes
    /// the projection's diffs, and `target` its transcript.
    /// `holds_previous_cycle` when the replayed turns are the cycle before
    /// the newest compaction.
    pub fn installResumeProjectionInto(
        self: *App,
        agent: *agents.Agent,
        projection: *ResumeProjection,
        target: *TranscriptRuntime,
        holds_previous_cycle: bool,
    ) !void {
        const c_alloc = std.heap.c_allocator;
        try agent.diff_entries.ensureUnusedCapacity(
            c_alloc,
            projection.pending_diffs.items.len,
        );
        for (projection.pending_diffs.items) |entry| {
            agent.diff_entries.appendAssumeCapacity(entry);
        }
        projection.pending_diffs.clearRetainingCapacity();
        agent.next_diff_id = projection.next_diff_id;
        projection.install(target);
        try target.transcriptWindowResumed(self.alloc, holds_previous_cycle);
    }

    pub fn historicalToolActivityKind(
        self: *App,
        agent: *agents.Agent,
        call: types.ToolCall,
    ) types.ToolActivityKind {
        return tool_dispatch.toolActivityKindForCall(self.toolRegistry(agent), call);
    }

    pub fn commitStartupResumeReplayAnchor(self: *App) !void {
        try self.flushRequestedFrame();
    }

    pub fn flushDirectTerminalShutdownOutcome(self: *App) !void {
        try RenderAppRuntime.flushRequestedFrame(@as(*Self, self), self.screenAgent());
    }

    fn snapshotAndAdmitInteractivePromptWithSkillBindings(
        self: *App,
        agent: *agents.Agent,
        prompt: []const u8,
        skill_tokens: []const registered_entities.SkillTokenSpan,
        author: types.MessageAuthor,
    ) !bool {
        const queued = try self.snapshotPrompt(
            agent,
            prompt,
            author,
            skill_tokens,
            null,
            null,
            0,
            false,
        );
        errdefer releaseUnadmittedPrompt(agent, queued);
        try agent.worker.admitInteractivePrompt(std.heap.c_allocator, queued);
        return true;
    }

    fn snapshotAndQueuePrompt(
        self: *App,
        agent: *agents.Agent,
        prompt: []const u8,
        skill_tokens: []const registered_entities.SkillTokenSpan,
        recovery_checkpoint: ?*const session_codec.RecoveryCheckpoint,
        prompt_images: ?[]const types.ImageAttachment,
        turn_id: u64,
        /// The record the submit gate wrote when the prompt left the composer, which goes on with it.
        input_id: ?u64,
        user_prompt_already_presented: bool,
    ) !bool {
        // The user submitted it: `finalizePendingSubmission` is its only caller.
        var queued = try self.snapshotPrompt(
            agent,
            prompt,
            .user,
            skill_tokens,
            recovery_checkpoint,
            prompt_images,
            turn_id,
            user_prompt_already_presented,
        );
        queued.input_id = input_id;
        errdefer releaseUnadmittedPrompt(agent, queued);
        try agent.worker.enqueuePrompt(std.heap.c_allocator, queued);
        return true;
    }

    /// Frees a prompt the worker refused, giving back the stale shell handles
    /// note it took so the next prompt carries it.
    fn releaseUnadmittedPrompt(agent: *agents.Agent, queued: worker_runtime.QueuedPrompt) void {
        if (queued.stale_shell_handles) agent.session.returnStaleShellHandles(queued.turn_id);
        worker_runtime.freeQueuedPrompt(std.heap.c_allocator, queued);
    }

    // Caller owns the returned prompt until worker admission succeeds.
    fn snapshotPrompt(
        self: *App,
        agent: *agents.Agent,
        prompt: []const u8,
        /// Who wrote `prompt`. The turn's trusted context reads it when the
        /// turn starts (`auto_classifier_context.forTurn`).
        author: types.MessageAuthor,
        skill_tokens: []const registered_entities.SkillTokenSpan,
        recovery_checkpoint: ?*const session_codec.RecoveryCheckpoint,
        prompt_images: ?[]const types.ImageAttachment,
        turn_id: u64,
        user_prompt_already_presented: bool,
    ) !worker_runtime.QueuedPrompt {
        // A subagent's turn runs under its run's admission: its model,
        // provider, permissions, and credential, never main's. One that runs
        // on main's credential has its first task titled as main's first
        // prompt is; one with a credential of its own keeps the title its
        // task gives it. An instance's turn uses its own model and provider:
        // the app's selection for the first, a launched one's own session
        // choice.
        const child_run = agent.child_run;
        const titled_like_main = if (child_run) |current| current.credential == null else true;
        if (recovery_checkpoint == null and titled_like_main) {
            SessionAppRuntime.maybeStartSessionTitleGeneration(self, agent, prompt);
        }
        const source_images = if (recovery_checkpoint) |checkpoint|
            checkpoint.user.images
        else if (prompt_images) |images|
            images
        else
            agent.pending_images.items;

        const prompt_copy = try std.heap.c_allocator.dupe(u8, prompt);
        errdefer std.heap.c_allocator.free(prompt_copy);

        const model_copy = try std.heap.c_allocator.dupe(u8, if (child_run) |active_run|
            active_run.admission.model
        else
            provider_runtime.modelOf(self, agent));
        errdefer std.heap.c_allocator.free(model_copy);

        const gateway_credential: auth_runtime.GatewayCredential = if (child_run) |active_run| routed: {
            const credential = active_run.credential orelse break :routed self.auth.queuedPromptCredential() orelse return error.MissingApiKey;
            break :routed .{
                .api_key = credential.token,
                .gateway_team = credential.gatewayTeam(),
                .source = credential.source,
                .team_slug = credential.team_slug,
            };
        } else self.auth.queuedPromptCredential() orelse return error.MissingApiKey;
        const api_key_copy = if (gateway_credential.api_key) |api_key|
            try std.heap.c_allocator.dupe(u8, api_key)
        else
            @constCast(&[_]u8{});
        errdefer secret.zeroAndFree(std.heap.c_allocator, api_key_copy);

        const gateway_team_copy = if (gateway_credential.gateway_team) |team|
            try std.heap.c_allocator.dupe(u8, team)
        else
            null;
        errdefer if (gateway_team_copy) |team| std.heap.c_allocator.free(team);
        const gateway_team_label_copy = if (gateway_credential.team_slug) |slug|
            try std.heap.c_allocator.dupe(u8, slug)
        else
            null;
        errdefer if (gateway_team_label_copy) |label| std.heap.c_allocator.free(label);
        const account_id_value = if (child_run) |active_run|
            if (active_run.credential) |credential| credential.accountId() else self.auth.accountId()
        else
            self.auth.accountId();
        const account_id_copy = if (account_id_value) |account_id|
            try std.heap.c_allocator.dupe(u8, account_id)
        else
            null;
        errdefer if (account_id_copy) |account_id| std.heap.c_allocator.free(account_id);

        const authorized_image_catalog = if (recovery_checkpoint) |checkpoint| blk: {
            const history_catalog = try agent.session.snapshotImageCatalog(std.heap.c_allocator, &.{});
            defer types.freeImageAttachmentSlice(std.heap.c_allocator, history_catalog);
            break :blk try session_runtime.merge_image_catalog_history_turn(
                std.heap.c_allocator,
                history_catalog,
                checkpoint.interruptedTurn(),
            );
        } else try agent.session.snapshotImageCatalog(std.heap.c_allocator, source_images);
        errdefer types.freeImageAttachmentSlice(std.heap.c_allocator, authorized_image_catalog);

        const history_copy = try agent.session.snapshotHistory(std.heap.c_allocator);
        errdefer types.freeHistoryTurnSlice(std.heap.c_allocator, history_copy);

        const images_copy = try types.dupeImageAttachmentSlice(
            std.heap.c_allocator,
            source_images,
        );
        errdefer types.freeImageAttachmentSlice(std.heap.c_allocator, images_copy);

        var recovery_checkpoint_copy = if (recovery_checkpoint) |checkpoint|
            try checkpoint.dupe(std.heap.c_allocator)
        else
            null;
        errdefer if (recovery_checkpoint_copy) |*checkpoint|
            checkpoint.deinit(std.heap.c_allocator);

        const grants_copy = if (child_run) |active_run|
            try types.dupePermissionGrantSlice(std.heap.c_allocator, active_run.admission.grants)
        else
            try app_permission_runtime.Runtime(App).copyGrants(self, agent, std.heap.c_allocator);
        errdefer types.freePermissionGrantSlice(std.heap.c_allocator, grants_copy);

        var context_snapshot_copy = if (self.context_enabled)
            try agent.context_snapshot.dupe(std.heap.c_allocator)
        else
            context_contract.GatheredContextSnapshot{};
        errdefer context_snapshot_copy.deinit(std.heap.c_allocator);

        const skill_bindings = try dupeUniqueSkillBindingsFromTokens(std.heap.c_allocator, skill_tokens);
        errdefer worker_runtime.freeSkillBindings(std.heap.c_allocator, skill_bindings);

        const skill_display_spans = try dupeSkillDisplaySpansFromTokens(std.heap.c_allocator, skill_tokens);
        errdefer worker_runtime.freeSkillDisplaySpans(std.heap.c_allocator, skill_display_spans);

        const work_id_copy: ?[]u8 = if (agent.prompt_work_id) |id| try std.heap.c_allocator.dupe(u8, id) else null;
        errdefer if (work_id_copy) |id| std.heap.c_allocator.free(id);

        // Named here, not when the worker queues it, so the work it opens
        // knows which turn its stop stops (`last_prompt_turn_id`).
        const given_turn_id = if (recovery_checkpoint) |checkpoint| checkpoint.turn_id else turn_id;
        const prompt_turn_id = if (given_turn_id != 0) given_turn_id else debug_trace.nextTurnId();
        agent.last_prompt_turn_id = prompt_turn_id;
        if (agent.prompt_turn_note) |note| note.note_fn(note.context, prompt_turn_id);
        return .{
            .turn_id = prompt_turn_id,
            .work_id = work_id_copy,
            .author = author,
            .prompt = prompt_copy,
            .images = images_copy,
            .authorized_image_catalog = authorized_image_catalog,
            .model = model_copy,
            .provider = if (child_run) |active_run| active_run.admission.provider else provider_runtime.providerOf(self, agent),
            .api_key = api_key_copy,
            .gateway_team = gateway_team_copy,
            .gateway_team_label = gateway_team_label_copy,
            .credential_source = gateway_credential.source,
            .account_id = account_id_copy,
            .permission_mode = if (child_run) |active_run| active_run.admission.permission_mode else app_permission_runtime.Runtime(App).viewOf(self, agent).mode,
            .history = history_copy,
            .unversioned_history_count = agent.session.unversionedHistoryEnd(),
            .grants = grants_copy,
            .skill_bindings = skill_bindings,
            .skill_display_spans = skill_display_spans,
            .context_snapshot = context_snapshot_copy,
            .resumed = .{
                .checkpoint = recovery_checkpoint_copy,
                .source_presented = recovery_checkpoint != null,
            },
            .user_prompt_already_presented = user_prompt_already_presented,
            .stale_shell_handles = agent.session.takeStaleShellHandles(),
        };
    }

    pub fn request_context_compaction(self: *App, agent: *agents.Agent) !void {
        try InputSubmitRuntime.request_context_compaction(self, agent);
    }

    pub fn submitUserPrompt(self: *App, text: []const u8) !void {
        try InputSubmitRuntime.submitUserPrompt(self, text);
    }

    pub fn enqueueContextCompaction(self: *App, agent: *agents.Agent, operation_id: @import("core/output/compaction_activity.zig").OperationId) !bool {
        if (agent.worker.isProcessing() or agent.worker.queuedPromptCount() > 0) return false;
        // The compaction sizes its room by the model's context window, which
        // a provider switch left unloaded until a load starts
        // (`agent_runtime.manualCompactionCapabilities` waits for it).
        self.noteModelCatalogActivity();
        const model = try std.heap.c_allocator.dupe(u8, provider_runtime.modelOf(self, agent));
        errdefer std.heap.c_allocator.free(model);
        const credential = self.auth.gatewayCredential() orelse return error.MissingApiKey;
        const api_key = if (credential.api_key) |value|
            try std.heap.c_allocator.dupe(u8, value)
        else
            @constCast(&[_]u8{});
        errdefer secret.zeroAndFree(std.heap.c_allocator, api_key);
        const gateway_team = if (credential.gateway_team) |team|
            try std.heap.c_allocator.dupe(u8, team)
        else
            null;
        errdefer if (gateway_team) |team| std.heap.c_allocator.free(team);
        const account_id = if (self.auth.accountId()) |id|
            try std.heap.c_allocator.dupe(u8, id)
        else
            null;
        errdefer if (account_id) |id| std.heap.c_allocator.free(id);
        const history = try agent.session.snapshotHistory(std.heap.c_allocator);
        errdefer types.freeHistoryTurnSlice(std.heap.c_allocator, history);

        try agent.worker.enqueueContextCompaction(.{
            .operation_id = operation_id,
            .model = model,
            .provider = provider_runtime.providerOf(self, agent),
            .api_key = api_key,
            .gateway_team = gateway_team,
            .credential_source = credential.source,
            .account_id = account_id,
            .history = history,
            .unversioned_history_count = agent.session.unversionedHistoryEnd(),
        });
        return true;
    }

    pub fn hasContextToCompact(_: *const App, agent: *const agents.Agent) bool {
        return agent.session.hasContextToCompact();
    }

    pub fn loadMcpHost(self: *App, agent: *agents.Agent, load: mcp_host.LoadFn) !void {
        try self.mcp.loadHost(load, self.alloc, io_mod.homeDir(), self.workspace_root, self.toolRegistry(agent), .{ .form = true, .url = true });
    }

    /// Before a `/mcp` command runs: what changed outside this session is
    /// loaded first, so `/mcp login NAME` finds a server `vouy mcp add` added
    /// in a shell.
    pub fn runMcpVerbs(self: *App, rest: []const u8) !void {
        _ = self.refreshMcpHostFromFiles(self.screenAgent());
        try self.mcp.runVerbs(io_mod.homeDir() orelse "", self.workspace_root, rest);
    }

    /// From any thread: a warning for the notice row, such as a question vouy declined.
    pub fn addMcpHostNotice(self: *App, text: []const u8) void {
        self.mcp.addHostWarning(text);
    }

    pub fn takeMcpHostNotices(self: *App) []app_mcp_runtime.State.HostNotice {
        return self.mcp.takeHostNotices();
    }

    pub fn takeStartupTrustNotice(self: *App) Allocator.Error!?[]const u8 {
        return self.mcp.takeStartupTrustNotice(self.alloc, self.workspace_root);
    }

    pub fn runModVerbs(self: *App, rest: []const u8) !void {
        if (comptime build_options.libvouy or !host_profile.mods) return;
        try self.mods.runVerbs(io_mod.homeDir() orelse "", rest);
    }

    pub fn takeModNotices(self: *App) if (build_options.libvouy) []struct { text: []u8, warning: bool } else []app_mods_runtime.ModNotice {
        if (comptime build_options.libvouy or !host_profile.mods) return &.{};
        return self.mods.takeNotices();
    }

    pub fn takeModSkillsRefresh(self: *App) bool {
        if (comptime build_options.libvouy or !host_profile.mods) return false;
        return self.mods.takeSkillsRefresh();
    }

    pub fn takeModMcpReload(self: *App) bool {
        if (comptime build_options.libvouy or !host_profile.mods) return false;
        return self.mods.takeMcpReload();
    }

    pub fn requestMcpHostReload(self: *App) void {
        self.mcp.requestHostReload();
    }

    pub fn openMcpHostMenu(self: *App) void {
        _ = self.refreshMcpHostFromFiles(self.screenAgent());
        self.mcp.openHostMenu();
    }

    /// Whether terminal bytes wait for the event loop to read them.
    pub fn terminalInputWaiting(self: *App) bool {
        return self.terminal.inputWaiting();
    }

    /// The composer's text is the menu's filter.
    pub fn mcpHostMenuKey(self: *App, key: mcp_host.menu.Key) !void {
        const was = self.mcp.host_menu.screen;
        try self.mcp.hostMenuKey(key, self.input_runtime.edit_state.input.items, io_mod.homeDir() orelse "", self.workspace_root);
        try self.mcp.swapHostMenuFilter(was, self.alloc, &self.input_runtime.edit_state);
        self.shell.render_requests.request(.footer);
    }

    pub fn mcpHostStatusesNow(self: *App, alloc: Allocator) Allocator.Error!?[]mcp_host.Status {
        return self.mcp.hostStatusesNow(alloc);
    }

    pub fn mcpHostStatusesForReport(self: *App, alloc: Allocator) Allocator.Error!?app_mcp_runtime.ReportStatuses {
        return self.mcp.hostStatusesForReport(alloc);
    }

    /// How this process's MCP sign-ins ended, for `/trace`.
    pub fn mcpHostSignInEvents(_: *App, alloc: Allocator) Allocator.Error!mcp_host.sign_in_events.Snapshot {
        return mcp_host.sign_in_events.snapshot(alloc);
    }

    pub fn startMcpHostServers(self: *App) void {
        self.mcp.startHostServers();
    }

    /// Rebuilds what `/mcp` completes, the `/mcp` menu, and the status line
    /// when each is due, and paints the footer when any of them changed.
    pub fn refreshMcpHostViews(self: *App) void {
        // The refresh keeps the selection in the lines drawn now.
        input_completion_runtime.CompletionRuntime(App).syncMcpHostMenuWindow(self, self.screenAgent());
        const was = self.mcp.host_menu.screen;
        const changed = self.mcp.refreshViews(self.input_runtime.edit_state.input.items, io_mod.milliTimestamp());
        self.mcp.swapHostMenuFilter(was, self.alloc, &self.input_runtime.edit_state) catch |err|
            debug_trace.logf("mcp", "MCP menu kept the tool filter in the composer err={s}", .{@errorName(err)});
        if (changed) RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
    }

    /// Each pass of the loop, and a waiting prompt's check: takes a reload
    /// that ended off this thread, then starts the one a `/mcp` command
    /// asked for, or the one more that a change during the last reload asked
    /// for. A reload a prompt started changes the host only while no turn of
    /// any agent runs, so each turn keeps the servers it started with.
    pub fn applyMcpHostReload(self: *App, agent: *agents.Agent) void {
        self.mcp.gateReload(self.noTurnGoing());
        if (self.mcp.takeReload()) {
            // Every view built from the host is out of date, so each rebuilds in this pass.
            self.refreshMcpHostViews();
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        _ = self.mcp.refreshHost(self.alloc, io_mod.homeDir(), self.workspace_root, self.toolRegistry(agent), .requested);
        self.mcp.signInAfterAdd();
    }

    /// Whether no agent's turn runs or is queued. A prompt that waits to
    /// start does not count: it closes the reload's gate right before its
    /// turn starts (`holdMcpReloadPastTurn`). Main loop only.
    fn noTurnGoing(self: *App) bool {
        return !AgentsAppRuntime.anyWorkGoing(self);
    }

    /// Before a waiting prompt's turn: takes a reload that ended and starts
    /// the one more a change during it asked for, as each pass does, then
    /// says whether one still loads, which the prompt waits for.
    pub fn collectPendingMcpReload(self: *App) input_submit_runtime.PendingMcpReload {
        self.applyMcpHostReload(self.screenAgent());
        return if (self.mcp.reloadPending()) .pending else .current;
    }

    /// A waiting prompt stops waiting for the MCP reload: the reload changes
    /// the host after its turn. False while the reload is changing it.
    pub fn holdMcpReloadPastTurn(self: *App) bool {
        return self.mcp.holdReloadPastTurn();
    }

    pub fn refreshMcpHostFromFiles(self: *App, agent: *agents.Agent) bool {
        return self.mcp.refreshHost(self.alloc, io_mod.homeDir(), self.workspace_root, self.toolRegistry(agent), .files);
    }

    /// Before `agent`'s prompt: starts a reload of the MCP config when it
    /// changed outside this session, such as through `vouy mcp add` in a shell
    /// or another vouy. Every agent uses the same servers, so a running or
    /// queued turn of any of them keeps the servers it has. The prompt waits
    /// for the reload, with typing live, so its turn has the change; past
    /// the limit it goes with the servers vouy has, and the reload changes
    /// them after its turn (`collectPendingMcpReload`). True when a reload
    /// started.
    pub fn refreshMcpHostForPrompt(self: *App, agent: *agents.Agent) bool {
        if (AgentsAppRuntime.anyWorkGoing(self)) return false;
        return self.mcp.refreshHost(self.alloc, io_mod.homeDir(), self.workspace_root, self.toolRegistry(agent), .prompt);
    }

    pub fn mcpServerNames(self: *App, alloc: Allocator) ![]const []const u8 {
        return self.mcp.serverNames(alloc);
    }

    fn effectiveToolSet(self: *const App, agent: *const agents.Agent) tool_set_contract.ToolSet {
        if (comptime host_profile.tools) {
            return agent.profile_tools orelse builtin_tools.advertisement_set;
        }
        return browser_workspace_tools.selectToolSet(
            false,
            self.workspaceHostInfo() != null,
        );
    }

    pub fn toolRegistry(self: *const App, agent: *const agents.Agent) tool_dispatch.Registry {
        return self.effectiveToolSet(agent).registry;
    }

    pub fn toolAdvertisementSet(self: *const App, agent: *const agents.Agent) tool_set_contract.ToolSet {
        return self.effectiveToolSet(agent);
    }

    /// vouy's tools before any agent profile narrows them: what a profile that
    /// sets tools chooses from.
    pub fn baseToolSet(self: *const App) tool_set_contract.ToolSet {
        if (comptime host_profile.tools) return builtin_tools.advertisement_set;
        return browser_workspace_tools.selectToolSet(false, self.workspaceHostInfo() != null);
    }

    pub fn wireMcp(self: *App, tc: *tool_runtime.Context) void {
        self.mcp.wire(tc);
    }

    pub fn addMcpSlack(self: *App) !void {
        return app_commands.Handlers(App).addSlack(self);
    }

    /// The refresh of `agent`'s selected tool, under the agent's own mode and MCP view.
    pub fn snapshotMcpDefinition(self: *App, agent: *agents.Agent, alloc: Allocator, name: []const u8, known: tool_mcp_runtime.Binding) !tool_mcp_runtime.DefinitionSnapshot {
        return AgentAppRuntime.snapshotMcpDefinition(self, agent, alloc, name, known, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn snapshotMcpToolNames(self: *App, alloc: Allocator) ![][]u8 {
        return self.mcp.snapshotToolNames(alloc);
    }

    pub fn snapshotMcpAccessView(
        self: *App,
        alloc: Allocator,
        owner_id: []const u8,
        parent_id: []const u8,
    ) !?mcp_access_policy.View {
        return self.mcp.snapshotAccessView(alloc, owner_id, parent_id);
    }

    pub fn snapshotModelToolProjection(
        self: *App,
        agent: *agents.Agent,
        alloc: Allocator,
        permission_mode: types.PermissionMode,
    ) !tool_projection.EffectiveToolProjection {
        self.permission_state.authority_mutex.lockUncancelable(io_mod.getIo());
        defer self.permission_state.authority_mutex.unlock(io_mod.getIo());
        return self.snapshotModelToolProjectionForRules(
            agent,
            alloc,
            permission_mode,
            self.permission_engine.rules,
        );
    }

    pub fn snapshotSubagentModelToolProjection(
        self: *App,
        agent: *agents.Agent,
        alloc: Allocator,
        permission_mode: types.PermissionMode,
        permission_rules: types.PermissionRuleSet,
    ) !tool_projection.EffectiveToolProjection {
        return self.snapshotModelToolProjectionForRules(
            agent,
            alloc,
            permission_mode,
            permission_rules,
        );
    }

    /// Whether `agent` runs monitors: every open top-level TUI instance does,
    /// while subagents and a closed first instance never get the tool.
    pub fn runsMonitors(self: *const App, agent: *const agents.Agent) bool {
        return !host_target.is_wasm and app_monitor_runtime.agentRunsMonitors(
            self.monitor_enabled,
            agent.role,
            agent == &self.main_agent,
            AgentsAppRuntime.firstOpen(self),
        );
    }

    fn snapshotModelToolProjectionForRules(
        self: *App,
        agent: *agents.Agent,
        alloc: Allocator,
        permission_mode: types.PermissionMode,
        permission_rules: types.PermissionRuleSet,
    ) !tool_projection.EffectiveToolProjection {
        const subagent_available = agent.session_persistence.subagent_host != null;
        // Listed fresh for each turn, so a profile saved during the session shows.
        var profile_arena = std.heap.ArenaAllocator.init(alloc);
        defer profile_arena.deinit();
        const subagent_profiles: []const profiles.Entry = if (subagent_available) listed: {
            const workspace_root = io_mod.realpathAlloc(profile_arena.allocator(), ".") catch null;
            const roots = try profiles.Roots.init(profile_arena.allocator(), io_mod.homeDir(), workspace_root);
            break :listed try profiles.list(profile_arena.allocator(), roots);
        } else &.{};
        return shell_projection.buildModelToolProjectionForSet(alloc, self.toolAdvertisementSet(agent), .{
            .permission_mode = permission_mode,
            .permission_rules = permission_rules,
            .subagent_available = subagent_available,
            .monitor_available = self.runsMonitors(agent),
            .subagent_profiles = subagent_profiles,
            .behind_toolbox = self.toolbox_behind.slice(),
        }, .{ .runner = self.sandbox_policy != null });
    }

    pub fn subagentToolContextForAdmission(
        self: *App,
        agent: *agents.Agent,
        admission: subagent_domain.AdmissionSnapshot,
    ) tool_runtime.Context {
        return AgentAppRuntime.toolContextForSubagent(self, agent, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl(), admission);
    }

    pub fn bindSubagentWorker(
        raw: ?*anyopaque,
        turn: *subagent_execution.TurnContext,
        cancel: *std.atomic.Value(bool),
    ) subagent_execution.ServiceError!void {
        return AgentAppRuntime.bindSubagentWorker(raw, turn, cancel);
    }

    pub fn subagentRestartWaits(raw: ?*anyopaque) bool {
        const self: *App = @ptrCast(@alignCast(raw.?));
        return AgentsAppRuntime.restartWaits(self);
    }

    pub fn runSubagentChild(
        raw: ?*anyopaque,
        turn: *subagent_execution.TurnContext,
        message: subagent_domain.QueuedMessage,
        admission: subagent_domain.AdmissionSnapshot,
        cancel: *std.atomic.Value(bool),
    ) subagent_execution.ServiceError!subagent_execution.RunOutcome {
        return AgentAppRuntime.runSubagentChild(raw, turn, message, admission, cancel);
    }

    /// The subagent host's report sink (`subagent_tool_host.ReportSink`):
    /// queues the delivery for the main loop, which gives it to its agent.
    pub fn postSubagentReport(
        raw: ?*anyopaque,
        reporting_host: *subagent_tool_host.Runtime,
        delivery: subagent_tool_host.Delivery,
    ) subagent_tool_host.PostReportError!void {
        const self: *App = @ptrCast(@alignCast(raw.?));
        // A message needs room where it goes; a report never does.
        const from_owner = delivery == .message and delivery.message.to == .owners_parent;
        if (delivery == .message) try AgentsAppRuntime.reserveMessagePlace(self, reporting_host, from_owner);
        const started_by = if (delivery == .message) AgentsAppRuntime.messageStartedBy(self, reporting_host, from_owner, delivery.message.child_id) else null;
        app_agents_runtime.postDelivery(&self.child_handoffs, reporting_host, delivery, started_by) catch |err| {
            if (delivery == .message) AgentsAppRuntime.releaseMessagePlace(self, reporting_host, from_owner);
            return err;
        };
    }

    /// The subagent host's `ReportSink.mail_waiting_fn`: whether mail that
    /// `postSubagentReport` queued has yet to reach the owner's worker.
    pub fn subagentMailWaiting(raw: ?*anyopaque, waiting_host: *subagent_tool_host.Runtime) bool {
        const self: *App = @ptrCast(@alignCast(raw.?));
        return AgentsAppRuntime.hostMailWaiting(self, waiting_host);
    }

    /// The user stopped `agent`'s turn on its own screen.
    pub fn noteUserStop(self: *App, agent: *agents.Agent) void {
        AgentsAppRuntime.noteUserStop(self, agent);
    }

    /// `agent`'s worker began a turn with `author`'s prompt; a subagent's
    /// turn the parent didn't start opens its work in the parent's log.
    pub fn noteChildTurnBegun(self: *App, agent: *agents.Agent, author: types.MessageAuthor) void {
        AgentsAppRuntime.noteChildTurnBegun(self, agent, author);
    }

    /// Sends `agent` a message another agent wrote, such as its subagent's
    /// report. It joins a running turn when nothing older waits, or starts
    /// the agent's next turn, and never interrupts the model. `author` names
    /// the agent that wrote it, so that turn trusts the user's last request
    /// as root context when it starts, never the message, and takes none of
    /// the images waiting in the composer.
    /// `mail` names what it is; a `.message` uses the place
    /// `reserveMessagePlace` held for it.
    pub fn postAgentMessage(self: *App, agent: *agents.Agent, text: []const u8, author: types.MessageAuthor, mail: agent_frame.MailKind) !void {
        std.debug.assert(author != .user);
        // Until the worker takes it, a message still holds its place.
        var place_held = mail == .message;
        defer if (place_held) agent.worker.releaseAgentMessage();
        // A new process has no project instructions until its first user
        // turn; a mail turn gathers them, so it sends the same ones. A
        // failed read does not lose the mail: the turn goes out without
        // them, and a notice says so.
        AgentAppRuntime.ensureProjectContextForMail(self, agent);
        var prompt = try self.snapshotPrompt(agent, text, author, &.{}, null, &.{}, debug_trace.nextTurnId(), false);
        var owned = true;
        defer if (owned) worker_runtime.freeQueuedPrompt(std.heap.c_allocator, prompt);
        prompt.mail = mail;
        if (mail == .message) {
            place_held = false;
            try agent.worker.postReservedMail(std.heap.c_allocator, prompt);
        } else {
            try agent.worker.postMail(std.heap.c_allocator, prompt);
        }
        owned = false;
        WorkerAppRuntime.syncState(self, agent, app_callbacks.Bindings(App).worker_tool_lifecycle_presenter(agent));
    }

    pub fn requestSkillsRefresh(self: *App) !u64 {
        const home = try skill_loading.resolveSkillsHome(std.heap.c_allocator);
        defer if (home) |value| std.heap.c_allocator.free(value);
        return self.skills.requestRefresh(
            std.heap.c_allocator,
            self.workspace_root,
            home,
            builtin_skills.root_policy,
        );
    }

    /// Holds the first prompt of a session while the Token Pass check that
    /// decides its model runs.
    pub fn collectPendingTokenPass(self: *App, agent: *agents.Agent) token_pass_check.Readiness {
        if (comptime host_target.is_wasm) return .current;
        return TokenPassCheckRuntime.collectPendingPrompt(self, agent);
    }

    pub fn collectPendingSkillRefresh(
        self: *App,
        pending: *input_submit_runtime.PendingSubmission,
    ) !input_submit_runtime.PendingSkillRefresh {
        if (comptime host_target.is_wasm) return .current;
        const generation = pending.skill_refresh_generation orelse blk: {
            const requested = try self.requestSkillsRefresh();
            pending.skill_refresh_generation = requested;
            break :blk requested;
        };
        return switch (self.skills.generationStatus(generation)) {
            .pending => .pending,
            .current => .current,
            .failed => error.SkillCatalogRefreshFailed,
        };
    }

    /// Starts the skill refresh that the prompt in the composer waits on
    /// when it is sent (`skill_runtime.Runtime.draft_refresh_generation`),
    /// so it scans while the person writes, not after Enter.
    fn collectDraftSkillRefresh(self: *App) void {
        const drafting = self.input_runtime.edit_state.input.items.len > 0;
        if (!self.skills.draftRefreshWanted(drafting, self.anyAgentLoopActive())) return;
        const generation = self.requestSkillsRefresh() catch |err| {
            // Safe to skip: the prompt starts a refresh of its own when it is sent.
            debug_trace.logf("skills", "draft refresh not started err={s}", .{@errorName(err)});
            return;
        };
        self.skills.noteDraftRefresh(generation);
    }

    /// The draft refresh that a prompt installed now waits on, or null when
    /// it needs one of its own.
    pub fn takeDraftSkillRefresh(self: *App) ?u64 {
        if (comptime host_target.is_wasm) return null;
        return self.skills.takeDraftRefresh(self.anyAgentLoopActive());
    }

    fn pollSkillsRefresh(self: *App) !skill_runtime.RefreshCompletion {
        const completion = try self.skills.pollRefresh(
            std.heap.c_allocator,
            self.workspace_root,
            builtin_skills.root_policy,
        );
        if (completion == .adopted) {
            skill_runtime.traceDiagnostics(
                "interactive_refresh",
                self.skills.diagnostics,
            );
            InputAppRuntime.skillCatalogChanged(self);
        }
        return completion;
    }

    /// Records an "always" approval from `agent`'s turn on its instance.
    pub fn allowToolForSession(self: *App, agent: *agents.Agent, tool_name: []const u8, target_path: []const u8, shell_epoch: u64) !void {
        try app_permission_runtime.Runtime(App).allowForSession(self, agent, tool_name, target_path, shell_epoch);
    }

    /// The safety reviewer of `agent`'s provider.
    pub fn permissionReviewerProvider(self: *const App, agent: *const agents.Agent) ?permission_auto_classifier.Provider {
        return self.providerSet()
            .select(provider_runtime.providerOf(self, agent))
            .permission_reviewer;
    }

    pub fn providerSet(self: *const App) provider_set.Set {
        if (self.provider_selection.model_requests_blocked) return .{ .gateway = .{}, .codex = .{}, .grok = .{}, .google = .{} };
        if (comptime host_target.is_wasm) {
            return provider_set.gateway_only(.{
                .capabilities = .{
                    .gateway_prompt_caching = true,
                    .vision_fallback = host_profile.tools,
                },
                .presentation = provider_catalog.find(.gateway),
                .auth_strategy = .woozlit,
                .fallback_model_capabilities_fn = woozlit_model_policy.capabilitiesForModel,
                .agent_stream = js_host_stream_provider.provider(),
                .model_catalog = js_host_model_catalog.provider,
                .permission_reviewer = if (comptime host_profile.tools)
                    builtin_gateway.permission_reviewer.provider
                else
                    null,
            });
        }
        var providers = builtin_providers.native;
        providers.definitions = self.provider_selection.definitions.definitions;
        if (self.provider_selection.gateway_http_pool) |pool| providers.useGatewayHttpPool(pool);
        if (comptime !host_profile.tools) {
            providers.gateway.permission_reviewer = null;
            providers.codex.permission_reviewer = null;
            providers.grok.permission_reviewer = null;
            providers.google.permission_reviewer = null;
        }
        return providers;
    }

    pub fn describeToolAction(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, display_target: ?[]const u8, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return AgentAppRuntime.describeToolAction(self, agent, arena, call, display_target, advertised_dynamic_tool_names, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn resolveToolActionDisplayTarget(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall) !?[]const u8 {
        return AgentAppRuntime.resolveToolActionDisplayTarget(self, agent, arena, call, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn resolveCommandPlacement(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall) !?types.CommandPlacement {
        return AgentAppRuntime.resolveCommandPlacement(self, agent, arena, call, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn describeToolActionWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, display_target: ?[]const u8, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return self.describeToolAction(agent, arena, call, display_target, advertised_dynamic_tool_names);
    }

    pub fn describeToolActionCompleted(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, display_target: ?[]const u8, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return AgentAppRuntime.describeToolActionCompleted(self, agent, arena, call, display_target, advertised_dynamic_tool_names, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn describeToolActionCompletedWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, display_target: ?[]const u8, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return self.describeToolActionCompleted(agent, arena, call, display_target, advertised_dynamic_tool_names);
    }

    pub fn describeToolActionDenied(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, display_target: ?[]const u8, label: []const u8, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return AgentAppRuntime.describeToolActionDenied(self, agent, arena, call, display_target, label, advertised_dynamic_tool_names, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn describeToolActionDeniedWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, display_target: ?[]const u8, label: []const u8, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return self.describeToolActionDenied(agent, arena, call, display_target, label, advertised_dynamic_tool_names);
    }

    pub fn requestToolPermissionSync(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, review_turn: permission_auto_classifier.ReviewTurnContext, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority, revalidation: ?agent_runtime.LivePermissionRevalidation, advertised_dynamic_tool_names: []const []const u8, mcp_review_schema_json: ?[]const u8) !command_admission.PermissionOutcome {
        return AgentAppRuntime.requestToolPermissionSync(self, agent, arena, call, review_turn, permission_mode, local_grants, live_authority, revalidation, advertised_dynamic_tool_names, mcp_review_schema_json, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn instructionReadAllowed(self: *App, agent: *agents.Agent, arena: Allocator, path: []const u8, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority) !bool {
        return AgentAppRuntime.instructionReadAllowed(self, agent, arena, path, permission_mode, local_grants, live_authority, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn requestToolPermissionSyncWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, review_turn: permission_auto_classifier.ReviewTurnContext, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority, revalidation: ?agent_runtime.LivePermissionRevalidation, advertised_dynamic_tool_names: []const []const u8, mcp_review_schema_json: ?[]const u8) !command_admission.PermissionOutcome {
        return self.requestToolPermissionSync(agent, arena, call, review_turn, permission_mode, local_grants, live_authority, revalidation, advertised_dynamic_tool_names, mcp_review_schema_json);
    }

    pub fn requestPreparedFileMutationPermissionSyncWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, prepared: *tool_admission.PreparedFileMutationCall, review_turn: permission_auto_classifier.ReviewTurnContext, permission_mode: PermissionMode, local_grants: []const PermissionGrant, live_authority: ?agent_runtime.LiveToolAuthority, advertised_dynamic_tool_names: []const []const u8) !command_admission.PermissionOutcome {
        return AgentAppRuntime.requestPreparedFileMutationPermissionSync(self, agent, arena, call, prepared, review_turn, permission_mode, local_grants, live_authority, advertised_dynamic_tool_names, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn validateToolCallTexts(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall) !agent_runtime.ToolCallValidationTexts {
        return AgentAppRuntime.validateToolCallTexts(self, agent, arena, call, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn resolveUnselectedMcpTool(self: *App, agent: *agents.Agent, arena: Allocator, name: []const u8) !?tool_mcp_runtime.SelectedTool {
        return AgentAppRuntime.resolveUnselectedMcpTool(self, agent, arena, name, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn checkToolAvailability(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall) !?[]const u8 {
        return AgentAppRuntime.checkToolAvailability(self, agent, arena, call, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn permissionTargetForCall(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return AgentAppRuntime.permissionTargetForCall(self, agent, arena, call, advertised_dynamic_tool_names, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn permissionTargetForCallWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, advertised_dynamic_tool_names: []const []const u8) ![]const u8 {
        return self.permissionTargetForCall(agent, arena, call, advertised_dynamic_tool_names);
    }

    pub fn mcpPermissionForCallWithAdvertised(self: *App, agent: *agents.Agent, arena: Allocator, call: ToolCall, advertised_dynamic_tool_names: []const []const u8) !?types.McpPermission {
        return AgentAppRuntime.mcpPermissionForCall(self, agent, arena, call, advertised_dynamic_tool_names, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn preparePermissionStateAction(
        self: *App,
        agent: *agents.Agent,
        arena: Allocator,
        call: ToolCall,
    ) !tool_admission.PreparedPermissionStateAction {
        const ctx = AgentAppRuntime.toolContext(
            self,
            agent,
            &ignored_list_entries,
            max_list_entries,
            max_read_file_bytes,
            max_read_file_lines,
            max_read_file_line_len,
            max_command_output_bytes,
            builtin_gateway.retry_count,
            builtin_gateway.defaultChatUrl(),
        );
        return tool_admission.preparePermissionStateAction(
            ctx.admissionInput(),
            arena,
            call,
        );
    }

    pub fn startModelCacheWarmup(self: *App) void {
        self.loadModelCatalog(.activity);
        // The same credential's team may have Token Pass; ask once per team.
        if (comptime !host_profile.cooperative_agent) {
            if (!AuthAppRuntime.startupCredentialPending(self)) TokenPassCheckRuntime.start(self);
        }
    }

    pub fn noteFirstFrameForModelCache(self: *App) void {
        if (self.model_cache.noteFirstFramePainted()) |trigger| {
            self.loadModelCatalog(trigger);
        }
    }

    /// Opening the model picker revalidates the catalog in the background;
    /// the picker lists the cached models until the refresh lands.
    pub fn revalidateModelCache(self: *App) void {
        self.loadModelCatalog(.picker_open);
    }

    fn loadModelCatalog(self: *App, trigger: model_cache_runtime.LoadTrigger) void {
        if (comptime host_profile.cooperative_agent) {
            // Cooperative hosts fetch inline, so only stale catalogs reload there.
            if (self.auth.credentialNeedsRefresh()) {
                debug_trace.logf("auth", "model_cache_warmup_deferred reason=credential_refresh_required", .{});
                return;
            }
            self.model_cache.loadCooperative(
                js_host_model_catalog.provider,
                self.auth.modelCatalogAccess(),
            );
        } else {
            // Warming without the launch credential would fetch the catalog
            // twice; the credential's arrival starts the warmup instead.
            if (AuthAppRuntime.startupCredentialPending(self)) {
                debug_trace.logf("auth", "model_cache_warmup_deferred reason=startup_credential_pending", .{});
                return;
            }
            self.model_cache.startWarmupWithSharedSignIn(
                self.providerSet().select(provider_runtime.provider(self)).model_catalog orelse return,
                self.auth.modelCatalogAccess(),
                trigger,
                self.auth.backgroundSignIn(),
            );
        }
    }

    pub fn ensureModelCache(self: *App) void {
        self.startModelCacheWarmup();
    }

    /// Keeps a typed `/model <name>` until the catalog loads, and starts a
    /// load when none runs. Returns false, holding nothing, when no load runs
    /// after that, such as in a failed list's retry backoff: the caller
    /// resolves the name at once. `app_commands` `collectHeldModelQueryFacts`
    /// finishes a held name when the load ends.
    pub fn holdModelQueryForCatalog(self: *App, query: []const u8) !bool {
        // Started first: a load under a new credential resets the catalog,
        // which would leave a query held before it stale.
        if (!self.isModelCacheLoading()) self.startModelCacheWarmup();
        if (!self.isModelCacheLoading()) return false;
        try self.model_cache.holdModelQuery(query);
        return true;
    }

    /// Drops a `/model <name>` still waiting for the catalog: a model chosen
    /// since then wins over it.
    pub fn dropHeldModelQuery(self: *App, reason: []const u8) void {
        self.model_cache.dropHeldModelQuery(reason);
    }

    /// The chat changed, as on `/resume`, `/new`, or `/clear`: a
    /// `/model <name>` still waiting was for the chat that closed.
    /// `collectHeldModelQueryFacts` drops it and says so.
    pub fn markHeldModelQueryStale(self: *App) void {
        self.model_cache.markHeldModelQueryStale();
    }

    /// Drops a typed `/model <name>` still waiting for the catalog when the
    /// screen moves to another agent: the name was for the agent leaving, and
    /// the notice goes on its screen, which is still shown. Never fails.
    pub fn dropHeldModelQueryForScreenChange(self: *App) void {
        const query = self.model_cache.takeHeldModelQuery() orelse return;
        defer self.alloc.free(query);
        debug_trace.logf("catalog", "held model query dropped reason=screen_changed bytes={d}", .{query.len});
        const message = self.alloc.print("Model not changed: you left this chat before the model list loaded. Run /model {f} again.", .{text_utils.terminalSafe(query)}) catch |err| {
            debug_trace.logf("catalog", "held model query notice dropped err={s}", .{@errorName(err)});
            return;
        };
        defer self.alloc.free(message);
        self.writeDomainNotice(.{ .topic = "model", .tone = .warning, .body = message }, true) catch |err| {
            debug_trace.logf("catalog", "held model query notice dropped err={s}", .{@errorName(err)});
        };
    }

    pub fn isModelCacheLoading(self: *App) bool {
        // The catalog load waits for a deferred launch credential.
        return self.model_cache.isLoading() or AuthAppRuntime.startupCredentialPending(self);
    }

    pub fn isModelCacheFailed(self: *App) bool {
        return self.model_cache.isFailed();
    }

    pub fn isModelCacheReady(self: *App) bool {
        return self.model_cache.isReady();
    }

    pub fn modelCacheFailure(self: *App) ?model_catalog.FailureCategory {
        return self.model_cache.downFailure();
    }

    pub fn snapshotCachedModelIds(self: *App, alloc: Allocator) !?std.ArrayList([]u8) {
        return self.model_cache.snapshotCachedModelIds(alloc);
    }

    /// The capabilities of `model` under the screen's provider, for main-loop
    /// screen code.
    pub fn resolvedModelCapabilities(self: *App, model: []const u8) model_capabilities.Capabilities {
        return self.resolvedModelCapabilitiesOf(self.screenAgent(), model);
    }

    /// The capabilities of `model` under `agent`'s provider.
    pub fn resolvedModelCapabilitiesOf(self: *App, agent: *agents.Agent, model: []const u8) model_capabilities.Capabilities {
        const provider = provider_runtime.providerOf(self, agent);
        const bundle = self.providerSet().select(provider);
        // Loading is read before the entry, so a catalog that lands in between shows as listed, which decides.
        const loading = self.isModelCacheLoading();
        var capabilities = model_capabilities.withUltrafastRule(
            model_capabilities.mergeCapabilities(bundle.fallbackModelCapabilities(model), self.model_cache.metadataForModel(model)),
            provider,
            model,
        );
        capabilities.catalog_loading = loading;
        return capabilities;
    }

    pub fn resolveModelCapabilitiesForRequest(self: *App, agent: *agents.Agent, model: []const u8) model_capabilities.ResolveError!model_capabilities.Capabilities {
        {
            const hold = holdModelListWait(agent, self.model_cache.fetchPending());
            defer agent.worker.releaseTurnWait(hold);
            _ = try self.model_cache.resolveForRequest(model, &agent.worker.worker_cancel_requested);
        }
        return self.resolvedModelCapabilitiesOf(agent, model);
    }

    /// While a read of the model list `waits` for it, the turn's wait for
    /// the list shows over the turn's row (`WorkerRuntime.holdTurnWait`)
    /// until the caller gives back the hold it returns. Each read passes its
    /// own wait's condition. A subagent's model check on a tool's thread
    /// holds it too, and holds given back in any order leave no wait behind.
    /// A read that does not wait holds nothing.
    fn holdModelListWait(agent: *agents.Agent, waits: bool) ?wait.TurnWait.Hold {
        if (!waits) return null;
        return agent.worker.holdTurnWait(.loading_models);
    }

    /// `model`'s capabilities for a turn that checks a launch `--effort`,
    /// after a bounded wait for the catalog (`model_cache_runtime.launch_effort_catalog_wait_ms`).
    pub fn resolveModelCapabilitiesForLaunchEffort(self: *App, agent: *agents.Agent, model: []const u8) model_capabilities.ResolveError!model_capabilities.CatalogRead {
        const catalog_read = launchEffortReadsCatalog(self, agent) and catalog: {
            const hold = holdModelListWait(agent, launchEffortWaitsForCatalog(self, agent));
            defer agent.worker.releaseTurnWait(hold);
            break :catalog try self.model_cache.waitForLaunchEffort(&agent.worker.worker_cancel_requested, model_cache_runtime.launch_effort_catalog_wait_ms);
        };
        return .{ .capabilities = self.resolvedModelCapabilitiesOf(agent, model), .catalog_read = catalog_read };
    }

    /// Whether a turn that checks a launch effort reads `agent`'s
    /// provider's catalog. Without one it waits for nothing.
    fn launchEffortReadsCatalog(self: *App, agent: *agents.Agent) bool {
        return self.providerSet().select(provider_runtime.providerOf(self, agent)).model_catalog != null;
    }

    /// Whether a turn that checks a launch effort waits for the model list
    /// now, so it says Loading models: its provider has a catalog, and the
    /// load is due or running (`waitForLaunchEffort`).
    fn launchEffortWaitsForCatalog(self: *App, agent: *agents.Agent) bool {
        return launchEffortReadsCatalog(self, agent) and self.model_cache.launchEffortWaitPending();
    }

    /// Must be called after init() returns so the loader thread captures
    /// a pointer to the final App location (not a temporary). Same hazard
    /// as `startAutoUpgrade` above.
    pub fn startFileIndex(self: *App) void {
        WorkspaceAppRuntime.startFileIndex(self);
    }

    pub fn fileCompletions(
        self: *App,
        query: []const u8,
        out: []file_index_mod.SearchResult,
        match_spans: []file_index_mod.MatchSpan,
        path_storage: []u8,
    ) app_workspace_runtime.FileCompletionError!usize {
        return WorkspaceAppRuntime.fileCompletions(self, query, out, match_spans, path_storage);
    }

    pub fn fileCompletionsAtRevision(
        self: *App,
        revision: file_index_mod.ReadableRevision,
        query: []const u8,
        out: []file_index_mod.SearchResult,
        match_spans: []file_index_mod.MatchSpan,
        path_storage: []u8,
    ) app_workspace_runtime.FileCompletionError!usize {
        return WorkspaceAppRuntime.fileCompletionsAtRevision(self, revision, query, out, match_spans, path_storage);
    }

    pub fn reconcileDirectoryCompletion(self: *App, eligible: bool) void {
        WorkspaceAppRuntime.reconcileDirectoryCompletion(self, eligible);
    }

    pub fn prepareDirectoryCompletion(self: *App) void {
        WorkspaceAppRuntime.prepareDirectoryCompletion(self);
    }

    pub fn harvestDirectoryCompletion(self: *App, eligible: bool) void {
        WorkspaceAppRuntime.harvestDirectoryCompletion(self, eligible);
    }

    pub fn fileCompletionRevision(self: *const App) file_index_mod.ReadableRevision {
        return WorkspaceAppRuntime.fileCompletionRevision(self);
    }

    pub fn fileCompletionScopeEpoch(self: *const App) u64 {
        return WorkspaceAppRuntime.fileCompletionScopeEpoch(self);
    }

    pub fn fileCompletionsDependOnIndex(self: *const App, query: []const u8) bool {
        return WorkspaceAppRuntime.fileCompletionsDependOnIndex(self, query);
    }

    pub fn isFileIndexLoading(self: *App) bool {
        return self.file_index.currentState() == .loading;
    }

    pub fn isFileIndexFailed(self: *App) bool {
        return self.file_index.currentState() == .failed;
    }

    pub fn refreshFileIndex(self: *App) void {
        if (comptime !host_profile.file_index) return;
        WorkspaceAppRuntime.refreshFileIndex(self);
    }

    pub fn workspaceAccess(self: *App) *app_workspace_runtime.Access {
        return WorkspaceAppRuntime.access(self);
    }

    pub fn workspaceAccessScope(self: *const App) app_workspace_runtime.AccessScope {
        return WorkspaceAppRuntime.scope(self);
    }

    pub fn adoptWorkspaceAccess(self: *App, access: app_workspace_runtime.Access) void {
        WorkspaceAppRuntime.adopt(self, access);
    }

    pub fn installWorkspaceAccess(self: *App, access: *app_workspace_runtime.Access) bool {
        return WorkspaceAppRuntime.install(self, access);
    }

    pub fn refreshWorkspaceAccess(self: *App) app_workspace_runtime.Error!bool {
        return WorkspaceAppRuntime.refreshAvailability(self);
    }

    pub fn isCurrentFileCompletion(
        self: *App,
        indexed: bool,
        path: []const u8,
        kind: file_index_mod.CandidateKind,
    ) bool {
        return WorkspaceAppRuntime.isCurrentFileCompletion(self, indexed, path, kind);
    }

    pub fn modelCompletions(self: *App, query: []const u8, out: [][]const u8) usize {
        self.ensureModelCache();
        return self.model_cache.modelCompletions(query, out);
    }

    pub fn catalogModelCompletion(self: *App, model: []const u8) ?[]const u8 {
        self.ensureModelCache();
        return self.model_cache.catalogModelCompletion(model);
    }

    pub fn pushText(self: *App, agent: *agents.Agent, text: []const u8) !void {
        try agent.worker.pushEvent(std.heap.c_allocator, .{ .assistant_presentation = .{
            .text = @constCast(text),
        } });
        if (comptime host_profile.cooperative_agent) {
            try WorkerAppRuntime.tick(self, agent, app_callbacks.Bindings(App).workerEventHandlers(agent));
            try self.flushRequestedFrame();
        }
    }

    pub fn processQueuedWork(self: *App, agent: *agents.Agent, work: WorkItem, failure_provenance: *?@import("core/output/compaction_activity.zig").ErrorProvenance) !void {
        const result = switch (work) {
            .prompt => |job| AgentAppRuntime.processQueuedPrompt(
                self,
                agent,
                job,
                builtin_gateway.retry_count,
                builtin_gateway.defaultChatUrl(),
                failure_provenance,
            ),
            .compact_context => |task| AgentAppRuntime.processContextCompaction(
                self,
                agent,
                task,
                builtin_gateway.retry_count,
                failure_provenance,
            ),
        };
        result catch |err| {
            if (err == error.TurnFinalizationDeliveryFailed) return;
            return err;
        };
    }

    pub fn executeToolCall(self: *App, agent: *agents.Agent, request: agent_runtime.ToolExecutionRequest) !ToolExecutionResult {
        if (comptime !host_profile.tools) {
            if (comptime !host_profile.js_host_workspace) {
                return agent_runtime.unavailableHostToolResult(request.result_allocator);
            }
            if (self.workspaceHostInfo() == null) {
                return agent_runtime.unavailableHostToolResult(request.result_allocator);
            }
        }
        return AgentAppRuntime.executeToolCall(self, agent, request, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn executeToolCallWithAdvertised(self: *App, agent: *agents.Agent, request: agent_runtime.ToolExecutionRequest) !ToolExecutionResult {
        return self.executeToolCall(agent, request);
    }

    pub fn releaseAgentTerminalLease(self: *App, agent: *agents.Agent, session_id: []const u8) !void {
        return AgentAppRuntime.releaseAgentTerminalLease(
            self,
            agent,
            session_id,
            &ignored_list_entries,
            max_list_entries,
            max_read_file_bytes,
            max_read_file_lines,
            max_read_file_line_len,
            max_command_output_bytes,
            builtin_gateway.retry_count,
            builtin_gateway.defaultChatUrl(),
        );
    }

    pub fn stopSteeringDetachedCommands(self: *App, agent: *agents.Agent, turn_id: u64) !void {
        return AgentAppRuntime.stopSteeringDetachedCommands(
            self,
            agent,
            turn_id,
            &ignored_list_entries,
            max_list_entries,
            max_read_file_bytes,
            max_read_file_lines,
            max_read_file_line_len,
            max_command_output_bytes,
            builtin_gateway.retry_count,
            builtin_gateway.defaultChatUrl(),
        );
    }

    pub fn formatToolExecutionErrorForAgent(self: *App, arena: Allocator, tool_name: []const u8, err: anyerror) ![]const u8 {
        _ = self;
        return app_process_runtime.Runtime(App).formatToolExecutionError(arena, tool_name, err);
    }

    pub fn appendRuntimeContextMessage(self: *App, agent: *agents.Agent, arena: Allocator, model: []const u8, messages: *std.ArrayList(ChatMessage)) !void {
        try AgentAppRuntime.appendTransientRuntimeContextMessage(self, agent, arena, model, messages, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
    }

    pub fn appendStaticContextMessage(self: *App, agent: *agents.Agent, arena: Allocator, messages: *std.ArrayList(ChatMessage)) !void {
        try AgentAppRuntime.appendStaticContextMessage(self, agent, arena, messages, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
        if (comptime host_target.is_wasm) {
            try messages.append(arena, .{
                .role = .system,
                .content = browser_capabilities.model_context,
            });
        }
    }

    pub fn writeTranscript(self: *App, text: []const u8, record: bool) !void {
        try self.shell.writeTranscript(self.alloc, &self.metrics, text, record);
    }

    pub fn writeTranscriptClassified(self: *App, text: []const u8, record: bool, class: transcript_runtime.RawEntryClass) !void {
        try self.shell.writeTranscriptClassified(self.alloc, &self.metrics, text, record, class);
    }

    pub fn writeCompletedToolStatus(
        self: *App,
        kind: types.ToolOutcomeKind,
        text: []const u8,
        record: bool,
    ) !void {
        try self.shell.writeCompletedToolStatus(self.alloc, &self.metrics, kind, text, record);
    }

    pub fn writeCompletedToolStatusReturningEntryId(
        self: *App,
        kind: types.ToolOutcomeKind,
        text: []const u8,
        record: bool,
    ) !u32 {
        return self.shell.writeCompletedToolStatusReturningEntryId(
            self.alloc,
            &self.metrics,
            kind,
            text,
            record,
        );
    }

    pub fn attachHistoricalToolDetail(
        self: *App,
        agent: *agents.Agent,
        entry_id: u32,
        call: types.ToolCall,
        result: types.PersistedToolResult,
    ) !void {
        const activity_kind = tool_dispatch.toolActivityKindForCall(self.toolRegistry(agent), call);
        try self.shell.attachHistoricalToolDetail(self.alloc, entry_id, call, activity_kind, result);
    }

    pub fn attachHistoricalToolDetailWithLifecycle(
        self: *App,
        agent: *agents.Agent,
        entry_id: u32,
        call: types.ToolCall,
        result: types.PersistedToolResult,
        lifecycle_id: types.ToolLifecycleId,
    ) !void {
        const activity_kind = tool_dispatch.toolActivityKindForCall(self.toolRegistry(agent), call);
        try self.shell.attachHistoricalToolDetailWithLifecycle(
            self.alloc,
            entry_id,
            call,
            activity_kind,
            result,
            lifecycle_id,
        );
    }

    pub fn attachHistoricalToolDetailAfterCommandOutput(
        self: *App,
        agent: *agents.Agent,
        entry_id: u32,
        call: types.ToolCall,
        result: types.PersistedToolResult,
    ) !void {
        const activity_kind = tool_dispatch.toolActivityKindForCall(self.toolRegistry(agent), call);
        try self.shell.attachHistoricalToolDetailAfterCommandOutput(
            self.alloc,
            entry_id,
            call,
            activity_kind,
            result,
        );
    }

    pub fn writeHistoricalQuestionResolution(
        self: *App,
        answers: []const types.QuestionAnswer,
    ) !u32 {
        return self.appendQuestionAnswers(answers);
    }

    pub fn attachHistoricalToolCallWithoutResult(
        self: *App,
        entry_id: u32,
        call: types.ToolCall,
    ) !void {
        try self.shell.attachHistoricalToolCallWithoutResult(self.alloc, entry_id, call);
    }

    pub fn attachHistoricalBridgeCall(
        self: *App,
        entry_id: u32,
        tool: []const u8,
        outcome: types.ToolOutcomeKind,
    ) !void {
        try self.shell.attachHistoricalBridgeCall(self.alloc, entry_id, tool, outcome);
    }

    pub fn attachHistoricalMcpToolName(self: *App, entry_id: u32, name: types.McpToolName) !void {
        try self.shell.attachHistoricalMcpToolName(self.alloc, entry_id, name);
    }

    pub fn attachHistoricalCommandOutput(self: *App, entry_id: u32) void {
        self.shell.attachHistoricalCommandOutput(self.alloc, entry_id);
    }

    pub fn attachHistoricalCancelledCommandDetail(
        self: *App,
        entry_id: u32,
        call: types.ToolCall,
        command_artifact_handle: ?[]const u8,
        replayed_output: bool,
    ) !void {
        try self.shell.attachHistoricalCancelledCommandDetail(
            self.alloc,
            entry_id,
            call,
            command_artifact_handle,
            replayed_output,
        );
    }

    pub fn appendReplaceableTranscriptLine(self: *App, text: []const u8) !u32 {
        return self.shell.appendReplaceableTranscriptLine(self.alloc, &self.metrics, text);
    }

    /// Copies `answers`; the caller keeps its own.
    pub fn appendQuestionAnswers(self: *App, answers: []const types.QuestionAnswer) !u32 {
        return self.shell.appendQuestionAnswers(self.alloc, answers);
    }

    pub fn appendReplaceableTranscriptLineClassified(self: *App, text: []const u8, class: transcript_runtime.RawEntryClass) !u32 {
        return self.shell.appendReplaceableTranscriptLineClassified(self.alloc, &self.metrics, text, class);
    }

    pub fn appendReplaceableTranscriptLineSilent(self: *App, text: []const u8) !u32 {
        return self.shell.appendReplaceableTranscriptLineSilent(self.alloc, text);
    }

    pub fn appendReplaceableTranscriptLineSilentClassified(self: *App, text: []const u8, class: transcript_runtime.RawEntryClass) !u32 {
        return self.shell.appendReplaceableTranscriptLineSilentClassified(self.alloc, text, class);
    }

    pub fn replaceTrailingTranscriptLine(self: *App, text: []const u8) !bool {
        return self.shell.replaceTrailingTranscriptLine(self.alloc, &self.metrics, text);
    }

    pub fn replaceTrailingTranscriptLineSilent(self: *App, text: []const u8) !bool {
        return self.shell.replaceTrailingTranscriptLineSilent(self.alloc, text);
    }

    pub fn writeDomainNotice(self: *App, notice: types.SemanticNotice, record: bool) !void {
        try self.shell.writeNotice(self.alloc, &self.metrics, notice, record);
        if (record and notice.visibility != .full_only) self.owed_notices.note(agents.screenAgentOf(self).screen_id, notice.body);
    }

    pub fn writeCommandOutputChunk(self: *App, stream: command_output_content.Stream, text: []const u8, record: bool) !void {
        try self.shell.writeCommandOutputChunk(self.alloc, &self.metrics, RenderAppRuntime.shellStyles(), stream, text, record);
    }

    pub fn writeCommandOutputChunkForLifecycle(
        self: *App,
        lifecycle_id: ?types.ToolLifecycleId,
        stream: command_output_content.Stream,
        text: []const u8,
        record: bool,
    ) !void {
        try self.shell.writeCommandOutputChunkForLifecycle(
            self.alloc,
            &self.metrics,
            RenderAppRuntime.shellStyles(),
            lifecycle_id,
            stream,
            text,
            record,
        );
    }

    pub fn flushCommandOutputSummary(self: *App, record: bool) !void {
        try self.shell.flushCommandOutputSummary(self.alloc, &self.metrics, RenderAppRuntime.shellStyles(), record);
    }

    pub fn flushCommandOutputSummaryForLifecycle(self: *App, lifecycle_id: ?types.ToolLifecycleId, record: bool) !void {
        try self.shell.flushCommandOutputSummaryForLifecycle(
            self.alloc,
            &self.metrics,
            RenderAppRuntime.shellStyles(),
            lifecycle_id,
            record,
        );
    }

    pub fn preparePersistedFileDiff(
        self: *App,
        presentation: types.CommittedFilePresentation,
    ) !agent_runtime.DiffEntryPayload {
        _ = self;
        const diff_mod = @import("core/output/diff.zig");
        return diff_mod.formatPersistedFileChangePayload(
            std.heap.c_allocator,
            presentation,
            persistedDiffStyles(),
        );
    }

    /// Reads the active theme, so it is evaluated at each use.
    fn persistedDiffStyles() @import("core/output/diff.zig").FormatStyles {
        return .{
            .added_fg = ui_render.diff_added_style,
            .removed_fg = ui_render.diff_removed_style,
            .context_fg = ui_render.dim_style,
            .added_marker_fg = ui_render.diff_added_marker_style,
            .removed_marker_fg = ui_render.diff_removed_marker_style,
            .added_word = ui_render.diff_added_word_style,
            .removed_word = ui_render.diff_removed_word_style,
            .reset = ui_render.reset_style,
        };
    }

    pub fn registerAndEmitDiffBlock(self: *App, agent: *agents.Agent, payload: agent_runtime.DiffEntryPayload) !void {
        const diff_mod = @import("core/output/diff.zig");
        const c_alloc = std.heap.c_allocator;

        const id = agent.next_diff_id;
        var appended = false;
        errdefer if (!appended) diff_mod.freeDiffEntryPayload(c_alloc, payload);

        try agent.diff_entries.append(c_alloc, .{
            .id = id,
            .full = payload.full,
            .deferred = payload.deferred,
        });
        appended = true;
        agent.next_diff_id += 1;

        defer c_alloc.free(payload.preview);
        const wrapped = try diff_mod.wrapWithMarkers(c_alloc, id, payload.preview);
        defer c_alloc.free(wrapped);
        try self.writeTranscriptClassified(wrapped, true, .diff_block);
    }

    pub fn fullTranscriptDiffResolver(self: *App) @import("ui/full_transcript_screen.zig").FullDiffResolver {
        return .{
            .context = self,
            .full_for_marker = fullDiffForMarker,
            .has_full_for_lifecycle = hasFullDiffForLifecycle,
        };
    }

    fn fullDiffForMarker(ctx: *anyopaque, id: u32) ?[]const u8 {
        const self: *App = @ptrCast(@alignCast(ctx));
        for (self.screenAgent().diff_entries.items) |*entry| {
            if (entry.id != id) continue;
            SessionAppRuntime.materializeDeferredDiff(self, self.screenAgent(), entry, persistedDiffStyles());
            const full = entry.full orelse return null;
            return full.content;
        }
        return null;
    }

    /// Builds a matching deferred resumed edit first, so the answer stays
    /// exact when its saved snapshots are missing.
    fn hasFullDiffForLifecycle(
        ctx: *anyopaque,
        lifecycle_id: types.ToolLifecycleId,
    ) bool {
        const self: *App = @ptrCast(@alignCast(ctx));
        for (self.screenAgent().diff_entries.items) |*entry| {
            if (entry.deferred) |deferred| {
                if (!deferred.matches(lifecycle_id)) continue;
                SessionAppRuntime.materializeDeferredDiff(self, self.screenAgent(), entry, persistedDiffStyles());
            }
            const full = entry.full orelse continue;
            if (full.lifecycle_id.turn_id != lifecycle_id.turn_id) continue;
            if (std.mem.eql(u8, full.lifecycle_id.call_id, lifecycle_id.call_id)) return true;
        }
        return false;
    }

    pub fn fullTranscriptSidecarCapability(_: *App, agent: *agents.Agent) ?*session_child_store.SessionChildCapability {
        return SessionAppRuntime.childCapability(agent);
    }

    pub fn pacerTailDue(ctx: *anyopaque, tail_id: u64) anyerror!void {
        const self: *App = @ptrCast(@alignCast(ctx));
        self.shell.applyStagedAssistantTail(self.alloc, tail_id);
    }

    pub fn pacerTailCut(ctx: *anyopaque, tail_id: u64, words: usize) anyerror!void {
        const self: *App = @ptrCast(@alignCast(ctx));
        self.shell.applyStagedAssistantTailCut(self.alloc, tail_id, words);
    }

    pub fn pacerEmit(ctx: *anyopaque, text: []const u8) anyerror!void {
        const self: *App = @ptrCast(@alignCast(ctx));
        _ = try self.shell.streamAssistantChunk(self.alloc, &self.metrics, text);
    }

    pub fn appendAssistantTable(self: *App, table: assistant_presentation.TablePayload) !void {
        _ = try self.shell.appendAssistantTableOwned(self.alloc, table);
    }

    pub fn appendAssistantCodeBlock(self: *App, block: assistant_presentation.CodeBlockPayload) !void {
        _ = try self.shell.appendAssistantCodeBlockOwned(self.alloc, block);
    }

    pub fn appendAssistantThematicRule(self: *App) !void {
        _ = try self.shell.appendAssistantThematicRule(self.alloc);
    }

    pub fn appendHistoryTurn(self: *App, agent: *agents.Agent, turn: types.HistoryTurn) !void {
        try SessionAppRuntime.appendHistoryTurn(self, agent, turn);
    }

    pub fn persistRuntimePreferences(
        self: *App,
        agent: *agents.Agent,
        patch: app_session_runtime.SessionPreferencePatch,
    ) app_session_runtime.PreferenceCommitResult {
        return SessionAppRuntime.commitRuntimePreferences(self, agent, patch);
    }

    pub fn fastModeModelBound(self: *const App, agent: *const agents.Agent) bool {
        return SessionAppRuntime.fastModeModelBound(self, agent);
    }

    pub fn finishPromptPresentation(self: *App, presentation: assistant_pacer.DeferredPresentation) assistant_pacer.FinishResult {
        return app_callbacks.Bindings(App).finishPromptPresentation(self, presentation);
    }

    pub fn pacerFinish(ctx: *anyopaque, presentation: assistant_pacer.DeferredPresentation) anyerror!assistant_pacer.FinishResult {
        const self: *App = @ptrCast(@alignCast(ctx));
        const result = app_callbacks.Bindings(App).finishPromptPresentation(self, presentation);
        if (result == .committed) self.releaseHeldNotifications();
        return result;
    }

    /// Writes a call's Ctrl+O line that the pacer held until its text was
    /// shown. Esc clears the pacer, and a stopped turn's later text never
    /// reaches it, so a line it holds is never of a turn the person stopped.
    pub fn pacerModelCall(ctx: *anyopaque, record: types.ModelCallRecord) anyerror!void {
        try app_worker_runtime.writeModelCallNotice(ctx, App.pacerNotice, record, false);
    }

    fn pacerNotice(ctx: *anyopaque, notice: types.SemanticNotice) anyerror!void {
        const self: *App = @ptrCast(@alignCast(ctx));
        try self.writeDomainNotice(notice, true);
    }

    pub fn pacerCallbacks(self: *App) assistant_pacer.TickCallbacks {
        return .{
            .emit_ctx = self,
            .emit_fn = App.pacerEmit,
            .finish_ctx = self,
            .finish_fn = App.pacerFinish,
            .model_call_fn = App.pacerModelCall,
            .tail_due_fn = App.pacerTailDue,
            .tail_cut_fn = App.pacerTailCut,
        };
    }

    fn nativeClearProbeEligible(self: *const App, agent: *const agents.Agent, byte: u8) bool {
        if (byte < 32 or byte == 127) return false;
        if (io_mod.getenv("TMUX") != null) return false;
        // An alternate-screen surface (full transcript, approval review,
        // catalog menu) owns the terminal cursor. The probe compares against
        // the main-grid footer row, so any response from the alternate screen
        // is a guaranteed false mismatch; never begin while one is active.
        if (self.terminal.alternate_screen_owner != .none) return false;
        if (self.terminal_input_runtime.native_clear_probe.disabled() or
            self.terminal_input_runtime.native_clear_probe.active() or
            self.input_runtime.paste.active() or
            self.terminal_input_runtime.hasPendingTerminalAction() or
            agent.question_prompt.isActive() or
            agent.approval_prompt.isActive() or
            self.auth.apiKeyEntryActive() or
            !self.shell.has_committed_frame or
            !self.shell.footer_viewport.has_frame or
            // After a frame a busy terminal cut, its cursor is not where the
            // footer says until the recovery commits, so a probe would see a
            // clear that never happened.
            !self.shell.terminalHoldsCommittedFrame() or
            self.shell.footer_viewport.cursor.row == 0 or
            self.shell.layout.cols < cursor_probe.confirmation_tag_column or
            !shell_runtime.resizeLifecycleIdle(&self.shell) or
            resize_interlock.resizePending() or
            !self.terminal_input_runtime.terminal_cursor_probe.canBegin())
        {
            return false;
        }
        return true;
    }

    pub fn prepareApiKeyInputBoundary(self: *App) void {
        if (self.terminal_input_runtime.native_clear_probe.active()) {
            const discarded = self.terminal_input_runtime.native_clear_probe.settle().len;
            self.terminal_input_runtime.native_clear_probe.clearSettledInput();
            debug_trace.logf(
                "auth",
                "api key stage discarded native-clear probe input bytes={d}",
                .{discarded},
            );
        }

        self.terminal_input_runtime.terminal_cursor_probe.cancel();
        var discarded: usize = 0;
        while (self.terminal_input_runtime.terminal_cursor_probe.takeDeferredByte()) |byte| {
            _ = byte;
            std.debug.assert(self.terminal_input_runtime.terminal_cursor_probe.consumeDeferredInputDispatch());
            discarded += 1;
        }
        if (discarded > 0) {
            debug_trace.logf(
                "auth",
                "api key stage discarded cursor-probe input bytes={d}",
                .{discarded},
            );
        }
    }

    fn replayNativeClearProbeInput(self: *App) !void {
        const retained = self.terminal_input_runtime.native_clear_probe.settle();
        defer self.terminal_input_runtime.native_clear_probe.clearSettledInput();
        for (retained, 0..) |retained_byte, index| {
            try self.handleTerminalInputByte(retained_byte);
            if (self.should_exit) {
                const dropped = retained.len - index - 1;
                if (dropped > 0) debug_trace.logf(
                    "native_clear",
                    "native_clear_probe held input dropped bytes={d} reason=exit_requested",
                    .{dropped},
                );
                return;
            }
        }
    }

    fn handleTerminalInputByte(self: *App, byte: u8) !void {
        try InputAppRuntime.handleTerminalByteAcrossSessionTransition(
            self,
            byte,
            input_limits,
            max_prompt_history,
        );
    }

    fn routeTerminalInputIngress(
        self: *App,
        initial_ingress: input_action.TerminalInputIngress,
    ) !void {
        var ingress = initial_ingress;
        while (true) {
            const replay_byte = try InputAppRuntime.handleTerminalInputIngressWithLimits(
                self,
                ingress,
                input_limits,
                max_prompt_history,
            );
            const replay = replay_byte orelse return;
            const context = try InputAppRuntime.prepareTerminalDecode(self, self.screenAgent()) orelse return;
            ingress = self.terminal_input_runtime.decodeReplayedTerminalByte(replay, context);
        }
    }

    fn finishNativeClearProbe(self: *App, reset_visual_epoch: bool) !void {
        if (reset_visual_epoch) {
            _ = try RenderAppRuntime.resetVisualEpoch(self, .native_clear_probe);
        }
        try self.replayNativeClearProbeInput();
    }

    fn retainDeferredNativeClearProbeInput(self: *App) !bool {
        while (self.terminal_input_runtime.terminal_cursor_probe.takeDeferredByte()) |deferred| {
            if (!self.terminal_input_runtime.native_clear_probe.canRetainBytes(1)) {
                std.debug.assert(self.terminal_input_runtime.terminal_cursor_probe.consumeDeferredInputDispatch());
                try self.finishNativeClearProbe(false);
                try self.handleTerminalInputByte(deferred);
                while (self.terminal_input_runtime.terminal_cursor_probe.takeDeferredByte()) |remaining| {
                    std.debug.assert(self.terminal_input_runtime.terminal_cursor_probe.consumeDeferredInputDispatch());
                    try self.handleTerminalInputByte(remaining);
                    if (self.should_exit) break;
                }
                if (self.should_exit) self.dropDeferredNativeClearProbeInput();
                return false;
            }
            try self.terminal_input_runtime.native_clear_probe.retainBytes(self.alloc, &.{deferred});
            std.debug.assert(self.terminal_input_runtime.terminal_cursor_probe.consumeDeferredInputDispatch());
        }
        return true;
    }

    /// Once vouy exits, the cursor probe's deferred bytes are never handled:
    /// drops them and traces how many, never the bytes.
    fn dropDeferredNativeClearProbeInput(self: *App) void {
        var dropped: usize = 0;
        while (self.terminal_input_runtime.terminal_cursor_probe.takeDeferredByte()) |_| {
            std.debug.assert(self.terminal_input_runtime.terminal_cursor_probe.consumeDeferredInputDispatch());
            dropped += 1;
        }
        if (dropped > 0) debug_trace.logf(
            "input",
            "cursor probe deferred input dropped bytes={d} reason=quit",
            .{dropped},
        );
    }

    fn beginNativeClearProbe(self: *App, byte: u8) !bool {
        if (!self.nativeClearProbeEligible(self.screenAgent(), byte)) return false;

        const expected_row = self.shell.footer_viewport.cursor.row;
        try self.terminal_input_runtime.native_clear_probe.begin(self.alloc, expected_row, byte);
        self.terminal_input_runtime.terminal_cursor_probe.begin(
            .ansi_tagged,
            io_mod.milliTimestamp() + cursor_probe.response_idle_timeout_ms,
        ) catch {
            try self.replayNativeClearProbeInput();
            return true;
        };
        self.terminal.requestResizeCursorPosition(.ansi_tagged) catch |err| {
            self.terminal_input_runtime.terminal_cursor_probe.cancel();
            self.terminal_input_runtime.native_clear_probe.disable(false);
            debug_trace.logf("native_clear", "native_clear_probe_write_failed err={s}", .{@errorName(err)});
            try self.replayNativeClearProbeInput();
            return true;
        };
        debug_trace.logf(
            "native_clear",
            "native_clear_probe requested expected_row={d}",
            .{expected_row},
        );
        return true;
    }

    fn handleNativeClearProbeInput(self: *App, byte: u8) !void {
        self.terminal_input_runtime.terminal_cursor_probe.noteInputActivity(io_mod.milliTimestamp());
        switch (self.terminal_input_runtime.terminal_cursor_probe.feed(byte)) {
            .pending => {},
            .position => |position| {
                const expected_row = self.terminal_input_runtime.native_clear_probe.expectedRow();
                // A frame cut while the probe waited leaves the cursor away
                // from the footer: the report says nothing about a clear.
                const holds_frame = self.shell.terminalHoldsCommittedFrame();
                const reset_visual_epoch = position.row != expected_row and holds_frame;
                debug_trace.logf(
                    "native_clear",
                    "native_clear_probe {s} expected_row={d} observed_row={d}",
                    .{ if (reset_visual_epoch) "mismatch" else if (position.row != expected_row) "ignored_after_cut" else "match", expected_row, position.row },
                );
                try self.finishNativeClearProbe(reset_visual_epoch);
            },
            .late_response => {
                debug_trace.logf("native_clear", "native_clear_probe_late_response_discarded", .{});
            },
            .forward => |forwarded| {
                if (self.terminal_input_runtime.native_clear_probe.canRetainBytes(forwarded.slice().len)) {
                    try self.terminal_input_runtime.native_clear_probe.retainBytes(self.alloc, forwarded.slice());
                    return;
                }

                _ = self.terminal_input_runtime.terminal_cursor_probe.expire(io_mod.milliTimestamp());
                self.terminal_input_runtime.native_clear_probe.disable(true);
                debug_trace.logf("native_clear", "native_clear_probe_overflow", .{});
                if (try self.retainDeferredNativeClearProbeInput()) {
                    try self.finishNativeClearProbe(false);
                }
                try self.handleForwardedProbeInput(forwarded.slice());
            },
        }
    }

    fn collectNativeClearProbeFacts(self: *App) !void {
        switch (InputAppRuntime.pollCursorProbe(self, io_mod.milliTimestamp())) {
            .none => {},
            .probe_timed_out => {
                self.terminal_input_runtime.native_clear_probe.disable(true);
                debug_trace.logf("native_clear", "native_clear_probe_timeout", .{});
                if (!try self.retainDeferredNativeClearProbeInput()) {
                    debug_trace.logf("native_clear", "native_clear_probe_overflow", .{});
                    return;
                }
                try self.finishNativeClearProbe(false);
            },
            .late_window_expired => {
                self.terminal_input_runtime.native_clear_probe.finishLateResponse();
                debug_trace.logf("native_clear", "native_clear_probe_late_window_expired", .{});
            },
        }
    }

    /// The theme monitor decides on a report, a deadline, or a query by
    /// whether the terminal holds vouy's background, so it reads the committed
    /// shadow first (`tests/tla/theme/TerminalColors.tla` Observe), and so
    /// does a switch that writes its query at once
    /// (`app_render_runtime.zig` `watchTerminalMode`).
    pub fn noteOwnBackground(self: *App) void {
        const own_background = if (self.shell.shadow_vt) |shadow| shadow.default_background != null else false;
        self.terminal_input_runtime.terminal_theme_monitor.noteOwnBackground(own_background);
    }

    fn collectThemeFacts(self: *App) !void {
        const now_ms = io_mod.milliTimestamp();
        self.noteOwnBackground();
        InputAppRuntime.pollThemeMonitor(self, now_ms);
        // A theme another surface chose, or an edit to the active theme's
        // file, pins included.
        if (!self.sessionPickerOpenHoldsTheme()) app_theme_runtime.Runtime(App).collect(self, now_ms);

        // A configured light|dark pin (VOUY_THEME or the settings "theme" key)
        // locks the variant; keep owning protocol bytes (monitor started) but
        // never query or apply live theme updates. Custom theme files stay
        // live: updates re-resolve the theme pair.
        if (ui_render.themeInputLocked()) {
            _ = self.terminal_input_runtime.terminal_theme_monitor.takeSettledUpdate();
            return;
        }

        if (self.sessionPickerOpenHoldsTheme()) {
            self.terminal_input_runtime.terminal_theme_monitor.holdSettledUpdate("session_picker_open");
        } else if (self.terminal_input_runtime.terminal_theme_monitor.takeSettledUpdate()) |update| {
            debug_trace.logf("theme", "theme_update_settled light={s} rgb={s}", .{
                if (update.light) "true" else "false",
                if (update.rgb == null) "fallback" else "terminal",
            });
            try RenderAppRuntime.applyThemeUpdate(self, update.light, update.rgb);
        }
        if (RenderAppRuntime.themeWritesHeld(self)) return;
        if (self.terminal_input_runtime.terminal_theme_monitor.takeHeldSchemeRequest()) {
            // What a switch held during a paste or the probe, sent before the
            // read it left here, so the read's guess waits for the report.
            debug_trace.logf("theme", "theme_held_writes_sent", .{});
            self.terminal.enableThemeNotifications() catch |err| {
                debug_trace.logf("theme", "theme_notification_enable_failed err={s}", .{@errorName(err)});
            };
            self.terminal.requestThemeColorScheme() catch |err| {
                debug_trace.logf("theme", "theme_color_scheme_query_failed err={s}", .{@errorName(err)});
            };
        }
        if (self.terminal_input_runtime.terminal_theme_monitor.takeQueryRequest(now_ms)) |request| {
            debug_trace.logf("theme", "theme_query_requested kind={s}", .{@tagName(request)});
            const query_result = switch (request) {
                .response_fence => self.terminal.requestThemeResponseFence(),
                .background => self.terminal.requestThemeBackground(),
            };
            query_result catch |err| {
                self.terminal_input_runtime.terminal_theme_monitor.failQuery(now_ms);
                debug_trace.logf("theme", "theme_query_failed kind={s} err={s}", .{
                    @tagName(request),
                    @errorName(err),
                });
            };
        }
        if (self.terminal_input_runtime.terminal_theme_monitor.takeRearmRequest(now_ms)) {
            debug_trace.logf("theme", "theme_notifications_rearmed", .{});
            self.terminal.enableThemeNotifications() catch |err| {
                debug_trace.logf("theme", "theme_notification_enable_failed err={s}", .{@errorName(err)});
            };
            self.terminal.requestThemeColorScheme() catch |err| {
                debug_trace.logf("theme", "theme_color_scheme_query_failed err={s}", .{@errorName(err)});
            };
        }
    }

    fn collectBracketedPasteFacts(self: *App) void {
        if (!self.terminal_input_runtime.bracketed_paste_rearm.take(io_mod.milliTimestamp())) return;
        self.terminal.enableBracketedPaste(self.terminal_input_runtime.paste_events_enabled) catch |err| {
            debug_trace.logf("input", "bracketed_paste_rearm_failed err={s}", .{@errorName(err)});
        };
    }

    fn collectHiddenPendingSubmissionInContext(_: void, self: *App, agent: *agents.Agent) anyerror!void {
        InputSubmitRuntime.collectHiddenPendingSubmissionFacts(self, agent);
    }

    pub fn loopCollectFacts(ctx: *anyopaque) !void {
        const self: *App = @ptrCast(@alignCast(ctx));
        if (!try WorkerAppRuntime.authorizeInteractiveAdmission(self, self.screenAgent())) return;

        if (comptime !host_target.is_wasm) {
            if (self.file_index.joinThreadIfDone(std.heap.c_allocator)) {
                self.shell.render_requests.request(.footer);
            }
            switch (try self.pollSkillsRefresh()) {
                .none, .unchanged => {},
                .adopted, .failed => self.shell.render_requests.request(.footer),
            }
            try app_commands.Handlers(App).collectSkillsRefreshFacts(self, self.screenAgent());
            self.collectDraftSkillRefresh();
        }
        if (comptime host_profile.native_auth) {
            // Settle a deferred launch credential before admitting prompts.
            try AuthAppRuntime.collectStartupCredentialFacts(self);
            AuthAppRuntime.collectDeferredStartupInventory(self);
        }
        if (comptime host_profile.durable_sessions) {
            SessionAppRuntime.collectInterruptedTurnHint(self);
            SessionAppRuntime.renameRexSessionAfterFirstFrame(self);
            try SessionAppRuntime.pollPendingInputRestore(self, self.screenAgent());
        }
        // Before the submit facts: a held prompt starts with the settings the gate decided in this same tick (R2.1).
        try app_commands.Handlers(App).collectHookGateFacts(self);
        InputSubmitRuntime.collectPendingSubmissionFacts(self, self.screenAgent());
        // After the agent on screen, so a hidden prompt reads the credential that agent's check chose.
        try AgentsAppRuntime.visitHiddenWaitingPrompts(self, {}, collectHiddenPendingSubmissionInContext);
        try InputSubmitRuntime.collectLaunchPromptFacts(self, max_prompt_history);
        InputAppRuntime.collectFilePickerFacts(self, self.screenAgent());
        if (comptime !host_target.is_wasm) try InputAppRuntime.collectClipboardImageFacts(self);

        try self.collectThemeFacts();
        self.collectBracketedPasteFacts();
        if (comptime !host_target.is_wasm) try TerminalClipboardAppRuntime.collectFacts(self);

        if (comptime !host_target.is_wasm) {
            UpgradeAppRuntime.collectUpgradeFacts(self);
        }
        app_permission_runtime.Runtime(App).tick(
            self,
            app_permission_runtime.monotonicMillis(),
        );
        InstancesAppRuntime.syncRecord(self);
        if (comptime !host_target.is_wasm) {
            ControlAppRuntime.tick(self);
        }

        if (try self.model_cache.pollLoadTransition(self.input_runtime.edit_state.input.items)) {
            TokenPassCheckRuntime.observeCatalog(self);
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        // A launch's --model waits for its catalog before a session keeps it.
        if (try app_session_runtime.Runtime(App).settleLaunchPair(self, &self.main_agent)) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        for (self.child_agents.items) |child| {
            if (try app_session_runtime.Runtime(App).settleLaunchPair(self, &child.agent)) {
                RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
            }
        }
        if (try app_commands.Handlers(App).collectHeldModelQueryFacts(self, self.screenAgent())) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        if (try app_commands.Handlers(App).collectUsageDashboardFacts(self)) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        if (try app_commands.Handlers(App).collectInfoPanelFacts(self)) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        if (comptime !build_options.libvouy) try app_commands.Handlers(App).collectModFacts(self);
        try app_commands.Handlers(App).collectMcpHostFacts(self, self.screenAgent());
        try app_commands.Handlers(App).collectHookVerbFacts(self);
        try app_commands.Handlers(App).collectFolderTrustFacts(self);
        try app_commands.Handlers(App).collectTraceFacts(self);
        if (self.launch_completion.refresh(self.alloc, self.input_runtime.edit_state.input.items, io_mod.homeDir(), self.workspace_root, self.instances.seed.launchDefaults())) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        if (self.theme_catalog.collect(self.alloc, self.input_runtime.edit_state.input.items, @import("core/themes/themes.zig").markedValue())) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        try app_commands.Handlers(App).collectShellSnapshotFacts(self);
        try app_commands.Handlers(App).collectCreditsFacts(self);
        if (try TokenPassCheckRuntime.collect(self)) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        if (comptime host_profile.native_auth or host_profile.js_host_auth) {
            try AuthAppRuntime.collectProviderPreparationFacts(self, self.screenAgent());
            try AuthAppRuntime.collectSourceInventoryFacts(self, self.screenAgent());
            try AuthAppRuntime.collectSignInFacts(self, self.screenAgent());
        }
        if (comptime host_profile.native_auth) {
            try AuthAppRuntime.collectApiKeySaveFacts(self, self.screenAgent());
            try AuthAppRuntime.collectRemoteRevocationFacts(self);
            try AuthAppRuntime.collectTeamListFacts(self);
        }
        try self.processNextCooperativePrompt(self.screenAgent());

        const cols_before_resize = self.shell.layout.cols;
        if (self.terminal_input_runtime.native_clear_probe.active() or
            self.terminal_input_runtime.native_clear_probe.awaitingLateResponse())
        {
            try self.collectNativeClearProbeFacts();
        } else {
            shell_runtime.collectResizeFacts(
                self.terminal,
                &self.shell,
                &self.metrics,
                &self.terminal_input_runtime.terminal_cursor_probe,
                &resize_interlock,
                footer_rows,
                resize_debounce_ms,
                !InputAppRuntime.terminalPasteActive(self) and !self.auth.apiKeyEntryActive(),
            ) catch |err| {
                // A size vouy cannot read or draw before the first frame keeps
                // the launch layout; after it, `handleInvalidResize` holds frames.
                if (!ui_terminal.isInvalidLayoutError(err)) return err;
            };
        }
        // Terminal width changed with the modal open, so the footer
        // panel needs to re-wrap labels and descriptions.
        if (self.screenAgent().question_prompt.isActive() and cols_before_resize != self.shell.layout.cols) {
            self.shell.render_requests.request(.modal);
        }
        if (cols_before_resize != self.shell.layout.cols) {
            self.input_runtime.vertical_navigation.reset();
        }

        if (comptime !host_target.is_wasm) {
            try SessionAppRuntime.pollSessionPicker(self, self.screenAgent());
            if (try AgentsAppRuntime.pollSessionTitles(self)) {
                RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
            }
            // A parent's `close` leaves its subagent's agent for the loop to drop.
            const dropped = AgentsAppRuntime.dropClosedSubagents(self) catch |err| blk: {
                debug_trace.logf("host", "closed subagents not dropped err={s}", .{@errorName(err)});
                break :blk false;
            };
            if (dropped) RenderAppRuntime.requestActiveSurfaceFrame(self, .footer);
        }
        if (self.shell.transcript_archive_request) |back| {
            // A Ctrl+O page needs an older compaction cycle from the log,
            // which a background thread reads.
            SessionAppRuntime.loadTranscriptArchive(self, self.screenAgent(), back) catch |err| {
                debug_trace.logf("full_transcript_cache", "archive_load_failed back={d} err={s}", .{ back, @errorName(err) });
                if (err == error.TranscriptArchiveDamaged) self.shell.damageTranscriptArchive() else self.shell.failTranscriptArchive();
                RenderAppRuntime.requestActiveSurfaceFrame(self, .modal);
            };
        }
        const archive_installed = SessionAppRuntime.pollTranscriptArchive(self, self.screenAgent()) catch |err| blk: {
            debug_trace.logf("full_transcript_cache", "archive_load_failed err={s}", .{@errorName(err)});
            if (err == error.TranscriptArchiveDamaged) self.shell.damageTranscriptArchive() else self.shell.failTranscriptArchive();
            break :blk true;
        };
        if (archive_installed and self.shell.fullTranscriptActive()) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .modal);
        }
        try self.shell.prewarmFullTranscriptPage(
            self.fullTranscriptSidecarCapability(self.screenAgent()),
            self.fullTranscriptDiffResolver(),
        );
        if (try self.shell.pollFullTranscriptPageLoad()) {
            RenderAppRuntime.requestActiveSurfaceFrame(self, .modal);
        }
        if (!self.shell.fullTranscriptActive() and
            self.shell.takeReadyFullTranscriptOpen() and
            self.terminal.alternate_screen_owner == .none and
            !self.screenAgent().approval_prompt.isActive())
        {
            try app_lifecycle.openFullTranscript(
                self.alloc,
                &self.terminal,
                &self.shell,
                &self.metrics,
            );
            debug_trace.logf(
                "full_transcript",
                "depth_transition from=inline to=full route=root trigger=ctrl_o",
                .{},
            );
            RenderAppRuntime.requestActiveSurfaceFrame(self, .modal);
        }
        if (self.shell.takeFullTranscriptPreparationFailure()) {
            if (self.shell.fullTranscriptActive()) {
                try app_lifecycle.closeFullTranscript(
                    self.alloc,
                    &self.terminal,
                    &self.shell,
                    &self.metrics,
                );
            }
            try self.writeDomainNotice(.{
                .topic = "transcript",
                .tone = .@"error",
                .body = "Full transcript preparation failed. The reader was closed instead of showing stale content.",
            }, true);
        }
        const input_now_ms = io_mod.milliTimestamp();
        try InputAppRuntime.expireTerminalInputGestures(self, self.screenAgent(), input_now_ms);
        try InputAppRuntime.endStalledContinuation(self, self.screenAgent(), input_now_ms);
        const terminal_input = InputAppRuntime.flushQuietTerminalAction(self, input_now_ms, input_escape_timeout_ms);
        try self.routeTerminalInputIngress(terminal_input);
        // Posts go first, before any agent's events, the shown one's too. A
        // message carries who started the turn that sent it
        // (`messageStartedBy`), so it stays right when that turn's end is
        // handled first.
        AgentsAppRuntime.takePosts(self);
        if (comptime !host_target.is_wasm) {
            if (self.monitor_enabled) MonitorAppRuntime.tick(self);
        }
        try tickAgentInContext({}, self, self.screenAgent());
        // Every other agent keeps working while it is hidden, each handled in
        // its own context.
        try AgentsAppRuntime.tickChildren(self, {}, tickAgentInContext);
        AgentsAppRuntime.noteFinishedTurns(self);
        self.releaseHeldNotifications();
        AgentsAppRuntime.settleChildRuns(self);
        AgentsAppRuntime.settleLentQuestion(self);
        AgentsAppRuntime.settleModelChoiceTarget(self);
        AgentsAppRuntime.settleLentWaitCard(self);
        AgentsAppRuntime.lendPrompt(self);
        AgentsAppRuntime.reportSubagentStatus(self);
        HerdrAppRuntime.reconcile(self);
        SessionAppRuntime.reportProgramResume(self);
        SessionAppRuntime.noticeRexRule(self);
        // Last: a picker that ended with no key, such as one whose agent
        // closed (`settleModelChoiceTarget`), gave its draft back above.
        self.syncSkillListToGivenBackDraft();
    }

    /// Gives a subagent's question lent to main's prompt back to it, before
    /// main's own question or session change takes the prompt.
    pub fn returnLentQuestion(self: *App) void {
        _ = AgentsAppRuntime.returnQuestion(self);
    }

    /// Gives the wait card a view holds back to its subagent, before a menu,
    /// the alternate screen or another screen takes the footer.
    pub fn returnLentWaitCard(self: *App) void {
        _ = AgentsAppRuntime.returnWaitCard(self);
    }

    /// Whether the view on screen shows a wait card.
    pub fn waitCardShows(self: *const App) bool {
        return self.wait_card_lender != null;
    }

    /// The open agent at address `key`, or null once it closed.
    pub fn openAgentAt(self: *App, key: usize) ?*agents.Agent {
        return AgentsAppRuntime.openAgentAt(self, key);
    }

    /// Whether `agent`'s request waits for the person right now, which is when
    /// a picker's choice for it continues that request.
    pub fn requestWaitsForUser(self: *App, agent: *agents.Agent) bool {
        return AgentsAppRuntime.agentRequestWaitsForUser(self, agent);
    }

    /// Runs the choice the person pressed on the card, in the context of the
    /// subagent that waits. False when no card shows.
    pub fn answerWaitCard(self: *App, choice: wait_card.Choice) !bool {
        return AgentsAppRuntime.answerWaitCard(self, choice);
    }

    /// Opens the model picker for `agent`, so a subagent's wait changes its
    /// own model from the view the person is on.
    pub fn openModelPickerFor(self: *App, agent: *agents.Agent) !void {
        try input_completion_runtime.CompletionRuntime(App).openModelPickerForAgent(self, agent, "card_model_picker");
    }

    /// Tells main that a subagent's question prompt waits for the person, with
    /// the fixed reason of its source and none of its text.
    pub fn noteChildQuestionPrompt(self: *App, agent: *agents.Agent, source: worker_runtime.QuestionPromptSource) void {
        AgentsAppRuntime.noteChildQuestionPrompt(self, agent, source);
    }

    /// Whether `agent`'s own wait is for a sign-in, hidden or on screen.
    pub fn agentWaitsForSignIn(self: *App, agent: *agents.Agent) bool {
        return AgentsAppRuntime.agentWaitsForSignIn(self, agent);
    }

    /// `agent`'s fast mode, and the setter the model picker uses so a
    /// subagent's choice never changes the screen's mode.
    pub fn fastModeOf(self: *App, agent: *const agents.Agent) bool {
        return AgentsAppRuntime.fastModeOf(self, agent);
    }

    pub fn setFastModeFor(self: *App, agent: *agents.Agent, enabled: bool) void {
        AgentsAppRuntime.setFastModeFor(self, agent, enabled);
    }

    /// True while main's prompt holds a subagent's question.
    pub fn questionLentToMain(self: *const App) bool {
        return self.question_lender != null;
    }

    /// Runs an answer or cancel of the question on main's screen in the
    /// context of the subagent that asked it. False for main's own question.
    pub fn answerLentQuestion(self: *App, comptime body: fn (*App, *agents.Agent) anyerror!void) !bool {
        return AgentsAppRuntime.answerLentQuestion(self, body);
    }

    /// Readies the subagent on screen, if any, for a turn the user starts
    /// there, which then runs as main's does. True when it admitted one.
    pub fn prepareSubagentOnScreen(self: *App, agent: *agents.Agent) !bool {
        return AgentsAppRuntime.prepareOwnTurn(self, agent);
    }

    /// Opens the work for the turn `prepareSubagentOnScreen` admitted, once
    /// the user's text is queued.
    pub fn openSubagentTurnWork(self: *App, prompt_turn_id: ?u64) void {
        AgentsAppRuntime.openOwnTurnWork(self, prompt_turn_id);
    }

    /// `/launch`: another instance on the host, shown.
    pub fn launchInstance(self: *App, profile_name: ?[]const u8) !void {
        try InstancesAppRuntime.launchAndShow(self, profile_name);
    }

    /// `/fork` while `from`'s turn waits for a sign-in: fork `fork_id` of
    /// `source_id` opens in another instance, in `from`'s profile, and shows
    /// with the sign-in still open (`SessionAppRuntime.forkBeforeSelectedPrompt`).
    pub fn openForkInInstance(self: *App, from: *agents.Agent, fork_id: []const u8, source_id: []const u8) !void {
        const child = try InstancesAppRuntime.launchFork(self, from, fork_id, source_id, from.profile.profile.name);
        try AgentsAppRuntime.showKeepingSignIn(self, child);
    }

    /// The instances startup was asked for after the first one.
    pub fn launchStartupInstances(self: *App) void {
        InstancesAppRuntime.launchStartupInstances(self);
    }

    /// `/close`: the instance on screen and its subagents.
    pub fn closeInstanceOnScreen(self: *App) !void {
        try InstancesAppRuntime.closeOnScreen(self);
    }

    /// ↓, Ctrl+X, and `/agents`: opens the agent list in place of any other
    /// footer menu or panel.
    pub fn openAgentsMenu(self: *App) !void {
        // The list may show another instance, and a hidden one is never
        // polled, so the session picker closes too
        // (`tests/tla/session_picker/SessionOpen.tla` SwitchAway).
        app_commands.Handlers(App).closeFooterMenus(self);
        try AgentsAppRuntime.openMenu(self);
    }

    /// Closes the menus that hold `agent`'s composer and set its draft aside
    /// in the input runtime, its session picker and the open its row runs
    /// too, and the panels a typed command opens
    /// (`app_commands.closeComposerMenusOf`).
    pub fn closeComposerMenusOf(self: *App, agent: *agents.Agent, reason: []const u8) void {
        app_commands.Handlers(App).closeComposerMenusOf(self, agent, reason);
    }

    /// Closes the footer menus and panels of `agent`, which leaves the
    /// screen, but the agent list (`app_commands.closeFooterMenusForSwitch`).
    pub fn closeFooterMenusForSwitch(self: *App, agent: *agents.Agent) void {
        app_commands.Handlers(App).closeFooterMenusForSwitch(self, agent);
    }

    /// An agent switch closes the sign-in picker and the `/provider` key
    /// field (`input_completion_runtime.closeAuthForScreenChange`).
    pub fn closeAuthForScreenChange(self: *App) void {
        input_completion_runtime.CompletionRuntime(App).closeAuthForScreenChange(self);
    }

    /// The `$` skill list follows the draft that came into the composer.
    pub fn syncSkillListToDraft(self: *App) void {
        InputAppRuntime.syncSkillListToDraft(self);
    }

    /// The `$` skill list follows a draft a menu gave back.
    pub fn syncSkillListToGivenBackDraft(self: *App) void {
        InputAppRuntime.syncSkillListToGivenBackDraft(self);
    }

    /// The auth picker takes the footer and Enter on the instance on screen,
    /// whichever request or command opened it.
    fn closeComposerMenusForAuthPicker(context: *anyopaque) void {
        const self: *App = @ptrCast(@alignCast(context));
        self.closeComposerMenusOf(if (self.agent_on_screen) |child| &child.agent else &self.main_agent, "auth_picker_opened");
    }

    pub fn closeAgentsMenu(self: *App) void {
        _ = AgentsAppRuntime.closeMenu(self);
    }

    /// The instance list as the footer draws it now.
    pub fn agentsMenuProjection(self: *App) render_input.AgentsMenuProjection {
        return AgentsAppRuntime.menuProjection(self);
    }

    /// Applies profile `name` to instance `agent`.
    pub fn applyInstanceProfile(self: *App, agent: *agents.Agent, name: []const u8) !void {
        if (comptime host_profile.tools) {
            try ProfileAppRuntime.applyProfile(self, agent, name, builtin_context.prompt_policy.system_prompt, builtin_tools.advertisement_set);
            try ProfileAppRuntime.reportProfile(self, agent, "instance");
        }
    }

    /// Puts the first instance in profile `name` after startup, as
    /// `--profile` would have: its tools, prompt, and permission mode.
    pub fn applyFirstInstanceProfile(self: *App, name: []const u8) !void {
        if (comptime host_profile.tools) {
            try ProfileAppRuntime.applyLaunchProfile(self, name, builtin_context.prompt_policy.system_prompt, builtin_tools.advertisement_set);
            try ProfileAppRuntime.applyLaunchMode(self);
        }
    }

    /// Instance `agent`'s permission mode: its profile's own, else `parent`.
    /// A mode the launch named wins for the launch's own instances, as for
    /// the first (`applyLaunchMode`), but not for a `/launch <name>`.
    pub fn instanceProfileMode(self: *App, agent: *agents.Agent, parent: PermissionMode, starter: app_instances_runtime.Starter) PermissionMode {
        const profile_mode = ProfileAppRuntime.profileMode(agent, "instance", parent);
        return switch (starter) {
            .startup => ProfileAppRuntime.launchModeOver(self, profile_mode),
            .later_launch => profile_mode,
        };
    }

    /// The footer's agent indicator, such as "vouy 2/3 ↓".
    pub fn footerAgentLabel(self: *App) []const u8 {
        return AgentsAppRuntime.footerIndicator(self);
    }

    /// True while a subagent, not an instance, is on screen.
    pub fn subagentOnScreen(self: *const App) bool {
        const on_screen = self.agent_on_screen orelse return false;
        return on_screen.agent.role == .subagent;
    }

    /// The instance a notice on a subagent's screen points back to.
    pub fn subagentHome(self: *App, name_buf: []u8) ?AgentsAppRuntime.Home {
        return AgentsAppRuntime.homeOfScreen(self, name_buf);
    }

    /// The trace name of the agent on screen: `main` or the subagent's id.
    pub fn screenAgentId(self: *const App) []const u8 {
        return if (self.agent_on_screen) |child| child.id else "main";
    }

    /// The session id of subagent `agent`, or null for an instance.
    pub fn subagentIdOf(self: *App, agent: *const agents.Agent) ?[]const u8 {
        if (agent.role != .subagent) return null;
        for (self.child_agents.items) |child| {
            if (&child.agent == agent) return child.id;
        }
        return null;
    }

    /// Notes that subagent `agent`'s approval or question just showed, so
    /// the instance's screen shows its tree's prompts oldest first.
    pub fn notePromptAsked(self: *App, agent: *const agents.Agent, kind: AgentsAppRuntime.PromptKind) void {
        AgentsAppRuntime.notePromptAsked(self, agent, kind);
    }

    /// The person answered a subagent's request on its own screen, so its
    /// registry binding goes with it and main's later answer reads that it no
    /// longer waits.
    pub fn withdrawAnsweredApproval(self: *App, agent: *agents.Agent) void {
        AgentsAppRuntime.withdrawAnsweredApproval(self, agent);
    }

    /// Whether `agent` keeps its approval prompt this pass,
    /// because an approval is lent between main and a subagent.
    pub fn keepLentApproval(self: *App, agent: *agents.Agent, pending: ?permission_request.PermissionRequest) bool {
        return AgentsAppRuntime.keepLentApproval(self, agent, pending);
    }

    /// The id of the subagent whose approval main's prompt shows, while main
    /// is on screen, or null for main's own.
    pub fn lentApproval(self: *App) ?[]const u8 {
        const child = AgentsAppRuntime.lentApproval(self, self.screenAgent()) orelse return null;
        return child.id;
    }

    /// The worker that owns the approval on screen: the subagent's while its
    /// request is lent to that screen, else the screen agent's own.
    pub fn approvalWorker(self: *App, agent: *agents.Agent) *WorkerRuntime {
        return AgentsAppRuntime.approvalWorker(self, agent);
    }

    /// Runs a cancel of the approval on main's screen in the context of the
    /// subagent it came from. False for main's own approval.
    pub fn answerLentApproval(self: *App, agent: *agents.Agent, comptime body: fn (*App, *agents.Agent) anyerror!void) !bool {
        return AgentsAppRuntime.answerLentApproval(self, agent, body);
    }

    pub fn subagentDisplayName(self: *App, id: []const u8) []const u8 {
        const child = AgentsAppRuntime.findChild(self, id) orelse return id;
        return child.displayName();
    }

    /// The view's name for `agent`, for a notice about a subagent's own
    /// change made from another view.
    pub fn agentNameOf(self: *App, agent: *const agents.Agent) []const u8 {
        return AgentsAppRuntime.agentNameOf(self, agent);
    }

    /// The footer note for a hidden agent waiting on the user.
    pub fn hiddenAgentWaitingNote(self: *App, buf: []u8) []const u8 {
        return AgentsAppRuntime.waitingNote(self, buf);
    }

    /// The footer note for hidden subagents working, such as
    /// "1 subagent working".
    pub fn hiddenAgentWorkingNote(self: *App, buf: []u8) []const u8 {
        return AgentsAppRuntime.workingNote(self, buf);
    }

    /// The activity row while the agent on screen waits on its subagents.
    pub fn subagentWaitStatus(self: *App) app_agents_runtime.SubagentWait {
        return AgentsAppRuntime.subagentWaitStatus(self);
    }

    /// How many subagents the agent on screen waits on while idle.
    pub fn subagentWaitCount(self: *App) usize {
        return AgentsAppRuntime.subagentWaitCount(self);
    }

    fn tickAgentWorkerOnce(
        self: *App,
        agent: *agents.Agent,
        handlers: app_worker_runtime.WorkerEventHandlers,
    ) anyerror!void {
        if (comptime host_target.is_wasm) {
            try WorkerAppRuntime.tick(self, agent, handlers);
        } else {
            // Past the budget the drain puts the rest back, so the loop reads
            // keys and paints before applying them.
            try WorkerAppRuntime.tickWithinBudget(self, agent, handlers, app_worker_runtime.interactive_drain_budget_ns);
        }
    }

    /// Handles the events and paced text of the agent in context.
    fn tickAgentInContext(_: void, self: *App, agent: *agents.Agent) anyerror!void {
        // An agent's session can start while another's transcript is on
        // screen; its transcript window starts the first time its own is.
        SessionAppRuntime.ensureTranscriptWindow(self, agent);
        const was_paused_by_prompt = app_callbacks.Bindings(App).pacerPausedByPrompt(self, agent);
        const handlers = app_callbacks.Bindings(App).workerEventHandlers(agent);
        AgentAppRuntime.serviceMcpCallBuilds(self, agent, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
        try tickAgentWorkerOnce(self, agent, handlers);
        const now_paused_by_prompt = app_callbacks.Bindings(App).pacerPausedByPrompt(self, agent);
        if (!was_paused_by_prompt and now_paused_by_prompt and agent.worker.hasPendingEvents()) {
            try tickAgentWorkerOnce(self, agent, handlers);
        }
        const now_ns = io_mod.nanoTimestamp();
        if (!now_paused_by_prompt) {
            try self.pacer.tick(self.alloc, now_ns, self.pacerCallbacks());
        } else {
            self.pacer.pause(now_ns);
        }
    }

    pub fn loopCommitFrame(ctx: *anyopaque) !void {
        const self: *App = @ptrCast(@alignCast(ctx));
        defer SessionAppRuntime.finishDeferredSessionInputReplay(self, self.screenAgent());
        if (!try WorkerAppRuntime.authorizeInteractiveAdmission(self, self.screenAgent())) return;
        if (self.terminal_input_runtime.native_clear_probe.active()) return;
        _ = self.admitPendingResizeSignal("post_input");
        InputAppRuntime.prepareFilePicker(self, self.screenAgent());
        if (comptime !host_target.is_wasm) {
            if (self.shell.sessionScrollbackHandoffPending()) {
                try SessionAppRuntime.settlePendingLiveSessionTransition(self, self.screenAgent());
                if (self.shell.sessionScrollbackHandoffPending()) return;
            }
        }
        _ = try InputAppRuntime.flushDeferredSessionInput(self, input_limits, max_prompt_history);
        if (self.should_exit) return;
        if (!InputAppRuntime.holdFrameForFileListing(self, self.screenAgent(), app_permission_runtime.monotonicMillis())) try self.flushRequestedFrame();
        if (comptime !host_target.is_wasm) {
            try SessionAppRuntime.settlePendingLiveSessionTransition(self, self.screenAgent());
            if (try InputAppRuntime.flushDeferredSessionInput(self, input_limits, max_prompt_history)) try self.flushRequestedFrame();
        }
    }

    pub fn admitPendingApprovalResize(self: *App) bool {
        return self.admitPendingResizeSignal("approval_input");
    }

    pub fn claimApprovalAffirmative(_: *App) bool {
        return resize_interlock.claimAffirmative();
    }

    pub fn releaseApprovalAffirmative(_: *App) void {
        resize_interlock.releaseAffirmative();
    }

    pub fn admitPendingResizeSignal(self: *App, source: []const u8) bool {
        return shell_runtime.admitResizeSignal(
            &self.shell,
            &resize_interlock,
            io_mod.milliTimestamp(),
            resize_debounce_ms,
            source,
        );
    }

    fn handleCursorDeferredInputByte(self: *App, byte: u8) !void {
        if (self.terminal_input_runtime.native_clear_probe.active()) {
            if (self.terminal_input_runtime.native_clear_probe.canRetainBytes(1)) {
                try self.terminal_input_runtime.native_clear_probe.retainBytes(self.alloc, &.{byte});
                return;
            }

            _ = self.terminal_input_runtime.terminal_cursor_probe.expire(io_mod.milliTimestamp());
            self.terminal_input_runtime.native_clear_probe.disable(true);
            debug_trace.logf("native_clear", "native_clear_probe_overflow", .{});
            try self.finishNativeClearProbe(false);
        }
        try self.handleTerminalInputByte(byte);
    }

    fn routeActivePasteTransportByte(self: *App, byte: u8) !bool {
        return InputAppRuntime.routeActivePasteIngressByteWithLimits(
            self,
            byte,
            input_limits,
            max_prompt_history,
        );
    }

    fn handleAfterThemeMonitorByte(self: *App, byte: u8) !void {
        if (try self.routeActivePasteTransportByte(byte)) return;
        if (!self.terminal_input_runtime.terminal_cursor_probe.interceptsInput()) {
            if (try self.beginNativeClearProbe(byte)) return;
            try self.handleTerminalInputByte(byte);
            return;
        }

        if (self.terminal_input_runtime.native_clear_probe.active()) {
            try self.handleNativeClearProbeInput(byte);
            return;
        }

        self.terminal_input_runtime.terminal_cursor_probe.noteInputActivity(io_mod.milliTimestamp());
        switch (self.terminal_input_runtime.terminal_cursor_probe.feed(byte)) {
            .pending => {},
            .position => |position| {
                shell_runtime.completeResizeCursorProbe(&self.shell, position);
            },
            .late_response => {
                if (self.terminal_input_runtime.native_clear_probe.awaitingLateResponse()) {
                    self.terminal_input_runtime.native_clear_probe.finishLateResponse();
                    debug_trace.logf("native_clear", "native_clear_probe_late_response_discarded", .{});
                } else {
                    debug_trace.logf("resize", "cursor_measure_late_response_discarded", .{});
                }
            },
            .forward => |forwarded| try self.handleForwardedProbeInput(forwarded.slice()),
        }
    }

    /// Handles the bytes a cursor probe forwards, and traces the rest once
    /// one of them ends vouy.
    fn handleForwardedProbeInput(self: *App, batch: []const u8) !void {
        for (batch, 0..) |byte, index| {
            try self.handleTerminalInputByte(byte);
            if (self.should_exit) {
                traceForwardedDropAfterExit("cursor probe", batch.len - index - 1);
                return;
            }
        }
    }

    /// Once a forwarded byte ends vouy, the rest of its batch is never
    /// handled: traces how many, never the bytes.
    fn traceForwardedDropAfterExit(comptime reader: []const u8, dropped: usize) void {
        if (dropped > 0) debug_trace.logf(
            "input",
            reader ++ " forwarded input dropped bytes={d} reason=quit",
            .{dropped},
        );
    }

    fn handleThemeMonitorByte(self: *App, byte: u8) !void {
        const now_ms = io_mod.milliTimestamp();
        const monitor = &self.terminal_input_runtime.terminal_theme_monitor;
        if (comptime !host_target.is_wasm) {
            monitor.expectClipboardReply(self.terminal_input_runtime.terminal_clipboard_reader.pending());
        }
        self.noteOwnBackground();
        switch (monitor.feed(byte, now_ms)) {
            .pending, .consumed => {},
            // The WebAssembly hosts never ask for the clipboard.
            .clipboard_packet => if (comptime !host_target.is_wasm) {
                self.terminal_input_runtime.terminal_clipboard_reader.beginPacket(self.alloc, now_ms);
            },
            .clipboard_mode => |support| if (comptime !host_target.is_wasm) {
                self.terminal_input_runtime.terminal_clipboard_reader.noteModeReport(self.alloc, support, now_ms);
            },
            .forward => |forwarded| {
                const batch = forwarded.slice();
                for (batch, 0..) |forwarded_byte, index| {
                    try self.handleAfterThemeMonitorByte(forwarded_byte);
                    if (self.should_exit) {
                        traceForwardedDropAfterExit("theme monitor", batch.len - index - 1);
                        return;
                    }
                }
            },
        }
    }

    pub fn loopHandleByte(ctx: *anyopaque, byte: u8) !void {
        const self: *App = @ptrCast(@alignCast(ctx));
        if (!try WorkerAppRuntime.authorizeInteractiveAdmission(self, self.screenAgent())) return;
        const deferred_source = self.terminal_input_runtime.consumeDeferredTerminalInputDispatch();

        if (deferred_source) |source| {
            switch (source) {
                .cursor_probe => {
                    if (try self.routeActivePasteTransportByte(byte)) return;
                    try self.handleCursorDeferredInputByte(byte);
                },
                .theme_monitor => try self.handleAfterThemeMonitorByte(byte),
            }
            return;
        }

        // A clipboard reply takes its bytes before anything else, so none of
        // it reaches the composer. A byte it declines is ordinary input.
        const clipboard_reader = &self.terminal_input_runtime.terminal_clipboard_reader;
        if (comptime !host_target.is_wasm) {
            if (clipboard_reader.ownsInput() and clipboard_reader.feedOwnedByte(
                self.alloc,
                byte,
                io_mod.milliTimestamp(),
            )) return;
        }

        switch (ui_input.terminalInputOwner(
            &self.terminal_input_runtime.terminal_theme_monitor,
            InputAppRuntime.terminalPasteActive(self),
        )) {
            .theme_monitor => {
                try self.handleThemeMonitorByte(byte);
                return;
            },
            .paste => {
                const routed = try self.routeActivePasteTransportByte(byte);
                std.debug.assert(routed);
                return;
            },
            .vouy_input => {},
        }

        if (self.terminal_input_runtime.terminal_theme_monitor.enabled) {
            try self.handleThemeMonitorByte(byte);
            return;
        }
        try self.handleAfterThemeMonitorByte(byte);
    }

    pub fn loopSettleInputDeliveryEpoch(ctx: *anyopaque) !void {
        const self: *App = @ptrCast(@alignCast(ctx));
        try self.terminal_input_runtime.markDeferredSessionDeliveryEpoch(self.alloc);
        defer self.terminal_input_runtime.noteDeliverySettled();
        if (!InputAppRuntime.terminalPasteActive(self)) return;
        try InputAppRuntime.settleTerminalPasteDeliveryEpochWithLimits(
            self,
            self.screenAgent(),
            input_limits,
        );
    }

    pub fn loopNextCollectedByte(ctx: *anyopaque) ?u8 {
        const self: *App = @ptrCast(@alignCast(ctx));
        return self.terminal_input_runtime.takeDeferredTerminalInputByte();
    }

    /// Whether the collected byte just handled was read at launch at the end
    /// of a delivery, so the loop settles it, as after a read.
    pub fn loopCollectedDeliveryEnded(ctx: *anyopaque) bool {
        const self: *App = @ptrCast(@alignCast(ctx));
        return self.terminal_input_runtime.takeLaunchDeliveryEnd();
    }
};

comptime {
    if (!builtin.is_test and !host_target.is_wasm and !@hasDecl(@import("root"), "vouy_embedded")) {
        @export(&main, .{ .name = "main" });
    }
}

pub fn runWasmTerminal(init: std.process.Init) !void {
    if (comptime !host_target.is_wasm or build_options.wasm_surface != .term) {
        @compileError("runWasmTerminal requires -Dwasm-surface=term");
    }
    io_mod.setIo(init.io);
    io_mod.setEnvironMap(init.environ_map);
    const alloc = std.heap.c_allocator;
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, alloc);
    defer args.deinit();
    _ = args.skip();
    var cli_args: std.ArrayList([:0]const u8) = .empty;
    defer cli_args.deinit(alloc);
    while (args.next()) |arg| try cli_args.append(alloc, arg);

    const parsed = try cli_surface.parseInteractiveLaunch(
        alloc,
        cli_args.items,
        builtin_commands.topLevelRegistry(),
    );
    var launch = switch (parsed) {
        .interactive => |value| value,
        .noninteractive => |value| {
            var noninteractive = value;
            defer noninteractive.deinit(alloc);
            return error.WasmTerminalInteractiveLaunchRequired;
        },
    };
    defer launch.deinit(alloc);
    if (launch.requested_resume) |*target| {
        if (try cli_surface.resolveResumeFolder(alloc, target)) |_| return error.WasmTerminalResumeFolderRefused;
    }
    const outcome = try app_entry_runtime.runInteractiveCooperative(App, alloc, &launch, .local);
    switch (outcome) {
        .returned => {},
        .exit => |code| if (code != 0) return error.WasmTerminalExited,
    }
}

pub fn main(c_argc: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) callconv(.c) c_int {
    // First, so a key fd is never readable by another process while vouy starts.
    app_control_runtime.protectBeforeStart(c_argc, c_argv);
    // vouy exports its own C main, so Zig's start code does not set up the signal stack or the segfault handler.
    std.Thread.maybeAttachSignalStack();
    std.debug.maybeEnableSegfaultHandler();
    io_mod.reserveClosedStandardStreams();
    mainC(c_argc, c_argv, c_envp) catch return 1;
    return 0;
}

fn mainC(c_argc_in: c_int, c_argv: [*][*:0]c_char, c_envp: [*:null]?[*:0]c_char) !void {
    if (comptime builtin.os.tag == .windows) @import("core/shared/winproc.zig").killChildrenOnExit();
    // Before any mode reads the environment or starts a program, so none inherits the terminal's token.
    ui_program_resume.takeToken(c_envp);
    if (c_argc_in > 0) ui_program_resume.rememberProgramName(c_argv[0]);
    var c_argc = c_argc_in;
    const lang_flag = takeLangFlag(&c_argc, c_argv);
    const raw_args = rawArgs(c_argc, c_argv);
    const raw_env: RawEnviron = @ptrCast(c_envp);
    // The built-in remote runner comes first (spec L4): no settings, update check, sessions, MCP or terminal setup.
    if (isBuiltinRunnerInvocation(raw_args)) runBuiltinRunner(raw_args, raw_env);
    // Before any mode runs, since terminal helpers write under vouy's folder too.
    try useVouyHomeFromEnv(raw_env);

    if (mcp_owner.isModeRaw(raw_args)) {
        io_mod.setRawEnviron(raw_env);
        const process_args = argsFromRaw(raw_args);
        var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
        defer threaded.deinit();
        io_mod.setIo(threaded.io());
        // The servers run here now, so a session's trace asks this process
        // for them; it starts in the session's directory.
        debug_trace.configureFromEnv(processAllocator(), ".");
        // The owner's build is the session's: it names its socket and lock
        // from this binary and the environment the session gave it.
        try mcp_owner.run(processAllocator(), std.mem.sliceTo(raw_args[2], 0), build_options.app_version);
        return;
    }

    if (comptime terminal_native_session.isSupported()) {
        if (terminal_native_session.isControlModeRaw(raw_args)) {
            io_mod.setRawEnviron(raw_env);
            const process_args = argsFromRaw(raw_args);
            var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
            defer threaded.deinit();
            io_mod.setIo(threaded.io());
            try terminal_native_session.runControlMarker(raw_args);
            return;
        }
        if (terminal_native_session.isLauncherModeRaw(raw_args)) {
            io_mod.setRawEnviron(raw_env);
            const process_args = argsFromRaw(raw_args);
            var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
            defer threaded.deinit();
            io_mod.setIo(threaded.io());
            try terminal_native_session.runLauncher(processAllocator());
            return;
        }
    }

    if (shouldRunBenchmarkNoArgRaw(raw_args, raw_env)) {
        switch (cli_surface.parse(builtin_commands.top_level_registry, &.{})) {
            .interactive => exitFast(0),
            else => exitFast(1),
        }
    }

    i18n.setActive(resolveLocale(lang_flag, raw_env));

    var cli_arg_buf: [64][:0]const u8 = undefined;
    const cli_args = if (raw_args.len <= 1) &.{} else try cliArgsFromRaw(raw_args, &cli_arg_buf);
    if (command_runner.isForegroundSessionInvocation(cli_args)) {
        io_mod.setRawEnviron(raw_env);
        const process_args = argsFromRaw(raw_args);
        var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
        defer threaded.deinit();
        io_mod.setIo(threaded.io());
        try command_runner.runForegroundSessionBootstrap(cli_args);
        return;
    }
    if (cli_args.len > 0 and std.mem.eql(u8, cli_args[0], "tides")) {
        io_mod.setRawEnviron(raw_env);
        const process_args = argsFromRaw(raw_args);
        var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
        defer threaded.deinit();
        io_mod.setIo(threaded.io());
        const code = try tides_cli.run(processAllocator(), cli_args[1..]);
        if (code != 0) exitFast(code);
        return;
    }
    if (cli_args.len > 0 and std.mem.eql(u8, cli_args[0], "crew")) {
        io_mod.setRawEnviron(raw_env);
        const process_args = argsFromRaw(raw_args);
        var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
        defer threaded.deinit();
        io_mod.setIo(threaded.io());
        const code = try crew_cli.run(processAllocator(), cli_args[1..]);
        if (code != 0) exitFast(code);
        return;
    }
    // `vouy glide mcp`: the Glide desktop engine as an MCP server on stdio.
    if (cli_args.len > 0 and std.mem.eql(u8, cli_args[0], "glide")) {
        io_mod.setRawEnviron(raw_env);
        const process_args = argsFromRaw(raw_args);
        var threaded = std.Io.Threaded.init(processAllocator(), processIoOptions(process_args, environBlockFromRaw(raw_env)));
        defer threaded.deinit();
        io_mod.setIo(threaded.io());
        const code = glide_mcp.cli(processAllocator(), threaded.io(), cli_args[1..]);
        if (code != 0) exitFast(code);
        return;
    }
    if (cli_args.len > 0 and isTopLevelHelp(cli_args)) {
        try writeTopLevelHelpFast(raw_env);
        exitFast(0);
    }
    try runNonBenchmark(raw_args, raw_env, cli_args);
}

/// Takes every `--lang <code>` and `--lang=<code>` before a `--` out of the
/// arguments, so no command parser sees them, and returns the last code.
fn takeLangFlag(c_argc: *c_int, c_argv_in: [*][*:0]c_char) ?[]const u8 {
    const argc: usize = @intCast(@max(c_argc.*, 0));
    const c_argv: [*][*:0]const u8 = @ptrCast(c_argv_in);
    var code: ?[]const u8 = null;
    var kept: usize = @min(argc, 1);
    var index: usize = 1;
    while (index < argc) : (index += 1) {
        const arg = std.mem.sliceTo(c_argv[index], 0);
        if (std.mem.eql(u8, arg, "--")) {
            while (index < argc) : (index += 1) {
                c_argv[kept] = c_argv[index];
                kept += 1;
            }
            break;
        }
        if (std.mem.eql(u8, arg, "--lang") and index + 1 < argc) {
            index += 1;
            code = std.mem.sliceTo(c_argv[index], 0);
            continue;
        }
        if (std.mem.startsWith(u8, arg, "--lang=")) {
            code = arg["--lang=".len..];
            continue;
        }
        c_argv[kept] = c_argv[index];
        kept += 1;
    }
    c_argc.* = @intCast(kept);
    return code;
}

/// The locale from `--lang`, `VOUY_LANG`, the profile's `language` setting,
/// or the system locale variables, in that order. This runs before vouy's I/O
/// is set up, so it reads the profile with libc.
fn resolveLocale(lang_flag: ?[]const u8, raw_env: RawEnviron) i18n.Locale {
    if (lang_flag) |code| if (i18n.Locale.parse(code)) |locale| return locale;
    const vouy_lang = rawEnvValue(raw_env, "VOUY_LANG");
    if (vouy_lang) |code| if (i18n.Locale.parse(code)) |locale| return locale;
    var arena: std.heap.ArenaAllocator = .init(processAllocator());
    defer arena.deinit();
    const settings_bytes = readProfileSettingsRaw(arena.allocator(), rawEnvValue(raw_env, "HOME"));
    return i18n.resolve(.{
        .settings = if (settings_bytes) |bytes| i18n.settingsLanguage(arena.allocator(), bytes) else null,
        .lc_all = rawEnvValue(raw_env, "LC_ALL"),
        .lc_messages = rawEnvValue(raw_env, "LC_MESSAGES"),
        .lang = rawEnvValue(raw_env, "LANG"),
    });
}

fn readProfileSettingsRaw(arena: Allocator, home: ?[]const u8) ?[]const u8 {
    if (comptime builtin.target.os.tag == .windows) return null;
    if (home == null and !profile_paths.vouyHomeActive()) return null;
    const path = profile_paths.settingsPath(arena, home orelse "") catch return null;
    const path_z = arena.dupeSentinel(u8, path, 0) catch return null;
    const fd = std.c.open(path_z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return null;
    defer _ = std.c.close(fd);
    const max_bytes = 4 * 1024 * 1024;
    var bytes: std.ArrayList(u8) = .empty;
    var chunk: [16 * 1024]u8 = undefined;
    while (bytes.items.len < max_bytes) {
        const count = std.c.read(fd, &chunk, chunk.len);
        if (count < 0) return null;
        if (count == 0) break;
        bytes.appendSlice(arena, chunk[0..@intCast(count)]) catch return null;
    }
    return bytes.items;
}

/// `VOUY_HOME` replaces `~/.vouy` for the whole process. A bad value stops
/// vouy before it reads or writes anything there.
fn useVouyHomeFromEnv(raw_env: RawEnviron) !void {
    const value = rawEnvValue(raw_env, "VOUY_HOME") orelse return;
    profile_paths.useVouyHome(value, rawEnvValue(raw_env, "HOME")) catch |err| {
        try writeStderrFast(switch (err) {
            error.VouyHomeNotAbsolute => "vouy: VOUY_HOME must be an absolute path\n",
            error.VouyHomeIsRoot => "vouy: VOUY_HOME can't be the root folder\n",
            error.VouyHomeIsHome => "vouy: VOUY_HOME can't be your home folder; vouy keeps its folder private\n",
        });
        exitFast(1);
    };
    if (namesNonFolderRaw(value)) {
        try writeStderrFast("vouy: VOUY_HOME must name a folder, but it or a folder above it is a file\n");
        exitFast(1);
    }
    // vouy creates its own folder on first use, but opens the folder that holds
    // it directly, so that one has to exist.
    if (profile_paths.vouyHomeParent()) |parent| createFolderPathRaw(parent);
}

/// Whether `path` is a file, or a path through one, rather than a folder or
/// nothing yet. Asking for `path/` makes the system resolve it as a folder.
/// This runs before vouy's I/O is set up, so it calls libc.
fn namesNonFolderRaw(path: []const u8) bool {
    var buffer: [std.Io.Dir.max_path_bytes + 2]u8 = undefined;
    const trimmed = std.mem.trimEnd(u8, path, "/");
    if (trimmed.len == 0 or trimmed.len + 2 > buffer.len) return false;
    @memcpy(buffer[0..trimmed.len], trimmed);
    buffer[trimmed.len] = '/';
    buffer[trimmed.len + 1] = 0;
    const rc = std.c.access(@ptrCast(&buffer), std.c.F_OK);
    return rc != 0 and std.posix.errno(rc) == .NOTDIR;
}

/// Creates `path` and every folder above it that is missing. This runs before
/// vouy's I/O is set up, so it calls libc; a folder that already exists, or
/// one vouy can't create, is left for the first use to report.
fn createFolderPathRaw(path: []const u8) void {
    var buffer: [std.Io.Dir.max_path_bytes + 1]u8 = undefined;
    if (path.len == 0 or path.len >= buffer.len) return;
    var end: usize = 1;
    while (end <= path.len) : (end += 1) {
        if (end != path.len and path[end] != '/') continue;
        @memcpy(buffer[0..end], path[0..end]);
        buffer[end] = 0;
        _ = std.c.mkdir(@ptrCast(&buffer), 0o755);
    }
}

fn writeTopLevelHelpFast(raw_env: RawEnviron) !void {
    const columns = topLevelHelpColumns(raw_env);
    const style = topLevelHelpStyle(raw_env);
    var buffer: [builtin_commands.top_level_help_fast_buffer_bytes]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    // The registry reads the profile to know whether mods are on.
    io_mod.setRawEnviron(raw_env);
    const text = try command_specs.renderTopLevelHelpWithStyle(
        fixed.allocator(),
        builtin_commands.topLevelRegistry(),
        columns,
        version,
        style,
    );
    try writeStdoutFast(text);
}

fn isBuiltinRunnerInvocation(raw_args: []const [*:0]const u8) bool {
    return raw_args.len >= 2 and std.mem.eql(u8, std.mem.span(raw_args[1]), sandbox_policy.subcommand);
}

fn runBuiltinRunner(raw_args: []const [*:0]const u8, raw_env: RawEnviron) noreturn {
    io_mod.setRawEnviron(raw_env);
    const alloc = processAllocator();
    var arena = std.heap.ArenaAllocator.init(alloc);
    const words = arena.allocator().alloc([]const u8, raw_args.len) catch exitFast(sandbox_policy.exit_did_not_run);
    for (raw_args, words) |raw, *word| word.* = std.mem.span(raw);
    var threaded = std.Io.Threaded.init(alloc, processIoOptions(argsFromRaw(raw_args), environBlockFromRaw(raw_env)));
    io_mod.setIo(threaded.io());
    const code = sandbox_policy.runBuiltin(arena.allocator(), words);
    threaded.deinit();
    arena.deinit();
    exitFast(code);
}

fn runNonBenchmark(raw_args: []const [*:0]const u8, raw_env: RawEnviron, cli_args: []const [:0]const u8) !void {
    io_mod.setRawEnviron(raw_env);

    const alloc = processAllocator();
    const auth_mode = credentials.parseAuthMode(rawEnvValue(raw_env, "VOUY_AUTH_MODE")) catch {
        try writeStderrFast("vouy: VOUY_AUTH_MODE must be local or host-managed\n");
        exitFast(1);
    };
    const cfg = if (cli_args.len == 0)
        emptyEntryConfig(auth_mode)
    else if (needsFullEntryConfig(cli_args))
        fullEntryConfig(auth_mode)
    else
        localEntryConfig(auth_mode);

    var early_threaded: ?std.Io.Threaded = null;
    defer if (early_threaded) |*threaded| threaded.deinit();
    if (needsEarlyThreadedIo(cli_args)) {
        const env_block = environBlockFromRaw(raw_env);
        const process_args = argsFromRaw(raw_args);
        early_threaded = std.Io.Threaded.init(alloc, processIoOptions(process_args, env_block));
        if (early_threaded) |*threaded| io_mod.setIo(threaded.io());
    }

    app_entry_runtime.armCrashRecord(cfg, cli_args);
    const before = try app_entry_runtime.runBeforeInteractive(alloc, cli_args, cfg);
    switch (before) {
        .interactive => |launch| {
            if (comptime builtin.os.tag == .windows) {
                try writeStderrFast("vouy: the terminal interface is not available on Windows yet. Use the Vouy app, or run a command such as `vouy ask`.\n");
                exitFast(1);
            }
            const env_block = environBlockFromRaw(raw_env);
            const process_args = argsFromRaw(raw_args);
            var threaded = std.Io.Threaded.init(alloc, processIoOptions(process_args, env_block));
            io_mod.setIo(threaded.io());

            var owned_launch = launch;
            // Interactive shutdown has already persisted the session and
            // terminated child processes. What remains is freeing memory and
            // joining threads that can still be waiting on DNS, the network,
            // or a disk scan, so end the process here. The app is declared in
            // this scope because those threads still reference it.
            var app: App = undefined;
            const outcome = app_entry_runtime.runInteractive(App, &app, alloc, &owned_launch, auth_mode) catch exitFast(1);
            exitFast(switch (outcome) {
                .returned => 0,
                .exit => |code| code,
            });
        },
        .returned => {
            if (comptime !build_options.libvouy) command_auth.shutdown();
            exitFast(0);
        },
        .exit => |code| {
            if (comptime !build_options.libvouy) command_auth.shutdown();
            exitFast(code);
        },
    }
}

fn rawArgs(c_argc: c_int, c_argv: [*][*:0]c_char) []const [*:0]const u8 {
    const argc: usize = @intCast(c_argc);
    const argv: [*][*:0]const u8 = @ptrCast(c_argv);
    return argv[0..argc];
}

fn argsFromRaw(raw_args: []const [*:0]const u8) std.process.Args {
    if (comptime builtin.os.tag == .windows) {
        return .{ .vector = std.os.windows.peb().ProcessParameters.CommandLine.slice() };
    } else {
        return .{ .vector = raw_args };
    }
}

/// Options for the process Io, with `io_mod.process_async_limit`.
fn processIoOptions(process_args: std.process.Args, env_block: std.process.Environ.Block) std.Io.Threaded.InitOptions {
    return .{
        .argv0 = .init(process_args),
        .environ = .{ .block = env_block },
        .async_limit = io_mod.process_async_limit,
    };
}

fn environBlockFromRaw(raw_env: RawEnviron) std.process.Environ.Block {
    if (comptime builtin.os.tag == .windows) {
        return .global;
    } else {
        var count: usize = 0;
        while (raw_env[count] != null) : (count += 1) {}
        return .{ .slice = raw_env[0..count :null] };
    }
}

fn shouldRunBenchmarkNoArgRaw(raw_args: []const [*:0]const u8, raw_env: RawEnviron) bool {
    return raw_args.len <= 1 and benchmarkEnvPresent(raw_env);
}

fn benchmarkEnvPresent(raw_env: RawEnviron) bool {
    if (comptime builtin.link_libc) {
        if (std.c.getenv("VOUY_BENCH") != null) return true;
    }
    return rawEnvHas(raw_env, "VOUY_BENCH");
}

fn rawEnvHas(raw_env: RawEnviron, comptime key: []const u8) bool {
    return rawEnvValue(raw_env, key) != null;
}

fn rawEnvValue(raw_env: RawEnviron, comptime key: []const u8) ?[]const u8 {
    @setRuntimeSafety(false);
    var i: usize = 0;
    while (raw_env[i]) |entry_z| : (i += 1) {
        const entry = std.mem.sliceTo(entry_z, 0);
        if (entry.len <= key.len or entry[key.len] != '=') continue;
        if (std.mem.eql(u8, entry[0..key.len], key)) return entry[key.len + 1 ..];
    }
    return null;
}

fn topLevelHelpColumns(raw_env: RawEnviron) usize {
    if (terminal_env.stdoutColumns()) |columns| return columns;
    if (rawEnvValue(raw_env, "COLUMNS")) |value| {
        if (parseColumnCount(value)) |columns| return columns;
    }
    if (comptime builtin.link_libc) {
        if (std.c.getenv("COLUMNS")) |value_z| {
            if (parseColumnCount(std.mem.sliceTo(value_z, 0))) |columns| return columns;
        }
    }
    return command_specs.top_level_help_default_width;
}

fn topLevelHelpStyle(raw_env: RawEnviron) command_specs.HelpStyle {
    const no_color = terminal_env.noColorValue(rawEnvValue(raw_env, "NO_COLOR"));
    const dumb_terminal = terminal_env.dumbTerminalValue(rawEnvValue(raw_env, "TERM"));
    return topLevelHelpStyleForValues(terminal_env.stdoutIsTerminal(), no_color, dumb_terminal);
}

fn topLevelHelpStyleForValues(is_terminal: bool, no_color: bool, dumb_terminal: bool) command_specs.HelpStyle {
    return if (is_terminal and !no_color and !dumb_terminal) .ansi else .plain;
}

fn parseColumnCount(value: []const u8) ?usize {
    const trimmed = std.mem.trim(u8, value, " \t");
    if (trimmed.len == 0) return null;
    const columns = std.fmt.parseUnsigned(usize, trimmed, 10) catch return null;
    return if (columns == 0) null else columns;
}

fn cliArgsFromRaw(raw_args: []const [*:0]const u8, stack_buf: [][:0]const u8) ![]const [:0]const u8 {
    @setRuntimeSafety(false);
    if (comptime hasPosixArgVector()) {
        if (raw_args.len <= 1) return &.{};
        const cli_len = raw_args.len - 1;
        if (cli_len <= stack_buf.len) {
            for (raw_args[1..], 0..) |arg, i| {
                stack_buf[i] = std.mem.sliceTo(arg, 0);
            }
            return stack_buf[0..cli_len];
        }
    }

    const args = try argsFromRaw(raw_args).toSlice(processAllocator());
    return if (args.len > 0) args[1..] else args[0..0];
}

fn isTopLevelHelp(args: []const [:0]const u8) bool {
    if (args.len == 0) return false;
    return command_specs.matchesTopLevel(builtin_commands.top_level_registry, args[0], .help);
}

fn processAllocator() Allocator {
    if (comptime builtin.link_libc) return std.heap.c_allocator;
    return std.heap.page_allocator;
}

fn writeStdoutFast(text: []const u8) !void {
    @setRuntimeSafety(false);
    if (comptime builtin.target.os.tag != .windows) {
        var remaining = text;
        while (remaining.len > 0) {
            const written = std.c.write(std.posix.STDOUT_FILENO, remaining.ptr, remaining.len);
            if (written <= 0) return error.WriteFailed;
            remaining = remaining[@intCast(written)..];
        }
        return;
    }
    try std.Io.File.stdout().writeStreamingAll(io_mod.getIo(), text);
}

fn writeStderrFast(text: []const u8) !void {
    @setRuntimeSafety(false);
    if (comptime builtin.target.os.tag != .windows) {
        var remaining = text;
        while (remaining.len > 0) {
            const written = std.c.write(std.posix.STDERR_FILENO, remaining.ptr, remaining.len);
            if (written <= 0) return error.WriteFailed;
            remaining = remaining[@intCast(written)..];
        }
        return;
    }
    try std.Io.File.stderr().writeStreamingAll(io_mod.getIo(), text);
}

fn exitFast(code: u8) noreturn {
    if (comptime builtin.link_libc and builtin.target.os.tag != .windows and builtin.target.os.tag != .wasi) {
        std.c._exit(@intCast(code));
    }
    std.process.exit(code);
}

fn hasPosixArgVector() bool {
    return switch (builtin.target.os.tag) {
        .windows, .freestanding, .other => false,
        .wasi => builtin.link_libc,
        else => true,
    };
}

fn needsFullEntryConfig(args: []const [:0]const u8) bool {
    const command = cli_surface.commandAfterGlobalLaunchArgs(args) orelse return false;
    return std.mem.eql(u8, command, "ask") or
        std.mem.eql(u8, command, "acp") or
        std.mem.eql(u8, command, "pr") or
        std.mem.eql(u8, command, "issue");
}

fn needsEarlyThreadedIo(args: []const [:0]const u8) bool {
    if (needsFullEntryConfig(args)) return true;
    const effective_args = cli_surface.argsAfterGlobalLaunchArgs(args);
    if (effective_args.len == 0) return false;
    const command = effective_args[0];
    if (std.mem.eql(u8, command, "mcp")) {
        if (effective_args.len < 2) return false;
        // `add` connects to a new HTTP server to sign in when it needs a login.
        return (effective_args.len >= 3 and std.mem.eql(u8, effective_args[1], "add")) or
            std.mem.eql(u8, effective_args[1], "auth") or
            std.mem.eql(u8, effective_args[1], "list") or
            std.mem.eql(u8, effective_args[1], "logout") or
            // The MCP verbs start a host or delete a stored login.
            std.mem.eql(u8, effective_args[1], "show") or
            std.mem.eql(u8, effective_args[1], "login") or
            std.mem.eql(u8, effective_args[1], "remove") or
            std.mem.eql(u8, effective_args[1], "approve") or
            std.mem.eql(u8, effective_args[1], "reject");
    }
    if (std.mem.eql(u8, command, "hook") or std.mem.eql(u8, command, "hooks")) {
        // `vouy hook test` starts the hook commands as child processes.
        return effective_args.len >= 2 and std.mem.eql(u8, effective_args[1], "test");
    }
    return std.mem.eql(u8, command, "slack") or
        std.mem.eql(u8, command, "login") or
        std.mem.eql(u8, command, "logout") or
        std.mem.eql(u8, command, "teams") or
        std.mem.eql(u8, command, "provider") or
        std.mem.eql(u8, command, "upgrade") or
        std.mem.eql(u8, command, "update") or
        // Resolve a stored credential, which reads the platform key store out of process.
        std.mem.eql(u8, command, "status") or
        std.mem.eql(u8, command, "doctor") or
        std.mem.eql(u8, command, "models") or
        std.mem.eql(u8, command, "credits") or
        std.mem.eql(u8, command, "balance") or
        // Reads AI Gateway usage reports over HTTP with a deadline.
        std.mem.eql(u8, command, "usage") or
        // `add` and `update` run git, and starting a program allocates.
        std.mem.eql(u8, command, "mod") or
        std.mem.eql(u8, command, "mods");
}

fn fullEntryConfig(auth_mode: credentials.AuthMode) app_entry_runtime.Config {
    return .{
        .version = version,
        .revision = build_options.git_commit,
        .build_number = build_options.build_number,
        .build_channel = compiled_update_channel,
        .auth_mode = auth_mode,
        .command_catalog = builtin_commands.topLevelRegistry(),
        .default_model = builtin_gateway.default_model,
        .default_agent_step_limit = default_max_agent_steps,
        .models_path = builtin_gateway.models_path,
        .gateway_retry_count = builtin_gateway.retry_count,
        .gateway_chat_url = builtin_gateway.default_chat_url,
        .gateway_provider = native_gateway_provider,
        .provider_set = builtin_providers.native,
        .process_provider = shell_process_provider.provider,
        .url_opener = url_opener.native_opener,
        .secret_store = native_host.secret_store,
        .prompt_policy = builtin_context.prompt_policy,
        .skill_root_policy = builtin_skills.root_policy,
        .ignored_list_entries = &ignored_list_entries,
        .max_list_entries = max_list_entries,
        .max_read_file_bytes = max_read_file_bytes,
        .max_read_file_lines = max_read_file_lines,
        .max_read_file_line_len = max_read_file_line_len,
        .max_command_output_bytes = max_command_output_bytes,
        .max_tool_result_bytes = @import("core/tooling/tool_result_limits.zig").default_max_tool_result_bytes,
        .max_history_turns = max_history_turns,
        .context_registry = default_context_registry,
        .mode_registry = builtin_modes.registry,
        .tool_set = builtin_tools.advertisement_set,
        .inspect_mcp_profile_config = builtin_mcp.inspectProfileConfig,
        .inspect_mcp_local_config = builtin_mcp.inspectLocalConfig,
        .load_mcp_host = builtin_mcp.loadHost,
        .mcp_server_names = builtin_mcp.configuredServerNames,
        .acp_runner = .{ .run_fn = runAcpServer },
    };
}

fn localEntryConfig(auth_mode: credentials.AuthMode) app_entry_runtime.Config {
    return .{
        .version = version,
        .revision = build_options.git_commit,
        .build_number = build_options.build_number,
        .build_channel = compiled_update_channel,
        .auth_mode = auth_mode,
        .command_catalog = builtin_commands.topLevelRegistry(),
        .default_model = builtin_gateway.default_model,
        .default_agent_step_limit = default_max_agent_steps,
        .models_path = builtin_gateway.models_path,
        .gateway_retry_count = builtin_gateway.retry_count,
        .gateway_chat_url = builtin_gateway.default_chat_url,
        .gateway_provider = native_gateway_provider,
        .provider_set = builtin_providers.native,
        .process_provider = shell_process_provider.provider,
        .url_opener = url_opener.native_opener,
        .secret_store = native_host.secret_store,
        .prompt_policy = .{ .system_prompt = "" },
        .skill_root_policy = builtin_skills.root_policy,
        .ignored_list_entries = &.{},
        .max_list_entries = 0,
        .max_read_file_bytes = 0,
        .max_read_file_lines = 0,
        .max_read_file_line_len = 0,
        .max_command_output_bytes = 0,
        .max_tool_result_bytes = 0,
        .max_history_turns = 0,
        .context_registry = default_context_registry,
        .mode_registry = builtin_modes.registry,
        .tool_set = builtin_tools.advertisement_set,
        .inspect_mcp_profile_config = builtin_mcp.inspectProfileConfig,
        .inspect_mcp_local_config = builtin_mcp.inspectLocalConfig,
        .load_mcp_host = builtin_mcp.loadHost,
        .mcp_server_names = builtin_mcp.configuredServerNames,
        .acp_runner = .{ .run_fn = runAcpServer },
    };
}

fn emptyEntryConfig(auth_mode: credentials.AuthMode) app_entry_runtime.Config {
    return .{
        .version = version,
        .revision = build_options.git_commit,
        .build_number = build_options.build_number,
        .build_channel = compiled_update_channel,
        .auth_mode = auth_mode,
        .command_catalog = builtin_commands.topLevelRegistry(),
        .default_model = "",
        .default_agent_step_limit = 0,
        .models_path = "",
        .gateway_retry_count = 0,
        .gateway_chat_url = "",
        .gateway_provider = native_gateway_provider,
        .provider_set = builtin_providers.native,
        .process_provider = shell_process_provider.provider,
        .url_opener = url_opener.native_opener,
        .secret_store = native_host.secret_store,
        .prompt_policy = .{ .system_prompt = "" },
        .skill_root_policy = builtin_skills.root_policy,
        .ignored_list_entries = &.{},
        .max_list_entries = 0,
        .max_read_file_bytes = 0,
        .max_read_file_lines = 0,
        .max_read_file_line_len = 0,
        .max_command_output_bytes = 0,
        .max_tool_result_bytes = 0,
        .max_history_turns = 0,
        .context_registry = default_context_registry,
        .mode_registry = builtin_modes.registry,
        .tool_set = builtin_tools.advertisement_set,
        .inspect_mcp_profile_config = builtin_mcp.inspectProfileConfig,
        .inspect_mcp_local_config = builtin_mcp.inspectLocalConfig,
        .load_mcp_host = builtin_mcp.loadHost,
        .mcp_server_names = builtin_mcp.configuredServerNames,
        .acp_runner = .{ .run_fn = runAcpServer },
    };
}

fn runAcpServer(_: ?*anyopaque, alloc: Allocator, cfg: acp_runner.Config) anyerror!void {
    // Only the `vouy acp` command installs the signal handlers. The libvouy addon starts the server through
    // `acp_server.runWithTransport` (napi_core_main.zig) and never reaches this function (R1.4, R3.9).
    // SIGTERM, SIGHUP, and SIGINT close vouy: the closer saves every request in flight marked clean, then
    // stops the hook groups and ends vouy by the signal (`tests/tla/recovery/HeadlessClose.tla`).
    // Every close asks the MCP servers to end before it kills them.
    closer.setSignalChildren(mcp_host.signalServersForExit, mcp_host.serversLeftForExit);
    var close_signals = closer.installAll(hooks_host.exitBySignal);
    defer close_signals.restore();
    // Before the signals go back: a server that ends after vouy took a close signal, even before the
    // save, waits for the closer to end vouy by that signal (`closer.claimExit`).
    defer closer.claimExit();
    // `vouy acp` lives as long as its client, as the TUI does, so its gateway chat requests share one pool of
    // keep-alive connections across turns and sessions. The server returns only after its prompts,
    // subagents, title calls, and cache pings have stopped, so nothing uses the pool once it is freed.
    const pool = try alloc.create(http_pool.HttpPool);
    pool.init(alloc);
    defer if (pool.deinit() == .destroyed) alloc.destroy(pool);
    var pooled = cfg;
    pooled.provider_set.useGatewayHttpPool(pool);
    return acp_server.run(alloc, pooled);
}

fn handleSigWinchNative(_: std.posix.SIG) callconv(.c) void {
    resize_interlock.noteResizeSignal();
    shell_runtime.notifyResizeWakePipe();
}

fn handleSigWinchWeb() callconv(.c) void {
    resize_interlock.noteResizeSignal();
}

const handle_sigwinch: app_lifecycle.ResizeHandler = if (host_target.is_wasm)
    handleSigWinchWeb
else
    handleSigWinchNative;

/// The `shutdown` trace that `run` writes for an app with no terminal and no session. Caller owns the text.
fn shutdownTraceOf(alloc: Allocator, comptime run: fn (*App) void) ![]const u8 {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    const trace_path = try std.Io.Dir.path.join(alloc, &.{ root, "shutdown.log" });
    defer alloc.free(trace_path);
    debug_trace.resetForTest();
    defer debug_trace.resetForTest();
    try debug_trace.configureForTestWithScopes(alloc, trace_path, "shutdown");

    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{
        .alloc = alloc,
        .shell = .{ .stdout_file = sink, .layout = .{
            .rows = 24,
            .cols = 80,
            .content_bottom = 21,
            .divider_top_row = 22,
            .input_row = 23,
            .divider_bottom_row = 24,
            .hint_row = 22,
        } },
    };
    run(&app);
    return switch (io_mod.readRegularFile(alloc, trace_path, 64 * 1024)) {
        .bytes => |bytes| bytes,
        else => error.TestExpectedBytes,
    };
}

/// Fails unless each step's `stage_begin` line comes after the step before it ended, and its own end, the `stage`
/// line the next begin writes, comes after it.
fn expectEachStageBegins(trace: []const u8, steps: []const []const u8) !void {
    var previous_end_at: usize = 0;
    var line_buffer: [128]u8 = undefined;
    for (steps) |step| {
        const begin_line = try std.mem.print(&line_buffer, "[shutdown] stage_begin name={s} ", .{step});
        const begin_at = std.mem.findPos(u8, trace, previous_end_at, begin_line) orelse return error.TestExpectedStageBegin;
        const end_line = try std.mem.print(&line_buffer, "[shutdown] stage name={s} ", .{step});
        previous_end_at = std.mem.findPos(u8, trace, begin_at, end_line) orelse return error.TestExpectedStageEnd;
    }
}

/// Fails unless the `stage_begin` lines in `trace` name exactly `steps`, in this order.
fn expectStageBeginsInOrder(alloc: Allocator, trace: []const u8, steps: []const []const u8) !void {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(alloc);
    const marker = "[shutdown] stage_begin name=";
    var lines = std.mem.splitScalar(u8, trace, '\n');
    while (lines.next()) |line| {
        const at = std.mem.find(u8, line, marker) orelse continue;
        const rest = line[at + marker.len ..];
        try names.append(alloc, rest[0 .. std.mem.findScalar(u8, rest, ' ') orelse rest.len]);
    }
    try std.testing.expectEqual(steps.len, names.items.len);
    for (steps, names.items) |want, got| try std.testing.expectEqualStrings(want, got);
}

// The step alone, not the whole exit: `shutdownForProcessExit` sets process-wide state, such as the MCP servers'
// exit flag, that would stop later tests from starting a server. A test app holds no terminal, as after an error
// path gave it back; tests/e2e/tui-hooks.test.ts checks that a quit begins this step first while vouy holds it.
/// Fills the native clear probe with `/exit` and a tail, so the next byte
/// overflows it while its cursor report is still outstanding.
fn holdExitInFullNativeClearProbe(app: *App) !void {
    const probe = &app.terminal_input_runtime.native_clear_probe;
    try probe.begin(app.alloc, 23, '/');
    try probe.retainBytes(app.alloc, "exit\r");
    while (probe.canRetainBytes(1)) try probe.retainBytes(app.alloc, "f");
    try app.terminal_input_runtime.terminal_cursor_probe.begin(.ansi_tagged, std.math.maxInt(i64));
}

fn nativeClearProbeExitTestApp(alloc: std.mem.Allocator, sink: std.Io.File) App {
    return .{
        .alloc = alloc,
        .shell = .{ .stdout_file = sink, .layout = .{
            .rows = 24,
            .cols = 80,
            .content_bottom = 21,
            .divider_top_row = 22,
            .input_row = 23,
            .divider_bottom_row = 24,
            .hint_row = 22,
        } },
    };
}

/// A test's own trace file for one trace scope. `read` stops the trace and
/// returns what it wrote, owned by the caller.
const ExitDropTrace = struct {
    tmp: std.testing.TmpDir,
    path: []u8,

    fn start(alloc: std.mem.Allocator, scope: []const u8) !ExitDropTrace {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
        defer alloc.free(root);
        const path = try std.Io.Dir.path.join(alloc, &.{ root, "trace.log" });
        errdefer alloc.free(path);
        debug_trace.resetForTest();
        try debug_trace.configureForTestWithScopes(alloc, path, scope);
        return .{ .tmp = tmp, .path = path };
    }

    fn read(self: *const ExitDropTrace, alloc: std.mem.Allocator) ![]u8 {
        debug_trace.shutdown();
        var file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), self.path, .{});
        defer file.close(io_mod.getIo());
        return io_mod.readFileToEnd(alloc, &file, 8192);
    }

    fn deinit(self: *ExitDropTrace, alloc: std.mem.Allocator) void {
        debug_trace.resetForTest();
        alloc.free(self.path);
        self.tmp.cleanup();
    }
};

// The "held /exit" tests below pin, from each path that replays held input,
// that `handleTerminalByteAcrossSessionTransition` in
// `src/core/app/app_input_runtime.zig` handles no byte once vouy exits, and
// that each byte dropped then is traced by count, never by content.

/// Main's message that starts or joins a subagent's work, as the subagent's
/// worker gets it, in the C allocator as the worker's queue holds it.
fn testParentMessage(text: []const u8) !worker_runtime.QueuedPrompt {
    const alloc = std.heap.c_allocator;
    return .{
        .author = .parent,
        .prompt = try alloc.dupe(u8, text),
        .images = &.{},
        .model = try alloc.dupe(u8, "test-model"),
        .api_key = try alloc.dupe(u8, "test-key"),
        .permission_mode = .ask,
        .history = try alloc.alloc(types.HistoryTurn, 0),
        .grants = try alloc.alloc(types.PermissionGrant, 0),
        .work_id = try alloc.dupe(u8, "fxop:main-work"),
    };
}

/// Hands main's message for a listed subagent to the main loop, as its slot
/// thread does, and lets the loop start it. Returns how the post settled,
/// whether the loop told the slot that the child's worker took the turn
/// (`TurnContext.hostedTurnTaken`), and whether the message started a model
/// catalog fetch.
fn takeTestRunStart(alloc: Allocator, restart: enum { restart_asked, no_restart }) !struct {
    state: app_agents_runtime.Post.State,
    taken: bool,
    /// The prompt turn the loop named to the slot.
    named_turn: ?u64,
    /// The turn of the prompt the child's worker holds.
    queued_turn: ?u64,
    fetch_started: bool,
} {
    const Slot = struct {
        taken: bool = false,
        named_turn: ?u64 = null,

        fn begin(_: *anyopaque) bool {
            return true;
        }

        fn name(raw: *anyopaque, prompt_turn_id: u64) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            // Named before the worker took it.
            if (!self.taken) self.named_turn = prompt_turn_id;
        }

        fn take(raw: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(raw));
            self.taken = true;
        }
    };
    var app = App{ .alloc = alloc };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer app.model_cache.deinit();
    defer App.AgentsAppRuntime.deinitChildren(&app);
    defer App.AgentsAppRuntime.shutdownChildren(&app);
    defer app.child_handoffs.posts.clearAndFree(std.heap.c_allocator);
    // A catalog fetched just now for this access, so the parent's message
    // starts no fetch: a unit test has no network.
    app.model_cache.state = .ready;
    app.model_cache.requested_access = model_catalog.AccessMetadata.init(app.auth.modelCatalogAccess());
    app.model_cache.last_attempt_ms = model_catalog.clockMs();
    const child = try addTestChildAgent(&app, "child-1");
    child.session_attached = true;
    child.view_built = true;
    if (restart == .restart_asked) App.AgentsAppRuntime.requestYields(&app);

    var resolver: @import("core/subagent/authority.zig").Resolver = undefined;
    var slot: Slot = .{};
    var turn: subagent_execution.TurnContext = undefined;
    turn.child_id = child.id;
    turn.child_name = "reviewer";
    turn.child_purpose = null;
    turn.begin_context = &slot;
    turn.begin_fn = Slot.begin;
    turn.named_fn = Slot.name;
    turn.taken_fn = Slot.take;
    var run = try testChildRun(alloc, &resolver, false, null);
    run.credential = .{ .token = try alloc.dupe(u8, "test-token"), .source = .ai_gateway_api_key };
    var completion: agents.ChildRunCompletion = .{};
    run.completion = &completion;
    var post: app_agents_runtime.Post = .{ .turn = &turn, .run = run, .message = "work from main" };
    defer if (post.run) |*unsent| unsent.deinit(alloc);
    try app.child_handoffs.posts.append(std.heap.c_allocator, &post);
    App.AgentsAppRuntime.takePosts(&app);
    const queued = child.agent.worker.queued_prompts.items;
    return .{
        .state = post.state.load(.acquire),
        .taken = slot.taken,
        .named_turn = slot.named_turn,
        .queued_turn = if (queued.len > 0) queued[0].turn_id else null,
        .fetch_started = app.model_cache.fetch_in_flight,
    };
}

/// How many session approvals `agent` has, read as a thread other than the
/// resolver reads them: a copy taken under the authority lock.
fn grantCount(app: *App, agent: *agents.Agent) usize {
    const copy = app_permission_runtime.Runtime(App).copyGrants(app, agent, std.testing.allocator) catch return 0;
    defer types.freePermissionGrantSlice(std.testing.allocator, copy);
    return copy.len;
}

/// Whether a session approval of `agent` allows `tool_name` on `target_path`,
/// read from a copy.
fn grantAllowed(app: *App, agent: *agents.Agent, tool_name: []const u8, target_path: []const u8) bool {
    const copy = app_permission_runtime.Runtime(App).copyGrants(app, agent, std.testing.allocator) catch return false;
    defer types.freePermissionGrantSlice(std.testing.allocator, copy);
    return permissions.sessionGrantAllowed(copy, tool_name, target_path);
}

/// The same child, as an instance: a view of its own with its own tree.
fn addTestInstanceAgent(app: *App, id: []const u8) !*app_agents_runtime.ChildAgent {
    const child = try addTestChildAgent(app, id);
    child.agent.role = .instance;
    return child;
}

fn testWaitStatus(need: @FieldType(types.RouteRecoveryStatus, "need"), comptime text: []const u8) types.RouteRecoveryStatus {
    var status: types.RouteRecoveryStatus = .{ .kind = .need_user, .need = need };
    @memcpy(status.text.bytes[0..text.len], text);
    status.text.len = text.len;
    return status;
}

/// Records `status` as `child`'s live wait: the row the card reads, the turn
/// the wait belongs to, and the stamp that orders it.
fn testLiveWait(app: *App, child: *app_agents_runtime.ChildAgent, status: types.RouteRecoveryStatus) void {
    child.screen.transcript.notebook.worker_status.set_route_recovery(status);
    child.agent.worker.worker_processing = true;
    // A running turn has an id, which a cancel of it names.
    if (child.agent.worker.active_turn_id == 0) child.agent.worker.active_turn_id = 7;
    App.AgentsAppRuntime.noteChildWaiting(app, &child.agent, status);
}

fn addTestChildAgent(app: *App, id: []const u8) !*app_agents_runtime.ChildAgent {
    const child = try app.alloc.create(app_agents_runtime.ChildAgent);
    errdefer app.alloc.destroy(child);
    child.* = .{ .id = try app.alloc.dupe(u8, id), .agent = .{ .app = @ptrCast(app), .role = .subagent } };
    errdefer app.alloc.free(child.id);
    App.AgentsAppRuntime.shareRestartPhase(app, &child.agent);
    try app.child_agents.append(app.alloc, child);
    return child;
}

/// Puts a prompt in `agent`'s queue as a submit does, for tests. The queue
/// owns it, and `clearQueuedPrompts` with the C allocator frees it.
fn queueTestPrompt(agent: *agents.Agent, text: []const u8) !void {
    const alloc = std.heap.c_allocator;
    const prompt: worker_runtime.QueuedPrompt = .{
        .author = .user,
        .prompt = try alloc.dupe(u8, text),
        .images = &.{},
        .model = try alloc.dupe(u8, "test-model"),
        .api_key = try alloc.dupe(u8, "test-key"),
        .permission_mode = .ask,
        .history = try alloc.alloc(types.HistoryTurn, 0),
        .grants = try alloc.alloc(types.PermissionGrant, 0),
    };
    errdefer worker_runtime.freeQueuedPrompt(alloc, prompt);
    try agent.worker.enqueuePrompt(alloc, prompt);
}

fn noClipboardImageForTest(_: ?*anyopaque, _: Allocator, _: image_attachments.CaptureBudget) anyerror!image_attachments.ClipboardImageAttachment {
    return error.NoClipboardImage;
}

/// Gives `agent` a prompt that passed its credential check and waits, as one waiting for its skill refresh does.
fn giveTestAdmittedPrompt(alloc: Allocator, agent: *agents.Agent, turn_id: u64) !void {
    agent.submission.pending = .{
        .draft = .{ .turn_id = turn_id, .prompt = try alloc.dupe(u8, "the waiting prompt"), .images = &.{}, .skill_display_spans = &.{} },
        .phase = .adopted,
        .credential_admitted = true,
    };
}

/// An app whose shell has a width, so a notice it writes wraps as on a terminal. Free it with `deinitClosingApp`.
fn closingAppForTest(alloc: Allocator, sink: std.Io.File) App {
    return .{ .alloc = alloc, .shell = .{ .stdout_file = sink, .layout = .{
        .rows = 24,
        .cols = 80,
        .content_bottom = 20,
        .divider_top_row = 21,
        .input_row = 22,
        .divider_bottom_row = 23,
        .hint_row = 24,
    } } };
}

fn deinitClosingApp(app: *App) void {
    App.AgentsAppRuntime.deinitChildren(app);
    app.input_runtime.deinit(app.alloc);
    app.pacer.deinit(app.alloc);
    app.shell.deinit(app.alloc);
}

/// Gives `agent` a prompt waiting for its frame, with `held` prompts held behind it.
fn giveTestUnsentPrompts(alloc: Allocator, agent: *agents.Agent, held: usize) !void {
    agent.submission.pending = .{ .draft = .{ .turn_id = 1, .prompt = try alloc.dupe(u8, "the waiting prompt"), .images = &.{}, .skill_display_spans = &.{} } };
    for (0..held) |index| {
        try agent.submission.held.append(alloc, .{ .turn_id = 2 + index, .prompt = try alloc.dupe(u8, "held"), .images = &.{}, .skill_display_spans = &.{} });
    }
}

/// Accepted-input hooks for a test worker: each prompt the worker takes is kept in the session log, as a real
/// session's hooks do, so it counts as a queued prompt the person sent. With `fails`, each write fails, as a full
/// disk does, so the worker queues the prompt with no record.
const TestAcceptedInput = struct {
    next_id: u64 = 100,
    fails: bool = false,

    fn hooks(self: *TestAcceptedInput) worker_runtime.AcceptedInputHooks {
        return .{ .ctx = self, .record_accepted = recordAccepted, .record_withdrawn = recordWithdrawn };
    }

    fn recordAccepted(ctx: *anyopaque, _: []const u8, _: []const types.ImageAttachment) ?u64 {
        const self: *TestAcceptedInput = @ptrCast(@alignCast(ctx));
        if (self.fails) return null;
        self.next_id += 1;
        return self.next_id;
    }

    fn recordWithdrawn(_: *anyopaque, _: u64) void {}
};

/// `text` with each run of spaces and line breaks made one space, so a notice the transcript wrapped reads as one
/// line. The caller owns the result.
fn joinedLines(alloc: Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var in_space = false;
    for (text) |byte| {
        const space = byte == ' ' or byte == '\n';
        if (space and in_space) continue;
        try out.append(alloc, if (space) ' ' else byte);
        in_space = space;
    }
    return out.toOwnedSlice(alloc);
}

/// Gives `agent`'s worker `count` prompts the person sent that wait behind its turn, each kept in the session log
/// when `recorded`. An unsaved session, or a failed write of the accepted input, queues them with no record.
fn giveTestQueuedPrompts(agent: *agents.Agent, count: usize, recorded: bool) !void {
    const alloc = std.heap.c_allocator;
    for (0..count) |index| {
        try agent.worker.admitInteractivePrompt(alloc, .{
            .turn_id = 10 + index,
            .input_id = if (recorded) 10 + index else null,
            .author = .user,
            .prompt = try alloc.dupe(u8, "queued"),
            .images = &.{},
            .model = try alloc.dupe(u8, "test-model"),
            .api_key = try alloc.dupe(u8, "test-key"),
            .permission_mode = .auto,
            .history = try alloc.alloc(types.HistoryTurn, 0),
            .grants = try alloc.alloc(types.PermissionGrant, 0),
        });
    }
}

/// A closing test app that writes to /dev/null, for the stop-order and switch tests below.
const NullSinkApp = struct {
    sink: std.Io.File,
    app: App,

    fn init(self: *NullSinkApp, alloc: Allocator) !void {
        self.sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
        self.app = closingAppForTest(alloc, self.sink);
    }

    fn deinit(self: *NullSinkApp) void {
        deinitClosingApp(&self.app);
        self.sink.close(io_mod.getIo());
    }
};

/// The byte a terminal sends for Ctrl+C.
const ctrl_c_byte: u8 = 0x03;

/// Starts a real `newSession` while main's turn runs and a resize is pending, so the switch defers, with two
/// subagents that each hold a queued prompt, and checks that it holds main and both subagents
/// (`holdSubagentsForSwitch`). Returns the subagents.
fn startDeferredSwitch(app: *App) ![2]*app_agents_runtime.ChildAgent {
    try app.shell.initBacking(std.testing.allocator);
    try app.shell.enableShadowVt(std.testing.allocator);
    const children = [2]*app_agents_runtime.ChildAgent{ try addTestChildAgent(app, "alpha"), try addTestChildAgent(app, "beta") };
    for (children) |child| try giveTestQueuedPrompts(&child.agent, 1, false);
    // A native switch defers while a resize is pending, as "active native turn cancels before resize-deferred
    // session handoff" sets up.
    app.shell.has_committed_frame = true;
    app.shell.render_requests.observeResizeSignal(100, 100);
    app.main_agent.worker.worker_processing = true;

    try app.newSession(&app.main_agent);
    try std.testing.expect(app.main_agent.session_persistence.pending_live_session_policy != null);
    try std.testing.expect(app.main_agent.worker.session_transition_held);
    const c_alloc = std.heap.c_allocator;
    for (children) |child| {
        try std.testing.expect(child.agent.worker.parent_switch_held);
        try std.testing.expect((try child.agent.worker.tryTakeNextWork(c_alloc)) == null);
    }
    return children;
}

/// A `NullSinkApp` for the deferred switch tests, which run main's turn and type keys: its end lets go of both.
const SwitchTestApp = struct {
    fixture: NullSinkApp,

    fn init(self: *SwitchTestApp, alloc: Allocator) !void {
        try self.fixture.init(alloc);
    }

    fn app(self: *SwitchTestApp) *App {
        return &self.fixture.app;
    }

    fn deinit(self: *SwitchTestApp) void {
        self.fixture.app.main_agent.worker.worker_processing = false;
        self.fixture.app.terminal_input_runtime.deinit(self.fixture.app.alloc);
        self.fixture.deinit();
    }
};

/// How a deferred switch is cancelled, for `cancelDeferredSwitch`.
const SwitchCancel = enum { input_limit, resize_timeout, worker_timeout, ctrl_c_then_worker_timeout };

/// Starts a deferred switch (`startDeferredSwitch`), cancels it by `how`, and checks that main and both
/// subagents go on (`expectSubagentsGoOn`) (R3.8).
fn cancelDeferredSwitch(how: SwitchCancel) !void {
    var switch_app: SwitchTestApp = undefined;
    try switch_app.init(std.testing.allocator);
    defer switch_app.deinit();
    const app = switch_app.app();
    const children = try startDeferredSwitch(app);

    const switch_runtime = app_session_runtime.Runtime(App);
    switch (how) {
        .input_limit => try switch_runtime.cancelPendingLiveSessionForInputLimit(app, &app.main_agent),
        .resize_timeout => try switch_runtime.cancelPendingLiveSessionForTimeout(app, &app.main_agent),
        .worker_timeout => {
            app.main_agent.session_persistence.pending_live_session_wait = .{ .worker = 1 };
            try switch_runtime.settlePendingLiveSessionTransition(app, &app.main_agent);
        },
        .ctrl_c_then_worker_timeout => {
            try app.handleTerminalInputByte(ctrl_c_byte);
            try std.testing.expect(app.terminal_input_runtime.hasDeferredSessionInput());
            app.main_agent.session_persistence.pending_live_session_wait = .{ .worker = 1 };
            try switch_runtime.settlePendingLiveSessionTransition(app, &app.main_agent);
            try std.testing.expect(app.main_agent.session_persistence.pending_live_session_policy == null);
            // Main and the subagents stay held until the deferred Ctrl+C replays.
            try std.testing.expect(app.main_agent.worker.session_transition_held);
            for (children) |child| try std.testing.expect(child.agent.worker.parent_switch_held);
            _ = try app_input_runtime.Runtime(App).flushDeferredSessionInput(app, App.input_limits, max_prompt_history);
            switch_runtime.finishDeferredSessionInputReplay(app, &app.main_agent);
        },
    }
    try expectSubagentsGoOn(app, children);
}

/// Checks that a cancelled switch let go of main and of both subagents, and that each subagent then starts its
/// held prompt exactly once.
fn expectSubagentsGoOn(app: *App, children: [2]*app_agents_runtime.ChildAgent) !void {
    try std.testing.expect(app.main_agent.session_persistence.pending_live_session_policy == null);
    try std.testing.expect(!app.main_agent.worker.session_transition_held);
    try std.testing.expect(std.mem.find(u8, app.shell.notebook.transcript.items, "Session change cancelled") != null);
    try expectHeldPromptsStartOnce(&children);
}

/// Checks that each subagent a switch held is let go, and starts its one held prompt exactly once.
fn expectHeldPromptsStartOnce(children: []const *app_agents_runtime.ChildAgent) !void {
    const c_alloc = std.heap.c_allocator;
    for (children) |child| {
        try std.testing.expect(!child.agent.worker.parent_switch_held);
        const job = (try child.agent.worker.tryTakeNextWork(c_alloc)) orelse return error.TestExpectedPrompt;
        try std.testing.expect(job == .prompt);
        worker_runtime.freeWorkItem(c_alloc, job);
        try std.testing.expect((try child.agent.worker.tryTakeNextWork(c_alloc)) == null);
    }
}

/// How many lines of `trace` hold `event`, and how many of those also say `detail`.
fn traceLineCounts(trace: []const u8, event: []const u8, detail: []const u8) struct { lines: usize, with_detail: usize } {
    var lines: usize = 0;
    var with_detail: usize = 0;
    var rows = std.mem.splitScalar(u8, trace, '\n');
    while (rows.next()) |row| {
        if (std.mem.find(u8, row, event) == null) continue;
        lines += 1;
        if (std.mem.find(u8, row, detail) != null) with_detail += 1;
    }
    return .{ .lines = lines, .with_detail = with_detail };
}

/// The notice a batch close of `alpha` (1 prompt not started, 1 queued) and `beta` (2 not started) writes for the
/// agents that `gone` names.
fn batchCloseNotice(alpha_gone: bool, beta_gone: bool) ?[]const u8 {
    if (alpha_gone and beta_gone) return "Your last 3 prompts had not started, so they were not sent. 1 queued prompt was not sent.";
    if (alpha_gone) return "Your last prompt had not started, so it was not sent. 1 queued prompt was not sent.";
    if (beta_gone) return "Your last 2 prompts had not started, so they were not sent.";
    return null;
}

/// Hands back a PNG in a temp folder, as osascript leaves one.
fn loadClipboardPngForTest(_: ?*anyopaque, alloc: Allocator, _: image_attachments.CaptureBudget) anyerror!image_attachments.ClipboardImageAttachment {
    const dir = try image_attachments.createTempSnapshotDir(alloc);
    errdefer {
        image_attachments.cleanupSnapshotDir(dir);
        alloc.free(dir);
    }
    const path = try std.Io.Dir.path.join(alloc, &.{ dir, "clipboard.png" });
    errdefer alloc.free(path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = "\x89PNG\r\n\x1a\nclipboard" });
    return .{
        .attachment = .{ .path = path, .media_type = try alloc.dupe(u8, "image/png") },
        .source_dir = dir,
    };
}

/// Awaits `read`'s task, which stores its outcome last, so the read then
/// waits for the loop to take it. `take` awaits the same task again, which
/// returns at once.
fn waitClipboardReadDoneForTest(read: *clipboard_read_mod.Runtime) !void {
    if (read.task) |*task| task.await(io_mod.getIo()) else return error.TestNoClipboardRead;
    read.mutex.lockUncancelable(io_mod.getIo());
    defer read.mutex.unlock(io_mod.getIo());
    try std.testing.expect(read.phase == .done);
}

// The per-step refresh of a selected MCP tool reads the host's rules through the agent's own deps, in
// the mode of the agent that runs it: none in full access, so a tool a deny rule names stays, and the
// host's rules in ask (tests/tla/mcp_host/McpRules.tla `FullAccessIgnoresRules`, `DenyHoldsOutside`).
fn tuiToolContext(app: *App, agent: *agents.Agent) tool_runtime.Context {
    return App.AgentAppRuntime.toolContext(app, agent, &ignored_list_entries, max_list_entries, max_read_file_bytes, max_read_file_lines, max_read_file_line_len, max_command_output_bytes, builtin_gateway.retry_count, builtin_gateway.defaultChatUrl());
}

/// The context ACP and `vouy ask` give a run: `tui`'s, with the MCP operations
/// of `host`'s catalog (`Catalog.wire`), or none when there is no host.
fn catalogWiredContext(tui: tool_runtime.Context, mcp: ?*mcp_host.Host) tool_runtime.Context {
    var ctx = tui;
    ctx.mcp_ctx = null;
    ctx.mcp_has_tool = null;
    ctx.mcp_tool_name = null;
    ctx.mcp_permission = null;
    ctx.mcp_access_changed = null;
    ctx.mcp_validate_tool = null;
    ctx.mcp_call_tool = null;
    ctx.mcp_search_tools = null;
    ctx.mcp_tool_schema = null;
    ctx.mcp_snapshot_tool = null;
    if (mcp) |h| h.catalog.wire(&ctx);
    return ctx;
}

fn expectSameToolbox(tui: tool_runtime.Context, wired: tool_runtime.Context, arena: Allocator, arguments_json: []const u8) ![]const u8 {
    const call: types.ToolCall = .{ .id = "1", .name = "toolbox", .arguments_json = arguments_json };
    const from_tui = try tool_runtime.executeToolCall(tui, arena, call);
    const from_catalog = try tool_runtime.executeToolCall(wired, arena, call);
    try std.testing.expectEqual(from_catalog.status, from_tui.status);
    try std.testing.expectEqualStrings(from_catalog.model_output, from_tui.model_output);
    return from_tui.model_output;
}

/// Shows `viewer`, fails `prompt` on hidden main, and shows main again, so
/// main's composer holds what the failure left in its kept draft.
fn failPromptWhileMainIsHidden(app: *App, viewer: *app_agents_runtime.ChildAgent, prompt: []const u8) !void {
    try App.AgentsAppRuntime.show(app, viewer);
    try app.main_agent.worker.pushEvent(std.heap.c_allocator, .{ .restore_failed_prompt = @constCast(prompt) });
    try App.AgentsAppRuntime.tickChildren(app, {}, App.tickAgentInContext);
    try App.AgentsAppRuntime.show(app, null);
}

/// Fails `prompt` on main while main is on screen.
fn failPromptOnScreen(app: *App, prompt: []const u8) !void {
    try app.main_agent.worker.pushEvent(std.heap.c_allocator, .{ .restore_failed_prompt = @constCast(prompt) });
    try App.tickAgentInContext({}, app, &app.main_agent);
}

/// Reads the trace file after closing it. The caller owns the returned bytes.
fn readClosedTrace(alloc: std.mem.Allocator, trace_path: []const u8) ![]u8 {
    debug_trace.shutdown();
    var file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), trace_path, .{});
    defer file.close(io_mod.getIo());
    return io_mod.readFileToEnd(alloc, &file, 1024 * 1024);
}

/// Three skills that a `$sk` list shows in this order.
const sk_skills = [_]skill_runtime.Skill{
    .{ .name = "sk-alpha", .description = "first", .path = "/tmp/sk-alpha/SKILL.md", .source = .workspace_shared },
    .{ .name = "sk-beta", .description = "second", .path = "/tmp/sk-beta/SKILL.md", .source = .workspace_shared },
    .{ .name = "sk-gamma", .description = "third", .path = "/tmp/sk-gamma/SKILL.md", .source = .workspace_shared },
};

/// The skill the `$` list on screen highlights, or "" when none shows.
fn shownSkillHighlight(app: *App) []const u8 {
    const text = app.input_runtime.edit_state.input.items;
    if (!app.skills.menu.active or !app.skills.menuVisible(text)) return "";
    const skill = app.skills.selectedMenuSkill(text) orelse return "";
    return skill.name;
}

/// Fails, naming `label` and `fact`, unless `got` is `want`.
fn expectTextNamed(label: []const u8, fact: []const u8, want: []const u8, got: []const u8) !void {
    const alloc = std.testing.allocator;
    const want_line = try alloc.print("{s}: {s} \"{s}\"", .{ label, fact, want });
    defer alloc.free(want_line);
    const got_line = try alloc.print("{s}: {s} \"{s}\"", .{ label, fact, got });
    defer alloc.free(got_line);
    try std.testing.expectEqualStrings(want_line, got_line);
}

/// How main leaves the screen and comes back: the wait card's open, which a
/// `/launch` makes too (`show`); the agent list's Enter; the agent list's
/// preview, which shows each agent it highlights and keeps the one it closes
/// on; or a switch no key starts once the agent on screen ends: the parent's
/// close of the subagent (`closeBranch`), a session switch
/// (`stopSubagentsForSwitch`), or the instance's close (`closeTree`).
const SkillListSwitch = enum { show, agent_list, agent_list_preview, subagent_closed, session_switch, instance_closed };

/// Main's `$` list moves its highlight to sk-gamma, `path` shows another
/// agent, whose own `$` list starts on sk-alpha, and brings main back: main's
/// list shows sk-gamma again, and Enter takes it.
fn expectSkillHighlightStaysWithDraft(path: SkillListSwitch) !void {
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = closingAppForTest(alloc, sink);
    defer deinitClosingApp(&app);
    defer app.instances.agents_menu.deinit(alloc);
    // Main comes back before the children are freed, even after a failed check.
    defer App.AgentsAppRuntime.show(&app, null) catch {};
    app.skills.items = @constCast(&sk_skills);
    defer app.skills.items = &.{};
    const other = if (path == .instance_closed) try addTestInstanceAgent(&app, "second") else try addTestChildAgent(&app, "child-1");
    var parent_host: subagent_tool_host.Runtime = undefined;
    parent_host.alloc = alloc;
    parent_host.admission_mutex = .init;
    parent_host.closed_unseen = .empty;
    parent_host.closed_waiting = .init(false);
    defer {
        for (parent_host.closed_unseen.items) |id| alloc.free(id);
        parent_host.closed_unseen.deinit(alloc);
    }
    defer app.main_agent.session_persistence.subagent_host = null;
    const runtime = App.AgentsAppRuntime;
    const label = @tagName(path);

    try sendTerminalBytes(&app, "use $sk");
    try expectTextNamed(label, "main's list first", "sk-alpha", shownSkillHighlight(&app));
    try sendTerminalBytes(&app, "\x1b[B\x1b[B");
    try expectTextNamed(label, "main's list moved", "sk-gamma", shownSkillHighlight(&app));

    switch (path) {
        .agent_list, .agent_list_preview => {
            try app.openAgentsMenu();
            try std.testing.expect(try runtime.moveMenu(&app, 1, 10));
            if (path == .agent_list) {
                try std.testing.expect(try runtime.submitMenu(&app));
            } else {
                try std.testing.expect(runtime.closeMenu(&app));
            }
        },
        else => try runtime.show(&app, other),
    }
    try std.testing.expect(app.agent_on_screen == other);
    // The other agent's own `$` list starts on its first row.
    try sendTerminalBytes(&app, "$sk");
    const other_shown = shownSkillHighlight(&app);

    switch (path) {
        .show => try runtime.show(&app, null),
        .agent_list, .agent_list_preview => {
            try app.openAgentsMenu();
            try std.testing.expect(try runtime.moveMenu(&app, -1, 10));
            if (path == .agent_list) {
                try std.testing.expect(try runtime.submitMenu(&app));
            } else {
                try std.testing.expect(runtime.closeMenu(&app));
            }
        },
        .subagent_closed => {
            try parent_host.closed_unseen.append(alloc, try alloc.dupe(u8, other.id));
            parent_host.closed_waiting.store(true, .release);
            app.main_agent.session_persistence.subagent_host = &parent_host;
            try std.testing.expect(try runtime.dropClosedSubagents(&app));
        },
        .session_switch => _ = try runtime.stopSubagentsForSwitch(&app, &app.main_agent),
        .instance_closed => try runtime.closeInstance(&app, other),
    }
    try std.testing.expect(app.agent_on_screen == null);
    try expectTextNamed(label, "the other agent's list", "sk-alpha", other_shown);
    try expectTextNamed(label, "main's draft", "use $sk", app.input_runtime.edit_state.input.items);
    try expectTextNamed(label, "main's list back", "sk-gamma", shownSkillHighlight(&app));
    try sendTerminalBytes(&app, "\r");
    const took = std.mem.find(u8, app.input_runtime.edit_state.input.items, "$sk-gamma") != null;
    try expectTextNamed(label, "Enter took", "use $sk-gamma", if (took) "use $sk-gamma" else app.input_runtime.edit_state.input.items);
}

/// When a catalog refresh that drops the skill main's `$` list highlights
/// lands: while main is on screen, right after main came back from a
/// subagent's screen, or while main is off screen.
const SkillDropped = enum { on_screen, after_return, while_hidden };

/// Main's `$` list highlights sk-gamma, and a refresh drops sk-gamma at
/// `when`: the list highlights its first row, sk-alpha, never the skill that
/// took sk-gamma's row, and keeps sk-alpha through the next switch.
fn expectDroppedSkillHighlightsFirstRow(when: SkillDropped) !void {
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{ .alloc = alloc, .shell = .{ .stdout_file = sink } };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer app.input_runtime.deinit(alloc);
    defer App.AgentsAppRuntime.deinitChildren(&app);
    defer app.skills.items = &.{};
    // Main comes back before the children are freed, even after a failed check.
    defer App.AgentsAppRuntime.show(&app, null) catch {};
    const child = try addTestChildAgent(&app, "child-1");
    const label = @tagName(when);
    const without_gamma = [_]skill_runtime.Skill{ sk_skills[0], sk_skills[1] };
    app.skills.items = @constCast(&sk_skills);
    try sendTerminalBytes(&app, "use $sk\x1b[B\x1b[B");
    try expectTextNamed(label, "moved", "sk-gamma", shownSkillHighlight(&app));

    switch (when) {
        .on_screen => {
            app.skills.items = @constCast(&without_gamma);
            App.InputAppRuntime.skillCatalogChanged(&app);
        },
        .after_return => {
            try App.AgentsAppRuntime.show(&app, child);
            try App.AgentsAppRuntime.show(&app, null);
            try expectTextNamed(label, "back before the refresh", "sk-gamma", shownSkillHighlight(&app));
            app.skills.items = @constCast(&without_gamma);
            App.InputAppRuntime.skillCatalogChanged(&app);
        },
        .while_hidden => {
            try App.AgentsAppRuntime.show(&app, child);
            app.skills.items = @constCast(&without_gamma);
            App.InputAppRuntime.skillCatalogChanged(&app);
            try App.AgentsAppRuntime.show(&app, null);
        },
    }
    try expectTextNamed(label, "after the refresh", "sk-alpha", shownSkillHighlight(&app));
    // The draft keeps the first row, not the skill that took sk-gamma's row.
    try App.AgentsAppRuntime.show(&app, child);
    try App.AgentsAppRuntime.show(&app, null);
    try expectTextNamed(label, "after the next switch", "sk-alpha", shownSkillHighlight(&app));
}

/// How a `$` list leaves the draft: Esc hides it, Enter takes its row, or a
/// prompt vouy puts back replaces the text while the list shows.
const SkillListGone = enum { escape, enter, text_replaced };

/// Main's `$` list highlights sk-gamma, and `gone` takes the list away. Then
/// a prompt with a `$` word at the same place fills the composer, as a
/// failed, forked, or launch prompt does: its list starts on its first row.
fn expectGoneSkillListKeepsNothing(gone: SkillListGone) !void {
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{ .alloc = alloc, .shell = .{ .stdout_file = sink } };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer app.input_runtime.deinit(alloc);
    defer App.AgentsAppRuntime.deinitChildren(&app);
    defer app.skills.items = &.{};
    const label = @tagName(gone);
    const input = &app.input_runtime;
    app.skills.items = @constCast(&sk_skills);
    try sendTerminalBytes(&app, "use $sk\x1b[B\x1b[B");
    try expectTextNamed(label, "moved", "sk-gamma", shownSkillHighlight(&app));
    switch (gone) {
        .escape => try sendTerminalBytes(&app, "\x1b[27u"),
        .enter => try sendTerminalBytes(&app, "\r"),
        .text_replaced => {},
    }
    if (gone != .text_replaced) try expectFactNamed(label, "no list shows, so the draft keeps nothing", input.picker.skillHighlight() == null);
    try input.textReplacementState().replace(alloc, "use $sk");
    try expectFactNamed(label, "the new text keeps nothing", input.picker.skillHighlight() == null);
    app.syncSkillListToDraft();
    try expectTextNamed(label, "the new text's list", "sk-alpha", shownSkillHighlight(&app));
}

/// A scrollback handoff that still has rows to write, for tests.
const test_pending_handoff: @FieldType(TranscriptRuntime, "pending_session_scrollback_handoff") = .{
    .remaining_rows = 1,
    .total_rows = 2,
    .terminal_cols = 80,
    .terminal_rows = 24,
};

/// Records each agent the tick visits and the assistant text of every event
/// it takes, in order. Events live in the C allocator, as the worker's own
/// teardown frees what is left in its queue with it.
const HiddenWorkVisits = struct {
    seen: std.ArrayList(*agents.Agent) = .empty,
    texts: std.ArrayList([]u8) = .empty,

    fn record(self: *HiddenWorkVisits, a: *App, agent: *agents.Agent) anyerror!void {
        try self.seen.append(a.alloc, agent);
        var events = agent.worker.takeEvents();
        defer {
            for (events.items) |event| worker_runtime.freeWorkerEvent(std.heap.c_allocator, event);
            events.deinit(std.heap.c_allocator);
        }
        for (events.items) |event| switch (event) {
            .assistant_presentation => |presentation| {
                const text = try a.alloc.dupe(u8, presentation.text);
                errdefer a.alloc.free(text);
                try self.texts.append(a.alloc, text);
            },
            else => {},
        };
    }

    fn deinit(self: *HiddenWorkVisits, alloc: Allocator) void {
        for (self.texts.items) |text| alloc.free(text);
        self.texts.deinit(alloc);
        self.seen.deinit(alloc);
    }
};

fn pushTestText(agent: *agents.Agent, comptime fmt: []const u8, args: anytype) !void {
    var buf: [64]u8 = undefined;
    const text = try std.mem.print(&buf, fmt, args);
    try agent.worker.pushEvent(std.heap.c_allocator, .{ .assistant_presentation = .{ .text = text } });
}

/// Runs the main loop's pass over the hand-offs until `posts` are all on
/// the list (`all_queued`) or none is (`all_withdrawn`), waking on the
/// list's own signal (`Handoffs.changed`), at most `test_wait_limit`.
/// Returns how many of `posts` it saw on the list, under the list's lock,
/// so the test checks the state the wait ended on.
fn waitForHandoffs(app: *App, posts: []app_agents_runtime.Post, want: enum { all_queued, all_withdrawn }) !usize {
    const io = io_mod.getIo();
    const deadline = subagent_tool_host.test_wait_limit.toDeadline(io);
    while (true) {
        App.AgentsAppRuntime.takePosts(app);
        app.child_handoffs.mutex.lockUncancelable(io);
        defer app.child_handoffs.mutex.unlock(io);
        var queued: usize = 0;
        for (posts) |*post| {
            for (app.child_handoffs.posts.items) |item| {
                if (item == post) queued += 1;
            }
        }
        switch (want) {
            .all_queued => if (queued == posts.len) return queued,
            .all_withdrawn => if (queued == 0) return queued,
        }
        app.child_handoffs.changed.waitTimeout(io, &app.child_handoffs.mutex, deadline) catch return switch (want) {
            .all_queued => error.PostsNeverAllQueued,
            .all_withdrawn => error.PostsNeverAllWithdrawn,
        };
    }
}

/// Hands `app` one clipboard packet from the terminal: `body` and its end,
/// `ESC \`.
fn deliverTestClipboardPacket(app: *App, body: []const u8) void {
    const reader = &app.terminal_input_runtime.terminal_clipboard_reader;
    reader.beginPacket(app.alloc, 10);
    for (body) |byte| _ = reader.feedOwnedByte(app.alloc, byte, 10);
    for ("\x1b\\") |byte| _ = reader.feedOwnedByte(app.alloc, byte, 10);
}

/// The terminal's paste event with only text on its clipboard, then, once
/// vouy asks for it, the text `pasted_b64`.
fn deliverTestPasteEvent(app: *App, pasted_b64: []const u8) !void {
    deliverTestClipboardPacket(app, "type=read:status=OK:pw=c2VjcmV0MTIz");
    deliverTestClipboardPacket(app, "type=read:status=DATA:mime=Lg==;dGV4dC9wbGFpbg==");
    deliverTestClipboardPacket(app, "type=read:status=DONE");
    try App.TerminalClipboardAppRuntime.collectFacts(app);
    if (!app.terminal_input_runtime.terminal_clipboard_reader.pending()) return;
    deliverTestClipboardPacket(app, "type=read:status=OK");
    var data_buf: [128]u8 = undefined;
    var data: std.Io.Writer = .fixed(&data_buf);
    try data.print("type=read:status=DATA:mime=dGV4dC9wbGFpbg==;{s}", .{pasted_b64});
    deliverTestClipboardPacket(app, data.buffered());
    deliverTestClipboardPacket(app, "type=read:status=DONE");
    try App.TerminalClipboardAppRuntime.collectFacts(app);
}

/// A sign-in that waits on its browser step and also takes a pasted code.
fn enterTestCodeSignIn(app: *App) !void {
    const login_flow = @import("core/auth/login_flow.zig");
    const oauth = @import("core/auth/oauth.zig");
    const fake_sign_in = struct {
        fn poll(
            _: ?*anyopaque,
            _: std.mem.Allocator,
            _: oauth_transport.Provider,
            _: oauth.Metadata,
            _: []const u8,
            _: []const u8,
            _: *std.atomic.Value(bool),
            _: std.Io.Clock.Timestamp,
        ) !oauth.PollResult {
            return .pending;
        }
        fn accept(_: ?*anyopaque, _: std.mem.Allocator, _: []const u8) !void {}
    };
    const alloc = app.alloc;
    const prepared: login_flow.PreparedLogin = .{
        .metadata = .{
            .issuer = try alloc.dupe(u8, "https://issuer.test"),
            .device_authorization_endpoint = try alloc.dupe(u8, "https://issuer.test/authorize"),
            .token_endpoint = try alloc.dupe(u8, "https://issuer.test/token"),
        },
        .device = .{
            .device_code = try alloc.dupe(u8, "device-code"),
            .user_code = try alloc.dupe(u8, ""),
            .verification_uri = try alloc.dupe(u8, "https://issuer.test/authorize"),
            .expires_in = 300,
            .interval = 1,
        },
        .client_id = try alloc.dupe(u8, "client-id"),
    };
    try std.testing.expect(try app.auth.sign_in_flow.startPrepared(alloc, prepared, .{
        .poll = .{ .poll_device_token = fake_sign_in.poll },
        .submit_manual_code = fake_sign_in.accept,
    }));
    app.auth.picker_active = true;
    app.auth.picker_stage = .sign_in;
    app.auth.sign_in_source = .grok_subscription;
}

const TestPromptUnderList = enum { none, question, wait_card };

/// Shows `prompt` on the main agent, then opens the agent list over it.
fn openTestAgentListOver(app: *App, prompt: TestPromptUnderList) !void {
    const listed = try addTestChildAgent(app, "listed-id");
    listed.name = try app.alloc.dupe(u8, "listed");
    switch (prompt) {
        .none => {},
        .wait_card => app.main_agent.wait_card_prompt.active = true,
        .question => {
            const options = [_]types.QuestionOption{.{ .label = "Alpha", .description = null }};
            const entries = [_]types.QuestionBatchEntry{.{ .question = "Pick one?", .options = &options }};
            try app.main_agent.question_prompt.syncFrom(app.alloc, &entries);
        },
    }
    try app.openAgentsMenu();
}

fn expectTestPromptShowing(app: *App, prompt: TestPromptUnderList) !void {
    try std.testing.expect(switch (prompt) {
        .none => true,
        .wait_card => app.main_agent.wait_card_prompt.isActive(),
        .question => app.main_agent.question_prompt.isActive(),
    });
}

// The terminal's paste event goes where a bracketed paste goes: to the
// surface on top (`composer_menu.Menus.top`), here the sign-in picker over
// the agent list, which stays open under it.
// The list alone on top takes a paste event as it takes a bracketed paste:
// it closes on the agent it shows, and the paste goes to that agent's prompt
// or draft.
/// What main's "waiting on N subagents" row counts, with `children` owned by
/// main. The host is only compared, never read, so it is set for this call
/// alone: the list reads a host it is given.
fn waitCountOwnedByMain(app: *App, children: []const *app_agents_runtime.ChildAgent) usize {
    var owner_host: subagent_tool_host.Runtime = undefined;
    app.main_agent.session_persistence.subagent_host = &owner_host;
    for (children) |child| child.parent_host = &owner_host;
    defer {
        app.main_agent.session_persistence.subagent_host = null;
        for (children) |child| child.parent_host = null;
    }
    return App.AgentsAppRuntime.subagentWaitCount(app);
}

/// The state the agent list shows for the row named `name`. The list puts an
/// agent that waits for the user first, so a row's place does not name it.
fn menuRowState(projection: anytype, name: []const u8) ![]const u8 {
    for (projection.rows) |row| if (std.mem.eql(u8, row.name, name)) return row.state;
    return error.RowNotListed;
}

/// The screen's rows as the shell last drew them, one line each. The activity
/// row's bullet blinks with the clock, so it reads as `*`, and the turn row's
/// clock is left out.
fn screenRowsForTest(alloc: std.mem.Allocator, app: *App) ![]u8 {
    const grid = app.shell.shadow_vt.?;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var row_text: std.ArrayList(u8) = .empty;
    defer row_text.deinit(alloc);
    for (1..grid.rows + 1) |row| {
        row_text.clearRetainingCapacity();
        try grid.rowTextTrimmed(@intCast(row), &row_text);
        if (std.mem.startsWith(u8, row_text.items, "  waiting on ")) row_text.items[0] = '*';
        if (std.mem.startsWith(u8, row_text.items, "• waiting on ")) try row_text.replaceRange(alloc, 0, "•".len, "*");
        for ([_][]const u8{ "Working", "Thinking" }) |word| {
            if (std.mem.startsWith(u8, row_text.items, "  ") and std.mem.startsWith(u8, row_text.items[2..], word)) row_text.items[0] = '*';
            if (std.mem.startsWith(u8, row_text.items, "• ") and std.mem.startsWith(u8, row_text.items["• ".len..], word)) try row_text.replaceRange(alloc, 0, "•".len, "*");
            if (std.mem.startsWith(u8, row_text.items, "* ") and std.mem.startsWith(u8, row_text.items[2..], word)) row_text.shrinkRetainingCapacity("* ".len + word.len);
        }
        try out.appendSlice(alloc, row_text.items);
        try out.append(alloc, '\n');
    }
    return out.toOwnedSlice(alloc);
}

fn flushFrameForTest(app: *App) !void {
    app.shell.render_requests.request(.footer);
    try app.flushRequestedFrame();
}

/// Sends `bytes` to `app` one at a time, as the terminal does, so each goes
/// through the decoder and the open list's key routing.
fn sendTerminalBytes(app: *App, bytes: []const u8) !void {
    for (bytes) |byte| try App.InputAppRuntime.handleTerminalByteWithLimits(app, byte, App.input_limits, max_prompt_history);
}

/// Sends `key`, a whole key's bytes, `count` times.
fn sendTerminalKey(app: *App, key: []const u8, count: usize) !void {
    for (0..count) |_| try sendTerminalBytes(app, key);
}

/// Fails, saying after which step, unless the list has armed a close for
/// `expected`, or for nothing when it is null.
fn expectArmedFor(app: *App, expected: ?*app_agents_runtime.ChildAgent, step: []const u8) !void {
    const armed: ?*app_agents_runtime.ChildAgent = if (app.instances.agents_menu.close_armed) |listed| listed.agent else null;
    if (armed == expected) return;
    const alloc = std.testing.allocator;
    const want = try alloc.print("after {s}: a close is armed for {s}", .{
        step,
        if (expected) |child| child.displayName() else "nothing",
    });
    defer alloc.free(want);
    const got = try alloc.print("after {s}: a close is armed for {s}", .{
        step,
        if (armed) |child| child.displayName() else "nothing",
    });
    defer alloc.free(got);
    try std.testing.expectEqualStrings(want, got);
    return error.TestUnexpectedResult;
}

/// The most bytes of an input that `fuzzAgentsMenu` reads. A saved input past it
/// reads as empty.
const agents_menu_selection_buffer_bytes = 96;

/// One fuzzed run of the agent list over the real runtime, as
/// tests/tla/agents_menu/spec/AgentsMenu.tla models it. Each input byte is a
/// step, its low three bits naming it: open the list, move its highlight
/// down or up, press Enter or Esc, start a subagent, drop one (showing the
/// row above it first when it is on screen, as a close does), or reorder
/// two. A step with the top bit set first switches screens with the list
/// closed. The bytes after a drop, a reorder, or a switch pick the agents.
/// After every step, while the list is open, the highlight is on the agent it
/// was on, or on the agent on screen once that one was dropped, and that
/// agent is the one on screen (PreviewOnMove). The agent on screen changed
/// only on a move, Enter, Esc, a switch, or a drop of the agent on screen. Up
/// on the first row closed the list and kept it (UpOnTopCloses). Esc showed
/// the agent the list opened on, or kept the agent shown once that one was
/// dropped, even when a new agent took the dropped one's address
/// (BackToOrigin).
fn fuzzAgentsMenu(_: void, smith: *std.testing.Smith) !void {
    var input: [agents_menu_selection_buffer_bytes]u8 = undefined;
    const bytes = input[0..smith.slice(&input)];
    var at: usize = 0;
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{ .alloc = alloc, .shell = .{ .stdout_file = sink } };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer app.input_runtime.deinit(alloc);
    defer App.AgentsAppRuntime.deinitChildren(&app);
    defer app.instances.agents_menu.deinit(alloc);
    const runtime = App.AgentsAppRuntime;
    const ChildAgent = app_agents_runtime.ChildAgent;
    var order: std.ArrayList(?*ChildAgent) = .empty;
    defer order.deinit(alloc);
    // The agent the highlight must be on while the list is open.
    var expected: ?*ChildAgent = null;
    // The agent the list opened on, while it is open and not dropped.
    var origin: ?*ChildAgent = null;
    var origin_open = false;
    var ids: usize = 0;
    while (at < bytes.len) {
        const step = bytes[at];
        at += 1;
        const screen_before = app.agent_on_screen;
        var screen_may_change = false;
        // With the list closed, the person can still switch another way.
        if (step & 0x80 != 0 and !runtime.menuActive(&app) and app.child_agents.items.len > 0) {
            try runtime.show(&app, app.child_agents.items[pickIndex(bytes, &at, app.child_agents.items.len)]);
            screen_may_change = true;
        }
        const open = runtime.menuActive(&app);
        switch (step & 0x07) {
            0 => if (!open) {
                try runtime.openMenu(&app);
                expected = app.agent_on_screen;
                origin = app.agent_on_screen;
                origin_open = true;
            },
            1, 2 => |key| if (open) {
                order.clearRetainingCapacity();
                try runtime.switchList(&app, &order);
                const from = indexOfAgent(order.items, expected).?;
                _ = try runtime.moveMenu(&app, if (key == 1) 1 else -1, 10);
                if (key == 2 and from == 0) {
                    try std.testing.expect(!runtime.menuActive(&app));
                } else {
                    expected = order.items[if (key == 1) @min(from + 1, order.items.len - 1) else from - 1];
                    try std.testing.expect(app.agent_on_screen == expected);
                    screen_may_change = true;
                }
            },
            3 => if (open) {
                _ = try runtime.submitMenu(&app);
                try std.testing.expect(app.agent_on_screen == expected);
            },
            4 => if (open) {
                _ = try runtime.backMenu(&app);
                if (origin_open) {
                    try std.testing.expect(app.agent_on_screen == origin);
                    screen_may_change = true;
                }
            },
            5 => if (app.child_agents.items.len < 6) {
                var buf: [16]u8 = undefined;
                ids += 1;
                _ = try addTestChildAgent(&app, try std.mem.print(&buf, "agent-{d}", .{ids}));
            },
            6 => if (app.child_agents.items.len > 0) {
                const child = app.child_agents.items[pickIndex(bytes, &at, app.child_agents.items.len)];
                if (app.agent_on_screen == child) {
                    // Main's row is first, so a subagent always has a row above it.
                    order.clearRetainingCapacity();
                    try runtime.switchList(&app, &order);
                    try runtime.show(&app, order.items[indexOfAgent(order.items, child).? - 1]);
                    screen_may_change = true;
                }
                _ = runtime.dropHosted(&app, child);
                if (expected == child) expected = app.agent_on_screen;
                if (origin == child) origin_open = false;
            },
            7 => if (app.child_agents.items.len > 1) {
                const from = pickIndex(bytes, &at, app.child_agents.items.len);
                const to = pickIndex(bytes, &at, app.child_agents.items.len);
                const child = app.child_agents.orderedRemove(from);
                app.child_agents.insertAssumeCapacity(to, child);
            },
            else => unreachable,
        }
        if (!runtime.menuActive(&app)) origin_open = false;
        if (!screen_may_change) try std.testing.expect(app.agent_on_screen == screen_before);
        if (runtime.menuActive(&app)) {
            order.clearRetainingCapacity();
            try runtime.switchList(&app, &order);
            try std.testing.expect(app.instances.agents_menu.selected < order.items.len);
            try std.testing.expect(order.items[app.instances.agents_menu.selected] == expected);
            try std.testing.expect(app.agent_on_screen == expected);
        }
    }
}

/// The next input byte as an index below `len`, or 0 past the input's end.
fn pickIndex(bytes: []const u8, at: *usize, len: usize) usize {
    if (at.* >= bytes.len) return 0;
    defer at.* += 1;
    return bytes[at.*] % len;
}

fn indexOfAgent(order: []const ?*app_agents_runtime.ChildAgent, agent: ?*app_agents_runtime.ChildAgent) ?usize {
    for (order, 0..) |entry, index| if (entry == agent) return index;
    return null;
}

/// What the tests of a subagent's end build: an app that writes its tab title
/// to /dev/null, and the cleanup its parts need, in the order they need it.
/// Its children point at its `app`, so it stays where `init` built it.
const EndsFixture = struct {
    sink: std.Io.File,
    app: App,

    fn init(self: *EndsFixture) !void {
        // A switch writes the tab title, so keep it off the test runner's stdout.
        self.sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
        self.app = .{ .alloc = std.testing.allocator, .shell = .{ .stdout_file = self.sink } };
    }

    fn deinit(self: *EndsFixture) void {
        const alloc = std.testing.allocator;
        self.app.instances.agents_menu.deinit(alloc);
        App.AgentsAppRuntime.deinitChildren(&self.app);
        self.app.input_runtime.deinit(alloc);
        self.app.pacer.deinit(alloc);
        self.app.shell.deinit(alloc);
        self.sink.close(std.testing.io);
    }
};

/// A crash save while another thread holds a subagent's worker lock and its
/// host's admission lock, as a busy turn and a host call do.
const BusySubagentCrash = struct {
    app: *App,
    child: *app_agents_runtime.ChildAgent,
    host: *subagent_tool_host.Runtime,
    held: std.Io.Event = .unset,
    release: std.Io.Event = .unset,
    finished: std.Io.Event = .unset,
    saved: ?trace_report.SavedCrashReport = null,
    failure: ?anyerror = null,

    fn hold(self: *BusySubagentCrash) void {
        const io = io_mod.getIo();
        self.child.agent.worker.worker_mutex.lockUncancelable(io);
        defer self.child.agent.worker.worker_mutex.unlock(io);
        self.host.admission_mutex.lockUncancelable(io);
        defer self.host.admission_mutex.unlock(io);
        self.held.set(io);
        self.release.waitUncancelable(io);
    }

    fn save(self: *BusySubagentCrash) void {
        defer self.finished.set(io_mod.getIo());
        self.saved = self.app.writeCrashReport(error.Unexpected) catch |err| {
            self.failure = err;
            return;
        };
    }
};

/// A subagent host whose children never run, for tests that use only its
/// locks.
const IdleSubagentHost = struct {
    const authority = @import("core/subagent/authority.zig");

    fn create(alloc: Allocator, parent: *@import("core/subagent/child_state.zig").TestParent) !*subagent_tool_host.Runtime {
        return subagent_tool_host.Runtime.create(alloc, &parent.children, .{ .resolve_fn = resolve }, .{ .run_fn = run });
    }

    fn resolve(_: ?*anyopaque, a: Allocator, _: []const u8) authority.HostResolveError!authority.HostAuthority {
        return authority.HostAuthority.capture(a, &.{}, &.{}, .{}, &.{});
    }

    fn run(_: ?*anyopaque, _: *subagent_execution.TurnContext, _: subagent_domain.QueuedMessage, _: subagent_domain.AdmissionSnapshot, _: *std.atomic.Value(bool)) subagent_execution.ServiceError!subagent_execution.RunOutcome {
        return error.ProviderFailed;
    }
};

/// Saves a crash report while subagent `busy-child`, on screen or not, and
/// its host are busy, and checks that the save does not wait for them and
/// says what it could not read.
fn expectCrashReportSkipsBusySubagent(on_screen: bool) !void {
    const alloc = std.testing.allocator;
    const child_state = @import("core/subagent/child_state.zig");
    const testing_event = @import("core/shared/testing_event.zig");
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(home);
    const test_home = try TestHome.install(alloc, home);
    defer test_home.deinit();
    var parent: child_state.TestParent = undefined;
    try parent.init(alloc);
    defer parent.deinit();
    const parent_host = try IdleSubagentHost.create(alloc, &parent);
    defer parent_host.deinit();

    var fixture: EndsFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const app = &fixture.app;
    const child = try addTestChildAgent(app, "busy-child");
    child.parent_host = parent_host;
    if (on_screen) try App.AgentsAppRuntime.show(app, child);

    var crash: BusySubagentCrash = .{ .app = app, .child = child, .host = parent_host };
    const holder = try std.Thread.spawn(.{}, BusySubagentCrash.hold, .{&crash});
    const held = testing_event.setInTime(&crash.held);
    const saver = try std.Thread.spawn(.{}, BusySubagentCrash.save, .{&crash});
    const finished = testing_event.setInTime(&crash.finished);
    crash.release.set(io_mod.getIo());
    holder.join();
    saver.join();
    defer if (crash.saved) |saved| alloc.free(saved.path);
    try std.testing.expect(held);
    if (!finished) return error.CrashReportWaitedOnBusySubagent;
    if (crash.failure) |err| return err;

    const report_max_bytes: usize = 16 * 1024 * 1024;
    var file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), crash.saved.?.path, .{});
    defer file.close(io_mod.getIo());
    const report = try io_mod.readFileToEnd(alloc, &file, report_max_bytes);
    defer alloc.free(report);
    var worker_seen = false;
    var registry_seen = false;
    var row_seen = false;
    var lines = std.mem.splitScalar(u8, report, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        defer parsed.deinit();
        const record = parsed.value.object;
        const kind = try crashReportText(record, "type");
        if (std.mem.eql(u8, kind, "current_state")) {
            // The screen's worker is the subagent's when it is on screen.
            const worker = (record.get("worker") orelse return error.TestExpectedWorker).object;
            if (on_screen) {
                try std.testing.expectEqualStrings("unavailable", try crashReportText(worker, "status"));
            } else {
                try std.testing.expect(worker.get("processing") != null);
            }
            worker_seen = true;
        } else if (std.mem.eql(u8, kind, "subagents")) {
            const registry = (record.get("registry") orelse return error.TestExpectedRegistry).object;
            try std.testing.expectEqualStrings("skipped", try crashReportText(registry, "status"));
            try std.testing.expectEqualStrings("crash_report", try crashReportText(registry, "reason"));
            registry_seen = true;
        } else if (std.mem.eql(u8, kind, "subagent") and std.mem.eql(u8, try crashReportText(record, "session_id"), "busy-child")) {
            try std.testing.expectEqualStrings("unavailable", try crashReportText(record, "state"));
            try std.testing.expectEqualStrings("unknown", try crashReportText(record, "activity"));
            try std.testing.expectEqualStrings("unknown", try crashReportText(record, "last_outcome"));
            row_seen = true;
        }
    }
    try std.testing.expect(worker_seen);
    try std.testing.expect(registry_seen);
    try std.testing.expect(row_seen);
}

/// Field `name` of a crash report record, which must be a string.
fn crashReportText(record: std.json.ObjectMap, name: []const u8) ![]const u8 {
    const value = record.get(name) orelse return error.TestExpectedField;
    return switch (value) {
        .string => |text| text,
        else => error.TestExpectedString,
    };
}

/// Takes a `/trace` snapshot on a thread of its own, so a test can hold what
/// the snapshot must not wait on (`BusySubagentCrash.hold`).
const BusyTraceSnapshot = struct {
    app: *App,
    finished: std.Io.Event = .unset,
    snapshot: ?trace_report.Snapshot = null,
    failure: ?anyerror = null,

    fn take(self: *BusyTraceSnapshot) void {
        defer self.finished.set(io_mod.getIo());
        self.snapshot = trace_report.snapshot(std.testing.allocator, self.app) catch |err| {
            self.failure = err;
            return;
        };
    }
};

/// Takes a `/trace` snapshot while subagent `busy-child`, on screen or not,
/// and its host are busy, and checks that it does not wait for them and says
/// what it could not read.
fn expectTraceSnapshotSkipsBusySubagent(on_screen: bool) !void {
    const alloc = std.testing.allocator;
    const child_state = @import("core/subagent/child_state.zig");
    const testing_event = @import("core/shared/testing_event.zig");
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(home);
    const test_home = try TestHome.install(alloc, home);
    defer test_home.deinit();
    var parent: child_state.TestParent = undefined;
    try parent.init(alloc);
    defer parent.deinit();
    const parent_host = try IdleSubagentHost.create(alloc, &parent);
    defer parent_host.deinit();

    var fixture: EndsFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const app = &fixture.app;
    const child = try addTestChildAgent(app, "busy-child");
    child.parent_host = parent_host;
    if (on_screen) try App.AgentsAppRuntime.show(app, child);

    var busy: BusySubagentCrash = .{ .app = app, .child = child, .host = parent_host };
    var trace: BusyTraceSnapshot = .{ .app = app };
    const holder = try std.Thread.spawn(.{}, BusySubagentCrash.hold, .{&busy});
    const held = testing_event.setInTime(&busy.held);
    const taker = try std.Thread.spawn(.{}, BusyTraceSnapshot.take, .{&trace});
    const finished = testing_event.setInTime(&trace.finished);
    busy.release.set(io_mod.getIo());
    holder.join();
    taker.join();
    defer if (trace.snapshot) |*taken| taken.deinit(alloc);
    try std.testing.expect(held);
    if (!finished) return error.TraceWaitedOnBusySubagent;
    if (trace.failure) |err| return err;

    var worker_seen = false;
    var registry_seen = false;
    var row_seen = false;
    var lines = std.mem.splitScalar(u8, trace.snapshot.?.bytes, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        defer parsed.deinit();
        const record = parsed.value.object;
        const kind = try crashReportText(record, "type");
        if (std.mem.eql(u8, kind, "current_state")) {
            const worker = (record.get("worker") orelse return error.TestExpectedWorker).object;
            if (on_screen) {
                try std.testing.expectEqualStrings("unavailable", try crashReportText(worker, "status"));
            } else {
                try std.testing.expect(worker.get("processing") != null);
            }
            worker_seen = true;
        } else if (std.mem.eql(u8, kind, "subagents")) {
            // `/trace` reads the host's registry only while its locks are free.
            const registry = (record.get("registry") orelse return error.TestExpectedRegistry).object;
            try std.testing.expectEqualStrings("unavailable", try crashReportText(registry, "status"));
            try std.testing.expectEqualStrings("lock_busy", try crashReportText(registry, "reason"));
            registry_seen = true;
        } else if (std.mem.eql(u8, kind, "subagent") and std.mem.eql(u8, try crashReportText(record, "session_id"), "busy-child")) {
            try std.testing.expectEqualStrings("unavailable", try crashReportText(record, "state"));
            row_seen = true;
        }
    }
    try std.testing.expect(worker_seen);
    try std.testing.expect(registry_seen);
    try std.testing.expect(row_seen);
}

/// Trace steps that hold the job until the test lets it go, so a test can act
/// while a `/trace` runs. They write no file.
const HeldTraceSteps = struct {
    release: std.atomic.Value(u32) = .init(0),

    fn steps(self: *HeldTraceSteps) app_trace_job_runtime.Steps {
        return .{ .context = self, .finish_fn = finish, .write_fn = write, .publish_fn = publish, .discard_fn = discard, .clipboard = host.unavailable_clipboard };
    }

    fn finish(context: ?*anyopaque, alloc: Allocator, _: *const trace_report.Snapshot, cancel: *std.atomic.Value(bool)) anyerror!trace_report.BuiltTrace {
        const self: *HeldTraceSteps = @ptrCast(@alignCast(context.?));
        while (self.release.load(.acquire) == 0 and !cancel.load(.acquire)) {
            io_mod.getIo().futexWait(u32, &self.release.raw, 0) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
            };
        }
        return .{ .bytes = try alloc.dupe(u8, ""), .crash = null };
    }

    fn write(_: ?*anyopaque, _: Allocator, _: []const u8) anyerror!trace_report.WrittenTrace {
        return error.TestWritesNoTrace;
    }

    fn publish(_: ?*anyopaque, _: *const trace_report.WrittenTrace) anyerror!void {
        return error.TestWritesNoTrace;
    }

    fn discard(_: ?*anyopaque, _: *const trace_report.WrittenTrace) void {}

    fn letGo(self: *HeldTraceSteps) void {
        self.release.store(1, .release);
        io_mod.getIo().futexWake(u32, &self.release.raw, std.math.maxInt(u32));
    }
};

/// Saves a crash report on a thread of its own, so a test can hold what the
/// save must not wait on, see whether the save finished within the test limit,
/// and then let go, so the thread always ends.
const CrashSave = struct {
    const testing_event = @import("core/shared/testing_event.zig");

    app: *App,
    thread: std.Thread = undefined,
    finished: std.Io.Event = .unset,
    saved: ?trace_report.SavedCrashReport = null,
    failure: ?anyerror = null,

    fn start(self: *CrashSave) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn run(self: *CrashSave) void {
        defer self.finished.set(io_mod.getIo());
        self.saved = self.app.writeCrashReport(error.Unexpected) catch |err| {
            self.failure = err;
            return;
        };
    }

    /// Whether the save finished within `testing_event.setInTime`'s limit.
    fn finishedInTime(self: *CrashSave) bool {
        return testing_event.setInTime(&self.finished);
    }

    /// Waits for the save to end and returns the report it saved, which the
    /// caller owns.
    fn report(self: *CrashSave, alloc: Allocator) ![]u8 {
        self.thread.join();
        if (self.failure) |err| return err;
        const saved = self.saved.?;
        defer alloc.free(saved.path);
        return readSavedCrashReport(alloc, saved.path);
    }
};

/// The crash report saved at `path`, read whole. The caller owns it.
fn readSavedCrashReport(alloc: Allocator, path: []const u8) ![]u8 {
    const report_max_bytes: usize = 16 * 1024 * 1024;
    var file = try std.Io.Dir.openFileAbsolute(io_mod.getIo(), path, .{});
    defer file.close(io_mod.getIo());
    return io_mod.readFileToEnd(alloc, &file, report_max_bytes);
}

/// The records of a JSON Lines report, parsed into `arena`.
fn reportRecords(arena: Allocator, report: []const u8) ![]const std.json.ObjectMap {
    var records: std.ArrayList(std.json.ObjectMap) = .empty;
    var lines = std.mem.splitScalar(u8, report, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const value = try std.json.parseFromSliceLeaky(std.json.Value, arena, line, .{ .allocate = .alloc_always });
        try records.append(arena, value.object);
    }
    return records.items;
}

/// The one record of type `kind`.
fn reportRecord(records: []const std.json.ObjectMap, kind: []const u8) !std.json.ObjectMap {
    return reportRecordWith(records, kind, "type", kind);
}

/// The one record of type `kind` whose text field `key` is `value`.
fn reportRecordWith(records: []const std.json.ObjectMap, kind: []const u8, key: []const u8, value: []const u8) !std.json.ObjectMap {
    var found: ?std.json.ObjectMap = null;
    for (records) |record| {
        if (!std.mem.eql(u8, try crashReportText(record, "type"), kind)) continue;
        if (!std.mem.eql(u8, try crashReportText(record, key), value)) continue;
        if (found != null) return error.TestExpectedOneRecord;
        found = record;
    }
    return found orelse error.TestExpectedRecord;
}

fn reportRecordCount(records: []const std.json.ObjectMap, kind: []const u8) !usize {
    var count: usize = 0;
    for (records) |record| {
        if (std.mem.eql(u8, try crashReportText(record, "type"), kind)) count += 1;
    }
    return count;
}

/// Checks that a report lists the one session approval the permission tests
/// give: `shell` for `zig build`.
fn expectReportListsApproval(report: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const records = try reportRecords(arena_state.allocator(), report);
    const permissions_record = try reportRecord(records, "permissions");
    try std.testing.expectEqual(@as(i64, 1), (permissions_record.get("grants") orelse return error.TestExpectedField).integer);
    try std.testing.expect(permissions_record.get("status") == null);
    const grant = try reportRecord(records, "permission_grant");
    try std.testing.expectEqualStrings("shell", try crashReportText(grant, "tool"));
    try std.testing.expectEqualStrings("zig build", try crashReportText(grant, "target"));
}

/// Writes `data` at `path`, making its folder.
fn writeTestProfileFile(path: []const u8, data: []const u8) !void {
    if (std.Io.Dir.path.dirname(path)) |dir| try std.Io.Dir.cwd().createDirPath(std.testing.io, dir);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = data });
}

/// The one record of `kind` in `report`, a trace's JSON Lines. Caller frees it.
fn traceRecordOf(alloc: Allocator, report: []const u8, kind: []const u8) !std.json.Parsed(std.json.Value) {
    var lines = std.mem.splitScalar(u8, report, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, alloc, line, .{});
        const record_type = parsed.value.object.get("type") orelse {
            parsed.deinit();
            continue;
        };
        if (record_type == .string and std.mem.eql(u8, record_type.string, kind)) return parsed;
        parsed.deinit();
    }
    return error.TestRecordMissing;
}

fn testChildRun(
    alloc: Allocator,
    resolver: *@import("core/subagent/authority.zig").Resolver,
    ultrafast_mode: bool,
    credential: ?credentials.Credential,
) !agents.ChildRun {
    return .{
        .child_id = try alloc.dupe(u8, "child-1"),
        .admission = .{
            .parent_id = try alloc.dupe(u8, "main-session"),
            .source_id = try alloc.dupe(u8, "main-session"),
            .model = try alloc.dupe(u8, "child/model"),
            .effort = types.ReasoningEffort.literal("high"),
            .ultrafast_mode = ultrafast_mode,
            .permission_mode = .ask,
            .tool_names = try alloc.alloc([]u8, 0),
            .rules = .{},
            .grants = try alloc.alloc(types.PermissionGrant, 0),
            .integration_names = try alloc.alloc([]u8, 0),
        },
        .authority_resolver = resolver,
        .system_prompt = try alloc.dupe(u8, "SYSTEM_WITH_CHILD_INSTRUCTIONS"),
        .root_user_intent_context = try alloc.dupe(u8, "ROOT_REQUEST"),
        .credential = credential,
    };
}

/// An `App` for a test of session approvals. `deinit` stops the subagents the
/// test added, frees the approvals, and tears the `App` down in the order it
/// needs.
const ApprovalsFixture = struct {
    app: App,

    fn deinit(self: *ApprovalsFixture) void {
        App.AgentsAppRuntime.shutdownChildren(&self.app);
        app_permission_runtime.Runtime(App).deinitSessionGrants(&self.app, &self.app.main_agent);
        App.AgentsAppRuntime.deinitChildren(&self.app);
        self.app.pacer.deinit(self.app.alloc);
        self.app.shell.deinit(self.app.alloc);
    }
};

/// A subagent that owns the host `reporter`, with a run installed so that a
/// report for it can build its turn. Clear `session_persistence.subagent_host`
/// before the app is torn down.
fn addReportTarget(
    app: *App,
    id: []const u8,
    reporter: *subagent_tool_host.Runtime,
    resolver: *@import("core/subagent/authority.zig").Resolver,
) !*app_agents_runtime.ChildAgent {
    const child = try addTestChildAgent(app, id);
    const credential = credentials.Credential{
        .token = try app.alloc.dupe(u8, "CHILD_TOKEN"),
        .source = .stored_key,
    };
    try App.AgentsAppRuntime.installChildRun(app, child, try testChildRun(app.alloc, resolver, false, credential));
    child.agent.session_persistence.subagent_host = reporter;
    return child;
}

fn postTestReport(app: *App, reporter: *subagent_tool_host.Runtime, output: []const u8) !void {
    try app_agents_runtime.postDelivery(&app.child_handoffs, reporter, .{ .report = .{
        .agent = "worker",
        .child_id = "c1",
        .work_id = "w1",
        .outcome = .completed,
        .output = output,
    } }, null);
}

/// A subagent named "reviewer" that answers each message at once, on a real
/// host, for the tests below.
const AnsweringReviewer = struct {
    const authority = @import("core/subagent/authority.zig");
    const model_contract = @import("core/subagent/model_contract.zig");
    const session_language = @import("core/session/session.zig").ConversationLanguage;

    fn resolve(_: ?*anyopaque, a: Allocator, _: []const u8) authority.HostResolveError!authority.HostAuthority {
        return authority.HostAuthority.capture(a, &.{}, &.{}, .{}, &.{});
    }

    fn run(_: ?*anyopaque, turn: *subagent_execution.TurnContext, message: subagent_domain.QueuedMessage, _: subagent_domain.AdmissionSnapshot, _: *std.atomic.Value(bool)) subagent_execution.ServiceError!subagent_execution.RunOutcome {
        if (!turn.worker.beginDirectProcessing(1)) return error.ProviderFailed;
        turn.commit(turn.active_work_id.?, .{ .assistant = .{
            .user = .{ .text = message.content },
            .assistant = @constCast("CHILD_OK"),
        } }) catch return error.ProviderFailed;
        return .completed;
    }

    /// The parent's `subagent` call that messages "reviewer". Returns the
    /// tool result's body, in `arena`.
    fn send(arena: Allocator, parent_host: *subagent_tool_host.Runtime, caller_id: []const u8, invocation_id: []const u8) ![]const u8 {
        var request = try model_contract.validateRequest(std.testing.allocator, .{ .message = .{ .agent = "reviewer", .message = "look" } });
        defer request.deinit(std.testing.allocator);
        const result = try parent_host.executeManaged(arena, &request, .{
            .caller_id = caller_id,
            .invocation_id = invocation_id,
            .defaults = .{ .provider = .gateway, .model = "parent-model", .effort = .auto, .conversation_language = session_language.literal("en") },
            .max_result_bytes = 4096,
            .timestamp_ms = 1,
        });
        return result.body;
    }

    fn id(arena: Allocator, parent_host: *subagent_tool_host.Runtime) ![]const u8 {
        var lock = parent_host.managed.state_store.acquireLock();
        defer lock.release();
        var registry = try parent_host.managed.state_store.load(arena);
        return arena.dupe(u8, registry.findPersistent("reviewer").?.id);
    }
};

/// The lines of a saved session's log that hold `needle`.
fn countLogLines(alloc: Allocator, tp: *@import("core/subagent/child_state.zig").TestParent, needle: []const u8) !usize {
    const log_path = try std.Io.Dir.path.join(alloc, &.{ ".vouy", "sessions", "v2", tp.parent.id(), "log.jsonl" });
    defer alloc.free(log_path);
    const bytes = try tp.tmp.dir.readFileAlloc(io_mod.getIo(), log_path, alloc, .limited(1 << 20));
    defer alloc.free(bytes);
    return std.mem.count(u8, bytes, needle);
}

/// Turn N, streamed to `tp.parent` the way an agent's worker writes it, has
/// finished and the loop has not committed it. A report that missed the turn
/// is then posted to the agent. `gated` is whether the agent's worker has
/// the commit gate on, as the app's threads do. The loop commits turn N
/// through the app's own path, which acknowledges it. `spawn_child` makes a
/// subagent during turn N.
fn runReportBetweenFinishAndCommit(
    alloc: Allocator,
    tp: *@import("core/subagent/child_state.zig").TestParent,
    gated: bool,
    spawn_child: bool,
) !void {
    const session = tp.parent;
    var app = App{ .alloc = alloc };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer App.AgentsAppRuntime.deinitChildren(&app);
    var reporter: subagent_tool_host.Runtime = undefined;
    var resolver: @import("core/subagent/authority.zig").Resolver = undefined;
    const child = try addReportTarget(&app, "child-1", &reporter, &resolver);
    defer App.AgentsAppRuntime.shutdownChildren(&app);
    defer child.agent.session_persistence.subagent_host = null;
    child.agent.session_persistence.v2 = session;
    defer child.agent.session_persistence.v2 = null;
    if (gated) child.agent.worker.enableCommitGate();

    const user_n: types.UserTurn = .{ .text = @constCast("turn N") };
    const turn_n: types.HistoryTurn = .{ .assistant = .{ .user = user_n, .assistant = @constCast("answer N") } };
    const user_report: types.UserTurn = .{ .text = @constCast("report turn") };
    const turn_report: types.HistoryTurn = .{ .assistant = .{ .user = user_report, .assistant = @constCast("answer report") } };
    const language = types.ConversationLanguage.default();

    // The worker streamed turn N and finished it. Its finish waits for the loop.
    try session.appendProgress(user_n, .{}, .{});
    if (spawn_child) try session.appendChildLines(&.{.{ .spawned = .{ .child = "late", .work_id = "w-late", .data = "{\"kind\":\"persistent\"}" } }});
    try child.agent.worker.pushEvent(std.heap.c_allocator, .{ .finish_prompt = &.{ .turn = turn_n } });
    try postTestReport(&app, &reporter, "SECOND_CHILD_REPORT");
    App.AgentsAppRuntime.takePosts(&app);
    try std.testing.expectEqual(@as(usize, 1), child.agent.worker.queuedPromptCount());

    const early = try child.agent.worker.tryTakeNextWork(std.heap.c_allocator);
    if (early) |work| {
        // Without the gate the report's turn begins before the commit.
        defer worker_runtime.freeWorkItem(std.heap.c_allocator, work);
        try std.testing.expect(!gated);
        try session.appendProgress(user_report, .{}, .{});
        try session.commitTurn(turn_n, language);
        try session.commitTurn(turn_report, language);
        return;
    }
    try std.testing.expect(gated);
    // The loop applies the finish: the app's own commit, which acknowledges it.
    var events = child.agent.worker.takeEvents();
    for (events.items) |event| worker_runtime.freeWorkerEvent(std.heap.c_allocator, event);
    events.deinit(std.heap.c_allocator);
    try std.testing.expect((try child.agent.worker.tryTakeNextWork(std.heap.c_allocator)) == null);
    try App.SessionAppRuntime.appendFinishedPrompt(&app, &child.agent, .{ .turn = turn_n });
    // The worker begins the report's turn and finishes it.
    const work = (try child.agent.worker.tryTakeNextWork(std.heap.c_allocator)).?;
    defer worker_runtime.freeWorkItem(std.heap.c_allocator, work);
    try std.testing.expect(std.mem.find(u8, work.prompt.prompt, "SECOND_CHILD_REPORT") != null);
    try session.appendProgress(user_report, .{}, .{});
    try session.commitTurn(turn_report, language);
}

/// Adds a child with one saved turn and main text in the transcript, then builds
/// its first-run view. The child is on screen when `on_screen` is true.
fn buildFirstRunChild(alloc: std.mem.Allocator, app: *App, on_screen: bool) !*app_agents_runtime.ChildAgent {
    const child = try addTestChildAgent(app, "child-1");
    errdefer child.agent.session.agent.history.deinit(alloc);
    try child.agent.session.agent.history.append(alloc, .{ .interrupted = .{
        .user = .{ .text = @constCast("EARLIER_TASK") },
        .assistant = @constCast("EARLIER_ANSWER"),
    } });
    try app.shell.notebook.transcript.appendSlice(alloc, "main text\n");
    if (on_screen) app.agent_on_screen = child;

    const Body = struct {
        fn run(target: *app_agents_runtime.ChildAgent, a: *App, agent: *agents.Agent) anyerror!void {
            try App.AgentsAppRuntime.buildFirstRunView(a, agent, target);
        }
    };
    try App.AgentsAppRuntime.visit(app, child, child, Body.run);
    return child;
}

/// Saves a session, as a fork, whose newest turn a closed window stopped
/// mid-request when `stopped`. Returns its id; the caller frees it.
fn saveTestForkSession(alloc: Allocator, home: []const u8, stopped: bool) ![]u8 {
    const test_session_adapter = @import("core/session/session_adapter.zig");
    var store = try test_session_adapter.Store.open(alloc, home);
    defer store.deinit(alloc);
    var model = "test-model".*;
    const fork = try test_session_adapter.Session.create(alloc, &store, home, .app, .{
        .preferences = .{ .model = &model, .effort = .auto, .fast_mode = false },
        .language = types.ConversationLanguage.default(),
        .permission_state = .{},
    });
    defer fork.close();
    try fork.commitTurn(.{ .assistant = .{
        .user = .{ .text = @constCast("forked turn") },
        .assistant = @constCast("done"),
    } }, types.ConversationLanguage.default());
    if (stopped) try fork.appendProgress(.{ .text = @constCast("waiting turn") }, .{}, .{});
    return alloc.dupe(u8, fork.id());
}

const NoKeySwitch = enum { show, subagent_closed, session_switch, instance_closed };
const DraftMenu = enum { help, effort, usage };

/// Opens `menu` over a draft on an agent on screen, as a shortcut bound to it
/// does, with "lo" typed as its query and, when `under_sign_in`, the sign-in
/// picker over it, then takes that agent off the screen by `path`, which no
/// key starts: a plain `show`, as `/launch` and a wait card's open do; the
/// parent's `close` of the subagent (`closeBranch`); a session switch
/// (`stopSubagentsForSwitch`); or the instance's close (`closeTree`). Main
/// must come back with its own draft and no menu, and the agent that left
/// keeps its own.
fn expectNoKeySwitchClosesDraftMenu(path: NoKeySwitch, menu: DraftMenu, under_sign_in: bool) !void {
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = closingAppForTest(alloc, sink);
    defer deinitClosingApp(&app);
    defer app.instances.agents_menu.deinit(alloc);
    defer app.auth.closePicker(alloc);
    // Main comes back before the children are freed, even after a failed check.
    defer App.AgentsAppRuntime.show(&app, null) catch {};
    const leaving = if (path == .instance_closed) try addTestInstanceAgent(&app, "second") else try addTestChildAgent(&app, "child-1");
    var parent_host: subagent_tool_host.Runtime = undefined;
    parent_host.alloc = alloc;
    parent_host.admission_mutex = .init;
    parent_host.closed_unseen = .empty;
    parent_host.closed_waiting = .init(false);
    defer {
        for (parent_host.closed_unseen.items) |id| alloc.free(id);
        parent_host.closed_unseen.deinit(alloc);
    }
    defer app.main_agent.session_persistence.subagent_host = null;
    const input = &app.input_runtime;

    try input.textReplacementState().replace(alloc, "main draft");
    try App.AgentsAppRuntime.show(&app, leaving);
    try input.textReplacementState().replace(alloc, "child draft");
    switch (menu) {
        .help => input.openHelpMenu(),
        .effort => try input.openEffortMenu(alloc, "openai/gpt-5", .{}, .auto),
        .usage => {
            input.stashUsageDraft();
            input.usage_menu.active = true;
        },
    }
    try input.textReplacementState().replace(alloc, "lo");
    if (under_sign_in) {
        app.auth.picker_active = true;
        app.auth.picker_stage = .sign_in;
    }

    switch (path) {
        .show => try App.AgentsAppRuntime.show(&app, null),
        .subagent_closed => {
            try parent_host.closed_unseen.append(alloc, try alloc.dupe(u8, leaving.id));
            parent_host.closed_waiting.store(true, .release);
            app.main_agent.session_persistence.subagent_host = &parent_host;
            try std.testing.expect(try App.AgentsAppRuntime.dropClosedSubagents(&app));
        },
        .session_switch => _ = try App.AgentsAppRuntime.stopSubagentsForSwitch(&app, &app.main_agent),
        .instance_closed => try App.AgentsAppRuntime.closeInstance(&app, leaving),
    }

    try std.testing.expect(app.agent_on_screen == null);
    try std.testing.expect(!input.help_menu.active);
    try std.testing.expect(!input.effort_menu.active);
    try std.testing.expect(!input.usage_menu.active);
    try std.testing.expect(!app.auth.pickerView().active);
    try std.testing.expect(input.help_menu_draft == null);
    try std.testing.expect(input.effort_menu_draft == null);
    try std.testing.expect(input.usage_draft == null);
    try std.testing.expectEqualStrings("main draft", input.edit_state.input.items);
    if (path != .show) return;
    // The agent that left kept its own draft, not the menu's query.
    try App.AgentsAppRuntime.show(&app, leaving);
    try std.testing.expectEqualStrings("child draft", input.edit_state.input.items);
    try std.testing.expect(!input.help_menu.active and !input.effort_menu.active and !input.usage_menu.active);
}

/// The footer panels a typed command opens (`render_input.activeCompactCommandMenu`).
const FooterPanel = enum { status, permissions, statusline, workspace };

fn footerPanelCommand(panel: FooterPanel) []const u8 {
    return switch (panel) {
        .status => "/status",
        .permissions => "/permissions",
        .statusline => "/statusline",
        .workspace => "/workspace",
    };
}

fn anyFooterPanelOpen(app: *const App) bool {
    const input = &app.input_runtime;
    return input.info_panel.active or input.statusline_menu.active or input.workspace_menu.active;
}

/// Opens `panel` over the draft of an agent on screen, as a shortcut bound to
/// its command does, then takes that agent off the screen by `path`, which no
/// key starts. The panel showed that agent's screen, so it closes with it, and
/// each agent keeps its own draft.
fn expectNoKeySwitchClosesFooterPanel(path: NoKeySwitch, panel: FooterPanel) !void {
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = closingAppForTest(alloc, sink);
    defer deinitClosingApp(&app);
    defer app.instances.agents_menu.deinit(alloc);
    // Main comes back before the children are freed, even after a failed check.
    defer App.AgentsAppRuntime.show(&app, null) catch {};
    const leaving = if (path == .instance_closed) try addTestInstanceAgent(&app, "second") else try addTestChildAgent(&app, "child-1");
    var parent_host: subagent_tool_host.Runtime = undefined;
    parent_host.alloc = alloc;
    parent_host.admission_mutex = .init;
    parent_host.closed_unseen = .empty;
    parent_host.closed_waiting = .init(false);
    defer {
        for (parent_host.closed_unseen.items) |id| alloc.free(id);
        parent_host.closed_unseen.deinit(alloc);
    }
    defer app.main_agent.session_persistence.subagent_host = null;
    const input = &app.input_runtime;

    try input.textReplacementState().replace(alloc, "main draft");
    try App.AgentsAppRuntime.show(&app, leaving);
    try input.textReplacementState().replace(alloc, "child draft");
    try app.handleCommand(footerPanelCommand(panel));
    try std.testing.expect(anyFooterPanelOpen(&app));
    try std.testing.expectEqualStrings("child draft", input.edit_state.input.items);

    switch (path) {
        .show => try App.AgentsAppRuntime.show(&app, null),
        .subagent_closed => {
            try parent_host.closed_unseen.append(alloc, try alloc.dupe(u8, leaving.id));
            parent_host.closed_waiting.store(true, .release);
            app.main_agent.session_persistence.subagent_host = &parent_host;
            try std.testing.expect(try App.AgentsAppRuntime.dropClosedSubagents(&app));
        },
        .session_switch => _ = try App.AgentsAppRuntime.stopSubagentsForSwitch(&app, &app.main_agent),
        .instance_closed => try App.AgentsAppRuntime.closeInstance(&app, leaving),
    }

    try std.testing.expect(app.agent_on_screen == null);
    try std.testing.expect(!anyFooterPanelOpen(&app));
    try std.testing.expectEqualStrings("main draft", input.edit_state.input.items);
    if (path != .show) return;
    try App.AgentsAppRuntime.show(&app, leaving);
    try std.testing.expectEqualStrings("child draft", input.edit_state.input.items);
    try std.testing.expect(!anyFooterPanelOpen(&app));
}

/// Opens `panel` by its command over a draft, then the sign-in picker the
/// way each background step opens it: onboarding when a request finds no
/// credential, the picker an inventory refresh opens for `/login`, and a
/// provider switch's key field. The panel closes as any other footer menu
/// does, the draft stays, and Esc goes to the picker, not the panel.
fn expectSignInPickerClosesFooterPanel(panel: FooterPanel) !void {
    const alloc = std.testing.allocator;
    const Opener = enum { onboarding, inventory, provider_key };
    for (std.enums.values(Opener)) |opener| {
        var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
        defer sink.close(io_mod.getIo());
        var app = closingAppForTest(alloc, sink);
        defer deinitClosingApp(&app);
        defer app.auth.deinit(alloc);
        errdefer std.debug.print("panel={t} opener={t} auth={} info_panel={} statusline={} workspace={} draft=\"{s}\"\n", .{
            panel,
            opener,
            app.auth.pickerView().active,
            app.input_runtime.info_panel.active,
            app.input_runtime.statusline_menu.active,
            app.input_runtime.workspace_menu.active,
            app.input_runtime.edit_state.input.items,
        });
        app.rebindAfterInit(&app.main_agent);
        try app.input_runtime.textReplacementState().replace(alloc, "keep my draft");
        try app.handleCommand(footerPanelCommand(panel));
        try std.testing.expect(anyFooterPanelOpen(&app));

        switch (opener) {
            .onboarding => app.auth.openOnboardingPicker(alloc),
            .inventory => app.auth.openPickerForProvider(alloc, .gateway),
            .provider_key => app.auth.openGoogleApiKeyPicker(alloc),
        }

        try std.testing.expect(app.auth.pickerView().active);
        try std.testing.expect(!app.input_runtime.info_panel.active);
        try std.testing.expect(!app.input_runtime.statusline_menu.active);
        try std.testing.expect(!app.input_runtime.workspace_menu.active);
        try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items);

        try sendTerminalBytes(&app, "\x1b[27u");

        try std.testing.expect(!app.auth.pickerView().active);
        try std.testing.expect(!anyFooterPanelOpen(&app));
        try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items);
    }
}

const HelpShortcutDraft = enum { typed, browsed };

/// Binds Ctrl+F to `/help` and leaves "keep my draft" in the composer, or
/// set aside by history browsing behind an empty composer.
fn seedHelpShortcutDraft(app: *App, parsed: *const std.json.Parsed(std.json.Value), draft: HelpShortcutDraft) !void {
    const shortcut_rules = @import("core/shortcuts/shortcuts.zig");
    try shortcut_rules.parseJsonObjectInto(parsed.value, builtin_commands.shortcutMayBind, &app.personal_shortcuts.map);
    try app.input_runtime.composer_history.installTextEntries(app.alloc, &.{"history entry"});
    try app.input_runtime.textReplacementState().replace(app.alloc, "keep my draft");
    if (draft == .browsed) {
        // Ctrl+A puts the cursor at the start, so Up recalls the entry, and
        // Ctrl+U clears it.
        try sendTerminalBytes(app, "\x01");
        try sendTerminalBytes(app, "\x1b[A");
        try sendTerminalBytes(app, "\x15");
        try std.testing.expectEqualStrings("", app.input_runtime.edit_state.input.items);
        try std.testing.expectEqualStrings("keep my draft", app.input_runtime.composer_history.draftText().?);
    }
}

fn expectHelpShortcutDraft(app: *App, draft: HelpShortcutDraft) !void {
    switch (draft) {
        .typed => try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items),
        .browsed => {
            try std.testing.expectEqualStrings("", app.input_runtime.edit_state.input.items);
            try std.testing.expectEqual(@as(?usize, 0), app.input_runtime.composer_history.activeIndex());
            try std.testing.expectEqualStrings("keep my draft", app.input_runtime.composer_history.draftText().?);
        },
    }
}

const SwitchedAuthField = enum { woozlit_key, google_key, google_worker_prompt, sign_in };

/// Opens `field` on main, shows a subagent through `show`, as a wait card's
/// "Open reviewer's screen" does, and types `/help` and Enter there. Nothing
/// typed there may reach main's field: no key saves, the field is closed, and
/// main gets back the draft it had, the key line gone as Esc leaves it.
fn expectAgentSwitchClosesAuthField(field: SwitchedAuthField) !void {
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{ .alloc = alloc, .shell = .{ .stdout_file = sink } };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer app.input_runtime.deinit(alloc);
    defer App.AgentsAppRuntime.deinitChildren(&app);
    // Frees a key a failed check left typed in the field.
    defer app.auth.closePicker(alloc);
    // Main comes back before the children are freed, even after a failed check.
    // The passing path shows main itself with `try`, so this runs only after a
    // check already failed the test, and its own error cannot change that.
    defer App.AgentsAppRuntime.show(&app, null) catch {};
    const reviewer = try addTestChildAgent(&app, "reviewer-id");
    reviewer.name = try alloc.dupe(u8, "reviewer");
    try app.input_runtime.textReplacementState().replace(alloc, "keep my draft");
    switch (field) {
        // `/provider woozlit api-key` (or `google`) and Enter on `new` opened
        // the masked field: its line is the composer's text, and the auth
        // runtime owns the field's bytes.
        .woozlit_key, .google_key => {
            const line = if (field == .woozlit_key) "/provider woozlit api-key " else "/provider google api-key ";
            try app.input_runtime.textReplacementState().replace(alloc, line);
            app.input_runtime.picker.key_field_open = true;
            if (field == .woozlit_key) app.auth.openApiKeyPickerInline(alloc) else app.auth.openGoogleApiKeyPickerInline(alloc);
        },
        // The hidden subagent's worker asked for a Gemini key; the prompt set
        // main's draft aside.
        .google_worker_prompt => {
            const handlers = app_callbacks.Bindings(App).workerEventHandlers(&reviewer.agent);
            try handlers.open_google_api_key_picker(handlers.ctx);
            try std.testing.expect(app.input_runtime.model_picker_draft != null);
        },
        // `/login` opened its sign-in, and a prompt waits for it.
        .sign_in => {
            app.auth.picker_active = true;
            app.auth.picker_stage = .sign_in;
            app.main_agent.submission.retry_after_auth = true;
        },
    }
    try std.testing.expect(app.auth.pickerView().active);

    try App.AgentsAppRuntime.show(&app, reviewer);

    // Checked before Enter, so a key never saves even when a check fails.
    try sendTerminalBytes(&app, "/help");
    try std.testing.expectEqualStrings("/help", app.input_runtime.edit_state.input.items);
    try std.testing.expectEqual(@as(usize, 0), app.auth.api_key_input.items.len);
    try std.testing.expect(!app.auth.pickerView().active);
    try std.testing.expect(!app.input_runtime.picker.key_field_open);
    try sendTerminalBytes(&app, "\r");
    try std.testing.expect(app.input_runtime.help_menu.active);
    try std.testing.expect(!app.auth.apiKeySaveInFlight());
    try sendTerminalBytes(&app, "\x1b[27u");

    try App.AgentsAppRuntime.show(&app, null);
    const main_draft = switch (field) {
        .woozlit_key, .google_key => "",
        .google_worker_prompt, .sign_in => "keep my draft",
    };
    try std.testing.expectEqualStrings(main_draft, app.input_runtime.edit_state.input.items);
    try std.testing.expect(app.input_runtime.model_picker_draft == null);
    try std.testing.expect(!app.auth.pickerView().active);
    try std.testing.expect(!app.input_runtime.picker.key_field_open);
    try std.testing.expect(!app.main_agent.submission.retry_after_auth);
}

/// A masked key field open on main, as `/provider woozlit api-key`, `/provider
/// google api-key`, or a worker's Gemini key prompt over "keep my draft"
/// leaves it.
const OpenKeyField = enum {
    woozlit_key,
    google_key,
    google_worker_prompt,

    /// The text main's composer holds once the field closes.
    fn draftAfter(field: OpenKeyField) []const u8 {
        return if (field == .google_worker_prompt) "keep my draft" else "";
    }

    fn line(field: OpenKeyField) []const u8 {
        return if (field == .woozlit_key) "/provider woozlit api-key " else "/provider google api-key ";
    }
};

/// Opens `field` on main with a key typed in it. A worker prompt is the
/// subagent `worker`'s.
fn openTestKeyField(app: *App, field: OpenKeyField, worker: *app_agents_runtime.ChildAgent) !void {
    const alloc = app.alloc;
    try app.input_runtime.textReplacementState().replace(alloc, "keep my draft");
    switch (field) {
        .woozlit_key, .google_key => {
            try app.input_runtime.textReplacementState().replace(alloc, field.line());
            app.input_runtime.picker.key_field_open = true;
            if (field == .woozlit_key) app.auth.openApiKeyPickerInline(alloc) else app.auth.openGoogleApiKeyPickerInline(alloc);
        },
        .google_worker_prompt => {
            const handlers = app_callbacks.Bindings(App).workerEventHandlers(&worker.agent);
            try handlers.open_google_api_key_picker(handlers.ctx);
        },
    }
    try sendTerminalBytes(app, "sk-test");
    try std.testing.expectEqualStrings(field.line(), app.input_runtime.edit_state.input.items);
    try std.testing.expect(app.auth.apiKeyEntryActive());
}

/// Enter on the field: the entry ends and the key goes to a save worker.
/// `running` stands for that worker, which writes the profile's key store,
/// so no test starts it. The line stays to say the key saves.
fn startTestKeySave(app: *App, line: []const u8) !void {
    app.auth.cancelInlineApiKeyEntry(app.alloc);
    app.auth.api_key_save.running = true;
    try App.AuthAppRuntime.collectApiKeySaveFacts(app, &app.main_agent);
    try std.testing.expectEqualStrings(line, app.input_runtime.edit_state.input.items);
    try std.testing.expect(app.input_runtime.picker.key_field_open);
}

/// What closes a key field that still takes keys: an agent switch, a picker
/// that takes the composer, as a wait card's "Change model" opens, or Esc.
const KeyFieldCloser = enum { agent_switch, picker_replacement, escape };

/// Opens `field` on main with a key typed in it while a prompt waits for the
/// sign-in, and closes it with `close_by`. The field closes as the sign-in
/// picker's close does: the waiting prompt is not sent, a switch or a picker
/// traces `auth picker closed`, and main gets back the draft it had.
fn expectKeyFieldCloseCancelsWaitingPrompt(field: OpenKeyField, close_by: KeyFieldCloser) !void {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try io_mod.dirRealpathAlloc(alloc, tmp.dir, ".");
    defer alloc.free(root);
    const trace_path = try std.Io.Dir.path.join(alloc, &.{ root, "key-field-trace.log" });
    defer alloc.free(trace_path);
    debug_trace.resetForTest();
    defer debug_trace.resetForTest();
    try debug_trace.configureForTestWithScopes(alloc, trace_path, "input");

    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{ .alloc = alloc, .shell = .{ .stdout_file = sink } };
    defer app.shell.deinit(alloc);
    defer app.pacer.deinit(alloc);
    defer app.input_runtime.deinit(alloc);
    defer App.AgentsAppRuntime.deinitChildren(&app);
    defer app.auth.closePicker(alloc);
    // Main comes back before the children are freed, even after a failed
    // check; the passing path shows main itself with `try`.
    defer App.AgentsAppRuntime.show(&app, null) catch {};
    const reviewer = try addTestChildAgent(&app, "reviewer-id");
    reviewer.name = try alloc.dupe(u8, "reviewer");
    try openTestKeyField(&app, field, reviewer);
    // A prompt sent with no key waits for the sign-in.
    app.main_agent.submission.pending = .{ .draft = .{ .turn_id = 9, .prompt = &.{}, .images = &.{}, .skill_display_spans = &.{} } };
    app.main_agent.submission.pending.?.phase = .awaiting_auth;
    app.main_agent.submission.retry_after_auth = true;

    switch (close_by) {
        .agent_switch => try App.AgentsAppRuntime.show(&app, reviewer),
        .picker_replacement => try app.openModelPickerFor(&reviewer.agent),
        .escape => try sendTerminalBytes(&app, "\x1b[27u"),
    }

    try std.testing.expect(!app.auth.pickerView().active);
    try std.testing.expect(!app.input_runtime.picker.key_field_open);
    try std.testing.expectEqual(@as(usize, 0), app.auth.api_key_input.items.len);
    try std.testing.expect(!app.main_agent.submission.retry_after_auth);
    try std.testing.expect(app.main_agent.submission.pending == null);
    const main_draft = switch (close_by) {
        .agent_switch => app.main_screen.draft.edit.input.items,
        .picker_replacement => app.input_runtime.model_picker_draft.?.draft.edit.input.items,
        .escape => app.input_runtime.edit_state.input.items,
    };
    try std.testing.expectEqualStrings(field.draftAfter(), main_draft);

    const trace = try readClosedTrace(alloc, trace_path);
    defer alloc.free(trace);
    if (close_by != .escape) try std.testing.expect(std.mem.find(u8, trace, "auth picker closed reason=") != null);
    try std.testing.expect(std.mem.find(u8, trace, "sk-test") == null);
}

/// A shell with a width, so a notice wraps and lands in the transcript.
fn keyFieldClipboardTestShellLayout() @FieldType(@FieldType(App, "shell"), "layout") {
    return .{
        .rows = 24,
        .cols = 80,
        .content_bottom = 20,
        .divider_top_row = 21,
        .input_row = 22,
        .divider_bottom_row = 23,
        .hint_row = 24,
    };
}

/// A clipboard read that ended while `field` took keys went nowhere: the key
/// line holds only the field's own text, the field stays open and masked,
/// keys typed after it go to the field, and `notice` says to paste again.
/// Esc gives back only the draft the field set aside, without the clipboard.
fn expectKeyFieldKeptOverClipboard(app: *App, field: OpenKeyField, notice: []const u8) !void {
    try std.testing.expect(app.auth.apiKeyEntryActive());
    try std.testing.expect(app.input_runtime.picker.key_field_open);
    try std.testing.expectEqualStrings(field.line(), app.input_runtime.edit_state.input.items);
    try std.testing.expectEqual(@as(usize, 0), app.main_agent.pending_images.items.len);
    try sendTerminalBytes(app, "more");
    try std.testing.expectEqualStrings(field.line(), app.input_runtime.edit_state.input.items);
    try std.testing.expectEqualStrings("sk-testmore", app.auth.api_key_input.items);
    try std.testing.expect(std.mem.find(u8, app.shell.notebook.transcript.items, notice) != null);

    try sendTerminalBytes(app, "\x1b[27u");
    try std.testing.expect(!app.input_runtime.picker.key_field_open);
    try std.testing.expectEqualStrings(field.draftAfter(), app.input_runtime.edit_state.input.items);
    try std.testing.expectEqual(@as(usize, 0), app.main_agent.pending_images.items.len);
}

/// Fails unless the `$` list shows on screen for the `$` word that starts at
/// `start`, or shows nowhere when `start` is null.
fn expectSkillListAt(app: *App, start: ?usize) !void {
    const menu = &app.skills.menu;
    const text = app.input_runtime.edit_state.input.items;
    const shown_start: ?usize = if (menu.active and app.skills.menuVisible(text)) (if (menu.target) |target| target.start else null) else null;
    try std.testing.expectEqual(start, shown_start);
    try std.testing.expectEqual(start != null, menu.active);
}

const demo_skills = [_]skill_runtime.Skill{.{
    .name = "demo",
    .description = "demo",
    .path = "/tmp/demo/SKILL.md",
    .source = .workspace_shared,
}};

/// A menu that sets the person's draft aside while it searches with the
/// composer, and gives the draft back when it closes.
const DraftAsideMenu = enum { ctrl_p, worker_model_picker, card_model_picker, google_api_key_prompt, skills_command, usage, help, effort, agent_list };

/// How such a menu closes: a key, or an edit that clears a card's picker
/// query, which the next pass of the event loop settles.
const DraftAsideExit = enum { escape, ctrl_c, enter, query_cleared };

/// Fails, naming `label`, unless the `$` list shows on screen for the `$`
/// word that starts at `start`, or shows nowhere when `start` is null.
fn expectSkillListNamed(app: *App, label: []const u8, start: ?usize) !void {
    const alloc = std.testing.allocator;
    const menu = &app.skills.menu;
    const shown: ?usize = if (menu.active and app.skills.menuVisible(app.input_runtime.edit_state.input.items)) (if (menu.target) |target| target.start else null) else null;
    const want = try alloc.print("{s}: $ list at {?d}, active={}", .{ label, start, start != null });
    defer alloc.free(want);
    const got = try alloc.print("{s}: $ list at {?d}, active={}", .{ label, shown, menu.active });
    defer alloc.free(got);
    try std.testing.expectEqualStrings(want, got);
}

/// Fails, naming `label` and `fact`, unless `holds`.
fn expectFactNamed(label: []const u8, fact: []const u8, holds: bool) !void {
    if (holds) return;
    const alloc = std.testing.allocator;
    const want = try alloc.print("{s}: {s}", .{ label, fact });
    defer alloc.free(want);
    const got = try alloc.print("{s}: not so", .{label});
    defer alloc.free(got);
    try std.testing.expectEqualStrings(want, got);
}

/// Opens `menu` over the draft, as a shortcut bound to its command does
/// (`runBoundCommand`), which no key reaches while the `$` list shows.
fn openDraftAsideMenu(app: *App, child: *app_agents_runtime.ChildAgent, menu: DraftAsideMenu, label: []const u8) !void {
    const handlers = app_callbacks.Bindings(App).workerEventHandlers(&app.main_agent);
    switch (menu) {
        .ctrl_p => try sendTerminalBytes(app, "\x10"),
        .worker_model_picker => try handlers.open_model_picker(handlers.ctx),
        .card_model_picker => try app.openModelPickerFor(&child.agent),
        .google_api_key_prompt => try handlers.open_google_api_key_picker(handlers.ctx),
        .skills_command => try app.handleCommand("/skills"),
        .usage => try app.handleCommand("/usage"),
        .help => try app.handleCommand("/help"),
        // `/effort`'s menu branch, for a model with effort levels.
        .effort => {
            app_commands.Handlers(App).closeFooterMenus(app);
            try app.input_runtime.openEffortMenu(app.alloc, "openai/gpt-5", .{}, .auto);
        },
        .agent_list => try sendTerminalBytes(app, "\x18"),
    }
    try expectFactNamed(label, "the menu holds the draft", app.input_runtime.hasStashedDraft() or App.AgentsAppRuntime.menuActive(app));
    try expectFactNamed(label, "no $ list over the menu", !(app.skills.menu.active and app.skills.menu.origin.isMention()));
}

fn closeDraftAsideMenu(app: *App, exit: DraftAsideExit) !void {
    switch (exit) {
        .escape => try sendTerminalBytes(app, "\x1b[27u"),
        .ctrl_c => try sendTerminalBytes(app, "\x03"),
        .enter => try sendTerminalBytes(app, "\r"),
        .query_cleared => {
            try sendTerminalBytes(app, "\x15");
            // What each pass of the event loop does after the keys.
            App.AgentsAppRuntime.settleModelChoiceTarget(app);
            app.syncSkillListToGivenBackDraft();
        },
    }
}

/// Every menu over a `$` draft and each way it closes.
const draft_aside_cases = [_]struct { menu: DraftAsideMenu, exit: DraftAsideExit }{
    .{ .menu = .ctrl_p, .exit = .escape },
    .{ .menu = .ctrl_p, .exit = .ctrl_c },
    .{ .menu = .worker_model_picker, .exit = .escape },
    .{ .menu = .worker_model_picker, .exit = .ctrl_c },
    .{ .menu = .card_model_picker, .exit = .escape },
    .{ .menu = .card_model_picker, .exit = .query_cleared },
    .{ .menu = .google_api_key_prompt, .exit = .escape },
    .{ .menu = .google_api_key_prompt, .exit = .ctrl_c },
    .{ .menu = .skills_command, .exit = .escape },
    .{ .menu = .usage, .exit = .escape },
    .{ .menu = .help, .exit = .escape },
    .{ .menu = .help, .exit = .ctrl_c },
    .{ .menu = .help, .exit = .enter },
    .{ .menu = .effort, .exit = .escape },
    .{ .menu = .agent_list, .exit = .escape },
};

/// Main's `$` list moves its highlight to sk-gamma, `menu` sets the draft
/// aside and gives it back as `exit` closes it: the list shows sk-gamma again.
fn expectGiveBackKeepsSkillHighlight(menu: DraftAsideMenu, exit: DraftAsideExit) !void {
    // Ctrl+P does not open over a `$` list on screen
    // (`modelPickerShortcutBlockReason`).
    if (menu == .ctrl_p) return;
    const alloc = std.testing.allocator;
    var sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
    defer sink.close(io_mod.getIo());
    var app = App{ .alloc = alloc, .shell = .{ .stdout_file = sink } };
    defer app.deinit();
    const child = try addTestChildAgent(&app, "child-id");
    child.name = try alloc.dupe(u8, "child");
    app.skills.items = @constCast(&sk_skills);
    defer app.skills.items = &.{};
    const label = try alloc.print("{t} closed by {t}", .{ menu, exit });
    defer alloc.free(label);

    try sendTerminalBytes(&app, "use $sk\x1b[B\x1b[B");
    try expectTextNamed(label, "moved to", "sk-gamma", shownSkillHighlight(&app));
    try openDraftAsideMenu(&app, child, menu, label);
    try closeDraftAsideMenu(&app, exit);
    try expectTextNamed(label, "composer", "use $sk", app.input_runtime.edit_state.input.items);
    try expectTextNamed(label, "given back", "sk-gamma", shownSkillHighlight(&app));
}

/// Points vouy's own files at a temporary `home` for one test, as
/// `src/core/app/app_session_runtime.zig` does, and keeps sound off.
const TestHome = struct {
    alloc: Allocator,
    map: std.process.Environ.Map,

    fn install(alloc: Allocator, home: []const u8) !*TestHome {
        const self = try alloc.create(TestHome);
        errdefer alloc.destroy(self);
        self.* = .{ .alloc = alloc, .map = std.process.Environ.Map.init(alloc) };
        errdefer self.map.deinit();
        try self.map.put("HOME", home);
        try self.map.put("VOUY_SOUND", "0");
        io_mod.setEnvironMap(&self.map);
        return self;
    }

    fn deinit(self: *TestHome) void {
        io_mod.resetEnvironForTest();
        self.map.deinit();
        const alloc = self.alloc;
        alloc.destroy(self);
    }
};

/// The person's global settings saved under `home`, or null when nothing
/// wrote them. Caller owns the text.
fn readUserSettings(alloc: Allocator, home: []const u8) !?[]u8 {
    const path = try std.Io.Dir.path.join(alloc, &.{ home, ".vouy", "settings.json" });
    defer alloc.free(path);
    var file = std.Io.Dir.openFileAbsolute(io_mod.getIo(), path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close(io_mod.getIo());
    return try io_mod.readFileToEnd(alloc, &file, 1 << 20);
}

/// A subagent that keeps its own preferences, as an attached child does.
fn giveTestPreferences(alloc: Allocator, child: *app_agents_runtime.ChildAgent, model: []const u8) !void {
    child.agent.session_persistence.session_preferences = .{
        .provider = .gateway,
        .model = try alloc.dupe(u8, model),
        .effort = .auto,
        .fast_mode = false,
    };
}

const HookHeldOutcome = enum { allow, deny, abort };

/// A ConfigChange hook that answers `outcome`: it allows or refuses after a
/// short wait, or runs until Esc stops it.
fn hookHeldConfigChange(outcome: HookHeldOutcome) []const u8 {
    return switch (outcome) {
        .allow => "{\"hooks\":{\"ConfigChange\":[{\"hooks\":[{\"type\":\"command\",\"id\":\"gate\",\"command\":\"sleep 0.2\"}]}]}}",
        .deny => "{\"hooks\":{\"ConfigChange\":[{\"hooks\":[{\"type\":\"command\",\"id\":\"gate\",\"command\":\"sleep 0.2; echo no model change >&2; exit 2\"}]}]}}",
        .abort => "{\"hooks\":{\"ConfigChange\":[{\"hooks\":[{\"type\":\"command\",\"id\":\"gate\",\"command\":\"sleep 30\"}]}]}}",
    };
}

/// A profile whose hooks are `hooks_text`, every one trusted, and an App on it
/// with a catalog that has `openai/gpt-5-mini` and two subagents: `payer`,
/// which keeps its own preferences on `openai/gpt-5`, and `other`. `init` fills
/// the fixture in place, because the App points into itself.
const HookHeldFixture = struct {
    alloc: Allocator,
    tmp: std.testing.TmpDir,
    home: []u8,
    test_home: *TestHome,
    sink: std.Io.File,
    app: App,
    payer: *app_agents_runtime.ChildAgent,
    other: *app_agents_runtime.ChildAgent,
    /// Main's model before the test, to show a pick never reaches main.
    main_model_before: []u8,

    fn init(self: *HookHeldFixture, alloc: Allocator, hooks_text: []const u8) !void {
        self.alloc = alloc;
        self.tmp = std.testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        self.home = try io_mod.dirRealpathAlloc(alloc, self.tmp.dir, ".");
        errdefer alloc.free(self.home);
        self.test_home = try TestHome.install(alloc, self.home);
        errdefer self.test_home.deinit();
        try self.test_home.map.put("PATH", "/usr/bin:/bin");
        try self.writeTrustedHooks(hooks_text);

        self.sink = try std.Io.Dir.openFileAbsolute(std.testing.io, "/dev/null", .{ .mode = .write_only });
        errdefer self.sink.close(io_mod.getIo());
        self.app = App{ .alloc = alloc, .shell = .{ .stdout_file = self.sink } };
        errdefer self.deinitApp();
        const app = &self.app;
        app.rebindAfterInit(&app.main_agent);
        app.workspace_root = try alloc.dupe(u8, self.home);
        var hook_runtime = try hooks_host.Runtime.init(alloc, .{
            .enabled = true,
            .home = self.home,
            .workspace_root = self.home,
        });
        hook_runtime.native.base_env = &self.test_home.map;
        hook_runtime.refresh();
        app.user_hooks = hook_runtime;
        try addTestCatalogModel(app, "openai/gpt-5-mini");

        self.payer = try addTestChildAgent(app, "payer-id");
        self.payer.name = try alloc.dupe(u8, "payer");
        try giveTestPreferences(alloc, self.payer, "openai/gpt-5");
        self.other = try addTestChildAgent(app, "other-id");
        self.other.name = try alloc.dupe(u8, "other");
        self.main_model_before = try alloc.dupe(u8, provider_runtime.modelOf(app, &app.main_agent));
    }

    fn deinit(self: *HookHeldFixture) void {
        self.alloc.free(self.main_model_before);
        self.deinitApp();
        self.sink.close(io_mod.getIo());
        self.test_home.deinit();
        self.alloc.free(self.home);
        self.tmp.cleanup();
    }

    fn deinitApp(self: *HookHeldFixture) void {
        const alloc = self.alloc;
        const app = &self.app;
        for (app.child_agents.items) |child| deinitTestAgentParts(alloc, &child.agent);
        deinitTestAgentParts(alloc, &app.main_agent);
        if (app.workspace_root.len != 0) {
            alloc.free(app.workspace_root);
            app.workspace_root = &.{};
        }
        app.hook_gate.deinit();
        if (app.user_hooks) |*rt| rt.deinit();
        app.instances.agents_menu.deinit(alloc);
        App.AgentsAppRuntime.deinitChildren(app);
        app.auth.deinit(alloc);
        app.provider_selection.deinit();
        app.model_cache.deinit();
        app.input_runtime.deinit(alloc);
        app.pacer.deinit(alloc);
        app.shell.deinit(alloc);
    }

    fn writeTrustedHooks(self: *HookHeldFixture, hooks_text: []const u8) !void {
        const alloc = self.alloc;
        try self.tmp.dir.createDirPath(io_mod.getIo(), ".vouy");
        const hooks_path = try profile_paths.rootPath(alloc, self.home, &.{"hooks.json"});
        defer alloc.free(hooks_path);
        try io_mod.writeFileAtomic(alloc, hooks_path, hooks_text);
        try std.Io.Dir.cwd().setFilePermissions(io_mod.getIo(), hooks_path, std.Io.File.Permissions.fromMode(0o600), .{});
        var listed = try hooks_host.folder_trust.review(alloc, .{ .home = self.home, .workspace_root = self.home });
        defer listed.deinit();
        _ = try hooks_host.folder_trust.apply(alloc, self.home, &listed);
    }

    /// Submits a pick of `openai/gpt-5-mini` at high effort in the model
    /// picker opened for `agent`, over the draft "keep my draft", as the
    /// picker's caller does: over a cleared composer.
    fn submitPickFor(self: *HookHeldFixture, agent: *agents.Agent) !void {
        const app = &self.app;
        try app.input_runtime.textReplacementState().replace(self.alloc, "keep my draft");
        try app.openModelPickerFor(agent);
        app.input_runtime.inputResetState().clearCurrent(self.alloc);
        try self.submitPick();
    }

    /// Submits a pick of `openai/gpt-5-mini` at high effort with no picker
    /// target: main's own pick, as Ctrl+P or main's worker picker submits it.
    fn submitPick(self: *HookHeldFixture) !void {
        try @import("core/session/session_commands.zig").Commands(App).selectModelFromPicker(
            &self.app,
            &self.app.main_agent,
            "openai/gpt-5-mini",
            types.ReasoningEffort.literal("high"),
            false,
            false,
        );
    }

    /// Lets the waiting hook check answer, Esc stopping it for `.abort`, and
    /// runs the tick that takes the answer.
    fn answer(self: *HookHeldFixture, outcome: HookHeldOutcome) !void {
        // Esc twice; a close may already have stopped the check.
        if (outcome == .abort) _ = self.app.hook_gate.cancel();
        const job = self.app.hook_gate.gate.current orelse return error.HookGateNotStarted;
        try std.testing.expect(@import("core/shared/testing_listener.zig").waitFor(&job.done, 10_000));
        try app_commands.Handlers(App).collectHookGateFacts(&self.app);
    }

    /// Closes `payer` as the agent list or its parent does (`dropHosted`),
    /// which frees it and its own state: the test must not read `payer` after
    /// this.
    fn closePayer(self: *HookHeldFixture) void {
        _ = App.AgentsAppRuntime.dropHosted(&self.app, self.payer);
        self.payer = undefined;
    }

    fn payerModel(self: *const HookHeldFixture) []const u8 {
        return self.payer.agent.session_persistence.session_preferences.?.model;
    }
};

/// An agent's own prompts and preferences, which the App's deinit leaves to
/// its owner in a test.
fn deinitTestAgentParts(alloc: Allocator, agent: *agents.Agent) void {
    agent.approval_prompt.deinit(alloc);
    agent.question_prompt.deinit(alloc);
    if (agent.session_persistence.session_preferences) |*preferences| preferences.deinit(alloc);
    agent.session_persistence.session_preferences = null;
}

/// Adds `id` to the model catalog with low and high effort, and marks the
/// catalog ready.
fn addTestCatalogModel(app: *App, id_text: []const u8) !void {
    return addTestCatalogModelWithLevels(app, id_text, &.{ types.ReasoningEffort.literal("low"), types.ReasoningEffort.literal("high") });
}

/// Adds `id` to the model catalog with `levels`, and marks the catalog ready.
fn addTestCatalogModelWithLevels(app: *App, id_text: []const u8, levels: []const types.ReasoningEffort) !void {
    const cache_alloc = std.heap.c_allocator;
    const id = try cache_alloc.dupe(u8, id_text);
    errdefer cache_alloc.free(id);
    const model_type = try cache_alloc.dupe(u8, "language");
    errdefer cache_alloc.free(model_type);
    var efforts: std.ArrayList(types.ReasoningEffort) = .empty;
    errdefer efforts.deinit(cache_alloc);
    try efforts.appendSlice(cache_alloc, levels);
    try app.model_cache.catalog.append(cache_alloc, .{
        .id = id,
        .model_type = model_type,
        .has_reasoning = true,
        .reasoning_efforts = efforts,
    });
    app.model_cache.state = .ready;
}

const standing_pick_model = "acme/unlisted-model";

/// Main's pick of `standing_pick_model`, which no catalog entry lists, at high
/// effort with the effort standing: a typed `/model <id> high` when the model
/// list was not read (`setting_change.PickedModel.effort_stands`).
fn submitStandingPick(app: *App) !void {
    try @import("core/session/session_commands.zig").Commands(App).selectPickFrom(app, &app.main_agent, .{
        .model = standing_pick_model,
        .fast_mode = false,
        .ultrafast_mode = false,
        .effort_stands = true,
    }, model_capabilities.resolveForApp(App, app, standing_pick_model), types.ReasoningEffort.literal("high"));
}

const HookHeldMeanwhile = enum { sign_in_opens, newer_card_picker, newer_ctrl_p, subagent_closes };

/// A card's model pick for `payer`, submitted and held by a trusted
/// ConfigChange hook, while `meanwhile` happens; the hook then answers with
/// `outcome`. The submitted pick is not a menu: whatever closes or opens
/// while its hook runs, only the hook's answer ends it, and its end touches
/// no picker that opened after it. A subagent that closes takes its pick with
/// it, and main stays as it was.
fn runHookHeldCardPick(alloc: Allocator, outcome: HookHeldOutcome, meanwhile: HookHeldMeanwhile) !void {
    var fixture: HookHeldFixture = undefined;
    try fixture.init(alloc, hookHeldConfigChange(outcome));
    defer fixture.deinit();
    const app = &fixture.app;

    try fixture.submitPickFor(&fixture.payer.agent);
    try std.testing.expect(app.hook_gate.pending != null);
    // Submitting ended the picker: the draft is back and no picker holds it.
    try std.testing.expect(app.model_choice_target == null);
    try std.testing.expect(app.input_runtime.modelPickerHoldingDraft() == null);
    try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items);

    switch (meanwhile) {
        .sign_in_opens => app.auth.openOnboardingPicker(alloc),
        .newer_card_picker => {
            try app.openModelPickerFor(&fixture.other.agent);
            try app.input_runtime.textReplacementState().replace(alloc, "/model gp");
        },
        .newer_ctrl_p => {
            app.input_runtime.setDraftAsideForModelPicker(.ctrl_p);
            app.model_cache.menu.active = true;
            try app.input_runtime.textReplacementState().replace(alloc, "gp");
        },
        // The close a person or a parent makes: `payer` leaves the list and is
        // freed, and its hook check goes with it.
        .subagent_closes => fixture.closePayer(),
    }
    App.AgentsAppRuntime.settleModelChoiceTarget(app);
    try fixture.answer(outcome);
    try std.testing.expect(app.hook_gate.pending == null);

    // Only the hook's answer decides the pick, and a gone subagent drops it.
    if (meanwhile != .subagent_closes) {
        try std.testing.expectEqualStrings(if (outcome == .allow) "openai/gpt-5-mini" else "openai/gpt-5", fixture.payerModel());
    }
    try std.testing.expectEqualStrings(fixture.main_model_before, provider_runtime.modelOf(app, &app.main_agent));
    // Its end touches no picker that opened after it.
    switch (meanwhile) {
        .sign_in_opens => {
            try std.testing.expect(app.auth.pickerView().active);
            try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items);
        },
        .newer_card_picker => {
            try std.testing.expect(app.model_choice_target == &fixture.other.agent);
            try std.testing.expect(app.input_runtime.modelPickerHoldingDraft() == .agent_choice);
            try std.testing.expectEqualStrings("/model gp", app.input_runtime.edit_state.input.items);
            try std.testing.expectEqualStrings("keep my draft", app.input_runtime.model_picker_draft.?.draft.edit.input.items);
        },
        .newer_ctrl_p => {
            try std.testing.expect(app.input_runtime.modelPickerHoldingDraft() == .ctrl_p);
            try std.testing.expectEqualStrings("gp", app.input_runtime.edit_state.input.items);
            try std.testing.expectEqualStrings("keep my draft", app.input_runtime.model_picker_draft.?.draft.edit.input.items);
        },
        .subagent_closes => try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items),
    }
}

/// What the person does while a hook holds main's own pick.
const MainPickMeanwhile = enum { shows_subagent, shows_subagent_and_back, opens_card_picker };

/// Main's own pick, held by a trusted ConfigChange hook while `meanwhile`
/// happens; the hook then answers with `outcome`. Main's choice lives in the
/// screen's selection, so its pick applies only with main on screen and never
/// lands on a subagent shown instead; and its end leaves a newer picker opened
/// for a subagent alone.
fn runHookHeldMainPick(alloc: Allocator, outcome: HookHeldOutcome, meanwhile: MainPickMeanwhile) !void {
    var fixture: HookHeldFixture = undefined;
    try fixture.init(alloc, hookHeldConfigChange(outcome));
    defer fixture.deinit();
    const app = &fixture.app;
    try std.testing.expect(!std.mem.eql(u8, fixture.main_model_before, "openai/gpt-5-mini"));

    try fixture.submitPick();
    try std.testing.expect(app.hook_gate.pending != null);

    switch (meanwhile) {
        .shows_subagent => try App.AgentsAppRuntime.show(app, fixture.payer),
        .shows_subagent_and_back => {
            try App.AgentsAppRuntime.show(app, fixture.payer);
            try App.AgentsAppRuntime.show(app, null);
        },
        .opens_card_picker => {
            try app.input_runtime.textReplacementState().replace(alloc, "keep my draft");
            try app.openModelPickerFor(&fixture.other.agent);
            try app.input_runtime.textReplacementState().replace(alloc, "/model gp");
        },
    }
    try fixture.answer(outcome);
    try std.testing.expect(app.hook_gate.pending == null);
    const main_model_after = try alloc.dupe(u8, provider_runtime.modelOf(app, &app.main_agent));
    defer alloc.free(main_model_after);
    if (meanwhile == .shows_subagent) try App.AgentsAppRuntime.show(app, null);

    const applies = outcome == .allow and meanwhile != .shows_subagent;
    try std.testing.expectEqualStrings(if (applies) "openai/gpt-5-mini" else fixture.main_model_before, main_model_after);
    try std.testing.expectEqualStrings("openai/gpt-5", fixture.payerModel());
    if (meanwhile == .opens_card_picker) {
        try std.testing.expect(app.model_choice_target == &fixture.other.agent);
        try std.testing.expect(app.input_runtime.modelPickerHoldingDraft() == .agent_choice);
        try std.testing.expectEqualStrings("/model gp", app.input_runtime.edit_state.input.items);
        try std.testing.expectEqualStrings("keep my draft", app.input_runtime.model_picker_draft.?.draft.edit.input.items);
    }
}

/// Two subagent waits, `payer`'s older than `other`'s. The person answers
/// `payer`'s card with a model pick, held by a trusted ConfigChange hook that
/// answers with `outcome`. While the hook decides, `payer`'s request is being
/// answered, not waiting for the person, and the held pick stands where its
/// picker stood: the view lends nothing beside it, so Esc twice reaches the
/// check, and the footer names `other` instead. A refused or stopped pick
/// leaves `payer` waiting, and its card, the oldest, comes back.
fn runHookHeldWait(alloc: Allocator, outcome: HookHeldOutcome) !void {
    var fixture: HookHeldFixture = undefined;
    try fixture.init(alloc, hookHeldConfigChange(outcome));
    defer fixture.deinit();
    const app = &fixture.app;
    const payer = fixture.payer;
    const other = fixture.other;
    testLiveWait(app, payer, testWaitStatus(.rejected, "The provider rejected this request \u{b7} press Esc"));
    testLiveWait(app, other, testWaitStatus(.rejected, "The provider rejected this request \u{b7} press Esc"));
    App.AgentsAppRuntime.lendPrompt(app);
    try std.testing.expect(app.wait_card_lender == payer);

    try app.input_runtime.textReplacementState().replace(alloc, "keep my draft");
    try std.testing.expect(try app.answerWaitCard(.change_model));
    try std.testing.expect(app.model_choice_target == &payer.agent);
    app.input_runtime.inputResetState().clearCurrent(alloc);
    try fixture.submitPick();
    try std.testing.expect(app.hook_gate.pending != null);

    App.AgentsAppRuntime.lendPrompt(app);
    var buf: [128]u8 = undefined;
    try std.testing.expect(app.wait_card_lender == null);
    try std.testing.expect(!app.main_agent.wait_card_prompt.isActive());
    try std.testing.expect(!app.requestWaitsForUser(&payer.agent));
    try std.testing.expectEqualStrings("other needs you", app.hiddenAgentWaitingNote(&buf));
    // The keys stay with the composer and its draft.
    try std.testing.expectEqualStrings("keep my draft", app.input_runtime.edit_state.input.items);

    try fixture.answer(outcome);
    try std.testing.expect(app.hook_gate.pending == null);
    try std.testing.expectEqualStrings(if (outcome == .allow) "openai/gpt-5-mini" else "openai/gpt-5", fixture.payerModel());
    if (outcome != .allow) {
        try std.testing.expect(app.requestWaitsForUser(&payer.agent));
        App.AgentsAppRuntime.lendPrompt(app);
        try std.testing.expect(app.wait_card_lender == payer);
    }
}

/// Whether a notice on the screen on view says `text`.
fn testNoticeShown(app: *App, text: []const u8) bool {
    for (app.shell.notebook.entries.items) |entry| {
        if (entry != .semantic_notice) continue;
        if (std.mem.find(u8, entry.semantic_notice.body, text) != null) return true;
    }
    return false;
}

/// The kinds of change a hook check holds, each dropped by its own finish.
const DroppedKind = enum { model_pick, setting_pick, permission_mode };

/// A change of `kind` held by a 30-second hook, whose agent closes while the
/// hook runs: a card pick whose subagent closes, or a permission mode change
/// whose first instance closes. The drop names the close, not a session change.
fn runDropAfterClose(alloc: Allocator, kind: DroppedKind) !void {
    var fixture: HookHeldFixture = undefined;
    try fixture.init(alloc, switch (kind) {
        .model_pick => "{\"hooks\":{\"PreModelSwitch\":[{\"hooks\":[{\"type\":\"command\",\"id\":\"gate\",\"command\":\"sleep 30\"}]}]}}",
        .setting_pick, .permission_mode => hookHeldConfigChange(.abort),
    });
    defer fixture.deinit();
    const app = &fixture.app;
    const expected = switch (kind) {
        .model_pick => "The model change was dropped: its agent closed while its hooks ran.",
        .setting_pick => "The setting change was dropped: its agent closed while its hooks ran.",
        .permission_mode => "The permission mode change was dropped: its agent closed while its hooks ran.",
    };
    switch (kind) {
        .model_pick, .setting_pick => {
            try fixture.submitPickFor(&fixture.payer.agent);
            try std.testing.expect(app.hook_gate.pending != null);
            fixture.closePayer();
        },
        .permission_mode => {
            _ = try addTestInstanceAgent(app, "second");
            const Permissions = app_permission_runtime.Runtime(App);
            const target: types.PermissionMode = if (Permissions.modeOf(app, &app.main_agent) == .auto) .ask else .auto;
            try std.testing.expectEqual(app_permission_runtime.ModeChange.pending, try Permissions.trySelectMode(app, &app.main_agent, target, .typed));
            try App.AgentsAppRuntime.closeFirstInstance(app);
        },
    }
    try fixture.answer(.allow);
    try std.testing.expect(app.hook_gate.pending == null);
    try std.testing.expect(testNoticeShown(app, expected));
    try std.testing.expect(!testNoticeShown(app, "the session changed while its hooks ran"));
}

/// Who switched model, and where the person is when its PostModelSwitch
/// hook answers.
const SwitchedAgent = enum { subagent_from_main, main_then_shows_subagent };

/// A model switch whose PostModelSwitch hook prints a notice. The switch has
/// already applied, so its notice belongs to the agent that switched and shows
/// wherever the screen is when the hook answers.
fn runObservedSwitch(alloc: Allocator, who: SwitchedAgent) !void {
    var fixture: HookHeldFixture = undefined;
    try fixture.init(alloc, "{\"hooks\":{\"PostModelSwitch\":[{\"hooks\":[{\"type\":\"command\",\"id\":\"post\",\"command\":\"sleep 0.2; printf '%s' '{\\\"systemMessage\\\":\\\"switch noted\\\"}'\"}]}]}}");
    defer fixture.deinit();
    const app = &fixture.app;

    switch (who) {
        .subagent_from_main => {
            try fixture.submitPickFor(&fixture.payer.agent);
            try std.testing.expectEqualStrings("openai/gpt-5-mini", fixture.payerModel());
        },
        .main_then_shows_subagent => {
            try fixture.submitPick();
            try std.testing.expectEqualStrings("openai/gpt-5-mini", provider_runtime.modelOf(app, &app.main_agent));
        },
    }
    // No PreModelSwitch hook runs, so the switch applied; its PostModelSwitch check runs now.
    const pending = app.hook_gate.pending orelse return error.PostModelSwitchNotStarted;
    try std.testing.expect(pending.change == .model_switched);
    if (who == .main_then_shows_subagent) try App.AgentsAppRuntime.show(app, fixture.payer);
    try fixture.answer(.allow);
    try std.testing.expect(app.hook_gate.pending == null);

    var shown = false;
    for (app.shell.notebook.entries.items) |entry| {
        if (entry != .semantic_notice) continue;
        if (std.mem.find(u8, entry.semantic_notice.body, "switch noted") != null) shown = true;
    }
    try std.testing.expect(shown);
}

