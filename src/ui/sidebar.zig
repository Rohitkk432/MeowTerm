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
const focus = @import("focus.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const agentbar = @import("agentbar.zig");
const rowanim = @import("rowanim.zig");
const a11y = @import("a11y.zig");
const a11y_text = @import("a11y_text.zig");
const subagents = @import("../agent/subagents.zig");
const groupimage = @import("groupimage.zig");
const groupicon = @import("../model/groupicon.zig");
const textfile = @import("../model/textfile.zig");
const grouppop = @import("grouppop.zig");
const gpa = std.heap.c_allocator;

pub const Edit = struct { field: objc.Object, is_group: bool, id: ws.Id };

const Down = struct { p: u.Point, row: ?usize, strip: bool, plus: bool = false, close: bool, clicks: i64 };

pub const MenuTarget = struct { is_group: bool, id: ws.Id };

pub const State = struct {
    scroll: f64 = 0,
    hover: ?usize = null,
    hover_strip: bool = false,
    hover_plus: bool = false,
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
    /// Row glides and fades (KORE-LOOK M11).
    anim: rowanim.Tracker = .{},
    anim_ticking: bool = false,
    /// A working agent row drew its sliding underline in the last frame: the next frame is due (Kore `ActivityUnderline`).
    pulse_wanted: bool = false,
    pulse_ticking: bool = false,
};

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
    var keys: [512]u64 = undefined;
    var tops: [512]f64 = undefined;
    const n = @min(rows.len, keys.len);
    var y = geometry.rowTop(rows, 0, 0);
    for (rows[0..n], 0..) |r, i| {
        keys[i] = rowKey(r);
        tops[i] = y;
        y += geometry.pitch(rows, i);
    }
    const animate = !overlay.reduceMotion() and !st.dragging;
    const now = nowMs();
    st.anim.retarget(keys[0..n], tops[0..n], now, animate);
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
// Kore's twelve (Settings/TabLooks.swift:16), 3.4 row 27.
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
const T_COLOR = 100; // +0..7, 99 default
const T_ICON = 200; // +0..11, 199 none, 198 other
const T_GCOLOR = 300;
const T_GICON = 400; // 499 none, 498 other
const T_ADD_TO = 500; // + group index
const T_SUB = 800; // + sub-agent number (20 at most)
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
}

pub fn redraw(w: *Win) void {
    w.side.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The row list changed: keep the scroll position legal and redraw.
pub fn reload(w: *Win) void {
    syncTall(w);
    const h = w.side.getProperty(u.Rect, "bounds").h;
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
    // The kit draws the tooltip; `tooltipFor` answers by point.
    overlay.registerTooltip(view, tooltipFor);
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
        redraw(w);
    }
    return true;
}

/// Key codes: 126 Up, 125 Down, 36 Return, 76 Enter, 53 Escape.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    switch (u.obj(ev).msgSend(u16, "keyCode", .{})) {
        126 => commands.cycle(w, -1),
        125 => commands.cycle(w, 1),
        36, 76, 53 => window.focusPane(w),
        else => {},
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
pub fn drawTabMark(t: *const ws.Tab, ordinal: usize, cx: f64, cy: f64, active: bool, tint: theme.Color, agent_claude: ?bool, working: bool, board_state: agents.BoardState) void {
    const pal = window.palette;
    // Kore `TabMark`: a working chat shows the spinner, whatever its icon is; the logo or the emoji come back when it idles.
    // The spinner takes the CLI's colour: Claude's orange, the others plain white (Kore `WorkingSpinner.tint`).
    if (working) if (agent_claude) |claude| {
        const spin = if (claude) agentbar.claude_color else pal.text; // Kore multiplies a white image; on a light theme white would vanish (K4)
        return draw.spinner(cx, cy, z(look.space.xxl), spin, if (overlay.reduceMotion()) 0 else rowanim.spinnerStep(nowMs()));
    };
    if (t.icon) |ic| {
        const sz = z(look.font.tab_emoji);
        text(ic, cx - z(S.mark_emoji_box) / 2, cy - (sz + 5) / 2 + 1, z(S.mark_emoji_box) + 4, sz, pal.text, false);
    } else if (agent_claude) |claude| {
        // Kore's mark of an agent tab is the provider's logo, or the emoji set for the provider in Settings
        // (`TabLooks.providerIcons`); a coloured dot stands in without the file.
        const own = if (claude) runtime.settings.agent_icon_claude else runtime.settings.agent_icon_kiro;
        if (own.len > 0) {
            const sz = z(look.font.tab_emoji);
            text(own, cx - z(S.mark_emoji_box) / 2, cy - (sz + 5) / 2 + 1, z(S.mark_emoji_box) + 4, sz, pal.text, false);
            return;
        }
        draw.providerMark(claude, cx, cy, z(S.mark_box), pal.text, if (claude) agentbar.claude_color else agentbar.kiro_color);
    } else if (ordinal <= 9 and runtime.settings.tab_numbering) {
        var one: [4]u8 = undefined;
        const n = std.fmt.bufPrint(&one, "{d}", .{ordinal}) catch "";
        draw.textMid(n, cx - z(S.mark_box) / 2 + z(4), cy, z(S.mark_box), z(look.font.caption), pal.tertiary, .regular);
    } else switch (t.kind()) {
        // R6 and R5: a board is a grid, a file has the symbol of its kind (Kore `FileIcon`).
        .board => {
            // The grid takes its tiles' most urgent state: the accent while an agent waits for you, and a dot while one works.
            const st = board_state;
            const gcol = if (st == .waiting) pal.accent else if (active) pal.text else tint;
            draw.symbolAt("square.grid.2x2", cx, cy, z(S.mark_symbol), look.weight.regular, gcol, 1);
            if (st == .working) fillDot(cx + z(S.mark_symbol) / 2, cy - z(S.mark_symbol) / 2, z(6), pal.accent);
        },
        .file => {
            const p = t.panes.find(t.active_pane);
            const sym = textfile.symbolFor(std.fs.path.basename(if (p) |x| (x.path orelse "") else ""), false);
            draw.symbolAt(sym, cx, cy, z(S.mark_symbol), look.weight.regular, if (active) pal.text else tint, 1);
        },
        .terminal => draw.symbolAt("terminal", cx, cy, z(S.mark_symbol), look.weight.regular, if (active) pal.text else tint, 1),
    }
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const st = &w.side_state;
    fillRect(b, pal.background, 1);
    defer {
        // 30 frames a second while an agent row works, as Kore's `TimelineView(.animation(minimumInterval: 1/30))`.
        if (st.pulse_wanted and !st.pulse_ticking and !overlay.reduceMotion()) {
            st.pulse_ticking = true;
            u.onMainAfter(33, @ptrFromInt(w.uid), pulseTick);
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
        const next = top + h + geometry.rowGap();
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
        const hovered = st.hover != null and st.hover.? == i;
        const dim = look.alpha.dragged_row;
        switch (r) {
            .header => |gid| {
                const g = w.model.group(gid) orelse continue;
                if (hovered) fillRound(rect, radius, pal.surface, look.alpha.tab_hover * dim);
                const gc = groupColor(g.color);
                if (narrow) {
                    groupMark(g, b.w / 2, cy, pal);
                    if (g.folded and agents.groupWorking(w, g)) fillDot(b.w / 2 + z(S.group_mark_box) / 2, cy - z(S.group_mark_box) / 2 + z(look.space.xxs), z(S.point), pal.accent);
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
                // A folded group hides its tabs: a dot says an agent in it is working.
                const busy = g.folded and agents.groupWorking(w, g);
                const name_right = if (busy) count_x - z(look.space.xxl) else count_x;
                draw.textMid(g.name, x, cy, @max(0, name_right - x - z(S.header_gap)), z(look.font.label), gc, .regular);
                if (busy) fillDot(count_x - z(S.group_dot), cy, z(S.point), pal.accent);
                draw.textMid(count, count_x, cy, count_w + 2, z(look.font.label), pal.tertiary, .regular);
                // Kore shows a group's close mark always.
                draw.symbolAt("xmark", close_cx, cy, z(look.font.glyph_close), look.weight.bold, pal.secondary, 1);
            },
            .tab => |id| {
                const t = w.model.tab(id) orelse continue;
                const gid = w.model.groupOf(id);
                const active = id == w.model.active;
                // Kore insets a member's whole row by 10 (`.padding(.leading, Space.lg)`): fill, hover, outline and
                // the underline start there. The group line sits on the full row's left edge, outside the inset.
                const tab_rect = if (gid != null) u.Rect{ .x = rect.x + z(S.member_indent), .y = rect.y, .w = rect.w - z(S.member_indent), .h = rect.h } else rect;
                var detail_buf: [192]u8 = undefined;
                const agent = if (narrow) null else agents.sidebarInfo(w, id, &detail_buf);
                if (active and st.kbd) fillRound(tab_rect, radius, pal.accent, look.alpha.selected_focused) else if (active) fillRound(tab_rect, radius, pal.surface, dim) else if (hovered) fillRound(tab_rect, radius, pal.surface, look.alpha.tab_hover * dim);
                // A detail row has a thin border, stronger on the selected tab (Kore `TabItem` overlay).
                if (agent != null) draw.strokeRound(tab_rect, radius, pal.text, if (active) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
                // The keyboard has the sidebar (focus_sidebar): a ring on the row Up and Down move.
                if (st.kbd and active) draw.strokeRound(tab_rect, radius, pal.accent, look.alpha.line, look.stroke.emphasis);
                if (gid) |g| {
                    // A plain 2 point line at the row's left edge, 4 in from the top and the bottom.
                    fillRect(.{ .x = rect.x, .y = rect.y + z(S.group_line_inset), .w = z(S.group_line_w), .h = rect.h - 2 * z(S.group_line_inset) }, groupColor(w.model.group(g).?.color), look.alpha.group_line);
                }
                const tab_color: ?theme.Color = if (t.color) |ci| groupColor(ci) else null;
                const base = if (active) pal.text else pal.secondary;
                const tab_label_color = tab_color orelse base;
                // The mark's box is its own width: 16 for an emoji, 14 otherwise.
                const box = z(if (t.icon != null) S.mark_emoji_box else S.mark_box);
                // Collapsed, the mark is centred in the row after Kore's 6 point leading pad (`.padding(.leading, Space.sm)`).
                const mark_cx = if (narrow) tab_rect.x + (z(look.space.sm) + tab_rect.w) / 2 else tab_rect.x + z(S.mark_x) + box / 2;
                // The detail row's content sits between 4 above and 8 below (Kore pads `Space.xs` top, `Space.md` bottom).
                const mark_cy = if (agent != null) ytop + h / 2 - z(2) else cy;
                const kind = agents.entryOfTab(w, id);
                const agent_claude: ?bool = if (kind) |e| (if (e.reading()) |rd| rd.provider == .claude else null) else null;
                drawTabMark(t, ordinal, mark_cx, mark_cy, active, tab_color orelse pal.secondary, agent_claude, agents.tabWorking(w, id), agents.boardState(w, id));
                if (t.badge) fillDot(mark_cx + box / 2 + z(S.badge_dx) - z(S.badge) / 2, mark_cy - z(S.mark_box) / 2 + z(S.badge_dy) + z(S.badge) / 2, z(S.badge), pal.accent);
                if (narrow) continue;
                const name_x = tab_rect.x + z(S.mark_x) + box + z(S.mark_gap);
                const close_cx = rect.x + rect.w - z(S.close_from_right);
                const show_close = hovered or active or t.isDirty();
                const name_right = close_cx - z(S.close_box) / 2 - z(look.space.xs);
                const title = w.model.displayTitle(id);
                const file_path = w.model.filePathOf(id);
                // A file deleted on disk has a struck-through title (Kore `.strikethrough(file.notice == .deleted)`).
                const gone = if (file_path) |fp| fileGone(fp) else false;
                const face: draw.Face = if (gone) .strike else if (t.isPreview()) .italic else .regular;
                // Kore `TabMark.fileTint`: a file deleted on disk is `Theme.Git.deleted` (the danger colour), struck through.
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
                    // Kore's `TabDetail`: name, then "Claude · model" and "folder · Working · 2 agents", both 12 tertiary;
                    // a sliding band along the foot while the agent works (`TabActivity`).
                    draw.textMid(title, name_x, ytop + z(S.agent_name_y), @max(0, text_right - name_x), z(look.font.body), label_color, face);
                    draw.textMid(ag.a, name_x, ytop + z(S.agent_line1_y), @max(0, name_right - name_x), z(look.font.label), pal.tertiary, .regular);
                    draw.textMid(ag.b, name_x, ytop + z(S.agent_line2_y), @max(0, name_right - name_x), z(look.font.label), pal.tertiary, .regular);
                    if (ag.working) {
                        st.pulse_wanted = true;
                        const bar = u.Rect{ .x = tab_rect.x + z(look.space.lg), .y = tab_rect.y + tab_rect.h - z(look.space.sm) - z(look.stroke.quote), .w = @max(0, tab_rect.w - 2 * z(look.space.lg)), .h = z(look.stroke.quote) };
                        draw.activityBand(bar, if (ag.claude) agentbar.claude_color else pal.text, if (overlay.reduceMotion()) 0.5 else rowanim.bandPhase(now));
                    }
                } else draw.textMid(title, name_x, cy, @max(0, text_right - name_x), z(look.font.body), label_color, face);
                // A file with unsaved edits shows a dot where the close mark is, until the pointer is over the close mark.
                if (t.isDirty() and !hovered) fillDot(close_cx, cy, z(S.tab_dirty), if (active) pal.text else pal.secondary) else if (show_close) draw.symbolAt("xmark", close_cx, cy, z(look.font.glyph_close), look.weight.bold, pal.secondary, 1);
            },
        }
    }
    drawDropMarks(w, b);
    drawStrip(w, b);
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
    fillRect(.{ .x = 0, .y = 0, .w = b.w, .h = geometry.stripH() }, pal.background, 1);
    const bs = z(S.strip_button);
    const bx = geometry.stripButtonX(b.w, w.collapsed);
    const by = z(S.strip_top);
    if (st.hover_strip) fillRound(.{ .x = bx, .y = by, .w = bs, .h = bs }, z(look.radius.control), pal.surface, 1);
    draw.symbolAt("sidebar.left", bx + bs / 2, by + bs / 2, z(S.strip_symbol), look.weight.medium, if (st.hover_strip) pal.text else pal.secondary, 1);
    if (w.collapsed) return;
    const px = geometry.plusButtonX(b.w);
    if (st.hover_plus) fillRound(.{ .x = px, .y = by, .w = bs, .h = bs }, z(look.radius.control), pal.surface, 1);
    draw.symbolAt("plus", px + bs / 2, by + bs / 2, z(S.strip_symbol), look.weight.medium, if (st.hover_plus) pal.text else pal.secondary, 1);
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

/// `inset` is a member row's 10 point inset: Kore's outline is part of the tab item, inside it.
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

fn tipFor(w: *Win, p: u.Point) ?[]const u8 {
    const b = w.side.getProperty(u.Rect, "bounds");
    const h = geometry.hit(w.rows.items, b.w, w.collapsed, p.x, p.y, w.side_state.scroll);
    switch (h.part) {
        .none => return null,
        .strip => return if (w.collapsed) "Expand tabs" else "Collapse tabs to icons",
        .plus => return "New tab (⌘T)",
        .close => return switch (w.rows.items[h.row]) {
            .tab => "Close tab",
            .header => "Close group and its tabs",
        },
        .body => return switch (w.rows.items[h.row]) {
            // Kore `TabItem.help`: a file tab adds its path under the title, and says when it is gone.
            .tab => |id| if (w.model.filePathOf(id)) |fp| std.fmt.bufPrint(&tip_buf, "{s}\n{s}{s}", .{
                w.model.displayTitle(id),
                if (!fileGone(fp)) "" else "Deleted on disk\n",
                fp,
            }) catch w.model.displayTitle(id) else w.model.displayTitle(id),
            .header => |gid| if (w.model.group(gid)) |g| g.name else null,
        },
    }
}

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    return tipFor(w, p);
}

// Mouse

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn hitAt(w: *Win, p: u.Point) geometry.Hit {
    const width = w.side.getProperty(u.Rect, "bounds").w;
    return geometry.hit(w.rows.items, width, w.collapsed, p.x, p.y, w.side_state.scroll);
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    if (st.editing != null) finishEdit(w, true);
    const p = pointOf(self, event);
    const h = hitAt(w, p);
    st.down = .{ .p = p, .row = if (h.part == .body or h.part == .close) h.row else null, .strip = h.part == .strip, .plus = h.part == .plus, .close = h.part == .close, .clicks = u.obj(event).getProperty(i64, "clickCount") };
    st.dragging = false;
}

fn mouseDragged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const down = st.down orelse return;
    const row = down.row orelse return; // a press on the strip or on empty space never drags
    const p = pointOf(self, event);
    st.pointer = p;
    if (!st.dragging) {
        if (!geometry.dragStarted(p.x - down.p.x, p.y - down.p.y) or down.close) return;
        st.dragging = true;
        st.drag_row = row;
        st.target = null;
    }
    // Over a shown board a chat tab lands on it where the ghost shows, as from the strip (Kore `boardUnder`).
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
    const f = (y - geometry.rowTop(rows, row, scroll)) / geometry.pitch(rows, row);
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
    const row = down.row orelse return focusBack(w);
    switch (rows[row]) {
        .tab => |id| {
            if (down.close) return commands.closeTabUser(w, id);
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
    if (row != st.hover or strip != st.hover_strip or plus != st.hover_plus) {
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
    redraw(w);
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const h = u.obj(self).getProperty(u.Rect, "bounds").h;
    st.scroll = std.math.clamp(st.scroll - u.obj(event).getProperty(f64, "scrollingDeltaY"), 0, geometry.maxScroll(w.rows.items, h));
    redraw(w);
}

// Context menu: the kit draws it; the tags are the same as the old NSMenu's.

const Item = overlay.Item;

fn sub(a: std.mem.Allocator, n: usize) []Item {
    return a.alloc(Item, n) catch &.{};
}

fn buildItems(a: std.mem.Allocator, w: *Win, row: usize) ?[]const Item {
    const st = &w.side_state;
    var out: std.ArrayList(Item) = .empty;
    switch (w.rows.items[row]) {
        .tab => |id| {
            const t = w.model.tab(id) orelse return null;
            st.menu = .{ .is_group = false, .id = id };
            // Kore `TabItem` menu (WorkspaceView.swift:1514-1560): Keep Open for a preview tab, Rename, Tab Icon,
            // Tab Colour, then the group entries, then Close Tab.
            if (t.isPreview()) out.append(a, .{ .title = "Keep Open", .tag = T_KEEP }) catch return null;
            // Kore enables Rename for chats only and offers Icon, Colour and Attach there only: a terminal or agent
            // tab is the chat here; a file tab has no name of its own, a board keeps Rename (it has no other way).
            const chat_like = !t.isBoard() and !(t.panes.root.* == .leaf and t.panes.root.leaf.kind == .file);
            out.append(a, .{ .title = "Rename…", .enabled = t.isBoard() or chat_like, .tag = T_RENAME }) catch return null;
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
            // A tab goes onto a board: into one of its sections, or a new one (Kore `Attach to <board>`).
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
            // Kore header menu (WorkspaceView.swift:1301-1309): the rest is in the editing popover.
            out.append(a, .{ .title = "Edit Group…", .tag = T_EDIT_GROUP }) catch return null;
            out.append(a, .{ .title = "New Tab in Group", .tag = T_NEW_IN_GROUP }) catch return null;
            out.append(a, .{ .title = "Ungroup", .tag = T_UNGROUP }) catch return null;
        },
    }
    return out.items;
}

/// The context menu of a tab row, opened from another view (the horizontal strip). `p` is a point of `view`.
pub fn tabMenuAt(w: *Win, view: objc.Object, p: u.Point, row: usize) void {
    if (row >= w.rows.items.len or w.rows.items[row] != .tab) return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const items = buildItems(arena.allocator(), w, row) orelse return;
    overlay.showMenu(w.ns, view, p, items, w, menuPicked);
}

/// The context menu of a group row, as `tabMenuAt`: the editing popover of Kore needs the sidebar's row, so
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
        T_EDIT_GROUP => return editGroup(w, id),
        T_SUB...T_SUB + 19 => return agents.openSubAgent(w, id, @intCast(tag - T_SUB)),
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
    const field = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = x - 4, .y = geometry.rowTop(w.rows.items, row, st.scroll) + (geometry.rowHeight(w.rows.items, row) - 24) / 2, .w = b.w - x - 8, .h = 24 }});
    field.msgSend(void, "setStringValue:", .{u.strn(current).value});
    field.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{look.font.body}).value});
    field.msgSend(void, "setTextColor:", .{col(pal.text, 1).value});
    field.msgSend(void, "setBackgroundColor:", .{col(pal.surface_raised, 1).value});
    field.msgSend(void, "setDrawsBackground:", .{true});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setFocusRingType:", .{@as(u64, 1)}); // none
    field.msgSend(void, "setDelegate:", .{w.side.value});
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
