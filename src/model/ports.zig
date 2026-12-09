//! Listening ports of a tab (round 2, 3a-B): the text `lsof -nP -iTCP -sTCP:LISTEN -a -g <group> -Fcn` prints, as a short
//! list. The scan runs on a worker thread (agent/ports.zig) when a tab is selected or a command ends.
const std = @import("std");

pub const max = 8;

pub const Port = struct {
    port: u16,
    name: [16]u8 = @splat(0),
    name_len: u8 = 0,

    pub fn nameText(self: *const Port) []const u8 {
        return self.name[0..self.name_len];
    }
};

/// `-F` output: `p123` starts a process, `cnode` names it, `n*:3000` or `n[::1]:3000` is one listening address.
/// Ports are listed once, lowest first, at most `max`.
pub fn parse(text: []const u8, out: *[max]Port) []Port {
    var n: usize = 0;
    var cmd: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len < 2) continue;
        switch (line[0]) {
            'p' => cmd = "",
            'c' => cmd = line[1..],
            'n' => {
                const colon = std.mem.lastIndexOfScalar(u8, line, ':') orelse continue;
                const port = std.fmt.parseInt(u16, line[colon + 1 ..], 10) catch continue;
                if (port == 0) continue;
                var seen = false;
                for (out[0..n]) |p| seen = seen or p.port == port;
                if (seen or n == max) continue;
                var p = Port{ .port = port };
                const l = @min(cmd.len, p.name.len);
                @memcpy(p.name[0..l], cmd[0..l]);
                p.name_len = @intCast(l);
                out[n] = p;
                n += 1;
            },
            else => {},
        }
    }
    std.mem.sort(Port, out[0..n], {}, struct {
        fn lt(_: void, a: Port, b: Port) bool {
            return a.port < b.port;
        }
    }.lt);
    return out[0..n];
}

/// ":3000 :8787", cut to the buffer; "+N" when more do not fit.
pub fn summary(buf: []u8, ports: []const Port, room: usize) []const u8 {
    var w = std.Io.Writer.fixed(buf);
    var shown: usize = 0;
    for (ports) |p| {
        const before = w.end;
        w.print("{s}:{d}", .{ if (shown > 0) " " else "", p.port }) catch {
            w.end = before;
            break;
        };
        if (w.end > room) {
            w.end = before;
            break;
        }
        shown += 1;
    }
    if (shown < ports.len) w.print("{s}+{d}", .{ if (shown > 0) " " else "", ports.len - shown }) catch {};
    return w.buffered();
}

test "lsof output gives sorted unique ports with the process name" {
    var out: [max]Port = undefined;
    const text = "p100\ncnode\nn*:3000\nn[::1]:3000\np200\ncpython3\nn127.0.0.1:8000\nn*:0\nnbad\n";
    const ports = parse(text, &out);
    try std.testing.expectEqual(@as(usize, 2), ports.len);
    try std.testing.expectEqual(@as(u16, 3000), ports[0].port);
    try std.testing.expectEqualStrings("node", ports[0].nameText());
    try std.testing.expectEqual(@as(u16, 8000), ports[1].port);
    try std.testing.expectEqualStrings("python3", ports[1].nameText());
}

test "the line shows what fits and counts the rest" {
    var out: [max]Port = undefined;
    const ports = parse("p1\ncx\nn*:3000\nn*:8080\nn*:9000\n", &out);
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings(":3000 :8080 :9000", summary(&b, ports, 64));
    try std.testing.expectEqualStrings(":3000 +2", summary(&b, ports, 7));
    try std.testing.expectEqualStrings("", summary(&b, &.{}, 10));
}
