//! The program in the foreground of a terminal pane, for the sidebar row's icon: its name from the executable path, and the
//! symbol that stands for it. Pure; the manager asks the system for the path only when the foreground pid changes.
const std = @import("std");

/// Shells and login wrappers: a pane at its prompt has no program to show.
const shells = [_][]const u8{ "zsh", "bash", "fish", "sh", "dash", "ksh", "tcsh", "csh", "nu", "login", "-zsh", "-bash" };

/// The program's name, or null for a shell or an empty path.
pub fn nameOf(exe: []const u8) ?[]const u8 {
    const base = std.fs.path.basename(exe);
    if (base.len == 0) return null;
    for (shells) |s| if (std.mem.eql(u8, base, s)) return null;
    return base;
}

const Entry = struct { names: []const []const u8, symbol: [:0]const u8 };

const table = [_]Entry{
    .{ .names = &.{ "nvim", "vim", "vi", "nano", "emacs", "hx", "micro", "code", "kak" }, .symbol = "square.and.pencil" },
    .{ .names = &.{ "docker", "docker-compose", "podman", "lazydocker", "colima" }, .symbol = "shippingbox" },
    .{ .names = &.{ "git", "lazygit", "tig", "gh" }, .symbol = "arrow.triangle.branch" },
    .{ .names = &.{ "node", "bun", "deno", "npm", "pnpm", "yarn", "npx" }, .symbol = "hexagon" },
    .{ .names = &.{ "python", "python3", "ipython", "uv", "pip", "ruby", "irb", "lua", "julia", "R" }, .symbol = "chevron.left.forwardslash.chevron.right" },
    .{ .names = &.{ "ssh", "mosh", "telnet", "sftp", "scp" }, .symbol = "network" },
    .{ .names = &.{ "htop", "top", "btop", "glances", "bottom", "btm" }, .symbol = "chart.bar" },
    .{ .names = &.{ "less", "more", "man", "bat", "most" }, .symbol = "book" },
    .{ .names = &.{ "kubectl", "k9s", "helm", "kubectx", "stern" }, .symbol = "gearshape.2" },
    .{ .names = &.{ "make", "cargo", "zig", "go", "gradle", "mvn", "cmake", "ninja", "rustc", "swift" }, .symbol = "hammer" },
    .{ .names = &.{ "tmux", "screen", "zellij" }, .symbol = "rectangle.split.3x1" },
    .{ .names = &.{ "psql", "mysql", "mongosh", "sqlite3", "redis-cli", "pgcli" }, .symbol = "cylinder" },
    .{ .names = &.{ "ping", "curl", "wget", "nc", "traceroute" }, .symbol = "antenna.radiowaves.left.and.right" },
};

/// The symbol for a program; a generic one for anything not in the table.
pub fn symbolFor(name: []const u8) [:0]const u8 {
    for (table) |e| for (e.names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return e.symbol;
    return "terminal.fill";
}

/// A folder for a row: "~" for home, then the last two parts ("~/Developer/app" becomes "Developer/app").
pub fn shortPath(buf: []u8, path: []const u8, home: []const u8) []const u8 {
    if (path.len == 0) return "";
    if (std.mem.eql(u8, path, home)) return "~";
    var p = path;
    if (home.len > 1 and std.mem.startsWith(u8, path, home) and path.len > home.len and path[home.len] == '/') p = path[home.len + 1 ..];
    // Keep the last two parts.
    var cut: usize = 0;
    var slashes: usize = 0;
    var i = p.len;
    while (i > 0) : (i -= 1) {
        if (p[i - 1] == '/') {
            slashes += 1;
            if (slashes == 2) {
                cut = i;
                break;
            }
        }
    }
    const tail = std.mem.trim(u8, p[cut..], "/");
    // Too long for the buffer: keep the end, and start on a character boundary (not on a UTF-8 continuation byte).
    var start: usize = if (tail.len > buf.len) tail.len - buf.len else 0;
    while (start < tail.len and tail[start] & 0xC0 == 0x80) start += 1;
    const n = tail.len - start;
    @memcpy(buf[0..n], tail[start..]);
    return buf[0..n];
}

test "shells have no program, others are named by their file" {
    try std.testing.expect(nameOf("/bin/zsh") == null);
    try std.testing.expect(nameOf("") == null);
    try std.testing.expectEqualStrings("nvim", nameOf("/opt/homebrew/bin/nvim").?);
}

test "symbols by program, with a fallback" {
    try std.testing.expectEqualStrings("shippingbox", symbolFor("docker"));
    try std.testing.expectEqualStrings("arrow.triangle.branch", symbolFor("git"));
    try std.testing.expectEqualStrings("square.and.pencil", symbolFor("nvim"));
    try std.testing.expectEqualStrings("terminal.fill", symbolFor("mystery"));
    try std.testing.expectEqualStrings("chevron.left.forwardslash.chevron.right", symbolFor("Python"));
}

test "short path keeps the last two parts and writes home as a tilde" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("~", shortPath(&b, "/Users/me", "/Users/me"));
    try std.testing.expectEqualStrings("Developer/app", shortPath(&b, "/Users/me/Developer/app", "/Users/me"));
    try std.testing.expectEqualStrings("a/b", shortPath(&b, "/x/y/a/b", "/Users/me"));
    try std.testing.expectEqualStrings("app", shortPath(&b, "/Users/me/app", "/Users/me"));
}

test "short path cuts long names on a character boundary and keeps the end" {
    var b: [8]u8 = undefined;
    const r = shortPath(&b, "/x/\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}", "/h");
    try std.testing.expect(std.unicode.utf8ValidateSlice(r));
    try std.testing.expect(r.len <= 8 and r.len > 0);
}
