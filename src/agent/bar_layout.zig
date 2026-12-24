//! Layout of the strip under a terminal: the agent bar while an agent runs in it, else the buttons that start one. One line of
//! controls on the left, one on the right. When the window narrows, what the "Agent actions" menu also holds leaves first: the mode,
//! the login and the queue mark, then the word "Context", then the meter. Pure: the UI measures text and passes widths.
const std = @import("std");
const look = @import("../ui/look.zig");

pub const Part = enum { account, model, mode, notice, claude, kiro, codex, start, queue, context, stop, more, branch };
const n_parts = @typeInfo(Part).@"enum".field_names.len;

/// The first of these stand at the left end, the rest at the right end.
const first_right = Part.queue;

pub const Input = struct {
    /// Width of each part, 0 when it is not there.
    w: [n_parts]f64 = @splat(0),
    /// The meter without the word "Context".
    context_short: f64 = 0,

    pub fn set(self: *Input, p: Part, width: f64) void {
        self.w[@backingInt(p)] = width;
    }
};

pub const Placed = struct { part: Part, x: f64, w: f64 };

pub const Plan = struct {
    items: [n_parts]Placed = undefined,
    n: usize = 0,
    /// The meter shows without its word.
    short: bool = false,

    pub fn find(self: *const Plan, p: Part) ?Placed {
        for (self.items[0..self.n]) |it| if (it.part == p) return it;
        return null;
    }

    pub fn at(self: *const Plan, x: f64) ?usize {
        for (self.items[0..self.n], 0..) |it, i| if (x >= it.x and x < it.x + it.w) return i;
        return null;
    }
};

/// The order in which parts leave. The model, Stop, the actions and the start buttons stay.
const leave = [_]Part{ .branch, .queue, .account, .mode };

/// Places the parts of `in` in a strip `avail` wide. A notice takes what is left between the two ends, and is cut to it.
pub fn plan(avail: f64, in_: Input, gap: f64, pad: f64, pad_right: f64) Plan {
    var in = in_;
    const notice = in.w[@backingInt(Part.notice)];
    in.set(.notice, 0);
    var out = Plan{};
    const fits = struct {
        fn f(i: *const Input, room: f64, g: f64) bool {
            var sum: f64 = 0;
            for (i.w) |w| if (w > 0) {
                sum += w + g;
            };
            return sum <= room;
        }
    }.f;
    const room = avail - pad - pad_right;
    for (leave) |p| if (!fits(&in, room, gap)) in.set(p, 0);
    if (!fits(&in, room, gap) and in.w[@backingInt(Part.context)] > 0) {
        in.set(.context, in.context_short);
        out.short = true;
    }
    if (!fits(&in, room, gap)) in.set(.context, 0);

    var right_w: f64 = 0;
    for (in.w[@backingInt(first_right)..]) |w| if (w > 0) {
        right_w += w + gap;
    };
    var x = pad;
    for (in.w, 0..) |w, i| {
        if (i == @backingInt(first_right)) {
            const start = @max(x, avail - pad_right - right_w + gap);
            const left = start - x - gap;
            if (notice > 0 and left > 40) {
                out.items[out.n] = .{ .part = .notice, .x = x, .w = @min(notice, left) };
                out.n += 1;
            }
            x = start;
        }
        if (w <= 0) continue;
        out.items[out.n] = .{ .part = @fromBackingInt(@intCast(i)), .x = x, .w = w };
        out.n += 1;
        x += w + gap;
    }
    return out;
}

/// "Opus 5.6" for "claude-opus-5-6", "us.anthropic.claude-sonnet-4-5-20250929-v1:0" or "claude-3-5-sonnet-20241022"; "Opus" for
/// "opus". A name that is already written for people, and any other maker's id, stays as it is.
pub fn friendlyModel(buf: []u8, id: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, id, "claude-");
    const body = if (at) |i| id[i + "claude-".len ..] else id;
    if (at == null) for (body) |c| if (!std.ascii.isLower(c)) return id;
    var family: []const u8 = "";
    var ver: [2][]const u8 = undefined;
    var nv: usize = 0;
    var it = std.mem.tokenizeAny(u8, body, "-[:");
    while (it.next()) |tok| {
        if (std.ascii.isDigit(tok[0])) {
            // Eight digits are the date of the release.
            if (tok.len <= 3 and nv < ver.len) {
                ver[nv] = tok;
                nv += 1;
            }
        } else if (family.len == 0 and std.ascii.isAlphabetic(tok[0])) family = tok;
    }
    if (family.len == 0) return id;
    var w = std.Io.Writer.fixed(buf);
    w.print("{c}{s}", .{ std.ascii.toUpper(family[0]), family[1..] }) catch return id;
    for (ver[0..nv], 0..) |v, i| w.print("{s}{s}", .{ if (i == 0) " " else ".", v }) catch return id;
    return w.buffered();
}

const t = std.testing;

fn sample() Input {
    var i = Input{ .context_short = 92 };
    i.set(.model, 90);
    i.set(.mode, 100);
    i.set(.context, 146);
    i.set(.stop, 26);
    i.set(.more, 26);
    return i;
}

test "the model and the mode are at the left end, the meter and the buttons at the right end" {
    const p = plan(900, sample(), 6, 10, 6);
    try t.expectEqual(@as(usize, 5), p.n);
    try t.expectEqual(@as(f64, 10), p.find(.model).?.x);
    try t.expectEqual(@as(f64, 106), p.find(.mode).?.x);
    const last = p.find(.more).?;
    try t.expectEqual(@as(f64, 900 - 6), last.x + last.w);
    try t.expectEqual(@as(?usize, 0), p.at(20));
    try t.expectEqual(@as(?usize, null), p.at(400));
}

test "a narrow bar loses the mode, then the word Context, then the meter" {
    const all = plan(440, sample(), 6, 10, 6);
    try t.expect(all.find(.mode) != null and !all.short);
    const no_mode = plan(330, sample(), 6, 10, 6);
    try t.expect(no_mode.find(.mode) == null and !no_mode.short);
    const short = plan(280, sample(), 6, 10, 6);
    try t.expect(short.short);
    try t.expectEqual(@as(f64, 92), short.find(.context).?.w);
    const least = plan(180, sample(), 6, 10, 6);
    try t.expectEqual(@as(usize, 3), least.n);
    // Nothing overlaps at any width.
    var w: f64 = 180;
    while (w < 900) : (w += 7) {
        const p = plan(w, sample(), 6, 10, 6);
        for (p.items[1..p.n], p.items[0 .. p.n - 1]) |b, a| try t.expect(a.x + a.w <= b.x);
        try t.expect(p.items[p.n - 1].x + p.items[p.n - 1].w <= w);
    }
}

test "a notice takes the middle and is cut to it; the branch of a shell leaves first" {
    var i = sample();
    i.set(.notice, 900);
    const p = plan(700, i, 6, 10, 6);
    const n = p.find(.notice).?;
    try t.expect(n.x + n.w <= p.find(.context).?.x);
    var s = Input{};
    s.set(.claude, 100);
    s.set(.kiro, 90);
    s.set(.branch, 80);
    try t.expect(plan(600, s, 6, 10, 6).find(.branch) != null);
    try t.expect(plan(220, s, 6, 10, 6).find(.branch) == null);
}

test "a model's id reads as its name" {
    var b: [64]u8 = undefined;
    const e = t.expectEqualStrings;
    try e("Opus 5.6", friendlyModel(&b, "claude-opus-5-6"));
    try e("Opus 5.6", friendlyModel(&b, "claude-opus-5-6[1m]"));
    try e("Sonnet 4.5", friendlyModel(&b, "us.anthropic.claude-sonnet-4-5-20250929-v1:0"));
    try e("Sonnet 3.5", friendlyModel(&b, "claude-3-5-sonnet-20241022"));
    try e("Sonnet 4.5", friendlyModel(&b, "claude-sonnet-4.5"));
    try e("Fable 5.2", friendlyModel(&b, "claude-fable-5-2"));
    try e("Opus", friendlyModel(&b, "opus"));
    try e("Opus 4.1", friendlyModel(&b, "Opus 4.1"));
    try e("gpt-5-codex", friendlyModel(&b, "gpt-5-codex"));
}
