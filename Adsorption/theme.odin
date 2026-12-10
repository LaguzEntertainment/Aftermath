package adsorption

// Adsorption's look: Aftermath's ui (the same panel, menus, tooltips, theme
// files and languages as OzoneUV and TileIT) with Adsorption's palette,
// leaf greens on a green-black. Contrast on the background (WCAG): text
// 12.2:1, values 16.5:1, borders 10.3:1, disabled text 6.9:1. Built in: Dark
// (themes/dark.ini) and Light (themes/light.ini); theme files re-colour
// either (Theme menu).

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"
import "aftermath:ui"

THEME_DARK :: ui.Theme {
	background = {0x08, 0x0D, 0x09, 255},
	panel = {0x15, 0x21, 0x16, 255},
	panel_hover = {0x26, 0x3B, 0x23, 255},
	text = {0xB4, 0xD9, 0x6A, 255},
	text_bright = {0xE2, 0xF3, 0xB1, 255},
	border = {0x9A, 0xCB, 0x50, 255},
	text_dim = {0x77, 0xA8, 0x3D, 255},
	line_dim = {0x49, 0x6B, 0x31, 255},
	text_on_text = {0x08, 0x0D, 0x09, 255},
	font_size = 18,
	small_size = 15,
	row_height = 27,
	panel_width = 410,
	panel_image_dim = 0.7,
}

THEME_DARK_INI :: #load("themes/dark.ini", string)
THEME_LIGHT_INI :: #load("themes/light.ini", string)

// The current theme (ui.theme_set fills it).
theme := THEME_DARK
@(private = "file") theme_dark_value := THEME_DARK

// Aftermath's ui learns Adsorption's name, languages and theme before anything runs.
@(init)
ui_settings :: proc "contextless" () {
	context = runtime.default_context()
	ui.app_name = "Adsorption"
	ui.builtin_po = #load_directory("lang")
	ui.theme_register(&theme, &theme_dark_value, THEME_DARK_INI, THEME_LIGHT_INI)
}

// The channels' own colours, for their letters on the tiles (the same in
// every theme: they name the channel, like a red R in any image editor).
CHANNEL_COLOURS := [4]rl.Color{{240, 84, 72, 255}, {120, 214, 92, 255}, {84, 150, 255, 255}, {210, 210, 210, 255}}

// Aftermath's ui under shorter names (procedures and types; its variables,
// such as the colours ACCENT... and FONT_SIZE, are written ui.X).
tr :: ui.tr
settings_dir :: ui.settings_dir
text_width :: ui.text_width
draw_text :: ui.draw_text
draw_text_centred :: ui.draw_text_centred
Panel :: ui.Panel
panel_begin :: ui.panel_begin
panel_section :: ui.panel_section
panel_field :: ui.panel_field
panel_button :: ui.panel_button
panel_choice :: ui.panel_choice
panel_check :: ui.panel_check
panel_slider :: ui.panel_slider
panel_note :: ui.panel_note
panel_end :: ui.panel_end
ui_tip :: ui.ui_tip

// ---------------------------------------------------------------------------
// Settings between sessions: the window, the theme, the language, the
// layout, the preset and the batch options, in gui.ini in the settings
// folder (%LOCALAPPDATA%\Adsorption on Windows, ~/.config/Adsorption on
// Linux, ~/Library/Application Support/Adsorption on macOS). Plain
// "key value" lines; a line this version can't read is skipped.

Gui_Prefs :: struct {
	window:     [2]f32, // 0: not stored
	theme:      f32, // the Theme choice + 1; 0: not stored
	language:   string, // the language's code; "" = English. Temp-allocated when loaded
	theme_file: string, // the theme file picked ("" = theme.ini). Temp-allocated when loaded
	mirror:     f32, // Layout > mirror + 1; 0: not stored
	preset:     string, // the preset's name. Temp-allocated when loaded
	batch_dir:  string, // the batch folder. Temp-allocated when loaded
	recursive:  f32, // 1 off, 2 on; 0: not stored
	overwrite:  f32, // 1 off, 2 on; 0: not stored
}

@(private = "file")
prefs_path :: proc(allocator := context.temp_allocator) -> string {
	dir := ui.settings_dir(allocator)
	if dir == "" do return ""
	p, _ := filepath.join({dir, "gui.ini"}, allocator)
	return p
}

gui_prefs_load :: proc() -> (p: Gui_Prefs, ok: bool) {
	path := prefs_path()
	if path == "" do return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) < 2 do continue
		rest := strings.trim_space(strings.trim_space(line)[len(f[0]):]) // a value that may hold spaces
		switch f[0] {
		case "language": p.language = f[1]; continue
		case "theme_file": p.theme_file = rest; continue
		case "preset": p.preset = rest; continue
		case "batch_dir": p.batch_dir = rest; continue
		}
		v := make([]f32, len(f) - 1, context.temp_allocator)
		bad := false
		for s, i in f[1:] { x, xok := strconv.parse_f32(s); if !xok do bad = true; v[i] = x }
		if bad do continue
		switch f[0] {
		case "window": if len(v) >= 2 do p.window = {v[0], v[1]}
		case "theme": p.theme = v[0]
		case "mirror": p.mirror = v[0]
		case "recursive": p.recursive = v[0]
		case "overwrite": p.overwrite = v[0]
		}
	}
	return p, true
}

gui_prefs_save :: proc(p: Gui_Prefs) {
	path := prefs_path()
	if path == "" do return
	_ = os.make_directory_all(filepath.dir(path))
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "window ")
	strings.write_int(&b, int(p.window.x)); strings.write_byte(&b, ' '); strings.write_int(&b, int(p.window.y))
	lines := [?]struct { key: string, v: f32 }{{"theme", p.theme}, {"mirror", p.mirror}, {"recursive", p.recursive}, {"overwrite", p.overwrite}}
	for l in lines { strings.write_byte(&b, '\n'); strings.write_string(&b, l.key); strings.write_byte(&b, ' '); strings.write_int(&b, int(l.v)) }
	texts := [?]struct { key, v: string }{{"language", p.language == "" ? "en" : p.language}, {"theme_file", p.theme_file}, {"preset", p.preset}, {"batch_dir", p.batch_dir}}
	for l in texts { strings.write_byte(&b, '\n'); strings.write_string(&b, l.key); strings.write_byte(&b, ' '); strings.write_string(&b, l.v) }
	strings.write_byte(&b, '\n')
	_ = os.write_entire_file(path, b.buf[:])
}
