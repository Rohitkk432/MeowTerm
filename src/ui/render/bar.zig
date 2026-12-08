//! The floating toolbar of a renderer: one panel holding tool
//! groups at the bottom centre of a view. Used by the image, PDF and media panes. The caller gives the items and a
//! callback that gets the tag of the one clicked; text is copied, so a caller may format it into a scratch buffer.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const theme = @import("../theme.zig");
const overlay = @import("../overlay.zig");
const c = @import("common.zig");

const gpa = std.heap.c_allocator;
pub const max_items = 24;
const text_cap = 40;

pub const Kind = enum { icon, label, rule, swatch, button, field };

pub const Item = struct {
    kind: Kind,
    sym: [:0]const u8 = "",
    text: []const u8 = "",
    tag: i64 = 0,
    on: bool = false,
    enabled: bool = true,
    /// A swatch's colour and whether it is the chosen one (`on`).
    color: ?theme.Color = null,
    /// A button that is the main action (the text colour as ground).
    prominent: bool = false,
    /// A label's own colour: the text colour; else secondary.
    strong: bool = false,
    /// A field's width, and for `.field` with `on`: the box around it (the find bar's), `danger` its line.
    w: f64 = 0,
    danger: bool = false,
    tip: []const u8 = "",
};

pub const ClickFn = *const fn (ctx: ?*anyopaque, tag: i64) void;

pub const Bar = struct {
    view: objc.Object,
    ctx: ?*anyopaque,
    on_click: ClickFn,
    items: [max_items]Item = undefined,
    texts: [max_items][text_cap]u8 = undefined,
    n: usize = 0,
    rects: [max_items]u.Rect = undefined,
    hot: ?usize = null,
    width: f64 = 0,
    /// At the top right of the pane (a find bar), not the bottom centre.
    top_right: bool = false,
};

var class: ?objc.Class = null;

fn barOf(self: u.Id) ?*Bar {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

const icon_w: f64 = 28;
const pad_v: f64 = 6;
const pad_h: f64 = 8;

fn z(v: f64) f64 {
    return look.z(v);
}

fn itemWidth(it: *const Item) f64 {
    return switch (it.kind) {
        .icon => z(icon_w),
        // A label with `w` has a fixed box (the zoom label, the reference design `zoomLabel` 44 wide) so the bar does not jump as the text changes.
        .label => if (it.w > 0) z(it.w) else draw.textWidth(it.text, z(look.font.label), .regular) + z(look.space.sm) * 2,
        .rule => z(1) + 2 * z(look.space.sm),
        .swatch => z(24),
        .button => draw.textWidth(it.text, z(look.font.body), .medium) + z(24),
        // The caller puts a text field over the rect; its width is `text`'s length in points, in characters.
        .field => if (it.w > 0) z(it.w) else z(36),
    };
}

/// The bar with `items`; the view is not in a parent yet. Free it with `destroy`.
pub fn create(ctx: ?*anyopaque, on_click: ClickFn) ?*Bar {
    if (class == null) class = u.defineClass("NSView", "MTRenderBar", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawBar },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    const b = gpa.create(Bar) catch return null;
    const view = class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = z(icon_w + 2 * pad_v) }});
    b.* = .{ .view = view, .ctx = ctx, .on_click = on_click };
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(b))));
    // Over the pane, centred, 16 up from its bottom as the pane resizes (the parent is flipped: a flexible top margin).
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 4 | 8)});
    b.top_right = false;
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    overlay.registerUndoableTooltip(view, tipFor);
    return b;
}

/// A find bar: the top right of its pane, as the pane resizes.
pub fn pinTopRight(b: *Bar) void {
    b.top_right = true;
    b.view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 32)});
}

pub fn destroy(b: *Bar) void {
    overlay.unregisterTooltip(b.view);
    b.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    b.view.msgSend(void, "removeFromSuperview", .{});
    gpa.destroy(b);
}

/// Replaces the items; the bar is as wide as they need and stays centred in its parent.
pub fn setItems(b: *Bar, items: []const Item) void {
    b.n = @min(items.len, max_items);
    var x = z(pad_h);
    for (items[0..b.n], 0..) |it, i| {
        b.items[i] = it;
        const k = @min(it.text.len, text_cap);
        @memcpy(b.texts[i][0..k], it.text[0..k]);
        b.items[i].text = b.texts[i][0..k];
        const w = itemWidth(&b.items[i]);
        b.rects[i] = .{ .x = x, .y = z(pad_v), .w = w, .h = z(icon_w) };
        x += w + z(look.space.xxs);
    }
    b.width = x - z(look.space.xxs) + z(pad_h);
    const parent = b.view.getProperty(u.Id, "superview");
    var f = b.view.getProperty(u.Rect, "frame");
    f.w = b.width;
    f.h = z(icon_w + 2 * pad_v);
    if (parent != null) {
        const pb = u.obj(parent).getProperty(u.Rect, "bounds");
        f.x = if (b.top_right) pb.w - z(12) - f.w else (pb.w - f.w) / 2;
        f.y = if (b.top_right) z(look.space.md) else pb.h - z(16) - f.h;
    }
    b.view.msgSend(void, "setFrame:", .{f});
    b.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Where item `i` is, in the bar's coordinates (for a field the caller puts over it).
pub fn rectOf(b: *const Bar, i: usize) u.Rect {
    return b.rects[i];
}

fn drawBar(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const b = barOf(self) orelse return;
    const p = c.pal();
    const bounds = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRound(bounds, z(look.radius.panel), p.surface, 1);
    draw.strokeRound(bounds, z(look.radius.panel), p.text, look.alpha.border, look.stroke.hairline);
    for (b.items[0..b.n], 0..) |it, i| {
        const r = b.rects[i];
        const hot = b.hot != null and b.hot.? == i and it.enabled;
        switch (it.kind) {
            .icon => {
                if (it.on) draw.fillRound(r, z(look.radius.chip), p.surface_hover, 1) else if (hot) draw.fillRound(r, z(look.radius.chip), p.surface_hover, look.alpha.tool_hover);
                draw.symbolAt(it.sym, r.x + r.w / 2, r.y + r.h / 2, z(look.font.body), look.weight.regular, if (!it.enabled) p.tertiary else if (it.on or hot) p.text else p.secondary, 1);
            },
            .label => {
                if (hot and it.tag != 0) draw.fillRound(r, z(look.radius.chip), p.surface_hover, look.alpha.tool_hover);
                const tw = draw.textWidth(it.text, z(look.font.label), .regular);
                draw.textMid(it.text, r.x + (r.w - tw) / 2, r.y + r.h / 2, tw + 2, z(look.font.label), if (it.strong) p.text else p.secondary, .regular);
            },
            .rule => draw.fillRect(.{ .x = r.x + r.w / 2 - 0.5, .y = r.y + (r.h - z(18)) / 2, .w = 1, .h = z(18) }, p.text, look.alpha.border),
            .swatch => {
                const d = z(12);
                if (it.color) |col| draw.fillDot(r.x + r.w / 2, r.y + r.h / 2, d, col);
                if (it.on) draw.strokeDot(r.x + r.w / 2, r.y + r.h / 2, d + 2 * z(3), p.text, 1, 1.5);
            },
            .button => {
                if (it.prominent) {
                    draw.fillRound(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }, z(look.radius.control), p.text, if (hot) 0.85 else if (it.enabled) 1 else 0.4);
                } else {
                    draw.fillRound(r, z(look.radius.control), if (hot) p.surface_hover else p.surface, 1);
                    draw.strokeRound(r, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
                }
                draw.textMid(it.text, r.x + z(12), r.y + r.h / 2, r.w - z(24), z(look.font.body), if (it.prominent) p.background else p.text, .medium);
            },
            .field => if (it.on) {
                draw.fillRound(r, z(look.radius.chip), p.background, 1);
                draw.strokeRound(r, z(look.radius.chip), if (it.danger) p.danger else p.text, if (it.danger) 1 else look.alpha.border, look.stroke.hairline);
            },
        }
    }
}

fn hitAt(b: *const Bar, p: u.Point) ?usize {
    for (b.rects[0..b.n], 0..) |r, i| {
        if (p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h) return i;
    }
    return null;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const b = barOf(self) orelse return;
    const i = hitAt(b, pointOf(self, ev)) orelse return;
    const it = b.items[i];
    if (!it.enabled or it.kind == .rule or it.kind == .field or (it.kind == .label and it.tag == 0)) return;
    b.on_click(b.ctx, it.tag);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const b = barOf(self) orelse return;
    const h = hitAt(b, pointOf(self, ev));
    if (h != b.hot) {
        b.hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const b = barOf(self) orelse return;
    if (b.hot != null) {
        b.hot = null;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn tipFor(view: u.Id, p: u.Point) ?[]const u8 {
    const b = barOf(view) orelse return null;
    const i = hitAt(b, p) orelse return null;
    const t = b.items[i].tip;
    return if (t.len == 0) null else t;
}
