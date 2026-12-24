//! action_cb: what Ghostty tells the host. Unhandled actions return false.
const std = @import("std");
const c = @import("ghostty_c");
const u = @import("../app/objc_util.zig");
const surface_view = @import("surface_view.zig");
const notify = @import("../app/notify.zig");
const runtime = @import("runtime.zig");
const commands = @import("../ui/commands.zig");
const window = @import("../ui/window.zig");
const notifications = @import("../ui/notifications.zig");

pub fn action(_: c.ghostty_app_t, target: c.ghostty_target_s, act: c.ghostty_action_s) callconv(.c) bool {
    const surface: ?*surface_view.Surface = if (target.tag == c.GHOSTTY_TARGET_SURFACE)
        if (target.target.surface) |h| @ptrCast(@alignCast(c.ghostty_surface_userdata(h))) else null
    else
        null;

    switch (act.tag) {
        c.GHOSTTY_ACTION_SET_TITLE => {
            const s = surface orelse return false;
            const title = act.action.set_title.title orelse return false;
            window.setPaneTitle(s, std.mem.span(title));
            return true;
        },
        c.GHOSTTY_ACTION_PWD => {
            const s = surface orelse return false;
            const p = act.action.pwd.pwd orelse return false;
            window.setPaneCwd(s, std.mem.span(p));
            return true;
        },
        c.GHOSTTY_ACTION_MOUSE_SHAPE => {
            surface_view.setCursor(act.action.mouse_shape);
            return true;
        },
        c.GHOSTTY_ACTION_RING_BELL => {
            u.log("action bell", .{});
            if (surface) |s| commands.activity(s, .bell);
            return true;
        },
        c.GHOSTTY_ACTION_DESKTOP_NOTIFICATION => {
            const n = act.action.desktop_notification;
            u.log("action desktop_notification title={s} body={s}", .{ n.title, n.body });
            const from: ?notify.Target = if (surface) |s| (if (window.winOf(s)) |w| .{ .win = w.uid, .tab = s.tab } else null) else null;
            if (runtime.settings.notify_terminal_card) notify.post(std.mem.span(n.title), std.mem.span(n.body), from);
            if (surface) |s| notifications.recordNotice(window.winOf(s), s.tab, std.mem.span(n.title), std.mem.span(n.body));
            if (surface) |s| commands.activity(s, .notification);
            return true;
        },
        c.GHOSTTY_ACTION_COMMAND_FINISHED => {
            const f = act.action.command_finished;
            if (surface) |s| commands.finished(s, f.exit_code, f.duration);
            return true;
        },
        c.GHOSTTY_ACTION_NEW_TAB => {
            commands.defer_(.new_tab, surface orelse return false, 0);
            return true;
        },
        c.GHOSTTY_ACTION_NEW_WINDOW => {
            commands.defer_(.new_window, surface orelse return false, 0);
            return true;
        },
        c.GHOSTTY_ACTION_CLOSE_TAB => {
            commands.defer_(.close_tab, surface orelse return false, 0);
            return true;
        },
        c.GHOSTTY_ACTION_NEW_SPLIT => {
            const dir: i32 = switch (act.action.new_split) {
                c.GHOSTTY_SPLIT_DIRECTION_DOWN => 1,
                c.GHOSTTY_SPLIT_DIRECTION_LEFT => 2,
                c.GHOSTTY_SPLIT_DIRECTION_UP => 3,
                else => 0,
            };
            commands.defer_(.split, surface orelse return false, dir);
            return true;
        },
        c.GHOSTTY_ACTION_GOTO_SPLIT => {
            const step: i32 = switch (act.action.goto_split) {
                c.GHOSTTY_GOTO_SPLIT_PREVIOUS => -1,
                c.GHOSTTY_GOTO_SPLIT_UP => commands.goto_up,
                c.GHOSTTY_GOTO_SPLIT_DOWN => commands.goto_down,
                c.GHOSTTY_GOTO_SPLIT_LEFT => commands.goto_left,
                c.GHOSTTY_GOTO_SPLIT_RIGHT => commands.goto_right,
                else => 1,
            };
            commands.defer_(.goto_split, surface orelse return false, step);
            return true;
        },
        c.GHOSTTY_ACTION_GOTO_TAB => {
            commands.defer_(.goto_tab, surface orelse return false, @intCast(act.action.goto_tab));
            return true;
        },
        c.GHOSTTY_ACTION_RELOAD_CONFIG => {
            // From a Ghostty `reload_config` binding. Run after the callback returns: it replaces the config.
            commands.postReload();
            return true;
        },
        c.GHOSTTY_ACTION_OPEN_URL => {
            const o = act.action.open_url;
            if (o.url == null) return false;
            // The phone remote asked for a screen dump (`write_screen_file:open,vt`): keep the path instead of opening the file.
            if (surface_view.capture_path) |buf| {
                if (o.len < buf.len) {
                    @memcpy(buf[0..o.len], o.url[0..o.len]);
                    surface_view.capture_len = o.len;
                } else u.log("remote: screen dump path is longer than {d} bytes; the file is left in the temp folder", .{buf.len});
                return true;
            }
            const z = std.heap.c_allocator.dupeSentinel(u8, o.url[0..o.len], 0) catch return false;
            defer std.heap.c_allocator.free(z);
            const url = u.cls("NSURL").msgSend(u.objc.Object, "URLWithString:", .{u.str(z).value});
            _ = u.cls("NSWorkspace").msgSend(u.objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
            return true;
        },
        else => {
            if (std.c.getenv("MEOWTERM_LOG_ACTIONS") != null) u.log("action unhandled tag={d}", .{act.tag});
            return false;
        },
    }
}
