//! The download manager's model: every file MeowTerm fetches (update DMGs, group icon images) is an
//! item here, with a state, bytes done and total, a smoothed speed, and retry and cancel. Pure Zig:
//! no network, no threads, no AppKit. app/downloader.zig runs the transfers and feeds this model;
//! ui/downloads_ui.zig draws it. All calls come from the main thread.
const std = @import("std");

pub const State = enum {
    queued,
    downloading,
    verifying,
    done,
    failed,
    cancelled,

    pub fn label(self: State) []const u8 {
        return switch (self) {
            .queued => "Queued",
            .downloading => "Downloading",
            .verifying => "Verifying",
            .done => "Done",
            .failed => "Failed",
            .cancelled => "Cancelled",
        };
    }

    /// Counts for the indicator: it shows while any item is in one of these states.
    pub fn isLive(self: State) bool {
        return self == .queued or self == .downloading or self == .verifying;
    }
};

/// Who gets the answer when an item finishes.
pub const Owner = enum { update, group_icon, tailscale };

pub const max_err = 120;

pub const Item = struct {
    id: u32,
    owner: Owner,
    /// Two numbers the owner uses to find its place again (the window and the group, say).
    tag: u64 = 0,
    tag2: u64 = 0,
    name: []u8,
    url: []u8,
    dest: []u8,
    state: State = .queued,
    done: u64 = 0,
    /// 0 while unknown.
    total: u64 = 0,
    /// Bytes per second, smoothed.
    speed: f64 = 0,
    attempts: u32 = 0,
    /// Limits for the transfer.
    max_bytes: u64,
    max_secs: u32,
    allow_http: bool,
    err_buf: [max_err]u8 = undefined,
    err_len: u8 = 0,
    /// For the speed estimate and for dropping finished items from the list.
    last_ms: i64 = 0,
    last_bytes: u64 = 0,
    finished_ms: i64 = 0,

    pub fn err(self: *const Item) []const u8 {
        return self.err_buf[0..self.err_len];
    }

    /// 0 to 1, or null while the total is unknown.
    pub fn fraction(self: *const Item) ?f64 {
        if (self.state == .done) return 1;
        if (self.total == 0) return null;
        return @min(1.0, @as(f64, @floatFromInt(self.done)) / @as(f64, @floatFromInt(self.total)));
    }

    /// Seconds left at the current speed, or null when it cannot be told.
    pub fn etaSecs(self: *const Item) ?u64 {
        if (self.state != .downloading or self.total <= self.done or self.speed < 1) return null;
        return @intFromFloat(@ceil(@as(f64, @floatFromInt(self.total - self.done)) / self.speed));
    }
};

pub const AddOpts = struct {
    owner: Owner,
    name: []const u8,
    url: []const u8,
    dest: []const u8,
    /// The size the owner already knows (an update's asset size); 0 when not.
    expected_total: u64 = 0,
    max_bytes: u64 = 1 << 30,
    max_secs: u32 = 1800,
    allow_http: bool = false,
    tag: u64 = 0,
    tag2: u64 = 0,
};

/// A finished item stays in the list this long so the modal can show "Done".
pub const keep_done_ms: i64 = 8000;
/// Speed smoothing: each sample counts for this share.
const speed_alpha: f64 = 0.3;

pub const Manager = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Item) = .empty,
    next_id: u32 = 1,

    pub fn init(gpa: std.mem.Allocator) Manager {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Manager) void {
        for (self.items.items) |*it| freeItem(self.gpa, it);
        self.items.deinit(self.gpa);
    }

    fn freeItem(gpa: std.mem.Allocator, it: *Item) void {
        gpa.free(it.name);
        gpa.free(it.url);
        gpa.free(it.dest);
    }

    pub fn add(self: *Manager, o: AddOpts) !u32 {
        const name = try self.gpa.dupe(u8, o.name);
        errdefer self.gpa.free(name);
        const url = try self.gpa.dupe(u8, o.url);
        errdefer self.gpa.free(url);
        const dest = try self.gpa.dupe(u8, o.dest);
        errdefer self.gpa.free(dest);
        const id = self.next_id;
        try self.items.append(self.gpa, .{
            .id = id,
            .owner = o.owner,
            .tag = o.tag,
            .tag2 = o.tag2,
            .name = name,
            .url = url,
            .dest = dest,
            .total = o.expected_total,
            .max_bytes = o.max_bytes,
            .max_secs = o.max_secs,
            .allow_http = o.allow_http,
        });
        self.next_id += 1;
        return id;
    }

    pub fn get(self: *Manager, id: u32) ?*Item {
        for (self.items.items) |*it| if (it.id == id) return it;
        return null;
    }

    pub fn count(self: *const Manager, state: State) usize {
        var n: usize = 0;
        for (self.items.items) |it| if (it.state == state) {
            n += 1;
        };
        return n;
    }

    /// Items that occupy a transfer slot.
    pub fn activeCount(self: *const Manager) usize {
        return self.count(.downloading);
    }

    /// Queued, downloading or verifying.
    pub fn liveCount(self: *const Manager) usize {
        var n: usize = 0;
        for (self.items.items) |it| if (it.state.isLive()) {
            n += 1;
        };
        return n;
    }

    pub fn failedCount(self: *const Manager) usize {
        return self.count(.failed);
    }

    /// The indicator shows while this is true.
    pub fn visible(self: *const Manager) bool {
        return self.liveCount() > 0 or self.failedCount() > 0;
    }

    /// The oldest queued item when fewer than `max_active` transfers run; null otherwise.
    pub fn nextToStart(self: *const Manager, max_active: usize) ?u32 {
        if (self.activeCount() >= max_active) return null;
        for (self.items.items) |it| if (it.state == .queued) return it.id;
        return null;
    }

    pub fn start(self: *Manager, id: u32, now_ms: i64) void {
        const it = self.get(id) orelse return;
        if (it.state != .queued) return;
        it.state = .downloading;
        it.done = 0;
        it.speed = 0;
        it.last_ms = now_ms;
        it.last_bytes = 0;
        it.err_len = 0;
    }

    /// A progress sample: `bytes` received so far, `total` from the headers (0 keeps what is known).
    pub fn progress(self: *Manager, id: u32, bytes: u64, total: u64, now_ms: i64) void {
        const it = self.get(id) orelse return;
        if (it.state != .downloading) return;
        if (total > 0) it.total = total;
        it.done = bytes;
        const dt = now_ms - it.last_ms;
        if (dt >= 200) {
            const db: f64 = @floatFromInt(bytes -| it.last_bytes);
            const inst = db * 1000.0 / @as(f64, @floatFromInt(dt));
            it.speed = if (it.speed == 0) inst else speed_alpha * inst + (1 - speed_alpha) * it.speed;
            it.last_ms = now_ms;
            it.last_bytes = bytes;
        }
    }

    /// The transfer ended well: the bytes are on disk. The owner may still verify.
    pub fn transferred(self: *Manager, id: u32) void {
        const it = self.get(id) orelse return;
        if (it.state != .downloading) return;
        it.state = .verifying;
        if (it.total == 0 or it.done > it.total) it.total = it.done;
        it.done = it.total;
        it.speed = 0;
    }

    pub fn finish(self: *Manager, id: u32, now_ms: i64) void {
        const it = self.get(id) orelse return;
        if (it.state == .cancelled or it.state == .failed) return;
        it.state = .done;
        it.speed = 0;
        it.finished_ms = now_ms;
    }

    pub fn fail(self: *Manager, id: u32, msg: []const u8, now_ms: i64) void {
        const it = self.get(id) orelse return;
        if (it.state == .cancelled) return;
        it.state = .failed;
        it.speed = 0;
        it.finished_ms = now_ms;
        const n = @min(msg.len, max_err);
        @memcpy(it.err_buf[0..n], msg[0..n]);
        it.err_len = @intCast(n);
    }

    /// Cancel a queued or running item. Returns true when a running transfer must be stopped.
    pub fn cancel(self: *Manager, id: u32, now_ms: i64) bool {
        const it = self.get(id) orelse return false;
        switch (it.state) {
            .queued, .verifying => {
                it.state = .cancelled;
                it.finished_ms = now_ms;
                return false;
            },
            .downloading => {
                it.state = .cancelled;
                it.speed = 0;
                it.finished_ms = now_ms;
                return true;
            },
            else => return false,
        }
    }

    /// Put a failed or cancelled item back in the queue. False for any other state.
    pub fn retry(self: *Manager, id: u32) bool {
        const it = self.get(id) orelse return false;
        if (it.state != .failed and it.state != .cancelled) return false;
        it.state = .queued;
        it.attempts += 1;
        it.done = 0;
        it.speed = 0;
        it.err_len = 0;
        return true;
    }

    /// Drops finished and cancelled items that have been shown long enough. Failed items stay until retried or dismissed.
    pub fn prune(self: *Manager, now_ms: i64) void {
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = &self.items.items[i];
            const gone = (it.state == .done or it.state == .cancelled) and now_ms - it.finished_ms >= keep_done_ms;
            if (gone) {
                freeItem(self.gpa, it);
                _ = self.items.orderedRemove(i);
            } else i += 1;
        }
    }

    /// Removes one item that is not live (the modal's dismiss for a failed item).
    pub fn dismiss(self: *Manager, id: u32) void {
        for (self.items.items, 0..) |*it, i| if (it.id == id) {
            if (it.state.isLive()) return;
            freeItem(self.gpa, it);
            _ = self.items.orderedRemove(i);
            return;
        };
    }

    /// Overall progress of the live items, 0 to 1; null when no live item has a known total.
    pub fn overall(self: *const Manager) ?f64 {
        var done: f64 = 0;
        var total: f64 = 0;
        for (self.items.items) |it| {
            if (!it.state.isLive() or it.total == 0) continue;
            done += @floatFromInt(@min(it.done, it.total));
            total += @floatFromInt(it.total);
        }
        return if (total > 0) done / total else null;
    }
};

// Text for the lists

/// `12.3 MB`, `640 KB`, `0 B`: decimal units like Finder.
pub fn fmtBytes(buf: []u8, n: u64) []const u8 {
    const f: f64 = @floatFromInt(n);
    if (n < 1000) return std.fmt.bufPrint(buf, "{d} B", .{n}) catch "";
    if (n < 1_000_000) return std.fmt.bufPrint(buf, "{d:.0} KB", .{f / 1000.0}) catch "";
    if (n < 1_000_000_000) return std.fmt.bufPrint(buf, "{d:.1} MB", .{f / 1_000_000.0}) catch "";
    return std.fmt.bufPrint(buf, "{d:.2} GB", .{f / 1_000_000_000.0}) catch "";
}

pub fn fmtSpeed(buf: []u8, bytes_per_s: f64) []const u8 {
    var b: [24]u8 = undefined;
    const s = fmtBytes(&b, @intFromFloat(@max(0, bytes_per_s)));
    return std.fmt.bufPrint(buf, "{s}/s", .{s}) catch "";
}

pub fn fmtEta(buf: []u8, secs: u64) []const u8 {
    if (secs < 60) return std.fmt.bufPrint(buf, "{d} s left", .{secs}) catch "";
    if (secs < 3600) return std.fmt.bufPrint(buf, "{d} min left", .{(secs + 59) / 60}) catch "";
    return std.fmt.bufPrint(buf, "{d} h left", .{(secs + 3599) / 3600}) catch "";
}

/// The second line of a row: "4.2 of 14.6 MB · 2.1 MB/s · 5 s left", "Queued", the error of a failed item.
pub fn detail(buf: []u8, it: *const Item) []const u8 {
    var a: [24]u8 = undefined;
    var b: [24]u8 = undefined;
    var c: [24]u8 = undefined;
    switch (it.state) {
        .queued => return std.fmt.bufPrint(buf, "Waiting to start", .{}) catch "",
        .downloading => {
            if (it.total > 0) {
                const s = if (it.speed >= 1) fmtSpeed(&c, it.speed) else "";
                var eb: [24]u8 = undefined;
                const eta = if (it.etaSecs()) |e| fmtEta(&eb, e) else "";
                return std.fmt.bufPrint(buf, "{s} of {s}{s}{s}{s}{s}", .{ fmtBytes(&a, it.done), fmtBytes(&b, it.total), if (s.len > 0) " \u{00B7} " else "", s, if (eta.len > 0) " \u{00B7} " else "", eta }) catch "";
            }
            return std.fmt.bufPrint(buf, "{s}", .{fmtBytes(&a, it.done)}) catch "";
        },
        .verifying => return std.fmt.bufPrint(buf, "Checking the download", .{}) catch "",
        .done => return std.fmt.bufPrint(buf, "{s}", .{fmtBytes(&a, it.total)}) catch "",
        .failed => return std.fmt.bufPrint(buf, "{s}", .{if (it.err_len > 0) it.err() else "The download failed"}) catch "",
        .cancelled => return std.fmt.bufPrint(buf, "Cancelled", .{}) catch "",
    }
}

fn testItem(m: *Manager, name: []const u8) !u32 {
    return m.add(.{ .owner = .update, .name = name, .url = "https://x/y", .dest = "/d/y" });
}

test "items queue, start in order and respect the slot limit" {
    var m = Manager.init(std.testing.allocator);
    defer m.deinit();
    const a = try testItem(&m, "a");
    const b = try testItem(&m, "b");
    const c = try testItem(&m, "c");
    try std.testing.expectEqual(a, m.nextToStart(2).?);
    m.start(a, 0);
    try std.testing.expectEqual(b, m.nextToStart(2).?);
    m.start(b, 0);
    try std.testing.expect(m.nextToStart(2) == null);
    try std.testing.expectEqual(@as(usize, 3), m.liveCount());
    m.transferred(a);
    m.finish(a, 10);
    try std.testing.expectEqual(c, m.nextToStart(2).?);
}

test "progress gives bytes, a smoothed speed and an estimate" {
    var m = Manager.init(std.testing.allocator);
    defer m.deinit();
    const a = try testItem(&m, "a");
    m.start(a, 1000);
    m.progress(a, 1_000_000, 10_000_000, 2000);
    const it = m.get(a).?;
    try std.testing.expectEqual(@as(u64, 10_000_000), it.total);
    try std.testing.expect(@abs(it.speed - 1_000_000) < 1);
    try std.testing.expectEqual(@as(u64, 9), it.etaSecs().?);
    try std.testing.expect(@abs(it.fraction().? - 0.1) < 1e-9);
    // A second sample moves the speed part of the way.
    m.progress(a, 3_000_000, 0, 3000);
    try std.testing.expect(it.speed > 1_000_000 and it.speed < 2_000_000);
    // A sample too soon after the last one changes bytes only.
    const s = it.speed;
    m.progress(a, 3_100_000, 0, 3050);
    try std.testing.expectEqual(s, it.speed);
    try std.testing.expectEqual(@as(u64, 3_100_000), it.done);
}

test "failure keeps the message, retry requeues, cancel is final until retried" {
    var m = Manager.init(std.testing.allocator);
    defer m.deinit();
    const a = try testItem(&m, "a");
    m.start(a, 0);
    m.fail(a, "No connection", 5);
    try std.testing.expect(m.visible());
    try std.testing.expectEqualStrings("No connection", m.get(a).?.err());
    try std.testing.expect(!m.retry(999));
    try std.testing.expect(m.retry(a));
    try std.testing.expectEqual(State.queued, m.get(a).?.state);
    try std.testing.expectEqual(@as(u32, 1), m.get(a).?.attempts);
    m.start(a, 10);
    // Cancelling a running item asks the engine to stop it; a later "failed" from the dying transfer is ignored.
    try std.testing.expect(m.cancel(a, 20));
    m.fail(a, "killed", 21);
    try std.testing.expectEqual(State.cancelled, m.get(a).?.state);
    try std.testing.expect(!m.visible());
    try std.testing.expect(m.retry(a));
    try std.testing.expect(!m.cancel(a, 30));
    try std.testing.expectEqual(State.cancelled, m.get(a).?.state);
}

test "the indicator shows only for live or failed items, and finished ones are pruned" {
    var m = Manager.init(std.testing.allocator);
    defer m.deinit();
    try std.testing.expect(!m.visible());
    const a = try testItem(&m, "a");
    const b = try testItem(&m, "b");
    try std.testing.expect(m.visible());
    m.start(a, 0);
    m.transferred(a);
    try std.testing.expectEqual(State.verifying, m.get(a).?.state);
    m.finish(a, 100);
    m.start(b, 0);
    m.fail(b, "x", 100);
    try std.testing.expect(m.visible()); // b failed
    m.prune(100 + keep_done_ms - 1);
    try std.testing.expectEqual(@as(usize, 2), m.items.items.len);
    m.prune(100 + keep_done_ms);
    try std.testing.expectEqual(@as(usize, 1), m.items.items.len);
    try std.testing.expect(m.visible());
    m.dismiss(b);
    try std.testing.expect(!m.visible());
    try std.testing.expectEqual(@as(usize, 0), m.items.items.len);
}

test "overall progress sums the live items with a known total" {
    var m = Manager.init(std.testing.allocator);
    defer m.deinit();
    try std.testing.expect(m.overall() == null);
    const a = try m.add(.{ .owner = .update, .name = "a", .url = "u", .dest = "d", .expected_total = 100 });
    const b = try m.add(.{ .owner = .update, .name = "b", .url = "u", .dest = "d", .expected_total = 300 });
    m.start(a, 0);
    m.start(b, 0);
    m.progress(a, 50, 0, 1000);
    m.progress(b, 150, 0, 1000);
    try std.testing.expect(@abs(m.overall().? - 0.5) < 1e-9);
}

test "byte, speed and detail text" {
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("512 B", fmtBytes(&b, 512));
    try std.testing.expectEqualStrings("640 KB", fmtBytes(&b, 640_000));
    try std.testing.expectEqualStrings("14.6 MB", fmtBytes(&b, 14_600_000));
    try std.testing.expectEqualStrings("2.1 MB/s", fmtSpeed(&b, 2_100_000));
    try std.testing.expectEqualStrings("5 s left", fmtEta(&b, 5));
    try std.testing.expectEqualStrings("2 min left", fmtEta(&b, 61));
    var m = Manager.init(std.testing.allocator);
    defer m.deinit();
    const a = try m.add(.{ .owner = .update, .name = "a", .url = "u", .dest = "d", .expected_total = 14_600_000 });
    try std.testing.expectEqualStrings("Waiting to start", detail(&b, m.get(a).?));
    m.start(a, 0);
    m.progress(a, 4_200_000, 0, 2000);
    try std.testing.expectEqualStrings("4.2 MB of 14.6 MB \u{00B7} 2.1 MB/s \u{00B7} 5 s left", detail(&b, m.get(a).?));
}
