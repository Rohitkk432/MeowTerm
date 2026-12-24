//! The agents popover, under the count in the title row: every running agent of every window. Those that need you come first,
//! each as a card with its question and one button; then the working, done and idle ones as rows. A click, or Return on the
//! highlighted one, opens that agent's tab and pane. It is read from the agent manager when it opens and when an agent's state
//! changes while it is open; it owns no timer. The popover's state and view are freed in `closedCb`.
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
const geometry = @import("geometry.zig");
const theme = @import("theme.zig");
const tabdraw = @import("tabdraw.zig");
const runtime = @import("../ghostty/runtime.zig");
const poprow = @import("poprow.zig");
const sidebar = @import("sidebar.zig");
const keys = @import("keys.zig");
const a11y = @import("a11y.zig");
const titlerow = @import("titlerow.zig");
const rowanim = @import("rowanim.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const N = look.agents_pop;
const P = look.pop;

const max_items = 64;
/// Agents whose question is read from their screen; more than this many waiting at once show no question.
const max_questions = 12;

const Line = struct { head: ?groups.Group = null, item: usize = 0 };

const Ui = struct {
    uid: u64,
    content: objc.Object,
    items: [max_items]manager.InboxItem = undefined,
    n: usize = 0,
    lines: [max_items + groups.group_count]Line = undefined,
    nlines: usize = 0,
    sel: ?usize = null,
    /// Points the list is scrolled down by, and the tallest it may be in this window.
    scroll: f64 = 0,
    max_body: f64 = 0,
    questions: [max_questions][160]u8 = undefined,
    question_len: [max_questions]u8 = @splat(0),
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
    // Those that need you are sorted first, so a question's place is its item's place.
    for (s.items[0..@min(s.n, max_questions)], 0..) |it, i| {
        s.question_len[i] = 0;
        if (it.group != .needs_you) continue;
        // A program's own note says what it waits for.
        const q = if (it.note_len > 0) it.noteText() else manager.questionIn(it.uid, it.pane, &s.questions[i]);
        const n = @min(q.len, s.questions[i].len);
        if (it.note_len > 0) @memcpy(s.questions[i][0..n], q[0..n]);
        s.question_len[i] = @intCast(n);
    }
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
    }
    if (s.sel == null) s.sel = stepRow(s, null, 1);
    s.scroll = std.math.clamp(s.scroll, 0, @max(0, listH(s) - bodyH(s)));
    track(s);
}

fn itemKey(it: manager.InboxItem) u64 {
    return (it.uid << 32) ^ it.pane;
}

/// Tells the glide tracker where every row now sits; a row that changed group glides from its old place.
fn track(s: *Ui) void {
    var ids: [max_items]u64 = undefined;
    var tops: [max_items]f64 = undefined;
    var n: usize = 0;
    var y = z(N.head_h);
    for (s.lines[0..s.nlines], 0..) |ln, i| {
        defer y += lineH(s, i);
        if (ln.head != null) continue;
        ids[n] = itemKey(s.items[ln.item]);
        tops[n] = y;
        n += 1;
    }
    const now = nowMs();
    s.anim.retarget(ids[0..n], tops[0..n], now, !overlay.reduceMotion());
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

fn questionText(s: *const Ui, item: usize) []const u8 {
    return if (item < max_questions) s.questions[item][0..s.question_len[item]] else "";
}

/// The top of line `i` in the view.
fn lineY(s: *const Ui, i: usize) f64 {
    var y = z(N.head_h) - s.scroll;
    for (0..i) |k| y += lineH(s, k);
    return y;
}

fn lineH(s: *const Ui, i: usize) f64 {
    const ln = s.lines[i];
    if (ln.head != null) return z(P.head_h);
    if (s.items[ln.item].group != .needs_you) return z(P.row_h);
    return cardH(s, ln.item) + z(2 + 6);
}

fn cardH(s: *const Ui, item: usize) f64 {
    return z(2 * N.card_pad + P.tile + look.dialog.button_h) + (if (questionText(s, item).len > 0) z(7 + 16 + 7) else z(P.gap));
}

fn listH(s: *const Ui) f64 {
    var h: f64 = 0;
    for (0..s.nlines) |i| h += lineH(s, i);
    return h;
}

fn bodyH(s: *const Ui) f64 {
    return @min(listH(s), s.max_body);
}

fn height(s: *const Ui) f64 {
    return z(N.head_h) + (if (s.nlines == 0) z(N.empty_h) else bodyH(s)) + z(P.foot);
}

/// The box of line `i`: a card stands in from the edges a little more than a row.
fn lineRect(s: *const Ui, i: usize, w: f64) u.Rect {
    const ln = s.lines[i];
    const y = lineY(s, i);
    if (ln.head == null and s.items[ln.item].group == .needs_you) return .{ .x = z(8), .y = y + z(2), .w = w - z(16), .h = cardH(s, ln.item) };
    return .{ .x = z(P.list_pad), .y = y, .w = w - 2 * z(P.list_pad), .h = lineH(s, i) };
}

fn ensureClass() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTAgentsInbox", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("inbox:", axPress);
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
    const hb = overlay.hostBounds(h);
    s.max_body = @max(z(P.list_min), hb.h - geometry.titleRowH() - z(N.head_h + P.foot + 24));
    load(s);
    const pw = @min(z(N.width), hb.w - 2 * z(look.space.md));
    s.content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = pw, .h = height(s) }});
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), s.content.value, @as(?*anyopaque, null) });
    s.content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    ui = s;
    // Right edge lines up with the count when it shows, else with the More button.
    const anchor = poprow.titleAnchor(hb.w, .waiting);
    const r = poprow.under(anchor, pw, height(s), hb);
    if (!overlay.showPopover(w.ns, s.content, r, false, s, closedCb)) {
        ui = null;
        s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        s.content.msgSend(void, "release", .{}); // never added to a panel: ours was the only reference
        gpa.destroy(s);
        return;
    }
    overlay.setOpener(w.ns, anchor);
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.content.value});
    say(s, true);
}

fn title(it: manager.InboxItem) []const u8 {
    return if (window.byUid(it.uid)) |t| t.model.displayTitle(it.tab) else "";
}

/// "Add rate limits per API key, needs you 40s, Make this edit to ratelimit.go?".
fn lineWords(s: *const Ui, i: usize, buf: []u8) []const u8 {
    const it = s.items[s.lines[i].item];
    var o = std.Io.Writer.fixed(buf);
    var ab: [12]u8 = undefined;
    o.print("{s}, {s}", .{ title(it), groups.groupName(it.group) }) catch {};
    if (it.since > 0) o.print(" {s}", .{state_mod.elapsedText(&ab, fsutil.now() - it.since)}) catch {};
    if (it.group == .needs_you and questionText(s, s.lines[i].item).len > 0) o.print(", {s}", .{questionText(s, s.lines[i].item)}) catch {};
    return o.buffered();
}

fn say(s: *Ui, first: bool) void {
    const w = window.byUid(s.uid) orelse return;
    var b: [400]u8 = undefined;
    var o = std.Io.Writer.fixed(&b);
    if (first) o.writeAll("Agents. ") catch {};
    var lb: [360]u8 = undefined;
    if (s.sel) |i| o.writeAll(lineWords(s, i, &lb)) catch {} else if (s.nlines == 0) o.writeAll(empty_text) catch {};
    a11y.announce(w.ns, o.buffered(), !first);
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Agents").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = stateOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const w = u.obj(self).getProperty(u.Rect, "bounds").w;
    var specs: std.ArrayList(a11y.Spec) = .empty;
    if (s.nlines == 0) specs.append(a, .{ .role = a11y.roles.text, .label = empty_text, .rect = .{ .x = 0, .y = z(N.head_h), .w = w, .h = z(N.empty_h) } }) catch {};
    for (s.lines[0..s.nlines], 0..) |ln, i| {
        const rect = lineRect(s, i, w);
        if (ln.head) |g| {
            specs.append(a, .{ .role = a11y.roles.heading, .label = groups.groupName(g), .rect = rect }) catch {};
            continue;
        }
        const b = a.alloc(u8, 360) catch break;
        specs.append(a, .{ .role = a11y.roles.button, .label = lineWords(s, i, b), .rect = rect, .selected = s.sel == i, .ident = std.fmt.allocPrint(a, "inbox:{d}.{d}", .{ s.items[ln.item].uid, s.items[ln.item].pane }) catch "" }) catch {};
    }
    return a11y.elements(u.obj(self), specs.items);
}

fn axPress(rest: []const u8) void {
    const s = ui orelse return;
    var b: [48]u8 = undefined;
    for (s.lines[0..s.nlines], 0..) |ln, i| {
        if (ln.head != null) continue;
        const it = s.items[ln.item];
        if (std.mem.eql(u8, rest, std.fmt.bufPrint(&b, "{d}.{d}", .{ it.uid, it.pane }) catch continue)) return choose(s, i);
    }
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
    if (y < z(N.head_h) or y >= z(N.head_h) + bodyH(s)) return null;
    for (0..s.nlines) |i| if (y >= lineY(s, i) and y < lineY(s, i) + lineH(s, i)) return i;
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
    if (i != null and i != s.sel) {
        s.sel = i;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY") * (if (u.obj(ev).getProperty(bool, "hasPreciseScrollingDeltas")) @as(f64, 1) else 12);
    s.scroll = std.math.clamp(s.scroll - d, 0, @max(0, listH(s) - bodyH(s)));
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
        // The heading over the first row of a group scrolls in with it.
        const above: f64 = if (i > 0 and s.lines[i - 1].head != null) z(P.head_h) else 0;
        const top = lineY(s, i) - above - z(N.head_h);
        if (top < 0) s.scroll += top;
        const past = lineY(s, i) + lineH(s, i) - z(N.head_h) - bodyH(s);
        if (past > 0) s.scroll += past;
        say(s, false);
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

const empty_text = "Nothing needs you. Agents that ask a question show up here.";

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const pad = z(14);
    draw.textMid("Agents", pad, z(N.head_h / 2 + 3), b.w - 2 * pad, z(look.font.body), p.text, .semibold);
    if (keys.triggerFor(.jump_waiting)) |t| {
        var kb: [24]u8 = undefined;
        var nb: [32]u8 = undefined;
        _ = poprow.keyBox(std.fmt.bufPrint(&nb, "{s} next", .{keys.formatTrigger(t, &kb)}) catch "", b.w - pad, z(N.head_h / 2 + 3), p);
    }
    if (s.nlines == 0) return draw.textWrapped(empty_text, .{ .x = pad, .y = z(N.head_h + 8), .w = b.w - 2 * pad, .h = z(N.empty_h) }, z(look.font.body), p.secondary, .regular);
    draw.saveState();
    defer draw.restoreState();
    draw.clipRound(.{ .x = 0, .y = z(N.head_h), .w = b.w, .h = bodyH(s) }, 0);
    const now = fsutil.now();
    const now_ms = nowMs();
    for (s.lines[0..s.nlines], 0..) |ln, i| {
        var rect = lineRect(s, i, b.w);
        if (ln.head) |g| {
            poprow.heading(groups.groupName(g), rect.x + z(P.row_pad), rect.y, rect.w, if (g == .needs_you) p.warning else p.tertiary);
            continue;
        }
        const it = s.items[ln.item];
        rect.y += s.anim.sample(itemKey(it), now_ms).dy;
        var fb: sidebar.FaceBuf = undefined;
        var face = (if (window.byUid(it.uid)) |w| sidebar.faceOf(w, it.tab, &fb) else null) orelse continue;
        face.word = switch (it.group) {
            .needs_you => .needs_you,
            .working => .working,
            .done => .done,
            .idle => .none,
        };
        var ab: [12]u8 = undefined;
        const age = if (it.since > 0) state_mod.elapsedText(&ab, now - it.since) else "";
        const on = s.sel == i;
        if (it.group == .needs_you) {
            card(face, questionText(s, ln.item), age, on, rect, p);
            continue;
        }
        var sb: [160]u8 = undefined;
        const login = manager.accountLabelOfSlot(it.acct);
        const small = if (it.note_len > 0) it.noteText() else if (login) |l| std.fmt.bufPrint(&sb, "{s} \u{b7} {s}", .{ face.rest, l }) catch face.rest else face.rest;
        poprow.row(.{ .lead = .{ .tab = face }, .title = face.title, .small = small, .end = age, .selected = on }, rect, p);
    }
}

/// An agent that waits: its tile and title, its question in the terminal's type, and the one button.
fn card(face: tabdraw.Tab, question: []const u8, age: []const u8, on: bool, r: u.Rect, p: theme.Palette) void {
    draw.fillRound(r, z(look.corner), p.surface_hover, 1);
    const pad = z(N.card_pad);
    const cy = r.y + pad + z(P.tile) / 2;
    tabdraw.tile(face, tabdraw.Looks.of(&runtime.settings), r.x + pad + z(P.tile) / 2, cy, z(P.tile), true, p.surface_hover, p, look.z(1), 0);
    const x = r.x + pad + z(P.tile + P.gap);
    const aw = draw.textWidth(age, z(look.font.caption), .regular);
    draw.textMid(age, r.x + r.w - pad - aw, cy, aw + 2, z(look.font.caption), p.tertiary, .regular);
    draw.textMid(face.title, x, cy, r.x + r.w - pad - aw - z(P.gap) - x, z(look.font.body), p.text, .semibold);
    if (question.len > 0) draw.textMid(question, r.x + pad, r.y + pad + z(P.tile + 7 + 8), r.w - 2 * pad, z(look.font.label), p.secondary, .mono);
    const bw = draw.textWidth("Open tab", z(look.font.label), .semibold) + 2 * z(12);
    const br = u.Rect{ .x = r.x + pad, .y = r.y + r.h - pad - z(look.dialog.button_h), .w = bw, .h = z(look.dialog.button_h) };
    draw.button(br, "Open tab", z(look.font.label), z(look.corner), .primary, false, p);
    if (on) draw.focusRing(br, z(look.corner), p);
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
