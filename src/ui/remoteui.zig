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
const W: f64 = 500;
const pad: f64 = 20;
const btn_h: f64 = 30;
const btn_pad: f64 = 14;

const Mode = enum { setup, pair, bang, welcome };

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
    const get_started: i32 = 14;
    const what: i32 = 15;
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
        view_class = u.defineClass("NSView", "MTRemotePanel", null, .{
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
    if (!remote.welcomeSeen()) return openWelcome(w);
    if (remote.snapshot().enabled) remote.refreshTailscale();
    fallback_opened = false;
    openSetup(w);
}

fn deviceCount() usize {
    var dv: [8]remote.DeviceView = undefined;
    return remote.deviceList(&dv);
}

fn openWelcome(w: *Win) void {
    open(w, .welcome, welcomeHeight());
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

fn stepColor(s: rm.Step, p: theme.Palette) theme.Color {
    return switch (s) {
        .done => p.success,
        .todo => p.warning,
        .unknown, .busy => p.tertiary,
        .failed => p.danger,
    };
}

fn stepMark(s: rm.Step) []const u8 {
    return switch (s) {
        .done => "\u{2713}",
        .todo => "\u{2022}",
        .unknown => "?",
        .failed => "!",
        .busy => "\u{2026}",
    };
}

fn chipColor(s: rm.ChipState, p: theme.Palette) theme.Color {
    return switch (s) {
        .setup => p.warning,
        .ready, .off => p.tertiary,
        .connected => p.success,
        .failed => p.danger,
    };
}

pub fn colorOf(s: rm.ChipState, p: theme.Palette) theme.Color {
    return chipColor(s, p);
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
const off_body = "Use your open agent sessions from your phone. Phone remote is off, so no port is open on this Mac.";
const off_points = [3]struct { icon: [:0]const u8, head: []const u8, text: []const u8 }{
    .{ .icon = "network", .head = "Why Tailscale", .text = "A free private network between your own devices. Nobody else can reach this Mac, and nothing is on the public internet." },
    .{ .icon = "person.crop.circle", .head = "What you need", .text = "A Tailscale account (sign in with Google, Microsoft, Apple or GitHub) and the Tailscale app on this Mac and on your phone." },
    .{ .icon = "moon.zzz", .head = "Good to know", .text = "Works from anywhere, as long as this Mac is awake and MeowTerm is open." },
};
const off_point_h: f64 = 52;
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

fn rowNote(s: remote.Snapshot, i: usize, buf: []u8) []const u8 {
    const st = s.setup;
    const fmt = std.fmt.bufPrint;
    switch (i) {
        0 => return switch (st) {
            .off => "",
            .checking => "Checking Tailscale\u{2026}",
            .no_tailscale => if (s.run) "Tailscale is not installed here. MeowTerm can download its installer and open it for you." else "Not found. Install it from tailscale.com/download.",
            .downloading => "Downloading Tailscale\u{2026}",
            .dl_failed => "Could not download Tailscale.",
            .installing => "Installer opened. Finish it, then come back here.",
            .not_running => "The Tailscale app is not running.",
            .stopped => if (s.job_exit != 0 and !s.up_running and s.job_line.len > 0)
                (fmt(buf, "Could not turn it on: {s}. Open Tailscale and choose Connect.", .{s.job_line}) catch "Could not turn it on. Open Tailscale and choose Connect.")
            else
                "Installed but switched off. Press Turn on to connect it (runs: tailscale up --timeout=60s).",
            .signed_out => if (fallback_opened) "Tailscale opened. Sign in in its window." else if (signInLink(s).len > 0) "Sign in with Google, Microsoft, Apple or GitHub. Use the account you will also use on your phone." else if (s.up_running or s.job_busy) "Looking for the sign-in link\u{2026}" else "Press Sign in. Use the SAME account on your phone later (runs: tailscale up --json --timeout=300s).",
            .connecting => "Signed in. Connecting to your tailnet\u{2026}",
            .needs_approval => "Signed in. Your tailnet admin must approve this Mac.",
            else => if (!s.run or s.probe.dns_len == 0) "Found on this Mac." else (fmt(buf, "Running as {s}.", .{s.probe.dnsText()}) catch "Running."),
        },
        1 => return switch (st) {
            .off => "",
            .serve_confirm => "One-time step: lets your phone reach MeowTerm, privately. Press Link to run the command below.",
            .serving => "Running tailscale serve\u{2026}",
            .serve_failed => "tailscale serve did not finish.",
            .https_off => "Your tailnet has HTTPS certificates turned off.",
            .ready, .phone_found, .paired => if (!s.run) "Tailscale is not run by MeowTerm. Run the command below yourself." else if (s.url.len > 0) (fmt(buf, "Serving port {d} at {s}.", .{ s.port, s.url }) catch "Serving.") else (fmt(buf, "Serving port {d}.", .{s.port}) catch "Serving."),
            .port_busy => "Waits for the server.",
            .signed_out => "Waits for sign-in.",
            .needs_approval => "Waits for approval.",
            .checking => "Waits for the step above.",
            else => "Waits for Tailscale.",
        },
        2 => {
            if (st.isReady()) {
                if (s.probe.phone_peer) return fmt(buf, "Found: {s} on your tailnet.", .{s.probe.phoneText()}) catch "Found on your tailnet.";
                if (s.steps[2] == .done) return if (s.devices > 0 and !s.phone_marked) "A phone is paired." else "Marked done.";
                if (s.pairing_left > 0 and s.run) return "On the phone: open Tailscale and turn the VPN on.";
                return "Install Tailscale from the App Store or Play Store, sign in with the SAME account, turn it on.";
            }
            return switch (st) {
                .off => "",
                .serve_confirm, .serving, .serve_failed, .https_off, .checking => "Waits for the step above.",
                .port_busy => "Waits for the server.",
                .signed_out => "Waits for sign-in.",
                .needs_approval => "Waits for approval.",
                else => "Waits for Tailscale.",
            };
        },
        3 => {
            if (st.isReady()) {
                if (s.pairing_left > 0) return "A code is showing. It lasts 2 minutes and works once.";
                return if (s.steps[3] == .done) "A code was shown." else "Press Show pairing code below, then scan it with the phone camera.";
            }
            return if (st == .port_busy) "Waits for the server." else if (st == .off) "" else "Waits for the step above.";
        },
        else => return if (s.devices > 0) (fmt(buf, "{d} phone{s} paired.", .{ s.devices, if (s.devices == 1) "" else "s" }) catch "Paired.") else "Nothing connected yet.",
    }
}

fn detailText(s: remote.Snapshot, buf: []u8) []const u8 {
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

fn detailOf(s: remote.Snapshot) rs.Detail {
    var d = rs.detailOf(s.setup, s.run, haveQr(s));
    if (d.kind == .progress and remote.downloadItem() == null) d.kind = .none;
    return d;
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
            const n = wrapSpans(text, inner_w - 26 - 20, look.font.label, .regular, &sp);
            break :blk 20 + @as(f64, @floatFromInt(n)) * 16 + 4;
        },
    };
}

// Animation. Every effect is a time curve read at draw time. A 33 ms redraw runs only while a curve is still playing (and a 100 ms one
// while a step spins); with nothing playing no timer is armed. Under Reduce Motion every curve is already finished and the spinner holds still.
const step_ms: f64 = 300;
const check_ms: f64 = 420;
const qr_ms: f64 = 360;
const succ_ms: f64 = 900;

var spin_step: usize = 0;
var frame_armed = false;
var reduce_now = false;
var step_prev: [5]rm.Step = @splat(.unknown);
var step_from: [5]rm.Step = @splat(.unknown);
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
            step_from[i] = step_prev[i];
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

/// One step's status disc in state `st` at opacity `a`; `ck` is how much of the check mark is drawn (1 when it is not animating).
fn drawDisc(st: rm.Step, icon: [:0]const u8, cx: f64, cy: f64, a: f64, ck: f64, p: theme.Palette) void {
    if (a <= 0.01) return;
    switch (st) {
        .done => {
            draw.fillDotAlpha(cx, cy, 22, p.success, a);
            drawCheck(cx, cy, ck, p.accent_fg, a);
        },
        .busy => {
            draw.strokeDot(cx, cy, 22, p.accent, 0.5 * a, 1.5);
            if (a > 0.99) draw.spinner(cx, cy, 12, p.accent, spin_step);
        },
        .failed => {
            draw.fillDotAlpha(cx, cy, 22, p.danger, a);
            draw.symbolAt("exclamationmark", cx, cy, 11, 0.8, p.accent_fg, a);
        },
        .todo => {
            draw.fillDotAlpha(cx, cy, 22, p.warning, 0.18 * a);
            draw.strokeDot(cx, cy, 22, p.warning, 0.9 * a, 1.5);
            draw.symbolAt(icon, cx, cy, 11, 0.4, p.warning, a);
        },
        .unknown => {
            draw.strokeDot(cx, cy, 22, p.tertiary, 0.6 * a, 1.5);
            draw.symbolAt(icon, cx, cy, 11, 0.3, p.tertiary, a);
        },
    }
}

const success_h: f64 = 56;

fn allDone(s: remote.Snapshot) bool {
    return s.setup.isReady() and s.connected > 0;
}

/// Height of the phones block: one row each, or the empty state once the setup is ready.
fn devicesH(s: remote.Snapshot, devices: usize) f64 {
    if (devices > 0) return 4 + 26 + @as(f64, @floatFromInt(@min(devices, 6))) * dev_row_h;
    if (s.setup.isReady()) return 4 + 26 + empty_h;
    return 0;
}

const dev_row_h: f64 = 54;
const empty_h: f64 = 64;

fn setupHeight(s: remote.Snapshot, devices: usize) f64 {
    if (s.setup == .off) {
        var sp: [max_lines]Span = undefined;
        const n = wrapSpans(off_body, inner_w, look.font.body, .regular, &sp);
        return pad + 36 + @as(f64, @floatFromInt(n)) * 18 + 10 + off_points.len * off_point_h + 20 + btn_h + pad;
    }
    var tb: [400]u8 = undefined;
    const d = detailOf(s);
    const dh = detailHeight(s, d, detailText(s, &tb));
    return pad + 36 + (if (allDone(s)) success_h else 0) + 5 * row_h + dh + devicesH(s, devices) + 20 + btn_h + pad;
}

fn headerDot(s: remote.Snapshot, p: theme.Palette) theme.Color {
    return switch (s.setup) {
        .off, .checking => p.tertiary,
        .no_tailscale, .not_running, .stopped, .signed_out, .needs_approval, .serve_confirm, .downloading, .installing, .connecting, .serving => p.warning,
        .ready, .phone_found, .paired => if (s.connected > 0) p.success else p.tertiary,
        .port_busy, .serve_failed, .https_off, .dl_failed => p.danger,
    };
}

fn headerText(s: remote.Snapshot, buf: []u8) []const u8 {
    return switch (s.setup) {
        .port_busy => std.fmt.bufPrint(buf, "Port {d} is in use", .{s.port}) catch "Port is in use",
        .ready, .phone_found, .paired => if (s.connected > 0) (std.fmt.bufPrint(buf, "{d} device{s} connected", .{ s.connected, if (s.connected == 1) "" else "s" }) catch "Connected") else "Ready, waiting for a phone",
        else => rs.headerRight(s.setup),
    };
}

fn drawRect(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    btn_n = 0;
    playing = false;
    reduce_now = overlay.reduceMotion();
    switch (mode) {
        .welcome => drawWelcome(),
        .setup => drawSetup(),
        .pair => drawPair(),
        .bang => drawBang(),
    }
    const p = wnd.palette;
    for (btn_buf[0..btn_n]) |b| {
        if (b.id == Id.what) {
            if (hot == b.id) draw.fillRound(b.r, look.radius.control, p.surface_hover, 0.8);
            draw.symbolAt("questionmark.circle", b.r.x + btn_pad - 2, b.r.y + b.r.h / 2, 12, 0.4, p.accent, 1);
            draw.textMid(b.label, b.r.x + btn_pad + 10, b.r.y + b.r.h / 2, b.r.w, look.font.label, p.accent, .medium);
        } else if (b.id == Id.close) {
            if (hot == b.id) draw.fillRound(b.r, look.radius.control, p.surface_hover, 0.8);
            draw.textMid(b.label, b.r.x + btn_pad, b.r.y + b.r.h / 2, b.r.w, look.font.label, p.secondary, .medium);
        } else draw.button(b.r, b.label, look.font.label, look.radius.control, b.kind, hot == b.id, p);
    }
}

fn drawTitle(text: []const u8, right: []const u8, dot: theme.Color) void {
    const p = wnd.palette;
    draw.textMid(text, pad, pad + 12, W - 2 * pad, look.font.title2, p.text, .bold);
    if (right.len > 0) {
        const tw = draw.textWidth(right, look.font.label, .regular);
        draw.fillDot(W - pad - tw - 12, pad + 12, 8, dot);
        draw.textMid(right, W - pad - tw, pad + 12, tw + 4, look.font.label, p.secondary, .regular);
    }
}

fn bottomButtons(acts: []const rs.Action) void {
    const by = view_h - pad - btn_h;
    var x = pad;
    for (acts, 0..) |a, i| x += addBtn(actId(a), x, by, a.label(), if (i == 0) .primary else .normal) + 8;
    const cw = btnW("Close");
    btn_buf[btn_n] = .{ .id = Id.close, .r = .{ .x = W - pad - cw, .y = by, .w = cw, .h = btn_h }, .label = "Close" };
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
    const x0 = pad + 26;
    const w0 = inner_w - 26;
    const top = y - 4;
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
    const state = rm.chipState(.{ .enabled = s.enabled, .bind_failed = s.bind_failed, .ready = s.setup.isReady(), .connected = s.connected });
    _ = state;
    drawTitle("Phone remote", headerText(s, &hb), headerDot(s, p));
    const wl = "What is this?";
    const wx = pad + draw.textWidth("Phone remote", look.font.title2, .bold) + 14;
    blockBtn(Id.what, wx, pad + 1, draw.textWidth(wl, look.font.label, .medium) + 2 * btn_pad, 22, wl, .normal);
    var y: f64 = pad + 36;
    if (s.setup == .off) {
        var sp: [max_lines]Span = undefined;
        const n = wrapSpans(off_body, inner_w, look.font.body, .regular, &sp);
        drawLines(off_body, sp[0..n], pad, y + 10, inner_w, look.font.body, p.secondary, .regular, 18);
        y += @as(f64, @floatFromInt(n)) * 18 + 10;
        for (off_points) |pt| {
            draw.fillRound(.{ .x = pad, .y = y + 4, .w = 32, .h = 32 }, 9, p.accent, 0.14);
            draw.symbolAt(pt.icon, pad + 16, y + 20, 15, 0.4, p.accent, 1);
            draw.textMid(pt.head, pad + 44, y + 10, inner_w - 44, look.font.body, p.text, .semibold);
            var sp2: [max_lines]Span = undefined;
            const n2 = wrapSpans(pt.text, inner_w - 44, look.font.caption, .regular, &sp2);
            drawLines(pt.text, sp2[0..n2], pad + 44, y + 28, inner_w - 44, look.font.caption, p.secondary, .regular, 14);
            y += off_point_h;
        }
        return bottomButtons(rs.actionsOf(.off, .{}).slice());
    }
    var nb: [200]u8 = undefined;
    var tb: [400]u8 = undefined;
    const d = detailOf(s);
    const dtext = detailText(s, &tb);
    const titles = [5][]const u8{ "Install Tailscale and sign in on this Mac", "Link MeowTerm to your private network", "Install Tailscale on your phone", "Scan the pairing code", "Phone connected" };
    const icons = [5][:0]const u8{ "desktopcomputer", "link", "iphone", "qrcode", "checkmark.seal" };
    noteChanges(s, d);
    var spinning = false;
    for (s.steps) |st| spinning = spinning or st == .busy;
    if (allDone(s)) {
        // Success: the banner fades in, the disc pops with a ring that spreads and fades, and the check draws itself.
        const t = prog(succ_t0, 0, succ_ms);
        const e = easeOut(t);
        const r = u.Rect{ .x = pad, .y = y, .w = inner_w, .h = success_h - 8 };
        draw.fillRound(r, look.radius.chip, p.success, 0.14 * e);
        draw.strokeRound(r, look.radius.chip, p.success, 0.5 * e, 1);
        const d0: f64 = 28 * (0.6 + 0.4 * e);
        draw.fillDot(pad + 28, y + 24, d0, p.success);
        if (t < 1) draw.strokeDot(pad + 28, y + 24, 28 + 34 * e, p.success, 0.6 * (1 - t), 2);
        drawCheck(pad + 28, y + 24, prog(succ_t0, 150, check_ms), p.accent_fg, 1);
        draw.textMid("You are connected", pad + 54 + 10 * (1 - e), y + 16, inner_w - 64, look.font.body, p.text, .semibold);
        draw.textMid("Works from anywhere. Keep this Mac awake and MeowTerm open.", pad + 54 + 10 * (1 - e), y + 34, inner_w - 64, look.font.caption, p.secondary, .regular);
        y += success_h;
    }
    for (0..5) |i| {
        const st = s.steps[i];
        const cx = pad + 11;
        const cy = y + 14;
        // Progress line down to the next step: green once this step is done.
        if (i < 4) draw.fillRect(.{ .x = cx - 0.75, .y = cy + 13, .w = 1.5, .h = row_h - 26 + 2 }, if (st == .done) p.success else p.tertiary, if (st == .done) 0.8 else 0.35);
        // A state change crossfades the disc (old out, new in) and slides the note in; a step turning done draws its check mark.
        const tt = prog(step_t0[i], 0, step_ms);
        if (tt < 1) drawDisc(step_from[i], icons[i], cx, cy, 1 - tt, 1, p);
        drawDisc(st, icons[i], cx, cy, tt, if (st == .done) prog(step_t0[i], 80, check_ms) else 1, p);
        const slide = 8 * (1 - easeOut(tt));
        draw.textMid(titles[i], pad + 32, y + 11, inner_w - 32, look.font.body, if (st == .unknown) p.secondary else p.text, .semibold);
        // "Mark done" stays as the fallback when no phone of this person can be seen (spec U6).
        const mark_btn = i == 2 and s.setup.isReady() and !s.probe.phone_peer and !(s.devices > 0 and st == .done and !s.phone_marked);
        const note_w = inner_w - 26 - (if (mark_btn) @as(f64, 90) else 0);
        draw.textMid(rowNote(s, i, &nb), pad + 32 + slide, y + 29, note_w - 6, look.font.caption, p.secondary, .regular);
        if (mark_btn) {
            const label2: []const u8 = if (st == .done) "Undo" else "Mark done";
            const w2 = btnW(label2);
            blockBtn(Id.mark_phone, W - pad - w2, y + 6, w2, 26, label2, .normal);
        }
        y += row_h;
        if (d.kind != .none and d.after == i) y = drawDetail(s, d, dtext, y);
    }
    var dv: [8]remote.DeviceView = undefined;
    const dn = @min(remote.deviceList(&dv), 6);
    shown_ids_n = dn;
    if (dn > 0 or s.setup.isReady()) {
        y += 4;
        draw.symbolAt("iphone", pad + 7, y + 8, 12, 0.4, p.secondary, 1);
        draw.textMid("Connected devices", pad + 20, y + 8, inner_w - 20, look.font.label, p.secondary, .semibold);
        y += 26;
    }
    if (dn == 0 and s.setup.isReady()) {
        const r = u.Rect{ .x = pad, .y = y, .w = inner_w, .h = empty_h - 6 };
        draw.strokeDashed(r, look.radius.chip, p.tertiary, 0.6, 1, 4, 3);
        draw.symbolAt("iphone", pad + 30, y + (empty_h - 6) / 2, 20, 0.3, p.tertiary, 1);
        draw.textMid("No phone yet", pad + 60, y + 16, inner_w - 72, look.font.body, p.text, .semibold);
        draw.textMid("Install Tailscale on it, sign in with the same account, then press Show pairing code and scan it.", pad + 60, y + 36, inner_w - 72, look.font.caption, p.secondary, .regular);
        y += empty_h;
    }
    for (dv[0..dn], 0..) |dd, i| {
        shown_ids[i] = dd.id;
        const card = u.Rect{ .x = pad, .y = y, .w = inner_w, .h = dev_row_h - 6 };
        draw.fillRound(card, look.radius.chip, p.surface, 1);
        const nm = dd.name[0..dd.name_len];
        const icon: [:0]const u8 = if (std.mem.indexOf(u8, nm, "iPad") != null) "ipad" else "iphone";
        draw.fillRound(.{ .x = pad + 10, .y = y + 9, .w = 30, .h = 30 }, 9, p.accent, 0.14);
        draw.symbolAt(icon, pad + 25, y + 24, 15, 0.4, p.accent, 1);
        const live: theme.Color = if (dd.connected) p.success else p.tertiary;
        draw.fillDot(pad + 50 + draw.textWidth(nm, look.font.body, .medium) + 10, y + 16, 8, live);
        draw.textMid(nm, pad + 50, y + 16, 150, look.font.body, p.text, .medium);
        var ab: [24]u8 = undefined;
        var sb: [48]u8 = undefined;
        const sub = if (dd.connected) "Live now" else (std.fmt.bufPrint(&sb, "Idle, last seen {s}", .{rs.agoText(&ab, fsutil.now(), dd.last_seen)}) catch "Idle");
        draw.textMid(sub, pad + 50, y + 34, 170, look.font.caption, p.secondary, .regular);
        const rv = btnW("Revoke");
        blockBtn(Id.revoke0 + @as(i32, @intCast(i)), W - pad - 10 - rv, y + 10, rv, 26, "Revoke", .danger);
        const il: []const u8 = if (dd.input) "Input: on" else "Input: off";
        const iwd = btnW("Input: off");
        blockBtn(Id.input0 + @as(i32, @intCast(i)), W - pad - 10 - rv - 8 - iwd, y + 10, iwd, 26, il, .normal);
        y += dev_row_h;
    }
    armFrame(spinning);
    bottomButtons(rs.actionsOf(s.setup, actionCtx(s)).slice());
}

const welcome_points = [4]struct { icon: [:0]const u8, head: []const u8, text: []const u8 }{
    .{ .icon = "network", .head = "What is Tailscale?", .text = "A free private network between your own devices. Phone and Mac find each other over it, and nobody else can reach this Mac." },
    .{ .icon = "person.crop.circle", .head = "What you need", .text = "The Tailscale app on your phone, signed in with the SAME account as on this Mac (Google, Apple, Microsoft or GitHub), and its VPN switched on." },
    .{ .icon = "globe", .head = "Works from anywhere", .text = "At home, at work or on mobile data. The Mac only has to be awake with MeowTerm open." },
    .{ .icon = "lock.shield", .head = "Private by design", .text = "Nothing is put on the public internet. Each phone is paired once with a code and can be revoked." },
};
const welcome_body = "See your open agent sessions and send them text from your phone, as if you typed on this Mac.";

fn welcomeHeight() f64 {
    var sp: [max_lines]Span = undefined;
    const n = wrapSpans(welcome_body, inner_w, look.font.body, .regular, &sp);
    return pad + 24 + 80 + 34 + @as(f64, @floatFromInt(n)) * 18 + 10 + welcome_points.len * off_point_h + 14 + btn_h + pad;
}

fn drawWelcome() void {
    const p = wnd.palette;
    // Mac, a private link with a lock, phone.
    const cy = pad + 24 + 30;
    const mx = W / 2 - 110;
    const px = W / 2 + 110;
    draw.fillDotAlpha(mx, cy, 56, p.accent, 0.14);
    draw.symbolAt("desktopcomputer", mx, cy, 24, 0.4, p.accent, 1);
    draw.fillDotAlpha(px, cy, 56, p.accent, 0.14);
    draw.symbolAt("iphone", px, cy, 24, 0.4, p.accent, 1);
    var k: usize = 0;
    while (k < 9) : (k += 1) {
        const x = mx + 36 + @as(f64, @floatFromInt(k)) * ((px - mx - 72) / 8);
        draw.fillDotAlpha(x, cy, 4, p.tertiary, 0.7);
    }
    draw.fillDot(W / 2, cy, 30, p.surface);
    draw.strokeDot(W / 2, cy, 30, p.accent, 0.8, 1.5);
    draw.symbolAt("lock.fill", W / 2, cy, 14, 0.5, p.accent, 1);
    var y: f64 = pad + 24 + 80;
    draw.textMid("Use your agents from your phone", pad, y + 6, inner_w, look.font.title2, p.text, .bold);
    y += 34;
    var sp: [max_lines]Span = undefined;
    const n = wrapSpans(welcome_body, inner_w, look.font.body, .regular, &sp);
    drawLines(welcome_body, sp[0..n], pad, y + 2, inner_w, look.font.body, p.secondary, .regular, 18);
    y += @as(f64, @floatFromInt(n)) * 18 + 10;
    for (welcome_points) |pt| {
        draw.fillRound(.{ .x = pad, .y = y + 4, .w = 32, .h = 32 }, 9, p.accent, 0.14);
        draw.symbolAt(pt.icon, pad + 16, y + 20, 15, 0.4, p.accent, 1);
        draw.textMid(pt.head, pad + 44, y + 10, inner_w - 44, look.font.body, p.text, .semibold);
        var sp2: [max_lines]Span = undefined;
        const n2 = wrapSpans(pt.text, inner_w - 44, look.font.caption, .regular, &sp2);
        drawLines(pt.text, sp2[0..n2], pad + 44, y + 28, inner_w - 44, look.font.caption, p.secondary, .regular, 14);
        y += off_point_h;
    }
    var x: f64 = pad;
    x += addBtn(Id.get_started, x, view_h - pad - btn_h, "Get started", .primary) + 8;
    closeBtn();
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

fn keyDown(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    if (u.obj(ev).getProperty(u16, "keyCode") != 53) return;
    if (mode == .bang) _ = remote.decide(bang_id, false);
    close();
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
    const w = win orelse return;
    const id = hitAt(pointOf(self, ev));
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
        Id.get_started => {
            @import("settings.zig").commit("remote-welcome-seen", "true");
            show(w);
        },
        Id.what => openWelcome(w),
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
