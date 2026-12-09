//! "Install the MeowTerm skill" (round 2, 3n-A). What MeowTerm writes so an agent knows the `meow` commands and its own tab:
//!   Claude: a new skill file `~/.claude/skills/meowterm/SKILL.md`, and one SessionStart hook added to `~/.claude/settings.json`
//!           (a copy is kept as `settings.json.meowterm-backup`; the file is written again as indented JSON).
//!   Kiro:   a new steering file `~/.kiro/steering/meowterm.md`. No hook: Kiro's hook format was not checked.
//!   Codex:  nothing. Its only global file is the user's own AGENTS.md, which MeowTerm never edits.
//! Nothing is written until the user has read this list and confirmed. An existing file that MeowTerm did not write is never
//! replaced. This file is pure Zig: it builds the texts and edits the settings JSON in memory.
const std = @import("std");

pub const marker = "meowterm-skill-v1";

/// The command the Claude hook runs. It prints one line into the session's start context and nothing else.
pub const hook_command = "[ -n \"$MEOWTERM_TAB\" ] && echo \"You run inside MeowTerm tab $MEOWTERM_TAB. The meowterm skill lists the meow commands (meow ls, meow send, meow tab new). [meowterm-skill-v1]\" || true";

pub const skill_body =
    \\# MeowTerm
    \\
    \\You run in a MeowTerm terminal tab. The `meow` command talks to the app. Your own tab is `$MEOWTERM_TAB`;
    \\commands without a tab act on it.
    \\
    \\- `meow ls` lists windows, tabs and groups (`--json` for scripts).
    \\- `meow tab new [--cwd D] [--title T] -- cmd args` opens a tab, for example to run tests while you keep working.
    \\- `meow send ID TEXT [--enter]` types text into another tab; `meow tab focus ID` shows it.
    \\- `meow tab rename [ID] TITLE` names a tab after your task.
    \\- `meow notify TITLE [BODY]` posts a notification that selects your tab when clicked.
    \\- `meow status working|needs-you|done|idle [TEXT]` reports your state to the sidebar.
    \\
    \\Do not close or type into a tab you did not open unless the user asked. [meowterm-skill-v1]
    \\
;

const skill_head =
    \\---
    \\name: meowterm
    \\description: Use when you run inside a MeowTerm tab and need to open tabs, read the tab list, send text to another tab or report your state with the meow command.
    \\---
    \\
    \\
;

pub fn claudeSkillText(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}{s}", .{ skill_head, skill_body }) catch "";
}

pub fn kiroSteeringText(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{s}", .{skill_body}) catch "";
}

pub const Agent = enum { claude, kiro };

/// One line per write, as the confirm dialog shows it.
pub fn plan(buf: []u8, agent: Agent) []const u8 {
    return switch (agent) {
        .claude => std.fmt.bufPrint(buf,
            \\Creates ~/.claude/skills/meowterm/SKILL.md (a new file, {d} lines).
            \\Adds one SessionStart hook to ~/.claude/settings.json. The file is saved as indented JSON, and a copy of the old one is kept as ~/.claude/settings.json.meowterm-backup.
            \\The hook only prints one line naming your tab. Nothing else is changed.
        , .{std.mem.count(u8, skill_body, "\n") + 5}) catch "",
        .kiro => std.fmt.bufPrint(buf,
            \\Creates ~/.kiro/steering/meowterm.md (a new file, {d} lines).
            \\No hook is added for Kiro. Nothing else is changed.
        , .{std.mem.count(u8, skill_body, "\n")}) catch "",
    };
}

fn hasOurHook(entry: std.json.Value) bool {
    if (entry != .object) return false;
    const hooks = entry.object.get("hooks") orelse return false;
    if (hooks != .array) return false;
    for (hooks.array.items) |h| {
        if (h != .object) continue;
        const cmd = h.object.get("command") orelse continue;
        if (cmd == .string and std.mem.indexOf(u8, cmd.string, marker) != null) return true;
    }
    return false;
}

/// `settings` (the text of settings.json, empty for a new file) with the hook added. Null when it is there already.
/// An invalid file is an error: it is never overwritten.
pub fn addHook(gpa: std.mem.Allocator, settings: []const u8) !?[]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root: std.json.Value = if (std.mem.trim(u8, settings, " \r\n\t").len == 0) .{ .object = .empty } else try std.json.parseFromSliceLeaky(std.json.Value, a, settings, .{});
    if (root != .object) return error.NotAnObject;
    const hooks_v = try root.object.getOrPut(a, "hooks");
    if (!hooks_v.found_existing) hooks_v.value_ptr.* = .{ .object = .empty };
    if (hooks_v.value_ptr.* != .object) return error.HooksNotAnObject;
    const ss = try hooks_v.value_ptr.object.getOrPut(a, "SessionStart");
    if (!ss.found_existing) ss.value_ptr.* = .{ .array = std.json.Array.init(a) };
    if (ss.value_ptr.* != .array) return error.SessionStartNotAnArray;
    for (ss.value_ptr.array.items) |e| if (hasOurHook(e)) return null;
    var inner = std.json.ObjectMap.empty;
    try inner.put(a, "type", .{ .string = "command" });
    try inner.put(a, "command", .{ .string = hook_command });
    var list = std.json.Array.init(a);
    try list.append(.{ .object = inner });
    var entry = std.json.ObjectMap.empty;
    try entry.put(a, "hooks", .{ .array = list });
    try ss.value_ptr.array.append(.{ .object = entry });
    return try std.json.Stringify.valueAlloc(gpa, root, .{ .whitespace = .indent_2 });
}

/// `settings` without the hook MeowTerm added. Null when it is not there.
pub fn removeHook(gpa: std.mem.Allocator, settings: []const u8) !?[]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try std.json.parseFromSliceLeaky(std.json.Value, a, settings, .{});
    if (root != .object) return error.NotAnObject;
    const hooks = root.object.getPtr("hooks") orelse return null;
    if (hooks.* != .object) return null;
    const ss = hooks.object.getPtr("SessionStart") orelse return null;
    if (ss.* != .array) return null;
    var removed = false;
    var i: usize = 0;
    while (i < ss.array.items.len) {
        if (hasOurHook(ss.array.items[i])) {
            _ = ss.array.orderedRemove(i);
            removed = true;
        } else i += 1;
    }
    if (!removed) return null;
    // Leave no empty shell behind: the array, and `hooks`, go when removing ours emptied them.
    if (ss.array.items.len == 0) _ = hooks.object.orderedRemove("SessionStart");
    if (hooks.object.count() == 0) _ = root.object.orderedRemove("hooks");
    return try std.json.Stringify.valueAlloc(gpa, root, .{ .whitespace = .indent_2 });
}

/// True when `text` is a file MeowTerm wrote (so it may be replaced or removed).
pub fn isOurs(text: []const u8) bool {
    return std.mem.indexOf(u8, text, marker) != null;
}

test "the hook is added to a new file, to one with other hooks, and only once" {
    const gpa = std.testing.allocator;
    const fresh = (try addHook(gpa, "")).?;
    defer gpa.free(fresh);
    try std.testing.expect(std.mem.indexOf(u8, fresh, "SessionStart") != null);
    try std.testing.expect(std.mem.indexOf(u8, fresh, "MEOWTERM_TAB") != null);
    try std.testing.expect((try addHook(gpa, fresh)) == null);

    const existing =
        \\{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo done"}]}],"SessionStart":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}
    ;
    const merged = (try addHook(gpa, existing)).?;
    defer gpa.free(merged);
    try std.testing.expect(std.mem.indexOf(u8, merged, "echo done") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "echo mine") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged, "\"model\": \"opus\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, merged, marker) != null);
}

test "remove takes out only our hook, and a broken file is an error" {
    const gpa = std.testing.allocator;
    const existing =
        \\{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}
    ;
    const merged = (try addHook(gpa, existing)).?;
    defer gpa.free(merged);
    const back = (try removeHook(gpa, merged)).?;
    defer gpa.free(back);
    try std.testing.expect(std.mem.indexOf(u8, back, marker) == null);
    try std.testing.expect(std.mem.indexOf(u8, back, "echo mine") != null);
    try std.testing.expect((try removeHook(gpa, back)) == null);
    try std.testing.expectError(error.SyntaxError, addHook(gpa, "{not json"));
    try std.testing.expectError(error.NotAnObject, addHook(gpa, "[1]"));
}

test "the plan names every file and the texts carry the marker" {
    var b: [1024]u8 = undefined;
    try std.testing.expect(std.mem.indexOf(u8, plan(&b, .claude), "settings.json.meowterm-backup") != null);
    try std.testing.expect(std.mem.indexOf(u8, plan(&b, .kiro), "~/.kiro/steering/meowterm.md") != null);
    var t: [2048]u8 = undefined;
    try std.testing.expect(isOurs(claudeSkillText(&t)));
    try std.testing.expect(isOurs(kiroSteeringText(&t)));
    try std.testing.expect(std.mem.startsWith(u8, claudeSkillText(&t), "---\nname: meowterm"));
}

test "remove leaves no empty SessionStart or hooks behind" {
    const gpa = std.testing.allocator;
    const added = (try addHook(gpa, "{\"model\":\"opus\"}")).?;
    defer gpa.free(added);
    const out = (try removeHook(gpa, added)).?;
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "SessionStart") == null);
    try std.testing.expect(std.mem.indexOf(u8, out, "hooks") == null);
    try std.testing.expect(std.mem.indexOf(u8, out, "opus") != null);
}
