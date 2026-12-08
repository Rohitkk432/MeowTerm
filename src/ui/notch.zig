//! The usage notch: a dark pill at the right end of the agent bar with one ring per agent that is switched on
//! (Claude, Codex, Kiro, in that order), the percent under each ring. A ring fills to the share of the most used limit
//! window and turns amber from 70 percent and red from 90. The agent's logo sits in the middle, a small dot at its
//! corner says what the agent is doing (working, waiting for you, idle), and a ring with no reading is drawn as a ring
//! of dots with a dash under it. Hovering a ring opens a card (below): a dark bubble with a pointer, drawn by the overlay
//! host so it sits above everything. It stays while the pointer is over the ring or the card. A click on a ring, or on
//! asks for a fresh reading; it never opens Settings. Readings come from agent/manager.zig `meterOf`; the
//! numbers and colour steps are in agent/meter.zig.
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
const state = @import("../agent/state.zig");
const fsutil = @import("../agent/fsutil.zig");

const Provider = manager.Provider;

const ring_d: f64 = 24;
const pill_pad_x: f64 = 10;
const pill_pad_top: f64 = 5;
const label_gap: f64 = 2;
const label_h: f64 = 12;
const col_w: f64 = 32;
const col_gap: f64 = 6;
const pill_h: f64 = pill_pad_top + ring_d + label_gap + label_h + 4;
const pill_r: f64 = 15;
/// Space between the notch and the window's right edge.
const edge: f64 = look.space.lg;
const order = [_]Provider{ .claude, .codex, .kiro };

fn z(v: f64) f64 {
    return look.z(v);
}

pub fn count() usize {
    var n: usize = 0;
    for (order) |p| {
        if (manager.meterShown(p)) n += 1;
    }
    return n;
}

fn nth(i: usize) ?Provider {
    var k: usize = 0;
    for (order) |p| {
        if (!manager.meterShown(p)) continue;
        if (k == i) return p;
        k += 1;
    }
    return null;
}

/// The room the notch takes at the right end of the bar, with the gap before it. 0 when no ring is shown.
pub fn reserved() f64 {
    const n = count();
    if (n == 0) return 0;
    return width(n) + z(edge) + z(look.space.md);
}

/// The bar must be tall enough for the pill and its percent text. 0 when no ring is shown.
pub fn minBarHeight() f64 {
    return if (count() == 0) 0 else z(pill_h + 8);
}

fn width(n: usize) f64 {
    const nf: f64 = @floatFromInt(n);
    return z(pill_pad_x) * 2 + nf * z(col_w) + (nf - 1) * z(col_gap);
}

fn pillRect(b: u.Rect) ?u.Rect {
    const n = count();
    if (n == 0) return null;
    const w = width(n);
    const h = z(pill_h);
    return .{ .x = b.w - z(edge) - w, .y = @floor((b.h - h) / 2), .w = w, .h = h };
}

fn ringCx(r: u.Rect, i: usize) f64 {
    return r.x + z(pill_pad_x) + z(col_w) / 2 + @as(f64, @floatFromInt(i)) * (z(col_w) + z(col_gap));
}

fn ringCy(r: u.Rect) f64 {
    return r.y + z(pill_pad_top) + z(ring_d) / 2;
}

/// The agent whose ring is under (x, y) of the bar, or null.
pub fn ringAt(b: u.Rect, x: f64, y: f64) ?Provider {
    const r = pillRect(b) orelse return null;
    if (y < r.y or y > r.y + r.h or x < r.x or x > r.x + r.w) return null;
    var i: usize = 0;
    while (nth(i)) |p| : (i += 1) {
        const cx = ringCx(r, i);
        if (x >= cx - z(col_w) / 2 - z(col_gap) / 2 and x <= cx + z(col_w) / 2 + z(col_gap) / 2) return p;
    }
    return null;
}

/// The ring of `p` in bar coordinates: where the card's pointer aims.
fn ringRect(b: u.Rect, p: Provider) ?u.Rect {
    const r = pillRect(b) orelse return null;
    var i: usize = 0;
    while (nth(i)) |q| : (i += 1) {
        if (q != p) continue;
        const d = z(ring_d);
        return .{ .x = ringCx(r, i) - d / 2, .y = r.y, .w = d, .h = d + z(pill_pad_top) };
    }
    return null;
}

fn levelColor(l: meter.Level, p: theme.Palette) theme.Color {
    return switch (l) {
        .ok => p.accent,
        .warn => p.warning,
        .danger => p.danger,
    };
}

/// The most urgent state among the agents of kind `p`: waiting for you, else working, else idle; null with none running.
fn stateOf(p: Provider) ?state.RowState {
    return manager.providerRowState(p);
}

pub fn paint(b: u.Rect, pal: theme.Palette, hover: ?Provider) void {
    const r = pillRect(b) orelse return;
    const now = fsutil.now();
    // A dark pill on any theme: the notch is a small fixed object, like a hardware cut-out.
    const pill = if (pal.is_light) theme.Color.rgb(0x17, 0x1b, 0x1f) else theme.Color.rgb(0x08, 0x0b, 0x0d);
    draw.fillRound(r, z(pill_r), pill, 1);
    draw.strokeRound(r, z(pill_r), theme.Color.rgb(0xff, 0xff, 0xff), 0.10, look.stroke.hairline);
    const cy = ringCy(r);
    const track = theme.Color.rgb(0xff, 0xff, 0xff);
    const ink = theme.Color.rgb(0xe8, 0xea, 0xee);
    var i: usize = 0;
    while (nth(i)) |p| : (i += 1) {
        const cx = ringCx(r, i);
        const d = z(ring_d);
        const ms = manager.meterOf(p);
        const lit = hover != null and hover.? == p;
        if (lit) draw.fillRound(.{ .x = cx - z(col_w) / 2, .y = r.y + z(2), .w = z(col_w), .h = r.h - z(4) }, z(10), theme.Color.rgb(0xff, 0xff, 0xff), 0.08);
        const frac: ?f64 = if (ms.reading) |rd| rd.main() else null;
        if (frac) |f| {
            const stale = now - ms.at > meter.stale_secs;
            draw.ringProgress(cx, cy, d, f, levelColor(meter.level(f), pal), track, z(2.6));
            if (stale) draw.strokeDot(cx, cy, d + z(3), pill, 0.35, z(1));
        } else {
            // No reading: a ring of dots.
            const dots: usize = 12;
            const rad = (d - z(2.6)) / 2;
            var k: usize = 0;
            while (k < dots) : (k += 1) {
                const a = std.math.pi * 2.0 * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(dots));
                draw.fillDotAlpha(cx + @sin(a) * rad, cy - @cos(a) * rad, z(1.8), track, 0.45);
            }
        }
        draw.providerMark(p, cx, cy, z(12), ink, agentbar.providerColor(p));
        if (stateOf(p)) |s| {
            const col: ?theme.Color = switch (s) {
                .needs_you => pal.warning,
                .working => pal.accent,
                .idle => pal.success,
                .unknown => null,
            };
            if (col) |c| {
                const dx = cx + d * 0.38;
                const dy = cy + d * 0.38;
                draw.fillDot(dx, dy, z(7), pill);
                draw.fillDot(dx, dy, z(4.5), c);
            }
        }
        // The percent under the ring; a dash when there is no reading.
        var pb: [8]u8 = undefined;
        const txt: []const u8 = if (frac) |f| std.fmt.bufPrint(&pb, "{d:.0}%", .{f * 100}) catch "" else "\u{2013}";
        const fs = z(10);
        const tw = draw.textWidth(txt, fs, .semibold);
        draw.textMid(txt, cx - tw / 2, r.y + z(pill_pad_top) + d + z(label_gap) + z(label_h) / 2, tw + 4, fs, if (frac != null) ink else theme.Color.rgb(0x8a, 0x90, 0x98), .semibold);
    }
}

// Hover card

var cur: ?Provider = null;
var cur_view: ?objc.Object = null;
var card_w: f64 = 0;
var card_h: f64 = 0;

const grey = theme.Color.rgb(0x9a, 0xa0, 0xa8);
const white = theme.Color.rgb(0xf2, 0xf4, 0xf6);
const card_pad: f64 = 14;
const head_h: f64 = 38;
const block_h: f64 = 50;
const block_gap: f64 = 12;
const msg_h: f64 = 20;

/// The pointer is over `p`'s ring (null: over no ring). Opens, keeps or schedules the end of the card.
pub fn hoverRing(view: objc.Object, ns: objc.Object, p: ?Provider) void {
    const prov = p orelse {
        overlay.cardLeave(ns);
        return;
    };
    if (cur != null and cur.? == prov and overlay.cardShown(ns, &card_ops)) return overlay.cardKeep(ns);
    cur = prov;
    cur_view = view;
    // Hovering reads usage when due (Kiro: at most every 15 minutes, because its read can spend credits).
    manager.requestUsage(prov);
    show(ns, view);
}

pub fn leave(ns: objc.Object) void {
    overlay.cardLeave(ns);
}

fn show(ns: objc.Object, view: objc.Object) void {
    const p = cur orelse return;
    const b = view.getProperty(u.Rect, "bounds");
    const rr = ringRect(b, p) orelse return;
    const hb = overlay.hostFor(ns) orelse return;
    const a = overlay.rectToHost(hb, view, rr);
    card_w = z(264);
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

/// A click on the card does nothing: only the ring's own click asks for a reading, and Settings is never opened from here.
fn cardClick(_: u.Point) void {}

fn cardDraw(body: u.Rect) void {
    const p = cur orelse return;
    _ = layoutCard(p, body);
}

/// "Resets in 3h 34m" under a day, "Resets in 4 Days 13h (Dec 11)" from a day on; empty when the window gave no time.
fn resetLine(buf: []u8, resets_at: i64, now: i64) []const u8 {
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
fn layoutCard(p: Provider, body: ?u.Rect) f64 {
    const pal = window.palette;
    const ms = manager.meterOf(p);
    const now = fsutil.now();
    const pad = z(card_pad);
    const x = if (body) |bd| bd.x + pad else 0;
    const w = if (body) |bd| bd.w - 2 * pad else 0;
    const y0 = if (body) |bd| bd.y + pad else pad;
    var y = y0;
    // Header: logo, "<Agent> Usage", account line.
    if (body != null) {
        draw.providerMark(p, x + z(11), y + z(head_h) / 2, z(22), white, agentbar.providerColor(p));
        var tb: [48]u8 = undefined;
        const title = std.fmt.bufPrint(&tb, "{s} Usage", .{state.nameOf(p)}) catch "";
        const sub = subtitle(p);
        if (sub.len > 0) {
            draw.textMid(title, x + z(30), y + z(11), w - z(30), z(15), white, .semibold);
            draw.textMid(sub, x + z(30), y + z(28), w - z(30), z(11), grey, .regular);
        } else draw.textMid(title, x + z(30), y + z(head_h) / 2, w - z(30), z(15), white, .semibold);
    }
    y += z(head_h) + z(10);
    if (ms.reading) |rd| {
        if (rd.signed_out) {
            y = message(body, x, y, w, signedOutText(p));
        } else if (rd.n == 0) {
            y = message(body, x, y, w, "No plan limits to show");
        } else for (rd.list(), 0..) |win, i| {
            if (i > 0) y += z(block_gap);
            if (body != null) {
                var rb: [64]u8 = undefined;
                const rt = resetLine(&rb, win.resets_at, now);
                const rw = draw.textWidth(rt, z(11), .regular);
                draw.textMid(win.text(), x, y + z(8), w - rw - z(8), z(12), white, .semibold);
                draw.textMid(rt, x + w - rw, y + z(8), rw + 2, z(11), grey, .regular);
                bar(.{ .x = x, .y = y + z(20), .w = w, .h = z(5) }, win.used, pal);
                var ub: [48]u8 = undefined;
                const used = std.math.clamp(win.used, 0, 100);
                const line = std.fmt.bufPrint(&ub, "{d:.0}% Used \u{b7} {d:.0}% left", .{ used, 100 - used }) catch "";
                draw.textMid(line, x, y + z(38), w, z(11), white, .medium);
            }
            y += z(block_h) - z(4);
        }
        if (now - ms.at > meter.stale_secs) {
            y += z(10);
            if (body != null) {
                var sb: [40]u8 = undefined;
                draw.textMid(std.fmt.bufPrint(&sb, "Last read {d} min ago", .{@divFloor(now - ms.at, 60)}) catch "", x, y + z(6), w, z(11), grey, .regular);
            }
            y += z(14);
        }
    } else if (ms.busy) {
        y = message(body, x, y, w, "Reading usage\u{2026}");
    } else if (ms.failed) {
        y = message(body, x, y, w, "Usage unavailable");
    } else if (p == .kiro) {
        y = message(body, x, y, w, "Not read yet");
    } else {
        y = message(body, x, y, w, "Reading usage\u{2026}");
    }
    if (p == .kiro) {
        y += z(8);
        if (body != null) {
            draw.textMid("Read on hover, at most every 15 min.", x, y + z(6), w, z(10), grey, .regular);
            draw.textMid("Each read can use Kiro credits.", x, y + z(20), w, z(10), grey, .regular);
        }
        y += z(28);
    }
    return y - y0 + 2 * pad;
}

fn message(body: ?u.Rect, x: f64, y: f64, w: f64, text: []const u8) f64 {
    if (body != null) {
        // "Reading usage..." gets a small loader. It advances whenever the card redraws; no timer runs for it.
        const loading = std.mem.startsWith(u8, text, "Reading");
        if (loading) draw.spinner(x + z(7), y + z(msg_h) / 2, z(12), grey, if (overlay.reduceMotion()) 0 else @import("rowanim.zig").spinnerStep(u.nowMs()));
        const off: f64 = if (loading) z(20) else 0;
        draw.textMid(text, x + off, y + z(msg_h) / 2, w - off, z(12), grey, .regular);
    }
    return y + z(msg_h);
}

fn bar(r: u.Rect, used: f64, pal: theme.Palette) void {
    draw.fillCapsule(r, theme.Color.rgb(0xff, 0xff, 0xff), 0.14);
    const f = std.math.clamp(used / 100.0, 0.0, 1.0);
    if (f <= 0.0) return;
    const fw = @max(r.h, r.w * f);
    draw.fillCapsule(.{ .x = r.x, .y = r.y, .w = fw, .h = r.h }, levelColor(meter.level(f), pal), 1);
}

/// The account line under the title: the signed-in account when the CLI printed one.
fn subtitle(p: Provider) []const u8 {
    const a = manager.authOf(p);
    const acct = if (a.status == .signed_in) a.accountText() else "";
    const plan = manager.planOf(p);
    if (plan.len == 0) return acct;
    if (acct.len == 0) return plan;
    return std.fmt.bufPrint(&sub_buf, "{s} \u{b7} {s}", .{ plan, acct }) catch plan;
}

var sub_buf: [140]u8 = undefined;

fn signedOutText(p: Provider) []const u8 {
    return switch (p) {
        .claude => "Claude is signed out. Use /login in the CLI.",
        .codex => "Codex is signed out. Run codex login in a terminal.",
        .kiro => "Kiro is signed out. Run kiro-cli login in a terminal.",
    };
}
