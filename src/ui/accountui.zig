//! The account window of one agent (a click on its chip in the title row): sign-in state, the account name when the CLI
//! prints one, and the buttons. "Sign in" opens a terminal tab that runs the agent's own login command, which opens the
//! system browser; there is no browser in MeowTerm. The state comes from the CLI's own status command (agent/auth.zig),
//! read again when this window opens and after the login tab closes. It is a popover of the overlay layer, so it is
//! drawn above the window's content, Settings included.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const overlay = @import("overlay.zig");
const wnd = @import("window.zig");
const a11y = @import("a11y.zig");
const pk = @import("panelkeys.zig");
const manager = @import("../agent/manager.zig");
const auth = @import("../agent/auth.zig");
const state = @import("../agent/state.zig");
const control = @import("../agent/control.zig");

const Win = wnd.Win;
const W: f64 = 380;
const H: f64 = 214;
const pad: f64 = 20;

var view_class: ?objc.Class = null;
var view: ?objc.Object = null;
var win: ?*Win = null;
var prov: manager.Provider = .claude;
var hot: i32 = -1;
var at: i32 = pk.none;

const id_close: i32 = 0;
const id_signin: i32 = 1;
const id_check: i32 = 2;

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// Opens the window for `p` on `w`, and reads the state again.
pub fn show(w: *Win, p: manager.Provider) void {
    const cls = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTAccountPanel", null, .{
            .{ "isFlipped", yes },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "keyDown:", keyDown },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
            .{ "isAccessibilityElement", yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", axLabel },
            .{ "accessibilityChildren", axChildren },
        }, null);
        a11y.registerPress("account:", axPressed);
        break :blk view_class.?;
    };
    win = w;
    prov = p;
    hot = -1;
    manager.authRefresh(p, true);
    const v = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = W, .h = H }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    view = v;
    at = pk.none;
    if (!pk.show(w.ns, v, W, H, closed)) closed(v.value);
}

fn closed(ctx: ?*anyopaque) void {
    // Ends the +1 of `alloc`. The context is the view this panel was opened with: showPopover can close an older
    // panel (and call this for it) after the global already points at the new view. The panel still holds the view
    // while this runs (it is released after the callback), so this cannot free it inside its own handler. When
    // showPopover failed the view was never added and this frees it.
    if (ctx != null) objc.Object.fromId(ctx).msgSend(void, "release", .{});
    // Only the popover that still owns the globals clears them: an older one closed by showPopover must not null the new one.
    if (view) |v| if (v.value == objc.Object.fromId(ctx).value) {
        view = null;
        win = null;
    };
}

/// The state changed (a check ended): the open window shows it.
pub fn refresh() void {
    if (view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

const btn_h: f64 = 30;
const btn_pad: f64 = 16;

fn btnW(label: []const u8) f64 {
    return draw.textWidth(label, look.font.label, .medium) + 2 * btn_pad;
}

fn signinLabel() []const u8 {
    return switch (manager.authOf(prov).status) {
        .signed_out => "Sign in",
        .signed_in => "Sign in again",
        else => "Open login tab",
    };
}

/// Buttons in one row at the bottom: the primary and "Check again" at the left, "Close" (a plain text button) at the right.
fn rect(i: i32) u.Rect {
    const y = H - pad - btn_h;
    const sw = btnW(signinLabel());
    return switch (i) {
        id_close => .{ .x = W - pad - btnW("Close"), .y = y, .w = btnW("Close"), .h = btn_h },
        id_signin => .{ .x = pad, .y = y, .w = sw, .h = btn_h },
        else => .{ .x = pad + sw + 8, .y = y, .w = btnW("Check again"), .h = btn_h },
    };
}

fn within(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(p: u.Point) i32 {
    for ([_]i32{ id_close, id_signin, id_check }) |i| if (within(rect(i), p)) return i;
    return -1;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn drawRect(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = wnd.palette;
    const s = manager.authOf(prov);
    const name = state.nameOf(prov);
    const iw = W - 2 * pad;
    draw.providerMark(prov, pad + 12, pad + 14, 24, p.text, @import("agentbar.zig").providerColor(prov));
    var tb: [64]u8 = undefined;
    draw.textMid(std.fmt.bufPrint(&tb, "{s} account", .{name}) catch name, pad + 36, pad + 14, iw - 36, look.font.title2, p.text, .bold);
    // Status row: a coloured dot and the state in words; the account (or what Sign in does) under it.
    const y0 = pad + 28 + 18;
    draw.fillDot(pad + 5, y0 + 9, 9, dotColor(s.status));
    draw.textMid(statusWord(s), pad + 20, y0 + 9, iw - 20, look.font.body, p.text, .semibold);
    var nb: [200]u8 = undefined;
    const sub: []const u8 = switch (s.status) {
        .signed_in => if (s.account_len > 0) s.accountText() else "Signed in, no account name given",
        .checking => "Asking the CLI\u{2026}",
        .signed_out => std.fmt.bufPrint(&nb, "Sign in opens a login tab and then your browser.", .{}) catch "",
        .unknown => "The CLI gave no usable answer.",
    };
    draw.textMid(sub, pad + 20, y0 + 30, iw - 20, look.font.label, p.secondary, .regular);
    // The command in use, as a quiet caption.
    const cmd = if (s.status == .signed_in) auth.statusCommand(prov) else auth.loginCommand(prov);
    const verb: []const u8 = if (s.status == .signed_in) "Checked with" else "Sign in runs";
    draw.textMid(std.fmt.bufPrint(&nb, "{s} {s}", .{ verb, cmd }) catch "", pad + 20, y0 + 50, iw - 20, look.font.caption, p.tertiary, .regular);
    const kind: draw.ButtonKind = .primary;
    draw.button(rect(id_signin), signinLabel(), look.font.label, look.radius.control, kind, hot == id_signin, p);
    draw.button(rect(id_check), "Check again", look.font.label, look.radius.control, .normal, hot == id_check, p);
    // Close: words only, a faint fill under the pointer.
    const cr = rect(id_close);
    if (hot == id_close) draw.fillRound(cr, look.radius.control, p.surface_hover, 0.8);
    draw.textMid("Close", cr.x + btn_pad, cr.y + cr.h / 2, cr.w, look.font.label, p.secondary, .medium);
    pk.ring(&stops(), at);
}

fn dotColor(s: auth.Status) @import("theme.zig").Color {
    const p = wnd.palette;
    return switch (s) {
        .signed_in => p.success,
        .signed_out => p.tertiary,
        else => p.warning,
    };
}

fn statusWord(s: *const manager.AuthState) []const u8 {
    return switch (s.status) {
        .signed_in => "Signed in",
        .signed_out => "Signed out",
        .checking => "Checking\u{2026}",
        .unknown => "Unknown",
    };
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
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) {
        if (win) |w| overlay.closePopover(w.ns);
        return;
    }
    switch (pk.key(ev, &stops(), &at)) {
        .press => click(at),
        else => refresh(),
    }
}

/// The buttons from the left, for the keyboard and VoiceOver.
fn stops() [3]pk.Stop {
    return .{
        .{ .id = id_signin, .label = signinLabel(), .rect = rect(id_signin) },
        .{ .id = id_check, .label = "Check again", .rect = rect(id_check) },
        .{ .id = id_close, .label = "Close", .rect = rect(id_close) },
    };
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = manager.authOf(prov);
    var b: [240]u8 = undefined;
    return u.strn(std.fmt.bufPrint(&b, "{s} account, {s} {s}", .{ state.nameOf(prov), statusWord(s), if (s.status == .signed_in) s.accountText() else "" }) catch "Account").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    return pk.children(self, "account:", &stops());
}

fn axPressed(rest: []const u8) void {
    click(pk.idOf(rest));
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    at = pk.none;
    click(hitAt(pointOf(self, ev)));
}

fn click(id: i32) void {
    const w = win orelse return;
    switch (id) {
        id_close => overlay.closePopover(w.ns),
        id_signin => {
            const p = prov;
            overlay.closePopover(w.ns);
            manager.openLoginTab(w, p);
        },
        id_check => {
            manager.authRefresh(prov, true);
            refresh();
        },
        else => {},
    }
}

pub fn providerLabel(p: manager.Provider) []const u8 {
    return control.providerName(p);
}
