package ui

// The look the tools share: one accent colour on near-black, a crisp
// monospace system font, raygui styled to match. Contrast first, checked
// against WCAG: text on the background at least 7:1, values and borders
// above 4.5:1, disabled controls still readable instead of grey. Each tool
// brings its own palette (OzoneUV blue, TileIT amber) as its Dark theme,
// plus a Light one, and artists re-colour either with theme files
// (themefile.odin).
//
// Immediate-mode UI keeps its state in package variables (the current
// theme, the font, the slider being dragged). This package is the one
// exception to Aftermath's no-global-state rule (DESIGN.md §4): it runs on
// the GUI thread only.
//
// Taken from OzoneUV's theme.odin (2026-12-04), which now uses it.

import "core:strings"
import rl "vendor:raylib"

// The colours and sizes every tool has. A tool with more (OzoneUV's seam
// and view colours) makes its own struct starting with `using base: Theme`
// and registers it (theme_register).
Theme :: struct {
	background:      rl.Color, // window background
	panel:           rl.Color, // controls and the views' background
	panel_hover:     rl.Color, // control under the mouse, tooltips
	text:            rl.Color, // text, active choice fill
	text_bright:     rl.Color, // hover text, values
	border:          rl.Color, // borders, section titles
	text_dim:        rl.Color, // disabled text, hints
	line_dim:        rl.Color, // disabled borders, rules
	text_on_text:    rl.Color, // text on an active (filled) choice
	font_size:       f32, // UI text (px)
	small_size:      f32, // view titles, hints, notes
	row_height:      f32, // one settings line
	panel_width:     f32, // the settings panel's default width
	font:            string, // a .ttf/.otf file; empty: a monospace system font
	panel_image:     string, // a picture behind the settings panel (relative: to the theme file); empty: none
	panel_image_dim: f32, // how much the panel's colour covers it, 0..1
}

// The current theme's colours and sizes (copies of `theme`'s fields, for
// short names). Set by theme_set.
ACCENT, ACCENT_BRIGHT, ACCENT_MID, ACCENT_DIM, ACCENT_DARK: rl.Color // text, hover text, borders, disabled text, disabled borders
PANEL, PANEL_HOVER, BLACK: rl.Color // control background, under the mouse, window background
WHITE :: rl.Color{255, 255, 255, 255}

FONT_SIZE: f32 = 18
ROW_H: f32 = 27
SMALL_SIZE: f32 = 15 // view titles, hints, notes
ROW_STEP: f32 = 29
GAP :: f32(10) // between controls on a line

// The base part of the current theme (the tool's whole theme is its own
// variable, kept in step: theme_register).
theme: Theme

ui_font: rl.Font
ui_font_loaded: bool
@(private = "file") font_loaded_size: f32
@(private = "file") font_loaded_name: string
@(private = "file") font_loaded_lang: int

@(private)
col :: proc(c: rl.Color) -> i32 { return i32(rl.ColorToInt(c)) }

// Makes the theme `t` points to current (the tool's registered struct):
// copies it into the tool's variable and the colours and sizes above,
// reloads the font if its file or size changed, sets raygui's style.
theme_set :: proc(t: rawptr) {
	k := &theme_kind
	cur := (^Theme)(k.current)
	src := (^Theme)(t)
	font, image := strings.clone(src.font), strings.clone(src.panel_image)
	delete(cur.font); delete(cur.panel_image)
	if t != k.current do copy(([^]u8)(k.current)[:k.size], ([^]u8)(t)[:k.size])
	cur.font, cur.panel_image = font, image
	theme = cur^
	ACCENT, ACCENT_BRIGHT, ACCENT_MID, ACCENT_DIM, ACCENT_DARK = cur.text, cur.text_bright, cur.border, cur.text_dim, cur.line_dim
	PANEL, PANEL_HOVER, BLACK = cur.panel, cur.panel_hover, cur.background
	FONT_SIZE, ROW_H, SMALL_SIZE = cur.font_size, cur.row_height, cur.small_size
	ROW_STEP = ROW_H + 2
	theme_apply()
}

theme_apply :: proc() {
	// A crisp monospace system font if there is one (or the theme's, or the
	// language's), with letters it lacks from other system fonts (fonts.odin);
	// the built-in pixel font otherwise.
	if !ui_font_loaded || font_loaded_size != FONT_SIZE || font_loaded_name != theme.font || font_loaded_lang != lang_version {
		font_loaded_lang = lang_version
		if ui_font_loaded do rl.UnloadFont(ui_font)
		ui_font_loaded = false
		delete(font_loaded_name)
		font_loaded_name = strings.clone(theme.font)
		font_loaded_size = FONT_SIZE
		names := make([dynamic]string, context.temp_allocator)
		// The language's own font, then the theme's, then a monospace system font;
		// letters they lack come from system fonts for their script (fonts.odin).
		if lang_font != "" do append(&names, lang_font)
		if theme.font != "" do append(&names, theme.font)
		when ODIN_OS == .Windows {
			append(&names, "C:/Windows/Fonts/CascadiaMono.ttf", "C:/Windows/Fonts/consolab.ttf", "C:/Windows/Fonts/consola.ttf")
		} else when ODIN_OS == .Darwin {
			append(&names, "/System/Library/Fonts/Supplemental/Andale Mono.ttf", "/System/Library/Fonts/Supplemental/Courier New Bold.ttf")
		} else {
			append(&names, "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
				"/usr/share/fonts/dejavu-sans-mono-fonts/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf")
		}
		if f, ok := build_ui_font(names[:], ui_fallback_fonts(), ui_letters(), i32(FONT_SIZE * 2)); ok {
			ui_font = f
			ui_font_loaded = true
			rl.SetTextureFilter(ui_font.texture, .BILINEAR)
		}
		if !ui_font_loaded do ui_font = rl.GetFontDefault()
		rl.GuiSetFont(ui_font)
	}

	S :: proc(p: rl.GuiControlProperty, v: i32) { rl.GuiSetStyle(.DEFAULT, i32(p), v) }
	D :: proc(p: rl.GuiDefaultProperty, v: i32) { rl.GuiSetStyle(.DEFAULT, i32(p), v) }
	S(.BORDER_COLOR_NORMAL, col(ACCENT_MID))
	S(.BASE_COLOR_NORMAL, col(PANEL))
	S(.TEXT_COLOR_NORMAL, col(ACCENT))
	S(.BORDER_COLOR_FOCUSED, col(ACCENT_BRIGHT))
	S(.BASE_COLOR_FOCUSED, col(PANEL_HOVER))
	S(.TEXT_COLOR_FOCUSED, col(ACCENT_BRIGHT))
	S(.BORDER_COLOR_PRESSED, col(ACCENT))
	S(.BASE_COLOR_PRESSED, col(ACCENT))
	S(.TEXT_COLOR_PRESSED, col(theme.text_on_text))
	S(.BORDER_COLOR_DISABLED, col(ACCENT_DARK))
	S(.BASE_COLOR_DISABLED, col(BLACK))
	S(.TEXT_COLOR_DISABLED, col(ACCENT_DIM))
	S(.BORDER_WIDTH, 1)
	D(.TEXT_SIZE, i32(FONT_SIZE))
	D(.TEXT_SPACING, 0)
	D(.LINE_COLOR, col(ACCENT_MID))
	D(.BACKGROUND_COLOR, col(BLACK))
	// Slider: a solid bar on black reads better than a thin handle.
	rl.GuiSetStyle(.SLIDER, i32(rl.GuiSliderProperty.SLIDER_WIDTH), 12)
	rl.GuiSetStyle(.TOGGLE, i32(rl.GuiToggleProperty.GROUP_PADDING), 3)
	rl.GuiSetStyle(.CHECKBOX, i32(rl.GuiCheckBoxProperty.CHECK_PADDING), 3)
}

theme_unload :: proc() {
	if ui_font_loaded do rl.UnloadFont(ui_font)
	ui_font_loaded = false
}

// ---------------------------------------------------------------------------
// Text

// Text is kept in reading order everywhere and put into display order only
// here, when measured or drawn (right-to-left runs, Arabic letter forms:
// bidi.odin), so file names and filled-in values show right too.
text_width :: proc(text: string, size: f32 = FONT_SIZE) -> f32 {
	if needs_shaping(text) do return shape_width(text, size) // Devanagari: shape.odin
	return rl.MeasureTextEx(ui_font, strings.clone_to_cstring(display_text(text), context.temp_allocator), size, 0).x
}

draw_text :: proc(text: string, x, y: f32, size: f32 = FONT_SIZE, color: Maybe(rl.Color) = nil) {
	c := color.? or_else ACCENT
	if needs_shaping(text) { shape_draw(text, x, y, size, c); return }
	rl.DrawTextEx(ui_font, strings.clone_to_cstring(display_text(text), context.temp_allocator), {x, y}, size, 0, c)
}

draw_text_centred :: proc(text: string, cx, cy: f32, size: f32 = FONT_SIZE, color: Maybe(rl.Color) = nil) {
	w := text_width(text, size)
	draw_text(text, cx - w / 2, cy - size / 2, size, color)
}
