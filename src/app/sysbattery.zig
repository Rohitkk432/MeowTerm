//! The battery level for the status bar (round 2, 3q-B), read with IOKit's power source calls. No battery (a desktop Mac)
//! gives null and the segment stays hidden. Read once a minute from the existing one-second poll, never by a new timer.
const std = @import("std");
const u = @import("objc_util.zig");
const objc = u.objc;

extern "c" fn IOPSCopyPowerSourcesInfo() ?*anyopaque;
extern "c" fn IOPSCopyPowerSourcesList(blob: ?*anyopaque) ?*anyopaque;
extern "c" fn IOPSGetPowerSourceDescription(blob: ?*anyopaque, ps: ?*anyopaque) ?*anyopaque;
extern "c" fn CFRelease(cf: ?*anyopaque) void;

pub const Level = struct { percent: u8, charging: bool };

pub fn read() ?Level {
    const blob = IOPSCopyPowerSourcesInfo() orelse return null;
    defer CFRelease(blob);
    const list = IOPSCopyPowerSourcesList(blob) orelse return null;
    defer CFRelease(list);
    const arr = u.obj(@ptrCast(@alignCast(list)));
    const n = arr.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const ps = arr.msgSend(u.Id, "objectAtIndex:", .{i});
        const d = IOPSGetPowerSourceDescription(blob, ps) orelse continue;
        const dict = u.obj(@ptrCast(@alignCast(d)));
        const cur = dict.msgSend(u.Id, "objectForKey:", .{u.str("Current Capacity").value});
        const max = dict.msgSend(u.Id, "objectForKey:", .{u.str("Max Capacity").value});
        if (cur == null or max == null) continue;
        const c = u.obj(cur).msgSend(i64, "integerValue", .{});
        const m = u.obj(max).msgSend(i64, "integerValue", .{});
        if (m <= 0) continue;
        const ch = dict.msgSend(u.Id, "objectForKey:", .{u.str("Is Charging").value});
        const charging = ch != null and u.obj(ch).msgSend(bool, "boolValue", .{});
        return .{ .percent = @intCast(std.math.clamp(@divTrunc(c * 100, m), 0, 100)), .charging = charging };
    }
    return null;
}
