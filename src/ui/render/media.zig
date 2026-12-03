//! Audio and video (Kore `Files/Renderers/MediaRenderer.swift`): AVKit's player with its inline controls. A video is
//! fitted and never scaled past its own size; audio is the `waveform` glyph over its file name and length, with the
//! controls under them (at most 420 wide, 40 tall). It never plays on its own and pauses when the tab is left. The
//! status row says "1920 × 1080 · 3:07" and the size follows.
//! The play position is kept when the view is made again (`kept.zig`); a hidden tab keeps its player.
//! shortcut: a video's turned size (a rotation) is not applied.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const fv_mod = @import("../fileview.zig");
const renderkind = @import("../../model/renderkind.zig");
const c = @import("common.zig");
const kept = @import("kept.zig");

const gpa = std.heap.c_allocator;

const CMTime = extern struct { value: i64, timescale: i32, flags: u32, epoch: i64 };

const Media = struct {
    fv: *fv_mod.FileView,
    host: objc.Object = undefined,
    player: objc.Object = undefined,
    pv: objc.Object = undefined,
    video: bool = false,
    natural: u.Size = .{ .w = 0, .h = 0 },
    name: []u8 = &.{},
    clock_text: [16]u8 = undefined,
    clock_len: usize = 0,
};

var class: ?objc.Class = null;

fn mediaOf(self: u.Id) ?*Media {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn z(v: f64) f64 {
    return look.z(v);
}

fn place(m: *Media) void {
    const b = m.host.getProperty(u.Rect, "bounds");
    if (m.video) {
        const w = if (m.natural.w > 0) @min(m.natural.w, b.w) else b.w;
        const h = if (m.natural.h > 0) @min(m.natural.h, b.h) else b.h;
        m.pv.msgSend(void, "setFrame:", .{u.Rect{ .x = (b.w - w) / 2, .y = (b.h - h) / 2, .w = w, .h = h }});
    } else {
        const w = @min(z(look.media.controls_w), b.w - 2 * z(look.space.xxxl));
        const g = audioGlyphTop(m, b);
        m.pv.msgSend(void, "setFrame:", .{u.Rect{ .x = (b.w - w) / 2, .y = g.controls_y, .w = @max(w, 1), .h = z(look.media.controls_h) }});
    }
}

/// Audio: the glyph, the name, the length and the controls, one over another, 12 apart, centred as a group.
fn audioGlyphTop(m: *const Media, b: u.Rect) struct { glyph_y: f64, name_y: f64, len_y: f64, controls_y: f64 } {
    const gap = z(look.media.gap);
    const glyph_h = z(look.media.glyph);
    const name_h = z(look.font.body) + 5;
    const len_h = if (m.clock_len > 0) z(look.font.label) + 5 else 0;
    const total = glyph_h + gap + name_h + (if (len_h > 0) gap + len_h else 0) + gap + z(look.media.controls_h);
    const top = (b.h - total) / 2;
    const name_y = top + glyph_h + gap;
    const len_y = name_y + name_h + gap;
    return .{ .glyph_y = top, .name_y = name_y, .len_y = len_y, .controls_y = (if (len_h > 0) len_y + len_h else name_y + name_h) + gap };
}

fn drawHost(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const m = mediaOf(self) orelse return;
    const p = c.pal();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, p.background, 1);
    if (m.video) return;
    const g = audioGlyphTop(m, b);
    draw.symbolAt("waveform", b.w / 2, g.glyph_y + z(look.media.glyph) / 2, z(look.media.glyph), look.weight.regular, p.tertiary, 1);
    const fs = z(look.font.body);
    const room = b.w - 2 * z(look.space.xxxl);
    const tw = @min(draw.textWidth(m.name, fs, .medium), room);
    draw.textMid(m.name, (b.w - tw) / 2, g.name_y + fs / 2 + 2, tw + 2, fs, p.text, .medium);
    if (m.clock_len > 0) {
        const t = m.clock_text[0..m.clock_len];
        const lw = draw.textWidth(t, z(look.font.label), .regular);
        draw.textMid(t, (b.w - lw) / 2, g.len_y + z(look.font.label) / 2 + 2, lw + 2, z(look.font.label), p.secondary, .regular);
    }
}

fn resized(self: u.Id, _: u.Sel, _: u.Size) callconv(.c) void {
    const m = mediaOf(self) orelse return;
    place(m);
}

pub fn load(fv: *fv_mod.FileView) void {
    const av_view = objc.getClass("AVPlayerView") orelse {
        fv.state = .unreadable;
        return;
    };
    const asset_cls = objc.getClass("AVURLAsset") orelse return;
    const player_cls = objc.getClass("AVPlayer") orelse return;
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{u.strn(fv.path).value});
    const asset = asset_cls.msgSend(objc.Object, "URLAssetWithURL:options:", .{ url.value, @as(?*anyopaque, null) });
    // A file macOS does not play is a state of its own (Kore: "Its format isn't one macOS plays.").
    if (!asset.getProperty(bool, "isPlayable")) {
        fv.state = .unreadable;
        return;
    }
    if (class == null) class = u.defineClass("NSView", "MTMediaHost", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawHost },
        .{ "resizeSubviewsWithOldSize:", resized },
    }, null);
    const m = gpa.create(Media) catch return;
    m.* = .{ .fv = fv };
    const tracks = asset.msgSend(objc.Object, "tracksWithMediaType:", .{u.str("vide").value});
    m.video = tracks.getProperty(u64, "count") > 0;
    if (m.video) m.natural = tracks.msgSend(objc.Object, "objectAtIndex:", .{@as(u64, 0)}).getProperty(u.Size, "naturalSize");
    m.name = gpa.dupe(u8, std.fs.path.basename(fv.path)) catch &.{};
    const dur = asset.getProperty(CMTime, "duration");
    var seconds: f64 = 0;
    if (dur.flags & 1 != 0 and dur.timescale > 0) seconds = @as(f64, @floatFromInt(dur.value)) / @as(f64, @floatFromInt(dur.timescale));
    if (seconds > 0 and std.math.isFinite(seconds)) m.clock_len = renderkind.clock(&m.clock_text, seconds).len;
    m.player = player_cls.msgSend(objc.Object, "playerWithURL:", .{url.value});
    if (kept.take(fv.path)) |k| if (k.at > 0) {
        m.player.msgSend(void, "seekToTime:", .{CMTime{ .value = @intFromFloat(k.at * 600), .timescale = 600, .flags = 1, .epoch = 0 }});
    };
    const pv = av_view.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    // AVKit's inline controls (AVPlayerViewControlsStyleInline is 1); the video fits (resizeAspect).
    pv.msgSend(void, "setControlsStyle:", .{@as(i64, 1)});
    pv.msgSend(void, "setShowsFullScreenToggleButton:", .{true});
    pv.msgSend(void, "setVideoGravity:", .{u.str("AVLayerVideoGravityResizeAspect").value});
    pv.msgSend(void, "setPlayer:", .{m.player.value});
    m.pv = pv;
    const host = class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    host.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(m))));
    host.msgSend(void, "addSubview:", .{pv.value});
    m.host = host;
    fv.render_ctx = m;
    fv.render_free = free;
    fv_mod.addContent(fv, host);
    place(m);
    // "1920 × 1080 · 3:07" (the size follows).
    var fb: [64]u8 = undefined;
    var n: usize = 0;
    if (m.video and m.natural.w > 0) n += (std.fmt.bufPrint(fb[n..], "{d:.0} \u{00D7} {d:.0} \u{00B7} ", .{ m.natural.w, m.natural.h }) catch @as([]u8, fb[0..0])).len;
    if (m.clock_len > 0) n += (std.fmt.bufPrint(fb[n..], "{s}", .{m.clock_text[0..m.clock_len]}) catch @as([]u8, fb[0..0])).len;
    const sep = " \u{00B7} ";
    if (std.mem.endsWith(u8, fb[0..n], sep)) n -= sep.len;
    fv_mod.setFacts(fv, fb[0..n]);
}

fn free(ctx: ?*anyopaque) void {
    const m: *Media = @ptrCast(@alignCast(ctx orelse return));
    // The tab is left: the player stops.
    m.player.msgSend(void, "pause", .{});
    const now = m.player.getProperty(CMTime, "currentTime");
    if (now.flags & 1 != 0 and now.timescale > 0) kept.save(m.fv.path, .{ .at = @as(f64, @floatFromInt(now.value)) / @as(f64, @floatFromInt(now.timescale)) });
    m.pv.msgSend(void, "setPlayer:", .{@as(?*anyopaque, null)});
    m.host.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    if (m.name.len > 0) gpa.free(m.name);
    gpa.destroy(m);
}
