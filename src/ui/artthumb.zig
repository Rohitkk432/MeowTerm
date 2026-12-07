//! Card previews for the Artifacts grid. A preview is made once per content hash on a worker thread and kept in
//! `~/Library/Caches/MeowTerm/artifact-thumbs/`, so the UI thread only ever loads a small cached file:
//!  - an image (and the first page of a PDF) becomes a PNG thumbnail,
//!  - an HTML, Markdown or text page becomes a few lines of its text (model/artpreview.zig).
//! Nothing here runs a page's scripts, opens a web view or touches the network. A changed file has a new hash, so it
//! gets a new preview. The Memory guard stops new previews from being queued while memory is short.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const art = @import("../model/artifacts.zig");
const prev = @import("../model/artpreview.zig");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");

const gpa = std.heap.c_allocator;

/// The size of a made thumbnail, in pixels.
const thumb_w: f64 = 520;
const thumb_h: f64 = 240;
/// Previews kept in memory; the least recently drawn go first and come back from the cache folder.
const max_slots = 80;
const max_queue = 48;

pub const Thumb = union(enum) {
    /// Nothing yet (queued, being made, failed or paused): the card draws its kind symbol.
    none,
    image: u.Id,
    /// Preview lines: see model/artpreview.zig.
    text: []const u8,
};

const Kind = enum { page, image };

const Slot = struct {
    key: [32]u8,
    loading: bool = true,
    failed: bool = false,
    image: u.Id = null,
    text: []u8 = &.{},
    used: u64 = 0,
};

const Job = struct {
    key: [32]u8,
    kind: Kind,
    render: art.Render,
    path: [700]u8,
    path_len: usize,
    pdf: bool,
    ok: bool = false,
};

var slots: std.ArrayList(Slot) = .empty;
var queue: std.ArrayList(*Job) = .empty;
var running = false;
var tick: u64 = 0;
/// Called on the main thread when a preview arrived: the library redraws.
pub var on_ready: ?*const fn () void = null;

fn cacheDir(buf: []u8) ?[:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/Library/Caches/{s}/artifact-thumbs", .{ fsutil.home(), if (@import("build_options").dev) "MeowTerm Dev" else "MeowTerm" }, 0) catch null;
}

fn cacheFile(buf: []u8, key: []const u8, kind: Kind) ?[:0]const u8 {
    var dir: [400]u8 = undefined;
    const d = cacheDir(&dir) orelse return null;
    var nb: [80]u8 = undefined;
    const name = nameOf(&nb, key, kind) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

fn nameOf(buf: []u8, key: []const u8, kind: Kind) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}-{s}.{s}", .{ key, prev.version, if (kind == .image) "png" else "txt" }) catch null;
}

fn findSlot(key: []const u8) ?*Slot {
    for (slots.items) |*s| if (std.mem.eql(u8, &s.key, key)) return s;
    return null;
}

fn freeSlot(s: *Slot) void {
    if (s.image != null) u.obj(s.image).msgSend(void, "release", .{});
    gpa.free(s.text);
}

fn evict() void {
    while (slots.items.len > max_slots) {
        var oldest: ?usize = null;
        for (slots.items, 0..) |s, i| {
            if (s.loading) continue;
            if (oldest == null or s.used < slots.items[oldest.?].used) oldest = i;
        }
        const i = oldest orelse return;
        freeSlot(&slots.items[i]);
        _ = slots.swapRemove(i);
    }
}

fn kindOf(e: art.Entry) Kind {
    return if (e.render == .image or std.ascii.eqlIgnoreCase(art.extOf(e.path), "pdf")) .image else .page;
}

/// The preview of `e` if one is ready. Otherwise queues one (unless `paused`, the Memory guard) and returns `.none`.
/// Main thread only, cheap enough for every draw.
pub fn lookup(e: art.Entry, paused: bool) Thumb {
    tick += 1;
    const key = e.hash[0..32];
    if (findSlot(key)) |s| {
        s.used = tick;
        if (s.loading or s.failed) return .none;
        if (s.image != null) return .{ .image = s.image };
        if (s.text.len > 0) return .{ .text = s.text };
        return .none;
    }
    if (paused or queue.items.len >= max_queue or e.path.len == 0 or e.path.len >= 700) return .none;
    const job = gpa.create(Job) catch return .none;
    job.* = .{ .key = e.hash[0..32].*, .kind = kindOf(e), .render = e.render, .path = undefined, .path_len = e.path.len, .pdf = std.ascii.eqlIgnoreCase(art.extOf(e.path), "pdf") };
    @memcpy(job.path[0..e.path.len], e.path);
    slots.append(gpa, .{ .key = job.key, .used = tick }) catch {
        gpa.destroy(job);
        return .none;
    };
    queue.append(gpa, job) catch {
        _ = slots.pop();
        gpa.destroy(job);
        return .none;
    };
    startNext();
    return .none;
}

fn startNext() void {
    if (running or queue.items.len == 0) return;
    const job = queue.orderedRemove(0);
    running = true;
    const t = std.Thread.spawn(.{}, worker, .{job}) catch {
        running = false;
        finishSlot(job, false);
        gpa.destroy(job);
        return;
    };
    t.detach();
}

fn worker(job: *Job) void {
    const pool = u.cls("NSAutoreleasePool").msgSend(objc.Object, "new", .{});
    defer pool.msgSend(void, "drain", .{});
    job.ok = make(job);
    u.onMain(job, done);
}

fn done(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(job);
    running = false;
    finishSlot(job, job.ok);
    startNext();
    if (on_ready) |f| f();
}

/// Loads what the worker made (a small PNG or text file) into the slot.
fn finishSlot(job: *const Job, ok: bool) void {
    const s = findSlot(&job.key) orelse return;
    s.loading = false;
    if (!ok) {
        s.failed = true;
        return;
    }
    var fb: [700]u8 = undefined;
    const file = cacheFile(&fb, &job.key, job.kind) orelse {
        s.failed = true;
        return;
    };
    switch (job.kind) {
        .image => {
            const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(file).value});
            if (img == null) s.failed = true else s.image = img;
        },
        .page => {
            const bytes = fsutil.readFile(gpa, file, 8 * 1024) orelse {
                s.failed = true;
                return;
            };
            s.text = bytes;
        },
    }
    evict();
}

// The worker side

fn make(job: *const Job) bool {
    var fb: [700]u8 = undefined;
    const file = cacheFile(&fb, &job.key, job.kind) orelse return false;
    if (fsutil.exists(file)) return true;
    paths.makeParents(file);
    var pb: [701]u8 = undefined;
    const src = std.fmt.bufPrintSentinel(&pb, "{s}", .{job.path[0..job.path_len]}, 0) catch return false;
    switch (job.kind) {
        .image => return renderPng(src, file, job.pdf),
        .page => {
            const bytes = fsutil.readFile(gpa, src, prev.max_read) orelse return false;
            defer gpa.free(bytes);
            const text = (switch (job.render) {
                .html => prev.fromHtml(gpa, bytes),
                .markdown => prev.fromMarkdown(gpa, bytes),
                else => prev.fromText(gpa, bytes),
            }) catch return false;
            defer gpa.free(text);
            // An empty preview is still a result: the card then shows its kind symbol.
            return fsutil.writeAtomic(file, if (text.len == 0) "T\n" else text);
        },
    }
}

/// An image file, or the first page of a PDF, drawn to a PNG that fits in 520 x 240 pixels. Off the main thread, into a
/// private bitmap: no window or view is involved. False when the file cannot be read as an image.
fn renderPng(src: [:0]const u8, dst: [:0]const u8, pdf: bool) bool {
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(src).value});
    if (img == null) return false;
    defer u.obj(img).msgSend(void, "release", .{});
    const size = u.obj(img).getProperty(u.Size, "size");
    if (!(size.w >= 1 and size.h >= 1)) return false;
    // Fit inside the box; small images are shown at most twice their size.
    const scale = @min(@min(thumb_w / size.w, thumb_h / size.h), 2.0);
    const pw: i64 = @intFromFloat(@max(1, @ceil(size.w * scale)));
    const ph: i64 = @intFromFloat(@max(1, @ceil(size.h * scale)));
    const rep = u.cls("NSBitmapImageRep").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bytesPerRow:bitsPerPixel:", .{
        @as(?*anyopaque, null), pw, ph, @as(i64, 8), @as(i64, 4), true, false, u.str("NSDeviceRGBColorSpace").value, @as(i64, 0), @as(i64, 0),
    });
    if (rep == null) return false;
    defer u.obj(rep).msgSend(void, "release", .{});
    const gc = u.cls("NSGraphicsContext").msgSend(u.Id, "graphicsContextWithBitmapImageRep:", .{rep});
    if (gc == null) return false;
    const gcc = u.cls("NSGraphicsContext");
    gcc.msgSend(void, "saveGraphicsState", .{});
    gcc.msgSend(void, "setCurrentContext:", .{gc});
    const whole = u.Rect{ .x = 0, .y = 0, .w = @floatFromInt(pw), .h = @floatFromInt(ph) };
    if (pdf) {
        // A PDF page has no background of its own.
        u.cls("NSColor").msgSend(objc.Object, "whiteColor", .{}).msgSend(void, "set", .{});
        u.rectFill(whole);
    }
    // NSCompositingOperationSourceOver = 2
    u.obj(img).msgSend(void, "drawInRect:fromRect:operation:fraction:", .{ whole, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1) });
    gcc.msgSend(void, "restoreGraphicsState", .{});
    // NSBitmapImageFileTypePNG = 4
    const dict = u.cls("NSDictionary").msgSend(objc.Object, "dictionary", .{});
    const data = u.obj(rep).msgSend(u.Id, "representationUsingType:properties:", .{ @as(u64, 4), dict.value });
    if (data == null) return false;
    var tb: [720]u8 = undefined;
    const tmp = std.fmt.bufPrintSentinel(&tb, "{s}.tmp", .{dst}, 0) catch return false;
    if (!u.obj(data).msgSend(bool, "writeToFile:atomically:", .{ u.strn(tmp).value, true })) return false;
    return std.c.rename(tmp, dst) == 0;
}
