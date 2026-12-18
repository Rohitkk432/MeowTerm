//! The few libc calls the socket code needs, with the macOS constants. Apple silicon, macOS 15+
//! only, so the numbers are fixed here instead of coming from a platform switch.
const std = @import("std");

pub const AF_UNIX: c_int = 1;
pub const AF_INET: c_int = 2;
pub const SO_REUSEADDR: c_int = 0x0004;
pub const SHUT_RDWR: c_int = 2;
pub const SOCK_STREAM: c_int = 1;
pub const SOL_SOCKET: c_int = 0xffff;
pub const SO_RCVTIMEO: c_int = 0x1006;
pub const SO_NOSIGPIPE: c_int = 0x1022;
pub const MSG_DONTWAIT: c_int = 0x80;
pub const F_GETFL: c_int = 3;
pub const F_SETFL: c_int = 4;
pub const O_NONBLOCK: c_int = 4;
pub const O_RDONLY: c_int = 0;
pub const O_DIRECTORY: c_int = 0x100000;
pub const EINTR: c_int = 4;
pub const EAGAIN: c_int = 35;

pub extern "c" fn socket(domain: c_int, kind: c_int, protocol: c_int) c_int;
pub extern "c" fn socketpair(domain: c_int, kind: c_int, protocol: c_int, sv: *[2]c_int) c_int;
pub extern "c" fn close(fd: c_int) c_int;
pub extern "c" fn dup(fd: c_int) c_int;
pub extern "c" fn pipe(fds: *[2]c_int) c_int;
pub extern "c" fn bind(fd: c_int, addr: *const anyopaque, len: u32) c_int;
pub extern "c" fn listen(fd: c_int, backlog: c_int) c_int;
pub extern "c" fn accept(fd: c_int, addr: ?*anyopaque, len: ?*u32) c_int;
pub extern "c" fn connect(fd: c_int, addr: *const anyopaque, len: u32) c_int;
pub extern "c" fn read(fd: c_int, buf: [*]u8, n: usize) isize;
pub extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;
pub extern "c" fn send(fd: c_int, buf: [*]const u8, n: usize, flags: c_int) isize;
pub extern "c" fn setsockopt(fd: c_int, level: c_int, name: c_int, val: *const anyopaque, len: u32) c_int;
pub extern "c" fn getpeereid(fd: c_int, euid: *u32, egid: *u32) c_int;
pub extern "c" fn getuid() u32;
pub extern "c" fn getpid() c_int;
pub extern "c" fn fcntl(fd: c_int, cmd: c_int, ...) c_int;
pub extern "c" fn chmod(path: [*:0]const u8, mode: u16) c_int;
pub extern "c" fn mkdir(path: [*:0]const u8, mode: u16) c_int;
pub extern "c" fn rmdir(path: [*:0]const u8) c_int;
pub extern "c" fn unlink(path: [*:0]const u8) c_int;
pub extern "c" fn umask(mode: u16) u16;
pub extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
pub extern "c" fn realpath(path: [*:0]const u8, resolved: [*]u8) ?[*:0]u8;
pub extern "c" fn getcwd(buf: [*]u8, size: usize) ?[*]u8;
pub extern "c" fn poll(fds: [*]PollFd, n: c_uint, timeout_ms: c_int) c_int;
pub extern "c" fn __error() *c_int;
pub extern "c" fn shutdown(fd: c_int, how: c_int) c_int;
pub extern "c" fn usleep(us: c_uint) c_int;

/// An IPv4 address of the loopback interface (`127.0.0.1`) and a port, for the phone remote and its proxy.
pub const SockAddrIn = extern struct {
    len: u8 = @sizeOf(SockAddrIn),
    family: u8 = @intCast(AF_INET),
    port: u16 = 0,
    addr: u32 = 0,
    zero: [8]u8 = @splat(0),
};

pub fn loopback(port: u16) SockAddrIn {
    return .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
}

pub const PollFd = extern struct { fd: c_int, events: i16, revents: i16 };
pub const POLLIN: i16 = 1;

pub const SockAddrUn = extern struct {
    len: u8 = @sizeOf(SockAddrUn),
    family: u8 = @intCast(AF_UNIX),
    path: [104]u8 = @splat(0),
};

pub const TimeVal = extern struct { sec: i64, usec: i32 };

pub fn errno() c_int {
    return __error().*;
}

/// A unix socket address for `path`, or null when it does not fit (104 bytes with the terminator).
pub fn addrFor(path: []const u8) ?SockAddrUn {
    if (path.len == 0 or path.len >= 104) return null;
    var a = SockAddrUn{};
    @memcpy(a.path[0..path.len], path);
    return a;
}

/// True when `path` is an existing directory.
pub fn isDir(path: [*:0]const u8) bool {
    // stat, not open: a folder that can be entered but not listed (mode --x) is still a folder.
    var st: std.c.Stat = undefined;
    if (std.c.stat(path, &st) != 0) return false;
    return std.c.S.ISDIR(st.mode);
}

/// Writes all of `bytes`, or false on any error.
pub fn writeAll(fd: c_int, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = write(fd, bytes.ptr + off, bytes.len - off);
        if (n < 0) {
            if (errno() == EINTR) continue;
            return false;
        }
        if (n == 0) return false;
        off += @intCast(n);
    }
    return true;
}

pub fn setNonBlocking(fd: c_int) void {
    const fl = fcntl(fd, F_GETFL);
    if (fl >= 0) _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK);
}

pub fn noSigPipe(fd: c_int) void {
    const one: c_int = 1;
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, @sizeOf(c_int));
}

test "addresses must fit sun_path" {
    try std.testing.expect(addrFor("/tmp/a.sock") != null);
    try std.testing.expect(addrFor("") == null);
    const long: [120]u8 = @splat('x');
    try std.testing.expect(addrFor(&long) == null);
}
