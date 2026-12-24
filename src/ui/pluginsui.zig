//! Settings > Plugins: the claude-multi card. Before it is installed the page says what it is for and offers one button;
//! afterwards it lists the logins with their limits, the three switches and the program itself. The rules for installing are
//! model/plugins.zig, the flows ui/multiui.zig. Nothing here starts a process or reads a token: the file checks are a few
//! `access` calls and one marker read, made when the page is built.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const overlay = @import("overlay.zig");
const S = @import("settings.zig");
const setpages = @import("setpages.zig");
const tiles = @import("tiles.zig");
const model = @import("../model/settings.zig");
const plugins = @import("../model/plugins.zig");
const multiui = @import("multiui.zig");
const multi = @import("../agent/multi.zig");
const agents = @import("../agent/manager.zig");
const acctswitch = @import("../agent/acctswitch.zig");
const runtime = @import("../ghostty/runtime.zig");
const fsutil = @import("../agent/fsutil.zig");
const L = look.settings;

pub fn build(f: *S.Flow) void {
    const c = &runtime.settings;
    // Hiding is a line in the config file; the page then says how to get the card back.
    if (plugins.isHidden(c.plugins_hidden, !c.claude_multi_card, "claude-multi"))
        return f.note("claude-multi is hidden by plugins-hidden or claude-multi-card in the config file. Remove that line to show it here.");
    var pb: [400]u8 = undefined;
    const path = multiui.foundPath(&pb);
    const state = plugins.stateOf(.{ .bundled = multiui.bundledAvailable(), .found = path != null });
    S.noteKey("claude-multi", f.y);
    switch (state) {
        .installed => installed(f, path.?),
        .built_in_not_installed => offer(f, true),
        .not_included => offer(f, false),
    }
}

fn head(c: *S.Card) S.Row {
    const r = c.row(64);
    S.add(c.view, tile(.{ .x = 14, .y = 14, .w = 36, .h = 36 }));
    return r;
}

/// Not installed: what it is, what it brings, and one button.
fn offer(f: *S.Flow, bundled: bool) void {
    var c = f.card();
    var r = head(&c);
    if (bundled) r.button("Install claude-multi", "Install\u{2026}", .primary, null, cbInstall) else {
        r.button("Check for claude-multi again", "Check again", .normal, null, cbCheckAgain);
        r.button("Open the folder for claude-multi", "Open folder", .normal, null, cbFolder);
    }
    r.textAt(62, "claude-multi", if (!bundled) "Not included in this build" else if (multiui.failed) "Could not install. Nothing was changed." else "Use more than one Claude login, side by side");
    c.end();
    f.title("After you install it");
    c = f.card();
    for ([_][2][]const u8{
        .{ "Start a Claude tab on any login", "Each login has its own limits" },
        .{ "Move a chat to another login", "For example when one reaches its limit" },
        .{ "See every login\u{2019}s usage in one place", "And which login each tab uses" },
    }) |t| {
        r = c.row(L.note_row_h);
        r.text(t[0], t[1]);
    }
    c.end();
    var sb: [24]u8 = undefined;
    var nb: [160]u8 = undefined;
    if (bundled) f.note(std.fmt.bufPrint(&nb, "Comes with MeowTerm ({s}). Nothing is copied until you confirm.", .{multiui.sizeText(&sb)}) catch "") else f.note("Put the program in ~/.local/bin, /opt/homebrew/bin or /usr/local/bin, then press Check again.");
}

fn installed(f: *S.Flow, path: []const u8) void {
    const on = runtime.settings.claude_multi;
    const list = agents.multiAccounts();
    const n = @min(list.len, multi.max_accounts);
    var c = f.card();
    var r = head(&c);
    const it = model.indexOf("claude-multi").?;
    S.control(&r, it, model.items[it], "Use claude-multi");
    var nb: [80]u8 = undefined;
    r.textAt(62, "claude-multi", if (on) std.fmt.bufPrint(&nb, "On \u{b7} {d} login{s}", .{ n + 1, if (n == 0) "" else "s" }) catch "On" else "Off. Your logins stay on this Mac");
    c.end();
    if (on) logins(f, list[0..n]);
    f.title("Show");
    c = f.card();
    c.keys(&.{ "account-chip", "borrowed-badge", "account-move" });
    c.end();
    if (S.advanced(f, .plugins)) {
        c = f.card();
        c.keys(&.{ "new-claude-as", "account-rings-all", "account-everywhere" });
        c.end();
    }
    f.title("Program");
    c = f.card();
    r = c.row(L.note_row_h);
    const ours = multiui.copyRemovable();
    if (ours) r.button("Remove the claude-multi program", "Remove\u{2026}", .danger, null, cbRemoveProgram);
    const old = ours and multiui.updateWaits();
    if (old) r.button("Update claude-multi", "Update", .primary, null, cbUpdate);
    var tb: [400]u8 = undefined;
    r.text(setpages.tilde(&tb, path), if (multiui.failed) "Could not update. Nothing was changed." else if (old) "This MeowTerm comes with another version" else if (ours) "Removing it keeps your logins and their chats" else "MeowTerm did not put it here, so it leaves it alone");
    c.end();
}

// Logins

var names: [multi.max_accounts][24]u8 = undefined;
var name_len: [multi.max_accounts]u8 = @splat(0);
var card_view: ?objc.Object = null;
var more_rect: [multi.max_accounts]u.Rect = undefined;

fn ctxOf(i: usize) ?*anyopaque {
    return @ptrFromInt(i + 1);
}

fn nameOf(ctx: ?*anyopaque) []const u8 {
    const i = @intFromPtr(ctx.?) - 1;
    return names[i][0..name_len[i]];
}

fn logins(f: *S.Flow, list: []const multi.Account) void {
    f.title("Claude logins");
    var c = f.card();
    card_view = c.view;
    ownLogin(&c);
    for (list, 0..) |*a, i| {
        const nm = a.nameText();
        @memcpy(names[i][0..nm.len], nm);
        name_len[i] = @intCast(nm.len);
        const slot = agents.loginOfDir(a.dirText());
        const waiting = multiui.waitingFor(nm);
        const out = slot != 0 and agents.authOfSlot(.{ .p = .claude, .a = slot }).status == .signed_out;
        var bb: [80]u8 = undefined;
        var r = c.row(L.login_row_h);
        r.put(moreButton(&r, i, std.fmt.bufPrint(&bb, "More for {s}", .{nm}) catch "More"));
        if (waiting) r.button(std.fmt.bufPrint(&bb, "Show the sign-in tab of {s}", .{nm}) catch "", "Show tab", .normal, ctxOf(i), cbShowTab) else if (out) r.button(std.fmt.bufPrint(&bb, "Sign in to {s}", .{nm}) catch "", "Sign in", .primary, ctxOf(i), cbSignIn) else r.button(std.fmt.bufPrint(&bb, "Open a tab as {s}", .{nm}) catch "", "Open tab", .normal, ctxOf(i), cbOpen);
        if (slot != 0 and !waiting and !out) usage(&r, slot);
        // claude-multi knows the address only after its own check; the sign-in state often has it earlier.
        var mb: [120]u8 = undefined;
        const seen = if (slot == 0) "" else agents.authOfSlot(.{ .p = .claude, .a = slot }).accountText();
        const note = if (waiting) "Waiting for you to sign in, in its tab" else if (out) "Signed out" else if (a.emailText().len > 0) a.emailText() else if (seen.len > 0) multi.maskEmail(&mb, seen) else "";
        loginText(&r, nm, note, slot != 0 and agents.loginBorrowed(slot) and runtime.settings.borrowed_badge);
    }
    // A login that is being added: claude-multi lists it once its folder exists.
    var k: usize = 0;
    while (multiui.waitingNew(k)) |nm| : (k += 1) {
        var r = c.row(L.login_row_h);
        r.button("Show the sign-in tab", "Show tab", .normal, ctxOf(k), cbShowNew);
        loginText(&r, nm, "Waiting for you to sign in, in its tab", false);
    }
    var r = c.row(L.row_h);
    r.button("", "Add a login\u{2026}", .normal, null, cbAdd);
    r.text(if (list.len == 0 and k == 0) "Add your second login" else "Another login", "");
    c.end();
}

fn ownLogin(c: *S.Card) void {
    const auth = agents.authOf(.claude);
    var r = c.row(L.login_row_h);
    const out = auth.status == .signed_out;
    if (out) r.button("Sign in to My login", "Sign in", .primary, null, cbOwnSignIn) else r.button("Open a tab as My login", "Open tab", .normal, null, cbOwnTab);
    if (!out) usage(&r, 0);
    var mb: [120]u8 = undefined;
    loginText(&r, acctswitch.own_login, if (out) "Signed out" else if (auth.accountText().len > 0) multi.maskEmail(&mb, auth.accountText()) else "The login Claude uses by itself", false);
}

fn loginText(r: *S.Row, name: []const u8, note: []const u8, borrowed: bool) void {
    S.add(r.card.view, tile(.{ .x = 12, .y = r.y + (r.h - 28) / 2, .w = 28, .h = 28 }));
    r.textAt(52, name, note);
    if (!borrowed) return;
    const x = 52 + draw.textWidth(name, look.font.body, .regular) + 8;
    const text = "borrowed";
    const w = @ceil(draw.textWidth(text, look.font.caption, .medium)) + 14;
    if (x + w > r.right) return;
    const v = S.flipView(.{ .x = x, .y = r.y + r.h / 2 - @as(f64, if (note.len > 0) 18 else 9), .w = w, .h = 17 });
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{S.cgColor(wnd.palette.warning, 0.14)});
    layer.msgSend(void, "setCornerRadius:", .{@as(f64, 8)});
    v.msgSend(void, "setToolTip:", .{u.str("Someone else\u{2019}s login. No artifacts and no claude.ai connectors.").value});
    const t = S.label(v, text, 0, 1, w, look.font.caption, look.weight.medium, wnd.palette.warning);
    t.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // centre
    S.add(r.card.view, v);
}

/// Two lines, "5 h" and "Week", each with its bar and percent. A narrow window has no room for them.
fn usage(r: *S.Row, slot: u8) void {
    if (S.isNarrow()) return;
    const reading = agents.meterOfSlot(.{ .p = .claude, .a = slot }).reading orelse return;
    const pal = wnd.palette;
    const box = r.place(34 + L.usage_w + 8 + 34, r.h);
    r.right -= 6;
    for (reading.list()[0..@min(2, reading.n)], 0..) |*w, i| {
        const cy = r.y + r.h / 2 + (if (reading.n == 1) 0 else @as(f64, if (i == 0) -9 else 9));
        const pct = std.math.clamp(w.used, 0, 100);
        _ = S.label(r.card.view, if (i == 0) "5 h" else "Week", box.x, cy - 8, 34, look.font.caption, look.weight.regular, pal.secondary);
        bar(r.card.view, .{ .x = box.x + 34, .y = cy - 2, .w = L.usage_w, .h = 4 }, pal.text, 0.12);
        if (pct > 0) bar(r.card.view, .{ .x = box.x + 34, .y = cy - 2, .w = @max(4, L.usage_w * pct / 100), .h = 4 }, if (pct >= 85) pal.danger else pal.accent, 1);
        var b: [16]u8 = undefined;
        S.alignRight(S.label(r.card.view, std.fmt.bufPrint(&b, "{d:.0}%", .{w.used}) catch "", box.x + 34 + L.usage_w + 4, cy - 8, 38, look.font.caption, look.weight.regular, pal.secondary));
    }
}

fn bar(parent: objc.Object, r: u.Rect, c: @import("theme.zig").Color, a: f64) void {
    const v = S.flipView(r);
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBackgroundColor:", .{S.cgColor(c, a)});
    layer.msgSend(void, "setCornerRadius:", .{r.h / 2});
    S.add(parent, v);
}

fn moreButton(r: *S.Row, i: usize, name: []const u8) objc.Object {
    more_rect[i] = r.place(34, L.button_h);
    return setctl.button(more_rect[i], name, "\u{22ef}", .normal, ctxOf(i), cbMore);
}

var tile_class: ?objc.Class = null;

fn tileDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    tiles.agent(.claude, b.w / 2, b.h / 2, b.w, true);
}

fn tileFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn tile(r: u.Rect) objc.Object {
    if (tile_class == null) tile_class = u.defineClass("NSView", "MTPluginTile", null, .{ .{ "isFlipped", tileFlipped }, .{ "drawRect:", tileDraw } }, null);
    return tile_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{r}).msgSend(objc.Object, "autorelease", .{});
}

// Actions

fn cbInstall(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.install(S.windowObj() orelse return);
}

fn cbUpdate(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.update();
}

fn cbRemoveProgram(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.removeCopy(S.windowObj() orelse return);
}

fn cbCheckAgain(_: ?*anyopaque, _: f64, _: bool) void {
    agents.rediscoverLogins(true);
    S.queueRebuild();
}

fn cbFolder(_: ?*anyopaque, _: f64, _: bool) void {
    var b: [700]u8 = undefined;
    const p = fsutil.pathZ(&b, "{s}/.local/bin", .{fsutil.home()}) orelse return;
    setpages.openFolder(if (fsutil.exists(p)) p else fsutil.home());
}

fn cbAdd(_: ?*anyopaque, _: f64, _: bool) void {
    multiui.add(S.windowObj() orelse return);
}

fn cbOpen(ctx: ?*anyopaque, _: f64, _: bool) void {
    multiui.open(nameOf(ctx), false);
}

fn cbSignIn(ctx: ?*anyopaque, _: f64, _: bool) void {
    multiui.open(nameOf(ctx), true);
}

fn cbShowTab(ctx: ?*anyopaque, _: f64, _: bool) void {
    multiui.showWaiting(nameOf(ctx));
}

fn cbShowNew(ctx: ?*anyopaque, _: f64, _: bool) void {
    multiui.showWaiting(multiui.waitingNew(@intFromPtr(ctx.?) - 1) orelse return);
}

fn cbMore(ctx: ?*anyopaque, _: f64, _: bool) void {
    multiui.rowMenu(S.windowObj() orelse return, card_view orelse return, more_rect[@intFromPtr(ctx.?) - 1], nameOf(ctx));
}

fn cbOwnSignIn(_: ?*anyopaque, _: f64, _: bool) void {
    setpages.action("account-claude");
}

fn cbOwnTab(_: ?*anyopaque, _: f64, _: bool) void {
    const w = setpages.terminal("the tab") orelse return;
    _ = agents.startInNewTab(w, .claude, w.model.activeCwd(w.model.active), null) catch return;
    w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
}
