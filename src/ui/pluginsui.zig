//! Settings > Plugins: a list at the left (three groups: Built in, Installed, Available), the selected plugin's detail at the
//! right, and a settings sheet over the window (docs/plugins-popups-final). The catalogue, the state rules, the hidden list and
//! the install rules are model/plugins.zig; the install and remove flows are ui/multiui.zig. Nothing here starts a process or
//! reads a token: the file checks are three `access` calls and one marker read, made when the page is built.
//! Allocations: every view is autoreleased and owned by its superview (the page or the sheet); the list's tracking area is
//! released at once (the view keeps it); the sheet and its scrim are removed and released in `closeSheet`.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const overlay = @import("overlay.zig");
const S = @import("settings.zig");
const model = @import("../model/settings.zig");
const plugins = @import("../model/plugins.zig");
const multiui = @import("multiui.zig");
const multi = @import("../agent/multi.zig");
const agents = @import("../agent/manager.zig");
const runtime = @import("../ghostty/runtime.zig");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");
const L = look.settings;

const list_w: f64 = 230;
const col_gap: f64 = 16;
const row_h: f64 = 40;
const head_h: f64 = 24;
const acct_row_h: f64 = 62;

var sel: usize = 0;
var show_hidden = false;
var facts: [plugins.catalogue.len]plugins.Facts = @splat(.{ .bundled = false, .found = false });
var found_path: [300]u8 = undefined;
var found_len: usize = 0;
var removable = false;
var list_view: ?objc.Object = null;
var list_hover: ?usize = null;
var list_cls: ?objc.Class = null;
var sheet_cls: ?objc.Class = null;
var scrim_cls: ?objc.Class = null;
/// shortcut: layoutRows has no bounds check; max_rows fits about 30 plugins (2 rows each plus 3 headings). Add a guard when the catalogue nears that.
const max_rows = 64;
var sheet_view: ?objc.Object = null;
var scrim_view: ?objc.Object = null;

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirst(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

// Facts and the list's rows

fn refreshFacts() void {
    found_len = 0;
    for (plugins.catalogue, 0..) |e, i| {
        if (std.mem.eql(u8, e.id, "claude-multi")) {
            facts[i] = .{ .bundled = multiui.bundledAvailable(), .found = false };
            var b: [700]u8 = undefined;
            if (multiui.foundPath(&b)) |p| {
                facts[i].found = true;
                found_len = @min(p.len, found_path.len);
                @memcpy(found_path[0..found_len], p[0..found_len]);
            }
        } else facts[i] = .{ .bundled = false, .found = false };
    }
    removable = multiui.copyRemovable();
}

fn hiddenNow(i: usize) bool {
    const c = &runtime.settings;
    return plugins.isHidden(c.plugins_hidden, !c.claude_multi_card, plugins.catalogue[i].id);
}

const RowKind = enum { head, plugin, note, link };
const Row = struct { kind: RowKind, idx: usize = 0, y: f64, h: f64, title: []const u8 = "", dim: bool = false };

/// The rows of the list, top to bottom. Pure given the facts and the settings: both the drawing and the hit test use it.
fn layoutRows(out: []Row) usize {
    const c = &runtime.settings;
    var n: usize = 0;
    var y: f64 = 10;
    const groups = [_]plugins.Group{ .built_in, .installed, .available };
    if (c.plugin_groups) {
        for (groups) |g| {
            var count: usize = 0;
            for (plugins.catalogue, 0..) |e, i| {
                if (hiddenNow(i)) continue;
                if (plugins.groupOf(e.source, facts[i].found) == g) count += 1;
            }
            if (count == 0 and g != .available) continue;
            out[n] = .{ .kind = .head, .y = y, .h = head_h, .title = g.title() };
            n += 1;
            y += head_h;
            if (count == 0) {
                out[n] = .{ .kind = .note, .y = y, .h = 28, .title = "Nothing else ships with this build" };
                n += 1;
                y += 28;
            }
            for (plugins.catalogue, 0..) |e, i| {
                if (hiddenNow(i)) continue;
                if (plugins.groupOf(e.source, facts[i].found) != g) continue;
                out[n] = .{ .kind = .plugin, .idx = i, .y = y, .h = row_h };
                n += 1;
                y += row_h + 2;
            }
            y += 6;
        }
    } else {
        for (plugins.catalogue, 0..) |_, i| {
            if (hiddenNow(i)) continue;
            out[n] = .{ .kind = .plugin, .idx = i, .y = y, .h = row_h };
            n += 1;
            y += row_h + 2;
        }
    }
    var hidden_n: usize = 0;
    for (plugins.catalogue, 0..) |_, i| {
        if (hiddenNow(i)) hidden_n += 1;
    }
    if (hidden_n > 0) {
        out[n] = .{ .kind = .link, .y = y, .h = 26 };
        n += 1;
        y += 26;
        if (show_hidden) {
            out[n] = .{ .kind = .head, .y = y, .h = head_h, .title = "Hidden" };
            n += 1;
            y += head_h;
            for (plugins.catalogue, 0..) |_, i| {
                if (!hiddenNow(i)) continue;
                out[n] = .{ .kind = .plugin, .idx = i, .y = y, .h = row_h, .dim = true };
                n += 1;
                y += row_h + 2;
            }
        }
    }
    return n;
}

fn listHeight() f64 {
    var rows: [max_rows]Row = undefined;
    const n = layoutRows(&rows);
    if (n == 0) return 40;
    return rows[n - 1].y + rows[n - 1].h + 12;
}

fn hiddenCount() usize {
    var n: usize = 0;
    for (plugins.catalogue, 0..) |_, i| {
        if (hiddenNow(i)) n += 1;
    }
    return n;
}

fn subText(i: usize) []const u8 {
    if (hiddenNow(i)) return "Hidden";
    const st = plugins.stateOf(facts[i]);
    const on = runtime.settings.claude_multi or !std.mem.eql(u8, plugins.catalogue[i].id, "claude-multi");
    return plugins.stateLabel(st, on);
}

fn listDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(.{ .x = b.w - look.stroke.hairline, .y = 0, .w = look.stroke.hairline, .h = b.h }, pal.text, look.alpha.border);
    var rows: [max_rows]Row = undefined;
    const n = layoutRows(&rows);
    for (rows[0..n], 0..) |r, ri| {
        switch (r.kind) {
            .head => {
                var ub: [24]u8 = undefined;
                const up = std.ascii.upperString(&ub, r.title);
                draw.textMid(up, 10, r.y + r.h / 2 + 3, b.w - 20, 10.5, pal.tertiary, .semibold);
            },
            .note => draw.textMid(r.title, 10, r.y + r.h / 2, b.w - 20, look.font.caption, pal.tertiary, .regular),
            .link => {
                var lb: [48]u8 = undefined;
                const t = if (show_hidden) "Hide hidden plugins" else (std.fmt.bufPrint(&lb, "Show hidden plugins ({d})", .{hiddenCount()}) catch "Show hidden plugins");
                const w = draw.textWidth(t, 11.5, .regular);
                draw.textMid(t, 10, r.y + r.h / 2, b.w - 20, 11.5, pal.accent, .regular);
                draw.fillRect(.{ .x = 10, .y = r.y + r.h / 2 + 8, .w = w, .h = 1 }, pal.accent, 0.8);
            },
            .plugin => {
                const e = &plugins.catalogue[r.idx];
                const rect = u.Rect{ .x = 4, .y = r.y, .w = b.w - 12, .h = r.h };
                const picked = r.idx == sel;
                if (picked) {
                    draw.fillRound(rect, 5, pal.surface_raised, 1);
                    draw.fillRect(.{ .x = rect.x, .y = rect.y + 4, .w = 2, .h = rect.h - 8 }, pal.accent, 1);
                } else if (list_hover != null and list_hover.? == ri) draw.fillRound(rect, 5, pal.surface_hover, 0.6);
                const tile = u.Rect{ .x = rect.x + 10, .y = r.y + (r.h - 26) / 2, .w = 26, .h = 26 };
                draw.fillRound(tile, 6, pal.accent, if (r.dim) 0.1 else 0.2);
                var lt: [1]u8 = .{e.tile};
                const lw = draw.textWidth(&lt, 12, .semibold);
                draw.textMid(&lt, tile.x + (tile.w - lw) / 2, tile.y + tile.h / 2, 20, 12, if (r.dim) pal.tertiary else pal.accent, .semibold);
                draw.textMid(e.name, rect.x + 46, r.y + r.h / 2 - 7, rect.w - 54, 12.5, if (r.dim) pal.tertiary else pal.text, .semibold);
                draw.textMid(subText(r.idx), rect.x + 46, r.y + r.h / 2 + 8, rect.w - 54, 11, pal.tertiary, .regular);
            },
        }
    }
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn rowAt(p: u.Point) ?usize {
    var rows: [max_rows]Row = undefined;
    const n = layoutRows(&rows);
    for (rows[0..n], 0..) |r, i| {
        if (r.kind != .plugin and r.kind != .link) continue;
        if (p.y >= r.y and p.y < r.y + r.h) return i;
    }
    return null;
}

fn listMouse(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const i = rowAt(pointOf(self, ev)) orelse return;
    var rows: [max_rows]Row = undefined;
    _ = layoutRows(&rows);
    switch (rows[i].kind) {
        .plugin => sel = rows[i].idx,
        .link => show_hidden = !show_hidden,
        else => return,
    }
    S.queueRebuild();
}

fn listMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = rowAt(pointOf(self, ev));
    if (h != list_hover) {
        list_hover = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn listExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    list_hover = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn defineClasses() void {
    if (list_cls != null) return;
    list_cls = u.defineClass("NSView", "MTPluginList", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", listDraw },
        .{ "mouseDown:", listMouse },
        .{ "mouseMoved:", listMoved },
        .{ "mouseExited:", listExited },
        .{ "acceptsFirstMouse:", acceptsFirst },
    }, null);
    sheet_cls = u.defineClass("NSView", "MTPluginSheet", null, .{
        .{ "isFlipped", isFlipped },
        .{ "acceptsFirstResponder", yes },
        .{ "keyDown:", sheetKey },
        .{ "cancelOperation:", sheetCancel },
    }, null);
    scrim_cls = u.defineClass("NSView", "MTPluginScrim", null, .{
        .{ "isFlipped", isFlipped },
        .{ "mouseDown:", scrimDown },
        .{ "acceptsFirstMouse:", acceptsFirst },
    }, null);
}

// Small view helpers

fn btn(parent: objc.Object, x: f64, y: f64, w: f64, text: []const u8, kind: draw.ButtonKind, ctx: ?*anyopaque, cb: setctl.Callback) objc.Object {
    const b = setctl.button(.{ .x = x, .y = y, .w = w, .h = 26 }, text, kind, ctx, cb);
    parent.msgSend(void, "addSubview:", .{b.value});
    return b;
}

/// A label that wraps inside `w`. Returns its height (lines estimated from the text width, 4 pt leading).
fn wrapLabel(parent: objc.Object, text: []const u8, x: f64, y: f64, w: f64, size: f64, c: theme.Color) f64 {
    const tw = draw.textWidth(text, size, .regular);
    const lines: f64 = @max(1, @ceil(tw / @max(40, w - 6)));
    const h = lines * (size + 4) + 2;
    const t = u.cls("NSTextField").msgSend(objc.Object, "wrappingLabelWithString:", .{u.strn(text).value});
    t.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{size}).value});
    t.msgSend(void, "setTextColor:", .{draw.col(c, 1).value});
    t.msgSend(void, "setFrame:", .{u.Rect{ .x = x, .y = y, .w = w, .h = h }});
    parent.msgSend(void, "addSubview:", .{t.value});
    return h;
}

/// A rounded chip: 18 high, a 1 px outline in `c`, 10.5 pt text. Returns its width.
fn chip(parent: objc.Object, x: f64, y: f64, text: []const u8, c: theme.Color) f64 {
    const w = draw.textWidth(text, 10.5, .medium) + 18;
    const v = S.flipView(.{ .x = x, .y = y, .w = w, .h = 18 });
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{S.cgColor(c, 0.12)});
    layer.msgSend(void, "setBorderColor:", .{S.cgColor(c, 0.7)});
    layer.msgSend(void, "setBorderWidth:", .{look.stroke.hairline});
    layer.msgSend(void, "setCornerRadius:", .{@as(f64, 9)});
    parent.msgSend(void, "addSubview:", .{v.value});
    _ = S.label(v, text, 9, 2, w - 10, 10.5, look.weight.medium, c);
    return w;
}

/// A rounded square with one letter.
fn tileView(parent: objc.Object, x: f64, y: f64, d: f64, r: f64, letter: u8, fs: f64) void {
    const pal = wnd.palette;
    const v = S.flipView(.{ .x = x, .y = y, .w = d, .h = d });
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{S.cgColor(pal.accent, 0.2)});
    layer.msgSend(void, "setCornerRadius:", .{r});
    parent.msgSend(void, "addSubview:", .{v.value});
    var lt: [1]u8 = .{letter};
    const lw = draw.textWidth(&lt, fs, .semibold);
    _ = S.label(v, &lt, (d - lw) / 2, (d - fs - 5) / 2, d, fs, look.weight.semibold, pal.accent);
}

fn sectionLabel(parent: objc.Object, text: []const u8, x: f64, y: f64, w: f64) f64 {
    var ub: [64]u8 = undefined;
    const up = std.ascii.upperString(&ub, text);
    _ = S.label(parent, up, x, y, w, 10.5, look.weight.semibold, wnd.palette.tertiary);
    return y + 18;
}

/// A box with a hairline edge and `radius`, filled with `fill`.
fn box(parent: objc.Object, frame: u.Rect, fill: theme.Color, radius: f64) objc.Object {
    const pal = wnd.palette;
    const v = S.flipView(frame);
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{S.cgColor(fill, 1)});
    layer.msgSend(void, "setBorderColor:", .{S.cgColor(pal.text, look.alpha.border_focused)});
    layer.msgSend(void, "setBorderWidth:", .{look.stroke.hairline});
    layer.msgSend(void, "setCornerRadius:", .{radius});
    parent.msgSend(void, "addSubview:", .{v.value});
    return v;
}

fn codeBox(parent: objc.Object, x: f64, y: f64, w: f64, text: []const u8) f64 {
    const pal = wnd.palette;
    const v = box(parent, .{ .x = x, .y = y, .w = w, .h = 26 }, pal.background, 5);
    const t = S.label(v, text, 8, 5, w - 16, 11.5, look.weight.regular, pal.text);
    t.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "monospacedSystemFontOfSize:weight:", .{ @as(f64, 11.5), @as(f64, 0) }).value});
    t.msgSend(void, "setLineBreakMode:", .{@as(u64, 5)});
    return y + 26;
}

fn bar(parent: objc.Object, x: f64, y: f64, w: f64, pct: f64) void {
    const pal = wnd.palette;
    const track = S.flipView(.{ .x = x, .y = y, .w = w, .h = 6 });
    track.msgSend(void, "setWantsLayer:", .{true});
    const tl = track.getProperty(objc.Object, "layer");
    tl.msgSend(void, "setBackgroundColor:", .{S.cgColor(pal.text, 0.12)});
    tl.msgSend(void, "setCornerRadius:", .{@as(f64, 3)});
    parent.msgSend(void, "addSubview:", .{track.value});
    const p = std.math.clamp(pct, 0, 100);
    const c = if (p >= 90) pal.danger else if (p >= 70) pal.warning else pal.success;
    const fill = S.flipView(.{ .x = 0, .y = 0, .w = @max(2, w * p / 100), .h = 6 });
    fill.msgSend(void, "setWantsLayer:", .{true});
    const fl = fill.getProperty(objc.Object, "layer");
    fl.msgSend(void, "setBackgroundColor:", .{S.cgColor(c, 1)});
    fl.msgSend(void, "setCornerRadius:", .{@as(f64, 3)});
    track.msgSend(void, "addSubview:", .{fill.value});
}

fn showMasked(buf: []u8, masked: []const u8) []const u8 {
    if (std.mem.indexOf(u8, masked, "***")) |i| return std.fmt.bufPrint(buf, "{s}\u{2022}\u{2022}\u{2022}\u{2022}{s}", .{ masked[0..i], masked[i + 3 ..] }) catch masked;
    return masked;
}

// The page

/// The whole Plugins page below its header; returns the y under it.
pub fn build(doc: objc.Object, y_in: f64, width: f64) f64 {
    defineClasses();
    const c = &runtime.settings;
    if (!c.plugins_tab) return notice(doc, y_in, width);
    refreshFacts();
    if (sel >= plugins.catalogue.len) sel = 0;
    // A hidden plugin that was selected stays selected: its pane offers Show in list.
    const x0 = L.detail_pad;
    const v = list_cls.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = x0, .y = y_in, .w = list_w, .h = @max(listHeight(), 120) }}).msgSend(objc.Object, "autorelease", .{});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    doc.msgSend(void, "addSubview:", .{v.value});
    list_view = v;
    list_hover = null;
    const dx = x0 + list_w + col_gap;
    const dw = width - list_w - col_gap;
    const end = buildDetail(doc, y_in + 4, dx, dw);
    return @max(y_in + @max(listHeight(), 120), end) + L.detail_gap;
}

fn notice(doc: objc.Object, y: f64, width: f64) f64 {
    const cd = S.card(doc, .{ .x = L.detail_pad, .y = y, .w = width, .h = L.note_row_h });
    S.rowText(cd, width, 0, L.note_row_h, "The Plugins tab is off", "claude-multi sits under Settings > Agents > Claude again. Turn the tab on to list plugins here.", true, 110);
    _ = btn(cd, width - L.row_pad_x - 110, (L.note_row_h - 26) / 2, 110, "Turn on", .primary, null, cbTabOn);
    return y + L.note_row_h + L.detail_gap;
}

fn cbTabOn(_: ?*anyopaque, _: f64, _: bool) void {
    S.commit("plugins-tab", "true");
    S.queueRebuild();
}

fn buildDetail(doc: objc.Object, y0: f64, x: f64, w: f64) f64 {
    const pal = wnd.palette;
    const e = &plugins.catalogue[sel];
    const st = plugins.stateOf(facts[sel]);
    const hid = hiddenNow(sel);
    const c = &runtime.settings;
    const is_multi = std.mem.eql(u8, e.id, "claude-multi");
    const enabled = !is_multi or c.claude_multi;
    var y = y0;
    tileView(doc, x, y, 40, 8, e.tile, 17);
    _ = S.label(doc, e.name, x + 52, y + 1, w - 52, 17, look.weight.semibold, pal.text);
    const bh = wrapLabel(doc, e.blurb, x + 52, y + 23, w - 52, 12.5, pal.secondary);
    y += @max(46, 24 + bh) + 6;
    // Chips.
    var cx = x;
    if (hid) cx += chip(doc, cx, y, "Hidden", pal.warning) + 6;
    cx += chip(doc, cx, y, switch (e.source) {
        .built_in => "Built in",
        .available => "Available",
        .installed => "Installed",
    }, pal.accent) + 6;
    switch (st) {
        .installed => {
            cx += chip(doc, cx, y, "Installed", pal.success) + 6;
            cx += chip(doc, cx, y, if (enabled) "Enabled" else "Disabled", if (enabled) pal.success else pal.tertiary) + 6;
            if (is_multi) {
                var nb: [24]u8 = undefined;
                const n = agents.multiAccounts().len;
                _ = chip(doc, cx, y, std.fmt.bufPrint(&nb, "{d} account{s}", .{ n, if (n == 1) "" else "s" }) catch "accounts", pal.secondary);
            }
        },
        .built_in_not_installed => _ = chip(doc, cx, y, "Built in, not installed", pal.warning),
        .not_included => _ = chip(doc, cx, y, "Not included in this build", pal.warning),
    }
    y += 30;
    if (hid) {
        y += wrapLabel(doc, "Hidden plugins are listed under Show hidden plugins and can be shown again.", x, y, w, 12, pal.secondary) + 8;
        _ = btn(doc, x, y, 110, "Show in list", .primary, null, cbShowInList);
        return y + 36;
    }
    switch (st) {
        .installed => y = installedPane(doc, y, x, w, is_multi, enabled),
        .built_in_not_installed => {
            y = sectionLabel(doc, "What Install does", x, y, w);
            var db: [700]u8 = undefined;
            const dest = plugins.installPath(&db, fsutil.home(), e.program) orelse "~/.local/bin";
            var tb: [900]u8 = undefined;
            const t = std.fmt.bufPrint(&tb, "Copies the program that ships inside MeowTerm to {s}. You confirm the exact path first. It runs only when you start a claude-multi tab.", .{dest}) catch "Copies the bundled program to ~/.local/bin after you confirm.";
            y += wrapLabel(doc, t, x, y, w, 12, pal.secondary) + 10;
            _ = btn(doc, x, y, 90, "Install\u{2026}", .primary, null, cbInstall);
            _ = btn(doc, x + 98, y, 110, "Hide from list", .normal, null, cbHide);
            y += 36;
        },
        .not_included => {
            if (!c.plugin_missing_chip) return missingOld(doc, y, x, w);
            y = sectionLabel(doc, "Next step", x, y, w);
            y += wrapLabel(doc, "This build of MeowTerm has no copy of claude-multi, so Install is not offered. Put the program on one of the paths below and MeowTerm finds it.", x, y, w, 12, pal.secondary) + 8;
            const nb = box(doc, .{ .x = x, .y = y, .w = w, .h = 132 }, pal.surface, 8);
            var ry: f64 = 10;
            _ = S.label(nb, "With Homebrew", 12, ry, w - 24, 12, look.weight.semibold, pal.text);
            _ = S.label(nb, "No Homebrew formula is published yet, so there is no command to copy.", 12, ry + 17, w - 24, 11, look.weight.regular, pal.tertiary);
            ry += 40;
            _ = S.label(nb, "Manually", 12, ry, w - 100, 12, look.weight.semibold, pal.text);
            _ = S.label(nb, "Place the program in ~/.local/bin, then press Check again.", 12, ry + 17, w - 130, 11, look.weight.regular, pal.tertiary);
            _ = btn(nb, w - 12 - 100, ry + 2, 100, "Open folder", .normal, null, cbRevealFolder);
            ry += 40;
            _ = S.label(nb, "Checked automatically", 12, ry, w - 100, 12, look.weight.semibold, pal.text);
            _ = S.label(nb, plugins.checked_paths, 12, ry + 17, w - 130, 11, look.weight.regular, pal.tertiary);
            _ = btn(nb, w - 12 - 100, ry + 2, 100, "Check again", .normal, null, cbCheckAgain);
            y += 132 + 10;
            _ = btn(doc, x, y, 110, "Hide from list", .normal, null, cbHide);
            y += 36;
        },
    }
    return y;
}

/// The earlier card (setting plugin-missing-chip off): a status line and Hide only.
fn missingOld(doc: objc.Object, y: f64, x: f64, w: f64) f64 {
    const cd = S.card(doc, .{ .x = x, .y = y, .w = w, .h = L.note_row_h });
    S.rowText(cd, w, 0, L.note_row_h, "claude-multi", "Not installed, and this build does not carry a copy.", true, 80);
    _ = btn(cd, w - L.row_pad_x - 70, (L.note_row_h - 26) / 2, 70, "Hide", .normal, null, cbHide);
    return y + L.note_row_h + 10;
}

var acct_names: [multi.max_accounts][24]u8 = undefined;
var acct_name_len: [multi.max_accounts]u8 = @splat(0);

fn installedPane(doc: objc.Object, y_in: f64, x: f64, w: f64, is_multi: bool, enabled: bool) f64 {
    const pal = wnd.palette;
    var y = y_in;
    if (is_multi) {
        y = sectionLabel(doc, "Accounts found by claude-multi", x, y, w);
        const list = agents.multiAccounts();
        const n = @min(list.len, multi.max_accounts);
        const h: f64 = if (n == 0) 44 else @as(f64, @floatFromInt(n)) * acct_row_h;
        const bx = box(doc, .{ .x = x, .y = y, .w = w, .h = h }, pal.surface, 8);
        if (n == 0) _ = S.label(bx, "None yet. Add account\u{2026} starts a tab that runs claude-multi new NAME.", 12, 14, w - 24, 11.5, look.weight.regular, pal.secondary);
        for (list[0..n], 0..) |*a, i| {
            const ry = @as(f64, @floatFromInt(i)) * acct_row_h;
            if (i > 0) {
                const hl = S.flipView(.{ .x = 0, .y = ry, .w = w, .h = look.stroke.hairline });
                hl.msgSend(void, "setWantsLayer:", .{true});
                hl.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{S.cgColor(pal.text, look.alpha.border)});
                bx.msgSend(void, "addSubview:", .{hl.value});
            }
            const nm = a.nameText();
            @memcpy(acct_names[i][0..nm.len], nm);
            acct_name_len[i] = @intCast(nm.len);
            tileView(bx, 12, ry + 9, 26, 6, if (nm.len > 0) std.ascii.toLower(nm[0]) else '?', 12);
            const nw = draw.textWidth(nm, 12.5, .semibold);
            _ = S.label(bx, nm, 48, ry + 8, @min(nw + 6, w - 190), 12.5, look.weight.semibold, pal.text);
            const slot = agents.loginOfDir(a.dirText());
            if (slot != 0 and agents.loginBorrowed(slot) and c_badge()) _ = chip(bx, 48 + @min(nw + 6, w - 190) + 4, ry + 8, "borrowed", pal.warning);
            var eb: [64]u8 = undefined;
            _ = S.label(bx, showMasked(&eb, a.emailText()), 48, ry + 26, w - 190, 11, look.weight.regular, pal.tertiary);
            // Usage: two bars, 5 h and week, from the meter of this login. Nothing is asked here.
            _ = S.label(bx, "Usage", 48, ry + 42, 40, 11, look.weight.regular, pal.tertiary);
            if (slot != 0) {
                const m = agents.meterOfSlot(.{ .p = .claude, .a = slot });
                if (m.reading) |r| {
                    if (r.n >= 1) usageCell(bx, 86, ry + 46, "5h", r.wins[0].used);
                    if (r.n >= 2) usageCell(bx, 86 + 118, ry + 46, "week", r.wins[1].used);
                } else _ = S.label(bx, "not read yet", 86, ry + 42, 120, 11, look.weight.regular, pal.tertiary);
            } else _ = S.label(bx, "not read", 86, ry + 42, 120, 11, look.weight.regular, pal.tertiary);
            const signed_out = slot != 0 and agents.authOfSlot(.{ .p = .claude, .a = slot }).status == .signed_out;
            _ = btn(bx, w - 12 - 62, ry + 8, 62, "More\u{2026}", .normal, @ptrFromInt(i + 1), cbMore);
            _ = btn(bx, w - 12 - 62 - 6 - 74, ry + 8, 74, if (signed_out) "Sign in" else "Open tab", .normal, @ptrFromInt(i + 1 + (if (signed_out) @as(usize, 100) else 0)), cbOpenTab);
        }
        y += h + 12;
    }
    y = sectionLabel(doc, "Where it lives", x, y, w);
    y = codeBox(doc, x, y, w, found_path[0..found_len]) + 12;
    var bx: f64 = x;
    if (runtime.settings.plugin_sheet) {
        _ = btn(doc, bx, y, 140, "Open settings sheet", .primary, null, cbOpenSheet);
        bx += 148;
    }
    _ = btn(doc, bx, y, 72, if (enabled) "Disable" else "Enable", .normal, null, cbToggleEnabled);
    bx += 80;
    if (is_multi and removable) {
        _ = btn(doc, bx, y, 100, "Remove copy", .danger, null, cbRemoveCopy);
        bx += 108;
    }
    if (is_multi) _ = btn(doc, bx, y, 120, "Add account\u{2026}", .normal, null, cbAddAccount);
    y += 36;
    if (is_multi and removable) y += wrapLabel(doc, "Remove copy deletes only the file MeowTerm copied. Your accounts and their data stay.", x, y, w, 11, pal.tertiary) + 4;
    // Sheet off: the same rows sit in the pane.
    if (!runtime.settings.plugin_sheet and is_multi) {
        y += 6;
        y = sheetRows(doc, y, x, w);
    }
    return y;
}

fn c_badge() bool {
    return runtime.settings.borrowed_badge;
}

fn usageCell(parent: objc.Object, x: f64, y: f64, name: []const u8, pct: f64) void {
    const pal = wnd.palette;
    bar(parent, x, y, 52, pct);
    var tb: [24]u8 = undefined;
    _ = S.label(parent, std.fmt.bufPrint(&tb, "{s} {d:.0}%", .{ name, pct }) catch name, x + 58, y - 5, 56, 11, look.weight.regular, pal.secondary);
}

// Actions

fn host() ?objc.Object {
    return S.windowObj();
}

fn cbInstall(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.install(host() orelse return);
}

fn cbRemoveCopy(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.removeCopy(host() orelse return);
}

fn cbAddAccount(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.add(host() orelse return);
}

fn cbToggleEnabled(_: ?*anyopaque, _: f64, _: bool) void {
    S.commit("claude-multi", if (runtime.settings.claude_multi) "false" else "true");
    S.queueRebuild();
}

fn cbHide(_: ?*anyopaque, _: f64, _: bool) void {
    var b: [96]u8 = undefined;
    const next = plugins.withHidden(&b, runtime.settings.plugins_hidden, plugins.catalogue[sel].id, true);
    S.commit("plugins-hidden", if (next.len == 0) null else next);
    S.queueRebuild();
}

fn cbShowInList(_: ?*anyopaque, _: f64, _: bool) void {
    var b: [96]u8 = undefined;
    const next = plugins.withHidden(&b, runtime.settings.plugins_hidden, plugins.catalogue[sel].id, false);
    S.commit("plugins-hidden", if (next.len == 0) null else next);
    // The earlier switch counts as hidden too: switch it back on, or the plugin would stay hidden.
    if (!runtime.settings.claude_multi_card and std.mem.eql(u8, plugins.catalogue[sel].id, "claude-multi")) S.commit("claude-multi-card", "true");
    S.queueRebuild();
}

fn cbCheckAgain(_: ?*anyopaque, _: f64, _: bool) void {
    agents.rediscoverLogins(true);
    S.queueRebuild();
}

fn cbRevealFolder(_: ?*anyopaque, _: f64, _: bool) void {
    var b: [700]u8 = undefined;
    const p = fsutil.pathZ(&b, "{s}/.local/bin", .{fsutil.home()}) orelse return;
    if (!fsutil.exists(p)) return;
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(p).value});
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{url.value});
    u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(void, "activateFileViewerSelectingURLs:", .{arr.value});
}

fn cbOpenTab(ctx: ?*anyopaque, _: f64, _: bool) void {
    const v = @intFromPtr(ctx.?);
    const sign = v > 100;
    const i = (if (sign) v - 100 else v) - 1;
    if (i >= multi.max_accounts) return;
    multiui.open(acct_names[i][0..acct_name_len[i]], sign);
}

fn cbMore(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @intFromPtr(ctx.?) - 1;
    const w = host() orelse return;
    if (i >= multi.max_accounts) return;
    const view = w.getProperty(objc.Object, "contentView");
    const at = view.msgSend(u.Point, "convertPoint:fromView:", .{ w.getProperty(u.Point, "mouseLocationOutsideOfEventStream"), @as(?*anyopaque, null) });
    multiui.rowMenu(w, view, at, acct_names[i][0..acct_name_len[i]]);
}

// The settings sheet (P1B)

const SRow = struct { group: u8, key: []const u8, title: []const u8, help: []const u8, invert: bool = false };
const group_titles = [_][]const u8{ "Plugin switch", "Show", "Act", "Where the entries show" };

/// claude-multi's rows. shortcut: one plugin has settings, so the rows are a table here; a second plugin with settings moves
/// them onto its catalogue entry.
const srows = [_]SRow{
    .{ .group = 0, .key = "claude-multi", .title = "Use claude-multi", .help = "Finds borrowed logins and starts them with claude-multi NAME" },
    .{ .group = 1, .key = "account-everywhere", .title = "Show other accounts", .help = "Agent bar, usage card, sidebar rows, History, status bar" },
    .{ .group = 1, .key = "account-chip", .title = "Name chip", .help = "A small chip with the login name on rows, the agent bar and History" },
    .{ .group = 1, .key = "borrowed-badge", .title = "Borrowed badge", .help = "Marks a login that belongs to someone else, with a tooltip of the rules" },
    .{ .group = 1, .key = "account-rings-all", .title = "Other accounts in the notch on hover", .help = "The notch stays compact with your own Claude only", .invert = true },
    .{ .group = 1, .key = "new-claude-as", .title = "New Claude tab as\u{2026}", .help = "A submenu on the New Tab menu that starts a tab on one login" },
    .{ .group = 2, .key = "account-move", .title = "Move Session", .help = "Menu entry: Continue this chat with another account" },
    .{ .group = 2, .key = "account-switch", .title = "Switch Account", .help = "Menu entry: Switch account for this tab" },
    .{ .group = 3, .key = "acct-entry-sidebar", .title = "Sidebar rows", .help = "The row menu" },
    .{ .group = 3, .key = "acct-entry-tabstrip", .title = "Tab strip", .help = "The tab menu of the horizontal strip" },
    .{ .group = 3, .key = "acct-entry-agentbar", .title = "Agent-bar chip", .help = "The menu of the login chip" },
    .{ .group = 3, .key = "acct-entry-history", .title = "History", .help = "A hover button on a row and an action in the detail pane" },
};
const sheet_w: f64 = 520;
const srow_h: f64 = 46;

fn valueOn(key: []const u8) bool {
    var vb: [32]u8 = undefined;
    return std.mem.eql(u8, model.valueOf(&runtime.settings, key, &vb), "true");
}

/// The rows as cards, one per group, into `parent` at `x`, `w` wide. Used by the sheet and, with the sheet off, by the pane.
fn sheetRows(parent: objc.Object, y_in: f64, x: f64, w: f64) f64 {
    const pal = wnd.palette;
    var y = y_in;
    var g: u8 = 0;
    while (g < group_titles.len) : (g += 1) {
        var count: usize = 0;
        for (srows) |r| {
            if (r.group == g) count += 1;
        }
        if (count == 0) continue;
        y = sectionLabel(parent, group_titles[g], x, y, w);
        const h = @as(f64, @floatFromInt(count)) * srow_h;
        const cd = box(parent, .{ .x = x, .y = y, .w = w, .h = h }, pal.surface, 8);
        var ry: f64 = 0;
        var k: usize = 0;
        for (srows, 0..) |r, i| {
            if (r.group != g) continue;
            _ = S.label(cd, r.title, 12, ry + 7, w - 80, 12.5, look.weight.semibold, pal.text);
            _ = S.label(cd, r.help, 12, ry + 25, w - 80, 11, look.weight.regular, pal.tertiary);
            const on = if (r.invert) !valueOn(r.key) else valueOn(r.key);
            const sw = setctl.toggle(.{ .x = w - 12 - setctl.switch_w, .y = ry + (srow_h - setctl.switch_h) / 2, .w = setctl.switch_w, .h = setctl.switch_h }, on, @ptrFromInt(i + 1), cbSheetToggle);
            cd.msgSend(void, "addSubview:", .{sw.value});
            k += 1;
            if (k < count) {
                const hl = S.flipView(.{ .x = 12, .y = ry + srow_h - look.stroke.hairline, .w = w - 12, .h = look.stroke.hairline });
                hl.msgSend(void, "setWantsLayer:", .{true});
                hl.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{S.cgColor(pal.text, look.alpha.border)});
                cd.msgSend(void, "addSubview:", .{hl.value});
            }
            ry += srow_h;
        }
        y += h + 12;
    }
    y += wrapLabel(parent, "Move and Switch restart the agent in the tab with claude --resume, only when it is idle.", x, y, w, 11, pal.tertiary);
    return y + 4;
}

/// The height `sheetRows` takes at width `w` (the same sums, without building views).
fn sheetHeight(w: f64) f64 {
    var y: f64 = 8;
    var g: u8 = 0;
    while (g < group_titles.len) : (g += 1) {
        var count: usize = 0;
        for (srows) |r| {
            if (r.group == g) count += 1;
        }
        if (count == 0) continue;
        y += 18 + @as(f64, @floatFromInt(count)) * srow_h + 12;
    }
    const note = "Move and Switch restart the agent in the tab with claude --resume, only when it is idle.";
    const lines: f64 = @max(1, @ceil(draw.textWidth(note, 11, .regular) / @max(40, w - 6)));
    return y + lines * 15 + 2 + 4;
}

fn cbSheetToggle(ctx: ?*anyopaque, v: f64, _: bool) void {
    const i = @intFromPtr(ctx.?) - 1;
    if (i >= srows.len) return;
    const on = v > 0.5;
    const value = if (srows[i].invert) !on else on;
    S.commit(srows[i].key, if (value) "true" else "false");
}

fn cbOpenSheet(_: ?*anyopaque, _: f64, _: bool) void {
    openSheet();
}

fn scrimDown(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {}

fn sheetKey(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) closeSheet();
}

fn sheetCancel(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    closeSheet();
}

pub fn sheetOpen() bool {
    return sheet_view != null;
}

/// Opens the sheet over the settings window: a scrim over the whole window and a 520 wide sheet hanging from the top of the
/// page area. Esc and Done close it. No animation: it appears at once, so Reduce Motion needs no branch.
pub fn openSheet() void {
    defineClasses();
    if (sheet_view != null) return;
    const root = S.rootView();
    const pal = wnd.palette;
    const rb = root.getProperty(u.Rect, "bounds");
    const sc = scrim_cls.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{rb});
    sc.msgSend(void, "setWantsLayer:", .{true});
    const scrim_c = if (pal.is_light) theme.Color.rgb(0x14, 0x20, 0x3c) else theme.Color.rgb(0x05, 0x08, 0x10);
    sc.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{S.cgColor(scrim_c, if (pal.is_light) 0.25 else 0.55)});
    root.msgSend(void, "addSubview:", .{sc.value});
    scrim_view = sc;
    const inner_w = sheet_w - 32;
    const doc_h = sheetHeight(inner_w) + 12;
    const head_h_: f64 = 62;
    const foot_h: f64 = 52;
    const max_h: f64 = L.h - L.bar_h - 56;
    const scroll_h = @min(doc_h, max_h - head_h_ - foot_h);
    const total = head_h_ + scroll_h + foot_h;
    const detail_wd = L.w - L.list_w;
    const sh = sheet_cls.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = L.list_w + (detail_wd - sheet_w) / 2, .y = -8, .w = sheet_w, .h = total + 8 }});
    sh.msgSend(void, "setWantsLayer:", .{true});
    const layer = sh.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{S.cgColor(pal.surface_raised, 1)});
    layer.msgSend(void, "setBorderColor:", .{S.cgColor(pal.text, look.popup.edge())});
    layer.msgSend(void, "setBorderWidth:", .{look.stroke.hairline});
    layer.msgSend(void, "setCornerRadius:", .{look.popup.cardR()});
    layer.msgSend(void, "setMasksToBounds:", .{false});
    layer.msgSend(void, "setShadowOpacity:", .{look.popup.shadowOpacity(pal.is_light)});
    layer.msgSend(void, "setShadowRadius:", .{look.popup.shadowRadius()});
    layer.msgSend(void, "setShadowOffset:", .{u.Size{ .w = 0, .h = -look.popup.shadowDy() }});
    layer.msgSend(void, "setShadowColor:", .{u.nsColor(0, 0, 0, 1).getProperty(?*anyopaque, "CGColor")});
    root.msgSend(void, "addSubview:", .{sh.value});
    sheet_view = sh;
    // Header: the sheet starts 8 above the window, so everything below is offset by 8.
    tileView(sh, 16, 8 + 16, 26, 6, 'C', 12);
    _ = S.label(sh, "claude-multi settings", 50, 8 + 14, sheet_w - 66, 14, look.weight.semibold, pal.text);
    _ = S.label(sh, "Applies to every window. Changes save at once.", 50, 8 + 33, sheet_w - 66, 11, look.weight.regular, pal.tertiary);
    // Rows in a scroll view.
    const sv = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 8 + head_h_, .w = sheet_w, .h = scroll_h }}).msgSend(objc.Object, "autorelease", .{});
    u.overlayScroller(sv);
    const doc = S.flipView(.{ .x = 0, .y = 0, .w = sheet_w, .h = doc_h });
    _ = sheetRows(doc, 8, 16, inner_w);
    sv.msgSend(void, "setDocumentView:", .{doc.value});
    sv.msgSend(void, "setHasVerticalScroller:", .{doc_h > scroll_h});
    sv.msgSend(void, "setDrawsBackground:", .{false});
    sv.msgSend(void, "setAutohidesScrollers:", .{true});
    sh.msgSend(void, "addSubview:", .{sv.value});
    // Footer.
    const fy = 8 + head_h_ + scroll_h;
    const fl = S.flipView(.{ .x = 0, .y = fy, .w = sheet_w, .h = look.stroke.hairline });
    fl.msgSend(void, "setWantsLayer:", .{true});
    fl.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{S.cgColor(pal.text, look.alpha.border_focused)});
    sh.msgSend(void, "addSubview:", .{fl.value});
    _ = btn(sh, 16, fy + 13, 130, "Reset to defaults", .normal, null, cbSheetReset);
    _ = btn(sh, sheet_w - 16 - 80, fy + 13, 80, "Done", .primary, null, cbSheetDone);
    if (S.windowObj()) |w| _ = w.msgSend(bool, "makeFirstResponder:", .{sh.value});
}

fn cbSheetDone(_: ?*anyopaque, _: f64, _: bool) void {
    closeSheet();
}

fn cbSheetReset(_: ?*anyopaque, _: f64, _: bool) void {
    for (srows) |r| S.commit(r.key, null);
    closeSheet();
    openSheet();
    // closeSheet and commit queue a page rebuild that runs after this returns; select() calls raiseSheet() so the new
    // page does not cover the sheet.
}

/// Brings the scrim and the sheet back above the page after the settings window added a page view (P1-1).
pub fn raiseSheet() void {
    const root = S.rootView();
    if (scrim_view) |v| root.msgSend(void, "addSubview:", .{v.value});
    if (sheet_view) |v| root.msgSend(void, "addSubview:", .{v.value});
}

/// Removes the sheet and its scrim. Also called when the settings window closes.
pub fn closeSheet() void {
    if (sheet_view) |v| {
        v.msgSend(void, "removeFromSuperview", .{});
        v.msgSend(void, "release", .{});
        sheet_view = null;
    }
    if (scrim_view) |v| {
        v.msgSend(void, "removeFromSuperview", .{});
        v.msgSend(void, "release", .{});
        scrim_view = null;
    }
    S.queueRebuild();
}
