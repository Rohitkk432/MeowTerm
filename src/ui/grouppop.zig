//! The group editing popover (M6, after the reference design's TabGroupViews.swift `TabGroupPopup`): 250 points wide, a name
//! field ("Name this group"), the eight colour dots (each with its colour's name as a tooltip), the icon row
//! (an emoji field, 😀, Image…, None), an image link with Fetch, then New tab in group, Ungroup and Close
//! group with its tab count. Every well, chip and row is drawn here in MeowTerm's look; only the text fields
//! are system views, with no bezel, so the text can be typed. The name is applied as it is typed. Return and
//! Escape close it. It hangs by the group's header in the sidebar.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const ws = @import("../model/workspace.zig");
const wnd = @import("window.zig");
const commands = @import("commands.zig");
const overlay = @import("overlay.zig");
const lay = @import("overlay_layout.zig");
const groupimage = @import("groupimage.zig");
const groupicon = @import("../model/groupicon.zig");
const Win = wnd.Win;
const G = look.group_popup;
const gpa = std.heap.c_allocator;

const gap: f64 = look.space.md;
const chip_gap: f64 = look.space.sm;
/// The icon row: 😀, Image…, None and the emoji field take what is left.
const emoji_chip_w: f64 = look.group_popup.emoji_chip_w;
const image_chip_w: f64 = look.group_popup.image_chip_w;
const none_chip_w: f64 = look.group_popup.none_chip_w;
const fetch_chip_w: f64 = look.group_popup.fetch_chip_w;

/// What the pointer can be over.
const Hit = enum(u8) { none, swatch0, swatch1, swatch2, swatch3, swatch4, swatch5, swatch6, swatch7, emoji_chip, image_chip, none_chip, fetch_chip, row_new, row_ungroup, row_close };

const color_names = [8][]const u8{ "Blue", "Teal", "Green", "Sand", "Orange", "Rose", "Violet", "Grey" };

var pop_win: ?*Win = null;
var pop_gid: ws.Id = 0;
var view: objc.Object = undefined;
var name_field: objc.Object = undefined;
var icon_field: objc.Object = undefined;
var link_field: objc.Object = undefined;
var delegate: ?objc.Object = null;
var view_class: ?objc.Class = null;
var hot: Hit = .none;
/// The field being edited, for the accent ring (null when none).
var focus: ?objc.Object = null;

/// Where everything sits, in the popover's own (flipped) coordinates.
const Layout = struct {
    name: u.Rect,
    swatch_y: f64,
    emoji_well: u.Rect,
    emoji_chip: u.Rect,
    image_chip: u.Rect,
    none_chip: u.Rect,
    link_well: u.Rect,
    fetch_chip: u.Rect,
    rule_y: f64,
    rows: [3]u.Rect,
    h: f64,
};

fn layout() Layout {
    const x = look.space.xl;
    const inner = G.w - 2 * x;
    var l: Layout = undefined;
    var y: f64 = look.space.xl;
    l.name = .{ .x = x, .y = y, .w = inner, .h = G.field_h };
    y += G.field_h + gap;
    l.swatch_y = y;
    y += G.row_h + gap;
    const chips = emoji_chip_w + image_chip_w + none_chip_w + 3 * chip_gap;
    l.emoji_well = .{ .x = x, .y = y, .w = inner - chips, .h = G.field_h };
    var cx = x + l.emoji_well.w + chip_gap;
    l.emoji_chip = .{ .x = cx, .y = y, .w = emoji_chip_w, .h = G.field_h };
    cx += emoji_chip_w + chip_gap;
    l.image_chip = .{ .x = cx, .y = y, .w = image_chip_w, .h = G.field_h };
    cx += image_chip_w + chip_gap;
    l.none_chip = .{ .x = cx, .y = y, .w = none_chip_w, .h = G.field_h };
    y += G.field_h + gap;
    l.link_well = .{ .x = x, .y = y, .w = inner - fetch_chip_w - chip_gap, .h = G.field_h };
    l.fetch_chip = .{ .x = x + inner - fetch_chip_w, .y = y, .w = fetch_chip_w, .h = G.field_h };
    y += G.field_h + gap;
    l.rule_y = y;
    y += 1 + gap;
    for (&l.rows) |*r| {
        r.* = .{ .x = x, .y = y, .w = inner, .h = G.row_h };
        y += G.row_h;
    }
    l.h = y + look.space.xl - gap;
    return l;
}

fn swatchX(i: usize) f64 {
    return look.space.xl + @as(f64, @floatFromInt(i)) * (G.swatch + look.space.md + look.space.xxs);
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(p: u.Point) Hit {
    const l = layout();
    if (p.y >= l.swatch_y and p.y < l.swatch_y + G.row_h) {
        for (0..8) |i| if (p.x >= swatchX(i) - 2 and p.x < swatchX(i) + G.swatch + 2) return @enumFromInt(@intFromEnum(Hit.swatch0) + i);
    }
    if (inRect(l.emoji_chip, p)) return .emoji_chip;
    if (inRect(l.image_chip, p)) return .image_chip;
    if (inRect(l.none_chip, p)) return .none_chip;
    if (inRect(l.fetch_chip, p)) return .fetch_chip;
    if (inRect(l.rows[0], p)) return .row_new;
    if (inRect(l.rows[1], p)) return .row_ungroup;
    if (inRect(l.rows[2], p)) return .row_close;
    return .none;
}

fn tabCount(w: *Win, gid: ws.Id) usize {
    var tabs: std.ArrayList(ws.Id) = .empty;
    defer tabs.deinit(gpa);
    w.model.groupTabIds(gid, &tabs) catch return 0;
    return tabs.items.len;
}

// Drawing

fn well(r: u.Rect, focused: bool) void {
    const p = wnd.palette;
    draw.fillRound(r, look.radius.control, p.background, 1);
    if (focused) draw.strokeRound(r, look.radius.control, p.accent, 0.6, look.stroke.hairline) else draw.strokeRound(r, look.radius.control, p.text, look.alpha.border, look.stroke.hairline);
}

fn chip(r: u.Rect, title: []const u8, on: bool, enabled: bool) void {
    const p = wnd.palette;
    draw.fillRound(r, look.radius.control, if (on and enabled) p.surface_hover else p.surface, 1);
    const tw = draw.textWidth(title, look.z(look.font.label), .regular);
    draw.textMid(title, r.x + @max(0, (r.w - tw) / 2), r.y + r.h / 2, @min(tw + 2, r.w), look.z(look.font.label), if (enabled) p.text else p.tertiary, .regular);
}

fn isFocus(f: objc.Object) bool {
    return if (focus) |c| c.value == f.value else false;
}

fn viewDraw(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = pop_win orelse return;
    const g = w.model.group(pop_gid) orelse return;
    const p = wnd.palette;
    const l = layout();
    well(l.name, isFocus(name_field));
    for (0..8) |i| {
        const cx = swatchX(i) + G.swatch / 2;
        draw.fillDot(cx, l.swatch_y + G.row_h / 2, G.swatch, p.group[i]);
        if (g.color == i) draw.strokeDot(cx, l.swatch_y + G.row_h / 2, G.swatch + 2 * G.ring, p.group[i], 1, look.stroke.emphasis);
    }
    well(l.emoji_well, isFocus(icon_field));
    chip(l.emoji_chip, "\u{1F600}", hot == .emoji_chip, true);
    chip(l.image_chip, "Image\u{2026}", hot == .image_chip, true);
    chip(l.none_chip, "None", hot == .none_chip, g.icon != null);
    well(l.link_well, isFocus(link_field));
    const link_empty = u.utf8(link_field.msgSend(objc.Object, "stringValue", .{})).len == 0;
    chip(l.fetch_chip, "Fetch", hot == .fetch_chip, !link_empty);
    draw.fillRect(.{ .x = look.space.xl, .y = l.rule_y, .w = G.w - 2 * look.space.xl, .h = 1 }, p.text, look.alpha.border);
    const titles = [3][]const u8{ "New tab in group", "Ungroup", "Close group" };
    const hots = [3]Hit{ .row_new, .row_ungroup, .row_close };
    var nb: [24]u8 = undefined;
    const n = tabCount(w, pop_gid);
    const detail = std.fmt.bufPrint(&nb, "{d} {s}", .{ n, if (n == 1) "tab" else "tabs" }) catch "";
    for (l.rows, 0..) |r, i| {
        if (hot == hots[i]) draw.fillRound(r, look.radius.chip, p.surface_hover, 1);
        const col = if (i == 2) p.danger else p.text;
        draw.textMid(titles[i], r.x + look.space.md, r.y + r.h / 2, r.w / 2, look.z(look.font.body), col, .regular);
        if (i == 2) {
            const dw = draw.textWidth(detail, look.z(look.font.label), .regular);
            draw.textMid(detail, r.x + r.w - look.space.md - dw, r.y + r.h / 2, dw + 2, look.z(look.font.label), p.tertiary, .regular);
        }
    }
}

fn redraw() void {
    view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn point(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn viewMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(point(self, ev));
    if (h != hot) {
        hot = h;
        redraw();
    }
}

fn viewExited(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (hot != .none) {
        hot = .none;
        redraw();
    }
}

fn viewTip(_: u.Id, p: u.Point) ?[]const u8 {
    const h = hitAt(p);
    const n = @intFromEnum(h);
    if (n >= @intFromEnum(Hit.swatch0) and n <= @intFromEnum(Hit.swatch7)) return color_names[n - @intFromEnum(Hit.swatch0)];
    return if (h == .emoji_chip) "Emoji & Symbols" else null;
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn closed(ctx: ?*anyopaque) void {
    const content = objc.Object.fromId(ctx);
    overlay.unregisterTooltip(content);
    // Ends the +1 of `show`. Autoreleased, not released: this runs inside a click handler of the view itself, and the
    // panel still holds the content while it fades. The fields went with it (`show` released its +1 of each).
    _ = content.msgSend(objc.Object, "autorelease", .{});
}

fn close() void {
    if (pop_win) |w| overlay.closePopover(w.ns);
}

// Actions

fn setIcon(text: ?[]const u8) void {
    const w = pop_win orelse return;
    w.model.setGroupIcon(pop_gid, text) catch return;
    wnd.changed(w);
    redraw();
}

fn onFetch() void {
    const w = pop_win orelse return;
    const url = std.mem.trim(u8, u.utf8(link_field.msgSend(objc.Object, "stringValue", .{})), " \t\r\n");
    if (url.len == 0) return;
    groupimage.fetchLink(w, pop_gid, url);
}

fn onEmoji() void {
    const win = icon_field.getProperty(u.Id, "window");
    if (win != null) _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{icon_field.value});
    u.app().msgSend(void, "orderFrontCharacterPalette:", .{@as(?*anyopaque, null)});
}

fn viewDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = pop_win orelse return;
    const h = hitAt(point(self, ev));
    const n = @intFromEnum(h);
    if (n >= @intFromEnum(Hit.swatch0) and n <= @intFromEnum(Hit.swatch7)) {
        w.model.setGroupColor(pop_gid, @intCast(n - @intFromEnum(Hit.swatch0)));
        wnd.changed(w);
        return redraw();
    }
    switch (h) {
        .emoji_chip => onEmoji(),
        .image_chip => {
            const gid = pop_gid;
            close();
            groupimage.chooseFile(w, gid);
        },
        .none_chip => {
            icon_field.msgSend(void, "setStringValue:", .{u.str("").value});
            setIcon(null);
        },
        .fetch_chip => onFetch(),
        .row_new => {
            close();
            commands.newTabInGroup(w, pop_gid);
        },
        .row_ungroup => {
            close();
            w.model.ungroup(pop_gid) catch return;
            wnd.changed(w);
        },
        .row_close => {
            const gid = pop_gid;
            close();
            commands.closeGroupUser(w, gid);
        },
        .none => {},
        else => {},
    }
}

/// Escape closes it (the fields send their own Escape through `fieldCommand`).
fn viewKey(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) close();
}

// The text fields

fn fieldCommand(_: u.Id, _: u.Sel, control: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const name = std.mem.span(objc.c.sel_getName(sel));
    const enter = std.mem.eql(u8, name, "insertNewline:");
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        close();
        return true;
    }
    if (!enter) return false;
    // Return in the link field fetches; in the others it closes.
    if (control == link_field.value) onFetch() else close();
    return true;
}

fn fieldBegan(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    focus = objc.Object.fromId(u.obj(note).getProperty(u.Id, "object"));
    redraw();
}

fn fieldEnded(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    focus = null;
    redraw();
}

/// The last character typed or picked is the icon.
fn lastCharacter(s: objc.Object) objc.Object {
    const n = s.getProperty(u64, "length");
    const r = s.msgSend(u.Range, "rangeOfComposedCharacterSequenceAtIndex:", .{n - 1});
    return s.msgSend(objc.Object, "substringWithRange:", .{r});
}

fn fieldChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const w = pop_win orelse return;
    const obj = u.obj(note).getProperty(u.Id, "object");
    if (obj == name_field.value) {
        // The name applies as it is typed; an empty name keeps the old one.
        w.model.renameGroup(pop_gid, u.utf8(name_field.msgSend(objc.Object, "stringValue", .{}))) catch return;
        wnd.changed(w);
    } else if (obj == icon_field.value) {
        const s = icon_field.msgSend(objc.Object, "stringValue", .{});
        if (s.getProperty(u64, "length") == 0) return;
        const last = lastCharacter(s);
        icon_field.msgSend(void, "setStringValue:", .{last.value});
        setIcon(u.utf8(last));
    } else redraw();
}

fn makeField(text: []const u8, prompt: [:0]const u8, well_rect: u.Rect) objc.Object {
    const p = wnd.palette;
    const pad = look.space.md;
    const fh: f64 = 18;
    const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = well_rect.x + pad, .y = well_rect.y + (well_rect.h - fh) / 2, .w = well_rect.w - 2 * pad, .h = fh }});
    f.msgSend(void, "setStringValue:", .{u.strn(text).value});
    f.msgSend(void, "setBordered:", .{false});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{look.z(look.font.body)}).value});
    f.msgSend(void, "setTextColor:", .{draw.col(p.text, 1).value});
    f.msgSend(void, "setDelegate:", .{delegate.?.value});
    // The prompt in the tertiary colour, as the reference design's (`prompt: Text(...).foregroundStyle(Theme.tertiary)`).
    const attrs = u.cls("NSDictionary").msgSend(objc.Object, "dictionaryWithObject:forKey:", .{ draw.col(p.tertiary, 1).value, u.str("NSColor").value });
    const ph = u.cls("NSAttributedString").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithString:attributes:", .{ u.str(prompt).value, attrs.value });
    f.getProperty(objc.Object, "cell").msgSend(void, "setPlaceholderAttributedString:", .{ph.value});
    return f;
}

/// Opens the popover for group `gid`, hanging from `rect` (the header's row) in the sidebar view.
pub fn show(w: *Win, gid: ws.Id, rect: u.Rect) void {
    const g = w.model.group(gid) orelse return;
    close();
    pop_win = w;
    pop_gid = gid;
    hot = .none;
    focus = null;
    if (delegate == null) {
        delegate = u.defineClass("NSObject", "MTGroupPop", null, .{
            .{ "control:textView:doCommandBySelector:", fieldCommand },
            .{ "controlTextDidBeginEditing:", fieldBegan },
            .{ "controlTextDidEndEditing:", fieldEnded },
            .{ "controlTextDidChange:", fieldChanged },
        }, null).msgSend(objc.Object, "new", .{});
        view_class = u.defineClass("NSView", "MTGroupPopView", null, .{
            .{ "isFlipped", yes },
            .{ "drawRect:", viewDraw },
            .{ "mouseDown:", viewDown },
            .{ "mouseMoved:", viewMoved },
            .{ "mouseExited:", viewExited },
            .{ "keyDown:", viewKey },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
    }
    const l = layout();
    const content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = G.w, .h = l.h }});
    view = content;
    name_field = makeField(g.name, "Name this group", l.name);
    const emoji: []const u8 = if (g.icon) |ic| (if (groupicon.isImage(ic)) "" else ic) else "";
    icon_field = makeField(emoji, "Emoji", l.emoji_well);
    link_field = makeField("", "Image link (https://\u{2026})", l.link_well);
    content.msgSend(void, "addSubview:", .{name_field.value});
    content.msgSend(void, "addSubview:", .{icon_field.value});
    content.msgSend(void, "addSubview:", .{link_field.value});
    // The content owns the three fields now; the globals stay valid while the content lives.
    name_field.msgSend(void, "release", .{});
    icon_field.msgSend(void, "release", .{});
    link_field.msgSend(void, "release", .{});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), content.value, @as(?*anyopaque, null) });
    content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    // The host is looked up first: a failure here has nothing registered to undo.
    const hh = overlay.hostFor(w.ns) orelse {
        _ = content.msgSend(objc.Object, "autorelease", .{});
        return;
    };
    overlay.registerUndoableTooltip(content, viewTip);
    // The kit draws the panel.
    const anchor = overlay.rectToHost(hh, w.side, rect);
    const r = lay.popoverRect(.{ .x = anchor.x, .y = anchor.y, .w = anchor.w, .h = anchor.h }, G.w, l.h, overlay.hostBounds(hh), false);
    // The content is the context: a popover replaced by the next `show` closes this one first, and its callback runs while `view` still is the old content (`show` calls `close` first), so it works on `ctx`, not on `view`.
    if (!overlay.showPopover(w.ns, content, r, false, content.value, closed)) closed(content.value);
}
