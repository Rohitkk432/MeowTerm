//! Group icon images (R8): the store in `GroupIcons/`, picking a file, fetching a link, drawing.
//! The rules (limits, names, types) are in model/groupicon.zig and tested there.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const gi = @import("../model/groupicon.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const control = @import("../agent/control.zig");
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

const Job = struct { uid: u64, gid: ws.Id, url: [2049]u8, url_len: usize, icon: [60]u8 = undefined, icon_len: usize = 0 };

/// Starts the download on a worker thread. `curl` does the transfer with the reference design's limits: http or https
/// only, 15 seconds, 5 MiB; the result is checked again here (status 200, size, type, decode).
pub fn fetchLink(w: *wnd.Win, gid: ws.Id, url: []const u8) void {
    if (!gi.validUrl(url)) return say(w, gi.fetch_failed);
    const job = gpa.create(Job) catch return;
    job.* = .{ .uid = w.uid, .gid = gid, .url = undefined, .url_len = url.len };
    @memcpy(job.url[0..url.len], url);
    const t = std.Thread.spawn(.{}, fetchWorker, .{job}) catch {
        gpa.destroy(job);
        return say(w, gi.fetch_failed);
    };
    t.detach();
}

fn fetchWorker(job: *Job) void {
    defer u.onMain(job, fetchDone);
    var db: [560]u8 = undefined;
    const dir = storeDir(&db) orelse return;
    var rnd: [8]u8 = undefined;
    arc4random_buf(&rnd, 8);
    var tb: [700]u8 = undefined;
    const tmp = std.fmt.bufPrintSentinel(&tb, "{s}/.fetch-{s}", .{ dir, &std.fmt.bytesToHex(rnd, .lower) }, 0) catch return;
    paths.makeParents(tmp);
    var q1: std.ArrayList(u8) = .empty;
    defer q1.deinit(gpa);
    var q2: std.ArrayList(u8) = .empty;
    defer q2.deinit(gpa);
    control.quote(&q1, gpa, job.url[0..job.url_len]) catch return;
    control.quote(&q2, gpa, tmp) catch return;
    const cmd = std.fmt.allocPrintSentinel(gpa, "curl -sS -L --max-redirs 5 --max-time 15 --max-filesize {d} --proto '=http,https' --proto-redir '=http,https' -o {s} -w '%{{http_code}}' {s} 2>/dev/null", .{ gi.max_bytes, q2.items, q1.items }, 0) catch return;
    defer gpa.free(cmd);
    defer _ = std.c.unlink(tmp);
    const code = fsutil.runShell(gpa, cmd, 16) orelse return;
    defer gpa.free(code);
    if (!std.mem.eql(u8, std.mem.trim(u8, code, " \r\n"), "200")) return;
    const data = fsutil.readFile(gpa, tmp, gi.max_bytes + 1) orelse return;
    defer gpa.free(data);
    // Decoding with NSImage happens on the main thread; here only the bytes are checked.
    _ = gi.check(data) catch return;
    job.icon_len = (storeBytes(data, &job.icon) catch return).len;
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

fn fetchDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(job);
    const w = wnd.byUid(job.uid) orelse return;
    if (job.icon_len == 0) return say(w, gi.fetch_failed);
    const icon = job.icon[0..job.icon_len];
    if (loadImage(gi.nameOf(icon) orelse "") == null) {
        var pb: [700]u8 = undefined;
        if (filePath(&pb, gi.nameOf(icon) orelse "")) |p| _ = std.c.unlink(p);
        return say(w, gi.fetch_failed);
    }
    w.model.setGroupIcon(job.gid, icon) catch return;
    wnd.changed(w);
}
