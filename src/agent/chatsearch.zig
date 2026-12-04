//! Search inside chats and the message count of a chat, for the History panel. Everything here only
//! READS Claude's and Kiro's session files. The readers and the text rules are pure and tested; the worker
//! thread wraps them. Results come back on the main thread (`on_done`).
//! shortcut: no persistent index. A search reads at most `max_files` chats (the newest that pass the other
//! filters), `chattext.file_cap` bytes of each, on one worker thread; a newer keystroke cancels the older search.
//! Upgrade to an index kept on disk when the history grows past a few thousand chats worth searching.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const fsutil = @import("fsutil.zig");
const history = @import("../model/history.zig");
const tx = @import("chattext.zig");
const spin = @import("spin.zig");

const Provider = history.Provider;
const gpa = std.heap.c_allocator;

/// The most chats one search reads.
pub const max_files = 300;
/// A query shorter than this searches titles only.
pub const min_needle = 3;

/// Runs on the main thread when a search or a count has been stored.
pub var on_done: ?*const fn () void = null;

// The worker

pub const Target = struct { provider: Provider, id: []const u8, path: []const u8, updated: i64 = 0 };

const Request = struct {
    arena: std.heap.ArenaAllocator,
    needle: []const u8,
    targets: []Target,
    gen: u32,

    fn make(needle: []const u8, targets: []const Target, gen: u32) ?*Request {
        const r = gpa.create(Request) catch return null;
        r.arena = std.heap.ArenaAllocator.init(gpa);
        const a = r.arena.allocator();
        const list = a.alloc(Target, targets.len) catch return r.fail();
        for (targets, 0..) |t, i| {
            list[i] = .{ .provider = t.provider, .id = a.dupe(u8, t.id) catch return r.fail(), .path = a.dupe(u8, t.path) catch return r.fail(), .updated = t.updated };
        }
        r.needle = a.dupe(u8, needle) catch return r.fail();
        r.targets = list;
        r.gen = gen;
        return r;
    }

    fn fail(r: *Request) ?*Request {
        r.arena.deinit();
        gpa.destroy(r);
        return null;
    }

    fn free(r: *Request) void {
        r.arena.deinit();
        gpa.destroy(r);
    }
};

var lk: spin.Lock = .{};
var pending_search: ?*Request = null;
var count_queue: [8]?*Request = @splat(null);
var running = false;
var search_gen = std.atomic.Value(u32).init(0);

const Hit = struct { key: []const u8, snippet: []const u8 };
const SearchDone = struct { arena: std.heap.ArenaAllocator, needle: []const u8, hits: []Hit, gen: u32 };
const CountItem = struct { key: []const u8, updated: i64, n: u32 };
const CountDone = struct { arena: std.heap.ArenaAllocator, items: []CountItem };

// Main thread state
var typed: [tx.max_needle]u8 = undefined;
var typed_len: usize = 0;
var found: ?*SearchDone = null;
var found_map: std.StringHashMapUnmanaged([]const u8) = .empty;
var searching = false;

const CountEntry = struct { updated: i64, n: u32 };
var counts: std.StringHashMapUnmanaged(CountEntry) = .empty;
var asked: std.StringHashMapUnmanaged(i64) = .empty;

fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t");
}

/// Starts a search for `needle` in `targets` (newest first, at most `max_files` are read). Main thread.
/// A needle shorter than `min_needle` drops the results instead.
pub fn request(needle_raw: []const u8, targets: []const Target) void {
    const needle = trimmed(needle_raw)[0..@min(trimmed(needle_raw).len, tx.max_needle)];
    @memcpy(typed[0..needle.len], needle);
    typed_len = needle.len;
    const gen = search_gen.fetchAdd(1, .acq_rel) + 1;
    if (needle.len < min_needle) {
        clearFound();
        searching = false;
        return;
    }
    const n = @min(targets.len, max_files);
    const r = Request.make(needle, targets[0..n], gen) orelse return;
    searching = true;
    lk.lock();
    if (pending_search) |old| old.free();
    pending_search = r;
    const spawn = !running;
    running = true;
    lk.unlock();
    if (spawn) startWorker();
}

fn startWorker() void {
    const t = std.Thread.spawn(.{}, worker, .{}) catch {
        lk.lock();
        running = false;
        lk.unlock();
        searching = false;
        return;
    };
    t.detach();
}

fn worker() void {
    const blk = gpa.alloc(u8, tx.block_size) catch {
        lk.lock();
        running = false;
        lk.unlock();
        return;
    };
    defer gpa.free(blk);
    var scratch = std.heap.ArenaAllocator.init(gpa);
    defer scratch.deinit();
    while (true) {
        lk.lock();
        const job_search: ?*Request = pending_search;
        pending_search = null;
        var job_count: ?*Request = null;
        if (job_search == null) for (&count_queue) |*slot| if (slot.*) |r| {
            job_count = r;
            slot.* = null;
            break;
        };
        if (job_search == null and job_count == null) running = false;
        lk.unlock();
        if (job_search) |r| {
            runSearch(r, blk, &scratch);
            r.free();
        } else if (job_count) |r| {
            runCount(r, blk);
            r.free();
        } else return;
    }
}

fn zPath(buf: []u8, p: []const u8) ?[:0]const u8 {
    return fsutil.pathZ(buf, "{s}", .{p});
}

fn runSearch(r: *Request, blk: []u8, scratch: *std.heap.ArenaAllocator) void {
    var out = std.heap.ArenaAllocator.init(gpa);
    var hits: std.ArrayList(Hit) = .empty;
    const oa = out.allocator();
    var sb: [tx.snippet_max]u8 = undefined;
    var kb: [160]u8 = undefined;
    for (r.targets) |t| {
        if (search_gen.load(.acquire) != r.gen) {
            out.deinit();
            return;
        }
        var pb: [1200]u8 = undefined;
        const pz = zPath(&pb, t.path) orelse continue;
        var rd = tx.Reader{ .buf = blk, .path = pz, .limit = tx.file_cap };
        const key = history.keyOf(&kb, t.provider, t.id) orelse continue;
        while (rd.next()) |chunk| {
            if (search_gen.load(.acquire) != r.gen) {
                out.deinit();
                return;
            }
            if (tx.searchBlock(scratch, chunk, t.provider, r.needle, &sb)) |snip| {
                const k = oa.dupe(u8, key) catch break;
                const s = oa.dupe(u8, snip) catch break;
                hits.append(oa, .{ .key = k, .snippet = s }) catch break;
                break;
            }
        }
    }
    // Everything is allocated before `out` is moved into the result: the copy owns what it held at that moment.
    const needle = oa.dupe(u8, r.needle) catch "";
    const d = gpa.create(SearchDone) catch {
        out.deinit();
        return;
    };
    d.* = .{ .arena = out, .needle = needle, .hits = hits.items, .gen = r.gen };
    u.onMain(d, searchDelivered);
}

fn clearFound() void {
    found_map.clearAndFree(gpa);
    if (found) |f| {
        f.arena.deinit();
        gpa.destroy(f);
    }
    found = null;
}

fn searchDelivered(ctx: ?*anyopaque) callconv(.c) void {
    const d: *SearchDone = @ptrCast(@alignCast(ctx orelse return));
    if (d.gen != search_gen.load(.acquire)) {
        d.arena.deinit();
        gpa.destroy(d);
        return;
    }
    clearFound();
    found = d;
    searching = false;
    for (d.hits) |h| found_map.put(gpa, h.key, h.snippet) catch {};
    if (on_done) |f| f();
}

/// True while a search for the current query has not come back.
pub fn busy() bool {
    return searching;
}

fn validFor() bool {
    const f = found orelse return false;
    return std.ascii.eqlIgnoreCase(f.needle, typed[0..typed_len]);
}

/// Whether the text of chat `id` matched the current query. False until the search has come back.
pub fn matches(p: Provider, id: []const u8) bool {
    if (!validFor()) return false;
    var kb: [160]u8 = undefined;
    const key = history.keyOf(&kb, p, id) orelse return false;
    return found_map.contains(key);
}

/// The snippet for a chat that matched, or null.
pub fn snippet(p: Provider, id: []const u8) ?[]const u8 {
    if (!validFor()) return null;
    var kb: [160]u8 = undefined;
    const key = history.keyOf(&kb, p, id) orelse return null;
    return found_map.get(key);
}

/// Forget the results (the panel closed or the query was cleared).
pub fn clear() void {
    typed_len = 0;
    _ = search_gen.fetchAdd(1, .acq_rel);
    clearFound();
    searching = false;
}

// Message counts

/// The message count of a chat when it has been counted (a count of an older version of the chat is
/// still returned until the new one arrives).
pub fn countOf(p: Provider, id: []const u8) ?u32 {
    var kb: [160]u8 = undefined;
    const key = history.keyOf(&kb, p, id) orelse return null;
    return (counts.get(key) orelse return null).n;
}

/// Counts the chats in `targets` that have no count for their `updated` time yet. Main thread, cheap
/// to call on every draw: a chat is asked for once per `updated` value.
pub fn requestCounts(targets: []const Target) void {
    var need: [64]Target = undefined;
    var n: usize = 0;
    var kb: [160]u8 = undefined;
    for (targets) |t| {
        if (n >= need.len or t.path.len == 0) continue;
        const key = history.keyOf(&kb, t.provider, t.id) orelse continue;
        if (asked.get(key)) |up| if (up == t.updated) continue;
        need[n] = t;
        n += 1;
        const owned = gpa.dupe(u8, key) catch continue;
        const gop = asked.getOrPut(gpa, owned) catch {
            gpa.free(owned);
            continue;
        };
        if (gop.found_existing) gpa.free(owned);
        gop.value_ptr.* = t.updated;
    }
    if (n == 0) return;
    const r = Request.make("", need[0..n], 0) orelse return;
    lk.lock();
    var placed = false;
    for (&count_queue) |*slot| if (slot.* == null) {
        slot.* = r;
        placed = true;
        break;
    };
    const spawn = placed and !running;
    if (spawn) running = true;
    lk.unlock();
    if (!placed) {
        // Queue full: forget that these were asked, so a later draw asks again.
        r.free();
        for (need[0..n]) |t| if (history.keyOf(&kb, t.provider, t.id)) |key| {
            _ = asked.remove(key);
        };
        return;
    }
    if (spawn) startWorker();
}

fn runCount(r: *Request, blk: []u8) void {
    var out = std.heap.ArenaAllocator.init(gpa);
    const oa = out.allocator();
    var items: std.ArrayList(CountItem) = .empty;
    var kb: [160]u8 = undefined;
    for (r.targets) |t| {
        var pb: [1200]u8 = undefined;
        const pz = zPath(&pb, t.path) orelse continue;
        var rd = tx.Reader{ .buf = blk, .path = pz, .limit = tx.count_cap };
        var total: u32 = 0;
        while (rd.next()) |chunk| total +|= tx.countBlock(chunk, t.provider);
        const key = history.keyOf(&kb, t.provider, t.id) orelse continue;
        items.append(oa, .{ .key = oa.dupe(u8, key) catch continue, .updated = t.updated, .n = total }) catch break;
    }
    const d = gpa.create(CountDone) catch {
        out.deinit();
        return;
    };
    d.* = .{ .arena = out, .items = items.items };
    u.onMain(d, countDelivered);
}

fn countDelivered(ctx: ?*anyopaque) callconv(.c) void {
    const d: *CountDone = @ptrCast(@alignCast(ctx orelse return));
    defer {
        d.arena.deinit();
        gpa.destroy(d);
    }
    for (d.items) |it| {
        if (counts.getPtr(it.key)) |e| {
            e.* = .{ .updated = it.updated, .n = it.n };
            continue;
        }
        const k = gpa.dupe(u8, it.key) catch continue;
        counts.put(gpa, k, .{ .updated = it.updated, .n = it.n }) catch gpa.free(k);
    }
    if (on_done) |f| f();
}

