//! The auto-updater. It checks GitHub for a newer release (at launch, then every few hours, and when
//! asked), downloads the disk image through the download manager, refuses it unless both its SHA-256
//! and its Ed25519 signature check out, mounts it, copies the app to a staging folder next to the
//! running bundle, and swaps it in after the app quits. Pure decisions live in model/update.zig,
//! model/semver.zig and model/updsig.zig; the transfer is app/downloader.zig; the windows are in
//! ui/update_ui.zig. Everything here runs on the main thread except the blocking steps (one `curl`,
//! the checksum, the mount and copy), which run on a worker thread that touches only its own job.
//!
//! Trust: the checksum asset comes from the same place as the disk image, so it proves only that the
//! download is whole. The signature, made with a key that never leaves the maintainer's Mac and checked
//! against the public key built into the app (app/update_pubkey.zig), is what proves the image is ours.
//! shortcut: the staged copy is checked with `codesign --verify` (ad-hoc), not a Developer ID; when the
//! app is notarised, also require `spctl --assess` here.
const std = @import("std");
const build_options = @import("build_options");
const u = @import("objc_util.zig");
const applog = @import("log.zig");
const objc = u.objc;
const paths = @import("paths.zig");
const downloader = @import("downloader.zig");
const update = @import("../model/update.zig");
const semver = @import("../model/semver.zig");
const updsig = @import("../model/updsig.zig");
const dl = @import("../model/download.zig");
const fsutil = @import("../agent/fsutil.zig");
const control = @import("../agent/control.zig");
const runtime = @import("../ghostty/runtime.zig");
const pubkey = @import("update_pubkey.zig");
const gpa = std.heap.c_allocator;

pub const Phase = enum { idle, checking, available, downloading, verifying, staging, ready, failed };

/// What the windows should tell the user. `ask` is true when the user started the check.
pub const Event = enum { available, ready, up_to_date, check_failed, refused, swap_done, swap_failed };

pub var phase: Phase = .idle;
pub var release: ?update.Release = null;
/// The text the Updates settings card and the modal show under the status: the last failure, or a note.
pub var message: [260]u8 = undefined;
pub var message_len: usize = 0;
pub var saved: update.Saved = .{};
pub var dl_id: u32 = 0;
/// A check the user asked for: its outcome is shown even when nothing is new.
pub var asked = false;
/// A staged update installs when the app quits, with or without a restart.
pub var install_on_quit = false;
pub var restart_requested = false;
/// The quit that Restart now causes was confirmed already (agents named), so the quit question is skipped.
pub var quit_confirmed = false;
var sha_hex: [updsig.sha_hex_len]u8 = undefined;
var sig_hex: [updsig.sig_len * 2]u8 = undefined;
var ver_buf: [32]u8 = undefined;
var ver_len: usize = 0;
var started = false;
var restart_at: i64 = 0;

/// The windows redraw their indicator, banner and Settings card through these.
pub var on_change: ?*const fn () void = null;
pub var on_event: ?*const fn (ev: Event) void = null;

var last_phase_logged: ?@TypeOf(phase) = null;

fn changed() void {
    if (last_phase_logged == null or last_phase_logged.? != phase) {
        last_phase_logged = phase;
        applog.info("updater", "phase: {s}", .{@tagName(phase)});
    }
    if (on_change) |f| f();
}

/// True while an event of a check the user asked for is being delivered: its answer is shown in a window.
pub var event_asked = false;

fn fire(ev: Event, ask: bool) void {
    event_asked = ask;
    defer event_asked = false;
    if (on_event) |f| f(ev);
}

pub fn setMessage(comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(&message, fmt, args) catch message[0..0];
    message_len = s.len;
}

pub fn messageText() []const u8 {
    return message[0..message_len];
}

pub fn clearMessage() void {
    message_len = 0;
}

// Where things are

pub fn currentVersion() []const u8 {
    if (ver_len > 0) return ver_buf[0..ver_len];
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{});
    const v = bundle.msgSend(u.Id, "objectForInfoDictionaryKey:", .{u.str("CFBundleShortVersionString").value});
    const s: []const u8 = if (v != null) u.utf8(u.obj(v)) else build_options.version;
    const n = @min(s.len, ver_buf.len);
    @memcpy(ver_buf[0..n], s[0..n]);
    ver_len = n;
    return ver_buf[0..n];
}

fn bundlePath(buf: []u8) ?[]const u8 {
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{});
    const p = u.utf8(bundle.msgSend(objc.Object, "bundlePath", .{}));
    if (!std.mem.endsWith(u8, p, ".app") or p.len >= buf.len) return null;
    @memcpy(buf[0..p.len], p);
    return buf[0..p.len];
}

fn supportFile(buf: []u8, name: []const u8) ?[:0]const u8 {
    var db: [600]u8 = undefined;
    const d = paths.supportDir(&db) orelse return null;
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ d, name }, 0) catch null;
}

/// Updates run only from an app bundle, never in a test-mode build or a check run (their own config folder).
pub fn enabled() bool {
    if (build_options.test_mode or u.test_mode or paths.override != null) return false;
    var b: [700]u8 = undefined;
    return bundlePath(&b) != null;
}

/// Whether the folder that holds the running app can be written, so the swap can work there.
pub fn canInstallHere(why: ?*[200]u8) bool {
    var b: [700]u8 = undefined;
    const bundle = bundlePath(&b) orelse return false;
    const slash = std.mem.lastIndexOfScalar(u8, bundle, '/') orelse return false;
    var db: [700]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&db, "{s}", .{if (slash == 0) "/" else bundle[0..slash]}, 0) catch return false;
    if (std.c.access(dir.ptr, 2) == 0) return true;
    if (why) |w| _ = std.fmt.bufPrint(w, "MeowTerm cannot replace itself in {s}: the folder is not writable.", .{dir}) catch {};
    return false;
}

fn saveState() void {
    var pb: [700]u8 = undefined;
    const p = supportFile(&pb, "updates.state") orelse return;
    var b: [300]u8 = undefined;
    _ = paths.writeAll(p, saved.write(&b));
}

fn updatesDir(buf: []u8) ?[:0]const u8 {
    return supportFile(buf, "Updates");
}

// Starting

pub fn start() void {
    if (started) return;
    started = true;
    if (!enabled()) return applog.info("updater", "not active (not an installed app, or test mode)", .{});
    var pb: [700]u8 = undefined;
    if (supportFile(&pb, "updates.state")) |p| if (paths.readAll(gpa, p)) |t| {
        defer gpa.free(t);
        saved = update.Saved.parse(t);
    };
    readSwapResult();
    // A staged update from an earlier run: still ahead of this version and still on disk.
    if (saved.ready_len > 0) {
        var bb: [700]u8 = undefined;
        var sb: [800]u8 = undefined;
        const staged_ok = if (bundlePath(&bb)) |b| (if (update.stagedApp(&sb, b)) |s| (if (std.fmt.bufPrintSentinel(&pb, "{s}", .{s}, 0)) |z| fsutil.exists(z) else |_| false) else false) else false;
        if (staged_ok and semver.isNewer(currentVersion(), saved.ready())) {
            phase = .ready;
            install_on_quit = true;
            setMessage("MeowTerm {s} is ready to install.", .{saved.ready()});
        } else {
            saved.ready_len = 0;
            saveState();
        }
    }
    // The first check waits a little so launch is not slowed down; later ones follow the interval.
    u.onMainAfter(20_000, null, beat);
}

fn readSwapResult() void {
    var pb: [700]u8 = undefined;
    const p = supportFile(&pb, "Updates/result.txt") orelse return;
    const t = paths.readAll(gpa, p) orelse return;
    defer gpa.free(t);
    _ = std.c.unlink(p.ptr);
    switch (update.parseSwapResult(t)) {
        .none => {},
        .ok => |v| {
            saved.ready_len = 0;
            saveState();
            setMessage("MeowTerm was updated to {s}.", .{v});
            fire(.swap_done, false);
        },
        .rolled_back => |why| {
            saved.ready_len = 0;
            saveState();
            setMessage("The update was rolled back: {s}.", .{why});
            fire(.swap_failed, false);
        },
        .failed => |why| {
            setMessage("The update could not be installed: {s}.", .{why});
            fire(.swap_failed, false);
        },
    }
}

/// Every five minutes: a check is due when the interval has passed. A timer that fires late after sleep still works.
fn beat(_: ?*anyopaque) callconv(.c) void {
    u.onMainAfter(5 * 60 * 1000, null, beat);
    const mode = update.Mode.parse(runtime.settings.update_mode) orelse .automatic;
    if (mode == .off or !enabled()) return;
    if (phase != .idle and phase != .failed) return;
    if (update.due(fsutil.now(), saved.last_check, runtime.settings.update_interval_h, saved.backoff_until)) checkNow(false);
}

// Checking

const FetchKind = enum { api, sha, sig };

const Fetch = struct {
    kind: FetchKind,
    url: [:0]u8,
    out: [:0]u8,
    hdr: [:0]u8,
    max_bytes: u32,
    exit: i32 = -1,

    fn deinit(self: *Fetch) void {
        gpa.free(self.url);
        gpa.free(self.out);
        gpa.free(self.hdr);
        gpa.destroy(self);
    }
};

fn startFetch(kind: FetchKind, url: []const u8, name: []const u8, max_bytes: u32) bool {
    var db: [700]u8 = undefined;
    const dir = updatesDir(&db) orelse return false;
    var ob: [800]u8 = undefined;
    const job = gpa.create(Fetch) catch return false;
    job.* = .{ .kind = kind, .url = undefined, .out = undefined, .hdr = undefined, .max_bytes = max_bytes };
    job.url = gpa.dupeSentinel(u8, url, 0) catch {
        gpa.destroy(job);
        return false;
    };
    job.out = gpa.dupeSentinel(u8, std.fmt.bufPrint(&ob, "{s}/{s}", .{ dir, name }) catch "", 0) catch {
        gpa.free(job.url);
        gpa.destroy(job);
        return false;
    };
    job.hdr = gpa.dupeSentinel(u8, std.fmt.bufPrint(&ob, "{s}/{s}.hdr", .{ dir, name }) catch "", 0) catch {
        gpa.free(job.url);
        gpa.free(job.out);
        gpa.destroy(job);
        return false;
    };
    paths.makeParents(job.out);
    const t = std.Thread.spawn(.{}, fetchWork, .{job}) catch {
        job.deinit();
        return false;
    };
    t.detach();
    return true;
}

fn fetchWork(job: *Fetch) void {
    var c: std.ArrayList(u8) = .empty;
    defer c.deinit(gpa);
    build: {
        c.print(gpa, "rm -f ", .{}) catch break :build;
        for ([_][]const u8{ job.out, job.hdr }) |p| {
            control.quote(&c, gpa, p) catch break :build;
            c.append(gpa, ' ') catch break :build;
        }
        c.print(gpa, "; curl -sS -L --max-redirs 5 --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 30 --max-filesize {d} -A 'MeowTerm/{s}' ", .{ job.max_bytes, currentVersionForThread() }) catch break :build;
        if (job.kind == .api) c.appendSlice(gpa, "-H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' ") catch break :build;
        c.appendSlice(gpa, "-D ") catch break :build;
        control.quote(&c, gpa, job.hdr) catch break :build;
        c.appendSlice(gpa, " -o ") catch break :build;
        control.quote(&c, gpa, job.out) catch break :build;
        c.append(gpa, ' ') catch break :build;
        control.quote(&c, gpa, job.url) catch break :build;
        c.appendSlice(gpa, " >/dev/null 2>&1; echo $?") catch break :build;
        const cmd = gpa.dupeSentinel(u8, c.items, 0) catch break :build;
        defer gpa.free(cmd);
        if (fsutil.runShell(gpa, cmd, 32)) |o| {
            defer gpa.free(o);
            job.exit = std.fmt.parseInt(i32, std.mem.trim(u8, o, " \r\n"), 10) catch -1;
        }
    }
    u.onMain(job, fetchDone);
}

/// The worker thread must not call into AppKit; the version was read once on the main thread.
fn currentVersionForThread() []const u8 {
    return ver_buf[0..ver_len];
}

/// A check now. `ask` is true when the user chose it: the outcome is always shown.
pub fn checkNow(ask: bool) void {
    if (!enabled()) {
        if (ask) {
            setMessage("Updates are available only in an installed MeowTerm.app.", .{});
            fire(.check_failed, true);
        }
        return;
    }
    switch (phase) {
        .checking, .downloading, .verifying, .staging => {
            if (ask) changed();
            return;
        },
        .ready => {
            if (ask) fire(.ready, true);
            return;
        },
        else => {},
    }
    _ = currentVersion();
    applog.info("updater", "check started (asked={}, pre-releases={})", .{ ask, runtime.settings.update_prereleases });
    asked = ask;
    phase = .checking;
    clearMessage();
    const url = if (runtime.settings.update_prereleases) update.api_list else update.api_latest;
    if (!startFetch(.api, url, "latest.json", 2_000_000)) return checkFailed("Could not start the check.", null);
    changed();
}

fn checkFailed(msg: []const u8, wait: ?i64) void {
    applog.warn("updater", "check failed: {s}", .{msg});
    const now = fsutil.now();
    saved.last_check = now;
    saved.failures +|= 1;
    saved.backoff_until = now + update.backoffSecs(saved.failures, wait);
    saveState();
    phase = .failed;
    setMessage("{s}", .{msg});
    changed();
    const was_asked = asked;
    asked = false;
    if (was_asked) fire(.check_failed, true);
}

fn fetchDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Fetch = @ptrCast(@alignCast(ctx.?));
    defer job.deinit();
    const text = fsutil.readFile(gpa, job.out, 2_100_000);
    defer if (text) |t| gpa.free(t);
    defer _ = std.c.unlink(job.out.ptr);
    defer _ = std.c.unlink(job.hdr.ptr);
    var hdr = update.Headers{};
    if (fsutil.readFile(gpa, job.hdr, 32768)) |h| {
        defer gpa.free(h);
        hdr = update.parseHeaders(h);
    }
    switch (job.kind) {
        .api => apiDone(job.exit, hdr, text),
        .sha, .sig => metaDone(job.kind == .sha, job.exit, hdr, text),
    }
}

fn apiDone(exit: i32, hdr: update.Headers, text: ?[]u8) void {
    const now = fsutil.now();
    if (exit != 0) return checkFailed(if (exit == 6 or exit == 7 or exit == 28) "No connection to GitHub. MeowTerm will try again later." else "The update check failed.", null);
    if (hdr.rateLimited()) {
        const wait = hdr.waitSecs(now);
        checkFailed("GitHub's request limit was reached. MeowTerm will try again later.", wait);
        return;
    }
    if (hdr.status == 404) return upToDate(now);
    if (hdr.status != 200 or text == null) {
        var b: [80]u8 = undefined;
        return checkFailed(std.fmt.bufPrint(&b, "GitHub answered with HTTP {d}.", .{hdr.status}) catch "GitHub answered with an error.", null);
    }
    var rel = (update.parseRelease(gpa, text.?, runtime.settings.update_prereleases) catch return checkFailed("GitHub's answer could not be read.", null)) orelse return upToDate(now);
    if (!semver.isNewer(currentVersion(), rel.version)) {
        rel.deinit();
        return upToDate(now);
    }
    saved.last_check = now;
    saved.failures = 0;
    saved.backoff_until = 0;
    saveState();
    if (release) |*old| old.deinit();
    release = rel;
    if (!rel.installable()) {
        phase = .idle;
        setMessage("MeowTerm {s} is out, but {s}", .{ rel.version, rel.problem });
        changed();
        const was_asked = asked;
        asked = false;
        if (was_asked) fire(.refused, true);
        return;
    }
    // The checksum and the signature are tiny: read them now so the modal can say the release is complete.
    if (!startFetch(.sha, rel.sha_url, "meta.sha256", 8192)) return checkFailed("Could not start the check.", null);
    changed();
}

fn upToDate(now: i64) void {
    applog.info("updater", "up to date ({s})", .{currentVersion()});
    saved.last_check = now;
    saved.failures = 0;
    saved.backoff_until = 0;
    saveState();
    phase = .idle;
    setMessage("MeowTerm {s} is the latest version.", .{currentVersion()});
    changed();
    const was_asked = asked;
    asked = false;
    if (was_asked) fire(.up_to_date, true);
}

fn metaDone(is_sha: bool, exit: i32, hdr: update.Headers, text: ?[]u8) void {
    const rel = if (release) |*r| r else return;
    if (exit != 0 or hdr.status != 200 or text == null) return checkFailed("The release's checksum or signature could not be fetched.", null);
    if (is_sha) {
        if (!updsig.parseChecksum(text.?, rel.dmg_name, &sha_hex)) return refuse("The release's checksum file is not valid.");
        if (!startFetch(.sig, rel.sig_url, "meta.sig", 8192)) return checkFailed("Could not start the check.", null);
        return;
    }
    const t = std.mem.trim(u8, text.?, " \t\r\n");
    if (t.len != sig_hex.len) return refuse("The release's signature file is not valid.");
    @memcpy(&sig_hex, t);
    phase = .available;
    changed();
    const mode = update.Mode.parse(runtime.settings.update_mode) orelse .automatic;
    const was_asked = asked;
    asked = false;
    if (mode == .automatic) {
        download(was_asked);
        // A user who asked still sees the answer, with the progress.
        if (was_asked) fire(.available, true);
    } else fire(.available, was_asked);
}

fn refuse(why: []const u8) void {
    phase = .failed;
    setMessage("Update refused: {s}", .{why});
    changed();
    const was_asked = asked;
    asked = false;
    fire(.refused, was_asked);
}

// Downloading and verifying

/// The Download or Install button, or the automatic mode: fetches the disk image through the download manager.
/// `user` is true when a person pressed the button or asked for the check: a refusal is then shown in a window.
pub fn download(user: bool) void {
    const rel = if (release) |*r| r else return;
    if (phase != .available and phase != .failed) return;
    if (!rel.installable()) return;
    if (pubkey.hex.len != updsig.pub_len * 2) {
        phase = .failed;
        setMessage("This build has no update key, so it cannot install updates. Install MeowTerm {s} by hand from the GitHub release.", .{rel.version});
        changed();
        if (user) fire(.refused, true);
        return;
    }
    var why: [200]u8 = @splat(0);
    if (!canInstallHere(&why)) {
        phase = .failed;
        setMessage("{s} Download MeowTerm {s} from GitHub and install it by hand.", .{ std.mem.sliceTo(&why, 0), rel.version });
        changed();
        if (user) fire(.refused, true);
        return;
    }
    var db: [700]u8 = undefined;
    const dir = updatesDir(&db) orelse return;
    var pb: [800]u8 = undefined;
    const dest = std.fmt.bufPrint(&pb, "{s}/{s}", .{ dir, rel.dmg_name }) catch return;
    var nb: [64]u8 = undefined;
    const name = std.fmt.bufPrint(&nb, "MeowTerm {s}", .{rel.version}) catch "MeowTerm update";
    downloader.handlers[@intFromEnum(dl.Owner.update)] = onTransfer;
    dl_id = downloader.enqueue(.{
        .owner = .update,
        .name = name,
        .url = rel.dmg_url,
        .dest = dest,
        .expected_total = rel.dmg_size,
        .max_bytes = update.max_dmg,
        .max_secs = 1800,
    }) catch {
        phase = .failed;
        setMessage("Could not start the download.", .{});
        changed();
        return;
    };
    phase = .downloading;
    clearMessage();
    changed();
}

/// Retry of a failed download from the downloads list.
pub fn retryDownload() void {
    if (phase != .failed and phase != .available) return;
    phase = .downloading;
    clearMessage();
    downloader.retry(dl_id);
    changed();
}

pub fn cancelDownload() void {
    if (phase == .downloading or phase == .verifying or phase == .staging) {
        downloader.cancel(dl_id);
        phase = .available;
        clearMessage();
        changed();
    }
}

fn onTransfer(it: *const dl.Item) void {
    if (it.id != dl_id) return;
    switch (it.state) {
        .verifying => startVerify(it),
        .failed => {
            phase = .failed;
            setMessage("The download failed: {s}", .{it.err()});
            changed();
        },
        .cancelled => {
            if (phase != .ready) phase = .available;
            changed();
        },
        else => {},
    }
}

const Verify = struct {
    path: [:0]u8,
    version: [32]u8,
    version_len: usize,
    expect_sha: [updsig.sha_hex_len]u8,
    sig: [updsig.sig_len * 2]u8,
    size: u64,
    result: ?[]const u8 = null,

    fn deinit(self: *Verify) void {
        gpa.free(self.path);
        gpa.destroy(self);
    }
};

fn startVerify(it: *const dl.Item) void {
    const rel = if (release) |*r| r else return;
    const job = gpa.create(Verify) catch return;
    job.* = .{ .path = gpa.dupeSentinel(u8, it.dest, 0) catch {
        gpa.destroy(job);
        return;
    }, .version = undefined, .version_len = @min(rel.version.len, 32), .expect_sha = sha_hex, .sig = sig_hex, .size = rel.dmg_size };
    @memcpy(job.version[0..job.version_len], rel.version[0..job.version_len]);
    phase = .verifying;
    changed();
    const t = std.Thread.spawn(.{}, verifyWork, .{job}) catch {
        job.deinit();
        return verifyFailed("Could not start the check.");
    };
    t.detach();
}

/// Worker: the whole file's SHA-256 against the checksum asset, then the signature over version + checksum.
fn verifyWork(job: *Verify) void {
    defer u.onMain(job, verifyDone);
    const f = std.c.fopen(job.path.ptr, "rb") orelse {
        job.result = "the downloaded file cannot be read";
        return;
    };
    defer _ = std.c.fclose(f);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [65536]u8 = undefined;
    var total: u64 = 0;
    while (true) {
        const n = std.c.fread(&buf, 1, buf.len, f);
        if (n == 0) break;
        h.update(buf[0..n]);
        total += n;
    }
    if (job.size != 0 and total != job.size) {
        job.result = "the file size differs from the release";
        return;
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    const got = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &got, &job.expect_sha)) {
        job.result = "the checksum does not match";
        return;
    }
    updsig.verify(pubkey.hex, &job.sig, job.version[0..job.version_len], &got) catch |e| {
        job.result = switch (e) {
            error.BadKey => "this build has no valid update key",
            error.BadSignature => "the signature file is malformed",
            else => "the signature does not match the update key",
        };
        return;
    };
}

fn verifyDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Verify = @ptrCast(@alignCast(ctx.?));
    defer job.deinit();
    if (phase != .verifying) return;
    if (job.result) |why| {
        _ = std.c.unlink(job.path.ptr);
        return verifyFailed(why);
    }
    startStage(job.path);
}

fn verifyFailed(why: []const u8) void {
    phase = .failed;
    setMessage("Update refused: {s}.", .{why});
    downloader.complete(dl_id, false, "Refused: the download failed its check");
    changed();
    fire(.refused, false);
}

// Staging

const Stage = struct {
    cmd: [:0]u8,
    result: [200]u8 = undefined,
    result_len: usize = 0,
    ok: bool = false,

    fn deinit(self: *Stage) void {
        gpa.free(self.cmd);
        gpa.destroy(self);
    }
};

const stage_script =
    \\dmg=$1; mnt=$2; stage=$3; ver=$4; bid=$5
    \\cleanup() { /usr/bin/hdiutil detach -quiet -force "$mnt" >/dev/null 2>&1; rmdir "$mnt" 2>/dev/null; return 0; }
    \\fail() { echo "FAIL $1"; cleanup; exit 1; }
    \\case "$stage" in */.MeowTerm-update) ;; *) fail "the staging folder is not the expected one" ;; esac
    \\cleanup
    \\mkdir -p "$mnt" || fail "could not create the mount folder"
    \\/usr/bin/hdiutil attach -nobrowse -readonly -noverify -noautoopen -mountpoint "$mnt" "$dmg" >/dev/null 2>&1 || fail "the disk image could not be opened"
    \\[ -d "$mnt/MeowTerm.app" ] || fail "the disk image holds no MeowTerm.app"
    \\rm -rf "$stage"
    \\mkdir -p "$stage" || fail "could not create the staging folder"
    \\/usr/bin/ditto "$mnt/MeowTerm.app" "$stage/MeowTerm.app" >/dev/null 2>&1 || { rm -rf "$stage"; fail "the app could not be copied next to the running one"; }
    \\cleanup
    \\/usr/bin/codesign --verify --deep --strict "$stage/MeowTerm.app" >/dev/null 2>&1 || { rm -rf "$stage"; fail "the copied app fails its code signature check"; }
    \\plist="$stage/MeowTerm.app/Contents/Info.plist"
    \\v=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null)
    \\[ "$v" = "$ver" ] || { rm -rf "$stage"; fail "the app inside is version $v, not $ver"; }
    \\b=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null)
    \\[ "$b" = "$bid" ] || { rm -rf "$stage"; fail "the app inside has another bundle identifier"; }
    \\/usr/bin/xattr -dr com.apple.quarantine "$stage/MeowTerm.app" 2>/dev/null
    \\echo OK
    \\exit 0
;

fn startStage(dmg: [:0]const u8) void {
    const rel = if (release) |*r| r else return;
    var bb: [700]u8 = undefined;
    const bundle = bundlePath(&bb) orelse return verifyFailed("MeowTerm is not running from an app bundle");
    var sb: [700]u8 = undefined;
    const stage = update.stageDir(&sb, bundle) orelse return verifyFailed("no staging folder");
    var db: [700]u8 = undefined;
    const dir = updatesDir(&db) orelse return verifyFailed("no support folder");
    var mb: [800]u8 = undefined;
    const mnt = std.fmt.bufPrint(&mb, "{s}/mnt", .{dir}) catch return;
    const bid_obj = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).msgSend(u.Id, "bundleIdentifier", .{});
    const bid: []const u8 = if (bid_obj != null) u.utf8(u.obj(bid_obj)) else "";
    if (bid.len == 0 or !update.safePath(stage)) return verifyFailed("MeowTerm has no bundle identifier");
    var c: std.ArrayList(u8) = .empty;
    defer c.deinit(gpa);
    c.appendSlice(gpa, "/bin/sh -c ") catch return;
    control.quote(&c, gpa, stage_script) catch return;
    c.appendSlice(gpa, " sh") catch return;
    for ([_][]const u8{ dmg, mnt, stage, rel.version, bid }) |a| {
        c.append(gpa, ' ') catch return;
        control.quote(&c, gpa, a) catch return;
    }
    c.appendSlice(gpa, " 2>&1") catch return;
    const job = gpa.create(Stage) catch return;
    job.* = .{ .cmd = gpa.dupeSentinel(u8, c.items, 0) catch {
        gpa.destroy(job);
        return;
    } };
    phase = .staging;
    changed();
    const t = std.Thread.spawn(.{}, stageWork, .{job}) catch {
        job.deinit();
        return verifyFailed("Could not start the copy.");
    };
    t.detach();
}

fn stageWork(job: *Stage) void {
    defer u.onMain(job, stageDone);
    const out = fsutil.runShell(gpa, job.cmd, 4096) orelse return;
    defer gpa.free(out);
    const t = std.mem.trim(u8, out, " \r\n");
    // The script prints OK last, or "FAIL <reason>".
    const nl = std.mem.lastIndexOfScalar(u8, t, '\n');
    const last = if (nl) |i| t[i + 1 ..] else t;
    if (std.mem.eql(u8, last, "OK")) {
        job.ok = true;
        return;
    }
    const why = if (std.mem.startsWith(u8, last, "FAIL ")) last[5..] else "the copy failed";
    job.result_len = @min(why.len, job.result.len);
    @memcpy(job.result[0..job.result_len], why[0..job.result_len]);
}

fn stageDone(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Stage = @ptrCast(@alignCast(ctx.?));
    defer job.deinit();
    if (phase != .staging) return;
    const rel = if (release) |*r| r else return;
    var db: [800]u8 = undefined;
    if (updatesDir(&db)) |d| {
        var pb: [900]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ d, rel.dmg_name }, 0)) |p| _ = std.c.unlink(p.ptr) else |_| {}
    }
    if (!job.ok) {
        phase = .failed;
        setMessage("Update refused: {s}.", .{if (job.result_len > 0) job.result[0..job.result_len] else "the copy failed"});
        downloader.complete(dl_id, false, "The update could not be staged");
        changed();
        return fire(.refused, false);
    }
    saved.setReady(rel.version);
    saveState();
    phase = .ready;
    install_on_quit = true;
    setMessage("MeowTerm {s} is ready to install.", .{rel.version});
    downloader.complete(dl_id, true, "");
    changed();
    fire(.ready, false);
}

// Installing

pub fn readyVersion() []const u8 {
    if (release) |*r| if (phase == .ready) return r.version;
    return saved.ready();
}

/// The quit question's text for agents that are working: their names, or empty when none works.
pub fn restartNow() void {
    if (phase != .ready) return;
    restart_requested = true;
    restart_at = u.nowMs();
    quit_confirmed = true;
    u.app().msgSend(void, "terminate:", .{@as(?*anyopaque, null)});
}

/// The user said Later, or the quit came by itself: the staged copy installs when the app quits.
pub fn later() void {
    restart_requested = false;
    install_on_quit = true;
}

/// For the quit question: true once, right after Restart now was confirmed.
pub fn takeQuitConfirmed() bool {
    const v = quit_confirmed;
    quit_confirmed = false;
    return v;
}

/// From applicationWillTerminate: starts the swap when an update is staged. True when it was started (the
/// swap then also reopens the app when a relaunch was asked for, so the caller must not).
pub fn afterQuit(relaunch_wanted: bool) bool {
    if (phase != .ready or !install_on_quit or !enabled()) return false;
    var bb: [700]u8 = undefined;
    const bundle = bundlePath(&bb) orelse return false;
    var sb: [800]u8 = undefined;
    const staged = update.stagedApp(&sb, bundle) orelse return false;
    var rb: [800]u8 = undefined;
    const result = supportFile(&rb, "Updates/result.txt") orelse return false;
    paths.makeParents(result);
    // A Restart that was cancelled later (a Save prompt) must not turn a plain quit into a relaunch.
    const relaunch = (restart_requested and u.nowMs() - restart_at < 120_000) or relaunch_wanted;
    const line = (update.swapLine(gpa, std.c.getpid(), bundle, staged, result, readyVersion(), relaunch) catch null) orelse return false;
    defer gpa.free(line);
    const z = gpa.dupeSentinel(u8, line, 0) catch return false;
    defer gpa.free(z);
    _ = system(z.ptr);
    return true;
}

extern "c" fn system(cmd: [*:0]const u8) c_int;

/// The release page, for a release the app cannot install itself.
pub fn openReleasePage() void {
    const rel = if (release) |*r| r else return;
    var b: [200]u8 = undefined;
    const url = std.fmt.bufPrint(&b, "https://github.com/" ++ update.repo ++ "/releases/tag/{s}", .{rel.tag}) catch return;
    const ns = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.strn(url).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{ns.value});
}

/// The one-line state for the Settings card.
pub fn statusLine(buf: []u8) []const u8 {
    if (!enabled()) return "Updates work only in an installed MeowTerm.app.";
    return switch (phase) {
        .idle => if (message_len > 0) messageText() else "Not checked yet in this run.",
        .checking => "Checking for updates\u{2026}",
        .available => std.fmt.bufPrint(buf, "MeowTerm {s} is available.", .{if (release) |*r| r.version else ""}) catch "An update is available.",
        .downloading => "Downloading the update\u{2026}",
        .verifying => "Checking the download\u{2026}",
        .staging => "Preparing the update\u{2026}",
        .ready => std.fmt.bufPrint(buf, "MeowTerm {s} is ready. Restart to install it.", .{readyVersion()}) catch "An update is ready.",
        .failed => if (message_len > 0) messageText() else "The last check failed.",
    };
}

extern "c" fn localtime_r(t: *const i64, out: *anyopaque) ?*anyopaque;
extern "c" fn strftime(buf: [*]u8, max: usize, fmt: [*:0]const u8, tm: *const anyopaque) usize;

/// "Never", or the time of the last check in the local zone ("Dec 04, 14:20").
pub fn lastCheckText(buf: []u8) []const u8 {
    if (saved.last_check <= 0) return "Never";
    var tm: [64]u8 align(8) = undefined;
    const t: i64 = saved.last_check;
    if (localtime_r(&t, &tm) == null) return "Unknown";
    const n = strftime(buf.ptr, buf.len, "%b %d, %H:%M", &tm);
    return buf[0..n];
}
