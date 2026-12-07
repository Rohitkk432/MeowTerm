const std = @import("std");
const c = @import("ghostty_c");
const app = @import("app/app.zig");
const selftest = @import("testing/selftest.zig");
const paths = @import("app/paths.zig");
const client = @import("ipc/client.zig");
const server = @import("ipc/server.zig");
const sys = @import("ipc/sys.zig");
const crashlog = @import("app/crashlog.zig");
const u = @import("app/objc_util.zig");
const build_options = @import("build_options");

extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

/// Test mode (`-Dtest-mode`): every file the app reads or writes moves under $MEOWTERM_HOME (or the
/// MeowTermE2EHome default of the test bundle id, for a launch through open(1) that drops the
/// environment). HOME moves to `<dir>/home`, so shells, agent history and Ghostty's own lookups stay
/// inside it too. With neither set the app exits: a test build never runs on the real folders.
fn testHome() void {
    const dir: []const u8 = if (std.c.getenv("MEOWTERM_HOME")) |h| std.mem.span(h) else selftest.stringDefault("MeowTermE2EHome") orelse {
        putErr(null, "meowterm (test mode): MEOWTERM_HOME is not set; a test-mode build never runs on the real data folders\n");
        std.process.exit(2);
    };
    if (dir.len == 0 or dir[0] != '/') {
        putErr(null, "meowterm (test mode): MEOWTERM_HOME must be an absolute path\n");
        std.process.exit(2);
    }
    if (std.c.getenv("HOME")) |h| paths.setRealHome(std.mem.span(h));
    paths.setOverride(dir);
    var hb: [600:0]u8 = undefined;
    const home = std.fmt.bufPrintSentinel(&hb, "{s}/home", .{dir}, 0) catch std.process.exit(2);
    var kb: [620]u8 = undefined;
    paths.makeParents(std.fmt.bufPrint(&kb, "{s}/x", .{home}) catch std.process.exit(2));
    _ = setenv("HOME", home.ptr, 1);
    var xb: [620:0]u8 = undefined;
    const xdg = std.fmt.bufPrintSentinel(&xb, "{s}/xdg", .{dir}, 0) catch std.process.exit(2);
    _ = setenv("XDG_CONFIG_HOME", xdg.ptr, 1);
}

/// MeowTerm Dev (`-Ddev`): config, support folder, socket, state and session files go to
/// ~/Library/Application Support/MeowTerm Dev. HOME is unchanged, so shells, agent history and usage reads work.
fn devHome() void {
    var b: [600:0]u8 = undefined;
    const h = std.c.getenv("HOME") orelse return;
    const dir = std.fmt.bufPrint(&b, "{s}/Library/Application Support/MeowTerm Dev", .{std.mem.span(h)}) catch return;
    paths.dev = true;
    paths.setOverride(dir);
    var kb: [640]u8 = undefined;
    paths.makeParents(std.fmt.bufPrint(&kb, "{s}/x", .{dir}) catch return);
}

fn putOut(_: ?*anyopaque, bytes: []const u8) void {
    _ = sys.writeAll(1, bytes);
}

fn putErr(_: ?*anyopaque, bytes: []const u8) void {
    _ = sys.writeAll(2, bytes);
}

const stdio = client.Sink{ .ctx = null, .out = putOut, .err = putErr };

/// `meow ...`: the command line client. Never starts AppKit or Ghostty. Exits the process.
fn clientMain(gpa: std.mem.Allocator, args: []const []const u8) noreturn {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    const arena = arena_state.allocator();
    if (args.len == 0 or std.mem.eql(u8, args[0], "help") or std.mem.eql(u8, args[0], "--help") or std.mem.eql(u8, args[0], "-h")) {
        putOut(null, client.usage);
        std.process.exit(if (args.len == 0) 2 else 0);
    }
    var cwd_buf: [1024]u8 = undefined;
    const env = client.Env.fromProcess(&cwd_buf);
    var err: []const u8 = "";
    const plan = client.plan(arena, args, env, &err) orelse {
        const msg = std.fmt.allocPrint(arena, "meow: {s}\n(meow help lists the commands)\n", .{err}) catch "meow: bad command\n";
        putErr(null, msg);
        std.process.exit(2);
    };
    var pb: [600]u8 = undefined;
    const path = client.clientPath(&pb) orelse {
        putErr(null, "meow: no socket path\n");
        std.process.exit(1);
    };
    std.process.exit(client.run(gpa, plan, path, stdio));
}

/// `meowterm DIR` with MeowTerm already running: the running app opens the folder. True when it did.
fn openInRunning(gpa: std.mem.Allocator, dir: []const u8) bool {
    var pb: [600]u8 = undefined;
    const path = client.clientPath(&pb) orelse return false;
    if (!server.probe(path)) return false;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    var err: []const u8 = "";
    const plan = client.plan(arena_state.allocator(), &.{ "open", dir }, .{}, &err) orelse return false;
    return client.run(gpa, plan, path, stdio) == 0;
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    var it = init.minimal.args.iterate();
    const argv0: []const u8 = it.next() orelse "";
    if (std.mem.eql(u8, std.fs.path.basename(argv0), "meow")) {
        if (it.next()) |first| {
            if (std.mem.eql(u8, first, "--version")) {
                putOut(null, "meow " ++ build_options.version ++ " (build " ++ build_options.build_number ++ ")\n");
                std.process.exit(0);
            }
        }
        it = init.minimal.args.iterate();
        _ = it.next();
        var list: std.ArrayList([]const u8) = .empty;
        while (it.next()) |a| try list.append(gpa, a);
        clientMain(gpa, list.items);
    }
    if (it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--meow")) {
            var list: std.ArrayList([]const u8) = .empty;
            while (it.next()) |a| try list.append(gpa, a);
            clientMain(gpa, list.items);
        }
        if (std.mem.eql(u8, arg, "--version")) {
            var argv = [_]?[*:0]u8{null};
            if (c.ghostty_init(0, @ptrCast(&argv)) != c.GHOSTTY_SUCCESS) return error.GhosttyInit;
            const info = c.ghostty_info();
            std.debug.print("meowterm " ++ build_options.version ++ " (build " ++ build_options.build_number ++ ")\n", .{});
            std.debug.print("ghostty {s} build_mode={d}\n", .{ info.version[0..info.version_len], @as(u32, @intCast(info.build_mode)) });
            return;
        }
        if (std.mem.eql(u8, arg, "--selftest")) {
            if (it.next()) |dir| selftest.enable(dir);
        } else if (arg.len > 0 and arg[0] != '-') {
            // `meowterm DIR` (W2): the running app opens it, else this process starts and opens it.
            var cwd_buf: [1024]u8 = undefined;
            const env = client.Env.fromProcess(&cwd_buf);
            var err: []const u8 = "";
            var arena_state = std.heap.ArenaAllocator.init(gpa);
            const dir = client.absolute(arena_state.allocator(), arg, env, &err) catch {
                const msg = std.fmt.allocPrint(gpa, "meowterm: {s}: {s}\n", .{ arg, if (err.len > 0) err else "cannot open" }) catch "meowterm: cannot open the folder\n";
                putErr(null, msg);
                std.process.exit(1);
            };
            if (openInRunning(gpa, dir)) return;
            app.setInitialDir(dir);
        }
    }
    // open(1) from a sandboxed caller drops --args and --env, so the driver script sets a default.
    if (std.c.getenv("MEOWTERM_SELFTEST") == null) if (selftest.dirFromDefaults()) |d| selftest.enable(d);
    // Checks only: all config and session files move into one folder (see paths.zig).
    if (selftest.isEnabled()) if (selftest.stringDefault("MeowTermConfigDir")) |d| paths.setOverride(d);
    if (comptime u.test_mode) testHome();
    if (comptime build_options.dev) devHome();
    crashlog.install();
    try app.run();
}
