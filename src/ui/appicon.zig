//! The app icon picked in Settings, Appearance (`app-icon`). The four PNGs are in
//! `Contents/Resources/icons/<id>.png` (scripts/bundle.sh). `apply` sets the Dock icon of the running
//! app; the Finder icon stays the MeowTerm.icns made from the default.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const config = @import("../app/config.zig");
const runtime = @import("../ghostty/runtime.zig");
const customicon = @import("customicon.zig");

/// MeowTerm Dev only: an orange ribbon with "DEV" across the bottom of the Dock icon.
fn devBadge(img: u.Id) void {
    const im = u.obj(img);
    const sz = im.getProperty(u.Size, "size");
    if (sz.w < 16 or sz.h < 16) return;
    im.msgSend(void, "lockFocus", .{});
    u.cls("NSColor").msgSend(objc.Object, "colorWithSRGBRed:green:blue:alpha:", .{ @as(f64, 1), @as(f64, 0.45), @as(f64, 0.05), @as(f64, 0.96) })
        .msgSend(void, "setFill", .{});
    u.cls("NSBezierPath").msgSend(void, "fillRect:", .{u.Rect{ .x = 0, .y = sz.h * 0.08, .w = sz.w, .h = sz.h * 0.26 }});
    const attrs = u.cls("NSMutableDictionary").msgSend(objc.Object, "dictionary", .{});
    attrs.msgSend(void, "setObject:forKey:", .{ u.cls("NSFont").msgSend(objc.Object, "boldSystemFontOfSize:", .{sz.h * 0.2}).value, u.str("NSFont").value });
    attrs.msgSend(void, "setObject:forKey:", .{ u.cls("NSColor").msgSend(objc.Object, "whiteColor", .{}).value, u.str("NSColor").value });
    const label = u.str("DEV");
    const ts = label.msgSend(u.Size, "sizeWithAttributes:", .{attrs.value});
    label.msgSend(void, "drawAtPoint:withAttributes:", .{ u.Point{ .x = (sz.w - ts.w) / 2, .y = sz.h * 0.08 + (sz.h * 0.26 - ts.h) / 2 }, attrs.value });
    im.msgSend(void, "unlockFocus", .{});
}

var applied: ?config.AppIcon = null;
var applied_custom: [48]u8 = undefined;
var applied_custom_len: usize = 0;

/// Sets the application icon to the configured one. Does nothing when it is already shown, or when the
/// PNG is not in the bundle (a bare `zig-out/bin/meowterm` keeps the default icon).
pub fn apply() void {
    const want = runtime.settings.app_icon;
    const custom = runtime.settings.app_icon_custom;
    if (custom.len > 0) return applyCustom(custom);
    if (applied != null and applied.? == want and applied_custom_len == 0) return;
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).getProperty(objc.Object, "resourcePath");
    if (res.value == null) return;
    var pb: [900]u8 = undefined;
    const p = std.fmt.bufPrint(&pb, "{s}/icons/{s}.png", .{ u.utf8(res), want.id() }) catch return;
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(p).value});
    if (img == null) return;
    if (comptime @import("build_options").dev) devBadge(img);
    u.app().msgSend(void, "setApplicationIconImage:", .{img});
    u.obj(img).msgSend(void, "release", .{});
    applied = want;
    applied_custom_len = 0;
}

/// The user's own icon: its stored PNG when the file is there, else the picked cat stays.
fn applyCustom(id: []const u8) void {
    if (id.len > applied_custom.len) return;
    if (applied_custom_len == id.len and std.mem.eql(u8, applied_custom[0..id.len], id)) return;
    var pb: [900]u8 = undefined;
    const p = customicon.pathOf(&pb, id) orelse return;
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(p).value});
    if (img == null) return;
    if (comptime @import("build_options").dev) devBadge(img);
    u.app().msgSend(void, "setApplicationIconImage:", .{img});
    u.obj(img).msgSend(void, "release", .{});
    @memcpy(applied_custom[0..id.len], id);
    applied_custom_len = id.len;
    applied = null;
}
