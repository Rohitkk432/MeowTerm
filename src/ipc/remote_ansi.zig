//! Terminal colours for the phone page (v6). Pure: no window, no Ghostty.
//!
//! The Mac hands over a VT dump of the tab (`write_screen_file` in the `vt` format, see remote_view.zig). This module turns it
//! into a small, safe text the phone can paint: printable text, `\n` between rows, and only `ESC[...m` sequences in one
//! canonical form (`ESC[0;1;2;3;4;7;9;38;2;R;G;B;48;2;R;G;Bm`). Every colour is already RGB: indexed colours (16, 256) are resolved
//! here with the Mac's theme palette, so the phone needs no palette logic of its own. Cursor moves other than "step right"
//! (what Ghostty writes for blank cells), titles and other control strings are dropped. A web link (OSC 8) becomes part of the colour
//! sequence: `;8;` and then the URL's bytes as numbers, always last (`ESC[0;4;8;104;116;...m`), so whatever cuts or strips
//! colours handles links too.
const std = @import("std");
const proto = @import("protocol.zig");

pub const Rgb = [3]u8;

/// The colours the Mac terminal uses now: the loaded Ghostty config (theme, user overrides).
pub const Theme = struct {
    bg: Rgb = .{ 0x28, 0x2c, 0x34 },
    fg: Rgb = .{ 0xff, 0xff, 0xff },
    cursor: Rgb = .{ 0xff, 0xff, 0xff },
    ansi: [16]Rgb = default_ansi,
};

const default_ansi = [16]Rgb{
    .{ 0x00, 0x00, 0x00 }, .{ 0xcc, 0x00, 0x00 }, .{ 0x4e, 0x9a, 0x06 }, .{ 0xc4, 0xa0, 0x00 },
    .{ 0x34, 0x65, 0xa4 }, .{ 0x75, 0x50, 0x7b }, .{ 0x06, 0x98, 0x9a }, .{ 0xd3, 0xd7, 0xcf },
    .{ 0x55, 0x57, 0x53 }, .{ 0xef, 0x29, 0x29 }, .{ 0x8a, 0xe2, 0x34 }, .{ 0xfc, 0xe9, 0x4f },
    .{ 0x72, 0x9f, 0xcf }, .{ 0xad, 0x7f, 0xa8 }, .{ 0x34, 0xe2, 0xe2 }, .{ 0xee, 0xee, 0xec },
};

/// The 256-colour table: the theme's 16, the 6x6x6 cube (levels 0, 95, 135, 175, 215, 255), then 24 greys.
pub fn fullPalette(t: *const Theme) [256]Rgb {
    var p: [256]Rgb = undefined;
    p[0..16].* = t.ansi;
    const lv = [6]u8{ 0, 95, 135, 175, 215, 255 };
    for (0..216) |i| p[16 + i] = .{ lv[i / 36], lv[(i / 6) % 6], lv[i % 6] };
    for (0..24) |i| {
        const g: u8 = @intCast(8 + i * 10);
        p[232 + i] = .{ g, g, g };
    }
    return p;
}

fn hex(buf: *[7]u8, c: Rgb) []const u8 {
    return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}", .{ c[0], c[1], c[2] }) catch "#000000";
}

/// `{"bg":"#..","fg":"#..","cursor":"#..","ansi":["#..",...16]}` for the phone's CSS.
pub fn writeThemeJson(o: *proto.Out, t: *const Theme) !void {
    var b: [7]u8 = undefined;
    try o.raw("{\"bg\":");
    try o.str(hex(&b, t.bg));
    try o.raw(",\"fg\":");
    try o.str(hex(&b, t.fg));
    try o.raw(",\"cursor\":");
    try o.str(hex(&b, t.cursor));
    try o.raw(",\"ansi\":[");
    for (t.ansi, 0..) |c, i| {
        if (i > 0) try o.raw(",");
        try o.str(hex(&b, c));
    }
    try o.raw("]}");
}

const Pen = struct {
    bold: bool = false,
    faint: bool = false,
    italic: bool = false,
    under: bool = false,
    inv: bool = false,
    strike: bool = false,
    fg: ?Rgb = null,
    bg: ?Rgb = null,
    /// The open web link: a slice of the dump.
    link: ?[]const u8 = null,

    fn isDefault(p: Pen) bool {
        return std.meta.eql(p, Pen{});
    }
};

fn writePen(out: *std.ArrayList(u8), a: std.mem.Allocator, p: Pen) !void {
    if (p.isDefault()) return out.appendSlice(a, "\x1b[0m");
    try out.appendSlice(a, "\x1b[0");
    if (p.bold) try out.appendSlice(a, ";1");
    if (p.faint) try out.appendSlice(a, ";2");
    if (p.italic) try out.appendSlice(a, ";3");
    if (p.under) try out.appendSlice(a, ";4");
    if (p.inv) try out.appendSlice(a, ";7");
    if (p.strike) try out.appendSlice(a, ";9");
    if (p.fg) |c| try out.print(a, ";38;2;{d};{d};{d}", .{ c[0], c[1], c[2] });
    if (p.bg) |c| try out.print(a, ";48;2;{d};{d};{d}", .{ c[0], c[1], c[2] });
    if (p.link) |l| {
        try out.appendSlice(a, ";8");
        for (l) |b| try out.print(a, ";{d}", .{b});
    }
    try out.append(a, 'm');
}

const max_link = 2000;

/// `8;params;URI` opens a link, an empty URI closes it. Only web links are kept: the phone makes them tappable.
fn applyOsc(pen: *Pen, osc: []const u8) void {
    if (!std.mem.startsWith(u8, osc, "8;")) return;
    const at = std.mem.indexOfScalarPos(u8, osc, 2, ';') orelse return;
    const uri = osc[at + 1 ..];
    pen.link = null;
    if (uri.len > max_link) return;
    if (!std.ascii.startsWithIgnoreCase(uri, "http://") and !std.ascii.startsWithIgnoreCase(uri, "https://")) return;
    for (uri) |b| if (b <= 0x20 or b >= 0x7f) return;
    pen.link = uri;
}

const max_params = 32;

/// `subs[i]` is true when parameter i was introduced by `:` (a sub-parameter of the one before it, e.g. `4:3` or `38:2::r:g:b`).
fn applySgr(pen: *Pen, params: []const u32, subs: []const bool, pal: *const [256]Rgb) void {
    if (params.len == 0) {
        pen.* = .{};
        return;
    }
    var i: usize = 0;
    while (i < params.len) : (i += 1) {
        const v = params[i];
        // The sub-parameters that follow this one: params[i+1 .. e].
        var e = i + 1;
        while (e < params.len and subs[e]) e += 1;
        const has_sub = e > i + 1;
        switch (v) {
            0 => pen.* = .{},
            1 => pen.bold = true,
            2 => pen.faint = true,
            3 => pen.italic = true,
            // `4:0` is no underline, `4:1` to `4:5` are underline styles: all one underline here, never an italic.
            4 => pen.under = !(has_sub and params[i + 1] == 0),
            21 => pen.under = true,
            7 => pen.inv = true,
            9 => pen.strike = true,
            22 => {
                pen.bold = false;
                pen.faint = false;
            },
            23 => pen.italic = false,
            24 => pen.under = false,
            27 => pen.inv = false,
            29 => pen.strike = false,
            30...37 => pen.fg = pal[v - 30],
            39 => pen.fg = null,
            40...47 => pen.bg = pal[v - 40],
            49 => pen.bg = null,
            90...97 => pen.fg = pal[v - 90 + 8],
            100...107 => pen.bg = pal[v - 100 + 8],
            38, 48, 58 => {
                var c: ?Rgb = null;
                if (has_sub) {
                    // Colon form: `38:5:n`, `38:2:r:g:b` or `38:2:colour-space:r:g:b`.
                    const run = params[i + 1 .. e];
                    if (run.len >= 2 and run[0] == 5) {
                        c = pal[@min(run[1], 255)];
                    } else if (run.len >= 4 and run[0] == 2) {
                        const t = run[run.len - 3 ..];
                        c = .{ @intCast(@min(t[0], 255)), @intCast(@min(t[1], 255)), @intCast(@min(t[2], 255)) };
                    }
                    i = e - 1;
                } else if (i + 2 < params.len and params[i + 1] == 5) {
                    c = pal[@min(params[i + 2], 255)];
                    i += 2;
                } else if (i + 4 < params.len and params[i + 1] == 2) {
                    c = .{ @intCast(@min(params[i + 2], 255)), @intCast(@min(params[i + 3], 255)), @intCast(@min(params[i + 4], 255)) };
                    i += 4;
                } else i = params.len;
                if (v == 38) pen.fg = c else if (v == 48) pen.bg = c;
            },
            else => {},
        }
        // Any sub-parameters not used above belong to this parameter: skip them.
        if (has_sub and v != 38 and v != 48 and v != 58) i = e - 1;
    }
}

/// The most the normaliser writes: a hostile or broken dump (`ESC[1000C` over and over) cannot grow the result without bound.
pub const max_out: usize = 4 * 1024 * 1024;

/// VT text to the canonical form described at the top. Rows are separated by `\n`; each row starts from the default pen
/// and ends with it, so rows can be cut apart. Caller owns the result.
pub fn normalize(a: std.mem.Allocator, vt: []const u8, pal: *const [256]Rgb) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var pen = Pen{};
    var shown = Pen{}; // what the output has set so far on this row
    var erase: usize = 0; // the last ECH count: the next step right of that size is an erased (painted) run
    var i: usize = 0;
    while (i < vt.len) {
        if (out.items.len > max_out) return error.TooLarge;
        const ch = vt[i];
        if (ch == 0x1b) {
            i += 1;
            if (i >= vt.len) break;
            const k = vt[i];
            i += 1;
            if (k == '[') {
                var params: [max_params]u32 = undefined;
                var subs: [max_params]bool = @splat(false);
                var next_sub = false;
                var np: usize = 0;
                var cur: u32 = 0;
                var have = false;
                while (i < vt.len and vt[i] < 0x40) : (i += 1) {
                    const d = vt[i];
                    if (d >= '0' and d <= '9') {
                        cur = @min(cur *| 10 +| (d - '0'), 100000);
                        have = true;
                    } else if (d == ';' or d == ':') {
                        if (np < max_params) {
                            params[np] = if (have) cur else 0;
                            subs[np] = next_sub;
                            np += 1;
                        }
                        next_sub = d == ':';
                        cur = 0;
                        have = false;
                    }
                }
                if (i >= vt.len) break;
                const fin = vt[i];
                i += 1;
                if (have or np > 0) {
                    if (np < max_params) {
                        params[np] = if (have) cur else 0;
                        subs[np] = next_sub;
                        np += 1;
                    }
                }
                switch (fin) {
                    'm' => {
                        // A colour reset does not close a link.
                        const link = pen.link;
                        applySgr(&pen, params[0..np], subs[0..np], pal);
                        pen.link = link;
                    },
                    'X' => erase = if (np > 0 and params[0] > 0) params[0] else 1,
                    'C' => {
                        const n: usize = @min(if (np > 0 and params[0] > 0) params[0] else 1, 1000);
                        // Erased cells carry the pen's background; blank cells after text are plain.
                        const painted = erase != 0 and erase == n;
                        erase = 0;
                        const use = if (painted) Pen{ .bg = pen.bg } else Pen{};
                        if (!std.meta.eql(use, shown)) {
                            try writePen(&out, a, use);
                            shown = use;
                        }
                        try out.appendNTimes(a, ' ', n);
                    },
                    else => {},
                }
            } else if (k == ']' or k == 'P' or k == '_' or k == '^' or k == 'X') {
                // A control string, up to BEL or ST: read for a link, else dropped.
                const start = i;
                while (i < vt.len and vt[i] != 0x07 and vt[i] != 0x1b) i += 1;
                if (k == ']') applyOsc(&pen, vt[start..i]);
                if (i < vt.len) i += if (vt[i] == 0x07) 1 else @min(2, vt.len - i);
            } else if (k == '(' or k == ')' or k == '*' or k == '+' or k == '#') {
                i += 1;
            }
            continue;
        }
        i += 1;
        if (ch == '\n') {
            if (!shown.isDefault()) {
                try out.appendSlice(a, "\x1b[0m");
                shown = .{};
            }
            try out.append(a, '\n');
            erase = 0;
        } else if (ch >= 0x20 and ch != 0x7f) {
            if (!std.meta.eql(pen, shown)) {
                try writePen(&out, a, pen);
                shown = pen;
            }
            try out.append(a, ch);
            erase = 0;
        }
    }
    if (!shown.isDefault()) try out.appendSlice(a, "\x1b[0m");
    return out.toOwnedSlice(a);
}

/// The text without any `ESC[...m` sequence (for column counts and the `!` chip finder).
pub fn strip(a: std.mem.Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1b and i + 1 < s.len and s[i + 1] == '[') {
            i += 2;
            while (i < s.len and s[i] != 'm') i += 1;
            i += 1;
            continue;
        }
        try out.append(a, s[i]);
        i += 1;
    }
    return out.toOwnedSlice(a);
}

fn blank(row: []const u8) bool {
    var i: usize = 0;
    while (i < row.len) {
        if (row[i] == 0x1b) {
            while (i < row.len and row[i] != 'm') i += 1;
            i += 1;
            continue;
        }
        if (row[i] != ' ') return false;
        i += 1;
    }
    return true;
}

fn plainRow(a: std.mem.Allocator, row: []const u8) ![]u8 {
    const s = try strip(a, row);
    defer a.free(s);
    return a.dupe(u8, std.mem.trimEnd(u8, s, " \t\r"));
}

const Range = [2]usize;
const reset_sgr = "\x1b[0m";

/// A dump row that Ghostty wrote unwrapped (`unwrap = true`) against the plain read's rows `pieces` (the same text, cut where the
/// terminal wrapped it): the byte ranges of the row's plain text that belong to each piece, or null when they do not match.
/// A wrapped row loses its trailing blanks in the plain read, so blanks right after a piece are skipped unless the next piece
/// starts with one. With `suffix` the first piece may be only the tail of the row (its start is above the viewport).
fn matchPieces(rt: []const u8, pieces: []const []const u8, ranges: []Range) bool {
    var pos: usize = 0;
    for (pieces, 0..) |pc, idx| {
        if (!std.mem.startsWith(u8, rt[pos..], pc)) return false;
        ranges[idx] = .{ pos, pos + pc.len };
        pos += pc.len;
        if (idx + 1 < pieces.len and pieces[idx + 1].len > 0 and pieces[idx + 1][0] != ' ') {
            while (pos < rt.len and rt[pos] == ' ') pos += 1;
        }
    }
    return pos == rt.len;
}

/// `row` (canonical text) cut into the plain-text byte `ranges`. Each piece starts with the pen that was active and ends on the
/// default pen, so pieces can stand alone. Appended to `out` (caller owns the strings).
fn splitRow(a: std.mem.Allocator, row: []const u8, ranges: []const Range, out: *std.ArrayList([]u8)) !void {
    var pos: usize = 0;
    var i: usize = 0;
    var cur: []const u8 = reset_sgr;
    for (ranges) |rg| {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(a);
        while (i < row.len and (pos < rg[0] or (pos == rg[0] and row[i] == 0x1b))) {
            if (row[i] == 0x1b) {
                const j = std.mem.indexOfScalarPos(u8, row, i, 'm') orelse row.len - 1;
                cur = row[i .. j + 1];
                i = j + 1;
            } else {
                i += 1;
                pos += 1;
            }
        }
        if (!std.mem.eql(u8, cur, reset_sgr)) try buf.appendSlice(a, cur);
        while (pos < rg[1] and i < row.len) {
            if (row[i] == 0x1b) {
                const j = std.mem.indexOfScalarPos(u8, row, i, 'm') orelse row.len - 1;
                cur = row[i .. j + 1];
                try buf.appendSlice(a, cur);
                i = j + 1;
            } else {
                try buf.append(a, row[i]);
                i += 1;
                pos += 1;
            }
        }
        if (!std.mem.eql(u8, cur, reset_sgr)) try buf.appendSlice(a, reset_sgr);
        try out.append(a, try buf.toOwnedSlice(a));
    }
}

/// A dump cut in two, both in canonical form: the visible screen, and the rows above it (a soft-wrapped line is one long row there).
pub const View = struct {
    screen: []u8,
    hist: []u8,

    pub fn deinit(self: View, a: std.mem.Allocator) void {
        a.free(self.screen);
        a.free(self.hist);
    }
};

/// The rows of `norm` before row `d`, then `head`, the part of row `d` that is above the screen. `rows` are slices of `norm`.
fn above(a: std.mem.Allocator, norm: []const u8, rows: []const []const u8, d: usize, head: []const u8) ![]u8 {
    const end = if (d == 0) 0 else @intFromPtr(rows[d - 1].ptr) - @intFromPtr(norm.ptr) + rows[d - 1].len;
    if (head.len == 0) return a.dupe(u8, norm[0..end]);
    return std.mem.concat(a, u8, &.{ norm[0..end], if (d == 0) "" else "\n", head });
}

/// The last `n` rows of `s` (0 = all of it).
pub fn lastRows(s: []const u8, n: usize) []const u8 {
    if (n == 0) return s;
    var at = s.len;
    for (0..n) |_| at = std.mem.lastIndexOfScalar(u8, s[0..at], '\n') orelse return s;
    return s[at + 1 ..];
}

/// The last rows of a full-screen VT dump (history included) that make up the visible screen, and the rows above. `plain` is the
/// viewport as the plain read gave it: its rows say what to keep. The dump is unwrapped (a soft-wrapped line is one long row)
/// while the plain read is not, so a dump row that equals several consecutive plain rows is cut back into them. When the last row
/// or too many rows differ the result is null, and the caller says so (colours unavailable) instead of guessing. Caller owns it.
pub fn viewport(a: std.mem.Allocator, vt: []const u8, plain: []const u8, pal: *const [256]Rgb) !?View {
    const norm = try normalize(a, vt, pal);
    defer a.free(norm);
    var rows: std.ArrayList([]const u8) = .empty;
    defer rows.deinit(a);
    var it = std.mem.splitScalar(u8, norm, '\n');
    while (it.next()) |r| try rows.append(a, r);
    while (rows.items.len > 0 and blank(rows.items[rows.items.len - 1])) _ = rows.pop();

    var prow: std.ArrayList([]const u8) = .empty;
    defer prow.deinit(a);
    var pit = std.mem.splitScalar(u8, plain, '\n');
    while (pit.next()) |r| try prow.append(a, std.mem.trimEnd(u8, r, " \t\r"));
    while (prow.items.len > 0 and prow.items[prow.items.len - 1].len == 0) _ = prow.pop();

    const k = prow.items.len;
    if (k == 0) {
        const hist = try above(a, norm, rows.items, rows.items.len, "");
        errdefer a.free(hist);
        return .{ .screen = try a.dupe(u8, ""), .hist = hist };
    }

    // Walk both from the bottom. `got` holds the screen rows bottom first.
    var got: std.ArrayList([]u8) = .empty;
    defer {
        for (got.items) |g| a.free(g);
        got.deinit(a);
    }
    // The start of the line the screen begins in the middle of (at most one entry).
    var head: std.ArrayList([]u8) = .empty;
    defer {
        for (head.items) |x| a.free(x);
        head.deinit(a);
    }
    var d = rows.items.len;
    var j = k;
    var bad: usize = 0;
    var ranges: [16]Range = undefined;
    while (j > 0) {
        if (d == 0) return null;
        d -= 1;
        const row = rows.items[d];
        const full = try strip(a, row);
        defer a.free(full);
        const rt = std.mem.trimEnd(u8, full, " \t\r");
        if (std.mem.eql(u8, rt, prow.items[j - 1])) {
            try got.append(a, try a.dupe(u8, row));
            j -= 1;
            continue;
        }
        // A wrapped line: this row is the text of the last m plain rows joined.
        var m: usize = 2;
        var cut = false;
        while (m <= @min(j, ranges.len)) : (m += 1) {
            if (matchPieces(rt, prow.items[j - m .. j], ranges[0..m])) {
                var parts: std.ArrayList([]u8) = .empty;
                defer parts.deinit(a);
                try splitRow(a, row, ranges[0..m], &parts);
                var q = parts.items.len;
                while (q > 0) {
                    q -= 1;
                    try got.append(a, parts.items[q]);
                }
                j -= m;
                cut = true;
                break;
            }
        }
        if (cut) continue;
        // The top of the screen can be the tail of a line that began above it.
        var top = false;
        if (j <= ranges.len and j >= 2 and rt.len > 0) {
            var total: usize = 0;
            for (prow.items[0..j]) |pc| total += pc.len;
            if (total < rt.len and std.mem.endsWith(u8, rt, prow.items[j - 1])) {
                const start = rt.len - total;
                var tmp: [16]Range = undefined;
                if (matchPieces(rt[start..], prow.items[0..j], tmp[0..j])) {
                    for (tmp[0..j], 0..) |*rg, x| ranges[x] = .{ rg[0] + start, rg[1] + start };
                    var parts: std.ArrayList([]u8) = .empty;
                    defer parts.deinit(a);
                    try splitRow(a, row, ranges[0..j], &parts);
                    try splitRow(a, row, &.{.{ 0, start }}, &head);
                    var q = parts.items.len;
                    while (q > 0) {
                        q -= 1;
                        try got.append(a, parts.items[q]);
                    }
                    j = 0;
                    top = true;
                }
            }
        }
        if (top) continue;
        // A row that differs: kept (its colours are probably right) unless it is the last row or there are too many.
        if (j == k) return null;
        bad += 1;
        try got.append(a, try a.dupe(u8, row));
        j -= 1;
    }
    if (bad * 4 > k) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var x = got.items.len;
    while (x > 0) {
        x -= 1;
        if (x + 1 < got.items.len) try out.append(a, '\n');
        try out.appendSlice(a, got.items[x]);
    }
    const hist = try above(a, norm, rows.items, d, if (head.items.len > 0) head.items[0] else "");
    errdefer a.free(hist);
    return .{ .screen = try out.toOwnedSlice(a), .hist = hist };
}

// Tests

const testing = std.testing;

fn testPal() [256]Rgb {
    return fullPalette(&Theme{});
}

test "palette: the theme's 16, the cube and the greys" {
    var t = Theme{};
    t.ansi[1] = .{ 1, 2, 3 };
    const p = fullPalette(&t);
    try testing.expectEqual(Rgb{ 1, 2, 3 }, p[1]);
    try testing.expectEqual(Rgb{ 0, 0, 0 }, p[16]);
    try testing.expectEqual(Rgb{ 255, 0, 0 }, p[196]);
    try testing.expectEqual(Rgb{ 95, 135, 175 }, p[16 + 36 * 1 + 6 * 2 + 3]);
    try testing.expectEqual(Rgb{ 255, 255, 255 }, p[231]);
    try testing.expectEqual(Rgb{ 8, 8, 8 }, p[232]);
    try testing.expectEqual(Rgb{ 238, 238, 238 }, p[255]);
}

test "theme json carries background, foreground, cursor and 16 colours" {
    var t = Theme{};
    t.bg = .{ 0x10, 0x20, 0x30 };
    t.ansi[15] = .{ 0xaa, 0xbb, 0xcc };
    var o = proto.Out.init(testing.allocator);
    defer o.deinit();
    try writeThemeJson(&o, &t);
    try testing.expect(std.mem.startsWith(u8, o.bytes(), "{\"bg\":\"#102030\",\"fg\":\"#ffffff\",\"cursor\":\"#ffffff\",\"ansi\":[\"#000000\""));
    try testing.expect(std.mem.endsWith(u8, o.bytes(), "\"#aabbcc\"]}"));
}

test "SGR: 16 colours use the theme palette, 256 and truecolor resolve, flags survive" {
    var t = Theme{};
    t.ansi[2] = .{ 0, 200, 0 };
    t.ansi[12] = .{ 1, 2, 250 };
    const pal = fullPalette(&t);
    const vt = "\x1b[32mgreen\x1b[0m \x1b[1;3;4;9mflags\x1b[22;23;24;29m \x1b[38;5;196mred256\x1b[0m \x1b[48;2;10;20;30;38;2;1;2;3mtc\x1b[0m \x1b[94mbright\x1b[0m \x1b[2mdim\x1b[0m";
    const n = try normalize(testing.allocator, vt, &pal);
    defer testing.allocator.free(n);
    try testing.expectEqualStrings(
        "\x1b[0;38;2;0;200;0mgreen\x1b[0m \x1b[0;1;3;4;9mflags\x1b[0m \x1b[0;38;2;255;0;0mred256\x1b[0m \x1b[0;38;2;1;2;3;48;2;10;20;30mtc\x1b[0m \x1b[0;38;2;1;2;250mbright\x1b[0m \x1b[0;2mdim\x1b[0m",
        n,
    );
}

test "VT dump from Ghostty: CRLF, step right, erase, links and titles" {
    const pal = testPal();
    const vt = "\x1b[0m\x1b[48;2;1;1;1m\x1b[3X\x1b[3Cab\x1b[0m\x1b[2C\x1b[1mc\x1b[0m\r\n\x1b]8;;http://x\x1b\\link\x1b]8;;\x1b\\\x1b]0;title\x07\x1b[2J\x1b[H";
    const n = try normalize(testing.allocator, vt, &pal);
    defer testing.allocator.free(n);
    // Erased run keeps the background; the plain two-cell step has no pen; bold stays on the one letter; the link's URL is numbers.
    try testing.expectEqualStrings("\x1b[0;48;2;1;1;1m   ab\x1b[0m  \x1b[0;1mc\x1b[0m\n\x1b[0;8;104;116;116;112;58;47;47;120mlink\x1b[0m", n);
}

test "links: only web links are kept, and a colour reset inside one does not close it" {
    const pal = testPal();
    const n = try normalize(testing.allocator, "\x1b]8;id=1;http://x\x07a\x1b[1mb\x1b[0mc\x1b]8;;\x07d\x1b]8;;javascript:1\x07e\x1b]8;;file:///x\x07f", &pal);
    defer testing.allocator.free(n);
    const l = ";8;104;116;116;112;58;47;47;120m";
    try testing.expectEqualStrings("\x1b[0" ++ l ++ "a\x1b[0;1" ++ l ++ "b\x1b[0" ++ l ++ "c\x1b[0mdef", n);
}

test "lastRows" {
    try testing.expectEqualStrings("b\nc", lastRows("a\nb\nc", 2));
    try testing.expectEqualStrings("a\nb\nc", lastRows("a\nb\nc", 3));
    try testing.expectEqualStrings("a\nb\nc", lastRows("a\nb\nc", 0));
    try testing.expectEqualStrings("", lastRows("", 2));
}

test "unsafe bytes never reach the phone: controls, other CSI and a cut sequence" {
    const pal = testPal();
    const n = try normalize(testing.allocator, "a\x07b\x00c\x1b[31;1Hd\x1b[?25le\x1b[3", &pal);
    defer testing.allocator.free(n);
    try testing.expectEqualStrings("abcde", n);
}

test "viewport keeps the visible rows of a dump with history and checks them against the plain read" {
    const pal = testPal();
    const vt = "old1\r\nold2\r\n\x1b[31mred line\x1b[0m\r\nplain\r\n\r\n";
    const v = (try viewport(testing.allocator, vt, "red line\nplain\n\n", &pal)).?;
    defer v.deinit(testing.allocator);
    try testing.expectEqualStrings("\x1b[0;38;2;204;0;0mred line\x1b[0m\nplain", v.screen);
    try testing.expectEqualStrings("old1\nold2", v.hist);
    // A cleared screen: everything is above it.
    const e = (try viewport(testing.allocator, vt, "\n\n", &pal)).?;
    defer e.deinit(testing.allocator);
    try testing.expectEqualStrings("", e.screen);
    try testing.expectEqualStrings("old1\nold2\n\x1b[0;38;2;204;0;0mred line\x1b[0m\nplain", e.hist);
    // A screen that differs from the plain read is not used.
    try testing.expect((try viewport(testing.allocator, vt, "other\nplain", &pal)) == null);
    // Fewer rows in the dump than the plain read has.
    try testing.expect((try viewport(testing.allocator, "x", "a\nb\nc", &pal)) == null);
}

test "strip removes only SGR" {
    const s = try strip(testing.allocator, "\x1b[0;1mhi\x1b[0m there");
    defer testing.allocator.free(s);
    try testing.expectEqualStrings("hi there", s);
}

test "colon sub-parameters: underline styles are not italic, colon colours keep their components" {
    const pal = testPal();
    // 4:3 is a curly underline: underline only. 4:0 turns it off.
    const a = try normalize(testing.allocator, "\x1b[4:3mx\x1b[4:0my", &pal);
    defer testing.allocator.free(a);
    try testing.expectEqualStrings("\x1b[0;4mx\x1b[0my", a);
    // 38:2::r:g:b (empty colour-space field), 38:2:r:g:b and 48:5:n.
    const b = try normalize(testing.allocator, "\x1b[38:2::10:20:30mx\x1b[38:2:1:2:3;48:5:196my", &pal);
    defer testing.allocator.free(b);
    try testing.expect(std.mem.indexOf(u8, b, "38;2;10;20;30") != null);
    try testing.expect(std.mem.indexOf(u8, b, "38;2;1;2;3;48;2;255;0;0") != null);
}

test "256-colour and truecolour: indexed ones use the theme and the cube, out-of-range values clamp, short forms are ignored" {
    var th = Theme{};
    th.ansi[9] = .{ 9, 9, 9 };
    const pal = fullPalette(&th);
    const a = try normalize(testing.allocator, "\x1b[38;5;9mA\x1b[38;5;196mB\x1b[38;5;300mC\x1b[38;2;1;2;3mD\x1b[38;2;1;2mE", &pal);
    defer testing.allocator.free(a);
    try testing.expect(std.mem.indexOf(u8, a, "38;2;9;9;9m" ++ "A") != null);
    try testing.expect(std.mem.indexOf(u8, a, "38;2;255;0;0mB") != null);
    try testing.expect(std.mem.indexOf(u8, a, "38;2;238;238;238mC") != null); // 300 clamps to 255 (the last grey)
    try testing.expect(std.mem.indexOf(u8, a, "38;2;1;2;3mD") != null);
    // `38;2;1;2` is too short: the colour is dropped, not shifted into the next parameter.
    try testing.expect(std.mem.indexOf(u8, a, "mE") != null and std.mem.indexOf(u8, a, "38;2;1;2m") == null);
}

test "malformed input: many parameters, a trailing ESC, an unterminated OSC or CSI, control bytes" {
    const pal = testPal();
    var many: [200]u8 = undefined;
    var n: usize = 0;
    many[n] = 0x1b;
    many[n + 1] = '[';
    n += 2;
    for (0..60) |_| {
        many[n] = '1';
        many[n + 1] = ';';
        n += 2;
    }
    many[n] = 'm';
    n += 1;
    const a = try normalize(testing.allocator, many[0..n], &pal);
    testing.allocator.free(a);
    for ([_][]const u8{ "abc\x1b", "abc\x1b]0;title with no end", "abc\x1b[38;2;1", "a\x1bPdcs\x1b", "\x1b[", "\x1b" }) |bad| {
        const r = try normalize(testing.allocator, bad, &pal);
        defer testing.allocator.free(r);
        try testing.expect(std.mem.indexOfScalar(u8, r, 0x1b) == null or std.mem.startsWith(u8, r, "abc") or r.len == 0);
    }
    const c = try normalize(testing.allocator, "a\x00b\x07c\x7fd", &pal);
    defer testing.allocator.free(c);
    try testing.expectEqualStrings("abcd", c);
}

test "output is capped: ESC[1000C repeated stops with an error" {
    const pal = testPal();
    const chunk = "\x1b[1000C";
    const input = try testing.allocator.alloc(u8, chunk.len * 6000);
    defer testing.allocator.free(input);
    for (0..6000) |i| @memcpy(input[i * chunk.len ..][0..chunk.len], chunk);
    try testing.expectError(error.TooLarge, normalize(testing.allocator, input, &pal));
}

test "a soft-wrapped line in the dump is cut back into the plain read's rows, keeping each row's colours" {
    const pal = testPal();
    // The dump holds one 12-column line in red then green; the terminal is 5 columns wide, so the plain read has three rows.
    const vt = "top\r\n\x1b[31mabcde\x1b[32mfghij\x1b[0mkl\r\nlast\r\n";
    const plain = "top\nabcde\nfghij\nkl\nlast";
    const v = (try viewport(testing.allocator, vt, plain, &pal)).?;
    defer v.deinit(testing.allocator);
    try testing.expectEqualStrings("", v.hist);
    var it = std.mem.splitScalar(u8, v.screen, '\n');
    var n: usize = 0;
    while (it.next()) |r| : (n += 1) {
        const s = try strip(testing.allocator, r);
        defer testing.allocator.free(s);
        try testing.expectEqualStrings(std.mem.trimEnd(u8, (&[_][]const u8{ "top", "abcde", "fghij", "kl", "last" })[n], " "), s);
        if (n == 1) try testing.expect(std.mem.indexOf(u8, r, "\x1b[0;38;2;204;0;0mabcde\x1b[0m") != null);
        if (n == 2) try testing.expect(std.mem.indexOf(u8, r, "\x1b[0;38;2;78;154;6mfghij\x1b[0m") != null); // pen carried over the cut
    }
    try testing.expectEqual(@as(usize, 5), n);
    // A tail of a line that started above the screen.
    const vt2 = "old\r\nxxxxxabcdefghij\r\nend\r\n";
    const v2 = (try viewport(testing.allocator, vt2, "abcde\nfghij\nend", &pal)).?;
    defer v2.deinit(testing.allocator);
    try testing.expectEqualStrings("abcde\nfghij\nend", v2.screen);
    try testing.expectEqualStrings("old\nxxxxx", v2.hist);
}
