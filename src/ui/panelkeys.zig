//! Keyboard and VoiceOver for the panels that draw their own buttons (custom themes, the account card, the update window).
//! A panel lists its buttons once, in reading order, as stops; Tab, the arrow keys, the focus ring and VoiceOver all read
//! that list, so a button cannot be in one and missing from another.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const a11y = @import("a11y.zig");
const draw = @import("draw.zig");
const wnd = @import("window.zig");
const look = @import("look.zig");
const overlay = @import("overlay.zig");
const lay = @import("overlay_layout.zig");

pub const Stop = struct { id: i32, label: []const u8, rect: u.Rect, radius: f64 = 8, role: [:0]const u8 = a11y.roles.button, selected: bool = false };

/// `none` is "no stop has the keyboard": the panel was just opened or the mouse was used.
pub const none: i32 = std.math.minInt(i32);

pub const Did = enum {
    /// Not a key of the stops.
    ignored,
    /// Another stop has the keyboard now: draw again.
    moved,
    /// Return or Space on the current stop.
    press,
    /// Tab went past the last stop, or Shift Tab before the first.
    leave,
};

/// The stop `d` steps from the current one. Tab leaves at the ends, an arrow key stops there.
fn move(stops: []const Stop, at: *i32, back: bool, may_leave: bool) Did {
    if (stops.len == 0) return .leave;
    const i = indexOf(stops, at.*) orelse {
        at.* = stops[if (back) stops.len - 1 else 0].id;
        return .moved;
    };
    if ((back and i == 0) or (!back and i + 1 == stops.len)) {
        if (!may_leave) return .moved;
        at.* = none;
        return .leave;
    }
    at.* = stops[if (back) i - 1 else i + 1].id;
    return .moved;
}

fn indexOf(stops: []const Stop, id: i32) ?usize {
    for (stops, 0..) |s, i| if (s.id == id) return i;
    return null;
}

/// Shows `view`, drawn in a `w` by `h` space, in the middle of the window at the zoom level; smaller when the window has no
/// room for that. False when it could not be shown (`closed` has not run).
pub fn show(ns: objc.Object, view: objc.Object, w: f64, h: f64, closed: overlay.CloseFn) bool {
    const b = overlay.hostBounds(overlay.hostFor(ns) orelse return false);
    const s = @min(look.scale, (b.w - 16) / w, (b.h - 16) / h);
    if (!overlay.showPopover(ns, view, lay.centered(w * s, h * s, b), true, view.value, closed)) return false;
    view.msgSend(void, "setBoundsSize:", .{u.Size{ .w = w, .h = h }});
    return true;
}

/// What the key event does to the stops; `at` is the id that has the keyboard.
pub fn key(ev: u.Id, stops: []const Stop, at: *i32) Did {
    const e = u.obj(ev);
    const shift = e.getProperty(u64, "modifierFlags") & (1 << 17) != 0;
    return switch (e.getProperty(u16, "keyCode")) {
        48 => move(stops, at, shift, true),
        123, 126 => move(stops, at, true, false),
        124, 125 => move(stops, at, false, false),
        36, 49, 76 => if (indexOf(stops, at.*) != null) .press else .ignored,
        else => .ignored,
    };
}

pub fn ring(stops: []const Stop, at: i32) void {
    const i = indexOf(stops, at) orelse return;
    draw.focusRing(stops[i].rect, stops[i].radius, wnd.palette);
}

/// The VoiceOver children of `view`. A press goes to the function registered with `a11y.registerPress` for `prefix`, with
/// the id as text (`idOf`).
pub fn children(view: u.Id, prefix: []const u8, stops: []const Stop) u.Id {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const specs = a.alloc(a11y.Spec, stops.len) catch return null;
    for (stops, specs) |s, *o| o.* = .{ .role = s.role, .label = s.label, .rect = s.rect, .selected = s.selected, .ident = std.fmt.allocPrint(a, "{s}{d}", .{ prefix, s.id }) catch "" };
    return a11y.elements(u.obj(view), specs);
}

pub fn idOf(rest: []const u8) i32 {
    return std.fmt.parseInt(i32, rest, 10) catch none;
}

test "Tab walks the stops and leaves at the ends, arrows stay" {
    const r = u.Rect{ .x = 0, .y = 0, .w = 1, .h = 1 };
    const s = [_]Stop{ .{ .id = 5, .label = "a", .rect = r }, .{ .id = 9, .label = "b", .rect = r } };
    var at: i32 = none;
    try std.testing.expectEqual(Did.moved, move(&s, &at, false, true));
    try std.testing.expectEqual(@as(i32, 5), at);
    try std.testing.expectEqual(Did.moved, move(&s, &at, false, true));
    try std.testing.expectEqual(@as(i32, 9), at);
    try std.testing.expectEqual(Did.moved, move(&s, &at, false, false));
    try std.testing.expectEqual(@as(i32, 9), at);
    try std.testing.expectEqual(Did.leave, move(&s, &at, false, true));
    try std.testing.expectEqual(none, at);
    try std.testing.expectEqual(Did.moved, move(&s, &at, true, true));
    try std.testing.expectEqual(@as(i32, 9), at);
}
