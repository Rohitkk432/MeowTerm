//! Release signing tool for the updater. Built by `zig build` as zig-out/bin/meowterm-update-sign.
//!   keygen <keyfile>               new Ed25519 key (32 byte seed as hex, mode 600); prints the PUBLIC key
//!   pub <keyfile>                  prints the public key (hex)
//!   sign <keyfile> <version> <dmg> writes <dmg>.sig (hex) over version + SHA-256 of the dmg; prints the SHA-256
//! The private key is read from the key file only, never printed, never taken from the command line.
const std = @import("std");
const updsig = @import("updsig");

extern "c" fn arc4random_buf(buf: *anyopaque, n: usize) void;
extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
extern "c" fn close(fd: c_int) c_int;

fn out(s: []const u8) void {
    _ = std.c.write(1, s.ptr, s.len);
}

fn die(msg: []const u8) noreturn {
    _ = std.c.write(2, "update-sign: ".ptr, 13);
    _ = std.c.write(2, msg.ptr, msg.len);
    _ = std.c.write(2, "\n".ptr, 1);
    std.process.exit(1);
}

fn readAll(gpa: std.mem.Allocator, path: [:0]const u8, max: usize) ![]u8 {
    const f = std.c.fopen(path.ptr, "rb") orelse return error.CannotOpen;
    defer _ = std.c.fclose(f);
    var data: std.ArrayList(u8) = .empty;
    errdefer data.deinit(gpa);
    var buf: [65536]u8 = undefined;
    while (true) {
        const n = std.c.fread(&buf, 1, buf.len, f);
        if (n == 0) break;
        if (data.items.len + n > max) return error.TooLarge;
        try data.appendSlice(gpa, buf[0..n]);
    }
    return data.toOwnedSlice(gpa);
}

fn readSeed(gpa: std.mem.Allocator, path: [:0]const u8) [updsig.seed_len]u8 {
    const t = readAll(gpa, path, 4096) catch die("cannot read the key file");
    defer gpa.free(t);
    var seed: [updsig.seed_len]u8 = undefined;
    const hex = std.mem.trim(u8, t, " \t\r\n");
    if (hex.len != updsig.seed_len * 2) die("the key file is not a 64 digit hex seed");
    _ = std.fmt.hexToBytes(&seed, hex) catch die("the key file is not hex");
    return seed;
}

pub fn main(init: std.process.Init) !void {
    const gpa = std.heap.c_allocator;
    var it = init.minimal.args.iterate();
    _ = it.next();
    const cmd = it.next() orelse die("usage: keygen <keyfile> | pub <keyfile> | sign <keyfile> <version> <dmg>");
    if (std.mem.eql(u8, cmd, "keygen")) {
        const path = it.next() orelse die("keygen needs a key file path");
        var seed: [updsig.seed_len]u8 = undefined;
        arc4random_buf(&seed, seed.len);
        // O_WRONLY | O_CREAT | O_EXCL: an existing key is never overwritten.
        const fd = open(path.ptr, 0x1 | 0x200 | 0x800, @as(c_int, 0o600));
        if (fd < 0) die("cannot create the key file (it may already exist)");
        const hex = std.fmt.bytesToHex(seed, .lower);
        _ = std.c.write(fd, &hex, hex.len);
        _ = std.c.write(fd, "\n", 1);
        _ = close(fd);
        const pk = updsig.publicHex(seed) catch die("bad key");
        out(&pk);
        out("\n");
    } else if (std.mem.eql(u8, cmd, "pub")) {
        const path = it.next() orelse die("pub needs a key file path");
        const pk = updsig.publicHex(readSeed(gpa, path)) catch die("bad key");
        out(&pk);
        out("\n");
    } else if (std.mem.eql(u8, cmd, "sign")) {
        const key = it.next() orelse die("sign needs <keyfile> <version> <dmg>");
        const version = it.next() orelse die("sign needs <keyfile> <version> <dmg>");
        const dmg = it.next() orelse die("sign needs <keyfile> <version> <dmg>");
        const data = readAll(gpa, dmg, 1 << 30) catch die("cannot read the disk image");
        defer gpa.free(data);
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
        const sha = std.fmt.bytesToHex(digest, .lower);
        const sig = updsig.sign(readSeed(gpa, key), version, &sha) catch die("signing failed");
        const sig_hex = std.fmt.bytesToHex(sig, .lower);
        var pb: [1024]u8 = undefined;
        const sp = std.fmt.bufPrintSentinel(&pb, "{s}.sig", .{dmg}, 0) catch die("path too long");
        const f = std.c.fopen(sp.ptr, "wb") orelse die("cannot write the signature file");
        _ = std.c.fwrite(&sig_hex, 1, sig_hex.len, f);
        _ = std.c.fwrite("\n", 1, 1, f);
        _ = std.c.fclose(f);
        out(&sha);
        out("\n");
    } else die("unknown command");
}
