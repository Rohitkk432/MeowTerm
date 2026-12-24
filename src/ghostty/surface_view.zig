//! The NSView subclass that hosts one ghostty_surface_t. Ghostty installs its own Metal layer on the
//! view, so this class never sets a layer. Ported from Ghostty's SurfaceView_AppKit.swift (MIT) through
//! The reference design's reduced copy.
const std = @import("std");
const c = @import("ghostty_c");
const u = @import("../app/objc_util.zig");
const runtime = @import("runtime.zig");
const keys = @import("../ui/keys.zig");
const keymode = @import("../ui/keymode.zig");
const focus = @import("../ui/focus.zig");
const window = @import("../ui/window.zig");
const commands = @import("../ui/commands.zig");
const sendsel = @import("../ui/sendsel.zig");
const bridge = @import("../ipc/app_host.zig");
const droptext = @import("../model/droptext.zig");
const objc = u.objc;
const gpa = std.heap.c_allocator;

/// While set (main thread only), Ghostty's "open this file" action stores the path here instead of opening it (actions.zig).
pub var capture_path: ?[]u8 = null;
pub var capture_len: usize = 0;

const MOD_CAPS: u64 = 1 << 16;
const MOD_SHIFT: u64 = 1 << 17;
const MOD_CTRL: u64 = 1 << 18;
const MOD_ALT: u64 = 1 << 19;
const MOD_CMD: u64 = 1 << 20;

pub const Surface = struct {
    view: objc.Object,
    handle: c.ghostty_surface_t = null,
    /// UTF-16 length of the IME composition; 0 when none.
    marked_len: u64 = 0,
    /// Set while interpretKeyEvents runs; insertText appends here instead of sending.
    in_key: bool = false,
    texts: std.ArrayList([]u8) = .empty,
    tracking: ?objc.Object = null,
    /// Ids from the model, and the window that owns this surface (a *window.Win).
    pane: u64 = 0,
    tab: u64 = 0,
    owner: ?*anyopaque = null,
    shown: ?bool = null,

    /// `close-confirm`: Ghostty's own answer (a process is running), or always, or never.
    pub fn needsConfirm(self: *const Surface) bool {
        const h = self.handle orelse return false;
        return switch (runtime.settings.close_confirm) {
            .ghostty => c.ghostty_surface_needs_confirm_quit(h),
            .always => true,
            .never => false,
        };
    }

    pub fn completePaste(self: *Surface, st: ?*anyopaque) void {
        const h = self.handle orelse return;
        const pb = u.cls("NSPasteboard").msgSend(objc.Object, "generalPasteboard", .{});
        const ns = pb.msgSend(u.Id, "stringForType:", .{u.str("public.utf8-plain-text").value});
        const text: []const u8 = if (ns != null) u.utf8(u.obj(ns)) else "";
        const z = gpa.dupeSentinel(u8, text, 0) catch return;
        defer gpa.free(z);
        var content = c.ghostty_clipboard_content_s{ .mime = "text/plain", .data = z.ptr, .len = text.len };
        var done = std.mem.zeroes(c.ghostty_clipboard_complete_s);
        done.contents = &content;
        done.contents_len = 1;
        done.confirmed = true;
        c.ghostty_surface_complete_clipboard_request(h, &done, st);
    }

    pub fn sendText(self: *Surface, text: []const u8) void {
        const h = self.handle orelse return;
        c.ghostty_surface_text(h, text.ptr, text.len);
    }

    /// Runs one of Ghostty's own actions on this terminal ("copy_to_clipboard", "paste_from_clipboard", "select_all").
    pub fn perform(self: *Surface, name: []const u8) void {
        const h = self.handle orelse return;
        _ = c.ghostty_surface_binding_action(h, name.ptr, name.len);
    }

    /// Whether the terminal has selected text.
    pub fn hasSelection(self: *const Surface) bool {
        const h = self.handle orelse return false;
        return c.ghostty_surface_has_selection(h);
    }

    /// The selected text, owned by the caller; null when nothing is selected. Never logged.
    pub fn readSelection(self: *const Surface, alloc: std.mem.Allocator) ?[]u8 {
        const h = self.handle orelse return null;
        if (!c.ghostty_surface_has_selection(h)) return null;
        var text = std.mem.zeroes(c.ghostty_text_s);
        if (!c.ghostty_surface_read_selection(h, &text)) return null;
        defer c.ghostty_surface_free_text(h, &text);
        if (text.text == null or text.text_len == 0) return null;
        return alloc.dupe(u8, text.text[0..text.text_len]) catch null;
    }

    /// The visible screen as text, owned by the caller (agent footer, draft and approval checks).
    /// Never logged: it can hold what the user typed.
    pub fn readScreen(self: *const Surface, alloc: std.mem.Allocator) ?[]u8 {
        const h = self.handle orelse return null;
        var sel = std.mem.zeroes(c.ghostty_selection_s);
        sel.top_left = .{ .tag = c.GHOSTTY_POINT_VIEWPORT, .coord = c.GHOSTTY_POINT_COORD_TOP_LEFT, .x = 0, .y = 0 };
        sel.bottom_right = .{ .tag = c.GHOSTTY_POINT_VIEWPORT, .coord = c.GHOSTTY_POINT_COORD_BOTTOM_RIGHT, .x = 0, .y = 0 };
        var text = std.mem.zeroes(c.ghostty_text_s);
        if (!c.ghostty_surface_read_text(h, sel, &text)) return null;
        defer c.ghostty_surface_free_text(h, &text);
        if (text.text == null or text.text_len == 0) return alloc.alloc(u8, 0) catch null;
        return alloc.dupe(u8, text.text[0..text.text_len]) catch null;
    }

    /// Whether the program in the terminal asked for the mouse.
    pub fn mouseCaptured(self: *const Surface) bool {
        const h = self.handle orelse return false;
        return c.ghostty_surface_mouse_captured(h);
    }

    pub fn columns(self: *const Surface) u16 {
        const h = self.handle orelse return 0;
        return c.ghostty_surface_size(h).columns;
    }

    /// Wheel ticks (up is positive) for a program that asked for the mouse. Ghostty reports the wheel at the pointer and drops it when
    /// the pointer is outside, so the pointer is put in the middle and then back where it really is.
    pub fn wheel(self: *Surface, ticks: i32) void {
        const h = self.handle orelse return;
        const b = self.view.getProperty(u.Rect, "bounds");
        c.ghostty_surface_mouse_pos(h, b.w / 2, b.h / 2, 0);
        c.ghostty_surface_mouse_scroll(h, 0, @floatFromInt(ticks), 0);
        var back = u.Point{ .x = -1, .y = -1 };
        const win = self.view.getProperty(u.Id, "window");
        if (win != null) {
            const p = self.view.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(win).getProperty(u.Point, "mouseLocationOutsideOfEventStream"), @as(?*anyopaque, null) });
            if (p.x >= 0 and p.y >= 0 and p.x < b.w and p.y < b.h) back = .{ .x = p.x, .y = b.h - p.y };
        }
        c.ghostty_surface_mouse_pos(h, back.x, back.y, 0);
    }

    /// Asks Ghostty to write the whole screen, history included, as VT text (colours and styles kept) into a temporary file, and
    /// returns that file's path in `buf` (the caller reads it, then deletes it and its folder). Null when Ghostty wrote nothing.
    /// Main thread only: the file is made with the renderer locked, so the cost grows with the scrollback.
    pub fn dumpScreenVt(self: *const Surface, buf: []u8) ?[]const u8 {
        const h = self.handle orelse return null;
        capture_path = buf;
        capture_len = 0;
        defer capture_path = null;
        const act = "write_screen_file:open,vt";
        _ = c.ghostty_surface_binding_action(h, act.ptr, act.len);
        if (capture_len == 0) return null;
        return buf[0..capture_len];
    }

    /// The process that has the terminal in the foreground (the shell, or the CLI running in it); 0 when unknown.
    pub fn foregroundPid(self: *const Surface) i64 {
        const h = self.handle orelse return 0;
        return @intCast(c.ghostty_surface_foreground_pid(h));
    }

    pub fn processExited(self: *const Surface) bool {
        const h = self.handle orelse return true;
        return c.ghostty_surface_process_exited(h);
    }

    /// A key press and release, as if typed. `keycode` is the macOS virtual key (Return 36, Tab 48,
    /// Escape 53, E 14, U 32, C 8). Text sent with `sendText` does not submit a prompt; Return as a key does.
    pub fn pressKey(self: *Surface, keycode: u32, mods: c_uint, codepoint: u32) void {
        const h = self.handle orelse return;
        var input = std.mem.zeroes(c.ghostty_input_key_s);
        input.keycode = keycode;
        input.mods = @intCast(mods);
        input.unshifted_codepoint = codepoint;
        input.action = c.GHOSTTY_ACTION_PRESS;
        _ = c.ghostty_surface_key(h, input);
        input.action = c.GHOSTTY_ACTION_RELEASE;
        _ = c.ghostty_surface_key(h, input);
    }

    /// Presses the key of one digit or lower-case letter that answers a question. `sendText` pastes, and a menu may ignore a paste.
    pub fn pressChar(self: *Surface, ch: u8) void {
        const h = self.handle orelse return;
        const text = [_:0]u8{ch};
        var input = std.mem.zeroes(c.ghostty_input_key_s);
        input.keycode = keyOf(ch) orelse return;
        input.unshifted_codepoint = ch;
        input.text = &text;
        input.action = c.GHOSTTY_ACTION_PRESS;
        _ = c.ghostty_surface_key(h, input);
        input.text = null;
        input.action = c.GHOSTTY_ACTION_RELEASE;
        _ = c.ghostty_surface_key(h, input);
    }

    /// Types what pasteboard `pb` holds, as a drop on this terminal does (see `dropText`), and focuses it. Returns the
    /// text typed, owned by the caller (the E2E `test.drop` reports it); null when nothing was typed.
    pub fn drop(self: *Surface, pb: objc.Object) ?[]u8 {
        if (self.handle == null) return null;
        const text = dropText(pb) orelse return null;
        if (text.len == 0) {
            gpa.free(text);
            return null;
        }
        // The drop lands where the user aimed: that pane takes focus, as a click would.
        focus.surface(self.view);
        self.sendText(text);
        return text;
    }

    /// Surfaces never leave the window: an inactive one is hidden and occluded (DESIGN R6).
    pub fn setVisible(self: *Surface, visible: bool) void {
        if (self.shown == visible) return;
        self.shown = visible;
        self.view.msgSend(void, "setHidden:", .{!visible});
        if (self.handle) |h| c.ghostty_surface_set_occlusion(h, visible);
    }

    /// Frees the Ghostty surface (which ends the shell), takes the view out of the window and
    /// releases it. Only the model sync calls this, when a pane no longer exists.
    pub fn destroy(self: *Surface) void {
        if (self.handle) |h| c.ghostty_surface_free(h);
        self.handle = null;
        unregister(self);
        clearTexts(self);
        self.texts.deinit(gpa);
        self.view.msgSend(void, "removeFromSuperview", .{});
        self.view.msgSend(void, "release", .{});
        gpa.destroy(self);
    }
};

var live: std.ArrayList(*Surface) = .empty;

fn unregister(s: *Surface) void {
    if (std.mem.indexOfScalar(*Surface, live.items, s)) |i| _ = live.swapRemove(i);
}

/// Callbacks that were deferred to the main queue check this before touching a surface.
pub fn isLive(s: *Surface) bool {
    return std.mem.indexOfScalar(*Surface, live.items, s) != null;
}

pub const CreateOpts = struct {
    cwd: ?[:0]const u8 = null,
    command: ?[:0]const u8 = null,
    pane: u64,
    tab: u64,
    owner: ?*anyopaque,
    context: c.ghostty_surface_context_e = c.GHOSTTY_SURFACE_CONTEXT_TAB,
};

var view_class: ?objc.Class = null;

pub fn create(o: CreateOpts) !*Surface {
    const class = view_class orelse blk: {
        view_class = defineViewClass();
        break :blk view_class.?;
    };
    const s = try gpa.create(Surface);
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 800, .h = 500 }});
    s.* = .{ .view = view, .pane = o.pane, .tab = o.tab, .owner = o.owner };
    try live.append(gpa, s);
    errdefer unregister(s);
    view.setInstanceVariable("mt_state", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    registerDrops(view);

    var cfg = c.ghostty_surface_config_new();
    cfg.platform_tag = c.GHOSTTY_PLATFORM_MACOS;
    cfg.platform.macos.nsview = view.value;
    cfg.userdata = s;
    cfg.scale_factor = u.cls("NSScreen").msgSend(objc.Object, "mainScreen", .{}).getProperty(f64, "backingScaleFactor");
    cfg.context = o.context;
    if (o.command) |cmd| cfg.command = cmd.ptr;
    if (o.cwd) |d| cfg.working_directory = d.ptr;
    // Every shell learns which tab and pane it runs in (DESIGN section 7).
    var tab_buf: [24:0]u8 = undefined;
    var pane_buf: [24:0]u8 = undefined;
    const tab_s = std.fmt.bufPrintSentinel(&tab_buf, "{d}", .{o.tab}, 0) catch unreachable;
    const pane_s = std.fmt.bufPrintSentinel(&pane_buf, "{d}", .{o.pane}, 0) catch unreachable;
    // A bottom-panel shell has no tab (tab 0), so it gets no MEOWTERM_TAB.
    var env: [3]c.ghostty_env_var_s = undefined;
    var n_env: usize = 0;
    if (o.tab != 0) {
        env[n_env] = .{ .key = "MEOWTERM_TAB", .value = tab_s.ptr };
        n_env += 1;
    }
    env[n_env] = .{ .key = "MEOWTERM_PANE", .value = pane_s.ptr };
    n_env += 1;
    if (bridge.socketEnv()) |sock| {
        env[n_env] = .{ .key = "MEOWTERM_SOCKET", .value = sock };
        n_env += 1;
    }
    cfg.env_vars = &env;
    cfg.env_var_count = n_env;
    s.handle = c.ghostty_surface_new(runtime.app, &cfg) orelse return error.SurfaceNew;
    u.log("surface created pane={d} tab={d}", .{ o.pane, o.tab });
    return s;
}

fn state(self: u.Id) *Surface {
    return @ptrCast(@alignCast(u.obj(self).getInstanceVariable("mt_state").value));
}

fn defineViewClass() objc.Class {
    return u.defineClass("NSView", "MTSurfaceView", "mt_state", .{
        .{ "acceptsFirstResponder", acceptsFirstResponder },
        .{ "becomeFirstResponder", becomeFirstResponder },
        .{ "resignFirstResponder", resignFirstResponder },
        .{ "viewDidMoveToWindow", viewDidMoveToWindow },
        .{ "viewDidChangeBackingProperties", viewDidChangeBackingProperties },
        .{ "setFrameSize:", setFrameSize },
        .{ "updateTrackingAreas", updateTrackingAreas },
        .{ "performKeyEquivalent:", performKeyEquivalent },
        .{ "keyDown:", keyDown },
        .{ "keyUp:", keyUp },
        .{ "flagsChanged:", flagsChanged },
        .{ "mouseDown:", mouseDown },
        .{ "mouseUp:", mouseUp },
        .{ "rightMouseDown:", rightMouseDown },
        .{ "rightMouseUp:", rightMouseUp },
        .{ "otherMouseDown:", otherMouseDown },
        .{ "otherMouseUp:", otherMouseUp },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseDragged:", mouseMoved },
        .{ "rightMouseDragged:", mouseMoved },
        .{ "otherMouseDragged:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "scrollWheel:", scrollWheel },
        .{ "copy:", copy },
        .{ "paste:", paste },
        .{ "selectAll:", selectAll },
        // NSDraggingDestination
        .{ "draggingEntered:", draggingEntered },
        .{ "draggingUpdated:", draggingEntered },
        .{ "performDragOperation:", performDragOperation },
        // NSTextInputClient
        .{ "hasMarkedText", hasMarkedText },
        .{ "markedRange", markedRange },
        .{ "selectedRange", selectedRange },
        .{ "setMarkedText:selectedRange:replacementRange:", setMarkedText },
        .{ "unmarkText", unmarkText },
        .{ "validAttributesForMarkedText", validAttributesForMarkedText },
        .{ "attributedSubstringForProposedRange:actualRange:", attributedSubstring },
        .{ "insertText:replacementRange:", insertText },
        .{ "characterIndexForPoint:", characterIndexForPoint },
        .{ "firstRectForCharacterRange:actualRange:", firstRect },
        .{ "doCommandBySelector:", doCommandBySelector },
    }, "NSTextInputClient");
}

fn super(self: u.Id) struct { obj: objc.Object, cls: objc.Class } {
    return .{ .obj = u.obj(self), .cls = u.cls("NSView") };
}

// Responder and layout

fn acceptsFirstResponder(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn becomeFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    const s = state(self);
    if (s.handle) |h| c.ghostty_surface_set_focus(h, true);
    window.paneFocused(s);
    return true;
}

fn resignFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    if (state(self).handle) |h| c.ghostty_surface_set_focus(h, false);
    return true;
}

fn syncScale(self: u.Id) void {
    const s = state(self);
    const h = s.handle orelse return;
    const v = u.obj(self);
    const win = v.getProperty(u.Id, "window");
    const scale: f64 = if (win != null) u.obj(win).getProperty(f64, "backingScaleFactor") else u.cls("NSScreen").msgSend(objc.Object, "mainScreen", .{}).getProperty(f64, "backingScaleFactor");
    c.ghostty_surface_set_content_scale(h, scale, scale);
    // Ghostty's layer keeps the scale it was created with unless told, so a 1x display
    // would draw the grid at half size.
    const layer = v.getProperty(u.Id, "layer");
    if (layer != null) u.obj(layer).setProperty("contentsScale", scale);
}

fn syncSize(self: u.Id) void {
    const s = state(self);
    const h = s.handle orelse return;
    const v = u.obj(self);
    const bounds = v.getProperty(u.Rect, "bounds");
    if (bounds.w <= 0 or bounds.h <= 0) return;
    // Ghostty wants backing pixels, not points.
    const px = v.msgSend(u.Rect, "convertRectToBacking:", .{bounds});
    c.ghostty_surface_set_size(h, @intFromFloat(px.w), @intFromFloat(px.h));
    if (std.c.getenv("MEOWTERM_LOG_SIZE") != null) u.log("size {d}x{d} px", .{ px.w, px.h });
}

fn viewDidMoveToWindow(self: u.Id, _: u.Sel) callconv(.c) void {
    const sup = super(self);
    sup.obj.msgSendSuper(sup.cls, void, "viewDidMoveToWindow", .{});
    syncScale(self);
    syncSize(self);
    const visible = u.obj(self).getProperty(u.Id, "window") != null and !u.obj(self).getProperty(bool, "isHidden");
    // The argument means "visible", not "occluded": false pauses the renderer after its first clear.
    if (state(self).handle) |h| c.ghostty_surface_set_occlusion(h, visible);
}

fn viewDidChangeBackingProperties(self: u.Id, _: u.Sel) callconv(.c) void {
    const sup = super(self);
    sup.obj.msgSendSuper(sup.cls, void, "viewDidChangeBackingProperties", .{});
    syncScale(self);
    syncSize(self);
}

fn setFrameSize(self: u.Id, _: u.Sel, size: u.Size) callconv(.c) void {
    const sup = super(self);
    sup.obj.msgSendSuper(sup.cls, void, "setFrameSize:", .{size});
    syncScale(self);
    syncSize(self);
}

fn updateTrackingAreas(self: u.Id, _: u.Sel) callconv(.c) void {
    const s = state(self);
    const sup = super(self);
    sup.obj.msgSendSuper(sup.cls, void, "updateTrackingAreas", .{});
    if (s.tracking) |t| {
        sup.obj.msgSend(void, "removeTrackingArea:", .{t.value});
        t.msgSend(void, "release", .{});
    }
    // mouseEntered/Exited | mouseMoved | activeAlways | inVisibleRect
    const opts: u64 = 0x01 | 0x02 | 0x80 | 0x200;
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, opts, sup.obj.value, @as(?*anyopaque, null) });
    sup.obj.msgSend(void, "addTrackingArea:", .{area.value});
    s.tracking = area;
}

pub fn setCursor(shape: c.ghostty_action_mouse_shape_e) void {
    const name: [:0]const u8 = switch (shape) {
        c.GHOSTTY_MOUSE_SHAPE_TEXT => "IBeamCursor",
        c.GHOSTTY_MOUSE_SHAPE_POINTER => "pointingHandCursor",
        else => "arrowCursor",
    };
    const sel = objc.sel(name);
    const cursor = u.cls("NSCursor").msgSend(objc.Object, sel, .{});
    cursor.msgSend(void, "set", .{});
}

// Keyboard

fn ghosttyMods(flags: u64) c.ghostty_input_mods_e {
    var raw: c_uint = 0;
    if (flags & MOD_SHIFT != 0) raw |= c.GHOSTTY_MODS_SHIFT;
    if (flags & MOD_CTRL != 0) raw |= c.GHOSTTY_MODS_CTRL;
    if (flags & MOD_ALT != 0) raw |= c.GHOSTTY_MODS_ALT;
    if (flags & MOD_CMD != 0) raw |= c.GHOSTTY_MODS_SUPER;
    if (flags & MOD_CAPS != 0) raw |= c.GHOSTTY_MODS_CAPS;
    return raw;
}

fn firstScalar(s: []const u8) u32 {
    if (s.len == 0) return 0;
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 0;
    if (n > s.len) return 0;
    return std.unicode.utf8Decode(s[0..n]) catch 0;
}

/// Characters a key event sends: none for control codes and the function-key private use area.
fn eventText(ev: objc.Object, flags: u64) ?[]const u8 {
    const ns = ev.msgSend(u.Id, "characters", .{});
    if (ns == null) return null;
    const t = u.utf8(u.obj(ns));
    if (t.len == 0) return null;
    const first = firstScalar(t);
    const n = std.unicode.utf8CodepointSequenceLength(@intCast(first)) catch return null;
    if (n == t.len) {
        if (first < 0x20) {
            const ns2 = ev.msgSend(u.Id, "charactersByApplyingModifiers:", .{flags & ~MOD_CTRL});
            if (ns2 == null) return null;
            return u.utf8(u.obj(ns2));
        }
        if (first >= 0xF700 and first <= 0xF8FF) return null;
    }
    return t;
}

/// The macOS virtual key of the characters `pressChar` can press: the digits 1 to 9, y and n.
fn keyOf(ch: u8) ?u32 {
    return switch (ch) {
        '1' => 18,
        '2' => 19,
        '3' => 20,
        '4' => 21,
        '5' => 23,
        '6' => 22,
        '7' => 26,
        '8' => 28,
        '9' => 25,
        'y' => 16,
        'n' => 45,
        else => null,
    };
}

fn sendKey(s: *Surface, action: c.ghostty_input_action_e, ev: objc.Object, translation: objc.Object, text: ?[]const u8, composing: bool) void {
    const h = s.handle orelse return;
    var input = std.mem.zeroes(c.ghostty_input_key_s);
    input.action = action;
    input.keycode = ev.getProperty(u16, "keyCode");
    input.mods = ghosttyMods(ev.getProperty(u64, "modifierFlags"));
    // Control and Command never take part in producing the text.
    input.consumed_mods = ghosttyMods(translation.getProperty(u64, "modifierFlags") & ~(MOD_CTRL | MOD_CMD));
    input.composing = composing;
    const ty = ev.getProperty(u64, "type");
    if (ty == 10 or ty == 11) {
        const ns = ev.msgSend(u.Id, "charactersByApplyingModifiers:", .{@as(u64, 0)});
        if (ns != null) input.unshifted_codepoint = firstScalar(u.utf8(u.obj(ns)));
    }
    if (text) |t| if (t.len > 0 and t[0] >= 0x20) {
        const z = gpa.dupeSentinel(u8, t, 0) catch return;
        defer gpa.free(z);
        input.text = z.ptr;
        _ = c.ghostty_surface_key(h, input);
        return;
    };
    input.text = null;
    _ = c.ghostty_surface_key(h, input);
}

/// Step 1 of key resolution: the MeowTerm table. True when it took the key.
fn tableAction(self: u.Id, ev: objc.Object) bool {
    // Resize mode takes the arrow keys, Esc and Return first.
    if (keymode.active() and ev.getProperty(u64, "type") == 10) {
        const kw: u64 = if (window.winOf(state(self))) |w| w.uid else 0;
        if (keymode.key(ev.getProperty(u16, "keyCode"), kw)) return true;
    }
    const ign = ev.msgSend(u.Id, "charactersIgnoringModifiers", .{});
    if (ign == null) return false;
    const action = keys.lookup(ev.getProperty(u64, "modifierFlags"), u.utf8(u.obj(ign))) orelse return false;
    if (keys.isEditorAction(action)) return false;
    if ((action == .prompt_prev or action == .prompt_next) and !runtime.settings.prompt_jump) return false;
    u.log("keys: {s} from the MeowTerm table", .{@tagName(action)});
    switch (action) {
        .copy => binding(self, "copy_to_clipboard"),
        .paste => binding(self, "paste_from_clipboard"),
        // Structural actions run after this event returns: they can destroy this very view.
        else => commands.post(action),
    }
    return true;
}

/// Key equivalents reach the focused surface before the main menu. Order: MeowTerm table, then
/// Ghostty's own bindings (sent through keyDown so Ghostty performs them), then the menu.
fn performKeyEquivalent(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) bool {
    const v = u.obj(self);
    const ev = u.obj(event);
    if (ev.getProperty(u64, "type") != 10) return false;
    const win = v.getProperty(u.Id, "window");
    if (win == null or u.obj(win).getProperty(u.Id, "firstResponder") != self) return false;
    if (tableAction(self, ev)) return true;
    const h = state(self).handle orelse return false;
    const flags = ev.getProperty(u64, "modifierFlags");
    var input = std.mem.zeroes(c.ghostty_input_key_s);
    input.action = c.GHOSTTY_ACTION_PRESS;
    input.keycode = ev.getProperty(u16, "keyCode");
    input.mods = ghosttyMods(flags);
    const text = eventText(ev, flags) orelse "";
    const z = gpa.dupeSentinel(u8, text, 0) catch return false;
    defer gpa.free(z);
    input.text = if (text.len > 0) z.ptr else null;
    var bflags: c.ghostty_binding_flags_e = 0;
    if (!c.ghostty_surface_key_is_binding(h, input, &bflags)) return false;
    u.log("keys: Ghostty binding (flags={d})", .{bflags});
    keyDown(self, undefined, event);
    return true;
}

fn keyDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const s = state(self);
    const h = s.handle orelse return;
    const ev = u.obj(event);
    if (tableAction(self, ev)) return;
    const flags = ev.getProperty(u64, "modifierFlags");
    const action: c.ghostty_input_action_e = if (ev.getProperty(bool, "isARepeat")) c.GHOSTTY_ACTION_REPEAT else c.GHOSTTY_ACTION_PRESS;

    // Mods the keyboard layout already used (Option's characters) are not sent again.
    const translated = c.ghostty_surface_key_translation_mods(h, ghosttyMods(flags));
    var tflags = flags;
    inline for (.{ .{ c.GHOSTTY_MODS_SHIFT, MOD_SHIFT }, .{ c.GHOSTTY_MODS_CTRL, MOD_CTRL }, .{ c.GHOSTTY_MODS_ALT, MOD_ALT }, .{ c.GHOSTTY_MODS_SUPER, MOD_CMD } }) |p| {
        if (translated & p[0] != 0) tflags |= p[1] else tflags &= ~p[1];
    }
    var translation = ev;
    if (tflags != flags) {
        const chars = ev.msgSend(u.Id, "charactersByApplyingModifiers:", .{tflags});
        const ign = ev.msgSend(u.Id, "charactersIgnoringModifiers", .{});
        const loc = ev.getProperty(u.Point, "locationInWindow");
        translation = u.cls("NSEvent").msgSend(objc.Object, "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:", .{
            ev.getProperty(u64, "type"),                 loc,
            tflags,                                      ev.getProperty(f64, "timestamp"),
            ev.getProperty(i64, "windowNumber"),         @as(?*anyopaque, null),
            if (chars != null) chars else u.str("").value,                if (ign != null) ign else u.str("").value,
            ev.getProperty(bool, "isARepeat"),           ev.getProperty(u16, "keyCode"),
        });
        if (translation.value == null) translation = ev;
    }

    clearTexts(s);
    s.in_key = true;
    const marked_before = s.marked_len > 0;
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{translation.value});
    u.obj(self).msgSend(void, "interpretKeyEvents:", .{arr.value});
    s.in_key = false;

    if (s.texts.items.len > 0) {
        for (s.texts.items) |t| sendKey(s, action, ev, translation, t, false);
    } else {
        sendKey(s, action, ev, translation, eventText(translation, tflags), s.marked_len > 0 or marked_before);
    }
    clearTexts(s);
}

fn keyUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    sendKey(state(self), c.GHOSTTY_ACTION_RELEASE, u.obj(event), u.obj(event), null, false);
}

fn flagsChanged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const ev = u.obj(event);
    const mask: u64 = switch (ev.getProperty(u16, "keyCode")) {
        0x39 => MOD_CAPS,
        0x38, 0x3C => MOD_SHIFT,
        0x3B, 0x3E => MOD_CTRL,
        0x3A, 0x3D => MOD_ALT,
        0x37, 0x36 => MOD_CMD,
        else => return,
    };
    const down = ev.getProperty(u64, "modifierFlags") & mask != 0;
    sendKey(state(self), if (down) c.GHOSTTY_ACTION_PRESS else c.GHOSTTY_ACTION_RELEASE, ev, ev, null, false);
}

fn binding(self: u.Id, action: []const u8) void {
    const h = state(self).handle orelse return;
    _ = c.ghostty_surface_binding_action(h, action.ptr, action.len);
}

fn copy(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    binding(self, "copy_to_clipboard");
}
fn paste(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    binding(self, "paste_from_clipboard");
}
fn selectAll(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    binding(self, "select_all");
}

// Mouse

fn button(self: u.Id, event: u.Id, st: c.ghostty_input_mouse_state_e, b: c.ghostty_input_mouse_button_e) void {
    const h = state(self).handle orelse return;
    _ = c.ghostty_surface_mouse_button(h, st, b, ghosttyMods(u.obj(event).getProperty(u64, "modifierFlags")));
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    focus.surface(u.obj(self));
    button(self, event, c.GHOSTTY_MOUSE_PRESS, c.GHOSTTY_MOUSE_LEFT);
}
fn mouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    button(self, event, c.GHOSTTY_MOUSE_RELEASE, c.GHOSTTY_MOUSE_LEFT);
}
/// A terminal program that asked for the mouse keeps the right button; otherwise it opens MeowTerm's menu
/// (Copy, Paste, Select All, Send Selection to an agent).
fn rightCaptured(self: u.Id) bool {
    const h = state(self).handle orelse return true;
    return c.ghostty_surface_mouse_captured(h);
}
fn rightMouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    if (!rightCaptured(self)) {
        const p = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
        return sendsel.showAt(state(self), p);
    }
    button(self, event, c.GHOSTTY_MOUSE_PRESS, c.GHOSTTY_MOUSE_RIGHT);
}
fn rightMouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    if (!rightCaptured(self)) return;
    button(self, event, c.GHOSTTY_MOUSE_RELEASE, c.GHOSTTY_MOUSE_RIGHT);
}
fn otherMouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    button(self, event, c.GHOSTTY_MOUSE_PRESS, c.GHOSTTY_MOUSE_MIDDLE);
}
fn otherMouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    button(self, event, c.GHOSTTY_MOUSE_RELEASE, c.GHOSTTY_MOUSE_MIDDLE);
}

fn mouseMoved(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const h = state(self).handle orelse return;
    const ev = u.obj(event);
    const p = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ ev.getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const bounds = u.obj(self).getProperty(u.Rect, "bounds");
    c.ghostty_surface_mouse_pos(h, p.x, bounds.h - p.y, ghosttyMods(ev.getProperty(u64, "modifierFlags")));
}

fn mouseExited(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const h = state(self).handle orelse return;
    c.ghostty_surface_mouse_pos(h, -1, -1, ghosttyMods(u.obj(event).getProperty(u64, "modifierFlags")));
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const h = state(self).handle orelse return;
    const ev = u.obj(event);
    var x = ev.getProperty(f64, "scrollingDeltaX");
    var y = ev.getProperty(f64, "scrollingDeltaY");
    const precise = ev.getProperty(bool, "hasPreciseScrollingDeltas");
    if (precise) {
        // Trackpad deltas are doubled to match Ghostty's own feel.
        x *= 2;
        y *= 2;
    }
    // Bit 0: precise. Bits 1 and up: the momentum phase (Ghostty's packing).
    const momentum: c_int = switch (ev.getProperty(u64, "momentumPhase")) {
        1 => 1, // began
        2 => 2, // stationary
        4 => 3, // changed
        8 => 4, // ended
        16 => 5, // cancelled
        32 => 6, // mayBegin
        else => 0,
    };
    const mods: c_int = (if (precise) @as(c_int, 1) else 0) | (momentum << 1);
    c.ghostty_surface_mouse_scroll(h, x, y, mods);
}

// Drag and drop: a dropped file types its path (escaped for the shell), so a screenshot dragged onto an agent's
// prompt is attached; an image with no file (one dragged from a browser) is saved to the temp folder first and its
// path typed; a link or plain text types itself. Nothing is sent with Return: the user reviews and submits.

const pb_file_url = "public.file-url";
const pb_url = "public.url";
const pb_text = "public.utf8-plain-text";
const pb_png = "public.png";
const pb_tiff = "public.tiff";

fn registerDrops(view: objc.Object) void {
    const types = [_]objc.Object{ u.str(pb_file_url), u.str(pb_url), u.str(pb_png), u.str(pb_tiff), u.str(pb_text) };
    var ids: [types.len]u.Id = undefined;
    for (types, 0..) |t, i| ids[i] = t.value;
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObjects:count:", .{ &ids, @as(u64, types.len) });
    view.msgSend(void, "registerForDraggedTypes:", .{arr.value});
}

/// NSDragOperationCopy: the drop adds text, it never moves the file.
fn draggingEntered(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) u64 {
    return if (state(self).handle != null) 1 else 0;
}

fn performDragOperation(self: u.Id, _: u.Sel, info: u.Id) callconv(.c) bool {
    const s = state(self);
    const text = s.drop(u.obj(info).msgSend(objc.Object, "draggingPasteboard", .{})) orelse return false;
    gpa.free(text);
    return true;
}

/// The text a drop types, owned by the caller; null when the pasteboard holds nothing usable.
pub fn dropText(pb: objc.Object) ?[]u8 {
    if (filePaths(pb)) |t| return t;
    if (savedImagePath(pb)) |t| return t;
    for ([_][:0]const u8{ pb_url, pb_text }) |ty| {
        const ns = pb.msgSend(u.Id, "stringForType:", .{u.str(ty).value});
        if (ns != null) return gpa.dupe(u8, u.utf8(u.obj(ns))) catch null;
    }
    return null;
}

/// The dropped files' paths, escaped and joined; null when the drop has no file.
fn filePaths(pb: objc.Object) ?[]u8 {
    const classes = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{u.cls("NSURL").value});
    const yes = u.cls("NSNumber").msgSend(objc.Object, "numberWithBool:", .{true});
    const opts = u.cls("NSDictionary").msgSend(objc.Object, "dictionaryWithObject:forKey:", .{ yes.value, u.str("NSPasteboardURLReadingFileURLsOnlyKey").value });
    const urls = pb.msgSend(u.Id, "readObjectsForClasses:options:", .{ classes.value, opts.value });
    if (urls == null) return null;
    const n = u.obj(urls).msgSend(u64, "count", .{});
    if (n == 0) return null;
    var list: std.ArrayList([]const u8) = .empty;
    defer list.deinit(gpa);
    for (0..n) |i| {
        const url = u.obj(urls).msgSend(objc.Object, "objectAtIndex:", .{@as(u64, i)});
        const path = url.msgSend(u.Id, "path", .{});
        if (path != null) list.append(gpa, u.utf8(u.obj(path))) catch return null;
    }
    if (list.items.len == 0) return null;
    return droptext.joinPaths(gpa, list.items) catch null;
}

/// An image dropped without a file: written as PNG to the temp folder, and that path, escaped. Null when the drop
/// has no image or the file could not be written.
fn savedImagePath(pb: objc.Object) ?[]u8 {
    var data = pb.msgSend(u.Id, "dataForType:", .{u.str(pb_png).value});
    if (data == null) {
        const tiff = pb.msgSend(u.Id, "dataForType:", .{u.str(pb_tiff).value});
        if (tiff == null) return null;
        const rep = u.cls("NSBitmapImageRep").msgSend(u.Id, "imageRepWithData:", .{tiff});
        if (rep == null) return null;
        const props = u.cls("NSDictionary").msgSend(objc.Object, "dictionary", .{});
        // NSBitmapImageFileTypePNG
        data = u.obj(rep).msgSend(u.Id, "representationUsingType:properties:", .{ @as(u64, 4), props.value });
        if (data == null) return null;
    }
    const tmp = u.utf8(u.cls("NSFileManager").msgSend(objc.Object, "defaultManager", .{}).msgSend(objc.Object, "temporaryDirectory", .{}).msgSend(objc.Object, "path", .{}));
    var nb: [1200]u8 = undefined;
    const path = droptext.imageName(&nb, tmp, @intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0)) orelse return null;
    if (!u.obj(data).msgSend(bool, "writeToFile:atomically:", .{ u.strn(path).value, true })) return null;
    u.log("drop: image saved to the temp folder", .{});
    return droptext.joinPaths(gpa, &.{path}) catch null;
}

extern fn CFAbsoluteTimeGetCurrent() f64;

// NSTextInputClient

fn hasMarkedText(self: u.Id, _: u.Sel) callconv(.c) bool {
    return state(self).marked_len > 0;
}

fn markedRange(self: u.Id, _: u.Sel) callconv(.c) u.Range {
    const n = state(self).marked_len;
    return if (n > 0) .{ .location = 0, .length = n } else .{ .location = u.not_found, .length = 0 };
}

fn selectedRange(_: u.Id, _: u.Sel) callconv(.c) u.Range {
    return .{ .location = u.not_found, .length = 0 };
}

fn plainString(any: u.Id) objc.Object {
    const o = u.obj(any);
    if (o.msgSend(bool, "isKindOfClass:", .{u.cls("NSAttributedString").value})) return o.msgSend(objc.Object, "string", .{});
    return o;
}

fn syncPreedit(s: *Surface, text: []const u8) void {
    const h = s.handle orelse return;
    c.ghostty_surface_preedit(h, text.ptr, text.len);
}

fn setMarkedText(self: u.Id, _: u.Sel, string: u.Id, _: u.Range, _: u.Range) callconv(.c) void {
    const s = state(self);
    const ns = plainString(string);
    s.marked_len = ns.msgSend(u64, "length", .{});
    // Outside a key event (a candidate pick), the preedit shows at once.
    if (!s.in_key) syncPreedit(s, u.utf8(ns));
}

fn unmarkText(self: u.Id, _: u.Sel) callconv(.c) void {
    const s = state(self);
    s.marked_len = 0;
    syncPreedit(s, "");
}

fn validAttributesForMarkedText(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.cls("NSArray").msgSend(objc.Object, "array", .{}).value;
}

fn attributedSubstring(_: u.Id, _: u.Sel, _: u.Range, _: ?*anyopaque) callconv(.c) u.Id {
    return null;
}

fn insertText(self: u.Id, _: u.Sel, string: u.Id, _: u.Range) callconv(.c) void {
    const s = state(self);
    const text = u.utf8(plainString(string));
    unmarkText(self, undefined);
    if (s.in_key) {
        const copy_ = gpa.dupe(u8, text) catch return;
        s.texts.append(gpa, copy_) catch gpa.free(copy_);
    } else s.sendText(text);
}

fn characterIndexForPoint(_: u.Id, _: u.Sel, _: u.Point) callconv(.c) u64 {
    return 0;
}

fn firstRect(self: u.Id, _: u.Sel, _: u.Range, _: ?*anyopaque) callconv(.c) u.Rect {
    const s = state(self);
    const h = s.handle orelse return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    const v = u.obj(self);
    const win = v.getProperty(u.Id, "window");
    if (win == null) return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    var x: f64 = 0;
    var y: f64 = 0;
    var w: f64 = 0;
    var ht: f64 = 0;
    c.ghostty_surface_ime_point(h, &x, &y, &w, &ht);
    const bounds = v.getProperty(u.Rect, "bounds");
    const local = u.Rect{ .x = x, .y = bounds.h - y, .w = w, .h = @max(ht, 1) };
    const in_window = v.msgSend(u.Rect, "convertRect:toView:", .{ local, @as(?*anyopaque, null) });
    return u.obj(win).msgSend(u.Rect, "convertRectToScreen:", .{in_window});
}

fn doCommandBySelector(_: u.Id, _: u.Sel, _: u.Sel) callconv(.c) void {}

fn clearTexts(self: *Surface) void {
    for (self.texts.items) |t| gpa.free(t);
    self.texts.clearRetainingCapacity();
}

test "every character that answers a question has its own key" {
    const chars = "123456789yn";
    for (chars, 0..) |a, i| for (chars[0..i]) |b| try std.testing.expect(keyOf(a).? != keyOf(b).?);
    try std.testing.expectEqual(null, keyOf('0'));
}
