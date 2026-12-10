//! The vertical tab sidebar, drawn from the model. One view, one row height, one mouse-down
//! handler that decides click or drag at 4 points. The drop spot is arithmetic on the pointer
//! (geometry.zig), the model does the move, and the view never keeps order of its own.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const geometry = @import("geometry.zig");
const boardui = @import("boardui.zig");
const theme = @import("theme.zig");
const window = @import("window.zig");
const runtime = @import("../ghostty/runtime.zig");
const look = @import("look.zig");
const Win = window.Win;
const commands = @import("commands.zig");
const keys = @import("keys.zig");
const focus = @import("focus.zig");
const acctmenu = @import("acctmenu.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const notifications = @import("notifications.zig");
const statusbar = @import("statusbar.zig");
const cmdchip = @import("../model/cmdchip.zig");
const ports_agent = @import("../agent/ports.zig");
const program = @import("../agent/program.zig");
const reporoot = @import("../agent/reporoot.zig");
const gitwatch = @import("../agent/gitwatch.zig");
const gitstatus = @import("../model/gitstatus.zig");
const agentbar = @import("agentbar.zig");
const rowanim = @import("rowanim.zig");
const state_mod = @import("../agent/state.zig");
const a11y = @import("a11y.zig");
const a11y_text = @import("a11y_text.zig");
const subagents = @import("../agent/subagents.zig");
const groupimage = @import("groupimage.zig");
const groupicon = @import("../model/groupicon.zig");
const tabtip = @import("../model/tabtip.zig");
const fsutil = @import("../agent/fsutil.zig");
const textfile = @import("../model/textfile.zig");
const grouppop = @import("grouppop.zig");
const sysmon = @import("../app/sysmon.zig");
const sysrate = @import("../app/sysrate.zig");
const titlerow = @import("titlerow.zig");
const tiles = @import("tiles.zig");
const calmrow = @import("../model/calmrow.zig");
const gpa = std.heap.c_allocator;

pub const Edit = struct { field: objc.Object, is_group: bool, id: ws.Id };

const Down = struct { p: u.Point, row: ?usize, strip: bool, plus: bool = false, close: bool, clicks: i64 };

pub const MenuTarget = struct { is_group: bool, id: ws.Id };

pub const State = struct {
    scroll: f64 = 0,
    hover: ?usize = null,
    hover_strip: bool = false,
    hover_plus: bool = false,
    /// The pointer is over the resource box (expanded) or its icon (collapsed).
    hover_mon: bool = false,
    mon_ticking: bool = false,
    down: ?Down = null,
    dragging: bool = false,
    drag_row: usize = 0,
    target: ?geometry.Target = null,
    after: bool = false,
    pointer: u.Point = .{ .x = 0, .y = 0 },
    /// The dragged tab is over the board shown (it shows its ghost there; the sidebar has no drop spot).
    over_board: bool = false,
    dwell_on: bool = false,
    dwell_gen: u64 = 0,
    editing: ?Edit = null,
    menu: ?MenuTarget = null,
    /// "Attach to <board>" entries of the open tab menu: the board and its section (0 is a new one), by tag.
    attach: [64]struct { board: ws.Id, section: ws.Id } = undefined,
    attach_n: usize = 0,
    /// The sidebar has the keyboard (`focus_sidebar`): Up and Down change tab, Return or Escape leave.
    kbd: bool = false,
    /// Type to find: the query typed while the sidebar has the keyboard. Empty means no filter.
    find: [64]u8 = undefined,
    find_len: usize = 0,
    /// Row glides and fades.
    anim: rowanim.Tracker = .{},
    anim_ticking: bool = false,
    /// A working agent row drew its sliding underline in the last frame: the next frame is due.
    pulse_wanted: bool = false,
    pulse_ticking: bool = false,

    pub fn findText(self: *const State) []const u8 {
        return self.find[0..self.find_len];
    }
};

/// Gap between two frames of the working-row animation, here and in the tab strip (`tabstrip.zig`). The phase of every
/// animation comes from the clock (`nowMs`), so the gap changes smoothness, never speed. 83 ms is one step of the
/// spinner (`rowanim.spinnerStep`): each frame shows the next spoke.
pub const anim_ms = 83;

fn pulseTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    if (w.dead) return;
    const st = &w.side_state;
    st.pulse_ticking = false;
    if (!st.pulse_wanted) return;
    redraw(w);
}

extern fn CFAbsoluteTimeGetCurrent() f64;

fn nowMs() i64 {
    return @intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0);
}

fn rowKey(r: ws.Row) u64 {
    return switch (r) {
        .header => |g| g | (@as(u64, 1) << 62),
        .tab => |t| t,
    };
}

/// The list changed: let the row tracker compare tops and start the glides and fades.
fn trackRows(w: *Win) void {
    const st = &w.side_state;
    const rows = w.rows.items;
    var row_keys: [512]u64 = undefined;
    var tops: [512]f64 = undefined;
    const n = @min(rows.len, row_keys.len);
    var y = geometry.rowTop(rows, 0, 0);
    for (rows[0..n], 0..) |r, i| {
        row_keys[i] = rowKey(r);
        tops[i] = y;
        y += geometry.rowHeight(rows, i) + geometry.rowGap() + geometry.headingH(rows, i + 1);
    }
    const animate = !overlay.reduceMotion() and !st.dragging;
    const now = nowMs();
    st.anim.retarget(row_keys[0..n], tops[0..n], now, animate);
    if (st.anim.active(now) and !st.anim_ticking) {
        st.anim_ticking = true;
        u.onMainAfter(16, @ptrFromInt(w.uid), animTick);
    }
}

fn animTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    if (w.dead) return;
    redraw(w);
    if (w.side_state.anim.active(nowMs())) {
        u.onMainAfter(16, ctx, animTick);
    } else {
        w.side_state.anim_ticking = false;
        redraw(w);
    }
}

const color_names = [8][:0]const u8{ "Blue", "Teal", "Green", "Sand", "Orange", "Rose", "Violet", "Grey" };
// The reference design's twelve (Settings/TabLooks.swift:16), 3.4 row 27.
const presets = [12][:0]const u8{ "🤖", "🧠", "⚡", "🔥", "🐛", "🧪", "📦", "🚀", "🛠", "📝", "🔍", "⭐" };

// Menu tags
const T_RENAME = 1;
const T_NEW_GROUP = 2;
const T_REMOVE = 3;
const T_CLOSE = 4;
const T_NEW_IN_GROUP = 5;
const T_UNGROUP = 6;
const T_CLOSE_GROUP = 7;
const T_RENAME_GROUP = 8;
const T_FOLD = 9;
const T_KEEP = 10;
const T_EDIT_GROUP = 11;
const T_PIN = 12;
const T_MUTE = 13;
const T_COLOR = 100; // +0..7, 99 default
const T_ICON = 200; // +0..11, 199 none, 198 other
const T_GCOLOR = 300;
const T_GICON = 400; // 499 none, 498 other
const T_ADD_TO = 500; // + group index
const T_SUB = 800; // + sub-agent number (20 at most)
const T_MOVE = 1100; // + login number (16 at most)
const T_SWITCH = 1120;
const T_ATTACH = 1000; // + index into `attach` (64 at most)

var view_class: ?objc.Class = null;

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    if (w.dead) return null;
    syncTall(w);
    return w;
}

/// Row heights depend on which tabs run an agent; geometry needs the list of this window.
fn syncTall(w: *Win) void {
    var ids: [geometry.max_tall]ws.Id = undefined;
    geometry.setTall(ids[0..agents.tallTabs(w, &ids)]);
    geometry.setCalm(runtime.settings.calm_rows and !w.collapsed);
    var heads: [geometry.max_tall]ws.Id = undefined;
    geometry.setHeadings(heads[0..projectHeadings(w, &heads)]);
}

/// The repository name of an ungrouped tab, from the cached lookup (the walk up the folder tree runs on a worker).
fn projectOf(w: *Win, id: ws.Id) ?[]const u8 {
    if (w.model.groupOf(id) != null) return null;
    const cwd = w.model.activeCwd(id) orelse return null;
    return reporoot.nameOf(cwd);
}

/// The tabs that start a run of the same repository (automatic headings, a Settings option, off by default). A run never
/// crosses a manual group, and a tab outside any repository has none.
fn projectHeadings(w: *Win, out: []ws.Id) usize {
    // R1: a calm row carries its project in the second line, so no heading above it.
    if (!(runtime.settings.sidebar_projects or runtime.settings.sidebar_compact) or w.collapsed or runtime.settings.calm_rows) return 0;
    reporoot.on_change = onRepoChange;
    var n: usize = 0;
    var prev: ?[]const u8 = null;
    for (w.rows.items) |r| {
        const name = switch (r) {
            .tab => |id| projectOf(w, id),
            .header => null,
        };
        if (name) |nm| {
            if (prev == null or !std.mem.eql(u8, prev.?, nm)) {
                if (n < out.len) {
                    out[n] = r.tab;
                    n += 1;
                }
            }
        }
        prev = name;
    }
    return n;
}

pub fn redraw(w: *Win) void {
    w.side.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The row list changed: keep the scroll position legal and redraw.
pub fn reload(w: *Win) void {
    syncTall(w);
    const h = w.side.getProperty(u.Rect, "bounds").h - monBand(w);
    w.side_state.scroll = std.math.clamp(w.side_state.scroll, 0, geometry.maxScroll(w.rows.items, h));
    if (w.side_state.hover) |r| if (r >= w.rows.items.len) {
        w.side_state.hover = null;
    };
    trackRows(w);
    redraw(w);
}

// VoiceOver: each row is an element; Press does what a click does.

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Tabs").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const w = winOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = w.rows.items;
    const specs = a.alloc(a11y.Spec, rows.len) catch return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const total = w.model.tabCount();
    for (rows, specs, 0..) |r, *sp, i| {
        const top = geometry.rowTop(rows, i, w.side_state.scroll);
        const rect = u.Rect{ .x = z(S.list_pad), .y = top, .w = b.w - 2 * z(S.list_pad), .h = geometry.rowHeight(rows, i) };
        const lb = a.alloc(u8, 240) catch return null;
        const ib = a.alloc(u8, 40) catch return null;
        const ident = std.fmt.bufPrint(ib, "side:{d}:{d}", .{ w.uid, i }) catch "";
        switch (r) {
            .header => |gid| {
                const g = w.model.group(gid) orelse {
                    sp.* = .{ .role = a11y.roles.button, .label = "Group", .rect = rect, .ident = ident };
                    continue;
                };
                sp.* = .{ .role = a11y.roles.button, .label = a11y_text.groupLabel(lb, g.name, g.tabs.items.len, g.folded, agents.groupWorking(w, g)), .rect = rect, .ident = ident };
            },
            .tab => |id| {
                var info = a11y_text.TabInfo{ .title = w.model.displayTitle(id), .place = (w.model.flatIndex(id) orelse 0) + 1, .total = total, .selected = id == w.model.active };
                if (w.model.groupOf(id)) |gid| if (w.model.group(gid)) |g| {
                    info.group = g.name;
                };
                if (w.model.tab(id)) |t| info.activity = t.badge;
                var db: [192]u8 = undefined;
                var ab: [192]u8 = undefined;
                if (agents.sidebarInfo(w, id, &db)) |ag| info.agent = std.fmt.bufPrint(&ab, "{s}, {s}", .{ ag.a, ag.b }) catch ag.a;
                sp.* = .{ .role = a11y.roles.button, .label = a11y_text.tabLabel(lb, info), .rect = rect, .selected = info.selected, .ident = ident };
            },
        }
    }
    return a11y.elements(u.obj(self), specs);
}

/// Press on a row: a tab is selected, a group header folds or unfolds.
fn axPress(rest: []const u8) void {
    var it = std.mem.splitScalar(u8, rest, ':');
    const uid = std.fmt.parseInt(u64, it.next() orelse return, 10) catch return;
    const row = std.fmt.parseInt(usize, it.next() orelse return, 10) catch return;
    const w = window.byUid(uid) orelse return;
    if (row >= w.rows.items.len) return;
    switch (w.rows.items[row]) {
        .tab => |id| commands.selectTab(w, id),
        .header => |gid| {
            if (w.model.group(gid)) |g| w.model.setFolded(gid, !g.folded);
            window.changed(w);
        },
    }
}

pub fn create(w: *Win, width: f64, height: f64) objc.Object {
    a11y.registerPress("side:", axPress);
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTSidebarView", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "acceptsFirstResponder", acceptsFirstResponder },
            .{ "resignFirstResponder", resignFirstResponder },
            .{ "keyDown:", keyDown },
            .{ "drawRect:", drawRect },
            .{ "isAccessibilityElement", a11y.yes },
            .{ "accessibilityRole", a11y.roleList },
            .{ "accessibilityLabel", axLabel },
            .{ "accessibilityChildren", axChildren },
            .{ "mouseDown:", mouseDown },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "scrollWheel:", scrollWheel },
            .{ "controlTextDidEndEditing:", textDidEnd },
            .{ "control:textView:doCommandBySelector:", doCommand },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = width, .h = height }});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    // The kit draws the tooltip; `tooltipFor` answers by point. `window.windowWillClose` unregisters it.
    overlay.registerUndoableTooltip(view, tooltipFor);
    u.onMainAfter(S.mon_interval_ms, @ptrFromInt(w.uid), monTick);
    return view;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

// Keyboard focus. Rows still refuse first responder for the mouse (B1); only `focus_sidebar` sets `kbd`.

fn acceptsFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    const w = winOf(self) orelse return false;
    return w.side_state.kbd;
}

fn resignFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    if (winOf(self)) |w| {
        w.side_state.kbd = false;
        // A query ends with the keyboard: the full list comes back once this call has returned.
        if (w.side_state.find_len > 0) {
            w.side_state.find_len = 0;
            u.onMain(w, afterEdit);
        }
        redraw(w);
    }
    return true;
}

/// Key codes: 126 Up, 125 Down, 36 Return, 76 Enter, 53 Escape, 51 Delete, 49 Space, 120 F2.
/// Typing filters the rows by title and folder (`rowsMatching`); Up and Down walk the rows left; Return keeps the tab and
/// goes back to the terminal; Escape clears the query first. F2 renames, ⌘↑ and ⌘↓ move the tab, Space folds its group.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const flags = u.obj(ev).getProperty(u64, "modifierFlags");
    const cmd = flags & keys.MOD_CMD != 0;
    switch (u.obj(ev).msgSend(u16, "keyCode", .{})) {
        126 => if (cmd) commands.moveBy(w, -1) else stepRow(w, -1),
        125 => if (cmd) commands.moveBy(w, 1) else stepRow(w, 1),
        36, 76 => {
            clearFind(w);
            window.focusPane(w);
        },
        53 => if (st.find_len > 0) clearFind(w) else window.focusPane(w),
        51 => if (st.find_len > 0) {
            st.find_len -= 1;
            findChanged(w);
        },
        120 => if (w.model.active != 0) beginRenameTab(w, w.model.active),
        else => typedKey(w, ev, flags),
    }
}

/// A printable key: it extends the query, except Space with no query, which folds the group of the active tab.
fn typedKey(w: *Win, ev: u.Id, flags: u64) void {
    if (flags & (keys.MOD_CMD | keys.MOD_CTRL | keys.MOD_ALT) != 0) return;
    const st = &w.side_state;
    const chars = u.utf8(u.obj(ev).msgSend(objc.Object, "characters", .{}));
    if (chars.len == 0 or chars[0] < 0x20 or chars[0] == 0x7f) return;
    if (std.mem.eql(u8, chars, " ") and st.find_len == 0) {
        if (w.model.groupOf(w.model.active)) |gid| if (w.model.group(gid)) |g| {
            w.model.setFolded(gid, !g.folded);
            window.changed(w);
        };
        return;
    }
    if (st.find_len + chars.len > st.find.len) return;
    @memcpy(st.find[st.find_len..][0..chars.len], chars);
    st.find_len += chars.len;
    findChanged(w);
}

/// The query changed: the rows follow, and the first match becomes the tab in front.
fn findChanged(w: *Win) void {
    window.changed(w);
    const active_listed = rowOfTab(w, w.model.active) != null;
    if (!active_listed) for (w.rows.items) |r| if (r == .tab) return commands.selectTab(w, r.tab);
}

pub fn clearFind(w: *Win) void {
    if (w.side_state.find_len == 0) return;
    w.side_state.find_len = 0;
    window.changed(w);
}

/// Up or Down: the next tab among the rows listed (all of them, or the matches).
fn stepRow(w: *Win, step: i32) void {
    if (w.side_state.find_len == 0) return commands.cycle(w, step);
    const rows = w.rows.items;
    var at: ?usize = null;
    var tabs: usize = 0;
    for (rows) |r| if (r == .tab) {
        tabs += 1;
    };
    if (tabs == 0) return;
    for (rows, 0..) |r, i| if (r == .tab and r.tab == w.model.active) {
        at = i;
    };
    var i: i64 = if (at) |a| @intCast(a) else if (step > 0) -1 else @intCast(rows.len);
    while (true) {
        i += step;
        if (i < 0 or i >= rows.len) i = if (step > 0) 0 else @as(i64, @intCast(rows.len)) - 1;
        if (rows[@intCast(i)] == .tab) return commands.selectTab(w, rows[@intCast(i)].tab);
    }
}

/// `focus_sidebar`: shows the sidebar if it was hidden, then takes the keyboard.
pub fn focusSidebar(w: *Win) void {
    if (!w.sidebar_visible) {
        w.sidebar_visible = true;
        window.applySidebar(w);
    }
    w.side_state.kbd = true;
    focus.sidebar(w.side);
    redraw(w);
}

// Drawing

const draw = @import("draw.zig");
const col = draw.col;
const fillRect = draw.fillRect;
const fillRound = draw.fillRound;
const fillDot = draw.fillDot;
const text = draw.text;
const z = look.z;
const S = look.sidebar;

fn groupColor(i: u8) theme.Color {
    return window.palette.group[i % 8];
}

/// First row of item `g` (a gap in the item list), for drawing the group-drag line.
fn itemFirstRow(w: *Win, g: usize) usize {
    var seen: usize = 0;
    for (w.rows.items, 0..) |r, i| {
        const boundary = switch (r) {
            .header => true,
            .tab => |id| w.model.groupOf(id) == null,
        };
        if (!boundary) continue;
        if (seen == g) return i;
        seen += 1;
    }
    return w.rows.items.len;
}

/// The mark of a tab: its emoji, else the number (only when `tab-numbering` is on), else the `terminal` symbol.
pub fn drawTabMark(t: *const ws.Tab, ordinal: usize, cx: f64, cy: f64, active: bool, tint: theme.Color, agent_prov: ?agents.Provider, working: bool, board_state: agents.BoardState) void {
    const pal = window.palette;
    // the reference design `TabMark`: a working chat shows the spinner, whatever its icon is; the logo or the emoji come back when it idles.
    // The spinner takes the CLI's colour: Claude's orange, the others plain white.
    if (working) if (agent_prov) |prov| {
        const spin = if (prov == .claude) agentbar.claudeColor() else pal.text; // The reference design multiplies a white image; on a light theme white would vanish (K4)
        return draw.spinner(cx, cy, z(look.space.xxl), spin, if (overlay.reduceMotion()) 0 else rowanim.spinnerStep(nowMs()));
    };
    if (t.icon) |ic| {
        const sz = z(look.font.tab_emoji);
        text(ic, cx - z(S.mark_emoji_box) / 2, cy - (sz + 5) / 2 + 1, z(S.mark_emoji_box) + 4, sz, pal.text, false);
    } else if (agent_prov) |prov| {
        // The reference design's mark of an agent tab is the provider's logo, or the emoji set for the provider in Settings
        // (`TabLooks.providerIcons`); a coloured dot stands in without the file.
        const own = switch (prov) {
            .claude => runtime.settings.agent_icon_claude,
            .kiro => runtime.settings.agent_icon_kiro,
            .codex => runtime.settings.agent_icon_codex,
        };
        if (own.len > 0) {
            const sz = z(look.font.tab_emoji);
            text(own, cx - z(S.mark_emoji_box) / 2, cy - (sz + 5) / 2 + 1, z(S.mark_emoji_box) + 4, sz, pal.text, false);
            return;
        }
        draw.providerMark(prov, cx, cy, z(S.mark_box), pal.text, agentbar.providerColor(prov));
    } else if (ordinal <= 9 and runtime.settings.tab_numbering) {
        var one: [4]u8 = undefined;
        const n = std.fmt.bufPrint(&one, "{d}", .{ordinal}) catch "";
        draw.textMid(n, cx - z(S.mark_box) / 2 + z(4), cy, z(S.mark_box), z(look.font.caption), pal.tertiary, .regular);
    } else switch (t.kind()) {
        // R6 and R5: a board is a grid, a file has the symbol of its kind.
        .board => {
            // The grid takes its tiles' most urgent state: the accent while an agent waits for you, and a dot while one works.
            const st = board_state;
            const gcol = if (st == .waiting) pal.accent else if (active) pal.text else tint;
            draw.symbolAt("square.grid.2x2", cx, cy, z(S.mark_symbol), look.weight.regular, gcol, 1);
            if (st == .working) fillDot(cx + z(S.mark_symbol) / 2, cy - z(S.mark_symbol) / 2, z(6), pal.accent);
        },
        .file => {
            const p = t.panes.find(t.active_pane);
            const fpath = if (p) |x| (x.path orelse "") else "";
            const sym = textfile.symbolFor(std.fs.path.basename(fpath), false);
            draw.symbolAt(sym, cx, cy, z(S.mark_symbol), look.weight.regular, if (active) pal.text else tint, 1);
        },
        .terminal => draw.symbolAt("terminal", cx, cy, z(S.mark_symbol), look.weight.regular, if (active) pal.text else tint, 1),
    }
}

/// The mark of a tab in a calm row (I1 with brand tiles, else the row's own mark), centred on (cx, cy), `size` square.
fn drawCalmMark(w: *Win, id: ws.Id, t: *const ws.Tab, ordinal: usize, cx: f64, cy: f64, size: f64, active: bool, prov: ?agents.Provider) void {
    const pal = window.palette;
    if (!runtime.settings.brand_tiles) {
        const prog: ?[]const u8 = if (prov == null and t.icon == null and t.kind() == .terminal) agents.programOf(w, id) else null;
        if (prog) |pn| {
            draw.symbolAt(program.symbolFor(pn), cx, cy, z(S.mark_symbol), look.weight.regular, if (active) pal.text else pal.secondary, 1);
        } else drawTabMark(t, ordinal, cx, cy, active, pal.secondary, prov, agents.tabWorking(w, id) and prov == null, agents.boardState(w, id));
        return;
    }
    if (prov) |p| return tiles.agent(switch (p) {
        .claude => .claude,
        .kiro => .kiro,
        .codex => .codex,
    }, cx, cy, size, runtime.settings.tile_marks);
    if (t.icon) |ic| {
        draw.fillRound(.{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size }, size * 0.27, pal.surface_raised, 1);
        text(ic, cx - z(S.mark_emoji_box) / 2, cy - (z(look.font.tab_emoji) + 5) / 2 + 1, z(S.mark_emoji_box) + 4, z(look.font.tab_emoji), pal.text, false);
        return;
    }
    const sym: [:0]const u8 = switch (t.kind()) {
        .board => "square.grid.2x2",
        .file => textfile.symbolFor(std.fs.path.basename(w.model.filePathOf(id) orelse ""), false),
        .terminal => if (agents.programOf(w, id)) |pn| program.symbolFor(pn) else "terminal",
    };
    if (runtime.settings.tile_marks and t.kind() == .terminal) {
        if (agents.programOf(w, id)) |pn| return tiles.program(program.symbolFor(pn), cx, cy, size, pal);
        return tiles.shell(cx, cy, size);
    }
    tiles.symbol(sym, cx, cy, size, pal);
}

/// R1: the calm two-line row. A tile with the state dot on its corner, the full title, one muted line "project · age · state",
/// and the close mark only while the pointer is over the row.
fn drawCalmTab(w: *Win, id: ws.Id, rect: u.Rect, ytop: f64, h: f64, hovered: bool, ordinal: usize, row_alpha: f64) void {
    const pal = window.palette;
    const t = w.model.tab(id) orelse return;
    const gid = w.model.groupOf(id);
    const active = id == w.model.active;
    const tab_rect = if (gid != null) u.Rect{ .x = rect.x + z(S.member_indent), .y = rect.y, .w = rect.w - z(S.member_indent), .h = rect.h } else rect;
    const radius = z(look.radius.control);
    const cy = ytop + h / 2;
    var db: [192]u8 = undefined;
    const info = agents.sidebarInfo(w, id, &db);
    const ast = agents.agentState(w, id);
    const needs = ast != null and ast.? == .needs_you;
    if (info) |ag| if (ag.dim and !active) draw.setAlpha(row_alpha * look.alpha.dimmed);
    if (active) {
        if (pal.is_light) {
            fillRound(tab_rect, radius, theme.Color.rgb(0xff, 0xff, 0xff), 1);
            draw.strokeRound(tab_rect, radius, pal.text, look.alpha.border, look.stroke.hairline);
        } else fillRound(tab_rect, radius, pal.surface_raised, 1);
    } else if (hovered) fillRound(tab_rect, radius, pal.surface_hover, 1);
    if (needs) fillRound(.{ .x = tab_rect.x + z(look.sidebar_pill.bar_inset_x), .y = tab_rect.y + z(look.sidebar_pill.bar_inset_y), .w = z(look.sidebar_pill.bar_w), .h = tab_rect.h - 2 * z(look.sidebar_pill.bar_inset_y) }, z(look.sidebar_pill.bar_w) / 2, pal.warning, 1);
    if (w.side_state.kbd and active) draw.strokeRound(tab_rect, radius, pal.accent, 1, look.stroke.outline);
    if (agents.flashing(w.uid, id, u.nowMs())) draw.strokeRound(tab_rect, radius, pal.accent, 1, look.stroke.outline);
    if (gid) |g| fillRect(.{ .x = rect.x, .y = rect.y + z(S.group_line_inset), .w = z(S.group_line_w), .h = rect.h - 2 * z(S.group_line_inset) }, groupColor(w.model.group(g).?.color), look.alpha.group_line);
    const kind = agents.entryOfTab(w, id);
    const prov: ?agents.Provider = if (kind) |e| (if (e.reading()) |rd| rd.provider else null) else null;
    const tile = z(S.calm_tile);
    const tcx = tab_rect.x + z(S.calm_pad) + tile / 2;
    drawCalmMark(w, id, t, ordinal, tcx, cy, tile, active, prov);
    // The state dot on the tile's corner: amber waiting, accent working, green done. A ring in the row's ground cuts it out.
    const done = if (agents.tabGroup(w, id)) |g| g == .done else false;
    const dot_col: ?theme.Color = if (ast) |s| switch (s) {
        .needs_you => pal.warning,
        .working => pal.accent,
        .idle => if (done) pal.success else null,
        else => null,
    } else if (agents.reportedTabState(w, id)) |rs| switch (rs) {
        .needs_you => pal.warning,
        .working => pal.accent,
        else => null,
    } else if (t.badge) pal.accent else null;
    if (dot_col) |dc| {
        const dx = tcx + tile / 2 - z(2);
        const dy = cy - tile / 2 + z(2);
        fillDot(dx, dy, z(11), if (active) pal.surface_raised else if (hovered) pal.surface_hover else pal.sidebar);
        fillDot(dx, dy, z(8), dc);
    }
    const name_x = tcx + tile / 2 + z(S.calm_gap);
    const row_r = rect.x + rect.w - z(S.calm_pad);
    const close_cx = rect.x + rect.w - z(S.close_from_right);
    var right = row_r;
    if (hovered) right = close_cx - z(S.close_box) / 2 - z(look.space.xs) else if (t.pinned or t.isDirty()) right = close_cx - z(S.close_box) / 2;
    var title = w.model.displayTitle(id);
    if (info != null and !runtime.settings.tab_follow_title and t.user_title == null) if (w.model.activeCwd(id)) |cwd| {
        title = std.fs.path.basename(cwd);
    };
    const file_path = w.model.filePathOf(id);
    const gone = if (file_path) |fp| fileGone(fp) else false;
    const face: draw.Face = if (gone) .strike else if (t.isPreview()) .italic else if (active) .rounded_semibold else .rounded;
    const tcol: theme.Color = if (gone) pal.danger else if (t.color) |ci| groupColor(ci) else pal.text;
    const renaming = if (w.side_state.editing) |e| (!e.is_group and e.id == id) else false;
    if (renaming and runtime.settings.inline_rename) {
        const box = u.Rect{ .x = name_x - z(6), .y = ytop + h * 0.34 - z(13), .w = @max(z(40), rect.x + rect.w - z(S.calm_pad) - name_x + z(6)), .h = z(26) };
        // P3 flat: radius 5 and a 1 px accent edge; classic keeps 7 and the 2 px outline.
        const rr: f64 = if (look.popup.flat) look.popup.ctlR() else 7;
        fillRound(box, z(rr), pal.surface, 1);
        draw.strokeRound(box, z(rr), pal.accent, 1, if (look.popup.flat) look.stroke.hairline else look.stroke.outline);
    } else draw.textMid(title, name_x, ytop + h * 0.34, @max(0, right - name_x), z(look.font.body), tcol, face);
    // Second line.
    var cb: [48]u8 = undefined;
    var extra_buf: [96]u8 = undefined;
    var extra: []const u8 = "";
    if (agents.accountChip(w, id)) |c| extra = c;
    if (notifications.isMuted(w, id)) extra = std.fmt.bufPrint(&extra_buf, "{s}{s}muted", .{ extra, if (extra.len > 0) " \u{b7} " else "" }) catch extra;
    if (active) notifications.chips.clear(w.uid, id) else if (runtime.settings.command_chip) if (notifications.chips.get(w.uid, id)) |res| {
        const ct = cmdchip.text(&cb, res.exit, res.secs);
        extra = std.fmt.bufPrint(&extra_buf, "{s}{s}{s}", .{ extra, if (extra.len > 0) " \u{b7} " else "", ct }) catch extra;
    };
    var project_buf: [64]u8 = undefined;
    const project: []const u8 = if (file_path) |fp| std.fs.path.basename(std.fs.path.dirname(fp) orelse "") else if (t.kind() == .board) "Board" else if (w.model.activeCwd(id)) |cwd| (if (std.mem.eql(u8, cwd, fsutil.home())) "~" else program.shortPath(&project_buf, cwd, fsutil.home())) else "";
    const word: calmrow.Word = if (ast) |s| switch (s) {
        .needs_you => .needs_you,
        .working => .working,
        .idle => if (done) .done else .none,
        else => .none,
    } else .none;
    var sb: [160]u8 = undefined;
    const age: ?i64 = if (info) |ag| (if (ag.state != .unknown) ag.secs else null) else null;
    const line2 = calmrow.subline(&sb, std.fs.path.basename(project), age, word, extra);
    draw.textMid(line2, name_x, ytop + h * 0.70, @max(0, right - name_x), z(look.font.label), if (needs) pal.warning else pal.tertiary, .regular);
    if (hovered) draw.symbolAt("xmark", close_cx, cy, z(look.font.glyph_close), look.weight.bold, pal.secondary, 1) else if (t.pinned) draw.symbolAt("pin.fill", close_cx, cy, z(look.font.glyph_close), look.weight.regular, pal.tertiary, 1) else if (t.isDirty()) fillDot(close_cx, cy, z(S.tab_dirty), pal.secondary);
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const st = &w.side_state;
    // Light themes with the Settings option: a pale sidebar, and the selected tab is one white pill with a hairline.
    const single_pill = runtime.settings.sidebar_light_pill;
    const light_pill = single_pill and pal.is_light;
    const state_bar = runtime.settings.sidebar_state_bar;
    fillRect(b, if (light_pill) pal.sidebar.mix(0.05, theme.Color.rgb(0, 0, 0)) else pal.sidebar, 1);
    defer {
        // 10 frames a second while an agent row works and the window can be seen (was 30: it cost a full redraw of the
        // sidebar each time). A covered window draws no frame; the redraw when it is exposed again starts the timer.
        if (st.pulse_wanted and !st.pulse_ticking and !overlay.reduceMotion() and u.windowShown(w.ns)) {
            st.pulse_ticking = true;
            u.onMainAfter(anim_ms, @ptrFromInt(w.uid), pulseTick);
        }
    }
    st.pulse_wanted = false;
    const narrow = w.collapsed;
    const rows = w.rows.items;
    const pad = z(S.list_pad);
    const radius = z(look.radius.control);
    var ordinal: usize = 0;
    var top = geometry.rowTop(rows, 0, st.scroll);
    const now = nowMs();
    for (rows, 0..) |r, i| {
        const h = geometry.rowHeight(rows, i);
        const next = top + h + geometry.rowGap() + geometry.headingH(rows, i + 1);
        defer top = next;
        const is_tab = r == .tab;
        if (is_tab) ordinal += 1;
        const mo = st.anim.sample(rowKey(r), now);
        const ytop = top + mo.dy;
        if (ytop + h < geometry.stripH() or ytop > b.h) continue;
        draw.saveState();
        defer draw.restoreState();
        if (mo.alpha < 1) draw.setAlpha(mo.alpha);
        const rect = u.Rect{ .x = pad, .y = ytop, .w = b.w - 2 * pad, .h = h };
        const cy = ytop + h / 2;
        // An automatic project heading sits in the space above the first tab of its run.
        const hh = geometry.headingH(rows, i);
        if (hh > 0) if (projectOf(w, r.tab)) |proj| draw.textMid(proj, pad + z(S.header_pad), ytop - hh / 2 - geometry.rowGap() / 2, rect.w - 2 * z(S.header_pad), z(look.font.label), pal.tertiary, .rounded_semibold);
        const hovered = st.hover != null and st.hover.? == i;
        const dim = look.alpha.dragged_row;
        switch (r) {
            .header => |gid| {
                const g = w.model.group(gid) orelse continue;
                if (hovered) fillRound(rect, radius, pal.accent, look.alpha.tab_hover * dim);
                const gc = groupColor(g.color);
                const counts = if (g.folded) agents.groupCounts(w, g) else agents.GroupCounts{};
                if (narrow) {
                    groupMark(g, b.w / 2, cy, pal);
                    if (counts.waiting > 0 or counts.working > 0) fillDot(b.w / 2 + z(S.group_mark_box) / 2, cy - z(S.group_mark_box) / 2 + z(look.space.xxs), z(S.point), if (counts.waiting > 0) pal.warning else pal.accent);
                    continue;
                }
                var x = rect.x + z(S.header_pad);
                draw.symbolAt(if (g.folded) "chevron.right" else "chevron.down", x + z(S.chevron_box) / 2, cy, z(S.chevron_symbol), look.weight.regular, pal.tertiary, 1);
                x += z(S.chevron_box) + z(S.header_gap);
                groupMark(g, x + z(S.group_mark_box) / 2, cy, pal);
                x += z(S.group_mark_box) + z(S.header_gap);
                const close_cx = rect.x + rect.w - z(S.close_from_right);
                var nb: [8]u8 = undefined;
                const count = std.fmt.bufPrint(&nb, "{d}", .{g.tabs.items.len}) catch "";
                const count_w = draw.textWidth(count, z(look.font.label), .regular);
                const count_x = close_cx - z(S.close_box) / 2 - z(S.header_gap) - count_w;
                // A folded group hides its tabs: the number working (teal) and waiting (amber) stand beside the tab count.
                var name_right = count_x;
                if (counts.working > 0) name_right = drawGroupCount(name_right, cy, counts.working, pal.accent, pal);
                if (counts.waiting > 0) name_right = drawGroupCount(name_right, cy, counts.waiting, pal.warning, pal);
                draw.textMid(g.name, x, cy, @max(0, name_right - x - z(S.header_gap)), z(look.font.label), gc, .rounded_semibold);
                draw.textMid(count, count_x, cy, count_w + 2, z(look.font.label), pal.tertiary, .regular);
                // the reference design shows a group's close mark always.
                draw.symbolAt("xmark", close_cx, cy, z(look.font.glyph_close), look.weight.bold, pal.secondary, 1);
            },
            .tab => |id| {
                if (runtime.settings.calm_rows and !narrow) {
                    drawCalmTab(w, id, rect, ytop, h, hovered, ordinal, mo.alpha);
                    continue;
                }
                const t = w.model.tab(id) orelse continue;
                const gid = w.model.groupOf(id);
                const active = id == w.model.active;
                // the reference design insets a member's whole row by 10 (`.padding(.leading, Space.lg)`): fill, hover, outline and
                // the underline start there. The group line sits on the full row's left edge, outside the inset.
                const tab_rect = if (gid != null) u.Rect{ .x = rect.x + z(S.member_indent), .y = rect.y, .w = rect.w - z(S.member_indent), .h = rect.h } else rect;
                var detail_buf: [192]u8 = undefined;
                const agent = if (narrow) null else agents.sidebarInfo(w, id, &detail_buf);
                const tall = agent != null and !agent.?.compact;
                const needs = agent != null and agent.?.state == .needs_you;
                // An agent idle past the Settings limit is faded; the selected tab never is.
                if (agent) |ag| if (ag.dim and !active) draw.setAlpha(mo.alpha * look.alpha.dimmed);
                // 2e-B: no row background; the selected row is one pill (white on a light theme, a raised tint on a dark one).
                if (single_pill) {
                    if (active) {
                        if (light_pill) fillRound(tab_rect, radius, theme.Color.rgb(0xff, 0xff, 0xff), 1) else fillRound(tab_rect, radius, pal.text, look.sidebar_pill.dark_fill);
                        draw.strokeRound(tab_rect, radius, pal.text, look.alpha.border, look.stroke.hairline);
                    } else if (hovered) fillRound(tab_rect, radius, pal.text, look.sidebar_pill.hover * dim);
                } else if (active) fillRound(tab_rect, radius, pal.accent, look.alpha.selected_focused) else if (hovered) fillRound(tab_rect, radius, pal.accent, look.alpha.tab_hover * dim);
                // A detail row has a thin border, stronger on the selected tab. A row that waits for you has the amber ring and glow instead.
                // 2b-B: with the state bar a row that waits has a 3 point bar at its left edge instead of the ring; the single pill has no outlines.
                if (needs and state_bar) {
                    fillRound(.{ .x = tab_rect.x + z(look.sidebar_pill.bar_inset_x), .y = tab_rect.y + z(look.sidebar_pill.bar_inset_y), .w = z(look.sidebar_pill.bar_w), .h = tab_rect.h - 2 * z(look.sidebar_pill.bar_inset_y) }, z(look.sidebar_pill.bar_w) / 2, pal.warning, 1);
                } else if (needs) draw.glowRing(tab_rect, radius, pal.warning, look.alpha.needs_glow, look.stroke.hairline, z(S.glow_blur)) else if (tall and !single_pill) draw.strokeRound(tab_rect, radius, pal.text, if (active) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
                // Text was just pasted into this agent's prompt: a teal ring for `flash_ms`; the manager asks for the redraw that removes it.
                if (agents.flashing(w.uid, id, u.nowMs())) draw.strokeRound(tab_rect, radius, pal.accent, 1, look.stroke.outline);
                // The keyboard has the sidebar (focus_sidebar): a ring on the row Up and Down move.
                if (st.kbd and active) draw.strokeRound(tab_rect, radius, pal.accent, 1, look.stroke.outline);
                if (gid) |g| {
                    // A plain 2 point line at the row's left edge, 4 in from the top and the bottom.
                    fillRect(.{ .x = rect.x, .y = rect.y + z(S.group_line_inset), .w = z(S.group_line_w), .h = rect.h - 2 * z(S.group_line_inset) }, groupColor(w.model.group(g).?.color), look.alpha.group_line);
                }
                const tab_color: ?theme.Color = if (t.color) |ci| groupColor(ci) else null;
                const base = if (active) pal.text else pal.secondary;
                const tab_label_color = tab_color orelse base;
                // The mark's box is its own width: 16 for an emoji, 14 otherwise.
                const box = z(if (t.icon != null) S.mark_emoji_box else S.mark_box);
                // Collapsed, the mark is centred in the row after the reference design's 6 point leading pad (`.padding(.leading, Space.sm)`).
                const mark_cx = if (narrow) tab_rect.x + (z(look.space.sm) + tab_rect.w) / 2 else tab_rect.x + z(S.mark_x) + box / 2;
                // The detail row's content sits between 4 above and 8 below.
                const mark_cy = if (tall) ytop + z(S.agent_name_y) else cy;
                const kind = agents.entryOfTab(w, id);
                const agent_prov: ?agents.Provider = if (kind) |e| (if (e.reading()) |rd| rd.provider else null) else null;
                // An agent row draws the paw dots when it works, so the mark keeps still; the spinner stays on rows without detail.
                // A plain terminal running a program (nvim, docker, git) shows the program's symbol instead of the terminal one.
                const prog: ?[]const u8 = if (agent == null and agent_prov == null and t.icon == null and t.kind() == .terminal) agents.programOf(w, id) else null;
                if (prog) |pn| {
                    draw.symbolAt(program.symbolFor(pn), mark_cx, mark_cy, z(S.mark_symbol), look.weight.regular, if (active) pal.text else (tab_color orelse pal.secondary), 1);
                } else drawTabMark(t, ordinal, mark_cx, mark_cy, active, tab_color orelse pal.secondary, agent_prov, agents.tabWorking(w, id) and agent == null, agents.boardState(w, id));
                // The badge dot: amber while an agent waits, the provider's colour while it works (this is what the collapsed rail shows), else the activity dot.
                const badge_x = mark_cx + box / 2 + z(S.badge_dx) - z(S.badge) / 2;
                const badge_y = mark_cy - z(S.mark_box) / 2 + z(S.badge_dy) + z(S.badge) / 2;
                if (narrow) if (agents.agentState(w, id)) |ag_state| switch (ag_state) {
                    .needs_you => fillDot(badge_x, badge_y, z(S.badge), pal.warning),
                    .working => fillDot(badge_x, badge_y, z(S.badge), agentbar.providerColor(agent_prov orelse .claude)),
                    else => {},
                };
                // A plain tab whose program reported a state (`meow status`): the same dots an agent row shows.
                if (agent_prov == null) if (agents.reportedTabState(w, id)) |rs| switch (rs) {
                    .needs_you => fillDot(badge_x, badge_y, z(S.badge), pal.warning),
                    .working => fillDot(badge_x, badge_y, z(S.badge), pal.accent),
                    else => {},
                };
                if (t.badge and !(narrow and agents.agentState(w, id) != null and agents.agentState(w, id).? != .idle)) fillDot(badge_x, badge_y, z(S.badge), pal.accent);
                if (narrow) continue;
                const name_x = tab_rect.x + z(S.mark_x) + box + z(S.mark_gap);
                const close_cx = rect.x + rect.w - z(S.close_from_right);
                const show_close = hovered or active or t.isDirty();
                // The pinned block ends in a hairline.
                if (t.pinned and !(i + 1 < rows.len and rows[i + 1] == .tab and (w.model.tab(rows[i + 1].tab) orelse t).pinned)) fillRect(.{ .x = rect.x + z(look.space.md), .y = ytop + h + geometry.rowGap() / 2, .w = rect.w - 2 * z(look.space.md), .h = look.stroke.hairline }, pal.text, look.alpha.border);
                var name_right = close_cx - z(S.close_box) / 2 - z(look.space.xs);
                // Round 2: a muted tab shows a bell with a slash (3h-A), a finished command its exit chip (3s-A).
                if (notifications.isMuted(w, id)) {
                    draw.symbolAt("bell.slash", name_right - z(7), cy, z(11), look.weight.regular, pal.tertiary, 1);
                    name_right -= z(20);
                }
                if (active) notifications.chips.clear(w.uid, id) else if (runtime.settings.command_chip) if (notifications.chips.get(w.uid, id)) |res| {
                    var cb: [48]u8 = undefined;
                    const ct = cmdchip.text(&cb, res.exit, res.secs);
                    const cw = @min(draw.textWidth(ct, z(look.font.caption), .regular) + 2, (name_right - tab_rect.x) * 0.5);
                    draw.textMid(ct, name_right - cw, cy, cw, z(look.font.caption), if (res.exit == 0) pal.tertiary else pal.danger, .regular);
                    name_right -= cw + z(look.space.md);
                };
                var title = w.model.displayTitle(id);
                // 3p-A: with the setting off an agent row keeps its folder's name, not the title the agent reports.
                if (agent != null and !runtime.settings.tab_follow_title and t.user_title == null) if (w.model.activeCwd(id)) |cwd| {
                    title = std.fs.path.basename(cwd);
                };
                const file_path = w.model.filePathOf(id);
                // A file deleted on disk has a struck-through title.
                const gone = if (file_path) |fp| fileGone(fp) else false;
                const face: draw.Face = if (gone) .strike else if (t.isPreview()) .italic else .rounded;
                // the reference design `TabMark.fileTint`: a file deleted on disk is `Theme.Git.deleted` (the danger colour), struck through.
                const label_color = if (gone) pal.danger else tab_label_color;
                var parent_buf: [96]u8 = undefined;
                var text_right = name_right;
                // File tabs of one name show the folder that tells them apart, tertiary, head-truncated, after the title.
                if (agent == null) if (w.model.duplicateParent(id, &parent_buf)) |parent| {
                    const avail = @max(0, name_right - name_x);
                    const pw = @min(draw.textWidth(parent, z(look.font.label), .regular), avail * 0.4);
                    const tw = @min(draw.textWidth(title, z(look.font.body), .regular), avail - pw - z(look.space.md));
                    text_right = name_x + tw;
                    draw.textCut(parent, .head, text_right + z(look.space.md), cy, pw, z(look.font.label), pal.tertiary);
                };
                if (agent) |ag| {
                    // Name and the cue at the right of its line: the amber "needs you" pill, or the paw dots while it works.
                    const line_cy = if (tall) ytop + z(S.agent_name_y) else cy;
                    var cue_w: f64 = 0;
                    const cue_gap = z(look.space.md);
                    const fs_c = z(look.font.caption);
                    switch (ag.state) {
                        .needs_you => if (state_bar) {
                            const d = z(look.sidebar_pill.dot);
                            fillDot(name_right - d / 2, line_cy, d, pal.warning);
                            cue_w = d + cue_gap;
                        } else {
                            const pw = draw.pillWidth("needs you", fs_c, z(S.pill_pad));
                            const pr = u.Rect{ .x = name_right - pw, .y = line_cy - z(S.pill_h) / 2, .w = pw, .h = z(S.pill_h) };
                            draw.pill(pr, "needs you", fs_c, pal.warning, look.alpha.needs_pill, pal.warning);
                            cue_w = pw + cue_gap;
                        },
                        .working => {
                            const dw = draw.pawWidth(z(S.paw_dot), z(S.paw_gap));
                            const reduce = overlay.reduceMotion();
                            draw.pawDots(name_right - dw, line_cy, z(S.paw_dot), z(S.paw_gap), agentbar.providerColor(ag.provider), now, reduce);
                            if (!reduce) st.pulse_wanted = true;
                            cue_w = dw + cue_gap;
                        },
                        else => if (state_bar) {
                            // Done (finished a turn lately): green. Idle: grey. One dot, no words.
                            const d = z(look.sidebar_pill.dot);
                            const done = if (agents.tabGroup(w, id)) |g| g == .done else false;
                            if (ag.state == .idle) {
                                fillDot(name_right - d / 2, line_cy, d, if (done) pal.success else pal.tertiary);
                                cue_w = d + cue_gap;
                            }
                        },
                    }
                    // Compact rows have one line: the elapsed time stands where the second line would be.
                    var el_w: f64 = 0;
                    if (!tall and ag.state == .idle and ag.secs >= 60) {
                        var eb: [12]u8 = undefined;
                        const el = state_mod.elapsedText(&eb, ag.secs);
                        el_w = draw.textWidth(el, fs_c, .regular) + cue_gap;
                        draw.textMid(el, name_right - cue_w - el_w + cue_gap, line_cy, el_w, fs_c, pal.tertiary, .regular);
                    }
                    // 3b-B: one small dot per working sub-agent after the name (five at most, then "+"); 3p-A: a pencil after the
                    // name of a tab you renamed yourself, so you can tell it will not follow the agent's title.
                    const subs: u32 = if (runtime.settings.subagent_dots) agents.subCount(w, id) else 0;
                    const sd = z(5);
                    const dots_n: u32 = @min(subs, 5);
                    const dots_w: f64 = if (subs == 0) 0 else @as(f64, @floatFromInt(dots_n)) * (sd + z(3)) + (if (subs > 5) z(10) else 0) + z(4);
                    const pencil = runtime.settings.tab_follow_title and t.user_title != null;
                    const pencil_w: f64 = if (pencil) z(16) else 0;
                    // C5: the login's name in a small chip for a Claude tab on an extra account.
                    const chip_txt: ?[]const u8 = agents.accountChip(w, id);
                    const chip_w: f64 = if (chip_txt) |c| @min(draw.textWidth(c, fs_c, .medium), z(70)) + z(10) + z(4) else 0;
                    const extra_w = dots_w + pencil_w + chip_w;
                    const room = @max(0, text_right - cue_w - el_w - extra_w - name_x);
                    const name_w = @min(draw.textWidth(title, z(look.font.body), .rounded), room);
                    var ex = name_x + name_w + z(4);
                    if (pencil and room > z(30)) {
                        draw.symbolAt("pencil", ex + z(6), line_cy, z(10), look.weight.regular, pal.tertiary, 1);
                        ex += pencil_w;
                    }
                    if (chip_txt) |c| if (room > z(40)) {
                        const cw = chip_w - z(4);
                        draw.pill(.{ .x = ex, .y = line_cy - z(S.pill_h) / 2, .w = cw, .h = z(S.pill_h) }, c, fs_c, pal.accent, 0.18, pal.accent);
                        ex += chip_w;
                    };
                    if (subs > 0 and room > z(30)) {
                        var di: u32 = 0;
                        while (di < dots_n) : (di += 1) {
                            fillDot(ex + sd / 2, line_cy, sd, agentbar.providerColor(ag.provider));
                            ex += sd + z(3);
                        }
                        if (subs > 5) draw.textMid("+", ex, line_cy, z(10), z(look.font.caption), pal.tertiary, .regular);
                    }
                    // 2a-B: a one-line agent row ends in its folder, grey, when 60 points are left (the live tool is in the tooltip).
                    var title_room = room;
                    if (!tall and runtime.settings.sidebar_compact) if (w.model.activeCwd(id)) |cwd| {
                        const tw = name_w + 2;
                        if (room - tw > z(60)) {
                            var pbuf2: [64]u8 = undefined;
                            title_room = tw;
                            draw.textCut(program.shortPath(&pbuf2, cwd, fsutil.home()), .head, name_x + tw + extra_w + z(look.space.md), line_cy, room - tw - z(look.space.md), z(look.font.label), pal.tertiary);
                        }
                    };
                    draw.textMid(title, name_x, line_cy, title_room, z(look.font.body), label_color, face);
                    // The model's name follows the title in tertiary when there is room for it.
                    if (tall) if (ag.model) |mname| {
                        const mx = name_x + name_w + z(look.space.md);
                        const mw = name_x + room - mx;
                        if (mw > z(S.model_min_w)) draw.textMid(mname, mx, line_cy, mw, fs_c, pal.tertiary, .regular);
                    };
                    if (tall) draw.textMid(ag.b, name_x, ytop + z(S.agent_line1_y), @max(0, name_right - name_x), z(look.font.label), if (needs) pal.warning else pal.tertiary, .regular);
                } else {
                    // A terminal row ends in its folder's branch, a dot for uncommitted changes and the pull request number.
                    const shown_right = if (runtime.settings.tab_git and file_path == null) drawGit(w, id, name_x, cy, text_right, pal) else text_right;
                    const avail = @max(0, shown_right - name_x);
                    // A row with a program also shows its folder in grey after the title, when 60 points are left for it.
                    var title_room = avail;
                    var path_text: []const u8 = "";
                    var pbuf: [64]u8 = undefined;
                    if (prog != null) if (w.model.activeCwd(id)) |cwd| {
                        const tw = draw.textWidth(title, z(look.font.body), .rounded) + 2;
                        if (avail - tw > z(60)) {
                            title_room = tw;
                            path_text = program.shortPath(&pbuf, cwd, fsutil.home());
                        }
                    };
                    draw.textMid(title, name_x, cy, title_room, z(look.font.body), label_color, face);
                    if (path_text.len > 0) draw.textCut(path_text, .head, name_x + title_room + z(look.space.md), cy, avail - title_room - z(look.space.md), z(look.font.label), pal.tertiary);
                }
                // A file with unsaved edits shows a dot where the close mark is, until the pointer is over the close mark.
                if (t.pinned) draw.symbolAt("pin.fill", close_cx, cy, z(look.font.glyph_close), look.weight.regular, if (hovered or active) pal.accent else pal.tertiary, 1) else if (t.isDirty() and !hovered) fillDot(close_cx, cy, z(S.tab_dirty), if (active) pal.text else pal.secondary) else if (show_close) draw.symbolAt("xmark", close_cx, cy, z(look.font.glyph_close), look.weight.bold, pal.secondary, 1);
            },
        }
    }
    drawDropMarks(w, b);
    drawMon(w, b);
    drawStrip(w, b);
}

/// A repository lookup finished: headings may appear or move rows, so rebuild rows and scroll bounds, not only redraw.
fn onRepoChange() void {
    for (window.wins.items) |w| if (!w.dead) reload(w);
}

pub fn onGitChange() void {
    for (window.wins.items) |w| if (!w.dead) {
        redraw(w);
        statusbar.redraw(w);
    };
}

/// The git suffix of a terminal row, drawn right to left from `right`: pull request, dot, branch.
/// Returns where the suffix starts (the title must end before it), or `right` when nothing is drawn.
/// Asks gitwatch for a fresh read; the read happens on its worker thread.
fn drawGit(w: *Win, id: ws.Id, name_x: f64, cy: f64, right: f64, pal: theme.Palette) f64 {
    const folder = w.model.activeCwd(id) orelse return right;
    gitwatch.on_change = onGitChange;
    gitwatch.touch(folder, runtime.settings.tab_git_pr);
    const info = gitwatch.lookup(folder) orelse return right;
    const room = right - name_x;
    if (room < z(S.git_min_row)) return right;
    const fs = z(look.font.caption);
    const gap = z(look.space.md);
    var x = right;
    if (info.pr > 0) {
        var pb: [12]u8 = undefined;
        const t = std.fmt.bufPrint(&pb, "#{d}", .{info.pr}) catch "";
        const pw = draw.textWidth(t, fs, .regular);
        x -= pw;
        draw.textMid(t, x, cy, pw + 2, fs, pal.accent, .regular);
        x -= gap;
    }
    if (info.dirty) {
        const d = z(S.point);
        x -= d / 2;
        fillDot(x, cy, d, pal.accent);
        x -= d / 2 + gap;
    }
    const bw = @min(draw.textWidth(info.branch, fs, .regular), room * S.git_max_share);
    x -= bw;
    draw.textCut(info.branch, .head, x, cy, bw, fs, pal.tertiary);
    return x - gap;
}

/// "● 2" ending at `right`, in colour `c`; returns where it starts, so the next item can end there.
fn drawGroupCount(right: f64, cy: f64, n: u32, c: theme.Color, pal: theme.Palette) f64 {
    _ = pal;
    var nb: [8]u8 = undefined;
    const label = std.fmt.bufPrint(&nb, "{d}", .{n}) catch "";
    const fs = z(look.font.label);
    const tw = draw.textWidth(label, fs, .medium);
    const tx = right - z(S.header_gap) - tw;
    draw.textMid(label, tx, cy, tw + 2, fs, c, .medium);
    const dot = z(S.point);
    const dx = tx - z(look.space.xs) - dot / 2;
    fillDot(dx, cy, dot, c);
    return dx - dot / 2;
}

fn groupMark(g: *const ws.Group, cx: f64, cy: f64, pal: theme.Palette) void {
    if (g.icon) |ic| {
        if (groupimage.draw(ic, .{ .x = cx - z(S.group_mark_box) / 2, .y = cy - z(S.group_mark_box) / 2, .w = z(S.group_mark_box), .h = z(S.group_mark_box) })) return;
        if (groupicon.isImage(ic) or std.mem.startsWith(u8, ic, groupicon.prefix)) return fillDot(cx, cy, z(S.group_dot), groupColor(g.color));
        const sz = z(look.font.group_emoji);
        text(ic, cx - z(S.group_mark_box) / 2, cy - (sz + 5) / 2 + 1, z(S.group_mark_box) + 4, sz, pal.text, false);
    } else fillDot(cx, cy, z(S.group_dot), groupColor(g.color));
}

/// The top bar sits over the scrolled rows: the collapse button (`sidebar.left`) at the left and, while the sidebar
/// is wide, the new-tab button (`plus`) at the right. Both match the title row's buttons: 30 square, a 13 point
/// medium symbol, the `surface` fill on hover. The cog and the rest live in the title row (ui/titlerow.zig).
fn drawStrip(w: *Win, b: u.Rect) void {
    const st = &w.side_state;
    const pal = window.palette;
    fillRect(.{ .x = 0, .y = 0, .w = b.w, .h = geometry.stripH() }, pal.sidebar, 1);
    const bs = z(S.strip_button);
    const bx = geometry.stripButtonX(b.w, w.collapsed);
    const by = z(S.strip_top);
    if (st.find_len > 0 and !w.collapsed) return drawFind(w, b);
    if (st.hover_strip) fillRound(.{ .x = bx, .y = by, .w = bs, .h = bs }, z(look.radius.control), pal.surface, 1);
    draw.symbolAt("sidebar.left", bx + bs / 2, by + bs / 2, z(S.strip_symbol), look.weight.medium, if (st.hover_strip) pal.text else pal.secondary, 1);
    if (w.collapsed) {
        // The rail's count: how many agents wait, in an amber chip on the button's corner.
        const wt = agents.waiting(w);
        if (wt.count > 0) {
            var nb: [8]u8 = undefined;
            const label = std.fmt.bufPrint(&nb, "{d}", .{wt.count}) catch "";
            const fs = z(look.font.caption);
            const cw = @max(z(S.chip_h), draw.pillWidth(label, fs, z(S.chip_pad)));
            draw.pill(.{ .x = b.w - cw - z(look.space.xs), .y = by - z(look.stroke.hairline), .w = cw, .h = z(S.chip_h) }, label, fs, pal.warning, 1, pal.accent_fg);
        }
        return;
    }
    const px = geometry.plusButtonX(b.w);
    if (st.hover_plus) fillRound(.{ .x = px, .y = by, .w = bs, .h = bs }, z(look.radius.control), pal.surface, 1);
    draw.symbolAt("plus", px + bs / 2, by + bs / 2, z(S.strip_symbol), look.weight.medium, if (st.hover_plus) pal.text else pal.secondary, 1);
}

/// The type-to-find field: the query on a raised pill, in the strip's place, with a note when no tab matches.
fn drawFind(w: *Win, b: u.Rect) void {
    const pal = window.palette;
    const h = z(S.find_h);
    const r = u.Rect{ .x = z(S.list_pad), .y = (geometry.stripH() - h) / 2, .w = b.w - 2 * z(S.list_pad), .h = h };
    fillRound(r, z(look.radius.control), pal.surface, 1);
    draw.strokeRound(r, z(look.radius.control), pal.accent, 1, look.stroke.emphasis);
    draw.symbolAt("magnifyingglass", r.x + z(look.space.xl), r.y + h / 2, z(S.strip_symbol), look.weight.medium, pal.accent, 1);
    const tx = r.x + z(look.space.xl) + z(look.space.xxxl);
    draw.textMid(w.side_state.findText(), tx, r.y + h / 2, r.x + r.w - tx - z(look.space.md), z(look.font.body), pal.text, .regular);
    if (w.rows.items.len == 0) draw.textMid("No tab matches", z(S.list_pad) + z(look.space.xl), geometry.stripH() + z(look.space.xxxxl), b.w - 2 * z(S.list_pad), z(look.font.label), pal.tertiary, .regular);
}

fn drawDropMarks(w: *Win, b: u.Rect) void {
    const st = &w.side_state;
    if (!st.dragging) return;
    const pal = window.palette;
    const rows = w.rows.items;
    const n = rows.len;
    if (st.drag_row >= n) return;
    const dragged = rows[st.drag_row];
    const pad = z(S.list_pad);
    const radius = z(look.radius.control);
    // The dragged row follows the pointer at 85 percent.
    const gh = geometry.rowHeight(rows, st.drag_row);
    const gy = st.pointer.y - gh / 2;
    fillRound(.{ .x = pad, .y = gy, .w = b.w - 2 * pad, .h = gh }, radius, pal.surface_raised, look.alpha.drag_ghost);
    const label: []const u8 = switch (dragged) {
        .tab => |id| w.model.displayTitle(id),
        .header => |gid| if (w.model.group(gid)) |g| g.name else "",
    };
    if (!w.collapsed) draw.textMid(label, pad + z(S.mark_x), gy + gh / 2, b.w - 2 * pad - 2 * z(S.mark_x), z(look.font.body), pal.text, .regular);
    const t = st.target orelse return;
    // Holding a tab over another: its outline and wash, in the colour of its group or of the group
    // that would be made (3.4 row 26).
    if (dragged == .tab and st.dwell_on and t.row < n and rows[t.row] == .tab) {
        const id = rows[t.row].tab;
        const c = if (w.model.groupOf(id)) |g| groupColor(w.model.group(g).?.color) else groupColor(w.model.firstUnusedColor());
        dwellOutline(rows, t.row, st.scroll, b.w, c, if (w.model.groupOf(id) != null) z(S.member_indent) else 0);
        return;
    }
    var line_row: usize = undefined;
    var below = false;
    if (dragged == .header) {
        const gap = w.model.groupGap(rows, t.row, st.after);
        line_row = itemFirstRow(w, gap);
    } else {
        line_row = t.row;
        below = st.after;
        if (t.zone == .onto and t.row < n and rows[t.row] == .header) {
            dwellOutline(rows, t.row, st.scroll, b.w, groupColor(w.model.group(rows[t.row].header).?.color), 0);
            return;
        }
    }
    // Accent, 1.5 points, a capsule across the row, centred in the 4 point gap between two rows.
    const edge = geometry.rowTop(rows, line_row, st.scroll);
    const y = if (below and line_row < n) edge + geometry.rowHeight(rows, line_row) + geometry.rowGap() / 2 else edge - geometry.rowGap() / 2;
    draw.fillCapsule(.{ .x = pad, .y = y - look.stroke.emphasis / 2, .w = b.w - 2 * pad, .h = look.stroke.emphasis }, pal.accent, 1);
}

/// `inset` is a member row's 10 point inset: The reference design's outline is part of the tab item, inside it.
fn dwellOutline(rows: []const ws.Row, row: usize, scroll: f64, width: f64, c: theme.Color, inset: f64) void {
    const pad = z(S.list_pad);
    const r = u.Rect{ .x = pad + inset, .y = geometry.rowTop(rows, row, scroll), .w = width - 2 * pad - inset, .h = geometry.rowHeight(rows, row) };
    const radius = z(look.radius.control);
    fillRound(r, radius, c, look.alpha.group_target);
    draw.strokeDashed(r, radius, c, 1, look.stroke.outline, look.stroke.dash_on, look.stroke.dash_off);
}

// Tooltips (M9): one rectangle over the whole view; the text depends on the point.

/// The file a tab shows no longer exists. shortcut: one stat per drawn file row per frame, no watcher; upgrade
/// with a cached flag when a file-heavy sidebar shows cost.
pub fn fileGone(path: []const u8) bool {
    var pb: [1024]u8 = undefined;
    const z0 = std.fmt.bufPrintSentinel(&pb, "{s}", .{path}, 0) catch return false;
    return !@import("../agent/fsutil.zig").exists(z0);
}

var tip_buf: [1200]u8 = undefined;

/// A terminal or agent tab's tooltip: the title, the folder with its git branch, the agent with its running time, the session.
/// The state line is added where the row does not show it (the collapsed rail, a compact row).
fn richTip(w: *Win, id: ws.Id) ?[]const u8 {
    const t = w.model.tab(id) orelse return null;
    if (t.isBoard()) return null;
    // The tooltip is asked for at every pointer move: the text, with its read of `.git/HEAD`, is rebuilt every 2 seconds.
    const now = fsutil.now();
    if (rich.uid == w.uid and rich.tab == id and now - rich.at < 2 and rich.len > 0) return rich_buf[0..rich.len];
    var db: [192]u8 = undefined;
    const ag = agents.sidebarInfo(w, id, &db);
    var info = tabtip.Info{ .title = w.model.displayTitle(id), .folder = w.model.activeCwd(id), .home = fsutil.home() };
    var bb: [128]u8 = undefined;
    var prb: [220]u8 = undefined;
    if (info.folder) |f| {
        if (runtime.settings.tab_git) if (gitwatch.lookup(f)) |g| {
            info.branch = g.branch;
            info.dirty = g.dirty;
            if (g.pr > 0) info.pr_line = std.fmt.bufPrint(&prb, "#{d}{s}{s}{s}{s}", .{ g.pr, if (g.pr_title.len > 0) " \u{b7} " else "", g.pr_title, if (g.ci != .none) " \u{b7} " else "", gitstatus.ciText(g.ci) }) catch null;
        };
        if (info.branch == null) info.branch = tabtip.branchOf(f, &bb);
    }
    var line: [160]u8 = undefined;
    if (agents.entryOfTab(w, id)) |e| if (e.reading()) |r| {
        const name: []const u8 = state_mod.nameOf(r.provider);
        info.agent = if (r.modelName()) |m| (std.fmt.bufPrint(&line, "{s} \u{b7} {s}", .{ name, m }) catch name) else name;
        if (e.attached_at > 0) info.running_secs = fsutil.now() - e.attached_at;
        info.session = r.sessionId();
        if (ag) |a| if (w.collapsed or a.compact) {
            info.state_line = a.b;
        };
    };
    var out = tabtip.format(&rich_buf, info);
    // Round 2: the listening ports of the tab in front (3a-B) and the sub-agents of an agent (3b-B).
    if (runtime.settings.status_ports and id == w.model.active) {
        const pl = ports_agent.of(w.uid, id);
        if (pl.len > 0) {
            var n = out.len;
            for (pl) |p| {
                const piece = std.fmt.bufPrint(rich_buf[n..], "\nlistening :{d}{s}{s}", .{ p.port, if (p.name_len > 0) " \u{b7} " else "", p.nameText() }) catch break;
                n += piece.len;
            }
            out = rich_buf[0..n];
        }
    }
    if (runtime.settings.subagent_dots) if (agents.entryOfTab(w, id)) |e| if (agents.subCount(w, id) > 0) {
        var sub_rows: [5]subagents.Row = undefined;
        const subs = agents.subAgentCached(e, &sub_rows);
        var n = out.len;
        for (subs) |r| {
            var lb: [64]u8 = undefined;
            const piece = std.fmt.bufPrint(rich_buf[n..], "\nsub-agent {s}", .{subagents.label(&lb, r, now)}) catch break;
            n += piece.len;
        }
        out = rich_buf[0..n];
    };
    rich = .{ .uid = w.uid, .tab = id, .at = now, .len = out.len };
    return out;
}

var rich_buf: [1200]u8 = undefined;
var rich: struct { uid: u64 = 0, tab: ws.Id = 0, at: i64 = 0, len: usize = 0 } = .{};

fn tipFor(w: *Win, p: u.Point) ?[]const u8 {
    const b = w.side.getProperty(u.Rect, "bounds");
    if (rectHas(monPillRect(w, b), p)) return null; // it has its own card
    if (inMonBand(w, p)) return null;
    const h = geometry.hit(w.rows.items, b.w, w.collapsed, p.x, p.y, w.side_state.scroll);
    switch (h.part) {
        .none => return null,
        .strip => return if (w.collapsed) "Expand tabs" else "Collapse tabs to icons",
        .plus => return "New tab (⌘T)",
        .close => return switch (w.rows.items[h.row]) {
            .tab => |id| if (w.model.tab(id)) |t| (if (t.pinned) "Pinned (⌥⌘P unpins; Close Tab is in the tab menu)" else "Close tab") else null,
            .header => "Close group and its tabs",
        },
        .body => return switch (w.rows.items[h.row]) {
            // the reference design `TabItem.help`: a file tab adds its path under the title, and says when it is gone.
            .tab => |id| if (w.model.filePathOf(id)) |fp| std.fmt.bufPrint(&tip_buf, "{s}\n{s}{s}", .{
                w.model.displayTitle(id),
                if (!fileGone(fp)) "" else "Deleted on disk\n",
                fp,
            }) catch w.model.displayTitle(id) else richTip(w, id) orelse w.model.displayTitle(id),
            .header => |gid| if (w.model.group(gid)) |g| g.name else null,
        },
    }
}

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    return tipFor(w, p);
}

// Resource pill: CPU and memory at the bottom of the sidebar, a dark pill like the usage notch. Hovering it opens a card
// with every reading and its history graph (the last 60 samples, `sysmon.history`).

/// Height the pill takes at the bottom, with the gap above it. Zero when the sidebar is hidden.
/// B1: the status bar carries CPU and memory, so the sidebar has no footer pill.
fn monHidden() bool {
    return runtime.settings.calm_status_bar and runtime.settings.status_bar;
}

/// With the sidebar hidden and no status bar, the title row carries the reading (calm title only): it is sampled by `monTick`.
pub fn monInTitle(w: *Win) bool {
    return !w.sidebar_visible and !monHidden() and titlerow.calmOn();
}

fn monBand(w: *Win) f64 {
    if (!w.sidebar_visible or monHidden()) return 0;
    return z(S.mon_gap) + z(S.strip_button) + z(S.list_pad);
}

fn inMonBand(w: *Win, p: u.Point) bool {
    const b = w.side.getProperty(u.Rect, "bounds");
    return p.y >= b.h - monBand(w);
}

/// The pill: the strip button's square in the collapsed rail, the sidebar's width (less its padding) when expanded.
fn monPillRect(w: *Win, b: u.Rect) u.Rect {
    const s = z(S.strip_button);
    if (w.collapsed) return .{ .x = (b.w - s) / 2, .y = b.h - z(S.list_pad) - s, .w = s, .h = s };
    const pad = z(S.list_pad);
    // UI fix 6: a badge flush with the sidebar's left padding. R6-1 #3/#4: its width comes from the widest reading ("CPU 100% \u{b7} 99.9G"),
    // measured once per font size, so it does not change with the digits (the hover card's arrow stays on it) and no text is measured per mouse move.
    const full = b.w - 2 * pad;
    return .{ .x = pad, .y = b.h - pad - s, .w = @min(monPillTextW() + z(20), full), .h = s };
}

var mon_w_cache: struct { fs: f64 = 0, w: f64 = 0 } = .{};

fn monPillTextW() f64 {
    const fs = z(look.font.caption);
    if (mon_w_cache.fs != fs) mon_w_cache = .{ .fs = fs, .w = draw.textWidth(sysrate.badge_widest, fs, .digits) + 2 };
    return mon_w_cache.w;
}

fn monTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return; // the window is gone: the timer ends with it
    if (w.dead) return;
    u.onMainAfter(S.mon_interval_ms, ctx, monTick);
    // A covered or minimised window draws nothing anyone sees: no sample (IOKit, getifaddrs) and no redraw. The graphs
    // resume at the next tick after the window is shown again. shortcut: the whole sidebar redraws, not only the pill
    // (a partial redraw would drop `pulse_wanted` of the rows above it).
    // R4-3: the status bar label needs the sample even when the sidebar is hidden.
    if (!u.windowShown(w.ns) or !(w.sidebar_visible or monHidden() or monInTitle(w))) return;
    _ = sysmon.sample(u.nowMs());
    if (w.sidebar_visible) redraw(w) else if (monInTitle(w)) w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    if (monHidden()) statusbar.redraw(w);
    if (w.side_state.hover_mon or statusbar.badgeHot(w.uid)) overlay.refreshCard(w.ns);
}

fn rectHas(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn resources_bytes(buf: []u8, v: ?u64) []const u8 {
    return @import("../app/resources.zig").bytesText(buf, v);
}

const sym_gauge: [:0]const u8 = "gauge.with.dots.needle.33percent";
const sym_cpu: [:0]const u8 = "cpu";
const sym_mem: [:0]const u8 = "memorychip";
const sym_dr: [:0]const u8 = "arrow.down.doc";
const sym_dw: [:0]const u8 = "arrow.up.doc";
const sym_nd: [:0]const u8 = "arrow.down.circle";
const sym_nu: [:0]const u8 = "arrow.up.circle";

fn monPillColor(pal: theme.Palette) theme.Color {
    return if (pal.is_light) theme.Color.rgb(0x17, 0x1b, 0x1f) else theme.Color.rgb(0x08, 0x0b, 0x0d);
}

fn drawMon(w: *Win, b: u.Rect) void {
    if (!w.sidebar_visible or monHidden()) return;
    const pal = window.palette;
    const band = monBand(w);
    // The band hides the rows under it, so a scrolled row never shows through the pill.
    fillRect(.{ .x = 0, .y = b.h - band, .w = b.w, .h = band }, pal.sidebar, 1);
    const r = monPillRect(w, b);
    const hot = w.side_state.hover_mon;
    fillRound(r, r.h / 2, monPillColor(pal), 1);
    draw.strokeRound(r, r.h / 2, theme.Color.rgb(0xff, 0xff, 0xff), if (hot) 0.22 else 0.10, look.stroke.hairline);
    const ink = theme.Color.rgb(0xe8, 0xea, 0xee);
    const dim = theme.Color.rgb(0x9a, 0xa0, 0xa8);
    const cy = r.y + r.h / 2;
    if (w.collapsed) return draw.symbolAt(sym_gauge, r.x + r.w / 2, cy, z(S.strip_symbol), look.weight.medium, if (hot) ink else dim, 1);
    const rd = sysmon.latest();
    // UI fix 5: one short line, "CPU 12% \u{b7} 12.2G", from the same two second sample (no timer of its own).
    var lb: [40]u8 = undefined;
    const t = sysrate.badgeText(&lb, rd.cpu, rd.mem_used);
    const fs = z(look.font.caption);
    const room = r.w - z(20);
    if (t.len == 0 or room <= 0) return; // no sample yet: the pill stays text-sized and empty
    // A narrow sidebar gets "CPU 12%" instead of a clipped line.
    var sb: [16]u8 = undefined;
    const short = sysrate.badgeText(&sb, rd.cpu, null);
    const shown = if (!sysrate.fitsRoom(draw.textWidth(t, fs, .digits) + 2, room) and short.len > 0) short else t;
    const tw = @min(draw.textWidth(shown, fs, .digits) + 2, room);
    draw.textMid(shown, r.x + (r.w - tw) / 2, cy, tw, fs, ink, .digits); // the badge is text-sized, so this is its padding
}

// The hover card: each reading with its icon, label, value and history graph, in the dark card of the usage meter.

const MonRow = struct { sym: [:0]const u8, label: []const u8, value: []const u8, metric: sysmon.Metric, color: theme.Color, percent: bool };
var mon_vals: [6][40]u8 = undefined;
const mon_card_ops = overlay.CardOps{ .draw = monCardDraw, .click = monCardClick };
const mon_card_w: f64 = 264;
const mon_head: f64 = 36;
const mon_line_h: f64 = 18;
const mon_graph_h: f64 = 20;
const mon_row_gap: f64 = 8;
const mon_card_pad: f64 = 14;
/// A rate graph never scales below this, so idle noise does not fill the graph.
const mon_rate_floor: f64 = 100 * 1024;

/// The card's sizes, 12 percent smaller with "compact-usage" (its font too).
fn mk(v: f64) f64 {
    return v * sysrate.cardScale(runtime.settings.compact_usage);
}

fn monCardH() f64 {
    return z(mk(2 * mon_card_pad + mon_head + 6 * (mon_line_h + mon_graph_h + mon_row_gap))) - z(mk(mon_row_gap));
}

fn monRows(out: *[6]MonRow) void {
    const r = sysmon.latest();
    const mem = sysrate.memRowText(&mon_vals[1], r.mem_used, r.mem_total, r.memPercent(), runtime.settings.compact_usage);
    const teal = window.palette.accent;
    const blue = theme.Color.rgb(0x6a, 0xb7, 0xff);
    const orange = theme.Color.rgb(0xff, 0x9f, 0x6a);
    out[0] = .{ .sym = sym_cpu, .label = "CPU", .value = sysrate.percentText(&mon_vals[0], r.cpu), .metric = .cpu, .color = teal, .percent = true };
    out[1] = .{ .sym = sym_mem, .label = "Memory", .value = mem, .metric = .mem, .color = theme.Color.rgb(0xb8, 0x9c, 0xff), .percent = true };
    out[2] = .{ .sym = sym_dr, .label = "Disk read", .value = sysrate.rateText(&mon_vals[2], r.disk_read), .metric = .disk_read, .color = blue, .percent = false };
    out[3] = .{ .sym = sym_dw, .label = "Disk write", .value = sysrate.rateText(&mon_vals[3], r.disk_write), .metric = .disk_write, .color = orange, .percent = false };
    out[4] = .{ .sym = sym_nd, .label = "Network down", .value = sysrate.rateText(&mon_vals[4], r.net_down), .metric = .net_down, .color = blue, .percent = false };
    out[5] = .{ .sym = sym_nu, .label = "Network up", .value = sysrate.rateText(&mon_vals[5], r.net_up), .metric = .net_up, .color = orange, .percent = false };
}

fn monCardDraw(body: u.Rect) void {
    const white = theme.Color.rgb(0xf2, 0xf4, 0xf6);
    const grey = theme.Color.rgb(0x9a, 0xa0, 0xa8);
    const pad = z(mk(mon_card_pad));
    const w = body.w - 2 * pad;
    var y = body.y + pad;
    draw.symbolAt(sym_gauge, body.x + pad + z(11), y + z(mk(mon_head)) / 2, z(mk(18)), look.weight.medium, white, 1);
    draw.textMid("System usage", body.x + pad + z(30), y + z(mk(mon_head)) / 2, w - z(30), z(mk(15)), white, .semibold);
    y += z(mk(mon_head));
    var rows: [6]MonRow = undefined;
    monRows(&rows);
    for (rows) |row| {
        const cy = y + z(mk(mon_line_h)) / 2;
        // Icon column, label, and the value right-aligned: the same x for every row.
        draw.symbolAt(row.sym, body.x + pad + z(8), cy, z(mk(12)), look.weight.regular, grey, 1);
        const vw = @min(draw.textWidth(row.value, z(mk(12)), .digits), w - z(mk(84)));
        draw.textMid(row.label, body.x + pad + z(26), cy, w - z(26) - vw - z(8), z(mk(12)), grey, .regular);
        draw.textMid(row.value, body.x + body.w - pad - vw, cy, vw + 2, z(mk(12)), white, .digits);
        const g = u.Rect{ .x = body.x + pad, .y = y + z(mk(mon_line_h)) + z(2), .w = w, .h = z(mk(mon_graph_h)) - z(2) };
        draw.fillRound(g, z(4), theme.Color.rgb(0xff, 0xff, 0xff), 0.05);
        const vals = sysmon.history(row.metric).items();
        var top: f64 = 100;
        if (!row.percent) {
            top = mon_rate_floor;
            for (vals) |v| top = @max(top, @as(f64, @floatFromInt(v)));
        }
        draw.sparkline(g, vals, top, sysmon.hist_len, row.color);
        y += z(mk(mon_line_h + mon_graph_h + mon_row_gap));
    }
}

fn monCardClick(_: u.Point) void {}

fn monCardShow(w: *Win, view: objc.Object) void {
    monCardShowAt(w, view, monPillRect(w, view.getProperty(u.Rect, "bounds")));
}

/// The card anchored on `r`, a rectangle of `view` (the sidebar's pill, or the status bar's badge).
fn monCardShowAt(w: *Win, view: objc.Object, r: u.Rect) void {
    const hb = overlay.hostFor(w.ns) orelse return;
    const a = overlay.rectToHost(hb, view, r);
    overlay.showCard(w.ns, a, z(mk(mon_card_w)), monCardH(), &mon_card_ops);
}

/// The status bar badge's hover: the same card, opened and kept as the sidebar pill does.
pub fn monCardHover(w: *Win, view: objc.Object, r: u.Rect, entering: bool) void {
    if (entering) {
        if (overlay.cardShown(w.ns, &mon_card_ops)) overlay.cardKeep(w.ns) else monCardShowAt(w, view, r);
    } else overlay.cardLeave(w.ns);
}

pub fn monCardKeep(w: *Win) void {
    overlay.cardKeep(w.ns);
}

// Mouse

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn hitAt(w: *Win, p: u.Point) geometry.Hit {
    const width = w.side.getProperty(u.Rect, "bounds").w;
    if (inMonBand(w, p)) return .{};
    return geometry.hit(w.rows.items, width, w.collapsed, p.x, p.y, w.side_state.scroll);
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    if (st.editing != null) finishEdit(w, true);
    const p = pointOf(self, event);
    const h = hitAt(w, p);
    // The field covers the strip's buttons: a click there ends the query instead.
    if (st.find_len > 0 and (h.part == .strip or h.part == .plus)) {
        clearFind(w);
        st.down = null;
        return;
    }
    st.down = .{ .p = p, .row = if (h.part == .body or h.part == .close) h.row else null, .strip = h.part == .strip, .plus = h.part == .plus, .close = h.part == .close, .clicks = u.obj(event).getProperty(i64, "clickCount") };
    st.dragging = false;
}

fn mouseDragged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const down = st.down orelse return;
    const row = down.row orelse return; // a press on the strip or on empty space never drags
    if (st.find_len > 0) return; // the filtered list is not the order a drop would change
    const p = pointOf(self, event);
    st.pointer = p;
    if (!st.dragging) {
        if (!geometry.dragStarted(p.x - down.p.x, p.y - down.p.y) or down.close) return;
        st.dragging = true;
        st.drag_row = row;
        st.target = null;
    }
    // Over a shown board a chat tab lands on it where the ghost shows, as from the strip.
    st.over_board = false;
    if (down.row != null and st.drag_row < w.rows.items.len) switch (w.rows.items[st.drag_row]) {
        .tab => |id| {
            const active_board = if (w.model.tab(w.model.active)) |t| t.isBoard() else false;
            const dragged_board = if (w.model.tab(id)) |t| t.isBoard() else true;
            if (active_board and !dragged_board) st.over_board = boardui.incomingHover(w, id, u.obj(self), p);
        },
        .header => {},
    };
    if (st.over_board) {
        st.target = null;
        st.dwell_on = false;
        st.dwell_gen += 1;
        return redraw(w);
    }
    updateDrag(w, p);
}

fn lowerHalf(rows: []const ws.Row, y: f64, scroll: f64, row: usize) bool {
    if (row >= rows.len) return true;
    const f = (y - geometry.rowTop(rows, row, scroll)) / (geometry.rowHeight(rows, row) + geometry.rowGap());
    return f >= 0.5;
}

fn updateDrag(w: *Win, p: u.Point) void {
    const st = &w.side_state;
    const t = geometry.targetAt(p.y, st.scroll, w.rows.items);
    st.after = t.zone == .after or (t.zone == .onto and lowerHalf(w.rows.items, p.y, st.scroll, t.row));
    const moved = st.target == null or st.target.?.row != t.row or st.target.?.zone != t.zone;
    st.target = t;
    if (moved) {
        st.dwell_on = false;
        st.dwell_gen += 1;
        tick(look.haptic.alignment);
        const rows = w.rows.items;
        // Holding a tab over the middle of another tab groups them (T11).
        if (t.zone == .onto and t.row < rows.len and rows[t.row] == .tab and rows[st.drag_row] == .tab and rows[t.row].tab != rows[st.drag_row].tab) {
            dwell_win = w;
            u.onMainAfter(geometry.dwell_ms, @ptrFromInt(st.dwell_gen + 1), dwellFired);
        }
    }
    redraw(w);
}

var dwell_win: ?*Win = null;

fn dwellFired(ctx: ?*anyopaque) callconv(.c) void {
    const w = dwell_win orelse return;
    if (w.dead) return;
    const st = &w.side_state;
    if (!st.dragging or st.dwell_gen + 1 != @intFromPtr(ctx.?)) return;
    st.dwell_on = true;
    tick(look.haptic.level_change);
    redraw(w);
}

/// Haptic feedback, only felt on a trackpad. Three patterns (M10): alignment on each new drop spot,
/// level change when the group dwell fires, generic on a group drop.
fn tick(pattern: i64) void {
    const perf = u.cls("NSHapticFeedbackManager").msgSend(objc.Object, "defaultPerformer", .{});
    perf.msgSend(void, "performFeedbackPattern:performanceTime:", .{ pattern, @as(u64, 0) });
}

fn mouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const down = st.down orelse return;
    st.down = null;
    _ = event;
    if (st.dragging and st.over_board) {
        st.dragging = false;
        st.over_board = false;
        if (st.drag_row < w.rows.items.len) switch (w.rows.items[st.drag_row]) {
            .tab => |id| if (boardui.incomingDrop(w, id, u.obj(self), st.pointer)) window.changed(w),
            .header => {},
        };
        _ = boardui.incomingClear(w);
        st.target = null;
        redraw(w);
        return;
    }
    if (st.dragging) {
        st.dragging = false;
        const grouped = st.dwell_on;
        const new_group = drop(w);
        if (grouped) tick(look.haptic.generic);
        st.target = null;
        st.dwell_on = false;
        st.dwell_gen += 1;
        window.changed(w);
        if (new_group) |g| deferRename(w, true, g);
        return;
    }
    click(w, down);
}

/// Performs the drop in the model. Returns the id of a group this drop created.
fn drop(w: *Win) ?ws.Id {
    const st = &w.side_state;
    const t = st.target orelse return null;
    const rows = w.rows.items;
    if (st.drag_row >= rows.len) return null;
    switch (rows[st.drag_row]) {
        .tab => |id| {
            if (st.dwell_on and t.row < rows.len and rows[t.row] == .tab) {
                const target = rows[t.row].tab;
                const had = w.model.groupOf(target) != null;
                const gid = w.model.groupOnto(id, target) catch return null;
                return if (had) null else gid;
            }
            if (t.zone == .onto and t.row < rows.len and rows[t.row] == .header) {
                const gid = rows[t.row].header;
                const len = if (w.model.group(gid)) |g| g.tabs.items.len else 0;
                w.model.moveTab(id, .{ .group = .{ .id = gid, .index = len } }) catch {};
                return null;
            }
            w.model.moveTab(id, w.model.dropPlace(rows, t.row, st.after)) catch {};
        },
        .header => |gid| w.model.moveGroup(gid, w.model.groupGap(rows, t.row, st.after)) catch {},
    }
    return null;
}

fn click(w: *Win, down: Down) void {
    const rows = w.rows.items;
    if (down.strip) return commands.toggleCollapsed(w);
    if (down.plus) return commands.newTab(w);
    const row = down.row orelse {
        clearFind(w);
        return focusBack(w);
    };
    // A click ends the query; the row clicked was read from the filtered list first.
    const target = rows[row];
    w.side_state.find_len = 0;
    switch (target) {
        .tab => |id| {
            // A pinned tab shows a pin where the close mark is; closing it goes through the menu.
            if (down.close and !(w.model.tab(id) orelse return).pinned) return commands.closeTabUser(w, id);
            commands.selectTab(w, id);
            if (down.clicks >= 2) deferRename(w, false, id);
        },
        .header => |gid| {
            if (down.close) return commands.closeGroupUser(w, gid);
            const g = w.model.group(gid) orelse return;
            w.model.setFolded(gid, !g.folded);
            window.changed(w);
            if (down.clicks >= 2) deferRename(w, true, gid);
        },
    }
}

fn focusBack(w: *Win) void {
    window.focusActive(w);
}

fn rightMouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    if (inMonBand(w, p)) return;
    if (hitAt(w, p).part == .plus) return @import("titlerow.zig").plusMenu(w, u.obj(self), p);
    const row = geometry.rowAt(p.y, w.side_state.scroll, w.rows.items) orelse return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const items = buildItems(arena.allocator(), w, row) orelse return;
    overlay.showMenu(w.ns, u.obj(self), pointOf(self, event), items, w, menuPicked);
}

fn mouseMoved(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const p = pointOf(self, event);
    const h = hitAt(w, p);
    const row: ?usize = if (h.part == .body or h.part == .close) h.row else null;
    const strip = h.part == .strip;
    const plus = h.part == .plus;
    const mon = !monHidden() and rectHas(monPillRect(w, u.obj(self).getProperty(u.Rect, "bounds")), p);
    if (row != st.hover or strip != st.hover_strip or plus != st.hover_plus or mon != st.hover_mon) {
        if (mon and !st.hover_mon) (if (overlay.cardShown(w.ns, &mon_card_ops)) overlay.cardKeep(w.ns) else monCardShow(w, u.obj(self))) else if (mon) overlay.cardKeep(w.ns) else if (st.hover_mon) overlay.cardLeave(w.ns);
        st.hover_mon = mon;
        st.hover = row;
        st.hover_strip = strip;
        st.hover_plus = plus;
        redraw(w);
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    w.side_state.hover = null;
    w.side_state.hover_strip = false;
    w.side_state.hover_plus = false;
    if (w.side_state.hover_mon) overlay.cardLeave(w.ns);
    w.side_state.hover_mon = false;
    redraw(w);
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const h = u.obj(self).getProperty(u.Rect, "bounds").h - monBand(w);
    st.scroll = std.math.clamp(st.scroll - u.obj(event).getProperty(f64, "scrollingDeltaY"), 0, geometry.maxScroll(w.rows.items, h));
    redraw(w);
}

// Context menu: the kit draws it; the tags are the same as the old NSMenu's.

const Item = overlay.Item;

fn sub(a: std.mem.Allocator, n: usize) []Item {
    return a.alloc(Item, n) catch &.{};
}

/// Set while the strip builds a tab menu, so `buildItems` picks the strip's account switch.
var menu_from_strip = false;

fn buildItems(a: std.mem.Allocator, w: *Win, row: usize) ?[]const Item {
    const st = &w.side_state;
    var out: std.ArrayList(Item) = .empty;
    switch (w.rows.items[row]) {
        .tab => |id| {
            const t = w.model.tab(id) orelse return null;
            st.menu = .{ .is_group = false, .id = id };
            // the reference design `TabItem` menu (WorkspaceView.swift:1514-1560): Keep Open for a preview tab, Rename, Tab Icon,
            // Tab Colour, then the group entries, then Close Tab.
            if (t.isPreview()) out.append(a, .{ .title = "Keep Open", .tag = T_KEEP }) catch return null;
            // the reference design enables Rename for chats only and offers Icon, Colour and Attach there only: a terminal or agent
            // tab is the chat here; a file tab has no name of its own, a board keeps Rename (it has no other way).
            const chat_like = !t.isBoard() and !(t.panes.root.* == .leaf and t.panes.root.leaf.kind == .file);
            out.append(a, .{ .title = "Rename…", .enabled = t.isBoard() or chat_like, .tag = T_RENAME }) catch return null;
            out.append(a, .{ .title = if (t.pinned) "Unpin Tab" else "Pin Tab", .tag = T_PIN, .key = "\u{2325}\u{2318}P" }) catch return null;
            if (runtime.settings.tab_mute) out.append(a, .{ .title = if (notifications.isMuted(w, id)) "Unmute Notifications" else "Mute Notifications", .tag = T_MUTE }) catch return null;
            if (agents.entryOfTab(w, id)) |e| {
                const subs = agents.subAgentList(a, e);
                if (subs.len > 0) {
                    const kids = sub(a, subs.len);
                    for (subs, 0..) |r, i| {
                        const lb = a.alloc(u8, 64) catch return null;
                        kids[i] = .{ .title = subagents.label(lb, r, @import("../agent/fsutil.zig").now()), .tag = T_SUB + @as(i64, @intCast(i)) };
                    }
                    out.append(a, .{ .title = "Open Sub-agent Transcript", .children = kids }) catch return null;
                }
            }
            acctmenu.append(a, &out, w, id, T_MOVE, T_SWITCH, if (menu_from_strip) .tabstrip else .sidebar) catch return null;
            if (chat_like) {
                const icons = sub(a, presets.len + 2);
                for (presets, 0..) |e, i| icons[i] = .{ .title = e, .tag = T_ICON + @as(i64, @intCast(i)), .checked = if (t.icon) |cur| std.mem.eql(u8, cur, e) else false };
                icons[presets.len] = .{ .title = "Other…", .tag = T_ICON - 2 };
                icons[presets.len + 1] = .{ .title = "None", .tag = T_ICON - 1, .checked = t.icon == null };
                out.append(a, .{ .title = "Tab Icon", .children = icons }) catch return null;
                const colors = sub(a, color_names.len + 2);
                for (color_names, 0..) |n, i| colors[i] = .{ .title = n, .tag = T_COLOR + @as(i64, @intCast(i)), .checked = t.color != null and t.color.? == i, .tint = groupColor(@intCast(i)) };
                colors[color_names.len] = .{ .rule = true };
                colors[color_names.len + 1] = .{ .title = "Default", .tag = T_COLOR - 1, .checked = t.color == null };
                out.append(a, .{ .title = "Tab Colour", .children = colors }) catch return null;
            }
            // A tab goes onto a board: into one of its sections, or a new one.
            st.attach_n = 0;
            if (chat_like) for (w.model.items.items) |it| {
                const tabs: []const ws.Tab = switch (it) {
                    .tab => |*x| @as([*]const ws.Tab, @ptrCast(x))[0..1],
                    .group => |g| g.tabs.items,
                };
                for (tabs) |bt| {
                    if (!bt.isBoard() or st.attach_n + 40 > st.attach.len) continue;
                    var kids: std.ArrayList(Item) = .empty;
                    var sids: std.ArrayList(ws.Id) = .empty;
                    bt.panes.sectionIds(&sids) catch return null;
                    for (sids.items) |sid| {
                        const sec = bt.panes.findSection(sid) orelse continue;
                        if (st.attach_n >= st.attach.len) break;
                        st.attach[st.attach_n] = .{ .board = bt.id, .section = sid };
                        kids.append(a, .{ .title = a.dupe(u8, sec.name) catch return null, .tag = T_ATTACH + @as(i64, @intCast(st.attach_n)) }) catch return null;
                        st.attach_n += 1;
                    }
                    sids.deinit(gpa);
                    if (st.attach_n >= st.attach.len) continue;
                    st.attach[st.attach_n] = .{ .board = bt.id, .section = 0 };
                    kids.append(a, .{ .rule = true }) catch return null;
                    kids.append(a, .{ .title = "New Section", .tag = T_ATTACH + @as(i64, @intCast(st.attach_n)) }) catch return null;
                    st.attach_n += 1;
                    const label = std.fmt.allocPrint(a, "Attach to {s}", .{w.model.displayTitle(bt.id)}) catch return null;
                    out.append(a, .{ .title = label, .children = kids.items }) catch return null;
                }
            };
            out.append(a, .{ .rule = true }) catch return null;
            // "Add Tab to Group" (or "Move Tab to Group"): New Group, then the other groups, each in its colour.
            const own = w.model.groupOf(id);
            var into: std.ArrayList(Item) = .empty;
            into.append(a, .{ .title = "New Group", .tag = T_NEW_GROUP, .glyph = "plus" }) catch return null;
            var first_other = true;
            for (w.model.items.items, 0..) |it, gi| if (it == .group and (own == null or own.? != it.group.id)) {
                if (first_other) into.append(a, .{ .rule = true }) catch return null;
                first_other = false;
                const name = if (it.group.name.len > 0) it.group.name else color_names[it.group.color % 8];
                into.append(a, .{ .title = name, .tag = T_ADD_TO + @as(i64, @intCast(gi)), .tint = groupColor(it.group.color) }) catch return null;
            };
            out.append(a, .{ .title = if (own == null) "Add Tab to Group" else "Move Tab to Group", .children = into.items }) catch return null;
            if (own != null) out.append(a, .{ .title = "Remove from Group", .tag = T_REMOVE }) catch return null;
            out.append(a, .{ .rule = true }) catch return null;
            out.append(a, .{ .title = "Close Tab", .tag = T_CLOSE }) catch return null;
        },
        .header => |gid| {
            _ = w.model.group(gid) orelse return null;
            st.menu = .{ .is_group = true, .id = gid };
            // the reference design header menu (WorkspaceView.swift:1301-1309): the rest is in the editing popover.
            out.append(a, .{ .title = "Edit Group…", .tag = T_EDIT_GROUP }) catch return null;
            out.append(a, .{ .title = "New Tab in Group", .tag = T_NEW_IN_GROUP }) catch return null;
            out.append(a, .{ .title = "Ungroup", .tag = T_UNGROUP }) catch return null;
        },
    }
    if (runtime.settings.styled_menus) decorate(out.items, row < w.rows.items.len and w.rows.items[row] == .tab and w.rows.items[row].tab == w.model.active);
    return out.items;
}

/// N3: an icon before each entry that has none, and the shortcut where there is one. Entries are told by their tag.
/// The shortcut shows on Close Tab only for the active tab: ⌘W closes the active tab, not the row clicked (R4-9).
fn decorate(items: []Item, active_row: bool) void {
    for (items) |*it| {
        if (it.rule or it.glyph.len > 0) continue;
        switch (it.tag) {
            T_KEEP => it.glyph = "checkmark",
            T_RENAME, T_EDIT_GROUP => it.glyph = "pencil",
            T_PIN => it.glyph = "pin",
            T_MUTE => it.glyph = "bell.slash",
            T_NEW_IN_GROUP, T_NEW_GROUP => it.glyph = "plus",
            T_UNGROUP, T_REMOVE => it.glyph = "minus.circle",
            T_CLOSE => {
                it.glyph = "xmark";
                it.destructive = true;
                if (it.key.len == 0 and active_row) it.key = "\u{2318}W";
            },
            else => if (it.children.len > 0) {
                if (std.mem.eql(u8, it.title, "Tab Colour")) it.glyph = "paintpalette" else if (std.mem.eql(u8, it.title, "Tab Icon")) it.glyph = "face.smiling" else if (std.mem.endsWith(u8, it.title, "to Group")) it.glyph = "folder.badge.plus" else if (std.mem.startsWith(u8, it.title, "Attach to")) it.glyph = "square.grid.2x2" else if (std.mem.startsWith(u8, it.title, "Open Sub-agent")) it.glyph = "person.2";
            },
        }
    }
}

/// The context menu of a tab row, opened from another view (the horizontal strip). `p` is a point of `view`.
pub fn tabMenuAt(w: *Win, view: objc.Object, p: u.Point, row: usize) void {
    if (row >= w.rows.items.len or w.rows.items[row] != .tab) return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    // The account entries have their own switch for the strip (acct-entry-tabstrip).
    menu_from_strip = true;
    defer menu_from_strip = false;
    const items = buildItems(arena.allocator(), w, row) orelse return;
    overlay.showMenu(w.ns, view, p, items, w, menuPicked);
}

/// The context menu of a group row, as `tabMenuAt`: the editing popover of the reference design needs the sidebar's row, so
/// the strip gets the menu.
pub fn groupMenuAt(w: *Win, view: objc.Object, p: u.Point, row: usize) void {
    if (row >= w.rows.items.len or w.rows.items[row] != .header) return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const items = buildItems(arena.allocator(), w, row) orelse return;
    overlay.showMenu(w.ns, view, p, items, w, menuPicked);
}

fn menuPicked(ctx: ?*anyopaque, tag: i64) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    runMenu(w, tag);
}

const IconReq = struct { uid: u64, is_group: bool, id: ws.Id };

/// "Other…": one emoji typed in a prompt drawn by the kit.
fn askIcon(w: *Win, is_group: bool, id: ws.Id) void {
    const req = gpa.create(IconReq) catch return;
    req.* = .{ .uid = w.uid, .is_group = is_group, .id = id };
    overlay.prompt(w.ns, "Icon", "Type one emoji.", "", req, iconDone);
}

fn iconDone(ctx: ?*anyopaque, typed: ?[]const u8) void {
    const req: *IconReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(req);
    const s = typed orelse return;
    const w = window.byUid(req.uid) orelse return;
    const v: ?[]const u8 = if (s.len == 0) null else s;
    if (req.is_group) w.model.setGroupIcon(req.id, v) catch return else w.model.setIcon(req.id, v) catch return;
    window.changed(w);
}

/// "Edit Group…": the editing popover hangs from the group's header row in the sidebar.
fn editGroup(w: *Win, gid: ws.Id) void {
    const row = rowOfGroup(w, gid);
    const b = w.side.getProperty(u.Rect, "bounds");
    const pad = z(S.list_pad);
    const top = if (row) |r| geometry.rowTop(w.rows.items, r, w.side_state.scroll) else geometry.stripH();
    grouppop.show(w, gid, .{ .x = pad, .y = top, .w = b.w - 2 * pad, .h = z(S.header_h) });
}

/// Applies a context-menu choice to the row the menu was opened on.
pub fn runMenu(w: *Win, tag: i64) void {
    const target = w.side_state.menu orelse return;
    const m = &w.model;
    const id = target.id;
    switch (tag) {
        T_RENAME => beginRenameTab(w, id),
        T_KEEP => w.model.keepOpen(id),
        T_PIN => return commands.togglePin(w, id),
        T_MUTE => _ = notifications.toggleMute(w, id),
        T_EDIT_GROUP => return editGroup(w, id),
        T_SUB...T_SUB + 19 => return agents.openSubAgent(w, id, @intCast(tag - T_SUB)),
        T_MOVE...T_SWITCH + acctmenu.span - 1 => {
            _ = acctmenu.pick(w, id, tag, T_MOVE, T_SWITCH);
            return;
        },
        T_RENAME_GROUP => beginRenameGroup(w, id),
        T_NEW_GROUP => return commands.newGroupAround(w, id),
        T_REMOVE => m.removeFromGroup(id) catch {},
        T_CLOSE => return commands.closeTabUser(w, id),
        T_NEW_IN_GROUP => return commands.newTabInGroup(w, id),
        T_FOLD => if (m.group(id)) |g| m.setFolded(id, !g.folded),
        T_UNGROUP => m.ungroup(id) catch {},
        T_CLOSE_GROUP => return commands.closeGroupUser(w, id),
        T_COLOR - 1 => m.setColor(id, null),
        T_COLOR...T_COLOR + 7 => m.setColor(id, @intCast(tag - T_COLOR)),
        T_ICON - 1 => m.setIcon(id, null) catch {},
        T_ICON - 2 => return askIcon(w, false, id),
        T_ICON...T_ICON + 11 => m.setIcon(id, presets[@intCast(tag - T_ICON)]) catch {},
        T_GCOLOR...T_GCOLOR + 7 => m.setGroupColor(id, @intCast(tag - T_GCOLOR)),
        T_GICON + 99 => m.setGroupIcon(id, null) catch {},
        T_GICON + 98 => return askIcon(w, true, id),
        T_GICON + 97 => return groupimage.chooseFile(w, id),
        T_GICON...T_GICON + 11 => m.setGroupIcon(id, presets[@intCast(tag - T_GICON)]) catch {},
        T_ATTACH...T_ATTACH + 63 => {
            const k: usize = @intCast(tag - T_ATTACH);
            if (k >= w.side_state.attach_n) return;
            const tgt = w.side_state.attach[k];
            const bt = m.tab(tgt.board) orelse return;
            var section = tgt.section;
            m.stepBegin(tgt.board);
            defer m.stepEnd(tgt.board);
            if (section == 0) {
                var sids: std.ArrayList(ws.Id) = .empty;
                defer sids.deinit(gpa);
                bt.panes.sectionIds(&sids) catch return;
                if (sids.items.len == 0) return;
                section = m.addSection(tgt.board, sids.items[sids.items.len - 1], .horizontal, false) catch return;
            }
            m.attachTab(id, tgt.board, section) catch |e| return u.log("attach failed: {s}", .{@errorName(e)});
        },
        T_ADD_TO...T_ADD_TO + 200 => {
            const gi: usize = @intCast(tag - T_ADD_TO);
            if (gi < m.items.items.len and m.items.items[gi] == .group) {
                const g = &m.items.items[gi].group;
                m.moveTab(id, .{ .group = .{ .id = g.id, .index = g.tabs.items.len } }) catch {};
            }
        },
        else => {},
    }
    window.changed(w);
}

// Rename

pub fn rowOfTab(w: *Win, id: ws.Id) ?usize {
    for (w.rows.items, 0..) |r, i| if (r == .tab and r.tab == id) return i;
    return null;
}

pub fn rowOfGroup(w: *Win, id: ws.Id) ?usize {
    for (w.rows.items, 0..) |r, i| if (r == .header and r.header == id) return i;
    return null;
}

const RenameReq = struct { w: *Win, is_group: bool, id: ws.Id };

/// A rename started from a mouse handler begins after the event ends; AppKit ends an edit that
/// starts inside the mouse-up that triggered it.
pub fn deferRename(w: *Win, is_group: bool, id: ws.Id) void {
    const r = gpa.create(RenameReq) catch return;
    r.* = .{ .w = w, .is_group = is_group, .id = id };
    u.onMainAfter(50, r, runRename);
}

fn runRename(ctx: ?*anyopaque) callconv(.c) void {
    const r: *RenameReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(r);
    if (r.w.dead) return;
    if (r.is_group) beginRenameGroup(r.w, r.id) else beginRenameTab(r.w, r.id);
}

pub fn beginRenameTab(w: *Win, id: ws.Id) void {
    const row = rowOfTab(w, id) orelse return;
    beginRename(w, false, id, row, w.model.displayTitle(id));
}

pub fn beginRenameGroup(w: *Win, id: ws.Id) void {
    const row = rowOfGroup(w, id) orelse return;
    const g = w.model.group(id) orelse return;
    beginRename(w, true, id, row, g.name);
}

fn beginRename(w: *Win, is_group: bool, id: ws.Id, row: usize, current: []const u8) void {
    const st = &w.side_state;
    if (st.editing != null) finishEdit(w, true);
    if (w.collapsed or !w.sidebar_visible) {
        w.collapsed = false;
        w.sidebar_visible = true;
        window.applySidebar(w);
    }
    const b = w.side.getProperty(u.Rect, "bounds");
    const x: f64 = if (is_group) 6 + 8 + 10 + 6 + 14 + 6 else (if (w.model.groupOf(id) != null) 6 + 10 + 12 + 14 + 8 else 6 + 12 + 14 + 8);
    const pal = window.palette;
    // R1 with N1: in a calm row the field sits on the title line, in a rounded box the row draws (drawCalmTab).
    // With N1 off the calm frame still places the field on the title line, clear of the tile (R4-12), but draws no box.
    const calm_frame = runtime.settings.calm_rows and !is_group;
    const calm_edit = calm_frame and runtime.settings.inline_rename;
    const calm_x = (if (w.model.groupOf(id) != null) z(S.member_indent) else 0) + z(S.list_pad) + z(S.calm_pad) + z(S.calm_tile) + z(S.calm_gap);
    const frame = if (calm_frame)
        u.Rect{ .x = calm_x, .y = geometry.rowTop(w.rows.items, row, st.scroll) + geometry.rowHeight(w.rows.items, row) * 0.34 - z(12), .w = @max(z(40), b.w - calm_x - z(S.list_pad) - z(S.calm_pad) - z(6)), .h = z(24) }
    else
        u.Rect{ .x = x - 4, .y = geometry.rowTop(w.rows.items, row, st.scroll) + (geometry.rowHeight(w.rows.items, row) - 24) / 2, .w = b.w - x - 8, .h = 24 };
    const field = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:", .{frame});
    field.msgSend(void, "setStringValue:", .{u.strn(current).value});
    field.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{look.font.body}).value});
    field.msgSend(void, "setTextColor:", .{col(pal.text, 1).value});
    field.msgSend(void, "setBackgroundColor:", .{col(pal.surface_raised, 1).value});
    field.msgSend(void, "setDrawsBackground:", .{true});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setFocusRingType:", .{@as(u64, 1)}); // none
    field.msgSend(void, "setDelegate:", .{w.side.value});
    if (runtime.settings.inline_rename) {
        draw.styleInlineField(field, pal, look.font.body, !calm_edit);
        // Calm row: the row draws the box, the field is plain text inside it.
        if (calm_edit) field.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{@as(?*anyopaque, null)});
    }
    w.side.msgSend(void, "addSubview:", .{field.value});
    st.editing = .{ .field = field, .is_group = is_group, .id = id };
    focus.editor(field);
    u.log("rename: began on row {d}, first responder {s}", .{ row, u.utf8(w.ns.getProperty(objc.Object, "firstResponder").msgSend(objc.Object, "className", .{})) });
    // The field editor is now first responder; select its text without asking the field again.
    w.ns.getProperty(objc.Object, "firstResponder").msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
}

fn finishEdit(w: *Win, commit: bool) void {
    const st = &w.side_state;
    const e = st.editing orelse return;
    st.editing = null;
    u.log("rename: finish commit={} length={d}", .{ commit, u.utf8(e.field.msgSend(objc.Object, "stringValue", .{})).len });
    if (commit) {
        const s = u.utf8(e.field.msgSend(objc.Object, "stringValue", .{}));
        if (e.is_group) w.model.renameGroup(e.id, s) catch {} else w.model.setUserTitle(e.id, s) catch {};
    }
    e.field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    e.field.msgSend(void, "removeFromSuperview", .{});
    // Ends the +1 of `alloc` in `beginEdit`; autorelease, so the field outlives the editor that is still resigning.
    e.field.msgSend(void, "autorelease", .{});
    // The editor is still resigning; the model change and focus return follow right after.
    u.onMain(w, afterEdit);
}

fn afterEdit(ctx: ?*anyopaque) callconv(.c) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    window.changed(w);
}

fn textDidEnd(self: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const info = u.obj(note).msgSend(objc.Object, "userInfo", .{});
    const mv = info.msgSend(u.Id, "objectForKey:", .{u.str("NSTextMovement").value});
    u.log("rename: end editing notification, movement={d}, first responder {s}", .{ if (mv != null) u.obj(mv).msgSend(i64, "integerValue", .{}) else -1, u.utf8(w.ns.getProperty(objc.Object, "firstResponder").msgSend(objc.Object, "className", .{})) });
    finishEdit(w, true);
}

fn doCommand(self: u.Id, _: u.Sel, _: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const w = winOf(self) orelse return false;
    if (std.mem.eql(u8, std.mem.span(u.objc.c.sel_getName(sel)), "cancelOperation:")) {
        finishEdit(w, false);
        return true;
    }
    return false;
}
