//! The settings pages that hold more than plain rows: Agents, Phone remote, Notifications, Shortcuts, Permissions &
//! system and About. Each page function fills a `Flow` (ui/settings.zig) from the top; the window builds one page at a
//! time and calls `pageGone` before it goes, so nothing here may keep a view longer than that.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const model = @import("../model/settings.zig");
const zoom_model = @import("../model/zoom.zig");
const health = @import("../model/health.zig");
const snippets = @import("../model/snippets.zig");
const update = @import("../model/update.zig");
const paths = @import("../app/paths.zig");
const keys = @import("keys.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const notify = @import("../app/notify.zig");
const runtime = @import("../ghostty/runtime.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const tiles = @import("tiles.zig");
const updater = @import("../app/updater.zig");
const resources = @import("../app/resources.zig");
const fsutil = @import("../agent/fsutil.zig");
const applog = @import("../app/log.zig");
const trustfile = @import("../agent/trustfile.zig");
const trustflow = @import("trustflow.zig");
const perms = @import("../app/perms.zig");
const remote = @import("../ipc/remote.zig");
const S = @import("settings.zig");
const Flow = S.Flow;
const L = look.settings;
const gpa = std.heap.c_allocator;

/// The page's views are about to go.
pub fn pageGone() void {
    mem_label = null;
    app_label = null;
    key_field = null;
    key_rows = null;
}

pub fn openUrl(s: []const u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.strn(s).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

pub fn openFolder(path: []const u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(path).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

fn idx(ctx: ?*anyopaque) usize {
    return @intFromPtr(ctx.?) - 1;
}

fn ctxOf(i: usize) ?*anyopaque {
    return @ptrFromInt(i + 1);
}

/// A terminal window for a card that opens in one; says so when there is none.
pub fn terminal(what: []const u8) ?*wnd.Win {
    if (wnd.current()) |w| return w;
    if (S.windowObj()) |ns| {
        var b: [120]u8 = undefined;
        overlay.alert(ns, "No terminal window", std.fmt.bufPrint(&b, "Open a terminal window first; {s} opens in it.", .{what}) catch "Open a terminal window first.");
    }
    return null;
}

/// The buttons of the settings table.
pub fn action(key: []const u8) void {
    const eql = std.mem.eql;
    if (eql(u8, key, "open-log-folder")) {
        var b: [600]u8 = undefined;
        if (applog.folder(&b)) |dir| openFolder(dir);
    } else if (eql(u8, key, "remote-show-code")) {
        if (terminal("the pairing card")) |w| @import("remoteui.zig").showPairing(w);
    } else if (eql(u8, key, "remote-setup")) {
        if (terminal("the setup card")) |w| @import("remoteui.zig").show(w);
    } else if (eql(u8, key, "remote-kill")) {
        const ns = S.windowObj() orelse return;
        overlay.confirm(ns, "Disconnect every phone?", "Every paired phone is forgotten and the phone remote is turned off. To use a phone again, pair it again.", "Disconnect all", true, null, killYes, null);
    } else if (eql(u8, key, "remote-open-audit")) {
        var sb: [500]u8 = undefined;
        if (paths.supportDir(&sb)) |dir| openFolder(dir);
    } else if (std.mem.startsWith(u8, key, "skill-")) {
        if (terminal("the question")) |w| @import("skillui.zig").start(w, if (eql(u8, key, "skill-claude")) .claude else .kiro);
    } else if (std.mem.startsWith(u8, key, "account-")) {
        if (terminal("the account card")) |w| @import("accountui.zig").show(w, providerOf(key));
    }
}

fn killYes(_: ?*anyopaque) void {
    remote.killSwitch();
    S.queueRebuild();
}

fn providerOf(key: []const u8) agents.Provider {
    if (std.mem.endsWith(u8, key, "codex")) return .codex;
    return if (std.mem.endsWith(u8, key, "kiro")) .kiro else .claude;
}

/// The text at the right of a read-only row.
pub fn infoText(key: []const u8, buf: []u8) []const u8 {
    if (!std.mem.eql(u8, key, "remote-status")) return "";
    const sn = remote.snapshot();
    if (!sn.enabled) return "Off: nothing listens";
    if (sn.bind_failed) return sn.bind_error;
    return std.fmt.bufPrint(buf, "Listens on this Mac, port {d}", .{sn.port}) catch "On";
}

// Agents

const order = [_]agents.Provider{ .claude, .kiro, .codex };
var agent_open = [3]bool{ false, false, false };

pub fn openAgent(p: agents.Provider) void {
    agent_open[@backingInt(p)] = true;
}

/// Opens what hides the row of `key`, before its page is built.
pub fn reveal(key: []const u8) void {
    const i = model.indexOf(key) orelse return;
    const it = model.items[i];
    if (it.page == .agents and it.hand) openAgent(if (std.mem.indexOf(u8, key, "codex") != null) .codex else if (std.mem.indexOf(u8, key, "kiro") != null) .kiro else .claude);
    if (it.page == .shortcuts) key_query_len = 0;
}

fn tileOf(p: agents.Provider) tiles.Kind {
    return switch (p) {
        .claude => .claude,
        .kiro => .kiro,
        .codex => .codex,
    };
}

fn nameOf(p: agents.Provider) []const u8 {
    return switch (p) {
        .claude => "Claude",
        .kiro => "Kiro",
        .codex => "Codex",
    };
}

fn choice(comptime key: []const u8, comptime p: agents.Provider) []const u8 {
    const k = "agent-" ++ @tagName(p) ++ "-" ++ key;
    const Keep = struct {
        var b: [96]u8 = undefined;
    };
    const v = model.valueOf(&runtime.settings, k, &Keep.b);
    if (v.len == 0) return "";
    const it = model.items[model.indexOf(k).?];
    if (it.kind != .popup) return v;
    const i = model.popupIndex(it.kind.popup.values, v);
    return if (std.mem.eql(u8, it.kind.popup.labels[i], "Default")) "" else it.kind.popup.labels[i];
}

const AgentState = enum { off, missing, signed_out, ready, checking };

fn agentState(p: agents.Provider) AgentState {
    if (!agents.enabled(p)) return .off;
    if (!agents.installed(p)) return .missing;
    agents.authRefresh(p, false);
    return switch (agents.authOf(p).status) {
        .signed_in, .unknown => .ready,
        .signed_out => .signed_out,
        .checking => .checking,
    };
}

/// "Signed in · opus · Auto": what an agent starts with, on one line.
fn agentLine(p: agents.Provider, buf: []u8) []const u8 {
    const first: []const u8 = switch (agentState(p)) {
        .off => return "Off. Its button, chats and usage are hidden",
        .missing => return "Not found in PATH",
        .signed_out => "Signed out",
        .checking => "Checking the sign-in\u{2026}",
        .ready => if (agents.authOf(p).status == .signed_in) "Signed in" else "Installed",
    };
    const m = switch (p) {
        .claude => choice("model", .claude),
        .kiro => choice("model", .kiro),
        .codex => choice("model", .codex),
    };
    const mode = switch (p) {
        .claude => choice("mode", .claude),
        .kiro => choice("mode", .kiro),
        .codex => "",
    };
    return std.fmt.bufPrint(buf, "{s}{s}{s}{s}{s}", .{ first, if (m.len > 0) " \u{b7} " else "", m, if (mode.len > 0) " \u{b7} " else "", mode }) catch first;
}

fn agentPaint(ctx: ?*anyopaque, r: u.Rect, s: setctl.State) void {
    const p = order[idx(ctx)];
    const pal = wnd.palette;
    if (s.hot) draw.fillRound(r, L.card_radius - 2, pal.surface_hover, 1);
    const cy = r.y + r.h / 2;
    const on = agents.enabled(p);
    draw.saveState();
    if (!on) draw.setAlpha(0.5);
    tiles.agent(tileOf(p), r.x + 9 + 13, cy, 26, true);
    draw.restoreState();
    draw.textMid(nameOf(p), r.x + 48, cy - 9, 200, look.font.body, pal.text, .medium);
    var b: [200]u8 = undefined;
    draw.textMid(agentLine(p, &b), r.x + 48, cy + 9, r.w - 220, look.font.caption, pal.secondary, .regular);
    draw.symbolAt(if (s.on) "chevron.down" else "chevron.right", r.x + r.w - 14, cy, 11, look.weight.semibold, pal.secondary, 1);
}

fn cbAgent(ctx: ?*anyopaque, _: f64, _: bool) void {
    const i = @backingInt(order[idx(ctx)]);
    agent_open[i] = !agent_open[i];
    S.queueRebuild();
}

fn cbHowTo(ctx: ?*anyopaque, _: f64, _: bool) void {
    openUrl(switch (order[idx(ctx)]) {
        .claude => "https://code.claude.com/docs/en/setup",
        .kiro => "https://kiro.dev/docs/cli/installation/",
        .codex => "https://developers.openai.com/codex/cli",
    });
}

pub fn agentsPage(f: *Flow) void {
    const pal = wnd.palette;
    f.title("On this Mac");
    var c = f.card();
    for (order, 0..) |p, i| {
        const open = agent_open[@backingInt(p)];
        const y = c.h;
        var r = c.row(L.agent_row_h);
        var lb: [200]u8 = undefined;
        r.put(setctl.custom(.{ .x = 3, .y = y + 3, .w = c.w - 6, .h = L.agent_row_h - 6 }, nameOf(p), agentLine(p, &lb), .row, open, L.card_radius - 2, agentPaint, ctxOf(i), cbAgent));
        r.right -= 24;
        switch (agentState(p)) {
            .ready => r.tag("Ready", pal.success),
            .signed_out => r.tag("Signed out", pal.warning),
            .off => r.tag("Off", pal.secondary),
            .checking => {},
            .missing => {
                var nb: [48]u8 = undefined;
                r.button(std.fmt.bufPrint(&nb, "How to install {s}", .{nameOf(p)}) catch "", "How to install", .normal, ctxOf(i), cbHowTo);
            },
        }
        S.noteKey(switch (p) {
            .claude => "info-claude",
            .kiro => "info-kiro",
            .codex => "info-codex",
        }, f.y + y);
        if (!open) continue;
        const list: []const []const u8 = switch (p) {
            .claude => &.{"agent-enabled-claude"},
            .kiro => &.{ "agent-enabled-kiro", "agent-kiro-model", "agent-kiro-mode", "agent-kiro-effort" },
            .codex => &.{ "agent-enabled-codex", "agent-codex-model" },
        };
        var hb: [128]u8 = undefined;
        for (list, 0..) |k, n| {
            const ii = model.indexOf(k).?;
            // Inside the agent's own rows its name would only repeat.
            const t = model.items[ii].title;
            const head = std.fmt.bufPrint(&lb, "{s} ", .{nameOf(p)}) catch "";
            if (std.mem.startsWith(u8, t, head) and n > 0) {
                var tb: [40]u8 = undefined;
                const rest = t[head.len..];
                const alone = std.fmt.bufPrint(&tb, "{c}{s}", .{ std.ascii.toUpper(rest[0]), rest[1..] }) catch rest;
                c.itemAs(ii, alone, model.items[ii].note);
            } else c.item(ii);
            if (n == 0) c.itemAs(model.indexOf(switch (p) {
                .claude => "account-claude",
                .kiro => "account-kiro",
                .codex => "account-codex",
            }).?, "Account", healthLine(p, &hb));
        }
    }
    c.end();
    S.cards(f, .agents, false);
    f.title("More than one login");
    c = f.card();
    var r = c.row(L.note_row_h);
    r.button("", "Open Plugins", .normal, null, cbOpenPlugins);
    r.text("Use several Claude logins", "With the claude-multi plugin");
    foundLogins(&c);
    c.end();
    if (!S.advanced(f, .agents)) return;
    S.cards(f, .agents, true);
    historyData(f);
    snippetsCard(f);
    trustedCard(f);
}

fn cbOpenPlugins(_: ?*anyopaque, _: f64, _: bool) void {
    S.show(.plugins);
}

/// How an agent's chats are found and when the newest one changed.
fn healthLine(p: agents.Provider, buf: []u8) []const u8 {
    var db: [700]u8 = undefined;
    var xb: [700]u8 = undefined;
    const dir = switch (p) {
        .claude => if (fsutil.claudeDir(&db)) |d| fsutil.pathZ(&xb, "{s}/projects", .{d}) else null,
        .kiro => fsutil.pathZ(&xb, "{s}/.kiro/sessions", .{fsutil.home()}),
        .codex => if (fsutil.codexDir(&db)) |d| fsutil.pathZ(&xb, "{s}/sessions", .{d}) else null,
    };
    var last: i64 = 0;
    for (agents.sessions()) |sm| if (sm.provider == p and sm.updated > last) {
        last = sm.updated;
    };
    const t = health.line(buf, .{ .installed = agents.installed(p), .readable = if (dir) |d| fsutil.exists(d) else false, .last_signal = last }, fsutil.now());
    if (t.len > 0) buf[0] = std.ascii.toUpper(t[0]);
    return if (t.len > 0) buf[0..t.len] else t;
}

/// Claude logins found without claude-multi (a shell function, the folders setting). Nothing to click: they only show.
fn foundLogins(c: *S.Card) void {
    const cfg = &runtime.settings;
    if (cfg.claude_multi and agents.multiBin() != null) return;
    if (!cfg.account_everywhere or !cfg.agent_enabled_claude) return;
    var a: u8 = 1;
    while (a <= agents.loginCount()) : (a += 1) {
        const l = agents.loginInfo(a) orelse continue;
        var r = c.row(L.note_row_h);
        switch (agents.authOfSlot(.{ .p = .claude, .a = a }).status) {
            .signed_in => r.tag("Signed in", wnd.palette.success),
            .signed_out => r.tag("Signed out", wnd.palette.warning),
            else => {},
        }
        var pb: [300]u8 = undefined;
        r.text(l.nameText(), tilde(&pb, l.dirText()));
    }
}

/// A path under the home folder as ~.
pub fn tilde(buf: []u8, path: []const u8) []const u8 {
    const home = fsutil.home();
    if (home.len > 1 and std.mem.startsWith(u8, path, home) and (path.len == home.len or path[home.len] == '/'))
        return std.fmt.bufPrint(buf, "~{s}", .{path[home.len..]}) catch path;
    return path;
}

fn historyData(f: *Flow) void {
    f.title("History data");
    var c = f.card();
    var r = c.row(L.note_row_h);
    r.button("", "Import\u{2026}", .normal, null, cbImport);
    r.text("Import previous history", "Stars, names, archive and delete lists of the earlier app. Its files stay as they are");
    c.end();
}

fn cbImport(_: ?*anyopaque, _: f64, _: bool) void {
    var buf: [256]u8 = undefined;
    const msg = agents.importKoreHistory(&buf);
    if (S.windowObj()) |ns| overlay.alert(ns, "Import previous history", msg);
}

fn snippetsCard(f: *Flow) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var pb: [600]u8 = undefined;
    const list: []snippets.Snippet = if (paths.snippetsFile(&pb)) |p| (if (paths.readAll(a, p)) |bytes| snippets.parse(a, bytes) else &.{}) else &.{};
    var nb: [320]u8 = undefined;
    var n: usize = 0;
    for (list) |sn| {
        const t = std.fmt.bufPrint(nb[n..], "{s}{s}", .{ if (n > 0) ", " else "", sn.name }) catch break;
        n += t.len;
    }
    f.title("Prompt snippets");
    var c = f.card();
    var r = c.row(L.note_row_h);
    r.button("Open the snippets file", "Open file", .normal, null, cbSnippets);
    r.text("~/.config/meowterm/snippets.toml", if (n == 0) "No snippets yet" else nb[0..n]);
    c.end();
}

fn cbSnippets(_: ?*anyopaque, _: f64, _: bool) void {
    if (terminal("the file")) |w| @import("agentbar.zig").openSnippetsFile(w);
}

// Trusted folders: the folders the user added, with what Claude's config says about each. Nothing is listed or trusted
// by itself; Add folder asks first, and Claude's own file changes only through "Trust in Claude" and its question.

const trusted_max = 24;
var trusted_rows: [trusted_max][1100]u8 = undefined;
var trusted_len: [trusted_max]usize = @splat(0);

fn trustedCard(f: *Flow) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const list = trustfile.list(arena.allocator());
    f.title("Trusted folders");
    var c = f.card();
    var head = c.row(L.note_row_h);
    head.button("Add a trusted folder", "Add folder\u{2026}", .normal, null, cbTrustAdd);
    head.text("Folders you trust", "Agents start in them without a question. The home folder is refused");
    for (list[0..@min(list.len, trusted_max)], 0..) |folder, i| {
        const len = @min(folder.len, trusted_rows[i].len);
        @memcpy(trusted_rows[i][0..len], folder[0..len]);
        trusted_len[i] = len;
        const st = trustfile.claudeStatus(folder);
        var r = c.row(L.note_row_h);
        var nb: [400]u8 = undefined;
        var pb: [300]u8 = undefined;
        const short = tilde(&pb, folder);
        r.button(std.fmt.bufPrint(&nb, "Remove {s}", .{short}) catch "", "Remove", .normal, ctxOf(i), cbTrustRemove);
        if (st == .not_trusted) r.button(std.fmt.bufPrint(&nb, "Trust {s} in Claude", .{short}) catch "", "Trust in Claude", .normal, ctxOf(i), cbTrustClaude);
        r.text(short, switch (st) {
            .trusted => "Trusted in Claude and Kiro",
            .trusted_by_parent => "Trusted in Kiro, and in Claude through a folder above",
            .not_trusted => "Trusted in Kiro, not in Claude",
            .unknown => "Trusted in Kiro. Claude’s file could not be read",
        });
    }
    c.end();
}

fn cbTrustAdd(_: ?*anyopaque, _: f64, _: bool) void {
    trustflow.addFolder(S.windowObj() orelse return, S.queueRebuild);
}

fn cbTrustRemove(ctx: ?*anyopaque, _: f64, _: bool) void {
    trustflow.remove(trusted_rows[idx(ctx)][0..trusted_len[idx(ctx)]]);
    S.queueRebuild();
}

fn cbTrustClaude(ctx: ?*anyopaque, _: f64, _: bool) void {
    trustflow.trustFolder(S.windowObj() orelse return, .claude, trusted_rows[idx(ctx)][0..trusted_len[idx(ctx)]], S.queueRebuild);
}

// Phone remote

const step_titles = [5][]const u8{ "install Tailscale and sign in on this Mac", "link MeowTerm to your private network", "install Tailscale on your phone", "scan the pairing code", "open MeowTerm on the phone" };

pub fn phonePage(f: *Flow) void {
    const sn = remote.snapshot();
    var done: usize = 0;
    var first: ?usize = null;
    for (sn.steps, 0..) |s, i| {
        if (s == .done) done += 1 else if (first == null) first = i;
    }
    var tb: [80]u8 = undefined;
    var nb: [120]u8 = undefined;
    var c = f.card();
    S.noteKey("remote-setup", f.y);
    S.noteKey("remote-status", f.y);
    var r = c.row(L.login_row_h);
    r.button(if (sn.enabled) "" else "Set up the phone remote", if (first == null) "Open setup" else if (sn.enabled) "Continue setup" else "Set up", if (first == null) .normal else .primary, null, cbSetup);
    if (sn.bind_failed) r.text("Not running", sn.bind_error) else if (!sn.enabled) r.text("Off", "Nothing listens on this Mac") else if (first) |i|
        r.text(std.fmt.bufPrint(&tb, "Not ready: {d} of 5 steps done", .{done}) catch "Not ready", std.fmt.bufPrint(&nb, "Next: {s}", .{step_titles[i]}) catch "")
    else
        r.text("Ready", std.fmt.bufPrint(&nb, "{d} phone{s} connected now", .{ sn.connected, if (sn.connected == 1) "" else "s" }) catch "");
    c.end();
    S.cards(f, .phone, false);
    pairedPhones(f);
    if (S.advanced(f, .phone)) S.cards(f, .phone, true);
}

fn cbSetup(_: ?*anyopaque, _: f64, _: bool) void {
    action("remote-setup");
}

const phone_max = 8;
var phone_ids: [phone_max][8]u8 = undefined;

fn pairedPhones(f: *Flow) void {
    var dv: [phone_max]remote.DeviceView = undefined;
    const n = remote.deviceList(&dv);
    f.title("Paired phones");
    var c = f.card();
    if (n == 0) {
        var r = c.row(L.note_row_h);
        r.text("None yet", "A phone appears here once paired");
    }
    for (dv[0..n], 0..) |d, i| {
        phone_ids[i] = d.id;
        const name = d.name[0..d.name_len];
        var nb: [120]u8 = undefined;
        var ab: [24]u8 = undefined;
        var r = c.row(L.note_row_h);
        r.button(std.fmt.bufPrint(&nb, "Forget {s}", .{name}) catch "", "Forget", .danger, ctxOf(i), cbForgetPhone);
        r.put(setctl.segmented(r.place(setctl.segmentedWidth(&.{ "Can watch", "Can type" }), setctl.seg_h), std.fmt.bufPrint(&nb, "What {s} can do", .{name}) catch "Phone", &.{ "Can watch", "Can type" }, @intFromBool(d.input), ctxOf(i), cbPhoneInput));
        r.text(name, if (d.connected) "Connected now" else std.fmt.bufPrint(&nb, "Last seen {s}", .{ago(&ab, fsutil.now() - d.last_seen)}) catch "");
    }
    c.end();
}

fn ago(buf: []u8, secs: i64) []const u8 {
    const m = @divTrunc(@max(secs, 0), 60);
    if (m < 60) return std.fmt.bufPrint(buf, "{d} min ago", .{m}) catch "";
    if (m < 24 * 60) return std.fmt.bufPrint(buf, "{d} h ago", .{@divTrunc(m, 60)}) catch "";
    return std.fmt.bufPrint(buf, "{d} days ago", .{@divTrunc(m, 24 * 60)}) catch "";
}

fn cbForgetPhone(ctx: ?*anyopaque, _: f64, _: bool) void {
    remote.revokeDevice(&phone_ids[idx(ctx)]);
    S.queueRebuild();
}

fn cbPhoneInput(ctx: ?*anyopaque, v: f64, _: bool) void {
    remote.setDeviceInput(&phone_ids[idx(ctx)], v > 0.5);
    S.queueRebuild();
}

// Notifications: one table, an event by card, Dock and sound

const Event = struct { title: []const u8, card: []const u8, dock: []const u8, sound: []const u8 };
const events = [_]Event{
    .{ .title = "An agent needs you", .card = "toasts", .dock = "notify-approval-bounce", .sound = "notify-approval-sound" },
    .{ .title = "An agent finishes", .card = "toast-finished", .dock = "notify-finished-bounce", .sound = "notify-finished-sound" },
    .{ .title = "A command finishes", .card = "command-card", .dock = "notify-command-bounce", .sound = "notify-command-sound" },
    .{ .title = "A terminal sends a notification", .card = "notify-terminal-card", .dock = "notify-alert-bounce", .sound = "notify-alert-sound" },
};
/// "A command finishes" has no switch of its own in the file: no card means the shortest command that gets one is 0.
const quiet_key = "command-banner-secs";

fn cardOn(e: Event) bool {
    return if (std.mem.eql(u8, e.card, "command-card")) !S.valueIs(quiet_key, "0") else S.valueIs(e.card, "true");
}

fn changedKey(key: []const u8) bool {
    var b: [96]u8 = undefined;
    return model.isChanged(model.items[model.indexOf(key) orelse return false], model.valueOf(&runtime.settings, key, &b));
}

pub fn notificationsPage(f: *Flow) void {
    const pal = wnd.palette;
    const sound_w: f64 = if (S.isNarrow()) 92 else 124;
    const col_w: f64 = 62;
    f.title("When");
    var c = f.card();
    const right = c.w - L.row_pad_x;
    const x_sound = right - sound_w;
    const x_dock = x_sound - 14 - col_w;
    const x_card = x_dock - col_w;
    _ = c.row(28);
    _ = S.label(c.view, "Event", L.row_pad_x, 6, 120, look.font.caption, look.weight.semibold, pal.secondary);
    for ([_]struct { t: []const u8, x: f64 }{ .{ .t = "Card", .x = x_card }, .{ .t = "Dock", .x = x_dock } }) |h| {
        const t = S.label(c.view, h.t, h.x, 6, col_w, look.font.caption, look.weight.semibold, pal.secondary);
        t.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // centre
    }
    _ = S.label(c.view, "Sound", x_sound, 6, sound_w, look.font.caption, look.weight.semibold, pal.secondary);
    for (events, 0..) |e, i| {
        const y = f.y + c.h;
        for ([_][]const u8{ e.card, e.dock, e.sound }) |k| S.noteKey(k, y);
        var r = c.row(L.row_h);
        var nb: [80]u8 = undefined;
        const sy = r.y + (r.h - setctl.switch_h) / 2;
        const mid = (col_w - setctl.switch_w) / 2;
        r.put(setctl.toggle(.{ .x = x_card + mid, .y = sy, .w = setctl.switch_w, .h = setctl.switch_h }, std.fmt.bufPrint(&nb, "{s}: card", .{e.title}) catch "", cardOn(e), ctxOf(i), cbCard));
        r.put(setctl.toggle(.{ .x = x_dock + mid, .y = sy, .w = setctl.switch_w, .h = setctl.switch_h }, std.fmt.bufPrint(&nb, "{s}: Dock", .{e.title}) catch "", S.valueIs(e.dock, "true"), ctxOf(i), cbDock));
        var vb: [64]u8 = undefined;
        r.put(setctl.popup(.{ .x = x_sound, .y = r.y + (r.h - L.button_h) / 2, .w = sound_w, .h = L.button_h }, std.fmt.bufPrint(&nb, "{s}: sound", .{e.title}) catch "", &model.sound_labels, model.popupIndex(&model.sounds, model.valueOf(&runtime.settings, e.sound, &vb)), ctxOf(i), cbSound));
        r.right = x_card - 8;
        const changed = (!std.mem.eql(u8, e.card, "command-card") and changedKey(e.card)) or changedKey(e.dock) or changedKey(e.sound);
        if (changed) r.put(setctl.link(r.place(setctl.linkWidth("Reset"), 22), std.fmt.bufPrint(&nb, "Reset {s}", .{e.title}) catch "Reset", "Reset", ctxOf(i), cbResetEvent));
        r.text(e.title, "");
    }
    c.end();
    f.y -= L.group_gap - 10;
    const w = setctl.buttonWidth("Send a test");
    S.add(f.doc, setctl.button(.{ .x = f.x, .y = f.y, .w = w, .h = L.button_h }, "", "Send a test", .normal, null, cbTest));
    _ = S.label(f.doc, "A notification, and what \u{201c}An agent needs you\u{201d} is set to.", f.x + w + 10, f.y + 6, f.w - w - 10, look.font.caption, look.weight.regular, pal.secondary);
    f.y += L.button_h + L.group_gap;
    S.cards(f, .notifications, false);
    if (S.advanced(f, .notifications)) S.cards(f, .notifications, true);
}

/// The key that shows another key's value until it has one of its own.
fn followerOf(key: []const u8) ?[]const u8 {
    const pairs = [_][2][]const u8{
        .{ "notify-alert-sound", "notify-approval-sound" },
        .{ "notify-alert-bounce", "notify-approval-bounce" },
        .{ "notify-finished-sound", "notify-command-sound" },
        .{ "notify-finished-bounce", "notify-command-bounce" },
        .{ "toasts", "toast-finished" },
    };
    return for (pairs) |p| {
        if (std.mem.eql(u8, p[0], key)) break p[1];
    } else null;
}

/// Writes one cell of the table. A row that follows this one gets its present value first, so only this cell changes.
fn setCell(key: []const u8, value: []const u8) void {
    if (followerOf(key)) |k| {
        var b: [64]u8 = undefined;
        S.commit(k, model.valueOf(&runtime.settings, k, &b));
    }
    S.commit(key, value);
}

fn cbCard(ctx: ?*anyopaque, v: f64, _: bool) void {
    const e = events[idx(ctx)];
    if (std.mem.eql(u8, e.card, "command-card")) return S.commit(quiet_key, if (v > 0.5) null else "0");
    setCell(e.card, if (v > 0.5) "true" else "false");
}

fn cbDock(ctx: ?*anyopaque, v: f64, _: bool) void {
    setCell(events[idx(ctx)].dock, if (v > 0.5) "true" else "false");
}

fn cbSound(ctx: ?*anyopaque, v: f64, _: bool) void {
    const i: usize = @intFromFloat(v);
    if (i >= model.sounds.len) return;
    setCell(events[idx(ctx)].sound, model.sounds[i]);
    if (i > 0) _ = notify.playSound(model.sounds[i]);
}

fn cbResetEvent(ctx: ?*anyopaque, _: f64, _: bool) void {
    const e = events[idx(ctx)];
    for ([_][]const u8{ e.card, e.dock, e.sound }) |k| if (!std.mem.eql(u8, k, "command-card") and changedKey(k)) {
        var b: [64]u8 = undefined;
        setCell(k, model.defaultOf(k, &b));
    };
}

/// A test must be seen while MeowTerm is in front, where real alerts stay silent.
fn cbTest(_: ?*anyopaque, _: f64, _: bool) void {
    notify.post("MeowTerm", "This is a test notification.", null);
    var b: [64]u8 = undefined;
    const s = model.valueOf(&runtime.settings, events[0].sound, &b);
    if (s.len > 0 and !std.mem.eql(u8, s, "none")) _ = notify.playSound(s);
    if (S.valueIs(events[0].dock, "true")) _ = u.app().msgSend(i64, "requestUserAttention:", .{@as(u64, 0)});
}

// Shortcuts

const Group = enum {
    tabs,
    windows,
    agents,
    files,
    boards,
    app,

    fn title(g: Group) []const u8 {
        return switch (g) {
            .tabs => "Tabs and panes",
            .windows => "Windows and sidebar",
            .agents => "Agents",
            .files => "Files and search",
            .boards => "Boards",
            .app => "MeowTerm",
        };
    }
};

fn groupOf(a: keys.Action) Group {
    return switch (a) {
        .new_tab, .close_pane, .reopen_tab, .next_tab, .prev_tab, .goto_tab, .move_tab_up, .move_tab_down, .rename_tab, .new_group, .close_tab, .focus_pane, .toggle_panel, .new_panel_shell, .rename_panel_shell, .toggle_pin, .mute_tab, .resize_mode, .prompt_prev, .prompt_next => .tabs,
        .new_window, .close_window, .toggle_sidebar, .collapse_sidebar, .focus_sidebar, .open_folder, .open_welcome, .zoom_in, .zoom_out, .zoom_reset, .save_preset => .windows,
        .history_toggle, .stop_agent, .reload_agent, .stay_awake, .jump_waiting, .close_idle_agents, .open_agents_inbox, .send_selection, .open_usage, .install_agent_skill, .open_agent_welcome => .agents,
        .quick_open, .go_to_line, .save, .save_all, .toggle_auto_save, .toggle_comment, .find_open, .find_replace, .find_next, .find_prev, .find_selection, .fold_region, .unfold_region, .shift_lines_right, .shift_lines_left, .select_line, .delete_lines, .move_lines_up, .move_lines_down, .copy_lines_up, .copy_lines_down, .toggle_wrap, .toggle_source => .files,
        .new_board, .split_tile_right, .split_tile_down, .zoom_tile, .tile_to_tab, .focus_tile_up, .focus_tile_down, .focus_tile_left, .focus_tile_right, .board_undo, .board_redo, .density_up, .density_down, .swap_tile_up, .swap_tile_down, .swap_tile_left, .swap_tile_right, .boundary_up, .boundary_down, .boundary_left, .boundary_right, .section_boundary_up, .section_boundary_down, .section_boundary_left, .section_boundary_right => .boards,
        else => .app,
    };
}

/// The keys as signs. The arrows and Shift Tab are characters no font has; the shared formatter leaves them as they are.
fn keyText(t: keys.Trigger, buf: []u8) []const u8 {
    const text = keys.formatTrigger(t, buf);
    const signs = [_][2][]const u8{ .{ "\u{F700}", "\u{2191}" }, .{ "\u{F701}", "\u{2193}" }, .{ "\u{F702}", "\u{2190}" }, .{ "\u{F703}", "\u{2192}" }, .{ "\x19", "\u{21e5}" } };
    for (signs) |s| if (std.mem.endsWith(u8, text, s[0])) {
        const at = text.len - s[0].len;
        if (at + s[1].len > buf.len) return text;
        @memcpy(buf[at..][0..s[1].len], s[1]);
        return buf[0 .. at + s[1].len];
    };
    return text;
}

/// One row: an action with the keys that start it. Go to Tab 1 to 9 is one row.
fn sameRow(a: keys.Action, b: keys.Action) bool {
    if (a == .goto_tab and b == .goto_tab) return true;
    return std.meta.eql(a, b);
}

const key_hint = "Type a name, or press a shortcut to find it";
var key_field: ?objc.Object = null;
var key_rows: ?objc.Object = null;
var key_flow: Flow = undefined;
var key_query: [64]u8 = undefined;
var key_query_len: usize = 0;
/// The keys that were pressed in the field, instead of a name.
var key_pressed = false;
var key_action: ?keys.Action = null;
var key_delegate: ?objc.Object = null;

pub fn shortcutsPage(f: *Flow) void {
    if (key_delegate == null) key_delegate = u.defineClass("NSObject", "MTShortcutSearch", null, .{.{ "controlTextDidChange:", keyTyped }}, null).msgSend(objc.Object, "new", .{});
    var inner: objc.Object = undefined;
    S.add(f.doc, setctl.field(.{ .x = f.x, .y = f.y, .w = f.w, .h = L.field_h }, "Find a shortcut", key_query[0..key_query_len], key_hint, &inner));
    inner.msgSend(void, "setDelegate:", .{key_delegate.?.value});
    key_field = inner;
    S.noteKey("shortcuts", f.y);
    f.y += L.field_h + L.group_gap;
    key_flow = f.*;
    shortcutRows(f);
}

fn keyTyped(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const s = u.utf8(u.obj(note).getProperty(objc.Object, "object").msgSend(objc.Object, "stringValue", .{}));
    key_query_len = @min(s.len, key_query.len);
    @memcpy(key_query[0..key_query_len], s[0..key_query_len]);
    key_pressed = false;
    refill();
}

/// A key equivalent while the field has the keyboard: the shortcut it is is looked up, not run. False when the key is not
/// for the field. Command Q still quits.
pub fn shortcutTyped(ev: u.Id) bool {
    const f = key_field orelse return false;
    const e = u.obj(ev);
    if (f.msgSend(u.Id, "currentEditor", .{}) == null or e.getProperty(u64, "type") != 10) return false;
    const mods = e.getProperty(u64, "modifierFlags") & (keys.MOD_SHIFT | keys.MOD_CTRL | keys.MOD_ALT | keys.MOD_CMD);
    if (mods & ~keys.MOD_SHIFT == 0) return false;
    const chars = u.utf8(e.getProperty(objc.Object, "charactersIgnoringModifiers"));
    if (chars.len == 0 or chars.len > 8 or (mods == keys.MOD_CMD and std.ascii.eqlIgnoreCase(chars, "q"))) return false;
    var t = keys.Trigger{ .mods = mods, .len = @intCast(chars.len) };
    @memcpy(t.buf[0..chars.len], chars);
    const text = keyText(t, &key_query);
    key_query_len = text.len;
    key_pressed = true;
    key_action = keys.lookup(mods, chars);
    f.msgSend(void, "setStringValue:", .{u.strn(text).value});
    refill();
    return true;
}

fn refill() void {
    const old = key_rows orelse return;
    old.msgSend(void, "removeFromSuperview", .{});
    var f = key_flow;
    shortcutRows(&f);
    S.pageHeight(f.y);
}

fn keyMatches(a: keys.Action, title: []const u8) bool {
    if (key_query_len == 0) return true;
    if (key_pressed) return if (key_action) |k| sameRow(a, k) else false;
    return std.ascii.findIgnoreCase(title, std.mem.trim(u8, key_query[0..key_query_len], " ")) != null;
}

fn cap(r: *S.Row, text: []const u8) void {
    const w = @max(24, @ceil(draw.textWidth(text, look.font.label, .regular)) + 14);
    const v = S.flipView(r.place(w, 22));
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setBorderColor:", .{S.cgColor(wnd.palette.text, look.alpha.border_focused)});
    layer.msgSend(void, "setBorderWidth:", .{look.stroke.hairline});
    layer.msgSend(void, "setCornerRadius:", .{@as(f64, 5)});
    const t = S.label(v, text, 0, 3, w, look.font.label, look.weight.regular, wnd.palette.text);
    t.msgSend(void, "setAlignment:", .{@as(i64, 1)}); // centre
    r.put(v);
}

fn shortcutRows(page: *Flow) void {
    // The rows are one view, so that typing in the field above replaces them and not the field.
    const box = S.flipView(.{ .x = 0, .y = page.y, .w = page.x * 2 + page.w, .h = 100 });
    S.add(page.doc, box);
    key_rows = box;
    var f = Flow{ .doc = box, .x = page.x, .w = page.w, .y = 0 };
    const all = keys.entries();
    var any = false;
    for (std.enums.values(Group)) |g| {
        var c: ?S.Card = null;
        for (all, 0..) |e, i| {
            if (e.action == .none or groupOf(e.action) != g) continue;
            const seen = for (all[0..i]) |b| {
                if (sameRow(b.action, e.action)) break true;
            } else false;
            var tb: [48]u8 = undefined;
            const title = if (e.action == .goto_tab) "Go to Tab 1 to 9" else keys.actionTitle(e.action, &tb);
            if (seen or !keyMatches(e.action, title)) continue;
            any = true;
            if (c == null) {
                f.title(g.title());
                c = f.card();
            }
            var also: [120]u8 = undefined;
            var n: usize = 0;
            var own = false;
            var kb: [48]u8 = undefined;
            var kb2: [48]u8 = undefined;
            for (all) |o| if (sameRow(o.action, e.action)) {
                own = own or !keys.isDefault(o);
                if (std.meta.eql(o, e) or e.action == .goto_tab) continue;
                const ks = keyText(o.trigger, &kb);
                // Tab with Shift comes in two spellings that look the same.
                if (std.mem.eql(u8, ks, keyText(e.trigger, &kb2))) continue;
                const t = std.fmt.bufPrint(also[n..], "{s}{s}", .{ if (n == 0) "Also " else ", ", ks }) catch break;
                n += t.len;
            };
            const mine = if (own) "Changed in your config file" else "";
            const note = if (n > 0) also[0..n] else mine;
            var r = c.?.row(if (note.len > 0) L.note_row_h else 38);
            cap(&r, if (e.action == .goto_tab) "\u{2318}1 \u{2026} \u{2318}9" else keyText(e.trigger, &kb));
            r.text(title, note);
        }
        if (c) |*card| {
            card.f = &f;
            card.end();
        }
    }
    if (!any) f.note(if (key_pressed) "MeowTerm does nothing with these keys." else "No shortcut has this name.");
    if (key_query_len == 0) {
        f.title("Change a shortcut");
        var c = f.card();
        var r = c.row(L.note_row_h);
        r.button("", "Open Keyboard Settings", .normal, null, cbKeyboard);
        r.text("Menu items", "In macOS, under Keyboard Shortcuts, App Shortcuts");
        var r2 = c.row(L.note_row_h);
        r2.text("Every other key", "A line such as keybind = cmd+y=new_tab in ~/.config/meowterm/config");
        c.end();
    }
    box.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = page.y, .w = page.x * 2 + page.w, .h = f.y }});
    page.y += f.y;
}

fn cbKeyboard(_: ?*anyopaque, _: f64, _: bool) void {
    openUrl("x-apple.systempreferences:com.apple.Keyboard-Settings.extension");
}

// Permissions & system

var mem_label: ?objc.Object = null;
var app_label: ?objc.Object = null;
var res_armed = false;

pub fn systemPage(f: *Flow) void {
    perms.on_change = permissionsChanged;
    const pal = wnd.palette;
    f.title("Permissions");
    var c = f.card();
    S.noteKey("perm-notifications", f.y + c.h);
    var r = c.row(L.note_row_h);
    const ns = perms.status(.notifications);
    switch (ns) {
        .granted => r.tag("Allowed", pal.success),
        .not_asked => r.button("Allow notifications", "Allow\u{2026}", .normal, permCtx(.notifications), cbPerm),
        .not_granted => {
            r.button("Open System Settings for notifications", "Open System Settings", .normal, permCtx(.notifications), cbPerm);
            r.tag("Not allowed", pal.warning);
        },
        .unknown => r.tag("Not known", pal.secondary),
    }
    r.text("Notifications", "Tells you when an agent waits");
    S.noteKey("perm-folders", f.y + c.h);
    r = c.row(L.note_row_h);
    var granted: usize = 0;
    var refused: ?perms.Kind = null;
    for ([_]perms.Kind{ .desktop, .documents, .downloads }) |k| switch (perms.status(k)) {
        .granted => granted += 1,
        .not_granted => refused = k,
        else => {},
    };
    if (refused) |k| {
        r.button("Open System Settings for folders", "Open System Settings", .normal, permCtx(k), cbPerm);
        r.tag("Not allowed", pal.warning);
    } else r.tag(if (granted == 3) "Allowed" else "Asks when needed", if (granted == 3) pal.success else pal.secondary);
    r.text("Desktop, Documents, Downloads", "macOS asks the first time a shell opens one");
    S.noteKey("perm-disk", f.y + c.h);
    r = c.row(L.note_row_h);
    if (perms.status(.full_disk) == .granted) r.tag("Allowed", pal.success) else {
        r.button("Open System Settings for Full Disk Access", "Open System Settings", .normal, permCtx(.full_disk), cbPerm);
        r.tag("Optional", pal.secondary);
    }
    r.text("Full Disk Access", "Only for Mail, Safari data and protected folders");
    c.end();
    S.cards(f, .system, false);
    f.title("Now");
    c = f.card();
    S.noteKey("memory-now", f.y);
    r = c.row(L.row_h);
    mem_label = r.value("", 240);
    r.text("Memory in use", "");
    r = c.row(L.row_h);
    app_label = r.value("", 240);
    r.text("MeowTerm", "");
    c.end();
    showMemory();
    armMemory();
}

fn permCtx(k: perms.Kind) ?*anyopaque {
    return ctxOf(@backingInt(k));
}

fn cbPerm(ctx: ?*anyopaque, _: f64, _: bool) void {
    const k: perms.Kind = @fromBackingInt(@intCast(idx(ctx)));
    perms.act(k, perms.status(k));
    S.queueRebuild();
}

fn showMemory() void {
    const m = mem_label orelse return;
    const snap = resources.read();
    var a: [32]u8 = undefined;
    var b: [32]u8 = undefined;
    var c: [32]u8 = undefined;
    var t: [100]u8 = undefined;
    const used = resources.bytesText(&a, snap.used());
    const all = resources.bytesText(&b, snap.total);
    const total = if (std.mem.endsWith(u8, all, ".0 GB")) std.fmt.bufPrint(&c, "{s} GB", .{all[0 .. all.len - 5]}) catch all else all;
    const tight = if (snap.pressure) |p| p != .normal else false;
    // "11.3 of 16 GB": the unit is said once when both have it.
    const short = if (std.mem.endsWith(u8, used, " GB") and std.mem.endsWith(u8, total, " GB")) used[0 .. used.len - 3] else used;
    m.msgSend(void, "setStringValue:", .{u.strn(std.fmt.bufPrint(&t, "{s} of {s}{s}", .{ short, total, if (tight) ", running low" else "" }) catch "").value});
    if (app_label) |l| l.msgSend(void, "setStringValue:", .{u.strn(resources.bytesText(&a, snap.app)).value});
}

fn armMemory() void {
    if (res_armed) return;
    res_armed = true;
    u.onMainAfter(2000, null, memoryTick);
}

/// Every two seconds while the page is on screen.
fn memoryTick(_: ?*anyopaque) callconv(.c) void {
    res_armed = false;
    if (S.shownPage() != .system or mem_label == null) return;
    showMemory();
    armMemory();
}

/// `show` brings the app to the front and builds the page itself: that activation needs no second build.
/// shortcut: the skip lapses after 3 s, so an activation that never comes costs one later rebuild at most.
var skip_activation_until: i64 = 0;

pub fn opening() void {
    if (!u.app().getProperty(bool, "isActive")) skip_activation_until = fsutil.now() + 3;
}

pub fn permissionsOpened() void {
    perms.refreshNotifications();
}

pub fn permissionsChanged() void {
    if (S.shownPage() == .system) S.queueRebuild();
}

/// The app came to the front: the user may be back from System Settings.
pub fn permissionsActivated() void {
    if (S.shownPage() != .system) return;
    perms.refreshNotifications();
    if (fsutil.now() <= skip_activation_until) {
        skip_activation_until = 0;
        return;
    }
    S.queueRebuild();
}

// About

const source_url = "https://github.com/" ++ update.repo;
var logo_class: ?objc.Class = null;
/// What the About page last showed of the updater; a download tick (four a second) changes none of it.
var updates_sig: u64 = 0;
var copied = false;

fn flipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn logoDraw(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    draw.appIcon(.{ .x = 0, .y = 0, .w = L.logo, .h = L.logo });
}

/// "Up to date · checked Dec 04, 14:20".
fn updateLine(buf: []u8) []const u8 {
    var tb: [40]u8 = undefined;
    var sb: [160]u8 = undefined;
    const status = std.mem.trimEnd(u8, updater.statusLine(&sb), ".");
    if (updater.saved.last_check <= 0) return std.fmt.bufPrint(buf, "{s}", .{status}) catch "";
    return std.fmt.bufPrint(buf, "{s} \u{b7} checked {s}", .{ status, updater.lastCheckText(&tb) }) catch "";
}

fn sig() u64 {
    var b: [240]u8 = undefined;
    return std.hash.Wyhash.hash(@backingInt(updater.phase), updateLine(&b));
}

pub fn updatesChanged() void {
    if (!model.updatesRebuildWanted(S.shownPage() == .about, false, sig() != updates_sig)) return;
    S.queueRebuild();
}

pub fn aboutPage(f: *Flow) void {
    updates_sig = sig();
    const pal = wnd.palette;
    if (logo_class == null) logo_class = u.defineClass("NSView", "MTLogoView", null, .{ .{ "isFlipped", flipped }, .{ "drawRect:", logoDraw } }, null);
    var c = f.card();
    S.noteKey("update-check", f.y);
    var r = c.row(L.logo + 32);
    const logo = logo_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 16, .y = 16, .w = L.logo, .h = L.logo }}).msgSend(objc.Object, "autorelease", .{});
    r.put(logo);
    if (updater.phase == .ready) r.button("", "Restart to update", .primary, null, cbRestart) else r.button("Check for updates now", "Check now", .normal, null, cbCheck);
    const x = 16 + L.logo + 16;
    const room = r.right - x;
    _ = S.label(c.view, "MeowTerm", x, 22, room, look.font.title2, look.weight.semibold, pal.text);
    var vb: [60]u8 = undefined;
    _ = S.label(c.view, std.fmt.bufPrint(&vb, "Version {s}", .{updater.currentVersion()}) catch "", x, 45, room, look.font.label, look.weight.regular, pal.text);
    var ub: [240]u8 = undefined;
    _ = S.label(c.view, updateLine(&ub), x, 62, room, look.font.caption, look.weight.regular, pal.secondary);
    c.end();
    S.cards(f, .about, false);
    f.title("Project");
    c = f.card();
    const rows = [_]struct { key: []const u8, name: []const u8, text: []const u8, cb: setctl.Callback }{
        .{ .key = "source", .name = "Open source code and issues", .text = "Open", .cb = cbSource },
        .{ .key = "licences", .name = "View licences", .text = "View", .cb = cbLicences },
        .{ .key = "diagnostics", .name = "Copy diagnostics", .text = if (copied) "Copied" else "Copy", .cb = cbDiagnostics },
    };
    for (rows) |w| {
        const it = model.items[model.indexOf(w.key).?];
        S.noteKey(w.key, f.y + c.h);
        r = c.row(L.note_row_h);
        r.button(w.name, w.text, .normal, null, w.cb);
        r.text(it.title, it.note);
    }
    S.noteKey("restore", f.y + c.h);
    r = c.row(L.note_row_h);
    r.button("Restore all settings", "Restore\u{2026}", .danger, null, cbRestore);
    var n: usize = 0;
    for (model.pages) |p| n += model.changedCount(&runtime.settings, p);
    var nb: [80]u8 = undefined;
    r.text("Restore all settings", if (n == 0) "Everything is at its default" else std.fmt.bufPrint(&nb, "{d} changed from the default", .{n}) catch "");
    c.end();
}

fn cbCheck(_: ?*anyopaque, _: f64, _: bool) void {
    updater.checkNow(true);
}

fn cbRestart(_: ?*anyopaque, _: f64, _: bool) void {
    updater.restartNow();
}

fn cbSource(_: ?*anyopaque, _: f64, _: bool) void {
    openUrl(source_url);
}

fn cbLicences(_: ?*anyopaque, _: f64, _: bool) void {
    const res = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).getProperty(objc.Object, "resourcePath");
    var b: [900]u8 = undefined;
    if (res.value != null) if (fsutil.pathZ(&b, "{s}/THIRD_PARTY_NOTICES.md", .{u.utf8(res)})) |p| if (fsutil.exists(p)) {
        if (terminal("the file")) |w| {
            @import("files.zig").openFile(w, p, true, true);
            w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
        }
        return;
    };
    if (S.windowObj()) |ns| overlay.alert(ns, "No licence file in this build", "The licences are in THIRD_PARTY_NOTICES.md of the source code.");
}

fn cbDiagnostics(_: ?*anyopaque, _: f64, _: bool) void {
    const os = u.cls("NSProcessInfo").msgSend(objc.Object, "processInfo", .{}).getProperty(objc.Object, "operatingSystemVersionString");
    const text = model.diagnostics(gpa, &runtime.settings, updater.currentVersion(), u.utf8(os), @intCast(zoom_model.percent(look.scale)), fsutil.home()) catch return;
    defer gpa.free(text);
    const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
    _ = pb.msgSend(i64, "clearContents", .{});
    if (!pb.msgSend(bool, "setString:forType:", .{ u.strn(text).value, u.str("public.utf8-plain-text").value })) return;
    copied = true;
    S.queueRebuild();
    u.onMainAfter(2000, null, copiedOver);
}

fn copiedOver(_: ?*anyopaque) callconv(.c) void {
    copied = false;
    if (S.shownPage() == .about) S.queueRebuild();
}

fn cbRestore(_: ?*anyopaque, _: f64, _: bool) void {
    const t = model.restore_text;
    overlay.confirm(S.windowObj() orelse return, t.title, t.body, t.button, true, null, S.restoreAll, null);
}

test "every action has one group, and Go to Tab is one row" {
    try std.testing.expect(sameRow(.{ .goto_tab = 1 }, .{ .goto_tab = 9 }));
    try std.testing.expect(!sameRow(.new_tab, .close_tab));
    try std.testing.expectEqual(Group.agents, groupOf(.history_toggle));
    try std.testing.expectEqual(Group.app, groupOf(.open_settings));
}

test "the table of notifications names real rows" {
    for (events) |e| for ([_][]const u8{ e.card, e.dock, e.sound }) |k| try std.testing.expect(model.indexOf(k) != null);
}
