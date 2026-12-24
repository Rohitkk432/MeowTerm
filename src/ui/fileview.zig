//! The view of one file pane (R5, after the reference design's Files/FileEditorView.swift, CodeEditor.swift and the
//! renderers): a path row, the content, and a status row. Text files open in an `NSTextView` with a line
//! number gutter, current line and bracket marks, syntax colours, auto indent, MeowTerm's own find bar with
//! replace, save, auto save and the unsaved guard. Images, PDF and media have their
//! own AppKit view; a binary, a large or an unreadable file shows the reference design's state with its buttons. A notice bar
//! says when the disk disagrees (Compare, Reload, Keep Mine). The decisions (lines, edits, dirty state, tokens,
//! matches) are in model/editbuf.zig, textfile.zig, syntax.zig and findmodel.zig; this file only shows them.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const ws = @import("../model/workspace.zig");
const editbuf = @import("../model/editbuf.zig");
const textfile = @import("../model/textfile.zig");
const syntax = @import("../model/syntax.zig");
const findmodel = @import("../model/findmodel.zig");
const diffmod = @import("../model/diff.zig");
const fold = @import("../model/fold.zig");
const renderkind = @import("../model/renderkind.zig");
const statusrow = @import("../model/statusrow.zig");
const render = @import("render/render.zig");
const image = @import("render/image.zig");
const pdf = @import("render/pdf.zig");
const media = @import("render/media.zig");
const jsontree = @import("render/jsontree.zig");
const delimited = @import("render/delimited.zig");
const markdown = @import("render/markdown.zig");
const hexview = @import("render/hex.zig");
const hexmodel = @import("../model/hexview.zig");
const jsonindex = @import("../model/jsonindex.zig");
const occurrence = @import("../model/occurrence.zig");
const linechanges = @import("../model/linechanges.zig");
const filetree = @import("../model/filetree.zig");
const fsu = @import("../agent/fsutil.zig");
const keys = @import("keys.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

const E = look.editor;
const crumbs = @import("../model/crumbs.zig");
const no_crumb: u8 = 255;

pub const FileView = struct {
    uid: u64,
    pane: ws.Id,
    /// The container: path row, content, status row.
    view: objc.Object,
    delegate: objc.Object = undefined,
    path: [:0]u8,
    viewer: textfile.Viewer = .editor,
    state: textfile.Content = .text,
    size: u64 = 0,
    /// The content view: the text view's scroll view, or an image, PDF or media view.
    content: ?objc.Object = null,
    text: ?objc.Object = null,
    ruler: ?objc.Object = null,
    doc: editbuf.Doc = undefined,
    lang: syntax.Language = syntax.plain_text,
    /// Word wrap (⌥Z); on at the start for Markdown and plain text.
    wrap: bool = false,
    /// UTF-16 offset of each line's start.
    line_starts: std.ArrayList(u32) = .empty,
    cur_line: usize = 1,
    cur_col: usize = 1,
    /// Characters (UTF-16 units) selected, for "(n selected)" in the status row.
    cur_sel: usize = 0,
    /// The status item under the pointer (a `statusrow.Kind`), for its hover fill.
    status_hot: ?statusrow.Kind = null,
    save_gen: u64 = 0,
    /// What the notice bar says, with the reason of a failed auto save.
    notice: Notice = .none,
    notice_reason: [120]u8 = undefined,
    notice_reason_len: usize = 0,
    /// A file over the size limit opened anyway: plain text, read only.
    read_only: bool = false,
    /// The button of a state or of the notice under the pointer.
    state_hot: ?u8 = null,
    /// The path row's Preview / Source switch: which word the pointer is over (1 Preview, 2 Source).
    switch_hot: u8 = 0,
    /// The path row's crumb under the pointer (index, or max for none) and the right edge the crumbs may use.
    crumb_hot: u8 = no_crumb,
    crumb_limit: f64 = 0,
    /// The editor's find and replace: the model, and the bar with its two fields.
    find: findmodel.Find,
    bar: ?objc.Object = null,
    q_field: ?objc.Object = null,
    r_field: ?objc.Object = null,
    bar_hot: ?u8 = null,
    /// Which field has the keyboard: 0 none, 1 find, 2 replace.
    bar_focus: u8 = 0,
    /// The ranges (UTF-16) carrying find fills, so they can be taken off.
    find_marks: std.ArrayList(u.Range) = .empty,
    ticks: ?objc.Object = null,
    /// Every match in UTF-16 (the text view's units) and the line of each, for the scroller's ticks.
    find_ranges: std.ArrayList(u.Range) = .empty,
    tick_lines: std.ArrayList(u32) = .empty,
    /// The image viewer: its scroll view, the image, and whether it still fits (kept fitting as the pane resizes).
    img_scroll: ?objc.Object = null,
    img: ?objc.Object = null,
    img_fit: bool = true,
    img_drag: ?u.Point = null,
    /// The image's markup pen, strokes and toolbar (`render/image.zig` `Markup`).
    img_markup: ?*anyopaque = null,
    /// The text of the last search, to tell a change from a caret move.
    flash_gen: u64 = 0,
    flash_range: ?u.Range = null,
    compare: ?objc.Object = null,
    /// The range that carries the current line mark, and the two bracket marks.
    mark_line: ?u.Range = null,
    mark_a: ?u.Range = null,
    mark_b: ?u.Range = null,
    /// Programmatic text changes do not count as edits.
    loading: bool = false,
    shown: bool = true,
    /// Faint fills on the other copies of the selected word.
    occ_marks: std.ArrayList(u.Range) = .empty,
    /// What differs from HEAD, for the bars in the gutter.
    changes: ?linechanges.Changes = null,
    /// Where code can fold, and the folded ranges (UTF-16, from the end of a region's first line to the end of its last).
    regions: ?fold.Regions = null,
    /// The latest edit's number: the regions are worked out 300 ms after the last one.
    regions_gen: u64 = 0,
    folds: std.ArrayList(u.Range) = .empty,
    /// Folds an edit opened, whose glyphs are made again once the storage is at rest.
    opened: std.ArrayList(u.Range) = .empty,
    /// The " ⋯ " chips on screen (in the text view's coordinates), the view that draws them and the indent guides,
    /// and the change peek that is open.
    chips: std.ArrayList(Chip) = .empty,
    deco: ?objc.Object = null,
    peek: ?*Peek = null,
    /// Bumped by each git read: a result for an older one is dropped.
    diff_gen: u64 = 0,
    /// The renderer this file has (by its name), whether the tab shows the source instead, and what a rendered view
    /// keeps (freed with it) and says in the status row.
    render_kind: ?renderkind.Kind = null,
    show_raw: bool = false,
    render_ctx: ?*anyopaque = null,
    render_free: ?*const fn (?*anyopaque) void = null,
    facts: [facts_cap]u8 = undefined,
    facts_len: usize = 0,
};

const Chip = struct { rect: u.Rect, fold: u.Range };

pub const Notice = enum { none, changed, deleted, save_failed, render_failed };

/// The most the status row's facts can hold.
pub const facts_cap: usize = 256;
const fv_notice_cap: usize = 120;
var lb_dummy: [24]u8 = undefined;

/// A renderer's facts changed (the selected node of a JSON tree): the status row follows.
pub fn setFacts(fv: *FileView, text: []const u8) void {
    const n = @min(text.len, fv.facts.len);
    @memcpy(fv.facts[0..n], text[0..n]);
    fv.facts_len = n;
    redraw(fv);
}

var view_class: ?objc.Class = null;
var delegate_class: ?objc.Class = null;
var ruler_class: ?objc.Class = null;
var text_class: ?objc.Class = null;
var bar_class: ?objc.Class = null;
var field_class: ?objc.Class = null;
var ticks_class: ?objc.Class = null;
var bar_delegate: ?objc.Object = null;
var deco_class: ?objc.Class = null;
var peek_class: ?objc.Class = null;
/// Every file view alive: a git read that ends after its view is gone finds that out here.
var live_views: std.ArrayList(*FileView) = .empty;

fn isLive(fv: *FileView) bool {
    for (live_views.items) |v| if (v == fv) return true;
    return false;
}

fn pal() theme.Palette {
    return window.palette;
}

pub fn winOf(fv: *FileView) ?*Win {
    return window.byUid(fv.uid);
}

pub fn fvOf(self: u.Id) ?*FileView {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn z(v: f64) f64 {
    return look.z(v);
}

fn ensureClasses() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTFileView", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "resizeSubviewsWithOldSize:", resizeSubviews },
    }, null);
    delegate_class = u.defineClass("NSObject", "MTEditorDelegate", "mt_ptr", .{
        .{ "textDidChange:", textDidChange },
        .{ "textViewDidChangeSelection:", selectionChanged },
        .{ "textStorage:didProcessEditing:range:changeInLength:", storageEdited },
        .{ "textView:doCommandBySelector:", doCommand },
        .{ "textView:shouldChangeTextInRange:replacementString:", shouldChange },
        .{ "mtScrolled:", scrolled },
        .{ "layoutManager:shouldGenerateGlyphs:properties:characterIndexes:font:forGlyphRange:", genGlyphs },
        .{ "layoutManager:shouldUseAction:forControlCharacterAtIndex:", ctrlAction },
        .{ "mtMagnified:", image.magnified },
    }, null);
    ruler_class = u.defineClass("NSRulerView", "MTGutter", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawHashMarksAndLabelsInRect:", drawGutter },
        .{ "mouseDown:", gutterDown },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    image.ensureClasses();
    deco_class = u.defineClass("NSView", "MTEditorDeco", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawDeco },
        .{ "hitTest:", decoHit },
        .{ "mouseDown:", decoDown },
    }, null);
    peek_class = u.defineClass("NSView", "MTChangePeek", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawPeek },
        .{ "mouseDown:", peekDown },
        .{ "mouseMoved:", peekMoved },
        .{ "mouseExited:", peekExited },
        .{ "scrollWheel:", peekScroll },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    // A class with no state of its own: the editor's text view is switched to it, to answer the right click.
    text_class = u.defineClass("NSTextView", "MTEditorText", null, .{
        .{ "menuForEvent:", textMenu },
    }, null);
    bar_class = u.defineClass("NSView", "MTFindBar", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawBar },
        .{ "mouseDown:", barDown },
        .{ "mouseMoved:", barMoved },
        .{ "mouseExited:", barExited },
        .{ "performKeyEquivalent:", barKeyEquivalent },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    field_class = u.defineClass("NSTextField", "MTBarField", "mt_ptr", .{
        .{ "becomeFirstResponder", fieldBecome },
    }, null);
    ticks_class = u.defineClass("NSView", "MTFindTicks", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawTicks },
        .{ "hitTest:", noHit },
    }, null);
    bar_delegate = u.defineClass("NSObject", "MTFindField", "mt_ptr", .{
        .{ "controlTextDidChange:", barTextChanged },
        .{ "controlTextDidBeginEditing:", barFieldBegan },
        .{ "controlTextDidEndEditing:", barFieldEnded },
        .{ "control:textView:doCommandBySelector:", barFieldCommand },
    }, null).msgSend(objc.Object, "new", .{});
}

fn noHit(_: u.Id, _: u.Sel, _: u.Point) callconv(.c) ?*anyopaque {
    return null;
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

// Colours and fonts

fn codeFont(scale: f64) objc.Object {
    // The Settings "Code font" family (N5), Menlo when unset.
    return @import("render/common.zig").monoFont(E.font_size * scale, false);
}

fn kindColor(k: syntax.Kind) ?theme.Color {
    const p = pal();
    return switch (k) {
        .keyword, .attribute, .constant => p.keyword,
        .link => p.accent,
        .type => p.type_,
        .string => p.string,
        .number => p.number,
        .comment => p.comment,
        .punctuation => p.secondary,
        .function, .property => null,
    };
}

var kind_colors: [11]?objc.Object = @splat(null);
var kind_colors_for: ?theme.Color = null;
var kind_comment: theme.Color = .{ .r = 0, .g = 0, .b = 0 };

fn kindColorObj(k: syntax.Kind) ?objc.Object {
    // The cache is per palette: a theme change drops it.
    const ac = pal().keyword;
    const cm = pal().comment;
    if (kind_colors_for == null or kind_colors_for.?.r != ac.r or kind_colors_for.?.g != ac.g or kind_colors_for.?.b != ac.b or kind_comment.r != cm.r or kind_comment.g != cm.g or kind_comment.b != cm.b) {
        kind_comment = cm;
        kind_colors = @splat(null);
        kind_colors_for = ac;
    }
    const i = @backingInt(k);
    if (kind_colors[i]) |c| return c;
    const c = kindColor(k) orelse return null;
    const o = draw.col(c, 1);
    _ = o.msgSend(objc.Object, "retain", .{});
    kind_colors[i] = o;
    return o;
}

fn attrKey(name: [:0]const u8) u.Id {
    return u.str(name).value;
}

// Creating and destroying

/// A file view for `pane`, added to `parent`. The content is read at once.
pub fn create(w: *Win, pane: ws.Id, path: []const u8, parent: objc.Object) ?*FileView {
    ensureClasses();
    const fv = gpa.create(FileView) catch return null;
    const pz = gpa.dupeSentinel(u8, path, 0) catch {
        gpa.destroy(fv);
        return null;
    };
    const view = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{parent.getProperty(u.Rect, "bounds")});
    fv.* = .{ .uid = w.uid, .pane = pane, .view = view, .path = pz, .find = findmodel.Find.init(gpa) };
    live_views.append(gpa, fv) catch {};
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 0)});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    overlay.registerUndoableTooltip(view, viewTip);
    fv.delegate = delegate_class.?.msgSend(objc.Object, "new", .{});
    fv.delegate.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    parent.msgSend(void, "addSubview:", .{view.value});
    view.msgSend(void, "setHidden:", .{true});
    fv.shown = false;
    load(fv);
    relayout(fv);
    return fv;
}

pub fn destroy(fv: *FileView) void {
    unload(fv);
    fv.find.deinit();
    fv.find_marks.deinit(gpa);
    fv.find_ranges.deinit(gpa);
    fv.tick_lines.deinit(gpa);
    fv.occ_marks.deinit(gpa);
    fv.folds.deinit(gpa);
    fv.opened.deinit(gpa);
    fv.chips.deinit(gpa);
    if (fv.regions) |r| r.deinit(gpa);
    if (fv.changes) |*c| c.deinit();
    for (live_views.items, 0..) |v, i| if (v == fv) {
        _ = live_views.swapRemove(i);
        break;
    };
    overlay.unregisterTooltip(fv.view); // the view is still alive here: removed from its parent right below
    fv.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    fv.delegate.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    fv.view.msgSend(void, "removeFromSuperview", .{});
    // Ends our +1 of `alloc` / `new`. Autorelease: destroy can run inside an event handler of the view.
    fv.view.msgSend(void, "autorelease", .{});
    fv.delegate.msgSend(void, "autorelease", .{});
    fv.line_starts.deinit(gpa);
    gpa.free(fv.path);
    gpa.destroy(fv);
}

/// A file pane's path changed (a preview replaced by the next one): the view shows the new file.
pub fn setPath(fv: *FileView, path: []const u8) void {
    if (std.mem.eql(u8, fv.path, path)) return;
    const pz = gpa.dupeSentinel(u8, path, 0) catch return;
    gpa.free(fv.path);
    fv.path = pz;
    unload(fv);
    load(fv);
    relayout(fv);
    redraw(fv);
}

fn unload(fv: *FileView) void {
    fv.save_gen += 1;
    removeBar(fv);
    closeCompare(fv);
    fv.read_only = false;
    if (fv.text) |t| {
        t.getProperty(objc.Object, "layoutManager").msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        t.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        // The storage outlives the delegate (it dies when the pool drains), so it must not keep a pointer to it.
        t.getProperty(objc.Object, "textStorage").msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    }
    if (fv.render_free) |f| f(fv.render_ctx);
    fv.render_ctx = null;
    fv.render_free = null;
    fv.facts_len = 0;
    closePeek(fv);
    if (fv.deco) |d| d.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    fv.deco = null;
    fv.chips.clearRetainingCapacity();
    fv.opened.clearRetainingCapacity();
    fv.diff_gen += 1;
    fv.folds.clearRetainingCapacity();
    fv.occ_marks.clearRetainingCapacity();
    if (fv.regions) |r| r.deinit(gpa);
    fv.regions = null;
    if (fv.changes) |*c| c.deinit();
    fv.changes = null;
    if (fv.text != null or fv.img_scroll != null) u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{}).msgSend(void, "removeObserver:", .{fv.delegate.value});
    if (fv.img_scroll) |sc| {
        const doc = sc.getProperty(u.Id, "documentView");
        if (doc != null) u.obj(doc).setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    }
    if (fv.ruler) |r| r.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    if (fv.content) |c| c.msgSend(void, "removeFromSuperview", .{});
    fv.content = null;
    image.freeMarkup(fv);
    fv.img_scroll = null;
    fv.img = null;
    fv.text = null;
    fv.ruler = null;
    fv.mark_line = null;
    fv.mark_a = null;
    fv.mark_b = null;
    fv.notice = .none;
    fv.find_marks.clearRetainingCapacity();
    fv.line_starts.clearRetainingCapacity();
}

fn baseName(fv: *const FileView) []const u8 {
    return std.fs.path.basename(fv.path);
}

fn load(fv: *FileView) void {
    fv.viewer = textfile.viewerFor(baseName(fv));
    fv.lang = syntax.languageOf(baseName(fv));
    fv.state = .text;
    const st = @import("../agent/fsutil.zig").stat(fv.path);
    fv.size = if (st) |s| s.size else 0;
    if (st == null) {
        fv.state = .missing;
        return;
    }
    switch (fv.viewer) {
        .image => return image.load(fv),
        .pdf => return pdf.load(fv),
        .media => return media.load(fv),
        .editor => {},
    }
    fv.render_kind = renderkind.of(baseName(fv));
    // Office and iWork files go to Quick Look before the bytes are read: the editor could not show them.
    if (fv.render_kind == .quicklook and renderContent(fv, "")) return;
    // A renderer takes files over the editor's 5 MB (CSV 50 MB, JSON and notebook 20 MB): the bytes go to the
    // renderer only, and the source stays behind "Open Anyway".
    const render_big = !fv.show_raw and fv.size > textfile.edit_limit and (if (fv.render_kind) |k| fv.size <= k.byteLimit() and k != .quicklook else false);
    var l = textfile.readLimit(gpa, fv.path, if (render_big) fv.render_kind.?.byteLimit() else textfile.edit_limit);
    defer l.deinit(gpa);
    fv.state = l.content;
    switch (l.content) {
        .text => {
            fv.doc = editbuf.Doc.fromLoaded(l);
            const want = fv.render_kind != null and fv.render_kind != .quicklook and !fv.show_raw;
            if (want and renderContent(fv, l.text)) return;
            if (render_big) {
                // The renderer could not show it and the editor is too small for it: the too-large state.
                fv.state = .too_large;
                return;
            }
            buildEditor(fv, l.text);
            // The renderer could not show the file: the source shows, and the notice says why.
            if (want) {
                var mb: [fv_notice_cap]u8 = undefined;
                var bad_line: usize = 0;
                const msg: []const u8 = if (fv.render_kind == .json)
                    jsonindex.failureText(gpa, l.text, renderkind.jsonLines(fv.path), &mb, &bad_line)
                else
                    std.fmt.bufPrint(&mb, "This file couldn't be shown as a {s}. Showing the source.", .{std.ascii.lowerString(&lb_dummy, fv.render_kind.?.label())}) catch "Showing the source.";
                setNotice(fv, .render_failed, msg);
                // The source opens with the caret on the bad line.
                if (bad_line > 0) caretOnLine(fv, bad_line);
            }
        },
        // Whatever does not decode as text opens as hex; a text file too large to edit stays a state.
        .binary => _ = hexview.load(fv),
        .too_large => if (headIsBinary(fv)) {
            _ = hexview.load(fv);
        },
        .missing, .unreadable => {},
    }
}

/// The first 8 KB of the file do not decode as text.
fn headIsBinary(fv: *const FileView) bool {
    var head: [8192]u8 = undefined;
    const n = @import("../agent/fsutil.zig").readAt(fv.path, 0, &head);
    return !hexmodel.headIsText(head[0..n], n == head.len);
}

// Viewers

/// The renderer's view for the file, in place of the editor. False when it cannot be made: the editor shows.
fn renderContent(fv: *FileView, text: []const u8) bool {
    const kind = fv.render_kind orelse return false;
    const folder = if (winOf(fv)) |w| (w.model.folder orelse (std.fs.path.dirname(fv.path) orelse "/")) else (std.fs.path.dirname(fv.path) orelse "/");
    var built = render.build(kind, fv.path, folder, text) orelse return false;
    fv.render_ctx = built.ctx;
    fv.render_free = built.free;
    @memcpy(fv.facts[0..built.facts_len], built.facts[0..built.facts_len]);
    fv.facts_len = built.facts_len;
    if (kind == .json) jsontree.attach(built.ctx, fv);
    if (kind == .delimited) delimited.attach(built.ctx, fv);
    if (kind == .markdown or kind == .notebook) markdown.attach(built.ctx, fv);
    addContent(fv, built.view);
    return true;
}

/// The path row's toggle between the rendered view and the source.
pub fn toggleSource(fv: *FileView) void {
    const kind = fv.render_kind orelse return;
    if (!kind.hasSource()) return;
    fv.show_raw = !fv.show_raw;
    reloadFull(fv);
}

fn hasToggle(fv: *const FileView) bool {
    const k = fv.render_kind orelse return false;
    // Over the editor's limit the toggle stays while a renderer could take the file (the way back from Open Anyway's state).
    return k.hasSource() and (fv.state == .text or (fv.state == .too_large and fv.size <= k.byteLimit()));
}

/// The two-word box of the path row: one bordered box, a hairline between the words.
fn toggleRect(b: u.Rect) u.Rect {
    const w = switchWords(&.{}).w;
    return .{ .x = b.w - z(E.path_inset) - w, .y = (rowH() - z(look.segment.height)) / 2, .w = w, .h = z(look.segment.height) };
}

const SwitchWords = struct { w: f64, preview_w: f64 };

fn switchWords(_: *const [0]u8) SwitchWords {
    const fs = z(look.font.caption);
    const pw = draw.textWidth("Preview", fs, .regular) + 2 * z(look.segment.padding);
    const sw = draw.textWidth("Source", fs, .regular) + 2 * z(look.segment.padding);
    return .{ .w = pw + 1 + sw, .preview_w = pw };
}

/// 1 over the Preview word, 2 over Source, 0 elsewhere.
fn switchAt(b: u.Rect, p: u.Point) u8 {
    const box = toggleRect(b);
    if (!inRect(box, p)) return 0;
    return if (p.x < box.x + switchWords(&.{}).preview_w) 1 else 2;
}

/// the reference design `PreviewSourceSwitch.segment`: the word that is not selected carries ⇧⌘V in its tooltip.
fn switchTip(fv: *const FileView, which: u8) []const u8 {
    const selected = (which == 2) == fv.show_raw;
    if (selected) return if (which == 1) "Preview" else "Source";
    return if (which == 1) "Show Preview (\u{21E7}\u{2318}V)" else "Show Source (\u{21E7}\u{2318}V)";
}

/// The switch sets the view it names; a click on the word already shown changes nothing.
fn setRaw(fv: *FileView, raw: bool) void {
    if (fv.show_raw != raw) toggleSource(fv);
}

pub fn addContent(fv: *FileView, v: objc.Object) void {
    fv.content = v;
    fv.view.msgSend(void, "addSubview:", .{v.value});
}

pub fn imageKey(fv: *FileView, what: image.ZoomKey) bool {
    if (pdf.ctxOf(fv)) |ctx| {
        if (!fv.shown) return false;
        pdf.zoomKey(ctx, switch (what) {
            .in => 0,
            .out => 1,
            .fit => 2,
        });
        return true;
    }
    return image.key(fv, what);
}

// The editor

fn styleText(fv: *FileView, tv: objc.Object, scroll: objc.Object) void {
    _ = fv;
    const p = pal();
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setHasHorizontalScroller:", .{true});
    scroll.msgSend(void, "setAutohidesScrollers:", .{true});
    scroll.msgSend(void, "setDrawsBackground:", .{true});
    scroll.msgSend(void, "setBackgroundColor:", .{draw.col(p.background, 1).value});
    tv.msgSend(void, "setRichText:", .{false});
    tv.msgSend(void, "setImportsGraphics:", .{false});
    tv.msgSend(void, "setAutomaticQuoteSubstitutionEnabled:", .{false});
    tv.msgSend(void, "setAutomaticDashSubstitutionEnabled:", .{false});
    tv.msgSend(void, "setAutomaticTextReplacementEnabled:", .{false});
    tv.msgSend(void, "setAutomaticSpellingCorrectionEnabled:", .{false});
    tv.msgSend(void, "setAutomaticLinkDetectionEnabled:", .{false});
    tv.msgSend(void, "setContinuousSpellCheckingEnabled:", .{false});
    tv.msgSend(void, "setBackgroundColor:", .{draw.col(p.background, 1).value});
    tv.msgSend(void, "setDrawsBackground:", .{true});
    tv.msgSend(void, "setTextColor:", .{draw.col(p.text, 1).value});
    tv.msgSend(void, "setInsertionPointColor:", .{draw.col(p.accent, 1).value});
    tv.msgSend(void, "setFont:", .{codeFont(look.scale).value});
    tv.msgSend(void, "setTextContainerInset:", .{u.Size{ .w = z(E.text_inset_leading), .h = z(E.text_inset_top) }});
    // Lines do not wrap: the view grows with the longest one.
    const tc = tv.getProperty(objc.Object, "textContainer");
    tc.msgSend(void, "setWidthTracksTextView:", .{false});
    tc.msgSend(void, "setContainerSize:", .{u.Size{ .w = 1.0e7, .h = 1.0e7 }});
    tv.msgSend(void, "setHorizontallyResizable:", .{true});
    tv.msgSend(void, "setMaxSize:", .{u.Size{ .w = 1.0e7, .h = 1.0e7 }});
    const sel = u.cls("NSMutableDictionary").msgSend(objc.Object, "dictionary", .{});
    sel.msgSend(void, "setObject:forKey:", .{ draw.col(p.accent, look.editor.selection).value, attrKey("NSBackgroundColor") });
    tv.msgSend(void, "setSelectedTextAttributes:", .{sel.value});
    applyLineHeight(tv);
}

/// A fixed line height of 18 points, for typing and for the text that is there.
fn applyLineHeight(tv: objc.Object) void {
    const ps = u.cls("NSMutableParagraphStyle").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    ps.msgSend(void, "setMinimumLineHeight:", .{z(E.line)});
    ps.msgSend(void, "setMaximumLineHeight:", .{z(E.line)});
    const ta = tv.getProperty(objc.Object, "typingAttributes").msgSend(objc.Object, "mutableCopy", .{}).msgSend(objc.Object, "autorelease", .{});
    ta.msgSend(void, "setObject:forKey:", .{ ps.value, attrKey("NSParagraphStyle") });
    tv.msgSend(void, "setTypingAttributes:", .{ta.value});
}

fn buildEditor(fv: *FileView, text: []const u8) void {
    const scroll = u.cls("NSTextView").msgSend(objc.Object, "scrollableTextView", .{});
    u.overlayScroller(scroll);
    const tv = scroll.getProperty(objc.Object, "documentView");
    styleText(fv, tv, scroll);
    tv.msgSend(void, "setAllowsUndo:", .{true});
    tv.msgSend(void, "setDelegate:", .{fv.delegate.value});
    tv.getProperty(objc.Object, "layoutManager").msgSend(void, "setDelegate:", .{fv.delegate.value});
    // Pinch zooms the text, never below its size.
    scroll.msgSend(void, "setAllowsMagnification:", .{true});
    scroll.msgSend(void, "setMinMagnification:", .{@as(f64, 1)});
    scroll.msgSend(void, "setMaxMagnification:", .{@as(f64, 3)});
    _ = objc.c.object_setClass(tv.value, text_class.?.value);
    fv.text = tv;
    fv.wrap = fv.lang.markdown or std.mem.eql(u8, fv.lang.id, "plaintext");
    if (fv.wrap) applyWrap(fv);
    fv.loading = true;
    tv.msgSend(void, "setString:", .{u.strn(text).value});
    fv.loading = false;
    // Edits move the folds: the storage reports each one.
    tv.getProperty(objc.Object, "textStorage").msgSend(void, "setDelegate:", .{fv.delegate.value});
    const deco = deco_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }});
    deco.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    tv.msgSend(void, "addSubview:", .{deco.value});
    deco.msgSend(void, "release", .{});
    fv.deco = deco;
    applyStorageLineHeight(tv);
    tv.getProperty(objc.Object, "undoManager").msgSend(void, "removeAllActions", .{});
    // The line number gutter.
    const r = ruler_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithScrollView:orientation:", .{ scroll.value, @as(i64, 1) });
    r.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    scroll.msgSend(void, "setVerticalRulerView:", .{r.value});
    r.msgSend(void, "release", .{}); // the scroll view owns the ruler; `fv.ruler` is borrowed and cleared in unload
    scroll.msgSend(void, "setHasVerticalRuler:", .{true});
    scroll.msgSend(void, "setRulersVisible:", .{true});
    fv.ruler = r;
    // Scrolling re-colours what comes into view.
    const clip = scroll.getProperty(objc.Object, "contentView");
    clip.msgSend(void, "setPostsBoundsChangedNotifications:", .{true});
    u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{})
        .msgSend(void, "addObserver:selector:name:object:", .{ fv.delegate.value, objc.sel("mtScrolled:").value, u.str("NSViewBoundsDidChangeNotification").value, clip.value });
    addContent(fv, scroll);
    rebuildLines(fv);
    sizeGutter(fv);
    computeRegions(fv);
    loadChanges(fv);
    highlight(fv);
    updateCaret(fv);
}

/// The bytes as text, each invalid sequence one U+FFFD (Swift's `String(decoding:)`).
fn lossy(bytes: []const u8) ![]u8 {
    if (std.unicode.utf8ValidateSlice(bytes)) return gpa.dupe(u8, bytes);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < bytes.len) {
        const n = std.unicode.utf8ByteSequenceLength(bytes[i]) catch 0;
        if (n > 0 and i + n <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i .. i + n])) {
            try out.appendSlice(gpa, bytes[i .. i + n]);
            i += n;
        } else {
            try out.appendSlice(gpa, "\u{FFFD}");
            i += 1;
        }
    }
    return out.toOwnedSlice(gpa);
}

/// The largest file "Open Anyway" reads on the main thread (it was up to 1 GB, read whole and copied again by `lossy`).
/// shortcut: above this the file is only revealed in Finder; read in chunks on a worker if larger files must open here.
const open_anyway_max: u64 = 2 * 1024 * 1024;

/// "Open Anyway" on a file over the size limit: plain, read-only text without highlighting (the reference design
/// `FileDocument.openAnyway`).
pub fn openAnyway(fv: *FileView) void {
    if (fv.state != .too_large or fv.size > open_anyway_max) return;
    const data = @import("../agent/fsutil.zig").readFile(gpa, fv.path, @intCast(@min(fv.size + 1, open_anyway_max + 1))) orelse {
        fv.state = .unreadable;
        return redraw(fv);
    };
    defer gpa.free(data);
    const text = lossy(data) catch return;
    defer gpa.free(text);
    fv.read_only = true;
    fv.lang = syntax.plain_text;
    fv.state = .text;
    fv.doc = editbuf.Doc.fromLoaded(.{ .content = .text, .text = text, .size = fv.size });
    buildEditor(fv, text);
    if (fv.text) |tv| tv.msgSend(void, "setEditable:", .{false});
    relayout(fv);
    redraw(fv);
}

fn applyStorageLineHeight(tv: objc.Object) void {
    const ps = u.cls("NSMutableParagraphStyle").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
    ps.msgSend(void, "setMinimumLineHeight:", .{z(E.line)});
    ps.msgSend(void, "setMaximumLineHeight:", .{z(E.line)});
    const storage = tv.getProperty(objc.Object, "textStorage");
    const n = storage.msgSend(u64, "length", .{});
    storage.msgSend(void, "addAttribute:value:range:", .{ attrKey("NSParagraphStyle"), ps.value, u.Range{ .location = 0, .length = n } });
}

fn textOf(fv: *FileView) []const u8 {
    const tv = fv.text orelse return "";
    return u.utf8(tv.msgSend(objc.Object, "string", .{}));
}

fn rebuildLines(fv: *FileView) void {
    defer flushOpened(fv);
    fv.line_starts.clearRetainingCapacity();
    fv.line_starts.append(gpa, 0) catch return;
    const tv = fv.text orelse return;
    const s = tv.msgSend(objc.Object, "string", .{});
    const n = s.msgSend(u64, "length", .{});
    if (n == 0) return;
    const buf = gpa.alloc(u16, n) catch return;
    defer gpa.free(buf);
    s.msgSend(void, "getCharacters:range:", .{ buf.ptr, u.Range{ .location = 0, .length = n } });
    for (buf, 0..) |ch, i| if (ch == '\n') fv.line_starts.append(gpa, @intCast(i + 1)) catch return;
}

/// 0-based line of a UTF-16 offset.
fn lineAt(fv: *const FileView, off: usize) usize {
    var lo: usize = 0;
    var hi: usize = fv.line_starts.items.len;
    while (lo + 1 < hi) {
        const mid = (lo + hi) / 2;
        if (fv.line_starts.items[mid] <= off) lo = mid else hi = mid;
    }
    return lo;
}

fn sizeGutter(fv: *FileView) void {
    const r = fv.ruler orelse return;
    const digits = @max(E.gutter_digits, std.fmt.count("{d}", .{fv.line_starts.items.len}));
    const dw = draw.textWidth("0", E.font_size * look.scale - 1, .mono);
    r.msgSend(void, "setRuleThickness:", .{z(E.gutter_leading) + dw * @as(f64, @floatFromInt(digits)) + z(E.gutter_trailing)});
}

fn drawGutter(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    const tv = fv.text orelse return;
    const ruler = u.obj(self);
    const p = pal();
    const b = ruler.getProperty(u.Rect, "bounds");
    draw.fillRect(b, p.background, 1);
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const vis = tv.getProperty(u.Rect, "visibleRect");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const bound = u.Rect{ .x = vis.x - origin.x, .y = vis.y - origin.y, .w = vis.w, .h = vis.h };
    const grange = lm.msgSend(u.Range, "glyphRangeForBoundingRect:inTextContainer:", .{ bound, tc.value });
    const crange = lm.msgSend(u.Range, "characterRangeForGlyphRange:actualGlyphRange:", .{ grange, @as(?*anyopaque, null) });
    const nchars = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    var line = lineAt(fv, @intCast(crange.location));
    const fsize = E.font_size * look.scale - 1;
    var nb: [16]u8 = undefined;
    while (line < fv.line_starts.items.len) : (line += 1) {
        const start: usize = fv.line_starts.items[line];
        if (start > crange.location + crange.length and start < nchars) break;
        var rect: u.Rect = undefined;
        if (start >= nchars) {
            // The empty line after a final newline.
            rect = lm.getProperty(u.Rect, "extraLineFragmentRect");
            if (rect.h == 0) {
                if (nchars > 0) break;
                rect = .{ .x = 0, .y = 0, .w = 1, .h = z(E.line) };
            }
        } else {
            const g = lm.msgSend(u64, "glyphIndexForCharacterAtIndex:", .{@as(u64, start)});
            rect = lm.msgSend(u.Rect, "lineFragmentRectForGlyphAtIndex:effectiveRange:", .{ g, @as(?*anyopaque, null) });
        }
        // A line under a fold takes no room: no number.
        if (line > 0 and start > 0 and foldContaining(fv, start - 1) != null) continue;
        const pt = ruler.msgSend(u.Point, "convertPoint:fromView:", .{ u.Point{ .x = 0, .y = rect.y + origin.y }, tv.value });
        drawLineMarks(fv, b, line, pt.y, rect.h);
        const label = std.fmt.bufPrint(&nb, "{d}", .{line + 1}) catch continue;
        const current = line + 1 == fv.cur_line;
        const w = draw.textWidth(label, fsize, .mono);
        draw.textFace(label, b.w - z(E.gutter_trailing) - w, pt.y + (rect.h - (fsize + 5)) / 2 + 1, w + 2, fsize, if (current) p.text else p.tertiary, .mono);
        if (start >= nchars) break;
    }
}

// Marks: the current line and the brackets

fn setMark(fv: *FileView, slot: *?u.Range, range: ?u.Range, color: theme.Color, alpha: f64) void {
    const tv = fv.text orelse return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const n = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    if (slot.*) |old| if (old.location + old.length <= n) lm.msgSend(void, "removeTemporaryAttribute:forCharacterRange:", .{ attrKey("NSBackgroundColor"), old });
    slot.* = null;
    if (range) |r| if (r.length > 0 and r.location + r.length <= n) {
        lm.msgSend(void, "addTemporaryAttribute:value:forCharacterRange:", .{ attrKey("NSBackgroundColor"), draw.col(color, alpha).value, r });
        slot.* = r;
    };
}

fn updateCaret(fv: *FileView) void {
    const tv = fv.text orelse return;
    const sel = tv.getProperty(u.Range, "selectedRange");
    const line = lineAt(fv, @intCast(sel.location));
    fv.cur_line = line + 1;
    fv.cur_col = @as(usize, @intCast(sel.location)) - fv.line_starts.items[line] + 1;
    fv.cur_sel = @intCast(sel.length);
    const p = pal();
    if (sel.length == 0 and line < fv.line_starts.items.len) {
        const start: u64 = fv.line_starts.items[line];
        const end: u64 = if (line + 1 < fv.line_starts.items.len) fv.line_starts.items[line + 1] - 1 else tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
        setMark(fv, &fv.mark_line, .{ .location = start, .length = end - start }, p.text, E.current_line);
    } else setMark(fv, &fv.mark_line, null, p.text, 0);
    markBrackets(fv, sel);
    markOccurrences(fv);
    // The current line's fill ran over the find fills of its line: they go back on.
    if (fv.find.is_open) markFind(fv);
    redraw(fv);
    if (fv.ruler) |r| r.msgSend(void, "setNeedsDisplay:", .{true});
}

fn markBrackets(fv: *FileView, sel: u.Range) void {
    const tv = fv.text orelse return;
    const p = pal();
    setMark(fv, &fv.mark_a, null, p.text, 0);
    setMark(fv, &fv.mark_b, null, p.text, 0);
    if (sel.length != 0) return;
    const s = tv.msgSend(objc.Object, "string", .{});
    const n = s.msgSend(u64, "length", .{});
    // A window of text around the caret: the partner of a bracket is usually near.
    const lo: u64 = if (sel.location > 4000) sel.location - 4000 else 0;
    const hi: u64 = @min(n, sel.location + 4000);
    const part = s.msgSend(objc.Object, "substringWithRange:", .{u.Range{ .location = lo, .length = hi - lo }});
    const bytes = u.utf8(part);
    const cur = editbuf.utf16ToByte(bytes, @intCast(sel.location - lo));
    const m = editbuf.matchBracket(bytes, cur) orelse return;
    const a = lo + editbuf.byteToUtf16(bytes, m.from);
    const b = lo + editbuf.byteToUtf16(bytes, m.to);
    setMark(fv, &fv.mark_a, .{ .location = a, .length = 1 }, p.text, E.bracket);
    setMark(fv, &fv.mark_b, .{ .location = b, .length = 1 }, p.text, E.bracket);
}

// Syntax colours for what is on screen (and 150 lines either side)

fn highlight(fv: *FileView) void {
    updateDeco(fv);
    highlightText(fv);
}

fn highlightText(fv: *FileView) void {
    const tv = fv.text orelse return;
    if (fv.lang.plain) return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const vis = tv.getProperty(u.Rect, "visibleRect");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const bound = u.Rect{ .x = vis.x - origin.x, .y = vis.y - origin.y, .w = @max(vis.w, 1), .h = @max(vis.h, 1) };
    const grange = lm.msgSend(u.Range, "glyphRangeForBoundingRect:inTextContainer:", .{ bound, tc.value });
    const crange = lm.msgSend(u.Range, "characterRangeForGlyphRange:actualGlyphRange:", .{ grange, @as(?*anyopaque, null) });
    const margin: usize = 150;
    const first_line = lineAt(fv, @intCast(crange.location));
    const last_line = lineAt(fv, @intCast(crange.location + crange.length));
    const lo_line = first_line -| margin;
    const hi_line = @min(fv.line_starts.items.len - 1, last_line + margin);
    const n = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    const lo_c: u64 = fv.line_starts.items[lo_line];
    const hi_c: u64 = if (hi_line + 1 < fv.line_starts.items.len) fv.line_starts.items[hi_line + 1] else n;
    const key = attrKey("NSColor");
    lm.msgSend(void, "removeTemporaryAttribute:forCharacterRange:", .{ key, u.Range{ .location = lo_c, .length = hi_c - lo_c } });
    const text = textOf(fv);
    var tokens: std.ArrayList(syntax.Token) = .empty;
    defer tokens.deinit(gpa);
    var state: syntax.State = .normal;
    var it = std.mem.splitScalar(u8, text, '\n');
    var line: usize = 0;
    while (it.next()) |raw| : (line += 1) {
        if (line > hi_line) break;
        const l = std.mem.trimEnd(u8, raw, "\r");
        tokens.clearRetainingCapacity();
        state = syntax.scan(gpa, &fv.lang, l, state, &tokens) catch return;
        if (line < lo_line) continue;
        const base: u64 = fv.line_starts.items[line];
        const ascii = l.len == syntax.utf16Len(l);
        for (tokens.items) |t| {
            const col = kindColorObj(t.kind) orelse continue;
            const a = if (ascii) t.start else syntax.utf16Len(l[0..t.start]);
            const b = if (ascii) t.end else syntax.utf16Len(l[0..t.end]);
            lm.msgSend(void, "addTemporaryAttribute:value:forCharacterRange:", .{ key, col.value, u.Range{ .location = base + a, .length = b - a } });
        }
    }
}

// Events from the text view

fn dirtyCheck(fv: *FileView) void {
    if (fv.loading) return;
    // A failed automatic save is tried again after the next edit, never on a timer.
    if (fv.notice == .save_failed) clearNotice(fv);
    const w = winOf(fv) orelse return;
    const d = fv.doc.isDirty(textOf(fv));
    const p = w.model.paneRef(fv.pane) orelse return;
    if (p.dirty != d or (d and p.preview)) {
        w.model.setDirty(fv.pane, d);
        window.chrome(w);
    }
    if (d and runtime.settings.auto_save) scheduleAutoSave(fv) else fv.save_gen += 1;
}

fn textDidChange(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    if (fv.loading) return;
    // The folds an edit touched were opened by `storageEdited`; the others stayed. Regions are worked out again when typing pauses.
    closePeek(fv);
    const lines_before = fv.line_starts.items.len;
    rebuildLines(fv);
    // The change bars move with the lines; the next git read replaces them.
    if (fv.changes) |*ch| {
        const caret = fv.text.?.getProperty(u.Range, "selectedRange").location;
        ch.shift(lineAt(fv, caret) + 1, @as(i64, @intCast(fv.line_starts.items.len)) - @as(i64, @intCast(lines_before)));
    }
    sizeGutter(fv);
    scheduleRegions(fv);
    highlight(fv);
    updateCaret(fv);
    findResearch(fv);
    dirtyCheck(fv);
}

fn selectionChanged(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    if (fv.loading or fv.text == null) return;
    revealSelection(fv);
    updateCaret(fv);
    // A click in the text makes this the active pane of its tab.
    const w = winOf(fv) orelse return;
    window.fileFocused(w, fv.pane);
}

fn scrolled(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    highlight(fv);
    markOccurrences(fv);
}

/// A selection that lands in a fold's hidden text (find, go to line, a search result, a click on a chip) opens
/// that fold and no other.
fn revealSelection(fv: *FileView) void {
    if (fv.folds.items.len == 0) return;
    const tv = fv.text orelse return;
    const sel = tv.getProperty(u.Range, "selectedRange");
    for ([2]u64{ sel.location, sel.location + sel.length }) |idx| {
        if (fold.hiding(u.Range, fv.folds.items, idx)) |f| unfoldRange(fv, f);
    }
}

/// NSTextStorageDelegate: an edit moves the folds after it, and opens the ones it touches.
fn storageEdited(self: u.Id, _: u.Sel, _: u.Id, mask: u64, range: u.Range, delta: i64) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    if (mask & 2 == 0 or fv.folds.items.len == 0) return;
    const old_len: i64 = @as(i64, @intCast(range.length)) - delta;
    fold.edited(u.Range, gpa, &fv.folds, &fv.opened, range.location, @intCast(@max(old_len, 0)), delta) catch {};
}

/// Glyphs of the folds an edit opened are made again, once the storage is at rest.
fn flushOpened(fv: *FileView) void {
    if (fv.opened.items.len == 0) return;
    var list = fv.opened;
    fv.opened = .empty;
    defer list.deinit(gpa);
    for (list.items) |r| relayoutFold(fv, r);
}

fn selectedBytes(fv: *FileView, text: []const u8) editbuf.Sel {
    const tv = fv.text.?;
    const r = tv.getProperty(u.Range, "selectedRange");
    return .{ .start = editbuf.utf16ToByte(text, @intCast(r.location)), .end = editbuf.utf16ToByte(text, @intCast(r.location + r.length)) };
}

/// Applies an edit through the text view, so undo records it, then puts the selection where the edit says.
fn applyEdit(fv: *FileView, text: []const u8, e: editbuf.Edit) void {
    const tv = fv.text orelse return;
    const a = editbuf.byteToUtf16(text, e.start);
    const b = editbuf.byteToUtf16(text, e.end);
    const range = u.Range{ .location = a, .length = b - a };
    if (e.move_only) {
        const m0 = editbuf.byteToUtf16(text, e.sel_start);
        tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = m0, .length = 0 }});
        return;
    }
    const ns = u.strn(e.insert);
    applying = true;
    const ok = tv.msgSend(bool, "shouldChangeTextInRange:replacementString:", .{ range, ns.value });
    applying = false;
    if (!ok) return;
    tv.getProperty(objc.Object, "textStorage").msgSend(void, "replaceCharactersInRange:withString:", .{ range, ns.value });
    tv.msgSend(void, "didChangeText", .{});
    const s0 = a + editbuf.byteToUtf16(e.insert, e.sel_start - e.start);
    const s1 = a + editbuf.byteToUtf16(e.insert, e.sel_end - e.start);
    tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = s0, .length = s1 - s0 }});
    tv.msgSend(void, "scrollRangeToVisible:", .{u.Range{ .location = s1, .length = 0 }});
}

/// Set while `applyEdit` runs, so the typing hook does not see the edit it made.
var applying = false;

/// Pairs (auto-closing brackets and quotes) work in code and markup, not in plain text or Markdown.
fn pairsOn(fv: *const FileView) bool {
    return !fv.lang.plain and !fv.lang.markdown;
}

/// A key typed into the editor: a bracket or quote pairs, steps over its closer or wraps the selection.
fn shouldChange(self: u.Id, _: u.Sel, tvid: u.Id, range: u.Range, repl: u.Id) callconv(.c) bool {
    if (applying or repl == null) return true;
    const fv = fvOf(self) orelse return true;
    const tv = fv.text orelse return true;
    if (fv.loading or tvid != tv.value or !pairsOn(fv)) return true;
    const ev = u.app().getProperty(u.Id, "currentEvent");
    if (ev == null or u.obj(ev).getProperty(u64, "type") != 10) return true;
    // A key typed into the editor itself, not a replacement made from the find bar.
    const win = tv.getProperty(u.Id, "window");
    if (win == null or u.obj(win).getProperty(u.Id, "firstResponder") != tv.value) return true;
    const str = u.utf8(u.obj(repl));
    if (str.len != 1 or str[0] >= 0x80) return true;
    const cur = tv.getProperty(u.Range, "selectedRange");
    if (cur.location != range.location or cur.length != range.length) return true;
    const text = textOf(fv);
    var e = (editbuf.typeChar(gpa, text, selectedBytes(fv, text), str[0], true) catch return true) orelse return true;
    defer e.deinit(gpa);
    applyEdit(fv, text, e);
    return false;
}

fn indentUnit(fv: *FileView, buf: []u8) []const u8 {
    return switch (fv.doc.indent) {
        .tabs => "\t",
        .spaces => |n| blk: {
            const k = @min(@as(usize, n), buf.len);
            @memset(buf[0..k], ' ');
            break :blk buf[0..k];
        },
    };
}

fn doCommand(self: u.Id, _: u.Sel, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const fv = fvOf(self) orelse return false;
    if (fv.text == null) return false;
    const cmd = std.mem.span(objc.c.sel_getName(sel));
    var ub: [16]u8 = undefined;
    const unit = indentUnit(fv, &ub);
    const text = textOf(fv);
    const s = selectedBytes(fv, text);
    if (std.mem.eql(u8, cmd, "insertNewline:")) {
        var e = editbuf.newline(gpa, text, s, unit) catch return false;
        defer e.deinit(gpa);
        applyEdit(fv, text, e);
        return true;
    }
    if (std.mem.eql(u8, cmd, "insertTab:")) {
        const multi = std.mem.indexOfScalar(u8, text[s.start..s.end], '\n') != null;
        var e = if (multi) (editbuf.indent(gpa, text, s, unit) catch return false) else blk: {
            const ins = gpa.dupe(u8, unit) catch return false;
            break :blk editbuf.Edit{ .start = s.start, .end = s.end, .insert = ins, .sel_start = s.start + ins.len, .sel_end = s.start + ins.len };
        };
        defer e.deinit(gpa);
        applyEdit(fv, text, e);
        return true;
    }
    if (std.mem.eql(u8, cmd, "deleteBackward:")) {
        const stop: ?usize = switch (fv.doc.indent) {
            .tabs => null,
            .spaces => |n| n,
        };
        var e = (editbuf.backspace(gpa, text, s, pairsOn(fv), stop) catch return false) orelse return false;
        defer e.deinit(gpa);
        applyEdit(fv, text, e);
        return true;
    }
    if (std.mem.eql(u8, cmd, "cancelOperation:")) {
        // Esc closes an open change peek (or any menu) first.
        if (fv.peek != null) {
            closePeek(fv);
            return true;
        }
        const w = winOf(fv) orelse return false;
        const h = overlay.hostFor(w.ns) orelse return false;
        if (h.menu == null) return false;
        overlay.closeMenu(h);
        return true;
    }
    if (std.mem.eql(u8, cmd, "insertBacktab:")) {
        var e = editbuf.outdent(gpa, text, s, fv.doc.indent.width()) catch return false;
        defer e.deinit(gpa);
        applyEdit(fv, text, e);
        return true;
    }
    return false;
}

// Commands the menu and keys reach

/// ⌘/: comments or uncomments the lines the selection touches.
pub fn toggleComment(fv: *FileView) void {
    if (fv.text == null) return;
    const prefix = fv.lang.commentPrefix() orelse return;
    const text = textOf(fv);
    var e = (editbuf.toggleComment(gpa, text, selectedBytes(fv, text), prefix) catch return) orelse return;
    defer e.deinit(gpa);
    applyEdit(fv, text, e);
}

/// ⌘] and ⌘[: one indent level onto or off every touched line.
pub fn shiftLines(fv: *FileView, right: bool) void {
    if (!isEditor(fv)) return;
    var ub: [16]u8 = undefined;
    const text = textOf(fv);
    const s = selectedBytes(fv, text);
    var e = (if (right) editbuf.indent(gpa, text, s, indentUnit(fv, &ub)) else editbuf.outdent(gpa, text, s, fv.doc.indent.width())) catch return;
    defer e.deinit(gpa);
    applyEdit(fv, text, e);
}

/// ⌘L: the caret's line, then each next line.
pub fn selectLine(fv: *FileView) void {
    if (!isEditor(fv)) return;
    const tv = fv.text.?;
    const text = textOf(fv);
    const r = editbuf.selectLine(text, selectedBytes(fv, text));
    const a = editbuf.byteToUtf16(text, r.start);
    const b = editbuf.byteToUtf16(text, r.end);
    tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = a, .length = b - a }});
    tv.msgSend(void, "scrollRangeToVisible:", .{u.Range{ .location = b, .length = 0 }});
}

/// ⇧⌘K.
pub fn deleteLines(fv: *FileView) void {
    if (!isEditor(fv) or fv.read_only) return;
    const text = textOf(fv);
    var e = (editbuf.deleteLines(gpa, text, selectedBytes(fv, text)) catch return) orelse return;
    defer e.deinit(gpa);
    applyEdit(fv, text, e);
}

/// ⌥↑ ⌥↓ move the touched lines; ⇧⌥↑ ⇧⌥↓ copy them.
pub fn moveLines(fv: *FileView, down: bool, copy: bool) void {
    if (!isEditor(fv) or fv.read_only) return;
    const text = textOf(fv);
    var e = (editbuf.moveLines(gpa, text, selectedBytes(fv, text), down, copy) catch return) orelse return;
    defer e.deinit(gpa);
    applyEdit(fv, text, e);
}

/// ⌥Z: lines wrap at the view's width, or run on.
pub fn toggleWrap(fv: *FileView) void {
    if (!isEditor(fv)) return;
    fv.wrap = !fv.wrap;
    applyWrap(fv);
}

fn applyWrap(fv: *FileView) void {
    const tv = fv.text orelse return;
    const scroll = tv.getProperty(objc.Object, "enclosingScrollView");
    const tc = tv.getProperty(objc.Object, "textContainer");
    if (fv.wrap) {
        const cw = if (scroll.value != null) scroll.getProperty(u.Size, "contentSize").w else 600;
        tv.msgSend(void, "setHorizontallyResizable:", .{false});
        tc.msgSend(void, "setWidthTracksTextView:", .{true});
        const f = tv.getProperty(u.Rect, "frame");
        tv.msgSend(void, "setFrameSize:", .{u.Size{ .w = cw, .h = f.h }});
        tc.msgSend(void, "setContainerSize:", .{u.Size{ .w = cw, .h = 1.0e7 }});
    } else {
        tc.msgSend(void, "setWidthTracksTextView:", .{false});
        tc.msgSend(void, "setContainerSize:", .{u.Size{ .w = 1.0e7, .h = 1.0e7 }});
        tv.msgSend(void, "setHorizontallyResizable:", .{true});
    }
    highlight(fv);
    if (fv.ruler) |r| r.msgSend(void, "setNeedsDisplay:", .{true});
}

// The editor's context menu: AppKit's menu without Speech, Layout Orientation and
// Substitutions, drawn in the kit's look instead of as a system menu.

const M_CUT: i64 = 9101;
const M_COPY: i64 = 9102;
const M_PASTE: i64 = 9103;
const M_ALL: i64 = 9104;
const M_UPPER: i64 = 9105;
const M_LOWER: i64 = 9106;
const M_CAPS: i64 = 9107;

fn textMenu(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) u.Id {
    const tv = u.obj(self);
    const fv = fvOf(tv.getProperty(u.Id, "delegate")) orelse return null;
    const w = winOf(fv) orelse return null;
    const has_sel = tv.getProperty(u.Range, "selectedRange").length > 0;
    const edit = !fv.read_only;
    const win_pt = u.obj(ev).getProperty(u.Point, "locationInWindow");
    const at = tv.msgSend(u.Point, "convertPoint:fromView:", .{ win_pt, @as(?*anyopaque, null) });
    const transforms = [_]overlay.Item{
        .{ .title = "Make Upper Case", .tag = M_UPPER },
        .{ .title = "Make Lower Case", .tag = M_LOWER },
        .{ .title = "Capitalize", .tag = M_CAPS },
    };
    const items = [_]overlay.Item{
        .{ .title = "Cut", .key = "\u{2318}X", .tag = M_CUT, .enabled = edit and has_sel },
        .{ .title = "Copy", .key = "\u{2318}C", .tag = M_COPY, .enabled = has_sel },
        .{ .title = "Paste", .key = "\u{2318}V", .tag = M_PASTE, .enabled = edit },
        .{ .title = "Select All", .key = "\u{2318}A", .tag = M_ALL },
        .{ .rule = true },
        .{ .title = "Transformations", .enabled = edit and has_sel, .children = &transforms },
    };
    overlay.showMenu(w.ns, tv, at, &items, fv, textMenuPicked);
    return null;
}

fn textMenuPicked(ctx: ?*anyopaque, tag: i64) void {
    const fv: *FileView = @ptrCast(@alignCast(ctx orelse return));
    const tv = fv.text orelse return;
    focus(fv);
    const sel: [:0]const u8 = switch (tag) {
        M_CUT => "cut:",
        M_COPY => "copy:",
        M_PASTE => "paste:",
        M_ALL => "selectAll:",
        M_UPPER => "uppercaseWord:",
        M_LOWER => "lowercaseWord:",
        M_CAPS => "capitalizeWord:",
        else => return,
    };
    tv.msgSend(void, sel, .{@as(?*anyopaque, null)});
}

/// The caret on line `n` (1-based) without taking the keyboard: a renderer that failed opens its source this way.
fn caretOnLine(fv: *FileView, n: usize) void {
    const tv = fv.text orelse return;
    const text = textOf(fv);
    const off = editbuf.byteToUtf16(text, editbuf.offsetOfLine(text, n));
    tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = off, .length = 0 }});
    tv.msgSend(void, "scrollRangeToVisible:", .{u.Range{ .location = off, .length = 0 }});
}

/// Go to Line: the caret to the start of line `n` (1-based), in view.
pub fn goToLine(fv: *FileView, n: usize) void {
    const tv = fv.text orelse return;
    const text = textOf(fv);
    const off = editbuf.byteToUtf16(text, editbuf.offsetOfLine(text, n));
    tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = off, .length = 0 }});
    revealSelection(fv);
    tv.msgSend(void, "scrollRangeToVisible:", .{u.Range{ .location = off, .length = 0 }});
    focus(fv);
}

/// Selects `len` UTF-8 bytes at `col` of 1-based `line` (a search result) and shows them.
pub fn reveal(fv: *FileView, line: usize, col: usize, len: usize) void {
    const tv = fv.text orelse return;
    const text = textOf(fv);
    const ls = editbuf.offsetOfLine(text, line);
    const a = editbuf.byteToUtf16(text, ls + col);
    const b = editbuf.byteToUtf16(text, @min(text.len, ls + col + len));
    tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = a, .length = b - a }});
    revealSelection(fv);
    tv.msgSend(void, "scrollRangeToVisible:", .{u.Range{ .location = a, .length = b - a }});
}

pub fn focus(fv: *FileView) void {
    const win = fv.view.getProperty(u.Id, "window");
    if (win == null) return;
    const target = fv.text orelse fv.content orelse fv.view;
    _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{target.value});
}

/// The number of lines of the text in front (Go to Line's placeholder).
pub fn lineCount(fv: *const FileView) usize {
    return if (fv.text != null and fv.state == .text) fv.line_starts.items.len else 0;
}

pub fn isEditor(fv: *const FileView) bool {
    return fv.text != null and fv.state == .text;
}

pub fn isDirty(fv: *FileView) bool {
    return fv.text != null and fv.state == .text and fv.doc.isDirty(textOf(fv));
}

// Saving

/// Says what the notice bar says, and shows it.
fn setNotice(fv: *FileView, n: Notice, reason: []const u8) void {
    fv.notice = n;
    const k = @min(reason.len, fv.notice_reason.len);
    @memcpy(fv.notice_reason[0..k], reason[0..k]);
    fv.notice_reason_len = k;
    relayout(fv);
    redraw(fv);
}

fn clearNotice(fv: *FileView) void {
    if (fv.notice == .none) return;
    fv.notice = .none;
    relayout(fv);
    redraw(fv);
}

fn afterWrite(fv: *FileView, text: []const u8) void {
    fv.doc.saved(text, fv.path);
    fv.save_gen += 1;
    loadChanges(fv);
    clearNotice(fv);
    if (winOf(fv)) |w| {
        w.model.setDirty(fv.pane, false);
        window.chrome(w);
    }
    relayout(fv);
    redraw(fv);
}

/// Writes the file. False (with an alert) when it cannot be written: a save the person asked for.
pub fn save(fv: *FileView) bool {
    if (fv.text == null or fv.state != .text or fv.read_only) return true;
    const text = textOf(fv);
    if (!textfile.writeAs(gpa, fv.path, text, fv.doc.line_ending, fv.doc.bom, fv.doc.encoding)) {
        if (winOf(fv)) |w| overlay.alert(w.ns, "Couldn't save the file", baseName(fv));
        return false;
    }
    afterWrite(fv, text);
    return true;
}

const AutoSave = struct { uid: u64, pane: ws.Id, gen: u64 };

fn scheduleAutoSave(fv: *FileView) void {
    fv.save_gen += 1;
    const t = gpa.create(AutoSave) catch return;
    t.* = .{ .uid = fv.uid, .pane = fv.pane, .gen = fv.save_gen };
    u.onMainAfter(750, t, autoSaveFired);
}

/// An automatic save, with the reference design's checks first (`FileDocument.saveAutomatically`): the file gone, changed on
/// disk, or not writable says so in the notice bar instead of writing.
fn autoSaveFired(ctx: ?*anyopaque) callconv(.c) void {
    const t: *AutoSave = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(t);
    const w = window.byUid(t.uid) orelse return;
    const fv = w.files.get(t.pane) orelse return;
    if (fv.save_gen != t.gen or !isDirty(fv) or !runtime.settings.auto_save or fv.notice != .none) return;
    const fsutil = @import("../agent/fsutil.zig");
    if (fsutil.stat(fv.path) == null) {
        if (fsutil.exists(fv.path)) setNotice(fv, .save_failed, "MeowTerm can't read this file.") else setNotice(fv, .deleted, "");
        return;
    }
    if (fv.doc.changedOnDisk(fv.path)) return setNotice(fv, .changed, "");
    // W_OK is 2.
    if (std.c.access(fv.path.ptr, 2) != 0) return setNotice(fv, .save_failed, "This file is read-only. Your edits aren't saved.");
    const text = textOf(fv);
    if (!textfile.writeAs(gpa, fv.path, text, fv.doc.line_ending, fv.doc.bom, fv.doc.encoding)) return setNotice(fv, .save_failed, "The file could not be written.");
    afterWrite(fv, text);
}

/// Reload Tab: a file with no edits reads its disk again in place; one with edits is left as it is (the reference design
/// `Workspace.reload`), and the notice bar is where a changed file asks.
pub fn reload(fv: *FileView) void {
    if (isDirty(fv)) return;
    reloadInPlace(fv);
}

/// A full read: the view is made again (a state's Try Again, a file that came back).
fn reloadFull(fv: *FileView) void {
    unload(fv);
    load(fv);
    if (winOf(fv)) |w| {
        w.model.setDirty(fv.pane, false);
        window.chrome(w);
    }
    relayout(fv);
    redraw(fv);
}

/// Replaces only what changed, so the caret and scroll stay, and flashes the new lines (the reference design
/// `FileDocument.reloadInPlace`, `CodeEditor.replaceFromDisk`).
fn reloadInPlace(fv: *FileView) void {
    const tv = fv.text orelse return reloadFull(fv);
    if (fv.read_only or fv.state != .text) return reloadFull(fv);
    var l = textfile.read(gpa, fv.path);
    defer l.deinit(gpa);
    if (l.content != .text) return reloadFull(fv);
    const old = gpa.dupe(u8, textOf(fv)) catch return;
    defer gpa.free(old);
    const span = editbuf.changedSpan(old, l.text);
    if (span.start != span.old_end or span.start != span.new_end) {
        const a = editbuf.byteToUtf16(old, span.start);
        const b = editbuf.byteToUtf16(old, span.old_end);
        const inserted = l.text[span.start..span.new_end];
        const new_len = syntax.utf16Len(inserted);
        const sel = tv.getProperty(u.Range, "selectedRange");
        fv.loading = true;
        tv.getProperty(objc.Object, "textStorage").msgSend(void, "replaceCharactersInRange:withString:", .{ u.Range{ .location = a, .length = b - a }, u.strn(inserted).value });
        applyStorageLineHeight(tv);
        // Our undo steps point at text that is gone.
        tv.getProperty(objc.Object, "undoManager").msgSend(void, "removeAllActions", .{});
        var caret: u64 = sel.location;
        if (caret > a + (b - a)) caret = caret + new_len - (b - a) else if (caret > a) caret = a;
        const total = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
        tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = @min(caret, total), .length = 0 }});
        fv.loading = false;
        rebuildLines(fv);
        sizeGutter(fv);
        highlight(fv);
        updateCaret(fv);
        if (fv.find.is_open) findResearch(fv);
        flashLines(fv, .{ .location = a, .length = new_len });
    }
    fv.doc = editbuf.Doc.fromLoaded(l);
    fv.notice = .none;
    if (winOf(fv)) |w| {
        w.model.setDirty(fv.pane, false);
        window.chrome(w);
    }
    relayout(fv);
    redraw(fv);
}

// The flash of lines a reload from disk wrote: the diff's add fill, fading over 1.2 s.

const flash_ms: u64 = 1200;
const flash_steps: u64 = 8;
const Flash = struct { uid: u64, pane: ws.Id, gen: u64, step: u64 };

fn flashLines(fv: *FileView, range: u.Range) void {
    if (range.length == 0 or overlay.reduceMotion()) return;
    const tv = fv.text orelse return;
    // The whole lines the range touches.
    const first = lineAt(fv, @intCast(range.location));
    const last = lineAt(fv, @intCast(range.location + range.length));
    const lo: u64 = fv.line_starts.items[first];
    const total = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    const hi: u64 = if (last + 1 < fv.line_starts.items.len) fv.line_starts.items[last + 1] else total;
    fv.flash_gen += 1;
    fv.flash_range = .{ .location = lo, .length = hi - lo };
    paintFlash(fv, 0);
    const f = gpa.create(Flash) catch return;
    f.* = .{ .uid = fv.uid, .pane = fv.pane, .gen = fv.flash_gen, .step = 1 };
    u.onMainAfter(flash_ms / flash_steps, f, flashStep);
}

fn paintFlash(fv: *FileView, step: u64) void {
    const tv = fv.text orelse return;
    const range = fv.flash_range orelse return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const n = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    if (range.location + range.length > n) return;
    if (step >= flash_steps) {
        lm.msgSend(void, "removeTemporaryAttribute:forCharacterRange:", .{ attrKey("NSBackgroundColor"), range });
        fv.flash_range = null;
        return;
    }
    const fade = 1.0 - @as(f64, @floatFromInt(step)) / @as(f64, @floatFromInt(flash_steps));
    lm.msgSend(void, "addTemporaryAttribute:value:forCharacterRange:", .{ attrKey("NSBackgroundColor"), draw.col(pal().group[2], 0.14 * fade).value, range });
}

fn flashStep(ctx: ?*anyopaque) callconv(.c) void {
    const f: *Flash = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(f);
    const w = window.byUid(f.uid) orelse return;
    const fv = w.files.get(f.pane) orelse return;
    if (fv.flash_gen != f.gen) return;
    paintFlash(fv, f.step);
    if (f.step + 1 > flash_steps) return;
    const next = gpa.create(Flash) catch return;
    next.* = .{ .uid = f.uid, .pane = f.pane, .gen = f.gen, .step = f.step + 1 };
    u.onMainAfter(flash_ms / flash_steps, next, flashStep);
}

/// The window came to the front, or the folder changed: a file that changed under us reloads in place when it
/// has no edits, else the notice bar asks. A deleted one says so.
pub fn checkDisk(fv: *FileView) void {
    const fsutil = @import("../agent/fsutil.zig");
    if (fv.viewer != .editor or fv.state != .text or fv.read_only) {
        if (fv.state == .missing and fsutil.exists(fv.path)) reloadFull(fv);
        return;
    }
    if (fsutil.stat(fv.path) == null) {
        if (!fsutil.exists(fv.path) and fv.notice != .deleted) {
            fv.save_gen += 1;
            setNotice(fv, .deleted, "");
        }
        return;
    }
    if (fv.notice == .deleted) clearNotice(fv);
    if (!fv.doc.changedOnDisk(fv.path)) return;
    if (!isDirty(fv)) return reloadInPlace(fv);
    if (fv.notice != .changed) {
        fv.save_gen += 1;
        setNotice(fv, .changed, "");
    }
}

// Layout

fn rowH() f64 {
    return z(E.path_row);
}

fn statusH() f64 {
    return z(E.status_row);
}

/// `Size.Editor.notice`.
fn noticeH(fv: *const FileView) f64 {
    return if (fv.notice != .none) z(32) else 0;
}

fn topH(fv: *const FileView) f64 {
    return rowH() + noticeH(fv);
}

pub fn relayout(fv: *FileView) void {
    const b = fv.view.getProperty(u.Rect, "bounds");
    const top = topH(fv);
    const frame = u.Rect{ .x = 0, .y = top, .w = b.w, .h = @max(b.h - top - statusH(), 1) };
    if (fv.content) |c| {
        const have = c.getProperty(u.Rect, "frame");
        if (have.x != frame.x or have.y != frame.y or have.w != frame.w or have.h != frame.h) c.msgSend(void, "setFrame:", .{frame});
        if (fv.img_fit and fv.img_scroll != null) image.fit(fv);
    }
    if (fv.ticks) |t| t.msgSend(void, "setFrame:", .{frame});
    placeBar(fv, frame);
    if (fv.compare) |c| c.msgSend(void, "setFrame:", .{b});
}

fn resizeSubviews(self: u.Id, _: u.Sel, _: u.Size) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    relayout(fv);
}

pub fn setFrame(fv: *FileView, r: u.Rect) void {
    const have = fv.view.getProperty(u.Rect, "frame");
    if (have.x == r.x and have.y == r.y and have.w == r.w and have.h == r.h) return;
    fv.view.msgSend(void, "setFrame:", .{r});
    relayout(fv);
}

pub fn setVisible(fv: *FileView, visible: bool) void {
    if (fv.shown == visible) return;
    fv.shown = visible;
    fv.view.msgSend(void, "setHidden:", .{!visible});
}

/// An agent's turn changed: the path row and the notice bar follow.
pub fn agentChanged(fv: *FileView) void {
    redraw(fv);
}

pub fn redraw(fv: *FileView) void {
    fv.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// After a theme change or a zoom: colours, fonts and rows are made again.
pub fn restyle(fv: *FileView) void {
    if (fv.bar != null) {
        fv.bar.?.msgSend(void, "setNeedsDisplay:", .{true});
        styleBarFields(fv);
    }
    const tv = fv.text orelse return redraw(fv);
    const scroll = fv.content.?;
    styleText(fv, tv, scroll);
    applyStorageLineHeight(tv);
    sizeGutter(fv);
    highlight(fv);
    updateCaret(fv);
    relayout(fv);
    redraw(fv);
}

// Drawing: the path row, the notice, a state, the status row

/// the reference design `SubtleButtonStyle`: 13 medium, padding 6 and 12, the surface fill, a hairline, radius 8; the
/// prominent one is the text colour with the background colour on it.
fn buttonW(label: []const u8) f64 {
    return draw.textWidth(label, z(look.font.body), .medium) + z(24);
}

fn buttonH() f64 {
    return z(28);
}

fn drawSubtle(r: u.Rect, label: []const u8, hot: bool, prominent: bool) void {
    draw.button(r, label, z(look.font.body), z(look.radius.control), if (prominent) .primary else .normal, hot, pal());
}

fn noticeLabels(n: Notice) []const []const u8 {
    return switch (n) {
        .none => &.{},
        .deleted => &.{ "Save", "Close" },
        .save_failed => &.{"Retry"},
        .changed => &.{ "Compare", "Reload", "Keep Mine" },
        .render_failed => &.{"Show Preview"},
    };
}

/// The notice bar's buttons, right to left from the padding.
fn noticeButton(fv: *const FileView, b: u.Rect, i: usize) u.Rect {
    const labels = noticeLabels(fv.notice);
    var x = b.w - z(E.path_inset);
    var k = labels.len;
    var r = u.Rect{ .x = 0, .y = 0, .w = 0, .h = buttonH() };
    while (k > i) {
        k -= 1;
        const w = buttonW(labels[k]);
        x -= w;
        r = .{ .x = x, .y = rowH() + (z(32) - buttonH()) / 2, .w = w, .h = buttonH() };
        x -= z(look.space.md);
    }
    return r;
}

fn noticeMessage(fv: *const FileView, buf: []u8) []const u8 {
    return switch (fv.notice) {
        .none => "",
        .deleted => "This file was deleted on disk.",
        .changed => "This file changed on disk. Your edits aren't saved.",
        .save_failed => std.fmt.bufPrint(buf, "Auto Save couldn't save this file. {s}", .{fv.notice_reason[0..fv.notice_reason_len]}) catch "Auto Save couldn't save this file.",
        .render_failed => fv.notice_reason[0..fv.notice_reason_len],
    };
}

/// ByteCountFormatter's file style: decimal units, one decimal from megabytes up.
fn byteText(buf: []u8, bytes: u64) []const u8 {
    const f: f64 = @floatFromInt(bytes);
    if (bytes >= 1_000_000_000) return std.fmt.bufPrint(buf, "{d:.2} GB", .{f / 1.0e9}) catch "";
    if (bytes >= 1_000_000) return std.fmt.bufPrint(buf, "{d:.1} MB", .{f / 1.0e6}) catch "";
    if (bytes >= 1000) return std.fmt.bufPrint(buf, "{d:.0} KB", .{f / 1.0e3}) catch "";
    return std.fmt.bufPrint(buf, "{d} bytes", .{bytes}) catch "";
}

const StateInfo = struct { symbol: [:0]const u8, title: []const u8, line: []const u8, labels: []const []const u8 };

/// the reference design `FileEditorView.content`: what a file the editor does not show says, and its buttons.
fn stateInfo(fv: *const FileView, tb: []u8, lb: []u8) StateInfo {
    return switch (fv.state) {
        .binary => .{ .symbol = "doc", .title = "This file is binary.", .line = "MeowTerm shows text files and images.", .labels = &.{ "Open with Default App", "Reveal in Finder" } },
        .too_large => blk: {
            var sb: [32]u8 = undefined;
            break :blk .{
                .symbol = "doc",
                .title = std.fmt.bufPrint(tb, "{s} is {s}.", .{ baseName(fv), byteText(&sb, fv.size) }) catch "This file is large.",
                .line = if (fv.size > open_anyway_max) "Files over 2 MB do not open here." else "Large files open without highlighting and may be slow.",
                .labels = if (fv.size > open_anyway_max) &.{"Reveal in Finder"} else &.{ "Open Anyway", "Reveal in Finder" },
            };
        },
        .unreadable => .{
            .symbol = "lock",
            .title = "MeowTerm can't read this file.",
            .line = std.fmt.bufPrint(lb, "The file \u{201C}{s}\u{201D} couldn\u{2019}t be opened because you don\u{2019}t have permission to view it.", .{baseName(fv)}) catch "",
            .labels = &.{"Try Again"},
        },
        .missing => .{ .symbol = "doc", .title = "This file is missing.", .line = fv.path, .labels = &.{"Close"} },
        .text => .{ .symbol = "doc", .title = "", .line = "", .labels = &.{} },
    };
}

const StateLayout = struct { sym_y: f64, title: u.Rect, line: u.Rect, buttons: [2]u.Rect };

/// A column centred in the content: glyph, title, line, buttons, 8 apart, 320 wide at most (`Size.Editor.stateWidth`).
fn stateLayout(b: u.Rect, top: f64, info: StateInfo) StateLayout {
    const w = @min(z(320), b.w - 2 * z(look.space.xl));
    const gap = z(look.space.md);
    const sym_h = z(34);
    const title_h = draw.textHeight(info.title, w, z(look.font.body), .medium);
    const line_h = draw.textHeight(info.line, w, z(look.font.label), .regular);
    const total = sym_h + gap + title_h + gap + line_h + gap + buttonH();
    const area_h = b.h - top - statusH();
    const y0 = top + @max(0, (area_h - total) / 2);
    var l = StateLayout{ .sym_y = y0, .title = .{ .x = (b.w - w) / 2, .y = y0 + sym_h + gap, .w = w, .h = title_h }, .line = undefined, .buttons = undefined };
    l.line = .{ .x = l.title.x, .y = l.title.y + title_h + gap, .w = w, .h = line_h };
    var sum: f64 = 0;
    for (info.labels) |lab| sum += buttonW(lab);
    sum += gap * @as(f64, @floatFromInt(@max(info.labels.len, 1) - 1));
    var x = (b.w - sum) / 2;
    const by = l.line.y + line_h + gap;
    for (info.labels, 0..) |lab, i| {
        l.buttons[i] = .{ .x = x, .y = by, .w = buttonW(lab), .h = buttonH() };
        x += buttonW(lab) + gap;
    }
    return l;
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    @import("filemarks.zig").pulse_wanted = false;
    defer if (@import("filemarks.zig").pulse_wanted) {
        @import("filemarks.zig").pulse_wanted = false;
        if (fvOf(self)) |f| if (winOf(f)) |pw| @import("files.zig").pulseLater(pw);
    };
    const fv = fvOf(self) orelse return;
    const p = pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, p.background, 1);
    const fs = z(look.font.label);
    // Path row: the path under the folder, last part strong.
    const rh = rowH();
    const pad = z(E.path_inset);
    // An agent's turn changed this file: "+n −m this turn" at the right, before the source toggle.
    const touch: ?agents.TurnTouch = if (winOf(fv)) |tw| agents.fileTouch(tw, fv.path) else null;
    var limit = b.w - pad;
    if (hasToggle(fv)) limit = toggleRect(b).x - z(look.space.md);
    if (touch) |t| {
        const tt = "this turn";
        const tw_ = draw.textWidth(tt, fs, .regular) + 2;
        const right = limit - z(look.space.xs);
        draw.textMid(tt, right - tw_, rh / 2, tw_, fs, p.tertiary, .regular);
        const left = @import("filemarks.zig").drawTouch(t, right - tw_ - z(look.space.sm), rh / 2, p);
        limit = left - z(look.space.md);
    }
    fv.crumb_limit = limit;
    const row = crumbRow(fv);
    const open_end: ?usize = if (crumb) |c| (if (c.pane == fv.pane) c.current.len else null) else null;
    for (0..row.n) |i| {
        const sl = row.slot[i];
        if (!sl.shown) continue;
        const last = i + 1 == row.n;
        const lit = fv.crumb_hot == i or (open_end != null and open_end.? == row.seg_end[i]);
        const ch = crumbH();
        if (lit) draw.fillRound(.{ .x = sl.x, .y = rh / 2 - ch / 2, .w = sl.w, .h = ch }, z(look.radius.chip), p.accent, look.alpha.row_hover_window);
        var tx = sl.x + z(E.crumb_pad_x);
        var room = sl.w - 2 * z(E.crumb_pad_x);
        const tint: ?theme.Color = if (last and fv.notice == .deleted) p.danger else null;
        const ink = tint orelse if (last or lit) p.text else p.secondary;
        if (last) {
            const iw = z(E.crumb_icon);
            if (room > iw) draw.symbolAt(textfile.symbolFor(row.name[i], false), tx + iw / 2, rh / 2, z(look.font.body), look.weight.regular, ink, 1);
            tx += iw + z(look.space.xs);
            room -= iw + z(look.space.xs);
        }
        // A folder squeezed by a long path is cut at its head, so the part next to the file stays readable.
        if (room > 0) draw.textCut(row.name[i], .head, tx, rh / 2, room, fs, ink);
        if (!last and row.slot[i + 1].shown) {
            draw.symbolAt("chevron.right", sl.x + sl.w + z(E.crumb_sep) / 2, rh / 2, z(E.crumb_chevron), look.weight.semibold, p.tertiary, 1);
        }
    }
    if (hasToggle(fv)) {
        const box = toggleRect(b);
        const words = switchWords(&.{});
        const pw = words.preview_w;
        // Selected word on the hover fill, the other lit by the pointer; a hairline between, a border round.
        const cap = z(look.font.caption);
        const on = [2]bool{ !fv.show_raw, fv.show_raw };
        const segs = [2]u.Rect{
            .{ .x = box.x, .y = box.y, .w = pw, .h = box.h },
            .{ .x = box.x + pw + 1, .y = box.y, .w = box.w - pw - 1, .h = box.h },
        };
        const names = [2][]const u8{ "Preview", "Source" };
        for (segs, 0..) |sr, i| {
            if (on[i]) {
                // The box clips its fill: only the outer corners are round.
                draw.fillRound(sr, z(look.radius.chip), p.surface_hover, 1);
                const half = sr.w / 2;
                draw.fillRect(.{ .x = if (i == 0) sr.x + half else sr.x, .y = sr.y, .w = half, .h = sr.h }, p.surface_hover, 1);
            }
            const lit = on[i] or fv.switch_hot == i + 1;
            draw.textMid(names[i], sr.x + z(look.segment.padding), box.y + box.h / 2, sr.w - 2 * z(look.segment.padding) + 2, cap, if (lit) p.text else p.secondary, .regular);
        }
        draw.fillRect(.{ .x = box.x + pw, .y = box.y, .w = 1, .h = box.h }, p.text, look.alpha.border);
        draw.strokeRound(box, z(look.radius.chip), p.text, look.alpha.border, 1);
    }
    draw.fillRect(.{ .x = 0, .y = rh - 1, .w = b.w, .h = 1 }, p.text, look.alpha.border);
    // Notice: the disk disagrees.
    if (fv.notice != .none) {
        const nh = z(32);
        draw.fillRect(.{ .x = 0, .y = rh, .w = b.w, .h = nh }, p.surface, 1);
        draw.fillRect(.{ .x = 0, .y = rh + nh - 1, .w = b.w, .h = 1 }, p.text, look.alpha.border);
        draw.fillDot(pad + z(3), rh + nh / 2, z(6), if (fv.notice == .deleted) p.danger else p.warning);
        const labels = noticeLabels(fv.notice);
        var mb: [200]u8 = undefined;
        const msg = noticeMessage(fv, &mb);
        const room = noticeButton(fv, b, 0).x - z(look.space.md) - (pad + z(6) + z(look.space.md));
        var mx = pad + z(6) + z(look.space.md);
        if (fv.notice == .changed and touch != null) {
            // "Claude changed this file in the running turn." (the agent's name in the accent).
            const name: []const u8 = switch (touch.?.provider) {
                .claude => "Claude",
                .kiro => "Kiro",
                .codex => "Codex",
            };
            const nw = draw.textWidth(name, fs, .regular);
            draw.textMid(name, mx, rh + nh / 2, @min(nw + 2, @max(0, room)), fs, p.accent, .regular);
            mx += nw;
            const rest = std.fmt.bufPrint(&mb, " changed this file in {s}. Your edits aren't saved.", .{if (touch.?.running) "the running turn" else "its last turn"}) catch "";
            draw.textMid(rest, mx, rh + nh / 2, @max(0, room - nw), fs, p.text, .regular);
        } else draw.textMid(msg, mx, rh + nh / 2, @max(0, room), fs, p.text, .regular);
        for (labels, 0..) |lab, i| drawSubtle(noticeButton(fv, b, i), lab, fv.state_hot != null and fv.state_hot.? == i, false);
    }
    // Status row.
    const sh = statusH();
    const sy = b.h - sh;
    draw.fillRect(.{ .x = 0, .y = sy, .w = b.w, .h = 1 }, p.text, look.alpha.border);
    const fs2 = z(look.font.caption);
    if (fv.text != null and fv.state == .text) {
        var placed: [6]statusrow.Placed = undefined;
        const n = statusPlace(fv, b.w, &placed);
        for (placed[0..n]) |si| {
            const hot = fv.status_hot != null and fv.status_hot.? == si.kind;
            // the reference design StatusItem: `Row.hover(.window)` (surface at 60 percent) on the chip, the text steps to `text`.
            if (hot and statusrow.clickable(si.kind)) draw.fillRound(.{ .x = si.x, .y = sy + sh / 2 - z(status_chip_h) / 2, .w = si.w, .h = z(status_chip_h) }, z(look.radius.chip), p.accent, look.alpha.row_hover_window);
            var tb: [96]u8 = undefined;
            const txt = statusText(fv, si.kind, &tb);
            draw.textMid(txt, si.text_x, sy + sh / 2, si.w + 2, fs2, if (hot and statusrow.clickable(si.kind)) p.text else p.secondary, .digits);
        }
    } else if (fv.facts_len > 0) {
        // A rendered file: the renderer's facts and the size, right aligned, secondary, `xl` apart.
        // Only a file in a renderer has this row; a binary or missing file has none.
        var kb: [32]u8 = undefined;
        const size = std.fmt.bufPrint(&kb, "{d} KB", .{(fv.size + 1023) / 1024}) catch "";
        var items: [9][]const u8 = undefined;
        var n: usize = 0;
        var fit = std.mem.splitSequence(u8, fv.facts[0..fv.facts_len], " \u{00B7} ");
        while (fit.next()) |f| if (n < items.len - 1 and f.len > 0) {
            items[n] = f;
            n += 1;
        };
        items[n] = size;
        n += 1;
        var fx = b.w - z(E.status_inset);
        var ri = n;
        while (ri > 0) {
            ri -= 1;
            const tw = draw.textWidth(items[ri], fs2, .digits);
            fx -= tw;
            draw.textMid(items[ri], fx, sy + sh / 2, tw + 2, fs2, p.secondary, .digits);
            fx -= z(look.space.xl);
        }
    }
    // A state with no content: a glyph, a title, a line, buttons.
    if (fv.content == null) {
        var tb: [160]u8 = undefined;
        var lb: [200]u8 = undefined;
        const info = stateInfo(fv, &tb, &lb);
        if (info.title.len == 0) return;
        const l = stateLayout(b, topH(fv), info);
        draw.symbolAt(info.symbol, b.w / 2, l.sym_y + z(17), z(28), look.weight.regular, p.tertiary, 1);
        draw.textWrappedCentered(info.title, l.title, z(look.font.body), p.text, .medium);
        draw.textWrappedCentered(info.line, l.line, z(look.font.label), p.secondary, .regular);
        for (info.labels, 0..) |lab, i| drawSubtle(l.buttons[i], lab, fv.state_hot != null and fv.state_hot.? == i, false);
    }
}

fn isDirtyCached(fv: *const FileView) bool {
    const w = winOf(@constCast(fv)) orelse return false;
    const pane = w.model.paneRef(fv.pane) orelse return false;
    return pane.dirty;
}

fn relativePath(fv: *const FileView) []const u8 {
    const w = winOf(@constCast(fv)) orelse return fv.path;
    if (w.model.folder) |f| {
        if (std.mem.startsWith(u8, fv.path, f) and fv.path.len > f.len and fv.path[f.len] == '/') return fv.path[f.len + 1 ..];
    }
    const home = std.mem.span(std.c.getenv("HOME") orelse "");
    if (home.len > 0 and std.mem.startsWith(u8, fv.path, home) and fv.path.len > home.len and fv.path[home.len] == '/') return fv.path[home.len + 1 ..];
    return if (fv.path.len > 0 and fv.path[0] == '/') fv.path[1..] else fv.path;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

/// The button of the notice or of a state under `p`.
fn buttonAtPoint(fv: *FileView, b: u.Rect, p: u.Point) ?u8 {
    if (fv.notice != .none) {
        for (noticeLabels(fv.notice), 0..) |_, i| if (inRect(noticeButton(fv, b, i), p)) return @intCast(i);
    }
    if (fv.content == null) {
        var tb: [160]u8 = undefined;
        var lb: [200]u8 = undefined;
        const info = stateInfo(fv, &tb, &lb);
        if (info.labels.len == 0) return null;
        const l = stateLayout(b, topH(fv), info);
        for (info.labels, 0..) |_, i| if (inRect(l.buttons[i], p)) return @intCast(i);
    }
    return null;
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    const w = winOf(fv) orelse return;
    window.fileFocused(w, fv.pane);
    const p = pointOf(self, ev);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (hasToggle(fv)) {
        const sw = switchAt(b, p);
        if (sw != 0) return setRaw(fv, sw == 2);
    }
    if (crumbClick(fv, w, u.obj(self), p)) return;
    if (statusAt(fv, b, p)) |it| return statusMenu(fv, it.kind, .{ .x = it.x, .y = b.h - statusH() });
    const hit = buttonAtPoint(fv, b, p) orelse return;
    if (fv.content == null and !(fv.notice != .none and p.y < topH(fv))) return stateButton(fv, w, hit);
    switch (fv.notice) {
        .none => {},
        .deleted => if (hit == 0) {
            _ = save(fv);
        } else @import("commands.zig").closePaneUser(w, fv.pane),
        .save_failed => _ = save(fv),
        // Show Preview: the renderer tries again.
        .render_failed => {
            fv.show_raw = false;
            reloadFull(fv);
        },
        .changed => switch (hit) {
            0 => openCompare(fv),
            1 => reloadInPlace(fv),
            else => keepMine(fv),
        },
    }
}

/// Keep Mine: the file on disk as it is now is the one the next save replaces.
fn keepMine(fv: *FileView) void {
    if (@import("../agent/fsutil.zig").stat(fv.path)) |st| {
        fv.doc.mtime = st.mtime;
        fv.doc.size = st.size;
    }
    clearNotice(fv);
    dirtyCheck(fv);
}

fn stateButton(fv: *FileView, w: *Win, i: u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(fv.path).value});
    const ws_ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{});
    switch (fv.state) {
        .binary, .too_large => {
            if (i == 0 and fv.state == .binary) {
                _ = ws_.msgSend(bool, "openURL:", .{url.value});
            } else if (i == 0 and fv.size <= open_anyway_max) {
                openAnyway(fv);
            } else {
                ws_.msgSend(void, "activateFileViewerSelectingURLs:", .{u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{url.value}).value});
            }
        },
        .unreadable => reloadFull(fv),
        .missing => @import("commands.zig").closePaneUser(w, fv.pane),
        .text => {},
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    if (fv.status_hot != null or fv.switch_hot != 0 or fv.crumb_hot != no_crumb) {
        fv.status_hot = null;
        fv.switch_hot = 0;
        fv.crumb_hot = no_crumb;
        redraw(fv);
    }
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const sh: ?statusrow.Kind = if (statusAt(fv, b, pointOf(self, ev))) |it| it.kind else null;
    const sw: u8 = if (hasToggle(fv)) switchAt(b, pointOf(self, ev)) else 0;
    const ch: u8 = if (crumbAt(fv, pointOf(self, ev))) |c| c.index else no_crumb;
    if (sh != fv.status_hot or sw != fv.switch_hot or ch != fv.crumb_hot) {
        fv.status_hot = sh;
        fv.switch_hot = sw;
        fv.crumb_hot = ch;
        redraw(fv);
    }
    if (fv.notice == .none and fv.content != null) return;
    const hot = buttonAtPoint(fv, b, pointOf(self, ev));
    if (hot != fv.state_hot) {
        fv.state_hot = hot;
        redraw(fv);
    }
}

// The editor's find bar

const bar_w = E.find_w;
const bar_margin = E.find_margin;
const btn = E.find_btn;
const toggle = E.find_toggle;

const BarHit = enum(u8) { chevron, case, word, regex, prev, next, close, replace, replace_all };

const BarLayout = struct {
    w: f64,
    h: f64,
    chevron: u.Rect,
    field: u.Rect,
    toggles: [3]u.Rect,
    count: u.Rect,
    prev: u.Rect,
    next: u.Rect,
    close: u.Rect,
    rfield: u.Rect,
    replace: u.Rect,
    replace_all: u.Rect,
};

fn countText(fv: *const FileView, buf: []u8) []const u8 {
    return fv.find.countLabel(buf);
}

/// The bar's rows: a chevron, then (field, count, previous, next, close), under it (replace field, replace,
/// replace all). 6 above and below, 8 at the sides, 4 between (`Inset.floatingBar`, `Space.xs`).
fn barLayout(fv: *const FileView, avail_w: f64) BarLayout {
    const w = @min(z(bar_w), @max(avail_w - 2 * z(bar_margin), z(240)));
    const padx = z(E.find_pad_x);
    const pady = z(E.find_pad_y);
    const gap = z(look.space.xs);
    const bt = z(btn);
    var cb: [32]u8 = undefined;
    const cw = draw.textWidth(countText(fv, &cb), z(look.font.label), .regular);
    var l: BarLayout = undefined;
    l.w = w;
    l.chevron = .{ .x = padx, .y = pady, .w = bt, .h = bt };
    const x0 = padx + bt + gap;
    const right = w - padx;
    const fixed = gap + cw + gap + bt + gap + bt + gap + bt;
    const fw = @max(right - x0 - fixed, z(60));
    l.field = .{ .x = x0, .y = pady, .w = fw, .h = bt };
    const tg = z(toggle);
    const t_gap = z(look.space.xxs);
    var tx = x0 + fw - z(look.space.sm) - 3 * tg - 2 * t_gap;
    for (&l.toggles) |*t| {
        t.* = .{ .x = tx, .y = pady + (bt - tg) / 2, .w = tg, .h = tg };
        tx += tg + t_gap;
    }
    l.count = .{ .x = x0 + fw + gap, .y = pady, .w = cw, .h = bt };
    l.prev = .{ .x = l.count.x + cw + gap, .y = pady, .w = bt, .h = bt };
    l.next = .{ .x = l.prev.x + bt + gap, .y = pady, .w = bt, .h = bt };
    l.close = .{ .x = l.next.x + bt + gap, .y = pady, .w = bt, .h = bt };
    const y2 = pady + bt + gap;
    l.rfield = .{ .x = x0, .y = y2, .w = fw, .h = bt };
    l.replace = .{ .x = x0 + fw + gap, .y = y2, .w = bt, .h = bt };
    l.replace_all = .{ .x = l.replace.x + bt + gap, .y = y2, .w = bt, .h = bt };
    l.h = if (fv.find.show_replace) pady + bt + gap + bt + pady else pady + bt + pady;
    return l;
}

fn barOf(self: u.Id) ?*FileView {
    return fvOf(self);
}

fn fieldFont() objc.Object {
    return u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.body)});
}

fn makeField(fv: *FileView, tag: i64, placeholder: []const u8) objc.Object {
    const f = field_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 18 }});
    f.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    f.msgSend(void, "setBezeled:", .{false});
    f.msgSend(void, "setDrawsBackground:", .{false});
    f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    f.msgSend(void, "setTag:", .{tag});
    f.msgSend(void, "setUsesSingleLineMode:", .{true});
    f.msgSend(void, "setDelegate:", .{bar_delegate.?.value});
    f.msgSend(void, "setFont:", .{fieldFont().value});
    draw.placeholder(f, placeholder, window.palette);
    return f;
}

fn styleBarFields(fv: *FileView) void {
    for ([_]?objc.Object{ fv.q_field, fv.r_field }) |maybe| if (maybe) |f| {
        f.msgSend(void, "setFont:", .{fieldFont().value});
        f.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
    };
}

fn ensureBar(fv: *FileView) void {
    if (fv.bar != null) return;
    ensureClasses();
    const bar = bar_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = z(bar_w), .h = z(E.find_frame_h) }});
    bar.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), bar.value, @as(?*anyopaque, null) });
    bar.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    overlay.registerUndoableTooltip(bar, barTip);
    fv.q_field = makeField(fv, 1, "Find");
    fv.r_field = makeField(fv, 2, "Replace");
    bar.msgSend(void, "addSubview:", .{fv.q_field.?.value});
    bar.msgSend(void, "addSubview:", .{fv.r_field.?.value});
    // The bar owns the fields now; `q_field` and `r_field` are borrowed and cleared in removeBar.
    fv.q_field.?.msgSend(void, "release", .{});
    fv.r_field.?.msgSend(void, "release", .{});
    fv.bar = bar;
    styleBarFields(fv);
    // The scroller's ticks, under the bar.
    const ticks = ticks_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 10, .h = 10 }});
    ticks.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(fv))));
    fv.ticks = ticks;
    fv.view.msgSend(void, "addSubview:", .{ticks.value});
    fv.view.msgSend(void, "addSubview:", .{bar.value});
}

fn removeBar(fv: *FileView) void {
    clearFindMarks(fv);
    fv.find.is_open = false;
    fv.find.matches.clearRetainingCapacity();
    fv.find.current = null;
    fv.find_ranges.clearRetainingCapacity();
    fv.tick_lines.clearRetainingCapacity();
    for ([_]?objc.Object{ fv.q_field, fv.r_field }) |maybe| if (maybe) |f| f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    if (fv.bar) |bar| {
        overlay.unregisterTooltip(bar);
        bar.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        bar.msgSend(void, "removeFromSuperview", .{});
        // Autorelease: the caller can be the bar's own mouseDown: or a field's doCommandBySelector:.
        bar.msgSend(void, "autorelease", .{});
    }
    if (fv.ticks) |t| {
        t.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        t.msgSend(void, "removeFromSuperview", .{});
        t.msgSend(void, "autorelease", .{});
    }
    fv.bar = null;
    fv.ticks = null;
    fv.q_field = null;
    fv.r_field = null;
}

/// Puts the bar at the editor's top right, 12 from the sides and 8 down (`Size.Editor.findMargin`, `Space.md`).
fn placeBar(fv: *FileView, content: u.Rect) void {
    const bar = fv.bar orelse return;
    const l = barLayout(fv, content.w);
    bar.msgSend(void, "setFrame:", .{u.Rect{ .x = content.x + content.w - z(bar_margin) - l.w, .y = content.y + z(look.space.md), .w = l.w, .h = l.h }});
    // The fields sit in their rounded boxes: 6 in, as tall as the 13 point text.
    const fh: f64 = 18;
    const tg = z(toggle);
    const q_w = l.toggles[0].x - z(look.space.xxs) - (l.field.x + z(look.space.sm));
    fv.q_field.?.msgSend(void, "setFrame:", .{u.Rect{ .x = l.field.x + z(look.space.sm), .y = l.field.y + (l.field.h - fh) / 2, .w = @max(q_w, 20), .h = fh }});
    _ = tg;
    fv.r_field.?.msgSend(void, "setFrame:", .{u.Rect{ .x = l.rfield.x + z(look.space.sm), .y = l.rfield.y + (l.rfield.h - fh) / 2, .w = @max(l.rfield.w - 2 * z(look.space.sm), 20), .h = fh }});
    fv.r_field.?.msgSend(void, "setHidden:", .{!fv.find.show_replace});
    bar.msgSend(void, "setNeedsDisplay:", .{true});
}

fn barTip(view: u.Id, p: u.Point) ?[]const u8 {
    const fv = fvOf(view) orelse return null;
    const h = barHitAt(fv, p) orelse return null;
    return switch (h) {
        .chevron => "Replace",
        .case => "Match Case",
        .word => "Match Whole Word",
        .regex => "Use Regular Expression",
        .prev => "Previous Match (\u{21E7}\u{2318}G)",
        .next => "Next Match (\u{2318}G)",
        .close => "Close (Esc)",
        .replace => "Replace (\u{21E7}\u{2318}1)",
        .replace_all => "Replace All (\u{2325}\u{2318}\u{21A9})",
    };
}

fn barLayoutNow(fv: *const FileView) BarLayout {
    const b = fv.bar.?.getProperty(u.Rect, "bounds");
    return barLayout(fv, b.w + 2 * z(bar_margin));
}

fn barEnabled(fv: *const FileView, h: BarHit) bool {
    return switch (h) {
        .prev, .next, .replace_all => fv.find.matches.items.len > 0,
        .replace => fv.find.current != null,
        else => true,
    };
}

fn barRect(l: BarLayout, h: BarHit) u.Rect {
    return switch (h) {
        .chevron => l.chevron,
        .case => l.toggles[0],
        .word => l.toggles[1],
        .regex => l.toggles[2],
        .prev => l.prev,
        .next => l.next,
        .close => l.close,
        .replace => l.replace,
        .replace_all => l.replace_all,
    };
}

fn barHitAt(fv: *FileView, p: u.Point) ?BarHit {
    if (fv.bar == null) return null;
    const l = barLayoutNow(fv);
    inline for (std.enums.values(BarHit)) |h| {
        const shown = fv.find.show_replace or (h != .replace and h != .replace_all);
        if (shown and inRect(barRect(l, h), p)) return h;
    }
    return null;
}

fn drawFieldBox(r: u.Rect, failed: bool, focused: bool) void {
    const p = pal();
    const rad = z(look.radius.chip);
    draw.fillRound(r, rad, p.background, 1);
    if (failed) draw.strokeRound(r, rad, p.danger, 1, look.stroke.hairline) else draw.strokeRound(r, rad, p.text, if (focused) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
}

fn drawBarIcon(r: u.Rect, name: [:0]const u8, size: f64, weight: f64, hot: bool, enabled: bool) void {
    const p = pal();
    if (hot and enabled) draw.fillRound(r, z(look.radius.chip), p.surface_hover, look.alpha.tool_hover);
    draw.symbolAt(name, r.x + r.w / 2, r.y + r.h / 2, z(size), weight, if (enabled) p.secondary else p.tertiary, 1);
}

fn drawBar(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const fv = barOf(self) orelse return;
    const p = pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const l = barLayoutNow(fv);
    draw.fillRound(b, z(look.radius.panel), p.surface, 1);
    draw.strokeRound(b, z(look.radius.panel), p.text, look.alpha.border, look.stroke.hairline);
    const hot: ?BarHit = if (fv.bar_hot) |h| @enumFromInt(h) else null;
    const is_hot = struct {
        fn f(hh: ?BarHit, k: BarHit) bool {
            return hh != null and hh.? == k;
        }
    }.f;
    drawBarIcon(l.chevron, if (fv.find.show_replace) "chevron.down" else "chevron.right", 9, look.weight.semibold, is_hot(hot, .chevron), true);
    const failed = fv.find.invalid or (fv.find.query.items.len > 0 and fv.find.matches.items.len == 0);
    drawFieldBox(l.field, failed, fv.bar_focus == 1);
    const labels = [3][]const u8{ "Aa", "ab", ".*" };
    const on = [3]bool{ fv.find.case_sensitive, fv.find.whole_word, fv.find.regex };
    const kinds = [3]BarHit{ .case, .word, .regex };
    for (labels, 0..) |lab, i| {
        const r = l.toggles[i];
        const lit = on[i] or is_hot(hot, kinds[i]);
        if (on[i]) draw.fillRound(r, z(3), p.surface_hover, 1);
        const size = z(look.font.caption);
        const tw = draw.textWidth(lab, size, .bold);
        const col = if (lit) p.text else p.secondary;
        draw.textMid(lab, r.x + (r.w - tw) / 2, r.y + r.h / 2, tw + 2, size, col, .bold);
        if (i == 1) draw.fillRect(.{ .x = r.x + (r.w - tw) / 2, .y = r.y + r.h / 2 + size * 0.5, .w = tw, .h = 1 }, col, 1);
    }
    var cb: [32]u8 = undefined;
    draw.textMid(countText(fv, &cb), l.count.x, l.count.y + l.count.h / 2, l.count.w + 2, z(look.font.label), p.secondary, .regular);
    drawBarIcon(l.prev, "arrow.up", look.font.label, look.weight.regular, is_hot(hot, .prev), barEnabled(fv, .prev));
    drawBarIcon(l.next, "arrow.down", look.font.label, look.weight.regular, is_hot(hot, .next), barEnabled(fv, .next));
    drawBarIcon(l.close, "xmark", look.font.label, look.weight.regular, is_hot(hot, .close), true);
    if (fv.find.show_replace) {
        drawFieldBox(l.rfield, false, fv.bar_focus == 2);
        drawBarIcon(l.replace, "arrow.turn.down.right", look.font.label, look.weight.regular, is_hot(hot, .replace), barEnabled(fv, .replace));
        drawBarIcon(l.replace_all, "text.badge.checkmark", look.font.label, look.weight.regular, is_hot(hot, .replace_all), barEnabled(fv, .replace_all));
    }
}

fn barDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = barOf(self) orelse return;
    const h = barHitAt(fv, pointOf(self, ev)) orelse return;
    if (!barEnabled(fv, h)) return;
    switch (h) {
        .chevron => {
            fv.find.show_replace = !fv.find.show_replace;
            relayout(fv);
        },
        .case => {
            fv.find.case_sensitive = !fv.find.case_sensitive;
            findSearch(fv);
        },
        .word => {
            fv.find.whole_word = !fv.find.whole_word;
            findSearch(fv);
        },
        .regex => {
            fv.find.regex = !fv.find.regex;
            findSearch(fv);
        },
        .prev => findStep(fv, -1),
        .next => findStep(fv, 1),
        .close => findClose(fv),
        .replace => replaceOne(fv),
        .replace_all => replaceAll(fv),
    }
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn barMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = barOf(self) orelse return;
    const h = barHitAt(fv, pointOf(self, ev));
    const code: ?u8 = if (h) |x| @intFromEnum(x) else null;
    if (code != fv.bar_hot) {
        fv.bar_hot = code;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn barExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const fv = barOf(self) orelse return;
    fv.bar_hot = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// ⇧⌘1 replaces and ⌥⌘↩ replaces all while the replace row shows.
fn barKeyEquivalent(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) bool {
    const fv = barOf(self) orelse return false;
    if (!fv.find.show_replace) return false;
    const e = u.obj(ev);
    const flags = e.getProperty(u64, "modifierFlags") & (keys.MOD_SHIFT | keys.MOD_CTRL | keys.MOD_ALT | keys.MOD_CMD);
    const code = e.getProperty(u16, "keyCode");
    if (flags == (keys.MOD_CMD | keys.MOD_SHIFT) and code == 18) {
        replaceOne(fv);
        return true;
    }
    if (flags == (keys.MOD_CMD | keys.MOD_ALT) and (code == 36 or code == 76)) {
        replaceAll(fv);
        return true;
    }
    return false;
}

// The fields

fn fieldBecome(self: u.Id, _: u.Sel) callconv(.c) bool {
    const ok = u.obj(self).msgSendSuper(u.cls("NSTextField"), bool, "becomeFirstResponder", .{});
    if (ok) if (fvOf(self)) |fv| {
        fv.bar_focus = @intCast(u.obj(self).getProperty(i64, "tag"));
        if (fv.bar) |b| b.msgSend(void, "setNeedsDisplay:", .{true});
    };
    return ok;
}

fn fieldOfNote(note: u.Id) ?struct { fv: *FileView, tag: i64 } {
    const f = u.obj(note).getProperty(u.Id, "object");
    if (f == null) return null;
    const fv = fvOf(f) orelse return null;
    return .{ .fv = fv, .tag = u.obj(f).getProperty(i64, "tag") };
}

fn barTextChanged(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const o = fieldOfNote(note) orelse return;
    const field = if (o.tag == 1) o.fv.q_field else o.fv.r_field;
    const text = u.utf8(field.?.msgSend(objc.Object, "stringValue", .{}));
    if (o.tag == 1) {
        o.fv.find.setQuery(text) catch return;
        findSearch(o.fv);
    } else o.fv.find.setReplacement(text) catch return;
}

fn barFieldBegan(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {}

fn barFieldEnded(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const o = fieldOfNote(note) orelse return;
    if (o.fv.bar_focus == @as(u8, @intCast(o.tag))) o.fv.bar_focus = 0;
    if (o.fv.bar) |b| b.msgSend(void, "setNeedsDisplay:", .{true});
}

fn barFieldCommand(_: u.Id, _: u.Sel, control: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const fv = fvOf(control) orelse return false;
    const tag = u.obj(control).getProperty(i64, "tag");
    const name = std.mem.span(objc.c.sel_getName(sel));
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        findClose(fv);
        return true;
    }
    if (std.mem.eql(u8, name, "insertNewline:")) {
        if (tag == 2) {
            replaceOne(fv);
            return true;
        }
        const ev = u.app().getProperty(u.Id, "currentEvent");
        const shift = ev != null and u.obj(ev).getProperty(u64, "modifierFlags") & keys.MOD_SHIFT != 0;
        findStep(fv, if (shift) -1 else 1);
        return true;
    }
    return false;
}

// Finding

fn redrawBar(fv: *FileView) void {
    if (fv.bar) |b| {
        relayoutBarOnly(fv);
        b.msgSend(void, "setNeedsDisplay:", .{true});
    }
    if (fv.ticks) |t| t.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The count's width changes the field's: the fields follow.
fn relayoutBarOnly(fv: *FileView) void {
    const c = fv.content orelse return;
    placeBar(fv, c.getProperty(u.Rect, "frame"));
}

/// ⌘F (`replace` false) and ⌥⌘F: the bar opens with the selection as the query when it is one line.
pub fn findOpen(fv: *FileView, replace: bool) void {
    // A JSON tree filters by key or value instead.
    if (fv.render_kind == .json and fv.render_ctx != null and !isEditor(fv)) return jsontree.openFilter(fv.render_ctx);
    if (pdf.ctxOf(fv)) |ctx| return pdf.openFind(ctx);
    if (!isEditor(fv)) return;
    const text = textOf(fv);
    const s = selectedBytes(fv, text);
    if (s.end > s.start and std.mem.indexOfScalar(u8, text[s.start..s.end], '\n') == null) fv.find.setQuery(text[s.start..s.end]) catch {};
    if (replace) fv.find.show_replace = true;
    fv.find.is_open = true;
    ensureBar(fv);
    fv.q_field.?.msgSend(void, "setStringValue:", .{u.strn(fv.find.query.items).value});
    fv.r_field.?.msgSend(void, "setStringValue:", .{u.strn(fv.find.replacement.items).value});
    relayout(fv);
    findSearch(fv);
    const win = fv.view.getProperty(u.Id, "window");
    if (win != null) {
        _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{fv.q_field.?.value});
        fv.q_field.?.msgSend(void, "selectText:", .{@as(?*anyopaque, null)});
    }
}

pub fn findClose(fv: *FileView) void {
    if (!fv.find.is_open) return;
    removeBar(fv);
    focus(fv);
}

/// ⌘G and ⇧⌘G open the bar when it is not there, then move.
pub fn findStep(fv: *FileView, delta: i64) void {
    if (pdf.ctxOf(fv)) |ctx| return pdf.findStep(ctx, delta > 0);
    if (!isEditor(fv)) return;
    if (!fv.find.is_open) findOpen(fv, false);
    fv.find.step(delta);
    markFind(fv);
    revealCurrent(fv);
    redrawBar(fv);
}

/// ⌘E: the selection becomes the query, without opening the bar.
pub fn findUseSelection(fv: *FileView) void {
    if (!isEditor(fv)) return;
    const text = textOf(fv);
    const s = selectedBytes(fv, text);
    if (s.end <= s.start) return;
    fv.find.setQuery(text[s.start..s.end]) catch return;
    if (fv.q_field) |f| f.msgSend(void, "setStringValue:", .{u.strn(fv.find.query.items).value});
    if (fv.find.is_open) findSearch(fv);
}

fn revealCurrent(fv: *FileView) void {
    const tv = fv.text orelse return;
    const cur = fv.find.current orelse return;
    if (cur >= fv.find_ranges.items.len) return;
    const r = fv.find_ranges.items[cur];
    tv.msgSend(void, "setSelectedRange:", .{r});
    tv.msgSend(void, "scrollRangeToVisible:", .{r});
}

/// The matches in UTF-16, from the byte spans: the text view's own units. Spans are in order, so one pass.
fn spansToUtf16(text: []const u8, spans: []const findmodel.Span, out: *std.ArrayList(u.Range)) void {
    out.clearRetainingCapacity();
    var b: usize = 0;
    var units: usize = 0;
    for (spans) |sp| {
        units += syntax.utf16Len(text[b..sp.start]);
        const len = syntax.utf16Len(text[sp.start..sp.end]);
        out.append(gpa, .{ .location = units, .length = len }) catch return;
        units += len;
        b = sp.end;
    }
}

/// Works the matches out again for the text as it is, the current one from the caret.
fn findSearch(fv: *FileView) void {
    const tv = fv.text orelse return;
    const text = textOf(fv);
    const sel = tv.getProperty(u.Range, "selectedRange");
    fv.find.search(text, editbuf.utf16ToByte(text, @intCast(sel.location))) catch {};
    afterSearch(fv, text);
}

/// After an edit: search again, the current match staying where it was in the count.
fn findResearch(fv: *FileView) void {
    if (!fv.find.is_open) return;
    const keep = fv.find.current;
    findSearch(fv);
    if (keep) |k| if (fv.find.matches.items.len > 0) {
        fv.find.current = @min(k, fv.find.matches.items.len - 1);
        markFind(fv);
        redrawBar(fv);
    };
}

fn afterSearch(fv: *FileView, text: []const u8) void {
    spansToUtf16(text, fv.find.matches.items, &fv.find_ranges);
    fv.tick_lines.clearRetainingCapacity();
    for (fv.find_ranges.items) |r| fv.tick_lines.append(gpa, @intCast(lineAt(fv, @intCast(r.location)))) catch break;
    markFind(fv);
    redrawBar(fv);
}

fn clearFindMarks(fv: *FileView) void {
    const tv = fv.text orelse {
        fv.find_marks.clearRetainingCapacity();
        return;
    };
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const n = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    for (fv.find_marks.items) |r| if (r.location + r.length <= n) lm.msgSend(void, "removeTemporaryAttribute:forCharacterRange:", .{ attrKey("NSBackgroundColor"), r });
    fv.find_marks.clearRetainingCapacity();
}

/// Every match on the find fill, the current one stronger; at most 2000 filled.
fn markFind(fv: *FileView) void {
    clearFindMarks(fv);
    const tv = fv.text orelse return;
    if (!fv.find.is_open) return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const n = tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
    const cur = fv.find.current;
    const shown = @min(fv.find_ranges.items.len, findmodel.highlight_cap);
    for (fv.find_ranges.items[0..shown], 0..) |r, i| {
        if (r.location + r.length > n) continue;
        lm.msgSend(void, "addTemporaryAttribute:value:forCharacterRange:", .{ attrKey("NSBackgroundColor"), draw.col(pal().accent, if (cur != null and cur.? == i) E.find_current else E.find_match).value, r });
        fv.find_marks.append(gpa, r) catch {};
    }
    if (cur) |c| if (c >= shown and c < fv.find_ranges.items.len) {
        const r = fv.find_ranges.items[c];
        if (r.location + r.length <= n) {
            lm.msgSend(void, "addTemporaryAttribute:value:forCharacterRange:", .{ attrKey("NSBackgroundColor"), draw.col(pal().accent, E.find_current).value, r });
            fv.find_marks.append(gpa, r) catch {};
        }
    };
}

/// Replaces one UTF-16 range through the text view, so undo records it.
fn replaceRange(fv: *FileView, r: u.Range, with: []const u8) bool {
    const tv = fv.text orelse return false;
    const ns = u.strn(with);
    if (!tv.msgSend(bool, "shouldChangeTextInRange:replacementString:", .{ r, ns.value })) return false;
    tv.getProperty(objc.Object, "textStorage").msgSend(void, "replaceCharactersInRange:withString:", .{ r, ns.value });
    tv.msgSend(void, "didChangeText", .{});
    return true;
}

/// Replace: the current match is replaced, the next one becomes current and shows.
fn replaceOne(fv: *FileView) void {
    const cur = fv.find.current orelse return;
    if (fv.read_only or cur >= fv.find_ranges.items.len) return;
    const text = gpa.dupe(u8, textOf(fv)) catch return;
    defer gpa.free(text);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const span = fv.find.matches.items[cur];
    fv.find.replacementFor(text, span, &out) catch return;
    const r = fv.find_ranges.items[cur];
    if (!replaceRange(fv, r, out.items)) return;
    // The edit ran the search again from the old place: take the first match at or after the new text.
    const tv = fv.text.?;
    const after = r.location + syntax.utf16Len(out.items);
    const t2 = textOf(fv);
    fv.find.search(t2, editbuf.utf16ToByte(t2, @intCast(after))) catch {};
    afterSearch(fv, t2);
    _ = tv;
    revealCurrent(fv);
}

/// Replace All: every match from the end, one undo step.
fn replaceAll(fv: *FileView) void {
    const tv = fv.text orelse return;
    if (fv.read_only or fv.find.matches.items.len == 0) return;
    const text = gpa.dupe(u8, textOf(fv)) catch return;
    defer gpa.free(text);
    const spans = gpa.dupe(findmodel.Span, fv.find.matches.items) catch return;
    defer gpa.free(spans);
    const ranges = gpa.dupe(u.Range, fv.find_ranges.items) catch return;
    defer gpa.free(ranges);
    const undo = tv.getProperty(objc.Object, "undoManager");
    undo.msgSend(void, "beginUndoGrouping", .{});
    fv.loading = true;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var i = spans.len;
    while (i > 0) {
        i -= 1;
        fv.find.replacementFor(text, spans[i], &out) catch continue;
        _ = replaceRange(fv, ranges[i], out.items);
    }
    fv.loading = false;
    undo.msgSend(void, "endUndoGrouping", .{});
    rebuildLines(fv);
    sizeGutter(fv);
    highlight(fv);
    updateCaret(fv);
    dirtyCheck(fv);
    findSearch(fv);
}

fn drawTicks(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    if (fv.find.matches.items.len == 0) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const count: f64 = @floatFromInt(@max(fv.line_starts.items.len, 1));
    const tw = z(6);
    const th = z(2);
    const track = b.h - th;
    var last: i64 = -1;
    for (fv.tick_lines.items) |line| {
        const y = @as(f64, @floatFromInt(line)) / count * track;
        const iy: i64 = @intFromFloat(y);
        if (iy == last) continue;
        last = iy;
        draw.fillRect(.{ .x = b.w - z(2) - tw, .y = y, .w = tw, .h = th }, pal().accent, 1);
    }
}

// Compare: the disk against the edits

const CompareState = struct {
    fv: *FileView,
    diff: diffmod.Diff,
    /// The two texts the rows point into.
    old: []u8,
    new: []u8,
    scroll: f64 = 0,
    /// Sideways scroll of the rows (long lines do not wrap).
    hscroll: f64 = 0,
    hot: CompareHot = .none,
};

const CompareHot = enum { none, close, open, done };

var compare_class: ?objc.Class = null;

fn openCompare(fv: *FileView) void {
    const w = winOf(fv) orelse return;
    if (fv.compare != null) return;
    var l = textfile.read(gpa, fv.path);
    defer l.deinit(gpa);
    if (l.content != .text) return;
    const old = gpa.dupe(u8, l.text) catch return;
    const new = gpa.dupe(u8, textOf(fv)) catch {
        gpa.free(old);
        return;
    };
    const st = gpa.create(CompareState) catch return;
    st.* = .{ .fv = fv, .diff = diffmod.compare(gpa, old, new) catch {
        gpa.free(old);
        gpa.free(new);
        gpa.destroy(st);
        return;
    }, .old = old, .new = new };
    if (compare_class == null) compare_class = u.defineClass("NSView", "MTCompare", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawCompare },
        .{ "mouseDown:", compareDown },
        .{ "mouseMoved:", compareMoved },
        .{ "scrollWheel:", compareScroll },
        .{ "keyDown:", compareKey },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    const b = fv.view.getProperty(u.Rect, "bounds");
    const v = compare_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{b});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(st))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    fv.view.msgSend(void, "addSubview:", .{v.value});
    fv.compare = v;
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{v.value});
}

fn closeCompare(fv: *FileView) void {
    const v = fv.compare orelse return;
    fv.compare = null;
    const p = v.getInstanceVariable("mt_ptr").value;
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    v.msgSend(void, "removeFromSuperview", .{});
    if (p) |ptr| {
        const st: *CompareState = @ptrCast(@alignCast(ptr));
        st.diff.deinit(gpa);
        gpa.free(st.old);
        gpa.free(st.new);
        gpa.destroy(st);
    }
    if (winOf(fv)) |w| window.focusActive(w);
}

fn compareOf(self: u.Id) ?*CompareState {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

const diff_row: f64 = 16;
const diff_hunk: f64 = 20;
const diff_pad: f64 = 6;
const diff_sign: f64 = 12;
/// the reference design `Size.changesList` and `changesListMinWindow`: under that width the file list becomes a name in the top row.
const cmp_list_w: f64 = 240;
const cmp_narrow_w: f64 = 560;
/// The sticky file header (a 11 point mono line, 4 above and below, a rule) and the diff panel's side space.
const cmp_header: f64 = 24;
const cmp_side: f64 = 24;
const cmp_bottom: f64 = 68;

fn diffRowH(k: diffmod.Kind) f64 {
    return z(if (k == .hunk) diff_hunk else diff_row);
}

fn compareContentH(st: *const CompareState) f64 {
    var h: f64 = 0;
    for (st.diff.rows.items) |r| h += diffRowH(r.kind);
    return h;
}

fn cmpNarrow(b: u.Rect) bool {
    return b.w < z(cmp_narrow_w);
}

/// Where the diff side starts: past the file list and its rule.
fn cmpX0(b: u.Rect) f64 {
    return if (cmpNarrow(b)) 0 else z(cmp_list_w) + 1;
}

/// The top row of the diff side: the close button inset 10 (and, narrow, the file's name).
fn cmpTop() f64 {
    return z(btn) + 2 * z(10);
}

fn compareCloseRect(b: u.Rect) u.Rect {
    return .{ .x = b.w - z(10) - z(btn), .y = z(10), .w = z(btn), .h = z(btn) };
}

/// The widest line in points, for the sideways scroll.
fn compareWidth(st: *const CompareState) f64 {
    var widest: usize = 0;
    for (st.diff.rows.items) |r| widest = @max(widest, r.text.len);
    return cmpNumW(st) * 2 + 1 + z(diff_sign) + @as(f64, @floatFromInt(widest)) * draw.textWidth("0", z(11), .mono) + z(diff_pad);
}

fn cmpNumW(st: *const CompareState) f64 {
    var largest: usize = 0;
    for (st.diff.rows.items) |r| largest = @max(largest, @max(r.old orelse 0, r.new orelse 0));
    var nb: [16]u8 = undefined;
    const dstr = std.fmt.bufPrint(&nb, "{d}", .{largest}) catch "";
    const digits: f64 = @floatFromInt(@max(3, dstr.len));
    return digits * draw.textWidth("0", z(11), .mono) + 2 * z(diff_pad);
}

/// The floating bar: "1 file · +n −m", a rule, the two chevrons, a rule, Done. Laid out left to
/// right from its inset; `parts` gives the places of the parts.
const CmpBar = struct { bar: u.Rect, up: u.Rect, down: u.Rect, done: u.Rect, summary_x: f64, counts_x: f64, dot_x: f64, rule1: f64, rule2: f64 };

fn cmpCounts(st: *const CompareState, buf: []u8) struct { add: []const u8, rem: []const u8 } {
    var n: usize = 0;
    var add: []const u8 = "";
    var rem: []const u8 = "";
    if (st.diff.added > 0) {
        add = std.fmt.bufPrint(buf[n..], "+{d}", .{st.diff.added}) catch "";
        n += add.len;
    }
    if (st.diff.removed > 0) rem = std.fmt.bufPrint(buf[n..], "\u{2212}{d}", .{st.diff.removed}) catch "";
    return .{ .add = add, .rem = rem };
}

fn cmpBar(b: u.Rect, st: *const CompareState) CmpBar {
    const fs = z(look.font.label);
    const mono = z(11);
    var cb: [48]u8 = undefined;
    const c = cmpCounts(st, &cb);
    const sum_w = draw.textWidth("1 file", fs, .regular);
    const dot_w = draw.textWidth("\u{00B7}", fs, .regular);
    var counts_w: f64 = 0;
    if (c.add.len > 0) counts_w += draw.textWidth(c.add, mono, .mono);
    if (c.rem.len > 0) counts_w += draw.textWidth(c.rem, mono, .mono) + (if (c.add.len > 0) z(look.space.xs) else 0);
    const sp = z(look.space.sm);
    const inset = z(8);
    const done_w = buttonW("Done");
    const bh = buttonH();
    const total = inset + sp + sum_w + sp + dot_w + sp + counts_w + sp + (sp + 1 + sp) + bh + z(look.space.xxs) + bh + (sp + 1 + sp) + done_w + inset;
    const x0 = cmpX0(b);
    const bar = u.Rect{ .x = x0 + (b.w - x0 - total) / 2, .y = b.h - z(16) - bh - z(12), .w = total, .h = bh + z(12) };
    var x = bar.x + inset + sp;
    const cy = bar.y + z(6);
    var out: CmpBar = undefined;
    out.bar = bar;
    out.summary_x = x;
    x += sum_w + sp;
    out.dot_x = x;
    x += dot_w + sp;
    out.counts_x = x;
    x += counts_w + sp;
    out.rule1 = x + sp;
    x += sp + 1 + sp;
    out.up = .{ .x = x, .y = cy, .w = bh, .h = bh };
    x += bh + z(look.space.xxs);
    out.down = .{ .x = x, .y = cy, .w = bh, .h = bh };
    x += bh;
    out.rule2 = x + sp;
    x += sp + 1 + sp;
    out.done = .{ .x = x, .y = cy, .w = done_w, .h = bh };
    return out;
}

fn compareDoneRect(b: u.Rect, st: *const CompareState) u.Rect {
    return cmpBar(b, st).done;
}

/// "Open in editor" on the sticky header: the file is the one under this view, so it just shows it.
fn cmpOpenRect(b: u.Rect) u.Rect {
    const s = z(22);
    return .{ .x = b.w - z(cmp_side) - s, .y = cmpTop() + (z(cmp_header) - s) / 2, .w = s, .h = s };
}

fn cmpCountsAt(st: *const CompareState, x_in: f64, cy: f64, p: theme.Palette) f64 {
    const mono = z(11);
    var cb: [48]u8 = undefined;
    const c = cmpCounts(st, &cb);
    var x = x_in;
    if (c.add.len > 0) {
        draw.textMid(c.add, x, cy, 80, mono, p.success, .mono);
        x += draw.textWidth(c.add, mono, .mono) + z(look.space.xs);
    }
    if (c.rem.len > 0) {
        draw.textMid(c.rem, x, cy, 80, mono, p.danger, .mono);
        x += draw.textWidth(c.rem, mono, .mono);
    }
    return x;
}

fn drawCompare(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const st = compareOf(self) orelse return;
    const p = pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, p.background, 1);
    const x0 = cmpX0(b);
    const top = cmpTop();
    const mono = z(11);
    const rel = relativePath(st.fv);
    const name = std.fs.path.basename(rel);
    const dir = std.fs.path.dirname(rel) orelse "";
    // The file list: one row, the file, selected.
    if (!cmpNarrow(b)) {
        const row = u.Rect{ .x = z(look.space.sm), .y = z(look.space.sm), .w = z(cmp_list_w) - 2 * z(look.space.sm), .h = z(if (dir.len > 0) 42 else 28) };
        draw.fillRound(row, z(look.radius.control), p.surface, 1);
        const cy = row.y + row.h / 2;
        draw.symbolAt("pencil", row.x + z(10) + z(8), cy, z(look.font.label), look.weight.regular, p.accent, 1);
        const tx = row.x + z(10) + z(16) + z(look.space.md);
        var cb: [48]u8 = undefined;
        const c = cmpCounts(st, &cb);
        var cw: f64 = 0;
        if (c.add.len > 0) cw += draw.textWidth(c.add, mono, .mono);
        if (c.rem.len > 0) cw += draw.textWidth(c.rem, mono, .mono) + (if (c.add.len > 0) z(look.space.xs) else 0);
        const room = @max(0, row.x + row.w - z(10) - cw - z(look.space.sm) - tx);
        if (dir.len > 0) {
            draw.textMid(name, tx, cy - z(8), room, z(look.font.label), p.accent, .regular);
            draw.textCut(dir, .head, tx, cy + z(8), room, z(look.font.caption), p.tertiary);
        } else draw.textMid(name, tx, cy, room, z(look.font.label), p.accent, .regular);
        _ = cmpCountsAt(st, row.x + row.w - z(10) - cw, cy, p);
        draw.fillRect(.{ .x = z(cmp_list_w), .y = 0, .w = 1, .h = b.h }, p.text, look.alpha.border);
    } else {
        // Narrow: the file's name and counts stand where the list was.
        const cy = z(10) + z(btn) / 2;
        const tw = @min(draw.textWidth(name, z(look.font.label), .regular), b.w - z(btn) - 6 * z(look.space.md));
        draw.textMid(name, z(10), cy, tw, z(look.font.label), p.accent, .regular);
        _ = cmpCountsAt(st, z(10) + tw + z(look.space.sm), cy, p);
    }
    // The panel of rows, under the sticky header.
    const px = x0 + z(cmp_side);
    const pw = @max(b.w - x0 - 2 * z(cmp_side), 1);
    const content_top = top + z(cmp_header) + z(look.space.md);
    const ph = compareContentH(st);
    const py = content_top - st.scroll;
    const panel = u.Rect{ .x = px, .y = py, .w = pw, .h = ph };
    draw.saveState();
    u.rectClip(.{ .x = x0, .y = top + z(cmp_header), .w = b.w - x0, .h = b.h - top - z(cmp_header) });
    if (ph > 0) {
        draw.fillRound(panel, z(look.radius.panel), p.surface, 1);
        draw.saveState();
        draw.clipRound(panel, z(look.radius.panel));
        const adv = draw.textWidth("0", mono, .mono);
        const num_w = cmpNumW(st);
        var y = py;
        for (st.diff.rows.items) |r| {
            const h = diffRowH(r.kind);
            if (y + h >= top and y <= b.h) {
                const row = u.Rect{ .x = px, .y = y, .w = pw, .h = h };
                switch (r.kind) {
                    .hunk => {
                        draw.fillRect(row, p.surface_hover, 1);
                        var hb: [96]u8 = undefined;
                        const t = std.fmt.bufPrint(&hb, "@@ \u{2212}{d},{d} +{d},{d} @@", .{ r.old_start, r.old_count, r.new_start, r.new_count }) catch "";
                        draw.textMid(t, px + z(diff_pad) - st.hscroll, y + h / 2, pw + st.hscroll, mono, p.tertiary, .mono);
                    },
                    else => {
                        if (r.kind == .add) draw.fillRect(row, p.success, 0.14) else if (r.kind == .remove) draw.fillRect(row, p.danger, 0.14);
                        const sx = px - st.hscroll;
                        var xb: [16]u8 = undefined;
                        if (r.old) |n| {
                            const t = std.fmt.bufPrint(&xb, "{d}", .{n}) catch "";
                            const tw = draw.textWidth(t, mono, .mono);
                            draw.textMid(t, sx + num_w - z(diff_pad) - tw, y + h / 2, tw + 2, mono, p.tertiary, .mono);
                        }
                        if (r.new) |n| {
                            const t = std.fmt.bufPrint(&xb, "{d}", .{n}) catch "";
                            const tw = draw.textWidth(t, mono, .mono);
                            draw.textMid(t, sx + 2 * num_w - z(diff_pad) - tw, y + h / 2, tw + 2, mono, p.tertiary, .mono);
                        }
                        draw.fillRect(.{ .x = sx + 2 * num_w, .y = y, .w = 1, .h = h }, p.text, look.alpha.border);
                        const sign: []const u8 = if (r.kind == .add) "+" else if (r.kind == .remove) "\u{2212}" else "";
                        draw.textMid(sign, sx + 2 * num_w + 1 + (z(diff_sign) - adv) / 2, y + h / 2, z(diff_sign), mono, if (r.kind == .add) p.success else p.danger, .mono);
                        draw.textMid(r.text, sx + 2 * num_w + 1 + z(diff_sign), y + h / 2, @max(compareWidth(st), pw), mono, p.text, .mono);
                    },
                }
            }
            y += h;
        }
        draw.restoreState();
        draw.strokeRound(panel, z(look.radius.panel), p.text, look.alpha.border, look.stroke.hairline);
    }
    draw.restoreState();
    if (st.diff.rows.items.len == 0) {
        const msg = "No differences.";
        draw.textMid(msg, x0 + (b.w - x0 - draw.textWidth(msg, z(look.font.label), .regular)) / 2, b.h / 2, b.w, z(look.font.label), p.secondary, .regular);
    }
    // The top row's ground over what scrolled under it, the close button, then the sticky header.
    draw.fillRect(.{ .x = x0, .y = 0, .w = b.w - x0, .h = top }, p.background, 1);
    if (cmpNarrow(b)) {
        const cy = z(10) + z(btn) / 2;
        const tw = @min(draw.textWidth(name, z(look.font.label), .regular), b.w - z(btn) - 6 * z(look.space.md));
        draw.textMid(name, z(10), cy, tw, z(look.font.label), p.accent, .regular);
        _ = cmpCountsAt(st, z(10) + tw + z(look.space.sm), cy, p);
    }
    drawBarIcon(compareCloseRect(b), "xmark", look.font.body, look.weight.regular, st.hot == .close, true);
    draw.fillRect(.{ .x = x0, .y = top, .w = b.w - x0, .h = z(cmp_header) }, p.background, 1);
    const hy = top + z(cmp_header) / 2;
    const hx = x0 + z(cmp_side);
    var cb: [48]u8 = undefined;
    const hc = cmpCounts(st, &cb);
    var hcw: f64 = 0;
    if (hc.add.len > 0) hcw += draw.textWidth(hc.add, mono, .mono);
    if (hc.rem.len > 0) hcw += draw.textWidth(hc.rem, mono, .mono) + (if (hc.add.len > 0) z(look.space.xs) else 0);
    const open = cmpOpenRect(b);
    const path_room = @max(0, open.x - hx - z(look.space.md) - hcw - z(look.space.md));
    const path_w = @min(draw.textWidth(rel, mono, .mono), path_room);
    draw.textCut(rel, .head, hx, hy, path_room, mono, p.accent);
    _ = cmpCountsAt(st, hx + path_w + z(look.space.md), hy, p);
    drawBarIcon(open, "arrow.up.forward.app", look.font.caption, look.weight.regular, st.hot == .open, true);
    draw.fillRect(.{ .x = x0, .y = top + z(cmp_header) - 1, .w = b.w - x0, .h = 1 }, p.text, look.alpha.border);
    // The floating bar.
    const bar = cmpBar(b, st);
    draw.fillRound(bar.bar, z(look.radius.panel), p.surface, 1);
    draw.strokeRound(bar.bar, z(look.radius.panel), p.text, look.alpha.border, look.stroke.hairline);
    const bcy = bar.bar.y + bar.bar.h / 2;
    draw.textMid("1 file", bar.summary_x, bcy, z(80), z(look.font.label), p.secondary, .regular);
    draw.textMid("\u{00B7}", bar.dot_x, bcy, z(20), z(look.font.label), p.tertiary, .regular);
    _ = cmpCountsAt(st, bar.counts_x, bcy, p);
    draw.fillRect(.{ .x = bar.rule1, .y = bcy - z(9), .w = 1, .h = z(18) }, p.text, look.alpha.border);
    draw.fillRect(.{ .x = bar.rule2, .y = bcy - z(9), .w = 1, .h = z(18) }, p.text, look.alpha.border);
    // One file: there is no previous or next one.
    drawBarIcon(bar.up, "chevron.up", look.font.body, look.weight.regular, false, false);
    drawBarIcon(bar.down, "chevron.down", look.font.body, look.weight.regular, false, false);
    drawSubtle(bar.done, "Done", st.hot == .done, true);
}

fn compareHit(b: u.Rect, st: *const CompareState, pt: u.Point) CompareHot {
    if (inRect(compareCloseRect(b), pt)) return .close;
    if (inRect(cmpOpenRect(b), pt)) return .open;
    if (inRect(cmpBar(b, st).done, pt)) return .done;
    return .none;
}

fn compareDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = compareOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    switch (compareHit(b, st, pointOf(self, ev))) {
        .close, .done, .open => closeCompare(st.fv),
        .none => {},
    }
}

fn compareMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = compareOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const h = compareHit(b, st, pointOf(self, ev));
    if (h != st.hot) {
        st.hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn compareScroll(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = compareOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const e = u.obj(ev);
    const k: f64 = if (e.getProperty(bool, "hasPreciseScrollingDeltas")) 1 else 8;
    st.scroll -= e.getProperty(f64, "scrollingDeltaY") * k;
    st.hscroll -= e.getProperty(f64, "scrollingDeltaX") * k;
    const head = cmpTop() + z(cmp_header);
    const max = @max(0, compareContentH(st) + z(look.space.md) + z(cmp_bottom) - (b.h - head));
    st.scroll = std.math.clamp(st.scroll, 0, max);
    const pw = b.w - cmpX0(b) - 2 * z(cmp_side);
    st.hscroll = std.math.clamp(st.hscroll, 0, @max(0, compareWidth(st) - pw));
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// Esc and Return close, as the changes modal does; ↑ ↓ and k j step between files, and there is one.
fn compareKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = compareOf(self) orelse return;
    const code = u.obj(ev).getProperty(u16, "keyCode");
    if (code == 53 or code == 36 or code == 76) closeCompare(st.fv);
}

// Editor depth

fn lessRange(_: void, a: u.Range, b: u.Range) bool {
    return a.location < b.location;
}

fn textLen(fv: *const FileView) u64 {
    const tv = fv.text orelse return 0;
    return tv.msgSend(objc.Object, "string", .{}).msgSend(u64, "length", .{});
}

/// UTF-16 offset of the end of a line's text (its line break is not in it).
fn lineEnd(fv: *const FileView, line: usize) u64 {
    return if (line + 1 < fv.line_starts.items.len) fv.line_starts.items[line + 1] - 1 else textLen(fv);
}

fn foldContaining(fv: *const FileView, index: u64) ?u.Range {
    for (fv.folds.items) |f| if (index >= f.location and index < f.location + f.length) return f;
    return null;
}

fn foldStarting(fv: *const FileView, line: usize) ?u.Range {
    const at = lineEnd(fv, line);
    for (fv.folds.items) |f| if (f.location == at) return f;
    return null;
}

/// NSLayoutManagerDelegate: the glyphs of a folded range are null, so its lines take no room.
fn genGlyphs(self: u.Id, _: u.Sel, lm: u.Id, glyphs: ?*const anyopaque, props_p: ?*const anyopaque, idx_p: ?*const anyopaque, font: u.Id, range: u.Range) callconv(.c) u64 {
    const fv = fvOf(self) orelse return 0;
    if (fv.folds.items.len == 0 or range.length == 0) return 0;
    const ci: [*]const u64 = @ptrCast(@alignCast(idx_p orelse return 0));
    const pr: [*]const i64 = @ptrCast(@alignCast(props_p orelse return 0));
    const count: usize = @intCast(range.length);
    const first = ci[0];
    const last = ci[count - 1];
    var hit = false;
    for (fv.folds.items) |f| if (f.location <= last and first < f.location + f.length) {
        hit = true;
    };
    if (!hit) return 0;
    const buf = gpa.alloc(i64, count) catch return 0;
    defer gpa.free(buf);
    for (0..count) |i| buf[i] = if (foldContaining(fv, ci[i]) != null) 1 else pr[i]; // NSGlyphPropertyNull
    u.obj(lm).msgSend(void, "setGlyphs:properties:characterIndexes:font:forGlyphRange:", .{ glyphs, @as(?*const anyopaque, buf.ptr), idx_p, font, range });
    return count;
}

/// A line break inside a fold takes no room (NSControlCharacterActionZeroAdvancement).
fn ctrlAction(self: u.Id, _: u.Sel, _: u.Id, action: u64, index: u64) callconv(.c) u64 {
    const fv = fvOf(self) orelse return action;
    return if (foldContaining(fv, index) != null) 1 else action;
}

const RegionsJob = struct { fv: *FileView, gen: u64 };

/// Regions again once typing has paused for 300 ms; until then the last ones stand.
fn scheduleRegions(fv: *FileView) void {
    fv.regions_gen += 1;
    const j = gpa.create(RegionsJob) catch return computeRegions(fv);
    j.* = .{ .fv = fv, .gen = fv.regions_gen };
    u.onMainAfter(300, j, regionsFired);
}

fn regionsFired(ctx: ?*anyopaque) callconv(.c) void {
    const j: *RegionsJob = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(j);
    if (!isLive(j.fv) or j.fv.regions_gen != j.gen or j.fv.text == null) return;
    computeRegions(j.fv);
    if (j.fv.ruler) |r| r.msgSend(void, "setNeedsDisplay:", .{true});
    redraw(j.fv);
}

fn computeRegions(fv: *FileView) void {
    fv.regions_gen += 1;
    if (fv.regions) |r| r.deinit(gpa);
    fv.regions = null;
    const text = textOf(fv);
    // shortcut: files over 2 MB do not fold.
    if (text.len > 2 << 20) return;
    fv.regions = fold.compute(gpa, text, fv.doc.indent.width()) catch null;
}

// Git changes, read off the main thread

const DiffJob = struct { fv: *FileView, gen: u64, dir: []u8, name: []u8, result: ?linechanges.Changes = null };

/// Starts a read of this file's changes against HEAD; the bars follow when it ends. A read started before
/// another one is dropped when it comes back.
fn loadChanges(fv: *FileView) void {
    fv.diff_gen += 1;
    const dir = std.fs.path.dirname(fv.path) orelse return;
    const job = gpa.create(DiffJob) catch return;
    job.* = .{ .fv = fv, .gen = fv.diff_gen, .dir = gpa.dupe(u8, dir) catch {
        gpa.destroy(job);
        return;
    }, .name = gpa.dupe(u8, std.fs.path.basename(fv.path)) catch {
        gpa.free(job.dir);
        gpa.destroy(job);
        return;
    } };
    const t = std.Thread.spawn(.{}, diffWorker, .{job}) catch {
        diffFree(job);
        return;
    };
    t.detach();
}

fn diffFree(job: *DiffJob) void {
    gpa.free(job.dir);
    gpa.free(job.name);
    gpa.destroy(job);
}

fn diffWorker(job: *DiffJob) void {
    job.result = linechanges.read(gpa, job.dir, job.name);
    u.onMain(job, diffDone);
}

fn diffDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *DiffJob = @ptrCast(@alignCast(ctx.?));
    defer diffFree(job);
    var res = job.result;
    if (!isLive(job.fv) or job.fv.diff_gen != job.gen or job.fv.text == null) {
        if (res) |*r| r.deinit();
        return;
    }
    const fv = job.fv;
    closePeek(fv);
    if (fv.changes) |*c| c.deinit();
    fv.changes = res;
    if (fv.ruler) |r| r.msgSend(void, "setNeedsDisplay:", .{true});
}

fn relayoutFold(fv: *FileView, range: u.Range) void {
    const tv = fv.text orelse return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const n = textLen(fv);
    const loc = @min(range.location, n);
    const safe = u.Range{ .location = loc, .length = @min(range.length, n - loc) };
    lm.msgSend(void, "invalidateGlyphsForCharacterRange:changeInLength:actualCharacterRange:", .{ safe, @as(i64, 0), @as(?*anyopaque, null) });
    lm.msgSend(void, "invalidateLayoutForCharacterRange:actualCharacterRange:", .{ safe, @as(?*anyopaque, null) });
    tv.msgSend(void, "setNeedsDisplay:", .{true});
    highlight(fv);
    if (fv.ruler) |r| r.msgSend(void, "setNeedsDisplay:", .{true});
}

fn foldLine(fv: *FileView, line: usize) void {
    const tv = fv.text orelse return;
    const reg = fv.regions orelse return;
    const end = reg.endOf(line) orelse return;
    const from = lineEnd(fv, line);
    const to = lineEnd(fv, end);
    if (to <= from) return;
    var i: usize = 0;
    while (i < fv.folds.items.len) {
        const f = fv.folds.items[i];
        if (f.location >= from and f.location + f.length <= to) _ = fv.folds.orderedRemove(i) else i += 1;
    }
    fv.folds.append(gpa, .{ .location = from, .length = to - from }) catch return;
    std.mem.sort(u.Range, fv.folds.items, {}, lessRange);
    // The caret cannot stay out of sight: it goes to the fold's first line.
    const sel = tv.getProperty(u.Range, "selectedRange");
    if (sel.location > from and sel.location <= to) tv.msgSend(void, "setSelectedRange:", .{u.Range{ .location = from, .length = 0 }});
    relayoutFold(fv, .{ .location = from, .length = to - from });
}

fn unfoldRange(fv: *FileView, r: u.Range) void {
    var i: usize = 0;
    while (i < fv.folds.items.len) {
        const f = fv.folds.items[i];
        if (f.location == r.location and f.length == r.length) _ = fv.folds.orderedRemove(i) else i += 1;
    }
    relayoutFold(fv, r);
}

fn toggleFoldLine(fv: *FileView, line: usize) void {
    if (foldStarting(fv, line)) |f| unfoldRange(fv, f) else foldLine(fv, line);
}

/// ⌥⌘[ folds the innermost open region at the caret; ⌥⌘] opens the fold on the caret's line.
pub fn foldCaret(fv: *FileView, fold_it: bool) void {
    const tv = fv.text orelse return;
    const reg = fv.regions orelse return;
    const sel = tv.getProperty(u.Range, "selectedRange");
    const line = lineAt(fv, @intCast(sel.location));
    if (fold_it) {
        var buf: [64]usize = undefined;
        for (reg.containing(line, &buf)) |start| if (foldStarting(fv, start) == null) {
            return foldLine(fv, start);
        };
    } else if (foldStarting(fv, line) orelse foldContaining(fv, sel.location)) |f| unfoldRange(fv, f);
}

/// Other whole-word copies of the selected word on screen get a faint fill.
fn markOccurrences(fv: *FileView) void {
    const tv = fv.text orelse return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const n = textLen(fv);
    for (fv.occ_marks.items) |r| if (r.location + r.length <= n) lm.msgSend(void, "removeTemporaryAttribute:forCharacterRange:", .{ attrKey("NSBackgroundColor"), r });
    fv.occ_marks.clearRetainingCapacity();
    const sel = tv.getProperty(u.Range, "selectedRange");
    if (sel.length == 0 or sel.length > occurrence.max_word) return;
    const text = textOf(fv);
    const a = editbuf.utf16ToByte(text, @intCast(sel.location));
    const b = editbuf.utf16ToByte(text, @intCast(sel.location + sel.length));
    if (occurrence.wordOf(text, a, b) == null) return;
    const tc = tv.getProperty(objc.Object, "textContainer");
    const vis = tv.getProperty(u.Rect, "visibleRect");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const bound = u.Rect{ .x = vis.x - origin.x, .y = vis.y - origin.y, .w = @max(vis.w, 1), .h = @max(vis.h, 1) };
    const grange = lm.msgSend(u.Range, "glyphRangeForBoundingRect:inTextContainer:", .{ bound, tc.value });
    const crange = lm.msgSend(u.Range, "characterRangeForGlyphRange:actualGlyphRange:", .{ grange, @as(?*anyopaque, null) });
    const from = editbuf.utf16ToByte(text, @intCast(crange.location));
    const to = editbuf.utf16ToByte(text, @intCast(crange.location + crange.length));
    var spans: std.ArrayList(occurrence.Span) = .empty;
    defer spans.deinit(gpa);
    occurrence.find(gpa, text, a, b, from, to, &spans) catch return;
    const color = draw.col(pal().accent, 0.12);
    for (spans.items[0..@min(spans.items.len, 500)]) |s| {
        const lo = editbuf.byteToUtf16(text, s.start);
        const hi = editbuf.byteToUtf16(text, s.end);
        const r = u.Range{ .location = lo, .length = hi - lo };
        lm.msgSend(void, "addTemporaryAttribute:value:forCharacterRange:", .{ attrKey("NSBackgroundColor"), color.value, r });
        fv.occ_marks.append(gpa, r) catch {};
    }
}

/// What the gutter draws for a line at `y`: its fold chevron and its change bar.
fn drawLineMarks(fv: *FileView, b: u.Rect, line: usize, y: f64, h: f64) void {
    const p = pal();
    if (fv.regions) |reg| if (reg.endOf(line) != null) {
        const folded = foldStarting(fv, line) != null;
        const cx = b.w - z(E.change_bar) - (z(E.gutter_trailing) - z(E.change_bar)) / 2;
        draw.symbolAt(if (folded) "chevron.right" else "chevron.down", cx, y + h / 2, z(E.fold_chevron), look.weight.semibold, p.tertiary, 1);
    };
    if (fv.changes) |*ch| {
        if (ch.markOf(line)) |m| {
            draw.fillRect(.{ .x = b.w - z(E.change_bar), .y = y, .w = z(E.change_bar), .h = h }, if (m == .added) p.group[2] else p.accent, 1);
        }
        if (ch.deletionAbove(line)) draw.symbolAt("triangle.fill", b.w - z(3), y, z(6), look.weight.regular, p.danger, 1);
    }
}

/// A click in the gutter: a chevron folds or opens its region; the bar of a changed line shows its old text.
fn gutterDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = fvOf(self) orelse return;
    const tv = fv.text orelse return;
    const ruler = u.obj(self);
    const p = ruler.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const b = ruler.getProperty(u.Rect, "bounds");
    const tp = tv.msgSend(u.Point, "convertPoint:fromView:", .{ p, self });
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const g = lm.msgSend(u64, "glyphIndexForPoint:inTextContainer:", .{ u.Point{ .x = 5, .y = tp.y - origin.y }, tc.value });
    const ch = lm.msgSend(u64, "characterIndexForGlyphAtIndex:", .{g});
    const line = lineAt(fv, @intCast(ch));
    const from_edge = b.w - p.x;
    const has_chevron = if (fv.regions) |r| r.endOf(line) != null else false;
    if (has_chevron and from_edge > z(E.change_bar) + 3) return toggleFoldLine(fv, line);
    if (fv.changes) |*c| if (c.hunkAt(line)) |h| togglePeek(fv, line, h);
}

// Indent guides and fold chips: a transparent view over
// the visible part of the text view. It lets a click through unless the click is on a chip.

/// Where the deco view sits and what it draws follows the scroll position, the folds and the text.
fn updateDeco(fv: *FileView) void {
    const d = fv.deco orelse return;
    const tv = fv.text orelse return;
    const vis = tv.getProperty(u.Rect, "visibleRect");
    d.msgSend(void, "setFrame:", .{vis});
    placeChips(fv, vis);
    d.msgSend(void, "setNeedsDisplay:", .{true});
}

fn placeChips(fv: *FileView, vis: u.Rect) void {
    fv.chips.clearRetainingCapacity();
    if (fv.folds.items.len == 0) return;
    const tv = fv.text orelse return;
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const bound = u.Rect{ .x = vis.x - origin.x, .y = vis.y - origin.y, .w = @max(vis.w, 1), .h = @max(vis.h, 1) };
    const grange = lm.msgSend(u.Range, "glyphRangeForBoundingRect:inTextContainer:", .{ bound, tc.value });
    const crange = lm.msgSend(u.Range, "characterRangeForGlyphRange:actualGlyphRange:", .{ grange, @as(?*anyopaque, null) });
    const n = textLen(fv);
    const cw = z(E.fold_chip_w);
    const ch = z(E.fold_chip_h);
    for (fv.folds.items) |f| {
        if (f.location < crange.location or f.location > crange.location + crange.length or f.location >= n) continue;
        const g = lm.msgSend(u64, "glyphIndexForCharacterAtIndex:", .{f.location});
        const used = lm.msgSend(u.Rect, "lineFragmentUsedRectForGlyphAtIndex:effectiveRange:withoutAdditionalLayout:", .{ g, @as(?*anyopaque, null), true });
        const line = lm.msgSend(u.Rect, "lineFragmentRectForGlyphAtIndex:effectiveRange:withoutAdditionalLayout:", .{ g, @as(?*anyopaque, null), true });
        const rect = u.Rect{
            .x = origin.x + used.x + used.w + z(E.fold_chip_gap),
            .y = origin.y + line.y + (@max(line.h, z(E.line)) - ch) / 2,
            .w = cw,
            .h = ch,
        };
        fv.chips.append(gpa, .{ .rect = rect, .fold = f }) catch return;
    }
}

fn decoOf(self: u.Id) ?*FileView {
    return fvOf(self);
}

fn drawDeco(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const fv = decoOf(self) orelse return;
    const tv = fv.text orelse return;
    const p = pal();
    const frame = u.obj(self).getProperty(u.Rect, "frame");
    drawGuides(fv, tv, frame, p);
    for (fv.chips.items) |c| {
        const r = u.Rect{ .x = c.rect.x - frame.x, .y = c.rect.y - frame.y, .w = c.rect.w, .h = c.rect.h };
        draw.fillRound(r, z(look.radius.chip), p.surface, 1);
        const size = z(E.fold_chip_h) - z(E.fold_chip_gap);
        const tw = draw.textWidth("\u{22EF}", size, .regular);
        draw.textFace("\u{22EF}", r.x + (r.w - tw) / 2, r.y + (r.h - (size + 5)) / 2 + 1, tw + 2, size, p.secondary, .regular);
    }
}

/// 1 pt lines at each indent stop; a blank line keeps the line above's. A line under a fold has
/// none: it takes no room.
fn drawGuides(fv: *FileView, tv: objc.Object, frame: u.Rect, p: theme.Palette) void {
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const tc = tv.getProperty(objc.Object, "textContainer");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    const bound = u.Rect{ .x = frame.x - origin.x, .y = frame.y - origin.y, .w = @max(frame.w, 1), .h = @max(frame.h, 1) };
    const grange = lm.msgSend(u.Range, "glyphRangeForBoundingRect:inTextContainer:", .{ bound, tc.value });
    const crange = lm.msgSend(u.Range, "characterRangeForGlyphRange:actualGlyphRange:", .{ grange, @as(?*anyopaque, null) });
    const s = tv.msgSend(objc.Object, "string", .{});
    const n = s.msgSend(u64, "length", .{});
    if (n == 0 or fv.line_starts.items.len == 0) return;
    const unit: usize = @max(fv.doc.indent.width(), 1);
    // The width of a space in the code font.
    const attrs = u.cls("NSDictionary").msgSend(objc.Object, "dictionaryWithObject:forKey:", .{ codeFont(look.scale).value, attrKey("NSFont") });
    const space = u.strn(" ").msgSend(u.Size, "sizeWithAttributes:", .{attrs.value}).w;
    const left = origin.x + tc.msgSend(f64, "lineFragmentPadding", .{});
    var line = lineAt(fv, @intCast(crange.location));
    const last = lineAt(fv, @intCast(@min(crange.location + crange.length, n)));
    var carried: usize = 0;
    var buf16: [192]u16 = undefined;
    var buf8: [192]u8 = undefined;
    while (line <= last and line < fv.line_starts.items.len) : (line += 1) {
        const start: u64 = fv.line_starts.items[line];
        if (line > 0 and start > 0 and foldContaining(fv, start - 1) != null) continue;
        const end: u64 = if (line + 1 < fv.line_starts.items.len) fv.line_starts.items[line + 1] - 1 else n;
        if (end < start) continue;
        const take: u64 = @min(end - start, buf16.len);
        if (take > 0) s.msgSend(void, "getCharacters:range:", .{ &buf16, u.Range{ .location = start, .length = take } });
        for (buf16[0..take], 0..) |c, i| buf8[i] = if (c == ' ' or c == '\t') @intCast(c) else 'x';
        const levels = fold.guideLevels(buf8[0..take], unit, &carried);
        if (levels == 0) continue;
        const gr = lm.msgSend(u.Range, "glyphRangeForCharacterRange:actualCharacterRange:", .{ u.Range{ .location = start, .length = end - start }, @as(?*anyopaque, null) });
        var box = lm.msgSend(u.Rect, "boundingRectForGlyphRange:inTextContainer:", .{ gr, tc.value });
        if (box.h == 0) box.h = z(E.line);
        var k: usize = 0;
        while (k < levels) : (k += 1) {
            const x = left + @as(f64, @floatFromInt(k * unit)) * space - frame.x;
            draw.fillRect(.{ .x = x, .y = box.y + origin.y - frame.y, .w = z(look.stroke.hairline), .h = @max(box.h, z(E.line)) }, p.text, look.alpha.border);
        }
    }
}

/// Only a chip takes the pointer; everywhere else the text view gets the click.
fn decoHit(self: u.Id, _: u.Sel, pt: u.Point) callconv(.c) u.Id {
    const fv = decoOf(self) orelse return null;
    for (fv.chips.items) |c| if (inRect(c.rect, pt)) return self;
    return null;
}

fn decoDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const fv = decoOf(self) orelse return;
    const frame = u.obj(self).getProperty(u.Rect, "frame");
    const q = pointOf(self, ev);
    const pt = u.Point{ .x = q.x + frame.x, .y = q.y + frame.y };
    for (fv.chips.items) |c| if (inRect(c.rect, pt)) {
        unfoldRange(fv, c.fold);
        return;
    };
}

// The change peek: a bordered box under the changed line, in the text view,
// with the change's old and new lines as a diff and a close ×.

const peek_inset: f64 = 12;
const peek_pad: f64 = look.space.sm;
const peek_btn: f64 = 20;
/// the reference design `Size.diffInlineMax`, `diffNumberPad` and `diffLineLimit`.
const peek_max_h: f64 = 320;
const peek_num_pad: f64 = 6;
const peek_line_limit: usize = 2000;

const Peek = struct {
    fv: *FileView,
    /// The 0-based line that was clicked: a second click on it closes the peek.
    line: usize,
    view: objc.Object,
    arena: std.heap.ArenaAllocator,
    rows: []diffmod.Row = &.{},
    /// Set instead of rows when the change is too long to show.
    message: ?[]const u8 = null,
    widest: usize = 0,
    largest: usize = 0,
    w: f64 = 0,
    h: f64 = 0,
    vscroll: f64 = 0,
    hscroll: f64 = 0,
    hot_close: bool = false,
};

fn peekOf(self: u.Id) ?*Peek {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn peekMono() f64 {
    return z(11);
}

fn peekNumW(pk: *const Peek) f64 {
    const digits = @max(3, std.fmt.count("{d}", .{pk.largest}));
    return @as(f64, @floatFromInt(digits)) * draw.textWidth("0", peekMono(), .mono) + 2 * z(peek_num_pad);
}

fn peekCloseRect(pk: *const Peek) u.Rect {
    return .{ .x = pk.w - z(peek_pad) - z(peek_btn), .y = z(peek_pad), .w = z(peek_btn), .h = z(peek_btn) };
}

fn peekContentH(pk: *const Peek) f64 {
    if (pk.message != null) return z(28);
    var h: f64 = 0;
    for (pk.rows) |r| h += diffRowH(r.kind);
    return h;
}

fn peekPanel(pk: *const Peek) u.Rect {
    const y = z(peek_pad) + z(peek_btn) + z(look.space.xs);
    return .{ .x = z(peek_pad), .y = y, .w = pk.w - 2 * z(peek_pad), .h = @min(peekContentH(pk), z(peek_max_h)) };
}

fn peekContentW(pk: *const Peek) f64 {
    const adv = draw.textWidth("0", peekMono(), .mono);
    return 2 * peekNumW(pk) + 1 + z(diff_sign) + @as(f64, @floatFromInt(pk.widest)) * adv + z(peek_num_pad);
}

/// Opens the old and new text of the change on 0-based `line` under its last line, or closes the peek that is
/// already open on that line.
fn togglePeek(fv: *FileView, line: usize, h: linechanges.Hunk) void {
    if (fv.peek) |pk| {
        const same = pk.line == line;
        closePeek(fv);
        if (same) return;
    }
    const tv = fv.text orelse return;
    const pk = gpa.create(Peek) catch return;
    pk.* = .{ .fv = fv, .line = line, .view = undefined, .arena = std.heap.ArenaAllocator.init(gpa) };
    if (!buildPeekRows(fv, pk, h)) {
        pk.arena.deinit();
        gpa.destroy(pk);
        return;
    }
    // Under the change's last line (a deletion: under the line above where it was).
    const last_new: usize = if (h.new_len > 0) h.new_start + h.new_len - 2 else line -| 1;
    const anchor = @min(last_new, fv.line_starts.items.len -| 1);
    const text_n = textLen(fv);
    const lm = tv.getProperty(objc.Object, "layoutManager");
    const origin = tv.getProperty(u.Point, "textContainerOrigin");
    var frag_max_y: f64 = origin.y;
    if (text_n > 0) {
        const at: u64 = @min(fv.line_starts.items[anchor], text_n - 1);
        const g = lm.msgSend(u64, "glyphIndexForCharacterAtIndex:", .{at});
        const frag = lm.msgSend(u.Rect, "lineFragmentRectForGlyphAtIndex:effectiveRange:", .{ g, @as(?*anyopaque, null) });
        frag_max_y = frag.y + frag.h + origin.y;
    }
    const vis = tv.getProperty(u.Rect, "visibleRect");
    pk.w = @max(vis.w - 2 * z(peek_inset), 200);
    pk.h = z(peek_pad) + z(peek_btn) + z(look.space.xs) + @min(peekContentH(pk), z(peek_max_h)) + z(peek_pad);
    const view = peek_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = vis.x + z(peek_inset), .y = frag_max_y, .w = pk.w, .h = pk.h }});
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(pk))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    tv.msgSend(void, "addSubview:", .{view.value});
    pk.view = view;
    fv.peek = pk;
}

/// The change's rows: a hunk strip, the removed lines (old numbers), the added ones (new numbers). Text lives in
/// the peek's arena, tabs as four spaces.
fn buildPeekRows(fv: *FileView, pk: *Peek, h: linechanges.Hunk) bool {
    const a = pk.arena.allocator();
    var rows: std.ArrayList(diffmod.Row) = .empty;
    rows.append(a, .{ .kind = .hunk, .old_start = h.old_start, .old_count = h.old_len, .new_start = h.new_start, .new_count = h.new_len }) catch return false;
    if (h.old_len + h.new_len > peek_line_limit) {
        pk.message = "Diff too large to preview";
        pk.rows = rows.items;
        return true;
    }
    var n: usize = 0;
    if (h.old_text.len > 0 or h.old_len > 0) {
        var it = std.mem.splitScalar(u8, h.old_text, '\n');
        while (it.next()) |l| : (n += 1) {
            if (n >= h.old_len) break;
            const t = tabsToSpaces(a, std.mem.trimEnd(u8, l, "\r")) orelse return false;
            pk.widest = @max(pk.widest, t.len);
            pk.largest = @max(pk.largest, h.old_start + n);
            rows.append(a, .{ .kind = .remove, .text = t, .old = h.old_start + n }) catch return false;
        }
    }
    const text = textOf(fv);
    var i: usize = 0;
    while (i < h.new_len) : (i += 1) {
        const ln = h.new_start + i; // 1-based
        const off = editbuf.offsetOfLine(text, ln);
        var end = off;
        while (end < text.len and text[end] != '\n') end += 1;
        const t = tabsToSpaces(a, std.mem.trimEnd(u8, text[@min(off, text.len)..end], "\r")) orelse return false;
        pk.widest = @max(pk.widest, t.len);
        pk.largest = @max(pk.largest, ln);
        rows.append(a, .{ .kind = .add, .text = t, .new = ln }) catch return false;
    }
    pk.rows = rows.items;
    return true;
}

fn tabsToSpaces(a: std.mem.Allocator, s: []const u8) ?[]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| {
        if (c == '\t') out.appendSlice(a, "    ") catch return null else out.append(a, c) catch return null;
    }
    return out.items;
}

fn closePeek(fv: *FileView) void {
    const pk = fv.peek orelse return;
    fv.peek = null;
    pk.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    pk.view.msgSend(void, "removeFromSuperview", .{});
    pk.view.msgSend(void, "release", .{});
    pk.arena.deinit();
    gpa.destroy(pk);
}

fn drawPeek(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pk = peekOf(self) orelse return;
    const p = pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRound(b, z(look.radius.chip), p.background, 1);
    draw.strokeRound(b, z(look.radius.chip), p.text, look.alpha.border, look.stroke.hairline);
    drawBarIcon(peekCloseRect(pk), "xmark", look.font.label, look.weight.regular, pk.hot_close, true);
    const panel = peekPanel(pk);
    draw.fillRound(panel, z(look.radius.chip), p.surface, 1);
    draw.saveState();
    draw.clipRound(panel, z(look.radius.chip));
    if (pk.message) |m| {
        draw.textMid(m, panel.x + z(look.space.md), panel.y + panel.h / 2, panel.w, z(look.font.label), p.secondary, .regular);
    } else {
        const mono = peekMono();
        const adv = draw.textWidth("0", mono, .mono);
        const num_w = peekNumW(pk);
        const sx = panel.x - pk.hscroll;
        const row_w = @max(panel.w, peekContentW(pk));
        var y = panel.y - pk.vscroll;
        for (pk.rows) |r| {
            const rh = diffRowH(r.kind);
            if (y + rh >= panel.y and y <= panel.y + panel.h) {
                switch (r.kind) {
                    .hunk => {
                        draw.fillRect(.{ .x = panel.x, .y = y, .w = panel.w, .h = rh }, p.surface_hover, 1);
                        var hb: [96]u8 = undefined;
                        const t = std.fmt.bufPrint(&hb, "@@ \u{2212}{d},{d} +{d},{d} @@", .{ r.old_start, r.old_count, r.new_start, r.new_count }) catch "";
                        draw.textMid(t, panel.x + z(peek_num_pad), y + rh / 2, panel.w, mono, p.tertiary, .mono);
                    },
                    else => {
                        const row = u.Rect{ .x = panel.x, .y = y, .w = row_w, .h = rh };
                        if (r.kind == .add) draw.fillRect(row, p.success, 0.14) else if (r.kind == .remove) draw.fillRect(row, p.danger, 0.14);
                        var xb: [16]u8 = undefined;
                        if (r.old) |n| {
                            const t = std.fmt.bufPrint(&xb, "{d}", .{n}) catch "";
                            const tw = draw.textWidth(t, mono, .mono);
                            draw.textMid(t, sx + num_w - z(peek_num_pad) - tw, y + rh / 2, tw + 2, mono, p.tertiary, .mono);
                        }
                        if (r.new) |n| {
                            const t = std.fmt.bufPrint(&xb, "{d}", .{n}) catch "";
                            const tw = draw.textWidth(t, mono, .mono);
                            draw.textMid(t, sx + 2 * num_w - z(peek_num_pad) - tw, y + rh / 2, tw + 2, mono, p.tertiary, .mono);
                        }
                        draw.fillRect(.{ .x = sx + 2 * num_w, .y = y, .w = 1, .h = rh }, p.text, look.alpha.border);
                        const sign: []const u8 = if (r.kind == .add) "+" else "\u{2212}";
                        draw.textMid(sign, sx + 2 * num_w + 1 + (z(diff_sign) - adv) / 2, y + rh / 2, z(diff_sign), mono, if (r.kind == .add) p.success else p.danger, .mono);
                        draw.textMid(r.text, sx + 2 * num_w + 1 + z(diff_sign), y + rh / 2, @max(row_w, 1), mono, p.text, .mono);
                    },
                }
            }
            y += rh;
        }
    }
    draw.restoreState();
    draw.strokeRound(panel, z(look.radius.chip), p.text, look.alpha.border, look.stroke.hairline);
}

fn peekDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const pk = peekOf(self) orelse return;
    if (inRect(peekCloseRect(pk), pointOf(self, ev))) closePeek(pk.fv);
}

fn peekMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const pk = peekOf(self) orelse return;
    const hot = inRect(peekCloseRect(pk), pointOf(self, ev));
    if (hot != pk.hot_close) {
        pk.hot_close = hot;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn peekExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const pk = peekOf(self) orelse return;
    if (pk.hot_close) {
        pk.hot_close = false;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

/// The box scrolls its rows (to 320 points) and sideways; a wheel it cannot use goes on to the editor.
fn peekScroll(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const pk = peekOf(self) orelse return;
    const panel = peekPanel(pk);
    const max_v = @max(0, peekContentH(pk) - panel.h);
    const max_h = if (pk.message != null) 0 else @max(0, peekContentW(pk) - panel.w);
    const e = u.obj(ev);
    const dy = e.getProperty(f64, "scrollingDeltaY");
    const dx = e.getProperty(f64, "scrollingDeltaX");
    const nv = std.math.clamp(pk.vscroll - dy, 0, max_v);
    const nh = std.math.clamp(pk.hscroll - dx, 0, max_h);
    if ((max_v == 0 or dy == 0) and (max_h == 0 or dx == 0)) {
        const next = u.obj(self).getProperty(u.Id, "nextResponder");
        if (next != null) u.obj(next).msgSend(void, "scrollWheel:", .{ev});
        return;
    }
    pk.vscroll = nv;
    pk.hscroll = nh;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// The tooltip of the box's close button, answered through the file view's own tooltip.
fn peekTip(fv: *FileView, view: u.Id, p: u.Point) ?[]const u8 {
    const pk = fv.peek orelse return null;
    const q = pk.view.msgSend(u.Point, "convertPoint:fromView:", .{ p, view });
    return if (inRect(peekCloseRect(pk), q)) "Close (Esc)" else null;
}

// Breadcrumbs: a click on a path segment lists the folder it sits in.

const Crumb = struct { uid: u64, pane: ws.Id, view: objc.Object, at: u.Point, folder: [:0]u8, current: [:0]u8 };
var crumb: ?Crumb = null;
var crumb_paths: std.ArrayList([:0]u8) = .empty;

fn crumbClear() void {
    for (crumb_paths.items) |x| gpa.free(x);
    crumb_paths.clearRetainingCapacity();
    if (crumb) |c| {
        gpa.free(c.folder);
        gpa.free(c.current);
    }
    crumb = null;
}

const CrumbEnt = struct { name: []u8, dir: bool };

fn entryLess(_: void, a: CrumbEnt, b: CrumbEnt) bool {
    if (a.dir != b.dir) return a.dir;
    return filetree.naturalLess(a.name, b.name);
}

/// The menu of `folder`'s entries: folders first, a row back up, the open item marked.
fn showCrumb(w: *Win, view: objc.Object, at: u.Point, folder: []const u8, current: []const u8, pane: ws.Id) void {
    crumbClear();
    const fz = gpa.dupeSentinel(u8, folder, 0) catch return;
    const cz = gpa.dupeSentinel(u8, current, 0) catch {
        gpa.free(fz);
        return;
    };
    crumb = .{ .uid = w.uid, .pane = pane, .view = view, .at = at, .folder = fz, .current = cz };
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var names = fsu.listDir(gpa, fz);
    defer fsu.freeNames(gpa, &names);
    const Ent = CrumbEnt;
    var ents: std.ArrayList(Ent) = .empty;
    for (names.items) |nm| {
        if (filetree.isHidden(nm)) continue;
        const full = std.fmt.allocPrintSentinel(a, "{s}/{s}", .{ if (std.mem.eql(u8, folder, "/")) "" else folder, nm }, 0) catch continue;
        const st = fsu.stat(full) orelse continue;
        ents.append(a, .{ .name = nm, .dir = st.is_dir }) catch continue;
    }
    std.mem.sort(Ent, ents.items, {}, entryLess);
    var items: std.ArrayList(overlay.Item) = .empty;
    const root_dir = relativePathRoot(fv_of_pane(w, pane));
    if (folder.len > root_dir.len and std.fs.path.dirname(folder) != null) {
        const up = std.fs.path.dirname(folder).?;
        const upz = gpa.dupeSentinel(u8, up, 0) catch return;
        crumb_paths.append(gpa, upz) catch return gpa.free(upz);
        items.append(a, .{ .title = std.fs.path.basename(up), .glyph = "chevron.left", .tag = @intCast(crumb_paths.items.len) }) catch return;
    }
    for (ents.items[0..@min(ents.items.len, 300)]) |e| {
        const full = std.fmt.allocPrint(a, "{s}/{s}", .{ if (std.mem.eql(u8, folder, "/")) "" else folder, e.name }) catch continue;
        const fz2 = gpa.dupeSentinel(u8, full, 0) catch continue;
        crumb_paths.append(gpa, fz2) catch {
            gpa.free(fz2);
            continue;
        };
        items.append(a, .{
            .title = e.name,
            .glyph = if (e.dir) "folder" else "doc",
            .checked = std.mem.eql(u8, full, current),
            .tag = @intCast(crumb_paths.items.len),
        }) catch continue;
    }
    if (ents.items.len == 0) items.append(a, .{ .title = "This folder is empty", .enabled = false }) catch return;
    overlay.showMenu(w.ns, view, at, items.items, null, crumbPicked);
}

fn fv_of_pane(w: *Win, pane: ws.Id) ?*FileView {
    return w.files.get(pane);
}

/// The folder the path row is relative to, with no trailing slash ("" when it is the filesystem root).
fn relativePathRoot(fv: ?*const FileView) []const u8 {
    const f = fv orelse return "";
    const rel = relativePath(f);
    const n = f.path.len - rel.len;
    return std.mem.trimEnd(u8, f.path[0..n], "/");
}

fn crumbPicked(_: ?*anyopaque, tag: i64) void {
    const c = crumb orelse return;
    const w = window.byUid(c.uid) orelse return;
    if (tag < 1 or @as(usize, @intCast(tag)) > crumb_paths.items.len) return;
    const path = crumb_paths.items[@intCast(tag - 1)];
    const st = fsu.stat(path) orelse return;
    if (st.is_dir) {
        // A folder opens in place: the menu lists it, with a row back up.
        const folder = gpa.dupe(u8, path) catch return;
        defer gpa.free(folder);
        const current = gpa.dupe(u8, c.current) catch return;
        defer gpa.free(current);
        const view = c.view;
        const at = c.at;
        const pane = c.pane;
        showCrumb(w, view, at, folder, current, pane);
        return;
    }
    @import("files.zig").openFile(w, path, false, false);
}

/// A click on the path row: the segment under it opens its folder's menu. True when it did.
fn crumbClick(fv: *FileView, w: *Win, self: objc.Object, p: u.Point) bool {
    const c = crumbAt(fv, p) orelse return false;
    var folder: []const u8 = std.mem.trimEnd(u8, fv.path[0..c.parent_end], "/");
    if (folder.len == 0) folder = "/";
    showCrumb(w, self, .{ .x = c.x, .y = rowH() }, folder, fv.path[0..c.seg_end], fv.pane);
    return true;
}

// Status row and path row tooltips

/// Height of a status item's chip: the 11 pt caption line.
const status_chip_h: f64 = 15;

/// The text of a status item.
fn statusText(fv: *const FileView, k: statusrow.Kind, buf: []u8) []const u8 {
    return switch (k) {
        .read_only => "Read-only",
        .caret => if (fv.cur_sel > 0)
            std.fmt.bufPrint(buf, "Ln {d}, Col {d} ({d} selected)", .{ fv.cur_line, fv.cur_col, fv.cur_sel }) catch ""
        else
            std.fmt.bufPrint(buf, "Ln {d}, Col {d}", .{ fv.cur_line, fv.cur_col }) catch "",
        .indent => fv.doc.indent.label(buf),
        .encoding => statusrow.encodingName(fv.doc.encoding, fv.doc.bom),
        .eol => if (fv.doc.line_ending == .crlf) "CRLF" else "LF",
        .language => fv.lang.name,
    };
}

/// The status items placed against the right edge; returns how many (the last in reading order first).
fn statusPlace(fv: *const FileView, width: f64, out: *[6]statusrow.Placed) usize {
    const kinds = [_]statusrow.Kind{ .read_only, .caret, .indent, .encoding, .eol, .language };
    var items: [6]statusrow.Item = undefined;
    var n: usize = 0;
    const fs2 = z(look.font.caption);
    for (kinds) |k| {
        if (k == .read_only and !fv.read_only) continue;
        var tb: [96]u8 = undefined;
        items[n] = .{ .kind = k, .text_w = draw.textWidth(statusText(fv, k, &tb), fs2, .digits) };
        n += 1;
    }
    return statusrow.place(items[0..n], width, z(E.status_inset), z(look.space.xl), z(look.space.xs), out);
}

const T_GOTO: i64 = 1;
const T_SPACES: i64 = 10; // 10, 11, 12 = 2, 4, 8 spaces
const T_TABS: i64 = 13;
const T_TO_SPACES: i64 = 14;
const T_TO_TABS: i64 = 15;
const T_LF: i64 = 20;
const T_CRLF: i64 = 21;
const T_LANG: i64 = 100;

fn statusMenu(fv: *FileView, k: statusrow.Kind, at: u.Point) void {
    const w = winOf(fv) orelse return;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var items: std.ArrayList(overlay.Item) = .empty;
    switch (k) {
        .caret => items.append(a, .{ .title = "Go to Line\u{2026}", .tag = T_GOTO }) catch return,
        .indent => items.appendSlice(a, &.{
            .{ .title = "Indent Using Spaces: 2", .tag = T_SPACES },
            .{ .title = "Indent Using Spaces: 4", .tag = T_SPACES + 1 },
            .{ .title = "Indent Using Spaces: 8", .tag = T_SPACES + 2 },
            .{ .title = "Indent Using Tabs", .tag = T_TABS },
            .{ .rule = true },
            .{ .title = "Convert Indentation to Spaces", .enabled = !fv.read_only, .tag = T_TO_SPACES },
            .{ .title = "Convert Indentation to Tabs", .enabled = !fv.read_only, .tag = T_TO_TABS },
        }) catch return,
        .eol => items.appendSlice(a, &.{
            .{ .title = "LF", .checked = fv.doc.line_ending == .lf, .tag = T_LF },
            .{ .title = "CRLF", .checked = fv.doc.line_ending == .crlf, .tag = T_CRLF },
        }) catch return,
        .language => for (syntax.languages, 0..) |l, i| {
            items.append(a, .{ .title = l.name, .checked = std.mem.eql(u8, l.id, fv.lang.id), .tag = T_LANG + @as(i64, @intCast(i)) }) catch return;
        },
        else => return,
    }
    overlay.showMenu(w.ns, fv.view, at, items.items, fv, statusPicked);
}

fn statusPicked(ctx: ?*anyopaque, tag: i64) void {
    const fv: *FileView = @ptrCast(@alignCast(ctx orelse return));
    switch (tag) {
        T_GOTO => if (winOf(fv)) |w| @import("files.zig").goToLine(w),
        T_SPACES, T_SPACES + 1, T_SPACES + 2 => setIndent(fv, .{ .spaces = @as(u8, 2) << @intCast(tag - T_SPACES) }),
        T_TABS => setIndent(fv, .tabs),
        T_TO_SPACES => convertIndent(fv, false),
        T_TO_TABS => convertIndent(fv, true),
        T_LF, T_CRLF => {
            const le: textfile.LineEnding = if (tag == T_CRLF) .crlf else .lf;
            if (fv.doc.line_ending != le) {
                fv.doc.line_ending = le;
                dirtyCheck(fv);
            }
        },
        else => if (tag >= T_LANG and tag < T_LANG + @as(i64, syntax.languages.len)) {
            fv.lang = syntax.languages[@intCast(tag - T_LANG)];
            highlight(fv);
            computeRegions(fv);
        },
    }
    redraw(fv);
}

fn setIndent(fv: *FileView, ind: textfile.Indent) void {
    fv.doc.indent = ind;
    computeRegions(fv);
}

/// the reference design `convertIndentation`: one edit through the text view, so one undo, and the width the file had (4 for tabs).
fn convertIndent(fv: *FileView, to_tabs: bool) void {
    const tv = fv.text orelse return;
    if (fv.read_only) return;
    const width: usize = switch (fv.doc.indent) {
        .spaces => |n| n,
        .tabs => 4,
    };
    fv.doc.indent = if (to_tabs) .tabs else .{ .spaces = @intCast(width) };
    const text = textOf(fv);
    const new = editbuf.reindent(gpa, text, width, to_tabs) catch return;
    defer gpa.free(new);
    if (std.mem.eql(u8, text, new)) return;
    const ch = editbuf.changedSpan(text, new);
    const a = editbuf.byteToUtf16(text, ch.start);
    const b = editbuf.byteToUtf16(text, ch.old_end);
    const range = u.Range{ .location = a, .length = b - a };
    const ns = u.strn(new[ch.start..ch.new_end]);
    if (!tv.msgSend(bool, "shouldChangeTextInRange:replacementString:", .{ range, ns.value })) return;
    tv.getProperty(objc.Object, "textStorage").msgSend(void, "replaceCharactersInRange:withString:", .{ range, ns.value });
    tv.msgSend(void, "didChangeText", .{});
}

/// The status item under `p`, with its rectangle.
fn statusAt(fv: *FileView, b: u.Rect, p: u.Point) ?statusrow.Placed {
    if (fv.text == null or fv.state != .text or p.y < b.h - statusH()) return null;
    var placed: [6]statusrow.Placed = undefined;
    const n = statusPlace(fv, b.w, &placed);
    const k = statusrow.hit(placed[0..n], p.x) orelse return null;
    for (placed[0..n]) |it| if (it.kind == k) return it;
    return null;
}

/// One path row segment: its name, whether it is the file, and where the folder above it and it end in `fv.path`.
const CrumbSeg = struct { x: f64, name: []const u8, is_file: bool, parent_end: usize, seg_end: usize, index: u8 };

fn crumbAt(fv: *const FileView, p: u.Point) ?CrumbSeg {
    if (p.y >= rowH()) return null;
    const row = crumbRow(fv);
    for (0..row.n) |i| {
        const sl = row.slot[i];
        if (!sl.shown or p.x < sl.x or p.x >= sl.x + sl.w) continue;
        return .{ .x = sl.x, .name = row.name[i], .is_file = i + 1 == row.n, .parent_end = row.parent_end[i], .seg_end = row.seg_end[i], .index = @intCast(i) };
    }
    return null;
}

const max_crumbs = 48;

const CrumbRow = struct {
    n: usize = 0,
    name: [max_crumbs][]const u8 = undefined,
    slot: [max_crumbs]crumbs.Slot = undefined,
    parent_end: [max_crumbs]usize = undefined,
    seg_end: [max_crumbs]usize = undefined,
};

fn crumbH() f64 {
    return @round(z(look.font.label) * 1.25) + 2 * z(E.crumb_pad_y);
}

/// The path row's crumbs: names, offsets into `fv.path`, and where `crumbs.place` puts them.
fn crumbRow(fv: *const FileView) CrumbRow {
    var r = CrumbRow{};
    const fs = z(look.font.label);
    const rel = relativePath(fv);
    const root_len = fv.path.len - rel.len;
    var box: [max_crumbs]f64 = undefined;
    var it = std.mem.splitScalar(u8, rel, '/');
    var off: usize = 0;
    while (it.next()) |part| {
        const last = it.peek() == null;
        // Past 48 folders deep the head is dropped: it could not be shown anyway.
        if (r.n == max_crumbs) {
            std.mem.copyForwards([]const u8, r.name[0 .. max_crumbs - 1], r.name[1..max_crumbs]);
            std.mem.copyForwards(usize, r.parent_end[0 .. max_crumbs - 1], r.parent_end[1..max_crumbs]);
            std.mem.copyForwards(usize, r.seg_end[0 .. max_crumbs - 1], r.seg_end[1..max_crumbs]);
            std.mem.copyForwards(f64, box[0 .. max_crumbs - 1], box[1..max_crumbs]);
            r.n -= 1;
        }
        r.name[r.n] = part;
        r.parent_end[r.n] = root_len + off;
        r.seg_end[r.n] = root_len + off + part.len;
        box[r.n] = draw.textWidth(part, fs, if (last) .medium else .regular) + 2 * z(E.crumb_pad_x) + if (last) z(E.crumb_icon) + z(look.space.xs) else 0;
        r.n += 1;
        off += part.len + 1;
    }
    const x0 = z(E.path_inset);
    const limit = if (fv.crumb_limit > 0) fv.crumb_limit else 1e6;
    crumbs.place(&r.slot, box[0..r.n], x0, limit - x0, z(E.crumb_sep), z(E.crumb_min));
    return r;
}

var tip_buf: [512]u8 = undefined;

/// Tooltips of the path row ("Files beside X", "Files in X": the reference design `Crumb.help`) and of the status row.
fn viewTip(view: u.Id, p: u.Point) ?[]const u8 {
    const fv = fvOf(view) orelse return null;
    if (peekTip(fv, view, p)) |t| return t;
    if (hasToggle(fv)) {
        const sw = switchAt(u.obj(view).getProperty(u.Rect, "bounds"), p);
        if (sw != 0) return switchTip(fv, sw);
    }
    if (crumbAt(fv, p)) |c| {
        return std.fmt.bufPrint(&tip_buf, "{s} {s}", .{ if (c.is_file) "Files beside" else "Files in", c.name }) catch null;
    }
    const b = u.obj(view).getProperty(u.Rect, "bounds");
    const it = statusAt(fv, b, p) orelse return null;
    return switch (it.kind) {
        .caret => "Go to Line (\u{2303}G)",
        .indent => "Indentation",
        .eol => "Line endings",
        .language => "Language",
        else => null,
    };
}
