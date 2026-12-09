//! A search field over a list in a popover (the reference design `QuickOpen`: 560 wide, a 36 point field, 26 point rows, 12
//! rows at most). Go to File (⌘P) and project search (⇧⌘F) are two sources for it. The source owns the rows:
//! the picker asks for the count and for each row, tells the source when the text changes, and tells it what
//! was picked. A source that fills its rows later (a search on a worker) calls `refresh`.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const ov = @import("overlay_layout.zig");
const geometry = @import("geometry.zig");
const theme = @import("theme.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const E = look.editor;

pub const Row = struct {
    title: []const u8,
    detail: []const u8 = "",
    symbol: [:0]const u8 = "doc",
    tint: ?theme.Color = null,
    /// Byte offsets in `title` and `detail` drawn in the accent (the characters a fuzzy match used). Valid until the
    /// next call of the source's `row`.
    title_marks: []const u32 = &.{},
    detail_marks: []const u32 = &.{},
    /// Drawn at the right end of the row in tertiary: a shortcut or an age.
    key: []const u8 = "",
    /// An agent's logo in place of the symbol, and a state dot at its corner (the palette's tab rows).
    logo: ?@import("../agent/manager.zig").Provider = null,
    dot: ?theme.Color = null,
};

/// A scope chip under the field (round 2, 3f-A).
pub const Chip = struct { label: []const u8, on: bool };
pub const max_chips = 8;

pub const Source = struct {
    ctx: ?*anyopaque,
    placeholder: []const u8,
    width: f64 = E.quick_w,
    /// Shown in the list when it is empty after a query.
    empty: []const u8 = "No results",
    /// Replaces `empty` when set: the text may depend on what is typed.
    empty_fn: ?*const fn (ctx: ?*anyopaque) []const u8 = null,
    /// A caption over the rows; empty for none.
    header_fn: ?*const fn (ctx: ?*anyopaque) []const u8 = null,
    /// Text in the field when it opens (":" for Go to Line).
    initial: []const u8 = "",
    /// True while the list is hidden and the field stands alone.
    hidden_fn: ?*const fn (ctx: ?*anyopaque) bool = null,
    /// The placeholder for what is typed now; written into `buf`.
    placeholder_fn: ?*const fn (ctx: ?*anyopaque, buf: []u8) []const u8 = null,
    /// Return while the list is hidden: the number to hand to `pick` once the picker has closed, null to stay open.
    accept: ?*const fn (ctx: ?*anyopaque, text: []const u8) ?usize = null,
    /// The group a row belongs to, "" for none. Its name is drawn as a caption over the first row of the group.
    section_fn: ?*const fn (ctx: ?*anyopaque, i: usize) []const u8 = null,
    /// Chips under the field; null for none. `chip_pick` runs on a click and `tab_fn` on the Tab key.
    chips_fn: ?*const fn (ctx: ?*anyopaque, out: *[max_chips]Chip) usize = null,
    chip_pick: ?*const fn (ctx: ?*anyopaque, i: usize) void = null,
    tab_fn: ?*const fn (ctx: ?*anyopaque) void = null,
    query: *const fn (ctx: ?*anyopaque, text: []const u8) void,
    count: *const fn (ctx: ?*anyopaque) usize,
    row: *const fn (ctx: ?*anyopaque, i: usize) Row,
    pick: *const fn (ctx: ?*anyopaque, i: usize) void,
    closed: *const fn (ctx: ?*anyopaque) void,
};

const State = struct {
    uid: u64,
    content: objc.Object,
    field: objc.Object,
    src: Source,
    sel: usize = 0,
    scroll: usize = 0,
    hover: ?usize = null,
    typed: bool = false,
    /// A pick is running: the source outlives the popover until it returns.
    picking: bool = false,
};

var cur: ?*State = null;
var view_class: ?objc.Class = null;
var delegate: ?objc.Object = null;

fn pal() theme.Palette {
    return window.palette;
}

fn z(v: f64) f64 {
    return look.z(v);
}

fn ensureClasses() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTPicker", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    delegate = u.defineClass("NSObject", "MTPickerField", null, .{
        .{ "controlTextDidChange:", textChanged },
        .{ "control:textView:doCommandBySelector:", doCommand },
    }, null).msgSend(objc.Object, "new", .{});
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn stateOf(self: u.Id) ?*State {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn fieldH() f64 {
    return z(E.quick_field);
}

fn rowH() f64 {
    return z(E.quick_row);
}

fn hidden(s: *const State) bool {
    return if (s.src.hidden_fn) |f| f(s.src.ctx) else false;
}

fn visibleRows(s: *const State) usize {
    return @min(s.src.count(s.src.ctx), E.quick_rows);
}

fn headerText(s: *const State) []const u8 {
    if (s.src.count(s.src.ctx) == 0) return "";
    return if (s.src.header_fn) |f| f(s.src.ctx) else "";
}

/// The caption's band over the rows.
fn headerH(s: *const State) f64 {
    return if (headerText(s).len > 0) z(look.space.sm) + z(look.font.caption) + 4 else 0;
}

/// The caption band over row `i` when it opens a group: the first row shown, or one whose group differs from the row above.
fn captionH(s: *const State, i: usize, first: usize) f64 {
    const f = s.src.section_fn orelse return 0;
    const name = f(s.src.ctx, i);
    if (name.len == 0) return 0;
    if (i > first and std.mem.eql(u8, f(s.src.ctx, i - 1), name)) return 0;
    return z(look.space.sm) + z(look.font.caption) + 4;
}

/// The list's height from the top of the list: rows from the first one, plus the captions of the groups among them. Fixed
/// while the list scrolls, so the popover does not change size.
fn bodyH(s: *const State) f64 {
    const n = visibleRows(s);
    if (n == 0) return rowH();
    var h: f64 = 0;
    for (0..n) |i| h += rowH() + captionH(s, i, 0);
    return h;
}

fn chipsH(s: *const State) f64 {
    return if (s.src.chips_fn != null and !hidden(s)) z(28) else 0;
}

/// The chip rectangles (in the picker's own coordinates) and how many there are.
fn chipRects(s: *const State, labels: *[max_chips]Chip, rects: *[max_chips]u.Rect) usize {
    const f = s.src.chips_fn orelse return 0;
    const n = f(s.src.ctx, labels);
    var x = z(look.space.xl);
    const y = fieldH() + 1 + (chipsH(s) - z(20)) / 2;
    for (0..n) |i| {
        const w = draw.textWidth(labels[i].label, z(look.font.caption), .medium) + 2 * z(look.space.md);
        rects[i] = .{ .x = x, .y = y, .w = w, .h = z(20) };
        x += w + z(look.space.sm);
    }
    return n;
}

fn height(s: *const State) f64 {
    if (hidden(s)) return fieldH();
    return fieldH() + 1 + chipsH(s) + headerH(s) + bodyH(s) + z(look.space.md);
}

/// Where row `i` (shown, at or after the scroll position) starts, counting from the top of the list.
fn rowY(s: *const State, i: usize) f64 {
    var y: f64 = 0;
    var k = s.scroll;
    while (k < i) : (k += 1) y += rowH() + captionH(s, k, s.scroll);
    return y + captionH(s, i, s.scroll);
}

/// True when row `i` lies wholly inside the list at the present scroll position.
fn fits(s: *const State, i: usize) bool {
    return i >= s.scroll and rowY(s, i) + rowH() <= bodyH(s) + 0.5;
}

fn placeholder(s: *State) void {
    var buf: [96]u8 = undefined;
    const t = if (s.src.placeholder_fn) |f| f(s.src.ctx, &buf) else s.src.placeholder;
    s.field.msgSend(void, "setPlaceholderString:", .{u.strn(t).value});
}

/// Opens the picker over the window. One at a time: an open one closes first.
pub fn show(w: *Win, src: Source) void {
    ensureClasses();
    overlay.closePopover(w.ns);
    const h = overlay.hostFor(w.ns) orelse return;
    const s = gpa.create(State) catch return;
    const hb = overlay.hostBounds(h);
    const width = @min(z(src.width), hb.w - 2 * z(32));
    const content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = width, .h = 100 }});
    const field = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = z(look.space.xl), .y = (fieldH() - 20) / 2, .w = width - 2 * z(look.space.xl), .h = 20 }});
    s.* = .{ .uid = w.uid, .content = content, .field = field, .src = src };
    content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    field.msgSend(void, "setPlaceholderString:", .{u.strn(src.placeholder).value});
    field.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.body)}).value});
    field.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
    field.msgSend(void, "setDrawsBackground:", .{false});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    field.msgSend(void, "setDelegate:", .{delegate.?.value});
    content.msgSend(void, "addSubview:", .{field.value});
    field.msgSend(void, "release", .{}); // the content owns the field now
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x02 | 0x80 | 0x200), content.value, @as(?*anyopaque, null) });
    content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    cur = s;
    if (src.initial.len > 0) field.msgSend(void, "setStringValue:", .{u.strn(src.initial).value});
    src.query(src.ctx, src.initial);
    placeholder(s);
    const rect = ov.Rect{ .x = (hb.w - width) / 2, .y = geometry.titleRowH() + z(look.space.md), .w = width, .h = height(s) };
    if (!overlay.showPopover(w.ns, content, rect, false, s, closedCb)) {
        cur = null;
        content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        content.msgSend(void, "release", .{}); // never added to a panel: ours was the only reference (it frees the field)
        gpa.destroy(s);
        src.closed(src.ctx);
        return;
    }
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{field.value});
    // Text put in the field (":") is kept: the caret goes after it, not over a selection of it.
    if (src.initial.len > 0) {
        const ed = field.getProperty(u.Id, "currentEditor");
        if (ed != null) u.obj(ed).msgSend(void, "setSelectedRange:", .{u.Range{ .location = src.initial.len, .length = 0 }});
    }
}

fn closedCb(ctx: ?*anyopaque) void {
    const s: *State = @ptrCast(@alignCast(ctx orelse return));
    if (cur == s) cur = null;
    s.field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    // Ends the +1 of `alloc` in show(). Autoreleased: this runs inside the field's or the content's own handler, and the
    // panel still holds the content while it fades. The field went with it.
    _ = s.content.msgSend(objc.Object, "autorelease", .{});
    if (s.picking) return;
    s.src.closed(s.src.ctx);
    gpa.destroy(s);
}

/// Puts `text` in the field (a prefix typed as a scope is taken out of it). The source is not asked: the caller runs it.
pub fn setText(text: []const u8) void {
    const s = cur orelse return;
    s.field.msgSend(void, "setStringValue:", .{u.strn(text).value});
}

/// The source's rows changed: the list and its height follow.
pub fn refresh() void {
    const s = cur orelse return;
    const n = s.src.count(s.src.ctx);
    if (s.sel >= n) s.sel = if (n == 0) 0 else n - 1;
    if (s.scroll > s.sel) s.scroll = s.sel;
    const w = window.byUid(s.uid) orelse return;
    const sup = s.content.getProperty(u.Id, "superview");
    if (sup != null) {
        const f = u.obj(sup).getProperty(u.Rect, "frame");
        const h = height(s);
        if (f.h != h) u.obj(sup).msgSend(void, "setFrame:", .{u.Rect{ .x = f.x, .y = f.y, .w = f.w, .h = h }});
        s.content.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = f.w, .h = h }});
    }
    _ = w;
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

fn textChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = cur orelse return;
    const obj = u.obj(note).getProperty(u.Id, "object");
    if (obj != s.field.value) return;
    s.sel = 0;
    s.scroll = 0;
    s.typed = true;
    s.src.query(s.src.ctx, u.utf8(s.field.msgSend(objc.Object, "stringValue", .{})));
    placeholder(s);
    refresh();
}

fn move(s: *State, d: i64) void {
    const n = s.src.count(s.src.ctx);
    if (n == 0) return;
    const next = std.math.clamp(@as(i64, @intCast(s.sel)) + d, 0, @as(i64, @intCast(n)) - 1);
    s.sel = @intCast(next);
    if (s.sel < s.scroll) s.scroll = s.sel;
    while (s.scroll < s.sel and !fits(s, s.sel)) s.scroll += 1;
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

fn choose(s: *State) void {
    const w = window.byUid(s.uid) orelse return;
    var i = s.sel;
    if (hidden(s)) {
        const acc = s.src.accept orelse return;
        i = acc(s.src.ctx, u.utf8(s.field.msgSend(objc.Object, "stringValue", .{}))) orelse return;
    } else if (s.src.count(s.src.ctx) == 0) return;
    const src = s.src;
    // The picker closes first: the pick may open another one or move the keyboard. The source stays until the pick
    // is done, then goes.
    s.picking = true;
    overlay.closePopover(w.ns);
    if (cur == s) cur = null;
    src.pick(src.ctx, i);
    src.closed(src.ctx);
    gpa.destroy(s);
}

fn doCommand(_: u.Id, _: u.Sel, _: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const s = cur orelse return false;
    const name = std.mem.span(objc.c.sel_getName(sel));
    if (std.mem.eql(u8, name, "moveDown:")) return blk: {
        move(s, 1);
        break :blk true;
    };
    if (std.mem.eql(u8, name, "moveUp:")) return blk: {
        move(s, -1);
        break :blk true;
    };
    if (std.mem.eql(u8, name, "insertTab:")) {
        if (s.src.tab_fn) |f| {
            f(s.src.ctx);
            return true;
        }
        return false;
    }
    if (std.mem.eql(u8, name, "insertNewline:")) {
        choose(s);
        return true;
    }
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        if (window.byUid(s.uid)) |w| overlay.closePopover(w.ns);
        return true;
    }
    return false;
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        125 => move(s, 1),
        126 => move(s, -1),
        36, 76 => choose(s),
        53 => if (window.byUid(s.uid)) |w| overlay.closePopover(w.ns),
        else => {},
    }
}

fn rowAt(s: *const State, y: f64) ?usize {
    if (hidden(s)) return null;
    const top = fieldH() + 1 + chipsH(s) + headerH(s);
    if (y < top) return null;
    const n = s.src.count(s.src.ctx);
    var i = s.scroll;
    while (i < n and i < s.scroll + E.quick_rows) : (i += 1) {
        const y0 = top + rowY(s, i);
        if (y >= y0 and y < y0 + rowH()) return i;
    }
    return null;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    if (chipsH(s) > 0) {
        const pt = pointOf(self, ev);
        var labels: [max_chips]Chip = undefined;
        var rects: [max_chips]u.Rect = undefined;
        const n = chipRects(s, &labels, &rects);
        for (rects[0..n], 0..) |r, i| if (pt.x >= r.x and pt.x < r.x + r.w and pt.y >= r.y and pt.y < r.y + r.h) {
            if (s.src.chip_pick) |f| f(s.src.ctx, i);
            return;
        };
    }
    if (rowAt(s, pointOf(self, ev).y)) |i| {
        s.sel = i;
        choose(s);
    }
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    if (rowAt(s, pointOf(self, ev).y)) |i| if (i != s.sel) {
        s.sel = i;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    };
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const n = s.src.count(s.src.ctx);
    if (n <= E.quick_rows or hidden(s)) return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY");
    if (d > 0 and s.scroll > 0) s.scroll -= 1;
    if (d < 0 and s.scroll + E.quick_rows < n) s.scroll += 1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (hidden(s)) return;
    draw.fillRect(.{ .x = 0, .y = fieldH(), .w = b.w, .h = 1 }, p.text, look.alpha.border);
    if (chipsH(s) > 0) {
        var labels: [max_chips]Chip = undefined;
        var rects: [max_chips]u.Rect = undefined;
        const cn = chipRects(s, &labels, &rects);
        for (rects[0..cn], labels[0..cn]) |r, c| {
            if (c.on) draw.fillRound(r, r.h / 2, p.accent, 0.18) else draw.strokeRound(r, r.h / 2, p.text, look.alpha.border, look.stroke.hairline);
            draw.textMid(c.label, r.x + z(look.space.md), r.y + r.h / 2, r.w, z(look.font.caption), if (c.on) p.accent else p.secondary, .medium);
        }
    }
    const n = s.src.count(s.src.ctx);
    var top = fieldH() + 1 + chipsH(s);
    if (n == 0) {
        const t = if (s.src.empty_fn) |f| f(s.src.ctx) else s.src.empty;
        draw.textMid(t, z(look.space.xl), top + rowH() / 2, b.w - 2 * z(look.space.xl), z(look.font.label), p.tertiary, .regular);
        return;
    }
    const cap = headerText(s);
    if (cap.len > 0) {
        draw.textMid(cap, z(look.space.xl), top + z(look.space.sm) + z(look.font.caption) / 2 + 1, b.w - 2 * z(look.space.xl), z(look.font.caption), p.tertiary, .regular);
        top += headerH(s);
    }
    const inset = z(look.space.sm);
    var i = s.scroll;
    while (i < n and i < s.scroll + E.quick_rows) : (i += 1) {
        const cap_h = captionH(s, i, s.scroll);
        const y0 = top + rowY(s, i) - cap_h;
        if (y0 + cap_h + rowH() > top + bodyH(s) + 0.5) break;
        if (cap_h > 0) {
            const name = s.src.section_fn.?(s.src.ctx, i);
            draw.textMid(name, z(look.space.xl), y0 + z(look.space.sm) + z(look.font.caption) / 2 + 1, b.w - 2 * z(look.space.xl), z(look.font.caption), p.tertiary, .semibold);
        }
        const r = s.src.row(s.src.ctx, i);
        const y = y0 + cap_h;
        const rect = u.Rect{ .x = inset, .y = y, .w = b.w - 2 * inset, .h = rowH() };
        if (i == s.sel) draw.fillRound(rect, z(look.radius.chip), p.surface_hover, 1);
        const cy = y + rowH() / 2;
        const mark_cx = rect.x + z(look.space.xl) + z(7);
        if (r.logo) |lg| {
            draw.providerMark(lg, mark_cx, cy, z(look.font.label), p.secondary, p.tertiary);
        } else draw.symbolAt(r.symbol, mark_cx, cy, z(look.font.label), look.weight.regular, r.tint orelse p.secondary, 1);
        if (r.dot) |dc| {
            const dx = mark_cx + z(6);
            const dy = cy + z(5);
            draw.fillDot(dx, dy, z(8), p.surface_hover);
            draw.fillDot(dx, dy, z(6), dc);
        }
        var x = rect.x + z(look.space.xl) + z(look.space.xxl) + z(look.space.md);
        var right_edge = rect.x + rect.w - z(look.space.md);
        if (r.key.len > 0) {
            const kw = draw.textWidth(r.key, z(look.font.caption), .regular);
            draw.textMid(r.key, right_edge - kw, cy, kw + 2, z(look.font.caption), p.tertiary, .regular);
            right_edge -= kw + z(look.space.lg);
        }
        const room = right_edge - x;
        // Matched characters in the accent (the title's in semibold; a git-tinted name keeps its tint).
        const title_w = @min(drawMarked(r.title, r.title_marks, x, cy, room, z(look.font.body), r.tint orelse p.text, r.tint orelse p.accent, true) + 2, room);
        x += title_w + z(look.space.md);
        if (r.detail.len > 0 and x < right_edge - z(40)) _ = drawMarkedHead(r.detail, r.detail_marks, x, cy, right_edge - x, z(look.font.label), p.tertiary, p.accent);
    }
}

fn charLen(b: u8) usize {
    return if (b < 0x80) 1 else if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else 1;
}

/// As `drawMarked`, but a text too wide for `room` is cut at its head with an ellipsis, so the folder next to the file
/// stays visible.
fn drawMarkedHead(text: []const u8, marks: []const u32, x0: f64, cy: f64, room: f64, size: f64, base: theme.Color, mark: theme.Color) f64 {
    if (draw.textWidth(text, size, .regular) <= room) return drawMarked(text, marks, x0, cy, room, size, base, mark, false);
    const ell = "\u{2026}";
    const ew = draw.textWidth(ell, size, .regular);
    const start = headStart(text, room - ew, size);
    var shifted: [64]u32 = undefined;
    var n: usize = 0;
    for (marks) |m| if (m >= start and n < shifted.len) {
        shifted[n] = @intCast(m - start);
        n += 1;
    };
    draw.textMid(ell, x0, cy, ew + 2, size, base, .regular);
    return ew + drawMarked(text[start..], shifted[0..n], x0 + ew, cy, room - ew, size, base, mark, false);
}

/// The first byte of the part of `text` that fits `room` points counted from its end.
fn headStart(text: []const u8, room: f64, size: f64) usize {
    var i = text.len;
    var w: f64 = 0;
    while (i > 0) {
        var j = i - 1;
        while (j > 0 and text[j] & 0xC0 == 0x80) j -= 1;
        const cw = draw.textWidth(text[j..i], size, .regular);
        if (w + cw > room) break;
        w += cw;
        i = j;
    }
    return i;
}

fn markedAt(marks: []const u32, i: usize, len: usize) bool {
    for (marks) |m| if (m >= i and m < i + len) return true;
    return false;
}

/// `text` with the characters at `marks` (byte offsets) in `mark` and the rest in `base`, from `x`, at most `room` wide.
/// Returns the width drawn.
fn drawMarked(text: []const u8, marks: []const u32, x0: f64, cy: f64, room: f64, size: f64, base: theme.Color, mark: theme.Color, strong: bool) f64 {
    var x = x0;
    var i: usize = 0;
    while (i < text.len and x < x0 + room) {
        const m = markedAt(marks, i, @min(charLen(text[i]), text.len - i));
        var j = i;
        while (j < text.len) {
            const l = @min(charLen(text[j]), text.len - j);
            if (markedAt(marks, j, l) != m) break;
            j += l;
        }
        const face: draw.Face = if (m and strong) .semibold else .regular;
        const w = draw.textWidth(text[i..j], size, face);
        draw.textMid(text[i..j], x, cy, @min(w + 1, x0 + room - x), size, if (m) mark else base, face);
        x += w;
        i = j;
    }
    return @min(x - x0, room);
}
