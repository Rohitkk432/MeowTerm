//! Layout of the launch strip under a terminal that runs no agent: a chip per agent (the name, and a chevron
//! that opens its menu), the folder pill, and the Continue chip. Pure: the UI measures the text and passes the
//! widths. When the window is narrow the Continue chip shrinks to its minimum first, then it goes, then the
//! folder pill goes. The chips themselves always stay.
const std = @import("std");
const look = @import("../ui/look.zig");

pub const gap: f64 = look.agent_bar.gap;
pub const pad: f64 = look.agent_bar.pad;

pub const Kind = enum { claude, claude_chev, kiro, kiro_chev, codex, codex_chev, folder, cont };

pub const Input = struct {
    /// Width of the name part of each agent chip; 0 when that agent is not offered.
    claude: f64 = 0,
    kiro: f64 = 0,
    codex: f64 = 0,
    /// Width of the chevron part.
    chev: f64 = 0,
    /// 0 when the tab has no folder.
    folder: f64 = 0,
    /// Wanted and least width of the Continue chip; 0 when there is nothing to continue.
    cont: f64 = 0,
    cont_min: f64 = 0,
};

pub const Placed = struct { kind: Kind, x: f64, w: f64 };

pub const Plan = struct {
    items: [8]Placed = undefined,
    n: usize = 0,

    fn add(self: *Plan, kind: Kind, x: f64, w: f64) void {
        self.items[self.n] = .{ .kind = kind, .x = x, .w = w };
        self.n += 1;
    }

    pub fn find(self: *const Plan, k: Kind) ?Placed {
        for (self.items[0..self.n]) |it| if (it.kind == k) return it;
        return null;
    }

    pub fn kindAt(self: *const Plan, x: f64) ?Kind {
        for (self.items[0..self.n]) |it| if (x >= it.x and x < it.x + it.w) return it.kind;
        return null;
    }
};

pub fn plan(avail: f64, in: Input) Plan {
    var out = Plan{};
    var x: f64 = pad;
    if (in.claude > 0) {
        out.add(.claude, x, in.claude);
        out.add(.claude_chev, x + in.claude, in.chev);
        x += in.claude + in.chev + gap;
    }
    if (in.kiro > 0) {
        out.add(.kiro, x, in.kiro);
        out.add(.kiro_chev, x + in.kiro, in.chev);
        x += in.kiro + in.chev + gap;
    }
    if (in.codex > 0) {
        out.add(.codex, x, in.codex);
        out.add(.codex_chev, x + in.codex, in.chev);
        x += in.codex + in.chev + gap;
    }
    const room = avail - pad - x;
    const wants_folder = in.folder > 0;
    const wants_cont = in.cont > 0;
    // Everything fits, else the Continue chip gives up width, then goes, then the folder goes.
    var show_folder = wants_folder;
    var cont_w: f64 = if (wants_cont) in.cont else 0;
    const folder_w: f64 = if (wants_folder) in.folder + gap else 0;
    if (folder_w + (if (cont_w > 0) cont_w else 0) > room) cont_w = if (wants_cont) @max(@min(cont_w, room - folder_w), in.cont_min) else 0;
    if (cont_w > 0 and folder_w + cont_w > room) cont_w = 0;
    if (show_folder and folder_w + cont_w > room) show_folder = false;
    if (wants_cont and cont_w == 0 and !show_folder and in.cont_min <= room) cont_w = @min(in.cont, room);
    if (show_folder) {
        out.add(.folder, x, in.folder);
        x += in.folder + gap;
    }
    if (cont_w > 0) out.add(.cont, x, cont_w);
    return out;
}

test "everything fits on a wide strip, chips first, in order" {
    const p = plan(900, .{ .claude = 70, .kiro = 60, .chev = 22, .folder = 90, .cont = 220, .cont_min = 80 });
    try std.testing.expectEqual(@as(usize, 6), p.n);
    try std.testing.expectEqual(pad, p.find(.claude).?.x);
    try std.testing.expectEqual(p.find(.claude).?.x + 70, p.find(.claude_chev).?.x);
    try std.testing.expect(p.find(.folder).?.x > p.find(.kiro_chev).?.x);
    try std.testing.expect(p.find(.cont).?.x > p.find(.folder).?.x);
    try std.testing.expectEqual(@as(f64, 220), p.find(.cont).?.w);
}

test "narrow: Continue shrinks, then goes, then the folder goes; the chips stay" {
    const in = Input{ .claude = 70, .kiro = 60, .chev = 22, .folder = 90, .cont = 220, .cont_min = 80 };
    const chips_end = pad + 70 + 22 + gap + 60 + 22 + gap;
    const shrunk = plan(chips_end + 90 + gap + 150 + pad, in);
    try std.testing.expectEqual(@as(f64, 150), shrunk.find(.cont).?.w);
    const no_cont = plan(chips_end + 90 + gap + 40 + pad, in);
    try std.testing.expect(no_cont.find(.cont) == null and no_cont.find(.folder) != null);
    const tiny = plan(chips_end + 30 + pad, in);
    try std.testing.expect(tiny.find(.folder) == null and tiny.find(.cont) == null);
    try std.testing.expect(tiny.find(.claude) != null and tiny.find(.kiro_chev) != null);
}

test "an agent that is not offered takes no room; hit testing finds the parts" {
    const p = plan(600, .{ .kiro = 60, .chev = 22 });
    try std.testing.expect(p.find(.claude) == null);
    try std.testing.expectEqual(pad, p.find(.kiro).?.x);
    try std.testing.expectEqual(@as(?Kind, .kiro_chev), p.kindAt(pad + 60 + 1));
    try std.testing.expectEqual(@as(?Kind, null), p.kindAt(5));
}
