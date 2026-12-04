# Roadmap P0: Tuxedo skin

Status: code written, `zig build` passes. Not launched, no unit tests or E2E run, nothing committed.

## What changed (files)

| File | Change |
|---|---|
| `src/ui/look.zig` | Tuxedo tokens (map below). `alpha.border`, `border_focused`, `scrim` are now variables set by `setLight(light)`. New `alpha.chip_rest`, `space.xxxxl`, `space.panel_inset`, `agent_bar.ctx_ticks`, `skinSnapshot()`. Tests updated. |
| `src/ui/theme.zig` | Palette: fixed-hue (174) teal accent solved to 4.5:1 on the panel, `backdrop`, `accent_fg`, surfaces tinted with the accent (7 and 12 percent), tertiary at 4.5:1, danger, warning and success clamped to 4.5:1. Tests updated and one added. |
| `src/ui/draw.zig` | Faces `rounded` and `rounded_semibold` (SF Rounded, falls back to the system font). Primary button is the teal accent with `accent_fg` text. |
| `src/ui/window.zig` | Window background is the backdrop. Sidebar and terminal column are rounded cards (radius 14, hairline edge) inset 8 pt from the left, right and bottom edges; the gap between them is 8 pt of backdrop. Palette-dependent strokes refresh with the theme. |
| `src/ui/titlerow.zig` | Title row sits on the backdrop. |
| `src/ui/sidebar.zig` | Selected row is a teal 16 percent pill; hover is the accent at 7 percent; keyboard ring is 2 pt teal; tab names in rounded type, group names rounded semibold; provider colours from the palette. |
| `src/ui/tabstrip.zig` | Same selection and hover rule for the horizontal strip. |
| `src/ui/agentbar.zig` | Chips at rest use `chip_rest`; meter 56 by 6 with whisker ticks at 25, 50, 75 percent; context item width follows the meter; provider colours are functions of light or dark. |
| `src/ui/overlay.zig` | Menus, popovers, dialogs and tooltips: raised surface, strong border, E2 shadow (38 percent dark, 14 percent light, blur 24, 10 down), dialog and popover radius 18, scrim 40 or 28 percent, menu hover is the accent at 12 percent, dialog title 17 rounded semibold, tooltip has a shadow. |
| `src/ui/settings.zig`, `src/ui/setctl.zig` | Page list: teal 16 percent selection pill, accent hover wash (no system blue). Text on a filled accent is `accent_fg`. |
| `src/ui/fileview.zig`, `render/delimited.zig`, `render/jsontree.zig` | Row and status hover use the accent at 12 percent. |
| `src/ui/geometry.zig`, `src/agent/bar_layout.zig` | Test expectations moved to the new row sizes (tab pitch 35, header 27, inset 8). |
| `src/app/app.zig` | Calls `look.setLight` at start-up. |
| `src/model/builtin_theme.zig` (new) | The built-in "MeowTerm" colour theme, its theme-file text, `resolve` and `effective`. |
| `src/model/themelist.zig` | `default_theme`, `mergeWithBuiltin`, `Session.saved()` falls back to MeowTerm. |
| `src/ghostty/runtime.zig` | `theme.conf` and the preview file go through `themeLine`: MeowTerm is written to `<support dir>/MeowTerm.theme` and named by path. No saved theme means MeowTerm. |
| `src/ui/themes.zig` | List starts with MeowTerm; its card colours come from the built-in. |
| `src/tests.zig` | Registers `builtin_theme.zig`. |

## Token map as applied

| Token | Before | Now |
|---|---|---|
| `radius.chip / control / panel / card` | 7 / 8 / 12 / 14 | 8 / 10 / 14 / 18 |
| `segment.height` | 22 | 24 |
| `space.xxxxl`, `space.panel_inset` | none | 24, 8 |
| `stroke.outline` | 1.5 | 2 |
| `alpha.border`, `border_focused` | 0.09, 0.22 | 0.07 and 0.18 dark; 0.08 and 0.20 light |
| `alpha.tab_hover` | 0.5 of surface | 0.07 of accent |
| `alpha.chip_rest` (new) | n/a | 0.5 of surface |
| `alpha.row_hover_window` | 0.6 of surface | 0.12 of accent |
| `alpha.group_wash` | 0.15 | 0.12 |
| `alpha.scrim` (new) | 0.35 | 0.40 dark, 0.28 light |
| `sidebar.row_h`, `row_gap`, `list_pad` | 30, 4, 6 | 32, 3, 8 |
| `agent_bar.height`, `control_h` | 28, 20 | 32, 22 |
| `agent_bar.ctx_bar_w / h` | 44 / 4 | 56 / 6, ticks at 0.25, 0.5, 0.75 |
| `settings.row_pad_x / y`, `button_h` | 12 / 10, 24 | 14 / 12, 26 |
| `tooltip.pad_x / pad_y` | 8 / 5 | 10 / 6 |
| `dialog.title_h` | 18 | 22 (title is 17 pt) |
| `Palette.surface / surface_hover` | text mix 5 and 9 percent | accent mix 7 and 12 percent |
| `Palette.tertiary` | 4.0:1 | 4.5:1 |
| `Palette.accent` | theme ANSI 12 | teal hue 174, solved to 4.5:1 |
| `Palette.backdrop` (new) | none | background mixed 22 percent to black (dark) or 7 percent (light) |
| `Palette.danger / warning / success` | raw ANSI | ANSI clamped to 4.5:1 |
| Claude / Kiro mark | #F59A55 / #9A6BFF | #d97757 / #c9c9d1 dark; #c4623f / #55565e light |

## Colour theme and skin separation (added to P0)

| Item | State |
|---|---|
| Built-in theme "MeowTerm" | Colours in `src/model/builtin_theme.zig`: background #1e2428, foreground #e6e9ee, cursor and ANSI 6 teal #4bbfb0, 16 ANSI colours, selection #2f5550. |
| Works without a themes folder | The theme file is generated into MeowTerm's support folder at every config build and given to Ghostty by absolute path. Pairs (`light:A,dark:MeowTerm`) resolve too. |
| Default for new installs | No saved `theme` key in MeowTerm's config means MeowTerm (config build, picker "current" card, Session). |
| First in the picker | `mergeWithBuiltin` puts it first and hides a folder theme of the same name. |
| Existing users | A saved `theme` key is untouched. |
| Skin fixed, theme changes colours only | Every shape token in `look.zig` is a constant. The only variables are the alpha strokes and scrim, set from light or dark. Any theme goes through `Palette.derive` (bg, fg, ANSI), which touches no size. |
| Accent | Teal stays for every theme. Ghostty theme files have no accent key, so no theme can supply one; the hook for it is `Palette.derive`. |
| Unit tests written (not run) | `builtin_theme.zig`: default theme is MeowTerm and resolves with no themes folder; file text parses back to the same colours. `themelist.zig`: built-in listed first, once, and alone with no folders; Session defaults to MeowTerm. `theme.zig`: switching dark and light themes leaves `look.skinSnapshot()` unchanged. |

## Left from the skin

| Item | Why |
|---|---|
| Agent row 54 pt with two lines (`agent_row_h`, line y values) | Needs the row content change of roadmap item #6 (Phase 1). Kept 66 and three lines so behaviour is unchanged. |
| E1 shadows on the two floating cards | A masked layer cannot also cast a shadow; needs a separate shadow host view. Cards have the hairline edge and the gap only. |
| Paw mark, working pulse, needs-you ring and glow, motion timings | Belong to items #1, #6, #12 (later phases). |
| Row hover 120 ms fade, panel appear animation | Not added; hover is instant. |
| SF Rounded on Settings page titles and Welcome title | These use native text fields (`label`) and `drawCentred`; only the custom-drawn text uses the new faces. |
| Dark-only built-in theme | One theme named MeowTerm was asked for; light appearance uses the pair mechanism. |
| Existing users with a `theme` line only in their own Ghostty config | They have no saved MeowTerm key, so they get MeowTerm. Say if they should keep the Ghostty one. |
| `docs/design-system/option-b.html` | Not edited; the code matches its token table. |
| Test code | Compiled by nobody yet: `zig build` does not compile `test` blocks. First `zig build test` may show typos. |

## Hand-check list

1. Quit and reopen. Window shows the dark backdrop with two rounded cards (sidebar, terminal) 8 pt from the edges and an 8 pt gap between them.
2. Drag the sidebar edge: it resizes inside 160 to 360 pt, the gap stays backdrop coloured. Collapse to 52 pt and expand.
3. Switch Settings > General "Vertical tabs" off and on: the terminal card fills the width with the same inset.
4. Terminal and sidebar corners clip cleanly (no square corners from the terminal surface); check at zoom 0.6 and 2.5.
5. Tab rows: normal, hover (faint teal), active (teal pill), keyboard focus (2 pt teal ring), drag, dimmed, agent row, file row.
6. Group header: rounded semibold name, hover, folded with working dot, drop target.
7. Title row on the backdrop: buttons hover with a teal-tinted fill; horizontal tab strip (Vertical tabs off) selection and hover.
8. Agent bar: launch chips, running bar with meter 56 by 6 and three ticks, red above 85 percent.
9. History panel and window: hover is teal, popover corners (18) match the content.
10. Settings: page list selection pill, card padding, toggle (teal track, white thumb), segmented control, buttons, primary button text readable.
11. Menus, tooltips, dialog (title in rounded type, scrim, shadow), both dark and light.
12. Light theme: accent is dark teal and passes contrast on the panel; hairlines are black at 8 percent.
13. Colour theme: a fresh config (no `theme` key) opens with MeowTerm; Settings > Appearance lists MeowTerm first and marks it current.
14. Rename the Ghostty themes folder away: MeowTerm still loads; other themes disappear but nothing breaks.
15. Pick Nord, then Dracula: only colours change; radii, spacing, fonts and row sizes stay. Accent stays teal.
16. Save a theme, restart: it is kept. Use as light and Use as dark with MeowTerm as one half.
