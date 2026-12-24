//! Whole-UI zoom per display (R4). The level of each display is kept in `zoom.json` (model/zoom.zig);
//! the level in `look.scale` follows the display of the key window. A change rebuilds the Ghostty
//! config (the terminal font is the user's own size times the zoom) and lays every window out again.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const model = @import("../model/zoom.zig");
const paths = @import("../app/paths.zig");
const runtime = @import("../ghostty/runtime.zig");
const window = @import("window.zig");
const welcome = @import("welcome.zig");
const settings = @import("settings.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

/// The `NSScreenNumber` of the display a window is on, 0 when it has none.
pub fn displayOf(ns: objc.Object) u32 {
    var screen = ns.getProperty(u.Id, "screen");
    if (screen == null) screen = u.cls("NSScreen").msgSend(u.Id, "mainScreen", .{});
    if (screen == null) return 0;
    const desc = u.obj(screen).msgSend(objc.Object, "deviceDescription", .{});
    const num = desc.msgSend(u.Id, "objectForKey:", .{u.str("NSScreenNumber").value});
    if (num == null) return 0;
    return u.obj(num).msgSend(u32, "unsignedIntValue", .{});
}

fn filePath(buf: []u8) ?[:0]const u8 {
    var db: [600]u8 = undefined;
    const d = paths.supportDir(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/zoom.json", .{d}, 0) catch null;
}

fn readFile() ?[]u8 {
    var pb: [700]u8 = undefined;
    const p = filePath(&pb) orelse return null;
    return paths.readAll(gpa, p);
}

/// The saved level of the display a window is on.
pub fn levelFor(ns: objc.Object) f64 {
    const text = readFile();
    defer if (text) |t| gpa.free(t);
    return model.get(text orelse "", displayOf(ns));
}

/// Makes `look.scale` the level of the window's display. Called when a window becomes key, moves
/// to another display, or opens.
pub fn follow(w: *Win) void {
    const level = levelFor(w.ns);
    if (level != look.scale) apply(level);
}

/// The Welcome and Settings windows are drawn at 100 percent and scaled as a whole: the window is
/// `scale` times the base size and the content view's bounds stay at the base size, so custom
/// drawing, buttons, text fields and the overlay kit all scale, and mouse points convert back.
pub fn fitWindow(ns: objc.Object, base_w: f64, base_h: f64) void {
    ns.msgSend(void, "setContentSize:", .{u.Size{ .w = base_w * look.scale, .h = base_h * look.scale }});
    const cv = ns.getProperty(objc.Object, "contentView");
    cv.msgSend(void, "setBoundsSize:", .{u.Size{ .w = base_w, .h = base_h }});
}

fn apply(level: f64) void {
    look.scale = level;
    // The terminal font changes through the config; reloading also redraws the themed chrome.
    runtime.reload();
    window.relayoutAll();
    welcome.rezoom();
    @import("onboarding.zig").rezoom();
    settings.rezoom();
    u.log("zoom: {d} percent", .{model.percent(level)});
}

/// Sets and saves the level of the display of the key window.
pub fn set(level: f64) void {
    const w = window.current() orelse return;
    const s = model.clamp(level);
    const old = readFile();
    defer if (old) |t| gpa.free(t);
    if (model.set(gpa, old orelse "", displayOf(w.ns), s)) |fresh| {
        defer gpa.free(fresh);
        var pb: [700]u8 = undefined;
        if (filePath(&pb)) |p| _ = paths.writeAll(p, fresh);
    } else |_| {}
    if (s != look.scale) apply(s);
}

pub fn step(dir: i32) void {
    set(model.stepped(look.scale, dir));
}

pub fn reset() void {
    set(1);
}
