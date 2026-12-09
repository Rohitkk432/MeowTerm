//! Where MeowTerm's files live. `override` redirects all of them into one directory for the checks
//! (the MeowTermConfigDir user default, or MEOWTERM_CONFIG_DIR): the Ghostty config is then read
//! from `<dir>/ghostty-config` instead of the user's own files, so no check touches them.
const std = @import("std");

pub var override: ?[]const u8 = null;
/// The MeowTerm Dev build (`-Ddev`): its own folder (`override`), but the user's own Ghostty files are still read.
pub var dev = false;
var override_buf: [512]u8 = undefined;

/// Test mode only: the user's real home folder, saved before HOME moves. The logs stay there (with a -test name).
pub var real_home: ?[]const u8 = null;
var real_home_buf: [512]u8 = undefined;

pub fn setRealHome(dir: []const u8) void {
    if (dir.len == 0 or dir.len >= real_home_buf.len) return;
    @memcpy(real_home_buf[0..dir.len], dir);
    real_home = real_home_buf[0..dir.len];
}

pub fn setOverride(dir: []const u8) void {
    if (dir.len == 0 or dir.len >= override_buf.len) return;
    @memcpy(override_buf[0..dir.len], dir);
    override = override_buf[0..dir.len];
}

fn home() []const u8 {
    return std.mem.span(std.c.getenv("HOME") orelse "/tmp");
}

/// `~/.config/meowterm/config`, or `$XDG_CONFIG_HOME/meowterm/config`.
pub fn meowtermConfig(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm-config", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm/config", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/meowterm/config", .{home()}, 0) catch null;
}

/// `~/.config/meowterm/snippets.toml`, or `$XDG_CONFIG_HOME/meowterm/snippets.toml`: the agent bar's prompt snippets.
pub fn snippetsFile(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/snippets.toml", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm/snippets.toml", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/meowterm/snippets.toml", .{home()}, 0) catch null;
}

/// `~/.config/meowterm/settings-folds.txt`: which Settings sections are open, one word each. UI state, not a setting.
pub fn foldsFile(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/settings-folds.txt", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm/settings-folds.txt", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/meowterm/settings-folds.txt", .{home()}, 0) catch null;
}

/// `~/.config/meowterm/first-run-done`: exists once the first-run welcome was dismissed. Never in the Ghostty config.
pub fn firstRunFile(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/first-run-done", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm/first-run-done", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/meowterm/first-run-done", .{home()}, 0) catch null;
}

/// `~/.config/meowterm/presets.json`, or `$XDG_CONFIG_HOME/meowterm/presets.json`: the saved workspace presets, plain text.
pub fn presetsFile(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/presets.json", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm/presets.json", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/meowterm/presets.json", .{home()}, 0) catch null;
}

/// Only set while checks run: a Ghostty config file standing in for the user's default files.
pub fn ghosttyOverride(buf: []u8) ?[:0]const u8 {
    if (dev) return null;
    const d = override orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/ghostty-config", .{d}, 0) catch null;
}

/// MeowTerm's own folder of custom themes made in Settings: `~/.config/meowterm/themes`, which an update never touches.
pub fn customThemes(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/custom-themes", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/meowterm/themes", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/meowterm/themes", .{home()}, 0) catch null;
}

/// The file of custom theme `name` (the name must pass `customtheme.validName`, or be the hidden live-preview name).
pub fn customThemeFile(buf: []u8, name: []const u8) ?[:0]const u8 {
    if (name.len == 0 or std.mem.indexOfAny(u8, name, "/\\\x00") != null or std.mem.eql(u8, name, "..")) return null;
    var db: [600]u8 = undefined;
    const d = customThemes(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

/// The user's Ghostty themes folder (read only).
pub fn userThemes(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/themes", .{d}, 0) catch null;
    if (std.c.getenv("XDG_CONFIG_HOME")) |x| return std.fmt.bufPrintSentinel(buf, "{s}/ghostty/themes", .{std.mem.span(x)}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.config/ghostty/themes", .{home()}, 0) catch null;
}

/// session.json and the generated theme files.
pub fn supportDir(buf: []u8) ?[:0]const u8 {
    if (override) |d| return std.fmt.bufPrintSentinel(buf, "{s}/support", .{d}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/Library/Application Support/MeowTerm", .{home()}, 0) catch null;
}

/// The whole file, or null when it does not exist or cannot be read.
pub fn readAll(gpa: std.mem.Allocator, path: [:0]const u8) ?[]u8 {
    const f = std.c.fopen(path, "r") orelse return null;
    defer _ = std.c.fclose(f);
    var data: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    while (true) {
        const n = std.c.fread(&chunk, 1, chunk.len, f);
        if (n == 0) break;
        data.appendSlice(gpa, chunk[0..n]) catch {
            data.deinit(gpa);
            return null;
        };
    }
    return data.toOwnedSlice(gpa) catch null;
}

/// `mkdir -p` for the folder part of `path`.
pub fn makeParents(path: []const u8) void {
    var buf: [600]u8 = undefined;
    var i: usize = 1;
    while (i < path.len) : (i += 1) {
        if (path[i] != '/' or i >= buf.len) continue;
        @memcpy(buf[0..i], path[0..i]);
        buf[i] = 0;
        _ = std.c.mkdir(@ptrCast(&buf), 0o755);
    }
}

extern "c" fn fileno(f: *std.c.FILE) c_int;
extern "c" fn fflush(f: *std.c.FILE) c_int;
extern "c" fn fsync(fd: c_int) c_int;

/// Writes through a temporary file and a rename, so a crash leaves the old or the new file whole.
/// The bytes are flushed to the disk before the rename.
pub fn writeAll(path: [:0]const u8, bytes: []const u8) bool {
    return writeFile(path, bytes, false);
}

/// Like `writeAll`, and the file it replaces stays as `<path>.bak`: if the new file is later found
/// damaged, `readWithBackup` falls back to the copy.
pub fn writeAllKeep(path: [:0]const u8, bytes: []const u8) bool {
    return writeFile(path, bytes, true);
}

extern "c" fn fchmod(fd: c_int, mode: c_uint) c_int;
extern "c" fn realpath(path: [*:0]const u8, out: [*]u8) ?[*:0]u8;

/// `path` with symlinks resolved, in `buf`; `path` itself when it does not exist yet.
pub fn resolveLink(buf: []u8, path: [:0]const u8) [:0]const u8 {
    var rb: [1024]u8 = undefined;
    const r = realpath(path.ptr, &rb) orelse return danglingTarget(buf, path);
    const s = std.mem.sliceTo(r, 0);
    if (s.len >= buf.len) return path;
    @memcpy(buf[0..s.len], s);
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

/// shortcut: one level only. A link whose target does not exist yet resolves to the target the link names (an absolute one,
/// or one next to the link), so the link survives the first write; a chain of dangling links is replaced as before.
fn danglingTarget(buf: []u8, path: [:0]const u8) [:0]const u8 {
    var tb: [1024]u8 = undefined;
    const n = std.c.readlink(path.ptr, &tb, tb.len);
    if (n <= 0) return path;
    const t = tb[0..@intCast(n)];
    const out = if (t[0] == '/')
        std.fmt.bufPrintSentinel(buf, "{s}", .{t}, 0)
    else blk: {
        const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return path;
        break :blk std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ path[0..slash], t }, 0);
    };
    return out catch path;
}

/// The permission bits of an existing file, or null.
pub fn modeOf(path: [:0]const u8) ?c_uint {
    var st: std.c.Stat = undefined;
    if (std.c.stat(path.ptr, &st) != 0) return null;
    return @as(c_uint, @intCast(st.mode)) & 0o7777;
}

/// Writes like `writeAll` and keeps what a user set on the file: a symlink is written through (the link stays) and
/// the permission bits stay (the temp file is chmod-ed before any byte goes in). `mode` null: the mode of the old file.
pub fn writeAllPreserving(path: [:0]const u8, bytes: []const u8, mode: ?c_uint) bool {
    var rb: [1100]u8 = undefined;
    const real = resolveLink(&rb, path);
    return writeFileMode(real, bytes, false, mode orelse modeOf(real));
}

fn writeFile(path: [:0]const u8, bytes: []const u8, keep: bool) bool {
    return writeFileMode(path, bytes, keep, null);
}

fn writeFileMode(path: [:0]const u8, bytes: []const u8, keep: bool, mode: ?c_uint) bool {
    var tb: [1100]u8 = undefined;
    const tmp = std.fmt.bufPrintSentinel(&tb, "{s}.tmp", .{path}, 0) catch return false;
    makeParents(path);
    const f = std.c.fopen(tmp, "w") orelse return false;
    if (mode) |m| _ = fchmod(fileno(f), m);
    var ok = std.c.fwrite(bytes.ptr, 1, bytes.len, f) == bytes.len;
    ok = ok and fflush(f) == 0;
    if (ok) _ = fsync(fileno(f));
    _ = std.c.fclose(f);
    if (!ok) {
        _ = std.c.unlink(tmp);
        return false;
    }
    if (keep) {
        var bb: [640]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&bb, "{s}.bak", .{path}, 0)) |bak| _ = std.c.rename(path, bak) else |_| {}
    }
    return std.c.rename(tmp, path) == 0;
}

/// The first of `path` and `<path>.bak` that exists and for which `usable` says yes.
pub fn readWithBackup(gpa: std.mem.Allocator, path: [:0]const u8, usable: *const fn ([]const u8) bool) ?[]u8 {
    if (readAll(gpa, path)) |d| {
        if (usable(d)) return d;
        gpa.free(d);
    }
    var bb: [640]u8 = undefined;
    const bak = std.fmt.bufPrintSentinel(&bb, "{s}.bak", .{path}, 0) catch return null;
    const d = readAll(gpa, bak) orelse return null;
    if (usable(d)) return d;
    gpa.free(d);
    return null;
}

fn nonEmpty(b: []const u8) bool {
    return b.len > 0 and b[b.len - 1] == '}';
}

test "a kept write leaves the old file as .bak and a damaged file falls back to it" {
    var db: [100]u8 = undefined;
    const dir = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-paths-{d}", .{std.c.getpid()}, 0);
    _ = std.c.mkdir(dir, 0o755);
    var pb: [140]u8 = undefined;
    const p = try std.fmt.bufPrintSentinel(&pb, "{s}/s.json", .{dir}, 0);
    var bb: [150]u8 = undefined;
    const bak = try std.fmt.bufPrintSentinel(&bb, "{s}.bak", .{p}, 0);
    defer {
        _ = std.c.unlink(p);
        _ = std.c.unlink(bak);
        _ = std.c.rmdir(dir);
    }
    try std.testing.expect(writeAllKeep(p, "{\"v\":1}"));
    try std.testing.expect(writeAllKeep(p, "{\"v\":2}"));
    const cur = readAll(std.testing.allocator, p).?;
    defer std.testing.allocator.free(cur);
    try std.testing.expectEqualStrings("{\"v\":2}", cur);
    const old = readAll(std.testing.allocator, bak).?;
    defer std.testing.allocator.free(old);
    try std.testing.expectEqualStrings("{\"v\":1}", old);
    // A torn write (no closing brace) is skipped.
    try std.testing.expect(writeAll(p, "{\"v\":3"));
    const got = readWithBackup(std.testing.allocator, p, nonEmpty).?;
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("{\"v\":1}", got);
}

test "override moves every file into one folder" {
    defer override = null;
    setOverride("/tmp/mt");
    var b: [600]u8 = undefined;
    try std.testing.expectEqualStrings("/tmp/mt/meowterm-config", meowtermConfig(&b).?);
    try std.testing.expectEqualStrings("/tmp/mt/ghostty-config", ghosttyOverride(&b).?);
    try std.testing.expectEqualStrings("/tmp/mt/support", supportDir(&b).?);
    override = null;
    try std.testing.expect(ghosttyOverride(&b) == null);
    try std.testing.expect(std.mem.endsWith(u8, meowtermConfig(&b).?, "meowterm/config"));
}

test "writeAllPreserving keeps the mode and writes through a symlink" {
    const hp = std.c.getenv("HOME") orelse return;
    var db: [512]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&db, "{s}/Developer/tmp/mt-pathtest", .{std.mem.sliceTo(hp, 0)}, 0) catch return;
    makeParents(dir);
    var rb: [600]u8 = undefined;
    var lb: [600]u8 = undefined;
    const real = std.fmt.bufPrintSentinel(&rb, "{s}/real.json", .{dir}, 0) catch return;
    const link = std.fmt.bufPrintSentinel(&lb, "{s}/link.json", .{dir}, 0) catch return;
    _ = std.c.unlink(real);
    _ = std.c.unlink(link);
    try std.testing.expect(writeAll(real, "old"));
    _ = chmod(real, 0o600);
    try std.testing.expect(std.c.symlink(real, link) == 0);
    try std.testing.expect(writeAllPreserving(link, "new", null));
    // The link is still a link and the file behind it has the new bytes and the old mode.
    var buf: [8]u8 = undefined;
    try std.testing.expect(std.c.readlink(link, &buf, buf.len) > 0);
    const got = readAll(std.testing.allocator, real).?;
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings("new", got);
    try std.testing.expectEqual(@as(c_uint, 0o600), modeOf(real).?);
    // A dangling link: the write creates the target and the link stays.
    _ = std.c.unlink(real);
    try std.testing.expect(writeAllPreserving(link, "again", 0o600));
    try std.testing.expect(std.c.readlink(link, &buf, buf.len) > 0);
    const got2 = readAll(std.testing.allocator, real).?;
    defer std.testing.allocator.free(got2);
    try std.testing.expectEqualStrings("again", got2);
    _ = std.c.unlink(real);
    _ = std.c.unlink(link);
    _ = std.c.rmdir(dir);
}
extern "c" fn chmod(path: [*:0]const u8, mode: c_uint) c_int;
