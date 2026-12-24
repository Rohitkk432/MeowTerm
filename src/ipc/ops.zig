//! What each protocol command does. `handle` is generic over a host type, so the app (window.zig
//! and friends) and the unit tests (an in-memory host built on the real model) share one
//! dispatcher. The host does the work that needs AppKit; everything that can be decided without it
//! (which tab, which window, what the reply says) is here.
//!
//! A host type provides:
//!   windows(a) ![]const WinView            every window, key window flagged
//!   newTab(win, NewTab) !ws.Created
//!   focusTab(win, tab) !void               select, bring the window front
//!   closeTab(win, tab) !void               no confirmation: a script asked
//!   renameTab(win, tab, title) !void       empty clears
//!   sendText(win, pane, text, enter) !void
//!   themes(a) ![]const []const u8          names
//!   themeCurrent() ?[]const u8
//!   themeSet(name) !void                   saves in the MeowTerm config and reloads
//!   reload() !void
//!   openFolder(path) !FolderResult
//!   model(win) !*ws.Window                 for the commands that change tabs and groups
//!   changed(win) void                      redraw and save after such a change
//!   notify(win, tab, title, body) !void    win and tab are 0 when no tab was named
//!   agentStart(win, AgentStart) !ws.Created
//!   history(a) ![]const HistoryRow
//!   agentStatus(win, pane, ?State, text) !void      null state clears
//!   programResume(win, pane, ?[]const u8) !void     null command clears
const std = @import("std");
const ws = @import("../model/workspace.zig");
const proto = @import("protocol.zig");
const reported = @import("../agent/reported.zig");
const Out = proto.Out;

pub const WinView = struct { uid: u64, key: bool, win: *const ws.Window };

pub const NewTab = struct {
    cwd: ?[]const u8 = null,
    title: ?[]const u8 = null,
    /// One shell command line, already quoted.
    command: ?[]const u8 = null,
    focus: bool = false,
};

pub const AgentStart = struct { provider: []const u8, resume_id: ?[]const u8 = null, cwd: ?[]const u8 = null };

pub const HistoryRow = struct { provider: []const u8, id: []const u8, title: []const u8, folder: []const u8, updated: i64 };

pub const FolderResult = struct { win: u64, tab: u64 = 0, created_window: bool = false };

pub const Outcome = enum { reply, subscribe };

pub const Error = error{
    NoSuchTab,
    NoSuchPane,
    NoSuchWindow,
    NoSuchGroup,
    NotABoard,
    NoSuchSection,
    NothingToDo,
    NoTabTitled,
    TitleAmbiguous,
    NoSuchTheme,
    NoMove,
    BadColor,
    BadValue,
    BadProvider,
    BadState,
    BadText,
    BadCommand,
    NoTitle,
    NoGroup,
    NoTarget,
    NoText,
    NoName,
    NoPath,
    NotAbsolute,
    BadName,
    UnknownCommand,
};

fn errText(e: anyerror) []const u8 {
    return switch (e) {
        error.NoSuchTab => "no such tab",
        error.NoSuchPane => "no such pane",
        error.NoSuchWindow => "no such window",
        error.NoSuchGroup => "no such group",
        error.NotABoard => "that tab is not a board (or is a board where a plain tab is needed)",
        error.NoSuchSection => "no such section",
        error.NothingToDo => "nothing to do",
        error.NoTabTitled => "no tab has that title",
        error.TitleAmbiguous => "more than one tab has that title; use its id",
        error.NoMove => "tab move needs --to N, --by N, --group G or --out",
        error.BadColor => "the colour is a number from 0 to 7",
        error.BadValue => "the value has a line break, is too long, or is reserved",
        error.BadProvider => "the provider is claude, kiro or codex",
        error.BadState => "the state is working, needs-you, done or idle (or clear)",
        error.BadText => "the note is over 48 bytes or has a control character",
        error.BadCommand => "the command must be one line of 1 to 300 characters without control characters",
        error.TableFull => "too many panes already report a state or a resume command",
        error.NoTitle => "no title given",
        error.NoGroup => "no group given",
        error.NoSuchTheme => "no such theme",
        error.NoTarget => "no tab given, and MEOWTERM_TAB is not set",
        error.NoText => "no text given",
        error.NoName => "no theme name given",
        error.NoPath => "no path given",
        error.NotAbsolute => "the path must be absolute",
        error.BadName => "the name has a line break in it",
        error.UnknownCommand => "unknown command",
        error.OutOfMemory => "out of memory",
        else => @errorName(e),
    };
}

pub fn handle(comptime H: type, host: *H, arena: std.mem.Allocator, line: []const u8, out: *Out) Outcome {
    const req = proto.parseRequest(arena, line) catch |e| {
        proto.errReply(out, proto.salvageId(line), proto.errorMessage(e)) catch {};
        return .reply;
    };
    out.reset();
    var outcome: Outcome = .reply;
    run(H, host, arena, req, out, &outcome) catch |e| {
        proto.errReply(out, req.id, errText(e)) catch {};
        return .reply;
    };
    return outcome;
}

fn run(comptime H: type, host: *H, arena: std.mem.Allocator, req: proto.Request, out: *Out, outcome: *Outcome) !void {
    const cmd = req.cmd;
    const is = struct {
        fn eq(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.eq;
    if (is(cmd, "ping")) {
        try proto.okStart(out, req.id);
        try out.key("pong");
        try out.boolean(true);
        return proto.end(out);
    }
    if (is(cmd, "ls")) {
        const views = try host.windows(arena);
        try proto.okStart(out, req.id);
        try out.key("windows");
        try writeWindows(arena, out, views);
        return proto.end(out);
    }
    if (is(cmd, "tab.new")) return tabNew(H, host, arena, req, out);
    if (is(cmd, "tab.focus")) {
        const f = try pickTab(try host.windows(arena), req);
        try host.focusTab(f.view.uid, f.tab.id);
        return tabReply(out, req.id, f.tab.id);
    }
    if (is(cmd, "tab.close")) {
        const f = try pickTab(try host.windows(arena), req);
        const id = f.tab.id;
        try host.closeTab(f.view.uid, id);
        return tabReply(out, req.id, id);
    }
    if (is(cmd, "tab.rename")) {
        const f = try pickTab(try host.windows(arena), req);
        try host.renameTab(f.view.uid, f.tab.id, req.title orelse "");
        return tabReply(out, req.id, f.tab.id);
    }
    if (is(cmd, "send")) {
        const text = req.text orelse return error.NoText;
        const views = try host.windows(arena);
        const target = try findPane(views, req);
        try host.sendText(target.view.uid, target.pane, text, req.enter);
        try proto.okStart(out, req.id);
        try out.key("pane");
        try out.int(target.pane);
        return proto.end(out);
    }
    if (is(cmd, "tab.move")) return tabMove(H, host, arena, req, out);
    if (is(cmd, "tab.badge")) {
        const f = try pickTab(try host.windows(arena), req);
        const m = try host.model(f.view.uid);
        m.tab(f.tab.id).?.badge = req.on orelse true;
        host.changed(f.view.uid);
        return tabReply(out, req.id, f.tab.id);
    }
    if (is(cmd, "tab.icon")) {
        const f = try pickTab(try host.windows(arena), req);
        const m = try host.model(f.view.uid);
        try m.setIcon(f.tab.id, try iconValue(req));
        host.changed(f.view.uid);
        return tabReply(out, req.id, f.tab.id);
    }
    if (is(cmd, "tab.color")) {
        const f = try pickTab(try host.windows(arena), req);
        const m = try host.model(f.view.uid);
        m.setColor(f.tab.id, if (req.clear) null else try colorValue(req));
        host.changed(f.view.uid);
        return tabReply(out, req.id, f.tab.id);
    }
    if (std.mem.startsWith(u8, cmd, "group.")) return groupCmd(H, host, arena, req, out);
    if (std.mem.startsWith(u8, cmd, "board.")) return boardCmd(H, host, arena, req, out);
    if (is(cmd, "file.open")) return fileOpen(H, host, arena, req, out);
    if (is(cmd, "notify")) {
        const title = req.title orelse return error.NoTitle;
        if (title.len == 0) return error.NoTitle;
        const views = try host.windows(arena);
        var win: u64 = 0;
        var tab: u64 = 0;
        if (req.tab != null or req.match != null or req.from != null) {
            const f = try pickTab(views, req);
            win = f.view.uid;
            tab = f.tab.id;
        }
        try host.notify(win, tab, title, req.text orelse "");
        try proto.okStart(out, req.id);
        return proto.end(out);
    }
    if (is(cmd, "agent.start")) {
        const p = req.provider orelse return error.BadProvider;
        if (!is(p, "claude") and !is(p, "kiro") and !is(p, "codex")) return error.BadProvider;
        if (req.cwd) |c| if (c.len > 0 and c[0] != '/') return error.NotAbsolute;
        // A session id goes onto a command line the shell reads: letters, digits, `-` and `_` only.
        if (req.value) |v| for (v) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_')) return error.BadValue;
        const views = try host.windows(arena);
        const win = try pickWindow(views, req);
        const made = try host.agentStart(win, .{ .provider = p, .resume_id = req.value, .cwd = req.cwd });
        try proto.okStart(out, req.id);
        try out.key("tab");
        try out.int(made.tab);
        try out.key("pane");
        try out.int(made.pane);
        try out.key("window");
        try out.int(win);
        return proto.end(out);
    }
    if (is(cmd, "agent.status")) {
        const f = try findPane(try host.windows(arena), req);
        const text = req.text orelse "";
        if (!reported.validText(text)) return error.BadText;
        const state: ?reported.State = if (req.clear) null else (reported.parseState(req.value orelse "") orelse return error.BadState);
        try host.agentStatus(f.view.uid, f.pane, state, text);
        try proto.okStart(out, req.id);
        return proto.end(out);
    }
    if (is(cmd, "agent.resume")) {
        const f = try findPane(try host.windows(arena), req);
        var c: ?[]const u8 = null;
        if (!req.clear) {
            c = req.value orelse return error.BadCommand;
            if (!reported.validCommand(c.?)) return error.BadCommand;
        }
        try host.programResume(f.view.uid, f.pane, c);
        try proto.okStart(out, req.id);
        return proto.end(out);
    }
    if (is(cmd, "history")) {
        const rows = try host.history(arena);
        try proto.okStart(out, req.id);
        try out.key("sessions");
        try out.raw("[");
        for (rows, 0..) |r, i| {
            if (i > 0) try out.raw(",");
            try out.raw("{\"provider\":");
            try out.str(r.provider);
            try out.key("id");
            try out.str(r.id);
            try out.key("title");
            try out.str(r.title);
            try out.key("folder");
            try out.str(r.folder);
            try out.key("updated");
            try out.int(r.updated);
            try out.raw("}");
        }
        try out.raw("]");
        return proto.end(out);
    }
    if (is(cmd, "theme.ls")) {
        const names = try host.themes(arena);
        try proto.okStart(out, req.id);
        try out.key("themes");
        try out.raw("[");
        for (names, 0..) |n, i| {
            if (i > 0) try out.raw(",");
            try out.str(n);
        }
        try out.raw("]");
        return proto.end(out);
    }
    if (is(cmd, "theme.current")) {
        try proto.okStart(out, req.id);
        try out.key("theme");
        try out.optStr(host.themeCurrent());
        return proto.end(out);
    }
    if (is(cmd, "theme.set")) {
        const name = req.name orelse return error.NoName;
        if (name.len == 0) return error.NoName;
        // A name goes into a config line: no line break may pass.
        if (std.mem.indexOfAny(u8, name, "\r\n") != null) return error.BadName;
        var known = false;
        for (try host.themes(arena)) |n| known = known or std.mem.eql(u8, n, name);
        if (!known) return error.NoSuchTheme;
        try host.themeSet(name);
        try proto.okStart(out, req.id);
        try out.key("theme");
        try out.str(name);
        return proto.end(out);
    }
    if (is(cmd, "reload")) {
        try host.reload();
        try proto.okStart(out, req.id);
        return proto.end(out);
    }
    if (is(cmd, "folder.open")) {
        const path = req.path orelse return error.NoPath;
        if (path.len == 0) return error.NoPath;
        if (path[0] != '/') return error.NotAbsolute;
        const r = try host.openFolder(path);
        try proto.okStart(out, req.id);
        try out.key("window");
        try out.int(r.win);
        if (r.tab != 0) {
            try out.key("tab");
            try out.int(r.tab);
        }
        try out.key("created");
        try out.boolean(r.created_window);
        return proto.end(out);
    }
    if (is(cmd, "events")) {
        try proto.okStart(out, req.id);
        try out.key("events");
        try out.boolean(true);
        try proto.end(out);
        outcome.* = .subscribe;
        return;
    }
    return error.UnknownCommand;
}

/// `meow board ...`: the model calls the sidebar and the board's own menus make, for a script.
fn boardCmd(comptime H: type, host: *H, arena: std.mem.Allocator, req: proto.Request, out: *Out) !void {
    const is = struct {
        fn eq(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.eq;
    const cmd = req.cmd["board.".len..];
    const views = try host.windows(arena);
    if (is(cmd, "new")) {
        const win = try pickWindow(views, req);
        const m = try host.model(win);
        const made = try m.newBoard(.{ .where = .end, .focus = req.focus });
        if (req.name) |n| if (n.len > 0) {
            var ids: std.ArrayList(u64) = .empty;
            defer ids.deinit(m.gpa);
            try m.tab(made.tab).?.panes.sectionIds(&ids);
            try m.renameSection(made.tab, ids.items[0], n);
        };
        host.changed(win);
        return tabReply(out, req.id, made.tab);
    }
    if (is(cmd, "attach")) {
        // The tab `tab` (else the caller's) goes into a section of the board `board`; no section: a new one.
        const src = try pickTab(views, req);
        const bid = req.board orelse return error.NotABoard;
        const bf = try findTab(views, bid);
        if (bf.view.uid != src.view.uid) return error.NoSuchTab;
        const m = try host.model(src.view.uid);
        if (!bf.tab.isBoard()) return error.NotABoard;
        m.stepBegin(bid);
        defer m.stepEnd(bid);
        var section: u64 = req.section orelse 0;
        if (section == 0) {
            var ids: std.ArrayList(u64) = .empty;
            defer ids.deinit(m.gpa);
            try m.tab(bid).?.panes.sectionIds(&ids);
            section = try m.addSection(bid, ids.items[ids.items.len - 1], .horizontal, false);
        } else if (m.tab(bid).?.panes.findSection(section) == null) return error.NoSuchSection;
        try m.attachTab(src.tab.id, bid, section);
        host.changed(src.view.uid);
        return tabReply(out, req.id, bid);
    }
    const f = try pickTab(views, req);
    const m = try host.model(f.view.uid);
    if (!f.tab.isBoard()) return error.NotABoard;
    const bid = f.tab.id;
    if (is(cmd, "undo") or is(cmd, "redo")) {
        if (try m.boardUndo(bid, is(cmd, "redo")) != .undone) return error.NothingToDo;
    } else if (is(cmd, "detach")) {
        const pane = req.pane orelse f.tab.active_pane;
        const made = (try m.detachTile(bid, pane)) orelse return error.NothingToDo;
        host.changed(f.view.uid);
        return tabReply(out, req.id, made.tab);
    } else if (is(cmd, "section.new")) {
        var ids: std.ArrayList(u64) = .empty;
        defer ids.deinit(m.gpa);
        try f.tab.panes.sectionIds(&ids);
        const near = req.section orelse ids.items[ids.items.len - 1];
        if (f.tab.panes.findSection(near) == null) return error.NoSuchSection;
        const down = if (req.value) |v| is(v, "down") else false;
        m.stepBegin(bid);
        defer m.stepEnd(bid);
        const sid = try m.addSection(bid, near, if (down) .vertical else .horizontal, false);
        if (req.name) |n| if (n.len > 0) try m.renameSection(bid, sid, n);
    } else if (is(cmd, "section.rename")) {
        const sid = req.section orelse return error.NoSuchSection;
        if (f.tab.panes.findSection(sid) == null) return error.NoSuchSection;
        try m.renameSection(bid, sid, req.name orelse return error.NoName);
    } else if (is(cmd, "section.remove")) {
        const sid = req.section orelse return error.NoSuchSection;
        if (f.tab.panes.findSection(sid) == null) return error.NoSuchSection;
        m.stepBegin(bid);
        defer m.stepEnd(bid);
        if (!(try m.removeSection(bid, sid))) return error.NothingToDo;
    } else return error.UnknownCommand;
    host.changed(f.view.uid);
    return tabReply(out, req.id, bid);
}

/// `meow file PATH`: a file tab, or with a board named the file fills that board's first slot (in `section`).
fn fileOpen(comptime H: type, host: *H, arena: std.mem.Allocator, req: proto.Request, out: *Out) !void {
    const path = req.path orelse return error.NoPath;
    if (path.len == 0) return error.NoPath;
    if (path[0] != '/') return error.NotAbsolute;
    const views = try host.windows(arena);
    if (req.board) |bid| {
        const bf = try findTab(views, bid);
        if (!bf.tab.isBoard()) return error.NotABoard;
        const m = try host.model(bf.view.uid);
        const t = m.tab(bid).?;
        var leaves: std.ArrayList(u64) = .empty;
        defer leaves.deinit(m.gpa);
        try t.panes.leaves(&leaves);
        var slot: ?u64 = null;
        for (leaves.items) |pid| {
            const p = t.panes.find(pid).?;
            if (p.kind != .slot) continue;
            if (req.section) |sid| {
                const sec = t.panes.sectionOf(pid) orelse continue;
                if (sec.id != sid) continue;
            }
            slot = pid;
            break;
        }
        const target = slot orelse blk: {
            // No empty tile: a new one beside the last tile of the section.
            var base: ?u64 = null;
            for (leaves.items) |pid| {
                if (req.section) |sid| {
                    const sec = t.panes.sectionOf(pid) orelse continue;
                    if (sec.id != sid) continue;
                }
                base = pid;
            }
            m.stepBegin(bid);
            defer m.stepEnd(bid);
            break :blk try m.splitTile(bid, base orelse return error.NoSuchSection, .horizontal);
        };
        try m.fillSlot(bid, target, .file, null, path);
        host.changed(bf.view.uid);
        try proto.okStart(out, req.id);
        try out.key("tab");
        try out.int(bid);
        try out.key("pane");
        try out.int(target);
        return proto.end(out);
    }
    const win = try pickWindow(views, req);
    const m = try host.model(win);
    const o = try m.openFile(path, true, .{ .where = .end, .focus = req.focus });
    host.changed(win);
    try proto.okStart(out, req.id);
    try out.key("tab");
    try out.int(o.tab);
    try out.key("pane");
    try out.int(o.pane);
    return proto.end(out);
}

fn targetTab(req: proto.Request) !u64 {
    return req.tab orelse req.from orelse error.NoTarget;
}

/// The tab a command acts on: an id, else the tab whose title is `match`, else the caller's own.
fn pickTab(views: []const WinView, req: proto.Request) !FoundTab {
    if (req.tab == null) if (req.match) |m| {
        var found: ?FoundTab = null;
        for (views) |v| {
            for (try tabIds(v.win)) |id| {
                if (!std.ascii.eqlIgnoreCase(v.win.displayTitle(id), m)) continue;
                if (found != null) return error.TitleAmbiguous;
                found = .{ .view = v, .tab = v.win.tab(id).? };
            }
        }
        return found orelse error.NoTabTitled;
    };
    return findTab(views, try targetTab(req));
}

var ids_buf: [512]u64 = undefined;

fn tabIds(w: *const ws.Window) ![]const u64 {
    var n: usize = 0;
    var i: usize = 0;
    while (w.tabAtFlat(i)) |id| : (i += 1) {
        if (n >= ids_buf.len) break;
        ids_buf[n] = id;
        n += 1;
    }
    return ids_buf[0..n];
}

const FoundTab = struct { view: WinView, tab: *const ws.Tab };

fn findTab(views: []const WinView, id: u64) !FoundTab {
    for (views) |v| if (v.win.tab(id)) |t| return .{ .view = v, .tab = t };
    return error.NoSuchTab;
}

const FoundPane = struct { view: WinView, pane: u64 };

/// `pane` names a pane of a tab or a shell of a bottom panel; else the active pane of the tab.
fn findPane(views: []const WinView, req: proto.Request) !FoundPane {
    if (req.pane) |p| {
        for (views) |v| if (v.win.tabOfPane(p) != null or v.win.panelShell(p) != null) return .{ .view = v, .pane = p };
        return error.NoSuchPane;
    }
    const f = try pickTab(views, req);
    return .{ .view = f.view, .pane = f.tab.active_pane };
}

fn tabReply(out: *Out, id: i64, tab: u64) !void {
    try proto.okStart(out, id);
    try out.key("tab");
    try out.int(tab);
    try proto.end(out);
}

/// An icon argument: text of at most 64 bytes without a line break. `image:` and `img:` are the
/// stored form of an image icon and cannot be set by a script.
fn iconValue(req: proto.Request) !?[]const u8 {
    if (req.clear) return null;
    const v = req.value orelse return error.BadValue;
    if (v.len == 0 or v.len > 64) return error.BadValue;
    if (std.mem.indexOfAny(u8, v, "\r\n") != null) return error.BadValue;
    if (std.mem.startsWith(u8, v, "img:") or std.mem.startsWith(u8, v, "image:")) return error.BadValue;
    return v;
}

fn colorValue(req: proto.Request) !u8 {
    const c = req.color orelse return error.BadColor;
    if (c < 0 or c >= ws.color_count) return error.BadColor;
    return @intCast(c);
}

fn tabMove(comptime H: type, host: *H, arena: std.mem.Allocator, req: proto.Request, out: *Out) !void {
    const f = try pickTab(try host.windows(arena), req);
    const m = try host.model(f.view.uid);
    const id = f.tab.id;
    if (req.group) |gid| {
        const g = m.group(gid) orelse return error.NoSuchGroup;
        try m.moveTab(id, .{ .group = .{ .id = gid, .index = g.tabs.items.len } });
    } else if (req.out) {
        try m.removeFromGroup(id);
    } else if (req.to) |n| {
        if (n == 0) return error.NoMove;
        try m.moveToFlat(id, n - 1);
    } else if (req.by) |step| {
        var k: u64 = @min(@abs(step), 200);
        while (k > 0) : (k -= 1) try m.moveBy(id, if (step < 0) -1 else 1);
    } else return error.NoMove;
    host.changed(f.view.uid);
    return tabReply(out, req.id, id);
}

fn groupCmd(comptime H: type, host: *H, arena: std.mem.Allocator, req: proto.Request, out: *Out) !void {
    const verb = req.cmd["group.".len..];
    const is = struct {
        fn eq(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.eq;
    const views = try host.windows(arena);
    var gid: u64 = 0;
    var uid: u64 = 0;
    var m: *ws.Window = undefined;
    if (is(verb, "new")) {
        const f = try pickTab(views, req);
        uid = f.view.uid;
        m = try host.model(uid);
        gid = try m.groupTab(f.tab.id);
        if (req.name) |n| if (n.len > 0) try m.renameGroup(gid, n);
        if (req.color != null) m.setGroupColor(gid, try colorValue(req));
    } else if (is(verb, "remove")) {
        const f = try pickTab(views, req);
        uid = f.view.uid;
        m = try host.model(uid);
        gid = m.groupOf(f.tab.id) orelse return error.NoSuchGroup;
        try m.removeFromGroup(f.tab.id);
    } else {
        const want = req.group orelse return error.NoGroup;
        for (views) |v| if (v.win.group(want) != null) {
            uid = v.uid;
        };
        if (uid == 0) return error.NoSuchGroup;
        gid = want;
        m = try host.model(uid);
        if (is(verb, "rename")) {
            const n = req.name orelse return error.NoName;
            if (n.len == 0 or std.mem.indexOfAny(u8, n, "\r\n") != null) return error.BadName;
            try m.renameGroup(gid, n);
        } else if (is(verb, "color")) {
            m.setGroupColor(gid, try colorValue(req));
        } else if (is(verb, "icon")) {
            try m.setGroupIcon(gid, try iconValue(req));
        } else if (is(verb, "fold")) {
            m.setFolded(gid, true);
        } else if (is(verb, "unfold")) {
            m.setFolded(gid, false);
        } else if (is(verb, "ungroup")) {
            try m.ungroup(gid);
        } else if (is(verb, "add")) {
            const f = try pickTab(views, req);
            if (f.view.uid != uid) return error.NoSuchTab;
            try m.moveTab(f.tab.id, .{ .group = .{ .id = gid, .index = m.group(gid).?.tabs.items.len } });
        } else return error.UnknownCommand;
    }
    host.changed(uid);
    try proto.okStart(out, req.id);
    try out.key("group");
    try out.int(gid);
    return proto.end(out);
}

/// The window a new tab goes to: named, else the caller's own, else the key window.
fn pickWindow(views: []const WinView, req: proto.Request) !u64 {
    if (views.len == 0) return error.NoSuchWindow;
    if (req.window) |w| {
        for (views) |v| if (v.uid == w) return w;
        return error.NoSuchWindow;
    }
    if (req.from) |t| if (findTab(views, t)) |f| return f.view.uid else |_| {};
    for (views) |v| if (v.key) return v.uid;
    return views[0].uid;
}

fn tabNew(comptime H: type, host: *H, arena: std.mem.Allocator, req: proto.Request, out: *Out) !void {
    const views = try host.windows(arena);
    if (views.len == 0) return error.NoSuchWindow;
    // The window: named, else the caller's own, else the key window.
    const win: u64 = blk: {
        if (req.window) |w| {
            for (views) |v| if (v.uid == w) break :blk w;
            return error.NoSuchWindow;
        }
        if (req.from) |t| if (findTab(views, t)) |f| break :blk f.view.uid else |_| {};
        for (views) |v| if (v.key) break :blk v.uid;
        break :blk views[0].uid;
    };
    if (req.cwd) |c| if (c.len > 0 and c[0] != '/') return error.NotAbsolute;
    var cmd: ?[]const u8 = null;
    if (req.command.len > 0) {
        var o = Out.init(arena);
        try proto.shellJoin(&o, req.command);
        cmd = o.bytes();
    }
    const created = try host.newTab(win, .{ .cwd = req.cwd, .title = req.title, .command = cmd, .focus = req.focus });
    try proto.okStart(out, req.id);
    try out.key("tab");
    try out.int(created.tab);
    try out.key("pane");
    try out.int(created.pane);
    try out.key("window");
    try out.int(win);
    try proto.end(out);
}

/// The `ls` body: windows with their tabs, groups and bottom panel.
pub fn writeWindows(arena: std.mem.Allocator, o: *Out, views: []const WinView) !void {
    try o.raw("[");
    for (views, 0..) |v, i| {
        if (i > 0) try o.raw(",");
        const w = v.win;
        try o.raw("{\"id\":");
        try o.int(v.uid);
        try o.key("key");
        try o.boolean(v.key);
        try o.key("folder");
        try o.optStr(w.folder);
        try o.key("active_tab");
        try o.int(w.active);
        try o.key("tabs");
        try o.raw("[");
        var first = true;
        for (w.items.items) |it| switch (it) {
            .tab => |*t| {
                if (!first) try o.raw(",");
                first = false;
                try writeTab(arena, o, w, t, 0);
            },
            .group => |*g| for (g.tabs.items) |*t| {
                if (!first) try o.raw(",");
                first = false;
                try writeTab(arena, o, w, t, g.id);
            },
        };
        try o.raw("]");
        try o.key("groups");
        try o.raw("[");
        first = true;
        for (w.items.items) |it| if (it == .group) {
            if (!first) try o.raw(",");
            first = false;
            const g = it.group;
            try o.raw("{\"id\":");
            try o.int(g.id);
            try o.key("name");
            try o.str(g.name);
            try o.key("folded");
            try o.boolean(g.folded);
            try o.key("tabs");
            try o.raw("[");
            for (g.tabs.items, 0..) |t, j| {
                if (j > 0) try o.raw(",");
                try o.int(t.id);
            }
            try o.raw("]}");
        };
        try o.raw("]");
        try o.key("panel");
        try o.raw("{\"visible\":");
        try o.boolean(w.panel.visible);
        try o.key("shells");
        try o.raw("[");
        for (w.panel.shells.items, 0..) |sh, j| {
            if (j > 0) try o.raw(",");
            try o.raw("{\"pane\":");
            try o.int(sh.pane.id);
            try o.key("title");
            try o.str(w.shellTitle(sh.pane.id));
            try o.key("cwd");
            try o.optStr(sh.pane.cwd);
            try o.key("active");
            try o.boolean(sh.pane.id == w.panel.active);
            try o.raw("}");
        }
        try o.raw("]}}");
    }
    try o.raw("]");
}

fn writeTab(arena: std.mem.Allocator, o: *Out, w: *const ws.Window, t: *const ws.Tab, group: u64) !void {
    try o.raw("{\"id\":");
    try o.int(t.id);
    try o.key("title");
    try o.str(w.displayTitle(t.id));
    try o.key("renamed");
    try o.boolean(t.user_title != null);
    try o.key("active");
    try o.boolean(t.id == w.active);
    try o.key("badge");
    try o.boolean(t.badge);
    try o.key("group");
    if (group == 0) try o.raw("null") else try o.int(group);
    try o.key("cwd");
    try o.optStr(w.activeCwd(t.id));
    try o.key("icon");
    try o.optStr(t.icon);
    try o.key("color");
    if (t.color) |c| try o.int(c) else try o.raw("null");
    try o.key("active_pane");
    try o.int(t.active_pane);
    try o.key("panes");
    try o.raw("[");
    var leaves: std.ArrayList(ws.Id) = .empty;
    try t.panes.leaves(&leaves);
    defer leaves.deinit(t.panes.gpa);
    _ = arena;
    for (leaves.items, 0..) |p, i| {
        if (i > 0) try o.raw(",");
        try o.int(p);
    }
    try o.raw("]");
    if (t.isBoard()) {
        // A board lists its sections with the panes in each, for `meow board` and `meow file --board`.
        try o.key("sections");
        try o.raw("[");
        var sids: std.ArrayList(ws.Id) = .empty;
        defer sids.deinit(t.panes.gpa);
        try t.panes.sectionIds(&sids);
        for (sids.items, 0..) |sid, i| {
            if (i > 0) try o.raw(",");
            try o.raw("{\"id\":");
            try o.int(sid);
            try o.key("name");
            try o.str(t.panes.findSection(sid).?.name);
            try o.key("panes");
            try o.raw("[");
            var first = true;
            for (leaves.items) |p| {
                const sec = t.panes.sectionOf(p) orelse continue;
                if (sec.id != sid) continue;
                if (!first) try o.raw(",");
                first = false;
                try o.int(p);
            }
            try o.raw("]}");
        }
        try o.raw("]");
    }
    try o.raw("}");
}

// Tests: the real model behind a fake host.

pub const FakeHost = struct {
    gpa: std.mem.Allocator,
    a: ws.Window,
    b: ws.Window,
    key_is_b: bool = false,
    focused: u64 = 0,
    sent: std.ArrayList(u8) = .empty,
    sent_pane: u64 = 0,
    reloads: u32 = 0,
    theme: ?[]const u8 = null,
    last_cmd: ?[]const u8 = null,
    list: [2]WinView = undefined,
    changes: u32 = 0,
    notified: ?[]const u8 = null,
    notified_tab: u64 = 0,
    agent: ?[]const u8 = null,
    status: ?reported.State = null,
    status_pane: u64 = 0,
    status_text: [48]u8 = undefined,
    status_text_len: usize = 0,
    resume_cmd: ?[]const u8 = null,

    const theme_names = [_][]const u8{ "Dracula", "Nord" };

    pub fn init(gpa: std.mem.Allocator) FakeHost {
        return .{ .gpa = gpa, .a = ws.Window.init(gpa), .b = ws.Window.init(gpa) };
    }

    pub fn deinit(self: *FakeHost) void {
        self.a.deinit();
        self.b.deinit();
        self.sent.deinit(self.gpa);
        if (self.last_cmd) |c| self.gpa.free(c);
        if (self.theme) |t| self.gpa.free(t);
        if (self.notified) |t| self.gpa.free(t);
        if (self.agent) |t| self.gpa.free(t);
        if (self.resume_cmd) |t| self.gpa.free(t);
    }

    fn agentStatus(self: *FakeHost, _: u64, pane: u64, state: ?reported.State, text: []const u8) !void {
        self.status = state;
        self.status_pane = pane;
        self.status_text_len = text.len;
        @memcpy(self.status_text[0..text.len], text);
    }

    fn programResume(self: *FakeHost, _: u64, _: u64, cmd: ?[]const u8) !void {
        if (self.resume_cmd) |old| self.gpa.free(old);
        self.resume_cmd = if (cmd) |c| try self.gpa.dupe(u8, c) else null;
    }

    fn windows(self: *FakeHost, _: std.mem.Allocator) ![]const WinView {
        self.list = .{ .{ .uid = 1, .key = !self.key_is_b, .win = &self.a }, .{ .uid = 2, .key = self.key_is_b, .win = &self.b } };
        return &self.list;
    }

    fn mdl(self: *FakeHost, uid: u64) *ws.Window {
        return if (uid == 1) &self.a else &self.b;
    }

    fn newTab(self: *FakeHost, win: u64, o: NewTab) !ws.Created {
        const c = try self.mdl(win).newTab(.{ .cwd = o.cwd, .focus = o.focus, .where = .end });
        if (o.title) |t| try self.mdl(win).setUserTitle(c.tab, t);
        if (self.last_cmd) |old| self.gpa.free(old);
        self.last_cmd = if (o.command) |cmd| try self.gpa.dupe(u8, cmd) else null;
        return c;
    }

    fn focusTab(self: *FakeHost, win: u64, tab: u64) !void {
        self.mdl(win).select(tab);
        self.focused = win;
    }

    fn closeTab(self: *FakeHost, win: u64, tab: u64) !void {
        _ = try self.mdl(win).closeTab(tab, true);
    }

    fn renameTab(self: *FakeHost, win: u64, tab: u64, title: []const u8) !void {
        try self.mdl(win).setUserTitle(tab, title);
    }

    fn sendText(self: *FakeHost, _: u64, pane: u64, text: []const u8, enter: bool) !void {
        self.sent_pane = pane;
        try self.sent.appendSlice(self.gpa, text);
        if (enter) try self.sent.appendSlice(self.gpa, "<return>");
    }

    fn themes(_: *FakeHost, _: std.mem.Allocator) ![]const []const u8 {
        return &theme_names;
    }

    fn themeCurrent(self: *FakeHost) ?[]const u8 {
        return self.theme;
    }

    fn themeSet(self: *FakeHost, name: []const u8) !void {
        if (self.theme) |old| self.gpa.free(old);
        self.theme = try self.gpa.dupe(u8, name);
    }

    fn model(self: *FakeHost, uid: u64) !*ws.Window {
        return self.mdl(uid);
    }

    fn changed(self: *FakeHost, _: u64) void {
        self.changes += 1;
    }

    fn notify(self: *FakeHost, _: u64, tab: u64, title: []const u8, _: []const u8) !void {
        if (self.notified) |old| self.gpa.free(old);
        self.notified = try self.gpa.dupe(u8, title);
        self.notified_tab = tab;
    }

    fn agentStart(self: *FakeHost, win: u64, a: AgentStart) !ws.Created {
        if (self.agent) |old| self.gpa.free(old);
        self.agent = try std.fmt.allocPrint(self.gpa, "{s}:{s}", .{ a.provider, a.resume_id orelse "-" });
        return self.mdl(win).newTab(.{ .cwd = a.cwd, .focus = true, .where = .end });
    }

    fn history(_: *FakeHost, _: std.mem.Allocator) ![]const HistoryRow {
        const rows = [_]HistoryRow{.{ .provider = "claude", .id = "abc-1", .title = "Fix \"it\"", .folder = "/x", .updated = 5 }};
        return &rows;
    }

    fn reload(self: *FakeHost) !void {
        self.reloads += 1;
    }

    fn openFolder(_: *FakeHost, path: []const u8) !FolderResult {
        return .{ .win = if (std.mem.eql(u8, path, "/x/a")) 1 else 2, .created_window = false };
    }
};

fn call(host: *FakeHost, line: []const u8, out: *Out) Outcome {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    return handle(FakeHost, host, arena.allocator(), line, out);
}

fn expectReply(host: *FakeHost, line: []const u8, expected: []const u8) !void {
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(host, line, &out);
    try std.testing.expectEqualStrings(expected, out.bytes());
}

test "ping, bad lines and unknown commands answer with their own id" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    try expectReply(&h, "{\"id\":1,\"cmd\":\"ping\"}", "{\"id\":1,\"ok\":true,\"pong\":true}");
    try expectReply(&h, "{\"id\":5,\"cmd\":\"nope\"}", "{\"id\":5,\"ok\":false,\"error\":\"unknown command\"}");
    try expectReply(&h, "{\"id\":6,\"cmd\":3}", "{\"id\":6,\"ok\":false,\"error\":\"request is not valid JSON for this command\"}");
    try expectReply(&h, "nonsense", "{\"id\":0,\"ok\":false,\"error\":\"request must be one JSON object per line\"}");
}

test "tab.rename acts on the caller's own tab and on a named tab" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t1 = try h.a.newTab(.{});
    const t2 = try h.b.newTab(.{});
    var buf: [200]u8 = undefined;
    var eb: [100]u8 = undefined;
    // From a tab: no id, the caller's tab (check 1).
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"tab.rename\",\"from\":{d},\"title\":\"build\"}}", .{t1.tab}), try std.fmt.bufPrint(&eb, "{{\"id\":1,\"ok\":true,\"tab\":{d}}}", .{t1.tab}));
    try std.testing.expectEqualStrings("build", h.a.displayTitle(t1.tab));
    // A tab of another window, by id.
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"tab.rename\",\"tab\":{d},\"title\":\"other\"}}", .{t2.tab}), &out);
    try std.testing.expectEqualStrings("other", h.b.displayTitle(t2.tab));
    // No target at all, and a tab that does not exist.
    try expectReply(&h, "{\"id\":3,\"cmd\":\"tab.rename\",\"title\":\"x\"}", "{\"id\":3,\"ok\":false,\"error\":\"no tab given, and MEOWTERM_TAB is not set\"}");
    try expectReply(&h, "{\"id\":4,\"cmd\":\"tab.rename\",\"tab\":99999,\"title\":\"x\"}", "{\"id\":4,\"ok\":false,\"error\":\"no such tab\"}");
}

test "tab.new ten times keeps the focus and the order, in the caller's window" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const first = try h.a.newTab(.{});
    _ = try h.b.newTab(.{});
    h.key_is_b = true;
    var buf: [200]u8 = undefined;
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    for (0..10) |_| {
        _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"tab.new\",\"from\":{d},\"cwd\":\"/tmp\",\"command\":[\"sleep\",\"5\"]}}", .{first.tab}), &out);
    }
    try std.testing.expectEqual(@as(usize, 11), h.a.tabCount());
    try std.testing.expectEqual(@as(usize, 1), h.b.tabCount());
    try std.testing.expectEqual(first.tab, h.a.active);
    try std.testing.expectEqualStrings("sleep 5", h.last_cmd.?);
    // With no caller the key window is used; focus is honoured when asked.
    _ = call(&h, "{\"id\":2,\"cmd\":\"tab.new\",\"focus\":true}", &out);
    try std.testing.expectEqual(@as(usize, 2), h.b.tabCount());
    try std.testing.expect(h.b.active != 0);
    try expectReply(&h, "{\"id\":3,\"cmd\":\"tab.new\",\"cwd\":\"relative\"}", "{\"id\":3,\"ok\":false,\"error\":\"the path must be absolute\"}");
    try expectReply(&h, "{\"id\":4,\"cmd\":\"tab.new\",\"window\":9}", "{\"id\":4,\"ok\":false,\"error\":\"no such window\"}");
}

test "tab.focus, tab.close and send" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t1 = try h.a.newTab(.{});
    const t2 = try h.a.newTab(.{ .focus = false });
    var buf: [200]u8 = undefined;
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"tab.focus\",\"tab\":{d}}}", .{t2.tab}), &out);
    try std.testing.expectEqual(t2.tab, h.a.active);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"send\",\"tab\":{d},\"text\":\"ls\",\"enter\":true}}", .{t1.tab}), &out);
    try std.testing.expectEqualStrings("ls<return>", h.sent.items);
    try std.testing.expectEqual(t1.pane, h.sent_pane);
    // A pane id works too, and a shell of the bottom panel is a pane.
    const shell = try h.a.newShell(null);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":3,\"cmd\":\"send\",\"pane\":{d},\"text\":\"x\"}}", .{shell}), &out);
    try std.testing.expectEqual(shell, h.sent_pane);
    try expectReply(&h, "{\"id\":4,\"cmd\":\"send\",\"pane\":424242,\"text\":\"x\"}", "{\"id\":4,\"ok\":false,\"error\":\"no such pane\"}");
    try expectReply(&h, "{\"id\":5,\"cmd\":\"send\",\"pane\":1}", "{\"id\":5,\"ok\":false,\"error\":\"no text given\"}");
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":6,\"cmd\":\"tab.close\",\"tab\":{d}}}", .{t1.tab}), &out);
    try std.testing.expectEqual(@as(usize, 1), h.a.tabCount());
}

test "ls lists windows, tabs, groups, folder and panel" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t1 = try h.a.newTab(.{ .cwd = "/tmp/a" });
    const t2 = try h.a.newTab(.{ .cwd = "/tmp/b" });
    _ = try h.a.groupOnto(t2.tab, t1.tab);
    try h.a.setFolder("/tmp/a");
    try h.a.setUserTitle(t1.tab, "build \"x\"");
    _ = try h.a.newShell("/tmp/a");
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, "{\"id\":9,\"cmd\":\"ls\"}", &out);
    // The whole reply is valid JSON with the fields scripts rely on.
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const Tab = struct { id: u64, title: []const u8, active: bool, badge: bool, group: ?u64, cwd: ?[]const u8, panes: []const u64 };
    const Shell = struct { pane: u64, title: []const u8 };
    const W = struct { id: u64, key: bool, folder: ?[]const u8, active_tab: u64, tabs: []const Tab, groups: []const struct { id: u64, name: []const u8, tabs: []const u64 }, panel: struct { visible: bool, shells: []const Shell } };
    const R = struct { id: i64, ok: bool, windows: []const W };
    const r = try std.json.parseFromSliceLeaky(R, arena.allocator(), out.bytes(), .{ .ignore_unknown_fields = true });
    try std.testing.expect(r.ok and r.id == 9);
    try std.testing.expectEqual(@as(usize, 2), r.windows.len);
    const w = r.windows[0];
    try std.testing.expectEqualStrings("/tmp/a", w.folder.?);
    try std.testing.expectEqual(@as(usize, 2), w.tabs.len);
    try std.testing.expectEqualStrings("build \"x\"", w.tabs[0].title);
    try std.testing.expect(w.tabs[0].group != null and w.tabs[0].group.? == w.groups[0].id);
    try std.testing.expectEqual(@as(usize, 1), w.tabs[0].panes.len);
    try std.testing.expect(w.panel.visible and w.panel.shells.len == 1);
    try std.testing.expect(r.windows[1].folder == null);
}

test "theme and reload commands" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    try expectReply(&h, "{\"id\":1,\"cmd\":\"theme.ls\"}", "{\"id\":1,\"ok\":true,\"themes\":[\"Dracula\",\"Nord\"]}");
    try expectReply(&h, "{\"id\":2,\"cmd\":\"theme.current\"}", "{\"id\":2,\"ok\":true,\"theme\":null}");
    try expectReply(&h, "{\"id\":3,\"cmd\":\"theme.set\",\"name\":\"Nord\"}", "{\"id\":3,\"ok\":true,\"theme\":\"Nord\"}");
    try expectReply(&h, "{\"id\":4,\"cmd\":\"theme.current\"}", "{\"id\":4,\"ok\":true,\"theme\":\"Nord\"}");
    try expectReply(&h, "{\"id\":5,\"cmd\":\"theme.set\",\"name\":\"Nope\"}", "{\"id\":5,\"ok\":false,\"error\":\"no such theme\"}");
    // A line break in a name must never reach the config file, even if the list had it.
    try expectReply(&h, "{\"id\":6,\"cmd\":\"theme.set\",\"name\":\"Nord\\nbogus = 1\"}", "{\"id\":6,\"ok\":false,\"error\":\"the name has a line break in it\"}");
    try expectReply(&h, "{\"id\":7,\"cmd\":\"theme.set\"}", "{\"id\":7,\"ok\":false,\"error\":\"no theme name given\"}");
    try expectReply(&h, "{\"id\":8,\"cmd\":\"reload\"}", "{\"id\":8,\"ok\":true}");
    try std.testing.expectEqual(@as(u32, 1), h.reloads);
}

test "folder.open and events" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    try expectReply(&h, "{\"id\":1,\"cmd\":\"folder.open\",\"path\":\"/x/a\"}", "{\"id\":1,\"ok\":true,\"window\":1,\"created\":false}");
    try expectReply(&h, "{\"id\":2,\"cmd\":\"folder.open\",\"path\":\"rel\"}", "{\"id\":2,\"ok\":false,\"error\":\"the path must be absolute\"}");
    try expectReply(&h, "{\"id\":3,\"cmd\":\"folder.open\"}", "{\"id\":3,\"ok\":false,\"error\":\"no path given\"}");
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    try std.testing.expectEqual(Outcome.subscribe, call(&h, "{\"id\":4,\"cmd\":\"events\"}", &out));
    try std.testing.expectEqualStrings("{\"id\":4,\"ok\":true,\"events\":true}", out.bytes());
    try std.testing.expectEqual(Outcome.reply, call(&h, "{\"id\":4,\"cmd\":\"ping\"}", &out));
}

test "tab.move by position, step, into a group and out" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t1 = try h.a.newTab(.{ .where = .end });
    const t2 = try h.a.newTab(.{ .where = .end });
    const t3 = try h.a.newTab(.{ .where = .end });
    var buf: [200]u8 = undefined;
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"tab.move\",\"tab\":{d},\"to\":3}}", .{t1.tab}), &out);
    try std.testing.expectEqual(@as(?usize, 2), h.a.flatIndex(t1.tab));
    try std.testing.expectEqual(@as(?usize, 0), h.a.flatIndex(t2.tab));
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"tab.move\",\"tab\":{d},\"by\":-2}}", .{t1.tab}), &out);
    try std.testing.expectEqual(@as(?usize, 0), h.a.flatIndex(t1.tab));
    // Into a group, then out again.
    const gid = try h.a.groupTab(t2.tab);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":3,\"cmd\":\"tab.move\",\"tab\":{d},\"group\":{d}}}", .{ t3.tab, gid }), &out);
    try std.testing.expectEqual(gid, h.a.groupOf(t3.tab).?);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":4,\"cmd\":\"tab.move\",\"tab\":{d},\"out\":true}}", .{t3.tab}), &out);
    try std.testing.expect(h.a.groupOf(t3.tab) == null);
    try std.testing.expect(h.changes >= 4);
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":5,\"cmd\":\"tab.move\",\"tab\":{d}}}", .{t3.tab}), "{\"id\":5,\"ok\":false,\"error\":\"tab move needs --to N, --by N, --group G or --out\"}");
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":6,\"cmd\":\"tab.move\",\"tab\":{d},\"group\":999}}", .{t3.tab}), "{\"id\":6,\"ok\":false,\"error\":\"no such group\"}");
}

test "tab badge, icon and colour" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t = try h.a.newTab(.{});
    var buf: [200]u8 = undefined;
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"tab.badge\",\"tab\":{d}}}", .{t.tab}), &out);
    try std.testing.expect(h.a.tab(t.tab).?.badge);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"tab.badge\",\"tab\":{d},\"on\":false}}", .{t.tab}), &out);
    try std.testing.expect(!h.a.tab(t.tab).?.badge);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":3,\"cmd\":\"tab.icon\",\"tab\":{d},\"value\":\"rocket\"}}", .{t.tab}), &out);
    try std.testing.expectEqualStrings("rocket", h.a.tab(t.tab).?.icon.?);
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":4,\"cmd\":\"tab.icon\",\"tab\":{d},\"value\":\"img:../../x\"}}", .{t.tab}), "{\"id\":4,\"ok\":false,\"error\":\"the value has a line break, is too long, or is reserved\"}");
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":5,\"cmd\":\"tab.icon\",\"tab\":{d},\"clear\":true}}", .{t.tab}), &out);
    try std.testing.expect(h.a.tab(t.tab).?.icon == null);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":6,\"cmd\":\"tab.color\",\"tab\":{d},\"color\":5}}", .{t.tab}), &out);
    try std.testing.expectEqual(@as(?u8, 5), h.a.tab(t.tab).?.color);
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":7,\"cmd\":\"tab.color\",\"tab\":{d},\"color\":8}}", .{t.tab}), "{\"id\":7,\"ok\":false,\"error\":\"the colour is a number from 0 to 7\"}");
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":8,\"cmd\":\"tab.color\",\"tab\":{d},\"clear\":true}}", .{t.tab}), &out);
    try std.testing.expect(h.a.tab(t.tab).?.color == null);
}

test "group commands" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t1 = try h.a.newTab(.{ .where = .end });
    const t2 = try h.a.newTab(.{ .where = .end });
    var buf: [200]u8 = undefined;
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"group.new\",\"tab\":{d},\"name\":\"work\",\"color\":3}}", .{t1.tab}), &out);
    const gid = h.a.groupOf(t1.tab).?;
    try std.testing.expectEqualStrings("work", h.a.group(gid).?.name);
    try std.testing.expectEqual(@as(u8, 3), h.a.group(gid).?.color);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"group.add\",\"group\":{d},\"tab\":{d}}}", .{ gid, t2.tab }), &out);
    try std.testing.expectEqual(gid, h.a.groupOf(t2.tab).?);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":3,\"cmd\":\"group.rename\",\"group\":{d},\"name\":\"play\"}}", .{gid}), &out);
    try std.testing.expectEqualStrings("play", h.a.group(gid).?.name);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":4,\"cmd\":\"group.fold\",\"group\":{d}}}", .{gid}), &out);
    try std.testing.expect(h.a.group(gid).?.folded);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":5,\"cmd\":\"group.unfold\",\"group\":{d}}}", .{gid}), &out);
    try std.testing.expect(!h.a.group(gid).?.folded);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":6,\"cmd\":\"group.icon\",\"group\":{d},\"value\":\"x\"}}", .{gid}), &out);
    try std.testing.expectEqualStrings("x", h.a.group(gid).?.icon.?);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":7,\"cmd\":\"group.remove\",\"tab\":{d}}}", .{t2.tab}), &out);
    try std.testing.expect(h.a.groupOf(t2.tab) == null);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":8,\"cmd\":\"group.ungroup\",\"group\":{d}}}", .{gid}), &out);
    try std.testing.expect(h.a.group(gid) == null);
    try expectReply(&h, "{\"id\":9,\"cmd\":\"group.rename\",\"group\":77,\"name\":\"a\"}", "{\"id\":9,\"ok\":false,\"error\":\"no such group\"}");
    try expectReply(&h, "{\"id\":10,\"cmd\":\"group.rename\"}", "{\"id\":10,\"ok\":false,\"error\":\"no group given\"}");
}

test "notify, agent.start and history" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t = try h.a.newTab(.{});
    var buf: [200]u8 = undefined;
    _ = try std.fmt.bufPrint(&buf, "", .{});
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"notify\",\"from\":{d},\"title\":\"done\"}}", .{t.tab}), &out);
    try std.testing.expectEqualStrings("done", h.notified.?);
    try std.testing.expectEqual(t.tab, h.notified_tab);
    try expectReply(&h, "{\"id\":2,\"cmd\":\"notify\"}", "{\"id\":2,\"ok\":false,\"error\":\"no title given\"}");
    _ = call(&h, "{\"id\":3,\"cmd\":\"agent.start\",\"provider\":\"claude\",\"value\":\"abc-1\",\"cwd\":\"/tmp\"}", &out);
    try std.testing.expectEqualStrings("claude:abc-1", h.agent.?);
    try expectReply(&h, "{\"id\":4,\"cmd\":\"agent.start\",\"provider\":\"gpt\"}", "{\"id\":4,\"ok\":false,\"error\":\"the provider is claude, kiro or codex\"}");
    try expectReply(&h, "{\"id\":5,\"cmd\":\"agent.start\",\"provider\":\"kiro\",\"value\":\"a;rm\"}", "{\"id\":5,\"ok\":false,\"error\":\"the value has a line break, is too long, or is reserved\"}");
    try expectReply(&h, "{\"id\":6,\"cmd\":\"history\"}", "{\"id\":6,\"ok\":true,\"sessions\":[{\"provider\":\"claude\",\"id\":\"abc-1\",\"title\":\"Fix \\\"it\\\"\",\"folder\":\"/x\",\"updated\":5}]}");
}

test "a tab can be picked by its title" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t1 = try h.a.newTab(.{ .where = .end });
    const t2 = try h.b.newTab(.{ .where = .end });
    try h.a.setUserTitle(t1.tab, "Build");
    try h.b.setUserTitle(t2.tab, "tests");
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, "{\"id\":1,\"cmd\":\"tab.color\",\"match\":\"build\",\"color\":2}", &out);
    try std.testing.expectEqual(@as(?u8, 2), h.a.tab(t1.tab).?.color);
    _ = call(&h, "{\"id\":2,\"cmd\":\"send\",\"match\":\"TESTS\",\"text\":\"ls\"}", &out);
    try std.testing.expectEqual(t2.pane, h.sent_pane);
    try expectReply(&h, "{\"id\":3,\"cmd\":\"tab.focus\",\"match\":\"nothing\"}", "{\"id\":3,\"ok\":false,\"error\":\"no tab has that title\"}");
    // Two tabs with one title: no guess.
    const t3 = try h.b.newTab(.{ .where = .end });
    try h.b.setUserTitle(t3.tab, "Build");
    try expectReply(&h, "{\"id\":4,\"cmd\":\"tab.focus\",\"match\":\"build\"}", "{\"id\":4,\"ok\":false,\"error\":\"more than one tab has that title; use its id\"}");
    // An id wins over a title.
    var buf: [120]u8 = undefined;
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":5,\"cmd\":\"tab.focus\",\"tab\":{d},\"match\":\"build\"}}", .{t1.tab}), &out);
    try std.testing.expectEqual(t1.tab, h.a.active);
}

test "board commands: new, section, attach, file, undo, detach" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const term = try h.a.newTab(.{ .where = .end });
    var buf: [240]u8 = undefined;
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    _ = call(&h, "{\"id\":1,\"cmd\":\"board.new\",\"name\":\"ops\",\"focus\":true}", &out);
    const board = h.a.active;
    try std.testing.expect(h.a.tab(board).?.isBoard());
    var sids: std.ArrayList(u64) = .empty;
    defer sids.deinit(std.testing.allocator);
    try h.a.tab(board).?.panes.sectionIds(&sids);
    try std.testing.expectEqualStrings("ops", h.a.tab(board).?.panes.findSection(sids.items[0]).?.name);
    // a second section, below, named
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"board.section.new\",\"tab\":{d},\"value\":\"down\",\"name\":\"Review\"}}", .{board}), &out);
    sids.clearRetainingCapacity();
    try h.a.tab(board).?.panes.sectionIds(&sids);
    try std.testing.expectEqual(@as(usize, 2), sids.items.len);
    try std.testing.expectEqualStrings("Review", h.a.tab(board).?.panes.findSection(sids.items[1]).?.name);
    // undo takes it away again, redo brings it back
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":3,\"cmd\":\"board.undo\",\"tab\":{d}}}", .{board}), &out);
    sids.clearRetainingCapacity();
    try h.a.tab(board).?.panes.sectionIds(&sids);
    try std.testing.expectEqual(@as(usize, 1), sids.items.len);
    var want: [80]u8 = undefined;
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":4,\"cmd\":\"board.redo\",\"tab\":{d}}}", .{board}), try std.fmt.bufPrint(&want, "{{\"id\":4,\"ok\":true,\"tab\":{d}}}", .{board}));
    // a plain tab is no board
    try expectReply(&h, try std.fmt.bufPrint(&buf, "{{\"id\":5,\"cmd\":\"board.undo\",\"tab\":{d}}}", .{term.tab}), "{\"id\":5,\"ok\":false,\"error\":\"that tab is not a board (or is a board where a plain tab is needed)\"}");
    // a file goes into the board's empty tile
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":6,\"cmd\":\"file.open\",\"board\":{d},\"path\":\"/tmp/x.txt\"}}", .{board}), &out);
    var leaves: std.ArrayList(u64) = .empty;
    defer leaves.deinit(std.testing.allocator);
    try h.a.tab(board).?.panes.leaves(&leaves);
    try std.testing.expectEqual(panes_kind_file, h.a.paneRef(leaves.items[0]).?.kind);
    // the terminal tab attaches into the first section and detaches again
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":7,\"cmd\":\"board.attach\",\"tab\":{d},\"board\":{d},\"section\":{d}}}", .{ term.tab, board, sids.items[0] }), &out);
    try std.testing.expectEqual(board, h.a.tabOfPane(term.pane).?);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":8,\"cmd\":\"board.detach\",\"tab\":{d},\"pane\":{d}}}", .{ board, term.pane }), &out);
    try std.testing.expect(h.a.tabOfPane(term.pane).? != board);
    try expectReply(&h, "{\"id\":9,\"cmd\":\"file.open\",\"path\":\"rel.txt\"}", "{\"id\":9,\"ok\":false,\"error\":\"the path must be absolute\"}");
}

const panes_kind_file = @import("../model/panes.zig").Kind.file;

test "agent.status and agent.resume validate and reach the host" {
    var h = FakeHost.init(std.testing.allocator);
    defer h.deinit();
    const t = try h.a.newTab(.{ .focus = true, .where = .end });
    var out = Out.init(std.testing.allocator);
    defer out.deinit();
    var buf: [256]u8 = undefined;
    const pane = h.a.tab(t.tab).?.active_pane;
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":1,\"cmd\":\"agent.status\",\"from\":{d},\"pane\":{d},\"value\":\"needs-you\",\"text\":\"approve?\"}}", .{ t.tab, pane }), &out);
    try std.testing.expectEqual(reported.State.needs_you, h.status.?);
    try std.testing.expectEqual(pane, h.status_pane);
    try std.testing.expectEqualStrings("approve?", h.status_text[0..h.status_text_len]);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":2,\"cmd\":\"agent.status\",\"from\":{d},\"clear\":true}}", .{t.tab}), &out);
    try std.testing.expect(h.status == null);
    var bb: [160]u8 = undefined;
    try expectReply(&h, try std.fmt.bufPrint(&bb, "{{\"id\":3,\"cmd\":\"agent.status\",\"pane\":{d},\"value\":\"busy\"}}", .{pane}), "{\"id\":3,\"ok\":false,\"error\":\"the state is working, needs-you, done or idle (or clear)\"}");
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":4,\"cmd\":\"agent.resume\",\"from\":{d},\"value\":\"nvim -S s.vim\"}}", .{t.tab}), &out);
    try std.testing.expectEqualStrings("nvim -S s.vim", h.resume_cmd.?);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":5,\"cmd\":\"agent.resume\",\"from\":{d},\"clear\":true}}", .{t.tab}), &out);
    try std.testing.expect(h.resume_cmd == null);
    _ = call(&h, try std.fmt.bufPrint(&buf, "{{\"id\":6,\"cmd\":\"agent.resume\",\"from\":{d},\"value\":\"a\\nb\"}}", .{t.tab}), &out);
    try std.testing.expect(h.resume_cmd == null);
}
