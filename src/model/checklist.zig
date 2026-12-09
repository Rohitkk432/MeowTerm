//! The get-started checklist of the Welcome window (round 2, 3e-A): five steps that tick themselves. Two are read from the
//! app (agents found, a theme saved); three are remembered in a small file next to the first-run flag. Pure Zig.
const std = @import("std");

pub const Step = enum(u3) {
    agents,
    folder,
    theme,
    palette,
    notify,

    pub fn label(self: Step) []const u8 {
        return switch (self) {
            .agents => "Agents found on this Mac",
            .folder => "Open a folder",
            .theme => "Pick a theme",
            .palette => "Try \u{2318}K to jump to an agent",
            .notify => "Send a test notification",
        };
    }

    fn word(self: Step) []const u8 {
        return @tagName(self);
    }
};

pub const count = 5;

/// A set of finished steps and whether the card was dismissed.
pub const Flags = struct {
    done: u8 = 0,
    dismissed: bool = false,

    pub fn has(self: Flags, s: Step) bool {
        return self.done & (@as(u8, 1) << @intFromEnum(s)) != 0;
    }

    pub fn set(self: *Flags, s: Step) void {
        self.done |= @as(u8, 1) << @intFromEnum(s);
    }

    pub fn doneCount(self: Flags) usize {
        return @popCount(self.done);
    }

    /// The card shows until all five are done or it is dismissed.
    pub fn visible(self: Flags) bool {
        return !self.dismissed and self.doneCount() < count;
    }
};

/// The file holds step names and `dismissed`, separated by spaces or lines. Anything else is ignored.
pub fn parse(text: []const u8) Flags {
    var f = Flags{};
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |w| {
        if (std.mem.eql(u8, w, "dismissed")) f.dismissed = true else if (std.meta.stringToEnum(Step, w)) |s| f.set(s);
    }
    return f;
}

pub fn format(buf: []u8, f: Flags) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    for ([_]Step{ .agents, .folder, .theme, .palette, .notify }) |s| {
        if (f.has(s)) w.print("{s}\n", .{s.word()}) catch {};
    }
    if (f.dismissed) w.writeAll("dismissed\n") catch {};
    return w.buffered();
}

test "flags round trip through the file text" {
    var f = Flags{};
    f.set(.folder);
    f.set(.notify);
    var b: [128]u8 = undefined;
    const text = format(&b, f);
    try std.testing.expectEqualStrings("folder\nnotify\n", text);
    const g = parse(text);
    try std.testing.expect(g.has(.folder) and g.has(.notify) and !g.has(.theme));
    try std.testing.expectEqual(@as(usize, 2), g.doneCount());
    try std.testing.expect(g.visible());
}

test "the card goes away when dismissed or complete, and junk is ignored" {
    var f = parse("dismissed\nbogus\n");
    try std.testing.expect(!f.visible());
    f = parse("agents folder theme palette notify");
    try std.testing.expectEqual(@as(usize, 5), f.doneCount());
    try std.testing.expect(!f.visible());
    try std.testing.expectEqual(@as(usize, 0), parse("").doneCount());
}
