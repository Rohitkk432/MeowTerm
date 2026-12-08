//! The auto-updater without AppKit or a network: how a GitHub release is read, which assets an
//! update needs, when the next check is due, how long to back off after a rate limit, the saved
//! state, the paths of the staged copy and the shell step that swaps the app after it quits.
//! app/updater.zig runs the steps; this file decides. Pure Zig, unit tested.
const std = @import("std");
const semver = @import("semver.zig");

pub const Mode = enum {
    automatic,
    manual,
    off,

    pub fn parse(s: []const u8) ?Mode {
        return std.meta.stringToEnum(Mode, s);
    }
};

pub const repo = "Rohitkk432/MeowTerm";
/// The release list, always (not `/releases/latest`, which returns the release GitHub flags as Latest).
/// `parseRelease` picks the highest version. shortcut: only the 30 most recent releases are read, upgrade when the repo
/// has more than 30 releases newer than an installed version.
pub const api_list = "https://api.github.com/repos/" ++ repo ++ "/releases?per_page=30";
/// Every asset must come from this release path, so a hand-edited JSON cannot send the app elsewhere.
pub const download_prefix = "https://github.com/" ++ repo ++ "/releases/download/";
pub const max_notes = 6000;

// Reading a release

pub const Release = struct {
    arena: *std.heap.ArenaAllocator,
    /// The tag as published ("v0.3.0") and the version without the v.
    tag: []const u8,
    version: []const u8,
    prerelease: bool,
    /// The release body (Markdown), cut to `max_notes`.
    notes: []const u8,
    dmg_name: []const u8,
    dmg_url: []const u8,
    dmg_size: u64,
    sha_url: []const u8,
    sig_url: []const u8,
    /// Set when the release cannot be installed by the app: the reason for the modal. Empty when it can.
    problem: []const u8,

    pub fn deinit(self: *Release) void {
        const gpa = self.arena.child_allocator;
        self.arena.deinit();
        gpa.destroy(self.arena);
    }

    pub fn installable(self: *const Release) bool {
        return self.problem.len == 0;
    }
};

fn str(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn flag(o: std.json.ObjectMap, key: []const u8) bool {
    const v = o.get(key) orelse return false;
    return v == .bool and v.bool;
}

/// A tag is a path part of the download address: letters, digits, `.`, `-`, `_` only.
fn safeTag(tag: []const u8) bool {
    if (tag.len == 0 or tag.len > 40) return false;
    for (tag) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '.' or ch == '-' or ch == '_')) return false;
    return true;
}

const Candidate = struct { obj: std.json.ObjectMap, tag: []const u8, ver: semver.Version, complete: bool = false };

fn candidateOf(v: std.json.Value, include_pre: bool) ?Candidate {
    if (v != .object) return null;
    const o = v.object;
    if (flag(o, "draft")) return null;
    if (flag(o, "prerelease") and !include_pre) return null;
    const tag = str(o, "tag_name") orelse return null;
    if (!safeTag(tag)) return null;
    const ver = semver.parse(tag) catch return null;
    if (ver.isPre() and !include_pre) return null;
    return .{ .obj = o, .tag = tag, .ver = ver, .complete = hasAllAssets(o, tag) };
}

/// The release lists the disk image, its `.sha256` and its `.sig`, each under this release's download path.
fn hasAllAssets(o: std.json.ObjectMap, tag: []const u8) bool {
    const version = if (tag[0] == 'v' or tag[0] == 'V') tag[1..] else tag;
    var nb: [3][96]u8 = undefined;
    const names = [3][]const u8{
        std.fmt.bufPrint(&nb[0], "MeowTerm-{s}.dmg", .{version}) catch return false,
        std.fmt.bufPrint(&nb[1], "MeowTerm-{s}.dmg.sha256", .{version}) catch return false,
        std.fmt.bufPrint(&nb[2], "MeowTerm-{s}.dmg.sig", .{version}) catch return false,
    };
    var pb: [160]u8 = undefined;
    const prefix = std.fmt.bufPrint(&pb, "{s}{s}/", .{ download_prefix, tag }) catch return false;
    const assets = o.get("assets") orelse return false;
    if (assets != .array) return false;
    var found = [3]bool{ false, false, false };
    for (assets.array.items) |as| {
        if (as != .object) continue;
        const name = str(as.object, "name") orelse continue;
        const url = str(as.object, "browser_download_url") orelse continue;
        if (!std.mem.startsWith(u8, url, prefix) or !std.mem.eql(u8, url[prefix.len..], name)) continue;
        // A disk image over `max_dmg` is refused at install, so it does not make the release complete.
        const oversized = if (as.object.get("size")) |sz| (sz == .integer and sz.integer > 0 and @as(u64, @intCast(sz.integer)) > max_dmg) else false;
        for (names, 0..) |n, i| if (std.mem.eql(u8, name, n)) {
            found[i] = !(i == 0 and oversized);
        };
    }
    return found[0] and found[1] and found[2];
}

/// `c` should replace `best`: a release with all three assets beats one without; then the higher version wins.
fn better(c: Candidate, best: Candidate) bool {
    if (c.complete != best.complete) return c.complete;
    return semver.order(c.ver, best.ver) == .gt;
}

/// Reads the release list (an array; a single object is also accepted) and returns the highest
/// release that has the disk image, checksum and signature (else the highest release), or null when there is none. The release is not compared with the running
/// version here. `error.BadJson` for text that is not JSON of either shape.
pub fn parseRelease(gpa: std.mem.Allocator, text: []const u8, include_pre: bool) !?Release {
    // On the heap: the allocator below points at it, and the Release keeps it.
    const arena = try gpa.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(gpa);
    errdefer {
        arena.deinit();
        gpa.destroy(arena);
    }
    const a = arena.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, a, text, .{}) catch return error.BadJson;
    var best: ?Candidate = null;
    switch (parsed.value) {
        .object => best = candidateOf(parsed.value, include_pre),
        .array => |arr| for (arr.items) |item| {
            const c = candidateOf(item, include_pre) orelse continue;
            if (best == null or better(c, best.?)) best = c;
        },
        else => return error.BadJson,
    }
    const c = best orelse {
        arena.deinit();
        gpa.destroy(arena);
        return null;
    };
    const tag = c.tag;
    const version = if (tag[0] == 'v' or tag[0] == 'V') tag[1..] else tag;
    var rel = Release{
        .arena = arena,
        .tag = tag,
        .version = version,
        .prerelease = flag(c.obj, "prerelease"),
        .notes = "",
        .dmg_name = "",
        .dmg_url = "",
        .dmg_size = 0,
        .sha_url = "",
        .sig_url = "",
        .problem = "",
    };
    if (str(c.obj, "body")) |b| rel.notes = b[0..@min(b.len, max_notes)];
    const want_dmg = try std.fmt.allocPrint(a, "MeowTerm-{s}.dmg", .{version});
    const want_sha = try std.fmt.allocPrint(a, "{s}.sha256", .{want_dmg});
    const want_sig = try std.fmt.allocPrint(a, "{s}.sig", .{want_dmg});
    const prefix = try std.fmt.allocPrint(a, "{s}{s}/", .{ download_prefix, tag });
    if (c.obj.get("assets")) |assets| if (assets == .array) for (assets.array.items) |as| {
        if (as != .object) continue;
        const name = str(as.object, "name") orelse continue;
        const url = str(as.object, "browser_download_url") orelse continue;
        if (!std.mem.startsWith(u8, url, prefix) or !std.mem.eql(u8, url[prefix.len..], name)) continue;
        if (std.mem.eql(u8, name, want_dmg)) {
            rel.dmg_name = want_dmg;
            rel.dmg_url = url;
            if (as.object.get("size")) |s| if (s == .integer and s.integer > 0) {
                rel.dmg_size = @intCast(s.integer);
            };
        } else if (std.mem.eql(u8, name, want_sha)) rel.sha_url = url else if (std.mem.eql(u8, name, want_sig)) rel.sig_url = url;
    };
    if (rel.dmg_url.len == 0) rel.problem = "This release has no disk image for the app to install." else if (rel.sig_url.len == 0) rel.problem = "This release has no signature file, so the app will not install it." else if (rel.sha_url.len == 0) rel.problem = "This release has no checksum file, so the app will not install it." else if (rel.dmg_size > max_dmg) rel.problem = "The disk image is larger than the app accepts.";
    return rel;
}

pub const max_dmg: u64 = 400 << 20;

/// Release notes as plain lines for the modal: Markdown heading marks and emphasis are dropped, list dashes
/// become bullets, line endings are normal. Not a Markdown renderer. Caller frees.
pub fn plainNotes(a: std.mem.Allocator, md: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var it = std.mem.splitScalar(u8, md, '\n');
    var blank = false;
    while (it.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) {
            if (!blank and out.items.len > 0) try out.append(a, '\n');
            blank = true;
            continue;
        }
        blank = false;
        while (line.len > 0 and line[0] == '#') line = std.mem.trimStart(u8, line[1..], " ");
        if (line.len >= 2 and (line[0] == '-' or line[0] == '*') and line[1] == ' ') {
            try out.appendSlice(a, "\u{2022} ");
            line = line[2..];
        }
        var i: usize = 0;
        while (i < line.len) : (i += 1) {
            const ch = line[i];
            if ((ch == '*' or ch == '_') and i + 1 < line.len and line[i + 1] == ch) {
                i += 1;
                continue;
            }
            if (ch == '`') continue;
            try out.append(a, ch);
        }
        try out.append(a, '\n');
    }
    return out.toOwnedSlice(a);
}

// When to check

pub const hour: i64 = 3600;
pub const intervals = [_][]const u8{ "1", "6", "12", "24" };

/// The interval in hours from the config text, 6 when it is none of the offered ones.
pub fn intervalHours(s: []const u8) u32 {
    for (intervals) |i| if (std.mem.eql(u8, i, s)) return std.fmt.parseInt(u32, s, 10) catch 6;
    return 6;
}

/// Whether a check is due: the interval has passed since the last one and the back-off is over.
pub fn due(now: i64, last_check: i64, interval_h: u32, backoff_until: i64) bool {
    if (now < backoff_until) return false;
    if (last_check <= 0 or last_check > now) return true;
    return now - last_check >= @as(i64, interval_h) * hour;
}

/// How long to wait after a failed check, in seconds. A rate limit (403, 429) honours the server's own
/// wait when it gives one; any failure doubles from 15 minutes up to 6 hours.
pub fn backoffSecs(consecutive_failures: u32, retry_after: ?i64) i64 {
    const cap: i64 = 6 * hour;
    const n: u5 = @intCast(@min(consecutive_failures, 10));
    const exp: i64 = @min(cap, @as(i64, 15 * 60) << (if (n > 0) n - 1 else 0));
    if (retry_after) |r| return std.math.clamp(@max(r, exp), 60, cap);
    return exp;
}

pub const Headers = struct {
    status: u16 = 0,
    retry_after: ?i64 = null,
    ratelimit_reset: ?i64 = null,
    ratelimit_remaining: ?i64 = null,

    pub fn rateLimited(self: Headers) bool {
        return self.status == 429 or (self.status == 403 and (self.ratelimit_remaining orelse 1) == 0) or (self.status == 403 and self.retry_after != null);
    }

    /// Seconds to wait from `now` for a rate limit: Retry-After, or the time to the reset header.
    pub fn waitSecs(self: Headers, now: i64) ?i64 {
        if (self.retry_after) |r| return r;
        if (self.ratelimit_reset) |t| if (t > now) return t - now;
        return null;
    }
};

/// The headers of the last response in a `curl -D` dump (redirects write several blocks).
pub fn parseHeaders(text: []const u8) Headers {
    var h = Headers{};
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.ascii.startsWithIgnoreCase(line, "HTTP/")) {
            h = .{};
            var w = std.mem.tokenizeScalar(u8, line, ' ');
            _ = w.next();
            if (w.next()) |code| h.status = std.fmt.parseInt(u16, code, 10) catch 0;
            continue;
        }
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = line[0..colon];
        const val = std.mem.trim(u8, line[colon + 1 ..], " \t");
        if (std.ascii.eqlIgnoreCase(key, "retry-after")) h.retry_after = std.fmt.parseInt(i64, val, 10) catch null else if (std.ascii.eqlIgnoreCase(key, "x-ratelimit-reset")) h.ratelimit_reset = std.fmt.parseInt(i64, val, 10) catch null else if (std.ascii.eqlIgnoreCase(key, "x-ratelimit-remaining")) h.ratelimit_remaining = std.fmt.parseInt(i64, val, 10) catch null;
    }
    return h;
}

/// The size from the last `Content-Length` of a `curl -D` dump, 0 when there is none.
pub fn contentLength(text: []const u8) u64 {
    var n: u64 = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.ascii.startsWithIgnoreCase(line, "HTTP/")) n = 0;
        if (std.ascii.startsWithIgnoreCase(line, "content-length:")) n = std.fmt.parseInt(u64, std.mem.trim(u8, line[15..], " \t"), 10) catch 0;
    }
    return n;
}

// Saved state

pub const Saved = struct {
    last_check: i64 = 0,
    backoff_until: i64 = 0,
    failures: u32 = 0,
    /// A verified update waiting in the staging folder.
    ready_version: [32]u8 = undefined,
    ready_len: u8 = 0,

    pub fn ready(self: *const Saved) []const u8 {
        return self.ready_version[0..self.ready_len];
    }

    pub fn setReady(self: *Saved, v: []const u8) void {
        const n = @min(v.len, self.ready_version.len);
        @memcpy(self.ready_version[0..n], v[0..n]);
        self.ready_len = @intCast(n);
    }

    pub fn parse(text: []const u8) Saved {
        var s = Saved{};
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            const k = line[0..eq];
            const v = line[eq + 1 ..];
            if (std.mem.eql(u8, k, "last_check")) s.last_check = std.fmt.parseInt(i64, v, 10) catch 0 else if (std.mem.eql(u8, k, "backoff_until")) s.backoff_until = std.fmt.parseInt(i64, v, 10) catch 0 else if (std.mem.eql(u8, k, "failures")) s.failures = std.fmt.parseInt(u32, v, 10) catch 0 else if (std.mem.eql(u8, k, "ready_version")) {
                if (semver.parse(v)) |_| s.setReady(v) else |_| {}
            }
        }
        return s;
    }

    pub fn write(self: *const Saved, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "last_check={d}\nbackoff_until={d}\nfailures={d}\nready_version={s}\n", .{ self.last_check, self.backoff_until, self.failures, self.ready() }) catch "";
    }
};

// Where the staged copy lives

pub const stage_dir_name = ".MeowTerm-update";

/// `<bundle parent>/.MeowTerm-update`: next to the running bundle, so the final swap is a rename on one volume.
pub fn stageDir(buf: []u8, bundle: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, bundle, ".app")) return null;
    const slash = std.mem.lastIndexOfScalar(u8, bundle, '/') orelse return null;
    if (slash == 0) return std.fmt.bufPrint(buf, "/{s}", .{stage_dir_name}) catch null;
    return std.fmt.bufPrint(buf, "{s}/{s}", .{ bundle[0..slash], stage_dir_name }) catch null;
}

pub fn stagedApp(buf: []u8, bundle: []const u8) ?[]const u8 {
    var db: [700]u8 = undefined;
    const d = stageDir(&db, bundle) orelse return null;
    return std.fmt.bufPrint(buf, "{s}/MeowTerm.app", .{d}) catch null;
}

pub fn safePath(p: []const u8) bool {
    if (p.len == 0 or p[0] != '/') return false;
    return std.mem.indexOfAny(u8, p, "\r\n\x00") == null;
}

fn quoteInto(a: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    try out.append(a, '\'');
    for (s) |ch| {
        if (ch == '\'') try out.appendSlice(a, "'\\''") else try out.append(a, ch);
    }
    try out.append(a, '\'');
}

/// The swap, run by `sh` after the app has quit. Arguments: pid, bundle, staged copy, result file, version,
/// relaunch (1 or 0). The old bundle is renamed aside, the new one renamed in and checked with codesign;
/// a failure puts the old one back. Only the old bundle is removed: user data lives outside the bundle.
const swap_script =
    \\pid=$1; old=$2; new=$3; res=$4; ver=$5; relaunch=$6
    \\n=0
    \\while kill -0 "$pid" 2>/dev/null; do n=$((n+1)); [ "$n" -gt 300 ] && break; sleep 0.1; done
    \\if kill -0 "$pid" 2>/dev/null; then echo "failed MeowTerm did not quit in time" > "$res"; exit 1; fi
    \\reopen() { [ "$relaunch" = 1 ] && /usr/bin/open -n "$old"; return 0; }
    \\if [ ! -d "$new" ]; then echo "failed the staged update is missing" > "$res"; reopen; exit 1; fi
    \\aside="$old.old-$pid"
    \\if ! mv "$old" "$aside" 2>/dev/null; then echo "failed could not move the old app aside" > "$res"; reopen; exit 1; fi
    \\if mv "$new" "$old" 2>/dev/null && /usr/bin/codesign --verify --deep --strict "$old" 2>/dev/null; then
    \\  echo "ok $ver" > "$res"
    \\  case "$aside" in "$old".old-*) rm -rf "$aside" ;; esac
    \\  rmdir "$(dirname "$new")" 2>/dev/null
    \\else
    \\  if [ -d "$old" ]; then mv "$old" "$aside.bad" 2>/dev/null; fi
    \\  if mv "$aside" "$old" 2>/dev/null; then echo "rolled-back the new app failed its check" > "$res"; else echo "failed could not restore the old app: it is at $aside" > "$res"; fi
    \\  case "$aside.bad" in "$old".old-*.bad) rm -rf "$aside.bad" ;; esac
    \\fi
    \\reopen
    \\exit 0
;

/// The command line that starts the swap in the background. Null when a path is not safe to quote.
pub fn swapLine(a: std.mem.Allocator, pid: i64, bundle: []const u8, staged: []const u8, result_file: []const u8, version: []const u8, relaunch: bool) !?[]u8 {
    if (!std.mem.endsWith(u8, bundle, ".app") or !std.mem.endsWith(u8, staged, "/MeowTerm.app")) return null;
    if (!safePath(bundle) or !safePath(staged) or !safePath(result_file)) return null;
    if (pid <= 1) return null;
    if (std.mem.indexOfAny(u8, version, "\r\n\x00'") != null) return null;
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(a);
    try q.appendSlice(a, "(nohup /bin/sh -c ");
    try quoteInto(a, &q, swap_script);
    try q.appendSlice(a, " sh ");
    try q.print(a, "{d} ", .{pid});
    inline for (.{ bundle, staged, result_file, version }) |s| {
        try quoteInto(a, &q, s);
        try q.append(a, ' ');
    }
    try q.appendSlice(a, if (relaunch) "1" else "0");
    try q.appendSlice(a, " >/dev/null 2>&1 &)");
    return try q.toOwnedSlice(a);
}

/// What the result file the swap left says.
pub const SwapResult = union(enum) { none, ok: []const u8, rolled_back: []const u8, failed: []const u8 };

pub fn parseSwapResult(text: []const u8) SwapResult {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (std.mem.startsWith(u8, t, "ok ")) return .{ .ok = t[3..] };
    if (std.mem.startsWith(u8, t, "rolled-back ")) return .{ .rolled_back = t[12..] };
    if (std.mem.startsWith(u8, t, "failed ")) return .{ .failed = t[7..] };
    return .none;
}

// Tests

const sample =
    \\{"tag_name":"v0.3.0","draft":false,"prerelease":false,"body":"## Changes\n- one","assets":[
    \\{"name":"MeowTerm-0.3.0.dmg","size":14600000,"browser_download_url":"https://github.com/Rohitkk432/MeowTerm/releases/download/v0.3.0/MeowTerm-0.3.0.dmg"},
    \\{"name":"MeowTerm-0.3.0.dmg.sha256","size":90,"browser_download_url":"https://github.com/Rohitkk432/MeowTerm/releases/download/v0.3.0/MeowTerm-0.3.0.dmg.sha256"},
    \\{"name":"MeowTerm-0.3.0.dmg.sig","size":128,"browser_download_url":"https://github.com/Rohitkk432/MeowTerm/releases/download/v0.3.0/MeowTerm-0.3.0.dmg.sig"}]}
;

test "a release with its three assets is installable" {
    var r = (try parseRelease(std.testing.allocator, sample, false)).?;
    defer r.deinit();
    try std.testing.expectEqualStrings("0.3.0", r.version);
    try std.testing.expectEqualStrings("v0.3.0", r.tag);
    try std.testing.expectEqual(@as(u64, 14_600_000), r.dmg_size);
    try std.testing.expect(r.installable());
    try std.testing.expect(std.mem.startsWith(u8, r.notes, "## Changes"));
}

test "a release missing its signature or pointing elsewhere is not installable" {
    const no_sig = "{\"tag_name\":\"v0.3.0\",\"assets\":[{\"name\":\"MeowTerm-0.3.0.dmg\",\"size\":5,\"browser_download_url\":\"https://github.com/Rohitkk432/MeowTerm/releases/download/v0.3.0/MeowTerm-0.3.0.dmg\"},{\"name\":\"MeowTerm-0.3.0.dmg.sha256\",\"browser_download_url\":\"https://github.com/Rohitkk432/MeowTerm/releases/download/v0.3.0/MeowTerm-0.3.0.dmg.sha256\"}]}";
    var r = (try parseRelease(std.testing.allocator, no_sig, false)).?;
    defer r.deinit();
    try std.testing.expect(!r.installable());
    try std.testing.expect(std.mem.indexOf(u8, r.problem, "signature") != null);
    const elsewhere = "{\"tag_name\":\"v0.3.0\",\"assets\":[{\"name\":\"MeowTerm-0.3.0.dmg\",\"browser_download_url\":\"https://evil.example/MeowTerm-0.3.0.dmg\"}]}";
    var e = (try parseRelease(std.testing.allocator, elsewhere, false)).?;
    defer e.deinit();
    try std.testing.expect(!e.installable());
    try std.testing.expect(std.mem.indexOf(u8, e.problem, "disk image") != null);
}

test "a list picks the newest release and skips drafts and pre-releases unless asked" {
    const list =
        \\[{"tag_name":"v0.4.0-beta.1","prerelease":true,"assets":[]},
        \\{"tag_name":"v0.9.0","draft":true,"assets":[]},
        \\{"tag_name":"v0.3.0","assets":[]},
        \\{"tag_name":"v0.2.5","assets":[]},
        \\{"tag_name":"../x","assets":[]}]
    ;
    var a = (try parseRelease(std.testing.allocator, list, false)).?;
    defer a.deinit();
    try std.testing.expectEqualStrings("0.3.0", a.version);
    var b = (try parseRelease(std.testing.allocator, list, true)).?;
    defer b.deinit();
    try std.testing.expectEqualStrings("0.4.0-beta.1", b.version);
    try std.testing.expect(b.prerelease);
    try std.testing.expect((try parseRelease(std.testing.allocator, "[]", false)) == null);
    try std.testing.expectError(error.BadJson, parseRelease(std.testing.allocator, "not json", false));
    try std.testing.expectError(error.BadJson, parseRelease(std.testing.allocator, "3", false));
}

test "from 0.3.0 the newest of 0.4.1, 0.4.2 and 0.5.0 is picked, in any order, and nothing when already newest" {
    const orders = [_][]const u8{
        \\[{"tag_name":"v0.4.1"},{"tag_name":"v0.4.2"},{"tag_name":"v0.5.0"}]
        ,
        \\[{"tag_name":"v0.5.0"},{"tag_name":"v0.4.2"},{"tag_name":"v0.4.1"}]
        ,
        \\[{"tag_name":"v0.4.2"},{"tag_name":"v0.5.0"},{"tag_name":"v0.4.1"},{"tag_name":"v0.6.0-rc.1","prerelease":true}]
        ,
    };
    for (orders) |list| {
        var r = (try parseRelease(std.testing.allocator, list, false)).?;
        defer r.deinit();
        try std.testing.expectEqualStrings("0.5.0", r.version);
        try std.testing.expect(semver.isNewer("0.3.0", r.version));
        try std.testing.expect(!semver.isNewer("0.5.0", r.version));
    }
    // With pre-releases allowed the higher release candidate wins.
    var p = (try parseRelease(std.testing.allocator, orders[2], true)).?;
    defer p.deinit();
    try std.testing.expectEqualStrings("0.6.0-rc.1", p.version);
}

fn asset(comptime name: []const u8) []const u8 {
    return "{\"name\":\"" ++ name ++ "\",\"browser_download_url\":\"https://github.com/" ++ repo ++ "/releases/download/v0.4.2/" ++ name ++ "\"}";
}

test "the highest release with a disk image, checksum and signature is preferred, else the highest" {
    const full_042 = comptime "{\"tag_name\":\"v0.4.2\",\"assets\":[" ++ asset("MeowTerm-0.4.2.dmg") ++ "," ++ asset("MeowTerm-0.4.2.dmg.sha256") ++ "," ++ asset("MeowTerm-0.4.2.dmg.sig") ++ "]}";
    // 0.5.0 has no assets yet: 0.4.2 is offered.
    const list = "[{\"tag_name\":\"v0.5.0\"}," ++ full_042 ++ "]";
    var r = (try parseRelease(std.testing.allocator, list, false)).?;
    defer r.deinit();
    try std.testing.expectEqualStrings("0.4.2", r.version);
    try std.testing.expect(r.installable());
    // No release is complete: the highest is returned, with a problem.
    var h = (try parseRelease(std.testing.allocator, "[{\"tag_name\":\"v0.4.1\"},{\"tag_name\":\"v0.5.0\"}]", false)).?;
    defer h.deinit();
    try std.testing.expectEqualStrings("0.5.0", h.version);
    try std.testing.expect(!h.installable());
}

fn assetsOf(comptime tag: []const u8, comptime dmg_size: []const u8) []const u8 {
    const v = tag[1..];
    const base = "https://github.com/" ++ repo ++ "/releases/download/" ++ tag ++ "/MeowTerm-" ++ v ++ ".dmg";
    return "{\"tag_name\":\"" ++ tag ++ "\",\"assets\":[{\"name\":\"MeowTerm-" ++ v ++ ".dmg\",\"size\":" ++ dmg_size ++ ",\"browser_download_url\":\"" ++ base ++ "\"},{\"name\":\"MeowTerm-" ++ v ++ ".dmg.sha256\",\"browser_download_url\":\"" ++ base ++ ".sha256\"},{\"name\":\"MeowTerm-" ++ v ++ ".dmg.sig\",\"browser_download_url\":\"" ++ base ++ ".sig\"}]}";
}

test "a newer complete release beats an older one, and an oversized disk image is not complete" {
    const newer = comptime assetsOf("v0.5.0", "1000");
    const older = comptime assetsOf("v0.4.2", "1000");
    var r = (try parseRelease(std.testing.allocator, "[" ++ older ++ "," ++ newer ++ "]", false)).?;
    defer r.deinit();
    try std.testing.expectEqualStrings("0.5.0", r.version);
    try std.testing.expect(r.installable());
    // The newest disk image is over the limit: the older complete release is offered.
    const huge = comptime assetsOf("v0.5.0", "999999999999");
    var o = (try parseRelease(std.testing.allocator, "[" ++ huge ++ "," ++ older ++ "]", false)).?;
    defer o.deinit();
    try std.testing.expectEqualStrings("0.4.2", o.version);
}

test "release notes lose their Markdown marks" {
    const a = std.testing.allocator;
    const t = try plainNotes(a, "## What's new\r\n\r\n\r\n- **Updater** with `sig`\n* Second\nplain");
    defer a.free(t);
    try std.testing.expectEqualStrings("What's new\n\n\u{2022} Updater with sig\n\u{2022} Second\nplain\n", t);
}

test "checks are due after the interval and not during a back-off" {
    try std.testing.expect(due(1000, 0, 6, 0));
    try std.testing.expect(!due(1000 + 5 * hour, 1000, 6, 0));
    try std.testing.expect(due(1000 + 6 * hour, 1000, 6, 0));
    try std.testing.expect(!due(1000 + 7 * hour, 1000, 6, 1000 + 8 * hour));
    try std.testing.expect(due(1000, 5000, 6, 0)); // a clock that went back
    try std.testing.expectEqual(@as(u32, 12), intervalHours("12"));
    try std.testing.expectEqual(@as(u32, 6), intervalHours("7"));
}

test "back-off doubles, is capped, and honours a longer server wait" {
    try std.testing.expectEqual(@as(i64, 900), backoffSecs(1, null));
    try std.testing.expectEqual(@as(i64, 1800), backoffSecs(2, null));
    try std.testing.expectEqual(@as(i64, 6 * hour), backoffSecs(30, null));
    try std.testing.expectEqual(@as(i64, 3000), backoffSecs(1, 3000));
    try std.testing.expectEqual(@as(i64, 900), backoffSecs(1, 5));
}

test "response headers: the last block counts, rate limits are told apart" {
    const dump = "HTTP/2 302\r\nlocation: x\r\n\r\nHTTP/2 403\r\nx-ratelimit-remaining: 0\r\nx-ratelimit-reset: 5000\r\ncontent-length: 120\r\n\r\n";
    const h = parseHeaders(dump);
    try std.testing.expectEqual(@as(u16, 403), h.status);
    try std.testing.expect(h.rateLimited());
    try std.testing.expectEqual(@as(i64, 4000), h.waitSecs(1000).?);
    try std.testing.expectEqual(@as(u64, 120), contentLength(dump));
    const plain = parseHeaders("HTTP/2 403\r\nx-ratelimit-remaining: 40\r\n");
    try std.testing.expect(!plain.rateLimited());
    try std.testing.expect(parseHeaders("HTTP/1.1 429 Too Many\r\nretry-after: 60\r\n").rateLimited());
    try std.testing.expectEqual(@as(u64, 0), contentLength("HTTP/2 200\r\n"));
}

test "saved state round trips and ignores a bad version" {
    var s = Saved{ .last_check = 1700000000, .backoff_until = 5, .failures = 2 };
    s.setReady("0.3.0");
    var b: [200]u8 = undefined;
    const back = Saved.parse(s.write(&b));
    try std.testing.expectEqual(@as(i64, 1700000000), back.last_check);
    try std.testing.expectEqual(@as(u32, 2), back.failures);
    try std.testing.expectEqualStrings("0.3.0", back.ready());
    try std.testing.expectEqual(@as(u8, 0), Saved.parse("ready_version=../../x\n").ready_len);
    try std.testing.expectEqual(@as(i64, 0), Saved.parse("garbage").last_check);
}

test "the staged copy sits next to the bundle" {
    var b: [200]u8 = undefined;
    try std.testing.expectEqualStrings("/Applications/.MeowTerm-update", stageDir(&b, "/Applications/MeowTerm.app").?);
    try std.testing.expectEqualStrings("/Users/x/Apps/.MeowTerm-update/MeowTerm.app", stagedApp(&b, "/Users/x/Apps/MeowTerm.app").?);
    try std.testing.expect(stageDir(&b, "/Users/x/zig-out/bin/meowterm") == null);
}

test "the swap line quotes every path and refuses unsafe ones" {
    const a = std.testing.allocator;
    const l = (try swapLine(a, 4242, "/Users/x/My Apps/MeowTerm.app", "/Users/x/My Apps/.MeowTerm-update/MeowTerm.app", "/r/it's.txt", "0.3.0", true)).?;
    defer a.free(l);
    try std.testing.expect(std.mem.indexOf(u8, l, "'/Users/x/My Apps/MeowTerm.app'") != null);
    try std.testing.expect(std.mem.indexOf(u8, l, "'/r/it'\\''s.txt'") != null);
    try std.testing.expect(std.mem.endsWith(u8, l, "1 >/dev/null 2>&1 &)"));
    try std.testing.expect((try swapLine(a, 1, "/x/MeowTerm.app", "/x/.u/MeowTerm.app", "/r", "1.0.0", false)) == null);
    try std.testing.expect((try swapLine(a, 5, "/x/bin/meowterm", "/x/.u/MeowTerm.app", "/r", "1.0.0", false)) == null);
    try std.testing.expect((try swapLine(a, 5, "rel/MeowTerm.app", "/x/.u/MeowTerm.app", "/r", "1.0.0", false)) == null);
    try std.testing.expect((try swapLine(a, 5, "/x/MeowTerm.app", "/x/.u/MeowTerm.app", "/r\n", "1.0.0", false)) == null);
}

test "the swap result file is read" {
    try std.testing.expectEqualStrings("0.3.0", parseSwapResult("ok 0.3.0\n").ok);
    try std.testing.expect(parseSwapResult("rolled-back the new app failed its check") == .rolled_back);
    try std.testing.expectEqualStrings("could not move the old app aside", parseSwapResult("failed could not move the old app aside").failed);
    try std.testing.expect(parseSwapResult("") == .none);
}
