//! Custom themes (Settings > Appearance > Custom). One MeowTerm-styled panel with two modes: the list of saved custom
//! themes (Use, Edit, Duplicate, Delete) and the builder, which has a colour per role (model/customtheme.zig), a hex
//! field for the selected role, a live preview of the window and a name. Colours only: shapes, spacing and type are
//! fixed in ui/look.zig. A theme is saved as a file in ~/.config/meowterm/themes, so an update never removes it, and
//! it joins the picker's list. While a theme is edited the app shows it through the hidden theme file `.preview`.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const paths = @import("../app/paths.zig");
const runtime = @import("../ghostty/runtime.zig");
const tl = @import("../model/themelist.zig");
const ct = @import("../model/customtheme.zig");
const builtin = @import("../model/builtin_theme.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const overlay = @import("overlay.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const themes = @import("themes.zig");
const a11y = @import("a11y.zig");
const pk = @import("panelkeys.zig");
const gpa = std.heap.c_allocator;

const W: f64 = 640;
const H: f64 = 580;
const pad: f64 = 24;
const row_h: f64 = 50;

const Mode = enum { list, edit };

var view: ?objc.Object = null;
var host_ns: ?objc.Object = null;
var view_class: ?objc.Class = null;
var action_class: ?objc.Class = null;
var actions: objc.Object = undefined;
var mode: Mode = .list;
var list: std.ArrayList([]u8) = .empty;
var scroll_y: f64 = 0;
var armed_delete: ?usize = null;
var hot: i32 = -1;
/// The button that has the keyboard (`stops`).
var at: i32 = pk.none;

var draft = ct.Draft{};
var sel: usize = 0;
var orig_buf: [64]u8 = undefined;
var orig_len: usize = 0;
var err_buf: [120]u8 = undefined;
var err_len: usize = 0;
var name_wrap: objc.Object = undefined;
var name_inner: objc.Object = undefined;
var hex_wrap: objc.Object = undefined;
var hex_inner: objc.Object = undefined;
var fields_made = false;

fn setErr(comptime fmt: []const u8, args: anytype) void {
    const t = std.fmt.bufPrint(&err_buf, fmt, args) catch "";
    err_len = t.len;
}

fn col(c: ct.Rgb) theme.Color {
    return theme.Color.rgb(c.r, c.g, c.b);
}

fn rgbOf(c: theme.Color) ct.Rgb {
    const f = struct {
        fn ch(v: f64) u8 {
            return @intFromFloat(std.math.clamp(v, 0, 1) * 255);
        }
    };
    return .{ .r = f.ch(c.r), .g = f.ch(c.g), .b = f.ch(c.b) };
}

// Files

fn listCustom() void {
    for (list.items) |n| gpa.free(n);
    list.clearRetainingCapacity();
    var db: [600]u8 = undefined;
    const dir = paths.customThemes(&db) orelse return;
    const fm = u.cls("NSFileManager").msgSend(objc.Object, "defaultManager", .{});
    const arr = fm.msgSend(u.Id, "contentsOfDirectoryAtPath:error:", .{ u.strn(dir).value, @as(?*anyopaque, null) });
    if (arr == null) return;
    const l = u.obj(arr);
    const n = l.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const name = u.utf8(l.msgSend(objc.Object, "objectAtIndex:", .{i}));
        if (!ct.validName(name)) continue;
        list.append(gpa, gpa.dupe(u8, name) catch continue) catch {};
    }
    std.mem.sort([]u8, list.items, {}, struct {
        fn lt(_: void, a: []u8, b: []u8) bool {
            return std.ascii.lessThanIgnoreCase(a, b);
        }
    }.lt);
}

/// Whether `name` is a saved custom theme.
pub fn isCustom(name: []const u8) bool {
    var fb: [700]u8 = undefined;
    const p = paths.customThemeFile(&fb, name) orelse return false;
    return std.c.access(p, 0) == 0;
}

/// The names of the saved custom themes, for the picker's list. Free each name and the slice.
pub fn names(a: std.mem.Allocator) [][]u8 {
    listCustom();
    const out = a.alloc([]u8, list.items.len) catch return &.{};
    var n: usize = 0;
    for (list.items) |s| {
        out[n] = a.dupe(u8, s) catch continue;
        n += 1;
    }
    return out[0..n];
}

fn accentOf(t: tl.Theme) ct.Rgb {
    var ansi: [16]theme.Color = undefined;
    for (&ansi, t.ansi) |*d, s| d.* = col(s);
    return rgbOf(theme.Palette.derive(col(t.bg), col(t.fg), &ansi).accent);
}

/// The colours of theme `name` (custom or not) as a draft.
fn draftFor(name: []const u8) ct.Draft {
    const t = themes.themeOf(name);
    var extras = ct.Extras{};
    var fb: [700]u8 = undefined;
    if (paths.customThemeFile(&fb, name)) |p| if (paths.readAll(gpa, p)) |text| {
        defer gpa.free(text);
        if (ct.isCustomText(text)) extras = ct.parseExtras(text);
    };
    return ct.draftOf(t, extras, accentOf(t));
}

fn writeTheme(name: []const u8, d: *const ct.Draft) bool {
    var fb: [700]u8 = undefined;
    const p = paths.customThemeFile(&fb, name) orelse return false;
    var tb: [1400]u8 = undefined;
    const text = ct.fileText(&tb, d) orelse return false;
    paths.makeParents(p);
    return paths.writeAll(p, text);
}

fn removeTheme(name: []const u8) void {
    var fb: [700]u8 = undefined;
    if (paths.customThemeFile(&fb, name)) |p| _ = std.c.unlink(p);
}

/// Shows the draft in the whole app (through the hidden `.preview` theme).
fn applyPreview() void {
    if (!writeTheme(".preview", &draft)) return;
    runtime.previewTheme(".preview");
    refresh();
}

fn endPreview() void {
    removeTheme(".preview");
    themes.restorePreview();
}

// Panel

fn refresh() void {
    if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

fn closePanel() void {
    if (host_ns) |ns| overlay.closePopover(ns);
}

fn closed(ctx: ?*anyopaque) void {
    // Only the popover that still owns the globals ends the preview and clears them (see accountui.closed).
    const owner = if (view) |v| v.value == objc.Object.fromId(ctx).value else false;
    if (owner and mode == .edit) endPreview();
    // Ends the +1 of `alloc`. The context is the view this panel was opened with: showPopover can close an older
    // panel (and call this for it) after the global already points at the new view. The panel still holds the view
    // while this runs (it is released after the callback), so this cannot free it inside its own handler. When
    // showPopover failed the view was never added and this frees it.
    if (ctx != null) objc.Object.fromId(ctx).msgSend(void, "release", .{});
    if (!owner) return;
    view = null;
    host_ns = null;
    fields_made = false;
    mode = .list;
    armed_delete = null;
}

/// Opens the panel on the list of custom themes.
pub fn open(ns: objc.Object) void {
    ensureClasses();
    listCustom();
    mode = .list;
    scroll_y = 0;
    armed_delete = null;
    hot = -1;
    host_ns = ns;
    mount(ns);
}

fn mount(ns: objc.Object) void {
    const v = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = W, .h = H }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    view = v;
    fields_made = false;
    at = pk.none;
    if (!pk.show(ns, v, W, H, closed)) closed(v.value);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn ensureClasses() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTCustomThemes", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "cancelOperation:", onCancel },
        .{ "isAccessibilityElement", yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("ctheme:", axPressed);
    action_class = u.defineClass("NSObject", "MTCustomThemeActions", null, .{
        .{ "mtHex:", onHex },
        .{ "mtName:", onName },
    }, null);
    actions = action_class.?.msgSend(objc.Object, "new", .{});
}

// Geometry. Ids: 0..21 role swatches, 100 close/cancel, 101 primary (New theme / Save), 102 start-from, 200+ row buttons
// (row * 4 + button: 0 Use, 1 Edit, 2 Duplicate, 3 Delete).

const id_cancel: i32 = 100;
const id_primary: i32 = 101;
const id_from: i32 = 102;
const id_row: i32 = 200;

fn btnRect(right: f64, y: f64, w: f64) u.Rect {
    return .{ .x = right - w, .y = y, .w = w, .h = 28 };
}

fn cancelRect() u.Rect {
    return btnRect(W - pad - 140 - 8, H - pad - 28, 90);
}

fn primaryRect() u.Rect {
    return btnRect(W - pad, if (mode == .list) pad - 2 else H - pad - 28, if (mode == .list) 120 else 140);
}

fn doneRect() u.Rect {
    return btnRect(W - pad, H - pad - 28, 90);
}

const list_top: f64 = 76;

fn rowRect(i: usize) u.Rect {
    return .{ .x = pad, .y = list_top + @as(f64, @floatFromInt(i)) * (row_h + 6) - scroll_y, .w = W - 2 * pad, .h = row_h };
}

const row_btn_w = [4]f64{ 44, 40, 78, 58 };

fn rowBtnRect(i: usize, k: usize) u.Rect {
    const r = rowRect(i);
    var x = r.x + r.w - 10;
    var kk: usize = 3;
    while (true) {
        x -= row_btn_w[kk];
        if (kk == k) break;
        x -= 6;
        kk -= 1;
    }
    return .{ .x = x, .y = r.y + (r.h - 26) / 2, .w = row_btn_w[k], .h = 26 };
}

const cell_w: f64 = 84;

fn roleRect(i: usize) u.Rect {
    if (i < 6) {
        const gap = (W - 2 * pad - 6 * cell_w) / 5;
        return .{ .x = pad + @as(f64, @floatFromInt(i)) * (cell_w + gap), .y = 122, .w = cell_w, .h = 26 };
    }
    const k = i - 6;
    const cw = (W - 2 * pad) / 8;
    const row: f64 = @floatFromInt(k / 8);
    return .{ .x = pad + @as(f64, @floatFromInt(k % 8)) * cw + 2, .y = 196 + row * 40, .w = cw - 4, .h = 26 };
}

fn fromRect() u.Rect {
    return btnRect(W - pad, 56, 120);
}

fn within(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(p: u.Point) i32 {
    if (mode == .list) {
        if (within(primaryRect(), p)) return id_primary;
        if (within(doneRect(), p)) return id_cancel;
        for (list.items, 0..) |_, i| {
            for (0..4) |k| if (within(rowBtnRect(i, k), p) and p.y < H - 70) return id_row + @as(i32, @intCast(i * 4 + k));
        }
        return -1;
    }
    for (0..ct.role_count) |i| if (within(roleRect(i), p)) return @intCast(i);
    if (within(primaryRect(), p)) return id_primary;
    if (within(cancelRect(), p)) return id_cancel;
    if (within(fromRect(), p)) return id_from;
    return -1;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

// Drawing

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    _ = self;
    if (mode == .list) drawList() else drawEdit();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    pk.ring(stops(arena.allocator()), at);
}

fn drawBtn(r: u.Rect, label: []const u8, kind: draw.ButtonKind, id: i32) void {
    draw.button(r, label, look.font.label, look.radius.control, kind, hot == id, wnd.palette);
}

fn miniSwatches(x: f64, cy: f64, d: *const ct.Draft) f64 {
    const roles = [_]ct.Role{ .background, .sidebar, .text, .accent, .ansi1, .ansi2, .ansi4, .ansi6 };
    var cx = x;
    for (roles) |r| {
        draw.fillDot(cx + 7, cy, 14, col(d.get(r)));
        draw.strokeDot(cx + 7, cy, 14, wnd.palette.text, look.alpha.border, look.stroke.hairline);
        cx += 17;
    }
    return cx - x;
}

fn drawList() void {
    const p = wnd.palette;
    draw.textFace("Custom themes", pad, pad, 300, look.font.title2, p.text, .bold);
    draw.textFace("Your own colours, saved in ~/.config/meowterm/themes.", pad, pad + 24, W - 2 * pad - 140, look.font.caption, p.secondary, .regular);
    drawBtn(primaryRect(), "New theme", .primary, id_primary);
    drawBtn(doneRect(), "Done", .normal, id_cancel);
    draw.saveState();
    draw.clipRound(.{ .x = 0, .y = list_top - 4, .w = W, .h = H - list_top - 64 }, 0);
    if (list.items.len == 0) {
        draw.textFace("No custom themes yet.", pad, list_top + 8, W - 2 * pad, look.font.body, p.text, .regular);
        draw.textFace("New theme starts from the theme now shown in the picker.", pad, list_top + 30, W - 2 * pad, look.font.caption, p.secondary, .regular);
    }
    for (list.items, 0..) |name, i| {
        const r = rowRect(i);
        if (r.y + r.h < list_top - 4 or r.y > H - 60) continue;
        draw.fillRound(r, look.radius.control, p.surface, 1);
        draw.strokeRound(r, look.radius.control, p.text, look.alpha.border, look.stroke.hairline);
        const d = draftFor(name);
        const sw = miniSwatches(r.x + 14, r.y + r.h / 2, &d);
        draw.textMid(name, r.x + 14 + sw + 12, r.y + r.h / 2, r.w - 14 - sw - 12 - 240, look.font.body, p.text, .regular);
        const labels = [4][]const u8{ "Use", "Edit", "Duplicate", if (armed_delete != null and armed_delete.? == i) "Sure?" else "Delete" };
        for (labels, 0..) |lab, k| {
            const id: i32 = id_row + @as(i32, @intCast(i * 4 + k));
            drawBtn(rowBtnRect(i, k), lab, if (k == 3) .danger else .normal, id);
        }
    }
    draw.restoreState();
}

fn drawEdit() void {
    const p = wnd.palette;
    draw.textFace(if (orig_len == 0) "New theme" else "Edit theme", pad, pad, 300, look.font.title2, p.text, .bold);
    draw.textFace("Name", pad, 62, 60, look.font.label, p.secondary, .regular);
    drawBtn(fromRect(), "Start from\u{2026}", .normal, id_from);
    draw.textFace("APP COLOURS", pad, 102, 200, look.font.caption, p.secondary, .medium);
    draw.textFace("TERMINAL COLOURS", pad, 174, 200, look.font.caption, p.secondary, .medium);
    for (0..ct.role_count) |i| {
        const r = roleRect(i);
        const role: ct.Role = @fromBackingInt(@intCast(i));
        draw.fillRound(r, 7, col(draft.get(role)), 1);
        const picked = sel == i;
        if (picked) draw.strokeRound(.{ .x = r.x - 2, .y = r.y - 2, .w = r.w + 4, .h = r.h + 4 }, 9, p.accent, 1, look.stroke.emphasis) else draw.strokeRound(r, 7, p.text, if (hot == @as(i32, @intCast(i))) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
        if (i < 6) draw.textFace(ct.roleLabel(role), r.x, r.y + r.h + 4, r.w + 8, look.font.caption, if (picked) p.text else p.secondary, .regular);
    }
    // The selected role: its name, where it is used, and the hex field (a view) at the right.
    const role: ct.Role = @fromBackingInt(@intCast(sel));
    draw.textFace(ct.roleLabel(role), pad, 290, 300, look.font.body, p.text, .semibold);
    draw.textFace(ct.roleNote(role), pad, 310, 330, look.font.caption, p.secondary, .regular);
    if (err_len > 0) draw.textFace(err_buf[0..err_len], pad, 334, W - 2 * pad, look.font.caption, p.danger, .regular);
    drawPreview(.{ .x = pad, .y = 362, .w = W - 2 * pad, .h = 130 });
    drawBtn(cancelRect(), "Cancel", .normal, id_cancel);
    drawBtn(primaryRect(), "Save theme", .primary, id_primary);
}

/// A small window in the draft's colours: the sidebar, a terminal with a prompt, and the accent.
fn drawPreview(r: u.Rect) void {
    const bg = col(draft.get(.background));
    const fg = col(draft.get(.text));
    const side = col(draft.get(.sidebar));
    const acc = col(draft.get(.accent));
    draw.saveState();
    draw.clipRound(r, look.radius.panel);
    draw.fillRect(r, bg, 1);
    const sw: f64 = 150;
    draw.fillRect(.{ .x = r.x, .y = r.y, .w = sw, .h = r.h }, side, 1);
    draw.fillRect(.{ .x = r.x + sw, .y = r.y, .w = 1, .h = r.h }, fg, 0.12);
    draw.fillRound(.{ .x = r.x + 10, .y = r.y + 12, .w = sw - 20, .h = 24 }, 8, acc, 0.22);
    draw.textFace("main", r.x + 20, r.y + 17, sw - 40, look.font.caption, fg, .regular);
    draw.textFace("notes", r.x + 20, r.y + 49, sw - 40, look.font.caption, fg.mix(0.4, bg), .regular);
    draw.textFace("docs", r.x + 20, r.y + 73, sw - 40, look.font.caption, fg.mix(0.4, bg), .regular);
    var x = r.x + sw + 14;
    const y = r.y + 14;
    draw.textFace("\u{276f}", x, y, 14, look.font.caption, acc, .mono);
    x += draw.textWidth("\u{276f} ", look.font.caption, .mono);
    draw.textFace("meow --theme", x, y, 180, look.font.caption, fg, .mono);
    const sel_r = u.Rect{ .x = r.x + sw + 14, .y = y + 22, .w = 130, .h = 16 };
    draw.fillRect(sel_r, col(draft.get(.selection)), 1);
    draw.textFace("selected text", sel_r.x + 4, sel_r.y + 1, sel_r.w, look.font.caption, fg, .mono);
    draw.fillRect(.{ .x = sel_r.x + sel_r.w + 8, .y = sel_r.y, .w = 8, .h = 16 }, col(draft.get(.cursor)), 1);
    var dx = r.x + sw + 14 + 5.0;
    for (0..16) |i| {
        const row: f64 = @floatFromInt(i / 8);
        draw.fillDot(dx + @as(f64, @floatFromInt(i % 8)) * 18, r.y + r.h - 36 + row * 18, 12, col(draft.colors[6 + i]));
        _ = &dx;
    }
    draw.restoreState();
    draw.strokeRound(r, look.radius.panel, wnd.palette.text, look.alpha.border, look.stroke.hairline);
}

// Events

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(pointOf(self, ev));
    if (h != hot) {
        hot = h;
        refresh();
    }
}

fn mouseExited(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hot = -1;
    refresh();
}

fn scrollWheel(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (mode != .list) return;
    const total = @as(f64, @floatFromInt(list.items.len)) * (row_h + 6);
    const room = @max(0, total - (H - list_top - 70));
    scroll_y = std.math.clamp(scroll_y - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, room);
    refresh();
}

/// The buttons of the mode in front, in reading order. The names live in `a`.
fn stops(a: std.mem.Allocator) []const pk.Stop {
    var out: std.ArrayList(pk.Stop) = .empty;
    if (mode == .list) {
        out.append(a, .{ .id = id_primary, .label = "New theme", .rect = primaryRect() }) catch {};
        for (list.items, 0..) |name, i| for ([_][]const u8{ "Use", "Edit", "Duplicate", if (armed_delete != null and armed_delete.? == i) "Delete for good" else "Delete" }, 0..) |verb, k| {
            out.append(a, .{ .id = id_row + @as(i32, @intCast(i * 4 + k)), .label = std.fmt.allocPrint(a, "{s} {s}", .{ verb, name }) catch verb, .rect = rowBtnRect(i, k) }) catch {};
        };
        out.append(a, .{ .id = id_cancel, .label = "Done", .rect = doneRect() }) catch {};
        return out.items;
    }
    out.append(a, .{ .id = id_from, .label = "Start from\u{2026}", .rect = fromRect() }) catch {};
    for (0..ct.role_count) |i| {
        const role: ct.Role = @fromBackingInt(@intCast(i));
        const hex = ct.hexOf(draft.get(role));
        out.append(a, .{ .id = @intCast(i), .label = std.fmt.allocPrint(a, "{s}, {s}", .{ ct.roleLabel(role), hex }) catch "", .rect = roleRect(i), .role = a11y.roles.radio, .selected = sel == i }) catch {};
    }
    out.append(a, .{ .id = id_cancel, .label = "Cancel", .rect = cancelRect() }) catch {};
    out.append(a, .{ .id = id_primary, .label = "Save theme", .rect = primaryRect() }) catch {};
    return out.items;
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str(if (mode == .list) "Custom themes" else if (orig_len == 0) "New theme" else "Edit theme").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const all = pk.children(self, "ctheme:", stops(arena.allocator()));
    if (all != null and mode == .edit and fields_made) for ([_]objc.Object{ name_inner, hex_inner }) |f| u.obj(all).msgSend(void, "addObject:", .{f.value});
    return all;
}

fn axPressed(rest: []const u8) void {
    if (view) |v| click(v.value, pk.idOf(rest));
}

fn onCancel(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    cancel();
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) return cancel();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const all = stops(arena.allocator());
    switch (pk.key(ev, all, &at)) {
        .ignored => return,
        .press => return click(self, at),
        .leave => if (mode == .edit) {
            _ = u.obj(u.obj(self).getProperty(u.Id, "window")).msgSend(bool, "makeFirstResponder:", .{name_inner.value});
        },
        .moved => if (mode == .list and at >= id_row) {
            // The row of the button comes into view.
            const r = rowRect(@intCast(@divTrunc(at - id_row, 4)));
            if (r.y < list_top) scroll_y -= list_top - r.y else if (r.y + r.h > H - 70) scroll_y += r.y + r.h - (H - 70);
        },
    }
    refresh();
}

fn cancel() void {
    if (mode == .edit) {
        endPreview();
        showList();
    } else closePanel();
}

fn showList() void {
    hideFields();
    mode = .list;
    at = pk.none;
    armed_delete = null;
    listCustom();
    if (view) |v| if (host_ns) |ns| {
        _ = ns.msgSend(bool, "makeFirstResponder:", .{v.value});
    };
    refresh();
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(pointOf(self, ev));
    if (h < 0) return;
    at = pk.none;
    click(self, h);
}

fn click(self: u.Id, h: i32) void {
    if (h < 0) return;
    if (mode == .list) return listClick(h);
    if (h < @as(i32, ct.role_count)) return selectRole(@intCast(h));
    switch (h) {
        id_cancel => cancel(),
        id_primary => save(),
        id_from => startFromMenu(self),
        else => {},
    }
}

fn listClick(h: i32) void {
    if (h == id_cancel) return closePanel();
    if (h == id_primary) return newTheme();
    if (h < id_row) return;
    const k: usize = @intCast(h - id_row);
    const i = k / 4;
    if (i >= list.items.len) return;
    const name = list.items[i];
    if (k % 4 != 3) armed_delete = null;
    switch (k % 4) {
        0 => {
            themes.previewCustom(name);
            closePanel();
        },
        1 => editTheme(name),
        2 => duplicate(name),
        else => {
            if (armed_delete != null and armed_delete.? == i) {
                var keep: [64]u8 = undefined;
                const kn = @min(name.len, keep.len);
                @memcpy(keep[0..kn], name[0..kn]);
                removeTheme(keep[0..kn]);
                themes.customDeleted(keep[0..kn]);
                armed_delete = null;
                listCustom();
                themes.customListChanged();
            } else armed_delete = i;
            refresh();
        },
    }
}

// Builder

fn makeFields() void {
    if (fields_made) return;
    const v = view orelse return;
    name_wrap = setctl.field(.{ .x = pad + 56, .y = 56, .w = 250, .h = 28 }, "Theme name", "", "Theme name", &name_inner);
    name_inner.msgSend(void, "setTarget:", .{actions.value});
    name_inner.msgSend(void, "setAction:", .{objc.sel("mtName:").value});
    v.msgSend(void, "addSubview:", .{name_wrap.value});
    hex_wrap = setctl.field(.{ .x = W - pad - 130, .y = 290, .w = 130, .h = 28 }, "Colour", "", "#rrggbb", &hex_inner);
    hex_inner.msgSend(void, "setTarget:", .{actions.value});
    hex_inner.msgSend(void, "setAction:", .{objc.sel("mtHex:").value});
    v.msgSend(void, "addSubview:", .{hex_wrap.value});
    name_inner.msgSend(void, "setNextKeyView:", .{hex_inner.value});
    hex_inner.msgSend(void, "setNextKeyView:", .{v.value});
    fields_made = true;
}

fn hideFields() void {
    if (!fields_made) return;
    name_wrap.msgSend(void, "setHidden:", .{true});
    hex_wrap.msgSend(void, "setHidden:", .{true});
}

fn showFields() void {
    makeFields();
    name_wrap.msgSend(void, "setHidden:", .{false});
    hex_wrap.msgSend(void, "setHidden:", .{false});
}

fn setText(f: objc.Object, s: []const u8) void {
    f.msgSend(void, "setStringValue:", .{u.strn(s).value});
}

fn readText(f: objc.Object) []const u8 {
    return std.mem.trim(u8, u.utf8(f.msgSend(objc.Object, "stringValue", .{})), " \t\r\n");
}

fn beginEdit(d: ct.Draft, name: []const u8, orig: []const u8) void {
    draft = d;
    sel = 0;
    err_len = 0;
    orig_len = @min(orig.len, orig_buf.len);
    @memcpy(orig_buf[0..orig_len], orig[0..orig_len]);
    mode = .edit;
    showFields();
    setText(name_inner, name);
    syncHex();
    applyPreview();
    at = pk.none;
    const w = name_inner.getProperty(u.Id, "window");
    if (w != null) _ = u.obj(w).msgSend(bool, "makeFirstResponder:", .{name_inner.value});
}

fn newTheme() void {
    const base = themes.currentName() orelse tl.default_theme;
    beginEdit(draftFor(base), "", "");
}

fn editTheme(name: []const u8) void {
    beginEdit(draftFor(name), name, name);
}

fn duplicate(name: []const u8) void {
    const Taken = struct {
        fn taken(_: u8, s: []const u8) bool {
            return isCustom(s);
        }
    };
    var nb: [64]u8 = undefined;
    const copy = ct.copyName(&nb, name, @as(u8, 0), Taken.taken) orelse return;
    const d = draftFor(name);
    if (!writeTheme(copy, &d)) return;
    listCustom();
    themes.customListChanged();
    refresh();
}

fn syncHex() void {
    const role: ct.Role = @fromBackingInt(@intCast(sel));
    const h = ct.hexOf(draft.get(role));
    setText(hex_inner, &h);
    err_len = 0;
}

fn selectRole(i: usize) void {
    commitHex();
    sel = i;
    syncHex();
    refresh();
}

/// Applies the hex field to the selected role when it holds a valid colour; says so when it does not.
fn commitHex() void {
    if (!fields_made or mode != .edit) return;
    const t = readText(hex_inner);
    const role: ct.Role = @fromBackingInt(@intCast(sel));
    if (ct.parseHexInput(t)) |c| {
        const changed = !std.meta.eql(draft.get(role), c);
        draft.set(role, c);
        err_len = 0;
        if (changed) applyPreview();
    } else {
        setErr("\"{s}\" is not a colour. Use six hex digits, like #4bbfb0.", .{t[0..@min(t.len, 20)]});
    }
    refresh();
}

fn onHex(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    commitHex();
    if (err_len == 0) syncHex();
}

fn onName(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    err_len = 0;
    refresh();
}

fn startFromMenu(self: u.Id) void {
    const ns = host_ns orelse return;
    var items: [40]overlay.Item = undefined;
    var n: usize = 0;
    items[n] = .{ .title = "The theme shown in the picker", .tag = 1 };
    n += 1;
    items[n] = .{ .title = tl.default_theme, .tag = 2 };
    n += 1;
    if (list.items.len > 0) {
        items[n] = .{ .rule = true };
        n += 1;
    }
    for (list.items) |name| {
        if (n >= items.len) break;
        items[n] = .{ .title = name, .tag = 100 + @as(i64, @intCast(n)) };
        n += 1;
    }
    const f = fromRect();
    overlay.showMenu(ns, u.obj(self), .{ .x = f.x, .y = f.y + f.h + 4 }, items[0..n], null, fromPicked);
}

fn fromPicked(_: ?*anyopaque, tag: i64) void {
    commitHex();
    var base: []const u8 = tl.default_theme;
    if (tag == 1) {
        base = themes.currentName() orelse tl.default_theme;
    } else if (tag >= 100) {
        // Item index n in the menu: two fixed entries, then a rule, then the custom names.
        const idx: usize = @intCast(tag - 100);
        if (idx >= 3 and idx - 3 < list.items.len) base = list.items[idx - 3];
    }
    var keep: [64]u8 = undefined;
    const nm = readText(name_inner);
    const nlen = @min(nm.len, keep.len);
    @memcpy(keep[0..nlen], nm[0..nlen]);
    draft = draftFor(base);
    setText(name_inner, keep[0..nlen]);
    syncHex();
    applyPreview();
}

fn save() void {
    commitHex();
    if (err_len > 0) return;
    const name = readText(name_inner);
    if (!ct.validName(name)) return setErr("Name the theme with letters, digits, spaces, - _ . (at most {d}).", .{ct.max_name});
    if (std.mem.eql(u8, name, tl.default_theme)) return setErr("{s} is the built-in theme. Pick another name.", .{tl.default_theme});
    if (builtin.pairNamed(name) != null or builtin.halfNamed(name) != null) return setErr("{s} is a built-in theme. Pick another name.", .{name});
    const orig = orig_buf[0..orig_len];
    const same = std.mem.eql(u8, name, orig);
    if (!same and isCustom(name)) return setErr("A custom theme called {s} already exists.", .{name});
    if (!writeTheme(name, &draft)) return setErr("Could not write the theme file.", .{});
    if (orig_len > 0 and !same) {
        themes.customRenamed(orig, name);
        removeTheme(orig);
    }
    var keep: [64]u8 = undefined;
    @memcpy(keep[0..name.len], name);
    removeTheme(".preview");
    listCustom();
    themes.customSaved(keep[0..name.len]);
    mode = .list;
    hideFields();
    closePanel();
}
