//! Settings > Plugins, pure part: the catalogue (one entry per plugin), the state a plugin is in, the group it is listed
//! under, the hidden list, and the rules for copying a bundled program to its install path. Nothing here touches a file,
//! a view or a process; ui/settings.zig and ui/multiui.zig ask these functions and do the work.
//! A future plugin is one more `Entry` in `catalogue` (and a `Source` of `.available` or `.installed`).
const std = @import("std");

pub const Source = enum {
    /// Ships inside the app and is always listed.
    built_in,
    /// Ships with MeowTerm but is not installed until the user installs it.
    available,
    /// Added by the user.
    installed,
};

pub const Entry = struct {
    /// Stable id: the key in `plugins-hidden`.
    id: []const u8,
    name: []const u8,
    /// One letter in the tile.
    tile: u8,
    version: []const u8 = "",
    licence: []const u8 = "",
    source: Source,
    blurb: []const u8,
    /// The file name copied into `~/.local/bin` (built-in programs only), empty when the plugin has no program.
    program: []const u8 = "",
    /// Where the plugin writes, shown as one line in its detail pane. Empty: nothing beyond the program.
    writes: []const u8 = "",
};

/// Every plugin MeowTerm knows. shortcut: one hand-written entry; a plugin read from a folder of manifests is the upgrade
/// when a second plugin that ships outside the app exists.
pub const catalogue = [_]Entry{
    .{
        .id = "claude-multi",
        .name = "claude-multi",
        .tile = 'C',
        .version = "built in",
        .licence = "no licence file found",
        .source = .built_in,
        .blurb = "Run several Claude logins side by side. MeowTerm shows each login in the agent bar, usage card, sidebar and History.",
        .program = "claude-multi",
    },
};

pub fn find(id: []const u8) ?*const Entry {
    for (&catalogue) |*e| if (std.mem.eql(u8, e.id, id)) return e;
    return null;
}

/// What the build and the machine say about a plugin's program.
pub const Facts = struct {
    /// This app carries a copy (`Contents/Resources/<program>`).
    bundled: bool,
    /// The program exists on one of the paths MeowTerm checks.
    found: bool,
};

pub const State = enum {
    /// Found on a path: Installed and Enabled (or Disabled).
    installed,
    /// This build carries a copy and none is installed yet: Install is offered.
    built_in_not_installed,
    /// No copy in this build and none on the machine: the chip and the next step, never Install.
    not_included,
};

pub fn stateOf(f: Facts) State {
    if (f.found) return .installed;
    return if (f.bundled) .built_in_not_installed else .not_included;
}

pub const Group = enum {
    built_in,
    installed,
    available,

    pub fn title(self: Group) []const u8 {
        return switch (self) {
            .built_in => "Built in",
            .installed => "Installed",
            .available => "Available",
        };
    }
};

/// Built in plugins stay under Built in. Other plugins are Installed once installed, else Available.
pub fn groupOf(src: Source, is_installed: bool) Group {
    return switch (src) {
        .built_in => .built_in,
        .installed => .installed,
        .available => if (is_installed) .installed else .available,
    };
}

/// The chip text of the list row and the detail pane.
pub fn stateLabel(s: State, enabled: bool) []const u8 {
    return switch (s) {
        .installed => if (enabled) "Installed, enabled" else "Installed, off",
        .built_in_not_installed => "Not installed",
        .not_included => "Not in this build",
    };
}

// The hidden list

/// `csv` is the `plugins-hidden` value (ids separated by commas). `legacy_card_off` is the old `claude-multi-card = false`:
/// it counts as hiding claude-multi, so no earlier choice is lost.
pub fn isHidden(csv: []const u8, legacy_card_off: bool, id: []const u8) bool {
    if (legacy_card_off and std.mem.eql(u8, id, "claude-multi")) return true;
    var it = std.mem.splitScalar(u8, csv, ',');
    while (it.next()) |part| if (std.mem.eql(u8, std.mem.trim(u8, part, " "), id)) return true;
    return false;
}

pub fn hiddenCount(csv: []const u8, legacy_card_off: bool) usize {
    var n: usize = 0;
    for (catalogue) |e| {
        if (isHidden(csv, legacy_card_off, e.id)) n += 1;
    }
    return n;
}

/// The new `plugins-hidden` value with `id` added (`hide`) or removed. The result is written into `buf`; ids that are not
/// in the catalogue and duplicates are dropped, so the value cannot grow without bound.
pub fn withHidden(buf: []u8, csv: []const u8, id: []const u8, hide: bool) []const u8 {
    var n: usize = 0;
    for (catalogue) |e| {
        const was = isHidden(csv, false, e.id);
        const now = if (std.mem.eql(u8, e.id, id)) hide else was;
        if (!now) continue;
        const sep: []const u8 = if (n > 0) "," else "";
        const w = std.fmt.bufPrint(buf[n..], "{s}{s}", .{ sep, e.id }) catch break;
        n += w.len;
    }
    return buf[0..n];
}

// Installing the bundled program

pub const InstallPlan = enum {
    /// This build carries no copy.
    not_included,
    /// The program is already on a checked path.
    already_installed,
    /// Nothing at the target, its folder exists.
    fresh,
    /// Nothing at the target and the folder is missing: it is created and the card says so.
    create_folder,
    /// A regular file is at the target: the card asks Replace? and Cancel is the default.
    replace,
    /// A link, a folder or another kind of entry is at the target: never replaced.
    refuse,
};

pub const Target = enum { absent, file, other };

pub fn installPlan(bundled: bool, found: bool, target: Target, folder_exists: bool) InstallPlan {
    if (!bundled) return .not_included;
    if (found) return .already_installed;
    return switch (target) {
        .file => .replace,
        .other => .refuse,
        .absent => if (folder_exists) .fresh else .create_folder,
    };
}

/// `$HOME/.local/bin/<program>`; null when `program` could leave the folder (a slash, `..`, empty).
pub fn installPath(buf: []u8, home: []const u8, program: []const u8) ?[]const u8 {
    if (program.len == 0 or std.mem.indexOfScalar(u8, program, '/') != null or std.mem.eql(u8, program, "..") or std.mem.eql(u8, program, ".")) return null;
    if (home.len == 0 or home[0] != '/') return null;
    return std.fmt.bufPrint(buf, "{s}/.local/bin/{s}", .{ std.mem.trimEnd(u8, home, "/"), program }) catch null;
}

/// The three places claude-multi may be besides `~/.local/bin`, as shown to the user in the next-step box.
pub const checked_paths = "~/.local/bin, /opt/homebrew/bin, /usr/local/bin";

test "state follows the build and the machine" {
    try std.testing.expectEqual(State.installed, stateOf(.{ .bundled = true, .found = true }));
    try std.testing.expectEqual(State.installed, stateOf(.{ .bundled = false, .found = true }));
    try std.testing.expectEqual(State.built_in_not_installed, stateOf(.{ .bundled = true, .found = false }));
    try std.testing.expectEqual(State.not_included, stateOf(.{ .bundled = false, .found = false }));
}

test "groups: built in stays, available moves to installed after install" {
    try std.testing.expectEqual(Group.built_in, groupOf(.built_in, true));
    try std.testing.expectEqual(Group.built_in, groupOf(.built_in, false));
    try std.testing.expectEqual(Group.available, groupOf(.available, false));
    try std.testing.expectEqual(Group.installed, groupOf(.available, true));
    try std.testing.expectEqual(Group.installed, groupOf(.installed, false));
}

test "hidden list round trips and honours the old card switch" {
    var b: [64]u8 = undefined;
    try std.testing.expect(!isHidden("", false, "claude-multi"));
    try std.testing.expect(isHidden("", true, "claude-multi"));
    const hid = withHidden(&b, "", "claude-multi", true);
    try std.testing.expectEqualStrings("claude-multi", hid);
    try std.testing.expect(isHidden(hid, false, "claude-multi"));
    var b2: [64]u8 = undefined;
    try std.testing.expectEqualStrings("", withHidden(&b2, hid, "claude-multi", false));
    // Unknown ids and repeats are dropped.
    var b3: [64]u8 = undefined;
    try std.testing.expectEqualStrings("claude-multi", withHidden(&b3, "ghost,claude-multi,claude-multi", "claude-multi", true));
    try std.testing.expectEqual(@as(usize, 1), hiddenCount("claude-multi", false));
    try std.testing.expectEqual(@as(usize, 0), hiddenCount("", false));
}

test "install plan: no overwrite, no link followed, folder created when missing" {
    try std.testing.expectEqual(InstallPlan.not_included, installPlan(false, false, .absent, true));
    try std.testing.expectEqual(InstallPlan.already_installed, installPlan(true, true, .absent, true));
    try std.testing.expectEqual(InstallPlan.fresh, installPlan(true, false, .absent, true));
    try std.testing.expectEqual(InstallPlan.create_folder, installPlan(true, false, .absent, false));
    try std.testing.expectEqual(InstallPlan.replace, installPlan(true, false, .file, true));
    try std.testing.expectEqual(InstallPlan.refuse, installPlan(true, false, .other, true));
}

test "install path stays inside ~/.local/bin" {
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("/Users/x/.local/bin/claude-multi", installPath(&b, "/Users/x/", "claude-multi").?);
    try std.testing.expect(installPath(&b, "/Users/x", "../evil") == null);
    try std.testing.expect(installPath(&b, "/Users/x", "a/b") == null);
    try std.testing.expect(installPath(&b, "/Users/x", "") == null);
    try std.testing.expect(installPath(&b, "", "claude-multi") == null);
}

test "catalogue ids are unique and the built in entry has a program" {
    for (catalogue, 0..) |e, i| {
        for (catalogue[i + 1 ..]) |o| try std.testing.expect(!std.mem.eql(u8, e.id, o.id));
        if (e.source == .built_in) try std.testing.expect(e.program.len > 0);
    }
    try std.testing.expect(find("claude-multi") != null);
    try std.testing.expect(find("figxit") == null);
}
