//! How MeowTerm drives a CLI that runs in a terminal tab: the command lines it types, the mode
//! cycle, the queue of picks made while the agent works, and the rule for typing safely. Ported from
//! The reference design's CLIControl.swift and GhosttyChat.swift. Pure: it builds strings and decides, it types nothing.
const std = @import("std");
const files = @import("session_files.zig");

pub const Provider = files.Provider;

pub fn providerName(p: Provider) []const u8 {
    return switch (p) {
        .claude => "Claude",
        .kiro => "Kiro",
        .codex => "Codex",
    };
}

/// POSIX single-quote quoting of one word into `out`; the result lives in `out`.
pub fn quote(out: *std.ArrayList(u8), gpa: std.mem.Allocator, word: []const u8) !void {
    try out.append(gpa, '\'');
    for (word) |ch| {
        if (ch == '\'') try out.appendSlice(gpa, "'\\''") else try out.append(gpa, ch);
    }
    try out.append(gpa, '\'');
}

/// The `agent-path` key (folders separated by `:`) as a shell prefix that puts them in front of PATH,
/// for the helper commands that look up `claude` and `kiro-cli`. Empty when the key is empty.
/// A folder with a line break is skipped.
pub fn pathPrefix(gpa: std.mem.Allocator, agent_path: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var it = std.mem.splitScalar(u8, agent_path, ':');
    var any = false;
    while (it.next()) |d| {
        const t = std.mem.trim(u8, d, " \t");
        if (t.len == 0 or std.mem.indexOfAny(u8, t, "\r\n") != null) continue;
        if (!any) try out.appendSlice(gpa, "export PATH=");
        try quote(&out, gpa, t);
        try out.append(gpa, ':');
        any = true;
    }
    if (any) try out.appendSlice(gpa, "\"$PATH\"; ");
    return out.toOwnedSlice(gpa);
}

/// Marks the PATH an interactive login shell prints, so rc-file banners around it are ignored.
pub const path_marker = "__MT_PATH__";

/// The text between the two `path_marker`s of a shell's output, or null when the shell never got
/// that far (timeout, broken rc file).
pub fn markedPath(out: []const u8) ?[]const u8 {
    const a = std.mem.indexOf(u8, out, path_marker) orelse return null;
    const s = a + path_marker.len;
    const e = std.mem.indexOfPos(u8, out, s, path_marker) orelse return null;
    const p = std.mem.trim(u8, out[s..e], " \t\r\n");
    return if (p.len == 0) null else p;
}

/// Whether `name` is an executable file in one of the `:`-separated folders of `path`. `probe` says
/// whether a full path is an executable file.
pub fn pathHas(path: []const u8, name: []const u8, probe: *const fn ([:0]const u8) bool) bool {
    var it = std.mem.splitScalar(u8, path, ':');
    var buf: [1200]u8 = undefined;
    while (it.next()) |d| {
        if (d.len == 0) continue;
        const full = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ d, name }, 0) catch continue;
        if (probe(full)) return true;
    }
    return false;
}

/// A lowercase UUID v4 from 16 random bytes, into `buf` (36 bytes).
pub fn uuidFromBytes(buf: *[36]u8, bytes: [16]u8) void {
    var b = bytes;
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const hex = "0123456789abcdef";
    var o: usize = 0;
    for (b, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            buf[o] = '-';
            o += 1;
        }
        buf[o] = hex[byte >> 4];
        buf[o + 1] = hex[byte & 15];
        o += 2;
    }
}

pub fn validUuid(s: []const u8) bool {
    if (s.len != 36) return false;
    for (s, 0..) |ch, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (ch != '-') return false;
        } else if (!std.ascii.isHex(ch)) return false;
    }
    return true;
}

/// Session ids and model names reach a shell line. Only these characters are allowed unquoted.
pub fn safeWord(s: []const u8) bool {
    if (s.len == 0 or s.len > 128) return false;
    for (s) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.' or ch == ':' or ch == '[' or ch == ']' or ch == '/')) return false;
    return true;
}

pub const Launch = struct {
    provider: Provider,
    /// Claude: `--session-id` for a new session, `--resume` for an old one.
    session_id: ?[]const u8 = null,
    resume_existing: bool = false,
    /// Claude mode id (`default`, `acceptEdits`, `plan`, `auto`); the CLI's own name for manual is `default`.
    mode: ?[]const u8 = null,
    model: ?[]const u8 = null,
    effort: ?[]const u8 = null,
    /// Kiro: `default` or `spec`.
    kiro_mode: ?[]const u8 = null,
    /// Claude `-n`: a name the user gave the tab.
    name: ?[]const u8 = null,
    /// Kiro `--agent`: a context profile.
    kiro_agent: ?[]const u8 = null,
    /// Kiro `--trust-all-tools` and `--trust-workspace` (from `kiro-cli chat --help`).
    trust_all: bool = false,
    trust_workspace: bool = false,
    /// Codex `--ask-for-approval` (`untrusted`, `on-request`, `never`) and `--sandbox` (`read-only`, `workspace-write`,
    /// `danger-full-access`); the reasoning effort goes in `effort` and is sent as `-c model_reasoning_effort="<v>"`.
    codex_approval: ?[]const u8 = null,
    codex_sandbox: ?[]const u8 = null,
    /// Codex `--no-alt-screen`: keep the terminal's own scrollback instead of the full-screen view.
    no_alt_screen: bool = false,
    /// The user's own extra flags from Settings, typed after the others (see `safeExtra`).
    extra: ?[]const u8 = null,
    /// Claude: the config folder of a login other than the main one; the command starts with `CLAUDE_CONFIG_DIR='<it>' `
    /// so the session is resumed under the login that owns it.
    config_dir: ?[]const u8 = null,
};

/// Extra flags typed into the user's own shell line. Refused: control characters and the shell
/// metacharacters that start another command, a redirect or an expansion. Quotes are allowed.
pub fn safeExtra(s: []const u8) bool {
    if (s.len > 200) return false;
    for (s) |ch| {
        if (ch < 0x20 or ch == 0x7f) return false;
        if (std.mem.indexOfScalar(u8, ";&|<>`$\\()", ch) != null) return false;
    }
    return true;
}

fn appendExtra(out: *std.ArrayList(u8), gpa: std.mem.Allocator, extra: ?[]const u8) !void {
    const e = std.mem.trim(u8, extra orelse return, " ");
    if (e.len == 0 or !safeExtra(e)) return;
    try out.append(gpa, ' ');
    try out.appendSlice(gpa, e);
}

/// Claude's `--permission-mode` choices are `manual`, `acceptEdits`, `auto`, `plan`, ... (`claude --help`);
/// MeowTerm's internal id for manual is `default`.
fn claudeModeFlag(m: []const u8) []const u8 {
    return if (std.mem.eql(u8, m, "default")) "manual" else m;
}

fn appendFlag(out: *std.ArrayList(u8), gpa: std.mem.Allocator, flag: []const u8, value: ?[]const u8) !void {
    const v = value orelse return;
    if (v.len == 0) return;
    try out.append(gpa, ' ');
    try out.appendSlice(gpa, flag);
    try out.append(gpa, ' ');
    try quote(out, gpa, v);
}

/// The command line typed into the shell (without the final Return). Values are quoted, so a title
/// with a quote cannot end the word. An id that is not a safe word is dropped, never typed.
pub fn command(gpa: std.mem.Allocator, l: Launch) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    switch (l.provider) {
        .claude => {
            if (l.config_dir) |d| if (d.len > 0 and d[0] == '/') {
                try out.appendSlice(gpa, "CLAUDE_CONFIG_DIR=");
                try quote(&out, gpa, d);
                try out.append(gpa, ' ');
            };
            try out.appendSlice(gpa, "claude");
            if (l.session_id) |id| if (safeWord(id)) try appendFlag(&out, gpa, if (l.resume_existing) "--resume" else "--session-id", id);
            try appendFlag(&out, gpa, "--permission-mode", if (l.mode) |m| (if (safeWord(m)) claudeModeFlag(m) else null) else null);
            try appendFlag(&out, gpa, "--model", if (l.model) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "--effort", if (l.effort) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "-n", l.name);
            try appendExtra(&out, gpa, l.extra);
        },
        .kiro => {
            try out.appendSlice(gpa, "kiro-cli chat");
            if (l.session_id) |id| if (safeWord(id) and l.resume_existing) try appendFlag(&out, gpa, "--resume-id", id);
            try appendFlag(&out, gpa, "--model", if (l.model) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "--effort", if (l.effort) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "--mode", if (l.kiro_mode) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "--agent", if (l.kiro_agent) |m| (if (safeWord(m)) m else null) else null);
            if (l.trust_all) try out.appendSlice(gpa, " --trust-all-tools");
            if (l.trust_workspace) try out.appendSlice(gpa, " --trust-workspace");
            try appendExtra(&out, gpa, l.extra);
        },
        .codex => {
            try out.appendSlice(gpa, "codex");
            if (l.session_id) |id| if (safeWord(id) and l.resume_existing) {
                try out.appendSlice(gpa, " resume ");
                try quote(&out, gpa, id);
            };
            try appendFlag(&out, gpa, "-m", if (l.model) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "-a", if (l.codex_approval) |m| (if (safeWord(m)) m else null) else null);
            try appendFlag(&out, gpa, "-s", if (l.codex_sandbox) |m| (if (safeWord(m)) m else null) else null);
            if (l.effort) |m| if (safeWord(m)) {
                var kv: [160]u8 = undefined;
                if (std.fmt.bufPrint(&kv, "model_reasoning_effort=\"{s}\"", .{m})) |t| try appendFlag(&out, gpa, "-c", t) else |_| {}
            };
            if (l.no_alt_screen) try out.appendSlice(gpa, " --no-alt-screen");
            try appendExtra(&out, gpa, l.extra);
        },
    }
    return out.toOwnedSlice(gpa);
}

/// What the Copy button puts on the pasteboard: `cd '<folder>' && <resume>`.
pub fn copyResume(gpa: std.mem.Allocator, p: Provider, folder: []const u8, id: []const u8, config_dir: ?[]const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, "cd ");
    try quote(&out, gpa, folder);
    try out.appendSlice(gpa, " && ");
    switch (p) {
        .claude => {
            if (config_dir) |d| if (d.len > 0 and d[0] == '/') {
                try out.appendSlice(gpa, "CLAUDE_CONFIG_DIR=");
                try quote(&out, gpa, d);
                try out.append(gpa, ' ');
            };
            try out.appendSlice(gpa, "claude --resume ");
        },
        .kiro => try out.appendSlice(gpa, "kiro-cli chat --resume-id "),
        .codex => try out.appendSlice(gpa, "codex resume "),
    }
    try quote(&out, gpa, id);
    return out.toOwnedSlice(gpa);
}

pub const ModeOption = struct { id: []const u8, title: []const u8 };

pub const claude_modes = [_]ModeOption{
    .{ .id = "default", .title = "Manual" },
    .{ .id = "acceptEdits", .title = "Edit automatically" },
    .{ .id = "plan", .title = "Plan" },
    .{ .id = "auto", .title = "Auto" },
};

pub const kiro_modes = [_]ModeOption{
    .{ .id = "vibe", .title = "Default" },
    .{ .id = "spec", .title = "Spec" },
};

/// Codex's approval policies. Codex has no key that changes one while it runs, so these only name the launch choice.
pub const codex_modes = [_]ModeOption{
    .{ .id = "untrusted", .title = "Ask for most" },
    .{ .id = "on-request", .title = "Ask when needed" },
    .{ .id = "never", .title = "Never ask" },
};

pub fn modes(p: Provider) []const ModeOption {
    return switch (p) {
        .claude => &claude_modes,
        .kiro => &kiro_modes,
        .codex => &codex_modes,
    };
}

pub fn modeTitle(p: Provider, id: []const u8) []const u8 {
    for (modes(p)) |m| if (std.mem.eql(u8, m.id, id)) return m.title;
    return id;
}

pub const ModeAction = union(enum) {
    none,
    /// Press Shift+Tab this many times (Claude).
    shift_tab: u32,
    /// Leave the CLI and start it again with `--mode <default|spec>` on the same session (Kiro).
    relaunch: []const u8,
    unavailable: []const u8,
};

/// Claude's cycle: Manual, Edit automatically, Plan, Auto, Manual. A mode outside it (Bypass) lands
/// in the cycle after one press.
fn claudeNext(mode: []const u8) []const u8 {
    if (std.mem.eql(u8, mode, "default")) return "acceptEdits";
    if (std.mem.eql(u8, mode, "acceptEdits")) return "plan";
    if (std.mem.eql(u8, mode, "plan")) return "auto";
    return "default";
}

pub fn modeAction(p: Provider, current: []const u8, target: []const u8) ModeAction {
    if (std.mem.eql(u8, current, target)) return .none;
    switch (p) {
        .claude => {
            var known = false;
            for (claude_modes) |m| if (std.mem.eql(u8, m.id, target)) {
                known = true;
            };
            if (!known) return .{ .unavailable = "Claude cannot be driven to this mode." };
            var mode = current;
            var steps: u32 = 1;
            while (steps <= claude_modes.len + 1) : (steps += 1) {
                const next = claudeNext(mode);
                if (std.mem.eql(u8, next, target)) return .{ .shift_tab = steps };
                mode = next;
            }
            return .{ .unavailable = "Claude does not cycle to this mode from the current one." };
        },
        .codex => return .{ .unavailable = "Codex cannot change its approval policy while it runs." },
        .kiro => {
            if (std.mem.eql(u8, target, "vibe")) return .{ .relaunch = "default" };
            if (std.mem.eql(u8, target, "spec")) return .{ .relaunch = "spec" };
            return .{ .unavailable = "Kiro has no command for this mode." };
        },
    }
}

/// `/effort <level>` or `/model <id>`, `/remote-control <name>`: the text typed into the CLI's prompt.
pub fn slashCommand(gpa: std.mem.Allocator, verb: []const u8, arg: []const u8) !?[]u8 {
    // A newline or control character in the argument would submit a second line.
    for (arg) |ch| if (ch < 0x20 or ch == 0x7f) return null;
    return try std.fmt.allocPrint(gpa, "/{s} {s}", .{ verb, arg });
}

pub fn effortLevels(p: Provider) []const []const u8 {
    return switch (p) {
        .claude => &.{ "low", "medium", "high", "xhigh", "max" },
        .kiro => &.{ "low", "medium", "high" },
        .codex => &.{ "minimal", "low", "medium", "high", "xhigh" },
    };
}

/// Whether `current` (an alias, an id or a display name) is the model `id` is.
pub fn sameModel(current: ?[]const u8, id: []const u8, name: ?[]const u8) bool {
    const c = current orelse return false;
    if (c.len == 0) return false;
    if (std.ascii.eqlIgnoreCase(c, id)) return true;
    if (name) |n| if (std.ascii.eqlIgnoreCase(c, n)) return true;
    return std.ascii.findIgnoreCase(c, id) != null;
}

pub const ModelEntry = struct { id: []const u8, name: []const u8, rate: ?[]const u8 = null };

/// Kiro's `--list-models --format json`: `{"models":[{"model_id","model_name","rate_multiplier"}]}`.
/// Strings are copied into `arena`.
pub fn kiroModels(arena: std.mem.Allocator, json: []const u8) []const ModelEntry {
    const parsed = std.json.parseFromSlice(std.json.Value, arena, json, .{}) catch return &.{};
    const root = switch (parsed.value) {
        .object => |o| o,
        else => return &.{},
    };
    const arr = switch (root.get("models") orelse return &.{}) {
        .array => |a| a,
        else => return &.{},
    };
    var list: std.ArrayList(ModelEntry) = .empty;
    for (arr.items) |item| {
        const o = switch (item) {
            .object => |o| o,
            else => continue,
        };
        const id = switch (o.get("model_id") orelse continue) {
            .string => |s| s,
            else => continue,
        };
        const name = if (o.get("model_name")) |n| switch (n) {
            .string => |s| s,
            else => id,
        } else id;
        var rate: ?[]const u8 = null;
        if (o.get("rate_multiplier")) |r| {
            const v: f64 = switch (r) {
                .integer => |i| @floatFromInt(i),
                .float => |f| f,
                else => -1,
            };
            if (v >= 0) {
                // 0 to 2 fraction digits, trailing zeros dropped: "2x", "0.5x", "1.25x".
                var tmp: [32]u8 = undefined;
                const s = std.fmt.bufPrint(&tmp, "{d:.2}", .{v}) catch "";
                var t = std.mem.trimEnd(u8, s, "0");
                t = std.mem.trimEnd(u8, t, ".");
                rate = std.fmt.allocPrint(arena, "{s}x", .{t}) catch null;
            }
        }
        list.append(arena, .{ .id = id, .name = name, .rate = rate }) catch break;
    }
    return list.items;
}

/// Picks made while the agent works. A key press the CLI takes mid-turn (Claude's Shift+Tab) applies at
/// once. A typed slash command or a restart waits for the turn to end; the newest pick of a field
/// replaces an older one.
pub const Field = enum(u8) {
    /// In the order they apply: a restart (mode) goes last so the typed commands reach the old process first.
    model,
    effort,
    remote,
    mode,
};

pub const Pending = struct {
    values: [4]?[64]u8 = .{ null, null, null, null },
    lens: [4]u8 = .{ 0, 0, 0, 0 },

    pub fn isEmpty(self: *const Pending) bool {
        for (self.values) |v| if (v != null) return false;
        return true;
    }

    pub fn value(self: *const Pending, f: Field) ?[]const u8 {
        const i = @intFromEnum(f);
        if (self.values[i]) |*v| return v[0..self.lens[i]];
        return null;
    }

    /// True: apply now (an older queued pick of the field is dropped). False: queued.
    pub fn pick(self: *Pending, f: Field, v: []const u8, working: bool, mid_turn: bool) bool {
        const i = @intFromEnum(f);
        if (working and !mid_turn) {
            var buf: [64]u8 = undefined;
            const n = @min(v.len, buf.len);
            @memcpy(buf[0..n], v[0..n]);
            self.values[i] = buf;
            self.lens[i] = @intCast(n);
            return false;
        }
        self.values[i] = null;
        self.lens[i] = 0;
        return true;
    }

    pub const Next = struct { field: Field, buf: [64]u8, len: usize };

    /// The next queued pick once the turn has ended; null while it runs or when nothing waits.
    pub fn next(self: *Pending, working: bool) ?Next {
        if (working) return null;
        for (self.values, 0..) |v, i| if (v) |b| {
            const n = self.lens[i];
            self.values[i] = null;
            self.lens[i] = 0;
            return .{ .field = @enumFromInt(i), .buf = b, .len = n };
        };
        return null;
    }

    pub fn clear(self: *Pending) void {
        self.* = .{};
    }
};

pub fn midTurn(a: ModeAction) bool {
    return switch (a) {
        .shift_tab, .none, .unavailable => true,
        .relaunch => false,
    };
}

/// The plan for typing into a Claude prompt, from what is on screen.
pub const TypePlan = union(enum) {
    refuse: []const u8,
    /// Send Ctrl+E then Ctrl+U first to cut a one-line draft, then the text, then Return.
    cut_then_type,
    type,
};

pub fn typePlan(p: Provider, draft: files.Draft) TypePlan {
    if (p == .kiro) return .type;
    return switch (draft) {
        .no_box => .{ .refuse = "Close the CLI's open menu first." },
        .multi_line => .{ .refuse = "The prompt holds several lines. Clear it first." },
        .one_line => .cut_then_type,
        .empty => .type,
    };
}

/// The plan for pasting text into an agent's prompt without sending it (a selection, a snippet). Nothing is
/// ever cut or replaced: a draft stays where it is and the text goes in beside it. It refuses where a paste
/// would land in the wrong place: an agent that works, one that waits for an answer, an open menu, a
/// prompt of several lines (Claude only; Kiro's screen is not read).
pub const PastePlan = union(enum) {
    refuse: []const u8,
    paste,
};

pub fn pastePlan(p: Provider, draft: files.Draft, working: bool, needs_you: bool) PastePlan {
    if (working) return .{ .refuse = "The agent is working. Paste when it is idle." };
    if (needs_you) return .{ .refuse = "The agent waits for your answer. Answer it first." };
    if (p == .kiro) return .paste;
    return switch (draft) {
        .no_box => .{ .refuse = "Close the CLI's open menu first." },
        .multi_line => .{ .refuse = "The prompt holds several lines. Clear it first." },
        .one_line, .empty => .paste,
    };
}

/// The most text one paste carries.
pub const max_paste = 16 * 1024;

/// The text to paste: line breaks as `\n`, tabs kept, every other control character (Escape above all, which
/// could close the paste early) dropped, blank lines at both ends trimmed, cut at `max_paste` on a character edge.
/// Null when nothing is left.
pub fn sanitizePaste(gpa: std.mem.Allocator, text: []const u8) !?[]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var i: usize = 0;
    while (i < text.len and out.items.len < max_paste) : (i += 1) {
        const c = text[i];
        if (c == '\r') {
            if (i + 1 < text.len and text[i + 1] == '\n') continue;
            try out.append(gpa, '\n');
        } else if (c == '\n' or c == '\t' or (c >= 0x20 and c != 0x7f)) {
            try out.append(gpa, c);
        }
    }
    // A cut inside a character leaves a broken tail.
    while (out.items.len > 0 and !std.unicode.utf8ValidateSlice(out.items)) out.items.len -= 1;
    const t = std.mem.trim(u8, out.items, " \t\r\n");
    if (t.len == 0) {
        out.deinit(gpa);
        return null;
    }
    const lead = std.mem.indexOf(u8, out.items, t) orelse 0;
    const owned = try gpa.dupe(u8, out.items[lead .. lead + t.len]);
    out.deinit(gpa);
    return owned;
}

test "paste plan: refuses where a paste would land wrong, never cuts a draft" {
    try std.testing.expect(pastePlan(.claude, .empty, true, false) == .refuse);
    try std.testing.expect(pastePlan(.kiro, .empty, false, true) == .refuse);
    try std.testing.expect(pastePlan(.claude, .no_box, false, false) == .refuse);
    try std.testing.expect(pastePlan(.claude, .multi_line, false, false) == .refuse);
    try std.testing.expect(pastePlan(.claude, .empty, false, false) == .paste);
    try std.testing.expect(pastePlan(.claude, .{ .one_line = "half a thought" }, false, false) == .paste);
    try std.testing.expect(pastePlan(.kiro, .no_box, false, false) == .paste);
}

test "sanitize paste: no Escape, trimmed, one newline style, empty is null" {
    const gpa = std.testing.allocator;
    const a = (try sanitizePaste(gpa, "\n\n  KeyError: 'x'\x1b[201~ rm\r\nline two\r\n\n")).?;
    defer gpa.free(a);
    try std.testing.expectEqualStrings("KeyError: 'x'[201~ rm\nline two", a);
    try std.testing.expect((try sanitizePaste(gpa, " \n\t \x1b ")) == null);
    const big = try gpa.alloc(u8, max_paste + 500);
    defer gpa.free(big);
    @memset(big, 'a');
    const c = (try sanitizePaste(gpa, big)).?;
    defer gpa.free(c);
    try std.testing.expectEqual(@as(usize, max_paste), c.len);
}

/// Where the typing waits: Return is sent as a key 80 ms after the text, because a `\r` inside a
/// bracketed paste does not submit.
pub const return_delay_ms: u64 = 80;
pub const shift_tab_wait_ms: u64 = 350;
/// A restored agent tab types its resume command once its shell has drawn the prompt (see `shellReady`).
pub const ready_poll_ms: u64 = 250;
pub const ready_wait_ms: u64 = 15_000;

/// Whether a fresh pane's screen shows its shell's prompt: anything but blanks.
pub fn shellReady(screen: []const u8) bool {
    return std.mem.trim(u8, screen, " \t\r\n").len > 0;
}

test "a pane is ready for the resume command once its screen shows text" {
    try std.testing.expect(!shellReady(""));
    try std.testing.expect(!shellReady("  \n\n \r\n"));
    try std.testing.expect(shellReady("\n\nuser@mac ~ % "));
}
pub const read_back_ms: u64 = 600;

/// Stop key per provider: Escape interrupts Claude, Ctrl+C interrupts Kiro (verify live).
pub const StopKey = enum { escape, ctrl_c };

pub fn stopKey(p: Provider) StopKey {
    return if (p == .claude) .escape else .ctrl_c;
}

test "launch command quotes and drops unsafe words" {
    const gpa = std.testing.allocator;
    const a = try command(gpa, .{ .provider = .claude, .session_id = "123e4567-e89b-42d3-a456-426614174000", .mode = "default", .model = "opus", .effort = "high" });
    defer gpa.free(a);
    try std.testing.expectEqualStrings("claude --session-id '123e4567-e89b-42d3-a456-426614174000' --permission-mode 'manual' --model 'opus' --effort 'high'", a);
    const b = try command(gpa, .{ .provider = .claude, .session_id = "x; rm -rf ~", .mode = "plan" });
    defer gpa.free(b);
    try std.testing.expectEqualStrings("claude --permission-mode 'plan'", b);
    const r = try command(gpa, .{ .provider = .claude, .session_id = "abc", .resume_existing = true });
    defer gpa.free(r);
    try std.testing.expectEqualStrings("claude --resume 'abc'", r);
    const n = try command(gpa, .{ .provider = .claude, .name = "it's mine" });
    defer gpa.free(n);
    try std.testing.expectEqualStrings("claude -n 'it'\\''s mine'", n);
    const k = try command(gpa, .{ .provider = .kiro });
    defer gpa.free(k);
    try std.testing.expectEqualStrings("kiro-cli chat", k);
    const k2 = try command(gpa, .{ .provider = .kiro, .session_id = "sess_1", .resume_existing = true, .kiro_mode = "spec", .model = "auto" });
    defer gpa.free(k2);
    try std.testing.expectEqualStrings("kiro-cli chat --resume-id 'sess_1' --model 'auto' --mode 'spec'", k2);
    // A new Kiro session has no id flag: Kiro chooses it.
    const k3 = try command(gpa, .{ .provider = .kiro, .session_id = "sess_1" });
    defer gpa.free(k3);
    try std.testing.expectEqualStrings("kiro-cli chat", k3);
}

test "launch command carries the per-agent defaults and the extra flags" {
    const gpa = std.testing.allocator;
    const c = try command(gpa, .{ .provider = .claude, .session_id = "123e4567-e89b-42d3-a456-426614174000", .mode = "auto", .model = "opus", .effort = "high", .extra = " --chrome " });
    defer gpa.free(c);
    try std.testing.expectEqualStrings("claude --session-id '123e4567-e89b-42d3-a456-426614174000' --permission-mode 'auto' --model 'opus' --effort 'high' --chrome", c);
    // Empty values add nothing: the CLI keeps its own default.
    const e = try command(gpa, .{ .provider = .claude, .mode = "", .model = "", .effort = "", .extra = "" });
    defer gpa.free(e);
    try std.testing.expectEqualStrings("claude", e);
    const k = try command(gpa, .{ .provider = .kiro, .kiro_mode = "default", .model = "claude-opus-5.5", .effort = "high", .kiro_agent = "dev", .trust_all = true, .trust_workspace = true, .extra = "--tui" });
    defer gpa.free(k);
    try std.testing.expectEqualStrings("kiro-cli chat --model 'claude-opus-5.5' --effort 'high' --mode 'default' --agent 'dev' --trust-all-tools --trust-workspace --tui", k);
    // A resume keeps the defaults.
    const r = try command(gpa, .{ .provider = .claude, .session_id = "abc", .resume_existing = true, .mode = "auto", .model = "opus", .effort = "high" });
    defer gpa.free(r);
    try std.testing.expectEqualStrings("claude --resume 'abc' --permission-mode 'auto' --model 'opus' --effort 'high'", r);
    // Extra flags that would start another command are dropped whole.
    const x = try command(gpa, .{ .provider = .claude, .extra = "--chrome; rm x" });
    defer gpa.free(x);
    try std.testing.expectEqualStrings("claude", x);
    try std.testing.expect(!safeExtra("a\nb") and !safeExtra("$(x)") and safeExtra("--add-dir '/a b'"));
}

test "copy command quotes the folder" {
    const gpa = std.testing.allocator;
    const s = try copyResume(gpa, .claude, "/a b/it's", "id1", null);
    defer gpa.free(s);
    try std.testing.expectEqualStrings("cd '/a b/it'\\''s' && claude --resume 'id1'", s);
    // A resumed session of another login is started on that login's folder.
    const f = try copyResume(gpa, .claude, "/w", "id1", "/h/.claude-friend");
    defer gpa.free(f);
    try std.testing.expectEqualStrings("cd '/w' && CLAUDE_CONFIG_DIR='/h/.claude-friend' claude --resume 'id1'", f);
    const fc = try command(gpa, .{ .provider = .claude, .session_id = "abc", .resume_existing = true, .config_dir = "/h/.claude-friend" });
    defer gpa.free(fc);
    try std.testing.expectEqualStrings("CLAUDE_CONFIG_DIR='/h/.claude-friend' claude --resume 'abc'", fc);
    const k = try copyResume(gpa, .kiro, "/w", "s_2", null);
    defer gpa.free(k);
    try std.testing.expectEqualStrings("cd '/w' && kiro-cli chat --resume-id 's_2'", k);
}

test "uuid is v4, lowercase and valid" {
    var b: [36]u8 = undefined;
    uuidFromBytes(&b, .{ 0xff, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xff, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd });
    try std.testing.expect(validUuid(&b));
    try std.testing.expectEqual(@as(u8, '4'), b[14]);
    try std.testing.expect(b[19] == '8' or b[19] == '9' or b[19] == 'a' or b[19] == 'b');
    try std.testing.expect(!validUuid("nope"));
    try std.testing.expect(!safeWord("a b"));
    try std.testing.expect(safeWord("claude-opus-4[1m]"));
}

test "claude mode presses follow the cycle" {
    try std.testing.expectEqual(ModeAction.none, modeAction(.claude, "plan", "plan"));
    try std.testing.expectEqual(ModeAction{ .shift_tab = 1 }, modeAction(.claude, "default", "acceptEdits"));
    try std.testing.expectEqual(ModeAction{ .shift_tab = 2 }, modeAction(.claude, "default", "plan"));
    try std.testing.expectEqual(ModeAction{ .shift_tab = 3 }, modeAction(.claude, "default", "auto"));
    try std.testing.expectEqual(ModeAction{ .shift_tab = 1 }, modeAction(.claude, "auto", "default"));
    try std.testing.expectEqual(ModeAction{ .shift_tab = 2 }, modeAction(.claude, "plan", "default"));
    // Bypass is outside the cycle: one press lands on Manual, then two more reach Plan.
    try std.testing.expectEqual(ModeAction{ .shift_tab = 3 }, modeAction(.claude, "bypassPermissions", "plan"));
    switch (modeAction(.claude, "default", "bypassPermissions")) {
        .unavailable => {},
        else => return error.TestUnexpectedResult,
    }
}

test "kiro modes relaunch with the flag" {
    switch (modeAction(.kiro, "vibe", "spec")) {
        .relaunch => |m| try std.testing.expectEqualStrings("spec", m),
        else => return error.TestUnexpectedResult,
    }
    switch (modeAction(.kiro, "spec", "vibe")) {
        .relaunch => |m| try std.testing.expectEqualStrings("default", m),
        else => return error.TestUnexpectedResult,
    }
    switch (modeAction(.kiro, "vibe", "plan")) {
        .unavailable => {},
        else => return error.TestUnexpectedResult,
    }
    try std.testing.expect(!midTurn(.{ .relaunch = "spec" }));
    try std.testing.expect(midTurn(.{ .shift_tab = 2 }));
}

test "pending queue: busy picks wait, newest replaces, order model then mode" {
    var p = Pending{};
    try std.testing.expect(p.isEmpty());
    try std.testing.expect(!p.pick(.mode, "spec", true, false));
    try std.testing.expect(!p.pick(.model, "opus", true, false));
    try std.testing.expect(!p.pick(.model, "sonnet", true, false));
    try std.testing.expectEqualStrings("sonnet", p.value(.model).?);
    try std.testing.expect(p.next(true) == null);
    const a = p.next(false).?;
    try std.testing.expectEqual(Field.model, a.field);
    try std.testing.expectEqualStrings("sonnet", a.buf[0..a.len]);
    const b = p.next(false).?;
    try std.testing.expectEqual(Field.mode, b.field);
    try std.testing.expect(p.next(false) == null);
    // A mid-turn pick applies at once and clears an older queued pick.
    _ = p.pick(.mode, "plan", true, false);
    try std.testing.expect(p.pick(.mode, "auto", true, true));
    try std.testing.expect(p.value(.mode) == null);
    // Idle: applies at once.
    try std.testing.expect(p.pick(.effort, "high", false, false));
    p.clear();
    try std.testing.expect(p.isEmpty());
}

test "safe typing follows the screen" {
    try std.testing.expect(typePlan(.claude, .no_box) == .refuse);
    try std.testing.expect(typePlan(.claude, .multi_line) == .refuse);
    try std.testing.expect(typePlan(.claude, .{ .one_line = "x" }) == .cut_then_type);
    try std.testing.expect(typePlan(.claude, .empty) == .type);
    try std.testing.expect(typePlan(.kiro, .no_box) == .type);
    try std.testing.expectEqual(StopKey.escape, stopKey(.claude));
    try std.testing.expectEqual(StopKey.ctrl_c, stopKey(.kiro));
}

test "slash commands refuse a newline" {
    const gpa = std.testing.allocator;
    const s = (try slashCommand(gpa, "model", "opus")).?;
    defer gpa.free(s);
    try std.testing.expectEqualStrings("/model opus", s);
    try std.testing.expect((try slashCommand(gpa, "model", "a\nb")) == null);
}

test "kiro model list and model matching" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const m = kiroModels(arena.allocator(), "{\"models\":[{\"model_id\":\"auto\",\"model_name\":\"Auto\",\"rate_multiplier\":1},{\"model_id\":\"opus\",\"rate_multiplier\":2.5},{\"x\":1}]}");
    try std.testing.expectEqual(@as(usize, 2), m.len);
    try std.testing.expectEqualStrings("1x", m[0].rate.?);
    try std.testing.expectEqualStrings("opus", m[1].name);
    try std.testing.expectEqualStrings("2.5x", m[1].rate.?);
    try std.testing.expectEqual(@as(usize, 0), kiroModels(arena.allocator(), "garbage").len);
    try std.testing.expect(sameModel("claude-opus-4", "opus", null));
    try std.testing.expect(sameModel("Opus", "x", "opus"));
    try std.testing.expect(!sameModel(null, "opus", null));
    try std.testing.expect(!sameModel("", "opus", null));
}

/// How long a "not installed" answer stands before the next probe (R1: `installed()` runs on every redraw of the bar).
pub const probe_ttl_s: i64 = 5;

/// Whether a CLI that was last probed at `last` (0 never) should be probed again at `now`.
pub fn probeDue(last: i64, now: i64) bool {
    return last == 0 or now < last or now - last >= probe_ttl_s;
}

test "a missing CLI is probed once, then again after the ttl" {
    try std.testing.expect(probeDue(0, 1000));
    try std.testing.expect(!probeDue(1000, 1000));
    try std.testing.expect(!probeDue(1000, 1000 + probe_ttl_s - 1));
    try std.testing.expect(probeDue(1000, 1000 + probe_ttl_s));
    // The clock stepped back: probe rather than wait for it to catch up.
    try std.testing.expect(probeDue(1000, 900));
}

test "agent-path goes in front of PATH, quoted" {
    const a = std.testing.allocator;
    const e = try pathPrefix(a, "");
    defer a.free(e);
    try std.testing.expectEqualStrings("", e);
    const p = try pathPrefix(a, "/opt/x bin: ~/it's :\n:/y");
    defer a.free(p);
    try std.testing.expectEqualStrings("export PATH='/opt/x bin':'~/it'\\''s':'/y':\"$PATH\"; ", p);
}

fn fakeProbe(p: [:0]const u8) bool {
    return std.mem.eql(u8, p, "/n/v22/bin/claude") or std.mem.eql(u8, p, "/usr/bin/kiro-cli");
}

test "marked PATH ignores rc-file noise and an unfinished answer" {
    try std.testing.expectEqualStrings("/a:/b", markedPath("welcome\n__MT_PATH__/a:/b__MT_PATH__").?);
    try std.testing.expectEqualStrings("/a", markedPath("__MT_PATH__ /a\n__MT_PATH__tail").?);
    try std.testing.expect(markedPath("banner only") == null);
    try std.testing.expect(markedPath("__MT_PATH__/a:/b") == null);
    try std.testing.expect(markedPath("__MT_PATH____MT_PATH__") == null);
}

test "a CLI is found in any PATH folder, and only there" {
    try std.testing.expect(pathHas("/usr/bin:/n/v22/bin", "claude", fakeProbe));
    try std.testing.expect(pathHas("::/usr/bin", "kiro-cli", fakeProbe));
    try std.testing.expect(!pathHas("/usr/bin:/bin", "claude", fakeProbe));
    try std.testing.expect(!pathHas("", "claude", fakeProbe));
}
