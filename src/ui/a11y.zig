//! VoiceOver for the custom-drawn parts: the sidebar rows, the overlay menu and dialogs have no
//! subviews, so each exposes its rows as accessibility elements built on demand. The wording is in
//! a11y_text.zig. An element's identifier says what Press does: `<prefix><rest>`, dispatched to the
//! function registered for the prefix (no per-element allocation).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;

pub const Spec = struct {
    role: [:0]const u8,
    label: []const u8,
    /// In the parent view's own coordinates (the views here are flipped).
    rect: u.Rect,
    selected: bool = false,
    enabled: bool = true,
    /// What the control is set to, read after the label: "On", "62 percent".
    value: []const u8 = "",
    ident: []const u8 = "",
    /// Set for a check box or a switch.
    checked: ?bool = null,
};

pub const PressFn = *const fn (rest: []const u8) void;

const Route = struct { prefix: []const u8, f: PressFn };
var routes: [40]Route = undefined;
var route_n: usize = 0;

pub fn registerPress(prefix: []const u8, f: PressFn) void {
    for (routes[0..route_n]) |r| if (std.mem.eql(u8, r.prefix, prefix)) return;
    if (route_n >= routes.len) return;
    routes[route_n] = .{ .prefix = prefix, .f = f };
    route_n += 1;
}

/// The function and the rest of an identifier for `ident`, or null.
pub fn routeFor(ident: []const u8) ?struct { f: PressFn, rest: []const u8 } {
    for (routes[0..route_n]) |r| if (std.mem.startsWith(u8, ident, r.prefix)) return .{ .f = r.f, .rest = ident[r.prefix.len..] };
    return null;
}

var element_class: ?objc.Class = null;

fn performPress(self: u.Id, _: u.Sel) callconv(.c) bool {
    const ident = u.utf8(u.obj(self).msgSend(objc.Object, "accessibilityIdentifier", .{}));
    const r = routeFor(ident) orelse return false;
    r.f(r.rest);
    return true;
}

fn elementClass() objc.Class {
    return element_class orelse blk: {
        element_class = u.defineClass("NSAccessibilityElement", "MTAXElement", null, .{.{ "accessibilityPerformPress", performPress }}, null);
        break :blk element_class.?;
    };
}

fn screenRect(view: objc.Object, r: u.Rect) u.Rect {
    const in_win = view.msgSend(u.Rect, "convertRect:toView:", .{ r, @as(?*anyopaque, null) });
    const win = view.getProperty(u.Id, "window");
    if (win == null) return in_win;
    return u.obj(win).msgSend(u.Rect, "convertRectToScreen:", .{in_win});
}

/// An NSArray of elements for `specs`, children of `parent`. Labels are copied.
pub fn elements(parent: objc.Object, specs: []const Spec) u.Id {
    const arr = u.cls("NSMutableArray").msgSend(objc.Object, "array", .{});
    const cls = elementClass();
    for (specs) |s| {
        const el = cls.msgSend(objc.Object, "accessibilityElementWithRole:frame:label:parent:", .{
            u.str(s.role).value, screenRect(parent, s.rect), u.strn(s.label).value, parent.value,
        });
        if (s.ident.len > 0) el.msgSend(void, "setAccessibilityIdentifier:", .{u.strn(s.ident).value});
        if (s.value.len > 0) el.msgSend(void, "setAccessibilityValue:", .{u.strn(s.value).value});
        if (s.selected) el.msgSend(void, "setAccessibilitySelected:", .{true});
        if (!s.enabled) el.msgSend(void, "setAccessibilityEnabled:", .{false});
        if (s.checked) |on| el.msgSend(void, "setAccessibilityValue:", .{u.cls("NSNumber").msgSend(objc.Object, "numberWithBool:", .{on}).value});
        arr.msgSend(void, "addObject:", .{el.value});
    }
    return arr.value;
}

extern fn NSAccessibilityPostNotificationWithUserInfo(element: u.Id, name: u.Id, info: u.Id) void;

/// The last words given to `announce`, for the test build.
pub var last_said: [200]u8 = undefined;
pub var last_said_len: usize = 0;

/// VoiceOver says `text` once, without moving its focus. `ns` is the window the words belong to. `urgent` interrupts what it says.
pub fn announce(ns: objc.Object, text: []const u8, urgent: bool) void {
    if (text.len == 0) return;
    if (u.test_mode) {
        last_said_len = @min(text.len, last_said.len);
        @memcpy(last_said[0..last_said_len], text[0..last_said_len]);
    }
    const info = u.cls("NSMutableDictionary").msgSend(objc.Object, "dictionary", .{});
    info.msgSend(void, "setObject:forKey:", .{ u.strn(text).value, u.str("AXAnnouncementKey").value });
    info.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithInteger:", .{@as(i64, if (urgent) 90 else 50)}).value, u.str("AXPriorityKey").value });
    NSAccessibilityPostNotificationWithUserInfo(ns.value, u.str("AXAnnouncementRequested").value, info.value);
}

// Methods a container view adds to its class. `role` is an NSAccessibility role string.

pub fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

pub fn roleList(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("AXList").value;
}

pub fn roleGroup(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("AXGroup").value;
}

pub fn roleMenu(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("AXMenu").value;
}

pub const roles = struct {
    pub const button: [:0]const u8 = "AXButton";
    pub const menu_item: [:0]const u8 = "AXMenuItem";
    pub const radio: [:0]const u8 = "AXRadioButton";
    pub const checkbox: [:0]const u8 = "AXCheckBox";
    pub const text: [:0]const u8 = "AXStaticText";
    pub const heading: [:0]const u8 = "AXHeading";
    pub const field: [:0]const u8 = "AXTextField";
};

extern "c" fn NSAccessibilityPostNotification(element: u.Id, name: u.Id) void;

/// Tells VoiceOver that what `view` shows has been replaced, so it reads the new content.
pub fn changed(view: objc.Object) void {
    NSAccessibilityPostNotification(view.value, u.str("AXLayoutChanged").value);
}
