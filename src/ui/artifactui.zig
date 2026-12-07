//! The Artifacts tab: a library of the artifacts Kiro and Claude Code leave on this Mac, and a viewer that shows one
//! in the app instead of the browser. The tab is a file pane whose path is `meow://artifacts` (model/artifacts.zig);
//! `window.zig` gives it this view in place of a file view. The sources are read only. What the user decides
//! (names, tags, stars, folders, keep, archive, scripts trusted) is kept in MeowTerm's `artifacts.json`
//! (model/artifacts.zig). Pages are shown by `render/web.zig`'s hardened view.
//! shortcut: the sources are rescanned every 20 seconds while the tab is open, not watched with FSEvents; upgrade
//! when a scan of the Claude folders gets slow.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const applog = @import("../app/log.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const theme = @import("theme.zig");
const ws = @import("../model/workspace.zig");
const art = @import("../model/artifacts.zig");
const artscan = @import("../model/artscan.zig");
const artrender = @import("../model/artrender.zig");
const history = @import("../model/history.zig");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");
const web = @import("render/web.zig");
const claudeweb = @import("claudeweb.zig");
const resources = @import("../app/resources.zig");
const artthumb = @import("artthumb.zig");
const artpreview = @import("../model/artpreview.zig");
const runtime = @import("../ghostty/runtime.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

fn z(v: f64) f64 {
    return look.z(v);
}

fn pal() theme.Palette {
    return window.palette;
}

// The library: one for the app, shared by every Artifacts tab

var store: art.Store = art.Store.init(gpa);
var index: art.Index = art.Index.init(gpa);
var loaded = false;
var scanning = false;
var scan_error_note = false;
var support_dir: ?[]u8 = null;
var live: std.ArrayList(*View) = .empty;
var poll_armed = false;
/// A scan was asked for while another ran (a web page was saved meanwhile): run once more when it ends.
var rescan_again = false;

fn supportPath(buf: []u8, name: []const u8) ?[:0]const u8 {
    const d = support_dir orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

fn ensureLoaded() void {
    art.title_hook = titleHook;
    claudeweb.notify = webSyncNote;
    claudeweb.redraw = redrawAll;
    if (loaded) return;
    loaded = true;
    claudeweb.probe();
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return;
    support_dir = gpa.dupe(u8, sd) catch return;
    var pb: [700]u8 = undefined;
    const p = supportPath(&pb, "artifacts.json") orelse return;
    const r = art.load(gpa, p, fsutil.now());
    store.deinit();
    index.deinit();
    store = r.store;
    index = r.index;
    // Rows stored by an earlier version may list one artifact once per file: fold them now, before any scan.
    if (art.collapseClaude(index.arena.allocator(), index.entries)) |rows| {
        index.entries = rows;
        _ = store.adoptMeta(rows) catch false;
    } else |_| {}
    if (r.reset) u.log("artifacts: damaged artifacts.json moved aside", .{});
}

fn saveAll() void {
    var pb: [700]u8 = undefined;
    const p = supportPath(&pb, "artifacts.json") orelse return;
    paths.makeParents(p);
    if (!art.save(gpa, &store, index.entries, p)) u.log("artifacts: could not save artifacts.json", .{});
}

const ScanResult = struct { index: art.Index };

fn startScan() void {
    if (scanning or support_dir == null) return;
    scanning = true;
    const t = std.Thread.spawn(.{}, scanWorker, .{}) catch {
        scanning = false;
        return;
    };
    t.detach();
    redrawAll();
}

fn scanWorker() void {
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    var sb: [600]u8 = undefined;
    const roots = artscan.defaultRoots(&sb, a) orelse {
        u.onMain(null, scanDone);
        return;
    };
    var roots2 = roots;
    roots2.claude_local = runtime.settings.artifacts_claude_local;
    art.keep_local_claude = roots2.claude_local;
    const scan_t0 = applog.nowMs();
    const scanned = artscan.scan(a, gpa, roots2, index.entries);
    applog.info("artifacts", "scan: {d} entries in {d} ms (claude local scan {s})", .{ scanned.len, applog.nowMs() - scan_t0, if (roots2.claude_local) "on" else "off" });
    const res = gpa.create(ScanResult) catch {
        u.onMain(null, scanDone);
        return;
    };
    res.* = .{ .index = art.Index.init(gpa) };
    res.index.entries = art.mergeScan(res.index.arena.allocator(), index.entries, scanned, fsutil.now()) catch &.{};
    u.onMain(res, scanDone);
}

fn scanDone(ctx: ?*anyopaque) callconv(.c) void {
    scanning = false;
    if (ctx) |c| {
        const res: *ScanResult = @ptrCast(@alignCast(c));
        defer gpa.destroy(res);
        // The views hold positions into the old rows: they are made again from the new ones.
        // A claude.ai artifact that is no longer in the scan was deleted online: its folders, tags and star go too.
        for (index.entries) |old| if (art.isClaudeWeb(old)) {
            var found = false;
            for (res.index.entries) |n| if (std.mem.eql(u8, n.id, old.id)) {
                found = true;
                break;
            };
            if (!found) store.forget(old.id);
        };
        index.deinit();
        index = res.index;
        _ = store.adoptMeta(index.entries) catch false;
        saveAll();
    }
    for (live.items) |v| {
        refresh(v);
        syncFixed(v);
    }
    redrawAll();
    if (rescan_again) {
        rescan_again = false;
        startScan();
    }
}

var spin_armed = false;

/// Repaints the sidebar spinner while a claude.ai run is going.
fn spinTick(_: ?*anyopaque) callconv(.c) void {
    spin_armed = false;
    if (!claudeweb.busy) return redrawAll();
    redrawAll();
    spin_armed = true;
    u.onMainAfter(100, null, spinTick);
}

fn redrawAll() void {
    for (live.items) |v| v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn pollTick(_: ?*anyopaque) callconv(.c) void {
    poll_armed = false;
    if (live.items.len == 0) return;
    var any = false;
    for (live.items) |v| if (v.shown) {
        any = true;
    };
    // The timed rescan is background work: the Memory guard skips it while memory is short.
    if (any and guardWhy() == null) startScan();
    armPoll();
}

fn armPoll() void {
    if (poll_armed or live.items.len == 0) return;
    poll_armed = true;
    u.onMainAfter(20_000, null, pollTick);
}

/// Why the Memory guard holds background work back now (Settings > Resources), or null.
fn guardWhy() ?resources.Reason {
    const c = &runtime.settings;
    return resources.paused(fsutil.now(), c.memory_guard, c.memory_floor_mb);
}

fn findId(id: []const u8) ?usize {
    for (index.entries, 0..) |e, i| if (std.mem.eql(u8, e.id, id)) return i;
    return null;
}

// The view

const Act = enum {
    none,
    sec_all,
    sec_inbox,
    sec_starred,
    sec_archive,
    sec_folder,
    sec_kiro,
    sec_claude,
    sec_web,
    tog_folders,
    web_signin_side,
    web_sync_side,
    card,
    card_star,
    card_more,
    sortfilter,
    more,
    clear_filters,
    back,
    v_star,
    v_scripts,
    v_versions,
    v_share,
    v_more,
};

const Hit = struct { r: u.Rect, act: Act, arg: usize, tip: []const u8 = "" };
const max_hits = 400;
const max_id = 140;

const Sel = enum { all, inbox, starred, archive, folder, kiro, claude, web };

pub const View = struct {
    uid: u64,
    pane: ws.Id,
    view: objc.Object,
    search: objc.Object,
    shown: bool = false,
    sel: Sel = .all,
    sel_folder: [96]u8 = undefined,
    sel_flen: usize = 0,
    query: [160]u8 = undefined,
    qlen: usize = 0,
    /// Filters from the sort and filter menu. Sources: none on means all.
    f_kiro: bool = false,
    f_claude: bool = false,
    f_web: bool = false,
    f_starred: bool = false,
    f_missing: bool = false,
    f_kind: [24]u8 = undefined,
    f_kind_len: usize = 0,
    f_tag: [40]u8 = undefined,
    f_tag_len: usize = 0,
    f_place: [96]u8 = undefined,
    f_place_len: usize = 0,
    /// The sidebar's folder tree can be folded away.
    side_folders_open: bool = true,
    /// A tab that shows one artifact (`meow://artifact/<id>`), with no library behind it.
    fixed: bool = false,
    visible: []usize = &.{},
    folders: []const art.FolderRow = &.{},
    lit: ?usize = null,
    scroll: f64 = 0,
    max_scroll: f64 = 0,
    side_scroll: f64 = 0,
    side_max: f64 = 0,
    cols: usize = 1,
    row_pitch: f64 = 40,
    hover: ?usize = null,
    /// The card the pointer is over (its star and more buttons show).
    hov_card: ?usize = null,
    size: u.Size = .{ .w = 0, .h = 0 },
    hits: [max_hits]Hit = undefined,
    nhits: usize = 0,
    /// Where the sort and filter button and the more button were drawn: their menus open below them.
    sf_rect: u.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    more_rect: u.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    note: [160]u8 = undefined,
    note_len: usize = 0,
    // The viewer
    open: bool = false,
    open_id: [max_id]u8 = undefined,
    open_len: usize = 0,
    web: ?objc.Object = null,
    pending_load: bool = false,
    varena: ?std.heap.ArenaAllocator = null,
    versions: []artscan.Version = &.{},
    ver_sel: usize = 0,
    diff_on: bool = false,
    /// The artifact a prompt or a menu was asked about.
    pend_id: [max_id]u8 = undefined,
    pend_len: usize = 0,
    /// The folder a folder menu or a "new folder" prompt was asked about, and whether the new folder also takes `pend_id`.
    pend_folder: [96]u8 = undefined,
    pend_flen: usize = 0,
    pend_move: bool = false,
};

var view_class: ?objc.Class = null;
var delegate: ?objc.Object = null;

const side_w: f64 = 214;
const bar1_h: f64 = 44;
const tool_h: f64 = 52;
const head_h: f64 = 26;
const row_h: f64 = 28;
const btn_w: f64 = 32;

fn ensureClasses() void {
    if (view_class != null) return;
    art.title_hook = titleHook;
    view_class = u.defineClass("NSView", "MTArtifactView", "mt_ptr", .{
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
        .{ "resizeSubviewsWithOldSize:", resized },
    }, null);
    delegate = u.defineClass("NSObject", "MTArtifactDelegate", null, .{
        .{ "controlTextDidChange:", textChanged },
        .{ "control:textView:doCommandBySelector:", doCommand },
    }, null).msgSend(objc.Object, "new", .{});
    web.on_rules = rulesReady;
    artthumb.on_ready = redrawAll;
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn vOf(self: u.Id) ?*View {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn isLive(v: *View) bool {
    for (live.items) |x| if (x == v) return true;
    return false;
}

fn winOf(v: *View) ?*Win {
    return window.byUid(v.uid);
}

var title_buf: [art.max_title + 1]u8 = undefined;

/// The tab title of an artifact tab: its name in the index. A copy, valid until the next call.
fn titleHook(id: []const u8) ?[]const u8 {
    ensureLoaded();
    const ei = findId(id) orelse return null;
    const t = art.displayTitle(&store, index.entries[ei]);
    const n = @min(t.len, title_buf.len);
    @memcpy(title_buf[0..n], t[0..n]);
    return title_buf[0..n];
}

/// The Artifacts view of a pane, made by `window.zig` for a file pane whose path is a pseudo path: the library, or
/// (`meow://artifact/<id>`) one artifact.
pub fn create(w: *Win, pane: ws.Id, parent: objc.Object, path: []const u8) ?*View {
    ensureClasses();
    ensureLoaded();
    web.ensureRules();
    const v = gpa.create(View) catch return null;
    const view = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{parent.getProperty(u.Rect, "bounds")});
    const field = makeField();
    v.* = .{ .uid = w.uid, .pane = pane, .view = view, .search = field };
    live.append(gpa, v) catch {
        gpa.destroy(v);
        return null;
    };
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(v))));
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 0)});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    overlay.registerTooltip(view, tipAt);
    view.msgSend(void, "addSubview:", .{field.value});
    parent.msgSend(void, "addSubview:", .{view.value});
    view.msgSend(void, "setHidden:", .{true});
    if (art.viewerId(path)) |id| if (id.len <= max_id) {
        v.fixed = true;
        v.open = true;
        @memcpy(v.open_id[0..id.len], id);
        v.open_len = id.len;
    };
    refresh(v);
    syncFixed(v);
    startScan();
    armPoll();
    layoutSubviews(v);
    return v;
}

pub fn destroy(v: *View) void {
    closeViewer(v);
    for (live.items, 0..) |x, i| if (x == v) {
        _ = live.swapRemove(i);
        break;
    };
    v.search.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    v.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    v.view.msgSend(void, "removeFromSuperview", .{});
    gpa.free(v.visible);
    gpa.free(v.folders);
    gpa.destroy(v);
}

/// A tab for one artifact loads its page once the artifact is in the index.
fn syncFixed(v: *View) void {
    if (!v.fixed or v.web != null or v.pending_load or !v.open) return;
    const ei = findId(v.open_id[0..v.open_len]) orelse return;
    openEntry(v, ei);
}

pub fn setFrame(v: *View, r: u.Rect) void {
    const have = v.view.getProperty(u.Rect, "frame");
    if (have.x == r.x and have.y == r.y and have.w == r.w and have.h == r.h) return;
    v.view.msgSend(void, "setFrame:", .{r});
    layoutSubviews(v);
}

pub fn setVisible(v: *View, visible: bool) void {
    if (v.shown == visible) return;
    v.shown = visible;
    v.view.msgSend(void, "setHidden:", .{!visible});
    if (visible) startScan();
}

pub fn focus(v: *View) void {
    const w = winOf(v) orelse return;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{v.view.value});
}

pub fn restyle(v: *View) void {
    v.search.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn resized(self: u.Id, _: u.Sel, _: u.Size) callconv(.c) void {
    const v = vOf(self) orelse return;
    layoutSubviews(v);
}

fn makeField() objc.Object {
    const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 20 }});
    f.msgSend(void, "setPlaceholderString:", .{u.str("Search artifacts").value});
    f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.body)}).value});
    f.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setDelegate:", .{delegate.?.value});
    return f;
}

fn mainX(v: *const View) f64 {
    return if (v.open) 0 else z(side_w);
}

fn viewerTop(_: *const View) f64 {
    return z(bar1_h);
}

fn layoutSubviews(v: *View) void {
    const b = v.view.getProperty(u.Rect, "bounds");
    v.size = .{ .w = b.w, .h = b.h };
    v.search.msgSend(void, "setHidden:", .{v.open});
    if (!v.open) {
        const x = z(side_w) + z(44);
        const right = z(12 + 2 * btn_w + 8 + 12);
        v.search.msgSend(void, "setFrame:", .{u.Rect{ .x = x, .y = (z(tool_h) - z(20)) / 2, .w = @max(60, b.w - x - right - z(12)), .h = z(20) }});
    }
    if (v.web) |wv| {
        const top = viewerTop(v);
        wv.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = top, .w = b.w, .h = @max(b.h - top, 1) }});
    }
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

// Rows, search, filters and sections

fn sectionQuery(v: *const View) art.Section {
    return switch (v.sel) {
        .all => .all,
        .inbox => .inbox,
        .starred => .starred,
        .archive => .archive,
        .folder => .{ .folder = v.sel_folder[0..v.sel_flen] },
        .kiro => .{ .source = .kiro },
        .claude => .{ .source = .claude },
        .web => .{ .source = .web },
    };
}

fn filtersOf(v: *const View) art.Filters {
    return .{
        .kiro = v.f_kiro,
        .claude = v.f_claude,
        .web = v.f_web,
        .kind = v.f_kind[0..v.f_kind_len],
        .starred = v.f_starred,
        .tag = v.f_tag[0..v.f_tag_len],
        .place = v.f_place[0..v.f_place_len],
        .missing = v.f_missing,
    };
}

fn clearFilters(v: *View) void {
    v.f_kiro = false;
    v.f_claude = false;
    v.f_web = false;
    v.f_starred = false;
    v.f_missing = false;
    v.f_kind_len = 0;
    v.f_tag_len = 0;
    v.f_place_len = 0;
}

fn setBuf(buf: []u8, len: *usize, text: []const u8) void {
    const n = @min(text.len, buf.len);
    @memcpy(buf[0..n], text[0..n]);
    len.* = n;
}

fn refresh(v: *View) void {
    const next = art.filter(gpa, index.entries, &store, .{
        .section = sectionQuery(v),
        .text = std.mem.trim(u8, v.query[0..v.qlen], " \t"),
        .filters = filtersOf(v),
        .sort = store.prefs.sort,
    }) catch return;
    gpa.free(v.visible);
    v.visible = next;
    const tree = art.folderRows(gpa, index.entries, &store) catch &[_]art.FolderRow{};
    gpa.free(v.folders);
    v.folders = tree;
    if (v.lit) |l| if (l >= v.visible.len) {
        v.lit = null;
    };
    v.hov_card = null;
    v.scroll = std.math.clamp(v.scroll, 0, @max(v.max_scroll, 0));
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn refreshAll() void {
    for (live.items) |v| refresh(v);
}

fn commit() void {
    saveAll();
    refreshAll();
    // A new name shows in the tab rows too.
    for (live.items) |v| if (winOf(v)) |w| window.changed(w);
}

fn setNote(v: *View, comptime fmt: []const u8, args: anytype) void {
    const t = std.fmt.bufPrint(&v.note, fmt, args) catch v.note[0..0];
    v.note_len = t.len;
}

fn selTitle(v: *const View, buf: []u8) []const u8 {
    return switch (v.sel) {
        .all => "All artifacts",
        .inbox => "Inbox",
        .starred => "Starred",
        .archive => "Archive",
        .kiro => "Kiro",
        .claude => "Claude",
        .web => "Web",
        .folder => std.fmt.bufPrint(buf, "{s}", .{v.sel_folder[0..v.sel_flen]}) catch "Folder",
    };
}

fn target(v: *const View) ?usize {
    if (v.open) return findId(v.open_id[0..v.open_len]);
    const l = v.lit orelse return null;
    if (l >= v.visible.len) return null;
    return v.visible[l];
}

// Drawing

fn actTip(act: Act) []const u8 {
    return switch (act) {
        .sortfilter => "Sort and filter (\u{2318}J)",
        .more => "View, rescan, add web artifacts",
        .web_signin_side => "Sign in to claude.ai",
        .web_sync_side => "Sync claude.ai artifacts now",
        .card_star => "Star",
        .card_more => "More actions (or right-click)",
        .clear_filters => "Clear all filters",
        .back => "Back to the library (Esc)",
        .v_star => "Star",
        .v_scripts => "Run scripts in this page",
        .v_versions => "Versions",
        .v_share => "Share and export",
        .v_more => "More actions",
        else => "",
    };
}

fn tipAt(self: u.Id, p: u.Point) ?[]const u8 {
    const v = vOf(self) orelse return null;
    const i = hitAt(v, p) orelse return null;
    const t = v.hits[i].tip;
    return if (t.len > 0) t else null;
}

fn hit(v: *View, r: u.Rect, act: Act, arg: usize) void {
    if (v.nhits >= max_hits) return;
    v.hits[v.nhits] = .{ .r = r, .act = act, .arg = arg, .tip = actTip(act) };
    v.nhits += 1;
}

const ChipKind = enum { normal, on, danger };

fn chipWidth(sym: ?[:0]const u8, label: []const u8) f64 {
    const sw: f64 = if (sym != null) z(16) else 0;
    return draw.textWidth(label, z(look.font.label), .medium) + 2 * z(10) + sw;
}

/// One chip at x (left) centred on cy; returns the width it took plus the gap, 0 when it does not fit before `limit`.
fn chip(v: *View, x: f64, cy: f64, limit: f64, sym: ?[:0]const u8, label: []const u8, act: Act, arg: usize, kind: ChipKind) f64 {
    const p = pal();
    const size = z(look.font.label);
    const pad = z(10);
    const sw: f64 = if (sym != null) z(16) else 0;
    const w = chipWidth(sym, label);
    if (x + w > limit) return 0;
    const r = u.Rect{ .x = x, .y = cy - z(12), .w = w, .h = z(24) };
    const hot = v.hover != null and v.hover.? == v.nhits;
    switch (kind) {
        .on => draw.fillRound(r, look.radius.chip, p.accent, 0.18),
        else => draw.fillRound(r, look.radius.chip, if (hot) p.surface_hover else p.surface, 1),
    }
    draw.strokeRound(r, look.radius.chip, if (kind == .on) p.accent else p.text, if (kind == .on) 0.5 else look.alpha.border, look.stroke.hairline);
    const fg = switch (kind) {
        .on => p.accent,
        .danger => p.danger,
        .normal => p.text,
    };
    if (sym) |s| draw.symbolAt(s, x + pad + z(5), cy, z(look.font.caption), look.weight.regular, fg, 1);
    draw.textMid(label, x + pad + sw, cy, w - 2 * pad - sw + 4, size, fg, .medium);
    hit(v, r, act, arg);
    return w + z(6);
}

/// A square icon button with its left edge at x. `badge` > 0 draws a small count on its corner. Returns its rectangle.
fn iconBtn(v: *View, x: f64, cy: f64, sym: [:0]const u8, act: Act, arg: usize, on: bool, badge: usize) u.Rect {
    const p = pal();
    const r = u.Rect{ .x = x, .y = cy - z(btn_w) / 2, .w = z(btn_w), .h = z(btn_w) };
    const hot = v.hover != null and v.hover.? == v.nhits;
    if (on) draw.fillRound(r, look.radius.control, p.accent, 0.18) else draw.fillRound(r, look.radius.control, if (hot) p.surface_hover else p.surface, 1);
    draw.symbolAt(sym, r.x + r.w / 2, cy, z(15), look.weight.regular, if (on) p.accent else p.secondary, 1);
    if (badge > 0) {
        var nb: [8]u8 = undefined;
        const t = std.fmt.bufPrint(&nb, "{d}", .{badge}) catch "";
        const size = z(look.font.caption);
        const pw = @max(draw.pillWidth(t, size, z(5)), z(16));
        draw.pill(.{ .x = r.x + r.w - pw + z(4), .y = r.y - z(5), .w = pw, .h = z(16) }, t, size, p.accent, 1, p.background);
    }
    hit(v, r, act, arg);
    return r;
}

fn sourceColor(s: art.Source) theme.Color {
    return switch (s) {
        .kiro => pal().accent,
        .claude => pal().group[4],
        .web => pal().group[2],
    };
}

fn drawBadge(x: f64, cy: f64, label: []const u8, c: theme.Color) f64 {
    const size = z(look.font.caption);
    const w = draw.pillWidth(label, size, z(7));
    draw.pill(.{ .x = x, .y = cy - z(9), .w = w, .h = z(18) }, label, size, c, 0.18, c);
    return w + z(6);
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const v = vOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    v.size = .{ .w = b.w, .h = b.h };
    v.nhits = 0;
    const p = pal();
    draw.fillRect(b, p.background, 1);
    if (v.open) return drawViewer(v, b, p);
    drawSidebar(v, b, p);
    drawLibrary(v, b, p);
}

fn sideRow(v: *View, y: f64, label: []const u8, count: ?usize, on: bool, act: Act, arg: usize, indent: f64, p: theme.Palette) void {
    const r = u.Rect{ .x = z(8), .y = y, .w = z(side_w) - z(16), .h = z(row_h) - 2 };
    if (on) draw.fillRound(r, look.radius.chip, p.accent, 0.16);
    const cy = y + z(row_h) / 2 - 1;
    draw.textMid(label, r.x + z(10) + indent, cy, r.w - z(56) - indent, z(look.font.body), if (on) p.accent else p.text, if (on) .medium else .regular);
    if (count) |c| {
        var nb: [16]u8 = undefined;
        const t = std.fmt.bufPrint(&nb, "{d}", .{c}) catch "";
        const tw = draw.textWidth(t, z(look.font.caption), .regular);
        draw.textMid(t, r.x + r.w - tw - z(8), cy, tw + 4, z(look.font.caption), p.tertiary, .regular);
    }
    if (y + r.h > 0 and y < v.size.h) hit(v, r, act, arg);
}

/// A section header that folds its rows away: a chevron, the name and how many rows are inside.
fn sideHead(v: *View, y: f64, label: []const u8, count: usize, open: bool, act: Act, p: theme.Palette) void {
    const r = u.Rect{ .x = z(8), .y = y, .w = z(side_w) - z(16), .h = z(row_h) - 2 };
    const cy = y + z(row_h) / 2 - 1;
    draw.symbolAt(if (open) "chevron.down" else "chevron.right", r.x + z(14), cy, z(10), look.weight.regular, p.tertiary, 1);
    draw.textMid(label, r.x + z(28), cy, r.w - z(70), z(look.font.label), p.secondary, .semibold);
    var nb: [16]u8 = undefined;
    const t = std.fmt.bufPrint(&nb, "{d}", .{count}) catch "";
    const tw = draw.textWidth(t, z(look.font.caption), .regular);
    draw.textMid(t, r.x + r.w - tw - z(8), cy, tw + 4, z(look.font.caption), p.tertiary, .regular);
    if (y + r.h > 0 and y < v.size.h) hit(v, r, act, 0);
}

/// A compact sidebar action: icon, label, and a short right-aligned status (last sync time, "Syncing...").
fn webSideRow(v: *View, y: f64, label: []const u8, right: []const u8, sym: [:0]const u8, act: Act, p: theme.Palette) void {
    const r = u.Rect{ .x = z(8), .y = y, .w = z(side_w) - z(16), .h = z(row_h) - 2 };
    const cy = y + z(row_h) / 2 - 1;
    const hot = v.hover != null and v.hover.? == v.nhits;
    const pressed = hot and claudeweb.clicked_ms != 0 and applog.nowMs() -% claudeweb.clicked_ms < 250;
    if (pressed) draw.fillRound(r, look.radius.chip, p.accent, 0.25) else if (hot) draw.fillRound(r, look.radius.chip, p.surface_hover, 1);
    draw.symbolAt(sym, r.x + z(18), cy, z(12), look.weight.regular, p.secondary, 1);
    const rw = draw.textWidth(right, z(look.font.caption), .regular);
    draw.textMid(label, r.x + z(34), cy, r.w - z(44) - rw, z(look.font.label), p.secondary, .regular);
    draw.textMid(right, r.x + r.w - rw - z(8), cy, rw + 4, z(look.font.caption), if (claudeweb.busy) p.accent else p.tertiary, .regular);
    if (y + r.h > 0 and y < v.size.h) hit(v, r, act, 0);
}

fn drawSidebar(v: *View, b: u.Rect, p: theme.Palette) void {
    const sw = z(side_w);
    draw.fillRect(.{ .x = 0, .y = 0, .w = sw, .h = b.h }, p.surface, 1);
    draw.fillRect(.{ .x = sw - look.stroke.hairline, .y = 0, .w = look.stroke.hairline, .h = b.h }, p.text, look.alpha.border);
    draw.saveState();
    draw.clipRound(.{ .x = 0, .y = 0, .w = sw, .h = b.h }, 0);
    defer draw.restoreState();
    const c = art.counts(index.entries, &store);
    var y: f64 = z(14) - v.side_scroll;
    const rh = z(row_h);
    draw.textMid("Artifacts", z(18), y + rh / 2, sw, z(look.font.title2), p.text, .rounded_semibold);
    y += rh + z(8);
    sideRow(v, y, "All artifacts", c.all, v.sel == .all, .sec_all, 0, 0, p);
    y += rh;
    sideRow(v, y, "Inbox", c.inbox, v.sel == .inbox, .sec_inbox, 0, 0, p);
    y += rh;
    sideRow(v, y, "Starred", c.starred, v.sel == .starred, .sec_starred, 0, 0, p);
    y += rh;
    sideRow(v, y, "Archive", c.archive, v.sel == .archive, .sec_archive, 0, 0, p);
    y += rh + z(6);
    // The sources under All, with their own counts.
    sideRow(v, y, "Kiro", c.kiro, v.sel == .kiro, .sec_kiro, 0, z(14), p);
    y += rh;
    sideRow(v, y, "Claude", c.claude, v.sel == .claude, .sec_claude, 0, z(14), p);
    y += rh;
    sideRow(v, y, "Web", c.web, v.sel == .web, .sec_web, 0, z(14), p);
    y += rh;
    y += z(6);
    // One folder tree for all three sources. A folder holds references: the files stay where their source keeps them.
    const folders_open = v.side_folders_open or v.sel == .folder;
    sideHead(v, y, "Folders", v.folders.len, folders_open, .tog_folders, p);
    y += rh;
    if (folders_open) {
        if (v.folders.len == 0) {
            draw.textMid("None yet. ... menu > New folder.", z(18), y + rh / 2, sw - z(28), z(look.font.caption), p.tertiary, .regular);
            y += rh;
        }
        for (v.folders, 0..) |f, i| {
            const name = std.fs.path.basename(f.path);
            const on = v.sel == .folder and std.mem.eql(u8, v.sel_folder[0..v.sel_flen], f.path);
            sideRow(v, y, name, f.count, on, .sec_folder, i, @as(f64, @floatFromInt(f.depth)) * z(14), p);
            y += rh;
        }
    }
    y += z(10);
    // claude.ai: sign-in state and sync, always at hand.
    const signed = claudeweb.isSignedIn();
    webSideRow(v, y, if (signed) "claude.ai: signed in" else "Sign in to claude.ai", if (signed and !claudeweb.busy) "Sync now" else "", "person.crop.circle", if (signed) .web_sync_side else .web_signin_side, p);
    y += rh;
    var tbuf: [40]u8 = undefined;
    var sbuf: [48]u8 = undefined;
    const spin = "\u{280B}\u{2819}\u{2839}\u{2838}\u{283C}\u{2834}\u{2826}\u{2827}\u{2807}\u{280F}";
    const fi: usize = @intCast((applog.nowMs() / 100) % 10);
    var pbuf: [40]u8 = undefined;
    const when: []const u8 = if (claudeweb.progressText(&pbuf, true)) |t| t else switch (claudeweb.runState()) {
        .checking => std.fmt.bufPrint(&sbuf, "{s} Checking...", .{spin[fi * 3 ..][0..3]}) catch "Checking...",
        .syncing => std.fmt.bufPrint(&sbuf, "{s} Syncing...", .{spin[fi * 3 ..][0..3]}) catch "Syncing...",
        .idle => if (claudeweb.last_sync > 0)
            std.fmt.bufPrint(&sbuf, "{s}{s}", .{ if (claudeweb.last_was_check) "checked " else "", history.ageText(&tbuf, fsutil.now(), claudeweb.last_sync) }) catch "synced"
        else
            "never",
    };
    if (claudeweb.busy and !spin_armed) {
        spin_armed = true;
        u.onMainAfter(100, null, spinTick);
    }
    webSideRow(v, y, "Sync claude.ai", when, "arrow.triangle.2.circlepath", .web_sync_side, p);
    y += rh + z(10);
    v.side_max = @max(0, y + v.side_scroll - b.h);
}

fn kindSymbol(e: art.Entry) [:0]const u8 {
    return switch (e.render) {
        .image => "photo",
        .markdown => "doc.plaintext",
        .html => if (e.source == .web) "globe" else "doc.richtext",
        .text => "doc.text",
    };
}

fn ageOf(buf: []u8, e: art.Entry) []const u8 {
    return history.ageText(buf, fsutil.now(), e.mtime);
}

fn hostOf(url: []const u8) []const u8 {
    const rest = if (std.mem.startsWith(u8, url, "https://")) url["https://".len..] else url;
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    return rest[0..end];
}

fn drawLibrary(v: *View, b: u.Rect, p: theme.Palette) void {
    const x0 = z(side_w);
    const w = b.w - x0;
    const cy = z(tool_h) / 2;
    // Toolbar: the search well, then two buttons.
    const btns = 2 * z(btn_w) + z(8) + z(12);
    const well = u.Rect{ .x = x0 + z(12), .y = (z(tool_h) - z(32)) / 2, .w = @max(w - z(12) - btns - z(12), 60), .h = z(32) };
    draw.fillRound(well, look.radius.control, p.surface, 1);
    draw.symbolAt("magnifyingglass", well.x + z(16), well.y + well.h / 2, z(look.font.label), look.weight.regular, p.tertiary, 1);
    const nf = filtersOf(v).count();
    var bx = well.x + well.w + z(12);
    v.sf_rect = iconBtn(v, bx, cy, "line.3.horizontal.decrease", .sortfilter, 0, nf > 0, nf);
    bx += z(btn_w) + z(8);
    v.more_rect = iconBtn(v, bx, cy, "ellipsis", .more, 0, false, 0);
    // Heading: where you are, how many, and how it is ordered.
    var tb: [100]u8 = undefined;
    var hb: [260]u8 = undefined;
    const sort = store.prefs.sort;
    const head = std.fmt.bufPrint(&hb, "{s}  \u{b7}  {d} item{s}  \u{b7}  {s} {s}", .{
        selTitle(v, &tb),                            v.visible.len,
        if (v.visible.len == 1) "" else "s",         sort.key.label(),
        if (sort.desc) "\u{2193}" else "\u{2191}",
    }) catch "";
    const hy = z(tool_h) + z(head_h) / 2 - 2;
    draw.textMid(head, x0 + z(16), hy, w - z(32), z(look.font.label), p.secondary, .medium);
    var rx = b.w - z(16);
    if (nf > 0) {
        var lb: [40]u8 = undefined;
        const label = std.fmt.bufPrint(&lb, "Clear filters ({d})", .{nf}) catch "Clear filters";
        const cw = chipWidth(null, label);
        rx -= cw;
        _ = chip(v, rx, hy, b.w, null, label, .clear_filters, 0, .on);
        rx -= z(10);
    }
    if (v.note_len > 0) {
        const tw = draw.textWidth(v.note[0..v.note_len], z(look.font.caption), .regular);
        draw.textMid(v.note[0..v.note_len], rx - tw, hy, tw + 4, z(look.font.caption), p.accent, .regular);
    }
    const top = z(tool_h) + z(head_h);
    draw.fillRect(.{ .x = x0, .y = top - look.stroke.hairline, .w = w, .h = look.stroke.hairline }, p.text, look.alpha.border);
    const area = u.Rect{ .x = x0, .y = top, .w = w, .h = @max(b.h - top, 1) };
    draw.saveState();
    draw.clipRound(area, 0);
    defer draw.restoreState();
    if (v.visible.len == 0) return drawEmpty(v, area, p);
    if (store.prefs.grid) drawGrid(v, area, p) else drawList(v, area, p);
}

fn drawEmpty(v: *View, area: u.Rect, p: theme.Palette) void {
    const filtered = filtersOf(v).count() > 0;
    const msg: []const u8 = if (v.qlen > 0 or filtered) "Nothing matches the search and filters." else if (index.entries.len == 0 and scanning) "Reading Kiro and Claude folders..." else if (v.sel == .inbox) "The Inbox is empty." else if (v.sel == .web) "No web pages yet. ... > Add web artifacts saves a page by its address. Your claude.ai artifacts are under Claude."else if (v.sel == .claude) "No claude.ai artifacts yet. Use ... > Sign in to claude.ai, close that window, then ... > Sync claude.ai now." else "Nothing here yet.";
    draw.textMid(msg, area.x + z(24), area.y + z(40), area.w - z(48), z(look.font.body), p.tertiary, .regular);
}

fn metaLine(buf: []u8, e: art.Entry) []const u8 {
    var ab: [24]u8 = undefined;
    const folder = if (store.get(e.id)) |m| (m.folder orelse e.folder) else e.folder;
    const where: []const u8 = if (folder.len > 0) folder else if (e.project.len > 0) e.project else if (e.source == .web and e.url.len > 0) hostOf(e.url) else "Inbox";
    if (e.version > 0) return std.fmt.bufPrint(buf, "{s}  \u{b7}  v{d}  \u{b7}  {s}", .{ where, e.version, ageOf(&ab, e) }) catch where;
    return std.fmt.bufPrint(buf, "{s}  \u{b7}  {s}", .{ where, ageOf(&ab, e) }) catch where;
}

fn drawChips(v: *View, e: art.Entry, x: f64, cy: f64, right: f64, p: theme.Palette) void {
    _ = v;
    var cx = x;
    if (cx + 40 > right) return;
    cx += drawBadge(cx, cy, e.source.label(), sourceColor(e.source));
    if (e.also) |s| if (cx + 70 < right) {
        var lb: [24]u8 = undefined;
        cx += drawBadge(cx, cy, std.fmt.bufPrint(&lb, "also in {s}", .{s.label()}) catch "also in", p.tertiary);
    };
    if (e.isMissing() and cx + 60 < right) cx += drawBadge(cx, cy, "missing", p.danger);
    if (e.stub and cx + 110 < right) cx += drawBadge(cx, cy, "Not downloaded", p.warning);
    if (e.source == .kiro and e.auto_registered and !e.pinned and e.folder.len == 0 and cx + 100 < right) {
        if (!(store.get(e.id) != null and (store.get(e.id).?.kept or store.get(e.id).?.folder != null))) cx += drawBadge(cx, cy, "may be pruned by Kiro", p.warning);
    }
}

/// The star and more buttons of a card or row. The star shows when starred, hovered or selected; more only when
/// hovered or selected. Their hits come after the card's, so they win.
fn drawRowButtons(v: *View, i: usize, e: art.Entry, right: f64, cy: f64, active: bool, p: theme.Palette) void {
    const starred = art.isStarred(&store, e) or e.pinned;
    if (active) {
        const mr = u.Rect{ .x = right - z(46), .y = cy - z(11), .w = z(22), .h = z(22) };
        const hot = v.hover != null and v.hover.? == v.nhits;
        if (hot) draw.fillRound(mr, look.radius.chip, p.surface_hover, 1);
        draw.symbolAt("ellipsis", mr.x + mr.w / 2, cy, z(13), look.weight.regular, p.secondary, 1);
        hit(v, mr, .card_more, i);
    }
    if (active or starred) {
        const sr = u.Rect{ .x = right - z(22), .y = cy - z(11), .w = z(22), .h = z(22) };
        draw.symbolAt(if (starred) "star.fill" else "star", sr.x + sr.w / 2, cy, z(13), look.weight.regular, if (starred) p.warning else p.tertiary, 1);
        hit(v, sr, .card_star, i);
    }
}

fn drawGrid(v: *View, area: u.Rect, p: theme.Palette) void {
    const gap = z(12);
    const cw = z(236);
    const ch = z(168);
    const inner = area.w - 2 * z(16);
    const cols: usize = @max(1, @as(usize, @intFromFloat(@floor((inner + gap) / (cw + gap)))));
    v.cols = cols;
    v.row_pitch = ch + gap;
    const rows = (v.visible.len + cols - 1) / cols;
    const total = @as(f64, @floatFromInt(rows)) * (ch + gap) + z(16);
    v.max_scroll = @max(0, total - area.h);
    v.scroll = std.math.clamp(v.scroll, 0, v.max_scroll);
    const cwf = @min(cw + (inner - @as(f64, @floatFromInt(cols)) * (cw + gap) + gap) / @as(f64, @floatFromInt(cols)), cw * 1.6);
    for (v.visible, 0..) |ei, i| {
        const col_i = i % cols;
        const row_i = i / cols;
        const r = u.Rect{
            .x = area.x + z(16) + @as(f64, @floatFromInt(col_i)) * (cwf + gap),
            .y = area.y + z(12) + @as(f64, @floatFromInt(row_i)) * (ch + gap) - v.scroll,
            .w = cwf,
            .h = ch,
        };
        if (r.y + r.h < area.y or r.y > area.y + area.h) continue;
        const e = index.entries[ei];
        const on = v.lit != null and v.lit.? == i;
        const hov = v.hov_card != null and v.hov_card.? == i;
        draw.fillRound(r, look.radius.panel, if (on or hov) p.surface_raised else p.surface, 1);
        draw.strokeRound(r, look.radius.panel, if (on) p.accent else p.text, if (on) 0.7 else look.alpha.border, if (on) look.stroke.emphasis else look.stroke.hairline);
        // The preview, then the name, where it sits and the source.
        drawThumb(artthumb.lookup(e, guardWhy() != null), e, .{ .x = r.x + z(8), .y = r.y + z(8), .w = r.w - z(16), .h = z(80) }, p);
        draw.textMid(art.displayTitle(&store, e), r.x + z(14), r.y + z(106), r.w - z(28), z(look.font.body), p.text, .rounded_semibold);
        var mb: [160]u8 = undefined;
        draw.textMid(metaLine(&mb, e), r.x + z(14), r.y + z(127), r.w - z(28), z(look.font.caption), p.secondary, .regular);
        drawChips(v, e, r.x + z(14), r.y + z(149), r.x + r.w - z(10), p);
        hit(v, r, .card, i);
        // The buttons sit on the preview: a backing keeps them readable on any picture.
        const starred = art.isStarred(&store, e) or e.pinned;
        if (on or hov) draw.fillRound(.{ .x = r.x + r.w - z(60), .y = r.y + z(13), .w = z(52), .h = z(22) }, look.radius.chip, p.surface_raised, 0.92) else if (starred) draw.fillRound(.{ .x = r.x + r.w - z(30), .y = r.y + z(13), .w = z(22), .h = z(22) }, look.radius.chip, p.surface_raised, 0.92);
        drawRowButtons(v, i, e, r.x + r.w - z(8), r.y + z(24), on or hov, p);
    }
}

/// A card's preview box: the made preview, or the kind's symbol while there is none (queued, paused, failed).
fn drawThumb(t: artthumb.Thumb, e: art.Entry, r: u.Rect, p: theme.Palette) void {
    draw.fillRound(r, look.radius.chip, p.background, 1);
    draw.saveState();
    draw.clipRound(r, look.radius.chip);
    switch (if (e.stub) artthumb.Thumb.none else t) {
        .image => |img| {
            const sz = u.obj(img).getProperty(u.Size, "size");
            if (sz.w >= 1 and sz.h >= 1) {
                const k = @min((r.w - z(8)) / sz.w, (r.h - z(8)) / sz.h);
                const dw = sz.w * k;
                const dh = sz.h * k;
                u.obj(img).msgSend(void, "drawInRect:fromRect:operation:fraction:respectFlipped:hints:", .{
                    u.Rect{ .x = r.x + (r.w - dw) / 2, .y = r.y + (r.h - dh) / 2, .w = dw, .h = dh }, u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 2), @as(f64, 1), true, @as(?*anyopaque, null),
                });
            }
        },
        .text => |txt| {
            var it = std.mem.splitScalar(u8, txt, '\n');
            var n: usize = 0;
            while (artpreview.nextLine(&it)) |l| : (n += 1) {
                if (n >= 6) break;
                const cy = r.y + z(14) + @as(f64, @floatFromInt(n)) * z(12.5);
                draw.textMid(l.text, r.x + z(10), cy, r.w - z(20), z(look.font.caption), if (l.heading) p.text else p.secondary, if (l.heading) .semibold else .regular);
            }
            if (n == 0) drawKind(e, r, p);
        },
        .none => drawKind(e, r, p),
    }
    draw.restoreState();
    draw.strokeRound(r, look.radius.chip, p.text, look.alpha.border, look.stroke.hairline);
}

fn drawKind(e: art.Entry, r: u.Rect, p: theme.Palette) void {
    draw.symbolAt(kindSymbol(e), r.x + r.w / 2, r.y + r.h / 2 - z(8), z(26), look.weight.regular, p.tertiary, 1);
    draw.textMid(if (e.stub) "Not downloaded" else e.kind, r.x + z(10), r.y + r.h - z(14), r.w - z(20), z(look.font.caption), p.tertiary, .regular);
}

fn drawList(v: *View, area: u.Rect, p: theme.Palette) void {
    const rh = z(44);
    v.cols = 1;
    v.row_pitch = rh;
    const total = @as(f64, @floatFromInt(v.visible.len)) * rh + z(16);
    v.max_scroll = @max(0, total - area.h);
    v.scroll = std.math.clamp(v.scroll, 0, v.max_scroll);
    for (v.visible, 0..) |ei, i| {
        const r = u.Rect{ .x = area.x + z(8), .y = area.y + z(8) + @as(f64, @floatFromInt(i)) * rh - v.scroll, .w = area.w - z(16), .h = rh - 2 };
        if (r.y + r.h < area.y or r.y > area.y + area.h) continue;
        const e = index.entries[ei];
        const on = v.lit != null and v.lit.? == i;
        const hov = v.hov_card != null and v.hov_card.? == i;
        if (on) draw.fillRound(r, look.radius.control, p.accent, 0.14) else if (hov) draw.fillRound(r, look.radius.control, p.surface, 1);
        const cy = r.y + r.h / 2;
        draw.symbolAt(kindSymbol(e), r.x + z(20), cy, z(14), look.weight.regular, p.secondary, 1);
        const tw = @max(r.w * 0.34, z(160));
        draw.textMid(art.displayTitle(&store, e), r.x + z(40), cy - z(7), tw, z(look.font.body), p.text, .medium);
        var mb: [160]u8 = undefined;
        draw.textMid(metaLine(&mb, e), r.x + z(40), cy + z(9), tw, z(look.font.caption), p.secondary, .regular);
        drawChips(v, e, r.x + z(40) + tw + z(12), cy, r.x + r.w - z(60), p);
        hit(v, r, .card, i);
        drawRowButtons(v, i, e, r.x + r.w - z(8), cy, on or hov, p);
    }
}

fn drawViewer(v: *View, b: u.Rect, p: theme.Palette) void {
    const cy = z(bar1_h) / 2;
    const ei = target(v) orelse {
        const msg: []const u8 = if (v.fixed) "This artifact is not in the index yet. Reading the folders..." else "This artifact is no longer in the index.";
        draw.textMid(msg, z(24), z(bar1_h) + z(40), b.w - z(48), z(look.font.body), p.tertiary, .regular);
        if (!v.fixed) _ = chip(v, z(16), cy, b.w, "chevron.left", "Artifacts", .back, 0, .normal);
        return;
    };
    const e = index.entries[ei];
    // The buttons on the right, from the right edge: more, share, versions, scripts, star.
    var rx = b.w - z(12);
    rx -= z(btn_w);
    _ = iconBtn(v, rx, cy, "ellipsis", .v_more, 0, false, 0);
    rx -= z(6);
    const sw = chipWidth("square.and.arrow.up", "Share");
    rx -= sw;
    _ = chip(v, rx, cy, b.w, "square.and.arrow.up", "Share", .v_share, 0, .normal);
    rx -= z(6);
    if (v.versions.len > 1) {
        const vw = chipWidth("clock.arrow.circlepath", "Versions");
        rx -= vw;
        _ = chip(v, rx, cy, b.w, "clock.arrow.circlepath", "Versions", .v_versions, 0, if (v.diff_on or v.ver_sel > 0) .on else .normal);
        rx -= z(6);
    }
    if (e.render == .html and e.source != .kiro) {
        rx -= z(btn_w);
        _ = iconBtn(v, rx, cy, "play", .v_scripts, 0, store.isTrusted(&e.hash), 0);
        rx -= z(6);
    }
    const starred = art.isStarred(&store, e);
    rx -= z(btn_w);
    _ = iconBtn(v, rx, cy, if (starred) "star.fill" else "star", .v_star, 0, starred, 0);
    rx -= z(10);
    // The left: back, title, badges.
    var cx: f64 = z(16);
    if (!v.fixed) cx += chip(v, cx, cy, b.w, "chevron.left", "Artifacts", .back, 0, .normal) + z(6);
    const title = art.displayTitle(&store, e);
    const badges_w = z(130);
    const title_w = @max(@min(rx - cx - badges_w, draw.textWidth(title, z(look.font.body), .rounded_semibold) + 4), 60);
    draw.textMid(title, cx, cy, title_w, z(look.font.body), p.text, .rounded_semibold);
    cx += title_w + z(10);
    if (cx + z(60) < rx) cx += drawBadge(cx, cy, e.source.label(), sourceColor(e.source));
    if (e.isMissing() and cx + z(60) < rx) cx += drawBadge(cx, cy, "missing", p.danger);
    if (v.note_len > 0) {
        const tw = draw.textWidth(v.note[0..v.note_len], z(look.font.caption), .regular);
        if (cx + tw < rx) draw.textMid(v.note[0..v.note_len], rx - tw, cy, tw + 4, z(look.font.caption), p.accent, .regular);
    }
    const y = z(bar1_h);
    draw.fillRect(.{ .x = 0, .y = y - look.stroke.hairline, .w = b.w, .h = look.stroke.hairline }, p.text, look.alpha.border);
    if (v.web == null) {
        const msg: []const u8 = if (web.rulesFailed()) "The page was not opened: the network block could not be set up." else if (v.pending_load) "Preparing the sandbox..." else "";
        draw.textMid(msg, z(24), y + z(40), b.w - z(48), z(look.font.body), p.tertiary, .regular);
    }
}

// Opening and closing the viewer

fn closeViewer(v: *View) void {
    if (v.web) |wv| {
        web.release(wv);
        wv.msgSend(void, "removeFromSuperview", .{});
        v.web = null;
    }
    if (v.varena) |*a| a.deinit();
    v.varena = null;
    v.versions = &.{};
    v.open = false;
    v.pending_load = false;
    v.diff_on = false;
    v.ver_sel = 0;
}

fn openEntry(v: *View, ei: usize) void {
    const e = index.entries[ei];
    if (e.id.len > max_id) return;
    closeViewer(v);
    @memcpy(v.open_id[0..e.id.len], e.id);
    v.open_len = e.id.len;
    v.open = true;
    v.varena = std.heap.ArenaAllocator.init(gpa);
    v.versions = artscan.versionsOf(v.varena.?.allocator(), gpa, support_dir orelse "", e);
    v.note_len = 0;
    loadPage(v);
    layoutSubviews(v);
    focus(v);
}

fn rulesReady() void {
    for (live.items) |v| if (v.open and v.pending_load) {
        loadPage(v);
        layoutSubviews(v);
    };
}

fn cssVars(a: std.mem.Allocator) ![]u8 {
    const p = pal();
    var out: std.ArrayList(u8) = .empty;
    var b: [10][7]u8 = undefined;
    try out.print(a, ":root{{--bg:{s};--background:{s};--text:{s};--fg:{s};--surface:{s};--surface-hover:{s};--raised:{s};--secondary:{s};--tertiary:{s};--accent:{s};--danger:{s};--border:rgba(128,128,128,.25);color-scheme:{s}}}", .{
        p.background.hex(&b[0]),  p.background.hex(&b[1]), p.text.hex(&b[2]),      p.text.hex(&b[3]),
        p.surface.hex(&b[4]),     p.surface_hover.hex(&b[5]), p.surface_raised.hex(&b[6]), p.secondary.hex(&b[7]),
        p.tertiary.hex(&b[8]),    p.accent.hex(&b[9]),     p.danger.hex(&b[0]),    if (p.is_light) "light" else "dark",
    });
    return out.toOwnedSlice(a);
}

fn readPath(a: std.mem.Allocator, path: []const u8) ?[]u8 {
    const pz = a.dupeSentinel(u8, path, 0) catch return null;
    defer a.free(pz);
    return fsutil.readFile(a, pz, 24 << 20);
}

fn pageFor(v: *View, e: art.Entry, ver_path: []const u8) ?objc.Object {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const css = cssVars(a) catch return null;
    // The version being shown, or the one before it for a diff.
    if (v.diff_on and v.ver_sel + 1 < v.versions.len) {
        const old = readPath(a, v.versions[v.ver_sel + 1].path) orelse return null;
        const new = readPath(a, ver_path) orelse return null;
        var page: std.ArrayList(u8) = .empty;
        artrender.pageStart(&page, a, css) catch return null;
        artrender.diffToHtml(&page, a, old, new, v.versions[v.ver_sel + 1].label, v.versions[v.ver_sel].label) catch return null;
        artrender.pageEnd(&page, a) catch return null;
        return web.buildArtifactHtml(page.items, false);
    }
    switch (e.render) {
        .html => {
            if (e.source == .kiro) return web.buildArtifactFile(ver_path, e.root, css);
            const bytes = readPath(a, ver_path) orelse return null;
            var page: std.ArrayList(u8) = .empty;
            const snippet = std.fmt.allocPrint(a, "<style>{s}</style>", .{css}) catch return null;
            artrender.injectHead(&page, a, bytes, snippet) catch return null;
            return web.buildArtifactHtml(page.items, store.isTrusted(&e.hash));
        },
        .markdown => {
            const bytes = readPath(a, ver_path) orelse return null;
            var page: std.ArrayList(u8) = .empty;
            artrender.pageStart(&page, a, css) catch return null;
            artrender.markdownToHtml(&page, a, bytes) catch return null;
            artrender.pageEnd(&page, a) catch return null;
            return web.buildArtifactHtml(page.items, false);
        },
        .image => {
            const bytes = readPath(a, ver_path) orelse return null;
            var page: std.ArrayList(u8) = .empty;
            artrender.pageStart(&page, a, css) catch return null;
            artrender.imagePage(&page, a, bytes, art.extOf(ver_path)) catch return null;
            artrender.pageEnd(&page, a) catch return null;
            return web.buildArtifactHtml(page.items, false);
        },
        .text => {
            const bytes = readPath(a, ver_path) orelse return null;
            var page: std.ArrayList(u8) = .empty;
            artrender.pageStart(&page, a, css) catch return null;
            artrender.textPage(&page, a, bytes) catch return null;
            artrender.pageEnd(&page, a) catch return null;
            return web.buildArtifactHtml(page.items, false);
        },
    }
}

fn loadPage(v: *View) void {
    if (v.web) |wv| {
        web.release(wv);
        wv.msgSend(void, "removeFromSuperview", .{});
        v.web = null;
    }
    const ei = target(v) orelse return;
    const e = index.entries[ei];
    if (!web.rulesReady()) {
        v.pending_load = !web.rulesFailed();
        web.ensureRules();
        return;
    }
    v.pending_load = false;
    const ver_path = if (v.ver_sel < v.versions.len) v.versions[v.ver_sel].path else e.path;
    const wv = pageFor(v, e, ver_path) orelse {
        setNote(v, "The file could not be read.", .{});
        return;
    };
    v.web = wv;
    v.view.msgSend(void, "addSubview:", .{wv.value});
}

// Mouse and keys

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(v: *View, p: u.Point) ?usize {
    var i = v.nhits;
    while (i > 0) {
        i -= 1;
        if (inRect(v.hits[i].r, p)) return i;
    }
    return null;
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = vOf(self) orelse return;
    const h = hitAt(v, pointOf(self, ev));
    var card: ?usize = null;
    if (h) |i| switch (v.hits[i].act) {
        .card, .card_star, .card_more => card = v.hits[i].arg,
        else => {},
    };
    if (h != v.hover or card != v.hov_card) {
        v.hover = h;
        v.hov_card = card;
        v.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const v = vOf(self) orelse return;
    if (v.hover != null or v.hov_card != null) {
        v.hover = null;
        v.hov_card = null;
        v.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = vOf(self) orelse return;
    if (v.open) return;
    const p = pointOf(self, ev);
    const dy = u.obj(ev).getProperty(f64, "scrollingDeltaY");
    if (p.x < z(side_w)) {
        v.side_scroll = std.math.clamp(v.side_scroll - dy, 0, v.side_max);
    } else {
        v.scroll = std.math.clamp(v.scroll - dy, 0, v.max_scroll);
    }
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = vOf(self) orelse return;
    const w = winOf(v) orelse return;
    focus(v);
    const clicks = u.obj(ev).getProperty(i64, "clickCount");
    const i = hitAt(v, pointOf(self, ev)) orelse return;
    const h = v.hits[i];
    v.note_len = 0;
    switch (h.act) {
        .sec_all => select(v, .all),
        .sec_inbox => select(v, .inbox),
        .sec_starred => select(v, .starred),
        .sec_archive => select(v, .archive),
        .sec_kiro => select(v, .kiro),
        .sec_claude => select(v, .claude),
        .sec_web => select(v, .web),
        .sec_folder => if (h.arg < v.folders.len) {
            const f = v.folders[h.arg].path;
            const n = @min(f.len, v.sel_folder.len);
            @memcpy(v.sel_folder[0..n], f[0..n]);
            v.sel_flen = n;
            select(v, .folder);
        },
        .web_signin_side => claudeweb.signIn(),
        .web_sync_side => claudeweb.sync(),
        .tog_folders => v.side_folders_open = !(v.side_folders_open or v.sel == .folder),
        .card => {
            v.lit = h.arg;
            if (clicks >= 2 and h.arg < v.visible.len) return openFrom(v, w, v.visible[h.arg]);
        },
        .card_star => if (h.arg < v.visible.len) {
            v.lit = h.arg;
            toggleStar(index.entries[v.visible[h.arg]]);
        },
        .card_more => if (h.arg < v.visible.len) {
            v.lit = h.arg;
            showItemMenu(v, w, v.visible[h.arg], .{ .x = h.r.x, .y = h.r.y + h.r.h + z(2) }, false);
        },
        .sortfilter => showSortFilter(v, w),
        .more => showMore(v, w),
        .clear_filters => {
            clearFilters(v);
            v.scroll = 0;
            refresh(v);
        },
        .back => {
            closeViewer(v);
            layoutSubviews(v);
        },
        .v_star => if (target(v)) |ei| toggleStar(index.entries[ei]),
        .v_scripts => if (target(v)) |ei| doItem(v, w, ei, M.scripts),
        .v_versions => showVersions(v, w, .{ .x = h.r.x, .y = h.r.y + h.r.h + z(4) }),
        .v_share => if (target(v)) |ei| showShare(v, w, ei, .{ .x = h.r.x, .y = h.r.y + h.r.h + z(4) }),
        .v_more => if (target(v)) |ei| showItemMenu(v, w, ei, .{ .x = h.r.x, .y = h.r.y + h.r.h + z(4) }, true),
        .none => {},
    }
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn rightMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = vOf(self) orelse return;
    const w = winOf(v) orelse return;
    focus(v);
    const pt = pointOf(self, ev);
    const i = hitAt(v, pt) orelse {
        if (!v.open and pt.x > z(side_w)) showSpaceMenu(v, w, pt);
        return;
    };
    const h = v.hits[i];
    switch (h.act) {
        .card, .card_star, .card_more => if (h.arg < v.visible.len) {
            v.lit = h.arg;
            showItemMenu(v, w, v.visible[h.arg], pt, false);
        },
        .sec_folder => showFolderMenu(v, w, h.arg, pt),
        else => {},
    }
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn select(v: *View, s: Sel) void {
    v.sel = s;
    v.scroll = 0;
    v.lit = null;
    refresh(v);
}

fn toggleStar(e: art.Entry) void {
    store.setStarred(e.id, !art.isStarred(&store, e)) catch {};
    commit();
}

fn copyPend(v: *View, e: art.Entry) void {
    const n = @min(e.id.len, max_id);
    @memcpy(v.pend_id[0..n], e.id[0..n]);
    v.pend_len = n;
}

fn pendIndex(v: *View) ?usize {
    return findId(v.pend_id[0..v.pend_len]);
}

// Menus. A menu tag says what to do; the artifact it is about is `pend_id`.

const M = struct {
    const open: i64 = 1;
    const star: i64 = 2;
    const rename: i64 = 3;
    const tags: i64 = 4;
    const folder: i64 = 5;
    const keep: i64 = 6;
    const archive: i64 = 7;
    const remove: i64 = 8;
    const scripts: i64 = 9;
    const diff: i64 = 10;
    const x_file: i64 = 11;
    const x_zip: i64 = 12;
    const x_path: i64 = 13;
    const x_link: i64 = 14;
    const x_reveal: i64 = 15;
    const x_picker: i64 = 16;
    const x_url: i64 = 17;
    const refresh_web: i64 = 18;
    const web_copy: i64 = 19;
    const add_web: i64 = 20;
    const about_claude: i64 = 21;
    const web_signin: i64 = 39;
    const web_sync: i64 = 40;
    const web_probe: i64 = 41;
    const web_cancel: i64 = 42;
    const view_grid: i64 = 22;
    const view_list: i64 = 23;
    const rescan: i64 = 24;
    const clear: i64 = 25;
    const copy: i64 = 33;
    const paste: i64 = 34;
    const new_folder: i64 = 35;
    const unlink: i64 = 36;
    const paste_pend: i64 = 37; // paste into the folder a folder menu was opened on
    const open_pend: i64 = 38; // show the folder a folder menu was opened on
    const new_move: i64 = 39; // new folder, and move the artifact into it
    const move0: i64 = 400; // 400..439: Move to Folder, one per folder
    const starred: i64 = 26;
    const missing: i64 = 27;
    const asc: i64 = 28;
    const desc: i64 = 29;
    const kind_any: i64 = 30;
    const tag_any: i64 = 31;
    const place_any: i64 = 32;
    const sort0: i64 = 40; // 40..45
    const src0: i64 = 50; // 50..52
    const kind0: i64 = 100; // 100..139
    const tag0: i64 = 200; // 200..239
    const place0: i64 = 300; // 300..339
    const ver0: i64 = 1000;
};

const max_pick = 40;
/// The strings the filter menu offered, so a pick (a number) names the same one after the menu closed.
var pick_kinds: std.ArrayList([]u8) = .empty;
var pick_tags: std.ArrayList([]u8) = .empty;
var pick_places: std.ArrayList([]u8) = .empty;
var pick_moves: std.ArrayList([]u8) = .empty;

/// The artifact Copy took, by id: Paste files a reference to it. Never the file.
var clip_id: [max_id]u8 = undefined;
var clip_len: usize = 0;

fn resetPicks(list: *std.ArrayList([]u8)) void {
    for (list.items) |s| gpa.free(s);
    list.clearRetainingCapacity();
}

fn addPick(list: *std.ArrayList([]u8), s: []const u8) bool {
    if (list.items.len >= max_pick) return false;
    const d = gpa.dupe(u8, s) catch return false;
    list.append(gpa, d) catch {
        gpa.free(d);
        return false;
    };
    return true;
}

fn pickItems(a: std.mem.Allocator, list: []const []u8, base: i64, any_tag: i64, any_title: []const u8, current: []const u8) []const overlay.Item {
    var out: std.ArrayList(overlay.Item) = .empty;
    out.append(a, .{ .title = any_title, .checked = current.len == 0, .tag = any_tag }) catch return &.{};
    if (list.len == 0) {
        out.append(a, .{ .title = "None in use", .enabled = false }) catch {};
    } else {
        out.append(a, .{ .rule = true }) catch {};
        for (list, 0..) |s, i| out.append(a, .{ .title = s, .checked = std.ascii.eqlIgnoreCase(s, current), .tag = base + @as(i64, @intCast(i)) }) catch {};
    }
    return out.toOwnedSlice(a) catch &.{};
}

fn showSortFilter(v: *View, w: *Win) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    resetPicks(&pick_kinds);
    resetPicks(&pick_tags);
    resetPicks(&pick_places);
    if (art.kindList(gpa, index.entries, &store)) |ks| {
        defer gpa.free(ks);
        for (ks) |k| if (!addPick(&pick_kinds, k)) break;
    } else |_| {}
    if (art.tagList(gpa, index.entries, &store)) |ts| {
        defer gpa.free(ts);
        for (ts) |t| if (!addPick(&pick_tags, t)) break;
    } else |_| {}
    for (v.folders) |f| if (!addPick(&pick_places, f.path)) break;
    for (index.entries) |e| {
        if (e.project.len == 0) continue;
        var seen = false;
        for (pick_places.items) |s| if (std.mem.eql(u8, s, e.project)) {
            seen = true;
            break;
        };
        if (!seen and !addPick(&pick_places, e.project)) break;
    }
    const sort = store.prefs.sort;
    var items: std.ArrayList(overlay.Item) = .empty;
    inline for (0..6) |i| {
        const key: art.SortKey = @enumFromInt(i);
        items.append(a, .{ .title = key.label(), .checked = sort.key == key, .tag = M.sort0 + @as(i64, @intCast(i)) }) catch {};
    }
    items.append(a, .{ .rule = true }) catch {};
    items.append(a, .{ .title = "Descending", .checked = sort.desc, .tag = M.desc }) catch {};
    items.append(a, .{ .title = "Ascending", .checked = !sort.desc, .tag = M.asc }) catch {};
    items.append(a, .{ .rule = true }) catch {};
    const srcs = [_]overlay.Item{
        .{ .title = "Kiro", .checked = v.f_kiro, .tag = M.src0 },
        .{ .title = "Claude", .checked = v.f_claude, .tag = M.src0 + 1 },
        .{ .title = "Web", .checked = v.f_web, .tag = M.src0 + 2 },
    };
    items.append(a, .{ .title = "Source", .children = &srcs }) catch {};
    items.append(a, .{ .title = "Kind", .children = pickItems(a, pick_kinds.items, M.kind0, M.kind_any, "Any kind", v.f_kind[0..v.f_kind_len]) }) catch {};
    items.append(a, .{ .title = "Tag", .children = pickItems(a, pick_tags.items, M.tag0, M.tag_any, "Any tag", v.f_tag[0..v.f_tag_len]) }) catch {};
    items.append(a, .{ .title = "Folder or project", .children = pickItems(a, pick_places.items, M.place0, M.place_any, "Anywhere", v.f_place[0..v.f_place_len]) }) catch {};
    items.append(a, .{ .title = "Starred only", .checked = v.f_starred, .tag = M.starred }) catch {};
    items.append(a, .{ .title = "Missing only", .checked = v.f_missing, .tag = M.missing }) catch {};
    items.append(a, .{ .rule = true }) catch {};
    const n = filtersOf(v).count();
    const clear_title = if (n > 0) std.fmt.allocPrint(a, "Clear all filters ({d})", .{n}) catch "Clear all filters" else "Clear all filters";
    items.append(a, .{ .title = clear_title, .enabled = n > 0, .tag = M.clear }) catch {};
    overlay.showMenu(w.ns, v.view, .{ .x = v.sf_rect.x, .y = v.sf_rect.y + v.sf_rect.h + z(4) }, items.items, v, menuPick);
}

fn showMore(v: *View, w: *Win) void {
    const items = [_]overlay.Item{
        .{ .title = "Grid", .checked = store.prefs.grid, .tag = M.view_grid, .glyph = "square.grid.2x2" },
        .{ .title = "List", .checked = !store.prefs.grid, .tag = M.view_list, .glyph = "list.bullet" },
        .{ .rule = true },
        .{ .title = if (scanning) "Scanning..." else "Rescan now", .enabled = !scanning, .tag = M.rescan, .glyph = "arrow.clockwise" },
        .{ .rule = true },
        .{ .title = "New folder...", .tag = M.new_folder, .glyph = "folder.badge.plus" },
        .{ .title = "Add web artifacts...", .enabled = !web_busy, .tag = M.add_web, .glyph = "globe" },
        .{ .title = "Sign in to claude.ai...", .tag = M.web_signin, .glyph = "person.crop.circle" },
        .{ .title = switch (claudeweb.runState()) {
            .idle => "Sync claude.ai now",
            .checking => "Checking claude.ai... (click to sync now)",
            .syncing => "Cancel claude.ai sync",
        }, .enabled = true, .tag = if (claudeweb.runState() == .syncing) M.web_cancel else M.web_sync, .glyph = "arrow.triangle.2.circlepath" },
        .{ .title = "Probe claude.ai API", .tag = M.web_probe, .glyph = "stethoscope" },
        .{ .title = "About Claude web artifacts", .tag = M.about_claude, .glyph = "info.circle" },
    };
    overlay.showMenu(w.ns, v.view, .{ .x = v.more_rect.x, .y = v.more_rect.y + v.more_rect.h + z(4) }, &items, v, menuPick);
}

fn showItemMenu(v: *View, w: *Win, ei: usize, at: u.Point, in_viewer: bool) void {
    const e = index.entries[ei];
    copyPend(v, e);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const starred = art.isStarred(&store, e);
    const kept = if (store.get(e.id)) |m| m.kept else false;
    const arch = art.isArchived(&store, e);
    var items: std.ArrayList(overlay.Item) = .empty;
    if (!in_viewer) {
        items.append(a, .{ .title = "Open", .tag = M.open, .glyph = "arrow.up.right.square" }) catch {};
        items.append(a, .{ .rule = true }) catch {};
    }
    items.append(a, .{ .title = if (starred) "Remove star" else "Star", .tag = M.star, .glyph = if (starred) "star.slash" else "star" }) catch {};
    items.append(a, .{ .title = "Rename...", .tag = M.rename, .glyph = "pencil" }) catch {};
    items.append(a, .{ .title = "Tags...", .tag = M.tags, .glyph = "tag" }) catch {};
    items.append(a, .{ .rule = true }) catch {};
    // Folders: move the filing, copy a reference, paste it into the folder that is open.
    resetPicks(&pick_moves);
    const here = art.folderOf(&store, e);
    for (v.folders) |f| if (!addPick(&pick_moves, f.path)) break;
    var kids: std.ArrayList(overlay.Item) = .empty;
    for (pick_moves.items, 0..) |path, i| kids.append(a, .{ .title = path, .checked = std.mem.eql(u8, path, here), .tag = M.move0 + @as(i64, @intCast(i)) }) catch {};
    if (pick_moves.items.len > 0) kids.append(a, .{ .rule = true }) catch {};
    kids.append(a, .{ .title = "New folder...", .tag = M.new_move, .glyph = "folder.badge.plus" }) catch {};
    items.append(a, .{ .title = "Move to Folder", .glyph = "folder", .children = kids.items }) catch {};
    items.append(a, .{ .title = "Copy", .tag = M.copy, .key = "\u{2318}C", .glyph = "doc.on.doc" }) catch {};
    const can_paste = clip_len > 0 and v.sel == .folder;
    items.append(a, .{ .title = "Paste here", .tag = M.paste, .enabled = can_paste, .key = "\u{2318}V", .glyph = "doc.on.clipboard" }) catch {};
    if (v.sel == .folder and store.hasLinkIn(e.id, v.sel_folder[0..v.sel_flen])) items.append(a, .{ .title = "Remove from this folder", .tag = M.unlink, .glyph = "minus.circle" }) catch {};
    items.append(a, .{ .rule = true }) catch {};
    items.append(a, .{ .title = if (kept) "Back to the Inbox" else "Keep", .tag = M.keep, .glyph = "pin" }) catch {};
    items.append(a, .{ .title = if (arch) "Restore from archive" else "Archive", .tag = M.archive, .glyph = "archivebox" }) catch {};
    if (e.source == .web and e.url.len > 0) {
        items.append(a, .{ .title = "Refresh from the web", .tag = M.refresh_web, .enabled = !web_busy, .glyph = "arrow.clockwise" }) catch {};
    } else if (e.source == .kiro and e.url.len > 0) {
        items.append(a, .{ .title = "Save a web copy of the published page", .tag = M.web_copy, .enabled = !web_busy, .glyph = "globe" }) catch {};
    }
    items.append(a, .{ .rule = true }) catch {};
    items.append(a, .{ .title = "Remove from index", .tag = M.remove, .destructive = true, .glyph = "eye.slash" }) catch {};
    overlay.showMenu(w.ns, v.view, at, items.items, v, menuPick);
}

/// The menu of a folder row in the sidebar: show it, paste into it.
fn showFolderMenu(v: *View, w: *Win, fi: usize, at: u.Point) void {
    if (fi >= v.folders.len) return;
    setBuf(&v.pend_folder, &v.pend_flen, v.folders[fi].path);
    const items = [_]overlay.Item{
        .{ .title = "Open", .tag = M.open_pend, .glyph = "folder" },
        .{ .title = "Paste here", .tag = M.paste_pend, .enabled = clip_len > 0, .glyph = "doc.on.clipboard" },
    };
    overlay.showMenu(w.ns, v.view, at, &items, v, menuPick);
}

/// The menu of empty space in the library: paste into the open folder, make a folder.
fn showSpaceMenu(v: *View, w: *Win, at: u.Point) void {
    const items = [_]overlay.Item{
        .{ .title = "Paste here", .tag = M.paste, .enabled = clip_len > 0 and v.sel == .folder, .glyph = "doc.on.clipboard" },
        .{ .title = "New folder...", .tag = M.new_folder, .glyph = "folder.badge.plus" },
    };
    overlay.showMenu(w.ns, v.view, at, &items, v, menuPick);
}

fn showShare(v: *View, w: *Win, ei: usize, at: u.Point) void {
    const e = index.entries[ei];
    copyPend(v, e);
    var items: [9]overlay.Item = undefined;
    var n: usize = 0;
    items[n] = .{ .title = "Export file", .tag = M.x_file, .glyph = "square.and.arrow.down" };
    n += 1;
    items[n] = .{ .title = if (v.versions.len > 1) "Export .zip with versions" else "Export .zip", .tag = M.x_zip, .glyph = "doc.zipper" };
    n += 1;
    items[n] = .{ .rule = true };
    n += 1;
    items[n] = .{ .title = "Copy path", .tag = M.x_path, .glyph = "doc.on.doc" };
    n += 1;
    items[n] = .{ .title = "Copy meow:// link", .tag = M.x_link, .glyph = "link" };
    n += 1;
    if (e.url.len > 0) {
        items[n] = .{ .title = "Copy web address", .tag = M.x_url, .glyph = "globe" };
        n += 1;
    }
    items[n] = .{ .title = "Reveal in Finder", .tag = M.x_reveal, .glyph = "magnifyingglass" };
    n += 1;
    items[n] = .{ .title = "Share...", .tag = M.x_picker, .glyph = "square.and.arrow.up" };
    n += 1;
    overlay.showMenu(w.ns, v.view, at, items[0..n], v, menuPick);
}

fn showVersions(v: *View, w: *Win, at: u.Point) void {
    const ei = target(v) orelse return;
    copyPend(v, index.entries[ei]);
    var items: [28]overlay.Item = undefined;
    var labels: [24][56]u8 = undefined;
    var n: usize = 0;
    for (v.versions, 0..) |ver, i| {
        if (i >= 24) break;
        const t = std.fmt.bufPrint(&labels[i], "{s}{s}", .{ ver.label, if (ver.current) " (current)" else "" }) catch ver.label;
        items[n] = .{ .title = t, .checked = i == v.ver_sel, .tag = M.ver0 + @as(i64, @intCast(i)) };
        n += 1;
    }
    items[n] = .{ .rule = true };
    n += 1;
    items[n] = .{ .title = "Compare with the version before", .checked = v.diff_on, .enabled = v.ver_sel + 1 < v.versions.len, .tag = M.diff, .glyph = "arrow.left.arrow.right" };
    n += 1;
    overlay.showMenu(w.ns, v.view, at, items[0..n], v, menuPick);
}

fn menuPick(ctx: ?*anyopaque, tag: i64) void {
    const v = viewOf(ctx) orelse return;
    const w = winOf(v) orelse return;
    defer v.view.msgSend(void, "setNeedsDisplay:", .{true});
    // Sort
    if (tag >= M.sort0 and tag < M.sort0 + 6) {
        store.prefs.sort.key = @enumFromInt(@as(u3, @intCast(tag - M.sort0)));
        return sortChanged(v);
    }
    // Filters: each pick applies at once and the menu opens again, so several can be set in a row.
    if (tag >= M.src0 and tag <= M.src0 + 2) {
        switch (tag - M.src0) {
            0 => v.f_kiro = !v.f_kiro,
            1 => v.f_claude = !v.f_claude,
            else => v.f_web = !v.f_web,
        }
        return filterChanged(v, w);
    }
    if (tag >= M.kind0 and tag < M.kind0 + max_pick) {
        const i: usize = @intCast(tag - M.kind0);
        if (i < pick_kinds.items.len) setBuf(&v.f_kind, &v.f_kind_len, pick_kinds.items[i]);
        return filterChanged(v, w);
    }
    if (tag >= M.tag0 and tag < M.tag0 + max_pick) {
        const i: usize = @intCast(tag - M.tag0);
        if (i < pick_tags.items.len) setBuf(&v.f_tag, &v.f_tag_len, pick_tags.items[i]);
        return filterChanged(v, w);
    }
    if (tag >= M.place0 and tag < M.place0 + max_pick) {
        const i: usize = @intCast(tag - M.place0);
        if (i < pick_places.items.len) setBuf(&v.f_place, &v.f_place_len, pick_places.items[i]);
        return filterChanged(v, w);
    }
    // Move to Folder: the pick names a folder the menu listed.
    if (tag >= M.move0 and tag < M.move0 + max_pick) {
        const i: usize = @intCast(tag - M.move0);
        const ei = pendIndex(v) orelse return;
        if (i < pick_moves.items.len) moveInto(v, index.entries[ei], pick_moves.items[i]);
        return;
    }
    // Versions
    if (tag >= M.ver0 and tag < M.ver0 + 24) {
        const i: usize = @intCast(tag - M.ver0);
        if (i < v.versions.len) {
            v.ver_sel = i;
            if (v.ver_sel + 1 >= v.versions.len) v.diff_on = false;
            loadPage(v);
            layoutSubviews(v);
        }
        return;
    }
    switch (tag) {
        M.asc, M.desc => {
            store.prefs.sort.desc = tag == M.desc;
            return sortChanged(v);
        },
        M.kind_any => {
            v.f_kind_len = 0;
            return filterChanged(v, w);
        },
        M.tag_any => {
            v.f_tag_len = 0;
            return filterChanged(v, w);
        },
        M.place_any => {
            v.f_place_len = 0;
            return filterChanged(v, w);
        },
        M.starred => {
            v.f_starred = !v.f_starred;
            return filterChanged(v, w);
        },
        M.missing => {
            v.f_missing = !v.f_missing;
            return filterChanged(v, w);
        },
        M.clear => {
            clearFilters(v);
            v.scroll = 0;
            refresh(v);
            return;
        },
        M.view_grid, M.view_list => {
            store.prefs.grid = tag == M.view_grid;
            v.scroll = 0;
            saveAll();
            for (live.items) |x| x.view.msgSend(void, "setNeedsDisplay:", .{true});
            return;
        },
        M.rescan => return startScan(),
        M.new_folder => {
            v.pend_move = false;
            return overlay.prompt(w.ns, "New folder", "A folder path such as meowterm/designs, two levels at most. The folder exists only in MeowTerm.", "", v, newFolderDone);
        },
        M.paste => return pasteInto(v, if (v.sel == .folder) v.sel_folder[0..v.sel_flen] else ""),
        M.paste_pend => return pasteInto(v, v.pend_folder[0..v.pend_flen]),
        M.open_pend => {
            setBuf(&v.sel_folder, &v.sel_flen, v.pend_folder[0..v.pend_flen]);
            return select(v, .folder);
        },
        M.add_web => return askWebUrls(v, w),
        M.web_signin => return claudeweb.signIn(),
        M.web_sync => return claudeweb.sync(),
        M.web_cancel => return claudeweb.cancel(),
        M.web_probe => return claudeweb.apiProbe(),
        M.about_claude => return overlay.alert(w.ns, "Claude web artifacts", claude_web_note),
        else => {},
    }
    const ei = pendIndex(v) orelse return;
    doItem(v, w, ei, tag);
}

const claude_web_note = "Claude artifacts come from claude.ai. Sign in to claude.ai opens a window with macOS's own web view; you sign in there. MeowTerm never reads the cookies or tokens: Sync runs a script inside that page, lists your conversations and saves the artifacts found in them, versions included. An artifact deleted online is removed here after one confirmation. The claude.ai endpoints are not documented and may change; a failed sync changes nothing. Pages added by address stay under Web.";

/// A line from the claude.ai sync: shown in every open Artifacts tab; a finished sync rescans the library.
fn webSyncNote(text: []const u8, finished: bool) void {
    for (live.items) |v| setNote(v, "{s}", .{text});
    if (finished) {
        if (scanning) rescan_again = true else startScan();
    }
    redrawAll();
}

fn sortChanged(v: *View) void {
    saveAll();
    v.scroll = 0;
    v.lit = null;
    refreshAll();
}

fn filterChanged(v: *View, w: *Win) void {
    v.scroll = 0;
    v.lit = null;
    refresh(v);
    showSortFilter(v, w);
}

/// Opens an artifact the way the "Open artifacts in" setting says. `from` is the library the click came from.
fn openFrom(v: *View, w: *Win, ei: usize) void {
    openWith(w, v, ei);
}

fn openWith(w: *Win, from: ?*View, ei: usize) void {
    const e = index.entries[ei];
    switch (runtime.settings.artifact_open) {
        .current_tab => {
            // Inside the library the page replaces the list in this tab. Elsewhere there is no tab to give up: the
            // library tab is used, so a terminal is never replaced.
            if (from) |v| if (!v.fixed) return openEntry(v, ei);
            if (showLibrary(w)) |lv| openEntry(lv, ei);
        },
        .new_tab => openTab(w, e.id),
        .new_window => {
            const nw = window.open(null) catch |err| {
                u.log("artifacts: new window failed: {s}", .{@errorName(err)});
                return;
            };
            const first = nw.model.active;
            openTab(nw, e.id);
            // The window's first terminal tab was only there because every window starts with one.
            if (first != 0) _ = nw.model.closeTab(first, false) catch {};
            window.changed(nw);
        },
    }
}

/// A tab for one artifact, next to the current tab, focused. One that is open already is selected.
fn openTab(w: *Win, id: []const u8) void {
    var pb: [max_id + 24]u8 = undefined;
    const path = art.viewerPath(&pb, id) orelse return;
    const o = w.model.openFile(path, true, .{ .where = .after_active }) catch |e| {
        u.log("artifacts: open tab failed: {s}", .{@errorName(e)});
        return;
    };
    window.changed(w);
    if (w.arts.get(o.pane)) |av| focus(av);
}

/// The library tab of `w`, opened when it is not there yet.
fn showLibrary(w: *Win) ?*View {
    const o = w.model.openFile(art.pseudo_path, true, .{ .where = .after_active }) catch |e| {
        u.log("artifacts: open tab failed: {s}", .{@errorName(e)});
        return null;
    };
    window.changed(w);
    return w.arts.get(o.pane);
}

fn doItem(v: *View, w: *Win, ei: usize, tag: i64) void {
    const e = index.entries[ei];
    switch (tag) {
        M.open => openFrom(v, w, ei),
        M.star => toggleStar(e),
        M.rename => {
            copyPend(v, e);
            overlay.prompt(w.ns, "Rename artifact", "The name is kept in MeowTerm's index. The source file keeps its own name.", art.displayTitle(&store, e), v, renameDone);
        },
        M.tags => {
            copyPend(v, e);
            overlay.prompt(w.ns, "Tags", "Up to five, separated by commas.", art.tagsOf(&store, e), v, tagsDone);
        },
        M.folder => {
            copyPend(v, e);
            overlay.prompt(w.ns, "File into folder", "A folder path such as meowterm/designs, two levels at most. The file is not moved: the folder exists only in MeowTerm. Leave it empty to unfile.", art.folderOf(&store, e), v, folderDone);
        },
        M.copy => copyRef(v, e),
        M.unlink => if (v.sel == .folder and store.removeLink(e.id, v.sel_folder[0..v.sel_flen])) {
            setNote(v, "Removed from this folder. The artifact is still in its own folder.", .{});
            commit();
        },
        M.new_move => {
            copyPend(v, e);
            v.pend_move = true;
            overlay.prompt(w.ns, "New folder", "The artifact moves into it. The file stays where it is.", "", v, newFolderDone);
        },
        M.keep => {
            const kept = if (store.get(e.id)) |m| m.kept else false;
            store.setKept(e.id, !kept) catch {};
            if (kept) setNote(v, "Back in the Inbox.", .{}) else setNote(v, "Kept in MeowTerm's index.", .{});
            commit();
        },
        M.archive => {
            store.setArchived(e.id, !art.isArchived(&store, e)) catch {};
            commit();
            if (v.open and !v.fixed) {
                closeViewer(v);
                layoutSubviews(v);
            }
        },
        M.remove => {
            copyPend(v, e);
            overlay.confirm(w.ns, "Remove from index?", "The artifact is hidden in MeowTerm only. The source file is not touched.", "Remove", true, v, removeYes, null);
        },
        M.scripts => {
            if (e.render == .html and e.source != .kiro) {
                store.setTrusted(&e.hash, !store.isTrusted(&e.hash)) catch {};
                saveAll();
                loadPage(v);
                layoutSubviews(v);
            }
        },
        M.diff => {
            v.diff_on = !v.diff_on;
            loadPage(v);
            layoutSubviews(v);
        },
        M.x_file => exportFile(v, e),
        M.x_zip => exportZip(v, e),
        M.x_path => {
            copyText(contentPath(v, e));
            setNote(v, "Path copied.", .{});
        },
        M.x_link => {
            var lb: [300]u8 = undefined;
            copyText(std.fmt.bufPrint(&lb, "meow://artifact/{s}/{s}", .{ @tagName(e.source), e.id }) catch return);
            setNote(v, "Link copied.", .{});
        },
        M.x_url => if (e.url.len > 0) {
            copyText(e.url);
            setNote(v, "Address copied.", .{});
        },
        M.x_reveal => reveal(contentPath(v, e)),
        M.x_picker => picker(v, contentPath(v, e), 0),
        M.refresh_web, M.web_copy => if (e.url.len > 0) startWeb(v, &.{e.url}),
        else => {},
    }
}

fn viewOf(ctx: ?*anyopaque) ?*View {
    const v: *View = @ptrCast(@alignCast(ctx orelse return null));
    return if (isLive(v)) v else null;
}

fn renameDone(ctx: ?*anyopaque, text: ?[]const u8) void {
    const v = viewOf(ctx) orelse return;
    const t = text orelse return;
    const i = pendIndex(v) orelse return;
    store.setTitle(index.entries[i].id, t) catch return;
    commit();
}

fn tagsDone(ctx: ?*anyopaque, text: ?[]const u8) void {
    const v = viewOf(ctx) orelse return;
    const t = text orelse return;
    const i = pendIndex(v) orelse return;
    store.setTags(index.entries[i].id, t) catch return;
    commit();
}

/// Files `e` in `folder` as its home. The source file is not touched.
fn moveInto(v: *View, e: art.Entry, folder: []const u8) void {
    store.moveTo(e.id, folder) catch return;
    setNote(v, "Moved to {s} in MeowTerm. The file stayed where it is.", .{folder});
    commit();
}

/// Copy: remembers the artifact. Paste later files a reference to it; no bytes are copied.
fn copyRef(v: *View, e: art.Entry) void {
    const n = @min(e.id.len, max_id);
    @memcpy(clip_id[0..n], e.id[0..n]);
    clip_len = n;
    setNote(v, "Copied. Open a folder and paste to file a reference.", .{});
}

/// Paste: files a reference to the copied artifact in `folder`. It stays in its own folder too.
fn pasteInto(v: *View, folder: []const u8) void {
    if (clip_len == 0) return setNote(v, "Nothing copied yet.", .{});
    if (folder.len == 0) return setNote(v, "Open a folder first, then paste.", .{});
    const ei = findId(clip_id[0..clip_len]) orelse return setNote(v, "The copied artifact is no longer in the index.", .{});
    const added = store.addLink(index.entries[ei], folder) catch false;
    if (added) setNote(v, "Filed a reference in {s}. Nothing was copied.", .{folder}) else setNote(v, "Already in {s}.", .{folder});
    if (added) commit();
}

fn newFolderDone(ctx: ?*anyopaque, text: ?[]const u8) void {
    const v = viewOf(ctx) orelse return;
    const t = text orelse return;
    var nb: [256]u8 = undefined;
    const made = (store.addFolder(&nb, t) catch return) orelse return setNote(v, "A folder needs a name.", .{});
    if (v.pend_move) if (pendIndex(v)) |i| store.moveTo(index.entries[i].id, made) catch {};
    v.pend_move = false;
    setBuf(&v.sel_folder, &v.sel_flen, made);
    commit();
    select(v, .folder);
}

fn folderDone(ctx: ?*anyopaque, text: ?[]const u8) void {
    const v = viewOf(ctx) orelse return;
    const t = text orelse return;
    const i = pendIndex(v) orelse return;
    store.setFolder(index.entries[i].id, t) catch return;
    setNote(v, "Filed in MeowTerm's index. The file stayed where it is.", .{});
    commit();
}

fn removeYes(ctx: ?*anyopaque) void {
    const v = viewOf(ctx) orelse return;
    const i = pendIndex(v) orelse return;
    store.setHidden(index.entries[i].id, true) catch return;
    commit();
    if (v.open and !v.fixed) {
        closeViewer(v);
        layoutSubviews(v);
    }
}

// Web artifacts: addresses typed or pasted, fetched over https on a worker thread

var web_busy = false;

const WebJob = struct {
    urls: [][]u8,
    ok: usize = 0,
    failed: usize = 0,
    first_error: [120]u8 = undefined,
    first_error_len: usize = 0,
};

fn askWebUrls(v: *View, w: *Win) void {
    overlay.prompt(w.ns, "Add web artifacts", "Paste one or more https:// addresses, separated by spaces or line breaks. Each page is downloaded once and kept in MeowTerm. Nothing is sent but the request for the page.", "", v, webUrlsDone);
}

fn webUrlsDone(ctx: ?*anyopaque, text: ?[]const u8) void {
    const v = viewOf(ctx) orelse return;
    const t = text orelse return;
    var good: std.ArrayList([]const u8) = .empty;
    defer good.deinit(gpa);
    var bad: usize = 0;
    var why: []const u8 = "";
    var it = art.UrlIter.init(t);
    while (it.next()) |url| {
        if (art.checkUrl(url)) |reason| {
            bad += 1;
            if (why.len == 0) why = reason;
            continue;
        }
        good.append(gpa, url) catch {};
    }
    if (good.items.len == 0) {
        if (bad > 0) setNote(v, "Not added: {s}", .{why}) else setNote(v, "No address found.", .{});
        v.view.msgSend(void, "setNeedsDisplay:", .{true});
        return;
    }
    startWeb(v, good.items);
    if (bad > 0) setNote(v, "Fetching {d}; {d} refused: {s}", .{ good.items.len, bad, why });
}

fn startWeb(v: *View, urls: []const []const u8) void {
    if (web_busy or support_dir == null) return;
    if (guardWhy()) |why| return setNote(v, "Web fetch paused by the Memory guard: {s}.", .{why.text()});
    const job = gpa.create(WebJob) catch return;
    var list: std.ArrayList([]u8) = .empty;
    for (urls) |s| {
        const d = gpa.dupe(u8, s) catch continue;
        list.append(gpa, d) catch gpa.free(d);
    }
    job.* = .{ .urls = list.toOwnedSlice(gpa) catch &.{} };
    const t = std.Thread.spawn(.{}, webWorker, .{job}) catch {
        freeJob(job);
        return;
    };
    t.detach();
    web_busy = true;
    setNote(v, "Fetching {d} page{s}...", .{ urls.len, if (urls.len == 1) "" else "s" });
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn freeJob(job: *WebJob) void {
    for (job.urls) |s| gpa.free(s);
    gpa.free(job.urls);
    gpa.destroy(job);
}

fn webWorker(job: *WebJob) void {
    const support = support_dir orelse "";
    for (job.urls) |url| {
        const r = artscan.fetchWeb(gpa, support, url);
        if (r.ok) {
            job.ok += 1;
        } else {
            job.failed += 1;
            if (job.first_error_len == 0) {
                const m = r.text();
                @memcpy(job.first_error[0..m.len], m);
                job.first_error_len = m.len;
            }
        }
    }
    u.onMain(job, webFinished);
}

fn webFinished(ctx: ?*anyopaque) callconv(.c) void {
    const job: *WebJob = @ptrCast(@alignCast(ctx.?));
    defer freeJob(job);
    web_busy = false;
    for (live.items) |v| {
        if (job.failed == 0) {
            setNote(v, "Added {d} web page{s}.", .{ job.ok, if (job.ok == 1) "" else "s" });
        } else setNote(v, "{d} saved, {d} failed: {s}", .{ job.ok, job.failed, job.first_error[0..job.first_error_len] });
    }
    // The pages are in the folder; a scan puts them in the index. One already running misses them, so go again.
    if (scanning) rescan_again = true else startScan();
    redrawAll();
}

// Keyboard

fn moveLit(v: *View, delta: i64) void {
    if (v.visible.len == 0) return;
    const cur: i64 = if (v.lit) |l| @intCast(l) else if (delta > 0) -@as(i64, @intCast(v.cols)) else 0;
    const next = std.math.clamp(cur + delta, 0, @as(i64, @intCast(v.visible.len)) - 1);
    v.lit = @intCast(next);
    // Keep the lit row in view.
    const row = @as(f64, @floatFromInt(@as(usize, @intCast(next)) / v.cols));
    const top = row * v.row_pitch;
    const view_h = v.size.h - z(tool_h) - z(head_h);
    if (top < v.scroll) v.scroll = top else if (top + v.row_pitch > v.scroll + view_h) v.scroll = top + v.row_pitch - view_h;
    v.scroll = std.math.clamp(v.scroll, 0, v.max_scroll);
    v.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn openLit(v: *View) void {
    const w = winOf(v) orelse return;
    const l = v.lit orelse (if (v.visible.len > 0) @as(usize, 0) else return);
    if (l < v.visible.len) openFrom(v, w, v.visible[l]);
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = vOf(self) orelse return;
    const w = winOf(v) orelse return;
    const code = u.obj(ev).getProperty(u16, "keyCode");
    const flags = u.obj(ev).getProperty(u64, "modifierFlags");
    const cmd = flags & (1 << 20) != 0;
    const ctrl = flags & (1 << 18) != 0;
    if (v.open) {
        if (code == 53 and !v.fixed) {
            closeViewer(v);
            layoutSubviews(v);
        }
        return;
    }
    switch (code) {
        53 => if (v.qlen > 0) setQuery(v, "") else {
            v.lit = null;
            v.view.msgSend(void, "setNeedsDisplay:", .{true});
        },
        123 => moveLit(v, -1),
        124 => moveLit(v, 1),
        125 => moveLit(v, @intCast(v.cols)),
        126 => moveLit(v, -@as(i64, @intCast(v.cols))),
        // Control+Return: the lit item's menu, for the keyboard (a right-click without a mouse).
        36, 76 => if (ctrl) {
            if (v.lit) |l| if (l < v.visible.len) {
                const x = z(side_w) + z(60);
                showItemMenu(v, w, v.visible[l], .{ .x = x, .y = z(tool_h) + z(head_h) + z(8) }, false);
            };
        } else openLit(v),
        // Command+C and Command+V copy a reference to the lit artifact and paste it into the open folder. The search
        // field and the page viewer keep their own text copy: this view only has the keyboard when neither does.
        8 => if (cmd) {
            if (v.lit) |l| if (l < v.visible.len) copyRef(v, index.entries[v.visible[l]]);
            v.view.msgSend(void, "setNeedsDisplay:", .{true});
        } else typeToFind(v, ev),
        9 => if (cmd) {
            pasteInto(v, if (v.sel == .folder) v.sel_folder[0..v.sel_flen] else "");
            v.view.msgSend(void, "setNeedsDisplay:", .{true});
        } else typeToFind(v, ev),
        // Command+J: sort and filter.
        38 => if (cmd) showSortFilter(v, w) else typeToFind(v, ev),
        3 => if (cmd) {
            _ = w.ns.msgSend(bool, "makeFirstResponder:", .{v.search.value});
        } else typeToFind(v, ev),
        else => if (!cmd) typeToFind(v, ev),
    }
}

/// A letter typed while the list has the keyboard goes to the search field.
fn typeToFind(v: *View, ev: u.Id) void {
    const w = winOf(v) orelse return;
    const chars = u.obj(ev).msgSend(u.Id, "characters", .{});
    if (chars == null) return;
    const add = u.utf8(u.obj(chars));
    if (add.len == 0 or add[0] < 0x20) return;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{v.search.value});
    var buf: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{s}{s}", .{ v.query[0..v.qlen], add }) catch return;
    setQuery(v, text);
}

fn setQuery(v: *View, text: []const u8) void {
    const n = @min(text.len, v.query.len);
    @memcpy(v.query[0..n], text[0..n]);
    v.qlen = n;
    v.search.msgSend(void, "setStringValue:", .{u.strn(text[0..n]).value});
    v.lit = null;
    v.scroll = 0;
    refresh(v);
}

fn fieldOwner(obj: u.Id) ?*View {
    for (live.items) |v| if (v.search.value == obj) return v;
    return null;
}

fn textChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const v = fieldOwner(u.obj(note).getProperty(u.Id, "object")) orelse return;
    const t = u.utf8(v.search.msgSend(objc.Object, "stringValue", .{}));
    const n = @min(t.len, v.query.len);
    @memcpy(v.query[0..n], t[0..n]);
    v.qlen = n;
    v.lit = null;
    v.scroll = 0;
    refresh(v);
}

fn doCommand(_: u.Id, _: u.Sel, control_: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const v = fieldOwner(control_) orelse return false;
    const name = std.mem.span(u.objc.c.sel_getName(sel));
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        if (v.qlen > 0) setQuery(v, "");
        focus(v);
        return true;
    }
    if (std.mem.eql(u8, name, "moveDown:")) {
        moveLit(v, @intCast(v.cols));
        return true;
    }
    if (std.mem.eql(u8, name, "moveUp:")) {
        moveLit(v, -@as(i64, @intCast(v.cols)));
        return true;
    }
    if (std.mem.eql(u8, name, "insertNewline:")) {
        openLit(v);
        return true;
    }
    return false;
}

// Share

fn contentPath(v: *const View, e: art.Entry) []const u8 {
    return if (v.ver_sel < v.versions.len) v.versions[v.ver_sel].path else e.path;
}

fn copyText(s: []const u8) void {
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    _ = pb.msgSend(i64, "clearContents", .{});
    _ = pb.msgSend(bool, "setString:forType:", .{ u.strn(s).value, u.str("public.utf8-plain-text").value });
}

fn reveal(path: []const u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(path).value});
    const ws_ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{});
    ws_.msgSend(void, "activateFileViewerSelectingURLs:", .{u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{url.value}).value});
}

fn picker(v: *View, path: []const u8, _: usize) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(path).value});
    const items = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{url.value});
    const pk = u.cls("NSSharingServicePicker").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithItems:", .{items.value});
    const b = v.view.getProperty(u.Rect, "bounds");
    // Below the Share button, at the right edge of the toolbar.
    const r = u.Rect{ .x = b.w - z(120), .y = z(bar1_h) - z(8), .w = z(100), .h = z(8) };
    pk.msgSend(void, "showRelativeToRect:ofView:preferredEdge:", .{ r, v.view.value, @as(u64, 3) });
}

/// A file name from a title: lower-case letters, digits and hyphens, at most 48 bytes.
fn slugOf(buf: []u8, title: []const u8, fallback: []const u8) []const u8 {
    var n: usize = 0;
    var dash = true;
    for (title) |ch| {
        if (n >= 48 or n >= buf.len) break;
        if (std.ascii.isAlphanumeric(ch)) {
            buf[n] = std.ascii.toLower(ch);
            n += 1;
            dash = false;
        } else if (!dash) {
            buf[n] = '-';
            n += 1;
            dash = true;
        }
    }
    while (n > 0 and buf[n - 1] == '-') n -= 1;
    if (n == 0) return fallback;
    return buf[0..n];
}

/// `~/Downloads/<name>.<ext>`, with `-2`, `-3`... when the name is taken. Null when the folder is missing.
fn freeTarget(buf: []u8, slug: []const u8, ext: []const u8) ?[:0]const u8 {
    var i: usize = 1;
    while (i < 200) : (i += 1) {
        const p = if (i == 1)
            std.fmt.bufPrintSentinel(buf, "{s}/Downloads/{s}.{s}", .{ fsutil.home(), slug, ext }, 0) catch return null
        else
            std.fmt.bufPrintSentinel(buf, "{s}/Downloads/{s}-{d}.{s}", .{ fsutil.home(), slug, i, ext }, 0) catch return null;
        if (!fsutil.exists(p)) return p;
    }
    return null;
}

fn exportFile(v: *View, e: art.Entry) void {
    const src = contentPath(v, e);
    var sb: [64]u8 = undefined;
    const slug = slugOf(&sb, art.displayTitle(&store, e), "artifact");
    var tb: [700]u8 = undefined;
    const ext = art.extOf(src);
    const dest = freeTarget(&tb, slug, if (ext.len > 0) ext else "html") orelse return setNote(v, "~/Downloads was not found.", .{});
    const bytes = readPath(gpa, src) orelse return setNote(v, "The file could not be read.", .{});
    defer gpa.free(bytes);
    if (!fsutil.writeAtomic(dest, bytes)) return setNote(v, "The file could not be written.", .{});
    setNote(v, "Exported to Downloads.", .{});
    reveal(dest);
}

/// Single-quotes a path for `sh`; false when it holds a quote or a line break.
fn shq(out: *std.ArrayList(u8), s: []const u8) bool {
    for (s) |ch| if (ch == '\'' or ch == '\n' or ch == 0) return false;
    out.append(gpa, '\'') catch return false;
    out.appendSlice(gpa, s) catch return false;
    out.append(gpa, '\'') catch return false;
    return true;
}

fn exportZip(v: *View, e: art.Entry) void {
    var sb: [64]u8 = undefined;
    const slug = slugOf(&sb, art.displayTitle(&store, e), "artifact");
    var tb: [700]u8 = undefined;
    const dest = freeTarget(&tb, slug, "zip") orelse return setNote(v, "~/Downloads was not found.", .{});
    var cmd: std.ArrayList(u8) = .empty;
    defer cmd.deinit(gpa);
    var ok = true;
    switch (e.source) {
        // Kiro: the content file and the versions folder, never meta.json.
        .kiro => {
            cmd.appendSlice(gpa, "cd ") catch return;
            ok = shq(&cmd, e.root);
            cmd.appendSlice(gpa, " && /usr/bin/zip -qr ") catch return;
            ok = ok and shq(&cmd, dest);
            cmd.append(gpa, ' ') catch return;
            ok = ok and shq(&cmd, std.fs.path.basename(e.path));
            if (fsutil.exists(std.fmt.allocPrintSentinel(gpa, "{s}/versions", .{e.root}, 0) catch return)) cmd.appendSlice(gpa, " versions") catch return;
        },
        // Web: the saved page only.
        .web => {
            cmd.appendSlice(gpa, "/usr/bin/zip -qj ") catch return;
            ok = shq(&cmd, dest);
            cmd.append(gpa, ' ') catch return;
            ok = ok and shq(&cmd, e.path);
        },
        // Claude: the file as it is and MeowTerm's snapshots of earlier contents.
        .claude => {
            cmd.appendSlice(gpa, "/usr/bin/zip -qj ") catch return;
            ok = shq(&cmd, dest);
            cmd.append(gpa, ' ') catch return;
            ok = ok and shq(&cmd, e.path);
            var ar = std.heap.ArenaAllocator.init(gpa);
            defer ar.deinit();
            if (artscan.snapshotDir(ar.allocator(), support_dir orelse "", e.id)) |sd| if (fsutil.exists(sd)) {
                cmd.append(gpa, ' ') catch return;
                ok = ok and shq(&cmd, sd);
                cmd.appendSlice(gpa, "/*") catch return;
            };
        },
    }
    if (!ok) return setNote(v, "A path with a quote cannot be zipped here.", .{});
    cmd.appendSlice(gpa, " >/dev/null 2>&1; echo $?") catch return;
    const cz = gpa.dupeSentinel(u8, cmd.items, 0) catch return;
    defer gpa.free(cz);
    const out = fsutil.runShell(gpa, cz, 64) orelse return setNote(v, "zip did not run.", .{});
    defer gpa.free(out);
    if (!std.mem.startsWith(u8, std.mem.trim(u8, out, " \n"), "0")) return setNote(v, "zip failed.", .{});
    setNote(v, "Exported to Downloads.", .{});
    reveal(dest);
}

// Entry points for the rest of the app

/// Opens the Artifacts library tab in `w` (the one that is open already is selected).
pub fn show(w: *Win, _: ?[]const u8) void {
    claudeweb.checkOnOpen();
    if (showLibrary(w)) |v| {
        if (v.open and !v.fixed) {
            closeViewer(v);
            layoutSubviews(v);
        }
        focus(v);
    }
}

/// Opens one artifact the way the "Open artifacts in" setting says (a new tab next to the current one, a new
/// window, or inside the library tab). Used by the quick switcher.
pub fn openById(w: *Win, id: []const u8) void {
    ensureLoaded();
    const ei = findId(id) orelse return;
    openWith(w, null, ei);
}

pub const Match = struct { id: []const u8, title: []const u8, detail: []const u8 };

/// Artifacts for the quick switcher: those whose title, tags, folder or source match `text`, newest first. Slices are
/// copies in `a`.
pub fn matches(a: std.mem.Allocator, text: []const u8, max: usize) []Match {
    ensureLoaded();
    const idx = art.filter(gpa, index.entries, &store, .{ .text = std.mem.trim(u8, text, " \t") }) catch return &.{};
    defer gpa.free(idx);
    var out: std.ArrayList(Match) = .empty;
    for (idx) |i| {
        if (out.items.len >= max) break;
        const e = index.entries[i];
        var mb: [160]u8 = undefined;
        const detail = std.fmt.allocPrint(a, "{s}  \u{b7}  {s}", .{ e.source.label(), metaLine(&mb, e) }) catch continue;
        out.append(a, .{
            .id = a.dupe(u8, e.id) catch continue,
            .title = a.dupe(u8, art.displayTitle(&store, e)) catch continue,
            .detail = detail,
        }) catch continue;
    }
    return out.toOwnedSlice(a) catch &.{};
}
