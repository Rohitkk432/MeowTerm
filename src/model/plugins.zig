//! Settings > Plugins, pure part: the state claude-multi is in, whether the config file hides it, and the rules for copying a
//! bundled program to its install path. Nothing here touches a file, a view or a process; ui/pluginsui.zig and ui/multiui.zig
//! ask these functions and do the work.
//! shortcut: claude-multi is the only plugin, so the page is written for it; a second one needs a list of plugins here.
const std = @import("std");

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

// The hidden list

/// `csv` is the `plugins-hidden` value (ids separated by commas). `legacy_card_off` is the old `claude-multi-card = false`:
/// it counts as hiding claude-multi, so no earlier choice is lost.
pub fn isHidden(csv: []const u8, legacy_card_off: bool, id: []const u8) bool {
    if (legacy_card_off and std.mem.eql(u8, id, "claude-multi")) return true;
    var it = std.mem.splitScalar(u8, csv, ',');
    while (it.next()) |part| if (std.mem.eql(u8, std.mem.trim(u8, part, " "), id)) return true;
    return false;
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

/// The note MeowTerm leaves about the copy it made: the path, then the size and time of the file it wrote.
pub fn copyNote(buf: []u8, path: []const u8, size: i64, mtime: i64) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}\n{d} {d}\n", .{ path, size, mtime }) catch null;
}

/// The file at `path` is still that copy. A file somebody put in its place since has another size or time, so it is never
/// overwritten or deleted. A note of an older MeowTerm holds the path alone, which says nothing about the file there now.
pub fn isCopy(note: []const u8, path: []const u8, size: i64, mtime: i64) bool {
    const t = std.mem.trim(u8, note, " \n");
    const nl = std.mem.indexOfScalar(u8, t, '\n') orelse return false;
    var b: [60]u8 = undefined;
    return std.mem.eql(u8, t[0..nl], path) and std.mem.eql(u8, t[nl + 1 ..], std.fmt.bufPrint(&b, "{d} {d}", .{ size, mtime }) catch return false);
}

test "only the copy MeowTerm wrote is its own" {
    var b: [200]u8 = undefined;
    const note = copyNote(&b, "/h/.local/bin/x", 10, 99).?;
    try std.testing.expect(isCopy(note, "/h/.local/bin/x", 10, 99));
    try std.testing.expect(!isCopy(note, "/h/.local/bin/x", 11, 99));
    try std.testing.expect(!isCopy(note, "/h/.local/bin/x", 10, 100));
    try std.testing.expect(!isCopy(note, "/h/.local/bin/y", 10, 99));
    try std.testing.expect(!isCopy("/h/.local/bin/x", "/h/.local/bin/x", 5, 5));
}

test "state follows the build and the machine" {
    try std.testing.expectEqual(State.installed, stateOf(.{ .bundled = true, .found = true }));
    try std.testing.expectEqual(State.installed, stateOf(.{ .bundled = false, .found = true }));
    try std.testing.expectEqual(State.built_in_not_installed, stateOf(.{ .bundled = true, .found = false }));
    try std.testing.expectEqual(State.not_included, stateOf(.{ .bundled = false, .found = false }));
}

test "a plugin is hidden by the file, by its own switch or its place in the list" {
    try std.testing.expect(!isHidden("", false, "claude-multi"));
    try std.testing.expect(isHidden("", true, "claude-multi"));
    try std.testing.expect(isHidden("ghost, claude-multi", false, "claude-multi"));
    try std.testing.expect(!isHidden("ghost", false, "claude-multi"));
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
