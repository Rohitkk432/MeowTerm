//! The phone webhook (round 2, 3o-A): one HTTPS POST per event. Off by default; the URL is the one the user typed in
//! Settings and must pass `model/webhook.zig` (https only). The body is the state and the tab title (no path, token or
//! message text). NSURLSession runs the request on its own queue, so the main thread only builds it. There is no retry:
//! a redirect is refused (`willRedirect`), a failed post is dropped, and a tab is sent at most once a minute per state (`webhook.Gate`).
const std = @import("std");
const u = @import("objc_util.zig");
const objc = u.objc;
const webhook = @import("../model/webhook.zig");
const runtime = @import("../ghostty/runtime.zig");
const fsutil = @import("../agent/fsutil.zig");
const applog = @import("log.zig");

var gate = webhook.Gate{};

/// An Objective-C block as the runtime lays it out: only `invoke` is used, to answer a redirect question.
const Block = extern struct { isa: ?*anyopaque, flags: c_int, reserved: c_int, invoke: *const fn (*const Block, ?*anyopaque) callconv(.c) void };

/// A redirect is refused: answering the completion handler with nil makes the session return the 3xx itself, so the
/// body is never re-sent to another host. The delegate runs on the session's own queue and touches no shared state.
fn willRedirect(_: u.Id, _: u.Sel, _: u.Id, _: u.Id, _: u.Id, _: u.Id, handler_raw: ?*anyopaque) callconv(.c) void {
    const handler: *const Block = @ptrCast(@alignCast(handler_raw orelse return));
    handler.invoke(handler, null);
}

/// The task ended: logs the status class (2xx, 3xx...) or the failure, never the host or body. Runs on the session's queue.
fn didComplete(_: u.Id, _: u.Sel, _: u.Id, task_id: u.Id, err_id: u.Id) callconv(.c) void {
    if (err_id != null) return applog.warn("webhook", "post failed (no answer)", .{});
    const task = objc.Object{ .value = task_id };
    const resp = task.msgSend(objc.Object, "response", .{});
    if (resp.value == null) return;
    const code = resp.msgSend(i64, "statusCode", .{});
    if (code >= 200 and code < 300) return applog.info("webhook", "answered {d}xx", .{@divTrunc(code, 100)});
    applog.warn("webhook", "answered {d}xx (not delivered; redirects are refused)", .{@divTrunc(code, 100)});
}

var session_obj: ?objc.Object = null;

/// One session for the run, made on first use, whose delegate refuses redirects.
fn session() objc.Object {
    if (session_obj) |s| return s;
    const cls = u.defineClass("NSObject", "MTWebhookDelegate", null, .{.{ "URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:", willRedirect }, .{ "URLSession:task:didCompleteWithError:", didComplete }}, "NSURLSessionTaskDelegate");
    const delegate = cls.msgSend(objc.Object, "new", .{});
    const conf = u.cls("NSURLSessionConfiguration").msgSend(objc.Object, "defaultSessionConfiguration", .{});
    const s = u.cls("NSURLSession").msgSend(objc.Object, "sessionWithConfiguration:delegate:delegateQueue:", .{ conf.value, delegate.value, @as(?*anyopaque, null) });
    session_obj = s;
    return s;
}

pub fn send(win_uid: u64, tab: u64, state: webhook.State, title: []const u8) void {
    const cfg = &runtime.settings;
    if (!cfg.webhook_enabled or u.test_mode) return;
    if ((state == .needs_you and !cfg.webhook_needs) or (state == .done and !cfg.webhook_done)) return;
    if (!webhook.validUrl(cfg.webhook_url)) return;
    if (!gate.allow(webhook.gateKey(win_uid, tab, state), fsutil.now())) return;
    var body: [200]u8 = undefined;
    const json = webhook.payload(&body, state, title) orelse return;
    var zb: [webhook.max_url + 1]u8 = undefined;
    @memcpy(zb[0..cfg.webhook_url.len], cfg.webhook_url);
    zb[cfg.webhook_url.len] = 0;
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.str(zb[0..cfg.webhook_url.len :0]).value});
    if (url.value == null) return;
    const req = u.cls("NSMutableURLRequest").msgSend(objc.Object, "requestWithURL:", .{url.value});
    req.msgSend(void, "setHTTPMethod:", .{u.str("POST").value});
    req.msgSend(void, "setTimeoutInterval:", .{@as(f64, 10)});
    req.msgSend(void, "setValue:forHTTPHeaderField:", .{ u.str("application/json").value, u.str("Content-Type").value });
    const data = u.cls("NSData").msgSend(objc.Object, "dataWithBytes:length:", .{ @as(*const anyopaque, json.ptr), @as(u64, json.len) });
    req.msgSend(void, "setHTTPBody:", .{data.value});
    const task = session().msgSend(objc.Object, "dataTaskWithRequest:", .{req.value});
    task.msgSend(void, "resume", .{});
    u.log("webhook: sent {s} to {s}", .{ webhook.stateText(state), webhook.hostOf(cfg.webhook_url) });
}
