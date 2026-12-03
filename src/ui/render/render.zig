//! The renderers' entry: which view a file gets (Kore `Renderers`, `RendererHost`), built from the text read.
//! One file per renderer in this folder: markdown, delimited, jsontree, notebook and web (the HTML, Mermaid and
//! Quick Look views, the three that Kore draws with WebKit and Quick Look); image, pdf and media are in their files.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const renderkind = @import("../../model/renderkind.zig");
const markdown = @import("markdown.zig");
const delimited = @import("delimited.zig");
const jsontree = @import("jsontree.zig");
const notebook = @import("notebook.zig");
const web = @import("web.zig");

pub const Built = struct {
    view: objc.Object,
    /// What to free when the view goes (`free`), and the status row's facts.
    ctx: ?*anyopaque = null,
    free: ?*const fn (?*anyopaque) void = null,
    facts: [96]u8 = undefined,
    facts_len: usize = 0,
};

fn withFacts(b: Built, text: []const u8) Built {
    var out = b;
    const n = @min(text.len, out.facts.len);
    @memcpy(out.facts[0..n], text[0..n]);
    out.facts_len = n;
    return out;
}

/// The view for a file of `kind`. `text` is the file's text (empty for Quick Look); null falls back to the editor.
pub fn build(kind: renderkind.Kind, path: []const u8, folder: []const u8, text: []const u8) ?Built {
    var fb: [96]u8 = undefined;
    switch (kind) {
        .markdown => {
            const r = markdown.build(text, path, folder) orelse return null;
            return withFacts(.{ .view = r.view, .ctx = r.ctx, .free = markdown.free }, "Markdown");
        },
        .delimited => {
            const r = delimited.build(text, std.fs.path.basename(path)) orelse return null;
            return withFacts(.{ .view = r.view, .ctx = r.ctx, .free = delimited.free }, delimited.facts(r.ctx, &fb));
        },
        .json => {
            const r = jsontree.build(text, renderkind.jsonLines(path)) orelse return null;
            return withFacts(.{ .view = r.view, .ctx = r.ctx, .free = jsontree.free }, jsontree.facts(r.ctx, &fb));
        },
        .notebook => {
            const r = notebook.build(text, path, folder) orelse return null;
            return withFacts(.{ .view = r.view, .ctx = r.ctx, .free = markdown.free }, notebook.facts(text, &fb));
        },
        .mermaid => {
            const v = web.buildMermaid(text) orelse return null;
            return withFacts(.{ .view = v }, "Mermaid diagram");
        },
        .html => {
            const v = web.buildHtml(path, folder) orelse return null;
            return withFacts(.{ .view = v }, "Web page");
        },
        .svg => {
            const v = web.buildSvg(text) orelse return null;
            const sz = renderkind.svgSize(text[0..@min(text.len, 4096)]);
            const fact = if (sz) |s| std.fmt.bufPrint(&fb, "{d:.0} \u{00D7} {d:.0}", .{ s.w, s.h }) catch "SVG" else "SVG";
            return withFacts(.{ .view = v }, fact);
        },
        .quicklook => {
            const v = web.buildQuickLook(path) orelse return null;
            return withFacts(.{ .view = v }, "Quick Look");
        },
    }
}
