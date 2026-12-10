//! The strip under a terminal: launch buttons while the tab runs no agent,
//! and the agent bar while it does. Both are 28 points high so the terminal never resizes when an agent
//! starts. The bar holds the mode, model and effort chips, the session id with Copy, the context meter,
//! Remote Control, Stop, Reload, Stay Awake and the queue of picks made
//! while the agent works. Layout and shedding are pure (agent/bar_layout.zig); every click ends in
//! agent/manager.zig, which types into the CLI only when the screen allows it.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const acctmenu = @import("acctmenu.zig");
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
const notch = @import("notch.zig");
const multi = @import("../agent/multi.zig");
const trustflow = @import("trustflow.zig");
const ll = @import("../agent/launch_layout.zig");
const history = @import("../model/history.zig");
const gitwatch = @import("../agent/gitwatch.zig");
const snippets = @import("../model/snippets.zig");
const paths = @import("../app/paths.zig");
const agent_state = @import("../agent/state.zig");
const Win = window.Win;
const Part = bl.Part;

var view_class: ?objc.Class = null;
var hover_part: ?Part = null;
/// The part of the launch strip under the pointer.
var hover_launch: ?ll.Kind = null;
var hover_ring: ?manager.Slot = null;

/// Provider marks: Claude's orange and Kiro's grey, each darkened on a light theme to stay readable.
extern fn CFAbsoluteTimeGetCurrent() f64;

fn nowMs() i64 {
    return @intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0);
}

/// One rule for every meter: the accent, amber from 70 percent, red from 85 (agent/state.zig `meterLevel`).
fn meterColor(frac: f64, p: theme.Palette) theme.Color {
    return switch (agent_state.meterLevel(frac)) {
        .ok => p.accent,
        .warn => p.warning,
        .danger => p.danger,
    };
}

pub fn claudeColor() theme.Color {
    return if (window.palette.is_light) theme.Color.rgb(0xc4, 0x62, 0x3f) else theme.Color.rgb(0xd9, 0x77, 0x57);
}

pub fn kiroColor() theme.Color {
    return if (window.palette.is_light) theme.Color.rgb(0x55, 0x56, 0x5e) else theme.Color.rgb(0xc9, 0xc9, 0xd1);
}

pub fn codexColor() theme.Color {
    return if (window.palette.is_light) theme.Color.rgb(0x0e, 0x8a, 0x6c) else theme.Color.rgb(0x4a, 0xd0, 0xa8);
}

pub fn providerColor(p: manager.Provider) theme.Color {
    return switch (p) {
        .claude => claudeColor(),
        .kiro => kiroColor(),
        .codex => codexColor(),
    };
}

fn onListing() void {
    for (window.wins.items) |w| if (!w.dead) w.agent_view.msgSend(void, "setNeedsDisplay:", .{true});
}

pub fn create(w: *Win) objc.Object {
    manager.on_change = onChange;
    manager.on_listing = onListing;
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
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    overlay.registerUndoableTooltip(view, tooltipFor); // `window.windowWillClose` unregisters it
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
    if (manager.entryOfActive(w) != null) return if (c.agent_bar) @max(z(bl.height), notch.minBarHeight()) else 0;
    if (manager.enabled(.claude) or manager.enabled(.kiro) or manager.enabled(.codex)) return @max(z(bl.height), notch.minBarHeight());
    return 0;
}

var last_height: f64 = -1;

fn onChange(w: *Win) void {
    if (w.dead) return;
    @import("agentsinbox.zig").onAgentChange();
    w.agent_view.msgSend(void, "setNeedsDisplay:", .{true});
    notch.refreshCard(w.ns);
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
    /// The usage pill inside the bar (2f-B): its text, and whether the notch leaves this bar.
    usage: [64]u8 = undefined,
    usage_len: usize = 0,
    queue: [48]u8 = undefined,
    queue_len: usize = 0,
    notice: bool = false,
    /// C5 and C8: the extra login's name, with " · borrowed" when claude-multi lists it.
    acct: [48]u8 = undefined,
    acct_len: usize = 0,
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
    const mid = r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
    const pend_mode = e.pending.value(.mode);
    // G1: model, plan usage and context stay on the line; the rest is behind the "..." button.
    const calm = runtime.settings.calm_agent_bar;
    setStr(&f.mode, &f.mode_len, "{s}{s}", .{ control.modeTitle(r.provider, pend_mode orelse mid), if (pend_mode != null or e.busy_job) " · pending" else "" });
    if (!calm) f.input.set(.mode, chipW(f.mode[0..f.mode_len], true), chipW("", false));
    const pend_model = e.pending.value(.model);
    setStr(&f.model, &f.model_len, "{s}{s}", .{ pend_model orelse (r.modelName() orelse "Model"), if (pend_model != null) " · pending" else "" });
    f.input.set(.model, @min(chipW(f.model[0..f.model_len], true), z(220)), chipW("", false));
    if (!calm and (r.effortName() != null or e.pending.value(.effort) != null)) {
        const pe = e.pending.value(.effort);
        setStr(&f.effort, &f.effort_len, "Effort: {s}{s}", .{ pe orelse r.effortName().?, if (pe != null) " · pending" else "" });
        f.input.set(.effort, chipW(f.effort[0..f.effort_len], true), chipW("", false));
    }
    if (e.noticeText(now)) |n| {
        f.notice = true;
        setStr(&f.session, &f.session_len, "{s}", .{n});
    } else if (r.sessionId()) |id| setStr(&f.session, &f.session_len, "{s}", .{id});
    if (f.session_len > 0 and !(calm and !f.notice)) f.input.set(.session, draw.textWidth(f.session[0..f.session_len], z(look.font.caption), .mono) + z(34), z(34));
    if (r.context) |ctx| {
        f.context = ctx;
        const cw = z(look.agent_bar.ctx_bar_x + look.agent_bar.ctx_bar_w + look.agent_bar.ctx_pct_gap + look.agent_bar.ctx_pct_w);
        f.input.set(.context, cw, cw);
    }
    if (manager.accountChipOf(e)) |nm| {
        setStr(&f.acct, &f.acct_len, "{s}{s}", .{ nm, if (manager.entryBorrowed(e)) " \u{b7} borrowed" else "" });
        const aw = draw.textWidth(f.acct[0..f.acct_len], z(look.font.caption), .medium) + z(16);
        f.input.set(.account, aw, aw);
    }
    const btn = z(look.agent_bar.control_h);
    if (r.provider == .claude and !calm) f.input.set(.remote, btn, btn);
    if (r.working) f.input.set(.stop, btn, btn);
    if (calm) f.input.set(.more, btn, btn) else {
        f.input.set(.reload, btn, btn);
        f.input.set(.awake, btn, btn);
    }
    if (!e.pending.isEmpty()) {
        setStr(&f.queue, &f.queue_len, "Queued", .{});
        f.input.set(.queue, draw.textWidth("Queued", z(look.font.caption), .regular) + z(16), z(16));
    }
    if (mergedUsage(r.provider)) {
        const txt = notch.inlineText(&f.usage, manager.slotOfEntry(e));
        f.usage_len = txt.len;
        const wd = notch.inlineWidth(txt);
        f.input.set(.usage, wd, wd);
    }
    f.plan = bl.plan(@max(0, width - (if (mergedUsage(r.provider)) 0 else notch.reserved())), f.input);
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
        if (e.reading()) |rd| {
            drawBar(w, e, b, p);
            if (mergedUsage(rd.provider)) return;
            return notch.paint(b, p, hover_ring);
        }
    }
    drawLaunch(w, b, p);
    notch.paint(b, p, hover_ring);
}

fn chip(x: f64, wd: f64, cy: f64, label: []const u8, sym: [:0]const u8, hot: bool, show_label: bool) void {
    const p = window.palette;
    const r = u.Rect{ .x = x, .y = cy - z(bl.chip_h) / 2, .w = wd, .h = z(bl.chip_h) };
    draw.fillRound(r, z(look.radius.control), p.surface, if (hot) 1 else look.alpha.chip_rest);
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
            .account => {
                const ph = z(look.agent_bar.control_h) - z(6);
                draw.pill(.{ .x = it.x, .y = cy - ph / 2, .w = it.w, .h = ph }, f.acct[0..f.acct_len], z(look.font.caption), p.accent, 0.18, p.accent);
            },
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
                if (frac > 0) draw.fillRound(.{ .x = bx, .y = cy - bh / 2, .w = @max(bh, bw * frac), .h = bh }, bh / 2, meterColor(frac, p), 1);
                // Crossing 85 percent: one 400 ms pulse of a ring round the bar. Not under Reduce Motion.
                if (!overlay.reduceMotion() and e.ctx_pulse_ms > 0) {
                    const t = @as(f64, @floatFromInt(nowMs() - e.ctx_pulse_ms)) / look.agent_bar.pulse_ms;
                    if (t >= 0 and t < 1) draw.strokeRound(.{ .x = bx - z(2), .y = cy - bh / 2 - z(2), .w = bw + z(4), .h = bh + z(4) }, bh / 2 + z(2), p.danger, 1 - @abs(2 * t - 1), look.stroke.emphasis);
                }
                // Whisker ticks at a quarter, a half and three quarters, a point above and below the bar.
                for (A.ctx_ticks) |t| draw.fillRect(.{ .x = bx + @round(bw * t), .y = cy - bh / 2 - z(1), .w = z(look.stroke.hairline), .h = bh + z(2) }, p.text, 0.28);
                var pb: [8]u8 = undefined;
                const pct = std.fmt.bufPrint(&pb, "{d:.0}%", .{frac * 100}) catch "";
                draw.textMid(pct, bx + bw + z(look.agent_bar.ctx_pct_gap), cy, z(look.agent_bar.ctx_pct_w), z(look.font.caption), p.secondary, .regular);
            },
            .remote => iconButton(it.x, it.w, cy, "antenna.radiowaves.left.and.right", hot, r.remote),
            .stop => iconButton(it.x, it.w, cy, "stop.circle", hot, false),
            .reload => iconButton(it.x, it.w, cy, "arrow.clockwise", hot, false),
            .more => iconButton(it.x, it.w, cy, "ellipsis", hot, false),
            .awake => iconButton(it.x, it.w, cy, if (manager.awake_state == .holding) "cup.and.heat.waves" else "cup.and.saucer", hot, manager.awake_state == .holding),
            .gauge => iconButton(it.x, it.w, cy, "gauge.with.dots.needle.33percent", hot, false),
            .meters => {},
            .usage => notch.paintInline(it.x, it.w, cy, manager.slotOfEntry(e), hot, p),
            .queue => {
                const qh = z(look.agent_bar.queue_h);
                const rr = u.Rect{ .x = it.x, .y = cy - qh / 2, .w = it.w, .h = qh };
                draw.strokeRound(rr, z(look.radius.chip), p.accent, look.alpha.line, look.stroke.hairline);
                draw.textMid("Queued", it.x + z(look.agent_bar.queue_pad), cy, it.w, z(look.font.caption), p.accent, .regular);
            },
        }
    }
}

fn chevOf(p: manager.Provider) ll.Kind {
    return switch (p) {
        .claude => .claude_chev,
        .kiro => .kiro_chev,
        .codex => .codex_chev,
    };
}

fn provOf(k: ll.Kind) ?manager.Provider {
    return switch (k) {
        .claude, .claude_chev => .claude,
        .kiro, .kiro_chev => .kiro,
        .codex, .codex_chev => .codex,
        else => null,
    };
}

/// What the strip shows for the active tab: the plan and the texts of the folder pill and the Continue chip.
const LaunchFrame = struct {
    plan: ll.Plan,
    folder: [160]u8 = undefined,
    folder_len: usize = 0,
    cont_title: [140]u8 = undefined,
    cont_len: usize = 0,
    cont: ?history.Summary = null,
};

fn chipMainW(p: manager.Provider) f64 {
    return z(look.agent_bar.label_x) + draw.textWidth(control.providerName(p), z(look.font.label), .medium) + z(look.agent_bar.launch_pad_r);
}

/// The newest chat in the tab's folder among the agents that are offered and installed.
fn continueTarget(folder: []const u8) ?history.Summary {
    var best: ?history.Summary = null;
    for (launch_providers) |pv| {
        if (!manager.enabled(pv) or !manager.installed(pv)) continue;
        const s = history.latestIn(manager.storePtr(), manager.sessions(), pv, folder) orelse continue;
        if (best == null or s.updated > best.?.updated) best = s;
    }
    return best;
}

fn launchFrame(w: *Win, width: f64) LaunchFrame {
    var f = LaunchFrame{ .plan = .{} };
    var in = ll.Input{ .chev = z(look.agent_bar.launch_chev_w) };
    if (manager.enabled(.claude)) in.claude = chipMainW(.claude);
    if (manager.enabled(.kiro)) in.kiro = chipMainW(.kiro);
    if (manager.enabled(.codex)) in.codex = chipMainW(.codex);
    const cwd = w.model.activeCwd(w.model.active);
    if (cwd) |folder| if (folder.len > 0) {
        manager.ensureListing(600);
        var branch: []const u8 = "";
        if (runtime.settings.tab_git) {
            gitwatch.touch(folder, false);
            if (gitwatch.lookup(folder)) |g| branch = g.branch;
        }
        const base = std.fs.path.basename(folder);
        const joined: ?[]const u8 = if (branch.len > 0) (std.fmt.bufPrint(&f.folder, "{s} \u{b7} {s}", .{ base, branch }) catch null) else null;
        if (joined) |t| {
            f.folder_len = t.len;
        } else {
            f.folder_len = @min(base.len, f.folder.len);
            @memcpy(f.folder[0..f.folder_len], base[0..f.folder_len]);
        }
        in.folder = z(look.agent_bar.folder_pad) * 2 + z(look.agent_bar.folder_glyph) + z(look.space.xs) + draw.textWidth(f.folder[0..f.folder_len], z(look.font.caption), .regular);
        f.cont = continueTarget(folder);
        if (f.cont) |c| {
            const title = history.displayTitle(manager.storePtr(), c);
            const t = std.fmt.bufPrint(&f.cont_title, "Continue: {s}", .{title}) catch f.cont_title[0..0];
            f.cont_len = t.len;
            in.cont = @min(z(look.agent_bar.cont_pad) * 2 + z(look.font.caption) + z(look.space.xs) + draw.textWidth(t, z(look.font.caption), .medium), z(look.agent_bar.cont_max));
            in.cont_min = z(look.agent_bar.cont_min);
        }
    };
    f.plan = ll.plan(@max(0, width - notch.reserved()), in);
    return f;
}

const launch_providers = [_]manager.Provider{ .claude, .kiro, .codex };

fn launchHot(k: ll.Kind) bool {
    return hover_launch != null and hover_launch.? == k;
}

fn drawLaunch(w: *Win, b: u.Rect, p: theme.Palette) void {
    const c = &runtime.settings;
    const cy = @floor(b.h / 2);
    const ch = z(look.agent_bar.control_h);
    if (c.agent_launch == .menu) {
        const r = u.Rect{ .x = z(bl.pad), .y = cy - ch / 2, .w = z(look.agent_bar.launch_menu_w), .h = ch };
        const hot = hover_launch != null;
        draw.fillRound(r, z(look.radius.control), p.surface, if (hot) 1 else look.alpha.chip_rest);
        draw.strokeRound(r, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
        draw.symbolAt("terminal", r.x + z(look.agent_bar.mark_x), r.y + r.h / 2, z(look.font.caption), look.weight.medium, p.secondary, 1);
        draw.textMid("Start agent", r.x + z(28), r.y + r.h / 2, r.w - z(44), z(look.font.label), p.text, .regular);
        draw.symbolAt("chevron.up", r.x + r.w - z(12), r.y + r.h / 2, z(look.font.caption - 1), look.weight.medium, p.tertiary, 1);
        return;
    }
    const f = launchFrame(w, b.w);
    for (f.plan.items[0..f.plan.n]) |it| {
        switch (it.kind) {
            .claude, .kiro, .codex => {
                const prov = provOf(it.kind).?;
                const cv = f.plan.find(chevOf(prov)).?;
                const whole = u.Rect{ .x = it.x, .y = cy - ch / 2, .w = it.w + cv.w, .h = ch };
                const ok = manager.installed(prov);
                draw.fillRound(whole, z(look.radius.control), p.surface, look.alpha.chip_rest);
                if (launchHot(it.kind)) draw.fillRound(.{ .x = it.x, .y = whole.y, .w = it.w, .h = ch }, z(look.radius.control), p.surface_hover, look.alpha.tool_hover);
                if (launchHot(chevOf(prov))) draw.fillRound(.{ .x = cv.x, .y = whole.y, .w = cv.w, .h = ch }, z(look.radius.control), p.surface_hover, look.alpha.tool_hover);
                draw.strokeRound(whole, z(look.radius.control), p.text, look.alpha.border, look.stroke.hairline);
                draw.fillRect(.{ .x = cv.x, .y = whole.y + z(look.space.sm), .w = look.stroke.hairline, .h = ch - 2 * z(look.space.sm) }, p.text, look.alpha.border);
                draw.providerMark(prov, it.x + z(look.agent_bar.mark_x), cy, z(look.agent_bar.mark), if (ok) p.text else p.tertiary, providerColor(prov));
                draw.textMid(control.providerName(prov), it.x + z(look.agent_bar.label_x), cy, it.w - z(look.agent_bar.label_x), z(look.font.label), if (ok) p.text else p.tertiary, .medium);
                draw.symbolAt("chevron.down", cv.x + cv.w / 2, cy, z(look.font.caption - 2), look.weight.medium, p.tertiary, 1);
            },
            .claude_chev, .kiro_chev, .codex_chev => {},
            .folder => {
                const r = u.Rect{ .x = it.x, .y = cy - ch / 2, .w = it.w, .h = ch };
                draw.fillRound(r, ch / 2, p.text, look.alpha.pill_rest);
                draw.symbolAt("folder", r.x + z(look.agent_bar.folder_pad) + z(look.agent_bar.folder_glyph) / 2, cy, z(look.font.caption), look.weight.regular, p.tertiary, 1);
                const tx = r.x + z(look.agent_bar.folder_pad) + z(look.agent_bar.folder_glyph) + z(look.space.xs);
                draw.textMid(f.folder[0..f.folder_len], tx, cy, r.x + r.w - tx - z(look.agent_bar.folder_pad), z(look.font.caption), p.secondary, .regular);
            },
            .cont => {
                const r = u.Rect{ .x = it.x, .y = cy - ch / 2, .w = it.w, .h = ch };
                draw.fillRound(r, z(look.radius.control), p.accent, if (launchHot(.cont)) look.alpha.selected_focused else look.alpha.group_wash);
                draw.strokeRound(r, z(look.radius.control), p.accent, look.alpha.line, look.stroke.hairline);
                draw.symbolAt("arrow.uturn.forward", r.x + z(look.agent_bar.cont_pad) + z(look.font.caption) / 2, cy, z(look.font.caption), look.weight.medium, p.accent, 1);
                const tx = r.x + z(look.agent_bar.cont_pad) + z(look.font.caption) + z(look.space.xs);
                draw.textMid(f.cont_title[0..f.cont_len], tx, cy, r.x + r.w - tx - z(look.agent_bar.cont_pad), z(look.font.caption), p.accent, .medium);
            },
        }
    }
}

// Mouse

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn launchAt(w: *Win, b: u.Rect, p: u.Point) ?ll.Kind {
    if (runtime.settings.agent_launch == .menu) {
        const ch = z(look.agent_bar.control_h);
        const r = u.Rect{ .x = z(bl.pad), .y = @floor(b.h / 2) - ch / 2, .w = z(look.agent_bar.launch_menu_w), .h = ch };
        return if (p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h) .claude else null;
    }
    const f = launchFrame(w, b.w);
    return f.plan.kindAt(p.x);
}

/// The usage pill sits inside this agent's bar (the Settings option, and the agent shows a meter), so the notch leaves it.
fn mergedUsage(prov: manager.Provider) bool {
    return runtime.settings.agent_bar_merged and manager.meterShown(prov);
}

/// The active tab's bar is an agent bar with the merged usage.
fn mergedActive(w: *Win) bool {
    const e = manager.entryOfActive(w) orelse return false;
    const r = e.reading() orelse return false;
    return mergedUsage(r.provider);
}

/// The ring of the notch under `p`; none on an agent bar that carries its usage inline (the notch is not drawn there).
fn ringAtBar(w: *Win, b: u.Rect, p: u.Point) ?manager.Slot {
    if (mergedActive(w)) return null;
    return notch.ringAt(b, p.x, p.y);
}

fn partAt(w: *Win, e: *manager.Entry, b: u.Rect, x: f64) ?Part {
    var f: Frame = undefined;
    build(w, e, b.w, &f);
    return f.plan.partAt(x);
}

fn sameRing(a: ?manager.Slot, b: ?manager.Slot) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.?.p == b.?.p and a.?.a == b.?.a;
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pointOf(self, ev);
    var changed = false;
    // On an agent's bar with the merged usage the card hangs from the pill next to the model chip.
    var pill: ?u.Rect = null;
    var ring: ?manager.Slot = null;
    if (manager.entryOfActive(w)) |e| if (e.reading()) |rd| if (mergedUsage(rd.provider)) {
        var f: Frame = undefined;
        build(w, e, b.w, &f);
        if (f.plan.find(.usage)) |it| if (p.x >= it.x and p.x < it.x + it.w) {
            ring = manager.slotOfEntry(e);
            pill = .{ .x = it.x, .y = @floor(b.h / 2) - z(look.agent_bar.control_h) / 2, .w = it.w, .h = z(look.agent_bar.control_h) };
        };
    };
    if (pill == null and !mergedActive(w)) ring = notch.ringAt(b, p.x, p.y);
    if (!sameRing(ring, hover_ring)) {
        hover_ring = ring;
        changed = true;
        if (pill) |r| notch.hoverInline(u.obj(self), w.ns, ring.?, r) else notch.hoverRing(u.obj(self), w.ns, ring);
    } else if (ring != null) {
        if (pill) |r| notch.hoverInline(u.obj(self), w.ns, ring.?, r) else notch.hoverRing(u.obj(self), w.ns, ring);
    }
    if (manager.entryOfActive(w)) |e| {
        const part = partAt(w, e, b, p.x);
        changed = part != hover_part;
        hover_part = part;
        hover_launch = null;
    } else {
        const l = launchAt(w, b, p);
        changed = l != hover_launch;
        hover_launch = l;
        hover_part = null;
    }
    if (changed) u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winOf(self)) |w| notch.leave(w.ns);
    hover_ring = null;
    hover_part = null;
    hover_launch = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pointOf(self, ev);
    // A click on a ring asks for a fresh reading (Kiro: at most every 15 minutes). It never opens Settings.
    if (ringAtBar(w, b, p)) |slot| return manager.requestUsageFor(slot);
    if (manager.entryOfActive(w)) |e| {
        var f: Frame = undefined;
        build(w, e, b.w, &f);
        const part = f.plan.partAt(p.x) orelse return;
        const it = f.plan.find(part).?;
        return barClick(w, e, part, .{ .x = it.x, .y = b.h }, self);
    }
    const kind = launchAt(w, b, p) orelse return;
    if (runtime.settings.agent_launch == .menu) return launchMenu(w, self, .{ .x = z(bl.pad), .y = 0 });
    menu_win = w;
    const option = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 19) != 0;
    const f = launchFrame(w, b.w);
    switch (kind) {
        .claude, .kiro, .codex => {
            const prov = provOf(kind).?;
            if (!manager.installed(prov)) return notInstalled(w, prov);
            // Option-click continues the last chat of this folder, when there is one.
            if (option) if (lastIn(w, prov)) |last| return manager.launchResume(w, last);
            manager.launch(w, prov);
        },
        .claude_chev, .kiro_chev, .codex_chev => {
            const prov = provOf(kind).?;
            if (!manager.installed(prov)) return notInstalled(w, prov);
            const cv = f.plan.find(kind).?;
            chevronMenu(w, self, prov, .{ .x = cv.x, .y = b.h });
        },
        .cont => if (f.cont) |c| manager.launchResume(w, c),
        .folder => {},
    }
}

fn notInstalled(w: *Win, prov: manager.Provider) void {
    overlay.alert(w.ns, "Not installed", switch (prov) {
        .claude => "Claude Code was not found. Install it from its website, then open a new tab.",
        .kiro => "Kiro CLI was not found. Install it from its website, then open a new tab.",
        .codex => "Codex CLI was not found. Install it from its website, then open a new tab.",
    });
}

/// The newest chat of `prov` in the active tab's folder.
fn lastIn(w: *Win, prov: manager.Provider) ?history.Summary {
    const folder = w.model.activeCwd(w.model.active) orelse return null;
    return history.latestIn(manager.storePtr(), manager.sessions(), prov, folder);
}

// The chevron menu of an agent chip: a new chat, the last one of this folder, or a pick from History.
const T_LAUNCH: i64 = 6000;

fn chevronMenu(w: *Win, view_u: u.Id, prov: manager.Provider, at: u.Point) void {
    var tb: [160]u8 = undefined;
    const last = lastIn(w, prov);
    const cont_title: []const u8 = if (last) |l| (std.fmt.bufPrint(&tb, "Continue last in this folder: {s}", .{history.displayTitle(manager.storePtr(), l)}) catch "Continue last in this folder") else "Continue last in this folder";
    const base = T_LAUNCH + @as(i64, @intFromEnum(prov)) * 10;
    const cwd = w.model.activeCwd(w.model.active);
    const trustable = if (cwd) |c| trustflow.needsTrust(prov, c) else false;
    const items = [_]overlay.Item{
        .{ .title = "New session", .tag = base },
        .{ .title = cont_title, .tag = base + 1, .enabled = last != null },
        .{ .title = "Pick from History", .tag = base + 2 },
        .{ .rule = true },
        .{ .title = "Trust this folder\u{2026}", .tag = base + 3, .enabled = trustable },
    };
    popUp(w, u.obj(view_u), at, &items);
}

fn launchPicked(w: *Win, code: i64) void {
    const prov: manager.Provider = @enumFromInt(@as(u2, @intCast(@divTrunc(code, 10))));
    switch (@mod(code, 10)) {
        0 => manager.launch(w, prov),
        1 => if (lastIn(w, prov)) |l| manager.launchResume(w, l),
        3 => if (w.model.activeCwd(w.model.active)) |c| trustflow.trustFolder(w.ns, prov, c, null),
        else => history_ui.openFor(w, prov),
    }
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
    var items: [3]overlay.Item = undefined;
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
            } else if (r.provider == .codex) {
                // Codex lists its models itself: `/model` opens its own picker.
                items[0] = .{ .title = "Choose in the CLI", .tag = T_MORE_MODELS };
                n = 1;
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
            if (r.provider == .codex) {
                items[0] = .{ .title = "Choose in the CLI", .tag = T_MORE_MODELS };
                return popUp(w, view, at, items[0..1]);
            }
            for (levels, 0..) |l, i| items[i] = .{ .title = l, .tag = T_EFFORT + @as(i64, @intCast(i)), .checked = if (r.effortName()) |cur| std.mem.eql(u8, cur, l) else false };
            popUp(w, view, at, items[0..levels.len]);
        },
        .more => moreMenu(w, view, at, e, r),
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
        .account => accountMenu(w, view, at, e),
        .gauge, .meters => {},
        .usage => manager.requestUsageFor(manager.slotOfEntry(e)), // a click asks for a fresh reading; the card opens on hover
        .queue => {
            var items: [1]overlay.Item = .{.{ .title = "Picks wait until the turn ends", .enabled = false }};
            popUp(w, view, at, &items);
        },
    }
}

// The snippets file (model/snippets.zig) is edited from Settings; the agent bar has no snippets control.

/// Opens the snippets file in a MeowTerm tab. A missing file is created with a short explanation first.
pub fn openSnippetsFile(w: *Win) void {
    var pb: [600]u8 = undefined;
    const path = paths.snippetsFile(&pb) orelse return;
    if (!fsutil.exists(path)) {
        paths.makeParents(path);
        if (!paths.writeAll(path, snippets.template)) return overlay.alert(w.ns, "Could not create the file", "MeowTerm could not write the snippets file.");
    }
    @import("files.zig").openFile(w, path, true, true);
}

/// Config values of the Stay Awake menu rows, in order; the rule has none.
pub const awake_names = [_][]const u8{ "agents", "always", "1h", "4h", "", "off" };

/// The reference design's `StayAwakeModes.items`: the four modes with the current one checked and a running timer's time left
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

const T_ACCT_MOVE: i64 = 5100;
const T_ACCT_SWITCH: i64 = 5130;

/// The name chip opens "Continue this chat with another account" and "Switch account for this tab" (settings account-move and account-switch).
fn accountMenu(w: *Win, view: objc.Object, at: u.Point, e: *manager.Entry) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    var items: std.ArrayList(overlay.Item) = .empty;
    acctmenu.append(arena.allocator(), &items, w, e.tab, T_ACCT_MOVE, T_ACCT_SWITCH, .agentbar) catch return;
    if (items.items.len == 0) return;
    menu_win = w;
    popUp(w, view, at, items.items);
}

const T_MORE: i64 = 5050;

/// G1: what the one-line bar leaves out. Mode, effort and stay awake open their own lists; the others act at once.
fn moreMenu(w: *Win, view: objc.Object, at: u.Point, e: *manager.Entry, r: anytype) void {
    var modes: [8]overlay.Item = undefined;
    const mlist = control.modes(r.provider);
    const cur = r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
    for (mlist, 0..) |m, i| modes[i] = .{ .title = m.title, .tag = T_MODE + @as(i64, @intCast(i)), .checked = std.mem.eql(u8, m.id, cur) };
    var efforts: [8]overlay.Item = undefined;
    const levels = control.effortLevels(r.provider);
    for (levels, 0..) |l, i| efforts[i] = .{ .title = l, .tag = T_EFFORT + @as(i64, @intCast(i)), .checked = if (r.effortName()) |c| std.mem.eql(u8, c, l) else false };
    var awake: [6]overlay.Item = undefined;
    var tb: [2][48]u8 = undefined;
    awakeItems(&awake, &tb, T_AWAKE);
    var items: [8]overlay.Item = undefined;
    var n: usize = 0;
    items[n] = .{ .title = "Mode", .glyph = "slider.horizontal.3", .children = modes[0..mlist.len] };
    n += 1;
    if (r.provider != .codex and levels.len > 0) {
        items[n] = .{ .title = "Effort", .glyph = "dial.medium", .children = efforts[0..levels.len] };
        n += 1;
    }
    items[n] = .{ .rule = true };
    n += 1;
    items[n] = .{ .title = "Copy session id", .glyph = "doc.on.doc", .tag = T_MORE, .enabled = r.sessionId() != null };
    n += 1;
    if (r.provider == .claude) {
        items[n] = .{ .title = "Remote Control", .glyph = "antenna.radiowaves.left.and.right", .tag = T_MORE + 1, .checked = r.remote };
        n += 1;
    }
    items[n] = .{ .title = "Reload the agent", .glyph = "arrow.clockwise", .key = "\u{2318}R", .tag = T_MORE + 2 };
    n += 1;
    items[n] = .{ .title = "Stay Awake", .glyph = "cup.and.saucer", .children = &awake };
    n += 1;
    _ = e;
    popUp(w, view, at, items[0..n]);
}

fn menuPicked(_: ?*anyopaque, tag: i64) void {
    const w = menu_win orelse return;
    if (w.dead) return;
    if (tag >= T_MORE and tag < T_MORE + 10) {
        const e = manager.entryOfActive(w) orelse return;
        switch (tag - T_MORE) {
            0 => manager.copyResume(e),
            1 => manager.toggleRemote(e),
            2 => manager.reload(e),
            else => {},
        }
        return;
    }
    if (tag >= T_ACCT_MOVE and tag < T_LAUNCH) {
        const e = manager.entryOfActive(w) orelse return;
        _ = acctmenu.pick(w, e.tab, tag, T_ACCT_MOVE, T_ACCT_SWITCH);
        return;
    }
    if (tag >= T_LAUNCH) return launchPicked(w, tag - T_LAUNCH);
    if (tag >= T_PROVIDER and tag < T_MODE) return manager.launch(w, @enumFromInt(@as(u2, @intCast(tag - T_PROVIDER))));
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
var ctx_tip: [120]u8 = undefined;

/// "Context 78% · 156k of 200k tokens"; the token counts only when the CLI's files give them (Claude does).
fn contextTip(e: *manager.Entry) []const u8 {
    const r = e.reading() orelse return "How full the context is";
    const frac = r.context orelse return "How full the context is";
    if (r.ctx_window == 0) return std.fmt.bufPrint(&ctx_tip, "Context {d:.0}% full", .{frac * 100}) catch "";
    return std.fmt.bufPrint(&ctx_tip, "Context {d:.0}% · {d}k of {d}k tokens", .{ frac * 100, r.ctx_used / 1000, r.ctx_window / 1000 }) catch "";
}

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (ringAtBar(w, b, p) != null) return null; // the ring has its own card
    if (manager.entryOfActive(w)) |e| {
        const part = partAt(w, e, b, p.x) orelse return null;
        return switch (part) {
            .mode => "Mode",
            .model => "Model",
            .effort => "Effort",
            .session => "Copy the command that resumes this session",
            .context => contextTip(e),
            .remote => "Remote Control",
            .stop => "Stop (⌘.)",
            .reload => "Reload the agent (⌘R)",
            .awake => manager.awakeLine(&awake_tip),
            .gauge, .meters, .usage => null,
            .more => "Mode, effort, session id, remote control, reload, stay awake",
            .account => if (manager.entryBorrowed(e)) multi.rules else "The Claude login this tab runs under",
            .queue => "Picks made while the agent works run when the turn ends",
        };
    }
    const kind = launchAt(w, b, p) orelse return null;
    if (runtime.settings.agent_launch == .menu) return "Start an agent in this terminal";
    return switch (kind) {
        .claude, .kiro, .codex => if (manager.installed(provOf(kind).?)) "Start a new chat here. Option-click continues the last one in this folder." else "Not installed",
        .claude_chev, .kiro_chev, .codex_chev => "New session, continue the last one, or pick from History",
        .folder => w.model.activeCwd(w.model.active),
        .cont => "Resume the newest chat of this folder",
    };
}

/// ⌘H: the history panel opens under the clock in the title row (ui/historyui.zig).
pub fn openHistory(w: *Win) void {
    history_ui.toggle(w);
}
