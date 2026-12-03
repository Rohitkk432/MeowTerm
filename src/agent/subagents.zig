//! Sub-agent transcripts: Claude writes one `agent-*.jsonl` per sub-agent under
//! `<session>/subagents/` beside the session transcript. MeowTerm lists them for an agent tab and
//! opens one in a new tab that renders it as plain text in `less`. Pure: ordering, labels, the
//! name rule and the command line. File access and the tab are in manager.zig.
const std = @import("std");
const control = @import("control.zig");

pub const Row = struct { name: []const u8, mtime: i64 };

/// `agent-` then letters, digits, `-` or `_`, then `.jsonl`. Anything else is not a transcript of ours.
pub fn validName(name: []const u8) bool {
    if (!std.mem.startsWith(u8, name, "agent-") or !std.mem.endsWith(u8, name, ".jsonl")) return false;
    const mid = name["agent-".len .. name.len - ".jsonl".len];
    if (mid.len == 0 or mid.len > 80) return false;
    for (mid) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_')) return false;
    return true;
}

pub fn newestFirst(rows: []Row) void {
    std.mem.sort(Row, rows, {}, struct {
        fn lt(_: void, a: Row, b: Row) bool {
            return a.mtime > b.mtime;
        }
    }.lt);
}

/// "a1b2c3 · 2 min ago" for the menu.
pub fn label(buf: []u8, r: Row, now: i64) []const u8 {
    const id = r.name["agent-".len .. r.name.len - ".jsonl".len];
    const short = id[0..@min(id.len, 8)];
    const age = @max(0, now - r.mtime);
    if (age < 60) return std.fmt.bufPrint(buf, "{s} · now", .{short}) catch short;
    if (age < 3600) return std.fmt.bufPrint(buf, "{s} · {d} min ago", .{ short, @divFloor(age, 60) }) catch short;
    if (age < 86400) return std.fmt.bufPrint(buf, "{s} · {d} h ago", .{ short, @divFloor(age, 3600) }) catch short;
    return std.fmt.bufPrint(buf, "{s} · {d} d ago", .{ short, @divFloor(age, 86400) }) catch short;
}

/// Reads one JSON object per line and prints `role: text` for the messages that have text. Needs only
/// the perl and JSON::PP that ship with macOS.
pub const script =
    \\use strict; use warnings; use JSON::PP;
    \\binmode(STDOUT, ':utf8');
    \\while (my $line = <>) {
    \\  my $j = eval { decode_json($line) } or next;
    \\  my $m = $j->{message} || {};
    \\  my $role = $m->{role} || $j->{type} || '?';
    \\  my $c = $m->{content};
    \\  my $t = ref $c eq 'ARRAY'
    \\    ? join(' ', map { ref $_ eq 'HASH' ? ($_->{text} // ($_->{name} ? "[tool: $_->{name}]" : '')) : $_ } @$c)
    \\    : $c;
    \\  next unless defined $t && length $t;
    \\  print "$role: $t\n\n";
    \\}
    \\
;

/// The shell line of the viewer tab: `perl SCRIPT FILE | less -R`. Both paths are quoted.
pub fn viewCommand(a: std.mem.Allocator, script_path: []const u8, file: []const u8) ![]u8 {
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(a);
    try q.appendSlice(a, "/usr/bin/perl ");
    try control.quote(&q, a, script_path);
    try q.append(a, ' ');
    try control.quote(&q, a, file);
    try q.appendSlice(a, " | less -R");
    return q.toOwnedSlice(a);
}

test "only agent transcripts are listed" {
    try std.testing.expect(validName("agent-a1b2c3.jsonl"));
    try std.testing.expect(validName("agent-ab_cd-12.jsonl"));
    try std.testing.expect(!validName("agent-.jsonl"));
    try std.testing.expect(!validName("agent-../x.jsonl"));
    try std.testing.expect(!validName("agent-a b.jsonl"));
    try std.testing.expect(!validName("notes.jsonl"));
    try std.testing.expect(!validName("agent-abc.json"));
}

test "newest first, with a readable age" {
    var rows = [_]Row{ .{ .name = "agent-old.jsonl", .mtime = 100 }, .{ .name = "agent-new1234567890.jsonl", .mtime = 5000 } };
    newestFirst(&rows);
    try std.testing.expectEqualStrings("agent-new1234567890.jsonl", rows[0].name);
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("new12345 · now", label(&b, rows[0], 5010));
    try std.testing.expectEqualStrings("old · 30 min ago", label(&b, rows[1], 1900));
    try std.testing.expectEqualStrings("old · 1 h ago", label(&b, rows[1], 100 + 3700));
}

test "the viewer command quotes both paths" {
    const c = try viewCommand(std.testing.allocator, "/a b/view.pl", "/x/it's/agent-1.jsonl");
    defer std.testing.allocator.free(c);
    try std.testing.expectEqualStrings("/usr/bin/perl '/a b/view.pl' '/x/it'\\''s/agent-1.jsonl' | less -R", c);
}
