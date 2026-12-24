//! The group editing popover: a name field, the eight colour dots, the icon row (an emoji field, the emoji picker, Image,
//! None), an image link with Fetch, then New tab in group, Ungroup and Close group with its tab count. Everything is drawn
//! here; only the text fields are system views, with no bezel, so the text can be typed. The name is applied as it is typed.
//! Tab walks every control, the arrow keys pick a colour, Return and Escape close it. It hangs by the group's header.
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
const a11y = @import("a11y.zig");
const Win = wnd.Win;
const G = look.group_popup;
const gpa = std.heap.c_allocator;

const z = look.z;

/// Where Tab stops, in order. The colours are one stop; Left and Right pick inside it.
const Stop = enum { name, colors, icon, emoji, image, none, link, fetch, new, ungroup, close };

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
/// The control the keyboard is on; null after a click.
var stop: ?Stop = null;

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
    const x = z(look.space.xl);
    const field_h = z(G.field_h);
    const row_h = z(G.row_h);
    const gap = z(look.space.md);
    const chip_gap = z(look.space.sm);
    const emoji_chip_w = z(G.emoji_chip_w);
    const image_chip_w = z(G.image_chip_w);
    const none_chip_w = z(G.none_chip_w);
    const fetch_chip_w = z(G.fetch_chip_w);
    const inner = z(G.w) - 2 * x;
    var l: Layout = undefined;
    var y: f64 = x;
    l.name = .{ .x = x, .y = y, .w = inner, .h = field_h };
    y += field_h + gap;
    l.swatch_y = y;
    y += row_h + gap;
    const chips = emoji_chip_w + image_chip_w + none_chip_w + 3 * chip_gap;
    l.emoji_well = .{ .x = x, .y = y, .w = inner - chips, .h = field_h };
    var cx = x + l.emoji_well.w + chip_gap;
    l.emoji_chip = .{ .x = cx, .y = y, .w = emoji_chip_w, .h = field_h };
    cx += emoji_chip_w + chip_gap;
    l.image_chip = .{ .x = cx, .y = y, .w = image_chip_w, .h = field_h };
    cx += image_chip_w + chip_gap;
    l.none_chip = .{ .x = cx, .y = y, .w = none_chip_w, .h = field_h };
    y += field_h + gap;
    l.link_well = .{ .x = x, .y = y, .w = inner - fetch_chip_w - chip_gap, .h = field_h };
    l.fetch_chip = .{ .x = x + inner - fetch_chip_w, .y = y, .w = fetch_chip_w, .h = field_h };
    y += field_h + gap;
    l.rule_y = y;
    y += 1 + gap;
    for (&l.rows) |*r| {
        r.* = .{ .x = x, .y = y, .w = inner, .h = row_h };
        y += row_h;
    }
    l.h = y + x - gap;
    return l;
}

fn swatchX(i: usize) f64 {
    return z(look.space.xl) + @as(f64, @floatFromInt(i)) * z(G.swatch + look.space.md + look.space.xxs);
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(p: u.Point) Hit {
    const l = layout();
    if (p.y >= l.swatch_y and p.y < l.swatch_y + z(G.row_h)) {
        for (0..8) |i| if (p.x >= swatchX(i) - 2 and p.x < swatchX(i) + z(G.swatch) + 2) return @fromBackingInt(@intCast(@backingInt(Hit.swatch0) + i));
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
    draw.fillRound(r, z(look.radius.control), p.background, 1);
    if (focused) draw.strokeRound(r, z(look.radius.control), p.accent, 0.6, look.stroke.hairline) else draw.strokeRound(r, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
}

fn chip(r: u.Rect, title: []const u8, on: bool, enabled: bool) void {
    const p = wnd.palette;
    draw.fillRound(r, z(look.radius.control), if (on and enabled) p.surface_hover else p.surface, 1);
    const tw = draw.textWidth(title, z(look.font.label), .regular);
    draw.textMid(title, r.x + @max(0, (r.w - tw) / 2), r.y + r.h / 2, @min(tw + 2, r.w), z(look.font.label), if (enabled) p.text else p.tertiary, .regular);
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
        const cx = swatchX(i) + z(G.swatch) / 2;
        draw.fillDot(cx, l.swatch_y + z(G.row_h) / 2, z(G.swatch), p.group[i]);
        if (g.color == i) draw.strokeDot(cx, l.swatch_y + z(G.row_h) / 2, z(G.swatch) + 2 * z(G.ring), p.group[i], 1, look.stroke.emphasis);
    }
    well(l.emoji_well, isFocus(icon_field));
    chip(l.emoji_chip, "\u{1F600}", hot == .emoji_chip, true);
    chip(l.image_chip, "Image\u{2026}", hot == .image_chip, true);
    chip(l.none_chip, "None", hot == .none_chip, g.icon != null);
    well(l.link_well, isFocus(link_field));
    const link_empty = u.utf8(link_field.msgSend(objc.Object, "stringValue", .{})).len == 0;
    chip(l.fetch_chip, "Fetch", hot == .fetch_chip, !link_empty);
    draw.fillRect(.{ .x = z(look.space.xl), .y = l.rule_y, .w = z(G.w) - 2 * z(look.space.xl), .h = 1 }, p.text, look.alpha.border);
    const titles = [3][]const u8{ "New tab in group", "Ungroup", "Close group" };
    const hots = [3]Hit{ .row_new, .row_ungroup, .row_close };
    var nb: [24]u8 = undefined;
    const n = tabCount(w, pop_gid);
    const detail = std.fmt.bufPrint(&nb, "{d} {s}", .{ n, if (n == 1) "tab" else "tabs" }) catch "";
    for (l.rows, 0..) |r, i| {
        if (hot == hots[i]) draw.fillRound(r, z(look.radius.chip), p.surface_hover, 1);
        const col = if (i == 2) p.danger else p.text;
        draw.textMid(titles[i], r.x + z(look.space.md), r.y + r.h / 2, r.w / 2, z(look.font.body), col, .regular);
        if (i == 2) {
            const dw = draw.textWidth(detail, z(look.font.label), .regular);
            draw.textMid(detail, r.x + r.w - z(look.space.md) - dw, r.y + r.h / 2, dw + 2, z(look.font.label), p.tertiary, .regular);
        }
    }
    if (stop) |st| if (fieldOf(st) == null) draw.focusRing(stopRect(l, st), z(look.radius.control), p);
}

/// The box of a stop, for the ring and VoiceOver.
fn stopRect(l: Layout, st: Stop) u.Rect {
    return switch (st) {
        .name => l.name,
        .colors => .{ .x = swatchX(0) - z(4), .y = l.swatch_y, .w = swatchX(7) + z(G.swatch) - swatchX(0) + z(8), .h = z(G.row_h) },
        .icon => l.emoji_well,
        .emoji => l.emoji_chip,
        .image => l.image_chip,
        .none => l.none_chip,
        .link => l.link_well,
        .fetch => l.fetch_chip,
        .new => l.rows[0],
        .ungroup => l.rows[1],
        .close => l.rows[2],
    };
}

fn stopHit(st: Stop) Hit {
    return switch (st) {
        .name, .colors, .icon, .link => .none,
        .emoji => .emoji_chip,
        .image => .image_chip,
        .none => .none_chip,
        .fetch => .fetch_chip,
        .new => .row_new,
        .ungroup => .row_ungroup,
        .close => .row_close,
    };
}

fn stopLabel(st: Stop) []const u8 {
    return switch (st) {
        .name => "Group name",
        .colors => "Colour",
        .icon => "Icon",
        .emoji => "Pick an emoji",
        .image => "Choose an image",
        .none => "No icon",
        .link => "Image link",
        .fetch => "Fetch the image",
        .new => "New tab in group",
        .ungroup => "Ungroup",
        .close => "Close group",
    };
}

fn usable(st: Stop) bool {
    const w = pop_win orelse return false;
    const g = w.model.group(pop_gid) orelse return false;
    return switch (st) {
        .none => g.icon != null,
        .fetch => u.utf8(link_field.msgSend(objc.Object, "stringValue", .{})).len > 0,
        else => true,
    };
}

fn fieldOf(st: Stop) ?objc.Object {
    return switch (st) {
        .name => name_field,
        .icon => icon_field,
        .link => link_field,
        else => null,
    };
}

/// Moves the keyboard to the next control, or the one before.
fn moveStop(from: Stop, back: bool) void {
    const w = pop_win orelse return;
    const n = @typeInfo(Stop).@"enum".field_names.len;
    var i: usize = @backingInt(from);
    while (true) {
        i = if (back) (i + n - 1) % n else (i + 1) % n;
        if (usable(@fromBackingInt(@intCast(i)))) break;
    }
    const st: Stop = @fromBackingInt(@intCast(i));
    stop = st;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{(fieldOf(st) orelse view).value});
    if (fieldOf(st) == null) a11y.announce(w.ns, if (st == .colors) colorWords() else stopLabel(st), true);
    redraw();
}

var color_buf: [40]u8 = undefined;

fn colorWords() []const u8 {
    const g = (pop_win orelse return "").model.group(pop_gid) orelse return "";
    return std.fmt.bufPrint(&color_buf, "Colour, {s}", .{color_names[@min(g.color, 7)]}) catch "Colour";
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Edit group").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const g = (pop_win orelse return null).model.group(pop_gid) orelse return null;
    const l = layout();
    var specs: [16]a11y.Spec = undefined;
    var ids: [16][16]u8 = undefined;
    var n: usize = 0;
    for (color_names, 0..) |name, i| {
        specs[n] = .{ .role = a11y.roles.radio, .label = name, .rect = .{ .x = swatchX(i), .y = l.swatch_y, .w = z(G.swatch), .h = z(G.row_h) }, .checked = g.color == i, .ident = std.fmt.bufPrint(&ids[n], "group:{d}", .{@backingInt(Hit.swatch0) + i}) catch "" };
        n += 1;
    }
    for ([_]Stop{ .emoji, .image, .none, .fetch, .new, .ungroup, .close }) |st| {
        specs[n] = .{ .role = a11y.roles.button, .label = stopLabel(st), .rect = stopRect(l, st), .enabled = usable(st), .selected = stop == st, .ident = std.fmt.bufPrint(&ids[n], "group:{d}", .{@backingInt(stopHit(st))}) catch "" };
        n += 1;
    }
    const arr = a11y.elements(u.obj(self), specs[0..n]);
    // The fields are real views; without them here VoiceOver could not reach them.
    for ([_]objc.Object{ name_field, icon_field, link_field }, 0..) |f, i| u.obj(arr).msgSend(void, "insertObject:atIndex:", .{ f.value, @as(u64, i) });
    return arr;
}

fn axPress(rest: []const u8) void {
    const h = std.enums.fromInt(Hit, std.fmt.parseInt(u8, rest, 10) catch return) orelse return;
    if (pop_win != null) act(h);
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
    const n = @backingInt(h);
    if (n >= @backingInt(Hit.swatch0) and n <= @backingInt(Hit.swatch7)) return color_names[n - @backingInt(Hit.swatch0)];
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
    stop = null;
    act(hitAt(point(self, ev)));
}

fn act(h: Hit) void {
    const w = pop_win orelse return;
    const n = @backingInt(h);
    if (n >= @backingInt(Hit.swatch0) and n <= @backingInt(Hit.swatch7)) {
        w.model.setGroupColor(pop_gid, @intCast(n - @backingInt(Hit.swatch0)));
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

/// The keys while the keyboard is on a drawn control (the fields send theirs through `fieldCommand`).
fn viewKey(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = pop_win orelse return;
    const code = u.obj(ev).getProperty(u16, "keyCode");
    const st = stop orelse Stop.close;
    switch (code) {
        53 => close(),
        48 => moveStop(st, u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0),
        125, 126 => moveStop(st, code == 126),
        123, 124 => if (st == .colors) {
            const g = w.model.group(pop_gid) orelse return;
            act(@fromBackingInt(@intCast(@backingInt(Hit.swatch0) + (@as(usize, g.color) + (if (code == 124) @as(usize, 1) else 7)) % 8)));
            a11y.announce(w.ns, colorWords(), true);
        },
        36, 49, 76 => if (stop != null) {
            if (stopHit(st) == .none) close() else act(stopHit(st));
        },
        else => {},
    }
}

// The text fields

fn fieldCommand(_: u.Id, _: u.Sel, control: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const name = std.mem.span(objc.c.sel_getName(sel));
    const enter = std.mem.eql(u8, name, "insertNewline:");
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        close();
        return true;
    }
    const back = std.mem.eql(u8, name, "insertBacktab:");
    if (back or std.mem.eql(u8, name, "insertTab:")) {
        moveStop(if (control == name_field.value) .name else if (control == icon_field.value) .icon else .link, back);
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

fn makeField(text: []const u8, ax: [:0]const u8, prompt: [:0]const u8, well_rect: u.Rect) objc.Object {
    const p = wnd.palette;
    const pad = z(look.space.md);
    const fh = z(look.font.body) + 5;
    const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = well_rect.x + pad, .y = well_rect.y + (well_rect.h - fh) / 2, .w = well_rect.w - 2 * pad, .h = fh }});
    f.msgSend(void, "setStringValue:", .{u.strn(text).value});
    f.msgSend(void, "setBordered:", .{false});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.body)}).value});
    f.msgSend(void, "setTextColor:", .{draw.col(p.text, 1).value});
    f.msgSend(void, "setDelegate:", .{delegate.?.value});
    f.msgSend(void, "setAccessibilityLabel:", .{u.str(ax).value});
    draw.placeholder(f, prompt, p);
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
    stop = null;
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
            .{ "isAccessibilityElement", a11y.yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", axLabel },
            .{ "accessibilityChildren", axChildren },
        }, null);
        a11y.registerPress("group:", axPress);
    }
    const l = layout();
    const content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = z(G.w), .h = l.h }});
    view = content;
    name_field = makeField(g.name, "Group name", "Name this group", l.name);
    const emoji: []const u8 = if (g.icon) |ic| (if (groupicon.isImage(ic)) "" else ic) else "";
    icon_field = makeField(emoji, "Icon", "Emoji", l.emoji_well);
    link_field = makeField("", "Image link", "Image link (https://\u{2026})", l.link_well);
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
    const r = lay.popoverRect(.{ .x = anchor.x, .y = anchor.y, .w = anchor.w, .h = anchor.h }, z(G.w), l.h, overlay.hostBounds(hh), false);
    // The content is the context: a popover replaced by the next `show` closes this one first, and its callback runs while `view` still is the old content (`show` calls `close` first), so it works on `ctx`, not on `view`.
    if (!overlay.showPopover(w.ns, content, r, false, content.value, closed)) return closed(content.value);
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{name_field.value});
    var b: [120]u8 = undefined;
    a11y.announce(w.ns, std.fmt.bufPrint(&b, "Edit group. Group name, {s}", .{g.name}) catch "Edit group", false);
}
