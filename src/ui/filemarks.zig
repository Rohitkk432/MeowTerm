//! What the file views share about the window's folder and the agent's latest turn: the folder Go to File works in,
//! and the "+n -m" marks with a pulsing point (Kore `Touch`). Kept from the removed explorer.
const std = @import("std");
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const theme = @import("theme.zig");
const agents = @import("../agent/manager.zig");
const rowanim = @import("rowanim.zig");
const runtime = @import("../ghostty/runtime.zig");
const Win = window.Win;

fn z(v: f64) f64 {
    return look.z(v);
}

/// The folder Go to File works in: the window's folder, else the default folder, else the active tab's.
pub fn rootFor(w: *Win) []const u8 {
    if (w.model.folder) |f| return f;
    if (runtime.defaultFolder()) |d| return d;
    if (w.model.active != 0) if (w.model.activeCwd(w.model.active)) |c| return c;
    return std.mem.span(std.c.getenv("HOME") orelse "/");
}

/// The point pulses (Kore `BlinkingDot`: 0.5 s each way down to 35 percent); the caller redraws while `pulse_wanted`.
pub var pulse_wanted = false;

extern fn CFAbsoluteTimeGetCurrent() f64;

/// "+n -m" right-aligned at `right`, a point before it while the agent still writes; returns the left edge used.
pub fn drawTouch(t: agents.TurnTouch, right: f64, cy: f64, p: theme.Palette) f64 {
    const fs = z(look.font.caption);
    var x = right;
    var nb: [24]u8 = undefined;
    if (t.removed > 0) {
        const s = std.fmt.bufPrint(&nb, "\u{2212}{d}", .{t.removed}) catch "";
        const w_ = draw.textWidth(s, fs, .regular) + 2;
        x -= w_;
        draw.textMid(s, x, cy, w_, fs, p.danger, .regular);
        x -= z(look.space.xs);
    }
    if (t.added > 0) {
        const s = std.fmt.bufPrint(&nb, "+{d}", .{t.added}) catch "";
        const w_ = draw.textWidth(s, fs, .regular) + 2;
        x -= w_;
        draw.textMid(s, x, cy, w_, fs, p.success, .regular);
        x -= z(look.space.xs);
    }
    if (t.writing) {
        const reduce = overlay.reduceMotion();
        const a = if (reduce) 1 else rowanim.pulseAlpha(@intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0), 500, 0.35);
        if (!reduce) pulse_wanted = true;
        draw.fillRound(.{ .x = x - z(6), .y = cy - z(3), .w = z(6), .h = z(6) }, z(3), p.text, a);
        x -= z(6) + z(look.space.xs);
    }
    return x - z(look.space.xs);
}
