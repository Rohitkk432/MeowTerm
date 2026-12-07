//! The artifact index: what the Artifacts tab lists, and MeowTerm's own notes about it. Sources are read only
//! (Kiro's artifact folders, Claude Code's project and job folders); MeowTerm never moves, edits or deletes a source
//! file. Everything the user decides (title, tags, star, folder, archive, keep, scripts trusted) lives in
//! `artifacts.json` next to `history.json`, keyed by the artifact's id. Pure Zig apart from load and save; the
//! disk scan is in artscan.zig.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");

const Sha256 = std.crypto.hash.sha2.Sha256;

/// The file name of the Artifacts tab's pseudo path: a file pane with this path shows the library, not a file.
pub const pseudo_path = "meow://artifacts";
/// A row whose source file is gone stays this long, marked missing.
pub const missing_keep_s: i64 = 30 * 86400;
pub const max_title = 200;
pub const max_tags = 5;

/// The prefix of one artifact's tab: `meow://artifact/<id>`. Such a tab shows that artifact only, with no library.
pub const viewer_prefix = "meow://artifact/";

/// A file pane with one of these paths shows an Artifacts view, not a file: the library or one artifact. The
/// tab strip, the sidebar and the file code must not treat it as a file on disk (no "deleted" strike-through).
pub fn isPseudo(path: []const u8) bool {
    return std.mem.eql(u8, path, pseudo_path) or viewerId(path) != null;
}

/// The artifact id of a viewer tab path, else null.
pub fn viewerId(path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, viewer_prefix)) return null;
    const id = path[viewer_prefix.len..];
    return if (id.len > 0) id else null;
}

/// `meow://artifact/<id>` for `buf`.
pub fn viewerPath(buf: []u8, id: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ viewer_prefix, id }) catch null;
}

/// The title a viewer tab shows. Set by the UI (it owns the index); the model only asks. The text is valid until the next call.
pub var title_hook: ?*const fn (id: []const u8) ?[]const u8 = null;

pub fn tabTitle(path: []const u8) []const u8 {
    if (viewerId(path)) |id| {
        if (title_hook) |f| if (f(id)) |t| return t;
        return "Artifact";
    }
    return "Artifacts";
}

/// Address prefix of an artifact synced from claude.ai (`Entry.url`). Such a row is one artifact keyed by its own id.
pub const claude_web_prefix = "https://claude.ai/";

/// Whether the local `~/.claude` scan feeds the Claude source (Settings `artifacts-claude-local`, off by default).
/// When off, a row an earlier scan took from a local file is dropped by `mergeScan`.
pub var keep_local_claude: bool = true;

pub fn isClaudeWeb(e: Entry) bool {
    return e.source == .claude and std.mem.startsWith(u8, e.url, claude_web_prefix);
}

pub const Source = enum {
    kiro,
    claude,
    /// A page MeowTerm fetched over HTTPS from a URL the user pasted (or a publication URL Kiro recorded).
    web,

    pub fn label(self: Source) []const u8 {
        return switch (self) {
            .kiro => "Kiro",
            .claude => "Claude",
            .web => "Web",
        };
    }
};

pub const Render = enum { html, markdown, image, text };

/// One artifact as the scan saw it. Every slice belongs to the arena of the `Index` that holds it.
pub const Entry = struct {
    source: Source,
    /// Kiro: the slug. Claude: `c` and 12 hex digits of the path's hash.
    id: []const u8,
    /// The source's own title (Kiro name, page title or first heading, else the file name).
    title: []const u8,
    /// Kiro's kind (`html`, `widget`, `image`, `dashboard`), or the file's extension for Claude.
    kind: []const u8,
    render: Render,
    /// The content file.
    path: []const u8,
    /// The artifact's own folder: Kiro's `<slug>` folder. For Claude the file's folder (never granted to a page).
    root: []const u8,
    /// Hex SHA-256 of the content.
    hash: [64]u8,
    mtime: i64,
    size: u64 = 0,
    /// Kiro's current version, 0 for Claude.
    version: u32 = 0,
    pinned: bool = false,
    auto_registered: bool = false,
    /// Kiro's tags, comma separated.
    tags: []const u8 = "",
    /// Kiro's folder path (`Proposals`, `A/B`), empty when it has none or the source is Claude.
    folder: []const u8 = "",
    /// Claude: the project or job the file sits under.
    project: []const u8 = "",
    /// The other source that holds the same bytes, with its path. Empty when there is none.
    also: ?Source = null,
    also_path: []const u8 = "",
    /// How many more Claude files were folded into this row (same bytes, or the same title in the same project).
    copies: u32 = 0,
    /// claude.ai row that holds only a link note: the content was listed but not downloaded.
    stub: bool = false,
    /// The folded files: this row shows the newest, these are its other versions. Not saved; a scan rebuilds them.
    members: []const Member = &.{},
    /// Set when a rescan did not find the source file; the row is dropped 30 days later.
    missing_since: i64 = 0,
    /// Web: the page's address. Kiro: the publication URL from `meta.json`, when the artifact was published. Else empty.
    url: []const u8 = "",
    /// When the row was first seen (Kiro: its creation time). Kept across rescans.
    added: i64 = 0,

    pub fn isMissing(self: Entry) bool {
        return self.missing_since != 0;
    }
};

/// A Claude file that is another version of the row it was folded into.
pub const Member = struct { id: []const u8, path: []const u8, hash: [64]u8, mtime: i64 };

pub const Index = struct {
    arena: std.heap.ArenaAllocator,
    entries: []Entry = &.{},

    pub fn init(gpa: std.mem.Allocator) Index {
        return .{ .arena = std.heap.ArenaAllocator.init(gpa) };
    }

    pub fn deinit(self: *Index) void {
        self.arena.deinit();
    }
};

// Hashing and text helpers

pub fn hashHex(bytes: []const u8) [64]u8 {
    var d: [32]u8 = undefined;
    Sha256.hash(bytes, &d, .{});
    return std.fmt.bytesToHex(d, .lower);
}

/// `c` and the first 12 hex digits of the path's hash: stable while the file stays where it is.
pub fn claudeId(buf: *[13]u8, path: []const u8) []const u8 {
    const h = hashHex(path);
    buf[0] = 'c';
    @memcpy(buf[1..], h[0..12]);
    return buf[0..13];
}

/// A file name part that is safe in a path and a shell word: letters, digits and `._-` only.
pub fn safeName(s: []const u8) bool {
    if (s.len == 0 or s.len > 128) return false;
    if (s[0] == '.') return false;
    for (s) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '_' or ch == '-')) return false;
    return true;
}

/// At most 200 bytes, never ending inside a UTF-8 character.
pub fn clampTitle(s: []const u8) []const u8 {
    if (s.len <= max_title) return s;
    var n: usize = max_title;
    while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
    return s[0..n];
}

pub fn extOf(path: []const u8) []const u8 {
    const e = std.fs.path.extension(path);
    return if (e.len > 0) e[1..] else e;
}

pub fn renderOf(path: []const u8) Render {
    const e = extOf(path);
    inline for (.{ "html", "htm" }) |x| if (std.ascii.eqlIgnoreCase(e, x)) return .html;
    inline for (.{ "md", "markdown" }) |x| if (std.ascii.eqlIgnoreCase(e, x)) return .markdown;
    inline for (.{ "png", "jpg", "jpeg", "gif", "webp", "svg" }) |x| if (std.ascii.eqlIgnoreCase(e, x)) return .image;
    return .text;
}

/// `2026-12-03T09:18:25.509197+00:00` as seconds since the epoch. Null when it is not that shape.
pub fn parseIso(s: []const u8) ?i64 {
    if (s.len < 19 or s[4] != '-' or s[7] != '-' or (s[10] != 'T' and s[10] != ' ') or s[13] != ':' or s[16] != ':') return null;
    const y = std.fmt.parseInt(i64, s[0..4], 10) catch return null;
    const mo = std.fmt.parseInt(i64, s[5..7], 10) catch return null;
    const d = std.fmt.parseInt(i64, s[8..10], 10) catch return null;
    const h = std.fmt.parseInt(i64, s[11..13], 10) catch return null;
    const mi = std.fmt.parseInt(i64, s[14..16], 10) catch return null;
    const se = std.fmt.parseInt(i64, s[17..19], 10) catch return null;
    if (mo < 1 or mo > 12 or d < 1 or d > 31) return null;
    // Days from civil (Howard Hinnant).
    const yy = if (mo <= 2) y - 1 else y;
    const era = @divFloor(yy, 400);
    const yoe = yy - era * 400;
    const mp = @mod(mo + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    const days = era * 146097 + doe - 719468;
    var t = days * 86400 + h * 3600 + mi * 60 + se;
    // A numeric offset at the end (`+05:30`) moves it back to UTC.
    if (s.len >= 25 and (s[s.len - 6] == '+' or s[s.len - 6] == '-') and s[s.len - 3] == ':') {
        const oh = std.fmt.parseInt(i64, s[s.len - 5 .. s.len - 3], 10) catch return t;
        const om = std.fmt.parseInt(i64, s[s.len - 2 ..], 10) catch return t;
        const off = oh * 3600 + om * 60;
        t += if (s[s.len - 6] == '+') -off else off;
    }
    return t;
}

// Kiro

pub const KiroMeta = struct {
    slug: []const u8,
    name: []const u8,
    kind: []const u8,
    pinned: bool,
    auto_registered: bool,
    version: u32,
    created: i64,
    updated: i64,
    tags: []const u8,
    folder_id: []const u8,
    /// The address Kiro recorded when it published the artifact, or empty. Only an https address that passes `checkUrl`.
    publication_url: []const u8 = "",
};

fn strOf(o: std.json.ObjectMap, k: []const u8) []const u8 {
    return if (o.get(k)) |v| (if (v == .string) v.string else "") else "";
}

fn flag(o: std.json.ObjectMap, k: []const u8) bool {
    return if (o.get(k)) |v| (v == .bool and v.bool) else false;
}

/// `meta.json` of a Kiro artifact. Strings are copied into `a`. Null when it is not an object with a slug.
pub fn parseKiroMeta(a: std.mem.Allocator, bytes: []const u8) ?KiroMeta {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return null;
    defer parsed.deinit();
    const o = switch (parsed.value) {
        .object => |o| o,
        else => return null,
    };
    const slug = strOf(o, "slug");
    if (slug.len == 0) return null;
    var tags: std.ArrayList(u8) = .empty;
    if (o.get("tags")) |tv| if (tv == .array) for (tv.array.items) |t| if (t == .string and t.string.len > 0) {
        if (tags.items.len > 0) tags.append(a, ',') catch return null;
        tags.appendSlice(a, t.string) catch return null;
    };
    const ver: u32 = if (o.get("version")) |v| (if (v == .integer and v.integer > 0) @intCast(@min(v.integer, 1 << 30)) else 0) else 0;
    return .{
        .slug = a.dupe(u8, slug) catch return null,
        .name = a.dupe(u8, strOf(o, "name")) catch return null,
        .kind = a.dupe(u8, strOf(o, "kind")) catch return null,
        .pinned = flag(o, "pinned"),
        .auto_registered = flag(o, "auto_registered"),
        .version = ver,
        .created = parseIso(strOf(o, "created_at")) orelse 0,
        .updated = parseIso(strOf(o, "updated_at")) orelse 0,
        .tags = tags.toOwnedSlice(a) catch return null,
        .folder_id = a.dupe(u8, strOf(o, "folder_id")) catch return null,
        .publication_url = if (o.get("publication")) |pv| (publicationUrl(a, pv) orelse "") else "",
    };
}

// Web artifacts: addresses

pub const max_url = 2048;

/// Why an address cannot be fetched, or null when it can. Only `https://` with a public-looking host: no user or
/// password in it, no spaces or control characters, no localhost, `.local`, `.internal` or private and loopback IPv4 ranges.
/// shortcut: a host name that resolves to a private address is not caught (no DNS check); redirects stay on https.
pub fn checkUrl(url: []const u8) ?[]const u8 {
    if (url.len > max_url) return "The address is too long.";
    if (!std.mem.startsWith(u8, url, "https://")) return "Only https:// addresses are fetched.";
    for (url) |ch| if (ch <= 0x20 or ch == 0x7f or ch == '\\' or ch == '\'' or ch == '"' or ch == '`') return "The address has a space or a character that is not allowed.";
    const rest = url["https://".len..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    const authority = rest[0..end];
    if (authority.len == 0) return "The address has no host.";
    if (std.mem.indexOfScalar(u8, authority, '@') != null) return "An address with a user name or password is refused.";
    if (authority[0] == '[') return "IPv6 addresses are refused.";
    const colon = std.mem.lastIndexOfScalar(u8, authority, ':');
    const host = if (colon) |c| authority[0..c] else authority;
    if (colon) |c| {
        const port = std.fmt.parseInt(u16, authority[c + 1 ..], 10) catch return "The port is not a number.";
        if (port == 0) return "The port is not valid.";
    }
    if (host.len == 0 or host[0] == '.' or host[host.len - 1] == '.') return "The host name is not valid.";
    for (host) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-')) return "The host name is not valid.";
    if (std.mem.indexOfScalar(u8, host, '.') == null) return "The host name has no dot: local names are refused.";
    inline for (.{ ".local", ".localhost", ".internal", ".lan", ".home", ".corp" }) |suffix| {
        if (std.ascii.endsWithIgnoreCase(host, suffix)) return "A local host name is refused.";
    }
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return "A local host name is refused.";
    if (privateIpv4(host)) return "A private or loopback IP address is refused.";
    return null;
}

fn privateIpv4(host: []const u8) bool {
    var parts: [4]u16 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, host, '.');
    while (it.next()) |p| {
        if (n >= 4) return false;
        parts[n] = std.fmt.parseInt(u16, p, 10) catch return false;
        n += 1;
    }
    if (n != 4) return false;
    const a = parts[0];
    const b = parts[1];
    return a == 0 or a == 10 or a == 127 or (a == 169 and b == 254) or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168) or (a == 100 and b >= 64 and b <= 127);
}

/// The first https address in a Kiro `publication` value that passes `checkUrl`: a string, or an object (or an array
/// of objects) with one of the keys Kiro's deploy records use (`url`, `public_url`, `site_url`, `link`, `href`). A
/// copy in `a`. Null for `null`, a missing key, or an unusable address. Never guessed from the slug.
pub fn publicationUrl(a: std.mem.Allocator, v: std.json.Value) ?[]const u8 {
    switch (v) {
        .string => |s| {
            const t = std.mem.trim(u8, s, " \t\r\n");
            if (checkUrl(t) != null) return null;
            return a.dupe(u8, t) catch null;
        },
        .object => |o| {
            inline for (.{ "url", "public_url", "site_url", "link", "href" }) |k| {
                if (o.get(k)) |x| if (x == .string) if (publicationUrl(a, x)) |found| return found;
            }
            return null;
        },
        .array => |arr| {
            for (arr.items) |x| if (publicationUrl(a, x)) |found| return found;
            return null;
        },
        else => return null,
    }
}

/// Addresses typed or pasted: split at spaces, line breaks, commas and semicolons; empty parts dropped.
pub const UrlIter = struct {
    it: std.mem.TokenIterator(u8, .any),

    pub fn init(text: []const u8) UrlIter {
        return .{ .it = std.mem.tokenizeAny(u8, text, " \t\r\n,;<>") };
    }

    pub fn next(self: *UrlIter) ?[]const u8 {
        return self.it.next();
    }
};

/// `w` and 12 hex digits of the address's hash: the same address is always the same artifact.
pub fn webId(buf: *[13]u8, url: []const u8) []const u8 {
    const h = hashHex(url);
    buf[0] = 'w';
    @memcpy(buf[1..], h[0..12]);
    return buf[0..13];
}

/// The file extension for a fetched page from its content type, else from the address's path. Null for a type
/// that is not shown (scripts, archives, video).
pub fn webExt(content_type: []const u8, url: []const u8) ?[]const u8 {
    var ct_buf: [96]u8 = undefined;
    const raw = content_type[0..@min(content_type.len, ct_buf.len)];
    const ct = std.ascii.lowerString(&ct_buf, raw);
    const semi = std.mem.indexOfScalar(u8, ct, ';') orelse ct.len;
    const mt = std.mem.trim(u8, ct[0..semi], " \t");
    if (std.mem.eql(u8, mt, "text/html") or std.mem.eql(u8, mt, "application/xhtml+xml")) return "html";
    if (std.mem.eql(u8, mt, "text/markdown") or std.mem.eql(u8, mt, "text/x-markdown")) return "md";
    if (std.mem.eql(u8, mt, "image/png")) return "png";
    if (std.mem.eql(u8, mt, "image/jpeg")) return "jpg";
    if (std.mem.eql(u8, mt, "image/gif")) return "gif";
    if (std.mem.eql(u8, mt, "image/webp")) return "webp";
    if (std.mem.eql(u8, mt, "image/svg+xml")) return "svg";
    if (std.mem.eql(u8, mt, "text/plain")) {
        const end = std.mem.indexOfAny(u8, url, "?#") orelse url.len;
        const e = extOf(url[0..end]);
        if (std.ascii.eqlIgnoreCase(e, "md") or std.ascii.eqlIgnoreCase(e, "markdown")) return "md";
        return "txt";
    }
    return null;
}

pub const KiroFolder = struct { id: []const u8, name: []const u8, parent: []const u8 };

/// `artifact_folders.json`: a list of `{id, name, parent_id}`. Empty when it does not parse.
pub fn parseKiroFolders(a: std.mem.Allocator, bytes: []const u8) []KiroFolder {
    const parsed = std.json.parseFromSlice(std.json.Value, a, bytes, .{}) catch return &.{};
    defer parsed.deinit();
    if (parsed.value != .array) return &.{};
    var out: std.ArrayList(KiroFolder) = .empty;
    for (parsed.value.array.items) |it| {
        if (it != .object) continue;
        const id = strOf(it.object, "id");
        const name = strOf(it.object, "name");
        if (id.len == 0 or name.len == 0) continue;
        out.append(a, .{
            .id = a.dupe(u8, id) catch continue,
            .name = a.dupe(u8, name) catch continue,
            .parent = a.dupe(u8, strOf(it.object, "parent_id")) catch continue,
        }) catch continue;
    }
    return out.toOwnedSlice(a) catch &.{};
}

/// `Parent/Child` for a folder id, built into `a`. Empty for an empty or unknown id; a parent loop stops after 8 levels.
pub fn kiroFolderPath(a: std.mem.Allocator, folders: []const KiroFolder, id: []const u8) []const u8 {
    if (id.len == 0) return "";
    var parts: [8][]const u8 = undefined;
    var n: usize = 0;
    var cur = id;
    while (cur.len > 0 and n < parts.len) {
        const f = for (folders) |f| {
            if (std.mem.eql(u8, f.id, cur)) break f;
        } else break;
        parts[n] = f.name;
        n += 1;
        cur = f.parent;
    }
    if (n == 0) return "";
    var out: std.ArrayList(u8) = .empty;
    var i: usize = n;
    while (i > 0) {
        i -= 1;
        if (out.items.len > 0) out.append(a, '/') catch return "";
        out.appendSlice(a, parts[i]) catch return "";
    }
    return out.toOwnedSlice(a) catch "";
}

// Claude

/// Folders the scan never enters.
pub fn skipDir(name: []const u8) bool {
    if (name.len == 0 or name[0] == '.') return true;
    const skip = [_][]const u8{ "node_modules", "cache", "caches", "Cache", "Caches", "__pycache__", "dist", "build", "target", "vendor", "memory", "subagents", "shell-snapshots", "statsig", "todos" };
    for (skip) |s| if (std.mem.eql(u8, name, s)) return true;
    return false;
}

pub const max_claude_size: u64 = 8 << 20;
const max_depth: usize = 9;

/// Whether a file under the Claude folder is an artifact. `rel` is relative to `~/.claude`
/// (`projects/<project>/<session>/tool-results/artifact-x.html`). Only `projects/` and `jobs/` are read; `.html` anywhere
/// in them, `.md` only in a session's `tool-results` and in job folders. Transcripts (`.jsonl`), dependency and cache
/// folders and hidden folders are skipped, as is anything empty or over 8 MiB.
pub fn claudeAccept(rel: []const u8, size: u64) bool {
    if (size == 0 or size > max_claude_size) return false;
    var it = std.mem.splitScalar(u8, rel, '/');
    const first = it.next() orelse return false;
    const in_jobs = std.mem.eql(u8, first, "jobs");
    if (!in_jobs and !std.mem.eql(u8, first, "projects")) return false;
    var depth: usize = 1;
    var in_results = false;
    var last: []const u8 = "";
    while (it.next()) |part| {
        depth += 1;
        if (part.len == 0) return false;
        last = part;
        if (it.peek() != null) {
            if (skipDir(part)) return false;
            if (std.mem.eql(u8, part, "tool-results")) in_results = true;
        }
    }
    if (depth < 3 or depth > max_depth) return false;
    if (last.len == 0 or last[0] == '.') return false;
    return switch (renderOf(last)) {
        .html => true,
        .markdown => in_jobs or in_results,
        else => false,
    };
}

/// The project label of a Claude file: `Developer` for `projects/-Users-rohit-Developer/...`, `job 2409bf5c` for
/// `jobs/2409bf5c/...`. Built into `buf`.
pub fn claudeProject(buf: []u8, rel: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, rel, '/');
    const first = it.next() orelse return "";
    const second = it.next() orelse return "";
    if (std.mem.eql(u8, first, "jobs")) return std.fmt.bufPrint(buf, "job {s}", .{second}) catch "job";
    var enc = second;
    if (std.mem.startsWith(u8, enc, "-Users-")) {
        enc = enc["-Users-".len..];
        enc = if (std.mem.indexOfScalar(u8, enc, '-')) |i| enc[i + 1 ..] else "";
    }
    enc = std.mem.trim(u8, enc, "-");
    if (enc.len == 0) return "Home";
    const n = @min(enc.len, buf.len);
    @memcpy(buf[0..n], enc[0..n]);
    return buf[0..n];
}

/// The page title, else the first `# ` heading, else the file name without its extension. A slice of `bytes`
/// or of `name`.
pub fn titleOf(bytes: []const u8, render: Render, name: []const u8) []const u8 {
    const head = bytes[0..@min(bytes.len, 64 * 1024)];
    switch (render) {
        .html => if (indexOfIgnoreCase(head, "<title")) |i| {
            if (std.mem.indexOfScalarPos(u8, head, i, '>')) |gt| {
                const end = indexOfIgnoreCase(head[gt + 1 ..], "</title") orelse head.len - gt - 1;
                const t = std.mem.trim(u8, head[gt + 1 ..][0..end], " \t\r\n");
                if (t.len > 0) return clampTitle(t);
            }
        },
        .markdown => {
            var lines = std.mem.splitScalar(u8, head, '\n');
            while (lines.next()) |l| {
                const t = std.mem.trim(u8, l, " \t\r");
                if (std.mem.startsWith(u8, t, "# ")) {
                    const h = std.mem.trim(u8, t[2..], " \t#");
                    if (h.len > 0) return clampTitle(h);
                }
            }
        },
        else => {},
    }
    const stem = name[0 .. name.len - std.fs.path.extension(name).len];
    return if (stem.len > 0) clampTitle(stem) else clampTitle(name);
}

fn indexOfIgnoreCase(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or hay.len < needle.len) return null;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return i;
    }
    return null;
}

// Merging a scan into the index

/// Folds the scan into one list. A Claude file that holds the same bytes as a Kiro artifact becomes that row's
/// "also in"; Claude files with the same bytes collapse to the newest, with a copy count. A row the scan did not find
/// stays, marked missing, for 30 days. Slices of the result are copied into `a`.
pub fn mergeScan(a: std.mem.Allocator, prev: []const Entry, scanned: []const Entry, now: i64) ![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(a);
    for (scanned) |e| try seen.put(a, e.id, {});
    var folded: std.StringHashMapUnmanaged(void) = .empty;
    defer folded.deinit(a);

    // Kiro rows first: each takes the first Claude file with its bytes.
    for (scanned) |e| {
        if (e.source != .kiro) continue;
        var row = try dupeEntry(a, e);
        row.missing_since = 0;
        for (scanned) |c| {
            if (c.source != .claude or isClaudeWeb(c) or !std.mem.eql(u8, &c.hash, &e.hash)) continue;
            if (row.also == null) {
                row.also = .claude;
                row.also_path = try a.dupe(u8, c.path);
            } else row.copies += 1;
            try folded.put(a, c.id, {});
        }
        try out.append(a, row);
    }
    // Web rows: one per address, never folded with another source.
    for (scanned) |e| {
        if (e.source != .web) continue;
        var row = try dupeEntry(a, e);
        row.missing_since = 0;
        try out.append(a, row);
    }
    // Claude rows: all of them for now; `collapseClaude` below makes one row per artifact.
    for (scanned) |c| {
        if (c.source != .claude or folded.contains(c.id)) continue;
        var row = try dupeEntry(a, c);
        row.missing_since = 0;
        try out.append(a, row);
    }
    // The first sight of a row is kept: Kiro's creation time, else the file's own time on the first scan.
    for (out.items) |*row| {
        var first: i64 = 0;
        for (prev) |p| if (std.mem.eql(u8, p.id, row.id)) {
            first = p.added;
            break;
        };
        row.added = if (first > 0) first else if (row.added > 0) row.added else row.mtime;
    }
    // Rows from before that are gone.
    for (prev) |p| {
        if (seen.contains(p.id)) continue;
        // A claude.ai artifact the sync removed was deleted online: it goes at once. A local Claude file goes when that scan is off.
        if (isClaudeWeb(p)) continue;
        if (p.source == .claude and !keep_local_claude) continue;
        var row = try dupeEntry(a, p);
        if (row.missing_since == 0) row.missing_since = now;
        if (now - row.missing_since > missing_keep_s) continue;
        try out.append(a, row);
    }
    return collapseClaude(a, out.items);
}

fn titleTrim(t: []const u8) []const u8 {
    return std.mem.trim(u8, t, " \t\r\n");
}

/// Two Claude rows are one artifact when they hold the same bytes, or carry the same title in the same project. A title
/// that is only the file's own name says nothing (many `index.html`), so such a row needs the same bytes.
fn sameClaudeArtifact(x: Entry, y: Entry) bool {
    if (isClaudeWeb(x) or isClaudeWeb(y)) return std.mem.eql(u8, x.id, y.id);
    if (std.mem.eql(u8, x.id, y.id) or std.mem.eql(u8, &x.hash, &y.hash)) return true;
    const tx = titleTrim(x.title);
    if (tx.len == 0 or !std.ascii.eqlIgnoreCase(tx, titleTrim(y.title))) return false;
    if (!std.mem.eql(u8, x.project, y.project)) return false;
    return !std.mem.eql(u8, tx, std.fs.path.basename(x.path));
}

/// The row shown for a group: one that still exists beats a missing one, then the newest file, then the lower id.
fn betterRow(x: Entry, y: Entry) bool {
    if ((x.missing_since == 0) != (y.missing_since == 0)) return x.missing_since == 0;
    if (x.mtime != y.mtime) return x.mtime > y.mtime;
    return std.mem.lessThan(u8, x.id, y.id);
}

/// One row per Claude artifact: the newest file of each group is the visible row and the others are its `members`
/// (its version list). Kiro and web rows pass through unchanged, in place. No file is touched. Strings of the result
/// are the rows' own, the member list is in `a`.
pub fn collapseClaude(a: std.mem.Allocator, rows: []const Entry) ![]Entry {
    const taken = try a.alloc(bool, rows.len);
    @memset(taken, false);
    var out: std.ArrayList(Entry) = .empty;
    for (rows, 0..) |r, i| {
        if (taken[i]) continue;
        taken[i] = true;
        if (r.source != .claude) {
            try out.append(a, r);
            continue;
        }
        var best = r;
        var added = r.added;
        var members: std.ArrayList(Member) = .empty;
        var group: std.ArrayList(Entry) = .empty;
        try group.append(a, r);
        for (rows[i + 1 ..], i + 1..) |o, j| {
            if (taken[j] or o.source != .claude or !sameClaudeArtifact(r, o)) continue;
            taken[j] = true;
            try group.append(a, o);
        }
        for (group.items) |g| {
            if (betterRow(g, best)) best = g;
            if (g.added > 0 and (added == 0 or g.added < added)) added = g.added;
        }
        for (group.items) |g| {
            if (std.mem.eql(u8, g.id, best.id)) continue;
            try members.append(a, .{ .id = g.id, .path = g.path, .hash = g.hash, .mtime = g.mtime });
            try members.appendSlice(a, g.members);
        }
        try members.appendSlice(a, best.members);
        best.members = try members.toOwnedSlice(a);
        best.copies = @intCast(best.members.len);
        best.added = added;
        try out.append(a, best);
    }
    return out.toOwnedSlice(a);
}

fn dupeEntry(a: std.mem.Allocator, e: Entry) !Entry {
    var r = e;
    r.id = try a.dupe(u8, e.id);
    r.title = try a.dupe(u8, e.title);
    r.kind = try a.dupe(u8, e.kind);
    r.path = try a.dupe(u8, e.path);
    r.root = try a.dupe(u8, e.root);
    r.tags = try a.dupe(u8, e.tags);
    r.folder = try a.dupe(u8, e.folder);
    r.project = try a.dupe(u8, e.project);
    r.also_path = try a.dupe(u8, e.also_path);
    r.url = try a.dupe(u8, e.url);
    const ms = try a.alloc(Member, e.members.len);
    for (e.members, 0..) |m, k| ms[k] = .{ .id = try a.dupe(u8, m.id), .path = try a.dupe(u8, m.path), .hash = m.hash, .mtime = m.mtime };
    r.members = ms;
    return r;
}

// MeowTerm's own notes about artifacts

pub const Meta = struct {
    title: ?[]u8 = null,
    /// Comma separated, at most 5.
    tags: ?[]u8 = null,
    /// A virtual folder path (`meowterm/designs`). For a Claude file this is the only folder it has.
    folder: ?[]u8 = null,
    starred: bool = false,
    archived: bool = false,
    /// Kept in MeowTerm's index: leaves the Inbox. Kiro's own pin is not touched.
    kept: bool = false,
    /// Removed from the index view. The source file stays where it is.
    hidden: bool = false,

    fn isBlank(m: Meta) bool {
        return m.title == null and m.tags == null and m.folder == null and !m.starred and !m.archived and !m.kept and !m.hidden;
    }
};

/// An artifact filed in a second folder by Copy and Paste. Only a reference: the artifact keeps one home (its folder or
/// Kiro's own) and the source file is never copied.
pub const Link = struct { id: []u8, folder: []u8 };

pub const Prefs = struct {
    sort: Sort = .{},
    /// Grid (true) or list.
    grid: bool = true,
};

pub const Store = struct {
    gpa: std.mem.Allocator,
    map: std.StringHashMapUnmanaged(Meta) = .empty,
    /// Content hashes (hex) the user let run scripts for. A changed file has a new hash and asks again.
    trust: std.StringHashMapUnmanaged(void) = .empty,
    /// How the library is ordered and shown. Kept in `artifacts.json` under `prefs`.
    prefs: Prefs = .{},
    /// Extra folder placements made by Copy and Paste.
    links: std.ArrayList(Link) = .empty,
    /// Folders made on purpose, so an empty one stays in the tree.
    made: std.ArrayList([]u8) = .empty,

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Store) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            self.gpa.free(e.key_ptr.*);
            if (e.value_ptr.title) |t| self.gpa.free(t);
            if (e.value_ptr.tags) |t| self.gpa.free(t);
            if (e.value_ptr.folder) |t| self.gpa.free(t);
        }
        self.map.deinit(self.gpa);
        var tk = self.trust.keyIterator();
        while (tk.next()) |k| self.gpa.free(k.*);
        self.trust.deinit(self.gpa);
        for (self.links.items) |l| {
            self.gpa.free(l.id);
            self.gpa.free(l.folder);
        }
        self.links.deinit(self.gpa);
        for (self.made.items) |f| self.gpa.free(f);
        self.made.deinit(self.gpa);
    }

    /// Drops what the user filed about `id` (title, tags, folder, star, placements): the artifact is gone for good.
    pub fn forget(self: *Store, id: []const u8) void {
        if (self.map.fetchRemove(id)) |kv| {
            self.gpa.free(kv.key);
            if (kv.value.title) |t| self.gpa.free(t);
            if (kv.value.tags) |t| self.gpa.free(t);
            if (kv.value.folder) |t| self.gpa.free(t);
        }
        var i: usize = 0;
        while (i < self.links.items.len) {
            if (std.mem.eql(u8, self.links.items[i].id, id)) {
                const gone = self.links.orderedRemove(i);
                self.gpa.free(gone.id);
                self.gpa.free(gone.folder);
            } else i += 1;
        }
    }

    pub fn hasLinkIn(self: *const Store, id: []const u8, folder: []const u8) bool {
        return self.hasLink(id, folder);
    }

    fn hasLink(self: *const Store, id: []const u8, folder: []const u8) bool {
        for (self.links.items) |l| if (std.mem.eql(u8, l.id, id) and std.mem.eql(u8, l.folder, folder)) return true;
        return false;
    }

    /// Makes `path` a folder that stays in the tree while empty. Returns the cleaned path, or null when nothing is left of it.
    pub fn addFolder(self: *Store, buf: []u8, path: []const u8) !?[]const u8 {
        const clean = normalizeFolder(buf, path);
        if (clean.len == 0) return null;
        for (self.made.items) |f| if (std.mem.eql(u8, f, clean)) return clean;
        try self.made.append(self.gpa, try self.gpa.dupe(u8, clean));
        return clean;
    }

    /// Files `e` in a second folder (Copy and Paste). A reference only. False when it already sits there, by its own
    /// folder or an earlier paste, or when the folder path is empty.
    pub fn addLink(self: *Store, e: Entry, folder: []const u8) !bool {
        var buf: [256]u8 = undefined;
        const clean = normalizeFolder(&buf, folder);
        if (clean.len == 0) return false;
        if (std.mem.eql(u8, folderOf(self, e), clean) or self.hasLink(e.id, clean)) return false;
        const id = try self.gpa.dupe(u8, e.id);
        errdefer self.gpa.free(id);
        const f = try self.gpa.dupe(u8, clean);
        errdefer self.gpa.free(f);
        try self.links.append(self.gpa, .{ .id = id, .folder = f });
        return true;
    }

    /// Takes the placement of `e` in `folder` away. Its own folder is not a placement: this only removes a pasted one.
    pub fn removeLink(self: *Store, id: []const u8, folder: []const u8) bool {
        for (self.links.items, 0..) |l, i| if (std.mem.eql(u8, l.id, id) and std.mem.eql(u8, l.folder, folder)) {
            const gone = self.links.orderedRemove(i);
            self.gpa.free(gone.id);
            self.gpa.free(gone.folder);
            return true;
        };
        return false;
    }

    /// Moves `e` into `folder`: its home folder becomes `folder` and a pasted placement there is dropped as a duplicate.
    /// Pasted placements elsewhere stay. The source file is not touched.
    pub fn moveTo(self: *Store, id: []const u8, folder: []const u8) !void {
        try self.setFolder(id, folder);
        var buf: [256]u8 = undefined;
        _ = self.removeLink(id, normalizeFolder(&buf, folder));
    }

    /// A row that folded other files shows the newest one, whose id may be new: the folders, tags, stars and title the
    /// user gave an older id come along, only where the shown row has none of its own. Nothing is removed from the old ids.
    /// Returns whether anything changed (the caller saves).
    pub fn adoptMeta(self: *Store, entries: []const Entry) !bool {
        var changed = false;
        for (entries) |e| {
            for (e.members) |m| {
                const from = self.map.getPtr(m.id) orelse continue;
                if (from.isBlank()) continue;
                const src = from.*;
                const to = try self.ensure(e.id);
                if (to.title == null and src.title != null) {
                    try self.setText(&to.title, src.title.?);
                    changed = true;
                }
                if (to.tags == null and src.tags != null) {
                    try self.setText(&to.tags, src.tags.?);
                    changed = true;
                }
                if (to.folder == null and src.folder != null) {
                    try self.setText(&to.folder, src.folder.?);
                    changed = true;
                }
                if (src.starred and !to.starred) {
                    to.starred = true;
                    changed = true;
                }
                if (src.kept and !to.kept) {
                    to.kept = true;
                    changed = true;
                }
                if (src.archived and !to.archived and !to.starred and src.folder == null) {
                    // An archived older version archives the artifact only when nothing else was said about it.
                    to.archived = true;
                    changed = true;
                }
                if (src.hidden and !to.hidden) {
                    to.hidden = true;
                    changed = true;
                }
            }
        }
        return changed;
    }

    pub fn get(self: *const Store, id: []const u8) ?*const Meta {
        return self.map.getPtr(id);
    }

    fn ensure(self: *Store, id: []const u8) !*Meta {
        if (self.map.getPtr(id)) |m| return m;
        const owned = try self.gpa.dupe(u8, id);
        errdefer self.gpa.free(owned);
        try self.map.put(self.gpa, owned, .{});
        return self.map.getPtr(owned).?;
    }

    fn setText(self: *Store, slot: *?[]u8, text: ?[]const u8) !void {
        const copy = if (text) |t| try self.gpa.dupe(u8, t) else null;
        if (slot.*) |old| self.gpa.free(old);
        slot.* = copy;
    }

    /// Blank text clears the user title.
    pub fn setTitle(self: *Store, id: []const u8, title: []const u8) !void {
        const m = try self.ensure(id);
        const t = clampTitle(std.mem.trim(u8, title, " \t\r\n"));
        try self.setText(&m.title, if (t.len == 0) null else t);
    }

    /// Tags are trimmed, lower-cased by the caller if it wants, de-duplicated and cut to five.
    pub fn setTags(self: *Store, id: []const u8, text: []const u8) !void {
        const m = try self.ensure(id);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(self.gpa);
        var n: usize = 0;
        var it = std.mem.tokenizeAny(u8, text, ", \t\r\n");
        while (it.next()) |t| {
            if (n >= max_tags) break;
            if (hasTag(out.items, t)) continue;
            if (out.items.len > 0) try out.append(self.gpa, ',');
            try out.appendSlice(self.gpa, t[0..@min(t.len, 32)]);
            n += 1;
        }
        try self.setText(&m.tags, if (out.items.len == 0) null else out.items);
    }

    /// A folder path: segments split by `/`, trimmed, empty ones dropped, two levels at most. Blank clears it.
    pub fn setFolder(self: *Store, id: []const u8, path: []const u8) !void {
        const m = try self.ensure(id);
        var buf: [256]u8 = undefined;
        const clean = normalizeFolder(&buf, path);
        try self.setText(&m.folder, if (clean.len == 0) null else clean);
    }

    pub fn setStarred(self: *Store, id: []const u8, on: bool) !void {
        (try self.ensure(id)).starred = on;
    }

    pub fn setArchived(self: *Store, id: []const u8, on: bool) !void {
        (try self.ensure(id)).archived = on;
    }

    pub fn setKept(self: *Store, id: []const u8, on: bool) !void {
        (try self.ensure(id)).kept = on;
    }

    pub fn setHidden(self: *Store, id: []const u8, on: bool) !void {
        (try self.ensure(id)).hidden = on;
    }

    pub fn setTrusted(self: *Store, hash: []const u8, on: bool) !void {
        if (hash.len != 64) return;
        if (on) {
            if (self.trust.contains(hash)) return;
            try self.trust.put(self.gpa, try self.gpa.dupe(u8, hash), {});
        } else if (self.trust.fetchRemove(hash)) |kv| self.gpa.free(kv.key);
    }

    pub fn isTrusted(self: *const Store, hash: []const u8) bool {
        return self.trust.contains(hash);
    }

    pub fn serialize(self: *const Store, gpa: std.mem.Allocator, entries: []const Entry) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.print(gpa, "{{\"version\":1,\"prefs\":{{\"sort\":\"{s}\",\"desc\":{},\"grid\":{}}},\"meta\":{{", .{ @tagName(self.prefs.sort.key), self.prefs.sort.desc, self.prefs.grid });
        var keys: std.ArrayList([]const u8) = .empty;
        defer keys.deinit(gpa);
        var it = self.map.iterator();
        while (it.next()) |e| if (!e.value_ptr.isBlank()) try keys.append(gpa, e.key_ptr.*);
        std.mem.sort([]const u8, keys.items, {}, lessStr);
        for (keys.items, 0..) |k, i| {
            const m = self.map.get(k).?;
            if (i > 0) try out.append(gpa, ',');
            try jsonString(&out, gpa, k);
            try out.appendSlice(gpa, ":{");
            if (m.title) |t| {
                try out.appendSlice(gpa, "\"title\":");
                try jsonString(&out, gpa, t);
                try out.append(gpa, ',');
            }
            if (m.tags) |t| {
                try out.appendSlice(gpa, "\"tags\":");
                try jsonString(&out, gpa, t);
                try out.append(gpa, ',');
            }
            if (m.folder) |t| {
                try out.appendSlice(gpa, "\"folder\":");
                try jsonString(&out, gpa, t);
                try out.append(gpa, ',');
            }
            try out.print(gpa, "\"starred\":{},\"archived\":{},\"kept\":{},\"hidden\":{}}}", .{ m.starred, m.archived, m.kept, m.hidden });
        }
        try out.appendSlice(gpa, "},\"trust\":[");
        var tkeys: std.ArrayList([]const u8) = .empty;
        defer tkeys.deinit(gpa);
        var tk = self.trust.keyIterator();
        while (tk.next()) |k| try tkeys.append(gpa, k.*);
        std.mem.sort([]const u8, tkeys.items, {}, lessStr);
        for (tkeys.items, 0..) |k, i| {
            if (i > 0) try out.append(gpa, ',');
            try jsonString(&out, gpa, k);
        }
        try out.appendSlice(gpa, "],\"folders\":[");
        for (self.made.items, 0..) |f, i| {
            if (i > 0) try out.append(gpa, ',');
            try jsonString(&out, gpa, f);
        }
        try out.appendSlice(gpa, "],\"links\":[");
        for (self.links.items, 0..) |l, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.appendSlice(gpa, "{\"id\":");
            try jsonString(&out, gpa, l.id);
            try out.appendSlice(gpa, ",\"folder\":");
            try jsonString(&out, gpa, l.folder);
            try out.append(gpa, '}');
        }
        try out.appendSlice(gpa, "],\"entries\":[");
        for (entries, 0..) |e, i| {
            if (i > 0) try out.append(gpa, ',');
            try out.print(gpa, "{{\"source\":\"{s}\",\"id\":", .{@tagName(e.source)});
            try jsonString(&out, gpa, e.id);
            inline for (.{ .{ "title", e.title }, .{ "kind", e.kind }, .{ "path", e.path }, .{ "root", e.root }, .{ "tags", e.tags }, .{ "folder", e.folder }, .{ "project", e.project }, .{ "also_path", e.also_path }, .{ "url", e.url } }) |f| {
                try out.print(gpa, ",\"{s}\":", .{f[0]});
                try jsonString(&out, gpa, f[1]);
            }
            try out.print(gpa, ",\"render\":\"{s}\",\"hash\":\"{s}\",\"mtime\":{d},\"size\":{d},\"version\":{d},\"pinned\":{},\"auto\":{},\"also\":\"{s}\",\"copies\":{d},\"missing_since\":{d},\"added\":{d},\"stub\":{}}}", .{
                @tagName(e.render), e.hash, e.mtime, e.size, e.version, e.pinned, e.auto_registered, if (e.also) |s| @tagName(s) else "", e.copies, e.missing_since, e.added, e.stub,
            });
        }
        try out.appendSlice(gpa, "]}");
        return out.toOwnedSlice(gpa);
    }

    /// Reads a file written by `serialize`. The rows go into `idx`.
    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8, idx: *Index) !Store {
        const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch return error.Corrupt;
        defer parsed.deinit();
        const root = switch (parsed.value) {
            .object => |o| o,
            else => return error.Corrupt,
        };
        const ver = root.get("version") orelse return error.Corrupt;
        if (ver != .integer or ver.integer != 1) return error.Corrupt;
        var st = Store.init(gpa);
        errdefer st.deinit();
        if (root.get("meta")) |mv| if (mv == .object) {
            var it = mv.object.iterator();
            while (it.next()) |e| {
                const o = switch (e.value_ptr.*) {
                    .object => |o| o,
                    else => continue,
                };
                const m = try st.ensure(e.key_ptr.*);
                if (o.get("title")) |v| if (v == .string) try st.setText(&m.title, clampTitle(v.string));
                if (o.get("tags")) |v| if (v == .string and v.string.len > 0) try st.setText(&m.tags, v.string);
                if (o.get("folder")) |v| if (v == .string and v.string.len > 0) try st.setText(&m.folder, v.string);
                m.starred = flag(o, "starred");
                m.archived = flag(o, "archived");
                m.kept = flag(o, "kept");
                m.hidden = flag(o, "hidden");
            }
        };
        if (root.get("prefs")) |pv| if (pv == .object) {
            const o = pv.object;
            if (std.meta.stringToEnum(SortKey, strOf(o, "sort"))) |k| st.prefs.sort.key = k;
            if (o.get("desc")) |d| if (d == .bool) {
                st.prefs.sort.desc = d.bool;
            };
            if (o.get("grid")) |g| if (g == .bool) {
                st.prefs.grid = g.bool;
            };
        };
        if (root.get("folders")) |fv| if (fv == .array) for (fv.array.items) |f| if (f == .string) {
            var nb: [256]u8 = undefined;
            _ = try st.addFolder(&nb, f.string);
        };
        if (root.get("links")) |lv| if (lv == .array) for (lv.array.items) |l| {
            if (l != .object) continue;
            const id = strOf(l.object, "id");
            var nb: [256]u8 = undefined;
            const folder = normalizeFolder(&nb, strOf(l.object, "folder"));
            if (id.len == 0 or folder.len == 0 or st.hasLink(id, folder)) continue;
            try st.links.append(gpa, .{ .id = try gpa.dupe(u8, id), .folder = try gpa.dupe(u8, folder) });
        };
        if (root.get("trust")) |tv| if (tv == .array) for (tv.array.items) |h| if (h == .string) try st.setTrusted(h.string, true);
        const a = idx.arena.allocator();
        var rows: std.ArrayList(Entry) = .empty;
        if (root.get("entries")) |ev| if (ev == .array) for (ev.array.items) |it| {
            if (it != .object) continue;
            const o = it.object;
            const src = std.meta.stringToEnum(Source, strOf(o, "source")) orelse continue;
            const h = strOf(o, "hash");
            if (h.len != 64 or strOf(o, "id").len == 0) continue;
            var row = Entry{
                .source = src,
                .id = try a.dupe(u8, strOf(o, "id")),
                .title = try a.dupe(u8, strOf(o, "title")),
                .kind = try a.dupe(u8, strOf(o, "kind")),
                .render = std.meta.stringToEnum(Render, strOf(o, "render")) orelse .text,
                .path = try a.dupe(u8, strOf(o, "path")),
                .root = try a.dupe(u8, strOf(o, "root")),
                .hash = undefined,
                .mtime = intOf(o, "mtime"),
            };
            @memcpy(&row.hash, h);
            row.size = @intCast(@max(0, intOf(o, "size")));
            row.version = @intCast(@max(0, intOf(o, "version")));
            row.pinned = flag(o, "pinned");
            row.auto_registered = flag(o, "auto");
            row.tags = try a.dupe(u8, strOf(o, "tags"));
            row.folder = try a.dupe(u8, strOf(o, "folder"));
            row.project = try a.dupe(u8, strOf(o, "project"));
            row.also = std.meta.stringToEnum(Source, strOf(o, "also"));
            row.also_path = try a.dupe(u8, strOf(o, "also_path"));
            row.copies = @intCast(@max(0, intOf(o, "copies")));
            row.missing_since = intOf(o, "missing_since");
            row.url = try a.dupe(u8, strOf(o, "url"));
            row.added = intOf(o, "added");
            row.stub = flag(o, "stub");
            try rows.append(a, row);
        };
        idx.entries = try rows.toOwnedSlice(a);
        return st;
    }
};

fn lessStr(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn intOf(o: std.json.ObjectMap, k: []const u8) i64 {
    return if (o.get(k)) |v| (if (v == .integer) v.integer else 0) else 0;
}

pub fn jsonString(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
    try out.append(gpa, '"');
    for (s) |ch| switch (ch) {
        '"' => try out.appendSlice(gpa, "\\\""),
        '\\' => try out.appendSlice(gpa, "\\\\"),
        '\n' => try out.appendSlice(gpa, "\\n"),
        '\r' => try out.appendSlice(gpa, "\\r"),
        '\t' => try out.appendSlice(gpa, "\\t"),
        0...8, 11, 12, 14...31 => try out.print(gpa, "\\u{x:0>4}", .{ch}),
        else => try out.append(gpa, ch),
    };
    try out.append(gpa, '"');
}

pub fn hasTag(tags: []const u8, tag: []const u8) bool {
    var it = std.mem.splitScalar(u8, tags, ',');
    while (it.next()) |t| if (std.ascii.eqlIgnoreCase(t, tag)) return true;
    return false;
}

/// Segments split by `/`, trimmed, at most two levels and 40 bytes each, joined by `/`. Into `buf`.
pub fn normalizeFolder(buf: []u8, path: []const u8) []const u8 {
    var n: usize = 0;
    var levels: usize = 0;
    var it = std.mem.tokenizeScalar(u8, path, '/');
    while (it.next()) |seg| {
        const t = std.mem.trim(u8, seg, " \t\r\n");
        if (t.len == 0 or std.mem.eql(u8, t, ".") or std.mem.eql(u8, t, "..")) continue;
        if (levels >= 2) break;
        const take = @min(t.len, 40);
        const need = take + @as(usize, if (n > 0) 1 else 0);
        if (n + need > buf.len) break;
        if (n > 0) {
            buf[n] = '/';
            n += 1;
        }
        @memcpy(buf[n..][0..take], t[0..take]);
        n += take;
        levels += 1;
    }
    return buf[0..n];
}

// Reading rules

pub fn displayTitle(store: *const Store, e: Entry) []const u8 {
    if (store.get(e.id)) |m| if (m.title) |t| return t;
    return if (e.title.len > 0) e.title else e.id;
}

/// The folder a row sits in: the one the user chose, else Kiro's own. Empty means none (Inbox).
pub fn folderOf(store: *const Store, e: Entry) []const u8 {
    if (store.get(e.id)) |m| if (m.folder) |f| return f;
    return e.folder;
}

pub fn tagsOf(store: *const Store, e: Entry) []const u8 {
    if (store.get(e.id)) |m| if (m.tags) |t| return t;
    return e.tags;
}

pub fn isArchived(store: *const Store, e: Entry) bool {
    return if (store.get(e.id)) |m| m.archived else false;
}

pub fn isHidden(store: *const Store, e: Entry) bool {
    return if (store.get(e.id)) |m| m.hidden else false;
}

pub fn isStarred(store: *const Store, e: Entry) bool {
    return (if (store.get(e.id)) |m| m.starred else false);
}

/// Scripts run when the source is Kiro (its own pages) or the user trusted this exact content.
pub fn scriptsAllowed(store: *const Store, e: Entry) bool {
    return e.source == .kiro or store.isTrusted(&e.hash);
}

/// Whether a row is in the Inbox: no folder, not kept, not archived, not removed, not missing.
pub fn inInbox(store: *const Store, e: Entry) bool {
    if (isHidden(store, e) or isArchived(store, e) or e.isMissing()) return false;
    if (folderOf(store, e).len > 0) return false;
    if (store.get(e.id)) |m| if (m.kept) return false;
    return !e.pinned;
}

pub const Section = union(enum) {
    all,
    inbox,
    starred,
    archive,
    folder: []const u8,
    source: Source,
};

pub const SortKey = enum {
    name,
    updated,
    added,
    source,
    kind,
    size,

    pub fn label(self: SortKey) []const u8 {
        return switch (self) {
            .name => "Name",
            .updated => "Recently updated",
            .added => "Date added",
            .source => "Source",
            .kind => "Kind",
            .size => "Size",
        };
    }
};

pub const Sort = struct { key: SortKey = .updated, desc: bool = true };

/// What the filter popover chooses. An empty value means any. Several sources may be on at once; none on means all.
pub const Filters = struct {
    kiro: bool = false,
    claude: bool = false,
    web: bool = false,
    kind: []const u8 = "",
    starred: bool = false,
    tag: []const u8 = "",
    /// A folder (and its sub-folders) or a Claude project label.
    place: []const u8 = "",
    missing: bool = false,

    /// How many of the filters are set (a source counts once each).
    pub fn count(self: Filters) usize {
        var n: usize = 0;
        if (self.kiro) n += 1;
        if (self.claude) n += 1;
        if (self.web) n += 1;
        if (self.kind.len > 0) n += 1;
        if (self.starred) n += 1;
        if (self.tag.len > 0) n += 1;
        if (self.place.len > 0) n += 1;
        if (self.missing) n += 1;
        return n;
    }

    fn sourceOk(self: Filters, s: Source) bool {
        if (!self.kiro and !self.claude and !self.web) return true;
        return switch (s) {
            .kiro => self.kiro,
            .claude => self.claude,
            .web => self.web,
        };
    }

    pub fn matches(self: Filters, store: *const Store, e: Entry) bool {
        if (!self.sourceOk(e.source)) return false;
        if (self.kind.len > 0 and !std.ascii.eqlIgnoreCase(e.kind, self.kind)) return false;
        if (self.starred and !(isStarred(store, e) or e.pinned)) return false;
        if (self.tag.len > 0 and !hasTag(tagsOf(store, e), self.tag)) return false;
        if (self.place.len > 0 and !(inFolderAny(store, e, self.place) or std.mem.eql(u8, e.project, self.place))) return false;
        if (self.missing and !e.isMissing()) return false;
        return true;
    }
};

pub const Query = struct {
    section: Section = .all,
    text: []const u8 = "",
    filters: Filters = .{},
    sort: Sort = .{},
};

fn containsFold(hay: []const u8, needle: []const u8) bool {
    return indexOfIgnoreCase(hay, needle) != null;
}

fn matchesText(store: *const Store, e: Entry, text: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, text, " \t");
    while (it.next()) |w| {
        const hit = containsFold(displayTitle(store, e), w) or containsFold(tagsOf(store, e), w) or
            containsFold(e.source.label(), w) or containsFold(e.kind, w) or containsFold(folderOf(store, e), w) or
            containsFold(e.project, w) or containsFold(e.path, w);
        if (!hit) return false;
    }
    return true;
}

pub fn inFolder(folder: []const u8, section: []const u8) bool {
    if (!std.mem.startsWith(u8, folder, section)) return false;
    return folder.len == section.len or folder[section.len] == '/';
}

/// Whether `e` is in folder `section` or below it: by its own folder or by a pasted placement.
pub fn inFolderAny(store: *const Store, e: Entry, section: []const u8) bool {
    if (inFolder(folderOf(store, e), section)) return true;
    for (store.links.items) |l| if (std.mem.eql(u8, l.id, e.id) and inFolder(l.folder, section)) return true;
    return false;
}

/// Indexes into `entries` for a query, newest first. Archived and removed rows show only in their own section.
pub fn filter(gpa: std.mem.Allocator, entries: []const Entry, store: *const Store, q: Query) ![]usize {
    var out: std.ArrayList(usize) = .empty;
    errdefer out.deinit(gpa);
    for (entries, 0..) |e, i| {
        if (isHidden(store, e)) continue;
        const arch = isArchived(store, e);
        const ok = switch (q.section) {
            .archive => arch,
            else => !arch and switch (q.section) {
                .all => true,
                .inbox => inInbox(store, e),
                .starred => isStarred(store, e) or e.pinned,
                .folder => |f| inFolderAny(store, e, f),
                .source => |s| e.source == s,
                .archive => false,
            },
        };
        if (!ok) continue;
        if (q.text.len > 0 and !matchesText(store, e, q.text)) continue;
        if (!q.filters.matches(store, e)) continue;
        try out.append(gpa, i);
    }
    const Ctx = struct {
        entries: []const Entry,
        store: *const Store,
        sort: Sort,
        fn lt(c: @This(), a: usize, b: usize) bool {
            const x = c.entries[a];
            const y = c.entries[b];
            const o = order(c.store, c.sort.key, x, y);
            if (o != .eq) return if (c.sort.desc) o == .gt else o == .lt;
            // Ties break the same way in both directions: by name, then id.
            const n = std.ascii.orderIgnoreCase(displayTitle(c.store, x), displayTitle(c.store, y));
            if (n != .eq) return n == .lt;
            return std.mem.lessThan(u8, x.id, y.id);
        }
    };
    std.mem.sort(usize, out.items, Ctx{ .entries = entries, .store = store, .sort = q.sort }, Ctx.lt);
    return out.toOwnedSlice(gpa);
}

/// How two rows compare on one sort key, ascending (a name from A, a time from the oldest).
pub fn order(store: *const Store, key: SortKey, x: Entry, y: Entry) std.math.Order {
    return switch (key) {
        .name => std.ascii.orderIgnoreCase(displayTitle(store, x), displayTitle(store, y)),
        .updated => std.math.order(x.mtime, y.mtime),
        .added => std.math.order(x.added, y.added),
        .source => std.math.order(@intFromEnum(x.source), @intFromEnum(y.source)),
        .kind => std.ascii.orderIgnoreCase(x.kind, y.kind),
        .size => std.math.order(x.size, y.size),
    };
}

/// The kinds in use, sorted, each once (case-insensitive). Slices of `entries`; free the list only.
pub fn kindList(gpa: std.mem.Allocator, entries: []const Entry, store: *const Store) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    for (entries) |e| {
        if (isHidden(store, e) or e.kind.len == 0) continue;
        var seen = false;
        for (out.items) |k| if (std.ascii.eqlIgnoreCase(k, e.kind)) {
            seen = true;
            break;
        };
        if (!seen) try out.append(gpa, e.kind);
    }
    std.mem.sort([]const u8, out.items, {}, lessFold);
    return out.toOwnedSlice(gpa);
}

/// The tags in use (user tags win over Kiro's), sorted, each once. Slices of `entries` and `store`; free the list only.
pub fn tagList(gpa: std.mem.Allocator, entries: []const Entry, store: *const Store) ![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    for (entries) |e| {
        if (isHidden(store, e)) continue;
        var it = std.mem.splitScalar(u8, tagsOf(store, e), ',');
        while (it.next()) |t| {
            if (t.len == 0) continue;
            var seen = false;
            for (out.items) |k| if (std.ascii.eqlIgnoreCase(k, t)) {
                seen = true;
                break;
            };
            if (!seen) try out.append(gpa, t);
        }
    }
    std.mem.sort([]const u8, out.items, {}, lessFold);
    return out.toOwnedSlice(gpa);
}

fn lessFold(_: void, a: []const u8, b: []const u8) bool {
    return std.ascii.lessThanIgnoreCase(a, b);
}

pub const FolderRow = struct { path: []const u8, depth: u8, count: usize };

/// The folder tree for the sidebar: every folder in use or made on purpose, with its parents, and counts that include the
/// sub-folders and the pasted placements (an artifact counts once per folder, however it got there).
/// Paths are slices of `entries` and `store`; free the list only.
pub fn folderRows(gpa: std.mem.Allocator, entries: []const Entry, store: *const Store) ![]FolderRow {
    var rows: std.ArrayList(FolderRow) = .empty;
    errdefer rows.deinit(gpa);
    for (entries) |e| {
        if (isHidden(store, e) or isArchived(store, e)) continue;
        var counted: [16][]const u8 = undefined;
        var n: usize = 0;
        try countFolder(gpa, &rows, folderOf(store, e), &counted, &n);
        for (store.links.items) |l| if (std.mem.eql(u8, l.id, e.id)) try countFolder(gpa, &rows, l.folder, &counted, &n);
    }
    var none: [16][]const u8 = undefined;
    var zero: usize = 16;
    for (store.made.items) |f| try countFolder(gpa, &rows, f, &none, &zero);
    std.mem.sort(FolderRow, rows.items, {}, struct {
        fn lt(_: void, a: FolderRow, b: FolderRow) bool {
            return std.ascii.lessThanIgnoreCase(a.path, b.path);
        }
    }.lt);
    return rows.toOwnedSlice(gpa);
}

/// Makes the rows for `f` and its parents. A row counts one artifact once: `counted` holds the paths already counted for it,
/// and `n` at 16 or more means "make rows only, count nothing".
fn countFolder(gpa: std.mem.Allocator, rows: *std.ArrayList(FolderRow), f: []const u8, counted: *[16][]const u8, n: *usize) !void {
    if (f.len == 0) return;
    const only_rows = n.* >= 16;
    var end: usize = 0;
    var depth: u8 = 0;
    while (end < f.len) {
        end = std.mem.indexOfScalarPos(u8, f, end, '/') orelse f.len;
        const prefix = f[0..end];
        var at: ?*FolderRow = null;
        for (rows.items) |*r| if (std.mem.eql(u8, r.path, prefix)) {
            at = r;
            break;
        };
        if (at == null) {
            try rows.append(gpa, .{ .path = prefix, .depth = depth, .count = 0 });
            at = &rows.items[rows.items.len - 1];
        }
        if (!only_rows) {
            var dup = false;
            for (counted[0..n.*]) |c| if (std.mem.eql(u8, c, prefix)) {
                dup = true;
                break;
            };
            if (!dup) {
                at.?.count += 1;
                if (n.* < 16) {
                    counted[n.*] = prefix;
                    n.* += 1;
                }
            }
        }
        depth += 1;
        end += 1;
    }
}

pub const Counts = struct { all: usize = 0, inbox: usize = 0, starred: usize = 0, archive: usize = 0, kiro: usize = 0, claude: usize = 0, web: usize = 0 };

pub fn counts(entries: []const Entry, store: *const Store) Counts {
    var c = Counts{};
    for (entries) |e| {
        if (isHidden(store, e)) continue;
        if (isArchived(store, e)) {
            c.archive += 1;
            continue;
        }
        c.all += 1;
        if (inInbox(store, e)) c.inbox += 1;
        if (isStarred(store, e) or e.pinned) c.starred += 1;
        switch (e.source) {
            .kiro => c.kiro += 1,
            .claude => c.claude += 1,
            .web => c.web += 1,
        }
    }
    return c;
}

// Load and save

pub const Loaded = struct { store: Store, index: Index, reset: bool };

/// Reads `artifacts.json`; one that does not parse is moved to `artifacts.json.bad-<ts>` and a fresh index starts.
pub fn load(gpa: std.mem.Allocator, path: [:0]const u8, now: i64) Loaded {
    var idx = Index.init(gpa);
    const bytes = fsutil.readFile(gpa, path, 64 * 1024 * 1024) orelse return .{ .store = Store.init(gpa), .index = idx, .reset = false };
    defer gpa.free(bytes);
    if (Store.parse(gpa, bytes, &idx)) |st| return .{ .store = st, .index = idx, .reset = false } else |_| {
        idx.deinit();
        fsutil.moveAside(path, now);
        return .{ .store = Store.init(gpa), .index = Index.init(gpa), .reset = true };
    }
}

pub fn save(gpa: std.mem.Allocator, store: *const Store, entries: []const Entry, path: [:0]const u8) bool {
    const out = store.serialize(gpa, entries) catch return false;
    defer gpa.free(out);
    return fsutil.writeAtomic(path, out);
}

// Tests

fn testEntry(src: Source, id: []const u8, hash_seed: []const u8, mtime: i64) Entry {
    return .{
        .source = src,
        .id = id,
        .title = id,
        .kind = "html",
        .render = .html,
        .path = "/p/x.html",
        .root = "/p",
        .hash = hashHex(hash_seed),
        .mtime = mtime,
    };
}

test "Kiro meta.json: name, kind, tags, version, times, folder id" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const json =
        \\{"slug":"artifact-organizer-proposal","name":"Artifact organizer proposal","kind":"html","pinned":true,
        \\ "auto_registered":false,"version":2,"created_at":"2026-12-03T09:18:14.351885+00:00",
        \\ "updated_at":"2026-12-03T09:18:25.509197+00:00","tags":["meowterm","proposal"],"folder_id":"e39165bdf767"}
    ;
    const m = parseKiroMeta(arena.allocator(), json).?;
    try std.testing.expectEqualStrings("artifact-organizer-proposal", m.slug);
    try std.testing.expectEqualStrings("Artifact organizer proposal", m.name);
    try std.testing.expectEqualStrings("meowterm,proposal", m.tags);
    try std.testing.expect(m.pinned and !m.auto_registered);
    try std.testing.expectEqual(@as(u32, 2), m.version);
    try std.testing.expectEqual(@as(i64, 1796289494), m.created);
    try std.testing.expectEqual(@as(i64, 11), m.updated - m.created);
    try std.testing.expect(parseKiroMeta(arena.allocator(), "{\"name\":\"no slug\"}") == null);
    try std.testing.expect(parseKiroMeta(arena.allocator(), "not json") == null);
}

test "Kiro folders resolve to a path, a loop stops" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = parseKiroFolders(a, "[{\"id\":\"a\",\"name\":\"Projects\",\"parent_id\":\"\"},{\"id\":\"b\",\"name\":\"meowterm\",\"parent_id\":\"a\"}]");
    try std.testing.expectEqualStrings("Projects/meowterm", kiroFolderPath(a, fs, "b"));
    try std.testing.expectEqualStrings("Projects", kiroFolderPath(a, fs, "a"));
    try std.testing.expectEqualStrings("", kiroFolderPath(a, fs, "zzz"));
    try std.testing.expectEqualStrings("", kiroFolderPath(a, fs, ""));
    const loop = parseKiroFolders(a, "[{\"id\":\"a\",\"name\":\"A\",\"parent_id\":\"a\"}]");
    try std.testing.expect(kiroFolderPath(a, loop, "a").len > 0);
}

test "Claude allowlist: html anywhere under projects and jobs, md only in tool-results and jobs, the rest skipped" {
    try std.testing.expect(claudeAccept("projects/-Users-rohit-Developer/abc/tool-results/artifact-1.html", 10));
    try std.testing.expect(claudeAccept("projects/-Users-rohit-Developer/abc/tool-results/notes.md", 10));
    try std.testing.expect(claudeAccept("jobs/2409bf5c/tmp/pr-fix.md", 10));
    try std.testing.expect(claudeAccept("jobs/2409bf5c/report.html", 10));
    // md outside tool-results and jobs, and the memory folder
    try std.testing.expect(!claudeAccept("projects/-Users-rohit-Developer/abc/readme.md", 10));
    try std.testing.expect(!claudeAccept("projects/-Users-rohit-Developer/memory/note.md", 10));
    // transcripts, dependencies, caches, hidden folders
    try std.testing.expect(!claudeAccept("projects/-Users-rohit-Developer/abc.jsonl", 10));
    try std.testing.expect(!claudeAccept("projects/-Users-rohit-Developer/abc/node_modules/x/index.html", 10));
    try std.testing.expect(!claudeAccept("projects/-Users-rohit-Developer/abc/cache/x.html", 10));
    try std.testing.expect(!claudeAccept("projects/-Users-rohit-Developer/.hidden/x.html", 10));
    // roots outside the allowlist, empty and huge files
    try std.testing.expect(!claudeAccept("plugins/x/index.html", 10));
    try std.testing.expect(!claudeAccept("settings.html", 10));
    try std.testing.expect(!claudeAccept("jobs/2409bf5c/report.html", 0));
    try std.testing.expect(!claudeAccept("jobs/2409bf5c/report.html", max_claude_size + 1));
}

test "Claude project label and titles" {
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("Developer", claudeProject(&b, "projects/-Users-rohit-Developer/s/x.html"));
    try std.testing.expectEqualStrings("Developer-complianceos-basecamp", claudeProject(&b, "projects/-Users-rohit-Developer-complianceos-basecamp/s/x.html"));
    try std.testing.expectEqualStrings("job 2409bf5c", claudeProject(&b, "jobs/2409bf5c/x.md"));
    try std.testing.expectEqualStrings("Hello", titleOf("<html><head><TITLE> Hello </TITLE>", .html, "x.html"));
    try std.testing.expectEqualStrings("Plan", titleOf("intro\n# Plan\ntext", .markdown, "x.md"));
    try std.testing.expectEqualStrings("x", titleOf("<p>no title</p>", .html, "x.html"));
}

test "dedup by content hash: Kiro takes the Claude copy as also-in, Claude copies collapse to the newest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const scanned = [_]Entry{
        testEntry(.kiro, "slug-a", "same", 5),
        testEntry(.claude, "c1", "same", 9),
        testEntry(.claude, "c2", "other", 1),
        testEntry(.claude, "c3", "other", 7),
        testEntry(.claude, "c4", "solo", 3),
    };
    const rows = try mergeScan(arena.allocator(), &.{}, &scanned, 100);
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try std.testing.expectEqualStrings("slug-a", rows[0].id);
    try std.testing.expectEqual(Source.claude, rows[0].also.?);
    try std.testing.expectEqualStrings("c3", rows[1].id);
    try std.testing.expectEqual(@as(u32, 1), rows[1].copies);
    try std.testing.expectEqualStrings("c4", rows[2].id);
}

test "Claude versions of one artifact are one row: same title and project, newest shown, the rest its members" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v1 = testEntry(.claude, "c1", "one", 10);
    v1.title = "SigNoz Coverage Gaps";
    v1.project = "job 5955818e";
    var v2 = testEntry(.claude, "c2", "two", 30);
    v2.title = "signoz coverage gaps ";
    v2.project = "job 5955818e";
    var v3 = testEntry(.claude, "c3", "three", 20);
    v3.title = "SigNoz Coverage Gaps";
    v3.project = "job 5955818e";
    // Same title in another project, and an untitled file name shared by two different files, stay apart.
    var other = testEntry(.claude, "c4", "four", 40);
    other.title = "SigNoz Coverage Gaps";
    other.project = "Developer";
    var plain1 = testEntry(.claude, "c5", "five", 5);
    plain1.title = "x.html";
    var plain2 = testEntry(.claude, "c6", "six", 6);
    plain2.title = "x.html";
    const kiro = testEntry(.kiro, "slug", "kiro", 1);
    const rows = try mergeScan(a, &.{}, &[_]Entry{ v1, v2, v3, other, plain1, plain2, kiro }, 100);
    // kiro, the three-version artifact, the other project, two plain files
    try std.testing.expectEqual(@as(usize, 5), rows.len);
    var shown: ?Entry = null;
    for (rows) |r| if (std.mem.eql(u8, r.project, "job 5955818e")) {
        shown = r;
    };
    try std.testing.expectEqualStrings("c2", shown.?.id);
    try std.testing.expectEqual(@as(u32, 2), shown.?.copies);
    try std.testing.expectEqual(@as(usize, 2), shown.?.members.len);
    // The rows already stored collapse the same way, and a second pass changes nothing.
    const again = try collapseClaude(a, rows);
    try std.testing.expectEqual(rows.len, again.len);
    // Stars and folders of an older version move to the row that is shown now.
    var st = Store.init(std.testing.allocator);
    defer st.deinit();
    try st.setStarred("c1", true);
    try st.setFolder("c1", "Reports");
    try std.testing.expect(try st.adoptMeta(rows));
    try std.testing.expect(st.get("c2").?.starred);
    try std.testing.expectEqualStrings("Reports", st.get("c2").?.folder.?);
}

test "a source that vanished stays 30 days, marked missing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const prev = [_]Entry{testEntry(.claude, "gone", "x", 1)};
    const day1 = try mergeScan(a, &prev, &.{}, 1000);
    try std.testing.expectEqual(@as(usize, 1), day1.len);
    try std.testing.expectEqual(@as(i64, 1000), day1[0].missing_since);
    const day29 = try mergeScan(a, day1, &.{}, 1000 + 29 * 86400);
    try std.testing.expectEqual(@as(usize, 1), day29.len);
    try std.testing.expectEqual(@as(i64, 1000), day29[0].missing_since);
    const day31 = try mergeScan(a, day1, &.{}, 1000 + 31 * 86400);
    try std.testing.expectEqual(@as(usize, 0), day31.len);
    // It comes back when the file does.
    const back = [_]Entry{testEntry(.claude, "gone", "x", 2)};
    const again = try mergeScan(a, day1, &back, 2000);
    try std.testing.expect(!again[0].isMissing());
}

test "virtual folders, tags, star and trust survive a save and a load; the source rows too" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    try st.setFolder("c1", " meowterm / designs / deep ");
    try st.setTags("c1", "a, b, A, c, d, e, f");
    try st.setStarred("c1", true);
    try st.setTitle("c1", "  My page ");
    try st.setTrusted(&hashHex("page"), true);
    const rows = [_]Entry{testEntry(.claude, "c1", "page", 5)};
    const bytes = try st.serialize(gpa, &rows);
    defer gpa.free(bytes);
    var idx = Index.init(gpa);
    defer idx.deinit();
    var back = try Store.parse(gpa, bytes, &idx);
    defer back.deinit();
    const m = back.get("c1").?;
    try std.testing.expectEqualStrings("meowterm/designs", m.folder.?);
    try std.testing.expectEqualStrings("a,b,c,d,e", m.tags.?);
    try std.testing.expectEqualStrings("My page", m.title.?);
    try std.testing.expect(m.starred);
    try std.testing.expect(back.isTrusted(&hashHex("page")));
    try std.testing.expectEqual(@as(usize, 1), idx.entries.len);
    try std.testing.expectEqualStrings("c1", idx.entries[0].id);
    try std.testing.expectEqualStrings(&hashHex("page"), &idx.entries[0].hash);
    // Clearing a folder leaves a blank record out of the file.
    try st.setFolder("c1", "");
    try std.testing.expect(st.get("c1").?.folder == null);
}

test "scripts: Kiro is trusted by source, Claude only for the exact content hash" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const kiro = testEntry(.kiro, "k", "one", 1);
    var claude = testEntry(.claude, "c", "one", 1);
    try std.testing.expect(scriptsAllowed(&st, kiro));
    try std.testing.expect(!scriptsAllowed(&st, claude));
    try st.setTrusted(&claude.hash, true);
    try std.testing.expect(scriptsAllowed(&st, claude));
    // The file changed: a new hash asks again.
    claude.hash = hashHex("two");
    try std.testing.expect(!scriptsAllowed(&st, claude));
    try st.setTrusted(&hashHex("one"), false);
    try std.testing.expect(!st.isTrusted(&hashHex("one")));
}

test "filter: sections, search, archive, hidden, folder tree counts" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    var k1 = testEntry(.kiro, "k1", "1", 30);
    k1.folder = "Proposals";
    k1.title = "Organizer proposal";
    var c1 = testEntry(.claude, "c1", "2", 20);
    c1.title = "Roadmap draft";
    const c2 = testEntry(.claude, "c2", "3", 10);
    const rows = [_]Entry{ k1, c1, c2 };
    try st.setFolder("c1", "meowterm/designs");
    try st.setStarred("c2", true);
    const all = try filter(gpa, &rows, &st, .{});
    defer gpa.free(all);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, all);
    const inbox = try filter(gpa, &rows, &st, .{ .section = .inbox });
    defer gpa.free(inbox);
    try std.testing.expectEqualSlices(usize, &.{2}, inbox);
    try st.setKept("c2", true);
    const inbox2 = try filter(gpa, &rows, &st, .{ .section = .inbox });
    defer gpa.free(inbox2);
    try std.testing.expectEqual(@as(usize, 0), inbox2.len);
    const in_folder = try filter(gpa, &rows, &st, .{ .section = .{ .folder = "meowterm" } });
    defer gpa.free(in_folder);
    try std.testing.expectEqualSlices(usize, &.{1}, in_folder);
    const found = try filter(gpa, &rows, &st, .{ .text = "road claude" });
    defer gpa.free(found);
    try std.testing.expectEqualSlices(usize, &.{1}, found);
    try st.setArchived("k1", true);
    try st.setHidden("c2", true);
    const arch = try filter(gpa, &rows, &st, .{ .section = .archive });
    defer gpa.free(arch);
    try std.testing.expectEqualSlices(usize, &.{0}, arch);
    const rest = try filter(gpa, &rows, &st, .{});
    defer gpa.free(rest);
    try std.testing.expectEqualSlices(usize, &.{1}, rest);
    const tree = try folderRows(gpa, &rows, &st);
    defer gpa.free(tree);
    try std.testing.expectEqual(@as(usize, 2), tree.len);
    try std.testing.expectEqualStrings("meowterm", tree[0].path);
    try std.testing.expectEqual(@as(u8, 1), tree[1].depth);
}

test "ids and names: stable Claude id, safe names" {
    var b1: [13]u8 = undefined;
    var b2: [13]u8 = undefined;
    try std.testing.expectEqualStrings(claudeId(&b1, "/a/b.html"), claudeId(&b2, "/a/b.html"));
    try std.testing.expect(!std.mem.eql(u8, claudeId(&b1, "/a/b.html"), claudeId(&b2, "/a/c.html")));
    try std.testing.expect(safeName("artifact-organizer_v2.html"));
    try std.testing.expect(!safeName("../x"));
    try std.testing.expect(!safeName("a b"));
    try std.testing.expect(!safeName("a'b"));
}

test "sort: every key, both directions, ties by name then id" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    var a = testEntry(.claude, "a", "1", 10);
    a.title = "Beta";
    a.size = 300;
    a.added = 5;
    a.kind = "md";
    var b = testEntry(.kiro, "b", "2", 30);
    b.title = "alpha";
    b.size = 100;
    b.added = 9;
    var c = testEntry(.web, "c", "3", 20);
    c.title = "Gamma";
    c.size = 200;
    c.added = 1;
    const rows = [_]Entry{ a, b, c };
    const cases = [_]struct { key: SortKey, desc: bool, want: [3]usize }{
        .{ .key = .name, .desc = false, .want = .{ 1, 0, 2 } },
        .{ .key = .name, .desc = true, .want = .{ 2, 0, 1 } },
        .{ .key = .updated, .desc = true, .want = .{ 1, 2, 0 } },
        .{ .key = .updated, .desc = false, .want = .{ 0, 2, 1 } },
        .{ .key = .added, .desc = true, .want = .{ 1, 0, 2 } },
        .{ .key = .source, .desc = false, .want = .{ 1, 0, 2 } },
        .{ .key = .source, .desc = true, .want = .{ 2, 0, 1 } },
        .{ .key = .kind, .desc = false, .want = .{ 1, 2, 0 } },
        .{ .key = .size, .desc = true, .want = .{ 0, 2, 1 } },
        .{ .key = .size, .desc = false, .want = .{ 1, 2, 0 } },
    };
    for (cases) |cs| {
        const got = try filter(gpa, &rows, &st, .{ .sort = .{ .key = cs.key, .desc = cs.desc } });
        defer gpa.free(got);
        try std.testing.expectEqualSlices(usize, &cs.want, got);
    }
}

test "filters combine with search and count; clearing restores every row" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    var k = testEntry(.kiro, "k", "1", 30);
    k.title = "Roadmap";
    k.tags = "meowterm,plan";
    k.kind = "html";
    var c = testEntry(.claude, "c", "2", 20);
    c.title = "Roadmap draft";
    c.project = "Developer";
    c.kind = "md";
    var w = testEntry(.web, "w", "3", 10);
    w.title = "Published roadmap";
    w.missing_since = 5;
    const rows = [_]Entry{ k, c, w };
    try st.setStarred("c", true);
    try st.setFolder("w", "web/pages");
    const none = Filters{};
    try std.testing.expectEqual(@as(usize, 0), none.count());

    const f1 = Filters{ .kiro = true, .web = true };
    try std.testing.expectEqual(@as(usize, 2), f1.count());
    const r1 = try filter(gpa, &rows, &st, .{ .filters = f1 });
    defer gpa.free(r1);
    try std.testing.expectEqualSlices(usize, &.{ 0, 2 }, r1);

    const r2 = try filter(gpa, &rows, &st, .{ .filters = .{ .starred = true }, .text = "road" });
    defer gpa.free(r2);
    try std.testing.expectEqualSlices(usize, &.{1}, r2);

    const r3 = try filter(gpa, &rows, &st, .{ .filters = .{ .tag = "PLAN", .kind = "HTML" } });
    defer gpa.free(r3);
    try std.testing.expectEqualSlices(usize, &.{0}, r3);

    const r4 = try filter(gpa, &rows, &st, .{ .filters = .{ .place = "Developer" } });
    defer gpa.free(r4);
    try std.testing.expectEqualSlices(usize, &.{1}, r4);
    const r5 = try filter(gpa, &rows, &st, .{ .filters = .{ .place = "web" } });
    defer gpa.free(r5);
    try std.testing.expectEqualSlices(usize, &.{2}, r5);

    const r6 = try filter(gpa, &rows, &st, .{ .filters = .{ .missing = true } });
    defer gpa.free(r6);
    try std.testing.expectEqualSlices(usize, &.{2}, r6);

    const all = try filter(gpa, &rows, &st, .{ .filters = .{} });
    defer gpa.free(all);
    try std.testing.expectEqual(@as(usize, 3), all.len);
    const kinds = try kindList(gpa, &rows, &st);
    defer gpa.free(kinds);
    try std.testing.expectEqual(@as(usize, 2), kinds.len);
    const tags = try tagList(gpa, &rows, &st);
    defer gpa.free(tags);
    try std.testing.expectEqual(@as(usize, 2), tags.len);
}

test "sort and view mode survive a save and a load; a file without prefs gets the defaults" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    st.prefs = .{ .sort = .{ .key = .size, .desc = false }, .grid = false };
    const bytes = try st.serialize(gpa, &.{});
    defer gpa.free(bytes);
    var idx = Index.init(gpa);
    defer idx.deinit();
    var back = try Store.parse(gpa, bytes, &idx);
    defer back.deinit();
    try std.testing.expectEqual(SortKey.size, back.prefs.sort.key);
    try std.testing.expect(!back.prefs.sort.desc and !back.prefs.grid);
    var idx2 = Index.init(gpa);
    defer idx2.deinit();
    var old = try Store.parse(gpa, "{\"version\":1,\"meta\":{},\"trust\":[],\"entries\":[]}", &idx2);
    defer old.deinit();
    try std.testing.expectEqual(SortKey.updated, old.prefs.sort.key);
    try std.testing.expect(old.prefs.sort.desc and old.prefs.grid);
}

test "web rows keep their address and first-seen time across a save, a load and a rescan" {
    const gpa = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var st = Store.init(gpa);
    defer st.deinit();
    var w = testEntry(.web, "w1", "x", 50);
    w.url = "https://example.com/p.html";
    const first = try mergeScan(arena.allocator(), &.{}, &.{w}, 1000);
    try std.testing.expectEqual(@as(i64, 50), first[0].added);
    var later = w;
    later.mtime = 90;
    const again = try mergeScan(arena.allocator(), first, &.{later}, 2000);
    try std.testing.expectEqual(@as(i64, 50), again[0].added);
    const bytes = try st.serialize(gpa, again);
    defer gpa.free(bytes);
    var idx = Index.init(gpa);
    defer idx.deinit();
    var back = try Store.parse(gpa, bytes, &idx);
    defer back.deinit();
    try std.testing.expectEqualStrings("https://example.com/p.html", idx.entries[0].url);
    try std.testing.expectEqual(Source.web, idx.entries[0].source);
    try std.testing.expectEqual(@as(i64, 50), idx.entries[0].added);
}

test "web address check: https only, no credentials, no local or private hosts" {
    try std.testing.expect(checkUrl("https://example.com/a/b.html?x=1#top") == null);
    try std.testing.expect(checkUrl("https://sub.example.co.uk:8443/p") == null);
    try std.testing.expect(checkUrl("http://example.com/") != null);
    try std.testing.expect(checkUrl("file:///etc/passwd") != null);
    try std.testing.expect(checkUrl("https://user:pw@example.com/") != null);
    try std.testing.expect(checkUrl("https://localhost/") != null);
    try std.testing.expect(checkUrl("https://printer.local/") != null);
    try std.testing.expect(checkUrl("https://intranet/") != null);
    try std.testing.expect(checkUrl("https://127.0.0.1/") != null);
    try std.testing.expect(checkUrl("https://10.1.2.3/") != null);
    try std.testing.expect(checkUrl("https://192.168.0.5/") != null);
    try std.testing.expect(checkUrl("https://172.20.1.1/") != null);
    try std.testing.expect(checkUrl("https://169.254.169.254/latest") != null);
    try std.testing.expect(checkUrl("https://8.8.8.8/") == null);
    try std.testing.expect(checkUrl("https://[::1]/") != null);
    try std.testing.expect(checkUrl("https://exa mple.com/") != null);
    try std.testing.expect(checkUrl("https://example.com/a'b") != null);
    try std.testing.expect(checkUrl("https:///path") != null);
    try std.testing.expect(checkUrl("https://example.com:0/") != null);
    try std.testing.expect(checkUrl("https://example.com:abc/") != null);
}

test "pasted text splits into addresses; ids and extensions" {
    var it = UrlIter.init("https://a.example.com/x, https://b.example.com/y\n\n  https://c.example.com/z;");
    try std.testing.expectEqualStrings("https://a.example.com/x", it.next().?);
    try std.testing.expectEqualStrings("https://b.example.com/y", it.next().?);
    try std.testing.expectEqualStrings("https://c.example.com/z", it.next().?);
    try std.testing.expect(it.next() == null);
    var b1: [13]u8 = undefined;
    var b2: [13]u8 = undefined;
    try std.testing.expectEqualStrings(webId(&b1, "https://a.example.com/x"), webId(&b2, "https://a.example.com/x"));
    try std.testing.expect(!std.mem.eql(u8, webId(&b1, "https://a.example.com/x"), webId(&b2, "https://a.example.com/y")));
    try std.testing.expect(safeName(webId(&b1, "https://a.example.com/x")));
    try std.testing.expectEqualStrings("html", webExt("text/html; charset=utf-8", "https://a.example.com/").?);
    try std.testing.expectEqualStrings("md", webExt("text/plain", "https://a.example.com/README.md?raw=1").?);
    try std.testing.expectEqualStrings("txt", webExt("text/plain", "https://a.example.com/notes").?);
    try std.testing.expectEqualStrings("png", webExt("IMAGE/PNG", "https://a.example.com/i").?);
    try std.testing.expect(webExt("application/zip", "https://a.example.com/a.zip") == null);
    try std.testing.expect(webExt("", "https://a.example.com/") == null);
}

test "Kiro publication address: read from meta.json only when present and usable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = parseKiroMeta(a, "{\"slug\":\"s\",\"publication\":null}").?;
    try std.testing.expectEqualStrings("", none.publication_url);
    const absent = parseKiroMeta(a, "{\"slug\":\"s\"}").?;
    try std.testing.expectEqualStrings("", absent.publication_url);
    const obj = parseKiroMeta(a, "{\"slug\":\"s\",\"publication\":{\"status\":\"Deployed\",\"url\":\"https://d111.cloudfront.net/s/\"}}").?;
    try std.testing.expectEqualStrings("https://d111.cloudfront.net/s/", obj.publication_url);
    const list = parseKiroMeta(a, "{\"slug\":\"s\",\"publication\":[{\"url\":\"http://insecure.example.com/\"},{\"public_url\":\"https://ok.example.com/p\"}]}").?;
    try std.testing.expectEqualStrings("https://ok.example.com/p", list.publication_url);
    const bad = parseKiroMeta(a, "{\"slug\":\"s\",\"publication\":{\"url\":\"https://localhost/x\"}}").?;
    try std.testing.expectEqualStrings("", bad.publication_url);
    const plain = parseKiroMeta(a, "{\"slug\":\"s\",\"publication\":\"https://x.example.com/\"}").?;
    try std.testing.expectEqualStrings("https://x.example.com/", plain.publication_url);
}

test "viewer tab paths: the library and one artifact are pseudo paths, a real path is not" {
    try std.testing.expect(isPseudo(pseudo_path));
    try std.testing.expect(isPseudo("meow://artifact/slug-1"));
    try std.testing.expect(!isPseudo("/Users/x/meow://artifact/slug-1"));
    try std.testing.expect(!isPseudo("meow://artifact/"));
    try std.testing.expectEqualStrings("slug-1", viewerId("meow://artifact/slug-1").?);
    try std.testing.expect(viewerId(pseudo_path) == null);
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("meow://artifact/c0123", viewerPath(&b, "c0123").?);
    try std.testing.expectEqualStrings("Artifacts", tabTitle(pseudo_path));
    try std.testing.expectEqualStrings("Artifact", tabTitle("meow://artifact/x"));
}

test "move changes the home folder, paste adds a placement, neither touches the entry or its file" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const rows = [_]Entry{ testEntry(.claude, "c1", "a", 5), testEntry(.kiro, "k1", "b", 6), testEntry(.web, "w1", "c", 7) };
    try st.moveTo("c1", "Designs");
    try std.testing.expectEqualStrings("Designs", folderOf(&st, rows[0]));
    // Paste: a second placement in another folder; the home folder stays.
    try std.testing.expect(try st.addLink(rows[0], "Review"));
    try std.testing.expect(!(try st.addLink(rows[0], "Review")));
    try std.testing.expect(!(try st.addLink(rows[0], "Designs")));
    try std.testing.expect(!(try st.addLink(rows[0], "")));
    try std.testing.expectEqualStrings("Designs", folderOf(&st, rows[0]));
    try std.testing.expect(inFolderAny(&st, rows[0], "Review"));
    try std.testing.expect(inFolderAny(&st, rows[0], "Designs"));
    try std.testing.expect(!inFolderAny(&st, rows[1], "Review"));
    try std.testing.expectEqualStrings("/p/x.html", rows[0].path);
    // The section lists the pasted one, once.
    const got = try filter(gpa, &rows, &st, .{ .section = .{ .folder = "Review" } });
    defer gpa.free(got);
    try std.testing.expectEqualSlices(usize, &.{0}, got);
    // Moving into the pasted folder makes it the home and drops the duplicate placement.
    try st.moveTo("c1", "Review");
    try std.testing.expectEqualStrings("Review", folderOf(&st, rows[0]));
    try std.testing.expectEqual(@as(usize, 0), st.links.items.len);
    // Removing a placement leaves the home alone.
    try std.testing.expect(try st.addLink(rows[0], "Designs"));
    try std.testing.expect(st.removeLink("c1", "Designs"));
    try std.testing.expect(!st.removeLink("c1", "Designs"));
    try std.testing.expectEqualStrings("Review", folderOf(&st, rows[0]));
}

test "folder rows: made folders stay while empty, a pasted artifact counts once per folder, parents include children" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const rows = [_]Entry{ testEntry(.claude, "c1", "a", 5), testEntry(.kiro, "k1", "b", 6) };
    var nb: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Empty", (try st.addFolder(&nb, " Empty ")).?);
    try std.testing.expect((try st.addFolder(&nb, "  / ")) == null);
    try st.moveTo("c1", "A/B");
    try st.moveTo("k1", "A");
    try std.testing.expect(try st.addLink(rows[0], "A")); // pasted into the parent of its home
    const tree = try folderRows(gpa, &rows, &st);
    defer gpa.free(tree);
    try std.testing.expectEqual(@as(usize, 3), tree.len);
    try std.testing.expectEqualStrings("A", tree[0].path);
    try std.testing.expectEqual(@as(usize, 2), tree[0].count); // c1 once (home under A, pasted in A), k1 once
    try std.testing.expectEqualStrings("A/B", tree[1].path);
    try std.testing.expectEqual(@as(usize, 1), tree[1].count);
    try std.testing.expectEqualStrings("Empty", tree[2].path);
    try std.testing.expectEqual(@as(usize, 0), tree[2].count);
}

test "folders, placements and moves survive save and load" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const rows = [_]Entry{testEntry(.claude, "c1", "a", 5)};
    var nb: [64]u8 = undefined;
    _ = try st.addFolder(&nb, "Empty");
    try st.moveTo("c1", "Home");
    try std.testing.expect(try st.addLink(rows[0], "Other"));
    const bytes = try st.serialize(gpa, &rows);
    defer gpa.free(bytes);
    var idx = Index.init(gpa);
    defer idx.deinit();
    var back = try Store.parse(gpa, bytes, &idx);
    defer back.deinit();
    try std.testing.expectEqual(@as(usize, 1), back.made.items.len);
    try std.testing.expectEqual(@as(usize, 1), back.links.items.len);
    try std.testing.expectEqualStrings("Other", back.links.items[0].folder);
    try std.testing.expectEqualStrings("Home", folderOf(&back, rows[0]));
}
