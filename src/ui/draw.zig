//! Small AppKit drawing helpers shared by the sidebar and the theme picker. Colours are
//! `theme.Color` values from the terminal theme; sizes come from look.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const theme = @import("theme.zig");
const logos = @import("../app/logos.zig");
const look = @import("look.zig");

pub fn col(c: theme.Color, a: f64) objc.Object {
    return u.nsColor(c.r, c.g, c.b, a);
}

extern fn NSRectFillUsingOperation(r: u.Rect, op: u64) void;

pub fn fillRect(r: u.Rect, c: theme.Color, a: f64) void {
    col(c, a).msgSend(void, "setFill", .{});
    // Source over (2). Plain NSRectFill copies: a hairline or a scrim with an alpha cut a hole in the ground under it, and the
    // terminal showed through.
    NSRectFillUsingOperation(r, 2);
}

pub fn fillRound(r: u.Rect, radius: f64, c: theme.Color, a: f64) void {
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPathWithRoundedRect:xRadius:yRadius:", .{ r, radius, radius });
    col(c, a).msgSend(void, "setFill", .{});
    path.msgSend(void, "fill", .{});
}

pub fn fillDot(cx: f64, cy: f64, d: f64, c: theme.Color) void {
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPathWithOvalInRect:", .{u.Rect{ .x = cx - d / 2, .y = cy - d / 2, .w = d, .h = d }});
    col(c, 1).msgSend(void, "setFill", .{});
    path.msgSend(void, "fill", .{});
}

pub fn strokeRound(r: u.Rect, radius: f64, c: theme.Color, alpha: f64, width: f64) void {
    // A stroke is centred on the path, so the path sits half a line inside the rectangle.
    const inset = u.Rect{ .x = r.x + width / 2, .y = r.y + width / 2, .w = r.w - width, .h = r.h - width };
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPathWithRoundedRect:xRadius:yRadius:", .{ inset, radius, radius });
    path.msgSend(void, "setLineWidth:", .{width});
    col(c, alpha).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

pub fn strokeDot(cx: f64, cy: f64, d: f64, c: theme.Color, alpha: f64, width: f64) void {
    const r = d - width;
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPathWithOvalInRect:", .{u.Rect{ .x = cx - r / 2, .y = cy - r / 2, .w = r, .h = r }});
    path.msgSend(void, "setLineWidth:", .{width});
    col(c, alpha).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

pub fn clipRound(r: u.Rect, radius: f64) void {
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPathWithRoundedRect:xRadius:yRadius:", .{ r, radius, radius });
    path.msgSend(void, "addClip", .{});
}

extern fn CGContextSetAlpha(ctx: ?*anyopaque, a: f64) void;

/// Everything drawn after this, until `restoreState`, is drawn at opacity `a`.
pub fn setAlpha(a: f64) void {
    const ctx = u.cls("NSGraphicsContext").msgSend(objc.Object, "currentContext", .{});
    CGContextSetAlpha(ctx.getProperty(?*anyopaque, "CGContext"), a);
}

pub fn saveState() void {
    u.cls("NSGraphicsContext").msgSend(void, "saveGraphicsState", .{});
}

pub fn restoreState() void {
    u.cls("NSGraphicsContext").msgSend(void, "restoreGraphicsState", .{});
}

/// `digits` is the system font with equal-width digits; `code` is the Code font card's. `rounded` (medium) and
/// `rounded_semibold` are SF Rounded: the Tuxedo face of names, group headers and titles.
pub const Face = enum { regular, bold, medium, semibold, mono, italic, strike, digits, code, rounded, rounded_semibold };

/// The system font at `weight` in the rounded design; the plain system font when the design is not available.
pub fn roundedFont(size: f64, weight: f64) objc.Object {
    const nsfont = u.cls("NSFont");
    const base = nsfont.msgSend(objc.Object, "systemFontOfSize:weight:", .{ size, weight });
    const desc = base.msgSend(objc.Object, "fontDescriptor", .{}).msgSend(objc.Object, "fontDescriptorWithDesign:", .{u.str("NSCTFontUIFontDesignRounded").value});
    if (desc.value == null) return base;
    const f = nsfont.msgSend(objc.Object, "fontWithDescriptor:size:", .{ desc.value, size });
    return if (f.value == null) base else f;
}

/// The text of a boxed rename field sits `inset_x` from the box edge, not on it (R4-12).
pub const inset_x: f64 = 6;
var inset_class: ?objc.Class = null;

fn insetRect(self: u.Id, r: u.Rect) u.Rect {
    const sup = u.obj(self).msgSendSuper(u.cls("NSTextFieldCell"), u.Rect, "drawingRectForBounds:", .{r});
    return .{ .x = sup.x + inset_x, .y = sup.y, .w = @max(0, sup.w - inset_x), .h = sup.h };
}

fn insetDrawingRect(self: u.Id, _: u.Sel, r: u.Rect) callconv(.c) u.Rect {
    return insetRect(self, r);
}

fn insetSelect(self: u.Id, _: u.Sel, r: u.Rect, view: u.Id, editor: u.Id, delegate: u.Id, start: i64, len: i64) callconv(.c) void {
    u.obj(self).msgSendSuper(u.cls("NSTextFieldCell"), void, "selectWithFrame:inView:editor:delegate:start:length:", .{ insetRect(self, r), view, editor, delegate, start, len });
}

fn insetEdit(self: u.Id, _: u.Sel, r: u.Rect, view: u.Id, editor: u.Id, delegate: u.Id, event: u.Id) callconv(.c) void {
    u.obj(self).msgSendSuper(u.cls("NSTextFieldCell"), void, "editWithFrame:inView:editor:delegate:event:", .{ insetRect(self, r), view, editor, delegate, event });
}

/// Gives the field's cell a left inset: the cell becomes an instance of a subclass with no ivars of its own (isa swap), so
/// nothing is allocated and nothing needs freeing.
fn insetCell(field: objc.Object) void {
    if (inset_class == null) inset_class = u.defineClass("NSTextFieldCell", "MTInsetCell", null, .{
        .{ "drawingRectForBounds:", insetDrawingRect },
        .{ "selectWithFrame:inView:editor:delegate:start:length:", insetSelect },
        .{ "editWithFrame:inView:editor:delegate:event:", insetEdit },
    }, null);
    const cell = field.getProperty(objc.Object, "cell");
    if (cell.value == null) return;
    // Only a plain NSTextFieldCell may be swapped: a search or secure field's cell has ivars the subclass does not know.
    if (objc.c.object_getClass(cell.value) != u.cls("NSTextFieldCell").value) return;
    _ = objc.c.object_setClass(cell.value, inset_class.?.value);
}

/// The hint of an empty text field in the theme's own tertiary colour. The system's hint follows the appearance of macOS, so on
/// a light theme under a dark macOS it could not be seen.
pub fn placeholder(field: objc.Object, words: []const u8, p: theme.Palette) void {
    const look_of = u.cls("NSMutableDictionary").msgSend(objc.Object, "dictionary", .{});
    look_of.msgSend(void, "setObject:forKey:", .{ col(p.tertiary, 1).value, u.str("NSColor").value });
    look_of.msgSend(void, "setObject:forKey:", .{ field.getProperty(objc.Object, "font").value, u.str("NSFont").value });
    const s = u.cls("NSAttributedString").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithString:attributes:", .{ u.strn(words).value, look_of.value });
    field.msgSend(void, "setPlaceholderAttributedString:", .{s.value});
    s.msgSend(void, "release", .{});
}

/// N1: a rename field in the theme's own look: a rounded raised ground, the rounded face, no bezel. The caller turns it
/// on with the `inline-rename` setting; the native look stays when it is off.
pub fn styleInlineField(field: objc.Object, p: theme.Palette, size: f64, inset: bool) void {
    if (inset) insetCell(field);
    field.msgSend(void, "setDrawsBackground:", .{false});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setBordered:", .{false});
    field.msgSend(void, "setFont:", .{roundedFont(size, 0.3).value});
    field.msgSend(void, "setWantsLayer:", .{true});
    const l = field.getProperty(objc.Object, "layer");
    l.msgSend(void, "setCornerRadius:", .{look.popup.ctlR()});
    l.msgSend(void, "setBackgroundColor:", .{col(p.surface_raised, 1).getProperty(?*anyopaque, "CGColor")});
}

const AttrKey = struct { size: f64, c: theme.Color, face: Face };
const attr_slots = 32;
var attr_keys: [attr_slots]?AttrKey = @splat(null);
var attr_vals: [attr_slots]objc.Object = undefined;
var attr_next: usize = 0;

/// The attributes dictionary for a text run, kept for the next frame: a frame draws the same few faces, sizes and
/// colours again and again, and building a font, a colour and a paragraph style for each call was a part of the cost of
/// the 30 fps redraw while an agent works. The dictionary is shared: a caller that changes it must use `attrsCut`.
/// Main thread only (drawing is). shortcut: 32 entries, round-robin; raise it if the log shows churn.
fn attrs(size: f64, c: theme.Color, face: Face) objc.Object {
    // .code follows the font chosen in Settings, so it is built each time.
    if (face == .code) return attrsCut(size, c, face, 4);
    const want = AttrKey{ .size = size, .c = c, .face = face };
    for (attr_keys, 0..) |k, i| if (k) |key| if (std.meta.eql(key, want)) return attr_vals[i];
    const d = attrsCut(size, c, face, 4).msgSend(objc.Object, "retain", .{});
    if (attr_keys[attr_next] != null) attr_vals[attr_next].msgSend(void, "release", .{});
    attr_keys[attr_next] = want;
    attr_vals[attr_next] = d;
    attr_next = (attr_next + 1) % attr_slots;
    return d;
}

/// `cut` is an NSLineBreakMode: 3 truncates the head, 4 the tail, 5 the middle.
fn attrsCut(size: f64, c: theme.Color, face: Face, cut: i64) objc.Object {
    const d = u.cls("NSMutableDictionary").msgSend(objc.Object, "dictionary", .{});
    const nsfont = u.cls("NSFont");
    const font = switch (face) {
        .regular, .strike => nsfont.msgSend(objc.Object, "systemFontOfSize:", .{size}),
        .bold => nsfont.msgSend(objc.Object, "boldSystemFontOfSize:", .{size}),
        .medium => nsfont.msgSend(objc.Object, "systemFontOfSize:weight:", .{ size, @as(f64, 0.23) }),
        // NSFontWeightSemibold.
        .semibold => nsfont.msgSend(objc.Object, "systemFontOfSize:weight:", .{ size, @as(f64, 0.3) }),
        .rounded => roundedFont(size, 0.23),
        .rounded_semibold => roundedFont(size, 0.3),
        .mono => nsfont.msgSend(objc.Object, "monospacedSystemFontOfSize:weight:", .{ size, @as(f64, 0) }),
        .digits => nsfont.msgSend(objc.Object, "monospacedDigitSystemFontOfSize:weight:", .{ size, @as(f64, 0) }),
        .code => @import("render/common.zig").monoFont(size, false),
        // NSItalicFontMask is 1.
        .italic => u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{}).msgSend(objc.Object, "convertFont:toHaveTrait:", .{ nsfont.msgSend(objc.Object, "systemFontOfSize:", .{size}).value, @as(u64, 1) }),
    };
    d.msgSend(void, "setObject:forKey:", .{ font.value, u.str("NSFont").value });
    d.msgSend(void, "setObject:forKey:", .{ col(c, 1).value, u.str("NSColor").value });
    // NSUnderlineStyleSingle is 1; NSStrikethroughStyle takes the same value.
    if (face == .strike) d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithInt:", .{@as(i32, 1)}).value, u.str("NSStrikethrough").value });
    const ps = u.cls("NSMutableParagraphStyle").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    ps.msgSend(void, "setLineBreakMode:", .{cut});
    d.msgSend(void, "setObject:forKey:", .{ ps.value, u.str("NSParagraphStyle").value });
    return d;
}

/// One line centred on `cy`, cut with an ellipsis at the head (`.head`) or in the middle (`.middle`).
pub fn textCut(s: []const u8, where: enum { head, middle }, x: f64, cy: f64, w: f64, size: f64, c: theme.Color) void {
    if (s.len == 0 or w <= 0) return;
    const r = u.Rect{ .x = x, .y = cy - (size + 5) / 2 + 1, .w = w, .h = size + 5 };
    u.strn(s).msgSend(void, "drawInRect:withAttributes:", .{ r, attrsCut(size, c, .regular, if (where == .head) 3 else 5).value });
}

fn lerp(a: f64, b: f64, t: f64) f64 {
    return a + (b - a) * t;
}

/// the reference design `ActivityUnderline` (Shared/Kit/ActivityUnderline.swift): a capsule along `r` with a capsule band half its
/// width, filled with a linear gradient (clear, tint, clear), that slides from the left of `r` to past its right as
/// `phase` goes 0 to 1.
pub fn activityBand(r: u.Rect, tint: theme.Color, phase: f64) void {
    if (r.w <= 0 or r.h <= 0) return;
    saveState();
    defer restoreState();
    clipRound(r, r.h / 2);
    const band = r.w * 0.5;
    const band_rect = u.Rect{ .x = r.x + lerp(-band, r.w, phase), .y = r.y, .w = band, .h = r.h };
    clipRound(band_rect, r.h / 2);
    const colors = u.cls("NSMutableArray").msgSend(objc.Object, "array", .{});
    inline for (.{ 0.0, 1.0, 0.0 }) |alpha| colors.msgSend(void, "addObject:", .{col(tint, alpha).value});
    const grad = u.cls("NSGradient").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithColors:", .{colors.value});
    defer grad.msgSend(void, "release", .{});
    grad.msgSend(void, "drawInRect:angle:", .{ band_rect, @as(f64, 0) });
}

/// A small filled pill with centred text: the "needs you" tag and the count chips. Returns nothing; the caller measures
/// with `pillWidth` first.
pub fn pill(r: u.Rect, label: []const u8, size: f64, bg: theme.Color, bg_alpha: f64, fg: theme.Color) void {
    fillCapsule(r, bg, bg_alpha);
    const tw = @min(textWidth(label, size, .medium), r.w);
    textMid(label, r.x + (r.w - tw) / 2, r.y + r.h / 2, tw + 2, size, fg, .medium);
}

pub fn pillWidth(label: []const u8, size: f64, pad: f64) f64 {
    return textWidth(label, size, .medium) + 2 * pad;
}

/// The reference design's working spinner (the small system `ProgressView`, tinted with the CLI's colour): twelve rounded spokes in a
/// ring `size` across, the bright one at `step`. `step` 0 holds it still (Reduce Motion).
pub fn spinner(cx: f64, cy: f64, size: f64, c: theme.Color, step: usize) void {
    const rowanim = @import("rowanim.zig");
    const r_in = size * 0.26;
    const r_out = size * 0.5;
    var k: usize = 0;
    while (k < rowanim.spokes) : (k += 1) {
        const a = @as(f64, @floatFromInt(k)) * std.math.pi * 2.0 / @as(f64, rowanim.spokes);
        const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
        path.msgSend(void, "moveToPoint:", .{u.Point{ .x = cx + @sin(a) * r_in, .y = cy - @cos(a) * r_in }});
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = cx + @sin(a) * r_out, .y = cy - @cos(a) * r_out }});
        path.msgSend(void, "setLineWidth:", .{@max(1.0, size * 0.12)});
        path.msgSend(void, "setLineCapStyle:", .{@as(u64, 1)});
        col(c, rowanim.spokeAlpha(k, step)).msgSend(void, "setStroke", .{});
        path.msgSend(void, "stroke", .{});
    }
}

/// A progress ring `d` across in a flipped view: the whole track faintly, then the first `frac` (0 to 1) of it
/// from the top, clockwise, in `c`. `frac` null draws the full ring (nothing to measure).
pub fn ringProgress(cx: f64, cy: f64, d: f64, frac: ?f64, c: theme.Color, track: theme.Color, width: f64) void {
    strokeDot(cx, cy, d, track, 0.22, width);
    const f = std.math.clamp(frac orelse 1.0, 0.0, 1.0);
    if (f <= 0.001) return;
    const r = (d - width) / 2;
    const steps: usize = @max(2, @as(usize, @intFromFloat(@ceil(f * 60.0))));
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
    var k: usize = 0;
    while (k <= steps) : (k += 1) {
        const a = f * std.math.pi * 2.0 * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(steps));
        const pt = u.Point{ .x = cx + @sin(a) * r, .y = cy - @cos(a) * r };
        if (k == 0) path.msgSend(void, "moveToPoint:", .{pt}) else path.msgSend(void, "lineToPoint:", .{pt});
    }
    path.msgSend(void, "setLineWidth:", .{width});
    path.msgSend(void, "setLineCapStyle:", .{@as(u64, 1)});
    col(c, 1).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

/// A history graph in `r`: `vals` oldest first, right-aligned, scaled to `top` (the largest value when `top` is 0, at
/// least 1). A faint area under a 1.2 pt line. Draws nothing for fewer than two values.
pub fn sparkline(r: u.Rect, vals: []const u64, top: f64, max_n: usize, c: theme.Color) void {
    if (vals.len < 2 or max_n < 2) return;
    var hi: f64 = top;
    if (hi <= 0) for (vals) |v| {
        hi = @max(hi, @as(f64, @floatFromInt(v)));
    };
    hi = @max(hi, 1);
    const step = r.w / @as(f64, @floatFromInt(max_n - 1));
    const x0 = r.x + r.w - step * @as(f64, @floatFromInt(vals.len - 1));
    const line = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
    const area = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
    area.msgSend(void, "moveToPoint:", .{u.Point{ .x = x0, .y = r.y + r.h }});
    for (vals, 0..) |v, k| {
        const f = std.math.clamp(@as(f64, @floatFromInt(v)) / hi, 0.0, 1.0);
        const pt = u.Point{ .x = x0 + step * @as(f64, @floatFromInt(k)), .y = r.y + r.h - f * (r.h - 1) };
        if (k == 0) line.msgSend(void, "moveToPoint:", .{pt}) else line.msgSend(void, "lineToPoint:", .{pt});
        area.msgSend(void, "lineToPoint:", .{pt});
    }
    area.msgSend(void, "lineToPoint:", .{u.Point{ .x = r.x + r.w, .y = r.y + r.h }});
    area.msgSend(void, "closePath", .{});
    col(c, 0.18).msgSend(void, "setFill", .{});
    area.msgSend(void, "fill", .{});
    line.msgSend(void, "setLineWidth:", .{@as(f64, 1.2)});
    line.msgSend(void, "setLineJoinStyle:", .{@as(u64, 1)});
    col(c, 0.95).msgSend(void, "setStroke", .{});
    line.msgSend(void, "stroke", .{});
}

pub fn text(s: []const u8, x: f64, y: f64, w: f64, size: f64, c: theme.Color, bold: bool) void {
    textFace(s, x, y, w, size, c, if (bold) .bold else .regular);
}

pub fn textFace(s: []const u8, x: f64, y: f64, w: f64, size: f64, c: theme.Color, face: Face) void {
    if (s.len == 0 or w <= 0) return;
    u.strn(s).msgSend(void, "drawInRect:withAttributes:", .{ u.Rect{ .x = x, .y = y, .w = w, .h = size + 5 }, attrs(size, c, face).value });
}

/// Width of `s` at that size, for laying runs side by side.
pub fn textWidth(s: []const u8, size: f64, face: Face) f64 {
    const sz = u.strn(s).msgSend(u.Size, "sizeWithAttributes:", .{attrs(size, .{ .r = 0, .g = 0, .b = 0 }, face).value});
    return sz.w;
}

/// An SF Symbol tinted `c`, drawn into `r` in a flipped view. The reference design uses the same symbol names.
pub fn symbol(name: [:0]const u8, r: u.Rect, c: theme.Color) void {
    const img = u.cls("NSImage").msgSend(u.Id, "imageWithSystemSymbolName:accessibilityDescription:", .{ u.str(name).value, @as(?*anyopaque, null) });
    if (img == null) return;
    const colors = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{col(c, 1).value});
    const conf = u.cls("NSImageSymbolConfiguration").msgSend(objc.Object, "configurationWithPaletteColors:", .{colors.value});
    const tinted = u.obj(img).msgSend(u.Id, "imageWithSymbolConfiguration:", .{conf.value});
    if (tinted == null) return;
    u.obj(tinted).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
        r, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null),
    });
}

/// An SF Symbol as an NSImage for a button, or null when the name is unknown.
pub fn symbolImage(name: [:0]const u8) ?objc.Object {
    const img = u.cls("NSImage").msgSend(u.Id, "imageWithSystemSymbolName:accessibilityDescription:", .{ u.str(name).value, @as(?*anyopaque, null) });
    return if (img == null) null else u.obj(img);
}

/// A rounded rectangle outline with a dash pattern.
pub fn strokeDashed(r: u.Rect, radius: f64, c: theme.Color, alpha: f64, width: f64, on: f64, off: f64) void {
    const inset = u.Rect{ .x = r.x + width / 2, .y = r.y + width / 2, .w = r.w - width, .h = r.h - width };
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPathWithRoundedRect:xRadius:yRadius:", .{ inset, radius, radius });
    path.msgSend(void, "setLineWidth:", .{width});
    const pattern = [2]f64{ on, off };
    path.msgSend(void, "setLineDash:count:phase:", .{ @as([*]const f64, &pattern), @as(i64, 2), @as(f64, 0) });
    col(c, alpha).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

/// A capsule (a rounded rectangle with the radius of half its height): the drop line.
pub fn fillCapsule(r: u.Rect, c: theme.Color, a: f64) void {
    fillRound(r, @min(r.w, r.h) / 2, c, a);
}

/// An SF Symbol of `size` points and `weight` (look.weight), centred on (cx, cy) in a flipped view.
/// Hierarchical colour, so one-layer symbols (the ones the reference design uses) take `c` whole.
pub fn symbolAt(name: [:0]const u8, cx: f64, cy: f64, size: f64, weight: f64, c: theme.Color, alpha: f64) void {
    const img = u.cls("NSImage").msgSend(u.Id, "imageWithSystemSymbolName:accessibilityDescription:", .{ u.str(name).value, @as(?*anyopaque, null) });
    if (img == null) return;
    const sc = u.cls("NSImageSymbolConfiguration");
    const sized = sc.msgSend(objc.Object, "configurationWithPointSize:weight:", .{ size, weight });
    const tint = sc.msgSend(objc.Object, "configurationWithHierarchicalColor:", .{col(c, 1).value});
    const conf = sized.msgSend(objc.Object, "configurationByApplyingConfiguration:", .{tint.value});
    const tinted = u.obj(img).msgSend(u.Id, "imageWithSymbolConfiguration:", .{conf.value});
    if (tinted == null) return;
    const sz = u.obj(tinted).getProperty(u.Size, "size");
    u.obj(tinted).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
        u.Rect{ .x = cx - sz.w / 2, .y = cy - sz.h / 2, .w = sz.w, .h = sz.h },
        u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 },
        @as(u64, 2),
        alpha,
        true,
        @as(?*anyopaque, null),
    });
}

/// One line of text vertically centred on `cy`, at `size`, with `face`.
pub fn textMid(s: []const u8, x: f64, cy: f64, w: f64, size: f64, c: theme.Color, face: Face) void {
    textFace(s, x, cy - (size + 5) / 2 + 1, w, size, c, face);
}

/// Buttons, full size: the one default (`primary`) is filled with the accent, a `danger` one with the danger colour, the rest
/// have the hover surface with a hairline.
pub const ButtonKind = enum { primary, normal, danger };

pub fn button(r: u.Rect, label: []const u8, size: f64, radius: f64, kind: ButtonKind, hot: bool, p: theme.Palette) void {
    switch (kind) {
        .primary => fillRound(r, radius, p.accent, if (hot) 0.85 else 1),
        .danger => fillRound(r, radius, p.danger, if (hot) 0.85 else 1),
        .normal => {
            fillRound(r, radius, p.surface_hover, 1);
            strokeRound(r, radius, p.text, if (hot) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
        },
    }
    const color = switch (kind) {
        .primary => p.accent_fg,
        .normal => p.text,
        .danger => p.backdrop,
    };
    const tw = @min(textWidth(label, size, .semibold), r.w);
    textMid(label, r.x + (r.w - tw) / 2, r.y + r.h / 2, tw + 4, size, color, .semibold);
}

/// An image file drawn into `r` (the logo), keeping the aspect ratio. False when it cannot load.
pub fn imageFile(path: []const u8, r: u.Rect) bool {
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(path).value});
    if (img == null) return false;
    u.obj(img).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
        r, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null),
    });
    u.obj(img).msgSend(void, "release", .{});
    return true;
}

/// The application icon (the one chosen in Settings), drawn into `r`.
pub fn appIcon(r: u.Rect) void {
    const img = u.app().getProperty(u.Id, "applicationIconImage");
    if (img == null) return;
    u.obj(img).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
        r, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null),
    });
}

fn wrapAttrs(size: f64, c: theme.Color, face: Face) objc.Object {
    const d = attrsCut(size, c, face, 4); // a fresh dictionary: it is changed below
    const ps = u.cls("NSMutableParagraphStyle").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    ps.msgSend(void, "setLineBreakMode:", .{@as(i64, 0)}); // word wrap
    d.msgSend(void, "setObject:forKey:", .{ ps.value, u.str("NSParagraphStyle").value });
    return d;
}

/// Text wrapped inside `r` (word wrap), top aligned in a flipped view.
pub fn textWrapped(s: []const u8, r: u.Rect, size: f64, c: theme.Color, face: Face) void {
    if (s.len == 0 or r.w <= 0) return;
    u.strn(s).msgSend(void, "drawInRect:withAttributes:", .{ r, wrapAttrs(size, c, face).value });
}

/// Text wrapped inside `r` (word wrap) with every line centred. Each line is placed by its measured width instead of the
/// paragraph style's alignment (whose number differs between SDKs and put the lines at the right edge). Lines that do not fit
/// the height of `r` are dropped; a single word wider than `r` is cut with an ellipsis by `textMid`.
pub fn textWrappedCentered(s: []const u8, r: u.Rect, size: f64, c: theme.Color, face: Face) void {
    if (s.len == 0 or r.w <= 0) return;
    const lh = textHeight("Ag", r.w, size, face);
    if (lh <= 0) return;
    var y = r.y;
    var start: usize = 0;
    while (start < s.len) {
        while (start < s.len and s[start] == ' ') start += 1;
        if (start >= s.len) break;
        var end = start;
        var probe = start;
        while (probe < s.len) {
            var we = probe;
            while (we < s.len and s[we] != ' ') we += 1;
            if (end > start and textWidth(s[start..we], size, face) > r.w) break;
            end = we;
            probe = we;
            while (probe < s.len and s[probe] == ' ') probe += 1;
        }
        const tw = @min(textWidth(s[start..end], size, face), r.w);
        textMid(s[start..end], r.x + (r.w - tw) / 2, y + lh / 2, tw + 2, size, c, face);
        y += lh;
        if (y + lh > r.y + r.h + 1) break;
        start = end;
    }
}

/// Height that `s` takes when wrapped to `w`.
pub fn textHeight(s: []const u8, w: f64, size: f64, face: Face) f64 {
    if (s.len == 0 or w <= 0) return 0;
    const bound = u.Size{ .w = w, .h = 100000 };
    // NSStringDrawingUsesLineFragmentOrigin = 1
    const r = u.strn(s).msgSend(u.Rect, "boundingRectWithSize:options:attributes:", .{ bound, @as(u64, 1), wrapAttrs(size, .{ .r = 0, .g = 0, .b = 0 }, face).value });
    return @ceil(r.h);
}

// Provider logos

const LogoSlot = struct { provider: logos.Provider, rgb: u32, img: u.Id };
var logo_cache: [8]LogoSlot = undefined;
var logo_count: usize = 0;
var logo_next: usize = 0;

fn loadLogo(p: logos.Provider, c: theme.Color) u.Id {
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).msgSend(u.Id, "resourcePath", .{});
    if (res == null) return null;
    var pb: [700]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ u.utf8(u.obj(res)), p.file() }, 0) catch return null;
    const f = std.c.fopen(path, "r") orelse return null;
    defer _ = std.c.fclose(f);
    var data: [8192]u8 = undefined;
    const n = std.c.fread(&data, 1, data.len, f);
    if (n == 0) return null;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const bytes = if (p.isTemplate()) logos.tinted(arena.allocator(), data[0..n], channel(c.r), channel(c.g), channel(c.b)) catch return null else data[0..n];
    const nsdata = u.cls("NSData").msgSend(objc.Object, "dataWithBytes:length:", .{ bytes.ptr, @as(u64, bytes.len) });
    return u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithData:", .{nsdata.value});
}

fn channel(v: f64) u8 {
    return @intFromFloat(std.math.clamp(v, 0, 1) * 255);
}

/// A provider's logo, `size` points square and centred on (cx, cy). A template logo is drawn in `tint`.
/// False when the bundle has no logo file (an unbundled run): the caller draws a coloured dot.
pub fn providerLogo(p: logos.Provider, cx: f64, cy: f64, size: f64, tint: theme.Color) bool {
    const rgb: u32 = if (p.isTemplate()) (@as(u32, channel(tint.r)) << 16 | @as(u32, channel(tint.g)) << 8 | channel(tint.b)) else 0;
    var img: u.Id = null;
    for (logo_cache[0..logo_count]) |s| if (s.provider == p and s.rgb == rgb) {
        img = s.img;
    };
    if (img == null) {
        img = loadLogo(p, tint);
        if (img == null) return false;
        const slot = LogoSlot{ .provider = p, .rgb = rgb, .img = img };
        if (logo_count < logo_cache.len) {
            logo_cache[logo_count] = slot;
            logo_count += 1;
        } else {
            logo_cache[logo_next % logo_cache.len] = slot;
            logo_next += 1;
        }
    }
    u.obj(img).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
        u.Rect{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size }, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null),
    });
    return true;
}

/// The logo, or a dot in the provider's colour when there is none.
pub fn providerMark(p: anytype, cx: f64, cy: f64, size: f64, tint: theme.Color, fallback: theme.Color) void {
    if (!providerLogo(@as(logos.Provider, @fromBackingInt(@intCast(@backingInt(p)))), cx, cy, size, tint)) fillDot(cx, cy, size * 0.7, fallback);
}

/// What an agent's tab says without words. The shape differs, not only the colour.
pub const Mark = enum { working, needs_you, done };

/// A state mark `d` across, centred on (cx, cy): an open arc for working, a filled disc with an exclamation mark for needs you,
/// a filled disc with a check for done. `ground` is what it sits on: it rings the mark so it reads on a brand tile. `turn` (0 to 1)
/// rotates the arc; pass 0 under Reduce Motion. `ring` 0 draws no ring (a mark that stands alone).
pub fn stateMark(kind: Mark, cx: f64, cy: f64, d: f64, ring: f64, p: theme.Palette, ground: theme.Color, turn: f64) void {
    if (ring > 0) fillDot(cx, cy, d + 2 * ring, ground);
    switch (kind) {
        .working => {
            const w = @max(1.5, d * 0.17);
            const r = (d - w) / 2;
            const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
            var k: usize = 0;
            while (k <= 30) : (k += 1) {
                const a = (turn + 0.72 * @as(f64, @floatFromInt(k)) / 30.0) * std.math.pi * 2.0;
                const pt = u.Point{ .x = cx + @sin(a) * r, .y = cy - @cos(a) * r };
                if (k == 0) path.msgSend(void, "moveToPoint:", .{pt}) else path.msgSend(void, "lineToPoint:", .{pt});
            }
            strokePath(path, w, p.working);
        },
        .needs_you => {
            fillDot(cx, cy, d, p.warning);
            const ink = onMark(p);
            const w = d * 0.16;
            fillRound(.{ .x = cx - w / 2, .y = cy - d * 0.28, .w = w, .h = d * 0.32 }, w / 2, ink, 1);
            fillDot(cx, cy + d * 0.23, d * 0.17, ink);
        },
        .done => {
            fillDot(cx, cy, d, p.success);
            const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
            path.msgSend(void, "moveToPoint:", .{u.Point{ .x = cx - d * 0.22, .y = cy + d * 0.02 }});
            path.msgSend(void, "lineToPoint:", .{u.Point{ .x = cx - d * 0.05, .y = cy + d * 0.18 }});
            path.msgSend(void, "lineToPoint:", .{u.Point{ .x = cx + d * 0.23, .y = cy - d * 0.17 }});
            strokePath(path, @max(1.2, d * 0.13), onMark(p));
        },
    }
}

/// The glyph colour on a filled mark: the ground of a dark theme, white on a light one.
fn onMark(p: theme.Palette) theme.Color {
    return if (p.is_light) theme.Color.rgb(0xff, 0xff, 0xff) else p.backdrop;
}

fn strokePath(path: objc.Object, w: f64, c: theme.Color) void {
    path.msgSend(void, "setLineWidth:", .{w});
    path.msgSend(void, "setLineCapStyle:", .{@as(u64, 1)});
    path.msgSend(void, "setLineJoinStyle:", .{@as(u64, 1)});
    col(c, 1).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

/// The keyboard focus ring around `r`, whose own corner radius is `radius`.
pub fn focusRing(r: u.Rect, radius: f64, p: theme.Palette) void {
    // `strokeRound` draws its line inside the rectangle it gets, so that rectangle is the ring's outer edge.
    const o = look.focus_gap + look.stroke.outline;
    strokeRound(.{ .x = r.x - o, .y = r.y - o, .w = r.w + 2 * o, .h = r.h + 2 * o }, radius + look.focus_gap + look.stroke.outline / 2, p.accent, 1, look.stroke.outline);
}
