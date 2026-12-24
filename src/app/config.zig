//! The MeowTerm config file (`~/.config/meowterm/config`): `key = value` lines, `#` comments, the
//! same syntax as Ghostty's. It is separate from Ghostty's file because Ghostty reports unknown
//! keys, so `meowterm-*` keys in its file would show errors in Ghostty.app (DESIGN section 6).
//! Pure Zig: a bad line is a diagnostic, never an error, and the rest of the file still applies.
const std = @import("std");
const keys = @import("../ui/keys.zig");
const control = @import("../agent/control.zig");
const webhook = @import("../model/webhook.zig");

pub const TabTitle = enum { terminal, cwd, command };
pub const NewTabPosition = enum { end, after_current };
pub const NewTabCwd = enum { inherit, home };
pub const CloseConfirm = enum { ghostty, always, never };
pub const SidebarTheme = enum { terminal, system };
pub const WindowBinding = enum { folder, plain };
pub const AgentLaunch = enum { buttons, menu };
/// Settings > Customizability (0.9.0). The first value of each is the default. `parseDash` reads `two-lines` as `two_lines`.
pub const SidebarRows = enum { two_lines, one_line, icons };
pub const TabState = enum { shape, dot, end };
pub const TabNeeds = enum { tint, edge, mark };
pub const TabOpen = enum { pill, underline, joined };
pub const AgentBarSize = enum { slim, text, roomy };
/// Which half of a built-in theme pair shows. The first-run flow writes `system`; an install without the key stays dark.
pub const ThemeMode = enum { system, light, dark };
pub const PopupStyle = enum { flat, classic };
pub const AgentRestore = enum { ask, resume_, off };
pub const HistoryScope = enum { folder, all };
/// When a split pane shows a caption strip: never, only in a tab with two or more panes, or always.
pub const PaneCaptions = enum { off, splits, always };
pub const HistorySort = enum { updated, created, title, starred };

/// The Dock and About icon. `id()` is the config value and the file name under `Resources/icons/`.
pub const AppIcon = enum {
    tuxedo_teal,
    tuxedo_apricot,
    aussie_slate,
    aussie_plum,

    pub const all = [_]AppIcon{ .tuxedo_teal, .tuxedo_apricot, .aussie_slate, .aussie_plum };

    pub fn id(self: AppIcon) []const u8 {
        return switch (self) {
            .tuxedo_teal => "tuxedo-teal",
            .tuxedo_apricot => "tuxedo-apricot",
            .aussie_slate => "aussie-slate",
            .aussie_plum => "aussie-plum",
        };
    }

    pub fn label(self: AppIcon) []const u8 {
        return switch (self) {
            .tuxedo_teal => "Tuxedo, teal",
            .tuxedo_apricot => "Tuxedo, apricot",
            .aussie_slate => "Merle, slate",
            .aussie_plum => "Merle, plum",
        };
    }

    pub fn parse(v: []const u8) ?AppIcon {
        for (all) |i| if (std.mem.eql(u8, v, i.id())) return i;
        return null;
    }
};

/// The id of a custom app icon (`app-icon = custom:<id>`): letters, digits, `-` and `_`, 3 to 40 of them.
pub fn validIconId(id: []const u8) bool {
    if (id.len < 3 or id.len > 40) return false;
    for (id) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_')) return false;
    return true;
}

pub const Diag = struct { line: usize, message: []const u8 };

pub const Config = struct {
    arena: std.heap.ArenaAllocator,
    theme: ?[]const u8 = null,
    sidebar_visible: bool = true,
    sidebar_width: f64 = 220,
    sidebar_theme: SidebarTheme = .terminal,
    /// Automatic project headings in the sidebar, from each folder's git repository (default off).
    sidebar_projects: bool = false,
    /// Light themes: a pale sidebar and one white pill for the selected row (default off).
    sidebar_light_pill: bool = true,
    /// One line per tab with the folder in grey, and project headings from each folder's git repository (UI build 2a-B).
    sidebar_compact: bool = true,
    /// A state dot and, while an agent waits for you, a left bar; no pill and no outline (2b-B).
    sidebar_state_bar: bool = true,
    /// What a sidebar row says. Replaces calm-rows, sidebar-compact and sidebar-state-bar.
    sidebar_rows: SidebarRows = .two_lines,
    /// Where and how a tab shows its agent's state.
    tab_state: TabState = .shape,
    /// What pulls the eye to a tab that needs you.
    tab_needs: TabNeeds = .tint,
    /// How the open tab stands out in the top layout.
    tab_open: TabOpen = .pill,
    /// The height and content of the agent bar. Replaces calm-agent-bar.
    agent_bar_size: AgentBarSize = .slim,
    theme_mode: ThemeMode = .dark,
    /// A thin bar across the bottom of the window with the working and needs-you counts (2c-B; off: the chip in the title row).
    status_bar: bool = false,
    /// A state dot in the caption of a split pane (2d-A).
    pane_caption_state: bool = true,
    /// The agent's usage ring, plan and percent inside its agent bar, next to the model chip (2f-B).
    agent_bar_merged: bool = true,
    /// Tabs in the command palette carry the agent's logo and live state (2g-A).
    palette_state: bool = true,
    /// The listening ports of the active tab in the status bar and the tab tooltip (round 2, 3a-B).
    status_ports: bool = true,
    /// One small dot per sub-agent after an agent's name (3b-B).
    subagent_dots: bool = true,
    /// A global hotkey drops a terminal from the top of the screen (3d-B). Off: nothing is registered.
    quick_terminal: bool = false,
    /// The get-started checklist in the Welcome window (3e-A).
    welcome_checklist: bool = true,
    /// Scope chips and the @ > / prefixes in the command palette (3f-A).
    palette_scopes: bool = true,
    /// An in-app card with Jump for an agent that needs you or finished, in another tab (3g-A).
    toasts: bool = true,
    /// A tab's row menu offers Mute notifications (3h-A).
    tab_mute: bool = true,
    /// Use theme-light and theme-dark by the macOS appearance (3j-C).
    theme_follow: bool = false,
    /// The focus outline fades to the pane you move to (3k-A). Off under Reduce Motion.
    focus_fade: bool = true,
    /// Cmd+Shift+R resizes the focused split pane with the arrow keys (3l-A).
    resize_mode: bool = true,
    /// Opt+Cmd+Up and Down jump between shell prompts (3m-A). Needs shell integration.
    prompt_jump: bool = false,
    /// Post to webhook-url when an agent needs you or finishes (3o-A). Off by default.
    webhook_enabled: bool = false,
    /// The webhook fires for needs-you.
    webhook_needs: bool = true,
    /// The webhook fires for done.
    webhook_done: bool = true,
    /// A tab takes the agent's task title unless you renamed it (3p-A).
    tab_follow_title: bool = true,
    /// The git branch with ahead and behind in the status bar (3q-B).
    status_branch: bool = false,
    /// The active agent's usage percent in the status bar (3q-B).
    status_usage: bool = false,
    /// The battery level in the status bar (3q-B).
    status_battery: bool = false,
    /// The clock in the status bar (3q-B).
    status_time: bool = false,
    /// An exit chip on a row when a command ends in a tab you are not looking at (3s-A).
    command_chip: bool = true,
    /// How strongly an unfocused split pane is dimmed: the percent of content strength kept; 100 is off (3c-A).
    pane_dim: u32 = 70,
    /// Seconds a command must run before it also posts a banner; 0 is never (3s-A).
    command_banner_secs: u32 = 30,
    /// The theme names used by `theme-follow-system` (3j-C). Empty: the single `theme`.
    theme_light: []const u8 = "",
    theme_dark: []const u8 = "",
    /// The https URL the webhook posts to. Empty: none.
    webhook_url: []const u8 = "",
    tab_title: TabTitle = .terminal,
    /// the reference design marks a tab with the `terminal` symbol; numbers are an option.
    tab_numbering: bool = false,
    /// A terminal row shows its folder's git branch and a dot for uncommitted changes (agent/gitwatch.zig).
    tab_git: bool = true,
    pane_captions: PaneCaptions = .splits,
    /// Also the number of the branch's pull request, read with `gh` (needs its sign-in and a network).
    tab_git_pr: bool = false,
    /// The updater (app/updater.zig): `automatic`, `manual` or `off`; the hours between checks; pre-releases too.
    update_mode: []const u8 = "automatic",
    update_interval_h: u32 = 6,
    update_prereleases: bool = false,
    /// Debug lines in `~/Library/Logs/MeowTerm/meowterm.log` too (app/log.zig).
    verbose_logging: bool = false,
    /// Cmd+Q asks first (model/quitconfirm.zig).
    quit_confirm: bool = true,
    /// The Memory guard (app/resources.zig): at warning or critical memory pressure, or with less available RAM than
    /// `memory_floor_mb`, background indexing, thumbnails and web fetches wait and a new agent asks first.
    memory_guard: bool = true,
    /// Available RAM, in megabytes, under which the guard acts. 0: only macOS's pressure state counts.
    memory_floor_mb: u32 = 1024,
    /// The most agents MeowTerm launches at once. 0: no limit.
    /// The icons-only sidebar.
    sidebar_collapsed: bool = false,
    new_tab_position: NewTabPosition = .after_current,
    new_tab_cwd: NewTabCwd = .inherit,
    close_confirm: CloseConfirm = .ghostty,
    /// A name from /System/Library/Sounds, or null for `none`. The reference design keeps one pair per event:
    /// "A command finishes" and "A terminal sends a notification" (the bell included).
    /// Keep the last 50 events (a finished agent, an agent that needs you, a terminal notification) for the bell in the title row.
    notify_history: bool = true,
    notify_finished_sound: ?[]const u8 = null,
    notify_finished_bounce: bool = false,
    notify_alert_sound: ?[]const u8 = null,
    notify_alert_bounce: bool = false,
    /// An agent that waits for you is the one event that makes a sound and bounces the Dock by default.
    notify_approval_sound_set: bool = true,
    notify_approval_sound: ?[]const u8 = "Ping",
    notify_approval_bounce: ?bool = true,
    /// A finished command. Unset, it uses the pair of a finished agent, which was one pair for both before 0.9.0.
    notify_command_sound_set: bool = false,
    notify_command_sound: ?[]const u8 = null,
    notify_command_bounce: ?bool = null,
    /// The in-app card of a finished agent. Unset, it follows `toasts`.
    toast_finished: ?bool = null,
    /// The card of a notification a terminal program sends.
    notify_terminal_card: bool = true,
    /// R2: File, New Window and the first launch show the Welcome window instead of a shell.
    welcome_at_launch: bool = false,
    /// The app icon shown in the Dock and on the About page.
    app_icon: AppIcon = .tuxedo_teal,
    /// Set when `app-icon = custom:<id>`: the icon made from the user's own image (ui/customicon.zig). Empty otherwise.
    app_icon_custom: []const u8 = "",
    /// Where new windows and new tabs start, as written (`~` allowed). Null: the usual rules.
    default_folder: ?[]const u8 = null,
    /// The terminal font family; null leaves Ghostty's own `font-family`.
    font_family: ?[]const u8 = null,
    restore_session: bool = true,
    /// R1: `folder` gives each folder its own window; `plain` opens a folder as a tab of the current window.
    window_binding: WindowBinding = .folder,
    /// R3: bottom panel height in points, 0 for automatic.
    panel_height: f64 = 0,
    /// R3: a new window without saved state opens with its bottom panel shown.
    panel_visible: bool = false,
    /// R7: tabs in the sidebar (true) or in a row across the top (false, the reference design's own default).
    vertical_tabs: bool = true,
    /// R5: files save by themselves 750 ms after the last edit.
    auto_save: bool = true,
    resources_dir: ?[]const u8 = null,
    // Agents. Strings are borrowed from the config arena.
    agent_launch: AgentLaunch = .buttons,
    agent_enabled_claude: bool = true,
    agent_enabled_kiro: bool = true,
    /// Off until the user turns it on: Codex is not one of the agents most people have.
    agent_enabled_codex: bool = false,
    /// `codex -m`, `-a` (`untrusted`, `on-request`, `never`), `-s` (`read-only`, `workspace-write`, `danger-full-access`),
    /// `-c model_reasoning_effort=...`, `--no-alt-screen` and extra flags. Empty: the CLI's own default.
    agent_codex_model: []const u8 = "",
    agent_codex_effort: []const u8 = "",
    agent_codex_approval: []const u8 = "",
    agent_codex_sandbox: []const u8 = "",
    agent_codex_no_alt_screen: bool = false,
    agent_codex_args: []const u8 = "",
    agent_icon_codex: []const u8 = "",
    /// Plan-use meters per agent. Kiro's reading runs a headless `kiro-cli chat /usage`, which can spend credits: off.
    agent_usage_claude: bool = true,
    agent_usage_codex: bool = true,
    agent_usage_kiro: bool = false,
    /// `manual`, `acceptEdits`, `plan`, `auto` or `last`.
    agent_claude_mode: []const u8 = "auto",
    /// `opus` is the CLI's alias for its newest Opus (`claude --help`, `--model`).
    agent_claude_model: []const u8 = "opus",
    agent_claude_effort: []const u8 = "high",
    /// Extra flags typed after the others (`control.safeExtra`).
    agent_claude_args: []const u8 = "",
    /// `default` or `spec`.
    agent_kiro_mode: []const u8 = "default",
    agent_kiro_model: []const u8 = "",
    agent_kiro_effort: []const u8 = "",
    /// `--agent`, `--trust-all-tools`, `--trust-workspace` and extra flags of `kiro-cli chat`.
    agent_kiro_agent: []const u8 = "",
    agent_kiro_trust_all: bool = false,
    agent_kiro_trust_workspace: bool = false,
    agent_kiro_args: []const u8 = "",
    /// An emoji in place of the provider's logo on its agent tabs; empty keeps the logo.
    agent_icon_claude: []const u8 = "",
    agent_icon_kiro: []const u8 = "",
    agent_path: []const u8 = "",
    /// Extra Claude logins: config folders separated by `:` (agent/accounts.zig). The shell startup file is read too when `claude_logins_shell`.
    claude_logins: []const u8 = "",
    claude_logins_shell: bool = true,
    /// claude-multi (agent/multi.zig): find borrowed logins with `claude-multi list --json`, show its card, offer "New Claude tab as...",
    /// name chips, the borrowed badge, and one ring per account instead of the hover card.
    claude_multi: bool = true,
    claude_multi_card: bool = true,
    new_claude_as: bool = true,
    account_chip: bool = true,
    borrowed_badge: bool = true,
    account_rings_all: bool = false,
    /// Extra Claude logins on every surface (status bar, palette, inbox, Settings list even without claude-multi). Shows only.
    account_everywhere: bool = true,
    /// "Continue this chat with another account" and "Switch account for this tab" on the sidebar, tab strip and agent bar menus.
    /// Default on since the Plugins build (P2A); a value written to the file wins.
    account_move: bool = true,
    account_switch: bool = true,
    /// P2B: which menus carry the two entries (and the History row and detail pane). Each its own switch.
    acct_entry_sidebar: bool = true,
    acct_entry_tabstrip: bool = true,
    acct_entry_agentbar: bool = true,
    acct_entry_history: bool = true,
    /// Settings > Plugins: the tab (off: the old claude-multi card under Agents), the settings sheet, the three groups and the
    /// "not in this build" chip with its next step. `plugins_hidden` is a comma list of plugin ids hidden from the list.
    plugins_tab: bool = true,
    plugin_sheet: bool = true,
    plugin_groups: bool = true,
    plugin_missing_chip: bool = true,
    plugins_hidden: []const u8 = "",
    /// P3: `flat` (1 px hairline, small radii) or `classic` (the earlier rounded look) for menus, cards, popovers, toasts, tooltips and the rename field.
    popup_style: PopupStyle = .flat,
    /// Phone remote (docs/mobile-remote-build-report.md). Off by default: with `remote_enabled` false no socket is open at all.
    /// `remote_port` 0 means the build's own default (7681 main, 7691 dev). Idle and absolute device expiry are in hours and days.
    remote_enabled: bool = false,
    remote_port: u16 = 0,
    remote_idle_hours: u32 = 24,
    remote_max_days: u32 = 30,
    remote_readonly_default: bool = false,
    remote_mac_approval: bool = false,
    remote_chip: bool = true,
    remote_phone_tailscale: bool = false,
    /// The Phone remote welcome screen was shown once (written by the Get started button).
    remote_welcome_seen: bool = false,
    /// Phone remote v2: MeowTerm runs the Tailscale CLI (read-only status by itself; `up` and `serve` only on a button). Off: the old
    /// behaviour, a file check and a command to copy. `remote_host` is a manual name (`name.tailnet.ts.net`) for the link when Tailscale gives none.
    remote_tailscale_run: bool = true,
    remote_host: []const u8 = "",
    remote_proxy: bool = true,
    remote_artifacts: bool = true,
    remote_bang_chips: bool = true,
    /// The one-card Welcome (ui/onboarding.zig) and its parts. Off: the older first-run dialog.
    welcome_card: bool = true,
    welcome_animation: bool = true,
    permissions_health: bool = true,
    /// V: master for R1, S1, T1, G1, B1, P1 and I1 when they are not set themselves (Calm window).
    calm_window: bool = true,
    /// R1: two-line sidebar rows with a brand tile, one muted line and a state dot.
    calm_rows: bool = true,
    /// S1: tone shift and an inset terminal card instead of the thick strip between sidebar and terminal.
    calm_card: bool = true,
    /// T1: centred tab title with three controls in the title row.
    calm_title: bool = true,
    /// G1: agent bar of one line with model, plan usage and context.
    calm_agent_bar: bool = true,
    /// B1: slim status bar with labelled counts and resources.
    calm_status_bar: bool = true,
    /// P1: History as a dropdown anchored under its button.
    calm_history: bool = true,
    /// I1: brand tiles for agents and programs.
    brand_tiles: bool = true,
    /// N1: styled inline rename field in the row.
    inline_rename: bool = true,
    /// N3: styled context menus with icons and shortcuts.
    styled_menus: bool = true,
    /// N4: themed pill buttons, switches and fields in Settings and Themes.
    themed_controls: bool = true,
    /// N5: overlay scroller style everywhere.
    overlay_scrollers: bool = true,
    /// K2: the built-in default theme uses Midnight Ink.
    ink_default: bool = true,
    /// Smaller System usage popover and agent usage card, with the memory row shortened.
    compact_usage: bool = true,
    /// Redrawn brand tiles: real Claude and Kiro marks, a cleaner prompt glyph, crisp program marks.
    tile_marks: bool = true,
    /// No drawn bar between the sidebar and the terminal; an invisible zone still resizes.
    quiet_divider: bool = true,
    /// The Full Disk Access guide panel (ui/grantpanel.zig). Off: the button only opens the Settings pane.
    permissions_guide: bool = true,
    agent_restore: AgentRestore = .resume_,
    agent_bar: bool = true,
    agent_bar_meters: bool = true,
    agent_sidebar_detail: bool = true,
    /// Agent rows at the height of a plain row: name and one mark, no second line.
    agent_row_compact: bool = false,
    /// `off`, or the idle time after which an agent's row is dimmed: `1h`, `2h`, `4h` or `8h`.
    agent_idle_dim: []const u8 = "off",
    agent_kiro_checkpoint: bool = false,
    agent_kiro_checkpoint_prompt: []const u8 = "",
    /// `off`, `agents`, `always`, `1h` or `4h`.
    agent_stay_awake: []const u8 = "off",
    history_rename_in_cli: bool = false,
    history_scope: HistoryScope = .folder,
    history_sort: HistorySort = .updated,
    history_search_extra: bool = true,
    /// H1: two-line rows with both times
    history_two_line: bool = true,
    /// H2: wide History with a detail pane
    history_wide: bool = true,
    /// H3: Updated / Created toggle
    history_group_sort: bool = true,
    /// H4: agent counts and login chips
    history_chip_counts: bool = true,
    /// H5: time tooltip
    history_time_tip: bool = true,
    /// H6: per-agent empty and loading detail
    history_state_detail: bool = true,
    /// H7: hover action buttons
    history_hover_actions: bool = true,
    /// Search the words of chats too, not only titles (agent/chatsearch.zig).
    history_search_content: bool = true,
    binds: []const keys.Bind = &.{},
    diags: []const Diag = &.{},

    pub fn deinit(self: *Config) void {
        self.arena.deinit();
    }
};

fn parseBool(v: []const u8) ?bool {
    if (std.mem.eql(u8, v, "true")) return true;
    if (std.mem.eql(u8, v, "false")) return false;
    return null;
}

/// An enum value written with dashes in the file.
pub fn parseDash(comptime E: type, v: []const u8) ?E {
    for (std.enums.values(E)) |e| if (dashEql(@tagName(e), v)) return e;
    return null;
}

fn dashEql(name: []const u8, v: []const u8) bool {
    if (name.len != v.len) return false;
    for (name, v) |a, b| if (a != b and !(a == '_' and b == '-')) return false;
    return true;
}

/// The file's spelling of an enum value ("two-lines").
pub fn dashName(v: anytype) []const u8 {
    switch (v) {
        inline else => |t| {
            const text = comptime blk: {
                const n = @tagName(t);
                var o: [n.len]u8 = undefined;
                for (n, 0..) |ch, i| o[i] = if (ch == '_') '-' else ch;
                const out = o;
                break :blk out;
            };
            return &text;
        },
    }
}

fn unquote(v: []const u8) []const u8 {
    if (v.len >= 2 and v[0] == '"' and v[v.len - 1] == '"') return v[1 .. v.len - 1];
    return v;
}

/// The area picks the Calm window (V) stands for.
pub const calm_areas = [_][]const u8{ "calm-rows", "calm-card", "calm-title", "calm-agent-bar", "calm-status-bar", "calm-history", "brand-tiles" };

fn setCalmArea(cfg: *Config, key: []const u8, v: bool) void {
    if (std.mem.eql(u8, key, "calm-rows")) cfg.calm_rows = v else if (std.mem.eql(u8, key, "calm-card")) cfg.calm_card = v else if (std.mem.eql(u8, key, "calm-title")) cfg.calm_title = v else if (std.mem.eql(u8, key, "calm-agent-bar")) cfg.calm_agent_bar = v else if (std.mem.eql(u8, key, "calm-status-bar")) cfg.calm_status_bar = v else if (std.mem.eql(u8, key, "calm-history")) cfg.calm_history = v else if (std.mem.eql(u8, key, "brand-tiles")) cfg.brand_tiles = v;
}

pub fn parse(gpa: std.mem.Allocator, text: []const u8) !Config {
    var cfg = Config{ .arena = std.heap.ArenaAllocator.init(gpa) };
    errdefer cfg.arena.deinit();
    const a = cfg.arena.allocator();
    var binds: std.ArrayList(keys.Bind) = .empty;
    var diags: std.ArrayList(Diag) = .empty;

    var line_no: usize = 0;
    var area_set: [calm_areas.len]bool = @splat(false);
    var rows_set = false;
    var bar_set = false;
    // [sound, bounce]: whether the file has a line for all alerts, and one for approvals alone.
    var alert_set: [2]bool = @splat(false);
    var approval_set: [2]bool = @splat(false);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        line_no += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse {
            try diags.append(a, .{ .line = line_no, .message = "expected key = value" });
            continue;
        };
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const value = unquote(std.mem.trim(u8, line[eq + 1 ..], " \t"));
        for (calm_areas, 0..) |k, ai| if (std.mem.eql(u8, key, k)) {
            area_set[ai] = true;
        };
        if (std.mem.eql(u8, key, "sidebar-rows")) rows_set = true;
        if (std.mem.eql(u8, key, "agent-bar-size")) bar_set = true;
        for ([_][]const u8{ "sound", "bounce" }, 0..) |what, k| if (std.mem.startsWith(u8, key, "notify-") and std.mem.endsWith(u8, key, what)) {
            if (std.mem.startsWith(u8, key, "notify-approval-")) approval_set[k] = true else if (std.mem.startsWith(u8, key, "notify-alert-") or std.mem.eql(u8, key, "notify-sound") or std.mem.eql(u8, key, "notify-dock-bounce")) alert_set[k] = true;
        };
        if (applyKey(&cfg, a, &binds, key, value)) |msg| {
            try diags.append(a, .{ .line = line_no, .message = try std.fmt.allocPrint(a, "{s}: {s}", .{ key, msg }) });
        }
    }
    // V: with calm-window off, an area pick the file does not name stays off (an area pick beats V).
    if (!cfg.calm_window) for (calm_areas, 0..) |k, ai| if (!area_set[ai]) setCalmArea(&cfg, k, false);
    // A file that chose a sound or a bounce for alerts, and nothing for approvals, keeps that choice for approvals too.
    if (alert_set[0] and !approval_set[0]) cfg.notify_approval_sound_set = false;
    if (alert_set[1] and !approval_set[1]) cfg.notify_approval_bounce = null;
    // 0.9.0: the older switches still choose a look when the file has no new key.
    if (!rows_set and !cfg.calm_rows) cfg.sidebar_rows = .one_line;
    if (!bar_set and !cfg.calm_agent_bar) cfg.agent_bar_size = .roomy;
    if (!rows_set and cfg.sidebar_collapsed) cfg.sidebar_rows = .icons;
    // The older way to follow the system: one theme for light and one for dark.
    if (cfg.theme_follow and cfg.theme_light.len > 0 and cfg.theme_dark.len > 0)
        cfg.theme = try std.fmt.allocPrint(a, "light:{s},dark:{s}", .{ cfg.theme_light, cfg.theme_dark });
    cfg.binds = try binds.toOwnedSlice(a);
    cfg.diags = try diags.toOwnedSlice(a);
    return cfg;
}

/// Applies one line. Returns the problem as text, or null when the line was good.
fn applyKey(cfg: *Config, a: std.mem.Allocator, binds: *std.ArrayList(keys.Bind), key: []const u8, value: []const u8) ?[]const u8 {
    const eql = std.mem.eql;
    if (eql(u8, key, "theme")) {
        cfg.theme = if (value.len == 0) null else a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "sidebar-visible")) {
        cfg.sidebar_visible = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "sidebar-width")) {
        const w = std.fmt.parseFloat(f64, value) catch return "expected a number of points";
        if (w < 160 or w > 360) return "must be between 160 and 360";
        cfg.sidebar_width = w;
    } else if (eql(u8, key, "sidebar-position")) {
        if (!eql(u8, value, "left")) return "only left is supported";
    } else if (eql(u8, key, "sidebar-projects")) {
        cfg.sidebar_projects = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "sidebar-light-pill")) {
        cfg.sidebar_light_pill = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "sidebar-compact")) {
        cfg.sidebar_compact = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "sidebar-state-bar")) {
        cfg.sidebar_state_bar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "sidebar-rows")) {
        cfg.sidebar_rows = parseDash(SidebarRows, value) orelse return "expected two-lines, one-line or icons";
    } else if (eql(u8, key, "tab-state")) {
        cfg.tab_state = parseDash(TabState, value) orelse return "expected shape, dot or end";
    } else if (eql(u8, key, "tab-needs")) {
        cfg.tab_needs = parseDash(TabNeeds, value) orelse return "expected tint, edge or mark";
    } else if (eql(u8, key, "tab-open")) {
        cfg.tab_open = parseDash(TabOpen, value) orelse return "expected pill, underline or joined";
    } else if (eql(u8, key, "agent-bar-size")) {
        cfg.agent_bar_size = parseDash(AgentBarSize, value) orelse return "expected slim, text or roomy";
    } else if (eql(u8, key, "theme-mode")) {
        cfg.theme_mode = parseDash(ThemeMode, value) orelse return "expected system, light or dark";
    } else if (eql(u8, key, "status-bar")) {
        cfg.status_bar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-window")) {
        cfg.calm_window = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-rows")) {
        cfg.calm_rows = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-card")) {
        cfg.calm_card = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-title")) {
        cfg.calm_title = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-agent-bar")) {
        cfg.calm_agent_bar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-status-bar")) {
        cfg.calm_status_bar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "calm-history")) {
        cfg.calm_history = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "brand-tiles")) {
        cfg.brand_tiles = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "inline-rename")) {
        cfg.inline_rename = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "styled-menus")) {
        cfg.styled_menus = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "themed-controls")) {
        cfg.themed_controls = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "overlay-scrollers")) {
        cfg.overlay_scrollers = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "compact-usage")) {
        cfg.compact_usage = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "tile-marks")) {
        cfg.tile_marks = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "quiet-divider")) {
        cfg.quiet_divider = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "ink-default")) {
        cfg.ink_default = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "pane-caption-state")) {
        cfg.pane_caption_state = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-bar-merged")) {
        cfg.agent_bar_merged = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "palette-state")) {
        cfg.palette_state = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "status-ports")) {
        cfg.status_ports = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "sidebar-subagent-dots")) {
        cfg.subagent_dots = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "quick-terminal")) {
        cfg.quick_terminal = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "welcome-checklist")) {
        cfg.welcome_checklist = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "palette-scopes")) {
        cfg.palette_scopes = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "toasts")) {
        cfg.toasts = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "tab-mute")) {
        cfg.tab_mute = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "theme-follow-system")) {
        cfg.theme_follow = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "focus-fade")) {
        cfg.focus_fade = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "resize-mode")) {
        cfg.resize_mode = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "prompt-jump")) {
        cfg.prompt_jump = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "webhook-enabled")) {
        cfg.webhook_enabled = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "webhook-needs")) {
        cfg.webhook_needs = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "webhook-done")) {
        cfg.webhook_done = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "tab-follow-title")) {
        cfg.tab_follow_title = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "status-branch")) {
        cfg.status_branch = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "status-usage")) {
        cfg.status_usage = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "status-battery")) {
        cfg.status_battery = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "status-time")) {
        cfg.status_time = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "command-chip")) {
        cfg.command_chip = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "pane-dim")) {
        const n = std.fmt.parseInt(u32, value, 10) catch return "expected a percent from 30 to 100";
        if (n < 30 or n > 100) return "must be between 30 and 100";
        cfg.pane_dim = n;
    } else if (eql(u8, key, "command-banner-secs")) {
        const n = std.fmt.parseInt(u32, value, 10) catch return "expected a number of seconds, 0 for never";
        if (n > 3600) return "must be at most 3600";
        cfg.command_banner_secs = n;
    } else if (eql(u8, key, "theme-light") or eql(u8, key, "theme-dark")) {
        if (value.len > 64 or std.mem.indexOfAny(u8, value, "\n\r\x00") != null) return "expected a theme name";
        const v = a.dupe(u8, value) catch return "out of memory";
        if (eql(u8, key, "theme-light")) cfg.theme_light = v else cfg.theme_dark = v;
    } else if (eql(u8, key, "webhook-url")) {
        if (value.len > 0 and !webhook.validUrl(value)) return "expected an https URL with a host and no user info";
        cfg.webhook_url = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "sidebar-theme")) {
        cfg.sidebar_theme = std.meta.stringToEnum(SidebarTheme, value) orelse return "expected terminal or system";
    } else if (eql(u8, key, "tab-title")) {
        cfg.tab_title = std.meta.stringToEnum(TabTitle, value) orelse return "expected terminal, cwd or command";
    } else if (eql(u8, key, "tab-numbering")) {
        cfg.tab_numbering = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "new-tab-position")) {
        cfg.new_tab_position = if (eql(u8, value, "end")) .end else if (eql(u8, value, "after-current")) .after_current else return "expected end or after-current";
    } else if (eql(u8, key, "artifact-open") or eql(u8, key, "claudeweb-check") or eql(u8, key, "artifacts-claude-local")) {
        // Removed with the Artifacts feature in 0.5.0: still accepted in an old config file and ignored.
    } else if (eql(u8, key, "new-tab-cwd")) {
        cfg.new_tab_cwd = std.meta.stringToEnum(NewTabCwd, value) orelse return "expected inherit or home";
    } else if (eql(u8, key, "close-confirm")) {
        cfg.close_confirm = std.meta.stringToEnum(CloseConfirm, value) orelse return "expected ghostty, always or never";
    } else if (eql(u8, key, "sidebar-collapsed")) {
        cfg.sidebar_collapsed = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "notify-finished-sound") or eql(u8, key, "notify-alert-sound") or eql(u8, key, "notify-sound")) {
        const v: ?[]const u8 = if (std.ascii.eqlIgnoreCase(value, "none") or value.len == 0) null else a.dupe(u8, value) catch return "out of memory";
        // `notify-sound` is the older single key: it sets both events.
        if (!eql(u8, key, "notify-alert-sound")) cfg.notify_finished_sound = v;
        if (!eql(u8, key, "notify-finished-sound")) cfg.notify_alert_sound = v;
    } else if (eql(u8, key, "notify-finished-bounce") or eql(u8, key, "notify-alert-bounce") or eql(u8, key, "notify-dock-bounce")) {
        const v = parseBool(value) orelse return "expected true or false";
        if (!eql(u8, key, "notify-alert-bounce")) cfg.notify_finished_bounce = v;
        if (!eql(u8, key, "notify-finished-bounce")) cfg.notify_alert_bounce = v;
    } else if (eql(u8, key, "notify-approval-sound")) {
        cfg.notify_approval_sound = if (std.ascii.eqlIgnoreCase(value, "none") or value.len == 0) null else a.dupe(u8, value) catch return "out of memory";
        cfg.notify_approval_sound_set = true;
    } else if (eql(u8, key, "notify-command-sound")) {
        cfg.notify_command_sound = if (std.ascii.eqlIgnoreCase(value, "none") or value.len == 0) null else a.dupe(u8, value) catch return "out of memory";
        cfg.notify_command_sound_set = true;
    } else if (eql(u8, key, "notify-command-bounce")) {
        cfg.notify_command_bounce = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "toast-finished")) {
        cfg.toast_finished = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "notify-terminal-card")) {
        cfg.notify_terminal_card = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "notify-approval-bounce")) {
        cfg.notify_approval_bounce = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "app-icon")) {
        if (std.mem.startsWith(u8, value, "custom:")) {
            if (!validIconId(value[7..])) return "expected custom: and an id of letters, digits, - and _";
            cfg.app_icon_custom = a.dupe(u8, value[7..]) catch return "out of memory";
        } else {
            cfg.app_icon = AppIcon.parse(value) orelse return "expected tuxedo-teal, tuxedo-apricot, aussie-slate, aussie-plum or custom:<id>";
            cfg.app_icon_custom = "";
        }
    } else if (eql(u8, key, "welcome-at-launch")) {
        cfg.welcome_at_launch = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "default-folder")) {
        if (value.len == 0) {
            cfg.default_folder = null;
        } else {
            if (value[0] != '/' and !(value[0] == '~' and (value.len == 1 or value[1] == '/'))) return "expected an absolute path or one starting with ~/";
            cfg.default_folder = a.dupe(u8, value) catch return "out of memory";
        }
    } else if (eql(u8, key, "font-family")) {
        cfg.font_family = if (value.len == 0) null else a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "restore-session")) {
        cfg.restore_session = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "window-binding")) {
        cfg.window_binding = std.meta.stringToEnum(WindowBinding, value) orelse return "expected folder or plain";
    } else if (eql(u8, key, "panel-height")) {
        const h = std.fmt.parseFloat(f64, value) catch return "expected a number of points, 0 for automatic";
        if (h != 0 and h < 120) return "must be 0 or at least 120";
        cfg.panel_height = h;
    } else if (eql(u8, key, "panel-visible")) {
        cfg.panel_visible = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "vertical-tabs")) {
        cfg.vertical_tabs = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "auto-save")) {
        cfg.auto_save = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "resources-dir")) {
        cfg.resources_dir = if (value.len == 0) null else a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "keybind")) {
        const b = keys.parseBind(value) catch |e| return switch (e) {
            error.BadTrigger => "bad trigger, expected like cmd+shift+t=new_tab",
            error.BadAction => "unknown action",
        };
        binds.append(a, b) catch return "out of memory";
    } else if (std.mem.startsWith(u8, key, "agent-") or std.mem.startsWith(u8, key, "history-")) {
        return applyAgentKey(cfg, a, key, value);
    } else if (eql(u8, key, "tab-icon") or eql(u8, key, "tab-color") or eql(u8, key, "group-colors")) {
        // Icons and colours belong to a tab, so they live in session.json, set from the row menu.
        return "not a config key in this build";
    } else return applyAgentKey(cfg, a, key, value); // the rest (verbose-logging, update-*, quit-confirm, ...) live there
    return null;
}

fn applyAgentKey(cfg: *Config, a: std.mem.Allocator, key: []const u8, value: []const u8) ?[]const u8 {
    const eql = std.mem.eql;
    if (eql(u8, key, "agent-launch")) {
        cfg.agent_launch = std.meta.stringToEnum(AgentLaunch, value) orelse return "expected buttons or menu";
    } else if (eql(u8, key, "agent-enabled-claude")) {
        cfg.agent_enabled_claude = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-enabled-kiro")) {
        cfg.agent_enabled_kiro = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-enabled-codex")) {
        cfg.agent_enabled_codex = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-usage-claude")) {
        cfg.agent_usage_claude = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-usage-codex")) {
        cfg.agent_usage_codex = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-usage-kiro")) {
        cfg.agent_usage_kiro = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-codex-no-alt-screen")) {
        cfg.agent_codex_no_alt_screen = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-codex-model") or eql(u8, key, "agent-codex-effort") or eql(u8, key, "agent-codex-approval") or eql(u8, key, "agent-codex-sandbox")) {
        if (value.len > 0 and !control.safeWord(value)) return "expected a name with no spaces or quotes";
        const v = a.dupe(u8, value) catch return "out of memory";
        if (eql(u8, key, "agent-codex-model")) cfg.agent_codex_model = v else if (eql(u8, key, "agent-codex-effort")) cfg.agent_codex_effort = v else if (eql(u8, key, "agent-codex-approval")) cfg.agent_codex_approval = v else cfg.agent_codex_sandbox = v;
    } else if (eql(u8, key, "agent-codex-args")) {
        if (!control.safeExtra(value)) return "expected flags with no ; & | < > ` $ \\ ( ) or line breaks";
        cfg.agent_codex_args = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-icon-codex")) {
        if (value.len > 16) return "expected one emoji";
        cfg.agent_icon_codex = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-claude-mode")) {
        const ok = for ([_][]const u8{ "manual", "acceptEdits", "plan", "auto", "last" }) |m| {
            if (eql(u8, value, m)) break true;
        } else false;
        if (!ok) return "expected manual, acceptEdits, plan, auto or last";
        cfg.agent_claude_mode = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-kiro-mode")) {
        if (!eql(u8, value, "default") and !eql(u8, value, "spec")) return "expected default or spec";
        cfg.agent_kiro_mode = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-claude-model") or eql(u8, key, "agent-claude-effort") or eql(u8, key, "agent-kiro-model") or eql(u8, key, "agent-kiro-effort")) {
        // These reach a shell line: a name with a space or a quote is refused here.
        if (value.len > 0 and !control.safeWord(value)) return "expected a name with no spaces or quotes";
        const v = a.dupe(u8, value) catch return "out of memory";
        if (eql(u8, key, "agent-claude-model")) cfg.agent_claude_model = v else if (eql(u8, key, "agent-claude-effort")) cfg.agent_claude_effort = v else if (eql(u8, key, "agent-kiro-model")) cfg.agent_kiro_model = v else cfg.agent_kiro_effort = v;
    } else if (eql(u8, key, "agent-kiro-agent")) {
        if (value.len > 0 and !control.safeWord(value)) return "expected a name with no spaces or quotes";
        cfg.agent_kiro_agent = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-claude-args") or eql(u8, key, "agent-kiro-args")) {
        if (!control.safeExtra(value)) return "expected flags with no ; & | < > ` $ \\ ( ) or line breaks";
        const v = a.dupe(u8, value) catch return "out of memory";
        if (eql(u8, key, "agent-claude-args")) cfg.agent_claude_args = v else cfg.agent_kiro_args = v;
    } else if (eql(u8, key, "agent-kiro-trust-all")) {
        cfg.agent_kiro_trust_all = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-kiro-trust-workspace")) {
        cfg.agent_kiro_trust_workspace = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-icon-claude") or eql(u8, key, "agent-icon-kiro")) {
        if (value.len > 16) return "expected one emoji";
        const v = a.dupe(u8, value) catch return "out of memory";
        if (eql(u8, key, "agent-icon-claude")) cfg.agent_icon_claude = v else cfg.agent_icon_kiro = v;
    } else if (eql(u8, key, "claude-logins")) {
        if (value.len > 700) return "too long";
        cfg.claude_logins = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "claude-logins-shell")) {
        cfg.claude_logins_shell = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "claude-multi")) {
        cfg.claude_multi = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "claude-multi-card")) {
        cfg.claude_multi_card = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "new-claude-as")) {
        cfg.new_claude_as = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "account-everywhere")) {
        cfg.account_everywhere = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "account-move")) {
        cfg.account_move = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "account-switch")) {
        cfg.account_switch = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "acct-entry-sidebar")) {
        cfg.acct_entry_sidebar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "acct-entry-tabstrip")) {
        cfg.acct_entry_tabstrip = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "acct-entry-agentbar")) {
        cfg.acct_entry_agentbar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "acct-entry-history")) {
        cfg.acct_entry_history = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "plugins-tab")) {
        cfg.plugins_tab = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "plugin-sheet")) {
        cfg.plugin_sheet = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "plugin-groups")) {
        cfg.plugin_groups = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "plugin-missing-chip")) {
        cfg.plugin_missing_chip = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "plugins-hidden")) {
        if (value.len > 200) return "too long";
        cfg.plugins_hidden = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "popup-style")) {
        cfg.popup_style = std.meta.stringToEnum(PopupStyle, value) orelse return "expected flat or classic";
    } else if (eql(u8, key, "remote-enabled")) {
        cfg.remote_enabled = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-port")) {
        if (value.len == 0) {
            cfg.remote_port = 0;
        } else {
            const n = std.fmt.parseInt(u16, value, 10) catch return "expected a port from 1024 to 65535";
            if (n < 1024) return "expected a port from 1024 to 65535";
            cfg.remote_port = n;
        }
    } else if (eql(u8, key, "remote-idle-hours")) {
        const n = std.fmt.parseInt(u32, value, 10) catch return "expected hours from 1 to 72";
        if (n < 1 or n > 72) return "must be between 1 and 72";
        cfg.remote_idle_hours = n;
    } else if (eql(u8, key, "remote-max-days")) {
        const n = std.fmt.parseInt(u32, value, 10) catch return "expected days from 1 to 90";
        if (n < 1 or n > 90) return "must be between 1 and 90";
        cfg.remote_max_days = n;
    } else if (eql(u8, key, "remote-readonly-default")) {
        cfg.remote_readonly_default = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-mac-approval")) {
        cfg.remote_mac_approval = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-chip")) {
        cfg.remote_chip = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-phone-tailscale")) {
        cfg.remote_phone_tailscale = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-welcome-seen")) {
        cfg.remote_welcome_seen = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-tailscale-run")) {
        cfg.remote_tailscale_run = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-host")) {
        if (value.len > 120) return "too long";
        for (value) |c| if (!(std.ascii.isAlphanumeric(c) or c == '.' or c == '-')) return "expected a host name like name.tailnet.ts.net";
        cfg.remote_host = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "remote-proxy")) {
        cfg.remote_proxy = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-artifacts")) {
        cfg.remote_artifacts = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "remote-bang-chips")) {
        cfg.remote_bang_chips = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "account-chip")) {
        cfg.account_chip = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "borrowed-badge")) {
        cfg.borrowed_badge = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "account-rings-all")) {
        cfg.account_rings_all = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "welcome-card")) {
        cfg.welcome_card = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "welcome-animation")) {
        cfg.welcome_animation = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "permissions-guide")) {
        cfg.permissions_guide = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "permissions-health")) {
        cfg.permissions_health = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-path")) {
        cfg.agent_path = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-restore")) {
        cfg.agent_restore = if (eql(u8, value, "ask")) .ask else if (eql(u8, value, "resume")) .resume_ else if (eql(u8, value, "off")) .off else return "expected ask, resume or off";
    } else if (eql(u8, key, "agent-bar")) {
        cfg.agent_bar = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-bar-meters")) {
        cfg.agent_bar_meters = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-sidebar-detail")) {
        cfg.agent_sidebar_detail = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "tab-git")) {
        cfg.tab_git = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "tab-git-pr")) {
        cfg.tab_git_pr = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "quit-confirm")) {
        cfg.quit_confirm = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "memory-guard")) {
        cfg.memory_guard = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "memory-floor-mb")) {
        cfg.memory_floor_mb = for ([_]u32{ 0, 512, 1024, 2048, 4096 }) |m| {
            if (std.fmt.parseInt(u32, value, 10) catch 99999 == m) break m;
        } else return "expected 0, 512, 1024, 2048 or 4096 (megabytes)";
    } else if (eql(u8, key, "max-agents")) {
        // Removed: agents are never limited. Old files still load.
    } else if (eql(u8, key, "update-mode")) {
        cfg.update_mode = for ([_][]const u8{ "automatic", "manual", "off" }) |m| {
            if (eql(u8, value, m)) break m;
        } else return "expected automatic, manual or off";
    } else if (eql(u8, key, "update-interval")) {
        cfg.update_interval_h = for ([_]u32{ 1, 6, 12, 24 }) |h| {
            if (std.fmt.parseInt(u32, value, 10) catch 0 == h) break h;
        } else return "expected 1, 6, 12 or 24 (hours)";
    } else if (eql(u8, key, "update-prereleases")) {
        cfg.update_prereleases = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "verbose-logging")) {
        cfg.verbose_logging = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "notify-history")) {
        cfg.notify_history = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-row-compact")) {
        cfg.agent_row_compact = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-idle-dim")) {
        const ok = for ([_][]const u8{ "off", "1h", "2h", "4h", "8h" }) |m| {
            if (eql(u8, value, m)) break true;
        } else false;
        if (!ok) return "expected off, 1h, 2h, 4h or 8h";
        cfg.agent_idle_dim = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-kiro-checkpoint")) {
        cfg.agent_kiro_checkpoint = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "agent-kiro-checkpoint-prompt")) {
        cfg.agent_kiro_checkpoint_prompt = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "agent-stay-awake")) {
        const ok = for ([_][]const u8{ "off", "agents", "always", "1h", "4h" }) |m| {
            if (eql(u8, value, m)) break true;
        } else false;
        if (!ok) return "expected off, agents, always, 1h or 4h";
        cfg.agent_stay_awake = a.dupe(u8, value) catch return "out of memory";
    } else if (eql(u8, key, "history-rename-in-cli")) {
        cfg.history_rename_in_cli = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "pane-captions")) {
        cfg.pane_captions = std.meta.stringToEnum(PaneCaptions, value) orelse return "expected off, splits or always";
    } else if (eql(u8, key, "history-scope")) {
        cfg.history_scope = std.meta.stringToEnum(HistoryScope, value) orelse return "expected folder or all";
    } else if (eql(u8, key, "history-sort")) {
        cfg.history_sort = std.meta.stringToEnum(HistorySort, value) orelse return "expected updated, created, title or starred";
    } else if (eql(u8, key, "history-search-content")) {
        cfg.history_search_content = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-two-line")) {
        cfg.history_two_line = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-wide")) {
        cfg.history_wide = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-group-sort")) {
        cfg.history_group_sort = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-chip-counts")) {
        cfg.history_chip_counts = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-time-tip")) {
        cfg.history_time_tip = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-state-detail")) {
        cfg.history_state_detail = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-hover-actions")) {
        cfg.history_hover_actions = parseBool(value) orelse return "expected true or false";
    } else if (eql(u8, key, "history-search-extra")) {
        cfg.history_search_extra = parseBool(value) orelse return "expected true or false";
    } else return "unknown key";
    return null;
}

/// `~` and `~/x` in `path` become the home folder. The result lives in `buf`.
pub fn expandHome(path: []const u8, home: []const u8, buf: []u8) ?[]const u8 {
    if (path.len == 0) return null;
    if (path[0] != '~') return if (path.len <= buf.len) blk: {
        @memcpy(buf[0..path.len], path);
        break :blk buf[0..path.len];
    } else null;
    return std.fmt.bufPrint(buf, "{s}{s}", .{ home, path[1..] }) catch null;
}

/// `text` with `key = value` set: the first line for that key is replaced, else one is appended.
/// A null value removes the key. All other lines, comments included, are kept as they are.
pub fn setKey(gpa: std.mem.Allocator, text: []const u8, key: []const u8, value: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var done = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const is_key = blk: {
            if (line.len == 0 or line[0] == '#') break :blk false;
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse break :blk false;
            break :blk std.mem.eql(u8, std.mem.trim(u8, line[0..eq], " \t"), key);
        };
        if (is_key) {
            if (done or value == null) continue;
            try out.print(gpa, "{s} = {s}\n", .{ key, value.? });
            done = true;
            continue;
        }
        // The final empty piece after a trailing newline is not a line.
        if (lines.peek() == null and raw.len == 0) break;
        try out.appendSlice(gpa, raw);
        try out.append(gpa, '\n');
    }
    if (!done) if (value) |v| try out.print(gpa, "{s} = {s}\n", .{ key, v });
    return out.toOwnedSlice(gpa);
}

test "calm-window off turns off the area picks it does not see, an area pick beats it" {
    const gpa = std.testing.allocator;
    var c = try parse(gpa, "calm-window = false\ncalm-rows = true\n");
    defer c.arena.deinit();
    try std.testing.expect(c.calm_rows and !c.calm_card and !c.brand_tiles);
    var d = try parse(gpa, "");
    defer d.arena.deinit();
    try std.testing.expect(d.calm_window and d.calm_rows and d.calm_card and d.ink_default and d.inline_rename and d.compact_usage and d.tile_marks and d.quiet_divider);
}

test "defaults are DESIGN section 6" {
    var c = try parse(std.testing.allocator, "");
    defer c.deinit();
    try std.testing.expect(c.sidebar_visible);
    try std.testing.expectEqual(@as(f64, 220), c.sidebar_width);
    try std.testing.expectEqual(NewTabPosition.after_current, c.new_tab_position);
    try std.testing.expect(c.notify_finished_sound == null and c.notify_alert_sound == null);
    try std.testing.expect(!c.notify_finished_bounce and !c.notify_alert_bounce);
    try std.testing.expectEqualStrings("Ping", c.notify_approval_sound.?);
    try std.testing.expect(c.notify_approval_sound_set and c.notify_approval_bounce.?);
    var own = try parse(std.testing.allocator, "notify-alert-sound = none\nnotify-alert-bounce = false\n");
    defer own.deinit();
    try std.testing.expect(!own.notify_approval_sound_set and own.notify_approval_bounce == null);
    try std.testing.expect(c.restore_session and !c.tab_numbering and !c.sidebar_collapsed and !c.welcome_at_launch);
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
}

test "every key, comments and quotes" {
    const text =
        \\# a comment
        \\theme = "Dracula"
        \\sidebar-visible = false
        \\sidebar-width = 260
        \\sidebar-theme = system
        \\tab-title = cwd
        \\tab-numbering = true
        \\new-tab-position = end
        \\new-tab-cwd = home
        \\close-confirm = never
        \\notify-sound = none
        \\notify-dock-bounce = false
        \\notify-finished-sound = Hero
        \\notify-alert-bounce = true
        \\notify-approval-sound = Glass
        \\notify-approval-bounce = true
        \\sidebar-collapsed = true
        \\welcome-at-launch = true
        \\font-family = Menlo
        \\restore-session = false
        \\window-binding = plain
        \\panel-height = 300
        \\panel-visible = true
        \\resources-dir = /opt/ghostty
        \\keybind = cmd+y=new_tab
        \\keybind = cmd+shift+t=unbind
        \\
    ;
    var c = try parse(std.testing.allocator, text);
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
    try std.testing.expectEqualStrings("Dracula", c.theme.?);
    try std.testing.expect(!c.sidebar_visible);
    try std.testing.expectEqual(@as(f64, 260), c.sidebar_width);
    try std.testing.expectEqual(SidebarTheme.system, c.sidebar_theme);
    try std.testing.expectEqual(TabTitle.cwd, c.tab_title);
    try std.testing.expectEqual(NewTabPosition.end, c.new_tab_position);
    try std.testing.expectEqual(NewTabCwd.home, c.new_tab_cwd);
    try std.testing.expectEqual(CloseConfirm.never, c.close_confirm);
    try std.testing.expectEqualStrings("Hero", c.notify_finished_sound.?);
    try std.testing.expect(c.notify_alert_sound == null);
    try std.testing.expect(!c.notify_finished_bounce and c.notify_alert_bounce and !c.restore_session);
    try std.testing.expect(c.notify_approval_sound_set and c.notify_approval_bounce.?);
    try std.testing.expectEqualStrings("Glass", c.notify_approval_sound.?);
    try std.testing.expect(c.sidebar_collapsed and c.welcome_at_launch);
    try std.testing.expectEqualStrings("Menlo", c.font_family.?);
    try std.testing.expectEqualStrings("/opt/ghostty", c.resources_dir.?);
    try std.testing.expectEqual(WindowBinding.plain, c.window_binding);
    try std.testing.expectEqual(@as(f64, 300), c.panel_height);
    try std.testing.expect(c.panel_visible);
    try std.testing.expectEqual(@as(usize, 2), c.binds.len);
}

test "a bad line is a diagnostic and the rest still applies" {
    const text = "sidebar-width = abc\nbogus = 1\ngarbage line\nkeybind = cmd+q=explode\nsidebar-width = 999\ntab-title = cwd\n";
    var c = try parse(std.testing.allocator, text);
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 5), c.diags.len);
    try std.testing.expectEqual(@as(usize, 1), c.diags[0].line);
    try std.testing.expectEqualStrings("bogus: unknown key", c.diags[1].message);
    try std.testing.expectEqual(@as(f64, 220), c.sidebar_width);
    try std.testing.expectEqual(TabTitle.cwd, c.tab_title);
}

test "default-folder: absolute or ~, expanded on use" {
    var c = try parse(std.testing.allocator, "default-folder = ~/Developer\n");
    defer c.deinit();
    try std.testing.expectEqualStrings("~/Developer", c.default_folder.?);
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/Users/x/Developer", expandHome(c.default_folder.?, "/Users/x", &b).?);
    try std.testing.expectEqualStrings("/Users/x", expandHome("~", "/Users/x", &b).?);
    try std.testing.expectEqualStrings("/opt/p", expandHome("/opt/p", "/Users/x", &b).?);
    var bad = try parse(std.testing.allocator, "default-folder = Developer\ndefault-folder = \n");
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 1), bad.diags.len);
    try std.testing.expect(bad.default_folder == null);
}

test "setKey replaces, appends and removes" {
    const gpa = std.testing.allocator;
    const a = try setKey(gpa, "# top\ntheme = Old\ntab-title = cwd\n", "theme", "New");
    defer gpa.free(a);
    try std.testing.expectEqualStrings("# top\ntheme = New\ntab-title = cwd\n", a);
    const b = try setKey(gpa, "tab-title = cwd", "theme", "New");
    defer gpa.free(b);
    try std.testing.expectEqualStrings("tab-title = cwd\ntheme = New\n", b);
    const c = try setKey(gpa, "", "theme", "X");
    defer gpa.free(c);
    try std.testing.expectEqualStrings("theme = X\n", c);
    const d = try setKey(gpa, "theme = A\ntheme = B\nx = 1\n", "theme", null);
    defer gpa.free(d);
    try std.testing.expectEqualStrings("x = 1\n", d);
}

test "memory guard keys: defaults, values and refusals" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expect(d.memory_guard);
    try std.testing.expectEqual(@as(u32, 1024), d.memory_floor_mb);
    var c = try parse(gpa, "memory-guard = false\nmemory-floor-mb = 0\nmax-agents = unlimited\n");
    defer c.deinit();
    try std.testing.expect(!c.memory_guard);
    try std.testing.expectEqual(@as(u32, 0), c.memory_floor_mb);
    var bad = try parse(gpa, "max-agents = 9\nmemory-floor-mb = 7\n");
    defer bad.deinit();
    try std.testing.expectEqual(@as(u32, 1024), bad.memory_floor_mb);
}

test "removed artifact keys are accepted and ignored" {
    const gpa = std.testing.allocator;
    var c = try parse(gpa, "artifact-open = popup\nclaudeweb-check = false\nartifacts-claude-local = true\n");
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
}

test "UI build keys: defaults and values" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expect(d.sidebar_compact and d.sidebar_state_bar and d.sidebar_light_pill and d.pane_caption_state and d.agent_bar_merged and d.palette_state and !d.status_bar);
    var c = try parse(gpa, "status-bar = true\nsidebar-compact = false\n");
    defer c.deinit();
    try std.testing.expect(c.status_bar and !c.sidebar_compact);
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
}

test "agent and history keys: defaults, values, and refusal of words that would break a shell line" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expectEqual(AgentLaunch.buttons, d.agent_launch);
    try std.testing.expect(d.agent_enabled_claude and d.agent_enabled_kiro and d.agent_bar and d.agent_bar_meters and d.agent_sidebar_detail);
    try std.testing.expect(!d.agent_row_compact);
    try std.testing.expect(d.notify_history);
    try std.testing.expectEqualStrings("off", d.agent_idle_dim);
    try std.testing.expect(!d.agent_kiro_checkpoint and !d.history_rename_in_cli and d.history_search_extra and d.history_search_content);
    try std.testing.expectEqualStrings("auto", d.agent_claude_mode);
    try std.testing.expectEqualStrings("opus", d.agent_claude_model);
    try std.testing.expectEqualStrings("high", d.agent_claude_effort);
    try std.testing.expectEqualStrings("", d.agent_kiro_model);
    try std.testing.expect(!d.agent_kiro_trust_all and !d.agent_kiro_trust_workspace);
    try std.testing.expectEqualStrings("off", d.agent_stay_awake);
    try std.testing.expectEqual(HistoryScope.folder, d.history_scope);
    try std.testing.expectEqual(PaneCaptions.splits, d.pane_captions);
    var c = try parse(gpa,
        \\agent-launch = menu
        \\agent-claude-mode = plan
        \\agent-claude-model = opus
        \\agent-kiro-mode = spec
        \\agent-restore = resume
        \\agent-stay-awake = 4h
        \\history-sort = starred
        \\history-scope = all
        \\pane-captions = always
        \\agent-claude-model = bad; rm -rf
        \\agent-kiro-mode = plan
        \\agent-stay-awake = 2h
        \\history-sort = random
    );
    defer c.deinit();
    try std.testing.expectEqual(AgentLaunch.menu, c.agent_launch);
    try std.testing.expectEqualStrings("plan", c.agent_claude_mode);
    // The bad model line left the earlier good value alone.
    try std.testing.expectEqualStrings("opus", c.agent_claude_model);
    try std.testing.expectEqualStrings("spec", c.agent_kiro_mode);
    try std.testing.expectEqual(AgentRestore.resume_, c.agent_restore);
    try std.testing.expectEqualStrings("4h", c.agent_stay_awake);
    try std.testing.expectEqual(HistorySort.starred, c.history_sort);
    try std.testing.expectEqual(HistoryScope.all, c.history_scope);
    try std.testing.expectEqual(PaneCaptions.always, c.pane_captions);
    try std.testing.expectEqual(@as(usize, 4), c.diags.len);
}

test "per-agent launch keys: values kept, empty clears, unsafe flags refused" {
    var c = try parse(std.testing.allocator,
        \\agent-claude-model =
        \\agent-claude-effort = max
        \\agent-claude-args = --chrome
        \\agent-kiro-agent = dev
        \\agent-kiro-trust-all = true
        \\agent-kiro-args = --tui; rm x
        \\agent-kiro-trust-workspace = maybe
    );
    defer c.deinit();
    try std.testing.expectEqualStrings("", c.agent_claude_model);
    try std.testing.expectEqualStrings("max", c.agent_claude_effort);
    try std.testing.expectEqualStrings("--chrome", c.agent_claude_args);
    try std.testing.expectEqualStrings("dev", c.agent_kiro_agent);
    try std.testing.expect(c.agent_kiro_trust_all and !c.agent_kiro_trust_workspace);
    try std.testing.expectEqualStrings("", c.agent_kiro_args);
    try std.testing.expectEqual(@as(usize, 2), c.diags.len);
}

test "codex keys: off by default, values kept, unsafe values refused" {
    var d = try parse(std.testing.allocator, "");
    defer d.deinit();
    try std.testing.expect(!d.agent_enabled_codex and !d.agent_usage_kiro and d.agent_usage_claude);
    var c = try parse(std.testing.allocator, "agent-enabled-codex = true\nagent-codex-approval = on-request\nagent-codex-sandbox = a b\nagent-codex-args = --search\n");
    defer c.deinit();
    try std.testing.expect(c.agent_enabled_codex);
    try std.testing.expectEqualStrings("on-request", c.agent_codex_approval);
    try std.testing.expectEqualStrings("", c.agent_codex_sandbox);
    try std.testing.expectEqualStrings("--search", c.agent_codex_args);
    try std.testing.expectEqual(@as(usize, 1), c.diags.len);
}

test "provider tab icons: empty by default, an emoji is kept, a long value is refused" {
    var d = try parse(std.testing.allocator, "");
    defer d.deinit();
    try std.testing.expectEqualStrings("", d.agent_icon_claude);
    var c = try parse(std.testing.allocator, "agent-icon-claude = 🤖\nagent-icon-kiro = this is far too long for one emoji\n");
    defer c.deinit();
    try std.testing.expectEqualStrings("🤖", c.agent_icon_claude);
    try std.testing.expectEqualStrings("", c.agent_icon_kiro);
    try std.testing.expectEqual(@as(usize, 1), c.diags.len);
}

test "vertical tabs and auto save: defaults, parse and the settings round trip" {
    var d = try parse(std.testing.allocator, "");
    defer d.deinit();
    try std.testing.expect(d.vertical_tabs and d.auto_save);
    var c = try parse(std.testing.allocator, "vertical-tabs = false\nauto-save = false\n");
    defer c.deinit();
    try std.testing.expect(!c.vertical_tabs and !c.auto_save);
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
    var bad = try parse(std.testing.allocator, "vertical-tabs = maybe\n");
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 1), bad.diags.len);
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("false", @import("../model/settings.zig").valueOf(&c, "vertical-tabs", &buf));
}

test "app-icon parses its four values, defaults to tuxedo-teal and rejects others" {
    var d = try parse(std.testing.allocator, "");
    defer d.deinit();
    try std.testing.expectEqual(AppIcon.tuxedo_teal, d.app_icon);
    var c = try parse(std.testing.allocator, "app-icon = aussie-plum\n");
    defer c.deinit();
    try std.testing.expectEqual(AppIcon.aussie_plum, c.app_icon);
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
    var bad = try parse(std.testing.allocator, "app-icon = nope\n");
    defer bad.deinit();
    try std.testing.expectEqual(AppIcon.tuxedo_teal, bad.app_icon);
    try std.testing.expectEqual(@as(usize, 1), bad.diags.len);
}

test "verbose-logging key: off by default, parses a boolean" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expect(!d.verbose_logging);
    var c = try parse(gpa, "verbose-logging = true\n");
    defer c.deinit();
    try std.testing.expect(c.verbose_logging);
}

test "round 2 settings: anything that sends data or opens something is off by default, and the webhook takes https only" {
    var d = try parse(std.testing.allocator, "");
    defer d.deinit();
    try std.testing.expect(!d.webhook_enabled and !d.quick_terminal and !d.theme_follow);
    try std.testing.expect(!d.status_branch and !d.status_usage and !d.status_battery and !d.status_time);
    try std.testing.expectEqualStrings("", d.webhook_url);
    var ok = try parse(std.testing.allocator, "webhook-url = https://ntfy.sh/topic\npane-dim = 55\ncommand-banner-secs = 0\n");
    defer ok.deinit();
    try std.testing.expectEqual(@as(usize, 0), ok.diags.len);
    try std.testing.expectEqualStrings("https://ntfy.sh/topic", ok.webhook_url);
    try std.testing.expectEqual(@as(u32, 55), ok.pane_dim);
    var bad = try parse(std.testing.allocator, "webhook-url = http://ntfy.sh/topic\npane-dim = 10\n");
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 2), bad.diags.len);
    try std.testing.expectEqualStrings("", bad.webhook_url);
    try std.testing.expectEqual(@as(u32, 70), bad.pane_dim);
}

test "phone remote keys: off by default, safe defaults, and explicit values win" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expect(!d.remote_enabled);
    try std.testing.expectEqual(@as(u16, 0), d.remote_port);
    try std.testing.expectEqual(@as(u32, 24), d.remote_idle_hours);
    try std.testing.expectEqual(@as(u32, 30), d.remote_max_days);
    try std.testing.expect(!d.remote_readonly_default and !d.remote_mac_approval and d.remote_chip and !d.remote_welcome_seen);
    try std.testing.expect(!d.remote_phone_tailscale);
    // Phone remote v2: MeowTerm runs Tailscale by default, with no manual host.
    try std.testing.expect(d.remote_tailscale_run and d.remote_host.len == 0);
    var t = try parse(gpa, "remote-tailscale-run = false\nremote-host = mac.tail1.ts.net\n");
    defer t.deinit();
    try std.testing.expect(!t.remote_tailscale_run);
    try std.testing.expectEqualStrings("mac.tail1.ts.net", t.remote_host);
    var badh = try parse(gpa, "remote-host = a b;rm\n");
    defer badh.deinit();
    try std.testing.expectEqual(@as(usize, 0), badh.remote_host.len);
    var c = try parse(gpa, "remote-enabled = true\nremote-port = 7700\nremote-idle-hours = 2\nremote-mac-approval = true\n");
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
    try std.testing.expect(c.remote_enabled and c.remote_mac_approval);
    try std.testing.expectEqual(@as(u16, 7700), c.remote_port);
    var bad = try parse(gpa, "remote-port = 80\nremote-idle-hours = 500\nremote-max-days = x\n");
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 3), bad.diags.len);
    try std.testing.expectEqual(@as(u16, 0), bad.remote_port);
}

test "plugins and popup keys: defaults on, flat popups, and explicit values win" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expect(d.account_move and d.account_switch);
    try std.testing.expect(d.acct_entry_sidebar and d.acct_entry_tabstrip and d.acct_entry_agentbar and d.acct_entry_history);
    try std.testing.expect(d.plugins_tab and d.plugin_sheet and d.plugin_groups and d.plugin_missing_chip);
    try std.testing.expectEqual(PopupStyle.flat, d.popup_style);
    try std.testing.expectEqualStrings("", d.plugins_hidden);
    var c = try parse(gpa,
        \\account-move = false
        \\popup-style = classic
        \\plugins-hidden = claude-multi
        \\acct-entry-history = false
    );
    defer c.deinit();
    try std.testing.expectEqual(@as(usize, 0), c.diags.len);
    try std.testing.expect(!c.account_move and c.account_switch and !c.acct_entry_history);
    try std.testing.expectEqual(PopupStyle.classic, c.popup_style);
    try std.testing.expectEqualStrings("claude-multi", c.plugins_hidden);
    var bad = try parse(gpa, "popup-style = round");
    defer bad.deinit();
    try std.testing.expectEqual(@as(usize, 1), bad.diags.len);
}

test "customizability keys: defaults, values, bad values and the older switches" {
    const gpa = std.testing.allocator;
    var d = try parse(gpa, "");
    defer d.deinit();
    try std.testing.expect(d.sidebar_rows == .two_lines and d.tab_state == .shape and d.tab_needs == .tint and d.tab_open == .pill and d.agent_bar_size == .slim and d.theme_mode == .dark);
    var c = try parse(gpa, "sidebar-rows = one-line\ntab-state = end\ntab-needs = edge\ntab-open = joined\nagent-bar-size = text\ntheme-mode = system\n");
    defer c.deinit();
    try std.testing.expect(c.sidebar_rows == .one_line and c.tab_state == .end and c.tab_needs == .edge and c.tab_open == .joined and c.agent_bar_size == .text and c.theme_mode == .system);
    var bad = try parse(gpa, "sidebar-rows = three\n");
    defer bad.deinit();
    try std.testing.expect(bad.diags.len == 1 and bad.sidebar_rows == .two_lines);
    var old = try parse(gpa, "calm-rows = false\ncalm-agent-bar = false\n");
    defer old.deinit();
    try std.testing.expect(old.sidebar_rows == .one_line and old.agent_bar_size == .roomy);
    // A new key wins over the older switch, in any order.
    var both = try parse(gpa, "sidebar-rows = icons\ncalm-rows = false\n");
    defer both.deinit();
    try std.testing.expect(both.sidebar_rows == .icons);
    try std.testing.expectEqualStrings("two-lines", dashName(d.sidebar_rows));
}

test "a sound for commands does not change the sound for questions" {
    var c = try parse(std.testing.allocator, "notify-command-sound = Glass\nnotify-command-bounce = true\n");
    defer c.deinit();
    try std.testing.expect(c.notify_approval_sound_set and c.notify_approval_bounce.?);
}

test "the icons-only and follow-the-system keys of 0.8 choose the new look and a light and dark theme" {
    var c = try parse(std.testing.allocator, "sidebar-collapsed = true\ntheme = Nord\ntheme-follow-system = true\ntheme-light = A\ntheme-dark = B\n");
    defer c.deinit();
    try std.testing.expect(c.sidebar_rows == .icons);
    try std.testing.expectEqualStrings("light:A,dark:B", c.theme.?);
    var d = try parse(std.testing.allocator, "sidebar-collapsed = true\nsidebar-rows = two-lines\n");
    defer d.deinit();
    try std.testing.expect(d.sidebar_rows == .two_lines);
}
