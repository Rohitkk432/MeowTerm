//! The rows, headings and key boxes of the popovers that hold a list: the palette, Go to File, the agents popover, History
//! and notifications. One place, so they are one design.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const geometry = @import("geometry.zig");
const ov = @import("overlay_layout.zig");
const tabdraw = @import("tabdraw.zig");
const runtime = @import("../ghostty/runtime.zig");
const Provider = @import("../agent/state.zig").Provider;
const P = look.pop;

/// What stands at the left of a row.
pub const Lead = union(enum) {
    /// A tab's tile with its state on the corner.
    tab: tabdraw.Tab,
    logo: Provider,
    symbol: [:0]const u8,
};

pub const Row = struct {
    lead: Lead,
    title: []const u8,
    /// Byte offsets in `title` that a search matched, drawn in the accent.
    marks: []const u32 = &.{},
    small: []const u8 = "",
    small_marks: []const u32 = &.{},
    /// At the right end: a shortcut or an age.
    end: []const u8 = "",
    tint: ?theme.Color = null,
    dim: bool = false,
    selected: bool = false,
};

fn z(v: f64) f64 {
    return look.z(v);
}

/// The box of a button in the title row, for a popover that hangs under it. A button that moved into the More menu gives More's.
pub fn titleAnchor(win_w: f64, b: geometry.TitleButton) ov.Rect {
    const at: geometry.TitleButton = if (geometry.titleButtonW(b) > 0) b else .more;
    return .{ .x = geometry.titleButtonX(win_w, at), .y = 0, .w = geometry.titleButtonW(at), .h = geometry.titleRowH() };
}

/// A popover under a title-row button, right edges in line, never wider than the window.
pub fn under(anchor: ov.Rect, w: f64, h: f64, bounds: ov.Rect) ov.Rect {
    return ov.popoverRect(anchor, @min(w, bounds.w - 2 * look.space.md), h, bounds, true);
}

/// The small heading over a group of rows; `y` is the top of its band, `look.pop.head_h` high.
pub fn heading(name: []const u8, x: f64, y: f64, w: f64, c: theme.Color) void {
    draw.textMid(name, x, y + z(P.head_h) - z(3) - z(look.font.caption + 3) / 2, w, z(look.font.caption), c, .semibold);
}

/// A key in its box, its right edge at `right`. Returns the width.
pub fn keyBox(label: []const u8, right: f64, cy: f64, p: theme.Palette) f64 {
    const w = draw.textWidth(label, z(look.font.label), .regular) + 2 * z(6);
    const r = u.Rect{ .x = right - w, .y = cy - z(8.5), .w = w, .h = z(17) };
    draw.strokeRound(r, z(5), p.text, look.alpha.border, look.stroke.hairline);
    draw.textMid(label, r.x + z(6), cy, w, z(look.font.label), p.tertiary, .regular);
    return w;
}

/// One row in box `r`.
pub fn row(it: Row, r: u.Rect, p: theme.Palette) void {
    if (it.selected) draw.fillRound(r, z(P.row_r), p.surface_hover, 1);
    const on = if (it.selected) p.surface_hover else overlay.ground(p);
    const cy = r.y + r.h / 2;
    var x = r.x + z(P.row_pad);
    switch (it.lead) {
        .tab => |t| {
            tabdraw.tile(t, tabdraw.Looks.of(&runtime.settings), x + z(P.tile) / 2, cy, z(P.tile), true, on, p, look.z(1), 0);
            x += z(P.tile);
        },
        .logo => |l| {
            draw.providerMark(l, x + z(P.mark) / 2, cy, z(15), p.secondary, p.secondary);
            x += z(P.mark);
        },
        .symbol => |s| {
            draw.symbolAt(s, x + z(P.mark) / 2, cy, z(look.font.body), look.weight.regular, it.tint orelse p.secondary, 1);
            x += z(P.mark);
        },
    }
    x += z(P.gap);
    var right = r.x + r.w - z(P.row_pad);
    if (it.end.len > 0) {
        const w = draw.textWidth(it.end, z(look.font.label), .regular);
        draw.textMid(it.end, right - w, cy, w + 2, z(look.font.label), p.tertiary, .regular);
        right -= w + z(P.gap);
    }
    const room = @max(0, right - x);
    const two = it.small.len > 0;
    const y1 = if (two) cy - z(7) else cy;
    const col = it.tint orelse if (it.dim) p.secondary else p.text;
    if (it.marks.len == 0) draw.textMid(it.title, x, y1, room, z(look.font.body), col, .medium) else _ = marked(it.title, it.marks, x, y1, room, z(look.font.body), col, p.accent, true, .medium);
    if (two) _ = marked(it.small, it.small_marks, x, cy + z(9), room, z(look.font.caption), p.tertiary, p.accent, false, .regular);
}

fn charLen(b: u8) usize {
    return if (b < 0x80) 1 else if (b >= 0xF0) 4 else if (b >= 0xE0) 3 else if (b >= 0xC0) 2 else 1;
}

/// As `marked`, but a text too wide for `room` is cut at its head with an ellipsis, so the folder next to the file
/// stays visible.
pub fn markedHead(text: []const u8, marks: []const u32, x0: f64, cy: f64, room: f64, size: f64, base: theme.Color, mark: theme.Color) f64 {
    if (draw.textWidth(text, size, .regular) <= room) return marked(text, marks, x0, cy, room, size, base, mark, false, .regular);
    const ell = "\u{2026}";
    const ew = draw.textWidth(ell, size, .regular);
    const start = headStart(text, room - ew, size);
    var shifted: [64]u32 = undefined;
    var n: usize = 0;
    for (marks) |m| if (m >= start and n < shifted.len) {
        shifted[n] = @intCast(m - start);
        n += 1;
    };
    draw.textMid(ell, x0, cy, ew + 2, size, base, .regular);
    return ew + marked(text[start..], shifted[0..n], x0 + ew, cy, room - ew, size, base, mark, false, .regular);
}

/// The first byte of the part of `text` that fits `room` points counted from its end.
fn headStart(text: []const u8, room: f64, size: f64) usize {
    var i = text.len;
    var w: f64 = 0;
    while (i > 0) {
        var j = i - 1;
        while (j > 0 and text[j] & 0xC0 == 0x80) j -= 1;
        const cw = draw.textWidth(text[j..i], size, .regular);
        if (w + cw > room) break;
        w += cw;
        i = j;
    }
    return i;
}

fn markedAt(marks: []const u32, i: usize, len: usize) bool {
    for (marks) |m| if (m >= i and m < i + len) return true;
    return false;
}

/// `text` with the characters at `marks` (byte offsets) in `mark` and the rest in `base`, from `x`, at most `room` wide.
/// Returns the width drawn.
pub fn marked(text: []const u8, marks: []const u32, x0: f64, cy: f64, room: f64, size: f64, base: theme.Color, mark: theme.Color, strong: bool, plain: draw.Face) f64 {
    var x = x0;
    var i: usize = 0;
    while (i < text.len and x < x0 + room) {
        const m = markedAt(marks, i, @min(charLen(text[i]), text.len - i));
        var j = i;
        while (j < text.len) {
            const l = @min(charLen(text[j]), text.len - j);
            if (markedAt(marks, j, l) != m) break;
            j += l;
        }
        const face: draw.Face = if (m and strong) .semibold else plain;
        const tw = draw.textWidth(text[i..j], size, face);
        draw.textMid(text[i..j], x, cy, @min(tw + 1, x0 + room - x), size, if (m) mark else base, face);
        x += tw;
        i = j;
    }
    return @min(x - x0, room);
}
