//! The PDF viewer (Kore `Files/Renderers/PDFRenderer.swift`): PDFKit's `PDFView` showing continuous pages fitted to
//! the width, a floating toolbar (zoom out, the zoom label that resets to actual size, zoom in, fit width, the thumbnails
//! strip, the page field and count), a thumbnails strip with the page in view outlined in the accent, and find (⌘F,
//! Match Case, a count, previous and next, ⌘G) with every match highlighted. ⌘= ⌘- ⌘0 zoom the pages.
//! The page, the zoom and the strip are kept when the view is made again (`kept.zig`); a hidden tab keeps its view.
//! shortcut: thumbnails are drawn when first shown, on the main thread, and kept; PDFKit's text analysis is not
//! switched off.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const bar = @import("bar.zig");
const kept = @import("kept.zig");
const fv_mod = @import("../fileview.zig");
const c = @import("common.zig");

const gpa = std.heap.c_allocator;
const cap_matches: usize = 5000;

/// NSEdgeInsets.
const Insets = extern struct { top: f64, left: f64, bottom: f64, right: f64 };

const thumb_w: f64 = 84;
const thumb_h: f64 = 108;
const strip_w: f64 = 120;
const thumb_gap: f64 = 12;

const Pdf = struct {
    fv: *fv_mod.FileView,
    host: objc.Object = undefined,
    view: objc.Object = undefined,
    doc: objc.Object = undefined,
    thumbs_scroll: objc.Object = undefined,
    thumbs: objc.Object = undefined,
    area: objc.Object = undefined,
    bar: ?*bar.Bar = null,
    find_bar: ?*bar.Bar = null,
    page_field: ?objc.Object = null,
    find_field: ?objc.Object = null,
    show_thumbs: bool = false,
    page: usize = 0,
    count: usize = 0,
    observer: objc.Object = undefined,
    images: []?objc.Object = &.{},
    // Find
    find_open: bool = false,
    query: std.ArrayList(u8) = .empty,
    match_case: bool = false,
    matches: std.ArrayList(objc.Object) = .empty,
    current: ?usize = null,
    searching: bool = false,
};

var host_class: ?objc.Class = null;
var area_class: ?objc.Class = null;
var thumbs_class: ?objc.Class = null;
var observer_class: ?objc.Class = null;
var field_class: ?objc.Class = null;
var field_delegate: ?objc.Object = null;

fn pdfOf(self: u.Id) ?*Pdf {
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

fn z(v: f64) f64 {
    return look.z(v);
}

// Layout: the strip on the left while it shows, a rule, the pages with the bars over them.

fn layoutHost(p: *Pdf) void {
    const b = p.host.getProperty(u.Rect, "bounds");
    const sw = if (p.show_thumbs) z(strip_w) else 0;
    p.thumbs_scroll.msgSend(void, "setHidden:", .{!p.show_thumbs});
    p.thumbs_scroll.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = sw, .h = b.h }});
    const x = if (p.show_thumbs) sw + 1 else 0;
    p.area.msgSend(void, "setFrame:", .{u.Rect{ .x = x, .y = 0, .w = b.w - x, .h = b.h }});
    p.host.msgSend(void, "setNeedsDisplay:", .{true});
}

fn resized(self: u.Id, _: u.Sel, _: u.Size) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    layoutHost(p);
}

fn hostDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    if (!p.show_thumbs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const col = c.pal();
    draw.fillRect(.{ .x = z(strip_w), .y = 0, .w = 1, .h = b.h }, col.text, look.alpha.border);
}

// Notifications from PDFKit

fn pageChanged(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    track(p);
}

fn foundMatch(self: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    const info = u.obj(note).getProperty(u.Id, "userInfo");
    if (info == null) return;
    const sel = u.obj(info).msgSend(u.Id, "objectForKey:", .{u.str("PDFDocumentFoundSelection").value});
    if (sel == null or p.matches.items.len >= cap_matches) return;
    const s = u.obj(sel);
    s.msgSend(void, "setColor:", .{draw.col(c.pal().accent, look.editor.find_match).value});
    _ = s.msgSend(objc.Object, "retain", .{});
    p.matches.append(gpa, s) catch return;
    if (p.current == null) {
        // The first match at or after the page in view.
        const pages = s.getProperty(objc.Object, "pages");
        if (pages.getProperty(u64, "count") > 0) {
            const pg = pages.msgSend(objc.Object, "objectAtIndex:", .{@as(u64, 0)});
            const idx = p.doc.msgSend(u64, "indexForPage:", .{pg.value});
            if (idx >= p.page) selectMatch(p, p.matches.items.len - 1);
        }
    }
    if (p.matches.items.len % 50 == 1) highlight(p);
    updateFindBar(p);
}

fn endedFind(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    p.searching = false;
    if (p.current == null and p.matches.items.len > 0) selectMatch(p, 0);
    highlight(p);
    updateFindBar(p);
}

fn track(p: *Pdf) void {
    const cur = p.view.getProperty(u.Id, "currentPage");
    if (cur != null) p.page = @intCast(p.doc.msgSend(u64, "indexForPage:", .{cur}));
    updateBar(p);
    p.thumbs.msgSend(void, "setNeedsDisplay:", .{true});
    scrollThumbsTo(p, p.page);
}

// The toolbar

const T_OUT: i64 = 1;
const T_ACTUAL: i64 = 2;
const T_IN: i64 = 3;
const T_FIT: i64 = 4;
const T_THUMBS: i64 = 5;
const T_PREV: i64 = 6;
const T_NEXT: i64 = 7;
const T_CLOSE: i64 = 8;
const T_CASE: i64 = 9;

fn barClick(ctx: ?*anyopaque, tag: i64) void {
    const p: *Pdf = @ptrCast(@alignCast(ctx.?));
    switch (tag) {
        T_OUT => p.view.msgSend(void, "zoomOut:", .{@as(?*anyopaque, null)}),
        T_IN => p.view.msgSend(void, "zoomIn:", .{@as(?*anyopaque, null)}),
        T_ACTUAL => {
            p.view.msgSend(void, "setAutoScales:", .{false});
            p.view.msgSend(void, "setScaleFactor:", .{@as(f64, 1)});
        },
        T_FIT => p.view.msgSend(void, "setAutoScales:", .{true}),
        T_THUMBS => {
            p.show_thumbs = !p.show_thumbs;
            layoutHost(p);
            if (p.show_thumbs) scrollThumbsTo(p, p.page);
        },
        T_PREV => stepMatch(p, false),
        T_NEXT => stepMatch(p, true),
        T_CLOSE => closeFind(p),
        T_CASE => {
            p.match_case = !p.match_case;
            search(p);
        },
        else => {},
    }
    updateBar(p);
}

var count_buf: [24]u8 = undefined;
var pct_buf: [16]u8 = undefined;

fn updateBar(p: *Pdf) void {
    const b = p.bar orelse return;
    const pct = std.fmt.bufPrint(&pct_buf, "{d}%", .{@as(i64, @intFromFloat(@round(p.view.getProperty(f64, "scaleFactor") * 100)))}) catch "";
    count_buf = undefined;
    const total = std.fmt.bufPrint(&count_buf, "/ {d}", .{p.count}) catch "";
    const items = [_]bar.Item{
        .{ .kind = .icon, .sym = "minus.magnifyingglass", .tag = T_OUT, .tip = "Zoom Out (\u{2318}-)" },
        .{ .kind = .label, .text = pct, .tag = T_ACTUAL, .tip = "Actual Size" },
        .{ .kind = .icon, .sym = "plus.magnifyingglass", .tag = T_IN, .tip = "Zoom In (\u{2318}=)" },
        .{ .kind = .icon, .sym = "arrow.left.and.right", .tag = T_FIT, .tip = "Fit Width (\u{2318}0)" },
        .{ .kind = .rule },
        .{ .kind = .icon, .sym = "sidebar.left", .tag = T_THUMBS, .on = p.show_thumbs, .tip = "Thumbnails" },
        .{ .kind = .rule },
        .{ .kind = .field, .w = 36, .tip = "Go to Page" },
        .{ .kind = .label, .text = total },
    };
    bar.setItems(b, &items);
    placeField(p, b, 7, p.page_field, false);
    if (p.page_field) |f| {
        // The number follows the page unless it is being typed.
        const editing = f.getProperty(u.Id, "currentEditor") != null;
        if (!editing) {
            var nb: [16]u8 = undefined;
            const t = std.fmt.bufPrint(&nb, "{d}", .{p.page + 1}) catch "";
            f.msgSend(void, "setStringValue:", .{u.strn(t).value});
        }
    }
}

/// Puts a text field over item `i` of a bar (in the bar's coordinates).
fn placeField(p: *Pdf, b: *bar.Bar, i: usize, field: ?objc.Object, boxed: bool) void {
    _ = p;
    const f = field orelse return;
    const r = bar.rectOf(b, i);
    // shortcut: Kore's `Size.PDF.pageField` (36) boxes the page field; its 16 line and 8 / 2 insets are kept here as numbers, name them when the bar is zoomed apart from the text.
    const inset: f64 = if (boxed) z(8) else z(2);
    f.msgSend(void, "setFrame:", .{u.Rect{ .x = r.x + inset, .y = r.y + (r.h - z(16)) / 2, .w = r.w - 2 * inset, .h = z(16) }});
}

fn makeField(p: *Pdf, placeholder: []const u8, align_right: bool) objc.Object {
    const f = field_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 60, .h = 16 }});
    f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    f.msgSend(void, "setPlaceholderString:", .{u.strn(placeholder).value});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setFont:", .{c.sysFont(z(if (align_right) look.font.label else look.font.body), false, false).value});
    f.msgSend(void, "setTextColor:", .{draw.col(c.pal().text, 1).value});
    if (align_right) f.msgSend(void, "setAlignment:", .{@as(i64, 1)});
    f.msgSend(void, "setDelegate:", .{field_delegate.?.value});
    return f;
}

/// Return in a field: the page field goes to its page, the find field to the next match.
fn fieldCommand(_: u.Id, _: u.Sel, ctl: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const p = pdfOf(ctl) orelse return false;
    const name = std.mem.span(objc.c.sel_getName(sel));
    const is_find = if (p.find_field) |f| f.value == ctl else false;
    if (std.mem.eql(u8, name, "insertNewline:")) {
        if (is_find) {
            stepMatch(p, true);
        } else {
            const t = std.mem.trim(u8, u.utf8(u.obj(ctl).getProperty(objc.Object, "stringValue")), " ");
            if (std.fmt.parseInt(usize, t, 10)) |n| goToPage(p, if (n > 0) n - 1 else 0) else |_| {}
            updateBar(p);
            const win = u.obj(ctl).getProperty(u.Id, "window");
            if (win != null) _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{p.view.value});
        }
        return true;
    }
    if (std.mem.eql(u8, name, "cancelOperation:") and is_find) {
        closeFind(p);
        return true;
    }
    return false;
}

fn fieldChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const f = u.obj(note).getProperty(objc.Object, "object");
    const p = pdfOf(f.value) orelse return;
    if (p.find_field == null or p.find_field.?.value != f.value) return;
    p.query.clearRetainingCapacity();
    p.query.appendSlice(gpa, u.utf8(f.getProperty(objc.Object, "stringValue"))) catch return;
    search(p);
}

fn goToPage(p: *Pdf, index: usize) void {
    if (p.count == 0) return;
    const pg = p.doc.msgSend(u.Id, "pageAtIndex:", .{@as(u64, @min(index, p.count - 1))});
    if (pg != null) p.view.msgSend(void, "goToPage:", .{pg});
}

// Find

pub fn openFind(ctx: ?*anyopaque) void {
    const p: *Pdf = @ptrCast(@alignCast(ctx orelse return));
    if (!p.find_open) {
        p.find_open = true;
        const fb = bar.create(p, barClick) orelse return;
        bar.pinTopRight(fb);
        p.find_bar = fb;
        p.area.msgSend(void, "addSubview:", .{fb.view.value});
        const f = makeField(p, "Find", false);
        p.find_field = f;
        fb.view.msgSend(void, "addSubview:", .{f.value});
        // The selection, when it is one line, becomes the query.
        const sel = p.view.getProperty(u.Id, "currentSelection");
        if (sel != null) {
            const s = u.utf8(u.obj(sel).getProperty(objc.Object, "string"));
            if (s.len > 0 and std.mem.indexOfScalar(u8, s, '\n') == null) {
                p.query.clearRetainingCapacity();
                p.query.appendSlice(gpa, s) catch {};
            }
        }
        f.msgSend(void, "setStringValue:", .{u.strn(p.query.items).value});
        updateFindBar(p);
        search(p);
    }
    if (p.find_field) |f| {
        const win = f.getProperty(u.Id, "window");
        if (win != null) {
            _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{f.value});
            f.msgSend(void, "selectText:", .{@as(?*anyopaque, null)});
        }
    }
}

fn closeFind(p: *Pdf) void {
    if (!p.find_open) return;
    p.find_open = false;
    cancelSearch(p);
    clearMatches(p);
    p.view.msgSend(void, "setHighlightedSelections:", .{@as(?*anyopaque, null)});
    if (p.find_field) |f| {
        f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        f.msgSend(void, "removeFromSuperview", .{});
    }
    p.find_field = null;
    if (p.find_bar) |fb| bar.destroy(fb);
    p.find_bar = null;
    const win = p.view.getProperty(u.Id, "window");
    if (win != null) _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{p.view.value});
}

fn clearMatches(p: *Pdf) void {
    for (p.matches.items) |m| _ = m.msgSend(objc.Object, "release", .{});
    p.matches.clearRetainingCapacity();
    p.current = null;
}

fn cancelSearch(p: *Pdf) void {
    p.doc.msgSend(void, "cancelFindString", .{});
    const nc = u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{});
    nc.msgSend(void, "removeObserver:name:object:", .{ p.observer.value, u.str("PDFDocumentDidFindMatch").value, p.doc.value });
    nc.msgSend(void, "removeObserver:name:object:", .{ p.observer.value, u.str("PDFDocumentDidEndFind").value, p.doc.value });
    p.searching = false;
}

fn search(p: *Pdf) void {
    cancelSearch(p);
    clearMatches(p);
    p.view.msgSend(void, "setHighlightedSelections:", .{@as(?*anyopaque, null)});
    updateFindBar(p);
    if (!p.find_open or p.query.items.len == 0) return;
    const nc = u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{});
    nc.msgSend(void, "addObserver:selector:name:object:", .{ p.observer.value, objc.sel("foundMatch:").value, u.str("PDFDocumentDidFindMatch").value, p.doc.value });
    nc.msgSend(void, "addObserver:selector:name:object:", .{ p.observer.value, objc.sel("endedFind:").value, u.str("PDFDocumentDidEndFind").value, p.doc.value });
    p.searching = true;
    // NSCaseInsensitiveSearch is 1: Match Case off.
    p.doc.msgSend(void, "beginFindString:withOptions:", .{ u.strn(p.query.items).value, @as(u64, if (p.match_case) 0 else 1) });
}

fn highlight(p: *Pdf) void {
    const arr = u.cls("NSMutableArray").msgSend(objc.Object, "array", .{});
    for (p.matches.items[0..@min(p.matches.items.len, 2000)]) |m| arr.msgSend(void, "addObject:", .{m.value});
    p.view.msgSend(void, "setHighlightedSelections:", .{arr.value});
}

fn selectMatch(p: *Pdf, i: usize) void {
    p.current = i;
    const m = p.matches.items[i];
    p.view.msgSend(void, "setCurrentSelection:animate:", .{ m.value, false });
    p.view.msgSend(void, "goToSelection:", .{m.value});
}

fn stepMatch(p: *Pdf, forward: bool) void {
    const n = p.matches.items.len;
    if (n == 0) return;
    const cur = p.current orelse (if (forward) n - 1 else 0);
    selectMatch(p, if (forward) (cur + 1) % n else (cur + n - 1) % n);
    updateFindBar(p);
}

/// ⌘G and ⇧⌘G.
pub fn findStep(ctx: ?*anyopaque, forward: bool) void {
    const p: *Pdf = @ptrCast(@alignCast(ctx orelse return));
    if (!p.find_open) return openFind(ctx);
    stepMatch(p, forward);
}

var find_count: [24]u8 = undefined;

fn updateFindBar(p: *Pdf) void {
    const fb = p.find_bar orelse return;
    const n = p.matches.items.len;
    const label: []const u8 = if (p.query.items.len == 0) "" else if (n == 0) (if (p.searching) "" else "No results") else blk: {
        const total = if (n >= cap_matches) std.fmt.bufPrint(&find_count, "{d} of {d}+", .{ (p.current orelse 0) + 1, cap_matches }) else std.fmt.bufPrint(&find_count, "{d} of {d}", .{ (p.current orelse 0) + 1, n });
        break :blk total catch "";
    };
    const items = [_]bar.Item{
        .{ .kind = .field, .w = 170, .on = true, .danger = p.query.items.len > 0 and !p.searching and n == 0 },
        .{ .kind = .label, .text = "Aa", .tag = T_CASE, .strong = p.match_case, .tip = "Match Case" },
        .{ .kind = .label, .text = label },
        .{ .kind = .icon, .sym = "arrow.up", .tag = T_PREV, .enabled = n > 0, .tip = "Previous Match (\u{21E7}\u{2318}G)" },
        .{ .kind = .icon, .sym = "arrow.down", .tag = T_NEXT, .enabled = n > 0, .tip = "Next Match (\u{2318}G)" },
        .{ .kind = .icon, .sym = "xmark", .tag = T_CLOSE, .tip = "Close (Esc)" },
    };
    bar.setItems(fb, &items);
    placeField(p, fb, 0, p.find_field, true);
}

// ⌘= ⌘- ⌘0

pub fn zoomKey(ctx: ?*anyopaque, what: u8) void {
    const p: *Pdf = @ptrCast(@alignCast(ctx orelse return));
    switch (what) {
        0 => p.view.msgSend(void, "zoomIn:", .{@as(?*anyopaque, null)}),
        1 => p.view.msgSend(void, "zoomOut:", .{@as(?*anyopaque, null)}),
        else => p.view.msgSend(void, "setAutoScales:", .{true}),
    }
    updateBar(p);
}

// The thumbnails strip

fn thumbImage(p: *Pdf, i: usize) ?objc.Object {
    if (i >= p.images.len) return null;
    if (p.images[i]) |img| return img;
    const pg = p.doc.msgSend(u.Id, "pageAtIndex:", .{@as(u64, i)});
    if (pg == null) return null;
    // kPDFDisplayBoxCropBox is 1.
    const img = u.obj(pg).msgSend(u.Id, "thumbnailOfSize:forBox:", .{ u.Size{ .w = z(thumb_w), .h = z(thumb_h) }, @as(i64, 1) });
    if (img == null) return null;
    const o = u.obj(img);
    _ = o.msgSend(objc.Object, "retain", .{});
    p.images[i] = o;
    return o;
}

fn thumbRect(i: usize) u.Rect {
    return .{ .x = (z(strip_w) - z(thumb_w)) / 2, .y = z(thumb_gap) + @as(f64, @floatFromInt(i)) * (z(thumb_h) + z(thumb_gap)), .w = z(thumb_w), .h = z(thumb_h) };
}

fn drawThumbs(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    const col = c.pal();
    const v = u.obj(self).getProperty(u.Rect, "visibleRect");
    draw.fillRect(v, col.background, 1);
    const step = z(thumb_h) + z(thumb_gap);
    const first: usize = @intFromFloat(@max(0, @floor((v.y - z(thumb_gap)) / step)));
    var i = first;
    while (i < p.count) : (i += 1) {
        const r = thumbRect(i);
        if (r.y > v.y + v.h) break;
        if (thumbImage(p, i)) |img| {
            img.msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{ r, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null) });
        } else draw.fillRect(r, col.surface, 1);
        const cur = i == p.page;
        draw.strokeRound(r, 0, if (cur) col.accent else col.text, if (cur) 1 else look.alpha.border, if (cur) 1.5 else look.stroke.hairline);
    }
}

fn thumbDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const p = pdfOf(self) orelse return;
    const pt = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const step = z(thumb_h) + z(thumb_gap);
    if (pt.y < z(thumb_gap)) return;
    const i: usize = @intFromFloat(@floor((pt.y - z(thumb_gap)) / step));
    if (i < p.count) goToPage(p, i);
}

fn scrollThumbsTo(p: *Pdf, i: usize) void {
    if (!p.show_thumbs) return;
    const r = thumbRect(i);
    const v = p.thumbs.getProperty(u.Rect, "visibleRect");
    if (r.y >= v.y and r.y + r.h <= v.y + v.h) return;
    p.thumbs.msgSend(void, "scrollPoint:", .{u.Point{ .x = 0, .y = @max(0, r.y + r.h / 2 - v.h / 2) }});
}

// Loading

pub fn load(fv: *fv_mod.FileView) void {
    const cls = objc.getClass("PDFView") orelse {
        fv.state = .unreadable;
        return;
    };
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(fv.path).value});
    const doc_cls = objc.getClass("PDFDocument") orelse return;
    const doc_id = doc_cls.msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithURL:", .{url.value});
    if (doc_id == null or u.obj(doc_id).getProperty(bool, "isLocked")) {
        fv.state = .unreadable;
        return;
    }
    if (host_class == null) {
        host_class = u.defineClass("NSView", "MTPdfHost", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", hostDraw },
            .{ "resizeSubviewsWithOldSize:", resized },
        }, null);
        area_class = u.defineClass("NSView", "MTPdfArea", null, .{.{ "isFlipped", yes }}, null);
        thumbs_class = u.defineClass("NSView", "MTPdfThumbs", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", drawThumbs },
            .{ "mouseDown:", thumbDown },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        observer_class = u.defineClass("NSObject", "MTPdfObserver", "mt_ptr", .{
            .{ "pageChanged:", pageChanged },
            .{ "foundMatch:", foundMatch },
            .{ "endedFind:", endedFind },
        }, null);
        field_class = u.defineClass("NSTextField", "MTPdfField", "mt_ptr", .{}, null);
        field_delegate = u.defineClass("NSObject", "MTPdfFieldDelegate", null, .{
            .{ "controlTextDidChange:", fieldChanged },
            .{ "control:textView:doCommandBySelector:", fieldCommand },
        }, null).msgSend(objc.Object, "new", .{});
    }
    const p = gpa.create(Pdf) catch return;
    p.* = .{ .fv = fv };
    const doc = u.obj(doc_id);
    p.doc = doc;
    p.count = @intCast(doc.getProperty(u64, "pageCount"));
    p.images = gpa.alloc(?objc.Object, p.count) catch &.{};
    @memset(p.images, null);
    const pv = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    pv.msgSend(void, "setDocument:", .{doc.value});
    // Continuous pages, a gap between them, the window's ground behind: the pages carry their own white.
    pv.msgSend(void, "setDisplayMode:", .{@as(i64, 1)});
    pv.msgSend(void, "setDisplaysPageBreaks:", .{true});
    pv.msgSend(void, "setPageShadowsEnabled:", .{false});
    pv.msgSend(void, "setPageBreakMargins:", .{Insets{ .top = z(12), .left = z(12), .bottom = z(12), .right = z(12) }});
    pv.msgSend(void, "setBackgroundColor:", .{draw.col(c.pal().background, 1).value});
    pv.msgSend(void, "setAutoScales:", .{true});
    pv.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    p.view = pv;
    const host = host_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    host.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    p.host = host;
    const area = area_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    area.msgSend(void, "setAutoresizesSubviews:", .{true});
    pv.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    area.msgSend(void, "addSubview:", .{pv.value});
    p.area = area;
    const thumbs = thumbs_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = z(strip_w), .h = z(thumb_gap) + @as(f64, @floatFromInt(p.count)) * (z(thumb_h) + z(thumb_gap)) }});
    thumbs.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    p.thumbs = thumbs;
    const ts = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = z(strip_w), .h = 100 }});
    ts.msgSend(void, "setDrawsBackground:", .{false});
    ts.msgSend(void, "setHasVerticalScroller:", .{true});
    ts.msgSend(void, "setAutohidesScrollers:", .{true});
    ts.msgSend(void, "setScrollerStyle:", .{@as(i64, 1)});
    ts.msgSend(void, "setDocumentView:", .{thumbs.value});
    p.thumbs_scroll = ts;
    host.msgSend(void, "addSubview:", .{ts.value});
    host.msgSend(void, "addSubview:", .{area.value});
    // The toolbar over the pages' bottom, and the field for the page number in it.
    p.bar = bar.create(p, barClick);
    if (p.bar) |b| {
        area.msgSend(void, "addSubview:", .{b.view.value});
        const f = makeField(p, "", true);
        p.page_field = f;
        b.view.msgSend(void, "addSubview:", .{f.value});
    }
    const obs = observer_class.?.msgSend(objc.Object, "new", .{});
    obs.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    p.observer = obs;
    const nc = u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{});
    nc.msgSend(void, "addObserver:selector:name:object:", .{ obs.value, objc.sel("pageChanged:").value, u.str("PDFViewPageChanged").value, pv.value });
    nc.msgSend(void, "addObserver:selector:name:object:", .{ obs.value, objc.sel("pageChanged:").value, u.str("PDFViewScaleChanged").value, pv.value });
    fv.render_ctx = p;
    fv.render_free = free;
    fv_mod.addContent(fv, host);
    layoutHost(p);
    // "24 pages" (the size follows from the file view).
    var fb: [32]u8 = undefined;
    fv_mod.setFacts(fv, std.fmt.bufPrint(&fb, "{d} {s}", .{ p.count, if (p.count == 1) "page" else "pages" }) catch "");
    if (kept.take(fv.path)) |k| {
        if (!k.fit and k.scale > 0) {
            pv.msgSend(void, "setAutoScales:", .{false});
            pv.msgSend(void, "setScaleFactor:", .{k.scale});
        }
        p.show_thumbs = k.thumbs;
        layoutHost(p);
        goToPage(p, @intFromFloat(k.at));
    }
    updateBar(p);
}

/// The PDF's context for the file view's keys, or null when it shows none.
pub fn ctxOf(fv: *const fv_mod.FileView) ?*anyopaque {
    return if (fv.viewer == .pdf) fv.render_ctx else null;
}

fn free(ctx: ?*anyopaque) void {
    const p: *Pdf = @ptrCast(@alignCast(ctx orelse return));
    kept.save(p.fv.path, .{ .at = @floatFromInt(p.page), .scale = p.view.getProperty(f64, "scaleFactor"), .fit = p.view.getProperty(bool, "autoScales"), .thumbs = p.show_thumbs });
    const nc = u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{});
    nc.msgSend(void, "removeObserver:", .{p.observer.value});
    p.doc.msgSend(void, "cancelFindString", .{});
    p.observer.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    p.host.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    p.thumbs.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    for ([_]?objc.Object{ p.page_field, p.find_field }) |maybe| if (maybe) |f| {
        f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    };
    if (p.bar) |b| bar.destroy(b);
    if (p.find_bar) |b| bar.destroy(b);
    clearMatches(p);
    p.matches.deinit(gpa);
    p.query.deinit(gpa);
    for (p.images) |maybe| if (maybe) |img| {
        _ = img.msgSend(objc.Object, "release", .{});
    };
    if (p.images.len > 0) gpa.free(p.images);
    gpa.destroy(p);
}
