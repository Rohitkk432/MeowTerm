//! A QR code encoder for the pairing card: byte mode, error correction level L, versions 1 to 10 (up to 271 bytes).
//! Pure Zig. The algorithm follows ISO/IEC 18004 (Reed-Solomon over GF(256) with 0x11D, the eight masks, format and
//! version information with BCH codes). A pairing link is about 100 bytes, so version 6 or 7 is the most it needs.
const std = @import("std");

pub const max_version = 10;
pub const max_size = 17 + 4 * max_version;

const Spec = struct { ec: u8, g1_blocks: u8, g1_data: u8, g2_blocks: u8, g2_data: u8 };

// Level L, versions 1..10: error correction codewords per block and the block layout.
const specs = [max_version]Spec{
    .{ .ec = 7, .g1_blocks = 1, .g1_data = 19, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 10, .g1_blocks = 1, .g1_data = 34, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 15, .g1_blocks = 1, .g1_data = 55, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 20, .g1_blocks = 1, .g1_data = 80, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 26, .g1_blocks = 1, .g1_data = 108, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 18, .g1_blocks = 2, .g1_data = 68, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 20, .g1_blocks = 2, .g1_data = 78, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 24, .g1_blocks = 2, .g1_data = 97, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 30, .g1_blocks = 2, .g1_data = 116, .g2_blocks = 0, .g2_data = 0 },
    .{ .ec = 18, .g1_blocks = 2, .g1_data = 68, .g2_blocks = 2, .g2_data = 69 },
};

const align_pos = [max_version][]const u8{ &.{}, &.{ 6, 18 }, &.{ 6, 22 }, &.{ 6, 26 }, &.{ 6, 30 }, &.{ 6, 34 }, &.{ 6, 22, 38 }, &.{ 6, 24, 42 }, &.{ 6, 26, 46 }, &.{ 6, 28, 50 } };

pub const Qr = struct {
    size: usize = 0,
    dark: [max_size * max_size]bool = @splat(false),

    pub fn get(self: *const Qr, x: usize, y: usize) bool {
        return self.dark[y * max_size + x];
    }
};

fn dataCw(s: Spec) usize {
    return @as(usize, s.g1_blocks) * s.g1_data + @as(usize, s.g2_blocks) * s.g2_data;
}

/// Bytes that fit in version `v` (1-based) at level L.
pub fn capacity(v: usize) usize {
    const bits = dataCw(specs[v - 1]) * 8 - 4 - (if (v >= 10) @as(usize, 16) else 8);
    return bits / 8;
}

fn gfMul(x: u8, y: u8) u8 {
    var z: u8 = 0;
    var i: i32 = 7;
    while (i >= 0) : (i -= 1) {
        const sh: u3 = @intCast(i);
        const hi: u8 = if (z & 0x80 != 0) 0x1D else 0;
        z = (z << 1) ^ hi;
        if ((y >> sh) & 1 != 0) z ^= x;
    }
    return z;
}

fn rsDivisor(out: []u8) void {
    const degree = out.len;
    @memset(out, 0);
    out[degree - 1] = 1;
    var root: u8 = 1;
    for (0..degree) |_| {
        for (0..degree) |j| {
            out[j] = gfMul(out[j], root);
            if (j + 1 < degree) out[j] ^= out[j + 1];
        }
        root = gfMul(root, 2);
    }
}

fn rsRemainder(data: []const u8, divisor: []const u8, out: []u8) void {
    @memset(out, 0);
    for (data) |b| {
        const factor = b ^ out[0];
        std.mem.copyForwards(u8, out[0 .. out.len - 1], out[1..]);
        out[out.len - 1] = 0;
        for (out, divisor) |*o, d| o.* ^= gfMul(d, factor);
    }
}

const Bits = struct {
    buf: [400]u8 = @splat(0),
    n: usize = 0,
    fn put(self: *Bits, value: u32, count: u6) void {
        var i: i32 = @as(i32, count) - 1;
        while (i >= 0) : (i -= 1) {
            const bit: u8 = @intCast((value >> @intCast(i)) & 1);
            self.buf[self.n >> 3] |= bit << @intCast(7 - (self.n & 7));
            self.n += 1;
        }
    }
};

const Builder = struct {
    q: *Qr,
    func: [max_size * max_size]bool = @splat(false),
    size: usize,

    fn set(self: *Builder, x: usize, y: usize, dark: bool) void {
        self.q.dark[y * max_size + x] = dark;
        self.func[y * max_size + x] = true;
    }

    fn finder(self: *Builder, cx: i32, cy: i32) void {
        var dy: i32 = -4;
        while (dy <= 4) : (dy += 1) {
            var dx: i32 = -4;
            while (dx <= 4) : (dx += 1) {
                const x = cx + dx;
                const y = cy + dy;
                if (x < 0 or y < 0 or x >= self.size or y >= self.size) continue;
                const dist = @max(@abs(dx), @abs(dy));
                self.set(@intCast(x), @intCast(y), dist != 2 and dist != 4);
            }
        }
    }

    fn alignment(self: *Builder, cx: usize, cy: usize) void {
        var dy: i32 = -2;
        while (dy <= 2) : (dy += 1) {
            var dx: i32 = -2;
            while (dx <= 2) : (dx += 1) {
                const x: usize = @intCast(@as(i32, @intCast(cx)) + dx);
                const y: usize = @intCast(@as(i32, @intCast(cy)) + dy);
                self.set(x, y, @max(@abs(dx), @abs(dy)) != 1);
            }
        }
    }

    fn formatBits(self: *Builder, mask: u3) void {
        const data: u32 = (@as(u32, 1) << 3) | mask; // level L is 01
        var rem: u32 = data;
        for (0..10) |_| rem = (rem << 1) ^ ((rem >> 9) * 0x537);
        const bits = ((data << 10) | rem) ^ 0x5412;
        const b = struct {
            fn at(v: u32, i: usize) bool {
                return (v >> @intCast(i)) & 1 != 0;
            }
        }.at;
        const s = self.size;
        for (0..6) |i| self.set(8, i, b(bits, i));
        self.set(8, 7, b(bits, 6));
        self.set(8, 8, b(bits, 7));
        self.set(7, 8, b(bits, 8));
        for (9..15) |i| self.set(14 - i, 8, b(bits, i));
        for (0..8) |i| self.set(s - 1 - i, 8, b(bits, i));
        for (8..15) |i| self.set(8, s - 15 + i, b(bits, i));
        self.set(8, s - 8, true);
    }
};

fn maskBit(m: u3, x: usize, y: usize) bool {
    return switch (m) {
        0 => (x + y) % 2 == 0,
        1 => y % 2 == 0,
        2 => x % 3 == 0,
        3 => (x + y) % 3 == 0,
        4 => (x / 3 + y / 2) % 2 == 0,
        5 => x * y % 2 + x * y % 3 == 0,
        6 => (x * y % 2 + x * y % 3) % 2 == 0,
        7 => ((x + y) % 2 + x * y % 3) % 2 == 0,
    };
}

fn penalty(q: *const Qr) u32 {
    const n = q.size;
    var p: u32 = 0;
    // Runs of five or more in rows and columns.
    for (0..2) |dir| {
        for (0..n) |a| {
            var run: u32 = 1;
            var prev = if (dir == 0) q.get(0, a) else q.get(a, 0);
            for (1..n) |b| {
                const cur = if (dir == 0) q.get(b, a) else q.get(a, b);
                if (cur == prev) {
                    run += 1;
                    if (run == 5) p += 3 else if (run > 5) p += 1;
                } else {
                    run = 1;
                    prev = cur;
                }
            }
        }
    }
    // 2 by 2 blocks of one colour.
    for (0..n - 1) |y| for (0..n - 1) |x| {
        const c = q.get(x, y);
        if (c == q.get(x + 1, y) and c == q.get(x, y + 1) and c == q.get(x + 1, y + 1)) p += 3;
    };
    // The finder-like pattern 1:1:3:1:1 with four light modules at one side.
    const pat_a = [11]bool{ true, false, true, true, true, false, true, false, false, false, false };
    for (0..2) |dir| {
        for (0..n) |a| {
            if (n < 11) break;
            for (0..n - 10) |b| {
                var ma = true;
                var mb = true;
                for (0..11) |k| {
                    const v = if (dir == 0) q.get(b + k, a) else q.get(a, b + k);
                    if (v != pat_a[k]) ma = false;
                    if (v != pat_a[10 - k]) mb = false;
                }
                if (ma) p += 40;
                if (mb) p += 40;
            }
        }
    }
    // Balance of dark and light.
    var dark: usize = 0;
    for (0..n) |y| for (0..n) |x| {
        dark += @intFromBool(q.get(x, y));
    };
    const total = n * n;
    const pct10 = dark * 200 / total; // twice the percent
    const dev = if (pct10 > 100) pct10 - 100 else 100 - pct10;
    p += @as(u32, @intCast(dev / 10)) * 10;
    return p;
}

/// The code for `data`, or null when it does not fit in version 10.
pub fn encode(data: []const u8) ?Qr {
    var v: usize = 1;
    while (v <= max_version and capacity(v) < data.len) v += 1;
    if (v > max_version) return null;
    const spec = specs[v - 1];
    const ndata = dataCw(spec);
    var bits = Bits{};
    bits.put(0b0100, 4);
    bits.put(@intCast(data.len), if (v >= 10) 16 else 8);
    for (data) |b| bits.put(b, 8);
    const cap_bits = ndata * 8;
    bits.put(0, @intCast(@min(4, cap_bits - bits.n)));
    if (bits.n % 8 != 0) bits.put(0, @intCast(8 - bits.n % 8));
    var pad: u8 = 0xEC;
    while (bits.n < cap_bits) : (pad ^= 0xEC ^ 0x11) bits.put(pad, 8);

    // Blocks, their error correction, and the interleave.
    const nblocks: usize = spec.g1_blocks + spec.g2_blocks;
    var divisor: [30]u8 = undefined;
    rsDivisor(divisor[0..spec.ec]);
    var ecs: [4][30]u8 = undefined;
    var starts: [4]usize = undefined;
    var lens: [4]usize = undefined;
    var off: usize = 0;
    for (0..nblocks) |bi| {
        const len: usize = if (bi < spec.g1_blocks) spec.g1_data else spec.g2_data;
        starts[bi] = off;
        lens[bi] = len;
        rsRemainder(bits.buf[off .. off + len], divisor[0..spec.ec], ecs[bi][0..spec.ec]);
        off += len;
    }
    var all: [400]u8 = undefined;
    var n: usize = 0;
    const maxlen: usize = @max(spec.g1_data, spec.g2_data);
    for (0..maxlen) |i| for (0..nblocks) |bi| {
        if (i < lens[bi]) {
            all[n] = bits.buf[starts[bi] + i];
            n += 1;
        }
    };
    for (0..spec.ec) |i| for (0..nblocks) |bi| {
        all[n] = ecs[bi][i];
        n += 1;
    };

    var q = Qr{ .size = 17 + 4 * v };
    var b = Builder{ .q = &q, .size = q.size };
    const s = q.size;
    // Timing patterns, finders with their separators, alignment patterns, then the reserved format areas.
    for (0..s) |i| {
        b.set(6, i, i % 2 == 0);
        b.set(i, 6, i % 2 == 0);
    }
    b.finder(3, 3);
    b.finder(@intCast(s - 4), 3);
    b.finder(3, @intCast(s - 4));
    const ap = align_pos[v - 1];
    for (ap, 0..) |cy, iy| for (ap, 0..) |cx, ix| {
        const corner = (ix == 0 and iy == 0) or (ix == 0 and iy == ap.len - 1) or (ix == ap.len - 1 and iy == 0);
        if (!corner) b.alignment(cx, cy);
    };
    b.formatBits(0);
    if (v >= 7) {
        var rem: u32 = @intCast(v);
        for (0..12) |_| rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
        const vb = (@as(u32, @intCast(v)) << 12) | rem;
        for (0..18) |i| {
            const bit = (vb >> @intCast(i)) & 1 != 0;
            const a = s - 11 + i % 3;
            const c = i / 3;
            b.set(a, c, bit);
            b.set(c, a, bit);
        }
    }

    // The data, in the zigzag order.
    var bi: usize = 0;
    var right: i32 = @intCast(s - 1);
    while (right >= 1) : (right -= 2) {
        if (right == 6) right = 5;
        for (0..s) |vert| {
            for (0..2) |j| {
                const x: usize = @intCast(right - @as(i32, @intCast(j)));
                const upward = ((right + 1) & 2) == 0;
                const y = if (upward) s - 1 - vert else vert;
                if (!b.func[y * max_size + x] and bi < n * 8) {
                    q.dark[y * max_size + x] = (all[bi >> 3] >> @intCast(7 - (bi & 7))) & 1 != 0;
                    bi += 1;
                }
            }
        }
    }

    // Pick the mask with the lowest penalty.
    var best: u3 = 0;
    var best_p: u32 = std.math.maxInt(u32);
    var m: u4 = 0;
    while (m < 8) : (m += 1) {
        const mk: u3 = @intCast(m);
        applyMask(&q, &b, mk);
        b.formatBits(mk);
        const p = penalty(&q);
        if (p < best_p) {
            best_p = p;
            best = mk;
        }
        applyMask(&q, &b, mk); // undo
    }
    applyMask(&q, &b, best);
    b.formatBits(best);
    return q;
}

fn applyMask(q: *Qr, b: *const Builder, m: u3) void {
    for (0..q.size) |y| for (0..q.size) |x| {
        if (!b.func[y * max_size + x] and maskBit(m, x, y)) q.dark[y * max_size + x] = !q.dark[y * max_size + x];
    };
}

test "capacity table: 17 bytes in version 1, 271 in version 10" {
    try std.testing.expectEqual(@as(usize, 17), capacity(1));
    try std.testing.expectEqual(@as(usize, 32), capacity(2));
    try std.testing.expectEqual(@as(usize, 106), capacity(5));
    try std.testing.expectEqual(@as(usize, 134), capacity(6));
    try std.testing.expectEqual(@as(usize, 271), capacity(10));
}

test "Reed-Solomon: the known 'HELLO WORLD' level M sample has these 10 check bytes" {
    // From the ISO sample: data codewords 32 91 11 120 209 114 220 77 67 64 236 17 236 17 236 17, 10 check codewords.
    const data = [_]u8{ 32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17 };
    var div: [10]u8 = undefined;
    rsDivisor(&div);
    var ec: [10]u8 = undefined;
    rsRemainder(&data, &div, &ec);
    try std.testing.expectEqualSlices(u8, &.{ 196, 35, 39, 119, 235, 215, 231, 226, 93, 23 }, &ec);
}

test "a short text is a 21 by 21 code with intact finders, timing and a valid format word" {
    const q = encode("hello").?;
    try std.testing.expectEqual(@as(usize, 21), q.size);
    // Finder centre and ring.
    try std.testing.expect(q.get(3, 3) and q.get(0, 0) and q.get(6, 6) and !q.get(1, 1) and q.get(2, 2));
    try std.testing.expect(q.get(17, 3) and q.get(3, 17));
    // Timing pattern.
    for (8..13) |i| try std.testing.expectEqual(i % 2 == 0, q.get(i, 6));
    // Format word read from the first copy: BCH remainder is zero.
    var f: u32 = 0;
    const xs = [_][2]usize{ .{ 8, 0 }, .{ 8, 1 }, .{ 8, 2 }, .{ 8, 3 }, .{ 8, 4 }, .{ 8, 5 }, .{ 8, 7 }, .{ 8, 8 }, .{ 7, 8 }, .{ 5, 8 }, .{ 4, 8 }, .{ 3, 8 }, .{ 2, 8 }, .{ 1, 8 }, .{ 0, 8 } };
    for (xs, 0..) |c, i| f |= @as(u32, @intFromBool(q.get(c[0], c[1]))) << @intCast(i);
    f ^= 0x5412;
    var rem = f;
    var i: u5 = 14;
    while (i >= 10) : (i -= 1) {
        if ((rem >> i) & 1 != 0) rem ^= @as(u32, 0x537) << (i - 10);
    }
    try std.testing.expectEqual(@as(u32, 0), rem & 0x3ff);
    try std.testing.expectEqual(@as(u32, 1), f >> 13); // level L
    // The dark module.
    try std.testing.expect(q.get(8, 21 - 8));
}

test "a pairing link of about 100 bytes gets a larger version, 300 bytes do not fit" {
    var buf: [120]u8 = @splat('a');
    const q = encode(&buf).?;
    try std.testing.expectEqual(@as(usize, 17 + 4 * 6), q.size);
    const big: [300]u8 = @splat('b');
    try std.testing.expect(encode(&big) == null);
}
