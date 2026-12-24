//! The phone remote's setup state machine (docs: /Users/rohit/Developer/tmp/remote-phone-ux/v2/spec.md sections 5, 6, 8).
//! Pure: no window, no process, no file. The Phone card (ui/remoteui.zig) draws what `next` and `marks` say; the Tailscale
//! worker (ipc/remote_core.zig, ipc/remote_ts.zig) fills `Probe` from the output of `tailscale status --json` and
//! `tailscale serve status --json`, which the parsers here read.
const std = @import("std");
const rm = @import("remote.zig");

pub const Step = rm.Step;

pub const Setup = enum {
    off,
    checking,
    no_tailscale,
    downloading,
    dl_failed,
    installing,
    not_running,
    stopped,
    signed_out,
    connecting,
    needs_approval,
    https_off,
    serve_confirm,
    serving,
    serve_failed,
    port_busy,
    ready,
    phone_found,
    paired,

    /// The Mac's side is up, so a pairing code can be shown. The remote as a whole is ready only when all five steps are done
    /// (`doneCount`).
    pub fn canPair(self: Setup) bool {
        return self == .ready or self == .phone_found or self == .paired;
    }

    /// Waiting for the outside world: the card re-checks every 2 s while it is open (spec 5.5). The others need a click.
    pub fn polls(self: Setup) bool {
        return switch (self) {
            .checking, .installing, .not_running, .stopped, .signed_out, .connecting, .needs_approval, .serving, .https_off, .no_tailscale => true,
            else => false,
        };
    }
};

pub const Backend = enum { none, needs_login, needs_machine_auth, stopped, starting, running, unknown };

pub const Probe = struct {
    /// A probe has finished at least once.
    checked: bool = false,
    installed: bool = false,
    /// `status --json` answered with JSON (the daemon is reachable).
    cli_ok: bool = false,
    backend: Backend = .none,
    dns: [120]u8 = undefined,
    dns_len: usize = 0,
    cert_domains: u32 = 0,
    auth_url: [200]u8 = undefined,
    auth_len: usize = 0,
    phone_peer: bool = false,
    phone_name: [48]u8 = undefined,
    phone_name_len: usize = 0,
    /// `serve status --json` has an entry for this build's HTTPS port, and it points at this build's port.
    serve_entry: bool = false,
    serve_proxy_ok: bool = false,

    pub fn dnsText(self: *const Probe) []const u8 {
        return self.dns[0..self.dns_len];
    }
    pub fn authText(self: *const Probe) []const u8 {
        return self.auth_url[0..self.auth_len];
    }
    pub fn phoneText(self: *const Probe) []const u8 {
        return self.phone_name[0..self.phone_name_len];
    }
};

/// The download job of the installer, as the app glue sees it.
pub const Dl = enum { none, running, failed, installer_opened };
/// The `tailscale serve` job. `https` is a failed run that looks like "HTTPS is off in the tailnet".
pub const Sj = enum { none, running, failed, https };

pub const Inputs = struct {
    enabled: bool,
    /// `remote-tailscale-run`: false is the old behaviour (a file check and a command to copy).
    run: bool = true,
    bind_failed: bool = false,
    dl: Dl = .none,
    probe: Probe = .{},
    serve: Sj = .none,
    /// `tailscale up` is running (Turn on Tailscale pressed).
    up_running: bool = false,
    devices: u32 = 0,
};

/// Spec 5.3: the first rule that matches wins.
pub fn next(in: Inputs) Setup {
    if (!in.enabled) return .off;
    if (in.bind_failed) return .port_busy;
    switch (in.dl) {
        .running => return .downloading,
        .failed => return .dl_failed,
        .installer_opened => if (!in.probe.installed) return .installing,
        .none => {},
    }
    const p = in.probe;
    if (!p.checked) return .checking;
    if (!p.installed) return .no_tailscale;
    if (!in.run) return if (in.devices > 0) .paired else .ready;
    if (!p.cli_ok) return .not_running;
    switch (p.backend) {
        .stopped => return if (in.up_running) .connecting else .stopped,
        .needs_login => return .signed_out,
        .needs_machine_auth => return .needs_approval,
        .starting, .none => return .connecting,
        .running, .unknown => {},
    }
    if (in.serve == .failed) return .serve_failed;
    if (in.serve == .https or (p.cert_domains == 0 and !p.serve_entry and in.serve != .running)) return .https_off;
    if (in.serve == .running) return .serving;
    if (!p.serve_entry or !p.serve_proxy_ok) return .serve_confirm;
    if (in.devices > 0) return .paired;
    if (p.phone_peer) return .phone_found;
    return .ready;
}

pub const step_count = 5;

/// The five steps, in the order the card shows them.
pub const step_titles = [step_count][]const u8{ "Tailscale is on this Mac", "This Mac is signed in", "Sign in on your phone", "Share MeowTerm on your network", "Scan the code with your phone" };

/// How far each step is. Every place that says how ready the remote is (card, chip, Settings) reads this one answer.
/// `phone` is true when a phone of this person is on the network or the person marked the step by hand. `run` false means that
/// MeowTerm does not run Tailscale, so sharing counts as done only once a phone has come through it.
pub fn marks(s: Setup, run: bool, phone: bool, devices: u32) [step_count]Step {
    var m: [step_count]Step = @splat(.unknown);
    if (s == .off) return m;
    m[0] = switch (s) {
        .checking, .downloading, .installing => .busy,
        .no_tailscale => .todo,
        .dl_failed => .failed,
        else => .done,
    };
    if (m[0] == .done) m[1] = switch (s) {
        .not_running, .stopped, .signed_out, .needs_approval => .todo,
        .connecting => .busy,
        else => .done,
    };
    if (phone or devices > 0) m[2] = .done else if (m[1] == .done) m[2] = .todo;
    if (m[1] == .done) m[3] = switch (s) {
        .serving => .busy,
        .serve_failed, .https_off, .port_busy => .failed,
        .serve_confirm => .todo,
        else => if (run or devices > 0) .done else .todo,
    };
    if (devices > 0) m[4] = .done else if (m[3] == .done) m[4] = .todo;
    return m;
}

pub fn doneCount(m: [step_count]Step) usize {
    var n: usize = 0;
    for (m) |x| n += @intFromBool(x == .done);
    return n;
}

/// The one step the card has open: what failed, else what runs, else the first that is not done. Null when all are done.
pub fn currentStep(m: [step_count]Step) ?usize {
    for ([_]Step{ .failed, .busy }) |k| for (m, 0..) |x, i| if (x == k) return i;
    for (m, 0..) |x, i| if (x != .done) return i;
    return null;
}

/// "2 of 5 done", "Ready" or "Off", for the card, the menu and Settings.
pub fn progressText(buf: []u8, enabled: bool, m: [step_count]Step) []const u8 {
    if (!enabled) return "Off";
    const n = doneCount(m);
    if (n == step_count) return "Ready";
    return std.fmt.bufPrint(buf, "{d} of 5 done", .{n}) catch "Setup not finished";
}

pub const DetailKind = enum { none, info, warn, danger, cmd, progress, qr };

pub const Detail = struct { kind: DetailKind = .none, after: u8 = 0 };

/// The block under a row (spec 4). `run` false adds the copyable command under row 2.
pub fn detailOf(s: Setup, run: bool, have_link: bool) Detail {
    return switch (s) {
        .no_tailscale => if (run) .{ .kind = .info, .after = 0 } else .{},
        .downloading => .{ .kind = .progress, .after = 0 },
        .dl_failed => .{ .kind = .danger, .after = 0 },
        .installing => .{ .kind = .info, .after = 0 },
        .signed_out => if (have_link) .{ .kind = .qr, .after = 1 } else .{},
        .serve_confirm => .{ .kind = .cmd, .after = 3 },
        .serve_failed => .{ .kind = .danger, .after = 3 },
        .https_off => .{ .kind = .warn, .after = 3 },
        .port_busy => .{ .kind = .danger, .after = 3 },
        .ready, .phone_found, .paired => if (run) .{} else .{ .kind = .cmd, .after = 3 },
        else => .{},
    };
}

pub const Action = enum {
    turn_on,
    recheck,
    download,
    cancel_download,
    try_download,
    download_browser,
    open_privacy,
    open_installer,
    open_tailscale,
    turn_on_tailscale,
    open_browser,
    copy_link,
    open_admin,
    link,
    try_link,
    cancel_link,
    copy_command,
    https_done,
    open_settings,
    show_code,
    settings,
    pause,
    sign_in,

    pub fn label(self: Action) []const u8 {
        return switch (self) {
            .turn_on => "Turn on",
            .recheck => "Recheck",
            .download => "Download Tailscale",
            .cancel_download, .cancel_link => "Cancel",
            .try_download, .try_link => "Try again",
            .download_browser => "Download in browser",
            .open_privacy => "Open Privacy & Security",
            .open_installer => "Open installer again",
            .open_tailscale => "Open Tailscale",
            .turn_on_tailscale => "Turn on Tailscale",
            .open_browser => "Open in browser",
            .copy_link => "Copy link",
            .open_admin => "Open admin console",
            .link => "Link MeowTerm",
            .copy_command => "Copy command",
            .https_done => "I turned it on",
            .open_settings => "Open Settings",
            .show_code => "Show pairing code",
            .settings => "Settings",
            .pause => "Pause",
            .sign_in => "Sign in",
        };
    }
};

pub const Actions = struct {
    list: [4]Action = undefined,
    n: usize = 0,

    pub fn of(a: []const Action) Actions {
        var r = Actions{};
        for (a) |x| {
            r.list[r.n] = x;
            r.n += 1;
        }
        return r;
    }
    pub fn slice(self: *const Actions) []const Action {
        return self.list[0..self.n];
    }
};

pub const ActionCtx = struct {
    run: bool = true,
    /// A sign-in link is known (from `status --json` or from `up --json`): the QR block has its own buttons.
    have_link: bool = false,
    /// `tailscale up` ended with an error: the person is offered the app itself (spec U2).
    up_failed: bool = false,
};

/// The bottom buttons of a state, primary first (spec 6.3). Deviation: `signed_out` without a link has a "Sign in" button, so
/// `tailscale up --json` runs only after a press (decision 1).
pub fn actionsOf(s: Setup, c: ActionCtx) Actions {
    const run = c.run;
    return switch (s) {
        .off => Actions.of(&.{.turn_on}),
        .checking, .connecting => Actions.of(&.{.recheck}),
        .signed_out => if (c.have_link) Actions.of(&.{.recheck}) else Actions.of(&.{ .sign_in, .recheck }),
        .no_tailscale => if (run) Actions.of(&.{ .download, .recheck }) else Actions.of(&.{.recheck}),
        .downloading => Actions.of(&.{.cancel_download}),
        .dl_failed => Actions.of(&.{ .try_download, .download_browser }),
        .installing => Actions.of(&.{ .open_privacy, .open_installer }),
        .not_running => Actions.of(&.{ .open_tailscale, .recheck }),
        .stopped => if (c.up_failed) Actions.of(&.{ .turn_on_tailscale, .open_tailscale, .recheck }) else Actions.of(&.{ .turn_on_tailscale, .recheck }),
        .needs_approval => Actions.of(&.{ .open_admin, .recheck }),
        .serve_confirm => Actions.of(&.{ .link, .recheck }),
        .serving => Actions.of(&.{.cancel_link}),
        .https_off => Actions.of(&.{ .open_admin, .https_done }),
        .serve_failed => Actions.of(&.{ .try_link, .copy_command }),
        .port_busy => Actions.of(&.{ .open_settings, .recheck }),
        .ready, .phone_found, .paired => Actions.of(&.{ .show_code, .recheck, .settings, .pause }),
    };
}

// Tailscale's output

/// What `Setup` needs from `tailscale status --json` (spec 6, C1). False when the text is not JSON or has no BackendState.
pub fn parseStatus(json: []const u8, p: *Probe) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch return false;
    if (root != .object) return false;
    const bs = strOf(root.object.get("BackendState")) orelse return false;
    p.backend = backendOf(bs);
    p.auth_len = copyTo(&p.auth_url, strOf(root.object.get("AuthURL")) orelse "");
    p.cert_domains = 0;
    if (root.object.get("CertDomains")) |c| if (c == .array) {
        p.cert_domains = @intCast(c.array.items.len);
    };
    p.dns_len = 0;
    p.phone_peer = false;
    p.phone_name_len = 0;
    var self_user: i64 = -1;
    if (root.object.get("Self")) |s| if (s == .object) {
        const d = strOf(s.object.get("DNSName")) orelse "";
        p.dns_len = copyTo(&p.dns, std.mem.trimEnd(u8, d, "."));
        if (s.object.get("UserID")) |uid| if (uid == .integer) {
            self_user = uid.integer;
        };
    };
    // A phone of this person: a peer that runs iOS or Android under the same user (spec U6: the OS strings are unverified).
    if (root.object.get("Peer")) |peers| if (peers == .object and self_user >= 0) {
        var it = peers.object.iterator();
        while (it.next()) |e| {
            if (e.value_ptr.* != .object) continue;
            const po = e.value_ptr.object;
            const os = strOf(po.get("OS")) orelse continue;
            const uid = po.get("UserID") orelse continue;
            if (uid != .integer or uid.integer != self_user) continue;
            if (!std.ascii.eqlIgnoreCase(os, "iOS") and !std.ascii.eqlIgnoreCase(os, "android")) continue;
            const host = strOf(po.get("HostName")) orelse "phone";
            var nb: [48]u8 = undefined;
            const t = std.fmt.bufPrint(&nb, "{s} ({s})", .{ host, os }) catch host;
            p.phone_name_len = copyTo(&p.phone_name, t);
            p.phone_peer = true;
            break;
        }
    };
    return true;
}

fn strOf(v: ?std.json.Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

fn copyTo(dst: []u8, src: []const u8) usize {
    const n = @min(dst.len, src.len);
    @memcpy(dst[0..n], src[0..n]);
    return n;
}

fn backendOf(s: []const u8) Backend {
    const names = [_]struct { []const u8, Backend }{
        .{ "NoState", .none },
        .{ "NeedsLogin", .needs_login },
        .{ "NeedsMachineAuth", .needs_machine_auth },
        .{ "Stopped", .stopped },
        .{ "Starting", .starting },
        .{ "Running", .running },
    };
    for (names) |n| if (std.mem.eql(u8, s, n[0])) return n[1];
    return .unknown;
}

/// `tailscale serve status --json` (C2): sets `serve_entry` (a Web entry for `<dns>:<https_port>`, or `<dns>` for 443) and
/// `serve_proxy_ok` (its "/" handler proxies to `http://127.0.0.1:<port>`). Not JSON or empty means no entry.
pub fn parseServeStatus(json: []const u8, dns: []const u8, https_port: u16, port: u16, p: *Probe) void {
    p.serve_entry = false;
    p.serve_proxy_ok = false;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, json, .{}) catch return;
    if (root != .object) return;
    const web = root.object.get("Web") orelse return;
    if (web != .object) return;
    var k1: [160]u8 = undefined;
    var k2: [160]u8 = undefined;
    const with_port = std.fmt.bufPrint(&k1, "{s}:{d}", .{ dns, https_port }) catch return;
    const bare: []const u8 = if (https_port == 443) (std.fmt.bufPrint(&k2, "{s}", .{dns}) catch return) else "";
    var want: [60]u8 = undefined;
    const proxy = std.fmt.bufPrint(&want, "http://127.0.0.1:{d}", .{port}) catch return;
    var it = web.object.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        if (!std.mem.eql(u8, key, with_port) and !(bare.len > 0 and std.mem.eql(u8, key, bare))) continue;
        p.serve_entry = true;
        if (e.value_ptr.* != .object) return;
        const h = e.value_ptr.object.get("Handlers") orelse return;
        if (h != .object) return;
        const slash = h.object.get("/") orelse return;
        if (slash != .object) return;
        const pr = strOf(slash.object.get("Proxy")) orelse return;
        p.serve_proxy_ok = std.mem.eql(u8, pr, proxy);
        return;
    }
}

/// Reads the stream of `tailscale up --json` (spec C4): indented JSON blocks that may arrive split across reads. The first
/// block with an `AuthURL` is kept. `error_text` holds an `Error` of a later block.
pub const UpParser = struct {
    buf: [4096]u8 = undefined,
    n: usize = 0,
    depth: u32 = 0,
    in_str: bool = false,
    esc: bool = false,
    url: [200]u8 = undefined,
    url_len: usize = 0,

    pub fn urlText(self: *const UpParser) []const u8 {
        return self.url[0..self.url_len];
    }

    pub fn feed(self: *UpParser, bytes: []const u8) void {
        for (bytes) |c| {
            if (self.depth == 0 and c != '{') continue;
            if (self.n < self.buf.len) {
                self.buf[self.n] = c;
                self.n += 1;
            } else {
                // A block larger than the buffer: drop it and wait for the next one.
                self.n = 0;
                self.depth = 0;
                self.in_str = false;
                continue;
            }
            if (self.in_str) {
                if (self.esc) self.esc = false else if (c == '\\') self.esc = true else if (c == '"') self.in_str = false;
                continue;
            }
            switch (c) {
                '"' => self.in_str = true,
                '{' => self.depth += 1,
                '}' => {
                    self.depth -= 1;
                    if (self.depth == 0) {
                        self.block(self.buf[0..self.n]);
                        self.n = 0;
                    }
                },
                else => {},
            }
        }
    }

    fn block(self: *UpParser, text: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const root = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), text, .{}) catch return;
        if (root != .object or self.url_len > 0) return;
        const u = strOf(root.object.get("AuthURL")) orelse return;
        if (u.len == 0) return;
        self.url_len = copyTo(&self.url, u);
    }
};

/// A link MeowTerm opens or copies for the person: https and exactly this host (spec 9). Anything else is ignored.
pub fn urlHostIs(url: []const u8, host: []const u8) bool {
    const pre = "https://";
    if (!std.mem.startsWith(u8, url, pre)) return false;
    const rest = url[pre.len..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    return std.mem.eql(u8, rest[0..end], host) and std.mem.indexOfAny(u8, url, " \t\r\n\"'<>\\") == null;
}

/// The sign-in page (spec 5.4 Open in browser): only login.tailscale.com.
pub fn signInUrlOk(url: []const u8) bool {
    return urlHostIs(url, "login.tailscale.com");
}

/// An admin or help page named in the output of `serve`: Tailscale's own hosts only.
pub fn adminUrlOk(url: []const u8) bool {
    return urlHostIs(url, "login.tailscale.com") or urlHostIs(url, "tailscale.com");
}

/// The first `https://` word of `text` that `adminUrlOk` accepts, or empty.
pub fn findAdminUrl(text: []const u8) []const u8 {
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (it.next()) |w| if (adminUrlOk(w)) return w;
    return "";
}

/// The last non-empty line of `text`, at most `max` bytes (cut at the tail), for the failure box.
pub fn lastLine(text: []const u8, max: usize) []const u8 {
    var end = text.len;
    while (end > 0 and (text[end - 1] == '\n' or text[end - 1] == '\r' or text[end - 1] == ' ')) end -= 1;
    var start = end;
    while (start > 0 and text[start - 1] != '\n') start -= 1;
    const l = text[start..end];
    return if (l.len > max) l[0..max] else l;
}

/// Whether the output of a failed `serve` says the tailnet has HTTPS off (spec U4).
pub fn looksHttpsOff(text: []const u8) bool {
    return std.ascii.findIgnoreCase(text, "https") != null and (std.ascii.findIgnoreCase(text, "not enabled") != null or
        std.ascii.findIgnoreCase(text, "enable https") != null or std.ascii.findIgnoreCase(text, "admin/dns") != null or
        std.ascii.findIgnoreCase(text, "certificates") != null);
}

/// Commands (spec 6). Every argument is a fixed word or a number: nothing the person or the network typed.
pub const Cmd = enum { version, status, serve_status, up, up_json, serve };

pub const Argv = struct {
    items: [6][]const u8 = undefined,
    n: usize = 0,
    nb: [2][40]u8 = undefined,

    pub fn slice(self: *const Argv) []const []const u8 {
        return self.items[0..self.n];
    }
    fn push(self: *Argv, s: []const u8) void {
        self.items[self.n] = s;
        self.n += 1;
    }
};

/// `argv` is rebuilt into the caller's storage (it holds pointers into itself: keep it where it is).
pub fn buildArgv(out: *Argv, cmd: Cmd, https_port: u16, port: u16) void {
    out.n = 0;
    switch (cmd) {
        .version => out.push("version"),
        .status => {
            out.push("status");
            out.push("--json");
        },
        .serve_status => {
            out.push("serve");
            out.push("status");
            out.push("--json");
        },
        .up => {
            out.push("up");
            out.push("--timeout=60s");
        },
        .up_json => {
            out.push("up");
            out.push("--json");
            out.push("--timeout=300s");
        },
        .serve => {
            out.push("serve");
            out.push("--bg");
            out.push(std.fmt.bufPrint(&out.nb[0], "--https={d}", .{https_port}) catch "--https=443");
            out.push(std.fmt.bufPrint(&out.nb[1], "http://127.0.0.1:{d}", .{port}) catch "http://127.0.0.1:7681");
        },
    }
}

/// The URL shown to the person and put in the QR: `https://<dns>` for 443, else `https://<dns>:<port>`.
pub fn linkBase(buf: []u8, dns: []const u8, https_port: u16) []const u8 {
    if (dns.len == 0) return "";
    if (https_port == 443) return std.fmt.bufPrint(buf, "https://{s}", .{dns}) catch "";
    return std.fmt.bufPrint(buf, "https://{s}:{d}", .{ dns, https_port }) catch "";
}

// Tests

const status_stopped =
    \\{"Version":"1.106.5-t051131ddb","TUN":true,"BackendState":"Stopped","HaveNodeKey":true,"AuthURL":"",
    \\ "Self":{"ID":"nBhR4o1fFV11CNTRL","HostName":"Rohit\u2019s MacBook Air","DNSName":"rohits-macbook-air.taila405e0.ts.net.","OS":"macOS","UserID":917084552906673},
    \\ "Peer":null,"CertDomains":["rohits-macbook-air.taila405e0.ts.net"],"MagicDNSEnabled":true}
;

const status_running =
    \\{"BackendState":"Running","AuthURL":"","Self":{"DNSName":"mac.tail1.ts.net.","UserID":7},
    \\ "CertDomains":["mac.tail1.ts.net"],
    \\ "Peer":{"nodekey:aa":{"HostName":"iPad","OS":"iOS","UserID":7},"nodekey:bb":{"HostName":"work-laptop","OS":"linux","UserID":7},
    \\ "nodekey:cc":{"HostName":"friend-phone","OS":"android","UserID":9}}}
;

const serve_dev =
    \\{"TCP":{"8443":{"HTTPS":true}},"Web":{"rohits-macbook-air.taila405e0.ts.net:8443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:7691"}}}}}
;

fn ins(over: anytype) Inputs {
    var i = Inputs{ .enabled = true, .probe = .{ .checked = true, .installed = true, .cli_ok = true, .backend = .running, .cert_domains = 1, .serve_entry = true, .serve_proxy_ok = true } };
    inline for (@typeInfo(@TypeOf(over)).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "probe")) {
            i.probe = @field(over, name);
        } else @field(i, name) = @field(over, name);
    }
    return i;
}

test "next: every state of spec 5.3, in order" {
    const E = std.testing.expectEqual;
    const p = Probe{ .checked = true, .installed = true, .cli_ok = true, .backend = .running, .cert_domains = 1, .serve_entry = true, .serve_proxy_ok = true };
    try E(Setup.off, next(ins(.{ .enabled = false, .bind_failed = true })));
    try E(Setup.port_busy, next(ins(.{ .bind_failed = true, .dl = Dl.running })));
    try E(Setup.downloading, next(ins(.{ .dl = Dl.running })));
    try E(Setup.dl_failed, next(ins(.{ .dl = Dl.failed })));
    var q = p;
    q.installed = false;
    try E(Setup.installing, next(ins(.{ .dl = Dl.installer_opened, .probe = q })));
    // The app is there already: the installer state ends.
    try E(Setup.ready, next(ins(.{ .dl = Dl.installer_opened })));
    q = p;
    q.checked = false;
    try E(Setup.checking, next(ins(.{ .probe = q })));
    q = p;
    q.installed = false;
    try E(Setup.no_tailscale, next(ins(.{ .probe = q })));
    q = p;
    q.cli_ok = false;
    try E(Setup.not_running, next(ins(.{ .probe = q })));
    q = p;
    q.backend = .stopped;
    try E(Setup.stopped, next(ins(.{ .probe = q })));
    try E(Setup.connecting, next(ins(.{ .probe = q, .up_running = true })));
    q.backend = .needs_login;
    try E(Setup.signed_out, next(ins(.{ .probe = q })));
    q.backend = .needs_machine_auth;
    try E(Setup.needs_approval, next(ins(.{ .probe = q })));
    q.backend = .starting;
    try E(Setup.connecting, next(ins(.{ .probe = q })));
    try E(Setup.serve_failed, next(ins(.{ .serve = Sj.failed })));
    try E(Setup.https_off, next(ins(.{ .serve = Sj.https })));
    q = p;
    q.cert_domains = 0;
    q.serve_entry = false;
    try E(Setup.https_off, next(ins(.{ .probe = q })));
    try E(Setup.serving, next(ins(.{ .serve = Sj.running, .probe = q })));
    q = p;
    q.serve_entry = false;
    try E(Setup.serve_confirm, next(ins(.{ .probe = q })));
    q = p;
    q.serve_proxy_ok = false;
    try E(Setup.serve_confirm, next(ins(.{ .probe = q })));
    try E(Setup.ready, next(ins(.{})));
    q = p;
    q.phone_peer = true;
    try E(Setup.phone_found, next(ins(.{ .probe = q })));
    try E(Setup.paired, next(ins(.{ .probe = q, .devices = 2 })));
}

test "next: with remote-tailscale-run off nothing but the file check is used" {
    const E = std.testing.expectEqual;
    var q = Probe{ .checked = true, .installed = true };
    try E(Setup.ready, next(ins(.{ .run = false, .probe = q })));
    try E(Setup.paired, next(ins(.{ .run = false, .probe = q, .devices = 1 })));
    q.installed = false;
    try E(Setup.no_tailscale, next(ins(.{ .run = false, .probe = q })));
    const a = actionsOf(.no_tailscale, .{ .run = false });
    try E(@as(usize, 1), a.n);
    try E(Action.recheck, a.list[0]);
    try E(DetailKind.cmd, detailOf(.ready, false, false).kind);
    try E(@as(usize, 2), actionsOf(.signed_out, .{}).n);
    try E(@as(usize, 1), actionsOf(.signed_out, .{ .have_link = true }).n);
    try E(@as(usize, 3), actionsOf(.stopped, .{ .up_failed = true }).n);
}

test "marks, details and actions exist for every state" {
    for (std.enums.values(Setup)) |s| {
        const m = marks(s, true, false, 0);
        const a = actionsOf(s, .{});
        try std.testing.expect(a.n >= 1 and a.n <= 4);
        const d = detailOf(s, true, true);
        // A block belongs to the open step.
        if (d.kind != .none) try std.testing.expectEqual(@as(?usize, d.after), currentStep(marks(s, true, true, 0)));
        // Nothing but a paired phone makes the remote ready.
        try std.testing.expect(doneCount(m) < step_count);
    }
    try std.testing.expect(!Setup.serve_confirm.canPair() and Setup.paired.canPair());
    try std.testing.expect(Setup.signed_out.polls() and !Setup.serve_confirm.polls() and !Setup.ready.polls());
}

test "progress is counted from the steps" {
    var b: [80]u8 = undefined;
    // Tailscale runs and shares, but no phone has signed in: three of five, and not "ready".
    const up = marks(.ready, true, false, 0);
    try std.testing.expectEqualStrings("3 of 5 done", progressText(&b, true, up));
    const all = marks(.paired, true, false, 1);
    try std.testing.expectEqualStrings("Ready", progressText(&b, true, all));
    try std.testing.expectEqualStrings("Off", progressText(&b, false, all));
    // A failure is the open step even when an earlier one is not done.
    try std.testing.expectEqual(@as(?usize, 3), currentStep(marks(.serve_failed, true, false, 0)));
    try std.testing.expectEqual(@as(?usize, 0), currentStep(marks(.dl_failed, true, false, 0)));
    // MeowTerm does not run Tailscale: sharing is known to work only once a phone came through.
    try std.testing.expectEqual(Step.todo, marks(.ready, false, true, 0)[3]);
    try std.testing.expectEqual(Step.done, marks(.paired, false, true, 1)[3]);
    // A paired phone stays paired while Tailscale is off.
    try std.testing.expectEqual(Step.done, marks(.stopped, true, false, 1)[4]);
}

test "parseStatus: the real output with the VPN off" {
    var p = Probe{};
    try std.testing.expect(parseStatus(status_stopped, &p));
    try std.testing.expectEqual(Backend.stopped, p.backend);
    try std.testing.expectEqualStrings("rohits-macbook-air.taila405e0.ts.net", p.dnsText());
    try std.testing.expectEqual(@as(u32, 1), p.cert_domains);
    try std.testing.expect(!p.phone_peer);
    try std.testing.expectEqualStrings("", p.authText());
}

test "parseStatus: a phone of the same user is found, other peers are not" {
    var p = Probe{};
    try std.testing.expect(parseStatus(status_running, &p));
    try std.testing.expectEqual(Backend.running, p.backend);
    try std.testing.expect(p.phone_peer);
    try std.testing.expectEqualStrings("iPad (iOS)", p.phoneText());
    // Only another person's phone: not ours.
    var q = Probe{};
    _ = parseStatus("{\"BackendState\":\"Running\",\"Self\":{\"UserID\":7},\"Peer\":{\"k\":{\"OS\":\"android\",\"UserID\":9}}}", &q);
    try std.testing.expect(!q.phone_peer);
}

test "parseStatus: not JSON, truncated and a login link" {
    var p = Probe{};
    try std.testing.expect(!parseStatus("Tailscale is stopped.\n", &p));
    try std.testing.expect(!parseStatus(status_running[0..60], &p));
    try std.testing.expect(!parseStatus("{\"Version\":\"1\"}", &p));
    try std.testing.expect(parseStatus("{\"BackendState\":\"NeedsLogin\",\"AuthURL\":\"https://login.tailscale.com/a/abc\"}", &p));
    try std.testing.expectEqual(Backend.needs_login, p.backend);
    try std.testing.expectEqualStrings("https://login.tailscale.com/a/abc", p.authText());
    try std.testing.expect(parseStatus("{\"BackendState\":\"Weird\"}", &p));
    try std.testing.expectEqual(Backend.unknown, p.backend);
}

test "parseServeStatus: the real dev entry, a 443 entry and no entry" {
    var p = Probe{};
    parseServeStatus(serve_dev, "rohits-macbook-air.taila405e0.ts.net", 8443, 7691, &p);
    try std.testing.expect(p.serve_entry and p.serve_proxy_ok);
    // The same entry for another local port: present, but pointing elsewhere.
    parseServeStatus(serve_dev, "rohits-macbook-air.taila405e0.ts.net", 8443, 7681, &p);
    try std.testing.expect(p.serve_entry and !p.serve_proxy_ok);
    // 443 may be written with or without the port (spec U7).
    const bare = "{\"Web\":{\"mac.ts.net\":{\"Handlers\":{\"/\":{\"Proxy\":\"http://127.0.0.1:7681\"}}}}}";
    parseServeStatus(bare, "mac.ts.net", 443, 7681, &p);
    try std.testing.expect(p.serve_entry and p.serve_proxy_ok);
    const with443 = "{\"Web\":{\"mac.ts.net:443\":{\"Handlers\":{\"/\":{\"Proxy\":\"http://127.0.0.1:7681\"}}}}}";
    parseServeStatus(with443, "mac.ts.net", 443, 7681, &p);
    try std.testing.expect(p.serve_entry and p.serve_proxy_ok);
    parseServeStatus("{}", "mac.ts.net", 443, 7681, &p);
    try std.testing.expect(!p.serve_entry);
    parseServeStatus("No serve config\n", "mac.ts.net", 443, 7681, &p);
    try std.testing.expect(!p.serve_entry);
    // Another host's entry is not ours.
    parseServeStatus(bare, "other.ts.net", 443, 7681, &p);
    try std.testing.expect(!p.serve_entry);
}

test "UpParser: blocks split across reads, two blocks" {
    const text =
        \\{
        \\  "AuthURL": "https://login.tailscale.com/a/1a2b3c",
        \\  "QR": "data:image/png;base64,AAAA",
        \\  "BackendState": "NeedsLogin"
        \\}
        \\{
        \\  "BackendState": "Running",
        \\  "Error": "a \"quoted\" } brace"
        \\}
    ;
    var whole = UpParser{};
    whole.feed(text);
    try std.testing.expectEqualStrings("https://login.tailscale.com/a/1a2b3c", whole.urlText());
    var split = UpParser{};
    var i: usize = 0;
    while (i < text.len) : (i += 7) split.feed(text[i..@min(text.len, i + 7)]);
    try std.testing.expectEqualStrings("https://login.tailscale.com/a/1a2b3c", split.urlText());
    var none = UpParser{};
    none.feed("noise {\"BackendState\":\"Running\"} more");
    try std.testing.expectEqual(@as(usize, 0), none.url_len);
}

test "link hosts: only Tailscale's own, over https" {
    try std.testing.expect(signInUrlOk("https://login.tailscale.com/a/abc"));
    try std.testing.expect(!signInUrlOk("http://login.tailscale.com/a/abc"));
    try std.testing.expect(!signInUrlOk("https://login.tailscale.com.evil.com/a"));
    try std.testing.expect(!signInUrlOk("https://evil.com/login.tailscale.com/"));
    try std.testing.expect(!signInUrlOk("https://login.tailscale.com@evil.com/"));
    try std.testing.expect(!signInUrlOk("https://login.tailscale.com/a b"));
    try std.testing.expect(adminUrlOk("https://tailscale.com/kb/1153"));
    try std.testing.expect(!adminUrlOk("https://example.com/"));
    try std.testing.expectEqualStrings("https://login.tailscale.com/admin/dns", findAdminUrl("HTTPS is off. Visit https://evil.com/x or https://login.tailscale.com/admin/dns now"));
    try std.testing.expectEqualStrings("tail", lastLine("a\nb\n\ntail\n\n", 40));
    try std.testing.expect(looksHttpsOff("Serve is not enabled on your tailnet. HTTPS not enabled. Visit https://login.tailscale.com/admin/dns"));
    try std.testing.expect(!looksHttpsOff("listener already exists for port 443"));
}

test "argv never reaches funnel, reset, logout, down or an auth key" {
    const banned = [_][]const u8{ "funnel", "reset", "logout", "down", "login", "--reset", "--auth-key", "off" };
    var a = Argv{};
    for (std.enums.values(Cmd)) |c| {
        buildArgv(&a, c, 8443, 7691);
        for (a.slice()) |w| {
            for (banned) |b| try std.testing.expect(!std.mem.eql(u8, w, b) and !std.mem.startsWith(u8, w, "--auth-key"));
        }
    }
    buildArgv(&a, .serve, 443, 7681);
    var joined: [120]u8 = undefined;
    var n: usize = 0;
    for (a.slice(), 0..) |w, i| {
        if (i > 0) {
            joined[n] = ' ';
            n += 1;
        }
        @memcpy(joined[n .. n + w.len], w);
        n += w.len;
    }
    try std.testing.expectEqualStrings("serve --bg --https=443 http://127.0.0.1:7681", joined[0..n]);
    buildArgv(&a, .status, 443, 7681);
    try std.testing.expectEqual(@as(usize, 2), a.slice().len);
}

test "linkBase: the QR link host" {
    var b: [160]u8 = undefined;
    try std.testing.expectEqualStrings("https://mac.ts.net", linkBase(&b, "mac.ts.net", 443));
    try std.testing.expectEqualStrings("https://mac.ts.net:8443", linkBase(&b, "mac.ts.net", 8443));
    try std.testing.expectEqualStrings("", linkBase(&b, "", 443));
}

/// "just now", "5 min ago", "3 h ago", "2 d ago" for a device's last-seen time; "never" when it has not been seen.
pub fn agoText(buf: []u8, now: i64, seen: i64) []const u8 {
    if (seen <= 0) return "never";
    const d = @max(now - seen, 0);
    return (if (d < 60) std.fmt.bufPrint(buf, "just now", .{}) else if (d < 3600) std.fmt.bufPrint(buf, "{d} min ago", .{@divTrunc(d, 60)}) else if (d < 86400) std.fmt.bufPrint(buf, "{d} h ago", .{@divTrunc(d, 3600)}) else std.fmt.bufPrint(buf, "{d} d ago", .{@divTrunc(d, 86400)})) catch "";
}

test "agoText: last seen in plain words" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("never", agoText(&b, 1000, 0));
    try std.testing.expectEqualStrings("just now", agoText(&b, 1000, 990));
    try std.testing.expectEqualStrings("5 min ago", agoText(&b, 1000, 700));
    try std.testing.expectEqualStrings("2 h ago", agoText(&b, 10000, 2500));
    try std.testing.expectEqualStrings("3 d ago", agoText(&b, 300000, 20000));
}
