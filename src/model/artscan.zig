//! The disk side of the artifact index: reads Kiro's artifact folders and Claude Code's project and job folders
//! (read only), and keeps MeowTerm's own snapshots of Claude files that changed. Nothing is written outside
//! MeowTerm's support folder. Meant for a worker thread.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");
const paths = @import("../app/paths.zig");
const art = @import("artifacts.zig");
const control = @import("../agent/control.zig");

const Entry = art.Entry;

pub const Roots = struct {
    /// `~/.kiro/crew`
    kiro: []const u8,
    /// `~/.claude`
    claude: []const u8,
    /// MeowTerm's support folder (the index and the snapshots live here).
    support: []const u8,
    /// Also read `~/.claude` project and job files as Claude artifacts. Off: Claude artifacts come from claude.ai only.
    claude_local: bool = true,
};

pub const max_snapshots = 50;
const max_files = 6000;
const max_content: usize = 64 << 20;

pub fn defaultRoots(buf: []u8, a: std.mem.Allocator) ?Roots {
    const home = fsutil.home();
    const kiro = std.fmt.allocPrint(a, "{s}/.kiro/crew", .{home}) catch return null;
    var cb: [512]u8 = undefined;
    const claude = a.dupe(u8, fsutil.claudeDir(&cb) orelse return null) catch return null;
    const support = paths.supportDir(buf) orelse return null;
    return .{ .kiro = kiro, .claude = claude, .support = a.dupe(u8, support) catch return null };
}

fn z(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) ?[:0]u8 {
    return std.fmt.allocPrintSentinel(a, fmt, args, 0) catch null;
}

fn prevFor(prev: []const Entry, id: []const u8, path: []const u8) ?Entry {
    for (prev) |p| if (std.mem.eql(u8, p.id, id) and std.mem.eql(u8, p.path, path)) return p;
    return null;
}

/// The hash of a content file: the earlier one when the size and time are unchanged, else read it again.
/// `bytes_out` gets the content when it was read (the caller frees it).
fn hashFile(gpa: std.mem.Allocator, path: [:0]const u8, st: fsutil.Stat, prior: ?Entry, bytes_out: *?[]u8) ?[64]u8 {
    if (prior) |p| if (p.mtime == st.mtime and p.size == st.size) return p.hash;
    const bytes = fsutil.readFile(gpa, path, max_content) orelse return null;
    bytes_out.* = bytes;
    return art.hashHex(bytes);
}

/// Every artifact the sources hold now. Strings are in `a`. `prev` is the earlier index (for the hash shortcut and
/// to tell which Claude files changed, so a snapshot is kept).
pub fn scan(a: std.mem.Allocator, gpa: std.mem.Allocator, roots: Roots, prev: []const Entry) []Entry {
    var out: std.ArrayList(Entry) = .empty;
    scanKiro(a, gpa, roots, prev, &out);
    if (roots.claude_local) scanClaude(a, gpa, roots, prev, &out);
    scanClaudeWeb(a, gpa, roots, prev, &out);
    scanWeb(a, gpa, roots, prev, &out);
    return out.toOwnedSlice(a) catch &.{};
}

fn scanKiro(a: std.mem.Allocator, gpa: std.mem.Allocator, roots: Roots, prev: []const Entry, out: *std.ArrayList(Entry)) void {
    const base = z(a, "{s}/artifacts", .{roots.kiro}) orelse return;
    const fpath = z(a, "{s}/artifact_folders.json", .{roots.kiro}) orelse return;
    const folders = if (fsutil.readFile(gpa, fpath, 1 << 20)) |b| blk: {
        defer gpa.free(b);
        break :blk art.parseKiroFolders(a, b);
    } else &[_]art.KiroFolder{};
    var names = fsutil.listDir(gpa, base);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |slug| {
        if (!art.safeName(slug)) continue;
        const dir = z(a, "{s}/{s}", .{ base, slug }) orelse continue;
        const st = fsutil.stat(dir) orelse continue;
        if (!st.is_dir) continue;
        const mp = z(a, "{s}/meta.json", .{dir}) orelse continue;
        const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse continue;
        defer gpa.free(mb);
        const meta = art.parseKiroMeta(a, mb) orelse continue;
        // The content: `current.*` (not json), else `asset.*`.
        var files = fsutil.listDir(gpa, dir);
        defer fsutil.freeNames(gpa, &files);
        var content: ?[]const u8 = null;
        for (files.items) |f| {
            if (std.mem.startsWith(u8, f, "current.") and !std.mem.endsWith(u8, f, ".json")) content = f;
        }
        if (content == null) for (files.items) |f| {
            if (std.mem.startsWith(u8, f, "asset.")) content = f;
        };
        const cname = content orelse continue;
        const cpath = z(a, "{s}/{s}", .{ dir, cname }) orelse continue;
        const cst = fsutil.stat(cpath) orelse continue;
        var held: ?[]u8 = null;
        defer if (held) |h| gpa.free(h);
        const hash = hashFile(gpa, cpath, cst, prevFor(prev, slug, cpath), &held) orelse continue;
        const render = art.renderOf(cname);
        out.append(a, .{
            .source = .kiro,
            .id = meta.slug,
            .title = if (meta.name.len > 0) meta.name else meta.slug,
            .kind = if (meta.kind.len > 0) meta.kind else "html",
            .render = render,
            .path = cpath,
            .root = dir,
            .hash = hash,
            .mtime = if (meta.updated > 0) meta.updated else cst.mtime,
            .size = cst.size,
            .version = meta.version,
            .pinned = meta.pinned,
            .auto_registered = meta.auto_registered,
            .tags = meta.tags,
            .folder = art.kiroFolderPath(a, folders, meta.folder_id),
            .url = meta.publication_url,
            .added = meta.created,
        }) catch continue;
    }
}

fn scanClaude(a: std.mem.Allocator, gpa: std.mem.Allocator, roots: Roots, prev: []const Entry, out: *std.ArrayList(Entry)) void {
    var count: usize = 0;
    inline for (.{ "projects", "jobs" }) |top| {
        walk(a, gpa, roots, prev, top, 1, &count, out);
    }
}

fn walk(a: std.mem.Allocator, gpa: std.mem.Allocator, roots: Roots, prev: []const Entry, rel: []const u8, depth: usize, count: *usize, out: *std.ArrayList(Entry)) void {
    if (depth > 9 or count.* >= max_files) return;
    const dir = z(a, "{s}/{s}", .{ roots.claude, rel }) orelse return;
    var names = fsutil.listDir(gpa, dir);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |name| {
        if (count.* >= max_files) return;
        const child_rel = std.fmt.allocPrint(a, "{s}/{s}", .{ rel, name }) catch continue;
        const full = z(a, "{s}/{s}", .{ roots.claude, child_rel }) orelse continue;
        const st = fsutil.stat(full) orelse continue;
        if (st.is_dir) {
            if (art.skipDir(name)) continue;
            walk(a, gpa, roots, prev, child_rel, depth + 1, count, out);
            continue;
        }
        if (!art.claudeAccept(child_rel, st.size)) continue;
        count.* += 1;
        var idb: [13]u8 = undefined;
        const id = a.dupe(u8, art.claudeId(&idb, full)) catch continue;
        const pr = prevFor(prev, id, full);
        var held: ?[]u8 = null;
        defer if (held) |h| gpa.free(h);
        const hash = hashFile(gpa, full, st, pr, &held) orelse continue;
        const render = art.renderOf(name);
        const content = held;
        var titled: []const u8 = if (pr) |p| p.title else "";
        // A title needs the text: read once when the file is new or changed; a known file keeps its title.
        if (pr == null or content != null) {
            const bytes = content orelse fsutil.readFile(gpa, full, 256 * 1024);
            defer if (content == null) if (bytes) |b| gpa.free(b);
            if (bytes) |b| titled = a.dupe(u8, art.titleOf(b, render, name)) catch name;
            // A first sight or a change keeps a copy for the version list.
            if (content != null and (pr == null or !std.mem.eql(u8, &pr.?.hash, &hash))) snapshot(a, roots.support, id, &hash, name, b: {
                break :b content.?;
            });
        }
        var pb: [128]u8 = undefined;
        out.append(a, .{
            .source = .claude,
            .id = id,
            .title = if (titled.len > 0) titled else name,
            .kind = a.dupe(u8, art.extOf(name)) catch "html",
            .render = render,
            .path = full,
            .root = std.fs.path.dirname(full) orelse "",
            .hash = hash,
            .mtime = st.mtime,
            .size = st.size,
            .project = a.dupe(u8, art.claudeProject(&pb, child_rel)) catch "",
        }) catch continue;
    }
}

// Web artifacts: `<support>/artifact-web/<id>/meta.json` and `content.<ext>`, written by `fetchWeb`

pub const WebMeta = struct { url: []const u8, title: []const u8, ext: []const u8, fetched: i64, added: i64 };

pub fn parseWebMeta(a: std.mem.Allocator, bytes: []const u8) ?WebMeta {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const o = parsed.value.object;
    const str = struct {
        fn get(m: std.json.ObjectMap, k: []const u8) []const u8 {
            return if (m.get(k)) |v| (if (v == .string) v.string else "") else "";
        }
    }.get;
    const url = str(o, "url");
    const ext = str(o, "ext");
    if (art.checkUrl(url) != null or ext.len == 0 or ext.len > 8 or !art.safeName(ext)) return null;
    const num = struct {
        fn get(m: std.json.ObjectMap, k: []const u8) i64 {
            return if (m.get(k)) |v| (if (v == .integer) v.integer else 0) else 0;
        }
    }.get;
    return .{
        .url = a.dupe(u8, url) catch return null,
        .title = a.dupe(u8, str(o, "title")) catch return null,
        .ext = a.dupe(u8, ext) catch return null,
        .fetched = num(o, "fetched"),
        .added = num(o, "added"),
    };
}

fn scanWeb(a: std.mem.Allocator, gpa: std.mem.Allocator, roots: Roots, prev: []const Entry, out: *std.ArrayList(Entry)) void {
    const base = z(a, "{s}/artifact-web", .{roots.support}) orelse return;
    var names = fsutil.listDir(gpa, base);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |id| {
        if (!art.safeName(id)) continue;
        const dir = z(a, "{s}/{s}", .{ base, id }) orelse continue;
        const mp = z(a, "{s}/meta.json", .{dir}) orelse continue;
        const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse continue;
        defer gpa.free(mb);
        const m = parseWebMeta(a, mb) orelse continue;
        const cname = std.fmt.allocPrint(a, "content.{s}", .{m.ext}) catch continue;
        const cpath = z(a, "{s}/{s}", .{ dir, cname }) orelse continue;
        const cst = fsutil.stat(cpath) orelse continue;
        var held: ?[]u8 = null;
        defer if (held) |h| gpa.free(h);
        const hash = hashFile(gpa, cpath, cst, prevFor(prev, id, cpath), &held) orelse continue;
        out.append(a, .{
            .source = .web,
            .id = a.dupe(u8, id) catch continue,
            .title = if (m.title.len > 0) m.title else m.url,
            .kind = m.ext,
            .render = art.renderOf(cname),
            .path = cpath,
            .root = dir,
            .hash = hash,
            .mtime = if (m.fetched > 0) m.fetched else cst.mtime,
            .size = cst.size,
            .url = m.url,
            .added = m.added,
        }) catch continue;
    }
}

// claude.ai artifacts: `<support>/artifact-claudeweb/<key>/meta.json`, `content.<ext>` and `v<N>.<ext>`, written by
// ui/claudeweb.zig after a sync. One folder per artifact; its versions are the `v<N>` files.

pub const ClaudeWebVersion = struct { file: []const u8, at: i64 };
pub const ClaudeWebMeta = struct {
    conv: []const u8,
    artifact: []const u8,
    title: []const u8,
    ext: []const u8,
    created: i64,
    updated: i64,
    url: []const u8,
    versions: []const ClaudeWebVersion,
    /// True while the row holds only the "not downloaded" link note.
    stub: bool = false,
};

pub fn parseClaudeWebMeta(a: std.mem.Allocator, bytes: []const u8) ?ClaudeWebMeta {
    const parsed = std.json.parseFromSlice(ClaudeWebMeta, a, bytes, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return null;
    const m = parsed.value;
    if (m.ext.len == 0 or m.ext.len > 8 or !art.safeName(m.ext)) return null;
    if (!std.mem.startsWith(u8, m.url, art.claude_web_prefix)) return null;
    for (m.versions) |v| if (!art.safeName(v.file)) return null;
    return m;
}

fn scanClaudeWeb(a: std.mem.Allocator, gpa: std.mem.Allocator, roots: Roots, prev: []const Entry, out: *std.ArrayList(Entry)) void {
    const base = z(a, "{s}/artifact-claudeweb", .{roots.support}) orelse return;
    var names = fsutil.listDir(gpa, base);
    defer fsutil.freeNames(gpa, &names);
    for (names.items) |key| {
        if (!art.safeName(key)) continue;
        const dir = z(a, "{s}/{s}", .{ base, key }) orelse continue;
        const mp = z(a, "{s}/meta.json", .{dir}) orelse continue;
        const mb = fsutil.readFile(gpa, mp, 1 << 20) orelse continue;
        defer gpa.free(mb);
        const m = parseClaudeWebMeta(a, mb) orelse continue;
        const cpath = z(a, "{s}/content.{s}", .{ dir, m.ext }) orelse continue;
        const cst = fsutil.stat(cpath) orelse continue;
        var held: ?[]u8 = null;
        defer if (held) |h| gpa.free(h);
        const id = a.dupe(u8, key) catch continue;
        const hash = hashFile(gpa, cpath, cst, prevFor(prev, id, cpath), &held) orelse continue;
        // Earlier versions are members; the newest version is the row itself.
        var members: std.ArrayList(art.Member) = .empty;
        if (m.versions.len > 1) for (m.versions[0 .. m.versions.len - 1], 0..) |v, i| {
            const vp = z(a, "{s}/{s}", .{ dir, v.file }) orelse continue;
            const vst = fsutil.stat(vp) orelse continue;
            const vb = fsutil.readFile(gpa, vp, max_content) orelse continue;
            defer gpa.free(vb);
            members.append(a, .{ .id = std.fmt.allocPrint(a, "{s}-v{d}", .{ key, i + 1 }) catch continue, .path = vp, .hash = art.hashHex(vb), .mtime = if (v.at > 0) v.at else vst.mtime }) catch continue;
        };
        const n_members: u32 = @intCast(members.items.len);
        out.append(a, .{
            .source = .claude,
            .id = id,
            .title = if (m.title.len > 0) m.title else m.artifact,
            .kind = m.ext,
            .render = art.renderOf(std.fmt.allocPrint(a, "x.{s}", .{m.ext}) catch continue),
            .path = cpath,
            .root = dir,
            .hash = hash,
            .mtime = if (m.updated > 0) m.updated else cst.mtime,
            .size = cst.size,
            .project = "claude.ai",
            .url = m.url,
            .added = m.created,
            .members = members.toOwnedSlice(a) catch &.{},
            .copies = n_members,
            .stub = m.stub,
        }) catch continue;
    }
}

pub const Fetched = struct {
    ok: bool,
    msg: [120]u8 = undefined,
    msg_len: usize = 0,

    fn fail(comptime fmt: []const u8, args: anytype) Fetched {
        var r = Fetched{ .ok = false };
        r.msg_len = if (std.fmt.bufPrint(&r.msg, fmt, args)) |t| t.len else |_| 0;
        return r;
    }

    pub fn text(self: *const Fetched) []const u8 {
        return self.msg[0..self.msg_len];
    }
};

pub const max_web_bytes: usize = 8 << 20;

/// Downloads `url` over HTTPS with curl (redirects stay on https, 8 MiB and 40 s caps) and stores it as a web artifact.
/// Blocks: call it from a worker thread. Reads no cookies and sends no credentials. The page is saved as it came; a
/// page that builds itself with scripts after loading (many app shells) is stored as its empty shell.
pub fn fetchWeb(gpa: std.mem.Allocator, support: []const u8, url: []const u8) Fetched {
    if (art.checkUrl(url)) |why| return Fetched.fail("{s}", .{why});
    var idb: [13]u8 = undefined;
    const id = art.webId(&idb, url);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = z(a, "{s}/artifact-web/{s}", .{ support, id }) orelse return Fetched.fail("Out of memory.", .{});
    const part = z(a, "{s}/fetch.part", .{dir}) orelse return Fetched.fail("Out of memory.", .{});
    paths.makeParents(part);
    var c: std.ArrayList(u8) = .empty;
    defer c.deinit(gpa);
    c.print(gpa, "curl -sS -L -f --max-redirs 5 --proto '=https' --proto-redir '=https' --max-filesize {d} --max-time 40 --connect-timeout 15 -A 'MeowTerm' -o ", .{max_web_bytes}) catch return Fetched.fail("Out of memory.", .{});
    control.quote(&c, gpa, part) catch return Fetched.fail("Out of memory.", .{});
    c.appendSlice(gpa, " -w '%{http_code} %{content_type}' ") catch return Fetched.fail("Out of memory.", .{});
    control.quote(&c, gpa, url) catch return Fetched.fail("Out of memory.", .{});
    c.appendSlice(gpa, " 2>/dev/null; echo \" exit=$?\"") catch return Fetched.fail("Out of memory.", .{});
    const cmd = gpa.dupeSentinel(u8, c.items, 0) catch return Fetched.fail("Out of memory.", .{});
    defer gpa.free(cmd);
    const out = fsutil.runShell(gpa, cmd, 4096) orelse return Fetched.fail("curl did not run.", .{});
    defer gpa.free(out);
    defer removeFile(gpa, part);
    const head = std.mem.trim(u8, out, " \r\n");
    const ei = std.mem.lastIndexOf(u8, head, " exit=") orelse return Fetched.fail("curl gave no answer.", .{});
    const code = std.fmt.parseInt(i32, head[ei + " exit=".len ..], 10) catch -1;
    var fields = std.mem.splitScalar(u8, head[0..ei], ' ');
    const http = std.fmt.parseInt(u16, fields.next() orelse "", 10) catch 0;
    const ctype = std.mem.trim(u8, fields.rest(), " ");
    if (code != 0) return switch (code) {
        6, 7 => Fetched.fail("No connection to the server.", .{}),
        28 => Fetched.fail("The server took too long.", .{}),
        22 => Fetched.fail("The server answered HTTP {d}.", .{http}),
        35, 51, 58, 60 => Fetched.fail("The secure connection failed.", .{}),
        63 => Fetched.fail("The page is larger than 8 MiB.", .{}),
        else => Fetched.fail("The download failed (curl {d}).", .{code}),
    };
    const ext = art.webExt(ctype, url) orelse return Fetched.fail("This content type is not shown: {s}", .{ctype[0..@min(ctype.len, 60)]});
    const bytes = fsutil.readFile(gpa, part, max_web_bytes + 1) orelse return Fetched.fail("Nothing was downloaded.", .{});
    defer gpa.free(bytes);
    if (bytes.len == 0 or bytes.len > max_web_bytes) return Fetched.fail("The page is empty or too large.", .{});
    const render = art.renderOf(std.fmt.allocPrint(a, "x.{s}", .{ext}) catch "x.txt");
    const after_scheme = url["https://".len..];
    const host_end = std.mem.indexOfAny(u8, after_scheme, "/?#") orelse after_scheme.len;
    const title = art.titleOf(bytes, render, after_scheme[0..host_end]);
    const content = z(a, "{s}/content.{s}", .{ dir, ext }) orelse return Fetched.fail("Out of memory.", .{});
    if (!fsutil.writeAtomic(content, bytes)) return Fetched.fail("The page could not be saved.", .{});
    const mp = z(a, "{s}/meta.json", .{dir}) orelse return Fetched.fail("Out of memory.", .{});
    var added = fsutil.now();
    if (fsutil.readFile(gpa, mp, 1 << 20)) |old| {
        defer gpa.free(old);
        if (parseWebMeta(a, old)) |m| if (m.added > 0) {
            added = m.added;
        };
    }
    var j: std.ArrayList(u8) = .empty;
    defer j.deinit(gpa);
    j.appendSlice(gpa, "{\"url\":") catch return Fetched.fail("Out of memory.", .{});
    art.jsonString(&j, gpa, url) catch return Fetched.fail("Out of memory.", .{});
    j.appendSlice(gpa, ",\"title\":") catch return Fetched.fail("Out of memory.", .{});
    art.jsonString(&j, gpa, title) catch return Fetched.fail("Out of memory.", .{});
    j.print(gpa, ",\"ext\":\"{s}\",\"fetched\":{d},\"added\":{d}}}", .{ ext, fsutil.now(), added }) catch return Fetched.fail("Out of memory.", .{});
    if (!fsutil.writeAtomic(mp, j.items)) return Fetched.fail("The page could not be saved.", .{});
    return .{ .ok = true };
}

fn removeFile(gpa: std.mem.Allocator, path: []const u8) void {
    var c: std.ArrayList(u8) = .empty;
    defer c.deinit(gpa);
    c.appendSlice(gpa, "rm -f ") catch return;
    control.quote(&c, gpa, path) catch return;
    const cmd = gpa.dupeSentinel(u8, c.items, 0) catch return;
    defer gpa.free(cmd);
    if (fsutil.runShell(gpa, cmd, 16)) |o| gpa.free(o);
}

test "web meta: only a valid address and a safe extension are read" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = parseWebMeta(a, "{\"url\":\"https://example.com/p\",\"title\":\"T\",\"ext\":\"html\",\"fetched\":7,\"added\":3}").?;
    try std.testing.expectEqualStrings("T", m.title);
    try std.testing.expectEqual(@as(i64, 3), m.added);
    try std.testing.expect(parseWebMeta(a, "{\"url\":\"http://example.com/p\",\"ext\":\"html\"}") == null);
    try std.testing.expect(parseWebMeta(a, "{\"url\":\"https://example.com/p\",\"ext\":\"../x\"}") == null);
    try std.testing.expect(parseWebMeta(a, "nope") == null);
}

// Snapshots: MeowTerm's own copies of Claude files, `<support>/artifact-snapshots/<id>/<hash12>.<ext>`

pub fn snapshotDir(a: std.mem.Allocator, support: []const u8, id: []const u8) ?[:0]u8 {
    if (!art.safeName(id)) return null;
    return z(a, "{s}/artifact-snapshots/{s}", .{ support, id });
}

fn snapshot(a: std.mem.Allocator, support: []const u8, id: []const u8, hash: *const [64]u8, name: []const u8, bytes: []const u8) void {
    const dir = snapshotDir(a, support, id) orelse return;
    const ext = art.extOf(name);
    if (ext.len == 0 or ext.len > 8 or !art.safeName(ext)) return;
    const file = z(a, "{s}/{s}.{s}", .{ dir, hash[0..12], ext }) orelse return;
    if (fsutil.exists(file)) return;
    var names = fsutil.listDir(std.heap.c_allocator, dir);
    defer fsutil.freeNames(std.heap.c_allocator, &names);
    if (names.items.len >= max_snapshots) return;
    paths.makeParents(file);
    _ = fsutil.writeAtomic(file, bytes);
}

pub const Version = struct {
    label: []const u8,
    path: []const u8,
    mtime: i64,
    /// The one the library shows now.
    current: bool,
};

/// Versions of an artifact, newest first. Kiro: `versions/v<N>.<ext>`; Claude: the file as it is now and MeowTerm's snapshots
/// of earlier contents (taken from the first time a change was seen). Strings are in `a`.
pub fn versionsOf(a: std.mem.Allocator, gpa: std.mem.Allocator, support: []const u8, e: Entry) []Version {
    var out: std.ArrayList(Version) = .empty;
    switch (e.source) {
        .kiro => {
            const dir = z(a, "{s}/versions", .{e.root}) orelse return &.{};
            var names = fsutil.listDir(gpa, dir);
            defer fsutil.freeNames(gpa, &names);
            for (names.items) |n| {
                if (n.len < 2 or n[0] != 'v') continue;
                const dot = std.mem.indexOfScalar(u8, n, '.') orelse n.len;
                const num = std.fmt.parseInt(u32, n[1..dot], 10) catch continue;
                const p = z(a, "{s}/{s}", .{ dir, n }) orelse continue;
                const st = fsutil.stat(p) orelse continue;
                out.append(a, .{
                    .label = std.fmt.allocPrint(a, "v{d}", .{num}) catch continue,
                    .path = p,
                    .mtime = st.mtime,
                    .current = num == e.version,
                }) catch continue;
            }
            std.mem.sort(Version, out.items, {}, newerFirst);
            // Labels sort by number, not by time, when times tie.
            std.mem.sort(Version, out.items, {}, byLabelDesc);
        },
        .web => out.append(a, .{ .label = "Fetched", .path = e.path, .mtime = e.mtime, .current = true }) catch return &.{},
        .claude => {
            out.append(a, .{ .label = "Now", .path = e.path, .mtime = e.mtime, .current = true }) catch return &.{};
            // The other files folded into this row are earlier versions of it.
            for (e.members) |m| {
                if (std.mem.eql(u8, &m.hash, &e.hash)) continue;
                out.append(a, .{ .label = if (art.isClaudeWeb(e)) "Earlier version" else "Earlier file", .path = m.path, .mtime = m.mtime, .current = false }) catch continue;
            }
            const ids = a.alloc([]const u8, 1 + e.members.len) catch return out.toOwnedSlice(a) catch &.{};
            ids[0] = e.id;
            for (e.members, 1..) |m, k| ids[k] = m.id;
            for (ids) |sid| if (snapshotDir(a, support, sid)) |dir| {
                var names = fsutil.listDir(gpa, dir);
                defer fsutil.freeNames(gpa, &names);
                for (names.items) |n| {
                    if (std.mem.startsWith(u8, n, e.hash[0..12])) continue;
                    const p = z(a, "{s}/{s}", .{ dir, n }) orelse continue;
                    const st = fsutil.stat(p) orelse continue;
                    out.append(a, .{
                        .label = std.fmt.allocPrint(a, "Seen {s}", .{n[0..@min(n.len, 12)]}) catch continue,
                        .path = p,
                        .mtime = st.mtime,
                        .current = false,
                    }) catch continue;
                }
            };
            std.mem.sort(Version, out.items[1..], {}, newerFirst);
        },
    }
    return out.toOwnedSlice(a) catch &.{};
}

fn newerFirst(_: void, x: Version, y: Version) bool {
    return x.mtime > y.mtime;
}

fn byLabelDesc(_: void, x: Version, y: Version) bool {
    const nx = std.fmt.parseInt(u32, x.label[1..], 10) catch 0;
    const ny = std.fmt.parseInt(u32, y.label[1..], 10) catch 0;
    return nx > ny;
}

test "scan reads Kiro artifacts and allowlisted Claude files, keeps snapshots of changes, never writes sources" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // The scratch folder is under the working directory, not /tmp.
    const base = try std.fmt.allocPrint(a, ".zig-cache/artscan-test-{d}", .{fsutil.now()});
    var kb: [300]u8 = undefined;
    const kdir = try std.fmt.bufPrintSentinel(&kb, "{s}/kiro/artifacts/my-slug/versions/x", .{base}, 0);
    paths.makeParents(kdir);
    const meta = try std.fmt.allocPrintSentinel(a, "{s}/kiro/artifacts/my-slug/meta.json", .{base}, 0);
    try std.testing.expect(fsutil.writeAtomic(meta, "{\"slug\":\"my-slug\",\"name\":\"Mine\",\"kind\":\"html\",\"version\":2,\"tags\":[\"x\"]}"));
    const cur = try std.fmt.allocPrintSentinel(a, "{s}/kiro/artifacts/my-slug/current.html", .{base}, 0);
    try std.testing.expect(fsutil.writeAtomic(cur, "<p>same</p>"));
    const v1 = try std.fmt.allocPrintSentinel(a, "{s}/kiro/artifacts/my-slug/versions/v1.html", .{base}, 0);
    try std.testing.expect(fsutil.writeAtomic(v1, "<p>old</p>"));
    const v2 = try std.fmt.allocPrintSentinel(a, "{s}/kiro/artifacts/my-slug/versions/v2.html", .{base}, 0);
    try std.testing.expect(fsutil.writeAtomic(v2, "<p>same</p>"));
    const ch = try std.fmt.allocPrintSentinel(a, "{s}/claude/projects/-Users-me-Proj/s1/tool-results/page.html", .{base}, 0);
    paths.makeParents(ch);
    try std.testing.expect(fsutil.writeAtomic(ch, "<title>Page</title>"));
    const skipped = try std.fmt.allocPrintSentinel(a, "{s}/claude/projects/-Users-me-Proj/s1/node_modules/x.html", .{base}, 0);
    paths.makeParents(skipped);
    try std.testing.expect(fsutil.writeAtomic(skipped, "<p>no</p>"));
    const roots = Roots{
        .kiro = try std.fmt.allocPrint(a, "{s}/kiro", .{base}),
        .claude = try std.fmt.allocPrint(a, "{s}/claude", .{base}),
        .support = try std.fmt.allocPrint(a, "{s}/support", .{base}),
    };
    const rows = scan(a, gpa, roots, &.{});
    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("my-slug", rows[0].id);
    try std.testing.expectEqualStrings("Page", rows[1].title);
    try std.testing.expectEqualStrings("Proj", rows[1].project);
    const vs = versionsOf(a, gpa, roots.support, rows[0]);
    try std.testing.expectEqual(@as(usize, 2), vs.len);
    try std.testing.expectEqualStrings("v2", vs[0].label);
    try std.testing.expect(vs[0].current);
    // A change keeps the first content as a snapshot.
    try std.testing.expect(fsutil.writeAtomic(ch, "<title>Page</title><p>more</p>"));
    const again = scan(a, gpa, roots, rows);
    const cv = versionsOf(a, gpa, roots.support, again[1]);
    try std.testing.expectEqual(@as(usize, 2), cv.len);
}
