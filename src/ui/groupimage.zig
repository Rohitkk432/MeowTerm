//! Group icon images (R8): the store in `GroupIcons/`, picking a file, fetching a link, drawing.
//! The rules (limits, names, types) are in model/groupicon.zig and tested there.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const gi = @import("../model/groupicon.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const downloader = @import("../app/downloader.zig");
const dlm = @import("../model/download.zig");
const wnd = @import("window.zig");
const overlay = @import("overlay.zig");
const ws = @import("../model/workspace.zig");
const gpa = std.heap.c_allocator;

extern "c" fn arc4random_buf(buf: *anyopaque, n: usize) void;

fn storeDir(buf: []u8) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const d = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/GroupIcons", .{d}, 0) catch null;
}

fn filePath(buf: []u8, name: []const u8) ?[:0]const u8 {
    if (!gi.validName(name)) return null;
    var db: [560]u8 = undefined;
    const d = storeDir(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

/// Stores checked bytes under a new random name; returns the icon string (`img:<name>`) in `out`.
/// Main thread: the system must also be able to decode the file.
fn store(bytes: []const u8, out: []u8) ![]const u8 {
    const icon = try storeBytes(bytes, out);
    if (loadImage(gi.nameOf(icon).?) == null) {
        var pb: [700]u8 = undefined;
        if (filePath(&pb, gi.nameOf(icon).?)) |p| _ = std.c.unlink(p);
        return error.NotImage;
    }
    return icon;
}

/// A picked or dropped file.
pub fn importFile(path: []const u8, out: []u8) ![]const u8 {
    var z: [1024]u8 = undefined;
    const pz = std.fmt.bufPrintSentinel(&z, "{s}", .{path}, 0) catch return error.NotImage;
    // One byte over the limit tells a too large file from one that is exactly at it.
    const data = fsutil.readFile(gpa, pz, gi.max_bytes + 1) orelse return error.NotImage;
    defer gpa.free(data);
    return store(data, out);
}

// Drawing

const Slot = struct { name: [41]u8, len: u8, img: u.Id };
var cache: [16]Slot = undefined;
var cache_n: usize = 0;
var cache_next: usize = 0;

fn loadImage(name: []const u8) u.Id {
    var pb: [700]u8 = undefined;
    const p = filePath(&pb, name) orelse return null;
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.str(p).value});
    return img;
}

/// The image of an `img:` icon drawn into `r` (a flipped view), or false when there is none.
pub fn draw(icon: []const u8, r: u.Rect) bool {
    const name = gi.nameOf(icon) orelse return false;
    var img: u.Id = null;
    for (cache[0..cache_n]) |s| if (std.mem.eql(u8, s.name[0..s.len], name)) {
        img = s.img;
    };
    if (img == null) {
        img = loadImage(name);
        if (img == null) return false;
        var slot = Slot{ .name = undefined, .len = @intCast(name.len), .img = img };
        @memcpy(slot.name[0..name.len], name);
        if (cache_n < cache.len) {
            cache[cache_n] = slot;
            cache_n += 1;
        } else {
            // Replaced slots leak their NSImage (16 at most per session); not worth a release dance.
            cache[cache_next % cache.len] = slot;
            cache_next += 1;
        }
    }
    u.obj(img).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
        r, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null),
    });
    return true;
}

// Picking a file

fn say(w: *wnd.Win, text: []const u8) void {
    overlay.alert(w.ns, "Group icon", text);
}

/// The Open panel for an image; the chosen file becomes the group's icon.
pub fn chooseFile(w: *wnd.Win, gid: ws.Id) void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{true});
    dlg.msgSend(void, "setCanChooseDirectories:", .{false});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    dlg.msgSend(void, "setPrompt:", .{u.str("Use").value});
    const exts = [_][:0]const u8{ "png", "jpg", "jpeg", "gif", "webp", "bmp", "tif", "tiff" };
    var ids: [exts.len]u.Id = undefined;
    for (exts, 0..) |e, i| ids[i] = u.str(e).value;
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObjects:count:", .{ @as([*]const u.Id, &ids), @as(u64, exts.len) });
    dlg.msgSend(void, "setAllowedFileTypes:", .{arr.value});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url == null) return;
    const path = u.utf8(u.obj(url).getProperty(objc.Object, "path"));
    var ib: [60]u8 = undefined;
    const icon = importFile(path, &ib) catch return say(w, gi.file_failed);
    w.model.setGroupIcon(gid, icon) catch return;
    wnd.changed(w);
}

// Fetching a link

/// Queues the download in the shared download manager (app/downloader.zig), with the reference design's limits: http or
/// https only, 15 seconds, 5 MiB. When the file is in, `onTransfer` checks it again (size, type, decode).
pub fn fetchLink(w: *wnd.Win, gid: ws.Id, url: []const u8) void {
    if (!gi.validUrl(url)) return say(w, gi.fetch_failed);
    var db: [560]u8 = undefined;
    const dir = storeDir(&db) orelse return say(w, gi.fetch_failed);
    var rnd: [8]u8 = undefined;
    arc4random_buf(&rnd, 8);
    var tb: [700]u8 = undefined;
    const tmp = std.fmt.bufPrint(&tb, "{s}/.fetch-{s}", .{ dir, &std.fmt.bytesToHex(rnd, .lower) }) catch return say(w, gi.fetch_failed);
    const rest = if (std.mem.startsWith(u8, url, "https://")) url[8..] else url[7..];
    const host = rest[0 .. std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len];
    var nb: [96]u8 = undefined;
    const name = std.fmt.bufPrint(&nb, "Group icon from {s}", .{host}) catch "Group icon";
    downloader.handlers[@intFromEnum(dlm.Owner.group_icon)] = onTransfer;
    _ = downloader.enqueue(.{
        .owner = .group_icon,
        .name = name,
        .url = url,
        .dest = tmp,
        .max_bytes = gi.max_bytes,
        .max_secs = 15,
        .allow_http = true,
        .tag = w.uid,
        .tag2 = gid,
    }) catch say(w, gi.fetch_failed);
}

/// Main thread, when the transfer ended: a failure is told, a file is checked and becomes the group's icon.
fn onTransfer(it: *const dlm.Item) void {
    const w = wnd.byUid(it.tag);
    switch (it.state) {
        .failed => if (w) |x| say(x, gi.fetch_failed),
        .verifying => finishFetch(it, w),
        else => {},
    }
}

fn finishFetch(it: *const dlm.Item, w: ?*wnd.Win) void {
    const id = it.id;
    const gid: ws.Id = @intCast(it.tag2);
    var dz: [700]u8 = undefined;
    const dest = std.fmt.bufPrintSentinel(&dz, "{s}", .{it.dest}, 0) catch return downloader.complete(id, false, "Bad path");
    defer _ = std.c.unlink(dest.ptr);
    const win = w orelse return downloader.complete(id, false, "The window is gone");
    const data = fsutil.readFile(gpa, dest, gi.max_bytes + 1) orelse {
        say(win, gi.fetch_failed);
        return downloader.complete(id, false, "Could not read the file");
    };
    defer gpa.free(data);
    var ib: [60]u8 = undefined;
    const icon = store(data, &ib) catch {
        say(win, gi.fetch_failed);
        return downloader.complete(id, false, "Not a usable image");
    };
    win.model.setGroupIcon(gid, icon) catch return downloader.complete(id, false, "The group is gone");
    wnd.changed(win);
    downloader.complete(id, true, "");
}

/// Worker thread part of `store`: no AppKit, so the decode check is left to the main thread.
fn storeBytes(bytes: []const u8, out: []u8) ![]const u8 {
    const kind = try gi.check(bytes);
    var rnd: [8]u8 = undefined;
    arc4random_buf(&rnd, 8);
    var nb: [40]u8 = undefined;
    const name = gi.makeName(&nb, rnd, kind);
    var pb: [700]u8 = undefined;
    const p = filePath(&pb, name) orelse return error.NoStore;
    paths.makeParents(p);
    if (!paths.writeAll(p, bytes)) return error.NotWritten;
    return gi.iconString(out, name);
}
