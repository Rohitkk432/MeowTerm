//! The phone remote's windows on the Mac: the title-row chip's popover (status, the checklist with copyable commands, paired
//! phones), the pairing card with its QR code, and the question that asks before a `!` command from the phone is typed.
//! All three are popovers of the overlay layer, drawn in the app's own flat style; no native alert. The chip itself is drawn
//! by ui/titlerow.zig from `remote.chipNow()`.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const overlay = @import("overlay.zig");
const a11y = @import("a11y.zig");
const wnd = @import("window.zig");
const lay = @import("overlay_layout.zig");
const theme = @import("theme.zig");
const remote = @import("../ipc/remote.zig");
const rm = @import("../model/remote.zig");
const agents = @import("../agent/manager.zig");
const notify = @import("../app/notify.zig");
const fsutil = @import("../agent/fsutil.zig");
const titlerow = @import("titlerow.zig");
const model_settings = @import("../model/settings.zig");
const rs = @import("../model/remote_setup.zig");
const downloader = @import("../app/downloader.zig");

const Win = wnd.Win;
const W: f64 = 460;
const pad: f64 = 20;
const btn_h: f64 = 30;
const btn_pad: f64 = 14;

const Mode = enum { setup, pair, bang };

var view_class: ?objc.Class = null;
var view: ?objc.Object = null;
var win: ?*Win = null;
var mode: Mode = .setup;
var hot: i32 = -1;
var view_h: f64 = 0;
var shown_devices: usize = 0;
var pair: ?remote.Pair = null;
var pair_at: i64 = 0;
var bang_id: u32 = 0;
var shown_ids: [8][8]u8 = undefined;
var shown_ids_n: usize = 0;
var copied_until: i64 = 0;

const Id = struct {
    const close: i32 = 1;
    /// "Show how" on the phone step.
    const how: i32 = 14;
    const copy_serve: i32 = 2;
    const mark_phone: i32 = 3;
    const show_code: i32 = 4;
    const recheck: i32 = 5;
    const settings: i32 = 6;
    const pause: i32 = 7;
    const copy_code: i32 = 8;
    const copy_link: i32 = 9;
    const new_code: i32 = 10;
    const back: i32 = 11;
    const allow: i32 = 12;
    const deny: i32 = 13;
    /// A bottom or block button of the setup card: `act0 + @intFromEnum(rs.Action)`.
    const act0: i32 = 300;
    const revoke0: i32 = 100;
    const input0: i32 = 200;
};

const Btn = struct { id: i32, r: u.Rect, label: []const u8, kind: draw.ButtonKind = .normal };

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn ensureClass() objc.Class {
    return view_class orelse blk: {
        a11y.registerPress("phone:", axPress);
        view_class = u.defineClass("NSView", "MTRemotePanel", null, .{
            .{ "isAccessibilityElement", a11y.yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityChildren", axChildren },
            .{ "isFlipped", yes },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "keyDown:", keyDown },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        break :blk view_class.?;
    };
}

fn open(w: *Win, m: Mode, h: f64) void {
    const cls = ensureClass();
    win = w;
    mode = m;
    hot = -1;
    foc = null;
    view_h = h;
    const v = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = W, .h = h }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    view = v;
    const hb = overlay.hostFor(w.ns) orelse return;
    const r = lay.centered(W, h, overlay.hostBounds(hb));
    if (!overlay.showPopover(w.ns, v, r, true, v.value, closed)) closed(v.value);
}

fn closed(ctx: ?*anyopaque) void {
    // Dismissing the question without a button is a No (a command that was already answered is not touched).
    if (mode == .bang and view != null and view.?.value == objc.Object.fromId(ctx).value) _ = remote.decide(bang_id, false);
    if (ctx != null) objc.Object.fromId(ctx).msgSend(void, "release", .{});
    var was_bang = false;
    if (view) |v| if (v.value == objc.Object.fromId(ctx).value) {
        was_bang = mode == .bang;
        // The card closed: a running `up` or `serve` ends with it (spec 5.5).
        if (mode == .setup) remote.tsCancel();
        view = null;
        win = null;
        pair = null;
    };
    if (was_bang) if (remote.nextWaiting()) |id| u.onMainAfter(150, @ptrFromInt(id), askNext);
}

fn askNext(ctx: ?*anyopaque) callconv(.c) void {
    askBang(@intCast(@intFromPtr(ctx)));
}

fn close() void {
    if (win) |w| overlay.closePopover(w.ns);
}

fn keyWin() ?*Win {
    return wnd.current() orelse if (wnd.wins.items.len > 0) wnd.wins.items[0] else null;
}

// Entry points

/// The chip was clicked (or the palette asked): the setup popover.
pub fn show(w: *Win) void {
    // A fresh card plays nothing for what is already true; only changes while it is open animate. (A re-open for a new height keeps the state.)
    step_valid = false;
    qr_on = false;
    qr_t0 = 0;
    succ_t0 = 0;
    how_open = false;
    if (remote.snapshot().enabled) remote.refreshTailscale();
    fallback_opened = false;
    openSetup(w);
}

fn deviceCount() usize {
    var dv: [8]remote.DeviceView = undefined;
    return remote.deviceList(&dv);
}

fn openSetup(w: *Win) void {
    shown_devices = deviceCount();
    open(w, .setup, setupHeight(remote.snapshot(), shown_devices));
    armPoll();
}

pub fn showPairing(w: *Win) void {
    const p = remote.issuePairing() orelse return overlay.alert(w.ns, "Phone remote is off", "Turn on Enable phone remote in Settings first, or fix the port error shown on the Phone chip.");
    pair = p;
    pair_at = fsutil.now();
    pair_t0 = u.nowMs();
    open(w, .pair, pairHeight(p));
    armTick();
}

/// A phone asked to run a `!` command and the settings want an answer here.
pub fn askBang(id: u32) void {
    const w = keyWin() orelse return;
    const b = remote.bangOf(id) orelse return;
    // A question is already open: this one stays waiting and is shown when that one is answered (see `closed`).
    if (mode == .bang and view != null and bang_id != id) {
        if (remote.bangOf(bang_id)) |cur| if (cur.state == .waiting) return;
    }
    bang_id = id;
    var mb: [rm.max_cmd + 4]u8 = undefined;
    const fit = rm.cardHeight(bang_box_h, draw.textHeight(bangShown(&mb, b), W - 2 * pad - 20, look.font.body, .code));
    bang_box = fit.h;
    bang_clipped = fit.clipped;
    open(w, .bang, (if (b.danger) @as(f64, 330) else 280) + bang_box - 56 + 20 + (if (fit.clipped) @as(f64, 24) else 0));
    var tb: [96]u8 = undefined;
    const t = std.fmt.bufPrint(&tb, "{s}: run a command?", .{b.deviceName()}) catch "Phone command";
    notify.post("Phone remote", t, null);
    wnd.bringFront(w);
}

/// A waiting command ended (timeout): close its question.
pub fn bangChanged() void {
    if (mode == .bang and view != null) {
        const b = remote.bangOf(bang_id);
        if (b == null or b.?.state != .waiting) close();
    }
}

/// The remote's state changed: redraw the title rows and an open popover.
pub fn changed() void {
    for (wnd.wins.items) |w| if (!w.dead) titlerow.redraw(w);
    if (view) |v| {
        if (mode == .setup and win != null and (deviceCount() != shown_devices or setupHeight(remote.snapshot(), deviceCount()) != view_h)) return openSetup(win.?);
        v.msgSend(void, "setNeedsDisplay:", .{true});
        if (mode == .setup) armPoll();
    }
}

/// The download manager changed (about every 250 ms while a transfer runs): the progress bar of the setup card redraws.
pub fn downloadChanged() void {
    if (mode == .setup) if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

// One-second redraw while the pairing card is open: it ends with the card. One chain at most, even when the card is reopened.
var tick_armed = false;

fn armTick() void {
    if (tick_armed) return;
    tick_armed = true;
    u.onMainAfter(1000, null, tick);
}

fn tick(_: ?*anyopaque) callconv(.c) void {
    tick_armed = false;
    if (mode != .pair or view == null) return;
    if (pair) |p| if (fsutil.now() - pair_at >= p.left) {
        remote.pairingCancel();
        pair = null;
    };
    if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
    if (pair != null) armTick();
}

// Layout

fn textW(s: []const u8, size: f64) f64 {
    return draw.textWidth(s, size, .medium);
}

fn btnW(label: []const u8) f64 {
    return textW(label, look.font.label) + 2 * btn_pad;
}

const row_h: f64 = 44;
/// A step that is not reached yet shows its title only.
const later_h: f64 = 36;
/// The title, the state and the one line under them.
const head_h: f64 = 56;
const mark_w: f64 = 18;
/// The command card of a `!` question: room for 400 characters in the code face (about 7 lines).
const bang_box_h: f64 = 152;
var bang_box: f64 = bang_box_h;
var bang_clipped: bool = false;

fn bangShown(buf: []u8, b: anytype) []const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ if (b.prefix) "! " else "", b.cmdText() }) catch b.cmdText();
}

var btn_buf: [28]Btn = undefined;
var btn_n: usize = 0;
var serve_buf: [160]u8 = undefined;

fn addBtn(id: i32, x: f64, y: f64, label: []const u8, kind: draw.ButtonKind) f64 {
    const w = btnW(label);
    btn_buf[btn_n] = .{ .id = id, .r = .{ .x = x, .y = y, .w = w, .h = btn_h }, .label = label, .kind = kind };
    btn_n += 1;
    return w;
}

fn actId(a: rs.Action) i32 {
    return Id.act0 + @as(i32, @backingInt(a));
}

fn within(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(p: u.Point) i32 {
    for (btn_buf[0..btn_n]) |b| if (within(b.r, p)) return b.id;
    return -1;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

// Word wrap (the same greedy rule the design page uses, so a measured height and a drawn text always agree)

const max_lines = 10;
const Span = struct { s: usize = 0, e: usize = 0 };

fn wrapSpans(text: []const u8, w: f64, size: f64, face: draw.Face, out: *[max_lines]Span) usize {
    var n: usize = 0;
    var start: usize = 0;
    var end: usize = 0;
    var i: usize = 0;
    while (i <= text.len) {
        var j = i;
        while (j < text.len and text[j] != ' ') j += 1;
        // `[start, j)` is the line with this word added.
        if (end > start and draw.textWidth(text[start..j], size, face) > w) {
            if (n < max_lines) {
                out[n] = .{ .s = start, .e = end };
                n += 1;
            }
            start = i;
        }
        end = j;
        i = j + 1;
    }
    if (n < max_lines and end >= start) {
        out[n] = .{ .s = start, .e = end };
        n += 1;
    }
    return n;
}

fn drawLines(text: []const u8, spans: []const Span, x: f64, cy0: f64, w: f64, size: f64, col: theme.Color, face: draw.Face, pitch: f64) void {
    for (spans, 0..) |sp, i| draw.textMid(text[sp.s..sp.e], x, cy0 + @as(f64, @floatFromInt(i)) * pitch, w, size, col, face);
}

// What the setup card says, state by state (spec 6.3)

const inner_w: f64 = W - 2 * pad;
/// The block under a step starts at the step's title.
const box_w: f64 = inner_w - mark_w - 12;
const lead = "Your sessions on your phone, over your own Tailscale network.";
const phone_help = "Install Tailscale on the phone from the App Store or Play Store, sign in with the same account as this Mac, and turn its VPN on. MeowTerm finds the phone by itself.";
/// The person pressed Show how on the phone step.
var how_open = false;
var fallback_opened = false;

fn signInLink(s: remote.Snapshot) []const u8 {
    if (s.signin_url.len > 0) return s.signin_url;
    if (rs.signInUrlOk(s.probe.authText())) return s.probe.authText();
    return "";
}

fn haveQr(s: remote.Snapshot) bool {
    const l = signInLink(s);
    return l.len > 0 and remote.qrOf(l) != null;
}

fn actionCtx(s: remote.Snapshot) rs.ActionCtx {
    return .{ .run = s.run, .have_link = signInLink(s).len > 0, .up_failed = s.job_exit != 0 and !s.up_running and !s.job_busy };
}

/// The line under a step's title. Steps that are not reached yet have none.
fn rowNote(s: remote.Snapshot, i: usize, open_step: bool, buf: []u8) []const u8 {
    const st = s.setup;
    const fmt = std.fmt.bufPrint;
    const done = s.steps[i] == .done;
    if (!done and !open_step) return "";
    switch (i) {
        0 => return if (done) "Installed" else switch (st) {
            .off => "Turn the phone remote on to start.",
            .checking => "Checking\u{2026}",
            .no_tailscale => "Not installed yet.",
            .downloading => "Downloading\u{2026}",
            .dl_failed => "Could not download Tailscale.",
            .installing => "Finish the installer, then come back here.",
            else => "",
        },
        1 => return if (done) "Connected" else switch (st) {
            .not_running => "The Tailscale app is not running.",
            .stopped => if (s.job_exit != 0 and !s.up_running and s.job_line.len > 0)
                (fmt(buf, "Could not turn it on: {s}", .{s.job_line}) catch "Could not turn it on.")
            else
                "Installed but switched off.",
            .signed_out => if (fallback_opened) "Sign in in Tailscale\u{2019}s own window." else "Use the account you will also use on your phone.",
            .connecting => "Connecting\u{2026}",
            .needs_approval => "Your tailnet admin must approve this Mac.",
            else => "",
        },
        2 => {
            if (!done) return "Use the same account as this Mac";
            if (s.probe.phone_peer) return fmt(buf, "Found {s}", .{s.probe.phoneText()}) catch "Found on your network";
            return if (s.devices > 0) "A phone is paired" else "Marked as done";
        },
        3 => return if (done) "Only your devices can open it" else switch (st) {
            .serving => "Sharing\u{2026}",
            .serve_failed => "Tailscale did not finish.",
            .https_off => "HTTPS is off in your Tailscale network.",
            .port_busy => fmt(buf, "Port {d} is in use.", .{s.port}) catch "The port is in use.",
            else => if (s.run) "Only your devices can open it" else "Run the command below yourself.",
        },
        else => return if (done) (fmt(buf, "{d} phone{s} paired", .{ s.devices, if (s.devices == 1) "" else "s" }) catch "Paired") else "Works once, for 2 minutes",
    }
}

fn detailText(s: remote.Snapshot, buf: []u8) []const u8 {
    if (rs.currentStep(s.steps) == 2) return phone_help;
    const fmt = std.fmt.bufPrint;
    return switch (s.setup) {
        .no_tailscale => "Downloads the signed Tailscale installer (about 23 MB) from pkgs.tailscale.com, checks its signature, then opens it. You enter your Mac password in the installer, not in MeowTerm.",
        .installing => "In the installer press Continue, then Install, and enter your Mac password. If macOS says a system extension was blocked, open Privacy & Security and press Allow.",
        .dl_failed => fmt(buf, "{s}. Check your network, then try again, or download it in your browser.", .{if (s.dl_text.len > 0) s.dl_text else "The download failed"}) catch "The download failed.",
        .port_busy => fmt(buf, "Another program is using port {d}, so MeowTerm cannot listen. Quit that program, or set another port in Settings > Phone remote > Port.", .{s.port}) catch "Another program is using the port.",
        .serve_failed => blk: {
            const hint: []const u8 = if (std.mem.indexOf(u8, s.job_line, "already exists") != null)
                "Reset it in Terminal with  tailscale serve reset  and try again, or pick another HTTPS port."
            else
                "Try again, or copy the command and run it in Terminal to see the whole message.";
            if (s.job_exit < 0) break :blk fmt(buf, "It did not finish in 20 seconds. {s}", .{hint}) catch hint;
            break :blk fmt(buf, "Exit {d}: \"{s}\". {s}", .{ s.job_exit, s.job_line, hint }) catch hint;
        },
        .https_off => "Turn on HTTPS once in the Tailscale admin console (DNS > HTTPS Certificates > Enable HTTPS). Tailscale lists your machine names in a public certificate log when you do.",
        else => "",
    };
}

/// The block under the open step, if it has one.
fn detailOf(s: remote.Snapshot) rs.Detail {
    const cur = rs.currentStep(s.steps) orelse return .{};
    if (cur == 2) return if (how_open) .{ .kind = .info, .after = 2 } else .{};
    var d = rs.detailOf(s.setup, s.run, haveQr(s));
    if (d.kind == .progress and remote.downloadItem() == null) d.kind = .none;
    if (d.after != cur) d.kind = .none;
    return d;
}

/// The buttons of the open step: the first sits in the step's row, the rest at the bottom left.
fn stepActions(s: remote.Snapshot) rs.Actions {
    const cur = rs.currentStep(s.steps) orelse return rs.actionsOf(s.setup, actionCtx(s));
    if (cur == 2) return .{};
    if (cur == 4) return rs.Actions.of(&.{.show_code});
    return rs.actionsOf(s.setup, actionCtx(s));
}

/// Height of the block under a row: the numbers of the design page (box 20 + 16 per line + 4, command 62, progress 56, QR side + 36).
fn detailHeight(s: remote.Snapshot, d: rs.Detail, text: []const u8) f64 {
    return switch (d.kind) {
        .none => 0,
        .cmd => 62,
        .progress => 56,
        .qr => blk: {
            const q = remote.qrOf(signInLink(s)) orelse break :blk 0;
            break :blk @as(f64, @floatFromInt(q.size)) * 4 + 36;
        },
        .info, .warn, .danger => blk: {
            var sp: [max_lines]Span = undefined;
            const n = wrapSpans(text, box_w - 20, look.font.label, .regular, &sp);
            break :blk 20 + @as(f64, @floatFromInt(n)) * 16 + 4;
        },
    };
}

// Animation. Every effect is a time curve read at draw time. A 33 ms redraw runs only while a curve is still playing (and a 100 ms one
// while a step spins); with nothing playing no timer is armed. Under Reduce Motion every curve is already finished and the spinner holds still.
const check_ms: f64 = 420;
const qr_ms: f64 = 360;
const succ_ms: f64 = 900;

var spin_step: usize = 0;
var frame_armed = false;
var reduce_now = false;
var step_prev: [5]rm.Step = @splat(.unknown);
var step_t0: [5]i64 = @splat(0);
var step_valid = false;
var qr_t0: i64 = 0;
var qr_on = false;
var succ_t0: i64 = 0;
var succ_prev = false;
var pair_t0: i64 = 0;
var playing = false;

/// 0 to 1 over `dur` ms after `delay` ms from `t0` (a start time of 0 means nothing started: finished). Marks the card as still playing.
fn prog(t0: i64, delay: f64, dur: f64) f64 {
    if (reduce_now or t0 == 0) return 1;
    const t = (@as(f64, @floatFromInt(u.nowMs() - t0)) - delay) / dur;
    if (t < 1) playing = true;
    return std.math.clamp(t, 0, 1);
}

fn easeOut(t: f64) f64 {
    const k = 1 - t;
    return 1 - k * k * k;
}

fn frameTick(_: ?*anyopaque) callconv(.c) void {
    frame_armed = false;
    if ((mode != .setup and mode != .pair) or view == null) return;
    spin_step = @intCast(@mod(@divTrunc(u.nowMs(), 100), 12));
    view.?.msgSend(void, "setNeedsDisplay:", .{true});
}

/// After a draw: one more frame when a curve is playing or a step spins, else nothing.
fn armFrame(spinning: bool) void {
    if (frame_armed or reduce_now) return;
    if (!playing and !spinning) return;
    frame_armed = true;
    u.onMainAfter(if (playing) 33 else 100, null, frameTick);
}

/// Notes what changed since the last draw and starts the matching curve.
fn noteChanges(s: remote.Snapshot, d: rs.Detail) void {
    const now = u.nowMs();
    const ad = allDone(s);
    if (!step_valid) {
        step_prev = s.steps;
        step_valid = true;
        succ_prev = ad;
    } else {
        for (0..5) |i| if (s.steps[i] != step_prev[i]) {
            step_prev[i] = s.steps[i];
            step_t0[i] = now;
        };
        if (ad and !succ_prev) succ_t0 = now;
        succ_prev = ad;
    }
    const q = d.kind == .qr;
    if (q and !qr_on) qr_t0 = now;
    qr_on = q;
}

/// The check mark, drawn stroke by stroke: `t` 0 to 1 is how much of it is there.
fn drawCheck(cx: f64, cy: f64, t: f64, c: theme.Color, a: f64) void {
    const p0 = u.Point{ .x = cx - 4.2, .y = cy + 0.2 };
    const p1 = u.Point{ .x = cx - 1.4, .y = cy + 3.2 };
    const p2 = u.Point{ .x = cx + 4.4, .y = cy - 3.4 };
    const l1: f64 = 4.1;
    const l2: f64 = 8.4;
    const l = t * (l1 + l2);
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
    path.msgSend(void, "moveToPoint:", .{p0});
    if (l <= l1) {
        const f = l / l1;
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = p0.x + (p1.x - p0.x) * f, .y = p0.y + (p1.y - p0.y) * f }});
    } else {
        const f = (l - l1) / l2;
        path.msgSend(void, "lineToPoint:", .{p1});
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = p1.x + (p2.x - p1.x) * f, .y = p1.y + (p2.y - p1.y) * f }});
    }
    path.msgSend(void, "setLineWidth:", .{@as(f64, 2)});
    path.msgSend(void, "setLineCapStyle:", .{@as(u64, 1)});
    path.msgSend(void, "setLineJoinStyle:", .{@as(u64, 1)});
    draw.col(c, a).msgSend(void, "setStroke", .{});
    path.msgSend(void, "stroke", .{});
}

const success_h: f64 = 56;

fn allDone(s: remote.Snapshot) bool {
    return s.setup.canPair() and s.connected > 0;
}

/// Height of the block with the paired phones, one row each.
fn devicesH(devices: usize) f64 {
    return if (devices > 0) 34 + @as(f64, @floatFromInt(@min(devices, 6))) * dev_row_h else 0;
}

const dev_row_h: f64 = 54;

fn stepH(s: remote.Snapshot, i: usize, cur: ?usize) f64 {
    return if (s.steps[i] == .done or (cur != null and cur.? == i)) row_h else later_h;
}

fn setupHeight(s: remote.Snapshot, devices: usize) f64 {
    var tb: [400]u8 = undefined;
    const d = detailOf(s);
    var h = pad + head_h + detailHeight(s, d, detailText(s, &tb)) + devicesH(devices) + 12 + btn_h + 16;
    if (d.kind != .none) h += 8;
    if (allDone(s)) h += success_h;
    const cur = rs.currentStep(s.steps);
    for (0..rs.step_count) |i| h += stepH(s, i, cur);
    return h;
}

fn headerColor(s: remote.Snapshot, p: theme.Palette) theme.Color {
    if (!s.enabled) return p.secondary;
    for (s.steps) |st| if (st == .failed) return p.danger;
    return if (rs.doneCount(s.steps) == rs.step_count) p.success else p.secondary;
}

fn headerText(s: remote.Snapshot, buf: []u8) []const u8 {
    if (s.enabled and s.connected > 0) return std.fmt.bufPrint(buf, "{d} device{s} connected", .{ s.connected, if (s.connected == 1) "" else "s" }) catch "Connected";
    return rs.progressText(buf, s.enabled, s.steps);
}

fn drawRect(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    btn_n = 0;
    playing = false;
    reduce_now = overlay.reduceMotion();
    switch (mode) {
        .setup => drawSetup(),
        .pair => drawPair(),
        .bang => drawBang(),
    }
    const p = wnd.palette;
    if (foc) |f| if (f >= btn_n) {
        foc = null;
    };
    for (btn_buf[0..btn_n], 0..) |b, i| {
        if (b.id == Id.close) {
            if (hot == b.id) draw.fillRound(b.r, look.popup.ctlR(), p.surface_hover, 1);
            draw.textMid(b.label, b.r.x + btn_pad, b.r.y + b.r.h / 2, b.r.w, look.font.label, p.secondary, .medium);
        } else draw.button(b.r, b.label, look.font.label, look.popup.ctlR(), b.kind, hot == b.id, p);
        if (foc == i) draw.focusRing(b.r, look.popup.ctlR(), p);
    }
}

fn drawTitle(text: []const u8, right: []const u8, col: theme.Color) void {
    const p = wnd.palette;
    var room = inner_w;
    if (right.len > 0) {
        const tw = draw.textWidth(right, look.font.label, .medium);
        const r = u.Rect{ .x = W - pad - tw - 20, .y = pad, .w = tw + 20, .h = 24 };
        draw.fillRound(r, 12, p.surface, 1);
        draw.strokeRound(r, 12, p.text, look.alpha.border, look.stroke.hairline);
        draw.textMid(right, r.x + 10, r.y + 12, tw + 4, look.font.label, col, .medium);
        room -= r.w + 8;
    }
    draw.textMid(text, pad, pad + 12, room, 17, p.text, .semibold);
}

/// The close button at the bottom right, and `acts` from the left.
fn bottomButtons(acts: []const rs.Action, close_label: []const u8) void {
    const by = view_h - 16 - btn_h;
    var x = pad;
    for (acts) |a| x += addBtn(actId(a), x, by, a.label(), .normal) + 8;
    const cw = btnW(close_label);
    btn_buf[btn_n] = .{ .id = Id.close, .r = .{ .x = W - pad - cw, .y = by, .w = cw, .h = btn_h }, .label = close_label };
    btn_n += 1;
}

fn blockBtn(id: i32, x: f64, y: f64, w: f64, h: f64, label: []const u8, kind: draw.ButtonKind) void {
    btn_buf[btn_n] = .{ .id = id, .r = .{ .x = x, .y = y, .w = w, .h = h }, .label = label, .kind = kind };
    btn_n += 1;
}

fn mbText(buf: []u8, it: anytype) []const u8 {
    const mb: f64 = 1048576;
    var w = std.Io.Writer.fixed(buf);
    const done: f64 = @as(f64, @floatFromInt(it.done)) / mb;
    if (it.total > 0) w.print("{d:.1} of {d:.1} MB", .{ done, @as(f64, @floatFromInt(it.total)) / mb }) catch {} else w.print("{d:.1} MB", .{done}) catch {};
    if (it.speed >= 1) w.print(" \u{b7} {d:.1} MB/s", .{it.speed / mb}) catch {};
    if (it.etaSecs()) |e| w.print(" \u{b7} about {d} s left", .{e}) catch {};
    return w.buffered();
}

/// Draws the block under a row and returns where the next row starts (the design page's `drawDetail`).
fn drawDetail(s: remote.Snapshot, d: rs.Detail, text: []const u8, y: f64) f64 {
    const p = wnd.palette;
    const x0 = pad + mark_w + 12;
    const w0 = box_w;
    const top = y;
    switch (d.kind) {
        .none => return y,
        .cmd => {
            const label: []const u8 = if (s.run) "Runs once, for your own devices only (Serve, never Funnel):" else "Run this in Terminal yourself. MeowTerm does not run it:";
            draw.textMid(label, x0, top + 10, w0 - 70, look.font.caption, p.secondary, .regular);
            blockBtn(Id.copy_serve, W - pad - 62, top - 2, 62, 24, if (fsutil.now() < copied_until) "Copied" else "Copy", .normal);
            const box = u.Rect{ .x = x0, .y = top + 26, .w = w0, .h = 28 };
            draw.fillRound(box, look.radius.chip, p.surface, 1);
            draw.textMid(remote.serveCommand(&serve_buf), box.x + 8, box.y + 14, box.w - 16, look.font.caption, p.text, .code);
            return top + 62 + 4;
        },
        .progress => {
            const it = remote.downloadItem();
            const frac: f64 = if (it) |x| (x.fraction() orelse 0) else 0;
            draw.textMid("Tailscale-latest-macos.pkg", x0, top + 8, w0 - 60, look.font.caption, p.secondary, .regular);
            var pb: [12]u8 = undefined;
            const pct = std.fmt.bufPrint(&pb, "{d}%", .{@as(u32, @intFromFloat(@round(frac * 100)))}) catch "";
            draw.textMid(pct, x0 + w0 - 50, top + 8, 50, look.font.caption, p.text, .medium);
            draw.fillRound(.{ .x = x0, .y = top + 20, .w = w0, .h = 6 }, 3, p.surface, 1);
            if (frac > 0) draw.fillRound(.{ .x = x0, .y = top + 20, .w = w0 * frac, .h = 6 }, 3, p.accent, 1);
            var sb: [96]u8 = undefined;
            if (it) |x| draw.textMid(mbText(&sb, x), x0, top + 38, w0, look.font.caption, p.tertiary, .regular);
            return top + 56 + 4;
        },
        .qr => {
            const link = signInLink(s);
            const q = remote.qrOf(link) orelse return y;
            const m: f64 = 4;
            const side = @as(f64, @floatFromInt(q.size)) * m;
            const qa = easeOut(prog(qr_t0, 0, qr_ms));
            draw.fillRound(.{ .x = x0, .y = top + 2, .w = side + 20, .h = side + 20 }, 8, theme.Color.rgb(255, 255, 255), qa);
            for (0..q.size) |yy| for (0..q.size) |xx| {
                if (q.get(xx, yy)) draw.fillRect(.{ .x = x0 + 10 + @as(f64, @floatFromInt(xx)) * m, .y = top + 12 + @as(f64, @floatFromInt(yy)) * m, .w = m, .h = m }, theme.Color.rgb(0, 0, 0), qa);
            };
            const tx = x0 + side + 36;
            const tw = W - pad - tx;
            var ty = top + 12;
            draw.textMid("Sign in to Tailscale", tx, ty + 8, tw, 13, p.text, .semibold);
            ty += 17 + 2;
            const body = "Open the link on this Mac, or scan the code with your phone camera and sign in there.";
            var sp: [max_lines]Span = undefined;
            const n = wrapSpans(body, tw, look.font.label, .regular, &sp);
            drawLines(body, sp[0..n], tx, ty + 8, tw, look.font.label, p.secondary, .regular, 17);
            ty += @as(f64, @floatFromInt(n)) * 17;
            const tail = if (std.mem.startsWith(u8, link, "https://")) link[8..] else link;
            draw.textMid(tail, tx, ty + 8, tw, look.font.caption, p.tertiary, .code);
            var bx = tx;
            const by = top + side + 20 - 24;
            const w1 = btnW(rs.Action.open_browser.label());
            blockBtn(actId(.open_browser), bx, by, w1, 26, rs.Action.open_browser.label(), .primary);
            bx += w1 + 8;
            blockBtn(actId(.copy_link), bx, by, btnW(rs.Action.copy_link.label()), 26, if (fsutil.now() < copied_until) "Copied" else rs.Action.copy_link.label(), .normal);
            return top + side + 36 + 4;
        },
        .info, .warn, .danger => {
            const tone: theme.Color = if (d.kind == .danger) p.danger else if (d.kind == .warn) p.warning else p.accent;
            var sp: [max_lines]Span = undefined;
            const n = wrapSpans(text, w0 - 20, look.font.label, .regular, &sp);
            const h = 20 + @as(f64, @floatFromInt(n)) * 16;
            const r = u.Rect{ .x = x0, .y = top, .w = w0, .h = h };
            draw.fillRound(r, look.radius.chip, tone, 0.12);
            draw.strokeRound(r, look.radius.chip, tone, 0.55, 1);
            drawLines(text, sp[0..n], x0 + 10, top + 18, w0 - 20, look.font.label, p.text, .regular, 16);
            return top + h + 4;
        },
    }
}

fn drawSetup() void {
    const p = wnd.palette;
    const s = remote.snapshot();
    var hb: [48]u8 = undefined;
    drawTitle("Phone remote", headerText(s, &hb), headerColor(s, p));
    draw.textMid(lead, pad, pad + 38, inner_w, look.font.label, p.secondary, .regular);
    var y: f64 = pad + head_h;
    var nb: [200]u8 = undefined;
    var tb: [400]u8 = undefined;
    const d = detailOf(s);
    const dtext = detailText(s, &tb);
    noteChanges(s, d);
    var spinning = false;
    for (s.steps) |st| spinning = spinning or st == .busy;
    if (allDone(s)) {
        // Success: the banner fades in, the disc pops with a ring that spreads and fades, and the check draws itself.
        const t = prog(succ_t0, 0, succ_ms);
        const e = easeOut(t);
        const r = u.Rect{ .x = pad, .y = y, .w = inner_w, .h = success_h - 8 };
        draw.fillRound(r, look.popup.ctlR(), p.success, 0.14 * e);
        const d0: f64 = 28 * (0.6 + 0.4 * e);
        draw.fillDot(pad + 28, y + 24, d0, p.success);
        if (t < 1) draw.strokeDot(pad + 28, y + 24, 28 + 34 * e, p.success, 0.6 * (1 - t), 2);
        drawCheck(pad + 28, y + 24, prog(succ_t0, 150, check_ms), if (p.is_light) theme.Color.rgb(255, 255, 255) else p.backdrop, 1);
        draw.textMid("You are connected", pad + 54, y + 16, inner_w - 64, look.font.body, p.text, .semibold);
        draw.textMid("Works from anywhere while this Mac is awake and MeowTerm is open.", pad + 54, y + 34, inner_w - 64, look.font.caption, p.secondary, .regular);
        y += success_h;
    }
    const cur = rs.currentStep(s.steps);
    const acts = if (s.enabled) stepActions(s) else rs.actionsOf(.off, .{});
    var used: usize = 0;
    for (0..rs.step_count) |i| {
        const st = s.steps[i];
        const is_open = cur != null and cur.? == i;
        const h = stepH(s, i, cur);
        if (is_open) draw.fillRound(.{ .x = 8, .y = y, .w = W - 16, .h = h + (if (d.kind != .none) detailHeight(s, d, dtext) + 8 else 0) }, look.popup.ctlR(), p.surface_hover, 1);
        const cx = pad + mark_w / 2;
        const cy = y + h / 2;
        // A step that turns done draws its check mark; the others show their number, a spinner or an exclamation mark.
        switch (st) {
            .done => drawCheck(cx, cy, prog(step_t0[i], 80, check_ms), p.success, 1),
            .busy => draw.spinner(cx, cy, 12, p.working, spin_step),
            .failed => draw.symbolAt("exclamationmark.circle.fill", cx, cy, 14, 0.4, p.danger, 1),
            .todo, .unknown => {
                var db: [4]u8 = undefined;
                const n = std.fmt.bufPrint(&db, "{d}", .{i + 1}) catch "";
                const col = if (is_open) p.text else p.tertiary;
                draw.textMid(n, cx - draw.textWidth(n, look.font.body, .medium) / 2, cy, 16, look.font.body, col, .medium);
            },
        }
        const x = pad + mark_w + 12;
        var right = W - pad;
        if (is_open) {
            const label: []const u8 = if (i == 2) (if (how_open) "Hide" else "Show how") else if (acts.n > 0) acts.list[0].label() else "";
            if (label.len > 0) {
                const bw = btnW(label);
                blockBtn(if (i == 2) Id.how else actId(acts.list[0]), W - pad - bw, y + (h - 28) / 2, bw, 28, label, .primary);
                right -= bw + 10;
                used = 1;
            }
        }
        const note = rowNote(s, i, is_open, &nb);
        const tcol = if (st == .done or is_open) p.text else p.tertiary;
        draw.textMid(rs.step_titles[i], x, if (note.len > 0) y + 15 else cy, right - x, look.font.body, tcol, if (is_open) .semibold else .regular);
        if (note.len > 0) draw.textMid(note, x, y + 31, right - x, look.font.caption, if (is_open) p.secondary else p.tertiary, .regular);
        y += h;
        if (is_open and d.kind != .none) y = drawDetail(s, d, dtext, y) + 4;
    }
    var dv: [8]remote.DeviceView = undefined;
    const dn = @min(remote.deviceList(&dv), 6);
    shown_ids_n = dn;
    if (dn > 0) {
        draw.textMid("Paired phones", pad, y + 20, inner_w, look.font.label, p.tertiary, .semibold);
        y += 34;
    }
    for (dv[0..dn], 0..) |dd, i| {
        shown_ids[i] = dd.id;
        const card = u.Rect{ .x = pad, .y = y, .w = inner_w, .h = dev_row_h - 6 };
        draw.fillRound(card, look.popup.ctlR(), p.surface, 1);
        const nm = dd.name[0..dd.name_len];
        const icon: [:0]const u8 = if (std.mem.indexOf(u8, nm, "iPad") != null) "ipad" else "iphone";
        draw.symbolAt(icon, pad + 22, y + 24, 17, 0.4, p.secondary, 1);
        draw.textMid(nm, pad + 42, y + 16, 170, look.font.body, p.text, .medium);
        var ab: [24]u8 = undefined;
        var sb: [48]u8 = undefined;
        const sub = if (dd.connected) "Connected now" else (std.fmt.bufPrint(&sb, "Last seen {s}", .{rs.agoText(&ab, fsutil.now(), dd.last_seen)}) catch "Not connected");
        draw.textMid(sub, pad + 42, y + 34, 170, look.font.caption, if (dd.connected) p.success else p.secondary, .regular);
        const rv = btnW("Forget");
        blockBtn(Id.revoke0 + @as(i32, @intCast(i)), W - pad - 10 - rv, y + 10, rv, 28, "Forget", .danger);
        const il: []const u8 = if (dd.input) "Can type" else "Read-only";
        const iwd = btnW("Read-only");
        blockBtn(Id.input0 + @as(i32, @intCast(i)), W - pad - 10 - rv - 8 - iwd, y + 10, iwd, 28, il, .normal);
        y += dev_row_h;
    }
    armFrame(spinning);
    // The rest of the open step's actions. The phone step can be marked by hand when no phone of this person can be seen.
    var rest: rs.Actions = .{};
    for (acts.list[@min(used, acts.n)..acts.n]) |a| {
        rest.list[rest.n] = a;
        rest.n += 1;
    }
    if (cur == 2) _ = addBtn(Id.mark_phone, pad, view_h - 16 - btn_h, "Mark as done", .normal);
    bottomButtons(rest.slice(), if (cur == null) "Close" else "Finish later");
}

fn pairHeight(p: remote.Pair) f64 {
    const side: f64 = if (remote.qrOf(p.link[0..p.link_len])) |q| @as(f64, @floatFromInt(q.size)) * 4 else 0;
    return pad + 40 + 28 + side + 24 + (if (hasHost(p)) @as(f64, 22) else 0) + 44 + 20 + btn_h + pad;
}

/// The QR holds a link (with the host) rather than the bare code.
fn hasHost(p: remote.Pair) bool {
    return p.link_len > 2 * rm.pair_bytes;
}

fn drawPair() void {
    const p = wnd.palette;
    drawTitle("Pair a phone", "", p.text);
    var y: f64 = pad + 40;
    const pr = pair orelse {
        draw.textMid("The code expired. Make a new one.", pad, y + 10, inner_w, look.font.body, p.secondary, .regular);
        var x = pad;
        x += addBtn(Id.new_code, x, view_h - pad - btn_h, "New code", .primary) + 8;
        _ = addBtn(Id.back, x, view_h - pad - btn_h, "Back", .normal);
        return closeBtn();
    };
    const left = @max(0, pr.left - (fsutil.now() - pair_at));
    var tb: [96]u8 = undefined;
    const host = hasHost(pr);
    const text = std.fmt.bufPrint(&tb, "{s} Expires in {d}:{d:0>2}.", .{ if (host) "Scan with the phone camera (Tailscale must be on), or type the code." else "Type this code on the phone page.", @divTrunc(left, 60), @mod(left, 60) }) catch "";
    draw.textMid(text, pad, y + 8, inner_w, look.font.label, p.secondary, .regular);
    y += 28;
    const link = pr.link[0..pr.link_len];
    if (remote.qrOf(link)) |q| {
        const m: f64 = 4;
        const side = @as(f64, @floatFromInt(q.size)) * m;
        const qx = (W - side) / 2;
        const qa = easeOut(prog(pair_t0, 0, qr_ms));
        draw.fillRound(.{ .x = qx - 10, .y = y - 4, .w = side + 20, .h = side + 20 }, 8, theme.Color.rgb(255, 255, 255), qa);
        for (0..q.size) |yy| for (0..q.size) |xx| {
            if (q.get(xx, yy)) draw.fillRect(.{ .x = qx + @as(f64, @floatFromInt(xx)) * m, .y = y + 6 + @as(f64, @floatFromInt(yy)) * m, .w = m, .h = m }, theme.Color.rgb(0, 0, 0), qa);
        };
        y += side + 24;
    }
    if (host) {
        draw.textMid("Link", pad, y + 8, 60, look.font.caption, p.tertiary, .semibold);
        draw.textMid(link, pad + 56, y + 8, inner_w - 56, look.font.caption, p.text, .code);
        y += 22;
    }
    draw.textMid("Code", pad, y + 8, 60, look.font.caption, p.tertiary, .semibold);
    draw.textMid(pr.code[0..16], pad + 56, y + 8, inner_w, look.font.body, p.text, .code);
    draw.textMid(pr.code[16..], pad + 56, y + 26, inner_w, look.font.body, p.text, .code);
    const by = view_h - pad - btn_h;
    var x = pad;
    if (host) x += addBtn(Id.copy_link, x, by, if (fsutil.now() < copied_until) "Copied" else "Copy link", .normal) + 8;
    x += addBtn(Id.copy_code, x, by, "Copy code", .normal) + 8;
    x += addBtn(Id.new_code, x, by, "New code", .normal) + 8;
    _ = addBtn(Id.back, x, by, "Back", .normal);
    closeBtn();
    armFrame(false);
}

fn closeBtn() void {
    const cw = btnW("Close");
    btn_buf[btn_n] = .{ .id = Id.close, .r = .{ .x = W - pad - cw, .y = view_h - pad - btn_h, .w = cw, .h = btn_h }, .label = "Close" };
    btn_n += 1;
}

fn drawBang() void {
    const p = wnd.palette;
    const b = remote.bangOf(bang_id) orelse return close();
    drawTitle("Run a command from your phone?", "", p.text);
    var y: f64 = pad + 40;
    const iw = W - 2 * pad;
    var tb: [160]u8 = undefined;
    const who = std.fmt.bufPrint(&tb, "{s} wants to type this into \"{s}\":", .{ b.deviceName(), b.titleText() }) catch "";
    draw.textMid(who, pad, y + 8, iw, look.font.label, p.secondary, .regular);
    y += 26;
    // The whole line, wrapped (never cut in the middle): what is shown is exactly what is typed.
    const box = u.Rect{ .x = pad, .y = y, .w = iw, .h = bang_box };
    draw.fillRound(box, look.radius.chip, p.surface, 1);
    var cb: [rm.max_cmd + 4]u8 = undefined;
    const shown = bangShown(&cb, b);
    draw.textWrapped(shown, .{ .x = box.x + 10, .y = box.y + 8, .w = box.w - 20, .h = box.h - 16 }, look.font.body, p.text, .code);
    y += bang_box + 6;
    var nb: [48]u8 = undefined;
    draw.textMid(std.fmt.bufPrint(&nb, "{d} characters", .{b.cmd_len}) catch "", pad, y + 8, iw, look.font.caption, p.tertiary, .regular);
    y += 20;
    if (b.danger) {
        draw.textMid("This looks risky (it can delete or change things for good).", pad, y + 8, iw, look.font.label, p.danger, .semibold);
        y += 24;
    }
    draw.textMid("No answer in 60 seconds counts as No. Nothing is typed until you press Allow.", pad, y + 8, iw, look.font.caption, p.tertiary, .regular);
    const by = view_h - pad - btn_h;
    var x = pad;
    if (bang_clipped) {
        draw.textMid("Too long to show in full, so Allow is off. Deny it.", pad, y + 32, iw, look.font.label, p.danger, .semibold);
    } else x += addBtn(Id.allow, x, by, "Allow", if (b.danger) .danger else .primary) + 8;
    _ = addBtn(Id.deny, x, by, "Deny", .normal);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(pointOf(self, ev));
    if (h != hot) {
        hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hot = -1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// The button the keyboard is on.
var foc: ?usize = null;

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const code = u.obj(ev).getProperty(u16, "keyCode");
    const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
    switch (code) {
        53 => {
            if (mode == .bang) _ = remote.decide(bang_id, false);
            close();
        },
        48 => if (btn_n > 0) {
            foc = if (foc) |f| (if (shift) (f + btn_n - 1) % btn_n else (f + 1) % btn_n) else if (shift) btn_n - 1 else 0;
            u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
        },
        36, 76, 49 => if (foc) |f| {
            if (f < btn_n) perform(btn_buf[f].id);
        } else if (code != 49 and mode == .setup) {
            // Return with nothing focused presses the filled button of the open step.
            for (btn_buf[0..btn_n]) |b| if (b.kind == .primary) return perform(b.id);
        },
        else => {},
    }
}

fn axPress(rest: []const u8) void {
    perform(std.fmt.parseInt(i32, rest, 10) catch return);
}

/// The steps as lines of text with their state, then the buttons that were drawn.
fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    var specs: [rs.step_count + 1 + btn_buf.len]a11y.Spec = undefined;
    var idb: [btn_buf.len][16]u8 = undefined;
    var nb: [rs.step_count][240]u8 = undefined;
    var n: usize = 0;
    if (mode == .setup) {
        const s = remote.snapshot();
        const cur = rs.currentStep(s.steps);
        var y = pad + head_h + (if (allDone(s)) success_h else 0);
        for (0..rs.step_count) |i| {
            var rb: [200]u8 = undefined;
            const open_step = cur != null and cur.? == i;
            const h = stepH(s, i, cur);
            const word: []const u8 = switch (s.steps[i]) {
                .done => "done",
                .busy => "in progress",
                .failed => "failed",
                .todo, .unknown => "not done",
            };
            specs[n] = .{ .role = a11y.roles.text, .rect = .{ .x = 8, .y = y, .w = W - 16, .h = h }, .label = std.fmt.bufPrint(&nb[i], "Step {d} of 5, {s}: {s}. {s}", .{ i + 1, word, rs.step_titles[i], rowNote(s, i, open_step, &rb) }) catch rs.step_titles[i] };
            n += 1;
            y += h;
        }
    }
    for (btn_buf[0..btn_n], 0..) |b, i| {
        specs[n] = .{ .role = a11y.roles.button, .label = b.label, .rect = b.r, .ident = std.fmt.bufPrint(&idb[i], "phone:{d}", .{b.id}) catch "" };
        n += 1;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

fn copy(text: []const u8) void {
    agents.copyText(text);
    copied_until = fsutil.now() + 2;
    if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
    u.onMainAfter(2100, null, redrawLater);
}

fn redrawLater(_: ?*anyopaque) callconv(.c) void {
    if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    foc = null;
    perform(hitAt(pointOf(self, ev)));
}

/// What a button does, for a click, a key and VoiceOver alike.
fn perform(id: i32) void {
    const w = win orelse return;
    switch (id) {
        Id.close => {
            if (mode == .bang) _ = remote.decide(bang_id, false);
            close();
        },
        Id.copy_serve => {
            var b: [160]u8 = undefined;
            copy(remote.serveCommand(&b));
        },
        Id.mark_phone => {
            const s = remote.snapshot();
            @import("settings.zig").commit("remote-phone-tailscale", if (s.steps[2] == .done and s.devices == 0) "false" else "true");
            remote.updateChip();
        },
        Id.how => {
            how_open = !how_open;
            openSetup(w);
        },
        Id.new_code => showPairing(w),
        Id.copy_link => if (pair) |p| copy(p.link[0..p.link_len]),
        Id.copy_code => if (pair) |p| copy(p.code[0..]),
        Id.back => {
            remote.pairingCancel();
            openSetup(w);
        },
        Id.allow => {
            _ = remote.decide(bang_id, true);
            close();
        },
        Id.deny => {
            _ = remote.decide(bang_id, false);
            close();
        },
        else => {
            if (id >= Id.act0 and id < Id.act0 + 64) {
                const a = std.enums.fromInt(rs.Action, id - Id.act0) orelse return;
                return act(a, w);
            }
            // The row's device id was recorded when it was drawn: a list that changed since cannot move the click to another phone.
            if (id >= Id.input0 and id < Id.input0 + 8) {
                const i: usize = @intCast(id - Id.input0);
                if (i < shown_ids_n) remote.toggleDeviceInput(&shown_ids[i]);
            } else if (id >= Id.revoke0 and id < Id.revoke0 + 8) {
                const i: usize = @intCast(id - Id.revoke0);
                if (i < shown_ids_n) remote.revokeDevice(&shown_ids[i]);
            }
        },
    }
}

/// A button of the setup card. Everything that starts a Tailscale command goes through `remote.tsAction` (one press, one command).
fn act(a: rs.Action, w: *Win) void {
    const s = remote.snapshot();
    switch (a) {
        .turn_on => @import("settings.zig").commit("remote-enabled", "true"),
        .recheck => {
            remote.refreshTailscale();
            u.onMainAfter(2500, null, redrawLater);
        },
        .download, .try_download => remote.startDownload(),
        .cancel_download => remote.cancelDownload(),
        .download_browser => remote.openDownloadPage(),
        .open_privacy => remote.openPrivacy(),
        .open_installer => remote.openInstaller(),
        .open_tailscale => remote.openTailscaleApp(),
        .turn_on_tailscale => _ = remote.tsAction(.up),
        .sign_in => {
            fallback_opened = false;
            _ = remote.tsAction(.signin);
        },
        .open_browser => remote.openSignIn(signInLink(s)),
        .copy_link => copy(signInLink(s)),
        .open_admin => remote.openAdmin(if (s.setup == .needs_approval) "https://login.tailscale.com/admin/machines" else s.admin_url),
        .link, .try_link, .https_done => {
            remote.tsClearServe();
            _ = remote.tsAction(.link);
        },
        .cancel_link => remote.tsCancel(),
        .copy_command => {
            var b: [160]u8 = undefined;
            copy(remote.serveCommand(&b));
        },
        .open_settings, .settings => {
            close();
            @import("settings.zig").show(model_settings.Page.phone);
        },
        .show_code => showPairing(w),
        .pause => {
            close();
            @import("settings.zig").commit("remote-enabled", "false");
        },
    }
}

// While the card waits on the outside world (spec 5.5) it looks again every 2 seconds. One chain at a time; it ends with the
// card and in every state that needs a click. Nothing runs while the card is closed.

var poll_armed = false;

fn armPoll() void {
    if (poll_armed or mode != .setup or view == null) return;
    if (!remote.snapshot().setup.polls()) return;
    poll_armed = true;
    u.onMainAfter(2000, null, pollTick);
}

fn pollTick(_: ?*anyopaque) callconv(.c) void {
    poll_armed = false;
    if (mode != .setup or view == null) return;
    const s = remote.snapshot();
    if (!s.setup.polls()) return;
    remote.refreshTailscale();
    // Spec U1: no sign-in link 8 s after Sign in: end the command and open the Tailscale app, which has its own window.
    if (s.setup == .signed_out and !fallback_opened and s.job_busy and signInLink(s).len == 0 and s.signin_at > 0 and fsutil.now() - s.signin_at >= 8) {
        fallback_opened = true;
        remote.tsCancel();
        remote.openTailscaleApp();
    }
    armPoll();
}
