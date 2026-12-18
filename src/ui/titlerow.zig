//! The 40 point title row across the top of a window (M1, after the reference design's WorkspaceView title row): the
//! traffic lights sit at its left, `plus` (New Tab) and the cog (Settings) at its right. Empty space
//! drags the window, and a double click on it zooms the window (M4). Sizes are in look.zig and the
//! button arithmetic in geometry.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const geometry = @import("geometry.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const commands = @import("commands.zig");
const settings = @import("settings.zig");
const accountui = @import("accountui.zig");
const overlay = @import("overlay.zig");
const agentbar = @import("agentbar.zig");
const agents = @import("../agent/manager.zig");
const tabstrip = @import("tabstrip.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const history_ui = @import("historyui.zig");
const boardui = @import("boardui.zig");
const notifications = @import("notifications.zig");
const agentsinbox = @import("agentsinbox.zig");
const groups = @import("../model/agentgroups.zig");
const rowanim = @import("rowanim.zig");
const statusbar = @import("statusbar.zig");
const keymode = @import("keymode.zig");
const sidebar = @import("sidebar.zig");
const sysmon = @import("../app/sysmon.zig");
const sysrate = @import("../app/sysrate.zig");
const title_layout = @import("title_layout.zig");
const remote = @import("../ipc/remote.zig");
const remoteui = @import("remoteui.zig");
const calmrow = @import("../model/calmrow.zig");
const gitwatch = @import("../agent/gitwatch.zig");

const Win = window.Win;

var view_class: ?objc.Class = null;

pub const State = struct { hover: ?geometry.TitleButton = null, strip: tabstrip.State = .{} };

pub fn create(w: *Win, width: f64) objc.Object {
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTTitleRow", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "mouseDownCanMoveWindow", canMove },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "scrollWheel:", scrollWheel },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = width, .h = geometry.titleRowH() }});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 8)}); // grows with the window, stays at the top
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
    if (w.dead) return null;
    geometry.setFullScreen(w.fullscreen);
    return w;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

// Dragging is done by hand in mouseDown, so the buttons can take clicks.
fn canMove(_: u.Id, _: u.Sel) callconv(.c) bool {
    return false;
}

/// The sidebar shows the + while it is expanded.
pub fn plusInSidebar(w: *const Win) bool {
    return runtime.settings.vertical_tabs and w.sidebar_visible and !w.collapsed;
}

/// Right-click on a + button: New Tab and New Board.
pub fn plusMenu(w: *Win, view: objc.Object, p: u.Point) void {
    // C6: "New Claude Tab as..." lists your own login and each account claude-multi knows (setting new-claude-as).
    const accts = agents.multiAccounts();
    const n = @min(accts.len, as_names.len);
    var kids: [as_names.len + 1]overlay.Item = undefined;
    var items: [3]overlay.Item = .{ .{ .title = "New Tab", .tag = T_NEW_TAB }, .{ .title = "New Board", .tag = T_NEW_BOARD }, undefined };
    var count: usize = 2;
    if (runtime.settings.new_claude_as and runtime.settings.claude_multi and agents.multiBin() != null and n > 0 and agents.enabled(.claude)) {
        kids[0] = .{ .title = "My own login", .tag = T_AS };
        for (accts[0..n], 0..) |*a, i| {
            const nm = a.nameText();
            @memcpy(as_names[i][0..nm.len], nm);
            as_len[i] = @intCast(nm.len);
            kids[i + 1] = .{ .title = as_names[i][0..nm.len], .tag = T_AS + 1 + @as(i64, @intCast(i)) };
        }
        items[2] = .{ .title = "New Claude Tab as\u{2026}", .children = kids[0 .. n + 1] };
        count = 3;
    }
    overlay.showMenu(w.ns, view, p, items[0..count], w, menuPicked);
}

const T_AS: i64 = 200;
var as_names: [8][24]u8 = undefined;
var as_len: [8]u8 = @splat(0);

pub fn redraw(w: *Win) void {
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    statusbar.redraw(w);
}

/// The folder's name, between the cog and the Stay Awake button (the reference design draws it after the cog, 12 pt secondary, cut in
/// the middle, `layoutPriority(-1)`: it gives way to the buttons and the strip). Null when nothing fits.
const Label = struct { r: u.Rect, name: []const u8, path: []const u8 };

/// T1 applies with vertical tabs only: the top-strip layout keeps its folder label and buttons (R4-7).
pub fn calmOn() bool {
    return runtime.settings.calm_title and runtime.settings.vertical_tabs;
}

/// Resize mode shows its hint in the title row (calm title) or in the status bar (when on); else it must not start.
pub fn hintVisible() bool {
    return calmOn() or statusbar.height() > 0;
}

/// The least room the centre draws in (name or folder); below it nothing is drawn.
const min_room: f64 = 60;

/// Works the row out for this window and width: the strip's width, then the room the name gets, and tells the
/// geometry both, so every button's place is right for the draw, the clicks and the tooltips that follow.
pub fn sync(w: *Win, width: f64, h: f64) ?Label {
    geometry.setFullScreen(w.fullscreen);
    geometry.setPlusInSidebar(plusInSidebar(w));
    setLabels(w, width);
    var span: f64 = 0;
    if (!runtime.settings.vertical_tabs) {
        const d = tabstrip.compute(w, width);
        span = (if (d.strip.name > 0) d.strip.name + z(look.strip.gap) else 0) + d.strip.visible + (if (d.strip.overflows) z(look.strip.gap + look.strip.overflow) else 0);
    }
    geometry.setTitleLayout(span, 0);
    if (calmOn()) return null; // T1: the centred title replaces the folder name
    const path = w.model.folder orelse runtime.defaultFolder() orelse return null;
    const name = std.fs.path.basename(path);
    if (name.len == 0) return null;
    const room = geometry.labelRoom(width);
    const avail = room.right - room.left;
    if (avail < z(40)) return null;
    const tw = @min(draw.textWidth(name, z(look.font.label), .regular) + 2, avail);
    geometry.setTitleLayout(span, tw);
    return .{ .r = .{ .x = room.right - tw, .y = (h - z(look.font.label + 5)) / 2, .w = tw, .h = z(look.font.label + 5) }, .name = name, .path = path };
}

const z = look.z;

const label_awake = "Awake";
const label_history = "History";
var chip_buf: [32]u8 = undefined;

fn isWide(width: f64) bool {
    return width >= z(look.title_row.label_min_w);
}

/// The width of a labelled button: its padding, symbol, gap and text.
fn labelledW(text: []const u8) f64 {
    return 2 * z(look.title_row.label_pad) + z(look.title_row.symbol) + z(look.title_row.label_gap) + draw.textWidth(text, z(look.font.label), .regular);
}

/// "2 working · 1 needs you" across all windows while the row is wide, "2 · 1" when it is not; a zero part is left out
/// and the chip is empty when no agent runs.
fn chipText(width: f64) []const u8 {
    if (runtime.settings.status_bar) return ""; // the status bar carries the counts
    return groups.statusText(&chip_buf, agents.census(), !isWide(width));
}

/// The chip is amber while an agent needs you, teal while agents only work.
fn chipColor(pal: theme.Palette) theme.Color {
    return if (agents.census().needs_you > 0) pal.warning else pal.accent;
}

// A short pulse on the chip when a new agent starts to need you: three soft beats, then it stops by itself. Frames come
// from one chain of timers that ends when the pulse ends; a window under Reduce Motion gets no pulse.
const pulse_ms: i64 = 900;
var pulse_start: i64 = 0;
var pulse_ticking = false;

fn nowMs() i64 {
    return u.nowMs();
}

/// An agent began to need the person: pulse the chip.
pub fn pulseChip() void {
    if (overlay.reduceMotion()) return;
    pulse_start = nowMs();
    if (pulse_ticking) return;
    pulse_ticking = true;
    u.onMainAfter(83, null, pulseTick);
}

fn pulseTick(_: ?*anyopaque) callconv(.c) void {
    for (window.wins.items) |w| if (!w.dead) redraw(w);
    if (nowMs() - pulse_start < pulse_ms) return u.onMainAfter(83, null, pulseTick);
    pulse_ticking = false;
}

/// 1 when idle; dips and returns while the pulse runs.
fn pulseFactor() f64 {
    if (!pulse_ticking) return 1;
    const el = nowMs() - pulse_start;
    return if (el >= pulse_ms) 1 else rowanim.pulseAlpha(el, 150, 0.3);
}

/// Tells the geometry how wide the labelled buttons and the waiting chip are at this window width.
fn setLabels(w: *Win, width: f64) void {
    const wide = isWide(width);
    _ = w;
    geometry.setCalmTitle(calmOn());
    const chip = chipText(width);
    const cw = if (chip.len > 0) @max(z(look.title_row.chip_h), draw.textWidth(chip, z(look.font.caption), .medium) + 2 * z(look.title_row.chip_pad)) else 0;
    geometry.setTitleLabels(if (wide) labelledW(label_awake) else 0, if (wide) labelledW(label_history) else 0, cw);
    geometry.setBell(runtime.settings.notify_history);
    geometry.setAccountChips(agents.chipCount());
    geometry.setPhoneChip(remote.chipNow().on);
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.backdrop, 1);
    const lab = sync(w, b.w, b.h);
    // R7: the tabs sit in the row when the Settings switch "Vertical tabs" is off.
    if (!runtime.settings.vertical_tabs) tabstrip.drawStrip(w, b);
    if (calmOn()) drawCentre(w, b, pal);
    if (lab) |l| draw.textCut(l.name, .middle, l.r.x, l.r.y + l.r.h / 2, l.r.w, z(look.font.label), pal.secondary);
    const size = look.z(look.title_row.button);
    const top = (b.h - size) / 2;
    inline for (.{ geometry.TitleButton.new_tab, geometry.TitleButton.settings, geometry.TitleButton.history, geometry.TitleButton.awake, geometry.TitleButton.bell, geometry.TitleButton.more }) |btn| {
        const x = geometry.titleButtonX(b.w, btn);
        const hot = w.title_state.hover != null and w.title_state.hover.? == btn;
        // the reference design: the clock stays in the hover look while History is open.
        const open = (btn == .history and history_ui.isOpen(w)) or (btn == .bell and notifications.isOpen(w));
        // Hover fill is `Theme.surface`, whole (NewTabButton, SettingsButton, HistoryButton, StayAwakeButton).
        const bw = geometry.titleButtonW(btn);
        // The bell has no width while "Keep history" is off.
        const shown = !(btn == .new_tab and plusInSidebar(w)) and bw > 0;
        // Stay Awake holding, or sleep off with the lid closed: a teal tint behind the button, under the hover fill.
        const holding = btn == .awake and (agents.awake_state == .holding or agents.lid_closed);
        if (holding) draw.fillRound(.{ .x = x, .y = top, .w = bw, .h = size }, look.z(look.radius.control), pal.accent, look.alpha.selected_focused);
        if (shown and (hot or open)) draw.fillRound(.{ .x = x, .y = top, .w = bw, .h = size }, look.z(look.radius.control), pal.surface, 1);
        const name: [:0]const u8 = switch (btn) {
            .new_tab => "plus",
            .settings => "gearshape",
            .history => "clock",
            .awake => if (holding) "cup.and.heat.waves" else "cup.and.saucer",
            .waiting => "",
            .bell => "bell",
            .more => "ellipsis",
            .chip0, .chip1, .chip2, .phone => "",
        };
        // The cup is faint while off, secondary while it holds, the text colour on hover (StayAwakeButton.swift:27).
        const tint = if (holding) pal.accent else if (btn == .awake and !hot) pal.tertiary else if (hot or open) pal.text else pal.secondary;
        const labelled = bw > size;
        const sym_cx = if (labelled) x + z(look.title_row.label_pad) + z(look.title_row.symbol) / 2 else x + size / 2;
        if (shown) draw.symbolAt(name, sym_cx, top + size / 2, look.z(look.title_row.symbol), look.weight.medium, tint, 1);
        if (labelled) draw.textMid(if (btn == .awake) label_awake else label_history, x + z(look.title_row.label_pad + look.title_row.symbol + look.title_row.label_gap), top + size / 2, bw, z(look.font.label), tint, .regular);
        // Paused for the battery: the warning point at the top trailing corner, 6 wide, 3 in.
        if (btn == .awake and agents.awake_state == .paused) draw.fillDot(x + size - z(6), top + z(6), z(6), pal.warning);
        // Events nobody has seen yet: a teal point on the bell's top trailing corner.
        if (btn == .bell and shown and notifications.unseen() > 0) draw.fillDot(x + size - z(7), top + z(7), z(look.notifications.dot), pal.accent);
    }
    // One chip per agent that is on, left of the cog: its logo and a dot for its sign-in state.
    // R6-1 #1: not in the calm title, where the width is 0 (no hit area); the "..." menu offers the accounts there.
    for (0..agents.chipCount()) |i| {
        if (geometry.titleButtonW(.chip0) == 0) break;
        const prov = agents.chipProvider(i) orelse break;
        const btn: geometry.TitleButton = switch (i) {
            0 => .chip0,
            1 => .chip1,
            else => .chip2,
        };
        const x = geometry.titleButtonX(b.w, btn);
        const hot = w.title_state.hover != null and w.title_state.hover.? == btn;
        if (hot) draw.fillRound(.{ .x = x, .y = top, .w = size, .h = size }, look.z(look.radius.control), pal.surface, 1);
        draw.providerMark(prov, x + size / 2, top + size / 2, look.z(look.title_row.symbol), if (hot) pal.text else pal.secondary, agentbar.providerColor(prov));
        const dot_col = switch (agents.authOf(prov).status) {
            .signed_in => pal.success,
            .signed_out => pal.tertiary,
            else => pal.warning,
        };
        draw.fillDot(x + size - z(6), top + size - z(6), z(8), pal.backdrop);
        draw.fillDot(x + size - z(6), top + size - z(6), z(6), dot_col);
    }
    // The phone remote: a phone glyph with a dot (amber: setup, grey: ready, green: connected, red: error) and the count.
    if (geometry.titleButtonW(.phone) > 0) {
        const cn = remote.chipNow();
        const x = geometry.titleButtonX(b.w, .phone);
        const hot = w.title_state.hover != null and w.title_state.hover.? == .phone;
        if (hot) draw.fillRound(.{ .x = x, .y = top, .w = size, .h = size }, look.z(look.radius.control), pal.surface, 1);
        draw.symbolAt("iphone", x + size / 2, top + size / 2, look.z(look.title_row.symbol), look.weight.medium, if (hot) pal.text else pal.secondary, 1);
        // Off: a hollow ring instead of a dot (nothing is listening).
        if (cn.state == .off) {
            draw.strokeDot(x + size - z(6), top + size - z(6), z(6), remoteui.colorOf(cn.state, pal), 1, 1.2);
        } else {
            draw.fillDot(x + size - z(6), top + size - z(6), z(8), pal.backdrop);
            draw.fillDot(x + size - z(6), top + size - z(6), z(6), remoteui.colorOf(cn.state, pal));
        }
        if (cn.state == .connected and cn.count > 0) {
            var nb: [8]u8 = undefined;
            const t = std.fmt.bufPrint(&nb, "{d}", .{cn.count}) catch "";
            draw.textMid(t, x + size - z(5), top + z(7), z(10), z(look.font.caption - 2), pal.success, .bold);
        }
    }
    // Agents waiting for you: an amber chip left of Stay Awake. A click jumps to the one that has waited longest.
    const cw = geometry.titleButtonW(.waiting);
    if (cw > 0) {
        const hot = w.title_state.hover != null and w.title_state.hover.? == .waiting;
        const ch = z(look.title_row.chip_h);
        const r = u.Rect{ .x = geometry.titleButtonX(b.w, .waiting), .y = (b.h - ch) / 2, .w = cw, .h = ch };
        const col = chipColor(pal);
        const pf = pulseFactor();
        draw.pill(r, chipText(b.w), z(look.font.caption), col, (if (hot or pf < 1) look.alpha.needs_pill * 2 else look.alpha.needs_pill) * pf, col);
    }
}

/// UI fix 5: one line. The session name starts at the terminal card's left edge; the folder (and branch) sits at the right end of
/// the free room in the secondary grey. The name is cut with an ellipsis before it reaches the folder or the buttons. While resize
/// mode runs, its hint takes the folder's place (the bottom status bar that used to carry it is off by default).
fn drawCentre(w: *Win, b: u.Rect, pal: theme.Palette) void {
    const side = w.split.getProperty(u.Rect, "frame").x + w.column.getProperty(u.Rect, "frame").x;
    const left = @max(side + z(look.space.sm), geometry.rowInsetX() + z(look.title_row.button) + z(look.space.lg));
    // The room ends at the leftmost thing of the right-hand cluster: the account chips (width 0 in the calm title), the cog, bell, waiting chip, "..." and the buttons after them.
    var right = title_layout.clusterLeft(b.w, &.{
        .{ geometry.titleButtonX(b.w, .chip0), geometry.titleButtonW(.chip0) },
        .{ geometry.titleButtonX(b.w, .phone), geometry.titleButtonW(.phone) },
        .{ geometry.titleButtonX(b.w, .settings), geometry.titleButtonW(.settings) },
        .{ geometry.titleButtonX(b.w, .bell), geometry.titleButtonW(.bell) },
        .{ geometry.titleButtonX(b.w, .waiting), geometry.titleButtonW(.waiting) },
        .{ geometry.titleButtonX(b.w, .more), geometry.titleButtonW(.more) },
        .{ geometry.titleButtonX(b.w, .awake), geometry.titleButtonW(.awake) },
        .{ geometry.titleButtonX(b.w, .history), geometry.titleButtonW(.history) },
    });
    right -= z(look.space.lg);
    // With the sidebar hidden and no status bar, CPU and memory sit at the right end of this row (same sample as the sidebar's).
    if (sidebar.monInTitle(w)) {
        var lb: [40]u8 = undefined;
        const rd = sysmon.latest();
        const t = sysrate.badgeText(&lb, rd.cpu, rd.mem_used);
        const tw = draw.textWidth(t, z(look.font.label), .digits) + 2;
        if (t.len > 0 and right - tw - left >= z(min_room) + z(look.space.lg)) {
            draw.textMid(t, right - tw, b.h / 2, tw, z(look.font.label), pal.secondary, .digits);
            right -= tw + z(look.space.lg);
        }
    }
    // R6-1 #6: a narrow row still shows the name, cut with an ellipsis; `plan` drops the folder first.
    if (right - left < z(look.space.xl)) return;
    const fs = z(look.font.body);
    const cy = b.h / 2;
    var sub_buf: [160]u8 = undefined;
    var sub: []const u8 = "";
    if (w.model.activeCwd(w.model.active)) |cwd| {
        const proj = std.fs.path.basename(cwd);
        gitwatch.touch(cwd, false);
        if (gitwatch.on_change == null) gitwatch.on_change = sidebar.onGitChange;
        const branch = if (gitwatch.lookup(cwd)) |g| g.branch else "";
        sub = calmrow.subline(&sub_buf, proj, null, .none, branch);
    }
    var hint = keymode.label(w);
    if (hint) |m| {
        // A narrow row gets the short hint instead of a clipped one.
        if (draw.pillWidth(m, z(look.font.label), z(look.status_bar.block_pad)) > (right - left) * 0.7) hint = keymode.label_short;
    }
    const title = w.model.displayTitle(w.model.active);
    const sfs = z(look.font.label);
    const hint_w = if (hint) |m| draw.pillWidth(m, sfs, z(look.status_bar.block_pad)) else 0;
    const name_nat: f64 = if (title.len > 0) draw.textWidth(title, fs, .rounded_semibold) + 2 else 0;
    const plan = if (hint != null) title_layout.planHint(left, right, z(look.space.xl), name_nat, hint_w) else title_layout.plan(left, right, z(look.space.xl), z(min_room), name_nat, if (sub.len > 0) draw.textWidth(sub, sfs, .regular) + 2 else 0);
    if (title.len > 0 and plan.name_w > 0) draw.textMid(title, left, cy, plan.name_w, fs, pal.text, .rounded_semibold);
    if (plan.folder_w <= 0) return;
    if (hint) |m| {
        const bh = z(look.status_bar.block_h);
        draw.pill(.{ .x = plan.folder_x, .y = cy - bh / 2, .w = plan.folder_w, .h = bh }, m, sfs, pal.accent, look.alpha.needs_pill * 2, pal.accent);
    } else draw.textMid(sub, plan.folder_x, cy, plan.folder_w, sfs, pal.secondary, .regular);
}

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    _ = sync(w, width, u.obj(self).getProperty(u.Rect, "bounds").h);
    if (geometry.titleButtonAt(width, p.x, p.y)) |btn| {
        switch (btn) {
            .new_tab => commands.newTab(w),
            .settings => settings.show(null),
            .history => agentbar.openHistory(w),
            .awake => awakeMenu(w, u.obj(self), p),
            .waiting => agentsinbox.toggle(w),
            .bell => notifications.toggle(w),
            .more => moreMenu(w, u.obj(self), p),
            .chip0 => if (agents.chipProvider(0)) |pv| accountui.show(w, pv),
            .chip1 => if (agents.chipProvider(1)) |pv| accountui.show(w, pv),
            .chip2 => if (agents.chipProvider(2)) |pv| accountui.show(w, pv),
            .phone => remoteui.show(w),
        }
        return;
    }
    const clicks = u.obj(event).getProperty(i64, "clickCount");
    if (!runtime.settings.vertical_tabs) {
        const b = u.obj(self).getProperty(u.Rect, "bounds");
        if (tabstrip.down(w, p, b.h, b.w, clicks)) return;
    }
    // Empty space: a double click zooms the window, a press drags it.
    if (clicks >= 2) {
        w.ns.msgSend(void, "performZoom:", .{@as(?*anyopaque, null)});
    } else {
        w.ns.msgSend(void, "performWindowDragWithEvent:", .{event});
    }
}

fn mouseDragged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    _ = tabstrip.dragged(w, pointOf(self, event), b.h, b.w);
}

fn mouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    _ = tabstrip.up(w, pointOf(self, event), b.h, b.w);
}

const T_NEW_TAB = 1;
const T_SETTINGS = 3;
const T_BELL = 4;
const T_ACCOUNT = 300;
const T_PHONE = 400;
const T_NEW_BOARD = 2;
const T_AWAKE = 100;
const T_LID_OPEN = 110;
const T_LID_CLOSED = 111;

/// T1: the "..." button holds what the row no longer shows: Settings, the bell, and one entry per agent account.
fn moreMenu(w: *Win, view: objc.Object, p: u.Point) void {
    var items: [7]overlay.Item = undefined;
    var n: usize = 0;
    items[n] = .{ .title = "Settings", .glyph = "gearshape", .key = "\u{2318},", .tag = T_SETTINGS };
    n += 1;
    if (runtime.settings.notify_history) {
        items[n] = .{ .title = "Notifications", .glyph = "bell", .tag = T_BELL };
        n += 1;
    }
    for (0..agents.chipCount()) |i| {
        const prov = agents.chipProvider(i) orelse break;
        items[n] = .{ .title = switch (prov) {
            .claude => "Claude account",
            .kiro => "Kiro account",
            .codex => "Codex account",
        }, .glyph = "person.crop.circle", .tag = T_ACCOUNT + @as(i64, @backingInt(prov)) };
        n += 1;
    }
    if (remote.chipNow().on) {
        items[n] = .{ .title = "Phone remote", .glyph = "iphone", .tag = T_PHONE };
        n += 1;
    }
    overlay.showMenu(w.ns, view, p, items[0..n], w, menuPicked);
}

/// A click on the cup: stay awake while the lid is open (Stay Awake, as ⌥⌘A does), or with it closed too
/// (`pmset -a disablesleep`, behind the system's password prompt). Right-click still picks the Stay Awake mode.
fn awakeMenu(w: *Win, view: objc.Object, p: u.Point) void {
    const items = [_]overlay.Item{
        .{ .title = "Lid Open", .key = "⌥⌘A", .tag = T_LID_OPEN, .checked = agents.awakeMode() != .off },
        .{ .title = "Lid Closed", .key = "sudo", .tag = T_LID_CLOSED, .checked = agents.lid_closed },
    };
    overlay.showMenu(w.ns, view, p, &items, w, menuPicked);
}

fn menuPicked(ctx: ?*anyopaque, tag: i64) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    switch (tag) {
        T_NEW_TAB => commands.newTab(w),
        T_SETTINGS => settings.show(null),
        T_BELL => notifications.toggle(w),
        T_PHONE => remoteui.show(w),
        T_ACCOUNT...T_ACCOUNT + 2 => accountui.show(w, @fromBackingInt(@intCast(@as(u2, @intCast(tag - T_ACCOUNT))))),
        T_NEW_BOARD => boardui.newBoard(w),
        T_AS => _ = agents.startInNewTab(w, .claude, null, null) catch {},
        T_AS + 1...T_AS + 8 => {
            const i: usize = @intCast(tag - T_AS - 1);
            _ = agents.openAccountTab(w, as_names[i][0..as_len[i]], false, false);
        },
        T_AWAKE...T_AWAKE + 5 => {
            const i: usize = @intCast(tag - T_AWAKE);
            if (agentbar.awake_names[i].len > 0) settings.commit("agent-stay-awake", agentbar.awake_names[i]);
        },
        T_LID_OPEN => agents.cycleAwake(),
        T_LID_CLOSED => agents.toggleLidClosed(),
        else => {},
    }
}

fn rightMouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    _ = sync(w, b.w, b.h);
    if (geometry.titleButtonAt(b.w, p.x, p.y)) |btn| switch (btn) {
        // the reference design: right-click the plus for New Tab and New Board, the cup for its modes.
        .new_tab => {
            return plusMenu(w, u.obj(self), p);
        },
        .awake => {
            var items: [6]overlay.Item = undefined;
            var tb: [2][48]u8 = undefined;
            agentbar.awakeItems(&items, &tb, T_AWAKE);
            return overlay.showMenu(w.ns, u.obj(self), p, &items, w, menuPicked);
        },
        else => return,
    };
    if (runtime.settings.vertical_tabs) return;
    _ = tabstrip.rightDown(w, p, b.h, b.w);
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const ev = u.obj(event);
    _ = tabstrip.scroll(w, pointOf(self, event), ev.getProperty(f64, "scrollingDeltaX"), ev.getProperty(f64, "scrollingDeltaY"), b.w);
}

fn mouseMoved(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    _ = sync(w, width, u.obj(self).getProperty(u.Rect, "bounds").h);
    if (!runtime.settings.vertical_tabs) _ = tabstrip.moved(w, p, u.obj(self).getProperty(u.Rect, "bounds").h, width);
    const h = geometry.titleButtonAt(width, p.x, p.y);
    if (h != w.title_state.hover) {
        w.title_state.hover = h;
        redraw(w);
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    w.title_state.hover = null;
    tabstrip.exited(w);
    redraw(w);
}

var awake_tip: [96]u8 = undefined;
var chip_tip: [160]u8 = undefined;

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const width = b.w;
    const w0 = winOf(self) orelse return null;
    const lab = sync(w0, width, b.h);
    const btn = geometry.titleButtonAt(width, p.x, p.y) orelse {
        const w = w0;
        if (lab) |l| if (p.x >= l.r.x and p.x < l.r.x + l.r.w and p.y >= l.r.y and p.y < l.r.y + l.r.h) return l.path;
        if (runtime.settings.vertical_tabs) return null;
        return tabstrip.tooltip(w, p, b.h, width);
    };
    // The words of the reference design's `.help` on each button.
    return switch (btn) {
        .new_tab => "New tab (⌘T)",
        .settings => "Settings (⌘,)",
        .history => "History",
        .awake => if (agents.lid_closed) "Awake with the lid closed, until turned off" else agents.awakeLine(&awake_tip),
        .waiting => "Agents inbox (⌥⌘U). ⇧⌘U jumps to the agent that has waited longest.",
        .bell => "Notifications",
        .more => "Settings, notifications and accounts",
        .chip0 => if (agents.chipProvider(0)) |pv| accountui.tipText(&chip_tip, pv) else null,
        .chip1 => if (agents.chipProvider(1)) |pv| accountui.tipText(&chip_tip, pv) else null,
        .chip2 => if (agents.chipProvider(2)) |pv| accountui.tipText(&chip_tip, pv) else null,
        .phone => remote.chipLabelNow(&chip_tip),
    };
}
