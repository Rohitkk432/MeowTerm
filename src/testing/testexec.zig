//! E2E test mode, the AppKit half (docs/dev-notes/e2e/E2E-SPEC.md section 2). Built only with `-Dtest-mode`.
//! Every event is a synthesized NSEvent given to the target window's own sendEvent: (or, for a
//! chord, to its performKeyEquivalent: and the main menu first). The terminal gets its keys the way a
//! real key reaches it: the surface view's keyDown: calls ghostty_surface_key. Nothing here posts a
//! system-wide event, moves the pointer, activates the app or runs AppleScript.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const tc = @import("testcmd.zig");
const proto = @import("../ipc/protocol.zig");
const window = @import("../ui/window.zig");
const overlay = @import("../ui/overlay.zig");
const geometry = @import("../ui/geometry.zig");
const titlerow = @import("../ui/titlerow.zig");
const look = @import("../ui/look.zig");
const control = @import("../agent/control.zig");
const manager = @import("../agent/manager.zig");
const runtime = @import("../ghostty/runtime.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const Win = window.Win;

const Error = error{ NoWindow, NoElement, OutOfMemory, WriteFailed };

fn errMsg(e: anyerror) []const u8 {
    return switch (e) {
        error.NoWindow => "no such window",
        error.NoElement => "no element with that name",
        error.WriteFailed => "could not write the file",
        else => "failed",
    };
}

/// Runs one test command line on the main thread and fills `out` with the reply.
pub fn handle(a: std.mem.Allocator, line: []const u8, out: *proto.Out) void {
    const salvaged = proto.salvageId(line);
    const req = tc.parseRequest(a, line) catch |e| return proto.errReply(out, salvaged, tc.errorMessage(e)) catch {};
    const cmd = tc.command(req) catch |e| return proto.errReply(out, req.id, tc.errorMessage(e)) catch {};
    run(a, req, cmd, out) catch |e| proto.errReply(out, req.id, errMsg(e)) catch {};
}

fn run(a: std.mem.Allocator, req: tc.Request, cmd: tc.Cmd, out: *proto.Out) anyerror!void {
    try proto.okStart(out, req.id);
    switch (cmd) {
        .ping => {},
        .state => try state(a, out),
        .menus => {
            try out.key("menus");
            const bar = u.app().getProperty(u.Id, "mainMenu");
            if (bar == null) try out.raw("[]") else try menuJson(out, u.obj(bar), 0);
        },
        .menu => |path| {
            const bar = u.app().getProperty(u.Id, "mainMenu");
            if (bar == null or !try pressMenu(u.obj(bar), path)) return error.NoElement;
        },
        .elements => {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            try elementsReply(a, ns, out);
        },
        .click => |c| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            const p = try resolve(a, ns, c.at);
            // Which view the click lands on, so a click that does nothing can be told apart from one that misses.
            const hv = hitView(ns, p);
            try out.key("hit");
            try out.str(if (hv == null) "" else try a.dupe(u8, u.utf8(u.obj(hv).msgSend(objc.Object, "className", .{}))));
            try out.key("overlay_before");
            try out.str(overlay.kindOf(ns));
            hover(ns, p);
            var k: i64 = 1;
            while (k <= c.clicks) : (k += 1) {
                mouse(ns, if (c.right) 3 else 1, p, k, c.mods);
                mouse(ns, if (c.right) 4 else 2, p, k, c.mods);
            }
        },
        .move => |t| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            hover(ns, try resolve(a, ns, t));
        },
        .drag => |d| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            const from = try resolve(a, ns, d.from);
            const to = try resolve(a, ns, d.to);
            hover(ns, from);
            mouse(ns, 1, from, 1, 0);
            const steps: f64 = 8;
            var i: f64 = 1;
            while (i <= steps) : (i += 1) {
                const q = u.Point{ .x = from.x + (to.x - from.x) * i / steps, .y = from.y + (to.y - from.y) * i / steps };
                mouse(ns, 6, q, 1, 0);
            }
            mouse(ns, 2, to, 1, 0);
        },
        .scroll => |s| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            scroll(ns, try resolve(a, ns, s.at), s.dx, s.dy);
        },
        .type => |text| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            typeText(ns, text);
        },
        .key => |ch| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            chord(ns, ch);
        },
        .launch => |name| {
            // Only builds the line from the settings: nothing is typed and no CLI starts.
            const p: control.Provider = if (std.mem.eql(u8, name, "claude")) .claude else .kiro;
            const cmd_line = try control.command(a, manager.defaultLaunch(p));
            try out.key("command");
            try out.str(cmd_line);
        },
        .claudeweb => |w| {
            @import("../ui/claudeweb.zig").testSync(w.url, w.timeout_ms);
        },
        .claudeweb_check => @import("../ui/claudeweb.zig").testCheck(),
        .claudeweb_status => {
            const cw = @import("../ui/claudeweb.zig");
            try out.key("busy");
            try out.raw(if (cw.busy) "true" else "false");
        },
        .drop => |d| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            const s = dropTarget(ns) orelse return error.NoElement;
            const pb = u.cls("NSPasteboard").msgSend(objc.Object, "pasteboardWithUniqueName", .{});
            defer pb.msgSend(void, "releaseGlobally", .{});
            pb.msgSend(void, "clearContents", .{});
            if (d.image) {
                // The file's bytes as an image with no file: what a browser drag carries.
                const data = u.cls("NSData").msgSend(u.Id, "dataWithContentsOfFile:", .{u.strn(d.path).value});
                if (data == null) return error.WriteFailed;
                _ = pb.msgSend(bool, "setData:forType:", .{ data, u.str("public.png").value });
            } else {
                const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(d.path).value});
                const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{url.value});
                _ = pb.msgSend(bool, "writeObjects:", .{arr.value});
            }
            const text = s.drop(pb) orelse return error.NoElement;
            defer std.heap.c_allocator.free(text);
            try out.key("typed");
            try out.str(try a.dupe(u8, text));
        },
        .shot => |path| {
            const ns = pickWindow(req.win) orelse return error.NoWindow;
            if (!shot(a, ns, path)) return error.WriteFailed;
            try out.key("path");
            try out.str(path);
        },
    }
    try proto.end(out);
}

// Menus

/// A top-level item is named by its submenu; a plain item by its own title.
fn itemTitle(it: objc.Object) []const u8 {
    const sub = it.getProperty(u.Id, "submenu");
    if (sub != null) {
        const t = u.utf8(u.obj(sub).getProperty(objc.Object, "title"));
        if (t.len > 0) return t;
    }
    return u.utf8(it.getProperty(objc.Object, "title"));
}

fn menuJson(out: *proto.Out, menu: objc.Object, depth: usize) anyerror!void {
    try out.raw("[");
    const items = menu.getProperty(objc.Object, "itemArray");
    const n = items.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n and depth < 6) : (i += 1) {
        const it = items.msgSend(objc.Object, "objectAtIndex:", .{i});
        if (i > 0) try out.raw(",");
        try out.raw("{\"title\":");
        try out.str(itemTitle(it));
        try out.raw(",\"key\":");
        try out.str(u.utf8(it.getProperty(objc.Object, "keyEquivalent")));
        try out.raw(",\"mods\":");
        try out.int(it.getProperty(u64, "keyEquivalentModifierMask"));
        try out.raw(",\"separator\":");
        try out.boolean(it.getProperty(bool, "isSeparatorItem"));
        try out.raw(",\"enabled\":");
        try out.boolean(it.getProperty(bool, "isEnabled"));
        try out.raw(",\"checked\":");
        try out.boolean(it.getProperty(i64, "state") == 1);
        const sub = it.getProperty(u.Id, "submenu");
        if (sub != null) {
            try out.raw(",\"items\":");
            try menuJson(out, u.obj(sub), depth + 1);
        }
        try out.raw("}");
    }
    try out.raw("]");
}

/// Presses the item at `path` ("File/New Tab"): a title per level, separated by '/'.
fn pressMenu(menu: objc.Object, path: []const u8) !bool {
    var m = menu;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        const items = m.getProperty(objc.Object, "itemArray");
        const n = items.msgSend(u64, "count", .{});
        var found = false;
        var i: u64 = 0;
        while (i < n) : (i += 1) {
            const item = items.msgSend(objc.Object, "objectAtIndex:", .{i});
            if (!std.mem.eql(u8, itemTitle(item), part)) continue;
            found = true;
            if (it.peek() == null) {
                m.msgSend(void, "performActionForItemAtIndex:", .{@as(i64, @intCast(i))});
                return true;
            }
            const sub = item.getProperty(u.Id, "submenu");
            if (sub == null) return false;
            m = u.obj(sub);
            break;
        }
        if (!found) return false;
    }
    return false;
}

// Windows

fn windowsArray() objc.Object {
    return u.app().getProperty(objc.Object, "windows");
}

fn titleOf(ns: objc.Object) []const u8 {
    return u.utf8(ns.getProperty(objc.Object, "title"));
}

/// The window a command means. Empty: the newest terminal window, else the first visible one.
/// The terminal a drop goes to: the window's focused one, else any shown one.
fn dropTarget(ns: objc.Object) ?*surface_view.Surface {
    const w = for (window.wins.items) |x| {
        if (!x.dead and x.ns.value == ns.value) break x;
    } else return null;
    const fr = ns.getProperty(u.Id, "firstResponder");
    var fallback: ?*surface_view.Surface = null;
    var it = w.surfaces.iterator();
    while (it.next()) |kv| {
        const s = kv.value_ptr.*;
        if (s.view.value == fr) return s;
        if (fallback == null and s.shown == true) fallback = s;
    }
    return fallback;
}

fn pickWindow(want: []const u8) ?objc.Object {
    const arr = windowsArray();
    const n = arr.msgSend(u64, "count", .{});
    if (want.len == 0) {
        if (window.current()) |w| return w.ns;
    }
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const ns = arr.msgSend(objc.Object, "objectAtIndex:", .{i});
        if (!ns.getProperty(bool, "isVisible")) continue;
        if (want.len == 0 or std.mem.indexOf(u8, titleOf(ns), want) != null) return ns;
    }
    return null;
}

fn contentH(ns: objc.Object) f64 {
    return ns.getProperty(objc.Object, "contentView").getProperty(u.Rect, "frame").h;
}

/// A point or an element's centre, as an AppKit window point (origin bottom-left).
fn resolve(a: std.mem.Allocator, ns: objc.Object, t: tc.Target) Error!u.Point {
    const h = contentH(ns);
    switch (t) {
        .point => |p| return .{ .x = p.x, .y = tc.flipY(h, p.y) },
        .element => |e| {
            const list = try collect(a, ns);
            var seen: usize = 0;
            for (list) |el| {
                if (!std.mem.eql(u8, el.name, e.name)) continue;
                if (e.role.len > 0 and !std.mem.eql(u8, el.role, e.role)) continue;
                if (seen < e.index) {
                    seen += 1;
                    continue;
                }
                return .{ .x = el.x + el.w / 2, .y = tc.flipY(h, el.y + el.h / 2) };
            }
            return error.NoElement;
        },
    }
}

// Events

fn nowSec() f64 {
    return u.cls("NSProcessInfo").msgSend(objc.Object, "processInfo", .{}).msgSend(f64, "systemUptime", .{});
}

fn mouseEvent(ns: objc.Object, ty: u64, p: u.Point, clicks: i64, mods: u64) objc.Object {
    return u.cls("NSEvent").msgSend(objc.Object, "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:", .{
        ty, p, mods, nowSec(), ns.getProperty(i64, "windowNumber"), @as(?*anyopaque, null), @as(i64, 0), clicks, @as(f32, if (ty == 2 or ty == 4 or ty == 5) 0 else 1),
    });
}

/// The view that gets a click at `p`.
fn hitView(ns: objc.Object, p: u.Point) u.Id {
    return ns.getProperty(objc.Object, "contentView").msgSend(u.Id, "hitTest:", .{p});
}

fn isMT(v: objc.Object) bool {
    return std.mem.startsWith(u8, u.utf8(v.msgSend(objc.Object, "className", .{})), "MT");
}

/// A window of an app that is not active swallows its first click (acceptsFirstMouse), and a control's
/// own mouseDown: waits in a tracking loop for events that never come. So the event goes straight
/// to the view the click lands on: MeowTerm's own views get mouseDown: and mouseUp: themselves, a
/// stock button is pressed with performClick:, and any other view takes the first responder.
/// `target` is the view mouse-down chose, kept for the drag and the release.
fn mouse(ns: objc.Object, ty: u64, p: u.Point, clicks: i64, mods: u64) void {
    const ev = mouseEvent(ns, ty, p, clicks, mods);
    if (ty == 1 or ty == 3) drag_target = hitView(ns, p);
    const v = if (drag_target != null) drag_target else hitView(ns, p);
    if (v == null) return;
    const o = u.obj(v);
    if (isMT(o)) {
        const sel: [:0]const u8 = switch (ty) {
            1 => "mouseDown:",
            2 => "mouseUp:",
            3 => "rightMouseDown:",
            4 => "rightMouseUp:",
            else => "mouseDragged:",
        };
        o.msgSend(void, sel, .{ev.value});
    } else if (ty == 1) {
        var c = v;
        while (c != null) : (c = u.obj(c).getProperty(u.Id, "superview")) {
            const co = u.obj(c);
            if (co.msgSend(bool, "isKindOfClass:", .{u.cls("NSButton").value})) {
                co.msgSend(void, "performClick:", .{@as(?*anyopaque, null)});
                break;
            }
            if (co.msgSend(bool, "acceptsFirstResponder", .{})) {
                _ = ns.msgSend(bool, "makeFirstResponder:", .{c});
                break;
            }
        }
    }
    if (ty == 2 or ty == 4) drag_target = null;
}

var drag_target: u.Id = null;

/// A pointer move. The window's tracking areas need the system's own enter events, so the hit view
/// and its superviews get mouseMoved: directly, which is what their tracking area would call.
fn hover(ns: objc.Object, p: u.Point) void {
    const cv = ns.getProperty(objc.Object, "contentView");
    const ev = mouseEvent(ns, 5, p, 0, 0);
    var v = cv.msgSend(u.Id, "hitTest:", .{p});
    var depth: usize = 0;
    while (v != null and depth < 4) : (depth += 1) {
        u.obj(v).msgSend(void, "mouseMoved:", .{ev.value});
        v = u.obj(v).getProperty(u.Id, "superview");
    }
}

extern fn CGEventCreateScrollWheelEvent2(source: ?*anyopaque, units: u32, count: u32, w1: i32, w2: i32, w3: i32) ?*anyopaque;
extern fn CFRelease(p: ?*anyopaque) void;

/// A pixel scroll built from a CGEvent that is only created, never posted. It goes to the view under
/// the point. Its location is not in the window, so a view must read the deltas only.
fn scroll(ns: objc.Object, p: u.Point, dx: f64, dy: f64) void {
    const cg = CGEventCreateScrollWheelEvent2(null, 1, 2, @intFromFloat(dy), @intFromFloat(dx), 0) orelse return;
    defer CFRelease(cg);
    const ev = u.cls("NSEvent").msgSend(objc.Object, "eventWithCGEvent:", .{cg});
    const cv = ns.getProperty(objc.Object, "contentView");
    const v = cv.msgSend(u.Id, "hitTest:", .{p});
    if (v != null) u.obj(v).msgSend(void, "scrollWheel:", .{ev.value});
}

fn keyEvent(ns: objc.Object, ty: u64, flags: u64, chars: []const u8, base: []const u8, code: u16) objc.Object {
    return u.cls("NSEvent").msgSend(objc.Object, "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:", .{
        ty,                                  u.Point{ .x = 0, .y = 0 },
        flags,                               nowSec(),
        ns.getProperty(i64, "windowNumber"), @as(?*anyopaque, null),
        u.strn(chars).value,                 u.strn(base).value,
        false,                               code,
    });
}

fn pressKey(ns: objc.Object, flags: u64, chars: []const u8, base: []const u8, code: u16) void {
    ns.msgSend(void, "sendEvent:", .{keyEvent(ns, 10, flags, chars, base, code).value});
    ns.msgSend(void, "sendEvent:", .{keyEvent(ns, 11, flags, chars, base, code).value});
}

/// Text goes in as key presses: the first responder's keyDown: runs, and for a terminal that calls
/// ghostty_surface_key. Characters with no key (non-ASCII) go in with code 0 and their own text.
fn typeText(ns: objc.Object, text: []const u8) void {
    var i: usize = 0;
    while (i < text.len) {
        const ch = text[i];
        if (ch < 128) {
            i += 1;
            const k = tc.keyFor(ch) orelse {
                pressKey(ns, 0, text[i - 1 .. i], text[i - 1 .. i], 0);
                continue;
            };
            const base = [1]u8{k.base};
            pressKey(ns, if (k.shift) tc.MOD_SHIFT else 0, text[i - 1 .. i], &base, k.code);
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(ch) catch 1;
        const end = @min(text.len, i + len);
        pressKey(ns, 0, text[i..end], text[i..end], 0);
        i = end;
    }
}

/// A chord goes where a real one goes: the window's key equivalents, then the main menu, and when
/// neither takes it, the first responder's keyDown:.
fn chord(ns: objc.Object, ch: tc.Chord) void {
    const down = keyEvent(ns, 10, ch.mods, ch.chars, ch.base, ch.code);
    if (ch.mods & (tc.MOD_CMD | tc.MOD_CTRL) != 0) {
        if (ns.msgSend(bool, "performKeyEquivalent:", .{down.value})) return;
        const menu = u.app().getProperty(u.Id, "mainMenu");
        if (menu != null and u.obj(menu).msgSend(bool, "performKeyEquivalent:", .{down.value})) return;
    }
    ns.msgSend(void, "sendEvent:", .{down.value});
    ns.msgSend(void, "sendEvent:", .{keyEvent(ns, 11, ch.mods, ch.chars, ch.base, ch.code).value});
}

// Screenshot of the window's own views (no Metal layer: the runner's screencapture -l has the whole window)

fn shot(a: std.mem.Allocator, ns: objc.Object, path: []const u8) bool {
    const cv = ns.getProperty(objc.Object, "contentView");
    const b = cv.getProperty(u.Rect, "bounds");
    const rep = cv.msgSend(objc.Object, "bitmapImageRepForCachingDisplayInRect:", .{b});
    cv.msgSend(void, "cacheDisplayInRect:toBitmapImageRep:", .{ b, rep.value });
    const data = rep.msgSend(u.Id, "representationUsingType:properties:", .{ @as(u64, 4), u.cls("NSDictionary").msgSend(objc.Object, "dictionary", .{}).value });
    if (data == null) return false;
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    return u.obj(data).msgSend(bool, "writeToFile:atomically:", .{ u.str(z).value, true });
}

// Elements

const Elem = struct { name: []const u8, role: []const u8, cls: []const u8, ident: []const u8, x: f64, y: f64, w: f64, h: f64 };

fn nsStr(a: std.mem.Allocator, id: u.Id) []const u8 {
    if (id == null) return "";
    const o = u.obj(id);
    if (!o.msgSend(bool, "isKindOfClass:", .{u.cls("NSString").value})) return "";
    return a.dupe(u8, u.utf8(o)) catch "";
}

/// The window's content view and every view below it, plus the accessibility elements the custom
/// drawn views expose (sidebar rows, menu and dialog items) and the title row's buttons. Frames are in
/// the window's own units, origin top-left.
fn collect(a: std.mem.Allocator, ns: objc.Object) Error![]const Elem {
    var list: std.ArrayList(Elem) = .empty;
    const cv = ns.getProperty(objc.Object, "contentView");
    const h = contentH(ns);
    try walk(a, ns, cv, h, &list, 0);
    if (window.current()) |w| if (w.ns.value == ns.value) try titleButtons(a, w, h, &list);
    return list.items;
}

fn topLeft(r: u.Rect, h: f64) u.Rect {
    return .{ .x = r.x, .y = h - (r.y + r.h), .w = r.w, .h = r.h };
}

fn walk(a: std.mem.Allocator, ns: objc.Object, v: objc.Object, h: f64, list: *std.ArrayList(Elem), depth: usize) Error!void {
    if (depth > 24 or list.items.len > 1500) return;
    if (v.getProperty(bool, "isHidden")) return;
    const cls_name = try a.dupe(u8, u.utf8(v.msgSend(objc.Object, "className", .{})));
    const f = topLeft(v.msgSend(u.Rect, "convertRect:toView:", .{ v.getProperty(u.Rect, "bounds"), @as(?*anyopaque, null) }), h);
    const label = nsStr(a, v.msgSend(u.Id, "accessibilityLabel", .{}));
    const mt = std.mem.startsWith(u8, cls_name, "MT");
    if (f.w > 0 and f.h > 0) try list.append(a, .{ .name = label, .role = "view", .cls = cls_name, .ident = "", .x = f.x, .y = f.y, .w = f.w, .h = f.h });
    // Custom drawn views give their rows as accessibility elements, built on demand.
    if (mt and !std.mem.containsAtLeast(u8, cls_name, 1, "Surface")) {
        const kids = v.msgSend(u.Id, "accessibilityChildren", .{});
        if (kids != null and u.obj(kids).msgSend(bool, "isKindOfClass:", .{u.cls("NSArray").value})) {
            const arr = u.obj(kids);
            const n = arr.msgSend(u64, "count", .{});
            var i: u64 = 0;
            while (i < n and i < 400) : (i += 1) {
                const el = arr.msgSend(objc.Object, "objectAtIndex:", .{i});
                if (!el.msgSend(bool, "isKindOfClass:", .{u.cls("NSAccessibilityElement").value})) continue;
                const sr = el.msgSend(u.Rect, "accessibilityFrame", .{});
                const wr = ns.msgSend(u.Rect, "convertRectFromScreen:", .{sr});
                const g = topLeft(wr, h);
                try list.append(a, .{
                    .name = nsStr(a, el.msgSend(u.Id, "accessibilityLabel", .{})),
                    .role = nsStr(a, el.msgSend(u.Id, "accessibilityRole", .{})),
                    .cls = cls_name,
                    .ident = nsStr(a, el.msgSend(u.Id, "accessibilityIdentifier", .{})),
                    .x = g.x,
                    .y = g.y,
                    .w = g.w,
                    .h = g.h,
                });
            }
        }
    }
    const subs = v.getProperty(objc.Object, "subviews");
    const n = subs.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) try walk(a, ns, subs.msgSend(objc.Object, "objectAtIndex:", .{i}), h, list, depth + 1);
}

fn titleButtons(a: std.mem.Allocator, w: *Win, h: f64, list: *std.ArrayList(Elem)) Error!void {
    const tv = w.title_view;
    const b = tv.getProperty(u.Rect, "bounds");
    // The row lays itself out as it draws (folder name, tab strip): do the same before reading the buttons.
    _ = titlerow.sync(w, b.w, b.h);
    const size = look.z(look.title_row.button);
    const top = (b.h - size) / 2;
    if (titlerow.plusInSidebar(w)) {
        const sb = w.side.getProperty(u.Rect, "bounds");
        const bs = look.z(look.sidebar.strip_button);
        const r = topLeft(w.side.msgSend(u.Rect, "convertRect:toView:", .{ u.Rect{ .x = geometry.plusButtonX(sb.w), .y = look.z(look.sidebar.strip_top), .w = bs, .h = bs }, @as(?*anyopaque, null) }), h);
        try list.append(a, .{ .name = "title:new_tab", .role = "titlebutton", .cls = "MTSidebar", .ident = "", .x = r.x, .y = r.y, .w = r.w, .h = r.h });
    }
    inline for (.{ geometry.TitleButton.new_tab, geometry.TitleButton.settings, geometry.TitleButton.artifacts, geometry.TitleButton.history, geometry.TitleButton.awake }) |btn| {
        const r = topLeft(tv.msgSend(u.Rect, "convertRect:toView:", .{ u.Rect{ .x = geometry.titleButtonX(b.w, btn), .y = top, .w = size, .h = size }, @as(?*anyopaque, null) }), h);
        try list.append(a, .{ .name = "title:" ++ @tagName(btn), .role = "titlebutton", .cls = "MTTitleRow", .ident = "", .x = r.x, .y = r.y, .w = r.w, .h = r.h });
    }
}

fn num(o: *proto.Out, v: f64) !void {
    try o.buf.print(o.gpa, "{d:.1}", .{v});
}

fn rectJson(o: *proto.Out, r: u.Rect) !void {
    try o.raw("{\"x\":");
    try num(o, r.x);
    try o.raw(",\"y\":");
    try num(o, r.y);
    try o.raw(",\"w\":");
    try num(o, r.w);
    try o.raw(",\"h\":");
    try num(o, r.h);
    try o.raw("}");
}

fn elementsReply(a: std.mem.Allocator, ns: objc.Object, out: *proto.Out) !void {
    const list = try collect(a, ns);
    try out.key("elements");
    try out.raw("[");
    for (list, 0..) |e, i| {
        if (i > 0) try out.raw(",");
        try out.raw("{\"name\":");
        try out.str(e.name);
        try out.raw(",\"role\":");
        try out.str(e.role);
        try out.raw(",\"class\":");
        try out.str(e.cls);
        try out.raw(",\"ident\":");
        try out.str(e.ident);
        try out.raw(",\"frame\":");
        try rectJson(out, .{ .x = e.x, .y = e.y, .w = e.w, .h = e.h });
        try out.raw("}");
    }
    try out.raw("]");
}

extern "c" fn getpid() c_int;

fn state(a: std.mem.Allocator, out: *proto.Out) !void {
    try out.key("pid");
    try out.int(getpid());
    // `active` must stay false for the whole run: the app is never brought to the front.
    try out.key("active");
    try out.boolean(u.app().getProperty(bool, "isActive"));
    try out.key("zoom");
    try num(out, look.scale);
    try out.key("windows");
    try out.raw("[");
    const arr = windowsArray();
    const n = arr.msgSend(u64, "count", .{});
    var first = true;
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const ns = arr.msgSend(objc.Object, "objectAtIndex:", .{i});
        if (!ns.getProperty(bool, "isVisible")) continue;
        const title = titleOf(ns);
        if (!first) try out.raw(",");
        first = false;
        try out.raw("{\"number\":");
        try out.int(ns.getProperty(i64, "windowNumber"));
        try out.raw(",\"title\":");
        try out.str(title);
        try out.raw(",\"frame\":");
        try rectJson(out, ns.getProperty(u.Rect, "frame"));
        try out.raw(",\"content_h\":");
        try num(out, contentH(ns));
        try out.raw(",\"focus\":");
        const fr = ns.getProperty(u.Id, "firstResponder");
        try out.str(if (fr == null) "" else try a.dupe(u8, u.utf8(u.obj(fr).msgSend(objc.Object, "className", .{}))));
        try out.raw(",\"overlay\":");
        try out.str(overlay.kindOf(ns));
        try out.raw("}");
    }
    try out.raw("]");
    try out.key("terminal_windows");
    try out.int(window.wins.items.len);
    if (window.current()) |w| {
        try out.key("window");
        try out.int(w.ns.getProperty(i64, "windowNumber"));
        try out.key("tabs");
        try out.int(w.model.tabCount());
        try out.key("tab");
        try out.int(w.model.active);
        try out.key("tab_title");
        try out.str(w.model.displayTitle(w.model.active));
        try out.key("pane");
        try out.int(w.activePane() orelse 0);
        try out.key("sidebar_w");
        try num(out, w.currentWidth());
        try out.key("sidebar_visible");
        try out.boolean(w.sidebar_visible and !w.collapsed);
        try out.key("panel");
        try out.boolean(w.model.panel.visible);
    }
}
