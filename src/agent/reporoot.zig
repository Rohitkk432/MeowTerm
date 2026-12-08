//! The git repository a folder belongs to, for the sidebar's automatic project headings. A folder is looked up once, on a
//! short worker thread (a walk up the folder tree looking for `.git`, no process is started), and the answer is kept for the
//! session. The main thread only reads the cache, so drawing never touches the disk.
//! shortcut: 256 folders are remembered and an answer is never refreshed; a repository created later shows after a relaunch.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const fsutil = @import("fsutil.zig");
const gitroot = @import("../model/gitroot.zig");

const gpa = std.heap.c_allocator;
const max_entries = 256;
const max_inflight = 2;

/// Runs on the main thread when a lookup finished; the sidebar redraws.
pub var on_change: ?*const fn () void = null;

const Entry = struct { folder: []u8, name: [48]u8 = undefined, len: u8 = 0, done: bool = false };
var entries: std.ArrayList(*Entry) = .empty;
var inflight: usize = 0;
/// A lookup was refused because two were running; the sidebar is told when one ends so it asks again.
var refused = false;

fn find(folder: []const u8) ?*Entry {
    for (entries.items) |e| if (std.mem.eql(u8, e.folder, folder)) return e;
    return null;
}

/// The repository's folder name ("complianceos-basecamp") when `folder` is inside one; null while unknown, and null for a folder
/// outside any repository. Starts a lookup the first time it is asked.
pub fn nameOf(folder: []const u8) ?[]const u8 {
    if (folder.len == 0 or folder.len > 900) return null;
    if (find(folder)) |e| return if (e.done and e.len > 0) e.name[0..e.len] else null;
    if (entries.items.len >= max_entries) return null;
    if (inflight >= max_inflight) {
        refused = true;
        return null;
    }
    const e = gpa.create(Entry) catch return null;
    e.* = .{ .folder = gpa.dupe(u8, folder) catch {
        gpa.destroy(e);
        return null;
    } };
    entries.append(gpa, e) catch {
        gpa.free(e.folder);
        gpa.destroy(e);
        return null;
    };
    const job = gpa.dupe(u8, folder) catch {
        _ = entries.pop();
        gpa.free(e.folder);
        gpa.destroy(e);
        return null;
    };
    inflight += 1;
    const t = std.Thread.spawn(.{}, worker, .{job}) catch {
        gpa.free(job);
        inflight -= 1;
        // Not looked up: forget the entry so a later draw asks again.
        _ = entries.pop();
        gpa.free(e.folder);
        gpa.destroy(e);
        return null;
    };
    t.detach();
    return null;
}

fn home() []const u8 {
    return std.mem.span(std.c.getenv("HOME") orelse "");
}

fn exists(_: void, path: [:0]const u8) bool {
    return fsutil.exists(path);
}

const Result = struct { folder: []u8, name: [48]u8 = undefined, len: u8 = 0 };

fn worker(folder: []u8) void {
    const r = gpa.create(Result) catch {
        gpa.free(folder);
        u.onMain(null, failed);
        return;
    };
    r.* = .{ .folder = folder };
    if (gitroot.rootOf(folder, home(), {}, exists)) |root| {
        const base = std.fs.path.basename(root);
        r.len = @intCast(@min(base.len, r.name.len));
        @memcpy(r.name[0..r.len], base[0..r.len]);
    }
    u.onMain(r, delivered);
}

fn failed(_: ?*anyopaque) callconv(.c) void {
    if (inflight > 0) inflight -= 1;
    if (refused) {
        refused = false;
        if (on_change) |f| f();
    }
}

fn delivered(ctx: ?*anyopaque) callconv(.c) void {
    const r: *Result = @ptrCast(@alignCast(ctx orelse return));
    defer {
        gpa.free(r.folder);
        gpa.destroy(r);
    }
    if (inflight > 0) inflight -= 1;
    const e = find(r.folder) orelse return;
    e.len = r.len;
    @memcpy(e.name[0..r.len], r.name[0..r.len]);
    e.done = true;
    if (r.len > 0 or refused) {
        refused = false;
        if (on_change) |f| f();
    }
}
