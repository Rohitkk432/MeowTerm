//! The card of the usage pill in the title row: the plan's limits, how much of each is used and when it resets, drawn by the overlay
//! host so it sits above everything. It stays while the pointer is over the pill or the card, and a click on it opens the Usage
//! window. Readings come from agent/manager.zig; the numbers and colour steps are in agent/meter.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const theme = @import("theme.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const agentbar = @import("agentbar.zig");
const manager = @import("../agent/manager.zig");
const meter = @import("../agent/meter.zig");
const fsutil = @import("../agent/fsutil.zig");
const runtime = @import("../ghostty/runtime.zig");
const sysrate = @import("../app/sysrate.zig");

const Provider = manager.Provider;
const Slot = manager.Slot;

fn same(a: Slot, b: Slot) bool {
    return a.p == b.p and a.a == b.a;
}

/// The hover card's sizes: smaller, font too, with "compact-usage".
fn cz(v: f64) f64 {
    return look.z(v) * sysrate.cardScale(runtime.settings.compact_usage);
}

/// C4: the other Claude logins show in Claude's card, unless the setting `account-rings-all` is on.
fn compact() bool {
    return !runtime.settings.account_rings_all;
}

fn levelColor(l: meter.Level, p: theme.Palette) theme.Color {
    return switch (l) {
        .ok => p.accent,
        .warn => p.warning,
        .danger => p.danger,
    };
}

/// "Max · 62%", or "62%" when no plan is known, or a dash without a reading (the status bar). Plan names come from `manager.planOf` only.
pub fn inlineText(buf: []u8, p: Slot) []const u8 {
    const ms = manager.meterOfSlot(p);
    var plan = manager.planOfSlot(p);
    // A login other than the main one is named in its pill ("friend · Max · 62%").
    if (p.a > 0) {
        var nb: [64]u8 = undefined;
        const nm = manager.accountName(&nb, p.a);
        const short = if (std.mem.indexOfScalar(u8, nm, '(')) |at| nm[at + 1 .. nm.len - 1] else nm;
        plan = std.fmt.bufPrint(&inline_name, "{s}{s}{s}", .{ short, if (plan.len > 0) " \u{b7} " else "", plan }) catch plan;
    }
    const frac: ?f64 = if (ms.reading) |rd| rd.main() else null;
    return meter.inlineLine(buf, plan, frac);
}

var inline_name: [96]u8 = undefined;

// Hover card

var cur: ?Slot = null;
var cur_view: ?objc.Object = null;
/// The pill, in the coordinates of `cur_view`: what the card points at.
var anchor: u.Rect = undefined;
var card_w: f64 = 0;
var card_h: f64 = 0;

/// The card's text colours, taken from the palette each time it is laid out.
var grey = theme.Color.rgb(0x9a, 0xa0, 0xa8);
var white = theme.Color.rgb(0xf2, 0xf4, 0xf6);
const card_pad: f64 = 14;
const head_h: f64 = 38;
const block_h: f64 = 50;
const block_gap: f64 = 12;
const msg_h: f64 = 20;

/// The pointer is over the usage pill (`r` in `view`): opens or keeps its card.
pub fn hoverInline(view: objc.Object, ns: objc.Object, p: Slot, r: u.Rect) void {
    anchor = r;
    if (cur != null and same(cur.?, p) and overlay.cardShown(ns, &card_ops)) return overlay.cardKeep(ns);
    cur = p;
    cur_view = view;
    // Hovering reads usage when due (Kiro: at most every 15 minutes, because its read can spend credits).
    manager.requestUsageFor(p);
    if (p.p == .claude and p.a == 0 and compact()) {
        var a: u8 = 1;
        while (a <= manager.loginCount()) : (a += 1) manager.requestUsageFor(.{ .p = .claude, .a = a });
    }
    show(ns, view);
}

pub fn leave(ns: objc.Object) void {
    overlay.cardLeave(ns);
}

fn show(ns: objc.Object, view: objc.Object) void {
    const p = cur orelse return;
    const hb = overlay.hostFor(ns) orelse return;
    const a = overlay.rectToHost(hb, view, anchor);
    card_w = cz(264);
    card_h = layoutCard(p, null);
    overlay.showCard(ns, a, card_w, card_h, &card_ops);
}

/// A reading arrived: redraw the card, or reshape it when the number of windows changed.
pub fn refreshCard(ns: objc.Object) void {
    const p = cur orelse return;
    if (!overlay.cardShown(ns, &card_ops)) return;
    if (layoutCard(p, null) != card_h) {
        if (cur_view) |v| show(ns, v);
        return;
    }
    overlay.refreshCard(ns);
}

const card_ops = overlay.CardOps{ .draw = cardDraw, .click = cardClick };

/// A click on the card opens the Usage window (limits and the breakdown). Settings is never opened from here, and only the
/// ring's own click asks for a reading.
fn cardClick(_: u.Point) void {
    const p = cur orelse return;
    const w = window.current() orelse return;
    overlay.cardLeave(w.ns);
    @import("usageui.zig").show(w, p);
}

fn cardDraw(body: u.Rect) void {
    const p = cur orelse return;
    _ = layoutCard(p, body);
}

/// "Resets in 3h 34m" under a day, "Resets in 4 Days 13h (Dec 11)" from a day on; empty when the window gave no time.
pub fn resetLine(buf: []u8, resets_at: i64, now: i64) []const u8 {
    var db: [16]u8 = undefined;
    return meter.resetIn(buf, resets_at, now, dateText(&db, resets_at));
}

extern "c" fn localtime_r(t: *const i64, out: *anyopaque) ?*anyopaque;
extern "c" fn strftime(buf: [*]u8, max: usize, fmt: [*:0]const u8, tm: *const anyopaque) usize;

/// "Dec 11" in the local time zone.
fn dateText(buf: []u8, t_in: i64) []const u8 {
    var t = t_in;
    var tm: [64]u8 align(8) = undefined;
    if (localtime_r(&t, &tm) == null) return "";
    var mon: [8]u8 = undefined;
    const n = strftime(&mon, mon.len, "%b", &tm);
    // struct tm: tm_sec, tm_min, tm_hour, tm_mday as ints.
    const mday = std.mem.readInt(i32, tm[12..16], @import("builtin").cpu.arch.endian());
    return std.fmt.bufPrint(buf, "{s} {d}", .{ mon[0..n], mday }) catch "";
}

/// Measures the card (body null) or draws it into `body` and returns its height either way.
fn layoutCard(p: Slot, body: ?u.Rect) f64 {
    const pal = window.palette;
    grey = pal.secondary;
    white = pal.text;
    const ms = manager.meterOfSlot(p);
    const now = fsutil.now();
    const pad = cz(card_pad);
    const x = if (body) |bd| bd.x + pad else 0;
    const w = if (body) |bd| bd.w - 2 * pad else 0;
    const y0 = if (body) |bd| bd.y + pad else pad;
    var y = y0;
    // Header: logo, "<Agent> Usage", account line.
    if (body != null) {
        draw.providerMark(p.p, x + cz(11), y + cz(head_h) / 2, cz(22), white, agentbar.providerColor(p.p));
        var tb: [64]u8 = undefined;
        var nb: [48]u8 = undefined;
        const title = std.fmt.bufPrint(&tb, "{s} Usage", .{manager.slotName(&nb, p)}) catch "";
        const sub = subtitle(p);
        if (sub.len > 0) {
            draw.textMid(title, x + cz(30), y + cz(11), w - cz(30), cz(15), white, .semibold);
            draw.textMid(sub, x + cz(30), y + cz(28), w - cz(30), cz(11), grey, .regular);
        } else draw.textMid(title, x + cz(30), y + cz(head_h) / 2, w - cz(30), cz(15), white, .semibold);
    }
    y += cz(head_h) + cz(10);
    if (ms.reading) |rd| {
        if (rd.signed_out) {
            y = message(body, x, y, w, signedOutText(p));
        } else if (rd.n == 0) {
            y = message(body, x, y, w, "No plan limits to show");
        } else for (rd.list(), 0..) |win, i| {
            if (i > 0) y += cz(block_gap);
            if (body != null) {
                var rb: [64]u8 = undefined;
                const rt = resetLine(&rb, win.resets_at, now);
                const rw = draw.textWidth(rt, cz(11), .regular);
                draw.textMid(win.text(), x, y + cz(8), w - rw - cz(8), cz(12), white, .semibold);
                draw.textMid(rt, x + w - rw, y + cz(8), rw + 2, cz(11), grey, .regular);
                bar(.{ .x = x, .y = y + cz(20), .w = w, .h = cz(5) }, win.used, pal);
                var ub: [48]u8 = undefined;
                const used = std.math.clamp(win.used, 0, 100);
                const line = std.fmt.bufPrint(&ub, "{d:.0}% Used \u{b7} {d:.0}% left", .{ used, 100 - used }) catch "";
                draw.textMid(line, x, y + cz(38), w, cz(11), white, .medium);
            }
            y += cz(block_h) - cz(4);
        }
        if (now - ms.at > meter.stale_secs) {
            y += cz(10);
            if (body != null) {
                var sb: [40]u8 = undefined;
                draw.textMid(std.fmt.bufPrint(&sb, "Last read {d} min ago", .{@divFloor(now - ms.at, 60)}) catch "", x, y + cz(6), w, cz(11), grey, .regular);
            }
            y += cz(14);
        }
    } else if (ms.busy) {
        y = message(body, x, y, w, "Reading usage\u{2026}");
    } else if (ms.failed) {
        y = message(body, x, y, w, "Usage unavailable");
    } else if (p.a > 0 and manager.authOfSlot(p).status == .signed_out) {
        y = message(body, x, y, w, signInText(p));
    } else if (p.p == .kiro) {
        y = message(body, x, y, w, "Not read yet");
    } else {
        y = message(body, x, y, w, "Reading usage\u{2026}");
    }
    if (p.p == .kiro) {
        y += cz(8);
        if (body != null) {
            draw.textMid("Read on hover, at most every 15 min.", x, y + cz(6), w, cz(10), grey, .regular);
            draw.textMid("Each read can use Kiro credits.", x, y + cz(20), w, cz(10), grey, .regular);
        }
        y += cz(28);
    }
    y = otherAccounts(p, body, x, y, w, pal);
    // A hint that the card opens the Usage window.
    y += cz(8);
    if (body != null) draw.textMid("Click for limits", x, y + cz(6), w, cz(10), grey, .regular);
    y += cz(16);
    return y - y0 + 2 * pad;
}

const acct_row_h: f64 = 34;

/// The other Claude logins under your own Claude's blocks (only while the notch is compact): name, the most used window's
/// percent and a thin bar. Nothing is drawn when there are none.
fn otherAccounts(p: Slot, body: ?u.Rect, x: f64, y_in: f64, w: f64, pal: theme.Palette) f64 {
    if (p.p != .claude or p.a != 0 or !compact()) return y_in;
    var y = y_in;
    var a: u8 = 1;
    var any = false;
    while (a <= manager.loginCount()) : (a += 1) {
        const s = Slot{ .p = .claude, .a = a };
        if (!manager.slotShown(s)) continue;
        if (!any) {
            y += cz(10);
            if (body != null) draw.fillRect(.{ .x = x, .y = y, .w = w, .h = look.stroke.hairline }, pal.text, look.alpha.border);
            y += cz(8);
            any = true;
        }
        if (body != null) {
            const info = manager.loginInfo(a);
            const nm = if (info) |l| l.nameText() else "login";
            const ms = manager.meterOfSlot(s);
            var tb: [48]u8 = undefined;
            const right: []const u8 = if (ms.reading) |rd| (if (rd.signed_out) "signed out" else if (rd.main()) |f| (std.fmt.bufPrint(&tb, "{d:.0}% used", .{f * 100}) catch "") else "no limits") else if (manager.authOfSlot(s).status == .signed_out) "signed out" else "reading\u{2026}";
            const rw = draw.textWidth(right, cz(11), .regular);
            draw.textMid(nm, x, y + cz(8), w - rw - cz(8), cz(12), white, .semibold);
            draw.textMid(right, x + w - rw, y + cz(8), rw + 2, cz(11), grey, .regular);
            if (ms.reading) |rd| if (rd.main()) |f| bar(.{ .x = x, .y = y + cz(20), .w = w, .h = cz(4) }, f * 100, pal);
        }
        y += cz(acct_row_h);
    }
    return y;
}

fn message(body: ?u.Rect, x: f64, y: f64, w: f64, text: []const u8) f64 {
    if (body != null) {
        // "Reading usage..." gets a small loader. It advances whenever the card redraws; no timer runs for it.
        const loading = std.mem.startsWith(u8, text, "Reading");
        if (loading) draw.spinner(x + cz(7), y + cz(msg_h) / 2, cz(12), grey, if (overlay.reduceMotion()) 0 else @import("rowanim.zig").spinnerStep(u.nowMs()));
        const off: f64 = if (loading) cz(20) else 0;
        draw.textMid(text, x + off, y + cz(msg_h) / 2, w - off, cz(12), grey, .regular);
    }
    return y + cz(msg_h);
}

pub fn bar(r: u.Rect, used: f64, pal: theme.Palette) void {
    draw.fillCapsule(r, pal.text, 0.14);
    const f = std.math.clamp(used / 100.0, 0.0, 1.0);
    if (f <= 0.0) return;
    const fw = @max(r.h, r.w * f);
    draw.fillCapsule(.{ .x = r.x, .y = r.y, .w = fw, .h = r.h }, levelColor(meter.level(f), pal), 1);
}

/// The account line under the title: the signed-in account when the CLI printed one.
fn subtitle(p: Slot) []const u8 {
    const a = manager.authOfSlot(p);
    // An extra login's address is masked as in Settings ("ro••••@gmail.com").
    const acct = if (a.status != .signed_in) "" else if (p.a > 0) @import("../agent/multi.zig").maskEmail(&mask_buf, a.accountText()) else a.accountText();
    const plan = manager.planOfSlot(p);
    if (plan.len == 0) return acct;
    if (acct.len == 0) return plan;
    return std.fmt.bufPrint(&sub_buf, "{s} \u{b7} {s}", .{ plan, acct }) catch plan;
}

var sub_buf: [140]u8 = undefined;
var mask_buf: [96]u8 = undefined;

/// What a login of another Claude account says when it is signed out. It names the command Rohit runs, never runs it.
pub fn signInText(p: Slot) []const u8 {
    const cmd = manager.loginCmd(p.a);
    if (cmd.len == 0) return "Signed out. Sign in with claude on that login's folder.";
    return std.fmt.bufPrint(&sign_buf, "Sign in with {s}", .{cmd}) catch "Signed out";
}

var sign_buf: [80]u8 = undefined;

fn signedOutText(p: Slot) []const u8 {
    if (p.a > 0) return signInText(p);
    return switch (p.p) {
        .claude => "Claude is signed out. Use /login in the CLI.",
        .codex => "Codex is signed out. Run codex login in a terminal.",
        .kiro => "Kiro is signed out. Run kiro-cli login in a terminal.",
    };
}
