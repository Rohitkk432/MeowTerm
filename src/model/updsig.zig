//! The update signature: what a release is signed over and how the app checks it. Pure, so the
//! release tool (scripts/update_sign.zig) and the app share one definition.
//!
//! The signed message binds the version to the file: `meowterm-update-v1\n<version>\n<sha256 hex>\n`.
//! A signature for one DMG therefore cannot be replayed under another version number, and the
//! checksum asset (same source as the DMG) is not trusted on its own.
const std = @import("std");
const Ed25519 = std.crypto.sign.Ed25519;

pub const seed_len = Ed25519.KeyPair.seed_length;
pub const sig_len = Ed25519.Signature.encoded_length;
pub const pub_len = Ed25519.PublicKey.encoded_length;
pub const sha_hex_len = 64;
pub const domain = "meowterm-update-v1";

pub const Error = error{ BadKey, BadSignature, BadChecksum, VerifyFailed, MessageTooLong };

/// The bytes that are signed. `version` has no leading v. Null when it does not fit `buf`.
pub fn message(buf: []u8, version: []const u8, sha_hex: []const u8) ?[]const u8 {
    return std.fmt.bufPrint(buf, "{s}\n{s}\n{s}\n", .{ domain, version, sha_hex }) catch null;
}

fn lowerHex(sha_hex: []const u8) bool {
    if (sha_hex.len != sha_hex_len) return false;
    for (sha_hex) |ch| if (!(ch >= '0' and ch <= '9') and !(ch >= 'a' and ch <= 'f')) return false;
    return true;
}

/// Signs for a release. `sha_hex` is the DMG's SHA-256 in lower case hex.
pub fn sign(seed: [seed_len]u8, version: []const u8, sha_hex: []const u8) Error![sig_len]u8 {
    if (!lowerHex(sha_hex)) return error.BadChecksum;
    var mb: [256]u8 = undefined;
    const msg = message(&mb, version, sha_hex) orelse return error.MessageTooLong;
    const kp = Ed25519.KeyPair.generateDeterministic(seed) catch return error.BadKey;
    const sig = kp.sign(msg, null) catch return error.BadKey;
    return sig.toBytes();
}

/// The public key (hex, lower case) of a seed.
pub fn publicHex(seed: [seed_len]u8) Error![pub_len * 2]u8 {
    const kp = Ed25519.KeyPair.generateDeterministic(seed) catch return error.BadKey;
    return std.fmt.bytesToHex(kp.public_key.toBytes(), .lower);
}

/// Checks `sig_hex` over (`version`, `sha_hex`) with the public key `pub_hex`. Any failure refuses the update.
pub fn verify(pub_hex: []const u8, sig_hex: []const u8, version: []const u8, sha_hex: []const u8) Error!void {
    if (!lowerHex(sha_hex)) return error.BadChecksum;
    var pk_bytes: [pub_len]u8 = undefined;
    if (pub_hex.len != pub_len * 2) return error.BadKey;
    _ = std.fmt.hexToBytes(&pk_bytes, pub_hex) catch return error.BadKey;
    const pk = Ed25519.PublicKey.fromBytes(pk_bytes) catch return error.BadKey;
    const trimmed = std.mem.trim(u8, sig_hex, " \t\r\n");
    if (trimmed.len != sig_len * 2) return error.BadSignature;
    var sig_bytes: [sig_len]u8 = undefined;
    _ = std.fmt.hexToBytes(&sig_bytes, trimmed) catch return error.BadSignature;
    var mb: [256]u8 = undefined;
    const msg = message(&mb, version, sha_hex) orelse return error.MessageTooLong;
    Ed25519.Signature.fromBytes(sig_bytes).verify(msg, pk) catch return error.VerifyFailed;
}

/// The checksum out of a `.sha256` asset: `<hex>  <name>` as `shasum -a 256` writes it, or the bare hex.
/// Lower-cased. Null when the first word is not 64 hex digits, or a name is given and is not `file_name`.
pub fn parseChecksum(text: []const u8, file_name: []const u8, out: *[sha_hex_len]u8) bool {
    const t = std.mem.trim(u8, text, " \t\r\n");
    var it = std.mem.tokenizeAny(u8, t, " \t\r\n*");
    const first = it.next() orelse return false;
    if (first.len != sha_hex_len) return false;
    for (first, 0..) |ch, i| {
        if (!std.ascii.isHex(ch)) return false;
        out[i] = std.ascii.toLower(ch);
    }
    if (it.next()) |name| if (!std.mem.eql(u8, name, file_name)) return false;
    return true;
}

test "a signature verifies and binds the version and the checksum" {
    const seed = @as([seed_len]u8, @splat(7));
    const sha = "0cec6190a9a6f0f860a151bb6a0adf317c6c940155abbf97170cd81b5705f2c7";
    const sig = try sign(seed, "0.3.0", sha);
    const sig_hex = std.fmt.bytesToHex(sig, .lower);
    const pk = try publicHex(seed);
    try verify(&pk, &sig_hex, "0.3.0", sha);
    // Another version, another checksum, a damaged signature and another key all fail.
    try std.testing.expectError(error.VerifyFailed, verify(&pk, &sig_hex, "0.3.1", sha));
    var other = sha.*;
    other[0] = if (other[0] == '0') '1' else '0';
    try std.testing.expectError(error.VerifyFailed, verify(&pk, &sig_hex, "0.3.0", &other));
    var bad = sig_hex;
    bad[10] = if (bad[10] == '0') '1' else '0';
    try std.testing.expect(std.meta.isError(verify(&pk, &bad, "0.3.0", sha)));
    const pk2 = try publicHex(@as([seed_len]u8, @splat(8)));
    try std.testing.expectError(error.VerifyFailed, verify(&pk2, &sig_hex, "0.3.0", sha));
}

test "verify refuses an empty key, a short signature and an upper case checksum" {
    const sha = "0cec6190a9a6f0f860a151bb6a0adf317c6c940155abbf97170cd81b5705f2c7";
    try std.testing.expectError(error.BadKey, verify("", "00", "0.3.0", sha));
    const pk = try publicHex(@as([seed_len]u8, @splat(7)));
    try std.testing.expectError(error.BadSignature, verify(&pk, "abcd", "0.3.0", sha));
    var up: [64]u8 = undefined;
    _ = std.ascii.upperString(&up, sha);
    try std.testing.expectError(error.BadChecksum, verify(&pk, "00", "0.3.0", &up));
}

test "checksum asset parsing" {
    var out: [sha_hex_len]u8 = undefined;
    const h = "0CEC6190A9A6F0F860A151BB6A0ADF317C6C940155ABBF97170CD81B5705F2C7";
    try std.testing.expect(parseChecksum(h ++ "  MeowTerm-0.3.0.dmg\n", "MeowTerm-0.3.0.dmg", &out));
    try std.testing.expectEqualStrings("0cec6190a9a6f0f860a151bb6a0adf317c6c940155abbf97170cd81b5705f2c7", &out);
    try std.testing.expect(parseChecksum(h, "x.dmg", &out));
    try std.testing.expect(!parseChecksum(h ++ "  Other.dmg", "MeowTerm-0.3.0.dmg", &out));
    try std.testing.expect(!parseChecksum("abc", "x.dmg", &out));
    try std.testing.expect(!parseChecksum("", "x.dmg", &out));
}
