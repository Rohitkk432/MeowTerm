//! The history store: stars, names, archive and delete flags for CLI sessions, kept
//! in one MeowTerm-owned file, `history.json`. The CLIs' own session files are never written. Also the
//! list rules (search, filters, sort), the selection used by the modal, bulk edits, the age text and
//! the one-time import of the reference design's metadata. Pure Zig apart from the file load and save.
const std = @import("std");
const files = @import("../agent/session_files.zig");
const fsutil = @import("../agent/fsutil.zig");

pub const Provider = files.Provider;
pub const max_title = 200;

pub fn providerTag(p: Provider) []const u8 {
    return @tagName(p);
}

/// `claude:<id>` in `buf`, null when it does not fit.
pub fn keyOf(buf: []u8, p: Provider, id: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}:{s}", .{ providerTag(p), id }) catch null;
}

pub const Meta = struct {
    title: ?[]u8 = null,
    folder: ?[]u8 = null,
    starred: bool = false,
    archived: bool = false,
    deleted: bool = false,
    starred_at: i64 = 0,
    archived_at: i64 = 0,
    renamed_at: i64 = 0,
    deleted_at: i64 = 0,

    fn isBlank(m: Meta) bool {
        return m.title == null and !m.starred and !m.archived and !m.deleted;
    }
};

pub const Store = struct {
    gpa: std.mem.Allocator,
    map: std.StringHashMapUnmanaged(Meta) = .empty,

    pub fn init(gpa: std.mem.Allocator) Store {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Store) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            self.gpa.free(e.key_ptr.*);
            if (e.value_ptr.title) |t| self.gpa.free(t);
            if (e.value_ptr.folder) |t| self.gpa.free(t);
        }
        self.map.deinit(self.gpa);
    }

    pub fn get(self: *const Store, p: Provider, id: []const u8) ?*const Meta {
        var b: [256]u8 = undefined;
        const k = keyOf(&b, p, id) orelse return null;
        return self.map.getPtr(k);
    }

    fn ensure(self: *Store, p: Provider, id: []const u8) !*Meta {
        var b: [256]u8 = undefined;
        const k = keyOf(&b, p, id) orelse return error.KeyTooLong;
        if (self.map.getPtr(k)) |m| return m;
        const owned = try self.gpa.dupe(u8, k);
        errdefer self.gpa.free(owned);
        try self.map.put(self.gpa, owned, .{});
        return self.map.getPtr(owned).?;
    }

    fn setText(self: *Store, slot: *?[]u8, text: ?[]const u8) !void {
        const copy = if (text) |t| try self.gpa.dupe(u8, t) else null;
        if (slot.*) |old| self.gpa.free(old);
        slot.* = copy;
    }

    /// Empty or all-blank text clears the user title. Longer than 200 bytes is cut on a character edge.
    pub fn setTitle(self: *Store, p: Provider, id: []const u8, title: []const u8, now: i64) !void {
        const m = try self.ensure(p, id);
        const t = clampTitle(std.mem.trim(u8, title, " \t\r\n"));
        try self.setText(&m.title, if (t.len == 0) null else t);
        m.renamed_at = now;
    }

    pub fn setStarred(self: *Store, p: Provider, id: []const u8, on: bool, now: i64) !void {
        const m = try self.ensure(p, id);
        m.starred = on;
        m.starred_at = now;
    }

    pub fn setArchived(self: *Store, p: Provider, id: []const u8, on: bool, now: i64) !void {
        const m = try self.ensure(p, id);
        m.archived = on;
        m.archived_at = now;
    }

    pub fn setDeleted(self: *Store, p: Provider, id: []const u8, on: bool, now: i64) !void {
        const m = try self.ensure(p, id);
        m.deleted = on;
        m.deleted_at = now;
    }

    pub fn setFolder(self: *Store, p: Provider, id: []const u8, folder: []const u8) !void {
        const m = try self.ensure(p, id);
        try self.setText(&m.folder, folder);
    }

    pub fn isStarred(self: *const Store, p: Provider, id: []const u8) bool {
        return if (self.get(p, id)) |m| m.starred else false;
    }

    pub fn count(self: *const Store) usize {
        return self.map.count();
    }

    /// Folds `other` into this store: per flag, the newer `*_at` wins. A flag with no stamp (0) loses to a stamped one.
    pub fn merge(self: *Store, other: *const Store) !void {
        var it = other.map.iterator();
        while (it.next()) |e| {
            const o = e.value_ptr.*;
            const k = if (e.key_ptr.len <= 256) e.key_ptr.* else continue;
            const colon = std.mem.indexOfScalar(u8, k, ':') orelse continue;
            const p = std.meta.stringToEnum(Provider, k[0..colon]) orelse continue;
            const id = k[colon + 1 ..];
            const m = try self.ensure(p, id);
            if (o.renamed_at >= m.renamed_at and (o.renamed_at > 0 or m.title == null)) {
                try self.setText(&m.title, o.title);
                m.renamed_at = o.renamed_at;
            }
            if (o.starred_at >= m.starred_at) {
                m.starred = o.starred;
                m.starred_at = o.starred_at;
            }
            if (o.archived_at >= m.archived_at) {
                m.archived = o.archived;
                m.archived_at = o.archived_at;
            }
            if (o.deleted_at >= m.deleted_at) {
                m.deleted = o.deleted;
                m.deleted_at = o.deleted_at;
            }
            if (o.folder != null and m.folder == null) try self.setText(&m.folder, o.folder);
        }
    }

    pub fn serialize(self: *const Store, gpa: std.mem.Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);
        try out.appendSlice(gpa, "{\"version\":1,\"sessions\":{");
        // Sorted keys: the same store always writes the same bytes.
        var keys: std.ArrayList([]const u8) = .empty;
        defer keys.deinit(gpa);
        var it = self.map.iterator();
        while (it.next()) |e| if (!e.value_ptr.isBlank() or e.value_ptr.deleted_at > 0 or e.value_ptr.archived_at > 0 or e.value_ptr.starred_at > 0) try keys.append(gpa, e.key_ptr.*);
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        for (keys.items, 0..) |k, i| {
            const m = self.map.get(k).?;
            if (i > 0) try out.append(gpa, ',');
            try jsonString(&out, gpa, k);
            try out.appendSlice(gpa, ":{");
            var first = true;
            if (m.title) |t| {
                try out.appendSlice(gpa, "\"title\":");
                try jsonString(&out, gpa, t);
                first = false;
            }
            if (m.folder) |f| {
                if (!first) try out.append(gpa, ',');
                try out.appendSlice(gpa, "\"folder\":");
                try jsonString(&out, gpa, f);
                first = false;
            }
            inline for (.{ .{ "starred", m.starred, m.starred_at }, .{ "archived", m.archived, m.archived_at }, .{ "deleted", m.deleted, m.deleted_at } }) |f| {
                if (!first) try out.append(gpa, ',');
                first = false;
                try out.print(gpa, "\"{s}\":{},\"{s}_at\":{d}", .{ f[0], f[1], f[0], f[2] });
            }
            try out.print(gpa, ",\"renamed_at\":{d}}}", .{m.renamed_at});
        }
        try out.appendSlice(gpa, "}}");
        return out.toOwnedSlice(gpa);
    }

    pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) !Store {
        const parsed = std.json.parseFromSlice(std.json.Value, gpa, bytes, .{}) catch return error.Corrupt;
        defer parsed.deinit();
        const root = switch (parsed.value) {
            .object => |o| o,
            else => return error.Corrupt,
        };
        const ver = root.get("version") orelse return error.Corrupt;
        if (ver != .integer or ver.integer != 1) return error.Corrupt;
        const sess = switch (root.get("sessions") orelse return error.Corrupt) {
            .object => |o| o,
            else => return error.Corrupt,
        };
        var st = Store.init(gpa);
        errdefer st.deinit();
        var it = sess.iterator();
        while (it.next()) |e| {
            const k = e.key_ptr.*;
            const colon = std.mem.indexOfScalar(u8, k, ':') orelse continue;
            const p = std.meta.stringToEnum(Provider, k[0..colon]) orelse continue;
            const o = switch (e.value_ptr.*) {
                .object => |o| o,
                else => continue,
            };
            const m = try st.ensure(p, k[colon + 1 ..]);
            if (o.get("title")) |v| if (v == .string) try st.setText(&m.title, clampTitle(v.string));
            if (o.get("folder")) |v| if (v == .string) try st.setText(&m.folder, v.string);
            m.starred = boolOf(o, "starred");
            m.archived = boolOf(o, "archived");
            m.deleted = boolOf(o, "deleted");
            m.starred_at = intOf(o, "starred_at");
            m.archived_at = intOf(o, "archived_at");
            m.deleted_at = intOf(o, "deleted_at");
            m.renamed_at = intOf(o, "renamed_at");
        }
        return st;
    }
};

fn boolOf(o: std.json.ObjectMap, k: []const u8) bool {
    return if (o.get(k)) |v| (v == .bool and v.bool) else false;
}

fn intOf(o: std.json.ObjectMap, k: []const u8) i64 {
    return if (o.get(k)) |v| (if (v == .integer) v.integer else 0) else 0;
}

fn jsonString(out: *std.ArrayList(u8), gpa: std.mem.Allocator, s: []const u8) !void {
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

/// At most 200 bytes, never ending inside a UTF-8 character.
pub fn clampTitle(s: []const u8) []const u8 {
    if (s.len <= max_title) return s;
    var n: usize = max_title;
    while (n > 0 and (s[n] & 0xC0) == 0x80) n -= 1;
    return s[0..n];
}

pub const LoadResult = struct { store: Store, reset: bool };

/// Reads the store; a file that does not parse is moved to `history.json.bad-<ts>` and a fresh store starts.
pub fn load(gpa: std.mem.Allocator, path: [:0]const u8, now: i64) LoadResult {
    const bytes = fsutil.readFile(gpa, path, 64 * 1024 * 1024) orelse return .{ .store = Store.init(gpa), .reset = false };
    defer gpa.free(bytes);
    if (Store.parse(gpa, bytes)) |st| return .{ .store = st, .reset = false } else |_| {
        fsutil.moveAside(path, now);
        return .{ .store = Store.init(gpa), .reset = true };
    }
}

extern "c" fn fileno(f: *std.c.FILE) c_int;
extern "c" fn flock(fd: c_int, op: c_int) c_int;

/// Saves under a lock file: re-reads what is on disk, merges (newest stamp wins), writes atomically.
/// Two MeowTerm processes cannot interleave, and neither loses the other's change.
pub fn save(gpa: std.mem.Allocator, store: *Store, path: [:0]const u8) bool {
    var lb: [700]u8 = undefined;
    const lock_path = std.fmt.bufPrintSentinel(&lb, "{s}.lock", .{path}, 0) catch return false;
    const lf = std.c.fopen(lock_path, "a");
    defer if (lf) |f| {
        _ = flock(fileno(f), 8);
        _ = std.c.fclose(f);
    };
    if (lf) |f| _ = flock(fileno(f), 2);
    if (fsutil.readFile(gpa, path, 64 * 1024 * 1024)) |bytes| {
        defer gpa.free(bytes);
        if (Store.parse(gpa, bytes)) |disk_const| {
            var disk = disk_const;
            defer disk.deinit();
            store.merge(&disk) catch {};
        } else |_| {}
    }
    const out = store.serialize(gpa) catch return false;
    defer gpa.free(out);
    return fsutil.writeAtomic(path, out);
}

// Listing rules

pub const Summary = struct {
    provider: Provider,
    id: []const u8,
    /// The CLI's own title.
    title: []const u8,
    updated: i64 = 0,
    created: i64 = 0,
    folder: []const u8 = "",
    /// The git branch the session recorded (Claude writes it on each line; Kiro does not). Empty when unknown.
    branch: []const u8 = "",
    /// The file that holds the conversation (Claude's `.jsonl`, Kiro's `messages.jsonl`); empty when unknown.
    /// Only ever read, for the message count and the search inside chats.
    path: []const u8 = "",
    /// Set by the caller when a tab runs this session and works.
    running: bool = false,
    /// Claude: which login's folder holds it (0 the main one, 1 and up the extra logins of `agent/accounts.zig`).
    account: u8 = 0,
};

pub fn displayTitle(store: *const Store, s: Summary) []const u8 {
    if (store.get(s.provider, s.id)) |m| if (m.title) |t| return t;
    return s.title;
}

/// Why the list is empty. The panel says which one, and offers what fits.
pub const EmptyCause = enum { loading, archived, deleted, filtered, no_agent, nothing };

/// `filtered`: a search or a filter is on. `agent_ready`: Claude or Kiro is installed and switched on.
pub fn emptyCause(busy: bool, view: View, filtered: bool, agent_ready: bool) EmptyCause {
    if (busy) return .loading;
    if (view == .archived) return .archived;
    if (view == .deleted) return .deleted;
    if (filtered) return .filtered;
    if (!agent_ready) return .no_agent;
    return .nothing;
}

pub fn emptyTitle(c: EmptyCause) []const u8 {
    return switch (c) {
        .loading => "Loading\u{2026}",
        .archived => "No archived chats",
        .deleted => "No deleted chats",
        .filtered => "No chats match",
        .no_agent => "No agent is ready",
        .nothing => "No chats yet",
    };
}

pub fn emptyBody(c: EmptyCause) []const u8 {
    return switch (c) {
        .loading => "",
        .archived => "Chats you archive are kept here.",
        .deleted => "Chats you delete from History are listed here.",
        .filtered => "Clear the search and the filters to see every chat.",
        .no_agent => "Chats appear here once Claude or Kiro is installed and switched on in Settings > Agents.",
        .nothing => "Chats from Claude and Kiro appear here once you start one in this folder.",
    };
}

test "empty cause: busy first, then the view, then filters, then missing agents" {
    try std.testing.expectEqual(EmptyCause.loading, emptyCause(true, .archived, true, false));
    try std.testing.expectEqual(EmptyCause.archived, emptyCause(false, .archived, true, false));
    try std.testing.expectEqual(EmptyCause.filtered, emptyCause(false, .live, true, false));
    try std.testing.expectEqual(EmptyCause.no_agent, emptyCause(false, .live, false, false));
    try std.testing.expectEqual(EmptyCause.nothing, emptyCause(false, .live, false, true));
    try std.testing.expect(emptyBody(.nothing).len > 0 and emptyTitle(.nothing).len > 0);
}

pub const View = enum { live, archived, deleted };
pub const DateRange = enum { any, today, week, month };
pub const Sort = enum { updated, created, title, starred };

pub const Query = struct {
    text: []const u8 = "",
    provider: ?Provider = null,
    /// H4: only Claude sessions of this login (0 the main one). Null shows every login.
    account: ?u8 = null,
    starred_only: bool = false,
    view: View = .live,
    scope_folder: ?[]const u8 = null,
    date: DateRange = .any,
    sort: Sort = .updated,
    /// Also match the folder name and the session id.
    extra_search: bool = true,
    /// Asked for a session whose title and folder did not match: true when the chat's own text matched
    /// (the search inside chats, which runs on a worker thread and fills this in when it is done).
    content_match: ?*const fn (Provider, []const u8) bool = null,
    now: i64 = 0,
};

fn dateOk(r: DateRange, updated: i64, now: i64) bool {
    const day: i64 = 86400;
    return switch (r) {
        .any => true,
        .today => updated >= now - day,
        .week => updated >= now - 7 * day,
        .month => updated >= now - 30 * day,
    };
}

fn matchesText(store: *const Store, s: Summary, q: Query) bool {
    const needle = std.mem.trim(u8, q.text, " \t");
    if (needle.len == 0) return true;
    if (std.ascii.findIgnoreCase(displayTitle(store, s), needle) != null) return true;
    if (q.extra_search) {
        if (std.ascii.findIgnoreCase(std.fs.path.basename(s.folder), needle) != null) return true;
        if (std.ascii.findIgnoreCase(s.id, needle) != null) return true;
    }
    if (q.content_match) |f| return f(s.provider, s.id);
    return false;
}

/// Whether the title (the name shown in the row) holds the query. A row that matches only through its
/// folder, its id or the chat's text shows another line under the title.
pub fn titleMatches(store: *const Store, s: Summary, text: []const u8) bool {
    const needle = std.mem.trim(u8, text, " \t");
    return needle.len > 0 and std.ascii.findIgnoreCase(displayTitle(store, s), needle) != null;
}

/// The second line of a row: folder name, branch and message count, joined by " · ", for what is known.
/// `folder` is the whole path (its last part is shown). The wide window has a folder column, so it passes `show_folder` false.
pub fn metaLine(buf: []u8, folder: []const u8, branch: []const u8, messages: ?u32, show_folder: bool) []const u8 {
    var n: usize = 0;
    const base = std.fs.path.basename(folder);
    if (show_folder and base.len > 0) n = put(buf, n, base);
    if (branch.len > 0) {
        if (n > 0) n = put(buf, n, " \u{b7} ");
        n = put(buf, n, branch);
    }
    if (messages) |m| {
        if (n > 0) n = put(buf, n, " \u{b7} ");
        const t = std.fmt.bufPrint(buf[n..], "{d} {s}", .{ m, if (m == 1) "message" else "messages" }) catch "";
        n += t.len;
    }
    return buf[0..n];
}

fn put(buf: []u8, at: usize, text: []const u8) usize {
    const k = @min(text.len, buf.len - at);
    @memcpy(buf[at .. at + k], text[0..k]);
    return at + k;
}

/// The newest session of `provider` whose folder is `folder`, among those not archived or deleted.
/// Null when there is none. "Continue last in this folder" resumes it.
pub fn latestIn(store: *const Store, sums: []const Summary, provider: Provider, folder: []const u8) ?Summary {
    if (folder.len == 0) return null;
    var best: ?Summary = null;
    for (sums) |s| {
        if (s.provider != provider or !std.mem.eql(u8, s.folder, folder)) continue;
        const f = flags(store, s);
        if (f.archived or f.deleted) continue;
        if (best == null or s.updated > best.?.updated) best = s;
    }
    return best;
}

fn flags(store: *const Store, s: Summary) struct { starred: bool, archived: bool, deleted: bool } {
    if (store.get(s.provider, s.id)) |m| return .{ .starred = m.starred, .archived = m.archived, .deleted = m.deleted };
    return .{ .starred = false, .archived = false, .deleted = false };
}

/// Whether `s` is in the list for `q`, ignoring the view (live, archived, deleted).
fn matchesFilters(store: *const Store, s: Summary, q: Query) bool {
    if (q.provider) |p| if (s.provider != p) return false;
    if (q.account) |a| if (s.provider != .claude or s.account != a) return false;
    const f = flags(store, s);
    if (q.starred_only and !f.starred) return false;
    if (q.scope_folder) |folder| if (!std.mem.eql(u8, s.folder, folder)) return false;
    if (!dateOk(q.date, s.updated, q.now)) return false;
    return matchesText(store, s, q);
}

/// Indices of `sums` in display order. Deleted entries show only in the `deleted` view; a deleted entry
/// is never also listed as archived.
pub fn filter(gpa: std.mem.Allocator, store: *const Store, sums: []const Summary, q: Query) ![]usize {
    var out: std.ArrayList(usize) = .empty;
    errdefer out.deinit(gpa);
    for (sums, 0..) |s, i| {
        const f = flags(store, s);
        const in_view = switch (q.view) {
            .live => !f.archived and !f.deleted,
            .archived => f.archived and !f.deleted,
            .deleted => f.deleted,
        };
        if (!in_view) continue;
        if (!matchesFilters(store, s, q)) continue;
        try out.append(gpa, i);
    }
    const Ctx = struct {
        store: *const Store,
        sums: []const Summary,
        sort: Sort,
        fn lt(c: @This(), a: usize, b: usize) bool {
            const x = c.sums[a];
            const y = c.sums[b];
            switch (c.sort) {
                .updated => if (x.updated != y.updated) return x.updated > y.updated,
                .created => if (x.created != y.created) return x.created > y.created,
                .title => {
                    const o = std.ascii.orderIgnoreCase(displayTitle(c.store, x), displayTitle(c.store, y));
                    if (o != .eq) return o == .lt;
                },
                .starred => {
                    const sx = c.store.isStarred(x.provider, x.id);
                    const sy = c.store.isStarred(y.provider, y.id);
                    if (sx != sy) return sx;
                    if (x.updated != y.updated) return x.updated > y.updated;
                },
            }
            return a < b;
        }
    };
    std.mem.sort(usize, out.items, Ctx{ .store = store, .sums = sums, .sort = q.sort }, Ctx.lt);
    return out.toOwnedSlice(gpa);
}

/// H4: how many sessions each agent chip and each login chip stands for.
pub const max_logins = 8;
pub const Counts = struct {
    all: usize = 0,
    by_provider: [3]usize = .{ 0, 0, 0 },
    /// Claude sessions per login (index 0 the main login); logins past the last slot count in the last one.
    by_account: [max_logins]usize = std.mem.zeroes([max_logins]usize),
};

/// Counts the sessions that pass every filter of `q` except the agent and the login, so a chip shows what it would list.
pub fn chipCounts(store: *const Store, sums: []const Summary, q: Query) Counts {
    var base = q;
    base.provider = null;
    base.account = null;
    var c = Counts{};
    for (sums) |s| {
        const f = flags(store, s);
        const in_view = switch (q.view) {
            .live => !f.archived and !f.deleted,
            .archived => f.archived and !f.deleted,
            .deleted => f.deleted,
        };
        if (!in_view or !matchesFilters(store, s, base)) continue;
        c.all += 1;
        c.by_provider[@backingInt(s.provider)] += 1;
        if (s.provider == .claude) c.by_account[@min(s.account, max_logins - 1)] += 1;
    }
    return c;
}

/// The count on the Archived toggle: archived sessions that match every filter but the view.
// Project-folder groups

/// The key of the Ungrouped section in the saved collapse list. No folder path is spelled like this.
pub const ungrouped_key = "?";

/// One section of the list: the sessions of one project folder, or the Ungrouped ones.
pub const Group = struct {
    /// The folder path, empty for Ungrouped.
    folder: []const u8,
    /// All the sessions the filters let through, whether the section is folded or not.
    count: usize,
    /// The newest `updated` among them.
    latest: i64,
    folded: bool,
    /// Where this section's shown sessions start in `Grouped.order` (none when folded).
    start: usize,

    pub fn key(self: Group) []const u8 {
        return if (self.folder.len == 0) ungrouped_key else self.folder;
    }
};

/// One display line: a section header, or one session (an index into `Grouped.order`).
pub const Line = struct { group: usize, item: ?usize = null };

pub const Grouped = struct {
    /// Session indices into `sums`, section by section. Folded sections contribute none.
    order: []usize,
    groups: []Group,
    lines: []Line,

    pub fn deinit(self: *Grouped, gpa: std.mem.Allocator) void {
        gpa.free(self.order);
        gpa.free(self.groups);
        gpa.free(self.lines);
        self.* = .{ .order = &.{}, .groups = &.{}, .lines = &.{} };
    }
};

/// Splits the filtered sessions `visible` (already in the user's sort order) by project folder. A session whose folder is
/// empty or for which `exists` says no goes to Ungrouped. Sections are ordered by their newest session, newest first,
/// with Ungrouped last; the sessions inside one keep their incoming order. `fold` says which sections are folded.
pub fn groupSessions(
    gpa: std.mem.Allocator,
    sums: []const Summary,
    visible: []const usize,
    ctx: anytype,
    comptime exists: fn (@TypeOf(ctx), []const u8) bool,
    comptime fold: fn (@TypeOf(ctx), []const u8) bool,
) !Grouped {
    var groups: std.ArrayList(Group) = .empty;
    defer groups.deinit(gpa);
    // The section of each visible row, found once per row.
    const which = try gpa.alloc(usize, visible.len);
    defer gpa.free(which);
    var known: std.StringHashMapUnmanaged(bool) = .empty;
    defer known.deinit(gpa);
    for (visible, 0..) |si, i| {
        const f = sums[si].folder;
        var folder: []const u8 = "";
        if (f.len > 0) {
            const gop = try known.getOrPut(gpa, f);
            if (!gop.found_existing) gop.value_ptr.* = exists(ctx, f);
            if (gop.value_ptr.*) folder = f;
        }
        var at: ?usize = null;
        for (groups.items, 0..) |g, gi| if (std.mem.eql(u8, g.folder, folder)) {
            at = gi;
            break;
        };
        if (at == null) {
            try groups.append(gpa, .{ .folder = folder, .count = 0, .latest = 0, .folded = false, .start = 0 });
            at = groups.items.len - 1;
        }
        const g = &groups.items[at.?];
        g.count += 1;
        g.latest = @max(g.latest, sums[si].updated);
        which[i] = at.?;
    }
    // Order the sections; remember where each one was so the rows can be moved after it.
    const rank = try gpa.alloc(usize, groups.items.len);
    defer gpa.free(rank);
    const sorted = try gpa.alloc(Group, groups.items.len);
    errdefer gpa.free(sorted);
    const idx = try gpa.alloc(usize, groups.items.len);
    defer gpa.free(idx);
    for (idx, 0..) |*x, i| x.* = i;
    const Ctx = struct {
        gs: []const Group,
        fn lt(c: @This(), a: usize, b: usize) bool {
            const x = c.gs[a];
            const y = c.gs[b];
            if ((x.folder.len == 0) != (y.folder.len == 0)) return y.folder.len == 0;
            if (x.latest != y.latest) return x.latest > y.latest;
            return std.mem.lessThan(u8, x.folder, y.folder);
        }
    };
    std.mem.sort(usize, idx, Ctx{ .gs = groups.items }, Ctx.lt);
    for (idx, 0..) |old, new| {
        rank[old] = new;
        sorted[new] = groups.items[old];
        sorted[new].folded = fold(ctx, sorted[new].key());
    }
    var order: std.ArrayList(usize) = .empty;
    errdefer order.deinit(gpa);
    var lines: std.ArrayList(Line) = .empty;
    errdefer lines.deinit(gpa);
    for (sorted, 0..) |*g, gi| {
        try lines.append(gpa, .{ .group = gi });
        g.start = order.items.len;
        if (g.folded) continue;
        for (visible, 0..) |si, i| {
            if (rank[which[i]] != gi) continue;
            try lines.append(gpa, .{ .group = gi, .item = order.items.len });
            try order.append(gpa, si);
        }
    }
    return .{ .order = try order.toOwnedSlice(gpa), .groups = sorted, .lines = try lines.toOwnedSlice(gpa) };
}

/// The display line that shows session `item` (an index into `order`).
pub fn lineOfItem(lines: []const Line, item: usize) ?usize {
    for (lines, 0..) |l, i| if (l.item != null and l.item.? == item) return i;
    return null;
}

/// The saved list of folded sections: one key per line.
pub fn parseFolded(gpa: std.mem.Allocator, bytes: []const u8, out: *std.ArrayList([]u8)) void {
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (t.len == 0 or out.items.len >= 500) continue;
        const d = gpa.dupe(u8, t) catch return;
        out.append(gpa, d) catch {
            gpa.free(d);
            return;
        };
    }
}

pub fn archivedCount(store: *const Store, sums: []const Summary, q: Query) usize {
    var n: usize = 0;
    for (sums) |s| {
        const f = flags(store, s);
        if (f.archived and !f.deleted and matchesFilters(store, s, q)) n += 1;
    }
    return n;
}

/// The reference design's age text: `now`, `Nm`, `Nh`, `Nd` up to 6 days, then `Mon D`.
pub fn ageText(buf: []u8, now: i64, then: i64) []const u8 {
    const d = now - then;
    if (then <= 0) return "";
    if (d < 60) return "now";
    if (d < 3600) return std.fmt.bufPrint(buf, "{d}m", .{@divFloor(d, 60)}) catch "";
    if (d < 86400) return std.fmt.bufPrint(buf, "{d}h", .{@divFloor(d, 3600)}) catch "";
    if (d < 7 * 86400) return std.fmt.bufPrint(buf, "{d}d", .{@divFloor(d, 86400)}) catch "";
    const days = @divFloor(then, 86400);
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const day = doy - @divFloor(153 * mp + 2, 5) + 1;
    const month: usize = @intCast(if (mp < 10) mp + 3 else mp - 9);
    const names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    return std.fmt.bufPrint(buf, "{s} {d}", .{ names[month - 1], day }) catch "";
}

// Selection (the modal)

pub const Selection = struct {
    gpa: std.mem.Allocator,
    set: std.StringHashMapUnmanaged(void) = .empty,

    pub fn init(gpa: std.mem.Allocator) Selection {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Selection) void {
        self.clear();
        self.set.deinit(self.gpa);
    }

    pub fn clear(self: *Selection) void {
        var it = self.set.keyIterator();
        while (it.next()) |k| self.gpa.free(k.*);
        self.set.clearRetainingCapacity();
    }

    pub fn count(self: *const Selection) usize {
        return self.set.count();
    }

    pub fn has(self: *const Selection, s: Summary) bool {
        var b: [256]u8 = undefined;
        const k = keyOf(&b, s.provider, s.id) orelse return false;
        return self.set.contains(k);
    }

    pub fn add(self: *Selection, s: Summary) !void {
        var b: [256]u8 = undefined;
        const k = keyOf(&b, s.provider, s.id) orelse return;
        if (self.set.contains(k)) return;
        const owned = try self.gpa.dupe(u8, k);
        errdefer self.gpa.free(owned);
        try self.set.put(self.gpa, owned, {});
    }

    pub fn remove(self: *Selection, s: Summary) void {
        var b: [256]u8 = undefined;
        const k = keyOf(&b, s.provider, s.id) orelse return;
        if (self.set.fetchRemove(k)) |kv| self.gpa.free(kv.key);
    }

    pub fn toggle(self: *Selection, s: Summary) !void {
        if (self.has(s)) self.remove(s) else try self.add(s);
    }

    /// Select all acts on the filtered rows only.
    pub fn selectAll(self: *Selection, sums: []const Summary, visible: []const usize) !void {
        for (visible) |i| try self.add(sums[i]);
    }

    pub fn deselectVisible(self: *Selection, sums: []const Summary, visible: []const usize) void {
        for (visible) |i| self.remove(sums[i]);
    }

    pub fn allSelected(self: *const Selection, sums: []const Summary, visible: []const usize) bool {
        if (visible.len == 0) return false;
        for (visible) |i| if (!self.has(sums[i])) return false;
        return true;
    }

    /// Keeps only what is visible, so a bulk action never reaches a hidden row.
    pub fn prune(self: *Selection, sums: []const Summary, visible: []const usize) void {
        var drop: std.ArrayList([]const u8) = .empty;
        defer drop.deinit(self.gpa);
        var it = self.set.keyIterator();
        while (it.next()) |k| {
            var seen = false;
            for (visible) |i| {
                var b: [256]u8 = undefined;
                const vk = keyOf(&b, sums[i].provider, sums[i].id) orelse continue;
                if (std.mem.eql(u8, vk, k.*)) {
                    seen = true;
                    break;
                }
            }
            if (!seen) drop.append(self.gpa, k.*) catch {};
        }
        for (drop.items) |k| if (self.set.fetchRemove(k)) |kv| self.gpa.free(kv.key);
    }

    /// Shift-click: everything between the anchor row and `to` (indices into `visible`).
    pub fn range(self: *Selection, sums: []const Summary, visible: []const usize, from: usize, to: usize) !void {
        const lo = @min(from, to);
        const hi = @min(@max(from, to), visible.len -| 1);
        if (visible.len == 0) return;
        for (visible[lo .. hi + 1]) |i| try self.add(sums[i]);
    }

    /// How many selected sessions are running (skipped by archive and delete).
    pub fn runningCount(self: *const Selection, sums: []const Summary) usize {
        var n: usize = 0;
        for (sums) |s| if (s.running and self.has(s)) {
            n += 1;
        };
        return n;
    }
};

pub const BulkResult = struct { done: usize = 0, skipped_running: usize = 0 };

pub const BulkOp = enum { star, unstar, archive, restore, delete, undelete };

/// Applies `op` to every selected session that is not running. Star and unstar ignore running state.
pub fn bulk(store: *Store, sums: []const Summary, sel: *const Selection, op: BulkOp, now: i64) BulkResult {
    var r = BulkResult{};
    for (sums) |s| {
        if (!sel.has(s)) continue;
        const touches_tab = op == .archive or op == .delete;
        if (touches_tab and s.running) {
            r.skipped_running += 1;
            continue;
        }
        const ok = switch (op) {
            .star => store.setStarred(s.provider, s.id, true, now),
            .unstar => store.setStarred(s.provider, s.id, false, now),
            .archive => store.setArchived(s.provider, s.id, true, now),
            .restore => store.setArchived(s.provider, s.id, false, now),
            .delete => store.setDeleted(s.provider, s.id, true, now),
            .undelete => store.setDeleted(s.provider, s.id, false, now),
        };
        if (ok) |_| r.done += 1 else |_| {}
    }
    return r;
}

/// A bulk rename. `{title}` is the current title and `{n}` the position (from 1). A pattern with
/// neither is a prefix: `<pattern> <title>`.
pub fn renamePattern(gpa: std.mem.Allocator, pattern: []const u8, title: []const u8, n: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const has_title = std.mem.indexOf(u8, pattern, "{title}") != null;
    const has_n = std.mem.indexOf(u8, pattern, "{n}") != null;
    if (!has_title and !has_n) {
        try out.appendSlice(gpa, pattern);
        try out.append(gpa, ' ');
        try out.appendSlice(gpa, title);
        return out.toOwnedSlice(gpa);
    }
    var i: usize = 0;
    while (i < pattern.len) {
        if (std.mem.startsWith(u8, pattern[i..], "{title}")) {
            try out.appendSlice(gpa, title);
            i += 7;
        } else if (std.mem.startsWith(u8, pattern[i..], "{n}")) {
            try out.print(gpa, "{d}", .{n});
            i += 3;
        } else {
            try out.append(gpa, pattern[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(gpa);
}

pub fn bulkRename(gpa: std.mem.Allocator, store: *Store, sums: []const Summary, sel: *const Selection, order: []const usize, pattern: []const u8, now: i64) !usize {
    var done: usize = 0;
    var n: usize = 1;
    for (order) |i| {
        const s = sums[i];
        if (!sel.has(s)) continue;
        const t = try renamePattern(gpa, pattern, displayTitle(store, s), n);
        defer gpa.free(t);
        try store.setTitle(s.provider, s.id, t, now);
        done += 1;
        n += 1;
    }
    return done;
}

// the reference design import

pub const Imported = struct { starred: usize = 0, deleted: usize = 0, renamed: usize = 0, archived: usize = 0 };

/// the reference design keeps ids unprefixed; the provider comes from the listing, else from the id's shape (Kiro ids start `sess_`).
fn guessProvider(known: []const Summary, id: []const u8) Provider {
    for (known) |s| if (std.mem.eql(u8, s.id, id)) return s.provider;
    return if (std.mem.startsWith(u8, id, "sess_")) .kiro else .claude;
}

fn importIds(store: *Store, json: ?[]const u8, known: []const Summary, now: i64, comptime op: BulkOp) usize {
    const j = json orelse return 0;
    const parsed = std.json.parseFromSlice(std.json.Value, store.gpa, j, .{}) catch return 0;
    defer parsed.deinit();
    const arr = switch (parsed.value) {
        .array => |a| a,
        else => return 0,
    };
    var n: usize = 0;
    for (arr.items) |v| {
        if (v != .string) continue;
        const p = guessProvider(known, v.string);
        const ok = switch (op) {
            .star => store.setStarred(p, v.string, true, now),
            .delete => store.setDeleted(p, v.string, true, now),
            .archive => store.setArchived(p, v.string, true, now),
            else => continue,
        };
        if (ok) |_| n += 1 else |_| {}
    }
    return n;
}

/// One-time import of the reference design's `important.json`, `deleted-sessions.json`, `session-titles.json` and its
/// `archivedClaudeSessions` default (as JSON). The reference design's files are only read. An entry the store already
/// has a newer stamp for is kept (imports are stamped 1, older than any user edit).
pub fn importKore(store: *Store, important: ?[]const u8, deleted: ?[]const u8, titles: ?[]const u8, archived: ?[]const u8, known: []const Summary) Imported {
    var r = Imported{};
    r.starred = importIds(store, important, known, 1, .star);
    r.deleted = importIds(store, deleted, known, 1, .delete);
    r.archived = importIds(store, archived, known, 1, .archive);
    if (titles) |j| if (std.json.parseFromSlice(std.json.Value, store.gpa, j, .{})) |parsed| {
        defer parsed.deinit();
        if (parsed.value == .object) {
            var it = parsed.value.object.iterator();
            while (it.next()) |e| {
                if (e.value_ptr.* != .string) continue;
                const p = guessProvider(known, e.key_ptr.*);
                if (store.get(p, e.key_ptr.*)) |m| if (m.renamed_at > 1) continue;
                store.setTitle(p, e.key_ptr.*, e.value_ptr.string, 1) catch continue;
                r.renamed += 1;
            }
        }
    } else |_| {};
    return r;
}

fn sum(p: Provider, id: []const u8, title: []const u8, updated: i64) Summary {
    return .{ .provider = p, .id = id, .title = title, .updated = updated, .folder = "/w/app" };
}

test "store round trip keeps flags, stamps and escapes" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    try st.setTitle(.claude, "a1", "Fix \"the\" bug\nnow", 100);
    try st.setStarred(.claude, "a1", true, 101);
    try st.setArchived(.kiro, "sess_9", true, 102);
    try st.setFolder(.kiro, "sess_9", "/w/x");
    const bytes = try st.serialize(gpa);
    defer gpa.free(bytes);
    var back = try Store.parse(gpa, bytes);
    defer back.deinit();
    const m = back.get(.claude, "a1").?;
    try std.testing.expectEqualStrings("Fix \"the\" bug\nnow", m.title.?);
    try std.testing.expect(m.starred);
    try std.testing.expectEqual(@as(i64, 101), m.starred_at);
    try std.testing.expect(back.get(.kiro, "sess_9").?.archived);
    try std.testing.expectEqualStrings("/w/x", back.get(.kiro, "sess_9").?.folder.?);
    // Ids are namespaced by provider.
    try std.testing.expect(back.get(.kiro, "a1") == null);
    const again = try back.serialize(gpa);
    defer gpa.free(again);
    try std.testing.expectEqualStrings(bytes, again);
}

test "corrupt data is an error, not a crash" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.Corrupt, Store.parse(gpa, "{not json"));
    try std.testing.expectError(error.Corrupt, Store.parse(gpa, "[]"));
    try std.testing.expectError(error.Corrupt, Store.parse(gpa, "{\"version\":2,\"sessions\":{}}"));
    try std.testing.expectError(error.Corrupt, Store.parse(gpa, "{\"version\":1}"));
    var empty = try Store.parse(gpa, "{\"version\":1,\"sessions\":{\"bogus\":1,\"x:y\":{}}}");
    defer empty.deinit();
    try std.testing.expectEqual(@as(usize, 0), empty.count());
}

test "title rules: empty clears, long is cut on a character edge" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    try st.setTitle(.claude, "a", "  name  ", 5);
    try std.testing.expectEqualStrings("name", st.get(.claude, "a").?.title.?);
    try st.setTitle(.claude, "a", "   ", 6);
    try std.testing.expect(st.get(.claude, "a").?.title == null);
    var long: [300]u8 = undefined;
    for (0..150) |i| {
        long[2 * i] = 0xC3;
        long[2 * i + 1] = 0xA9;
    }
    const cut = clampTitle(&long);
    try std.testing.expect(cut.len <= max_title);
    try std.testing.expect(std.unicode.utf8ValidateSlice(cut));
}

test "merge: the newest stamp wins per flag" {
    const gpa = std.testing.allocator;
    var a = Store.init(gpa);
    defer a.deinit();
    var b = Store.init(gpa);
    defer b.deinit();
    try a.setStarred(.claude, "x", true, 10);
    try b.setStarred(.claude, "x", false, 20);
    try a.setArchived(.claude, "x", true, 30);
    try b.setArchived(.claude, "x", false, 25);
    try b.setTitle(.claude, "y", "from b", 7);
    try a.merge(&b);
    try std.testing.expect(!a.get(.claude, "x").?.starred);
    try std.testing.expect(a.get(.claude, "x").?.archived);
    try std.testing.expectEqualStrings("from b", a.get(.claude, "y").?.title.?);
}

test "save and load through a file, concurrent writers keep both changes, bad file is moved aside" {
    const gpa = std.testing.allocator;
    var tmp_buf: [200]u8 = undefined;
    const dir = try std.fmt.bufPrintSentinel(&tmp_buf, "/tmp/mt-history-test-{d}", .{fsutil.now()}, 0);
    _ = std.c.mkdir(dir, 0o755);
    var pb: [260]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&pb, "{s}/history.json", .{dir}, 0);
    defer _ = std.c.unlink(path);
    var one = Store.init(gpa);
    defer one.deinit();
    var two = Store.init(gpa);
    defer two.deinit();
    try one.setStarred(.claude, "a", true, 10);
    try two.setStarred(.claude, "b", true, 11);
    try std.testing.expect(save(gpa, &one, path));
    try std.testing.expect(save(gpa, &two, path));
    var r = load(gpa, path, 99);
    defer r.store.deinit();
    try std.testing.expect(!r.reset);
    try std.testing.expect(r.store.isStarred(.claude, "a"));
    try std.testing.expect(r.store.isStarred(.claude, "b"));
    try std.testing.expect(fsutil.writeAtomic(path, "garbage"));
    var bad = load(gpa, path, 77);
    defer bad.store.deinit();
    try std.testing.expect(bad.reset);
    try std.testing.expectEqual(@as(usize, 0), bad.store.count());
    var bp: [300]u8 = undefined;
    const moved = try std.fmt.bufPrintSentinel(&bp, "{s}.bad-77", .{path}, 0);
    try std.testing.expect(fsutil.exists(moved));
    _ = std.c.unlink(moved);
    _ = std.c.unlink(try std.fmt.bufPrintSentinel(&bp, "{s}.lock", .{path}, 0));
    _ = std.c.rmdir(dir);
}

test "filter: views, search, agent, star, scope, date" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const sums = [_]Summary{
        sum(.claude, "c1", "Fix login bug", 1000),
        sum(.claude, "c2", "Write docs", 3000),
        sum(.kiro, "sess_k1", "Refactor parser", 2000),
        .{ .provider = .kiro, .id = "sess_k2", .title = "Other folder", .updated = 500, .folder = "/w/other" },
    };
    try st.setStarred(.kiro, "sess_k1", true, 1);
    try st.setArchived(.claude, "c2", true, 1);
    try st.setDeleted(.kiro, "sess_k2", true, 1);
    const live = try filter(gpa, &st, &sums, .{ .now = 4000 });
    defer gpa.free(live);
    try std.testing.expectEqualSlices(usize, &.{ 2, 0 }, live);
    const arch = try filter(gpa, &st, &sums, .{ .view = .archived, .now = 4000 });
    defer gpa.free(arch);
    try std.testing.expectEqualSlices(usize, &.{1}, arch);
    const del = try filter(gpa, &st, &sums, .{ .view = .deleted, .now = 4000 });
    defer gpa.free(del);
    try std.testing.expectEqualSlices(usize, &.{3}, del);
    const q = try filter(gpa, &st, &sums, .{ .text = "  LOGIN ", .now = 4000 });
    defer gpa.free(q);
    try std.testing.expectEqualSlices(usize, &.{0}, q);
    const star = try filter(gpa, &st, &sums, .{ .starred_only = true, .now = 4000 });
    defer gpa.free(star);
    try std.testing.expectEqualSlices(usize, &.{2}, star);
    const kiro = try filter(gpa, &st, &sums, .{ .provider = .kiro, .now = 4000 });
    defer gpa.free(kiro);
    try std.testing.expectEqualSlices(usize, &.{2}, kiro);
    const scope = try filter(gpa, &st, &sums, .{ .scope_folder = "/w/app", .view = .live, .now = 4000 });
    defer gpa.free(scope);
    try std.testing.expectEqual(@as(usize, 2), scope.len);
    const by_id = try filter(gpa, &st, &sums, .{ .text = "sess_k1", .now = 4000 });
    defer gpa.free(by_id);
    try std.testing.expectEqualSlices(usize, &.{2}, by_id);
    const no_extra = try filter(gpa, &st, &sums, .{ .text = "sess_k1", .extra_search = false, .now = 4000 });
    defer gpa.free(no_extra);
    try std.testing.expectEqual(@as(usize, 0), no_extra.len);
    const day: i64 = 86400;
    const recent = [_]Summary{ sum(.claude, "n", "new", 10 * day), sum(.claude, "o", "old", 1 * day) };
    const today = try filter(gpa, &st, &recent, .{ .date = .today, .now = 10 * day + 5 });
    defer gpa.free(today);
    try std.testing.expectEqualSlices(usize, &.{0}, today);
    const month = try filter(gpa, &st, &recent, .{ .date = .month, .now = 10 * day + 5 });
    defer gpa.free(month);
    try std.testing.expectEqual(@as(usize, 2), month.len);
    try std.testing.expectEqual(@as(usize, 1), archivedCount(&st, &sums, .{ .now = 4000 }));
}

test "a renamed session searches and sorts by its own title" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const sums = [_]Summary{ sum(.claude, "a", "zzz", 10), sum(.claude, "b", "mmm", 20), sum(.claude, "c", "aaa", 30) };
    try st.setTitle(.claude, "a", "Alpha", 1);
    const by_title = try filter(gpa, &st, &sums, .{ .sort = .title });
    defer gpa.free(by_title);
    try std.testing.expectEqualSlices(usize, &.{ 2, 0, 1 }, by_title);
    const found = try filter(gpa, &st, &sums, .{ .text = "alpha" });
    defer gpa.free(found);
    try std.testing.expectEqualSlices(usize, &.{0}, found);
    const gone = try filter(gpa, &st, &sums, .{ .text = "zzz", .extra_search = false });
    defer gpa.free(gone);
    try std.testing.expectEqual(@as(usize, 0), gone.len);
}

test "sort: updated, created, starred first" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    var sums = [_]Summary{ sum(.claude, "a", "a", 10), sum(.claude, "b", "b", 20), sum(.claude, "c", "c", 30) };
    sums[0].created = 300;
    sums[1].created = 100;
    sums[2].created = 200;
    try st.setStarred(.claude, "a", true, 1);
    const upd = try filter(gpa, &st, &sums, .{});
    defer gpa.free(upd);
    try std.testing.expectEqualSlices(usize, &.{ 2, 1, 0 }, upd);
    const cr = try filter(gpa, &st, &sums, .{ .sort = .created });
    defer gpa.free(cr);
    try std.testing.expectEqualSlices(usize, &.{ 0, 2, 1 }, cr);
    const sf = try filter(gpa, &st, &sums, .{ .sort = .starred });
    defer gpa.free(sf);
    try std.testing.expectEqualSlices(usize, &.{ 0, 2, 1 }, sf);
}

test "age text follows the reference design" {
    var b: [16]u8 = undefined;
    const now: i64 = 1_800_000_000;
    try std.testing.expectEqualStrings("now", ageText(&b, now, now - 30));
    try std.testing.expectEqualStrings("5m", ageText(&b, now, now - 300));
    try std.testing.expectEqualStrings("3h", ageText(&b, now, now - 3 * 3600 - 5));
    try std.testing.expectEqualStrings("6d", ageText(&b, now, now - 6 * 86400));
    // 2025-12-01 00:00 UTC = 1764547200, shown as "Dec 1" once older than 6 days.
    try std.testing.expectEqualStrings("Dec 1", ageText(&b, 1764547200 + 20 * 86400, 1764547200 + 3600));
    try std.testing.expectEqualStrings("", ageText(&b, now, 0));
}

test "selection: select all acts on filtered rows, prune, range, running count" {
    const gpa = std.testing.allocator;
    var sel = Selection.init(gpa);
    defer sel.deinit();
    var sums = [_]Summary{ sum(.claude, "a", "a", 1), sum(.claude, "b", "b", 2), sum(.kiro, "a", "kiro a", 3), sum(.claude, "d", "d", 4) };
    sums[1].running = true;
    const visible = [_]usize{ 0, 1, 2 };
    try sel.selectAll(&sums, &visible);
    try std.testing.expectEqual(@as(usize, 3), sel.count());
    try std.testing.expect(sel.allSelected(&sums, &visible));
    // Same id under two providers are two entries.
    try std.testing.expect(sel.has(sums[2]) and sel.has(sums[0]));
    try std.testing.expect(!sel.has(sums[3]));
    try std.testing.expectEqual(@as(usize, 1), sel.runningCount(&sums));
    sel.prune(&sums, &.{ 0, 1 });
    try std.testing.expectEqual(@as(usize, 2), sel.count());
    try std.testing.expect(!sel.has(sums[2]));
    sel.deselectVisible(&sums, &.{ 0, 1 });
    try std.testing.expectEqual(@as(usize, 0), sel.count());
    try sel.range(&sums, &visible, 2, 1);
    try std.testing.expectEqual(@as(usize, 2), sel.count());
    try sel.toggle(sums[2]);
    try std.testing.expectEqual(@as(usize, 1), sel.count());
    sel.clear();
    try std.testing.expect(!sel.allSelected(&sums, &.{}));
}

test "bulk star, archive, restore, delete skip running sessions where they must" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    var sel = Selection.init(gpa);
    defer sel.deinit();
    var sums = [_]Summary{ sum(.claude, "a", "a", 1), sum(.claude, "b", "b", 2) };
    sums[1].running = true;
    try sel.selectAll(&sums, &.{ 0, 1 });
    const s = bulk(&st, &sums, &sel, .star, 5);
    try std.testing.expectEqual(@as(usize, 2), s.done);
    const a = bulk(&st, &sums, &sel, .archive, 6);
    try std.testing.expectEqual(@as(usize, 1), a.done);
    try std.testing.expectEqual(@as(usize, 1), a.skipped_running);
    try std.testing.expect(st.get(.claude, "a").?.archived);
    try std.testing.expect(st.get(.claude, "b") != null and !st.get(.claude, "b").?.archived);
    _ = bulk(&st, &sums, &sel, .restore, 7);
    try std.testing.expect(!st.get(.claude, "a").?.archived);
    const d = bulk(&st, &sums, &sel, .delete, 8);
    try std.testing.expectEqual(@as(usize, 1), d.done);
    _ = bulk(&st, &sums, &sel, .undelete, 9);
    try std.testing.expect(!st.get(.claude, "a").?.deleted);
    _ = bulk(&st, &sums, &sel, .unstar, 10);
    try std.testing.expect(!st.isStarred(.claude, "a"));
}

test "bulk rename: pattern, prefix and numbering" {
    const gpa = std.testing.allocator;
    const a = try renamePattern(gpa, "Sprint {n}: {title}", "login", 3);
    defer gpa.free(a);
    try std.testing.expectEqualStrings("Sprint 3: login", a);
    const b = try renamePattern(gpa, "Old", "login", 1);
    defer gpa.free(b);
    try std.testing.expectEqualStrings("Old login", b);
    var st = Store.init(gpa);
    defer st.deinit();
    var sel = Selection.init(gpa);
    defer sel.deinit();
    const sums = [_]Summary{ sum(.claude, "a", "first", 1), sum(.claude, "b", "second", 2), sum(.claude, "c", "third", 3) };
    try sel.add(sums[0]);
    try sel.add(sums[2]);
    const n = try bulkRename(gpa, &st, &sums, &sel, &.{ 2, 1, 0 }, "#{n} {title}", 9);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expectEqualStrings("#1 third", st.get(.claude, "c").?.title.?);
    try std.testing.expectEqualStrings("#2 first", st.get(.claude, "a").?.title.?);
    try std.testing.expect(st.get(.claude, "b") == null);
}

test "legacy import: stars, deletes, names and archive, provider by listing or id shape" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const known = [_]Summary{sum(.kiro, "uuid-like-kiro", "k", 1)};
    const r = importKore(&st, "[\"c1\",\"sess_7\"]", "[\"c9\"]", "{\"c1\":\"Named one\",\"uuid-like-kiro\":\"Named kiro\",\"bad\":3}", "[\"c2\"]", &known);
    try std.testing.expectEqual(@as(usize, 2), r.starred);
    try std.testing.expectEqual(@as(usize, 1), r.deleted);
    try std.testing.expectEqual(@as(usize, 2), r.renamed);
    try std.testing.expectEqual(@as(usize, 1), r.archived);
    try std.testing.expect(st.isStarred(.claude, "c1"));
    try std.testing.expect(st.isStarred(.kiro, "sess_7"));
    try std.testing.expect(st.get(.claude, "c9").?.deleted);
    try std.testing.expectEqualStrings("Named kiro", st.get(.kiro, "uuid-like-kiro").?.title.?);
    try std.testing.expect(st.get(.claude, "c2").?.archived);
    // A newer user edit is not overwritten by a second import.
    try st.setTitle(.claude, "c1", "Mine", 50);
    _ = importKore(&st, null, null, "{\"c1\":\"Named one\"}", null, &known);
    try std.testing.expectEqualStrings("Mine", st.get(.claude, "c1").?.title.?);
    // Bad input imports nothing.
    const none = importKore(&st, "oops", null, "[]", "{}", &known);
    try std.testing.expectEqual(@as(usize, 0), none.starred + none.renamed + none.archived);
}

fn contentYes(_: Provider, id: []const u8) bool {
    return std.mem.eql(u8, id, "inside");
}

test "a chat whose text matched is listed, and the title test says the row matched elsewhere" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    const sums = [_]Summary{ sum(.claude, "t", "Parser fix", 3), sum(.claude, "inside", "Other", 2), sum(.claude, "no", "Nothing", 1) };
    const idx = try filter(gpa, &st, &sums, .{ .text = "parser", .content_match = contentYes });
    defer gpa.free(idx);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1 }, idx);
    try std.testing.expect(titleMatches(&st, sums[0], "parser"));
    try std.testing.expect(!titleMatches(&st, sums[1], "parser"));
    try std.testing.expect(!titleMatches(&st, sums[0], "  "));
}

test "latestIn: newest live session of one agent in one folder" {
    const gpa = std.testing.allocator;
    var st = Store.init(gpa);
    defer st.deinit();
    var sums = [_]Summary{ sum(.claude, "old", "A", 1), sum(.claude, "new", "B", 9), sum(.kiro, "k", "C", 20), sum(.claude, "arch", "D", 30) };
    sums[3].folder = "/w/app";
    try st.setArchived(.claude, "arch", true, 5);
    try std.testing.expectEqualStrings("new", latestIn(&st, &sums, .claude, "/w/app").?.id);
    try std.testing.expectEqualStrings("k", latestIn(&st, &sums, .kiro, "/w/app").?.id);
    try std.testing.expect(latestIn(&st, &sums, .claude, "/w/other") == null);
    try std.testing.expect(latestIn(&st, &sums, .claude, "") == null);
}

test "meta line: folder, branch and count, whatever is known" {
    var b: [128]u8 = undefined;
    try std.testing.expectEqualStrings("proj \u{b7} main \u{b7} 42 messages", metaLine(&b, "/w/proj", "main", 42, true));
    try std.testing.expectEqualStrings("proj \u{b7} 1 message", metaLine(&b, "/w/proj", "", 1, true));
    try std.testing.expectEqualStrings("main \u{b7} 3 messages", metaLine(&b, "/w/proj", "main", 3, false));
    try std.testing.expectEqualStrings("billing-api", metaLine(&b, "/x/billing-api", "", null, true));
    try std.testing.expectEqualStrings("", metaLine(&b, "", "", null, true));
    var tiny: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), metaLine(&tiny, "/w/projects", "", null, true).len);
}

const TestFs = struct {
    gone: []const u8 = "/gone",
    folded: []const u8 = "",
    fn exists(self: TestFs, f: []const u8) bool {
        return !std.mem.eql(u8, f, self.gone);
    }
    fn fold(self: TestFs, k: []const u8) bool {
        return self.folded.len > 0 and std.mem.eql(u8, k, self.folded);
    }
};

test "groups: by folder, newest section first, Ungrouped last, missing folders ungrouped" {
    const gpa = std.testing.allocator;
    var sums = [_]Summary{
        .{ .provider = .claude, .id = "a", .title = "a", .updated = 10, .folder = "/w/alpha" },
        .{ .provider = .claude, .id = "b", .title = "b", .updated = 50, .folder = "/w/beta" },
        .{ .provider = .kiro, .id = "c", .title = "c", .updated = 30, .folder = "/w/alpha" },
        .{ .provider = .kiro, .id = "d", .title = "d", .updated = 99, .folder = "" },
        .{ .provider = .kiro, .id = "e", .title = "e", .updated = 70, .folder = "/gone" },
    };
    const vis = [_]usize{ 3, 4, 1, 2, 0 };
    var g = try groupSessions(gpa, &sums, &vis, TestFs{}, TestFs.exists, TestFs.fold);
    defer g.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 3), g.groups.len);
    try std.testing.expectEqualStrings("/w/beta", g.groups[0].folder);
    try std.testing.expectEqualStrings("/w/alpha", g.groups[1].folder);
    try std.testing.expectEqual(@as(i64, 30), g.groups[1].latest);
    try std.testing.expectEqual(@as(usize, 2), g.groups[1].count);
    try std.testing.expectEqualStrings("", g.groups[2].folder);
    try std.testing.expectEqual(@as(usize, 2), g.groups[2].count);
    try std.testing.expectEqualStrings(ungrouped_key, g.groups[2].key());
    // Rows keep the incoming order inside a section: 2 before 0 here, 3 before 4 in Ungrouped.
    try std.testing.expectEqualSlices(usize, &.{ 1, 2, 0, 3, 4 }, g.order);
    try std.testing.expectEqual(@as(usize, 3 + 5), g.lines.len);
    try std.testing.expect(g.lines[0].item == null and g.lines[1].item.? == 0);
    try std.testing.expectEqual(@as(?usize, 4), lineOfItem(g.lines, 2));
}

test "groups: a folded section keeps its count but shows no rows" {
    const gpa = std.testing.allocator;
    var sums = [_]Summary{
        .{ .provider = .claude, .id = "a", .title = "a", .updated = 10, .folder = "/w/alpha" },
        .{ .provider = .claude, .id = "b", .title = "b", .updated = 50, .folder = "/w/beta" },
    };
    const vis = [_]usize{ 1, 0 };
    var g = try groupSessions(gpa, &sums, &vis, TestFs{ .folded = "/w/beta" }, TestFs.exists, TestFs.fold);
    defer g.deinit(gpa);
    try std.testing.expect(g.groups[0].folded and g.groups[0].count == 1);
    try std.testing.expectEqualSlices(usize, &.{0}, g.order);
    try std.testing.expectEqual(@as(usize, 3), g.lines.len);
    try std.testing.expect(lineOfItem(g.lines, 0).? == 2);
}

test "groups: nothing visible gives nothing" {
    const gpa = std.testing.allocator;
    var g = try groupSessions(gpa, &.{}, &.{}, TestFs{}, TestFs.exists, TestFs.fold);
    defer g.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 0), g.lines.len);
}

test "folded list parses one key per line" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList([]u8) = .empty;
    defer {
        for (out.items) |x| gpa.free(x);
        out.deinit(gpa);
    }
    parseFolded(gpa, "/w/a\n\n ? \r\n/w/b", &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
    try std.testing.expectEqualStrings("?", out.items[1]);
}

test "chip counts ignore the agent and login filters but keep the others" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    const sums = [_]Summary{
        .{ .provider = .claude, .id = "a", .title = "retry logic", .updated = 100, .created = 50 },
        .{ .provider = .claude, .id = "b", .title = "retry docs", .updated = 90, .account = 1 },
        .{ .provider = .kiro, .id = "c", .title = "retry tests", .updated = 80 },
        .{ .provider = .kiro, .id = "d", .title = "other", .updated = 70 },
    };
    const c = chipCounts(&store, &sums, .{ .text = "retry", .provider = .kiro, .account = 1, .now = 200 });
    try std.testing.expectEqual(@as(usize, 3), c.all);
    try std.testing.expectEqual(@as(usize, 2), c.by_provider[@backingInt(Provider.claude)]);
    try std.testing.expectEqual(@as(usize, 1), c.by_provider[@backingInt(Provider.kiro)]);
    try std.testing.expectEqual(@as(usize, 1), c.by_account[0]);
    try std.testing.expectEqual(@as(usize, 1), c.by_account[1]);
}

test "the login filter lists only that Claude login" {
    var store = Store.init(std.testing.allocator);
    defer store.deinit();
    const sums = [_]Summary{
        .{ .provider = .claude, .id = "a", .title = "x", .updated = 100 },
        .{ .provider = .claude, .id = "b", .title = "y", .updated = 90, .account = 1 },
        .{ .provider = .kiro, .id = "c", .title = "z", .updated = 80 },
    };
    const idx = try filter(std.testing.allocator, &store, &sums, .{ .account = 1, .now = 200 });
    defer std.testing.allocator.free(idx);
    try std.testing.expectEqual(@as(usize, 1), idx.len);
    try std.testing.expectEqual(@as(usize, 1), idx[0]);
}
