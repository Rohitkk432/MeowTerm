//! E2E test mode, the pure half (docs/dev-notes/e2e/E2E-SPEC.md section 2): the commands that arrive on the meow
//! socket as `test.*` lines, and the key chord table. No AppKit here, so it has unit tests.
//!
//!   {"id":1,"cmd":"test.click","x":120,"y":40}                point in the window, top-left origin
//!   {"id":2,"cmd":"test.click","name":"New Tab"}              an element by its accessibility label
//!   {"id":3,"cmd":"test.key","chord":"cmd+shift+p"}
//!   {"id":4,"cmd":"test.type","text":"echo hi"}
//!   {"id":5,"cmd":"test.scroll","x":100,"y":200,"dy":-30}
//!   {"id":9,"cmd":"test.launch","text":"claude"}             the launch command line, nothing is typed
//!   {"id":6,"cmd":"test.state"}   {"id":7,"cmd":"test.elements"}   {"id":8,"cmd":"test.shot","path":"/x.png"}
const std = @import("std");

pub const prefix = "test.";

pub const Request = struct {
    id: i64 = 0,
    cmd: []const u8 = "",
    /// Which window: "" is the key window (or the newest), else a part of its title ("Settings").
    win: []const u8 = "",
    x: ?f64 = null,
    y: ?f64 = null,
    x2: ?f64 = null,
    y2: ?f64 = null,
    dx: f64 = 0,
    dy: f64 = 0,
    clicks: i64 = 1,
    right: bool = false,
    /// Modifiers held during a click: "cmd+shift".
    mods: []const u8 = "",
    name: []const u8 = "",
    role: []const u8 = "",
    /// Which of several elements with the same name (0 is the first).
    index: usize = 0,
    text: []const u8 = "",
    chord: []const u8 = "",
    path: []const u8 = "",
    /// `test.drop`: "file" (the default) or "image".
    as: []const u8 = "",
};

pub const Chord = struct { chars: []const u8, base: []const u8, code: u16, mods: u64 };

pub const Cmd = union(enum) {
    ping,
    state,
    elements,
    menus,
    /// A main-menu item by its titles: "File/New Tab".
    menu: []const u8,
    click: struct { at: Target, clicks: i64, right: bool, mods: u64 },
    move: Target,
    drag: struct { from: Target, to: Target },
    scroll: struct { at: Target, dx: f64, dy: f64 },
    type: []const u8,
    key: Chord,
    shot: []const u8,
    /// `claude` or `kiro`: the command line a launch button would type now, from the settings.
    launch: []const u8,
    /// Starts a claude.ai sync against a local mock site (`url`, an http://127.0.0.1 address) with a timeout in ms.
    claudeweb: struct { url: []const u8, timeout_ms: u64 },
    /// Reports whether a claude.ai sync is running.
    claudeweb_status,
    claudeweb_check,
    /// A drop on the focused terminal, through the same code an AppKit drop runs.
    drop: struct { path: []const u8, image: bool },
};

pub const Target = union(enum) {
    point: struct { x: f64, y: f64 },
    element: struct { name: []const u8, role: []const u8, index: usize },
};

pub const ParseError = error{ NotTest, BadJson, UnknownCommand, MissingTarget, MissingText, BadChord, MissingPath };

pub fn errorMessage(e: ParseError) []const u8 {
    return switch (e) {
        error.NotTest => "not a test command",
        error.BadJson => "request is not valid JSON",
        error.UnknownCommand => "unknown test command",
        error.MissingTarget => "needs x and y, or a name",
        error.MissingText => "needs text",
        error.BadChord => "unknown key chord",
        error.MissingPath => "needs a path",
    };
}

/// True when `line` is a test command (so the app routes it here and not to the meow dispatcher).
pub fn isTest(line: []const u8) bool {
    const k = std.mem.indexOf(u8, line, "\"cmd\"") orelse return false;
    var i = k + 5;
    while (i < line.len and (line[i] == ' ' or line[i] == ':' or line[i] == '"')) i += 1;
    return std.mem.startsWith(u8, line[i..], prefix);
}

pub fn parseRequest(arena: std.mem.Allocator, line: []const u8) ParseError!Request {
    const trimmed = std.mem.trim(u8, line, " \t\r\n");
    if (trimmed.len == 0 or trimmed[0] != '{') return error.BadJson;
    const req = std.json.parseFromSliceLeaky(Request, arena, trimmed, .{ .ignore_unknown_fields = true }) catch return error.BadJson;
    if (!std.mem.startsWith(u8, req.cmd, prefix)) return error.NotTest;
    return req;
}

fn target(x: ?f64, y: ?f64, r: Request) ParseError!Target {
    if (x != null and y != null) return .{ .point = .{ .x = x.?, .y = y.? } };
    if (r.name.len > 0) return .{ .element = .{ .name = r.name, .role = r.role, .index = r.index } };
    return error.MissingTarget;
}

pub fn command(r: Request) ParseError!Cmd {
    const c = r.cmd[prefix.len..];
    if (std.mem.eql(u8, c, "ping")) return .ping;
    if (std.mem.eql(u8, c, "state")) return .state;
    if (std.mem.eql(u8, c, "elements")) return .elements;
    if (std.mem.eql(u8, c, "menus")) return .menus;
    if (std.mem.eql(u8, c, "menu")) {
        if (r.path.len == 0) return error.MissingPath;
        return .{ .menu = r.path };
    }
    if (std.mem.eql(u8, c, "click")) {
        const m = if (r.mods.len > 0) (parseMods(r.mods) orelse return error.BadChord) else 0;
        return .{ .click = .{ .at = try target(r.x, r.y, r), .clicks = std.math.clamp(r.clicks, 1, 3), .right = r.right, .mods = m } };
    }
    if (std.mem.eql(u8, c, "move")) return .{ .move = try target(r.x, r.y, r) };
    if (std.mem.eql(u8, c, "drag")) return .{ .drag = .{ .from = try target(r.x, r.y, r), .to = .{ .point = .{ .x = r.x2 orelse return error.MissingTarget, .y = r.y2 orelse return error.MissingTarget } } } };
    if (std.mem.eql(u8, c, "scroll")) return .{ .scroll = .{ .at = try target(r.x, r.y, r), .dx = r.dx, .dy = r.dy } };
    if (std.mem.eql(u8, c, "type")) {
        if (r.text.len == 0) return error.MissingText;
        return .{ .type = r.text };
    }
    if (std.mem.eql(u8, c, "key")) return .{ .key = parseChord(r.chord) orelse return error.BadChord };
    if (std.mem.eql(u8, c, "launch")) {
        if (!std.mem.eql(u8, r.text, "claude") and !std.mem.eql(u8, r.text, "kiro")) return error.MissingText;
        return .{ .launch = r.text };
    }
    if (std.mem.eql(u8, c, "claudeweb")) {
        if (!std.mem.startsWith(u8, r.text, "http://127.0.0.1:") and !std.mem.startsWith(u8, r.text, "http://localhost:")) return error.MissingText;
        return .{ .claudeweb = .{ .url = r.text, .timeout_ms = if (r.dx >= 1000) @intFromFloat(r.dx) else 180_000 } };
    }
    if (std.mem.eql(u8, c, "claudeweb_status")) return .claudeweb_status;
    if (std.mem.eql(u8, c, "claudeweb_check")) return .claudeweb_check;
    if (std.mem.eql(u8, c, "drop")) {
        if (r.path.len == 0) return error.MissingPath;
        const image = std.mem.eql(u8, r.as, "image");
        if (!image and r.as.len > 0 and !std.mem.eql(u8, r.as, "file")) return error.UnknownCommand;
        return .{ .drop = .{ .path = r.path, .image = image } };
    }
    if (std.mem.eql(u8, c, "shot")) {
        if (r.path.len == 0) return error.MissingPath;
        return .{ .shot = r.path };
    }
    return error.UnknownCommand;
}

// Keys

pub const MOD_SHIFT: u64 = 1 << 17;
pub const MOD_CTRL: u64 = 1 << 18;
pub const MOD_ALT: u64 = 1 << 19;
pub const MOD_CMD: u64 = 1 << 20;
const MOD_NUMPAD: u64 = 1 << 21;
const MOD_FN: u64 = 1 << 23;

fn modOf(name: []const u8) ?u64 {
    const names = [_]struct { n: []const u8, m: u64 }{
        .{ .n = "cmd", .m = MOD_CMD },     .{ .n = "command", .m = MOD_CMD }, .{ .n = "shift", .m = MOD_SHIFT },
        .{ .n = "ctrl", .m = MOD_CTRL },   .{ .n = "control", .m = MOD_CTRL }, .{ .n = "alt", .m = MOD_ALT },
        .{ .n = "opt", .m = MOD_ALT },     .{ .n = "option", .m = MOD_ALT },
    };
    for (names) |e| if (std.ascii.eqlIgnoreCase(name, e.n)) return e.m;
    return null;
}

/// "cmd+shift" to a modifier mask; null when a part is not a modifier.
pub fn parseMods(s: []const u8) ?u64 {
    var m: u64 = 0;
    var it = std.mem.splitScalar(u8, s, '+');
    while (it.next()) |part| m |= modOf(part) orelse return null;
    return m;
}

/// Index is the ANSI key code; \x01 marks codes with no character.
const lower = "asdfhgzxcv\x01bqweryt123465=97-80]ou[ip\x01lj'k;\\,/nm.\x01 `";
const upper = "ASDFHGZXCV\x01BQWERYT!@#$^%+(&_*)}OU{IP\x01LJ\"K:|<?NM>\x01 ~";

const Named = struct { n: []const u8, code: u16, chars: []const u8, extra: u64 = 0 };
const named = [_]Named{
    .{ .n = "enter", .code = 36, .chars = "\r" },          .{ .n = "return", .code = 36, .chars = "\r" },
    .{ .n = "tab", .code = 48, .chars = "\t" },            .{ .n = "space", .code = 49, .chars = " " },
    .{ .n = "escape", .code = 53, .chars = "\x1b" },       .{ .n = "esc", .code = 53, .chars = "\x1b" },
    .{ .n = "backspace", .code = 51, .chars = "\x7f" },    .{ .n = "delete", .code = 51, .chars = "\x7f" },
    .{ .n = "forwarddelete", .code = 117, .chars = "\u{F728}", .extra = MOD_FN },
    .{ .n = "left", .code = 123, .chars = "\u{F702}", .extra = MOD_FN | MOD_NUMPAD },
    .{ .n = "right", .code = 124, .chars = "\u{F703}", .extra = MOD_FN | MOD_NUMPAD },
    .{ .n = "down", .code = 125, .chars = "\u{F701}", .extra = MOD_FN | MOD_NUMPAD },
    .{ .n = "up", .code = 126, .chars = "\u{F700}", .extra = MOD_FN | MOD_NUMPAD },
    .{ .n = "home", .code = 115, .chars = "\u{F729}", .extra = MOD_FN },
    .{ .n = "end", .code = 119, .chars = "\u{F72B}", .extra = MOD_FN },
    .{ .n = "pageup", .code = 116, .chars = "\u{F72C}", .extra = MOD_FN },
    .{ .n = "pagedown", .code = 121, .chars = "\u{F72D}", .extra = MOD_FN },
};

/// One ASCII character as a key: its code, whether shift makes it, and its unshifted character.
pub fn keyFor(ch: u8) ?struct { code: u16, shift: bool, base: u8 } {
    if (ch == '\r' or ch == '\n') return .{ .code = 36, .shift = false, .base = '\r' };
    if (ch == '\t') return .{ .code = 48, .shift = false, .base = '\t' };
    if (ch == ' ') return .{ .code = 49, .shift = false, .base = ' ' };
    if (std.mem.indexOfScalar(u8, lower, ch)) |i| if (ch != 1) return .{ .code = @intCast(i), .shift = false, .base = ch };
    if (std.mem.indexOfScalar(u8, upper, ch)) |i| if (ch != 1) return .{ .code = @intCast(i), .shift = true, .base = lower[i] };
    return null;
}

const one_char = blk: {
    var t: [128][1]u8 = undefined;
    for (&t, 0..) |*e, i| e.* = .{@intCast(i)};
    break :blk t;
};

/// "cmd+shift+p", "ctrl+tab", "escape", "alt+up". The chars the event carries live in static memory.
pub fn parseChord(s: []const u8) ?Chord {
    if (s.len == 0) return null;
    var mods: u64 = 0;
    var rest = s;
    // The last '+' splits the key from the modifiers, unless the key itself is '+' ("cmd++").
    while (std.mem.indexOfScalar(u8, rest, '+')) |i| {
        if (i == 0 or i == rest.len - 1) break;
        mods |= modOf(rest[0..i]) orelse return null;
        rest = rest[i + 1 ..];
    }
    for (named) |e| if (std.ascii.eqlIgnoreCase(rest, e.n)) return .{ .chars = e.chars, .base = e.chars, .code = e.code, .mods = mods | e.extra };
    if (rest.len != 1 or rest[0] >= 128) return null;
    const k = keyFor(rest[0]) orelse return null;
    const shift = k.shift or mods & MOD_SHIFT != 0;
    const base = &one_char[k.base];
    // Shift and a letter: the character is the capital. Other shifted keys keep their own character.
    const chars: []const u8 = if (k.shift) &one_char[rest[0]] else if (shift and std.ascii.isAlphabetic(k.base)) &one_char[std.ascii.toUpper(k.base)] else base;
    return .{ .chars = chars, .base = base, .code = k.code, .mods = if (shift) mods | MOD_SHIFT else mods };
}

/// A point given from the top of a window of height `h`, as the bottom-left point AppKit wants.
pub fn flipY(h: f64, y: f64) f64 {
    return h - y;
}

test "isTest reads the command prefix only" {
    try std.testing.expect(isTest("{\"id\":1,\"cmd\":\"test.click\",\"x\":1,\"y\":2}"));
    try std.testing.expect(isTest("{\"cmd\": \"test.state\"}"));
    try std.testing.expect(!isTest("{\"id\":1,\"cmd\":\"tab.new\",\"title\":\"test.click\"}"));
}

test "click by point and by name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try parseRequest(a, "{\"id\":4,\"cmd\":\"test.click\",\"x\":12.5,\"y\":40,\"clicks\":2,\"mods\":\"cmd+shift\"}");
    const c = try command(r);
    try std.testing.expectEqual(@as(f64, 12.5), c.click.at.point.x);
    try std.testing.expectEqual(@as(i64, 2), c.click.clicks);
    try std.testing.expectEqual(MOD_CMD | MOD_SHIFT, c.click.mods);
    const n = try command(try parseRequest(a, "{\"cmd\":\"test.click\",\"name\":\"New Tab\",\"index\":1}"));
    try std.testing.expectEqualStrings("New Tab", n.click.at.element.name);
    try std.testing.expectEqual(@as(usize, 1), n.click.at.element.index);
}

test "bad requests give a named error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.NotTest, parseRequest(a, "{\"cmd\":\"tab.new\"}"));
    try std.testing.expectError(error.BadJson, parseRequest(a, "nonsense"));
    try std.testing.expectError(error.MissingTarget, command(try parseRequest(a, "{\"cmd\":\"test.click\",\"x\":3}")));
    try std.testing.expectError(error.MissingText, command(try parseRequest(a, "{\"cmd\":\"test.type\"}")));
    try std.testing.expectError(error.MissingPath, command(try parseRequest(a, "{\"cmd\":\"test.shot\"}")));
    try std.testing.expectError(error.UnknownCommand, command(try parseRequest(a, "{\"cmd\":\"test.nope\"}")));
    try std.testing.expectError(error.BadChord, command(try parseRequest(a, "{\"cmd\":\"test.key\",\"chord\":\"hyper+p\"}")));
    try std.testing.expectError(error.BadChord, command(try parseRequest(a, "{\"cmd\":\"test.click\",\"x\":1,\"y\":1,\"mods\":\"meta\"}")));
}

test "drop commands" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try command(try parseRequest(a, "{\"cmd\":\"test.drop\",\"path\":\"/a b.png\"}"));
    try std.testing.expectEqualStrings("/a b.png", f.drop.path);
    try std.testing.expect(!f.drop.image);
    const i = try command(try parseRequest(a, "{\"cmd\":\"test.drop\",\"path\":\"/a.png\",\"as\":\"image\"}"));
    try std.testing.expect(i.drop.image);
    try std.testing.expectError(error.MissingPath, command(try parseRequest(a, "{\"cmd\":\"test.drop\"}")));
    try std.testing.expectError(error.UnknownCommand, command(try parseRequest(a, "{\"cmd\":\"test.drop\",\"path\":\"/a\",\"as\":\"zip\"}")));
}

test "menu commands" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("File/New Tab", (try command(try parseRequest(a, "{\"cmd\":\"test.menu\",\"path\":\"File/New Tab\"}"))).menu);
    try std.testing.expectError(error.MissingPath, command(try parseRequest(a, "{\"cmd\":\"test.menu\"}")));
    try std.testing.expect((try command(try parseRequest(a, "{\"cmd\":\"test.menus\"}"))) == .menus);
}

test "launch command names a provider" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("kiro", (try command(try parseRequest(a, "{\"cmd\":\"test.launch\",\"text\":\"kiro\"}"))).launch);
    try std.testing.expectError(error.MissingText, command(try parseRequest(a, "{\"cmd\":\"test.launch\",\"text\":\"vim\"}")));
}

test "chords" {
    const p = parseChord("cmd+shift+p").?;
    try std.testing.expectEqual(@as(u16, 35), p.code);
    try std.testing.expectEqual(MOD_CMD | MOD_SHIFT, p.mods);
    try std.testing.expectEqualStrings("P", p.chars);
    try std.testing.expectEqualStrings("p", p.base);
    const t = parseChord("ctrl+tab").?;
    try std.testing.expectEqual(@as(u16, 48), t.code);
    try std.testing.expectEqual(MOD_CTRL, t.mods);
    const up = parseChord("alt+up").?;
    try std.testing.expectEqual(@as(u16, 126), up.code);
    try std.testing.expect(up.mods & MOD_ALT != 0 and up.mods & MOD_FN != 0);
    try std.testing.expectEqualStrings("\x1b", parseChord("escape").?.chars);
    try std.testing.expectEqual(@as(u16, 24), parseChord("cmd+=").?.code);
    try std.testing.expectEqual(@as(u16, 29), parseChord("cmd+0").?.code);
    try std.testing.expect(parseChord("") == null);
    try std.testing.expect(parseChord("cmd+nonsense") == null);
}

test "keyFor maps characters to key codes" {
    try std.testing.expectEqual(@as(u16, 0), keyFor('a').?.code);
    try std.testing.expect(keyFor('A').?.shift);
    try std.testing.expectEqual(@as(u8, 'a'), keyFor('A').?.base);
    try std.testing.expect(keyFor('~').?.shift);
    try std.testing.expect(keyFor(0x7f) == null);
}

test "flipY" {
    try std.testing.expectEqual(@as(f64, 760), flipY(800, 40));
}
