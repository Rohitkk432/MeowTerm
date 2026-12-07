//! The files behind folder trust (model/trust.zig has the rules and the JSON edit). Claude's trust is in its own config
//! file; MeowTerm changes it only for a folder the user names, after a confirm that shows the file and the key, with a
//! timestamped backup beside it, an atomic swap, and a stop when the file changed while the edit was prepared. Kiro keeps
//! no per-folder trust, so MeowTerm keeps a list of its own (`trusted-folders.txt` in its support folder) and starts Kiro
//! with its documented `--trust-workspace` flag in those folders. Nothing here reads a token or any other key.
const std = @import("std");
const fsutil = @import("fsutil.zig");
const paths = @import("../app/paths.zig");
const trust = @import("../model/trust.zig");

const gpa = std.heap.c_allocator;

extern "c" fn rename(old: [*:0]const u8, new: [*:0]const u8) c_int;
extern "c" fn chmod(path: [*:0]const u8, mode: c_ushort) c_int;
extern "c" fn realpath(path: [*:0]const u8, resolved: [*]u8) ?[*:0]u8;

pub const Error = error{ NoConfig, Unreadable, NotJson, Refused, Changed, WriteFailed };

/// `~/.claude.json`, or `$CLAUDE_CONFIG_DIR/.claude.json` when that variable is set (as Claude Code reads it).
pub fn claudeConfigPath(buf: []u8) ?[:0]const u8 {
    if (fsutil.env("CLAUDE_CONFIG_DIR")) |d| if (d.len > 0) return std.fmt.bufPrintSentinel(buf, "{s}/.claude.json", .{d}, 0) catch null;
    return std.fmt.bufPrintSentinel(buf, "{s}/.claude.json", .{fsutil.home()}, 0) catch null;
}

/// The folder as Claude sees it: symlinks resolved (Claude's working directory is the physical path), then cleaned. Null
/// when the folder does not exist. `/tmp/x` and `/private/tmp/x` are one folder; a trailing slash is dropped.
pub fn physical(out: []u8, path: []const u8) ?[]const u8 {
    var zb: [1100]u8 = undefined;
    const pz = std.fmt.bufPrintSentinel(&zb, "{s}", .{path}, 0) catch return null;
    var rb: [1100]u8 = undefined;
    const r = realpath(pz.ptr, &rb) orelse return null;
    return trust.normalize(out, std.mem.span(r));
}

pub fn claudeStatus(folder: []const u8) trust.Status {
    var pb: [900]u8 = undefined;
    const p = claudeConfigPath(&pb) orelse return .unknown;
    const text = fsutil.readFile(gpa, p, 64 * 1024 * 1024) orelse return .unknown;
    defer gpa.free(text);
    return trust.claudeStatus(gpa, text, folder);
}

/// The two lines the confirm modal shows before the file is changed.
pub fn describeClaude(buf: []u8, folder: []const u8) []const u8 {
    var pb: [900]u8 = undefined;
    const p = claudeConfigPath(&pb) orelse return "";
    return std.fmt.bufPrint(buf, "File: {s}\nKey: projects[\"{s}\"].hasTrustDialogAccepted = true\nA backup is saved next to it first. No other key changes.", .{ p, folder }) catch "";
}

/// Sets Claude's trust flag for `folder` (a physical, clean path). See the file comment for the safety steps.
pub fn trustClaude(folder: []const u8) Error!void {
    if (!trust.writable(folder, fsutil.home())) return error.Refused;
    var pb: [900]u8 = undefined;
    const p = claudeConfigPath(&pb) orelse return error.NoConfig;
    const before = fsutil.readFile(gpa, p, 64 * 1024 * 1024) orelse return error.Unreadable;
    defer gpa.free(before);
    const after = trust.claudeSetTrusted(gpa, before, folder) catch return error.NotJson;
    defer gpa.free(after);
    var bb: [1000]u8 = undefined;
    const backup = std.fmt.bufPrintSentinel(&bb, "{s}.meowterm-backup-{d}", .{ p, fsutil.now() }, 0) catch return error.WriteFailed;
    if (!writePlain(backup, before)) return error.WriteFailed;
    var tb: [1000]u8 = undefined;
    const tmp = std.fmt.bufPrintSentinel(&tb, "{s}.meowterm-tmp", .{p}, 0) catch return error.WriteFailed;
    if (!writePlain(tmp, after)) return error.WriteFailed;
    // Claude rewrites this file while it runs: if it changed since it was read, nothing is swapped.
    const now_bytes = fsutil.readFile(gpa, p, 64 * 1024 * 1024) orelse {
        _ = std.c.unlink(tmp.ptr);
        return error.Unreadable;
    };
    defer gpa.free(now_bytes);
    if (!std.mem.eql(u8, now_bytes, before)) {
        _ = std.c.unlink(tmp.ptr);
        return error.Changed;
    }
    if (fsutil.stat(p)) |_| _ = chmod(tmp.ptr, 0o600);
    if (rename(tmp.ptr, p.ptr) != 0) {
        _ = std.c.unlink(tmp.ptr);
        return error.WriteFailed;
    }
}

fn writePlain(path: [:0]const u8, bytes: []const u8) bool {
    const f = std.c.fopen(path.ptr, "w") orelse return false;
    const n = std.c.fwrite(bytes.ptr, 1, bytes.len, f);
    _ = std.c.fclose(f);
    _ = chmod(path.ptr, 0o600);
    return n == bytes.len;
}

pub fn errorText(e: Error) []const u8 {
    return switch (e) {
        error.NoConfig, error.Unreadable => "Claude's config file could not be read. Start Claude once, then try again.",
        error.NotJson => "Claude's config file is not the JSON MeowTerm expects, so it was left alone.",
        error.Refused => "That folder is too broad to trust from here (the home folder, a folder above it, or the root).",
        error.Changed => "Claude changed its config file while MeowTerm prepared the edit, so nothing was written. Try again.",
        error.WriteFailed => "The change could not be written. Nothing was changed.",
    };
}

// MeowTerm's own list of trusted folders (Kiro starts there with --trust-workspace)

fn listPath(buf: []u8) ?[:0]const u8 {
    var sb: [500]u8 = undefined;
    const d = paths.supportDir(&sb) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/trusted-folders.txt", .{d}, 0) catch null;
}

/// The folders on the list, owned by `a`.
pub fn list(a: std.mem.Allocator) [][]const u8 {
    var pb: [600]u8 = undefined;
    const p = listPath(&pb) orelse return &.{};
    const text = fsutil.readFile(a, p, 256 * 1024) orelse return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (t.len > 1 and t[0] == '/') out.append(a, t) catch break;
    }
    return out.items;
}

fn writeList(items: []const []const u8) bool {
    var pb: [600]u8 = undefined;
    const p = listPath(&pb) orelse return false;
    paths.makeParents(p);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    for (items) |s| {
        buf.appendSlice(gpa, s) catch return false;
        buf.append(gpa, '\n') catch return false;
    }
    return fsutil.writeAtomic(p, buf.items);
}

pub fn listAdd(folder: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const cur = list(arena.allocator());
    for (cur) |s| if (std.mem.eql(u8, s, folder)) return true;
    var next: std.ArrayList([]const u8) = .empty;
    next.appendSlice(arena.allocator(), cur) catch return false;
    next.append(arena.allocator(), folder) catch return false;
    return writeList(next.items);
}

pub fn listRemove(folder: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var next: std.ArrayList([]const u8) = .empty;
    for (list(arena.allocator())) |s| if (!std.mem.eql(u8, s, folder)) next.append(arena.allocator(), s) catch return false;
    return writeList(next.items);
}

/// Whether `folder` (any path form, symlinks resolved) is on the list. Only the listed folder itself: never a parent or child.
pub fn kiroListed(folder: []const u8) bool {
    var nb: [1100]u8 = undefined;
    const f = physical(&nb, folder) orelse return false;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    for (list(arena.allocator())) |s| {
        if (std.mem.eql(u8, s, f)) return true;
    }
    return false;
}
