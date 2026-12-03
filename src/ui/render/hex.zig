//! The hex view (Kore `Files/Renderers/HexRenderer.swift`): a read-only view of any file that does not decode as
//! text, 16 bytes a row with the offset, the pairs and their ASCII, a sticky header, a selection that copies as hex
//! or ASCII, the arrow, page and ⌘ keys, and the byte under the pointer lit in both columns. Only the visible rows
//! are drawn and the file is read 64 KB at a time (sixteen kept), so a file of any size opens at once; past a few
//! million points the scroll position maps onto the rows by proportion (`model/hexview.zig`).
//! The font is the Code font card's (`draw.Face.code`), as Kore's `KoreSettings.codeFont`.
//! shortcut: pages are read on the main thread, not on a queue.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const hv = @import("../../model/hexview.zig");
const fsutil = @import("../../agent/fsutil.zig");
const window = @import("../window.zig");
const fv_mod = @import("../fileview.zig");
const c = @import("common.zig");

const gpa = std.heap.c_allocator;
const kept: usize = 16;

const Page = struct { n: i64 = -1, len: usize = 0, data: []u8 = &.{} };

const Hex = struct {
    fv: *fv_mod.FileView,
    path: [:0]u8,
    size: i64 = 0,
    pages: [kept]Page = @splat(.{}),
    next_slot: usize = 0,
    view: objc.Object = undefined,
    scroll: objc.Object = undefined,
    /// Selection as byte offsets: from the anchor to the caret, inclusive.
    anchor: i64 = 0,
    caret: i64 = 0,
    /// The column of the last click: ⌘C copies that form.
    in_ascii: bool = false,
    /// The byte under the pointer.
    hovered: ?i64 = null,
};

var view_class: ?objc.Class = null;

fn hexOf(self: u.Id) ?*Hex {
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

// Sizes

fn rowH() f64 {
    return c.z(look.editor.line);
}

fn fontSize() f64 {
    return c.z(look.editor.font_size);
}

fn advance() f64 {
    return draw.textWidth("0", fontSize(), .code);
}

fn colX(col: usize) f64 {
    return c.z(look.hex.leading) + @as(f64, @floatFromInt(col)) * advance();
}

fn rows(h: *const Hex) i64 {
    return hv.rows(h.size);
}

fn docHeight(h: *const Hex) f64 {
    return @min(@as(f64, @floatFromInt(rows(h))) * rowH() + rowH(), hv.height_cap);
}

// Reading

fn page(h: *Hex, n: i64) ?*Page {
    for (&h.pages) |*p| if (p.n == n) return p;
    const slot = &h.pages[h.next_slot];
    h.next_slot = (h.next_slot + 1) % kept;
    if (slot.data.len == 0) slot.data = gpa.alloc(u8, hv.page_size) catch return null;
    slot.len = fsutil.readAt(h.path, @as(u64, @intCast(n)) * hv.page_size, slot.data);
    slot.n = n;
    return slot;
}

fn byteAt(h: *Hex, off: i64) ?u8 {
    if (off < 0 or off >= h.size) return null;
    const p = page(h, @divTrunc(off, @as(i64, hv.page_size))) orelse return null;
    const i: usize = @intCast(@mod(off, @as(i64, hv.page_size)));
    return if (i < p.len) p.data[i] else null;
}

// Geometry of what shows

fn visible(h: *const Hex) u.Rect {
    return h.view.getProperty(u.Rect, "visibleRect");
}

fn topRow(h: *const Hex) f64 {
    const v = visible(h);
    const df = h.view.getProperty(u.Rect, "frame");
    return hv.topRow(v.y, v.h, df.h, rowH(), rows(h));
}

fn rowTop(h: *const Hex, row: i64) f64 {
    const v = visible(h);
    return v.y + rowH() + (@as(f64, @floatFromInt(row)) - topRow(h)) * rowH();
}

fn rowAt(h: *const Hex, y: f64) i64 {
    const v = visible(h);
    const r: i64 = @intFromFloat(@floor(topRow(h) + (y - v.y - rowH()) / rowH()));
    return std.math.clamp(r, 0, rows(h) - 1);
}

// Drawing

fn drawHex(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const h = hexOf(self) orelse return;
    const p = c.pal();
    const v = visible(h);
    draw.fillRect(v, p.background, 1);
    const first = rowAt(h, v.y + rowH());
    const last = rowAt(h, v.y + v.h);
    const lo = @min(h.anchor, h.caret);
    const hi = @max(h.anchor, h.caret);
    draw.saveState();
    u.rectClip(.{ .x = v.x, .y = v.y + rowH(), .w = v.w, .h = @max(v.h - rowH(), 0) });
    var r = first;
    while (r <= last) : (r += 1) drawRow(h, r, lo, hi, p);
    draw.restoreState();
    // The sticky header: the byte numbers and ASCII, over a ground, a rule under.
    draw.fillRect(.{ .x = v.x, .y = v.y, .w = v.w, .h = rowH() }, p.background, 1);
    const fs = fontSize();
    const cy = v.y + rowH() / 2;
    for (0..hv.bytes_per_row) |i| {
        var b: [2]u8 = undefined;
        _ = std.fmt.bufPrint(&b, "{X:0>2}", .{i}) catch {};
        draw.textMid(&b, colX(hv.hexColumn(i)), cy, advance() * 2 + 2, fs, p.tertiary, .code);
    }
    draw.textMid("ASCII", colX(hv.asciiColumn()), cy, advance() * 6, fs, p.tertiary, .code);
    draw.fillRect(.{ .x = v.x, .y = v.y + rowH() - 1, .w = v.w, .h = 1 }, p.text, look.alpha.border);
}

fn drawRow(h: *Hex, row: i64, lo: i64, hi: i64, p: @import("../theme.zig").Palette) void {
    const top = rowTop(h, row);
    const cy = top + rowH() / 2;
    const fs = fontSize();
    const adv = advance();
    const start = row * @as(i64, hv.bytes_per_row);
    var ob: [16]u8 = undefined;
    const off = std.fmt.bufPrint(&ob, "{X:0>8}", .{@as(u64, @intCast(start))}) catch "";
    draw.textMid(off, colX(0), cy, adv * 9, fs, p.tertiary, .code);
    // Fills first: hover in both columns, then the selection (joined across the space between selected bytes).
    var i: usize = 0;
    while (i < hv.bytes_per_row) : (i += 1) {
        const o = start + @as(i64, @intCast(i));
        if (o >= h.size) break;
        const hx = colX(hv.hexColumn(i));
        const ax = colX(hv.asciiColumn() + i);
        if (h.hovered != null and h.hovered.? == o) {
            draw.fillRect(.{ .x = hx, .y = top, .w = adv * 2, .h = rowH() }, p.text, 0.10);
            draw.fillRect(.{ .x = ax, .y = top, .w = adv, .h = rowH() }, p.text, 0.10);
        }
        if (o >= lo and o <= hi) {
            const joins = o + 1 <= hi and i != hv.bytes_per_row - 1;
            const w: f64 = adv * (if (joins) (if (i == hv.group - 1) @as(f64, 4) else 3) else 2);
            draw.fillRect(.{ .x = hx, .y = top, .w = w, .h = rowH() }, p.accent, look.editor.selection);
            draw.fillRect(.{ .x = ax, .y = top, .w = adv, .h = rowH() }, p.accent, look.editor.selection);
        }
    }
    // The bytes, a run of the same colour at a time.
    var run_start: usize = 0;
    var run_zero = false;
    var run: [16 * 4]u8 = undefined;
    var n: usize = 0;
    var arun: [16]u8 = undefined;
    var an: usize = 0;
    i = 0;
    while (i <= hv.bytes_per_row) : (i += 1) {
        const o = start + @as(i64, @intCast(i));
        const b: ?u8 = if (i < hv.bytes_per_row) byteAt(h, o) else null;
        const zero = if (b) |x| x == 0 else false;
        if ((b == null or zero != run_zero) and n > 0) {
            draw.textMid(run[0..n], colX(hv.hexColumn(run_start)), cy, adv * @as(f64, @floatFromInt(n + 1)), fs, if (run_zero) p.tertiary else p.text, .code);
            draw.textMid(arun[0..an], colX(hv.asciiColumn() + run_start), cy, adv * @as(f64, @floatFromInt(an)) + 2, fs, if (run_zero) p.tertiary else p.secondary, .code);
            n = 0;
            an = 0;
        }
        const x = b orelse break;
        if (n == 0) {
            run_start = i;
            run_zero = zero;
        }
        const hexd = "0123456789ABCDEF";
        run[n] = hexd[x >> 4];
        run[n + 1] = hexd[x & 15];
        n += 2;
        // A space between pairs, two after the eighth.
        if (i + 1 < hv.bytes_per_row) {
            run[n] = ' ';
            n += 1;
            if (i + 1 == hv.group) {
                run[n] = ' ';
                n += 1;
            }
        }
        arun[an] = if (hv.isPrintable(x)) x else '.';
        an += 1;
    }
}

// Mouse and keys

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

/// The byte under a point and whether it is in the ASCII column; null off the bytes.
fn hit(h: *const Hex, pt: u.Point) ?struct { off: i64, ascii: bool } {
    const v = visible(h);
    if (h.size <= 0 or pt.y <= v.y + rowH()) return null;
    const row = rowAt(h, pt.y);
    const col: i64 = @intFromFloat(@floor((pt.x - c.z(look.hex.leading)) / advance()));
    const b = hv.byteAt(col, h.in_ascii);
    return .{ .off = @min(row * @as(i64, hv.bytes_per_row) + @as(i64, @intCast(b.byte)), h.size - 1), .ascii = b.ascii };
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    if (fv_mod.winOf(h.fv)) |w| window.fileFocused(w, h.fv.pane);
    const w = u.obj(self).getProperty(u.Id, "window");
    if (w != null) _ = u.obj(w).msgSend(bool, "makeFirstResponder:", .{self});
    const t = hit(h, pointOf(self, ev)) orelse return;
    h.in_ascii = t.ascii;
    h.caret = t.off;
    if (u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) == 0) h.anchor = t.off;
    changed(h);
}

fn mouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    // Past the edge the view scrolls on.
    _ = u.obj(self).msgSend(bool, "autoscroll:", .{ev});
    const t = hit(h, pointOf(self, ev)) orelse return;
    h.caret = t.off;
    changed(h);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    const next: ?i64 = if (hit(h, pointOf(self, ev))) |t| t.off else null;
    if (next != h.hovered) {
        h.hovered = next;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    if (h.hovered != null) {
        h.hovered = null;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn changed(h: *Hex) void {
    h.view.msgSend(void, "setNeedsDisplay:", .{true});
    publish(h);
}

fn publish(h: *Hex) void {
    var b: [96]u8 = undefined;
    fv_mod.setFacts(h.fv, hv.status(&b, h.caret, @intCast(@abs(h.caret - h.anchor) + 1)));
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    if (h.size <= 0) return;
    const row: i64 = hv.bytes_per_row;
    const v = visible(h);
    const page_rows: i64 = @max(@as(i64, @intFromFloat((v.h - rowH()) / rowH())) - 1, 1);
    const flags = u.obj(ev).getProperty(u64, "modifierFlags");
    const command = flags & (1 << 20) != 0;
    const shift = flags & (1 << 17) != 0;
    const mv: ?i64 = switch (u.obj(ev).getProperty(u16, "keyCode")) {
        123 => if (command) -@mod(h.caret, row) else -1,
        124 => if (command) row - 1 - @mod(h.caret, row) else 1,
        125 => if (command) h.size else row,
        126 => if (command) -h.size else -row,
        121 => page_rows * row,
        116 => -page_rows * row,
        115 => -h.size,
        119 => h.size,
        else => null,
    };
    const m = mv orelse return;
    h.caret = std.math.clamp(h.caret + m, 0, h.size - 1);
    if (!shift) h.anchor = h.caret;
    changed(h);
    reveal(h, h.caret);
}

/// Scrolls just enough to show the byte's row.
fn reveal(h: *Hex, off: i64) void {
    const target = @divTrunc(off, @as(i64, hv.bytes_per_row));
    const v = visible(h);
    const vis_rows: i64 = @max(@as(i64, @intFromFloat((v.h - rowH()) / rowH())), 1);
    const top: i64 = @intFromFloat(@ceil(topRow(h)));
    if (!(target < top or target >= top + vis_rows - 1)) return;
    const new_top: i64 = if (target < top) target else target - vis_rows + 2;
    const df = h.view.getProperty(u.Rect, "frame");
    const max_top = @max(@as(f64, @floatFromInt(rows(h) - vis_rows)), 1);
    const scrollable = @max(df.h - v.h, 0);
    const y = std.math.clamp(@as(f64, @floatFromInt(new_top)) / max_top * scrollable, 0, scrollable);
    const clip = h.scroll.getProperty(objc.Object, "contentView");
    clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = v.x, .y = y }});
    h.scroll.msgSend(void, "reflectScrolledClipView:", .{clip.value});
}

fn selectAll(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    h.anchor = 0;
    h.caret = @max(h.size - 1, 0);
    changed(h);
}

fn copyAction(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const h = hexOf(self) orelse return;
    if (h.size <= 0) return;
    const lo = @min(h.anchor, h.caret);
    const hi = @min(@max(h.anchor, h.caret) + 1, lo + hv.copy_cap);
    const n: usize = @intCast(hi - lo);
    const bytes = gpa.alloc(u8, n) catch return;
    defer gpa.free(bytes);
    const got = fsutil.readAt(h.path, @intCast(lo), bytes);
    const out = gpa.alloc(u8, got * 3 + 1) catch return;
    defer gpa.free(out);
    const text = hv.copyText(out, bytes[0..got], h.in_ascii);
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    pb.msgSend(void, "clearContents", .{});
    _ = pb.msgSend(bool, "setString:forType:", .{ u.strn(text).value, u.str("public.utf8-plain-text").value });
}

/// The view over the file at `fv.path`, or false when it cannot be read.
pub fn load(fv: *fv_mod.FileView) bool {
    const st = fsutil.stat(fv.path) orelse return false;
    const path = gpa.dupeSentinel(u8, fv.path, 0) catch return false;
    const h = gpa.create(Hex) catch {
        gpa.free(path);
        return false;
    };
    h.* = .{ .fv = fv, .path = path, .size = @intCast(st.size) };
    if (view_class == null) view_class = u.defineClass("NSView", "MTHexView", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawHex },
        .{ "mouseDown:", mouseDown },
        .{ "mouseDragged:", mouseDragged },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "keyDown:", keyDown },
        .{ "selectAll:", selectAll },
        .{ "copy:", copyAction },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    const width = colX(hv.columns()) + c.z(look.hex.leading);
    const doc = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = width, .h = docHeight(h) }});
    doc.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(h))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x20 | 0x200), doc.value, @as(?*anyopaque, null) });
    doc.msgSend(void, "addTrackingArea:", .{area.value});
    const scroll = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    scroll.msgSend(void, "setDrawsBackground:", .{false});
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setHasHorizontalScroller:", .{true});
    scroll.msgSend(void, "setAutohidesScrollers:", .{true});
    scroll.msgSend(void, "setScrollerStyle:", .{@as(i64, 1)});
    scroll.msgSend(void, "setDocumentView:", .{doc.value});
    // The header is drawn over the rows: nothing may be copied on a scroll.
    scroll.getProperty(objc.Object, "contentView").msgSend(void, "setCopiesOnScroll:", .{false});
    h.view = doc;
    h.scroll = scroll;
    fv.render_ctx = h;
    fv.render_free = free;
    fv_mod.addContent(fv, scroll);
    publish(h);
    return true;
}

fn free(ctx: ?*anyopaque) void {
    const h: *Hex = @ptrCast(@alignCast(ctx orelse return));
    h.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    for (h.pages) |p| if (p.data.len > 0) gpa.free(p.data);
    gpa.free(h.path);
    gpa.destroy(h);
}
