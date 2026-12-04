package ui

// The look the tools share: one accent colour on near-black, a crisp
// monospace system font, raygui styled to match. Each tool brings its own
// palette (OzoneUV blue, TileIT amber); sizes and fonts
// are the same everywhere.
//
// Immediate-mode UI keeps its state in package variables (the current
// palette, the font, the slider being dragged). This package is the one
// exception to Aftermath's no-global-state rule (DESIGN.md §4): it runs on
// the GUI thread only.
//
// Taken from OzoneUV's theme.odin, without translations and theme files.

import "core:strings"
import rl "vendor:raylib"

Palette :: struct {
	background:   rl.Color, // window background
	panel:        rl.Color, // controls, the views' background
	panel_hover:  rl.Color, // control under the mouse, tooltips
	text:         rl.Color, // text, the active choice's fill
	text_bright:  rl.Color, // hover text, values
	border:       rl.Color, // borders, section titles
	text_dim:     rl.Color, // disabled text, hints
	line_dim:     rl.Color, // disabled borders, rules
	text_on_text: rl.Color, // text on a `text`-coloured fill (the active choice)
}

FONT_SIZE :: f32(18)
SMALL_SIZE :: f32(15)
ROW_H :: f32(32)
ROW_STEP :: ROW_H + 2
GAP :: f32(10)

pal: Palette
font: rl.Font
@(private = "file") font_loaded: bool

@(private = "file")
col :: proc(c: rl.Color) -> i32 { return i32(rl.ColorToInt(c)) }

// Call once after rl.InitWindow, and again to switch palettes.
theme_set :: proc(p: Palette) {
	pal = p
	if !font_loaded {
		codepoints := make([dynamic]rune, context.temp_allocator)
		for r in rune(32) ..= 126 do append(&codepoints, r)
		append(&codepoints, '°', '×', '…', '→', '–', '·')
		names: []string
		when ODIN_OS == .Windows {
			names = {"C:/Windows/Fonts/CascadiaMono.ttf", "C:/Windows/Fonts/consolab.ttf", "C:/Windows/Fonts/consola.ttf"}
		} else when ODIN_OS == .Darwin {
			names = {"/System/Library/Fonts/Supplemental/Andale Mono.ttf", "/System/Library/Fonts/Supplemental/Courier New Bold.ttf"}
		} else {
			names = {"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/TTF/DejaVuSansMono.ttf", "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf"}
		}
		for name in names {
			cname := strings.clone_to_cstring(name, context.temp_allocator)
			if !rl.FileExists(cname) do continue
			f := rl.LoadFontEx(cname, i32(FONT_SIZE * 2), raw_data(codepoints), i32(len(codepoints)))
			if f.glyphCount > 0 {
				font = f
				font_loaded = true
				rl.SetTextureFilter(font.texture, .BILINEAR)
				break
			}
		}
		if !font_loaded do font = rl.GetFontDefault()
		rl.GuiSetFont(font)
	}
	S :: proc(p: rl.GuiControlProperty, v: i32) { rl.GuiSetStyle(.DEFAULT, i32(p), v) }
	D :: proc(p: rl.GuiDefaultProperty, v: i32) { rl.GuiSetStyle(.DEFAULT, i32(p), v) }
	S(.BORDER_COLOR_NORMAL, col(pal.border))
	S(.BASE_COLOR_NORMAL, col(pal.panel))
	S(.TEXT_COLOR_NORMAL, col(pal.text))
	S(.BORDER_COLOR_FOCUSED, col(pal.text_bright))
	S(.BASE_COLOR_FOCUSED, col(pal.panel_hover))
	S(.TEXT_COLOR_FOCUSED, col(pal.text_bright))
	S(.BORDER_COLOR_PRESSED, col(pal.text))
	S(.BASE_COLOR_PRESSED, col(pal.text))
	S(.TEXT_COLOR_PRESSED, col(pal.text_on_text))
	S(.BORDER_COLOR_DISABLED, col(pal.line_dim))
	S(.BASE_COLOR_DISABLED, col(pal.background))
	S(.TEXT_COLOR_DISABLED, col(pal.text_dim))
	S(.BORDER_WIDTH, 1)
	D(.TEXT_SIZE, i32(FONT_SIZE))
	D(.TEXT_SPACING, 0)
	D(.LINE_COLOR, col(pal.border))
	D(.BACKGROUND_COLOR, col(pal.background))
	rl.GuiSetStyle(.TOGGLE, i32(rl.GuiToggleProperty.GROUP_PADDING), 3)
	rl.GuiSetStyle(.CHECKBOX, i32(rl.GuiCheckBoxProperty.CHECK_PADDING), 3)
}

theme_unload :: proc() {
	if font_loaded do rl.UnloadFont(font)
	font_loaded = false
}

text_width :: proc(text: string, size: f32 = FONT_SIZE) -> f32 {
	return rl.MeasureTextEx(font, strings.clone_to_cstring(text, context.temp_allocator), size, 0).x
}

draw_text :: proc(text: string, x, y: f32, size: f32 = FONT_SIZE, color: Maybe(rl.Color) = nil) {
	rl.DrawTextEx(font, strings.clone_to_cstring(text, context.temp_allocator), {x, y}, size, 0, color.? or_else pal.text)
}

draw_text_centred :: proc(text: string, cx, cy: f32, size: f32 = FONT_SIZE, color: Maybe(rl.Color) = nil) {
	w := text_width(text, size)
	draw_text(text, cx - w / 2, cy - size / 2, size, color)
}

// Splits text into lines at most `max_w` wide (at spaces; "\n" breaks).
wrap_text :: proc(text: string, max_w: f32, size: f32) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for para in strings.split(text, "\n", context.temp_allocator) {
		line := ""
		for word in strings.fields(para, context.temp_allocator) {
			try := line == "" ? word : strings.concatenate({line, " ", word}, context.temp_allocator)
			if text_width(try, size) <= max_w || line == "" { line = try; continue }
			append(&out, line)
			line = word
		}
		append(&out, line)
	}
	return out[:]
}
