//! Interface colours derived from the terminal theme (the Tuxedo skin): background and text come from the Ghostty theme,
//! the accent is a fixed teal hue solved against the theme background, and surfaces are the background tinted with that
//! teal. The inputs come from the loaded Ghostty config (runtime.themePalette), never from a second theme-file parser.
const std = @import("std");

pub const Color = struct {
    r: f64,
    g: f64,
    b: f64,

    pub fn rgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = @as(f64, @floatFromInt(r)) / 255, .g = @as(f64, @floatFromInt(g)) / 255, .b = @as(f64, @floatFromInt(b)) / 255 };
    }

    /// NSColor blended(withFraction:of:) in sRGB components.
    pub fn mix(self: Color, f: f64, other: Color) Color {
        return .{ .r = self.r + (other.r - self.r) * f, .g = self.g + (other.g - self.g) * f, .b = self.b + (other.b - self.b) * f };
    }

    /// WCAG relative luminance.
    pub fn relativeLuminance(self: Color) f64 {
        return 0.2126 * lin(self.r) + 0.7152 * lin(self.g) + 0.0722 * lin(self.b);
    }

    /// The reference design's light or dark test: gamma-encoded luminance.
    pub fn luminance(self: Color) f64 {
        return 0.2126 * self.r + 0.7152 * self.g + 0.0722 * self.b;
    }

    pub fn hex(self: Color, buf: *[7]u8) []const u8 {
        return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}", .{ byte(self.r), byte(self.g), byte(self.b) }) catch unreachable;
    }

    fn byte(v: f64) u8 {
        return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
    }
};

fn lin(v: f64) f64 {
    return if (v <= 0.03928) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

fn ratio(a: Color, b: Color) f64 {
    const x = a.relativeLuminance();
    const y = b.relativeLuminance();
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

/// The color `start` of the way from bg to fg, moved toward fg until it reads at `contrast`.
fn readable(bg: Color, fg: Color, start: f64, contrast: f64) Color {
    var f = start;
    while (f < 1) : (f += 0.04) {
        const c = bg.mix(f, fg);
        if (ratio(c, bg) >= contrast) return c;
    }
    return fg;
}

/// HSL to RGB, `h` in degrees.
fn hsl(h: f64, s: f64, l: f64) Color {
    const c = (1 - @abs(2 * l - 1)) * s;
    const hp = @mod(h, 360) / 60;
    const x = c * (1 - @abs(@mod(hp, 2) - 1));
    const m = l - c / 2;
    const rgb: [3]f64 = switch (@as(u8, @intFromFloat(@floor(hp)))) {
        0 => .{ c, x, 0 },
        1 => .{ x, c, 0 },
        2 => .{ 0, c, x },
        3 => .{ 0, x, c },
        4 => .{ x, 0, c },
        else => .{ c, 0, x },
    };
    return .{ .r = rgb[0] + m, .g = rgb[1] + m, .b = rgb[2] + m };
}

/// Tuxedo teal: fixed hue 174, lightness solved until it reads at `contrast` on `bg`. Dark panels start light and lighten,
/// light panels start dark and darken.
pub const teal_hue: f64 = 174;

fn teal(bg: Color, light: bool, contrast: f64) Color {
    var l: f64 = if (light) 0.40 else 0.52;
    const sat: f64 = if (light) 0.85 else 0.48;
    var c = hsl(teal_hue, sat, l);
    while (ratio(c, bg) < contrast and l > 0.05 and l < 0.95) {
        l += if (light) -0.02 else 0.02;
        c = hsl(teal_hue, sat, l);
    }
    return c;
}

/// `c` moved toward `fg` until it reads at `contrast` on `bg` (a state colour keeps its hue where it can).
fn clamp(c: Color, bg: Color, fg: Color, contrast: f64) Color {
    var f: f64 = 0;
    while (f <= 1) : (f += 0.05) {
        const m = c.mix(f, fg);
        if (ratio(m, bg) >= contrast) return m;
    }
    return fg;
}

pub const Palette = struct {
    /// The window behind the panels and the gaps between them.
    backdrop: Color,
    /// Text on a filled accent.
    accent_fg: Color,
    background: Color,
    /// The tab sidebar's background: the ground, unless a custom theme sets its own.
    sidebar: Color,
    surface: Color,
    surface_hover: Color,
    surface_raised: Color,
    text: Color,
    secondary: Color,
    tertiary: Color,
    danger: Color,
    accent: Color,
    is_light: bool,
    /// The reference design's `Roles` (Appearance.swift:62-71): each from a plain ANSI colour of the theme.
    success: Color,
    warning: Color,
    keyword: Color,
    type_: Color,
    string: Color,
    number: Color,
    comment: Color,
    /// Group colours in the fixed order blue, teal, green, sand, orange, rose, violet, grey (A6).
    group: [8]Color,

    /// `ansi` is the theme's 256-color palette; only 1, 4 and 12 are read here.
    pub fn derive(bg: Color, fg: Color, ansi: []const Color) Palette {
        const light = bg.luminance() > 0.5;
        // Bright ANSI colours on dark themes, the plain ones on light themes.
        const o: usize = if (light) 0 else 8;
        const secondary = readable(bg, fg, 0.62, 4.5);
        const accent = teal(bg, light, 4.5);
        return .{
            .group = .{ ansi[4 + o], ansi[6 + o], ansi[2 + o], ansi[3 + o], ansi[1 + o].mix(0.5, ansi[3 + o]), ansi[1 + o], ansi[5 + o], secondary },
            .background = bg,
            .sidebar = bg,
            .backdrop = if (light) bg.mix(0.07, Color.rgb(0, 0, 0)) else bg.mix(0.22, Color.rgb(0, 0, 0)),
            .accent_fg = if (light) Color.rgb(0xff, 0xff, 0xff) else Color.rgb(0x0f, 0x1f, 0x1e),
            .surface = bg.mix(0.07, accent),
            .surface_hover = bg.mix(0.12, accent),
            .surface_raised = bg.mix(0.14, fg),
            .text = fg,
            .secondary = secondary,
            .tertiary = readable(bg, fg, 0.5, 4.5),
            .danger = clamp(ansi[1], bg, fg, 4.5),
            .accent = accent,
            .is_light = light,
            .success = clamp(ansi[2], bg, fg, 4.5),
            .warning = clamp(ansi[3], bg, fg, 4.5),
            .keyword = ansi[5],
            .type_ = ansi[6],
            .string = ansi[2],
            .number = ansi[3],
            .comment = readable(bg, fg, 0.42, 3.0),
        };
    }
};

/// K2 Midnight Ink (dark): the chrome colours of the mock scheme on top of a palette derived from the ink terminal colours.
/// The ground behind the sidebar is #0d1017, the terminal card #151a24.
pub fn ink(base: Palette) Palette {
    var p = base;
    const ground = Color.rgb(0x0d, 0x10, 0x17);
    p.backdrop = ground;
    p.sidebar = ground;
    p.surface = Color.rgb(0x18, 0x1e, 0x2b);
    p.surface_raised = Color.rgb(0x23, 0x2c, 0x3f);
    p.surface_hover = p.surface.mix(0.5, p.surface_raised);
    p.secondary = Color.rgb(0xae, 0xb7, 0xcb);
    p.tertiary = Color.rgb(0x88, 0x92, 0xaa);
    p.accent = Color.rgb(0x7a, 0xa2, 0xff);
    p.accent_fg = Color.rgb(0x0b, 0x14, 0x12);
    p.warning = Color.rgb(0xf2, 0xc3, 0x6b);
    p.success = Color.rgb(0x7f, 0xd6, 0x9a);
    p.danger = Color.rgb(0xff, 0x7f, 0x93);
    p.group[7] = p.secondary;
    return p;
}

/// S1: one ground for the sidebar and the gaps. A custom theme's own sidebar colour is the ground; otherwise it is the
/// backdrop (darker than the terminal card on a dark theme, a step darker on a light one).
pub fn calmGround(base: Palette, own_sidebar: bool) Palette {
    var p = base;
    if (own_sidebar) p.backdrop = p.sidebar else p.sidebar = p.backdrop;
    return p;
}

test "calm ground is one colour for the sidebar and the backdrop" {
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0x80, 0x80, 0x80);
    const base = Palette.derive(Color.rgb(0x1e, 0x24, 0x28), Color.rgb(0xe6, 0xe9, 0xee), &ansi);
    const p = calmGround(base, false);
    try std.testing.expectEqual(p.sidebar, p.backdrop);
    try std.testing.expect(p.sidebar.luminance() < p.background.luminance());
    var own = base;
    own.sidebar = Color.rgb(0x10, 0x10, 0x20);
    try std.testing.expectEqual(own.sidebar, calmGround(own, true).backdrop);
}

test "Midnight Ink text reads at 4.5 on the card and on the ground" {
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0x80, 0x80, 0x80);
    const p = ink(Palette.derive(Color.rgb(0x15, 0x1a, 0x24), Color.rgb(0xe8, 0xec, 0xf6), &ansi));
    for ([_]Color{ p.background, p.sidebar }) |bg| {
        for ([_]Color{ p.text, p.secondary, p.tertiary, p.accent, p.warning, p.success, p.danger }) |fg| try std.testing.expect(ratio(fg, bg) >= 4.5);
    }
    try std.testing.expect(ratio(p.accent_fg, p.accent) >= 4.5);
    try std.testing.expect(p.sidebar.luminance() < p.background.luminance());
}

test "violet-reverie derives the expected sidebar colors" {
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0, 0, 0);
    ansi[1] = Color.rgb(0xe0, 0x4a, 0x6c);
    ansi[12] = Color.rgb(0x84, 0x85, 0xe1);
    const p = Palette.derive(Color.rgb(0x12, 0x0e, 0x1c), Color.rgb(0xd5, 0xce, 0xe6), &ansi);
    var buf: [7]u8 = undefined;
    try std.testing.expectEqualStrings("#120e1c", p.background.hex(&buf));
    // 14% of the way from #120e1c to #d5cee6.
    try std.testing.expectEqualStrings("#2d2938", p.surface_raised.hex(&buf));
    try std.testing.expect(!p.is_light);
    // Tuxedo accent: teal, whatever the theme's own blue is, and readable on the panel.
    try std.testing.expect(p.accent.g > p.accent.r and p.accent.g > 0.4);
    try std.testing.expect(ratio(p.accent, p.background) >= 4.5);
    // Surfaces are the panel tinted with the teal; the backdrop is darker than the panel.
    try std.testing.expect(p.surface.g > p.background.g);
    try std.testing.expect(p.backdrop.luminance() < p.background.luminance());
    // Dark theme: the blue group is bright ANSI 12, the grey group is the secondary colour.
    try std.testing.expectEqualStrings("#8485e1", p.group[0].hex(&buf));
    try std.testing.expectEqualStrings(p.secondary.hex(&buf), p.group[7].hex(&buf));
    try std.testing.expect(ratio(p.secondary, p.background) >= 4.5);
    try std.testing.expect(ratio(p.tertiary, p.background) >= 4.5);
}

test "syntax roles come from the plain ANSI colours" {
    var ansi: [16]Color = undefined;
    for (&ansi, 0..) |*c, i| c.* = Color.rgb(@intCast(i * 10), 0, 0);
    const p = Palette.derive(Color.rgb(0, 0, 0), Color.rgb(0xff, 0xff, 0xff), &ansi);
    try std.testing.expectEqual(ansi[5].r, p.keyword.r);
    try std.testing.expectEqual(ansi[6].r, p.type_.r);
    try std.testing.expectEqual(ansi[2].r, p.string.r);
    try std.testing.expect(ratio(p.warning, p.background) >= 4.5);
    try std.testing.expect(ratio(p.comment, p.background) >= 3.0);
}

test "a light background is light" {
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0x80, 0x80, 0x80);
    const p = Palette.derive(Color.rgb(0xfa, 0xfa, 0xfa), Color.rgb(0x20, 0x20, 0x20), &ansi);
    try std.testing.expect(p.is_light);
    try std.testing.expect(ratio(p.secondary, p.background) >= 4.5);
    try std.testing.expect(ratio(p.accent, p.background) >= 4.5);
    try std.testing.expect(p.accent.luminance() < p.background.luminance());
}

test "switching theme changes colours only, never a skin token" {
    const look = @import("look.zig");
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0x80, 0x40, 0x40);
    const before = look.skinSnapshot();
    const dark = Palette.derive(Color.rgb(0x1e, 0x24, 0x28), Color.rgb(0xe6, 0xe9, 0xee), &ansi);
    look.setLight(dark.is_light);
    const mid = look.skinSnapshot();
    const light = Palette.derive(Color.rgb(0xfa, 0xfa, 0xfa), Color.rgb(0x26, 0x2a, 0x30), &ansi);
    look.setLight(light.is_light);
    const after = look.skinSnapshot();
    look.setLight(false);
    try std.testing.expectEqualSlices(f64, &before, &mid);
    try std.testing.expectEqualSlices(f64, &before, &after);
    // Both themes keep the teal hue: the accent differs only in lightness.
    try std.testing.expect(dark.accent.g > dark.accent.r and light.accent.g > light.accent.r);
}
