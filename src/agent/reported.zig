//! What a program in a pane reports about itself over the control socket (`meow status`, `meow resume`). Pure: no
//! AppKit, no clock, no file access. The manager owns one `Reports` and one `Resumes` table and tells the UI only when
//! a call returns true (something changed), so repeated identical reports cost nothing and start no timer.
//! shortcut: 64 panes each; a 65th report is refused with `error.TableFull` until a pane closes.
const std = @import("std");

pub const State = enum { working, needs_you, done, idle };

/// "working", "needs-you" (also "needs_you"), "done", "idle"; null for anything else.
pub fn parseState(s: []const u8) ?State {
    if (std.mem.eql(u8, s, "working")) return .working;
    if (std.mem.eql(u8, s, "needs-you") or std.mem.eql(u8, s, "needs_you")) return .needs_you;
    if (std.mem.eql(u8, s, "done")) return .done;
    if (std.mem.eql(u8, s, "idle")) return .idle;
    return null;
}

pub const max_text = 48;
pub const max_command = 300;
pub const max_rows = 64;

fn plain(s: []const u8) bool {
    for (s) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    return true;
}

/// A status note: at most `max_text` bytes, no control characters (empty is fine).
pub fn validText(s: []const u8) bool {
    return s.len <= max_text and plain(s);
}

/// A resume command: one line, 1 to `max_command` bytes, no control characters, no leading blank.
pub fn validCommand(s: []const u8) bool {
    return s.len > 0 and s.len <= max_command and plain(s) and s[0] != ' ';
}

pub const Report = struct {
    uid: u64,
    pane: u64,
    state: State,
    since: i64,
    text: [max_text]u8 = undefined,
    len: u8 = 0,

    pub fn note(self: *const Report) []const u8 {
        return self.text[0..self.len];
    }
};

pub const Reports = struct {
    rows: [max_rows]Report = undefined,
    n: usize = 0,

    pub fn get(self: *const Reports, uid: u64, pane: u64) ?*const Report {
        for (self.rows[0..self.n]) |*r| if (r.uid == uid and r.pane == pane) return r;
        return null;
    }

    /// True when the state or the note differs from what was held (a new report counts). The `since` time restarts
    /// only when the state changes, so a repeated report with a new note keeps the elapsed time.
    pub fn set(self: *Reports, uid: u64, pane: u64, state: State, text: []const u8, now: i64) error{TableFull}!bool {
        std.debug.assert(validText(text));
        for (self.rows[0..self.n]) |*r| if (r.uid == uid and r.pane == pane) {
            if (r.state == state and std.mem.eql(u8, r.note(), text)) return false;
            if (r.state != state) r.since = now;
            r.state = state;
            r.len = @intCast(text.len);
            @memcpy(r.text[0..text.len], text);
            return true;
        };
        if (self.n >= max_rows) return error.TableFull;
        var r = Report{ .uid = uid, .pane = pane, .state = state, .since = now, .len = @intCast(text.len) };
        @memcpy(r.text[0..text.len], text);
        self.rows[self.n] = r;
        self.n += 1;
        return true;
    }

    pub fn clear(self: *Reports, uid: u64, pane: u64) bool {
        for (self.rows[0..self.n], 0..) |r, i| if (r.uid == uid and r.pane == pane) {
            self.n -= 1;
            self.rows[i] = self.rows[self.n];
            return true;
        };
        return false;
    }
};

pub const Resume = struct {
    uid: u64,
    pane: u64,
    cmd: [max_command]u8 = undefined,
    len: u16 = 0,

    pub fn command(self: *const Resume) []const u8 {
        return self.cmd[0..self.len];
    }
};

pub const Resumes = struct {
    rows: [max_rows]Resume = undefined,
    n: usize = 0,

    pub fn get(self: *const Resumes, uid: u64, pane: u64) ?*const Resume {
        for (self.rows[0..self.n]) |*r| if (r.uid == uid and r.pane == pane) return r;
        return null;
    }

    pub fn set(self: *Resumes, uid: u64, pane: u64, cmd: []const u8) error{TableFull}!bool {
        std.debug.assert(validCommand(cmd));
        for (self.rows[0..self.n]) |*r| if (r.uid == uid and r.pane == pane) {
            if (std.mem.eql(u8, r.command(), cmd)) return false;
            r.len = @intCast(cmd.len);
            @memcpy(r.cmd[0..cmd.len], cmd);
            return true;
        };
        if (self.n >= max_rows) return error.TableFull;
        var r = Resume{ .uid = uid, .pane = pane, .len = @intCast(cmd.len) };
        @memcpy(r.cmd[0..cmd.len], cmd);
        self.rows[self.n] = r;
        self.n += 1;
        return true;
    }

    pub fn clear(self: *Resumes, uid: u64, pane: u64) bool {
        for (self.rows[0..self.n], 0..) |r, i| if (r.uid == uid and r.pane == pane) {
            self.n -= 1;
            self.rows[i] = self.rows[self.n];
            return true;
        };
        return false;
    }
};

/// The commands the person has allowed to run on restore, one per line in a file. An exact match is required.
pub fn isApproved(file_text: []const u8, cmd: []const u8) bool {
    var it = std.mem.splitScalar(u8, file_text, '\n');
    while (it.next()) |line| if (line.len > 0 and std.mem.eql(u8, line, cmd)) return true;
    return false;
}

test "states parse by their command-line names" {
    try std.testing.expectEqual(State.needs_you, parseState("needs-you").?);
    try std.testing.expectEqual(State.done, parseState("done").?);
    try std.testing.expect(parseState("busy") == null);
    try std.testing.expect(parseState("") == null);
}

test "text and commands refuse control characters and long input" {
    try std.testing.expect(validText(""));
    try std.testing.expect(validText("building 3/9"));
    try std.testing.expect(!validText("a\nb"));
    try std.testing.expect(!validText(&@as([49]u8, @splat('x'))));
    try std.testing.expect(validCommand("nvim -S Session.vim"));
    try std.testing.expect(!validCommand(""));
    try std.testing.expect(!validCommand("ls\nrm -rf x"));
    try std.testing.expect(!validCommand("a\x1b[2J"));
    try std.testing.expect(!validCommand(&@as([301]u8, @splat('x'))));
}

test "a report changes the table only when state or note differ" {
    var t = Reports{};
    try std.testing.expect(try t.set(1, 7, .working, "", 100));
    try std.testing.expect(!(try t.set(1, 7, .working, "", 105)));
    try std.testing.expectEqual(@as(i64, 100), t.get(1, 7).?.since);
    // A new note keeps the time the state began.
    try std.testing.expect(try t.set(1, 7, .working, "step 2", 110));
    try std.testing.expectEqual(@as(i64, 100), t.get(1, 7).?.since);
    try std.testing.expect(try t.set(1, 7, .needs_you, "step 2", 120));
    try std.testing.expectEqual(@as(i64, 120), t.get(1, 7).?.since);
    try std.testing.expect(t.get(1, 8) == null);
    try std.testing.expect(t.clear(1, 7));
    try std.testing.expect(!t.clear(1, 7));
    try std.testing.expect(t.get(1, 7) == null);
}

test "the report table refuses a row past its size and frees a slot on clear" {
    var t = Reports{};
    var i: u64 = 0;
    while (i < max_rows) : (i += 1) _ = try t.set(1, i, .idle, "", 1);
    try std.testing.expectError(error.TableFull, t.set(1, 999, .idle, "", 1));
    try std.testing.expect(t.clear(1, 3));
    try std.testing.expect(try t.set(1, 999, .idle, "", 1));
}

test "resume commands are held per pane and set only on change" {
    var t = Resumes{};
    try std.testing.expect(try t.set(2, 5, "nvim -S s.vim"));
    try std.testing.expect(!(try t.set(2, 5, "nvim -S s.vim")));
    try std.testing.expect(try t.set(2, 5, "htop"));
    try std.testing.expectEqualStrings("htop", t.get(2, 5).?.command());
    try std.testing.expect(t.clear(2, 5));
    try std.testing.expect(t.get(2, 5) == null);
}

test "approval needs the exact command" {
    const f = "nvim -S s.vim\nhtop\n";
    try std.testing.expect(isApproved(f, "htop"));
    try std.testing.expect(!isApproved(f, "htop -d 5"));
    try std.testing.expect(!isApproved(f, "nvim"));
    try std.testing.expect(!isApproved("", ""));
}
