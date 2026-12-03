//! File actions of a window (R5): open a file in a tab, save and save all, Go to File (⌘P), 
//! Go to Line (⌃G), the unsaved guard, and the checks when the window comes to the front. The file
//! views are `fileview.zig`, the list popover `picker.zig`; the arithmetic is in
//! `model/`.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const fileindex = @import("../model/fileindex.zig");
const textfile = @import("../model/textfile.zig");
const recents = @import("../model/recents.zig");
const editbuf = @import("../model/editbuf.zig");
const window = @import("window.zig");
const fileview = @import("fileview.zig");
const fmarks = @import("filemarks.zig");
const picker = @import("picker.zig");
const overlay = @import("overlay.zig");
const runtime = @import("../ghostty/runtime.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

pub fn activeFile(w: *Win) ?*fileview.FileView {
    const pane = w.activePane() orelse return null;
    return w.files.get(pane);
}

/// The folder Go to File works in.
pub fn root(w: *Win) []const u8 {
    return fmarks.rootFor(w);
}

fn focusFile(w: *Win, pane: ws.Id) void {
    if (w.files.get(pane)) |fv| fileview.focus(fv);
}

/// Opens `path` in a tab and returns its pane. A slot of the active board takes the file instead. `keep` makes
/// a kept tab (a double click, Go to File); a single click opens a preview. `focus` puts the
/// keyboard in the file.
pub fn openFile(w: *Win, path: []const u8, keep: bool, focus: bool) void {
    _ = open(w, path, keep, focus);
}

fn open(w: *Win, path: []const u8, keep: bool, focus: bool) ?ws.Id {
    remember(w, path);
    if (w.model.tab(w.model.active)) |t| if (t.isBoard()) if (t.panes.find(t.active_pane)) |p| if (p.kind == .slot) {
        const pid = p.id;
        w.model.fillSlot(t.id, pid, .file, null, path) catch |e| {
            u.log("open file in slot failed: {s}", .{@errorName(e)});
            return null;
        };
        window.changed(w);
        if (focus) focusFile(w, pid);
        return pid;
    };
    const where: @FieldType(ws.NewOpts, "where") = if (runtime.settings.new_tab_position == .after_current) .after_active else .end;
    const o = w.model.openFile(path, keep, .{ .where = where }) catch |e| {
        u.log("open file failed: {s}", .{@errorName(e)});
        return null;
    };
    window.changed(w);
    if (focus) focusFile(w, o.pane);
    return o.pane;
}

// Saving

pub fn saveActive(w: *Win) void {
    if (activeFile(w)) |fv| _ = fileview.save(fv);
}

pub fn saveAll(w: *Win) void {
    var it = w.files.valueIterator();
    while (it.next()) |fv| if (fileview.isDirty(fv.*)) {
        _ = fileview.save(fv.*);
    };
}

/// Cmd+R with a file tab in front: a file with no edits is read again in place; one with edits is left as it is
/// (Kore `Workspace.reload`).
pub fn reloadActive(w: *Win) bool {
    const fv = activeFile(w) orelse return false;
    fileview.reload(fv);
    return true;
}

pub fn toggleAutoSave() void {
    const settings = @import("settings.zig");
    settings.commit("auto-save", if (runtime.settings.auto_save) "false" else "true");
}

pub fn foldCaret(w: *Win, fold_it: bool) void {
    if (activeFile(w)) |fv| fileview.foldCaret(fv, fold_it);
}

/// True when a file's text editor is in front: the editor commands of the Edit menu are on, else their keys go on to the terminal.
pub fn editorInFront(w: *Win) bool {
    const fv = activeFile(w) orelse return false;
    return fileview.isEditor(fv);
}

/// ⌘] ⌘[ ⌘L ⇧⌘K ⌥↑ ⌥↓ ⇧⌥↑ ⇧⌥↓ ⌥Z on the editor in front.
pub fn editorCommand(w: *Win, a: @import("keys.zig").Action) void {
    const fv = activeFile(w) orelse return;
    switch (a) {
        .shift_lines_right => fileview.shiftLines(fv, true),
        .shift_lines_left => fileview.shiftLines(fv, false),
        .select_line => fileview.selectLine(fv),
        .delete_lines => fileview.deleteLines(fv),
        .move_lines_up => fileview.moveLines(fv, false, false),
        .move_lines_down => fileview.moveLines(fv, true, false),
        .copy_lines_up => fileview.moveLines(fv, false, true),
        .copy_lines_down => fileview.moveLines(fv, true, true),
        .toggle_wrap => fileview.toggleWrap(fv),
        else => {},
    }
}

pub fn toggleComment(w: *Win) void {
    if (activeFile(w)) |fv| fileview.toggleComment(fv);
}

/// ⇧⌘V: the front file's renderer flips between Preview and Source (Kore `PreviewSourceSwitch`).
pub fn toggleSource(w: *Win) void {
    if (activeFile(w)) |fv| fileview.toggleSource(fv);
}

/// An agent of the window changed what its latest turn touched: the open files' path rows follow.
pub fn agentTouched(w: *Win) void {
    var it = w.files.valueIterator();
    while (it.next()) |fv| fileview.agentChanged(fv.*);
}

var pulse_pending = false;

/// A pulsing point was drawn: redraw the path rows in 50 ms, which draws it again.
pub fn pulseLater(w: *Win) void {
    if (pulse_pending) return;
    pulse_pending = true;
    u.onMainAfter(50, @ptrFromInt(w.uid), pulseTick);
}

fn pulseTick(ctx: ?*anyopaque) callconv(.c) void {
    pulse_pending = false;
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    if (w.dead) return;
    agentTouched(w);
}

/// The window came to the front, or a file moved: what changed on disk shows.
pub fn checkDisks(w: *Win) void {
    var it = w.files.valueIterator();
    while (it.next()) |fv| fileview.checkDisk(fv.*);
}

/// A file or folder was renamed or trashed: tabs and rows follow.
pub fn pathsChanged(w: *Win) void {
    window.changed(w);
    var it = w.files.valueIterator();
    while (it.next()) |fv| fileview.checkDisk(fv.*);
}

// Go to File (⌘P) and Go to Line (⌃G, or `:` typed first). One picker for both, as Kore's `QuickOpenView`.

const QuickOpen = struct {
    uid: u64,
    root: []u8,
    idx: fileindex.Index,
    hits: std.ArrayList(fileindex.Hit) = .empty,
    /// Opened for Go to Line: stays in line mode even when the `:` is deleted.
    force_line: bool,
    line_mode: bool = false,
    /// The query without spaces; empty shows the recent files.
    needle: [fileindex.max_query]u8 = undefined,
    needle_len: usize = 0,
    /// Marks of the row last asked for.
    tm: [fileindex.max_query]u32 = undefined,
    dm: [fileindex.max_query]u32 = undefined,
};

const index_limit = 50_000;
const hit_limit = 50;

pub fn quickOpen(w: *Win) void {
    openPicker(w, false);
}

pub fn goToLine(w: *Win) void {
    openPicker(w, true);
}

fn openPicker(w: *Win, line: bool) void {
    const q = gpa.create(QuickOpen) catch return;
    const r = gpa.dupe(u8, root(w)) catch {
        gpa.destroy(q);
        return;
    };
    // The index of a folder is walked only when files are wanted; Go to Line needs none.
    q.* = .{ .uid = w.uid, .root = r, .idx = if (line) .{ .gpa = gpa } else fileindex.build(gpa, r, index_limit), .force_line = line };
    picker.show(w, .{
        .ctx = q,
        .placeholder = "Search files by name",
        .initial = if (line) ":" else "",
        .query = qoQuery,
        .count = qoCount,
        .row = qoRow,
        .pick = qoPick,
        .closed = qoClosed,
        .empty_fn = qoEmpty,
        .header_fn = qoHeader,
        .hidden_fn = qoHidden,
        .placeholder_fn = qoPlaceholder,
        .accept = qoAccept,
    });
}

fn qoOf(ctx: ?*anyopaque) *QuickOpen {
    return @ptrCast(@alignCast(ctx.?));
}

fn qoQuery(ctx: ?*anyopaque, text: []const u8) void {
    const q = qoOf(ctx);
    q.line_mode = q.force_line or std.mem.startsWith(u8, text, ":");
    q.hits.clearRetainingCapacity();
    q.needle_len = 0;
    if (q.line_mode) return;
    for (std.mem.trim(u8, text, " \t")) |c| if (c != ' ' and q.needle_len < q.needle.len) {
        q.needle[q.needle_len] = c;
        q.needle_len += 1;
    };
    if (q.needle_len == 0) return;
    fileindex.rank(gpa, &q.idx, q.needle[0..q.needle_len], hit_limit, &q.hits) catch {};
}

fn qoRecents(q: *const QuickOpen) bool {
    return !q.line_mode and q.needle_len == 0;
}

fn qoCount(ctx: ?*anyopaque) usize {
    const q = qoOf(ctx);
    if (q.line_mode) return 0;
    if (qoRecents(q)) return if (window.byUid(q.uid)) |w| w.recent_files.items.len else 0;
    return q.hits.items.len;
}

fn qoHidden(ctx: ?*anyopaque) bool {
    return qoOf(ctx).line_mode;
}

fn qoEmpty(ctx: ?*anyopaque) []const u8 {
    return if (qoRecents(qoOf(ctx))) "No recently opened files" else "No matching files";
}

fn qoHeader(ctx: ?*anyopaque) []const u8 {
    return if (qoRecents(qoOf(ctx))) "recently opened" else "";
}

fn qoPlaceholder(ctx: ?*anyopaque, buf: []u8) []const u8 {
    const q = qoOf(ctx);
    if (!q.line_mode) return "Search files by name";
    const n = if (window.byUid(q.uid)) |w| (if (activeFile(w)) |fv| fileview.lineCount(fv) else 0) else 0;
    if (n == 0) return "Open a file to go to a line";
    return std.fmt.bufPrint(buf, "Go to line 1\u{2013}{d}", .{n}) catch "Go to line";
}

/// Return in line mode: the number after the colons, when a text editor is in front (Kore `submit`).
fn qoAccept(ctx: ?*anyopaque, text: []const u8) ?usize {
    const q = qoOf(ctx);
    const w = window.byUid(q.uid) orelse return null;
    const fv = activeFile(w) orelse return null;
    if (!fileview.isEditor(fv)) return null;
    const t = std.mem.trim(u8, std.mem.trimStart(u8, text, ":"), " \t");
    var n: usize = 0;
    while (n < t.len and std.ascii.isDigit(t[n])) n += 1;
    if (n == 0) return null;
    return std.fmt.parseInt(usize, t[0..n], 10) catch null;
}

/// The path of row `i`, relative to the folder when it lies under it.
fn qoPath(q: *const QuickOpen, i: usize) []const u8 {
    if (qoRecents(q)) {
        const w = window.byUid(q.uid) orelse return "";
        const abs = w.recent_files.items[i];
        if (abs.len > q.root.len and std.mem.startsWith(u8, abs, q.root) and abs[q.root.len] == '/') return abs[q.root.len + 1 ..];
        return abs;
    }
    return q.idx.files.items[q.hits.items[i].index];
}

fn qoRow(ctx: ?*anyopaque, i: usize) picker.Row {
    const q = qoOf(ctx);
    const rel = qoPath(q, i);
    const base = std.fs.path.basename(rel);
    const name_start = rel.len - base.len;
    var row = picker.Row{ .title = base, .detail = std.fs.path.dirname(rel) orelse "", .symbol = textfile.symbolFor(base, false) };
    if (q.needle_len > 0) {
        var marks: [fileindex.max_query]u32 = undefined;
        if (fileindex.match(q.needle[0..q.needle_len], rel, &marks)) |m| {
            var nt: usize = 0;
            var nd: usize = 0;
            for (marks[0..m.n]) |at| {
                if (at >= name_start) {
                    q.tm[nt] = at - @as(u32, @intCast(name_start));
                    nt += 1;
                } else if (name_start > 0 and at < name_start - 1) {
                    q.dm[nd] = at;
                    nd += 1;
                }
            }
            row.title_marks = q.tm[0..nt];
            row.detail_marks = q.dm[0..nd];
        }
    }
    return row;
}

fn qoPick(ctx: ?*anyopaque, i: usize) void {
    const q = qoOf(ctx);
    const w = window.byUid(q.uid) orelse return;
    if (q.line_mode) {
        if (activeFile(w)) |fv| fileview.goToLine(fv, i);
        return;
    }
    const rel = qoPath(q, i);
    var pb: [std.fs.max_path_bytes]u8 = undefined;
    const path = if (std.fs.path.isAbsolute(rel)) rel else (std.fmt.bufPrint(&pb, "{s}/{s}", .{ q.root, rel }) catch return);
    openFile(w, path, true, true);
}

fn qoClosed(ctx: ?*anyopaque) void {
    const q = qoOf(ctx);
    q.idx.deinit();
    q.hits.deinit(gpa);
    gpa.free(q.root);
    gpa.destroy(q);
}

/// A file was shown: it heads the recent list (Kore `Workspace.remember`: each once, 20 at most).
fn remember(w: *Win, path: []const u8) void {
    recents.remember(gpa, &w.recent_files, path) catch {};
}

/// Opens `path` at a match of the search: a preview tab (kept, with the keyboard, for a double click or Return),
/// the match selected and in view.
pub fn openAt(w: *Win, path: []const u8, keep: bool, line: usize, col: usize, len: usize) void {
    const pane = open(w, path, keep, keep) orelse return;
    if (w.files.get(pane)) |fv| fileview.reveal(fv, line, col, len);
}

// Find and replace in the file in front (⌘F, ⌥⌘F, ⌘G, ⇧⌘G, ⌘E)

pub fn findOpen(w: *Win, replace: bool) void {
    if (activeFile(w)) |fv| fileview.findOpen(fv, replace);
}

pub fn findStep(w: *Win, delta: i64) void {
    if (activeFile(w)) |fv| fileview.findStep(fv, delta);
}

pub fn findSelection(w: *Win) void {
    if (activeFile(w)) |fv| fileview.findUseSelection(fv);
}

/// ⌘=, ⌘- and ⌘0 with an image in front zoom the picture. False when the front file is not one.
pub fn imageKey(w: *Win, what: enum { in, out, fit }) bool {
    const fv = activeFile(w) orelse return false;
    return fileview.imageKey(fv, switch (what) {
        .in => .in,
        .out => .out,
        .fit => .fit,
    });
}

/// Something under the folder changed on disk (FSEvents): open files notice, the tree is the watcher's own.
pub fn diskMoved(w: *Win) void {
    var it = w.files.valueIterator();
    while (it.next()) |fv| fileview.checkDisk(fv.*);
}

// The unsaved guard

/// File panes among `panes` with edits not saved.
pub fn dirtyAmong(w: *Win, panes_: []const ws.Id, out: *std.ArrayList(ws.Id)) void {
    for (panes_) |p| if (w.files.get(p)) |fv| if (fileview.isDirty(fv)) out.append(gpa, p) catch {};
}

pub fn dirtyAll(w: *Win, out: *std.ArrayList(ws.Id)) void {
    var it = w.files.iterator();
    while (it.next()) |e| if (fileview.isDirty(e.value_ptr.*)) out.append(gpa, e.key_ptr.*) catch {};
}

pub const Proceed = *const fn (ctx: ?*anyopaque) void;

const Guard = struct {
    uid: u64,
    panes: []ws.Id,
    ctx: ?*anyopaque,
    proceed: Proceed,
    cancel: ?Proceed,
};

/// Asks about unsaved files among `panes_` before something closes them. Returns false when there are none
/// (the caller goes on at once). Otherwise the question is on screen and `proceed` runs after Save or Don't
/// Save, `cancel` after Cancel.
pub fn guard(w: *Win, panes_: []const ws.Id, ctx: ?*anyopaque, proceed: Proceed, cancel: ?Proceed) bool {
    var dirty: std.ArrayList(ws.Id) = .empty;
    defer dirty.deinit(gpa);
    dirtyAmong(w, panes_, &dirty);
    if (dirty.items.len == 0) return false;
    const g = gpa.create(Guard) catch return false;
    g.* = .{ .uid = w.uid, .panes = gpa.dupe(ws.Id, dirty.items) catch {
        gpa.destroy(g);
        return false;
    }, .ctx = ctx, .proceed = proceed, .cancel = cancel };
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    for (dirty.items) |p| if (w.files.get(p)) |fv| names.append(gpa, std.fs.path.basename(fv.path)) catch {};
    overlay.dialog(w.ns, .{
        .title = if (dirty.items.len == 1) "Save the changes you made?" else "Save the changes you made to these files?",
        .body = "Your changes will be lost if you don't save them.",
        .list = names.items,
        .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "Don't Save" }, .{ .label = if (dirty.items.len == 1) "Save" else "Save All", .role = .default } },
    }, g, guardAnswered);
    return true;
}

fn guardAnswered(c: ?*anyopaque, button: usize, _: []const u8) void {
    const g: *Guard = @ptrCast(@alignCast(c.?));
    defer {
        gpa.free(g.panes);
        gpa.destroy(g);
    }
    if (button == 2) {
        const w = window.byUid(g.uid) orelse return;
        for (g.panes) |p| if (w.files.get(p)) |fv| if (!fileview.save(fv)) {
            if (g.cancel) |f| f(g.ctx);
            return;
        };
    } else if (button != 1) {
        if (g.cancel) |f| f(g.ctx);
        return;
    }
    g.proceed(g.ctx);
}

/// Set when the question at quit was answered, so the quit that follows does not ask again.
pub var quit_ok = false;

/// Quit with unsaved files in any window: true when the question was asked (quit waits for the answer).
pub fn guardQuit(proceed: Proceed) bool {
    if (quit_ok) return false;
    for (window.wins.items) |w| {
        var dirty: std.ArrayList(ws.Id) = .empty;
        defer dirty.deinit(gpa);
        dirtyAll(w, &dirty);
        if (dirty.items.len > 0) return guard(w, dirty.items, null, proceed, null);
    }
    return false;
}
