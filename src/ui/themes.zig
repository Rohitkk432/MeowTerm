//! The Appearance page (ui/settings.zig): light or dark, the four built-in pairs as pictures, the list of every theme behind
//! one button, the app icon and the text. A choice is written to the MeowTerm config at once. The list is a grid of
//! cards, each a small terminal in the theme's own colours, with a search field and filters; a star keeps a theme at hand.
//! Ghostty's own files are never written. The decisions about names live in model/themelist.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const paths = @import("../app/paths.zig");
const config = @import("../app/config.zig");
const runtime = @import("../ghostty/runtime.zig");
const setctl = @import("setctl.zig");
const model = @import("../model/settings.zig");
const tl = @import("../model/themelist.zig");
const zoom_model = @import("../model/zoom.zig");
const builtin = @import("../model/builtin_theme.zig");
const customthemes = @import("customthemes.zig");
const customicon = @import("customicon.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const zoom = @import("zoom.zig");
const overlay = @import("overlay.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const a11y = @import("a11y.zig");
const S = @import("settings.zig");
const gpa = std.heap.c_allocator;
const P = look.picker;
const L = look.settings;

var names: [][]u8 = &.{};
/// Rows of the list that pass the search and the filter, as indexes of `names`.
var shown: std.ArrayList(usize) = .empty;
var query_buf: [128]u8 = undefined;
var query_len: usize = 0;
var cache: std.StringHashMapUnmanaged(tl.Theme) = .empty;

const Filter = enum { all, light, dark, starred };
const filter_labels = [_][]const u8{ "All", "Light", "Dark", "Starred" };
var filter: Filter = .all;
/// The list of all themes is open in place of the page.
var list_open = false;
var icons_open = false;
/// A font was picked: terminals show it after a relaunch.
var font_waits = false;

// Views of the page in front; gone with it (`pageGone`).
var grid: ?objc.Object = null;
var search: ?objc.Object = null;
var zoom_label: ?objc.Object = null;
var hover: ?usize = null;
var cursor: usize = 0;

pub fn pageGone() void {
    grid = null;
    search = null;
    zoom_label = null;
    hover = null;
}

/// The window closed: the page opens at its front again.
pub fn windowClosed() void {
    list_open = false;
    icons_open = false;
}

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
        // Hidden files (.DS_Store) are not themes.
        if (name.len == 0 or name[0] == '.') continue;
        out.append(arena, arena.dupe(u8, name) catch continue) catch {};
    }
}

/// `<user config>/themes` first, then `<resources-dir>/themes`; the first name wins.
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
    tl.filter(gpa, names, query_buf[0..query_len], &shown) catch return;
    if (filter == .all) return;
    var n: usize = 0;
    for (shown.items) |i| if (passes(names[i])) {
        shown.items[n] = i;
        n += 1;
    };
    shown.shrinkRetainingCapacity(n);
}

fn passes(name: []const u8) bool {
    if (filter == .starred) return isStarred(name);
    // A built-in pair has both looks.
    if (builtin.pairNamed(name) != null) return true;
    return isLight(themeFor(name).bg) == (filter == .light);
}

fn isLight(c: tl.Rgb) bool {
    return 299 * @as(u32, c.r) + 587 * @as(u32, c.g) + 114 * @as(u32, c.b) > 128_000;
}

fn nameAt(i: usize) ?[]const u8 {
    return if (i < shown.items.len) names[shown.items[i]] else null;
}

// Stars: one theme name on each line of a file in MeowTerm's support folder

var stars: std.ArrayList([]u8) = .empty;
var stars_read = false;

fn starFile(buf: []u8) ?[:0]const u8 {
    var sb: [600]u8 = undefined;
    const d = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/starred-themes.txt", .{d}, 0) catch null;
}

fn isStarred(name: []const u8) bool {
    if (!stars_read) {
        stars_read = true;
        var pb: [700]u8 = undefined;
        if (starFile(&pb)) |p| if (paths.readAll(gpa, p)) |text| {
            defer gpa.free(text);
            var it = std.mem.tokenizeScalar(u8, text, '\n');
            while (it.next()) |line| stars.append(gpa, gpa.dupe(u8, line) catch continue) catch {};
        };
    }
    for (stars.items) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

fn toggleStar(name: []const u8) void {
    if (isStarred(name)) {
        for (stars.items, 0..) |s, i| if (std.mem.eql(u8, s, name)) {
            gpa.free(stars.orderedRemove(i));
            break;
        };
    } else stars.append(gpa, gpa.dupe(u8, name) catch return) catch return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (stars.items) |s| out.print(gpa, "{s}\n", .{s}) catch return;
    var pb: [700]u8 = undefined;
    const p = starFile(&pb) orelse return;
    paths.makeParents(p);
    _ = paths.writeAll(p, out.items);
    if (filter == .starred) refill() else redraw();
}

/// The colours of a theme file for its card, read once. A missing file gives the defaults.
fn themeFor(name: []const u8) tl.Theme {
    if (std.mem.eql(u8, name, tl.default_theme)) return builtin.theme;
    if (builtin.pairNamed(name)) |p| return p.half(runtime.darkHalf()).t;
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

fn saved() []const u8 {
    return builtin.effective(runtime.settings.theme, runtime.settings.ink_default);
}

/// The theme in use; the dark half of a light/dark pair. Valid until the next change.
pub fn currentName() ?[]const u8 {
    const n = saved();
    if (tl.parsePair(n)) |p| return p.dark;
    return n;
}

/// The preview of a custom theme being edited ended.
pub fn restorePreview() void {
    runtime.previewTheme(null);
    redraw();
}

fn forget(name: []const u8) void {
    if (cache.fetchRemove(name)) |kv| gpa.free(kv.key);
}

/// A custom theme was added, copied or removed: the list is read again.
pub fn customListChanged() void {
    loadList();
    S.queueRebuild();
}

/// "Use" in the Custom panel.
pub fn previewCustom(name: []const u8) void {
    use(name);
}

/// A custom theme was saved: its card is read again and it is used.
pub fn customSaved(name: []const u8) void {
    forget(name);
    customListChanged();
    runtime.previewTheme(null);
    use(name);
}

/// The theme in use was renamed in the builder: the config follows it.
pub fn customRenamed(old_name: []const u8, new: []const u8) void {
    forget(old_name);
    if (std.mem.eql(u8, saved(), old_name)) S.commit("theme", new);
}

/// A custom theme is about to go: when it is in use the default comes back.
pub fn customDeleted(name: []const u8) void {
    forget(name);
    if (std.mem.eql(u8, saved(), name)) S.commit("theme", null);
    customListChanged();
}

/// Writes the theme. The caller's text may live in the config that is read again, so it is copied first.
fn use(name: []const u8) void {
    var keep: [300]u8 = undefined;
    if (name.len > keep.len) return;
    @memcpy(keep[0..name.len], name);
    S.commit("theme", keep[0..name.len]);
    redraw();
}

/// `name` for one half of `theme = light:A,dark:B`, which follows the system's appearance; the other half stays.
fn useAs(slot: tl.Slot, name: []const u8) void {
    var b: [300]u8 = undefined;
    const value = tl.withSlot(&b, runtime.settings.theme, slot, name) orelse {
        if (S.windowObj()) |ns| overlay.alert(ns, "This theme cannot be used for one half", "Its name holds a comma or a colon.");
        return;
    };
    use(value);
}

fn color(c: tl.Rgb) theme.Color {
    return theme.Color.rgb(c.r, c.g, c.b);
}

// The page

fn ctxOf(i: usize) ?*anyopaque {
    return @ptrFromInt(i + 1);
}

fn idx(ctx: ?*anyopaque) usize {
    return @intFromPtr(ctx.?) - 1;
}

pub fn build(f: *S.Flow) void {
    if (names.len == 0) loadList();
    if (list_open) return buildList(f);
    const it = model.items[model.indexOf("theme-mode").?];
    const p = it.kind.popup;
    S.noteKey("theme-mode", f.y);
    S.noteKey("theme", f.y);
    const sw = setctl.segmentedWidth(p.labels);
    S.add(f.doc, setctl.segmented(.{ .x = f.x + f.w - sw, .y = f.y - 5, .w = sw, .h = setctl.seg_h }, it.title, p.labels, model.popupIndex(p.values, if (tl.parsePair(saved()) != null) "system" else config.dashName(runtime.settings.theme_mode)), null, cbMode));
    f.title("Theme");
    f.y += 4;
    const cols: usize = if (S.isNarrow()) 2 else builtin.pairs.len;
    const cn: f64 = @floatFromInt(cols);
    const w = @floor((f.w - L.pair_gap * (cn - 1)) / cn);
    const h = L.theme_h + 22;
    const now = saved();
    for (&builtin.pairs, 0..) |*pair, i| {
        const on = std.mem.eql(u8, pair.name, now);
        const x = f.x + @as(f64, @floatFromInt(i % cols)) * (w + L.pair_gap);
        const y = f.y + @as(f64, @floatFromInt(i / cols)) * (h + L.pair_gap);
        S.add(f.doc, setctl.custom(.{ .x = x, .y = y, .w = w, .h = h }, pair.name, if (on) "in use" else "", .radio, on, L.card_radius, pairPaint, ctxOf(i), cbPair));
    }
    const rows: f64 = @floatFromInt((builtin.pairs.len + cols - 1) / cols);
    f.y += rows * h + (rows - 1) * L.pair_gap + 8;
    if (builtin.pairNamed(now) == null) {
        var nb: [420]u8 = undefined;
        f.note(std.fmt.bufPrint(&nb, "In use: {s}. System, Light and Dark work with the four themes above.", .{now}) catch "");
        f.y -= L.group_gap - 6;
    }
    var lb: [96]u8 = undefined;
    const all = std.fmt.bufPrint(&lb, "All {d} themes, with light, dark and starred filters", .{names.len}) catch "All themes";
    S.add(f.doc, setctl.link(.{ .x = f.x, .y = f.y, .w = setctl.linkWidth(all), .h = 22 }, "", all, null, cbOpenList));
    f.y += 22 + L.group_gap;
    iconGroup(f);
    textGroup(f);
}

fn cbMode(_: ?*anyopaque, v: f64, _: bool) void {
    const i: usize = @intFromFloat(v);
    // Two themes that follow macOS: Light or Dark keeps the one of that side.
    if (tl.parsePair(saved())) |p| switch (@as(config.ThemeMode, @fromBackingInt(@intCast(i)))) {
        .system => return,
        .light => use(p.light),
        .dark => use(p.dark),
    };
    S.commit("theme-mode", model.items[model.indexOf("theme-mode").?].kind.popup.values[i]);
}

/// A pair as a picture: its dark half at the left, its light half at the right, each with a line of text and its accent.
fn pairPaint(ctx: ?*anyopaque, r: u.Rect, s: setctl.State) void {
    const pal = wnd.palette;
    const pair = &builtin.pairs[idx(ctx)];
    const box = u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = L.theme_h };
    draw.saveState();
    draw.clipRound(box, L.card_radius);
    for ([_]*const builtin.Variant{ &pair.dark, &pair.light }, 0..) |v, i| {
        const x = box.x + @as(f64, @floatFromInt(i)) * box.w / 2;
        draw.fillRect(.{ .x = x, .y = box.y, .w = box.w / 2 + 1, .h = box.h }, color(v.t.bg), 1);
        const bw = box.w / 2 - 24;
        draw.fillRound(.{ .x = x + 12, .y = box.y + 26, .w = bw, .h = 5 }, 2.5, color(v.t.fg), 1);
        draw.fillRound(.{ .x = x + 12, .y = box.y + 40, .w = bw * 0.55, .h = 5 }, 2.5, color(v.chrome.accent), 1);
    }
    draw.restoreState();
    if (s.on) draw.strokeRound(box, L.card_radius, pal.accent, 1, look.stroke.emphasis) else draw.strokeRound(box, L.card_radius, pal.text, if (s.hot) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
    const cy = r.y + r.h - 9;
    var x = r.x + 2;
    if (s.on) {
        draw.symbolAt("checkmark", x + 5, cy, 10, look.weight.semibold, pal.accent, 1);
        x += 15;
    }
    draw.textMid(pair.name, x, cy, r.w - 20, look.font.label, pal.text, if (s.on) .semibold else .regular);
}

fn cbPair(ctx: ?*anyopaque, v: f64, final: bool) void {
    const n: i64 = @intCast(builtin.pairs.len);
    // An arrow key moves the choice, and the keyboard with it.
    const i = if (final) idx(ctx) else @as(usize, @intCast(@mod(@as(i64, @intCast(idx(ctx))) + @as(i64, @intFromFloat(v)), n)));
    use(builtin.pairs[i].name);
    if (!final) S.focusNext(builtin.pairs[i].name);
}

fn cbOpenList(_: ?*anyopaque, _: f64, _: bool) void {
    list_open = true;
    u.onMain(null, openPage);
}

fn openPage(_: ?*anyopaque) callconv(.c) void {
    if (list_open) S.focusNext("Search themes");
    S.select(.appearance);
}

fn cbCloseList(_: ?*anyopaque, _: f64, _: bool) void {
    list_open = false;
    query_len = 0;
    filter = .all;
    u.onMain(null, openPage);
}

// App icon

const cats = config.AppIcon.all.len;
var icon_ids: std.ArrayList([]const u8) = .empty;
var icon_arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.c_allocator);
var drop_class: ?objc.Class = null;

fn reloadIcons() void {
    _ = icon_arena.reset(.retain_capacity);
    icon_ids = .empty;
    for (customicon.list(icon_arena.allocator())) |id| icon_ids.append(icon_arena.allocator(), id) catch {};
}

/// Draws icon `i` (a cat, then the user's own) in `r`.
fn drawIcon(i: usize, r: u.Rect) void {
    var pb: [900]u8 = undefined;
    if (i >= cats) {
        if (i - cats < icon_ids.items.len) if (customicon.pathOf(&pb, icon_ids.items[i - cats])) |path| {
            _ = draw.imageFile(path, r);
        };
        return;
    }
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).getProperty(objc.Object, "resourcePath");
    if (res.value == null) return;
    const path = std.fmt.bufPrint(&pb, "{s}/icons/{s}.png", .{ u.utf8(res), config.AppIcon.all[i].id() }) catch return;
    _ = draw.imageFile(path, r);
}

fn iconInUse(i: usize) bool {
    const own = runtime.settings.app_icon_custom;
    if (i < cats) return own.len == 0 and runtime.settings.app_icon == config.AppIcon.all[i];
    return std.mem.eql(u8, own, icon_ids.items[i - cats]);
}

fn iconName(buf: []u8, i: usize) []const u8 {
    if (i < cats) return config.AppIcon.all[i].label();
    return std.fmt.bufPrint(buf, "Your icon {d}", .{i - cats + 1}) catch "Your icon";
}

fn nowIconPaint(_: ?*anyopaque, r: u.Rect, _: setctl.State) void {
    for (0..cats + icon_ids.items.len) |i| if (iconInUse(i)) return drawIcon(i, r);
}

fn iconGroup(f: *S.Flow) void {
    if (drop_class == null) drop_class = u.defineClass("NSView", "MTIconDrop", null, .{
        .{ "isFlipped", yes },
        .{ "draggingEntered:", draggingEntered },
        .{ "prepareForDragOperation:", yesArg },
        .{ "performDragOperation:", performDrag },
    }, null);
    reloadIcons();
    // The whole group takes a dropped image.
    const box = drop_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = f.y, .w = f.x * 2 + f.w, .h = 100 }}).msgSend(objc.Object, "autorelease", .{});
    box.msgSend(void, "registerForDraggedTypes:", .{u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{u.str("public.file-url").value}).value});
    S.add(f.doc, box);
    S.noteKey("app-icon", f.y);
    var g = S.Flow{ .doc = box, .x = f.x, .w = f.w, .y = 0 };
    g.title("App icon");
    var c = g.card();
    const total = cats + icon_ids.items.len;
    var r = c.row(L.note_row_h);
    r.button("Change the app icon", if (icons_open) "Done" else "Change\u{2026}", .normal, null, cbIcons);
    var nb: [40]u8 = undefined;
    var name: []const u8 = "";
    for (0..total) |i| if (iconInUse(i)) {
        name = iconName(&nb, i);
        const cls = iconView();
        cls.msgSend(void, "setFrame:", .{u.Rect{ .x = 10, .y = 7, .w = 34, .h = 34 }});
        r.put(cls);
        if (i >= cats) r.button("", "Remove", .normal, null, cbRemoveIcon);
    };
    var tb: [60]u8 = undefined;
    r.textAt(54, name, std.fmt.bufPrint(&tb, "{d} icons, or add your own", .{total}) catch "");
    if (icons_open) {
        const step = P.icon_tile + P.grid_gap;
        const cols: usize = @intFromFloat(@max(1, @floor((c.w - 2 * L.row_pad_x + P.grid_gap) / step)));
        const rows: f64 = @floatFromInt((total + 1 + cols - 1) / cols);
        const tile_h = P.icon_tile + 20;
        r = c.row(rows * (tile_h + 8) + 16);
        for (0..total + 1) |i| {
            const at = u.Rect{ .x = L.row_pad_x + @as(f64, @floatFromInt(i % cols)) * step, .y = r.y + 12 + @as(f64, @floatFromInt(i / cols)) * (tile_h + 8), .w = P.icon_tile, .h = tile_h };
            const on = i < total and iconInUse(i);
            const label = if (i < total) iconName(&nb, i) else "Add your own icon";
            r.put(setctl.custom(at, label, if (on) "in use" else "", if (i < total) .radio else .button, on, look.radius.panel, iconPaint, ctxOf(i), cbIcon));
        }
    }
    c.end();
    box.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = f.y, .w = f.x * 2 + f.w, .h = g.y }});
    f.y += g.y;
}

var icon_class: ?objc.Class = null;

fn iconDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    nowIconPaint(null, u.obj(self).getProperty(u.Rect, "bounds"), .{ .hot = false, .on = true, .enabled = true });
}

/// The icon in use, as a picture in its row.
fn iconView() objc.Object {
    if (icon_class == null) icon_class = u.defineClass("NSView", "MTIconInUse", null, .{ .{ "isFlipped", yes }, .{ "drawRect:", iconDraw } }, null);
    return icon_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 34, .h = 34 }}).msgSend(objc.Object, "autorelease", .{});
}

fn iconPaint(ctx: ?*anyopaque, r: u.Rect, s: setctl.State) void {
    const pal = wnd.palette;
    const i = idx(ctx);
    const box = u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = P.icon_tile };
    draw.fillRound(box, look.radius.panel, if (s.hot) pal.surface_hover else pal.surface_raised, 1);
    const add_tile = i >= cats + icon_ids.items.len;
    if (add_tile) draw.symbolAt("plus", box.x + box.w / 2, box.y + box.h / 2, 20, look.weight.regular, pal.secondary, 1) else drawIcon(i, .{ .x = box.x + 6, .y = box.y + 6, .w = box.w - 12, .h = box.h - 12 });
    if (s.on) draw.strokeRound(box, look.radius.panel, pal.accent, 1, look.stroke.emphasis) else draw.strokeRound(box, look.radius.panel, pal.text, look.alpha.border, look.stroke.hairline);
    var nb: [40]u8 = undefined;
    const label = if (add_tile) "Add your own" else iconName(&nb, i);
    // The names are "Tuxedo, teal": under its own picture the colour is enough.
    const short = if (std.mem.indexOf(u8, label, ", ")) |at| label[at + 2 ..] else label;
    const w = @min(r.w, draw.textWidth(short, look.font.caption, .regular) + 1);
    draw.textMid(short, r.x + (r.w - w) / 2, r.y + P.icon_tile + 11, w, look.font.caption, if (s.on) pal.text else pal.secondary, .regular);
}

fn cbIcons(_: ?*anyopaque, _: f64, _: bool) void {
    icons_open = !icons_open;
    S.queueRebuild();
}

fn cbIcon(ctx: ?*anyopaque, v: f64, final: bool) void {
    const total = cats + icon_ids.items.len;
    if (idx(ctx) >= total) {
        if (final) addIcon();
        return;
    }
    const i: usize = if (final) idx(ctx) else @intCast(@mod(@as(i64, @intCast(idx(ctx))) + @as(i64, @intFromFloat(v)), @as(i64, @intCast(total))));
    if (i < cats) S.commit("app-icon", config.AppIcon.all[i].id()) else pickCustomIcon(icon_ids.items[i - cats]);
    var nb: [40]u8 = undefined;
    if (!final) S.focusNext(iconName(&nb, i));
}

fn pickCustomIcon(id: []const u8) void {
    var vb: [64]u8 = undefined;
    S.commit("app-icon", std.fmt.bufPrint(&vb, "{s}{s}", .{ customicon.prefix, id }) catch return);
}

/// Removes the user's own icon that is in use; the first cat takes its place.
fn cbRemoveIcon(_: ?*anyopaque, _: f64, _: bool) void {
    var keep: [48]u8 = undefined;
    const id = runtime.settings.app_icon_custom;
    if (id.len == 0 or id.len > keep.len) return;
    const n = id.len;
    @memcpy(keep[0..n], id);
    S.commit("app-icon", null);
    customicon.remove(keep[0..n]);
}

fn iconFailed(e: customicon.Error) void {
    const h = S.windowObj() orelse return;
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

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

// Text

var font_names: std.ArrayList([]u8) = .empty;

/// The fixed-pitch families that are installed, read once.
fn loadFonts() void {
    if (font_names.items.len > 0) return;
    const fm = u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{});
    const fams = fm.getProperty(objc.Object, "availableFontFamilies");
    const n = fams.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const fam = fams.msgSend(objc.Object, "objectAtIndex:", .{i});
        const f = fm.msgSend(u.Id, "fontWithFamily:traits:weight:size:", .{ fam.value, @as(u64, 0), @as(i64, 5), @as(f64, 12) });
        if (f == null or !u.obj(f).getProperty(bool, "isFixedPitch")) continue;
        const name = gpa.dupe(u8, u.utf8(fam)) catch continue;
        font_names.append(gpa, name) catch gpa.free(name);
    }
}

fn textGroup(f: *S.Flow) void {
    f.title("Text");
    var c = f.card();
    S.noteKey("interface-size", f.y);
    var r = c.row(L.note_row_h);
    const pct = zoom_model.percent(look.scale);
    var tb: [16]u8 = undefined;
    zoom_label = r.value(std.fmt.bufPrint(&tb, "{d} %", .{pct}) catch "", 52);
    r.put(setctl.slider(r.place(L.control_w - 60, 20), "Interface size", " percent", 60, 250, 10, @floatFromInt(pct), null, cbZoom));
    if (pct != 100) r.put(setctl.link(r.place(setctl.linkWidth("Reset"), 22), "Reset Interface size", "Reset", null, cbZoomReset));
    r.text("Interface size", "Same as \u{2318}= and \u{2318}\u{2212}");
    S.noteKey("font-family", f.y + c.h);
    r = c.row(L.note_row_h);
    loadFonts();
    const cur = runtime.settings.font_family orelse "";
    var labels: std.ArrayList([]const u8) = .empty;
    defer labels.deinit(gpa);
    labels.append(gpa, "Ghostty\u{2019}s font") catch {};
    var sel: usize = 0;
    for (font_names.items, 0..) |n, i| {
        labels.append(gpa, n) catch {};
        if (std.mem.eql(u8, n, cur)) sel = i + 1;
    }
    r.put(setctl.popup(r.place(L.control_w, L.button_h), "Terminal font", labels.items, sel, null, cbFont));
    if (font_waits) r.button("Relaunch MeowTerm", "Relaunch", .normal, null, cbRelaunch) else if (cur.len > 0) r.put(setctl.link(r.place(setctl.linkWidth("Reset"), 22), "Reset Terminal font", "Reset", null, cbFontReset));
    r.text("Terminal font", "Shows after a relaunch");
    c.end();
}

fn cbZoom(_: ?*anyopaque, v: f64, final: bool) void {
    const pct = @round(v / 10) * 10;
    if (zoom_label) |l| {
        var tb: [16]u8 = undefined;
        l.msgSend(void, "setStringValue:", .{u.strn(std.fmt.bufPrint(&tb, "{d} %", .{@as(u32, @intFromFloat(pct))}) catch "").value});
    }
    if (final) zoom.set(zoom_model.fromPercent(pct));
}

fn cbZoomReset(_: ?*anyopaque, _: f64, _: bool) void {
    zoom.reset();
}

fn cbFont(_: ?*anyopaque, v: f64, _: bool) void {
    const i: usize = @intFromFloat(v);
    if (i > font_names.items.len) return;
    font_waits = true;
    S.commit("font-family", if (i == 0) null else font_names.items[i - 1]);
}

fn cbFontReset(_: ?*anyopaque, _: f64, _: bool) void {
    font_waits = true;
    S.commit("font-family", null);
}

fn cbRelaunch(_: ?*anyopaque, _: f64, _: bool) void {
    @import("commands.zig").relaunch();
}

// The list of all themes

var grid_class: ?objc.Class = null;
var typed_target: ?objc.Object = null;
/// Where the grid starts on the page; the page's length follows its height.
var grid_top: f64 = 0;
/// The room around the cards for the focus ring.
const ring: f64 = 4;

fn buildList(f: *S.Flow) void {
    defineGrid();
    S.add(f.doc, setctl.link(.{ .x = f.x, .y = f.y, .w = setctl.linkWidth("\u{2039} Back"), .h = 22 }, "Back to Appearance", "\u{2039} Back", null, cbCloseList));
    const cw = setctl.buttonWidth("Custom\u{2026}");
    S.add(f.doc, setctl.button(.{ .x = f.x + f.w - cw, .y = f.y - 3, .w = cw, .h = L.button_h }, "Custom themes", "Custom\u{2026}", .normal, null, cbCustom));
    f.y += 34;
    const fw = setctl.segmentedWidth(&filter_labels);
    var hb: [40]u8 = undefined;
    var inner: objc.Object = undefined;
    S.add(f.doc, setctl.field(.{ .x = f.x, .y = f.y, .w = f.w - fw - 12, .h = L.field_h }, "Search themes", query_buf[0..query_len], std.fmt.bufPrint(&hb, "Search {d} themes", .{names.len}) catch "", &inner));
    inner.msgSend(void, "setDelegate:", .{typed_target.?.value});
    search = inner;
    S.add(f.doc, setctl.segmented(.{ .x = f.x + f.w - fw, .y = f.y + 1, .w = fw, .h = setctl.seg_h }, "Show", &filter_labels, @backingInt(filter), null, cbFilter));
    f.y += L.field_h + 8;
    _ = S.label(f.doc, "Right-click a theme to use it for light or dark only. The star keeps it in Starred.", f.x, f.y, f.w, look.font.caption, look.weight.regular, wnd.palette.secondary);
    f.y += 24;
    refilter();
    const g = grid_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = f.x - ring, .y = f.y - ring, .w = f.w + 2 * ring, .h = gridHeight(f.w) }}).msgSend(objc.Object, "autorelease", .{});
    // mouseEnteredAndExited, mouseMoved, activeAlways, inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), g.value, @as(?*anyopaque, null) });
    g.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    S.add(f.doc, g);
    grid = g;
    grid_top = f.y;
    cursor = if (selectedRow() >= 0) @intCast(selectedRow()) else 0;
    f.y += gridHeight(f.w);
}

fn cbCustom(_: ?*anyopaque, _: f64, _: bool) void {
    if (S.windowObj()) |ns| customthemes.open(ns);
}

fn cbFilter(_: ?*anyopaque, v: f64, _: bool) void {
    filter = @fromBackingInt(@intCast(@as(u2, @intFromFloat(v))));
    refill();
}

fn typed(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const s = u.utf8((search orelse return).msgSend(objc.Object, "stringValue", .{}));
    query_len = @min(s.len, query_buf.len);
    @memcpy(query_buf[0..query_len], s[0..query_len]);
    refill();
}

/// The search or the filter changed: the grid is as long as its rows.
fn refill() void {
    refilter();
    cursor = 0;
    hover = null;
    const g = grid orelse return;
    const fr = g.getProperty(u.Rect, "frame");
    const h = gridHeight(fr.w - 2 * ring);
    g.msgSend(void, "setFrame:", .{u.Rect{ .x = fr.x, .y = fr.y, .w = fr.w, .h = h }});
    S.pageHeight(grid_top + h);
    redraw();
}

fn redraw() void {
    if (grid) |g| g.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The cards are drawn in the live palette.
pub fn refresh() void {
    redraw();
}

const Layout = struct { cols: usize, cw: f64, ch: f64 };

fn layoutFor(w: f64) Layout {
    const cols: usize = @intFromFloat(@max(1, @floor((w + P.grid_gap) / (P.card_min + P.grid_gap))));
    const cn: f64 = @floatFromInt(cols);
    return .{ .cols = cols, .cw = (w - P.grid_gap * (cn - 1)) / cn, .ch = P.card_preview + P.card_footer };
}

fn gridLayout(g: objc.Object) Layout {
    return layoutFor(g.getProperty(u.Rect, "bounds").w - 2 * ring);
}

fn gridHeight(w: f64) f64 {
    const l = layoutFor(w);
    const rows: f64 = @floatFromInt((shown.items.len + l.cols - 1) / l.cols);
    return @max(60, rows * (l.ch + P.grid_gap) + 2 * ring);
}

fn cardRect(l: Layout, i: usize) u.Rect {
    return .{ .x = ring + @as(f64, @floatFromInt(i % l.cols)) * (l.cw + P.grid_gap), .y = ring + @as(f64, @floatFromInt(i / l.cols)) * (l.ch + P.grid_gap), .w = l.cw, .h = l.ch };
}

fn starRect(r: u.Rect) u.Rect {
    return .{ .x = r.x + r.w - 30, .y = r.y + P.card_preview, .w = 30, .h = P.card_footer };
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h;
}

fn gridDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const g = u.obj(self);
    const pal = wnd.palette;
    const l = gridLayout(g);
    if (shown.items.len == 0) {
        const none: []const u8 = if (names.len == 0) "No Ghostty themes found. Install Ghostty, or put theme files in ~/.config/ghostty/themes." else if (filter == .starred and query_len == 0) "No starred themes yet. Press the star on a theme." else "No theme has this name.";
        return draw.textMid(none, ring, 24, g.getProperty(u.Rect, "bounds").w - 8, look.font.label, pal.secondary, .regular);
    }
    const vis = g.getProperty(u.Rect, "visibleRect");
    const now = currentName() orelse "";
    const focused = if (S.windowObj()) |w| w.getProperty(u.Id, "firstResponder") == self else false;
    for (shown.items, 0..) |n, i| {
        const r = cardRect(l, i);
        if (r.y + r.h < vis.y or r.y > vis.y + vis.h) continue;
        drawCard(r, names[n], std.mem.eql(u8, now, names[n]), hover == i);
        if (focused and cursor == i) draw.focusRing(r, look.radius.panel, pal);
    }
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
    const cy = r.y + P.card_preview + P.card_footer / 2;
    var nx = r.x + look.space.lg;
    if (picked) {
        draw.symbolAt("checkmark", nx + 5, cy, P.symbol, look.weight.semibold, pal.accent, 1);
        nx += 16;
    }
    draw.textMid(name, nx, cy, r.x + r.w - 30 - nx, look.font.label, pal.text, if (picked) .semibold else .regular);
    const st = starRect(r);
    const starred = isStarred(name);
    if (starred or hovered) draw.symbolAt(if (starred) "star.fill" else "star", st.x + 15, cy, P.symbol, look.weight.regular, if (starred) pal.accent else pal.secondary, 1);
    if (picked) draw.strokeRound(r, look.radius.panel, pal.accent, 1, look.stroke.emphasis) else if (hovered) draw.strokeRound(r, look.radius.panel, pal.text, look.alpha.border_focused, look.stroke.hairline) else draw.strokeRound(r, look.radius.panel, pal.text, look.alpha.border, look.stroke.hairline);
}

fn defineGrid() void {
    if (grid_class != null) return;
    typed_target = u.defineClass("NSObject", "MTThemePicker", null, .{.{ "controlTextDidChange:", typed }}, null).msgSend(objc.Object, "new", .{});
    grid_class = u.defineClass("NSView", "MTThemeGrid", null, .{
        .{ "isFlipped", yes },
        .{ "drawRect:", gridDraw },
        .{ "mouseDown:", gridDown },
        .{ "rightMouseDown:", gridMenu },
        .{ "mouseMoved:", gridMoved },
        .{ "mouseExited:", gridExited },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "acceptsFirstResponder", yes },
        .{ "canBecomeKeyView", yes },
        .{ "becomeFirstResponder", gridFocus },
        .{ "resignFirstResponder", gridFocus },
        .{ "keyDown:", gridKey },
        .{ "isAccessibilityElement", yes },
        .{ "accessibilityRole", a11y.roleList },
        .{ "accessibilityLabel", gridLabel },
        .{ "accessibilityChildren", gridChildren },
    }, null);
    setctl.alsoKeyView(grid_class.?);
    a11y.registerPress("theme:", cardPressed);
    a11y.registerPress("star:", starPressed);
}

fn pointIn(v: objc.Object, ev: u.Id) u.Point {
    return v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn cardAt(g: objc.Object, p: u.Point) ?usize {
    const l = gridLayout(g);
    for (shown.items, 0..) |_, i| if (inRect(cardRect(l, i), p)) return i;
    return null;
}

fn gridDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const g = u.obj(self);
    const p = pointIn(g, ev);
    const i = cardAt(g, p) orelse return;
    cursor = i;
    if (inRect(starRect(cardRect(gridLayout(g), i)), p)) return toggleStar(nameAt(i).?);
    pick(i);
}

fn gridMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const now = cardAt(u.obj(self), pointIn(u.obj(self), ev));
    if (now == hover) return;
    hover = now;
    redraw();
}

fn gridExited(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hover = null;
    redraw();
}

fn gridFocus(self: u.Id, _: u.Sel) callconv(.c) bool {
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

/// Arrows move over the cards, Space or Return uses a theme, S sets or takes its star.
fn gridKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (setctl.tabKey(self, ev)) return;
    const g = u.obj(self);
    const l = gridLayout(g);
    const n = shown.items.len;
    if (n == 0) return;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        123 => cursor -|= 1,
        124 => cursor = @min(cursor + 1, n - 1),
        126 => if (cursor >= l.cols) {
            cursor -= l.cols;
        },
        125 => cursor = @min(cursor + l.cols, n - 1),
        36, 49, 76 => return pick(cursor),
        1 => return toggleStar(nameAt(cursor).?),
        else => return g.msgSendSuper(u.cls("NSView"), void, "keyDown:", .{ev}),
    }
    _ = g.msgSend(bool, "scrollRectToVisible:", .{cardRect(l, cursor)});
    redraw();
}

var menu_name: [128]u8 = undefined;
var menu_len: usize = 0;

fn gridMenu(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const g = u.obj(self);
    const p = pointIn(g, ev);
    const name = nameAt(cardAt(g, p) orelse return).?;
    const ns = S.windowObj() orelse return;
    if (name.len > menu_name.len) return;
    @memcpy(menu_name[0..name.len], name);
    menu_len = name.len;
    // A built-in pair has a light and a dark look of its own.
    const pair = builtin.pairNamed(name) != null;
    overlay.showMenu(ns, g, p, &.{
        .{ .title = "Use this theme", .tag = 1 },
        .{ .title = "Use when macOS is light", .tag = 2, .enabled = !pair },
        .{ .title = "Use when macOS is dark", .tag = 3, .enabled = !pair },
        .{ .rule = true },
        .{ .title = if (isStarred(name)) "Remove the star" else "Star", .tag = 4 },
    }, null, menuPicked);
}

fn menuPicked(_: ?*anyopaque, tag: i64) void {
    const name = menu_name[0..menu_len];
    switch (tag) {
        1 => use(name),
        2 => useAs(.light, name),
        3 => useAs(.dark, name),
        4 => toggleStar(name),
        else => {},
    }
}

fn gridLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Themes").value;
}

/// Every card, and the star of each card on screen.
fn gridChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const g = u.obj(self);
    const l = gridLayout(g);
    const vis = g.getProperty(u.Rect, "visibleRect");
    const now = currentName() orelse "";
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var specs: std.ArrayList(a11y.Spec) = .empty;
    for (shown.items, 0..) |n, i| {
        const r = cardRect(l, i);
        const on = std.mem.eql(u8, now, names[n]);
        specs.append(a, .{ .role = "AXRadioButton", .label = names[n], .rect = r, .selected = on, .value = if (on) "in use" else "", .ident = std.fmt.allocPrint(a, "theme:{d}", .{i}) catch "" }) catch break;
        if (r.y + r.h < vis.y or r.y > vis.y + vis.h) continue;
        specs.append(a, .{ .role = a11y.roles.button, .label = std.fmt.allocPrint(a, "{s} {s}", .{ if (isStarred(names[n])) "Remove the star of" else "Star", names[n] }) catch "Star", .rect = starRect(r), .ident = std.fmt.allocPrint(a, "star:{d}", .{i}) catch "" }) catch break;
    }
    return a11y.elements(g, specs.items);
}

fn cardPressed(rest: []const u8) void {
    pick(std.fmt.parseInt(usize, rest, 10) catch return);
}

fn starPressed(rest: []const u8) void {
    toggleStar(nameAt(std.fmt.parseInt(usize, rest, 10) catch return) orelse return);
}

pub fn pick(i: usize) void {
    use(nameAt(i) orelse return);
}

// For the self test driver (src/testing/selftest.zig)

pub fn window() ?objc.Object {
    return S.windowObj();
}

pub fn count() usize {
    return names.len;
}

/// Opens the list with this search.
pub fn setQuery(text: []const u8) void {
    query_len = @min(text.len, query_buf.len);
    @memcpy(query_buf[0..query_len], text[0..query_len]);
    list_open = true;
    S.select(.appearance);
}

pub fn rowOf(name: []const u8) ?usize {
    for (shown.items, 0..) |n, row| if (std.mem.eql(u8, names[n], name)) return row;
    return null;
}

pub fn scrollTo(row: usize) void {
    const g = grid orelse return;
    _ = g.msgSend(bool, "scrollRectToVisible:", .{cardRect(gridLayout(g), row)});
}

/// Window coordinates of the middle of a card.
pub fn rowPoint(row: usize) ?u.Point {
    const g = grid orelse return null;
    const r = cardRect(gridLayout(g), row);
    return g.msgSend(u.Point, "convertPoint:toView:", .{ u.Point{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 }, @as(?*anyopaque, null) });
}

pub fn selectedRow() i64 {
    return if (rowOf(currentName() orelse return -1)) |r| @intCast(r) else -1;
}

pub fn selectRow(row: usize) void {
    pick(row);
}

test "a theme is light by its background" {
    try std.testing.expect(isLight(.{ .r = 0xff, .g = 0xfa, .b = 0xf3 }));
    try std.testing.expect(!isLight(.{ .r = 0x1e, .g = 0x24, .b = 0x28 }));
}
