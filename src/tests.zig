test {
    _ = @import("model/semver.zig");
    _ = @import("model/tableintern.zig");
    _ = @import("app/perms.zig");
    _ = @import("model/updsig.zig");
    _ = @import("model/update.zig");
    _ = @import("model/download.zig");
    _ = @import("model/quitconfirm.zig");
    _ = @import("model/statusrow.zig");
    _ = @import("ui/render/kept.zig");
    _ = @import("ui/theme.zig");
    _ = @import("ui/keys.zig");
    _ = @import("ui/geometry.zig");
    _ = @import("model/workspace.zig");
    _ = @import("model/persist.zig");
    _ = @import("app/config.zig");
    _ = @import("app/paths.zig");
    _ = @import("app/alert_policy.zig");
    _ = @import("app/notify_id.zig");
    _ = @import("app/crashlog.zig");
    _ = @import("app/log.zig");
    _ = @import("app/confwatch.zig");
    _ = @import("app/logos.zig");
    _ = @import("model/themelist.zig");
    _ = @import("model/builtin_theme.zig");
    _ = @import("model/tabtip.zig");
    _ = @import("model/gitstatus.zig");
    _ = @import("model/snippets.zig");
    _ = @import("app/resources.zig");
    _ = @import("app/sysrate.zig");
    _ = @import("model/panecap.zig");
    _ = @import("model/palette.zig");
    _ = @import("model/inbox.zig");
    _ = @import("ui/look.zig");
    _ = @import("ipc/protocol.zig");
    _ = @import("ipc/ops.zig");
    _ = @import("ipc/events.zig");
    _ = @import("ipc/server.zig");
    _ = @import("ipc/client.zig");
    _ = @import("ipc/sys.zig");
    _ = @import("model/recents.zig");
    _ = @import("model/groupicon.zig");
    _ = @import("model/zoom.zig");
    _ = @import("model/droptext.zig");
    _ = @import("model/settings.zig");
    _ = @import("model/history.zig");
    _ = @import("agent/session_files.zig");
    _ = @import("agent/control.zig");
    _ = @import("agent/state.zig");
    _ = @import("agent/listing.zig");
    _ = @import("agent/meter.zig");
    _ = @import("agent/auth.zig");
    _ = @import("model/trust.zig");
    _ = @import("model/customtheme.zig");
    _ = @import("ui/customicon.zig");
    _ = @import("agent/chattext.zig");
    _ = @import("agent/bar_layout.zig");
    _ = @import("agent/launch_layout.zig");
    _ = @import("agent/usage.zig");
    _ = @import("agent/procinfo.zig");
    _ = @import("agent/fsutil.zig");
    _ = @import("agent/restore_match.zig");
    _ = @import("agent/subagents.zig");
    _ = @import("agent/tailrules.zig");
    _ = @import("ui/overlay_layout.zig");
    _ = @import("ui/rowanim.zig");
    _ = @import("ui/a11y_text.zig");
    _ = @import("ui/history_layout.zig");
    _ = @import("testing/testcmd.zig");
    // Phase 6
    _ = @import("model/panes.zig");
    _ = @import("model/syntax.zig");
    _ = @import("model/textfile.zig");
    _ = @import("model/filetree.zig");
    _ = @import("model/fileindex.zig");
    _ = @import("model/gitignore.zig");
    _ = @import("model/fold.zig");
    _ = @import("model/csv.zig");
    _ = @import("model/renderkind.zig");
    _ = @import("model/hexview.zig");
    _ = @import("model/jsonindex.zig");
    _ = @import("model/notebook.zig");
    _ = @import("model/mdrender.zig");
    _ = @import("model/occurrence.zig");
    _ = @import("model/linechanges.zig");
    _ = @import("model/boardlayout.zig");
    _ = @import("model/boardhist.zig");
    _ = @import("model/editbuf.zig");
    _ = @import("ui/strip_layout.zig");
    // Fix round B
    _ = @import("model/regex.zig");
    _ = @import("model/findmodel.zig");
    _ = @import("model/diff.zig");
    // Fix round K
    _ = @import("model/crumbs.zig");
    _ = @import("model/codewell.zig");
    _ = @import("model/mdmetrics.zig");
    _ = @import("model/mdlayout.zig");
    _ = @import("model/viewerframe.zig");
}

// The history panel's view class once had no `mt_ptr` instance variable: every read of its state returned
// null, so the panel drew nothing and ignored clicks. UI files cannot run in unit tests; check the source.
test "history view class declares the mt_ptr instance variable" {
    const src = @embedFile("ui/historyui.zig");
    try @import("std").testing.expect(@import("std").mem.indexOf(u8, src, "\"MTHistoryView\", \"mt_ptr\"") != null);
}
