//! Small decisions of the agent poll that must hold without a running app: which generation a background transcript job
//! belongs to, when a missing session file is searched for again, and when the sub-agent folder is listed again. Pure.
const std = @import("std");

/// One app-wide counter. Every agent entry takes its `tail_gen` from here, on creation and whenever a different CLI
/// takes over the pane, so a job started for one entry can never match another entry (a per-entry counter restarts at 0
/// for a new agent in the same pane). Main thread only. shortcut: wraps after 4 billion sessions; the odds of a
/// stale job still running by then are nil.
var tail_gen_counter: u32 = 0;

pub fn nextTailGen() u32 {
    tail_gen_counter +%= 1;
    return tail_gen_counter;
}

/// Whether this poll copies the pane's screen, which holds the mode line and the approval prompt. The open tab is read on every
/// second poll, and on every poll while its agent works or waits. A hidden tab is read every second poll (2 s) while its agent
/// works or waits, at once on the poll that sees the work stop, and every tenth poll in any case: work that began and ended
/// between two polls can also leave a question.
pub fn wantScreen(visible: bool, tick: u32, watching: bool, just_stopped: bool) bool {
    if (visible) return tick % 2 == 0 or watching;
    return just_stopped or (watching and tick % 2 == 0) or tick % 10 == 0;
}

/// Seconds after work was last seen in which a question is still looked for.
pub const watch_secs: i64 = 6;

pub const Verdict = struct {
    /// The result belongs to the job the entry started: the entry is no longer busy.
    clear_busy: bool,
    /// The result belongs to the entry's current session: its values replace the cached ones.
    apply: bool,
};

/// `job_gen` is the generation the entry's running job was started with, `entry_gen` its current one, `res_gen` the
/// one the finished job carries. A result of a job some other entry started must not touch this entry at all.
pub fn verdict(job_gen: u32, entry_gen: u32, res_gen: u32) Verdict {
    return .{ .clear_busy = res_gen == job_gen, .apply = res_gen == entry_gen };
}

/// Seconds before a Kiro, Codex or Claude session file that was not there is searched for again. A session file
/// appears with the first prompt, so the first minute after attach looks often; after that it looks rarely.
pub fn findRetryDelay(secs_since_attach: i64) i64 {
    return if (secs_since_attach < 60) 2 else if (secs_since_attach < 300) 10 else 60;
}

/// True when the transcript at `path` (`.../<id>.jsonl`) belongs to another session than `id`: the agent started a new
/// session in the same process (`/clear`, `/resume`), so the transcript must be looked up again.
pub fn transcriptStale(path: []const u8, id: []const u8) bool {
    const base = std.fs.path.basename(path);
    const stem = if (std.mem.endsWith(u8, base, ".jsonl")) base[0 .. base.len - ".jsonl".len] else base;
    return id.len > 0 and !std.mem.eql(u8, stem, id);
}

/// How often a worker looks for a session file that is not there yet (a check of the folders' modification seconds).
pub const find_poll_secs: i64 = 2;

/// Seconds between two full searches that a folder change starts. The Kiro signature also moves when another project's
/// Kiro session is written, so without this gap a busy second agent would start a full search every 2 s.
pub const change_search_gap: i64 = 5;

/// The full search runs when it is due (`findRetryDelay` after the last one) or when a folder it looks in changed since
/// the last look and the last full search ended at least `change_search_gap` s ago. A first prompt is found about 6 s after it is written
/// (the 5 s gap, plus the worker starts only on every second one-second tick).
pub fn searchWanted(due: bool, sig: u64, prev_sig: u64, searched_recently: bool) bool {
    return due or (sig != prev_sig and !searched_recently);
}

/// Seconds until the next look for a session file. In the first minute, and while the watched folders keep changing,
/// every `find_poll_secs`; after that, with the signature unchanged since the last look, every 5 s.
pub fn pollDelay(secs_since_attach: i64, sig_unchanged: bool) i64 {
    return if (secs_since_attach < 60 or !sig_unchanged) find_poll_secs else 5;
}

/// The signature `findDone` stores. A change the search skipped (inside the gap) is not stored, so the next look still
/// sees it as a change and searches.
pub fn storedSig(searched: bool, new_sig: u64, prev_sig: u64) u64 {
    return if (searched or new_sig == prev_sig) new_sig else prev_sig;
}

/// Seconds until the next look when a change is pending (skipped inside the gap): the rest of the gap, at least 1, so the
/// costly signature is not computed again before the search it leads to is allowed.
pub fn pendingDelay(since_search: i64) i64 {
    return @max(1, change_search_gap - since_search);
}

/// What a Kiro session folder adds to the search signature: its modification second when it was touched since 5 s
/// before the agent attached (the first write of its files changes it), else a constant, so the many old session
/// folders never change the signature.
pub fn kiroSessionSig(mtime: i64, attached_at: i64) i64 {
    return if (mtime >= attached_at - 5) mtime else -2;
}

/// A transcript read is skipped when the file is as it was at the last read and the agent is not working.
pub fn skipTail(unchanged: bool, working: bool) bool {
    return unchanged and !working;
}

/// Seconds after a failed transcript read before it is tried again although the file looks unchanged. A one-off failure
/// (no free file descriptor, a transient open error) on an idle agent's file would otherwise stay until its next write.
pub const failed_retry_secs: i64 = 60;

pub fn failedRetryDue(failed: bool, failed_at: i64, now: i64) bool {
    return failed and now - failed_at >= failed_retry_secs;
}

test "a failed transcript read is retried after a minute, not before" {
    try std.testing.expect(!failedRetryDue(true, 100, 159));
    try std.testing.expect(failedRetryDue(true, 100, 160));
    try std.testing.expect(!failedRetryDue(false, 100, 1000));
}

/// The sub-agent folder is listed again while sub-agents were counted (their age is time-dependent) or when the folder
/// changed. shortcut: a sub-agent file appended to without the folder changing, after all were idle for 15 s, is
/// counted only at the next folder change.
pub fn subAgentsStale(cached_count: u32, cached_mtime: i64, dir_mtime: i64) bool {
    return cached_count > 0 or cached_mtime != dir_mtime;
}

/// A file read at `read_at` that still has the same modification second and size is unchanged only when it was
/// last modified before the second of that read: a write later in the same second would not change either.
pub fn fileUnchanged(prev_mtime: i64, prev_size: u64, mtime: i64, size: u64, read_at: i64) bool {
    return prev_mtime == mtime and prev_size == size and read_at > mtime;
}

test "a change skipped inside the gap stays pending and the search runs after the gap" {
    // Search ran: new signature stored. Skipped change: old one kept, so the next look still differs.
    try std.testing.expectEqual(@as(u64, 7), storedSig(true, 7, 3));
    try std.testing.expectEqual(@as(u64, 3), storedSig(false, 7, 3));
    try std.testing.expectEqual(@as(u64, 3), storedSig(false, 3, 3));
    // First look after the gap: the kept signature differs, nothing is recent, the search runs.
    try std.testing.expect(!searchWanted(false, 7, storedSig(false, 7, 3), true));
    try std.testing.expect(searchWanted(false, 7, storedSig(false, 7, 3), false));
    try std.testing.expectEqual(@as(i64, 3), pendingDelay(2));
    try std.testing.expectEqual(@as(i64, 1), pendingDelay(9));
}

test "tail generations are unique across entries, so a stale job never matches a new agent" {
    const old_entry_gen = nextTailGen();
    // The old agent exits; a new one in the same pane starts with its own generation.
    const new_entry_gen = nextTailGen();
    try std.testing.expect(old_entry_gen != new_entry_gen);
    // A job started for the old entry finishes after the new entry exists: it must not apply or clear busy there.
    const v = verdict(new_entry_gen, new_entry_gen, old_entry_gen);
    try std.testing.expect(!v.apply and !v.clear_busy);
}

test "a job of the entry's own previous session clears busy but is not applied" {
    const g1 = nextTailGen();
    const g2 = nextTailGen(); // a different CLI took over the same entry while the job ran
    const v = verdict(g1, g2, g1);
    try std.testing.expect(v.clear_busy and !v.apply);
    const ok = verdict(g2, g2, g2);
    try std.testing.expect(ok.clear_busy and ok.apply);
}

test "a transcript of another session id is stale" {
    try std.testing.expect(!transcriptStale("/h/.claude/projects/p/abc-1.jsonl", "abc-1"));
    try std.testing.expect(transcriptStale("/h/.claude/projects/p/abc-1.jsonl", "abc-2"));
    try std.testing.expect(!transcriptStale("/h/.claude/projects/p/abc-1.jsonl", ""));
}

test "session search retries every 2 s in the first minute, every 10 s to 5 min, then every 60 s" {
    try std.testing.expectEqual(@as(i64, 2), findRetryDelay(0));
    try std.testing.expectEqual(@as(i64, 2), findRetryDelay(59));
    try std.testing.expectEqual(@as(i64, 10), findRetryDelay(60));
    try std.testing.expectEqual(@as(i64, 10), findRetryDelay(299));
    try std.testing.expectEqual(@as(i64, 60), findRetryDelay(300));
    try std.testing.expectEqual(@as(i64, 60), findRetryDelay(3600));
}

test "a folder change starts the full search before it is due" {
    try std.testing.expect(searchWanted(true, 5, 5, false));
    try std.testing.expect(searchWanted(false, 6, 5, false));
    try std.testing.expect(!searchWanted(false, 5, 5, false));
    // A change right after a search that found nothing waits for the next due search or the 5 s gap.
    try std.testing.expect(!searchWanted(false, 6, 5, true));
    try std.testing.expect(searchWanted(true, 6, 5, true));
}

test "sub-agent folder is listed again only on a change or while sub-agents run" {
    try std.testing.expect(!subAgentsStale(0, 100, 100));
    try std.testing.expect(subAgentsStale(0, 100, 101));
    try std.testing.expect(subAgentsStale(2, 100, 100));
    try std.testing.expect(subAgentsStale(0, -1, 0));
}

test "an unchanged session file is skipped only when it was written before the second it was read" {
    try std.testing.expect(fileUnchanged(100, 50, 100, 50, 105));
    try std.testing.expect(!fileUnchanged(100, 50, 100, 51, 105));
    try std.testing.expect(!fileUnchanged(100, 50, 101, 50, 105));
    try std.testing.expect(!fileUnchanged(100, 50, 100, 50, 100));
}

test "session search backs off to 5 s after the first minute only while nothing changed" {
    try std.testing.expectEqual(@as(i64, 2), pollDelay(10, true));
    try std.testing.expectEqual(@as(i64, 2), pollDelay(120, false));
    try std.testing.expectEqual(@as(i64, 5), pollDelay(60, true));
}

test "a Kiro session folder changes the signature only when it is newer than the attach" {
    try std.testing.expectEqual(kiroSessionSig(100, 1000), kiroSessionSig(200, 1000));
    try std.testing.expect(kiroSessionSig(1000, 1000) != kiroSessionSig(1001, 1000));
    try std.testing.expect(kiroSessionSig(996, 1000) != kiroSessionSig(995, 1000));
}

test "a transcript job is skipped only for an unchanged file and an agent that is not working" {
    try std.testing.expect(skipTail(true, false));
    try std.testing.expect(!skipTail(true, true));
    try std.testing.expect(!skipTail(false, false));
}

test "a hidden agent is read while it works or waits, and when it stops" {
    const e = std.testing.expect;
    try e(wantScreen(true, 1, true, false) and wantScreen(true, 2, false, false) and !wantScreen(true, 1, false, false));
    try e(wantScreen(false, 2, true, false) and !wantScreen(false, 1, true, false));
    try e(wantScreen(false, 1, true, true));
    try e(!wantScreen(false, 2, false, false) and wantScreen(false, 10, false, false));
}
