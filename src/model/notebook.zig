//! A Jupyter notebook for the renderer: its cells with their sources and their outputs: text,
//! an image (png, jpeg or gif, still base64) and an error with its traceback. Pure Zig.
//! shortcut: an HTML or widget output with no image or text form is left out, as in the reference design.
const std = @import("std");

pub const CellKind = enum { markdown, code, raw };

pub const Output = union(enum) {
    text: []const u8,
    /// The image's bytes, base64 as the file holds them (newlines dropped); the view decodes when it draws.
    image: []const u8,
    err: struct { name: []const u8, message: []const u8, traceback: []const u8 },
};

pub const Cell = struct {
    kind: CellKind,
    source: []const u8,
    /// `In [n]`, or 0 when the cell has not run.
    execution: i64 = 0,
    outputs: []const Output = &.{},
};

pub const Notebook = struct {
    arena: std.heap.ArenaAllocator,
    cells: []Cell,
    language: []const u8,

    pub fn deinit(self: *Notebook) void {
        self.arena.deinit();
    }
};

pub const Error = error{ BadNotebook, OutOfMemory };

fn text(a: std.mem.Allocator, v: ?std.json.Value) ![]const u8 {
    const x = v orelse return "";
    switch (x) {
        .string => |s| return s,
        .array => |arr| {
            var out: std.ArrayList(u8) = .empty;
            for (arr.items) |it| if (it == .string) try out.appendSlice(a, it.string);
            return out.toOwnedSlice(a);
        },
        else => return "",
    }
}

fn str(v: ?std.json.Value) []const u8 {
    const x = v orelse return "";
    return if (x == .string) x.string else "";
}

/// the reference design `Notebook.output`: a stream's text, an error, or a result's first image, else its plain text.
fn output(a: std.mem.Allocator, o: std.json.ObjectMap) !?Output {
    const ot = str(o.get("output_type"));
    if (std.mem.eql(u8, ot, "stream")) return .{ .text = std.mem.trimEnd(u8, try text(a, o.get("text")), "\n") };
    if (std.mem.eql(u8, ot, "error")) {
        var tb: std.ArrayList(u8) = .empty;
        if (o.get("traceback")) |t| if (t == .array) for (t.array.items, 0..) |line, i| if (line == .string) {
            if (i > 0) try tb.append(a, '\n');
            try tb.appendSlice(a, line.string);
        };
        const name = str(o.get("ename"));
        return .{ .err = .{ .name = if (name.len > 0) name else "Error", .message = str(o.get("evalue")), .traceback = try stripAnsi(a, tb.items) } };
    }
    if (!std.mem.eql(u8, ot, "execute_result") and !std.mem.eql(u8, ot, "display_data")) return null;
    const d = o.get("data") orelse return null;
    if (d != .object) return null;
    for ([_][]const u8{ "image/png", "image/jpeg", "image/gif" }) |mime| {
        const raw = try text(a, d.object.get(mime));
        if (raw.len == 0) continue;
        var clean: std.ArrayList(u8) = .empty;
        for (raw) |ch| if (ch != '\n' and ch != '\r' and ch != ' ') try clean.append(a, ch);
        return .{ .image = clean.items };
    }
    const plain = std.mem.trimEnd(u8, try text(a, d.object.get("text/plain")), "\n");
    return if (plain.len == 0) null else .{ .text = plain };
}

/// Tracebacks carry terminal colours: `ESC [ digits ; letter` is dropped.
fn stripAnsi(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1B and i + 1 < s.len and s[i + 1] == '[') {
            var j = i + 2;
            while (j < s.len and (std.ascii.isDigit(s[j]) or s[j] == ';')) j += 1;
            if (j < s.len and std.ascii.isAlphabetic(s[j])) {
                i = j + 1;
                continue;
            }
        }
        try out.append(a, s[i]);
        i += 1;
    }
    return out.items;
}

pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) Error!Notebook {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, bytes, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadNotebook,
    };
    if (root != .object) return error.BadNotebook;
    const cells_v = root.object.get("cells") orelse return error.BadNotebook;
    if (cells_v != .array) return error.BadNotebook;
    var language: []const u8 = "python";
    if (root.object.get("metadata")) |m| if (m == .object) {
        if (m.object.get("language_info")) |li| if (li == .object) if (li.object.get("name")) |n| if (n == .string) {
            language = n.string;
        };
    };
    var cells: std.ArrayList(Cell) = .empty;
    for (cells_v.array.items) |c| {
        if (c != .object) continue;
        const ct = c.object.get("cell_type") orelse continue;
        if (ct != .string) continue;
        var cell = Cell{
            .kind = if (std.mem.eql(u8, ct.string, "markdown")) .markdown else if (std.mem.eql(u8, ct.string, "code")) .code else .raw,
            .source = try text(a, c.object.get("source")),
        };
        if (c.object.get("execution_count")) |n| if (n == .integer) {
            cell.execution = n.integer;
        };
        if (c.object.get("outputs")) |outs| if (outs == .array) {
            var list: std.ArrayList(Output) = .empty;
            for (outs.array.items) |o| if (o == .object) {
                if (try output(a, o.object)) |out| try list.append(a, out);
            };
            cell.outputs = list.items;
        };
        try cells.append(a, cell);
    }
    return .{ .arena = arena, .cells = cells.items, .language = language };
}

test "cells with sources as strings or lists, outputs of four kinds" {
    const gpa = std.testing.allocator;
    const nb =
        \\{"metadata":{"language_info":{"name":"python"}},"cells":[
        \\ {"cell_type":"markdown","source":["# Title\n","text"]},
        \\ {"cell_type":"code","execution_count":3,"source":"print(1)\n","outputs":[
        \\   {"output_type":"stream","name":"stdout","text":["1\n"]},
        \\   {"output_type":"execute_result","data":{"text/plain":"42"}},
        \\   {"output_type":"display_data","data":{"image/png":["AAAA\n","BBBB"],"text/plain":"<Figure>"}},
        \\   {"output_type":"display_data","data":{"text/html":"<b>x</b>"}},
        \\   {"output_type":"error","ename":"ValueError","evalue":"bad","traceback":["\u001b[0;31mTrace\u001b[0m","line 2"]}]}]}
    ;
    var n = try parse(gpa, nb);
    defer n.deinit();
    try std.testing.expectEqual(@as(usize, 2), n.cells.len);
    try std.testing.expectEqual(CellKind.markdown, n.cells[0].kind);
    try std.testing.expectEqualStrings("# Title\ntext", n.cells[0].source);
    try std.testing.expectEqual(@as(i64, 3), n.cells[1].execution);
    const outs = n.cells[1].outputs;
    // the html-only output has no form to show and is left out
    try std.testing.expectEqual(@as(usize, 4), outs.len);
    try std.testing.expectEqualStrings("1", outs[0].text);
    try std.testing.expectEqualStrings("42", outs[1].text);
    try std.testing.expectEqualStrings("AAAABBBB", outs[2].image);
    try std.testing.expectEqualStrings("ValueError", outs[3].err.name);
    try std.testing.expectEqualStrings("bad", outs[3].err.message);
    try std.testing.expectEqualStrings("Trace\nline 2", outs[3].err.traceback);
    try std.testing.expectEqualStrings("python", n.language);
}

test "not a notebook" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.BadNotebook, parse(gpa, "[1,2]"));
    try std.testing.expectError(error.BadNotebook, parse(gpa, "{\"nope\":1}"));
    try std.testing.expectError(error.BadNotebook, parse(gpa, "{"));
}
