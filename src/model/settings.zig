//! The settings window without a window: the page list, every row with its config key and range, the keys that work from
//! the config file only, how a control's value is written to the MeowTerm config and read back, search, Restore all
//! settings and the text of Copy diagnostics. ui/settings.zig builds the controls from this table and applies the
//! answers. Pure Zig, so the round trip is unit tested.
const std = @import("std");
const config = @import("../app/config.zig");

/// The pages, in the order of the list.
pub const Page = enum {
    appearance,
    /// Five choices for how tabs and the agent bar look, each with a live picture (ui/lookspage.zig).
    custom,
    general,
    tabs,
    agents,
    /// Extras that ship with the app: claude-multi, and the plugins the user added (ui/pluginsui.zig).
    plugins,
    /// The phone remote: master switch, expiry, approval rules, paired phones (ipc/remote.zig).
    phone,
    notifications,
    shortcuts,
    /// macOS permissions (app/perms.zig), the memory guard and the live figures (app/resources.zig).
    system,
    /// Version, updates (app/updater.zig), licences, diagnostics and Restore all settings.
    about,

    pub fn title(self: Page) []const u8 {
        return switch (self) {
            .appearance => "Appearance",
            .custom => "Customizability",
            .general => "General",
            .tabs => "Tabs & sidebar",
            .agents => "Agents",
            .plugins => "Plugins",
            .phone => "Phone remote",
            .notifications => "Notifications",
            .shortcuts => "Shortcuts",
            .system => "Permissions & system",
            .about => "About",
        };
    }

    /// The one-line summary under the page title.
    pub fn summary(self: Page) []const u8 {
        return switch (self) {
            .appearance => "Theme, icon and text. Changes apply at once.",
            .custom => "Pick how tabs and the agent bar look. Changes show at once.",
            .general => "Start, closing and the terminal panel.",
            .tabs => "Where tabs live and what a row shows.",
            .agents => "Which agents run, and how each one starts.",
            .plugins => "Extras that come with MeowTerm. Each has its own switch.",
            .phone => "Your agents from your phone, over your own private network.",
            .notifications => "What MeowTerm does when you look away.",
            .shortcuts => "Search a name or press the keys.",
            .system => "What macOS allows, and what this Mac has left.",
            .about => "",
        };
    }

    /// The SF Symbol of the page in the list.
    pub fn symbol(self: Page) [:0]const u8 {
        return switch (self) {
            .appearance => "paintpalette",
            .custom => "square.grid.2x2",
            .general => "gearshape",
            .tabs => "sidebar.left",
            .agents => "sparkles",
            .plugins => "puzzlepiece.extension",
            .phone => "iphone",
            .notifications => "bell",
            .shortcuts => "keyboard",
            .system => "hand.raised",
            .about => "info.circle",
        };
    }
};

pub const pages = std.enums.values(Page);

pub const Kind = union(enum) {
    toggle,
    /// `zero_below`: a value under it is written as 0 (the panel height is 0 or at least 120).
    slider: struct { min: f64, max: f64, step: f64, unit: []const u8 = "", zero_below: f64 = 0 },
    /// A folder path, chosen with a folder picker (`~` allowed). Empty means unset.
    folder,
    /// One line of text, written when editing ends. Used for model names.
    text,
    /// The values written to the file; the labels are shown. `seg`: a segmented control instead of a pop-up.
    popup: struct { values: []const []const u8, labels: []const []const u8, seg: bool = false },
    /// A button with this label; it writes nothing. The key names what it does.
    action: []const u8,
    /// A line of read-only text at the right (an agent's install state); the key names which one.
    info,
    /// Drawn whole by its page and without a value here (the theme pictures). In the table so that search finds it.
    page,
};

pub const Item = struct {
    page: Page,
    /// The group the row sits in; rows with the same card are one card under that title.
    card: []const u8 = "",
    title: []const u8,
    note: []const u8 = "",
    key: []const u8,
    kind: Kind,
    /// A toggle key that must be on for this row to be enabled.
    needs: []const u8 = "",
    /// Rarely used: shown in the page's collapsed Advanced group.
    advanced: bool = false,
    /// The page places this row itself (a table cell, a radio card, an agent's row) instead of the card builder.
    hand: bool = false,
};

/// Whether changing this key moves the sidebars of open windows (the others leave them as the user set them).
pub fn movesSidebar(key: []const u8) bool {
    for ([_][]const u8{ "sidebar-visible", "sidebar-width" }) |k| if (std.mem.eql(u8, key, k)) return true;
    return false;
}

/// Keys of 0.8 that choose the same look while `key` is not in the file.
pub fn olderKeys(key: []const u8) []const []const u8 {
    if (std.mem.eql(u8, key, "sidebar-rows")) return &.{ "sidebar-collapsed", "calm-rows" };
    if (std.mem.eql(u8, key, "agent-bar-size")) return &.{"calm-agent-bar"};
    return &.{};
}

/// Whether a changed key changes sizes or drawing in the terminal windows, so that each one lays out again.
pub fn relaysOut(key: []const u8) bool {
    if (std.mem.startsWith(u8, key, "calm-") or std.mem.startsWith(u8, key, "status-") or std.mem.startsWith(u8, key, "tab-") or std.mem.startsWith(u8, key, "pane-") or std.mem.startsWith(u8, key, "sidebar-") or std.mem.startsWith(u8, key, "agent-bar") or std.mem.startsWith(u8, key, "account-")) return true;
    for ([_][]const u8{ "vertical-tabs", "theme-mode", "theme", "focus-fade", "agent-launch", "borrowed-badge", "claude-multi", "brand-tiles", "ink-default", "tile-marks", "quiet-divider", "compact-usage", "command-chip" }) |k| if (std.mem.eql(u8, key, k)) return true;
    return false;
}

test "only the sidebar keys move the sidebars, and every look lays the windows out again" {
    try std.testing.expect(movesSidebar("sidebar-width") and !movesSidebar("sidebar-rows"));
    try std.testing.expect(!movesSidebar("notify-alert-sound") and !movesSidebar("vertical-tabs"));
    for ([_][]const u8{ "sidebar-rows", "tab-state", "tab-needs", "tab-open", "agent-bar-size", "vertical-tabs" }) |k| try std.testing.expect(relaysOut(k));
    try std.testing.expect(!relaysOut("webhook-url"));
}

/// The value nearest `v` on a grid of `step`, kept inside the range.
pub fn snap(v: f64, min: f64, max: f64, step: f64) f64 {
    return std.math.clamp(@round(v / step) * step, min, max);
}

pub const sounds = [_][]const u8{ "none", "Glass", "Ping", "Pop", "Purr", "Hero", "Submarine", "Funk", "Tink", "Blow", "Bottle" };
pub const sound_labels = [_][]const u8{ "None", "Glass", "Ping", "Pop", "Purr", "Hero", "Submarine", "Funk", "Tink", "Blow", "Bottle" };

const bool_values = [_][]const u8{ "false", "true" };

/// Every row of the window, by page. A page's advanced rows come after its plain ones.
pub const items = [_]Item{
    .{ .page = .appearance, .card = "Theme", .title = "Light or dark", .note = "System follows macOS", .key = "theme-mode", .kind = .{ .popup = .{ .values = &.{ "system", "light", "dark" }, .labels = &.{ "System", "Light", "Dark" }, .seg = true } }, .hand = true },
    .{ .page = .appearance, .card = "Theme", .title = "Theme", .note = "Colours of the terminal and the window", .key = "theme", .kind = .page, .hand = true },
    .{ .page = .appearance, .card = "App icon", .title = "App icon", .note = "The picture in the Dock", .key = "app-icon", .kind = .page, .hand = true },
    .{ .page = .appearance, .card = "Text", .title = "Interface size", .note = "Same as ⌘= and ⌘−", .key = "interface-size", .kind = .page, .hand = true },
    .{ .page = .appearance, .card = "Text", .title = "Terminal font", .note = "Shows after a relaunch", .key = "font-family", .kind = .text, .hand = true },
    .{ .page = .custom, .title = "Sidebar rows", .note = "How much a row says.", .key = "sidebar-rows", .kind = .{ .popup = .{ .values = &.{ "two-lines", "one-line", "icons" }, .labels = &.{ "Two lines", "One line", "Icons only" } } }, .hand = true },
    .{ .page = .custom, .title = "State on the tile", .note = "How working, waiting and done differ.", .key = "tab-state", .kind = .{ .popup = .{ .values = &.{ "shape", "dot", "end" }, .labels = &.{ "Shape on the corner", "Dot on the corner", "Shape at the end" } } }, .hand = true },
    .{ .page = .custom, .title = "A tab that needs you", .note = "What pulls the eye to it.", .key = "tab-needs", .kind = .{ .popup = .{ .values = &.{ "tint", "edge", "mark" }, .labels = &.{ "Amber tint", "Amber edge", "Tile mark only" } } }, .hand = true },
    .{ .page = .custom, .title = "Open tab, top layout", .note = "How it stands out.", .key = "tab-open", .kind = .{ .popup = .{ .values = &.{ "pill", "underline", "joined" }, .labels = &.{ "Raised pill", "Underline", "Joined to the terminal" } } }, .hand = true },
    .{ .page = .custom, .title = "Agent bar", .note = "How much sits under the terminal.", .key = "agent-bar-size", .kind = .{ .popup = .{ .values = &.{ "slim", "text", "roomy" }, .labels = &.{ "Slim", "Text only", "Roomy" } } }, .hand = true },
    .{ .page = .general, .card = "Start", .title = "Default folder", .note = "New windows and tabs open here", .key = "default-folder", .kind = .folder },
    .{ .page = .general, .card = "Start", .title = "Reopen tabs at launch", .note = "Tabs, groups and splits", .key = "restore-session", .kind = .toggle },
    .{ .page = .general, .card = "Start", .title = "Welcome window at launch", .note = "Recent folders instead of a shell", .key = "welcome-at-launch", .kind = .toggle },
    .{ .page = .general, .card = "Closing", .title = "Confirm before quitting", .key = "quit-confirm", .kind = .toggle },
    .{ .page = .general, .card = "Closing", .title = "Confirm before closing a tab", .note = "Only when something is running", .key = "close-confirm", .kind = .{ .popup = .{ .values = &.{ "ghostty", "always", "never" }, .labels = &.{ "When busy", "Always", "Never" } } } },
    .{ .page = .general, .card = "Anywhere on this Mac", .title = "Drop-down terminal", .note = "⌃⌥Space shows it over any app", .key = "quick-terminal", .kind = .toggle },
    .{ .page = .general, .card = "Windows", .title = "A folder opens in", .key = "window-binding", .kind = .{ .popup = .{ .values = &.{ "folder", "plain" }, .labels = &.{ "Its own window", "A tab" }, .seg = true } }, .advanced = true },
    .{ .page = .general, .card = "Terminal panel", .title = "Show the terminal panel in new windows", .note = "A shell under the tabs", .key = "panel-visible", .kind = .toggle, .advanced = true },
    .{ .page = .general, .card = "Terminal panel", .title = "Panel height", .note = "0 is automatic", .key = "panel-height", .kind = .{ .slider = .{ .min = 0, .max = 800, .step = 20, .unit = " pt", .zero_below = 120 } }, .advanced = true },
    .{ .page = .general, .card = "Terminal panel", .title = "Jump between prompts", .note = "⌘↑ and ⌘↓. Full-screen programs such as less lose those keys", .key = "prompt-jump", .kind = .toggle, .advanced = true },
    .{ .page = .general, .card = "Log", .title = "Verbose log", .note = "Adds more lines. Never message text or tokens", .key = "verbose-logging", .kind = .toggle, .advanced = true },
    .{ .page = .general, .card = "Log", .title = "Log folder", .note = "~/Library/Logs/MeowTerm", .key = "open-log-folder", .kind = .{ .action = "Open" }, .advanced = true },
    .{ .page = .tabs, .card = "Tabs", .title = "Show tabs in", .note = "One place at a time. Also in View and the More menu", .key = "vertical-tabs", .kind = .{ .popup = .{ .values = &.{ "true", "false" }, .labels = &.{ "Sidebar", "Top" }, .seg = true } } },
    .{ .page = .tabs, .card = "Tabs", .title = "New tab opens", .key = "new-tab-position", .kind = .{ .popup = .{ .values = &.{ "after-current", "end" }, .labels = &.{ "After the current tab", "At the end" } } } },
    .{ .page = .tabs, .card = "Tabs", .title = "New tab folder", .key = "new-tab-cwd", .kind = .{ .popup = .{ .values = &.{ "inherit", "home" }, .labels = &.{ "Same as current tab", "Home" } } } },
    .{ .page = .tabs, .card = "Tabs", .title = "Use the agent’s task as title", .note = "A name you type always wins", .key = "tab-follow-title", .kind = .toggle },
    .{ .page = .tabs, .card = "Sidebar", .title = "Show sidebar", .note = "⌘B", .key = "sidebar-visible", .kind = .toggle, .needs = "vertical-tabs" },
    .{ .page = .tabs, .card = "Sidebar", .title = "Width", .key = "sidebar-width", .kind = .{ .slider = .{ .min = 160, .max = 360, .step = 10, .unit = " pt" } }, .needs = "sidebar-visible" },
    .{ .page = .tabs, .card = "Splits", .title = "Dim unfocused panes", .note = "100 % turns it off", .key = "pane-dim", .kind = .{ .slider = .{ .min = 30, .max = 100, .step = 5, .unit = " %" } } },
    .{ .page = .tabs, .card = "Splits", .title = "Outline the focused pane", .key = "focus-fade", .kind = .toggle, .advanced = true },
    .{ .page = .tabs, .card = "Splits", .title = "Line above each pane", .note = "Folder, agent or command", .key = "pane-captions", .kind = .{ .popup = .{ .values = &.{ "off", "splits", "always" }, .labels = &.{ "Off", "In splits", "Always" }, .seg = true } }, .advanced = true },
    .{ .page = .tabs, .card = "Terminal tabs", .title = "Name of a terminal tab", .note = "Until you rename it", .key = "tab-title", .kind = .{ .popup = .{ .values = &.{ "terminal", "cwd", "command" }, .labels = &.{ "Terminal title", "Folder", "Command" } } }, .advanced = true },
    .{ .page = .tabs, .card = "Terminal tabs", .title = "Number the first nine tabs", .note = "In place of the terminal symbol", .key = "tab-numbering", .kind = .toggle, .advanced = true },
    .{ .page = .tabs, .card = "Terminal tabs", .title = "Show the Git branch", .note = "With a dot for changes you have not committed", .key = "tab-git", .kind = .toggle, .advanced = true },
    .{ .page = .tabs, .card = "Terminal tabs", .title = "Show the pull request number", .note = "Needs the gh command, signed in", .key = "tab-git-pr", .kind = .toggle, .needs = "tab-git", .advanced = true },
    .{ .page = .agents, .card = "Claude", .title = "Use Claude", .note = "Off hides its button, its chats in History and its usage", .key = "agent-enabled-claude", .kind = .toggle, .hand = true },
    .{ .page = .agents, .card = "Claude", .title = "Claude status", .key = "info-claude", .kind = .info, .hand = true },
    .{ .page = .agents, .card = "Claude", .title = "Claude account", .note = "Sign in or out in a tab", .key = "account-claude", .kind = .{ .action = "Manage…" }, .needs = "agent-enabled-claude", .hand = true },
    .{ .page = .agents, .card = "Kiro", .title = "Use Kiro", .note = "Off hides its button, its chats in History and its usage", .key = "agent-enabled-kiro", .kind = .toggle, .hand = true },
    .{ .page = .agents, .card = "Kiro", .title = "Kiro status", .key = "info-kiro", .kind = .info, .hand = true },
    .{ .page = .agents, .card = "Kiro", .title = "Kiro account", .note = "Sign in or out in a tab", .key = "account-kiro", .kind = .{ .action = "Manage…" }, .needs = "agent-enabled-kiro", .hand = true },
    .{ .page = .agents, .card = "Codex", .title = "Use Codex", .note = "Off hides its button, its chats in History and its usage", .key = "agent-enabled-codex", .kind = .toggle, .hand = true },
    .{ .page = .agents, .card = "Codex", .title = "Codex status", .key = "info-codex", .kind = .info, .hand = true },
    .{ .page = .agents, .card = "Codex", .title = "Codex account", .note = "Sign in or out in a tab", .key = "account-codex", .kind = .{ .action = "Manage…" }, .needs = "agent-enabled-codex", .hand = true },
    .{ .page = .agents, .card = "Kiro", .title = "Kiro model", .note = "Empty uses the CLI default", .key = "agent-kiro-model", .kind = .text, .needs = "agent-enabled-kiro", .hand = true },
    .{ .page = .agents, .card = "Kiro", .title = "Kiro mode", .key = "agent-kiro-mode", .kind = .{ .popup = .{ .values = &.{ "default", "spec" }, .labels = &.{ "Default", "Spec" }, .seg = true } }, .needs = "agent-enabled-kiro", .hand = true },
    .{ .page = .agents, .card = "Kiro", .title = "Kiro effort", .key = "agent-kiro-effort", .kind = .{ .popup = .{ .values = &.{ "", "low", "medium", "high", "xhigh", "max" }, .labels = &.{ "CLI default", "Low", "Medium", "High", "Extra high", "Max" } } }, .needs = "agent-enabled-kiro", .hand = true },
    .{ .page = .agents, .card = "Codex", .title = "Codex model", .note = "Empty uses the CLI default", .key = "agent-codex-model", .kind = .text, .needs = "agent-enabled-codex", .hand = true },
    .{ .page = .agents, .card = "Claude starts with", .title = "Model", .note = "Alias or full name; empty uses the CLI default", .key = "agent-claude-model", .kind = .text, .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude starts with", .title = "Permission mode", .key = "agent-claude-mode", .kind = .{ .popup = .{ .values = &.{ "last", "manual", "acceptEdits", "plan", "auto" }, .labels = &.{ "Last used", "Manual", "Edit automatically", "Plan", "Auto" } } }, .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude starts with", .title = "Effort", .key = "agent-claude-effort", .kind = .{ .popup = .{ .values = &.{ "", "low", "medium", "high", "xhigh", "max" }, .labels = &.{ "CLI default", "Low", "Medium", "High", "Extra high", "Max" } } }, .needs = "agent-enabled-claude" },
    .{ .page = .agents, .card = "Claude", .title = "Extra flags for Claude", .note = "No ; & | < > ` $ \\ ( )", .key = "agent-claude-args", .kind = .text, .needs = "agent-enabled-claude", .advanced = true },
    .{ .page = .agents, .card = "Claude", .title = "Tab icon for Claude", .note = "An emoji in place of the logo", .key = "agent-icon-claude", .kind = .text, .needs = "agent-enabled-claude", .advanced = true },
    .{ .page = .agents, .card = "Claude", .title = "Read Claude’s usage", .note = "Session and week, every 3 minutes", .key = "agent-usage-claude", .kind = .toggle, .needs = "agent-enabled-claude", .advanced = true },
    .{ .page = .agents, .card = "Claude", .title = "Folders of other Claude logins", .note = "Separated by a colon, such as ~/.claude-work", .key = "claude-logins", .kind = .text, .needs = "agent-enabled-claude", .advanced = true },
    .{ .page = .agents, .card = "Claude", .title = "Find logins in ~/.zshrc", .note = "Reads functions that set CLAUDE_CONFIG_DIR, as text", .key = "claude-logins-shell", .kind = .toggle, .needs = "agent-enabled-claude", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Agent profile", .note = "Empty uses the CLI default", .key = "agent-kiro-agent", .kind = .text, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Trust all tools", .note = "No question before a tool runs", .key = "agent-kiro-trust-all", .kind = .toggle, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Trust the workspace", .note = "No trust question when it starts", .key = "agent-kiro-trust-workspace", .kind = .toggle, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Extra flags for Kiro", .note = "No ; & | < > ` $ \\ ( )", .key = "agent-kiro-args", .kind = .text, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Tab icon for Kiro", .note = "An emoji in place of the logo", .key = "agent-icon-kiro", .kind = .text, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Read Kiro’s usage", .note = "Every 15 minutes. It can spend credits", .key = "agent-usage-kiro", .kind = .toggle, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Checkpoint when context is nearly full", .note = "Types your prompt file once at 85 percent, while Kiro is idle", .key = "agent-kiro-checkpoint", .kind = .toggle, .needs = "agent-enabled-kiro", .advanced = true },
    .{ .page = .agents, .card = "Kiro", .title = "Checkpoint prompt file", .note = "A text file with the prompt", .key = "agent-kiro-checkpoint-prompt", .kind = .text, .needs = "agent-kiro-checkpoint", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Approval policy", .key = "agent-codex-approval", .kind = .{ .popup = .{ .values = &.{ "", "untrusted", "on-request", "never" }, .labels = &.{ "CLI default", "Ask for most", "Ask when needed", "Never ask" } } }, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Sandbox", .key = "agent-codex-sandbox", .kind = .{ .popup = .{ .values = &.{ "", "read-only", "workspace-write", "danger-full-access" }, .labels = &.{ "CLI default", "Read only", "Workspace write", "Full access" } } }, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Reasoning effort", .key = "agent-codex-effort", .kind = .{ .popup = .{ .values = &.{ "", "minimal", "low", "medium", "high", "xhigh" }, .labels = &.{ "CLI default", "Minimal", "Low", "Medium", "High", "Extra high" } } }, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Keep the scrollback", .note = "Codex draws in the normal screen, so you can scroll back", .key = "agent-codex-no-alt-screen", .kind = .toggle, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Extra flags for Codex", .note = "No ; & | < > ` $ \\ ( )", .key = "agent-codex-args", .kind = .text, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Tab icon for Codex", .note = "An emoji in place of the logo", .key = "agent-icon-codex", .kind = .text, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "Codex", .title = "Read Codex’s usage", .note = "5 hours and week, every 5 minutes", .key = "agent-usage-codex", .kind = .toggle, .needs = "agent-enabled-codex", .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "Start an agent with", .note = "Under a terminal that runs no agent", .key = "agent-launch", .kind = .{ .popup = .{ .values = &.{ "buttons", "menu" }, .labels = &.{ "Buttons", "Menu" }, .seg = true } }, .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "Show the agent bar", .note = "Model, mode and context under an agent’s terminal", .key = "agent-bar", .kind = .toggle, .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "Fade an idle agent’s row", .note = "Nothing is closed", .key = "agent-idle-dim", .kind = .{ .popup = .{ .values = &.{ "off", "1h", "2h", "4h", "8h" }, .labels = &.{ "Off", "After 1 hour", "After 2 hours", "After 4 hours", "After 8 hours" } } }, .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "Keep this Mac awake", .note = "Pauses under 20 percent battery", .key = "agent-stay-awake", .kind = .{ .popup = .{ .values = &.{ "off", "agents", "always", "1h", "4h" }, .labels = &.{ "Off", "While agents work", "Always", "For 1 hour", "For 4 hours" } } }, .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "After a relaunch", .note = "Resuming starts a billed session in each agent tab", .key = "agent-restore", .kind = .{ .popup = .{ .values = &.{ "resume", "ask", "off" }, .labels = &.{ "Resume at once", "Type the command, wait", "Do nothing" } } }, .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "Teach Claude the meow command", .note = "Shows what it writes and asks first", .key = "skill-claude", .kind = .{ .action = "Set up…" }, .advanced = true },
    .{ .page = .agents, .card = "All agents", .title = "Teach Kiro the meow command", .note = "Shows what it writes and asks first", .key = "skill-kiro", .kind = .{ .action = "Set up…" }, .advanced = true },
    .{ .page = .agents, .card = "History", .title = "History opens on", .key = "history-scope", .kind = .{ .popup = .{ .values = &.{ "folder", "all" }, .labels = &.{ "This folder", "All folders" }, .seg = true } }, .advanced = true },
    .{ .page = .agents, .card = "History", .title = "Sort chats by", .key = "history-sort", .kind = .{ .popup = .{ .values = &.{ "updated", "created", "title", "starred" }, .labels = &.{ "Last updated", "Created", "Title", "Starred first" } } }, .advanced = true },
    .{ .page = .agents, .card = "History", .title = "Search inside chats", .note = "Reads the newest 300 chats", .key = "history-search-content", .kind = .toggle, .advanced = true },
    .{ .page = .agents, .card = "History", .title = "Search folders and ids too", .key = "history-search-extra", .kind = .toggle, .advanced = true },
    .{ .page = .agents, .card = "History", .title = "Rename inside Claude too", .note = "Types /rename while Claude is idle", .key = "history-rename-in-cli", .kind = .toggle, .advanced = true },
    .{ .page = .plugins, .card = "claude-multi", .title = "Use claude-multi", .note = "More than one Claude login, side by side", .key = "claude-multi", .kind = .toggle, .needs = "agent-enabled-claude", .hand = true },
    .{ .page = .plugins, .card = "Show", .title = "Login name on tabs", .note = "Only when you use more than one", .key = "account-chip", .kind = .toggle, .needs = "claude-multi", .hand = true },
    .{ .page = .plugins, .card = "Show", .title = "Mark borrowed logins", .note = "A login that belongs to someone else", .key = "borrowed-badge", .kind = .toggle, .needs = "claude-multi", .hand = true },
    .{ .page = .plugins, .card = "Show", .title = "Offer to move chats between logins", .note = "In the tab menu and in History", .key = "account-move", .kind = .toggle, .needs = "claude-multi", .hand = true },
    .{ .page = .plugins, .card = "claude-multi", .title = "Show “New Claude tab as”", .note = "In the New Tab menu", .key = "new-claude-as", .kind = .toggle, .needs = "claude-multi", .advanced = true, .hand = true },
    .{ .page = .plugins, .card = "claude-multi", .title = "A usage ring for every login", .note = "Off: yours only, the others show on hover", .key = "account-rings-all", .kind = .toggle, .needs = "claude-multi", .advanced = true, .hand = true },
    .{ .page = .plugins, .card = "claude-multi", .title = "Name the login everywhere", .note = "Also in the palette and the inbox, for logins found without claude-multi", .key = "account-everywhere", .kind = .toggle, .advanced = true, .hand = true },
    .{ .page = .phone, .title = "Set up the phone remote", .key = "remote-setup", .kind = .{ .action = "Continue setup" }, .hand = true },
    .{ .page = .phone, .card = "On this Mac", .title = "Phone remote", .note = "Off: nothing listens on this Mac", .key = "remote-enabled", .kind = .toggle },
    .{ .page = .phone, .card = "On this Mac", .title = "State", .key = "remote-status", .kind = .info, .hand = true },
    .{ .page = .phone, .card = "On this Mac", .title = "Pairing code", .note = "Good for two minutes and for one phone", .key = "remote-show-code", .kind = .{ .action = "Show code" }, .needs = "remote-enabled" },
    .{ .page = .phone, .card = "Safety", .title = "New phones are read-only", .note = "They can watch, not type", .key = "remote-readonly-default", .kind = .toggle },
    .{ .page = .phone, .card = "Safety", .title = "Ask on this Mac before a ! command", .key = "remote-mac-approval", .kind = .toggle },
    .{ .page = .phone, .card = "Safety", .title = "Forget a phone after", .key = "remote-max-days", .kind = .{ .slider = .{ .min = 1, .max = 90, .step = 1, .unit = " d" } } },
    .{ .page = .phone, .card = "Safety", .title = "Disconnect every phone", .note = "Forgets them all and turns the remote off", .key = "remote-kill", .kind = .{ .action = "Disconnect all" }, .needs = "remote-enabled" },
    .{ .page = .phone, .card = "Phone page", .title = "Forget an unused phone after", .key = "remote-idle-hours", .kind = .{ .slider = .{ .min = 1, .max = 72, .step = 1, .unit = " h" } }, .advanced = true },
    .{ .page = .phone, .card = "Phone page", .title = "Show command chips", .note = "Commands an agent suggests", .key = "remote-bang-chips", .kind = .toggle, .advanced = true },
    .{ .page = .phone, .card = "Phone page", .title = "Open local sites", .note = "Web servers your tabs started, on this Mac only", .key = "remote-proxy", .kind = .toggle, .advanced = true },
    .{ .page = .phone, .card = "Phone page", .title = "Show artifacts", .note = "A read-only list", .key = "remote-artifacts", .kind = .toggle, .advanced = true },
    .{ .page = .phone, .card = "Connection", .title = "Port", .note = "Empty uses 7681. A change restarts the server", .key = "remote-port", .kind = .text, .advanced = true },
    .{ .page = .phone, .card = "Connection", .title = "Run Tailscale from MeowTerm", .note = "Only when you press a button in the setup", .key = "remote-tailscale-run", .kind = .toggle, .advanced = true },
    .{ .page = .phone, .card = "Connection", .title = "Tailscale host name", .note = "Only if Tailscale does not tell MeowTerm", .key = "remote-host", .kind = .text, .advanced = true },
    .{ .page = .phone, .card = "Connection", .title = "Activity log", .note = "Logins, keys and decisions. Never tokens or prompts", .key = "remote-open-audit", .kind = .{ .action = "Show in Finder" }, .advanced = true },
    .{ .page = .notifications, .card = "When", .title = "An agent needs you: card", .key = "toasts", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "An agent needs you: Dock", .key = "notify-approval-bounce", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "An agent needs you: sound", .key = "notify-approval-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "An agent finishes: card", .key = "toast-finished", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "An agent finishes: Dock", .key = "notify-finished-bounce", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "An agent finishes: sound", .key = "notify-finished-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "A command finishes: card", .key = "command-card", .kind = .page, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "A command finishes: Dock", .key = "notify-command-bounce", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "A command finishes: sound", .key = "notify-command-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "A terminal sends a notification: card", .key = "notify-terminal-card", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "A terminal sends a notification: Dock", .key = "notify-alert-bounce", .kind = .toggle, .hand = true },
    .{ .page = .notifications, .card = "When", .title = "A terminal sends a notification: sound", .key = "notify-alert-sound", .kind = .{ .popup = .{ .values = &sounds, .labels = &sound_labels } }, .hand = true },
    .{ .page = .notifications, .card = "Quiet", .title = "Commands shorter than", .note = "No card for quick ones", .key = "command-banner-secs", .kind = .{ .slider = .{ .min = 10, .max = 300, .step = 10, .unit = " s" } } },
    .{ .page = .notifications, .card = "Send to a web address", .title = "Send to a web address", .note = "The state and the tab’s name only, at most one a minute for a tab", .key = "webhook-enabled", .kind = .toggle, .advanced = true },
    .{ .page = .notifications, .card = "Send to a web address", .title = "Address", .note = "Starts with https, for example from ntfy.sh", .key = "webhook-url", .kind = .text, .needs = "webhook-enabled", .advanced = true },
    .{ .page = .notifications, .card = "Send to a web address", .title = "When an agent needs you", .key = "webhook-needs", .kind = .toggle, .needs = "webhook-enabled", .advanced = true },
    .{ .page = .notifications, .card = "Send to a web address", .title = "When an agent finishes", .key = "webhook-done", .kind = .toggle, .needs = "webhook-enabled", .advanced = true },
    .{ .page = .notifications, .card = "List", .title = "Keep the last 50 events", .note = "In the bell’s list, until MeowTerm quits", .key = "notify-history", .kind = .toggle, .advanced = true },
    .{ .page = .shortcuts, .title = "Keyboard shortcuts", .key = "shortcuts", .kind = .page, .hand = true },
    .{ .page = .system, .card = "Permissions", .title = "Notifications", .note = "Tells you when an agent waits", .key = "perm-notifications", .kind = .page, .hand = true },
    .{ .page = .system, .card = "Permissions", .title = "Desktop, Documents, Downloads", .note = "macOS asks the first time a shell opens one", .key = "perm-folders", .kind = .page, .hand = true },
    .{ .page = .system, .card = "Permissions", .title = "Full Disk Access", .note = "Optional. Only for Mail, Safari data and protected folders", .key = "perm-disk", .kind = .page, .hand = true },
    .{ .page = .system, .card = "Memory guard", .title = "Hold back background work when memory is low", .note = "Terminals and agents never stop", .key = "memory-guard", .kind = .toggle },
    .{ .page = .system, .card = "Memory guard", .title = "Keep free", .key = "memory-floor-mb", .kind = .{ .popup = .{ .values = &.{ "0", "512", "1024", "2048", "4096" }, .labels = &.{ "Let macOS decide", "512 MB", "1 GB", "2 GB", "4 GB" } } }, .needs = "memory-guard" },
    .{ .page = .system, .card = "Now", .title = "Memory in use", .key = "memory-now", .kind = .page, .hand = true },
    .{ .page = .about, .title = "Version", .key = "update-check", .kind = .page, .hand = true },
    .{ .page = .about, .card = "Updates", .title = "Install updates", .note = "Signature is checked first", .key = "update-mode", .kind = .{ .popup = .{ .values = &.{ "automatic", "manual", "off" }, .labels = &.{ "Automatically", "Ask me", "Off" }, .seg = true } } },
    .{ .page = .about, .card = "Updates", .title = "Include pre-releases", .key = "update-prereleases", .kind = .toggle },
    .{ .page = .about, .card = "Project", .title = "Source code and issues", .key = "source", .kind = .page, .hand = true },
    .{ .page = .about, .card = "Project", .title = "Licences", .note = "MeowTerm, Ghostty (MIT) and others", .key = "licences", .kind = .page, .hand = true },
    .{ .page = .about, .card = "Project", .title = "Copy diagnostics", .note = "Version, macOS and settings. No chat text.", .key = "diagnostics", .kind = .page, .hand = true },
    .{ .page = .about, .card = "Project", .title = "Restore all settings", .key = "restore", .kind = .page, .hand = true },
};

/// A key that is still read from the config file but has no row: undo switches of past redesigns, keys a newer setting
/// replaced, and switches of looks that 0.9.0 took out, which are accepted and change nothing.
pub const FileKey = struct { key: []const u8, kind: Kind = .toggle };

pub const file_keys = [_]FileKey{
    .{ .key = "palette-state" },
    .{ .key = "welcome-checklist" },
    .{ .key = "welcome-card" },
    .{ .key = "welcome-animation" },
    .{ .key = "permissions-health" },
    .{ .key = "permissions-guide" },
    .{ .key = "palette-scopes" },
    .{ .key = "sidebar-theme", .kind = .{ .popup = .{ .values = &.{ "terminal", "system" }, .labels = &.{ "Terminal theme", "System" }, .seg = true } } },
    .{ .key = "sidebar-projects" },
    .{ .key = "sidebar-light-pill" },
    .{ .key = "brand-tiles" },
    .{ .key = "calm-window" },
    .{ .key = "calm-card" },
    .{ .key = "calm-title" },
    .{ .key = "calm-status-bar" },
    .{ .key = "calm-history" },
    .{ .key = "inline-rename" },
    .{ .key = "styled-menus" },
    .{ .key = "themed-controls" },
    .{ .key = "overlay-scrollers" },
    .{ .key = "compact-usage" },
    .{ .key = "tile-marks" },
    .{ .key = "quiet-divider" },
    .{ .key = "ink-default" },
    .{ .key = "status-bar" },
    .{ .key = "pane-caption-state" },
    .{ .key = "sidebar-subagent-dots" },
    .{ .key = "status-ports" },
    .{ .key = "status-branch" },
    .{ .key = "status-usage" },
    .{ .key = "status-battery" },
    .{ .key = "status-time" },
    .{ .key = "resize-mode" },
    .{ .key = "tab-mute" },
    .{ .key = "command-chip" },
    .{ .key = "popup-style", .kind = .{ .popup = .{ .values = &.{ "flat", "classic" }, .labels = &.{ "Flat", "Classic" }, .seg = true } } },
    .{ .key = "claude-multi-card" },
    .{ .key = "acct-entry-sidebar" },
    .{ .key = "acct-entry-tabstrip" },
    .{ .key = "acct-entry-agentbar" },
    .{ .key = "acct-entry-history" },
    .{ .key = "plugin-sheet" },
    .{ .key = "plugin-groups" },
    .{ .key = "plugin-missing-chip" },
    .{ .key = "plugins-tab" },
    .{ .key = "agent-bar-merged" },
    .{ .key = "agent-sidebar-detail" },
    .{ .key = "agent-row-compact" },
    .{ .key = "history-two-line" },
    .{ .key = "history-wide" },
    .{ .key = "history-group-sort" },
    .{ .key = "history-chip-counts" },
    .{ .key = "history-time-tip" },
    .{ .key = "history-state-detail" },
    .{ .key = "history-hover-actions" },
    .{ .key = "theme-follow-system" },
    .{ .key = "theme-light", .kind = .text },
    .{ .key = "theme-dark", .kind = .text },
    .{ .key = "sidebar-collapsed" },
    .{ .key = "sidebar-compact" },
    .{ .key = "sidebar-state-bar" },
    .{ .key = "calm-rows" },
    .{ .key = "calm-agent-bar" },
    .{ .key = "update-interval", .kind = .{ .popup = .{ .values = &.{ "1", "6", "12", "24" }, .labels = &.{ "Hour", "6 hours", "12 hours", "Day" } } } },
    .{ .key = "account-switch" },
    .{ .key = "remote-chip" },
    .{ .key = "agent-bar-meters" },
};

/// The rows the card builder places on `page`: the plain ones or the advanced ones, in table order.
pub fn rowsOf(page: Page, advanced: bool, out: []usize) []usize {
    var n: usize = 0;
    for (items, 0..) |it, i| if (it.page == page and it.advanced == advanced and !it.hand and n < out.len) {
        out[n] = i;
        n += 1;
    };
    return out[0..n];
}

/// How many rows sit in the page's Advanced group.
pub fn advancedCount(page: Page) usize {
    var n: usize = 0;
    for (items) |it| if (it.page == page and it.advanced) {
        n += 1;
    };
    return n;
}

pub fn indexOf(key: []const u8) ?usize {
    for (items, 0..) |it, i| if (std.mem.eql(u8, it.key, key)) return i;
    return null;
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
    if (eql(u8, key, "sidebar-rows")) return config.dashName(cfg.sidebar_rows);
    if (eql(u8, key, "tab-state")) return config.dashName(cfg.tab_state);
    if (eql(u8, key, "tab-needs")) return config.dashName(cfg.tab_needs);
    if (eql(u8, key, "tab-open")) return config.dashName(cfg.tab_open);
    if (eql(u8, key, "agent-bar-size")) return config.dashName(cfg.agent_bar_size);
    if (eql(u8, key, "theme-mode")) return config.dashName(cfg.theme_mode);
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
    if (eql(u8, key, "notify-command-sound")) return soundStr(if (cfg.notify_command_sound_set) cfg.notify_command_sound else cfg.notify_finished_sound);
    if (eql(u8, key, "notify-command-bounce")) return boolStr(cfg.notify_command_bounce orelse cfg.notify_finished_bounce);
    if (eql(u8, key, "toast-finished")) return boolStr(cfg.toast_finished orelse cfg.toasts);
    if (eql(u8, key, "notify-terminal-card")) return boolStr(cfg.notify_terminal_card);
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

var defaults: ?config.Config = null;

/// What `key` means when the file does not name it, in the words of the file. Read from an empty config, so a changed
/// default needs no second table.
pub fn defaultOf(key: []const u8, buf: []u8) []const u8 {
    if (defaults == null) defaults = config.parse(std.heap.c_allocator, "") catch return "";
    return valueOf(&defaults.?, key, buf);
}

/// Whether a row can differ from a default at all.
pub fn hasDefault(it: Item) bool {
    return switch (it.kind) {
        .action, .info, .page => false,
        else => true,
    };
}

/// Whether the current value `cur` (as `valueOf` gives it) differs from the item's default.
pub fn isChanged(it: Item, cur: []const u8) bool {
    var b: [64]u8 = undefined;
    return hasDefault(it) and !std.mem.eql(u8, std.mem.trim(u8, cur, " "), defaultOf(it.key, &b));
}

/// Rows of `page` whose value in `cfg` differs from the default.
pub fn changedCount(cfg: *const config.Config, page: Page) usize {
    var n: usize = 0;
    for (items) |it| {
        if (it.page != page) continue;
        var b: [600]u8 = undefined;
        if (isChanged(it, valueOf(cfg, it.key, &b))) n += 1;
    }
    return n;
}

/// The value a changed row had by default, in the words of its control: "220 pt", "Sidebar", "On".
pub fn defaultLabel(it: Item, buf: []u8) []const u8 {
    var b: [64]u8 = undefined;
    const d = defaultOf(it.key, &b);
    return switch (it.kind) {
        .toggle => if (std.mem.eql(u8, d, "true")) "on" else "off",
        .popup => |p| p.labels[popupIndex(p.values, d)],
        .slider => |k| std.fmt.bufPrint(buf, "{s}{s}", .{ d, k.unit }) catch "",
        else => if (d.len == 0) "empty" else std.fmt.bufPrint(buf, "{s}", .{d}) catch "",
    };
}

/// Case-insensitive substring search over a row's title, note, group, page and key; an empty query matches nothing.
pub fn matches(it: Item, query: []const u8) bool {
    const q = std.mem.trim(u8, query, " ");
    if (q.len == 0) return false;
    for ([_][]const u8{ it.title, it.note, it.card, it.key, it.page.title() }) |h| {
        if (std.ascii.findIgnoreCase(h, q) != null) return true;
    }
    if (it.kind == .popup) for (it.kind.popup.labels) |l| if (std.ascii.findIgnoreCase(l, q) != null) return true;
    return false;
}

/// The rows that match `query`, in page order. A row whose title matches comes before the others of its page.
pub fn search(query: []const u8, out: []usize) []usize {
    const q = std.mem.trim(u8, query, " ");
    var n: usize = 0;
    for (pages) |pg| for ([_]bool{ true, false }) |by_title| for (items, 0..) |it, i| {
        if (it.page != pg or !matches(it, q) or n >= out.len) continue;
        if ((std.ascii.findIgnoreCase(it.title, q) != null) != by_title) continue;
        out[n] = i;
        n += 1;
    };
    return out[0..n];
}

test "search finds rows by title, note, group and choice, on their own page, title hits first" {
    var out: [items.len]usize = undefined;
    const hits = search("REOPEN tabs", &out);
    try std.testing.expectEqual(@as(usize, 1), hits.len);
    try std.testing.expectEqualStrings("restore-session", items[hits[0]].key);
    try std.testing.expectEqual(Page.general, items[hits[0]].page);
    const many = search("sidebar", &out);
    try std.testing.expect(many.len > 3);
    for (many[1..], many[0 .. many.len - 1]) |b, a| try std.testing.expect(@backingInt(items[a].page) <= @backingInt(items[b].page));
    try std.testing.expectEqual(@as(usize, 0), search("zzz", &out).len);
    try std.testing.expectEqual(@as(usize, 0), search("  ", &out).len);
    try std.testing.expect(matches(items[indexOf("tab-open").?], "underline"));
}

/// The updater's state changed: is the About page built again? Not while a search covers it (its signature would stay
/// old and every later notification would rebuild the search results); clearing the search builds the page again.
pub fn updatesRebuildWanted(on_about: bool, search_open: bool, sig_changed: bool) bool {
    return on_about and !search_open and sig_changed;
}

test "the About page is not rebuilt behind an open search" {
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

/// The config text with every key of this window and of the file-only list removed, so the theme, `resources-dir`, the
/// app icon and the user's `keybind` lines stay (comments and other lines too). Caller frees.
pub fn restoreDefaults(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var cur = try gpa.dupe(u8, text);
    errdefer gpa.free(cur);
    const drop = struct {
        fn f(g: std.mem.Allocator, c: *[]u8, k: []const u8) !void {
            const next = try config.setKey(g, c.*, k, null);
            g.free(c.*);
            c.* = next;
        }
    }.f;
    for (items) |it| if (hasDefault(it) and !std.mem.eql(u8, it.key, "claude-logins")) try drop(gpa, &cur, it.key);
    // The theme and the logins stay, as the question says.
    for (file_keys) |k| if (!std.mem.startsWith(u8, k.key, "theme-")) try drop(gpa, &cur, k.key);
    // Keys that are older spellings of owned ones.
    for ([_][]const u8{ "notify-sound", "notify-dock-bounce" }) |k| try drop(gpa, &cur, k);
    const out = try config.setKey(gpa, cur, "theme-mode", "system");
    gpa.free(cur);
    return out;
}

pub const restore_text = .{
    .title = "Restore all settings?",
    .body = "Every page goes back to MeowTerm’s own values. Light or dark follows macOS again. Your colour theme, app icon, shortcuts, tab names and logins stay. This cannot be undone.",
    .button = "Restore all",
};

// Copy diagnostics

/// `text` with the home folder written as ~ and every email masked, appended to `out`.
pub fn redact(gpa: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8, home: []const u8) !void {
    var i: usize = 0;
    while (i < text.len) {
        if (home.len > 1 and std.mem.startsWith(u8, text[i..], home) and (i + home.len == text.len or !nameByte(text[i + home.len]))) {
            try out.append(gpa, '~');
            i += home.len;
            continue;
        }
        if (isWord(text[i])) {
            var j = i;
            while (j < text.len and isWord(text[j])) j += 1;
            const word = text[i..j];
            const at = std.mem.indexOfScalar(u8, word, '@');
            if (at != null and at.? > 0 and at.? + 1 < word.len) try out.appendSlice(gpa, "(email)") else {
                // A path keeps being read piece by piece, so a home folder in its middle is still found.
                try out.append(gpa, text[i]);
                i += 1;
                continue;
            }
            i = j;
            continue;
        }
        try out.append(gpa, text[i]);
        i += 1;
    }
}

/// Can go on a folder's name: `/Users/john` is not in `/Users/jo`, but the home folder before a comma or a quote is.
fn nameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c >= 0x80 or c == '_' or c == '-';
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c >= 0x80 or std.mem.indexOfScalar(u8, "@._%+-", c) != null;
}

/// The text of Copy diagnostics: version, macOS and the settings that differ from the defaults. A value the user typed
/// (a model, flags, an address, a folder) is only said to be set, since it can hold a name or a secret.
pub fn diagnostics(gpa: std.mem.Allocator, cfg: *const config.Config, version: []const u8, macos: []const u8, zoom_percent: u32, home: []const u8) ![]u8 {
    var raw: std.ArrayList(u8) = .empty;
    defer raw.deinit(gpa);
    try raw.print(gpa, "MeowTerm {s}\nmacOS {s}\nInterface size {d}%\nTheme {s}\n", .{ version, macos, zoom_percent, cfg.theme orelse "default" });
    var changed: usize = 0;
    for (items) |it| {
        var b: [600]u8 = undefined;
        const v = valueOf(cfg, it.key, &b);
        if (!isChanged(it, v)) continue;
        if (changed == 0) try raw.appendSlice(gpa, "\nChanged settings\n");
        changed += 1;
        try raw.print(gpa, "{s} = {s}\n", .{ it.key, if (it.kind == .text or it.kind == .folder) (if (v.len == 0) "(empty)" else "(set)") else v });
    }
    if (changed == 0) try raw.appendSlice(gpa, "\nEvery setting has its default value.\n");
    if (cfg.diags.len > 0) try raw.print(gpa, "\n{d} line(s) of the config file could not be read.\n", .{cfg.diags.len});
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try redact(gpa, &out, raw.items, home);
    return out.toOwnedSlice(gpa);
}

test "diagnostics hold no home path, no email and nothing the user typed" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try redact(gpa, &out, "/Users/jo/code and /Users/jo, not /Users/john; jo.do+x@example.com, a@ b", "/Users/jo");
    try std.testing.expectEqualStrings("~/code and ~, not /Users/john; (email), a@ b", out.items);
    var cfg = try config.parse(gpa, "webhook-url = https://ntfy.sh/secret-topic\ndefault-folder = /Users/jo/code\nsidebar-width = 300\ntheme = jo@example.com\n");
    defer cfg.deinit();
    const text = try diagnostics(gpa, &cfg, "0.9.0", "27.0", 100, "/Users/jo");
    defer gpa.free(text);
    for ([_][]const u8{ "secret-topic", "/Users/jo", "example.com" }) |bad| try std.testing.expect(std.mem.indexOf(u8, text, bad) == null);
    try std.testing.expect(std.mem.indexOf(u8, text, "sidebar-width = 300\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "webhook-url = (set)\n") != null);
    try std.testing.expect(std.mem.startsWith(u8, text, "MeowTerm 0.9.0\nmacOS 27.0\n"));
}

test "eleven pages in the agreed order, each key once, advanced rows last" {
    try std.testing.expectEqual(@as(usize, 11), pages.len);
    const names = [_][]const u8{ "Appearance", "Customizability", "General", "Tabs & sidebar", "Agents", "Plugins", "Phone remote", "Notifications", "Shortcuts", "Permissions & system", "About" };
    for (pages, names) |p, n| {
        try std.testing.expectEqualStrings(n, p.title());
        try std.testing.expect(p.symbol().len > 0 and (p == .about or p.summary().len > 0));
        var found = false;
        for (items) |it| found = found or it.page == p;
        try std.testing.expect(found);
    }
    for (items, 0..) |a, i| {
        for (items[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a.key, b.key));
        for (file_keys) |f| try std.testing.expect(!std.mem.eql(u8, a.key, f.key));
        if (a.needs.len > 0) try std.testing.expect(indexOf(a.needs) != null);
    }
    for (pages) |p| {
        var seen = false;
        for (items) |it| if (it.page == p) {
            if (it.advanced) seen = true else try std.testing.expect(!seen);
        };
    }
}

test "no row names a finding, a key or a past redesign" {
    for (items) |it| for ([_][]const u8{ it.title, it.note, it.card }) |t| {
        // "R1: ", "H2: ", "V: "
        if (std.mem.indexOf(u8, t, ": ")) |at| {
            var up = at > 0 and at <= 2;
            for (t[0..at]) |c| up = up and (std.ascii.isUpper(c) or std.ascii.isDigit(c));
            try std.testing.expect(!up);
        }
        for ([_][]const u8{ "Calm", "calm-", "acct-entry", "MeowTerm Dev" }) |w| try std.testing.expect(std.mem.indexOf(u8, t, w) == null);
    };
}

test "changed marker compares with the default the config itself has" {
    const gpa = std.testing.allocator;
    var cfg = try config.parse(gpa, "");
    defer cfg.deinit();
    for (pages) |p| try std.testing.expectEqual(@as(usize, 0), changedCount(&cfg, p));
    var c2 = try config.parse(gpa, "sidebar-width = 300\ntab-open = joined\ntab-needs = edge\n");
    defer c2.deinit();
    try std.testing.expectEqual(@as(usize, 1), changedCount(&c2, .tabs));
    try std.testing.expectEqual(@as(usize, 2), changedCount(&c2, .custom));
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("220 pt", defaultLabel(items[indexOf("sidebar-width").?], &b));
    try std.testing.expectEqualStrings("Raised pill", defaultLabel(items[indexOf("tab-open").?], &b));
    try std.testing.expect(!isChanged(items[indexOf("open-log-folder").?], "anything"));
}

test "every value a control or a file-only key can hold parses without a diagnostic and reads back" {
    for (items) |it| try roundKind(it.key, it.kind);
    for (file_keys) |k| try roundKind(k.key, k.kind);
}

fn roundKind(key: []const u8, kind: Kind) !void {
    const gpa = std.testing.allocator;
    var buf: [600]u8 = undefined;
    switch (kind) {
        .toggle => for (bool_values) |v| try roundTrip(gpa, key, v, &buf),
        .folder => try roundTrip(gpa, key, "~/Developer", &buf),
        .text => try roundTrip(gpa, key, if (std.mem.eql(u8, key, "webhook-url")) "https://example.com/t" else if (std.mem.eql(u8, key, "remote-port")) "7700" else "name-1", &buf),
        .action, .info, .page => {},
        .popup => |p| {
            try std.testing.expectEqual(p.values.len, p.labels.len);
            if (p.seg) try std.testing.expect(p.values.len >= 2 and p.values.len <= 3);
            for (p.values) |v| try roundTrip(gpa, key, v, &buf);
        },
        .slider => |k| for ([_]f64{ k.min, (k.min + k.max) / 2, k.max }) |v| {
            var b: [32]u8 = undefined;
            try roundTrip(gpa, key, sliderValue(k, v, &b), &buf);
        },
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
    const w = items[indexOf("sidebar-width").?].kind.slider;
    try std.testing.expectEqualStrings("220", sliderValue(w, 223, &b));
    try std.testing.expectEqualStrings("160", sliderValue(w, 10, &b));
    try std.testing.expectEqualStrings("360", sliderValue(w, 999, &b));
    const p = items[indexOf("panel-height").?].kind.slider;
    try std.testing.expectEqualStrings("0", sliderValue(p, 100, &b));
    try std.testing.expectEqualStrings("120", sliderValue(p, 120, &b));
    try std.testing.expectEqualStrings("300", sliderValue(p, 305, &b));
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

test "Restore all settings removes owned keys and keeps the theme, bindings and comments" {
    const gpa = std.testing.allocator;
    const text = "# mine\ntheme = Nord\nsidebar-width = 300\nnotify-sound = Pop\nkeybind = cmd+y=new_tab\ntab-title = cwd\nfont-family = Menlo\ncalm-rows = false\ntab-open = joined\ndefault-folder = ~/Developer\n";
    const out = try restoreDefaults(gpa, text);
    defer gpa.free(out);
    try std.testing.expectEqualStrings("# mine\ntheme = Nord\nkeybind = cmd+y=new_tab\ntheme-mode = system\n", out);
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
