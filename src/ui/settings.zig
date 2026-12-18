//! The settings window: 900 x 620, not resizable, a 200 wide page list at the left (a coloured tile per page, as in
//! System Settings), the page at the right and a Save bar under it. Pages and controls come from model/settings.zig,
//! so the table, the config keys and the round trip are tested without a window. Every control is MeowTerm's own
//! (ui/setctl.zig): a switch, a segmented control for a short fixed set, a slider, a pop-up, a field and buttons.
//! A control writes its key to the MeowTerm config at once and reloads, except the theme, which previews and waits
//! for Save (ui/themes.zig). A page's rarely used keys sit in a collapsed Advanced group. Cmd+, and Opt+Cmd+, open
//! the window; the cog in the title row too.
const std = @import("std");
const health = @import("../model/health.zig");
const build_options = @import("build_options");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const model = @import("../model/settings.zig");
const zoom_model = @import("../model/zoom.zig");
const config = @import("../app/config.zig");
const paths = @import("../app/paths.zig");
const keys = @import("keys.zig");
const themes = @import("themes.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const zoom = @import("zoom.zig");
const notify = @import("../app/notify.zig");
const runtime = @import("../ghostty/runtime.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const snippets = @import("../model/snippets.zig");
const Page = model.Page;
const updater = @import("../app/updater.zig");
const resources = @import("../app/resources.zig");
const fsutil = @import("../agent/fsutil.zig");
const applog = @import("../app/log.zig");
const trustfile = @import("../agent/trustfile.zig");
const perms = @import("../app/perms.zig");
const multiui = @import("multiui.zig");
const pluginsui = @import("pluginsui.zig");
const onboard = @import("../agent/onboard.zig");
const multi = @import("../agent/multi.zig");
const remote = @import("../ipc/remote.zig");
const trustflow = @import("trustflow.zig");
const L = look.settings;
const gpa = std.heap.c_allocator;

var win: ?objc.Object = null;
var root: objc.Object = undefined;

/// The settings window and its content view, for the Plugins sheet (ui/pluginsui.zig).
pub fn windowObj() ?objc.Object {
    return win;
}

pub fn rootView() objc.Object {
    return root;
}

var list_view: objc.Object = undefined;
var bar_view: objc.Object = undefined;
var save_btn: objc.Object = undefined;
var revert_btn: objc.Object = undefined;
var restore_btn: objc.Object = undefined;
var undo_btn: objc.Object = undefined;
var reset_btn: objc.Object = undefined;
var search_inner: objc.Object = undefined;
/// The search results page, while the search field holds a query.
var search_view: ?objc.Object = null;
var query_buf: [96]u8 = undefined;
var query_len: usize = 0;
/// The last row written from this window, so the bar can offer Undo: its item index and the value it had.
var undo_idx: ?usize = null;
var undo_old: [96]u8 = undefined;
var undo_old_len: usize = 0;
var in_undo = false;
var delegate: objc.Object = undefined;
var current: Page = .appearance;
var page_views: [model.pages.len]?objc.Object = @splat(null);
var built_for: ?theme.Color = null;
/// Whether each page's Advanced group is open. Not saved: it closes with the app.
var adv_open: [model.pages.len]bool = @splat(false);

/// Controls by item index, for enabling and for slider value labels.
var ctl: [model.items.len]?objc.Object = @splat(null);
/// The NSTextField inside a text control, by item index.
var ctl_inner: [model.items.len]?objc.Object = @splat(null);
var slider_label: [model.items.len]?objc.Object = @splat(null);
var folder_field: ?objc.Object = null;
var zoom_label: ?objc.Object = null;
var sample_fields: [3]?objc.Object = @splat(null);
var font_names: std.ArrayList([]u8) = .empty;

const bar_h = L.bar_h;
const detail_x = L.list_w;
const detail_w = L.w - L.list_w;
const detail_h = L.h - bar_h;

/// The tile behind a page's symbol: 22 in the list, 36 on the page.
const tile_list: f64 = 22;
const tile_head: f64 = 36;
/// A card title with a description under it.
const card_head_note_h: f64 = 40;
const disclosure_h: f64 = 36;
const preview_h: f64 = 104;

// Views

var flip_class: ?objc.Class = null;
var list_class: ?objc.Class = null;
var bar_class: ?objc.Class = null;
var disc_class: ?objc.Class = null;

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

pub fn flipView(frame: u.Rect) objc.Object {
    // Autoreleased: every caller adds the view to a superview at once, which keeps it (a view never added is freed).
    return flip_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame}).msgSend(objc.Object, "autorelease", .{});
}

/// Cmd+W closes the window; Cmd+S saves the theme.
fn rootKey(self: u.Id, sel: u.Sel, ev: u.Id) callconv(.c) bool {
    if (u.closeOnCmdW(self, sel, ev)) return true;
    const e = u.obj(ev);
    if (e.getProperty(u64, "type") != 10) return false;
    const flags = e.getProperty(u64, "modifierFlags") & ((1 << 17) | (1 << 18) | (1 << 19) | (1 << 20));
    if (flags != (1 << 20) or e.getProperty(u16, "keyCode") != 1) return false;
    if (themes.unsaved()) themes.save();
    return true;
}

fn defineClasses() void {
    if (flip_class != null) return;
    flip_class = u.defineClass("NSView", "MTSettingsFlip", null, .{ .{ "isFlipped", isFlipped }, .{ "performKeyEquivalent:", rootKey } }, null);
    list_class = u.defineClass("NSView", "MTSettingsList", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", listDraw },
        .{ "mouseDown:", listMouse },
        .{ "mouseMoved:", listMoved },
        .{ "mouseExited:", listExited },
        .{ "acceptsFirstMouse:", acceptsFirst },
    }, null);
    bar_class = u.defineClass("NSView", "MTSettingsBar", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", barDraw },
    }, null);
    disc_class = u.defineClass("NSView", "MTSettingsDisclosure", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", discDraw },
        .{ "mouseDown:", discDown },
        .{ "mouseEntered:", discHover },
        .{ "mouseExited:", discHover },
        .{ "acceptsFirstMouse:", acceptsFirst },
    }, null);
    delegate = u.defineClass("NSObject", "MTSettingsDelegate", null, .{
        .{ "mtText:", onText },
        .{ "controlTextDidChange:", onSearchChange },
        .{ "windowWillClose:", windowWillClose },
    }, null).msgSend(objc.Object, "new", .{});
}

fn acceptsFirst(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn rgb(hex: u32) theme.Color {
    return theme.Color.rgb(@intCast(hex >> 16 & 0xFF), @intCast(hex >> 8 & 0xFF), @intCast(hex & 0xFF));
}

/// A rounded square in the page's colour with its symbol in white.
fn drawTile(p: Page, cx: f64, cy: f64, d: f64) void {
    draw.fillRound(.{ .x = cx - d / 2, .y = cy - d / 2, .w = d, .h = d }, d * 0.28, rgb(p.tile()), 1);
    draw.symbolAt(p.symbol(), cx, cy, d * 0.55, look.weight.medium, .{ .r = 1, .g = 1, .b = 1 }, 1);
}

// The page list

var list_hover: ?usize = null;

fn listDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.surface, 1);
    draw.fillRect(.{ .x = b.w - look.stroke.hairline, .y = 0, .w = look.stroke.hairline, .h = b.h }, pal.text, look.alpha.border);
    for (model.pages, 0..) |p, i| {
        const y = rowY(i);
        const sel = p == current;
        const row = u.Rect{ .x = look.space.lg, .y = y, .w = b.w - 2 * look.space.lg, .h = L.list_row_h };
        // Tuxedo: the selected page is a teal pill at 16 percent, its text stays the text colour; hover is the teal wash.
        if (sel) draw.fillRound(row, look.radius.control, pal.accent, look.alpha.selected_focused) else if (list_hover == i) draw.fillRound(row, look.radius.control, pal.accent, look.alpha.row_hover_window);
        const c = pal.text;
        drawTile(p, row.x + 8 + tile_list / 2, y + L.list_row_h / 2, tile_list);
        draw.textMid(p.title(), row.x + 8 + tile_list + 10, y + L.list_row_h / 2, row.w - tile_list - 26, look.font.body, c, .regular);
        // Plugins is the newest page: a small accent "new" after its name.
        if (p == .plugins) draw.textMid("new", row.x + 8 + tile_list + 10 + draw.textWidth("Plugins", look.font.body, .regular) + 6, y + L.list_row_h / 2, 40, look.font.caption, pal.accent, .semibold);
    }
}

/// The search field sits above the page rows.
const search_h: f64 = 26;

fn rowY(i: usize) f64 {
    return look.space.lg + search_h + look.space.md + @as(f64, @floatFromInt(i)) * (L.list_row_h + 2);
}

fn listRowAt(v: objc.Object, ev: u.Id) ?usize {
    const p = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    for (model.pages, 0..) |_, i| {
        const y = rowY(i);
        if (p.y >= y and p.y < y + L.list_row_h) return i;
    }
    return null;
}

fn listMouse(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (listRowAt(u.obj(self), ev)) |i| {
        const cached = page_views[@intFromEnum(model.pages[i])] != null;
        select(model.pages[i]);
        // A first open builds the page once (`select`) and only asks the system; a cached page is built again for fresh folder probes.
        if (model.pages[i] == .permissions) permissionsOpened(cached);
    }
}

fn listMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = listRowAt(u.obj(self), ev);
    if (h != list_hover) {
        list_hover = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn listExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    list_hover = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

// The Save bar

fn barDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.surface, 1);
    draw.fillRect(.{ .x = 0, .y = 0, .w = b.w, .h = look.stroke.hairline }, pal.text, look.alpha.border);
    const unsaved = themes.unsaved();
    const cy = b.h / 2;
    if (unsaved) draw.symbolAt("circle.fill", L.bar_pad_x + 6, cy, 8, look.weight.regular, pal.accent, 1) else draw.symbolAt("checkmark.circle", L.bar_pad_x + 6, cy, 13, look.weight.regular, pal.secondary, 1);
    var buf: [320]u8 = undefined;
    const text: []const u8 = if (unsaved) (std.fmt.bufPrint(&buf, "{s}", .{themes.statusText()}) catch "Not saved") else barStatus(&buf);
    draw.textMid(text, L.bar_pad_x + 20, cy, b.w - 2 * L.bar_pad_x - 200, look.font.label, pal.secondary, .regular);
}

/// The bar's line when no theme change waits for Save: the last row written, else how many rows of this page differ.
fn barStatus(buf: []u8) []const u8 {
    if (undo_idx) |i| return std.fmt.bufPrint(buf, "Saved \u{00B7} {s}", .{model.items[i].title}) catch "Saved";
    const n = if (search_view == null) changedCount(current) else 0;
    if (n > 0) return std.fmt.bufPrint(buf, "{d} changed on this page", .{n}) catch "Changed";
    return "All changes saved";
}

/// Rows of `p` whose value differs from the default.
fn changedCount(p: Page) usize {
    var n: usize = 0;
    for (model.items) |it| {
        if (it.page != p) continue;
        var vb: [96]u8 = undefined;
        if (model.isChanged(it, model.valueOf(&runtime.settings, it.key, &vb))) n += 1;
    }
    return n;
}

/// Shows what the bar can do now: Revert and Save for a theme waiting, else Undo and Reset page.
fn updateBar() void {
    if (win == null) return;
    const un = themes.unsaved();
    revert_btn.msgSend(void, "setHidden:", .{!un});
    save_btn.msgSend(void, "setHidden:", .{!un});
    undo_btn.msgSend(void, "setHidden:", .{un or undo_idx == null});
    reset_btn.msgSend(void, "setHidden:", .{un or search_view != null or changedCount(current) == 0});
    setctl.setEnabled(save_btn, un);
    setctl.setEnabled(revert_btn, un);
    bar_view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The theme module's status line changed.
pub fn statusChanged() void {
    updateBar();
}

// Building controls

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

pub fn cgColor(c: theme.Color, a: f64) ?*anyopaque {
    return draw.col(c, a).getProperty(?*anyopaque, "CGColor");
}

/// A card: surface fill, hairline border, radius 12.
pub fn card(parent: objc.Object, frame: u.Rect) objc.Object {
    const pal = wnd.palette;
    const v = flipView(frame);
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{cgColor(pal.surface, 1)});
    layer.msgSend(void, "setBorderColor:", .{cgColor(pal.text, look.alpha.border)});
    layer.msgSend(void, "setBorderWidth:", .{look.stroke.hairline});
    layer.msgSend(void, "setCornerRadius:", .{L.card_radius});
    parent.msgSend(void, "addSubview:", .{v.value});
    return v;
}

fn hairline(parent: objc.Object, x: f64, y: f64, w: f64) void {
    const v = flipView(.{ .x = x, .y = y, .w = w, .h = look.stroke.hairline });
    v.msgSend(void, "setWantsLayer:", .{true});
    v.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{cgColor(wnd.palette.text, look.alpha.border)});
    parent.msgSend(void, "addSubview:", .{v.value});
}

fn ctxOf(idx: usize) ?*anyopaque {
    return @ptrFromInt(idx + 1);
}

fn itemOfCtx(ctx: ?*anyopaque) model.Item {
    return model.items[@intFromPtr(ctx.?) - 1];
}

fn idxOfCtx(ctx: ?*anyopaque) usize {
    return @intFromPtr(ctx.?) - 1;
}

/// The width a row's control takes at its right edge.
fn controlW(kind: model.Kind) f64 {
    return switch (kind) {
        .popup => |p| if (p.seg) setctl.segmentedWidth(p.labels) else L.control_w,
        .toggle => setctl.switch_w,
        .action => L.action_w + 40,
        else => model.controlWidth(kind, L.control_w, L.toggle_w, L.action_w, L.folder_extra),
    };
}

fn rowHeight(note: []const u8) f64 {
    return if (note.len > 0) L.note_row_h else L.row_h;
}

/// Title and note at the left of a row, a hairline under it unless it is the last.
pub fn rowText(cd: objc.Object, cw: f64, y: f64, h: f64, title: []const u8, note: []const u8, last: bool, ctl_w: f64) void {
    const pal = wnd.palette;
    const room = cw - 2 * L.row_pad_x - ctl_w - L.row_gap;
    if (note.len > 0) {
        _ = label(cd, title, L.row_pad_x, y + L.row_pad_y, room, look.font.body, look.weight.regular, pal.text);
        _ = label(cd, note, L.row_pad_x, y + L.row_pad_y + 18, room, look.font.caption, look.weight.regular, pal.secondary);
    } else {
        _ = label(cd, title, L.row_pad_x, y + (h - 18) / 2, room, look.font.body, look.weight.regular, pal.text);
    }
    if (!last) hairline(cd, L.row_pad_x, y + h - look.stroke.hairline, cw - L.row_pad_x);
}

fn addControl(cd: objc.Object, cw: f64, y: f64, h: f64, idx: usize, it: model.Item) void {
    var vb: [32]u8 = undefined;
    const cur = model.valueOf(&runtime.settings, it.key, &vb);
    const right = cw - L.row_pad_x;
    switch (it.kind) {
        .toggle => {
            const sw = setctl.toggle(.{ .x = right - setctl.switch_w, .y = y + (h - setctl.switch_h) / 2, .w = setctl.switch_w, .h = setctl.switch_h }, std.mem.eql(u8, cur, "true"), ctxOf(idx), cbToggle);
            cd.msgSend(void, "addSubview:", .{sw.value});
            ctl[idx] = sw;
        },
        .popup => |p| {
            if (p.seg) {
                const w = setctl.segmentedWidth(p.labels);
                const sg = setctl.segmented(.{ .x = right - w, .y = y + (h - setctl.seg_h) / 2, .w = w, .h = setctl.seg_h }, p.labels, model.popupIndex(p.values, cur), ctxOf(idx), cbSeg);
                cd.msgSend(void, "addSubview:", .{sg.value});
                ctl[idx] = sg;
            } else {
                const pb = overlay.makePopupButton(.{ .x = right - L.control_w, .y = y + (h - 24) / 2, .w = L.control_w, .h = 24 }, p.labels, model.popupIndex(p.values, cur), ctxOf(idx), onPopup);
                cd.msgSend(void, "addSubview:", .{pb.value});
                ctl[idx] = pb;
            }
        },
        .text => {
            var inner: objc.Object = undefined;
            const placeholder = if (std.mem.startsWith(u8, it.key, "agent-icon")) "Logo" else "CLI default";
            const fv = setctl.field(.{ .x = right - L.control_w, .y = y + (h - 24) / 2, .w = L.control_w, .h = 24 }, cur, placeholder, &inner);
            inner.msgSend(void, "setTarget:", .{delegate.value});
            inner.msgSend(void, "setAction:", .{objc.sel("mtText:").value});
            inner.msgSend(void, "setTag:", .{@as(i64, @intCast(idx))});
            cd.msgSend(void, "addSubview:", .{fv.value});
            ctl[idx] = fv;
            ctl_inner[idx] = inner;
        },
        .slider => |k| {
            const sw = L.control_w - 64;
            const sl = setctl.slider(.{ .x = right - L.control_w, .y = y + (h - 20) / 2, .w = sw, .h = 20 }, k.min, k.max, k.step, std.fmt.parseFloat(f64, cur) catch k.min, ctxOf(idx), cbSlide);
            cd.msgSend(void, "addSubview:", .{sl.value});
            ctl[idx] = sl;
            var tb: [32]u8 = undefined;
            const t = std.fmt.bufPrint(&tb, "{s}{s}", .{ cur, k.unit }) catch cur;
            const lab = label(cd, t, right - 58, y + (h - 18) / 2, 58, look.font.label, look.weight.regular, wnd.palette.secondary);
            lab.msgSend(void, "setAlignment:", .{@as(i64, 2)}); // right
            slider_label[idx] = lab;
        },
        .info => {
            var ib: [96]u8 = undefined;
            const t = infoText(it.key, &ib);
            const lab = label(cd, t, right - L.control_w - 40, y + (h - 18) / 2, L.control_w + 40, look.font.label, look.weight.regular, wnd.palette.secondary);
            lab.msgSend(void, "setAlignment:", .{@as(i64, 2)}); // right
            ctl[idx] = lab;
        },
        .action => |label_text| {
            const w = L.action_w + 40;
            const btn = setctl.button(.{ .x = right - w, .y = y + (h - L.button_h) / 2, .w = w, .h = L.button_h }, label_text, .normal, ctxOf(idx), cbAction);
            cd.msgSend(void, "addSubview:", .{btn.value});
            ctl[idx] = btn;
        },
        .folder => {
            const fieldw = L.control_w - 70;
            const tf = u.cls("NSTextField").msgSend(objc.Object, "labelWithString:", .{u.strn(if (cur.len == 0) "Not set (home)" else cur).value});
            tf.msgSend(void, "setFont:", .{font(look.font.label, look.weight.regular).value});
            tf.msgSend(void, "setTextColor:", .{draw.col(if (cur.len == 0) wnd.palette.tertiary else wnd.palette.secondary, 1).value});
            tf.msgSend(void, "setLineBreakMode:", .{@as(u64, 5)}); // truncate middle
            tf.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // right
            const clear_w: f64 = if (cur.len > 0) 56 else 0;
            tf.msgSend(void, "setFrame:", .{u.Rect{ .x = right - L.control_w - 40 - clear_w, .y = y + (h - 18) / 2, .w = fieldw + 40, .h = 18 }});
            cd.msgSend(void, "addSubview:", .{tf.value});
            folder_field = tf;
            const choose = setctl.button(.{ .x = right - L.choose_w - 8, .y = y + (h - L.button_h) / 2, .w = L.choose_w + 8, .h = L.button_h }, "Choose…", .normal, null, cbChooseFolder);
            cd.msgSend(void, "addSubview:", .{choose.value});
            if (cur.len > 0) {
                const clear = setctl.button(.{ .x = right - L.choose_w - 8 - 8 - 48, .y = y + (h - L.button_h) / 2, .w = 48, .h = L.button_h }, "Clear", .normal, null, cbClearFolder);
                cd.msgSend(void, "addSubview:", .{clear.value});
            }
            ctl[idx] = tf;
        },
    }
}

/// A card's title with its one-line description under it; returns the next y.
fn cardHead(doc: objc.Object, y: f64, width: f64, title: []const u8) f64 {
    if (title.len == 0) return y;
    const pal = wnd.palette;
    _ = label(doc, title, L.detail_pad + 2, y, width, look.font.body, look.weight.semibold, pal.text);
    const note = model.cardNote(title);
    if (note.len == 0) return y + L.card_title_h + 2;
    _ = label(doc, note, L.detail_pad + 2, y + 19, width, look.font.caption, look.weight.regular, pal.secondary);
    return y + card_head_note_h;
}

/// Rows of one card from the table; returns the next y.
fn buildCard(doc: objc.Object, y_in: f64, width: f64, page_items: []const model.Item, first: usize, count: usize, title: []const u8) f64 {
    const y = cardHead(doc, y_in, width, title);
    var total: f64 = 0;
    for (page_items[first .. first + count]) |it| total += rowHeight(it.note);
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = total });
    var ry: f64 = 0;
    for (page_items[first .. first + count], 0..) |it, i| {
        const h = rowHeight(it.note);
        var vb: [96]u8 = undefined;
        const changed = model.isChanged(it, model.valueOf(&runtime.settings, it.key, &vb));
        rowText(cd, width, ry, h, it.title, it.note, i == count - 1, controlW(it.kind) + if (changed) reset_w + 8 else 0);
        addControl(cd, width, ry, h, itemIndex(it.key), it);
        if (changed) changedMark(cd, width, ry, h, itemIndex(it.key), it);
        ry += h;
    }
    return y + total + L.detail_gap;
}

const reset_w: f64 = 48;

/// A changed row: a 6 pt teal dot before the title and a Reset button left of the control. shortcut: the button is
/// always visible on a changed row (not only on hover or focus); upgrade with a tracking area per row.
fn changedMark(cd: objc.Object, cw: f64, y: f64, h: f64, idx: usize, it: model.Item) void {
    const mid = if (it.note.len > 0) y + L.row_pad_y + 9 else y + h / 2;
    const dot = flipView(.{ .x = (L.row_pad_x - 6) / 2, .y = mid - 3, .w = 6, .h = 6 });
    dot.msgSend(void, "setWantsLayer:", .{true});
    const layer = dot.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{cgColor(wnd.palette.accent, 1)});
    layer.msgSend(void, "setCornerRadius:", .{@as(f64, 3)});
    cd.msgSend(void, "addSubview:", .{dot.value});
    const bx = cw - L.row_pad_x - controlW(it.kind) - 8 - reset_w;
    const b = setctl.button(.{ .x = bx, .y = y + (h - 22) / 2, .w = reset_w, .h = 22 }, "Reset", .normal, ctxOf(idx), cbReset);
    cd.msgSend(void, "addSubview:", .{b.value});
}

fn cbReset(ctx: ?*anyopaque, _: f64, _: bool) void {
    const key = itemOfCtx(ctx).key;
    commit(key, model.resetValue(key));
    queueRebuild();
}

fn itemIndex(key: []const u8) usize {
    for (model.items, 0..) |it, i| if (std.mem.eql(u8, it.key, key)) return i;
    return 0;
}

/// A card of read-only text rows.
fn textCard(doc: objc.Object, y: f64, width: f64, rows: []const [2][]const u8) f64 {
    var total: f64 = 0;
    for (rows) |_| total += L.note_row_h;
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = total });
    var ry: f64 = 0;
    for (rows, 0..) |r, i| {
        const pal = wnd.palette;
        _ = label(cd, r[0], L.row_pad_x, ry + L.row_pad_y, width - 2 * L.row_pad_x, look.font.body, look.weight.regular, pal.text);
        _ = label(cd, r[1], L.row_pad_x, ry + L.row_pad_y + 18, width - 2 * L.row_pad_x, look.font.caption, look.weight.regular, pal.secondary);
        if (i + 1 < rows.len) hairline(cd, L.row_pad_x, ry + L.note_row_h - look.stroke.hairline, width - L.row_pad_x);
        ry += L.note_row_h;
    }
    return y + total + L.detail_gap;
}

/// The page's tile, title and one-line summary.
pub fn header(doc: objc.Object, p: Page, width: f64) f64 {
    const pal = wnd.palette;
    const tv = tile_class().msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = L.detail_pad, .y = L.detail_pad - 2, .w = tile_head, .h = tile_head }}).msgSend(objc.Object, "autorelease", .{});
    tv.setInstanceVariable("mt_page", objc.Object.fromId(@as(u.Id, @ptrFromInt(model.pageTag(p)))));
    doc.msgSend(void, "addSubview:", .{tv.value});
    // Page titles are SF Rounded, like the app's other titles.
    const title = label(doc, p.title(), L.detail_pad + tile_head + 12, L.detail_pad - 1, width - tile_head - 12, look.font.title2, look.weight.semibold, pal.text);
    title.msgSend(void, "setFont:", .{draw.roundedFont(look.font.title2, look.weight.semibold).value});
    _ = label(doc, p.summary(), L.detail_pad + tile_head + 12, L.detail_pad + 21, width - tile_head - 12, look.font.body, look.weight.regular, pal.secondary);
    return L.detail_pad + L.header_h + 8;
}

var tile_cls: ?objc.Class = null;

// Collapsible sections of the Agents page: a header row (logo or icon, name, one status line, chevron, and for an agent its
// on/off switch) and, when open, the rows. Closed by default; the state is kept in settings-folds.txt.

const Fold = model.Fold;
var fold_open: [model.fold_count]bool = @splat(false);
var folds_loaded = false;
var fold_cls: ?objc.Class = null;
/// The text under "Trusted folders" and "Agent bar and History" headers, set when the page is built.
var fold_note: [model.fold_count][96]u8 = undefined;
var fold_note_len: [model.fold_count]usize = @splat(0);
const fold_h: f64 = 56;

fn foldsLoad() void {
    if (folds_loaded) return;
    folds_loaded = true;
    var pb: [600]u8 = undefined;
    const p = paths.foldsFile(&pb) orelse return;
    const text = paths.readAll(gpa, p) orelse return;
    defer gpa.free(text);
    fold_open = model.parseFolds(text);
}

fn foldsSave() void {
    var pb: [600]u8 = undefined;
    const p = paths.foldsFile(&pb) orelse return;
    var tb: [160]u8 = undefined;
    paths.makeParents(p);
    _ = paths.writeAll(p, model.foldsText(&tb, fold_open));
}

fn foldProvider(f: Fold) ?agents.Provider {
    return switch (f) {
        .claude => .claude,
        .codex => .codex,
        .kiro => .kiro,
        else => null,
    };
}

fn foldClass() objc.Class {
    return fold_cls orelse blk: {
        fold_cls = u.defineClass("NSView", "MTSettingsFold", "mt_fold", .{
            .{ "isFlipped", isFlipped },
            .{ "drawRect:", foldDraw },
            .{ "mouseDown:", foldDown },
            .{ "acceptsFirstMouse:", acceptsFirst },
        }, null);
        break :blk fold_cls.?;
    };
}

fn foldOf(self: u.Id) ?Fold {
    const raw = @intFromPtr(u.obj(self).getInstanceVariable("mt_fold").value);
    if (raw == 0 or raw % 8 != 0 or raw / 8 > model.fold_count) return null;
    return @enumFromInt(raw / 8 - 1);
}

fn foldDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const f = foldOf(self) orelse return;
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRound(b, L.card_radius, pal.surface, 1);
    draw.strokeRound(b, L.card_radius, pal.text, look.alpha.border, look.stroke.hairline);
    const cy = b.h / 2;
    // The mark: the agent's logo, or a coloured tile with a symbol like the page list.
    if (foldProvider(f)) |p| {
        draw.providerMark(p, 30, cy, 24, pal.text, @import("agentbar.zig").providerColor(p));
    } else {
        const hex: u32 = if (f == .bar) 0x5E5CE6 else 0x30D158;
        draw.fillRound(.{ .x = 17, .y = cy - 13, .w = 26, .h = 26 }, 7, rgb(hex), 1);
        draw.symbolAt(if (f == .bar) "dock.rectangle" else "checkmark.shield", 30, cy, 14, look.weight.medium, theme.Color.rgb(0xff, 0xff, 0xff), 1);
    }
    draw.textMid(f.title(), 54, cy - 9, b.w - 160, look.font.body + 1, pal.text, .semibold);
    var sb: [160]u8 = undefined;
    const status: []const u8 = if (foldProvider(f)) |p| blk: {
        const key: []const u8 = switch (p) {
            .claude => "info-claude",
            .codex => "info-codex",
            .kiro => "info-kiro",
        };
        if (!agents.enabled(p)) break :blk "Off";
        const t = infoText(key, &sb);
        // "Installed . signed in as x" reads as "Signed in as x" on one line.
        const sep = "signed in as ";
        if (std.mem.indexOf(u8, t, sep)) |at| {
            var out: [160]u8 = undefined;
            const r = std.fmt.bufPrint(&out, "Signed in as {s}", .{t[at + sep.len ..]}) catch t;
            @memcpy(sb[0..r.len], r);
            const plan = agents.planOf(p);
            if (plan.len == 0) break :blk sb[0..r.len];
            var pb: [200]u8 = undefined;
            const withp = std.fmt.bufPrint(&pb, "{s} \u{b7} {s}", .{ plan, r }) catch r;
            const wn = @min(withp.len, sb.len);
            @memcpy(sb[0..wn], withp[0..wn]);
            break :blk sb[0..wn];
        }
        break :blk t;
    } else fold_note[@intFromEnum(f)][0..fold_note_len[@intFromEnum(f)]];
    draw.textMid(status, 54, cy + 10, b.w - 170, look.font.caption, pal.secondary, .regular);
    draw.symbolAt(if (fold_open[@intFromEnum(f)]) "chevron.down" else "chevron.right", b.w - 24, cy, 12, look.weight.semibold, pal.secondary, 1);
}

fn foldDown(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const f = foldOf(self) orelse return;
    fold_open[@intFromEnum(f)] = !fold_open[@intFromEnum(f)];
    foldsSave();
    // Rebuilt after this click returns: the header being clicked is part of the page.
    queueRebuild();
}

fn setFoldNote(f: Fold, text: []const u8) void {
    const n = @min(text.len, fold_note[0].len);
    @memcpy(fold_note[@intFromEnum(f)][0..n], text[0..n]);
    fold_note_len[@intFromEnum(f)] = n;
}

/// The header of section `f`. An agent's header carries its on/off switch (the "Use <agent>" row). Returns the y under it.
fn foldHeader(doc: objc.Object, y: f64, width: f64, f: Fold) f64 {
    const v = foldClass().msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = L.detail_pad, .y = y, .w = width, .h = fold_h }}).msgSend(objc.Object, "autorelease", .{});
    v.setInstanceVariable("mt_fold", objc.Object.fromId(@as(u.Id, @ptrFromInt((@as(usize, @intFromEnum(f)) + 1) * 8))));
    doc.msgSend(void, "addSubview:", .{v.value});
    if (foldProvider(f) != null) {
        const key: []const u8 = switch (f) {
            .claude => "agent-enabled-claude",
            .codex => "agent-enabled-codex",
            else => "agent-enabled-kiro",
        };
        const idx = itemIndex(key);
        var vb: [32]u8 = undefined;
        const on = std.mem.eql(u8, model.valueOf(&runtime.settings, key, &vb), "true");
        const sw = setctl.toggle(.{ .x = width - 48 - setctl.switch_w, .y = (fold_h - setctl.switch_h) / 2, .w = setctl.switch_w, .h = setctl.switch_h }, on, ctxOf(idx), cbToggle);
        v.msgSend(void, "addSubview:", .{sw.value});
        ctl[idx] = sw;
    }
    return y + fold_h + (if (fold_open[@intFromEnum(f)]) look.space.md else L.detail_gap);
}

/// The agent sections, the shared bar and History, and the trusted folders. `plain` and `adv` are the page's items.
fn buildAgents(doc: objc.Object, y_in: f64, width: f64, plain: []const model.Item, adv: []const model.Item) f64 {
    foldsLoad();
    var y = y_in;
    var bar_first: usize = 0;
    var bar_n: usize = 0;
    var i: usize = 0;
    while (i < plain.len) {
        var j = i + 1;
        while (j < plain.len and std.mem.eql(u8, plain[j].card, plain[i].card)) j += 1;
        var found: ?Fold = null;
        for ([_]Fold{ .claude, .codex, .kiro }) |f| if (std.mem.eql(u8, plain[i].card, f.title())) {
            found = f;
        };
        if (found) |f| {
            y = foldHeader(doc, y, width, f);
            // The first two rows (the switch, the status) are in the header.
            if (fold_open[@intFromEnum(f)]) {
                y = buildCard(doc, y, width, plain, i + 2, j - i - 2, "");
                if (f == .claude) y = buildClaudeMulti(doc, y, width);
            }
        } else {
            bar_first = i;
            bar_n = j - i;
        }
        i = j;
    }
    setFoldNote(.bar, "Usage rings, restart, History and prompt snippets");
    y = foldHeader(doc, y, width, .bar);
    if (fold_open[@intFromEnum(Fold.bar)]) {
        if (bar_n > 0) y = buildCard(doc, y, width, plain, bar_first, bar_n, "");
        if (adv.len > 0) {
            y = disclosure(doc, y, width, adv.len);
            if (adv_open[@intFromEnum(Page.agents)]) {
                y = cardsOf(doc, y, width, adv);
                y = buildSnippets(doc, buildHistoryData(doc, y, width), width);
            }
        }
    }
    var nb: [48]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const nf = trustfile.list(arena.allocator());
    setFoldNote(.trusted, std.fmt.bufPrint(&nb, "{d} folder{s} you added", .{ nf.len, if (nf.len == 1) "" else "s" }) catch "");
    y = foldHeader(doc, y, width, .trusted);
    if (fold_open[@intFromEnum(Fold.trusted)]) y = buildTrusted(doc, y, width);
    return y;
}

// claude-multi (agent/multi.zig, ui/multiui.zig): one quiet card while it is not installed, then one row per account.

/// The extra logins changed (claude-multi listed again, or a sign-in state changed): build the Agents page again when it shows.
pub fn accountsChanged() void {
    const w = win orelse return;
    if ((current != .agents and current != .plugins) or !w.getProperty(bool, "isVisible")) return;
    queueRebuild();
}

const acct_max = multi.max_accounts;
var acct_names: [acct_max][24]u8 = undefined;
var acct_name_len: [acct_max]u8 = @splat(0);

fn buildClaudeMulti(doc: objc.Object, y_in: f64, width: f64) f64 {
    const c = &runtime.settings;
    if (!c.agent_enabled_claude) return y_in;
    // The claude-multi card lives in Settings > Plugins; here stays one line that points there (setting plugins-tab).
    if (c.plugins_tab) {
        const after = if (c.claude_multi) y_in else buildLoginsCard(doc, y_in, width);
        const cd = card(doc, .{ .x = L.detail_pad, .y = after, .w = width, .h = L.row_h });
        rowText(cd, width, 0, L.row_h, "claude-multi and extra logins are in Settings > Plugins", "", true, 120);
        const go = setctl.button(.{ .x = width - L.row_pad_x - 120, .y = (L.row_h - 24) / 2, .w = 120, .h = 24 }, "Open Plugins", .normal, null, cbOpenPlugins);
        cd.msgSend(void, "addSubview:", .{go.value});
        return after + L.row_h + L.detail_gap;
    }
    const bin = agents.multiBin();
    // "Show logins everywhere": extra logins found without claude-multi (a shell function, the setting) stay listed here.
    if (!c.claude_multi) return buildLoginsCard(doc, y_in, width);
    if (bin == null) {
        const after = buildLoginsCard(doc, y_in, width);
        if (!c.claude_multi_card) return after;
        const y_in2 = after;
        return buildMultiInstall(doc, y_in2, width);
    }
    return buildMultiAccounts(doc, y_in, width, bin);
}

/// A card that lists the extra Claude logins MeowTerm knows, whatever found them. Nothing to click: it only shows.
fn buildLoginsCard(doc: objc.Object, y_in: f64, width: f64) f64 {
    const c = &runtime.settings;
    const n: usize = agents.loginCount();
    if (!c.account_everywhere or n == 0) return y_in;
    const total = L.note_row_h * @as(f64, @floatFromInt(1 + n));
    const cd = card(doc, .{ .x = L.detail_pad, .y = y_in, .w = width, .h = total });
    rowText(cd, width, 0, L.note_row_h, "Claude logins", "Found from the setting and ~/.zshrc. MeowTerm never reads a token.", false, 20);
    var a: u8 = 1;
    while (a <= n) : (a += 1) {
        const l = agents.loginInfo(a) orelse continue;
        const ry = L.note_row_h * @as(f64, @floatFromInt(a));
        const state: []const u8 = switch (agents.authOfSlot(.{ .p = .claude, .a = a }).status) {
            .signed_in => "signed in",
            .signed_out => "signed out",
            .checking => "checking\u{2026}",
            .unknown => "state unknown",
        };
        var nb: [320]u8 = undefined;
        const note = std.fmt.bufPrint(&nb, "{s} \u{b7} {s}", .{ l.dirText(), state }) catch state;
        rowText(cd, width, ry, L.note_row_h, l.nameText(), note, a == n, 20);
    }
    return y_in + total + L.detail_gap;
}

fn buildMultiInstall(doc: objc.Object, y_in: f64, width: f64) f64 {
    {
        // C2: one card, no pop-up. Install only when this build carries the binary; Hide switches the card off for good.
        const cd = card(doc, .{ .x = L.detail_pad, .y = y_in, .w = width, .h = L.note_row_h });
        const can = multiui.bundledAvailable();
        rowText(cd, width, 0, L.note_row_h, "claude-multi", if (can) "Keeps extra Claude logins side by side. Not installed. Install copies one file to ~/.local/bin after you confirm." else "Keeps extra Claude logins side by side. Not installed, and this build does not carry a copy.", true, if (can) 190 else 80);
        const hide = setctl.button(.{ .x = width - L.row_pad_x - 70, .y = (L.note_row_h - 24) / 2, .w = 70, .h = 24 }, "Hide", .normal, null, cbMultiHide);
        cd.msgSend(void, "addSubview:", .{hide.value});
        if (can) {
            const ib = setctl.button(.{ .x = width - L.row_pad_x - 70 - 8 - 104, .y = (L.note_row_h - 24) / 2, .w = 104, .h = 24 }, "Install\u{2026}", .normal, null, cbMultiInstall);
            cd.msgSend(void, "addSubview:", .{ib.value});
        }
        return y_in + L.note_row_h + L.detail_gap;
    }
}

fn buildMultiAccounts(doc: objc.Object, y_in: f64, width: f64, bin: ?[]const u8) f64 {
    _ = bin;
    const list = agents.multiAccounts();
    const n = @min(list.len, acct_max);
    const total = L.note_row_h * @as(f64, @floatFromInt(1 + n));
    const cd = card(doc, .{ .x = L.detail_pad, .y = y_in, .w = width, .h = total });
    rowText(cd, width, 0, L.note_row_h, "Claude accounts", if (n == 0) "None yet. Add one: a tab runs claude-multi new NAME. Emails are masked." else "Listed by claude-multi. Emails are masked. MeowTerm never reads a token.", false, 130);
    const add = setctl.button(.{ .x = width - L.row_pad_x - 130, .y = (L.note_row_h - 24) / 2, .w = 130, .h = 24 }, "Add account\u{2026}", .normal, null, cbMultiAdd);
    cd.msgSend(void, "addSubview:", .{add.value});
    const now = @import("../agent/fsutil.zig").now();
    for (list[0..n], 0..) |*a, i| {
        const ry = L.note_row_h * @as(f64, @floatFromInt(1 + i));
        const nm = a.nameText();
        @memcpy(acct_names[i][0..nm.len], nm);
        acct_name_len[i] = @intCast(nm.len);
        const slot = agents.loginOfDir(a.dirText());
        const state: []const u8 = if (slot == 0) "not checked" else switch (agents.authOfSlot(.{ .p = .claude, .a = slot }).status) {
            .signed_in => "signed in",
            .signed_out => "signed out",
            .checking => "checking\u{2026}",
            .unknown => "state unknown",
        };
        var ab: [24]u8 = undefined;
        var nb: [200]u8 = undefined;
        const note = std.fmt.bufPrint(&nb, "{s}{s}{s} \u{b7} last used {s}", .{ a.emailText(), if (a.email_len > 0) " \u{b7} " else "", state, multi.agoText(&ab, now, a.last_used) }) catch state;
        var tb: [48]u8 = undefined;
        const title_ = std.fmt.bufPrint(&tb, "{s}  (borrowed)", .{nm}) catch nm;
        rowText(cd, width, ry, L.note_row_h, title_, note, i + 1 == n, 190);
        const more = setctl.button(.{ .x = width - L.row_pad_x - 74, .y = ry + (L.note_row_h - 24) / 2, .w = 74, .h = 24 }, "More\u{2026}", .normal, @ptrFromInt(i + 1), cbMultiMore);
        cd.msgSend(void, "addSubview:", .{more.value});
        const signed_out = slot != 0 and agents.authOfSlot(.{ .p = .claude, .a = slot }).status == .signed_out;
        const lbl: []const u8 = if (signed_out) "Sign in" else "Open tab";
        const open = setctl.button(.{ .x = width - L.row_pad_x - 74 - 8 - 90, .y = ry + (L.note_row_h - 24) / 2, .w = 90, .h = 24 }, lbl, .normal, @ptrFromInt(i + 1 + (if (signed_out) @as(usize, 100) else 0)), cbMultiOpen);
        cd.msgSend(void, "addSubview:", .{open.value});
    }
    return y_in + total + L.detail_gap;
}

var phone_ids: [8][8]u8 = undefined;

fn cbPhoneRevoke(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx) - 1;
    if (i < 8) remote.revokeDevice(&phone_ids[i]);
    queueRebuild();
}

fn cbPhoneInput(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx) - 1;
    if (i >= 8) return;
    var dv: [8]remote.DeviceView = undefined;
    const n = remote.deviceList(&dv);
    for (dv[0..n]) |d| if (std.mem.eql(u8, &d.id, &phone_ids[i])) remote.setDeviceInput(&d.id, !d.input);
    queueRebuild();
}

/// The paired phones: name, last seen, an Input switch and Revoke for each.
fn buildPhoneDevices(doc: objc.Object, y_in: f64, width: f64) f64 {
    var dv: [8]remote.DeviceView = undefined;
    const n = remote.deviceList(&dv);
    var y = cardHead(doc, y_in, width, "Paired phones");
    const rows: usize = @max(n, 1);
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h * @as(f64, @floatFromInt(rows)) });
    if (n == 0) rowText(cd, width, 0, L.note_row_h, "No phone paired", "Show a pairing code, then scan it with the phone camera.", true, 0);
    const now = @import("../agent/fsutil.zig").now();
    for (dv[0..n], 0..) |d, i| {
        const ry = L.note_row_h * @as(f64, @floatFromInt(i));
        phone_ids[i] = d.id;
        var nb: [120]u8 = undefined;
        const note = std.fmt.bufPrint(&nb, "{s} \u{b7} seen {d} min ago \u{b7} {s}", .{ if (d.connected) "Connected" else "Not connected", @divTrunc(@max(now - d.last_seen, 0), 60), if (d.input) "can type" else "read-only" }) catch "";
        rowText(cd, width, ry, L.note_row_h, d.name[0..d.name_len], note, i + 1 == n, 200);
        const rv = setctl.button(.{ .x = width - L.row_pad_x - 70, .y = ry + (L.note_row_h - 24) / 2, .w = 70, .h = 24 }, "Revoke", .danger, @ptrFromInt(i + 1), cbPhoneRevoke);
        cd.msgSend(void, "addSubview:", .{rv.value});
        const inp = setctl.button(.{ .x = width - L.row_pad_x - 70 - 8 - 96, .y = ry + (L.note_row_h - 24) / 2, .w = 96, .h = 24 }, if (d.input) "Input: on" else "Input: off", .normal, @ptrFromInt(i + 1), cbPhoneInput);
        cd.msgSend(void, "addSubview:", .{inp.value});
    }
    y += L.note_row_h * @as(f64, @floatFromInt(rows));
    return y + L.detail_gap;
}

fn cbOpenPlugins(_: ?*anyopaque, _: f64, _: bool) void {
    select(.plugins);
}

fn cbMultiHide(_: ?*anyopaque, _: f64, _: bool) void {
    commit("claude-multi-card", "false");
}

fn cbMultiInstall(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.install(win orelse return);
}

fn cbMultiAdd(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.add(win orelse return);
}

fn cbMultiOpen(ctx: ?*anyopaque, _: f64, _: bool) void {
    const v = @intFromPtr(ctx.?);
    const sign = v > 100;
    const i = (if (sign) v - 100 else v) - 1;
    if (i >= acct_max) return;
    multiui.open(acct_names[i][0..acct_name_len[i]], sign);
}

fn cbMultiMore(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx.?) - 1;
    const w = win orelse return;
    if (i >= acct_max) return;
    const view = w.getProperty(objc.Object, "contentView");
    // Under the pointer: the click that made this call.
    const at = view.msgSend(u.Point, "convertPoint:fromView:", .{ w.getProperty(u.Point, "mouseLocationOutsideOfEventStream"), @as(?*anyopaque, null) });
    multiui.rowMenu(w, view, at, acct_names[i][0..acct_name_len[i]]);
}

/// Opens Settings > Agents with `p`'s section open (a click on its ring or chip).
pub fn showAgent(p: agents.Provider) void {
    foldsLoad();
    const f: Fold = switch (p) {
        .claude => .claude,
        .codex => .codex,
        .kiro => .kiro,
    };
    fold_open[@intFromEnum(f)] = true;
    foldsSave();
    const existed = win != null;
    show(.agents);
    if (existed) rebuildCurrent();
}

fn tile_class() objc.Class {
    return tile_cls orelse blk: {
        tile_cls = u.defineClass("NSView", "MTSettingsTile", "mt_page", .{ .{ "isFlipped", isFlipped }, .{ "drawRect:", tileDraw } }, null);
        break :blk tile_cls.?;
    };
}

fn tileDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = model.pageOfTag(@intFromPtr(u.obj(self).getInstanceVariable("mt_page").value)) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    drawTile(p, b.w / 2, b.h / 2, b.w);
}

/// Cards for `all` items of the page, grouped by card, in table order.
fn cardsOf(doc: objc.Object, y_in: f64, width: f64, all: []const model.Item) f64 {
    var y = y_in;
    var i: usize = 0;
    while (i < all.len) {
        var j = i + 1;
        while (j < all.len and std.mem.eql(u8, all[j].card, all[i].card)) j += 1;
        y = buildCard(doc, y, width, all, i, j - i, all[i].card);
        i = j;
    }
    return y;
}

/// The page's plain cards, then (when it has any) a disclosure row and the Advanced cards under it.
fn buildItemsPage(p: Page, doc: objc.Object, width: f64) f64 {
    var y = header(doc, p, width);
    var buf: [96]model.Item = undefined;
    const its = model.itemsOf(p, &buf);
    var plain: [96]model.Item = undefined;
    var adv: [96]model.Item = undefined;
    var np: usize = 0;
    var na: usize = 0;
    for (its) |it| {
        if (it.advanced) {
            adv[na] = it;
            na += 1;
        } else {
            plain[np] = it;
            np += 1;
        }
    }
    if (p == .agents) return buildAgents(doc, y, width, plain[0..np], adv[0..na]);
    y = cardsOf(doc, y, width, plain[0..np]);
    if (p == .phone) y = buildPhoneDevices(doc, y, width);
    if (na == 0) return y;
    y = disclosure(doc, y, width, na);
    if (adv_open[@intFromEnum(p)]) y = cardsOf(doc, y, width, adv[0..na]);
    return y;
}

/// The Plugins page: the list and the detail (ui/pluginsui.zig), then the page's own switches in a collapsed Advanced group.
fn buildPlugins(doc: objc.Object, width: f64) f64 {
    var y = header(doc, .plugins, width);
    y = pluginsui.build(doc, y, width);
    var buf: [96]model.Item = undefined;
    var adv: [8]model.Item = undefined;
    var na: usize = 0;
    for (model.itemsOf(.plugins, &buf)) |it| if (it.advanced and na < adv.len) {
        adv[na] = it;
        na += 1;
    };
    if (na == 0) return y;
    y = disclosure(doc, y, width, na);
    if (adv_open[@intFromEnum(Page.plugins)]) y = cardsOf(doc, y, width, adv[0..na]);
    return y;
}

fn buildTabs(doc: objc.Object, width: f64) f64 {
    var y = buildItemsPage(.tabs, doc, width);
    _ = label(doc, "Groups", L.detail_pad + 2, y, width, look.font.body, look.weight.semibold, wnd.palette.text);
    y += L.card_title_h + 2;
    y = textCard(doc, y, width, &.{
        .{ "Make a group", "Right-click a tab \u{25B8} Add Tab to Group, or hold a dragged tab on another tab's middle." },
        .{ "Edit a group", "Right-click its header (or its chip in the top row): name, colour and icon." },
    });
    return y;
}

// The Advanced disclosure row

fn discDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const open = adv_open[@intFromEnum(current)];
    const hot = disc_hot;
    if (hot) draw.fillRound(b, look.radius.control, pal.surface_hover, 0.6);
    draw.symbolAt(if (open) "chevron.down" else "chevron.right", 16, b.h / 2, 11, look.weight.semibold, if (hot) pal.text else pal.secondary, 1);
    draw.textMid("Advanced", 32, b.h / 2, 140, look.font.body, pal.text, .semibold);
    draw.textMid(if (open) "Rarely used. Click to hide." else "Extra flags and niche toggles.", 112, b.h / 2, b.w - 120, look.font.caption, pal.secondary, .regular);
}

var disc_hot = false;

fn discHover(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const e = u.obj(ev);
    disc_hot = e.getProperty(u64, "type") == 8; // mouse entered
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn discDown(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const i = @intFromEnum(current);
    adv_open[i] = !adv_open[i];
    disc_hot = false;
    // Rebuilt after this click returns: the row being clicked is part of the page.
    queueRebuild();
}

fn disclosure(doc: objc.Object, y: f64, width: f64, count: usize) f64 {
    _ = count;
    const v = disc_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = L.detail_pad, .y = y, .w = width, .h = disclosure_h }}).msgSend(objc.Object, "autorelease", .{});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    doc.msgSend(void, "addSubview:", .{v.value});
    return y + disclosure_h + L.detail_gap - 4;
}

fn buildHistoryData(doc: objc.Object, y_in: f64, width: f64) f64 {
    // History data: the one-time import of the reference design's stars, names, archive and delete lists.
    const y = cardHead(doc, y_in, width, "History data");
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    rowText(cd, width, 0, L.note_row_h, "Import previous history", "Reads the stars, names, archive and delete lists of the earlier app. Its files are not changed.", true, 90);
    const b = setctl.button(.{ .x = width - L.row_pad_x - 90, .y = (L.note_row_h - 24) / 2, .w = 90, .h = 24 }, "Import…", .normal, null, cbImportKore);
    cd.msgSend(void, "addSubview:", .{b.value});
    return y + L.note_row_h + L.detail_gap;
}

/// Prompt snippets: where the file is, what it holds now (names only, read-only), and a button that opens it in a tab.
fn buildSnippets(doc: objc.Object, y_in: f64, width: f64) f64 {
    const y = cardHead(doc, y_in, width, "Prompt snippets");
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var pb: [600]u8 = undefined;
    const list: []snippets.Snippet = if (paths.snippetsFile(&pb)) |p| (if (paths.readAll(a, p)) |bytes| snippets.parse(a, bytes) else &.{}) else &.{};
    var nb: [320]u8 = undefined;
    var n: usize = 0;
    for (list) |sn| {
        const sep: []const u8 = if (n > 0) ", " else "";
        const t = std.fmt.bufPrint(nb[n..], "{s}{s}", .{ sep, sn.name }) catch break;
        n += t.len;
        if (n > 200) break;
    }
    var note: [420]u8 = undefined;
    const text = if (list.len == 0)
        std.fmt.bufPrint(&note, "~/.config/meowterm/snippets.toml. No snippets yet: the Snippets chip in the agent bar pastes them into the prompt.", .{}) catch ""
    else
        std.fmt.bufPrint(&note, "{d} in ~/.config/meowterm/snippets.toml: {s}", .{ list.len, nb[0..n] }) catch "";
    rowText(cd, width, 0, L.note_row_h, "Snippets file", text, true, 110);
    const b = setctl.button(.{ .x = width - L.row_pad_x - 110, .y = (L.note_row_h - 24) / 2, .w = 110, .h = 24 }, "Open file", .normal, null, cbOpenSnippets);
    cd.msgSend(void, "addSubview:", .{b.value});
    return y + L.note_row_h + L.detail_gap;
}

// Permissions: one row per macOS permission MeowTerm uses (app/perms.zig), re-read when the page opens, when the app comes
// to the front and on Refresh.

/// The page's data changed (notification status really changed, or Refresh was pressed): build it again. Never asks the
/// system for anything, so a build cannot cause another build. A closed window does nothing.
pub fn permissionsChanged() void {
    if (!permsPageShown()) return;
    queueRebuild();
}

/// The app came to the front or the page was opened: ask the system again, and build again for the folder probes.
pub fn permissionsActivated() void {
    if (!permsPageShown()) return;
    perms.refreshNotifications();
    // `show` brought the app to the front and built or queued the page itself: that activation needs no second build.
    // shortcut: the skip lapses after 3 s, so a notification that never comes costs one later activation a rebuild at most.
    if (fsutil.now() <= skip_activation_until) {
        skip_activation_until = 0;
        return;
    }
    queueRebuild();
}

var skip_activation_until: i64 = 0;

/// The page was just opened. `select` built it when it was not cached, so only a cached page is built again.
fn permissionsOpened(was_cached: bool) void {
    if (!permsPageShown()) return;
    perms.refreshNotifications();
    if (was_cached) queueRebuild();
}

fn permsPageShown() bool {
    const w = win orelse return false;
    return current == .permissions and w.getProperty(bool, "isVisible");
}

fn permsChip(parent: objc.Object, x: f64, y: f64, w: f64, text: []const u8, c: theme.Color) void {
    const v = flipView(.{ .x = x, .y = y, .w = w, .h = 20 });
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{cgColor(c, 0.18)});
    layer.msgSend(void, "setCornerRadius:", .{@as(f64, 10)});
    parent.msgSend(void, "addSubview:", .{v.value});
    const t = label(v, text, 0, 2, w, look.font.caption, look.weight.medium, c);
    t.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // centre
}

fn permsRows(doc: objc.Object, y: f64, width: f64, title_: []const u8, kinds: []const perms.Kind) f64 {
    const pal = wnd.palette;
    const yy = cardHead(doc, y, width, title_);
    const total = L.note_row_h * @as(f64, @floatFromInt(kinds.len));
    const cd = card(doc, .{ .x = L.detail_pad, .y = yy, .w = width, .h = total });
    for (kinds, 0..) |k, i| {
        const ry = L.note_row_h * @as(f64, @floatFromInt(i));
        const st = perms.status(k);
        const chip_w: f64 = 104;
        const btn_w: f64 = 118;
        rowText(cd, width, ry, L.note_row_h, perms.title(k), if (st == .unknown) perms.how(k) else perms.why(k), i + 1 == kinds.len, chip_w + btn_w + 16);
        const col = switch (st) {
            .granted => pal.success,
            .not_granted => pal.danger,
            .not_asked => pal.warning,
            .unknown => pal.tertiary,
        };
        permsChip(cd, width - L.row_pad_x - btn_w - 8 - chip_w, ry + (L.note_row_h - 20) / 2, chip_w, st.text(), col);
        const b = setctl.button(.{ .x = width - L.row_pad_x - btn_w, .y = ry + (L.note_row_h - 24) / 2, .w = btn_w, .h = 24 }, perms.buttonLabel(k, st), .normal, @ptrFromInt(@as(usize, @intFromEnum(k)) + 1), cbPerm);
        cd.msgSend(void, "addSubview:", .{b.value});
    }
    return yy + total + L.detail_gap;
}

fn buildPermissions(doc: objc.Object, width: f64) f64 {
    var y = header(doc, .permissions, width);
    perms.on_change = permissionsChanged;
    if (runtime.settings.permissions_health) {
        // W7: one quiet row. Each permission is asked once from the app (the Welcome card or the buttons below); after that this
        // row is the only reminder.
        var granted: [perms.all.len]bool = undefined;
        var optional: [perms.all.len]bool = undefined;
        var names: [perms.all.len][]const u8 = undefined;
        for (perms.all, 0..) |k, i| {
            granted[i] = perms.status(k) == .granted;
            optional[i] = k == .full_disk;
            names[i] = perms.title(k);
        }
        var hb: [240]u8 = undefined;
        const line = onboard.healthLine(&hb, &names, &granted, &optional);
        const hc = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
        rowText(hc, width, 0, L.note_row_h, "Permissions health", line, true, 110);
        const rv = setctl.button(.{ .x = width - L.row_pad_x - 110, .y = (L.note_row_h - 24) / 2, .w = 110, .h = 24 }, "Review\u{2026}", .normal, null, cbPermReview);
        hc.msgSend(void, "addSubview:", .{rv.value});
        y += L.note_row_h + L.detail_gap;
    }
    const top = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    rowText(top, width, 0, L.note_row_h, "Check again", "Read when this page opens and when MeowTerm comes to the front.", true, 100);
    const rb = setctl.button(.{ .x = width - L.row_pad_x - 100, .y = (L.note_row_h - 24) / 2, .w = 100, .h = 24 }, "Refresh", .normal, null, cbPermRefresh);
    top.msgSend(void, "addSubview:", .{rb.value});
    y += L.note_row_h + L.detail_gap;
    y = permsRows(doc, y, width, "Notifications", &.{.notifications});
    y = permsRows(doc, y, width, "Files and folders", &.{ .desktop, .documents, .downloads });
    y = permsRows(doc, y, width, "Full Disk Access", &.{.full_disk});
    y = textCard(doc, y, width, &.{
        .{ "Not listed", "Accessibility, Automation, Microphone, Camera, Screen Recording and Local Network: MeowTerm's code does not use them." },
    });
    return y;
}

fn cbPermReview(_: ?*anyopaque, _: f64, _: bool) void {
    @import("onboarding.zig").show();
}

fn cbPerm(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx.?) - 1;
    if (i >= perms.all.len) return;
    const k = perms.all[i];
    perms.act(k, perms.status(k));
    queueRebuild();
}

/// A click always builds again: unlike an activation it never falls inside the skip window of `show`.
fn cbPermRefresh(_: ?*anyopaque, _: f64, _: bool) void {
    if (!permsPageShown()) return;
    perms.refreshNotifications();
    queueRebuild();
}

// Trusted folders: the folders the user added, with what Claude's config says about each. Nothing is listed or trusted
// by itself; Add folder asks first, and Claude's own file changes only through "Trust in Claude" and its confirm.

const trusted_max = 24;
var trusted_rows: [trusted_max][1100]u8 = undefined;
var trusted_len: [trusted_max]usize = @splat(0);

fn trustDone() void {
    queueRebuild();
}

fn buildTrusted(doc: objc.Object, y_in: f64, width: f64) f64 {
    // The section header above names it; this is the card.
    const y = y_in;
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const list = trustfile.list(arena.allocator());
    const n = @min(list.len, trusted_max);
    const total = L.note_row_h * @as(f64, @floatFromInt(1 + n));
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = total });
    rowText(cd, width, 0, L.note_row_h, "Add a folder", "Only folders you add. The home folder and folders above it are refused.", n == 0, 120);
    const add = setctl.button(.{ .x = width - L.row_pad_x - 120, .y = (L.note_row_h - 24) / 2, .w = 120, .h = 24 }, "Add folder\u{2026}", .normal, null, cbTrustAdd);
    cd.msgSend(void, "addSubview:", .{add.value});
    for (list[0..n], 0..) |folder, i| {
        const len = @min(folder.len, trusted_rows[i].len);
        @memcpy(trusted_rows[i][0..len], folder[0..len]);
        trusted_len[i] = len;
        const ry = L.note_row_h * @as(f64, @floatFromInt(1 + i));
        const st = trustfile.claudeStatus(folder);
        var nb: [220]u8 = undefined;
        const note = std.fmt.bufPrint(&nb, "Claude: {s}. Kiro: trusted by MeowTerm (--trust-workspace).", .{switch (st) {
            .trusted => "trusted",
            .trusted_by_parent => "trusted through a folder above",
            .not_trusted => "not trusted",
            .unknown => "unknown (config not readable)",
        }}) catch "";
        rowText(cd, width, ry, L.note_row_h, folder, note, i + 1 == n, 230);
        const rm = setctl.button(.{ .x = width - L.row_pad_x - 70, .y = ry + (L.note_row_h - 24) / 2, .w = 70, .h = 24 }, "Remove", .normal, @ptrFromInt(i + 1), cbTrustRemove);
        cd.msgSend(void, "addSubview:", .{rm.value});
        if (st == .not_trusted) {
            const tb = setctl.button(.{ .x = width - L.row_pad_x - 70 - 8 - 130, .y = ry + (L.note_row_h - 24) / 2, .w = 130, .h = 24 }, "Trust in Claude", .normal, @ptrFromInt(i + 1), cbTrustClaude);
            cd.msgSend(void, "addSubview:", .{tb.value});
        }
    }
    return y + total + L.detail_gap;
}

fn cbTrustAdd(_: ?*anyopaque, _: f64, _: bool) void {
    const ns = win orelse return;
    trustflow.addFolder(ns, trustDone);
}

fn cbTrustRemove(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx.?) - 1;
    if (i >= trusted_max) return;
    trustflow.remove(trusted_rows[i][0..trusted_len[i]]);
    trustDone();
}

fn cbTrustClaude(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx.?) - 1;
    const ns = win orelse return;
    if (i >= trusted_max) return;
    trustflow.trustFolder(ns, .claude, trusted_rows[i][0..trusted_len[i]], trustDone);
}

fn cbOpenSnippets(_: ?*anyopaque, _: f64, _: bool) void {
    const w = wnd.current() orelse return overlay.alert(win.?, "No terminal window", "Open a terminal window first; the file opens in a tab of it.");
    @import("agentbar.zig").openSnippetsFile(w);
}

// Text

fn buildText(doc: objc.Object, width: f64) f64 {
    const pal = wnd.palette;
    var y = header(doc, .text, width);
    // Live preview: the terminal font at the interface's size, on the theme's own colours.
    y = cardHead(doc, y, width, "Preview");
    const pv = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = preview_h });
    pv.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{cgColor(pal.background, 1)});
    const size = @min(look.font.body * look.scale, 22);
    const lines = [3][]const u8{ "~/Developer/meowterm  main", "\u{276F} zig build", "Build Summary: 8/8 steps succeeded" };
    const colors = [3]theme.Color{ pal.secondary, pal.accent, pal.success };
    for (lines, 0..) |ln, i| {
        const tf = label(pv, ln, 18, 16 + @as(f64, @floatFromInt(i)) * (size + 12), width - 36, size, look.weight.regular, colors[i]);
        sample_fields[i] = tf;
    }
    y += preview_h + L.detail_gap;
    // Text size: the whole-UI zoom of this display.
    y = cardHead(doc, y, width, "Size and font");
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    rowText(cd, width, 0, L.note_row_h, "Text size", "The whole interface. Same as ⌘= and ⌘-.", true, L.control_w);
    const sl = setctl.slider(.{ .x = width - L.row_pad_x - L.control_w, .y = (L.note_row_h - 20) / 2, .w = L.control_w - 64, .h = 20 }, 60, 250, 10, @floatFromInt(zoom_model.percent(look.scale)), null, cbZoom);
    cd.msgSend(void, "addSubview:", .{sl.value});
    var tb: [16]u8 = undefined;
    zoom_label = label(cd, std.fmt.bufPrint(&tb, "{d}%", .{zoom_model.percent(look.scale)}) catch "100%", width - L.row_pad_x - 58, (L.note_row_h - 18) / 2, 58, look.font.label, look.weight.regular, pal.secondary);
    zoom_label.?.msgSend(void, "setAlignment:", .{@as(i64, 2)});
    y += L.note_row_h + L.detail_gap;
    // Code font: the fixed-pitch families that are installed.
    const cf = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    rowText(cf, width, 0, L.note_row_h, "Code font", "Code, the editor and the terminal. New text changes at once.", true, L.control_w);
    loadFonts();
    const cur = runtime.settings.font_family orelse "";
    var labels: std.ArrayList([]const u8) = .empty;
    defer labels.deinit(gpa);
    labels.append(gpa, "Ghostty's font") catch {};
    var sel: usize = 0;
    for (font_names.items, 0..) |n, i| {
        labels.append(gpa, n) catch {};
        if (std.mem.eql(u8, n, cur)) sel = i + 1;
    }
    const pb = overlay.makePopupButton(.{ .x = width - L.row_pad_x - L.control_w, .y = (L.note_row_h - 24) / 2, .w = L.control_w, .h = 24 }, labels.items, sel, null, onFont);
    cf.msgSend(void, "addSubview:", .{pb.value});
    setSampleFont(cur);
    y += L.note_row_h + L.detail_gap;
    // "Redraw everything".
    var rb: [4]model.Item = undefined;
    const rs = model.itemsOf(.text, &rb);
    if (rs.len > 0) y = buildCard(doc, y, width, rs, 0, rs.len, rs[0].card);
    return y;
}

fn loadFonts() void {
    for (font_names.items) |n| gpa.free(n);
    font_names.clearRetainingCapacity();
    const fm = u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{});
    const fams = fm.getProperty(objc.Object, "availableFontFamilies");
    const n = fams.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const fam = fams.msgSend(objc.Object, "objectAtIndex:", .{i});
        const f = fm.msgSend(u.Id, "fontWithFamily:traits:weight:size:", .{ fam.value, @as(u64, 0), @as(i64, 5), @as(f64, 12) });
        if (f == null) continue;
        if (!u.obj(f).getProperty(bool, "isFixedPitch")) continue;
        const name = gpa.dupe(u8, u.utf8(fam)) catch continue;
        font_names.append(gpa, name) catch gpa.free(name);
    }
}

fn setSampleFont(family: []const u8) void {
    const size = @min(look.font.body * look.scale, 22);
    var f: u.Id = null;
    if (family.len > 0) {
        const fm = u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{});
        f = fm.msgSend(u.Id, "fontWithFamily:traits:weight:size:", .{ u.strn(family).value, @as(u64, 0), @as(i64, 5), size });
    }
    if (f == null) f = u.cls("NSFont").msgSend(u.Id, "monospacedSystemFontOfSize:weight:", .{ size, @as(f64, 0) });
    for (sample_fields) |maybe| if (maybe) |sf| sf.msgSend(void, "setFont:", .{f});
}

// Shortcuts and About

fn buildShortcuts(doc: objc.Object, width: f64) f64 {
    const pal = wnd.palette;
    var y = header(doc, .shortcuts, width);
    const all = keys.entries();
    var count: usize = 0;
    for (all) |e| if (e.action != .none) {
        count += 1;
    };
    const row_h: f64 = L.shortcut_row_h;
    const lines = model.twoLine(row_h, look.font.body + 5, look.font.caption + 5);
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = @as(f64, @floatFromInt(count)) * row_h });
    var ry: f64 = 0;
    var n: usize = 0;
    for (all) |e| {
        if (e.action == .none) continue;
        n += 1;
        var tb: [48]u8 = undefined;
        var kb: [48]u8 = undefined;
        _ = label(cd, keys.actionTitle(e.action, &tb), L.row_pad_x, ry + lines[0], width - L.control_w, look.font.body, look.weight.regular, pal.text);
        _ = label(cd, if (keys.isDefault(e)) "MeowTerm default" else "MeowTerm config", L.row_pad_x, ry + lines[1], width - L.control_w, look.font.caption, look.weight.regular, pal.secondary);
        const k = label(cd, keys.formatTrigger(e.trigger, &kb), width - L.row_pad_x - L.shortcut_key_w, ry + @floor((row_h - (look.font.label + 5)) / 2), L.shortcut_key_w, look.font.label, look.weight.regular, pal.secondary);
        k.msgSend(void, "setAlignment:", .{@as(i64, 2)});
        k.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "monospacedDigitSystemFontOfSize:weight:", .{ look.font.label, @as(f64, 0) }).value});
        if (n < count) hairline(cd, L.row_pad_x, ry + row_h - look.stroke.hairline, width - L.row_pad_x);
        ry += row_h;
    }
    y += ry + L.detail_gap;
    const ac = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    rowText(ac, width, 0, L.note_row_h, "App Shortcuts", "macOS can rebind menu items for MeowTerm.", true, L.control_w);
    const b = setctl.button(.{ .x = width - L.row_pad_x - L.control_w, .y = (L.note_row_h - 24) / 2, .w = L.control_w, .h = 24 }, "Open Keyboard Settings…", .normal, null, cbKeyboard);
    ac.msgSend(void, "addSubview:", .{b.value});
    return y + L.note_row_h + L.detail_gap;
}

// Resources: live memory figures, refreshed every two seconds while the page is in front.

const res_rows = [_][]const u8{ "Physical RAM", "RAM in use", "RAM available", "Swap used", "MeowTerm memory", "Memory pressure" };
var res_vals: [res_rows.len]?objc.Object = @splat(null);
var res_armed = false;

fn setRes(i: usize, text: []const u8) void {
    const v = res_vals[i] orelse return;
    v.msgSend(void, "setStringValue:", .{u.strn(text).value});
}

fn refreshResources() void {
    const snap = resources.read();
    var b: [6][32]u8 = undefined;
    setRes(0, resources.bytesText(&b[0], snap.total));
    setRes(1, resources.bytesText(&b[1], snap.used()));
    setRes(2, resources.bytesText(&b[2], snap.available));
    var sw: [72]u8 = undefined;
    const swap = if (snap.swap_used != null and snap.swap_total != null)
        std.fmt.bufPrint(&sw, "{s} of {s}", .{ resources.bytesText(&b[3], snap.swap_used), resources.bytesText(&b[4], snap.swap_total) }) catch "-"
    else
        "-";
    setRes(3, swap);
    setRes(4, resources.bytesText(&b[5], snap.app));
    setRes(5, if (snap.pressure) |p| p.label() else "-");
}

fn resTick(_: ?*anyopaque) callconv(.c) void {
    res_armed = false;
    const w = win orelse return;
    if (current != .resources or !w.getProperty(bool, "isVisible") or res_vals[0] == null) return;
    refreshResources();
    armRes();
}

fn armRes() void {
    if (res_armed) return;
    res_armed = true;
    u.onMainAfter(2000, null, resTick);
}

fn buildResources(doc: objc.Object, width: f64) f64 {
    const pal = wnd.palette;
    var y = header(doc, .resources, width);
    const row_h: f64 = 34;
    const total = row_h * @as(f64, @floatFromInt(res_rows.len));
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = total });
    for (res_rows, 0..) |name, i| {
        const ry = row_h * @as(f64, @floatFromInt(i));
        _ = label(cd, name, L.row_pad_x, ry + 9, width / 2, look.font.body, look.weight.regular, pal.text);
        const v = label(cd, "-", width / 2, ry + 9, width / 2 - L.row_pad_x, look.font.body, look.weight.regular, pal.secondary);
        v.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // right
        res_vals[i] = v;
        if (i + 1 < res_rows.len) hairline(cd, L.row_pad_x, ry + row_h - look.stroke.hairline, width - L.row_pad_x);
    }
    y += total + L.detail_gap;
    refreshResources();
    var buf: [16]model.Item = undefined;
    y = cardsOf(doc, y, width, model.itemsOf(.resources, &buf));
    _ = label(doc, "What the guard controls", L.detail_pad + 2, y, width, look.font.body, look.weight.semibold, pal.text);
    y += L.card_title_h + 2;
    y = textCard(doc, y, width, &.{
        .{ "Paused while memory is short", "The message counts in History. A search you type and a Rescan you ask for still run." },
        .{ "A note, never a refusal", "A new chat started under memory pressure adds a note to the notifications centre and starts anyway. Terminals and agents are never limited." },
        .{ "Never touched", "Running agents, shells and other apps are never killed, suspended or capped. There is no hard RAM cap." },
    });
    armRes();
    return y;
}

/// The Updates page: the settings, then the running version, the last check and what the updater is doing.
/// Hash of the three rows the Updates page shows; the download tick (4 per second) changes none of them.
var updates_sig: u64 = 0;

fn updatesSig(tb: []u8, sb: []u8) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(updater.currentVersion());
    h.update(updater.lastCheckText(tb));
    h.update(updater.statusLine(sb));
    return h.final();
}

fn buildUpdates(doc: objc.Object, width: f64) f64 {
    var y = buildItemsPage(.updates, doc, width);
    var tb: [40]u8 = undefined;
    var sb: [160]u8 = undefined;
    updates_sig = updatesSig(&tb, &sb);
    y = textCard(doc, y, width, &.{
        .{ "Current version", updater.currentVersion() },
        .{ "Last checked", updater.lastCheckText(&tb) },
        .{ "Status", updater.statusLine(&sb) },
    });
    return y;
}

/// The updater's state changed: the Updates page shows it, so it is built again when it is the page in front.
pub fn updatesChanged() void {
    if (win == null) return;
    var tb: [40]u8 = undefined;
    var sb: [160]u8 = undefined;
    if (!model.updatesRebuildWanted(current == .updates, search_view != null, updatesSig(&tb, &sb) != updates_sig)) return;
    queueRebuild();
}

fn buildAbout(doc: objc.Object, width: f64) f64 {
    const pal = wnd.palette;
    var y = header(doc, .about, width);
    const cd = card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = 150 });
    const logo = logoView(.{ .x = L.row_pad_x + 4, .y = 24, .w = L.logo, .h = L.logo });
    cd.msgSend(void, "addSubview:", .{logo.value});
    _ = label(cd, "MeowTerm", L.row_pad_x + L.logo + 20, 30, 300, look.font.display, look.weight.semibold, pal.text);
    _ = label(cd, "Version " ++ build_options.version ++ " (build " ++ build_options.build_number ++ "). A terminal workspace in Zig on libghostty.", L.row_pad_x + L.logo + 20, 76, width - 120, look.font.body, look.weight.regular, pal.secondary);
    _ = label(cd, "Uses the Ghostty terminal engine (MIT).", L.row_pad_x + L.logo + 20, 98, width - 120, look.font.caption, look.weight.regular, pal.tertiary);
    y += 150 + L.detail_gap;
    return y;
}

var image_class: ?objc.Class = null;

fn logoDraw(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    draw.appIcon(.{ .x = 0, .y = 0, .w = L.logo, .h = L.logo });
}

fn logoView(frame: u.Rect) objc.Object {
    const cls = image_class orelse blk: {
        image_class = u.defineClass("NSView", "MTLogoView", null, .{ .{ "isFlipped", isFlipped }, .{ "drawRect:", logoDraw } }, null);
        break :blk image_class.?;
    };
    return cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame}).msgSend(objc.Object, "autorelease", .{});
}

fn buildPage(p: Page) objc.Object {
    const width = detail_w - 2 * L.detail_pad;
    const sv = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = detail_w, .h = detail_h }}).msgSend(objc.Object, "autorelease", .{});
    u.overlayScroller(sv);
    const doc = flipView(.{ .x = 0, .y = 0, .w = detail_w, .h = 100 });
    const end = switch (p) {
        .tabs => buildTabs(doc, width),
        .text => buildText(doc, width),
        .shortcuts => buildShortcuts(doc, width),
        .about => buildAbout(doc, width),
        .updates => buildUpdates(doc, width),
        .resources => buildResources(doc, width),
        .permissions => buildPermissions(doc, width),
        .plugins => buildPlugins(doc, width),
        else => buildItemsPage(p, doc, width),
    };
    fillScroll(sv, doc, end);
    return sv;
}

fn fillScroll(sv: objc.Object, doc: objc.Object, end: f64) void {
    doc.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = detail_w, .h = @max(end + L.detail_pad, detail_h) }});
    sv.msgSend(void, "setDocumentView:", .{doc.value});
    sv.msgSend(void, "setHasVerticalScroller:", .{true});
    sv.msgSend(void, "setDrawsBackground:", .{false});
    sv.msgSend(void, "setAutohidesScrollers:", .{true});
    updateEnabled();
}

// Search

fn query() []const u8 {
    return std.mem.trim(u8, query_buf[0..query_len], " ");
}

fn onSearchChange(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const tf = u.obj(note).getProperty(objc.Object, "object");
    const s = u.utf8(tf.msgSend(objc.Object, "stringValue", .{}));
    query_len = @min(s.len, query_buf.len);
    @memcpy(query_buf[0..query_len], s[0..query_len]);
    u.onMain(null, searchCb);
}

/// Every row of every page that matches the query, under its page's name, in table order.
fn buildSearch(width: f64) f64 {
    const pal = wnd.palette;
    const doc = flipView(.{ .x = 0, .y = 0, .w = detail_w, .h = 100 });
    var y: f64 = L.detail_pad;
    _ = label(doc, "Search results", L.detail_pad + 2, y, width, look.font.title2, look.weight.semibold, pal.text);
    y += 36;
    var any = false;
    for (model.pages) |p| {
        var hits: [model.items.len]model.Item = undefined;
        var n: usize = 0;
        for (model.items) |it| if (it.page == p and model.matches(it, query())) {
            hits[n] = it;
            n += 1;
        };
        if (n == 0) continue;
        any = true;
        _ = label(doc, p.title(), L.detail_pad + 2, y, width, look.font.caption, look.weight.semibold, pal.secondary);
        y += 20;
        y = cardsOf(doc, y, width, hits[0..n]);
    }
    if (!any) {
        var nb: [160]u8 = undefined;
        _ = label(doc, std.fmt.bufPrint(&nb, "No setting matches \"{s}\".", .{query()}) catch "No setting matches.", L.detail_pad + 2, y, width, look.font.body, look.weight.regular, pal.secondary);
        y += 30;
    }
    search_view = doc;
    return y;
}

fn dropSearch() void {
    if (search_view) |v| {
        v.getProperty(objc.Object, "enclosingScrollView").msgSend(void, "removeFromSuperview", .{});
        search_view = null;
        clearRefs();
    }
}

/// The query changed: the results page is built again, or the page that was open comes back.
fn searchCb(_: ?*anyopaque) callconv(.c) void {
    if (win == null) return;
    dropSearch();
    if (query().len == 0) return rebuildCurrent();
    for (page_views) |maybe| if (maybe) |v| v.msgSend(void, "setHidden:", .{true});
    clearRefs();
    const width = detail_w - 2 * L.detail_pad;
    const end = buildSearch(width);
    const sv = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = detail_x, .y = 0, .w = detail_w, .h = detail_h }}).msgSend(objc.Object, "autorelease", .{});
    u.overlayScroller(sv);
    fillScroll(sv, search_view.?, end);
    root.msgSend(void, "addSubview:", .{sv.value});
    updateBar();
}

/// A page was picked: the query is cleared.
fn clearSearch() void {
    if (query_len == 0 and search_view == null) return;
    dropSearch();
    query_len = 0;
    search_inner.msgSend(void, "setStringValue:", .{u.str("").value});
}

/// A control whose `needs` key is off is dimmed and ignores clicks.
fn updateEnabled() void {
    for (model.items, 0..) |it, i| {
        const c = ctl[i] orelse continue;
        if (it.needs.len == 0) continue;
        var vb: [32]u8 = undefined;
        const on = std.mem.eql(u8, model.valueOf(&runtime.settings, it.needs, &vb), "true");
        if (ctl_inner[i]) |inner| inner.msgSend(void, "setEnabled:", .{on});
        setctl.setEnabled(c, on);
    }
}

fn clearRefs() void {
    ctl = @splat(null);
    ctl_inner = @splat(null);
    slider_label = @splat(null);
    folder_field = null;
    zoom_label = null;
    sample_fields = @splat(null);
    res_vals = @splat(null);
}

/// Shows `p`. Pages are built when first shown and rebuilt when the palette changes.
fn select(p: Page) void {
    clearSearch();
    current = p;
    const idx: usize = @intFromEnum(p);
    for (page_views, 0..) |maybe, i| if (maybe) |v| v.msgSend(void, "setHidden:", .{i != idx});
    if (page_views[idx] == null) {
        if (p == .appearance) {
            page_views[idx] = themes.attach(root, .{ .x = detail_x, .y = 0, .w = detail_w, .h = detail_h }, win.?);
        } else {
            clearRefs();
            const v = buildPage(p);
            v.msgSend(void, "setFrame:", .{u.Rect{ .x = detail_x, .y = 0, .w = detail_w, .h = detail_h }});
            root.msgSend(void, "addSubview:", .{v.value});
            page_views[idx] = v;
        }
    } else if (p == .appearance) themes.shown_again();
    if (p == .resources) {
        if (res_vals[0] != null) refreshResources();
        armRes();
    }
    list_view.msgSend(void, "setNeedsDisplay:", .{true});
    updateBar();
    // A rebuilt page was added above the Plugins sheet and its scrim: put them back on top.
    if (pluginsui.sheetOpen()) pluginsui.raiseSheet();
    // The page was added above the overlay layer: bring the layer (a dialog, menu, tip or the update popover) back in front.
    if (win) |w| overlay.raiseHost(w);
}

// Actions

/// Writes `key = value` (or removes the key), reloads and lets every window follow.
pub fn commit(key: []const u8, value: ?[]const u8) void {
    if (!in_undo) rememberOld(key);
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = config.setKey(gpa, old, key, value) catch return;
    defer gpa.free(fresh);
    if (!paths.writeAll(p, fresh)) return u.log("settings: could not write the MeowTerm config", .{});
    runtime.reload();
    // Only a sidebar key moves the sidebars: any other key used to reset every window's sidebar to the file's values.
    if (model.movesSidebar(key)) wnd.applySettings();
    updateEnabled();
    if (std.mem.eql(u8, key, "pane-captions")) wnd.relayoutAll();
    // The UI build's keys change row heights, the bottom bar or the agent bar's parts: every window lays out again.
    for ([_][]const u8{ "sidebar-compact", "sidebar-state-bar", "sidebar-light-pill", "status-bar", "pane-caption-state", "agent-bar-merged", "pane-dim", "focus-fade", "status-ports", "status-branch", "status-usage", "status-battery", "status-time", "tab-follow-title", "sidebar-subagent-dots", "command-chip" }) |k| if (std.mem.eql(u8, key, k)) wnd.relayoutAll();
    // The redesign picks change geometry, colours or controls everywhere.
    if (std.mem.startsWith(u8, key, "calm-") or std.mem.eql(u8, key, "brand-tiles") or std.mem.eql(u8, key, "ink-default") or std.mem.eql(u8, key, "tile-marks") or std.mem.eql(u8, key, "quiet-divider") or std.mem.eql(u8, key, "compact-usage")) wnd.relayoutAll();
    updateBar();
}

/// Keeps the value `key` has now, for Undo. Only rows of the page table, and only a value that fits.
fn rememberOld(key: []const u8) void {
    undo_idx = null;
    for (model.items, 0..) |it, i| {
        if (!std.mem.eql(u8, it.key, key) or it.kind == .action) continue;
        var vb: [96]u8 = undefined;
        const cur = model.valueOf(&runtime.settings, key, &vb);
        if (cur.len > undo_old.len) return;
        @memcpy(undo_old[0..cur.len], cur);
        undo_old_len = cur.len;
        undo_idx = i;
        return;
    }
}

fn cbUndo(_: ?*anyopaque, _: f64, _: bool) void {
    const i = undo_idx orelse return;
    const it = model.items[i];
    var old: [96]u8 = undefined;
    @memcpy(old[0..undo_old_len], undo_old[0..undo_old_len]);
    in_undo = true;
    commit(it.key, old[0..undo_old_len]);
    in_undo = false;
    undo_idx = null;
    queueRebuild();
}

fn cbResetPage(_: ?*anyopaque, _: f64, _: bool) void {
    var nb: [160]u8 = undefined;
    const n = changedCount(current);
    const body = std.fmt.bufPrint(&nb, "{d} setting(s) of {s} go back to MeowTerm's own values.", .{ n, current.title() }) catch "This page's settings go back to their defaults.";
    overlay.confirm(win.?, "Reset this page?", body, "Reset page", true, null, resetPageConfirmed, null);
}

fn resetPageConfirmed(_: ?*anyopaque) void {
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    var cur = old;
    defer gpa.free(cur);
    for (model.items) |it| {
        if (it.page != current) continue;
        var vb: [96]u8 = undefined;
        if (!model.isChanged(it, model.valueOf(&runtime.settings, it.key, &vb))) continue;
        const next = config.setKey(gpa, cur, it.key, null) catch return;
        gpa.free(cur);
        cur = next;
    }
    if (!paths.writeAll(p, cur)) return;
    undo_idx = null;
    runtime.reload();
    wnd.applySettings();
    rebuildCurrent();
}

/// The Status row of an agent card: whether its CLI is found and, for Codex, whether it has signed in. Only
/// the existence of Codex's sign-in file is checked, never its content.
fn infoText(key: []const u8, buf: []u8) []const u8 {
    if (std.mem.eql(u8, key, "remote-status")) {
        const sn = remote.snapshot();
        if (!sn.enabled) return "Off: nothing is listening";
        if (sn.bind_failed) return sn.bind_error;
        return std.fmt.bufPrint(buf, "Listening on 127.0.0.1:{d} \u{b7} {d} phone{s} paired", .{ sn.port, sn.devices, if (sn.devices == 1) "" else "s" }) catch "On";
    }
    if (std.mem.eql(u8, key, "info-skill-claude")) return @import("skillui.zig").status(.claude);
    if (std.mem.eql(u8, key, "info-skill-kiro")) return @import("skillui.zig").status(.kiro);
    if (std.mem.startsWith(u8, key, "health-")) return healthText(key, buf);
    const p: agents.Provider = if (std.mem.eql(u8, key, "info-claude")) .claude else if (std.mem.eql(u8, key, "info-codex")) .codex else .kiro;
    if (!agents.installed(p)) return "Not found on this Mac";
    agents.authRefresh(p, false);
    const au = agents.authOf(p);
    switch (au.status) {
        .signed_in => return if (au.account_len > 0) (std.fmt.bufPrint(buf, "Installed \u{b7} signed in as {s}", .{au.accountText()}) catch "Installed \u{b7} signed in") else "Installed \u{b7} signed in",
        .signed_out => return "Installed \u{b7} signed out",
        .checking => return "Installed \u{b7} checking sign-in\u{2026}",
        .unknown => {},
    }
    if (p == .codex) {
        var cb: [512]u8 = undefined;
        if (fsutil.codexDir(&cb)) |dir| {
            var pb: [600]u8 = undefined;
            if (fsutil.pathZ(&pb, "{s}/auth.json", .{dir})) |path| if (fsutil.exists(path)) return std.fmt.bufPrint(buf, "Installed \u{b7} signed in", .{}) catch "Installed";
        }
    }
    return "Installed";
}

/// Settings > Agents, "<Agent> detection": how the agent's sessions are found and when the newest one changed.
fn healthText(key: []const u8, buf: []u8) []const u8 {
    const p: agents.Provider = if (std.mem.eql(u8, key, "health-claude")) .claude else if (std.mem.eql(u8, key, "health-codex")) .codex else .kiro;
    var db: [700]u8 = undefined;
    var xb: [700]u8 = undefined;
    const readable = switch (p) {
        .claude => if (fsutil.claudeDir(&db)) |d| (if (fsutil.pathZ(&xb, "{s}/projects", .{d})) |q| fsutil.exists(q) else false) else false,
        .kiro => if (fsutil.pathZ(&xb, "{s}/.kiro/sessions", .{fsutil.home()})) |q| fsutil.exists(q) else false,
        .codex => if (fsutil.codexDir(&db)) |d| (if (fsutil.pathZ(&xb, "{s}/sessions", .{d})) |q| fsutil.exists(q) else false) else false,
    };
    var last: i64 = 0;
    for (agents.sessions()) |sm| if (sm.provider == p and sm.updated > last) {
        last = sm.updated;
    };
    return health.line(buf, .{ .installed = agents.installed(p), .readable = readable, .last_signal = last }, fsutil.now());
}

/// A skill was installed or removed: the status rows are read again.
pub fn refreshInfo() void {
    if (win != null and current == .agents) rebuildCurrent();
}

fn openLogFolder() void {
    var b: [600]u8 = undefined;
    const dir = applog.folder(&b) orelse return;
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(dir).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

fn cbAction(ctx: ?*anyopaque, _: f64, _: bool) void {
    const key = itemOfCtx(ctx).key;
    if (std.mem.eql(u8, key, "relaunch")) @import("commands.zig").relaunch();
    if (std.mem.eql(u8, key, "update-check")) updater.checkNow(true);
    if (std.mem.eql(u8, key, "open-notifications")) show(.notifications);
    if (std.mem.eql(u8, key, "open-log-folder")) openLogFolder();
    if (std.mem.eql(u8, key, "remote-show-code")) {
        const w = wnd.current() orelse return overlay.alert(win.?, "No terminal window", "Open a terminal window first; the pairing card opens in it.");
        @import("remoteui.zig").showPairing(w);
    }
    if (std.mem.eql(u8, key, "remote-setup")) {
        const w = wnd.current() orelse return overlay.alert(win.?, "No terminal window", "Open a terminal window first; the Phone card opens in it.");
        @import("remoteui.zig").show(w);
    }
    if (std.mem.eql(u8, key, "remote-kill")) remote.killSwitch();
    if (std.mem.eql(u8, key, "remote-open-audit")) {
        var sb: [500]u8 = undefined;
        if (paths.supportDir(&sb)) |dir| {
            const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(dir).value});
            _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
        }
    }
    if (std.mem.startsWith(u8, key, "skill-")) {
        const w = wnd.current() orelse return overlay.alert(win.?, "No terminal window", "Open a terminal window first; the question opens in it.");
        @import("skillui.zig").start(w, if (std.mem.eql(u8, key, "skill-claude")) .claude else .kiro);
    }
    if (std.mem.startsWith(u8, key, "account-")) {
        const p: agents.Provider = if (std.mem.eql(u8, key, "account-claude")) .claude else if (std.mem.eql(u8, key, "account-codex")) .codex else .kiro;
        const w = wnd.current() orelse return overlay.alert(win.?, "No terminal window", "Open a terminal window first; the account window opens in it.");
        @import("accountui.zig").show(w, p);
    }
}

fn cbToggle(ctx: ?*anyopaque, v: f64, _: bool) void {
    commit(itemOfCtx(ctx).key, if (v > 0.5) "true" else "false");
}

fn cbSeg(ctx: ?*anyopaque, v: f64, _: bool) void {
    onPopup(ctx, @intFromFloat(v));
}

/// A pop-up or segmented control of the page table was picked: `ctx` is the item index plus one.
fn onPopup(ctx: ?*anyopaque, i: usize) void {
    const it = itemOfCtx(ctx);
    const p = it.kind.popup;
    if (i >= p.values.len) return;
    // An empty value leaves the CLI's own default. When the key has a default of its own (Claude: auto,
    // opus, high) the key is written empty, so the saved choice survives; else it is removed.
    commit(it.key, if (p.values[i].len == 0 and it.default.len == 0) null else p.values[i]);
    // A sound plays when it is picked.
    if (std.mem.endsWith(u8, it.key, "-sound") and i > 0) _ = notify.playSound(p.values[i]);
}

fn onText(_: u.Id, _: u.Sel, sender: u.Id) callconv(.c) void {
    const s = u.obj(sender);
    const it = model.items[@intCast(s.getProperty(i64, "tag"))];
    const text = std.mem.trim(u8, u.utf8(s.msgSend(objc.Object, "stringValue", .{})), " \t");
    commit(it.key, if (text.len == 0 and it.default.len == 0) null else text);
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

fn cbZoom(_: ?*anyopaque, v: f64, final: bool) void {
    const pct = @round(v / 10) * 10;
    if (zoom_label) |l| {
        var tb: [16]u8 = undefined;
        l.msgSend(void, "setStringValue:", .{u.strn(std.fmt.bufPrint(&tb, "{d}%", .{@as(u32, @intFromFloat(pct))}) catch "").value});
    }
    if (final) zoom.set(zoom_model.fromPercent(pct));
}

fn onFont(_: ?*anyopaque, i: usize) void {
    if (i == 0) {
        setSampleFont("");
        return commit("font-family", null);
    }
    if (i - 1 >= font_names.items.len) return;
    setSampleFont(font_names.items[i - 1]);
    commit("font-family", font_names.items[i - 1]);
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
    const path = u.utf8(u.obj(url).getProperty(objc.Object, "path"));
    commit("default-folder", path);
    queueRebuild();
}

fn cbClearFolder(_: ?*anyopaque, _: f64, _: bool) void {
    commit("default-folder", null);
    queueRebuild();
}

fn cbKeyboard(_: ?*anyopaque, _: f64, _: bool) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.str("x-apple.systempreferences:com.apple.Keyboard-Settings.extension").value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

fn cbImportKore(_: ?*anyopaque, _: f64, _: bool) void {
    var buf: [256]u8 = undefined;
    const msg = agents.importKoreHistory(&buf);
    overlay.alert(win.?, "Import previous history", msg);
}

fn cbSave(_: ?*anyopaque, _: f64, _: bool) void {
    themes.save();
}

fn cbRevert(_: ?*anyopaque, _: f64, _: bool) void {
    themes.revert();
}

fn cbRestore(_: ?*anyopaque, _: f64, _: bool) void {
    const t = model.alert_text;
    overlay.confirm(win.?, t.title, t.body, t.button, true, null, restoreConfirmed, null);
}

fn restoreConfirmed(_: ?*anyopaque) void {
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = model.restoreDefaults(gpa, old) catch return;
    defer gpa.free(fresh);
    if (!paths.writeAll(p, fresh)) return;
    zoom.reset();
    runtime.reload();
    wnd.applySettings();
    rebuildCurrent();
}

fn windowWillClose(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    pluginsui.closeSheet();
    if (win) |w| overlay.forget(w);
    themes.windowClosed();
}

/// Drops every cached page except the theme grid and shows the current one again, at the scroll it had.
fn rebuildCurrent() void {
    applog.debug("settings", "rebuild page={s} live_controls={d}", .{ @tagName(current), setctl.live() });
    var keep_y: f64 = 0;
    if (page_views[@intFromEnum(current)]) |sv| keep_y = sv.getProperty(objc.Object, "contentView").getProperty(u.Rect, "bounds").y;
    for (&page_views, 0..) |*maybe, i| {
        if (i == @intFromEnum(Page.appearance)) continue;
        if (maybe.*) |v| {
            v.msgSend(void, "removeFromSuperview", .{});
            maybe.* = null;
        }
    }
    // The dropped pages are freed now: no control of theirs may stay referenced.
    clearRefs();
    select(current);
    if (current == .appearance) return;
    if (page_views[@intFromEnum(current)]) |sv| {
        const clip = sv.getProperty(objc.Object, "contentView");
        clip.msgSend(void, "scrollToPoint:", .{u.Point{ .x = 0, .y = keep_y }});
        sv.msgSend(void, "reflectScrolledClipView:", .{clip.value});
    }
}

/// Several asks in one turn of the run loop (a click on Permissions: `select`, `permissionsActivated`, the app coming to
/// the front) build the page once.
var rebuild_queued = false;

pub fn queueRebuild() void {
    if (rebuild_queued) return;
    rebuild_queued = true;
    u.onMain(null, rebuildCb);
}

fn rebuildCb(_: ?*anyopaque) callconv(.c) void {
    rebuild_queued = false;
    if (win == null) return;
    if (search_view != null) return searchCb(null);
    rebuildCurrent();
}

/// The palette changed: colours are baked into the cards, so pages are built again, after the call
/// that changed it returns.
pub fn refresh() void {
    const w = win orelse return;
    const pal = wnd.palette;
    const ap = u.cls("NSAppearance").msgSend(objc.Object, "appearanceNamed:", .{u.str(if (pal.is_light) "NSAppearanceNameAqua" else "NSAppearanceNameDarkAqua").value});
    w.msgSend(void, "setAppearance:", .{ap.value});
    w.msgSend(void, "setBackgroundColor:", .{draw.col(pal.background, 1).value});
    list_view.msgSend(void, "setNeedsDisplay:", .{true});
    bar_view.msgSend(void, "setNeedsDisplay:", .{true});
    themes.refresh();
    if (search_view != null or query_len > 0) search_inner.msgSend(void, "setTextColor:", .{draw.col(pal.text, 1).value});
    if (built_for) |b| if (b.r == pal.background.r and b.g == pal.background.g and b.b == pal.background.b) return;
    built_for = pal.background;
    queueRebuild();
}

/// The whole-UI zoom changed: the window follows.
pub fn rezoom() void {
    if (win) |w| zoom.fitWindow(w, L.w, L.h);
}

/// A label centred across the title bar, in `titleBarFontOfSize:` and the label colour.
fn centredTitle(w: objc.Object, text: [:0]const u8) void {
    const close = w.msgSend(u.Id, "standardWindowButton:", .{@as(u64, 0)});
    if (close == null) return;
    const bar = u.obj(close).getProperty(u.Id, "superview");
    if (bar == null) return;
    const bb = u.obj(bar).getProperty(u.Rect, "bounds");
    const f = u.cls("NSTextField").msgSend(objc.Object, "labelWithString:", .{u.str(text).value});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "titleBarFontOfSize:", .{@as(f64, 0)}).value});
    f.msgSend(void, "setAlignment:", .{@as(i64, 2)});
    f.msgSend(void, "sizeToFit", .{});
    // Its own width only, so it never covers the traffic lights; it stays centred as the bar resizes.
    const fr = f.getProperty(u.Rect, "frame");
    f.msgSend(void, "setFrame:", .{u.Rect{ .x = @floor((bb.w - fr.w) / 2), .y = @floor((bb.h - fr.h) / 2), .w = fr.w, .h = fr.h }});
    f.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 4 | 8 | 32)});
    u.obj(bar).msgSend(void, "addSubview:", .{f.value});
}

/// Opens the settings window, or brings it forward. `page` null keeps the page that was open.
pub fn show(page: ?Page) void {
    defineClasses();
    if (win == null) {
        const frame = u.Rect{ .x = 0, .y = 0, .w = L.w, .h = L.h };
        // titled | closable | miniaturizable: the window is not resizable.
        const w = u.cls("NSWindow").msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 | 2 | 4), @as(u64, 2), false });
        w.msgSend(void, "setTitle:", .{u.str("Settings").value});
        // the reference design: the title sits centred in the title bar, in the system's small title font. AppKit puts it at the
        // leading edge here, so the system title is hidden and a centred label takes its place.
        w.msgSend(void, "setTitleVisibility:", .{@as(i64, 1)});
        centredTitle(w, "Settings");
        w.msgSend(void, "setReleasedWhenClosed:", .{false});
        w.msgSend(void, "setDelegate:", .{delegate.value});
        root = flipView(frame);
        w.msgSend(void, "setContentView:", .{root.value});
        win = w;
        list_view = list_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = L.list_w, .h = L.h }});
        // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
        const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), list_view.value, @as(?*anyopaque, null) });
        list_view.msgSend(void, "addTrackingArea:", .{area.value});
        root.msgSend(void, "addSubview:", .{list_view.value});
        const sf = setctl.field(.{ .x = look.space.lg, .y = look.space.lg, .w = L.list_w - 2 * look.space.lg, .h = search_h }, "", "Search settings", &search_inner);
        search_inner.msgSend(void, "setDelegate:", .{delegate.value});
        root.msgSend(void, "addSubview:", .{sf.value});
        // Restore Defaults under the list, full width.
        restore_btn = setctl.button(.{ .x = look.space.lg, .y = L.h - look.space.lg - L.restore_h, .w = L.list_w - 2 * look.space.lg, .h = L.restore_h }, "Restore Defaults", .normal, null, cbRestore);
        root.msgSend(void, "addSubview:", .{restore_btn.value});
        // The Save bar.
        bar_view = bar_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = detail_x, .y = detail_h, .w = detail_w, .h = bar_h }});
        root.msgSend(void, "addSubview:", .{bar_view.value});
        revert_btn = setctl.button(.{ .x = detail_w - L.bar_pad_x - 2 * L.button_w - look.space.md, .y = (bar_h - L.button_h) / 2, .w = L.button_w, .h = L.button_h }, "Revert", .normal, null, cbRevert);
        save_btn = setctl.button(.{ .x = detail_w - L.bar_pad_x - L.button_w, .y = (bar_h - L.button_h) / 2, .w = L.button_w, .h = L.button_h }, "Save", .primary, null, cbSave);
        undo_btn = setctl.button(.{ .x = detail_w - L.bar_pad_x - L.button_w, .y = (bar_h - L.button_h) / 2, .w = L.button_w, .h = L.button_h }, "Undo", .normal, null, cbUndo);
        reset_btn = setctl.button(.{ .x = detail_w - L.bar_pad_x - L.button_w - look.space.md - 96, .y = (bar_h - L.button_h) / 2, .w = 96, .h = L.button_h }, "Reset page", .normal, null, cbResetPage);
        bar_view.msgSend(void, "addSubview:", .{undo_btn.value});
        bar_view.msgSend(void, "addSubview:", .{reset_btn.value});
        bar_view.msgSend(void, "addSubview:", .{revert_btn.value});
        bar_view.msgSend(void, "addSubview:", .{save_btn.value});
        themes.on_status = statusChanged;
        zoom.fitWindow(w, L.w, L.h);
        w.msgSend(void, "center", .{});
        built_for = wnd.palette.background;
        refresh();
    }
    const show_page = page orelse current;
    const cached = page_views[@intFromEnum(show_page)] != null;
    // The become-active notification may arrive in this turn or a later one; `permissionsActivated` skips the build for it either way.
    if (!u.cls("NSApplication").msgSend(objc.Object, "sharedApplication", .{}).getProperty(bool, "isActive")) skip_activation_until = fsutil.now() + 3;
    u.activate();
    select(show_page);
    zoom.fitWindow(win.?, L.w, L.h);
    win.?.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    permissionsOpened(cached);
}
