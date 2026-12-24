//! What the phone remote reads from and does to the app. Everything here runs on the main thread (the remote's threads
//! reach it through `remote.hop`): it copies the session list and screens into plain structs, and types into panes.
const std = @import("std");
const ws = @import("../model/workspace.zig");
const window = @import("../ui/window.zig");
const agents = @import("../agent/manager.zig");
const st = @import("../agent/state.zig");
const fsutil = @import("../agent/fsutil.zig");
const u = @import("../app/objc_util.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const types = @import("remote_types.zig");
const ansi = @import("remote_ansi.zig");
const gc = @import("ghostty_c");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("../ui/theme.zig");
const proto = @import("protocol.zig");
const program = @import("../agent/program.zig");
const tiles = @import("../ui/tiles.zig");

const gpa = std.heap.c_allocator;

pub const Agent = types.Agent;
pub const State = types.State;
pub const Row = types.Row;
pub const Key = types.Key;
pub const Answer = types.Answer;
pub const put = types.put;
pub const keyByName = types.keyByName;

fn surfaceOf(w: *window.Win, pane: u64) ?*surface_view.Surface {
    const s = w.surfaces.get(pane) orelse return null;
    return if (surface_view.isLive(s)) s else null;
}

fn rowOf(w: *window.Win, t: *const ws.Tab, with_approval: bool) Row {
    var r = Row{ .uid = w.uid, .tab = t.id, .pane = t.active_pane };
    r.title_len = put(&r.title, w.model.displayTitle(t.id));
    if (w.model.paneRef(t.active_pane)) |p| if (p.cwd) |c| {
        r.folder_len = put(&r.folder, c);
    };
    const s = surfaceOf(w, t.active_pane);
    if (s) |sf| r.pgid = sf.foregroundPid();
    if (agents.programOf(w, t.id)) |pn| {
        r.prog_len = put(&r.prog, program.symbolFor(pn));
        if (tiles.programFill(program.symbolFor(pn))) |f| {
            const b = struct {
                fn v(x: f64) u24 {
                    return @intFromFloat(@round(x * 255));
                }
            };
            r.prog_fill = (b.v(f.r) << 16) | (b.v(f.g) << 8) | b.v(f.b);
        }
    }
    const e = agents.entryOfTab(w, t.id) orelse return r;
    const rd = e.reading() orelse return r;
    r.agent = switch (rd.provider) {
        .claude => .claude,
        .codex => .codex,
        .kiro => .kiro,
    };
    const rs = st.rowState(e.state);
    r.state = switch (rs) {
        .needs_you => .needs,
        .working => .working,
        .idle => if (agents.paneDone(w, e.pane)) .done else .idle,
        .unknown => .none,
    };
    r.secs = st.stateSecs(e.state, fsutil.now());
    if (rd.provider == .claude) {
        if (e.acct == 0) {
            r.login_len = put(&r.login, "own");
        } else if (agents.loginInfo(e.acct)) |l| {
            r.login_len = put(&r.login, l.nameText());
            r.borrowed = agents.loginBorrowed(e.acct);
        }
    }
    const tl = @min(e.transcript_len, r.transcript.len);
    @memcpy(r.transcript[0..tl], e.transcript[0..tl]);
    r.transcript_len = tl;
    if (with_approval and r.state == .needs) if (s) |sf| if (sf.readScreen(gpa)) |screen| {
        defer gpa.free(screen);
        var tb: [480]u8 = undefined;
        const tx = types.tailLines(&tb, screen, 8);
        @memcpy(r.approval[0..tx.len], tx);
        r.approval_len = @intCast(tx.len);
    };
    return r;
}

/// Every terminal tab of every window (boards and file tabs are left out). Owned by the caller.
pub fn collect(a: std.mem.Allocator, with_approval: bool) []Row {
    var list: std.ArrayList(Row) = .empty;
    for (window.wins.items) |w| {
        if (w.dead) continue;
        for (w.model.items.items) |*it| switch (it.*) {
            .tab => |*t| if (t.kind() == .terminal) list.append(a, rowOf(w, t, with_approval)) catch break,
            .group => |*g| for (g.tabs.items) |*t| {
                if (t.kind() == .terminal) list.append(a, rowOf(w, t, with_approval)) catch break;
            },
        };
    }
    return list.toOwnedSlice(a) catch &.{};
}

pub fn rowFor(uid: u64, tab: u64, with_approval: bool) ?Row {
    const w = window.byUid(uid) orelse return null;
    if (w.dead) return null;
    const t = w.model.tab(tab) orelse return null;
    if (t.kind() != .terminal) return null;
    return rowOf(w, t, with_approval);
}

/// The window's colours by role, so the phone page looks like the Mac. A built-in theme sends both halves and the phone picks by its
/// own light or dark setting; any other theme sends the one half it has. Main thread.
pub fn themeJson(o: *proto.Out) void {
    var pal = window.palette;
    if (runtime.activePair()) |pair| {
        writeRoles(o, "{\"dark\":{", theme.paint(pal, pair.dark.chrome), theme.of(pair.dark.t.bg), theme.of(pair.dark.t.fg));
        writeRoles(o, ",\"light\":{", theme.paint(pal, pair.light.chrome), theme.of(pair.light.t.bg), theme.of(pair.light.t.fg));
    } else {
        pal = runtime.themePalette();
        writeRoles(o, if (pal.is_light) "{\"light\":{" else "{\"dark\":{", pal, pal.background, pal.text);
    }
    o.raw("}") catch return;
}

fn writeRoles(o: *proto.Out, open: []const u8, p: theme.Palette, bg: theme.Color, fg: theme.Color) void {
    o.raw(open) catch return;
    const roles = [_]struct { []const u8, theme.Color }{
        .{ "ground", p.backdrop },   .{ "surface", p.surface }, .{ "raised", p.surface_raised }, .{ "hover", p.surface_hover },
        .{ "term", bg },             .{ "termfg", fg },         .{ "text", fg },                 .{ "secondary", p.secondary },
        .{ "tertiary", p.tertiary }, .{ "accent", p.accent },   .{ "accent_fg", p.accent_fg },   .{ "success", p.success },
        .{ "warning", p.warning },   .{ "danger", p.danger },   .{ "working", p.working },
    };
    var b: [48]u8 = undefined;
    for (roles, 0..) |r, i| {
        const v = r[1];
        o.raw(std.fmt.bufPrint(&b, "{s}\"{s}\":\"#{x:0>2}{x:0>2}{x:0>2}\"", .{ if (i > 0) "," else "", r[0], byte(v.r), byte(v.g), byte(v.b) }) catch continue) catch return;
    }
    o.raw("}") catch return;
}

fn byte(v: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
}

/// The colours of the Mac terminal now, read from the loaded Ghostty config (theme, light/dark pair, user overrides): the same
/// source the sidebar palette uses (`runtime.themePalette`). Main thread.
pub fn terminalTheme() ansi.Theme {
    var t = ansi.Theme{};
    var col: gc.ghostty_config_color_s = undefined;
    if (gc.ghostty_config_get(runtime.config, &col, "background", "background".len)) t.bg = .{ col.r, col.g, col.b };
    if (gc.ghostty_config_get(runtime.config, &col, "foreground", "foreground".len)) t.fg = .{ col.r, col.g, col.b };
    // shortcut: `cursor-color` may not be readable through the C API (it can be "cell-foreground"); the foreground stands in.
    t.cursor = if (gc.ghostty_config_get(runtime.config, &col, "cursor-color", "cursor-color".len)) .{ col.r, col.g, col.b } else t.fg;
    var pal: gc.ghostty_config_palette_s = undefined;
    if (gc.ghostty_config_get(runtime.config, &pal, "palette", "palette".len)) {
        for (&t.ansi, pal.colors[0..16]) |*dst, src| dst.* = .{ src.r, src.g, src.b };
    }
    return t;
}

/// The longest tail of the dump that is read: the visible rows plus a bounded scrollback. Ghostty writes the whole history (there
/// is no way to ask for less), but only this tail is copied and parsed; the visible rows are at the end.
const dump_tail: usize = 512 * 1024;
/// A path as long as the system allows.
const path_max = 4096;

extern "c" fn fseek(f: *std.c.FILE, off: c_long, whence: c_int) c_int;
extern "c" fn ftell(f: *std.c.FILE) c_long;

/// The VT dump of a surface, the last `dump_tail` bytes from the first full row on; the temporary file and its folder are removed.
fn readDump(sf: *const surface_view.Surface, alloc: std.mem.Allocator) ?[]u8 {
    var pbuf: [path_max]u8 = undefined;
    const path = sf.dumpScreenVt(pbuf[0 .. path_max - 1]) orelse return null;
    // Ghostty keeps the file for whoever asked: ours to delete, only when it is what we expect.
    defer cleanDump(path);
    pbuf[path.len] = 0;
    const pz: [:0]const u8 = pbuf[0..path.len :0];
    const f = std.c.fopen(pz, "r") orelse return null;
    defer _ = std.c.fclose(f);
    _ = fseek(f, 0, 2);
    const size: usize = @intCast(@max(0, ftell(f)));
    const start: usize = if (size > dump_tail) size - dump_tail else 0;
    _ = fseek(f, @intCast(start), 0);
    const buf = alloc.alloc(u8, size - start) catch return null;
    const n = std.c.fread(buf.ptr, 1, buf.len, f);
    var skip: usize = 0;
    if (start > 0) {
        // The cut may be inside a row or a sequence: begin after the next row break.
        const nl = std.mem.indexOfScalar(u8, buf[0..n], '\n') orelse {
            alloc.free(buf);
            return null;
        };
        skip = nl + 1;
    }
    // Shift in place and shrink: one allocation, no second copy of the tail.
    std.mem.copyForwards(u8, buf[0 .. n - skip], buf[skip..n]);
    return alloc.realloc(buf, n - skip) catch buf[0 .. n - skip];
}

var odd_name_logged = false;

fn cleanDump(path: []const u8) void {
    if (!std.mem.endsWith(u8, path, "/screen.txt")) {
        // Not the name upstream Ghostty uses: left alone (it may not be ours), said once.
        if (!odd_name_logged) u.log("remote: screen dump has an unexpected name and is left in the temp folder", .{});
        odd_name_logged = true;
        return;
    }
    var b: [path_max]u8 = undefined;
    if (path.len >= b.len) return;
    @memcpy(b[0..path.len], path);
    b[path.len] = 0;
    _ = std.c.unlink(@ptrCast(&b));
    const dir = path[0 .. path.len - "/screen.txt".len];
    b[dir.len] = 0;
    _ = std.c.rmdir(@ptrCast(&b));
}

/// What the phone needs for one tab, read on the main thread and cheaply: the plain screen, the theme and (when `want_vt`) the
/// tail of the VT dump. Parsing the dump into the phone's coloured text happens on a server thread (remote_core.zig `screenText`),
/// which also decides how often a dump is taken. The strings belong to `a`.
pub fn screenRaw(a: std.mem.Allocator, uid: u64, tab: u64, want_vt: bool, skip_hash: u64) ?types.RawScreen {
    const w = window.byUid(uid) orelse return null;
    const t = w.model.tab(tab) orelse return null;
    const s = surfaceOf(w, t.active_pane) orelse return null;
    const plain = s.readScreen(a) orelse return null;
    var raw = types.RawScreen{ .plain = plain, .theme = terminalTheme(), .mouse = s.mouseCaptured(), .cols = s.columns() };
    raw.hash = types.screenKey(plain, &raw.theme);
    raw.same = skip_hash != 0 and raw.hash == skip_hash;
    if (want_vt and !raw.same) {
        raw.tried = true;
        const t0 = u.nowMs();
        raw.vt = readDump(s, a);
        raw.dump_ms = @intCast(@max(0, u.nowMs() - t0));
    }
    return raw;
}

/// macOS virtual key codes, as `Surface.pressKey` takes them.
pub fn pressKey(uid: u64, tab: u64, k: Key) bool {
    const w = window.byUid(uid) orelse return false;
    const t = w.model.tab(tab) orelse return false;
    const s = surfaceOf(w, t.active_pane) orelse return false;
    switch (k) {
        .esc => s.pressKey(53, 0, 0),
        .ctrl_c => s.pressKey(8, 2, 'c'),
        .tab => s.pressKey(48, 0, '\t'),
        .shift_tab => s.pressKey(48, 1, 0),
        .enter => s.pressKey(36, 0, '\r'),
        .up => s.pressKey(126, 0, 0),
        .down => s.pressKey(125, 0, 0),
        .left => s.pressKey(123, 0, 0),
        .right => s.pressKey(124, 0, 0),
    }
    return true;
}

/// Scrolls the program in the tab's active pane. False when it does not take the mouse: the phone has that tab's history itself, and
/// the Mac's own view must not move.
pub fn wheel(uid: u64, tab: u64, ticks: i32) bool {
    const w = window.byUid(uid) orelse return false;
    const t = w.model.tab(tab) orelse return false;
    const s = surfaceOf(w, t.active_pane) orelse return false;
    if (!s.mouseCaptured()) return false;
    s.wheel(ticks);
    return true;
}

/// Types `text` into the tab's active pane; with `enter` the app's own text-then-Return path submits it.
pub fn typeInto(uid: u64, tab: u64, text: []const u8, enter: bool) bool {
    const w = window.byUid(uid) orelse return false;
    const t = w.model.tab(tab) orelse return false;
    _ = surfaceOf(w, t.active_pane) orelse return false;
    agents.typeText(uid, t.active_pane, text, enter);
    return true;
}

/// Allow, Deny or the numbered answer `pick` for an agent's question. The screen is read again first, in the same main-thread
/// call as the key press: only the question the phone showed (`asked`) is answered, never one that came after it.
pub fn answerApproval(uid: u64, tab: u64, allow: bool, pick: u8, asked: []const u8) Answer {
    const row = rowFor(uid, tab, true) orelse return .gone;
    if (row.approval_len == 0 or !std.mem.eql(u8, row.approvalText(), asked)) return .not_waiting;
    const w = window.byUid(uid) orelse return .gone;
    const s = surfaceOf(w, row.pane) orelse return .gone;
    // In a split tab the row speaks of the agent; the digit must not land in a shell beside it.
    if (!agents.waits(uid, tab, row.pane)) return .not_waiting;
    if (pick > 0) {
        s.pressChar('0' + pick);
        return .ok;
    }
    const prov: agents.Provider = switch (row.agent) {
        .claude => .claude,
        .kiro => .kiro,
        else => return .unsupported,
    };
    const screen = s.readScreen(gpa) orelse return .gone;
    defer gpa.free(screen);
    if (!st.screenNeedsApproval(prov, screen)) return .not_waiting;
    switch (prov) {
        // Claude: Return takes the highlighted "1. Yes", Escape cancels. Kiro: y or n. Unverified against live CLIs.
        .claude => if (allow) s.pressKey(36, 0, '\r') else s.pressKey(53, 0, 0),
        else => s.pressChar(if (allow) 'y' else 'n'),
    }
    return .ok;
}
