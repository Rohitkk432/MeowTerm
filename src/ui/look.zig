//! Every UI constant in one place: sizes, paddings, radii, font sizes, stroke widths, alphas and
//! durations. The values are the Tuxedo skin (docs/design-system/option-b.html, docs/FINAL-ROADMAP.html section 2.9).
//! Colours are not here: they come from the terminal theme and the teal accent (ui/theme.zig).
//! Sizes that scale with the whole-UI zoom are read through `z()`; the stored values are the 100 percent values.

/// Whole-UI zoom of the display the key window is on (R4). 1 is 100 percent. Set by `ui/zoom.zig`.
pub var scale: f64 = 1;

/// A size at the current zoom.
pub fn z(v: f64) f64 {
    return v * scale;
}

/// Tuxedo radii: chip 8, control 10, panel 14, card 18. Pills are fully round.
pub const radius = struct {
    /// Chips and segmented items.
    pub const chip: f64 = 8;
    /// Rows, fields and buttons.
    pub const control: f64 = 10;
    /// Sidebar, terminal card, settings cards and menus.
    pub const panel: f64 = 14;
    /// Dialogs and popovers.
    pub const card: f64 = 18;
    /// A check box.
    pub const glyph: f64 = 3;
};

/// The Preview / Source switch of the path row.
pub const segment = struct {
    pub const height: f64 = 24;
    pub const padding: f64 = 8;
};

/// Spacing steps: 4, 8, 12, 16, 24 are layout gaps; the half steps stay inside a component.
pub const space = struct {
    pub const xxs: f64 = 2;
    pub const xs: f64 = 4;
    pub const sm: f64 = 6;
    pub const md: f64 = 8;
    pub const lg: f64 = 10;
    pub const xl: f64 = 12;
    pub const xxl: f64 = 14;
    pub const xxxl: f64 = 16;
    pub const xxxxl: f64 = 24;
    /// Window edge to panel, and panel to panel.
    pub const panel_inset: f64 = 8;
};

/// Strokes: 1 pt hairline, 1.5 pt emphasis, 2 pt focus.
pub const stroke = struct {
    pub const hairline: f64 = 1;
    pub const emphasis: f64 = 1.5;
    /// The quote bar.
    pub const quote: f64 = 2;
    /// The corner marks.
    pub const corner_mark: f64 = 1.5;
    /// The sidebar's drop outline and the keyboard focus ring.
    pub const outline: f64 = 2;
    /// Dash pattern of the group drop outline.
    pub const dash_on: f64 = 4;
    pub const dash_off: f64 = 3;
};

/// Font sizes, in points.
pub const font = struct {
    /// The Welcome title.
    pub const display: f64 = 30;
    pub const body: f64 = 13;
    pub const label: f64 = 12;
    pub const caption: f64 = 11;
    /// SwiftUI `title2` on macOS, the settings page title.
    pub const title2: f64 = 17;
    /// The `xmark` symbol, 9 bold.
    pub const glyph_close: f64 = 9;
    /// The emoji mark of a tab and of a group.
    pub const tab_emoji: f64 = 14;
    pub const group_emoji: f64 = 12;
};

/// NSFontWeight values used by symbols and text.
pub const weight = struct {
    pub const regular: f64 = 0;
    pub const medium: f64 = 0.23;
    pub const semibold: f64 = 0.3;
    pub const bold: f64 = 0.4;
};

/// Opacities. `border` and `border_focused` are two-sided: white 7 and 18 percent on a dark theme, black 8 and 20 on a light
/// one; `setLight` switches them with the palette.
pub const alpha = struct {
    /// The hairline: the text colour at 7 percent (dark) or 8 percent (light).
    pub var border: f64 = 0.07;
    /// The strong border; also the visible line of a pane split: 18 percent (dark) or 20 percent (light).
    pub var border_focused: f64 = 0.18;
    /// A dragged row is drawn whole; its ghost at 85 percent.
    pub const dragged_row: f64 = 1;
    pub const drag_ghost: f64 = 0.85;
    /// Row and tab hover: the accent at 7 percent.
    pub const tab_hover: f64 = 0.07;
    /// The folder pill of the launch strip: the text colour at 6 percent.
    pub const pill_rest: f64 = 0.06;
    /// A chip or control at rest: the surface colour at 50 percent.
    pub const chip_rest: f64 = 0.5;
    /// Tool button hover: the surface-hover colour at 60 percent.
    pub const tool_hover: f64 = 0.6;
    /// History, menu and status-item hover: the accent at 12 percent.
    pub const row_hover_window: f64 = 0.12;
    /// The accent line (a keyboard ring, the sash).
    pub const line: f64 = 0.6;
    /// The line along a group's tabs.
    pub const group_line: f64 = 0.85;
    /// Fill of the tab a held tab would group with.
    pub const group_target: f64 = 0.10;
    pub const group_wash: f64 = 0.12;
    pub const disabled: f64 = 0.4;
    /// The selection pill: the accent at 16 percent.
    pub const selected_focused: f64 = 0.16;
    pub const dimmed: f64 = 0.7;
    /// The needs-you cue: the ring's glow, and the pill's fill.
    pub const needs_glow: f64 = 0.55;
    pub const needs_pill: f64 = 0.16;
    pub const unread: f64 = 0.5;
    /// The text colour at 16 percent (the grid's header rule).
    pub const timeline_line: f64 = 0.16;
    /// The accent at 12 percent on a selected grid row.
    pub const grid_selection: f64 = 0.12;
    /// The scrim behind a dialog: black at 40 percent (dark) or 28 percent (light).
    pub var scrim: f64 = 0.40;
};

/// Called when the palette changes: the two-sided strokes and the scrim follow light or dark.
pub fn setLight(light: bool) void {
    alpha.border = if (light) 0.08 else 0.07;
    alpha.border_focused = if (light) 0.20 else 0.18;
    alpha.scrim = if (light) 0.28 else 0.40;
}

/// The CSV grid and the JSON tree; all but the counts are x zoom.
pub const grid = struct {
    pub const row: f64 = 24;
    pub const cell_padding: f64 = 8;
    pub const min_column: f64 = 60;
    pub const max_column: f64 = 280;
    pub const measured_rows: usize = 200;
    pub const edge_hit: f64 = 6;
    pub const sort_glyph: f64 = 8;
    pub const sort_gap: f64 = 4;
    pub const font: f64 = 12;
    pub const json_row: f64 = 22;
    pub const json_open_depth: usize = 2;
};

/// the reference design `Inset.codeBlock` (8 on every side) and `Layout.Markdown.blockGap` (8 above and below a code block).
pub const code_block = struct {
    pub const inset: f64 = 8;
    pub const gap: f64 = 8;
};

/// the reference design `Layout.Viewer` (`Metrics.swift:71-74`, `ImageRenderer.swift:21-25`): the image canvas's margins and the
/// zoom label's fixed box (`Metrics.swift:147`, 44 wide).
pub const viewer = struct {
    pub const canvas_side: f64 = 24;
    pub const canvas_top: f64 = 24;
    pub const canvas_bottom: f64 = 68;
    pub const zoom_label_w: f64 = 44;
};

/// The reference design's Markdown file view at its default chat style (CLI, so Classic metrics, `ChatStyle.textScale` 1, leading 3):
/// `Theme/Markdown.swift:32-57`, `Typography.swift:10,22`, `Metrics.swift:210-216`, `Renderers.swift:42-43`.
pub const markdown = struct {
    pub const body: f64 = 13;
    pub const code: f64 = 12;
    /// h1 to h6.
    pub const heading = [6]f64{ 26, 20, 15, 13, 11, 11 };
    pub const line_spacing: f64 = 3;
    pub const heading_gap: f64 = 16;
    pub const paragraph_gap: f64 = 2;
    pub const list_gap: f64 = 12;
    pub const block_gap: f64 = 8;
    pub const rule_gap: f64 = 6;
    /// The Copy row kept under a code block (`Size.MessageActions.row` and `.button`, `Work.swift:289-292`).
    pub const copy_row: f64 = 22;
    pub const copy_button: f64 = 22;
    /// `ChatColumn.window`: The reference design's file views read the column at `Layout.Window.defaultWidth`, not at the live width.
    pub const window_w: f64 = 880;
    pub const column_top: f64 = 16;
    pub const column_bottom: f64 = 40;
    /// `ChatColumn.fitting`: 24 + (W - 800) x 0.04 clamped to 24...48, whole points, plus 12.
    pub const side_min: f64 = 24;
    pub const side_max: f64 = 48;
    pub const side_slope: f64 = 0.04;
    pub const side_base_w: f64 = 800;
    pub const side_extra: f64 = 12;
    /// `Inset.quote` (4, 8, 4, 8) and `Markdown.quoteIndent` (16): a quote's box is indented 16 from what holds it and
    /// pads its content 4 above and below, 8 at the sides (`Theme/Markdown.swift:66-71`, `MarkdownView.swift:117-120`).
    pub const quote_pad_v: f64 = 4;
    pub const quote_pad_h: f64 = 8;
    pub const quote_indent: f64 = 16;
    /// `Inset.tableCell` (2 on every side) and the 1 pt rule (`Stroke.hairline`) around every cell
    /// (`MarkdownView.swift:262-303`).
    pub const table_cell_pad: f64 = 2;
    pub const table_rule: f64 = 1;
    /// `Motion.copied`: how long the Copy check mark stays (`MarkdownView.swift:176-179`), in milliseconds.
    pub const copied_ms: u64 = 1200;
};

/// the reference design `Size.Media`: an audio file's glyph, the gap between its parts, and the controls' size.
pub const media = struct {
    pub const glyph: f64 = 28;
    pub const gap: f64 = 12;
    pub const controls_w: f64 = 420;
    pub const controls_h: f64 = 40;
};

/// the reference design `Size.Hex.leading`: the hex view's left margin.
pub const hex = struct {
    pub const leading: f64 = 16;
};

/// E1, the floating cards' shadow: opacity on dark and on light, blur radius as Core Animation takes it (half the CSS blur of
/// 24) and how far it falls.
pub const shadow = struct {
    pub const e1_dark: f64 = 0.38;
    pub const e1_light: f64 = 0.14;
    pub const e1_radius: f64 = 12;
    pub const e1_dy: f64 = 10;
};

/// P3: the popup family (context menu, confirm card, popover, usage card, toast, rename field, tooltip, popup buttons).
/// `flat` (the default, setting `popup-style`): a 1 px edge at 14 percent of the text colour, small corners, and a shadow
/// that carries the edge. `classic` is the earlier look (14 / 18 / 10 corners, the 18 percent edge, the 24 pt shadow).
/// Set once per config load (`ghostty/runtime.zig`); the draw code reads it, so a change shows on the next draw.
pub const popup = struct {
    pub var flat: bool = true;
    /// Context menu.
    pub fn menuR() f64 {
        return if (flat) 6 else radius.panel;
    }
    /// Dialog, popover, usage card, toast.
    pub fn cardR() f64 {
        return if (flat) 8 else radius.card;
    }
    /// Buttons, fields, tooltip, menu item hover.
    pub fn ctlR() f64 {
        return if (flat) 5 else radius.control;
    }
    /// The edge: the text colour at this share.
    pub fn edge() f64 {
        return if (flat) 0.14 else alpha.border_focused;
    }
    /// The same for a fixed white edge on the dark cards (usage card, toast).
    pub fn whiteEdge(classic: f64) f64 {
        return if (flat) 0.14 else classic;
    }
    pub fn shadowRadius() f64 {
        return if (flat) 6 else shadow.e1_radius;
    }
    pub fn shadowDy() f64 {
        return if (flat) 4 else shadow.e1_dy;
    }
    pub fn shadowOpacity(light: bool) f32 {
        if (flat) return if (light) 0.14 else 0.28;
        return @floatCast(if (light) shadow.e1_light else shadow.e1_dark);
    }
};

/// The single selection pill, the state dot and the needs-you bar of the sidebar (UI build 2b-B, 2e-B).
pub const sidebar_pill = struct {
    /// Fill of the selected row on a dark theme, as the share of the text colour.
    pub const dark_fill: f64 = 0.10;
    pub const hover: f64 = 0.07;
    pub const dot: f64 = 7;
    pub const bar_w: f64 = 3;
    pub const bar_inset_x: f64 = 1;
    pub const bar_inset_y: f64 = 7;
};

pub const sidebar = struct {
    pub const default_width: f64 = 220;
    pub const min_width: f64 = 160;
    pub const max_width: f64 = 360;
    /// the reference design: icon button 28 + 2 x 6 + 2 x 6.
    pub const collapsed_width: f64 = 52;
    pub const row_h: f64 = 32;
    /// An agent row: the name and one state line, 10 points of padding.
    pub const agent_row_h: f64 = 54;
    /// Space between two rows.
    pub const row_gap: f64 = 3;
    /// Space left and right of a row: the panel inset.
    pub const list_pad: f64 = 8;
    pub const header_h: f64 = 24;
    /// The automatic project heading above a run of tabs.
    pub const heading_h: f64 = 22;
    /// Top bar: 4 above a 28 button.
    pub const strip_h: f64 = 32;
    pub const strip_top: f64 = 1;
    /// The type-to-find field that takes the strip's place while a query is typed.
    pub const find_h: f64 = 28;
    /// Same 30 square as the title row's buttons (`title_row.button`), so the two rows match.
    pub const strip_button: f64 = 30;
    /// The resource pill at the bottom: the gap above it.
    pub const mon_gap: f64 = 6;
    /// Refresh of the readings, in milliseconds.
    pub const mon_interval_ms: u64 = 2000;
    pub const drag_threshold: f64 = 4;
    /// Mark box of a tab and where it starts in the row.
    pub const mark_x: f64 = 12;
    /// the reference design `Size.logoTab` (14): the `terminal` symbol, set in `Chrome.body` (13), sits in this box.
    pub const mark_box: f64 = 14;
    pub const mark_symbol: f64 = 13;
    /// An emoji mark is drawn in a box 2 larger (`Size.logoTab + 2`, WorkspaceView.swift:1810).
    pub const mark_emoji_box: f64 = 16;
    pub const mark_gap: f64 = space.md;
    /// A group member's row is indented by this much.
    pub const member_indent: f64 = 10;
    /// Close mark: the drawn frame, the hit width and where its centre sits from the row's right edge.
    pub const close_box: f64 = 18;
    pub const close_hit: f64 = 24;
    pub const close_from_right: f64 = 15;
    pub const header_pad: f64 = 8;
    pub const header_gap: f64 = 6;
    pub const chevron_box: f64 = 10;
    pub const chevron_symbol: f64 = 12;
    pub const group_mark_box: f64 = 14;
    pub const group_dot: f64 = 8;
    /// the reference design `TabGroupTheme.point`: the working dot of a folded group.
    pub const point: f64 = 6;
    /// A terminal row shows its git branch only when the title has at least this much room, and gives the branch at most this share of it.
    pub const git_min_row: f64 = 150;
    pub const git_max_share: f64 = 0.4;
    /// the reference design `Size.Editor.tabDirty`: the unsaved dot where the close mark is.
    pub const tab_dirty: f64 = 8;
    /// An agent row's lines: the centres of the name and of the state line from the row top, whole points.
    pub const agent_name_y: f64 = 18;
    pub const agent_line1_y: f64 = 37;
    /// The needs-you pill: height, side padding, and the ring's glow radius around the row.
    pub const pill_h: f64 = 16;
    pub const pill_pad: f64 = 6;
    pub const glow_blur: f64 = 14;
    /// The model's name after a tab's name needs at least this much room.
    pub const model_min_w: f64 = 48;
    /// The working cue: three dots of this size, this far apart, 1.2 s loop with a 150 ms stagger.
    pub const paw_dot: f64 = 4;
    pub const paw_gap: f64 = 3;
    pub const paw_loop_ms: u64 = 1200;
    pub const paw_stagger_ms: u64 = 150;
    pub const paw_min_alpha: f64 = 0.25;
    /// The cue under Reduce Motion.
    pub const paw_still_alpha: f64 = 0.6;
    /// The count chip beside a folded group's name, and on the collapsed rail.
    pub const chip_h: f64 = 14;
    pub const chip_pad: f64 = 5;
    /// The line along a group's tabs: width, x from the row's left edge and the inset above and below.
    pub const group_line_w: f64 = 2;
    pub const group_line_x: f64 = 6;
    pub const group_line_inset: f64 = 4;
    pub const badge: f64 = 6;
    pub const badge_dx: f64 = 5;
    pub const badge_dy: f64 = -5;
    /// Same glyph size as the title row (`title_row.symbol`).
    pub const strip_symbol: f64 = 13;
    /// The line between the sidebar and the content: one hairline.
    pub const divider: f64 = stroke.hairline;
    /// R1 calm row: the height of every tab row, the brand tile and the gap after it.
    pub const calm_row_h: f64 = 46;
    pub const calm_tile: f64 = 28;
    pub const calm_pad: f64 = 8;
    pub const calm_gap: f64 = 9;
};

/// The bottom status bar (UI build 2c-B): a thin bar across the window with the agent counts.
pub const status_bar = struct {
    pub const h: f64 = 24;
    /// B1: the slim bar.
    pub const calm_h: f64 = 22;
    pub const pad: f64 = 12;
    pub const dot: f64 = 7;
    pub const gap: f64 = 8;
    pub const block_pad: f64 = 8;
    pub const block_h: f64 = 18;
};

/// The 40 point title row across the window (M1), after Metrics.swift:90-93.
pub const title_row = struct {
    pub const h: f64 = 40;
    pub const min_h: f64 = 28;
    /// The traffic lights take this much at the left; 10 in full screen.
    pub const lights_inset: f64 = 82;
    pub const lights_inset_full: f64 = 10;
    /// the reference design `tabHeight` = `min(Size.tab, max(height, 30))` = 30: the title-row buttons are 30 square.
    pub const button: f64 = 30;
    /// `Chrome.bodyMedium`: 13, medium.
    pub const symbol: f64 = 13;
    /// `.padding(.trailing, Space.md)` (WorkspaceView.swift:442).
    pub const pad: f64 = 8;
    /// From this window width Stay Awake and History carry a text label; narrower, they are icons only.
    pub const label_min_w: f64 = 700;
    /// A labelled button: padding at each side, and the gap between its symbol and its text.
    pub const label_pad: f64 = 8;
    pub const label_gap: f64 = 4;
    /// The "waiting" chip: height and side padding.
    pub const chip_h: f64 = 22;
    pub const chip_pad: f64 = 10;
};

/// Haptic patterns (NSHapticFeedbackManager): alignment, level change, generic.
pub const haptic = struct {
    pub const alignment: i64 = 1;
    pub const level_change: i64 = 2;
    pub const generic: i64 = 0;
};

/// Whole-UI zoom, after Shared/Theme/Zoom.swift.
pub const zoom = struct {
    pub const min: f64 = 0.6;
    pub const max: f64 = 2.5;
    pub const step: f64 = 0.1;
};

pub const timing = struct {
    /// Hold a dragged tab over another this long to group them.
    pub const dwell_ms: u64 = 300;
};

pub const split = struct {
    /// The visible line between two panes: one hairline.
    pub const gap: f64 = stroke.hairline;
    /// Extra pointer area on each side of the line.
    pub const grab: f64 = 3;
    /// Neither side of a split gets less than this share.
    pub const min_ratio: f64 = 0.1;
    /// The caption strip above a pane of a split, and the tab height under which it is not drawn.
    pub const caption_h: f64 = 18;
    pub const caption_min_tab_h: f64 = 320;
    /// The underline of the active pane's caption.
    pub const caption_underline: f64 = 1.5;
};

pub const window = struct {
    pub const min_w: f64 = 360;
    pub const min_h: f64 = 300;
    pub const default_w: f64 = 880;
    pub const default_h: f64 = 760;
};

/// The theme picker, now the Appearance page of the settings window (SettingsView.swift ThemeSettings).
pub const picker = struct {
    pub const pad: f64 = space.xxxl;
    /// the reference design `Size.Settings.card`: the minimum card width of the adaptive grid.
    pub const card_min: f64 = 176;
    /// the reference design `Size.Settings.cardPreview`.
    pub const card_preview: f64 = 64;
    pub const card_footer: f64 = 32;
    pub const grid_gap: f64 = space.lg;
    /// the reference design `Size.Settings.swatch` and `.dot`.
    pub const swatch: f64 = 22;
    pub const dot: f64 = 8;
    pub const current_h: f64 = 56;
    /// The app icon row: a square tile per icon with its name under it.
    pub const icon_tile: f64 = 72;
    pub const icon_label_h: f64 = 20;
    pub const search_h: f64 = 28;
    pub const section_gap: f64 = space.xl;
    pub const symbol: f64 = 11;
};

/// The settings window, after Settings/SettingsView.swift and Shared/Theme/Settings.swift.
pub const settings = struct {
    pub const w: f64 = 900;
    pub const h: f64 = 620;
    pub const list_w: f64 = 200;
    pub const list_row_h: f64 = 30;
    pub const list_symbol: f64 = 14;
    pub const detail_pad: f64 = space.xxxl;
    pub const detail_gap: f64 = space.xl;
    pub const card_radius: f64 = radius.panel;
    pub const row_pad_x: f64 = space.xxl;
    pub const row_pad_y: f64 = space.xl;
    pub const row_gap: f64 = space.xl;
    pub const control_w: f64 = 220;
    /// The Choose button of a folder row (its width; the Clear button beside it is `button_h` square).
    pub const choose_w: f64 = 68;
    pub const toggle_w: f64 = 38;
    pub const action_w: f64 = 110;
    /// The folder row's path field reaches this far left of the control column.
    pub const folder_extra: f64 = 40;
    pub const shortcut_row_h: f64 = 40;
    pub const shortcut_key_w: f64 = 160;
    pub const row_h: f64 = 44;
    pub const note_row_h: f64 = 52;
    pub const card_title_h: f64 = 22;
    pub const header_h: f64 = 56;
    /// Save bar: 10 above and below a 22 control, 16 at the sides.
    pub const bar_h: f64 = 42;
    pub const bar_pad_x: f64 = space.xxxl;
    pub const button_w: f64 = 80;
    pub const button_h: f64 = 26;
    pub const restore_h: f64 = 32;
    pub const logo: f64 = 56;
};

/// The agent bar's launch buttons, chips and icon buttons: one height for every
/// control in the row, in both states, centred in the bar. Chips and launch buttons share `radius.control`.
pub const agent_bar = struct {
    pub const height: f64 = 32;
    pub const control_h: f64 = 22;
    pub const gap: f64 = space.sm;
    pub const pad: f64 = space.xl;
    pub const launch_menu_w: f64 = 110;
    pub const mark: f64 = 13;
    pub const mark_x: f64 = 14;
    pub const label_x: f64 = 28;
    /// A chip: padding, symbol, gap, chevron.
    pub const chip_pad: f64 = space.md;
    pub const chip_gap: f64 = space.sm;
    pub const chip_icon: f64 = 12;
    pub const chip_chev: f64 = 10;
    /// Launch button: mark, label and the room around them.
    pub const launch_extra: f64 = 46;
    /// Right padding after an agent chip's name, and the width of its chevron part.
    pub const launch_pad_r: f64 = space.lg;
    pub const launch_chev_w: f64 = 22;
    /// The folder pill: padding, folder glyph. The Continue chip: padding, shortest and longest width.
    pub const folder_pad: f64 = space.md;
    pub const folder_glyph: f64 = 12;
    pub const cont_pad: f64 = space.md;
    pub const cont_min: f64 = 96;
    pub const cont_max: f64 = 280;
    /// The context meter: label box, bar, bar thickness, percent box.
    pub const ctx_label_w: f64 = 52;
    pub const ctx_bar_x: f64 = 54;
    pub const ctx_bar_w: f64 = 56;
    pub const ctx_bar_h: f64 = 6;
    /// Whisker ticks on the meter at these shares of its width.
    pub const ctx_ticks = [3]f64{ 0.25, 0.5, 0.75 };
    pub const ctx_pct_w: f64 = 30;
    /// The ring that pulses once when the context crosses the danger line, in milliseconds.
    pub const pulse_ms: f64 = 400;
    pub const ctx_pct_gap: f64 = space.sm;
    /// The "Queued" tag.
    pub const queue_h: f64 = 16;
    pub const queue_pad: f64 = space.md;
    /// The session id's copy glyph box, and the meters' left inset.
    pub const session_copy_w: f64 = 30;
    pub const meters_inset: f64 = space.lg;
};

/// Alerts, confirms and prompts (the reference design shows these as macOS alerts: a bold 13 pt title, 12 pt secondary
/// text, buttons at the trailing edge with the default one solid as `ui/draw.zig` `button`).
pub const dialog = struct {
    pub const pad: f64 = 20;
    pub const width: f64 = 380;
    pub const title_h: f64 = 22;
    /// Title to body.
    pub const title_gap: f64 = 6;
    /// Between the body, a list, a field and a check box.
    pub const gap: f64 = 12;
    /// Last content to the button row.
    pub const buttons_gap: f64 = 18;
    pub const field_h: f64 = 24;
    pub const field_pad: f64 = space.md;
    /// Body line, list line, check box row and box, and the list's cap.
    pub const line_h: f64 = 16;
    pub const list_line: f64 = 14;
    pub const list_max_h: f64 = 220;
    pub const check_h: f64 = 18;
    pub const check_box: f64 = 14;
    pub const check_glyph: f64 = 9;
    pub const button_h: f64 = 28;
    pub const button_gap: f64 = space.md;
    pub const button_pad: f64 = space.xxxl;
    pub const button_min_w: f64 = 72;
};

/// The history panel and modal rows and chips.
/// The notifications centre: a popover under the bell in the title row.
pub const notifications = struct {
    pub const width: f64 = 340;
    pub const row_h: f64 = 48;
    pub const header_h: f64 = 36;
    pub const max_rows: usize = 8;
    /// The empty list's height.
    pub const empty_h: f64 = 84;
    /// The unseen dot and the kind marker.
    pub const dot: f64 = 8;
    /// Centres of the two text lines of a row, from its top.
    pub const line1_y: f64 = 16;
    pub const line2_y: f64 = 34;
    /// The Clear button in the header.
    pub const clear_h: f64 = 24;
};

pub const history = struct {
    /// Text padding of the detail strip's buttons.
    pub const chip_pad: f64 = space.lg;
    pub const logo: f64 = 13;
    /// Logo to title: `Space.md`.
    pub const logo_gap: f64 = space.md;
    /// the reference design `Inset.search`: 8 above and below the search well's content.
    pub const search_v: f64 = 8;
    /// Above the title and below the second line of a row: two lines make a 44 pt row.
    pub const row_pad_v: f64 = 7;
    /// Gap between the pieces of the second line, and the chip of the matching word.
    pub const meta_gap: f64 = space.md;
    /// The checkbox symbol (`checkmark.square.fill`, `Chrome.body`) takes about this much.
    pub const checkbox: f64 = 14;
    /// the reference design `Size.iconButtonSmall`: the modal's close button.
    pub const close_box: f64 = 26;
    /// The modal's folder column.
    pub const folder_col: f64 = 104;
    /// Trailing edge of a panel row: 10, or 4 while the row's actions show.
    pub const trailing: f64 = space.lg;
    pub const trailing_actions: f64 = space.xs;
};

/// The Welcome window (R2), after Metrics.swift:46-62.
pub const tooltip = struct {
    /// Not a the reference design value: the pointer gap, padding and widest line.
    pub const gap: f64 = space.xxl;
    pub const pad_x: f64 = space.lg;
    pub const pad_y: f64 = space.sm;
    pub const max_w: f64 = 320;
    /// Line box around the caption text.
    pub const line_extra: f64 = space.xs;
};

pub const welcome = struct {
    pub const w: f64 = 480;
    pub const content_w: f64 = 380;
    pub const pad_v: f64 = 48;
    pub const gap: f64 = 28;
    pub const min_h: f64 = 360;
    pub const mark: f64 = 56;
    pub const recent_pitch: f64 = 32;
    pub const recent_rows: usize = 5;
    /// the reference design `SubtleButtonStyle` full size: 13 medium with `Inset.control` (6 and 12) hugs its label, 28 tall.
    pub const button_h: f64 = 28;
    pub const button_pad_x: f64 = space.xl;
    pub const button_icon: f64 = 13;
    /// The `folder` symbol's advance at 13 pt and SwiftUI `Label`'s gap, read off the reference design's 136 pt button
    /// (WelcomeView.swift:35-40 in the E2E capture: icon 13 in from the edge, text 11 after the icon).
    pub const button_icon_box: f64 = 16;
    pub const button_icon_gap: f64 = space.lg;
    /// The mark's glyph inside MeowTerm-logo.svg's 1024 square: y 110 to 850 (the reference design's `BrandMark` is cropped
    /// to its glyph, 56 high, with no tile behind it).
    pub const logo_glyph_top: f64 = 110;
    pub const logo_glyph_h: f64 = 740;
    /// Mark to title: the mark's `padding(.bottom, Space.lg)` plus the stack's `Space.sm`.
    pub const mark_gap: f64 = space.lg + space.sm;
    /// Title to subtitle: the stack's `Space.sm`.
    pub const title_gap: f64 = space.sm;
    pub const title_h: f64 = 36;
    /// `Chrome.body` (13 pt) is one 16 pt line.
    pub const line_h: f64 = 16;
    pub const recent_head_h: f64 = 14;
    /// "Recent" to the first row: its `padding(.bottom, Space.xxs)` and the stack's `Space.xs`.
    pub const recent_head_gap: f64 = space.xxs + space.xs;
    /// The reference design's Welcome window keeps the standard title bar (28 pt) above its content; MeowTerm's draws under a
    /// transparent one, so the content starts this far down and the window is this much taller (388 with one row).
    pub const titlebar: f64 = 28;
};

/// The group editing popover, after TabGroupTheme.swift:32-44.
pub const group_popup = struct {
    pub const w: f64 = 250;
    pub const field_h: f64 = 28;
    pub const swatch: f64 = 16;
    pub const ring: f64 = 3;
    pub const row_h: f64 = 28;
    pub const emoji_chip_w: f64 = 32;
    pub const image_chip_w: f64 = 64;
    pub const none_chip_w: f64 = 48;
    pub const fetch_chip_w: f64 = 56;
};

/// The bottom terminal panel, after the reference design's `Layout.Terminal` (Terminal/TerminalPanel.swift:277-290).
pub const panel = struct {
    pub const default_h: f64 = 240;
    pub const default_fraction: f64 = 0.4;
    pub const min_h: f64 = 120;
    /// The tab content above the panel keeps at least this much.
    pub const content_min_h: f64 = 120;
    pub const header_h: f64 = 32;
    /// The rename field, the "Exited" box and the rule before Close, in the header.
    pub const rename_h: f64 = 22;
    pub const exited_w: f64 = 80;
    pub const rule_h: f64 = 18;
    pub const list_w: f64 = 150;
    /// the reference design `Layout.Explorer.sashHit`: the strip the sash grabs.
    pub const sash_grab: f64 = 6;
    /// the reference design `Size.iconButton`.
    pub const button: f64 = 28;
    pub const symbol: f64 = 12;
    /// A row of the shell list is `row_h - 2` (an icon button, 28) tall, 2 apart.
    pub const row_h: f64 = 30;
};

const std = @import("std");

/// R6 board.
pub const board = struct {
    /// A section's header (name, + and the menu).
    pub const header: f64 = 28;
    /// Between a section's edge and its tiles.
    pub const inset: f64 = 8;
    /// A tile's header: the move handle, its title and its menu.
    pub const tile_header: f64 = 30;
    pub const header_button: f64 = 22;
    pub const slot_button: f64 = 22;
    /// A section's colour swatch before its name.
    pub const swatch: f64 = 8;
    pub const slot_dash_on: f64 = stroke.dash_on;
    pub const slot_dash_off: f64 = stroke.dash_off;
    /// Density steps: under `chip_below` tall a tile is a chip of `chip`; at least
    /// `full_w` by `full_h` it is full; else a card whose height step is `card`.
    pub const chip: f64 = 30;
    pub const chip_below: f64 = 64;
    pub const card: f64 = 96;
    pub const full_w: f64 = 420;
    pub const full_h: f64 = 300;
    /// A tile is never narrower than this (its height never under `chip`).
    pub const tile_min_w: f64 = 140;
    /// A divider pulls to a snap point this close; the keyboard moves a boundary by `key_step`.
    pub const snap_pull: f64 = 8;
    pub const key_step: f64 = 32;
    /// A drop on a tile's outer ring splits it; its middle half swaps. Top and bottom bands are at least `drop_band`.
    pub const drop_edge: f64 = 0.25;
    pub const drop_band: f64 = 12;
    /// A tile dragged to the tab's left, right or bottom edge makes a new section there.
    pub const tab_edge: f64 = 12;
    /// Layout steps kept for undo.
    pub const undo_depth: usize = 100;
    /// A header drag starts after this many points.
    pub const drag_start: f64 = 4;
    /// The grip at a tile divider's middle: 6 across the line, 28 along it.
    pub const grip_across: f64 = 6;
    pub const grip_along: f64 = 28;
};

/// R5 explorer.
pub const explorer = struct {
    pub const width: f64 = 260;
    pub const min_width: f64 = 180;
    pub const max_width: f64 = 480;
    /// Under this window width the explorer floats over the content.
    pub const overlay_below: f64 = 700;
    pub const header: f64 = 34;
    pub const header_inset: f64 = 10;
    pub const header_button: f64 = 22;
    pub const sash_hit: f64 = 6;
    pub const row: f64 = 22;
    pub const indent: f64 = 12;
    pub const leading: f64 = 8;
    pub const chevron_box: f64 = 16;
    pub const icon: f64 = 14;
    pub const icon_gap: f64 = 6;
    pub const trailing: f64 = 10;
    pub const row_inset: f64 = 4;
    /// the reference design `Size.Tree.letterBox`: the git letter's box, and the step it takes (plus the 8 gap before the next).
    pub const letter_box: f64 = 14;
};

/// R5 editor.
pub const editor = struct {
    pub const line: f64 = 18;
    pub const gutter_leading: f64 = 16;
    pub const gutter_trailing: f64 = 12;
    pub const gutter_digits: usize = 3;
    pub const change_bar: f64 = 3;
    /// The " ⋯ " chip after a folded line, and its gap.
    pub const fold_chip_w: f64 = 22;
    pub const fold_chip_h: f64 = 14;
    pub const fold_chip_gap: f64 = 4;
    pub const text_inset_top: f64 = 6;
    pub const text_inset_leading: f64 = 4;
    pub const path_row: f64 = 26;
    pub const path_inset: f64 = 12;
    /// the reference design `Crumb`: 4 across and 2 up and down inside its hover fill; 4 between box, chevron and box.
    pub const crumb_pad_x: f64 = space.xs;
    pub const crumb_pad_y: f64 = space.xxs;
    pub const crumb_chevron: f64 = 8;
    pub const crumb_sep: f64 = space.xs + crumb_chevron + space.xs;
    pub const crumb_min: f64 = 24;
    pub const crumb_icon: f64 = 14;
    /// the reference design `Chrome.foldChevron`.
    pub const fold_chevron: f64 = 9;
    pub const status_row: f64 = 22;
    pub const status_inset: f64 = 10;
    pub const font_size: f64 = 12;
    /// Theme.Editor opacities.
    pub const current_line: f64 = 0.04;
    pub const selection: f64 = 0.30;
    pub const bracket: f64 = 0.30;
    pub const find_match: f64 = 0.22;
    /// Theme.Editor.findCurrent.
    pub const find_current: f64 = 0.45;
    /// Go to File.
    pub const quick_w: f64 = 560;
    pub const quick_field: f64 = 36;
    pub const quick_row: f64 = 26;
    pub const quick_rows: usize = 12;
    /// The editor's find bar.
    pub const find_w: f64 = 360;
    pub const find_margin: f64 = 12;
    pub const find_toggle: f64 = 20;
    pub const find_btn: f64 = 26;
    pub const find_pad_x: f64 = 8;
    pub const find_pad_y: f64 = 6;
    pub const find_frame_h: f64 = 38;
};

/// R7 horizontal tab strip.
pub const strip = struct {
    pub const tab_min: f64 = 48;
    pub const tab_max: f64 = 220;
    /// Narrower than this, tabs show their names' first letters.
    pub const tab_named: f64 = 90;
    pub const tab_letters: f64 = 72;
    pub const name_max: f64 = 160;
    /// `»N` after a strip that scrolls.
    pub const overflow: f64 = 36;
    /// The soft edge of the strip on a side with tabs past it.
    pub const fade: f64 = 20;
    pub const gap: f64 = 4;
    pub const tab_h: f64 = 30;
    pub const close_box: f64 = 18;
    /// the reference design `TabItem.select`: the leading padding of a tab's content by label mode (`name` xl, `letters` md, `mark` sm) and
    /// the gap from the mark to the text (`name` md, `letters` sm). The × box (`close_box`) ends at the tab's edge.
    pub const lead_name: f64 = space.xl;
    pub const lead_letters: f64 = space.md;
    pub const lead_mark: f64 = space.sm;
    pub const gap_name: f64 = space.md;
    pub const gap_letters: f64 = space.sm;
    /// A group's chip without its name.
    pub const dot_chip: f64 = 22;
    pub const group_line: f64 = 2;
};

/// The shape tokens of the skin: radii, spacing, strokes, type sizes and the main component sizes. A colour theme never
/// changes any of them; `theme.zig` tests that.
pub fn skinSnapshot() [20]f64 {
    return .{
        radius.chip,       radius.control,  radius.panel,        radius.card,       space.xs,         space.md,
        space.xxxxl,       space.panel_inset, stroke.hairline,   stroke.outline,    font.body,        font.title2,
        sidebar.row_h,     sidebar.row_gap, sidebar.list_pad,    agent_bar.height,  settings.row_pad_x, dialog.width,
        tooltip.pad_x,     title_row.h,
    };
}

test "sidebar tokens are the Tuxedo values" {
    const e = std.testing.expectEqual;
    try e(@as(f64, 220), sidebar.default_width);
    try e(@as(f64, 160), sidebar.min_width);
    try e(@as(f64, 360), sidebar.max_width);
    try e(@as(f64, 52), sidebar.collapsed_width); // row 2
    try e(@as(f64, 32), sidebar.row_h); // row 3
    try e(@as(f64, 3), sidebar.row_gap); // row 3a
    try e(@as(f64, 8), sidebar.list_pad); // row 3b: the panel inset
    try e(@as(f64, 24), sidebar.header_h); // row 4
    try e(@as(f64, 32), sidebar.strip_h); // row 5
    try e(@as(f64, 10), radius.control); // row 6
    try e(@as(f64, 12), sidebar.mark_x); // row 12
    try e(@as(f64, 14), sidebar.mark_box); // Size.logoTab
    try e(@as(f64, 16), sidebar.mark_emoji_box);
    try e(@as(f64, 13), sidebar.mark_symbol); // Chrome.body
    try e(@as(f64, 1), sidebar.divider);
    try e(@as(f64, 1), split.gap);
    try e(@as(f64, 1), stroke.hairline);
    try e(@as(f64, 18), sidebar.close_box); // row 14
    try e(@as(f64, 24), sidebar.close_hit); // row 15
    try e(@as(f64, 12), font.label); // row 17, 19: group name and count are 12
    try e(@as(f64, 8), sidebar.group_dot); // row 18
    try e(@as(f64, 14), sidebar.group_mark_box);
    try e(@as(f64, 880), window.default_w); // row 21
    try e(@as(f64, 760), window.default_h);
    try e(@as(f64, 40), title_row.h); // row 22
    try e(@as(f64, 82), title_row.lights_inset);
    try e(@as(f64, 2), sidebar.group_line_w); // row 23
    try e(@as(f64, 6), sidebar.group_line_x);
    try e(@as(f64, 4), sidebar.group_line_inset);
    try e(@as(f64, 0.85), alpha.group_line);
    try e(@as(f64, 1.5), stroke.emphasis); // row 25
    try e(@as(f64, 2), stroke.outline); // row 26
    try e(@as(f64, 0.85), alpha.drag_ghost); // row 28
    try e(@as(f64, 1), alpha.dragged_row);
    try e(@as(f64, 6), sidebar.badge); // row 33
    try e(@as(f64, 22), picker.swatch); // row 35
    try e(@as(f64, 8), picker.dot); // row 36
    try e(@as(f64, 16), picker.pad); // row 37
    try e(@as(f64, 12), picker.section_gap);
    try e(@as(f64, 32), picker.card_footer); // row 39
    try e(@as(f64, 42), settings.bar_h); // row 38
    try e(@as(f64, 0.07), alpha.tab_hover); // row 8
    setLight(false);
    try e(@as(f64, 0.07), alpha.border); // row 30
    setLight(true);
    try e(@as(f64, 0.08), alpha.border);
    setLight(false);
}

test "settings and welcome sizes are the reference design's" {
    try std.testing.expectEqual(@as(f64, 900), settings.w);
    try std.testing.expectEqual(@as(f64, 620), settings.h);
    try std.testing.expectEqual(@as(f64, 200), settings.list_w);
    try std.testing.expectEqual(@as(f64, 220), settings.control_w);
    try std.testing.expectEqual(@as(f64, 480), welcome.w);
    try std.testing.expectEqual(@as(f64, 380), welcome.content_w);
    try std.testing.expectEqual(@as(f64, 250), group_popup.w);
}

test "z scales a size by the zoom" {
    defer scale = 1;
    try std.testing.expectEqual(@as(f64, 32), z(sidebar.row_h));
    scale = 1.5;
    try std.testing.expectEqual(@as(f64, 48), z(sidebar.row_h));
}

test "popup tokens: flat is the small-radius family, classic is the earlier one" {
    const was = popup.flat;
    defer popup.flat = was;
    popup.flat = true;
    try std.testing.expectEqual(@as(f64, 6), popup.menuR());
    try std.testing.expectEqual(@as(f64, 8), popup.cardR());
    try std.testing.expectEqual(@as(f64, 5), popup.ctlR());
    try std.testing.expectEqual(@as(f64, 0.14), popup.edge());
    try std.testing.expectEqual(@as(f32, 0.28), popup.shadowOpacity(false));
    popup.flat = false;
    try std.testing.expectEqual(radius.panel, popup.menuR());
    try std.testing.expectEqual(radius.card, popup.cardR());
    try std.testing.expectEqual(radius.control, popup.ctlR());
    try std.testing.expectEqual(alpha.border_focused, popup.edge());
    try std.testing.expectEqual(@as(f64, 10), popup.shadowDy());
}
