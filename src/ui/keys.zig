//! MeowTerm's key table, consulted before Ghostty's bindings (DESIGN section 6). It holds only
//! MeowTerm actions; everything else falls through to Ghostty and then to text. The table is the
//! built-in defaults plus the `keybind` lines of the MeowTerm config (`rebuild`).
const std = @import("std");

pub const Action = union(enum) {
    quit,
    copy,
    paste,
    new_tab,
    close_pane,
    reopen_tab,
    new_window,
    close_window,
    next_tab,
    prev_tab,
    goto_tab: u8,
    move_tab_up,
    move_tab_down,
    toggle_sidebar,
    collapse_sidebar,
    rename_tab,
    new_group,
    // Phase 3. Appended so the menu tag codes of the older actions stay the same.
    close_tab,
    open_themes,
    reload_config,
    // Phase 4. Appended for the same reason.
    /// Keyboard focus to the sidebar: Up and Down move between tabs, Return or Escape goes back.
    focus_sidebar,
    /// Keyboard focus back to the active terminal.
    focus_pane,
    open_folder,
    toggle_panel,
    new_panel_shell,
    rename_panel_shell,
    /// A key that was freed by a rebind. It is consumed so that Ghostty's own default for the same
    /// key (cmd+t is new_tab there too) does not bring the old binding back.
    none,
    // Look phase. Appended after `none` so older menu tag codes stay the same.
    open_settings,
    zoom_in,
    zoom_out,
    zoom_reset,
    open_welcome,
    // Agent phase.
    history_toggle,
    stop_agent,
    reload_agent,
    stay_awake,
    // Phase 6: files (R5) and boards (R6). Appended so the menu tag codes of the older actions stay the same.
    quick_open,
    go_to_line,
    save,
    save_all,
    toggle_auto_save,
    toggle_comment,
    new_board,
    split_tile_right,
    split_tile_down,
    zoom_tile,
    tile_to_tab,
    focus_tile_up,
    focus_tile_down,
    focus_tile_left,
    focus_tile_right,
    // Fix round B. Appended so the menu tag codes of the older actions stay the same.
    find_open,
    find_replace,
    find_next,
    find_prev,
    find_selection,
    // Fix round C: board layout.
    board_undo,
    board_redo,
    density_up,
    density_down,
    swap_tile_up,
    swap_tile_down,
    swap_tile_left,
    swap_tile_right,
    boundary_up,
    boundary_down,
    boundary_left,
    boundary_right,
    section_boundary_up,
    section_boundary_down,
    section_boundary_left,
    section_boundary_right,
    fold_region,
    unfold_region,
    // Fix round E: editor commands. In the Edit menu only, so the terminal keeps ⌥↑ and ⌥↓.
    shift_lines_right,
    shift_lines_left,
    select_line,
    delete_lines,
    move_lines_up,
    move_lines_down,
    copy_lines_up,
    copy_lines_down,
    toggle_wrap,
    // Fix round I: The reference design's ⇧⌘V flips a renderer's Preview and Source.
    toggle_source,
    // Phase 1 (agent signals): appended so the older menu tag codes stay the same.
    jump_waiting,
    close_idle_agents,
    // Phase 2 (find and move): appended so the older menu tag codes stay the same.
    command_palette,
    toggle_pin,
    open_notifications,
    open_agents_inbox,
    // Phase 3 (launch and context): appended so the older menu tag codes stay the same.
    send_selection,
    // Phase 4 (polish): appended so the older menu tag codes stay the same.
    save_preset,
    // Updates: appended so the older menu tag codes stay the same.
    check_updates,
    // First-run welcome: appended so the older menu tag codes stay the same.
    open_agent_welcome,
    // Usage window: appended so the older menu tag codes stay the same.
    open_usage,
    // Round 2 UI picks: appended so the older menu tag codes stay the same.
    resize_mode,
    prompt_prev,
    prompt_next,
    mute_tab,
    install_agent_skill,
};

pub const MOD_SHIFT: u64 = 1 << 17;
pub const MOD_CTRL: u64 = 1 << 18;
pub const MOD_ALT: u64 = 1 << 19;
pub const MOD_CMD: u64 = 1 << 20;
const MODS = MOD_SHIFT | MOD_CTRL | MOD_ALT | MOD_CMD;

pub const Trigger = struct {
    mods: u64,
    buf: [8]u8 = @splat(0),
    len: u8 = 0,

    pub fn make(mods: u64, k: []const u8) Trigger {
        var t = Trigger{ .mods = mods, .len = @intCast(k.len) };
        @memcpy(t.buf[0..k.len], k);
        return t;
    }

    pub fn key(self: *const Trigger) []const u8 {
        return self.buf[0..self.len];
    }

    fn same(a: Trigger, b: Trigger) bool {
        return a.mods == b.mods and std.ascii.eqlIgnoreCase(a.key(), b.key());
    }
};

pub const Entry = struct { trigger: Trigger, action: Action };

pub const Bind = union(enum) {
    /// Drop every default binding.
    clear,
    /// Drop the binding of one trigger; the key then goes on to Ghostty and text.
    unbind: Trigger,
    set: Entry,
};

const Default = struct { mods: u64, key: []const u8, action: Action };

const defaults = blk: {
    const fixed = [_]Default{
        .{ .mods = MOD_CMD, .key = "q", .action = .quit },
        .{ .mods = MOD_CMD, .key = "c", .action = .copy },
        .{ .mods = MOD_CMD, .key = "v", .action = .paste },
        .{ .mods = MOD_CMD, .key = "t", .action = .new_tab },
        .{ .mods = MOD_CMD, .key = "w", .action = .close_pane },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "t", .action = .reopen_tab },
        .{ .mods = MOD_CMD, .key = "n", .action = .new_window },
        // The reference design's "New Window" is Opt+Cmd+1 and opens the Welcome window.
        .{ .mods = MOD_CMD | MOD_ALT, .key = "1", .action = .open_welcome },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "w", .action = .close_window },
        .{ .mods = MOD_CTRL, .key = "\t", .action = .next_tab },
        .{ .mods = MOD_CTRL | MOD_SHIFT, .key = "\t", .action = .prev_tab },
        .{ .mods = MOD_CTRL | MOD_SHIFT, .key = "\x19", .action = .prev_tab },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "]", .action = .next_tab },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "[", .action = .prev_tab },
        .{ .mods = MOD_CTRL | MOD_SHIFT, .key = "\u{F72D}", .action = .move_tab_down }, // page down
        .{ .mods = MOD_CTRL | MOD_SHIFT, .key = "\u{F72C}", .action = .move_tab_up }, // page up
        .{ .mods = MOD_CMD, .key = "\\", .action = .toggle_sidebar },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "\\", .action = .collapse_sidebar },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "r", .action = .rename_tab },
        // the reference design opens Settings with Opt+Cmd+,; Cmd+, stays as the usual macOS key.
        .{ .mods = MOD_CMD | MOD_ALT, .key = ",", .action = .open_settings },
        .{ .mods = MOD_CMD, .key = ",", .action = .open_settings },
        .{ .mods = MOD_CMD, .key = "=", .action = .zoom_in },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "=", .action = .zoom_in }, // Cmd++ on a US keyboard
        .{ .mods = MOD_CMD, .key = "-", .action = .zoom_out },
        .{ .mods = MOD_CMD, .key = "0", .action = .zoom_reset },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = ",", .action = .reload_config },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "h", .action = .history_toggle },
        .{ .mods = MOD_CMD, .key = ".", .action = .stop_agent },
        .{ .mods = MOD_CMD, .key = "r", .action = .reload_agent },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "a", .action = .stay_awake },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "r", .action = .resize_mode },
        .{ .mods = MOD_CMD, .key = "\u{F700}", .action = .prompt_prev },
        .{ .mods = MOD_CMD, .key = "\u{F701}", .action = .prompt_next },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "u", .action = .jump_waiting },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "u", .action = .open_agents_inbox },
        .{ .mods = MOD_CMD, .key = "k", .action = .command_palette },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "\r", .action = .send_selection },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "p", .action = .toggle_pin },
        .{ .mods = MOD_CMD, .key = "o", .action = .open_folder },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "e", .action = .focus_sidebar },
        .{ .mods = MOD_CMD, .key = "p", .action = .quick_open },
        .{ .mods = MOD_CTRL, .key = "g", .action = .go_to_line },
        .{ .mods = MOD_CMD, .key = "s", .action = .save },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "s", .action = .save_all },
        .{ .mods = MOD_CMD, .key = "/", .action = .toggle_comment },
        // The reference design's editor keys (`CodeEditor.shortcut`). Only a text editor takes them (`isEditorAction`).
        .{ .mods = MOD_CMD, .key = "]", .action = .shift_lines_right },
        .{ .mods = MOD_CMD, .key = "[", .action = .shift_lines_left },
        .{ .mods = MOD_CMD, .key = "l", .action = .select_line },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "k", .action = .delete_lines },
        .{ .mods = MOD_ALT, .key = "\u{F700}", .action = .move_lines_up },
        .{ .mods = MOD_ALT, .key = "\u{F701}", .action = .move_lines_down },
        .{ .mods = MOD_ALT | MOD_SHIFT, .key = "\u{F700}", .action = .copy_lines_up },
        .{ .mods = MOD_ALT | MOD_SHIFT, .key = "\u{F701}", .action = .copy_lines_down },
        .{ .mods = MOD_ALT, .key = "z", .action = .toggle_wrap },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "v", .action = .toggle_source },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "b", .action = .new_board },
        // the reference design splits a tile with ⌘\; here that key hides the sidebar, so the split takes ⌥⌘\.
        .{ .mods = MOD_CMD | MOD_ALT, .key = "\\", .action = .split_tile_right },
        .{ .mods = MOD_CMD | MOD_ALT | MOD_SHIFT, .key = "\\", .action = .split_tile_down },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "\r", .action = .zoom_tile },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "t", .action = .tile_to_tab },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "\u{F700}", .action = .focus_tile_up },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "\u{F701}", .action = .focus_tile_down },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "\u{F702}", .action = .focus_tile_left },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "\u{F703}", .action = .focus_tile_right },
        .{ .mods = MOD_CMD, .key = "z", .action = .board_undo },
        .{ .mods = MOD_CMD | MOD_SHIFT, .key = "z", .action = .board_redo },
        .{ .mods = MOD_CTRL | MOD_CMD, .key = "=", .action = .density_up },
        .{ .mods = MOD_CTRL | MOD_CMD, .key = "-", .action = .density_down },
        .{ .mods = MOD_CMD | MOD_ALT | MOD_SHIFT, .key = "\u{F700}", .action = .swap_tile_up },
        .{ .mods = MOD_CTRL | MOD_CMD, .key = "\u{F700}", .action = .boundary_up },
        .{ .mods = MOD_CTRL | MOD_CMD | MOD_SHIFT, .key = "\u{F700}", .action = .section_boundary_up },
        .{ .mods = MOD_CMD | MOD_ALT | MOD_SHIFT, .key = "\u{F701}", .action = .swap_tile_down },
        .{ .mods = MOD_CTRL | MOD_CMD, .key = "\u{F701}", .action = .boundary_down },
        .{ .mods = MOD_CTRL | MOD_CMD | MOD_SHIFT, .key = "\u{F701}", .action = .section_boundary_down },
        .{ .mods = MOD_CMD | MOD_ALT | MOD_SHIFT, .key = "\u{F702}", .action = .swap_tile_left },
        .{ .mods = MOD_CTRL | MOD_CMD, .key = "\u{F702}", .action = .boundary_left },
        .{ .mods = MOD_CTRL | MOD_CMD | MOD_SHIFT, .key = "\u{F702}", .action = .section_boundary_left },
        .{ .mods = MOD_CMD | MOD_ALT | MOD_SHIFT, .key = "\u{F703}", .action = .swap_tile_right },
        .{ .mods = MOD_CTRL | MOD_CMD, .key = "\u{F703}", .action = .boundary_right },
        .{ .mods = MOD_CTRL | MOD_CMD | MOD_SHIFT, .key = "\u{F703}", .action = .section_boundary_right },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "[", .action = .fold_region },
        .{ .mods = MOD_CMD | MOD_ALT, .key = "]", .action = .unfold_region },
        .{ .mods = MOD_CTRL, .key = "`", .action = .toggle_panel },
        .{ .mods = MOD_CTRL | MOD_SHIFT, .key = "`", .action = .new_panel_shell },
    };
    var all: [fixed.len + 9]Default = undefined;
    for (fixed, 0..) |e, i| all[i] = e;
    for (0..9) |n| all[fixed.len + n] = .{ .mods = MOD_CMD, .key = &[_]u8{'1' + @as(u8, @intCast(n))}, .action = .{ .goto_tab = @intCast(n + 1) } };
    break :blk all;
};

// shortcut: a fixed table of 256 entries; a config that binds more is cut off with a diagnostic.
const max_entries = 256;
var table: [max_entries]Entry = undefined;
var count: usize = 0;
var ready = false;

fn ensure() void {
    if (!ready) rebuild(&.{});
}

/// Defaults first, then the user's binds in file order.
/// Rebinding an action frees the keys it had; those keys stay dead (`.none`) because Ghostty's own
/// default binding for the same key would otherwise bring the old behaviour back.
pub fn rebuild(user: []const Bind) void {
    ready = true;
    count = 0;
    for (defaults) |d| {
        table[count] = .{ .trigger = Trigger.make(d.mods, d.key), .action = d.action };
        count += 1;
    }
    var touched: [64]Action = undefined;
    var nt: usize = 0;
    for (user) |b| switch (b) {
        .clear => count = 0,
        .unbind => |t| remove(t),
        .set => |e| {
            var seen = false;
            for (touched[0..nt]) |a| seen = seen or std.meta.eql(a, e.action);
            if (!seen and nt < touched.len) {
                touched[nt] = e.action;
                nt += 1;
                for (table[0..count]) |*x| if (std.meta.eql(x.action, e.action)) {
                    x.action = .none;
                };
            }
            remove(e.trigger);
            if (count < max_entries) {
                table[count] = e;
                count += 1;
            }
        },
    };
}

fn remove(t: Trigger) void {
    var i: usize = 0;
    while (i < count) {
        if (table[i].trigger.same(t)) {
            table[i] = table[count - 1];
            count -= 1;
        } else i += 1;
    }
}

/// The US-layout key under a shifted symbol: `charactersIgnoringModifiers` keeps Shift applied.
fn unshift(ch: u8) u8 {
    const from = "{}|<>?:\"~_+!@#$%^&*()";
    const to = "[]\\,./;'`-=1234567890";
    // The digits row: ! is 1, @ is 2, and so on.
    const i = std.mem.indexOfScalar(u8, from, ch) orelse return ch;
    return to[i];
}

/// The character Shift produces on a US layout, for a menu key equivalent that carries Shift.
pub fn shifted(ch: u8) u8 {
    if (std.ascii.isAlphabetic(ch)) return std.ascii.toUpper(ch);
    const from = "[]\\,./;'`-=1234567890";
    const to = "{}|<>?:\"~_+!@#$%^&*()";
    return if (std.mem.indexOfScalar(u8, from, ch)) |i| to[i] else ch;
}

/// `chars` is charactersIgnoringModifiers, `flags` the NSEvent modifierFlags.
/// The editor commands: a terminal in front lets their keys through to the shell.
pub fn isEditorAction(a: Action) bool {
    return switch (a) {
        .shift_lines_right, .shift_lines_left, .select_line, .delete_lines, .move_lines_up, .move_lines_down, .copy_lines_up, .copy_lines_down, .toggle_wrap => true,
        else => false,
    };
}

pub fn lookup(flags: u64, chars: []const u8) ?Action {
    ensure();
    const mods = flags & MODS;
    var one: [1]u8 = undefined;
    var alt: []const u8 = chars;
    if (mods & MOD_SHIFT != 0 and chars.len == 1) {
        one[0] = unshift(chars[0]);
        alt = &one;
    }
    for (table[0..count]) |*e| {
        if (mods != e.trigger.mods) continue;
        if (std.ascii.eqlIgnoreCase(chars, e.trigger.key()) or std.ascii.eqlIgnoreCase(alt, e.trigger.key())) return e.action;
    }
    return null;
}

/// The first trigger bound to `action`, for the menu's key equivalent. Null when none is.
pub fn triggerFor(action: Action) ?Trigger {
    ensure();
    for (table[0..count]) |e| if (std.meta.eql(e.action, action)) return e.trigger;
    return null;
}

/// Every live binding, for the Shortcuts page.
pub fn entries() []const Entry {
    ensure();
    return table[0..count];
}

/// True when the binding is one of the built-in defaults, false when the config added it.
pub fn isDefault(e: Entry) bool {
    for (defaults) |d| {
        if (d.mods == e.trigger.mods and std.ascii.eqlIgnoreCase(d.key, e.trigger.key()) and std.meta.eql(d.action, e.action)) return true;
    }
    return false;
}

/// The menu title of an action, as the Shortcuts page lists it.
pub fn actionTitle(a: Action, buf: []u8) []const u8 {
    return switch (a) {
        .quit => "Quit MeowTerm",
        .copy => "Copy",
        .paste => "Paste",
        .new_tab => "New Tab",
        .close_pane => "Close Tab",
        .reopen_tab => "Reopen Closed Tab",
        .new_window => "New Terminal Window",
        .close_window => "Close Window",
        .next_tab => "Show Next Tab",
        .prev_tab => "Show Previous Tab",
        .goto_tab => |n| std.fmt.bufPrint(buf, "Go to Tab {d}", .{n}) catch "Go to Tab",
        .move_tab_up => "Move Tab Left",
        .move_tab_down => "Move Tab Right",
        .toggle_sidebar => "Toggle Sidebar",
        .collapse_sidebar => "Collapse Sidebar",
        .rename_tab => "Rename Tab",
        .new_group => "New Group",
        .close_tab => "Close Tab",
        .open_themes => "Themes",
        .reload_config => "Reload Configuration",
        .focus_sidebar => "Focus Sidebar",
        .focus_pane => "Focus Terminal",
        .open_folder => "Open Folder",
        .toggle_panel => "Show or Hide Terminal",
        .new_panel_shell => "New Terminal",
        .rename_panel_shell => "Rename Terminal",
        .open_settings => "Settings",
        .zoom_in => "Zoom In",
        .zoom_out => "Zoom Out",
        .zoom_reset => "Actual Size",
        .open_welcome => "New Window",
        .history_toggle => "History",
        .stop_agent => "Stop Agent",
        .reload_agent => "Reload Tab",
        .stay_awake => "Stay Awake",
        .jump_waiting => "Go to Waiting Agent",
        .close_idle_agents => "Close Idle Agents",
        .command_palette => "Command Palette",
        .toggle_pin => "Pin or Unpin Tab",
        .open_notifications => "Notifications",
        .open_agents_inbox => "Agents Inbox",
        .open_usage => "Usage\u{2026}",
        .resize_mode => "Resize Panes",
        .prompt_prev => "Jump to Previous Prompt",
        .prompt_next => "Jump to Next Prompt",
        .mute_tab => "Mute or Unmute Tab Notifications",
        .install_agent_skill => "Install the MeowTerm Skill for Agents\u{2026}",
        .open_agent_welcome => "Welcome to Agents\u{2026}",
        .send_selection => "Send Selection to Agent",
        .save_preset => "Save Workspace as Preset",
        .check_updates => "Check for Updates",
        .quick_open => "Go to File",
        .go_to_line => "Go to Line",
        .save => "Save",
        .save_all => "Save All",
        .toggle_auto_save => "Auto Save",
        .toggle_comment => "Toggle Comment",
        .new_board => "New Board",
        .split_tile_right => "Split Tile Right",
        .split_tile_down => "Split Tile Down",
        .zoom_tile => "Zoom Tile",
        .tile_to_tab => "Move Tile to Its Own Tab",
        .focus_tile_up => "Focus Tile Above",
        .focus_tile_down => "Focus Tile Below",
        .focus_tile_left => "Focus Tile Left",
        .focus_tile_right => "Focus Tile Right",
        .find_open => "Find",
        .find_replace => "Replace",
        .find_next => "Find Next",
        .find_prev => "Find Previous",
        .find_selection => "Use Selection for Find",
        .board_undo => "Undo Layout",
        .board_redo => "Redo Layout",
        .density_up => "Tile Bigger",
        .density_down => "Tile Smaller",
        .swap_tile_up => "Swap Tile with the One Above",
        .swap_tile_down => "Swap Tile with the One Below",
        .swap_tile_left => "Swap Tile with the One on the Left",
        .swap_tile_right => "Swap Tile with the One on the Right",
        .boundary_up => "Move Tile's Top Edge",
        .boundary_down => "Move Tile's Bottom Edge",
        .boundary_left => "Move Tile's Left Edge",
        .boundary_right => "Move Tile's Right Edge",
        .section_boundary_up => "Move Section's Top Edge",
        .section_boundary_down => "Move Section's Bottom Edge",
        .section_boundary_left => "Move Section's Left Edge",
        .section_boundary_right => "Move Section's Right Edge",
        .fold_region => "Fold",
        .unfold_region => "Unfold",
        .shift_lines_right => "Shift Lines Right",
        .shift_lines_left => "Shift Lines Left",
        .select_line => "Select Line",
        .delete_lines => "Delete Lines",
        .move_lines_up => "Move Lines Up",
        .move_lines_down => "Move Lines Down",
        .copy_lines_up => "Copy Lines Up",
        .copy_lines_down => "Copy Lines Down",
        .toggle_wrap => "Toggle Word Wrap",
        .toggle_source => "Show Preview or Source",
        .none => "Unbound",
    };
}

/// A trigger as the reference design's Shortcuts page shows it: modifiers in the order ⌃⌥⇧⌘, then the key.
pub fn formatTrigger(t: Trigger, buf: []u8) []const u8 {
    var n: usize = 0;
    const marks = [_]struct { m: u64, s: []const u8 }{ .{ .m = MOD_CTRL, .s = "⌃" }, .{ .m = MOD_ALT, .s = "⌥" }, .{ .m = MOD_SHIFT, .s = "⇧" }, .{ .m = MOD_CMD, .s = "⌘" } };
    for (marks) |mk| if (t.mods & mk.m != 0 and n + mk.s.len < buf.len) {
        @memcpy(buf[n..][0..mk.s.len], mk.s);
        n += mk.s.len;
    };
    const k = t.key();
    const name: []const u8 = if (std.mem.eql(u8, k, "\t")) "⇥" else if (std.mem.eql(u8, k, " ")) "Space" else if (std.mem.eql(u8, k, "\r")) "↩" else if (std.mem.eql(u8, k, "\u{F72C}")) "Page Up" else if (std.mem.eql(u8, k, "\u{F72D}")) "Page Down" else k;
    const room = buf.len - n;
    const take = @min(name.len, room);
    @memcpy(buf[n..][0..take], name[0..take]);
    n += take;
    // A letter reads as a capital, like a menu shows it.
    if (name.len == 1 and std.ascii.isAlphabetic(name[0])) buf[n - 1] = std.ascii.toUpper(name[0]);
    return buf[0..n];
}

// Parsing: `keybind = cmd+shift+t=reopen_tab`

pub const ParseError = error{ BadTrigger, BadAction };

const named_keys = [_]struct { name: []const u8, key: []const u8 }{
    .{ .name = "tab", .key = "\t" },
    .{ .name = "space", .key = " " },
    .{ .name = "enter", .key = "\r" },
    .{ .name = "page_up", .key = "\u{F72C}" },
    .{ .name = "page_down", .key = "\u{F72D}" },
    .{ .name = "backslash", .key = "\\" },
    .{ .name = "slash", .key = "/" },
    .{ .name = "comma", .key = "," },
    .{ .name = "period", .key = "." },
    .{ .name = "semicolon", .key = ";" },
    .{ .name = "equal", .key = "=" },
    .{ .name = "minus", .key = "-" },
    .{ .name = "plus", .key = "+" },
    .{ .name = "bracket_left", .key = "[" },
    .{ .name = "bracket_right", .key = "]" },
    .{ .name = "apostrophe", .key = "'" },
    .{ .name = "grave_accent", .key = "`" },
};

pub fn parseTrigger(text: []const u8) ParseError!Trigger {
    var mods: u64 = 0;
    var rest = std.mem.trim(u8, text, " \t");
    // A "+" that is the key itself is written "plus"; every other "+" separates parts.
    while (std.mem.indexOfScalar(u8, rest, '+')) |i| {
        const part = rest[0..i];
        mods |= if (std.ascii.eqlIgnoreCase(part, "shift")) MOD_SHIFT else if (std.ascii.eqlIgnoreCase(part, "ctrl") or std.ascii.eqlIgnoreCase(part, "control")) MOD_CTRL else if (std.ascii.eqlIgnoreCase(part, "alt") or std.ascii.eqlIgnoreCase(part, "option")) MOD_ALT else if (std.ascii.eqlIgnoreCase(part, "cmd") or std.ascii.eqlIgnoreCase(part, "super") or std.ascii.eqlIgnoreCase(part, "command")) MOD_CMD else return error.BadTrigger;
        rest = rest[i + 1 ..];
    }
    if (rest.len == 0) return error.BadTrigger;
    for (named_keys) |k| if (std.ascii.eqlIgnoreCase(rest, k.name)) return Trigger.make(mods, k.key);
    if (rest.len == 1 and rest[0] > 0x20 and rest[0] < 0x7f) return Trigger.make(mods, &.{unshift(rest[0])});
    return error.BadTrigger;
}

pub fn parseAction(text: []const u8) ParseError!Action {
    const t = std.mem.trim(u8, text, " \t");
    if (std.mem.startsWith(u8, t, "goto_tab:")) {
        const n = std.fmt.parseInt(u8, t["goto_tab:".len..], 10) catch return error.BadAction;
        if (n < 1 or n > 9) return error.BadAction;
        return .{ .goto_tab = n };
    }
    const names = [_]struct { []const u8, Action }{
        .{ "quit", .quit },
        .{ "copy", .copy },
        .{ "paste", .paste },
        .{ "new_tab", .new_tab },
        .{ "close_pane", .close_pane },
        .{ "close_tab", .close_tab },
        .{ "reopen_tab", .reopen_tab },
        .{ "new_window", .new_window },
        .{ "close_window", .close_window },
        .{ "next_tab", .next_tab },
        .{ "previous_tab", .prev_tab },
        .{ "prev_tab", .prev_tab },
        .{ "move_tab_up", .move_tab_up },
        .{ "move_tab_down", .move_tab_down },
        .{ "toggle_sidebar", .toggle_sidebar },
        .{ "collapse_sidebar", .collapse_sidebar },
        .{ "rename_tab", .rename_tab },
        .{ "new_group", .new_group },
        .{ "open_themes", .open_themes },
        .{ "reload_config", .reload_config },
        .{ "focus_sidebar", .focus_sidebar },
        .{ "focus_pane", .focus_pane },
        .{ "open_folder", .open_folder },
        .{ "toggle_panel", .toggle_panel },
        .{ "new_panel_shell", .new_panel_shell },
        .{ "rename_panel_shell", .rename_panel_shell },
        .{ "open_settings", .open_settings },
        .{ "zoom_in", .zoom_in },
        .{ "zoom_out", .zoom_out },
        .{ "zoom_reset", .zoom_reset },
        .{ "open_welcome", .open_welcome },
        .{ "history_toggle", .history_toggle },
        .{ "stop_agent", .stop_agent },
        .{ "reload_agent", .reload_agent },
        .{ "stay_awake", .stay_awake },
        .{ "jump_waiting", .jump_waiting },
        .{ "close_idle_agents", .close_idle_agents },
        .{ "command_palette", .command_palette },
        .{ "toggle_pin", .toggle_pin },
        .{ "open_notifications", .open_notifications },
        .{ "open_agents_inbox", .open_agents_inbox },
        .{ "open_usage", .open_usage },
        .{ "resize_mode", .resize_mode },
        .{ "prompt_prev", .prompt_prev },
        .{ "prompt_next", .prompt_next },
        .{ "mute_tab", .mute_tab },
        .{ "install_agent_skill", .install_agent_skill },
        .{ "open_agent_welcome", .open_agent_welcome },
        .{ "send_selection", .send_selection },
        .{ "save_preset", .save_preset },
        .{ "check_updates", .check_updates },
        .{ "quick_open", .quick_open },
        .{ "go_to_line", .go_to_line },
        .{ "save", .save },
        .{ "save_all", .save_all },
        .{ "toggle_auto_save", .toggle_auto_save },
        .{ "toggle_comment", .toggle_comment },
        .{ "new_board", .new_board },
        .{ "split_tile_right", .split_tile_right },
        .{ "split_tile_down", .split_tile_down },
        .{ "zoom_tile", .zoom_tile },
        .{ "tile_to_tab", .tile_to_tab },
        .{ "focus_tile_up", .focus_tile_up },
        .{ "focus_tile_down", .focus_tile_down },
        .{ "focus_tile_left", .focus_tile_left },
        .{ "focus_tile_right", .focus_tile_right },
        .{ "find_open", .find_open },
        .{ "board_undo", .board_undo },
        .{ "board_redo", .board_redo },
        .{ "density_up", .density_up },
        .{ "density_down", .density_down },
        .{ "swap_tile_up", .swap_tile_up },
        .{ "swap_tile_down", .swap_tile_down },
        .{ "swap_tile_left", .swap_tile_left },
        .{ "swap_tile_right", .swap_tile_right },
        .{ "boundary_up", .boundary_up },
        .{ "boundary_down", .boundary_down },
        .{ "boundary_left", .boundary_left },
        .{ "boundary_right", .boundary_right },
        .{ "section_boundary_up", .section_boundary_up },
        .{ "section_boundary_down", .section_boundary_down },
        .{ "section_boundary_left", .section_boundary_left },
        .{ "section_boundary_right", .section_boundary_right },
        .{ "fold_region", .fold_region },
        .{ "unfold_region", .unfold_region },
        .{ "shift_lines_right", .shift_lines_right },
        .{ "shift_lines_left", .shift_lines_left },
        .{ "select_line", .select_line },
        .{ "delete_lines", .delete_lines },
        .{ "move_lines_up", .move_lines_up },
        .{ "move_lines_down", .move_lines_down },
        .{ "copy_lines_up", .copy_lines_up },
        .{ "copy_lines_down", .copy_lines_down },
        .{ "toggle_wrap", .toggle_wrap },
        .{ "toggle_source", .toggle_source },
        .{ "find_replace", .find_replace },
        .{ "find_next", .find_next },
        .{ "find_prev", .find_prev },
        .{ "find_selection", .find_selection },
    };
    for (names) |n| if (std.mem.eql(u8, t, n[0])) return n[1];
    return error.BadAction;
}

/// One value of a `keybind` line: `clear`, `TRIGGER=unbind` or `TRIGGER=ACTION`.
pub fn parseBind(value: []const u8) ParseError!Bind {
    const v = std.mem.trim(u8, value, " \t");
    if (std.mem.eql(u8, v, "clear")) return .clear;
    // Actions never contain "=", a trigger can ("cmd+equal" is written out, but be lenient).
    const eq = std.mem.lastIndexOfScalar(u8, v, '=') orelse return error.BadTrigger;
    const trig = try parseTrigger(v[0..eq]);
    const act = std.mem.trim(u8, v[eq + 1 ..], " \t");
    if (std.mem.eql(u8, act, "unbind")) return .{ .unbind = trig };
    return .{ .set = .{ .trigger = trig, .action = try parseAction(act) } };
}

test lookup {
    rebuild(&.{});
    try std.testing.expectEqual(Action.copy, lookup(MOD_CMD, "c").?);
    try std.testing.expectEqual(Action.quit, lookup(MOD_CMD | (1 << 16), "q").?); // caps lock ignored
    try std.testing.expectEqual(Action{ .goto_tab = 3 }, lookup(MOD_CMD, "3").?);
    try std.testing.expectEqual(Action.reopen_tab, lookup(MOD_CMD | MOD_SHIFT, "T").?);
    try std.testing.expectEqual(Action.next_tab, lookup(MOD_CTRL, "\t").?);
    try std.testing.expect(lookup(MOD_CMD | MOD_SHIFT, "c") == null);
    try std.testing.expect(lookup(MOD_CTRL, "c") == null);
    try std.testing.expectEqual(Action.command_palette, lookup(MOD_CMD, "k").?);
    try std.testing.expectEqual(Action.send_selection, lookup(MOD_CMD | MOD_SHIFT, "\r").?);
    try std.testing.expectEqual(Action.toggle_pin, lookup(MOD_CMD | MOD_ALT, "p").?);
    // A real keyboard reports the shifted symbol.
    try std.testing.expectEqual(Action.collapse_sidebar, lookup(MOD_CMD | MOD_SHIFT, "|").?);
    try std.testing.expectEqual(Action.next_tab, lookup(MOD_CMD | MOD_SHIFT, "}").?);
    try std.testing.expectEqual(Action.reload_config, lookup(MOD_CMD | MOD_SHIFT, "<").?);
}

test shifted {
    try std.testing.expectEqual(@as(u8, '<'), shifted(','));
    try std.testing.expectEqual(@as(u8, 'T'), shifted('t'));
    try std.testing.expectEqual(@as(u8, '|'), shifted('\\'));
    try std.testing.expectEqual(@as(u8, '#'), shifted('3'));
}

test "parse triggers and actions" {
    const t = try parseTrigger("cmd+shift+t");
    try std.testing.expectEqual(MOD_CMD | MOD_SHIFT, t.mods);
    try std.testing.expectEqualStrings("t", t.key());
    try std.testing.expectEqualStrings("\t", (try parseTrigger("ctrl+tab")).key());
    try std.testing.expectEqualStrings("]", (try parseTrigger("super+shift+}")).key());
    try std.testing.expectError(error.BadTrigger, parseTrigger("hyper+x"));
    try std.testing.expectError(error.BadTrigger, parseTrigger("cmd+"));
    try std.testing.expectEqual(Action{ .goto_tab = 4 }, try parseAction("goto_tab:4"));
    try std.testing.expectError(error.BadAction, parseAction("goto_tab:0"));
    try std.testing.expectError(error.BadAction, parseAction("teleport"));
    const b = try parseBind("cmd+y=new_tab");
    try std.testing.expectEqual(Action.new_tab, b.set.action);
    try std.testing.expectError(error.BadTrigger, parseBind("new_tab"));
}

test "rebinding an action frees its old key, which stays dead" {
    rebuild(&.{try parseBind("cmd+y=new_tab")});
    defer rebuild(&.{});
    try std.testing.expectEqual(Action.new_tab, lookup(MOD_CMD, "y").?);
    // Dead, not unbound: Ghostty's default cmd+t is also new_tab and must not run.
    try std.testing.expectEqual(Action.none, lookup(MOD_CMD, "t").?);
    // Other actions are untouched, and the menu follows the new key.
    try std.testing.expectEqual(Action.copy, lookup(MOD_CMD, "c").?);
    try std.testing.expectEqualStrings("y", triggerFor(.new_tab).?.key());
}

test "unbind and clear" {
    rebuild(&.{try parseBind("cmd+c=unbind")});
    try std.testing.expect(lookup(MOD_CMD, "c") == null);
    try std.testing.expectEqual(Action.paste, lookup(MOD_CMD, "v").?);
    rebuild(&.{ .clear, try parseBind("cmd+j=new_window") });
    try std.testing.expect(lookup(MOD_CMD, "v") == null);
    try std.testing.expectEqual(Action.new_window, lookup(MOD_CMD, "j").?);
    rebuild(&.{});
}

test "phase 4 actions: parse, default keys, rebind" {
    try std.testing.expectEqual(Action.focus_sidebar, try parseAction("focus_sidebar"));
    try std.testing.expectEqual(Action.focus_pane, try parseAction("focus_pane"));
    try std.testing.expectEqual(Action.toggle_panel, try parseAction("toggle_panel"));
    rebuild(&.{});
    try std.testing.expectEqual(Action.toggle_panel, lookup(MOD_CTRL, "`").?);
    // Shift turns the backtick into a tilde on a US keyboard; the table still finds it.
    try std.testing.expectEqual(Action.new_panel_shell, lookup(MOD_CTRL | MOD_SHIFT, "~").?);
    try std.testing.expectEqual(Action.open_folder, lookup(MOD_CMD, "o").?);
    try std.testing.expectEqual(Action.focus_sidebar, lookup(MOD_CMD | MOD_ALT, "e").?);
    try std.testing.expect(triggerFor(.focus_pane) == null);
    rebuild(&.{try parseBind("cmd+j=focus_pane")});
    defer rebuild(&.{});
    try std.testing.expectEqual(Action.focus_pane, lookup(MOD_CMD, "j").?);
    try std.testing.expectEqualStrings("`", (try parseTrigger("ctrl+grave_accent")).key());
}

test "look phase actions: settings, zoom and their default keys" {
    rebuild(&.{});
    try std.testing.expectEqual(Action.open_settings, lookup(MOD_CMD | MOD_ALT, ",").?);
    try std.testing.expectEqual(Action.open_settings, lookup(MOD_CMD, ",").?);
    try std.testing.expectEqual(Action.zoom_in, lookup(MOD_CMD, "=").?);
    // Shift is held to type "+": it still finds Cmd+=.
    try std.testing.expectEqual(Action.zoom_in, lookup(MOD_CMD | MOD_SHIFT, "+") orelse .none);
    try std.testing.expectEqual(Action.zoom_out, lookup(MOD_CMD, "-").?);
    try std.testing.expectEqual(Action.zoom_reset, lookup(MOD_CMD, "0").?);
    try std.testing.expectEqual(Action.zoom_in, try parseAction("zoom_in"));
    try std.testing.expectEqual(Action.open_welcome, try parseAction("open_welcome"));
    // The reference design's New Window: Opt+Cmd+1 opens Welcome; Cmd+1 stays Go to Tab 1.
    try std.testing.expectEqual(Action.open_welcome, lookup(MOD_CMD | MOD_ALT, "1").?);
    try std.testing.expectEqual(MOD_CMD | MOD_ALT, triggerFor(.open_welcome).?.mods);
    // The menu shows the first trigger: Opt+Cmd+,.
    try std.testing.expectEqual(MOD_CMD | MOD_ALT, triggerFor(.open_settings).?.mods);
}

test "shortcut text puts the modifiers in the reference design's order" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("⌃⌥⇧⌘T", formatTrigger(Trigger.make(MOD_CMD | MOD_SHIFT | MOD_ALT | MOD_CTRL, "t"), &b));
    try std.testing.expectEqualStrings("⌘,", formatTrigger(Trigger.make(MOD_CMD, ","), &b));
    try std.testing.expectEqualStrings("⌃⇥", formatTrigger(Trigger.make(MOD_CTRL, "\t"), &b));
    var t: [32]u8 = undefined;
    try std.testing.expectEqualStrings("Go to Tab 3", actionTitle(.{ .goto_tab = 3 }, &t));
    rebuild(&.{});
    for (entries()) |e| try std.testing.expect(isDefault(e));
}

test "phase 6 keys: go to file, save and the board keys" {
    rebuild(&.{});
    try std.testing.expectEqual(Action.focus_sidebar, lookup(MOD_CMD | MOD_ALT, "e").?);
    try std.testing.expectEqual(Action.quick_open, lookup(MOD_CMD, "p").?);
    try std.testing.expectEqual(Action.go_to_line, lookup(MOD_CTRL, "g").?);
    try std.testing.expectEqual(Action.save, lookup(MOD_CMD, "s").?);
    try std.testing.expectEqual(Action.save_all, lookup(MOD_CMD | MOD_ALT, "s").?);
    try std.testing.expectEqual(Action.new_board, lookup(MOD_CMD | MOD_SHIFT, "B").?);
    try std.testing.expectEqual(Action.split_tile_right, lookup(MOD_CMD | MOD_ALT, "\\").?);
    try std.testing.expectEqual(Action.split_tile_down, lookup(MOD_CMD | MOD_ALT | MOD_SHIFT, "|").?);
    try std.testing.expectEqual(Action.send_selection, lookup(MOD_CMD | MOD_SHIFT, "\r").?);
    try std.testing.expectEqual(Action.focus_tile_left, lookup(MOD_CMD | MOD_ALT, "\u{F702}").?);
    // Cmd+\ still hides the sidebar.
    try std.testing.expectEqual(Action.toggle_sidebar, lookup(MOD_CMD, "\\").?);
    try std.testing.expectEqual(Action.toggle_comment, try parseAction("toggle_comment"));
    try std.testing.expectEqual(Action.focus_tile_right, try parseAction("focus_tile_right"));
    // The reference design's Preview and Source switch: shift-cmd-V.
    try std.testing.expectEqual(Action.toggle_source, lookup(MOD_CMD | MOD_SHIFT, "v").?);
    try std.testing.expectEqual(Action.toggle_source, try parseAction("toggle_source"));
}

test "shift-cmd-G is Find Previous's: New Group has no default key" {
    rebuild(&.{});
    try std.testing.expect(lookup(MOD_CMD | MOD_SHIFT, "g") == null);
    try std.testing.expect(lookup(MOD_CMD | MOD_SHIFT, "G") == null);
    try std.testing.expectEqual(Action.new_group, try parseAction("new_group"));
}
