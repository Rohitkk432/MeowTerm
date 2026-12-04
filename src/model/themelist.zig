//! The theme picker's logic without any window: the merged theme list, the search filter, the
//! colours of a theme file for its card, and the preview, save and revert state machine
//!. The UI in ui/themes.zig only draws this and applies its answers.
const std = @import("std");

/// The built-in theme every new install starts with (colours in model/builtin_theme.zig).
pub const default_theme = "MeowTerm";

pub const Rgb = struct { r: u8, g: u8, b: u8 };

pub const Theme = struct {
    bg: Rgb = .{ .r = 0x28, .g = 0x2c, .b = 0x34 },
    fg: Rgb = .{ .r = 0xff, .g = 0xff, .b = 0xff },
    /// The 16 ANSI colours; unset entries take the foreground colour.
    ansi: [16]Rgb = @splat(.{ .r = 0xff, .g = 0xff, .b = 0xff }),
};

/// The X11 colour names a theme file may use in place of hex (Ghostty accepts the full X11 list; these
/// are the common ones, which cover the themes people write by hand).
const x11 = [_]struct { name: []const u8, rgb: u24 }{
    .{ .name = "black", .rgb = 0x000000 },     .{ .name = "white", .rgb = 0xffffff },
    .{ .name = "red", .rgb = 0xff0000 },       .{ .name = "green", .rgb = 0x00ff00 },
    .{ .name = "blue", .rgb = 0x0000ff },      .{ .name = "yellow", .rgb = 0xffff00 },
    .{ .name = "cyan", .rgb = 0x00ffff },      .{ .name = "magenta", .rgb = 0xff00ff },
    .{ .name = "gray", .rgb = 0xbebebe },      .{ .name = "grey", .rgb = 0xbebebe },
    .{ .name = "darkgray", .rgb = 0xa9a9a9 },  .{ .name = "darkgrey", .rgb = 0xa9a9a9 },
    .{ .name = "lightgray", .rgb = 0xd3d3d3 }, .{ .name = "lightgrey", .rgb = 0xd3d3d3 },
    .{ .name = "orange", .rgb = 0xffa500 },    .{ .name = "purple", .rgb = 0xa020f0 },
    .{ .name = "pink", .rgb = 0xffc0cb },      .{ .name = "brown", .rgb = 0xa52a2a },
    .{ .name = "navy", .rgb = 0x000080 },      .{ .name = "teal", .rgb = 0x008080 },
    .{ .name = "gold", .rgb = 0xffd700 },      .{ .name = "silver", .rgb = 0xc0c0c0 },
};

/// A colour as a theme file writes it: `#rrggbb`, `rrggbb`, or an X11 name (case and spaces ignored).
pub fn parseColor(s: []const u8) ?Rgb {
    if (parseHex(s)) |c| return c;
    var key: [16]u8 = undefined;
    var n: usize = 0;
    for (s) |ch| {
        if (ch == ' ' or ch == '_' or ch == '-') continue;
        if (n >= key.len) return null;
        key[n] = std.ascii.toLower(ch);
        n += 1;
    }
    for (x11) |e| if (std.mem.eql(u8, e.name, key[0..n])) return .{ .r = @intCast(e.rgb >> 16), .g = @intCast((e.rgb >> 8) & 0xff), .b = @intCast(e.rgb & 0xff) };
    return null;
}

pub fn parseHex(s: []const u8) ?Rgb {
    const h = if (s.len > 0 and s[0] == '#') s[1..] else s;
    if (h.len != 6) return null;
    const v = std.fmt.parseInt(u24, h, 16) catch return null;
    return .{ .r = @intCast(v >> 16), .g = @intCast((v >> 8) & 0xff), .b = @intCast(v & 0xff) };
}

/// Reads `background`, `foreground` and `palette = N=#rrggbb` from a theme file, as the reference design does.
/// shortcut: hex and 22 common X11 names; the rest of the X11 list is ignored for the card preview
/// (the live terminal still honours them through Ghostty). None of the 819 bundled themes uses a name.
pub fn parseTheme(text: []const u8) Theme {
    var t = Theme{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, key, "background")) {
            if (parseColor(val)) |c| t.bg = c;
        } else if (std.mem.eql(u8, key, "foreground")) {
            if (parseColor(val)) |c| {
                t.fg = c;
            }
        } else if (std.mem.eql(u8, key, "palette")) {
            const e2 = std.mem.indexOfScalar(u8, val, '=') orelse continue;
            const n = std.fmt.parseInt(usize, std.mem.trim(u8, val[0..e2], " \t"), 10) catch continue;
            if (n < 16) if (parseColor(std.mem.trim(u8, val[e2 + 1 ..], " \t"))) |c| {
                t.ansi[n] = c;
            };
        }
    }
    return t;
}

fn lessThan(_: void, a: []u8, b: []u8) bool {
    return std.ascii.lessThanIgnoreCase(a, b);
}

/// Names from the user's folder, then the bundled ones, each name once, sorted without regard to
/// case. Dotfiles are skipped. The caller frees every name and the slice.
pub fn merge(gpa: std.mem.Allocator, user: []const []const u8, bundled: []const []const u8) ![][]u8 {
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |n| gpa.free(n);
        out.deinit(gpa);
    }
    for ([_][]const []const u8{ user, bundled }) |group| {
        for (group) |name| {
            if (name.len == 0 or name[0] == '.') continue;
            var dup = false;
            for (out.items) |x| dup = dup or std.mem.eql(u8, x, name);
            if (dup) continue;
            try out.append(gpa, try gpa.dupe(u8, name));
        }
    }
    std.mem.sort([]u8, out.items, {}, lessThan);
    return out.toOwnedSlice(gpa);
}

/// `merge`, with the built-in theme first and each name once (a folder theme of the same name is hidden by it).
pub fn mergeWithBuiltin(gpa: std.mem.Allocator, user: []const []const u8, bundled: []const []const u8) ![][]u8 {
    const rest = try merge(gpa, user, bundled);
    defer gpa.free(rest);
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |n| gpa.free(n);
        out.deinit(gpa);
    }
    try out.append(gpa, try gpa.dupe(u8, default_theme));
    for (rest) |n| {
        if (std.mem.eql(u8, n, default_theme)) gpa.free(n) else try out.append(gpa, n);
    }
    return out.toOwnedSlice(gpa);
}

pub fn matches(name: []const u8, query: []const u8) bool {
    if (query.len == 0) return true;
    if (query.len > name.len) return false;
    var i: usize = 0;
    while (i + query.len <= name.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(name[i .. i + query.len], query)) return true;
    }
    return false;
}

/// Indexes of `names` that match `query`, in order.
pub fn filter(gpa: std.mem.Allocator, names: []const []u8, query: []const u8, out: *std.ArrayList(usize)) !void {
    out.clearRetainingCapacity();
    for (names, 0..) |n, i| if (matches(n, query)) try out.append(gpa, i);
}

/// `theme = light:A,dark:B` (Ghostty's pair; the system appearance picks one).
pub const Pair = struct { light: []const u8, dark: []const u8 };

pub const Slot = enum { light, dark };

/// The two names of a pair value, in either order, or null for a plain name.
pub fn parsePair(v: []const u8) ?Pair {
    var light: ?[]const u8 = null;
    var dark: ?[]const u8 = null;
    var it = std.mem.splitScalar(u8, v, ',');
    while (it.next()) |part| {
        const t = std.mem.trim(u8, part, " \t");
        if (std.mem.startsWith(u8, t, "light:")) light = std.mem.trim(u8, t[6..], " \t") else if (std.mem.startsWith(u8, t, "dark:")) dark = std.mem.trim(u8, t[5..], " \t") else return null;
    }
    const l = light orelse return null;
    const d = dark orelse return null;
    if (l.len == 0 or d.len == 0) return null;
    return .{ .light = l, .dark = d };
}

/// The `theme` value after `name` is chosen for `slot`. The other slot keeps what the current value
/// had for it: its half of a pair, or the single theme that served both, or `name` itself when nothing
/// was set (Ghostty needs both halves). Null when it does not fit in `buf` or a name has a comma.
pub fn withSlot(buf: []u8, current: ?[]const u8, slot: Slot, name: []const u8) ?[]const u8 {
    if (name.len == 0 or std.mem.indexOfAny(u8, name, ",\r\n") != null) return null;
    var other: []const u8 = name;
    if (current) |c| {
        if (parsePair(c)) |p| {
            other = if (slot == .light) p.dark else p.light;
        } else if (c.len > 0) other = c;
    }
    const light = if (slot == .light) name else other;
    const dark = if (slot == .dark) name else other;
    return std.fmt.bufPrint(buf, "light:{s},dark:{s}", .{ light, dark }) catch null;
}

/// What is saved and what is only being previewed. Names live in fixed buffers.
pub const Session = struct {
    saved_buf: [128]u8 = undefined,
    saved_len: ?usize = null,
    prev_buf: [128]u8 = undefined,
    prev_len: ?usize = null,

    /// The saved theme; MeowTerm while none is saved.
    pub fn saved(self: *const Session) ?[]const u8 {
        return if (self.saved_len) |n| self.saved_buf[0..n] else default_theme;
    }

    pub fn previewing(self: *const Session) ?[]const u8 {
        return if (self.prev_len) |n| self.prev_buf[0..n] else null;
    }

    /// The theme the terminals show: the preview, else the saved one, else the built-in default.
    pub fn shown(self: *const Session) ?[]const u8 {
        return self.previewing() orelse self.saved();
    }

    /// Follows the config file (after a reload).
    pub fn setSaved(self: *Session, name: ?[]const u8) void {
        if (name) |n| {
            if (n.len > self.saved_buf.len) return;
            @memcpy(self.saved_buf[0..n.len], n);
            self.saved_len = n.len;
        } else self.saved_len = null;
    }

    /// False when the name is too long to keep.
    pub fn preview(self: *Session, name: []const u8) bool {
        if (name.len == 0 or name.len > self.prev_buf.len) return false;
        @memcpy(self.prev_buf[0..name.len], name);
        self.prev_len = name.len;
        return true;
    }

    /// True when a preview was dropped, so the caller reloads.
    pub fn revert(self: *Session) bool {
        const had = self.prev_len != null;
        self.prev_len = null;
        return had;
    }

    /// The name to write to the config, or null when nothing is previewed. The preview becomes the saved theme.
    pub fn save(self: *Session) ?[]const u8 {
        const n = self.prev_len orelse return null;
        self.saved_len = n;
        @memcpy(self.saved_buf[0..n], self.prev_buf[0..n]);
        self.prev_len = null;
        return self.saved_buf[0..n];
    }

    /// Closing the window without Save is a revert.
    pub fn close(self: *Session) bool {
        return self.revert();
    }
};

test "parse a theme file" {
    const t = parseTheme("palette = 1=#ff5555\npalette = 4=#bd93f9\nbackground = #282a36\nforeground = #f8f8f2\n# c\nbad line\n");
    try std.testing.expectEqual(Rgb{ .r = 0x28, .g = 0x2a, .b = 0x36 }, t.bg);
    try std.testing.expectEqual(Rgb{ .r = 0xf8, .g = 0xf8, .b = 0xf2 }, t.fg);
    try std.testing.expectEqual(Rgb{ .r = 0xff, .g = 0x55, .b = 0x55 }, t.ansi[1]);
    try std.testing.expectEqual(@as(?Rgb, null), parseHex("red"));
    try std.testing.expectEqual(@as(?Rgb, null), parseHex("#12345"));
}

test "merge: each name once, sorted without regard to case, dotfiles skipped" {
    const gpa = std.testing.allocator;
    const got = try merge(gpa, &.{ "Zeta", "Alpha", ".DS_Store" }, &.{ "Alpha", "beta" });
    defer {
        for (got) |n| gpa.free(n);
        gpa.free(got);
    }
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqualStrings("Alpha", got[0]);
    try std.testing.expectEqualStrings("beta", got[1]);
    try std.testing.expectEqualStrings("Zeta", got[2]);
}

test "the built-in theme is listed first, once" {
    const gpa = std.testing.allocator;
    const got = try mergeWithBuiltin(gpa, &.{ "Zeta", "MeowTerm" }, &.{ "Alpha" });
    defer {
        for (got) |n| gpa.free(n);
        gpa.free(got);
    }
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqualStrings("MeowTerm", got[0]);
    try std.testing.expectEqualStrings("Alpha", got[1]);
    try std.testing.expectEqualStrings("Zeta", got[2]);
    // With no folder at all the list still has the built-in theme.
    const none = try mergeWithBuiltin(gpa, &.{}, &.{});
    defer {
        for (none) |n| gpa.free(n);
        gpa.free(none);
    }
    try std.testing.expectEqual(@as(usize, 1), none.len);
}

test "search filter" {
    const gpa = std.testing.allocator;
    const names = try merge(gpa, &.{}, &.{ "Nord", "Nord Light", "Dracula", "Onenord" });
    defer {
        for (names) |n| gpa.free(n);
        gpa.free(names);
    }
    var out: std.ArrayList(usize) = .empty;
    defer out.deinit(gpa);
    try filter(gpa, names, "nord", &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
    try filter(gpa, names, "", &out);
    try std.testing.expectEqual(@as(usize, 4), out.items.len);
    try filter(gpa, names, "zzz", &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}

test "preview, revert, save and close" {
    var s = Session{};
    s.setSaved(null);
    try std.testing.expectEqualStrings("MeowTerm", s.shown().?);
    try std.testing.expect(s.preview("Nord"));
    try std.testing.expectEqualStrings("Nord", s.shown().?);
    try std.testing.expectEqualStrings("MeowTerm", s.saved().?);
    // Revert drops the preview; a second revert has nothing to do.
    try std.testing.expect(s.revert());
    try std.testing.expect(!s.revert());
    try std.testing.expectEqualStrings("MeowTerm", s.shown().?);
    // Save keeps it.
    try std.testing.expect(s.preview("Nord"));
    try std.testing.expectEqualStrings("Nord", s.save().?);
    try std.testing.expectEqualStrings("Nord", s.saved().?);
    try std.testing.expectEqual(@as(?[]const u8, null), s.previewing());
    try std.testing.expectEqual(@as(?[]const u8, null), s.save());
    // Closing the window with a preview goes back to the saved theme.
    try std.testing.expect(s.preview("Dracula+"));
    try std.testing.expectEqualStrings("Dracula+", s.shown().?);
    try std.testing.expect(s.close());
    try std.testing.expectEqualStrings("Nord", s.shown().?);
    // A name that does not fit is refused and changes nothing.
    var long: [200]u8 = @splat('x');
    try std.testing.expect(!s.preview(&long));
    try std.testing.expectEqual(@as(?[]const u8, null), s.previewing());
}

test "theme pairs: parse, and choose one half" {
    const p = parsePair("light:Solarized Light, dark:Dracula").?;
    try std.testing.expectEqualStrings("Solarized Light", p.light);
    try std.testing.expectEqualStrings("Dracula", p.dark);
    try std.testing.expectEqualStrings("A", parsePair("dark:B,light:A").?.light);
    try std.testing.expect(parsePair("Nord") == null);
    try std.testing.expect(parsePair("light:A") == null);
    try std.testing.expect(parsePair("light:A,dark:") == null);
    var b: [128]u8 = undefined;
    // Nothing set: both halves are the chosen theme.
    try std.testing.expectEqualStrings("light:Nord Light,dark:Nord Light", withSlot(&b, null, .light, "Nord Light").?);
    // A single theme keeps serving the other half.
    try std.testing.expectEqualStrings("light:Day,dark:Night", withSlot(&b, "Night", .light, "Day").?);
    try std.testing.expectEqualStrings("light:Day,dark:Moon", withSlot(&b, "light:Day,dark:Night", .dark, "Moon").?);
    // A comma would split the pair; a name that does not fit is refused.
    try std.testing.expect(withSlot(&b, null, .dark, "a,b") == null);
    var small: [8]u8 = undefined;
    try std.testing.expect(withSlot(&small, null, .dark, "Dracula") == null);
}

test "theme colours may be hex or a common X11 name" {
    const t = parseTheme("background = Dark Gray\nforeground = white\npalette = 1 = red\npalette = 2=#00aa00\npalette = 3=nosuchcolour\n");
    try std.testing.expectEqual(Rgb{ .r = 0xa9, .g = 0xa9, .b = 0xa9 }, t.bg);
    try std.testing.expectEqual(Rgb{ .r = 0xff, .g = 0xff, .b = 0xff }, t.fg);
    try std.testing.expectEqual(Rgb{ .r = 0xff, .g = 0, .b = 0 }, t.ansi[1]);
    try std.testing.expectEqual(Rgb{ .r = 0, .g = 0xaa, .b = 0 }, t.ansi[2]);
    // An unknown name leaves the default.
    try std.testing.expectEqual(Rgb{ .r = 0xff, .g = 0xff, .b = 0xff }, t.ansi[3]);
    try std.testing.expectEqual(@as(?Rgb, null), parseColor("not a colour at all, really"));
}
