//! Which tab gets the resume command after a restart. The saved record holds the tab's place (its
//! number among all tabs) and the folder of its pane. A place alone is not safe: a tab closed or
//! moved since then would receive another tab's command. So the folder must agree. When the tab at
//! the saved place has another folder, the one unclaimed tab with that folder is used; if there are
//! none or several, nothing is typed.
const std = @import("std");

pub const Candidate = struct {
    /// The folder of the tab's active pane, if known.
    cwd: ?[]const u8,
    /// Already runs an agent, or already took a command in this restore.
    taken: bool,
};

pub const Pick = union(enum) { tab: usize, none: Reason };
pub const Reason = enum { no_tab_at_place, folder_differs, ambiguous, taken };

/// `saved_place`: the index at save time. `saved_cwd`: the folder at save time (empty: unknown).
pub fn pick(saved_place: usize, saved_cwd: []const u8, tabs: []const Candidate) Pick {
    if (saved_cwd.len == 0) {
        // An old record without a folder: the place decides, as before, if that tab is free.
        if (saved_place >= tabs.len) return .{ .none = .no_tab_at_place };
        return if (tabs[saved_place].taken) .{ .none = .taken } else .{ .tab = saved_place };
    }
    if (saved_place < tabs.len and !tabs[saved_place].taken) {
        if (tabs[saved_place].cwd) |c| if (std.mem.eql(u8, c, saved_cwd)) return .{ .tab = saved_place };
    }
    var found: ?usize = null;
    var count: usize = 0;
    for (tabs, 0..) |t, i| {
        if (t.taken) continue;
        const c = t.cwd orelse continue;
        if (!std.mem.eql(u8, c, saved_cwd)) continue;
        found = i;
        count += 1;
    }
    if (count == 1) return .{ .tab = found.? };
    if (count > 1) return .{ .none = .ambiguous };
    return .{ .none = if (saved_place < tabs.len) .folder_differs else .no_tab_at_place };
}

test "the saved place is used only when the folder agrees" {
    const tabs = [_]Candidate{
        .{ .cwd = "/a", .taken = false },
        .{ .cwd = "/b", .taken = false },
        .{ .cwd = "/c", .taken = false },
    };
    try std.testing.expectEqual(Pick{ .tab = 1 }, pick(1, "/b", &tabs));
    // A tab was closed before it: the folder finds the tab that moved up.
    try std.testing.expectEqual(Pick{ .tab = 1 }, pick(2, "/b", &tabs));
    // Nothing has that folder: nothing is typed.
    try std.testing.expectEqual(Pick{ .none = .folder_differs }, pick(1, "/gone", &tabs));
    try std.testing.expectEqual(Pick{ .none = .no_tab_at_place }, pick(9, "/gone", &tabs));
}

test "two tabs in the same folder are ambiguous unless the place is right; taken tabs are skipped" {
    var tabs = [_]Candidate{
        .{ .cwd = "/a", .taken = false },
        .{ .cwd = "/a", .taken = false },
        .{ .cwd = null, .taken = false },
    };
    try std.testing.expectEqual(Pick{ .tab = 1 }, pick(1, "/a", &tabs));
    try std.testing.expectEqual(Pick{ .none = .ambiguous }, pick(2, "/a", &tabs));
    tabs[0].taken = true;
    try std.testing.expectEqual(Pick{ .tab = 1 }, pick(2, "/a", &tabs));
    tabs[1].taken = true;
    try std.testing.expectEqual(Pick{ .none = .folder_differs }, pick(2, "/a", &tabs));
}

test "an old record without a folder keeps working by place" {
    const tabs = [_]Candidate{ .{ .cwd = null, .taken = false }, .{ .cwd = null, .taken = true } };
    try std.testing.expectEqual(Pick{ .tab = 0 }, pick(0, "", &tabs));
    try std.testing.expectEqual(Pick{ .none = .taken }, pick(1, "", &tabs));
    try std.testing.expectEqual(Pick{ .none = .no_tab_at_place }, pick(5, "", &tabs));
}
