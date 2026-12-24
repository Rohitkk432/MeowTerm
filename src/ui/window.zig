//! One NSWindow per model window: sidebar on the left, one container on the right that holds every
//! surface of the window for the surface's whole life (B2). The model is the only source of truth:
//! `changed` makes surfaces, layout, sidebar, focus and the session file follow it.
const std = @import("std");
const c = @import("ghostty_c");
const u = @import("../app/objc_util.zig");
const applog = @import("../app/log.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const panes = @import("../model/panes.zig");
const persist = @import("../model/persist.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const Surface = surface_view.Surface;
const sidebar = @import("sidebar.zig");
const focus = @import("focus.zig");
const runtime = @import("../ghostty/runtime.zig");
const session = @import("session.zig");
const theme = @import("theme.zig");
const overlay = @import("overlay.zig");
const agentbar = @import("agentbar.zig");
const statusbar = @import("statusbar.zig");
const agents = @import("../agent/manager.zig");
const agent_state = @import("../agent/state.zig");
const gitwatch = @import("../agent/gitwatch.zig");
const calmrow = @import("../model/calmrow.zig");
const commands = @import("commands.zig");
const rename = @import("rename.zig");
const a11y = @import("a11y.zig");
const geometry = @import("geometry.zig");
const look = @import("look.zig");
const themes = @import("themes.zig");
const titlerow = @import("titlerow.zig");
const zoom = @import("zoom.zig");
const draw = @import("draw.zig");
const settings_ui = @import("settings.zig");
const selftest = @import("../testing/selftest.zig");
const panel = @import("panel.zig");
const bridge = @import("../ipc/app_host.zig");
const fileview = @import("fileview.zig");
const files_ui = @import("files.zig");
const boardui = @import("boardui.zig");
const panefocus = @import("panefocus.zig");
const toast = @import("toast.zig");
const ports = @import("../agent/ports.zig");
const keymode = @import("keymode.zig");
const boardlayout = @import("../model/boardlayout.zig");
const tabstrip = @import("tabstrip.zig");
const recents = @import("../model/recents.zig");
const paths = @import("../app/paths.zig");
const panecap = @import("../model/panecap.zig");
const downloads_ui = @import("downloads_ui.zig");
const update_ui = @import("update_ui.zig");
const gpa = std.heap.c_allocator;

pub const min_sidebar = look.sidebar.min_width;
pub const max_sidebar = look.sidebar.max_width;
pub const collapsed_width = look.sidebar.collapsed_width;

pub const Win = struct {
    /// Unique in the process; what `meow` calls the window.
    uid: u64 = 0,
    ns: objc.Object,
    /// The window's content view: the title row on top, the split view below it.
    root: objc.Object = undefined,
    title_view: objc.Object = undefined,
    /// The bottom status bar (ui/statusbar.zig); hidden while the option is off.
    status_view: objc.Object = undefined,
    title_state: titlerow.State = .{},
    split: objc.Object,
    side: objc.Object,
    /// The right side of the split: the tab container above, the bottom panel below (R3).
    column: objc.Object = undefined,
    /// E1: the two cards cast their shadows from layers of their own, below them (a masked card layer cannot cast one).
    shadow_layers: [2]?objc.Object = .{ null, null },
    container: objc.Object,
    panel_view: objc.Object = undefined,
    /// How far the terminal panel's shell list is scrolled.
    panel_scroll: f64 = 0,
    /// The 28 point strip under the terminal: launch buttons, or the agent bar (ui/agentbar.zig).
    agent_view: objc.Object = undefined,
    agent_height: f64 = 0,
    /// The control of the agent bar the keyboard is on, counted from the left; null while the keyboard is somewhere else.
    agent_kbd: ?usize = null,
    panel_focus: bool = false,
    panel_drag: bool = false,
    /// Shell command lines for panes whose surface does not exist yet (`meow tab new -- cmd`).
    pending: std.AutoHashMapUnmanaged(ws.Id, []u8) = .empty,
    model: ws.Window,
    surfaces: std.AutoHashMapUnmanaged(ws.Id, *Surface) = .empty,
    rows: std.ArrayList(ws.Row) = .empty,
    sidebar_visible: bool = true,
    sidebar_width: f64 = 220,
    collapsed: bool = false,
    side_state: sidebar.State = .{},
    adjusting: bool = false,
    empty_close: bool = false,
    dead: bool = false,
    /// Full screen (M3): the macOS title bar slides in over the top; the title row moves down by `reveal`.
    fullscreen: bool = false,
    reveal: f64 = 0,
    /// Draggable split dividers: a pool of overlay views, the first `div_used` placed for the active tab.
    dividers: std.ArrayList(*DivState) = .empty,
    div_used: usize = 0,
    /// Pane captions: a pool of views like the dividers, the first `cap_used` placed for the active tab.
    captions: std.ArrayList(*CapState) = .empty,
    cap_used: usize = 0,
    /// R5: the file panes' views, by pane id, .
    files: std.AutoHashMapUnmanaged(ws.Id, *fileview.FileView) = .empty,
    /// Files shown in this window, newest first (Go to File lists them while nothing is typed).
    recent_files: std.ArrayList([]u8) = .empty,
    /// R6: the overlay with the sections' and tiles' headers of the active board.
    board: ?*boardui.Ui = null,
    /// Dim layers and the focus outline of the active split (ui/panefocus.zig); null until the first split.
    focus_fx: ?*anyopaque = null,
    /// The unsaved-files question was answered for this window's close.
    files_guarded: bool = false,

    pub fn activePane(self: *const Win) ?ws.Id {
        const t = self.model.tab(self.model.active) orelse return null;
        return t.active_pane;
    }

    /// The sidebar shows bare icons: because that is the chosen look, or because Cmd-B flipped it. In the icon look the flip shows
    /// the names.
    pub fn rail(self: *const Win) bool {
        return self.collapsed != (runtime.settings.sidebar_rows == .icons);
    }

    pub fn currentWidth(self: *const Win) f64 {
        return if (self.rail()) look.z(collapsed_width) else self.sidebar_width;
    }
};

/// One divider overlay: the split it moves and the geometry of the last layout.
pub const DivState = struct {
    win: *Win,
    view: objc.Object,
    div: panes.Divider,
    dragging: bool = false,
    snapped: bool = false,
    /// Side a's length when a board drag began (for the snap label).
    start_a: f64 = 0,
    /// Under the pointer: 0 nothing, 1 the line, 2 the grip of a tile divider.
    over: u8 = 0,
    /// A grip being pulled: where it started along the axis, and how far it is now.
    room: bool = false,
    room_from: f64 = 0,
    room_delta: f64 = 0,
};

/// One caption strip above a pane of a split.
pub const CapState = struct {
    win: *Win,
    view: objc.Object,
    pane: ws.Id = 0,
    /// The agent, program or file in the pane.
    name: [120]u8 = undefined,
    name_len: usize = 0,
    /// The branch of an agent's folder.
    branch: [80]u8 = undefined,
    branch_len: usize = 0,
    active: bool = false,
    mark: ?draw.Mark = null,
    hover: bool = false,
};

pub var wins: std.ArrayList(*Win) = .empty;
var next_uid: u64 = 1;
pub var palette: theme.Palette = undefined;
pub var quitting = false;

/// The app is quitting: a save still waiting for its delay is written now, while the windows still exist.
pub fn beginQuit() void {
    if (save_pending) saveNow();
    quitting = true;
}

var window_class: ?objc.Class = null;
var delegate_class: ?objc.Class = null;
var container_class: ?objc.Class = null;
var divider_class: ?objc.Class = null;
var caption_class: ?objc.Class = null;
var split_class: ?objc.Class = null;

pub fn winOf(s: *Surface) ?*Win {
    const w: *Win = @ptrCast(@alignCast(s.owner orelse return null));
    return if (w.dead) null else w;
}

fn fromNs(ns: u.Id) ?*Win {
    for (wins.items) |w| if (w.ns.value == ns) return w;
    return null;
}

/// The window commands act on: the key window, else the main one, else the newest.
pub fn current() ?*Win {
    const app = u.app();
    inline for (.{ "keyWindow", "mainWindow" }) |name| {
        const ns = app.getProperty(u.Id, name);
        if (ns != null) if (fromNs(ns)) |w| return w;
    }
    return if (wins.items.len > 0) wins.items[wins.items.len - 1] else null;
}

// Following the model

fn eachTab(w: *Win, comptime f: anytype, ctx: anytype) void {
    for (w.model.items.items) |*it| switch (it.*) {
        .tab => |*t| f(w, t, ctx),
        .group => |*g| for (g.tabs.items) |*t| f(w, t, ctx),
    };
}

/// A surface for pane `pid` inside `parent`. `cwd` and a pending command (`meow tab new -- cmd`) are used once.
fn createSurface(w: *Win, pid: ws.Id, tab_id: ws.Id, cwd_in: ?[]const u8, parent: objc.Object) void {
    const cwd: ?[:0]u8 = if (cwd_in) |d| gpa.dupeSentinel(u8, d, 0) catch null else null;
    defer if (cwd) |d| gpa.free(d);
    var cmd: ?[:0]u8 = null;
    if (w.pending.fetchRemove(pid)) |kv| {
        defer gpa.free(kv.value);
        cmd = gpa.dupeSentinel(u8, kv.value, 0) catch null;
    }
    defer if (cmd) |cz| gpa.free(cz);
    const s = surface_view.create(.{
        .cwd = cwd,
        .command = cmd,
        .pane = pid,
        .tab = tab_id,
        .owner = w,
        .context = if (w.surfaces.count() == 0) c.GHOSTTY_SURFACE_CONTEXT_WINDOW else c.GHOSTTY_SURFACE_CONTEXT_TAB,
    }) catch |e| {
        u.log("surface create failed: {s}", .{@errorName(e)});
        return;
    };
    s.view.msgSend(void, "setFrame:", .{parent.getProperty(u.Rect, "bounds")});
    s.view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 0)});
    parent.msgSend(void, "addSubview:", .{s.view.value});
    s.shown = null;
    s.setVisible(false);
    w.surfaces.put(gpa, pid, s) catch {};
}

fn makeSurfaces(w: *Win, t: *ws.Tab, _: void) void {
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    t.panes.leaves(&leaves) catch return;
    for (leaves.items) |pid| {
        if (w.surfaces.contains(pid)) continue;
        const pane = t.panes.find(pid).?;
        if (pane.kind != .terminal) continue;
        createSurface(w, pid, t.id, pane.cwd, w.container);
    }
}

/// A view for every file pane, and the path of a preview that the next one replaced.
fn makeFiles(w: *Win, t: *ws.Tab, _: void) void {
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    t.panes.leaves(&leaves) catch return;
    for (leaves.items) |pid| {
        const pane = t.panes.find(pid).?;
        if (pane.kind != .file) continue;
        const path = pane.path orelse continue;
        if (w.files.get(pid)) |fv| {
            fileview.setPath(fv, path);
            continue;
        }
        if (fileview.create(w, pid, path, w.container)) |fv| w.files.put(gpa, pid, fv) catch fileview.destroy(fv);
    }
}

/// Shell surfaces start when the panel is first shown, then live as long as the shell does.
fn makeShellSurfaces(w: *Win) void {
    if (!w.model.panel.visible) return;
    for (w.model.panel.shells.items) |sh| {
        if (w.surfaces.contains(sh.pane.id)) continue;
        createSurface(w, sh.pane.id, 0, sh.pane.cwd, w.column);
    }
}

fn sync(w: *Win) void {
    eachTab(w, makeSurfaces, {});
    eachTab(w, makeFiles, {});
    makeShellSurfaces(w);
    // A surface goes when its pane is gone or became a file or a slot. One that moved to another tab
    // (a tab attached to a board, a tile that left it) follows its pane and goes on running.
    var gone: std.ArrayList(ws.Id) = .empty;
    defer gone.deinit(gpa);
    var it = w.surfaces.iterator();
    while (it.next()) |e| {
        const pid = e.key_ptr.*;
        if (w.model.panelShell(pid) != null) continue;
        const pane = w.model.paneRef(pid);
        const owner = w.model.tabOfPane(pid);
        if (pane == null or owner == null or pane.?.kind != .terminal) {
            gone.append(gpa, pid) catch {};
        } else e.value_ptr.*.tab = owner.?;
    }
    for (gone.items) |pid| {
        if (w.surfaces.fetchRemove(pid)) |kv| kv.value.destroy();
    }
    gone.clearRetainingCapacity();
    var fit = w.files.iterator();
    while (fit.next()) |e| {
        const pane = w.model.paneRef(e.key_ptr.*);
        if (pane == null or pane.?.kind != .file) gone.append(gpa, e.key_ptr.*) catch {};
    }
    for (gone.items) |pid| {
        if (w.files.fetchRemove(pid)) |kv| fileview.destroy(kv.value);
    }
    gone.clearRetainingCapacity();
}

fn hidePane(w: *Win, pid: ws.Id) void {
    if (w.surfaces.get(pid)) |s| s.setVisible(false);
    if (w.files.get(pid)) |fv| fileview.setVisible(fv, false);
}

fn layoutTab(w: *Win, t: *ws.Tab, _: void) void {
    const b = w.container.getProperty(u.Rect, "bounds");
    var placed: std.ArrayList(panes.Placed) = .empty;
    defer placed.deinit(gpa);
    var divs: std.ArrayList(panes.Divider) = .empty;
    defer divs.deinit(gpa);
    var secs: std.ArrayList(panes.SectionRect) = .empty;
    defer secs.deinit(gpa);
    const active = t.id == w.model.active;
    if (!active) {
        var leaves: std.ArrayList(ws.Id) = .empty;
        defer leaves.deinit(gpa);
        t.panes.leaves(&leaves) catch return;
        for (leaves.items) |pid| hidePane(w, pid);
        return;
    }
    const area = panes.Rect{ .x = 0, .y = 0, .w = b.w, .h = b.h };
    t.panes.layoutBoard(area, &placed, &divs, &secs) catch return;
    const board = t.isBoard();
    // A zoomed tile fills the tab; the layout under it does not change.
    if (board) if (boardui.zoomedPane(w)) |zp| if (t.panes.find(zp) != null) {
        placed.clearRetainingCapacity();
        divs.clearRetainingCapacity();
        secs.clearRetainingCapacity();
        placed.append(gpa, .{ .pane = zp, .rect = area }) catch return;
    };
    const tile_h = if (board) look.z(look.board.tile_header) else 0;
    var shown_panes: usize = 0;
    for (placed.items) |p| {
        const pane = t.panes.find(p.pane) orelse continue;
        if (pane.kind != .slot) shown_panes += 1;
    }
    const cap_h = if (!board and panecap.wanted(runtime.settings.pane_captions, shown_panes, b.h, look.z(look.split.caption_min_tab_h))) look.z(look.split.caption_h) else 0;
    var fx_ids: [8]ws.Id = undefined;
    var fx_rects: [8]u.Rect = undefined;
    var fx_n: usize = 0;
    for (placed.items) |p| {
        const pane = t.panes.find(p.pane) orelse continue;
        if (pane.kind == .slot) continue;
        // A chip (under 64 points tall) is its header alone: the terminal or file waits, hidden.
        if (board and boardui.isChip(p.rect)) {
            hidePane(w, p.pane);
            continue;
        }
        const top = if (board) tile_h else cap_h;
        if (cap_h > 0) placeCaption(w, t, p.pane, p.rect, b.h, cap_h);
        const h = @max(p.rect.h - top, 1);
        const want = u.Rect{ .x = p.rect.x, .y = b.h - (p.rect.y + top) - h, .w = p.rect.w, .h = h };
        if (!board and fx_n < fx_ids.len) {
            fx_ids[fx_n] = p.pane;
            fx_rects[fx_n] = want;
            fx_n += 1;
        }
        switch (pane.kind) {
            .terminal => {
                const s = w.surfaces.get(p.pane) orelse continue;
                const have = s.view.getProperty(u.Rect, "frame");
                if (have.x != want.x or have.y != want.y or have.w != want.w or have.h != want.h) s.view.msgSend(void, "setFrame:", .{want});
                s.setVisible(true);
            },
            .file => {
                const fv = w.files.get(p.pane) orelse continue;
                // File views are flipped containers placed like the surfaces: bottom-left origin.
                fileview.setFrame(fv, want);
                fileview.setVisible(fv, true);
            },
            .slot => {},
        }
    }
    // What the layout did not place (under a zoomed tile, a slot) is hidden.
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    t.panes.leaves(&leaves) catch return;
    for (leaves.items) |pid| {
        var shown = false;
        for (placed.items) |p| if (p.pane == pid) {
            shown = (t.panes.find(pid).?.kind != .slot);
        };
        if (!shown) hidePane(w, pid);
    }
    if (board) boardui.update(w, t.id, secs.items, placed.items) else boardui.clear(w);
    if (board) panefocus.clear(w) else panefocus.apply(w, fx_ids[0..fx_n], fx_rects[0..fx_n]);
    placeDividers(w, divs.items, b.h);
}

pub fn layout(w: *Win) void {
    w.div_used = 0;
    w.cap_used = 0;
    eachTab(w, layoutTab, {});
    for (w.dividers.items[@min(w.div_used, w.dividers.items.len)..]) |d| d.view.msgSend(void, "setHidden:", .{true});
    for (w.captions.items[@min(w.cap_used, w.captions.items.len)..]) |cp| {
        cp.hover = false; // no exit event comes for a hidden view
        cp.view.msgSend(void, "setHidden:", .{true});
    }
}

// Pane captions. A strip `look.split.caption_h` tall above each pane of a split: the agent's state and name, or the running program.
// A click on it focuses the pane. The pool grows as tabs need it and hides what a layout leaves unused.

fn capFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn capState(self: u.Id) ?*CapState {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const st: *CapState = @ptrCast(@alignCast(p));
    return if (st.win.dead) null else st;
}

/// Fills `cs` for a pane; true when anything it shows changed.
fn fillCaption(w: *Win, t: *ws.Tab, pane_id: ws.Id, cs: *CapState) bool {
    const pane = t.panes.find(pane_id) orelse return false;
    const agent = if (pane.kind == .file) null else agents.providerOfPane(w, pane_id);
    const name = if (pane.kind == .file)
        std.fs.path.basename(pane.path orelse "")
    else if (agent) |a|
        agent_state.nameOf(a)
    else
        calmrow.shellTitle(agents.programOfPane(w, pane_id), pane.title orelse "");
    var branch: []const u8 = "";
    if (agent != null) if (pane.cwd) |cwd| {
        gitwatch.touch(cwd, false);
        if (gitwatch.lookup(cwd)) |g| branch = g.branch;
    };
    const mark: ?draw.Mark = if (agents.paneState(w, pane_id)) |st| switch (st) {
        .needs_you => .needs_you,
        .working => .working,
        else => if (runtime.settings.pane_caption_state and agents.paneDone(w, pane_id)) .done else null,
    } else null;
    const active = pane_id == t.active_pane;
    const n = name[0..@min(name.len, cs.name.len)];
    const br = branch[0..@min(branch.len, cs.branch.len)];
    if (cs.pane == pane_id and cs.active == active and cs.mark == mark and std.mem.eql(u8, cs.name[0..cs.name_len], n) and std.mem.eql(u8, cs.branch[0..cs.branch_len], br)) return false;
    cs.pane = pane_id;
    cs.active = active;
    cs.mark = mark;
    cs.name_len = n.len;
    @memcpy(cs.name[0..n.len], n);
    cs.branch_len = br.len;
    @memcpy(cs.branch[0..br.len], br);
    return true;
}

fn placeCaption(w: *Win, t: *ws.Tab, pane_id: ws.Id, rect: panes.Rect, h: f64, cap_h: f64) void {
    if (w.cap_used == w.captions.items.len) {
        const cls = caption_class orelse return;
        const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 1, .h = 1 }});
        const st = gpa.create(CapState) catch return;
        st.* = .{ .win = w, .view = view };
        view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(st))));
        const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
        view.msgSend(void, "addTrackingArea:", .{area.value});
        w.container.msgSend(void, "addSubview:", .{view.value});
        w.captions.append(gpa, st) catch return;
    }
    const st = w.captions.items[w.cap_used];
    w.cap_used += 1;
    const frame = u.Rect{ .x = rect.x, .y = h - rect.y - cap_h, .w = rect.w, .h = cap_h };
    const have = st.view.getProperty(u.Rect, "frame");
    if (have.x != frame.x or have.y != frame.y or have.w != frame.w or have.h != frame.h) st.view.msgSend(void, "setFrame:", .{frame});
    if (fillCaption(w, t, pane_id, st)) st.view.msgSend(void, "setNeedsDisplay:", .{true});
    st.view.msgSend(void, "setHidden:", .{false});
}

/// The title, folder or active pane of a placed caption changed: redraw it.
fn refreshCaptions(w: *Win) void {
    const t = w.model.tab(w.model.active) orelse return;
    for (w.captions.items[0..@min(w.cap_used, w.captions.items.len)]) |cp| {
        if (fillCaption(w, t, cp.pane, cp)) cp.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

/// The close button at the right end, shown while the pointer is over the caption.
fn capClose(b: u.Rect) u.Rect {
    const d = look.z(20);
    return .{ .x = b.w - look.z(6) - d, .y = (b.h - d) / 2, .w = d, .h = d };
}

fn capDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const st = capState(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, palette.background, 1);
    var x = look.z(look.space.xl);
    const cy = b.h / 2;
    const fs = look.z(look.font.caption);
    if (st.mark) |m| {
        const d = look.z(look.tab.end_mark);
        draw.stateMark(m, x + d / 2, cy, d, 0, palette, palette.background, sidebar.arcTurn());
        x += d + look.z(look.space.sm);
        if (m == .working and !cap_ticking and !overlay.reduceMotion() and u.windowShown(st.win.ns)) {
            cap_ticking = true;
            u.onMainAfter(sidebar.anim_ms, null, capTick);
        }
    }
    const close = capClose(b);
    const right = if (st.hover) close.x - look.z(look.space.sm) else b.w - look.z(look.space.lg);
    const name = st.name[0..st.name_len];
    const nw = @min(draw.textWidth(name, fs, .semibold) + 1, @max(0, right - x));
    draw.textMid(name, x, cy, nw, fs, if (st.active) palette.text else palette.tertiary, .semibold);
    const bx = x + nw + look.z(look.space.md);
    if (st.branch_len > 0 and right - bx > look.z(30)) draw.textMid(st.branch[0..st.branch_len], bx, cy, right - bx, fs, palette.tertiary, .regular);
    if (st.active) draw.fillRect(.{ .x = x, .y = b.h - look.z(look.split.caption_underline), .w = nw, .h = look.z(look.split.caption_underline) }, palette.accent, 1);
    if (st.hover) {
        draw.fillRound(close, look.z(5), palette.surface_hover, 1);
        draw.symbolAt("xmark", close.x + close.w / 2, cy, look.z(look.font.glyph_close), look.weight.bold, palette.secondary, 1);
    }
}

var cap_ticking = false;

/// Turns the arc of a working agent's caption. It ends by itself: a caption without the mark does not ask for the next frame.
fn capTick(_: ?*anyopaque) callconv(.c) void {
    cap_ticking = false;
    for (wins.items) |w| for (w.captions.items[0..@min(w.cap_used, w.captions.items.len)]) |cp| {
        if (cp.mark != null and cp.mark.? == .working) cp.view.msgSend(void, "setNeedsDisplay:", .{true});
    };
}

fn capHover(self: u.Id, on: bool) void {
    const st = capState(self) orelse return;
    if (st.hover == on) return;
    st.hover = on;
    st.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn capEntered(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    capHover(self, true);
}

fn capExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    capHover(self, false);
}

fn capMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = capState(self) orelse return;
    const p = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    if (p.x >= capClose(u.obj(self).getProperty(u.Rect, "bounds")).x) return commands.closePaneUser(st.win, st.pane);
    focusPaneId(st.win, st.pane);
}

fn focusPaneId(w: *Win, pane: ws.Id) void {
    if (w.surfaces.get(pane)) |s| return focus.surface(s.view);
    if (w.files.get(pane)) |fv| fileview.focus(fv);
}

fn capAxLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Pane").value;
}

/// The pane's name, which a press moves the keyboard to, and its close button. VoiceOver has the button without a hover.
fn capAxChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const st = capState(self) orelse return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const close = capClose(b);
    var lb: [260]u8 = undefined;
    const word = if (st.mark) |m| switch (m) {
        .needs_you => ", needs you",
        .working => ", working",
        .done => ", done",
    } else "";
    const label = std.fmt.bufPrint(&lb, "{s}{s}{s}{s}", .{ st.name[0..st.name_len], word, if (st.branch_len > 0) ", " else "", st.branch[0..st.branch_len] }) catch st.name[0..st.name_len];
    var ib: [2][64]u8 = undefined;
    return a11y.elements(u.obj(self), &.{
        .{ .role = a11y.roles.button, .label = label, .rect = .{ .x = 0, .y = 0, .w = close.x, .h = b.h }, .selected = st.active, .ident = std.fmt.bufPrint(&ib[0], "caption:{d}:f{d}", .{ st.win.uid, st.pane }) catch "" },
        .{ .role = a11y.roles.button, .label = "Close pane (\u{2318}W)", .rect = close, .ident = std.fmt.bufPrint(&ib[1], "caption:{d}:x{d}", .{ st.win.uid, st.pane }) catch "" },
    });
}

fn capAxPress(rest: []const u8) void {
    var it = std.mem.splitScalar(u8, rest, ':');
    const w = byUid(std.fmt.parseInt(u64, it.next() orelse return, 10) catch return) orelse return;
    const what = it.next() orelse return;
    if (what.len < 2) return;
    const pane = std.fmt.parseInt(ws.Id, what[1..], 10) catch return;
    if (what[0] == 'x') commands.closePaneUser(w, pane) else focusPaneId(w, pane);
}

const grab = look.split.grab;

fn placeDividers(w: *Win, divs: []const panes.Divider, h: f64) void {
    for (divs) |d| {
        if (w.div_used == w.dividers.items.len) {
            const st = makeDivider(w) orelse return;
            w.dividers.append(gpa, st) catch return;
        }
        const st = w.dividers.items[w.div_used];
        w.div_used += 1;
        st.div = d;
        const l = d.line;
        const frame: u.Rect = switch (d.dir) {
            .horizontal => .{ .x = l.x - grab, .y = h - l.y - l.h, .w = l.w + 2 * grab, .h = l.h },
            .vertical => .{ .x = l.x, .y = h - l.y - l.h - grab, .w = l.w, .h = l.h + 2 * grab },
        };
        const have = st.view.getProperty(u.Rect, "frame");
        if (have.x != frame.x or have.y != frame.y or have.w != frame.w or have.h != frame.h) {
            st.view.msgSend(void, "setFrame:", .{frame});
            w.ns.msgSend(void, "invalidateCursorRectsForView:", .{st.view.value});
        }
        st.view.msgSend(void, "setHidden:", .{false});
        // Surfaces made later sit above older siblings; the overlay must stay on top.
        const last = w.container.getProperty(objc.Object, "subviews").msgSend(u.Id, "lastObject", .{});
        if (last != st.view.value) w.container.msgSend(void, "addSubview:positioned:relativeTo:", .{ st.view.value, @as(i64, 1), @as(?*anyopaque, null) });
    }
}

fn makeDivider(w: *Win) ?*DivState {
    const cls = divider_class orelse return null;
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 1, .h = 1 }});
    const st = gpa.create(DivState) catch return null;
    st.* = .{ .win = w, .view = view, .div = undefined };
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(st))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    w.container.msgSend(void, "addSubview:", .{view.value});
    return st;
}

fn divState(self: u.Id) ?*DivState {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const st: *DivState = @ptrCast(@alignCast(p));
    return if (st.win.dead) null else st;
}

fn activeIsBoard(w: *Win) bool {
    const t = w.model.tab(w.model.active) orelse return false;
    return t.isBoard();
}

fn divDragTo(st: *DivState, ev: u.Id) void {
    const w = st.win;
    const p = w.container.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const h = w.container.getProperty(u.Rect, "bounds").h;
    const along: f64 = if (st.div.dir == .horizontal) p.x else h - p.y;
    if (st.room) {
        st.room_delta = along - st.room_from;
        const r = boardlayout.roomPull(st.div, st.room_delta);
        boardui.setRoom(w, .{ .rect = r.rect, .opens = r.opens });
        return;
    }
    if (activeIsBoard(w)) {
        // A board's divider pulls to snap points; ⌘ held drags free.
        const d = st.div;
        const pair = (if (d.dir == .vertical) d.area.h else d.area.w) - look.split.gap;
        var buf: [32]f64 = undefined;
        var n: usize = 0;
        for (w.dividers.items[0..@min(w.div_used, w.dividers.items.len)]) |o| {
            if (o.div.dir != d.dir or o.div.node == d.node or n == buf.len) continue;
            buf[n] = if (d.dir == .vertical) o.div.line.y + o.div.line.h / 2 else o.div.line.x + o.div.line.w / 2;
            n += 1;
        }
        const free = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 20) != 0;
        const sn = boardlayout.snapRatio(d, panes.ratioAt(d, along) * pair, buf[0..n], free);
        boardlayout.apply(d.node, sn.ratio, sn.pin);
        boardui.setTick(w, boardlayout.snapTick(d, !panes.Tree.holdsSections(d.node), sn.ratio * pair, st.start_a, sn.kind));
        if ((sn.kind != .none) != st.snapped) {
            st.snapped = sn.kind != .none;
            st.view.msgSend(void, "setNeedsDisplay:", .{true});
        }
    } else panes.Tree.setRatio(st.div.node, panes.ratioAt(st.div, along));
    layout(w);
}

/// The pointer (container, top-down) is on the grip at a tile divider's middle: its whole grab across, 28 along.
fn onGrip(st: *const DivState, p: u.Point, h: f64) bool {
    const d = st.div;
    const x = p.x;
    const y = h - p.y;
    const half = look.z(look.board.grip_along) / 2;
    const gap = look.split.gap;
    return switch (d.dir) {
        .horizontal => x >= d.line.x - grab and x <= d.line.x + gap + grab and @abs(y - (d.area.y + d.area.h / 2)) <= half,
        .vertical => y >= d.line.y - grab and y <= d.line.y + gap + grab and @abs(x - (d.area.x + d.area.w / 2)) <= half,
    };
}

fn isTileDivider(st: *const DivState) bool {
    return activeIsBoard(st.win) and !panes.Tree.holdsSections(st.div.node);
}

fn divMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = divState(self) orelse return;
    st.dragging = true;
    if (activeIsBoard(st.win)) {
        const w = st.win;
        const p = w.container.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
        const h = w.container.getProperty(u.Rect, "bounds").h;
        // A drag from the grip pulls room apart; a slot opens when it is let go (it is its own undo step).
        if (isTileDivider(st) and u.obj(ev).getProperty(i64, "clickCount") < 2 and onGrip(st, p, h)) {
            st.room = true;
            st.room_from = if (st.div.dir == .horizontal) p.x else h - p.y;
            st.room_delta = 0;
            st.view.msgSend(void, "setNeedsDisplay:", .{true});
            return;
        }
        w.model.stepBegin(w.model.active);
        st.start_a = boardlayout.currentLen(st.div);
        // Double click: both sides equal.
        if (u.obj(ev).getProperty(i64, "clickCount") >= 2) {
            panes.Tree.setRatioFree(st.div.node, boardlayout.evenRatio(st.div));
            layout(w);
            return;
        }
    }
    divDragTo(st, ev);
}

var grip_cursors: [2]?objc.Object = .{ null, null };

/// the reference design `BoardCursor`: arrows apart from a line (`arrow.left.and.line.vertical.and.arrow.right` across a vertical
/// divider, its up and down twin across a horizontal one), white with a one point dark edge as the system's cursors
/// are. The system resize cursor when the symbol is missing.
fn gripCursor(across_columns: bool) objc.Object {
    const idx: usize = if (across_columns) 0 else 1;
    if (grip_cursors[idx]) |kept| return kept;
    const fallback = u.cls("NSCursor").msgSend(objc.Object, if (across_columns) "resizeLeftRightCursor" else "resizeUpDownCursor", .{});
    const name: [:0]const u8 = if (across_columns) "arrow.left.and.line.vertical.and.arrow.right" else "arrow.up.and.line.horizontal.and.arrow.down";
    const base = u.cls("NSImage").msgSend(u.Id, "imageWithSystemSymbolName:accessibilityDescription:", .{ u.str(name).value, @as(?*anyopaque, null) });
    if (base == null) return fallback;
    const sc = u.cls("NSImageSymbolConfiguration");
    const sized = sc.msgSend(objc.Object, "configurationWithPointSize:weight:", .{ @as(f64, 14), @as(f64, 0.4) });
    const tint = struct {
        fn f(base_img: u.Id, conf: objc.Object, color: objc.Object) u.Id {
            const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{color.value});
            const palette_conf = u.cls("NSImageSymbolConfiguration").msgSend(objc.Object, "configurationWithPaletteColors:", .{arr.value});
            const both = conf.msgSend(objc.Object, "configurationByApplyingConfiguration:", .{palette_conf.value});
            return u.obj(base_img).msgSend(u.Id, "imageWithSymbolConfiguration:", .{both.value});
        }
    }.f;
    const white = tint(base, sized, u.cls("NSColor").msgSend(objc.Object, "whiteColor", .{}));
    const black = tint(base, sized, u.cls("NSColor").msgSend(objc.Object, "blackColor", .{}));
    if (white == null or black == null) return fallback;
    const wsz = u.obj(white).getProperty(u.Size, "size");
    const edge: f64 = 1;
    const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithSize:", .{u.Size{ .w = wsz.w + edge * 2, .h = wsz.h + edge * 2 }});
    img.msgSend(void, "lockFocus", .{});
    const none = u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 };
    var dx: f64 = -edge;
    while (dx <= edge) : (dx += edge) {
        var dy: f64 = -edge;
        while (dy <= edge) : (dy += edge) {
            if (dx == 0 and dy == 0) continue;
            u.obj(black).msgSend(void, "drawAtPoint:fromRect:operation:fraction:", .{ u.Point{ .x = edge + dx, .y = edge + dy }, none, @as(u64, 2), @as(f64, 1) });
        }
    }
    u.obj(white).msgSend(void, "drawAtPoint:fromRect:operation:fraction:", .{ u.Point{ .x = edge, .y = edge }, none, @as(u64, 2), @as(f64, 1) });
    img.msgSend(void, "unlockFocus", .{});
    const cur = u.cls("NSCursor").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithImage:hotSpot:", .{ img.value, u.Point{ .x = (wsz.w + edge * 2) / 2, .y = (wsz.h + edge * 2) / 2 } });
    grip_cursors[idx] = cur;
    return cur;
}

fn lineCursor(st: *const DivState) objc.Object {
    return u.cls("NSCursor").msgSend(objc.Object, if (st.div.dir == .horizontal) "resizeLeftRightCursor" else "resizeUpDownCursor", .{});
}

fn divMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = divState(self) orelse return;
    if (!activeIsBoard(st.win)) return;
    const w = st.win;
    const p = w.container.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const h = w.container.getProperty(u.Rect, "bounds").h;
    const now: u8 = if (isTileDivider(st) and onGrip(st, p, h)) 2 else 1;
    if (now != st.over) {
        st.over = now;
        st.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
    (if (now == 2) gripCursor(st.div.dir == .horizontal) else lineCursor(st)).msgSend(void, "set", .{});
}

fn divExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const st = divState(self) orelse return;
    if (st.over != 0) {
        st.over = 0;
        st.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn divMouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = divState(self) orelse return;
    if (st.dragging) divDragTo(st, ev);
}

fn divMouseUp(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const st = divState(self) orelse return;
    if (!st.dragging) return;
    st.dragging = false;
    const w = st.win;
    if (st.room) {
        st.room = false;
        boardui.setRoom(w, null);
        const r = boardlayout.roomPull(st.div, st.room_delta);
        if (r.opens) {
            _ = w.model.openRoom(w.model.active, st.div.node, r.forward, r.ratio) catch |e| u.log("room failed: {s}", .{@errorName(e)});
            changed(w);
        }
        st.view.msgSend(void, "setNeedsDisplay:", .{true});
        return;
    }
    boardui.setTick(w, null);
    if (st.snapped) st.snapped = false;
    st.view.msgSend(void, "setNeedsDisplay:", .{true});
    if (activeIsBoard(w)) w.model.stepEnd(w.model.active);
    if (st.div.node.* == .split) u.log("divider: released, ratio {d:.3}", .{st.div.node.split.ratio});
    save();
}

fn divCursorRects(self: u.Id, _: u.Sel) callconv(.c) void {
    const st = divState(self) orelse return;
    const name: [:0]const u8 = if (st.div.dir == .horizontal) "resizeLeftRightCursor" else "resizeUpDownCursor";
    const cursor = u.cls("NSCursor").msgSend(objc.Object, objc.sel(name), .{});
    u.obj(self).msgSend(void, "addCursorRect:cursor:", .{ u.obj(self).getProperty(u.Rect, "bounds"), cursor.value });
}

/// The overlay is wider than the line so it can be grabbed; only the 1 point line in its middle shows.
fn divDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const st = divState(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const line = look.split.gap;
    const r: u.Rect = switch (st.div.dir) {
        .horizontal => .{ .x = (b.w - line) / 2, .y = 0, .w = line, .h = b.h },
        .vertical => .{ .x = 0, .y = (b.h - line) / 2, .w = b.w, .h = line },
    };
    const board = activeIsBoard(st.win);
    // On a board a divider under the pointer or being dragged is accent.
    const hot = st.snapped or (board and (st.dragging or st.over != 0));
    if (hot) draw.fillRect(r, palette.accent, 1) else draw.fillRect(r, palette.text, look.alpha.border_focused);
    // The grip of a tile divider: secondary on the line, accent under the pointer or while pulled.
    if (isTileDivider(st) and (st.over != 0 or st.dragging)) {
        const along = look.z(look.board.grip_along);
        const across = look.z(look.board.grip_across);
        const g: u.Rect = switch (st.div.dir) {
            .horizontal => .{ .x = (b.w - across) / 2, .y = (b.h - along) / 2, .w = across, .h = along },
            .vertical => .{ .x = (b.w - along) / 2, .y = (b.h - across) / 2, .w = along, .h = across },
        };
        draw.fillRound(g, across / 2, if (st.over == 2 or st.room) palette.accent else palette.secondary, 1);
    }
}

fn divAcceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// Window coordinates of the middle of divider `i` of the active tab. For the checks.
pub fn dividerPoint(w: *Win, i: usize) ?u.Point {
    if (i >= w.div_used) return null;
    const v = w.dividers.items[i].view;
    const f = v.getProperty(u.Rect, "frame");
    return w.container.msgSend(u.Point, "convertPoint:toView:", .{ u.Point{ .x = f.x + f.w / 2, .y = f.y + f.h / 2 }, @as(?*anyopaque, null) });
}

/// The ratio of divider `i`, for the checks.
pub fn dividerRatio(w: *Win, i: usize) ?f32 {
    if (i >= w.div_used) return null;
    const n = w.dividers.items[i].div.node;
    return if (n.* == .split) n.split.ratio else null;
}

/// The settings that decide where things are, as one number.
fn layoutKey() u64 {
    const s = &runtime.settings;
    var h = std.hash.Wyhash.init(1);
    std.hash.autoHash(&h, .{ s.vertical_tabs, s.sidebar_rows, s.tab_state, s.tab_needs, s.tab_open, s.agent_bar_size, s.status_bar, s.pane_captions });
    return h.final();
}

var layout_key: u64 = 0;

/// Colours, window appearance and sidebar follow the palette after a config reload.
pub fn refreshTheme() void {
    look.setLight(palette.is_light);
    // The light or dark look that matches the theme's background, so menus and controls agree.
    const ap = u.cls("NSAppearance").msgSend(objc.Object, "appearanceNamed:", .{u.str(if (palette.is_light) "NSAppearanceNameAqua" else "NSAppearanceNameDarkAqua").value});
    // The menu, Settings and an edit of the config file all end here, so this is where a change of the layout is seen.
    const key = layoutKey();
    if (key != layout_key) {
        layout_key = key;
        for (wins.items) |w| rename.finish(w, true);
        relayoutAll();
    }
    for (wins.items) |w| {
        w.ns.msgSend(void, "setAppearance:", .{ap.value});
        w.ns.msgSend(void, "setBackgroundColor:", .{draw.col(palette.sidebar, 1).value});
        styleCards(w);
        titlerow.redraw(w);
        w.split.msgSend(void, "setNeedsDisplay:", .{true});
        sidebar.redraw(w);
        w.side.msgSend(void, "setNeedsDisplay:", .{true});
        var fi = w.files.valueIterator();
        while (fi.next()) |fv| fileview.restyle(fv.*);
        boardui.redraw(w);
    }
    themes.refresh();
    settings_ui.refresh();
}

/// The sidebar and the tabs on top are two layouts: with the tabs on top there is never a sidebar.
pub fn sideShown(w: *const Win) bool {
    return w.sidebar_visible and runtime.settings.vertical_tabs;
}

/// The title row and the split view take their sizes from the zoom (R4).
pub fn layoutRoot(w: *Win) void {
    const b = w.root.getProperty(u.Rect, "bounds");
    const th = geometry.titleRowH();
    const r = w.reveal;
    w.title_view.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = b.h - th - r, .w = b.w, .h = th }});
    // Tuxedo: the panels float on the backdrop, one inset from the window's left, right and bottom edges.
    const inset = look.z(look.space.panel_inset);
    // The status bar, when on, takes the bottom row and the panels sit above it.
    const sb = statusbar.height();
    w.status_view.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = b.w, .h = sb }});
    w.status_view.msgSend(void, "setHidden:", .{sb == 0});
    const bottom = if (sb > 0) sb else inset;
    // The sidebar goes to the window's edge, and its rows keep their own distance from it.
    const left = if (sideShown(w)) 0 else inset;
    w.split.msgSend(void, "setFrame:", .{u.Rect{ .x = left, .y = bottom, .w = @max(0, b.w - left - inset), .h = @max(0, b.h - th - r - bottom) }});
    styleCards(w);
    downloads_ui.place(w);
    rename.relayout(w);
}

/// The sidebar and the terminal column are rounded cards with a hairline edge (radius.panel, 14 at 100 percent).
fn styleCards(w: *Win) void {
    const edge = draw.col(palette.text, look.alpha.border).getProperty(?*anyopaque, "CGColor");
    // S1: the sidebar is the window's ground (no card, no border); only the terminal column is a card, without a line.
    const calm = runtime.settings.calm_card;
    // The ground of the whole window: the row on top and the sidebar draw it themselves, the gaps round the card show this.
    w.root.msgSend(void, "setWantsLayer:", .{true});
    w.root.getProperty(objc.Object, "layer").msgSend(void, "setBackgroundColor:", .{draw.col(palette.sidebar, 1).getProperty(?*anyopaque, "CGColor")});
    for ([_]objc.Object{ w.side, w.column }, 0..) |v, i| {
        v.msgSend(void, "setWantsLayer:", .{true});
        const l = v.getProperty(objc.Object, "layer");
        const flat = calm and i == 0;
        l.msgSend(void, "setCornerRadius:", .{if (flat) 0 else look.z(look.radius.panel)});
        l.msgSend(void, "setMasksToBounds:", .{true});
        l.msgSend(void, "setBorderWidth:", .{if (calm) 0 else look.stroke.hairline});
        l.msgSend(void, "setBorderColor:", .{edge});
    }
    placeShadows(w);
}

/// E1 (the roadmap's elevation table): 0 10 24 black 38 percent (14 on light), under each card. The layer is a plain rounded
/// rectangle behind the card; the card hides all of it but its shadow.
pub fn placeShadows(w: *Win) void {
    w.split.msgSend(void, "setWantsLayer:", .{true});
    const host = w.split.getProperty(objc.Object, "layer");
    for ([_]objc.Object{ w.side, w.column }, 0..) |v, i| {
        const sh = w.shadow_layers[i] orelse blk: {
            const l = u.cls("CALayer").msgSend(objc.Object, "layer", .{});
            host.msgSend(void, "insertSublayer:atIndex:", .{ l.value, @as(u32, 0) });
            w.shadow_layers[i] = l;
            break :blk l;
        };
        const f = v.getProperty(u.Rect, "frame");
        sh.msgSend(void, "setFrame:", .{f});
        sh.msgSend(void, "setCornerRadius:", .{look.z(look.radius.panel)});
        sh.msgSend(void, "setBackgroundColor:", .{draw.col(palette.background, 1).getProperty(?*anyopaque, "CGColor")});
        sh.msgSend(void, "setShadowOpacity:", .{@as(f32, @floatCast(if (runtime.settings.calm_card) 0 else if (palette.is_light) look.shadow.e1_light else look.shadow.e1_dark))});
        sh.msgSend(void, "setShadowRadius:", .{look.z(look.shadow.e1_radius)});
        sh.msgSend(void, "setShadowOffset:", .{u.Size{ .w = 0, .h = -look.z(look.shadow.e1_dy) }});
        sh.msgSend(void, "setShadowColor:", .{u.nsColor(0, 0, 0, 1).getProperty(?*anyopaque, "CGColor")});
    }
}

/// After a zoom change: every window lays out again at the new scale.
pub fn relayoutAll() void {
    for (wins.items) |w| {
        // An open hover card has the old size and place; the next move of the pointer opens it again.
        overlay.hideCard(w.ns);
        w.side_state.hover_mon = false;
        applySidebar(w);
        rebuildRows(w);
        tabstrip.reveal(w);
        titlerow.redraw(w);
        statusbar.redraw(w);
        panel.layoutColumn(w);
        layout(w);
        sidebar.reload(w);
        var fi = w.files.valueIterator();
        while (fi.next()) |fv| fileview.restyle(fv.*);
    }
}

/// Another look of the sidebar rows was chosen: every window shows that look, and keeps its width.
pub fn rowsChosen() void {
    for (wins.items) |w| {
        w.collapsed = false;
        applySidebar(w);
    }
    save();
}

/// The settings window changed `sidebar-visible` or `sidebar-width`: every window follows.
pub fn applySettings() void {
    for (wins.items) |w| {
        w.sidebar_visible = runtime.settings.sidebar_visible;
        w.sidebar_width = std.math.clamp(runtime.settings.sidebar_width, min_sidebar, max_sidebar);
        applySidebar(w);
        titlerow.redraw(w);
        tabstrip.reveal(w);
    }
    save();
}

fn updateTitle(w: *Win) void {
    // A folder window is named after its folder (R1).
    const folder_name: []const u8 = if (w.model.folder) |f| std.fs.path.basename(f) else "";
    const t = if (folder_name.len > 0) folder_name else w.model.displayTitle(w.model.active);
    w.ns.msgSend(void, "setTitle:", .{u.strn(t).value});
}

pub fn focusActive(w: *Win) void {
    // A tab that changes behind an open popup must not take the keyboard from it.
    if (overlay.isOpen(w.ns)) return;
    if (w.side_state.editing != null or w.side_state.kbd or w.title_state.kbd != null or w.agent_kbd != null) return;
    if (w.panel_focus and w.model.panel.visible) {
        if (w.surfaces.get(w.model.panel.active)) |s| return focus.surface(s.view);
    }
    const pid = w.activePane() orelse return;
    if (w.files.get(pid)) |fv| return fileview.focus(fv);
    const s = w.surfaces.get(pid) orelse return;
    focus.surface(s.view);
}

/// A click in a file pane makes it the active pane of its tab.
pub fn fileFocused(w: *Win, pane: ws.Id) void {
    w.panel_focus = false;
    const tid = w.model.tabOfPane(pane) orelse return;
    const t = w.model.tab(tid) orelse return;
    if (t.active_pane == pane) return;
    w.model.setActivePane(tid, pane);
    chrome(w);
    boardui.redraw(w);
}

/// Redraws what the model shows without touching surfaces or focus.
pub fn chrome(w: *Win) void {
    applog.bump(&applog.counters.chromes);
    updateTitle(w);
    sidebar.redraw(w);
    titlerow.redraw(w);
    boardui.redraw(w);
    panel.redraw(w);
    bridge.track(w);
    refreshCaptions(w);
}

/// Keyboard focus to the active terminal (`focus_pane`).
pub fn focusPane(w: *Win) void {
    w.side_state.kbd = false;
    w.title_state.kbd = null;
    w.agent_kbd = null;
    sidebar.redraw(w);
    focusActive(w);
}

pub fn rebuildRows(w: *Win) void {
    w.rows.clearRetainingCapacity();
    // While a type-to-find query is typed the sidebar lists only the matching tabs.
    w.model.rowsMatching(&w.rows, w.side_state.findText()) catch {};
    sidebar.arrange(w);
    sidebar.reload(w);
    // The renamed tab may have moved, or it may be gone.
    if (w.side_state.editing) |e| if (if (e.is_group) w.model.group(e.id) == null else w.model.tab(e.id) == null) return rename.finish(w, false);
    rename.relayout(w);
}

/// Call after every model change.
pub fn changed(w: *Win) void {
    if (w.dead) return;
    sync(w);
    panel.layoutColumn(w);
    rebuildRows(w);
    updateTitle(w);
    tabstrip.reveal(w);
    titlerow.redraw(w);
    focusActive(w);
    bridge.track(w);
    ports.maybeRefresh(w);
    keymode.follow(w);
    @import("notifications.zig").pruneMuted(w);
    toast.prune(w);
    save();
}

fn metaOf(w: *Win) persist.Meta {
    const f = w.ns.getProperty(u.Rect, "frame");
    return .{
        .x = f.x,
        .y = f.y,
        .w = f.w,
        .h = f.h,
        .sidebar_visible = w.sidebar_visible,
        .sidebar_width = w.sidebar_width,
        .collapsed = w.rail(), // what is shown, so the choice in Settings can change while the app is closed
    };
}

var save_pending = false;

fn saveCb(_: ?*anyopaque) callconv(.c) void {
    if (save_pending) saveNow();
}

/// Asks for the session file to be written: one write (with its fsync) a second at most, however many model changes
/// came in between. `beginQuit` writes a pending one before the windows go.
/// shortcut: a crash or force quit inside that second loses the change, and a script reading the file right after an
/// action sees the old content for up to 1 s; upgrade to an immediate write if either matters.
pub fn save() void {
    if (save_pending) return;
    save_pending = true;
    u.onMainAfter(1000, null, saveCb);
}

fn saveNow() void {
    save_pending = false;
    applog.bump(&applog.counters.session_saves);
    var entries: std.ArrayList(persist.Entry) = .empty;
    defer entries.deinit(gpa);
    for (wins.items) |w| entries.append(gpa, .{ .win = &w.model, .meta = metaOf(w) }) catch return;
    session.write(entries.items);
}

pub fn setPaneTitle(s: *Surface, title: []const u8) void {
    const w = winOf(s) orelse return;
    // The terminal repeats its title; an unchanged one redraws nothing.
    if (w.model.paneRef(s.pane)) |p| if (p.title) |old| if (std.mem.eql(u8, old, title)) return;
    w.model.setPaneTitle(s.pane, title) catch return;
    chrome(w);
}

pub fn setPaneCwd(s: *Surface, cwd: []const u8) void {
    const w = winOf(s) orelse return;
    w.model.setPaneCwd(s.pane, cwd) catch return;
    // One-line rows stand under the name of their project, which may be another one now.
    if (runtime.settings.sidebar_rows == .one_line and !w.side_state.dragging) rebuildRows(w);
    chrome(w);
    save();
}

/// A surface became first responder (click on a split pane, or focus restore).
pub fn paneFocused(s: *Surface) void {
    const w = winOf(s) orelse return;
    if (w.model.panelShell(s.pane) != null) {
        w.panel_focus = true;
        if (w.model.panel.active != s.pane) {
            w.model.panel.active = s.pane;
            panel.layoutColumn(w);
        }
        return;
    }
    w.panel_focus = false;
    const t = w.model.tab(s.tab) orelse return;
    if (t.active_pane != s.pane) {
        w.model.setActivePane(s.tab, s.pane);
        boardui.redraw(w);
        refreshCaptions(w);
        panefocus.focusMoved(w);
    }
}

pub fn applySidebar(w: *Win) void {
    w.adjusting = true;
    defer w.adjusting = false;
    const side = sideShown(w);
    layoutRoot(w);
    w.side.msgSend(void, "setHidden:", .{!side});
    if (side) w.split.msgSend(void, "setPosition:ofDividerAtIndex:", .{ w.currentWidth(), @as(i64, 0) });
    w.split.msgSend(void, "adjustSubviews", .{});
    panel.layoutColumn(w);
    sidebar.redraw(w);
    downloads_ui.place(w);
}

// Delegates (one class serves the window, the split view and the container)

fn winFrom(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    return if (w.dead) null else w;
}

fn shouldAdjust(self: u.Id, _: u.Sel, split: u.Id, view: u.Id) callconv(.c) bool {
    _ = self;
    const first = u.obj(split).getProperty(objc.Object, "subviews").msgSend(u.Id, "objectAtIndex:", .{@as(u64, 0)});
    return view != first;
}

fn constrainMin(self: u.Id, _: u.Sel, _: u.Id, proposed: f64, _: i64) callconv(.c) f64 {
    const w = winFrom(self) orelse return proposed;
    return if (w.rail()) look.z(collapsed_width) else @max(proposed, min_sidebar);
}

fn constrainMax(self: u.Id, _: u.Sel, _: u.Id, proposed: f64, _: i64) callconv(.c) f64 {
    const w = winFrom(self) orelse return proposed;
    return if (w.rail()) look.z(collapsed_width) else @min(proposed, max_sidebar);
}

fn didResizeSubviews(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winFrom(self) orelse return;
    placeShadows(w);
    if (w.adjusting or w.rail() or !w.sidebar_visible or !runtime.settings.vertical_tabs) return;
    const width = w.side.getProperty(u.Rect, "frame").w;
    if (width >= min_sidebar and width != w.sidebar_width) {
        w.sidebar_width = width;
        sidebar.redraw(w);
        titlerow.redraw(w);
    }
}

fn containerResize(self: u.Id, _: u.Sel, _: u.Size) callconv(.c) void {
    if (winFrom(self)) |w| panel.layoutColumn(w);
}

/// The gap between the sidebar and the terminal card, in the ground's colour; none while there is no sidebar.
fn splitThickness(self: u.Id, _: u.Sel) callconv(.c) f64 {
    const subs = u.obj(self).getProperty(objc.Object, "subviews");
    if (subs.msgSend(u64, "count", .{}) > 0 and subs.msgSend(objc.Object, "objectAtIndex:", .{@as(u64, 0)}).getProperty(bool, "isHidden")) return 0;
    return look.z(look.space.panel_inset);
}

/// "quiet-divider": no bar and no grip dot between the sidebar and the terminal, only the sidebar's own ground. The divider
/// keeps its thickness and stays draggable, with the system resize cursor over it, so resizing works as before.
fn splitDrawDivider(self: u.Id, _: u.Sel, r: u.Rect) callconv(.c) void {
    if (runtime.settings.quiet_divider and runtime.settings.vertical_tabs) // With "calm-card" off the sidebar is a card on the backdrop, so the gap keeps the backdrop colour.
        return draw.fillRect(r, if (runtime.settings.calm_card) palette.sidebar else palette.backdrop, 1);
    u.obj(self).msgSendSuper(u.cls("NSSplitView"), void, "drawDividerInRect:", .{r});
}

fn splitDividerColor(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return draw.col(palette.backdrop, 1).value;
}

fn windowDidBecomeKey(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winFrom(self)) |w| {
        zoom.follow(w);
        if (keymode.active() and !keymode.ownedBy(w)) keymode.leave();
        files_ui.checkDisks(w);
        focusActive(w);
    }
}

fn windowDidChangeScreen(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winFrom(self)) |w| zoom.follow(w);
}

fn windowMoved(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winFrom(self) != null) save();
}

fn windowShouldClose(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    const w = winFrom(self) orelse return true;
    if (quitting) return true;
    // Files with edits not saved: the question comes first, and the close goes on after the answer.
    if (!w.files_guarded) {
        var dirty: std.ArrayList(ws.Id) = .empty;
        defer dirty.deinit(gpa);
        files_ui.dirtyAll(w, &dirty);
        if (dirty.items.len > 0 and files_ui.guard(w, dirty.items, @ptrFromInt(w.uid), closeAfterGuard, null)) return false;
    }
    var busy = agents.windowWorking(w);
    var it = w.surfaces.valueIterator();
    while (it.next()) |s| if (s.*.needsConfirm()) {
        busy = true;
    };
    if (!busy) return true;
    // The question is drawn inside the window; the close itself follows the answer.
    var bb: [900]u8 = undefined;
    const body = @import("commands.zig").workBody(&bb, w, false);
    overlay.ask(w.ns, .{ .title = "Close this window?", .body = if (body.len > 0) body else "Work is still running. Closing stops it.", .buttons = &.{} }, "Keep open", "Close window", true, @ptrFromInt(w.uid), closeWindowConfirmed, null);
    return false;
}

fn closeAfterGuard(ctx: ?*anyopaque) void {
    const w = byUid(@intFromPtr(ctx.?)) orelse return;
    w.files_guarded = true;
    w.ns.msgSend(void, "performClose:", .{@as(?*anyopaque, null)});
}

fn closeWindowConfirmed(ctx: ?*anyopaque) void {
    const w = byUid(@intFromPtr(ctx.?)) orelse return;
    w.ns.msgSend(void, "close", .{});
}

/// Keyboard focus goes back to the terminal after an overlay closes (any window; settings has none).
pub fn focusFor(ns: u.Id) void {
    if (fromNs(ns)) |w| focusActive(w);
}

// Full screen (M3, after the reference design's `TitleBar` hook, WorkspaceView.swift:1995-2085).

extern fn NSIntersectionRect(a: u.Rect, b: u.Rect) u.Rect;

/// How far the title bar reaches down over the full-screen window, as AppKit has placed it.
fn measureReach(w: *Win) f64 {
    const btn = w.ns.msgSend(u.Id, "standardWindowButton:", .{@as(i64, 0)});
    if (btn == null) return 0;
    const sv = u.obj(btn).getProperty(u.Id, "superview");
    if (sv == null) return 0;
    const cont = u.obj(sv).getProperty(u.Id, "superview");
    if (cont == null) return 0;
    const host = u.obj(cont).getProperty(u.Id, "window");
    if (host == null or host == w.ns.value) return 0;
    const bounds = u.obj(cont).getProperty(u.Rect, "bounds");
    const in_win = u.obj(cont).msgSend(u.Rect, "convertRect:toView:", .{ bounds, @as(?*anyopaque, null) });
    const on_screen = u.obj(host).msgSend(u.Rect, "convertRectToScreen:", .{in_win});
    const shown = NSIntersectionRect(NSIntersectionRect(on_screen, u.obj(host).getProperty(u.Rect, "frame")), w.ns.getProperty(u.Rect, "frame"));
    const wf = w.ns.getProperty(u.Rect, "frame");
    return geometry.titleReach(wf.y + wf.h, shown.y, shown.h);
}

fn watchReveal(delegate: u.Id, w: *Win, on: bool) void {
    const nc = u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{});
    nc.msgSend(void, "removeObserver:", .{delegate});
    if (!on) return;
    const btn = w.ns.msgSend(u.Id, "standardWindowButton:", .{@as(i64, 0)});
    if (btn == null) return;
    const sv = u.obj(btn).getProperty(u.Id, "superview");
    if (sv == null) return;
    const cont = u.obj(sv).getProperty(u.Id, "superview");
    if (cont == null) return;
    const host = u.obj(cont).getProperty(u.Id, "window");
    if (host == null or host == w.ns.value) return;
    u.obj(cont).msgSend(void, "setPostsFrameChangedNotifications:", .{true});
    const sel = objc.sel("mtReveal:").value;
    nc.msgSend(void, "addObserver:selector:name:object:", .{ delegate, sel, u.str("NSViewFrameDidChangeNotification").value, cont });
    nc.msgSend(void, "addObserver:selector:name:object:", .{ delegate, sel, u.str("NSWindowDidMoveNotification").value, host });
    nc.msgSend(void, "addObserver:selector:name:object:", .{ delegate, sel, u.str("NSWindowDidResizeNotification").value, host });
}

fn setReveal(w: *Win, r: f64) void {
    if (r == w.reveal) return;
    w.reveal = r;
    layoutRoot(w);
    titlerow.redraw(w);
}

fn fullScreenChanged(self: u.Id, enter: bool) void {
    const w = winFrom(self) orelse return;
    w.fullscreen = enter;
    watchReveal(self, w, enter);
    setReveal(w, if (enter) measureReach(w) else 0);
    // The row starts at the window's edge while the traffic lights are away.
    tabstrip.reveal(w);
    titlerow.redraw(w);
}

fn windowWillEnterFullScreen(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    fullScreenChanged(self, true);
}

fn windowDidEnterFullScreen(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    fullScreenChanged(self, true);
}

fn windowDidExitFullScreen(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    fullScreenChanged(self, false);
}

fn revealMoved(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winFrom(self) orelse return;
    if (w.fullscreen) setReveal(w, measureReach(w));
}

/// A covered window draws nothing, so the animation timers stop (`u.windowShown`); redraw when it is exposed again,
/// which starts them, instead of waiting for the next agent poll.
fn windowOcclusionChanged(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winFrom(self) orelse return;
    if (w.dead or !u.windowShown(w.ns)) return;
    sidebar.redraw(w);
    titlerow.redraw(w);
}

fn windowWillClose(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winFrom(self) orelse return;
    // A change made less than a second ago is written while this window is still in `wins`.
    if (save_pending and !quitting) saveNow();
    watchReveal(self, w, false);
    u.log("window closing, empty={}", .{w.empty_close});
    rename.finish(w, true);
    w.dead = true;
    overlay.forget(w.ns);
    agents.windowClosed(w);
    update_ui.windowClosed(w);
    panefocus.destroy(w);
    toast.windowClosed(w);
    @import("notifications.zig").windowClosed(w);
    // The per-window views end their tooltips while they are still on the window (`unregisterTooltip` looks the host up by it).
    for ([_]objc.Object{ w.side, w.title_view, w.panel_view, w.agent_view }) |v| overlay.unregisterTooltip(v);
    if (!quitting) rememberClosed(w);
    bridge.windowClosed(w);
    w.ns.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    if (std.mem.indexOfScalar(*Win, wins.items, w)) |i| _ = wins.orderedRemove(i);
    var it = w.surfaces.valueIterator();
    while (it.next()) |s| s.*.destroy();
    w.surfaces.deinit(gpa);
    var fi = w.files.valueIterator();
    while (fi.next()) |fv| fileview.destroy(fv.*);
    w.files.deinit(gpa);
    for (w.recent_files.items) |p| gpa.free(p);
    w.recent_files.deinit(gpa);
    boardui.destroy(w);
    w.rows.deinit(gpa);
    var pend = w.pending.valueIterator();
    while (pend.next()) |v| gpa.free(v.*);
    w.pending.deinit(gpa);
    for (w.dividers.items) |d| {
        d.view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, null)));
        gpa.destroy(d);
    }
    w.dividers.deinit(gpa);
    for (w.captions.items) |cp| {
        cp.view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, null)));
        gpa.destroy(cp);
    }
    w.captions.deinit(gpa);
    // Closing the last window by hand keeps its tabs in the session, like a quit does. A window
    // closed because its last shell exited, or one of several windows, leaves the session.
    if (w.empty_close or (!quitting and wins.items.len > 0)) save();
    w.model.deinit();
}

/// Close a window whose last tab has gone.
pub fn closeEmpty(w: *Win) void {
    w.empty_close = true;
    w.ns.msgSend(void, "close", .{});
}

/// Two things every view would have to do by itself: a press outside a rename field saves the name, and Escape puts back a tab that
/// is being dragged, while the terminal still has the keyboard.
fn sendEvent(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (fromNs(self)) |w| switch (u.obj(ev).getProperty(u64, "type")) {
        1, 3, 25 => if (w.side_state.editing != null and !rename.holds(w, u.obj(ev).getProperty(u.Point, "locationInWindow"))) rename.finish(w, true),
        10 => if (u.obj(ev).getProperty(u16, "keyCode") == 53 and (sidebar.cancelDrag(w) or tabstrip.cancelDrag(w))) return,
        else => {},
    };
    u.obj(self).msgSendSuper(u.cls("NSWindow"), void, "sendEvent:", .{ev});
}

fn defineClasses() void {
    if (delegate_class != null) return;
    delegate_class = u.defineClass("NSObject", "MTWinDelegate", "mt_win", .{
        .{ "windowShouldClose:", windowShouldClose },
        .{ "windowWillClose:", windowWillClose },
        .{ "windowDidBecomeKey:", windowDidBecomeKey },
        .{ "windowDidChangeScreen:", windowDidChangeScreen },
        .{ "windowDidChangeOcclusionState:", windowOcclusionChanged },
        .{ "windowWillEnterFullScreen:", windowWillEnterFullScreen },
        .{ "windowDidEnterFullScreen:", windowDidEnterFullScreen },
        .{ "windowDidExitFullScreen:", windowDidExitFullScreen },
        .{ "mtReveal:", revealMoved },
        .{ "windowDidMove:", windowMoved },
        .{ "windowDidResize:", windowMoved },
        .{ "splitView:shouldAdjustSizeOfSubview:", shouldAdjust },
        .{ "splitView:constrainMinCoordinate:ofSubviewAt:", constrainMin },
        .{ "splitView:constrainMaxCoordinate:ofSubviewAt:", constrainMax },
        .{ "splitViewDidResizeSubviews:", didResizeSubviews },
    }, null);
    window_class = u.defineClass("NSWindow", "MTWindow", null, .{.{ "sendEvent:", sendEvent }}, null);
    a11y.registerPress("caption:", capAxPress);
    // The line between the sidebar and the content is the foreground colour at 9 percent (3.4 row 30).
    split_class = u.defineClass("NSSplitView", "MTSplit", null, .{
        .{ "dividerColor", splitDividerColor },
        .{ "dividerThickness", splitThickness },
        .{ "drawDividerInRect:", splitDrawDivider },
    }, null);
    container_class = u.defineClass("NSView", "MTContainer", "mt_win", .{
        .{ "resizeSubviewsWithOldSize:", containerResize },
    }, null);
    caption_class = u.defineClass("NSView", "MTPaneCaption", "mt_win", .{
        .{ "isFlipped", capFlipped },
        .{ "drawRect:", capDraw },
        .{ "mouseDown:", capMouseDown },
        .{ "mouseEntered:", capEntered },
        .{ "mouseMoved:", capEntered },
        .{ "mouseExited:", capExited },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", capAxLabel },
        .{ "accessibilityChildren", capAxChildren },
        .{ "acceptsFirstMouse:", divAcceptsFirstMouse },
    }, null);
    divider_class = u.defineClass("NSView", "MTDivider", "mt_win", .{
        .{ "drawRect:", divDraw },
        .{ "mouseDown:", divMouseDown },
        .{ "mouseDragged:", divMouseDragged },
        .{ "mouseUp:", divMouseUp },
        .{ "mouseMoved:", divMoved },
        .{ "mouseExited:", divExited },
        .{ "resetCursorRects", divCursorRects },
        .{ "acceptsFirstMouse:", divAcceptsFirstMouse },
    }, null);
}

fn onScreen(f: u.Rect) bool {
    const screens = u.cls("NSScreen").msgSend(objc.Object, "screens", .{});
    const n = screens.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const vf = screens.msgSend(objc.Object, "objectAtIndex:", .{i}).getProperty(u.Rect, "visibleFrame");
        const cx = f.x + f.w / 2;
        const cy = f.y + f.h / 2;
        if (cx >= vf.x and cx <= vf.x + vf.w and cy >= vf.y and cy <= vf.y + vf.h) return true;
    }
    return false;
}

pub fn openFresh() !void {
    const w = try open(null);
    _ = w;
}

pub fn open(restored: ?persist.Restored) !*Win {
    return openIn(restored, null);
}

/// A window from a saved session, or a fresh one with a single tab. A fresh window with a
/// `folder` belongs to that folder: its first tab starts there (R1).
pub fn openIn(restored: ?persist.Restored, folder: ?[]const u8) !*Win {
    defineClasses();
    var meta: persist.Meta = if (restored) |r| r.meta else .{};
    if (restored == null) {
        // Config defaults apply to a window that has no saved state of its own.
        meta.sidebar_visible = runtime.settings.sidebar_visible;
        meta.collapsed = runtime.settings.sidebar_rows == .icons;
        meta.sidebar_width = runtime.settings.sidebar_width;
        const off: f64 = 28 * @as(f64, @floatFromInt(wins.items.len));
        meta.x += off;
        meta.y -= off;
    }
    if (meta.w < 360 or meta.h < 300) meta = .{ .collapsed = meta.collapsed };
    var frame = u.Rect{ .x = meta.x, .y = meta.y, .w = meta.w, .h = meta.h };
    if (!onScreen(frame)) frame = .{ .x = 200, .y = 200, .w = look.window.default_w, .h = look.window.default_h };

    // titled | closable | miniaturizable | resizable | full size content view: the title bar is
    // hidden and the 40 point title row (ui/titlerow.zig) takes its place (M2).
    const ns = window_class.?.msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 15 | (1 << 15)), @as(u64, 2), false });
    ns.msgSend(void, "setTitle:", .{u.str("MeowTerm").value});
    ns.msgSend(void, "setTitlebarAppearsTransparent:", .{true});
    ns.msgSend(void, "setTitleVisibility:", .{@as(i64, 1)}); // hidden
    ns.msgSend(void, "setBackgroundColor:", .{draw.col(palette.sidebar, 1).value});
    ns.msgSend(void, "setReleasedWhenClosed:", .{false});
    ns.msgSend(void, "setMinSize:", .{u.Size{ .w = look.window.min_w, .h = look.window.min_h }});

    const root = u.cls("NSView").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = frame.w, .h = frame.h }});
    const split = split_class.?.msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = frame.w, .h = frame.h - geometry.titleRowH() }});
    split.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    split.msgSend(void, "setVertical:", .{true});
    split.msgSend(void, "setDividerStyle:", .{@as(i64, 3)}); // thin

    const column = container_class.?.msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = frame.w - 220, .h = frame.h }});
    const container = u.cls("NSView").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = frame.w - 220, .h = frame.h }});

    const w = try gpa.create(Win);
    w.* = .{
        .uid = next_uid,
        .column = column,
        .ns = ns,
        .root = root,
        .split = split,
        .side = undefined,
        .container = container,
        .model = if (restored) |r| r.win else ws.Window.init(gpa),
        .sidebar_visible = meta.sidebar_visible,
        .sidebar_width = std.math.clamp(meta.sidebar_width, min_sidebar, max_sidebar),
        .collapsed = meta.collapsed != (runtime.settings.sidebar_rows == .icons),
    };
    next_uid += 1;
    if (restored == null) {
        if (folder) |f| try w.model.setFolder(f);
        // A window with no folder of its own starts in the default folder, when one is set.
        const start = folder orelse runtime.defaultFolder();
        _ = try w.model.newTab(.{ .cwd = start });
        if (runtime.settings.panel_visible) _ = try w.model.newShell(start);
    }

    const delegate = delegate_class.?.msgSend(objc.Object, "new", .{});
    delegate.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    column.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    ns.msgSend(void, "setDelegate:", .{delegate.value});
    split.msgSend(void, "setDelegate:", .{delegate.value});

    w.side = sidebar.create(w, w.currentWidth(), frame.h);
    split.msgSend(void, "addSubview:", .{w.side.value});
    column.msgSend(void, "addSubview:", .{container.value});
    w.panel_view = panel.create(w);
    column.msgSend(void, "addSubview:", .{w.panel_view.value});
    w.agent_view = agentbar.create(w);
    column.msgSend(void, "addSubview:", .{w.agent_view.value});
    split.msgSend(void, "addSubview:", .{column.value});
    w.title_view = titlerow.create(w, frame.w);
    w.status_view = statusbar.create(w);
    root.msgSend(void, "addSubview:", .{split.value});
    root.msgSend(void, "addSubview:", .{w.status_view.value});
    w.status_view.msgSend(void, "release", .{}); // the root keeps its own reference
    root.msgSend(void, "addSubview:", .{w.title_view.value});
    ns.msgSend(void, "setContentView:", .{root.value});
    downloads_ui.attach(w);
    layoutRoot(w);
    try wins.append(gpa, w);

    applySidebar(w);
    ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    w.panel_focus = w.model.panel.visible and runtime.settings.panel_visible and restored == null;
    zoom.follow(w);
    changed(w);
    selftest.windowOpened(w);
    return w;
}

// Folder windows (R1) and reopening a closed window (W6)

pub fn byUid(uid: u64) ?*Win {
    for (wins.items) |w| if (w.uid == uid) return w;
    return null;
}

fn findFolder(path: []const u8) ?*Win {
    for (wins.items) |w| if (w.model.folder) |f| if (std.mem.eql(u8, f, path)) return w;
    return null;
}

pub fn bringFront(w: *Win) void {
    w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    u.activate();
}

pub const Opened = struct { win: *Win, tab: u64 = 0, created: bool = false };

fn readState(name: []const u8) ?[]u8 {
    var db: [600]u8 = undefined;
    var pb: [700]u8 = undefined;
    const d = paths.supportDir(&db) orelse return null;
    const p = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ d, name }, 0) catch return null;
    return paths.readAll(gpa, p);
}

fn writeState(name: []const u8, bytes: []const u8) void {
    var db: [600]u8 = undefined;
    var pb: [700]u8 = undefined;
    const d = paths.supportDir(&db) orelse return;
    const p = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ d, name }, 0) catch return;
    _ = paths.writeAll(p, bytes);
}

pub fn recordRecent(path: []const u8) void {
    const old = readState("state.json");
    defer if (old) |o| gpa.free(o);
    const fresh = recents.add(gpa, old orelse "", path) catch return;
    defer gpa.free(fresh);
    writeState("state.json", fresh);
}

/// File > Open Recent > Clear Menu.
pub fn clearRecents() void {
    const empty = recents.clear(gpa) catch return;
    defer gpa.free(empty);
    writeState("state.json", empty);
}

/// Opens a folder: its window comes to the front, or is made, with the tabs it had when it was
/// last closed. With `window-binding = plain` the folder is a new tab of the current window.
pub fn openFolder(path: []const u8) !Opened {
    recordRecent(path);
    @import("welcome.zig").mark(.folder);
    if (runtime.settings.window_binding == .plain) {
        const w = current() orelse try open(null);
        const made = try w.model.newTab(.{ .cwd = path });
        changed(w);
        bringFront(w);
        return .{ .win = w, .tab = made.tab };
    }
    if (findFolder(path)) |w| {
        bringFront(w);
        return .{ .win = w };
    }
    const stored = readState("folders.json");
    defer if (stored) |t| gpa.free(t);
    if (stored) |text| {
        if (persist.takeFolder(gpa, text, path) catch null) |taken| {
            defer gpa.free(taken.rest);
            writeState("folders.json", taken.rest);
            const w = try openIn(taken.restored, null);
            bringFront(w);
            return .{ .win = w, .created = true };
        }
    }
    const w = try openIn(null, path);
    bringFront(w);
    return .{ .win = w, .created = true };
}

var last_closed: ?[]u8 = null;

/// A window that closes is kept: the last one for Reopen, and a folder window under its folder.
fn rememberClosed(w: *Win) void {
    if (w.model.tabCount() == 0) return;
    const entry = persist.Entry{ .win = &w.model, .meta = metaOf(w) };
    if (persist.serialize(gpa, &.{entry})) |bytes| {
        if (last_closed) |old| gpa.free(old);
        last_closed = bytes;
    } else |_| {}
    if (w.model.folder == null) return;
    const old = readState("folders.json");
    defer if (old) |o| gpa.free(o);
    const fresh = persist.storeFolder(gpa, old orelse "", entry) catch return;
    defer gpa.free(fresh);
    writeState("folders.json", fresh);
}

/// File > Reopen Closed Tab with no closed tab left: the last closed window comes back.
pub fn reopenWindow() void {
    const bytes = last_closed orelse return;
    last_closed = null;
    defer gpa.free(bytes);
    const list = persist.parse(gpa, bytes) catch return;
    defer gpa.free(list);
    for (list, 0..) |r, i| {
        if (i > 0) {
            var dead = r;
            dead.win.deinit();
            continue;
        }
        _ = open(r) catch |e| u.log("reopen window failed: {s}", .{@errorName(e)});
    }
}
