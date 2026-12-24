//! History: every past chat of the agents, in a popover under its button. One control row (search, agent filter, one menu), the
//! chats under their folders with one time each, and a pane with the selected chat's first prompt and Resume. Stars, names and
//! flags live in MeowTerm's own store (model/history.zig); the CLIs' session files are only read. Cmd-click and Shift-click
//! select several chats, and the menus then act on all of them.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const poprow = @import("poprow.zig");
const hl = @import("history_layout.zig");
const history = @import("../model/history.zig");
const hv = @import("../model/historyview.zig");
const tabtip = @import("../model/tabtip.zig");
const manager = @import("../agent/manager.zig");
const control = @import("../agent/control.zig");
const chatsearch = @import("../agent/chatsearch.zig");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const a11y = @import("a11y.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const H = look.history;
const P = look.pop;

fn z(v: f64) f64 {
    return look.z(v);
}

var view_class: ?objc.Class = null;
var delegate: ?objc.Object = null;

const Ui = struct {
    uid: u64,
    content: objc.Object,
    search: objc.Object,
    rename: ?objc.Object = null,
    /// The chat being renamed, and the one a row menu is open for (`keyOfChat`): rows move when an agent's list arrives.
    rename_key: u64 = 0,
    menu_key: u64 = 0,
    control_n: usize = 0,
    rename_cancel: bool = false,
    query: [200]u8 = undefined,
    qlen: usize = 0,
    provider: ?history.Provider = null,
    /// The Claude login the list is narrowed to (0 the main one), or null for every login.
    account: ?u8 = null,
    starred_only: bool = false,
    view: history.View = .live,
    date: history.DateRange = .any,
    sort: history.Sort = .updated,
    scope_all: bool = false,
    /// Set once the list has switched itself to all folders because this folder had no chats.
    widened: bool = false,
    /// The sessions of the open sections, section by section (a slice of `grouped.order`).
    visible: []usize = &.{},
    grouped: history.Grouped = .{ .order = &.{}, .groups = &.{}, .lines = &.{} },
    /// What each part of the agent filter would list.
    counts: history.Counts = .{},
    /// Several chats picked with Cmd or Shift; empty while one row is selected.
    sel: history.Selection,
    /// The selected row, an index into `visible`, and its chat, which it stays on when the list changes.
    lit: ?usize = null,
    lit_key: u64 = 0,
    hover: ?usize = null,
    /// The control the keyboard is on; null while the search field has it.
    focus: ?usize = null,
    scroll: f64 = 0,
    anchor: ?usize = null,
    size: u.Size = .{ .w = 0, .h = 0 },
    note: [160]u8 = undefined,
    note_len: usize = 0,
    /// What the running search inside chats was started for (query, filters and the chats it reads).
    search_sig: u64 = 0,
};

var ui: ?*Ui = null;

// Opening and closing

/// History is open in `w` (its button keeps its hover look then).
pub fn isOpen(w: *Win) bool {
    const s = ui orelse return false;
    return s.uid == w.uid and overlay.popoverOpen(w.ns);
}

pub fn toggle(w: *Win) void {
    if (overlay.popoverOpen(w.ns)) return overlay.closePopover(w.ns);
    open(w);
}

/// Opens History on one agent's chats (the launch strip's "Pick from History"), for this folder.
pub fn openFor(w: *Win, p: history.Provider) void {
    if (!isOpen(w)) open(w);
    const s = ui orelse return;
    s.provider = p;
    s.scope_all = w.model.folder == null;
    refresh(s);
}

fn ensureClasses() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTHistoryView", "mt_ptr", .{
        .{ "isFlipped", yes },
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
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("hist:", axPress);
    delegate = u.defineClass("NSObject", "MTHistoryDelegate", null, .{
        .{ "controlTextDidChange:", textChanged },
        .{ "controlTextDidEndEditing:", textEnded },
        .{ "control:textView:doCommandBySelector:", doCommand },
    }, null).msgSend(objc.Object, "new", .{});
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn makeField(frame: u.Rect, name: []const u8, text: []const u8, size: f64) objc.Object {
    const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    f.msgSend(void, "setStringValue:", .{u.strn(text).value});
    f.msgSend(void, "setAccessibilityLabel:", .{u.strn(name).value});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(size)}).value});
    f.msgSend(void, "setTextColor:", .{draw.col(window.palette.text, 1).value});
    draw.placeholder(f, name, window.palette);
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setDelegate:", .{delegate.?.value});
    return f;
}

fn open(w: *Win) void {
    ensureClasses();
    const h = overlay.hostFor(w.ns) orelse return;
    // The state is one static: a panel still open, here or in another window, closes first, and its close callback frees it.
    if (ui) |old| if (window.byUid(old.uid)) |ow| overlay.closePopover(ow.ns);
    overlay.closePopover(w.ns);
    if (ui) |old| freeUi(old);
    const s = gpa.create(Ui) catch return;
    const c = &runtime.settings;
    s.* = .{ .uid = w.uid, .content = undefined, .search = undefined, .sel = history.Selection.init(gpa) };
    s.sort = switch (c.history_sort) {
        .updated => .updated,
        .created => .created,
        .title => .title,
        .starred => .starred,
    };
    s.scope_all = c.history_scope == .all or w.model.folder == null;
    const hb = overlay.hostBounds(h);
    const top = poprow.titleAnchor(hb.w, .history);
    const r = poprow.under(top, z(H.w), @max(z(200), @min(z(H.h), hb.h - top.y - top.h - z(16))), hb);
    s.size = .{ .w = r.w, .h = r.h };
    s.content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = r.w, .h = r.h }});
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    overlay.registerUndoableTooltip(s.content, headingTip);
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), s.content.value, @as(?*anyopaque, null) });
    s.content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    s.search = makeField(.{ .x = 0, .y = 0, .w = 100, .h = 20 }, "Search chats", "", look.font.label);
    s.content.msgSend(void, "addSubview:", .{s.search.value});
    ui = s;
    manager.on_history = onHistory;
    chatsearch.on_done = onHistory;
    manager.refreshListing();
    recompute(s);
    widenIfEmpty(s);
    placeSearch(s);
    if (!overlay.showPopover(w.ns, s.content, r, false, s, closed)) return freeUi(s);
    overlay.setOpener(w.ns, top);
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.search.value});
    say(s, true);
}

/// The context is the state this popover was opened with; `open` closes one of another window first, so it is `ui`.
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

/// An agent's list arrived, or the search inside chats is done.
fn onHistory() void {
    const s = ui orelse return;
    recompute(s);
    widenIfEmpty(s);
    placeSearch(s);
    redraw(s);
}

fn redraw(s: *Ui) void {
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

// The list

/// Whether the text of chats is searched too: the setting, and a query long enough to mean something.
fn contentSearchOn(s: *const Ui) bool {
    return runtime.settings.history_search_content and needleOf(s).len >= chatsearch.min_needle;
}

fn needleOf(s: *const Ui) []const u8 {
    return std.mem.trim(u8, s.query[0..s.qlen], " \t");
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
    const needle = needleOf(s);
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

// Folded sections: one key per line in history-folded.txt.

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
    refresh(s);
}

fn keyOfChat(sm: history.Summary) u64 {
    return std.hash.Wyhash.hash(@backingInt(sm.provider), sm.id);
}

/// The row of a chat now, or null when the list no longer has it.
fn rowOfKey(s: *const Ui, key: u64) ?usize {
    const sums = manager.sessions();
    return for (s.visible, 0..) |si, i| {
        if (keyOfChat(sums[si]) == key) break i;
    } else null;
}

fn recompute(s: *Ui) void {
    loadFolded();
    const w = window.byUid(s.uid) orelse return;
    const sums = manager.sessions();
    const q = query(s, w);
    const next = history.filter(gpa, manager.storePtr(), sums, q) catch return;
    defer gpa.free(next);
    // While a search runs every section is open, so a match is never hidden in a folded one.
    const grouped = history.groupSessions(gpa, sums, next, needleOf(s).len > 0, folderExists, isFolded) catch return;
    s.grouped.deinit(gpa);
    s.grouped = grouped;
    s.visible = grouped.order;
    s.counts = history.chipCounts(manager.storePtr(), sums, q);
    s.hover = null;
    s.anchor = null;
    s.sel.prune(sums, next);
    // The selection stays on its chat; when that chat left the list the first one takes it.
    setLit(s, rowOfKey(s, s.lit_key) orelse if (s.visible.len > 0) @as(usize, 0) else null);
    s.scroll = std.math.clamp(s.scroll, 0, hl.maxScroll(s.grouped.lines, viewH(s)));
    // A Retry line or an agent that came or went shifts the controls the Tab key counts.
    var cs: [max_controls]Control = undefined;
    const n = controls(s, &cs);
    // Only the list itself hands the keyboard back: a rename, a menu or a dialog keeps it.
    if (n != s.control_n and s.focus != null) {
        const holder = w.ns.getProperty(objc.Object, "firstResponder").value;
        if (holder == s.content.value) toField(s) else s.focus = null;
    }
    s.control_n = n;
    placeRename(s);
    syncSearch(s, w);
}

fn setLit(s: *Ui, row: ?usize) void {
    s.lit = row;
    if (chat(s)) |sm| s.lit_key = keyOfChat(sm);
}

/// The selected chat.
fn chat(s: *const Ui) ?history.Summary {
    const i = s.lit orelse return null;
    if (i >= s.visible.len) return null;
    return manager.sessions()[s.visible[i]];
}

fn refresh(s: *Ui) void {
    recompute(s);
    placeSearch(s);
    redraw(s);
}

// Places

fn listTop(s: *const Ui) f64 {
    return hl.controlsH() + 1 + z(2) + @as(f64, @floatFromInt(strips(s).n)) * (z(H.strip_h) + z(8));
}

fn viewH(s: *const Ui) f64 {
    return @max(0, s.size.h - listTop(s) - z(P.list_pad));
}

fn lineRect(s: *const Ui, i: usize) u.Rect {
    const l = s.grouped.lines[i];
    return .{ .x = z(P.list_pad), .y = listTop(s) + hl.lineTop(s.grouped.lines, i) - s.scroll, .w = hl.listW(s.size.w) - 2 * z(P.list_pad), .h = hl.lineH(l) };
}

fn searchRect(s: *const Ui) u.Rect {
    var cs: [max_controls]Control = undefined;
    _ = controls(s, &cs);
    const x = z(P.row_pad);
    return .{ .x = x, .y = (hl.controlsH() - z(H.control)) / 2, .w = cs[0].r.x - z(H_seg_inset) - z(8) - x, .h = z(H.control) };
}

fn placeSearch(s: *Ui) void {
    const r = searchRect(s);
    const fh = z(look.font.label) + 5;
    s.search.msgSend(void, "setFrame:", .{u.Rect{ .x = r.x + z(28), .y = r.y + (r.h - fh) / 2, .w = @max(40, r.w - z(34)), .h = fh }});
    var b: [120]u8 = undefined;
    const w = window.byUid(s.uid) orelse return;
    const folder = if (s.scope_all) "" else std.fs.path.basename(w.model.folder orelse "");
    draw.placeholder(s.search, hv.searchHint(&b, s.counts.all, switch (s.view) {
        .live => if (s.starred_only) "starred" else "",
        .archived => "archived",
        .deleted => "deleted",
    }, folder), window.palette);
}

/// The lines over the list: an agent that did not answer, a history file that was reset, chats a bulk change skipped.
const Strips = struct { n: usize = 0, late: [4]?history.Provider = @splat(null), reset: usize = 0, note: usize = 0 };

fn strips(s: *const Ui) Strips {
    var out = Strips{};
    for (shown(s).slice()) |p| if (manager.listFailed(p)) {
        out.late[out.n] = p;
        out.n += 1;
    };
    if (manager.reset_notice) {
        out.n += 1;
        out.reset = out.n;
    }
    if (s.note_len > 0) {
        out.n += 1;
        out.note = out.n;
    }
    return out;
}

const Shown = struct {
    p: [3]history.Provider = undefined,
    n: usize = 0,
    fn slice(self: *const Shown) []const history.Provider {
        return self.p[0..self.n];
    }
};

/// The agents of the filter: the ones switched on, and one that is off but still has chats.
fn shown(s: *const Ui) Shown {
    var out = Shown{};
    for ([_]history.Provider{ .claude, .kiro, .codex }) |p| if (manager.enabled(p) or s.counts.by_provider[@backingInt(p)] > 0) {
        out.p[out.n] = p;
        out.n += 1;
    };
    return out;
}

// Controls: everything but the rows that takes a click, Tab and VoiceOver

const H_seg_inset: f64 = 2;

const Kind = enum { all, agent, menu, retry, empty, @"resume", copy, bulk_archive, bulk_delete };
const Control = struct { kind: Kind, r: u.Rect, label: [48]u8 = undefined, len: usize = 0, on: bool = false, provider: history.Provider = .claude };
const max_controls = 16;

fn named(c: Control, words: []const u8) Control {
    var out = c;
    out.len = @min(words.len, out.label.len);
    @memcpy(out.label[0..out.len], words[0..out.len]);
    return out;
}

/// The control row first (its first entry is the left part of the agent filter), then what the list and the pane hold.
fn controls(s: *const Ui, out: *[max_controls]Control) usize {
    var n: usize = 0;
    const cy = hl.controlsH() / 2;
    const dots = u.Rect{ .x = s.size.w - z(P.row_pad) - z(H.control), .y = cy - z(H.control) / 2, .w = z(H.control), .h = z(H.control) };
    const agents_on = shown(s);
    out[0] = named(.{ .kind = .all, .r = undefined, .on = s.provider == null }, "All");
    n = 1;
    for (agents_on.slice()) |p| {
        var lb: [32]u8 = undefined;
        out[n] = named(.{ .kind = .agent, .r = undefined, .on = s.provider == p, .provider = p }, std.fmt.bufPrint(&lb, "{s} {d}", .{ control.providerName(p), s.counts.by_provider[@backingInt(p)] }) catch control.providerName(p));
        n += 1;
    }
    var widths: [4]f64 = undefined;
    for (out[0..n], 0..) |c, i| widths[i] = @ceil(draw.textWidth(c.label[0..c.len], z(look.font.label), .semibold)) + 2 * z(H.seg_pad);
    var rects: [4]hl.Rect = undefined;
    _ = hl.segments(&rects, widths[0..n], dots.x - z(8), cy, z(H.seg_h), z(H_seg_inset));
    for (out[0..n], rects[0..n]) |*c, r| c.r = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
    out[n] = named(.{ .kind = .menu, .r = dots }, "Sort, scope, archived");
    n += 1;
    const lw = hl.listW(s.size.w);
    for (strips(s).late, 0..) |late, i| if (late) |p| {
        const r = stripRect(s, i);
        const bw = draw.textWidth("Retry", z(look.font.label), .regular) + 2 * z(8);
        out[n] = named(.{ .kind = .retry, .provider = p, .r = .{ .x = r.x + r.w - z(10) - bw, .y = r.y + (r.h - z(24)) / 2, .w = bw, .h = z(24) } }, "Retry");
        n += 1;
    };
    if (s.grouped.lines.len == 0) if (emptyAction(s)) |words| {
        const bw = buttonW(words);
        out[n] = named(.{ .kind = .empty, .r = .{ .x = (lw - bw) / 2, .y = listTop(s) + z(120), .w = bw, .h = z(H.control) } }, words);
        n += 1;
    };
    if (hl.hasPane(s.size.w) and chat(s) != null) {
        const many = s.sel.count() > 1;
        const x = lw + z(H.pane_pad);
        const w = s.size.w - x - z(H.pane_pad);
        const y = s.size.h - z(H.pane_pad) - 2 * z(H.control) - z(P.gap);
        out[n] = named(.{ .kind = if (many) .bulk_archive else .@"resume", .r = .{ .x = x, .y = y, .w = w, .h = z(H.control) } }, if (!many) "Resume" else if (s.view == .live) "Archive" else "Restore");
        out[n + 1] = named(.{ .kind = if (many) .bulk_delete else .copy, .r = .{ .x = x, .y = y + z(H.control) + z(P.gap), .w = w, .h = z(H.control) } }, if (many) "Delete\u{2026}" else "Copy resume command");
        n += 2;
    }
    return n;
}

fn buttonW(words: []const u8) f64 {
    return @ceil(draw.textWidth(words, z(look.font.label), .semibold)) + 2 * z(look.dialog.button_pad);
}

fn stripRect(s: *const Ui, i: usize) u.Rect {
    return .{ .x = z(12), .y = hl.controlsH() + 1 + z(8) + @as(f64, @floatFromInt(i)) * (z(H.strip_h) + z(8)), .w = hl.listW(s.size.w) - z(24), .h = z(H.strip_h) };
}

fn agentReady() bool {
    for ([_]history.Provider{ .claude, .kiro, .codex }) |p| if (manager.enabled(p) and manager.installed(p)) return true;
    return false;
}

fn emptyCause(s: *const Ui) history.EmptyCause {
    const filtered = s.qlen > 0 or s.provider != null or s.account != null or s.starred_only or s.date != .any;
    return history.emptyCause(manager.listingBusy() and manager.sessions().len == 0, s.view, filtered, agentReady());
}

/// The one button of an empty list, null when there is nothing to offer.
fn emptyAction(s: *const Ui) ?[]const u8 {
    return switch (emptyCause(s)) {
        .filtered => "Clear search and filters",
        .no_agent => "Agents settings",
        .nothing => if (manager.enabled(.claude) and manager.installed(.claude)) "Start Claude" else if (manager.enabled(.kiro) and manager.installed(.kiro)) "Start Kiro" else "Start Codex",
        .loading, .archived, .deleted => null,
    };
}

fn use(s: *Ui, c: Control) void {
    const w = window.byUid(s.uid) orelse return;
    switch (c.kind) {
        .all, .agent => {
            s.provider = if (c.kind == .all) null else c.provider;
            s.account = null;
            s.scroll = 0;
            refresh(s);
        },
        .menu => optionsMenu(s, w, c.r),
        .retry => {
            manager.retryList(c.provider);
            refresh(s);
        },
        .empty => switch (emptyCause(s)) {
            .filtered => {
                s.provider = null;
                s.account = null;
                s.starred_only = false;
                s.date = .any;
                s.qlen = 0;
                s.search.msgSend(void, "setStringValue:", .{u.str("").value});
                refresh(s);
            },
            .nothing => {
                overlay.closePopover(w.ns);
                manager.launch(w, if (std.mem.endsWith(u8, c.label[0..c.len], "Claude")) .claude else if (std.mem.endsWith(u8, c.label[0..c.len], "Kiro")) .kiro else .codex);
            },
            else => {
                overlay.closePopover(w.ns);
                @import("settings.zig").show(.agents);
            },
        },
        .@"resume" => resumeChat(s),
        .copy => copyCommand(s),
        .bulk_archive => bulk(s, if (s.view == .live) .archive else if (s.view == .archived) .restore else .undelete),
        .bulk_delete => askDelete(s, w),
    }
}

fn resumeChat(s: *Ui) void {
    const w = window.byUid(s.uid) orelse return;
    const sm = chat(s) orelse return;
    // The listing keeps `sm`'s strings; closing only frees this popover.
    overlay.closePopover(w.ns);
    if (manager.storePtr().get(sm.provider, sm.id)) |m| if (m.archived) {
        _ = manager.setArchived(sm, false);
    };
    manager.openSession(w, sm);
}

fn copyCommand(s: *Ui) void {
    const sm = chat(s) orelse return;
    const text = control.copyResume(gpa, sm.provider, sm.folder, sm.id, manager.loginDirOf(sm.account)) catch return;
    defer gpa.free(text);
    manager.copyText(text);
    if (window.byUid(s.uid)) |w| a11y.announce(w.ns, "Copied", true);
}

// Menus

const T_SORT: i64 = 100;
const T_DATE: i64 = 200;
const T_FILTER_LOGIN: i64 = 300;
const T_OPEN_LOGIN: i64 = 400;
const Tag = enum(i64) { scope = 1, starred, archived, deleted, all, none, star, unstar, rename_many, archive_many, delete_many, open, rename, star_one, archive, copy, copy_id, folder, delete };

fn tagOf(t: Tag) i64 {
    return @backingInt(t);
}

fn optionsMenu(s: *Ui, w: *Win, r: u.Rect) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var items: std.ArrayList(overlay.Item) = .empty;
    fillOptions(s, w, a, &items) catch return;
    s.menu_key = if (s.sel.count() > 1) 0 else if (chat(s)) |sm| keyOfChat(sm) else 0;
    overlay.showMenuBelow(w.ns, s.content, r, true, items.items, null, menuPicked);
}

fn fillOptions(s: *Ui, w: *Win, a: std.mem.Allocator, items: *std.ArrayList(overlay.Item)) !void {
    const many = s.sel.count();
    if (many > 1) {
        try items.append(a, .{ .header = true, .title = try std.fmt.allocPrint(a, "{d} chats selected", .{many}) });
        try items.appendSlice(a, try manyItems(s, a));
        try items.append(a, .{ .rule = true });
    } else if (chat(s)) |sm| {
        try items.append(a, .{ .title = "This chat", .children = try chatItems(s, a, sm) });
        try items.append(a, .{ .rule = true });
    }
    try items.append(a, .{ .header = true, .title = "Sort by" });
    for ([_][]const u8{ "Last updated", "Created", "Title", "Starred first" }, 0..) |t, i| try items.append(a, .{ .title = t, .tag = T_SORT + @as(i64, @intCast(i)), .checked = @backingInt(s.sort) == i });
    try items.append(a, .{ .rule = true });
    try items.append(a, .{ .header = true, .title = "Show" });
    if (w.model.folder) |f| try items.append(a, .{ .title = try std.fmt.allocPrint(a, "Only chats in {s}", .{std.fs.path.basename(f)}), .tag = tagOf(.scope), .checked = !s.scope_all });
    try items.append(a, .{ .title = "Starred only", .tag = tagOf(.starred), .checked = s.starred_only });
    const n_arch = history.archivedCount(manager.storePtr(), manager.sessions(), query(s, w));
    try items.append(a, .{ .title = "Archived chats", .tag = tagOf(.archived), .checked = s.view == .archived, .key = if (n_arch > 0) try std.fmt.allocPrint(a, "{d}", .{n_arch}) else "" });
    try items.append(a, .{ .title = "Deleted chats", .tag = tagOf(.deleted), .checked = s.view == .deleted });
    const dates = try a.alloc(overlay.Item, 4);
    for (dates, [_][]const u8{ "Any date", "Today", "7 days", "30 days" }, 0..) |*d, t, i| d.* = .{ .title = t, .tag = T_DATE + @as(i64, @intCast(i)), .checked = @backingInt(s.date) == i };
    try items.append(a, .{ .title = "Date", .children = dates });
    const logins = manager.loginCount();
    if (logins > 0) {
        const ls = try a.alloc(overlay.Item, @as(usize, logins) + 2);
        ls[0] = .{ .title = "Any login", .tag = T_FILTER_LOGIN, .checked = s.account == null };
        for (ls[1..], 0..) |*l, i| l.* = .{ .title = if (i == 0) "Your own login" else manager.accountLabelOfSlot(@intCast(i)) orelse "Login", .tag = T_FILTER_LOGIN + 1 + @as(i64, @intCast(i)), .checked = s.account != null and s.account.? == i };
        try items.append(a, .{ .title = "Claude login", .children = ls });
    }
    try items.append(a, .{ .rule = true });
    try items.append(a, if (many > 1) .{ .title = "Select none", .tag = tagOf(.none) } else .{ .title = "Select all", .tag = tagOf(.all), .enabled = s.visible.len > 1 });
}

fn manyItems(s: *Ui, a: std.mem.Allocator) ![]const overlay.Item {
    const live = s.view == .live;
    return a.dupe(overlay.Item, &.{
        .{ .title = "Star", .glyph = "star", .tag = tagOf(.star) },
        .{ .title = "Unstar", .glyph = "star.slash", .tag = tagOf(.unstar) },
        .{ .title = "Rename\u{2026}", .glyph = "pencil", .tag = tagOf(.rename_many) },
        .{ .title = if (live) "Archive" else "Restore", .glyph = if (live) "archivebox" else "arrow.uturn.backward", .tag = tagOf(.archive_many) },
        .{ .title = "Delete\u{2026}", .glyph = "trash", .tag = tagOf(.delete_many), .destructive = true },
    });
}

fn chatItems(s: *Ui, a: std.mem.Allocator, sm: history.Summary) ![]const overlay.Item {
    const starred = manager.storePtr().isStarred(sm.provider, sm.id);
    const live = s.view == .live;
    var out: std.ArrayList(overlay.Item) = .empty;
    try out.append(a, .{ .title = "Resume", .glyph = "arrow.uturn.backward", .key = "\u{21A9}", .tag = tagOf(.open) });
    if (sm.provider == .claude and runtime.settings.account_move and runtime.settings.acct_entry_history) {
        const ts = manager.accountTargets();
        if (ts.len >= 2) {
            const ls = try a.alloc(overlay.Item, ts.len);
            // The chat's own login is ticked and cannot be picked.
            for (ls, ts, 0..) |*l, *t, i| {
                const own = std.mem.eql(u8, std.mem.trimEnd(u8, manager.loginDirOf(sm.account) orelse "", "/"), std.mem.trimEnd(u8, t.dir[0..t.dir_len], "/"));
                l.* = .{ .title = try a.dupe(u8, t.nameText()), .tag = T_OPEN_LOGIN + @as(i64, @intCast(i)), .checked = own, .enabled = !own };
            }
            try out.append(a, .{ .title = "Resume as", .glyph = "person", .children = ls });
        }
    }
    try out.appendSlice(a, &.{
        .{ .rule = true },
        .{ .title = "Rename", .glyph = "pencil", .tag = tagOf(.rename) },
        .{ .title = if (starred) "Unstar" else "Star", .glyph = if (starred) "star.slash" else "star", .tag = tagOf(.star_one) },
        .{ .title = if (live) "Archive" else "Restore", .glyph = if (live) "archivebox" else "arrow.uturn.backward", .tag = tagOf(.archive), .enabled = !sm.running, .note = if (sm.running) "It is working in a tab" else "" },
        .{ .rule = true },
        .{ .title = "Copy resume command", .glyph = "doc.on.doc", .tag = tagOf(.copy) },
        .{ .title = "Copy chat ID", .glyph = "number", .tag = tagOf(.copy_id) },
        .{ .title = "Show folder in Finder", .glyph = "folder", .tag = tagOf(.folder), .enabled = sm.folder.len > 0 and folderExists(false, sm.folder) },
        .{ .rule = true },
        .{ .title = "Delete\u{2026}", .glyph = "trash", .tag = tagOf(.delete), .destructive = true },
    });
    return out.items;
}

fn menuPicked(_: ?*anyopaque, tag: i64) void {
    const s = ui orelse return;
    const w = window.byUid(s.uid) orelse return;
    const key = s.menu_key;
    s.menu_key = 0;
    if (tag < 0) return;
    // An entry about one chat acts on the chat the menu was opened for, wherever it is now.
    const about_chat = tag >= T_OPEN_LOGIN or (tag < T_SORT and switch (std.enums.fromInt(Tag, tag) orelse return) {
        .open, .rename, .star_one, .archive, .copy, .copy_id, .folder, .delete => true,
        else => false,
    });
    if (about_chat and key != 0) setLit(s, rowOfKey(s, key) orelse return);
    if (tag >= T_OPEN_LOGIN) {
        const sm = chat(s) orelse return;
        overlay.closePopover(w.ns);
        return manager.openChatAs(w, sm, @intCast(tag - T_OPEN_LOGIN));
    }
    if (tag >= T_SORT) {
        const k: usize = @intCast(@mod(tag, 100));
        if (tag >= T_FILTER_LOGIN) {
            s.account = if (k == 0) null else @intCast(k - 1);
            if (s.account != null) s.provider = .claude;
        } else if (tag >= T_DATE) {
            s.date = ([_]history.DateRange{ .any, .today, .week, .month })[@min(k, 3)];
        } else s.sort = ([_]history.Sort{ .updated, .created, .title, .starred })[@min(k, 3)];
        s.scroll = 0;
        return refresh(s);
    }
    switch (std.enums.fromInt(Tag, tag) orelse return) {
        .scope => s.scope_all = !s.scope_all,
        .starred => s.starred_only = !s.starred_only,
        .archived => s.view = if (s.view == .archived) .live else .archived,
        .deleted => s.view = if (s.view == .deleted) .live else .deleted,
        .all => s.sel.selectAll(manager.sessions(), s.visible) catch {},
        .none => s.sel.clear(),
        .star => return bulk(s, .star),
        .unstar => return bulk(s, .unstar),
        .archive_many => return bulk(s, if (s.view == .live) .archive else if (s.view == .archived) .restore else .undelete),
        .rename_many => {
            var title: [48]u8 = undefined;
            return overlay.dialog(w.ns, .{
                .title = std.fmt.bufPrint(&title, "Rename {d} chats", .{s.sel.count()}) catch "Rename chats",
                .body = "Use {title} for the old name and {n} for the number, or type a prefix.",
                .input = "{title}",
                .buttons = &.{ .{ .label = "Keep names" }, .{ .label = "Rename", .role = .default } },
            }, null, renameDone);
        },
        .delete_many => return askDelete(s, w),
        .open => return resumeChat(s),
        .copy => return copyCommand(s),
        .rename => return beginRename(s),
        .star_one => if (chat(s)) |sm| manager.toggleStar(sm),
        .archive => if (chat(s)) |sm| {
            if (s.view == .deleted) {
                s.sel.clear();
                s.sel.add(sm) catch return;
                return bulk(s, .undelete);
            }
            _ = manager.setArchived(sm, s.view != .archived);
        },
        .copy_id => if (chat(s)) |sm| manager.copyText(sm.id),
        .folder => if (chat(s)) |sm| {
            const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(sm.folder).value});
            _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
        },
        .delete => if (chat(s)) |sm| {
            s.sel.clear();
            s.sel.add(sm) catch return;
            return askDelete(s, w);
        },
    }
    refresh(s);
}

// Changes to several chats, and the delete flow

fn bulk(s: *Ui, op: history.BulkOp) void {
    const r = manager.bulk(&s.sel, op);
    s.note_len = 0;
    if (r.skipped_running > 0) {
        const t = std.fmt.bufPrint(&s.note, "{d} {s} skipped, because {s} working in a tab.", .{ r.skipped_running, if (r.skipped_running == 1) "chat was" else "chats were", if (r.skipped_running == 1) "it is" else "they are" }) catch "";
        s.note_len = t.len;
    }
    if (op != .star and op != .unstar) s.sel.clear();
    refresh(s);
}

fn renameDone(_: ?*anyopaque, button: usize, pattern: []const u8) void {
    const s = ui orelse return;
    if (button != 1) return;
    if (std.mem.trim(u8, pattern, " ").len == 0) return;
    _ = manager.bulkRename(&s.sel, s.visible, pattern);
    s.sel.clear();
    refresh(s);
}

fn askDelete(s: *Ui, w: *Win) void {
    const n = s.sel.count();
    if (n == 0) return;
    var tb: [64]u8 = undefined;
    overlay.dialog(w.ns, .{
        .title = std.fmt.bufPrint(&tb, "Delete {d} {s} from History?", .{ n, if (n == 1) "chat" else "chats" }) catch "Delete from History?",
        .body = "Only MeowTerm's entries are removed. The agents' own session files are not touched, so the chats can still be resumed from the CLI. A deleted chat can be restored from Deleted chats in the menu.",
        .buttons = &.{ .{ .label = if (n == 1) "Keep it" else "Keep them" }, .{ .label = "Also delete agent files\u{2026}" }, .{ .label = "Delete entries", .role = .danger } },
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
    const files = a.alloc([]const u8, found.len) catch return;
    for (files, found) |*f, p| f.* = tabtip.tildePath(a.alloc(u8, p.len + 1) catch return, p, fsutil.home());
    var bb: [160]u8 = undefined;
    const body = if (found.len == 0) "No session files were found on disk for the selected chats." else std.fmt.bufPrint(&bb, "These {d} {s} to the Trash. The chats can no longer be resumed from the CLI.", .{ found.len, if (found.len == 1) "item moves" else "items move" }) catch "";
    const buttons = [_]overlay.Button{ .{ .label = "Keep them" }, .{ .label = "Delete entries only" }, .{ .label = "Move files to Trash and delete", .role = .danger } };
    overlay.dialog(w.ns, .{ .title = "Delete the agents' own files too?", .body = body, .list = files, .buttons = if (found.len == 0) buttons[0..2] else &buttons }, null, deleteStep2);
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
    bulk(s, .delete);
}

// Drawing

fn ageOf(buf: []u8, s: *const Ui, sm: history.Summary) []const u8 {
    return history.ageText(buf, fsutil.now(), if (s.sort == .created and sm.created > 0) sm.created else sm.updated);
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const p = window.palette;
    const lw = hl.listW(s.size.w);
    var cs: [max_controls]Control = undefined;
    const n = controls(s, &cs);
    // Search field
    const sr = searchRect(s);
    draw.fillRound(sr, z(look.corner), p.background, 1);
    if (s.focus == null and s.rename == null) draw.strokeRound(sr, z(look.corner), p.accent, 1, 1.5) else draw.strokeRound(sr, z(look.corner), p.text, look.alpha.border, look.stroke.hairline);
    draw.symbolAt("magnifyingglass", sr.x + z(16), sr.y + sr.h / 2, z(look.font.label), look.weight.regular, p.secondary, 1);
    // Agent filter
    const first = cs[0].r;
    var last = first;
    for (cs[0..n]) |c| if (c.kind == .agent) {
        last = c.r;
    };
    const inset = z(H_seg_inset);
    draw.fillRound(.{ .x = first.x - inset, .y = first.y - inset, .w = last.x + last.w - first.x + 2 * inset, .h = first.h + 2 * inset }, z(look.corner), p.surface_hover, 1);
    draw.fillRect(.{ .x = 0, .y = hl.controlsH(), .w = s.size.w, .h = 1 }, p.text, look.alpha.border);
    drawStrips(s, p);
    drawList(s, p);
    if (hl.hasPane(s.size.w)) {
        draw.fillRect(.{ .x = lw, .y = hl.controlsH() + 1, .w = 1, .h = s.size.h - hl.controlsH() - 1 }, p.text, look.alpha.border);
        drawPane(s, .{ .x = lw + z(H.pane_pad), .y = hl.controlsH() + z(H.pane_pad), .w = s.size.w - lw - 2 * z(H.pane_pad), .h = 0 }, p);
    }
    if (s.grouped.lines.len == 0) drawEmpty(s, lw, p);
    for (cs[0..n], 0..) |c, i| {
        const words = c.label[0..c.len];
        const cy = c.r.y + c.r.h / 2;
        const radius: f64 = switch (c.kind) {
            .all, .agent => z(6),
            else => z(look.corner),
        };
        switch (c.kind) {
            .all, .agent => {
                if (c.on) {
                    draw.fillRound(c.r, radius, p.background, 1);
                    draw.strokeRound(c.r, radius, p.text, look.alpha.border, look.stroke.hairline);
                }
                const face: draw.Face = if (c.on) .semibold else .regular;
                const tw = draw.textWidth(words, z(look.font.label), face);
                draw.textMid(words, c.r.x + (c.r.w - tw) / 2, cy, tw + 4, z(look.font.label), if (c.on) p.text else p.secondary, face);
            },
            .menu => draw.symbolAt("ellipsis", c.r.x + c.r.w / 2, cy, z(look.font.body), look.weight.regular, p.secondary, 1),
            .retry => draw.textMid(words, c.r.x + z(8), cy, c.r.w, z(look.font.label), p.text, .medium),
            .@"resume" => {
                draw.button(c.r, "", z(look.font.label), radius, .primary, false, p);
                const tw = draw.textWidth("Resume ", z(look.font.label), .semibold);
                const kw = draw.textWidth("\u{21A9}", z(look.font.label), .semibold);
                const x = c.r.x + (c.r.w - tw - kw) / 2;
                draw.textMid("Resume ", x, cy, tw + 2, z(look.font.label), p.accent_fg, .semibold);
                draw.textMid("\u{21A9}", x + tw, cy, kw + 2, z(look.font.label), p.accent_fg.mix(0.25, p.accent), .semibold);
            },
            .empty, .bulk_archive => draw.button(c.r, words, z(look.font.label), radius, .primary, false, p),
            .bulk_delete => draw.button(c.r, words, z(look.font.label), radius, .danger, false, p),
            .copy => draw.button(c.r, words, z(look.font.label), radius, .normal, false, p),
        }
        if (s.focus == i) draw.focusRing(c.r, radius, p);
    }
}

fn drawStrips(s: *const Ui, p: theme.Palette) void {
    const st = strips(s);
    for (0..st.n) |i| {
        const r = stripRect(s, i);
        draw.fillRound(r, z(look.corner), p.warning, 0.14);
        draw.symbolAt("exclamationmark.triangle", r.x + z(17), r.y + r.h / 2, z(look.font.label), look.weight.regular, p.warning, 1);
        var b: [200]u8 = undefined;
        const text = stripText(s, st, i, &b);
        const room = r.w - z(32) - (if (i < st.late.len and st.late[i] != null) z(64) else z(10));
        // A narrow list gives the sentence two lines instead of cutting it.
        const th = draw.textHeight(text, room, z(look.font.label), .regular);
        draw.textWrapped(text, .{ .x = r.x + z(32), .y = r.y + (r.h - th) / 2, .w = room, .h = th + 2 }, z(look.font.label), p.text, .regular);
    }
}

fn stripText(s: *const Ui, st: Strips, i: usize, buf: []u8) []const u8 {
    if (st.reset == i + 1) return "The file with your stars and names could not be read. A new one was started, and the old file was kept.";
    if (st.note == i + 1) return s.note[0..s.note_len];
    const late = st.late[i] orelse return "";
    var names: [3][]const u8 = undefined;
    var n: usize = 0;
    for (shown(s).slice()) |p| if (p != late and !manager.listFailed(p)) {
        names[n] = control.providerName(p);
        n += 1;
    };
    return hv.lateText(buf, control.providerName(late), names[0..n]);
}

fn groupName(g: history.Group) []const u8 {
    return if (g.folder.len == 0) "No folder" else std.fs.path.basename(g.folder);
}

fn drawList(s: *Ui, p: theme.Palette) void {
    const sums = manager.sessions();
    const store = manager.storePtr();
    const top = listTop(s);
    draw.saveState();
    defer draw.restoreState();
    draw.clipRound(.{ .x = 0, .y = top, .w = hl.listW(s.size.w), .h = viewH(s) }, 0);
    for (s.grouped.lines, 0..) |ln, i| {
        const r = lineRect(s, i);
        if (r.y > top + viewH(s)) break;
        if (r.y + r.h < top) continue;
        const row = ln.item orelse {
            const g = s.grouped.groups[ln.group];
            const name = groupName(g);
            poprow.heading(name, r.x + z(P.row_pad), r.y, r.w - 2 * z(P.row_pad), p.tertiary);
            // A folded folder says how much it hides.
            if (g.folded or s.hover == i) {
                var cb: [24]u8 = undefined;
                const nw = draw.textWidth(name, z(look.font.caption), .semibold);
                const cy = r.y + z(P.head_h) - z(3) - z(look.font.caption + 3) / 2;
                draw.symbolAt(if (g.folded) "chevron.right" else "chevron.down", r.x + z(P.row_pad) + nw + z(10), cy, z(look.font.glyph_close), look.weight.semibold, p.tertiary, 1);
                if (g.folded) draw.textMid(std.fmt.bufPrint(&cb, "{d}", .{g.count}) catch "", r.x + z(P.row_pad) + nw + z(20), cy, z(40), z(look.font.caption), p.tertiary, .regular);
            }
            continue;
        };
        if (row >= s.visible.len) continue;
        const sm = sums[s.visible[row]];
        const picked = if (s.sel.count() > 1) s.sel.has(sm) else s.lit == row;
        if (!picked and s.hover == i) draw.fillRound(r, z(P.row_r), p.surface_hover, 0.5);
        var ab: [16]u8 = undefined;
        var eb: [24]u8 = undefined;
        const age = ageOf(&ab, s, sm);
        const title = history.displayTitle(store, sm);
        var mb: [200]u32 = undefined;
        const marks = matchMarks(title, needleOf(s), &mb);
        // Words found inside the chat are shown only when the title does not say why the row is here.
        const inside = if (marks.len == 0 and contentSearchOn(s)) chatsearch.snippet(sm.provider, sm.id) orelse "" else "";
        poprow.row(.{
            .lead = if (picked and s.sel.count() > 1) .{ .symbol = "checkmark.circle.fill" } else .{ .logo = sm.provider },
            .title = if (s.rename != null and s.rename_key == keyOfChat(sm)) "" else title,
            .marks = marks,
            .small = inside,
            .end = if (store.isStarred(sm.provider, sm.id)) std.fmt.bufPrint(&eb, "\u{2605} {s}", .{age}) catch age else age,
            .selected = picked,
        }, r, p);
    }
}

/// The byte offsets of the first place `needle` stands in `text`.
fn matchMarks(text: []const u8, needle: []const u8, buf: *[200]u32) []const u32 {
    if (needle.len == 0) return &.{};
    const at = std.ascii.findIgnoreCase(text, needle) orelse return &.{};
    const n = @min(needle.len, buf.len);
    for (buf[0..n], at..) |*b, i| b.* = @intCast(i);
    return buf[0..n];
}

fn drawEmpty(s: *const Ui, lw: f64, p: theme.Palette) void {
    const cause = emptyCause(s);
    const top = listTop(s) + z(52);
    draw.textWrappedCentered(history.emptyTitle(cause), .{ .x = z(20), .y = top, .w = lw - z(40), .h = z(20) }, z(look.font.body), p.text, .semibold);
    draw.textWrappedCentered(history.emptyBody(cause), .{ .x = z(30), .y = top + z(22), .w = lw - z(60), .h = z(36) }, z(look.font.label), p.secondary, .regular);
}

fn drawPane(s: *Ui, at: u.Rect, p: theme.Palette) void {
    const sm = chat(s) orelse return;
    var y = at.y;
    const many = s.sel.count();
    var nb: [40]u8 = undefined;
    const title = if (many > 1) std.fmt.bufPrint(&nb, "{d} chats selected", .{many}) catch "" else history.displayTitle(manager.storePtr(), sm);
    const th = @min(draw.textHeight(title, at.w, z(look.font.body), .semibold), z(54));
    draw.textWrapped(title, .{ .x = at.x, .y = y, .w = at.w, .h = th }, z(look.font.body), p.text, .semibold);
    y += th + z(P.gap);
    if (many > 1) return draw.textWrapped("Star, unstar and rename them from the menu above.", .{ .x = at.x, .y = y, .w = at.w, .h = z(40) }, z(look.font.label), p.secondary, .regular);
    var lines: [4][160]u8 = undefined;
    for (0..detailLines(sm, &lines)) |i| {
        const text = std.mem.sliceTo(&lines[i], 0);
        draw.textMid(text, at.x, y + z(9.5), at.w, z(look.font.label), p.tertiary, .regular);
        y += z(19);
    }
    if (sm.prompt.len == 0) return;
    y += z(P.gap);
    var qb: [420]u8 = undefined;
    const quote = std.fmt.bufPrint(&qb, "\u{201C}{s}\u{201D}", .{sm.prompt[0..cut(sm.prompt, 400)]}) catch return;
    const room = s.size.h - z(H.pane_pad) - 2 * (z(H.control) + z(P.gap)) - y;
    draw.textWrapped(quote, .{ .x = at.x, .y = y, .w = at.w, .h = room }, z(look.font.label), p.secondary, .regular);
}

/// The length of `text` cut to at most `max` bytes, between two characters.
fn cut(text: []const u8, max: usize) usize {
    var n = @min(text.len, max);
    while (n > 0 and n < text.len and text[n] & 0xC0 == 0x80) n -= 1;
    return n;
}

/// "Claude \u{b7} ~/code/meowterm", "Created today 13:31", "Updated today 13:49". What is not known has no line.
fn detailLines(sm: history.Summary, out: *[4][160]u8) usize {
    const now = fsutil.now();
    var n: usize = 0;
    var pb: [1100]u8 = undefined;
    const folder = tabtip.tildePath(&pb, sm.folder, fsutil.home());
    const login = manager.accountLabelOfSlot(sm.account);
    const name = control.providerName(sm.provider);
    line(out, &n, "{s}{s}{s}{s}{s}{s}", .{ name, if (login != null) " (" else "", login orelse "", if (login != null) ")" else "", if (folder.len > 0) " \u{b7} " else "", folder[0..cut(folder, 100)] });
    var db: [40]u8 = undefined;
    const made = hv.dayText(&db, now, sm.created, tzOffset(sm.created));
    if (made.len > 0) line(out, &n, "Created {s}", .{made});
    const used = hv.dayText(&db, now, sm.updated, tzOffset(sm.updated));
    if (used.len > 0) line(out, &n, "Updated {s}", .{used});
    return n;
}

fn line(out: *[4][160]u8, n: *usize, comptime fmt: []const u8, args: anytype) void {
    _ = std.fmt.bufPrintSentinel(&out[n.*], fmt, args, 0) catch return;
    n.* += 1;
}

fn tzOffset(t: i64) i64 {
    const d = u.cls("NSDate").msgSend(objc.Object, "dateWithTimeIntervalSince1970:", .{@as(f64, @floatFromInt(t))});
    return u.cls("NSTimeZone").msgSend(objc.Object, "localTimeZone", .{}).msgSend(i64, "secondsFromGMTForDate:", .{d.value});
}

/// The whole path of a folder heading.
fn headingTip(self: u.Id, p: u.Point) ?[]const u8 {
    const s = uiOf(self) orelse return null;
    const ln = s.grouped.lines[lineAt(s, p) orelse return null];
    if (ln.item != null) return null;
    const g = s.grouped.groups[ln.group];
    return if (g.folder.len == 0) "Chats with no folder, or whose folder no longer exists" else g.folder;
}

// Mouse

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn lineAt(s: *const Ui, p: u.Point) ?usize {
    const y = p.y - listTop(s);
    if (p.x >= hl.listW(s.size.w) or y < 0 or y >= viewH(s)) return null;
    return hl.lineAt(s.grouped.lines, y + s.scroll);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const at = lineAt(s, pointOf(self, ev));
    if (at == s.hover) return;
    s.hover = at;
    redraw(s);
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    s.hover = null;
    redraw(s);
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY") * (if (u.obj(ev).getProperty(bool, "hasPreciseScrollingDeltas")) @as(f64, 1) else 12);
    s.scroll = std.math.clamp(s.scroll - d, 0, hl.maxScroll(s.grouped.lines, viewH(s)));
    if (s.rename != null) endRename(s, true);
    redraw(s);
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

/// A click selects a chat, a double click resumes it. Cmd adds one to the selection, Shift everything up to it.
fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const p = pointOf(self, ev);
    if (s.rename != null) endRename(s, true);
    var cs: [max_controls]Control = undefined;
    for (cs[0..controls(s, &cs)]) |c| if (inRect(c.r, p)) return use(s, c);
    const ln = s.grouped.lines[lineAt(s, p) orelse return];
    const row = ln.item orelse return toggleGroup(s, ln.group);
    const sums = manager.sessions();
    const flags = u.obj(ev).getProperty(u64, "modifierFlags");
    const cmd = flags & (1 << 20) != 0;
    const shift = flags & (1 << 17) != 0;
    if (cmd or shift) {
        // The row that was selected first belongs to the selection too.
        if (s.sel.count() == 0) if (chat(s)) |sm| s.sel.add(sm) catch {};
        if (shift) s.sel.range(sums, s.visible, s.anchor orelse s.lit orelse row, row) catch {} else s.sel.toggle(sums[s.visible[row]]) catch {};
    } else s.sel.clear();
    if (!shift) s.anchor = row;
    setLit(s, row);
    if (!cmd and !shift and u.obj(ev).getProperty(i64, "clickCount") >= 2) return resumeChat(s);
    redraw(s);
}

fn rightMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const p = pointOf(self, ev);
    const row = s.grouped.lines[lineAt(s, p) orelse return].item orelse return;
    setLit(s, row);
    const sm = chat(s) orelse return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const many = s.sel.count() > 1 and s.sel.has(sm);
    if (!many) s.sel.clear();
    redraw(s);
    s.menu_key = if (many) 0 else keyOfChat(sm);
    const items = (if (many) manyItems(s, arena.allocator()) else chatItems(s, arena.allocator(), sm)) catch return;
    overlay.showMenu(w.ns, s.content, p, items, null, menuPicked);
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

fn renameRect(s: *const Ui, row: usize) ?u.Rect {
    const r = lineRect(s, history.lineOfItem(s.grouped.lines, row) orelse return null);
    const x = r.x + z(P.row_pad + P.mark + P.gap) - 2;
    const fh = z(look.font.body) + 8;
    return .{ .x = x, .y = r.y + (r.h - fh) / 2, .w = r.x + r.w - x - z(60), .h = fh };
}

/// Keeps the open rename field on its chat's row; out of sight while that row is.
fn placeRename(s: *const Ui) void {
    const f = s.rename orelse return;
    const r = renameRect(s, rowOfKey(s, s.rename_key) orelse return f.msgSend(void, "setHidden:", .{true}));
    const seen = if (r) |q| q.y >= listTop(s) - 1 and q.y + q.h <= listTop(s) + viewH(s) + 1 else false;
    f.msgSend(void, "setHidden:", .{!seen});
    if (r) |q| f.msgSend(void, "setFrame:", .{q});
}

fn beginRename(s: *Ui) void {
    const w = window.byUid(s.uid) orelse return;
    const sm = chat(s) orelse return;
    if (s.rename != null) endRename(s, true);
    reveal(s);
    const f = makeField(renameRect(s, s.lit.?) orelse return, "Name", history.displayTitle(manager.storePtr(), sm), look.font.body);
    f.msgSend(void, "setDrawsBackground:", .{true});
    f.msgSend(void, "setBackgroundColor:", .{draw.col(window.palette.background, 1).value});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 0)});
    s.content.msgSend(void, "addSubview:", .{f.value});
    s.rename = f;
    s.rename_key = keyOfChat(sm);
    s.rename_cancel = false;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{f.value});
    w.ns.getProperty(objc.Object, "firstResponder").msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
    redraw(s);
}

/// Return saves, Escape cancels, losing focus saves; only the first of these counts.
fn endRename(s: *Ui, commit: bool) void {
    const f = s.rename orelse return;
    s.rename = null;
    const text = u.utf8(f.msgSend(objc.Object, "stringValue", .{}));
    var buf: [history.max_title + 1]u8 = undefined;
    const n = cut(text, buf.len);
    @memcpy(buf[0..n], text[0..n]);
    f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    f.msgSend(void, "removeFromSuperview", .{});
    releaseLater(f);
    if (commit) for (manager.sessions()) |sm| if (keyOfChat(sm) == s.rename_key) {
        manager.rename(sm, buf[0..n]);
        break;
    };
    toField(s);
    refresh(s);
}

// Keyboard: the search field keeps it, and Tab walks the controls

fn toField(s: *Ui) void {
    s.focus = null;
    if (window.byUid(s.uid)) |w| _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.search.value});
    redraw(s);
}

/// Tab: from the field to the first control, on through them, and back to the field.
fn step(s: *Ui, back: bool) void {
    const w = window.byUid(s.uid) orelse return;
    var cs: [max_controls]Control = undefined;
    const n = controls(s, &cs);
    const next: ?usize = if (s.focus) |i| (if (back) (if (i == 0) null else i - 1) else (if (i + 1 >= n) null else i + 1)) else if (back) n - 1 else 0;
    if (next == null) return toField(s);
    if (s.focus == null) _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.content.value});
    s.focus = next;
    a11y.announce(w.ns, cs[next.?].label[0..cs[next.?].len], true);
    redraw(s);
}

fn textChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = ui orelse return;
    if (u.obj(note).getProperty(u.Id, "object") != s.search.value) return;
    const t = u.utf8(s.search.msgSend(objc.Object, "stringValue", .{}));
    s.qlen = cut(t, s.query.len);
    @memcpy(s.query[0..s.qlen], t[0..s.qlen]);
    s.lit_key = 0;
    s.scroll = 0;
    refresh(s);
    say(s, false);
}

fn textEnded(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = ui orelse return;
    const f = s.rename orelse return;
    if (u.obj(note).getProperty(u.Id, "object") == f.value) endRename(s, !s.rename_cancel);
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
        if (!std.mem.eql(u8, name, "insertNewline:")) return false;
        endRename(s, true);
        return true;
    }
    if (std.mem.eql(u8, name, "moveDown:")) move(s, 1) else if (std.mem.eql(u8, name, "moveUp:")) move(s, -1) else if (std.mem.eql(u8, name, "insertNewline:")) resumeChat(s) else if (std.mem.eql(u8, name, "insertTab:")) step(s, false) else if (std.mem.eql(u8, name, "insertBacktab:")) step(s, true) else return false;
    return true;
}

/// Down and Up move the selection and stop at the ends.
fn move(s: *Ui, d: i64) void {
    if (s.visible.len == 0) return;
    const cur: i64 = if (s.lit) |l| @intCast(l) else -1;
    s.sel.clear();
    setLit(s, @intCast(std.math.clamp(cur + d, 0, @as(i64, @intCast(s.visible.len)) - 1)));
    s.hover = null;
    reveal(s);
    say(s, false);
    redraw(s);
}

fn reveal(s: *Ui) void {
    const i = history.lineOfItem(s.grouped.lines, s.lit orelse return) orelse return;
    s.scroll = hl.reveal(s.grouped.lines, i, s.scroll, viewH(s));
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = uiOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        53 => overlay.closePopover(w.ns),
        125 => move(s, 1),
        126 => move(s, -1),
        48 => step(s, shift),
        36, 76, 49 => {
            var cs: [max_controls]Control = undefined;
            const n = controls(s, &cs);
            if (s.focus) |i| {
                if (i < n) use(s, cs[i]);
            } else resumeChat(s);
        },
        else => {
            // A letter typed anywhere else goes to the search field.
            toField(s);
            const ed = s.search.getProperty(u.Id, "currentEditor");
            if (ed != null) u.obj(ed).msgSend(void, "keyDown:", .{ev});
        },
    }
}

// VoiceOver

fn rowWords(s: *const Ui, row: usize, buf: []u8) []const u8 {
    const sm = manager.sessions()[s.visible[row]];
    var ab: [16]u8 = undefined;
    const age = ageOf(&ab, s, sm);
    return std.fmt.bufPrint(buf, "{s}, {s}{s}, {s}", .{ history.displayTitle(manager.storePtr(), sm), control.providerName(sm.provider), if (manager.storePtr().isStarred(sm.provider, sm.id)) ", starred" else "", if (std.mem.eql(u8, age, "now")) "just now" else age }) catch history.displayTitle(manager.storePtr(), sm);
}

fn say(s: *Ui, first: bool) void {
    const w = window.byUid(s.uid) orelse return;
    var b: [400]u8 = undefined;
    var o = std.Io.Writer.fixed(&b);
    if (first) o.print("History, {d} {s}. ", .{ s.counts.all, if (s.counts.all == 1) "chat" else "chats" }) catch {};
    var rb: [320]u8 = undefined;
    o.writeAll(if (s.lit) |row| rowWords(s, row, &rb) else history.emptyTitle(emptyCause(s))) catch {};
    a11y.announce(w.ns, o.buffered(), !first);
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("History").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = uiOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    return axBuild(s, u.obj(self), arena.allocator()) catch null;
}

fn axBuild(s: *Ui, view: objc.Object, a: std.mem.Allocator) !u.Id {
    var specs: std.ArrayList(a11y.Spec) = .empty;
    var cs: [max_controls]Control = undefined;
    const n = controls(s, &cs);
    for (cs[0..n], 0..) |*c, i| {
        const choice = c.kind == .all or c.kind == .agent;
        try specs.append(a, .{ .role = if (choice) a11y.roles.radio else a11y.roles.button, .label = c.label[0..c.len], .rect = c.r, .selected = c.on or s.focus == i, .checked = if (choice) c.on else null, .ident = try std.fmt.allocPrint(a, "hist:c{d}", .{@as(u64, @backingInt(c.kind)) * 16 + @backingInt(c.provider)}) });
    }
    const st = strips(s);
    for (0..st.n) |i| try specs.append(a, .{ .role = a11y.roles.text, .label = stripText(s, st, i, try a.alloc(u8, 200)), .rect = stripRect(s, i) });
    if (s.grouped.lines.len == 0) {
        const cause = emptyCause(s);
        try specs.append(a, .{ .role = a11y.roles.text, .label = try std.fmt.allocPrint(a, "{s}. {s}", .{ history.emptyTitle(cause), history.emptyBody(cause) }), .rect = .{ .x = 0, .y = listTop(s), .w = hl.listW(s.size.w), .h = z(100) } });
    }
    const top = listTop(s);
    for (s.grouped.lines, 0..) |ln, i| {
        const r = lineRect(s, i);
        if (r.y + r.h < top or r.y > top + viewH(s)) continue;
        if (ln.item) |row| {
            try specs.append(a, .{ .role = a11y.roles.button, .label = rowWords(s, row, try a.alloc(u8, 320)), .rect = r, .selected = s.lit == row, .ident = try std.fmt.allocPrint(a, "hist:r{d}", .{keyOfChat(manager.sessions()[s.visible[row]])}) });
        } else {
            const g = s.grouped.groups[ln.group];
            try specs.append(a, .{ .role = a11y.roles.button, .label = try std.fmt.allocPrint(a, "{s}, {d} {s}, {s}", .{ groupName(g), g.count, if (g.count == 1) "chat" else "chats", if (g.folded) "folded" else "open" }), .rect = r, .ident = try std.fmt.allocPrint(a, "hist:g{d}", .{std.hash.Wyhash.hash(0, g.key())}) });
        }
    }
    if (hl.hasPane(s.size.w)) if (chat(s)) |sm| {
        var lines: [4][160]u8 = undefined;
        var o = std.Io.Writer.Allocating.init(a);
        for (0..detailLines(sm, &lines)) |i| try o.writer.print("{s}. ", .{std.mem.sliceTo(&lines[i], 0)});
        if (sm.prompt.len > 0) try o.writer.print("First prompt: {s}", .{sm.prompt});
        try specs.append(a, .{ .role = a11y.roles.text, .label = o.written(), .rect = .{ .x = hl.listW(s.size.w), .y = hl.controlsH(), .w = z(H.pane_w), .h = z(200) } });
    };
    const arr = a11y.elements(view, specs.items);
    // The fields are real views; without them here VoiceOver could not reach them.
    u.obj(arr).msgSend(void, "insertObject:atIndex:", .{ s.search.value, @as(u64, 0) });
    if (s.rename) |f| u.obj(arr).msgSend(void, "insertObject:atIndex:", .{ f.value, @as(u64, 0) });
    return arr;
}

/// A press on a row selects it, as a click does; Resume is the button after the list.
fn axPress(rest: []const u8) void {
    const s = ui orelse return;
    if (rest.len < 2) return;
    const id = std.fmt.parseInt(u64, rest[1..], 10) catch return;
    switch (rest[0]) {
        'c' => {
            var cs: [max_controls]Control = undefined;
            for (cs[0..controls(s, &cs)]) |c| if (@as(u64, @backingInt(c.kind)) * 16 + @backingInt(c.provider) == id) return use(s, c);
        },
        'g' => for (s.grouped.groups, 0..) |g, i| if (std.hash.Wyhash.hash(0, g.key()) == id) return toggleGroup(s, i),
        'r' => if (rowOfKey(s, id)) |row| {
            setLit(s, row);
            redraw(s);
        },
        else => {},
    }
}
