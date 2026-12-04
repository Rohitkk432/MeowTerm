# Roadmap P3: launch and context

Status: code written, `zig build` passes (exit 0, also with `-Dtest-mode=true`). Not launched, no unit tests or E2E run, nothing committed, no screenshots. Test blocks were written but never compiled (`zig build` skips them), so the first `zig build test` may show typos. Only Claude's and Kiro's session files are read; none is written. The Kiro main-agent filter in `agent/listing.zig` is unchanged.

## Per improvement

| # | Improvement | Built | Files |
|---|---|---|---|
| 3 | History: folder, branch, count, matching text, search inside chats | Rows are 44 pt (title line, 11 pt second line). Second line: folder name, branch (Claude records it; Kiro does not) and message count ("proj · main · 42 messages"); the count is read in the background for the rows on screen and appears when ready. A query of 3 or more characters also searches the words of chats: matching rows whose title does not match show the snippet around the match (match in teal), title matches show the match highlighted in the title. Search reads the newest 300 chats that pass the other filters, up to 3 MB of each, on one worker thread; a newer keystroke cancels the older search. The panel gets a chip row under the search: This folder (on by default, follows the existing `history-scope` setting), All, Claude, Kiro (each of the two switches on and off). The old agent-filter and folder icons left the panel well; the modal keeps them. Resume stays one click. New setting Settings > Agents > History > "Search inside chats" (`history-search-content`, default on). | `agent/chattext.zig` (new, text rules), `agent/chatsearch.zig` (new, worker and cache), `agent/spin.zig` (new, lock), `agent/listing.zig` (`branch`, `path`), `model/history.zig` (`Summary.branch/path`, `content_match`, `titleMatches`, `metaLine`), `ui/historyui.zig`, `ui/history_layout.zig`, `ui/look.zig` (`history.row_pad_v`, `meta_gap`), `app/config.zig`, `model/settings.zig` |
| 5 | Agent launch: folder, continue last, one click | Launch strip (no agent in the tab): each agent chip is now name plus a chevron part. Chevron menu: New session, Continue last in this folder (shows the chat's title, disabled when none), Pick from History (opens the panel on that agent for this folder). Folder pill "proj · main" (branch from the git reader of item 7). Teal "Continue: <title>" chip for the newest chat of the tab's folder among the installed agents. Option-click on a chip continues the last chat of that agent in the folder (new session when there is none). Continue types the resume command into the tab's shell (`manager.launchResume`), with the Settings defaults. On a narrow strip the Continue chip shrinks, then goes, then the folder pill goes; the chips stay. The "Menu" launch style is unchanged. | `agent/launch_layout.zig` (new, layout), `ui/agentbar.zig`, `agent/manager.zig` (`launchResume`, `ensureListing`, `on_listing`), `ui/historyui.zig` (`openFor`), `model/history.zig` (`latestIn`), `ui/look.zig` (`agent_bar.*`, `alpha.pill_rest`) |
| 7 | Git branch and dirty state on rows | A terminal row ends in a tertiary branch suffix, a teal dot for uncommitted changes (tracked files) and, when the setting is on, the pull request number. The suffix hides when the title has under 150 pt of room and takes at most 40 percent of it. Reads run on one worker thread, never while drawing: `git status` per folder at most every 5 s, a non-repository once a minute; `gh pr view` once a minute, for a branch other than main or master. Tooltip: branch gets `*` when dirty, plus a line "#412 · title · checks passing". The suffix is always shown, so duplicate titles are told apart without extra logic. New settings Settings > Tabs & Sidebar > Rows: "Git branch on terminal tabs" (`tab-git`, default on) and "Pull request number" (`tab-git-pr`, default off: it needs `gh` signed in and a network). | `model/gitstatus.zig` (new, parsers), `agent/gitwatch.zig` (new, worker and cache), `ui/sidebar.zig` (`drawGit`, tooltip), `model/tabtip.zig`, `ui/look.zig` (`sidebar.git_*`), `app/config.zig`, `model/settings.zig` |
| 20 | Send selection to an agent tab | Right-click in a terminal (when no terminal program has taken the mouse) opens MeowTerm's menu: Copy, Paste, Select All, "Send selection to…" with the agent tabs of all windows, each with its state at the right. Idle agents can be picked; working and needs-you agents are greyed out. `⇧⌘Return` (action `send_selection`, Edit > Send Selection to Agent…) opens the same menu at the top left of the active terminal, or says nothing is selected. The text goes into the prompt as a paste and is never sent; control characters (Escape included) are dropped and the text is cut at 16 KB. The target row shows a teal ring for 0.7 s; the tab is selected and its window brought forward only when Option is held on the click. A paste is refused with a reason when the agent works, waits for an answer, shows a menu or holds a multi-line prompt (Claude; Kiro's screen is not read). A one-line draft stays and the text goes in beside it; nothing is cut. | `agent/control.zig` (`pastePlan`, `sanitizePaste`), `agent/manager.zig` (`pasteIntoAgent`, `agentTargets`, `sendTo`, `flashing`), `ui/sendsel.zig` (new), `ghostty/surface_view.zig` (`readSelection`, `perform`, right button), `ui/keys.zig`, `ui/commands.zig`, `app/app.zig`, `ui/sidebar.zig` |
| 21 | Prompt snippets in the agent bar | New "Snippets" chip (22 pt, after Effort; icon only from the second narrowing step, gone last). Menu built from `~/.config/meowterm/snippets.toml` (`$XDG_CONFIG_HOME/meowterm/snippets.toml` when set): `[[snippet]]` tables with `name`, `text` (basic, multi-line `"""` or literal strings) and optional `agent = "claude"` or `"kiro"`. A snippet is pasted into the prompt with the same plan as item 20 and is never sent. The menu ends with "Open snippets file…", which creates the file with a short explanation when missing and opens it in a MeowTerm tab. Settings > Agents > Prompt snippets: read-only line with the count and names, and an "Open file" button. | `model/snippets.zig` (new, parser), `app/paths.zig` (`snippetsFile`), `agent/bar_layout.zig` (`.snippets`), `ui/agentbar.zig`, `ui/settings.zig` |

## New settings and keys

| Key | Default | Where |
|---|---|---|
| `history-search-content` | true | Settings > Agents > History > Search inside chats |
| `tab-git` | true | Settings > Tabs & Sidebar > Rows > Git branch on terminal tabs |
| `tab-git-pr` | false | Settings > Tabs & Sidebar > Rows > Pull request number (needs `tab-git`) |
| `send_selection` | `⇧⌘Return` | rebindable `keybind` action; Edit > Send Selection to Agent… |
| `snippets.toml` | file, none yet | `~/.config/meowterm/snippets.toml`; Settings > Agents > Prompt snippets > Open file |

## Deviations from the spec, and what was not built

| Item | Note |
|---|---|
| History search is not an index | No persistent index. Each search reads the newest 300 chats that pass the filters, 3 MB of each (`shortcut:` in `agent/chatsearch.zig`). A match deep inside a very long chat, or in an older chat than the 300th of the list, is not found. A needle with a quote or a non-ASCII character is not prefiltered on the raw line and searches more slowly. |
| History counts | The count covers user and assistant lines (Claude tool results and sub-agent lines excluded, up to 64 MB per chat); Kiro counts its `user` and `assistant` payloads. It is computed for the rows on screen, so it appears a moment after a row does. |
| History chips | The old agent-filter menu and folder icon are gone from the panel well (the chips replace them). The E2E driver's `hist:N` accessibility indices shift by two in the panel; the modal is unchanged. |
| Launch, Continue freshness | The newest chat comes from the history listing, which the strip refreshes at most every 10 minutes (`shortcut:` in `manager.ensureListing`). A chat that ended minutes ago may not be offered until the next scan; History itself rescans each time it opens. |
| Launch, Continue in a changed folder | Continue matches a chat's recorded folder with the tab's current folder exactly. In a subfolder of the project it offers nothing. |
| Launch, menu style | With "Start agents with: Menu" the strip shows the single Start agent menu as before, without Continue or the folder pill. |
| Git, untracked files | `git status -uno`: untracked files do not make a tab dirty (keeps a big repository quick). |
| Git, pull request | Name and checks are read once a minute; the chip shows the number, the tooltip adds title and checks (passing, failing, running). Off by default. Needs `gh` in `/opt/homebrew/bin` or `/usr/local/bin`. |
| Git, duplicate titles | The suffix is always shown, so no separate "duplicate title" rule exists. |
| Send selection, targets | Agent tabs of every window are listed; Option selects a tab of another window by bringing that window forward. |
| Send selection, Kiro | Kiro's prompt is not read from the screen, so a Kiro menu that is open is not detected; only working and needs-you states refuse. |
| Paste on a terminal without bracketed paste | A multi-line paste uses Ghostty's paste path: it is bracketed when the program asked for that (Claude and Kiro do). In a program that did not, a newline would submit. Targets are agent tabs only, so this applies if an agent's UI turns the mode off. |
| Snippets, settings list | Names only, in one note line (read-only), not a table. |
| Observability | Not applicable in the app. The new background readers log nothing. |

## Risks and limits

| Item | Note |
|---|---|
| Panel layout | The panel got a 31 pt chip row and 44 pt rows: it hits the window's bottom limit sooner. First thing to look at if rows or the search field are off. |
| Title row of a terminal tab | The git suffix and the existing close mark share the row's right edge; check a narrow sidebar (suffix hides under 150 pt of title room). |
| Background reads | Up to three worker threads (search and counts share one, git one, the listing its own). `git` runs as `/usr/bin/git`; `gh` through `/bin/sh`. Nothing runs while the setting is off, except the history listing the strip already needed. |
| Right-click | A right-click in a terminal no longer reaches Ghostty unless the terminal program captured the mouse. Before, it had no visible effect. |
| Test blocks | New: `agent/chattext.zig` (5), `model/gitstatus.zig` (2), `model/snippets.zig` (2), `agent/launch_layout.zig` (3), `agent/control.zig` (2), `model/history.zig` (3), `agent/listing.zig` (1), `agent/bar_layout.zig` (1), `ui/keys.zig` and `ui/history_layout.zig` (updated numbers: row 44 and pitch 46, panel head). None compiled or run. |

## Hand-check list

1. Open History (`⇧⌘H`) in a project folder: rows are two lines; line 2 reads "folder · branch · N messages" (Kiro rows: folder and count only). Counts fill in a moment after the rows appear. Under the search field: This folder (teal), All, Claude, Kiro.
2. Click All, then Claude: the list widens, then only Claude rows remain; click Claude again to clear. This folder and All switch each other off.
3. Type `parser` (any word that is said in a chat but not in its title): after a moment those chats appear with "…the parser rejects…" under the title and the word in teal. A chat whose title holds the word shows it highlighted in the title and the normal second line. Clear the field: the list returns at once.
4. Settings > Agents > History > Search inside chats off: only titles, folder names and ids match. No Kiro chat that Rohit did not start shows up.
5. Click a row: the chat resumes in a new tab as before. Rename (pencil) edits on the title line only.
6. A shell tab in a folder with no agent: the strip shows Claude ⌄, Kiro ⌄, the folder pill "proj · main" and, when a chat exists for this folder, "Continue: <title>" in teal. Click the Continue chip: the resume command is typed and the agent starts in the same tab.
7. Click the chevron of Claude: New session, Continue last in this folder, Pick from History. Pick from History opens the panel filtered to Claude. Option-click the Claude name: it continues the last Claude chat of this folder.
8. Narrow the window: Continue shrinks, then goes, then the folder pill goes; the chips stay.
9. Sidebar: a terminal tab inside a git repository shows the branch at the right in grey; edit a tracked file and within about 5 s a teal dot appears. Three tabs named `proj` on different branches tell themselves apart. A tab in `~` shows nothing. Narrow the sidebar to its minimum: the suffix goes, the title stays.
10. Settings > Tabs & Sidebar > Rows: switch Git branch off: suffixes vanish. Switch Pull request number on in a branch with a pull request: `#N` shows at the right; hover shows `* ` after the branch when dirty and a line with the PR title and checks.
11. In a terminal, select text, right-click: Copy, Paste, Select All, Send selection to… with the agent tabs and their state. Pick an idle agent: the text is in its prompt, not sent; its row shows a teal ring for under a second; you stay in the source tab. Option-click the agent: the tab is selected.
12. Same with a working agent: it is greyed out. With a Claude prompt that holds a menu or several lines: an alert gives the reason.
13. `⇧⌘Return` with a selection: the same menu near the top left. Without a selection: "Nothing selected".
14. Run `less` or `vim` in a tab and right-click: the program gets the click (no MeowTerm menu).
15. Agent tab: the bar shows a Snippets chip after Effort. With no file, the menu holds only "Open snippets file…": it creates `~/.config/meowterm/snippets.toml` with a comment and opens it in a tab. Add a `[[snippet]]`, save, open the menu: the snippet is listed; choose it: pasted into the prompt, not sent. An entry with `agent = "kiro"` does not show in a Claude tab.
16. Settings > Agents > Prompt snippets: the line shows the count and names; Open file opens the same file.
17. Switch to a light theme and Nord: only colours change in the chips, the second line, the suffix, the menus and the folder pill.

## Left for later

| Item | Note |
|---|---|
| E2E | The history and launch-strip checks need new indices and row heights (rows 44 pt, the chip row, the two-part chips). Not touched, per the rules of this phase. |
| Persistent index | When 300 chats is too few, build an on-disk index and keep this reader as the fallback. |
| Continue in subfolders | Match a chat whose folder is a parent or child of the tab's folder. |

Skipped or unchecked: nothing launched, no unit tests or E2E run, no screenshots, no commits. Risks: bracketed-paste assumption for multi-line pastes; panel and strip layouts unverified on screen; the first `zig build test` may show typos in the new test blocks.
