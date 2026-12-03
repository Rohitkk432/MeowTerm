//! JSON and JSON Lines as a tree drawn by hand (Kore `JSONRenderer`, look section 2): the explorer tree's rows, the
//! editor's colours in the Code font, the roots and the level under them open, a chevron on each container, indent
//! guides (the selected row's parent's brighter), a line number for each JSON Lines root, the selected node's path in
//! the status row, Copy Value and Copy Path, and ⌘F to filter by key or value (the matches and the containers above
//! them stay, lit). A double click or the chevron opens a node, with ⌥ everything under it. Only the visible rows are
//! drawn. A document that does not parse stays in the editor with the caret on the bad line.
//! shortcut: a string shows as the parser decoded it (Kore shows its escapes as written), and the tree keeps the
//! whole parsed document in memory (Kore indexes bytes); the render limit (5 MB) keeps that small.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const theme = @import("../theme.zig");
const jsonindex = @import("../../model/jsonindex.zig");
const csv = @import("../../model/csv.zig");
const overlay = @import("../overlay.zig");
const fv_mod = @import("../fileview.zig");
const window = @import("../window.zig");
const c = @import("common.zig");

const gpa = std.heap.c_allocator;
const X = look.explorer;

pub const Data = struct {
    tree: jsonindex.Tree,
    lines: bool,
    rows: std.ArrayList(jsonindex.Row) = .empty,
    expanded: []bool,
    /// A filter is on: only `keep` nodes show, all open; `hit` marks the matches.
    keep: []bool,
    hit: []bool,
    filtered: bool = false,
    matches: usize = 0,
    selected: ?u32 = null,
    hover: ?usize = null,
    /// Width of the JSON Lines numbers; 0 for JSON.
    gutter: f64 = 0,
    /// The tree view, its scroll view, the host that holds it and the filter bar, and the file view that shows the facts.
    view: objc.Object = undefined,
    scroll: objc.Object = undefined,
    host: objc.Object = undefined,
    bar: ?objc.Object = null,
    field: ?objc.Object = null,
    fv: ?*fv_mod.FileView = null,
};

var view_class: ?objc.Class = null;
var host_class: ?objc.Class = null;
var bar_class: ?objc.Class = null;
var field_delegate: ?objc.Object = null;
var text_class: ?objc.Class = null;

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

// Geometry (Kore `Size.Tree`, `Size.JSONTree`)

fn rowH() f64 {
    return @round(c.z(look.grid.json_row));
}

fn fontSize() f64 {
    return c.z(look.editor.font_size);
}

fn box() f64 {
    return c.z(X.chevron_box);
}

fn indentX(d: *const Data, depth: u32) f64 {
    return d.gutter + c.z(X.leading) + @as(f64, @floatFromInt(depth)) * c.z(X.indent);
}

fn selectedRow(d: *const Data) ?usize {
    const sel = d.selected orelse return null;
    for (d.rows.items, 0..) |r, i| if (r.node == sel) return i;
    return null;
}

fn rowAt(d: *const Data, y: f64) ?usize {
    if (y < 0) return null;
    const r: usize = @intFromFloat(@floor(y / rowH()));
    return if (r < d.rows.items.len) r else null;
}

fn visible(d: *const Data) u.Rect {
    return d.view.getProperty(u.Rect, "visibleRect");
}

fn isFocused(d: *const Data) bool {
    const win = d.view.getProperty(u.Id, "window");
    if (win == null) return false;
    return u.obj(win).getProperty(u.Id, "firstResponder") == d.view.value;
}

// Rows

/// The rows again after something opened, closed or filtered; the document is as high as they are.
fn rebuild(d: *Data) void {
    const keep: ?[]const bool = if (d.filtered) d.keep else null;
    jsonindex.buildRows(gpa, &d.tree, d.expanded, keep, &d.rows) catch {};
    if (d.hover) |h| if (h >= d.rows.items.len) {
        d.hover = null;
    };
    const clip = d.scroll.getProperty(objc.Object, "contentView").getProperty(u.Rect, "bounds");
    const h = @max(rowH() * @as(f64, @floatFromInt(d.rows.items.len)), clip.h);
    d.view.msgSend(void, "setFrameSize:", .{u.Size{ .w = clip.w, .h = h }});
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
    reportFacts(d);
}

fn measureGutter(d: *Data) void {
    d.gutter = 0;
    if (d.tree.root_lines.len == 0) return;
    var nb: [16]u8 = undefined;
    const label = std.fmt.bufPrint(&nb, "{d}", .{d.tree.root_lines[d.tree.root_lines.len - 1]}) catch return;
    d.gutter = @ceil(draw.textWidth(label, fontSize(), .code) + 2 * c.z(X.trailing));
}

// Drawing

const Seg = struct { text: []const u8, color: theme.Color };

/// `"users": [] 3 items`, `0: {} 5 keys`, `"name": "Ada"`, `true` (Kore `label`), as runs with their colours.
fn labelSegs(d: *const Data, row: jsonindex.Row, p: theme.Palette, out: *[5]Seg, buf: []u8, vbuf: []u8) usize {
    const t = &d.tree;
    const n = t.nodes[row.node];
    var k: usize = 0;
    var o: usize = 0;
    const in_object = n.parent != jsonindex.no_parent and t.nodes[n.parent].kind == .object;
    if (in_object) {
        const key = csv.oneLine(vbuf[0..@min(vbuf.len, 300)], n.label);
        const q = std.fmt.bufPrint(buf[o..], "\"{s}\"", .{key}) catch "";
        out[k] = .{ .text = q, .color = p.text };
        o += q.len;
        k += 1;
        out[k] = .{ .text = ": ", .color = p.secondary };
        k += 1;
    } else if (row.ordinal >= 0) {
        const q = std.fmt.bufPrint(buf[o..], "{d}", .{row.ordinal}) catch "";
        out[k] = .{ .text = q, .color = p.text };
        o += q.len;
        k += 1;
        out[k] = .{ .text = ": ", .color = p.secondary };
        k += 1;
    }
    switch (n.kind) {
        .object, .array => {
            out[k] = .{ .text = if (n.kind == .object) "{}" else "[]", .color = p.secondary };
            k += 1;
            var cb: [24]u8 = undefined;
            const cnt = csv.count(&cb, n.count);
            const word: []const u8 = if (n.kind == .object) (if (n.count == 1) "key" else "keys") else (if (n.count == 1) "item" else "items");
            const q = std.fmt.bufPrint(buf[o..], " {s} {s}", .{ cnt, word }) catch "";
            out[k] = .{ .text = q, .color = p.tertiary };
            k += 1;
        },
        .string => {
            const v = csv.oneLine(vbuf[0..@min(vbuf.len, 600)], n.text);
            out[k] = .{ .text = std.fmt.bufPrint(buf[o..], "\"{s}\"", .{v}) catch "", .color = p.string };
            k += 1;
        },
        .number => {
            out[k] = .{ .text = n.text, .color = p.string };
            k += 1;
        },
        .boolean, .null_ => {
            out[k] = .{ .text = n.text, .color = p.keyword };
            k += 1;
        },
    }
    return k;
}

fn drawTree(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const p = c.pal();
    const v = visible(d);
    draw.fillRect(v, p.background, 1);
    const rows = d.rows.items;
    if (rows.len == 0) return;
    const rh = rowH();
    const first: usize = @intFromFloat(@max(@floor(v.y / rh), 0));
    const last = @min(@as(usize, @intFromFloat(@max(@floor((v.y + v.h) / rh), 0))), rows.len - 1);
    if (first > last) return;
    const sel = selectedRow(d);
    const focused = isFocused(d);
    const bw = d.view.getProperty(u.Rect, "bounds").w;
    const inset = c.z(X.row_inset);
    const active_parent: ?u32 = if (d.selected) |s| d.tree.nodes[s].parent else null;
    var r = first;
    while (r <= last) : (r += 1) {
        const row = rows[r];
        const node = d.tree.nodes[row.node];
        const y = @as(f64, @floatFromInt(r)) * rh;
        const cy = y + rh / 2;
        const fill = u.Rect{ .x = d.gutter + inset, .y = y, .w = @max(bw - d.gutter - 2 * inset, 0), .h = rh };
        if (sel != null and sel.? == r) {
            if (focused) draw.fillRound(fill, c.z(look.radius.chip), p.accent, look.alpha.selected_focused) else draw.fillRound(fill, c.z(look.radius.chip), p.surface, 1);
        } else if (d.hover != null and d.hover.? == r) {
            draw.fillRound(fill, c.z(look.radius.chip), p.surface, look.alpha.row_hover_window);
        }
        // Indent guides at each ancestor's chevron; the selected row's parent's is brighter.
        if (row.depth > 0) {
            var ancestor = node.parent;
            var depth: u32 = row.depth;
            while (depth > 0) {
                depth -= 1;
                const gx = indentX(d, depth) + box() / 2;
                const bright = active_parent != null and ancestor == active_parent.?;
                draw.fillRect(.{ .x = gx, .y = y, .w = 1, .h = rh }, p.text, if (bright) look.alpha.timeline_line else look.alpha.border);
                if (ancestor != jsonindex.no_parent) ancestor = d.tree.nodes[ancestor].parent;
            }
        }
        const x = indentX(d, row.depth);
        if (node.count > 0) {
            const open = d.filtered or d.expanded[row.node];
            draw.symbolAt(if (open) "chevron.down" else "chevron.right", x + box() / 2, cy, c.z(9), look.weight.semibold, p.secondary, 1);
        }
        var segs: [5]Seg = undefined;
        var buf: [900]u8 = undefined;
        var vbuf: [700]u8 = undefined;
        const n = labelSegs(d, row, p, &segs, &buf, &vbuf);
        const text_x = x + box();
        const room = @max(bw - text_x - c.z(X.trailing), 0);
        if (d.hit[row.node]) {
            var total: f64 = 0;
            for (segs[0..n]) |sg| total += draw.textWidth(sg.text, fontSize(), .code);
            const w = @min(total, room);
            draw.fillRound(.{ .x = text_x - c.z(look.space.xxs), .y = y + c.z(look.space.xxs), .w = w + c.z(look.space.xs), .h = rh - c.z(look.space.xs) }, c.z(4), p.accent, look.editor.find_match);
        }
        var tx = text_x;
        for (segs[0..n]) |sg| {
            const left = text_x + room - tx;
            if (left <= 0) break;
            const w = draw.textWidth(sg.text, fontSize(), .code);
            draw.textMid(sg.text, tx, cy, @min(w + 2, left), fontSize(), sg.color, .code);
            tx += w;
        }
        if (d.tree.root_lines.len > 0 and row.depth == 0) {
            for (d.tree.roots, 0..) |root, i| if (root == row.node) {
                var nb: [16]u8 = undefined;
                const label = std.fmt.bufPrint(&nb, "{d}", .{d.tree.root_lines[i]}) catch "";
                const lw = draw.textWidth(label, fontSize(), .code);
                draw.textMid(label, d.gutter - c.z(X.trailing) - lw, cy, lw + 2, fontSize(), p.tertiary, .code);
                break;
            };
        }
    }
}

// Facts

/// The path, the matches and the size, as the status row shows them (Kore `reportFacts`).
fn reportFacts(d: *Data) void {
    const fv = d.fv orelse return;
    var buf: [fv_mod.facts_cap]u8 = undefined;
    fv_mod.setFacts(fv, factsFor(d, &buf));
}

fn factsFor(d: *const Data, buf: []u8) []const u8 {
    var n: usize = 0;
    if (d.selected) |sel| {
        if (jsonindex.lineOf(&d.tree, sel)) |line| n += (std.fmt.bufPrint(buf[n..], "Line {d} \u{00B7} ", .{line}) catch @as([]u8, buf[0..0])).len;
        if (jsonindex.path(gpa, &d.tree, sel)) |path| {
            defer gpa.free(path);
            n += (std.fmt.bufPrint(buf[n..], "{s} \u{00B7} ", .{path}) catch @as([]u8, buf[0..0])).len;
        } else |_| {}
    }
    var cb: [24]u8 = undefined;
    if (d.filtered) n += (std.fmt.bufPrint(buf[n..], "{s} {s} \u{00B7} ", .{ csv.count(&cb, d.matches), if (d.matches == 1) "match" else "matches" }) catch @as([]u8, buf[0..0])).len;
    if (d.lines) {
        const k = d.tree.roots.len;
        n += (std.fmt.bufPrint(buf[n..], "{s} {s} \u{00B7} JSON Lines", .{ csv.count(&cb, k), if (k == 1) "line" else "lines" }) catch @as([]u8, buf[0..0])).len;
    } else {
        const k = d.tree.nodes.len;
        n += (std.fmt.bufPrint(buf[n..], "{s} {s} \u{00B7} JSON", .{ csv.count(&cb, k), if (k == 1) "value" else "values" }) catch @as([]u8, buf[0..0])).len;
    }
    return buf[0..n];
}

/// The status row's first facts, before a file view exists.
pub fn facts(d: *const Data, buf: []u8) []const u8 {
    return factsFor(d, buf);
}

// Selection, opening and keys

fn select(d: *Data, row: usize) void {
    d.selected = d.rows.items[row].node;
    reveal(d, row);
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
    reportFacts(d);
}

fn reveal(d: *Data, row: usize) void {
    const v = visible(d);
    const top = @as(f64, @floatFromInt(row)) * rowH();
    var y = v.y;
    if (top < y) y = top;
    if (top + rowH() > y + v.h) y = top + rowH() - v.h;
    if (y == v.y) return;
    const df = d.view.getProperty(u.Rect, "frame");
    const clip = d.scroll.getProperty(objc.Object, "contentView");
    clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = v.x, .y = std.math.clamp(y, 0, @max(df.h - v.h, 0)) }});
    d.scroll.msgSend(void, "reflectScrolledClipView:", .{clip.value});
}

/// Sets `expanded` on `node` and the containers under it, up to `cap` nodes (children are not numbered after their
/// parent in document order, so the subtree is walked, not sliced).
fn setSubtree(d: *Data, node: u32, value: bool, cap: usize) void {
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(gpa);
    stack.append(gpa, node) catch return;
    var seen: usize = 0;
    while (stack.pop()) |n| {
        seen += 1;
        if (seen > cap) return;
        if (d.tree.nodes[n].count == 0) continue;
        d.expanded[n] = value;
        for (d.tree.children(n)) |k| stack.append(gpa, k) catch return;
    }
}

/// Opens or closes a row's node; with `all` the whole subtree (⌥, up to 50,000 nodes). A filter keeps everything open.
fn toggle(d: *Data, row: usize, all: bool) void {
    if (d.filtered) return;
    const node = d.rows.items[row].node;
    if (d.tree.nodes[node].count == 0) return;
    const open = !d.expanded[node];
    if (all) setSubtree(d, node, open, if (open) 50_000 else std.math.maxInt(usize)) else d.expanded[node] = open;
    rebuild(d);
}

fn setHover(d: *Data, row: ?usize) void {
    if (d.hover == row) return;
    d.hover = row;
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    setHover(d, rowAt(d, pointOf(self, ev).y));
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    setHover(d, null);
}

fn focusView(d: *Data) void {
    if (d.fv) |fv| if (fv_mod.winOf(fv)) |w| window.fileFocused(w, fv.pane);
    const w = d.view.getProperty(u.Id, "window");
    if (w != null) _ = u.obj(w).msgSend(bool, "makeFirstResponder:", .{d.view.value});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    focusView(d);
    const pt = pointOf(self, ev);
    const row = rowAt(d, pt.y) orelse return;
    const x = indentX(d, d.rows.items[row].depth);
    const on_chevron = pt.x >= x and pt.x < x + box();
    select(d, row);
    const flags = u.obj(ev).getProperty(u64, "modifierFlags");
    if (on_chevron or u.obj(ev).getProperty(i64, "clickCount") == 2) toggle(d, row, flags & (1 << 19) != 0);
}

/// Gaining or losing the keyboard changes the selected row's fill.
fn responderChanged(self: u.Id, _: u.Sel) callconv(.c) bool {
    const d = dataOf(self) orelse return true;
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const rows = d.rows.items;
    if (rows.len == 0) return;
    const cur: i64 = if (selectedRow(d)) |r| @intCast(r) else -1;
    const last: i64 = @as(i64, @intCast(rows.len)) - 1;
    const v = visible(d);
    const page: i64 = @max(@as(i64, @intFromFloat(v.h / rowH())) - 2, 1);
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        126 => select(d, @intCast(@max(cur - 1, 0))),
        125 => select(d, @intCast(@min(cur + 1, last))),
        116 => select(d, @intCast(@max(cur - page, 0))),
        121 => select(d, @intCast(@min(cur + page, last))),
        115 => select(d, 0),
        119 => select(d, @intCast(last)),
        124 => {
            // Right: open, or step into the first child.
            if (cur < 0) return select(d, 0);
            const row: usize = @intCast(cur);
            const node = rows[row].node;
            if (d.tree.nodes[node].count > 0 and !d.expanded[node] and !d.filtered) {
                toggle(d, row, false);
            } else if (row + 1 < rows.len and rows[row + 1].depth > rows[row].depth) select(d, row + 1);
        },
        123 => {
            // Left: close, or step out to the parent.
            if (cur < 0) return;
            const row: usize = @intCast(cur);
            const node = rows[row].node;
            if (d.tree.nodes[node].count > 0 and d.expanded[node] and !d.filtered) {
                toggle(d, row, false);
            } else {
                var i = row;
                while (i > 0) {
                    i -= 1;
                    if (rows[i].depth < rows[row].depth) return select(d, i);
                }
            }
        },
        36, 76, 49 => if (cur >= 0) toggle(d, @intCast(cur), false),
        else => {},
    }
}

var tip_buf: [2100]u8 = undefined;

/// The full value of a cut-off row (Kore sets it as the tree's tool tip).
fn tipAt(view: u.Id, pt: u.Point) ?[]const u8 {
    const d = dataOf(view) orelse return null;
    const row = rowAt(d, pt.y) orelse return null;
    const n = d.tree.nodes[d.rows.items[row].node];
    if (n.count > 0 or n.text.len <= 60) return null;
    return csv.oneLine(tip_buf[0..2000], n.text);
}

/// Filter changed: the rows are asked for again, a filter opens every level.
fn applyFilter(d: *Data, query: []const u8) void {
    d.matches = jsonindex.filter(&d.tree, query, d.keep, d.hit);
    d.filtered = query.len > 0;
    rebuild(d);
}

// Copy

fn copyText(text: []const u8) void {
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    pb.msgSend(void, "clearContents", .{});
    _ = pb.msgSend(bool, "setString:forType:", .{ u.strn(text).value, u.str("public.utf8-plain-text").value });
}

fn copyValue(d: *Data, node: usize) void {
    const text = d.tree.copyText(gpa, node) catch return;
    defer gpa.free(text);
    copyText(text);
}

fn copyPath(d: *Data, node: usize) void {
    const p = jsonindex.path(gpa, &d.tree, node) catch return;
    defer gpa.free(p);
    copyText(p);
}

fn copyAction(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    if (d.selected) |n| copyValue(d, n);
}

const T_VALUE: i64 = 1;
const T_PATH: i64 = 2;

fn menuPicked(ctx: ?*anyopaque, tag: i64) void {
    const d: *Data = @ptrCast(@alignCast(ctx.?));
    const n = d.selected orelse return;
    if (tag == T_VALUE) copyValue(d, n) else if (tag == T_PATH) copyPath(d, n);
}

/// A right click selects the row and offers Copy Value and Copy Path in MeowTerm's own menu (Kore `rightMouseDown`).
fn rightDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const fv = d.fv orelse return;
    const w = fv_mod.winOf(fv) orelse return;
    const pt = pointOf(self, ev);
    const row = rowAt(d, pt.y) orelse return;
    select(d, row);
    const items = [_]overlay.Item{
        .{ .title = "Copy Value", .tag = T_VALUE },
        .{ .title = "Copy Path", .tag = T_PATH },
    };
    overlay.showMenu(w.ns, d.view, pt, &items, d, menuPicked);
}

// The filter bar

const bar_w: f64 = 360;
const bar_h: f64 = 34;

fn barDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = c.pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRound(b, c.z(look.radius.panel), p.surface, 1);
    draw.strokeRound(b, c.z(look.radius.panel), p.text, look.alpha.border, look.stroke.hairline);
    draw.symbolAt("line.3.horizontal.decrease", c.z(look.space.lg) + c.z(7), b.h / 2, c.z(look.font.label), look.weight.regular, p.secondary, 1);
    draw.symbolAt("xmark", b.w - c.z(look.space.xs) - c.z(11), b.h / 2, c.z(look.font.glyph_close), look.weight.bold, p.secondary, 1);
}

fn barDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dataOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const pt = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    if (pt.x > b.w - c.z(28)) closeFilter(d);
}

fn fieldChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const f = u.obj(note).getProperty(objc.Object, "object");
    const d = dataOf(f.value) orelse return;
    applyFilter(d, u.utf8(f.getProperty(objc.Object, "stringValue")));
}

/// Esc closes the filter.
fn fieldCommand(_: u.Id, _: u.Sel, ctl: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const d = dataOf(ctl) orelse return false;
    if (std.mem.eql(u8, std.mem.span(objc.c.sel_getName(sel)), "cancelOperation:")) {
        closeFilter(d);
        return true;
    }
    return false;
}

/// ⌘F: the filter bar opens at the tree's top right with the keyboard in it.
pub fn openFilter(ctx: ?*anyopaque) void {
    const d: *Data = @ptrCast(@alignCast(ctx orelse return));
    if (d.bar != null) {
        if (d.field) |f| _ = u.obj(d.host.getProperty(u.Id, "window")).msgSend(bool, "makeFirstResponder:", .{f.value});
        return;
    }
    if (bar_class == null) {
        bar_class = u.defineClass("NSView", "MTJsonBar", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", barDraw },
            .{ "mouseDown:", barDown },
        }, null);
        text_class = u.defineClass("NSTextField", "MTJsonText", "mt_ptr", .{}, null);
        field_delegate = u.defineClass("NSObject", "MTJsonField", null, .{
            .{ "controlTextDidChange:", fieldChanged },
            .{ "control:textView:doCommandBySelector:", fieldCommand },
        }, null).msgSend(objc.Object, "new", .{});
    }
    const hb = d.host.getProperty(u.Rect, "bounds");
    const w = c.z(bar_w);
    const bar = bar_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = hb.w - c.z(12) - w, .y = c.z(look.space.md), .w = w, .h = c.z(bar_h) }});
    // Pinned to the top right as the pane resizes.
    bar.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 32)});
    bar.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    const f = text_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = c.z(look.space.lg) + c.z(20), .y = (c.z(bar_h) - c.z(18)) / 2, .w = w - c.z(look.space.lg) - c.z(20) - c.z(30), .h = c.z(18) }});
    f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    f.msgSend(void, "setPlaceholderString:", .{u.str("Filter keys and values").value});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setFont:", .{c.sysFont(c.z(look.font.body), false, false).value});
    f.msgSend(void, "setTextColor:", .{draw.col(c.pal().text, 1).value});
    f.msgSend(void, "setDelegate:", .{field_delegate.?.value});
    bar.msgSend(void, "addSubview:", .{f.value});
    d.host.msgSend(void, "addSubview:", .{bar.value});
    d.bar = bar;
    d.field = f;
    const win = d.host.getProperty(u.Id, "window");
    if (win != null) _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{f.value});
}

fn closeFilter(d: *Data) void {
    const bar = d.bar orelse return;
    if (d.field) |f| {
        f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    }
    bar.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    bar.msgSend(void, "removeFromSuperview", .{});
    d.bar = null;
    d.field = null;
    applyFilter(d, "");
    const win = d.host.getProperty(u.Id, "window");
    if (win != null) _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{d.view.value});
}

/// The file view that shows the facts (set by the caller after `build`).
pub fn attach(ctx: ?*anyopaque, fv: *fv_mod.FileView) void {
    const d: *Data = @ptrCast(@alignCast(ctx orelse return));
    d.fv = fv;
}

/// The host view with its data (freed by `free`), or null when the text does not parse. `lines`: JSON Lines.
pub fn build(text: []const u8, lines: bool) ?struct { view: objc.Object, ctx: *Data } {
    var bad: usize = 0;
    const tree = (if (lines) jsonindex.parseLines(gpa, text, &bad) else jsonindex.parse(gpa, text)) catch return null;
    const n = tree.nodes.len;
    const expanded = gpa.alloc(bool, n) catch return null;
    const keep = gpa.alloc(bool, n) catch return null;
    const hit = gpa.alloc(bool, n) catch return null;
    @memset(keep, false);
    @memset(hit, false);
    jsonindex.defaultExpanded(&tree, expanded);
    const d = gpa.create(Data) catch return null;
    d.* = .{ .tree = tree, .lines = lines, .expanded = expanded, .keep = keep, .hit = hit };
    if (view_class == null) {
        view_class = u.defineClass("NSView", "MTJsonView", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", drawTree },
            .{ "mouseDown:", mouseDown },
            .{ "rightMouseDown:", rightDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "keyDown:", keyDown },
            .{ "copy:", copyAction },
            .{ "becomeFirstResponder", responderChanged },
            .{ "resignFirstResponder", responderChanged },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        host_class = u.defineClass("NSView", "MTJsonHost", null, .{.{ "isFlipped", yes }}, null);
    }
    measureGutter(d);
    const doc = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    doc.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    // The tree follows the scroll view's width; it never scrolls sideways.
    doc.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2)});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x20 | 0x200), doc.value, @as(?*anyopaque, null) });
    doc.msgSend(void, "addTrackingArea:", .{area.value});
    overlay.registerTooltip(doc, tipAt);
    const scroll = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setHasHorizontalScroller:", .{false});
    scroll.msgSend(void, "setAutohidesScrollers:", .{true});
    scroll.msgSend(void, "setScrollerStyle:", .{@as(i64, 1)});
    scroll.msgSend(void, "setDrawsBackground:", .{true});
    scroll.msgSend(void, "setBackgroundColor:", .{draw.col(c.pal().background, 1).value});
    scroll.msgSend(void, "setDocumentView:", .{doc.value});
    // The pane is a host: the tree fills it, the filter bar floats over its corner.
    const host = host_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    scroll.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    host.msgSend(void, "addSubview:", .{scroll.value});
    d.view = doc;
    d.scroll = scroll;
    d.host = host;
    rebuild(d);
    return .{ .view = host, .ctx = d };
}

pub fn free(ctx: ?*anyopaque) void {
    const d: *Data = @ptrCast(@alignCast(ctx orelse return));
    closeBar(d);
    d.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    d.rows.deinit(gpa);
    gpa.free(d.expanded);
    gpa.free(d.keep);
    gpa.free(d.hit);
    d.tree.deinit();
    gpa.destroy(d);
}

/// The bar goes with its pane, without the filter being cleared.
fn closeBar(d: *Data) void {
    if (d.field) |f| {
        f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    }
    if (d.bar) |b| b.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    d.bar = null;
    d.field = null;
}
