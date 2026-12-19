//! The plain data the phone remote moves around: one row per terminal tab, the quick keys, and the JSON of a row. No app
//! code here, so the server core (remote_core.zig) and its tests use it without the window or agent modules.
const std = @import("std");
const proto = @import("protocol.zig");
const ansi = @import("remote_ansi.zig");

pub const Agent = enum { shell, claude, codex, kiro };
pub const State = enum { none, idle, working, needs, done };

pub const Row = struct {
    uid: u64 = 0,
    tab: u64 = 0,
    pane: u64 = 0,
    title: [64]u8 = undefined,
    title_len: u8 = 0,
    agent: Agent = .shell,
    state: State = .none,
    login: [24]u8 = undefined,
    login_len: u8 = 0,
    borrowed: bool = false,
    folder: [200]u8 = undefined,
    folder_len: u8 = 0,
    secs: i64 = 0,
    /// The last lines of the screen while an agent asks for approval, else empty.
    approval: [480]u8 = undefined,
    approval_len: u16 = 0,
    transcript: [700]u8 = undefined,
    transcript_len: u16 = 0,
    /// Process group in the foreground of the active pane (0 when unknown): the port scan's key.
    pgid: i64 = 0,
    /// The program in the foreground of a plain terminal tab, as the Mac sidebar names its icon (an SF Symbol name), and the
    /// tile colour the Mac gives it (0 = the quiet tile). Empty for a shell at its prompt and for agent tabs.
    prog: [40]u8 = undefined,
    prog_len: u8 = 0,
    prog_fill: u24 = 0,

    pub fn progText(self: *const Row) []const u8 {
        return self.prog[0..self.prog_len];
    }
    pub fn titleText(self: *const Row) []const u8 {
        return self.title[0..self.title_len];
    }
    pub fn loginText(self: *const Row) []const u8 {
        return self.login[0..self.login_len];
    }
    pub fn folderText(self: *const Row) []const u8 {
        return self.folder[0..self.folder_len];
    }
    pub fn approvalText(self: *const Row) []const u8 {
        return self.approval[0..self.approval_len];
    }
    pub fn transcriptText(self: *const Row) []const u8 {
        return self.transcript[0..self.transcript_len];
    }
};

/// What the main thread hands over for one tab's screen: the plain read, and when asked, the tail of Ghostty's VT dump. The
/// normaliser (the costly part) runs afterwards on a server thread. Both strings belong to the allocator the caller gave.
pub const RawScreen = struct {
    plain: []u8,
    vt: ?[]u8 = null,
    /// A dump was asked for (so `vt == null` means it failed, not that it was held back).
    tried: bool = false,
    theme: ansi.Theme = .{},
    /// How long the dump took on the main thread.
    dump_ms: u32 = 0,
    /// The screen key: `plain` and the theme it would be coloured with (`screenKey`). A theme change is a new screen.
    hash: u64 = 0,
    /// The program in the tab takes the mouse: it scrolls itself, with the wheel.
    mouse: bool = false,
    /// The terminal's width in columns.
    cols: u16 = 0,
    /// The dump was skipped because the screen text equals the one the last dump matched (`skip_hash`).
    same: bool = false,
};

pub fn screenKey(plain: []const u8, theme: *const ansi.Theme) u64 {
    var h = std.hash.Wyhash.init(7);
    h.update(plain);
    h.update(std.mem.asBytes(theme));
    return h.final();
}

pub fn put(dst: []u8, src: []const u8) u8 {
    const n = @min(dst.len, src.len, 255);
    @memcpy(dst[0..n], src[0..n]);
    return @intCast(n);
}

/// A key `<window>.<tab>` as the phone sees it.
pub fn keyText(buf: []u8, uid: u64, tab: u64) []const u8 {
    return std.fmt.bufPrint(buf, "{d}.{d}", .{ uid, tab }) catch "";
}

pub fn parseKey(key: []const u8) ?struct { uid: u64, tab: u64 } {
    const dot = std.mem.indexOfScalar(u8, key, '.') orelse return null;
    const uid = std.fmt.parseInt(u64, key[0..dot], 10) catch return null;
    const tab = std.fmt.parseInt(u64, key[dot + 1 ..], 10) catch return null;
    return .{ .uid = uid, .tab = tab };
}

/// A key `<window>.<tab>` as the phone sees it.
/// The last non-empty lines of a screen, joined by line breaks, cut to `out`.
pub fn tailLines(out: []u8, screen: []const u8, max_lines: usize) []const u8 {
    var lines: [16][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, screen, '\n');
    while (it.next()) |l| {
        const t = std.mem.trim(u8, l, " \t\r");
        if (t.len == 0) continue;
        if (n == max_lines) {
            std.mem.copyForwards([]const u8, lines[0 .. n - 1], lines[1..n]);
            n -= 1;
        }
        lines[n] = t;
        n += 1;
    }
    var len: usize = 0;
    for (lines[0..n]) |l| {
        const need = l.len + 1;
        if (len + need > out.len) break;
        @memcpy(out[len .. len + l.len], l);
        out[len + l.len] = '\n';
        len += need;
    }
    return std.mem.trimEnd(u8, out[0..len], "\n");
}

pub const Key = enum { esc, ctrl_c, tab, shift_tab, enter, up, down, left, right };

pub fn keyByName(name: []const u8) ?Key {
    const pairs = [_]struct { []const u8, Key }{ .{ "esc", .esc }, .{ "ctrl-c", .ctrl_c }, .{ "tab", .tab }, .{ "shift-tab", .shift_tab }, .{ "enter", .enter }, .{ "up", .up }, .{ "down", .down }, .{ "left", .left }, .{ "right", .right } };
    for (pairs) |p| if (std.mem.eql(u8, name, p[0])) return p[1];
    return null;
}

pub const Answer = enum { ok, not_waiting, unsupported, gone };

// JSON

pub fn agentName(a: Agent) []const u8 {
    return @tagName(a);
}

pub fn stateName(s: State) []const u8 {
    return @tagName(s);
}

pub fn writeRow(o: *proto.Out, r: *const Row) !void {
    var kb: [48]u8 = undefined;
    try o.raw("{\"key\":");
    try o.str(keyText(&kb, r.uid, r.tab));
    try o.raw(",\"title\":");
    try o.str(r.titleText());
    try o.raw(",\"agent\":");
    try o.str(agentName(r.agent));
    try o.raw(",\"state\":");
    try o.str(stateName(r.state));
    try o.raw(",\"login\":");
    try o.str(r.loginText());
    try o.raw(",\"borrowed\":");
    try o.boolean(r.borrowed);
    try o.raw(",\"folder\":");
    try o.str(r.folderText());
    // Rounded (10 s under a minute, 30 s above) so the list does not change, and is not pushed again, every second.
    try o.raw(",\"secs\":");
    try o.int(if (r.secs < 60) @divFloor(r.secs, 10) * 10 else @divFloor(r.secs, 30) * 30);
    if (r.prog_len > 0) {
        try o.raw(",\"prog\":");
        try o.str(r.progText());
        if (r.prog_fill != 0) {
            var hb: [7]u8 = undefined;
            try o.raw(",\"pfill\":");
            try o.str(std.fmt.bufPrint(&hb, "#{x:0>6}", .{r.prog_fill}) catch "");
        }
    }
    try o.raw(",\"approval\":");
    if (r.approval_len > 0) try o.str(r.approvalText()) else try o.raw("null");
    try o.raw("}");
}

pub fn writeRows(o: *proto.Out, rows: []const Row) !void {
    try o.raw("[");
    for (rows, 0..) |*r, i| {
        if (i > 0) try o.raw(",");
        try writeRow(o, r);
    }
    try o.raw("]");
}
