package ozone

// OzoneUV's theme: Aftermath's (ui.Theme: the interface's colours and
// sizes, theme files, the Theme menu) plus the colours of its views (seams,
// charts, the checker, the Stretch view). docs/gui.md lists every key.
// Built in: Dark (themes/dark.ini) and Light (themes/light.ini). Blue on
// near-black, the complement of TileIT's amber; seams keep a warm orange,
// which stands out against the blue interface.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "aftermath:ui"
import rl "vendor:raylib"

Theme :: struct {
	using base:         ui.Theme,
	seam:               rl.Color, // seams on the model, chart outlines in UV
	selection:          rl.Color, // the selected charts' outline
	painted:            rl.Color, // painted seams, Cut brush
	keep_brush:         rl.Color, // Keep brush cursor
	wire:               rl.Color, // wireframe
	uv_square:          rl.Color, // the 0..1 square's fill
	field_lines:        rl.Color, // Field view crosses
	checker_line:       rl.Color, // checker cell borders
	checker_saturation: f32,
	checker_dark:       f32, // brightness of the bottom row of cells (0..1)
	checker_bright:     f32, // and of the top row
	chart_saturation:   f32, // Charts view colours (golden-ratio hues)
	chart_value:        f32,
	stretch_squashed:   rl.Color, // Stretch view: fully squashed (x 1/1.5)
	stretch_even:       rl.Color, //   within 2 %
	stretch_stretched:  rl.Color, //  fully stretched (x 1.5)
}

// The built-in Dark values, contrast on the background in brackets.
THEME_DARK :: Theme{
	base = {
		background = {2, 4, 10, 255}, // near-black navy
		panel = {7, 12, 22, 255},
		panel_hover = {18, 34, 60, 255},
		text = {100, 185, 255, 255}, // (9.7:1)
		text_bright = {185, 225, 255, 255}, // (14.9:1)
		border = {70, 140, 220, 255}, // (5.9:1)
		text_dim = {95, 130, 180, 255}, // (5.2:1)
		line_dim = {28, 52, 88, 255},
		text_on_text = {2, 4, 10, 255}, // (9.9:1 on text)
		font_size = 18,
		small_size = 15,
		row_height = 27,
		panel_width = 410,
		panel_image_dim = 0.7,
	},
	seam = {255, 150, 40, 255}, // (9.4:1)
	selection = {255, 220, 120, 255},
	painted = {255, 60, 200, 255},
	keep_brush = {90, 160, 255, 255},
	wire = {0, 0, 0, 255},
	uv_square = {2, 4, 10, 255},
	field_lines = {255, 235, 160, 255},
	checker_line = {20, 20, 20, 255},
	checker_saturation = 0.45,
	checker_dark = 0.45,
	checker_bright = 0.95,
	chart_saturation = 0.55,
	chart_value = 0.85,
	stretch_squashed = {25, 102, 255, 255},
	stretch_even = {255, 255, 255, 255},
	stretch_stretched = {255, 38, 25, 255},
}

THEME_DARK_INI :: #load("themes/dark.ini", string)
THEME_LIGHT_INI :: #load("themes/light.ini", string)

// The whole current theme (ui.theme_set fills it; ui's colours are copies).
theme := THEME_DARK
@(private = "file") theme_dark_value := THEME_DARK

@(private = "file")
ozone_theme_keys := [?]ui.Ini_Key{
	{"seam", .Color, offset_of(Theme, seam), 0, 0},
	{"selection", .Color, offset_of(Theme, selection), 0, 0},
	{"painted", .Color, offset_of(Theme, painted), 0, 0},
	{"keep_brush", .Color, offset_of(Theme, keep_brush), 0, 0},
	{"wire", .Color, offset_of(Theme, wire), 0, 0},
	{"uv_square", .Color, offset_of(Theme, uv_square), 0, 0},
	{"field_lines", .Color, offset_of(Theme, field_lines), 0, 0},
	{"checker_line", .Color, offset_of(Theme, checker_line), 0, 0},
	{"checker_saturation", .Number, offset_of(Theme, checker_saturation), 0, 1},
	{"checker_dark", .Number, offset_of(Theme, checker_dark), 0, 1},
	{"checker_bright", .Number, offset_of(Theme, checker_bright), 0, 1},
	{"chart_saturation", .Number, offset_of(Theme, chart_saturation), 0, 1},
	{"chart_value", .Number, offset_of(Theme, chart_value), 0, 1},
	{"stretch_squashed", .Color, offset_of(Theme, stretch_squashed), 0, 0},
	{"stretch_even", .Color, offset_of(Theme, stretch_even), 0, 0},
	{"stretch_stretched", .Color, offset_of(Theme, stretch_stretched), 0, 0},
}

// Aftermath's ui learns OzoneUV's name, languages and theme before anything runs.
@(init)
ui_settings :: proc "contextless" () {
	context = runtime.default_context()
	ui.app_name = "OzoneUV"
	ui.builtin_po = #load_directory("lang")
	ui.theme_register(&theme, &theme_dark_value, THEME_DARK_INI, THEME_LIGHT_INI, ozone_theme_keys[:])
}

// Charts view colour of chart i with the theme's saturation and brightness.
theme_chart_color :: proc(i: i32) -> [4]u8 {
	h := math.mod(f32(i) * 0.618034, 1)
	return hsv_to_rgb(h, theme.chart_saturation, theme.chart_value)
}

// Stretch view colour (h: log2 of the stretch): even up to 2 % off, the
// squashed or stretched colour at a factor of 1.5.
theme_heat_color :: proc(h: f32) -> [4]u8 {
	DEAD :: 0.0286 // log2(1.02)
	FULL :: 0.585 // log2(1.5)
	t := clamp((abs(h) - DEAD) / (FULL - DEAD), 0, 1)
	a := theme.stretch_even
	b := h >= 0 ? theme.stretch_stretched : theme.stretch_squashed
	out: [4]u8
	for k in 0 ..< 4 do out[k] = u8(math.round(f32(a[k]) + (f32(b[k]) - f32(a[k])) * t))
	return out
}

theme_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("theme files")
	t := THEME_DARK
	problems := ui.theme_parse(&t, THEME_DARK_INI, "dark.ini")
	check(failures, problems == "" && t == THEME_DARK, "themes/dark.ini is the built-in theme (%s)", problems)
	l := THEME_DARK
	problems = ui.theme_parse(&l, THEME_LIGHT_INI, "light.ini")
	check(failures, problems == "" && l != THEME_DARK && l.text == {0x14, 0x46, 0x8c, 255}, "themes/light.ini reads without problems (%s)", problems)
	b := THEME_DARK
	problems = ui.theme_parse(&b, "[x]\nbase = light\nunknown_key = 3\nseam = #12345678 # c\ntext = 1 2 3\nborder = nope\nfont_size = 99\nrow_height = 30 ; c\n", "test.ini")
	ok := b.seam == {0x12, 0x34, 0x56, 0x78} && b.text == {1, 2, 3, 255} && b.border == l.border && b.font_size == l.font_size && b.row_height == 30 && b.panel == l.panel
	check(failures, ok && strings.count(problems, "; ") == 1 && strings.contains(problems, "border") && strings.contains(problems, "font_size"), "a theme: base, colours, unknown key ignored, two bad values reported (%s)", problems)
}

// A theme file was found at start (the Theme choice offers "File" then).
theme_file_found: bool

// The GUI's theme at start. Autotests: Dark, or OZONE_THEME=light|file.
// Returns what was wrong in a theme file ("" if nothing).
gui_theme_start :: proc(autotest: bool) -> string {
	choice := ui.Theme_Choice.Dark
	if autotest {
		switch os.get_env("OZONE_THEME", context.temp_allocator) {
		case "light": choice = .Light
		case "file": choice = .File
		}
	} else {
		prefs, _ := gui_prefs_load()
		if prefs.theme_file != "" do ui.theme_path = strings.clone(prefs.theme_file)
		if prefs.background != "" do panel_bg_set(prefs.background)
		choice = ui.theme_startup_choice(prefs.theme)
	}
	theme_file_found = ui.theme_file_path() != ""
	// The language first: the theme's font is loaded with its letters.
	ui.lang_scan()
	prefs, _ := gui_prefs_load()
	lang := autotest ? os.get_env("OZONE_LANG", context.temp_allocator) : prefs.language
	lang_problem := ui.lang_set(lang)
	problems := ui.theme_choose(choice)
	pane_panel_w = theme.panel_width
	if lang_problem != "" do return problems == "" ? lang_problem : strings.concatenate({problems, "; ", lang_problem}, context.temp_allocator)
	return problems
}

// After a theme change (the Theme menu): the textures made with its colours.
theme_changed :: proc(app: ^App) {
	rl.UnloadTexture(app.checker)
	app.checker = make_checker()
	build_gpu(app)
}
