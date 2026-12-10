//! The Usage window: one dark popover with a tab per usage slot (Claude, each extra Claude login, Codex, Kiro). A tab shows
//! the account's limit windows (percent used and left, reset time, taken from the agent's own answer), then a breakdown
//! of what this Mac's sessions used in the current 5-hour window and week, read from the agents' transcript files
//! (agent/tally.zig, on a worker), then what that says about other systems.
//!
//! Honesty rules, from the brief: the account's numbers are percent, this Mac's are tokens (credits for Kiro), and no
//! per-session percent is shown, because no provider publishes tokens per percent. The share of other systems is shown
//! only where it is derivable (agent/tally.zig `other`); otherwise the line says why not. A missing reading says "Not read
//! yet" or "Last read N min ago". Opened from the notch card, the command palette or the File menu. A click on a ring never
//! opens it or Settings; the refresh icon here asks for a fresh reading (Kiro keeps its 15 minute gap).
//!
//! No timer: the window redraws when a reading or a tally pass ends (`refresh`). The view is created +1 and released in
//! `closed`, like the account window.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const overlay = @import("overlay.zig");
const wnd = @import("window.zig");
const lay = @import("overlay_layout.zig");
const theme = @import("theme.zig");
const notch = @import("notch.zig");
const agentbar = @import("agentbar.zig");
const manager = @import("../agent/manager.zig");
const meter = @import("../agent/meter.zig");
const tally = @import("../agent/tally.zig");
const fsutil = @import("../agent/fsutil.zig");
const runtime = @import("../ghostty/runtime.zig");
const sysrate = @import("../app/sysrate.zig");

const Win = wnd.Win;
const Slot = manager.Slot;

const W: f64 = 500;
const H: f64 = 640;
const pad: f64 = 20;

var view_class: ?objc.Class = null;
var view: ?objc.Object = null;
var win: ?*Win = null;
var sel: usize = 0;
/// What the pointer is over: a tab (0 to 5), the refresh icon (10) or the close icon (11); -1 nothing.
var hot: i32 = -1;

const id_refresh: i32 = 10;
const id_close: i32 = 11;

const ink = theme.Color.rgb(0xf2, 0xf4, 0xf6);
const grey = theme.Color.rgb(0x9a, 0xa0, 0xa8);
const bg = theme.Color.rgb(0x14, 0x17, 0x1a);

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// Opens the window on the tab of `s`, asks for the readings that are due and starts a pass over the transcript files.
pub fn show(w: *Win, s: Slot) void {
    const cls = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTUsagePanel", null, .{
            .{ "isFlipped", yes },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "keyDown:", keyDown },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        break :blk view_class.?;
    };
    win = w;
    hot = -1;
    sel = 0;
    var i: usize = 0;
    while (manager.slotAt(i)) |x| : (i += 1) if (x.p == s.p and x.a == s.a) {
        sel = i;
    };
    const v = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = W, .h = H }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    view = v;
    asking(sel);
    const hb = overlay.hostFor(w.ns) orelse return closed(v.value);
    // "compact-usage": the window is 12 percent smaller and so is its font. The frame shrinks, the bounds stay W by H, so
    // drawing and hit tests keep their coordinates. `showPopover` sets the frame, so the bounds are set after it.
    const sc = sysrate.cardScale(runtime.settings.compact_usage);
    const r = lay.centered(W * sc, H * sc, overlay.hostBounds(hb));
    if (!overlay.showPopover(w.ns, v, r, true, v.value, closed)) return closed(v.value);
    v.msgSend(void, "setBoundsSize:", .{u.Size{ .w = W, .h = H }});
}

/// Asks for what tab `i` needs: its reading (rate-limited by the manager), the sign-in state of an extra login, the tally.
fn asking(i: usize) void {
    const s = manager.slotAt(i) orelse return;
    if (s.a > 0) manager.authRefreshFor(s, false);
    manager.requestUsageFor(s);
    manager.requestTally(false);
}

fn closed(ctx: ?*anyopaque) void {
    // Ends the +1 of `alloc` (see accountui.closed): only the popover that still owns the globals clears them.
    if (ctx != null) objc.Object.fromId(ctx).msgSend(void, "release", .{});
    if (view) |v| if (v.value == objc.Object.fromId(ctx).value) {
        view = null;
        win = null;
    };
}

/// A reading, a sign-in answer, a tally pass or the list of logins changed: the open window shows it.
pub fn refresh() void {
    if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

fn within(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

// Layout

const tab_y: f64 = 52;
const tab_h: f64 = 26;

fn tabName(buf: []u8, i: usize) []const u8 {
    const s = manager.slotAt(i) orelse return "";
    return manager.slotName(buf, s);
}

fn tabRect(i: usize) u.Rect {
    var x: f64 = pad;
    var k: usize = 0;
    while (k < i) : (k += 1) {
        var nb: [64]u8 = undefined;
        x += draw.textWidth(tabName(&nb, k), 12, .medium) + 24 + 6;
    }
    var nb: [64]u8 = undefined;
    return .{ .x = x, .y = tab_y, .w = draw.textWidth(tabName(&nb, i), 12, .medium) + 24, .h = tab_h };
}

fn iconRect(id: i32) u.Rect {
    return if (id == id_refresh) .{ .x = W - pad - 56, .y = 14, .w = 28, .h = 28 } else .{ .x = W - pad - 24, .y = 14, .w = 28, .h = 28 };
}

fn hitAt(p: u.Point) i32 {
    if (within(iconRect(id_refresh), p)) return id_refresh;
    if (within(iconRect(id_close), p)) return id_close;
    var i: usize = 0;
    while (manager.slotAt(i) != null) : (i += 1) if (within(tabRect(i), p)) return @intCast(i);
    return -1;
}

// Drawing

fn drawRect(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    draw.fillRect(.{ .x = 0, .y = 0, .w = W, .h = H }, bg, 1);
    draw.textMid("Usage", pad, 28, 200, 16, ink, .bold);
    iconBtn(id_refresh, "arrow.clockwise");
    iconBtn(id_close, "xmark");
    var i: usize = 0;
    while (manager.slotAt(i) != null) : (i += 1) {
        const r = tabRect(i);
        var nb: [64]u8 = undefined;
        const on = i == sel;
        if (on) draw.fillRound(r, 8, theme.Color.rgb(0xff, 0xff, 0xff), 0.14) else if (hot == @as(i32, @intCast(i))) draw.fillRound(r, 8, theme.Color.rgb(0xff, 0xff, 0xff), 0.07);
        draw.textMid(tabName(&nb, i), r.x + 12, r.y + r.h / 2, r.w - 12, 12, if (on) ink else grey, .medium);
    }
    const s = manager.slotAt(sel) orelse {
        draw.textMid("No usage is switched on. Turn on Usage rings in Settings > Agents.", pad, 120, W - 2 * pad, 12, grey, .regular);
        return;
    };
    var y: f64 = tab_y + tab_h + 18;
    y = drawHeader(s, y);
    y = drawWindows(s, y, pal);
    y = drawBreakdown(s, y);
}

fn iconBtn(id: i32, sym: [:0]const u8) void {
    const r = iconRect(id);
    if (hot == id) draw.fillRound(r, 8, theme.Color.rgb(0xff, 0xff, 0xff), 0.10);
    draw.symbolAt(sym, r.x + r.w / 2, r.y + r.h / 2, 13, look.weight.regular, if (hot == id) ink else grey, 1);
}

fn drawHeader(s: Slot, y0: f64) f64 {
    var nb: [64]u8 = undefined;
    draw.providerMark(s.p, pad + 11, y0 + 14, 22, ink, agentbar.providerColor(s.p));
    const a = manager.authOfSlot(s);
    var mb: [96]u8 = undefined;
    // An extra login's address is masked as in Settings.
    const acct = if (a.status != .signed_in) "" else if (s.a > 0) @import("../agent/multi.zig").maskEmail(&mb, a.accountText()) else a.accountText();
    const plan = manager.planOfSlot(s);
    var sb: [160]u8 = undefined;
    const sub = if (plan.len > 0 and acct.len > 0) (std.fmt.bufPrint(&sb, "{s} \u{b7} {s}", .{ plan, acct }) catch plan) else if (plan.len > 0) plan else acct;
    if (sub.len > 0) {
        draw.textMid(manager.slotName(&nb, s), pad + 32, y0 + 6, W - 2 * pad - 32, 14, ink, .semibold);
        draw.textMid(sub, pad + 32, y0 + 22, W - 2 * pad - 32, 11, grey, .regular);
    } else draw.textMid(manager.slotName(&nb, s), pad + 32, y0 + 14, W - 2 * pad - 32, 14, ink, .semibold);
    return y0 + 40;
}

fn message(text: []const u8, y: f64) f64 {
    const loading = std.mem.startsWith(u8, text, "Reading");
    if (loading) draw.spinner(pad + 7, y + 10, 12, grey, if (overlay.reduceMotion()) 0 else @import("rowanim.zig").spinnerStep(u.nowMs()));
    draw.textMid(text, pad + (if (loading) @as(f64, 20) else 0), y + 10, W - 2 * pad, 12, grey, .regular);
    return y + 24;
}

fn drawWindows(s: Slot, y_in: f64, pal: theme.Palette) f64 {
    var y = y_in;
    const ms = manager.meterOfSlot(s);
    const now = fsutil.now();
    const w = W - 2 * pad;
    if (ms.reading) |rd| {
        if (rd.signed_out) return message(if (s.a > 0) notch.signInText(s) else "Signed out. Sign in from the account chip in the title row.", y);
        if (rd.n == 0) return message("No plan limits to show", y);
        const shown = @min(rd.n, 4);
        for (rd.list()[0..shown], 0..) |win_, i| {
            if (i > 0) y += 6;
            var rb: [64]u8 = undefined;
            const rt = notch.resetLine(&rb, win_.resets_at, now);
            const rw = draw.textWidth(rt, 11, .regular);
            draw.textMid(win_.text(), pad, y + 8, w - rw - 8, 12, ink, .semibold);
            draw.textMid(rt, pad + w - rw, y + 8, rw + 2, 11, grey, .regular);
            notch.bar(.{ .x = pad, .y = y + 20, .w = w, .h = 5 }, win_.used, pal);
            var ub: [48]u8 = undefined;
            const used = std.math.clamp(win_.used, 0, 100);
            draw.textMid(std.fmt.bufPrint(&ub, "{d:.0}% used \u{b7} {d:.0}% left", .{ used, 100 - used }) catch "", pad, y + 38, w, 11, ink, .medium);
            y += 46;
        }
        if (rd.n > shown) {
            var mb: [32]u8 = undefined;
            draw.textMid(std.fmt.bufPrint(&mb, "+{d} more limits in the agent", .{rd.n - shown}) catch "", pad, y + 6, w, 10, grey, .regular);
            y += 16;
        }
        if (now - ms.at > meter.stale_secs) {
            var sb: [40]u8 = undefined;
            draw.textMid(std.fmt.bufPrint(&sb, "Last read {d} min ago", .{@divFloor(now - ms.at, 60)}) catch "", pad, y + 6, w, 11, grey, .regular);
            y += 16;
        }
        return y + 6;
    }
    if (ms.busy) return message("Reading usage\u{2026}", y);
    if (ms.failed) return message("Usage unavailable", y);
    if (s.a > 0) switch (manager.authOfSlot(s).status) {
        .signed_out => return message(notch.signInText(s), y),
        .checking, .unknown => return message("Checking the sign-in\u{2026}", y),
        .signed_in => {},
    };
    if (s.p == .kiro) return message("Not read yet. Kiro is read at most every 15 minutes, and a read can use credits.", y);
    return message("Not read yet", y);
}

fn drawBreakdown(s: Slot, y_in: f64) f64 {
    var y = y_in + 4;
    const w = W - 2 * pad;
    draw.fillRect(.{ .x = pad, .y = y, .w = w, .h = 1 }, theme.Color.rgb(0xff, 0xff, 0xff), 0.10);
    y += 12;
    const credits = s.p == .kiro;
    draw.textMid("This Mac", pad, y + 8, 120, 13, ink, .semibold);
    draw.textMid(if (credits) "credits used by Kiro sessions on this Mac" else "tokens used by sessions MeowTerm can see", pad + 70, y + 9, w - 70, 10, grey, .regular);
    y += 24;
    const snap = manager.tallyOf(s) orelse {
        draw.textMid(if (manager.tallyBusy()) "Reading the session files\u{2026}" else "Not read yet. Press refresh.", pad, y + 8, w, 11, grey, .regular);
        return y + 24;
    };
    // Column heads.
    const c5 = pad + w - 80;
    const cw = pad + w;
    draw.textMid("Project", pad, y + 7, 100, 10, grey, .medium);
    rightText("5 h", c5, y + 7, 10, grey);
    rightText("Week", cw, y + 7, 10, grey);
    y += 16;
    var ab: [24]u8 = undefined;
    if (snap.n == 0) {
        draw.textMid(if (credits) "No Kiro credits used in the last 7 days." else "Nothing used in the last 7 days.", pad, y + 8, w, 11, grey, .regular);
        y += 22;
    }
    for (snap.list()) |*r| {
        draw.textClipped(r.text(), pad, y + 8, c5 - pad - 50, 11, if (std.mem.eql(u8, r.text(), "Other")) grey else ink, .regular);
        rightText(tally.amountText(&ab, r.five, credits), c5, y + 8, 11, ink);
        rightText(tally.amountText(&ab, r.week, credits), cw, y + 8, 11, ink);
        y += 18;
    }
    draw.fillRect(.{ .x = pad, .y = y + 1, .w = w, .h = 1 }, theme.Color.rgb(0xff, 0xff, 0xff), 0.08);
    y += 5;
    draw.textMid("Total", pad, y + 8, 100, 11, ink, .semibold);
    rightText(tally.amountText(&ab, snap.five, credits), c5, y + 8, 11, ink);
    rightText(tally.amountText(&ab, snap.week, credits), cw, y + 8, 11, ink);
    y += 22;
    const exact = snap.five_exact and snap.week_exact;
    draw.textMid(if (exact) "Windows start at the reset times above." else "No reset time read for a window: it covers the last 5 hours or 7 days.", pad, y + 6, w, 10, grey, .regular);
    y += 22;
    return drawOthers(s, snap, y);
}

fn rightText(t: []const u8, right: f64, cy: f64, size: f64, c: theme.Color) void {
    const tw = draw.textWidth(t, size, .regular);
    draw.textMid(t, right - tw, cy, tw + 4, size, c, .regular);
}

/// The account's percent in the 5-hour or the weekly window, by the label the agent gave it.
fn accountPct(rd: *const meter.Reading, five: bool) ?f64 {
    for (rd.list()) |*w| {
        const l = w.text();
        if (five and (std.mem.eql(u8, l, "Current session") or std.mem.eql(u8, l, "5-hour"))) return w.used;
        if (!five and (std.mem.eql(u8, l, "All models") or std.mem.eql(u8, l, "Weekly"))) return w.used;
    }
    return null;
}

fn drawOthers(s: Slot, snap: *const tally.Snapshot, y_in: f64) f64 {
    var y = y_in;
    const w = W - 2 * pad;
    draw.textMid("Other systems (estimate)", pad, y + 8, w, 13, ink, .semibold);
    y += 24;
    var lb: [140]u8 = undefined;
    if (s.p == .kiro) {
        draw.textWrapped("Not derivable. Kiro's limit is monthly and its credits per percent are unpublished, so the 5 h and week sums cannot be set against it.", .{ .x = pad, .y = y, .w = w, .h = 40 }, 11, grey, .regular);
        return y + 44;
    }
    const ms = manager.meterOfSlot(s);
    const rd: ?*const meter.Reading = if (ms.reading) |*r| r else null;
    const p5: ?f64 = if (rd) |r| accountPct(r, true) else null;
    const pw: ?f64 = if (rd) |r| accountPct(r, false) else null;
    draw.textMid(tally.otherLine(&lb, "5 h", p5, snap.five, false), pad, y + 8, w, 11, ink, .regular);
    y += 18;
    draw.textMid(tally.otherLine(&lb, "Week", pw, snap.week, false), pad, y + 8, w, 11, ink, .regular);
    y += 22;
    draw.textWrapped("The account's numbers are percent and this Mac's are tokens. No provider publishes tokens per percent, so a session's percent is not shown, and the other systems' share appears only when this Mac used nothing.", .{ .x = pad, .y = y, .w = w, .h = 56 }, 10, grey, .regular);
    return y + 58;
}

// Mouse and keys

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(pointOf(self, ev));
    if (h != hot) {
        hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hot = -1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn keyDown(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) if (win) |w| overlay.closePopover(w.ns);
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = win orelse return;
    const h = hitAt(pointOf(self, ev));
    if (h == id_close) return overlay.closePopover(w.ns);
    if (h == id_refresh) {
        if (manager.slotAt(sel)) |s| {
            if (s.a > 0) manager.authRefreshFor(s, true);
            manager.requestUsageFor(s);
        }
        manager.requestTally(true);
        return u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
    if (h >= 0) {
        sel = @intCast(h);
        asking(sel);
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}
