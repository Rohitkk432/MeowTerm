//! claude.ai artifacts. A WebKit window (the system's WKWebView, no bundled browser) signs the user in to claude.ai;
//! the session lives in the web view's own data store and MeowTerm's code never reads cookies or tokens. A sync runs a
//! small script inside that page. Main route: the account's artifact list (what claude.ai's Artifacts page shows),
//! compared with a stored fingerprint per artifact (`meta~hash`: updated-at and version count when the list gives them,
//! plus a hash of the latest content); only new or changed artifacts are downloaded. Fallback route, when the list is
//! empty or unreadable: the conversation list, reading the changed conversations (`artifacts` tool calls, versions in
//! order). Each artifact is written to `<support>/artifact-claudeweb/<key>/` (read by model/artscan.zig
//! `scanClaudeWeb`). An artifact gone from claude.ai is deleted here too, after one confirmation. A failed, partial or
//! empty sync deletes nothing. A check runs every 5 minutes in the background while signed in (`tick`), and once when
//! the Artifacts page opens; the Sync button is a full resync.
//! shortcut: these claude.ai endpoints are undocumented and may change; the script reports an error and the sync stops.
//! A page hook (`net_hook`) records the structure (never values) of the page's own /api/ answers into the diag file and
//! log, so one real sync shows the real list and content endpoints.
//! Only the first 150 changed artifacts and 300 changed conversations are read per run (the rest on the next one).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const art = @import("../model/artifacts.zig");
const artscan = @import("../model/artscan.zig");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");
const session_files = @import("../agent/session_files.zig");
const overlay = @import("overlay.zig");
const window = @import("window.zig");
const applog = @import("../app/log.zig");
const runtime = @import("../ghostty/runtime.zig");
const build_options = @import("build_options");

const gpa = std.heap.c_allocator;

/// Called with a status line, and true when the sync has ended (the caller rescans the library).
pub var notify: ?*const fn (text: []const u8, finished: bool) void = null;

/// Where the page script runs. claude.ai, except in a test-mode check (`testSync`), which points it at a local mock site.
var site_host: []const u8 = "claude.ai";
var site_base: []const u8 = "https://claude.ai";
var site_buf: [100]u8 = undefined;
/// Milliseconds before a sync that got no answer is ended. Changed only by `testSync`.
var sync_timeout_ms: u64 = 180_000;
var sync_started_ms: u64 = 0;
var last_msg_ms: u64 = 0;

fn siteUrl(buf: []u8, path: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ site_base, path }) catch site_base;
}

var wv: ?objc.Object = null;
var win: ?objc.Object = null;
var handler_class: ?objc.Class = null;
pub var busy = false;
var retried = false;
/// null: not known yet. Set by the session probe (a page script asks claude.ai for the account's organizations).
pub var signed_in: ?bool = null;
/// Seconds since the epoch of the last finished sync, 0 when none ran in this launch.
pub var last_sync: i64 = 0;
const Phase = enum { list, a, probe };
var phase: Phase = .list;
var gen: usize = 0;
var diag_a: std.ArrayList(u8) = .empty;
var stat_a: [120]u8 = undefined;
pub var redraw: ?*const fn () void = null;
var stat_a_len: usize = 0;

// State kept between syncs: which conversation version was read, and whether the user agreed to mirrored deletions.
var convs: std.StringHashMapUnmanaged([]u8) = .empty;
var mirror_ok = false;
var state_loaded = false;
/// Per artifact id: `meta~hash` of what was last stored (see `compareFp`). The list endpoint found last time, with the
/// organization id replaced by `{org}`, so a background check does not need the Artifacts page.
var fps: std.StringHashMapUnmanaged([]u8) = .empty;
var list_path_buf: [200]u8 = undefined;
var list_path_len: usize = 0;
var list_ct_buf: [200]u8 = undefined;
var list_ct_len: usize = 0;

const claudefp = @import("../model/claudefp.zig");

// What the running sync has seen.
var refreshed_convs: std.StringHashMapUnmanaged(void) = .empty;
var refreshed_keys: std.StringHashMapUnmanaged(void) = .empty;
var gone_keys: std.ArrayList([]u8) = .empty;
var wrote: usize = 0;

const Ver = struct { at: ?[]const u8 = null, content: []const u8 = "" };
const ArtMsg = struct { id: []const u8, title: ?[]const u8 = null, type: ?[]const u8 = null, language: ?[]const u8 = null, versions: []const Ver = &.{} };
const Listed = struct { uuid: []const u8, updated_at: ?[]const u8 = null, conv: ?[]const u8 = null, title: ?[]const u8 = null };
const Msg = struct {
    kind: []const u8,
    msg: []const u8 = "",
    uuid: []const u8 = "",
    updated_at: ?[]const u8 = null,
    title: ?[]const u8 = null,
    artifacts: []const ArtMsg = &.{},
    listed: []const Listed = &.{},
    failed: []const []const u8 = &.{},
    org_status: i64 = 0,
    list_status: i64 = 0,
    nconv: i64 = 0,
    nread: i64 = 0,
    nart: i64 = 0,
    err: []const u8 = "",
    diag: []const u8 = "",
    item: ?LItem = null,
    complete: bool = false,
    path: []const u8 = "",
    pages: i64 = 0,
    count: i64 = -1,
    nitems: i64 = 0,
    failnote: []const u8 = "",
    ct: []const u8 = "",
    idle: i64 = 0,
    pending: i64 = 0,
    fr: bool = false,
};
/// One artifact read through the list route: `meta` is the list's updated-at and version count (`updated,count`, or empty).
const LItem = struct { ft: ?[]const u8 = null, fm: []const u8 = "", id: []const u8, title: ?[]const u8 = null, href: ?[]const u8 = null, type: ?[]const u8 = null, language: ?[]const u8 = null, meta: []const u8 = "", conv: ?[]const u8 = null, versions: []const Ver = &.{} };

fn say(comptime fmt: []const u8, args: anytype, finished: bool) void {
    var b: [158]u8 = undefined;
    const t = std.fmt.bufPrint(&b, fmt, args) catch "claude.ai sync";
    applog.info("claudeweb", "status{s}: {s}", .{ if (finished) " (final)" else "", t });
    if (notify) |f| f(t, finished);
}

// The web view and its window

fn received(_: u.Id, _: u.Sel, _: u.Id, message: u.Id) callconv(.c) void {
    const body = u.obj(message).getProperty(objc.Object, "body");
    if (body.value == null) return applog.warn("claudeweb", "script message with no body", .{});
    handle(u.utf8(body));
}

// Navigation events (what the hidden page is doing). Only host and path are logged, never a query.
fn pageUrl(v: u.Id, buf: []u8) []const u8 {
    const url = u.obj(v).getProperty(objc.Object, "URL");
    if (url.value == null) return "-";
    const abs = url.getProperty(objc.Object, "absoluteString");
    if (abs.value == null) return "-";
    return applog.hostPath(buf, u.utf8(abs));
}

fn navStart(_: u.Id, _: u.Sel, v: u.Id, _: u.Id) callconv(.c) void {
    var b: [300]u8 = undefined;
    applog.info("claudeweb", "page load start: {s}", .{pageUrl(v, &b)});
}

fn navDone(_: u.Id, _: u.Sel, v: u.Id, _: u.Id) callconv(.c) void {
    var b: [300]u8 = undefined;
    applog.info("claudeweb", "page load finished: {s}", .{pageUrl(v, &b)});
    if (busy and await_load) u.onMainAfter(800, @ptrFromInt(gen), runAfterLoad);
    if (nav_active and nav_state == 0) nav_state = 1; // the frame script posts the document by itself
}

fn navFailed(_: u.Id, _: u.Sel, v: u.Id, _: u.Id, e: u.Id) callconv(.c) void {
    var b: [300]u8 = undefined;
    const code: i64 = if (e != null) u.obj(e).msgSend(i64, "code", .{}) else 0;
    applog.warn("claudeweb", "page load failed: {s} (NSError code {d})", .{ pageUrl(v, &b), code });
    if (busy and await_load and code != -999) {
        await_load = false;
        fail("Could not load claude.ai (network error {d}).", .{code});
    }
}

fn navTerminated(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    applog.err("claudeweb", "web content process terminated", .{});
}

// evaluateJavaScript completion: a script error (syntax, thrown before the first post) shows up here, nowhere else.
const EvalFn = fn (*anyopaque, u.Id, u.Id) callconv(.c) void;
const EvalDesc = extern struct { reserved: c_ulong = 0, size: c_ulong };
const EvalBlock = extern struct { isa: *const anyopaque, flags: c_int, reserved: c_int = 0, invoke: *const EvalFn, desc: *const EvalDesc };
extern var _NSConcreteGlobalBlock: anyopaque;
const eval_desc: EvalDesc = .{ .size = @sizeOf(EvalBlock) };
var eval_block: EvalBlock = undefined;

fn evalDone(_: *anyopaque, _: u.Id, e: u.Id) callconv(.c) void {
    if (e == null) return applog.debug("claudeweb", "script evaluation returned", .{});
    const err = u.obj(e);
    // Code 5 (WKErrorJavaScriptResultTypeIsUnsupported) is the normal answer: the script returns a Promise.
    if (err.msgSend(i64, "code", .{}) == 5) return applog.debug("claudeweb", "script started (returned a promise)", .{});
    var detail: []const u8 = "";
    const info = err.getProperty(objc.Object, "userInfo");
    if (info.value != null) {
        const m = info.msgSend(objc.Object, "objectForKey:", .{u.str("WKJavaScriptExceptionMessage").value});
        if (m.value != null) detail = u.utf8(m);
    }
    applog.err("claudeweb", "script error (NSError code {d}): {s}", .{ err.msgSend(i64, "code", .{}), detail[0..@min(detail.len, 200)] });
}

fn ensureView() ?objc.Object {
    if (wv) |v| return v;
    if (objc.getClass("WKWebView") == null) return null;
    if (handler_class == null) handler_class = u.defineClass("NSObject", "MTClaudeWeb", null, .{
        .{ "userContentController:didReceiveScriptMessage:", received },
        .{ "windowWillClose:", windowClosed },
        .{ "webView:didStartProvisionalNavigation:", navStart },
        .{ "webView:didFinishNavigation:", navDone },
        .{ "webView:didFailNavigation:withError:", navFailed },
        .{ "webView:didFailProvisionalNavigation:withError:", navFailed },
        .{ "webViewWebContentProcessDidTerminate:", navTerminated },
    }, "WKScriptMessageHandler");
    const cfg = objc.getClass("WKWebViewConfiguration").?.msgSend(objc.Object, "new", .{});
    // The default store is persistent: the sign-in stays between launches, inside WebKit.
    // Test mode: an in-memory store, so the test build never shares or keeps the real claude.ai session.
    cfg.msgSend(void, "setWebsiteDataStore:", .{objc.getClass("WKWebsiteDataStore").?.msgSend(objc.Object, if (u.test_mode) "nonPersistentDataStore" else "defaultDataStore", .{}).value});
    const h = handler_class.?.msgSend(objc.Object, "new", .{});
    cfg.getProperty(objc.Object, "userContentController").msgSend(void, "addScriptMessageHandler:name:", .{ h.value, u.str("mt").value });
    // Records the shape of the page's own /api/ answers (see `net_hook`), from the start of every page.
    if (objc.getClass("WKUserScript")) |us_cls| {
        const us = us_cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithSource:injectionTime:forMainFrameOnly:", .{ u.strn(net_hook).value, @as(i64, 0), true });
        cfg.getProperty(objc.Object, "userContentController").msgSend(void, "addUserScript:", .{us.value});
        const fs = us_cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithSource:injectionTime:forMainFrameOnly:", .{ u.strn(frame_js).value, @as(i64, 1), false });
        cfg.getProperty(objc.Object, "userContentController").msgSend(void, "addUserScript:", .{fs.value});
    }
    const frame = u.Rect{ .x = 0, .y = 0, .w = 520, .h = 720 };
    const v = objc.getClass("WKWebView").?.msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithFrame:configuration:", .{ frame, cfg.value });
    v.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    v.msgSend(void, "setNavigationDelegate:", .{h.value});
    const w = u.cls("NSWindow").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 | 2 | 4 | 8), @as(u64, 2), false });
    w.msgSend(void, "setTitle:", .{u.str("Sign in to claude.ai").value});
    w.msgSend(void, "setReleasedWhenClosed:", .{false});
    w.msgSend(void, "setContentView:", .{v.value});
    w.msgSend(void, "center", .{});
    // Closing the sign-in window starts a sync by itself.
    u.cls("NSNotificationCenter").msgSend(objc.Object, "defaultCenter", .{})
        .msgSend(void, "addObserver:selector:name:object:", .{ h.value, objc.sel("windowWillClose:").value, u.str("NSWindowWillCloseNotification").value, w.value });
    wv = v;
    win = w;
    applog.info("claudeweb", "view created (window not shown, persistent data store)", .{});
    return v;
}

fn load(v: objc.Object, url: []const u8) void {
    var lb: [300]u8 = undefined;
    applog.info("claudeweb", "load requested: {s}", .{applog.hostPath(&lb, url)});
    const nsurl = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.strn(url).value});
    const req = u.cls("NSURLRequest").msgSend(objc.Object, "requestWithURL:", .{nsurl.value});
    _ = v.msgSend(objc.Object, "loadRequest:", .{req.value});
}

/// Opens the sign-in window on claude.ai. Close it when signed in, then use Sync.
pub fn signIn() void {
    if (u.test_mode) return;
    const v = ensureView() orelse return;
    const url = v.getProperty(objc.Object, "URL");
    var ub: [120]u8 = undefined;
    applog.info("claudeweb", "sign-in window opened", .{});
    if (url.value == null) load(v, siteUrl(&ub, "/login"));
    u.activate();
    win.?.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
}

// State file

fn statePath(buf: []u8) ?[:0]const u8 {
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return null;
    return fsutil.pathZ(buf, "{s}/claudeweb-state.json", .{sd});
}

fn okChars(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == ':' or c == '.' or c == '+' or c == '_')) return false;
    return true;
}

fn setConv(uuid: []const u8, updated: []const u8) void {
    if (!okChars(uuid) or !okChars(updated)) return;
    const val = gpa.dupe(u8, updated) catch return;
    if (convs.getPtr(uuid)) |p| {
        gpa.free(p.*);
        p.* = val;
        return;
    }
    const key = gpa.dupe(u8, uuid) catch {
        gpa.free(val);
        return;
    };
    convs.put(gpa, key, val) catch {
        gpa.free(key);
        gpa.free(val);
    };
}

fn okFp(s: []const u8) bool {
    if (s.len == 0 or s.len > 120) return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == ':' or c == '.' or c == '+' or c == '_' or c == ',' or c == '~')) return false;
    return true;
}

fn setFp(id: []const u8, meta: []const u8, hash: []const u8) void {
    var b: [130]u8 = undefined;
    const v = std.fmt.bufPrint(&b, "{s}~{s}", .{ meta, hash }) catch return;
    if (!okChars(id) or !okFp(v)) return;
    const val = gpa.dupe(u8, v) catch return;
    if (fps.getPtr(id)) |p| {
        gpa.free(p.*);
        p.* = val;
        return;
    }
    const key = gpa.dupe(u8, id) catch {
        gpa.free(val);
        return;
    };
    fps.put(gpa, key, val) catch {
        gpa.free(key);
        gpa.free(val);
    };
}

fn okPath(s: []const u8) bool {
    if (s.len == 0 or s.len > 190 or s[0] != '/') return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "/_-{}?=&.:", c) != null)) return false;
    return true;
}

fn setListPath(s: []const u8) void {
    if (!okPath(s)) return;
    @memcpy(list_path_buf[0..s.len], s);
    list_path_len = s.len;
}

fn setListCt(s: []const u8) void {
    if (!okPath(s)) return;
    @memcpy(list_ct_buf[0..s.len], s);
    list_ct_len = s.len;
}

fn loadState() void {
    if (state_loaded) return;
    state_loaded = true;
    var pb: [700]u8 = undefined;
    const p = statePath(&pb) orelse return;
    const bytes = fsutil.readFile(gpa, p, 8 << 20) orelse return;
    defer gpa.free(bytes);
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch return;
    defer parsed.deinit();
    if (parsed.value != .object) return;
    if (parsed.value.object.get("mirror_ok")) |m| if (m == .bool) {
        mirror_ok = m.bool;
    };
    if (parsed.value.object.get("signed_in")) |m| if (m == .bool) {
        was_signed_in = m.bool;
    };
    if (parsed.value.object.get("last_sync")) |m| if (m == .integer) {
        last_sync = m.integer;
    };
    if (parsed.value.object.get("list_path")) |m| if (m == .string) setListPath(m.string);
    if (parsed.value.object.get("list_ct")) |m| if (m == .string) setListCt(m.string);
    if (parsed.value.object.get("fps")) |c| if (c == .object) {
        var it = c.object.iterator();
        while (it.next()) |kv| if (kv.value_ptr.* == .string) {
            const v = kv.value_ptr.string;
            if (std.mem.indexOfScalar(u8, v, '~')) |i| setFp(kv.key_ptr.*, v[0..i], v[i + 1 ..]);
        };
    };
    if (parsed.value.object.get("convs")) |c| if (c == .object) {
        var it = c.object.iterator();
        while (it.next()) |kv| if (kv.value_ptr.* == .string) setConv(kv.key_ptr.*, kv.value_ptr.string);
    };
}

/// What the conversation script is told it has read already. A full resync tells it nothing, so every conversation is read again.
fn knownConvsJson(out: *std.ArrayList(u8)) !void {
    if (full_run) return out.appendSlice(gpa, "{}");
    try convsJson(out);
}

/// The stored fingerprints and list endpoint for the list script, as JSON (`{"fps":{..},"path":".."|null}`). Ids and
/// values were checked by `okChars` and `okFp`, so no escaping is needed. A full resync sends no fingerprints.
fn fpsJson(out: *std.ArrayList(u8)) !void {
    try out.appendSlice(gpa, "{\"fps\":{");
    if (!full_run) {
        var it = fps.iterator();
        var first = true;
        while (it.next()) |kv| {
            if (!first) try out.append(gpa, ',');
            first = false;
            try out.print(gpa, "\"{s}\":\"{s}\"", .{ kv.key_ptr.*, kv.value_ptr.* });
        }
    }
    try out.append(gpa, '}');
    if (list_ct_len > 0) try out.print(gpa, ",\"ct\":\"{s}\"", .{list_ct_buf[0..list_ct_len]}) else try out.appendSlice(gpa, ",\"ct\":null");
    if (list_path_len > 0) try out.print(gpa, ",\"path\":\"{s}\"", .{list_path_buf[0..list_path_len]}) else try out.appendSlice(gpa, ",\"path\":null");
    try out.print(gpa, ",\"full\":{s}}}", .{if (full_run) "true" else "false"});
}

/// The remembered conversations as a JSON object text (ids were checked by `okChars`, so no escaping is needed).
fn convsJson(out: *std.ArrayList(u8)) !void {
    try out.append(gpa, '{');
    var it = convs.iterator();
    var first = true;
    while (it.next()) |kv| {
        if (!first) try out.append(gpa, ',');
        first = false;
        try out.print(gpa, "\"{s}\":\"{s}\"", .{ kv.key_ptr.*, kv.value_ptr.* });
    }
    try out.append(gpa, '}');
}

fn saveState() void {
    var pb: [700]u8 = undefined;
    const p = statePath(&pb) orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.print(gpa, "{{\"mirror_ok\":{s},\"signed_in\":{s},\"last_sync\":{d},\"convs\":", .{ if (mirror_ok) "true" else "false", if (was_signed_in) "true" else "false", last_sync }) catch return;
    convsJson(&out) catch return;
    out.appendSlice(gpa, ",\"list_path\":\"") catch return;
    out.appendSlice(gpa, list_path_buf[0..list_path_len]) catch return;
    out.appendSlice(gpa, "\",\"list_ct\":\"") catch return;
    out.appendSlice(gpa, list_ct_buf[0..list_ct_len]) catch return;
    out.appendSlice(gpa, "\",\"fps\":{") catch return;
    var fit = fps.iterator();
    var ffirst = true;
    while (fit.next()) |kv| {
        if (!ffirst) out.append(gpa, ',') catch return;
        ffirst = false;
        out.print(gpa, "\"{s}\":\"{s}\"", .{ kv.key_ptr.*, kv.value_ptr.* }) catch return;
    }
    out.appendSlice(gpa, "}}") catch return;
    paths.makeParents(p);
    _ = fsutil.writeAtomic(p, out.items);
}

// The page script

/// Page script run at the start of every claude.ai page (WKUserScript): wraps `fetch` and keeps, for each /api/ GET, the
/// path with ids masked, the query parameter names and the STRUCTURE of the answer (key names, array lengths, value
/// types). Never a value, title or text. The list script reads it (`window.__mtNet`).
const net_hook =
    \\(function(){try{var h=location.hostname;if(!(h==='claude.ai'||h.endsWith('.claude.ai')||h==='127.0.0.1'||h==='localhost'))return;if(window.__mtNet)return;
    \\var N=window.__mtNet={calls:[],raw:[],pending:0,last:Date.now()};
    \\var ID=/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
    \\var mk=function(s){return String(s).replace(ID,'<id>');};
    \\var mp=function(p){return mk(p).replace(/(artifacts?)\/(?!count\b|versions\b|content\b)[^\/]+/g,'$1/<id>').split('/').map(function(x){return x.length>=16&&/\d/.test(x)?'<id>':x;}).join('/');};
    \\var SQ=/^(limit|sort|sort_by|order|order_by|type|kind|filter|tab|scope|owner|category|include|status|page_size)$/;
    \\var API=/\/api\/|graphql/i;
    \\var CK=/^(content|code|text|file_text|html|markdown|source|body)$/;
    \\var hasC=function(v,d){if(!v||typeof v!=='object'||d<0)return false;if(Array.isArray(v))return v.slice(0,3).some(function(x){return hasC(x,d-1);});return Object.keys(v).some(function(k){var x=v[k];return (CK.test(k)&&typeof x==='string'&&x.length>40)||(x&&typeof x==='object'&&hasC(x,d-1));});};
    \\var bkeys=function(b){try{if(typeof b==='string'){var o=JSON.parse(b);if(o&&typeof o==='object')return Object.keys(o).slice(0,20).map(mk);}}catch(e){}return [];};
    \\var shape=function(v,d){if(v===null)return 'null';if(Array.isArray(v)){var r={arr:v.length};if(v.length)r.first=(v[0]&&typeof v[0]==='object'&&d>0)?shape(v[0],d-1):(v[0]===null?'null':typeof v[0]);return r;}
    \\var t=typeof v;if(t!=='object')return t==='string'?(/^\d{4}-\d\d-\d\dT/.test(v)?'string:date':/^[0-9a-f]{8}-[0-9a-f]{4}-/i.test(v)?'string:uuid':'string'):t;
    \\if(d<=0)return 'object';var o={};Object.keys(v).slice(0,40).forEach(function(k){o[mk(k)]=shape(v[k],d-1);});return o;};
    \\var HX=/^(cookie|set-cookie|authorization|proxy-authorization)$|auth|token|secret|session|key|signature/i;
    \\var hd=function(h){var o={};try{if(!h)return o;var add=function(k,v){k=String(k).toLowerCase();if(!HX.test(k)&&typeof v==='string'&&v.length<300)o[k]=v;};
    \\if(typeof h.forEach==='function'&&!Array.isArray(h))h.forEach(function(v,k){add(k,v);});else if(Array.isArray(h))h.forEach(function(e){if(e&&e.length>1)add(e[0],e[1]);});else Object.keys(h).forEach(function(k){add(k,h[k]);});}catch(e){}return o;};
    \\var rec=function(m,u,status,d,body,hh,cr){try{N.last=Date.now();var x=new URL(u,location.href);if(!API.test(x.pathname)||N.calls.length>=120)return;
    \\var q=[];x.searchParams.forEach(function(v,k){q.push(SQ.test(k)&&/^[A-Za-z0-9_.-]{1,20}$/.test(v)?k+'='+v:k);});
    \\var bk=bkeys(body);var sh=d===undefined?'nonjson':shape(d,4);var s=JSON.stringify(sh);var path=mp(x.pathname);var key=m+' '+path+'?'+q.join('&')+' '+bk.join(',')+' '+status;
    \\if(N.calls.some(function(c){return c.key===key;}))return;
    \\N.calls.push({key:key,m:m,path:path,q:q,bk:bk,status:status,shape:s.length>3000?s.slice(0,3000):sh});
    \\N.raw.push({u:x.pathname+x.search,m:m,s:status,h:hh||{},cr:cr||'',body:typeof body==='string'?body:null,d:status===200?d:undefined,list:s.indexOf('"arr"')>=0,ct:status===200&&hasC(d,4)});}catch(e){}};
    \\var of=window.fetch;
    \\if(of)window.fetch=function(){var a=arguments;var own=window.__mtRun>0&&a[1]&&a[1].signal;var u='',m='GET',b=null,api=false,hh={},cr='';
    \\try{hh=hd((a[1]&&a[1].headers)||(a[0]&&typeof a[0]==='object'&&a[0].headers));cr=String((a[1]&&a[1].credentials)||(a[0]&&typeof a[0]==='object'&&a[0].credentials)||'');}catch(e){}
    \\try{u=typeof a[0]==='string'?a[0]:(a[0]&&a[0].url)||String(a[0]);m=String((a[1]&&a[1].method)||(a[0]&&a[0].method)||'GET').toUpperCase();b=a[1]&&a[1].body;api=!own&&API.test(u);}catch(e){}
    \\if(api){N.pending++;N.last=Date.now();}var p=of.apply(this,a);
    \\if(api){try{p.then(function(r){N.pending--;N.last=Date.now();try{var c=r.clone();c.json().then(function(d){rec(m,u,r.status,d,b,hh,cr);},function(){rec(m,u,r.status,undefined,b,hh,cr);});}catch(e){}},function(){N.pending--;N.last=Date.now();});}catch(e){}}
    \\return p;};
    \\var X=window.XMLHttpRequest;
    \\if(X){var xo=X.prototype.open,xs=X.prototype.send;
    \\var xh=X.prototype.setRequestHeader;X.prototype.setRequestHeader=function(k,v){try{this.__hh=this.__hh||{};k=String(k).toLowerCase();if(!HX.test(k))this.__hh[k]=String(v);}catch(e){}return xh.apply(this,arguments);};
    \\X.prototype.open=function(m,u){try{this.__hh={};this.__mm=String(m||'GET').toUpperCase();this.__uu=String(u);}catch(e){}return xo.apply(this,arguments);};
    \\X.prototype.send=function(b){var t=this;try{if(t.__uu&&API.test(t.__uu)){N.pending++;N.last=Date.now();t.addEventListener('loadend',function(){N.pending--;N.last=Date.now();var d;try{d=t.responseType==='json'?t.response:JSON.parse(t.responseText);}catch(e){}rec(t.__mm,t.__uu,t.status,d,b,t.__hh,t.withCredentials?'include':'same-origin');});}}catch(e){}return xs.apply(this,arguments);};}
    \\}catch(e){}})();
;

/// Run once a second from Zig (not from a page timer: those are throttled in the hidden view) while the Artifacts page
/// settles: reports how long the page's own /api calls have been quiet, and once the page is idle scrolls it and clicks
/// its All / Yours / Shared tabs so a lazy list is requested. Never reads or posts a value.
const tick_js =
    \\(function(){var P=window.webkit.messageHandlers.mt;var N=window.__mtNet;
    \\if(!N){P.postMessage(JSON.stringify({kind:'quiet',idle:-1,pending:0,nconv:0}));return;}
    \\var E=window.__mtEx=window.__mtEx||{i:0};var idle=Date.now()-N.last;
    \\try{if(idle>=1500&&N.pending===0&&E.i<5){var i=E.i++;
    \\if(i===0){[document.scrollingElement].concat([].slice.call(document.querySelectorAll('main,[class*=overflow]'),0,8)).forEach(function(e){try{if(e)e.scrollTop=e.scrollHeight;}catch(x){}});
    \\if(location.pathname.indexOf('/chat/')===0){var c=document.querySelector('[data-testid*=artifact i],button[aria-label*=artifact i]');if(c)c.click();}}
    \\else{var re=/^(all|yours|your artifacts|my artifacts|shared|shared with me|published)$/i,seen={},els=[];
    \\[].slice.call(document.querySelectorAll('[role=tab],button,a')).forEach(function(e){var t=(e.textContent||'').trim();if(re.test(t)&&!seen[t.toLowerCase()]){seen[t.toLowerCase()]=1;els.push(e);}});
    \\if(els[i-1])els[i-1].click();}
    \\N.last=Date.now();idle=0;}}catch(e){}
    \\P.postMessage(JSON.stringify({kind:'quiet',idle:idle,pending:N.pending,nconv:N.calls.length}));})()
;

/// Probe page script (the hidden view is on an artifact's own chat page): finds the page's call that returns an
/// artifact's content and reports it as a template (`{org}`, `{id}`, `{conv}`). `PID`/`PCONV` are set by Zig.
const probe_js =
    \\;const post=o=>window.webkit.messageHandlers.mt.postMessage(JSON.stringify(o));
    \\try{const N=window.__mtNet;const raw=N?N.raw:[];const calls=N?N.calls:[];
    \\post({kind:'net',msg:'probe page made '+calls.length+' call(s): '+calls.slice(0,16).map(c=>c.m+' '+c.path+(c.q.length?'?'+c.q.join('&'):'')+' '+c.status+(c.bk.length?' body{'+c.bk.join(',')+'}':'')).join('; ')});
    \\const org=/\/organizations\/[0-9a-f-]{36}/i;let ct='',rank=9;
    \\for(const r of raw){if(r.s!==200||!r.ct||r.m!=='GET')continue;let u=r.u;if(PID)u=u.split(PID).join('{id}');if(PCONV)u=u.split(PCONV).join('{conv}');u=u.replace(org,'/organizations/{org}');
    \\const rk=u.indexOf('{id}')>=0?0:(u.indexOf('{conv}')>=0?1:2);if(rk<rank&&rk<2){rank=rk;ct=u;}}
    \\post({kind:'ctfound',ct:ct,nconv:calls.length});
    \\}catch(e){post({kind:'ctfound',ct:'',nconv:-1,err:String(e&&e.message||e).slice(0,80)});}
;

/// Runs in the artifact's own content frame (<id>.frame.claudeusercontent.com, inside claude.ai/artifact/<id>), where
/// no cross-origin rule applies: once the frame has loaded, reads its document (same-origin fetch of its own URL, else
/// the DOM) and posts it. Never runs in a top-level page and never sends anything but the document.
const frame_js =
    \\(function(){try{if(window.top===window)return;var h=location.hostname;
    \\if(!(h.endsWith('.frame.claudeusercontent.com')||h==='127.0.0.1'||h==='localhost'))return;
    \\if(!/\/_f\/\d+-[0-9a-f]+\/$/.test(location.pathname))return;
    \\var P=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.mt;if(!P)return;
    \\var send=function(st,t,e){P.postMessage(JSON.stringify({kind:'fcontent',path:location.pathname,org_status:st,msg:t.length>4000000?'':t,err:e||''}));};
    \\var dom=function(why){var t='<!DOCTYPE html>\n'+document.documentElement.outerHTML;send(t.length>60?200:0,t,'dom copy: '+why);};
    \\setTimeout(function(){fetch(location.href,{credentials:'include'}).then(function(r){return r.text().then(function(t){if(r.status===200&&t)send(200,t,'');else dom('HTTP '+r.status);});}).catch(function(e){dom(String(e&&e.name||e).slice(0,30));});},400);
    \\}catch(e){}})();
;

const js_head = "(async()=>{const __H='";
const js_known = "';const KNOWN=";
/// Shared by both page scripts: messaging, the logged fetch (one 30 s abort covers headers and body, so a stalled body
/// cannot hang a sync), organization lookup and the parser that turns one conversation into its artifacts.
const js_lib =
    \\;const G=(window.__mtRun=(window.__mtRun||0)+1);if(window.__mtAcs){window.__mtAcs.forEach(a=>{try{a.abort();}catch(e){}});window.__mtAcs.clear();}else window.__mtAcs=new Set();
    \\const post=o=>{if(G!==window.__mtRun)return;window.webkit.messageHandlers.mt.postMessage(JSON.stringify(o));};
    \\const D={strategy:'',calls:[],toolNames:{},blockTypes:{},msgKeys:[],convKeys:[]};
    \\const S={org_status:0,list_status:0,nconv:0,nread:0,nart:0,err:''};
    \\const red=s=>String(s).replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi,'<id>').split('?')[0].replace(/(artifacts?)\/(?!count\b|versions\b|content\b)[^\/]+/g,'$1/<id>');
    \\const shapeOf=(v,d)=>{if(v===null)return 'null';if(Array.isArray(v)){const r={arr:v.length};if(v.length)r.first=(v[0]&&typeof v[0]==='object'&&d>0)?shapeOf(v[0],d-1):(v[0]===null?'null':typeof v[0]);return r;}
    \\const t=typeof v;if(t!=='object')return t==='string'?(/^\d{4}-\d\d-\d\dT/.test(v)?'string:date':/^[0-9a-f]{8}-[0-9a-f]{4}-/i.test(v)?'string:uuid':'string'):t;
    \\if(d<=0)return 'object';const o={};Object.keys(v).slice(0,40).forEach(k=>{o[red(k)]=shapeOf(v[k],d-1);});return o;};
    \\const netDiag=()=>{const N=window.__mtNet;return N?N.calls.map(c=>({m:c.m,path:c.path,q:c.q,bk:c.bk,status:c.status,shape:c.shape})):null;};
    \\const fin=o=>{D.stat=S;D.net=netDiag();D.perf=performance.getEntriesByType('resource').map(e=>e.name).filter(n=>n.indexOf('/api/')>=0).map(n=>red(n.replace(location.origin,''))).slice(0,60);post(Object.assign({},o,{diag:JSON.stringify(D),org_status:S.org_status,list_status:S.list_status,nconv:S.nconv,nread:S.nread,nart:S.nart,err:S.err,pages:S.pages|0,count:S.count===undefined?-1:S.count,nitems:S.nitems|0}));};
    \\const j=async(u,o)=>{const c={path:red(u),status:0,m:(o&&o.method)||'GET'};if(D.calls.length<30)D.calls.push(c);
    \\if(G!==window.__mtRun)throw new Error('cancelled');post({kind:'req',msg:c.path});const ac=new AbortController();window.__mtAcs.add(ac);const to=setTimeout(()=>{c.timeout=true;post({kind:'call',msg:c.path+' timeout 20s'});ac.abort();},20000);
    \\try{const r=await fetch(u,Object.assign({credentials:'include',headers:{accept:'application/json'},signal:ac.signal},o||{}));c.status=r.status;post({kind:'call',msg:c.path+' '+r.status});let d=null;
    \\try{d=await r.json();c.shape=shapeOf(d,3);if(D.calls.length<=12&&!/\/organizations$|bootstrap/.test(c.path))post({kind:'net',msg:c.path+' '+r.status+' '+JSON.stringify(c.shape).slice(0,400)});c.type=Array.isArray(d)?'array':typeof d;if(d&&typeof d==='object')c.keys=Object.keys(d).slice(0,25);
    \\if(Array.isArray(d)&&d[0]&&typeof d[0]==='object')c.item_keys=Object.keys(d[0]).slice(0,30);}catch(e){c.type=ac.signal.aborted?'timeout':'nonjson';}
    \\return {status:r.status,data:d,shape:(r.status!==200||!d)?shapeOf(d,2):null};}finally{clearTimeout(to);window.__mtAcs.delete(ac);}};
    \\const arr=d=>Array.isArray(d)?d:(d&&typeof d==='object'?(['data','conversations','chats','items','results','chat_conversations'].map(k=>d[k]).find(Array.isArray)||null):null);
    \\const findOrg=async()=>{let orgId=null;
    \\const o1=await j('/api/organizations');S.org_status=o1.status;
    \\const orgs=arr(o1.data);
    \\if(orgs&&orgs.length){const org=orgs.find(o=>(o.capabilities||[]).includes('chat'))||orgs[0];orgId=org.uuid||org.id;S.org_ix=orgs.indexOf(org);S.org_n=orgs.length;}
    \\if(!orgId){const o2=await j('/api/bootstrap');const ms=o2.data&&o2.data.account&&o2.data.account.memberships;
    \\if(Array.isArray(ms)&&ms.length){const m=ms.find(x=>x.organization&&(x.organization.capabilities||[]).includes('chat'))||ms[0];orgId=m.organization&&(m.organization.uuid||m.organization.id);}}
    \\if(!orgId){if(o1.status===401||o1.status===403)throw new Error('signed_out');throw new Error('no organization id (HTTP '+o1.status+')');}
    \\return orgId;};
    \\const parseArts=d=>{const arts=new Map();
    \\const put=(id,o,txt,at)=>{let a=arts.get(id);if(!a){a={id,title:id,type:'',language:'',versions:[]};arts.set(id,a);}
    \\if(o.title)a.title=o.title;if(o.type)a.type=o.type;if(o.language)a.language=o.language;a.versions.push({at,content:txt});};
    \\const last=id=>{const a=arts.get(id);return a&&a.versions.length?a.versions[a.versions.length-1].content:null;};
    \\const msgs=d.chat_messages||d.messages||[];
    \\if(msgs[0]&&!D.msgKeys.length)D.msgKeys=Object.keys(msgs[0]).slice(0,30);
    \\for(const m of msgs){if((m.sender||m.role)!=='assistant')continue;for(const b of (Array.isArray(m.content)?m.content:[])){
    \\if(!b||typeof b!=='object')continue;D.blockTypes[b.type]=(D.blockTypes[b.type]||0)+1;
    \\if(b.type!=='tool_use'||!b.input)continue;const i=b.input;D.toolNames[b.name]=(D.toolNames[b.name]||0)+1;
    \\if(b.name==='artifacts'&&i.id){if((i.command==='create'||i.command==='rewrite')&&typeof i.content==='string')put(i.id,i,i.content,m.created_at);
    \\else if(i.command==='update'){const p=last(i.id);if(p!==null&&typeof i.old_str==='string'&&typeof i.new_str==='string')put(i.id,i,p.replace(i.old_str,()=>i.new_str),m.created_at);}}
    \\else if(b.name==='create_file'&&typeof i.path==='string'&&i.path.startsWith('/mnt/user-data/outputs/')&&typeof i.file_text==='string')
    \\put(i.path,{title:i.description||i.path.split('/').pop(),type:'file'},i.file_text,m.created_at);
    \\else if(b.name==='str_replace'&&typeof i.path==='string'){const p=last(i.path);if(p!==null&&typeof i.old_str==='string')put(i.path,{},p.replace(i.old_str,()=>i.new_str||''),m.created_at);}
    \\}}
    \\return arts;};
    \\const getConv=async(base,uuid)=>{for(const q of ['?tree=True&rendering_mode=messages&render_all_tools=true','']){const r=await j(base+'/chat_conversations/'+uuid+q);
    \\if(r.status===401)throw new Error('signed_out');if(r.status===404)throw new Error('gone');if(r.status===200&&r.data&&typeof r.data==='object')return r.data;}throw new Error('conv');};
;

/// Fallback route: walks the conversation list and reads the changed conversations (`KNOWN` maps conversation to the
/// `updated_at` already read; empty on a full resync).
const js_body =
    \\;post({kind:'start',msg:location.host+location.pathname+' '+document.readyState});
    \\D.strategy='A';
    \\try{
    \\if(location.host!==__H)return post({kind:'needload'});
    \\const orgId=await findOrg();
    \\const base='/api/organizations/'+orgId;
    \\let list=null;
    \\for(const q of ['/chat_conversations','/chat_conversations?limit=500','/chat_conversations_v2?limit=200']){const r=await j(base+q);S.list_status=r.status;if(r.status===401)throw new Error('signed_out');list=arr(r.data);if(list)break;}
    \\if(!list)throw new Error('conversation list unreadable (HTTP '+S.list_status+')');
    \\S.nconv=list.length;if(list[0])D.convKeys=Object.keys(list[0]).slice(0,30);
    \\const todo=list.filter(c=>c&&c.uuid&&KNOWN[c.uuid]!==c.updated_at).slice(0,300);const failed=[];let idx=0;
    \\const one=async c=>{const d=await getConv(base,c.uuid);const arts=parseArts(d);
    \\S.nread++;S.nart+=arts.size;
    \\post({kind:'conv',uuid:c.uuid,updated_at:c.updated_at||null,title:c.name||'',artifacts:[...arts.values()]});};
    \\const worker=async()=>{while(idx<todo.length){const c=todo[idx++];try{await one(c);}catch(e){const m=e&&e.message;if(m==='signed_out'||m==='cancelled')throw e;failed.push(c.uuid);}}};
    \\await Promise.all([worker(),worker(),worker(),worker()]);
    \\fin({kind:'done',listed:list.filter(c=>c&&c.uuid).map(c=>({uuid:c.uuid,updated_at:c.updated_at||null})),failed});
    \\}catch(e){S.err=String(e&&e.message||e).slice(0,120);fin({kind:'error',msg:S.err});}})();
;

/// Main route: the account's artifact list (claude.ai's Artifacts page). `KNOWN` is `{fps:{id:"meta~hash"},path:"..."}`.
/// A listed artifact whose meta (updated_at, version count) equals the stored one is skipped; any other is downloaded
/// (content from the list, else from its conversation) and posted for the hash compare in Zig.
const js_list =
    \\(async()=>{;post({kind:'lstart',msg:location.host+location.pathname});
    \\D.strategy='L';
    \\try{
    \\if(location.host!==__H)return post({kind:'needload'});
    \\const K=KNOWN||{};const fps=K.fps||{};
    \\if((!K.path||K.full)&&!location.pathname.startsWith('/artifacts'))return post({kind:'needload'});
    \\const NET=()=>(window.__mtNet&&window.__mtNet.raw)||[];
    \\const orgId=await findOrg();const base='/api/organizations/'+orgId;
    \\{const cs=(window.__mtNet&&window.__mtNet.calls)||[];post({kind:'net',msg:'page made '+cs.length+' recorded /api call(s): '+cs.slice(0,14).map(c=>c.path+(c.q.length?'?'+c.q.join('&'):'')+' '+c.status).join('; ')});}
    \\const tpl=p=>p.split(orgId).join('{org}');const gen=p=>p.split('{org}').join(orgId);
    \\const PAGEP=/^(cursor|page_token|after|starting_after|next_cursor|offset|page|next_page_token|pagination_token)$/;
    \\const clean=p=>{const i=p.indexOf('?');if(i<0)return p;const q=p.slice(i+1).split('&').filter(x=>x&&!PAGEP.test(x.split('=')[0]));return p.slice(0,i)+(q.length?'?'+q.join('&'):'');};
    \\const pick=(o,ks)=>{for(const k of ks){const v=o[k];if(v!==null&&v!==undefined&&v!==''&&typeof v!=='object')return v;}return null;};
    \\const innerList=d=>{if(!d||typeof d!=='object')return null;if(Array.isArray(d))return d;let best=null;for(const v of Object.values(d))if(Array.isArray(v)&&v.length&&v[0]&&typeof v[0]==='object'&&(!best||v.length>best.length))best=v;return best;};
    \\const listOf=d=>{if(Array.isArray(d))return d;if(!d||typeof d!=='object')return null;
    \\for(const k of ['artifacts','user_artifacts','items','results','data','documents','entries']){const v=d[k];if(Array.isArray(v))return v;if(v&&typeof v==='object'){const w=innerList(v);if(w)return w;}}
    \\return innerList(d);};
    \\const norm=o=>{if(!o||typeof o!=='object'||Array.isArray(o))return null;if(o.artifact&&typeof o.artifact==='object'&&!Array.isArray(o.artifact))o=Object.assign({},o,o.artifact);
    \\let id=pick(o,['uuid','id','artifact_id','artifact_uuid','artifact_identifier','identifier','slug']);if(!id){const k=Object.keys(o).find(k=>/(^|_)(uuid|id|identifier|slug|key)$/i.test(k)&&(typeof o[k]==='string'||typeof o[k]==='number')&&o[k]!=='');if(k)id=o[k];}if(!id)return null;
    \\const title=pick(o,['title','name','display_name','artifact_title','file_name','filename'])||String(id);
    \\const lv=o.latest_version&&typeof o.latest_version==='object'?o.latest_version:{};
    \\const nv=pick(o,['version_count','versions_count','num_versions','thumbnail_version'])??(Array.isArray(o.versions)?o.versions.length:null)??pick(o,['artifact_version_uuid','version_uuid','latest_version_uuid','version_id'])??pick(lv,['uuid','id','version_uuid']);
    \\const conv=pick(o,['conversation_uuid','chat_conversation_uuid','conversation_id','chat_uuid','chat_id'])||(o.conversation&&o.conversation.uuid)||null;
    \\const content=pick(o,['content','code','text'])||pick(lv,['content','code','text']);
    \\return {id:String(id),title:String(title),href:pick(o,['open_url','url','href']),ft:(/\/_f\/(\d+-[0-9a-f]+)\//.exec(pick(o,['thumbnail_url'])||'')||[])[1]||null,type:pick(o,['type','artifact_type','kind','content_type','mime_type']),language:pick(o,['code_language','language']),updated:pick(o,['updated_at','updatedAt','edited_at','modified_at','last_edited_at','last_modified','last_updated_at'])||pick(lv,['updated_at','created_at'])||pick(o,['created_at'])||'',nver:nv===null?'':String(nv),conv:conv?String(conv):null,content:typeof content==='string'?content:null,deleted:o.deleted===true||o.is_deleted===true||!!o.deleted_at,kd:Object.keys(o).filter(k=>/^(type|kind|source|rel|audience|artifact_type|content_type|mime_type)$/.test(k)&&(typeof o[k]==='string'||typeof o[k]==='boolean')&&String(o[k]).length<=24).sort().map(k=>k+'='+o[k]).join(',')+';thumb='+(o.thumbnail_url?'url':'none')+';open='+(typeof o.open_url==='string'?(/^\/artifact\/[A-Za-z0-9]+$/.test(o.open_url)?'artifact-path':'other'):'none')};};
    \\const nextOf=d=>{if(!d||typeof d!=='object'||Array.isArray(d))return null;
    \\for(const o of [d,d.pagination,d.meta,d.page_info,d.paging]){if(!o||typeof o!=='object')continue;for(const k of ['next_cursor','nextCursor','next_page_token','next_token','end_cursor','next_page','next']){const v=o[k];if((typeof v==='string'&&v)||typeof v==='number')return String(v);}}return null;};
    \\const hasMore=d=>{if(!d||typeof d!=='object'||Array.isArray(d))return false;for(const o of [d,d.pagination,d.meta,d.page_info,d.paging])if(o&&typeof o==='object'&&(o.has_more===true||o.has_next_page===true||o.hasMore===true))return true;return false;};
    \\const TK=/^(title|name|display_name|artifact_title|file_name|filename)$/;
    \\const qual=d=>{const l=listOf(d);if(!l||!l.length||!l[0]||typeof l[0]!=='object')return false;const o=l[0];const ks=Object.keys(o).concat(o.artifact&&typeof o.artifact==='object'?Object.keys(o.artifact):[]);return !!norm(o)&&ks.some(k=>TK.test(k));};
    \\const pageKey=(()=>{for(const r of NET()){const m=/[?&](cursor|page_token|after|starting_after|next_cursor|offset|page|next_page_token|pagination_token)=/.exec(r.u);if(m)return m[1];}return null;})();
    \\const isFA=p=>/^\/api\/frame\/artifacts(\?|$)/.test(p);
    \\const fPage=(()=>{for(const r of NET()){if(isFA(r.u)){const m=/[?&](cursor|page_token|after|next_page_token|pagination_token)=/.exec(r.u);if(m)return m[1];}}return null;})();
    \\const tryPath=async cd=>{const p=cd.p;const L={m:cd.m,path:red(p),pages:0,nitems:-1,raw:0,next:false,first_status:0,unreadable:0};if(!D.lists)D.lists=[];if(D.lists.length<8)D.lists.push(L);
    \\const items=[];const seen=new Set();let raw=0,del=0,pages=0,more=false,cur=null;const pks=isFA(p)?(fPage?[fPage]:['page_token','next_page_token','cursor','after']):(pageKey?[pageKey]:['page_token','next_page_token','cursor','after']);let pki=0;
    \\while(pages<60){let url=gen(p),body=cd.body;
    \\if(pages){const pk=pks[pki];const val=pk==='offset'?raw:(pk==='page'?pages+1:cur);if(cd.m==='POST'){try{const bb=JSON.parse(body||'{}');bb[pk]=val;body=JSON.stringify(bb);}catch(e){}}else url+=(url.includes('?')?'&':'?')+pk+'='+encodeURIComponent(val);}
    \\let r;try{r=await j(url,cd.m==='POST'?{method:'POST',headers:{accept:'application/json','content-type':'application/json'},body:body}:(cd.h?Object.assign({headers:Object.assign({accept:'application/json'},cd.h)},cd.cr?{credentials:cd.cr}:{}):undefined));}catch(e){const m=String(e&&e.message);if(m==='signed_out'||m==='cancelled'||!pages)throw e;more=true;break;}
    \\if(!pages&&!raw)L.first_status=r.status;S.list_status=r.status;if(r.status===401)throw new Error('signed_out');
    \\if(r.status!==200){if(pages&&pki+1<pks.length){pki++;continue;}if(pages)more=true;break;}
    \\const l=listOf(r.data);
    \\if(!l){if(pages)more=true;if(!pages)post({kind:'net',msg:'list '+L.path+': no array in answer: '+JSON.stringify(shapeOf(r.data,3)).slice(0,500)});break;}
    \\const all=l.map(norm).filter(Boolean);const rd=all.filter(x=>!x.deleted);del+=all.length-rd.length;
    \\if(!pages){L.nitems=l.length;L.readable=rd.length;L.next=!!nextOf(r.data);L.shape=shapeOf(r.data,4);
    \\post({kind:'net',msg:'list '+L.path+': '+l.length+' item(s), '+rd.length+' readable, next='+!!nextOf(r.data)+', has_more='+hasMore(r.data)+', shape='+JSON.stringify(L.shape).slice(0,600)});
    \\if(l.length&&!all.length)post({kind:'net',msg:'list '+L.path+': items have no readable id, first item: '+JSON.stringify(shapeOf(l[0],2)).slice(0,500)});}
    \\const fresh=rd.filter(x=>!seen.has(x.id));
    \\if(pages&&!fresh.length){if(pki+1<pks.length){pki++;continue;}more=true;break;}
    \\fresh.forEach(x=>seen.add(x.id));items.push(...fresh);raw+=l.length;pages++;L.pages=pages;L.raw=raw;
    \\const nx=nextOf(r.data);const lim=+((/[?&]limit=(\d+)/.exec(p)||[])[1]||0);
    \\if(isFA(p)&&lim&&l.length<lim){more=false;break;}
    \\if(nx){cur=nx;more=true;}else if(hasMore(r.data)&&!pks.includes('offset')){pks.unshift('offset');pki=0;more=true;}else if(hasMore(r.data)){more=true;}else{more=false;break;}
    \\if(!l.length){more=false;break;}}
    \\S.pages=Math.max(S.pages|0,pages);
    \\if(!items.length)return null;
    \\return {items,raw,del,more:!!more,path:p,pages,m:cd.m,body:cd.body,pk:pages>1?pks[Math.min(pki,pks.length-1)]:''};};
    \\const NOTART=/\/(skills|projects|chat_conversations|conversations|mcp|directory|members|memberships|event_logging|mojito|rum|settings|bootstrap|frames|folders|track|telemetry)(\/|\?|$)/i;
    \\try{const sk=await j(base+'/skills/list-skills');const sl=sk.data&&sk.data.skills;if(Array.isArray(sl)&&sl.length)post({kind:'purge',listed:sl.map(x=>x&&x.id).filter(x=>typeof x==='string').slice(0,300).map(id=>({uuid:id}))});}catch(e){const m=String(e&&e.message);if(m==='signed_out'||m==='cancelled')throw e;}
    \\const cand=[],cand2=[];const addc=(p,m,body,art,hx,cr)=>{if(!p||(isFA(p)&&p.indexOf('?')<0)||!/artifact|frame/i.test(p)||NOTART.test(p)||/[?&]ids=/.test(p)||/artifacts?\/(?=[^\/?]*\d)[^\/?]{5,}/.test(p)||/\/count(\?|$)/.test(p))return;const L=art?cand:cand2;m=m||'GET';if(L.some(c=>c.p===p&&c.m===m&&c.body===body)||cand.length+cand2.length>=12)return;L.push({p,m,body:body||null,h:hx||null,cr:cr||null});};
    \\const BAD=/\/chat_conversations|\/organizations(\?|$)|\/bootstrap|\/projects|\/memberships|\/members|\/settings|\/mcp/i;
    \\let fq=null,fh=null,fcr=null,pageOrg=null,fsrc='literal';
    \\{for(const r of NET()){if(r.m==='GET'&&r.s===200&&/^\/api\/frame\/artifacts\\?/.test(r.u)&&!/[?&]ids=/.test(r.u)){fq=clean(r.u);fh=r.h||{};fcr=r.cr||null;fsrc='recorded';try{pageOrg=new URL(r.u,location.origin).searchParams.get('org');}catch(e){}break;}}
    \\if(!fq)fq='/api/frame/artifacts?rel=all&empty=exclude&limit=48&org={org}&with_folder=true&through_folders=true&sort=last_viewed';
    \\addc(fq,'GET',null,true,fh,fcr);post({kind:'net',msg:'frame list query: source='+fsrc+', names='+fq.split('?')[1].split('&').map(x=>x.split('=')[0]).join(',')+', org index '+S.org_ix+' of '+S.org_n+', page_param='+(fPage||'default')+', org same as page: '+(pageOrg?(pageOrg===orgId?'yes':'no'):'unknown')+', page header names: '+Object.keys(fh||{}).sort().join(',')+', credentials: '+(fcr||'default')});}
    \\let FORG=pageOrg||orgId;
    \\for(const r of NET()){if(r.s!==200||BAD.test(r.u)||!qual(r.d))continue;addc(clean(tpl(r.u)),r.m,r.body,/artifact/i.test(r.u));}
    \\if(K.path)addc(K.path,'GET',null,true);
    \\for(const n of performance.getEntriesByType('resource').map(e=>e.name)){if(n.indexOf('/api/')<0||!/artifact/i.test(n))continue;try{const x=new URL(n);if(x.origin!==location.origin)continue;addc(clean(tpl(x.pathname+x.search)),'GET',null,true);}catch(e){}}
    \\for(const g of ['/api/organizations/{org}/user_artifacts','/api/organizations/{org}/artifacts','/api/organizations/{org}/published_artifacts'])addc(g,'GET',null,true);
    \\D.cand=cand.concat(cand2).map(c=>c.m+' '+red(c.p));
    \\let got=null;let tried=0;
    \\const FKNOWN=isFA(K.path||'');const only=FKNOWN||fsrc==='recorded';
    \\for(const c of cand){if(tried>=6)break;if(only&&!isFA(c.p))continue;tried++;const r=await tryPath(c);if(r&&(!got||r.items.length>got.items.length))got=r;if(got&&isFA(got.path))break;}
    \\if(!got&&!FKNOWN)for(const c of cand2){if(tried>=9)break;tried++;const r=await tryPath(c);if(r&&(!got||r.items.length>got.items.length))got=r;}
    \\if(!got&&!FKNOWN&&only)for(const c of cand){if(tried>=9)break;if(isFA(c.p))continue;tried++;const r=await tryPath(c);if(r&&(!got||r.items.length>got.items.length))got=r;}
    \\if(fq){const fl=(D.lists||[]).find(x=>/frame\/artifacts/.test(x.path));post({kind:'net',msg:'frame list sent: org same as page: '+(pageOrg?(pageOrg===orgId?'yes':'no'):'unknown')+', org index '+S.org_ix+', sent header names: '+Object.keys(fh||{}).sort().join(',')+' (page: '+Object.keys(fh||{}).sort().join(',')+'), credentials: '+(fcr||'default')+', status '+(fl?fl.first_status:0)});}
    \\if(!got&&fq&&fsrc==='recorded'){try{const ol=arr(((await j('/api/organizations')).data));const used=pageOrg||orgId;const other=(ol||[]).map(o=>o&&(o.uuid||o.id)).find(x=>x&&x!==used);
    \\if(other){const q2=fq.indexOf('org='+used)>=0?fq.split('org='+used).join('org='+other):fq;const r2=await tryPath({p:q2,m:'GET',body:null,h:fh,cr:fcr});post({kind:'net',msg:'frame list retry with the other org: '+(r2?r2.items.length+' item(s)':'nothing listed')+', status '+S.list_status});if(r2){got=r2;FORG=other;}}}catch(e){const m=String(e&&e.message);if(m==='signed_out'||m==='cancelled')throw e;}}
    \\if(!got)return fin({kind:'lempty'});
    \\if(got.m==='GET'){const cp=got.path.split('?')[0]+'/count';try{const c=await j(gen(cp));if(c.data&&typeof c.data==='object'){S.count=typeof c.data.count==='number'?c.data.count:(typeof c.data.total==='number'?c.data.total:-1);}}catch(e){const m=String(e&&e.message);if(m==='signed_out'||m==='cancelled')throw e;}}
    \\post({kind:'net',msg:'chosen '+got.m+' '+red(got.path)+': '+got.items.length+' item(s), '+got.pages+' page(s), more='+got.more+', count='+(S.count===undefined?-1:S.count)+', skipped_deleted='+got.del+', candidates='+(cand.length+cand2.length)+', page_param='+(got.pk||'-')+', frame_ids='+got.items.filter(i=>i.ft).length});
    \\const items=got.items;const todo=[];let same=0;
    \\{const g={};items.filter(i=>!i.ft).forEach(i=>{g[i.kd]=(g[i.kd]|0)+1;});post({kind:'net',msg:'items without frame token: '+items.filter(i=>!i.ft).length+' of '+items.length+'; kind/source groups: '+JSON.stringify(g).slice(0,700)});}
    \\for(const it of items){const meta=it.updated||it.nver?it.updated+','+it.nver:'';const fp=fps[it.id];if(meta&&fp&&fp.split('~')[0]===meta){same++;continue;}if(!K.full&&fp&&fp[0]==='~'&&!it.ft&&!it.href){same++;continue;}it.meta=meta;it.nofp=!fp;todo.push(it);}
    \\todo.sort((a,b)=>(b.nofp?1:0)-(a.nofp?1:0));
    \\const work=todo.slice(0,K.full?todo.length:150);let idx=0;const failed=[];const reasons={};const convCache=new Map();
    \\const dig=(o,dep)=>{if(!o||typeof o!=='object'||dep<0)return null;
    \\for(const k of ['content','code','text','body','source','file_text','html','markdown','data']){const v=o[k];if(typeof v==='string'&&v.length)return v;if(k==='content'&&v&&typeof v==='object'&&!Array.isArray(v)){const w=dig(v,dep-1);if(w)return w;try{return JSON.stringify(v);}catch(e){}}}
    \\for(const k of ['artifact','latest_version','version','current_version']){const v=o[k];if(v&&typeof v==='object'){const w=dig(v,dep-1);if(w)return w;}}return null;};
    \\const cvers=d=>{const vs=[];const arr=Array.isArray(d)?d:[d&&d.versions,d&&d.artifact&&d.artifact.versions,d&&d.data&&d.data.versions].find(Array.isArray);
    \\if(arr&&arr.length){for(const v of arr){const c=typeof v==='string'?v:dig(v,2);if(c)vs.push({at:(v&&typeof v==='object'&&pick(v,['updated_at','created_at']))||null,content:c});}
    \\if(vs.length>1&&vs[0].at&&vs[vs.length-1].at&&vs[0].at>vs[vs.length-1].at)vs.reverse();}
    \\if(!vs.length&&d&&typeof d==='object'&&!Array.isArray(d)){const c=dig(d,3);if(c)vs.push({at:pick(d,['updated_at'])||null,content:c});}return vs;};
    \\const CTS=[...(K.ct?[gen(K.ct)]:[]),base+'/user_artifacts/{id}',base+'/artifacts/{id}',base+'/user_artifacts/{id}/versions',base+'/artifacts/{id}/versions',base+'/user_artifacts/{id}/content'];
    \\const FRAME=/\/api\/frame\/artifacts/.test(got.path);
    \\let CT,failLog=0,ctTries=0,ctLock=Promise.resolve(),ctFatal=null;
    \\const viaT=async(t,it)=>{try{if(t.indexOf('{conv}')>=0&&!it.conv)return {status:-1};const r=await j(t.split('{id}').join(encodeURIComponent(it.id)).split('{conv}').join(encodeURIComponent(it.conv||'')));if(r.status===401)throw new Error('signed_out');if(r.status!==200||!r.data)return {status:r.status,shape:r.shape};let v;if(t.indexOf('{conv}')>=0){const arts=parseArts(r.data);const a=arts.get(it.id)||[...arts.values()].find(x=>x.title===it.title)||(arts.size===1?[...arts.values()][0]:null);v=a?a.versions:[];}else v=cvers(r.data);return v.length?{versions:v}:{status:200,empty:true,shape:shapeOf(r.data,2)};}
    \\catch(e){const m=String(e&&e.message);if(m==='signed_out'||m==='cancelled')throw e;return {status:0,reason:(e&&e.name==='AbortError')?'timeout':'network error'};}};
    \\const getC=async it=>{if(CT)return viaT(CT,it);if(CT===null)return {status:-1};let res=null,last={status:-1};
    \\await (ctLock=ctLock.then(async()=>{if(CT||CT===null)return;for(const t of CTS){const r=await viaT(t,it);if(r.versions){CT=t;res=r;post({kind:'net',msg:'content endpoint: '+red(t)});return;}last=r;}if(++ctTries>=4){CT=null;post({kind:'net',msg:'no content endpoint found (last HTTP '+last.status+')'});}}).catch(e=>{ctFatal=e;}));
    \\if(ctFatal)throw ctFatal;if(res)return res;if(CT)return viaT(CT,it);return last;};
    \\let navN=0;
    \\const one=async it=>{let vers=it.content?[{at:it.updated||null,content:it.content}]:[];let type=it.type,lang=it.language||'',why='',pend=false;
    \\if(!vers.length&&FRAME&&(it.ft||it.href)){pend=true;navN++;}else if(!vers.length&&FRAME)why='no page link';
    \\let lastc=null;if(!vers.length&&!pend&&!FRAME){const r=await getC(it);lastc=r;if(r&&r.versions)vers=r.versions;else if(r)why=r.empty?'empty content':(r.status>0?'HTTP '+r.status:(r.status===0?(r.reason||'network error'):'no content route'));}
    \\if(!vers.length&&!pend&&!FRAME&&it.conv){try{let arts=convCache.get(it.conv);if(!arts){arts=parseArts(await getConv(base,it.conv));convCache.set(it.conv,arts);}
    \\const a=arts.get(it.id)||[...arts.values()].find(x=>x.title===it.title)||(arts.size===1?[...arts.values()][0]:null);
    \\if(a&&a.versions.length){vers=a.versions;type=a.type||type;lang=a.language||lang;why='';}}catch(e){const m=String(e&&e.message);if(m==='signed_out'||m==='cancelled')throw e;why=m==='gone'?'conversation HTTP 404':'conversation error';}}
    \\if(!vers.length&&!why&&!pend)why='no content route';
    \\if(!vers.length&&failLog<3){failLog++;post({kind:'net',msg:'content fail: '+why+'; kind='+(type||'?')+'; ct='+(CT?red(CT):'none')+'; endpoint status='+(lastc?lastc.status:'-')+'; shape='+JSON.stringify(lastc&&lastc.shape||null).slice(0,300)+'; has_conv='+!!it.conv});}
    \\post({kind:'litem',item:{id:it.id,title:it.title,href:it.href,type:type||'',language:lang,meta:vers.length?it.meta:'',fm:it.meta||'',ft:it.ft||null,conv:it.conv,versions:vers.map(v=>({at:v.at||null,content:v.content}))}});
    \\if(!vers.length&&!pend){failed.push(it.id);reasons[why]=(reasons[why]|0)+1;}};
    \\const worker=async()=>{while(idx<work.length){const it=work[idx++];try{await one(it);}catch(e){const m=e&&e.message;if(m==='signed_out'||m==='cancelled')throw e;failed.push(it.id);reasons['script error']=(reasons['script error']|0)+1;}}};
    \\await Promise.all([worker(),worker(),worker()]);
    \\S.nconv=items.length;S.nread=same;S.nart=work.length;
    \\const cnt=S.count===undefined?-1:S.count;
    \\fin({kind:'ldone',listed:items.map(i=>({uuid:i.id,conv:i.conv,title:i.title})),failed,failnote:Object.entries(reasons).map(([k,v])=>k+' x'+v).join(', '),ct:CT?tpl(CT):'',path:got.m==='GET'?tpl(got.path):'',complete:!got.more&&items.length+got.del===got.raw&&!(cnt>items.length),pages:got.pages,fr:FRAME,pending:navN});
    \\}catch(e){S.err=String(e&&e.message||e).slice(0,120);fin({kind:'error',msg:S.err});}})();
;

const js_probe =
    \\(async()=>{const post=o=>window.webkit.messageHandlers.mt.postMessage(JSON.stringify(o));
    \\try{if(location.host!==__H)return post({kind:'probe',org_status:-1});
    \\const r=await fetch('/api/organizations',{credentials:'include',headers:{accept:'application/json'}});let n=0;
    \\try{const d=await r.json();n=Array.isArray(d)?d.length:0;}catch(e){}
    \\post({kind:'probe',org_status:r.status,nconv:n});}catch(e){post({kind:'probe',org_status:-2});}})();
;

// API probe (Artifacts "..." menu > Probe claude.ai API). Fixed read-only GETs run inside the signed-in hidden view.
// Posts structure only: counts, query names and values with ids masked, field names, types and string lengths.
const ap_lib =
    \\(async()=>{const post=o=>window.webkit.messageHandlers.mt.postMessage(JSON.stringify(o));
    \\const ID=/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;const mk=s=>String(s).replace(ID,'<id>');
    \\const desc=(v,d)=>{if(v===null)return 'null';if(Array.isArray(v)){const r={arr:v.length};if(v.length&&d>0)r.first=desc(v[0],d-1);return r;}
    \\const t=typeof v;if(t==='string'){if(/^(\/|https?:)/.test(v)&&v.length<300)return 'str'+v.length+':'+mk(v.split('?')[0]).replace(/[0-9a-f]{20,}/g,'<hex>');return 'str'+v.length;}
    \\if(t!=='object')return t;if(d<=0)return 'object';const o={};Object.keys(v).slice(0,40).forEach(k=>{o[k]=desc(v[k],d-1);});return o;};
    \\const CK=/^(content|code|text|file_text|html|markdown|source|body|data)$/;
    \\const bf=(v,p,d,out)=>{if(d<0||out.length>12||!v||typeof v!=='object')return;for(const k of Object.keys(v).slice(0,40)){const x=v[k];if(typeof x==='string'&&(x.length>=300||(CK.test(k)&&x.length>40)))out.push(p+'.'+k+':str'+x.length);else if(x&&typeof x==='object')bf(x,p+'.'+(Array.isArray(v)?'[]':k),d-1,out);}};
    \\const get=async u=>{const ac=new AbortController();const q=(window.__apQ=window.__apQ||[]);const rq={ac:ac,t0:Date.now(),done:false};q.push(rq);const to=setTimeout(()=>ac.abort(),15000);try{const r=await fetch(u,{credentials:'include',headers:{accept:'application/json'},signal:ac.signal});let d=null;try{d=await r.json();}catch(e){}return {status:r.status,hdr:[...r.headers.keys()].slice(0,25),d};}catch(e){return {status:0,d:null,hdr:[]};}finally{clearTimeout(to);rq.done=true;}};
    \\const VT=/\d{9,11}-[0-9a-f]{3,8}/;
    \\const sh=o=>{const out=[];const w=(v,p,d)=>{if(d<0||!v||typeof v!=='object')return;for(const k of Object.keys(v).slice(0,40)){const x=v[k];if(typeof x==='string'&&/^[0-9A-Za-z]{22}$/.test(x))out.push(p+'.'+k+':short22');else if(typeof x==='string'&&VT.test(x)&&x.length<20)out.push(p+'.'+k+':vtoken');else if(typeof x==='string'&&/claudeusercontent\.com/.test(x))out.push(p+'.'+k+':url:'+mk(x).replace(VT,'<vt>').slice(0,120));else if(x&&typeof x==='object')w(x,p+'.'+(Array.isArray(v)?'[]':k),d-1);}};w(o,'',5);return out;};
    \\const N=window.__mtNet;const raw=(N&&N.raw)||[];
;
const ap_js1 =
    \\const R={stage:1,path:location.pathname,net:!!N,rawCount:raw.length,tests:[],views:[],artTests:[]};let next='';
    \\const stp=n=>post({kind:'aprobe1p',msg:n,path:next,diag:JSON.stringify(R)});
    \\try{
    \\const pfr=raw.find(r=>/\/api\/frame\/frames/.test(r.u));const par=raw.find(r=>/\/api\/frame\/artifacts/.test(r.u)&&r.s===200);
    \\R.pageCalls=raw.filter(r=>/\/api\/frame/.test(r.u)).map(r=>({m:r.m,s:r.s,u:mk(r.u).slice(0,300)}));
    \\if(par){const o=[];bf(par.d,'',5,o);R.pageArtifactsBody=o;R.pageArtifactsShape=desc(par.d,4);}
    \\if(!pfr){R.error='page made no frames call';}else{
    \\const fu=new URL(pfr.u,location.origin);R.framesQuery={};fu.searchParams.forEach((v,k)=>{R.framesQuery[k]=mk(v).slice(0,40);});
    \\const mkU=o=>{const p=new URLSearchParams(fu.search);for(const k in o){if(o[k]===null)p.delete(k);else p.set(k,o[k]);}return fu.pathname+'?'+p.toString();};
    \\const slugs=d=>((d&&d.frames)||[]).map(f=>f&&f.slug).filter(Boolean);
    \\const r0=await get(fu.pathname+fu.search);const s0=slugs(r0.d);const f0=new Set(s0);
    \\const sc={};if(r0.d&&typeof r0.d==='object')for(const k of Object.keys(r0.d)){const x=r0.d[k];if(typeof x==='number'||typeof x==='boolean'||(typeof x==='string'&&x.length<=20))sc[k]=x;}
    \\R.base={status:r0.status,hdr:r0.hdr,n:s0.length,distinct:f0.size,scalars:sc,top:desc(r0.d,2)};
    \\if(s0[0])next='/artifacts/'+s0[0];stp('frames fetched');
    \\const rels={};((r0.d&&r0.d.frames)||[]).forEach(f=>{const k=mk(f&&f.rel).slice(0,30);rels[k]=(rels[k]|0)+1;});R.relValues=rels;
    \\const cmp=async(t,o)=>{const r=await get(mkU(o));const s=slugs(r.d);R.tests.push({t:t,status:r.status,n:s.length,newVsBase:s.filter(x=>!f0.has(x)).length,keys:r.d&&typeof r.d==='object'?Object.keys(r.d).slice(0,10):null});};
    \\const last=s0[s0.length-1];
    \\await cmp('limit=200',{limit:'200'});await cmp('limit=1000',{limit:'1000'});await cmp('offset=n',{offset:String(s0.length)});await cmp('page=2',{page:'2'});await cmp('cursor=last',{cursor:last});await cmp('after=last',{after:last});stp('paging tested');
    \\const pv=fu.searchParams.get('view');const cands=[...new Set([pv,'all','mine','yours','shared','owned','recent','starred','created','shared_with_me','published'].filter(x=>x))];const un=new Set(s0);
    \\for(const v of cands){const r=await get(mkU({view:v}));const s=slugs(r.d);s.forEach(x=>un.add(x));R.views.push({view:v,status:r.status,n:s.length,newVsBase:s.filter(x=>!f0.has(x)).length,echo:r.d&&typeof r.d.view==='string'?r.d.view.slice(0,20):null});}
    \\R.unionSlugs=un.size;stp('views tested');
    \\const s3=s0.slice(0,3);const fr0=((r0.d&&r0.d.frames)||[])[0]||{};
    \\R.frame0Hints=sh(fr0);
    \\if(s0[0]){const mr=await get('/api/frame/'+s0[0]+'?org='+encodeURIComponent(fu.searchParams.get('org')||'')+'&via=user_open&bk=initial&actor=id&vt=1&rw=1&signed_out_doc=1');const mo=[];bf(mr.d,'',5,mo);R.meta={status:mr.status,hdr:mr.hdr,shape:desc(mr.d,5),hints:sh(mr.d),body:mo};stp('frame meta fetched');}
    \\if(par){const au=new URL(par.u,location.origin);R.artQuery={};au.searchParams.forEach((v,k)=>{R.artQuery[k]=mk(v).slice(0,40);});const ir=au.searchParams.get('ids')||'';R.idsSeparator=ir.indexOf(',')>=0?',':(ir?'single':'none');
    \\const tryA=async(t,mod)=>{const p=new URLSearchParams(au.search);mod(p);const r=await get(au.pathname+'?'+p.toString());const l=r.d&&r.d.artifacts;const o=[];bf(r.d,'',5,o);R.artTests.push({t:t,status:r.status,n:Array.isArray(l)?l.length:-1,body:o,first:Array.isArray(l)&&l[0]?desc(l[0],3):desc(r.d,2),hdr:r.hdr});stp('artifacts call: '+t);return r;};
    \\const ra=await tryA('ids comma, page rel',p=>p.set('ids',s3.join(',')));
    \\await tryA('ids repeated, page rel',p=>{p.delete('ids');s3.forEach(x=>p.append('ids',x));});
    \\if(fr0.rel)await tryA('ids comma, rel of first frame',p=>{p.set('ids',s3.join(','));p.set('rel',fr0.rel);});
    \\const a0=ra.d&&ra.d.artifacts&&ra.d.artifacts[0];
    \\if(a0&&typeof a0.open_url==='string'){try{const x=new URL(a0.open_url,location.origin);if(x.host===location.host)next=x.pathname;}catch(e){}}}
    \\if(!next&&s0[0])next='/artifacts/'+s0[0];}
    \\}catch(e){R.error=String(e&&e.message||e).slice(0,100);}
    \\post({kind:'aprobe1',msg:next,diag:JSON.stringify(R)});})();
;
const ap_js3 =
    \\let fu='';const R={stage:3,path:mk(location.pathname),net:!!N,rawCount:raw.length};
    \\try{
    \\R.calls=raw.map(r=>{const o=[];if(r.s===200&&r.d)bf(r.d,'',5,o);return {m:r.m,s:r.s,u:mk(r.u).slice(0,260),body:o,shape:o.length?desc(r.d,3):undefined};}).filter(c=>!/event_logging|\/rum|mcp|user_settings|sync\/github/.test(c.u)).slice(0,40);
    \\R.resources=[...new Set(performance.getEntriesByType('resource').map(e=>{try{const x=new URL(e.name);return x.host+mk(x.pathname);}catch(e){return '';}}).filter(n=>n&&!/\.(js|css|png|jpe?g|svg|woff2?|ico|gif|webp|mp4)$/.test(n)))].slice(0,50);
    \\R.iframes=[...document.querySelectorAll('iframe')].slice(0,5).map(f=>{try{const x=new URL(f.src,location.href);return x.host+mk(x.pathname).replace(VT,'<vt>');}catch(e){return 'bad';}});
    \\R.metaHints=raw.filter(r=>/\/api\/frame\/[0-9a-f-]{36}\?/.test(r.u)).map(r=>({u:mk(r.u).slice(0,200),s:r.s,hints:sh(r.d),shape:desc(r.d,5)}));
    \\fu=([...document.querySelectorAll('iframe')].map(f=>f.src).find(x=>/^https:\/\/[0-9a-f-]{36}\.frame\.claudeusercontent\.com\//.test(x))||'');
    \\}catch(e){R.error=String(e&&e.message||e).slice(0,100);}
    \\post({kind:'aprobe3',msg:fu,diag:JSON.stringify(R)});})();
;
const ap_js4 =
    \\const R={stage:4,host:mk(location.host),path:mk(location.pathname).replace(VT,'<vt>'),ct:document.contentType};
    \\try{const h=document.documentElement.outerHTML;R.htmlLen=h.length;R.textLen=((document.body&&document.body.innerText)||'').length;R.scripts=document.scripts.length;
    \\R.srcs=[...document.scripts].slice(0,10).map(x=>x.src?mk(new URL(x.src,location.href).pathname).replace(VT,'<vt>'):'inline'+x.text.length);R.iframes=document.querySelectorAll('iframe').length;
    \\const r=await fetch(location.pathname,{credentials:'include'});R.refetch={status:r.status,len:(await r.text()).length};
    \\const w=await fetch('/_warmup',{credentials:'include'});R.warmup={status:w.status};
    \\}catch(e){R.error=String(e&&e.message||e).slice(0,100);}
    \\post({kind:'aprobe4',msg:'',diag:JSON.stringify(R)});})();
;
const ap_src1 = ap_lib ++ ap_js1;
const ap_src3 = ap_lib ++ ap_js3;
const ap_src4 = ap_lib ++ ap_js4;

var ap_busy = false;
/// The probe ran (or started) in this launch. MeowTerm Dev runs it once by itself before the first sync.
var ap_started = false;
var ap_gen: usize = 0;
var ap_s1: std.ArrayList(u8) = .empty;
var ap_s3: std.ArrayList(u8) = .empty;

/// Artifacts "..." menu > Probe claude.ai API. Step 1 loads the Artifacts page, then runs `ap_src1` on it; its answer
/// names a frame page, which is loaded for step 3 (`ap_src3`). Writes ~/Developer/tmp/meowterm-claudeweb-probe.json.
pub fn apiProbe() void {
    applog.info("claudeweb", "api probe: clicked (sync busy={}, probe busy={})", .{ busy, ap_busy });
    if (u.test_mode) return;
    if (ap_busy) return applog.info("claudeweb", "api probe: already running, click ignored", .{});
    if (busy) {
        applog.info("claudeweb", "api probe: cancelling the running sync first", .{});
        killPage();
        busy = false;
        gen += 1;
        resetGone();
    }
    const v = ensureView() orelse return applog.warn("claudeweb", "api probe: no web view", .{});
    ap_started = true;
    ap_busy = true;
    ap_gen += 1;
    ap_s1.clearRetainingCapacity();
    ap_s3.clearRetainingCapacity();
    ap_stage = 0;
    ap_next_len = 0;
    ap_start_ms = applog.nowMs();
    applog.info("claudeweb", "api probe: loading the Artifacts page", .{});
    say("Probing claude.ai API (up to 3 minutes)...", .{}, false);
    var ub: [200]u8 = undefined;
    load(v, siteUrl(&ub, "/artifacts"));
    u.onMainAfter(25_000, @ptrFromInt(ap_gen), apStage1);
    u.onMainAfter(195_000, @ptrFromInt(ap_gen), apTimeout);
    u.onMainAfter(5_000, @ptrFromInt(ap_gen), apTick);
}

/// 0: waiting for a page load. 1, 3, 4: a probe script runs in the page. Every wait and deadline is native (u.onMainAfter):
/// page timers are throttled in the hidden view.
var ap_stage: u8 = 0;
var ap_stage_ms: u64 = 0;
var ap_start_ms: u64 = 0;
var ap_next: [150]u8 = undefined;
var ap_next_len: usize = 0;
const ap_abort_js = "(()=>{const q=window.__apQ||[];const n=Date.now();q.forEach(r=>{if(!r.done&&n-r.t0>15000){r.done=true;try{r.ac.abort();}catch(e){}}});})()";

fn apBegin(n: u8, src: []const u8) void {
    ap_stage = n;
    ap_stage_ms = applog.nowMs();
    applog.info("claudeweb", "api probe: step {d} script starts ({d} s since start)", .{ n, (ap_stage_ms - ap_start_ms) / 1000 });
    evalJs(src);
}

fn apStage1(ctx: ?*anyopaque) callconv(.c) void {
    if (!ap_busy or @intFromPtr(ctx) != ap_gen) return;
    apBegin(1, ap_src1);
}

fn apStage3(ctx: ?*anyopaque) callconv(.c) void {
    if (!ap_busy or @intFromPtr(ctx) != ap_gen) return;
    apBegin(3, ap_src3);
}

fn apStage4(ctx: ?*anyopaque) callconv(.c) void {
    if (!ap_busy or @intFromPtr(ctx) != ap_gen) return;
    apBegin(4, ap_src4);
}

/// Every 5 s while the probe runs: aborts page requests older than 15 s (their page-side timer may be frozen) and moves
/// on when a step's script has answered nothing within its limit.
fn apTick(ctx: ?*anyopaque) callconv(.c) void {
    if (!ap_busy or @intFromPtr(ctx) != ap_gen) return;
    if (wv) |v| {
        eval_block = .{ .isa = &_NSConcreteGlobalBlock, .flags = 1 << 28, .invoke = &evalDone, .desc = &eval_desc };
        v.msgSend(void, "evaluateJavaScript:completionHandler:", .{ u.strn(ap_abort_js).value, &eval_block });
    }
    const limit: u64 = switch (ap_stage) {
        1 => 70_000,
        3 => 25_000,
        4 => 20_000,
        else => 0,
    };
    if (limit > 0 and applog.nowMs() - ap_stage_ms > limit) {
        const st = ap_stage;
        applog.warn("claudeweb", "api probe: step {d} script answered nothing after {d} s, moving on", .{ st, (applog.nowMs() - ap_stage_ms) / 1000 });
        ap_stage = 0;
        apAdvance(st, "");
        if (!ap_busy) return;
    }
    u.onMainAfter(5_000, ctx, apTick);
}

/// Step `from` is over (answered or given up): starts the next page load, or ends the probe.
fn apAdvance(from: u8, msg: []const u8) void {
    const v = wv orelse return apEnd("null");
    if (from == 1) {
        var next: []const u8 = ap_next[0..ap_next_len];
        if (apOkPath(msg)) next = msg;
        if (!apOkPath(next)) {
            applog.warn("claudeweb", "api probe: no frame page to open", .{});
            return apEnd("null");
        }
        applog.info("claudeweb", "api probe: step 1 done, loading the artifact page", .{});
        var ub: [300]u8 = undefined;
        load(v, siteUrl(&ub, next));
        u.onMainAfter(25_000, @ptrFromInt(ap_gen), apStage3);
    } else if (from == 3) {
        if (!apOkFrameUrl(msg)) {
            applog.warn("claudeweb", "api probe: no frame content url on the artifact page", .{});
            return apEnd("null");
        }
        applog.info("claudeweb", "api probe: step 3 done, loading the content frame", .{});
        load(v, msg);
        u.onMainAfter(15_000, @ptrFromInt(ap_gen), apStage4);
    } else apEnd("null");
}

/// Hard stop after 195 s: writes what was collected so far.
fn apTimeout(ctx: ?*anyopaque) callconv(.c) void {
    if (!ap_busy or @intFromPtr(ctx) != ap_gen) return;
    applog.warn("claudeweb", "api probe: watchdog after {d} s (step {d}), writing the partial result", .{ (applog.nowMs() - ap_start_ms) / 1000, ap_stage });
    apEnd("{\"error\":\"watchdog\"}");
}

fn apLogChunks(label: []const u8, s: []const u8) void {
    var i: usize = 0;
    while (i < s.len and i < 8 * 900) : (i += 900) applog.info("claudeweb", "probe {s}[{d}]: {s}", .{ label, i / 900, s[i..@min(s.len, i + 900)] });
}

fn apEnd(s4: []const u8) void {
    ap_busy = false;
    ap_stage = 0;
    const home = fsutil.home();
    var pb: [600]u8 = undefined;
    const p = fsutil.pathZ(&pb, "{s}/Developer/tmp/meowterm-claudeweb-probe.json", .{home}) orelse return;
    paths.makeParents(p);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.print(gpa, "{{\"time\":{d},\"stage1\":{s},\"stage3\":{s},\"stage4\":{s}}}", .{ fsutil.now(), if (ap_s1.items.len > 0) ap_s1.items else "null", if (ap_s3.items.len > 0) ap_s3.items else "null", s4 }) catch return;
    const ok = fsutil.writeAtomic(p, out.items);
    apLogChunks("s1", ap_s1.items);
    apLogChunks("s3", ap_s3.items);
    apLogChunks("s4", s4);
    applog.info("claudeweb", "api probe: written={} ({d} bytes) ~/Developer/tmp/meowterm-claudeweb-probe.json", .{ ok, out.items.len });
    say("API probe done: see meowterm-claudeweb-probe.json", .{}, true);
}

fn apOkPath(s: []const u8) bool {
    if (s.len < 2 or s.len > 150 or s[0] != '/') return false;
    for (s) |c| if (!(std.ascii.isAlphanumeric(c) or c == '/' or c == '-' or c == '_' or c == '.')) return false;
    return true;
}

/// https://<uuid>.frame.claudeusercontent.com/<path>: the page's own content frame, loaded only after this check.
fn apOkFrameUrl(s: []const u8) bool {
    const pre = "https://";
    const suf = ".frame.claudeusercontent.com/";
    if (s.len < pre.len + 36 + suf.len or s.len > 200 or !std.mem.startsWith(u8, s, pre)) return false;
    for (s[pre.len .. pre.len + 36]) |c| if (!(std.ascii.isHex(c) or c == '-')) return false;
    if (!std.mem.startsWith(u8, s[pre.len + 36 ..], suf)) return false;
    for (s[pre.len + 36 + suf.len - 1 ..]) |c| if (!(std.ascii.isAlphanumeric(c) or c == '/' or c == '-' or c == '_' or c == '.')) return false;
    return true;
}

fn apHandle(m: Msg) void {
    if (!ap_busy) return;
    if (std.mem.eql(u8, m.kind, "aprobe1p")) {
        ap_s1.clearRetainingCapacity();
        if (m.diag.len > 1 and m.diag[0] == '{') ap_s1.appendSlice(gpa, m.diag) catch {};
        if (apOkPath(m.path)) {
            @memcpy(ap_next[0..m.path.len], m.path);
            ap_next_len = m.path.len;
        }
        return applog.info("claudeweb", "api probe: step 1 progress: {s} ({d} bytes so far)", .{ m.msg[0..@min(m.msg.len, 80)], ap_s1.items.len });
    }
    if (std.mem.eql(u8, m.kind, "aprobe1") and ap_stage == 1) {
        ap_s1.clearRetainingCapacity();
        if (m.diag.len > 1 and m.diag[0] == '{') ap_s1.appendSlice(gpa, m.diag) catch {};
        apLogChunks("s1", ap_s1.items);
        ap_stage = 0;
        apAdvance(1, m.msg);
    } else if (std.mem.eql(u8, m.kind, "aprobe3") and ap_stage == 3) {
        if (m.diag.len > 1 and m.diag[0] == '{') ap_s3.appendSlice(gpa, m.diag) catch {};
        ap_stage = 0;
        apAdvance(3, m.msg);
    } else if (std.mem.eql(u8, m.kind, "aprobe4") and ap_stage == 4) {
        ap_stage = 0;
        apEnd(if (m.diag.len > 1 and m.diag[0] == '{') m.diag else "null");
    } else applog.warn("claudeweb", "api probe: ignored {s} (stage {d})", .{ m.kind[0..@min(m.kind.len, 20)], ap_stage });
}

fn evalJs(src: []const u8) void {
    const v = wv orelse return applog.warn("claudeweb", "no web view; script not injected", .{});
    eval_block = .{ .isa = &_NSConcreteGlobalBlock, .flags = 1 << 28, .invoke = &evalDone, .desc = &eval_desc };
    applog.info("claudeweb", "script injected ({d} bytes)", .{src.len});
    v.msgSend(void, "evaluateJavaScript:completionHandler:", .{ u.strn(src).value, &eval_block });
}

/// A page script with the site's host defined as `__H` (claude.ai, or the mock site in a test-mode check).
fn evalWithHost(src: []const u8) void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const lead = "(async()=>{";
    if (!std.mem.startsWith(u8, src, lead)) return;
    out.print(gpa, "{s}const __H='{s}';{s}", .{ lead, site_host, src[lead.len..] }) catch return;
    evalJs(out.items);
}

fn runScript() void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.appendSlice(gpa, js_head) catch return;
    out.appendSlice(gpa, site_host) catch return;
    out.appendSlice(gpa, js_known) catch return;
    knownConvsJson(&out) catch return;
    out.appendSlice(gpa, js_lib) catch return;
    out.appendSlice(gpa, js_body) catch return;
    evalJs(out.items);
}

fn runList() void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.appendSlice(gpa, js_head) catch return;
    out.appendSlice(gpa, site_host) catch return;
    out.appendSlice(gpa, js_known) catch return;
    fpsJson(&out) catch return;
    out.appendSlice(gpa, js_lib) catch return;
    out.appendSlice(gpa, js_list["(async()=>{".len..]) catch return;
    evalJs(out.items);
}

/// The hidden page is given time to make its own calls before the list script reads what the hook recorded: the wait
/// ends when no /api call was made or is pending for 4 s (the tick script reports it once a second, from Zig, because
/// page timers are throttled in a hidden view), or after 40 s. Then the script of the current phase runs.
var settling = false;
var settle_ms: u64 = 0;
var probed_ct = false;
var probe_id: [80]u8 = undefined;
var probe_id_len: usize = 0;
var probe_conv: [80]u8 = undefined;
var probe_conv_len: usize = 0;

fn settleThen() void {
    settling = true;
    settle_ms = applog.nowMs();
    tickSettle(@ptrFromInt(gen));
}

fn tickSettle(ctx: ?*anyopaque) callconv(.c) void {
    if (!busy or @intFromPtr(ctx) != gen or !settling) return;
    if (applog.nowMs() - settle_ms >= 40_000) {
        applog.warn("claudeweb", "net: page still busy after 40 s: continuing", .{});
        return settleEnd();
    }
    const v = wv orelse return settleEnd();
    eval_block = .{ .isa = &_NSConcreteGlobalBlock, .flags = 1 << 28, .invoke = &evalDone, .desc = &eval_desc };
    v.msgSend(void, "evaluateJavaScript:completionHandler:", .{ u.strn(tick_js).value, &eval_block });
    u.onMainAfter(1_000, ctx, tickSettle);
}

fn settleEnd() void {
    if (!settling) return;
    settling = false;
    applog.info("claudeweb", "net: page settled after {d} ms", .{applog.nowMs() - settle_ms});
    if (phase == .probe) runProbe() else runList();
}

/// True while the sync waits for the page it just asked the web view to load. The page's own "finished" event runs the
/// script (`navDone`); `runAgain` after 30 s is the fallback, so a slow load is not mistaken for a failed one.
var await_load = false;

fn awaitLoad() void {
    await_load = true;
    u.onMainAfter(30_000, @ptrFromInt(gen), runAgain);
}

fn runAfterLoad(ctx: ?*anyopaque) callconv(.c) void {
    if (!busy or @intFromPtr(ctx) != gen or !await_load) return;
    runAgain(ctx);
}

fn runAgain(ctx: ?*anyopaque) callconv(.c) void {
    if (!busy or @intFromPtr(ctx) != gen or !await_load) return;
    await_load = false;
    applog.info("claudeweb", "run again (phase {s})", .{@tagName(phase)});
    switch (phase) {
        .a => runScript(),
        .list => settleThen(),
        .probe => settleThen(),
    }
}

/// Every 15 s while a sync runs: says how long the page has been silent, so a hang shows in the log before the timeout.
fn stallCheck(ctx: ?*anyopaque) callconv(.c) void {
    if (!busy or @intFromPtr(ctx) != gen) return;
    const quiet = (applog.nowMs() - last_msg_ms) / 1000;
    stall_ticks +%= 1;
    if (stall_ticks % 3 == 0) applog.info("claudeweb", "waiting: phase {s}, page silent for {d} s, {d} s since sync start", .{ @tagName(phase), quiet, (applog.nowMs() - sync_started_ms) / 1000 });
    // Watchdog from outside the page (its own timers may be throttled while the view is hidden): a request with no
    // answer for 25 s is aborted, so that artifact fails and the run goes on. Still silent 40 s later: the run ends.
    if (quiet >= 25 and !await_load and quiet < 65) {
        if (!aborted_at_quiet or quiet >= last_abort_quiet + 25) {
            applog.warn("claudeweb", "request timeout (watchdog): page silent for {d} s, aborting pending requests", .{quiet});
            abortPage();
            aborted_at_quiet = true;
            last_abort_quiet = quiet;
        }
    } else if (quiet >= 65 and !await_load) {
        applog.warn("claudeweb", "page silent for {d} s after abort: ending the run", .{quiet});
        abortPage();
        writeDiag("stalled");
        return fail("claude.ai did not answer. Try Sync again.", .{});
    }
    if (quiet < 25) aborted_at_quiet = false;
    u.onMainAfter(5_000, ctx, stallCheck);
}

var stall_ticks: u32 = 0;
var aborted_at_quiet = false;
var last_abort_quiet: u64 = 0;

/// Aborts every request the page script has pending and makes the script drop its later messages.
fn abortPage() void {
    const v = wv orelse return;
    v.msgSend(void, "evaluateJavaScript:completionHandler:", .{ u.strn("(()=>{if(window.__mtAcs){window.__mtAcs.forEach(a=>{try{a.abort();}catch(e){}});window.__mtAcs.clear();}})()").value, &eval_block });
}

/// Stops the running script for good (cancel, timeout): pending requests abort and the script posts nothing more.
fn killPage() void {
    const v = wv orelse return;
    v.msgSend(void, "evaluateJavaScript:completionHandler:", .{ u.strn("(()=>{window.__mtRun=-1;if(window.__mtAcs){window.__mtAcs.forEach(a=>{try{a.abort();}catch(e){}});window.__mtAcs.clear();}})()").value, &eval_block });
}

fn timedOut(ctx: ?*anyopaque) callconv(.c) void {
    if (!busy or @intFromPtr(ctx) != gen) return;
    applog.warn("claudeweb", "timeout after {d} ms in phase {s}: no answer from the page", .{ applog.nowMs() - sync_started_ms, @tagName(phase) });
    writeDiag("timeout");
    killPage();
    fail("claude.ai sync timed out (no answer from the page). Diagnostics saved.", .{});
}

fn probeRun(_: ?*anyopaque) callconv(.c) void {
    applog.info("claudeweb", "probe: asking the page for the account's organizations", .{});
    evalWithHost(js_probe);
}

var probed = false;
var was_signed_in = false;
var auto_run = false;

/// True when a claude.ai session is known (this launch's probe or sync, else the last launch's result).
pub fn isSignedIn() bool {
    return signed_in orelse was_signed_in;
}

/// Opens the sign-in window's page in the background and asks claude.ai whether a session exists. Once per launch, and
/// only when a sign-in happened before, so the web view is not started for people who never use claude.ai.
pub fn probe() void {
    if (u.test_mode) return;
    if (probed or busy) return;
    loadState();
    if (!was_signed_in) return;
    probed = true;
    const v = ensureView() orelse return;
    if (v.getProperty(objc.Object, "URL").value == null) {
        var ub: [120]u8 = undefined;
        load(v, siteUrl(&ub, "/"));
        u.onMainAfter(6000, null, probeRun);
    } else probeRun(null);
}

fn setSignedIn(on: bool) void {
    signed_in = on;
    if (was_signed_in != on) {
        was_signed_in = on;
        saveState();
    }
    if (redraw) |f| f();
}

/// Called with the closing sign-in window: a sync runs by itself, so the user need not find the Sync button.
fn windowClosed(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    u.onMainAfter(700, null, autoSync);
}

fn autoSync(_: ?*anyopaque) callconv(.c) void {
    if (u.test_mode) return;
    if (busy) return;
    start(true, false, true);
    auto_run = true;
}

// Sync

/// What a run is for. The manual Sync button is a full resync. A check is incremental: it downloads only what changed.
/// `quiet` runs show nothing (no "Syncing..." text, no notes) unless something changed. `prompt`: a deletion
/// confirmation may be shown (not from the background timer).
var full_run = false;
var quiet_run = false;
var prompt_ok = true;
var route: []const u8 = "list";
var listed_n: usize = 0;
var unchanged_n: usize = 0;
var failed_n: usize = 0;
var failnote_buf: [200]u8 = undefined;
var failnote_len: usize = 0;
/// True while a run that shows UI is in progress (the Artifacts page's "Syncing..." label and menu text).
pub fn showBusy() bool {
    return busy and !quiet_run;
}

/// What the sidebar shows: any run, background included.
pub const RunState = enum { idle, checking, syncing };
pub fn runState() RunState {
    if (!busy) return .idle;
    return if (quiet_run and !full_run) .checking else .syncing;
}
/// True when the last finished run was a background check (the sidebar says "checked ..." instead of the bare age).
pub var last_was_check = false;
/// When the Sync button was last clicked (for the brief pressed look).
pub var clicked_ms: u64 = 0;

fn redrawLater(_: ?*anyopaque) callconv(.c) void {
    if (redraw) |f| f();
}

/// The Sync button: a full resync (every artifact and conversation is read again). During a background check the
/// check is cancelled and the full sync starts at once; during a visible sync the click is noted and nothing restarts.
pub fn sync() void {
    clicked_ms = applog.nowMs();
    applog.info("claudeweb", "sync click received (state {s})", .{@tagName(runState())});
    if (redraw) |f| {
        f();
        u.onMainAfter(260, null, redrawLater);
    }
    if (busy) {
        if (run_is_bg) {
            applog.info("claudeweb", "background check cancelled: a full sync was asked for", .{});
            abortRun();
        } else {
            applog.info("claudeweb", "sync click ignored: a sync is already running (started {d} s ago)", .{(applog.nowMs() - sync_started_ms) / 1000});
            say("Sync already running...", .{}, false);
            return;
        }
    }
    start(true, false, true);
}

/// True while the run in progress began as a background check (the nav pass turns `quiet_run` off, this stays).
var run_is_bg = false;

/// Stops the run in progress for good: the page script, the page-navigation pass and its timers.
fn abortRun() void {
    killPage();
    nav_active = false;
    nav_ctr += 1;
    busy = false;
    auto_run = false;
    gen += 1;
    resetGone();
    if (redraw) |f| f();
}

/// The Cancel entry of the Artifacts menu: stops a visible sync; what was read stays stored.
pub fn cancel() void {
    if (!busy) return;
    applog.info("claudeweb", "sync cancelled by the user after {d} s", .{(applog.nowMs() - sync_started_ms) / 1000});
    abortRun();
    say("Sync cancelled.", .{}, true);
}

/// "Reading artifact N of M..." while the page-navigation pass runs, else null.
pub fn progressText(buf: []u8, short: bool) ?[]const u8 {
    if (!busy or !nav_active) return null;
    const n = @min(nav_i + 1, nav_q.items.len);
    return (if (short) std.fmt.bufPrint(buf, "Reading {d} of {d}...", .{ n, nav_q.items.len }) else std.fmt.bufPrint(buf, "Reading artifact {d} of {d}...", .{ n, nav_q.items.len })) catch null;
}

fn start(full: bool, quiet_mode: bool, prompt: bool) void {
    if (busy) return;
    // A background check never interrupts the API probe. A Sync click does: the probe is diagnostic only.
    if (ap_busy) {
        if (quiet_mode) return applog.info("claudeweb", "check waits: the api probe is running", .{});
        applog.info("claudeweb", "api probe cancelled: a Sync click asked for a full sync", .{});
        ap_busy = false;
        ap_gen += 1;
        ap_stage = 0;
    }
    // MeowTerm Dev: the API probe runs once, before the first background check of a launch. A Sync click skips it.
    if (comptime build_options.dev) if (!ap_started and isSignedIn()) {
        if (quiet_mode) {
            applog.info("claudeweb", "api probe: starting by itself before the first check", .{});
            return apiProbe();
        }
        ap_started = true;
        applog.info("claudeweb", "api probe skipped: a Sync click asked for a full sync", .{});
    };
    const v = ensureView() orelse {
        applog.err("claudeweb", "sync: WKWebView class is not available", .{});
        if (!quiet_mode) say("Web view is not available.", .{}, true);
        return;
    };
    loadState();
    if (full) clearNavBad();
    busy = true;
    full_run = full;
    quiet_run = quiet_mode;
    run_is_bg = quiet_mode and !full;
    prompt_ok = prompt;
    route = "list";
    listed_n = 0;
    unchanged_n = 0;
    failed_n = 0;
    failnote_len = 0;
    retried = false;
    await_load = false;
    wrote = 0;
    phase = .list;
    gen += 1;
    diag_a.clearRetainingCapacity();
    stat_a_len = 0;
    resetRun();
    sync_started_ms = applog.nowMs();
    last_check_ms = sync_started_ms;
    last_msg_ms = sync_started_ms;
    stall_ticks = 0;
    aborted_at_quiet = false;
    u.onMainAfter(5_000, @ptrFromInt(gen), stallCheck);
    const cur = v.getProperty(objc.Object, "URL");
    auto_run = quiet_mode;
    applog.info("claudeweb", "run start (gen {d}, {s}, {s}, fingerprints {d}, page {s}, timeout {d} ms)", .{
        gen, if (full) "full" else "check", if (quiet_mode) "background" else "visible", fps.count(), if (cur.value == null) "none" else "loaded", sync_timeout_ms,
    });
    if (!quiet_mode) say("Syncing claude.ai...", .{}, false);
    if (redraw) |f| f();
    u.onMainAfter(sync_timeout_ms, @ptrFromInt(gen), timedOut);
    probed_ct = false;
    settleThen();
}

fn resetRun() void {
    navClear();
    staleClear();
    refreshed_convs.clearRetainingCapacity();
    refreshed_keys.clearRetainingCapacity();
    for (gone_keys.items) |k| gpa.free(k);
    gone_keys.clearRetainingCapacity();
}

fn fail(comptime fmt: []const u8, args: anytype) void {
    applog.warn("claudeweb", "check failed after {d} ms (phase {s}, route {s})", .{ applog.nowMs() - sync_started_ms, @tagName(phase), route });
    busy = false;
    auto_run = false;
    err_streak +|= 1;
    // Back off: skip 1, 3, 7, then 12 scheduled checks after consecutive failures.
    skip_ticks = @min((@as(u32, 1) << @intCast(@min(err_streak, 4))) - 1, 12);
    resetGone();
    if (redraw) |f| f();
    if (quiet_run) {
        var b: [158]u8 = undefined;
        applog.info("claudeweb", "background check failed: {s} (next in {d} tick(s))", .{ std.fmt.bufPrint(&b, fmt, args) catch "error", skip_ticks });
        return;
    }
    say(fmt, args, true);
}

/// ~/Developer/tmp/meowterm-claudeweb-diag.json: HTTP statuses, counts and JSON key names from the last sync. The page
/// script never puts message text, tokens or cookies in it. `outcome` says how the sync ended.
fn writeDiag(outcome: []const u8) void {
    const home = fsutil.home();
    var pb: [600]u8 = undefined;
    const p = fsutil.pathZ(&pb, "{s}/Developer/tmp/meowterm-claudeweb-diag.json", .{home}) orelse return;
    paths.makeParents(p);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.print(gpa, "{{\"time\":{d},\"outcome\":\"{s}\",\"a\":{s},\"b\":{s}}}", .{
        fsutil.now(), outcome,
        if (diag_a.items.len > 0) diag_a.items else "null",
        if (diag_b.items.len > 0) diag_b.items else "null",
    }) catch return;
    const ok = fsutil.writeAtomic(p, out.items);
    applog.info("claudeweb", "diagnostics file written={} outcome={s} ({d} bytes)", .{ ok, outcome, out.items.len });
}

var diag_b: std.ArrayList(u8) = .empty;

fn keepDiag(list: *std.ArrayList(u8), d: []const u8) void {
    list.clearRetainingCapacity();
    // Only text the script built from JSON.stringify of its own object: it must be one JSON object.
    if (d.len > 1 and d[0] == '{' and d[d.len - 1] == '}') list.appendSlice(gpa, d) catch {};
}

/// The list route found nothing usable: read the conversations instead (the old route).
fn startA(note: []const u8) void {
    // The frame list answered once: its failure is a failed check (with back-off), never a reason to walk conversations.
    if (phase == .list and std.mem.startsWith(u8, list_path_buf[0..list_path_len], "/api/frame/artifacts")) {
        applog.warn("claudeweb", "frame list failed ({s}); conversations are not used once the frame list worked", .{note[0..@min(note.len, 80)]});
        return fail("The claude.ai artifact list did not answer: {s}.", .{note[0..@min(note.len, 60)]});
    }
    phase = .a;
    route = "conversations";
    gen += 1;
    retried = false;
    await_load = false;
    applog.info("claudeweb", "fallback: conversations ({s})", .{note[0..@min(note.len, 80)]});
    if (!quiet_run) say("Artifacts list: {s}. Reading conversations...", .{note[0..@min(note.len, 70)]}, false);
    u.onMainAfter(5_000, @ptrFromInt(gen), stallCheck);
    u.onMainAfter(sync_timeout_ms, @ptrFromInt(gen), timedOut);
    runScript();
}

fn statA(m: Msg) void {
    const t = if (m.kind.len > 0 and std.mem.eql(u8, m.kind, "error"))
        std.fmt.bufPrint(&stat_a, "{s}", .{m.err[0..@min(m.err.len, 70)]}) catch ""
    else
        std.fmt.bufPrint(&stat_a, "org {d}, {d} chats, {d} artifacts", .{ m.org_status, m.nconv, m.nart }) catch "";
    stat_a_len = t.len;
}

/// One log line per script message: its kind and the counts it carries. Never message text or titles.
fn logMessage(m: Msg) void {
    const k = m.kind;
    if (std.mem.eql(u8, k, "quiet")) return;
    if (std.mem.eql(u8, k, "start") or std.mem.eql(u8, k, "lstart")) return applog.info("claudeweb", "script running in page: {s}", .{m.msg[0..@min(m.msg.len, 120)]});
    if (std.mem.eql(u8, k, "req")) return applog.info("claudeweb", "http request: {s}", .{m.msg[0..@min(m.msg.len, 160)]});
    if (std.mem.eql(u8, k, "call") and std.mem.endsWith(u8, m.msg, "timeout 20s")) return applog.warn("claudeweb", "request timeout (20 s): {s}", .{m.msg[0..@min(m.msg.len, 160)]});
    if (std.mem.eql(u8, k, "call")) return applog.info("claudeweb", "http call: {s}", .{m.msg[0..@min(m.msg.len, 300)]});
    if (std.mem.eql(u8, k, "net")) return applog.info("claudeweb", "net: {s}", .{m.msg[0..@min(m.msg.len, 900)]});
    if (std.mem.eql(u8, k, "conv")) return applog.info("claudeweb", "message conv: {d} artifact(s)", .{m.artifacts.len});
    if (std.mem.eql(u8, k, "done")) return applog.info("claudeweb", "message done: org HTTP {d}, list HTTP {d}, {d} conversations, {d} read, {d} artifacts, {d} listed, {d} failed", .{ m.org_status, m.list_status, m.nconv, m.nread, m.nart, m.listed.len, m.failed.len });
    if (std.mem.eql(u8, k, "litem")) return applog.info("claudeweb", "message litem: {d} version(s)", .{if (m.item) |i| i.versions.len else 0});
    if (std.mem.eql(u8, k, "ldone")) return applog.info("claudeweb", "message ldone: org HTTP {d}, {d} page(s), {d} listed, {d} unchanged by list, {d} downloaded, {d} failed ({s}), count {d}, complete={}", .{ m.org_status, m.pages, m.listed.len, m.nread, m.nart, m.failed.len, m.failnote[0..@min(m.failnote.len, 200)], m.count, m.complete });
    if (std.mem.eql(u8, k, "lempty")) return applog.info("claudeweb", "message lempty: list endpoints gave no artifacts (org HTTP {d}, last HTTP {d}, count {d}, {d} page(s), {d} item(s) read)", .{ m.org_status, m.list_status, m.count, m.pages, m.nitems });
    if (std.mem.eql(u8, k, "probe")) return applog.info("claudeweb", "message probe: org HTTP {d}, {d} organization(s)", .{ m.org_status, m.nconv });
    if (std.mem.eql(u8, k, "error")) return applog.warn("claudeweb", "message error: {s} (org HTTP {d}, list HTTP {d})", .{ m.msg[0..@min(m.msg.len, 120)], m.org_status, m.list_status });
    applog.info("claudeweb", "message {s}", .{k[0..@min(k.len, 40)]});
}

fn handle(text: []const u8) void {
    const parsed = std.json.parseFromSlice(Msg, gpa, text, .{ .ignore_unknown_fields = true }) catch {
        applog.warn("claudeweb", "script message is not the expected JSON ({d} bytes)", .{text.len});
        if (busy) fail("claude.ai answered in a format MeowTerm does not know.", .{});
        return;
    };
    defer parsed.deinit();
    const m = parsed.value;
    logMessage(m);
    last_msg_ms = applog.nowMs();
    if (std.mem.eql(u8, m.kind, "start") or std.mem.eql(u8, m.kind, "lstart") or std.mem.eql(u8, m.kind, "call") or std.mem.eql(u8, m.kind, "req") or std.mem.eql(u8, m.kind, "net")) return;
    if (std.mem.startsWith(u8, m.kind, "aprobe")) return apHandle(m);
    if (std.mem.eql(u8, m.kind, "probe")) {
        if (m.org_status == 200 and m.nconv > 0) setSignedIn(true) else if (m.org_status == 401 or m.org_status == 403) setSignedIn(false);
        // MeowTerm Dev: signed in at launch, so the API probe runs by itself (before any sync).
        if (comptime build_options.dev) if (!ap_started and !busy and !ap_busy and m.org_status == 200) apiProbe();
        return;
    }
    if (!busy) return;
    if (std.mem.eql(u8, m.kind, "quiet")) {
        if (settling and (m.idle < 0 or (m.idle >= 4000 and m.pending <= 0))) {
            applog.info("claudeweb", "net: page made {d} recorded /api call(s), idle {d} ms", .{ m.nconv, m.idle });
            settleEnd();
        }
        return;
    }
    if (std.mem.eql(u8, m.kind, "purge")) return purgeSkillRows(m.listed);
    if (std.mem.eql(u8, m.kind, "fcontent")) return navGot(m);
    if (std.mem.eql(u8, m.kind, "ctfound")) return ctFound(m);
    if (std.mem.eql(u8, m.kind, "needload")) {
        // The web view is not on claude.ai yet (first use, or it was left elsewhere): load it, then run once more.
        if (retried) return if (phase == .list) startA("the Artifacts page did not load") else fail("Could not open claude.ai.", .{});
        retried = true;
        var ub: [120]u8 = undefined;
        if (wv) |v| load(v, siteUrl(&ub, if (phase == .list) "/artifacts" else "/"));
        awaitLoad();
    } else if (std.mem.eql(u8, m.kind, "error")) {
        if (phase == .a) keepDiag(&diag_a, m.diag) else keepDiag(&diag_b, m.diag);
        if (std.mem.eql(u8, m.msg, "signed_out")) {
            setSignedIn(false);
            writeDiag("signed_out");
            const reopen = !auto_run;
            fail("Not signed in to claude.ai. Sign in, then close the window.", .{});
            if (reopen) signIn();
        } else if (phase == .list) {
            statA(m);
            writeDiag("list_error");
            startA(stat_a[0..stat_a_len]);
        } else {
            statA(m);
            writeDiag("a_error");
            fail("claude.ai sync failed: {s}. See diag file.", .{stat_a[0..stat_a_len]});
        }
    } else if (std.mem.eql(u8, m.kind, "lempty")) {
        keepDiag(&diag_b, m.diag);
        if (m.org_status == 200) setSignedIn(true);
        writeDiag("list_empty");
        startA("no artifacts listed");
    } else if (std.mem.eql(u8, m.kind, "litem")) {
        if (m.item) |it| writeItem(it);
    } else if (std.mem.eql(u8, m.kind, "ldone")) {
        keepDiag(&diag_b, m.diag);
        if (m.org_status == 200) setSignedIn(true);
        finishList(m);
    } else if (std.mem.eql(u8, m.kind, "conv")) {
        writeConv(m);
    } else if (std.mem.eql(u8, m.kind, "done")) {
        keepDiag(&diag_a, m.diag);
        statA(m);
        if (m.org_status == 200) setSignedIn(true);
        writeDiag("a_ok");
        finish(m);
    }
}

fn extOf(a: ArtMsg) []const u8 {
    const t = a.type orelse "";
    if (std.mem.eql(u8, t, "text/html")) return "html";
    if (std.mem.eql(u8, t, "image/svg+xml")) return "svg";
    if (std.mem.eql(u8, t, "text/markdown")) return "md";
    if (std.mem.eql(u8, t, "application/vnd.ant.react")) return "jsx";
    if (std.mem.eql(u8, t, "application/vnd.ant.mermaid")) return "mmd";
    const src = if (std.mem.eql(u8, t, "file")) std.fs.path.extension(a.id) else if (std.mem.eql(u8, t, "application/vnd.ant.code")) (a.language orelse "") else "";
    const e = std.mem.trimStart(u8, src, ".");
    if (e.len > 0 and e.len <= 8 and art.safeName(e) and !std.mem.eql(u8, e, "json")) return e;
    return "txt";
}

fn keyOf(buf: *[13]u8, conv: []const u8, id: []const u8) []const u8 {
    var seed: [300]u8 = undefined;
    const s = std.fmt.bufPrint(&seed, "{s}/{s}", .{ conv, id }) catch conv;
    const h = art.hashHex(s);
    buf[0] = 'w';
    @memcpy(buf[1..13], h[0..12]);
    return buf[0..13];
}

fn markSeen(map: *std.StringHashMapUnmanaged(void), k: []const u8) void {
    if (map.contains(k)) return;
    const d = gpa.dupe(u8, k) catch return;
    map.put(gpa, d, {}) catch gpa.free(d);
}

fn writeConv(m: Msg) void {
    if (!okChars(m.uuid)) return;
    markSeen(&refreshed_convs, m.uuid);
    var ub: [120]u8 = undefined;
    const url = std.fmt.bufPrint(&ub, "https://claude.ai/chat/{s}", .{m.uuid}) catch return;
    writeArts(m.uuid, m.artifacts, url, null, null, false);
}

/// `prior`: the stored meta of this artifact when `arts` holds only its newest content (the list route): its versions
/// are kept and the new content is added as the next one.
fn writeArts(conv: []const u8, arts: []const ArtMsg, url: []const u8, prior: ?artscan.ClaudeWebMeta, force_key: ?[]const u8, stub: bool) void {
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return;
    for (arts) |a| {
        if (a.versions.len == 0 or a.id.len == 0 or a.id.len > 200) continue;
        var kb: [13]u8 = undefined;
        const key = force_key orelse keyOf(&kb, conv, a.id);
        markSeen(&refreshed_keys, key);
        const ext = extOf(a);
        var dpb: [700]u8 = undefined;
        const meta_p = fsutil.pathZ(&dpb, "{s}/artifact-claudeweb/{s}/meta.json", .{ sd, key }) orelse continue;
        paths.makeParents(meta_p);
        var vers: std.ArrayList(artscan.ClaudeWebVersion) = .empty;
        defer {
            for (vers.items) |v| gpa.free(v.file);
            vers.deinit(gpa);
        }
        var ok = true;
        var off: usize = 0;
        if (prior) |pm| if (pm.versions.len < 50) {
            for (pm.versions) |pv| vers.append(gpa, .{ .file = gpa.dupe(u8, pv.file) catch continue, .at = pv.at }) catch continue;
            off = vers.items.len;
        };
        for (a.versions, 0..) |v, i| {
            if (v.content.len == 0 or v.content.len > (8 << 20)) continue;
            var fb: [64]u8 = undefined;
            const fname = std.fmt.bufPrint(&fb, "v{d}.{s}", .{ off + i + 1, ext }) catch continue;
            var fpb: [760]u8 = undefined;
            const fp = fsutil.pathZ(&fpb, "{s}/artifact-claudeweb/{s}/{s}", .{ sd, key, fname }) orelse continue;
            if (!fsutil.writeAtomic(fp, v.content)) {
                ok = false;
                break;
            }
            const at = if (v.at) |s| session_files.parseIso(s) else 0;
            vers.append(gpa, .{ .file = gpa.dupe(u8, fname) catch continue, .at = at }) catch continue;
        }
        if (!ok or vers.items.len <= off) continue;
        // The newest version is also `content.<ext>`.
        const last = a.versions[a.versions.len - 1].content;
        var cpb: [760]u8 = undefined;
        const cp = fsutil.pathZ(&cpb, "{s}/artifact-claudeweb/{s}/content.{s}", .{ sd, key, ext }) orelse continue;
        if (!fsutil.writeAtomic(cp, last)) continue;
        const meta = artscan.ClaudeWebMeta{
            .conv = conv,
            .artifact = a.id,
            .title = a.title orelse a.id,
            .ext = ext,
            .created = vers.items[0].at,
            .updated = vers.items[vers.items.len - 1].at,
            .url = url,
            .versions = vers.items,
            .stub = stub,
        };
        const json = std.json.Stringify.valueAlloc(gpa, meta, .{}) catch continue;
        defer gpa.free(json);
        if (fsutil.writeAtomic(meta_p, json)) {
            wrote += 1;
            applog.info("claudeweb", "stored artifact {s}: {d} version(s), content.{s}, folder artifact-claudeweb/{s}", .{ key, vers.items.len, ext, key });
        } else applog.warn("claudeweb", "could not write meta.json for artifact {s}", .{key});
    }
}

fn normType(real: bool, t: []const u8) []const u8 {
    if (!real) return "text/markdown";
    const exact = [_][]const u8{ "text/html", "image/svg+xml", "text/markdown", "application/vnd.ant.react", "application/vnd.ant.mermaid", "application/vnd.ant.code", "file" };
    for (exact) |e| if (std.mem.eql(u8, t, e)) return t;
    if (std.mem.indexOf(u8, t, "html") != null) return "text/html";
    if (std.mem.indexOf(u8, t, "svg") != null) return "image/svg+xml";
    if (std.mem.indexOf(u8, t, "markdown") != null or std.mem.eql(u8, t, "doc") or std.mem.eql(u8, t, "docs") or std.mem.eql(u8, t, "document")) return "text/markdown";
    if (std.mem.indexOf(u8, t, "react") != null) return "application/vnd.ant.react";
    if (std.mem.indexOf(u8, t, "mermaid") != null) return "application/vnd.ant.mermaid";
    return "";
}

/// A row left by the conversation walk (`conv` is a real conversation id). A listed artifact with the same conversation
/// and title (else the same title, when only one row has it) takes over that row's folder, so its stars, tags and folder
/// stay and no second row appears.
const Stale = struct { key: [13]u8, conv: []u8, title: []u8, used: bool = false };
var stale: std.ArrayList(Stale) = .empty;
var stale_ready = false;

fn staleClear() void {
    for (stale.items) |s| {
        gpa.free(s.conv);
        gpa.free(s.title);
    }
    stale.clearRetainingCapacity();
    stale_ready = false;
}

fn staleBuild() void {
    if (stale_ready) return;
    stale_ready = true;
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return;
    var base_b: [700]u8 = undefined;
    const base = fsutil.pathZ(&base_b, "{s}/artifact-claudeweb", .{sd}) orelse return;
    var names = fsutil.listDir(gpa, base);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |key| {
        if (key.len != 13 or !art.safeName(key)) continue;
        var mpb: [800]u8 = undefined;
        const mp = fsutil.pathZ(&mpb, "{s}/{s}/meta.json", .{ base, key }) orelse continue;
        const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse continue;
        defer gpa.free(mb);
        const pm = std.json.parseFromSlice(struct { conv: []const u8 = "", title: []const u8 = "" }, gpa, mb, .{ .ignore_unknown_fields = true }) catch continue;
        defer pm.deinit();
        if (pm.value.conv.len == 0 or std.mem.eql(u8, pm.value.conv, list_conv)) continue;
        const c = gpa.dupe(u8, pm.value.conv) catch continue;
        const t = gpa.dupe(u8, pm.value.title) catch {
            gpa.free(c);
            continue;
        };
        var k: [13]u8 = undefined;
        @memcpy(&k, key[0..13]);
        stale.append(gpa, .{ .key = k, .conv = c, .title = t }) catch {
            gpa.free(c);
            gpa.free(t);
        };
    }
    applog.info("claudeweb", "conversation rows that a list row may replace: {d}", .{stale.items.len});
}

fn staleFind(conv: ?[]const u8, title: []const u8) ?usize {
    staleBuild();
    const tt = std.mem.trim(u8, title, " \t\r\n");
    if (tt.len == 0) return null;
    if (conv) |c| for (stale.items, 0..) |s, i| {
        if (!s.used and std.mem.eql(u8, s.conv, c) and std.ascii.eqlIgnoreCase(std.mem.trim(u8, s.title, " \t\r\n"), tt)) return i;
    };
    var hit: ?usize = null;
    for (stale.items, 0..) |s, i| {
        if (s.used or !std.ascii.eqlIgnoreCase(std.mem.trim(u8, s.title, " \t\r\n"), tt)) continue;
        if (hit != null) return null;
        hit = i;
    }
    return hit;
}

fn keyExists(key: []const u8) bool {
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return false;
    var pb: [800]u8 = undefined;
    const mp = fsutil.pathZ(&pb, "{s}/artifact-claudeweb/{s}/meta.json", .{ sd, key }) orelse return false;
    return fsutil.readFile(gpa, mp, 1 << 20) != null;
}

/// One artifact from the list route: compared with its stored fingerprint and written only when new or changed. An
/// artifact whose content could not be read still gets a row (a note with the link to claude.ai).
/// Round AB stored the account's Claude skills (list-skills) as artifacts. `ids` are the skill ids the account lists now:
/// a row MeowTerm made from the list route (stub, same key) with one of those ids is removed. Real artifacts, Kiro rows
/// and rows from conversations are never touched.
fn purgeSkillRows(ids: []const Listed) void {
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return;
    if (std.mem.indexOfScalar(u8, sd, '\'') != null) return;
    var n: usize = 0;
    for (ids) |l| {
        if (!okChars(l.uuid) or l.uuid.len > 64) continue;
        var kb: [13]u8 = undefined;
        const key = keyOf(&kb, list_conv, l.uuid);
        if (!keyExists(key)) continue;
        var al: std.heap.ArenaAllocator = .init(gpa);
        defer al.deinit();
        const old = readPrior(al.allocator(), key) orelse continue;
        if (!old.stub) continue;
        var cb: [900]u8 = undefined;
        const cmd = std.fmt.bufPrintSentinel(&cb, "/bin/rm -rf '{s}/artifact-claudeweb/{s}'", .{ sd, key }, 0) catch continue;
        if (fsutil.runShell(gpa, cmd, 64)) |o| {
            gpa.free(o);
            n += 1;
            if (fps.fetchRemove(l.uuid)) |kv| {
                gpa.free(kv.key);
                gpa.free(kv.value);
            }
        }
    }
    applog.info("claudeweb", "skills cleanup: {d} skill(s) listed, {d} wrong row(s) removed", .{ ids.len, n });
    if (n > 0) wrote += 1;
}

fn writeItem(it: LItem) void {
    if (!okChars(it.id) or it.id.len > 64) return;
    var al: std.heap.ArenaAllocator = .init(gpa);
    defer al.deinit();
    const a = al.allocator();
    var href: []const u8 = "https://claude.ai/artifacts";
    if (it.href) |h| {
        if (std.mem.startsWith(u8, h, "/")) href = std.fmt.allocPrint(a, "https://claude.ai{s}", .{h}) catch href else if (std.mem.startsWith(u8, h, "https://claude.ai/")) href = h;
    } else if (it.conv) |c| {
        if (okChars(c)) href = std.fmt.allocPrint(a, "https://claude.ai/chat/{s}", .{c}) catch href;
    }
    if (href.len > 280) href = "https://claude.ai/artifacts";
    const title = it.title orelse it.id;
    var real = false;
    for (it.versions) |v| if (v.content.len > 0) {
        real = true;
    };
    if (!real) navAdd(it);
    var kind = it.type orelse "";
    if (real and kind.len == 0) {
        const c0 = std.mem.trimStart(u8, it.versions[it.versions.len - 1].content, " \t\r\n");
        if (std.mem.startsWith(u8, c0, "<!DOCTYPE") or std.mem.startsWith(u8, c0, "<html") or std.mem.startsWith(u8, c0, "<!doctype")) kind = "text/html";
    }
    // Without content: a small note with the link (its hash is stable, so it is written once). A conversation row that
    // already holds this artifact's content is kept instead of being replaced by the note.
    if (!real) {
        if (staleFind(it.conv, title) != null) {
            unchanged_n += 1;
            return;
        }
    }
    const note = std.fmt.allocPrint(a, "# {s}\n\nThis artifact is listed on claude.ai. MeowTerm could not read its content.\n\n{s}{s}{s}Open: {s}\n", .{ title, if (kind.len > 0) "Kind: " else "", kind, if (kind.len > 0) "\n\n" else "", href }) catch return;
    const placeholder = [_]Ver{.{ .at = null, .content = note }};
    const vers: []const Ver = if (real) it.versions else &placeholder;
    const hash = art.hashHex(vers[vers.len - 1].content);
    const hash16 = hash[0..16];
    const ch = claudefp.compare(fps.get(it.id), it.meta, hash16);
    switch (ch) {
        .same => unchanged_n += 1,
        .meta_only => {
            unchanged_n += 1;
            setFp(it.id, it.meta, hash16);
        },
        .new, .changed => {
            var kb: [13]u8 = undefined;
            var key: []const u8 = keyOf(&kb, list_conv, it.id);
            var prior: ?artscan.ClaudeWebMeta = null;
            if (keyExists(key)) {
                const old = readPrior(a, key);
                // A link note never replaces stored content.
                if (!real and old != null and !old.?.stub) {
                    unchanged_n += 1;
                    return;
                }
                // The list gave only the newest content: keep the versions stored before. A link note is not a
                // version: real content replaces it in the same row.
                if (ch == .changed and vers.len == 1 and old != null and !old.?.stub) prior = old;
            } else if (staleFind(it.conv, title)) |i| {
                stale.items[i].used = true;
                key = stale.items[i].key[0..];
                applog.info("claudeweb", "list row takes over conversation row {s}", .{key});
            }
            const am = [_]ArtMsg{.{ .id = it.id, .title = title, .type = normType(real, kind), .language = it.language, .versions = vers }};
            const before = wrote;
            writeArts(list_conv, &am, href, prior, key, !real);
            if (wrote > before) setFp(it.id, it.meta, hash16);
        },
    }
}

/// Artifacts read through the list route are stored under this pseudo conversation id.
const list_conv = "claudeweb-page";

fn readPrior(a: std.mem.Allocator, key: []const u8) ?artscan.ClaudeWebMeta {
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return null;
    var pb: [800]u8 = undefined;
    const mp = fsutil.pathZ(&pb, "{s}/artifact-claudeweb/{s}/meta.json", .{ sd, key }) orelse return null;
    const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse return null;
    defer gpa.free(mb);
    return artscan.parseClaudeWebMeta(a, mb);
}

/// End of the list route. Deletions need a complete list (no "more" marker, nothing skipped) and the usual confirmation.
fn finishList(m: Msg) void {
    if (m.listed.len == 0) return startA("the list was empty");
    listed_n = m.listed.len;
    failed_n = m.failed.len;
    failnote_len = @min(m.failnote.len, failnote_buf.len);
    @memcpy(failnote_buf[0..failnote_len], m.failnote[0..failnote_len]);
    if (m.ct.len > 0) setListCt(m.ct);
    writeDiag("list_ok");
    if (m.path.len > 0 and !std.mem.eql(u8, m.path, list_path_buf[0..list_path_len])) {
        setListPath(m.path);
        applog.info("claudeweb", "list endpoint remembered", .{});
    }
    var listed_set: std.StringHashMapUnmanaged(void) = .empty;
    defer listed_set.deinit(gpa);
    for (m.listed) |l| listed_set.put(gpa, l.uuid, {}) catch {};
    applog.info("claudeweb", "frames: {d} listed over {d} pages, {d} downloaded, {d} failed, {d} to read by page navigation{s}", .{ m.listed.len, m.pages, m.nart, m.failed.len, nav_q.items.len, if (m.fr) "" else " (not the frame route)" });
    if (m.failed.len > 0 and !probed_ct and m.ct.len == 0 and !m.fr) {
        saveState();
        return startProbe(m);
    }
    if (!m.complete or m.failed.len > 0) {
        applog.info("claudeweb", "list not complete (more pages or failed downloads): no removals considered", .{});
        saveState();
        return ended(0);
    }
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return ended(0);
    var base_b: [700]u8 = undefined;
    const base = fsutil.pathZ(&base_b, "{s}/artifact-claudeweb", .{sd}) orelse return ended(0);
    var names = fsutil.listDir(gpa, base);
    defer fsutil.freeNames(gpa, &names);
    var known: usize = 0;
    for (names.items) |key| {
        if (!art.safeName(key)) continue;
        var mpb: [800]u8 = undefined;
        const mp = fsutil.pathZ(&mpb, "{s}/{s}/meta.json", .{ base, key }) orelse continue;
        const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse continue;
        defer gpa.free(mb);
        const pm = std.json.parseFromSlice(struct { conv: []const u8 = "", artifact: []const u8 = "" }, gpa, mb, .{ .ignore_unknown_fields = true }) catch continue;
        defer pm.deinit();
        if (!std.mem.eql(u8, pm.value.conv, list_conv)) continue;
        known += 1;
        if (!listed_set.contains(pm.value.artifact)) gone_keys.append(gpa, gpa.dupe(u8, key) catch continue) catch {};
    }
    // Forget fingerprints of artifacts that left the list.
    var drop: std.ArrayList([]const u8) = .empty;
    defer drop.deinit(gpa);
    var it = fps.iterator();
    while (it.next()) |kv| if (!listed_set.contains(kv.key_ptr.*)) drop.append(gpa, kv.key_ptr.*) catch {};
    for (drop.items) |k| if (fps.fetchRemove(k)) |kv| {
        gpa.free(kv.key);
        gpa.free(kv.value);
    };
    saveState();
    if (gone_keys.items.len == 0) return ended(0);
    // shortcut: a list that lost more than half of the stored artifacts at once is taken as a bad answer, not as
    // deletions; the list endpoint is undocumented. Upgrade when its paging is confirmed on the real site.
    if (known >= 4 and gone_keys.items.len * 2 > known) {
        applog.warn("claudeweb", "removals skipped: {d} of {d} stored artifacts missing from the list", .{ gone_keys.items.len, known });
        resetGone();
        return ended(0);
    }
    askRemove();
}

/// Some listed artifacts had no readable content and no content endpoint is known: open one of them in the hidden
/// view the way the page does (its chat page), record which call carries the content, and run the list once more.
fn startProbe(m: Msg) void {
    probed_ct = true;
    var id: []const u8 = "";
    var conv: []const u8 = "";
    for (m.failed) |f| {
        for (m.listed) |l| if (std.mem.eql(u8, l.uuid, f)) {
            id = l.uuid;
            conv = l.conv orelse "";
            break;
        };
        if (id.len > 0) break;
    }
    if (!okChars(id) or id.len > 79 or (conv.len > 0 and (!okChars(conv) or conv.len > 79))) return ended(0);
    @memcpy(probe_id[0..id.len], id);
    probe_id_len = id.len;
    @memcpy(probe_conv[0..conv.len], conv);
    probe_conv_len = conv.len;
    phase = .probe;
    route = "probe";
    gen += 1;
    retried = false;
    await_load = false;
    applog.info("claudeweb", "net: {d} artifact(s) without content: probing how the page opens one (has_conv={})", .{ m.failed.len, conv.len > 0 });
    u.onMainAfter(5_000, @ptrFromInt(gen), stallCheck);
    u.onMainAfter(sync_timeout_ms, @ptrFromInt(gen), timedOut);
    const v = wv orelse return ended(0);
    var ub: [200]u8 = undefined;
    var pb: [160]u8 = undefined;
    const path = if (conv.len > 0) std.fmt.bufPrint(&pb, "/chat/{s}", .{conv}) catch "/artifacts" else std.fmt.bufPrint(&pb, "/artifacts/{s}", .{id}) catch "/artifacts";
    load(v, siteUrl(&ub, path));
    awaitLoad();
}

fn runProbe() void {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    out.print(gpa, "(async()=>{{const __H='{s}';const PID='{s}';const PCONV='{s}';", .{ site_host, probe_id[0..probe_id_len], probe_conv[0..probe_conv_len] }) catch return;
    out.appendSlice(gpa, probe_js) catch return;
    out.appendSlice(gpa, "})();") catch return;
    evalJs(out.items);
}

fn ctFound(m: Msg) void {
    if (phase != .probe) return;
    if (m.ct.len == 0 or !okPath(m.ct)) {
        applog.warn("claudeweb", "net: the page made no content call for an artifact ({d} calls recorded); rows stay link-only", .{m.nconv});
        writeDiag("probe_none");
        return ended(0);
    }
    applog.info("claudeweb", "net: content call found: {s}", .{m.ct});
    setListCt(m.ct);
    saveState();
    // Second pass over the list with the new content route, as a full run so link-only rows are tried again.
    phase = .list;
    route = "list";
    full_run = true;
    gen += 1;
    retried = false;
    await_load = false;
    u.onMainAfter(5_000, @ptrFromInt(gen), stallCheck);
    u.onMainAfter(sync_timeout_ms, @ptrFromInt(gen), timedOut);
    const v = wv orelse return ended(0);
    var ub: [120]u8 = undefined;
    load(v, siteUrl(&ub, "/artifacts"));
    awaitLoad();
}

fn resetGone() void {
    for (gone_keys.items) |k| gpa.free(k);
    gone_keys.clearRetainingCapacity();
}

fn finish(m: Msg) void {
    // An empty list is never taken as "everything was deleted".
    if (m.listed.len == 0) return fail("claude.ai returned no conversations; nothing was changed.", .{});
    listed_n = m.listed.len;
    failed_n = m.failed.len;
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return fail("No support folder.", .{});
    // Remember what was read: listed conversations except the ones whose fetch failed.
    for (m.listed) |l| {
        var skip = false;
        for (m.failed) |f| if (std.mem.eql(u8, f, l.uuid)) {
            skip = true;
        };
        if (!skip and refreshed_convs.contains(l.uuid)) if (l.updated_at) |t| setConv(l.uuid, t);
    }
    // Gone online: the conversation left the list, or it was read again and no longer holds the artifact.
    var listed_set: std.StringHashMapUnmanaged(void) = .empty;
    defer listed_set.deinit(gpa);
    for (m.listed) |l| listed_set.put(gpa, l.uuid, {}) catch {};
    var base_b: [700]u8 = undefined;
    const base = fsutil.pathZ(&base_b, "{s}/artifact-claudeweb", .{sd}) orelse return;
    var names = fsutil.listDir(gpa, base);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |key| {
        if (!art.safeName(key)) continue;
        var mpb: [800]u8 = undefined;
        const mp = fsutil.pathZ(&mpb, "{s}/{s}/meta.json", .{ base, key }) orelse continue;
        const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse continue;
        defer gpa.free(mb);
        const pm = std.json.parseFromSlice(struct { conv: []const u8 = "" }, gpa, mb, .{ .ignore_unknown_fields = true }) catch continue;
        defer pm.deinit();
        const conv = pm.value.conv;
        if (std.mem.eql(u8, conv, list_conv)) continue;
        const gone = !listed_set.contains(conv) or (refreshed_convs.contains(conv) and !refreshed_keys.contains(key));
        if (gone) gone_keys.append(gpa, gpa.dupe(u8, key) catch continue) catch {};
    }
    // Conversations deleted online are forgotten.
    var drop: std.ArrayList([]const u8) = .empty;
    defer drop.deinit(gpa);
    var it = convs.iterator();
    while (it.next()) |kv| if (!listed_set.contains(kv.key_ptr.*)) drop.append(gpa, kv.key_ptr.*) catch {};
    for (drop.items) |k| if (convs.fetchRemove(k)) |kv| {
        gpa.free(kv.key);
        gpa.free(kv.value);
    };
    saveState();
    if (gone_keys.items.len == 0) return ended(0);
    askRemove();
}

/// Removes what `gone_keys` holds: at once when the user agreed before (`mirror_ok`), else after the confirmation. A
/// background check never opens the dialog; the next visible sync asks.
fn askRemove() void {
    if (mirror_ok) return applyGone();
    if (!prompt_ok) {
        applog.info("claudeweb", "{d} removal(s) wait for a confirmation (asked at the next visible sync)", .{gone_keys.items.len});
        return ended(0);
    }
    const w = window.current() orelse return ended(0);
    var bb: [260]u8 = undefined;
    const body = std.fmt.bufPrint(&bb, "{d} artifact{s} no longer exist on claude.ai. Remove {s} from MeowTerm too, with its folders and tags? Nothing on claude.ai is changed.", .{ gone_keys.items.len, if (gone_keys.items.len == 1) "" else "s", if (gone_keys.items.len == 1) "it" else "them" }) catch "Remove artifacts deleted on claude.ai?";
    overlay.confirm(w.ns, "Mirror deletions from claude.ai", body, "Remove", true, null, confirmYes, confirmNo);
}

fn confirmYes(_: ?*anyopaque) void {
    mirror_ok = true;
    saveState();
    applyGone();
}

fn confirmNo(_: ?*anyopaque) void {
    ended(0);
}

fn applyGone() void {
    var sb: [600]u8 = undefined;
    const sd = paths.supportDir(&sb) orelse return ended(0);
    var n: usize = 0;
    for (gone_keys.items) |k| {
        if (!art.safeName(k)) continue;
        var cb: [900]u8 = undefined;
        const cmd = std.fmt.bufPrintSentinel(&cb, "/bin/rm -rf '{s}/artifact-claudeweb/{s}'", .{ sd, k }, 0) catch continue;
        // A support path with a quote is not handled by the shell line: skip it rather than run it.
        if (std.mem.indexOfScalar(u8, sd, '\'') != null) break;
        if (fsutil.runShell(gpa, cmd, 64)) |o| {
            gpa.free(o);
            n += 1;
        }
    }
    ended(n);
}

// Content by page navigation. The list route could not fetch an artifact's document from claude.ai (it is served from
// its own sandbox origin, <id>.frame.claudeusercontent.com, which may refuse a cross-origin read), so the hidden view
// opens each document itself and reads it from inside that origin.

const NavItem = struct { id: []u8, ft: []u8, title: []u8, kind: []u8, meta: []u8, href: []u8 };
var nav_q: std.ArrayList(NavItem) = .empty;
var nav_i: usize = 0;
var nav_active = false;
var nav_done = false;
var nav_state: u8 = 0;
var nav_ctr: usize = 0;
var nav_stored: usize = 0;
var nav_failed: usize = 0;
var nav_removed: usize = 0;
var nav_start_ms: u64 = 0;

fn navClear() void {
    for (nav_q.items) |n| {
        gpa.free(n.id);
        gpa.free(n.ft);
        gpa.free(n.title);
        gpa.free(n.kind);
        gpa.free(n.meta);
        gpa.free(n.href);
    }
    nav_q.clearRetainingCapacity();
    nav_active = false;
    nav_done = false;
}

/// Ids whose document could not be read in this launch: skipped by later checks so the same few do not starve the
/// rest (cleared by a full sync).
var nav_bad: std.StringHashMapUnmanaged(void) = .empty;

fn clearNavBad() void {
    var it = nav_bad.keyIterator();
    while (it.next()) |k| gpa.free(k.*);
    nav_bad.clearRetainingCapacity();
}

fn navBad(id: []const u8) void {
    if (nav_bad.contains(id)) return;
    nav_bad.put(gpa, gpa.dupe(u8, id) catch return, {}) catch {};
}

/// Items read per check: a few at a time in the background, more when the user pressed Sync.
/// A manual Sync reads them all (the 45 min bound in navBegin and Cancel stop it); shortcut: the queue is held in memory.
fn navCap() usize {
    return if (quiet_run) 12 else 100_000;
}
var nav_limit_ms: u64 = 150_000;

fn navAdd(it: LItem) void {
    // Without a frame token the page's own link is still read: the frame document's path then names the version.
    const ft = it.ft orelse "";
    if (!okChars(it.id) or it.id.len > 64 or ft.len > 40) return;
    if (ft.len == 0 and it.href == null) return;
    for (ft) |c| if (!(std.ascii.isHex(c) or c == '-')) return;
    if (nav_bad.contains(it.id) or nav_q.items.len >= navCap()) return;
    for (nav_q.items) |n| if (std.mem.eql(u8, n.id, it.id)) return;
    const n = NavItem{
        .id = gpa.dupe(u8, it.id) catch return,
        .ft = gpa.dupe(u8, ft) catch return,
        .title = gpa.dupe(u8, it.title orelse it.id) catch return,
        .kind = gpa.dupe(u8, it.type orelse "") catch return,
        .meta = gpa.dupe(u8, it.fm) catch return,
        .href = gpa.dupe(u8, it.href orelse "") catch return,
    };
    nav_q.append(gpa, n) catch {};
}

/// The artifact's own page (the list's open_url). Its frame is loaded by the page, in the order the page uses: frame
/// metadata, warm-up, then the document, which `frame_js` reads from inside the frame.
fn navUrl(buf: []u8, n: NavItem) []const u8 {
    const h = n.href;
    if (h.len < 2 or h.len > 200) return "";
    for (h) |c| if (!(std.ascii.isAlphanumeric(c) or c == '/' or c == ':' or c == '.' or c == '-' or c == '_')) return "";
    if (std.mem.startsWith(u8, h, "/")) return std.fmt.bufPrint(buf, "{s}{s}", .{ site_base, h }) catch "";
    if (std.mem.startsWith(u8, h, site_base) and h.len > site_base.len and h[site_base.len] == '/') return std.fmt.bufPrint(buf, "{s}", .{h}) catch "";
    return "";
}

fn navBegin() void {
    nav_done = true;
    nav_active = true;
    nav_i = 0;
    nav_stored = 0;
    nav_failed = 0;
    nav_start_ms = applog.nowMs();
    nav_limit_ms = if (quiet_run and !full_run) 150_000 else 45 * 60_000;
    gen += 1; // older sync timers (stall check, timeout) stop here
    busy = true;
    quiet_run = false;
    applog.info("claudeweb", "frames: reading {d} artifact document(s) by page navigation", .{nav_q.items.len});
    navNext();
}

fn navNext() void {
    nav_ctr += 1;
    nav_state = 0;
    if (nav_i >= nav_q.items.len or applog.nowMs() - nav_start_ms > nav_limit_ms) return navFinish();
    const v = wv orelse return navFinish();
    const n = nav_q.items[nav_i];
    var ub: [300]u8 = undefined;
    const url = navUrl(&ub, n);
    if (url.len == 0) {
        nav_failed += 1;
        nav_i += 1;
        return navNext();
    }
    say("Reading artifact {d} of {d}...", .{ nav_i + 1, nav_q.items.len }, false);
    load(v, url);
    u.onMainAfter(25_000, @ptrFromInt(nav_ctr), navTimeout);
}

fn navTimeout(ctx: ?*anyopaque) callconv(.c) void {
    if (!nav_active or @intFromPtr(ctx) != nav_ctr) return;
    applog.warn("claudeweb", "frames: artifact {d} of {d} gave no document within 25 s (state {d})", .{ nav_i + 1, nav_q.items.len, nav_state });
    navBad(nav_q.items[nav_i].id);
    nav_failed += 1;
    nav_i += 1;
    navNext();
}

fn navGot(m: Msg) void {
    if (!nav_active or nav_state == 2 or nav_i >= nav_q.items.len) return;
    const n = nav_q.items[nav_i];
    var sfx: [60]u8 = undefined;
    const want = std.fmt.bufPrint(&sfx, "/_f/{s}/", .{n.ft}) catch "";
    if (n.ft.len > 0) {
        if (!std.mem.endsWith(u8, m.path, want)) return;
    } else if (std.mem.indexOf(u8, m.path, "/_f/") == null) return;
    nav_state = 2;
    applog.info("claudeweb", "frames: artifact {d} of {d}: status {d}, {d} bytes, {s}", .{ nav_i + 1, nav_q.items.len, m.org_status, m.msg.len, if (m.err.len > 0) m.err[0..@min(m.err.len, 60)] else "same-origin fetch" });
    if (m.org_status == 200 and m.msg.len > 0) {
        const vers = [_]Ver{.{ .at = null, .content = m.msg }};
        const before = wrote;
        writeItem(.{ .id = n.id, .title = n.title, .href = if (n.href.len > 0) n.href else null, .type = "text/html", .meta = n.meta, .versions = &vers });
        if (wrote > before) {
            nav_stored += 1;
            if (wrote > 0) wrote -= 1; // the note row this replaces was already counted
        }
    } else {
        nav_failed += 1;
        navBad(n.id);
        applog.warn("claudeweb", "frames: document of artifact {d} not read (HTTP {d}, {s})", .{ nav_i + 1, m.org_status, m.err[0..@min(m.err.len, 60)] });
    }
    nav_i += 1;
    navNext();
}

fn navFinish() void {
    nav_active = false;
    nav_ctr += 1;
    applog.info("claudeweb", "frames: page navigation done, {d} stored, {d} failed of {d}", .{ nav_stored, nav_failed, nav_q.items.len });
    failed_n += nav_failed;
    if (nav_failed > 0) {
        const t = std.fmt.bufPrint(&failnote_buf, "document not read x{d}", .{nav_failed}) catch "";
        failnote_len = t.len;
    }
    if (wv) |v| {
        var ub: [200]u8 = undefined;
        load(v, siteUrl(&ub, "/artifacts"));
    }
    ended(nav_removed);
}

fn ended(removed: usize) void {
    if (!nav_done and nav_q.items.len > 0 and wv != null) {
        nav_removed = removed;
        return navBegin();
    }
    // One line per check: counts only, never ids, titles or text.
    applog.info("claudeweb", "check: listed {d}, {d} changed, {d} unchanged, {d} removed, {d} ms, route {s} ({s}, {s})", .{
        listed_n, wrote, unchanged_n, removed, applog.nowMs() - sync_started_ms, route, if (full_run) "full" else "incremental", if (quiet_run) "background" else "visible",
    });
    busy = false;
    auto_run = false;
    err_streak = 0;
    skip_ticks = 0;
    last_sync = fsutil.now();
    saveState();
    last_was_check = quiet_run and !full_run;
    if (redraw) |f| f();
    // A background check that found nothing new changes no note on screen.
    if (quiet_run and wrote == 0 and removed == 0) return;
    const failnote = failnote_buf[0..failnote_len];
    if (failed_n > 0) applog.warn("claudeweb", "{d} artifact(s) without content: {s}", .{ failed_n, failnote });
    var tail_b: [60]u8 = undefined;
    const tail = if (removed > 0) std.fmt.bufPrint(&tail_b, ", {d} removed", .{removed}) catch "" else if (unchanged_n > 0) std.fmt.bufPrint(&tail_b, ", {d} unchanged", .{unchanged_n}) catch "" else "";
    if (std.mem.eql(u8, route, "list")) {
        // With content: listed artifacts whose stored fingerprint is not a link note's (those start with '~').
        var with: usize = 0;
        var fit = fps.valueIterator();
        while (fit.next()) |v| if (v.len > 0 and v.*[0] != '~') {
            with += 1;
        };
        with = @min(with, listed_n);
        say("claude.ai synced: {d} listed, {d} with content, {d} link-only{s}.", .{ listed_n, with, listed_n - with, tail }, true);
        return;
    }
    say("claude.ai synced: {d} listed, {d} stored, {d} failed{s}.", .{ listed_n, wrote, failed_n, tail }, true);
}

// Scheduled checks

const check_interval_ms: u64 = 300_000;
var last_check_ms: u64 = 0;
var next_due_ms: u64 = 0;
var err_streak: u32 = 0;
var skip_ticks: u32 = 0;

/// Whether a background check may run now: the setting is on, a session is known, no run is going and the sign-in
/// window is not open (a check navigates the web view).
fn mayCheck() bool {
    if (u.test_mode or !runtime.settings.claudeweb_check) return false;
    if (busy or ap_busy) return false;
    loadState();
    if (!isSignedIn()) return false;
    if (win) |w| if (w.msgSend(bool, "isVisible", .{})) return false;
    return true;
}

/// Called often by the app's poll; acts once per 5 minutes (first time 45 s after launch). Runs an incremental check
/// without any UI. After repeated failures it skips more and more ticks; signed out, it does nothing.
pub fn tick() void {
    if (u.test_mode) return;
    const now = applog.nowMs();
    if (next_due_ms == 0) next_due_ms = now + 45_000;
    if (now < next_due_ms) return;
    next_due_ms = now + check_interval_ms;
    if (!mayCheck()) return;
    if (skip_ticks > 0) {
        skip_ticks -= 1;
        applog.info("claudeweb", "check skipped (backing off, {d} more tick(s))", .{skip_ticks});
        return;
    }
    start(false, true, false);
}

/// Once when the Artifacts page opens (not more than once a minute): an incremental check; a deletion confirmation
/// may be shown.
pub fn checkOnOpen() void {
    if (!mayCheck()) return;
    if (last_check_ms != 0 and applog.nowMs() - last_check_ms < 60_000) return;
    start(false, true, true);
}

/// Test mode only: one incremental background check against the site `testSync` set up.
pub fn testCheck() void {
    start(false, true, false);
}

/// Test mode only (testing/testexec.zig): runs a sync against a local mock site and ends it after `timeout_ms` at most.
pub fn testSync(url: []const u8, timeout_ms: u64) void {
    if (busy) return;
    const rest = if (std.mem.startsWith(u8, url, "http://")) url[7..] else return;
    const host_end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    if (host_end == 0 or url.len > site_buf.len) return;
    for (rest[0..host_end]) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == ':')) return;
    @memcpy(site_buf[0..url.len], url);
    site_base = site_buf[0 .. 7 + host_end];
    site_host = site_buf[7 .. 7 + host_end];
    sync_timeout_ms = timeout_ms;
    applog.info("claudeweb", "test sync: site {s}, timeout {d} ms", .{ site_host, timeout_ms });
    sync();
}
