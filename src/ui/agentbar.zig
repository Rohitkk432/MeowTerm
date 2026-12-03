//! The strip under a terminal (KORE-AGENT 2.2 and 2.4): launch buttons while the tab runs no agent,
//! and the agent bar while it does. Both are 28 points high so the terminal never resizes when an agent
//! starts. The bar holds the mode, model and effort chips, the session id with Copy, the context meter,
//! Remote Control, Stop, Reload, Stay Awake, the usage gauge and meters, and the queue of picks made
//! while the agent works. Layout and shedding are pure (agent/bar_layout.zig); every click ends in
//! agent/manager.zig, which types into the CLI only when the screen allows it.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const settings = @import("settings.zig");
const panel = @import("panel.zig");
const theme = @import("theme.zig");
const bl = @import("../agent/bar_layout.zig");
const control = @import("../agent/control.zig");
const manager = @import("../agent/manager.zig");
const runtime = @import("../ghostty/runtime.zig");
const history_ui = @import("historyui.zig");
const fsutil = @import("../agent/fsutil.zig");
const usage = @import("../agent/usage.zig");
const Win = window.Win;
const Part = bl.Part;

var view_class: ?objc.Class = null;
var hover_part: ?Part = null;
var hover_launch: ?usize = null;

pub const claude_color = theme.Color.rgb(0xF5, 0x9A, 0x55);
pub const kiro_color = theme.Color.rgb(0x9A, 0x6B, 0xFF);

pub fn create(w: *Win) objc.Object {
    manager.on_change = onChange;
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTAgentBar", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = bl.height }});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    view.msgSend(void, "setHidden:", .{true});
    // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    overlay.registerTooltip(view, tooltipFor);
    return view;
}

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    return if (w.dead) null else w;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn z(v: f64) f64 {
    return look.z(v);
}

/// The strip's height for the active tab: the bar, the launch buttons, or nothing.
pub fn heightFor(w: *Win) f64 {
    const c = &runtime.settings;
    if (manager.entryOfActive(w) != null) return if (c.agent_bar) z(bl.height) else 0;
    if (manager.enabled(.claude) or manager.enabled(.kiro)) return z(bl.height);
    return 0;
}

var last_height: f64 = -1;

fn onChange(w: *Win) void {
    if (w.dead) return;
    w.agent_view.msgSend(void, "setNeedsDisplay:", .{true});
    const h = heightFor(w);
    const shown = !w.agent_view.getProperty(bool, "isHidden");
    if ((h > 0) != shown or h != w.agent_height) panel.layoutColumn(w);
    window.chrome(w);
    @import("files.zig").agentTouched(w);
}

pub fn refresh(w: *Win) void {
    onChange(w);
}

// The frame: what each part says and how wide it is

const Frame = struct {
    plan: bl.Plan,
    input: bl.Input,
    mode: [48]u8 = undefined,
    mode_len: usize = 0,
    model: [96]u8 = undefined,
    model_len: usize = 0,
    effort: [32]u8 = undefined,
    effort_len: usize = 0,
    session: [96]u8 = undefined,
    session_len: usize = 0,
    context: f64 = -1,
    meters: [48]u8 = undefined,
    meters_len: usize = 0,
    queue: [48]u8 = undefined,
    queue_len: usize = 0,
    notice: bool = false,
};

const chip_pad = look.agent_bar.chip_pad;
const icon = look.agent_bar.chip_icon;
const chev = look.agent_bar.chip_chev;

fn chipW(label: []const u8, with_label: bool) f64 {
    const tw = if (with_label) draw.textWidth(label, z(look.font.label), .regular) + z(look.agent_bar.chip_gap) else 0;
    return z(chip_pad + icon + look.agent_bar.chip_gap + chev + chip_pad) + tw;
}

fn setStr(buf: []u8, len: *usize, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(buf, fmt, args) catch buf[0..0];
    len.* = s.len;
}

fn modeSymbol(id: []const u8) [:0]const u8 {
    if (std.mem.eql(u8, id, "acceptEdits")) return "square.and.pencil";
    if (std.mem.eql(u8, id, "plan")) return "checklist";
    if (std.mem.eql(u8, id, "auto")) return "bolt";
    if (std.mem.eql(u8, id, "vibe")) return "sparkles";
    if (std.mem.eql(u8, id, "spec")) return "doc.text";
    return "hand.raised";
}

fn build(w: *Win, e: *manager.Entry, width: f64, f: *Frame) void {
    f.* = .{ .plan = .{}, .input = .{} };
    const r = e.reading() orelse return;
    const now = fsutil.now();
    const c = &runtime.settings;
    const mid = r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
    const pend_mode = e.pending.value(.mode);
    setStr(&f.mode, &f.mode_len, "{s}{s}", .{ control.modeTitle(r.provider, pend_mode orelse mid), if (pend_mode != null or e.busy_job) " · pending" else "" });
    f.input.set(.mode, chipW(f.mode[0..f.mode_len], true), chipW("", false));
    const pend_model = e.pending.value(.model);
    setStr(&f.model, &f.model_len, "{s}{s}", .{ pend_model orelse (r.modelName() orelse "Model"), if (pend_model != null) " · pending" else "" });
    f.input.set(.model, @min(chipW(f.model[0..f.model_len], true), z(220)), chipW("", false));
    if (r.effortName() != null or e.pending.value(.effort) != null) {
        const pe = e.pending.value(.effort);
        setStr(&f.effort, &f.effort_len, "Effort: {s}{s}", .{ pe orelse r.effortName().?, if (pe != null) " · pending" else "" });
        f.input.set(.effort, chipW(f.effort[0..f.effort_len], true), chipW("", false));
    }
    if (e.noticeText(now)) |n| {
        f.notice = true;
        setStr(&f.session, &f.session_len, "{s}", .{n});
    } else if (r.sessionId()) |id| setStr(&f.session, &f.session_len, "{s}", .{id});
    if (f.session_len > 0) f.input.set(.session, draw.textWidth(f.session[0..f.session_len], z(look.font.caption), .mono) + z(34), z(34));
    if (r.context) |ctx| {
        f.context = ctx;
        f.input.set(.context, z(120), z(120));
    }
    const btn = z(look.agent_bar.control_h);
    if (r.provider == .claude) f.input.set(.remote, btn, btn);
    if (r.working) f.input.set(.stop, btn, btn);
    f.input.set(.reload, btn, btn);
    f.input.set(.awake, btn, btn);
    f.input.set(.gauge, btn, btn);
    if (c.agent_bar_meters) {
        f.input.set(.meters, meterWidth(), z(20));
    }
    if (!e.pending.isEmpty()) {
        setStr(&f.queue, &f.queue_len, "Queued", .{});
        f.input.set(.queue, draw.textWidth("Queued", z(look.font.caption), .regular) + z(16), z(16));
    }
    f.plan = bl.plan(width, f.input);
    _ = w;
}

// Drawing

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = window.palette;
    draw.fillRect(b, p.background, 1);
    draw.fillRect(.{ .x = 0, .y = 0, .w = b.w, .h = look.stroke.hairline }, p.text, look.alpha.border);
    if (manager.entryOfActive(w)) |e| {
        if (e.reading() != null) return drawBar(w, e, b, p);
    }
    drawLaunch(w, b, p);
}

fn chip(x: f64, wd: f64, cy: f64, label: []const u8, sym: [:0]const u8, hot: bool, show_label: bool) void {
    const p = window.palette;
    const r = u.Rect{ .x = x, .y = cy - z(bl.chip_h) / 2, .w = wd, .h = z(bl.chip_h) };
    draw.fillRound(r, z(look.radius.control), p.surface, if (hot) 1 else look.alpha.tab_hover);
    draw.strokeRound(r, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
    draw.symbolAt(sym, x + z(chip_pad + icon / 2), cy, z(look.font.caption), look.weight.medium, p.secondary, 1);
    if (show_label) draw.textMid(label, x + z(chip_pad + icon + look.agent_bar.chip_gap), cy, wd - z(chip_pad * 2 + icon + look.agent_bar.chip_gap + chev), z(look.font.label), p.text, .regular);
    draw.symbolAt("chevron.up.chevron.down", x + wd - z(chip_pad + chev / 2), cy, z(look.font.caption - 2), look.weight.medium, p.tertiary, 1);
}

fn iconButton(x: f64, wd: f64, cy: f64, sym: [:0]const u8, hot: bool, lit: bool) void {
    const p = window.palette;
    const r = u.Rect{ .x = x, .y = cy - z(bl.chip_h) / 2, .w = wd, .h = z(bl.chip_h) };
    if (hot) draw.fillRound(r, z(look.radius.chip), p.surface_hover, look.alpha.tool_hover);
    draw.symbolAt(sym, x + wd / 2, cy, z(look.font.body), look.weight.regular, if (lit) p.accent else if (hot) p.text else p.secondary, 1);
}

fn drawBar(w: *Win, e: *manager.Entry, b: u.Rect, p: theme.Palette) void {
    var f: Frame = undefined;
    build(w, e, b.w, &f);
    const r = e.reading().?;
    // A whole point: a half point blurs one-pixel strokes on a 1x display.
    const cy = @floor(b.h / 2);
    const short = f.plan.level >= 2;
    for (f.plan.items[0..f.plan.n]) |it| {
        const hot = hover_part != null and hover_part.? == it.part;
        switch (it.part) {
            .mode => chip(it.x, it.w, cy, f.mode[0..f.mode_len], modeSymbol(r.modeId() orelse (if (r.provider == .claude) "default" else "vibe")), hot, !short),
            .model => chip(it.x, it.w, cy, f.model[0..f.model_len], "cpu", hot, !short),
            .effort => chip(it.x, it.w, cy, f.effort[0..f.effort_len], "dial.medium", hot, !short),
            .session => {
                const copied = e.copied_until > fsutil.now();
                const color = if (f.notice) p.accent else p.secondary;
                draw.textFace(f.session[0..f.session_len], it.x, cy - z(look.font.caption + 5) / 2 + 1, it.w - z(look.agent_bar.session_copy_w), z(look.font.caption), color, if (f.notice) .regular else .mono);
                if (!f.notice) draw.symbolAt(if (copied) "checkmark" else "doc.on.doc", it.x + it.w - z(10), cy, z(look.font.caption), look.weight.regular, if (copied) p.accent else if (hot) p.text else p.tertiary, 1);
            },
            .context => {
                const A = look.agent_bar;
                draw.textMid("Context", it.x, cy, z(A.ctx_label_w), z(look.font.caption), p.tertiary, .regular);
                const bx = it.x + z(A.ctx_bar_x);
                const bw = z(A.ctx_bar_w);
                const bh = z(A.ctx_bar_h);
                draw.fillRound(.{ .x = bx, .y = cy - bh / 2, .w = bw, .h = bh }, bh / 2, p.text, 0.12);
                const frac = std.math.clamp(f.context, 0, 1);
                if (frac > 0) draw.fillRound(.{ .x = bx, .y = cy - bh / 2, .w = @max(bh, bw * frac), .h = bh }, bh / 2, if (frac > 0.85) p.danger else p.accent, 1);
                var pb: [8]u8 = undefined;
                const pct = std.fmt.bufPrint(&pb, "{d:.0}%", .{frac * 100}) catch "";
                draw.textMid(pct, bx + bw + z(look.agent_bar.ctx_pct_gap), cy, z(look.agent_bar.ctx_pct_w), z(look.font.caption), p.secondary, .regular);
            },
            .remote => iconButton(it.x, it.w, cy, "antenna.radiowaves.left.and.right", hot, r.remote),
            .stop => iconButton(it.x, it.w, cy, "stop.circle", hot, false),
            .reload => iconButton(it.x, it.w, cy, "arrow.clockwise", hot, false),
            .awake => iconButton(it.x, it.w, cy, if (manager.awake_state == .holding) "cup.and.heat.waves" else "cup.and.saucer", hot, manager.awake_state == .holding),
            .gauge => iconButton(it.x, it.w, cy, "gauge.with.dots.needle.33percent", hot, false),
            .meters => drawMeters(it.x + z(look.agent_bar.meters_inset), cy, hot, p),
            .queue => {
                const qh = z(look.agent_bar.queue_h);
                const rr = u.Rect{ .x = it.x, .y = cy - qh / 2, .w = it.w, .h = qh };
                draw.strokeRound(rr, z(look.radius.chip), p.accent, look.alpha.line, look.stroke.hairline);
                draw.textMid("Queued", it.x + z(look.agent_bar.queue_pad), cy, it.w, z(look.font.caption), p.accent, .regular);
            },
        }
    }
}

const launch_providers = [_]manager.Provider{ .claude, .kiro };

fn launchRects(b: u.Rect, out: *[2]u.Rect) usize {
    const c = &runtime.settings;
    var n: usize = 0;
    var x: f64 = z(bl.pad);
    if (c.agent_launch == .menu) {
        out[0] = .{ .x = x, .y = (b.h - z(look.agent_bar.control_h)) / 2, .w = z(look.agent_bar.launch_menu_w), .h = z(look.agent_bar.control_h) };
        return 1;
    }
    for (launch_providers) |p| {
        if (!manager.enabled(p)) continue;
        const name = control.providerName(p);
        const wd = draw.textWidth(name, z(look.font.label), .medium) + z(look.agent_bar.launch_extra);
        out[n] = .{ .x = x, .y = (b.h - z(look.agent_bar.control_h)) / 2, .w = wd, .h = z(look.agent_bar.control_h) };
        x += wd + z(bl.gap);
        n += 1;
    }
    return n;
}

fn launchProvider(i: usize) manager.Provider {
    const c = &runtime.settings;
    var n: usize = 0;
    for (launch_providers) |p| {
        if (!manager.enabled(p)) continue;
        if (n == i) return p;
        n += 1;
    }
    _ = c;
    return .claude;
}

fn drawLaunch(w: *Win, b: u.Rect, p: theme.Palette) void {
    _ = w;
    var rects: [2]u.Rect = undefined;
    const n = launchRects(b, &rects);
    const c = &runtime.settings;
    if (c.agent_launch == .menu) {
        const r = rects[0];
        const hot = hover_launch != null;
        draw.fillRound(r, z(look.radius.control), p.surface, if (hot) 1 else look.alpha.tab_hover);
        draw.strokeRound(r, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
        draw.symbolAt("terminal", r.x + z(look.agent_bar.mark_x), r.y + r.h / 2, z(look.font.caption), look.weight.medium, p.secondary, 1);
        draw.textMid("Start agent", r.x + z(28), r.y + r.h / 2, r.w - z(44), z(look.font.label), p.text, .regular);
        draw.symbolAt("chevron.up", r.x + r.w - z(12), r.y + r.h / 2, z(look.font.caption - 1), look.weight.medium, p.tertiary, 1);
        return;
    }
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const prov = launchProvider(i);
        const r = rects[i];
        const hot = hover_launch != null and hover_launch.? == i;
        const ok = manager.installed(prov);
        draw.fillRound(r, z(look.radius.control), p.surface, if (hot) 1 else look.alpha.tab_hover);
        draw.strokeRound(r, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
        draw.providerMark(prov == .claude, r.x + z(look.agent_bar.mark_x), r.y + r.h / 2, z(look.agent_bar.mark), if (ok) p.text else p.tertiary, if (prov == .claude) claude_color else kiro_color);
        draw.textMid(control.providerName(prov), r.x + z(look.agent_bar.label_x), r.y + r.h / 2, r.w - z(34), z(look.font.label), if (ok) p.text else p.tertiary, .medium);
    }
}

// Mouse

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn launchAt(b: u.Rect, p: u.Point) ?usize {
    var rects: [2]u.Rect = undefined;
    const n = launchRects(b, &rects);
    for (rects[0..n], 0..) |r, i| if (p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h) return i;
    return null;
}

fn partAt(w: *Win, e: *manager.Entry, b: u.Rect, x: f64) ?Part {
    var f: Frame = undefined;
    build(w, e, b.w, &f);
    return f.plan.partAt(x);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pointOf(self, ev);
    var changed = false;
    if (manager.entryOfActive(w)) |e| {
        const part = partAt(w, e, b, p.x);
        changed = part != hover_part;
        hover_part = part;
        hover_launch = null;
    } else {
        const l = launchAt(b, p);
        changed = l != hover_launch;
        hover_launch = l;
        hover_part = null;
    }
    if (changed) u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hover_part = null;
    hover_launch = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pointOf(self, ev);
    if (manager.entryOfActive(w)) |e| {
        var f: Frame = undefined;
        build(w, e, b.w, &f);
        const part = f.plan.partAt(p.x) orelse return;
        const it = f.plan.find(part).?;
        return barClick(w, e, part, .{ .x = it.x, .y = b.h }, self);
    }
    const i = launchAt(b, p) orelse return;
    if (runtime.settings.agent_launch == .menu) return launchMenu(w, self, .{ .x = z(bl.pad), .y = 0 });
    const prov = launchProvider(i);
    if (!manager.installed(prov)) return overlay.alert(w.ns, "Not installed", if (prov == .claude) "Claude Code was not found. Install it from its website, then open a new tab." else "Kiro CLI was not found. Install it from its website, then open a new tab.");
    manager.launch(w, prov);
}

// Menus

const T_PROVIDER: i64 = 1000;
const T_MODE: i64 = 2000;
const T_MODEL: i64 = 3000;
const T_EFFORT: i64 = 4000;
const T_AWAKE: i64 = 5000;
const T_MORE_MODELS: i64 = 3999;

var menu_win: ?*Win = null;

fn launchMenu(w: *Win, view_u: u.Id, at: u.Point) void {
    var items: [2]overlay.Item = undefined;
    var n: usize = 0;
    for (launch_providers) |p| {
        if (!manager.enabled(p)) continue;
        items[n] = .{ .title = control.providerName(p), .tag = T_PROVIDER + @as(i64, @intFromEnum(p)), .enabled = manager.installed(p) };
        n += 1;
    }
    menu_win = w;
    overlay.showMenu(w.ns, u.obj(view_u), .{ .x = at.x, .y = at.y - 8 - @as(f64, @floatFromInt(n)) * 28 - 8 }, items[0..n], null, menuPicked);
}

fn barClick(w: *Win, e: *manager.Entry, part: Part, at: u.Point, view_u: u.Id) void {
    const r = e.reading() orelse return;
    const view = u.obj(view_u);
    menu_win = w;
    // Menus open above the bar: their bottom edge sits on the strip's top.
    switch (part) {
        .mode => {
            const list = control.modes(r.provider);
            var items: [8]overlay.Item = undefined;
            const cur = r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
            for (list, 0..) |m, i| items[i] = .{ .title = m.title, .tag = T_MODE + @as(i64, @intCast(i)), .checked = std.mem.eql(u8, m.id, cur) };
            popUp(w, view, at, items[0..list.len]);
        },
        .model => {
            var items: [64]overlay.Item = undefined;
            var n: usize = 0;
            if (r.provider == .claude) {
                for (manager.claude_models, 0..) |m, i| {
                    items[n] = .{ .title = m.name, .tag = T_MODEL + @as(i64, @intCast(i)), .checked = control.sameModel(r.modelName(), m.id, m.name) };
                    n += 1;
                }
                items[n] = .{ .rule = true };
                items[n + 1] = .{ .title = "More models…", .tag = T_MORE_MODELS };
                n += 2;
            } else {
                const list = manager.kiroModels();
                for (list, 0..) |m, i| {
                    if (n >= 60) break;
                    items[n] = .{ .title = m.name, .key = m.rate orelse "", .tag = T_MODEL + @as(i64, @intCast(i)), .checked = control.sameModel(r.modelName(), m.id, m.name) };
                    n += 1;
                }
                if (n == 0) {
                    items[0] = .{ .title = "Choose in the CLI", .tag = T_MORE_MODELS };
                    n = 1;
                }
            }
            popUp(w, view, at, items[0..n]);
        },
        .effort => {
            const levels = control.effortLevels(r.provider);
            var items: [8]overlay.Item = undefined;
            for (levels, 0..) |l, i| items[i] = .{ .title = l, .tag = T_EFFORT + @as(i64, @intCast(i)), .checked = if (r.effortName()) |cur| std.mem.eql(u8, cur, l) else false };
            popUp(w, view, at, items[0..levels.len]);
        },
        .session => manager.copyResume(e),
        .remote => manager.toggleRemote(e),
        .stop => manager.stop(e),
        .reload => manager.reload(e),
        .awake => {
            var items: [6]overlay.Item = undefined;
            var tb: [2][48]u8 = undefined;
            awakeItems(&items, &tb, T_AWAKE);
            popUp(w, view, at, &items);
        },
        .context => {},
        .gauge, .meters => usageMenu(w, view, at),
        .queue => {
            var items: [1]overlay.Item = .{.{ .title = "Picks wait until the turn ends", .enabled = false }};
            popUp(w, view, at, &items);
        },
    }
}

/// Config values of the Stay Awake menu rows, in order; the rule has none.
pub const awake_names = [_][]const u8{ "agents", "always", "1h", "4h", "", "off" };

/// Kore's `StayAwakeModes.items`: the four modes with the current one checked and a running timer's time left
/// after it, a rule, then Turn Off (enabled while on). `tb` holds the two timer titles.
pub fn awakeItems(out: *[6]overlay.Item, tb: *[2][48]u8, tag_base: i64) void {
    const titles = [_][]const u8{ "While Agents Work", "Always", "For 1 Hour", "For 4 Hours" };
    const cur = manager.awakeMode();
    const modes = [_]@TypeOf(cur){ .agents, .always, .hour1, .hour4 };
    for (titles, modes, 0..) |t, m, i| {
        const here = cur == m;
        var title: []const u8 = t;
        if (here and (m == .hour1 or m == .hour4)) if (manager.awakeTimerLeft()) |left| {
            var lb: [24]u8 = undefined;
            title = std.fmt.bufPrint(&tb[i - 2], "{s} · {s}", .{ t, @import("../agent/state.zig").timeLeft(&lb, left) }) catch t;
        };
        out[i] = .{ .title = title, .tag = tag_base + @as(i64, @intCast(i)), .checked = here };
    }
    out[4] = .{ .rule = true };
    out[5] = .{ .title = "Turn Off", .tag = tag_base + 5, .enabled = cur != .off };
}

/// Opens a menu so that it ends at the top of the bar.
fn popUp(w: *Win, view: objc.Object, at: u.Point, items: []const overlay.Item) void {
    var n: f64 = 0;
    for (items) |it| n += if (it.rule) 9 else 28;
    overlay.showMenu(w.ns, view, .{ .x = at.x, .y = -(@min(260, n + 8)) - 2 }, items, null, menuPicked);
    _ = at.y;
}

// Plan usage meters (Kore `UsageMeters`): a small bar and a percent for Claude's 5-hour window and its week. Kiro bills in
// credits, so it has no meter and shows no dash.

const meter_bar_w = 34.0;
const meter_bar_h = 4.0;

const Seg = struct { label: []const u8, pct: f64 };

fn segments(out: *[2]Seg) usize {
    const ur = manager.usage_reading orelse return 0;
    var n: usize = 0;
    if (ur.five_hour) |v| {
        out[n] = .{ .label = "5h", .pct = v };
        n += 1;
    }
    if (ur.week) |v| {
        out[n] = .{ .label = "7d", .pct = v };
        n += 1;
    }
    return n;
}

/// What the meters say when there is no number to draw.
fn meterStatus() []const u8 {
    const ur = manager.usage_reading orelse return if (manager.usage_failed) "Usage unavailable" else "Reading usage…";
    return if (ur.signed_out) "Claude signed out" else "No plan limits";
}

fn segW(s: Seg) f64 {
    const fs = z(look.font.caption);
    return draw.textWidth(s.label, fs, .regular) + z(look.space.xs) + z(meter_bar_w) + z(look.space.xs) + draw.textWidth("100%", fs, .regular);
}

fn meterWidth() f64 {
    var segs: [2]Seg = undefined;
    const n = segments(&segs);
    const inset = z(look.agent_bar.meters_inset);
    if (n == 0) return draw.textWidth(meterStatus(), z(look.font.caption), .regular) + inset;
    var wd: f64 = inset;
    for (segs[0..n], 0..) |s, i| wd += segW(s) + (if (i > 0) z(look.space.lg) else 0);
    return wd;
}

fn drawMeters(x0: f64, cy: f64, hot: bool, p: theme.Palette) void {
    const fs = z(look.font.caption);
    var segs: [2]Seg = undefined;
    const n = segments(&segs);
    if (n == 0) return draw.textMid(meterStatus(), x0, cy, 400, fs, if (hot) p.text else p.tertiary, .regular);
    var x = x0;
    for (segs[0..n]) |s| {
        const lw = draw.textWidth(s.label, fs, .regular);
        draw.textMid(s.label, x, cy, lw + 2, fs, p.tertiary, .regular);
        x += lw + z(look.space.xs);
        const bw = z(meter_bar_w);
        const bh = z(meter_bar_h);
        draw.fillRound(.{ .x = x, .y = cy - bh / 2, .w = bw, .h = bh }, bh / 2, p.text, 0.12);
        const frac = std.math.clamp(s.pct / 100, 0, 1);
        if (frac > 0) draw.fillRound(.{ .x = x, .y = cy - bh / 2, .w = @max(bh, bw * frac), .h = bh }, bh / 2, if (frac >= 0.9) p.danger else if (frac >= 0.7) p.warning else p.accent, 1);
        x += bw + z(look.space.xs);
        var pb: [8]u8 = undefined;
        const pct = std.fmt.bufPrint(&pb, "{d:.0}%", .{s.pct}) catch "";
        draw.textMid(pct, x, cy, draw.textWidth("100%", fs, .regular) + 2, fs, if (hot) p.text else p.secondary, .regular);
        x += draw.textWidth("100%", fs, .regular) + z(look.space.lg);
    }
}

var usage_tip: [220]u8 = undefined;

/// The hover text: each window's use and its reset time (Kore `Summary.tooltip`).
fn usageTip() []const u8 {
    const ur = manager.usage_reading orelse return meterStatus();
    if (ur.signed_out) return "Claude is signed out. Use /login in the CLI.";
    var rb: [2][40]u8 = undefined;
    const now = fsutil.now();
    var len: usize = 0;
    inline for (.{ .{ "5-hour limit", ur.five_hour, ur.five_hour_resets }, .{ "Weekly limit", ur.week, ur.week_resets } }, 0..) |row, i| {
        if (row[1]) |v| {
            const rt = usage.resetText(&rb[i], row[2], now);
            const s = std.fmt.bufPrint(usage_tip[len..], "{s}{s}: {d:.0}% used{s}{s}", .{ if (len > 0) "\n" else "", row[0], v, if (rt.len > 0) " · " else "", rt }) catch "";
            len += s.len;
        }
    }
    return if (len == 0) "Claude has no plan limits to show" else usage_tip[0..len];
}

fn usageMenu(w: *Win, view: objc.Object, at: u.Point) void {
    var bufs: [4][64]u8 = undefined;
    var items: [4]overlay.Item = undefined;
    var n: usize = 0;
    if (manager.usage_reading) |ur| {
        if (ur.five_hour) |p| {
            items[n] = .{ .title = std.fmt.bufPrint(&bufs[n], "Claude, 5 hours: {d:.0}% used", .{p}) catch "", .enabled = false };
            n += 1;
        }
        if (ur.week) |p| {
            items[n] = .{ .title = std.fmt.bufPrint(&bufs[n], "Claude, week: {d:.0}% used", .{p}) catch "", .enabled = false };
            n += 1;
        }
        if (ur.signed_out) {
            items[n] = .{ .title = "Claude is signed out. Use /login in the CLI.", .enabled = false };
            n += 1;
        }
    }
    if (n == 0) {
        items[0] = .{ .title = "No reading yet. It refreshes every 3 minutes.", .enabled = false };
        n = 1;
    }
    items[n] = .{ .title = "Kiro: credits only, no meter", .enabled = false };
    n += 1;
    popUp(w, view, at, items[0..n]);
}

fn menuPicked(_: ?*anyopaque, tag: i64) void {
    const w = menu_win orelse return;
    if (w.dead) return;
    if (tag >= T_PROVIDER and tag < T_MODE) return manager.launch(w, @enumFromInt(@as(u1, @intCast(tag - T_PROVIDER))));
    const e = manager.entryOfActive(w) orelse return;
    const r = e.reading() orelse return;
    if (tag >= T_MODE and tag < T_MODEL) {
        const list = control.modes(r.provider);
        const i: usize = @intCast(tag - T_MODE);
        if (i < list.len) manager.pickMode(e, list[i].id);
    } else if (tag == T_MORE_MODELS) {
        manager.typeBare(e, "/model");
    } else if (tag >= T_MODEL and tag < T_EFFORT) {
        const i: usize = @intCast(tag - T_MODEL);
        if (r.provider == .claude) {
            if (i < manager.claude_models.len) manager.pickModel(e, manager.claude_models[i].id);
        } else {
            const list = manager.kiroModels();
            if (i < list.len) manager.pickModel(e, list[i].id);
        }
    } else if (tag >= T_EFFORT and tag < T_AWAKE) {
        const levels = control.effortLevels(r.provider);
        const i: usize = @intCast(tag - T_EFFORT);
        if (i < levels.len) manager.pickEffort(e, levels[i]);
    } else if (tag >= T_AWAKE) {
        const i: usize = @intCast(tag - T_AWAKE);
        if (i < awake_names.len and awake_names[i].len > 0) settings.commit("agent-stay-awake", awake_names[i]);
    }
}

// Tooltips

var awake_tip: [96]u8 = undefined;

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (manager.entryOfActive(w)) |e| {
        const part = partAt(w, e, b, p.x) orelse return null;
        return switch (part) {
            .mode => "Mode",
            .model => "Model",
            .effort => "Effort",
            .session => "Copy the command that resumes this session",
            .context => "How full the context is",
            .remote => "Remote Control",
            .stop => "Stop (⌘.)",
            .reload => "Reload the agent (⌘R)",
            .awake => manager.awakeLine(&awake_tip),
            .gauge => "Plan usage",
            .meters => usageTip(),
            .queue => "Picks made while the agent works run when the turn ends",
        };
    }
    const i = launchAt(b, p) orelse return null;
    if (runtime.settings.agent_launch == .menu) return "Start an agent in this terminal";
    const prov = launchProvider(i);
    return if (manager.installed(prov)) "Start an agent in this terminal" else "Not installed";
}

/// ⌘H: the history panel opens under the clock in the title row (ui/historyui.zig).
pub fn openHistory(w: *Win) void {
    history_ui.toggle(w);
}
