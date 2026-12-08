//! The `meow` command: parses the command line into one request, sends it over the socket and
//! prints the reply. The same binary as the app (DESIGN section 7); it never loads AppKit or Ghostty.
//!
//!   meow ls [--json]
//!   meow tab new [--cwd D] [--title T] [--window W] [--focus] [-- cmd args...]
//!   meow tab focus|close [ID]        meow tab rename [ID] TITLE
//!   meow send [ID] TEXT [--enter] [--pane P]
//!   meow tab move [ID] --to N | --by N | --group G | --out
//!   meow tab badge [ID] [on|off]     meow tab icon [ID] TEXT|none     meow tab color [ID] 0-7|none
//!   meow group new|add|remove|rename|color|icon|fold|unfold|ungroup ...
//!   meow notify TITLE [BODY] [--tab ID]
//!   meow agent claude|kiro|codex [--resume ID] [--cwd D]     meow history [--json]
//!   meow status working|needs-you|done|idle [TEXT] | clear     meow resume set COMMAND... | clear
//!   meow theme ls|current|set NAME   meow reload   meow open DIR   meow events [--type T]
//!
//! A command without an ID acts on the tab it runs in (MEOWTERM_TAB). `--json` prints the raw reply.
const std = @import("std");
const sys = @import("sys.zig");
const proto = @import("protocol.zig");
const paths = @import("../app/paths.zig");
const Out = proto.Out;

pub const Env = struct {
    tab: ?u64 = null,
    pane: ?u64 = null,
    /// The directory `meow` runs in: the default for a new tab.
    cwd: []const u8 = "",

    pub fn fromProcess(buf: []u8) Env {
        var e = Env{};
        if (std.c.getenv("MEOWTERM_TAB")) |t| e.tab = std.fmt.parseInt(u64, std.mem.span(t), 10) catch null;
        if (std.c.getenv("MEOWTERM_PANE")) |t| e.pane = std.fmt.parseInt(u64, std.mem.span(t), 10) catch null;
        if (sys.getcwd(buf.ptr, buf.len)) |p| e.cwd = std.mem.span(@as([*:0]const u8, @ptrCast(p)));
        return e;
    }
};

pub const Kind = enum { ls, tab_new, silent, theme_ls, theme_current, open, events, ping, history };

pub const Plan = struct {
    kind: Kind,
    /// One request line, without the newline.
    request: []const u8,
    json: bool = false,
    only: ?[]const u8 = null,
};

pub const usage =
    \\usage: meow <command>
    \\  ls [--json]                                 windows, tabs, groups
    \\  tab new [--cwd D] [--title T] [--window W] [--focus] [-- cmd args]
    \\  tab focus [ID]       tab close [ID]       tab rename [ID] TITLE
    \\  tab move [ID] --to N | --by N | --group G | --out
    \\  tab badge [ID] [on|off]    tab icon [ID] TEXT|none    tab color [ID] 0-7|none
    \\  group new [ID] [NAME] [--color N]     group add G [ID]     group remove [ID]
    \\  group rename G NAME    group color G N    group icon G TEXT|none
    \\  group fold G    group unfold G    group ungroup G
    \\  board new [NAME]    board ls    board attach [ID] --board B [--section S]    board detach [--pane P]
    \\  board undo|redo    board section new [NAME] [--right|--down] [--near S]    board section rename S NAME    board section remove S
    \\  file PATH [--board B [--section S]]         open a file in a tab, or in a board's empty tile
    \\  notify TITLE [BODY] [--tab ID]        post a notification that selects the tab when clicked
    \\  agent claude|kiro|codex [--resume ID] [--cwd D]   open a tab and start the agent
    \\  history [--json]                      list agent sessions
    \\  status working|needs-you|done|idle [TEXT]   report this pane's state (clear: back to detection)
    \\  resume set COMMAND... | clear                the line to run again here after a restart (asks once)
    \\  send [ID] TEXT [--enter] [--pane P]         type text into a tab's pane
    \\  theme ls | current | set NAME
    \\  reload                                      reload both config files
    \\  open DIR                                    open or focus a folder's window
    \\  events [--type T]                           stream events, one JSON line each
    \\  ping
    \\A tab is an id or @TITLE (the tab with that title). events --type takes one name or a,b.
    \\Add --json to print the raw reply. Without an ID a command acts on $MEOWTERM_TAB.
    \\
;

/// A tab argument: a number is an id, `@NAME` picks the tab whose title is NAME.
fn isTabArg(s: []const u8) bool {
    return parseId(s) != null or (s.len > 1 and s[0] == '@');
}

fn tabArg(b: *Builder, s: []const u8, err: *[]const u8) !void {
    if (s.len > 1 and s[0] == '@') return b.string("match", s[1..]);
    try b.num("tab", parseId(s) orelse return fail(err, "the tab is a number, or @TITLE"));
}

fn parseId(s: []const u8) ?u64 {
    return std.fmt.parseInt(u64, s, 10) catch null;
}

const Builder = struct {
    o: Out,

    fn begin(arena: std.mem.Allocator, cmd: []const u8, env: Env) !Builder {
        var b = Builder{ .o = Out.init(arena) };
        try b.o.raw("{\"id\":1,\"cmd\":");
        try b.o.str(cmd);
        if (env.tab) |t| {
            try b.o.key("from");
            try b.o.int(t);
        }
        return b;
    }

    fn num(self: *Builder, name: []const u8, n: u64) !void {
        try self.o.key(name);
        try self.o.int(n);
    }

    fn string(self: *Builder, name: []const u8, s: []const u8) !void {
        try self.o.key(name);
        try self.o.str(s);
    }

    fn flag(self: *Builder, name: []const u8) !void {
        try self.o.key(name);
        try self.o.raw("true");
    }

    fn done(self: *Builder) ![]const u8 {
        try self.o.raw("}");
        return self.o.bytes();
    }
};

/// Turns a command line (without the program name) into a plan. On failure returns null and sets
/// `err` to what to print.
pub fn plan(arena: std.mem.Allocator, args: []const []const u8, env: Env, err: *[]const u8) ?Plan {
    return planInner(arena, args, env, err) catch |e| {
        if (e == error.Usage) return null;
        err.* = @errorName(e);
        return null;
    };
}

fn fail(err: *[]const u8, msg: []const u8) error{Usage} {
    err.* = msg;
    return error.Usage;
}

fn planInner(arena: std.mem.Allocator, args_in: []const []const u8, env: Env, err: *[]const u8) !Plan {
    // Global flag: --json anywhere before a `--`.
    var json = false;
    var list: std.ArrayList([]const u8) = .empty;
    var after_dd = false;
    for (args_in) |a| {
        if (!after_dd and std.mem.eql(u8, a, "--json")) {
            json = true;
            continue;
        }
        if (std.mem.eql(u8, a, "--")) after_dd = true;
        try list.append(arena, a);
    }
    const args = list.items;
    if (args.len == 0) return fail(err, "no command given");
    const c0 = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, c0, "ls")) {
        if (rest.len != 0) return fail(err, "ls takes no arguments");
        var b = try Builder.begin(arena, "ls", env);
        return .{ .kind = .ls, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, c0, "ping")) {
        var b = try Builder.begin(arena, "ping", env);
        return .{ .kind = .ping, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, c0, "reload")) {
        var b = try Builder.begin(arena, "reload", env);
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, c0, "tab")) return planTab(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "send")) return planSend(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "group")) return planGroup(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "board")) return planBoard(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "file")) return planFile(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "notify")) return planNotify(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "agent")) return planAgent(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "status")) return planStatus(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "resume")) return planResume(arena, rest, env, json, err);
    if (std.mem.eql(u8, c0, "history")) {
        if (rest.len != 0) return fail(err, "history takes no arguments");
        var b = try Builder.begin(arena, "history", env);
        return .{ .kind = .history, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, c0, "theme")) {
        if (rest.len == 0) return fail(err, "theme needs ls, current or set NAME");
        const v = rest[0];
        if (std.mem.eql(u8, v, "ls") and rest.len == 1) {
            var b = try Builder.begin(arena, "theme.ls", env);
            return .{ .kind = .theme_ls, .request = try b.done(), .json = json };
        }
        if (std.mem.eql(u8, v, "current") and rest.len == 1) {
            var b = try Builder.begin(arena, "theme.current", env);
            return .{ .kind = .theme_current, .request = try b.done(), .json = json };
        }
        if (std.mem.eql(u8, v, "set")) {
            if (rest.len != 2) return fail(err, "theme set takes one name");
            var b = try Builder.begin(arena, "theme.set", env);
            try b.string("name", rest[1]);
            return .{ .kind = .silent, .request = try b.done(), .json = json };
        }
        return fail(err, "theme needs ls, current or set NAME");
    }
    if (std.mem.eql(u8, c0, "open")) {
        if (rest.len != 1) return fail(err, "open takes one folder");
        var b = try Builder.begin(arena, "folder.open", env);
        try b.string("path", try absolute(arena, rest[0], env, err));
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, c0, "events")) {
        var only: ?[]const u8 = null;
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            if (std.mem.eql(u8, rest[i], "--type") and i + 1 < rest.len) {
                i += 1;
                only = rest[i];
            } else return fail(err, "events takes only --type NAME");
        }
        var b = try Builder.begin(arena, "events", env);
        // The app sends only these events (`a,b` for several); nothing is filtered here.
        if (only) |t| try b.string("value", t);
        return .{ .kind = .events, .request = try b.done(), .json = json, .only = only };
    }
    return fail(err, "unknown command");
}

/// A folder argument as an absolute path. `realpath` resolves `.`, `..` and links; a path that is
/// not a folder is an error here so the message is the client's, not the app's.
pub fn absolute(arena: std.mem.Allocator, p: []const u8, env: Env, err: *[]const u8) ![]const u8 {
    const joined = if (p.len > 0 and p[0] == '/') p else try std.fmt.allocPrint(arena, "{s}/{s}", .{ env.cwd, p });
    const z = try arena.dupeSentinel(u8, joined, 0);
    var buf: [1024]u8 = undefined;
    const real = sys.realpath(z, &buf) orelse return fail(err, "no such folder");
    const out = try arena.dupe(u8, std.mem.span(real));
    const oz = try arena.dupeSentinel(u8, out, 0);
    if (!sys.isDir(oz)) return fail(err, "not a folder");
    return out;
}

fn planTab(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    if (rest.len == 0) return fail(err, "tab needs new, focus, close or rename");
    const verb = rest[0];
    const a = rest[1..];
    if (std.mem.eql(u8, verb, "new")) {
        var b = try Builder.begin(arena, "tab.new", env);
        // Run from a MeowTerm tab, the new tab starts where meow runs. Run from elsewhere, no cwd is
        // sent and the app uses the window's folder, then the default-folder setting.
        var cwd: []const u8 = if (env.tab != null) env.cwd else "";
        var i: usize = 0;
        var cmd: []const []const u8 = &.{};
        while (i < a.len) : (i += 1) {
            const x = a[i];
            if (std.mem.eql(u8, x, "--")) {
                cmd = a[i + 1 ..];
                break;
            } else if (std.mem.eql(u8, x, "--focus")) {
                try b.flag("focus");
            } else if (std.mem.eql(u8, x, "--cwd") and i + 1 < a.len) {
                i += 1;
                cwd = try absolute(arena, a[i], env, err);
            } else if (std.mem.eql(u8, x, "--title") and i + 1 < a.len) {
                i += 1;
                try b.string("title", a[i]);
            } else if (std.mem.eql(u8, x, "--window") and i + 1 < a.len) {
                i += 1;
                try b.num("window", parseId(a[i]) orelse return fail(err, "--window needs a number"));
            } else return fail(err, "tab new: unknown option (a command goes after --)");
        }
        if (cwd.len > 0) try b.string("cwd", cwd);
        if (cmd.len > 0) {
            try b.o.key("command");
            try b.o.raw("[");
            for (cmd, 0..) |w, k| {
                if (k > 0) try b.o.raw(",");
                try b.o.str(w);
            }
            try b.o.raw("]");
        }
        return .{ .kind = .tab_new, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, verb, "focus") or std.mem.eql(u8, verb, "close")) {
        if (a.len > 1) return fail(err, "too many arguments");
        var b = try Builder.begin(arena, if (verb[0] == 'f') "tab.focus" else "tab.close", env);
        if (a.len == 1) try tabArg(&b, a[0], err);
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, verb, "rename")) {
        var b = try Builder.begin(arena, "tab.rename", env);
        switch (a.len) {
            1 => try b.string("title", a[0]),
            2 => {
                try tabArg(&b, a[0], err);
                try b.string("title", a[1]);
            },
            else => return fail(err, "tab rename takes [ID] TITLE"),
        }
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, verb, "move")) {
        var b = try Builder.begin(arena, "tab.move", env);
        var i: usize = 0;
        while (i < a.len) : (i += 1) {
            const x = a[i];
            if (std.mem.eql(u8, x, "--out")) {
                try b.flag("out");
            } else if (std.mem.eql(u8, x, "--to") and i + 1 < a.len) {
                i += 1;
                try b.num("to", parseId(a[i]) orelse return fail(err, "--to needs a position, 1 or more"));
            } else if (std.mem.eql(u8, x, "--by") and i + 1 < a.len) {
                i += 1;
                const n = std.fmt.parseInt(i64, a[i], 10) catch return fail(err, "--by needs a number, negative moves up");
                try b.o.key("by");
                try b.o.int(n);
            } else if (std.mem.eql(u8, x, "--group") and i + 1 < a.len) {
                i += 1;
                try b.num("group", parseId(a[i]) orelse return fail(err, "--group needs a group id"));
            } else if (i == 0 and x.len > 0 and x[0] != '-') {
                try tabArg(&b, x, err);
            } else return fail(err, "tab move takes [ID] and one of --to N, --by N, --group G, --out");
        }
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, verb, "badge")) {
        var b = try Builder.begin(arena, "tab.badge", env);
        try optTabThen(&b, a, err, struct {
            fn f(bb: *Builder, w: []const u8, e: *[]const u8) !void {
                const on = if (std.mem.eql(u8, w, "on")) true else if (std.mem.eql(u8, w, "off")) false else return fail(e, "tab badge takes on or off");
                try bb.o.key("on");
                try bb.o.boolean(on);
            }
        }.f, false);
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, verb, "icon")) {
        var b = try Builder.begin(arena, "tab.icon", env);
        try optTabThen(&b, a, err, valueOrNone, true);
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    if (std.mem.eql(u8, verb, "color")) {
        var b = try Builder.begin(arena, "tab.color", env);
        try optTabThen(&b, a, err, colorOrNone, true);
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    return fail(err, "tab needs new, focus, close, rename, move, badge, icon or color");
}

fn valueOrNone(b: *Builder, w: []const u8, _: *[]const u8) !void {
    if (std.mem.eql(u8, w, "none")) return b.flag("clear");
    try b.string("value", w);
}

fn colorOrNone(b: *Builder, w: []const u8, err: *[]const u8) !void {
    if (std.mem.eql(u8, w, "none")) return b.flag("clear");
    const n = std.fmt.parseInt(u8, w, 10) catch return fail(err, "the colour is a number from 0 to 7, or none");
    try b.num("color", n);
}

/// `[ID] WORD`: with two words the first is a tab id; `required` says whether WORD may be missing.
fn optTabThen(b: *Builder, a: []const []const u8, err: *[]const u8, comptime then: anytype, comptime required: bool) !void {
    switch (a.len) {
        0 => if (required) return fail(err, "a value is needed"),
        1 => if (!required and isTabArg(a[0])) {
            try tabArg(b, a[0], err);
        } else try then(b, a[0], err),
        2 => {
            try tabArg(b, a[0], err);
            try then(b, a[1], err);
        },
        else => return fail(err, "too many arguments"),
    }
}

fn planGroup(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    if (rest.len == 0) return fail(err, "group needs new, add, remove, rename, color, icon, fold, unfold or ungroup");
    const verb = rest[0];
    const a = rest[1..];
    const cmd = try std.fmt.allocPrint(arena, "group.{s}", .{verb});
    var b = try Builder.begin(arena, cmd, env);
    const is = struct {
        fn eq(x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, x, y);
        }
    }.eq;
    if (is(verb, "new")) {
        var i: usize = 0;
        var pos: usize = 0;
        while (i < a.len) : (i += 1) {
            if (is(a[i], "--color") and i + 1 < a.len) {
                i += 1;
                try b.num("color", std.fmt.parseInt(u8, a[i], 10) catch return fail(err, "--color needs a number from 0 to 7"));
            } else if (isTabArg(a[i]) and pos == 0) {
                try tabArg(&b, a[i], err);
                pos += 1;
            } else {
                try b.string("name", a[i]);
                pos += 1;
            }
        }
    } else if (is(verb, "remove")) {
        if (a.len > 1) return fail(err, "group remove takes [ID]");
        if (a.len == 1) try tabArg(&b, a[0], err);
    } else if (is(verb, "add")) {
        if (a.len < 1 or a.len > 2) return fail(err, "group add takes G [ID]");
        try b.num("group", parseId(a[0]) orelse return fail(err, "the group id must be a number"));
        if (a.len == 2) try tabArg(&b, a[1], err);
    } else if (is(verb, "fold") or is(verb, "unfold") or is(verb, "ungroup")) {
        if (a.len != 1) return fail(err, "this group command takes one group id");
        try b.num("group", parseId(a[0]) orelse return fail(err, "the group id must be a number"));
    } else if (is(verb, "rename") or is(verb, "color") or is(verb, "icon")) {
        if (a.len != 2) return fail(err, "this group command takes a group id and a value");
        try b.num("group", parseId(a[0]) orelse return fail(err, "the group id must be a number"));
        if (is(verb, "rename")) try b.string("name", a[1]) else if (is(verb, "color")) try colorOrNone(&b, a[1], err) else try valueOrNone(&b, a[1], err);
    } else return fail(err, "group needs new, add, remove, rename, color, icon, fold, unfold or ungroup");
    return .{ .kind = .silent, .request = try b.done(), .json = json };
}

/// `meow board new|ls|attach|detach|undo|redo|section ...` (the board is the caller's own tab unless `--board` or
/// a tab id says otherwise).
fn planBoard(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    const usage_board = "board needs new, ls, attach, detach, undo, redo or section";
    if (rest.len == 0) return fail(err, usage_board);
    const verb = rest[0];
    const a = rest[1..];
    const is = struct {
        fn eq(x: []const u8, y: []const u8) bool {
            return std.mem.eql(u8, x, y);
        }
    }.eq;
    if (is(verb, "ls")) {
        if (a.len != 0) return fail(err, "board ls takes no arguments");
        // The sections and their panes are part of `ls --json`.
        var b = try Builder.begin(arena, "ls", env);
        return .{ .kind = .ls, .request = try b.done(), .json = true };
    }
    if (is(verb, "new")) {
        var b = try Builder.begin(arena, "board.new", env);
        if (a.len > 1) return fail(err, "board new takes [NAME]");
        if (a.len == 1) try b.string("name", a[0]);
        return .{ .kind = .tab_new, .request = try b.done(), .json = json };
    }
    if (is(verb, "attach")) {
        // board attach [TAB] --board B [--section S]: the tab goes into the board; without --section, a new section.
        var b = try Builder.begin(arena, "board.attach", env);
        var have_board = false;
        var i: usize = 0;
        var pos: usize = 0;
        while (i < a.len) : (i += 1) {
            if (is(a[i], "--board") and i + 1 < a.len) {
                i += 1;
                try b.num("board", parseId(a[i]) orelse return fail(err, "--board needs a number"));
                have_board = true;
            } else if (is(a[i], "--section") and i + 1 < a.len) {
                i += 1;
                try b.num("section", parseId(a[i]) orelse return fail(err, "--section needs a number"));
            } else if (isTabArg(a[i]) and pos == 0) {
                try tabArg(&b, a[i], err);
                pos += 1;
            } else return fail(err, "board attach takes [TAB] --board B [--section S]");
        }
        if (!have_board) return fail(err, "board attach needs --board B");
        return .{ .kind = .tab_new, .request = try b.done(), .json = json };
    }
    if (is(verb, "detach") or is(verb, "undo") or is(verb, "redo")) {
        const cmd = try std.fmt.allocPrint(arena, "board.{s}", .{verb});
        var b = try Builder.begin(arena, cmd, env);
        var i: usize = 0;
        while (i < a.len) : (i += 1) {
            if (is(a[i], "--board") and i + 1 < a.len) {
                i += 1;
                try tabArg(&b, a[i], err);
            } else if (is(verb, "detach") and is(a[i], "--pane") and i + 1 < a.len) {
                i += 1;
                try b.num("pane", parseId(a[i]) orelse return fail(err, "--pane needs a number"));
            } else return fail(err, "this board command takes [--board B]; detach also --pane P");
        }
        return .{ .kind = if (is(verb, "detach")) .tab_new else .silent, .request = try b.done(), .json = json };
    }
    if (is(verb, "section")) {
        if (a.len == 0) return fail(err, "board section needs new, rename or remove");
        const sv = a[0];
        const sa = a[1..];
        const cmd = try std.fmt.allocPrint(arena, "board.section.{s}", .{sv});
        if (!(is(sv, "new") or is(sv, "rename") or is(sv, "remove"))) return fail(err, "board section needs new, rename or remove");
        var b = try Builder.begin(arena, cmd, env);
        var i: usize = 0;
        var pos: usize = 0;
        while (i < sa.len) : (i += 1) {
            if (is(sa[i], "--board") and i + 1 < sa.len) {
                i += 1;
                try tabArg(&b, sa[i], err);
            } else if (is(sv, "new") and (is(sa[i], "--right") or is(sa[i], "--down"))) {
                try b.string("value", sa[i][2..]);
            } else if (is(sv, "new") and is(sa[i], "--near") and i + 1 < sa.len) {
                i += 1;
                try b.num("section", parseId(sa[i]) orelse return fail(err, "--near needs a section id"));
            } else if (is(sv, "new") and pos == 0) {
                try b.string("name", sa[i]);
                pos += 1;
            } else if (!is(sv, "new") and pos == 0) {
                try b.num("section", parseId(sa[i]) orelse return fail(err, "the section id must be a number"));
                pos += 1;
            } else if (is(sv, "rename") and pos == 1) {
                try b.string("name", sa[i]);
                pos += 1;
            } else return fail(err, "board section new [NAME] [--right|--down] [--near S]; rename S NAME; remove S");
        }
        if (is(sv, "rename") and pos != 2) return fail(err, "board section rename takes S NAME");
        if (is(sv, "remove") and pos != 1) return fail(err, "board section remove takes S");
        return .{ .kind = .silent, .request = try b.done(), .json = json };
    }
    return fail(err, usage_board);
}

/// `meow file PATH [--board B [--section S]]`: a file tab, or a file in a board's empty tile.
fn planFile(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    var b = try Builder.begin(arena, "file.open", env);
    var path: ?[]const u8 = null;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (std.mem.eql(u8, rest[i], "--board") and i + 1 < rest.len) {
            i += 1;
            try b.num("board", parseId(rest[i]) orelse return fail(err, "--board needs a number"));
        } else if (std.mem.eql(u8, rest[i], "--section") and i + 1 < rest.len) {
            i += 1;
            try b.num("section", parseId(rest[i]) orelse return fail(err, "--section needs a number"));
        } else if (path == null) path = rest[i] else return fail(err, "file takes PATH [--board B] [--section S]");
    }
    const p = path orelse return fail(err, "file takes PATH [--board B] [--section S]");
    const joined = if (p.len > 0 and p[0] == '/') p else try std.fmt.allocPrint(arena, "{s}/{s}", .{ env.cwd, p });
    try b.string("path", joined);
    return .{ .kind = .tab_new, .request = try b.done(), .json = json };
}

fn planNotify(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    var b = try Builder.begin(arena, "notify", env);
    var pos: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (std.mem.eql(u8, rest[i], "--tab") and i + 1 < rest.len) {
            i += 1;
            try tabArg(&b, rest[i], err);
        } else try pos.append(arena, rest[i]);
    }
    if (pos.items.len < 1 or pos.items.len > 2) return fail(err, "notify takes TITLE [BODY]");
    try b.string("title", pos.items[0]);
    if (pos.items.len == 2) try b.string("text", pos.items[1]);
    return .{ .kind = .silent, .request = try b.done(), .json = json };
}

/// `meow status working|needs-you|done|idle [TEXT]` or `meow status clear`: what the program in this pane is doing.
fn planStatus(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    if (rest.len == 0 or rest.len > 2) return fail(err, "status needs working, needs-you, done, idle or clear, then an optional note");
    var b = try Builder.begin(arena, "agent.status", env);
    if (env.pane) |p| try b.num("pane", p);
    if (std.mem.eql(u8, rest[0], "clear")) {
        if (rest.len != 1) return fail(err, "status clear takes no note");
        try b.flag("clear");
    } else {
        try b.string("value", rest[0]);
        if (rest.len == 2) try b.string("text", rest[1]);
    }
    return .{ .kind = .silent, .request = try b.done(), .json = json };
}

/// `meow resume set COMMAND...` or `meow resume clear`: the line to run again in this pane after a restart.
fn planResume(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    if (rest.len == 0) return fail(err, "resume needs set COMMAND or clear");
    var b = try Builder.begin(arena, "agent.resume", env);
    if (env.pane) |p| try b.num("pane", p);
    if (std.mem.eql(u8, rest[0], "clear") and rest.len == 1) {
        try b.flag("clear");
    } else if (std.mem.eql(u8, rest[0], "set") and rest.len >= 2) {
        try b.string("value", try std.mem.join(arena, " ", rest[1..]));
    } else return fail(err, "resume needs set COMMAND or clear");
    return .{ .kind = .silent, .request = try b.done(), .json = json };
}

fn planAgent(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    if (rest.len == 0 or !(std.mem.eql(u8, rest[0], "claude") or std.mem.eql(u8, rest[0], "kiro") or std.mem.eql(u8, rest[0], "codex"))) return fail(err, "agent needs claude, kiro or codex");
    var b = try Builder.begin(arena, "agent.start", env);
    try b.string("provider", rest[0]);
    var cwd: []const u8 = if (env.tab != null) env.cwd else "";
    var i: usize = 1;
    while (i < rest.len) : (i += 1) {
        if (std.mem.eql(u8, rest[i], "--resume") and i + 1 < rest.len) {
            i += 1;
            try b.string("value", rest[i]);
        } else if (std.mem.eql(u8, rest[i], "--cwd") and i + 1 < rest.len) {
            i += 1;
            cwd = try absolute(arena, rest[i], env, err);
        } else return fail(err, "agent takes --resume ID and --cwd D");
    }
    if (cwd.len > 0) try b.string("cwd", cwd);
    return .{ .kind = .tab_new, .request = try b.done(), .json = json };
}

fn planSend(arena: std.mem.Allocator, rest: []const []const u8, env: Env, json: bool, err: *[]const u8) !Plan {
    var b = try Builder.begin(arena, "send", env);
    var pos: std.ArrayList([]const u8) = .empty;
    var pane: ?u64 = null;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const x = rest[i];
        if (std.mem.eql(u8, x, "--enter") or std.mem.eql(u8, x, "-n")) {
            try b.flag("enter");
        } else if (std.mem.eql(u8, x, "--pane") and i + 1 < rest.len) {
            i += 1;
            pane = parseId(rest[i]) orelse return fail(err, "--pane needs a number");
        } else try pos.append(arena, x);
    }
    switch (pos.items.len) {
        1 => {
            // A pane flag names the target; else the caller's own pane, else its tab.
            if (pane == null) pane = env.pane;
            try b.string("text", pos.items[0]);
        },
        2 => {
            try tabArg(&b, pos.items[0], err);
            try b.string("text", pos.items[1]);
        },
        else => return fail(err, "send takes [ID] TEXT"),
    }
    if (pane) |p| try b.num("pane", p);
    return .{ .kind = .silent, .request = try b.done(), .json = json };
}

// Talking to the server

pub const ConnectError = error{ NoServer, PathTooLong };

pub fn connectTo(path: []const u8) ConnectError!c_int {
    const addr = sys.addrFor(path) orelse return error.PathTooLong;
    const fd = sys.socket(sys.AF_UNIX, sys.SOCK_STREAM, 0);
    if (fd < 0) return error.NoServer;
    if (sys.connect(fd, &addr, @sizeOf(sys.SockAddrUn)) != 0) {
        _ = sys.close(fd);
        return error.NoServer;
    }
    sys.noSigPipe(fd);
    return fd;
}

/// The server's socket file: the support folder.
pub fn serverPath(buf: []u8) ?[]const u8 {
    var db: [600]u8 = undefined;
    const d = paths.supportDir(&db) orelse return null;
    return std.fmt.bufPrint(buf, "{s}/meowterm.sock", .{d}) catch null;
}

/// What a client connects to: $MEOWTERM_SOCKET (set in every MeowTerm shell), else the support folder.
pub fn clientPath(buf: []u8) ?[]const u8 {
    if (std.c.getenv("MEOWTERM_SOCKET")) |p| {
        const s = std.mem.span(p);
        if (s.len > 0 and s.len <= buf.len) {
            @memcpy(buf[0..s.len], s);
            return buf[0..s.len];
        }
    }
    return serverPath(buf);
}

pub const LineReader = struct {
    gpa: std.mem.Allocator,
    fd: c_int,
    acc: std.ArrayList(u8) = .empty,
    /// Bytes of the line returned last, to drop before the next read.
    used: usize = 0,

    pub fn init(gpa: std.mem.Allocator, fd: c_int) LineReader {
        return .{ .gpa = gpa, .fd = fd };
    }

    pub fn deinit(self: *LineReader) void {
        self.acc.deinit(self.gpa);
    }

    /// The next line without its newline, valid until the next call. Null at end of stream.
    pub fn next(self: *LineReader) !?[]const u8 {
        if (self.used > 0) {
            const rest = self.acc.items[self.used..];
            std.mem.copyForwards(u8, self.acc.items[0..rest.len], rest);
            self.acc.items.len = rest.len;
            self.used = 0;
        }
        var chunk: [4096]u8 = undefined;
        while (true) {
            if (std.mem.indexOfScalar(u8, self.acc.items, '\n')) |nl| {
                self.used = nl + 1;
                return self.acc.items[0..nl];
            }
            const n = sys.read(self.fd, &chunk, chunk.len);
            if (n < 0) {
                if (sys.errno() == sys.EINTR) continue;
                return error.ReadFailed;
            }
            if (n == 0) return null;
            try self.acc.appendSlice(self.gpa, chunk[0..@intCast(n)]);
        }
    }
};

/// Where `run` prints.
pub const Sink = struct {
    ctx: ?*anyopaque,
    out: *const fn (ctx: ?*anyopaque, bytes: []const u8) void,
    err: *const fn (ctx: ?*anyopaque, bytes: []const u8) void,
};

const Win = struct {
    id: u64,
    key: bool = false,
    folder: ?[]const u8 = null,
    active_tab: u64 = 0,
    tabs: []const struct { id: u64, title: []const u8, active: bool = false, badge: bool = false, group: ?u64 = null, cwd: ?[]const u8 = null } = &.{},
    panel: struct { visible: bool = false, shells: []const struct { pane: u64, title: []const u8 } = &.{} } = .{},
};

const Rep = struct {
    ok: bool = false,
    @"error": ?[]const u8 = null,
    tab: ?u64 = null,
    themes: ?[]const []const u8 = null,
    theme: ?[]const u8 = null,
    windows: ?[]const Win = null,
    sessions: ?[]const struct { provider: []const u8, id: []const u8, title: []const u8, folder: []const u8 = "", updated: i64 = 0 } = null,
};

fn print(arena: std.mem.Allocator, sink: Sink, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.allocPrint(arena, fmt, args) catch return;
    sink.out(sink.ctx, s);
}

/// Sends the plan's request to the server at `path` and prints the result. Returns the exit code.
pub fn run(gpa: std.mem.Allocator, p: Plan, path: []const u8, sink: Sink) u8 {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const fd = connectTo(path) catch |e| {
        sink.err(sink.ctx, switch (e) {
            error.NoServer => "meow: MeowTerm is not running (no one answers on its socket)\n",
            error.PathTooLong => "meow: the socket path is too long\n",
        });
        return 1;
    };
    defer _ = sys.close(fd);
    const tv = sys.TimeVal{ .sec = 10, .usec = 0 };
    _ = sys.setsockopt(fd, sys.SOL_SOCKET, sys.SO_RCVTIMEO, &tv, @sizeOf(sys.TimeVal));
    const line = std.fmt.allocPrint(arena, "{s}\n", .{p.request}) catch return 1;
    if (!sys.writeAll(fd, line)) {
        sink.err(sink.ctx, "meow: could not send the request\n");
        return 1;
    }
    var rd = LineReader.init(gpa, fd);
    defer rd.deinit();
    const reply = (rd.next() catch null) orelse {
        sink.err(sink.ctx, "meow: no reply from MeowTerm\n");
        return 1;
    };
    const rep = std.json.parseFromSliceLeaky(Rep, arena, reply, .{ .ignore_unknown_fields = true }) catch {
        sink.err(sink.ctx, "meow: the reply was not understood\n");
        return 1;
    };
    if (!rep.ok) {
        print(arena, Sink{ .ctx = sink.ctx, .out = sink.err, .err = sink.err }, "meow: {s}\n", .{rep.@"error" orelse "failed"});
        return 1;
    }
    if (p.json and p.kind != .events) {
        print(arena, sink, "{s}\n", .{reply});
        return 0;
    }
    switch (p.kind) {
        .silent => {},
        .ping => sink.out(sink.ctx, "pong\n"),
        .tab_new => print(arena, sink, "{d}\n", .{rep.tab orelse 0}),
        .theme_ls => for (rep.themes orelse &.{}) |n| print(arena, sink, "{s}\n", .{n}),
        .theme_current => print(arena, sink, "{s}\n", .{rep.theme orelse "(from the Ghostty config)"}),
        .ls => for (rep.windows orelse &.{}) |w| {
            print(arena, sink, "window {d}{s}{s}{s}\n", .{ w.id, if (w.key) " *" else "", if (w.folder != null) "  " else "", w.folder orelse "" });
            for (w.tabs) |t| print(arena, sink, "  {s} {d}  {s}{s}{s}{s}\n", .{
                if (t.id == w.active_tab) "*" else " ",
                t.id,
                t.title,
                if (t.badge) "  [activity]" else "",
                if (t.cwd != null) "  " else "",
                t.cwd orelse "",
            });
            if (w.panel.shells.len > 0) {
                print(arena, sink, "  panel{s}\n", .{if (w.panel.visible) "" else " (hidden)"});
                for (w.panel.shells) |s| print(arena, sink, "    pane {d}  {s}\n", .{ s.pane, s.title });
            }
        },
        .open => {},
        .history => for (rep.sessions orelse &.{}) |h| print(arena, sink, "{s}\t{s}\t{s}\t{s}\n", .{ h.provider, h.id, h.title, h.folder }),
        .events => {
            if (p.json) print(arena, sink, "{s}\n", .{reply});
            const off = sys.TimeVal{ .sec = 0, .usec = 0 };
            _ = sys.setsockopt(fd, sys.SOL_SOCKET, sys.SO_RCVTIMEO, &off, @sizeOf(sys.TimeVal));
            while (rd.next() catch null) |ev| {
                print(arena, sink, "{s}\n", .{ev});
            }
        },
    }
    return 0;
}

// Tests

fn tplan(arena: std.mem.Allocator, args: []const []const u8, env: Env) ?Plan {
    var e: []const u8 = "";
    return plan(arena, args, env, &e);
}

fn tfail(arena: std.mem.Allocator, args: []const []const u8, env: Env) []const u8 {
    var e: []const u8 = "";
    std.testing.expect(plan(arena, args, env, &e) == null) catch unreachable;
    return e;
}

test "commands without an ID use the tab they run in" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env = Env{ .tab = 7, .pane = 8, .cwd = "/work" };
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.rename\",\"from\":7,\"title\":\"build\"}", tplan(a, &.{ "tab", "rename", "build" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.rename\",\"from\":7,\"tab\":3,\"title\":\"x y\"}", tplan(a, &.{ "tab", "rename", "3", "x y" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.focus\",\"from\":7}", tplan(a, &.{ "tab", "focus" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.close\",\"from\":7,\"tab\":12}", tplan(a, &.{ "tab", "close", "12" }, env).?.request);
    // Outside MeowTerm there is no "from".
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.focus\",\"tab\":2}", tplan(a, &.{ "tab", "focus", "2" }, .{}).?.request);
}

test "tab new: cwd defaults to where meow runs, a command goes after --" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env = Env{ .tab = 7, .cwd = "/work" };
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.new\",\"from\":7,\"cwd\":\"/work\",\"command\":[\"sleep\",\"5\"]}", tplan(a, &.{ "tab", "new", "--", "sleep", "5" }, env).?.request);
    const p = tplan(a, &.{ "tab", "new", "--title", "t", "--focus", "--window", "2", "--cwd", "/tmp", "--", "ls", "--json" }, env).?;
    try std.testing.expect(!p.json); // after -- the words belong to the command
    try std.testing.expectEqual(Kind.tab_new, p.kind);
    const R = struct { cmd: []const u8, title: []const u8, focus: bool, window: u64, cwd: []const u8, command: []const []const u8 };
    const r = try std.json.parseFromSliceLeaky(R, a, p.request, .{ .ignore_unknown_fields = true });
    try std.testing.expectEqualStrings("tab.new", r.cmd);
    try std.testing.expect(r.focus and r.window == 2);
    try std.testing.expectEqualStrings("--json", r.command[1]);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "tab", "new", "--bogus" }, env), "unknown option") != null);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "tab", "new", "--window", "x" }, env), "number") != null);
}

test "send: one word is text for the caller's pane, two are an ID and text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env = Env{ .tab = 7, .pane = 8 };
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"send\",\"from\":7,\"enter\":true,\"text\":\"ls\",\"pane\":8}", tplan(a, &.{ "send", "ls", "--enter" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"send\",\"from\":7,\"tab\":3,\"text\":\"ls\"}", tplan(a, &.{ "send", "3", "ls" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"send\",\"from\":7,\"text\":\"ls\",\"pane\":9}", tplan(a, &.{ "send", "--pane", "9", "ls" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{"send"}, env), "send takes") != null);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "send", "x", "y" }, env), "number") != null);
}

test "tab move, badge, icon, colour, group, notify, agent and history" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env = Env{ .tab = 7, .cwd = "/work" };
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.move\",\"from\":7,\"to\":2}", tplan(a, &.{ "tab", "move", "--to", "2" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.move\",\"from\":7,\"tab\":4,\"by\":-1}", tplan(a, &.{ "tab", "move", "4", "--by", "-1" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "tab", "move", "--sideways" }, env), "tab move takes") != null);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.badge\",\"from\":7}", tplan(a, &.{ "tab", "badge" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.badge\",\"from\":7,\"on\":false}", tplan(a, &.{ "tab", "badge", "off" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.badge\",\"from\":7,\"tab\":3,\"on\":true}", tplan(a, &.{ "tab", "badge", "3", "on" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.icon\",\"from\":7,\"value\":\"fire\"}", tplan(a, &.{ "tab", "icon", "fire" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.icon\",\"from\":7,\"tab\":2,\"clear\":true}", tplan(a, &.{ "tab", "icon", "2", "none" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.color\",\"from\":7,\"color\":3}", tplan(a, &.{ "tab", "color", "3" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "tab", "color", "red" }, env), "0 to 7") != null);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"group.new\",\"from\":7,\"tab\":2,\"name\":\"work\",\"color\":1}", tplan(a, &.{ "group", "new", "2", "work", "--color", "1" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"group.add\",\"from\":7,\"group\":9,\"tab\":4}", tplan(a, &.{ "group", "add", "9", "4" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"group.rename\",\"from\":7,\"group\":9,\"name\":\"a b\"}", tplan(a, &.{ "group", "rename", "9", "a b" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"group.icon\",\"from\":7,\"group\":9,\"clear\":true}", tplan(a, &.{ "group", "icon", "9", "none" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"group.fold\",\"from\":7,\"group\":9}", tplan(a, &.{ "group", "fold", "9" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "group", "explode" }, env), "group needs") != null);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"notify\",\"from\":7,\"title\":\"done\",\"text\":\"all green\"}", tplan(a, &.{ "notify", "done", "all green" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{"notify"}, env), "notify takes") != null);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"agent.start\",\"from\":7,\"provider\":\"claude\",\"value\":\"abc\",\"cwd\":\"/work\"}", tplan(a, &.{ "agent", "claude", "--resume", "abc" }, env).?.request);
    try std.testing.expectEqualStrings("agent needs claude, kiro or codex", tfail(a, &.{ "agent", "gpt" }, env));
    try std.testing.expectEqual(Kind.history, tplan(a, &.{"history"}, env).?.kind);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.focus\",\"from\":7,\"match\":\"build\"}", tplan(a, &.{ "tab", "focus", "@build" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"send\",\"from\":7,\"match\":\"build\",\"text\":\"ls\"}", tplan(a, &.{ "send", "@build", "ls" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"events\",\"from\":7,\"value\":\"bell,tab_closed\"}", tplan(a, &.{ "events", "--type", "bell,tab_closed" }, env).?.request);
    // Outside MeowTerm no cwd is sent, so the app picks the window folder or the default folder.
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"tab.new\"}", tplan(a, &.{ "tab", "new" }, .{ .cwd = "/work" }).?.request);
}

test "ls, theme, reload, events, open, and bad input" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env = Env{};
    const ls = tplan(a, &.{ "ls", "--json" }, env).?;
    try std.testing.expect(ls.json and ls.kind == .ls);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"theme.set\",\"name\":\"Gruvbox Dark\"}", tplan(a, &.{ "theme", "set", "Gruvbox Dark" }, env).?.request);
    try std.testing.expectEqual(Kind.theme_ls, tplan(a, &.{ "theme", "ls" }, env).?.kind);
    try std.testing.expectEqual(Kind.theme_current, tplan(a, &.{ "theme", "current" }, env).?.kind);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"reload\"}", tplan(a, &.{"reload"}, env).?.request);
    const ev = tplan(a, &.{ "events", "--type", "command_finished" }, env).?;
    try std.testing.expectEqualStrings("command_finished", ev.only.?);
    const open = tplan(a, &.{ "open", "/tmp" }, env).?;
    try std.testing.expect(std.mem.indexOf(u8, open.request, "\"path\":\"") != null and std.mem.indexOf(u8, open.request, "/tmp") != null);
    try std.testing.expectEqualStrings("no such folder", tfail(a, &.{ "open", "/no/such/folder/anywhere" }, env));
    try std.testing.expectEqualStrings("no command given", tfail(a, &.{}, env));
    try std.testing.expectEqualStrings("unknown command", tfail(a, &.{"frobnicate"}, env));
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "theme", "set" }, env), "one name") != null);
    try std.testing.expect(std.mem.indexOf(u8, tfail(a, &.{ "tab", "rename", "1", "2", "3" }, env), "rename takes") != null);
}

// End to end: the real server and client over a real socket, the dispatcher on a fake host.

const ops = @import("ops.zig");
const server = @import("server.zig");

var e2e_host: ops.FakeHost = undefined;

fn e2eHandler(_: ?*anyopaque, _: c_int, line: []const u8, out: *Out) server.Result {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    return switch (ops.handle(ops.FakeHost, &e2e_host, arena.allocator(), line, out)) {
        .reply => .reply,
        .subscribe => .detach,
    };
}

const Capture = struct {
    out: std.ArrayList(u8) = .empty,
    err: std.ArrayList(u8) = .empty,

    fn sink(self: *Capture) Sink {
        return .{ .ctx = self, .out = putOut, .err = putErr };
    }

    fn putOut(ctx: ?*anyopaque, b: []const u8) void {
        const self: *Capture = @ptrCast(@alignCast(ctx.?));
        self.out.appendSlice(std.testing.allocator, b) catch {};
    }

    fn putErr(ctx: ?*anyopaque, b: []const u8) void {
        const self: *Capture = @ptrCast(@alignCast(ctx.?));
        self.err.appendSlice(std.testing.allocator, b) catch {};
    }

    fn deinit(self: *Capture) void {
        self.out.deinit(std.testing.allocator);
        self.err.deinit(std.testing.allocator);
    }
};

fn exec(args: []const []const u8, env: Env, path: []const u8, cap: *Capture) !u8 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var e: []const u8 = "";
    const p = plan(arena.allocator(), args, env, &e) orelse return error.BadPlan;
    return run(std.testing.allocator, p, path, cap.sink());
}

test "end to end: rename from a tab, list as JSON, ten background tabs, theme, errors" {
    e2e_host = ops.FakeHost.init(std.testing.allocator);
    defer e2e_host.deinit();
    const first = try e2e_host.a.newTab(.{});
    var pb: [104]u8 = undefined;
    const path = std.fmt.bufPrint(&pb, "/tmp/mt-ipc-{d}-e2e/s.sock", .{sys.getpid()}) catch unreachable;
    defer {
        var z: [104:0]u8 = @splat(0);
        @memcpy(z[0..path.len], path);
        _ = sys.unlink(&z);
        const slash = std.mem.lastIndexOfScalar(u8, path, '/').?;
        var d: [104:0]u8 = @splat(0);
        @memcpy(d[0..slash], path[0..slash]);
        _ = sys.rmdir(&d);
    }
    const srv = try server.Server.start(std.testing.allocator, path, e2eHandler, null);
    defer srv.stop();
    const env = Env{ .tab = first.tab, .pane = first.pane, .cwd = "/tmp" };
    var cap = Capture{};
    defer cap.deinit();

    // Check 1: rename the tab I run in, then see it in `ls --json`.
    try std.testing.expectEqual(@as(u8, 0), try exec(&.{ "tab", "rename", "build" }, env, path, &cap));
    try std.testing.expectEqual(@as(u8, 0), try exec(&.{ "ls", "--json" }, env, path, &cap));
    try std.testing.expect(std.mem.indexOf(u8, cap.out.items, "\"title\":\"build\"") != null);
    cap.out.clearRetainingCapacity();
    try std.testing.expectEqual(@as(u8, 0), try exec(&.{"ls"}, env, path, &cap));
    try std.testing.expect(std.mem.indexOf(u8, cap.out.items, "build") != null);
    cap.out.clearRetainingCapacity();

    // Check 2: ten tabs, no focus change.
    for (0..10) |_| try std.testing.expectEqual(@as(u8, 0), try exec(&.{ "tab", "new", "--", "sleep", "5" }, env, path, &cap));
    try std.testing.expectEqual(@as(usize, 11), e2e_host.a.tabCount());
    try std.testing.expectEqual(first.tab, e2e_host.a.active);
    // `tab new` prints the new id, one per line.
    var lines = std.mem.splitScalar(u8, std.mem.trim(u8, cap.out.items, "\n"), '\n');
    var n: usize = 0;
    while (lines.next()) |l| : (n += 1) _ = try std.fmt.parseInt(u64, l, 10);
    try std.testing.expectEqual(@as(usize, 10), n);
    cap.out.clearRetainingCapacity();

    // Themes and reload.
    try std.testing.expectEqual(@as(u8, 0), try exec(&.{ "theme", "set", "Nord" }, env, path, &cap));
    try std.testing.expectEqual(@as(u8, 0), try exec(&.{ "theme", "current" }, env, path, &cap));
    try std.testing.expectEqualStrings("Nord\n", cap.out.items);
    cap.out.clearRetainingCapacity();
    try std.testing.expectEqual(@as(u8, 0), try exec(&.{"reload"}, env, path, &cap));
    try std.testing.expectEqual(@as(u32, 1), e2e_host.reloads);

    // An error exits 1 and prints the server's text on stderr.
    try std.testing.expectEqual(@as(u8, 1), try exec(&.{ "tab", "close", "999999" }, env, path, &cap));
    try std.testing.expectEqualStrings("meow: no such tab\n", cap.err.items);
}

test "no server: a clear message and exit 1" {
    var cap = Capture{};
    defer cap.deinit();
    try std.testing.expectEqual(@as(u8, 1), try exec(&.{"ping"}, .{}, "/tmp/mt-ipc-nobody-here.sock", &cap));
    try std.testing.expect(std.mem.indexOf(u8, cap.err.items, "not running") != null);
}

test "board and file commands plan their requests" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const env = Env{ .tab = 7, .pane = 8, .cwd = "/work" };
    const t = struct {
        fn run(al: std.mem.Allocator, args: []const []const u8, e: Env) ?Plan {
            var err: []const u8 = "";
            return plan(al, args, e, &err);
        }
        fn fails(al: std.mem.Allocator, args: []const []const u8, e: Env) []const u8 {
            var err: []const u8 = "";
            _ = plan(al, args, e, &err);
            return err;
        }
    };
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"board.new\",\"from\":7,\"name\":\"ops\"}", t.run(a, &.{ "board", "new", "ops" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"board.undo\",\"from\":7}", t.run(a, &.{ "board", "undo" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"board.attach\",\"from\":7,\"tab\":3,\"board\":9,\"section\":2}", t.run(a, &.{ "board", "attach", "3", "--board", "9", "--section", "2" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, t.fails(a, &.{ "board", "attach", "3" }, env), "--board") != null);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"board.section.new\",\"from\":7,\"value\":\"down\",\"name\":\"Review\"}", t.run(a, &.{ "board", "section", "new", "--down", "Review" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"board.section.rename\",\"from\":7,\"section\":4,\"name\":\"Build\"}", t.run(a, &.{ "board", "section", "rename", "4", "Build" }, env).?.request);
    try std.testing.expect(std.mem.indexOf(u8, t.fails(a, &.{ "board", "section", "rename", "4" }, env), "S NAME") != null);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"file.open\",\"from\":7,\"path\":\"/work/a.txt\"}", t.run(a, &.{ "file", "a.txt" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"file.open\",\"from\":7,\"board\":9,\"path\":\"/x/a.txt\"}", t.run(a, &.{ "file", "/x/a.txt", "--board", "9" }, env).?.request);
    try std.testing.expect(t.run(a, &.{ "board", "ls" }, env).?.json);
}

test "status and resume plans carry the pane they run in" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const env = Env{ .tab = 7, .pane = 8, .cwd = "/work" };
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"agent.status\",\"from\":7,\"pane\":8,\"value\":\"needs-you\",\"text\":\"ok?\"}", tplan(a, &.{ "status", "needs-you", "ok?" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"agent.status\",\"from\":7,\"pane\":8,\"clear\":true}", tplan(a, &.{ "status", "clear" }, env).?.request);
    try std.testing.expectEqualStrings("{\"id\":1,\"cmd\":\"agent.resume\",\"from\":7,\"pane\":8,\"value\":\"nvim -S s.vim\"}", tplan(a, &.{ "resume", "set", "nvim", "-S", "s.vim" }, env).?.request);
    try std.testing.expectEqualStrings("resume needs set COMMAND or clear", tfail(a, &.{ "resume", "set" }, env));
}
