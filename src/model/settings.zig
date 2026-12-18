//! The settings window without a window: the page list, every control with
//! its config key, range and default, how a control's value is written to the MeowTerm config and
//! read back, and Restore Defaults. ui/settings.zig builds the controls from this table and
//! applies the answers. Pure Zig, so the round trip is unit tested.
const std = @import("std");
const config = @import("../app/config.zig");

pub const Page = enum {
    appearance,
    /// Start folder, windows, closing and the terminal panel.
    general,
    /// The sidebar and how tabs open.
    tabs,
    text,
    /// One card per agent, then the agent bar, restart and History.
    agents,
    /// Built-in and added plugins: list at the left, detail at the right (model/plugins.zig).
    plugins,
    /// The phone remote: master switch, expiry, approval rules, paired phones (ipc/remote.zig).
    phone,
    notifications,
    /// What macOS lets MeowTerm do, one row per permission it uses (app/perms.zig).
    permissions,
    shortcuts,
    /// Live memory figures and the Memory guard (app/resources.zig).
    resources,
    /// Automatic updates (app/updater.zig).
    updates,
    about,

    pub fn title(self: Page) []const u8 {
        return switch (self) {
            .appearance => "Appearance",
            .general => "General",
            .tabs => "Tabs & Sidebar",
            .text => "Text",
            .agents => "Agents",
            .plugins => "Plugins",
            .phone => "Phone remote",
            .notifications => "Notifications",
            .permissions => "Permissions",
            .shortcuts => "Shortcuts",
            .resources => "Resources",
            .updates => "Updates",
            .about => "About",
        };
    }

    /// The one-line summary under the page title (13 pt, secondary).
    pub fn summary(self: Page) []const u8 {
        return switch (self) {
            .appearance => "Pick a theme. It previews at once and is saved with Save.",
            .general => "Where windows start, what comes back, and the shell panel.",
            .tabs => "Where tabs live and how a new one opens.",
            .text => "Size of the whole interface and the terminal font.",
            .agents => "Switch Claude, Codex and Kiro on or off, set how each starts, and the bar and History they share.",
            .plugins => "Add-ons that ship with MeowTerm or that you install. Each one has its own switch and settings.",
            .phone => "Use your agent sessions from your phone over your private Tailscale network. Off until you turn it on.",
            .notifications => "Sounds and Dock bounces while MeowTerm is in the background.",
            .permissions => "What macOS lets MeowTerm do, and a button for each one that is not on.",
            .shortcuts => "Every key MeowTerm knows, and where it comes from.",
            .resources => "Memory in use and the Memory guard. Terminals and agents are never limited.",
            .updates => "New versions of MeowTerm, checked against a signature before they install.",
            .about => "Version and licence.",
        };
    }

    /// The SF Symbol of the page in the list.
    pub fn symbol(self: Page) [:0]const u8 {
        return switch (self) {
            .appearance => "paintpalette",
            .general => "gearshape",
            .tabs => "sidebar.left",
            .text => "textformat.size",
            .agents => "sparkles",
            .plugins => "puzzlepiece.extension",
            .phone => "iphone",
            .notifications => "bell",
            .permissions => "hand.raised",
            .shortcuts => "keyboard",
            .resources => "memorychip",
            .updates => "arrow.down.circle",
            .about => "info.circle",
        };
    }

    /// The colour of the tile behind the symbol in the page list, as 0xRRGGBB.
    pub fn tile(self: Page) u32 {
        return switch (self) {
            .appearance => 0xAF52DE,
            .general => 0x8E8E93,
            .tabs => 0x0A84FF,
            .text => 0xFF9F0A,
            .agents => 0xFF375F,
            .plugins => 0x7AA2FF,
            .phone => 0x5AC8FA,
            .notifications => 0xFF453A,
            .permissions => 0x30D158,
            .shortcuts => 0x636366,
            .resources => 0x5E5CE6,
            .updates => 0x34C759,
            .about => 0x30B0C7,
        };
    }
};

pub const pages = std.enums.values(Page);

/// A page as the value of the header tile's `@` ivar. Zig checks that an int made into an `id` is
/// 8-aligned, so the old `index + 1` (2 for General) panicked on every page but Appearance.
/// 0 stays "no page".
pub fn pageTag(p: Page) usize {
    return (@as(usize, @intFromEnum(p)) + 1) * 8;
}

pub fn pageOfTag(raw: usize) ?Page {
    if (raw == 0 or raw % 8 != 0 or raw / 8 > pages.len) return null;
    return pages[raw / 8 - 1];
}

test "page tags are 8-aligned and come back as the same page" {
    for (pages) |p| {
        try std.testing.expectEqual(@as(usize, 0), pageTag(p) % 8);
        try std.testing.expectEqual(p, pageOfTag(pageTag(p)).?);
    }
    try std.testing.expect(pageOfTag(0) == null);
    try std.testing.expect(pageOfTag(2) == null);
    try std.testing.expect(pageOfTag((pages.len + 1) * 8) == null);
}

pub const Kind = union(enum) {
    toggle,
    /// `zero_below`: a value under it is written as 0 (the panel height is 0 or at least 120).
    slider: struct { min: f64, max: f64, step: f64, unit: []const u8 = "", zero_below: f64 = 0 },
    /// The values written to the file; the labels are shown.
    /// A folder path, chosen with a folder picker (`~` allowed). Empty means unset.
    folder,
    /// One line of text, written when editing ends. Used for model names.
    text,
    /// `seg`: a segmented control instead of a pop-up (a short fixed set).
    popup: struct { values: []const []const u8, labels: []const []const u8, seg: bool = false },
    /// A button with this label; it writes nothing. The key names what it does.
    action: []const u8,
    /// A line of read-only text at the right (an agent's install state); the key names which one.
    info,
};

pub const Item = struct {
    page: Page,
    /// The card the row sits in (uppercase title); rows with the same card are grouped.
    card: []const u8 = "",
    title: []const u8,
    note: []const u8 = "",
    key: []const u8,
    kind: Kind,
    /// What the file means when the key is missing, as written to the file.
    default: []const u8,
    /// A toggle key that must be on for this row to be enabled.
    needs: []const u8 = "",
    /// Rarely used: shown in the page's collapsed Advanced group.
    advanced: bool = false,
};

/// The line under a card's title. Empty for a card with no description.
pub fn cardNote(card: []const u8) []const u8 {
    const eql = std.mem.eql;
    const pairs = [_][2][]const u8{
        .{ "Start", "Where a new window or tab begins, and what comes back at launch." },
        .{ "Terminal panel", "A shell under the tabs, like an editor's." },
        .{ "Closing", "What happens when you close a tab or a window." },
        .{ "Sidebar", "Where the tabs are listed." },
        .{ "New tabs", "How a tab opens and what it is called." },
                .{ "Claude", "Defaults for every Claude chat MeowTerm starts. The CLI's own settings still apply to anything left empty." },
        .{ "Codex", "Off until you turn it on. MeowTerm cannot tell when Codex waits for you." },
        .{ "Kiro", "Defaults for every Kiro chat MeowTerm starts." },
        .{ "Trusted folders", "Folders the agents may start in without asking about trust. Off until you add one." },
        .{ "Agent bar and History", "Shared by all agents: the strip under a terminal, the usage rings, restart and the History list." },
        .{ "A command finishes", "A shell command ends in a tab you are not looking at." },
        .{ "A terminal sends a notification", "Includes the terminal bell." },
        .{ "An agent needs you", "An agent asks for permission or finishes a turn." },
        .{ "History options", "Search and naming details." },
        .{ "History popover", "What the History popover under the title row shows. Each part switches off on its own." },
        .{ "Restart", "Fonts already in use change only when MeowTerm starts again." },
        .{ "Memory guard", "Holds MeowTerm's own background work back while the Mac is short of memory." },
        .{ "Log", "What MeowTerm records about itself. No secrets, tokens or message text are written." },
        .{ "Rows", "What a terminal tab's row shows besides its name." },
        .{ "Split panes", "How each pane in a split is labelled." },
        .{ "Window", "Bars across the whole window." },
        .{ "Drop-down terminal", "A terminal that slides over any app. Off until you turn it on." },
        .{ "Theme by appearance", "One theme for light and one for dark, switched with macOS." },
        .{ "In-app cards", "Cards inside the window for events in other tabs." },
        .{ "Phone webhook", "Sends a short line to a URL you choose. Nothing is sent while it is off." },
        .{ "Notifications centre", "The list behind the bell in the title row." },
        .{ "Phone remote", "Nothing listens until the switch is on. The server only answers on this Mac (127.0.0.1); you reach it with tailscale serve, never Funnel." },
        .{ "Phone safety", "Each paired phone starts read-only. Typing needs the Input switch on its row below." },
        .{ "Phone surfaces", "Each part of the phone page switches off on its own." },
        .{ "claude-multi", "Settings of the claude-multi plugin: which surfaces show other logins and where a chat can move to another one." },
        .{ "Plugins page", "How this page itself looks. Each part switches off on its own." },
        .{ "Popups", "The look of every small floating surface." },
        .{ "Updates", "Checked on GitHub. An update installs only when its checksum and signature are right." },
    };
    for (pairs) |pr| if (eql(u8, pr[0], card)) return pr[1];
    return "";
}

/// Whether changing this key moves the sidebars of open windows (the others leave them as the user set them).
pub fn movesSidebar(key: []const u8) bool {
    for ([_][]const u8{ "sidebar-visible", "sidebar-width", "sidebar-collapsed" }) |k| if (std.mem.eql(u8, key, k)) return true;
    return false;
}

test "only the three sidebar keys move the sidebars" {
    try std.testing.expect(movesSidebar("sidebar-width"));
    try std.testing.expect(movesSidebar("sidebar-collapsed"));
    try std.testing.expect(!movesSidebar("notify-alert-sound"));
    try std.testing.expect(!movesSidebar("vertical-tabs"));
}

/// The value nearest `v` on a grid of `step`, kept inside the range.
pub fn snap(v: f64, min: f64, max: f64, step: f64) f64 {
    return std.math.clamp(@round(v / step) * step, min, max);
}

/// The width a row's control takes at its right edge: the title and note stop short of it, so a note is cut
/// only by the control it really sits beside (a toggle leaves room for a long note, a popup does not).
pub fn controlWidth(kind: Kind, control_w: f64, toggle_w: f64, action_w: f64, folder_extra: f64) f64 {
    return switch (kind) {
        .toggle => toggle_w,
        .action => action_w,
        .folder => control_w + folder_extra,
        else => control_w,
    };
}

/// The tops of two stacked lines of heights `a` and `b`, centred in a row `h` tall, so they never overlap.
pub fn twoLine(h: f64, a: f64, b: f64) [2]f64 {
    const top = @floor((h - a - b) / 2);
    return .{ top, top + a };
}

pub const sounds = [_][]const u8{ "none", "Glass", "Ping", "Pop", "Purr", "Hero", "Submarine", "Funk", "Tink", "Blow", "Bottle" };
pub const sound_labels = [_][]const u8{ "None", "Glass", "Ping", "Pop", "Purr", "Hero", "Submarine", "Funk", "Tink", "Blow", "Bottle" };

const bool_values = [_][]const u8{ "false", "true" };

pub const items = [_]Item{
    // Appearance is the theme grid (ui/themes.zig); Text is built by hand (ui/settings.zig).
    // General
    .{ .page = .general, .card = "Start", .title = "Default folder", .note = "New windows and tabs start here. It wins over \"same folder\".", .key = "default-folder", .kind = .folder, .default = "" },
    .{ .page = .general, .card = "Start", .title = "Windows", .note = "Open a folder in its own window, or as a tab of this one.", .key = "window-binding", .kind = .{ .popup = .{ .values = &.{ "folder", "plain" }, .labels = &.{ "One per folder", "Plain" }, .seg = true } }, .default = "folder" },
    .{ .page = .general, .card = "Start", .title = "Welcome window at launch", .note = "Shows recent folders instead of a shell.", .key = "welcome-at-launch", .kind = .toggle, .default = "false" },
    .{ .page = .general, .card = "Start", .title = "State in the command palette", .note = "Tabs show the agent's logo and live state.", .key = "palette-state", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Start", .title = "Reopen tabs at launch", .note = "Brings back your tabs, groups and splits.", .key = "restore-session", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Terminal panel", .title = "Show in new windows", .key = "panel-visible", .kind = .toggle, .default = "false" },
    .{ .page = .general, .card = "Terminal panel", .title = "Default height", .note = "0 is automatic: 240 points or 40 percent. At least 120 otherwise.", .key = "panel-height", .kind = .{ .slider = .{ .min = 0, .max = 800, .step = 20, .unit = " pt", .zero_below = 120 } }, .default = "0" },
    .{ .page = .general, .card = "Closing", .title = "Confirm before quitting", .note = "Cmd+Q asks first and says what would end.", .key = "quit-confirm", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Closing", .title = "Confirm before closing", .note = "Ghostty asks only when a command is running.", .key = "close-confirm", .kind = .{ .popup = .{ .values = &.{ "ghostty", "always", "never" }, .labels = &.{ "When busy", "Always", "Never" }, .seg = true } }, .default = "ghostty" },
    .{ .page = .general, .card = "Start", .title = "Get-started checklist", .note = "Five steps in the Welcome window that tick themselves.", .key = "welcome-checklist", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Start", .title = "One-card Welcome", .note = "First launch shows one card: permissions, agents and three things to try. Off: the older agents dialog.", .key = "welcome-card", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Start", .title = "Welcome animation", .note = "Cards slide in and the drag hint loops, only while their window is visible. Always off under Reduce Motion.", .key = "welcome-animation", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Start", .title = "Permissions health row", .note = "A row at the top of Settings > Permissions that says how many are granted.", .key = "permissions-health", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Start", .title = "Full Disk Access guide", .note = "A small panel beside System Settings with MeowTerm's icon to drag into the list. Off: the button only opens the pane.", .key = "permissions-guide", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Start", .title = "Scopes in the command palette", .note = "Chips under the field and the @ > / prefixes.", .key = "palette-scopes", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Terminal panel", .title = "Jump between prompts", .note = "Cmd+Up and Cmd+Down. Off by default: full-screen programs such as less and vim lose those keys while it is on. Needs the shell integration that Ghostty injects.", .key = "prompt-jump", .kind = .toggle, .default = "false" },
    .{ .page = .general, .card = "Drop-down terminal", .title = "Global hotkey", .note = "Ctrl+Opt+Space shows a terminal over any app and hides it again. Registers one system hotkey.", .key = "quick-terminal", .kind = .toggle, .default = "false" },
    .{ .page = .general, .card = "Theme by appearance", .title = "Follow macOS", .note = "Use the two themes below when macOS switches between light and dark.", .key = "theme-follow-system", .kind = .toggle, .default = "false" },
    .{ .page = .general, .card = "Theme by appearance", .title = "Light theme", .note = "The name of a theme, for example Rose Pine Dawn.", .key = "theme-light", .kind = .text, .default = "", .needs = "theme-follow-system" },
    .{ .page = .general, .card = "Theme by appearance", .title = "Dark theme", .note = "The name of a theme, for example Tokyo Night.", .key = "theme-dark", .kind = .text, .default = "", .needs = "theme-follow-system" },
    // Tabs and sidebar
    .{ .page = .tabs, .card = "Sidebar", .title = "Vertical tabs", .note = "On: tabs in the sidebar. Off: a row of tabs across the top.", .key = "vertical-tabs", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Show sidebar", .note = "Same as View, Toggle Sidebar.", .key = "sidebar-visible", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Width", .key = "sidebar-width", .kind = .{ .slider = .{ .min = 160, .max = 360, .step = 10, .unit = " pt" } }, .default = "220", .needs = "sidebar-visible" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Icons only", .note = "Collapse the sidebar to a narrow bar.", .key = "sidebar-collapsed", .kind = .toggle, .default = "false", .needs = "sidebar-visible" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Colours", .note = "From the terminal theme, or the system look.", .key = "sidebar-theme", .kind = .{ .popup = .{ .values = &.{ "terminal", "system" }, .labels = &.{ "Terminal theme", "System" }, .seg = true } }, .default = "terminal" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Project headings", .note = "A heading above each run of tabs that share a git repository.", .key = "sidebar-projects", .kind = .toggle, .default = "false", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Compact rows by project", .note = "One line per tab: the folder in grey, headings from each git repository. Off: two-line agent rows.", .key = "sidebar-compact", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "State dot and bar", .note = "One dot shows an agent's state; a bar at the left edge marks one that needs you. Off: the pill and the outline.", .key = "sidebar-state-bar", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Single selection pill", .note = "Rows have no background; only the selected row has a pill.", .key = "sidebar-light-pill", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Brand tiles", .note = "I1: brand tiles for agents and programs.", .key = "brand-tiles", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Calm two-line rows", .note = "R1: two-line sidebar rows with a brand tile, one muted line and a state dot.", .key = "calm-rows", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Window", .title = "Calm window", .note = "V: master for R1, S1, T1, G1, B1, P1 and I1 when they are not set themselves (Calm window).", .key = "calm-window", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Inset terminal card", .note = "S1: tone shift and an inset terminal card instead of the thick strip between sidebar and terminal.", .key = "calm-card", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Centred title row", .note = "T1: centred tab title with three controls in the title row.", .key = "calm-title", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Window", .title = "One-line agent bar", .note = "G1: agent bar of one line with model, plan usage and context.", .key = "calm-agent-bar", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Labelled status bar", .note = "B1: slim status bar with labelled counts and resources. The sidebar footer pill and its history card are replaced by the status bar label.", .key = "calm-status-bar", .kind = .toggle, .default = "true", .needs = "status-bar" },
    .{ .page = .tabs, .card = "Window", .title = "History as a dropdown", .note = "P1: History as a dropdown anchored under its button.", .key = "calm-history", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Styled rename field", .note = "N1: styled inline rename field in the row.", .key = "inline-rename", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Styled context menus", .note = "N3: styled context menus with icons and shortcuts.", .key = "styled-menus", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Themed controls", .note = "N4: themed pill buttons, switches and fields in Settings and Themes.", .key = "themed-controls", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Overlay scrollbars", .note = "N5: overlay scroller style everywhere.", .key = "overlay-scrollers", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Compact usage cards", .note = "A smaller System usage popover and agent usage card, in a smaller font.", .key = "compact-usage", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Redrawn brand tiles", .note = "The real Claude and Kiro marks, a cleaner prompt glyph and crisp program marks.", .key = "tile-marks", .kind = .toggle, .default = "true", .needs = "brand-tiles" },
    .{ .page = .tabs, .card = "Window", .title = "No bar beside the sidebar", .note = "Hides the line between the sidebar and the terminal. Dragging its place still resizes.", .key = "quiet-divider", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Window", .title = "Midnight Ink default theme", .note = "K2: the built-in default theme uses Midnight Ink.", .key = "ink-default", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Status bar", .note = "A bar across the bottom: agents working and agents that need you. Replaces the count chip in the title row.", .key = "status-bar", .kind = .toggle, .default = "false" },
    .{ .page = .tabs, .card = "Split panes", .title = "Idle and done dots in pane captions", .note = "An idle agent gets a grey dot, a green one after a finished turn. Working and waiting always show.", .key = "pane-caption-state", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Sub-agent dots", .note = "One small dot per sub-agent after the agent's name, by state. Hover the row to read the names.", .key = "sidebar-subagent-dots", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Window", .title = "Ports in the status bar", .note = "The listening ports of the active tab, in the status bar and the row tooltip. Click a port to open it.", .key = "status-ports", .kind = .toggle, .default = "true", .needs = "status-bar" },
    .{ .page = .tabs, .card = "Window", .title = "Branch in the status bar", .note = "The git branch with commits ahead and behind.", .key = "status-branch", .kind = .toggle, .default = "false", .needs = "status-bar" },
    .{ .page = .tabs, .card = "Window", .title = "Usage in the status bar", .note = "The active agent's usage in percent.", .key = "status-usage", .kind = .toggle, .default = "false", .needs = "status-bar" },
    .{ .page = .tabs, .card = "Window", .title = "Battery in the status bar", .note = "", .key = "status-battery", .kind = .toggle, .default = "false", .needs = "status-bar" },
    .{ .page = .tabs, .card = "Window", .title = "Clock in the status bar", .note = "", .key = "status-time", .kind = .toggle, .default = "false", .needs = "status-bar" },
    .{ .page = .tabs, .card = "Split panes", .title = "Dim unfocused panes", .note = "How much of its strength an unfocused pane keeps. 100 turns it off.", .key = "pane-dim", .kind = .{ .slider = .{ .min = 30, .max = 100, .step = 5, .unit = " %" } }, .default = "70" },
    .{ .page = .tabs, .card = "Split panes", .title = "Focus outline", .note = "A thin outline marks the focused pane of a split and fades to the next one. Under Reduce Motion it jumps. Off: no outline.", .key = "focus-fade", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Split panes", .title = "Resize mode", .note = "Opt+Cmd+R: the arrow keys move the divider of the focused pane, Esc leaves. The status bar shows the mode.", .key = "resize-mode", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "New tabs", .title = "Follow the agent's task title", .note = "A tab takes the title its agent reports, until you rename it. Shows a pencil once you did.", .key = "tab-follow-title", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Rows", .title = "Git branch on terminal tabs", .note = "Branch and a dot for uncommitted changes. Read every 5 seconds at most.", .key = "tab-git", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Rows", .title = "Pull request number", .note = "Read with gh once a minute. Needs gh signed in.", .key = "tab-git-pr", .kind = .toggle, .default = "false", .needs = "tab-git" },
    .{ .page = .tabs, .card = "Split panes", .title = "Pane captions", .note = "A line above each pane: folder, agent or command.", .key = "pane-captions", .kind = .{ .popup = .{ .values = &.{ "off", "splits", "always" }, .labels = &.{ "Off", "Splits only", "Always" }, .seg = true } }, .default = "splits" },
    .{ .page = .tabs, .card = "New tabs", .title = "Position", .key = "new-tab-position", .kind = .{ .popup = .{ .values = &.{ "end", "after-current" }, .labels = &.{ "At the end", "After current" }, .seg = true } }, .default = "after-current" },
    .{ .page = .tabs, .card = "New tabs", .title = "Starts in", .key = "new-tab-cwd", .kind = .{ .popup = .{ .values = &.{ "inherit", "home" }, .labels = &.{ "Same folder", "Home" }, .seg = true } }, .default = "inherit" },
    .{ .page = .tabs, .card = "New tabs", .title = "Tab name", .note = "What a tab shows until you rename it.", .key = "tab-title", .kind = .{ .popup = .{ .values = &.{ "terminal", "cwd", "command" }, .labels = &.{ "Terminal title", "Folder", "Command" }, .seg = true } }, .default = "terminal" },
    .{ .page = .tabs, .card = "New tabs", .title = "Number tabs 1 to 9", .note = "Shows the number instead of the terminal symbol.", .key = "tab-numbering", .kind = .toggle, .default = "false" },
    .{ .page = .text, .card = "Restart", .title = "Redraw everything", .note = "Open chats and files keep their old font until a restart.", .key = "relaunch", .kind = .{ .action = "Relaunch MeowTerm" }, .default = "" },
    // Notifications
    .{ .page = .notifications, .card = "A command finishes", .title = "Sound", .note = "Only while MeowTerm is not the front app.", .key = "notify-finished-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .default = "none" },
    .{ .page = .notifications, .card = "A command finishes", .title = "Bounce the Dock icon", .key = "notify-finished-bounce", .kind = .toggle, .default = "false" },
    .{ .page = .notifications, .card = "A terminal sends a notification", .title = "Sound", .key = "notify-alert-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .default = "none" },
    .{ .page = .notifications, .card = "A terminal sends a notification", .title = "Bounce the Dock icon", .key = "notify-alert-bounce", .kind = .toggle, .default = "false" },
    .{ .page = .notifications, .card = "An agent needs you", .title = "Sound", .note = "Unset: the same as a terminal notification.", .key = "notify-approval-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .default = "none" },
    .{ .page = .notifications, .card = "An agent needs you", .title = "Bounce the Dock icon", .key = "notify-approval-bounce", .kind = .toggle, .default = "false" },
    .{ .page = .notifications, .card = "In-app cards", .title = "Show a card with Jump", .note = "An agent that needs you or finished, in a tab you are not looking at. Stays 8 seconds (5 when finished).", .key = "toasts", .kind = .toggle, .default = "true" },
    .{ .page = .notifications, .card = "In-app cards", .title = "Mute one tab", .note = "Adds Mute notifications to a tab's menu. A muted tab keeps its state and shows a bell with a slash.", .key = "tab-mute", .kind = .toggle, .default = "true" },
    .{ .page = .notifications, .card = "A command finishes", .title = "Exit chip on the row", .note = "Exit code and time on the row of a tab you are not looking at. Needs shell integration.", .key = "command-chip", .kind = .toggle, .default = "true" },
    .{ .page = .notifications, .card = "A command finishes", .title = "Banner after", .note = "A command that ran at least this long also posts a banner. 0 is never.", .key = "command-banner-secs", .kind = .{ .slider = .{ .min = 0, .max = 300, .step = 10, .unit = " s" } }, .default = "30" },
    .{ .page = .notifications, .card = "Phone webhook", .title = "Send to a URL", .note = "Off by default. Posts the state and the tab title only, never paths, tokens or text. At most one per tab a minute.", .key = "webhook-enabled", .kind = .toggle, .default = "false" },
    .{ .page = .notifications, .card = "Phone webhook", .title = "URL", .note = "An https URL, for example from ntfy.sh. Only the host is written to the log.", .key = "webhook-url", .kind = .text, .default = "", .needs = "webhook-enabled" },
    .{ .page = .notifications, .card = "Phone webhook", .title = "When an agent needs you", .note = "", .key = "webhook-needs", .kind = .toggle, .default = "true", .needs = "webhook-enabled" },
    .{ .page = .notifications, .card = "Phone webhook", .title = "When an agent is done", .note = "", .key = "webhook-done", .kind = .toggle, .default = "true", .needs = "webhook-enabled" },
    .{ .page = .notifications, .card = "Notifications centre", .title = "Keep history", .note = "The bell in the title row lists the last 50 events. Kept in memory only.", .key = "notify-history", .kind = .toggle, .default = "true" },
    // Updates
    // Resources: the live figures are drawn by ui/settings.zig above these cards.
    .{ .page = .resources, .card = "Memory guard", .title = "Memory guard", .note = "Under memory pressure MeowTerm pauses its own background work. Terminals and agents are never blocked.", .key = "memory-guard", .kind = .toggle, .default = "true" },
    .{ .page = .resources, .card = "Memory guard", .title = "Available RAM floor", .note = "The guard acts below this much free RAM. Off: only macOS's pressure counts.", .key = "memory-floor-mb", .kind = .{ .popup = .{ .values = &.{ "0", "512", "1024", "2048", "4096" }, .labels = &.{ "Off", "512 MB", "1 GB", "2 GB", "4 GB" } } }, .default = "1024", .needs = "memory-guard" },
    .{ .page = .updates, .card = "Updates", .title = "Mode", .note = "Automatic prepares an update, then asks to restart. Manual only tells you.", .key = "update-mode", .kind = .{ .popup = .{ .values = &.{ "automatic", "manual", "off" }, .labels = &.{ "Automatic", "Manual", "Off" }, .seg = true } }, .default = "automatic" },
    .{ .page = .updates, .card = "Updates", .title = "Check every", .key = "update-interval", .kind = .{ .popup = .{ .values = &.{ "1", "6", "12", "24" }, .labels = &.{ "Hour", "6 hours", "12 hours", "Day" } } }, .default = "6" },
    .{ .page = .updates, .card = "Updates", .title = "Include pre-releases", .note = "Beta and release-candidate builds. Off offers only finished releases.", .key = "update-prereleases", .kind = .toggle, .default = "false" },
    .{ .page = .updates, .card = "Updates", .title = "Check now", .note = "Asks GitHub for the newest release.", .key = "update-check", .kind = .{ .action = "Check Now" }, .default = "" },
    .{ .page = .general, .card = "Popups", .title = "Popup style", .note = "Menus, cards, popovers, toasts, tooltips and the rename field. Flat: 1 px edge, small corners. Classic: the earlier rounded look.", .key = "popup-style", .kind = .{ .popup = .{ .values = &.{ "flat", "classic" }, .labels = &.{ "Flat", "Classic" }, .seg = true } }, .default = "flat" },
    .{ .page = .general, .advanced = true, .card = "Log", .title = "Verbose logging", .note = "Adds debug lines to the log. Info, warnings and errors are always written.", .key = "verbose-logging", .kind = .toggle, .default = "false" },
    .{ .page = .general, .advanced = true, .card = "Log", .title = "Log folder", .note = "~/Library/Logs/MeowTerm/meowterm.log. It rotates at 2 MB and keeps three files.", .key = "open-log-folder", .kind = .{ .action = "Open log folder" }, .default = "" },
    // Agents: one card per agent (toggle first, then its own defaults), then what is shared.
    .{ .page = .agents, .card = "Claude", .title = "Use Claude", .note = "Off hides Claude's launch button, its History filter and its usage ring.", .key = "agent-enabled-claude", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Claude", .title = "Status", .key = "info-claude", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Claude", .title = "Account", .note = "Sign in runs claude auth login in a new tab.", .key = "account-claude", .kind = .{ .action = "Manage\u{2026}" }, .default = "", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Permission mode", .note = "Passed as --permission-mode. Last used keeps the mode you picked before.", .key = "agent-claude-mode", .kind = .{ .popup = .{ .values = &.{ "last", "manual", "acceptEdits", "plan", "auto" }, .labels = &.{ "Last used", "Manual", "Edit automatically", "Plan", "Auto" } } }, .default = "auto", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Model", .note = "An alias (opus, sonnet) or a full name. Empty leaves the CLI default.", .key = "agent-claude-model", .kind = .text, .default = "opus", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Effort", .note = "Passed as --effort.", .key = "agent-claude-effort", .kind = .{ .popup = .{ .values = &.{ "", "low", "medium", "high", "xhigh", "max" }, .labels = &.{ "CLI default", "Low", "Medium", "High", "Extra high", "Max" } } }, .default = "high", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Extra flags", .note = "For example --chrome. No ; & | < > ` $ \\ ( ).", .key = "agent-claude-args", .kind = .text, .default = "", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Tab icon", .note = "An emoji in place of Claude's logo on its tabs. Empty: the logo.", .key = "agent-icon-claude", .kind = .text, .default = "", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Usage ring", .note = "Session and weekly limits, asked of Claude every 3 minutes.", .key = "agent-usage-claude", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Add Claude login", .note = "Folders of other Claude logins, separated by a colon, such as ~/.claude-friend. Each gets its own usage and History label. Read only.", .key = "claude-logins", .kind = .text, .default = "", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Find logins in ~/.zshrc", .note = "Reads shell functions and aliases that set CLAUDE_CONFIG_DIR, as text. Nothing else on the disk is searched.", .key = "claude-logins-shell", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Use claude-multi", .note = "Finds borrowed logins with claude-multi list --json when the tool is installed, and starts them with claude-multi NAME. Off: only the shell-file scan above.", .key = "claude-multi", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "claude-multi card", .note = "A quiet card with the install offer, shown only while claude-multi is not installed.", .key = "claude-multi-card", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "New Claude tab as...", .note = "A submenu on the New Tab menu that starts a tab on one borrowed login.", .key = "new-claude-as", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Account name chip", .note = "A small chip with the login name on sidebar rows, the agent bar and History for logins other than the main one.", .key = "account-chip", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Borrowed badge", .note = "A badge with the rules of a borrowed login, next to its name chip.", .key = "borrowed-badge", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "One ring per account", .note = "Off: the usage notch shows your own Claude, and the other logins appear in its hover card. On: one ring each.", .key = "account-rings-all", .kind = .toggle, .default = "false", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Show logins everywhere", .note = "The login name beside the usage in the status bar, and on palette and inbox rows. Also lists your extra logins here when claude-multi is off or missing. Only shows things.", .key = "account-everywhere", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Move session to account...", .note = "On the tab, row and agent bar menus. After you confirm, it ends that tab's Claude when idle and resumes the same session under another login. Acts, but only after a confirm card and only while the agent is idle.", .key = "account-move", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Switch account", .note = "On the same menus for a tab that is signed out or has no session yet: opens a new tab on the chosen login. Acts, but only after you pick a login.", .key = "account-switch", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Entry: sidebar rows", .note = "Continue and Switch entries in the menu of a sidebar row.", .key = "acct-entry-sidebar", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Entry: tab strip", .note = "The same entries in the tab strip menu.", .key = "acct-entry-tabstrip", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Entry: agent bar chip", .note = "The same entries in the menu of the login chip on the agent bar.", .key = "acct-entry-agentbar", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .card = "claude-multi", .title = "Entry: History", .note = "Open this chat with another account: a hover button on a History row and an action in the detail pane.", .key = "acct-entry-history", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .plugins, .advanced = true, .card = "Plugins page", .title = "Settings sheet", .note = "Per-plugin settings open in a sheet. Off: they sit inside the detail pane.", .key = "plugin-sheet", .kind = .toggle, .default = "true" },
    .{ .page = .plugins, .advanced = true, .card = "Plugins page", .title = "Three groups", .note = "Built in, Available and Installed headings in the list. Off: one flat list.", .key = "plugin-groups", .kind = .toggle, .default = "true" },
    .{ .page = .plugins, .advanced = true, .card = "Plugins page", .title = "Not-in-this-build card", .note = "A chip and next steps when this build has no copy of a plugin. Off: the earlier card with only Hide.", .key = "plugin-missing-chip", .kind = .toggle, .default = "true" },
    .{ .page = .phone, .card = "Phone remote", .title = "Set up phone remote", .note = "Install and connect Tailscale, then pair a phone. Opens the Phone card.", .key = "remote-setup", .kind = .{ .action = "Open setup" }, .default = "" },
    .{ .page = .phone, .card = "Phone remote", .title = "Enable phone remote", .note = "Starts the local server. Off: no port is open (the Phone button stays in the title row).", .key = "remote-enabled", .kind = .toggle, .default = "false" },
    .{ .page = .phone, .card = "Phone remote", .title = "Status", .key = "remote-status", .kind = .info, .default = "" },
    .{ .page = .phone, .card = "Phone remote", .title = "Pairing code", .note = "A one-time code with a QR picture, valid for 2 minutes and for one phone.", .key = "remote-show-code", .kind = .{ .action = "Show pairing code" }, .default = "", .needs = "remote-enabled" },
    .{ .page = .phone, .card = "Phone remote", .title = "Kill switch", .note = "Revokes every phone at once and stops the server. The switch above turns off.", .key = "remote-kill", .kind = .{ .action = "Revoke all and stop" }, .default = "", .needs = "remote-enabled" },
    .{ .page = .phone, .card = "Phone remote", .title = "Title-row chip", .note = "The Phone button beside the account chips, shown even while the remote is off. It opens the setup card.", .key = "remote-chip", .kind = .toggle, .default = "true" },
    .{ .page = .phone, .advanced = true, .card = "Phone safety", .title = "Read-only for new phones", .note = "Off: a newly paired phone has full control. On: it can look but not type until you turn Input on for it.", .key = "remote-readonly-default", .kind = .toggle, .default = "false", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone safety", .title = "Ask on this Mac before a ! command", .note = "Off: a ! line from a paired phone is typed at once. On: it is typed only after you press Allow here, and a shell tab takes lines only from the command sheet.", .key = "remote-mac-approval", .kind = .toggle, .default = "false", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone safety", .title = "Idle expiry", .note = "A phone that has not been seen for this long must pair again.", .key = "remote-idle-hours", .kind = .{ .slider = .{ .min = 1, .max = 72, .step = 1, .unit = " h" } }, .default = "24", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone safety", .title = "Absolute expiry", .note = "A pairing ends after this many days, however often the phone is used.", .key = "remote-max-days", .kind = .{ .slider = .{ .min = 1, .max = 90, .step = 1, .unit = " d" } }, .default = "30", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone surfaces", .title = "! command chips", .note = "Commands the agent suggests (lines starting with !) appear as chips on the phone.", .key = "remote-bang-chips", .kind = .toggle, .default = "true", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone surfaces", .title = "Local sites (Ports)", .note = "Open web servers started by your tabs, through /p/PORT/. Only those ports, only on 127.0.0.1.", .key = "remote-proxy", .kind = .toggle, .default = "true", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone surfaces", .title = "Artifacts", .note = "A read-only list of the artifacts MeowTerm indexed earlier, shown in a sandbox.", .key = "remote-artifacts", .kind = .toggle, .default = "true", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone remote", .title = "Port", .note = "Empty: 7681 in MeowTerm, 7691 in MeowTerm Dev. Changing it restarts the server.", .key = "remote-port", .kind = .text, .default = "", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone remote", .title = "Run Tailscale from MeowTerm", .note = "On: the card reads Tailscale's status by itself, and runs up or serve only when you press a button. Off: MeowTerm only looks for the app and shows a command to copy.", .key = "remote-tailscale-run", .kind = .toggle, .default = "true" },
    .{ .page = .phone, .advanced = true, .card = "Phone remote", .title = "Tailscale host name", .note = "Only if Tailscale does not tell MeowTerm: name.tailnet.ts.net, used for the pairing link.", .key = "remote-host", .kind = .text, .default = "", .needs = "remote-enabled" },
    .{ .page = .phone, .advanced = true, .card = "Phone remote", .title = "Audit log", .note = "Every login, key, typed ! command and decision, with the device and time. Never tokens or typed prompts.", .key = "remote-open-audit", .kind = .{ .action = "Open log folder" }, .default = "", .needs = "remote-enabled" },
    .{ .page = .agents, .card = "Claude", .title = "Plugins tab", .note = "claude-multi lives in Settings > Plugins. Off: its card comes back here, under Claude.", .key = "plugins-tab", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Codex", .title = "Use Codex", .note = "Off by default. On adds Codex's launch button, History filter and ring.", .key = "agent-enabled-codex", .kind = .toggle, .default = "false" },
    .{ .page = .agents, .card = "Codex", .title = "Status", .key = "info-codex", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Codex", .title = "Account", .note = "Sign in runs codex login in a new tab.", .key = "account-codex", .kind = .{ .action = "Manage\u{2026}" }, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Approval policy", .note = "Passed as --ask-for-approval. Empty leaves the CLI default.", .key = "agent-codex-approval", .kind = .{ .popup = .{ .values = &.{ "", "untrusted", "on-request", "never" }, .labels = &.{ "CLI default", "Ask for most", "Ask when needed", "Never ask" } } }, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Sandbox", .note = "Passed as --sandbox. Empty leaves the CLI default.", .key = "agent-codex-sandbox", .kind = .{ .popup = .{ .values = &.{ "", "read-only", "workspace-write", "danger-full-access" }, .labels = &.{ "CLI default", "Read only", "Workspace write", "Full access" } } }, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Model", .note = "For example gpt-5-codex. Empty leaves the CLI default.", .key = "agent-codex-model", .kind = .text, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Reasoning effort", .note = "Passed as -c model_reasoning_effort.", .key = "agent-codex-effort", .kind = .{ .popup = .{ .values = &.{ "", "minimal", "low", "medium", "high", "xhigh" }, .labels = &.{ "CLI default", "Minimal", "Low", "Medium", "High", "Extra high" } } }, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Keep terminal scrollback", .note = "Passed as --no-alt-screen: Codex draws in the normal screen, so you can scroll back.", .key = "agent-codex-no-alt-screen", .kind = .toggle, .default = "false", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Extra flags", .note = "For example --search. No ; & | < > ` $ \\ ( ).", .key = "agent-codex-args", .kind = .text, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Tab icon", .note = "An emoji in place of Codex's logo on its tabs. Empty: the logo.", .key = "agent-icon-codex", .kind = .text, .default = "", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Codex", .title = "Usage ring", .note = "5-hour and weekly limits, asked of Codex every 5 minutes.", .key = "agent-usage-codex", .kind = .toggle, .default = "true", .needs = "agent-enabled-codex" },
    .{ .page = .agents, .card = "Kiro", .title = "Use Kiro", .note = "Off hides Kiro's launch button, its History filter and its usage ring.", .key = "agent-enabled-kiro", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Kiro", .title = "Status", .key = "info-kiro", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Kiro", .title = "Account", .note = "Sign in runs kiro-cli login in a new tab.", .key = "account-kiro", .kind = .{ .action = "Manage\u{2026}" }, .default = "", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Mode", .key = "agent-kiro-mode", .kind = .{ .popup = .{ .values = &.{ "default", "spec" }, .labels = &.{ "Default", "Spec" }, .seg = true } }, .default = "default", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Model", .note = "For example claude-opus-5.5. Empty leaves the CLI default.", .key = "agent-kiro-model", .kind = .text, .default = "", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Effort", .note = "Passed as --effort.", .key = "agent-kiro-effort", .kind = .{ .popup = .{ .values = &.{ "", "low", "medium", "high", "xhigh", "max" }, .labels = &.{ "CLI default", "Low", "Medium", "High", "Extra high", "Max" } } }, .default = "", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Agent profile", .note = "Passed as --agent. Empty leaves the CLI default.", .key = "agent-kiro-agent", .kind = .text, .default = "", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Trust all tools", .note = "Passed as --trust-all-tools: no confirmation before a tool runs.", .key = "agent-kiro-trust-all", .kind = .toggle, .default = "false", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Trust the workspace", .note = "Passed as --trust-workspace: skips the trust prompt for this launch.", .key = "agent-kiro-trust-workspace", .kind = .toggle, .default = "false", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Extra flags", .note = "For example --tui. No ; & | < > ` $ \\ ( ).", .key = "agent-kiro-args", .kind = .text, .default = "", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Checkpoint at 85 percent", .note = "When Kiro's context passes 85 percent and it is idle, type the prompt file once.", .key = "agent-kiro-checkpoint", .kind = .toggle, .default = "false", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Checkpoint prompt file", .note = "A text file with the prompt.", .key = "agent-kiro-checkpoint-prompt", .kind = .text, .default = "", .needs = "agent-kiro-checkpoint" },
    .{ .page = .agents, .card = "Kiro", .title = "Tab icon", .note = "An emoji in place of Kiro's logo on its tabs. Empty: the logo.", .key = "agent-icon-kiro", .kind = .text, .default = "", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Kiro", .title = "Read usage automatically", .note = "Reads kiro-cli /usage every 15 minutes. It can spend credits. Off: only when you hover the ring.", .key = "agent-usage-kiro", .kind = .toggle, .default = "false", .needs = "agent-enabled-kiro" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Start agents with", .note = "Buttons or one menu under a terminal that runs no agent.", .key = "agent-launch", .kind = .{ .popup = .{ .values = &.{ "buttons", "menu" }, .labels = &.{ "Buttons", "Menu" }, .seg = true } }, .default = "buttons" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Show the bar", .note = "Mode, model, effort and the rest, under an agent's terminal.", .key = "agent-bar", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Usage rings", .note = "A dark pill at the bar's right end with one ring per agent.", .key = "agent-bar-meters", .kind = .toggle, .default = "true", .needs = "agent-bar" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Usage inside the agent bar", .note = "The agent's usage ring, plan and percent sit next to the model chip, and the notch leaves the bar.", .key = "agent-bar-merged", .kind = .toggle, .default = "true", .needs = "agent-bar" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Detail in the sidebar", .note = "Agent, model, state and sub-agents under a tab's name.", .key = "agent-sidebar-detail", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Compact agent rows", .note = "One line per agent tab: name, mark and state.", .key = "agent-row-compact", .kind = .toggle, .default = "false", .needs = "agent-sidebar-detail" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Dim idle agents", .note = "Fades an agent's row after it has been idle this long. Nothing is closed.", .key = "agent-idle-dim", .kind = .{ .popup = .{ .values = &.{ "off", "1h", "2h", "4h", "8h" }, .labels = &.{ "Off", "After 1 hour", "After 2 hours", "After 4 hours", "After 8 hours" } } }, .default = "off" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Stay awake", .note = "Keeps the Mac from sleeping. Pauses under 20 percent battery.", .key = "agent-stay-awake", .kind = .{ .popup = .{ .values = &.{ "off", "agents", "always", "1h", "4h" }, .labels = &.{ "Off", "While agents work", "Always", "For 1 hour", "For 4 hours" } } }, .default = "off" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "After a restart", .note = "Resume starts a billed CLI for each agent tab.", .key = "agent-restore", .kind = .{ .popup = .{ .values = &.{ "resume", "ask", "off" }, .labels = &.{ "Resume at once", "Type the resume command, wait for Return", "Do nothing" } } }, .default = "resume" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "History shows", .key = "history-scope", .kind = .{ .popup = .{ .values = &.{ "folder", "all" }, .labels = &.{ "This folder", "All folders" }, .seg = true } }, .default = "folder" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Search inside chats", .note = "Finds words said in a chat. Reads the newest 300 chats.", .key = "history-search-content", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "History sort", .key = "history-sort", .kind = .{ .popup = .{ .values = &.{ "updated", "created", "title", "starred" }, .labels = &.{ "Last updated", "Created", "Title", "Starred first" } } }, .default = "updated" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Claude skill", .note = "Lets Claude open tabs and read the tab list with meow. Shows what it writes and asks first. Off until you install it.", .key = "skill-claude", .kind = .{ .action = "Set up\u{2026}" }, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Claude skill status", .key = "info-skill-claude", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Kiro skill", .note = "A steering file that teaches Kiro the meow commands. Shows what it writes and asks first.", .key = "skill-kiro", .kind = .{ .action = "Set up\u{2026}" }, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Kiro skill status", .key = "info-skill-kiro", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Claude detection", .note = "How MeowTerm sees Claude's sessions and when the last one changed.", .key = "health-claude", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Kiro detection", .key = "health-kiro", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Codex detection", .key = "health-codex", .kind = .info, .default = "" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Sounds and alerts", .note = "Sounds and Dock bounce for a finished or waiting agent.", .key = "open-notifications", .kind = .{ .action = "Open Notifications" }, .default = "" },
    // Agents, Advanced
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H1: two-line rows with both times", .note = "Created and updated time on every History row.", .key = "history-two-line", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H2: wide History with a detail pane", .note = "680 pt popover with a detail pane (clamps to the window).", .key = "history-wide", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H3: Updated / Created toggle", .note = "Updated / Created sort toggle inside the folder groups.", .key = "history-group-sort", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H4: agent counts and login chips", .note = "Counts on the agent chips and a row of login chips.", .key = "history-chip-counts", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H5: time tooltip", .note = "Hover a row's time for both dates, absolute and relative.", .key = "history-time-tip", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H6: per-agent empty and loading detail", .note = "Skeleton rows and a line per agent in empty, loading and no-match states.", .key = "history-state-detail", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History popover", .title = "H7: hover action buttons", .note = "Resume, copy id, open folder and hide on the hovered row.", .key = "history-hover-actions", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History options", .title = "Search folder and id too", .key = "history-search-extra", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .advanced = true, .card = "History options", .title = "Rename inside Claude too", .note = "Types /rename into an open, idle Claude prompt. Off: names stay in MeowTerm only.", .key = "history-rename-in-cli", .kind = .toggle, .default = "false" },
};

pub fn itemsOf(page: Page, out: []Item) []Item {
    var n: usize = 0;
    for (items) |it| if (it.page == page and n < out.len) {
        out[n] = it;
        n += 1;
    };
    return out[0..n];
}

fn boolStr(v: bool) []const u8 {
    return if (v) "true" else "false";
}

fn soundStr(v: ?[]const u8) []const u8 {
    return v orelse "none";
}

/// The current value of `key` as the file writes it. Slider values are whole numbers.
pub fn valueOf(cfg: *const config.Config, key: []const u8, buf: []u8) []const u8 {
    const eql = std.mem.eql;
    if (eql(u8, key, "sidebar-theme")) return @tagName(cfg.sidebar_theme);
    if (eql(u8, key, "vertical-tabs")) return boolStr(cfg.vertical_tabs);
    if (eql(u8, key, "auto-save")) return boolStr(cfg.auto_save);
    if (eql(u8, key, "sidebar-visible")) return boolStr(cfg.sidebar_visible);
    if (eql(u8, key, "sidebar-width")) return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(cfg.sidebar_width))}) catch "220";
    if (eql(u8, key, "sidebar-collapsed")) return boolStr(cfg.sidebar_collapsed);
    if (eql(u8, key, "tab-title")) return @tagName(cfg.tab_title);
    if (eql(u8, key, "new-tab-position")) return if (cfg.new_tab_position == .end) "end" else "after-current";
    if (eql(u8, key, "new-tab-cwd")) return @tagName(cfg.new_tab_cwd);
    if (eql(u8, key, "tab-numbering")) return boolStr(cfg.tab_numbering);
    if (eql(u8, key, "close-confirm")) return @tagName(cfg.close_confirm);
    if (eql(u8, key, "restore-session")) return boolStr(cfg.restore_session);
    if (eql(u8, key, "window-binding")) return @tagName(cfg.window_binding);
    if (eql(u8, key, "welcome-at-launch")) return boolStr(cfg.welcome_at_launch);
    if (eql(u8, key, "panel-visible")) return boolStr(cfg.panel_visible);
    if (eql(u8, key, "panel-height")) return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(cfg.panel_height))}) catch "0";
    if (eql(u8, key, "sidebar-projects")) return boolStr(cfg.sidebar_projects);
    if (eql(u8, key, "sidebar-light-pill")) return boolStr(cfg.sidebar_light_pill);
    if (eql(u8, key, "sidebar-compact")) return boolStr(cfg.sidebar_compact);
    if (eql(u8, key, "sidebar-state-bar")) return boolStr(cfg.sidebar_state_bar);
    if (eql(u8, key, "status-bar")) return boolStr(cfg.status_bar);
    if (eql(u8, key, "calm-window")) return boolStr(cfg.calm_window);
    if (eql(u8, key, "calm-rows")) return boolStr(cfg.calm_rows);
    if (eql(u8, key, "calm-card")) return boolStr(cfg.calm_card);
    if (eql(u8, key, "calm-title")) return boolStr(cfg.calm_title);
    if (eql(u8, key, "calm-agent-bar")) return boolStr(cfg.calm_agent_bar);
    if (eql(u8, key, "calm-status-bar")) return boolStr(cfg.calm_status_bar);
    if (eql(u8, key, "calm-history")) return boolStr(cfg.calm_history);
    if (eql(u8, key, "brand-tiles")) return boolStr(cfg.brand_tiles);
    if (eql(u8, key, "inline-rename")) return boolStr(cfg.inline_rename);
    if (eql(u8, key, "styled-menus")) return boolStr(cfg.styled_menus);
    if (eql(u8, key, "themed-controls")) return boolStr(cfg.themed_controls);
    if (eql(u8, key, "overlay-scrollers")) return boolStr(cfg.overlay_scrollers);
    if (eql(u8, key, "compact-usage")) return boolStr(cfg.compact_usage);
    if (eql(u8, key, "tile-marks")) return boolStr(cfg.tile_marks);
    if (eql(u8, key, "quiet-divider")) return boolStr(cfg.quiet_divider);
    if (eql(u8, key, "ink-default")) return boolStr(cfg.ink_default);
    if (eql(u8, key, "pane-caption-state")) return boolStr(cfg.pane_caption_state);
    if (eql(u8, key, "agent-bar-merged")) return boolStr(cfg.agent_bar_merged);
    if (eql(u8, key, "palette-state")) return boolStr(cfg.palette_state);
    if (eql(u8, key, "status-ports")) return boolStr(cfg.status_ports);
    if (eql(u8, key, "sidebar-subagent-dots")) return boolStr(cfg.subagent_dots);
    if (eql(u8, key, "quick-terminal")) return boolStr(cfg.quick_terminal);
    if (eql(u8, key, "welcome-checklist")) return boolStr(cfg.welcome_checklist);
    if (eql(u8, key, "palette-scopes")) return boolStr(cfg.palette_scopes);
    if (eql(u8, key, "toasts")) return boolStr(cfg.toasts);
    if (eql(u8, key, "tab-mute")) return boolStr(cfg.tab_mute);
    if (eql(u8, key, "theme-follow-system")) return boolStr(cfg.theme_follow);
    if (eql(u8, key, "focus-fade")) return boolStr(cfg.focus_fade);
    if (eql(u8, key, "resize-mode")) return boolStr(cfg.resize_mode);
    if (eql(u8, key, "prompt-jump")) return boolStr(cfg.prompt_jump);
    if (eql(u8, key, "webhook-enabled")) return boolStr(cfg.webhook_enabled);
    if (eql(u8, key, "webhook-needs")) return boolStr(cfg.webhook_needs);
    if (eql(u8, key, "webhook-done")) return boolStr(cfg.webhook_done);
    if (eql(u8, key, "tab-follow-title")) return boolStr(cfg.tab_follow_title);
    if (eql(u8, key, "status-branch")) return boolStr(cfg.status_branch);
    if (eql(u8, key, "status-usage")) return boolStr(cfg.status_usage);
    if (eql(u8, key, "status-battery")) return boolStr(cfg.status_battery);
    if (eql(u8, key, "status-time")) return boolStr(cfg.status_time);
    if (eql(u8, key, "command-chip")) return boolStr(cfg.command_chip);
    if (eql(u8, key, "pane-dim")) return std.fmt.bufPrint(buf, "{d}", .{cfg.pane_dim}) catch "70";
    if (eql(u8, key, "command-banner-secs")) return std.fmt.bufPrint(buf, "{d}", .{cfg.command_banner_secs}) catch "30";
    if (eql(u8, key, "theme-light")) return cfg.theme_light;
    if (eql(u8, key, "theme-dark")) return cfg.theme_dark;
    if (eql(u8, key, "webhook-url")) return cfg.webhook_url;
    if (eql(u8, key, "tab-git")) return boolStr(cfg.tab_git);
    if (eql(u8, key, "pane-captions")) return @tagName(cfg.pane_captions);
    if (eql(u8, key, "tab-git-pr")) return boolStr(cfg.tab_git_pr);
    if (eql(u8, key, "quit-confirm")) return boolStr(cfg.quit_confirm);
    if (eql(u8, key, "memory-guard")) return boolStr(cfg.memory_guard);
    if (eql(u8, key, "memory-floor-mb")) return std.fmt.bufPrint(buf, "{d}", .{cfg.memory_floor_mb}) catch "1024";
    if (eql(u8, key, "update-mode")) return cfg.update_mode;
    if (eql(u8, key, "update-interval")) return std.fmt.bufPrint(buf, "{d}", .{cfg.update_interval_h}) catch "6";
    if (eql(u8, key, "update-prereleases")) return boolStr(cfg.update_prereleases);
    if (eql(u8, key, "verbose-logging")) return boolStr(cfg.verbose_logging);
    if (eql(u8, key, "notify-history")) return boolStr(cfg.notify_history);
    if (eql(u8, key, "notify-finished-sound")) return soundStr(cfg.notify_finished_sound);
    if (eql(u8, key, "notify-finished-bounce")) return boolStr(cfg.notify_finished_bounce);
    if (eql(u8, key, "notify-alert-sound")) return soundStr(cfg.notify_alert_sound);
    if (eql(u8, key, "notify-alert-bounce")) return boolStr(cfg.notify_alert_bounce);
    if (eql(u8, key, "notify-approval-sound")) return soundStr(if (cfg.notify_approval_sound_set) cfg.notify_approval_sound else cfg.notify_alert_sound);
    if (eql(u8, key, "notify-approval-bounce")) return boolStr(cfg.notify_approval_bounce orelse cfg.notify_alert_bounce);
    if (eql(u8, key, "font-family")) return cfg.font_family orelse "";
    if (eql(u8, key, "default-folder")) return cfg.default_folder orelse "";
    if (eql(u8, key, "agent-launch")) return @tagName(cfg.agent_launch);
    if (eql(u8, key, "agent-enabled-claude")) return boolStr(cfg.agent_enabled_claude);
    if (eql(u8, key, "agent-enabled-kiro")) return boolStr(cfg.agent_enabled_kiro);
    if (eql(u8, key, "agent-enabled-codex")) return boolStr(cfg.agent_enabled_codex);
    if (eql(u8, key, "agent-usage-claude")) return boolStr(cfg.agent_usage_claude);
    if (eql(u8, key, "agent-usage-codex")) return boolStr(cfg.agent_usage_codex);
    if (eql(u8, key, "agent-usage-kiro")) return boolStr(cfg.agent_usage_kiro);
    if (eql(u8, key, "agent-codex-model")) return cfg.agent_codex_model;
    if (eql(u8, key, "agent-codex-effort")) return cfg.agent_codex_effort;
    if (eql(u8, key, "agent-codex-approval")) return cfg.agent_codex_approval;
    if (eql(u8, key, "agent-codex-sandbox")) return cfg.agent_codex_sandbox;
    if (eql(u8, key, "agent-codex-no-alt-screen")) return boolStr(cfg.agent_codex_no_alt_screen);
    if (eql(u8, key, "agent-codex-args")) return cfg.agent_codex_args;
    if (eql(u8, key, "agent-icon-codex")) return cfg.agent_icon_codex;
    if (eql(u8, key, "agent-claude-mode")) return cfg.agent_claude_mode;
    if (eql(u8, key, "claude-logins")) return cfg.claude_logins;
    if (eql(u8, key, "claude-logins-shell")) return boolStr(cfg.claude_logins_shell);
    if (eql(u8, key, "claude-multi")) return boolStr(cfg.claude_multi);
    if (eql(u8, key, "claude-multi-card")) return boolStr(cfg.claude_multi_card);
    if (eql(u8, key, "new-claude-as")) return boolStr(cfg.new_claude_as);
    if (eql(u8, key, "account-everywhere")) return boolStr(cfg.account_everywhere);
    if (eql(u8, key, "account-move")) return boolStr(cfg.account_move);
    if (eql(u8, key, "account-switch")) return boolStr(cfg.account_switch);
    if (eql(u8, key, "acct-entry-sidebar")) return boolStr(cfg.acct_entry_sidebar);
    if (eql(u8, key, "acct-entry-tabstrip")) return boolStr(cfg.acct_entry_tabstrip);
    if (eql(u8, key, "acct-entry-agentbar")) return boolStr(cfg.acct_entry_agentbar);
    if (eql(u8, key, "acct-entry-history")) return boolStr(cfg.acct_entry_history);
    if (eql(u8, key, "remote-enabled")) return boolStr(cfg.remote_enabled);
    if (eql(u8, key, "remote-port")) return if (cfg.remote_port == 0) "" else (std.fmt.bufPrint(buf, "{d}", .{cfg.remote_port}) catch "");
    if (eql(u8, key, "remote-idle-hours")) return std.fmt.bufPrint(buf, "{d}", .{cfg.remote_idle_hours}) catch "24";
    if (eql(u8, key, "remote-max-days")) return std.fmt.bufPrint(buf, "{d}", .{cfg.remote_max_days}) catch "30";
    if (eql(u8, key, "remote-readonly-default")) return boolStr(cfg.remote_readonly_default);
    if (eql(u8, key, "remote-mac-approval")) return boolStr(cfg.remote_mac_approval);
    if (eql(u8, key, "remote-chip")) return boolStr(cfg.remote_chip);
    if (eql(u8, key, "remote-tailscale-run")) return boolStr(cfg.remote_tailscale_run);
    if (eql(u8, key, "remote-host")) return cfg.remote_host;
    if (eql(u8, key, "remote-proxy")) return boolStr(cfg.remote_proxy);
    if (eql(u8, key, "remote-artifacts")) return boolStr(cfg.remote_artifacts);
    if (eql(u8, key, "remote-bang-chips")) return boolStr(cfg.remote_bang_chips);
    if (eql(u8, key, "plugins-tab")) return boolStr(cfg.plugins_tab);
    if (eql(u8, key, "plugin-sheet")) return boolStr(cfg.plugin_sheet);
    if (eql(u8, key, "plugin-groups")) return boolStr(cfg.plugin_groups);
    if (eql(u8, key, "plugin-missing-chip")) return boolStr(cfg.plugin_missing_chip);
    if (eql(u8, key, "popup-style")) return @tagName(cfg.popup_style);
    if (eql(u8, key, "account-chip")) return boolStr(cfg.account_chip);
    if (eql(u8, key, "borrowed-badge")) return boolStr(cfg.borrowed_badge);
    if (eql(u8, key, "account-rings-all")) return boolStr(cfg.account_rings_all);
    if (eql(u8, key, "welcome-card")) return boolStr(cfg.welcome_card);
    if (eql(u8, key, "welcome-animation")) return boolStr(cfg.welcome_animation);
    if (eql(u8, key, "permissions-health")) return boolStr(cfg.permissions_health);
    if (eql(u8, key, "permissions-guide")) return boolStr(cfg.permissions_guide);
    if (eql(u8, key, "agent-claude-model")) return cfg.agent_claude_model;
    if (eql(u8, key, "agent-claude-effort")) return cfg.agent_claude_effort;
    if (eql(u8, key, "agent-kiro-mode")) return cfg.agent_kiro_mode;
    if (eql(u8, key, "agent-kiro-model")) return cfg.agent_kiro_model;
    if (eql(u8, key, "agent-kiro-effort")) return cfg.agent_kiro_effort;
    if (eql(u8, key, "agent-claude-args")) return cfg.agent_claude_args;
    if (eql(u8, key, "agent-kiro-args")) return cfg.agent_kiro_args;
    if (eql(u8, key, "agent-kiro-agent")) return cfg.agent_kiro_agent;
    if (eql(u8, key, "agent-kiro-trust-all")) return boolStr(cfg.agent_kiro_trust_all);
    if (eql(u8, key, "agent-kiro-trust-workspace")) return boolStr(cfg.agent_kiro_trust_workspace);
    if (eql(u8, key, "agent-icon-claude")) return cfg.agent_icon_claude;
    if (eql(u8, key, "agent-icon-kiro")) return cfg.agent_icon_kiro;
    if (eql(u8, key, "agent-restore")) return if (cfg.agent_restore == .resume_) "resume" else @tagName(cfg.agent_restore);
    if (eql(u8, key, "agent-bar")) return boolStr(cfg.agent_bar);
    if (eql(u8, key, "agent-bar-meters")) return boolStr(cfg.agent_bar_meters);
    if (eql(u8, key, "agent-sidebar-detail")) return boolStr(cfg.agent_sidebar_detail);
    if (eql(u8, key, "agent-row-compact")) return boolStr(cfg.agent_row_compact);
    if (eql(u8, key, "agent-idle-dim")) return cfg.agent_idle_dim;
    if (eql(u8, key, "agent-stay-awake")) return cfg.agent_stay_awake;
    if (eql(u8, key, "agent-kiro-checkpoint")) return boolStr(cfg.agent_kiro_checkpoint);
    if (eql(u8, key, "agent-kiro-checkpoint-prompt")) return cfg.agent_kiro_checkpoint_prompt;
    if (eql(u8, key, "history-scope")) return @tagName(cfg.history_scope);
    if (eql(u8, key, "history-sort")) return @tagName(cfg.history_sort);
    if (eql(u8, key, "history-search-extra")) return boolStr(cfg.history_search_extra);
    if (eql(u8, key, "history-two-line")) return boolStr(cfg.history_two_line);
    if (eql(u8, key, "history-wide")) return boolStr(cfg.history_wide);
    if (eql(u8, key, "history-group-sort")) return boolStr(cfg.history_group_sort);
    if (eql(u8, key, "history-chip-counts")) return boolStr(cfg.history_chip_counts);
    if (eql(u8, key, "history-time-tip")) return boolStr(cfg.history_time_tip);
    if (eql(u8, key, "history-state-detail")) return boolStr(cfg.history_state_detail);
    if (eql(u8, key, "history-hover-actions")) return boolStr(cfg.history_hover_actions);
    if (eql(u8, key, "history-search-content")) return boolStr(cfg.history_search_content);
    if (eql(u8, key, "history-rename-in-cli")) return boolStr(cfg.history_rename_in_cli);
    return "";
}

/// The text a slider writes for a position: snapped to the step and the range, and 0 under `zero_below`.
pub fn sliderValue(k: anytype, pos: f64, buf: []u8) []const u8 {
    var v = std.math.clamp(@round(pos / k.step) * k.step, k.min, k.max);
    if (v < k.zero_below) v = 0;
    return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(v))}) catch "0";
}

/// Whether a row gets the "changed" dot and a Reset button. An action row has no value, and the approval
/// keys read as the alert keys when unset, so they have no clear default of their own.
pub fn hasDefault(it: Item) bool {
    if (it.kind == .action or it.kind == .info) return false;
    return !std.mem.startsWith(u8, it.key, "notify-approval-");
}

/// Whether the current value `cur` (as `valueOf` gives it) differs from the item's default.
pub fn isChanged(it: Item, cur: []const u8) bool {
    return hasDefault(it) and !std.mem.eql(u8, std.mem.trim(u8, cur, " "), it.default);
}

/// Case-insensitive substring search over a row's title, note, card and key; an empty query matches nothing.
pub fn matches(it: Item, query: []const u8) bool {
    const q = std.mem.trim(u8, query, " ");
    if (q.len == 0) return false;
    for ([_][]const u8{ it.title, it.note, it.card, it.key }) |h| {
        if (std.ascii.findIgnoreCase(h, q) != null) return true;
    }
    return false;
}

test "changed marker compares with the default, not for actions or approval keys" {
    const t = Item{ .page = .general, .title = "x", .key = "restore-session", .kind = .toggle, .default = "true" };
    try std.testing.expect(!isChanged(t, "true"));
    try std.testing.expect(isChanged(t, "false"));
    const a = Item{ .page = .text, .title = "x", .key = "relaunch", .kind = .{ .action = "Go" }, .default = "" };
    try std.testing.expect(!isChanged(a, "anything"));
    const ap = Item{ .page = .notifications, .title = "x", .key = "notify-approval-sound", .kind = .toggle, .default = "none" };
    try std.testing.expect(!isChanged(ap, "Glass"));
}

test "settings search matches title, note, card and key, ignoring case" {
    const t = Item{ .page = .agents, .card = "Agent bar and History", .title = "Usage rings", .note = "One ring per agent, with the 5-hour and weekly limits.", .key = "agent-bar-meters", .kind = .toggle, .default = "true" };
    try std.testing.expect(matches(t, "METERS"));
    try std.testing.expect(matches(t, "5-hour"));
    try std.testing.expect(matches(t, "agent bar"));
    try std.testing.expect(matches(t, "bar-meters"));
    try std.testing.expect(!matches(t, "zzz"));
    try std.testing.expect(!matches(t, "  "));
}

/// The updater's state changed: is the Updates page built again? Not while a search covers it (its signature would stay
/// old and every later notification would rebuild the search results); clearing the search builds the page again.
pub fn updatesRebuildWanted(on_updates: bool, search_open: bool, sig_changed: bool) bool {
    return on_updates and !search_open and sig_changed;
}

test "updates page is not rebuilt behind an open search" {
    try std.testing.expect(updatesRebuildWanted(true, false, true));
    try std.testing.expect(!updatesRebuildWanted(true, true, true));
    try std.testing.expect(!updatesRebuildWanted(true, false, false));
    try std.testing.expect(!updatesRebuildWanted(false, false, true));
}

/// Index of `value` among a popup's values, or 0.
pub fn popupIndex(values: []const []const u8, value: []const u8) usize {
    for (values, 0..) |v, i| if (std.mem.eql(u8, v, value)) return i;
    return 0;
}

/// Every key the settings window owns. Restore Defaults removes these and nothing else, so the
/// theme, `resources-dir` and the user's `keybind` lines stay, like the reference design keeps tab looks.
pub fn ownedKeys() []const []const u8 {
    const S = struct {
        const keys = blk: {
            var k: [items.len + 1][]const u8 = undefined;
            for (items, 0..) |it, i| k[i] = it.key;
            k[items.len] = "font-family";
            break :blk k;
        };
    };
    return &S.keys;
}

/// What a per-row Reset writes: null removes the key. An area pick of the Calm window is written as `true` instead, since a
/// removed area key reads as off while `calm-window` is off and the row would not return to its default (R4-13).
pub fn resetValue(key: []const u8) ?[]const u8 {
    for (config.calm_areas) |k| if (std.mem.eql(u8, k, key)) return "true";
    return null;
}

/// The config text with every owned key removed (comments and other lines kept). Caller frees.
pub fn restoreDefaults(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var cur = try gpa.dupe(u8, text);
    errdefer gpa.free(cur);
    for (ownedKeys()) |k| {
        const next = try config.setKey(gpa, cur, k, null);
        gpa.free(cur);
        cur = next;
    }
    // Keys that are older spellings of owned ones.
    for ([_][]const u8{ "notify-sound", "notify-dock-bounce" }) |k| {
        const next = try config.setKey(gpa, cur, k, null);
        gpa.free(cur);
        cur = next;
    }
    return cur;
}

pub const alert_text = .{
    .title = "Restore all settings to their defaults?",
    .body = "Tabs, windows, text and notifications go back to MeowTerm's own. The theme, key bindings, tab icons and tab colours stay. This can't be undone.",
    .button = "Restore Defaults",
};

test "every control has a default the config reads as the same value" {
    const gpa = std.testing.allocator;
    var cfg = try config.parse(gpa, "");
    defer cfg.deinit();
    var buf: [32]u8 = undefined;
    for (items) |it| {
        try std.testing.expectEqualStrings(it.default, valueOf(&cfg, it.key, &buf));
    }
}

test "every value a control can write parses without a diagnostic and reads back" {
    const gpa = std.testing.allocator;
    var buf: [32]u8 = undefined;
    for (items) |it| {
        switch (it.kind) {
            .toggle => for (bool_values) |v| try roundTrip(gpa, it.key, v, &buf),
            .folder => try roundTrip(gpa, it.key, "~/Developer", &buf),
            .text => try roundTrip(gpa, it.key, if (std.mem.eql(u8, it.key, "webhook-url")) "https://example.com/t" else if (std.mem.eql(u8, it.key, "remote-port")) "7700" else "name-1", &buf),
            .action, .info => {},
            .popup => |p| {
                try std.testing.expectEqual(p.values.len, p.labels.len);
                for (p.values) |v| try roundTrip(gpa, it.key, v, &buf);
            },
            .slider => |k| {
                try roundTrip(gpa, it.key, sliderValue(k, k.min, &buf), &buf);
                var b2: [32]u8 = undefined;
                try roundTrip(gpa, it.key, sliderValue(k, k.max, &b2), &buf);
                var b3: [32]u8 = undefined;
                try roundTrip(gpa, it.key, sliderValue(k, (k.min + k.max) / 2, &b3), &buf);
            },
        }
    }
}

fn roundTrip(gpa: std.mem.Allocator, key: []const u8, value: []const u8, buf: []u8) !void {
    const text = try config.setKey(gpa, "", key, value);
    defer gpa.free(text);
    var cfg = try config.parse(gpa, text);
    defer cfg.deinit();
    if (cfg.diags.len != 0) std.debug.print("diagnostic for {s} = {s}: {s}\n", .{ key, value, cfg.diags[0].message });
    try std.testing.expectEqual(@as(usize, 0), cfg.diags.len);
    try std.testing.expectEqualStrings(value, valueOf(&cfg, key, buf));
}

test "slider snaps to the step, clamps, and the panel height is 0 or at least 120" {
    var b: [16]u8 = undefined;
    var width: ?Kind = null;
    for (items) |it| if (std.mem.eql(u8, it.key, "sidebar-width")) {
        width = it.kind;
    };
    const w = width.?.slider;
    try std.testing.expectEqualStrings("220", sliderValue(w, 223, &b));
    try std.testing.expectEqualStrings("160", sliderValue(w, 10, &b));
    try std.testing.expectEqualStrings("360", sliderValue(w, 999, &b));
    var found: ?Kind = null;
    for (items) |it| if (std.mem.eql(u8, it.key, "panel-height")) {
        found = it.kind;
    };
    const p = found.?.slider;
    try std.testing.expectEqualStrings("0", sliderValue(p, 100, &b));
    try std.testing.expectEqualStrings("120", sliderValue(p, 120, &b));
    try std.testing.expectEqualStrings("300", sliderValue(p, 305, &b));
}

test "advanced items come after the plain ones on a page, and every card has a note" {
    var out: [96]Item = undefined;
    for (pages) |pg| {
        var seen_adv = false;
        for (itemsOf(pg, &out)) |it| {
            if (it.advanced) seen_adv = true else try std.testing.expect(!seen_adv);
        }
    }
    for (items) |it| if (it.card.len > 0) try std.testing.expect(cardNote(it.card).len > 0);
}

test "a segmented control has labels for every value and few of them" {
    for (items) |it| switch (it.kind) {
        .popup => |p| if (p.seg) try std.testing.expect(p.values.len >= 2 and p.values.len <= 3),
        else => {},
    };
}

test "snap rounds to the step and clamps" {
    try std.testing.expectEqual(@as(f64, 220), snap(223, 160, 360, 10));
    try std.testing.expectEqual(@as(f64, 160), snap(10, 160, 360, 10));
    try std.testing.expectEqual(@as(f64, 360), snap(999, 160, 360, 10));
}

test "a popup finds its index from the file value" {
    const v = [_][]const u8{ "end", "after-current" };
    try std.testing.expectEqual(@as(usize, 1), popupIndex(&v, "after-current"));
    try std.testing.expectEqual(@as(usize, 0), popupIndex(&v, "bogus"));
}

test "Restore Defaults removes owned keys and keeps the theme, bindings and comments" {
    const gpa = std.testing.allocator;
    const text = "# mine\ntheme = Nord\nsidebar-width = 300\nnotify-sound = Pop\nkeybind = cmd+y=new_tab\ntab-title = cwd\nfont-family = Menlo\ndefault-folder = ~/Developer\n";
    const out = try restoreDefaults(gpa, text);
    defer gpa.free(out);
    try std.testing.expectEqualStrings("# mine\ntheme = Nord\nkeybind = cmd+y=new_tab\n", out);
    var cfg = try config.parse(gpa, out);
    defer cfg.deinit();
    try std.testing.expectEqual(@as(f64, 220), cfg.sidebar_width);
    try std.testing.expectEqualStrings("Nord", cfg.theme.?);
}

test "every page has a title, a summary and a symbol, and the page list is the the reference design order" {
    for (pages) |p| {
        try std.testing.expect(p.title().len > 0 and p.summary().len > 0 and p.symbol().len > 0);
    }
    try std.testing.expectEqual(Page.appearance, pages[0]);
    try std.testing.expectEqualStrings("paintpalette", Page.appearance.symbol());
}

test "pages that are made from the table list their rows in order" {
    var out: [48]Item = undefined;
    const tabs = itemsOf(.tabs, &out);
    try std.testing.expectEqualStrings("vertical-tabs", tabs[0].key);
    try std.testing.expectEqualStrings("sidebar-visible", tabs[1].key);
    try std.testing.expectEqual(@as(usize, 44), tabs.len);
    var out2: [32]Item = undefined;
    try std.testing.expectEqual(@as(usize, 15), itemsOf(.notifications, &out2).len);
    var out3: [32]Item = undefined;
    try std.testing.expectEqualStrings("default-folder", itemsOf(.general, &out3)[0].key);
}

/// The shell line that opens the app again once this process has gone: wait a second, then
/// `open -n <bundle>`. Null outside an app bundle.
pub fn relaunchLine(a: std.mem.Allocator, bundle: []const u8) !?[]u8 {
    if (!std.mem.endsWith(u8, bundle, ".app")) return null;
    if (std.mem.indexOfAny(u8, bundle, "\r\n\x00") != null) return null;
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(a);
    try q.append(a, '\'');
    for (bundle) |ch| {
        if (ch == '\'') try q.appendSlice(a, "'\\''") else try q.append(a, ch);
    }
    try q.append(a, '\'');
    return try std.fmt.allocPrint(a, "(sleep 1; /usr/bin/open -n {s}) >/dev/null 2>&1 &", .{q.items});
}

test "relaunch runs open -n on the bundle, quoted, and only for an app" {
    const a = std.testing.allocator;
    const l = (try relaunchLine(a, "/Users/x/My Apps/MeowTerm.app")).?;
    defer a.free(l);
    try std.testing.expectEqualStrings("(sleep 1; /usr/bin/open -n '/Users/x/My Apps/MeowTerm.app') >/dev/null 2>&1 &", l);
    const q = (try relaunchLine(a, "/a/it's.app")).?;
    defer a.free(q);
    try std.testing.expect(std.mem.indexOf(u8, q, "'/a/it'\\''s.app'") != null);
    try std.testing.expect((try relaunchLine(a, "/Users/x/zig-out/bin/meowterm")) == null);
}

test "a row's note stops at its own control, not at the widest one" {
    try std.testing.expectEqual(@as(f64, 38), controlWidth(.toggle, 220, 38, 110, 40));
    try std.testing.expectEqual(@as(f64, 110), controlWidth(.{ .action = "Import" }, 220, 38, 110, 40));
    try std.testing.expectEqual(@as(f64, 260), controlWidth(.folder, 220, 38, 110, 40));
    try std.testing.expectEqual(@as(f64, 220), controlWidth(.text, 220, 38, 110, 40));
}

test "two stacked lines in a 40 point row do not overlap" {
    const y = twoLine(40, 18, 16);
    try std.testing.expectEqual(@as(f64, 3), y[0]);
    try std.testing.expect(y[0] + 18 <= y[1]);
    try std.testing.expect(y[1] + 16 <= 40);
}

/// A collapsible section of the Agents page. The names are what the fold file holds.
pub const Fold = enum {
    claude,
    codex,
    kiro,
    bar,
    trusted,

    pub fn title(self: Fold) []const u8 {
        return switch (self) {
            .claude => "Claude",
            .codex => "Codex",
            .kiro => "Kiro",
            .bar => "Agent bar and History",
            .trusted => "Trusted folders",
        };
    }
};

pub const fold_count = std.enums.values(Fold).len;

/// The file text for the open sections: names, one per line.
pub fn foldsText(buf: []u8, open: [fold_count]bool) []const u8 {
    var n: usize = 0;
    for (std.enums.values(Fold)) |f| if (open[@intFromEnum(f)]) {
        const name = @tagName(f);
        if (n + name.len + 1 > buf.len) break;
        @memcpy(buf[n .. n + name.len], name);
        buf[n + name.len] = '\n';
        n += name.len + 1;
    };
    return buf[0..n];
}

/// The open sections named in `text`; unknown words are ignored. Everything else stays closed.
pub fn parseFolds(text: []const u8) [fold_count]bool {
    var out: [fold_count]bool = @splat(false);
    var it = std.mem.tokenizeAny(u8, text, " \r\n,");
    while (it.next()) |w| if (std.meta.stringToEnum(Fold, w)) |f| {
        out[@intFromEnum(f)] = true;
    };
    return out;
}

test "fold state round trips and unknown words are ignored" {
    var open: [fold_count]bool = @splat(false);
    open[@intFromEnum(Fold.kiro)] = true;
    open[@intFromEnum(Fold.trusted)] = true;
    var b: [128]u8 = undefined;
    const t = foldsText(&b, open);
    try std.testing.expectEqualStrings("kiro\ntrusted\n", t);
    try std.testing.expectEqual(open, parseFolds(t));
    const none = parseFolds("whatever\n");
    for (none) |v| try std.testing.expect(!v);
}

test "Reset writes true for the Calm window area picks and removes every other key" {
    try std.testing.expectEqualStrings("true", resetValue("calm-rows").?);
    try std.testing.expectEqualStrings("true", resetValue("brand-tiles").?);
    try std.testing.expect(resetValue("calm-window") == null);
    try std.testing.expect(resetValue("sidebar-width") == null);
    var d = try config.parse(std.testing.allocator, "calm-window = false\ncalm-rows = true\n");
    defer d.deinit();
    try std.testing.expect(d.calm_rows and !d.calm_card);
}
