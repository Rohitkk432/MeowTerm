const std = @import("std");
pub const objc = @import("objc");

pub const Point = extern struct { x: f64, y: f64 };
pub const Size = extern struct { w: f64, h: f64 };
pub const Rect = extern struct { x: f64, y: f64, w: f64, h: f64 };
pub const Range = extern struct { location: u64, length: u64 };

pub const not_found: u64 = std.math.maxInt(i64);

pub const Id = objc.c.id;
pub const Sel = objc.c.SEL;

pub fn cls(name: [:0]const u8) objc.Class {
    return objc.getClass(name) orelse std.debug.panic("missing class {s}", .{name});
}

pub fn str(s: [:0]const u8) objc.Object {
    return cls("NSString").msgSend(objc.Object, "stringWithUTF8String:", .{s.ptr});
}

pub fn obj(id: Id) objc.Object {
    return objc.Object.fromId(id);
}

/// UTF-8 bytes of an NSString. Valid until the string is released.
pub fn utf8(s: objc.Object) []const u8 {
    const p = s.msgSend(?[*:0]const u8, "UTF8String", .{}) orelse return "";
    return std.mem.span(p);
}

/// Defines and registers an NSObject or view subclass. `methods` is a tuple of .{ selector, fn }.
pub fn defineClass(super: []const u8, name: [:0]const u8, ivar: ?[:0]const u8, comptime methods: anytype, protocol: ?[:0]const u8) objc.Class {
    var superz: [64:0]u8 = undefined;
    @memcpy(superz[0..super.len], super);
    superz[super.len] = 0;
    const class = objc.allocateClassPair(cls(superz[0..super.len :0]), name) orelse std.debug.panic("class {s} exists", .{name});
    if (ivar) |iv| if (!class.addIvar(iv)) @panic("addIvar");
    inline for (methods) |m| {
        if (!class.addMethod(m[0], m[1])) std.debug.panic("addMethod {s}", .{m[0]});
    }
    if (protocol) |p| {
        const proto = objc.c.objc_getProtocol(p) orelse std.debug.panic("no protocol {s}", .{p});
        const added = objc.c.class_addProtocol(class.value, proto);
        if (@TypeOf(added) == bool and !added) std.debug.panic("addProtocol {s}", .{p});
    }
    objc.registerClassPair(class);
    return class;
}

extern var _dispatch_main_q: anyopaque;
extern fn dispatch_async_f(queue: *anyopaque, ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;

pub fn onMain(ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void {
    dispatch_async_f(&_dispatch_main_q, ctx, work);
}

var flip_cls: ?objc.Class = null;
fn flippedYes(_: Id, _: Sel) callconv(.c) bool {
    return true;
}

/// A plain NSView subclass whose coordinates run top-down.
pub fn defineFlip() objc.Class {
    return flip_cls orelse blk: {
        flip_cls = defineClass("NSView", "MTFlippedView", null, .{.{ "isFlipped", flippedYes }}, null);
        break :blk flip_cls.?;
    };
}

pub fn log(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("[meowterm] " ++ fmt ++ "\n", args);
    @import("log.zig").info("app", fmt, args);
}

/// A new autoreleased NSString from UTF-8 bytes that need no terminator.
pub fn strn(s: []const u8) objc.Object {
    const ns = cls("NSString").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithBytes:length:encoding:", .{ s.ptr, @as(u64, s.len), @as(u64, 4) });
    return ns.msgSend(objc.Object, "autorelease", .{});
}

extern fn NSRectFill(rect: Rect) void;
pub const rectFill = NSRectFill;
extern fn NSRectClip(rect: Rect) void;
pub const rectClip = NSRectClip;

pub fn nsColor(r: f64, g: f64, b: f64, a: f64) objc.Object {
    return cls("NSColor").msgSend(objc.Object, "colorWithSRGBRed:green:blue:alpha:", .{ r, g, b, a });
}

/// True only in the E2E build (`-Dtest-mode`, docs/dev-notes/e2e/E2E-SPEC.md).
pub const test_mode = @import("build_options").test_mode;

/// `activateIgnoringOtherApps:`. The E2E build never activates: the app must not take the focus.
pub fn activate() void {
    if (test_mode) return;
    app().msgSend(void, "activateIgnoringOtherApps:", .{true});
}

pub fn app() objc.Object {
    return cls("NSApplication").msgSend(objc.Object, "sharedApplication", .{});
}

extern fn dispatch_time(when: u64, delta: i64) u64;
extern fn dispatch_after_f(when: u64, queue: *anyopaque, ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void;

/// False while the window is fully covered, minimised or on another Space: nothing it draws can be seen.
/// (NSWindowOcclusionStateVisible is 2.)
pub fn windowShown(ns: objc.Object) bool {
    return ns.getProperty(u64, "occlusionState") & 2 != 0;
}

pub fn onMainAfter(ms: u64, ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void {
    dispatch_after_f(dispatch_time(0, @intCast(ms * std.time.ns_per_ms)), &_dispatch_main_q, ctx, work);
}

extern "c" fn clock_gettime_nsec_np(clock_id: c_int) u64;

/// A monotonic clock in milliseconds (CLOCK_UPTIME_RAW), for measuring a few frames.
pub fn nowMs() i64 {
    return @intCast(clock_gettime_nsec_np(8) / 1_000_000);
}

/// `performKeyEquivalent:` for the root view of a window that is not a terminal window (Settings,
/// Welcome): Cmd+W closes that window. Without it the main menu's Close acts on a terminal window
/// (`window.current()` skips windows it does not own), so Cmd+W in Settings closed a terminal.
pub fn closeOnCmdW(self: Id, _: Sel, ev: Id) callconv(.c) bool {
    const e = obj(ev);
    if (e.getProperty(u64, "type") != 10) return false;
    // shift | ctrl | alt | cmd; key code 13 is W on every layout's physical key.
    const flags = e.getProperty(u64, "modifierFlags") & ((1 << 17) | (1 << 18) | (1 << 19) | (1 << 20));
    if (flags != (1 << 20) or e.getProperty(u16, "keyCode") != 13) return false;
    const win = obj(self).getProperty(Id, "window");
    if (win == null) return false;
    obj(win).msgSend(void, "performClose:", .{@as(?*anyopaque, null)});
    return true;
}

/// N5: set from the `overlay-scrollers` setting when the config loads.
pub var overlay_scrollers = true;

/// The thin overlay scroller on a scroll view (NSScrollerStyleOverlay = 1), whatever the system's own scroll bar setting is.
/// A view made before the setting changed keeps its style until it is made again.
pub fn overlayScroller(sv: objc.Object) void {
    if (overlay_scrollers) sv.msgSend(void, "setScrollerStyle:", .{@as(i64, 1)});
}
