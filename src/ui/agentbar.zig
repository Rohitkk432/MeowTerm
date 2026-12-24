//! The strip under a terminal. While an agent runs in it: its model and mode, how full its context is, Stop and the actions menu. Else
//! a button for each agent that can start here, and the folder's branch. `agent-bar-size` gives it 36 points, 44, or 28 with words
//! only. Its height does not change when an agent starts, so the terminal keeps its size. Layout is pure (agent/bar_layout.zig); every
//! click ends in agent/manager.zig, which types into the CLI only when the screen allows it.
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
const titlerow = @import("titlerow.zig");
const focus = @import("focus.zig");
const keys = @import("keys.zig");
const a11y = @import("a11y.zig");
const sidebar = @import("sidebar.zig");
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
const history = @import("../model/history.zig");
const gitwatch = @import("../agent/gitwatch.zig");
const snippets = @import("../model/snippets.zig");
const paths = @import("../app/paths.zig");
const agent_state = @import("../agent/state.zig");
const Win = window.Win;
const Part = bl.Part;

var view_class: ?objc.Class = null;
var hover_part: ?Part = null;
/// The window whose bar the pointer is on.
var hover_win: ?*Win = null;
const A = look.agent_bar;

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

/// Provider marks: Claude's orange and Kiro's grey, each darkened on a light theme to stay readable.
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

pub fn create(w: *Win) objc.Object {
    manager.on_change = onChange;
    a11y.registerPress("agentbar:", axPress);
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTAgentBar", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "acceptsFirstResponder", acceptsFirstResponder },
            .{ "resignFirstResponder", resignFirstResponder },
            .{ "keyDown:", keyDown },
            .{ "isAccessibilityElement", a11y.yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", axLabel },
            .{ "accessibilityChildren", axChildren },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = A.height }});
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

/// The strip's height for the active tab: the bar, the start buttons, or nothing.
pub fn heightFor(w: *Win) f64 {
    const shown = if (manager.entryOfActive(w) != null) runtime.settings.agent_bar else manager.enabled(.claude) or manager.enabled(.kiro) or manager.enabled(.codex);
    if (!shown) return 0;
    return z(switch (runtime.settings.agent_bar_size) {
        .slim => A.height,
        .text => A.text_h,
        .roomy => A.roomy_h,
    });
}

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

// The frame: what each part says and where it is

const Frame = struct {
    plan: bl.Plan = .{},
    model: [96]u8 = undefined,
    mode: [48]u8 = undefined,
    notice: [96]u8 = undefined,
    acct: [48]u8 = undefined,
    branch: [96]u8 = undefined,
    len: [5]usize = @splat(0),

    fn bufOf(f: *Frame, p: Part) ?struct { b: []u8, len: *usize } {
        return switch (p) {
            .model => .{ .b = &f.model, .len = &f.len[0] },
            .mode => .{ .b = &f.mode, .len = &f.len[1] },
            .notice => .{ .b = &f.notice, .len = &f.len[2] },
            .account => .{ .b = &f.acct, .len = &f.len[3] },
            .branch => .{ .b = &f.branch, .len = &f.len[4] },
            else => null,
        };
    }

    fn set(f: *Frame, p: Part, comptime fmt: []const u8, args: anytype) []const u8 {
        const t = f.bufOf(p).?;
        const s = std.fmt.bufPrint(t.b, fmt, args) catch t.b[0..0];
        t.len.* = s.len;
        return s;
    }

    /// The words of a part. The buttons have a fixed one.
    fn text(f: *Frame, p: Part) []const u8 {
        if (f.bufOf(p)) |t| return t.b[0..t.len.*];
        return switch (p) {
            .claude => "Start Claude",
            .kiro => "Start Kiro",
            .codex => "Start Codex",
            .start => "Start agent",
            .queue => "Queued",
            .context => "Context",
            else => "",
        };
    }
};

fn wordsOnly() bool {
    return runtime.settings.agent_bar_size == .text;
}

fn fontSize() f64 {
    return z(if (wordsOnly()) look.font.caption else look.font.body - 1);
}

fn hasLogo(p: Part) bool {
    return provOf(p) != null and !wordsOnly();
}

/// A chip opens a menu when it has the small arrow.
fn hasArrow(p: Part) bool {
    return (p == .model or p == .mode or p == .start) and !wordsOnly();
}

fn chipW(label: []const u8, p: Part) f64 {
    var w = z(A.chip_pad) * 2 + @ceil(draw.textWidth(label, fontSize(), .regular));
    if (hasLogo(p)) w += z(A.mark + 6);
    if (hasArrow(p)) w += z(A.chip_gap + A.chip_chev);
    return w;
}

fn frame(w: *Win, width: f64, f: *Frame) void {
    f.* = .{};
    var in = bl.Input{};
    if (agentOf(w)) |e| {
        const r = e.reading().?;
        const pend_mode = e.pending.value(.mode);
        const mode = control.modeTitle(r.provider, pend_mode orelse modeOf(r));
        // "Auto" and "Plan" alone do not say what they are.
        in.set(.mode, chipW(f.set(.mode, "{s}{s}{s}", .{ mode, if (std.mem.indexOfScalar(u8, mode, ' ') == null) " mode" else "", if (pend_mode != null or e.busy_job) " \u{b7} pending" else "" }), .mode));
        const pend_model = e.pending.value(.model);
        var mb: [64]u8 = undefined;
        in.set(.model, @min(z(220), chipW(f.set(.model, "{s}{s}", .{ bl.friendlyModel(&mb, pend_model orelse (r.modelName() orelse "Model")), if (pend_model != null) " \u{b7} pending" else "" }), .model)));
        if (e.noticeText(fsutil.now())) |n| in.set(.notice, chipW(f.set(.notice, "{s}", .{n}), .notice));
        if (r.context != null) {
            in.context_short = z(A.ctx_bar_w + A.ctx_pct_gap + A.ctx_pct_w);
            in.set(.context, in.context_short + @ceil(draw.textWidth("Context", z(look.font.caption), .regular)) + z(A.chip_gap));
        }
        if (manager.accountChipOf(e)) |nm| in.set(.account, chipW(f.set(.account, "{s}{s}", .{ nm, if (manager.entryBorrowed(e)) " \u{b7} borrowed" else "" }), .account));
        if (!e.pending.isEmpty()) in.set(.queue, chipW("Queued", .queue));
        if (!wordsOnly()) {
            if (r.working) in.set(.stop, z(A.button));
            in.set(.more, z(A.button));
        }
    } else {
        if (runtime.settings.agent_launch == .menu) in.set(.start, chipW("Start agent", .start)) else for ([_]Part{ .claude, .kiro, .codex }) |p| {
            if (manager.enabled(provOf(p).?)) in.set(p, chipW(f.text(p), p));
        }
        if (runtime.settings.tab_git) if (w.model.activeCwd(w.model.active)) |cwd| {
            gitwatch.on_change = sidebar.onGitChange;
            gitwatch.touch(cwd, false);
            if (gitwatch.lookup(cwd)) |g| if (g.branch.len > 0) in.set(.branch, @min(z(220), chipW(f.set(.branch, "{s}", .{g.branch}), .branch) + z(A.chip_icon + A.chip_gap)));
        };
    }
    f.plan = bl.plan(width, in, z(A.gap), z(A.pad), z(A.pad_right));
}

/// The entry of the open tab's agent, once something was read from it.
fn agentOf(w: *Win) ?*manager.Entry {
    const e = manager.entryOfActive(w) orelse return null;
    return if (e.reading() != null) e else null;
}

fn modeOf(r: *const agent_state.Reading) []const u8 {
    return r.modeId() orelse (if (r.provider == .claude) "default" else "vibe");
}

fn provOf(p: Part) ?manager.Provider {
    return switch (p) {
        .claude => .claude,
        .kiro => .kiro,
        .codex => .codex,
        else => null,
    };
}

/// What can be pressed. The meter can stand under the keyboard to be read, and does nothing.
fn pressable(p: Part) bool {
    return switch (p) {
        .context, .notice, .queue, .branch => false,
        else => true,
    };
}

fn boxOf(it: bl.Placed, b: u.Rect) u.Rect {
    const h = z(if (it.part == .stop or it.part == .more) A.button else A.control_h);
    // A whole point: a half point blurs one-pixel strokes on a 1x display.
    return .{ .x = it.x, .y = @floor((b.h - h) / 2), .w = it.w, .h = h };
}

// Drawing

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = window.palette;
    draw.fillRect(b, p.background, 1);
    draw.fillRect(.{ .x = 0, .y = 0, .w = b.w, .h = look.stroke.hairline }, p.text, look.alpha.border);
    var f: Frame = undefined;
    frame(w, b.w, &f);
    const e = agentOf(w);
    for (f.plan.items[0..f.plan.n], 0..) |it, i| {
        const r = boxOf(it, b);
        const cy = r.y + r.h / 2;
        const hot = pressable(it.part) and hover_win == w and hover_part != null and hover_part.? == it.part;
        if (hot) draw.fillRound(r, z(A.chip_radius), p.surface_hover, 1);
        const fg = if (hot) p.text else p.secondary;
        switch (it.part) {
            .stop, .more => draw.symbolAt(if (it.part == .stop) "stop.circle" else "ellipsis", r.x + r.w / 2, cy, z(look.font.body), look.weight.regular, fg, 1),
            .context => drawContext(e.?, r, f.plan.short, p),
            else => {
                var x = r.x + z(A.chip_pad);
                var right = r.x + r.w - z(A.chip_pad);
                const ready = if (provOf(it.part)) |prov| manager.installed(prov) else true;
                if (hasLogo(it.part)) {
                    const prov = provOf(it.part).?;
                    draw.providerMark(prov, x + z(A.mark) / 2, cy, z(A.mark), if (ready) p.text else p.tertiary, providerColor(prov));
                    x += z(A.mark + 6);
                }
                if (it.part == .branch) {
                    draw.symbolAt("arrow.triangle.branch", x + z(A.chip_icon) / 2, cy, z(look.font.caption), look.weight.regular, p.tertiary, 1);
                    x += z(A.chip_icon + A.chip_gap);
                }
                if (hasArrow(it.part)) {
                    right -= z(A.chip_chev);
                    draw.symbolAt("chevron.down", right + z(A.chip_chev) / 2, cy, z(look.font.caption - 3), look.weight.medium, p.tertiary, 1);
                    right -= z(A.chip_gap);
                }
                draw.textMid(f.text(it.part), x, cy, right - x + 1, fontSize(), switch (it.part) {
                    .notice, .queue, .account => p.accent,
                    .mode => if (wordsOnly() and !hot) p.tertiary else fg,
                    .branch => p.tertiary,
                    else => if (ready) fg else p.tertiary,
                }, .regular);
            },
        }
        // The meter has no padding of its own, so its ring stands off.
        const off: f64 = if (it.part == .context) -z(4) else 1;
        if (w.agent_kbd) |k| if (@min(k, f.plan.n - 1) == i) draw.focusRing(.{ .x = r.x + off, .y = r.y + 1, .w = r.w - 2 * off, .h = r.h - 2 }, z(A.chip_radius) - 1, p);
    }
}

/// The word, a bar and the percent. Crossing 85 percent makes one 400 ms pulse round the bar, not under Reduce Motion.
fn drawContext(e: *manager.Entry, r: u.Rect, short: bool, p: theme.Palette) void {
    const frac = std.math.clamp(e.reading().?.context orelse return, 0, 1);
    const cy = r.y + r.h / 2;
    const fs = z(look.font.caption);
    var x = r.x;
    if (!short) {
        const tw = @ceil(draw.textWidth("Context", fs, .regular));
        draw.textMid("Context", x, cy, tw + 1, fs, p.tertiary, .regular);
        x += tw + z(A.chip_gap);
    }
    const bw = z(A.ctx_bar_w);
    const bh = z(A.ctx_bar_h);
    const m = u.Rect{ .x = x, .y = cy - bh / 2, .w = bw, .h = bh };
    draw.fillCapsule(m, p.text, 0.14);
    if (frac > 0) draw.fillCapsule(.{ .x = m.x, .y = m.y, .w = @max(bh, bw * frac), .h = bh }, meterColor(frac, p), 1);
    if (!overlay.reduceMotion() and e.ctx_pulse_ms > 0) {
        const t = @as(f64, @floatFromInt(nowMs() - e.ctx_pulse_ms)) / A.pulse_ms;
        if (t >= 0 and t < 1) draw.strokeRound(.{ .x = m.x - z(2), .y = m.y - z(2), .w = bw + z(4), .h = bh + z(4) }, bh / 2 + z(2), p.danger, 1 - @abs(2 * t - 1), look.stroke.emphasis);
    }
    var pb: [8]u8 = undefined;
    draw.textMid(std.fmt.bufPrint(&pb, "{d:.0}%", .{frac * 100}) catch "", x + bw + z(A.ctx_pct_gap), cy, z(A.ctx_pct_w), fs, p.secondary, .regular);
}

// Mouse

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn placedAt(w: *Win, b: u.Rect, x: f64) ?bl.Placed {
    var f: Frame = undefined;
    frame(w, b.w, &f);
    return f.plan.items[f.plan.at(x) orelse return null];
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const it = placedAt(w, u.obj(self).getProperty(u.Rect, "bounds"), pointOf(self, ev).x);
    const part: ?Part = if (it) |x| x.part else null;
    if (part == hover_part and hover_win == w) return;
    hover_part = part;
    hover_win = w;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hover_part = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const it = placedAt(w, u.obj(self).getProperty(u.Rect, "bounds"), pointOf(self, ev).x) orelse return;
    const option = u.obj(ev).getProperty(u64, "modifierFlags") & keys.MOD_ALT != 0;
    press(w, it, option);
}

/// The menu with everything: the agent's actions anywhere on its bar, the ways to start on a start button.
fn rightMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, ev);
    fullMenu(w, placedAt(w, u.obj(self).getProperty(u.Rect, "bounds"), p.x), p.x);
}

fn fullMenu(w: *Win, it: ?bl.Placed, x: f64) void {
    if (agentOf(w)) |e| return moreMenu(w, x, e.reading().?);
    if (it) |i| if (provOf(i.part)) |prov| if (manager.installed(prov)) startMenu(w, prov, i.x) else notInstalled(w, prov);
}

/// A click on a part, or Space on it. Option starts an agent with the last chat of this folder, when there is one.
fn press(w: *Win, it: bl.Placed, option: bool) void {
    if (provOf(it.part)) |prov| {
        if (!manager.installed(prov)) return notInstalled(w, prov);
        if (option) if (lastIn(w, prov)) |last| return manager.launchResume(w, last);
        return manager.launch(w, prov);
    }
    if (it.part == .start) return launchMenu(w, it.x);
    if (agentOf(w)) |e| barClick(w, e, it);
}

// Keyboard

/// The keyboard goes to the first control. False when there is no bar to go to.
pub fn focusBar(w: *Win) bool {
    if (w.agent_height == 0) return false;
    w.agent_kbd = 0;
    focus.sidebar(w.agent_view);
    redraw(w);
    return true;
}

fn redraw(w: *Win) void {
    w.agent_view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn acceptsFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    const w = winOf(self) orelse return false;
    return w.agent_kbd != null;
}

fn resignFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    if (winOf(self)) |w| {
        w.agent_kbd = null;
        redraw(w);
    }
    return true;
}

/// Tab, Shift-Tab, Left and Right walk the bar; past its ends the keyboard goes to the terminal or back to the title row. Space and
/// Return press, Shift-F10 opens the full menu, Escape goes to the terminal.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    var f: Frame = undefined;
    frame(w, u.obj(self).getProperty(u.Rect, "bounds").w, &f);
    if (f.plan.n == 0) return window.focusPane(w);
    const at = @min(w.agent_kbd orelse return, f.plan.n - 1);
    const shift = u.obj(ev).getProperty(u64, "modifierFlags") & keys.MOD_SHIFT != 0;
    const code = u.obj(ev).msgSend(u16, "keyCode", .{});
    switch (code) {
        53 => window.focusPane(w),
        48, 123, 124 => {
            const back = code == 123 or (code == 48 and shift);
            if (back and at == 0) return if (code == 48) titlerow.focusRow(w, true);
            if (!back and at + 1 == f.plan.n) return if (code == 48) window.focusPane(w);
            w.agent_kbd = if (back) at - 1 else at + 1;
            redraw(w);
        },
        36, 49, 76 => {
            press(w, f.plan.items[at], false);
            // An agent started: typing goes to it.
            if (provOf(f.plan.items[at].part)) |prov| if (manager.installed(prov)) window.focusPane(w);
        },
        109 => if (shift) fullMenu(w, f.plan.items[at], f.plan.items[at].x),
        else => {},
    }
}

// VoiceOver

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Agent bar").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const w = winOf(self) orelse return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    var f: Frame = undefined;
    frame(w, b.w, &f);
    var specs: [@typeInfo(Part).@"enum".field_names.len]a11y.Spec = undefined;
    var labels: [specs.len][140]u8 = undefined;
    var idents: [specs.len][40]u8 = undefined;
    for (f.plan.items[0..f.plan.n], 0..) |it, i| {
        const words = f.text(it.part);
        specs[i] = .{
            .role = if (pressable(it.part)) a11y.roles.button else a11y.roles.text,
            .label = switch (it.part) {
                .model => std.fmt.bufPrint(&labels[i], "Model, {s}", .{words}) catch words,
                .mode => std.fmt.bufPrint(&labels[i], "Mode, {s}", .{words}) catch words,
                .account => std.fmt.bufPrint(&labels[i], "Login, {s}", .{words}) catch words,
                .branch => std.fmt.bufPrint(&labels[i], "Branch, {s}", .{words}) catch words,
                .context => std.fmt.bufPrint(&labels[i], "Context, {d:.0} percent", .{(agentOf(w).?.reading().?.context orelse 0) * 100}) catch words,
                .stop => "Stop agent (\u{2318}.)",
                .more => "Agent actions",
                else => words,
            },
            .rect = boxOf(it, b),
            .ident = std.fmt.bufPrint(&idents[i], "agentbar:{d}:{s}", .{ w.uid, @tagName(it.part) }) catch "",
        };
    }
    return a11y.elements(u.obj(self), specs[0..f.plan.n]);
}

fn axPress(rest: []const u8) void {
    var it = std.mem.splitScalar(u8, rest, ':');
    const w = window.byUid(std.fmt.parseInt(u64, it.next() orelse return, 10) catch return) orelse return;
    const part = std.meta.stringToEnum(Part, it.next() orelse return) orelse return;
    var f: Frame = undefined;
    frame(w, w.agent_view.getProperty(u.Rect, "bounds").w, &f);
    press(w, f.plan.find(part) orelse return, false);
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

// The menu of a start button (a right click on it): a new chat, the last one of this folder, or a pick from History.
const T_LAUNCH: i64 = 6000;

fn startMenu(w: *Win, prov: manager.Provider, x: f64) void {
    var tb: [160]u8 = undefined;
    const last = lastIn(w, prov);
    const cont_title: []const u8 = if (last) |l| (std.fmt.bufPrint(&tb, "Continue last in this folder: {s}", .{history.displayTitle(manager.storePtr(), l)}) catch "Continue last in this folder") else "Continue last in this folder";
    const base = T_LAUNCH + @as(i64, @backingInt(prov)) * 10;
    const cwd = w.model.activeCwd(w.model.active);
    const trustable = if (cwd) |c| trustflow.needsTrust(prov, c) else false;
    const items = [_]overlay.Item{
        .{ .title = "New session", .tag = base },
        .{ .title = cont_title, .tag = base + 1, .enabled = last != null },
        .{ .title = "Pick from History", .tag = base + 2 },
        .{ .rule = true },
        .{ .title = "Trust this folder\u{2026}", .tag = base + 3, .enabled = trustable },
    };
    popUp(w, x, &items);
}

fn launchPicked(w: *Win, code: i64) void {
    const prov: manager.Provider = @fromBackingInt(@intCast(@as(u2, @intCast(@divTrunc(code, 10)))));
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

fn launchMenu(w: *Win, x: f64) void {
    var items: [3]overlay.Item = undefined;
    var n: usize = 0;
    for ([_]manager.Provider{ .claude, .kiro, .codex }) |p| {
        if (!manager.enabled(p)) continue;
        items[n] = .{ .title = control.providerName(p), .tag = T_PROVIDER + @as(i64, @backingInt(p)), .enabled = manager.installed(p) };
        n += 1;
    }
    popUp(w, x, items[0..n]);
}

fn modeItems(r: *const agent_state.Reading, out: *[8]overlay.Item) []const overlay.Item {
    const list = control.modes(r.provider);
    for (list, 0..) |m, i| out[i] = .{ .title = m.title, .tag = T_MODE + @as(i64, @intCast(i)), .checked = std.mem.eql(u8, m.id, modeOf(r)) };
    return out[0..list.len];
}

fn barClick(w: *Win, e: *manager.Entry, it: bl.Placed) void {
    const r = e.reading() orelse return;
    // Menus open above the bar: their bottom edge sits on the strip's top.
    switch (it.part) {
        .mode => {
            var items: [8]overlay.Item = undefined;
            popUp(w, it.x, modeItems(r, &items));
        },
        .model => modelMenu(w, it.x, r),
        .more => moreMenu(w, it.x, r),
        .stop => manager.stop(e),
        .account => accountMenu(w, it.x, e),
        else => {},
    }
}

/// The models, under a heading with the id the CLI reports.
fn modelMenu(w: *Win, x: f64, r: *const agent_state.Reading) void {
    var items: [64]overlay.Item = undefined;
    var n: usize = 0;
    if (r.modelName()) |id| {
        items[n] = .{ .title = id, .header = true, .enabled = false };
        n += 1;
    }
    // Codex lists its models itself: `/model` opens its own picker.
    const list: []const control.ModelEntry = switch (r.provider) {
        .claude => &manager.claude_models,
        .kiro => manager.kiroModels(),
        .codex => &.{},
    };
    for (list[0..@min(list.len, 58)], 0..) |m, i| {
        items[n] = .{ .title = m.name, .key = m.rate orelse "", .tag = T_MODEL + @as(i64, @intCast(i)), .checked = control.sameModel(r.modelName(), m.id, m.name) };
        n += 1;
    }
    if (r.provider == .claude) {
        items[n] = .{ .rule = true };
        items[n + 1] = .{ .title = "More models\u{2026}", .tag = T_MORE_MODELS };
        n += 2;
    } else if (list.len == 0) {
        items[n] = .{ .title = "Choose in the CLI", .tag = T_MORE_MODELS };
        n += 1;
    }
    popUp(w, x, items[0..n]);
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
    const titles = [_][]const u8{ "While agents work", "Always", "For 1 hour", "For 4 hours" };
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
    out[5] = .{ .title = "Off", .tag = tag_base + 5, .enabled = cur != .off };
}

/// Opens a menu over the bar at `x`, so that it ends at the bar's top.
fn popUp(w: *Win, x: f64, items: []const overlay.Item) void {
    // The heights of ui/overlay_layout.zig: a row, a row with a note, a heading, a rule.
    var h: f64 = 10;
    for (items) |it| h += if (it.rule) 11 else if (it.header) 22 else if (it.note.len > 0) 42 else 28;
    menu_win = w;
    overlay.showMenu(w.ns, w.agent_view, .{ .x = x, .y = -look.z(@min(480, h)) - 2 }, items, null, menuPicked);
}

const T_ACCT_MOVE: i64 = 5100;
const T_ACCT_SWITCH: i64 = 5130;

/// The name chip opens "Continue this chat with another account" and "Switch account for this tab" (settings account-move and account-switch).
fn accountMenu(w: *Win, x: f64, e: *manager.Entry) void {
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    var items: std.ArrayList(overlay.Item) = .empty;
    acctmenu.append(arena.allocator(), &items, w, e.tab, T_ACCT_MOVE, T_ACCT_SWITCH, .agentbar) catch return;
    if (items.items.len == 0) return;
    popUp(w, x, items.items);
}

const T_MORE: i64 = 5050;

/// "Agent actions": what the bar has no room for. Mode, effort and stay awake open their own lists; the others act at once.
fn moreMenu(w: *Win, x: f64, r: *const agent_state.Reading) void {
    var modes: [8]overlay.Item = undefined;
    var efforts: [8]overlay.Item = undefined;
    const levels = control.effortLevels(r.provider);
    for (levels, 0..) |l, i| efforts[i] = .{ .title = l, .tag = T_EFFORT + @as(i64, @intCast(i)), .checked = if (r.effortName()) |c| std.mem.eql(u8, c, l) else false };
    var awake: [6]overlay.Item = undefined;
    var tb: [2][48]u8 = undefined;
    awakeItems(&awake, &tb, T_AWAKE);
    var items: [9]overlay.Item = undefined;
    var n: usize = 0;
    items[n] = .{ .title = "Mode", .glyph = "slider.horizontal.3", .children = modeItems(r, &modes) };
    n += 1;
    if (r.provider != .codex and levels.len > 0) {
        items[n] = .{ .title = "Effort", .glyph = "dial.medium", .children = efforts[0..levels.len] };
        n += 1;
    }
    if (wordsOnly() and r.working) {
        items[n] = .{ .title = "Stop", .glyph = "stop.circle", .key = "\u{2318}.", .tag = T_MORE + 3 };
        n += 1;
    }
    items[n] = .{ .rule = true };
    n += 1;
    items[n] = .{ .title = "Copy resume command", .glyph = "doc.on.doc", .tag = T_MORE, .enabled = r.sessionId() != null };
    n += 1;
    if (r.provider == .claude) {
        items[n] = .{ .title = "Remote control", .glyph = "antenna.radiowaves.left.and.right", .tag = T_MORE + 1, .checked = r.remote };
        n += 1;
    }
    items[n] = .{ .title = "Reload the agent", .glyph = "arrow.clockwise", .key = "\u{2318}R", .tag = T_MORE + 2 };
    n += 1;
    items[n] = .{ .title = "Keep Mac awake", .glyph = "cup.and.saucer", .children = &awake };
    n += 1;
    popUp(w, x, items[0..n]);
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
            3 => manager.stop(e),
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
    if (tag >= T_PROVIDER and tag < T_MODE) return manager.launch(w, @fromBackingInt(@intCast(@as(u2, @intCast(tag - T_PROVIDER)))));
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

var model_tip: [120]u8 = undefined;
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
    const it = placedAt(w, u.obj(self).getProperty(u.Rect, "bounds"), p.x) orelse return null;
    if (provOf(it.part)) |prov| return if (manager.installed(prov)) "Start a new chat here. Option-click continues the last one in this folder; right-click for more." else "Not installed";
    if (it.part == .start) return "Start an agent in this terminal";
    if (it.part == .branch) return w.model.activeCwd(w.model.active);
    const e = agentOf(w) orelse return null;
    return switch (it.part) {
        .mode => "Mode",
        .model => std.fmt.bufPrint(&model_tip, "Model: {s}", .{e.reading().?.modelName() orelse "not known yet"}) catch "Model",
        .context => contextTip(e),
        .stop => "Stop agent (\u{2318}.)",
        .more => "Agent actions",
        .account => if (manager.entryBorrowed(e)) multi.rules else "The Claude login this tab runs under",
        .queue => "Picks made while the agent works run when the turn ends",
        else => null,
    };
}

/// ⌘H: the history panel opens under the clock in the title row (ui/historyui.zig).
pub fn openHistory(w: *Win) void {
    history_ui.toggle(w);
}
