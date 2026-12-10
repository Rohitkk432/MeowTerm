//! The history panel and the larger modal, built on the overlay kit. The panel hangs under
//! the title row's clock button; the modal fills the window less 12 points. Both show one list: search,
//! agent, starred, archived (and in the modal date, sort and folder), rename in place, star, archive, open,
//! keyboard. The modal adds checkboxes, bulk star, rename, archive and delete (two confirmations, files go to
//! the Trash) and a detail strip. Stars, names and flags live in MeowTerm's own store (model/history.zig);
//! the CLIs' session files are only read.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const rowanim = @import("rowanim.zig");
const ov = @import("overlay_layout.zig");
const hl = @import("history_layout.zig");
const history = @import("../model/history.zig");
const chipset = @import("../model/historychips.zig");
const hv = @import("../model/historyview.zig");
const manager = @import("../agent/manager.zig");
const control = @import("../agent/control.zig");
const chatsearch = @import("../agent/chatsearch.zig");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");
const geometry = @import("geometry.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const a11y = @import("a11y.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

fn z(v: f64) f64 {
    return look.z(v);
}

var view_class: ?objc.Class = null;
var delegate: ?objc.Object = null;

const Ui = struct {
    uid: u64,
    modal: bool,
    content: objc.Object,
    search: objc.Object,
    rename: ?objc.Object = null,
    rename_row: ?usize = null,
    rename_cancel: bool = false,
    query: [200]u8 = undefined,
    qlen: usize = 0,
    provider: ?history.Provider = null,
    starred_only: bool = false,
    view: history.View = .live,
    date: history.DateRange = .any,
    sort: history.Sort = .updated,
    scope_all: bool = false,
    /// Set once the panel has switched itself to all folders because this folder had no chats.
    widened: bool = false,
    /// The sessions of the open sections, section by section (a slice of `grouped.order`).
    visible: []usize = &.{},
    grouped: history.Grouped = .{ .order = &.{}, .groups = &.{}, .lines = &.{} },
    /// How many sessions the filters let through, folded sections included.
    total: usize = 0,
    searching: bool = false,
    /// The section header under the pointer.
    hover_group: ?usize = null,
    sel: history.Selection,
    lit: ?usize = null,
    hover: ?usize = null,
    scroll: f64 = 0,
    anchor: ?usize = null,
    size: u.Size = .{ .w = 0, .h = 0 },
    note: [160]u8 = undefined,
    note_len: usize = 0,
    /// What the running search inside chats was started for (query, filters and the chats it reads).
    search_sig: u64 = 0,
    /// The redesign picks (H1 to H7) that were on when the panel opened. A switch flipped while it is open applies at the next open.
    v: Flags = .{},
    /// H4: the Claude login the list is narrowed to (0 the main one), or null for every login.
    account: ?u8 = null,
    /// H4: chip counts over all folders, and the count of this window's folder.
    counts: history.Counts = .{},
    folder_n: usize = 0,
    /// H2: the row the detail pane shows while the pointer is in the pane (the last row the pointer was over).
    pin: ?usize = null,
    /// H7: the row whose id was just copied; its button shows a check until the pointer leaves the row.
    copied: ?usize = null,
};

const Flags = struct {
    two_line: bool = false,
    wide: bool = false,
    group_sort: bool = false,
    counts: bool = false,
    time_tip: bool = false,
    state_detail: bool = false,
    hover_actions: bool = false,
};

var ui: ?*Ui = null;

fn pal() theme.Palette {
    return window.palette;
}

fn curWin() ?*Win {
    const s = ui orelse return null;
    return window.byUid(s.uid);
}

// Opening and closing

/// The history panel is open in `w` (the title-row clock keeps its hover look then).
pub fn isOpen(w: *Win) bool {
    const s = ui orelse return false;
    return s.uid == w.uid and overlay.popoverOpen(w.ns);
}

pub fn toggle(w: *Win) void {
    if (overlay.popoverOpen(w.ns)) {
        overlay.closePopover(w.ns);
        return;
    }
    open(w, false);
}

/// Opens the panel on one agent's chats (the launch strip's "Pick from History"), for this folder.
pub fn openFor(w: *Win, p: history.Provider) void {
    if (!overlay.popoverOpen(w.ns)) open(w, false);
    const s = ui orelse return;
    s.provider = p;
    s.scope_all = w.model.folder == null;
    refresh(s);
}

pub fn openModal(w: *Win) void {
    open(w, true);
}

fn ensureClasses() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTHistoryView", "mt_ptr", .{
        .{ "isFlipped", flipped },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "rightMouseDown:", rightMouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("hist:", axPress);
    delegate = u.defineClass("NSObject", "MTHistoryDelegate", null, .{
        .{ "controlTextDidChange:", textChanged },
        .{ "controlTextDidEndEditing:", textEnded },
        .{ "control:textView:doCommandBySelector:", doCommand },
    }, null).msgSend(objc.Object, "new", .{});
}

fn flipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn makeField(frame: u.Rect, placeholder: []const u8, text: []const u8) objc.Object {
    const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    f.msgSend(void, "setStringValue:", .{u.strn(text).value});
    f.msgSend(void, "setPlaceholderString:", .{u.strn(placeholder).value});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.body)}).value});
    f.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setDelegate:", .{delegate.?.value});
    return f;
}

/// A click on the history button while the panel is open closes it; it must not reach the button.
fn keepClosed(win: u.Id, loc: u.Point) bool {
    const b = u.obj(win).getProperty(objc.Object, "contentView").getProperty(u.Rect, "bounds");
    return geometry.titleButtonAt(b.w, loc.x, b.h - loc.y) == .history;
}

fn open(w: *Win, modal: bool) void {
    ensureClasses();
    overlay.keep_closed = keepClosed;
    const h = overlay.hostFor(w.ns) orelse return;
    // An open panel closes first: its close callback frees the state it owned.
    // The state is one static: a panel still open in another window closes through its own host, or its close callback
    // would later free the new state.
    if (ui) |old| if (window.byUid(old.uid)) |ow| overlay.closePopover(ow.ns);
    overlay.closePopover(w.ns);
    if (ui) |old| freeUi(old);
    const s = gpa.create(Ui) catch return;
    s.* = .{ .uid = w.uid, .modal = modal, .content = undefined, .search = undefined, .sel = history.Selection.init(gpa) };
    const c = &runtime.settings;
    s.v = .{
        .two_line = c.history_two_line,
        .wide = c.history_wide,
        .group_sort = c.history_group_sort,
        .counts = c.history_chip_counts,
        .time_tip = c.history_time_tip,
        .state_detail = c.history_state_detail,
        .hover_actions = c.history_hover_actions,
    };
    // P2B: the fifth hover button, "Open this chat with another account".
    hl.acct_slot = c.history_hover_actions and c.agent_enabled_claude and c.account_move and c.acct_entry_history and manager.accountTargets().len >= 2;
    s.sort = switch (c.history_sort) {
        .updated => .updated,
        .created => .created,
        .title => .title,
        .starred => .starred,
    };
    s.scope_all = c.history_scope == .all or w.model.folder == null;
    const hb = overlay.hostBounds(h);
    var r: ov.Rect = undefined;
    if (modal) {
        r = ov.modalRect(hb);
    } else {
        const pw = ov.historyPanelWidth(hb.w);
        const top = geometry.titleRowH() + 4;
        r = .{ .x = hb.w - pw - 10, .y = top, .w = pw, .h = 200 };
    }
    s.content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = r.w, .h = r.h }});
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    overlay.registerUndoableTooltip(s.content, groupTip);
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), s.content.value, @as(?*anyopaque, null) });
    s.content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    s.search = makeField(.{ .x = 0, .y = 0, .w = 100, .h = 20 }, "Search chats…", "");
    s.content.msgSend(void, "addSubview:", .{s.search.value});
    s.size = .{ .w = r.w, .h = r.h };
    ui = s;
    manager.on_history = onHistory;
    chatsearch.on_done = onSearchDone;
    manager.refreshListing();
    recompute(s);
    widenIfEmpty(s);
    r = placeRect(w, s, hb);
    s.size = .{ .w = r.w, .h = r.h };
    placeSearch(s);
    if (!overlay.showPopover(w.ns, s.content, r, modal, s, closed)) return freeUi(s);
    if (!modal) _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.search.value});
}

fn placeRect(w: *Win, s: *Ui, hb: ov.Rect) ov.Rect {
    _ = w;
    if (s.modal) return ov.modalRect(hb);
    const top = geometry.titleRowH() + 4;
    const edge = geometry.titleButtonX(hb.w, .history) + geometry.titleButtonW(.history);
    // H2: 680 wide with a detail pane (the window's width less 16 at most; the pane only from 560).
    if (s.v.wide) return ov.wideHistoryRect(hb.w, hb.h, top, edge, s.grouped.lines.len, extraTop(s), extraEmpty(s));
    // P1: a 340 point card whose right edge is the History button's, at most 520 tall.
    var r: ov.Rect = undefined;
    var maxh = hb.h - top - hl.panel_bottom_margin;
    if (runtime.settings.calm_history) {
        r = ov.dropdownRect(hb.w, hb.h, top, edge, s.grouped.lines.len);
        maxh = @min(520, maxh);
    } else {
        const pw = ov.historyPanelWidth(hb.w);
        r = .{ .x = hb.w - pw - 10, .y = top, .w = pw, .h = 0 };
    }
    r.h = hl.panelHeightEx(s.grouped.lines.len, maxh, extraTop(s), extraEmpty(s));
    return r;
}

/// The context is the state this panel was opened with; `open` closes a panel of another window first, so it is `ui`.
fn closed(ctx: ?*anyopaque) void {
    const s: *Ui = @ptrCast(@alignCast(ctx orelse return));
    if (ui == s) freeUi(s);
}

fn freeUi(s: *Ui) void {
    if (ui == s) ui = null;
    chatsearch.on_done = null;
    chatsearch.clear();
    s.search.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    if (s.rename) |r| {
        r.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        releaseLater(r);
    }
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    overlay.unregisterTooltip(s.content);
    // Ours is the +1 from alloc in open(). Once the popover took the view its panel holds the view, so this only ends
    // our own reference (if the popover never opened, it frees the view here).
    s.search.msgSend(void, "release", .{});
    s.content.msgSend(void, "release", .{});
    s.grouped.deinit(gpa);
    s.sel.deinit();
    gpa.destroy(s);
}

fn uiOf(self: u.Id) ?*Ui {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

/// A folder with no chats of its own would look like lost history: show every folder once instead.
fn widenIfEmpty(s: *Ui) void {
    if (s.scope_all or s.widened or s.view != .live or s.qlen != 0) return;
    if (s.grouped.lines.len != 0 or manager.sessions().len == 0) return;
    s.widened = true;
    s.scope_all = true;
    recompute(s);
}

fn onHistory() void {
    const s = ui orelse return;
    recompute(s);
    widenIfEmpty(s);
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
    resizePanel(s);
    placeSearch(s);
}

fn onSearchDone() void {
    const s = ui orelse return;
    recompute(s);
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
    resizePanel(s);
    placeSearch(s);
}

// The list

/// Whether the text of chats is searched too: the setting, and a query long enough to mean something.
fn contentSearchOn(s: *const Ui) bool {
    return runtime.settings.history_search_content and std.mem.trim(u8, s.query[0..s.qlen], " \t").len >= chatsearch.min_needle;
}

fn query(s: *const Ui, w: *Win) history.Query {
    return .{
        .text = s.query[0..s.qlen],
        .provider = s.provider,
        .account = s.account,
        .starred_only = s.starred_only,
        .view = s.view,
        .scope_folder = if (s.scope_all) null else w.model.folder,
        .date = s.date,
        .sort = s.sort,
        .extra_search = runtime.settings.history_search_extra,
        .content_match = if (contentSearchOn(s)) chatsearch.matches else null,
        .now = fsutil.now(),
    };
}

/// Starts (or restarts) the search inside chats when the query or the set of chats it reads changed.
fn syncSearch(s: *Ui, w: *Win) void {
    var h = std.hash.Wyhash.init(0);
    const needle = std.mem.trim(u8, s.query[0..s.qlen], " \t");
    if (!contentSearchOn(s)) {
        if (s.search_sig == 0) return;
        s.search_sig = 0;
        return chatsearch.request("", &.{});
    }
    var q = query(s, w);
    q.text = "";
    q.content_match = null;
    q.sort = .updated;
    const sums = manager.sessions();
    const idx = history.filter(gpa, manager.storePtr(), sums, q) catch return;
    defer gpa.free(idx);
    var targets: [chatsearch.max_files]chatsearch.Target = undefined;
    var n: usize = 0;
    h.update(needle);
    for (idx) |i| {
        if (n >= targets.len) break;
        const sm = sums[i];
        if (sm.path.len == 0) continue;
        targets[n] = .{ .provider = sm.provider, .id = sm.id, .path = sm.path, .updated = sm.updated };
        h.update(sm.id);
        n += 1;
    }
    const sig = h.final() | 1;
    if (sig == s.search_sig) return;
    s.search_sig = sig;
    chatsearch.request(needle, targets[0..n]);
}

// Folded sections: one key per line in history-folded.txt, shared by the panel and the modal.

var folded: std.ArrayList([]u8) = .empty;
var folded_loaded = false;

fn foldedPath(buf: []u8) ?[:0]const u8 {
    var sb: [600]u8 = undefined;
    const d = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/history-folded.txt", .{d}, 0) catch null;
}

fn loadFolded() void {
    if (folded_loaded) return;
    folded_loaded = true;
    var pb: [700]u8 = undefined;
    const p = foldedPath(&pb) orelse return;
    const bytes = fsutil.readFile(gpa, p, 256 * 1024) orelse return;
    defer gpa.free(bytes);
    history.parseFolded(gpa, bytes, &folded);
}

fn saveFolded() void {
    var pb: [700]u8 = undefined;
    const p = foldedPath(&pb) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    for (folded.items) |k| {
        out.appendSlice(gpa, k) catch return;
        out.append(gpa, '\n') catch return;
    }
    paths.makeParents(p);
    if (!fsutil.writeAtomic(p, out.items)) u.log("history: could not save history-folded.txt", .{});
}

fn foldIndex(key: []const u8) ?usize {
    for (folded.items, 0..) |k, i| if (std.mem.eql(u8, k, key)) return i;
    return null;
}

fn isFolded(searching: bool, key: []const u8) bool {
    return !searching and foldIndex(key) != null;
}

fn folderExists(_: bool, folder: []const u8) bool {
    var b: [1024]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}", .{folder}, 0) catch return false;
    return fsutil.exists(p);
}

fn toggleGroup(s: *Ui, gi: usize) void {
    if (gi >= s.grouped.groups.len) return;
    const key = s.grouped.groups[gi].key();
    if (foldIndex(key)) |i| {
        gpa.free(folded.orderedRemove(i));
    } else {
        const d = gpa.dupe(u8, key) catch return;
        folded.append(gpa, d) catch return gpa.free(d);
    }
    saveFolded();
    s.lit = null;
    refresh(s);
}

fn recompute(s: *Ui) void {
    loadFolded();
    const w = window.byUid(s.uid) orelse return;
    const sums = manager.sessions();
    const next = history.filter(gpa, manager.storePtr(), sums, query(s, w)) catch return;
    defer gpa.free(next);
    // While a search runs every section is open, so a match is never hidden in a folded one.
    s.searching = std.mem.trim(u8, s.query[0..s.qlen], " \t").len > 0;
    const grouped = history.groupSessions(gpa, sums, next, s.searching, folderExists, isFolded) catch return;
    s.grouped.deinit(gpa);
    s.grouped = grouped;
    s.visible = grouped.order;
    s.total = next.len;
    s.hover_group = null;
    s.pin = null;
    s.copied = null;
    if (s.v.counts and !s.modal) {
        var cq = query(s, w);
        cq.scope_folder = null;
        s.counts = history.chipCounts(manager.storePtr(), sums, cq);
        cq.scope_folder = w.model.folder;
        s.folder_n = if (cq.scope_folder == null) 0 else history.chipCounts(manager.storePtr(), sums, cq).all;
    }
    s.sel.prune(sums, next);
    if (s.lit) |l| if (l >= s.visible.len) {
        s.lit = null;
    };
    s.scroll = std.math.clamp(s.scroll, 0, hl.maxScroll(s.grouped.lines.len, listGeom(s), hl.rowH(s.modal)));
    syncSearch(s, w);
}

fn resizePanel(s: *Ui) void {
    if (s.modal) return;
    const w = window.byUid(s.uid) orelse return;
    const h = overlay.hostFor(w.ns) orelse return;
    const r = placeRect(w, s, overlay.hostBounds(h));
    if (r.h == s.size.h) return;
    s.size.h = r.h;
    const chrome = s.content.getProperty(objc.Object, "superview");
    chrome.msgSend(void, "setFrame:", .{u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }});
    s.content.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = r.w, .h = r.h }});
}

fn listGeom(s: *const Ui) hl.ListGeom {
    return if (s.modal) hl.modalList(s.size.h, manager.reset_notice) else hl.panelListEx(s.size.h, extraTop(s));
}

/// H2: the list shares the width with a detail pane: always in a wide modal, in the wide popover from 560.
fn hasPane(s: *const Ui) bool {
    if (s.modal) return hl.wide(s.size.w);
    return s.v.wide and hl.popHasPane(s.size.w);
}

fn paneW(s: *const Ui) f64 {
    return if (s.modal) hl.detail_w else hl.pane_w;
}

fn paneTop(s: *const Ui) f64 {
    return if (s.modal) hl.modalHeaderH() + hl.gap() else hl.pad();
}

/// H3 and H4: a second row of chips (login, sort) under the first. Not in the modal, which has its own filter row.
fn hasRow2(s: *const Ui) bool {
    return !s.modal and (s.v.group_sort or loginRowOn(s));
}

fn loginRowOn(s: *const Ui) bool {
    return s.v.counts and manager.loginCount() > 0;
}

fn extraTop(s: *const Ui) f64 {
    return if (hasRow2(s)) hl.chipRowH() else 0;
}

/// H6: the empty list has one more line (what each agent holds).
fn extraEmpty(s: *const Ui) f64 {
    return if (!s.modal and s.v.state_detail) hl.scaled(hl.state_extra_h) else 0;
}

fn rowFill(list_w: f64, y: f64) u.Rect {
    const r = hl.rowFillRect(list_w, y);
    return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
}

fn listW(s: *const Ui) f64 {
    if (s.modal) return hl.modalListW(s.size.w);
    return if (hasPane(s)) hl.paneListW(s.size.w) else s.size.w;
}

/// the reference design `filters` / `searchBar`: one well, the full width of the list; the field sits between the magnifier and the buttons.
fn wellRect(s: *const Ui) hl.Rect {
    const y: f64 = if (s.modal) hl.modalHeaderH() + hl.gap() else hl.pad();
    const w: f64 = if (s.modal) hl.modalWellW(s.size.w) else listW(s) - 2 * hl.pad();
    return .{ .x = hl.pad(), .y = y, .w = w, .h = hl.searchH() };
}

fn placeSearch(s: *Ui) void {
    // The field ends where the icon buttons begin.
    var cs: [max_chips]Chip = undefined;
    const n = wellChips(s, &cs);
    const well = wellRect(s);
    const right = if (n > 0) cs[0].r.x - look.space.md else well.x + well.w - look.space.lg;
    const fh = z(20);
    s.search.msgSend(void, "setFrame:", .{u.Rect{ .x = well.x + 26, .y = well.y + (well.h - fh) / 2, .w = @max(40, right - well.x - 26), .h = fh }});
}

fn selectedSummary(s: *Ui) ?history.Summary {
    const sums = manager.sessions();
    const i = s.lit orelse return null;
    if (i >= s.visible.len) return null;
    return sums[s.visible[i]];
}

// Chips: the agent filter, starred, archived, and in the modal date, sort, folder

const ChipKind = enum { agent, starred, archived, deleted, scope, date, sort, expand, scope_this, scope_all, prov_claude, prov_kiro, prov_codex, empty_claude, empty_kiro, empty_codex, empty_settings, empty_clear, sort_updated, sort_created, login };
/// `idx`: for a login chip the login (0 the main one, `login_any` for every login).
const Chip = struct { kind: ChipKind, r: u.Rect, label: [48]u8, len: usize, on: bool, idx: u8 = 0 };
const login_any: u8 = 255;
const max_chips = 24;
const extra_kinds = [_]ChipKind{ .deleted, .scope, .date, .sort };
const max_extra_chips = extra_kinds.len;

fn chipLabel(c: *Chip, txt: []const u8) void {
    c.len = @min(txt.len, c.label.len);
    @memcpy(c.label[0..c.len], txt[0..c.len]);
}

/// The icon buttons inside the search well: harness filter, important, archived,
/// and in the panel this folder and the button that opens the modal. The modal's archived button is a labelled chip.
fn wellChips(s: *Ui, out: *[max_chips]Chip) usize {
    const w = window.byUid(s.uid) orelse return 0;
    const arch = history.archivedCount(manager.storePtr(), manager.sessions(), query(s, w));
    const panel_kinds = [_]ChipKind{ .starred, .archived, .expand };
    const modal_kinds = [_]ChipKind{ .agent, .starred, .archived };
    const kinds: []const ChipKind = if (s.modal) &modal_kinds else &panel_kinds;
    var widths: [5]f64 = undefined;
    for (kinds, 0..) |k, i| {
        var c = Chip{ .kind = k, .r = undefined, .label = undefined, .len = 0, .on = false };
        switch (k) {
            .agent => if (s.provider) |p| chipLabel(&c, control.providerName(p)),
            .archived => if (s.modal) chipLabel(&c, "Archived") else if (arch > 0) {
                const t = std.fmt.bufPrint(&c.label, "{d}", .{arch}) catch c.label[0..0];
                c.len = t.len;
            },
            else => {},
        }
        c.on = switch (k) {
            .starred => s.starred_only,
            .archived => s.view == .archived,
            .agent => s.provider != null,
            .scope => s.scope_all != scopeDefaultAll(s, w),
            else => false,
        };
        widths[i] = hl.iconBtnW(if (c.len > 0) draw.textWidth(c.label[0..c.len], z(look.font.label), .regular) else 0);
        out[i] = c;
    }
    var rects: [5]hl.Rect = undefined;
    const well = wellRect(s);
    _ = hl.iconStrip(rects[0..kinds.len], widths[0..kinds.len], well.x + well.w - look.space.lg, well.y + well.h / 2, look.space.md);
    for (0..kinds.len) |i| out[i].r = .{ .x = rects[i].x, .y = rects[i].y, .w = rects[i].w, .h = rects[i].h };
    return kinds.len;
}

/// The well's icon buttons for VoiceOver and the E2E suite, named as the reference design's `.help` texts (HistoryPanel.swift
/// 172-226); the folder scope is MeowTerm's. Press runs the same action as a click.
fn chipName(s: *const Ui, c: *const Chip) []const u8 {
    return switch (c.kind) {
        .agent => "Filter by harness",
        .starred => if (s.starred_only) "Show all chats" else "Show important chats only",
        .archived => if (s.view == .archived) "Show chats" else "Show archived chats",
        .scope => if (s.scope_all) "Show this folder only" else "Show all folders",
        .expand => "View details: select, archive or delete many chats",
        .sort_updated => "Sort by last updated",
        .sort_created => "Sort by created",
        .login => "Filter by Claude login",
        else => c.label[0..c.len],
    };
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = uiOf(self) orelse return null;
    var cs: [max_chips]Chip = undefined;
    const n = chips(s, &cs);
    // The chips, then the rows on screen (titles only; Press on a row is not wired).
    var specs: [max_chips + 40]a11y.Spec = undefined;
    var ids: [max_chips][16]u8 = undefined;
    for (cs[0..n], 0..) |*c, i| {
        const id = std.fmt.bufPrint(&ids[i], "hist:{d}", .{i}) catch "";
        specs[i] = .{ .role = a11y.roles.button, .label = chipName(s, c), .rect = c.r, .selected = c.on, .ident = id };
    }
    var k = n;
    const g = listGeom(s);
    const sums = manager.sessions();
    const store = manager.storePtr();
    var gl: [40][160]u8 = undefined;
    for (s.grouped.lines, 0..) |ln, i| {
        if (k >= specs.len) break;
        const y = hl.rowTop(i, g, s.scroll, hl.rowH(s.modal));
        if (y + hl.rowFillH() < g.top or y > g.top + g.h) continue;
        const label: []const u8 = if (ln.item) |it| history.displayTitle(store, sums[s.visible[it]]) else blk: {
            const gr = s.grouped.groups[ln.group];
            const slot = &gl[k - n];
            break :blk std.fmt.bufPrint(slot, "{s}, {d} chats, {s}", .{ groupName(gr), gr.count, if (gr.folded) "folded" else "open" }) catch groupName(gr);
        };
        specs[k] = .{ .role = a11y.roles.text, .label = label, .rect = rowFill(listW(s), y) };
        k += 1;
    }
    return a11y.elements(u.obj(self), specs[0..k]);
}

fn axPress(rest: []const u8) void {
    const s = ui orelse return;
    const w = window.byUid(s.uid) orelse return;
    const i = std.fmt.parseInt(usize, rest, 10) catch return;
    var cs: [max_chips]Chip = undefined;
    const n = chips(s, &cs);
    if (i < n) chipClick(s, w, cs[i]);
}

/// K1: the folder scope is "on" only away from its starting value (the setting), so the panel opens with nothing filled.
fn scopeDefaultAll(_: *const Ui, w: *Win) bool {
    return runtime.settings.history_scope == .all or w.model.folder == null;
}

/// MeowTerm's own filters, a row of quiet text chips under the well: deleted, folder, date, sort.
fn extraChips(s: *Ui, out: []Chip) usize {
    var n: usize = 0;
    var x: f64 = hl.pad();
    const y: f64 = hl.modalHeaderH() + hl.gap() + hl.searchH() + hl.gap();
    for (extra_kinds) |k| {
        var c = Chip{ .kind = k, .r = undefined, .label = undefined, .len = 0, .on = k == .deleted and s.view == .deleted };
        chipLabel(&c, switch (k) {
            .deleted => "Deleted",
            .scope => if (s.scope_all) "All folders" else "This folder",
            .date => switch (s.date) {
                .any => "Any date",
                .today => "Today",
                .week => "7 days",
                .month => "30 days",
            },
            else => switch (s.sort) {
                .updated => "Updated",
                .created => "Created",
                .title => "Title",
                .starred => "Starred first",
            },
        });
        const wd = textChipW(c.label[0..c.len], null);
        c.r = .{ .x = x, .y = y, .w = wd, .h = hl.filterH() };
        x += wd + look.space.md;
        out[n] = c;
        n += 1;
    }
    return n;
}

/// Every chip a click can hit: the well's buttons, then (modal) the extra filters.
fn chips(s: *Ui, out: *[max_chips]Chip) usize {
    const n = wellChips(s, out);
    if (!s.modal) {
        const n1 = n + panelChips(s, out[n..]);
        return n1 + row2Chips(s, out[n1..]);
    }
    return n + extraChips(s, out[n..]);
}

/// The panel's row under the well: this folder or all folders, then one agent. The first pair is a
/// choice of one; Claude and Kiro each switch on and off.
fn panelChips(s: *Ui, out: []Chip) usize {
    const w = window.byUid(s.uid);
    // Codex has a chip only once it is switched on in Settings > Agents.
    var kinds: [chipset.max_panel]chipset.Kind = undefined;
    const count = chipset.panelKinds(manager.enabled(.codex), &kinds);
    const y = hl.pad() + hl.searchH() + hl.gap();
    var x: f64 = hl.pad();
    var widths: [chipset.max_panel]f64 = undefined;
    for (kinds[0..count], 0..) |pk, i| {
        const k: ChipKind = switch (pk) {
            .scope_this => .scope_this,
            .scope_all => .scope_all,
            .prov_claude => .prov_claude,
            .prov_kiro => .prov_kiro,
            .prov_codex => .prov_codex,
        };
        var c = Chip{
            .kind = k,
            .r = undefined,
            .label = undefined,
            .len = 0,
            .on = switch (k) {
                // One choice in the row: a provider chip replaces the scope chips' highlight.
                .scope_this => s.provider == null and !s.scope_all,
                .scope_all => s.provider == null and s.scope_all,
                .prov_claude => s.provider == .claude,
                .prov_codex => s.provider == .codex,
                else => s.provider == .kiro,
            },
        };
        panelLabel(s, &c, pk);
        // "This folder" has nothing to show in a window without a folder.
        if (k == .scope_this and w != null and w.?.model.folder == null) c.on = false;
        // Measured in the face the chip is drawn in, so the highlighted (medium) chip is not cut or off-centre.
        widths[i] = textChipW(c.label[0..c.len], null) + (if (c.on) @as(f64, 4) else @as(f64, 0));
        out[i] = c;
    }
    // H4: a chip that does not fit the width is left out rather than drawn past the edge.
    const fit = if (s.v.counts) hv.fitCount(widths[0..count], look.space.sm, x, listW(s) - hl.pad() - (if (count > 2) look.history.meta_gap else 0)) else count;
    for (0..fit) |i| {
        if (i == 2) x += look.history.meta_gap;
        out[i].r = .{ .x = x, .y = y, .w = widths[i], .h = hl.filterH() };
        x += widths[i] + look.space.sm;
    }
    return fit;
}

/// The text of a panel chip: its name, and with H4 the number of chats it stands for.
fn panelLabel(s: *const Ui, c: *Chip, pk: chipset.Kind) void {
    const name = chipset.label(pk);
    if (!s.v.counts) return chipLabel(c, name);
    const n: ?usize = switch (pk) {
        .scope_this => if (listW(s) >= 420 and s.folder_n > 0) s.folder_n else null,
        .scope_all => s.counts.all,
        .prov_claude => s.counts.by_provider[@backingInt(history.Provider.claude)],
        .prov_kiro => s.counts.by_provider[@backingInt(history.Provider.kiro)],
        .prov_codex => s.counts.by_provider[@backingInt(history.Provider.codex)],
    };
    if (n) |v| {
        const txt = std.fmt.bufPrint(&c.label, "{s} {d}", .{ name, v }) catch return chipLabel(c, name);
        c.len = txt.len;
    } else chipLabel(c, name);
}

fn loginLabelW() f64 {
    return draw.textWidth("Login", z(look.font.label), .regular) + look.space.md;
}

/// H3 and H4: the second row of the panel: login chips (any, main, each extra login) at the left, the
/// Updated / Created toggle at the right. A login chip that would run into the toggle is left out.
fn row2Chips(s: *Ui, out: []Chip) usize {
    if (!hasRow2(s)) return 0;
    const y = hl.pad() + hl.searchH() + hl.gap() + hl.chipRowH();
    var n: usize = 0;
    var limit = listW(s) - hl.pad();
    if (s.v.group_sort) {
        const names = [2][]const u8{ "Updated", "Created" };
        const wu = textChipW(names[0], null) + (if (s.sort == .updated) @as(f64, 4) else @as(f64, 0));
        const wc = textChipW(names[1], null) + (if (s.sort == .created) @as(f64, 4) else @as(f64, 0));
        const xc = limit - wc;
        const xu = xc - look.space.sm - wu;
        out[n] = .{ .kind = .sort_updated, .r = .{ .x = xu, .y = y, .w = wu, .h = hl.filterH() }, .label = undefined, .len = 0, .on = s.sort == .updated };
        chipLabel(&out[n], names[0]);
        n += 1;
        out[n] = .{ .kind = .sort_created, .r = .{ .x = xc, .y = y, .w = wc, .h = hl.filterH() }, .label = undefined, .len = 0, .on = s.sort == .created };
        chipLabel(&out[n], names[1]);
        n += 1;
        limit = xu - look.space.md;
    }
    if (loginRowOn(s)) {
        var cs: [history.max_logins + 1]Chip = undefined;
        var ws: [history.max_logins + 1]f64 = undefined;
        var k: usize = 0;
        const logins = @min(@as(usize, manager.loginCount()) + 1, history.max_logins);
        var i: usize = 0;
        while (i <= logins) : (i += 1) {
            // Slot 0 is "Any", then the main login, then the extra ones.
            const acct: u8 = if (i == 0) login_any else @intCast(i - 1);
            var c = Chip{ .kind = .login, .r = undefined, .label = undefined, .len = 0, .on = false, .idx = acct };
            var nb: [32]u8 = undefined;
            if (i == 0) {
                chipLabel(&c, "Any");
                c.on = s.account == null;
            } else {
                const name: []const u8 = if (acct == 0) "Main" else if (manager.loginInfo(acct)) |li| li.nameText() else "Login";
                const cnt = s.counts.by_account[@min(acct, history.max_logins - 1)];
                const txt = std.fmt.bufPrint(&nb, "{s} {d}", .{ name, cnt }) catch name;
                chipLabel(&c, txt);
                c.on = s.account != null and s.account.? == acct;
            }
            ws[k] = textChipW(c.label[0..c.len], null) + (if (c.on) @as(f64, 4) else @as(f64, 0));
            cs[k] = c;
            k += 1;
        }
        const x0 = hl.pad() + loginLabelW();
        const fit = hv.fitCount(ws[0..k], look.space.sm, x0, limit);
        var x = x0;
        for (0..fit) |j| {
            cs[j].r = .{ .x = x, .y = y, .w = ws[j], .h = hl.filterH() };
            x += ws[j] + look.space.sm;
            out[n] = cs[j];
            n += 1;
        }
    }
    return n;
}

/// A filter chip of the panel: teal wash and teal text while on, quiet secondary text off.
fn drawFilterChip(c: Chip, p: theme.Palette) void {
    if (c.on) draw.fillRound(c.r, look.radius.chip, p.accent, look.alpha.group_wash);
    draw.textMid(c.label[0..c.len], c.r.x + look.space.sm, c.r.y + c.r.h / 2, c.r.w, z(look.font.label), if (c.on) p.accent else p.secondary, if (c.on) .medium else .regular);
}

/// Width of the reference design's `chip`: an optional symbol, `Space.xs`, the title, `Space.sm` left and right.
fn textChipW(title: []const u8, symbol: ?[]const u8) f64 {
    const tw = draw.textWidth(title, z(look.font.label), .regular);
    return 2 * look.space.sm + tw + (if (symbol != null) z(look.font.label) + look.space.xs else 0);
}

// Drawing

/// The widest age text ("May 30"), measured at the current zoom, so the age column never cuts.
fn ageBoxW() f64 {
    return draw.textWidth("May 30", z(look.font.label), .regular) + 2;
}

/// The age column's width: with H1 it also holds the small "updated" label.
fn ageColW(s: *const Ui) f64 {
    return if (s.v.two_line and !s.modal) @max(ageBoxW(), draw.textWidth("updated", z(look.font.caption), .regular) + 2) else ageBoxW();
}

/// What a row keeps for its right side: the age (and in the wide modal the folder column) and the gaps.
fn rightCols(s: *const Ui, w: f64, age_w: f64) f64 {
    var c = age_w + hl.rowInset() + look.history.trailing;
    if (s.modal and hl.wide(w)) c += z(look.history.folder_col) + look.space.md;
    if (!s.modal) c = @max(c, @as(f64, if (s.v.hover_actions) hl.hover_actions else 3) * hl.iconW() + hl.rowInset() + look.history.trailing_actions);
    return c;
}

/// the reference design `chip`: 12 pt, fill only while on, secondary text (the text colour while on, red for danger), no border.
fn drawTextChip(r: u.Rect, title: []const u8, symbol: ?[:0]const u8, on: bool, disabled: bool, danger: bool, p: theme.Palette) void {
    if (on) draw.fillRound(r, look.radius.chip, p.surface_hover, 1);
    const ink = if (disabled) p.tertiary else if (danger) p.danger else if (on) p.text else p.secondary;
    const cy = r.y + r.h / 2;
    var x = r.x + look.space.sm;
    if (symbol) |sym| {
        draw.symbolAt(sym, x + z(look.font.label) / 2, cy, z(look.font.label), look.weight.regular, ink, 1);
        x += z(look.font.label) + look.space.xs;
    }
    draw.textMid(title, x, cy, r.w, z(look.font.label), ink, .regular);
}

/// A panel icon button.
fn drawIconChip(s: *const Ui, c: Chip, p: theme.Palette) void {
    if (c.on) draw.fillRound(c.r, look.radius.chip, p.surface_hover, 1);
    const sym: [:0]const u8 = switch (c.kind) {
        .agent => "line.3.horizontal.decrease",
        .starred => if (s.starred_only) "star.fill" else "star",
        .archived => "archivebox",
        .scope => "folder",
        else => "arrow.up.left.and.arrow.down.right",
    };
    const ink = if (c.on) p.text else p.tertiary;
    const cy = c.r.y + c.r.h / 2;
    draw.symbolAt(sym, c.r.x + hl.icon_btn_pad + z(hl.icon_glyph) / 2, cy, z(look.font.label), look.weight.regular, ink, 1);
    if (c.len > 0) draw.textMid(c.label[0..c.len], c.r.x + hl.icon_btn_pad + z(hl.icon_glyph) + look.space.xs, cy, c.r.w, z(look.font.label), ink, .regular);
}

/// Why the list is empty, from the state of the panel.
fn emptyCause(s: *const Ui) history.EmptyCause {
    const needle = std.mem.trim(u8, s.query[0..s.qlen], " \t");
    const filtered = needle.len > 0 or s.provider != null or s.account != null or s.starred_only or s.date != .any;
    const ready = (manager.enabled(.claude) and manager.installed(.claude)) or (manager.enabled(.kiro) and manager.installed(.kiro)) or (manager.enabled(.codex) and manager.installed(.codex));
    return history.emptyCause(manager.listingBusy(), s.view, filtered, ready);
}

/// The buttons of the empty state, centred in a row under the text.
fn emptyChips(s: *const Ui, out: *[3]Chip) usize {
    const cause = emptyCause(s);
    const labels = [3][]const u8{ "", "Agents settings", "" };
    var kinds: [3]ChipKind = undefined;
    var txt: [3][]const u8 = undefined;
    var n: usize = 0;
    switch (cause) {
        .nothing => {
            const claude = manager.enabled(.claude) and manager.installed(.claude);
            const codex = !claude and !(manager.enabled(.kiro) and manager.installed(.kiro)) and manager.enabled(.codex);
            kinds[n] = if (claude) .empty_claude else if (codex) .empty_codex else .empty_kiro;
            txt[n] = if (claude) "Start Claude" else if (codex) "Start Codex" else "Start Kiro";
            n += 1;
            kinds[n] = .empty_settings;
            txt[n] = labels[1];
            n += 1;
        },
        .no_agent => {
            kinds[n] = .empty_settings;
            txt[n] = labels[1];
            n += 1;
        },
        .filtered => {
            kinds[n] = .empty_clear;
            txt[n] = "Clear search and filters";
            n += 1;
        },
        else => return 0,
    }
    const g = listGeom(s);
    const h = z(22);
    const gap = z(look.space.md);
    var total: f64 = 0;
    for (txt[0..n]) |t| total += textChipW(t, null) + z(look.space.md) * 2;
    total += gap * @as(f64, @floatFromInt(n - 1));
    var x = (listW(s) - total) / 2;
    for (0..n) |i| {
        const w = textChipW(txt[i], null) + z(look.space.md) * 2;
        out[i] = .{ .kind = kinds[i], .r = .{ .x = x, .y = g.top + z(100), .w = w, .h = h }, .label = undefined, .len = 0, .on = false };
        chipLabel(&out[i], txt[i]);
        x += w + gap;
    }
    return n;
}

/// H6: what each agent holds, from every session the scan found (no filter), or why it holds nothing.
fn agentInfos(out: *[3]hv.AgentInfo) []const hv.AgentInfo {
    const provs = [3]history.Provider{ .claude, .kiro, .codex };
    for (provs, 0..) |pv, i| out[i] = .{ .name = control.providerName(pv), .state = hv.agentState(manager.enabled(pv), manager.installed(pv)), .count = 0 };
    for (manager.sessions()) |sm| out[@backingInt(sm.provider)].count += 1;
    return out[0..3];
}

/// H6 (loading): three grey placeholder rows, not animated.
fn drawSkeleton(s: *const Ui, g: hl.ListGeom, p: theme.Palette) void {
    const room = listW(s) - 2 * hl.rowContentX();
    var i: usize = 0;
    while (i < hv.skeleton_rows) : (i += 1) {
        const y = g.top + @as(f64, @floatFromInt(i)) * hl.rowH(false);
        const x = hl.rowContentX();
        draw.fillRound(.{ .x = x, .y = y + (hl.rowFillH() - z(16)) / 2, .w = z(16), .h = z(16) }, look.radius.chip, p.text, 0.08);
        const bx = x + z(16) + look.history.logo_gap;
        const bw = room - z(16) - look.history.logo_gap;
        draw.fillRound(.{ .x = bx, .y = hl.titleCy(y) - z(4), .w = bw * (if (i == 1) @as(f64, 0.5) else @as(f64, 0.68)), .h = z(8) }, 3, p.text, 0.08);
        draw.fillRound(.{ .x = bx, .y = hl.metaCy(y) - z(3), .w = bw * 0.36, .h = z(6) }, 3, p.text, 0.06);
    }
}

fn drawEmpty(s: *const Ui, g: hl.ListGeom, p: theme.Palette) void {
    const cause = emptyCause(s);
    const lw = listW(s);
    const detail = s.v.state_detail and !s.modal;
    var ib: [3]hv.AgentInfo = undefined;
    var lb: [160]u8 = undefined;
    if (detail and cause == .loading) {
        drawSkeleton(s, g, p);
        const line = hv.readingLine(&lb, agentInfos(&ib));
        draw.textWrappedCentered(line, .{ .x = hl.pad(), .y = g.top + @as(f64, hv.skeleton_rows) * hl.rowH(false) + z(6), .w = lw - 2 * hl.pad(), .h = z(18) }, z(look.font.caption), p.tertiary, .regular);
        return;
    }
    // A real loader while the listing runs; the paw only when the list is truly empty. Drawn when the panel redraws (no timer).
    if (cause == .loading) {
        draw.spinner(lw / 2, g.top + z(18), z(22), p.tertiary, if (overlay.reduceMotion()) 0 else rowanim.spinnerStep(u.nowMs()));
    } else draw.pawMark(lw / 2, g.top + z(18), z(24), p.tertiary, 0.7);
    draw.textWrappedCentered(history.emptyTitle(cause), .{ .x = hl.pad(), .y = g.top + z(40), .w = lw - 2 * hl.pad(), .h = z(20) }, z(look.font.body), p.text, .medium);
    draw.textWrappedCentered(history.emptyBody(cause), .{ .x = hl.pad() + z(8), .y = g.top + z(60), .w = lw - 2 * hl.pad() - z(16), .h = z(36) }, z(look.font.label), p.secondary, .regular);
    var cs: [3]Chip = undefined;
    const n = emptyChips(s, &cs);
    for (cs[0..n], 0..) |c, i| draw.button(c.r, c.label[0..c.len], z(look.font.label), look.radius.chip, if (i == 0 and cause == .nothing) .primary else .normal, false, p);
    if (detail) {
        // Under the buttons: how many filters are on (when the cause is a filter), then what each agent holds.
        var fb: [24]u8 = undefined;
        var sb: [140]u8 = undefined;
        const needle = std.mem.trim(u8, s.query[0..s.qlen], " \t");
        const w = window.byUid(s.uid);
        const nf = hv.activeFilters(needle.len > 0, s.provider != null, s.account != null, s.starred_only, s.date != .any, !s.scope_all and w != null and w.?.model.folder != null);
        const ft = hv.filtersText(&fb, nf);
        const line = std.fmt.bufPrint(&lb, "{s}{s}{s}", .{ ft, if (ft.len > 0) " \u{b7} " else "", hv.agentSummary(&sb, agentInfos(&ib)) }) catch "";
        draw.textWrappedCentered(line, .{ .x = hl.pad(), .y = g.top + z(130), .w = lw - 2 * hl.pad(), .h = z(32) }, z(look.font.caption), p.tertiary, .regular);
    }
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    s.size = .{ .w = b.w, .h = b.h };
    const p = pal();
    const sums = manager.sessions();
    const store = manager.storePtr();
    // Header
    if (s.modal) {
        draw.textMid("History", hl.pad(), hl.modalHeaderCy(), z(200), z(look.font.body), p.text, .medium);
        // the reference design `header`: `xmark` in `Chrome.label`, regular, centred in the small icon-button box.
        draw.symbolAt("xmark", b.w - hl.pad() - hl.closeBox() / 2, hl.modalHeaderCy(), z(look.font.label), look.weight.regular, p.secondary, 1);
    }
    // Search: the well, the magnifier, and the icon buttons
    const well = wellRect(s);
    draw.fillRound(.{ .x = well.x, .y = well.y, .w = well.w, .h = well.h }, look.radius.control, p.background, 1);
    draw.symbolAt("magnifyingglass", well.x + 14, well.y + well.h / 2, z(look.font.label), look.weight.regular, p.tertiary, 1);
    var cs: [max_chips]Chip = undefined;
    const nw = wellChips(s, &cs);
    for (cs[0..nw]) |c| drawIconChip(s, c, p);
    if (s.modal) {
        var ex: [max_extra_chips]Chip = undefined;
        const ne = extraChips(s, &ex);
        for (ex[0..ne]) |c| drawTextChip(c.r, c.label[0..c.len], null, c.on, false, false, p);
    } else {
        var pc: [chipset.max_panel]Chip = undefined;
        const np = panelChips(s, &pc);
        for (pc[0..np]) |c| drawFilterChip(c, p);
        if (hasRow2(s)) {
            var r2: [max_chips]Chip = undefined;
            const n2 = row2Chips(s, &r2);
            for (r2[0..n2]) |c| drawFilterChip(c, p);
            if (loginRowOn(s)) draw.textMid("Login", hl.pad() + look.space.sm, hl.pad() + hl.searchH() + hl.gap() + hl.chipRowH() + hl.filterH() / 2, loginLabelW(), z(look.font.label), p.tertiary, .regular);
        }
    }
    // Selection bar
    const g = listGeom(s);
    if (s.modal) drawSelectBar(s, b, sums, p);
    if (s.modal and manager.reset_notice) draw.textMid("History data was reset", hl.pad(), g.top - 11, z(300), z(look.font.caption), p.accent, .regular);
    // Rows
    draw.saveState();
    draw.clipRound(.{ .x = 0, .y = g.top, .w = listW(s), .h = g.h }, 0);
    const rh = hl.rowFillH();
    const pitch = hl.rowH(s.modal);
    if (s.grouped.lines.len == 0) {
        drawEmpty(s, g, p);
    }
    var wb: [16]u8 = undefined;
    const now = fsutil.now();
    // H1: the age column also holds the small "updated" label under the age.
    const age_w = ageColW(s);
    const needle = std.mem.trim(u8, s.query[0..s.qlen], " \t");
    var want: [16]chatsearch.Target = undefined;
    var n_want: usize = 0;
    for (s.grouped.lines, 0..) |ln, li| {
        const y = hl.rowTop(li, g, s.scroll, pitch);
        if (y + rh < g.top or y > g.top + g.h) continue;
        const i = ln.item orelse {
            drawGroupHeader(s, ln.group, y, p);
            continue;
        };
        const idx = s.visible[i];
        const sm = sums[idx];
        const lit = s.lit != null and s.lit.? == i or s.hover != null and s.hover.? == i;
        const selected = s.modal and s.sel.has(sm);
        if (lit or selected) draw.fillRound(rowFill(listW(s), y), look.radius.control, p.surface_hover, if (selected) 1 else 0.6);
        const cy = y + rh / 2;
        const title_cy = hl.titleCy(y);
        var x: f64 = hl.rowContentX();
        if (n_want < want.len and sm.path.len > 0) {
            want[n_want] = .{ .provider = sm.provider, .id = sm.id, .path = sm.path, .updated = sm.updated };
            n_want += 1;
        }
        if (s.modal) {
            // the reference design `row`: `checkmark.square.fill` or `square` in `Chrome.body`, the text colour on, tertiary off.
            draw.symbolAt(if (selected) "checkmark.square.fill" else "square", x + hl.checkbox() / 2, cy, z(look.font.body), look.weight.regular, if (selected) p.text else p.tertiary, 1);
            x += hl.checkbox() + look.space.md;
        }
        const logo = z(look.history.logo);
        draw.providerMark(sm.provider, x + logo / 2, cy, logo, p.text, @import("agentbar.zig").providerColor(sm.provider));
        x += logo + look.history.logo_gap;
        const starred = store.isStarred(sm.provider, sm.id);
        const title_color = if (s.view != .live) p.secondary else p.text;
        const cols = rightCols(s, b.w, age_w);
        if (s.rename_row != null and s.rename_row.? == i) {
            // The field sits over the title (placeRename).
        } else {
            const title_hit = history.titleMatches(store, sm, needle);
            const room = @max(0, listW(s) - x - cols - look.space.md);
            drawHighlighted(history.displayTitle(store, sm), if (title_hit) needle else "", x, title_cy, room, z(look.font.body), title_color, p.accent, .regular);
            // The second line: the matching words when the chat matched through its text, else folder, branch and count.
            const meta_cy = hl.metaCy(y);
            if (!title_hit and needle.len > 0 and contentSearchOn(s) and chatsearch.snippet(sm.provider, sm.id) != null) {
                drawHighlighted(chatsearch.snippet(sm.provider, sm.id).?, needle, x, meta_cy, room, z(look.font.caption), p.tertiary, p.accent, .regular);
            } else {
                var mb: [260]u8 = undefined;
                // A session of another Claude login starts with that login's name ("Claude (friend)").
                var lead: usize = 0;
                // C5: the login's name as a chip (setting account-chip); with it off, the older "Claude (friend) . " lead.
                var chip_w: f64 = 0;
                if (sm.provider == .claude and sm.account > 0) {
                    if (runtime.settings.account_chip) {
                        if (manager.loginInfo(sm.account)) |acct_info| {
                            const nm = acct_info.nameText();
                            const fs = z(look.font.caption) - 1;
                            const cw = @min(draw.textWidth(nm, fs, .medium), z(80)) + z(12);
                            draw.pill(.{ .x = x, .y = meta_cy - z(8), .w = cw, .h = z(16) }, nm, fs, p.accent, 0.18, p.accent);
                            chip_w = cw + z(6);
                        }
                    } else {
                        var nb: [64]u8 = undefined;
                        const head: []const u8 = std.fmt.bufPrint(&mb, "{s} \u{b7} ", .{manager.accountName(&nb, sm.account)}) catch "";
                        lead = head.len;
                    }
                }
                // H1: the branch when it is a real one, then when the chat was created; the group heading already names the folder.
                var cb2: [40]u8 = undefined;
                const meta = if (s.v.two_line and !s.modal)
                    hv.twoLineMeta(mb[lead..], "", sm.branch, hv.createdLine(&cb2, now, sm.created))
                else
                    history.metaLine(mb[lead..], sm.folder, sm.branch, chatsearch.countOf(sm.provider, sm.id), !(s.modal and hl.wide(b.w)));
                draw.textMid(mb[0 .. lead + meta.len], x + chip_w, meta_cy, @max(0, room - chip_w), z(look.font.caption), p.tertiary, .regular);
            }
        }
        var rx = listW(s) - hl.rowInset() - look.history.trailing;
        const age = history.ageText(&wb, now, sm.updated);
        const age_x = rx - draw.textWidth(age, z(look.font.label), .regular);
        if (s.modal) {
            draw.textMid(age, age_x, cy, age_w, z(look.font.label), p.secondary, .regular);
            rx = age_x - look.space.md;
            if (hl.wide(b.w)) {
                const fw = z(look.history.folder_col);
                rx -= fw;
                draw.textMid(std.fs.path.basename(sm.folder), rx, cy, fw, z(look.font.label), p.tertiary, .regular);
                rx -= look.space.md;
            }
            if (starred) draw.symbolAt("star.fill", rx - z(6), cy, z(look.font.label), look.weight.regular, p.secondary, 1);
            if (sm.running) draw.fillDot(rx - z(22), cy, z(6), p.accent);
        } else if (lit and s.v.hover_actions) {
            // H7: resume, copy id, open folder, hide.
            const left = hl.hoverLeft(listW(s));
            const sym = [4][:0]const u8{ "return", if (s.copied != null and s.copied.? == i) "checkmark" else "doc.on.doc", "folder", if (s.view == .archived) "tray.and.arrow.up" else "archivebox" };
            for (sym, 0..) |name, k| {
                const ink = if (k == 0) p.accent else p.secondary;
                draw.symbolAt(name, left + hl.iconW() * (@as(f64, @floatFromInt(k)) + 0.5), cy, z(look.font.caption), look.weight.regular, ink, 1);
            }
            if (hl.acct_slot and sm.provider == .claude and !sm.running) draw.symbolAt("arrow.left.arrow.right", left + hl.iconW() * 4.5, cy, z(look.font.caption), look.weight.regular, p.secondary, 1);
        } else if (lit) {
            const left = listW(s) - hl.rowInset() - look.history.trailing_actions - 3 * hl.iconW();
            draw.symbolAt("pencil", left + hl.iconW() / 2, cy, z(look.font.caption), look.weight.regular, p.secondary, 1);
            draw.symbolAt(if (starred) "star.fill" else "star", left + hl.iconW() * 1.5, cy, z(look.font.caption), look.weight.regular, if (starred) p.accent else p.secondary, 1);
            draw.symbolAt(if (s.view == .archived) "tray.and.arrow.up" else "archivebox", left + hl.iconW() * 2.5, cy, z(look.font.caption), look.weight.regular, p.secondary, 1);
        } else {
            if (s.v.two_line) {
                // The age on the title line, the label "updated" under it, both against the right edge.
                draw.textMid(age, age_x, title_cy, age_w, z(look.font.label), p.secondary, .regular);
                const lw = draw.textWidth("updated", z(look.font.caption), .regular);
                draw.textMid("updated", rx - lw, hl.metaCy(y), age_w, z(look.font.caption), p.tertiary, .regular);
            } else draw.textMid(age, age_x, cy, age_w, z(look.font.label), p.secondary, .regular);
            if (starred) draw.symbolAt("star.fill", age_x - look.space.md - z(6), if (s.v.two_line) title_cy else cy, z(look.font.caption), look.weight.regular, p.accent, 1);
        }
    }
    draw.restoreState();
    // The Memory guard holds the message counts back while memory is short; the next draw asks again.
    const st = &runtime.settings;
    if (@import("../app/resources.zig").paused(fsutil.now(), st.memory_guard, st.memory_floor_mb) == null) chatsearch.requestCounts(want[0..n_want]);
    if (hasPane(s)) drawDetail(s, b, sums, p);
}

fn groupName(g: history.Group) []const u8 {
    return if (g.folder.len == 0) "Ungrouped" else std.fs.path.basename(g.folder);
}

/// A section header: chevron, the folder's name, how many chats it holds and when the newest was active.
fn drawGroupHeader(s: *Ui, gi: usize, y: f64, p: theme.Palette) void {
    const g = s.grouped.groups[gi];
    const rh = hl.rowFillH();
    const cy = y + rh / 2;
    if (s.hover_group != null and s.hover_group.? == gi) draw.fillRound(rowFill(listW(s), y), look.radius.control, p.surface_hover, 0.5);
    var x: f64 = hl.rowContentX();
    draw.symbolAt(if (g.folded) "chevron.right" else "chevron.down", x + z(6), cy, z(look.font.caption), look.weight.regular, p.tertiary, 1);
    x += z(20);
    draw.symbolAt(if (g.folder.len == 0) "tray" else "folder", x + z(7), cy, z(look.font.label), look.weight.regular, p.secondary, 1);
    x += z(24);
    var cb: [48]u8 = undefined;
    var ab: [24]u8 = undefined;
    const count = std.fmt.bufPrint(&cb, "{d} {s}", .{ g.count, if (g.count == 1) "chat" else "chats" }) catch "";
    const age = history.ageText(&ab, fsutil.now(), g.latest);
    const right_edge = listW(s) - hl.rowInset() - hl.pad();
    const aw = draw.textWidth(age, z(look.font.caption), .regular);
    const cw = draw.textWidth(count, z(look.font.caption), .regular);
    draw.textMid(age, right_edge - aw, cy, aw + 2, z(look.font.caption), p.tertiary, .regular);
    draw.textMid(count, right_edge - aw - z(10) - cw, cy, cw + 2, z(look.font.caption), p.tertiary, .regular);
    draw.textMid(groupName(g), x, cy, @max(0, right_edge - aw - cw - z(20) - x), z(look.font.body), p.text, .medium);
}

var tip_buf: [160]u8 = undefined;

/// H5 and H7: over a row's time, both times; over a hover button, its name.
fn rowTip(s: *Ui, it: usize, p: u.Point) ?[]const u8 {
    if (s.modal or it >= s.visible.len) return null;
    if (s.v.hover_actions and s.hover != null and s.hover.? == it) switch (hl.hoverActionAt(p.x, listW(s))) {
        .go => return "Resume",
        .copy_id => return if (s.copied != null and s.copied.? == it) "Copied" else "Copy id",
        .open_folder => return "Open folder",
        .hide => return if (s.view == .archived) "Restore" else if (manager.sessions()[s.visible[it]].running) "Running chats cannot be hidden" else "Hide",
        .acct => return if (manager.sessions()[s.visible[it]].provider == .claude) acctswitch_open_entry else null,
        .none => {},
    };
    // Only over the age column (as wide as the row draws it), not the empty space after it.
    const age_right = listW(s) - hl.rowInset() - look.history.trailing;
    if (!s.v.time_tip or p.x < age_right - ageColW(s) - z(24) or p.x > age_right) return null;
    const sm = manager.sessions()[s.visible[it]];
    const now = fsutil.now();
    return hv.tipText(&tip_buf, now, sm.created, sm.updated, tzOffset(sm.created), tzOffset(sm.updated));
}

/// The tooltip of a section header: the full folder path.
fn groupTip(self: u.Id, p: u.Point) ?[]const u8 {
    const s = uiOf(self) orelse return null;
    const ln = lineAtPoint(s, p) orelse return null;
    if (ln.item) |it| return rowTip(s, it, p);
    const g = s.grouped.groups[ln.group];
    return if (g.folder.len == 0) "Chats with no folder, or whose folder no longer exists" else g.folder;
}

/// `text` with the first match of `needle` in the accent colour and medium weight. No needle draws it plain.
fn drawHighlighted(text: []const u8, needle: []const u8, x: f64, cy: f64, room: f64, size: f64, base: theme.Color, mark: theme.Color, face: draw.Face) void {
    const at = if (needle.len > 0) std.ascii.findIgnoreCase(text, needle) else null;
    const i = at orelse return draw.textMid(text, x, cy, room, size, base, face);
    const parts = [3][]const u8{ text[0..i], text[i .. i + needle.len], text[i + needle.len ..] };
    var cx = x;
    for (parts, 0..) |part, k| {
        if (part.len == 0) continue;
        const f: draw.Face = if (k == 1) .medium else face;
        const left = x + room - cx;
        if (left <= 1) break;
        const wd = draw.textWidth(part, size, f);
        draw.textMid(part, cx, cy, @min(wd + 1, left), size, if (k == 1) mark else base, f);
        cx += wd;
    }
}

/// the reference design `selectionBar`: "Select all" at the left, the count after it, the actions at the right edge (Archive or
/// Restore, Delete; Star, Unstar and Rename are MeowTerm's). `kind` carries the button's index: 0 select all,
/// 1 star, 2 unstar, 3 rename, 4 archive or restore, 5 delete.
fn selectButtons(s: *Ui, out: *[6]Chip) usize {
    const y = hl.modalHeaderH() + hl.gap() + hl.searchH() + hl.gap() + hl.filterH() + hl.gap();
    const labels = [_][]const u8{ if (s.sel.allSelected(manager.sessions(), s.visible)) "Deselect all" else "Select all", "Star", "Unstar", "Rename…", switch (s.view) {
        .live => "Archive",
        .archived => "Restore",
        .deleted => "Restore",
    }, if (s.view == .deleted) "" else "Delete" };
    var right = listW(s) - hl.pad();
    var n: usize = 0;
    var i: usize = labels.len;
    while (i > 0) {
        i -= 1;
        const l = labels[i];
        if (l.len == 0) continue;
        var c = Chip{ .kind = @fromBackingInt(@intCast(i)), .r = undefined, .label = undefined, .len = 0, .on = if (i == 0) s.visible.len == 0 else s.sel.count() == 0 };
        c.len = @min(l.len, c.label.len);
        @memcpy(c.label[0..c.len], l[0..c.len]);
        const wd = textChipW(l, "x");
        const x = if (i == 0) hl.pad() else right - wd;
        c.r = .{ .x = x, .y = y, .w = wd, .h = hl.filterH() };
        if (i != 0) right = x - look.space.md;
        out[n] = c;
        n += 1;
    }
    return n;
}

fn selectSymbol(s: *const Ui, idx: usize) [:0]const u8 {
    return switch (idx) {
        0 => if (s.sel.allSelected(manager.sessions(), s.visible)) "square" else "checkmark.square",
        1 => "star",
        2 => "star.slash",
        3 => "pencil",
        4 => if (s.view == .live) "archivebox" else "tray.and.arrow.up",
        else => "trash",
    };
}

fn drawSelectBar(s: *Ui, b: u.Rect, sums: []const history.Summary, p: theme.Palette) void {
    _ = b;
    var bs: [6]Chip = undefined;
    const n = selectButtons(s, &bs);
    var left_end: f64 = hl.pad();
    var right_start: f64 = listW(s) - hl.pad();
    for (bs[0..n]) |c| {
        const idx: usize = @backingInt(c.kind);
        drawTextChip(c.r, c.label[0..c.len], selectSymbol(s, idx), false, c.on, idx == 5, p);
        if (idx == 0) left_end = c.r.x + c.r.w else right_start = @min(right_start, c.r.x);
    }
    var tb: [96]u8 = undefined;
    const run = s.sel.runningCount(sums);
    const txt = if (s.sel.count() == 0) std.fmt.bufPrint(&tb, "{d} chats", .{s.total}) catch "" else if (run > 0) std.fmt.bufPrint(&tb, "{d} of {d} selected, {d} running (skipped by Archive and Delete)", .{ s.sel.count(), s.total, run }) catch "" else std.fmt.bufPrint(&tb, "{d} of {d} selected", .{ s.sel.count(), s.total }) catch "";
    const x = left_end + look.space.md;
    draw.textMid(txt, x, hl.modalHeaderH() + hl.gap() + hl.searchH() + hl.gap() + hl.filterH() + hl.gap() + hl.filterH() / 2, @max(0, right_start - look.space.md - x), z(look.font.label), p.secondary, .regular);
}

/// The chat the detail pane shows: the modal's lit row; the popover's last hovered row, else the lit one, else the first.
fn detailSel(s: *Ui) ?history.Summary {
    if (s.modal) return selectedSummary(s);
    const i = s.pin orelse s.lit orelse 0;
    if (i >= s.visible.len) return null;
    return manager.sessions()[s.visible[i]];
}

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

/// The local zone's offset from UTC at `t`, in seconds (0 when the C library cannot tell).
fn tzOffset(t: i64) i64 {
    var tt = t;
    var tm: Tm = undefined;
    if (localtime_r(&tt, &tm) == null) return 0;
    return tm.gmtoff;
}

fn drawDetail(s: *Ui, b: u.Rect, sums: []const history.Summary, p: theme.Palette) void {
    _ = sums;
    const dw = paneW(s);
    const x = b.w - dw - hl.pad() / 2;
    const top = paneTop(s);
    draw.fillRect(.{ .x = x - 8, .y = top, .w = look.stroke.hairline, .h = b.h - top - hl.pad() }, p.text, look.alpha.border);
    const sm = detailSel(s) orelse {
        draw.textMid(if (s.modal) "Select a chat to see its details." else "No chat to show.", x, top + 14, dw, z(look.font.caption), p.tertiary, .regular);
        return;
    };
    const store = manager.storePtr();
    var y = top + 8;
    draw.textWrapped(history.displayTitle(store, sm), .{ .x = x, .y = y, .w = dw - 8, .h = 48 }, z(look.font.body), p.text, .medium);
    y += 54;
    const now = fsutil.now();
    var cb: [72]u8 = undefined;
    var ub: [72]u8 = undefined;
    var an: [64]u8 = undefined;
    var ab: [128]u8 = undefined;
    const real_branch = sm.branch.len > 0 and !std.mem.eql(u8, sm.branch, "HEAD");
    const rows = [hl.detail_rows][2][]const u8{
        .{ "Agent", if (sm.provider == .claude and sm.account > 0) (std.fmt.bufPrint(&ab, "{s}{s}", .{ manager.accountName(&an, sm.account), if (runtime.settings.borrowed_badge and manager.loginBorrowed(sm.account)) " \u{b7} borrowed (claude-multi)" else "" }) catch "Claude") else control.providerName(sm.provider) },
        .{ "Folder", sm.folder },
        .{ "Branch", if (real_branch) sm.branch else "unknown" },
        .{ "Session", sm.id },
        .{ "Created", hv.whenText(&cb, now, sm.created, tzOffset(sm.created)) },
        .{ "Updated", hv.whenText(&ub, now, sm.updated, tzOffset(sm.updated)) },
    };
    for (rows) |r| {
        draw.textMid(r[0], x, y + 8, 60, z(look.font.caption), p.tertiary, .regular);
        draw.textMid(r[1], x + 64, y + 8, dw - 72, z(look.font.caption), p.secondary, .regular);
        y += 20;
    }
    y = hl.detailButtonsY(top);
    const labels = [2][]const u8{ "Copy resume command", if (s.modal) "Open" else "Resume" };
    for (labels, 0..) |label, i| {
        const r = u.Rect{ .x = x + @as(f64, @floatFromInt(i)) * 150, .y = y, .w = if (i == 0) 144 else 60, .h = 24 };
        draw.fillRound(r, look.radius.chip, p.surface_hover, 0.6);
        draw.strokeRound(r, look.radius.chip, p.text, look.alpha.border, look.stroke.hairline);
        draw.textMid(label, r.x + look.history.chip_pad, r.y + r.h / 2, r.w, z(look.font.caption), p.text, .regular);
    }
    if (detailAcctOn(sm)) {
        const r = detailAcctRect(x, hl.detailButtonsY(top), dw);
        draw.fillRound(r, look.radius.chip, p.surface_hover, 0.6);
        draw.strokeRound(r, look.radius.chip, p.text, look.alpha.border, look.stroke.hairline);
        draw.textMid(acctswitch_open_entry ++ "  \u{25B8}", r.x + look.history.chip_pad, r.y + r.h / 2, r.w - look.history.chip_pad, z(look.font.caption), p.text, .regular);
    }
}

const acctswitch_open_entry = @import("../agent/acctswitch.zig").open_entry;

/// P2B: the detail pane's secondary action, under Copy resume command and Resume.
fn detailAcctOn(sm: history.Summary) bool {
    const c = &runtime.settings;
    return c.agent_enabled_claude and c.acct_entry_history and manager.openAsOffered(sm);
}

fn detailAcctRect(x: f64, buttons_y: f64, dw: f64) u.Rect {
    return .{ .x = x, .y = buttons_y + 30, .w = dw - 8, .h = 24 };
}

// The login sub-list (hover button and detail action), then the confirm card of manager.openChatAs.

const PickCopy = struct {
    id: [96]u8 = undefined,
    folder: [600]u8 = undefined,
    sm: history.Summary = undefined,
    uid: u64 = 0,
    names: [9][24]u8 = undefined,
};
var pick_copy: PickCopy = .{};

/// Remembers the chat (the list may refresh before a login is picked) and shows one entry per login. The chat's own login is
/// ticked and cannot be picked.
fn acctMenu(s: *Ui, w: *Win, view: objc.Object, at: u.Point, sm: history.Summary) void {
    _ = s;
    if (sm.id.len > pick_copy.id.len or sm.folder.len > pick_copy.folder.len) return;
    @memcpy(pick_copy.id[0..sm.id.len], sm.id);
    @memcpy(pick_copy.folder[0..sm.folder.len], sm.folder);
    pick_copy.sm = sm;
    pick_copy.sm.id = pick_copy.id[0..sm.id.len];
    pick_copy.sm.folder = pick_copy.folder[0..sm.folder.len];
    pick_copy.uid = w.uid;
    const ts = manager.accountTargets();
    var items: [9]overlay.Item = undefined;
    const n = @min(ts.len, items.len);
    for (ts[0..n], 0..) |*t, k| {
        const nm = t.nameText();
        @memcpy(pick_copy.names[k][0..nm.len], nm);
        const cur = std.mem.eql(u8, std.mem.trimEnd(u8, manager.loginDirOf(sm.account) orelse "", "/"), std.mem.trimEnd(u8, t.dir[0..t.dir_len], "/"));
        items[k] = .{ .title = pick_copy.names[k][0..nm.len], .tag = @intCast(k), .checked = cur, .enabled = !cur };
    }
    overlay.showMenu(w.ns, view, at, items[0..n], null, acctPicked);
}

fn acctPicked(_: ?*anyopaque, tag: i64) void {
    const w = window.byUid(pick_copy.uid) orelse return;
    if (tag < 0) return;
    overlay.closePopover(w.ns);
    manager.openChatAs(w, pick_copy.sm, @intCast(tag));
}

// Mouse

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

/// The display line under the point: a section header or a session.
fn lineAtPoint(s: *Ui, p: u.Point) ?history.Line {
    if (p.x >= listW(s)) return null;
    const i = hl.rowAt(p.y, listGeom(s), s.scroll, hl.rowH(s.modal), look.space.xxs, s.grouped.lines.len) orelse return null;
    return s.grouped.lines[i];
}

/// The session row under the point (an index into `visible`); null over a header.
fn rowAtPoint(s: *Ui, p: u.Point) ?usize {
    return (lineAtPoint(s, p) orelse return null).item;
}

/// The display line of session row `row`, for positions.
fn lineOf(s: *const Ui, row: usize) usize {
    return history.lineOfItem(s.grouped.lines, row) orelse 0;
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const ln = lineAtPoint(s, pointOf(self, ev));
    const r: ?usize = if (ln) |l| l.item else null;
    const hg: ?usize = if (ln) |l| (if (l.item == null) l.group else null) else null;
    if (r != s.hover or hg != s.hover_group) {
        if (r != s.hover) s.copied = null;
        s.hover = r;
        s.hover_group = hg;
        if (r != null) s.pin = r;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    s.hover = null;
    s.hover_group = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    s.scroll = std.math.clamp(s.scroll - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, hl.maxScroll(s.grouped.lines.len, listGeom(s), hl.rowH(s.modal)));
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const p = pointOf(self, ev);
    const clicks = u.obj(ev).getProperty(i64, "clickCount");
    if (s.rename != null) endRename(s, true);
    // Modal header
    if (s.modal and p.y < hl.modalHeaderH()) {
        if (p.x > s.size.w - hl.pad() - hl.closeBox()) overlay.closePopover(w.ns);
        return;
    }
    var cs: [max_chips]Chip = undefined;
    const nc = chips(s, &cs);
    for (cs[0..nc]) |c| if (inRect(c.r, p)) return chipClick(s, w, c);
    if (s.modal) {
        var bs: [6]Chip = undefined;
        const nb = selectButtons(s, &bs);
        for (bs[0..nb]) |c| if (inRect(c.r, p)) return selectClick(s, w, @backingInt(c.kind));
        if (hl.wide(s.size.w)) if (detailClick(s, w, p)) return;
    }
    // H2: a click in the detail pane works its buttons, and never opens a row.
    if (!s.modal and hasPane(s) and p.x >= listW(s)) {
        _ = detailClick(s, w, p);
        return;
    }
    if (s.grouped.lines.len == 0) {
        var ec: [3]Chip = undefined;
        const ne = emptyChips(s, &ec);
        for (ec[0..ne]) |c| if (inRect(c.r, p)) return chipClick(s, w, c);
    }
    const ln = lineAtPoint(s, p) orelse return;
    const row = ln.item orelse return toggleGroup(s, ln.group);
    const sums = manager.sessions();
    const sm = sums[s.visible[row]];
    if (s.modal) {
        const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
        s.lit = row;
        if (shift and s.anchor != null) {
            s.sel.range(sums, s.visible, s.anchor.?, row) catch {};
        } else {
            s.sel.toggle(sm) catch {};
            s.anchor = row;
        }
        if (clicks >= 2) {
            overlay.closePopover(w.ns);
            return openRow(w, sm);
        }
        return u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
    if (s.v.hover_actions) {
        // H7: the four buttons of the hovered row. A click anywhere else on the row resumes it.
        if (s.hover != null) switch (hl.hoverActionAt(p.x, listW(s))) {
            .go => {},
            .copy_id => {
                manager.copyText(sm.id);
                s.copied = row;
                return u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
            },
            .open_folder => return revealFolder(sm.folder),
            .hide => {
                // A running chat cannot be hidden; the button's tooltip says so (the panel has no line for notes).
                _ = manager.setArchived(sm, s.view != .archived);
                return refresh(s);
            },
            .acct => {
                if (sm.provider == .claude) acctMenu(s, w, s.content, p, sm);
                return;
            },
            .none => {},
        };
        overlay.closePopover(w.ns);
        return openRow(w, sm);
    }
    switch (hl.actionAt(p.x, listW(s))) {
        .rename => if (s.hover != null) return beginRename(s, row),
        .star => {
            if (s.hover != null) {
                manager.toggleStar(sm);
                return refresh(s);
            }
        },
        .archive => if (s.hover != null) {
            _ = manager.setArchived(sm, s.view != .archived);
            return refresh(s);
        },
        .none => {},
    }
    overlay.closePopover(w.ns);
    openRow(w, sm);
}

/// H7: shows the chat's folder in Finder. A folder that is gone does nothing.
fn revealFolder(folder: []const u8) void {
    if (folder.len == 0) return;
    var b: [1024]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&b, "{s}", .{folder}, 0) catch return;
    if (!fsutil.exists(path)) return;
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(folder).value});
    const ws = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{});
    _ = ws.msgSend(bool, "openURL:", .{url.value});
}

fn openRow(w: *Win, sm: history.Summary) void {
    if (manager.storePtr().get(sm.provider, sm.id)) |m| if (m.archived) {
        _ = manager.setArchived(sm, false);
    };
    manager.openSession(w, sm);
}

fn refresh(s: *Ui) void {
    // the reference design: "Search archived…" while the archive is shown (`HistoryModal.swift:102`).
    s.search.msgSend(void, "setPlaceholderString:", .{u.strn(if (s.view == .archived) "Search archived…" else "Search chats…").value});
    recompute(s);
    resizePanel(s);
    placeSearch(s);
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

const T_AGENT: i64 = 100;
const T_DATE: i64 = 200;
const T_SORT: i64 = 300;
const T_ROW: i64 = 400;

fn chipClick(s: *Ui, w: *Win, c: Chip) void {
    switch (c.kind) {
        .starred => {
            s.starred_only = !s.starred_only;
            refresh(s);
        },
        .archived => {
            s.view = if (s.view == .archived) .live else .archived;
            refresh(s);
        },
        .deleted => {
            s.view = if (s.view == .deleted) .live else .deleted;
            refresh(s);
        },
        .scope => {
            s.scope_all = !s.scope_all;
            if (w.model.folder == null) s.scope_all = true;
            refresh(s);
        },
        .expand => {
            overlay.closePopover(w.ns);
            openModal(w);
        },
        .scope_this => {
            if (w.model.folder == null) return;
            s.scope_all = false;
            s.provider = null;
            s.account = null;
            refresh(s);
        },
        .scope_all => {
            s.scope_all = true;
            s.provider = null;
            s.account = null;
            refresh(s);
        },
        .sort_updated, .sort_created => {
            s.sort = if (c.kind == .sort_updated) .updated else .created;
            s.scroll = 0;
            refresh(s);
        },
        .login => {
            // A login is a Claude filter in every folder, like the agent chips; "Any" keeps the agent as it is.
            s.account = if (c.idx == login_any) null else c.idx;
            if (s.account != null) {
                s.provider = .claude;
                s.scope_all = true;
            }
            refresh(s);
        },
        .empty_claude, .empty_kiro, .empty_codex => {
            overlay.closePopover(w.ns);
            manager.launch(w, switch (c.kind) {
                .empty_claude => .claude,
                .empty_codex => .codex,
                else => .kiro,
            });
        },
        .empty_settings => {
            overlay.closePopover(w.ns);
            @import("settings.zig").show(.agents);
        },
        .empty_clear => {
            s.provider = null;
            s.account = null;
            s.starred_only = false;
            s.date = .any;
            s.qlen = 0;
            s.search.msgSend(void, "setStringValue:", .{u.str("").value});
            refresh(s);
        },
        .prov_claude, .prov_kiro, .prov_codex => {
            const p: history.Provider = switch (c.kind) {
                .prov_claude => .claude,
                .prov_codex => .codex,
                else => .kiro,
            };
            s.provider = if (s.provider == p) null else p;
            s.account = null;
            // The row is one choice: a provider chip means "this agent, in every folder"; switching it off returns to All.
            if (s.provider != null) s.scope_all = true;
            refresh(s);
        },
        .agent => {
            const all_items = [_]overlay.Item{
                .{ .title = "All agents", .tag = T_AGENT, .checked = s.provider == null },
                .{ .title = "Claude", .tag = T_AGENT + 1, .checked = s.provider == .claude },
                .{ .title = "Kiro", .tag = T_AGENT + 2, .checked = s.provider == .kiro },
                .{ .title = "Codex", .tag = T_AGENT + 3, .checked = s.provider == .codex },
            };
            const items = all_items[0..if (manager.enabled(.codex)) 4 else 3];
            overlay.showMenu(w.ns, s.content, .{ .x = c.r.x, .y = c.r.y + c.r.h + 2 }, items, null, menuPicked);
        },
        .date => {
            const items = [_]overlay.Item{
                .{ .title = "Any date", .tag = T_DATE, .checked = s.date == .any },
                .{ .title = "Today", .tag = T_DATE + 1, .checked = s.date == .today },
                .{ .title = "7 days", .tag = T_DATE + 2, .checked = s.date == .week },
                .{ .title = "30 days", .tag = T_DATE + 3, .checked = s.date == .month },
            };
            overlay.showMenu(w.ns, s.content, .{ .x = c.r.x, .y = c.r.y + c.r.h + 2 }, &items, null, menuPicked);
        },
        .sort => {
            const items = [_]overlay.Item{
                .{ .title = "Last updated", .tag = T_SORT, .checked = s.sort == .updated },
                .{ .title = "Created", .tag = T_SORT + 1, .checked = s.sort == .created },
                .{ .title = "Title", .tag = T_SORT + 2, .checked = s.sort == .title },
                .{ .title = "Starred first", .tag = T_SORT + 3, .checked = s.sort == .starred },
            };
            overlay.showMenu(w.ns, s.content, .{ .x = c.r.x, .y = c.r.y + c.r.h + 2 }, &items, null, menuPicked);
        },
    }
}

fn menuPicked(_: ?*anyopaque, tag: i64) void {
    const s = ui orelse return;
    const w = window.byUid(s.uid) orelse return;
    if (tag >= T_ROW) return rowMenuPicked(s, w, tag - T_ROW);
    if (tag >= T_SORT) {
        s.sort = @fromBackingInt(@intCast(@as(u2, @intCast(tag - T_SORT))));
    } else if (tag >= T_DATE) {
        s.date = @fromBackingInt(@intCast(@as(u2, @intCast(tag - T_DATE))));
    } else s.provider = if (tag == T_AGENT) null else if (tag == T_AGENT + 1) .claude else if (tag == T_AGENT + 3) .codex else .kiro;
    refresh(s);
    // The menu took the keyboard; give it back to the panel.
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{(if (s.modal) s.content else s.search).value});
}

fn rightMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const p = pointOf(self, ev);
    const row = rowAtPoint(s, p) orelse return;
    s.lit = row;
    const sm = manager.sessions()[s.visible[row]];
    const starred = manager.storePtr().isStarred(sm.provider, sm.id);
    const items = [_]overlay.Item{
        .{ .title = "Open", .tag = T_ROW },
        .{ .title = "Rename…", .tag = T_ROW + 1 },
        .{ .title = if (starred) "Unmark important" else "Mark important", .tag = T_ROW + 2 },
        .{ .title = if (s.view == .archived) "Unarchive" else "Archive", .tag = T_ROW + 3 },
    };
    overlay.showMenu(w.ns, s.content, p, &items, null, menuPicked);
}

fn rowMenuPicked(s: *Ui, w: *Win, k: i64) void {
    const row = s.lit orelse return;
    if (row >= s.visible.len) return;
    const sm = manager.sessions()[s.visible[row]];
    switch (k) {
        0 => {
            overlay.closePopover(w.ns);
            openRow(w, sm);
        },
        1 => beginRename(s, row),
        2 => {
            manager.toggleStar(sm);
            refresh(s);
        },
        3 => {
            _ = manager.setArchived(sm, s.view != .archived);
            refresh(s);
        },
        else => {},
    }
}

// Rename in place

/// Ends the +1 of `makeField` for a rename field. Deferred to the next main-loop turn: `endRename` runs inside the field's
/// own `controlTextDidEndEditing:`, and the superview's reference is gone by then, so a release on the spot could free the
/// field under its own callback. A field a popover still holds in its view tree stays alive through that reference.
fn releaseLater(f: objc.Object) void {
    u.onMainAfter(0, f.value, releaseField);
}

fn releaseField(ctx: ?*anyopaque) callconv(.c) void {
    objc.Object.fromId(ctx).msgSend(void, "release", .{});
}

fn beginRename(s: *Ui, row: usize) void {
    const w = window.byUid(s.uid) orelse return;
    if (row >= s.visible.len) return;
    const sm = manager.sessions()[s.visible[row]];
    if (s.rename) |old| {
        old.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        old.msgSend(void, "removeFromSuperview", .{});
        releaseLater(old);
    }
    const g = listGeom(s);
    const y = hl.rowTop(lineOf(s, row), g, s.scroll, hl.rowH(s.modal));
    const x: f64 = hl.titleX(s.modal) - 3;
    const f = makeField(.{ .x = x, .y = y + look.history.row_pad_v - 2, .w = listW(s) - x - 90, .h = hl.titleLineH() + 4 }, "Name", history.displayTitle(manager.storePtr(), sm));
    f.msgSend(void, "setDrawsBackground:", .{true});
    f.msgSend(void, "setBackgroundColor:", .{draw.col(pal().background, 1).value});
    s.content.msgSend(void, "addSubview:", .{f.value});
    s.rename = f;
    s.rename_row = row;
    s.rename_cancel = false;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{f.value});
    w.ns.getProperty(objc.Object, "firstResponder").msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Return saves, Escape cancels, losing focus saves; only the first of these counts.
fn endRename(s: *Ui, commit: bool) void {
    const f = s.rename orelse return;
    const row = s.rename_row orelse return;
    s.rename = null;
    s.rename_row = null;
    const text = u.utf8(f.msgSend(objc.Object, "stringValue", .{}));
    var buf: [history.max_title + 1]u8 = undefined;
    const n = @min(text.len, buf.len);
    @memcpy(buf[0..n], text[0..n]);
    f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    f.msgSend(void, "removeFromSuperview", .{});
    releaseLater(f);
    if (commit and row < s.visible.len) manager.rename(manager.sessions()[s.visible[row]], buf[0..n]);
    if (window.byUid(s.uid)) |w| _ = w.ns.msgSend(bool, "makeFirstResponder:", .{(if (s.modal) s.content else s.search).value});
    refresh(s);
}

// Text field events: the search field and the rename field

fn textChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = ui orelse return;
    const obj = u.obj(note).getProperty(u.Id, "object");
    if (obj != s.search.value) return;
    const t = u.utf8(s.search.msgSend(objc.Object, "stringValue", .{}));
    const n = @min(t.len, s.query.len);
    @memcpy(s.query[0..n], t[0..n]);
    s.qlen = n;
    s.lit = null;
    s.scroll = 0;
    refresh(s);
}

fn textEnded(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = ui orelse return;
    const obj = u.obj(note).getProperty(u.Id, "object");
    if (s.rename != null and obj == s.rename.?.value) endRename(s, !s.rename_cancel);
}

fn doCommand(_: u.Id, _: u.Sel, control_: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const s = ui orelse return false;
    const w = window.byUid(s.uid) orelse return false;
    const name = std.mem.span(u.objc.c.sel_getName(sel));
    const is_rename = s.rename != null and control_ == s.rename.?.value;
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        if (is_rename) {
            s.rename_cancel = true;
            endRename(s, false);
        } else overlay.closePopover(w.ns);
        return true;
    }
    if (is_rename) {
        if (std.mem.eql(u8, name, "insertNewline:")) {
            endRename(s, true);
            return true;
        }
        return false;
    }
    if (std.mem.eql(u8, name, "moveDown:")) return moveLit(s, 1);
    if (std.mem.eql(u8, name, "moveUp:")) return moveLit(s, -1);
    if (std.mem.eql(u8, name, "insertNewline:")) {
        openLit(s, w);
        return true;
    }
    return false;
}

/// Down and Up move the lit row and stop at the ends; the first row is already lit until either moves.
fn moveLit(s: *Ui, d: i32) bool {
    if (s.visible.len == 0) return true;
    const cur: i64 = if (s.lit) |l| @intCast(l) else if (d > 0) -1 else @as(i64, @intCast(s.visible.len));
    const next = std.math.clamp(cur + d, 0, @as(i64, @intCast(s.visible.len)) - 1);
    s.lit = @intCast(next);
    // The pane follows the keyboard row again (Enter and the pane's Resume then open the same chat).
    s.pin = null;
    // The pointer row would otherwise stay highlighted beside the lit row, with hover buttons for a different chat.
    s.hover = null;
    s.hover_group = null;
    s.scroll = hl.scrollTo(lineOf(s, s.lit.?), listGeom(s), s.scroll, hl.rowH(s.modal));
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

fn openLit(s: *Ui, w: *Win) void {
    const i = s.lit orelse (if (s.visible.len > 0) @as(usize, 0) else return);
    const sm = manager.sessions()[s.visible[i]];
    overlay.closePopover(w.ns);
    openRow(w, sm);
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const code = u.obj(ev).getProperty(u16, "keyCode");
    const flags = u.obj(ev).getProperty(u64, "modifierFlags");
    const cmd = flags & (1 << 20) != 0;
    switch (code) {
        53 => overlay.closePopover(w.ns),
        125 => _ = moveLit(s, 1),
        126 => _ = moveLit(s, -1),
        36, 76 => openLit(s, w),
        49 => if (s.modal) if (s.lit) |l| {
            s.sel.toggle(manager.sessions()[s.visible[l]]) catch {};
            s.anchor = l;
            s.content.msgSend(void, "setNeedsDisplay:", .{true});
        },
        51, 117 => if (s.modal and s.sel.count() > 0) askDelete(s, w),
        0 => if (cmd and s.modal) {
            s.sel.selectAll(manager.sessions(), s.visible) catch {};
            s.content.msgSend(void, "setNeedsDisplay:", .{true});
        } else typeToSearch(s, w, ev),
        3 => if (cmd) {
            _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.search.value});
        } else typeToSearch(s, w, ev),
        else => typeToSearch(s, w, ev),
    }
}

/// A letter typed while the list has the keyboard goes to the search field.
fn typeToSearch(s: *Ui, w: *Win, ev: u.Id) void {
    const chars = u.obj(ev).msgSend(u.Id, "characters", .{});
    if (chars == null) return;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.search.value});
    const cur = u.utf8(s.search.msgSend(objc.Object, "stringValue", .{}));
    var buf: [256]u8 = undefined;
    const add = u.utf8(u.obj(chars));
    if (add.len == 0 or add[0] < 0x20) return;
    const text = std.fmt.bufPrint(&buf, "{s}{s}", .{ cur, add }) catch return;
    s.search.msgSend(void, "setStringValue:", .{u.strn(text).value});
    const n = @min(text.len, s.query.len);
    @memcpy(s.query[0..n], text[0..n]);
    s.qlen = n;
    refresh(s);
}

// The modal's selection bar and delete flow

fn selectClick(s: *Ui, w: *Win, which: usize) void {
    const sums = manager.sessions();
    const need = which != 0;
    if (need and s.sel.count() == 0) return;
    switch (which) {
        0 => {
            if (s.sel.allSelected(sums, s.visible)) s.sel.deselectVisible(sums, s.visible) else s.sel.selectAll(sums, s.visible) catch {};
        },
        1 => _ = manager.bulk(&s.sel, .star),
        2 => _ = manager.bulk(&s.sel, .unstar),
        3 => {
            var title: [48]u8 = undefined;
            const t = std.fmt.bufPrint(&title, "Rename {d} chats", .{s.sel.count()}) catch "Rename chats";
            return overlay.prompt(w.ns, t, "Use {title} for the old name and {n} for the number, or type a prefix.", "{title}", null, renameDone);
        },
        4 => {
            const r = manager.bulk(&s.sel, if (s.view == .live) .archive else if (s.view == .archived) .restore else .undelete);
            setNote(s, r);
            s.sel.clear();
        },
        5 => return askDelete(s, w),
        else => {},
    }
    refresh(s);
}

fn setNote(s: *Ui, r: history.BulkResult) void {
    s.note_len = 0;
    if (r.skipped_running > 0) {
        const t = std.fmt.bufPrint(&s.note, "{d} running chats were skipped.", .{r.skipped_running}) catch "";
        s.note_len = t.len;
    }
}

fn renameDone(_: ?*anyopaque, text: ?[]const u8) void {
    const s = ui orelse return;
    const pattern = text orelse return;
    if (std.mem.trim(u8, pattern, " ").len == 0) return;
    _ = manager.bulkRename(&s.sel, s.visible, pattern);
    s.sel.clear();
    refresh(s);
}

fn askDelete(s: *Ui, w: *Win) void {
    if (s.sel.count() == 0) return;
    var tb: [64]u8 = undefined;
    const n = s.sel.count();
    const title = std.fmt.bufPrint(&tb, "Delete {d} {s} from History?", .{ n, if (n == 1) "chat" else "chats" }) catch "Delete from History?";
    overlay.dialog(w.ns, .{
        .title = title,
        .body = "Only MeowTerm's entries are removed. The agents' own session files are not touched, so the chats can still be resumed from the CLI. A deleted chat can be restored from the Deleted filter.",
        .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Also delete agent files…" }, .{ .label = "Delete entries", .role = .danger } },
    }, null, deleteStep1);
}

fn deleteStep1(_: ?*anyopaque, button: usize, _: []const u8) void {
    const s = ui orelse return;
    const w = window.byUid(s.uid) orelse return;
    if (button == 2) return finishDelete(s, false);
    if (button != 1) return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const found = manager.agentFilesOf(a, &s.sel);
    const home = fsutil.home();
    var shown: std.ArrayList([]const u8) = .empty;
    for (found) |p| shown.append(a, if (std.mem.startsWith(u8, p, home)) (std.fmt.allocPrint(a, "~{s}", .{p[home.len..]}) catch p) else p) catch {};
    var bb: [160]u8 = undefined;
    const body = if (found.len == 0) "No session files were found on disk for the selected chats." else std.fmt.bufPrint(&bb, "These {d} {s} to the Trash. The chats can no longer be resumed from the CLI.", .{ found.len, if (found.len == 1) "item moves" else "items move" }) catch "";
    var buttons: [3]overlay.Button = .{ .{ .label = "Cancel" }, .{ .label = "Delete entries only" }, .{ .label = "Move files to Trash and delete", .role = .danger } };
    overlay.dialog(w.ns, .{
        .title = "Delete the agents' own files too?",
        .body = body,
        .list = shown.items,
        .buttons = if (found.len == 0) buttons[0..2] else buttons[0..3],
    }, null, deleteStep2);
}

fn deleteStep2(_: ?*anyopaque, button: usize, _: []const u8) void {
    const s = ui orelse return;
    if (button == 1) return finishDelete(s, false);
    if (button == 2) finishDelete(s, true);
}

fn finishDelete(s: *Ui, with_files: bool) void {
    if (with_files) {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        _ = manager.trashFiles(manager.agentFilesOf(arena.allocator(), &s.sel));
    }
    const r = manager.bulk(&s.sel, .delete);
    setNote(s, r);
    s.sel.clear();
    refresh(s);
}

/// Copy resume command / Open (Resume) in the detail strip or pane.
fn detailClick(s: *Ui, w: *Win, p: u.Point) bool {
    const sm = detailSel(s) orelse return false;
    const x = s.size.w - paneW(s) - hl.pad() / 2;
    const y = hl.detailButtonsY(paneTop(s));
    if (detailAcctOn(sm)) {
        const r = detailAcctRect(x, y, paneW(s));
        if (p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h) {
            acctMenu(s, w, s.content, p, sm);
            return true;
        }
    }
    if (p.y < y or p.y > y + 24) return false;
    if (p.x >= x and p.x < x + 144) {
        const text = control.copyResume(gpa, sm.provider, sm.folder, sm.id, manager.loginDirOf(sm.account)) catch return true;
        defer gpa.free(text);
        manager.copyText(text);
        return true;
    }
    if (p.x >= x + 150 and p.x < x + 210) {
        overlay.closePopover(w.ns);
        openRow(w, sm);
        return true;
    }
    return false;
}
