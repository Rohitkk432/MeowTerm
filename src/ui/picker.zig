//! A search field over a list in a popover: 560 wide, a 44 point search row, then rows under their headings. Go to File (⌘P) and project search (⇧⌘F) and the command
//! palette are sources for it. The source owns the rows:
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
const poprow = @import("poprow.zig");
const tabdraw = @import("tabdraw.zig");
const a11y = @import("a11y.zig");
const Provider = @import("../agent/state.zig").Provider;
const P = look.pop;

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
    /// An agent's logo, or a tab's tile with its state, in place of the symbol.
    logo: ?Provider = null,
    tab: ?tabdraw.Tab = null,
};

/// A scope chip under the field (round 2, 3f-A).
pub const Chip = struct { label: []const u8, on: bool };
pub const max_chips = 8;

pub const Source = struct {
    ctx: ?*anyopaque,
    placeholder: []const u8,
    width: f64 = look.editor.quick_w,
    /// What VoiceOver calls the popover.
    label: []const u8 = "Search",
    /// Rows with a small second line (the palette) instead of one compact line (files).
    tall: bool = false,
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
    /// Points the list is scrolled down by.
    scroll: f64 = 0,
    /// The tallest the list may be in this window.
    max_body: f64,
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
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("pick:", axPick);
    a11y.registerPress("pickchip:", axChip);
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
    return z(P.search_h);
}

fn rowH(s: *const State) f64 {
    return z(if (s.src.tall) P.row_h else look.editor.quick_row);
}

fn hidden(s: *const State) bool {
    return if (s.src.hidden_fn) |f| f(s.src.ctx) else false;
}

/// The heading over row `i`, "" when the row above has the same one.
fn captionOf(s: *const State, i: usize) []const u8 {
    if (s.src.section_fn) |f| {
        const name = f(s.src.ctx, i);
        return if (i > 0 and std.mem.eql(u8, f(s.src.ctx, i - 1), name)) "" else name;
    }
    if (i > 0) return "";
    return if (s.src.header_fn) |f| f(s.src.ctx) else "";
}

/// Where row `i` starts, counted from the top of the whole list. Its heading is the band above it.
fn rowTop(s: *const State, i: usize) f64 {
    if (s.src.section_fn == null) return @as(f64, @floatFromInt(i)) * rowH(s) + (if (captionOf(s, 0).len > 0) z(P.head_h) else 0);
    var y: f64 = 0;
    for (0..i + 1) |k| {
        if (k > 0) y += rowH(s);
        if (captionOf(s, k).len > 0) y += z(P.head_h);
    }
    return y;
}

fn listH(s: *const State) f64 {
    const n = s.src.count(s.src.ctx);
    return if (n == 0) z(P.row_h) else rowTop(s, n - 1) + rowH(s);
}

/// The part of the list that shows.
fn bodyH(s: *const State) f64 {
    return @min(listH(s), s.max_body);
}

fn bodyTop(s: *const State) f64 {
    return fieldH() + 1 + chipsH(s) + z(4);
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
    return bodyTop(s) + bodyH(s) + z(P.foot);
}

/// Scrolls so that the selected row and its heading show.
fn reveal(s: *State) void {
    const n = s.src.count(s.src.ctx);
    if (n == 0) {
        s.scroll = 0;
        return;
    }
    const y = rowTop(s, s.sel);
    const cap: f64 = if (captionOf(s, s.sel).len > 0) z(P.head_h) else 0;
    if (y - cap < s.scroll) s.scroll = y - cap;
    if (y + rowH(s) > s.scroll + bodyH(s)) s.scroll = y + rowH(s) - bodyH(s);
}

fn placeholder(s: *State) void {
    var buf: [96]u8 = undefined;
    const t = if (s.src.placeholder_fn) |f| f(s.src.ctx, &buf) else s.src.placeholder;
    draw.placeholder(s.field, t, window.palette);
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
    const field = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{fieldRect(width)});
    s.* = .{ .uid = w.uid, .content = content, .field = field, .src = src, .max_body = std.math.clamp(hb.h - geometry.titleRowH() - fieldH() - z(70), z(P.list_min), z(P.list_max)) };
    content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    field.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(P.search_text)}).value});
    field.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
    field.msgSend(void, "setDrawsBackground:", .{false});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    field.msgSend(void, "setDelegate:", .{delegate.?.value});
    field.msgSend(void, "setAccessibilityLabel:", .{u.strn(src.label).value});
    u.obj(field.getProperty(u.Id, "cell")).msgSend(void, "setLineBreakMode:", .{@as(u64, 4)});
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
    say(s, true);
    // Text put in the field (":") is kept: the caret goes after it, not over a selection of it.
    if (src.initial.len > 0) {
        const ed = field.getProperty(u.Id, "currentEditor");
        if (ed != null) u.obj(ed).msgSend(void, "setSelectedRange:", .{u.Range{ .location = src.initial.len, .length = 0 }});
    }
}

/// The text field in the search row, between the magnifier and the "esc" box.
fn fieldRect(width: f64) u.Rect {
    const x = z(14) + z(15) + z(P.gap);
    const h = z(P.search_text) + 6;
    return .{ .x = x, .y = (fieldH() - h) / 2, .w = width - x - z(60), .h = h };
}

/// VoiceOver hears the selected row while the keyboard stays in the field.
fn say(s: *State, first: bool) void {
    const w = window.byUid(s.uid) orelse return;
    var b: [300]u8 = undefined;
    var o = std.Io.Writer.fixed(&b);
    if (first) o.print("{s}. ", .{s.src.label}) catch {};
    const n = s.src.count(s.src.ctx);
    if (!hidden(s)) {
        if (n == 0) o.writeAll(emptyText(s)) catch {} else rowWords(&o, s.src.row(s.src.ctx, s.sel));
    }
    a11y.announce(w.ns, o.buffered(), !first);
}

fn emptyText(s: *const State) []const u8 {
    return if (s.src.empty_fn) |f| f(s.src.ctx) else s.src.empty;
}

fn rowWords(o: *std.Io.Writer, r: Row) void {
    o.writeAll(r.title) catch return;
    if (r.tab) |t| o.writeAll(switch (t.word) {
        .needs_you => ", needs you",
        .working => ", working",
        .done => ", done",
        .none => "",
    }) catch return;
    if (r.detail.len > 0) o.print(", {s}", .{r.detail}) catch return;
    if (r.key.len > 0) o.print(", {s}", .{r.key}) catch return;
}

fn axLabel(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = stateOf(self) orelse return null;
    return u.strn(s.src.label).value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = stateOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var specs: std.ArrayList(a11y.Spec) = .empty;
    if (chipsH(s) > 0) {
        var labels: [max_chips]Chip = undefined;
        var rects: [max_chips]u.Rect = undefined;
        const n = chipRects(s, &labels, &rects);
        for (labels[0..n], rects[0..n], 0..) |c, r, i| specs.append(a, .{ .role = a11y.roles.radio, .label = c.label, .rect = r, .selected = c.on, .checked = c.on, .ident = std.fmt.allocPrint(a, "pickchip:{d}", .{i}) catch "" }) catch {};
    }
    if (!hidden(s)) {
        const w = u.obj(self).getProperty(u.Rect, "bounds").w;
        const n = s.src.count(s.src.ctx);
        if (n == 0) specs.append(a, .{ .role = a11y.roles.text, .label = emptyText(s), .rect = rowRect(s, 0, w) }) catch {};
        // A long file list is read as far as it is ranked for the eye too.
        for (0..@min(n, 200)) |i| {
            const cap = captionOf(s, i);
            const r = rowRect(s, i, w);
            if (cap.len > 0) specs.append(a, .{ .role = a11y.roles.heading, .label = cap, .rect = .{ .x = r.x, .y = r.y - z(P.head_h), .w = r.w, .h = z(P.head_h) } }) catch {};
            const b = a.alloc(u8, 300) catch break;
            var o = std.Io.Writer.fixed(b);
            rowWords(&o, s.src.row(s.src.ctx, i));
            specs.append(a, .{ .role = a11y.roles.button, .label = o.buffered(), .rect = r, .selected = i == s.sel, .ident = std.fmt.allocPrint(a, "pick:{d}", .{i}) catch "" }) catch {};
        }
    }
    const arr = a11y.elements(u.obj(self), specs.items);
    u.obj(arr).msgSend(void, "insertObject:atIndex:", .{ s.field.value, @as(u64, 0) });
    return arr;
}

fn axPick(rest: []const u8) void {
    const s = cur orelse return;
    const i = std.fmt.parseInt(usize, rest, 10) catch return;
    if (i >= s.src.count(s.src.ctx)) return;
    s.sel = i;
    choose(s);
}

fn axChip(rest: []const u8) void {
    const s = cur orelse return;
    if (s.src.chip_pick) |f| f(s.src.ctx, std.fmt.parseInt(usize, rest, 10) catch return);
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
    s.scroll = std.math.clamp(s.scroll, 0, @max(0, listH(s) - bodyH(s)));
    const sup = s.content.getProperty(u.Id, "superview");
    if (sup != null) {
        const f = u.obj(sup).getProperty(u.Rect, "frame");
        const h = height(s);
        if (f.h != h) u.obj(sup).msgSend(void, "setFrame:", .{u.Rect{ .x = f.x, .y = f.y, .w = f.w, .h = h }});
        s.content.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = f.w, .h = h }});
    }
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

fn textChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = cur orelse return;
    const obj = u.obj(note).getProperty(u.Id, "object");
    if (obj != s.field.value) return;
    s.sel = 0;
    s.scroll = 0;
    s.src.query(s.src.ctx, u.utf8(s.field.msgSend(objc.Object, "stringValue", .{})));
    placeholder(s);
    refresh();
    say(s, false);
}

fn move(s: *State, d: i64) void {
    const n = s.src.count(s.src.ctx);
    if (n == 0) return;
    const next = std.math.clamp(@as(i64, @intCast(s.sel)) + d, 0, @as(i64, @intCast(n)) - 1);
    s.sel = @intCast(next);
    reveal(s);
    say(s, false);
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

fn rowRect(s: *const State, i: usize, w: f64) u.Rect {
    return .{ .x = z(P.list_pad), .y = bodyTop(s) + rowTop(s, i) - s.scroll, .w = w - 2 * z(P.list_pad), .h = rowH(s) };
}

fn rowAt(s: *const State, y: f64) ?usize {
    if (hidden(s) or y < bodyTop(s) or y >= bodyTop(s) + bodyH(s)) return null;
    for (0..s.src.count(s.src.ctx)) |i| {
        const r = rowRect(s, i, 0);
        if (y < r.y) return null;
        if (y < r.y + r.h) return i;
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
    if (hidden(s)) return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY") * (if (u.obj(ev).getProperty(bool, "hasPreciseScrollingDeltas")) @as(f64, 1) else 12);
    s.scroll = std.math.clamp(s.scroll - d, 0, @max(0, listH(s) - bodyH(s)));
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.symbolAt("magnifyingglass", z(14) + z(7.5), fieldH() / 2, z(look.font.body), look.weight.regular, p.secondary, 1);
    _ = poprow.keyBox("esc", b.w - z(14), fieldH() / 2, p);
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
    if (n == 0) return draw.textMid(emptyText(s), z(P.list_pad + P.row_pad), bodyTop(s) + z(P.row_h) / 2, b.w - 2 * z(P.list_pad + P.row_pad), z(look.font.body), p.secondary, .regular);
    draw.saveState();
    defer draw.restoreState();
    draw.clipRound(.{ .x = 0, .y = bodyTop(s), .w = b.w, .h = bodyH(s) }, 0);
    for (0..n) |i| {
        const rect = rowRect(s, i, b.w);
        if (rect.y - z(P.head_h) > bodyTop(s) + bodyH(s)) break;
        if (rect.y + rect.h < bodyTop(s)) continue;
        const cap = captionOf(s, i);
        if (cap.len > 0) poprow.heading(cap, rect.x + z(P.row_pad), rect.y - z(P.head_h), rect.w, if (std.mem.eql(u8, cap, "Needs you")) p.warning else p.tertiary);
        const r = s.src.row(s.src.ctx, i);
        if (s.src.tall) {
            poprow.row(.{ .lead = if (r.tab) |t| .{ .tab = t } else if (r.logo) |l| .{ .logo = l } else .{ .symbol = r.symbol }, .title = r.title, .marks = r.title_marks, .small = r.detail, .small_marks = r.detail_marks, .end = r.key, .tint = r.tint, .selected = i == s.sel }, rect, p);
            continue;
        }
        if (i == s.sel) draw.fillRound(rect, z(P.row_r), p.surface_hover, 1);
        const cy = rect.y + rect.h / 2;
        draw.symbolAt(r.symbol, rect.x + z(P.row_pad + P.mark / 2), cy, z(look.font.label), look.weight.regular, r.tint orelse p.secondary, 1);
        var x = rect.x + z(P.row_pad + P.mark + P.gap);
        var right = rect.x + rect.w - z(P.row_pad);
        if (r.key.len > 0) {
            const kw = draw.textWidth(r.key, z(look.font.caption), .regular);
            draw.textMid(r.key, right - kw, cy, kw + 2, z(look.font.caption), p.tertiary, .regular);
            right -= kw + z(P.gap);
        }
        const room = right - x;
        x += @min(poprow.marked(r.title, r.title_marks, x, cy, room, z(look.font.body), r.tint orelse p.text, r.tint orelse p.accent, true, .regular) + 2, room) + z(look.space.md);
        if (r.detail.len > 0 and x < right - z(40)) _ = poprow.markedHead(r.detail, r.detail_marks, x, cy, right - x, z(look.font.label), p.tertiary, p.accent);
    }
}
