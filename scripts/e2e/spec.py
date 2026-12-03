#!/usr/bin/env python3
"""Writes docs/dev-notes/e2e/E2E-SPEC.md from the check blocks in areas/*.sh (T ID "title" ... E). The area files are the
fixed list; this keeps the document and the code the same."""
import glob, os, re, sys
root = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
order = "welcome sidebar titlerow splits panel agentbar history settings fileview dialogs menus zoom".split()
rows = []
for area in order:
    src = open(os.path.join(root, "scripts/e2e/areas", area + ".sh")).read()
    for m in re.finditer(r'^\s*T\s+"?([A-Z]+-\d+|\$1)"?\s+"([^"]*)"\n(.*?)(?=^\s*T\s|\Z)', src, re.S | re.M):
        cid, title, body = m.groups()
        steps, expect, shots = [], [], []
        for line in body.splitlines():
            l = line.strip().rstrip(";").strip()
            if not l or l.startswith(("#", "}", "area_", "fv ")):
                continue
            for e in re.findall(r"expect(?:_el)? '[^']*' \"([^\"]*)\"", l):
                expect.append(e)
            for sh in re.findall(r"shot ([A-Za-z0-9_-]+)", l):
                shots.append(sh + ".png")
            if l.startswith(("expect", "shot ", "E", "skip")):
                continue
            l = re.sub(r"; ?E$", "", l)
            l = re.sub(r";? ?shot [A-Za-z0-9_-]+( [A-Za-z]+)?", "", l)
            l = re.sub(r"sleep_ms \d+;?", "", l).strip(" ;")
            if l:
                steps.append(l)
        rows.append((cid, area, title, (" ; ".join(steps)[:150]).replace("|", "/"), "; ".join(expect).replace("|", "/") or "step completes, screenshot taken", ", ".join(shots)))
# fileview checks come from fv calls
fv = open(os.path.join(root, "scripts/e2e/areas/fileview.sh")).read()
for m in re.finditer(r'^\s*fv (FIL-\d+) "([^"]*)" (\S+) (\S+)', fv, re.M):
    cid, title, f, sh = m.groups()
    rows.append((cid, "fileview", title, "file.open(focus) " + f, "active tab is the file; no overlay", "%s-%s.png" % (cid, sh)))
rows.append(("SET-02..SET-09", "settings", "Each of the eight pages of the settings list, one click each", "click (100, 28+32n) in the Settings window, n=0..7", "page shown; screenshot only", "SET-NN-pageK.png"))
rows.sort(key=lambda r: (order.index(r[1]), r[0]))
out = open(os.path.join(root, "docs/dev-notes/e2e/E2E-SPEC.md"), "w")
w = out.write
w('''# MeowTerm E2E spec

A fixed list of checks, run by `scripts/e2e/run.sh`. Written once, re-run; no agent decides what to test.
The check list below is generated from `scripts/e2e/areas/*.sh` by `scripts/e2e/spec.py`, so the document and the code are the same.

Sources: `docs/dev-notes/audits/PARITY-AUDIT*.md`, the manual checklists in `docs/dev-notes/phases/` and `docs/dev-notes/fix-rounds/`. Section 6 maps every checklist item to a check or says why it is not automated.

## 1. Rules the suite keeps

| Rule | How it is kept |
| --- | --- |
| The Mac's pointer and keyboard focus are never used | Events are NSEvents built inside the test app (mouse to the view under the point, keys to `performKeyEquivalent:` / the main menu / `keyDown:`, text to the surface view, which calls `ghostty_surface_key`). No `CGEventPost`, `CGWarpMouseCursorPosition`, AppleScript or System Events. A scroll uses a `CGEvent` that is created and handed to the view, never posted. |
| The app never activates | `open -g -n` launches it; `-Dtest-mode` turns `activateIgnoringOtherApps:` into a no-op (`objc_util.activate`). Notifications are off. |
| Focus guard | `lsappinfo front` is read before every step (`guard` in `lib.sh`). If the front app is the test app the run aborts with exit 3 and a `BLOCKED` file. The state query also reports `active`; `SUITE-01` asserts it is false at the end. |
| Isolation | The test app has its own bundle id (`dev.rohit.meowterm.e2e`), data folder (`MEOWTERM_HOME`, default `~/.meowterm-e2e`), socket and config. `HOME` is moved to `<dir>/home`, so shells, `~/.claude`, `~/.kiro` and Ghostty's lookups stay inside. Without `MEOWTERM_HOME` (or the `MeowTermE2EHome` default of the test bundle id) the test build exits. Nothing under `~/Library/Application Support/MeowTerm` or `~/.config/meowterm` is read or written, and the running MeowTerm is never touched. |
| History uses fakes | `fixture.py` writes three fake Claude chats and two fake Kiro sessions into the test HOME. |
| One instance at a time | MeowTerm runs, quits by its own pid, then the reference app is captured. |
| Disk | The run stops (exit 4) under 8 GB free. `zig-out-e2e` is deleted after the run; only `docs/e2e/latest` is kept. |

## 2. Test mode

Built with `zig build -Dtest-mode --prefix zig-out-e2e` (off by default; the normal build has none of this code). Commands are JSON lines on the existing meow socket, in `<MEOWTERM_HOME>/support/meowterm.sock`. Parser and key table: `src/testing/testcmd.zig` (unit tested). AppKit side: `src/testing/testexec.zig`.

| Command | Fields | Effect |
| --- | --- | --- |
| `test.click` | `x`,`y` (window points, top-left origin) or `name` (+`role`,`index`); `clicks`,`right`,`mods`,`win` | Moves the hover state, then mouse down and up on the view under the point. |
| `test.move` | as click | Hover only (`mouseMoved:` on the view and its superviews). |
| `test.drag` | `x`,`y`,`x2`,`y2` | Down, eight drags, up on the view the press landed on. |
| `test.type` | `text` | Key events through the first responder. |
| `test.key` | `chord` (`cmd+shift+p`, `ctrl+tab`, `escape`, `alt+up`) | Window key equivalents, then the main menu, then `keyDown:`. |
| `test.scroll` | `x`,`y`,`dx`,`dy` | Pixel scroll to the view under the point (deltas only). |
| `test.menu` / `test.menus` | `path` (`File/New Tab`) | Press a main-menu item / list the menu tree. |
| `test.state` | | pid, `active`, zoom, windows (number, title, frame, first responder class, open overlay: `menu`, `dialog`, `popover` or `none`), current tab, tab count, sidebar, panel. |
| `test.elements` | `win` | Every visible view with class and frame, the accessibility elements of the drawn views (sidebar rows, menu and dialog items, with their labels), and the five title-row buttons as `title:<name>`. |
| `test.shot` | `path` | A render of the window's own views (no Metal layer). The runner uses `screencapture -l <window id> -o -x` for the real image. |

A window click goes to the view directly, because the first click on a window of an inactive app is swallowed and a stock text field would wait for events that never come: MeowTerm's own views get `mouseDown:`/`mouseUp:`, stock buttons `performClick:`, other views the first responder.

## 3. Fixture

`scripts/e2e/fixture.py` builds `work/proj` (a git repo with one modified and one new file): `src/main.zig`, `src/util.zig`, `README.md` (table, quotes, nested quote, lists, code blocks, picture), `docs/other.md`, `data.json`, `lines.jsonl`, `table.csv` (300 rows), `pic.png` (300 x 700), `wide.png`, `notes.txt`, `a/index.txt`, `b/index.txt`, an ignored file. Same bytes every run.

## 4. Checks

Result is PASS when every step returned ok and every expectation held. Look, spacing and colour are judged on the screenshot, so each check names it. `SKIP` rows say why.

| ID | Area | Check | Steps | Expected state | Screenshots |
| --- | --- | --- | --- | --- | --- |
''')
for r in rows:
    w("| %s | %s | %s | `%s` | %s | %s |\n" % r)
w('''
## 5. Run order and state

Areas run in the order above, in one app instance with two terminal windows (the default one and the fixture folder window `proj`, which every check targets). After each area `reset_ui` presses Escape, answers a confirm card, closes the extra windows and tabs and keeps one tab. The last window is never closed (that quits the app); `SUITE-01` checks the window count at the end.

## 6. Manual checklists and what covers them

| Checklist item (source) | Covered by |
| --- | --- |
| Welcome: centred mark, list, Up/Down/Return (fix K 1, fix D 15, phase look 19) | WEL-01 to WEL-03 |
| Tab rows, close mark, collapse, rename in row, tab menu, groups (phase look 1-6, fix A 1, 4, 9, 10) | SID-01 to SID-10, MNU-04 |
| Title row buttons, tooltips, plus / cup menus, settings, history (phase look 7, fix A 5, 6) | TIT-01 to TIT-07 |
| Splits, divider drag, typing reaches the pane (phase 3 10, 11) | SPL-01 to SPL-04 |
| Bottom panel (fix D 8-10) | PAN-01 to PAN-04 |
| Agent bar without starting an agent (phase agent 9, fix K 7) | AGB-01 to AGB-03 |
| History panel and search (fix K 5, fix L 2, fix M 1, fix N 9) | HIS-01 to HIS-03; the modal is HIS-04 (SKIP) |
| Settings pages (phase look 9-18) | SET-01 to SET-09 (page order of `ui/settings.zig`) |
| Code, Markdown (table, quote, code, picture), JSON, JSONL, CSV, images, find, quick open, go to line (fix C 10, fix D, fix E, fix H, fix M, fix N, audit 8) | FIL-01 to FIL-13 |
| Dialogs: confirm, inline rename (phase agent 6, fix K 2) | DLG-01 to DLG-03; DLG-04 board |
| Menu bar structure and actions (fix G 1-4) | MNU-01 to MNU-03 |
| Zoom 100 and 130 (fix K 8, phase 5 9) | ZOM-01 to ZOM-04 |
| Not automated | Sounds, Dock bounce, notification banners, full screen, IME, starting a real agent, Mermaid and PDF/media playback, drag of a tab between sidebar and board, pinch zoom, battery pause, anything that needs the system pointer or a second display. Hand checks stay with Rohit. |
''')
