//! The app icon picked in Settings, Appearance (`app-icon`). The four PNGs are in
//! `Contents/Resources/icons/<id>.png` (scripts/bundle.sh). `apply` sets the Dock icon of the running
//! app; the Finder icon stays the MeowTerm.icns made from the default.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const config = @import("../app/config.zig");
const runtime = @import("../ghostty/runtime.zig");

var applied: ?config.AppIcon = null;

/// Sets the application icon to the configured one. Does nothing when it is already shown, or when the
/// PNG is not in the bundle (a bare `zig-out/bin/meowterm` keeps the default icon).
pub fn apply() void {
    const want = runtime.settings.app_icon;
    if (applied != null and applied.? == want) return;
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).getProperty(objc.Object, "resourcePath");
    if (res.value == null) return;
    var pb: [900]u8 = undefined;
    const p = std.fmt.bufPrint(&pb, "{s}/icons/{s}.png", .{ u.utf8(res), want.id() }) catch return;
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(p).value});
    if (img == null) return;
    u.app().msgSend(void, "setApplicationIconImage:", .{img});
    u.obj(img).msgSend(void, "release", .{});
    applied = want;
}
