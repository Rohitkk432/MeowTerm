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
        .{ "Restart", "Fonts already in use change only when MeowTerm starts again." },
        .{ "Artifacts", "The library of Kiro, Claude and web artifacts." },
        .{ "Memory guard", "Holds MeowTerm's own background work back while the Mac is short of memory." },
        .{ "Log", "What MeowTerm records about itself. No secrets, tokens or message text are written." },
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
    .{ .page = .general, .card = "Start", .title = "Reopen tabs at launch", .note = "Brings back your tabs, groups and splits.", .key = "restore-session", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Terminal panel", .title = "Show in new windows", .key = "panel-visible", .kind = .toggle, .default = "false" },
    .{ .page = .general, .card = "Terminal panel", .title = "Default height", .note = "0 is automatic: 240 points or 40 percent. At least 120 otherwise.", .key = "panel-height", .kind = .{ .slider = .{ .min = 0, .max = 800, .step = 20, .unit = " pt", .zero_below = 120 } }, .default = "0" },
    .{ .page = .general, .card = "Artifacts", .title = "Open artifacts in", .note = "Where a double-click in the library or a quick-switcher pick shows it.", .key = "artifact-open", .kind = .{ .popup = .{ .values = &.{ "new-tab", "new-window", "current-tab" }, .labels = &.{ "New tab", "New window", "Current tab" }, .seg = true } }, .default = "new-tab" },
    .{ .page = .general, .card = "Closing", .title = "Confirm before quitting", .note = "Cmd+Q asks first and says what would end.", .key = "quit-confirm", .kind = .toggle, .default = "true" },
    .{ .page = .general, .card = "Closing", .title = "Confirm before closing", .note = "Ghostty asks only when a command is running.", .key = "close-confirm", .kind = .{ .popup = .{ .values = &.{ "ghostty", "always", "never" }, .labels = &.{ "When busy", "Always", "Never" }, .seg = true } }, .default = "ghostty" },
    // Tabs and sidebar
    .{ .page = .tabs, .card = "Sidebar", .title = "Vertical tabs", .note = "On: tabs in the sidebar. Off: a row of tabs across the top.", .key = "vertical-tabs", .kind = .toggle, .default = "true" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Show sidebar", .note = "Same as View, Toggle Sidebar.", .key = "sidebar-visible", .kind = .toggle, .default = "true", .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Width", .key = "sidebar-width", .kind = .{ .slider = .{ .min = 160, .max = 360, .step = 10, .unit = " pt" } }, .default = "220", .needs = "sidebar-visible" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Icons only", .note = "Collapse the sidebar to a narrow bar.", .key = "sidebar-collapsed", .kind = .toggle, .default = "false", .needs = "sidebar-visible" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Colours", .note = "From the terminal theme, or the system look.", .key = "sidebar-theme", .kind = .{ .popup = .{ .values = &.{ "terminal", "system" }, .labels = &.{ "Terminal theme", "System" }, .seg = true } }, .default = "terminal" },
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
    .{ .page = .notifications, .card = "Notifications centre", .title = "Keep history", .note = "The bell in the title row lists the last 50 events. Kept in memory only.", .key = "notify-history", .kind = .toggle, .default = "true" },
    // Updates
    // Resources: the live figures are drawn by ui/settings.zig above these cards.
    .{ .page = .resources, .card = "Memory guard", .title = "Memory guard", .note = "Under memory pressure MeowTerm pauses its own background work. Terminals and agents are never blocked.", .key = "memory-guard", .kind = .toggle, .default = "true" },
    .{ .page = .resources, .card = "Memory guard", .title = "Available RAM floor", .note = "The guard acts below this much free RAM. Off: only macOS's pressure counts.", .key = "memory-floor-mb", .kind = .{ .popup = .{ .values = &.{ "0", "512", "1024", "2048", "4096" }, .labels = &.{ "Off", "512 MB", "1 GB", "2 GB", "4 GB" } } }, .default = "1024", .needs = "memory-guard" },
    .{ .page = .updates, .card = "Updates", .title = "Mode", .note = "Automatic prepares an update, then asks to restart. Manual only tells you.", .key = "update-mode", .kind = .{ .popup = .{ .values = &.{ "automatic", "manual", "off" }, .labels = &.{ "Automatic", "Manual", "Off" }, .seg = true } }, .default = "automatic" },
    .{ .page = .updates, .card = "Updates", .title = "Check every", .key = "update-interval", .kind = .{ .popup = .{ .values = &.{ "1", "6", "12", "24" }, .labels = &.{ "Hour", "6 hours", "12 hours", "Day" } } }, .default = "6" },
    .{ .page = .updates, .card = "Updates", .title = "Include pre-releases", .note = "Beta and release-candidate builds. Off offers only finished releases.", .key = "update-prereleases", .kind = .toggle, .default = "false" },
    .{ .page = .updates, .card = "Updates", .title = "Check now", .note = "Asks GitHub for the newest release.", .key = "update-check", .kind = .{ .action = "Check Now" }, .default = "" },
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
    .{ .page = .agents, .card = "Claude", .title = "claude.ai artifacts", .note = "Opens a sign-in window (macOS web view). The Artifacts tab lists your claude.ai artifacts after Sync.", .key = "claudeweb-claude", .kind = .{ .action = "Sign in\u{2026}" }, .default = "", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Check claude.ai every 5 minutes", .note = "Looks for new or changed claude.ai artifacts in the background while signed in. Sync always reads everything again.", .key = "claudeweb-check", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Also scan local Claude files", .note = "Off: Claude artifacts come from claude.ai only.", .key = "artifacts-claude-local", .kind = .toggle, .default = "false", .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Usage ring", .note = "Session and weekly limits, asked of Claude every 3 minutes.", .key = "agent-usage-claude", .kind = .toggle, .default = "true", .needs = "agent-enabled-claude" },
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
    .{ .page = .agents, .card = "Agent bar and History", .title = "Detail in the sidebar", .note = "Agent, model, state and sub-agents under a tab's name.", .key = "agent-sidebar-detail", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Compact agent rows", .note = "One line per agent tab: name, mark and state.", .key = "agent-row-compact", .kind = .toggle, .default = "false", .needs = "agent-sidebar-detail" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Dim idle agents", .note = "Fades an agent's row after it has been idle this long. Nothing is closed.", .key = "agent-idle-dim", .kind = .{ .popup = .{ .values = &.{ "off", "1h", "2h", "4h", "8h" }, .labels = &.{ "Off", "After 1 hour", "After 2 hours", "After 4 hours", "After 8 hours" } } }, .default = "off" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Stay awake", .note = "Keeps the Mac from sleeping. Pauses under 20 percent battery.", .key = "agent-stay-awake", .kind = .{ .popup = .{ .values = &.{ "off", "agents", "always", "1h", "4h" }, .labels = &.{ "Off", "While agents work", "Always", "For 1 hour", "For 4 hours" } } }, .default = "off" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "After a restart", .note = "Resume starts a billed CLI for each agent tab.", .key = "agent-restore", .kind = .{ .popup = .{ .values = &.{ "resume", "ask", "off" }, .labels = &.{ "Resume at once", "Type the resume command, wait for Return", "Do nothing" } } }, .default = "resume" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "History shows", .key = "history-scope", .kind = .{ .popup = .{ .values = &.{ "folder", "all" }, .labels = &.{ "This folder", "All folders" }, .seg = true } }, .default = "folder" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Search inside chats", .note = "Finds words said in a chat. Reads the newest 300 chats.", .key = "history-search-content", .kind = .toggle, .default = "true" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "History sort", .key = "history-sort", .kind = .{ .popup = .{ .values = &.{ "updated", "created", "title", "starred" }, .labels = &.{ "Last updated", "Created", "Title", "Starred first" } } }, .default = "updated" },
    .{ .page = .agents, .card = "Agent bar and History", .title = "Sounds and alerts", .note = "Sounds and Dock bounce for a finished or waiting agent.", .key = "open-notifications", .kind = .{ .action = "Open Notifications" }, .default = "" },
    // Agents, Advanced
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
    if (eql(u8, key, "artifact-open")) return switch (cfg.artifact_open) {
        .new_tab => "new-tab",
        .new_window => "new-window",
        .current_tab => "current-tab",
    };
    if (eql(u8, key, "new-tab-cwd")) return @tagName(cfg.new_tab_cwd);
    if (eql(u8, key, "tab-numbering")) return boolStr(cfg.tab_numbering);
    if (eql(u8, key, "close-confirm")) return @tagName(cfg.close_confirm);
    if (eql(u8, key, "restore-session")) return boolStr(cfg.restore_session);
    if (eql(u8, key, "window-binding")) return @tagName(cfg.window_binding);
    if (eql(u8, key, "welcome-at-launch")) return boolStr(cfg.welcome_at_launch);
    if (eql(u8, key, "panel-visible")) return boolStr(cfg.panel_visible);
    if (eql(u8, key, "panel-height")) return std.fmt.bufPrint(buf, "{d}", .{@as(i64, @intFromFloat(cfg.panel_height))}) catch "0";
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
    if (eql(u8, key, "artifacts-claude-local")) return boolStr(cfg.artifacts_claude_local);
    if (eql(u8, key, "claudeweb-check")) return boolStr(cfg.claudeweb_check);
    if (eql(u8, key, "agent-codex-model")) return cfg.agent_codex_model;
    if (eql(u8, key, "agent-codex-effort")) return cfg.agent_codex_effort;
    if (eql(u8, key, "agent-codex-approval")) return cfg.agent_codex_approval;
    if (eql(u8, key, "agent-codex-sandbox")) return cfg.agent_codex_sandbox;
    if (eql(u8, key, "agent-codex-no-alt-screen")) return boolStr(cfg.agent_codex_no_alt_screen);
    if (eql(u8, key, "agent-codex-args")) return cfg.agent_codex_args;
    if (eql(u8, key, "agent-icon-codex")) return cfg.agent_icon_codex;
    if (eql(u8, key, "agent-claude-mode")) return cfg.agent_claude_mode;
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
    const t = Item{ .page = .agents, .card = "Agent bar and History", .title = "Usage rings", .note = "One ring per agent.", .key = "agent-bar-meters", .kind = .toggle, .default = "true" };
    try std.testing.expect(matches(t, "METERS"));
    try std.testing.expect(matches(t, "5-hour"));
    try std.testing.expect(matches(t, "agent bar"));
    try std.testing.expect(matches(t, "bar-meters"));
    try std.testing.expect(!matches(t, "zzz"));
    try std.testing.expect(!matches(t, "  "));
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
            .text => try roundTrip(gpa, it.key, "name-1", &buf),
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
    var out: [16]Item = undefined;
    const tabs = itemsOf(.tabs, &out);
    try std.testing.expectEqualStrings("vertical-tabs", tabs[0].key);
    try std.testing.expectEqualStrings("sidebar-visible", tabs[1].key);
    try std.testing.expectEqual(@as(usize, 9), tabs.len);
    var out2: [16]Item = undefined;
    try std.testing.expectEqual(@as(usize, 6), itemsOf(.notifications, &out2).len);
    var out3: [16]Item = undefined;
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
