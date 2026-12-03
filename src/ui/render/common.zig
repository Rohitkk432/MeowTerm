//! What the renderers share: fonts, an attributed string builder, and a read-only text view in a scroll view
//! (Kore `RendererKit.swift`). The renderers add their view to a file pane with `fileview.addContent`.
const std = @import("std");
const u = @import("../../app/objc_util.zig");
const objc = u.objc;
const look = @import("../look.zig");
const draw = @import("../draw.zig");
const theme = @import("../theme.zig");
const window = @import("../window.zig");
const runtime = @import("../../ghostty/runtime.zig");

pub fn pal() theme.Palette {
    return window.palette;
}

pub fn z(v: f64) f64 {
    return look.z(v);
}

pub fn key(name: [:0]const u8) u.Id {
    return u.str(name).value;
}

pub fn sysFont(size: f64, bold: bool, italic: bool) objc.Object {
    const f = u.cls("NSFont");
    const base = if (bold) f.msgSend(objc.Object, "boldSystemFontOfSize:", .{size}) else f.msgSend(objc.Object, "systemFontOfSize:", .{size});
    if (!italic) return base;
    const fm = u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{});
    return fm.msgSend(objc.Object, "convertFont:toHaveTrait:", .{ base.value, @as(u64, 1) });
}

/// Kore `KoreSettings.codeFont(size:bold:)`: the `font-family` setting (the Code font card), Menlo when unset or gone,
/// the system monospaced font when Menlo is gone too. The editor, the renderers and the terminal share the one family.
pub fn monoFont(size: f64, bold: bool) objc.Object {
    // The last font asked for is kept: a drawn view asks for it for every run of every row.
    const fam: []const u8 = runtime.settings.font_family orelse "";
    if (mono_cache.font) |f| {
        if (mono_cache.size == size and mono_cache.bold == bold and std.mem.eql(u8, fam, mono_cache.family[0..mono_cache.family_len])) return f;
    }
    const made = makeMonoFont(size, bold);
    if (fam.len <= mono_cache.family.len) {
        _ = made.msgSend(objc.Object, "retain", .{});
        mono_cache.font = made;
        mono_cache.size = size;
        mono_cache.bold = bold;
        @memcpy(mono_cache.family[0..fam.len], fam);
        mono_cache.family_len = fam.len;
    }
    return made;
}

var mono_cache: struct { font: ?objc.Object = null, size: f64 = 0, bold: bool = false, family: [128]u8 = undefined, family_len: usize = 0 } = .{};

fn makeMonoFont(size: f64, bold: bool) objc.Object {
    const nsfont = u.cls("NSFont");
    var base: u.Id = null;
    if (runtime.settings.font_family) |fam| {
        const fm = u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{});
        // weight 5 is the regular face of a family.
        base = fm.msgSend(u.Id, "fontWithFamily:traits:weight:size:", .{ u.strn(fam).value, @as(u64, 0), @as(i64, 5), size });
        if (base == null) base = nsfont.msgSend(u.Id, "fontWithName:size:", .{ u.strn(fam).value, size });
    }
    if (base == null) base = nsfont.msgSend(u.Id, "fontWithName:size:", .{ u.str("Menlo").value, size });
    if (base == null) return nsfont.msgSend(objc.Object, "monospacedSystemFontOfSize:weight:", .{ size, @as(f64, if (bold) 0.4 else 0) });
    if (!bold) return u.obj(base);
    const fm = u.cls("NSFontManager").msgSend(objc.Object, "sharedFontManager", .{});
    // NSBoldFontMask = 2.
    return fm.msgSend(objc.Object, "convertFont:toHaveTrait:", .{ base, @as(u64, 2) });
}

pub const Style = struct {
    font: objc.Object,
    color: theme.Color,
    bg: ?theme.Color = null,
    bg_alpha: f64 = 1,
    link: ?[]const u8 = null,
    strike: bool = false,
    /// Spacing after the paragraph, and the left indents of its first line and the rest.
    after: f64 = 0,
    first_indent: f64 = 0,
    head_indent: f64 = 0,
    centered: bool = false,
    /// A left tab stop at this offset (a notebook cell's label sits left of its code); 0 for none.
    tab: f64 = 0,
    /// Spacing before the paragraph, and the right indent (negative: from the trailing margin).
    before: f64 = 0,
    tail: f64 = 0,
    /// A code block's line: the offset from the container's left edge where its well starts. The view draws the
    /// well (`markdown.zig` `drawWells`); `well_id` tells two blocks that follow each other apart.
    well: ?f64 = null,
    well_id: i64 = 0,
    /// A Markdown code block's lines: the view shows Copy under the well on hover (Kore `MarkdownCodeBlock`).
    well_copy: bool = false,
    /// Extra space between the lines of a paragraph (`ChatStyle.leading`).
    line_spacing: f64 = 0,
    /// A table row's tab stops (one per column, centred for the header) and the table's id; the view draws the grid
    /// (`markdown.zig` `drawTables`).
    tab_stops: []const f64 = &.{},
    tab_center: bool = false,
    table_id: i64 = 0,
    /// How many block quotes the text sits in; the view draws their boxes (`markdown.zig` `drawQuotes`).
    quote: u8 = 0,
    /// The page's own left indent, which the quote boxes start from (`quote_left_key`).
    quote_base: f64 = 0,
};

/// Attributes on a code block's characters: its id and where its well starts.
pub const well_key = "MTWell";
pub const well_left_key = "MTWellLeft";
pub const well_copy_key = "MTWellCopy";
pub const table_key = "MTTable";
pub const quote_key = "MTQuote";
pub const quote_left_key = "MTQuoteLeft";

/// Appends `text` to the mutable attributed string `ms` in `s`.
pub fn append(ms: objc.Object, text: []const u8, s: Style) void {
    const d = u.cls("NSMutableDictionary").msgSend(objc.Object, "dictionary", .{});
    d.msgSend(void, "setObject:forKey:", .{ s.font.value, key("NSFont") });
    d.msgSend(void, "setObject:forKey:", .{ draw.col(s.color, 1).value, key("NSColor") });
    if (s.bg) |b| d.msgSend(void, "setObject:forKey:", .{ draw.col(b, s.bg_alpha).value, key("NSBackgroundColor") });
    if (s.strike) d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithInt:", .{@as(i32, 1)}).value, key("NSStrikethrough") });
    if (s.link) |l| if (l.len > 0) {
        // A web or mail address goes to the system; anything else is a path in the file's folder, which the
        // view's link handler opens in a preview tab (Kore `MarkdownFileView.open`).
        const absolute = std.mem.indexOf(u8, l, "://") != null or std.mem.startsWith(u8, l, "mailto:");
        const url = if (absolute) u.cls("NSURL").msgSend(u.Id, "URLWithString:", .{u.strn(l).value}) else u.strn(l).value;
        if (url != null) {
            d.msgSend(void, "setObject:forKey:", .{ url, key("NSLink") });
            d.msgSend(void, "setObject:forKey:", .{ draw.col(pal().accent, 1).value, key("NSColor") });
        }
    };
    if (s.well) |left| {
        d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithDouble:", .{left}).value, key(well_left_key) });
        d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithLongLong:", .{s.well_id}).value, key(well_key) });
        if (s.well_copy) d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithInt:", .{@as(i32, 1)}).value, key(well_copy_key) });
    }
    if (s.table_id != 0) d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithLongLong:", .{s.table_id}).value, key(table_key) });
    if (s.quote != 0) d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithInt:", .{@as(i32, s.quote)}).value, key(quote_key) });
    if (s.quote != 0) d.msgSend(void, "setObject:forKey:", .{ u.cls("NSNumber").msgSend(objc.Object, "numberWithDouble:", .{s.quote_base}).value, key(quote_left_key) });
    if (s.after != 0 or s.tab_stops.len != 0 or s.first_indent != 0 or s.head_indent != 0 or s.centered or s.tab != 0 or s.before != 0 or s.tail != 0 or s.line_spacing != 0) {
        const ps = u.cls("NSMutableParagraphStyle").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
        ps.msgSend(void, "setParagraphSpacing:", .{s.after});
        ps.msgSend(void, "setParagraphSpacingBefore:", .{s.before});
        if (s.line_spacing != 0) ps.msgSend(void, "setLineSpacing:", .{s.line_spacing});
        if (s.tail != 0) ps.msgSend(void, "setTailIndent:", .{s.tail});
        ps.msgSend(void, "setFirstLineHeadIndent:", .{s.first_indent});
        ps.msgSend(void, "setHeadIndent:", .{s.head_indent});
        if (s.centered) ps.msgSend(void, "setAlignment:", .{@as(i64, 2)});
        if (s.tab != 0) {
            const stop = u.cls("NSTextTab").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithTextAlignment:location:options:", .{ @as(i64, 0), s.tab, u.cls("NSDictionary").msgSend(objc.Object, "dictionary", .{}).value });
            ps.msgSend(void, "setTabStops:", .{u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{stop.value}).value});
        }
        if (s.tab_stops.len != 0) {
            const stops = u.cls("NSMutableArray").msgSend(objc.Object, "array", .{});
            for (s.tab_stops) |x| {
                const stop = u.cls("NSTextTab").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithTextAlignment:location:options:", .{ @as(i64, if (s.tab_center) 2 else 0), x, u.cls("NSDictionary").msgSend(objc.Object, "dictionary", .{}).value });
                stops.msgSend(void, "addObject:", .{stop.value});
            }
            ps.msgSend(void, "setTabStops:", .{stops.value});
        }
        d.msgSend(void, "setObject:forKey:", .{ ps.value, key("NSParagraphStyle") });
    }
    const piece = u.cls("NSAttributedString").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithString:attributes:", .{ u.strn(text).value, d.value });
    ms.msgSend(void, "appendAttributedString:", .{piece.value});
}

pub fn newString() objc.Object {
    return u.cls("NSMutableAttributedString").msgSend(objc.Object, "new", .{}).msgSend(objc.Object, "autorelease", .{});
}

/// A read-only, selectable text view in a scroll view, showing `ms` on the window's ground. The text wraps.
pub fn textView(ms: objc.Object, inset: f64) objc.Object {
    const p = pal();
    const scroll = u.cls("NSTextView").msgSend(objc.Object, "scrollableTextView", .{});
    const tv = scroll.getProperty(objc.Object, "documentView");
    scroll.msgSend(void, "setHasVerticalScroller:", .{true});
    scroll.msgSend(void, "setAutohidesScrollers:", .{true});
    scroll.msgSend(void, "setDrawsBackground:", .{true});
    scroll.msgSend(void, "setBackgroundColor:", .{draw.col(p.background, 1).value});
    // The layout manager is asked for first: it keeps the view on TextKit 1, which the picture and diagram cells need.
    _ = tv.getProperty(objc.Object, "layoutManager");
    tv.msgSend(void, "setEditable:", .{false});
    tv.msgSend(void, "setSelectable:", .{true});
    tv.msgSend(void, "setRichText:", .{true});
    tv.msgSend(void, "setDrawsBackground:", .{true});
    tv.msgSend(void, "setBackgroundColor:", .{draw.col(p.background, 1).value});
    tv.msgSend(void, "setTextContainerInset:", .{u.Size{ .w = inset, .h = inset }});
    tv.getProperty(objc.Object, "textStorage").msgSend(void, "setAttributedString:", .{ms.value});
    return scroll;
}
