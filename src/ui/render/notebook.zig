//! A notebook, rendered (Kore `NotebookRenderer`): cells in the reading column; a Markdown cell as Markdown, a code
//! cell under its `[n]` mark in the editor's colours, and its outputs: text, an image (png, jpeg or gif, fitted to the
//! column and never scaled up) and an error (its name in the danger colour, its message, its traceback without
//! terminal colours). A cell's code and outputs sit right of a 36 point gutter.
//! shortcut: the notebook is laid out whole (Kore lays cells out as they scroll in); the render limit (5 MB) keeps
//! that small, but a notebook with megabytes of images is shown as the editor's too-large state.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const nb = @import("../../model/notebook.zig");
const mdrender = @import("../../model/mdrender.zig");
const syntax = @import("../../model/syntax.zig");
const theme = @import("../theme.zig");
const c = @import("common.zig");
const markdown = @import("markdown.zig");

const gpa = std.heap.c_allocator;
/// Kore `Size.notebookGutter`.
const gutter: f64 = 36;
/// Kore `Layout.Renderer.cellGap` and `outputGap`.
const cell_gap: f64 = 12;
const output_gap: f64 = 6;

fn languageOf(name: []const u8) syntax.Language {
    for (syntax.languages) |l| if (std.ascii.eqlIgnoreCase(l.id, name) or std.ascii.eqlIgnoreCase(l.name, name)) return l;
    return syntax.plain_text;
}

fn kindColor(k: syntax.Kind, p: theme.Palette) theme.Color {
    return switch (k) {
        .keyword, .attribute, .constant => p.keyword,
        .link => p.accent,
        .type => p.type_,
        .string => p.string,
        .number => p.number,
        .comment => p.comment,
        .punctuation => p.secondary,
        .function, .property => p.text,
    };
}

/// A cell's source in the editor's colours, as one code well right of the gutter (Kore `CodeWell`): each line is a
/// paragraph of the well, the label before the first line sits at the well's top inset. `label` is what the first
/// line's paragraph starts with, `first_label` its style (the paragraph takes its style from its first character).
fn appendCode(ms: objc.Object, src: []const u8, lang: *const syntax.Language, mono: objc.Object, p: theme.Palette, label: []const u8, label_font: objc.Object) void {
    var it = std.mem.splitScalar(u8, src, '\n');
    var state: syntax.State = .normal;
    var first = true;
    const id = markdown.nextWellId();
    const base = c.Style{ .font = mono, .color = p.text, .first_indent = c.z(gutter), .head_indent = c.z(gutter) };
    const inset = c.z(look.code_block.inset);
    while (it.next()) |line| {
        const last = it.peek() == null;
        const st = markdown.wellStyle(base, id, first, last, c.z(output_gap));
        if (first) {
            // The label shares the first paragraph: it starts at the left edge, the code at the tab (the well's text).
            var ls = st;
            ls.font = label_font;
            ls.color = p.tertiary;
            ls.first_indent = 0;
            ls.well = null;
            ls.tab = c.z(gutter) + inset;
            c.append(ms, label, ls);
        }
        first = false;
        var toks: std.ArrayList(syntax.Token) = .empty;
        defer toks.deinit(gpa);
        state = syntax.scan(gpa, lang, line, state, &toks) catch state;
        var pos: usize = 0;
        for (toks.items) |t| {
            if (t.start < pos or t.end > line.len) continue;
            if (t.start > pos) c.append(ms, line[pos..t.start], st);
            var ts = st;
            ts.color = kindColor(t.kind, p);
            c.append(ms, line[t.start..t.end], ts);
            pos = t.end;
        }
        if (pos < line.len) c.append(ms, line[pos..], st);
        c.append(ms, "\n", st);
    }
}

fn appendOutput(page: *markdown.Page, ms: objc.Object, o: nb.Output, mono: objc.Object, p: theme.Palette) void {
    const st = c.Style{ .font = mono, .color = p.secondary, .first_indent = c.z(gutter), .head_indent = c.z(gutter), .after = c.z(output_gap) };
    switch (o) {
        .text => |t| {
            c.append(ms, t, st);
            c.append(ms, "\n", st);
        },
        .image => |b64| {
            const data = u.cls("NSData").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithBase64EncodedString:options:", .{ u.strn(b64).value, @as(u64, 1) });
            if (data == null) return;
            const img = u.cls("NSImage").msgSend(objc.Object, "alloc", .{}).msgSend(u.Id, "initWithData:", .{data});
            if (img == null or u.obj(img).getProperty(u.Size, "size").w <= 0) return;
            const was = page.indent;
            page.indent = c.z(gutter);
            markdown.appendImage(page, ms, u.obj(img), 10);
            page.indent = was;
        },
        .err => |e| {
            var head = st;
            head.color = p.danger;
            head.after = 0;
            c.append(ms, e.name, head);
            var msg = st;
            msg.after = if (e.traceback.len > 0) 0 else st.after;
            if (e.message.len > 0) {
                var mb: [1024]u8 = undefined;
                c.append(ms, std.fmt.bufPrint(&mb, ": {s}", .{e.message}) catch ": ", msg);
            }
            c.append(ms, "\n", msg);
            if (e.traceback.len > 0) {
                c.append(ms, e.traceback, st);
                c.append(ms, "\n", st);
            }
        },
    }
}

/// The view of a notebook with its page (freed by `markdown.free`), or null when the file is not one.
pub fn build(bytes: []const u8, path: []const u8, folder: []const u8) ?struct { view: objc.Object, ctx: *markdown.Page } {
    var book = nb.parse(gpa, bytes) catch return null;
    defer book.deinit();
    const page = markdown.newPage(std.fs.path.dirname(path) orelse "/", folder) orelse return null;
    const p = c.pal();
    const ms = c.newString();
    const mono = c.monoFont(c.z(look.editor.font_size), false);
    const small = c.monoFont(c.z(look.editor.font_size - 1), false);
    const lang = languageOf(book.language);
    for (book.cells) |cell| {
        switch (cell.kind) {
            .markdown => {
                var doc = mdrender.parse(gpa, cell.source) catch continue;
                defer doc.deinit();
                page.indent = c.z(gutter);
                markdown.appendDoc(page, ms, doc);
                page.indent = 0;
            },
            .code => {
                var lb: [32]u8 = undefined;
                const label = if (cell.execution > 0) std.fmt.bufPrint(&lb, "[{d}]\t", .{cell.execution}) catch "[ ]\t" else "[ ]\t";
                appendCode(ms, std.mem.trimEnd(u8, cell.source, "\n"), &lang, mono, p, label, small);
                for (cell.outputs) |o| appendOutput(page, ms, o, mono, p);
            },
            .raw => {
                markdown.appendWell(ms, std.mem.trimEnd(u8, cell.source, "\n"), .{ .font = mono, .color = p.text, .first_indent = c.z(gutter), .head_indent = c.z(gutter) }, c.z(output_gap));
            },
        }
        // The gap before the next cell.
        c.append(ms, "\u{200B}\n", .{ .font = c.sysFont(c.z(2), false, false), .color = p.text, .after = c.z(cell_gap - output_gap) });
    }
    return .{ .view = markdown.finish(page, ms), .ctx = page };
}

/// "12 cells · Python".
pub fn facts(bytes: []const u8, buf: []u8) []const u8 {
    var book = nb.parse(gpa, bytes) catch return "";
    defer book.deinit();
    const n = book.cells.len;
    return std.fmt.bufPrint(buf, "{d} {s} \u{00B7} {s}", .{ n, if (n == 1) "cell" else "cells", languageOf(book.language).name }) catch "";
}
