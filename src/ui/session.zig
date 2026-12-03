//! Reads and writes ~/Library/Application Support/MeowTerm/session.json. The file is written
//! after every model change, through a temporary file and a rename, so a crash leaves the last
//! complete copy (DESIGN R8).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const paths = @import("../app/paths.zig");
const persist = @import("../model/persist.zig");
const ws = @import("../model/workspace.zig");
const gpa = std.heap.c_allocator;

var path_buf: [512]u8 = undefined;

pub fn dir() ?[:0]const u8 {
    return paths.supportDir(&path_buf);
}

fn filePath(buf: []u8, name: []const u8) ?[:0]const u8 {
    const d = dir() orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

pub fn write(entries: []const persist.Entry) void {
    const d = dir() orelse return;
    paths.makeParents(d);
    _ = std.c.mkdir(d, 0o700);
    var pb: [600]u8 = undefined;
    const final = filePath(&pb, "session.json") orelse return;
    const bytes = persist.serialize(gpa, entries) catch |e| {
        u.log("session: serialize failed: {s}", .{@errorName(e)});
        return;
    };
    defer gpa.free(bytes);
    if (!paths.writeAllKeep(final, bytes)) u.log("session: write failed", .{});
}

fn parses(bytes: []const u8) bool {
    const wins = persist.parse(gpa, bytes) catch return false;
    gpa.free(wins);
    return true;
}

/// The saved windows, or null when there is no usable file.
pub fn read() ?[]persist.Restored {
    var pb: [600]u8 = undefined;
    const final = filePath(&pb, "session.json") orelse return null;
    // The last good copy: session.json, else session.json.bak when the file is torn or damaged.
    const data = paths.readWithBackup(gpa, final, parses) orelse return null;
    defer gpa.free(data);
    const wins = persist.parse(gpa, data) catch |e| {
        u.log("session: unreadable, starting fresh: {s}", .{@errorName(e)});
        return null;
    };
    if (wins.len == 0) {
        gpa.free(wins);
        return null;
    }
    return wins;
}
