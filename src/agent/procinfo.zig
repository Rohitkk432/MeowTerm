//! Which program is in the foreground of a terminal: its path and, for `node`, `bun`, `deno` and `env`,
//! the script it runs (the CLIs install as node scripts). The parser takes the bytes of
//! KERN_PROCARGS2 so it is tested with a fixture; the two system calls are thin.
const std = @import("std");

extern "c" fn proc_pidpath(pid: c_int, buffer: [*]u8, size: u32) c_int;
extern "c" fn sysctl(name: [*]c_int, namelen: c_uint, oldp: ?*anyopaque, oldlenp: *usize, newp: ?*anyopaque, newlen: usize) c_int;

pub const Args = struct { exe: []const u8, argv0: []const u8, argv1: ?[]const u8 };

/// KERN_PROCARGS2 layout: argc (4 bytes), the executable path and NUL padding, then argv strings and the environment.
pub fn parseProcArgs(buf: []const u8) ?Args {
    if (buf.len < 8) return null;
    const argc = std.mem.readInt(i32, buf[0..4], .little);
    if (argc < 1) return null;
    var i: usize = 4;
    const exe_end = std.mem.indexOfScalarPos(u8, buf, i, 0) orelse return null;
    const exe = buf[i..exe_end];
    i = exe_end;
    while (i < buf.len and buf[i] == 0) i += 1;
    if (i >= buf.len) return null;
    const a0_end = std.mem.indexOfScalarPos(u8, buf, i, 0) orelse return null;
    const argv0 = buf[i..a0_end];
    var argv1: ?[]const u8 = null;
    if (argc >= 2 and a0_end + 1 < buf.len) {
        const s = a0_end + 1;
        const e = std.mem.indexOfScalarPos(u8, buf, s, 0) orelse buf.len;
        argv1 = buf[s..e];
    }
    return .{ .exe = exe, .argv0 = argv0, .argv1 = argv1 };
}

/// The executable path of `pid` into `out`; null when the process is gone.
pub fn exePath(pid: i64, out: []u8) ?[]const u8 {
    if (pid <= 0) return null;
    const n = proc_pidpath(@intCast(pid), out.ptr, @intCast(out.len));
    if (n <= 0) return null;
    return out[0..@intCast(n)];
}

/// The process's arguments (first two). `buf` receives the raw sysctl bytes; the result points into it.
pub fn args(pid: i64, buf: []u8) ?Args {
    var mib = [3]c_int{ 1, 49, @intCast(pid) }; // CTL_KERN, KERN_PROCARGS2
    var len: usize = buf.len;
    if (sysctl(&mib, 3, buf.ptr, &len, null, 0) != 0) return null;
    return parseProcArgs(buf[0..len]);
}

/// The command line of `pid` as it was typed, near enough: the program's name and its arguments, cut to `out`. The shell itself
/// (a shell's name with options only) gives null.
pub fn commandLine(pid: i64, out: []u8) ?[]const u8 {
    var raw: [8192]u8 = undefined;
    var mib = [3]c_int{ 1, 49, @intCast(pid) };
    var len: usize = raw.len;
    if (pid <= 0 or sysctl(&mib, 3, &raw, &len, null, 0) != 0) return null;
    return joinArgs(raw[0..len], out);
}

fn joinArgs(buf: []const u8, out: []u8) ?[]const u8 {
    const a = parseProcArgs(buf) orelse return null;
    const argc: usize = @intCast(std.mem.readInt(i32, buf[0..4], .little));
    const name = std.fs.path.basename(std.mem.trimStart(u8, a.argv0, "-"));
    var w = std.Io.Writer.fixed(out);
    w.writeAll(name) catch {};
    const at = @intFromPtr(a.argv0.ptr) - @intFromPtr(buf.ptr);
    var it = std.mem.splitScalar(u8, buf[at..], 0);
    _ = it.next();
    // A shell with nothing but options ("zsh -i") waits at its prompt.
    var flags = it;
    const bare = for (1..argc) |_| {
        const part = flags.next() orelse break true;
        if (!std.mem.startsWith(u8, part, "-")) break false;
    } else true;
    if (bare) for ([_][]const u8{ "zsh", "bash", "fish", "sh", "login" }) |sh| if (std.mem.eql(u8, name, sh)) return null;
    for (1..argc) |_| {
        const part = it.next() orelse break;
        w.print(" {s}", .{part}) catch {
            // Too long: whole characters only, with an ellipsis when there is room for one.
            var n = @min(w.buffered().len, out.len - 3);
            while (n > 0 and out[n] & 0xC0 == 0x80) n -= 1;
            @memcpy(out[n..][0..3], "\u{2026}");
            return out[0 .. n + 3];
        };
    }
    return w.buffered();
}

test "a command line is the program's name and its arguments, and the bare shell is not a command" {
    var out: [24]u8 = undefined;
    const zig = "\x03\x00\x00\x00/opt/zig\x00\x00\x00/opt/zig\x00build\x00test\x00HOME=/x\x00";
    try std.testing.expectEqualStrings("zig build test", joinArgs(zig, &out).?);
    try std.testing.expect(joinArgs("\x01\x00\x00\x00/bin/zsh\x00\x00-zsh\x00HOME=/x\x00", &out) == null);
    try std.testing.expect(joinArgs("\x02\x00\x00\x00/bin/zsh\x00\x00zsh\x00-i\x00HOME=/x\x00", &out) == null);
    const long = "\x02\x00\x00\x00/bin/echo\x00\x00echo\x00aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\x00";
    try std.testing.expect(std.mem.endsWith(u8, joinArgs(long, &out).?, "\u{2026}"));
}

test "process arguments parse: path, argv0 and the script of a node shim" {
    var b: [128]u8 = undefined;
    var n: usize = 0;
    std.mem.writeInt(i32, b[0..4], 3, .little);
    n = 4;
    for ([_][]const u8{ "/usr/local/bin/node", "\x00\x00\x00", "node", "/opt/lib/claude/cli.js", "--flag", "HOME=/x" }) |part| {
        @memcpy(b[n .. n + part.len], part);
        n += part.len;
        if (part.len > 0 and part[0] != 0) {
            b[n] = 0;
            n += 1;
        }
    }
    const a = parseProcArgs(b[0..n]).?;
    try std.testing.expectEqualStrings("/usr/local/bin/node", a.exe);
    try std.testing.expectEqualStrings("node", a.argv0);
    try std.testing.expectEqualStrings("/opt/lib/claude/cli.js", a.argv1.?);
    try std.testing.expect(parseProcArgs("x") == null);
    var z: [8]u8 = .{ 0, 0, 0, 0, 'a', 0, 0, 0 };
    try std.testing.expect(parseProcArgs(&z) == null);
}
