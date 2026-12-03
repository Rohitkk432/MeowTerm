#!/usr/bin/env python3
"""Builds the fixed fixture of the E2E suite under MEOWTERM_HOME (default arg 1). Same bytes every run.
HOME of the test app is <dir>/home, so ~/.claude and ~/.kiro below are the only chats it can see."""
import json, os, struct, subprocess, sys, zlib

root = sys.argv[1]
home = os.path.join(root, "home")
work = os.path.join(root, "work")

def put(path, text="", mode="w"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, mode) as f:
        f.write(text)

def png(path, w, h):
    rows = b""
    for y in range(h):
        rows += b"\x00" + b"".join(bytes((x * 255 // w, y * 255 // h, 160)) for x in range(w))
    def chunk(t, d):
        c = struct.pack(">I", len(d)) + t + d
        return c + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
    put(path, data, "wb")

# Shell: a plain prompt, no rc surprises.
put(os.path.join(home, ".zshrc"), "PROMPT='%~ $ '\nunsetopt BEEP\n")
put(os.path.join(home, ".zprofile"), "")
put(os.path.join(root, "ghostty-config"), "command = /bin/zsh\nshell-integration = none\nwindow-save-state = never\n")

p = os.path.join(work, "proj")
put(p + "/README.md", """# E2E Project

Intro paragraph with a [link](docs/other.md) and `inline code`.

## Table

| Name | Count | Note |
| --- | ---: | :---: |
| alpha | 1 | first |
| beta | 22 | |
| gamma | 333 | third |

## Quotes

> a quoted line
> > a nested quote

- item one
- item two
  - nested item

## Code

```zig
const std = @import("std");
pub fn main() void {}
```

```
plain block with a very long line that has to wrap because it is longer than the width of any reasonable pane in this window
```

![pic](pic.png)
""")
put(p + "/docs/other.md", "# Other\n\nA second document.\n")
put(p + "/src/main.zig", """const std = @import("std");

// A comment line.
pub fn main() !void {
    const n: u32 = 42;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        if (i % 2 == 0) {
            std.debug.print("even {d}\\n", .{i});
        }
    }
    const s = "a string";
    _ = s;
}
""" + "\n".join("// filler line %d" % k for k in range(1, 80)) + "\n")
put(p + "/src/util.zig", "pub fn add(a: i32, b: i32) i32 {\n    return a + b;\n}\n")
put(p + "/a/index.txt", "same name, folder a\n")
put(p + "/b/index.txt", "same name, folder b\n")
put(p + "/notes.txt", "plain notes\nsecond line\nthird line with the word needle\n")
put(p + "/data.json", json.dumps({"name": "e2e", "count": 3, "items": [{"id": 1, "tags": ["a", "b"]}, {"id": 2, "tags": []}], "nested": {"ok": True, "none": None, "pi": 3.14}}, indent=2) + "\n")
put(p + "/lines.jsonl", "\n".join(json.dumps({"n": k, "v": "row %d" % k}) for k in range(1, 6)) + "\n")
put(p + "/table.csv", "id,name,score,city\n" + "\n".join("%d,name%d,%d,city%d" % (k, k, (k * 37) % 100, k % 7) for k in range(1, 301)) + "\n")
png(p + "/pic.png", 300, 700)
png(p + "/wide.png", 640, 200)
put(p + "/.gitignore", "ignored.log\n")
put(p + "/ignored.log", "x\n")

subprocess.run("git init -q . && git add . && git -c user.name=e2e -c user.email=e2e@example.invalid commit -q -m fixture", shell=True, cwd=p, env=dict(os.environ, HOME=home), check=True) if not os.path.isdir(p + "/.git") else None
# One tracked change and one new file, for the git colours.
put(p + "/src/util.zig", "pub fn add(a: i32, b: i32) i32 {\n    return a + b + 0;\n}\n")
put(p + "/new_file.txt", "untracked\n")

# Fake chats. Claude: <home>/.claude/projects/<key>/<id>.jsonl
cl = os.path.join(home, ".claude/projects", p.replace("/", "-").replace(".", "-"))
for i, (title, ts) in enumerate([("Fix the parser bug", "2026-11-30T10:00:00.000Z"), ("Add a settings page", "2026-11-29T09:30:00.000Z"), ("Explain the build", "2026-11-20T08:00:00.000Z")]):
    sid = "11111111-2222-4333-8444-00000000000%d" % (i + 1)
    lines = [
        {"type": "user", "cwd": p, "timestamp": ts, "message": {"role": "user", "content": title}},
        {"type": "assistant", "cwd": p, "timestamp": ts, "message": {"role": "assistant", "content": [{"type": "text", "text": "ok"}]}},
    ]
    put(os.path.join(cl, sid + ".jsonl"), "\n".join(json.dumps(l, separators=(",", ":")) for l in lines) + "\n")
# Kiro: <home>/.kiro/sessions/<hash>/sess_<id>/session.json
for i, (title, ts) in enumerate([("Refactor the sidebar", 1795000000000), ("Write release notes", 1794000000000)]):
    put(os.path.join(home, ".kiro/sessions/abc123", "sess_e2e%d" % i, "session.json"),
        json.dumps({"id": "sess_e2e%d" % i, "title": title, "lastModifiedAt": ts, "createdAt": ts - 60000, "workspacePaths": [p]}))
print("fixture ok", work)
