//! The one place that changes first responder. Every model change that should leave the user
//! typing (select, close, rename end, drag end, window activate) ends with a call here (B1).
const u = @import("../app/objc_util.zig");
const objc = u.objc;

pub fn surface(view: objc.Object) void {
    const win = view.getProperty(u.Id, "window");
    if (win == null) return;
    _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{view.value});
}

/// `focus_sidebar`: the sidebar takes the keyboard until `focus_pane` or a click in a terminal.
pub fn sidebar(view: objc.Object) void {
    const win = view.getProperty(u.Id, "window");
    if (win == null) return;
    _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{view.value});
}

/// A rename field takes focus while it is edited. It gives it back through `surface`.
pub fn editor(field: objc.Object) void {
    const win = field.getProperty(u.Id, "window");
    if (win == null) return;
    _ = u.obj(win).msgSend(bool, "makeFirstResponder:", .{field.value});
}
