//! The settings window: a page list with a search field at the left and one page at the right. It opens at 900 x 620 and
//! can be larger or smaller; the content follows its width, and a narrow window shows the list as icons. Rows come from
//! model/settings.zig, so the table, the config keys and the round trip are tested without a window. Every control is
//! MeowTerm's own (ui/setctl.zig) and writes its key to the MeowTerm config at once. Pages with more than rows live in
//! ui/setpages.zig, ui/themes.zig, ui/lookspage.zig and ui/pluginsui.zig.
//! Everything here is laid out at 100 percent; the window's content is scaled as a whole by the interface size.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const model = @import("../model/settings.zig");
const config = @import("../app/config.zig");
const paths = @import("../app/paths.zig");
const themes = @import("themes.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const zoom = @import("zoom.zig");
const notify = @import("../app/notify.zig");
const runtime = @import("../ghostty/runtime.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const setpages = @import("setpages.zig");
const lookspage = @import("lookspage.zig");
const pluginsui = @import("pluginsui.zig");
const a11y = @import("a11y.zig");
const applog = @import("../app/log.zig");
const Page = model.Page;
const L = look.settings;
const gpa = std.heap.c_allocator;

var win: ?objc.Object = null;
var root: objc.Object = undefined;
var list_view: objc.Object = undefined;
var search_wrap: objc.Object = undefined;
var search_inner: objc.Object = undefined;
var delegate: objc.Object = undefined;
/// The page's scroll view, or that of the search results.
var scroll: ?objc.Object = null;
var current: Page = .appearance;
/// The window's content at 100 percent. The user can change it by dragging an edge.
var base = u.Size{ .w = L.w, .h = L.h };
/// The size the user gave the window, in the same units: a large interface may leave less room, and a smaller one gives it back.
var wanted: u.Size = .{ .w = L.w, .h = L.h };
var built_for: ?theme.Color = null;
var query_buf: [96]u8 = undefined;
var query_len: usize = 0;
/// Whether each page's Advanced group is open. Not saved: it closes with the app.
var adv_open: [model.pages.len]bool = @splat(false);

/// Per item: its control, for enabling, its slider's label, and where its row is on the page (for a search result).
var ctl: [model.items.len]?objc.Object = @splat(null);
var ctl_inner: [model.items.len]?objc.Object = @splat(null);
var slider_label: [model.items.len]?objc.Object = @splat(null);
var row_y: [model.items.len]f64 = @splat(-1);

pub fn windowObj() ?objc.Object {
    return win;
}

/// The page in front while the window is on screen; null when it is closed or a search covers the page.
pub fn shownPage() ?Page {
    const w = win orelse return null;
    return if (query().len == 0 and w.getProperty(bool, "isVisible")) current else null;
}

fn narrow() bool {
    return base.w < L.narrow_w;
}

/// Whether the page is too narrow for extras such as the usage bars.
pub fn isNarrow() bool {
    return narrow();
}

fn listW() f64 {
    return if (narrow()) L.list_narrow_w else L.list_w;
}

fn pad() f64 {
    return if (narrow()) L.detail_pad_narrow else L.detail_pad;
}

// Views

var flip_class: ?objc.Class = null;
var list_class: ?objc.Class = null;

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

pub fn flipView(frame: u.Rect) objc.Object {
    // Autoreleased: every caller adds the view to a superview at once, which keeps it (a view never added is freed).
    return flip_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame}).msgSend(objc.Object, "autorelease", .{});
}

/// Command W closes the window, Command F goes to the search field. While the Shortcuts page's field has the keyboard, a
/// shortcut is what the user looks for.
fn rootKey(self: u.Id, sel: u.Sel, ev: u.Id) callconv(.c) bool {
    if (self != root.value) return u.obj(self).msgSendSuper(u.cls("NSView"), bool, "performKeyEquivalent:", .{ev});
    if (setpages.shortcutTyped(ev)) return true;
    if (u.closeOnCmdW(self, sel, ev)) return true;
    const e = u.obj(ev);
    if (e.getProperty(u64, "type") != 10) return false;
    const flags = e.getProperty(u64, "modifierFlags") & ((1 << 17) | (1 << 18) | (1 << 19) | (1 << 20));
    if (flags != (1 << 20) or e.getProperty(u16, "keyCode") != 3) return false;
    if (win) |w| _ = w.msgSend(bool, "makeFirstResponder:", .{search_inner.value});
    return true;
}

fn defineClasses() void {
    if (flip_class != null) return;
    flip_class = u.defineClass("NSView", "MTSettingsFlip", null, .{ .{ "isFlipped", yes }, .{ "performKeyEquivalent:", rootKey } }, null);
    list_class = u.defineClass("NSView", "MTSettingsList", null, .{
        .{ "isFlipped", yes },
        .{ "drawRect:", listDraw },
        .{ "mouseDown:", listMouse },
        .{ "mouseMoved:", listMoved },
        .{ "mouseExited:", listExited },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "acceptsFirstResponder", yes },
        .{ "canBecomeKeyView", yes },
        .{ "becomeFirstResponder", listFocus },
        .{ "resignFirstResponder", listFocus },
        .{ "keyDown:", listKey },
        .{ "isAccessibilityElement", yes },
        .{ "accessibilityRole", a11y.roleList },
        .{ "accessibilityLabel", listLabel },
        .{ "accessibilityChildren", listChildren },
    }, null);
    delegate = u.defineClass("NSObject", "MTSettingsDelegate", null, .{
        .{ "mtText:", onText },
        .{ "controlTextDidChange:", onSearchChange },
        .{ "control:textView:doCommandBySelector:", onSearchKey },
        .{ "windowWillClose:", windowWillClose },
        .{ "windowDidResize:", windowDidResize },
    }, null).msgSend(objc.Object, "new", .{});
    a11y.registerPress("setpage:", pagePressed);
}

// The page list

var list_hover: ?usize = null;

fn rowY(i: usize) f64 {
    const top: f64 = if (narrow()) L.list_pad else L.list_pad + L.field_h + 8;
    return top + @as(f64, @floatFromInt(i)) * (L.list_row_h + L.list_row_gap);
}

fn listRow(i: usize) u.Rect {
    const p: f64 = if (narrow()) 8 else L.list_pad;
    return .{ .x = p, .y = rowY(i), .w = listW() - 2 * p, .h = L.list_row_h };
}

fn listDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const v = u.obj(self);
    const b = v.getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.sidebar, 1);
    draw.fillRect(.{ .x = b.w - look.stroke.hairline, .y = 0, .w = look.stroke.hairline, .h = b.h }, pal.text, look.alpha.border);
    const searching = query().len > 0;
    const focused = if (win) |w| w.getProperty(u.Id, "firstResponder") == self else false;
    for (model.pages, 0..) |p, i| {
        const r = listRow(i);
        const cy = r.y + r.h / 2;
        const sel = p == current and !searching;
        const radius = look.popup.ctlR();
        if (sel) draw.fillRound(r, radius, pal.surface_raised, 1) else if (list_hover == i) draw.fillRound(r, radius, pal.surface_hover, 1);
        if (sel) draw.strokeRound(r, radius, pal.text, look.alpha.border, look.stroke.hairline);
        if (focused and list_ring and p == current) draw.focusRing(.{ .x = r.x + 1, .y = r.y + 1, .w = r.w - 2, .h = r.h - 2 }, radius - 1, pal);
        const ix = if (narrow()) r.x + r.w / 2 else r.x + 16;
        draw.symbolAt(p.symbol(), ix, cy, L.list_symbol - 1, look.weight.regular, if (sel) pal.accent else pal.secondary, 1);
        if (!narrow()) draw.textMid(p.title(), r.x + 32, cy, r.w - 36, look.font.body, pal.text, if (sel) .semibold else .regular);
    }
}

fn listRowAt(v: objc.Object, ev: u.Id) ?usize {
    const p = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    for (model.pages, 0..) |_, i| if (p.y >= rowY(i) and p.y < rowY(i) + L.list_row_h) return i;
    return null;
}

fn listMouse(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (listRowAt(u.obj(self), ev)) |i| select(model.pages[i]);
}

fn listMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = listRowAt(u.obj(self), ev);
    if (h == list_hover) return;
    list_hover = h;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn listExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    list_hover = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// The ring says where the keyboard is; a click on a page already shows which one is open.
var list_ring = false;

fn listFocus(self: u.Id, _: u.Sel) callconv(.c) bool {
    const ev = u.app().msgSend(u.Id, "currentEvent", .{});
    list_ring = ev == null or u.obj(ev).getProperty(u64, "type") != 1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

/// The list is one stop for Tab; Up and Down change the page.
fn listKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    list_ring = true;
    if (setctl.tabKey(self, ev)) return;
    const i: usize = @backingInt(current);
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        126 => if (i > 0) select(model.pages[i - 1]),
        125 => if (i + 1 < model.pages.len) select(model.pages[i + 1]),
        else => u.obj(self).msgSendSuper(u.cls("NSView"), void, "keyDown:", .{ev}),
    }
}

fn listLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Settings pages").value;
}

fn listChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    var specs: [model.pages.len]a11y.Spec = undefined;
    var ib: [model.pages.len][16]u8 = undefined;
    for (model.pages, 0..) |p, i| {
        const sel = p == current and query().len == 0;
        specs[i] = .{ .role = a11y.roles.button, .label = p.title(), .rect = listRow(i), .selected = sel, .value = if (sel) "selected" else "", .ident = std.fmt.bufPrint(&ib[i], "setpage:{d}", .{i}) catch "" };
    }
    return a11y.elements(u.obj(self), &specs);
}

fn pagePressed(rest: []const u8) void {
    const i = std.fmt.parseInt(usize, rest, 10) catch return;
    if (i < model.pages.len) select(model.pages[i]);
}

/// Names of the icons while the list is narrow.
fn listTip(_: u.Id, p: u.Point) ?[]const u8 {
    if (!narrow()) return null;
    for (model.pages, 0..) |pg, i| if (p.y >= rowY(i) and p.y < rowY(i) + L.list_row_h) return pg.title();
    return null;
}

// Building blocks, also used by the other page files

fn font(size: f64, w: f64) objc.Object {
    return u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:weight:", .{ size, w });
}

pub fn label(parent: objc.Object, s: []const u8, x: f64, y: f64, w: f64, size: f64, wt: f64, c: theme.Color) objc.Object {
    const t = u.cls("NSTextField").msgSend(objc.Object, "labelWithString:", .{u.strn(s).value});
    t.msgSend(void, "setFont:", .{font(size, wt).value});
    t.msgSend(void, "setTextColor:", .{draw.col(c, 1).value});
    t.msgSend(void, "setLineBreakMode:", .{@as(u64, 4)});
    t.msgSend(void, "setFrame:", .{u.Rect{ .x = x, .y = y, .w = w, .h = size + 5 }});
    parent.msgSend(void, "addSubview:", .{t.value});
    return t;
}

pub fn alignRight(t: objc.Object) void {
    t.msgSend(void, "setAlignment:", .{@as(i64, 2)});
}

/// Text that wraps inside `w`; returns its height.
pub fn paragraph(parent: objc.Object, s: []const u8, x: f64, y: f64, w: f64, size: f64, c: theme.Color) f64 {
    const h = draw.textHeight(s, w - 6, size, .regular) + 4;
    const t = u.cls("NSTextField").msgSend(objc.Object, "wrappingLabelWithString:", .{u.strn(s).value});
    t.msgSend(void, "setFont:", .{font(size, look.weight.regular).value});
    t.msgSend(void, "setTextColor:", .{draw.col(c, 1).value});
    t.msgSend(void, "setFrame:", .{u.Rect{ .x = x, .y = y, .w = w, .h = h }});
    parent.msgSend(void, "addSubview:", .{t.value});
    return h;
}

pub fn cgColor(c: theme.Color, a: f64) ?*anyopaque {
    return draw.col(c, a).getProperty(?*anyopaque, "CGColor");
}

pub fn add(parent: objc.Object, v: objc.Object) void {
    parent.msgSend(void, "addSubview:", .{v.value});
}

fn hairline(parent: objc.Object, x: f64, y: f64, w: f64) void {
    const v = flipView(.{ .x = x, .y = y, .w = w, .h = look.stroke.hairline });
    v.msgSend(void, "setWantsLayer:", .{true});
    v.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{cgColor(wnd.palette.text, look.alpha.border)});
    add(parent, v);
}

/// A page being built from the top: the content's left edge, its width, and where the next part goes.
pub const Flow = struct {
    doc: objc.Object,
    x: f64,
    w: f64,
    y: f64,

    /// The title of a group.
    pub fn title(f: *Flow, text: []const u8) void {
        if (text.len == 0) return;
        _ = label(f.doc, text, f.x, f.y, f.w, look.font.body, look.weight.semibold, wnd.palette.text);
        f.y += L.group_title_h + L.title_gap;
    }

    pub fn note(f: *Flow, text: []const u8) void {
        f.y += paragraph(f.doc, text, f.x, f.y, f.w, look.font.caption, wnd.palette.secondary) + L.group_gap;
    }

    /// A card: surface fill, hairline border. Its height is set by `end`.
    pub fn card(f: *Flow) Card {
        const pal = wnd.palette;
        const v = flipView(.{ .x = f.x, .y = f.y, .w = f.w, .h = 10 });
        v.msgSend(void, "setWantsLayer:", .{true});
        const layer = v.getProperty(objc.Object, "layer");
        layer.msgSend(void, "setBackgroundColor:", .{cgColor(pal.surface, 1)});
        layer.msgSend(void, "setBorderColor:", .{cgColor(pal.text, look.alpha.border)});
        layer.msgSend(void, "setBorderWidth:", .{look.stroke.hairline});
        layer.msgSend(void, "setCornerRadius:", .{L.card_radius});
        add(f.doc, v);
        return .{ .f = f, .view = v, .w = f.w };
    }
};

/// The box of one row in a card. `right` is where the next control from the right ends.
pub const Row = struct {
    card: *Card,
    y: f64,
    h: f64,
    right: f64,

    pub fn place(r: *Row, w: f64, h: f64) u.Rect {
        r.right -= w;
        const out = u.Rect{ .x = r.right, .y = r.y + @floor((r.h - h) / 2), .w = w, .h = h };
        r.right -= 8;
        return out;
    }

    pub fn put(r: *Row, v: objc.Object) void {
        add(r.card.view, v);
    }

    /// A button at the right end; `name` is what VoiceOver reads ("" takes the label).
    pub fn button(r: *Row, name: []const u8, words: []const u8, kind: draw.ButtonKind, ctx: ?*anyopaque, cb: setctl.Callback) void {
        r.put(setctl.button(r.place(@max(56, setctl.buttonWidth(words)), L.button_h), name, words, kind, ctx, cb));
    }

    /// A word that says a state, in a quiet capsule.
    pub fn tag(r: *Row, words: []const u8, c: theme.Color) void {
        const w = @ceil(draw.textWidth(words, look.font.caption, .medium)) + 20;
        const v = flipView(r.place(w, 20));
        v.msgSend(void, "setWantsLayer:", .{true});
        const layer = v.getProperty(objc.Object, "layer");
        layer.msgSend(void, "setBackgroundColor:", .{cgColor(c, 0.14)});
        layer.msgSend(void, "setCornerRadius:", .{@as(f64, 10)});
        const t = label(v, words, 0, 2, w, look.font.caption, look.weight.medium, c);
        t.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // centre
        r.put(v);
    }

    pub fn value(r: *Row, words: []const u8, w: f64) objc.Object {
        const t = label(r.card.view, words, 0, 0, w, look.font.label, look.weight.regular, wnd.palette.secondary);
        t.msgSend(void, "setFrame:", .{r.place(w, look.font.label + 5)});
        alignRight(t);
        return t;
    }

    /// The title and note, in the room the controls left. Call it last.
    pub fn text(r: *Row, title: []const u8, note: []const u8) void {
        r.textAt(L.row_pad_x, title, note);
    }

    pub fn textAt(r: *Row, x: f64, title: []const u8, note: []const u8) void {
        const pal = wnd.palette;
        const room = @max(40, r.right + 8 - L.row_gap - x);
        const mid = r.y + r.h / 2;
        if (note.len > 0) {
            _ = label(r.card.view, title, x, @floor(mid - 18), room, look.font.body, look.weight.regular, pal.text);
            _ = label(r.card.view, note, x, @floor(mid + 1), room, look.font.caption, look.weight.regular, pal.secondary);
        } else _ = label(r.card.view, title, x, @floor(mid - 9), room, look.font.body, look.weight.regular, pal.text);
    }
};

pub const Card = struct {
    f: *Flow,
    view: objc.Object,
    w: f64,
    h: f64 = 0,

    /// Room for the next row, `h` high, with a rule above it unless it is the first.
    pub fn row(c: *Card, h: f64) Row {
        if (c.h > 0) hairline(c.view, L.row_pad_x, c.h, c.w - L.row_pad_x);
        const r = Row{ .card = c, .y = c.h, .h = h, .right = c.w - L.row_pad_x };
        c.h += h;
        return r;
    }

    pub fn end(c: *Card) void {
        c.view.msgSend(void, "setFrame:", .{u.Rect{ .x = c.f.x, .y = c.f.y, .w = c.w, .h = c.h }});
        c.f.y += c.h + L.group_gap;
    }

    /// The row of table item `idx`, with its control.
    pub fn item(c: *Card, idx: usize) void {
        const it = model.items[idx];
        c.itemAs(idx, it.title, it.note);
    }

    pub fn itemAs(c: *Card, idx: usize, title: []const u8, note_in: []const u8) void {
        const it = model.items[idx];
        var vb: [600]u8 = undefined;
        const changed = model.isChanged(it, model.valueOf(&runtime.settings, it.key, &vb));
        var nb: [80]u8 = undefined;
        var db: [64]u8 = undefined;
        const note = if (note_in.len == 0 and changed) std.fmt.bufPrint(&nb, "Changed from {s}", .{model.defaultLabel(it, &db)}) catch "Changed" else note_in;
        noteRow(idx, c.f.y + c.h);
        var r = c.row(if (note.len > 0) L.note_row_h else L.row_h);
        // Named in full: another agent can have a row with the same short text.
        control(&r, idx, it, it.title);
        if (changed) reset(&r, idx, it.title);
        r.text(title, note);
    }

    /// Items by key, in this order.
    pub fn keys(c: *Card, list: []const []const u8) void {
        for (list) |k| c.item(model.indexOf(k).?);
    }
};

/// Remembers where the row of item `idx` is, so a search result can scroll to it.
pub fn noteRow(idx: usize, y: f64) void {
    row_y[idx] = y;
}

pub fn noteKey(key: []const u8, y: f64) void {
    if (model.indexOf(key)) |i| noteRow(i, y);
}

fn ctxOf(idx: usize) ?*anyopaque {
    return @ptrFromInt(idx + 1);
}

fn idxOfCtx(ctx: ?*anyopaque) usize {
    return @intFromPtr(ctx.?) - 1;
}

pub fn valueIs(key: []const u8, want: []const u8) bool {
    var vb: [600]u8 = undefined;
    return std.mem.eql(u8, model.valueOf(&runtime.settings, key, &vb), want);
}

/// The Reset of a changed row, left of its control.
fn reset(r: *Row, idx: usize, title: []const u8) void {
    var nb: [120]u8 = undefined;
    const name = std.fmt.bufPrint(&nb, "Reset {s}", .{title}) catch "Reset";
    r.put(setctl.link(r.place(setctl.linkWidth("Reset"), 22), name, "Reset", ctxOf(idx), cbReset));
}

fn cbReset(ctx: ?*anyopaque, _: f64, _: bool) void {
    commit(model.items[idxOfCtx(ctx)].key, null);
}

/// The control of an item at the right end of its row.
pub fn control(r: *Row, idx: usize, it: model.Item, name: []const u8) void {
    var vb: [600]u8 = undefined;
    const cur = model.valueOf(&runtime.settings, it.key, &vb);
    switch (it.kind) {
        .toggle => ctl[idx] = setctl.toggle(r.place(setctl.switch_w, setctl.switch_h), name, std.mem.eql(u8, cur, "true"), ctxOf(idx), cbToggle),
        .popup => |p| {
            const sel = model.popupIndex(p.values, cur);
            ctl[idx] = if (p.seg)
                setctl.segmented(r.place(setctl.segmentedWidth(p.labels), setctl.seg_h), name, p.labels, sel, ctxOf(idx), cbPick)
            else
                setctl.popup(r.place(L.control_w, L.button_h), name, p.labels, sel, ctxOf(idx), cbPick);
        },
        .text => {
            var inner: objc.Object = undefined;
            const hint = if (std.mem.startsWith(u8, it.key, "agent-icon")) "Logo" else if (std.mem.startsWith(u8, it.key, "agent-")) "CLI default" else if (std.mem.eql(u8, it.key, "remote-port")) "7681" else "Not set";
            ctl[idx] = setctl.field(r.place(L.control_w, L.field_h), name, cur, hint, &inner);
            inner.msgSend(void, "setTarget:", .{delegate.value});
            inner.msgSend(void, "setAction:", .{objc.sel("mtText:").value});
            inner.msgSend(void, "setTag:", .{@as(i64, @intCast(idx))});
            ctl_inner[idx] = inner;
        },
        .slider => |k| {
            var tb: [32]u8 = undefined;
            slider_label[idx] = r.value(std.fmt.bufPrint(&tb, "{s}{s}", .{ cur, k.unit }) catch cur, 52);
            ctl[idx] = setctl.slider(r.place(L.control_w - 60, 20), name, k.unit, k.min, k.max, k.step, std.fmt.parseFloat(f64, cur) catch k.min, ctxOf(idx), cbSlide);
        },
        .info => {
            var ib: [160]u8 = undefined;
            const t = setpages.infoText(it.key, &ib);
            _ = r.value(t, @min(360, draw.textWidth(t, look.font.label, .regular) + 8));
            return;
        },
        .action => |text| {
            ctl[idx] = setctl.button(r.place(@max(72, setctl.buttonWidth(text)), L.button_h), if (std.mem.startsWith(u8, text, "Open") or std.mem.startsWith(u8, text, "Set up")) name else "", text, if (std.mem.eql(u8, it.key, "remote-kill")) .danger else .normal, ctxOf(idx), cbAction);
        },
        .folder => {
            r.button("Choose the default folder", "Choose\u{2026}", .normal, null, cbChooseFolder);
            const t = if (cur.len == 0) "Home" else cur;
            const v = r.value(t, @min(230, draw.textWidth(t, look.font.label, .regular) + 8));
            v.msgSend(void, "setLineBreakMode:", .{@as(u64, 5)}); // the middle is cut
            return;
        },
        .page => return,
    }
    r.put(ctl[idx].?);
}

/// The plain or the advanced rows of `p`, one card per group.
pub fn cards(f: *Flow, p: Page, more: bool) void {
    var buf: [model.items.len]usize = undefined;
    const list = model.rowsOf(p, more, &buf);
    var i: usize = 0;
    while (i < list.len) {
        const group = model.items[list[i]].card;
        f.title(group);
        var c = f.card();
        while (i < list.len and std.mem.eql(u8, model.items[list[i]].card, group)) : (i += 1) c.item(list[i]);
        c.end();
    }
}

fn discPaint(ctx: ?*anyopaque, r: u.Rect, s: setctl.State) void {
    const pal = wnd.palette;
    if (s.hot) draw.fillRound(r, look.popup.ctlR(), pal.surface_hover, 1);
    const cy = r.y + r.h / 2;
    draw.symbolAt(if (s.on) "chevron.down" else "chevron.right", r.x + 10, cy, 10, look.weight.semibold, pal.secondary, 1);
    draw.textMid("Advanced", r.x + 22, cy, 90, look.font.body, pal.text, .semibold);
    var b: [32]u8 = undefined;
    const n = idxOfCtx(ctx);
    const text = std.fmt.bufPrint(&b, "{d} setting{s}", .{ n, if (n == 1) "" else "s" }) catch "";
    draw.textMid(text, r.x + 22 + draw.textWidth("Advanced", look.font.body, .semibold) + 8, cy, 120, look.font.caption, pal.secondary, .regular);
}

/// The Advanced row of page `p`; true when the group is open, so the caller adds its rows.
pub fn advanced(f: *Flow, p: Page) bool {
    const n = model.advancedCount(p);
    if (n == 0) return false;
    const open = adv_open[@backingInt(p)];
    add(f.doc, setctl.custom(.{ .x = f.x, .y = f.y, .w = f.w, .h = L.disclosure_h }, "Advanced", if (open) "open" else "closed", .row, open, look.popup.ctlR(), discPaint, ctxOf(n), cbDisc));
    f.y += L.disclosure_h + 8;
    return open;
}

fn cbDisc(_: ?*anyopaque, _: f64, _: bool) void {
    const i = @backingInt(current);
    adv_open[i] = !adv_open[i];
    queueRebuild();
}

// Pages

fn header(f: *Flow, p: Page) void {
    const t = label(f.doc, p.title(), f.x, f.y, f.w, look.font.title2, look.weight.semibold, wnd.palette.text);
    t.msgSend(void, "setFont:", .{draw.roundedFont(look.font.title2, look.weight.semibold).value});
    f.y += look.font.title2 + 7;
    if (p.summary().len > 0) {
        _ = label(f.doc, p.summary(), f.x, f.y, f.w, look.font.label, look.weight.regular, wnd.palette.secondary);
        f.y += look.font.label + 5;
    }
    f.y += L.header_bottom;
}

fn buildPage(f: *Flow, p: Page) void {
    header(f, p);
    switch (p) {
        .appearance => themes.build(f),
        .custom => lookspage.build(f),
        .plugins => pluginsui.build(f),
        .agents => setpages.agentsPage(f),
        .phone => setpages.phonePage(f),
        .notifications => setpages.notificationsPage(f),
        .shortcuts => setpages.shortcutsPage(f),
        .system => setpages.systemPage(f),
        .about => setpages.aboutPage(f),
        .general, .tabs => {
            cards(f, p, false);
            if (advanced(f, p)) cards(f, p, true);
        },
    }
}

/// A control whose `needs` key is off is dimmed and ignores clicks.
fn updateEnabled() void {
    for (model.items, 0..) |it, i| {
        const c = ctl[i] orelse continue;
        if (it.needs.len == 0) continue;
        const on = valueIs(it.needs, "true");
        if (ctl_inner[i]) |inner| {
            inner.msgSend(void, "setEnabled:", .{on});
            c.msgSend(void, "setAlphaValue:", .{if (on) @as(f64, 1) else 0.5});
        } else setctl.setEnabled(c, on);
    }
}

fn clearRefs() void {
    ctl = @splat(null);
    ctl_inner = @splat(null);
    slider_label = @splat(null);
    row_y = @splat(-1);
    themes.pageGone();
    setpages.pageGone();
}

fn detailFrame() u.Rect {
    const top: f64 = if (narrow()) L.list_pad + L.field_h else 0;
    return .{ .x = listW(), .y = top, .w = base.w - listW(), .h = base.h - top };
}

/// Builds the page in front, or the search results, and keeps the scroll position when `keep`.
fn rebuild(keep: bool) void {
    const w = win orelse return;
    applog.debug("settings", "build page={s} live_controls={d}", .{ @tagName(current), setctl.live() });
    var fb: [160]u8 = undefined;
    const focus = setctl.focusedName(w, &fb);
    const on_page = focus.len > 0 and !std.mem.eql(u8, focus, search_name);
    var old_y: f64 = 0;
    if (scroll) |sv| {
        old_y = sv.getProperty(objc.Object, "contentView").getProperty(u.Rect, "bounds").y;
        // The keyboard must not stay in a view that goes.
        if (on_page) _ = w.msgSend(bool, "makeFirstResponder:", .{@as(?*anyopaque, null)});
        sv.msgSend(void, "removeFromSuperview", .{});
    }
    // The old page is freed now: no control of it may stay referenced.
    clearRefs();
    const d = detailFrame();
    const sv = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{d}).msgSend(objc.Object, "autorelease", .{});
    u.overlayScroller(sv);
    const doc = flipView(.{ .x = 0, .y = 0, .w = d.w, .h = d.h });
    var f = Flow{ .doc = doc, .x = pad(), .w = d.w - 2 * pad(), .y = L.header_top };
    if (query().len > 0) buildSearch(&f) else buildPage(&f, current);
    doc.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = d.w, .h = @max(f.y + 8, d.h) }});
    sv.msgSend(void, "setDocumentView:", .{doc.value});
    sv.msgSend(void, "setHasVerticalScroller:", .{true});
    sv.msgSend(void, "setDrawsBackground:", .{false});
    sv.msgSend(void, "setAutohidesScrollers:", .{true});
    add(root, sv);
    scroll = sv;
    updateEnabled();
    if (keep) scrollTo(old_y);
    // Tab goes from the search field to the page list, then through the page in reading order.
    search_inner.msgSend(void, "setNextKeyView:", .{list_view.value});
    setctl.linkKeys(list_view, doc);
    closeKeyLoop(doc);
    const to = if (focus_len > 0) focus_buf[0..focus_len] else focus;
    if (on_page or focus_len > 0) _ = setctl.focusNamed(w, doc, to);
    focus_len = 0;
    list_view.msgSend(void, "setNeedsDisplay:", .{true});
    // The page was added above the overlay layer: bring the layer (a dialog, menu or tip) back in front.
    overlay.raiseHost(w);
}

/// `linkKeys` ends at the page list; the search field comes first.
fn closeKeyLoop(doc: objc.Object) void {
    if (setctl.lastKeyView(doc)) |v| v.msgSend(void, "setNextKeyView:", .{search_inner.value}) else list_view.msgSend(void, "setNextKeyView:", .{search_inner.value});
}

/// A page changed its own length (the list of shortcuts was filtered): its controls are linked for Tab again.
pub fn pageHeight(y: f64) void {
    const sv = scroll orelse return;
    const doc = sv.getProperty(objc.Object, "documentView");
    const d = detailFrame();
    doc.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = d.w, .h = @max(y + 8, d.h) }});
    setctl.linkKeys(list_view, doc);
    closeKeyLoop(doc);
}

fn scrollTo(y: f64) void {
    const sv = scroll orelse return;
    const clip = sv.getProperty(objc.Object, "contentView");
    const doc_h = sv.getProperty(objc.Object, "documentView").getProperty(u.Rect, "frame").h;
    const vis = clip.getProperty(u.Rect, "bounds").h;
    clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = 0, .y = std.math.clamp(y, 0, @max(0, doc_h - vis)) }});
    sv.msgSend(void, "reflectScrolledClipView:", .{clip.value});
}

/// The next build gives the keyboard to this control: an arrow key moved a choice to it.
pub fn focusNext(name: []const u8) void {
    focus_len = @min(name.len, focus_buf.len);
    @memcpy(focus_buf[0..focus_len], name[0..focus_len]);
}

var focus_buf: [160]u8 = undefined;
var focus_len: usize = 0;

/// Shows `p` from its top; a search ends.
pub fn select(p: Page) void {
    clearSearch();
    current = p;
    rebuild(false);
    if (p == .system) setpages.permissionsOpened();
}

// Search

const search_name = "Search settings";

fn query() []const u8 {
    return std.mem.trim(u8, query_buf[0..query_len], " ");
}

fn onSearchChange(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = u.utf8(u.obj(note).getProperty(objc.Object, "object").msgSend(objc.Object, "stringValue", .{}));
    query_len = @min(s.len, query_buf.len);
    @memcpy(query_buf[0..query_len], s[0..query_len]);
    u.onMain(null, searchCb);
}

/// In the search field Escape ends the search, Return opens the first result and Down goes to the results.
fn onSearchKey(_: u.Id, _: u.Sel, _: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    if (query().len == 0) return false;
    const name = std.mem.span(u.objc.c.sel_getName(sel));
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        clearSearch();
        u.onMain(null, searchCb);
        return true;
    }
    const down = std.mem.eql(u8, name, "moveDown:");
    if (!down and !std.mem.eql(u8, name, "insertNewline:")) return false;
    var hits: [model.items.len]usize = undefined;
    const list = model.search(query(), &hits);
    if (list.len == 0) return true;
    if (!down) {
        u.onMain(ctxOf(list[0]), openHit);
        return true;
    }
    var nb: [200]u8 = undefined;
    if (win) |w| if (scroll) |sv| {
        _ = setctl.focusNamed(w, sv.getProperty(objc.Object, "documentView"), hitName(&nb, list[0]));
    };
    return true;
}

/// "Notifications, An agent needs you: sound"
fn hitName(buf: []u8, i: usize) []const u8 {
    const it = model.items[i];
    return std.fmt.bufPrint(buf, "{s}, {s}", .{ it.page.title(), it.title }) catch it.title;
}

fn searchCb(_: ?*anyopaque) callconv(.c) void {
    rebuild(false);
}

fn clearSearch() void {
    if (query_len == 0) return;
    query_len = 0;
    search_inner.msgSend(void, "setStringValue:", .{u.str("").value});
}

fn hitPaint(ctx: ?*anyopaque, r: u.Rect, s: setctl.State) void {
    const pal = wnd.palette;
    const it = model.items[idxOfCtx(ctx)];
    if (s.hot) draw.fillRound(r, look.popup.ctlR(), pal.surface_hover, 1);
    const cy = r.y + r.h / 2;
    draw.symbolAt(it.page.symbol(), r.x + 14, cy, 14, look.weight.regular, pal.secondary, 1);
    var x = r.x + 32;
    const pw = draw.textWidth(it.page.title(), look.font.body, .regular);
    draw.textMid(it.page.title(), x, cy, pw + 2, look.font.body, pal.secondary, .regular);
    x += pw + 8;
    draw.symbolAt("chevron.right", x + 3, cy, 9, look.weight.semibold, pal.tertiary, 1);
    x += 14;
    const tw = @min(draw.textWidth(it.title, look.font.body, .medium) + 2, r.x + r.w - x - 8);
    draw.textMid(it.title, x, cy, tw, look.font.body, pal.text, .medium);
    x += tw + 10;
    if (it.note.len > 0 and r.x + r.w - x > 80) draw.textMid(it.note, x, cy, r.x + r.w - x - 8, look.font.caption, pal.secondary, .regular);
}

fn buildSearch(f: *Flow) void {
    const pal = wnd.palette;
    var hits: [model.items.len]usize = undefined;
    const list = model.search(query(), &hits);
    var b: [160]u8 = undefined;
    const t = label(f.doc, if (list.len == 1) "1 setting" else if (list.len == 0) "No settings" else std.fmt.bufPrint(&b, "{d} settings", .{list.len}) catch "", f.x, f.y, f.w, look.font.title2, look.weight.semibold, pal.text);
    t.msgSend(void, "setFont:", .{draw.roundedFont(look.font.title2, look.weight.semibold).value});
    f.y += look.font.title2 + 7;
    _ = label(f.doc, if (list.len == 0) std.fmt.bufPrint(&b, "Nothing matches \u{201C}{s}\u{201D}. Try a shorter word.", .{query()}) catch "Nothing matches." else "Choose one to open its page.", f.x, f.y, f.w, look.font.label, look.weight.regular, pal.secondary);
    f.y += look.font.label + 5 + L.header_bottom;
    for (list) |i| {
        const it = model.items[i];
        var nb: [200]u8 = undefined;
        const name = hitName(&nb, i);
        add(f.doc, setctl.custom(.{ .x = f.x - 4, .y = f.y, .w = f.w + 8, .h = 34 }, name, it.note, .row, false, look.popup.ctlR(), hitPaint, ctxOf(i), cbHit));
        f.y += 36;
    }
}

fn cbHit(ctx: ?*anyopaque, _: f64, _: bool) void {
    // Later: the row that was pressed goes with the results.
    u.onMain(ctx, openHit);
}

/// Opens the page of a search result with its row in view and the keyboard on its control.
fn openHit(ctx: ?*anyopaque) callconv(.c) void {
    const i = idxOfCtx(ctx);
    const it = model.items[i];
    if (it.advanced) adv_open[@backingInt(it.page)] = true;
    setpages.reveal(it.key);
    if (it.page == .appearance) themes.windowClosed(); // the rows are not in the list of all themes
    select(it.page);
    if (row_y[i] >= 0) scrollTo(row_y[i] - detailFrame().h / 3);
    if (win) |w| if (scroll) |sv| {
        _ = setctl.focusNamed(w, sv.getProperty(objc.Object, "documentView"), it.title);
    };
}

// Actions

/// Writes `key = value` (or removes the key), reloads and lets every window follow at once.
pub fn commit(key: []const u8, value: ?[]const u8) void {
    if (value == null) return clearKeys(&.{key});
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const set = config.setKey(gpa, old, key, value) catch return;
    defer gpa.free(set);
    // The older way to follow the system would win over the theme chosen now.
    const fresh = if (std.mem.eql(u8, key, "theme")) config.setKey(gpa, set, "theme-follow-system", null) catch return else set;
    defer if (fresh.ptr != set.ptr) gpa.free(fresh);
    write(p, fresh);
    if (std.mem.eql(u8, key, "sidebar-rows")) wnd.rowsChosen();
    // Only a sidebar key moves the sidebars: any other key leaves them as the user set them.
    if (model.movesSidebar(key)) wnd.applySettings();
    if (model.relaysOut(key)) wnd.relayoutAll();
}

/// Removes several keys in one write, so the windows follow once.
pub fn clearKeys(list: []const []const u8) void {
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    var cur: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(cur);
    var moves = false;
    var rows = false;
    for (list) |k| {
        moves = moves or model.movesSidebar(k);
        rows = rows or std.mem.eql(u8, k, "sidebar-rows");
        // With the key gone an older one would choose the look again.
        var all: [3][]const u8 = .{ k, "", "" };
        const older = model.olderKeys(k);
        @memcpy(all[1..][0..older.len], older);
        for (all[0 .. 1 + older.len]) |one| {
            const next = config.setKey(gpa, cur, one, null) catch return;
            gpa.free(cur);
            cur = next;
        }
    }
    write(p, cur);
    if (rows) wnd.rowsChosen();
    if (moves) wnd.applySettings();
    wnd.relayoutAll();
}

fn write(p: [:0]const u8, text: []const u8) void {
    if (!paths.writeAll(p, text)) {
        u.log("settings: could not write the MeowTerm config", .{});
        if (win) |w| overlay.alert(w, "Could not save the setting", "MeowTerm could not write its config file. Nothing was changed.");
        return;
    }
    runtime.reload();
    updateEnabled();
    if (win != null) queueRebuild();
}

fn cbAction(ctx: ?*anyopaque, _: f64, _: bool) void {
    setpages.action(model.items[idxOfCtx(ctx)].key);
}

fn cbToggle(ctx: ?*anyopaque, v: f64, _: bool) void {
    commit(model.items[idxOfCtx(ctx)].key, if (v > 0.5) "true" else "false");
}

/// A pop-up or segmented control of the table was picked.
fn cbPick(ctx: ?*anyopaque, v: f64, _: bool) void {
    const it = model.items[idxOfCtx(ctx)];
    const p = it.kind.popup;
    const i: usize = @intFromFloat(v);
    if (i >= p.values.len) return;
    commit(it.key, emptyOr(it, p.values[i]));
    // A sound plays when it is picked.
    if (std.mem.endsWith(u8, it.key, "-sound") and i > 0) _ = notify.playSound(p.values[i]);
}

/// An empty value leaves the CLI's own default. When the key has a default of its own the key is written empty, so the
/// choice survives; else it is removed.
fn emptyOr(it: model.Item, v: []const u8) ?[]const u8 {
    var b: [64]u8 = undefined;
    return if (v.len == 0 and model.defaultOf(it.key, &b).len == 0) null else v;
}

fn onText(_: u.Id, _: u.Sel, sender: u.Id) callconv(.c) void {
    const s = u.obj(sender);
    const it = model.items[@intCast(s.getProperty(i64, "tag"))];
    const text = std.mem.trim(u8, u.utf8(s.msgSend(objc.Object, "stringValue", .{})), " \t");
    var vb: [600]u8 = undefined;
    // Leaving a field without a change writes nothing. A build that waited for the end of the editing runs now.
    if (std.mem.eql(u8, text, model.valueOf(&runtime.settings, it.key, &vb))) return queueRebuild();
    force_build = true;
    commit(it.key, emptyOr(it, text));
}

fn cbSlide(ctx: ?*anyopaque, v: f64, final: bool) void {
    const idx = idxOfCtx(ctx);
    const it = model.items[idx];
    const k = it.kind.slider;
    var vb: [32]u8 = undefined;
    const text = model.sliderValue(k, v, &vb);
    if (slider_label[idx]) |l| {
        var tb: [48]u8 = undefined;
        l.msgSend(void, "setStringValue:", .{u.strn(std.fmt.bufPrint(&tb, "{s}{s}", .{ text, k.unit }) catch text).value});
    }
    if (final) commit(it.key, text);
}

fn cbChooseFolder(_: ?*anyopaque, _: f64, _: bool) void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{false});
    dlg.msgSend(void, "setCanChooseDirectories:", .{true});
    dlg.msgSend(void, "setCanCreateDirectories:", .{true});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    dlg.msgSend(void, "setPrompt:", .{u.str("Choose").value});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url == null) return;
    commit("default-folder", u.utf8(u.obj(url).getProperty(objc.Object, "path")));
}

/// About's Restore all settings, after its question.
pub fn restoreAll(_: ?*anyopaque) void {
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = model.restoreDefaults(gpa, old) catch return;
    defer gpa.free(fresh);
    write(p, fresh);
    zoom.reset();
    wnd.rowsChosen();
    wnd.applySettings();
    wnd.relayoutAll();
}

// The window

/// Opens Settings > Agents with `p`'s row open (a click on its ring or chip).
pub fn showAgent(p: agents.Provider) void {
    setpages.openAgent(p);
    show(.agents);
}

/// The extra logins changed: the pages that show them are built again.
pub fn accountsChanged() void {
    const p = shownPage() orelse return;
    if (p == .agents or p == .plugins) queueRebuild();
}

pub fn updatesChanged() void {
    setpages.updatesChanged();
}

/// A skill was installed or removed.
pub fn refreshInfo() void {
    if (shownPage() == .agents) queueRebuild();
}

/// The app came to the front.
pub fn permissionsActivated() void {
    setpages.permissionsActivated();
}

/// Several asks in one turn of the run loop build the page once.
var rebuild_queued = false;
/// Return in a field: the page is built although the field still has the keyboard.
var force_build = false;

pub fn queueRebuild() void {
    if (rebuild_queued) return;
    rebuild_queued = true;
    u.onMain(null, rebuildCb);
}

fn rebuildCb(_: ?*anyopaque) callconv(.c) void {
    rebuild_queued = false;
    const w = win orelse return;
    if (!w.getProperty(bool, "isVisible")) return;
    // Text being typed is not thrown away: the page is built when the editing ends (`onText`).
    if (!force_build and setctl.editing(w, search_inner)) return;
    // A menu, or a control that is being pressed, would lose its page and with it the choice.
    if (overlay.menuOpen(w) or u.cls("NSEvent").msgSend(u64, "pressedMouseButtons", .{}) != 0) {
        rebuild_queued = true;
        return u.onMainAfter(50, null, rebuildCb);
    }
    force_build = false;
    rebuild(true);
}

/// The palette changed: colours are baked into the cards, so the page is built again after the call that changed it.
pub fn refresh() void {
    const w = win orelse return;
    const pal = wnd.palette;
    const ap = u.cls("NSAppearance").msgSend(objc.Object, "appearanceNamed:", .{u.str(if (pal.is_light) "NSAppearanceNameAqua" else "NSAppearanceNameDarkAqua").value});
    w.msgSend(void, "setAppearance:", .{ap.value});
    w.msgSend(void, "setBackgroundColor:", .{draw.col(pal.background, 1).value});
    list_view.msgSend(void, "setNeedsDisplay:", .{true});
    search_inner.msgSend(void, "setTextColor:", .{draw.col(pal.text, 1).value});
    search_wrap.msgSend(void, "setNeedsDisplay:", .{true});
    themes.refresh();
    if (built_for) |b| if (std.meta.eql(b, pal.background)) return;
    built_for = pal.background;
    queueRebuild();
}

/// The window at the interface size, never larger than its screen.
/// `fit` sizes the window itself: that is not the user dragging an edge.
var fitting = false;

fn fit() void {
    const w = win orelse return;
    const screen = w.getProperty(u.Id, "screen");
    if (screen != null) {
        const vis = u.obj(screen).getProperty(u.Rect, "visibleFrame");
        base.w = @min(wanted.w, @max(L.min_w, @floor(vis.w / look.scale)));
        base.h = @min(wanted.h, @max(L.min_h, @floor((vis.h - 32) / look.scale)));
    }
    w.msgSend(void, "setContentMinSize:", .{u.Size{ .w = L.min_w * look.scale, .h = L.min_h * look.scale }});
    fitting = true;
    defer fitting = false;
    zoom.fitWindow(w, base.w, base.h);
    if (screen != null) {
        // A window that grew stays on the screen.
        const vis = u.obj(screen).getProperty(u.Rect, "visibleFrame");
        const f = w.getProperty(u.Rect, "frame");
        const x = @max(vis.x, @min(f.x, vis.x + vis.w - f.w));
        const y = @min(@max(f.y, vis.y), vis.y + vis.h - f.h);
        if (x != f.x or y != f.y) w.msgSend(void, "setFrameOrigin:", .{u.Point{ .x = x, .y = y }});
    }
    layout();
}

fn layout() void {
    const w = win orelse return;
    list_view.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = listW(), .h = base.h }});
    const x: f64 = if (narrow()) listW() + pad() else L.list_pad;
    const sw = if (narrow()) base.w - listW() - 2 * pad() else L.list_w - 2 * L.list_pad;
    search_wrap.msgSend(void, "setFrame:", .{u.Rect{ .x = x, .y = L.list_pad, .w = sw, .h = L.field_h }});
    const inner = search_inner.getProperty(u.Rect, "frame");
    search_inner.msgSend(void, "setFrame:", .{u.Rect{ .x = inner.x, .y = inner.y, .w = sw - 16, .h = inner.h }});
    // Menus, dialogs and tips draw themselves at the interface size, so their layer has the window's real size: without this
    // they would be scaled twice.
    if (overlay.hostFor(w)) |h| {
        h.view.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = base.w, .h = base.h }});
        h.view.msgSend(void, "setBoundsSize:", .{u.Size{ .w = base.w * look.scale, .h = base.h * look.scale }});
    }
}

/// The interface size changed: the window follows and its page is laid out again.
pub fn rezoom() void {
    if (win == null) return;
    fit();
    queueRebuild();
}

fn windowDidResize(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = win orelse return;
    if (fitting) return;
    const size = w.getProperty(objc.Object, "contentView").getProperty(u.Rect, "frame");
    const next = u.Size{ .w = @round(size.w / look.scale), .h = @round(size.h / look.scale) };
    if (next.w == base.w and next.h == base.h) return;
    base = next;
    wanted = next;
    root.msgSend(void, "setBoundsSize:", .{base});
    layout();
    rebuild(true);
}

fn windowWillClose(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (win) |w| overlay.forget(w);
    themes.windowClosed();
}

/// A label centred across the title bar, in the system's title font.
fn centredTitle(w: objc.Object, text: [:0]const u8) void {
    const close = w.msgSend(u.Id, "standardWindowButton:", .{@as(u64, 0)});
    if (close == null) return;
    const bar = u.obj(close).getProperty(u.Id, "superview");
    if (bar == null) return;
    const bb = u.obj(bar).getProperty(u.Rect, "bounds");
    const f = u.cls("NSTextField").msgSend(objc.Object, "labelWithString:", .{u.str(text).value});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "titleBarFontOfSize:", .{@as(f64, 0)}).value});
    f.msgSend(void, "sizeToFit", .{});
    // Its own width only, so it never covers the traffic lights; it stays centred as the bar resizes.
    const fr = f.getProperty(u.Rect, "frame");
    f.msgSend(void, "setFrame:", .{u.Rect{ .x = @floor((bb.w - fr.w) / 2), .y = @floor((bb.h - fr.h) / 2), .w = fr.w, .h = fr.h }});
    f.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 4 | 8 | 32)});
    add(u.obj(bar), f);
}

fn makeWindow() void {
    const frame = u.Rect{ .x = 0, .y = 0, .w = base.w, .h = base.h };
    // titled, closable, miniaturizable, resizable
    const w = u.cls("NSWindow").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 | 2 | 4 | 8), @as(u64, 2), false });
    w.msgSend(void, "setTitle:", .{u.str("Settings").value});
    // The title is centred: the system's own is hidden and a label takes its place.
    w.msgSend(void, "setTitleVisibility:", .{@as(i64, 1)});
    centredTitle(w, "Settings");
    w.msgSend(void, "setReleasedWhenClosed:", .{false});
    // Tab follows the reading order that `rebuild` links.
    w.msgSend(void, "setAutorecalculatesKeyViewLoop:", .{false});
    root = flipView(frame);
    root.msgSend(void, "setAutoresizesSubviews:", .{false});
    w.msgSend(void, "setContentView:", .{root.value});
    list_view = list_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    // mouseEnteredAndExited, mouseMoved, activeAlways, inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), list_view.value, @as(?*anyopaque, null) });
    list_view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    add(root, list_view);
    overlay.registerTooltip(list_view, listTip);
    search_wrap = setctl.field(.{ .x = L.list_pad, .y = L.list_pad, .w = L.list_w - 2 * L.list_pad, .h = L.field_h }, search_name, "", "Search", &search_inner);
    search_inner.msgSend(void, "setDelegate:", .{delegate.value});
    add(root, search_wrap);
    win = w;
    w.msgSend(void, "setDelegate:", .{delegate.value});
}

/// Opens the settings window, or brings it forward. `page` null keeps the page that was open.
pub fn show(page: ?Page) void {
    defineClasses();
    const fresh = win == null;
    if (fresh) makeWindow();
    const w = win.?;
    setpages.opening();
    u.activate();
    if (fresh or !w.getProperty(bool, "isVisible")) fit();
    if (fresh) w.msgSend(void, "center", .{});
    refresh();
    select(page orelse current);
    w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    if (fresh) _ = w.msgSend(bool, "makeFirstResponder:", .{list_view.value});
}
