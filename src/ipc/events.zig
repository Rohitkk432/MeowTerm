//! The event stream behind `meow events`: JSON lines pushed to every subscriber. Pure Zig apart
//! from the socket writes in `Bus`, which the tests drive through a socket pair.
//!
//! Subscribers are only touched from the main thread (the app's handler adds them there, and every
//! event is raised there), so the list needs no lock. A subscriber that is gone or too slow to take
//! a line is dropped; a producer never waits.
const std = @import("std");
const ws = @import("../model/workspace.zig");
const proto = @import("protocol.zig");
const sys = @import("sys.zig");
const Out = proto.Out;

pub const max_subscribers = 32;

/// One subscriber: its socket and, when it asked for some events only, their names (`a,b`).
pub const Sub = struct {
    fd: c_int,
    filter: [64]u8 = undefined,
    filter_len: u8 = 0,

    pub fn wants(self: *const Sub, name: []const u8) bool {
        if (self.filter_len == 0) return true;
        var it = std.mem.splitScalar(u8, self.filter[0..self.filter_len], ',');
        while (it.next()) |f| if (std.mem.eql(u8, std.mem.trim(u8, f, " "), name)) return true;
        return false;
    }
};

/// The `event` name of an event line (`{"event":"bell",...}`), or "".
pub fn eventName(line: []const u8) []const u8 {
    const key = "\"event\":\"";
    const at = std.mem.indexOf(u8, line, key) orelse return "";
    const rest = line[at + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return "";
    return rest[0..end];
}

pub const Bus = struct {
    gpa: std.mem.Allocator,
    subs: std.ArrayList(Sub) = .empty,

    pub fn init(gpa: std.mem.Allocator) Bus {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Bus) void {
        for (self.subs.items) |s| _ = sys.close(s.fd);
        self.subs.deinit(self.gpa);
    }

    /// Takes over `fd`. False (and `fd` stays the caller's) when the list is full.
    pub fn add(self: *Bus, fd: c_int) bool {
        return self.addFiltered(fd, "");
    }

    /// Like `add`, and only events named in `filter` (comma separated) are sent. A filter that is
    /// too long is refused, so a subscriber never gets more than it asked for.
    pub fn addFiltered(self: *Bus, fd: c_int, filter: []const u8) bool {
        if (self.subs.items.len >= max_subscribers) return false;
        var sub = Sub{ .fd = fd };
        if (filter.len > sub.filter.len) return false;
        @memcpy(sub.filter[0..filter.len], filter);
        sub.filter_len = @intCast(filter.len);
        sys.setNonBlocking(fd);
        sys.noSigPipe(fd);
        self.subs.append(self.gpa, sub) catch return false;
        return true;
    }

    pub fn count(self: *const Bus) usize {
        return self.subs.items.len;
    }

    /// Sends one event line (without its newline) to every subscriber.
    pub fn emit(self: *Bus, line: []const u8) void {
        if (self.subs.items.len == 0) return;
        const name = eventName(line);
        var buf = self.gpa.alloc(u8, line.len + 1) catch return;
        defer self.gpa.free(buf);
        @memcpy(buf[0..line.len], line);
        buf[line.len] = '\n';
        var i: usize = 0;
        while (i < self.subs.items.len) {
            const fd = self.subs.items[i].fd;
            if (!self.subs.items[i].wants(name)) {
                i += 1;
                continue;
            }
            const n = sys.send(fd, buf.ptr, buf.len, sys.MSG_DONTWAIT);
            if (n == @as(isize, @intCast(buf.len))) {
                i += 1;
                continue;
            }
            // Gone (EPIPE), full (EAGAIN, a reader that does not read) or cut mid-line: drop it.
            _ = sys.close(fd);
            _ = self.subs.swapRemove(i);
        }
    }
};

// Encoders. Every event has "event", and "window" when one is known.

pub fn tabEvent(o: *Out, name: []const u8, win: u64, tab: u64, title: ?[]const u8) !void {
    o.reset();
    try o.raw("{\"event\":");
    try o.str(name);
    try o.key("window");
    try o.int(win);
    try o.key("tab");
    try o.int(tab);
    if (title) |t| {
        try o.key("title");
        try o.str(t);
    }
    try o.raw("}");
}

pub fn paneEvent(o: *Out, name: []const u8, win: u64, tab: u64, pane: u64) !void {
    o.reset();
    try o.raw("{\"event\":");
    try o.str(name);
    try o.key("window");
    try o.int(win);
    try o.key("tab");
    try o.int(tab);
    try o.key("pane");
    try o.int(pane);
}

pub fn bell(o: *Out, win: u64, tab: u64, pane: u64) !void {
    try paneEvent(o, "bell", win, tab, pane);
    try o.raw("}");
}

pub fn commandFinished(o: *Out, win: u64, tab: u64, pane: u64, exit_code: i64, duration_ns: u64) !void {
    try paneEvent(o, "command_finished", win, tab, pane);
    try o.key("exit_code");
    try o.int(exit_code);
    try o.key("duration_ns");
    try o.int(duration_ns);
    try o.raw("}");
}

pub fn notification(o: *Out, win: u64, tab: u64, pane: u64) !void {
    try paneEvent(o, "notification", win, tab, pane);
    try o.raw("}");
}

/// What the tab list looked like at the last look, per window. `update` compares it with the model
/// and raises tab_created, tab_closed, tab_focused and tab_title (a tab whose shown title changed).
pub const Tracker = struct {
    gpa: std.mem.Allocator,
    wins: std.AutoHashMapUnmanaged(u64, WinState) = .empty,

    const TabState = struct { id: u64, title: []u8 };
    const WinState = struct { tabs: std.ArrayList(TabState) = .empty, active: u64 = 0 };

    pub fn init(gpa: std.mem.Allocator) Tracker {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Tracker) void {
        var it = self.wins.valueIterator();
        while (it.next()) |w| self.free(w);
        self.wins.deinit(self.gpa);
    }

    fn free(self: *Tracker, w: *WinState) void {
        for (w.tabs.items) |t| self.gpa.free(t.title);
        w.tabs.deinit(self.gpa);
    }

    fn find(w: *const WinState, id: u64) ?*TabState {
        for (w.tabs.items) |*t| if (t.id == id) return t;
        return null;
    }

    /// `sink.emit(line)` receives each event. The first call for a window raises tab_created for
    /// its tabs, which is how a window that was just opened announces itself.
    pub fn update(self: *Tracker, uid: u64, model: *const ws.Window, sink: anytype) void {
        const gop = self.wins.getOrPut(self.gpa, uid) catch return;
        if (!gop.found_existing) gop.value_ptr.* = .{};
        const prev = gop.value_ptr;
        var fresh: WinState = .{ .active = model.active };
        var o = Out.init(self.gpa);
        defer o.deinit();
        var n: usize = 0;
        while (model.tabAtFlat(n)) |id| : (n += 1) {
            const title = self.gpa.dupe(u8, model.displayTitle(id)) catch continue;
            fresh.tabs.append(self.gpa, .{ .id = id, .title = title }) catch {
                self.gpa.free(title);
                continue;
            };
            if (find(prev, id)) |old| {
                if (!std.mem.eql(u8, old.title, title)) {
                    tabEvent(&o, "tab_title", uid, id, title) catch continue;
                    sink.emit(o.bytes());
                }
            } else {
                tabEvent(&o, "tab_created", uid, id, title) catch continue;
                sink.emit(o.bytes());
            }
        }
        for (prev.tabs.items) |old| if (find(&fresh, old.id) == null) {
            tabEvent(&o, "tab_closed", uid, old.id, null) catch continue;
            sink.emit(o.bytes());
        };
        if (fresh.active != prev.active and fresh.active != 0) {
            tabEvent(&o, "tab_focused", uid, fresh.active, null) catch {};
            sink.emit(o.bytes());
        }
        self.free(prev);
        prev.* = fresh;
    }

    /// The window is gone: its tabs close.
    pub fn forget(self: *Tracker, uid: u64, sink: anytype) void {
        var kv = self.wins.fetchRemove(uid) orelse return;
        var o = Out.init(self.gpa);
        defer o.deinit();
        for (kv.value.tabs.items) |t| {
            tabEvent(&o, "tab_closed", uid, t.id, null) catch continue;
            sink.emit(o.bytes());
        }
        self.free(&kv.value);
    }
};

// Tests

const Collect = struct {
    lines: std.ArrayList([]u8) = .empty,

    fn emit(self: *Collect, line: []const u8) void {
        self.lines.append(std.testing.allocator, std.testing.allocator.dupe(u8, line) catch return) catch {};
    }

    fn clear(self: *Collect) void {
        for (self.lines.items) |l| std.testing.allocator.free(l);
        self.lines.clearRetainingCapacity();
    }

    fn deinit(self: *Collect) void {
        self.clear();
        self.lines.deinit(std.testing.allocator);
    }
};

test "tracker raises created, title, focused and closed once each" {
    var w = ws.Window.init(std.testing.allocator);
    defer w.deinit();
    var tr = Tracker.init(std.testing.allocator);
    defer tr.deinit();
    var c = Collect{};
    defer c.deinit();
    const a = try w.newTab(.{});
    tr.update(1, &w, &c);
    try std.testing.expectEqual(@as(usize, 2), c.lines.items.len); // created, and focused because the window had no active tab before
    try std.testing.expect(std.mem.indexOf(u8, c.lines.items[0], "\"event\":\"tab_created\"") != null);
    c.clear();
    tr.update(1, &w, &c);
    try std.testing.expectEqual(@as(usize, 0), c.lines.items.len);
    const b = try w.newTab(.{ .focus = false });
    tr.update(1, &w, &c);
    try std.testing.expectEqual(@as(usize, 1), c.lines.items.len);
    c.clear();
    w.select(b.tab);
    tr.update(1, &w, &c);
    try std.testing.expectEqual(@as(usize, 1), c.lines.items.len);
    try std.testing.expect(std.mem.indexOf(u8, c.lines.items[0], "tab_focused") != null);
    c.clear();
    try w.setUserTitle(a.tab, "build");
    tr.update(1, &w, &c);
    try std.testing.expectEqual(@as(usize, 1), c.lines.items.len);
    try std.testing.expect(std.mem.indexOf(u8, c.lines.items[0], "\"title\":\"build\"") != null);
    c.clear();
    _ = try w.closeTab(a.tab, false);
    tr.update(1, &w, &c);
    try std.testing.expectEqual(@as(usize, 1), c.lines.items.len);
    try std.testing.expect(std.mem.indexOf(u8, c.lines.items[0], "tab_closed") != null);
    c.clear();
    tr.forget(1, &c);
    try std.testing.expectEqual(@as(usize, 1), c.lines.items.len);
}

test "event lines are valid JSON" {
    var o = Out.init(std.testing.allocator);
    defer o.deinit();
    try commandFinished(&o, 1, 7, 8, 0, 2_000_000_000);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const E = struct { event: []const u8, tab: u64, pane: u64, exit_code: i64, duration_ns: u64 };
    const e = try std.json.parseFromSliceLeaky(E, arena.allocator(), o.bytes(), .{ .ignore_unknown_fields = true });
    try std.testing.expectEqualStrings("command_finished", e.event);
    try std.testing.expectEqual(@as(u64, 7), e.tab);
    try std.testing.expectEqual(@as(i64, 0), e.exit_code);
    try bell(&o, 1, 7, 8);
    const b = try std.json.parseFromSliceLeaky(struct { event: []const u8 }, arena.allocator(), o.bytes(), .{ .ignore_unknown_fields = true });
    try std.testing.expectEqualStrings("bell", b.event);
}

test "bus fans one line out to every subscriber and drops a closed one" {
    var bus = Bus.init(std.testing.allocator);
    defer bus.deinit();
    var p1: [2]c_int = undefined;
    var p2: [2]c_int = undefined;
    try std.testing.expectEqual(@as(c_int, 0), sys.socketpair(sys.AF_UNIX, sys.SOCK_STREAM, 0, &p1));
    try std.testing.expectEqual(@as(c_int, 0), sys.socketpair(sys.AF_UNIX, sys.SOCK_STREAM, 0, &p2));
    defer _ = sys.close(p1[1]);
    try std.testing.expect(bus.add(p1[0]));
    try std.testing.expect(bus.add(p2[0]));
    bus.emit("{\"event\":\"bell\"}");
    var buf: [64]u8 = undefined;
    const n = sys.read(p1[1], &buf, buf.len);
    try std.testing.expectEqualStrings("{\"event\":\"bell\"}\n", buf[0..@intCast(n)]);
    const m = sys.read(p2[1], &buf, buf.len);
    try std.testing.expectEqualStrings("{\"event\":\"bell\"}\n", buf[0..@intCast(m)]);
    // The second subscriber goes away; the next event reaches only the first.
    _ = sys.close(p2[1]);
    bus.emit("one");
    bus.emit("two");
    try std.testing.expectEqual(@as(usize, 1), bus.count());
    const k = sys.read(p1[1], &buf, buf.len);
    try std.testing.expectEqualStrings("one\ntwo\n", buf[0..@intCast(k)]);
}

test "bus drops a subscriber that never reads" {
    var bus = Bus.init(std.testing.allocator);
    defer bus.deinit();
    var p: [2]c_int = undefined;
    try std.testing.expectEqual(@as(c_int, 0), sys.socketpair(sys.AF_UNIX, sys.SOCK_STREAM, 0, &p));
    defer _ = sys.close(p[1]);
    try std.testing.expect(bus.add(p[0]));
    const big: [4096]u8 = @splat('x');
    var i: usize = 0;
    while (i < 4000 and bus.count() == 1) : (i += 1) bus.emit(&big);
    try std.testing.expectEqual(@as(usize, 0), bus.count());
}

test "a subscriber with a filter gets only those events" {
    var bus = Bus.init(std.testing.allocator);
    defer bus.deinit();
    var all: [2]c_int = undefined;
    var some: [2]c_int = undefined;
    try std.testing.expectEqual(@as(c_int, 0), sys.socketpair(sys.AF_UNIX, sys.SOCK_STREAM, 0, &all));
    try std.testing.expectEqual(@as(c_int, 0), sys.socketpair(sys.AF_UNIX, sys.SOCK_STREAM, 0, &some));
    defer {
        _ = sys.close(all[1]);
        _ = sys.close(some[1]);
    }
    try std.testing.expect(bus.add(all[0]));
    try std.testing.expect(bus.addFiltered(some[0], "bell, tab_closed"));
    bus.emit("{\"event\":\"tab_created\",\"tab\":1}");
    bus.emit("{\"event\":\"bell\",\"tab\":1}");
    var b: [200]u8 = undefined;
    const n_all = sys.read(all[1], &b, b.len);
    try std.testing.expect(std.mem.indexOf(u8, b[0..@intCast(n_all)], "tab_created") != null);
    const n_some = sys.read(some[1], &b, b.len);
    try std.testing.expect(std.mem.indexOf(u8, b[0..@intCast(n_some)], "tab_created") == null);
    try std.testing.expect(std.mem.indexOf(u8, b[0..@intCast(n_some)], "bell") != null);
    try std.testing.expectEqualStrings("bell", eventName("{\"event\":\"bell\",\"x\":1}"));
    try std.testing.expectEqualStrings("", eventName("nonsense"));
    var long: [70]u8 = @splat('a');
    var p3: [2]c_int = undefined;
    try std.testing.expectEqual(@as(c_int, 0), sys.socketpair(sys.AF_UNIX, sys.SOCK_STREAM, 0, &p3));
    defer {
        _ = sys.close(p3[0]);
        _ = sys.close(p3[1]);
    }
    try std.testing.expect(!bus.addFiltered(p3[0], &long));
}
