//! The updater's windows, all drawn in MeowTerm's own look: the banner at the top right of a window
//! ("MeowTerm 0.3.0 is ready", Restart now or Later), the update modal (version, size, release notes,
//! progress and the buttons for the state the updater is in), and the Restart question that names the
//! agents that are working. The logic is app/updater.zig; nothing here decides what to install.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const theme = @import("theme.zig");
const draw = @import("draw.zig");
const wnd = @import("window.zig");
const geometry = @import("geometry.zig");
const overlay = @import("overlay.zig");
const a11y = @import("a11y.zig");
const pk = @import("panelkeys.zig");
const downloads_ui = @import("downloads_ui.zig");
const settings_ui = @import("settings.zig");
const updater = @import("../app/updater.zig");
const downloader = @import("../app/downloader.zig");
const update = @import("../model/update.zig");
const dl = @import("../model/download.zig");
const agents = @import("../agent/manager.zig");
const Win = wnd.Win;
const gpa = std.heap.c_allocator;

/// Called once at launch, before the updater starts.
pub fn install() void {
    updater.on_change = refresh;
    updater.on_event = onEvent;
    downloader.on_change = refresh;
}

fn refresh() void {
    downloads_ui.refreshAll();
    @import("remoteui.zig").downloadChanged();
    if (modal_view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
    if (banner) |b| {
        const stale = switch (b.kind) {
            .available => updater.phase != .available,
            .ready => updater.phase != .ready,
            else => false,
        };
        if (stale) hideBanner() else b.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
    settings_ui.updatesChanged();
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn point(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

// Buttons shared by the banner and the modal

const Btn = enum { later, restart, details, ok, close, download, cancel, retry, page, check };

fn btnLabel(b: Btn) []const u8 {
    return switch (b) {
        .later => "Later",
        .restart => "Restart Now",
        .details => "Details",
        .ok => "OK",
        .close => "Close",
        .download => "Download and Install",
        .cancel => "Cancel Download",
        .retry => "Retry",
        .page => "Open Release Page",
        .check => "Check Again",
    };
}

const max_btns = 3;
const Row = struct { n: usize = 0, btn: [max_btns]Btn = undefined, rect: [max_btns]u.Rect = undefined };

/// Right-aligned from `right`, the last one is the primary. `y` is the top of the row.
fn layoutButtons(list: []const Btn, right: f64, y: f64, h: f64) Row {
    var r = Row{};
    var x = right;
    var i = list.len;
    while (i > 0) {
        i -= 1;
        const label = btnLabel(list[i]);
        const w = @max(70.0, draw.textWidth(label, look.font.label, .medium) + 28);
        x -= w;
        r.btn[i] = list[i];
        r.rect[i] = .{ .x = x, .y = y, .w = w, .h = h };
        x -= 8;
    }
    r.n = list.len;
    return r;
}

fn drawButtons(r: Row, hot: ?Btn, pal: theme.Palette) void {
    for (0..r.n) |i| {
        const primary = i + 1 == r.n and r.n > 0 and r.btn[i] != .close and r.btn[i] != .ok and r.btn[i] != .later and r.btn[i] != .details;
        const is_hot = if (hot) |h| h == r.btn[i] else false;
        draw.button(r.rect[i], btnLabel(r.btn[i]), look.font.label, look.radius.chip, if (primary) .primary else .normal, is_hot, pal);
    }
}

/// The buttons of a row as stops for the keyboard and VoiceOver.
fn rowStops(r: Row, out: *[max_btns]pk.Stop) []const pk.Stop {
    for (0..r.n) |i| out[i] = .{ .id = @backingInt(r.btn[i]), .label = btnLabel(r.btn[i]), .rect = r.rect[i], .radius = look.radius.chip };
    return out[0..r.n];
}

fn btnOf(rest: []const u8) ?Btn {
    return std.enums.fromInt(Btn, pk.idOf(rest));
}

fn btnAt(r: Row, p: u.Point) ?Btn {
    for (0..r.n) |i| if (inRect(r.rect[i], p)) return r.btn[i];
    return null;
}

// The banner

const BannerKind = enum { available, ready, notice, problem };
const Banner = struct { win: *Win, view: objc.Object, kind: BannerKind, title: [100]u8 = undefined, title_len: usize = 0, sub: [220]u8 = undefined, sub_len: usize = 0, hot: ?Btn = null };
var banner: ?*Banner = null;
var banner_class: ?objc.Class = null;
const banner_w: f64 = 440;
const banner_h: f64 = 64;

fn bannerButtons(k: BannerKind, out: *[2]Btn) []const Btn {
    switch (k) {
        .available => {
            out.* = .{ .later, .details };
            return out[0..2];
        },
        .ready => {
            out.* = .{ .later, .restart };
            return out[0..2];
        },
        .problem => {
            out.* = .{ .ok, .details };
            return out[0..2];
        },
        .notice => {
            out[0] = .ok;
            return out[0..1];
        },
    }
}

fn bannerRow(b: *const Banner) Row {
    var ab: [2]Btn = undefined;
    return layoutButtons(bannerButtons(b.kind, &ab), banner_w - 12, (banner_h - 24) / 2, 24);
}

fn bannerOf(self: u.Id) ?*Banner {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn bannerDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const b = bannerOf(self) orelse return;
    const pal = wnd.palette;
    const r = u.Rect{ .x = 0, .y = 0, .w = banner_w, .h = banner_h };
    draw.fillRound(r, look.radius.card, pal.surface_raised, 1);
    draw.strokeRound(r, look.radius.card, pal.text, look.alpha.border_focused, look.stroke.hairline);
    const row = bannerRow(b);
    const text_w = row.rect[0].x - 16 - 8;
    draw.fillDot(20, banner_h / 2, 8, if (b.kind == .problem) pal.warning else pal.accent);
    draw.textMid(b.title[0..b.title_len], 34, banner_h / 2 - 10, text_w - 18, look.font.body, pal.text, .semibold);
    draw.textMid(b.sub[0..b.sub_len], 34, banner_h / 2 + 10, text_w - 18, look.font.caption, pal.secondary, .regular);
    drawButtons(row, b.hot, pal);
}

fn bannerMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const b = bannerOf(self) orelse return;
    const h = btnAt(bannerRow(b), point(self, ev));
    if (h != b.hot) {
        b.hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn bannerLabel(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const b = bannerOf(self) orelse return null;
    var t: [340]u8 = undefined;
    return u.strn(std.fmt.bufPrint(&t, "{s}. {s}", .{ b.title[0..b.title_len], b.sub[0..b.sub_len] }) catch "Update").value;
}

fn bannerChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    var sb: [max_btns]pk.Stop = undefined;
    return pk.children(self, "upbanner:", rowStops(bannerRow(bannerOf(self) orelse return null), &sb));
}

fn bannerPressed(rest: []const u8) void {
    bannerClick(banner orelse return, btnOf(rest) orelse return);
}

fn bannerDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const b = bannerOf(self) orelse return;
    bannerClick(b, btnAt(bannerRow(b), point(self, ev)) orelse return);
}

fn bannerClick(b: *Banner, hit: Btn) void {
    const w = b.win;
    switch (hit) {
        .later => {
            if (b.kind == .ready) updater.later();
            hideBanner();
        },
        .restart => {
            hideBanner();
            restartFlow(w);
        },
        .details => {
            hideBanner();
            showModal(w);
        },
        else => hideBanner(),
    }
}

pub fn hideBanner() void {
    const b = banner orelse return;
    banner = null;
    b.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    b.view.msgSend(void, "removeFromSuperview", .{});
    gpa.destroy(b);
}

pub fn windowClosed(w: *Win) void {
    if (banner) |b| if (b.win == w) hideBanner();
    if (modal_win == w) overlay.closePopover(w.ns);
    downloads_ui.windowClosed(w);
}

fn showBanner(w: *Win, kind: BannerKind, comptime tfmt: []const u8, targs: anytype, sub: []const u8) void {
    hideBanner();
    const cls = banner_class orelse blk: {
        banner_class = u.defineClass("NSView", "MTUpdateBanner", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", bannerDraw },
            .{ "mouseDown:", bannerDown },
            .{ "mouseMoved:", bannerMoved },
            .{ "acceptsFirstMouse:", yesArg },
            .{ "isAccessibilityElement", yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", bannerLabel },
            .{ "accessibilityChildren", bannerChildren },
        }, null);
        a11y.registerPress("upbanner:", bannerPressed);
        break :blk banner_class.?;
    };
    const b = gpa.create(Banner) catch return;
    const rb = w.root.getProperty(u.Rect, "bounds");
    const inset = look.z(look.space.panel_inset);
    const s = look.scale;
    const x = rb.w - banner_w * s - inset - 12;
    const y = rb.h - geometry.titleRowH() - w.reveal - banner_h * s - 10;
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = @max(8, x), .y = @max(8, y), .w = banner_w * s, .h = banner_h * s }});
    view.msgSend(void, "setBoundsSize:", .{u.Size{ .w = banner_w, .h = banner_h }});
    b.* = .{ .win = w, .view = view, .kind = kind };
    const t = std.fmt.bufPrint(&b.title, tfmt, targs) catch b.title[0..0];
    b.title_len = t.len;
    const n = @min(sub.len, b.sub.len);
    @memcpy(b.sub[0..n], sub[0..n]);
    b.sub_len = n;
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(b))));
    // Stays at the top right when the window is resized: flexible left and bottom margins.
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 8)});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    w.root.msgSend(void, "addSubview:", .{view.value});
    banner = b;
}

// Events from the updater

fn onEvent(ev: updater.Event) void {
    const w = wnd.current() orelse return;
    const ask = updater.event_asked;
    const cur = updater.currentVersion();
    const ver = if (updater.release) |*r| r.version else updater.readyVersion();
    switch (ev) {
        .available => if (ask) showModal(w) else showBanner(w, .available, "MeowTerm {s} is available", .{ver}, "Details shows what is new."),
        .ready => if (ask) showModal(w) else showBanner(w, .ready, "MeowTerm {s} is ready", .{updater.readyVersion()}, "Restart to install it. Later installs it when you quit."),
        .up_to_date => {
            var b: [120]u8 = undefined;
            overlay.alert(w.ns, "MeowTerm is up to date", std.fmt.bufPrint(&b, "Version {s} is the newest release.", .{cur}) catch "");
        },
        .check_failed => overlay.alert(w.ns, "Could not check for updates", updater.messageText()),
        .refused => if (ask) showModal(w) else showBanner(w, .problem, "An update was not installed", .{}, updater.messageText()),
        .swap_done => showBanner(w, .notice, "MeowTerm was updated", .{}, updater.messageText()),
        .swap_failed => showBanner(w, .problem, "The update did not install", .{}, updater.messageText()),
    }
}

// Restart

/// Restart now: asks first when an agent is working, naming each, then quits and lets the swap run.
pub fn restartFlow(w: *Win) void {
    var nb: [400]u8 = undefined;
    const names = agents.workingNames(&nb);
    if (names.len == 0) return updater.restartNow();
    var bb: [520]u8 = undefined;
    const body = std.fmt.bufPrint(&bb, "These agents are working and stop when MeowTerm quits: {s}. Restart anyway?", .{names}) catch "Agents are working and stop when MeowTerm quits. Restart anyway?";
    overlay.confirm(w.ns, "Restart to update?", body, "Restart", true, null, restartYes, null);
}

fn restartYes(_: ?*anyopaque) void {
    updater.restartNow();
}

// The modal

const modal_w: f64 = 500;
const modal_h: f64 = 430;
const mpad: f64 = 20;
const head_h: f64 = 64;
const status_h: f64 = 62;
const notes_top: f64 = head_h + status_h + 22;
const foot_h: f64 = 64;

var modal_view: ?objc.Object = null;
var modal_win: ?*Win = null;
var modal_class: ?objc.Class = null;
var modal_hot: ?Btn = null;
var modal_at: i32 = pk.none;
var notes: ?[]u8 = null;
var notes_scroll: f64 = 0;

fn notesRect() u.Rect {
    return .{ .x = mpad, .y = notes_top, .w = modal_w - 2 * mpad, .h = modal_h - foot_h - notes_top };
}

fn modalButtons(out: *[3]Btn) []const Btn {
    const rel = if (updater.release) |*r| r else null;
    switch (updater.phase) {
        .checking, .verifying, .staging => {
            out[0] = .close;
            return out[0..1];
        },
        .downloading => {
            out.* = .{ .close, .cancel, undefined };
            return out[0..2];
        },
        .ready => {
            out.* = .{ .later, .restart, undefined };
            return out[0..2];
        },
        .available => {
            if (rel != null and !rel.?.installable()) {
                out.* = .{ .close, .page, undefined };
                return out[0..2];
            }
            out.* = .{ .close, .download, undefined };
            return out[0..2];
        },
        .failed => {
            if (rel != null) {
                out.* = .{ .close, .page, .retry };
                return out[0..3];
            }
            out.* = .{ .close, .check, undefined };
            return out[0..2];
        },
        .idle => {
            out.* = .{ .close, .check, undefined };
            return out[0..2];
        },
    }
}

fn modalRow() Row {
    var ab: [3]Btn = undefined;
    return layoutButtons(modalButtons(&ab), modal_w - mpad, modal_h - foot_h + (foot_h - 28) / 2, 28);
}

fn updateItem() ?*const dl.Item {
    for (downloader.mgr.items.items) |*it| if (it.owner == .update) return it;
    return null;
}

fn modalDraw(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    const rel = if (updater.release) |*r| r else null;
    var tb: [96]u8 = undefined;
    const title: []const u8 = if (rel) |r| (std.fmt.bufPrint(&tb, "MeowTerm {s}", .{r.version}) catch "MeowTerm") else if (updater.phase == .ready) (std.fmt.bufPrint(&tb, "MeowTerm {s}", .{updater.readyVersion()}) catch "MeowTerm") else "Software Update";
    draw.textMid(title, mpad, 30, modal_w - 2 * mpad, look.font.title2, pal.text, .rounded_semibold);
    var sb: [160]u8 = undefined;
    var s1: [24]u8 = undefined;
    const sub: []const u8 = if (rel) |r| (std.fmt.bufPrint(&sb, "You have {s}{s}{s}{s}", .{
        updater.currentVersion(),
        if (r.dmg_size > 0) " \u{00B7} " else "",
        if (r.dmg_size > 0) dl.fmtBytes(&s1, r.dmg_size) else "",
        if (r.prerelease) " \u{00B7} pre-release" else "",
    }) catch "") else (std.fmt.bufPrint(&sb, "You have {s}", .{updater.currentVersion()}) catch "");
    draw.textMid(sub, mpad, 52, modal_w - 2 * mpad, look.font.caption, pal.secondary, .regular);
    draw.fillRect(.{ .x = mpad, .y = head_h, .w = modal_w - 2 * mpad, .h = 1 }, pal.text, look.alpha.border);
    drawStatus(pal);
    // Release notes.
    draw.textMid("What's new", mpad, notes_top - 12, 200, look.font.label, pal.secondary, .medium);
    const nr = notesRect();
    draw.fillRound(nr, look.radius.control, pal.background, 1);
    draw.strokeRound(nr, look.radius.control, pal.text, look.alpha.border, look.stroke.hairline);
    const text: []const u8 = notes orelse "";
    if (text.len == 0) {
        draw.textMid("No release notes.", nr.x + 12, nr.y + 20, nr.w - 24, look.font.label, pal.tertiary, .regular);
    } else {
        draw.saveState();
        draw.clipRound(nr, look.radius.control);
        const inner_w = nr.w - 24;
        const th = draw.textHeight(text, inner_w, look.font.label, .regular);
        draw.textWrapped(text, .{ .x = nr.x + 12, .y = nr.y + 10 - notes_scroll, .w = inner_w, .h = th }, look.font.label, pal.text, .regular);
        draw.restoreState();
    }
    drawButtons(modalRow(), modal_hot, pal);
    var stops: [max_btns]pk.Stop = undefined;
    pk.ring(rowStops(modalRow(), &stops), modal_at);
}

fn drawStatus(pal: theme.Palette) void {
    const x = mpad;
    const w = modal_w - 2 * mpad;
    const top = head_h + 8;
    var sb: [200]u8 = undefined;
    switch (updater.phase) {
        .downloading => {
            const it = updateItem();
            var db: [160]u8 = undefined;
            const detail: []const u8 = if (it) |i| dl.detail(&db, i) else "Starting\u{2026}";
            draw.textMid("Downloading the update\u{2026}", x, top + 14, w, look.font.body, pal.text, .medium);
            draw.textMid(detail, x, top + 34, w, look.font.caption, pal.secondary, .regular);
            drawBar(.{ .x = x, .y = top + 46, .w = w, .h = 4 }, if (it) |i| i.fraction() else null, pal.accent, pal);
        },
        .verifying, .staging, .checking => {
            draw.textMid(updater.statusLine(&sb), x, top + 14, w, look.font.body, pal.text, .medium);
            draw.textMid("The checksum and the signature are checked before anything is installed.", x, top + 34, w, look.font.caption, pal.secondary, .regular);
            drawBar(.{ .x = x, .y = top + 46, .w = w, .h = 4 }, null, pal.accent, pal);
        },
        .ready => {
            draw.textMid(updater.statusLine(&sb), x, top + 14, w, look.font.body, pal.success, .medium);
            draw.textMid("Later installs it when you quit MeowTerm.", x, top + 34, w, look.font.caption, pal.secondary, .regular);
        },
        .available => {
            if (updater.release) |*r| if (!r.installable()) {
                draw.textWrapped(r.problem, .{ .x = x, .y = top + 4, .w = w, .h = 44 }, look.font.label, pal.danger, .regular);
                return;
            };
            draw.textMid("A new version is available.", x, top + 14, w, look.font.body, pal.text, .medium);
            draw.textMid("It is checked against its signature before it installs.", x, top + 34, w, look.font.caption, pal.secondary, .regular);
        },
        .failed => draw.textWrapped(updater.statusLine(&sb), .{ .x = x, .y = top + 4, .w = w, .h = 48 }, look.font.label, pal.danger, .regular),
        .idle => {
            draw.textMid(updater.statusLine(&sb), x, top + 14, w, look.font.body, pal.text, .medium);
            var tb: [40]u8 = undefined;
            var lb: [80]u8 = undefined;
            draw.textMid(std.fmt.bufPrint(&lb, "Last checked: {s}", .{updater.lastCheckText(&tb)}) catch "", x, top + 34, w, look.font.caption, pal.secondary, .regular);
        },
    }
}

fn drawBar(r: u.Rect, frac: ?f64, color: theme.Color, pal: theme.Palette) void {
    draw.fillCapsule(r, pal.text, 0.12);
    if (frac) |f| {
        if (f > 0) draw.fillCapsule(.{ .x = r.x, .y = r.y, .w = @max(r.h, r.w * f), .h = r.h }, color, 1);
    } else {
        draw.fillCapsule(.{ .x = r.x, .y = r.y, .w = r.w * 0.3, .h = r.h }, color, 0.7);
    }
}

fn modalMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = btnAt(modalRow(), point(self, ev));
    if (h != modal_hot) {
        modal_hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn modalScroll(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const nr = notesRect();
    const text: []const u8 = notes orelse "";
    if (text.len == 0) return;
    const th = draw.textHeight(text, nr.w - 24, look.font.label, .regular);
    const room = @max(0, th + 20 - nr.h);
    notes_scroll = std.math.clamp(notes_scroll - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, room);
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn modalDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    modal_at = pk.none;
    modalClick(btnAt(modalRow(), point(self, ev)) orelse return);
}

fn modalLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    var b: [240]u8 = undefined;
    var t: [280]u8 = undefined;
    return u.strn(std.fmt.bufPrint(&t, "Software Update. {s}", .{updater.statusLine(&b)}) catch "Software Update").value;
}

fn modalChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    var sb: [max_btns]pk.Stop = undefined;
    const all = pk.children(self, "update:", rowStops(modalRow(), &sb));
    // The release notes are text, read before the buttons.
    if (all != null) if (notes) |n| u.obj(all).msgSend(void, "insertObject:atIndex:", .{ u.obj(a11y.elements(u.obj(self), &.{.{ .role = a11y.roles.text, .label = n, .rect = notesRect() }})).msgSend(u.Id, "firstObject", .{}), @as(u64, 0) });
    return all;
}

fn modalPressed(rest: []const u8) void {
    modalClick(btnOf(rest) orelse return);
}

fn modalClick(hit: Btn) void {
    const w = modal_win orelse return;
    switch (hit) {
        .close, .ok, .details => overlay.closePopover(w.ns),
        .later => {
            updater.later();
            overlay.closePopover(w.ns);
        },
        .restart => {
            overlay.closePopover(w.ns);
            restartFlow(w);
        },
        .download => updater.download(true),
        .cancel => updater.cancelDownload(),
        .retry => if (updateItem()) |it| (if (it.state == .failed or it.state == .cancelled) updater.retryDownload() else updater.download(true)) else updater.download(true),
        .page => updater.openReleasePage(),
        .check => updater.checkNow(true),
    }
    modal_hot = null;
    if (modal_view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

fn modalKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) {
        if (modal_win) |w| overlay.closePopover(w.ns);
        return;
    }
    var sb: [max_btns]pk.Stop = undefined;
    switch (pk.key(ev, rowStops(modalRow(), &sb), &modal_at)) {
        .press => if (std.enums.fromInt(Btn, modal_at)) |b| modalClick(b),
        else => u.obj(self).msgSend(void, "setNeedsDisplay:", .{true}),
    }
}

fn modalClosed(ctx: ?*anyopaque) void {
    // Ends the +1 of `alloc`. The context is the view this panel was opened with: showPopover can close an older
    // panel (and call this for it) after the global already points at the new view. The panel still holds the view
    // while this runs (it is released after the callback), so this cannot free it inside its own handler. When
    // showPopover failed the view was never added and this frees it.
    if (ctx != null) objc.Object.fromId(ctx).msgSend(void, "release", .{});
    // Only the popover that still owns the globals clears them (an older one closed by showPopover must not null the new).
    if (modal_view) |v| if (v.value == objc.Object.fromId(ctx).value) {
        modal_view = null;
        modal_win = null;
        modal_hot = null;
    };
}

/// The update window: what is new, where the update stands, and the buttons that fit.
pub fn showModal(w: *Win) void {
    const cls = modal_class orelse blk: {
        modal_class = u.defineClass("NSView", "MTUpdateModal", null, .{
            .{ "isFlipped", yes },
            .{ "drawRect:", modalDraw },
            .{ "mouseDown:", modalDown },
            .{ "mouseMoved:", modalMoved },
            .{ "scrollWheel:", modalScroll },
            .{ "keyDown:", modalKey },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
            .{ "isAccessibilityElement", yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", modalLabel },
            .{ "accessibilityChildren", modalChildren },
        }, null);
        a11y.registerPress("update:", modalPressed);
        break :blk modal_class.?;
    };
    if (notes) |n| gpa.free(n);
    notes = null;
    if (updater.release) |*r| notes = update.plainNotes(gpa, r.notes) catch null;
    notes_scroll = 0;
    modal_win = w;
    modal_hot = null;
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = modal_w, .h = modal_h }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    modal_view = view;
    modal_at = pk.none;
    if (!pk.show(w.ns, view, modal_w, modal_h, modalClosed)) modalClosed(view.value);
}

/// Help, MeowTerm menu and palette: "Check for Updates".
pub fn checkFromMenu() void {
    updater.checkNow(true);
}

/// Shown from the pill when an update is ready.
pub fn openFor(w: *Win) void {
    showModal(w);
}
