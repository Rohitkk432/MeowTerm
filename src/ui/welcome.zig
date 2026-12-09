//! The Welcome window (R2, M19), after the reference design's WelcomeView: the brand mark, the name, "Open a folder to
//! start", an Open Folder button and up to five recent folders. Up and Down light a folder, Return
//! opens it. The list is `recent-folders` in state.json (model/recents.zig).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const recents = @import("../model/recents.zig");
const paths = @import("../app/paths.zig");
const wnd = @import("window.zig");
const commands = @import("commands.zig");
const zoom = @import("zoom.zig");
const overlay = @import("overlay.zig");
const presets_ui = @import("presets.zig");
const persist = @import("../model/persist.zig");
const checklist = @import("../model/checklist.zig");
const runtime = @import("../ghostty/runtime.zig");
const notify = @import("../app/notify.zig");
const manager = @import("../agent/manager.zig");
const gpa = std.heap.c_allocator;
const W = look.welcome;

var win: ?objc.Object = null;
var view: objc.Object = undefined;
var arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.c_allocator);
var list: []const []const u8 = &.{};
var lit: ?usize = null;
var hover_btn = false;
/// The saved workspace presets, from `arena`; up to `max_presets` show under the recent folders.
var presets: []const persist.PresetInfo = &.{};
var lit_preset: ?usize = null;
const max_presets: usize = 4;

// The get-started card (round 2, 3e-A)

var flags = checklist.Flags{};
var agents_found = false;
const card_head: f64 = 30;
const card_row: f64 = 22;
const card_pad: f64 = 12;

fn flagsFile(buf: []u8) ?[:0]const u8 {
    var db: [600]u8 = undefined;
    const d = paths.supportDir(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/get-started", .{d}, 0) catch null;
}

fn loadFlags() void {
    var fb: [700]u8 = undefined;
    const p = flagsFile(&fb) orelse return;
    const text = paths.readAll(gpa, p) orelse return;
    defer gpa.free(text);
    flags = checklist.parse(text);
}

fn saveFlags() void {
    var fb: [700]u8 = undefined;
    const p = flagsFile(&fb) orelse return;
    var buf: [128]u8 = undefined;
    _ = paths.writeAll(p, checklist.format(&buf, flags));
}

fn stepDone(s: checklist.Step) bool {
    return switch (s) {
        .agents => agents_found or flags.has(s),
        .theme => runtime.settings.theme != null or flags.has(s),
        else => flags.has(s),
    };
}

fn doneCount() usize {
    var n: usize = 0;
    for ([_]checklist.Step{ .agents, .folder, .theme, .palette, .notify }) |s| {
        if (stepDone(s)) n += 1;
    }
    return n;
}

fn cardShown() bool {
    return runtime.settings.welcome_checklist and !flags.dismissed and doneCount() < checklist.count;
}

fn cardH() f64 {
    return if (cardShown()) card_head + card_row * checklist.count + card_pad else 0;
}

/// A step happened somewhere in the app (a folder opened, the palette shown, a test notification sent).
pub fn mark(step: checklist.Step) void {
    loadFlags();
    if (flags.has(step)) return;
    flags.set(step);
    saveFlags();
    refit();
}

fn refit() void {
    const w = win orelse return;
    base_h = totalHeight();
    zoom.fitWindow(w, W.w, base_h);
    view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn cardTop() f64 {
    return totalHeight() - cardH() - look.space.lg;
}

fn drawCard(pal: @import("theme.zig").Palette) void {
    if (!cardShown()) return;
    const top = cardTop();
    const r = u.Rect{ .x = content_x, .y = top, .w = W.content_w, .h = cardH() };
    draw.fillRound(r, look.radius.control, pal.surface, 1);
    var hb: [32]u8 = undefined;
    const head = std.fmt.bufPrint(&hb, "Get started  {d} of {d}", .{ doneCount(), checklist.count }) catch "Get started";
    draw.textMid(head, r.x + look.space.xl, top + card_head / 2, r.w, look.font.label, pal.text, .semibold);
    const dw = draw.textWidth("Dismiss", look.font.caption, .regular);
    draw.textMid("Dismiss", r.x + r.w - look.space.xl - dw, top + card_head / 2, dw + 2, look.font.caption, pal.tertiary, .regular);
    for ([_]checklist.Step{ .agents, .folder, .theme, .palette, .notify }, 0..) |s, i| {
        const cy = top + card_head + card_row * (@as(f64, @floatFromInt(i)) + 0.5);
        const done = stepDone(s);
        draw.symbolAt(if (done) "checkmark.circle.fill" else "circle", r.x + look.space.xl + 6, cy, look.font.label, look.weight.regular, if (done) pal.success else pal.tertiary, 1);
        draw.textMid(s.label(), r.x + look.space.xl + 22, cy, r.w - 2 * look.space.xl - 22, look.font.label, if (done) pal.secondary else pal.text, .regular);
    }
}

/// A click inside the card: Dismiss, or the row of a step that has an action of its own.
fn cardClick(p: u.Point) bool {
    if (!cardShown()) return false;
    const top = cardTop();
    if (p.x < content_x or p.x > content_x + W.content_w or p.y < top or p.y > top + cardH()) return false;
    if (p.y < top + card_head) {
        if (p.x > content_x + W.content_w - 80) {
            flags.dismissed = true;
            saveFlags();
            refit();
        }
        return true;
    }
    const i: usize = @intFromFloat((p.y - top - card_head) / card_row);
    switch (i) {
        1 => commands.openFolderDialog(),
        4 => {
            notify.post("MeowTerm", "This is a test notification.", null);
            mark(.notify);
        },
        else => {},
    }
    return true;
}

fn presetCount() usize {
    return @min(presets.len, max_presets);
}

/// Where the Presets block starts: under the recent folders, or under the button when there are none.
fn presetsTop() f64 {
    const L = recents.welcomeLayout();
    const shown = @min(list.len, W.recent_rows);
    const end = if (shown > 0) L.rows_y + @as(f64, @floatFromInt(shown)) * W.recent_pitch - look.space.xs else L.button_y + W.button_h;
    return end + W.gap;
}

fn presetRowRect(i: usize) u.Rect {
    return .{ .x = content_x, .y = presetsTop() + W.recent_head_h + W.recent_head_gap + @as(f64, @floatFromInt(i)) * W.recent_pitch, .w = W.content_w, .h = W.recent_pitch - look.space.xs };
}

/// The window's height: the recent folders' own, plus the Presets block when there is one.
fn totalHeight() f64 {
    const base = recents.welcomeHeight(@min(list.len, W.recent_rows));
    const n = presetCount();
    const card = if (cardShown()) cardH() + look.space.lg * 2 else 0;
    if (n == 0) return base + card;
    const rows_end = presetsTop() + W.recent_head_h + W.recent_head_gap + @as(f64, @floatFromInt(n)) * W.recent_pitch - look.space.xs;
    return @max(base, rows_end + W.pad_v) + card;
}

fn loadPresets() void {
    presets = presets_ui.list(arena.allocator());
}

fn load() void {
    loadFlags();
    agents_found = manager.cliExists("claude") or manager.cliExists("kiro-cli") or manager.cliExists("codex");
    _ = arena.reset(.free_all);
    list = &.{};
    presets = &.{};
    defer loadPresets();
    var db: [600]u8 = undefined;
    var pb: [700]u8 = undefined;
    const d = paths.supportDir(&db) orelse return;
    const p = std.fmt.bufPrintSentinel(&pb, "{s}/state.json", .{d}, 0) catch return;
    const text = paths.readAll(gpa, p) orelse return;
    defer gpa.free(text);
    const all = recents.list(arena.allocator(), text);
    // Only folders that still exist.
    var keep: std.ArrayList([]const u8) = .empty;
    for (all) |f| {
        var z: [1024]u8 = undefined;
        if (f.len >= z.len) continue;
        @memcpy(z[0..f.len], f);
        z[f.len] = 0;
        if (@import("../ipc/sys.zig").isDir(@ptrCast(&z))) keep.append(arena.allocator(), f) catch {};
    }
    list = keep.items;
}

/// The recent folders that still exist, newest first. Valid until the next call (the Open Recent menu).
pub fn recentFolders() []const []const u8 {
    load();
    return list;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirst(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

const content_x = (W.w - W.content_w) / 2;

fn buttonRect() u.Rect {
    const w = recents.welcomeButtonW(draw.textWidth(button_label, look.font.body, .medium));
    return .{ .x = recents.centredX(W.w, w), .y = recents.welcomeLayout().button_y, .w = w, .h = W.button_h };
}

const button_label = "Open Folder…";

fn rowRect(i: usize) u.Rect {
    const top = recents.welcomeLayout().rows_y;
    // the reference design: the rows are the content's own 380 points wide (`RecentRow`, WelcomeView.swift:126-157).
    return .{ .x = content_x, .y = top + @as(f64, @floatFromInt(i)) * W.recent_pitch, .w = W.content_w, .h = W.recent_pitch - look.space.xs };
}

/// One line centred across the window.
fn drawCentred(s: []const u8, y: f64, size: f64, c: @import("theme.zig").Color, face: draw.Face) void {
    const w = @min(draw.textWidth(s, size, face), W.content_w);
    draw.textFace(s, recents.centredX(W.w, w), y, w + 2, size, c, face);
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    // The reference design's WelcomeView sets no background: the window's own (`windowBackgroundColor`), near black in dark mode.
    u.cls("NSColor").msgSend(objc.Object, "windowBackgroundColor", .{}).msgSend(void, "setFill", .{});
    u.rectFill(b);
    const L = recents.welcomeLayout();
    drawMark(L.mark_y);
    drawCentred("MeowTerm", L.title_y, look.font.display, pal.text, .rounded_semibold);
    drawCentred("Open a folder to start", L.subtitle_y, look.font.body, pal.secondary, .regular);
    const br = buttonRect();
    // The reference design's prominent button: the one primary look of `draw.button`; the symbol and the label sit over it (K2).
    draw.button(br, "", look.font.body, look.radius.control, .primary, hover_btn, pal);
    const tw = draw.textWidth(button_label, look.font.body, .medium);
    const sx = br.x + W.button_pad_x;
    draw.symbolAt("folder", sx + W.button_icon_box / 2, br.y + br.h / 2, W.button_icon, look.weight.medium, pal.background, 1);
    draw.textMid(button_label, sx + W.button_icon_box + W.button_icon_gap, br.y + br.h / 2, tw + 4, look.font.body, pal.background, .medium);
    drawPresets(pal);
    drawCard(pal);
    if (list.len == 0) return;
    draw.textFace("Recent", content_x + look.space.lg, L.recent_y, W.content_w, look.font.caption, pal.tertiary, .medium);
    for (list[0..@min(list.len, W.recent_rows)], 0..) |f, i| {
        const r = rowRect(i);
        if (lit != null and lit.? == i) draw.fillRound(r, look.radius.control, pal.surface, 1);
        const cy = r.y + r.h / 2;
        // the reference design RecentRow: Inset.row (10 across), the folder, its name, a spacer of at least 12, then the parent
        // folder (home as "~") at the right edge, tertiary, cut at the head.
        draw.symbolAt("folder", r.x + 17, cy, look.font.label, look.weight.regular, pal.secondary, 1);
        const name = std.fs.path.basename(f);
        const nx = r.x + 35;
        const nw = @min(draw.textWidth(name, look.font.body, .medium), @max(0, r.w - 45 - look.space.xl));
        draw.textMid(name, nx, cy, nw + 2, look.font.body, pal.text, .medium);
        var pb: [1100]u8 = undefined;
        const parent = abbreviated(&pb, std.fs.path.dirname(f) orelse "");
        const room = @max(0, r.x + r.w - 10 - (nx + nw + look.space.xl));
        const pw = @min(draw.textWidth(parent, look.font.caption, .regular) + 2, room);
        draw.textCut(parent, .head, r.x + r.w - 10 - pw, cy, pw, look.font.caption, pal.tertiary);
    }
}

fn drawPresets(pal: @import("theme.zig").Palette) void {
    const n = presetCount();
    if (n == 0) return;
    draw.textFace("Presets", content_x + look.space.lg, presetsTop(), W.content_w, look.font.caption, pal.tertiary, .medium);
    for (presets[0..n], 0..) |p, i| {
        const r = presetRowRect(i);
        if (lit_preset != null and lit_preset.? == i) draw.fillRound(r, look.radius.control, pal.surface, 1);
        const cy = r.y + r.h / 2;
        draw.symbolAt("square.stack.3d.up", r.x + 17, cy, look.font.label, look.weight.regular, pal.secondary, 1);
        const nx = r.x + 35;
        var db: [96]u8 = undefined;
        const detail = presets_ui.detail(&db, p);
        const dw = @min(draw.textWidth(detail, look.font.caption, .regular) + 2, r.w * 0.5);
        const nw = @min(draw.textWidth(p.name, look.font.body, .medium), @max(0, r.w - 45 - dw - look.space.xl));
        draw.textMid(p.name, nx, cy, nw + 2, look.font.body, pal.text, .medium);
        draw.textMid(detail, r.x + r.w - 10 - dw, cy, dw, look.font.caption, pal.tertiary, .regular);
    }
}

fn presetAt(p: u.Point) ?usize {
    for (0..presetCount()) |i| {
        const r = presetRowRect(i);
        if (p.y >= r.y and p.y < r.y + r.h and p.x >= r.x and p.x < r.x + r.w) return i;
    }
    return null;
}

fn openPreset(i: usize) void {
    if (i >= presets.len) return;
    const name = gpa.dupe(u8, presets[i].name) catch return;
    defer gpa.free(name);
    // Open first: closing the last window would quit the app.
    if (presets_ui.open(name)) {
        if (win) |w| w.msgSend(void, "close", .{});
    }
}

/// The brand mark: the app icon chosen in Settings (the Dock icon), `W.mark` points square.
fn drawMark(y: f64) void {
    draw.appIcon(.{ .x = recents.centredX(W.w, W.mark), .y = y, .w = W.mark, .h = W.mark });
}

/// the reference design `URL.abbreviatedPath`: the home folder as "~".
fn abbreviated(buf: []u8, path: []const u8) []const u8 {
    const home = std.mem.span(std.c.getenv("HOME") orelse return path);
    if (home.len == 0 or !std.mem.startsWith(u8, path, home)) return path;
    return std.fmt.bufPrint(buf, "~{s}", .{path[home.len..]}) catch path;
}

fn rowAt(p: u.Point) ?usize {
    for (0..@min(list.len, W.recent_rows)) |i| {
        const r = rowRect(i);
        if (p.y >= r.y and p.y < r.y + r.h and p.x >= r.x and p.x < r.x + r.w) return i;
    }
    return null;
}

/// the reference design `.help(folder.path)`: the tooltip of a recent row is the full path.
fn tooltipFor(_: u.Id, p: u.Point) ?[]const u8 {
    if (presetAt(p) != null) return "Open this workspace preset in a new window";
    return if (rowAt(p)) |i| list[i] else null;
}

fn open(i: usize) void {
    if (i >= list.len) return;
    const path = gpa.dupe(u8, list[i]) catch return;
    defer gpa.free(path);
    // Open first: closing the last window would quit the app.
    _ = wnd.openFolder(path) catch |e| u.log("welcome: open failed: {s}", .{@errorName(e)});
    if (win) |w| w.msgSend(void, "close", .{});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = u.obj(self);
    const p = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    if (cardClick(p)) return;
    const br = buttonRect();
    if (p.x >= br.x and p.x < br.x + br.w and p.y >= br.y and p.y < br.y + br.h) {
        return commands.openFolderDialog();
    }
    for (0..@min(list.len, W.recent_rows)) |i| {
        const r = rowRect(i);
        if (p.y >= r.y and p.y < r.y + r.h and p.x >= r.x and p.x < r.x + r.w) return open(i);
    }
    if (presetAt(p)) |i| return openPreset(i);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = u.obj(self);
    const p = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const br = buttonRect();
    const over = p.x >= br.x and p.x < br.x + br.w and p.y >= br.y and p.y < br.y + br.h;
    var row: ?usize = null;
    for (0..@min(list.len, W.recent_rows)) |i| {
        const r = rowRect(i);
        if (p.y >= r.y and p.y < r.y + r.h and p.x >= r.x and p.x < r.x + r.w) row = i;
    }
    const prow = presetAt(p);
    if (over != hover_btn or row != lit or prow != lit_preset) {
        hover_btn = over;
        lit = row;
        lit_preset = prow;
        v.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

/// Key codes: 126 Up, 125 Down, 36 Return, 76 Enter.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const shown = @min(list.len, W.recent_rows);
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        126 => lit = recents.step(lit, shown, -1),
        125 => lit = recents.step(lit, shown, 1),
        36, 76 => if (lit) |i| return open(i),
        else => {},
    }
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

var base_h: f64 = 0;

/// The whole-UI zoom changed: the window follows.
pub fn rezoom() void {
    if (win) |w| zoom.fitWindow(w, W.w, base_h);
}

pub fn show() void {
    load();
    lit = null;
    lit_preset = null;
    const h = totalHeight();
    if (win) |w| {
        base_h = h;
        zoom.fitWindow(w, W.w, h);
        view.msgSend(void, "setNeedsDisplay:", .{true});
        w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
        return;
    }
    const cls = u.defineClass("NSView", "MTWelcomeView", null, .{
        .{ "isFlipped", isFlipped },
        .{ "acceptsFirstResponder", acceptsFirst },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "keyDown:", keyDown },
        .{ "performKeyEquivalent:", u.closeOnCmdW },
    }, null);
    const frame = u.Rect{ .x = 0, .y = 0, .w = W.w, .h = h };
    const w = u.cls("NSWindow").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 | 2 | 4 | (1 << 15)), @as(u64, 2), false });
    w.msgSend(void, "setTitlebarAppearsTransparent:", .{true});
    w.msgSend(void, "setTitleVisibility:", .{@as(i64, 1)});
    w.msgSend(void, "setTitle:", .{u.str("MeowTerm").value});
    w.msgSend(void, "setReleasedWhenClosed:", .{false});
    view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    overlay.registerTooltip(view, tooltipFor);
    w.msgSend(void, "setContentView:", .{view.value});
    base_h = h;
    zoom.fitWindow(w, W.w, h);
    w.msgSend(void, "center", .{});
    win = w;
    w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    _ = w.msgSend(bool, "makeFirstResponder:", .{view.value});
    u.activate();
}
