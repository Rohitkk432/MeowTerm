//! The agent inbox: one popover under the title-row count chip that lists every running agent of every window in four
//! groups (Needs you, Done, Working, Idle). A click, or Return on the highlighted row, jumps to that agent's tab and pane.
//! It is read from the agent manager only when it opens and when an agent's state changes while it is open; it owns no
//! timer. Groups with no agent are not drawn. The popover's state and view are freed in `closedCb`.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const groups = @import("../model/agentgroups.zig");
const manager = @import("../agent/manager.zig");
const state_mod = @import("../agent/state.zig");
const fsutil = @import("../agent/fsutil.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const ov = @import("overlay_layout.zig");
const geometry = @import("geometry.zig");
const theme = @import("theme.zig");
const agentbar = @import("agentbar.zig");
const titlerow = @import("titlerow.zig");
const rowanim = @import("rowanim.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const N = look.notifications;

const max_items = 64;
/// Lines (rows plus group headings) on screen before the list scrolls.
const max_lines = 12;
const head_h: f64 = 24;

const Line = struct { head: ?groups.Group = null, item: usize = 0 };

const Ui = struct {
    uid: u64,
    content: objc.Object,
    items: [max_items]manager.InboxItem = undefined,
    n: usize = 0,
    lines: [max_items + groups.group_count]Line = undefined,
    nlines: usize = 0,
    sel: ?usize = null,
    scroll: usize = 0,
    /// Glide of a row between groups when its agent's state changes.
    anim: rowanim.Tracker = .{},
};

var ui: ?*Ui = null;
var view_class: ?objc.Class = null;

fn z(v: f64) f64 {
    return look.z(v);
}

pub fn isOpen(w: *Win) bool {
    const s = ui orelse return false;
    return s.uid == w.uid and overlay.popoverOpen(w.ns);
}

pub fn toggle(w: *Win) void {
    if (isOpen(w)) return overlay.closePopover(w.ns);
    open(w);
}

/// Reads the manager and rebuilds the line list (headings and rows, in group order).
fn load(s: *Ui) void {
    // Keep the highlight on the same agent when rows move.
    const picked: ?u64 = if (s.sel) |i| (if (i < s.nlines and s.lines[i].head == null) itemKey(s.items[s.lines[i].item]) else null) else null;
    s.n = manager.inboxItems(&s.items);
    s.nlines = 0;
    var last: ?groups.Group = null;
    for (s.items[0..s.n], 0..) |it, i| {
        if (last == null or last.? != it.group) {
            s.lines[s.nlines] = .{ .head = it.group };
            s.nlines += 1;
            last = it.group;
        }
        s.lines[s.nlines] = .{ .item = i };
        s.nlines += 1;
    }
    if (picked) |k| {
        s.sel = null;
        for (s.lines[0..s.nlines], 0..) |ln, li| {
            if (ln.head == null and itemKey(s.items[ln.item]) == k) s.sel = li;
        }
    } else if (s.sel) |i| if (i >= s.nlines) {
        s.sel = null;
    };
    if (s.scroll + max_lines > s.nlines) s.scroll = if (s.nlines > max_lines) s.nlines - max_lines else 0;
    track(s);
}

fn itemKey(it: manager.InboxItem) u64 {
    return (it.uid << 32) ^ it.pane;
}

/// Tells the glide tracker where every row now sits; a row that changed group glides from its old place.
fn track(s: *Ui) void {
    var keys: [max_items]u64 = undefined;
    var tops: [max_items]f64 = undefined;
    var n: usize = 0;
    var y = z(N.header_h);
    for (s.lines[0..s.nlines]) |ln| {
        if (ln.head != null) {
            y += z(head_h);
            continue;
        }
        keys[n] = itemKey(s.items[ln.item]);
        tops[n] = y;
        n += 1;
        y += z(N.row_h);
    }
    const now = nowMs();
    s.anim.retarget(keys[0..n], tops[0..n], now, !overlay.reduceMotion());
    if (s.anim.active(now) and !ticking) {
        ticking = true;
        u.onMainAfter(40, null, animTick);
    }
}

fn nowMs() i64 {
    return u.nowMs();
}

var ticking = false;

/// Redraws the open list while a glide runs (at most 150 ms), then stops.
fn animTick(_: ?*anyopaque) callconv(.c) void {
    const s = ui orelse {
        ticking = false;
        return;
    };
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
    if (s.anim.active(nowMs())) return u.onMainAfter(40, null, animTick);
    ticking = false;
}

fn visibleLines(s: *const Ui) usize {
    return @min(s.nlines, max_lines);
}

fn lineY(s: *const Ui, k: usize) f64 {
    // `k` is a position on screen; headings are shorter than rows.
    var y = z(N.header_h);
    var i: usize = 0;
    while (i < k) : (i += 1) y += lineH(s, s.scroll + i);
    return y;
}

fn lineH(s: *const Ui, i: usize) f64 {
    return if (s.lines[i].head != null) z(head_h) else z(N.row_h);
}

fn height(s: *const Ui) f64 {
    if (s.nlines == 0) return z(N.header_h + N.empty_h);
    return lineY(s, visibleLines(s)) + z(look.space.sm);
}

fn ensureClass() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTAgentsInbox", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn stateOf(self: u.Id) ?*Ui {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn open(w: *Win) void {
    ensureClass();
    const h = overlay.hostFor(w.ns) orelse return;
    overlay.closePopover(w.ns);
    // A list open in another window closes first; its close callback frees its state.
    if (ui) |old| if (window.byUid(old.uid)) |ow| overlay.closePopover(ow.ns);
    const s = gpa.create(Ui) catch return;
    s.* = .{ .uid = w.uid, .content = undefined };
    load(s);
    const hb = overlay.hostBounds(h);
    const pw = @min(z(N.width), hb.w - 2 * z(look.space.md));
    s.content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = pw, .h = height(s) }});
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), s.content.value, @as(?*anyopaque, null) });
    s.content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    ui = s;
    // Right edge lines up with the count chip when it shows, else with Stay Awake.
    const anchor_btn: geometry.TitleButton = if (geometry.titleButtonW(.waiting) > 0) .waiting else .awake;
    const anchor = u.Rect{ .x = geometry.titleButtonX(hb.w, anchor_btn), .y = 0, .w = geometry.titleButtonW(anchor_btn), .h = geometry.titleRowH() };
    const r = ov.popoverRect(.{ .x = anchor.x, .y = anchor.y, .w = anchor.w, .h = anchor.h }, pw, height(s), hb, true);
    if (!overlay.showPopover(w.ns, s.content, r, false, s, closedCb)) {
        ui = null;
        s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        s.content.msgSend(void, "release", .{}); // never added to a panel: ours was the only reference
        gpa.destroy(s);
        return;
    }
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.content.value});
}

fn closedCb(ctx: ?*anyopaque) void {
    // The state this popover was opened with, not the global: it frees exactly that state, once.
    const s: *Ui = @ptrCast(@alignCast(ctx orelse return));
    if (ui == s) ui = null;
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    // Ends the +1 of `alloc` in open(); the panel still holds the view during this callback.
    s.content.msgSend(void, "release", .{});
    gpa.destroy(s);
}

/// An agent changed state while the list is open: read again and fit the popover to the new height.
pub fn refresh() void {
    const s = ui orelse return;
    load(s);
    const sup = s.content.getProperty(u.Id, "superview");
    if (sup != null) {
        const f = u.obj(sup).getProperty(u.Rect, "frame");
        const h = height(s);
        if (f.h != h) {
            u.obj(sup).msgSend(void, "setFrame:", .{u.Rect{ .x = f.x, .y = f.y, .w = f.w, .h = h }});
            s.content.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = f.w, .h = h }});
        }
    }
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

fn lineAt(s: *const Ui, y: f64) ?usize {
    if (y < z(N.header_h)) return null;
    var k: usize = 0;
    while (k < visibleLines(s)) : (k += 1) {
        const top = lineY(s, k);
        if (y >= top and y < top + lineH(s, s.scroll + k)) return s.scroll + k;
    }
    return null;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    if (lineAt(s, pointOf(self, ev).y)) |i| choose(s, i);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    var i = lineAt(s, pointOf(self, ev).y);
    if (i != null and s.lines[i.?].head != null) i = null;
    if (i != s.sel) {
        s.sel = i;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    s.sel = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    if (s.nlines <= max_lines) return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY");
    if (d > 0 and s.scroll > 0) s.scroll -= 1;
    if (d < 0 and s.scroll + max_lines < s.nlines) s.scroll += 1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// The next row (not heading) from `from` going `dir`, or null.
fn stepRow(s: *const Ui, from: ?usize, dir: i32) ?usize {
    var i: i64 = if (from) |f| @as(i64, @intCast(f)) + dir else (if (dir > 0) 0 else @as(i64, @intCast(s.nlines)) - 1);
    while (i >= 0 and i < s.nlines) : (i += dir) {
        if (s.lines[@intCast(i)].head == null) return @intCast(i);
    }
    return from;
}

/// Up and Down move the highlight, Return jumps, Escape closes.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        125 => s.sel = stepRow(s, s.sel, 1),
        126 => s.sel = stepRow(s, s.sel, -1),
        36, 76 => if (s.sel) |i| return choose(s, i),
        53 => return overlay.closePopover(w.ns),
        else => {},
    }
    if (s.sel) |i| {
        if (i < s.scroll) s.scroll = i;
        if (i >= s.scroll + max_lines) s.scroll = i + 1 - max_lines;
    }
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Jumps to the agent's tab and pane; its window comes to the front.
fn choose(s: *Ui, line: usize) void {
    if (line >= s.nlines or s.lines[line].head != null) return;
    const it = s.items[s.lines[line].item];
    const w = window.byUid(s.uid) orelse return;
    overlay.closePopover(w.ns); // frees `s`: copy what is needed first (done above)
    const target = window.byUid(it.uid) orelse return;
    if (target.model.tab(it.tab) == null) return window.bringFront(target);
    target.model.select(it.tab);
    target.model.setActivePane(it.tab, it.pane);
    window.changed(target);
    window.bringFront(target);
}

pub fn groupColor(g: groups.Group, p: theme.Palette) theme.Color {
    return switch (g) {
        .needs_you => p.warning,
        .done => p.success,
        .working => p.accent,
        .idle => p.tertiary,
    };
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const pad = z(look.space.xl);
    draw.textMid("Agents", pad, z(N.header_h) / 2, b.w - 2 * pad, z(look.font.body), p.text, .rounded_semibold);
    draw.fillRect(.{ .x = 0, .y = z(N.header_h) - 1, .w = b.w, .h = 1 }, p.text, look.alpha.border);
    if (s.nlines == 0) {
        // Both lines centred under each other; the second wraps instead of being cut.
        const top = z(N.header_h) + z(look.space.xxxxl) - z(look.space.md);
        draw.textWrappedCentered("No agent is running", .{ .x = pad, .y = top, .w = b.w - 2 * pad, .h = z(22) }, z(look.font.body), p.secondary, .regular);
        draw.textWrappedCentered("Start Claude, Kiro or Codex in a tab and it appears here.", .{ .x = pad, .y = top + z(24), .w = b.w - 2 * pad, .h = z(40) }, z(look.font.label), p.tertiary, .regular);
        return;
    }
    const now = fsutil.now();
    const now_ms = nowMs();
    const inset = z(look.space.sm);
    var k: usize = 0;
    while (k < visibleLines(s)) : (k += 1) {
        const i = s.scroll + k;
        const y = lineY(s, k);
        const ln = s.lines[i];
        if (ln.head) |g| {
            draw.textMid(groups.groupName(g), pad, y + z(head_h) / 2, b.w - 2 * pad, z(look.font.label), groupColor(g, p), .medium);
            continue;
        }
        const it = s.items[ln.item];
        const dy = s.anim.sample(itemKey(it), now_ms).dy;
        const rect = u.Rect{ .x = inset, .y = y + dy, .w = b.w - 2 * inset, .h = z(N.row_h) };
        if (s.sel != null and s.sel.? == i) draw.fillRound(rect, z(look.radius.chip), p.surface_hover, 1);
        const mark_x = rect.x + z(look.space.xl) + z(7);
        if (it.provider) |prov| {
            draw.providerMark(prov, mark_x, rect.y + z(N.row_h) / 2, z(14), groupColor(it.group, p), agentbar.providerColor(prov));
        } else draw.symbolAt("terminal", mark_x, rect.y + z(N.row_h) / 2, z(14), look.weight.regular, groupColor(it.group, p), 1);
        const x = mark_x + z(7) + z(look.space.lg);
        const room = rect.x + rect.w - x - z(look.space.md);
        const title = if (window.byUid(it.uid)) |t| t.model.displayTitle(it.tab) else "";
        draw.textMid(title, x, rect.y + z(N.line1_y), room, z(look.font.body), p.text, .rounded);
        var eb: [12]u8 = undefined;
        var line: [96]u8 = undefined;
        // A program's own note wins; else the agent name (or "Terminal" for a pane that only reports a state) and the time.
        var wb: [48]u8 = undefined;
        const who0: []const u8 = if (it.provider) |prov| state_mod.nameOf(prov) else "Terminal";
        const who: []const u8 = if (manager.accountLabelOfSlot(it.acct)) |nm| (std.fmt.bufPrint(&wb, "{s} ({s})", .{ who0, nm }) catch who0) else who0;
        const lead: []const u8 = if (it.note_len > 0) it.noteText() else who;
        const text = if (it.since > 0)
            std.fmt.bufPrint(&line, "{s} \u{b7} {s}", .{ lead, state_mod.elapsedText(&eb, now - it.since) }) catch ""
        else
            lead;
        draw.textMid(text, x, rect.y + z(N.line2_y), room, z(look.font.label), p.tertiary, .regular);
    }
}

var last_census: groups.Counts = .{};
var last_sig: u64 = 0;

/// Called when any agent's state may have changed. Does nothing unless the count changed or the inbox is open: the
/// title-row chips of every window are redrawn only for a new count, and the chip pulses when someone new needs you.
pub fn onAgentChange() void {
    // One event reaches every window's callback; the signature lets the first one do the work and the rest stop here.
    const sig = manager.inboxSignature();
    if (sig == last_sig) return;
    last_sig = sig;
    refresh();
    const c = manager.census();
    if (c.working == last_census.working and c.needs_you == last_census.needs_you) return;
    const more_waiting = c.needs_you > last_census.needs_you;
    last_census = c;
    for (window.wins.items) |w| if (!w.dead) titlerow.redraw(w);
    if (more_waiting) titlerow.pulseChip();
}
