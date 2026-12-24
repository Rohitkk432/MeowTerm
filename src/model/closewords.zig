//! What the question says before a tab, a pane, a group, a window or the app closes with work in it: which agent or command
//! would stop and where. Pure text; ui/commands.zig collects the work.
const std = @import("std");

pub const Kind = enum { working, waiting, command, shell };

/// One terminal that closing would interrupt.
pub const Work = struct {
    kind: Kind,
    /// "Claude", or the command line ("zig build test"). Empty when it is not known.
    who: []const u8 = "",
    /// How long the agent has worked; 0 when unknown.
    secs: i64 = 0,
    /// The tab's title, for a question about several tabs.
    title: []const u8 = "",
    /// The folder of a command ("~/code/meowterm"); empty when unknown.
    folder: []const u8 = "",
    /// Reopen closed tab brings the chat back.
    reopens: bool = false,
};

/// How many of several terminals are named; the rest are counted.
const named = 3;

/// "48 s", "4 min", "2 h".
pub fn duration(buf: []u8, secs: i64) []const u8 {
    const s = @max(secs, 0);
    return (if (s < 60) std.fmt.bufPrint(buf, "{d} s", .{s}) else if (s < 3600) std.fmt.bufPrint(buf, "{d} min", .{@divTrunc(s, 60)}) else std.fmt.bufPrint(buf, "{d} h", .{@divTrunc(s, 3600)})) catch "";
}

/// The body of the question. `quit` says "Quitting" instead of "Closing".
pub fn body(buf: []u8, work: []const Work, quit: bool) []const u8 {
    if (work.len == 0) return "";
    var w = std.Io.Writer.fixed(buf);
    write(&w, work, quit) catch {};
    return w.buffered();
}

fn write(w: *std.Io.Writer, work: []const Work, quit: bool) !void {
    const verb = if (quit) "Quitting" else "Closing";
    if (work.len == 1 and !quit) {
        const k = work[0];
        var db: [16]u8 = undefined;
        switch (k.kind) {
            .working => if (k.secs > 0) try w.print("{s} has been working for {s}. Closing stops this turn.", .{ k.who, duration(&db, k.secs) }) else try w.print("{s} is working. Closing stops this turn.", .{k.who}),
            .waiting => try w.print("{s} is waiting for your answer. Closing leaves the question unanswered.", .{k.who}),
            .command => {
                try w.print("{s} is still running", .{if (k.who.len > 0) k.who else "A command"});
                if (k.folder.len > 0) try w.print(" in {s}", .{k.folder});
                try w.writeAll(". Closing stops it.");
            },
            .shell => {
                try w.writeAll("The shell is still open");
                if (k.folder.len > 0) try w.print(" in {s}", .{k.folder});
                try w.writeAll(". Closing ends it.");
            },
        }
        if (k.reopens) try w.writeAll(" \u{21E7}\u{2318}T reopens the chat.");
        return;
    }
    for (work[0..@min(work.len, named)]) |k| switch (k.kind) {
        .working => try w.print("{s} is still working on \u{201C}{s}\u{201D}. ", .{ k.who, k.title }),
        .waiting => try w.print("{s} is waiting for your answer in \u{201C}{s}\u{201D}. ", .{ k.who, k.title }),
        .command => try w.print("{s} is still running in \u{201C}{s}\u{201D}. ", .{ if (k.who.len > 0) k.who else "A command", k.title }),
        .shell => try w.print("The shell in \u{201C}{s}\u{201D} is still open. ", .{k.title}),
    };
    if (work.len > named) try w.print("{d} more {s} busy. ", .{ work.len - named, if (work.len == named + 1) "terminal is" else "terminals are" });
    try w.print("{s} stops {s}.", .{ verb, if (work.len == 1) "it" else "them" });
    if (quit) return;
    var chats: usize = 0;
    for (work) |k| chats += @intFromBool(k.reopens);
    if (chats > 0) try w.print(" \u{21E7}\u{2318}T reopens the {s}.", .{if (chats == 1) "chat" else "chats"});
}

/// The words of the red button: a working agent is stopped first.
pub fn action(work: []const Work) []const u8 {
    for (work) |k| if (k.kind == .working) return "Stop and close";
    return "Close";
}

test "one agent: how long it worked, what closing does and how the chat comes back" {
    var b: [300]u8 = undefined;
    const one = [_]Work{.{ .kind = .working, .who = "Claude", .secs = 48, .title = "Move tabs", .reopens = true }};
    try std.testing.expectEqualStrings("Claude has been working for 48 s. Closing stops this turn. \u{21E7}\u{2318}T reopens the chat.", body(&b, &one, false));
    try std.testing.expectEqualStrings("Stop and close", action(&one));
    try std.testing.expectEqualStrings("Claude is still working on \u{201C}Move tabs\u{201D}. Quitting stops it.", body(&b, &one, true));
    const wait = [_]Work{.{ .kind = .waiting, .who = "Kiro" }};
    try std.testing.expectEqualStrings("Kiro is waiting for your answer. Closing leaves the question unanswered.", body(&b, &wait, false));
}

test "a command is named with its folder" {
    var b: [300]u8 = undefined;
    const one = [_]Work{.{ .kind = .command, .who = "zig build test", .folder = "~/code/meowterm" }};
    try std.testing.expectEqualStrings("zig build test is still running in ~/code/meowterm. Closing stops it.", body(&b, &one, false));
    try std.testing.expectEqualStrings("Close", action(&one));
    try std.testing.expectEqualStrings("A command is still running. Closing stops it.", body(&b, &.{.{ .kind = .command }}, false));
}

test "several tabs are named up to three and the rest are counted" {
    var b: [500]u8 = undefined;
    const k = Work{ .kind = .working, .who = "Claude", .title = "a", .reopens = true };
    const many = [_]Work{ k, .{ .kind = .command, .who = "make", .title = "b" }, k, k, k };
    try std.testing.expectEqualStrings("Claude is still working on \u{201C}a\u{201D}. make is still running in \u{201C}b\u{201D}. Claude is still working on \u{201C}a\u{201D}. 2 more terminals are busy. Closing stops them. \u{21E7}\u{2318}T reopens the chats.", body(&b, &many, false));
}
