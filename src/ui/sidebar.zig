//! The vertical tab sidebar, drawn from the model with `tabdraw.row`. One view, one mouse-down handler that decides click or drag
//! at 4 points. The drop spot is arithmetic on the pointer (geometry.zig), the model does the move, and the view never keeps
//! order of its own. The toggle and + sit in the title row above it (titlerow.zig), the rename field in rename.zig.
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
const config = @import("../app/config.zig");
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
const rowanim = @import("rowanim.zig");
const rename = @import("rename.zig");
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
const tabdraw = @import("tabdraw.zig");
const tabstrip = @import("tabstrip.zig");
const titlerow = @import("titlerow.zig");
const calmrow = @import("../model/calmrow.zig");
const gpa = std.heap.c_allocator;

/// `target` is what the row held at the press: rows can move or go before the button is released.
const Down = struct { p: u.Point, row: ?usize, target: ?ws.Row, close: bool, clicks: i64 };

pub const MenuTarget = struct { is_group: bool, id: ws.Id };

pub const State = struct {
    scroll: f64 = 0,
    hover: ?usize = null,
    down: ?Down = null,
    dragging: bool = false,
    drag_row: usize = 0,
    target: ?geometry.Target = null,
    after: bool = false,
    pointer: u.Point = .{ .x = 0, .y = 0 },
    /// The dragged tab is over the board shown (it shows its ghost there; the sidebar has no drop spot).
    over_board: bool = false,
    dwell_on: bool = false,
    /// The pointer is over the system usage at the bottom.
    hover_mon: bool = false,
    dwell_gen: u64 = 0,
    editing: ?rename.Edit = null,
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
/// agent bar's spinner (`rowanim.spinnerStep`).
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

/// Where the working arc is in its 1.6 second turn, 0 to 1. It stands still under Reduce Motion.
pub fn arcTurn() f64 {
    return if (overlay.reduceMotion()) 0 else rowanim.bandPhase(nowMs());
}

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

// The reference design's twelve (Settings/TabLooks.swift:16), 3.4 row 27.
const color_names = [8][:0]const u8{ "Blue", "Teal", "Green", "Sand", "Orange", "Rose", "Violet", "Grey" };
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
const T_DUPLICATE = 14;
const T_SPLIT_RIGHT = 15;
const T_SPLIT_DOWN = 16;
const T_CLOSE_OTHERS = 17;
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
    syncRows(w);
    return w;
}

/// The look of this window's rows: the setting, or its other side after ⌘B (`Win.rail`).
pub fn rowsOf(w: *const Win) config.SidebarRows {
    if (w.rail()) return .icons;
    return if (runtime.settings.sidebar_rows == .icons) .two_lines else runtime.settings.sidebar_rows;
}

/// Tells geometry how this window's rows are laid out.
pub fn syncRows(w: *Win) void {
    geometry.setRows(rowsOf(w), w.side_state.find_len > 0);
    var ids: [geometry.max_ids]ws.Id = undefined;
    var n: usize = 0;
    for (w.model.items.items) |*it| if (it.* == .group and it.group.folded and n < ids.len) {
        ids[n] = it.group.id;
        n += 1;
    };
    geometry.setFolded(ids[0..n]);
    geometry.setHeadings(if (rowsOf(w) == .one_line) ids[0..sectionStarts(w, &ids)] else &.{});
}

// Sections. One-line rows have no second line for the folder, so every tab outside a group stands under a heading: "Pinned", its
// repository or folder, "Files" or "Boards".

fn sectionOf(w: *Win, id: ws.Id) ?[]const u8 {
    if (w.model.groupOf(id) != null) return null;
    const t = w.model.tab(id) orelse return null;
    if (t.pinned) return "Pinned";
    if (t.isBoard()) return "Boards";
    if (t.kind() == .file) return "Files";
    const cwd = w.model.activeCwd(id) orelse return "Terminals";
    reporoot.on_change = onRepoChange;
    if (reporoot.nameOf(cwd)) |n| return n;
    return if (std.mem.eql(u8, cwd, fsutil.home())) "~" else std.fs.path.basename(cwd);
}

/// The tabs that start a section, in row order.
fn sectionStarts(w: *Win, out: []ws.Id) usize {
    var n: usize = 0;
    var prev: ?[]const u8 = null;
    for (w.rows.items) |r| {
        const name = if (r == .tab) sectionOf(w, r.tab) else null;
        if (name) |nm| if (n < out.len and (prev == null or !std.mem.eql(u8, prev.?, nm))) {
            out[n] = r.tab;
            n += 1;
        };
        prev = name;
    }
    return n;
}

/// Puts the rows of one-line tabs of the same section next to each other, in the order the sections first appear. The order in
/// the model does not change. `window.changed` calls it when it has made the rows.
pub fn arrange(w: *Win) void {
    if (rowsOf(w) != .one_line) return;
    const rows = w.rows.items;
    var i: usize = 0;
    while (i < rows.len) : (i += 1) {
        const name = if (rows[i] == .tab) sectionOf(w, rows[i].tab) orelse continue else continue;
        var to = i + 1;
        for (i + 1..rows.len) |k| {
            if (rows[k] != .tab) continue;
            const other = sectionOf(w, rows[k].tab) orelse continue;
            if (!std.mem.eql(u8, other, name)) continue;
            const r = rows[k];
            std.mem.copyBackwards(ws.Row, rows[to + 1 .. k + 1], rows[to..k]);
            rows[to] = r;
            to += 1;
        }
        i = to - 1;
    }
}

/// The rows are not in the model's order: "next tab" and ⌘1 to ⌘9 follow the rows.
pub fn arranged(w: *Win) bool {
    return runtime.settings.vertical_tabs and w.sidebar_visible and w.side_state.find_len == 0 and rowsOf(w) == .one_line;
}

/// Tab `n` of the rows, counted from 1; 9 is the last one.
pub fn shownTab(w: *Win, n: u8) ?ws.Id {
    var k: u8 = 0;
    var last: ?ws.Id = null;
    for (w.rows.items) |r| if (r == .tab) {
        last = r.tab;
        k +|= 1;
        if (k == n and n != 9) return r.tab;
    };
    return if (n == 9) last else null;
}

/// The number the "tab 1 to 9" shortcuts reach this tab by, or 0.
fn numberOf(w: *Win, id: ws.Id) u8 {
    for (1..10) |n| {
        const at = if (arranged(w)) shownTab(w, @intCast(n)) else w.model.gotoNumber(@intCast(n)) catch null;
        if (at == id) return @intCast(n);
    }
    return 0;
}

// The face of a tab: what `tabdraw` needs to know. The sidebar and the strip on top share it.

pub const FaceBuf = struct { title: [200]u8 = undefined, parent: [96]u8 = undefined, rest: [160]u8 = undefined, extra: [96]u8 = undefined, chip: [48]u8 = undefined, info: [192]u8 = undefined };

/// The name shown for a tab. A shell is named by its program, never by a path.
pub fn titleOf(w: *Win, id: ws.Id) []const u8 {
    const t = w.model.tab(id) orelse return "Terminal";
    const title = w.model.displayTitle(id);
    if (t.user_title != null or t.kind() != .terminal) return title;
    if (agents.entryOfTab(w, id)) |e| if (e.reading()) |r| {
        if (!runtime.settings.tab_follow_title) if (w.model.activeCwd(id)) |cwd| return std.fs.path.basename(cwd);
        // In a split the tab keeps the name of its agent's chat while another pane has the keyboard.
        const chat = if (e.pane == t.active_pane) title else if (w.model.paneRef(e.pane)) |p| p.title orelse "" else title;
        // An agent that has not named its chat yet has the shell's path as title.
        const s = calmrow.shellTitle(null, chat);
        return if (s.ptr == chat.ptr) s else state_mod.nameOf(r.provider);
    };
    return calmrow.shellTitle(agents.programOf(w, id), title);
}

/// The folder's own name: "~" for the home folder.
fn folderOf(w: *Win, id: ws.Id) []const u8 {
    const t = w.model.tab(id) orelse return "";
    if (t.isBoard()) return "Board";
    if (w.model.filePathOf(id)) |fp| return std.fs.path.basename(std.fs.path.dirname(fp) orelse "");
    const cwd = w.model.activeCwd(id) orelse return "";
    return if (std.mem.eql(u8, cwd, fsutil.home())) "~" else std.fs.path.basename(cwd);
}

fn tileOf(w: *Win, id: ws.Id, t: *const ws.Tab, prov: ?agents.Provider) tabdraw.Tile {
    if (prov) |p| {
        const own = switch (p) {
            .claude => runtime.settings.agent_icon_claude,
            .kiro => runtime.settings.agent_icon_kiro,
            .codex => runtime.settings.agent_icon_codex,
        };
        if (t.icon == null and own.len > 0) return .{ .emoji = own };
        if (t.icon == null) return .{ .agent = switch (p) {
            .claude => .claude,
            .kiro => .kiro,
            .codex => .codex,
        } };
    }
    if (t.icon) |ic| return .{ .emoji = ic };
    return switch (t.kind()) {
        .board => .{ .symbol = "square.grid.2x2" },
        .file => .{ .symbol = textfile.symbolFor(std.fs.path.basename(w.model.filePathOf(id) orelse ""), false) },
        .terminal => if (agents.programOf(w, id)) |pn| .{ .program = program.symbolFor(pn) } else .shell,
    };
}

pub fn wordOf(w: *Win, id: ws.Id) calmrow.Word {
    const t = w.model.tab(id) orelse return .none;
    if (t.isBoard()) return switch (agents.boardState(w, id)) {
        .waiting => .needs_you,
        .working => .working,
        .idle => .none,
    };
    if (agents.agentState(w, id)) |s| return switch (s) {
        .needs_you => .needs_you,
        .working => .working,
        .idle => if (agents.tabGroup(w, id)) |g| (if (g == .done) .done else .none) else .none,
        else => .none,
    };
    if (agents.reportedTabState(w, id)) |rs| switch (rs) {
        .needs_you => return .needs_you,
        .working => return .working,
        else => {},
    };
    // Something happened in a plain tab nobody looked at since.
    return if (t.badge) .done else .none;
}

pub fn faceOf(w: *Win, id: ws.Id, buf: *FaceBuf) ?tabdraw.Tab {
    const t = w.model.tab(id) orelse return null;
    const active = id == w.model.active;
    const info = agents.sidebarInfo(w, id, &buf.info);
    const prov: ?agents.Provider = if (agents.entryOfTab(w, id)) |e| (if (e.reading()) |rd| rd.provider else null) else null;
    const word = wordOf(w, id);
    const age: ?i64 = if (info) |ag| (if (ag.state != .unknown) ag.secs else null) else null;
    const file_path = w.model.filePathOf(id);
    const gone = if (file_path) |fp| fileGone(fp) else false;
    // Two open files with one name: the folder that tells them apart, after the name where a tab has no second line.
    const parent = if (file_path != null) w.model.duplicateParent(id, &buf.parent) else null;
    var title = titleOf(w, id);
    if (parent) |pn| if (!runtime.settings.vertical_tabs or runtime.settings.sidebar_rows == .one_line) {
        title = std.fmt.bufPrint(&buf.title, "{s} \u{2014} {s}", .{ title, pn }) catch title;
    };
    // After the folder: the branch of a shell, the login, "muted", the working sub-agents, the last command's result.
    var ex = std.Io.Writer.fixed(&buf.extra);
    if (prov == null and file_path == null and runtime.settings.tab_git) if (w.model.activeCwd(id)) |cwd| {
        gitwatch.on_change = onGitChange;
        gitwatch.touch(cwd, runtime.settings.tab_git_pr);
        if (gitwatch.lookup(cwd)) |g| if (g.branch.len > 0) part(&ex, "{s}{s}", .{ g.branch, if (g.dirty) "*" else "" });
    };
    if (agents.accountChip(w, id)) |c| part(&ex, "{s}", .{c});
    if (notifications.isMuted(w, id)) part(&ex, "muted", .{});
    if (prov != null and runtime.settings.subagent_dots) {
        const n = agents.subCount(w, id);
        if (n > 0) part(&ex, "{d} sub-agent{s}", .{ n, if (n == 1) "" else "s" });
    }
    if (active) notifications.chips.clear(w.uid, id) else if (runtime.settings.command_chip) if (notifications.chips.get(w.uid, id)) |res| part(&ex, "{s}", .{cmdchip.text(&buf.chip, res.exit, res.secs)});
    const gid = w.model.groupOf(id);
    return .{
        .title = title,
        .rest = calmrow.rest(&buf.rest, word, parent orelse folderOf(w, id), age, ex.buffered()),
        .tile = tileOf(w, id, t, prov),
        .number = if (runtime.settings.tab_numbering) numberOf(w, id) else 0,
        .word = word,
        .age = age,
        .open = active,
        .pinned = t.pinned,
        .dirty = t.isDirty(),
        .renaming = rename.of(w, false, id),
        .face = if (gone) .strike else if (t.isPreview()) .italic else null,
        .tint = if (gone) window.palette.danger else if (t.color) |c| groupColor(c) else null,
        .group = if (gid) |g| groupColor(w.model.group(g).?.color) else null,
    };
}

/// One more part of a row's second line. What does not fit is left out.
fn part(ex: *std.Io.Writer, comptime fmt: []const u8, args: anytype) void {
    const at = ex.end;
    if (at > 0) ex.writeAll(" \u{b7} ") catch {};
    ex.print(fmt, args) catch {
        ex.end = at;
    };
}

/// The box of row `i` in the sidebar. A tab in a group stands in by 9, clear of the group's line.
pub fn rowRect(w: *Win, i: usize) u.Rect {
    const rows = w.rows.items;
    const width = w.side.getProperty(u.Rect, "bounds").w;
    const in: f64 = if (rowsOf(w) == .two_lines and i < rows.len and rows[i] == .tab and w.model.groupOf(rows[i].tab) != null) z(S.member_indent) else 0;
    return .{ .x = geometry.rowX(width) + in, .y = geometry.rowTop(rows, i, w.side_state.scroll), .w = @max(0, geometry.rowW(width) - in), .h = geometry.rowHeight(rows, i) };
}

/// Scrolls so that row `i` shows whole.
pub fn revealRow(w: *Win, i: usize) void {
    syncRows(w);
    const st = &w.side_state;
    const h = listH(w);
    const r = rowRect(w, i);
    if (r.y < geometry.listTop()) st.scroll -= geometry.listTop() - r.y else if (r.y + r.h > h) st.scroll += r.y + r.h - h;
    st.scroll = std.math.clamp(st.scroll, 0, geometry.maxScroll(w.rows.items, h));
}

pub fn redraw(w: *Win) void {
    w.side.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The row list changed: keep the scroll position legal and redraw.
pub fn reload(w: *Win) void {
    syncRows(w);
    const h = listH(w);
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

/// "Add rate limits per API key, tab 3 of 6, needs you".
pub fn axTab(w: *Win, id: ws.Id, buf: []u8) []const u8 {
    var info = a11y_text.TabInfo{ .title = titleOf(w, id), .place = (w.model.flatIndex(id) orelse 0) + 1, .total = w.model.tabCount(), .selected = id == w.model.active };
    if (w.model.groupOf(id)) |gid| if (w.model.group(gid)) |g| {
        info.group = g.name;
    };
    if (w.model.tab(id)) |t| info.activity = t.badge;
    var db: [192]u8 = undefined;
    var ab: [192]u8 = undefined;
    if (agents.sidebarInfo(w, id, &db)) |ag| info.agent = std.fmt.bufPrint(&ab, "{s}, {s}", .{ ag.a, ag.b }) catch ag.a;
    return a11y_text.tabLabel(buf, info);
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const w = winOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = w.rows.items;
    syncRows(w);
    var starts: [geometry.max_ids]ws.Id = undefined;
    const heads = starts[0..if (rowsOf(w) == .one_line) sectionStarts(w, &starts) else 0];
    var specs: std.ArrayList(a11y.Spec) = .empty;
    for (rows, 0..) |r, i| {
        if (r == .tab and std.mem.indexOfScalar(ws.Id, heads, r.tab) != null) {
            const hh = z(S.header_h);
            const at = rowRect(w, i);
            specs.append(a, .{ .role = a11y.roles.heading, .label = sectionOf(w, r.tab) orelse "", .rect = .{ .x = at.x, .y = at.y - hh, .w = at.w, .h = hh } }) catch return null;
        }
        const sp = specs.addOne(a) catch return null;
        const rect = rowRect(w, i);
        const lb = a.alloc(u8, 240) catch return null;
        const ib = a.alloc(u8, 40) catch return null;
        const ident = switch (r) {
            inline else => |id, kind| std.fmt.bufPrint(ib, "side:{d}:{s}:{d}", .{ w.uid, @tagName(kind), id }) catch "",
        };
        switch (r) {
            .header => |gid| {
                const g = w.model.group(gid) orelse {
                    sp.* = .{ .role = a11y.roles.button, .label = "Group", .rect = rect, .ident = ident };
                    continue;
                };
                sp.* = .{ .role = a11y.roles.button, .label = a11y_text.groupLabel(lb, g.name, g.tabs.items.len, g.folded, agents.groupWorking(w, g)), .rect = rect, .ident = ident };
            },
            .tab => |id| {
                sp.* = .{ .role = a11y.roles.button, .label = axTab(w, id, lb), .rect = rect, .selected = id == w.model.active, .ident = ident };
            },
        }
    }
    if (monBand(w) > 0) {
        const lb = a.alloc(u8, 60) catch return null;
        const rd = sysmon.latest();
        const t = sysrate.badgeText(a.alloc(u8, 40) catch return null, rd.cpu, rd.mem_used);
        specs.append(a, .{ .role = a11y.roles.text, .label = std.fmt.bufPrint(lb, "System usage, {s}", .{t}) catch "System usage", .rect = monRect(w, u.obj(self).getProperty(u.Rect, "bounds")) }) catch return null;
    }
    return a11y.elements(u.obj(self), specs.items);
}

/// Press on a row: a tab is selected, a group header folds or unfolds.
fn axPress(rest: []const u8) void {
    var it = std.mem.splitScalar(u8, rest, ':');
    const uid = std.fmt.parseInt(u64, it.next() orelse return, 10) catch return;
    const kind = it.next() orelse return;
    const id = std.fmt.parseInt(ws.Id, it.next() orelse return, 10) catch return;
    const w = window.byUid(uid) orelse return;
    if (std.mem.eql(u8, kind, "tab")) {
        if (w.model.tab(id) != null) commands.selectTab(w, id);
    } else if (w.model.group(id)) |g| {
        w.model.setFolded(id, !g.folded);
        window.changed(w);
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
            .{ "otherMouseUp:", otherMouseUp },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "scrollWheel:", scrollWheel },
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

/// Key codes: 126 Up, 125 Down, 123 Left, 124 Right, 109 F10, 48 Tab, 36 Return, 76 Enter, 53 Escape, 51 Delete, 49 Space, 120 F2.
/// Typing filters the rows by title and folder (`rowsMatching`); Up and Down walk the rows left; Return keeps the tab and
/// goes back to the terminal; Escape clears the query first. F2 renames, ⌘↑ and ⌘↓ move the tab, Left and Right fold and unfold
/// its group, Space does either, Shift-F10 opens its menu.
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
        48 => if (flags & keys.MOD_SHIFT != 0) window.focusPane(w) else titlerow.focusRow(w, false),
        123 => foldActive(w, true),
        124 => foldActive(w, false),
        109 => if (flags & keys.MOD_SHIFT != 0) if (rowOfTab(w, w.model.active)) |i| {
            const r = rowRect(w, i);
            rowMenu(w, .{ .x = r.x + r.w / 2, .y = r.y + r.h }, i);
        },
        120 => if (w.model.active != 0) beginRenameTab(w, w.model.active),
        else => typedKey(w, ev, flags),
    }
}

fn foldActive(w: *Win, folded: ?bool) void {
    const gid = w.model.groupOf(w.model.active) orelse return;
    const g = w.model.group(gid) orelse return;
    w.model.setFolded(gid, folded orelse !g.folded);
    window.changed(w);
}

/// A printable key: it extends the query, except Space with no query, which folds the group of the active tab.
fn typedKey(w: *Win, ev: u.Id, flags: u64) void {
    if (flags & (keys.MOD_CMD | keys.MOD_CTRL | keys.MOD_ALT) != 0) return;
    const st = &w.side_state;
    const chars = u.utf8(u.obj(ev).msgSend(objc.Object, "characters", .{}));
    if (chars.len == 0 or chars[0] < 0x20 or chars[0] == 0x7f) return;
    if (std.mem.eql(u8, chars, " ") and st.find_len == 0) return foldActive(w, null);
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
pub fn stepRow(w: *Win, step: i32) void {
    if (w.side_state.find_len == 0 and !arranged(w)) return commands.cycle(w, step);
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
    if (!runtime.settings.vertical_tabs) return titlerow.focusRow(w, false);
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
const fillRect = draw.fillRect;
const fillRound = draw.fillRound;
const fillDot = draw.fillDot;
const text = draw.text;
const z = look.z;
const S = look.sidebar;
const T = look.tab;

pub fn groupColor(i: u8) theme.Color {
    return window.palette.group[i % 8];
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const st = &w.side_state;
    fillRect(b, pal.sidebar, 1);
    st.pulse_wanted = false;
    // A frame every `anim_ms` while an agent row works and the window can be seen. A covered window draws no frame; the redraw
    // when it is exposed again starts the timer.
    defer if (st.pulse_wanted and !st.pulse_ticking and !overlay.reduceMotion() and u.windowShown(w.ns)) {
        st.pulse_ticking = true;
        u.onMainAfter(anim_ms, @ptrFromInt(w.uid), pulseTick);
    };
    const looks = tabdraw.Looks{ .rows = rowsOf(w), .state = runtime.settings.tab_state, .needs = runtime.settings.tab_needs, .open = runtime.settings.tab_open };
    const rows = w.rows.items;
    const now = nowMs();
    const turn = arcTurn();
    for (rows, 0..) |r, i| {
        const m = st.anim.sample(rowKey(r), now);
        var rect = rowRect(w, i);
        rect.y += m.dy;
        if (rect.y - geometry.headingH(rows, i) > b.h) break;
        if (rect.y + rect.h < 0) continue;
        const alpha = m.alpha * (if (st.dragging and st.drag_row == i) look.alpha.dimmed else 1);
        draw.saveState();
        defer draw.restoreState();
        if (alpha < 1) draw.setAlpha(alpha);
        const hovered = st.hover != null and st.hover.? == i and !st.dragging;
        switch (r) {
            .header => |gid| drawHeader(w, gid, rect, hovered, i == 0),
            .tab => |id| {
                var fb: FaceBuf = .{};
                var t = faceOf(w, id, &fb) orelse continue;
                t.hover = hovered;
                t.focused = (st.kbd and t.open) or agents.flashing(w.uid, id, u.nowMs());
                if (t.word == .working) st.pulse_wanted = true;
                if (looks.rows == .one_line and geometry.headingH(rows, i) > 0) if (sectionOf(w, id)) |name| {
                    drawHeading(.{ .x = rect.x, .y = rect.y - z(T.one_gap) - z(T.head_h), .w = rect.w, .h = z(T.head_h) }, name, sectionLen(w, i), .{});
                };
                if (looks.rows == .two_lines) if (t.group) |c| fillRect(.{ .x = rect.x - z(6), .y = rect.y + z(S.group_line_inset), .w = z(S.group_line_w), .h = rect.h - 2 * z(S.group_line_inset) }, c, look.alpha.group_line);
                // An agent that has been idle for long steps back.
                var ib: [192]u8 = undefined;
                if (!t.open and !hovered) if (agents.sidebarInfo(w, id, &ib)) |ag| if (ag.dim) draw.setAlpha(alpha * look.alpha.dimmed);
                tabdraw.row(t, looks, rect, pal, look.scale, turn);
            },
        }
    }
    drawMon(w, b);
    drawDropMarks(w, b);
    if (st.find_len > 0) drawFind(w, b);
}

/// How many tabs stand under the section heading above row `i`.
fn sectionLen(w: *Win, i: usize) usize {
    const rows = w.rows.items;
    var n: usize = 1;
    while (i + n < rows.len and rows[i + n] == .tab and geometry.headingH(rows, i + n) == 0) n += 1;
    return n;
}

const Heading = struct { folded: ?bool = null, hover: bool = false, group: ?*const ws.Group = null, counts: agents.GroupCounts = .{} };

/// A heading: the fold mark (a group), its icon, the name and at the right the number of tabs.
fn drawHeading(r: u.Rect, name: []const u8, tabs: usize, h: Heading) void {
    const pal = window.palette;
    const cy = r.y + r.h / 2;
    const c = if (h.hover) pal.text else pal.tertiary;
    const fs = z(look.font.label);
    var x = r.x + z(6);
    if (h.folded) |f| {
        draw.symbolAt(if (f) "chevron.right" else "chevron.down", x + z(5), cy, z(8), look.weight.bold, c, 1);
        x += z(16);
    }
    if (h.group) |g| if (g.icon != null) {
        groupMark(g, x + z(S.group_mark_box) / 2, cy, pal);
        x += z(S.group_mark_box) + z(4);
    };
    var nb: [8]u8 = undefined;
    const n = std.fmt.bufPrint(&nb, "{d}", .{tabs}) catch "";
    const nw = draw.textWidth(n, fs, .medium);
    var right = r.x + r.w - z(6) - nw;
    draw.textMid(n, right, cy, nw + 2, fs, c, .medium);
    // A folded group still says what its agents do.
    if (h.folded orelse false) {
        if (h.counts.working > 0) right = drawGroupCount(right, cy, h.counts.working, pal.working);
        if (h.counts.waiting > 0) right = drawGroupCount(right, cy, h.counts.waiting, pal.warning);
    }
    draw.textMid(name, x, cy, @max(0, right - z(6) - x), fs, c, .semibold);
}

fn drawHeader(w: *Win, gid: ws.Id, r: u.Rect, hovered: bool, first: bool) void {
    const pal = window.palette;
    const g = w.model.group(gid) orelse return;
    if (rowsOf(w) != .icons) {
        if (rename.of(w, true, gid)) return;
        return drawHeading(r, g.name, g.tabs.items.len, .{ .folded = g.folded, .hover = hovered, .group = g, .counts = agents.groupCounts(w, g) });
    }
    // The rail: a hairline between groups, and a folded group as one small tile with its state.
    if (!g.folded) {
        if (!first) fillRect(.{ .x = r.x + z(4), .y = r.y, .w = r.w - z(8), .h = look.stroke.hairline }, pal.text, look.alpha.border);
        return;
    }
    const d = r.h;
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    const c = groupColor(g.color);
    fillRound(.{ .x = cx - d / 2, .y = r.y, .w = d, .h = d }, z(look.corner), c, if (hovered) 0.30 else 0.18);
    if (g.icon != null) groupMark(g, cx, cy, pal) else {
        const len = std.unicode.utf8ByteSequenceLength(if (g.name.len > 0) g.name[0] else 'G') catch 1;
        const letter = if (g.name.len >= len) g.name[0..len] else "G";
        const lw = draw.textWidth(letter, z(look.font.body), .semibold);
        draw.textMid(letter, cx - lw / 2, cy, lw + 2, z(look.font.body), c, .semibold);
    }
    const mark: ?draw.Mark = switch (agents.groupState(w, g)) {
        .waiting => .needs_you,
        .working => .working,
        .idle => null,
    };
    if (mark) |m| {
        if (m == .working) w.side_state.pulse_wanted = true;
        draw.stateMark(m, cx + d / 2 - z(1), r.y + z(1), z(T.badge_small), z(T.badge_ring), pal, pal.sidebar, arcTurn());
    }
}

/// A repository lookup finished: headings may appear or move rows, so rebuild rows and scroll bounds, not only redraw.
fn onRepoChange() void {
    // Not while a row is dragged: the rows must stay in place under the pointer.
    for (window.wins.items) |w| if (!w.dead) if (w.side_state.dragging) redraw(w) else window.rebuildRows(w);
}

pub fn onGitChange() void {
    for (window.wins.items) |w| if (!w.dead) {
        window.chrome(w);
        w.agent_view.msgSend(void, "setNeedsDisplay:", .{true});
    };
}

/// "● 2" ending at `right`, in colour `c`; returns where it starts, so the next item can end there.
fn drawGroupCount(right: f64, cy: f64, n: u32, c: theme.Color) f64 {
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

pub fn groupMark(g: *const ws.Group, cx: f64, cy: f64, pal: theme.Palette) void {
    if (g.icon) |ic| {
        if (groupimage.draw(ic, .{ .x = cx - z(S.group_mark_box) / 2, .y = cy - z(S.group_mark_box) / 2, .w = z(S.group_mark_box), .h = z(S.group_mark_box) })) return;
        if (groupicon.isImage(ic) or std.mem.startsWith(u8, ic, groupicon.prefix)) return fillDot(cx, cy, z(S.group_dot), groupColor(g.color));
        const sz = z(look.font.group_emoji);
        text(ic, cx - z(S.group_mark_box) / 2, cy - (sz + 5) / 2 + 1, z(S.group_mark_box) + 4, sz, pal.text, false);
    } else fillDot(cx, cy, z(S.group_dot), groupColor(g.color));
}

/// The type-to-find field: the query on a raised box above the rows, with a note when no tab matches.
fn drawFind(w: *Win, b: u.Rect) void {
    const pal = window.palette;
    const h = z(S.find_h);
    const r = u.Rect{ .x = z(S.list_pad), .y = z(T.list_top), .w = b.w - z(S.list_pad), .h = h };
    fillRect(.{ .x = 0, .y = 0, .w = b.w, .h = geometry.listTop() }, pal.sidebar, 1);
    fillRound(r, z(look.corner), pal.surface, 1);
    draw.strokeRound(r, z(look.corner), pal.accent, 1, look.stroke.emphasis);
    draw.symbolAt("magnifyingglass", r.x + z(look.space.xl), r.y + h / 2, z(look.title_row.symbol), look.weight.medium, pal.accent, 1);
    const tx = r.x + z(look.space.xl) + z(look.space.xxxl);
    draw.textMid(w.side_state.findText(), tx, r.y + h / 2, r.x + r.w - tx - z(look.space.md), z(look.font.body), pal.text, .regular);
    if (w.rows.items.len == 0) draw.textMid("No tab matches", r.x + z(look.space.xl), geometry.listTop() + z(look.space.xxxxl), r.w, z(look.font.label), pal.tertiary, .regular);
}

/// First row of item `gap` of the model, for the line that shows where a dragged group lands.
fn itemFirstRow(w: *Win, gap: usize) usize {
    for (w.rows.items, 0..) |r, i| if (w.model.groupGap(w.rows.items, i, false) == gap and (r == .header or w.model.groupOf(r.tab) == null)) return i;
    return w.rows.items.len;
}

fn drawDropMarks(w: *Win, b: u.Rect) void {
    const st = &w.side_state;
    if (!st.dragging) return;
    const pal = window.palette;
    const rows = w.rows.items;
    const n = rows.len;
    if (st.drag_row >= n) return;
    const dragged = rows[st.drag_row];
    const radius = z(look.corner + 2);
    const x = geometry.rowX(b.w);
    const width = geometry.rowW(b.w);
    // The dragged row follows the pointer at 85 percent.
    const gh = geometry.rowHeight(rows, st.drag_row);
    const gy = st.pointer.y - gh / 2;
    fillRound(.{ .x = x, .y = gy, .w = width, .h = gh }, radius, pal.surface_raised, look.alpha.drag_ghost);
    const label: []const u8 = switch (dragged) {
        .tab => |id| titleOf(w, id),
        .header => |gid| if (w.model.group(gid)) |g| g.name else "",
    };
    if (!w.rail()) draw.textMid(label, x + z(S.mark_x), gy + gh / 2, width - 2 * z(S.mark_x), z(look.font.body), pal.text, .regular);
    const t = st.target orelse return;
    // Holding a tab over another: its outline and wash, in the colour of its group or of the group
    // that would be made (3.4 row 26).
    if (dragged == .tab and st.dwell_on and t.row < n and rows[t.row] == .tab) {
        const id = rows[t.row].tab;
        const c = if (w.model.groupOf(id)) |g| groupColor(w.model.group(g).?.color) else groupColor(w.model.firstUnusedColor());
        dwellOutline(rowRect(w, t.row), c);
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
            dwellOutline(rowRect(w, t.row), groupColor(w.model.group(rows[t.row].header).?.color));
            return;
        }
    }
    // Accent, 1.5 points, a capsule across the row, centred in the gap between two rows.
    const edge = geometry.rowTop(rows, line_row, st.scroll);
    const y = if (below and line_row < n) edge + geometry.rowHeight(rows, line_row) + geometry.rowGap() / 2 else edge - geometry.rowGap() / 2;
    draw.fillCapsule(.{ .x = x, .y = y - look.stroke.emphasis / 2, .w = width, .h = look.stroke.emphasis }, pal.accent, 1);
}

fn dwellOutline(r: u.Rect, c: theme.Color) void {
    const radius = z(look.corner + 2);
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
    var info = tabtip.Info{ .title = titleOf(w, id), .folder = w.model.activeCwd(id), .home = fsutil.home() };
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
        if (ag) |a| if (rowsOf(w) != .two_lines) {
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
    if (w.side_state.editing != null) return null;
    const h = hitAt(w, p);
    switch (h.part) {
        .none => return null,
        .close => return "Close tab",
        .body => return switch (w.rows.items[h.row]) {
            .tab => |id| tabTip(w, id),
            .header => |gid| if (w.model.group(gid)) |g| g.name else null,
        },
    }
}

/// A tab's tooltip: a file has its path under the title, and says when it is gone.
pub fn tabTip(w: *Win, id: ws.Id) []const u8 {
    const title = titleOf(w, id);
    const fp = w.model.filePathOf(id) orelse return richTip(w, id) orelse title;
    return std.fmt.bufPrint(&tip_buf, "{s}\n{s}{s}", .{ title, if (fileGone(fp)) "Deleted on disk\n" else "", fp }) catch title;
}

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    return tipFor(w, p);
}

// CPU and memory at the bottom of the sidebar, or in the status bar while that is on. Hovering them opens a card with every
// reading and its history graph (the last 60 samples, `sysmon.history`).

fn monTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return; // the window is gone: the timer ends with it
    if (w.dead) return;
    u.onMainAfter(S.mon_interval_ms, ctx, monTick);
    // The sidebar went away under the pointer: no event says so, and the card must not stay.
    if (w.side_state.hover_mon and monBand(w) == 0) hoverMon(w, w.side, null);
    // No sample (IOKit, getifaddrs) unless something on screen shows it. The E2E window is always behind others.
    if (!(u.test_mode or u.windowShown(w.ns)) or !(monBand(w) > 0 or runtime.settings.status_bar or overlay.popoverOpen(w.ns))) return;
    _ = sysmon.sample(u.nowMs());
    statusbar.redraw(w);
    if (monBand(w) > 0) redraw(w);
    if (w.side_state.hover_mon or statusbar.badgeHot(w.uid)) overlay.refreshCard(w.ns);
}

const sym_gauge: [:0]const u8 = "gauge.with.dots.needle.33percent";
const sym_cpu: [:0]const u8 = "cpu";
const sym_mem: [:0]const u8 = "memorychip";
const sym_dr: [:0]const u8 = "arrow.down.doc";
const sym_dw: [:0]const u8 = "arrow.up.doc";
const sym_nd: [:0]const u8 = "arrow.down.circle";
const sym_nu: [:0]const u8 = "arrow.up.circle";

/// The band at the bottom of the sidebar that holds the reading; nothing while the status bar shows it.
fn monBand(w: *Win) f64 {
    if (!w.sidebar_visible or !runtime.settings.vertical_tabs or (runtime.settings.status_bar and runtime.settings.calm_status_bar)) return 0;
    return z(S.mon_h + 2 * S.mon_pad);
}

/// The height the rows have, clear of the reading.
fn listH(w: *Win) f64 {
    return w.side.getProperty(u.Rect, "bounds").h - monBand(w);
}

/// In line with the rows: as wide as its widest text, so it does not move with the digits. In the icon rail one icon.
fn monRect(w: *Win, b: u.Rect) u.Rect {
    const h = z(S.mon_h);
    const y = b.h - z(S.mon_pad) - h;
    if (rowsOf(w) == .icons) return .{ .x = (b.w - h) / 2, .y = y, .w = h, .h = h };
    const x = geometry.rowX(b.w);
    return .{ .x = x, .y = y, .w = @min(draw.textWidth(sysrate.badge_widest, z(look.font.label), .digits) + z(2 * S.mon_pad_x), b.w - 2 * x), .h = h };
}

fn drawMon(w: *Win, b: u.Rect) void {
    const band = monBand(w);
    if (band <= 0) return;
    const pal = window.palette;
    // Rows that scroll under the band do not show through.
    fillRect(.{ .x = 0, .y = b.h - band, .w = b.w, .h = band }, pal.sidebar, 1);
    const r = monRect(w, b);
    const hot = w.side_state.hover_mon;
    const cy = r.y + r.h / 2;
    const c = if (hot) pal.text else pal.secondary;
    if (rowsOf(w) == .icons) {
        if (hot) fillRound(r, z(look.corner), pal.surface_hover, 1);
        return draw.symbolAt(sym_gauge, r.x + r.w / 2, cy, z(look.title_row.symbol), look.weight.medium, c, 1);
    }
    draw.fillCapsule(r, if (hot) pal.surface_raised else pal.surface_hover, 1);
    const rd = sysmon.latest();
    const fs = z(look.font.label);
    const room = r.w - z(2 * S.mon_pad_x) + 2;
    var lb: [40]u8 = undefined;
    var t = sysrate.badgeText(&lb, rd.cpu, rd.mem_used);
    // A narrow sidebar shows the CPU alone.
    if (draw.textWidth(t, fs, .digits) > room) t = sysrate.badgeText(&lb, rd.cpu, null);
    draw.textMid(t, r.x + z(S.mon_pad_x), cy, room, fs, c, .digits);
}

/// The pointer came to the reading or left it: its card opens, stays or closes.
fn hoverMon(w: *Win, view: objc.Object, p: ?u.Point) void {
    const r = monRect(w, view.getProperty(u.Rect, "bounds"));
    const in = monBand(w) > 0 and p != null and p.?.x >= r.x and p.?.x < r.x + r.w and p.?.y >= r.y and p.?.y < r.y + r.h;
    if (in == w.side_state.hover_mon) return if (in) monCardKeep(w);
    w.side_state.hover_mon = in;
    monCardHover(w, view, r, in);
    redraw(w);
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
    const white = window.palette.text;
    const grey = window.palette.secondary;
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
        draw.fillRound(g, z(4), white, 0.05);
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

/// The card anchored on `r`, a rectangle of `view` (the reading in the sidebar, or in the status bar).
fn monCardShowAt(w: *Win, view: objc.Object, r: u.Rect) void {
    const hb = overlay.hostFor(w.ns) orelse return;
    const a = overlay.rectToHost(hb, view, r);
    overlay.showCard(w.ns, a, z(mk(mon_card_w)), monCardH(), &mon_card_ops);
}

/// The hover over a reading: the card opens, or stays.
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
    if (p.y >= listH(w)) return .{};
    return geometry.hit(w.rows.items, width, p.x, p.y, w.side_state.scroll);
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const p = pointOf(self, event);
    const h = hitAt(w, p);
    st.down = .{ .p = p, .row = if (h.part == .body or h.part == .close) h.row else null, .target = if (h.row < w.rows.items.len) w.rows.items[h.row] else null, .close = h.part == .close, .clicks = u.obj(event).getProperty(i64, "clickCount") };
    st.dragging = false;
}

fn mouseDragged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const down = st.down orelse return;
    if (down.row == null) return; // a press on empty space never drags
    const row = rowOfTarget(w, down) orelse {
        // The tab closed under the pointer.
        st.down = null;
        _ = cancelDrag(w);
        return;
    };
    st.drag_row = row;
    if (st.find_len > 0) return; // the filtered list is not the order a drop would change
    const p = pointOf(self, event);
    st.pointer = p;
    if (!st.dragging) {
        if (!geometry.dragStarted(p.x - down.p.x, p.y - down.p.y) or down.close) return;
        st.dragging = true;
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
    if (st.dragging) st.drag_row = rowOfTarget(w, down) orelse {
        _ = cancelDrag(w);
        return;
    };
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

/// Esc while a row is dragged: it goes back and nothing moves. False when no row is dragged.
pub fn cancelDrag(w: *Win) bool {
    const st = &w.side_state;
    if (!st.dragging) return false;
    st.dragging = false;
    st.down = null;
    st.target = null;
    st.dwell_on = false;
    st.dwell_gen += 1;
    if (st.over_board) _ = boardui.incomingClear(w);
    st.over_board = false;
    window.rebuildRows(w); // what waited for the end of the drag
    return true;
}

/// A click with the middle button closes a tab.
fn otherMouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (u.obj(event).getProperty(i64, "buttonNumber") != 2) return;
    const h = hitAt(w, pointOf(self, event));
    if (h.part != .none and w.rows.items[h.row] == .tab) commands.closeTabUser(w, w.rows.items[h.row].tab);
}

/// Where the pressed row is now, or null when it is gone.
fn rowOfTarget(w: *Win, down: Down) ?usize {
    const t = down.target orelse return null;
    return for (w.rows.items, 0..) |r, i| {
        if (std.meta.eql(r, t)) break i;
    } else null;
}

fn click(w: *Win, down: Down) void {
    if (down.row == null) {
        clearFind(w);
        return focusBack(w);
    }
    // A click ends the query; the row clicked was read from the filtered list first.
    const target = w.rows.items[rowOfTarget(w, down) orelse return];
    w.side_state.find_len = 0;
    switch (target) {
        .tab => |id| {
            if (down.close) return commands.closeTabUser(w, id);
            commands.selectTab(w, id);
            if (down.clicks >= 2) deferRename(w, false, id);
        },
        .header => |gid| {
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
    rowMenu(w, p, geometry.rowAt(p.y, w.side_state.scroll, w.rows.items) orelse return);
}

fn mouseMoved(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    hoverMon(w, u.obj(self), p);
    const h = hitAt(w, p);
    const row: ?usize = if (h.part == .none) null else h.row;
    if (row == w.side_state.hover) return;
    w.side_state.hover = row;
    redraw(w);
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    w.side_state.hover = null;
    hoverMon(w, u.obj(self), null);
    redraw(w);
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const st = &w.side_state;
    const h = listH(w);
    st.scroll = std.math.clamp(st.scroll - u.obj(event).getProperty(f64, "scrollingDeltaY"), 0, geometry.maxScroll(w.rows.items, h));
    rename.relayout(w);
    redraw(w);
}

// Context menu: the kit draws it; the tags are the same as the old NSMenu's.

const Item = overlay.Item;

/// Set while the strip builds a tab menu, so `tabItems` picks the strip's account switch.
var menu_from_strip = false;

/// The shortcut bound to `action`, or `fallback` for the ones that Ghostty's own bindings carry.
pub fn keyOf(a: std.mem.Allocator, action: keys.Action, fallback: []const u8) []const u8 {
    const t = keys.triggerFor(action) orelse return fallback;
    const b = a.alloc(u8, 32) catch return fallback;
    return keys.formatTrigger(t, b);
}

fn buildItems(a: std.mem.Allocator, w: *Win, row: usize) ?[]const Item {
    var out: std.ArrayList(Item) = .empty;
    (switch (w.rows.items[row]) {
        .tab => |id| tabItems(a, &out, w, id),
        .header => |gid| groupItems(a, &out, w, gid),
    }) catch return null;
    return if (out.items.len > 0) out.items else null;
}

/// Twelve entries in four groups, and those that only some tabs have: Keep open (a preview), the sub-agents and the other logins
/// (an agent).
fn tabItems(a: std.mem.Allocator, out: *std.ArrayList(Item), w: *Win, id: ws.Id) !void {
    const st = &w.side_state;
    const t = w.model.tab(id) orelse return;
    st.menu = .{ .is_group = false, .id = id };
    const file = t.kind() == .file;
    const board = t.isBoard();
    if (t.isPreview()) try out.append(a, .{ .title = "Keep open", .tag = T_KEEP, .glyph = "checkmark" });
    // A file has no name of its own.
    try out.append(a, .{ .title = "Rename", .tag = T_RENAME, .glyph = "pencil", .enabled = !file, .key = keyOf(a, .rename_tab, "") });
    try out.append(a, .{ .title = "Duplicate", .tag = T_DUPLICATE, .glyph = "plus.square.on.square", .enabled = !file and !board });
    try out.append(a, .{ .title = if (t.pinned) "Unpin" else "Pin", .tag = T_PIN, .glyph = if (t.pinned) "pin.slash" else "pin", .key = keyOf(a, .toggle_pin, "") });
    const muted = notifications.isMuted(w, id);
    if (muted or runtime.settings.tab_mute) try out.append(a, .{ .title = if (muted) "Unmute notifications" else "Mute notifications", .tag = T_MUTE, .glyph = if (muted) "bell" else "bell.slash" });
    if (agents.entryOfTab(w, id)) |e| {
        const subs = agents.subAgentList(a, e);
        if (subs.len > 0) {
            const kids = try a.alloc(Item, subs.len);
            for (subs, 0..) |r, i| kids[i] = .{ .title = subagents.label(try a.alloc(u8, 64), r, fsutil.now()), .tag = T_SUB + @as(i64, @intCast(i)) };
            try out.append(a, .{ .title = "Sub-agents", .children = kids, .glyph = "person.2" });
        }
    }
    try acctmenu.append(a, out, w, id, T_MOVE, T_SWITCH, if (menu_from_strip) .tabstrip else .sidebar);
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Move to group", .children = try groupChoices(a, w, id, !file and !board), .glyph = "folder" });
    if (!file and !board) try out.append(a, .{ .title = "Icon and colour", .children = try lookChoices(a, t), .glyph = "paintpalette" });
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Split right", .tag = T_SPLIT_RIGHT, .glyph = "rectangle.split.2x1", .enabled = !file and !board, .key = keyOf(a, .split_right, "\u{2318}D") });
    try out.append(a, .{ .title = "Split down", .tag = T_SPLIT_DOWN, .glyph = "rectangle.split.1x2", .enabled = !file and !board, .key = keyOf(a, .split_down, "\u{21e7}\u{2318}D") });
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Close others", .tag = T_CLOSE_OTHERS, .glyph = "xmark.square", .enabled = w.model.tabCount() > 1 });
    try out.append(a, .{ .title = "Close", .tag = T_CLOSE, .glyph = "xmark", .destructive = true, .key = keyOf(a, .close_tab, "\u{2318}W") });
}

/// New group, the other groups in their colours, out of the group, and the sections of the boards that take this tab.
fn groupChoices(a: std.mem.Allocator, w: *Win, id: ws.Id, to_board: bool) ![]const Item {
    const st = &w.side_state;
    const own = w.model.groupOf(id);
    var out: std.ArrayList(Item) = .empty;
    try out.append(a, .{ .title = "New group", .tag = T_NEW_GROUP, .glyph = "plus" });
    if (own != null) try out.append(a, .{ .title = "Remove from group", .tag = T_REMOVE, .glyph = "minus.circle" });
    var first = true;
    for (w.model.items.items, 0..) |it, gi| if (it == .group and (own == null or own.? != it.group.id)) {
        if (first) try out.append(a, .{ .rule = true });
        first = false;
        try out.append(a, .{ .title = if (it.group.name.len > 0) it.group.name else color_names[it.group.color % 8], .tag = T_ADD_TO + @as(i64, @intCast(gi)), .tint = groupColor(it.group.color) });
    };
    st.attach_n = 0;
    if (!to_board) return out.items;
    for (w.model.items.items) |*it| {
        const tabs: []const ws.Tab = switch (it.*) {
            .tab => |*x| @as([*]const ws.Tab, @ptrCast(x))[0..1],
            .group => |g| g.tabs.items,
        };
        for (tabs) |*bt| {
            if (!bt.isBoard()) continue;
            var sids: std.ArrayList(ws.Id) = .empty;
            defer sids.deinit(gpa);
            try bt.panes.sectionIds(&sids);
            // Section 0 is a new one.
            try sids.append(gpa, 0);
            if (st.attach_n + sids.items.len > st.attach.len) return out.items;
            try out.append(a, .{ .rule = true });
            const name = w.model.displayTitle(bt.id);
            for (sids.items) |sid| {
                const sec: []const u8 = if (sid == 0) "new section" else (bt.panes.findSection(sid) orelse continue).name;
                st.attach[st.attach_n] = .{ .board = bt.id, .section = sid };
                try out.append(a, .{ .title = try std.fmt.allocPrint(a, "{s}: {s}", .{ name, sec }), .tag = T_ATTACH + @as(i64, @intCast(st.attach_n)), .glyph = "square.grid.2x2" });
                st.attach_n += 1;
            }
        }
    }
    return out.items;
}

fn lookChoices(a: std.mem.Allocator, t: *const ws.Tab) ![]const Item {
    var out: std.ArrayList(Item) = .empty;
    try out.append(a, .{ .title = "Default colour", .tag = T_COLOR - 1, .checked = t.color == null });
    for (color_names, 0..) |n, i| try out.append(a, .{ .title = n, .tag = T_COLOR + @as(i64, @intCast(i)), .checked = t.color != null and t.color.? == i, .tint = groupColor(@intCast(i)) });
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "No icon of its own", .tag = T_ICON - 1, .checked = t.icon == null });
    for (presets, 0..) |e, i| try out.append(a, .{ .title = e, .tag = T_ICON + @as(i64, @intCast(i)), .checked = if (t.icon) |cur| std.mem.eql(u8, cur, e) else false });
    try out.append(a, .{ .title = "Other icon\u{2026}", .tag = T_ICON - 2 });
    return out.items;
}

/// The rest is in the editing popover.
fn groupItems(a: std.mem.Allocator, out: *std.ArrayList(Item), w: *Win, gid: ws.Id) !void {
    _ = w.model.group(gid) orelse return;
    w.side_state.menu = .{ .is_group = true, .id = gid };
    try out.append(a, .{ .title = "Rename", .tag = T_RENAME_GROUP, .glyph = "pencil" });
    try out.append(a, .{ .title = "Edit group\u{2026}", .tag = T_EDIT_GROUP, .glyph = "paintpalette" });
    try out.append(a, .{ .title = "New tab in group", .tag = T_NEW_IN_GROUP, .glyph = "plus" });
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Ungroup", .tag = T_UNGROUP, .glyph = "minus.circle" });
    try out.append(a, .{ .title = "Close group", .tag = T_CLOSE_GROUP, .glyph = "xmark", .destructive = true });
}

/// The menu of row `row`, opened in the sidebar.
fn rowMenu(w: *Win, p: u.Point, row: usize) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const items = buildItems(arena.allocator(), w, row) orelse return;
    overlay.showMenu(w.ns, w.side, p, items, w, menuPicked);
}

/// The menu of a tab or a group, opened from the strip on top. `p` is a point of `view`.
pub fn menuAt(w: *Win, view: objc.Object, p: u.Point, is_group: bool, id: ws.Id) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // The account entries have their own switch for the strip (acct-entry-tabstrip).
    menu_from_strip = true;
    defer menu_from_strip = false;
    var out: std.ArrayList(Item) = .empty;
    (if (is_group) groupItems(a, &out, w, id) else tabItems(a, &out, w, id)) catch return;
    if (out.items.len > 0) overlay.showMenu(w.ns, view, p, out.items, w, menuPicked);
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

/// Every tab but `id`; pinned tabs stay. One question for all of them when an agent or a command would stop.
fn closeOthers(w: *Win, id: ws.Id) void {
    var ids: std.ArrayList(ws.Id) = .empty;
    defer ids.deinit(gpa);
    for (w.model.items.items) |*it| switch (it.*) {
        .tab => |*t| if (t.id != id and !t.pinned) ids.append(gpa, t.id) catch return,
        .group => |*g| for (g.tabs.items) |*t| if (t.id != id and !t.pinned) ids.append(gpa, t.id) catch return,
    };
    commands.closeTabsUser(w, ids.items);
}

/// A new tab after `id` with its folder, its group and its look; the tab of an agent starts the same agent, with a new chat.
fn duplicate(w: *Win, id: ws.Id) void {
    const t = w.model.tab(id) orelse return;
    const icon: ?[]u8 = if (t.icon) |ic| gpa.dupe(u8, ic) catch null else null;
    defer if (icon) |ic| gpa.free(ic);
    const color = t.color;
    const provider: ?agents.Provider = if (agents.entryOfTab(w, id)) |e| (if (e.reading()) |rd| rd.provider else null) else null;
    const cwd: ?[]u8 = if (w.model.activeCwd(id)) |d| gpa.dupe(u8, d) catch null else null;
    defer if (cwd) |d| gpa.free(d);
    const made = if (provider) |p|
        agents.startInNewTab(w, p, cwd, null) catch |e| return u.log("duplicate tab failed: {s}", .{@errorName(e)})
    else
        w.model.newTab(.{ .cwd = cwd }) catch |e| return u.log("duplicate tab failed: {s}", .{@errorName(e)});
    if (w.model.locate(id)) |loc| w.model.moveTab(made.tab, if (loc.sub) |j|
        .{ .group = .{ .id = w.model.items.items[loc.item].group.id, .index = j + 1 } }
    else
        .{ .top = loc.item + 1 }) catch {};
    w.model.setIcon(made.tab, icon) catch {};
    w.model.setColor(made.tab, color);
    window.changed(w);
}

/// "Edit group…": the editing popover hangs from the group's heading, or from its chip in the strip.
fn editGroup(w: *Win, gid: ws.Id) void {
    const r = if (runtime.settings.vertical_tabs)
        (if (rowOfGroup(w, gid)) |i| rowRect(w, i) else return)
    else
        w.side.msgSend(u.Rect, "convertRect:fromView:", .{ tabstrip.chipBox(w, gid) orelse return, w.title_view.value });
    grouppop.show(w, gid, r);
}

/// Applies a context-menu choice to the row the menu was opened on.
pub fn runMenu(w: *Win, tag: i64) void {
    const target = w.side_state.menu orelse return;
    const m = &w.model;
    const id = target.id;
    switch (tag) {
        T_RENAME => beginRenameTab(w, id),
        T_DUPLICATE => return duplicate(w, id),
        T_SPLIT_RIGHT, T_SPLIT_DOWN => {
            if (id != m.active) commands.selectTab(w, id);
            const pane = w.activePane() orelse return;
            return commands.splitPane(w, w.surfaces.get(pane) orelse return, if (tag == T_SPLIT_RIGHT) .horizontal else .vertical, false);
        },
        T_CLOSE_OTHERS => return closeOthers(w, id),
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
    if (w.model.tab(id) != null) rename.begin(w, false, id, titleOf(w, id));
}

pub fn beginRenameGroup(w: *Win, id: ws.Id) void {
    if (w.model.group(id)) |g| rename.begin(w, true, id, g.name);
}

fn afterEdit(ctx: ?*anyopaque) callconv(.c) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    window.changed(w);
}
