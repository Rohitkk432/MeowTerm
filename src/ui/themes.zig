//! The Appearance page of the settings window (ui/settings.zig), laid out like the reference design's theme page
//! (SettingsView.swift, ThemeSettings): the page title, a "Current" card with the six role swatches,
//! a search field, and a grid of cards, each a small terminal in the theme's own colours. A click
//! previews the theme in every terminal and in the sidebar and says "Previewing X: not saved". The
//! settings window's Save bar (Cmd+S) calls `save`, which writes `theme = X` to the MeowTerm config;
//! Revert, and closing the window without Save, go back to the saved theme. Ghostty's own files are
//! never written. The decisions live in model/themelist.zig; this file draws and applies.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const paths = @import("../app/paths.zig");
const config = @import("../app/config.zig");
const runtime = @import("../ghostty/runtime.zig");
const setctl = @import("setctl.zig");
const tl = @import("../model/themelist.zig");
const builtin = @import("../model/builtin_theme.zig");
const customthemes = @import("customthemes.zig");
const customicon = @import("customicon.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const overlay = @import("overlay.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const settings_model = @import("../model/settings.zig");
const gpa = std.heap.c_allocator;
const P = look.picker;

/// The settings window, set when the page is attached.
var host: ?objc.Object = null;
var attached = false;
var scroll: objc.Object = undefined;
var grid: objc.Object = undefined;
var search: objc.Object = undefined;
var delegate: objc.Object = undefined;
var status_buf: [300]u8 = undefined;
var status_len: usize = 0;
/// Called when the status line changes, so the settings window's Save bar can redraw.
pub var on_status: ?*const fn () void = null;
var delegate_class: ?objc.Class = null;
var custom_btn: ?objc.Object = null;
const custom_w: f64 = 88;
var grid_class: ?objc.Class = null;

var names: [][]u8 = &.{};
var shown: std.ArrayList(usize) = .empty;
var query_buf: [128]u8 = undefined;
var query: []const u8 = "";
var session = tl.Session{};
var cache: std.StringHashMapUnmanaged(tl.Theme) = .empty;
/// The card under the pointer (a row of `shown`), for its hover look.
var hover: ?usize = null;

// The list

fn readNames(path: []const u8, out: *std.ArrayList([]const u8), arena: std.mem.Allocator) void {
    const fm = u.cls("NSFileManager").msgSend(objc.Object, "defaultManager", .{});
    const arr = fm.msgSend(u.Id, "contentsOfDirectoryAtPath:error:", .{ u.strn(path).value, @as(?*anyopaque, null) });
    if (arr == null) return;
    const list = u.obj(arr);
    const n = list.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const name = u.utf8(list.msgSend(objc.Object, "objectAtIndex:", .{i}));
        // the reference design `Appearance.names`: hidden files (.DS_Store) are not themes.
        if (name.len == 0 or name[0] == '.') continue;
        out.append(arena, arena.dupe(u8, name) catch continue) catch {};
    }
}

/// A2: `<user config>/themes` first, then `<resources-dir>/themes`; the first name wins.
pub fn loadList() void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var user: std.ArrayList([]const u8) = .empty;
    var bundled: std.ArrayList([]const u8) = .empty;
    var ub: [600]u8 = undefined;
    // Custom themes first, so a custom theme hides a bundled one of the same name (its file is what Ghostty is given).
    const custom = customthemes.names(arena);
    for (custom) |n| user.append(arena, n) catch {};
    if (paths.userThemes(&ub)) |p| readNames(p, &user, arena);
    if (std.c.getenv("GHOSTTY_RESOURCES_DIR")) |r| {
        var rb: [700]u8 = undefined;
        if (std.fmt.bufPrint(&rb, "{s}/themes", .{std.mem.span(r)})) |p| readNames(p, &bundled, arena) else |_| {}
    }
    for (names) |n| gpa.free(n);
    gpa.free(names);
    names = tl.mergeWithBuiltin(gpa, user.items, bundled.items) catch &.{};
    refilter();
}

/// Every theme name, for `meow theme ls`. Valid until the next `loadList`.
pub fn allNames() []const []u8 {
    return names;
}

fn refilter() void {
    tl.filter(gpa, names, query, &shown) catch {};
}

fn nameAt(i: usize) ?[]const u8 {
    if (i >= shown.items.len) return null;
    return names[shown.items[i]];
}

/// The colours of a theme file for its card, read once. A missing file gives the defaults.
fn themeFor(name: []const u8) tl.Theme {
    if (std.mem.eql(u8, name, tl.default_theme)) return if (runtime.inkOn()) builtin.ink_theme else builtin.theme;
    if (cache.get(name)) |t| return t;
    var t = tl.Theme{};
    var buf: [900]u8 = undefined;
    var ub: [600]u8 = undefined;
    var cb: [900]u8 = undefined;
    const user: ?[:0]const u8 = if (paths.userThemes(&ub)) |d| (std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ d, name }, 0) catch null) else null;
    var data = if (paths.customThemeFile(&cb, name)) |cp| paths.readAll(gpa, cp) else null;
    if (data == null) data = if (user) |p| paths.readAll(gpa, p) else null;
    if (data == null) if (std.c.getenv("GHOSTTY_RESOURCES_DIR")) |r| {
        if (std.fmt.bufPrintSentinel(&buf, "{s}/themes/{s}", .{ std.mem.span(r), name }, 0)) |p| data = paths.readAll(gpa, p) else |_| {}
    };
    if (data) |d| {
        defer gpa.free(d);
        t = tl.parseTheme(d);
    }
    if (gpa.dupe(u8, name)) |key| cache.put(gpa, key, t) catch gpa.free(key) else |_| {}
    return t;
}

/// The colours of theme `name`, for the custom theme builder.
pub fn themeOf(name: []const u8) tl.Theme {
    return themeFor(name);
}

/// The theme the picker shows now (previewed, else saved); the dark half of a light/dark pair. Valid until the next change.
pub fn currentName() ?[]const u8 {
    const n = session.shown() orelse return null;
    if (tl.parsePair(n)) |p| return p.dark;
    return n;
}

/// Back to what the picker shows (the preview of a custom theme being edited ended).
pub fn restorePreview() void {
    runtime.previewTheme(session.previewing());
    redraw();
}

fn forget(name: []const u8) void {
    if (cache.fetchRemove(name)) |kv| gpa.free(kv.key);
}

/// A custom theme was added, copied or removed: the list is read again.
pub fn customListChanged() void {
    if (!attached) return;
    loadList();
    relayout();
    redraw();
}

/// "Use" in the Custom panel: previews the theme like a click on its card.
pub fn previewCustom(name: []const u8) void {
    if (!session.preview(name)) return;
    setStatus("Previewing {s}: not saved", .{name});
    redraw();
    u.onMain(null, runPreview);
}

/// A custom theme was saved: its card is read again and it is previewed, ready for Save.
pub fn customSaved(name: []const u8) void {
    forget(name);
    customListChanged();
    if (session.preview(name)) setStatus("Previewing {s}: not saved", .{name});
    runtime.previewTheme(session.previewing());
    redraw();
}

/// The saved theme was renamed in the builder: the config follows it.
pub fn customRenamed(old: []const u8, new: []const u8) void {
    forget(old);
    const saved = session.saved() orelse return;
    if (!std.mem.eql(u8, saved, old)) return;
    writeThemeKey(new);
    session.setSaved(new);
}

/// A custom theme is about to go: when it is the saved theme the key is cleared, when it is the preview the preview ends.
pub fn customDeleted(name: []const u8) void {
    forget(name);
    if (session.saved()) |s| if (std.mem.eql(u8, s, name)) {
        writeThemeKey(null);
        _ = session.revert();
        session.setSaved(null);
    };
    if (session.previewing()) |p| if (std.mem.eql(u8, p, name)) {
        _ = session.revert();
    };
    runtime.previewTheme(session.previewing());
    customListChanged();
}

fn writeThemeKey(value: ?[]const u8) void {
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = config.setKey(gpa, old, "theme", value) catch return;
    defer gpa.free(fresh);
    _ = paths.writeAll(p, fresh);
}

fn onCustom(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (host) |h| customthemes.open(h);
}

fn color(c: tl.Rgb) theme.Color {
    return theme.Color.rgb(c.r, c.g, c.b);
}

// Geometry, in the grid's flipped coordinates

const Layout = struct { cols: usize, cw: f64, ch: f64, pitch: f64, caption_y: f64, search_y: f64, top: f64, card_y: f64, icon_cap_y: f64, icon_y: f64, icon_per_row: usize };

/// The icon tiles: the four cats, the user's own icons, then the Add tile.
var icon_ids: std.ArrayList([]const u8) = .empty;
var icon_arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.c_allocator);
const cats = config.AppIcon.all.len;

fn tileCount() usize {
    return cats + icon_ids.items.len + 1;
}

fn reloadIcons() void {
    _ = icon_arena.reset(.retain_capacity);
    icon_ids = .empty;
    for (customicon.list(icon_arena.allocator())) |id| icon_ids.append(icon_arena.allocator(), id) catch {};
}

const icon_row_h: f64 = P.icon_tile + P.icon_label_h + 6;

fn layoutFor(w: f64) Layout {
    const inner = @max(w - 2 * P.pad, P.card_min);
    const cols: usize = @max(1, @as(usize, @intFromFloat(@floor((inner + P.grid_gap) / (P.card_min + P.grid_gap)))));
    const cn: f64 = @floatFromInt(cols);
    const cw = (inner - P.grid_gap * (cn - 1)) / cn;
    const ch = P.card_preview + P.card_footer;
    const caption_y = P.pad + look.settings.header_h;
    const card_y = caption_y + 18;
    const icon_cap_y = card_y + P.current_h + P.section_gap;
    const icon_y = icon_cap_y + 18;
    const per_row: usize = @max(1, @as(usize, @intFromFloat(@floor((inner + P.grid_gap) / (P.icon_tile + P.grid_gap)))));
    const rows: f64 = @floatFromInt((tileCount() + per_row - 1) / per_row);
    const search_y = icon_y + rows * icon_row_h + P.section_gap - 6;
    return .{ .icon_per_row = per_row, .icon_cap_y = icon_cap_y, .icon_y = icon_y, .cols = cols, .cw = cw, .ch = ch, .pitch = ch + P.grid_gap, .caption_y = caption_y, .search_y = search_y, .top = search_y + P.search_h + P.section_gap, .card_y = card_y };
}

/// App icon tile `i`: the cats first, then the user's icons, then the Add tile.
fn iconRect(l: Layout, i: usize) u.Rect {
    const col: f64 = @floatFromInt(i % l.icon_per_row);
    const row: f64 = @floatFromInt(i / l.icon_per_row);
    return .{ .x = P.pad + col * (P.icon_tile + P.grid_gap), .y = l.icon_y + row * icon_row_h, .w = P.icon_tile, .h = P.icon_tile };
}

var icon_hover: ?usize = null;

fn iconAtPoint(l: Layout, p: u.Point) ?usize {
    for (0..tileCount()) |i| {
        const r = iconRect(l, i);
        if (p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h + P.icon_label_h) return i;
    }
    return null;
}

/// The small x at the corner of one of the user's own icons.
fn removeRect(r: u.Rect) u.Rect {
    return .{ .x = r.x + r.w - 20, .y = r.y + 4, .w = 16, .h = 16 };
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h;
}

fn drawIcons(l: Layout) void {
    const pal = wnd.palette;
    draw.textFace("APP ICON", P.pad, l.icon_cap_y, 200, look.font.caption, pal.secondary, .medium);
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).getProperty(objc.Object, "resourcePath");
    const current = runtime.settings.app_icon_custom;
    for (0..tileCount()) |i| {
        const r = iconRect(l, i);
        const hot = icon_hover != null and icon_hover.? == i;
        const is_add = i == tileCount() - 1;
        draw.fillRound(r, look.radius.panel, if (hot) pal.surface_raised else pal.surface, 1);
        var picked = false;
        var label: []const u8 = "";
        if (is_add) {
            draw.symbolAt("plus", r.x + r.w / 2, r.y + r.h / 2, 22, look.weight.regular, if (hot) pal.text else pal.secondary, 1);
            label = "Add your own";
        } else if (i < cats) {
            const ic = config.AppIcon.all[i];
            picked = current.len == 0 and runtime.settings.app_icon == ic;
            label = ic.label();
            if (res.value != null) {
                var pb: [900]u8 = undefined;
                if (std.fmt.bufPrint(&pb, "{s}/icons/{s}.png", .{ u.utf8(res), ic.id() })) |path| {
                    _ = draw.imageFile(path, .{ .x = r.x + 6, .y = r.y + 6, .w = r.w - 12, .h = r.h - 12 });
                } else |_| {}
            }
        } else {
            const id = icon_ids.items[i - cats];
            picked = std.mem.eql(u8, current, id);
            label = "Your icon";
            var pb: [900]u8 = undefined;
            if (customicon.pathOf(&pb, id)) |path| _ = draw.imageFile(path, .{ .x = r.x + 6, .y = r.y + 6, .w = r.w - 12, .h = r.h - 12 });
            if (hot) {
                const x = removeRect(r);
                draw.fillDot(x.x + x.w / 2, x.y + x.h / 2, x.w, pal.background);
                draw.symbolAt("xmark", x.x + x.w / 2, x.y + x.h / 2, 9, look.weight.semibold, pal.text, 1);
            }
        }
        if (picked) draw.strokeRound(r, look.radius.panel, pal.accent, 1, look.stroke.emphasis) else draw.strokeRound(r, look.radius.panel, pal.text, if (hot) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
        draw.textFace(label, r.x, r.y + r.h + 4, P.icon_tile + P.grid_gap - 2, look.font.caption, if (picked) pal.text else pal.secondary, .regular);
    }
}

fn cardRect(l: Layout, i: usize) u.Rect {
    const row: f64 = @floatFromInt(i / l.cols);
    const col: f64 = @floatFromInt(i % l.cols);
    return .{ .x = P.pad + col * (l.cw + P.grid_gap), .y = l.top + row * l.pitch, .w = l.cw, .h = l.ch };
}

fn docHeight(l: Layout) f64 {
    const rows = (shown.items.len + l.cols - 1) / l.cols;
    const hint: f64 = if (names.len == 0) 40 else 0;
    return l.top + @as(f64, @floatFromInt(rows)) * l.pitch + hint + P.pad;
}

// Drawing

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.background, 1);
    const l = layoutFor(b.w);

    // The page header: title and one-line summary.
    draw.textFace(settings_model.Page.appearance.title(), P.pad, P.pad, b.w - 2 * P.pad, look.font.title2, pal.text, .bold);
    draw.textFace(settings_model.Page.appearance.summary(), P.pad, P.pad + 24, b.w - 2 * P.pad, look.font.body, pal.secondary, .regular);
    // Current: the saved or previewed theme and the roles MeowTerm draws with.
    draw.textFace("CURRENT", P.pad, l.caption_y, 200, look.font.caption, pal.secondary, .medium);
    const cr = u.Rect{ .x = P.pad, .y = l.card_y, .w = b.w - 2 * P.pad, .h = P.current_h };
    draw.fillRound(cr, look.radius.panel, pal.surface, 1);
    draw.strokeRound(cr, look.radius.panel, pal.text, look.alpha.border, look.stroke.hairline);
    draw.textFace(session.shown() orelse "From the Ghostty config", cr.x + look.space.xl + 2, cr.y + 11, cr.w - 200, look.font.body, pal.text, .regular);
    draw.textFace("Roles MeowTerm draws with, from this theme.", cr.x + look.space.xl + 2, cr.y + 31, cr.w - 200, look.font.caption, pal.secondary, .regular);
    const roles = [_]theme.Color{ pal.background, pal.text, pal.secondary, pal.tertiary, pal.accent, pal.danger };
    for (roles, 0..) |rc, i| {
        const sx = roleX(cr, i);
        draw.fillDot(sx + P.swatch / 2, cr.y + cr.h / 2, P.swatch, rc);
        draw.strokeDot(sx + P.swatch / 2, cr.y + cr.h / 2, P.swatch, pal.text, look.alpha.border, look.stroke.hairline);
    }

    drawIcons(l);

    if (names.len == 0) {
        draw.textFace("No Ghostty themes found. Install Ghostty, or put theme files in ~/.config/ghostty/themes.", P.pad, l.top, b.w - 2 * P.pad, look.font.label, pal.secondary, .regular);
        return;
    }
    const vis = u.obj(self).getProperty(u.Rect, "visibleRect");
    const shown_name = session.shown();
    for (shown.items, 0..) |idx, i| {
        const r = cardRect(l, i);
        if (r.y + r.h < vis.y or r.y > vis.y + vis.h) continue;
        drawCard(r, names[idx], shown_name != null and std.mem.eql(u8, shown_name.?, names[idx]), hover != null and hover.? == i);
    }
}

const role_names = [6][]const u8{ "Ground", "Text", "Secondary", "Hint", "Accent", "Danger" };

/// Left edge of role swatch `i` inside the Current card, right aligned.
fn roleX(cr: u.Rect, i: usize) f64 {
    const step = P.swatch + look.space.xs;
    return cr.x + cr.w - look.space.xl - 2 - step * 6 + look.space.xs + step * @as(f64, @floatFromInt(i));
}

/// M18: the tooltip over a card is the theme name, over a role swatch the role name.
fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const l = layoutFor(b.w);
    const cr = u.Rect{ .x = P.pad, .y = l.card_y, .w = b.w - 2 * P.pad, .h = P.current_h };
    for (role_names, 0..) |n, i| {
        const sx = roleX(cr, i);
        if (p.x >= sx and p.x <= sx + P.swatch and p.y >= cr.y and p.y <= cr.y + cr.h) return n;
    }
    if (iconAtPoint(l, p)) |i| {
        if (i < cats) return config.AppIcon.all[i].label();
        if (i == tileCount() - 1) return "Add your own: a PNG, JPEG or ICNS file. Choose one, or drop it on this page.";
        return "Your icon. Click to use it; the x removes it.";
    }
    for (shown.items, 0..) |_, i| {
        const r = cardRect(l, i);
        if (p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h) return nameAt(i);
    }
    return null;
}

fn drawCard(r: u.Rect, name: []const u8, picked: bool, hovered: bool) void {
    const pal = wnd.palette;
    const t = themeFor(name);
    var ansi: [16]theme.Color = undefined;
    for (&ansi, t.ansi) |*d, s| d.* = color(s);
    const tp = theme.Palette.derive(color(t.bg), color(t.fg), &ansi);
    draw.saveState();
    draw.clipRound(r, look.radius.panel);
    // A little terminal in the theme's own colours.
    draw.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = P.card_preview }, tp.background, 1);
    var x = r.x + look.space.xl;
    const y = r.y + look.space.lg;
    draw.textFace("❯", x, y, 14, look.font.caption, tp.accent, .mono);
    x += draw.textWidth("❯ ", look.font.caption, .mono);
    draw.textFace("meow", x, y, 60, look.font.caption, tp.text, .mono);
    x += draw.textWidth("meow ", look.font.caption, .mono);
    draw.textFace("--theme", x, y, r.w - (x - r.x) - look.space.md, look.font.caption, tp.secondary, .mono);
    var dx = r.x + look.space.xl + P.dot / 2;
    for (ansi[0..8]) |c| {
        draw.fillDot(dx, r.y + P.card_preview - look.space.xl - P.dot / 2, P.dot, c);
        dx += P.dot + look.space.xxs;
    }
    draw.fillRect(.{ .x = r.x, .y = r.y + P.card_preview, .w = r.w, .h = P.card_footer }, if (hovered) pal.surface_raised else pal.surface, 1);
    draw.restoreState();
    draw.textFace(name, r.x + look.space.xl, r.y + P.card_preview + 9, r.w - 2 * look.space.xl - 16, look.font.label, pal.text, .regular);
    if (picked) draw.symbol("checkmark", .{ .x = r.x + r.w - look.space.xl - P.symbol, .y = r.y + P.card_preview + 9, .w = P.symbol, .h = P.symbol }, pal.accent);
    if (picked) draw.strokeRound(r, look.radius.panel, pal.accent, 1, look.stroke.emphasis) else if (hovered) draw.strokeRound(r, look.radius.panel, pal.text, look.alpha.border_focused, look.stroke.hairline) else draw.strokeRound(r, look.radius.panel, pal.text, look.alpha.border, look.stroke.hairline);
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn setFrameSize(self: u.Id, _: u.Sel, size: u.Size) callconv(.c) void {
    const l = layoutFor(size.w);
    const v = u.obj(self);
    v.msgSendSuper(u.cls("NSView"), void, "setFrameSize:", .{u.Size{ .w = size.w, .h = docHeight(l) }});
    search.msgSend(void, "setFrame:", .{u.Rect{ .x = P.pad, .y = l.search_y, .w = size.w - 2 * P.pad - custom_w - P.grid_gap, .h = P.search_h }});
    if (custom_btn) |b| b.msgSend(void, "setFrame:", .{u.Rect{ .x = size.w - P.pad - custom_w, .y = l.search_y, .w = custom_w, .h = P.search_h }});
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

fn cardAt(v: objc.Object, ev: u.Id) ?usize {
    const p = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const l = layoutFor(v.getProperty(u.Rect, "bounds").w);
    for (shown.items, 0..) |_, i| {
        const r = cardRect(l, i);
        if (p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h) return i;
    }
    return null;
}

fn pointIn(v: objc.Object, ev: u.Id) u.Point {
    return v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const now = cardAt(u.obj(self), ev);
    const ic = iconAtPoint(layoutFor(u.obj(self).getProperty(u.Rect, "bounds").w), pointIn(u.obj(self), ev));
    if (now == hover and ic == icon_hover) return;
    hover = now;
    icon_hover = ic;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (hover == null and icon_hover == null) return;
    hover = null;
    icon_hover = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = u.obj(self);
    const p = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const l = layoutFor(v.getProperty(u.Rect, "bounds").w);
    if (iconAtPoint(l, p)) |i| {
        if (i < cats) return pickIcon(i);
        if (i == tileCount() - 1) return addIcon();
        const id = icon_ids.items[i - cats];
        if (inRect(removeRect(iconRect(l, i)), p)) return removeIcon(id);
        return pickCustomIcon(id);
    }
    for (shown.items, 0..) |_, i| {
        const r = cardRect(l, i);
        if (p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h) return pick(i);
    }
}

// Actions

/// A tile was clicked: the choice is written to the config at once (no Save bar), and the reload applies it.
fn pickCustomIcon(id: []const u8) void {
    var vb: [64]u8 = undefined;
    const v = std.fmt.bufPrint(&vb, "{s}{s}", .{ customicon.prefix, id }) catch return;
    @import("settings.zig").commit("app-icon", v);
    refresh();
}

fn removeIcon(id: []const u8) void {
    var keep: [48]u8 = undefined;
    if (id.len > keep.len) return;
    @memcpy(keep[0..id.len], id);
    const was_current = std.mem.eql(u8, runtime.settings.app_icon_custom, id);
    customicon.remove(keep[0..id.len]);
    reloadIcons();
    if (was_current) @import("settings.zig").commit("app-icon", config.AppIcon.tuxedo_teal.id());
    relayout();
    refresh();
}

fn iconFailed(e: customicon.Error) void {
    const h = host orelse return;
    overlay.alert(h, "App icon", switch (e) {
        error.TooMany => "You can keep up to 8 icons of your own. Remove one first.",
        error.NotImage => "That file is not a PNG, JPEG or ICNS image MeowTerm can read.",
        else => "The icon could not be saved.",
    });
}

/// A picked or dropped image becomes a square icon in MeowTerm's support folder and is used at once.
fn addIconFrom(path: []const u8) void {
    var ib: [16]u8 = undefined;
    const id = customicon.importFile(path, &ib) catch |e| return iconFailed(e);
    reloadIcons();
    relayout();
    pickCustomIcon(id);
}

fn addIcon() void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{true});
    dlg.msgSend(void, "setCanChooseDirectories:", .{false});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    dlg.msgSend(void, "setPrompt:", .{u.str("Use as icon").value});
    const exts = [_][:0]const u8{ "png", "jpg", "jpeg", "icns" };
    var ids: [exts.len]u.Id = undefined;
    for (exts, 0..) |e, i| ids[i] = u.str(e).value;
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObjects:count:", .{ @as([*]const u.Id, &ids), @as(u64, exts.len) });
    dlg.msgSend(void, "setAllowedFileTypes:", .{arr.value});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url == null) return;
    addIconFrom(u.utf8(u.obj(url).getProperty(objc.Object, "path")));
}

fn draggingEntered(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) u64 {
    return 1; // copy
}

fn performDrag(_: u.Id, _: u.Sel, info: u.Id) callconv(.c) bool {
    const pb = u.obj(info).msgSend(objc.Object, "draggingPasteboard", .{});
    const classes = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{u.cls("NSURL").value});
    const yes_n = u.cls("NSNumber").msgSend(objc.Object, "numberWithBool:", .{true});
    const opts = u.cls("NSDictionary").msgSend(objc.Object, "dictionaryWithObject:forKey:", .{ yes_n.value, u.str("NSPasteboardURLReadingFileURLsOnlyKey").value });
    const urls = pb.msgSend(u.Id, "readObjectsForClasses:options:", .{ classes.value, opts.value });
    if (urls == null or u.obj(urls).msgSend(u64, "count", .{}) == 0) return false;
    const path = u.obj(urls).msgSend(objc.Object, "objectAtIndex:", .{@as(u64, 0)}).msgSend(u.Id, "path", .{});
    if (path == null) return false;
    addIconFrom(u.utf8(u.obj(path)));
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn pickIcon(i: usize) void {
    @import("settings.zig").commit("app-icon", config.AppIcon.all[i].id());
    refresh();
}

fn setStatus(comptime fmt: []const u8, args: anytype) void {
    const text = std.fmt.bufPrint(&status_buf, fmt, args) catch return;
    status_len = text.len;
    u.log("themes: {s}", .{text});
    if (on_status) |f| f();
}

/// The status line under the page: "Previewing X: not saved", "All changes saved".
pub fn statusText() []const u8 {
    return status_buf[0..status_len];
}

/// A theme is being previewed and not saved: the Save bar shows its dot and enables Save and Revert.
pub fn unsaved() bool {
    return session.previewing() != null;
}

fn idleStatus() void {
    setStatus("All changes saved", .{});
}

fn redraw() void {
    if (attached) grid.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The preview is applied after the click handler returns (B13), never from inside it.
fn runPreview(_: ?*anyopaque) callconv(.c) void {
    runtime.previewTheme(session.previewing());
    redraw();
}

pub fn pick(i: usize) void {
    const name = nameAt(i) orelse return;
    if (!session.preview(name)) return;
    setStatus("Previewing {s}: not saved", .{name});
    redraw();
    u.onMain(null, runPreview);
}

pub fn save() void {
    const name = session.save() orelse return setStatus("Nothing to save: pick a theme first", .{});
    var keep: [128]u8 = undefined;
    @memcpy(keep[0..name.len], name);
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = config.setKey(gpa, old, "theme", builtin.saveValue(keep[0..name.len], runtime.settings.ink_default)) catch return;
    defer gpa.free(fresh);
    if (!paths.writeAll(p, fresh)) return setStatus("Could not write the MeowTerm config", .{});
    // Leaving the preview reloads, and the reload reads `theme` back from the file just written.
    runtime.previewTheme(null);
    setStatus("All changes saved", .{});
    redraw();
}

/// "Use as light" and "Use as dark": the previewed theme (else a plain saved one) becomes that half of
/// `theme = light:A,dark:B`, which Ghostty applies by the system appearance. The other half stays.
pub fn useAs(slot: tl.Slot) void {
    var name_buf: [128]u8 = undefined;
    const chosen: []const u8 = blk: {
        if (session.previewing()) |n| {
            @memcpy(name_buf[0..n.len], n);
            break :blk name_buf[0..n.len];
        }
        if (session.saved()) |n| if (tl.parsePair(n) == null) {
            @memcpy(name_buf[0..n.len], n);
            break :blk name_buf[0..n.len];
        };
        return setStatus("Pick a theme first, then choose light or dark", .{});
    };
    var pair_buf: [300]u8 = undefined;
    const value = tl.withSlot(&pair_buf, runtime.settings.theme, slot, chosen) orelse return setStatus("That theme name cannot be used in a pair", .{});
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = config.setKey(gpa, old, "theme", value) catch return;
    defer gpa.free(fresh);
    if (!paths.writeAll(p, fresh)) return setStatus("Could not write the MeowTerm config", .{});
    _ = session.revert();
    session.setSaved(value);
    runtime.previewTheme(null);
    setStatus("Saved: {s} for {s} appearance", .{ chosen, @tagName(slot) });
    redraw();
}

fn onUseLight(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    useAs(.light);
}

fn onUseDark(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    useAs(.dark);
}

pub fn revert() void {
    if (!session.revert()) return;
    runtime.previewTheme(null);
    setStatus("Reverted", .{});
    redraw();
}

// Cocoa callbacks

fn typed(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const s = u.utf8(search.msgSend(objc.Object, "stringValue", .{}));
    const n = @min(s.len, query_buf.len);
    @memcpy(query_buf[0..n], s[0..n]);
    query = query_buf[0..n];
    refilter();
    relayout();
}

fn relayout() void {
    const w = grid.getProperty(u.Rect, "frame").w;
    grid.msgSend(void, "setFrameSize:", .{u.Size{ .w = w, .h = 0 }});
}

/// Closing the settings window without Save leaves the saved theme in place.
pub fn windowClosed() void {
    if (session.close()) {
        u.log("themes: closed without Save, reverting", .{});
        runtime.previewTheme(null);
    }
    idleStatus();
}

/// "Use Ghostty's theme": the saved `theme` key goes away, so the Ghostty config's own theme applies.
pub fn useGhosttyTheme() void {
    var pb: [600]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse (gpa.alloc(u8, 0) catch return);
    defer gpa.free(old);
    const fresh = config.setKey(gpa, old, "theme", null) catch return;
    defer gpa.free(fresh);
    if (!paths.writeAll(p, fresh)) return setStatus("Could not write the MeowTerm config", .{});
    _ = session.revert();
    session.setSaved(null);
    runtime.previewTheme(null);
    setStatus("All changes saved", .{});
    redraw();
}

fn onUseGhostty(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    useGhosttyTheme();
}

/// Builds the page inside `parent` (once) and returns its scroll view; the settings window shows
/// and hides it. `frame` is in the parent's own coordinates.
pub fn attach(parent: objc.Object, frame: u.Rect, window_obj: objc.Object) objc.Object {
    host = window_obj;
    if (attached) return scroll;
    loadList();
    session.setSaved(runtime.settings.theme);
    delegate_class = u.defineClass("NSObject", "MTThemePicker", null, .{
        .{ "controlTextDidChange:", typed },
        .{ "mtUseGhostty:", onUseGhostty },
        .{ "mtUseLight:", onUseLight },
        .{ "mtUseDark:", onUseDark },
        .{ "mtCustom:", onCustom },
    }, null);
    grid_class = u.defineClass("NSView", "MTThemeGrid", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", drawRect },
        .{ "setFrameSize:", setFrameSize },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "draggingEntered:", draggingEntered },
        .{ "prepareForDragOperation:", yesArg },
        .{ "performDragOperation:", performDrag },
    }, null);
    delegate = delegate_class.?.msgSend(objc.Object, "new", .{});

    var title_buf: [48:0]u8 = undefined;
    const ph = std.fmt.bufPrintSentinel(&title_buf, "Search {d} themes", .{names.len}, 0) catch "Search themes";
    search = u.cls("NSSearchField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = P.pad, .y = 0, .w = frame.w - 2 * P.pad, .h = P.search_h }});
    search.msgSend(void, "setPlaceholderString:", .{u.str(ph).value});
    search.msgSend(void, "setDelegate:", .{delegate.value});
    search.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2)});

    grid = grid_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = frame.w, .h = 100 }});
    grid.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2)});
    grid.msgSend(void, "addSubview:", .{search.value});
    const drop_types = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{u.str("public.file-url").value});
    grid.msgSend(void, "registerForDraggedTypes:", .{drop_types.value});
    reloadIcons();
    // mouseEnteredAndExited | mouseMoved | activeInKeyWindow | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x20 | 0x200), grid.value, @as(?*anyopaque, null) });
    grid.msgSend(void, "addTrackingArea:", .{area.value});
    addUseButton(frame.w);
    const cb = if (runtime.settings.themed_controls)
        setctl.button(.{ .x = 0, .y = 0, .w = 90, .h = 24 }, "Custom\u{2026}", .normal, null, pillCustom)
    else blk: {
        const nb = u.cls("NSButton").msgSend(objc.Object, "buttonWithTitle:target:action:", .{ u.str("Custom\u{2026}").value, delegate.value, objc.sel("mtCustom:").value });
        nb.msgSend(void, "setBezelStyle:", .{@as(u64, 1)});
        break :blk nb;
    };
    cb.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1)});
    grid.msgSend(void, "addSubview:", .{cb.value});
    custom_btn = cb;
    addToolTips();
    scroll = u.cls("NSScrollView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    u.overlayScroller(scroll);
    scroll.msgSend(void, "setDocumentView:", .{grid.value});
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setDrawsBackground:", .{false});
    scroll.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    parent.msgSend(void, "addSubview:", .{scroll.value});
    attached = true;
    relayout();
    if (names.len == 0) setStatus("No themes found. Install Ghostty or add files to the themes folder.", .{}) else idleStatus();
    return scroll;
}

// N4: the Themes page's buttons as the Settings window's own pills (setctl), with the native bezel kept behind the setting.
fn pillCustom(_: ?*anyopaque, _: f64, final: bool) void {
    if (final) onCustom(null, null, null);
}
fn pillLight(_: ?*anyopaque, _: f64, final: bool) void {
    if (final) onUseLight(null, null, null);
}
fn pillDark(_: ?*anyopaque, _: f64, final: bool) void {
    if (final) onUseDark(null, null, null);
}
fn pillGhostty(_: ?*anyopaque, _: f64, final: bool) void {
    if (final) onUseGhostty(null, null, null);
}

fn pairButton(title: [:0]const u8, action: [:0]const u8, cb: setctl.Callback) objc.Object {
    if (runtime.settings.themed_controls) return setctl.button(.{ .x = 0, .y = 0, .w = 96, .h = 22 }, title, .normal, null, cb);
    const b = u.cls("NSButton").msgSend(objc.Object, "buttonWithTitle:target:action:", .{ u.str(title).value, delegate.value, objc.sel(action).value });
    b.msgSend(void, "setBezelStyle:", .{@as(u64, 15)});
    b.msgSend(void, "setControlSize:", .{@as(i64, 1)});
    return b;
}

fn addPairButton(width: f64, title: [:0]const u8, action: [:0]const u8, from_right: f64, cb: setctl.Callback) void {
    const b = pairButton(title, action, cb);
    b.msgSend(void, "setFrame:", .{u.Rect{ .x = width - P.pad - from_right, .y = layoutFor(width).caption_y - 6, .w = 96, .h = 22 }});
    b.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1)});
    grid.msgSend(void, "addSubview:", .{b.value});
}

fn addUseButton(width: f64) void {
    addPairButton(width, "Use as light", "mtUseLight:", 150 + 8 + 96 + 8 + 96, pillLight);
    addPairButton(width, "Use as dark", "mtUseDark:", 150 + 8 + 96, pillDark);
    const b = pairButton("Use Ghostty's theme", "mtUseGhostty:", pillGhostty);
    b.msgSend(void, "setFrame:", .{u.Rect{ .x = width - P.pad - 150, .y = layoutFor(width).caption_y - 6, .w = 150, .h = 22 }});
    b.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1)}); // stays at the right
    grid.msgSend(void, "addSubview:", .{b.value});
}

fn addToolTips() void {
    overlay.registerTooltip(grid, tooltipFor);
}

/// Called when the page is shown again: the list and the saved name may have changed.
pub fn shown_again() void {
    if (!attached) return;
    reloadIcons();
    if (session.previewing() == null) session.setSaved(runtime.settings.theme);
    relayout();
    refresh();
}

/// The page is drawn in the live palette, so it follows a preview like the rest of the app.
pub fn refresh() void {
    if (!attached) return;
    grid.msgSend(void, "setNeedsDisplay:", .{true});
}

// For hand-written checks and the old selftest driver

pub fn window() ?objc.Object {
    return host;
}

pub fn count() usize {
    return names.len;
}

pub fn setQuery(text: []const u8) void {
    search.msgSend(void, "setStringValue:", .{u.strn(text).value});
    typed(null, null, null);
}

pub fn rowOf(name: []const u8) ?usize {
    for (shown.items, 0..) |idx, row| if (std.mem.eql(u8, names[idx], name)) return row;
    return null;
}

pub fn scrollTo(row: usize) void {
    const l = layoutFor(grid.getProperty(u.Rect, "bounds").w);
    _ = grid.msgSend(bool, "scrollRectToVisible:", .{cardRect(l, row)});
}

/// Window coordinates of the middle of a card.
pub fn rowPoint(row: usize) ?u.Point {
    const l = layoutFor(grid.getProperty(u.Rect, "bounds").w);
    const r = cardRect(l, row);
    return grid.msgSend(u.Point, "convertPoint:toView:", .{ u.Point{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 }, @as(?*anyopaque, null) });
}

pub fn selectedRow() i64 {
    const s = session.shown() orelse return -1;
    return if (rowOf(s)) |r| @intCast(r) else -1;
}

pub fn selectRow(row: usize) void {
    pick(row);
}
