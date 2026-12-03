//! A small backtracking regular expression engine over UTF-8 bytes, for the editor's find bar and the
//! project search (Kore uses `NSRegularExpression`; Zig's standard library has none). Pure Zig.
//!
//! Supported (the part of ICU's syntax that find and search use): literals and escapes (`\n \t \r \f \v
//! \xHH \x{H..} \uHHHH`), `.` (not a newline), classes `[a-z] [^..]` with `\d \w \s` inside, `\d \D \w \W \s
//! \S`, anchors `^ $ \A \z \Z \b \B`, groups `( )` `(?: )`, lookahead `(?= )` `(?! )`, alternation, the
//! quantifiers `* + ? {n} {n,} {n,m}` with a lazy `?`, backreferences `\1` to `\9`, and a leading `(?i)`.
//! shortcut: no lookbehind, no possessive quantifiers, no named groups, no Unicode properties; case folding
//! is ASCII only. `^` and `$` match at the ends of the text (ICU's default); the search runs line by line.
const std = @import("std");

pub const Error = error{ Invalid, TooBig, OutOfMemory };

pub const max_groups = 20;
const max_marks = 24;
const max_slots = 2 * max_groups + max_marks;
const max_prog = 20_000;
/// Steps one attempt may take before it gives up (a pattern like `(a+)+b` on a long line), plus 16 a byte.
const step_limit: usize = 1_000_000;

pub const Options = struct { case_insensitive: bool = false };

const Op = enum { char, any, set, split, jmp, save, bot, eot, eot_nl, wordb, nwordb, backref, look, mark, check, match };
const Inst = struct { op: Op, a: u32 = 0, b: u32 = 0 };

const Item = union(enum) { range: [2]u21, digit, ndigit, word, nword, space, nspace };
const Set = struct { items: []Item, negate: bool };

// Parsing

const Node = union(enum) {
    empty,
    char: u21,
    any,
    set: u32,
    cat: []const *Node,
    alt: []const *Node,
    group: struct { index: u32, child: *Node },
    repeat: struct { child: *Node, min: u32, max: ?u32, lazy: bool },
    assert: Op,
    backref: u32,
    look: struct { child: *Node, neg: bool },
};

const Parser = struct {
    src: []const u8,
    i: usize = 0,
    arena: std.mem.Allocator,
    sets: std.ArrayList(Set) = .empty,
    gpa: std.mem.Allocator,
    ngroups: u32 = 1,
    icase: bool,

    fn peek(self: *Parser) ?u8 {
        return if (self.i < self.src.len) self.src[self.i] else null;
    }

    fn eat(self: *Parser, c: u8) bool {
        if (self.peek() == c) {
            self.i += 1;
            return true;
        }
        return false;
    }

    fn node(self: *Parser, n: Node) Error!*Node {
        const p = try self.arena.create(Node);
        p.* = n;
        return p;
    }

    fn alt(self: *Parser, depth: u32) Error!*Node {
        if (depth > 200) return error.Invalid;
        var branches: std.ArrayList(*Node) = .empty;
        try branches.append(self.arena, try self.cat(depth));
        while (self.eat('|')) try branches.append(self.arena, try self.cat(depth));
        if (branches.items.len == 1) return branches.items[0];
        return self.node(.{ .alt = branches.items });
    }

    fn cat(self: *Parser, depth: u32) Error!*Node {
        var parts: std.ArrayList(*Node) = .empty;
        while (self.peek()) |c| {
            if (c == '|' or c == ')') break;
            try parts.append(self.arena, try self.quantified(depth));
        }
        if (parts.items.len == 0) return self.node(.empty);
        if (parts.items.len == 1) return parts.items[0];
        return self.node(.{ .cat = parts.items });
    }

    fn quantified(self: *Parser, depth: u32) Error!*Node {
        const base = try self.atom(depth);
        const c = self.peek() orelse return base;
        var min: u32 = 0;
        var max: ?u32 = null;
        switch (c) {
            '*' => self.i += 1,
            '+' => {
                min = 1;
                self.i += 1;
            },
            '?' => {
                max = 1;
                self.i += 1;
            },
            '{' => {
                const r = self.braces() orelse return base;
                min = r[0];
                max = r[1];
            },
            else => return base,
        }
        if (max != null and max.? < min) return error.Invalid;
        if (min > 1000 or (max orelse 0) > 1000) return error.TooBig;
        const lazy = self.eat('?');
        // A second quantifier ("a**", "a++" possessive) is not supported.
        if (self.peek()) |n| if (n == '*' or n == '+') return error.Invalid;
        return self.node(.{ .repeat = .{ .child = base, .min = min, .max = max, .lazy = lazy } });
    }

    /// `{n}`, `{n,}`, `{n,m}` at the cursor; null (cursor unmoved) when it is a literal brace.
    fn braces(self: *Parser) ?struct { u32, ?u32 } {
        const start = self.i;
        self.i += 1;
        const a = self.number() orelse {
            self.i = start;
            return null;
        };
        var max: ?u32 = a;
        if (self.eat(',')) max = self.number();
        if (!self.eat('}')) {
            self.i = start;
            return null;
        }
        return .{ a, max };
    }

    fn number(self: *Parser) ?u32 {
        const s = self.i;
        var v: u32 = 0;
        while (self.peek()) |c| : (self.i += 1) {
            if (!std.ascii.isDigit(c)) break;
            v = std.math.mul(u32, v, 10) catch return null;
            v = std.math.add(u32, v, c - '0') catch return null;
        }
        return if (self.i == s) null else v;
    }

    fn atom(self: *Parser, depth: u32) Error!*Node {
        const c = self.src[self.i];
        switch (c) {
            '(' => {
                self.i += 1;
                if (self.eat('?')) {
                    if (self.eat(':')) return self.finishGroup(null, depth);
                    if (self.eat('=')) return self.finishLook(false, depth);
                    if (self.eat('!')) return self.finishLook(true, depth);
                    return error.Invalid;
                }
                if (self.ngroups >= max_groups) return error.TooBig;
                const idx = self.ngroups;
                self.ngroups += 1;
                return self.finishGroup(idx, depth);
            },
            '[' => return self.class(),
            '.' => {
                self.i += 1;
                return self.node(.any);
            },
            '^' => {
                self.i += 1;
                return self.node(.{ .assert = .bot });
            },
            '$' => {
                self.i += 1;
                return self.node(.{ .assert = .eot_nl });
            },
            '*', '+', '?' => return error.Invalid,
            '\\' => return self.escape(),
            else => {
                const cp, const n = decode(self.src, self.i);
                self.i += n;
                return self.node(.{ .char = cp });
            },
        }
    }

    fn finishGroup(self: *Parser, idx: ?u32, depth: u32) Error!*Node {
        const inner = try self.alt(depth + 1);
        if (!self.eat(')')) return error.Invalid;
        if (idx) |g| return self.node(.{ .group = .{ .index = g, .child = inner } });
        return inner;
    }

    fn finishLook(self: *Parser, neg: bool, depth: u32) Error!*Node {
        const inner = try self.alt(depth + 1);
        if (!self.eat(')')) return error.Invalid;
        return self.node(.{ .look = .{ .child = inner, .neg = neg } });
    }

    fn newSet(self: *Parser, items: []Item, negate: bool) Error!*Node {
        try self.sets.append(self.gpa, .{ .items = items, .negate = negate });
        return self.node(.{ .set = @intCast(self.sets.items.len - 1) });
    }

    fn classEscape(c: u8) ?Item {
        return switch (c) {
            'd' => .digit,
            'D' => .ndigit,
            'w' => .word,
            'W' => .nword,
            's' => .space,
            'S' => .nspace,
            else => null,
        };
    }

    fn simpleEscape(c: u8) ?u21 {
        return switch (c) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            'f' => 0x0C,
            'v' => 0x0B,
            'a' => 0x07,
            'e' => 0x1B,
            '0' => 0,
            else => null,
        };
    }

    /// `\xHH`, `\x{H..}`, `\uHHHH` after the letter has been read.
    fn hexEscape(self: *Parser, letter: u8) Error!u21 {
        var digits: []const u8 = undefined;
        if (letter == 'x' and self.peek() == '{') {
            const close = std.mem.indexOfScalarPos(u8, self.src, self.i, '}') orelse return error.Invalid;
            digits = self.src[self.i + 1 .. close];
            self.i = close + 1;
        } else {
            const n: usize = if (letter == 'x') 2 else 4;
            if (self.i + n > self.src.len) return error.Invalid;
            digits = self.src[self.i .. self.i + n];
            self.i += n;
        }
        const v = std.fmt.parseInt(u32, digits, 16) catch return error.Invalid;
        if (v > 0x10FFFF) return error.Invalid;
        return @intCast(v);
    }

    fn escape(self: *Parser) Error!*Node {
        self.i += 1;
        if (self.i >= self.src.len) return error.Invalid;
        const c = self.src[self.i];
        self.i += 1;
        if (classEscape(c)) |item| {
            const items = try self.arena.alloc(Item, 1);
            items[0] = item;
            return self.newSet(items, false);
        }
        switch (c) {
            'b' => return self.node(.{ .assert = .wordb }),
            'B' => return self.node(.{ .assert = .nwordb }),
            'A' => return self.node(.{ .assert = .bot }),
            'z' => return self.node(.{ .assert = .eot }),
            'Z' => return self.node(.{ .assert = .eot_nl }),
            'x', 'u' => return self.node(.{ .char = try self.hexEscape(c) }),
            '1'...'9' => {
                const g: u32 = c - '0';
                return self.node(.{ .backref = g });
            },
            else => {},
        }
        if (simpleEscape(c)) |cp| return self.node(.{ .char = cp });
        // An escaped letter that means nothing is an error, as in ICU; punctuation is itself.
        if (std.ascii.isAlphabetic(c)) return error.Invalid;
        self.i -= 1;
        const cp, const n = decode(self.src, self.i);
        self.i += n;
        return self.node(.{ .char = cp });
    }

    fn class(self: *Parser) Error!*Node {
        self.i += 1;
        const negate = self.eat('^');
        var items: std.ArrayList(Item) = .empty;
        var first = true;
        while (true) {
            const c = self.peek() orelse return error.Invalid;
            if (c == ']' and !first) {
                self.i += 1;
                break;
            }
            first = false;
            var lo: u21 = undefined;
            if (c == '\\') {
                self.i += 1;
                const e = self.peek() orelse return error.Invalid;
                self.i += 1;
                if (classEscape(e)) |item| {
                    try items.append(self.arena, item);
                    continue;
                }
                if (e == 'x' or e == 'u') {
                    lo = try self.hexEscape(e);
                } else if (simpleEscape(e)) |cp| {
                    lo = cp;
                } else if (e == 'b') {
                    lo = 0x08;
                } else {
                    self.i -= 1;
                    const cp, const n = decode(self.src, self.i);
                    self.i += n;
                    lo = cp;
                }
            } else {
                const cp, const n = decode(self.src, self.i);
                self.i += n;
                lo = cp;
            }
            var hi = lo;
            // A range: `a-z`; a "-" before "]" is a literal.
            if (self.peek() == '-' and self.i + 1 < self.src.len and self.src[self.i + 1] != ']') {
                self.i += 1;
                const h = self.src[self.i];
                if (h == '\\') {
                    self.i += 1;
                    const e = self.peek() orelse return error.Invalid;
                    self.i += 1;
                    if (e == 'x' or e == 'u') {
                        hi = try self.hexEscape(e);
                    } else if (simpleEscape(e)) |cp| {
                        hi = cp;
                    } else if (classEscape(e) != null) {
                        return error.Invalid;
                    } else {
                        self.i -= 1;
                        const cp, const n = decode(self.src, self.i);
                        self.i += n;
                        hi = cp;
                    }
                } else {
                    const cp, const n = decode(self.src, self.i);
                    self.i += n;
                    hi = cp;
                }
                if (hi < lo) return error.Invalid;
            }
            try items.append(self.arena, .{ .range = .{ lo, hi } });
        }
        return self.newSet(items.items, negate);
    }
};

/// The code point at `i` and how many bytes it takes. A byte that is not UTF-8 stands for itself.
fn decode(s: []const u8, i: usize) struct { u21, usize } {
    const b = s[i];
    if (b < 0x80) return .{ b, 1 };
    const n = std.unicode.utf8ByteSequenceLength(b) catch return .{ b, 1 };
    if (i + n > s.len) return .{ b, 1 };
    const cp = std.unicode.utf8Decode(s[i .. i + n]) catch return .{ b, 1 };
    return .{ cp, n };
}

fn nullable(n: *const Node) bool {
    return switch (n.*) {
        .empty, .assert, .look, .backref => true,
        .char, .any, .set => false,
        .cat => |parts| for (parts) |p| {
            if (!nullable(p)) break false;
        } else true,
        .alt => |parts| for (parts) |p| {
            if (nullable(p)) break true;
        } else false,
        .group => |g| nullable(g.child),
        .repeat => |r| r.min == 0 or nullable(r.child),
    };
}

// Compiling

pub const Regex = struct {
    gpa: std.mem.Allocator,
    prog: []Inst,
    sets: []Set,
    arena: std.heap.ArenaAllocator,
    ngroups: usize,
    nslots: usize,
    icase: bool,
    stack: std.ArrayList(Frame) = .empty,

    pub fn deinit(self: *Regex) void {
        self.gpa.free(self.prog);
        self.gpa.free(self.sets);
        self.stack.deinit(self.gpa);
        self.arena.deinit();
    }

    pub fn compile(gpa: std.mem.Allocator, pattern: []const u8, opts: Options) Error!Regex {
        var arena = std.heap.ArenaAllocator.init(gpa);
        errdefer arena.deinit();
        var src = pattern;
        var icase = opts.case_insensitive;
        if (std.mem.startsWith(u8, src, "(?i)")) {
            icase = true;
            src = src[4..];
        }
        var p = Parser{ .src = src, .arena = arena.allocator(), .gpa = gpa, .icase = icase };
        errdefer p.sets.deinit(gpa);
        const root = try p.alt(0);
        if (p.i != src.len) return error.Invalid;
        var c = Compiler{ .gpa = gpa, .groups = p.ngroups };
        errdefer c.code.deinit(gpa);
        try c.emit(.{ .op = .save, .a = 0 });
        try c.gen(root);
        try c.emit(.{ .op = .save, .a = 1 });
        try c.emit(.{ .op = .match });
        const sets = try p.sets.toOwnedSlice(gpa);
        errdefer gpa.free(sets);
        const prog = try c.code.toOwnedSlice(gpa);
        return .{
            .gpa = gpa,
            .prog = prog,
            .sets = sets,
            .arena = arena,
            .ngroups = p.ngroups,
            .nslots = 2 * p.ngroups + c.marks,
            .icase = icase,
        };
    }
};

const Compiler = struct {
    gpa: std.mem.Allocator,
    code: std.ArrayList(Inst) = .empty,
    groups: u32,
    marks: u32 = 0,

    fn emit(self: *Compiler, i: Inst) Error!void {
        if (self.code.items.len >= max_prog) return error.TooBig;
        try self.code.append(self.gpa, i);
    }

    fn pc(self: *const Compiler) u32 {
        return @intCast(self.code.items.len);
    }

    fn gen(self: *Compiler, n: *const Node) Error!void {
        switch (n.*) {
            .empty => {},
            .char => |c| try self.emit(.{ .op = .char, .a = c }),
            .any => try self.emit(.{ .op = .any }),
            .set => |s| try self.emit(.{ .op = .set, .a = s }),
            .cat => |parts| for (parts) |p| try self.gen(p),
            .alt => |parts| {
                var jumps: std.ArrayList(u32) = .empty;
                defer jumps.deinit(self.gpa);
                for (parts, 0..) |p, k| {
                    if (k + 1 < parts.len) {
                        const split = self.pc();
                        try self.emit(.{ .op = .split });
                        self.code.items[split].a = self.pc();
                        try self.gen(p);
                        try jumps.append(self.gpa, self.pc());
                        try self.emit(.{ .op = .jmp });
                        self.code.items[split].b = self.pc();
                    } else try self.gen(p);
                }
                for (jumps.items) |j| self.code.items[j].a = self.pc();
            },
            .group => |g| {
                try self.emit(.{ .op = .save, .a = 2 * g.index });
                try self.gen(g.child);
                try self.emit(.{ .op = .save, .a = 2 * g.index + 1 });
            },
            .assert => |op| try self.emit(.{ .op = op }),
            .backref => |g| {
                if (g >= self.groups) return error.Invalid;
                try self.emit(.{ .op = .backref, .a = g });
            },
            .look => |l| {
                const at = self.pc();
                try self.emit(.{ .op = .look, .b = @intFromBool(l.neg) });
                try self.gen(l.child);
                try self.emit(.{ .op = .match });
                self.code.items[at].a = self.pc();
            },
            .repeat => |r| try self.genRepeat(r.child, r.min, r.max, r.lazy),
        }
    }

    fn genRepeat(self: *Compiler, child: *const Node, min: u32, max: ?u32, lazy: bool) Error!void {
        var k: u32 = 0;
        while (k < min) : (k += 1) try self.gen(child);
        if (max) |m| {
            var splits: std.ArrayList(u32) = .empty;
            defer splits.deinit(self.gpa);
            var j: u32 = min;
            while (j < m) : (j += 1) {
                const s = self.pc();
                try self.emit(.{ .op = .split });
                try splits.append(self.gpa, s);
                if (lazy) self.code.items[s].b = self.pc() else self.code.items[s].a = self.pc();
                try self.gen(child);
            }
            for (splits.items) |s| {
                if (lazy) self.code.items[s].a = self.pc() else self.code.items[s].b = self.pc();
            }
            return;
        }
        // Unbounded: L1: split(body, out); body; jmp L1. A body that can match nothing is guarded by a mark
        // and a check, so `(a*)*` cannot loop without moving.
        const guard = nullable(child);
        const l1 = self.pc();
        try self.emit(.{ .op = .split });
        const body = self.pc();
        var slot: u32 = 0;
        if (guard) {
            if (self.marks >= max_marks) return error.TooBig;
            slot = 2 * max_groups + self.marks;
            self.marks += 1;
            try self.emit(.{ .op = .mark, .a = slot });
        }
        try self.gen(child);
        if (guard) try self.emit(.{ .op = .check, .a = slot });
        try self.emit(.{ .op = .jmp, .a = l1 });
        const out = self.pc();
        if (lazy) {
            self.code.items[l1].a = out;
            self.code.items[l1].b = body;
        } else {
            self.code.items[l1].a = body;
            self.code.items[l1].b = out;
        }
    }
};

// Matching

const Frame = union(enum) { branch: struct { pc: u32, pos: usize }, restore: struct { slot: u32, old: i64 } };

pub const Match = struct {
    start: usize,
    end: usize,
    /// Group spans (byte offsets), -1 when a group did not take part. Group 0 is the whole match.
    slots: [max_slots]i64,
    ngroups: usize,

    /// The text of group `g`, or null.
    pub fn group(self: *const Match, text: []const u8, g: usize) ?[]const u8 {
        if (g >= self.ngroups) return null;
        const a = self.slots[2 * g];
        const b = self.slots[2 * g + 1];
        if (a < 0 or b < a) return null;
        return text[@intCast(a)..@intCast(b)];
    }
};

fn isWord(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isAlphanumeric(@intCast(cp)) or cp == '_';
    return true;
}

fn wordBefore(text: []const u8, pos: usize) bool {
    if (pos == 0) return false;
    var i = pos - 1;
    while (i > 0 and text[i] & 0xC0 == 0x80) i -= 1;
    return isWord(decode(text, i)[0]);
}

fn wordAt(text: []const u8, pos: usize) bool {
    if (pos >= text.len) return false;
    return isWord(decode(text, pos)[0]);
}

fn foldAscii(c: u21) u21 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

fn itemHas(item: Item, cp: u21, icase: bool) bool {
    switch (item) {
        .range => |r| {
            if (cp >= r[0] and cp <= r[1]) return true;
            if (icase and cp < 0x80) {
                const lo = foldAscii(cp);
                const up: u21 = if (lo >= 'a' and lo <= 'z') lo - 32 else lo;
                return (lo >= r[0] and lo <= r[1]) or (up >= r[0] and up <= r[1]);
            }
            return false;
        },
        .digit => return cp >= '0' and cp <= '9',
        .ndigit => return !(cp >= '0' and cp <= '9'),
        .word => return isWord(cp),
        .nword => return !isWord(cp),
        .space => return isSpace(cp),
        .nspace => return !isSpace(cp),
    }
}

fn isSpace(cp: u21) bool {
    return cp == ' ' or (cp >= 9 and cp <= 13) or cp == 0x85 or cp == 0xA0 or cp == 0x2028 or cp == 0x2029;
}

fn setHas(s: Set, cp: u21, icase: bool) bool {
    var hit = false;
    for (s.items) |it| if (itemHas(it, cp, icase)) {
        hit = true;
        break;
    };
    return hit != s.negate;
}

const Run = struct {
    re: *Regex,
    text: []const u8,
    slots: [max_slots]i64,
    steps: usize = 0,
    limit: usize,
};

/// Runs the program from `pc0` at `pos0`. True on reaching `match`; `r.slots` then holds the captures.
fn run(r: *Run, pc0: u32, pos0: usize, base: usize) Error!bool {
    const re = r.re;
    var pc = pc0;
    var pos = pos0;
    const stack = &re.stack;
    while (true) {
        r.steps += 1;
        if (r.steps > r.limit) return false;
        const inst = re.prog[pc];
        var ok = true;
        switch (inst.op) {
            .match => return true,
            .char => {
                if (pos < r.text.len) {
                    const cp, const n = decode(r.text, pos);
                    if (cp == inst.a or (re.icase and foldAscii(cp) == foldAscii(@intCast(inst.a)))) {
                        pos += n;
                        pc += 1;
                    } else ok = false;
                } else ok = false;
            },
            .any => {
                if (pos < r.text.len and r.text[pos] != '\n' and r.text[pos] != '\r') {
                    pos += decode(r.text, pos)[1];
                    pc += 1;
                } else ok = false;
            },
            .set => {
                if (pos < r.text.len) {
                    const cp, const n = decode(r.text, pos);
                    if (setHas(re.sets[inst.a], cp, re.icase)) {
                        pos += n;
                        pc += 1;
                    } else ok = false;
                } else ok = false;
            },
            .split => {
                try stack.append(re.gpa, .{ .branch = .{ .pc = inst.b, .pos = pos } });
                pc = inst.a;
            },
            .jmp => pc = inst.a,
            .save, .mark => {
                try stack.append(re.gpa, .{ .restore = .{ .slot = inst.a, .old = r.slots[inst.a] } });
                r.slots[inst.a] = @intCast(pos);
                pc += 1;
            },
            .check => {
                // The loop body matched nothing: leave the loop instead of going round again.
                if (r.slots[inst.a] == @as(i64, @intCast(pos))) ok = false else pc += 1;
            },
            .bot => if (pos == 0) {
                pc += 1;
            } else {
                ok = false;
            },
            .eot => if (pos == r.text.len) {
                pc += 1;
            } else {
                ok = false;
            },
            .eot_nl => if (pos == r.text.len or (pos + 1 == r.text.len and r.text[pos] == '\n')) {
                pc += 1;
            } else {
                ok = false;
            },
            .wordb, .nwordb => {
                const at = wordBefore(r.text, pos) != wordAt(r.text, pos);
                if (at == (inst.op == .wordb)) pc += 1 else ok = false;
            },
            .backref => {
                const a = r.slots[2 * inst.a];
                const b = r.slots[2 * inst.a + 1];
                if (a < 0 or b < a) {
                    ok = false;
                } else {
                    const piece = r.text[@intCast(a)..@intCast(b)];
                    if (pos + piece.len <= r.text.len and (if (re.icase) std.ascii.eqlIgnoreCase(r.text[pos .. pos + piece.len], piece) else std.mem.eql(u8, r.text[pos .. pos + piece.len], piece))) {
                        pos += piece.len;
                        pc += 1;
                    } else ok = false;
                }
            },
            .look => {
                // The sub-program runs on its own part of the stack; what it captured is dropped.
                const mark = stack.items.len;
                const saved = r.slots;
                const hit = try run(r, pc + 1, pos, mark);
                stack.shrinkRetainingCapacity(mark);
                r.slots = saved;
                if (hit != (inst.b == 1)) pc = inst.a else ok = false;
            },
        }
        if (ok) continue;
        // Back to the last choice, undoing the captures made since.
        while (true) {
            if (stack.items.len <= base) return false;
            const f = stack.pop().?;
            switch (f) {
                .restore => |x| r.slots[x.slot] = x.old,
                .branch => |b| {
                    pc = b.pc;
                    pos = b.pos;
                    break;
                },
            }
        }
    }
}

/// The first match at or after `from`. Null when there is none (or the step limit was hit).
pub fn find(re: *Regex, text: []const u8, from: usize) ?Match {
    var pos = from;
    while (pos <= text.len) {
        if (pos < text.len and pos > 0 and text[pos] & 0xC0 == 0x80) {
            pos += 1;
            continue;
        }
        re.stack.clearRetainingCapacity();
        var r = Run{ .re = re, .text = text, .slots = @splat(-1), .limit = step_limit + 16 * text.len };
        const hit = run(&r, 0, pos, 0) catch return null;
        if (hit) {
            return .{ .start = @intCast(r.slots[0]), .end = @intCast(r.slots[1]), .slots = r.slots, .ngroups = re.ngroups };
        }
        if (r.steps > r.limit) return null;
        pos += 1;
    }
    return null;
}

/// Writes `template` with `$0`..`$9` replaced by the groups of `m`. A backslash makes the next character
/// literal (NSRegularExpression's template syntax).
pub fn expand(gpa: std.mem.Allocator, out: *std.ArrayList(u8), template: []const u8, text: []const u8, m: *const Match) !void {
    var i: usize = 0;
    while (i < template.len) : (i += 1) {
        const c = template[i];
        if (c == '\\' and i + 1 < template.len) {
            i += 1;
            try out.append(gpa, template[i]);
        } else if (c == '$' and i + 1 < template.len and std.ascii.isDigit(template[i + 1])) {
            i += 1;
            if (m.group(text, template[i] - '0')) |g| try out.appendSlice(gpa, g);
        } else try out.append(gpa, c);
    }
}

/// `s` with every regex metacharacter escaped, so it matches itself (`NSRegularExpression.escapedPattern`).
pub fn escape(gpa: std.mem.Allocator, out: *std.ArrayList(u8), s: []const u8) !void {
    for (s) |c| {
        if (std.mem.indexOfScalar(u8, "\\^$.|?*+()[]{}", c) != null) try out.append(gpa, '\\');
        try out.append(gpa, c);
    }
}

// Tests

fn expectFind(pattern: []const u8, opts: Options, text: []const u8, want: ?[]const u8) !void {
    var re = try Regex.compile(std.testing.allocator, pattern, opts);
    defer re.deinit();
    const m = find(&re, text, 0);
    if (want) |w| {
        try std.testing.expect(m != null);
        try std.testing.expectEqualStrings(w, text[m.?.start..m.?.end]);
    } else try std.testing.expect(m == null);
}

test "literals, dot, classes and anchors" {
    try expectFind("abc", .{}, "xxabcxx", "abc");
    try expectFind("a.c", .{}, "a\nc abc", "abc");
    try expectFind("[a-c]+", .{}, "xxabcabd", "abcab");
    try expectFind("[^a-c]+", .{}, "abxyzc", "xyz");
    try expectFind("^ab", .{}, "ab", "ab");
    try expectFind("^ab", .{}, "xab", null);
    try expectFind("ab$", .{}, "xab", "ab");
    try expectFind("\\d+\\.\\d", .{}, "v 12.5", "12.5");
    try expectFind("[\\w-]+", .{}, "..foo-bar..", "foo-bar");
}

test "quantifiers: greedy, lazy, counted" {
    try expectFind("a+", .{}, "caaat", "aaa");
    try expectFind("a+?", .{}, "caaat", "a");
    try expectFind("<.+>", .{}, "<a><b>", "<a><b>");
    try expectFind("<.+?>", .{}, "<a><b>", "<a>");
    try expectFind("a{2,3}", .{}, "aaaa", "aaa");
    try expectFind("a{2}", .{}, "a aa", "aa");
    try expectFind("a{2,}", .{}, "a aaaa", "aaaa");
    try expectFind("x{", .{}, "x{", "x{"); // a brace that is not a count is itself
    try expectFind("colou?r", .{}, "color", "color");
}

test "alternation, groups, backreferences and lookahead" {
    try expectFind("cat|dog", .{}, "hotdog", "dog");
    try expectFind("(?:ab)+", .{}, "xababab", "ababab");
    try expectFind("(\\w)\\1", .{}, "abccd", "cc");
    try expectFind("foo(?=bar)", .{}, "foobaz foobar", "foo");
    try expectFind("foo(?!bar)", .{}, "foobar foobaz", "foo");
    try expectFind("\\bfoo\\b", .{}, "foobar foo", "foo");
}

test "case folding and the (?i) prefix" {
    try expectFind("hello", .{ .case_insensitive = true }, "Say HELLO", "HELLO");
    try expectFind("hello", .{}, "Say HELLO", null);
    try expectFind("(?i)hello", .{}, "Say HELLO", "HELLO");
    try expectFind("[a-c]+", .{ .case_insensitive = true }, "xABCx", "ABC");
}

test "bad patterns are refused, runaway ones stop" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{ "(", ")", "[a", "*a", "a**", "\\", "a{3,2}", "\\q", "(?<n>x)", "\\2" }) |p| {
        try std.testing.expectError(error.Invalid, Regex.compile(gpa, p, .{}));
    }
    // A loop over something that can be empty ends.
    try expectFind("(a*)*b", .{}, "aaac", null);
    try expectFind("(a*)*b", .{}, "aab", "aab");
    var re = try Regex.compile(gpa, "(a+)+$", .{});
    defer re.deinit();
    var long: [41]u8 = @splat('a');
    long[40] = 'b';
    _ = find(&re, &long, 0); // must come back
}

test "groups, expand and escape" {
    const gpa = std.testing.allocator;
    var re = try Regex.compile(gpa, "(\\w+)@(\\w+)", .{});
    defer re.deinit();
    const text = "mail bob@home now";
    const m = find(&re, text, 0).?;
    try std.testing.expectEqualStrings("bob", m.group(text, 1).?);
    try std.testing.expectEqualStrings("home", m.group(text, 2).?);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    try expand(gpa, &out, "$2:$1 \\$ $0", text, &m);
    try std.testing.expectEqualStrings("home:bob $ bob@home", out.items);
    var esc: std.ArrayList(u8) = .empty;
    defer esc.deinit(gpa);
    try escape(gpa, &esc, "a.b*(c)");
    try std.testing.expectEqualStrings("a\\.b\\*\\(c\\)", esc.items);
}

test "multi-byte text: dot takes a whole character, find skips continuation bytes" {
    try expectFind("a.b", .{}, "a\u{e9}b", "a\u{e9}b");
    try expectFind("\u{e9}+", .{}, "caf\u{e9}\u{e9}!", "\u{e9}\u{e9}");
    try expectFind("[\u{e0}-\u{ff}]", .{}, "caf\u{e9}", "\u{e9}");
}
