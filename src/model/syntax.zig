//! Syntax colouring for the file editor (R5), after Kore's `Syntax.swift` code scanner: one scanner,
//! configured per language by keywords, comment and quote styles. It works line by line, so the
//! editor colours only what is on screen: each line starts from the state the line before ended in.
//! Offsets are bytes of the line; the UI converts them to UTF-16 (`utf16Len`). Pure Zig.
//! Markdown and markup (HTML, XML) have their own line scanners below (Kore `Syntax.swift`'s two extra scanners).
//! A markup tag that runs over several lines keeps its colours on every line (the `tag` state).
const std = @import("std");

pub const Kind = enum(u8) { keyword, string, number, comment, type, function, property, attribute, constant, punctuation, link };

pub const Token = struct { start: usize, end: usize, kind: Kind };

/// What a line starts in: nothing, a block comment, or a string that continues from the line before.
pub const State = union(enum) {
    normal,
    block_comment,
    /// Inside a Markdown code fence.
    fence,
    /// Inside a markup tag that began on an earlier line: its attributes and its `>` still to come.
    tag,
    string: struct { quote: u8, triple: bool },

    pub fn eql(a: State, b: State) bool {
        return std.meta.eql(a, b);
    }
};

pub const Language = struct {
    id: []const u8,
    name: []const u8,
    plain: bool = false,
    line: []const []const u8 = &.{},
    block: ?[2][]const u8 = null,
    keywords: []const u8 = "",
    constants: []const u8 = "",
    quotes: []const u8 = "\"'",
    multiline: []const u8 = "",
    triple: bool = false,
    case_insensitive: bool = false,
    hash: bool = false,
    at: bool = false,
    dollar: bool = false,
    keys: bool = false,
    /// Scanned by `scanMarkdown` or `scanMarkup` instead of the code scanner.
    markdown: bool = false,
    markup: bool = false,

    /// The line comment ⌘/ toggles, if the language has one.
    pub fn commentPrefix(self: Language) ?[]const u8 {
        return if (self.line.len > 0) self.line[0] else null;
    }
};

const c_keywords = "auto break case char const continue default do double else enum extern float for goto if inline int long register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while bool";
const js_keywords = "break case catch class const continue debugger default delete do else export extends finally for function if import in instanceof let new return super switch this throw try typeof var void while with yield async await of static get set from as";

pub const plain_text = Language{ .id = "plaintext", .name = "Plain Text", .plain = true };

pub const languages = [_]Language{
    plain_text,
    .{ .id = "swift", .name = "Swift", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = "associatedtype class deinit enum extension fileprivate func import init inout internal let open operator private precedencegroup protocol public rethrows static struct subscript typealias var break case catch continue default defer do else fallthrough for guard if in repeat return throw switch where while as is try await async throws actor some any nonisolated isolated mutating nonmutating override final lazy weak unowned convenience required indirect consuming borrowing get set willSet didSet self Self super macro package", .constants = "true false nil", .quotes = "\"", .triple = true, .hash = true, .at = true },
    .{ .id = "javascript", .name = "JavaScript", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = js_keywords, .constants = "true false null undefined NaN Infinity", .quotes = "\"'`", .multiline = "`", .at = true },
    .{ .id = "typescript", .name = "TypeScript", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = js_keywords ++ " interface type enum implements namespace declare readonly private protected public abstract keyof infer is satisfies", .constants = "true false null undefined NaN Infinity", .quotes = "\"'`", .multiline = "`", .at = true },
    .{ .id = "python", .name = "Python", .line = &.{"#"}, .keywords = "and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case self cls", .constants = "True False None", .triple = true, .at = true },
    .{ .id = "go", .name = "Go", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var", .constants = "true false nil iota", .quotes = "\"'`", .multiline = "`" },
    .{ .id = "rust", .name = "Rust", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = "as async await break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait type unsafe use where while", .constants = "true false", .quotes = "\"", .hash = true },
    .{ .id = "zig", .name = "Zig", .line = &.{"//"}, .keywords = "addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime const continue defer else enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or orelse packed pub resume return struct suspend switch test threadlocal try union unreachable usingnamespace var volatile while", .constants = "true false null undefined", .quotes = "\"'", .at = true },
    .{ .id = "c", .name = "C", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = c_keywords, .constants = "true false NULL", .hash = true },
    .{ .id = "cpp", .name = "C++", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = c_keywords ++ " class namespace template typename public private protected virtual override new delete this using try catch throw constexpr noexcept operator friend explicit mutable static_cast dynamic_cast reinterpret_cast const_cast final auto", .constants = "true false NULL nullptr", .hash = true },
    .{ .id = "java", .name = "Java", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = "abstract assert boolean break byte case catch char class const continue default do double else enum extends final finally float for goto if implements import instanceof int interface long native new package private protected public return short static strictfp super switch synchronized this throw throws transient try void volatile while var record yield sealed permits", .constants = "true false null", .triple = true, .at = true },
    .{ .id = "ruby", .name = "Ruby", .line = &.{"#"}, .keywords = "alias and begin break case class def defined? do else elsif end ensure for if in module next not or redo rescue retry return self super then undef unless until when while yield require require_relative attr_accessor attr_reader attr_writer private protected public", .constants = "true false nil", .at = true },
    .{ .id = "shellscript", .name = "Shell", .line = &.{"#"}, .keywords = "if then else elif fi case esac for while until do done in function return local export readonly declare set unset shift exit source alias echo cd printf test eval exec trap", .constants = "true false", .quotes = "\"'", .multiline = "\"'", .dollar = true },
    .{ .id = "sql", .name = "SQL", .line = &.{"--"}, .block = .{ "/*", "*/" }, .keywords = "select from where insert into values update set delete create table drop alter index view join left right inner outer full cross on group by order having limit offset as and or not null is in like between distinct union all primary key foreign references default exists case when then else end begin commit rollback with returning asc desc", .constants = "true false NULL", .case_insensitive = true },
    .{ .id = "json", .name = "JSON", .line = &.{"//"}, .block = .{ "/*", "*/" }, .constants = "true false null", .quotes = "\"", .keys = true },
    .{ .id = "yaml", .name = "YAML", .line = &.{"#"}, .constants = "true false null yes no on off True False Null", .keys = true },
    .{ .id = "toml", .name = "TOML", .line = &.{"#"}, .constants = "true false", .triple = true, .keys = true },
    .{ .id = "css", .name = "CSS", .line = &.{"//"}, .block = .{ "/*", "*/" }, .keywords = "important", .at = true, .keys = true },
    .{ .id = "makefile", .name = "Makefile", .line = &.{"#"}, .keywords = "ifeq ifneq ifdef ifndef else endif include define endef export override", .dollar = true },
    .{ .id = "ini", .name = "Properties", .line = &.{ "#", ";" }, .keys = true },
    .{ .id = "markdown", .name = "Markdown", .markdown = true },
    .{ .id = "html", .name = "HTML", .block = .{ "<!--", "-->" }, .markup = true },
    .{ .id = "xml", .name = "XML", .block = .{ "<!--", "-->" }, .markup = true },
};

const by_extension = [_]struct { id: []const u8, exts: []const u8 }{
    .{ .id = "swift", .exts = "swift" },
    .{ .id = "javascript", .exts = "js mjs cjs jsx" },
    .{ .id = "typescript", .exts = "ts mts cts tsx" },
    .{ .id = "python", .exts = "py pyi pyw" },
    .{ .id = "go", .exts = "go" },
    .{ .id = "rust", .exts = "rs" },
    .{ .id = "zig", .exts = "zig zon" },
    .{ .id = "c", .exts = "c h" },
    .{ .id = "cpp", .exts = "cc cpp cxx hpp hh hxx mm m" },
    .{ .id = "java", .exts = "java kt kts" },
    .{ .id = "ruby", .exts = "rb rake gemspec" },
    .{ .id = "shellscript", .exts = "sh bash zsh fish command" },
    .{ .id = "sql", .exts = "sql" },
    .{ .id = "json", .exts = "json jsonc json5 jsonl code-workspace" },
    .{ .id = "yaml", .exts = "yml yaml" },
    .{ .id = "toml", .exts = "toml" },
    .{ .id = "css", .exts = "css scss sass less" },
    .{ .id = "makefile", .exts = "mk" },
    .{ .id = "ini", .exts = "ini cfg conf properties env" },
    .{ .id = "markdown", .exts = "md markdown mdx" },
    .{ .id = "html", .exts = "html htm xhtml vue svelte" },
    .{ .id = "xml", .exts = "xml svg plist xsd xib storyboard" },
};

const by_name = [_]struct { name: []const u8, id: []const u8 }{
    .{ .name = "Makefile", .id = "makefile" },
    .{ .name = "makefile", .id = "makefile" },
    .{ .name = "GNUmakefile", .id = "makefile" },
    .{ .name = "Gemfile", .id = "ruby" },
    .{ .name = "Rakefile", .id = "ruby" },
    .{ .name = "Podfile", .id = "ruby" },
    .{ .name = ".zshrc", .id = "shellscript" },
    .{ .name = ".bashrc", .id = "shellscript" },
    .{ .name = ".bash_profile", .id = "shellscript" },
    .{ .name = ".zprofile", .id = "shellscript" },
    .{ .name = ".profile", .id = "shellscript" },
    .{ .name = ".gitignore", .id = "ini" },
    .{ .name = ".gitattributes", .id = "ini" },
    .{ .name = ".editorconfig", .id = "ini" },
    .{ .name = ".npmrc", .id = "ini" },
    .{ .name = ".env", .id = "ini" },
    .{ .name = "Package.resolved", .id = "json" },
};

fn byId(id: []const u8) Language {
    for (languages) |l| if (std.mem.eql(u8, l.id, id)) return l;
    return plain_text;
}

/// The language for a file name; plain text when unknown.
pub fn languageOf(name: []const u8) Language {
    for (by_name) |n| if (std.mem.eql(u8, n.name, name)) return byId(n.id);
    if (std.mem.startsWith(u8, name, ".env")) return byId("ini");
    const ext = std.fs.path.extension(name);
    if (ext.len < 2) return plain_text;
    var lower: [16]u8 = undefined;
    if (ext.len - 1 > lower.len) return plain_text;
    const e = std.ascii.lowerString(&lower, ext[1..]);
    for (by_extension) |row| {
        var it = std.mem.tokenizeScalar(u8, row.exts, ' ');
        while (it.next()) |x| if (std.mem.eql(u8, x, e)) return byId(row.id);
    }
    return plain_text;
}

// Scanning

fn isDigit(c: u8) bool {
    return c >= '0' and c <= '9';
}

fn isHex(c: u8) bool {
    return isDigit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F');
}

fn isIdentStart(l: *const Language, c: u8) bool {
    return std.ascii.isAlphabetic(c) or c == '_' or c > 0x7f or (c == '$' and !l.dollar and (std.mem.eql(u8, l.id, "javascript") or std.mem.eql(u8, l.id, "typescript")));
}

fn isIdent(l: *const Language, c: u8) bool {
    return isIdentStart(l, c) or isDigit(c) or (l.keys and c == '-' and (std.mem.eql(u8, l.id, "css") or std.mem.eql(u8, l.id, "yaml"))) or (c == '?' and std.mem.eql(u8, l.id, "ruby"));
}

fn identEnd(l: *const Language, s: []const u8, from: usize) usize {
    var e = from;
    while (e < s.len and isIdent(l, s[e])) e += 1;
    return e;
}

fn inWords(words: []const u8, word: []const u8, fold: bool) bool {
    var it = std.mem.tokenizeScalar(u8, words, ' ');
    while (it.next()) |w| {
        if (fold) {
            if (std.ascii.eqlIgnoreCase(w, word)) return true;
        } else if (std.mem.eql(u8, w, word)) return true;
    }
    return false;
}

fn nextNonBlank(s: []const u8, from: usize) ?usize {
    var j = from;
    while (j < s.len and (s[j] == ' ' or s[j] == '\t')) j += 1;
    return if (j < s.len) j else null;
}

fn isKey(l: *const Language, s: []const u8, end: usize) bool {
    const i = nextNonBlank(s, end) orelse return false;
    if (s[i] == ':') return !(i + 1 < s.len and s[i + 1] == ':');
    return std.mem.eql(u8, l.id, "toml") and s[i] == '=' and !(i + 1 < s.len and s[i + 1] == '=');
}

fn closeString(s: []const u8, from: usize, quote: u8, triple: bool) struct { end: usize, closed: bool } {
    var i = from;
    while (i < s.len) {
        if (s[i] == '\\') {
            i += 2;
            continue;
        }
        if (s[i] == quote) {
            if (!triple) return .{ .end = i + 1, .closed = true };
            if (i + 2 < s.len and s[i + 1] == quote and s[i + 2] == quote) return .{ .end = i + 3, .closed = true };
        }
        i += 1;
    }
    return .{ .end = s.len, .closed = false };
}

fn wordKind(l: *const Language, s: []const u8, a: usize, b: usize) ?Kind {
    const word = s[a..b];
    if (l.keys and isKey(l, s, b)) return .property;
    if (inWords(l.keywords, word, l.case_insensitive)) {
        return if (a > 0 and s[a - 1] == '.' and !(a > 1 and s[a - 2] == '.')) .property else .keyword;
    }
    if (inWords(l.constants, word, false)) return .constant;
    if (nextNonBlank(s, b)) |i| if (s[i] == '(') return .function;
    if (a > 0 and s[a - 1] == '.') return .property;
    if (s[a] >= 'A' and s[a] <= 'Z') {
        var caps = b - a > 1;
        for (word) |ch| {
            if (!((ch >= 'A' and ch <= 'Z') or ch == '_' or isDigit(ch))) caps = false;
        }
        return if (caps) .constant else .type;
    }
    return null;
}

fn startsAt(s: []const u8, p: []const u8, i: usize) bool {
    return std.mem.startsWith(u8, s[i..], p);
}

/// Scans one line (without its newline). Tokens are appended; the state the line ends in is returned.
pub fn scan(gpa: std.mem.Allocator, l: *const Language, s: []const u8, start: State, out: *std.ArrayList(Token)) !State {
    if (l.plain) return start;
    if (l.markdown) return scanMarkdown(gpa, s, start, out);
    if (l.markup) return scanMarkup(gpa, l, s, start, out);
    const n = s.len;
    var i: usize = 0;
    switch (start) {
        .block_comment => {
            const close = l.block.?[1];
            if (std.mem.indexOf(u8, s, close)) |e| {
                try out.append(gpa, .{ .start = 0, .end = e + close.len, .kind = .comment });
                i = e + close.len;
            } else {
                if (n > 0) try out.append(gpa, .{ .start = 0, .end = n, .kind = .comment });
                return .block_comment;
            }
        },
        .string => |st| {
            const r = closeString(s, 0, st.quote, st.triple);
            if (r.end > 0) try out.append(gpa, .{ .start = 0, .end = r.end, .kind = .string });
            if (!r.closed) return start;
            i = r.end;
        },
        .normal => {},
        .fence, .tag => {},
    }
    var line_start = true;
    while (i < n) {
        const c = s[i];
        if (c == ' ' or c == '\t') {
            i += 1;
            continue;
        }
        const first = line_start;
        line_start = false;
        var is_comment = false;
        for (l.line) |p| {
            if (!startsAt(s, p, i)) continue;
            // A `#` comment starts a word, so `$#` and `a#b` are not comments.
            if (std.mem.eql(u8, p, "#") and !(i == 0 or s[i - 1] == ' ' or s[i - 1] == '\t')) continue;
            is_comment = true;
            break;
        }
        if (is_comment) {
            try out.append(gpa, .{ .start = i, .end = n, .kind = .comment });
            return .normal;
        }
        if (l.block) |b| if (startsAt(s, b[0], i)) {
            if (std.mem.indexOfPos(u8, s, i + b[0].len, b[1])) |e| {
                try out.append(gpa, .{ .start = i, .end = e + b[1].len, .kind = .comment });
                i = e + b[1].len;
                continue;
            }
            try out.append(gpa, .{ .start = i, .end = n, .kind = .comment });
            return .block_comment;
        };
        if (l.hash and c == '#' and first) {
            const e = identEnd(l, s, i + 1);
            try out.append(gpa, .{ .start = i, .end = e, .kind = .keyword });
            i = @max(e, i + 1);
            continue;
        }
        if (std.mem.indexOfScalar(u8, l.quotes, c) != null) {
            const triple = l.triple and i + 2 < n and s[i + 1] == c and s[i + 2] == c;
            const r = closeString(s, i + (if (triple) @as(usize, 3) else 1), c, triple);
            try out.append(gpa, .{ .start = i, .end = r.end, .kind = if (l.keys and isKey(l, s, r.end)) .property else .string });
            if (!r.closed and (triple or std.mem.indexOfScalar(u8, l.multiline, c) != null)) return .{ .string = .{ .quote = c, .triple = triple } };
            i = r.end;
            continue;
        }
        if (isDigit(c) or (c == '.' and i + 1 < n and isDigit(s[i + 1]) and (i == 0 or !isIdent(l, s[i - 1])))) {
            var e = i + 1;
            while (e < n and (isIdent(l, s[e]) or (s[e] == '.' and e + 1 < n and isDigit(s[e + 1])))) e += 1;
            try out.append(gpa, .{ .start = i, .end = e, .kind = .number });
            i = e;
            continue;
        }
        if (l.at and c == '@' and i + 1 < n and isIdentStart(l, s[i + 1])) {
            const e = identEnd(l, s, i + 1);
            try out.append(gpa, .{ .start = i, .end = e, .kind = .attribute });
            i = e;
            continue;
        }
        if (l.dollar and c == '$' and i + 1 < n) {
            var e = i + 1;
            if (s[e] == '{' or s[e] == '(') {
                const close: u8 = if (s[e] == '{') '}' else ')';
                while (e < n and s[e] != close) e += 1;
                e = @min(e + 1, n);
            } else e = if (isIdentStart(l, s[e])) identEnd(l, s, e) else e + 1;
            try out.append(gpa, .{ .start = i, .end = e, .kind = .property });
            i = e;
            continue;
        }
        if (l.keys and c == '#' and i + 1 < n and isHex(s[i + 1])) {
            const e = identEnd(l, s, i + 1);
            try out.append(gpa, .{ .start = i, .end = e, .kind = .number });
            i = e;
            continue;
        }
        if (isIdentStart(l, c)) {
            const e = identEnd(l, s, i);
            if (wordKind(l, s, i, e)) |k| try out.append(gpa, .{ .start = i, .end = e, .kind = k });
            i = e;
            continue;
        }
        if (std.mem.indexOfScalar(u8, "()[]{},.:;", c) != null) try out.append(gpa, .{ .start = i, .end = i + 1, .kind = .punctuation });
        i += 1;
    }
    return .normal;
}

fn isFence(line: []const u8) bool {
    const t = std.mem.trimStart(u8, line, " ");
    return std.mem.startsWith(u8, t, "```") or std.mem.startsWith(u8, t, "~~~");
}

/// Markdown, a line at a time: headings, quotes, list marks, rules, fenced code, and inside a line code spans,
/// emphasis and links.
fn scanMarkdown(gpa: std.mem.Allocator, s: []const u8, start: State, out: *std.ArrayList(Token)) !State {
    if (start == .fence) {
        if (s.len > 0) try out.append(gpa, .{ .start = 0, .end = s.len, .kind = .string });
        return if (isFence(s)) .normal else .fence;
    }
    if (isFence(s)) {
        try out.append(gpa, .{ .start = 0, .end = s.len, .kind = .string });
        return .fence;
    }
    const t = std.mem.trimStart(u8, s, " ");
    const ind = s.len - t.len;
    var i: usize = ind;
    if (t.len > 0 and t[0] == '#') {
        var h: usize = 0;
        while (h < t.len and t[h] == '#') h += 1;
        if (h <= 6 and (h == t.len or t[h] == ' ')) {
            try out.append(gpa, .{ .start = ind, .end = s.len, .kind = .keyword });
            return .normal;
        }
    }
    if (t.len >= 3 and (std.mem.allEqual(u8, t, '-') or std.mem.allEqual(u8, t, '*') or std.mem.allEqual(u8, t, '_'))) {
        try out.append(gpa, .{ .start = ind, .end = s.len, .kind = .punctuation });
        return .normal;
    }
    if (t.len > 0 and t[0] == '>') {
        try out.append(gpa, .{ .start = ind, .end = ind + 1, .kind = .punctuation });
        i = ind + 1;
    } else if (t.len > 1 and (t[0] == '-' or t[0] == '*' or t[0] == '+') and t[1] == ' ') {
        try out.append(gpa, .{ .start = ind, .end = ind + 1, .kind = .punctuation });
        i = ind + 1;
    } else {
        var d: usize = 0;
        while (d < t.len and std.ascii.isDigit(t[d])) d += 1;
        if (d > 0 and d + 1 < t.len and (t[d] == '.' or t[d] == ')') and t[d + 1] == ' ') {
            try out.append(gpa, .{ .start = ind, .end = ind + d + 1, .kind = .punctuation });
            i = ind + d + 1;
        }
    }
    while (i < s.len) {
        const c = s[i];
        if (c == '`') {
            const e = std.mem.indexOfScalarPos(u8, s, i + 1, '`') orelse break;
            try out.append(gpa, .{ .start = i, .end = e + 1, .kind = .string });
            i = e + 1;
        } else if ((c == '*' or c == '_') and i + 1 < s.len and s[i + 1] != ' ') {
            const run: usize = if (s[i + 1] == c) 2 else 1;
            const mark = s[i .. i + run];
            if (std.mem.indexOfPos(u8, s, i + run, mark)) |e| {
                if (e > i + run) {
                    try out.append(gpa, .{ .start = i, .end = e + run, .kind = .type });
                    i = e + run;
                    continue;
                }
            }
            i += run;
        } else if (c == '[') {
            const close = std.mem.indexOfScalarPos(u8, s, i + 1, ']') orelse {
                i += 1;
                continue;
            };
            if (close + 1 < s.len and s[close + 1] == '(') {
                if (std.mem.indexOfScalarPos(u8, s, close + 2, ')')) |e| {
                    // Kore draws the whole link in the accent (`Files.swift` `Syntax.link`).
                    try out.append(gpa, .{ .start = i, .end = e + 1, .kind = .link });
                    i = e + 1;
                    continue;
                }
            }
            i = close + 1;
        } else i += 1;
    }
    return .normal;
}

/// HTML and XML, a line at a time: comments, tag names, attribute names and values, entities.
fn scanMarkup(gpa: std.mem.Allocator, l: *const Language, s: []const u8, start: State, out: *std.ArrayList(Token)) !State {
    var i: usize = 0;
    if (start == .block_comment) {
        if (std.mem.indexOf(u8, s, "-->")) |e| {
            try out.append(gpa, .{ .start = 0, .end = e + 3, .kind = .comment });
            i = e + 3;
        } else {
            if (s.len > 0) try out.append(gpa, .{ .start = 0, .end = s.len, .kind = .comment });
            return .block_comment;
        }
    }
    _ = l;
    var in_tag = start == .tag;
    while (i < s.len) {
        const c = s[i];
        if (!in_tag) {
            if (std.mem.startsWith(u8, s[i..], "<!--")) {
                if (std.mem.indexOfPos(u8, s, i + 4, "-->")) |e| {
                    try out.append(gpa, .{ .start = i, .end = e + 3, .kind = .comment });
                    i = e + 3;
                    continue;
                }
                try out.append(gpa, .{ .start = i, .end = s.len, .kind = .comment });
                return .block_comment;
            }
            if (c == '<') {
                var j = i + 1;
                if (j < s.len and (s[j] == '/' or s[j] == '?' or s[j] == '!')) j += 1;
                try out.append(gpa, .{ .start = i, .end = j, .kind = .punctuation });
                const name_start = j;
                while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '-' or s[j] == ':' or s[j] == '_' or s[j] == '.')) j += 1;
                if (j > name_start) try out.append(gpa, .{ .start = name_start, .end = j, .kind = .keyword });
                in_tag = true;
                i = j;
                continue;
            }
            if (c == '&') {
                if (std.mem.indexOfScalarPos(u8, s, i + 1, ';')) |e| if (e - i <= 10) {
                    try out.append(gpa, .{ .start = i, .end = e + 1, .kind = .constant });
                    i = e + 1;
                    continue;
                };
            }
            i += 1;
            continue;
        }
        if (c == '>' or (c == '/' and i + 1 < s.len and s[i + 1] == '>') or (c == '?' and i + 1 < s.len and s[i + 1] == '>')) {
            const e: usize = if (c == '>') i + 1 else i + 2;
            try out.append(gpa, .{ .start = i, .end = e, .kind = .punctuation });
            i = e;
            in_tag = false;
        } else if (c == '"' or c == '\'') {
            const e = std.mem.indexOfScalarPos(u8, s, i + 1, c) orelse s.len - 1;
            try out.append(gpa, .{ .start = i, .end = e + 1, .kind = .string });
            i = e + 1;
        } else if (std.ascii.isAlphabetic(c) or c == '_' or c == ':' or c == '@') {
            var j = i + 1;
            while (j < s.len and (std.ascii.isAlphanumeric(s[j]) or s[j] == '-' or s[j] == ':' or s[j] == '_' or s[j] == '.')) j += 1;
            try out.append(gpa, .{ .start = i, .end = j, .kind = .attribute });
            i = j;
        } else i += 1;
    }
    return if (in_tag) .tag else .normal;
}

/// UTF-16 code units in `bytes` (UTF-8), for the offsets AppKit uses.
pub fn utf16Len(bytes: []const u8) usize {
    var n: usize = 0;
    for (bytes) |b| {
        if (b & 0xC0 == 0x80) continue; // a continuation byte adds nothing
        n += if (b >= 0xF0) 2 else 1; // four byte sequences are a surrogate pair
    }
    return n;
}

// Tests

fn kinds(l: *const Language, line: []const u8, start: State, out: *std.ArrayList(Token)) !State {
    return scan(std.testing.allocator, l, line, start, out);
}

test "language by name and extension" {
    try std.testing.expectEqualStrings("zig", languageOf("main.zig").id);
    try std.testing.expectEqualStrings("makefile", languageOf("Makefile").id);
    try std.testing.expectEqualStrings("ini", languageOf(".env.local").id);
    try std.testing.expectEqualStrings("plaintext", languageOf("notes.xyz").id);
    try std.testing.expectEqualStrings("typescript", languageOf("App.TSX").id);
}

test "keywords, strings, numbers and a line comment" {
    var out: std.ArrayList(Token) = .empty;
    defer out.deinit(std.testing.allocator);
    const l = languageOf("a.go");
    const st = try kinds(&l, "func f(x int) { return 42 } // done", .normal, &out);
    try std.testing.expect(st.eql(.normal));
    try std.testing.expectEqual(Kind.keyword, out.items[0].kind); // func
    try std.testing.expectEqual(Kind.function, out.items[1].kind); // f
    var saw_number = false;
    for (out.items) |t| if (t.kind == .number) {
        saw_number = true;
    };
    try std.testing.expect(saw_number);
    const last = out.items[out.items.len - 1];
    try std.testing.expectEqual(Kind.comment, last.kind);
    try std.testing.expectEqual(@as(usize, 35), last.end);
}

test "a block comment carries over lines" {
    var out: std.ArrayList(Token) = .empty;
    defer out.deinit(std.testing.allocator);
    const l = languageOf("a.c");
    var st = try kinds(&l, "int a; /* open", .normal, &out);
    try std.testing.expect(st.eql(.block_comment));
    out.clearRetainingCapacity();
    st = try kinds(&l, "still */ int b;", st, &out);
    try std.testing.expect(st.eql(.normal));
    try std.testing.expectEqual(Kind.comment, out.items[0].kind);
    try std.testing.expectEqual(@as(usize, 8), out.items[0].end);
}

test "a triple quoted string carries over lines" {
    var out: std.ArrayList(Token) = .empty;
    defer out.deinit(std.testing.allocator);
    const l = languageOf("a.py");
    var st = try kinds(&l, "x = \"\"\"abc", .normal, &out);
    try std.testing.expect(st.eql(.{ .string = .{ .quote = '"', .triple = true } }));
    out.clearRetainingCapacity();
    st = try kinds(&l, "def\"\"\" + 1", st, &out);
    try std.testing.expect(st.eql(.normal));
    try std.testing.expectEqual(Kind.string, out.items[0].kind);
}

test "json keys are properties, a hash inside a word is not a comment" {
    var out: std.ArrayList(Token) = .empty;
    defer out.deinit(std.testing.allocator);
    const j = languageOf("a.json");
    _ = try kinds(&j, "{\"a\": \"b\", \"n\": null}", .normal, &out);
    try std.testing.expectEqual(Kind.property, out.items[1].kind);
    try std.testing.expectEqual(Kind.string, out.items[3].kind);
    out.clearRetainingCapacity();
    const sh = languageOf("a.sh");
    const st = try kinds(&sh, "echo a#b $# x", .normal, &out);
    try std.testing.expect(st.eql(.normal));
    for (out.items) |t| try std.testing.expect(t.kind != .comment);
}

test "utf16 length counts surrogate pairs" {
    try std.testing.expectEqual(@as(usize, 3), utf16Len("abc"));
    try std.testing.expectEqual(@as(usize, 1), utf16Len("é")); // two bytes, one unit
    try std.testing.expectEqual(@as(usize, 2), utf16Len("😀")); // four bytes, a surrogate pair
}

test "markdown: headings, fences, spans, links and lists" {
    var out: std.ArrayList(Token) = .empty;
    defer out.deinit(std.testing.allocator);
    const l = languageOf("a.md");
    try std.testing.expectEqualStrings("markdown", l.id);
    var st = try scan(std.testing.allocator, &l, "## Title", .normal, &out);
    try std.testing.expect(st.eql(.normal));
    try std.testing.expectEqual(Kind.keyword, out.items[0].kind);
    out.clearRetainingCapacity();
    st = try scan(std.testing.allocator, &l, "```zig", .normal, &out);
    try std.testing.expect(st.eql(.fence));
    out.clearRetainingCapacity();
    st = try scan(std.testing.allocator, &l, "# not a heading in a fence", st, &out);
    try std.testing.expect(st.eql(.fence));
    try std.testing.expectEqual(Kind.string, out.items[0].kind);
    out.clearRetainingCapacity();
    st = try scan(std.testing.allocator, &l, "```", st, &out);
    try std.testing.expect(st.eql(.normal));
    out.clearRetainingCapacity();
    _ = try scan(std.testing.allocator, &l, "- use `code`, **bold** and [a link](http://x)", .normal, &out);
    try std.testing.expectEqual(Kind.punctuation, out.items[0].kind);
    try std.testing.expectEqual(Kind.string, out.items[1].kind);
    try std.testing.expectEqual(Kind.type, out.items[2].kind);
    try std.testing.expectEqual(Kind.link, out.items[3].kind);
    try std.testing.expectEqual(@as(usize, 4), out.items.len); // text and URL are one link token
    try std.testing.expectEqual(@as(usize, 45), out.items[3].end); // through the closing parenthesis
    out.clearRetainingCapacity();
    _ = try scan(std.testing.allocator, &l, "12. item", .normal, &out);
    try std.testing.expectEqual(@as(usize, 3), out.items[0].end);
}

test "markup: tags, attributes, values, entities and comments" {
    var out: std.ArrayList(Token) = .empty;
    defer out.deinit(std.testing.allocator);
    const l = languageOf("index.html");
    try std.testing.expectEqualStrings("html", l.id);
    const st = try scan(std.testing.allocator, &l, "<a href=\"x\" id='y'>&amp;</a>", .normal, &out);
    try std.testing.expect(st.eql(.normal));
    try std.testing.expectEqual(Kind.punctuation, out.items[0].kind);
    try std.testing.expectEqual(Kind.keyword, out.items[1].kind); // a
    try std.testing.expectEqual(Kind.attribute, out.items[2].kind); // href
    try std.testing.expectEqual(Kind.string, out.items[3].kind);
    var saw_entity = false;
    for (out.items) |t| if (t.kind == .constant) {
        saw_entity = true;
    };
    try std.testing.expect(saw_entity);
    out.clearRetainingCapacity();
    var c = try scan(std.testing.allocator, &l, "<!-- open", .normal, &out);
    try std.testing.expect(c.eql(.block_comment));
    out.clearRetainingCapacity();
    c = try scan(std.testing.allocator, &l, "still --> <b>", c, &out);
    try std.testing.expect(c.eql(.normal));
    try std.testing.expectEqual(Kind.comment, out.items[0].kind);
}

test "a markup tag over several lines keeps its attribute colours" {
    const gpa = std.testing.allocator;
    const l = languageOf("a.html");
    var toks: std.ArrayList(Token) = .empty;
    defer toks.deinit(gpa);
    const s1 = try scan(gpa, &l, "<div class=\"a\"", .normal, &toks);
    try std.testing.expect(s1.eql(.tag));
    toks.clearRetainingCapacity();
    const s2 = try scan(gpa, &l, "  id=\"b\" hidden>", s1, &toks);
    try std.testing.expect(s2.eql(.normal));
    var attrs: usize = 0;
    for (toks.items) |t| if (t.kind == .attribute) {
        attrs += 1;
    };
    try std.testing.expectEqual(@as(usize, 2), attrs);
}
