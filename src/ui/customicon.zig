//! Custom app icons (Settings > Appearance > Add your own). A picked or dropped PNG, JPEG or ICNS is decoded by the
//! system, cropped to a square from the middle and scaled to 1024 by 1024, and written as
//! `<support folder>/AppIcons/<id>.png`. The original file is never touched. The config key is `app-icon = custom:<id>`;
//! the Dock icon changes at runtime only (ui/appicon.zig), the Finder icon stays the one made at build time.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const config = @import("../app/config.zig");
const gpa = std.heap.c_allocator;

extern "c" fn arc4random_buf(buf: *anyopaque, n: usize) void;

pub const prefix = "custom:";
/// The most custom icons kept; a new one is refused until one is removed.
pub const max_icons = 8;
/// Largest source file read.
const max_bytes: usize = 24 * 1024 * 1024;
pub const side: f64 = 1024;

pub const validId = config.validIconId;

/// The id in a config value `custom:<id>`, or null.
pub fn idOfValue(v: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, v, prefix)) return null;
    const id = v[prefix.len..];
    return if (validId(id)) id else null;
}

fn dir(buf: []u8) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const d = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/AppIcons", .{d}, 0) catch null;
}

pub fn pathOf(buf: []u8, id: []const u8) ?[:0]const u8 {
    if (!validId(id)) return null;
    var db: [560]u8 = undefined;
    const d = dir(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}.png", .{ d, id }, 0) catch null;
}

/// The ids of the stored icons, oldest name first. Strings are owned by `a`.
pub fn list(a: std.mem.Allocator) [][]const u8 {
    var db: [560]u8 = undefined;
    const d = dir(&db) orelse return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var names = fsutil.listDir(a, d);
    defer fsutil.freeNames(a, &names);
    for (names.items) |n| {
        if (!std.mem.endsWith(u8, n, ".png")) continue;
        const id = n[0 .. n.len - 4];
        if (!validId(id)) continue;
        out.append(a, a.dupe(u8, id) catch continue) catch break;
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    return out.items;
}

pub const Error = error{ TooMany, NotImage, NotWritten, NoStore };

fn extOk(path: []const u8) bool {
    const e = std.fs.path.extension(path);
    for ([_][]const u8{ ".png", ".jpg", ".jpeg", ".icns" }) |x| if (std.ascii.eqlIgnoreCase(e, x)) return true;
    return false;
}

/// Reads `path`, makes the square icon and stores it. `out` receives the new id.
pub fn importFile(path: []const u8, out: *[16]u8) Error![]const u8 {
    if (!extOk(path)) return error.NotImage;
    const existing = list(gpa);
    defer {
        for (existing) |s| gpa.free(s);
        gpa.free(existing);
    }
    if (existing.len >= max_icons) return error.TooMany;
    var zb: [1024]u8 = undefined;
    const pz = std.fmt.bufPrintSentinel(&zb, "{s}", .{path}, 0) catch return error.NotImage;
    const img_id = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(pz).value});
    if (img_id == null) return error.NotImage;
    const img = u.obj(img_id);
    defer img.msgSend(void, "release", .{});
    const png = squarePng(img) orelse return error.NotImage;
    var rnd: [4]u8 = undefined;
    arc4random_buf(&rnd, 4);
    const id = std.fmt.bufPrint(out, "custom-{x}", .{rnd}) catch return error.NoStore;
    var pb: [700]u8 = undefined;
    const p = pathOf(&pb, id) orelse return error.NoStore;
    paths.makeParents(p);
    if (!paths.writeAll(p, png)) return error.NotWritten;
    return id;
}

/// The image cropped to a square from its middle and scaled to `side`, as PNG bytes (a view into an autoreleased NSData).
fn squarePng(img: objc.Object) ?[]const u8 {
    const size = img.getProperty(u.Size, "size");
    if (size.w < 16 or size.h < 16 or size.w > 20000 or size.h > 20000) return null;
    const s = @min(size.w, size.h);
    const px: i64 = @intFromFloat(side);
    const rep = u.cls("NSBitmapImageRep").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bytesPerRow:bitsPerPixel:", .{
        @as(?*anyopaque, null), px, px, @as(i64, 8), @as(i64, 4), true, false, u.str("NSCalibratedRGBColorSpace").value, @as(i64, 0), @as(i64, 0),
    });
    if (rep == null) return null;
    const r = u.obj(rep);
    defer r.msgSend(void, "release", .{});
    const ctx = u.cls("NSGraphicsContext").msgSend(u.Id, "graphicsContextWithBitmapImageRep:", .{rep});
    if (ctx == null) return null;
    u.cls("NSGraphicsContext").msgSend(void, "saveGraphicsState", .{});
    u.cls("NSGraphicsContext").msgSend(void, "setCurrentContext:", .{ctx});
    img.msgSend(void, "drawInRect:fromRect:operation:fraction:", .{
        u.Rect{ .x = 0, .y = 0, .w = side, .h = side },
        u.Rect{ .x = (size.w - s) / 2, .y = (size.h - s) / 2, .w = s, .h = s },
        @as(u64, 2),
        @as(f64, 1),
    });
    u.cls("NSGraphicsContext").msgSend(void, "restoreGraphicsState", .{});
    // NSBitmapImageFileTypePNG is 4.
    const data = r.msgSend(u.Id, "representationUsingType:properties:", .{ @as(u64, 4), u.cls("NSDictionary").msgSend(objc.Object, "dictionary", .{}).value });
    if (data == null) return null;
    const d = u.obj(data);
    const len = d.msgSend(u64, "length", .{});
    if (len == 0) return null;
    const bytes = d.msgSend([*]const u8, "bytes", .{});
    return bytes[0..len];
}

pub fn remove(id: []const u8) void {
    var pb: [700]u8 = undefined;
    if (pathOf(&pb, id)) |p| _ = std.c.unlink(p);
}

test "ids and config values" {
    try std.testing.expect(validId("custom-1a2b3c4d"));
    try std.testing.expect(!validId("../x"));
    try std.testing.expect(!validId("a"));
    try std.testing.expectEqualStrings("custom-1a2b3c4d", idOfValue("custom:custom-1a2b3c4d").?);
    try std.testing.expect(idOfValue("tuxedo-teal") == null);
    try std.testing.expect(idOfValue("custom:../etc") == null);
    try std.testing.expect(extOk("/a/b/Logo.PNG") and extOk("x.icns") and !extOk("x.gif"));
}
