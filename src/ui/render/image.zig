//! The image viewer (Kore `Files/Renderers/ImageRenderer.swift`, `ImageViewer.swift`): an `NSScrollView` with a
//! centring clip and a flipped canvas that draws the picture. Zoom from 5 percent to 1600, fit at first, drag to pan.
//! A floating toolbar holds zoom, the pen with its five colours, undo, clear and Copy; markup is kept in the tab and
//! never written to the file (⌘Z undoes a stroke, ⌘C copies the picture with its markup).
//! The toolbar has Kore's three densities (full, compact, minimal) and a copy is at the pixel size.
//! shortcut: no "Add to chat" (there is no chat).
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const window = @import("../window.zig");
const fv_mod = @import("../fileview.zig");
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const theme = @import("../theme.zig");
const bar = @import("bar.zig");
const overlay = @import("../overlay.zig");
const c = @import("common.zig");
const viewerframe = @import("../../model/viewerframe.zig");

const gpa = std.heap.c_allocator;

/// Kore `ImageEditor.PenColor` (user content, not theme colours).
const pen_colors = [_]theme.Color{
    .{ .r = 1, .g = 0.27, .b = 0.23 },
    .{ .r = 1, .g = 0.84, .b = 0.04 },
    .{ .r = 0.2, .g = 0.84, .b = 0.29 },
    .{ .r = 0.04, .g = 0.52, .b = 1 },
    .{ .r = 1, .g = 1, .b = 1 },
};

/// One pen stroke: its colour, its width in image points, and the sampled points (image points, top left origin).
const Stroke = struct { color: u8, width: f64, points: std.ArrayList(u.Point) = .empty };

/// A picture's markup, kept while its tab is open.
const Markup = struct {
    pen: bool = false,
    color: u8 = 0,
    strokes: std.ArrayList(Stroke) = .empty,
    current: ?Stroke = null,
    bar: ?*bar.Bar = null,
    fv: *fv_mod.FileView,
};

fn markupOf(fv: *fv_mod.FileView) ?*Markup {
    return @ptrCast(@alignCast(fv.img_markup orelse return null));
}

pub fn freeMarkup(fv: *fv_mod.FileView) void {
    const m = markupOf(fv) orelse return;
    fv.img_markup = null;
    for (m.strokes.items) |*s| s.points.deinit(gpa);
    m.strokes.deinit(gpa);
    if (m.current) |*s| s.points.deinit(gpa);
    if (m.bar) |b| bar.destroy(b);
    gpa.destroy(m);
}

var clip_class: ?objc.Class = null;
var canvas_class: ?objc.Class = null;
var host_class: ?objc.Class = null;

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

pub fn ensureClasses() void {
    if (clip_class != null) return;
    clip_class = u.defineClass("NSClipView", "MTCenterClip", null, .{
        .{ "constrainBoundsRect:", constrainCentered },
    }, null);
    canvas_class = u.defineClass("NSView", "MTImageCanvas", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawCanvas },
        .{ "mouseDown:", canvasDown },
        .{ "mouseDragged:", canvasDragged },
        .{ "mouseUp:", canvasUp },
        .{ "resetCursorRects", canvasCursor },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "acceptsFirstResponder", yes },
        .{ "undo:", canvasUndo },
        .{ "copy:", canvasCopy },
    }, null);
    host_class = u.defineClass("NSView", "MTImageHost", null, .{.{ "isFlipped", yes }}, null);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

/// Kore `ImageScrollView`: 5 percent to 1600, fitting the pane at first and never enlarging past actual size,
/// drag to pan, double click toggles fit and 100 percent, pinch to zoom, the image centred while it is small.
pub fn load(fv: *fv_mod.FileView) void {
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithContentsOfFile:", .{u.strn(fv.path).value});
    if (img == null) {
        fv.state = .unreadable;
        return;
    }
    const image = u.obj(img);
    const size = image.getProperty(u.Size, "size");
    const scroll = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    const clip = clip_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    scroll.msgSend(void, "setContentView:", .{clip.value});
    scroll.msgSend(void, "setDrawsBackground:", .{false});
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setHasHorizontalScroller:", .{true});
    scroll.msgSend(void, "setAutohidesScrollers:", .{true});
    scroll.msgSend(void, "setScrollerStyle:", .{@as(i64, 1)});
    scroll.msgSend(void, "setAllowsMagnification:", .{true});
    scroll.msgSend(void, "setMinMagnification:", .{@as(f64, 0.05)});
    scroll.msgSend(void, "setMaxMagnification:", .{@as(f64, 16)});
    const canvas = canvas_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = @max(size.w, 1), .h = @max(size.h, 1) }});
    canvas.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    scroll.msgSend(void, "setDocumentView:", .{canvas.value});
    u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{})
        .msgSend(void, "addObserver:selector:name:object:", .{ fv.delegate.value, objc.sel("mtMagnified:").value, u.str("NSScrollViewDidEndLiveMagnifyNotification").value, scroll.value });
    fv.img = image;
    fv.img_scroll = scroll;
    fv.img_fit = true;
    // The pane holds the picture and, over its bottom, the toolbar.
    const host = host_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    scroll.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    // The canvas keeps 24 / 24 / 24 / 68 from the pane (N26); the width and height flex keeps those margins as the pane resizes.
    const cf = viewerframe.canvas(100, 100);
    scroll.msgSend(void, "setFrame:", .{u.Rect{ .x = cf.x, .y = cf.y, .w = cf.w, .h = cf.h }});
    host.msgSend(void, "addSubview:", .{scroll.value});
    const m = gpa.create(Markup) catch return fv_mod.addContent(fv, host);
    m.* = .{ .fv = fv };
    fv.img_markup = m;
    m.bar = bar.create(m, barClick);
    if (m.bar) |b| host.msgSend(void, "addSubview:", .{b.view.value});
    fv_mod.addContent(fv, host);
    updateBar(fv);
}

// The toolbar

const T_OUT: i64 = 1;
const T_ACTUAL: i64 = 2;
const T_IN: i64 = 3;
const T_FIT: i64 = 4;
const T_PEN: i64 = 5;
const T_UNDO: i64 = 6;
const T_CLEAR: i64 = 7;
const T_COPY: i64 = 8;
const T_COLOR: i64 = 20;
const T_NEXT_COLOR: i64 = 19;

fn barClick(ctx: ?*anyopaque, tag: i64) void {
    const m: *Markup = @ptrCast(@alignCast(ctx.?));
    const fv = m.fv;
    const scroll = fv.img_scroll orelse return;
    const mag = scroll.getProperty(f64, "magnification");
    switch (tag) {
        T_OUT => setZoom(fv, mag * 0.8, false),
        T_ACTUAL => setZoom(fv, 1, false),
        T_IN => setZoom(fv, mag * 1.25, false),
        T_FIT => fit(fv),
        T_PEN => {
            m.pen = !m.pen;
            penChanged(fv);
        },
        T_UNDO => undoStroke(fv),
        T_CLEAR => clearStrokes(fv),
        T_COPY => copyImage(fv),
        T_NEXT_COLOR => return penColorMenu(m),
        else => if (tag >= T_COLOR and tag < T_COLOR + pen_colors.len) {
            m.color = @intCast(tag - T_COLOR);
        },
    }
    updateBar(fv);
}

const pen_names = [_][]const u8{ "Red", "Yellow", "Green", "Blue", "White" };

/// The compact bar's one swatch opens a menu of the five colours (Kore `OptionMenuButton` "pen-colour").
fn penColorMenu(m: *Markup) void {
    const b = m.bar orelse return;
    const w = fv_mod.winOf(m.fv) orelse return;
    var at: ?usize = null;
    for (b.items[0..b.n], 0..) |it, i| if (it.tag == T_NEXT_COLOR) {
        at = i;
    };
    const r = bar.rectOf(b, at orelse return);
    var items: [pen_colors.len]overlay.Item = undefined;
    for (&items, 0..) |*it, i| it.* = .{ .title = pen_names[i], .tag = T_COLOR + @as(i64, @intCast(i)), .checked = m.color == i };
    overlay.showMenu(w.ns, b.view, .{ .x = r.x, .y = r.y }, &items, m, penPicked);
}

fn penPicked(ctx: ?*anyopaque, tag: i64) void {
    const m: *Markup = @ptrCast(@alignCast(ctx.?));
    if (tag < T_COLOR or tag >= T_COLOR + pen_colors.len) return;
    m.color = @intCast(tag - T_COLOR);
    updateBar(m.fv);
}

/// Rebuilds the toolbar's items: the zoom label, the pen's colours while it is on, undo and clear while there is markup.
pub fn updateBar(fv: *fv_mod.FileView) void {
    const m = markupOf(fv) orelse return;
    const b = m.bar orelse return;
    const scroll = fv.img_scroll orelse return;
    var zb: [16]u8 = undefined;
    const pct = std.fmt.bufPrint(&zb, "{d}%", .{@as(i64, @intFromFloat(@round(scroll.getProperty(f64, "magnification") * 100)))}) catch "";
    const parent = b.view.getProperty(u.Id, "superview");
    const room: f64 = if (parent != null) u.obj(parent).getProperty(u.Rect, "bounds").w - 2 * look.z(look.space.xxxl) else 1e9;
    // Kore `ImageToolbar`: full in a roomy pane; in a narrow one it drops the percentage, folds the pen colours into one
    // swatch and drops Clear; at the smallest it keeps only fit, pen, undo and Copy. The first that fits is used.
    var density: Density = .full;
    while (true) {
        var items: [bar.max_items]bar.Item = undefined;
        const n = barItems(&items, m, pct, density);
        bar.setItems(b, items[0..n]);
        if (b.width <= room or density == .minimal) break;
        density = if (density == .full) .compact else .minimal;
    }
}

const Density = enum { full, compact, minimal };

fn barItems(items: *[bar.max_items]bar.Item, m: *Markup, pct: []const u8, density: Density) usize {
    var n: usize = 0;
    const add = struct {
        fn f(list: *[bar.max_items]bar.Item, k: *usize, it: bar.Item) void {
            list[k.*] = it;
            k.* += 1;
        }
    }.f;
    if (density != .minimal) add(items, &n, .{ .kind = .icon, .sym = "minus.magnifyingglass", .tag = T_OUT, .tip = "Zoom out (\u{2318}-)" });
    if (density == .full) add(items, &n, .{ .kind = .label, .text = pct, .w = look.viewer.zoom_label_w, .tag = T_ACTUAL, .tip = "Actual size" });
    if (density != .minimal) add(items, &n, .{ .kind = .icon, .sym = "plus.magnifyingglass", .tag = T_IN, .tip = "Zoom in (\u{2318}=)" });
    add(items, &n, .{ .kind = .icon, .sym = "arrow.up.left.and.arrow.down.right", .tag = T_FIT, .tip = "Fit (\u{2318}0)" });
    add(items, &n, .{ .kind = .rule });
    add(items, &n, .{ .kind = .icon, .sym = "pencil", .tag = T_PEN, .on = m.pen, .tip = "Pen" });
    if (m.pen) {
        if (density == .full) {
            for (pen_colors, 0..) |col, i| add(items, &n, .{ .kind = .swatch, .tag = T_COLOR + @as(i64, @intCast(i)), .color = col, .on = m.color == i, .tip = "Pen colour" });
        } else {
            // One swatch: a click opens a menu of the five.
            add(items, &n, .{ .kind = .swatch, .tag = T_NEXT_COLOR, .color = pen_colors[m.color], .on = true, .tip = "Pen colour" });
        }
    }
    add(items, &n, .{ .kind = .icon, .sym = "arrow.uturn.backward", .tag = T_UNDO, .enabled = m.strokes.items.len > 0, .tip = "Undo (\u{2318}Z)" });
    if (density != .minimal) add(items, &n, .{ .kind = .icon, .sym = "trash", .tag = T_CLEAR, .enabled = m.strokes.items.len > 0, .tip = "Clear markup" });
    add(items, &n, .{ .kind = .rule });
    add(items, &n, .{ .kind = .button, .text = "Copy", .tag = T_COPY, .tip = "Copy (\u{2318}C)" });
    return n;
}

fn penChanged(fv: *fv_mod.FileView) void {
    const scroll = fv.img_scroll orelse return;
    const doc = scroll.getProperty(u.Id, "documentView");
    if (doc == null) return;
    const win = u.obj(doc).getProperty(u.Id, "window");
    if (win != null) u.obj(win).msgSend(void, "invalidateCursorRectsForView:", .{doc});
}

fn redrawCanvas(fv: *fv_mod.FileView) void {
    const scroll = fv.img_scroll orelse return;
    const doc = scroll.getProperty(u.Id, "documentView");
    if (doc != null) u.obj(doc).msgSend(void, "setNeedsDisplay:", .{true});
}

fn undoStroke(fv: *fv_mod.FileView) void {
    const m = markupOf(fv) orelse return;
    if (m.strokes.pop()) |last| {
        var st = last;
        st.points.deinit(gpa);
    }
    redrawCanvas(fv);
    updateBar(fv);
}

fn clearStrokes(fv: *fv_mod.FileView) void {
    const m = markupOf(fv) orelse return;
    for (m.strokes.items) |*s| s.points.deinit(gpa);
    m.strokes.clearRetainingCapacity();
    redrawCanvas(fv);
    updateBar(fv);
}

fn canvasUndo(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    undoStroke(fv);
}

fn canvasCopy(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    copyImage(fv);
}

/// The picture, with its markup when there is any, on the pasteboard.
fn copyImage(fv: *fv_mod.FileView) void {
    const img = fv.img orelse return;
    const m = markupOf(fv);
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    pb.msgSend(void, "clearContents", .{});
    var out = img;
    if (m != null and m.?.strokes.items.len > 0) {
        // At the picture's pixel size, as Kore copies it, not its point size.
        var s = img.getProperty(u.Size, "size");
        const reps = img.getProperty(objc.Object, "representations");
        if (reps.getProperty(u64, "count") > 0) {
            const rep = reps.msgSend(objc.Object, "objectAtIndex:", .{@as(u64, 0)});
            const pw: f64 = @floatFromInt(rep.getProperty(i64, "pixelsWide"));
            const ph: f64 = @floatFromInt(rep.getProperty(i64, "pixelsHigh"));
            if (pw > 0 and ph > 0) s = .{ .w = pw, .h = ph };
        }
        const made = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithSize:", .{s});
        made.msgSend(void, "lockFocusFlipped:", .{true});
        img.msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{ u.Rect{ .x = 0, .y = 0, .w = s.w, .h = s.h }, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null) });
        for (m.?.strokes.items) |st| drawStroke(st, 1);
        made.msgSend(void, "unlockFocus", .{});
        out = made;
    }
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{out.value});
    _ = pb.msgSend(bool, "writeObjects:", .{arr.value});
}

/// A stroke smoothed through the midpoints of its samples (Kore `Stroke.path`), as cubic curves.
fn drawStroke(s: Stroke, magnification: f64) void {
    _ = magnification;
    if (s.points.items.len == 0) return;
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
    const pts = s.points.items;
    path.msgSend(void, "moveToPoint:", .{pts[0]});
    var cur = pts[0];
    for (pts[0 .. pts.len - 1], pts[1..]) |prev, next| {
        const end = u.Point{ .x = (prev.x + next.x) / 2, .y = (prev.y + next.y) / 2 };
        const c1 = u.Point{ .x = cur.x + 2.0 / 3.0 * (prev.x - cur.x), .y = cur.y + 2.0 / 3.0 * (prev.y - cur.y) };
        const c2 = u.Point{ .x = end.x + 2.0 / 3.0 * (prev.x - end.x), .y = end.y + 2.0 / 3.0 * (prev.y - end.y) };
        path.msgSend(void, "curveToPoint:controlPoint1:controlPoint2:", .{ end, c1, c2 });
        cur = end;
    }
    path.msgSend(void, "lineToPoint:", .{pts[pts.len - 1]});
    path.msgSend(void, "setLineWidth:", .{s.width});
    path.msgSend(void, "setLineCapStyle:", .{@as(u64, 1)});
    path.msgSend(void, "setLineJoinStyle:", .{@as(u64, 1)});
    draw.col(pen_colors[s.color], 1).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

/// A centred clip: while the image is smaller than the pane it sits in the middle (Kore `CenteringClipView`).
fn constrainCentered(self: u.Id, _: u.Sel, proposed: u.Rect) callconv(.c) u.Rect {
    var r = proposed;
    const doc = u.obj(self).getProperty(u.Id, "documentView");
    if (doc == null) return r;
    const df = u.obj(doc).getProperty(u.Rect, "frame");
    r.x = if (r.w > df.w) (df.w - r.w) / 2 else std.math.clamp(r.x, df.x, df.x + df.w - r.w);
    r.y = if (r.h > df.h) (df.h - r.h) / 2 else std.math.clamp(r.y, df.y, df.y + df.h - r.h);
    return r;
}

fn drawCanvas(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    const img = fv.img orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    // Flipped: `respectFlipped` draws the picture upright.
    img.msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{ b, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null) });
    if (markupOf(fv)) |m| {
        for (m.strokes.items) |st| drawStroke(st, 1);
        if (m.current) |st| drawStroke(st, 1);
    }
}

fn canvasCursor(self: u.Id, _: u.Sel) callconv(.c) void {
    const v = u.obj(self);
    const pen = if (fv_mod.fvOf(self)) |fv| (if (markupOf(fv)) |m| m.pen else false) else false;
    v.msgSend(void, "addCursorRect:cursor:", .{ v.getProperty(u.Rect, "visibleRect"), u.cls("NSCursor").msgSend(objc.Object, if (pen) "crosshairCursor" else "openHandCursor", .{}).value });
}

fn canvasDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    if (fv_mod.winOf(fv)) |w| window.fileFocused(w, fv.pane);
    const win = u.obj(self).getProperty(u.Id, "window");
    if (win != null) _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{self});
    const clicks = u.obj(ev).getProperty(i64, "clickCount");
    // The pen draws: a stroke as wide as 3.5 screen points however far the picture is zoomed.
    if (markupOf(fv)) |m| if (m.pen) {
        const scroll = fv.img_scroll orelse return;
        var st = Stroke{ .color = m.color, .width = 3.5 / scroll.getProperty(f64, "magnification") };
        st.points.append(gpa, clampPoint(self, ev)) catch return;
        m.current = st;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
        return;
    };
    if (clicks == 2) {
        const scroll = fv.img_scroll orelse return;
        if (@abs(scroll.getProperty(f64, "magnification") - 1) < 0.01) fit(fv) else setZoom(fv, 1, false);
        return;
    }
    fv.img_drag = u.obj(ev).getProperty(u.Point, "locationInWindow");
}

fn clampPoint(self: u.Id, ev: u.Id) u.Point {
    const p = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    return .{ .x = std.math.clamp(p.x, 0, b.w), .y = std.math.clamp(p.y, 0, b.h) };
}

fn canvasDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    if (markupOf(fv)) |m| if (m.current != null) {
        m.current.?.points.append(gpa, clampPoint(self, ev)) catch return;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
        return;
    };
    const start = fv.img_drag orelse return;
    const scroll = fv.img_scroll orelse return;
    const clip = scroll.getProperty(objc.Object, "contentView");
    const mag = scroll.getProperty(f64, "magnification");
    const now = u.obj(ev).getProperty(u.Point, "locationInWindow");
    var bounds = clip.getProperty(u.Rect, "bounds");
    // The canvas is flipped, the window is not: a drag down moves the picture down.
    bounds.x -= (now.x - start.x) / mag;
    bounds.y += (now.y - start.y) / mag;
    const kept = clip.msgSend(u.Rect, "constrainBoundsRect:", .{bounds});
    clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = kept.x, .y = kept.y }});
    scroll.msgSend(void, "reflectScrolledClipView:", .{clip.value});
    fv.img_drag = now;
}

fn canvasUp(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    if (markupOf(fv)) |m| if (m.current) |st| {
        m.strokes.append(gpa, st) catch {};
        m.current = null;
        updateBar(fv);
        return;
    };
    fv.img_drag = null;
}

pub fn magnified(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fv_mod.fvOf(self) orelse return;
    fv.img_fit = false;
    updateBar(fv);
}

/// The whole picture visible, never enlarged past actual size.
pub fn fit(fv: *fv_mod.FileView) void {
    const scroll = fv.img_scroll orelse return;
    const img = fv.img orelse return;
    const b = scroll.getProperty(u.Rect, "bounds");
    const s = img.getProperty(u.Size, "size");
    if (b.w <= 0 or b.h <= 0 or s.w <= 0 or s.h <= 0) return;
    setZoom(fv, @min(1, @min(b.w / s.w, b.h / s.h)), true);
}

/// Keeps what is in the middle of the pane in the middle.
fn setZoom(fv: *fv_mod.FileView, value: f64, fitting: bool) void {
    const scroll = fv.img_scroll orelse return;
    fv.img_fit = fitting;
    const clip = scroll.getProperty(objc.Object, "contentView");
    const before = clip.getProperty(u.Rect, "bounds");
    const cx = before.x + before.w / 2;
    const cy = before.y + before.h / 2;
    scroll.msgSend(void, "setMagnification:", .{std.math.clamp(value, 0.05, 16)});
    const after = clip.getProperty(u.Rect, "bounds");
    const kept = clip.msgSend(u.Rect, "constrainBoundsRect:", .{u.Rect{ .x = cx - after.w / 2, .y = cy - after.h / 2, .w = after.w, .h = after.h }});
    clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = kept.x, .y = kept.y }});
    scroll.msgSend(void, "reflectScrolledClipView:", .{clip.value});
    updateBar(fv);
}

/// ⌘= and ⌘- with an image in front zoom the picture by a quarter, ⌘0 fits it (Kore `ImageEditor`). False when
/// the front file is not an image, so the key goes on to the window zoom.
pub const ZoomKey = enum { in, out, fit };

pub fn key(fv: *fv_mod.FileView, what: ZoomKey) bool {
    if (fv.img_scroll == null or !fv.shown) return false;
    const scroll = fv.img_scroll.?;
    switch (what) {
        .in => setZoom(fv, scroll.getProperty(f64, "magnification") * 1.25, false),
        .out => setZoom(fv, scroll.getProperty(f64, "magnification") * 0.8, false),
        .fit => fit(fv),
    }
    return true;
}

