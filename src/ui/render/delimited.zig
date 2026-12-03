//! CSV and TSV as a grid drawn by hand (Kore `DelimitedRenderer`, look section 2): the first row is the header, always
//! in view at the top; a row-number gutter, always in view at the left; columns that fit the header and the first rows
//! (60 to 280 points), that drag at their rule and fit on a double click; a three-way sort on a header click
//! (ascending, descending, the file's order; numbers as numbers in a numeric column); a rectangle of cells that
//! selects with the mouse or the keys and copies as tab-separated text; a note under the last row of a file cut short;
//! `Row n, Col m` in the status row. Only the visible cells are drawn, so a 100,000-row file costs its parse.
//! The cell grid, the header and the gutter are one view: the header and the gutter are drawn last, at the visible
//! rectangle's top and left edges, and the scroll view does not copy pixels on a scroll.
//! shortcut: the sort runs on the main thread (Kore sorts off it); a file of 100,000 rows sorts in a few ms.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const csv = @import("../../model/csv.zig");
const overlay = @import("../overlay.zig");
const fv_mod = @import("../fileview.zig");
const c = @import("common.zig");

const gpa = std.heap.c_allocator;

pub const Data = struct {
    table: csv.Table,
    delim: csv.Delim,
    /// Per column: nine in ten cells are numbers (right aligned, numeric sort).
    numeric: []bool,
    /// Per column: its width, and its left edge from the gutter's right edge (one more for the last right edge).
    widths: []f64,
    lefts: []f64,
    gutter: f64 = 0,
    /// Display row i shows table row `order[i]`, or i + 1 in the file's order.
    order: ?[]u32 = null,
    sort_col: ?usize = null,
    sort_asc: bool = true,
    sel: csv.Selection = .{},
    hover: ?usize = null,
    resizing: ?struct { col: usize, start_x: f64, width: f64 } = null,
    view: objc.Object = undefined,
    scroll: objc.Object = undefined,
    observer: objc.Object = undefined,
    fv: ?*fv_mod.FileView = null,
};

var view_class: ?objc.Class = null;
var observer_class: ?objc.Class = null;

fn dataOf(self: u.Id) ?*Data {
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

// Sizes (Kore `Size.Grid`, x zoom)

fn rowH() f64 {
    return @round(c.z(look.grid.row));
}

fn pad() f64 {
    return c.z(look.grid.cell_padding);
}

fn fontSize() f64 {
    return c.z(look.grid.font);
}

fn sortRoom() f64 {
    return c.z(look.grid.sort_glyph + look.grid.sort_gap);
}

fn dataRows(d: *const Data) usize {
    return d.table.rows - 1;
}

fn noteRows(d: *const Data) usize {
    return if (d.table.truncated) 1 else 0;
}

fn contentWidth(d: *const Data) f64 {
    return d.gutter + d.lefts[d.lefts.len - 1];
}

fn contentHeight(d: *const Data) f64 {
    return rowH() * @as(f64, @floatFromInt(1 + dataRows(d) + noteRows(d)));
}

fn rowTop(display: usize) f64 {
    return rowH() * @as(f64, @floatFromInt(display + 1));
}

fn colX(d: *const Data, col: usize) f64 {
    return d.gutter + d.lefts[col];
}

fn visible(d: *const Data) u.Rect {
    return d.view.getProperty(u.Rect, "visibleRect");
}

/// Display rows touching `[y0, y1)`, or null.
fn rowsIn(d: *const Data, y0: f64, y1: f64) ?struct { first: usize, last: usize } {
    const n = dataRows(d) + noteRows(d);
    if (n == 0) return null;
    const first: usize = @intFromFloat(@max(@floor(y0 / rowH()) - 1, 0));
    const last_f = @floor(y1 / rowH());
    if (last_f < 0) return null;
    const last: usize = @min(@as(usize, @intFromFloat(last_f)), n - 1);
    return if (first <= last) .{ .first = first, .last = last } else null;
}

fn cellRect(d: *const Data, cell: csv.Cell) u.Rect {
    return .{ .x = colX(d, cell.col), .y = rowTop(cell.row), .w = d.widths[cell.col], .h = rowH() };
}

fn selectionRect(d: *const Data, rg: csv.Range) u.Rect {
    const a = cellRect(d, .{ .row = rg.r0, .col = rg.c0 });
    const b = cellRect(d, .{ .row = rg.r1, .col = rg.c1 });
    return .{ .x = a.x, .y = a.y, .w = b.x + b.w - a.x, .h = b.y + b.h - a.y };
}

// Layout

fn clampWidth(w: f64) f64 {
    return std.math.clamp(@ceil(w), c.z(look.grid.min_column), c.z(look.grid.max_column));
}

fn textW(d: *const Data, col: usize, text: []const u8) f64 {
    return draw.textWidth(text, fontSize(), if (d.numeric[col]) .digits else .regular);
}

/// Columns fit the header and the first rows, between the min and the max width.
fn measure(d: *Data) void {
    const t = &d.table;
    const sample = @min(dataRows(d), look.grid.measured_rows, @max(1, 20_000 / t.cols));
    var buf: [512]u8 = undefined;
    var col: usize = 0;
    while (col < t.cols) : (col += 1) {
        var w = draw.textWidth(csv.oneLine(&buf, t.cell(0, col)), fontSize(), .semibold) + sortRoom();
        var r: usize = 1;
        while (r <= sample) : (r += 1) {
            const s = csv.oneLine(&buf, t.cell(r, col));
            if (s.len > 0) w = @max(w, textW(d, col, s));
        }
        d.widths[col] = clampWidth(w + 2 * pad());
    }
    var nb: [24]u8 = undefined;
    const label = std.fmt.bufPrint(&nb, "{d}", .{dataRows(d)}) catch "0";
    d.gutter = @ceil(draw.textWidth(label, fontSize(), .digits) + 2 * pad());
}

/// Double-clicking a column's rule fits it to everything in it, to 5,000 rows (Kore `fit`).
fn fitColumn(d: *Data, col: usize) void {
    const t = &d.table;
    var buf: [512]u8 = undefined;
    var w = draw.textWidth(csv.oneLine(&buf, t.cell(0, col)), fontSize(), .semibold) + sortRoom();
    var r: usize = 1;
    while (r <= @min(dataRows(d), 5_000)) : (r += 1) {
        const s = csv.oneLine(&buf, t.cell(r, col));
        if (s.len > 0) w = @max(w, draw.textWidth(s, fontSize(), .regular));
    }
    d.widths[col] = clampWidth(w + 2 * pad());
    layout(d);
}

/// The column edges and the document's size, which is never smaller than what shows.
fn layout(d: *Data) void {
    var x: f64 = 0;
    d.lefts[0] = 0;
    for (d.widths, 0..) |w, i| {
        x += w;
        d.lefts[i + 1] = x;
    }
    fit(d);
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn fit(d: *Data) void {
    const clip = d.scroll.getProperty(objc.Object, "contentView").getProperty(u.Rect, "bounds");
    const want = u.Size{ .w = @max(contentWidth(d), clip.w), .h = @max(contentHeight(d), clip.h) };
    const have = d.view.getProperty(u.Rect, "frame");
    if (have.w != want.w or have.h != want.h) d.view.msgSend(void, "setFrameSize:", .{want});
}

fn clipResized(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    fit(d);
}

// Drawing

fn drawCellText(d: *const Data, text: []const u8, x: f64, w: f64, cy: f64, col: usize, color: @import("../theme.zig").Color) void {
    if (text.len == 0) return;
    const inner = x + pad();
    const avail = w - 2 * pad();
    if (avail <= 0) return;
    if (d.numeric[col]) {
        const tw = draw.textWidth(text, fontSize(), .digits);
        if (tw <= avail) return draw.textMid(text, inner + avail - tw, cy, tw + 2, fontSize(), color, .digits);
        return draw.textMid(text, inner, cy, avail, fontSize(), color, .digits);
    }
    draw.textMid(text, inner, cy, avail, fontSize(), color, .regular);
}

fn drawGrid(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const p = c.pal();
    const v = visible(d);
    draw.fillRect(v, p.background, 1);
    const rh = rowH();
    const body = u.Rect{ .x = v.x + d.gutter, .y = v.y + rh, .w = @max(v.w - d.gutter, 0), .h = @max(v.h - rh, 0) };
    draw.saveState();
    u.rectClip(body);
    const rows = rowsIn(d, body.y, v.y + v.h);
    if (rows) |rg| {
        const data_rows = dataRows(d);
        if (d.hover) |hr| if (hr < data_rows) draw.fillRect(.{ .x = body.x, .y = rowTop(hr), .w = body.w, .h = rh }, p.surface, look.alpha.row_hover_window);
        if (d.sel.range()) |sr| draw.fillRect(selectionRect(d, sr), p.accent, look.alpha.grid_selection);
        // The cells: the columns that show, a row at a time.
        const first_col = csv.colAt(d.lefts, @max(v.x - d.gutter, 0)) orelse d.widths.len;
        var buf: [1024]u8 = undefined;
        var r = rg.first;
        while (r <= rg.last and r < data_rows) : (r += 1) {
            const tr = csv.tableRow(d.order, r);
            const cy = rowTop(r) + rh / 2;
            var col = first_col;
            while (col < d.widths.len) : (col += 1) {
                const x = colX(d, col);
                if (x > v.x + v.w) break;
                drawCellText(d, csv.oneLine(&buf, d.table.cell(tr, col)), x, d.widths[col], cy, col, p.text);
            }
        }
        // The rules: a hairline under each row and at the right of each column.
        const right = @min(contentWidth(d), v.x + v.w);
        r = rg.first;
        while (r <= rg.last and r < data_rows) : (r += 1) {
            draw.fillRect(.{ .x = body.x, .y = rowTop(r + 1) - 1, .w = @max(right - body.x, 0), .h = 1 }, p.text, look.alpha.border);
        }
        const bottom = @min(rowTop(data_rows), v.y + v.h);
        var col = first_col;
        while (col < d.widths.len) : (col += 1) {
            const x = colX(d, col) + d.widths[col] - 1;
            if (x > v.x + v.w) break;
            if (x >= body.x) draw.fillRect(.{ .x = x, .y = body.y, .w = 1, .h = @max(bottom - body.y, 0) }, p.text, look.alpha.border);
        }
        if (d.sel.range()) |sr| strokeBox(selectionRect(d, sr), p.accent);
    }
    if (d.table.truncated) drawNote(d, v);
    draw.restoreState();
    drawHeader(d, v, p);
    drawGutter(d, v, p);
}

/// A one-point outline just inside `r` (Kore `Theme.Grid.selectionLine`).
fn strokeBox(r: u.Rect, color: @import("../theme.zig").Color) void {
    draw.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = 1 }, color, 1);
    draw.fillRect(.{ .x = r.x, .y = r.y + r.h - 1, .w = r.w, .h = 1 }, color, 1);
    draw.fillRect(.{ .x = r.x, .y = r.y, .w = 1, .h = r.h }, color, 1);
    draw.fillRect(.{ .x = r.x + r.w - 1, .y = r.y, .w = 1, .h = r.h }, color, 1);
}

/// "Showing the first 100,000 rows" under the last row, kept in view at the left.
fn drawNote(d: *const Data, v: u.Rect) void {
    var cb: [16]u8 = undefined;
    var nb: [64]u8 = undefined;
    const note = std.fmt.bufPrint(&nb, "Showing the first {s} rows", .{count(&cb, csv.max_rows)}) catch return;
    const x = v.x + d.gutter + pad();
    draw.textMid(note, x, rowTop(dataRows(d)) + rowH() / 2, @max(v.w - d.gutter - 2 * pad(), 0), fontSize(), c.pal().tertiary, .regular);
}

fn drawHeader(d: *const Data, v: u.Rect, p: @import("../theme.zig").Palette) void {
    const rh = rowH();
    draw.fillRect(.{ .x = v.x, .y = v.y, .w = v.w, .h = rh }, p.surface, 1);
    draw.saveState();
    u.rectClip(.{ .x = v.x + d.gutter, .y = v.y, .w = @max(v.w - d.gutter, 0), .h = rh });
    var col = csv.colAt(d.lefts, @max(v.x - d.gutter, 0)) orelse d.widths.len;
    var buf: [512]u8 = undefined;
    while (col < d.widths.len) : (col += 1) {
        const x = colX(d, col);
        if (x > v.x + v.w) break;
        const w = d.widths[col];
        const sorted = d.sort_col != null and d.sort_col.? == col;
        const room = if (sorted) sortRoom() else 0;
        const name = csv.oneLine(&buf, d.table.cell(0, col));
        const nat = draw.textWidth(name, fontSize(), .semibold);
        const tw = @min(nat, @max(w - 2 * pad() - room, 0));
        draw.textMid(name, x + pad(), v.y + rh / 2, tw + 2, fontSize(), p.text, .semibold);
        if (sorted) {
            const gx = x + pad() + tw + c.z(look.grid.sort_gap) + c.z(look.grid.sort_glyph) / 2;
            draw.symbolAt(if (d.sort_asc) "chevron.up" else "chevron.down", gx, v.y + rh / 2, c.z(look.grid.sort_glyph), 0.6, p.accent, 1);
        }
        draw.fillRect(.{ .x = x + w - 1, .y = v.y, .w = 1, .h = rh }, p.text, look.alpha.border);
    }
    draw.restoreState();
    draw.fillRect(.{ .x = v.x, .y = v.y + rh - 1, .w = v.w, .h = 1 }, p.text, look.alpha.timeline_line);
}

/// The row numbers and the corner over the header's left end.
fn drawGutter(d: *const Data, v: u.Rect, p: @import("../theme.zig").Palette) void {
    const rh = rowH();
    draw.fillRect(.{ .x = v.x, .y = v.y + rh, .w = d.gutter, .h = @max(v.h - rh, 0), }, p.background, 1);
    draw.saveState();
    u.rectClip(.{ .x = v.x, .y = v.y + rh, .w = d.gutter, .h = @max(v.h - rh, 0) });
    if (rowsIn(d, v.y + rh, v.y + v.h)) |rg| {
        var r = rg.first;
        while (r <= rg.last and r < dataRows(d)) : (r += 1) {
            var nb: [24]u8 = undefined;
            const label = std.fmt.bufPrint(&nb, "{d}", .{csv.tableRow(d.order, r)}) catch continue;
            const tw = draw.textWidth(label, fontSize(), .digits);
            draw.textMid(label, v.x + d.gutter - pad() - tw, rowTop(r) + rh / 2, tw + 2, fontSize(), p.tertiary, .digits);
        }
    }
    draw.restoreState();
    draw.fillRect(.{ .x = v.x + d.gutter - 1, .y = v.y + rh, .w = 1, .h = @max(v.h - rh, 0) }, p.text, look.alpha.border);
    draw.fillRect(.{ .x = v.x, .y = v.y, .w = d.gutter, .h = rh }, p.surface, 1);
    draw.fillRect(.{ .x = v.x + d.gutter - 1, .y = v.y, .w = 1, .h = rh }, p.text, look.alpha.border);
    draw.fillRect(.{ .x = v.x, .y = v.y + rh - 1, .w = d.gutter, .h = 1 }, p.text, look.alpha.timeline_line);
}

pub const count = csv.count;

// Facts

fn publish(d: *Data) void {
    const fv = d.fv orelse return;
    var b: [fv_mod.facts_cap]u8 = undefined;
    fv_mod.setFacts(fv, factsWith(d, &b));
}

fn factsWith(d: *const Data, buf: []u8) []const u8 {
    var o: usize = 0;
    if (d.sel.head) |h| {
        var nb: [24]u8 = undefined;
        const row = count(&nb, csv.tableRow(d.order, h.row));
        const s = std.fmt.bufPrint(buf, "Row {s}, Col {d} \u{00B7} ", .{ row, h.col + 1 }) catch "";
        o = s.len;
    }
    const rest = facts(d, buf[o..]);
    return buf[0 .. o + rest.len];
}

/// "1,204 rows · 12 columns · Comma" (Kore `reportFacts`).
pub fn facts(d: *const Data, buf: []u8) []const u8 {
    var rb: [24]u8 = undefined;
    var cb: [24]u8 = undefined;
    const rows = dataRows(d);
    return std.fmt.bufPrint(buf, "{s} {s} \u{00B7} {s} {s} \u{00B7} {s}", .{
        count(&rb, rows),                           if (rows == 1) "row" else "rows",
        count(&cb, d.table.cols),                   if (d.table.cols == 1) "column" else "columns",
        d.delim.name(),
    }) catch "";
}

// Mouse and keys

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn rowAt(d: *const Data, y: f64) ?usize {
    if (y < rowH()) return null;
    const r: usize = @intFromFloat(@floor((y - rowH()) / rowH()));
    return if (r < dataRows(d)) r else null;
}

fn invalidate(d: *Data) void {
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn setHover(d: *Data, row: ?usize) void {
    if (d.hover == row) return;
    d.hover = row;
    invalidate(d);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const pt = pointOf(self, ev);
    const v = visible(d);
    if (pt.y < v.y + rowH()) {
        const edge = csv.edgeAt(d.lefts, pt.x - d.gutter, c.z(look.grid.edge_hit));
        const cur = u.cls("NSCursor").msgSend(objc.Object, if (edge != null and pt.x >= v.x + d.gutter) "resizeLeftRightCursor" else "arrowCursor", .{});
        cur.msgSend(void, "set", .{});
        setHover(d, null);
        return;
    }
    u.cls("NSCursor").msgSend(objc.Object, "arrowCursor", .{}).msgSend(void, "set", .{});
    setHover(d, rowAt(d, pt.y));
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    setHover(d, null);
}

fn focus(d: *Data, self: u.Id) void {
    if (d.fv) |fv| if (fv_mod.winOf(fv)) |w| @import("../window.zig").fileFocused(w, fv.pane);
    const w = u.obj(self).getProperty(u.Id, "window");
    if (w != null) _ = u.obj(w).msgSend(bool, "makeFirstResponder:", .{self});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    focus(d, self);
    const pt = pointOf(self, ev);
    const v = visible(d);
    if (pt.y < v.y + rowH()) return headerDown(d, ev, pt, v);
    if (pt.x < v.x + d.gutter) return;
    const col = csv.colAt(d.lefts, pt.x - d.gutter) orelse return;
    const row = rowAt(d, pt.y) orelse return;
    const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
    select(d, .{ .row = row, .col = col }, shift);
}

fn mouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const pt = pointOf(self, ev);
    if (d.resizing) |rs| {
        d.widths[rs.col] = @max(c.z(look.grid.min_column), rs.width + pt.x - rs.start_x);
        return layout(d);
    }
    if (d.sel.anchor == null or dataRows(d) == 0) return;
    _ = u.obj(self).msgSend(bool, "autoscroll:", .{ev});
    const col = csv.colAt(d.lefts, @max(pt.x - d.gutter, 0)) orelse d.widths.len - 1;
    const rf = @floor((pt.y - rowH()) / rowH());
    const row: usize = @intFromFloat(std.math.clamp(rf, 0, @as(f64, @floatFromInt(dataRows(d) - 1))));
    select(d, .{ .row = row, .col = col }, true);
}

fn mouseUp(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    d.resizing = null;
}

/// A header click: sort by a column, or drag its rule (a double click fits it).
fn headerDown(d: *Data, ev: u.Id, pt: u.Point, v: u.Rect) void {
    if (pt.x < v.x + d.gutter) return;
    if (csv.edgeAt(d.lefts, pt.x - d.gutter, c.z(look.grid.edge_hit))) |edge| {
        if (u.obj(ev).getProperty(i64, "clickCount") == 2) {
            fitColumn(d, edge);
        } else d.resizing = .{ .col = edge, .start_x = pt.x, .width = d.widths[edge] };
    } else if (csv.colAt(d.lefts, pt.x - d.gutter)) |col| cycleSort(d, col);
}

/// Ascending, then descending, then the file's order.
fn cycleSort(d: *Data, col: usize) void {
    if (d.sort_col != null and d.sort_col.? == col) {
        if (d.sort_asc) return startSort(d, col, false);
        return clearSort(d);
    }
    startSort(d, col, true);
}

fn startSort(d: *Data, col: usize, asc: bool) void {
    const ord = csv.order(gpa, &d.table, 1, col, asc) catch return;
    if (d.order) |o| gpa.free(o);
    d.order = ord;
    d.sort_col = col;
    d.sort_asc = asc;
    invalidate(d);
    publish(d);
}

fn clearSort(d: *Data) void {
    if (d.order) |o| gpa.free(o);
    d.order = null;
    d.sort_col = null;
    invalidate(d);
    publish(d);
}

fn select(d: *Data, cell: csv.Cell, extend: bool) void {
    d.sel.select(cell, extend);
    reveal(d, cellRect(d, cell));
    invalidate(d);
    publish(d);
}

/// Scrolls just enough to show `r`, less what the header and the gutter cover.
fn reveal(d: *Data, r: u.Rect) void {
    const v = visible(d);
    var x = v.x;
    var y = v.y;
    if (r.x - d.gutter < x) x = r.x - d.gutter;
    if (r.x + r.w > x + v.w) x = r.x + r.w - v.w;
    if (r.y - rowH() < y) y = r.y - rowH();
    if (r.y + r.h > y + v.h) y = r.y + r.h - v.h;
    if (x == v.x and y == v.y) return;
    const df = d.view.getProperty(u.Rect, "frame");
    const clip = d.scroll.getProperty(objc.Object, "contentView");
    clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = std.math.clamp(x, 0, @max(df.w - v.w, 0)), .y = std.math.clamp(y, 0, @max(df.h - v.h, 0)) }});
    d.scroll.msgSend(void, "reflectScrolledClipView:", .{clip.value});
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const rows = dataRows(d);
    const v = visible(d);
    const page: i64 = @max(@as(i64, @intFromFloat(v.h / rowH())) - 2, 1);
    const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
    const cur = d.sel.head orelse csv.Cell{ .row = 0, .col = 0 };
    const last_row: i64 = @as(i64, @intCast(rows)) - 1;
    var dr: i64 = 0;
    var dc: i64 = 0;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        126 => dr = -1,
        125 => dr = 1,
        123 => dc = -1,
        124 => dc = 1,
        116 => dr = -page,
        121 => dr = page,
        115 => dr = -@as(i64, @intCast(cur.row)),
        119 => dr = last_row - @as(i64, @intCast(cur.row)),
        53 => {
            d.sel = .{};
            invalidate(d);
            return publish(d);
        },
        else => return,
    }
    if (rows == 0) return;
    select(d, csv.step(cur, dr, dc, rows, d.table.cols), shift);
}

fn selectAll(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    d.sel.all(dataRows(d), d.table.cols);
    invalidate(d);
    publish(d);
}

fn copyAction(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const rg = d.sel.range() orelse return;
    const text = csv.tsv(gpa, &d.table, d.order, rg) catch return;
    defer gpa.free(text);
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    pb.msgSend(void, "clearContents", .{});
    _ = pb.msgSend(bool, "setString:forType:", .{ u.strn(text).value, u.str("public.utf8-plain-text").value });
}

var tip_buf: [1024]u8 = undefined;

/// The full text of a cut-off cell (Kore sets it as the grid's tool tip).
fn tipAt(view: u.Id, pt: u.Point) ?[]const u8 {
    const d = dataOf(view) orelse return null;
    const v = visible(d);
    if (pt.y < v.y + rowH() or pt.x < v.x + d.gutter) return null;
    const col = csv.colAt(d.lefts, pt.x - d.gutter) orelse return null;
    const row = rowAt(d, pt.y) orelse return null;
    const text = d.table.cell(csv.tableRow(d.order, row), col);
    var one: [1024]u8 = undefined;
    const s = csv.oneLine(&one, text);
    if (draw.textWidth(s, fontSize(), .regular) + 2 * pad() <= d.widths[col]) return null;
    @memcpy(tip_buf[0..s.len], s);
    return tip_buf[0..s.len];
}

// Building

/// Called once the file view exists: where the facts go.
pub fn attach(ctx: ?*anyopaque, fv: *fv_mod.FileView) void {
    const d: *Data = @ptrCast(@alignCast(ctx orelse return));
    d.fv = fv;
}

/// The view, with its data (freed by `free`), or null when the text is not a table.
pub fn build(text: []const u8, name: []const u8) ?struct { view: objc.Object, ctx: *Data } {
    const ext = std.fs.path.extension(name);
    const delim = csv.detect(text[0..@min(text.len, 64 * 1024)], if (ext.len > 1) ext[1..] else "");
    var table = csv.parse(gpa, text, delim) catch return null;
    if (table.rows == 0) {
        table.deinit();
        return null;
    }
    const cols = table.cols;
    const numeric = gpa.alloc(bool, cols) catch return null;
    const widths = gpa.alloc(f64, cols) catch return null;
    const lefts = gpa.alloc(f64, cols + 1) catch return null;
    for (numeric, 0..) |*n, i| n.* = csv.isNumericColumn(&table, 1, i);
    const d = gpa.create(Data) catch return null;
    d.* = .{ .table = table, .delim = delim, .numeric = numeric, .widths = widths, .lefts = lefts };
    measure(d);
    if (view_class == null) {
        view_class = u.defineClass("NSView", "MTGridView", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", drawGrid },
            .{ "mouseDown:", mouseDown },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "keyDown:", keyDown },
            .{ "selectAll:", selectAll },
            .{ "copy:", copyAction },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        observer_class = u.defineClass("NSObject", "MTGridObserver", "mt_ptr", .{.{ "clipResized:", clipResized }}, null);
    }
    var x: f64 = 0;
    for (widths, 0..) |w, i| {
        lefts[i] = x;
        x += w;
    }
    lefts[cols] = x;
    const doc = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = contentWidth(d), .h = contentHeight(d) }});
    doc.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x20 | 0x200), doc.value, @as(?*anyopaque, null) });
    doc.msgSend(void, "addTrackingArea:", .{area.value});
    overlay.registerTooltip(doc, tipAt);
    const scroll = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    scroll.msgSend(void, "setDrawsBackground:", .{false});
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setHasHorizontalScroller:", .{true});
    scroll.msgSend(void, "setAutohidesScrollers:", .{true});
    scroll.msgSend(void, "setScrollerStyle:", .{@as(i64, 1)});
    scroll.msgSend(void, "setDocumentView:", .{doc.value});
    const clip = scroll.getProperty(objc.Object, "contentView");
    // The header and the gutter are drawn over the cells: nothing may be copied on a scroll.
    clip.msgSend(void, "setCopiesOnScroll:", .{false});
    clip.msgSend(void, "setPostsFrameChangedNotifications:", .{true});
    const obs = observer_class.?.msgSend(objc.Object, "new", .{});
    obs.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{})
        .msgSend(void, "addObserver:selector:name:object:", .{ obs.value, objc.sel("clipResized:").value, u.str("NSViewFrameDidChangeNotification").value, clip.value });
    d.view = doc;
    d.scroll = scroll;
    d.observer = obs;
    return .{ .view = scroll, .ctx = d };
}

pub fn free(ctx: ?*anyopaque) void {
    const d: *Data = @ptrCast(@alignCast(ctx orelse return));
    d.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{}).msgSend(void, "removeObserver:", .{d.observer.value});
    d.observer.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    if (d.order) |o| gpa.free(o);
    gpa.free(d.numeric);
    gpa.free(d.widths);
    gpa.free(d.lefts);
    d.table.deinit();
    gpa.destroy(d);
}
