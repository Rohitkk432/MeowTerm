//! The usage popover: it opens under the usage pill and shows how much of each limit is used and when it starts again, for
//! every login of the agent, and in its last line what this Mac is doing. Another agent that has a reading follows under a
//! line of its own. The numbers are the agents' own answers; what is not read yet says so. The arrow at the top asks again
//! (Kiro keeps its 15 minute gap, because its reading can spend credits).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const overlay = @import("overlay.zig");
const poprow = @import("poprow.zig");
const wnd = @import("window.zig");
const geometry = @import("geometry.zig");
const notch = @import("notch.zig");
const a11y = @import("a11y.zig");
const manager = @import("../agent/manager.zig");
const control = @import("../agent/control.zig");
const meter = @import("../agent/meter.zig");
const fsutil = @import("../agent/fsutil.zig");
const sysmon = @import("../app/sysmon.zig");
const uv = @import("../model/usageview.zig");
const U = look.usage_pop;

const Win = wnd.Win;
const Slot = manager.Slot;

const max_slots = @import("../agent/accounts.zig").max_extra + 3;
/// The Mac's line is read again this often while the popover is open.
const mac_ms = 2000;

var view_class: ?objc.Class = null;
var view: ?objc.Object = null;
var win: ?*Win = null;
var agent: manager.Provider = .claude;
/// Counts openings, so that the timer of a closed popover ends.
var gen: usize = 0;
var hot = false;
/// The keyboard moved to the button with Tab; until then it only holds the popover.
var ring = false;

fn z(v: f64) f64 {
    return look.z(v);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// Opens the popover on the agent of `s` and asks for the readings that are due. A second call closes it.
pub fn show(w: *Win, s: Slot) void {
    const was = if (win) |o| o == w else false;
    if (win) |o| overlay.closePopover(o.ns);
    if (was) return;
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
            .{ "isAccessibilityElement", a11y.yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", axLabel },
            .{ "accessibilityChildren", axChildren },
        }, null);
        a11y.registerPress("usage:", axPress);
        break :blk view_class.?;
    };
    const host = overlay.hostFor(w.ns) orelse return;
    const hb = overlay.hostBounds(host);
    agent = s.p;
    hot = false;
    ring = false;
    ask(false);
    _ = sysmon.sample(u.nowMs());
    const width = @min(popW(), hb.w - 2 * z(look.space.md));
    const h = lay(null, width);
    const v = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = width, .h = h }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    view = v;
    win = w;
    const at = poprow.titleAnchor(hb.w, .usage);
    if (!overlay.showPopover(w.ns, v, poprow.under(at, width, h, hb), false, v.value, closed)) return closed(v.value);
    overlay.setOpener(w.ns, at);
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{v.value});
    gen += 1;
    u.onMainAfter(mac_ms, @ptrFromInt(gen), macTick);
    var tb: [40]u8 = undefined;
    var wb: [240]u8 = undefined;
    var b: [300]u8 = undefined;
    var slots: [max_slots]Slot = undefined;
    a11y.announce(w.ns, std.fmt.bufPrint(&b, "{s}. {s}", .{ title(&tb), if (list(&slots) > 0) slotWords(slots[0], &wb) else none_text }) catch "Usage", false);
}

/// Asks for the readings of the agent's logins (rate-limited by the manager) and for the sign-in of the extra ones.
fn ask(force: bool) void {
    var slots: [max_slots]Slot = undefined;
    for (slots[0..list(&slots)]) |s| if (s.p == agent) {
        if (s.a > 0) manager.authRefreshFor(s, force);
        manager.requestUsageFor(s);
    };
}

fn macTick(ctx: ?*anyopaque) callconv(.c) void {
    if (view == null or @intFromPtr(ctx) != gen) return;
    _ = sysmon.sample(u.nowMs());
    refresh();
    u.onMainAfter(mac_ms, ctx, macTick);
}

fn closed(ctx: ?*anyopaque) void {
    // Ends the +1 of `alloc`: only the popover that still owns the globals clears them.
    const v = objc.Object.fromId(ctx);
    if (view) |x| if (x.value == v.value) {
        view = null;
        win = null;
    };
    v.msgSend(void, "release", .{});
}

/// A reading, a sign-in answer or the list of logins changed: the open popover shows it, in its new height.
pub fn refresh() void {
    const v = view orelse return;
    const sup = v.getProperty(u.Id, "superview");
    if (sup != null) {
        const f = u.obj(sup).getProperty(u.Rect, "frame");
        const h = lay(null, f.w);
        if (h != f.h) {
            u.obj(sup).msgSend(void, "setFrame:", .{u.Rect{ .x = f.x, .y = f.y, .w = f.w, .h = h }});
            v.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = f.w, .h = h }});
        }
    }
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

// What it lists

/// The logins of the agent the popover was opened for, then other agents that have a reading.
fn list(out: *[max_slots]Slot) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (manager.slotAt(i)) |s| : (i += 1) if (s.p == agent and n < out.len) {
        out[n] = s;
        n += 1;
    };
    i = 0;
    while (manager.slotAt(i)) |s| : (i += 1) if (s.p != agent and n < out.len and manager.meterOfSlot(s).reading != null) {
        out[n] = s;
        n += 1;
    };
    return n;
}

const none_text = "Usage is switched off. Turn it on in Settings, Agents.";

fn mixed(slots: []const Slot) bool {
    for (slots) |s| if (s.p != agent) return true;
    return false;
}

fn title(buf: []u8) []const u8 {
    var slots: [max_slots]Slot = undefined;
    const n = list(&slots);
    if (n == 0 or mixed(slots[0..n])) return "Usage";
    return std.fmt.bufPrint(buf, "{s} usage", .{control.providerName(agent)}) catch "Usage";
}

fn popW() f64 {
    var slots: [max_slots]Slot = undefined;
    return z(if (list(&slots) > 1) U.w_many else U.w);
}

fn name(s: Slot) []const u8 {
    if (s.a > 0) return if (manager.loginInfo(s.a)) |l| l.nameText() else "Login";
    if (s.p == .claude and manager.loginCount() > 0) return "My login";
    return control.providerName(s.p);
}

/// What a login without numbers says instead.
fn missing(s: Slot) ?[]const u8 {
    const ms = manager.meterOfSlot(s);
    if (ms.reading) |rd| {
        if (rd.signed_out) return if (s.a > 0) notch.signInText(s) else "Signed out. Sign in from Settings, Agents.";
        return if (rd.n == 0) "This plan has no limits to show." else null;
    }
    if (ms.busy) return "Reading usage\u{2026}";
    if (ms.failed) return "The agent did not answer. Try again with the arrow.";
    if (s.a > 0 and manager.authOfSlot(s).status == .signed_out) return notch.signInText(s);
    if (s.p == .kiro) return "Not read yet. Kiro is read at most every 15 minutes.";
    return "Not read yet.";
}

fn tz(t: i64) i64 {
    const d = u.cls("NSDate").msgSend(objc.Object, "dateWithTimeIntervalSince1970:", .{@as(f64, @floatFromInt(t))});
    return u.cls("NSTimeZone").msgSend(objc.Object, "localTimeZone", .{}).msgSend(i64, "secondsFromGMTForDate:", .{d.value});
}

fn resets(buf: []u8, w: meter.Win) []const u8 {
    return uv.resetText(buf, fsutil.now(), w.resets_at, tz(w.resets_at));
}

/// When the oldest reading on show was taken.
fn readAt(slots: []const Slot) i64 {
    var at: i64 = 0;
    for (slots) |s| {
        const ms = manager.meterOfSlot(s);
        if (ms.reading != null and (at == 0 or ms.at < at)) at = ms.at;
    }
    return at;
}

// Drawing: one pass measures (`p` null) or draws, so the two cannot differ

const Pal = @import("theme.zig").Palette;

fn lay(p: ?Pal, w: f64) f64 {
    var slots: [max_slots]Slot = undefined;
    const n = list(&slots);
    const x = z(U.pad_x);
    const room = w - 2 * x;
    const small = z(look.font.caption);
    const label = z(look.font.label);
    var y = z(U.pad_y);
    const mid = y + z(U.head_h) / 2;
    if (p) |c| {
        var tb: [40]u8 = undefined;
        var rb: [40]u8 = undefined;
        const lead: f64 = if (n == 1) z(15 + 8) else 0;
        if (n == 1) draw.providerMark(slots[0].p, x + z(7.5), mid, z(15), c.secondary, c.secondary);
        draw.textMid(title(&tb), x + lead, mid, room, z(look.font.body), c.text, .semibold);
        const r = buttonRect(w);
        const read = uv.readText(&rb, fsutil.now(), readAt(slots[0..n]));
        const rw = draw.textWidth(read, small, .regular);
        draw.textMid(read, r.x - z(2) - rw, mid, rw + 2, small, c.tertiary, .regular);
        if (hot) draw.fillRound(r, z(6), c.surface_hover, 1);
        draw.symbolAt("arrow.clockwise", r.x + r.w / 2, mid, small, look.weight.regular, if (hot) c.text else c.tertiary, 1);
        if (ring) draw.focusRing(r, z(6), c);
    }
    y += z(U.head_h);
    if (n == 0) y = say(p, none_text, x, y, room);
    for (slots[0..n], 0..) |s, i| y = if (n == 1) one(p, s, x, y, room) else section(p, s, i, x, y, room);
    y += z(if (n > 1) 3 else 12);
    if (p) |c| draw.fillRect(.{ .x = x, .y = y, .w = room, .h = 1 }, c.text, look.alpha.border);
    y += 1 + z(12);
    if (p) |c| {
        const now = sysmon.latest();
        var mb: [64]u8 = undefined;
        const t = uv.macText(&mb, now.cpu, now.mem_used, now.mem_total);
        const tw = draw.textWidth(t, label, .regular);
        draw.textMid("This Mac", x, y + z(U.line_h) / 2, room, label, c.secondary, .regular);
        draw.textMid(t, x + room - tw, y + z(U.line_h) / 2, tw + 2, label, c.secondary, .regular);
    }
    return y + z(U.line_h) + z(U.pad_y);
}

fn say(p: ?Pal, text: []const u8, x: f64, y: f64, room: f64) f64 {
    const h = draw.textHeight(text, room, z(look.font.label), .regular);
    if (p) |c| draw.textWrapped(text, .{ .x = x, .y = y + z(8), .w = room, .h = h + 2 }, z(look.font.label), c.secondary, .regular);
    return y + z(8) + h;
}

/// The only login: each limit has its own line with the reset time, and a bar over the whole width.
fn one(p: ?Pal, s: Slot, x: f64, y0: f64, room: f64) f64 {
    if (missing(s)) |t| return say(p, t, x, y0, room);
    var y = y0;
    const label = z(look.font.label);
    for (manager.meterOfSlot(s).reading.?.list()) |w| {
        y += z(10);
        if (p) |c| {
            var rb: [32]u8 = undefined;
            var pb: [8]u8 = undefined;
            const cy = y + z(U.line_h) / 2;
            const nm = uv.limitName(w.text(), false);
            const nw = draw.textWidth(nm, label, .regular);
            draw.textMid(nm, x, cy, nw + 2, label, c.text, .regular);
            draw.textMid(resets(&rb, w), x + nw + z(4), cy, room, label, c.tertiary, .regular);
            const pt = percent(&pb, w.used);
            const pw = draw.textWidth(pt, label, .semibold);
            draw.textMid(pt, x + room - pw, cy, pw + 2, label, c.text, .semibold);
            bar(.{ .x = x, .y = y + z(U.line_h + 5), .w = room, .h = z(U.bar_h) }, w.used, c);
        }
        y += z(U.line_h + 5 + U.bar_h);
    }
    return y;
}

/// One of several logins: its name and next reset, then a thin bar for each limit.
fn section(p: ?Pal, s: Slot, i: usize, x: f64, y0: f64, room: f64) f64 {
    var y = y0;
    const small = z(look.font.caption);
    if (i > 0) {
        if (p) |c| draw.fillRect(.{ .x = x, .y = y, .w = room, .h = 1 }, c.text, look.alpha.border);
        y += 1;
    }
    y += z(9);
    const words = missing(s);
    if (p) |c| {
        const cy = y + z(U.tile) / 2;
        @import("tiles.zig").agent(switch (s.p) {
            .claude => .claude,
            .kiro => .kiro,
            .codex => .codex,
        }, x + z(U.tile) / 2, cy, z(U.tile), true);
        const nx = x + z(U.tile + 8);
        const nm = name(s);
        const nw = @min(draw.textWidth(nm, z(look.font.body), .medium), room - z(150));
        draw.textMid(nm, nx, cy, nw + 2, z(look.font.body), c.text, .medium);
        if (s.a > 0 and manager.loginBorrowed(s.a)) {
            const bw = draw.textWidth("borrowed", small, .medium) + z(10);
            const br = u.Rect{ .x = nx + nw + z(6), .y = cy - z(8), .w = bw, .h = z(16) };
            draw.strokeRound(br, z(5), c.text, look.alpha.border, look.stroke.hairline);
            draw.textMid("borrowed", br.x + z(5), cy, bw, small, c.secondary, .medium);
        }
        if (words == null) {
            var rb: [32]u8 = undefined;
            const rt = resets(&rb, manager.meterOfSlot(s).reading.?.wins[0]);
            const rw = draw.textWidth(rt, small, .regular);
            draw.textMid(rt, x + room - rw, cy, rw + 2, small, c.tertiary, .regular);
        }
    }
    y += z(U.tile);
    if (words) |t| return say(p, t, x, y - z(3), room) + z(9);
    y += z(7);
    for (manager.meterOfSlot(s).reading.?.list(), 0..) |w, k| {
        if (k > 0) y += z(5);
        if (p) |c| {
            var pb: [8]u8 = undefined;
            const cy = y + z(U.row_h) / 2;
            // Limits with a longer name than "Week" ("Opus") keep to the column and are cut.
            draw.textMid(uv.limitName(w.text(), true), x, cy, z(U.label_w), small, c.secondary, .regular);
            const bx = x + z(U.label_w + 6);
            bar(.{ .x = bx, .y = cy - z(2), .w = x + room - z(U.pct_w + 6) - bx, .h = z(4) }, w.used, c);
            draw.textMid(percent(&pb, w.used), x + room - z(U.pct_w), cy, z(U.pct_w) + 4, small, c.secondary, .regular);
        }
        y += z(U.row_h);
    }
    return y + z(9);
}

fn percent(buf: []u8, used: f64) []const u8 {
    return std.fmt.bufPrint(buf, "{d:.0}%", .{std.math.clamp(used, 0, 100)}) catch "";
}

fn bar(r: u.Rect, used: f64, p: Pal) void {
    draw.fillCapsule(r, p.surface_hover, 1);
    const f = std.math.clamp(used / 100, 0, 1);
    if (f > 0) draw.fillCapsule(.{ .x = r.x, .y = r.y, .w = @max(r.h, r.w * f), .h = r.h }, switch (meter.level(f)) {
        .ok => p.accent,
        .warn => p.warning,
        .danger => p.danger,
    }, 1);
}

fn buttonRect(w: f64) u.Rect {
    return .{ .x = w - z(U.pad_x) - z(18), .y = z(U.pad_y) + z(U.head_h - 22) / 2, .w = z(22), .h = z(22) };
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    _ = lay(wnd.palette, u.obj(self).getProperty(u.Rect, "bounds").w);
}

// Mouse, keys, VoiceOver

fn over(self: u.Id, ev: u.Id) bool {
    const p = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const r = buttonRect(u.obj(self).getProperty(u.Rect, "bounds").w);
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = over(self, ev);
    if (h == hot) return;
    hot = h;
    refresh();
}

fn mouseExited(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hot = false;
    refresh();
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (over(self, ev)) readAgain();
}

fn readAgain() void {
    ask(true);
    refresh();
}

fn keyDown(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        53 => if (win) |w| overlay.closePopover(w.ns),
        48 => {
            ring = true;
            refresh();
        },
        36, 49, 76 => if (ring) readAgain(),
        else => {},
    }
}

/// "My login, 5 h 62 percent, resets 17:00, Week 38 percent, resets Mon".
fn slotWords(s: Slot, buf: []u8) []const u8 {
    var o = std.Io.Writer.fixed(buf);
    o.writeAll(name(s)) catch {};
    if (s.a > 0 and manager.loginBorrowed(s.a)) o.writeAll(", borrowed") catch {};
    if (missing(s)) |t| {
        o.print(", {s}", .{t}) catch {};
        return o.buffered();
    }
    for (manager.meterOfSlot(s).reading.?.list()) |w| {
        var rb: [32]u8 = undefined;
        o.print(", {s} {d:.0} percent", .{ uv.limitName(w.text(), false), std.math.clamp(w.used, 0, 100) }) catch {};
        const r = resets(&rb, w);
        if (r.len > 0) o.print(", {s}", .{r}) catch {};
    }
    return o.buffered();
}

var ax_title: [40]u8 = undefined;

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.strn(title(&ax_title)).value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    var specs: [max_slots + 2]a11y.Spec = undefined;
    var words: [max_slots][240]u8 = undefined;
    var slots: [max_slots]Slot = undefined;
    const n = list(&slots);
    specs[0] = .{ .role = a11y.roles.button, .label = "Read again", .rect = buttonRect(b.w), .selected = ring, .ident = "usage:read" };
    const top = z(U.pad_y + U.head_h);
    const h = (b.h - top) / @as(f64, @floatFromInt(n + 1));
    for (slots[0..n], 0..) |s, i| specs[i + 1] = .{ .role = a11y.roles.text, .label = slotWords(s, &words[i]), .rect = .{ .x = 0, .y = top + h * @as(f64, @floatFromInt(i)), .w = b.w, .h = h } };
    const now = sysmon.latest();
    var mb: [64]u8 = undefined;
    var lb: [80]u8 = undefined;
    specs[n + 1] = .{ .role = a11y.roles.text, .label = std.fmt.bufPrint(&lb, "This Mac, {s}", .{uv.macText(&mb, now.cpu, now.mem_used, now.mem_total)}) catch "This Mac", .rect = .{ .x = 0, .y = b.h - z(U.pad_y + U.line_h), .w = b.w, .h = z(U.line_h) } };
    return a11y.elements(u.obj(self), specs[0 .. n + 2]);
}

fn axPress(_: []const u8) void {
    readAgain();
}
