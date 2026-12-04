//! A tiny lock for the worker threads' job queues. The sections it guards swap a pointer or fill a slot,
//! so a spin is enough; nothing that reads a file or runs a program ever holds it.
const std = @import("std");

pub const Lock = struct {
    f: std.atomic.Value(bool) = .init(false),

    pub fn lock(s: *Lock) void {
        while (s.f.swap(true, .acquire)) std.atomic.spinLoopHint();
    }

    pub fn unlock(s: *Lock) void {
        s.f.store(false, .release);
    }
};
