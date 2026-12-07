//! Custom colour themes made in Settings > Appearance. A theme is a Ghostty theme file in MeowTerm's own folder
//! (`~/.config/meowterm/themes/<name>`, so it survives updates and is read by path): `background`, `foreground`,
//! `cursor-color`, `selection-background`, `selection-foreground` and `palette = N=#rrggbb`, plus two comment lines
//! only MeowTerm reads (`# meowterm-accent`, `# meowterm-sidebar`). A theme supplies colours only; shapes,
//! spacing and type stay fixed (ui/look.zig). Pure: the builder window is ui/themes.zig, files are written there.
const std = @import("std");
const tl = @import("themelist.zig");

pub const Rgb = tl.Rgb;

pub const marker = "# meowterm-custom";
pub const max_name = 40;

/// The colour roles of a theme, in the order the builder lists them.
pub const Role = enum(u8) {
    background,
    text,
    cursor,
    selection,
    accent,
    sidebar,
    ansi0,
    ansi1,
    ansi2,
    ansi3,
    ansi4,
    ansi5,
    ansi6,
    ansi7,
    ansi8,
    ansi9,
    ansi10,
    ansi11,
    ansi12,
    ansi13,
    ansi14,
    ansi15,
};

pub const role_count = std.enums.values(Role).len;

const ansi_names = [16][]const u8{
    "Black",      "Red",          "Green",      "Yellow",      "Blue",      "Magenta",      "Cyan",      "White",
    "Bright black", "Bright red", "Bright green", "Bright yellow", "Bright blue", "Bright magenta", "Bright cyan", "Bright white",
};

pub fn roleLabel(r: Role) []const u8 {
    const i = @intFromEnum(r);
    return switch (r) {
        .background => "Background",
        .text => "Text",
        .cursor => "Cursor",
        .selection => "Selection",
        .accent => "Accent",
        .sidebar => "Sidebar",
        else => ansi_names[i - 6],
    };
}

/// Where a role is used, for the hover text of its swatch.
pub fn roleNote(r: Role) []const u8 {
    return switch (r) {
        .background => "Terminal and window background",
        .text => "Terminal text and the app's text",
        .cursor => "The terminal cursor",
        .selection => "Selected text in the terminal",
        .accent => "Highlights, switches and the focus ring",
        .sidebar => "The tab sidebar's background",
        else => "A terminal colour (ANSI)",
    };
}

pub const Draft = struct {
    colors: [role_count]Rgb = @splat(.{ .r = 0, .g = 0, .b = 0 }),

    pub fn get(self: *const Draft, r: Role) Rgb {
        return self.colors[@intFromEnum(r)];
    }

    pub fn set(self: *Draft, r: Role, c: Rgb) void {
        self.colors[@intFromEnum(r)] = c;
    }
};

pub fn mix(a: Rgb, b: Rgb, t: f64) Rgb {
    const f = std.math.clamp(t, 0.0, 1.0);
    return .{
        .r = @intFromFloat(@round(@as(f64, @floatFromInt(a.r)) * (1 - f) + @as(f64, @floatFromInt(b.r)) * f)),
        .g = @intFromFloat(@round(@as(f64, @floatFromInt(a.g)) * (1 - f) + @as(f64, @floatFromInt(b.g)) * f)),
        .b = @intFromFloat(@round(@as(f64, @floatFromInt(a.b)) * (1 - f) + @as(f64, @floatFromInt(b.b)) * f)),
    };
}

/// A name that is safe as a file name and a `theme =` value: letters, digits, space, `-`, `_`, `.` and not
/// starting with a dot (a leading dot hides the live-preview file), at most `max_name` bytes, no `,` or `:`
/// (a light/dark pair uses them).
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name or name[0] == '.' or name[0] == ' ' or name[name.len - 1] == ' ') return false;
    for (name) |ch| {
        if (!(std.ascii.isAlphanumeric(ch) or ch == ' ' or ch == '-' or ch == '_' or ch == '.')) return false;
    }
    return true;
}

/// "#rrggbb" or "rrggbb" with optional spaces; null when it is not six hex digits.
pub fn parseHexInput(s: []const u8) ?Rgb {
    return tl.parseHex(std.mem.trim(u8, s, " \t\r\n"));
}

pub fn hexOf(c: Rgb) [7]u8 {
    var o: [7]u8 = undefined;
    _ = std.fmt.bufPrint(&o, "#{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b }) catch unreachable;
    return o;
}

/// The theme file for `d`.
pub fn fileText(buf: []u8, d: *const Draft) ?[]const u8 {
    var w = std.Io.Writer.fixed(buf);
    print(&w, d) catch return null;
    return w.buffered();
}

fn print(w: *std.Io.Writer, d: *const Draft) !void {
    try w.print("{s}\n# meowterm-accent = {s}\n# meowterm-sidebar = {s}\n", .{ marker, hexOf(d.get(.accent)), hexOf(d.get(.sidebar)) });
    try w.print("background = {s}\nforeground = {s}\ncursor-color = {s}\nselection-background = {s}\nselection-foreground = {s}\n", .{
        hexOf(d.get(.background)), hexOf(d.get(.text)), hexOf(d.get(.cursor)), hexOf(d.get(.selection)), hexOf(d.get(.text)),
    });
    for (0..16) |i| try w.print("palette = {d}={s}\n", .{ i, hexOf(d.colors[6 + i]) });
}

pub fn isCustomText(text: []const u8) bool {
    return std.mem.startsWith(u8, std.mem.trimStart(u8, text, " \t\r\n"), marker);
}

/// What a theme file says beyond `tl.Theme`: the colours MeowTerm's chrome and the terminal cursor and selection use.
pub const Extras = struct { accent: ?Rgb = null, sidebar: ?Rgb = null, cursor: ?Rgb = null, selection: ?Rgb = null };

pub fn parseExtras(text: []const u8) Extras {
    var out = Extras{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        if (line[0] == '#') {
            const body = std.mem.trim(u8, line[1..], " \t");
            const eq = std.mem.indexOfScalar(u8, body, '=') orelse continue;
            const key = std.mem.trim(u8, body[0..eq], " \t");
            const val = std.mem.trim(u8, body[eq + 1 ..], " \t");
            if (std.mem.eql(u8, key, "meowterm-accent")) out.accent = tl.parseColor(val);
            if (std.mem.eql(u8, key, "meowterm-sidebar")) out.sidebar = tl.parseColor(val);
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, key, "cursor-color")) out.cursor = tl.parseColor(val);
        if (std.mem.eql(u8, key, "selection-background")) out.selection = tl.parseColor(val);
    }
    return out;
}

/// A draft from a theme's colours. `accent` is the colour the chrome derives from it (the UI computes it); cursor,
/// selection and sidebar fall back to the text colour, a blend of ground and text, and the ground.
pub fn draftOf(t: tl.Theme, extras: Extras, accent: Rgb) Draft {
    var d = Draft{};
    d.set(.background, t.bg);
    d.set(.text, t.fg);
    d.set(.cursor, extras.cursor orelse t.fg);
    d.set(.selection, extras.selection orelse mix(t.bg, t.fg, 0.25));
    d.set(.accent, extras.accent orelse accent);
    d.set(.sidebar, extras.sidebar orelse t.bg);
    for (t.ansi, 0..) |c, i| d.colors[6 + i] = c;
    return d;
}

/// The theme colours of a draft, as the picker's cards draw them.
pub fn themeOf(d: *const Draft) tl.Theme {
    var t = tl.Theme{ .bg = d.get(.background), .fg = d.get(.text) };
    for (&t.ansi, 0..) |*c, i| c.* = d.colors[6 + i];
    return t;
}

/// `Name copy`, `Name copy 2`, ... : the first name that `taken` does not know. Null when none fits.
pub fn copyName(buf: []u8, base: []const u8, ctx: anytype, comptime taken: fn (@TypeOf(ctx), []const u8) bool) ?[]const u8 {
    var n: usize = 1;
    while (n < 100) : (n += 1) {
        const s = (if (n == 1) std.fmt.bufPrint(buf, "{s} copy", .{base}) else std.fmt.bufPrint(buf, "{s} copy {d}", .{ base, n })) catch return null;
        if (!validName(s)) return null;
        if (!taken(ctx, s)) return s;
    }
    return null;
}

test "names: file-safe, no dot start, no pair separators" {
    try std.testing.expect(validName("Night Owl 2"));
    try std.testing.expect(validName("a-b_c.d"));
    try std.testing.expect(!validName(""));
    try std.testing.expect(!validName(".preview"));
    try std.testing.expect(!validName("a/b"));
    try std.testing.expect(!validName("a,b"));
    try std.testing.expect(!validName("light:dark"));
    try std.testing.expect(!validName(" lead"));
    try std.testing.expect(!validName(&@as([41]u8, @splat('x'))));
}

test "hex input accepts six digits with or without #, refuses the rest" {
    try std.testing.expectEqual(Rgb{ .r = 0x4b, .g = 0xbf, .b = 0xb0 }, parseHexInput(" #4bbfb0 ").?);
    try std.testing.expectEqual(Rgb{ .r = 1, .g = 2, .b = 3 }, parseHexInput("010203").?);
    try std.testing.expect(parseHexInput("#12345") == null);
    try std.testing.expect(parseHexInput("#12345g") == null);
    try std.testing.expect(parseHexInput("") == null);
}

test "a draft written as a file reads back, with its extras" {
    var d = Draft{};
    for (&d.colors, 0..) |*c, i| c.* = .{ .r = @intCast(i * 10), .g = @intCast(255 - i), .b = 7 };
    var buf: [1200]u8 = undefined;
    const text = fileText(&buf, &d).?;
    try std.testing.expect(isCustomText(text));
    const t = tl.parseTheme(text);
    try std.testing.expectEqual(d.get(.background), t.bg);
    try std.testing.expectEqual(d.get(.text), t.fg);
    for (0..16) |i| try std.testing.expectEqual(d.colors[6 + i], t.ansi[i]);
    const e = parseExtras(text);
    try std.testing.expectEqual(d.get(.accent), e.accent.?);
    try std.testing.expectEqual(d.get(.sidebar), e.sidebar.?);
    try std.testing.expectEqual(d.get(.cursor), e.cursor.?);
    try std.testing.expectEqual(d.get(.selection), e.selection.?);
    try std.testing.expect(!isCustomText("background = #000000\n"));
}

test "copy names skip taken ones" {
    const Ctx = struct {
        fn taken(_: u8, s: []const u8) bool {
            return std.mem.eql(u8, s, "Night copy");
        }
    };
    var b: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Night copy 2", copyName(&b, "Night", @as(u8, 0), Ctx.taken).?);
    try std.testing.expectEqualStrings("Dusk copy", copyName(&b, "Dusk", @as(u8, 0), Ctx.taken).?);
}
