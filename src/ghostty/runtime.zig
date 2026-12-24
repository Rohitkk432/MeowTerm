//! The one ghostty_app_t of the process, the runtime callbacks and the config load.
//! All callbacks except wakeup arrive on the main thread, from inside ghostty_app_tick
//! or from a surface call, so they use the Surface pointer in userdata directly.
const std = @import("std");
const applog = @import("../app/log.zig");
const c = @import("ghostty_c");
const u = @import("../app/objc_util.zig");
const surface_view = @import("surface_view.zig");
const actions = @import("actions.zig");
const theme = @import("../ui/theme.zig");
const builtin = @import("../model/builtin_theme.zig");
const custom = @import("../model/customtheme.zig");
const tl = @import("../model/themelist.zig");
const commands = @import("../ui/commands.zig");
const window = @import("../ui/window.zig");
const keys = @import("../ui/keys.zig");
const ws = @import("../model/workspace.zig");
const paths = @import("../app/paths.zig");
const confwatch = @import("../app/confwatch.zig");
const config_mod = @import("../app/config.zig");
const look = @import("../ui/look.zig");
const sys = @import("../ipc/sys.zig");
const zoom_model = @import("../model/zoom.zig");
const gpa = std.heap.c_allocator;

pub var app: c.ghostty_app_t = null;
pub var config: c.ghostty_config_t = null;
/// The MeowTerm config file as last read. Always valid after `init`.
pub var settings: config_mod.Config = undefined;
/// The theme being previewed by the picker, if any. It lives in theme-preview.conf, never in a saved file.
var preview_buf: [128]u8 = undefined;
var preview: ?[]const u8 = null;
/// Called after every reload, for the menu's key equivalents.
pub var on_reload: ?*const fn () void = null;
/// The phone remote's nudge: set only while a remote runs, called from `wakeup` (any thread) for output of any terminal.
var on_output = std.atomic.Value(usize).init(0);

/// Main thread; `wakeup` reads it on any thread, so the pointer travels as an atomic word.
pub fn setOutputHook(hook: ?*const fn () void) void {
    on_output.store(if (hook) |h| @intFromPtr(h) else 0, .release);
}

const resources_default = "/Applications/Ghostty.app/Contents/Resources/ghostty";

/// Reads ~/.config/meowterm/config, logs each bad line, and applies what is not a Ghostty setting.
pub fn loadSettings() void {
    var pb: [600]u8 = undefined;
    const text: []const u8 = blk: {
        const p = paths.meowtermConfig(&pb) orelse break :blk "";
        break :blk paths.readAll(gpa, p) orelse "";
    };
    defer if (text.len > 0) gpa.free(text);
    const fresh = config_mod.parse(gpa, text) catch |e| {
        u.log("meowterm config: not read: {s}", .{@errorName(e)});
        return;
    };
    for (fresh.diags) |d| u.log("meowterm config diagnostic: line {d}: {s}", .{ d.line, d.message });
    u.log("meowterm config loaded, {d} diagnostics", .{fresh.diags.len});
    if (settings_ready) settings.deinit();
    settings = fresh;
    u.overlay_scrollers = fresh.overlay_scrollers;
    settings_ready = true;
    keys.rebuild(settings.binds);
    ws.title_mode = switch (settings.tab_title) {
        .terminal => .terminal,
        .cwd => .cwd,
        .command => .command,
    };
}
var settings_ready = false;

fn supportFile(buf: []u8, name: []const u8) ?[:0]const u8 {
    var db: [600]u8 = undefined;
    const d = paths.supportDir(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

/// The terminal font size of the user's own config, before the zoom is applied. Read from the first
/// config built on each reload.
pub var base_font_size: f64 = 12;

/// A fresh Ghostty config: the user's files, then MeowTerm's override files. The overrides come
/// last so they win over the user's own `theme` line, and Ghostty's own files are never written.
/// `overrides.conf` holds the font family and the zoomed font size (R4, Z1); it needs a second pass
/// because the zoomed size is the user's own `font-size` times the zoom.
fn buildConfig() !c.ghostty_config_t {
    const first = try buildOnce(false, true);
    var size: f32 = 0;
    if (c.ghostty_config_get(first, &size, "font-size", "font-size".len) and size > 0) base_font_size = size;
    if (look.scale == 1 and settings.font_family == null) {
        removeSupport("overrides.conf");
        return first;
    }
    c.ghostty_config_free(first);
    return buildOnce(true, true);
}

fn fileExists(p: [:0]const u8) bool {
    return std.c.access(p, 0) == 0;
}

/// The path of a theme file MeowTerm supplies: one half of a built-in pair ("Tuxedo Light"), written on demand, or custom
/// theme `name` (see model/customtheme.zig) when its file exists. For `theme = <path>`.
fn customLookup(name: []const u8, buf: []u8) ?[]const u8 {
    var fb: [700]u8 = undefined;
    // The user's own file wins over a built-in theme of the same name.
    if (paths.customThemeFile(&fb, name)) |p| if (fileExists(p) and p.len <= buf.len) {
        @memcpy(buf[0..p.len], p);
        return buf[0..p.len];
    };
    if (builtin.halfNamed(name)) |v| {
        var nb: [64]u8 = undefined;
        var tb: [1024]u8 = undefined;
        const file = std.fmt.bufPrint(&nb, "{s}.theme", .{name}) catch return null;
        const half = supportFile(&fb, file) orelse return null;
        _ = paths.writeAll(half, builtin.variantText(&tb, v) orelse return null);
        if (half.len > buf.len) return null;
        @memcpy(buf[0..half.len], half);
        return buf[0..half.len];
    }
    return null;
}

/// Whether the look depends on the light or dark setting of macOS.
pub fn followsSystem() bool {
    return settings.theme_mode == .system or settings.sidebar_theme == .system or tl.parsePair(savedTheme()) != null;
}

/// The theme to write: the saved one (a `light:A,dark:B` pair follows the system by itself) or the built-in one.
fn savedTheme() []const u8 {
    return builtin.effective(settings.theme, settings.ink_default);
}

/// The accent and sidebar colours of the custom theme in use (previewed, else saved), or null for any other theme. A
/// light/dark pair uses the half that matches the system appearance.
fn customExtras() ?custom.Extras {
    var name: []const u8 = preview orelse savedTheme();
    name = shownOf(name).name;
    var fb: [700]u8 = undefined;
    const p = paths.customThemeFile(&fb, name) orelse return null;
    const text = paths.readAll(std.heap.c_allocator, p) orelse return null;
    defer std.heap.c_allocator.free(text);
    if (!custom.isCustomText(text)) return null;
    return custom.parseExtras(text);
}

/// The one theme that shows now, previewed or saved, and whether the dark half of a built-in pair is wanted. A
/// `light:A,dark:B` value follows the system; a single name follows the setting theme-mode.
fn shownOf(value: []const u8) struct { name: []const u8, dark: bool } {
    const dark = if (tl.parsePair(value) != null) systemIsDark() else darkHalf();
    return .{ .name = tl.halfOf(value, dark), .dark = dark };
}

/// The built-in half that shows now, or null for any other theme. A custom theme of the same name wins.
pub fn activeHalf() ?*const builtin.Variant {
    const s = shownOf(preview orelse savedTheme());
    var fb: [700]u8 = undefined;
    if (paths.customThemeFile(&fb, s.name)) |f| if (fileExists(f)) return null;
    if (builtin.pairNamed(s.name)) |p| return p.half(s.dark);
    return builtin.halfNamed(s.name);
}

/// The whole built-in pair, when the theme is one by name: the phone page gets both halves.
pub fn activePair() ?*const builtin.Pair {
    const p = builtin.pairNamed(preview orelse savedTheme()) orelse return null;
    return if (activeHalf() == null) null else p;
}

/// Whether the dark half of a built-in pair shows now (setting theme-mode).
pub fn darkHalf() bool {
    return switch (settings.theme_mode) {
        .system => systemIsDark(),
        .light => false,
        .dark => true,
    };
}

fn increaseContrast() bool {
    return u.cls("NSWorkspace").msgSend(u.objc.Object, "sharedWorkspace", .{}).msgSend(bool, "accessibilityDisplayShouldIncreaseContrast", .{});
}

/// `theme = <value>` for a saved or previewed theme. The built-in MeowTerm theme is written to a theme file in MeowTerm's
/// own support folder and named by path, so it works with no Ghostty themes folder.
fn themeLine(out: []u8, value: []const u8) []const u8 {
    var fb: [700]u8 = undefined;
    var pb: [700]u8 = undefined;
    var rb: [1500]u8 = undefined;
    const file: []const u8 = if (supportFile(&fb, "MeowTerm.theme")) |p| blk: {
        if (builtin.fileText(&pb)) |text| _ = paths.writeAll(p, text);
        break :blk p;
    } else "";
    var hb: [128]u8 = undefined;
    // Only the half in use is written. Of a pair, Ghostty shows the right half but reports the colours of the light one, which
    // the window is painted with. A change of the system appearance loads the config again (see `followsSystem`).
    const shown = shownOf(value);
    var named = shown.name;
    if (builtin.pairNamed(named)) |p| {
        var cb: [700]u8 = undefined;
        if (customLookup(named, &cb) == null) named = builtin.pairValue(&hb, p, if (shown.dark) .dark else .light) orelse named;
    }
    const resolved = builtin.resolve(&rb, named, file, customLookup) orelse return "";
    return std.fmt.bufPrint(out, "theme = {s}\n", .{resolved}) catch "";
}

fn removeSupport(name: []const u8) void {
    var pb: [700]u8 = undefined;
    if (supportFile(&pb, name)) |p| _ = std.c.unlink(p);
}

fn buildOnce(with_overrides: bool, log_diags: bool) !c.ghostty_config_t {
    const cfg = c.ghostty_config_new() orelse return error.GhosttyConfig;
    var gb: [600]u8 = undefined;
    // MeowTerm's own defaults go first, so the user's Ghostty files win: room between the text and the card's edge.
    var db: [700]u8 = undefined;
    if (supportFile(&db, "defaults.conf")) |p| {
        _ = paths.writeAll(p, "window-padding-x = 12\nwindow-padding-y = 8\n");
        c.ghostty_config_load_file(cfg, p.ptr);
    }
    if (paths.ghosttyOverride(&gb)) |p| c.ghostty_config_load_file(cfg, p.ptr) else c.ghostty_config_load_default_files(cfg);
    c.ghostty_config_load_recursive_files(cfg);
    // theme.conf is regenerated from the saved `theme` key on every load.
    var tb: [700]u8 = undefined;
    // No saved theme means the built-in MeowTerm theme.
    if (supportFile(&tb, "theme.conf")) |p| {
        var line: [1600]u8 = undefined;
        const body: []const u8 = themeLine(&line, savedTheme());
        _ = paths.writeAll(p, body);
        if (body.len > 0) c.ghostty_config_load_file(cfg, p.ptr);
    }
    if (preview) |name| {
        var pb: [700]u8 = undefined;
        var line: [1600]u8 = undefined;
        if (supportFile(&pb, "theme-preview.conf")) |p| {
            _ = paths.writeAll(p, themeLine(&line, name));
            c.ghostty_config_load_file(cfg, p.ptr);
        }
    }
    if (with_overrides) {
        var ob: [700]u8 = undefined;
        if (supportFile(&ob, "overrides.conf")) |p| {
            var body: [400]u8 = undefined;
            if (overridesText(&body)) |text| {
                _ = paths.writeAll(p, text);
                c.ghostty_config_load_file(cfg, p.ptr);
            }
        }
    }
    c.ghostty_config_finalize(cfg);
    if (log_diags) {
        const n = c.ghostty_config_diagnostics_count(cfg);
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const d = c.ghostty_config_get_diagnostic(cfg, i);
            u.log("config diagnostic: {s}", .{d.message});
        }
        u.log("config loaded, {d} diagnostics", .{n});
    }
    return cfg;
}

/// The lines of overrides.conf for the current zoom and font, or null when there is nothing to override.
pub fn overridesText(buf: []u8) ?[]const u8 {
    var n: usize = 0;
    if (settings.font_family) |f| {
        if (std.mem.indexOfAny(u8, f, "\r\n") == null) {
            const t = std.fmt.bufPrint(buf[n..], "font-family = \"\"\nfont-family = {s}\n", .{f}) catch return null;
            n += t.len;
        }
    }
    if (look.scale != 1) {
        const t = std.fmt.bufPrint(buf[n..], "font-size = {d}\n", .{zoom_model.fontSize(base_font_size, look.scale)}) catch return null;
        n += t.len;
    }
    return if (n == 0) null else buf[0..n];
}

var folder_buf: [1024]u8 = undefined;

/// The `default-folder` setting, `~` expanded, when it names a folder that exists. Valid until the
/// next call; main thread only.
pub fn defaultFolder() ?[]const u8 {
    const raw = settings.default_folder orelse return null;
    const home = std.mem.span(std.c.getenv("HOME") orelse return null);
    const path = config_mod.expandHome(raw, home, folder_buf[0 .. folder_buf.len - 1]) orelse return null;
    folder_buf[path.len] = 0;
    if (!sys.isDir(@ptrCast(&folder_buf))) return null;
    return path;
}

pub fn init() !void {
    loadSettings();
    // Themes, shell integration and terminfo come from the installed Ghostty.app (read only).
    if (settings.resources_dir) |d| {
        const z = try gpa.dupeSentinel(u8, d, 0);
        defer gpa.free(z);
        _ = setenv("GHOSTTY_RESOURCES_DIR", z.ptr, 1);
    } else if (std.c.getenv("GHOSTTY_RESOURCES_DIR") == null) {
        if (std.c.access(resources_default, 0) == 0) _ = setenv("GHOSTTY_RESOURCES_DIR", resources_default, 1);
    }
    var argv = [_]?[*:0]u8{null};
    if (c.ghostty_init(0, @ptrCast(&argv)) != c.GHOSTTY_SUCCESS) return error.GhosttyInit;

    config = try buildConfig();

    var rt = std.mem.zeroes(c.ghostty_runtime_config_s);
    rt.userdata = null;
    rt.supports_selection_clipboard = false;
    rt.wakeup_cb = wakeup;
    rt.action_cb = actions.action;
    rt.read_clipboard_cb = readClipboard;
    rt.confirm_read_clipboard_cb = confirmReadClipboard;
    rt.write_clipboard_cb = writeClipboard;
    rt.close_surface_cb = closeSurface;
    app = c.ghostty_app_new(&rt, config) orelse return error.GhosttyApp;
    u.log("ghostty app ready", .{});
    syncColorScheme();
}

/// Re-reads both config files and applies them to every surface and to the sidebar (DESIGN P3.1).
/// A bad line is logged and skipped; Ghostty's own settings still apply, like in Ghostty.app.
pub fn reload() void {
    u.log("reload: begin", .{});
    loadSettings();
    const fresh = buildConfig() catch |e| {
        u.log("reload: kept the old config: {s}", .{@errorName(e)});
        return;
    };
    c.ghostty_app_update_config(app, fresh);
    const old = config;
    config = fresh;
    c.ghostty_config_free(old);
    themeChanged();
    if (on_reload) |f| f();
    rebaseWatch();
    u.log("reload: done", .{});
}

// Live reload: the config files are polled once a second and `reload` runs when one changes.

var watcher = confwatch.Watcher{};
var watch_bufs: [6][700]u8 = undefined;

fn watchList(out: *[6][:0]const u8) usize {
    var n: usize = 0;
    if (paths.meowtermConfig(&watch_bufs[n])) |p| {
        out[n] = p;
        n += 1;
    }
    if (paths.ghosttyOverride(&watch_bufs[n])) |p| {
        out[n] = p;
        return n + 1;
    }
    const home = std.mem.span(std.c.getenv("HOME") orelse return n);
    const xdg: []const u8 = if (std.c.getenv("XDG_CONFIG_HOME")) |x| std.mem.span(x) else "";
    const candidates = [_][]const u8{ "config", "config.ghostty" };
    for (candidates) |name| {
        const fmts = [_][]const u8{ "{s}/.config/ghostty/{s}", "{s}/Library/Application Support/com.mitchellh.ghostty/{s}" };
        inline for (fmts) |f| if (n < out.len) {
            if (std.fmt.bufPrintSentinel(&watch_bufs[n], f, .{ home, name }, 0)) |p| {
                out[n] = p;
                n += 1;
            } else |_| {}
        };
    }
    if (xdg.len > 0 and n < out.len) {
        if (std.fmt.bufPrintSentinel(&watch_bufs[n], "{s}/ghostty/config", .{xdg}, 0)) |p| {
            out[n] = p;
            n += 1;
        } else |_| {}
    }
    return n;
}

fn rebaseWatch() void {
    var list: [6][:0]const u8 = undefined;
    const n = watchList(&list);
    watcher.rebase(list[0..n]);
}

fn watchTick(_: ?*anyopaque) callconv(.c) void {
    var list: [6][:0]const u8 = undefined;
    const n = watchList(&list);
    if (watcher.check(list[0..n])) {
        u.log("config file changed on disk: reloading", .{});
        reload();
    }
    u.onMainAfter(1000, null, watchTick);
}

/// Call once after launch.
pub fn startWatching() void {
    rebaseWatch();
    u.onMainAfter(1000, null, watchTick);
}

/// The theme picker's live preview. Null ends it and goes back to the saved theme.
pub fn previewTheme(name: ?[]const u8) void {
    if (name) |n| {
        if (n.len > preview_buf.len) return;
        @memcpy(preview_buf[0..n.len], n);
        preview = preview_buf[0..n.len];
    } else {
        preview = null;
        var pb: [700]u8 = undefined;
        if (supportFile(&pb, "theme-preview.conf")) |p| _ = std.c.unlink(p);
    }
    reload();
}

pub fn previewing() ?[]const u8 {
    return preview;
}

/// One call on the main thread after any config change (A9): colours, window appearance, redraw.
fn themeChanged() void {
    window.palette = themePalette();
    window.refreshTheme();
}

/// The system appearance decides `theme = light:A,dark:B` (A7).
pub fn syncColorScheme() void {
    const a = app orelse return;
    const dark = systemIsDark();
    c.ghostty_app_set_color_scheme(a, if (dark) c.GHOSTTY_COLOR_SCHEME_DARK else c.GHOSTTY_COLOR_SCHEME_LIGHT);
}

pub fn systemIsDark() bool {
    const ap = u.app().getProperty(u.Id, "effectiveAppearance");
    if (ap == null) return false;
    const name = u.utf8(u.obj(ap).getProperty(u.objc.Object, "name"));
    return std.mem.indexOf(u8, name, "Dark") != null;
}

pub fn getColor(key: []const u8) ?theme.Color {
    var c_: c.ghostty_config_color_s = undefined;
    if (!c.ghostty_config_get(config, &c_, key.ptr, key.len)) return null;
    return theme.Color.rgb(c_.r, c_.g, c_.b);
}

/// The sidebar palette from the loaded config, so `theme = light:A,dark:B` and user overrides apply.
pub fn themePalette() theme.Palette {
    if (settings.sidebar_theme == .system) {
        var ansi: [16]theme.Color = undefined;
        for (&ansi, 0..) |*dst, i| dst.* = theme.Color.rgb(@intCast(60 + i * 12), @intCast(60 + i * 12), @intCast(60 + i * 12));
        return if (systemIsDark())
            theme.Palette.derive(theme.Color.rgb(0x1e, 0x1e, 0x1e), theme.Color.rgb(0xe6, 0xe6, 0xe6), &ansi)
        else
            theme.Palette.derive(theme.Color.rgb(0xf5, 0xf5, 0xf5), theme.Color.rgb(0x22, 0x22, 0x22), &ansi);
    }
    const bg = getColor("background") orelse theme.Color.rgb(0x28, 0x2c, 0x34);
    const fg = getColor("foreground") orelse theme.Color.rgb(0xff, 0xff, 0xff);
    var pal: c.ghostty_config_palette_s = undefined;
    var ansi: [16]theme.Color = undefined;
    if (c.ghostty_config_get(config, &pal, "palette", "palette".len)) {
        for (&ansi, pal.colors[0..16]) |*dst, src| dst.* = theme.Color.rgb(src.r, src.g, src.b);
    } else {
        for (&ansi) |*dst| dst.* = fg;
    }
    var pal_out = theme.Palette.derive(bg, fg, &ansi);
    const half = activeHalf();
    if (half) |v| pal_out = theme.paint(pal_out, v.chrome);
    const extras = customExtras();
    if (extras) |e| {
        if (e.accent) |a| {
            pal_out.accent = theme.Color.rgb(a.r, a.g, a.b);
            pal_out.working = pal_out.accent;
            pal_out.accent_fg = if (pal_out.accent.luminance() > 0.5) theme.Color.rgb(0x10, 0x14, 0x18) else theme.Color.rgb(0xff, 0xff, 0xff);
        }
        if (e.sidebar) |s| pal_out.sidebar = theme.Color.rgb(s.r, s.g, s.b);
    }
    // S1: the sidebar, the title row and the gaps share one ground, a step away from the terminal card.
    if (settings.calm_card) pal_out = theme.calmGround(pal_out, half != null or (extras != null and extras.?.sidebar != null));
    // Increase Contrast in System Settings: the quietest text takes the next stronger role, and borders get heavier.
    const strong = increaseContrast();
    @import("../ui/look.zig").contrast = strong;
    if (strong) pal_out.tertiary = pal_out.secondary;
    return pal_out;
}

extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

pub fn setFocus(focused: bool) void {
    if (app) |a| c.ghostty_app_set_focus(a, focused);
}

/// A tick is queued on the main thread and has not started yet.
var tick_pending = std.atomic.Value(bool).init(false);

fn tick(_: ?*anyopaque) callconv(.c) void {
    // Cleared before the tick: a wakeup during it queues the next one, so none is lost.
    tick_pending.store(false, .release);
    if (app) |a| c.ghostty_app_tick(a);
}

// Any thread. Only schedules the tick on the main thread, one at a time: a burst of wakeups (fast output from several
// surfaces) is one queued tick, which drains all the work they announced.
fn wakeup(_: ?*anyopaque) callconv(.c) void {
    applog.bump(&applog.counters.wakeups);
    const hook = on_output.load(.acquire);
    if (hook != 0) @as(*const fn () void, @ptrFromInt(hook))();
    if (tick_pending.swap(true, .acq_rel)) return;
    applog.bump(&applog.counters.wakeups_posted);
    u.onMain(null, tick);
}

fn fromUserdata(ud: ?*anyopaque) ?*surface_view.Surface {
    return @ptrCast(@alignCast(ud orelse return null));
}

fn readClipboard(ud: ?*anyopaque, _: c.ghostty_clipboard_e, state: ?*anyopaque, _: [*c]const [*c]const u8, _: usize, _: bool) callconv(.c) c.ghostty_clipboard_read_result_e {
    const s = fromUserdata(ud) orelse return c.GHOSTTY_CLIPBOARD_READ_UNAVAILABLE;
    s.completePaste(state);
    return c.GHOSTTY_CLIPBOARD_READ_STARTED;
}

// An OSC 52 read asks first in Ghostty. Phase 1 honours only the user's own paste.
fn confirmReadClipboard(ud: ?*anyopaque, _: [*c]const c.ghostty_clipboard_confirm_s, state: ?*anyopaque, req: c.ghostty_clipboard_request_e) callconv(.c) void {
    const s = fromUserdata(ud) orelse return;
    if (req == c.GHOSTTY_CLIPBOARD_REQUEST_PASTE) s.completePaste(state) else if (s.handle) |h| c.ghostty_surface_deny_clipboard_request(h, state);
}

fn writeClipboard(_: ?*anyopaque, _: c.ghostty_clipboard_e, contents: [*c]const c.ghostty_clipboard_content_s, count: usize, _: bool) callconv(.c) void {
    if (contents == null or count == 0) return;
    for (contents[0..count]) |item| {
        const mime = item.mime orelse continue;
        if (!std.mem.eql(u8, std.mem.span(mime), "text/plain")) continue;
        const data = item.data orelse continue;
        const text = u.cls("NSString").msgSend(u.objc.Object, "alloc", .{})
            .msgSend(u.objc.Object, "initWithBytes:length:encoding:", .{ data, item.len, @as(u64, 4) });
        const pb = u.cls("NSPasteboard").msgSend(u.objc.Object, "generalPasteboard", .{});
        _ = pb.msgSend(i64, "clearContents", .{});
        _ = pb.msgSend(bool, "setString:forType:", .{ text.value, u.str("public.utf8-plain-text").value });
        text.msgSend(void, "release", .{});
        u.log("clipboard write {d} bytes", .{item.len});
        return;
    }
}

fn closeSurface(ud: ?*anyopaque, process_alive: bool) callconv(.c) void {
    const s = fromUserdata(ud) orelse return;
    u.log("close_surface (process_alive={})", .{process_alive});
    commands.defer_(.exited, s, 0);
}
