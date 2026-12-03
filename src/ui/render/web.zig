//! Web pages, diagrams and Quick Look. Kore uses a `WKWebView` for exactly two renderers: HTML pages
//! (`WebRenderer`) and Mermaid diagrams (`MermaidRenderer`), and `QLPreviewView` for Office and iWork files
//! (`QuickLookRenderer`). MeowTerm does the same for those three and nothing else.
//! shortcut: a page cannot reach the network because a script at document start adds a Content-Security-Policy,
//! not because of a WebKit content rule list (compiling one needs a block callback); a page that removes the tag
//! can load remote content. Links navigate inside the view.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const fsutil = @import("../../agent/fsutil.zig");
const c = @import("common.zig");

const gpa = std.heap.c_allocator;

fn css(col: @import("../theme.zig").Color, buf: *[7]u8) []const u8 {
    return col.hex(buf);
}

/// What a diagram in a Markdown page tells its page: its height, as the column's width changes it.
pub const BlockCtx = struct {
    ctx: ?*anyopaque,
    on_height: *const fn (?*anyopaque, f64) void,
};

var handler_class: ?objc.Class = null;

fn heightPosted(self: u.Id, _: u.Sel, _: u.Id, message: u.Id) callconv(.c) void {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return;
    const b: *BlockCtx = @ptrCast(@alignCast(p));
    const body = u.obj(message).getProperty(objc.Object, "body");
    b.on_height(b.ctx, body.getProperty(f64, "doubleValue"));
}

/// The page's `webkit.messageHandlers.mt`: it hands a block's height to `b`.
fn heightHandler(b: *BlockCtx) objc.Object {
    if (handler_class == null) handler_class = u.defineClass("NSObject", "MTDiagramHeight", "mt_ptr", .{
        .{ "userContentController:didReceiveScriptMessage:", heightPosted },
    }, "WKScriptMessageHandler");
    const h = handler_class.?.msgSend(objc.Object, "new", .{});
    h.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(b))));
    return h;
}

/// Lets a diagram's web view go: the page stops, its message handler is dropped (the controller keeps it alive).
pub fn release(view: objc.Object) void {
    const ucc = view.getProperty(objc.Object, "configuration").getProperty(objc.Object, "userContentController");
    ucc.msgSend(void, "removeAllScriptMessageHandlers", .{});
    view.msgSend(void, "stopLoading", .{});
}

fn newWebView(script: ?[]const u8, block: ?*BlockCtx) objc.Object {
    const cfg = objc.getClass("WKWebViewConfiguration").?.msgSend(objc.Object, "new", .{});
    // A private store: nothing the page keeps outlives the tab.
    cfg.msgSend(void, "setWebsiteDataStore:", .{objc.getClass("WKWebsiteDataStore").?.msgSend(objc.Object, "nonPersistentDataStore", .{}).value});
    if (script) |src| {
        const us = objc.getClass("WKUserScript").?.msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithSource:injectionTime:forMainFrameOnly:", .{ u.strn(src).value, @as(i64, 0), true });
        cfg.getProperty(objc.Object, "userContentController").msgSend(void, "addUserScript:", .{us.value});
    }
    if (block) |b| cfg.getProperty(objc.Object, "userContentController").msgSend(void, "addScriptMessageHandler:name:", .{ heightHandler(b).value, u.str("mt").value });
    const wv = objc.getClass("WKWebView").?.msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:configuration:", .{ u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }, cfg.value });
    wv.msgSend(void, "setValue:forKey:", .{ u.cls("NSNumber").msgSend(u.Id, "numberWithBool:", .{false}), u.str("drawsBackground").value });
    wv.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    return wv;
}

/// An HTML file: the page keeps its own colours and may read files in `folder`.
pub fn buildHtml(path: []const u8, folder: []const u8) ?objc.Object {
    if (objc.getClass("WKWebView") == null) return null;
    // Remote content is refused: a policy goes in before the page's own head.
    const guard =
        "(() => { const m = document.createElement('meta'); m.httpEquiv = 'Content-Security-Policy';" ++
        " m.content = \"default-src file: data: blob: 'unsafe-inline' 'unsafe-eval'\";" ++
        " (document.head || document.documentElement).prepend(m); })();";
    const wv = newWebView(guard, null);
    const file_url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(path).value});
    const dir_url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:isDirectory:", .{ u.strn(folder).value, true });
    _ = wv.msgSend(u.Id, "loadFileURL:allowingReadAccessToURL:", .{ file_url.value, dir_url.value });
    return wv;
}

fn jsString(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    try out.print(a, "{f}", .{std.json.fmt(s, .{})});
}

/// A Mermaid diagram on a page of its own: mermaid.js (in the app's resources) draws it in a page that loads nothing.
pub fn buildMermaid(source: []const u8) ?objc.Object {
    return mermaid(source, null);
}

/// A diagram in a Markdown file (Kore `DiagramPage(block: true)`): no padding at the sides, no zoom, and the page's
/// height is posted to `b` as the column's width changes it.
pub fn buildMermaidBlock(source: []const u8, b: *BlockCtx) ?objc.Object {
    return mermaid(source, b);
}

fn rgba(col: @import("../theme.zig").Color, alpha: f64, buf: *[40]u8) []const u8 {
    const ch = struct {
        fn f(v: f64) u8 {
            return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
        }
    }.f;
    return std.fmt.bufPrint(buf, "rgba({d}, {d}, {d}, {d:.3})", .{ ch(col.r), ch(col.g), ch(col.b), alpha }) catch "transparent";
}

fn mermaid(source: []const u8, block: ?*BlockCtx) ?objc.Object {
    if (objc.getClass("WKWebView") == null) return null;
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{});
    const rp = bundle.msgSend(u.Id, "pathForResource:ofType:", .{ u.str("mermaid.min").value, u.str("js").value });
    if (rp == null) return null;
    const rz = gpa.dupeSentinel(u8, u.utf8(u.obj(rp)), 0) catch return null;
    defer gpa.free(rz);
    const lib = fsutil.readFile(gpa, rz, 16 << 20) orelse return null;
    defer gpa.free(lib);
    const p = c.pal();
    var b1: [7]u8 = undefined;
    var b2: [7]u8 = undefined;
    var b3: [7]u8 = undefined;
    var b4: [7]u8 = undefined;
    const bg = css(p.background, &b1);
    const text = css(p.text, &b2);
    const node = css(p.surface, &b3);
    const line = css(p.secondary, &b4);
    var script: std.ArrayList(u8) = .empty;
    defer script.deinit(gpa);
    script.appendSlice(gpa, lib) catch return null;
    script.appendSlice(gpa, "\n") catch return null;
    script.appendSlice(gpa, draw_js) catch return null;
    // Mermaid's base theme in the window's colours; nothing a diagram can run (`securityLevel: strict`).
    script.print(gpa,
        \\
        \\const MT_CONFIG = {{ startOnLoad: false, securityLevel: "strict", suppressErrorRendering: true, theme: "base", darkMode: {s},
        \\  fontFamily: "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif",
        \\  themeVariables: {{ background: "{s}", mainBkg: "{s}", primaryColor: "{s}", primaryBorderColor: "{s}", primaryTextColor: "{s}",
        \\    secondaryColor: "{s}", secondaryBorderColor: "{s}", secondaryTextColor: "{s}", tertiaryColor: "{s}", lineColor: "{s}",
        \\    textColor: "{s}", titleColor: "{s}", clusterBkg: "{s}", clusterBorder: "{s}", edgeLabelBackground: "{s}",
        \\    noteBkgColor: "{s}", noteTextColor: "{s}", actorBkg: "{s}", actorBorder: "{s}", actorTextColor: "{s}", actorLineColor: "{s}",
        \\    signalColor: "{s}", signalTextColor: "{s}" }} }};
        \\const MT_SOURCE =
    , .{ if (p.is_light) "false" else "true", bg, node, node, line, text, node, line, text, node, line, text, text, node, line, bg, node, text, node, line, text, line, text, text }) catch return null;
    jsString(gpa, &script, source) catch return null;
    script.appendSlice(gpa, ";\naddEventListener('DOMContentLoaded', () => window.mtDraw(MT_SOURCE, MT_CONFIG));\n") catch return null;
    if (block != null) script.appendSlice(gpa, height_js) catch return null;
    const wv = newWebView(script.items, block);
    var warn_line: [40]u8 = undefined;
    var wb: [7]u8 = undefined;
    var tb: [7]u8 = undefined;
    const warn = css(p.warning, &wb);
    const warn_wash = rgba(p.warning, 0.1, &warn_line);
    const tert = css(p.tertiary, &tb);
    const margin: f64 = if (block != null) 8 else 24;
    var page: std.ArrayList(u8) = .empty;
    defer page.deinit(gpa);
    page.print(gpa,
        \\<!doctype html><html class="{s}"><head><meta charset="utf-8">
        \\<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">
        \\<style>
        \\html, body {{ margin: 0; background: transparent; }}
        \\body {{ box-sizing: border-box; min-height: 100vh; padding: {d}px; display: flex; flex-direction: column; color: {s};
        \\  font: {d}px -apple-system, BlinkMacSystemFont, sans-serif; -webkit-user-select: none; cursor: default; }}
        \\.block body {{ min-height: 0; padding: {d}px 0; }}
        \\#diagram {{ margin: auto; width: 100%; display: flex; justify-content: center; }}
        \\#diagram svg {{ max-width: 100%; height: auto; }}
        \\#error, #source {{ display: none; }}
        \\.failed #diagram {{ display: none; }}
        \\.failed #error {{ display: flex; align-items: center; gap: 8px; white-space: nowrap; }}
        \\.failed #source {{ display: block; }}
        \\#error .point {{ flex: none; width: 6px; height: 6px; border-radius: 3px; background: {s}; }}
        \\#error .reason {{ overflow: hidden; text-overflow: ellipsis; }}
        \\#source {{ margin: 12px 0 0; font: {d}px Menlo, monospace; color: {s}; white-space: pre; overflow-x: auto; -webkit-user-select: text; cursor: text; }}
        \\#source .line {{ display: block; padding-right: 8px; }}
        \\#source .bad {{ background: {s}; color: {s}; }}
        \\#source .n {{ display: inline-block; min-width: 3ch; padding-right: 2ch; text-align: right; color: {s}; -webkit-user-select: none; }}
        \\</style></head><body>
        \\<div id="error"><span class="point"></span><span class="reason"></span></div><pre id="source"></pre>
        \\<div id="diagram"></div></body></html>
    , .{ if (block != null) "block" else "file", margin, text, c.z(12), margin, warn, c.z(12), line, warn_wash, text, tert }) catch return null;
    _ = wv.msgSend(u.Id, "loadHTMLString:baseURL:", .{ u.strn(page.items).value, @as(?*anyopaque, null) });
    return wv;
}

/// A block posts its height as the column's width changes it (Kore's `ResizeObserver` in `koreDraw`'s script).
const height_js =
    \\addEventListener('DOMContentLoaded', () => {
    \\  let last = 0;
    \\  new ResizeObserver(() => {
    \\    const h = Math.ceil(document.body.getBoundingClientRect().height);
    \\    if (h !== last) { last = h; webkit.messageHandlers.mt.postMessage(h); }
    \\  }).observe(document.body);
    \\});
;

/// `mtDraw(source, config)`: draws the diagram, or the reason it cannot be and the source with its lines numbered and
/// the bad one lit (Kore's `koreDraw`).
const draw_js =
    \\(() => {
    \\  let count = 0;
    \\  const reasonOf = e => {
    \\    const lines = String((e && e.message) || e || 'The diagram could not be read.').split('\n').map(l => l.trim()).filter(Boolean);
    \\    const last = lines[lines.length - 1] || '';
    \\    let reason = lines[0] || '';
    \\    if (lines.length > 1 && /^(Expecting|Unexpected|Unrecognized)/.test(last)) reason = reason.replace(/:$/, '') + ': ' + last;
    \\    // The parser's whole list of what it expected, cut to its first few.
    \\    const m = /^(.*Expecting )(.+), got (.+)$/.exec(reason), expected = m ? m[2].split(/,\s*/) : [];
    \\    if (expected.length > 3) reason = m[1] + expected.slice(0, 3).join(', ') + ', \u2026, got ' + m[3];
    \\    return reason || 'The diagram could not be read.';
    \\  };
    \\  const lineOf = (e, reason) => {
    \\    const first = e && e.hash && e.hash.loc && e.hash.loc.first_line;
    \\    if (first) return first;
    \\    const m = /line (\d+)/i.exec(reason) || /at (\d+):\d+/.exec(reason);
    \\    return m ? Number(m[1]) : 0;
    \\  };
    \\  window.mtDraw = async (source, config) => {
    \\    const root = document.documentElement, diagram = document.getElementById('diagram');
    \\    const id = 'mt-diagram-' + (++count);
    \\    mermaid.initialize(config);
    \\    try {
    \\      const { svg } = await mermaid.render(id, source);
    \\      diagram.innerHTML = svg;
    \\      root.classList.remove('failed');
    \\    } catch (e) {
    \\      document.getElementById('d' + id)?.remove();
    \\      const reason = reasonOf(e), bad = lineOf(e, reason);
    \\      document.querySelector('#error .reason').textContent = reason;
    \\      const pre = document.getElementById('source');
    \\      pre.replaceChildren(...source.replace(/\n$/, '').split('\n').map((text, i) => {
    \\        const line = document.createElement('span'), n = document.createElement('span');
    \\        line.className = i + 1 === bad ? 'line bad' : 'line';
    \\        n.className = 'n';
    \\        n.textContent = String(i + 1);
    \\        line.append(n, text);
    \\        return line;
    \\      }));
    \\      diagram.replaceChildren();
    \\      root.classList.add('failed');
    \\    }
    \\  };
    \\})();
;

/// An SVG as an image on a page of its own, fitted to the pane up or down: vectors stay vectors at every zoom (pinch),
/// and SMIL or CSS animation plays. The page runs no script (an SVG shown as an image runs none of its own) and loads
/// nothing but its own bytes (Kore `VectorPage`).
pub fn buildSvg(source: []const u8) ?objc.Object {
    if (objc.getClass("WKWebView") == null) return null;
    const enc = std.base64.standard.Encoder;
    const b64 = gpa.alloc(u8, enc.calcSize(source.len)) catch return null;
    defer gpa.free(b64);
    _ = enc.encode(b64, source);
    var page: std.ArrayList(u8) = .empty;
    defer page.deinit(gpa);
    page.print(gpa,
        \\<!doctype html><html><head><meta charset="utf-8">
        \\<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        \\<style>html, body {{ margin: 0; height: 100%; background: transparent; overflow: hidden; }}
        \\body {{ display: flex; align-items: center; justify-content: center; }}
        \\img {{ width: calc(100% - 48px); height: calc(100% - 48px); object-fit: contain; }}</style></head>
        \\<body><img src="data:image/svg+xml;base64,{s}"></body></html>
    , .{b64}) catch return null;
    const wv = newWebView(null, null);
    wv.msgSend(void, "setAllowsMagnification:", .{true});
    _ = wv.msgSend(u.Id, "loadHTMLString:baseURL:", .{ u.strn(page.items).value, @as(?*anyopaque, null) });
    return wv;
}

/// Office and iWork files through Quick Look, out of process.
pub fn buildQuickLook(path: []const u8) ?objc.Object {
    const cls = objc.getClass("QLPreviewView") orelse return null;
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:style:", .{ u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }, @as(u64, 0) });
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(path).value});
    view.msgSend(void, "setPreviewItem:", .{url.value});
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    return view;
}
