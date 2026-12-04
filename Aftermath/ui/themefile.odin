package ui

// Theme files: the GUI's colours and sizes from "key = value" lines (an ini
// file). Where one is looked for: theme.ini next to the program, else
// theme.ini in the user's settings folder (settings_dir). Without one, the
// tool's built-in themes: Dark and Light. A file starts from Dark, or from
// Light with "base = light"; it sets only the keys it names. Unknown keys
// are ignored (files written for a newer or older version still load); bad
// values are reported (the status line shows them) and keep the default.
//   key = value        # comment (also ";"); [sections] are ignored
// Colours: #RRGGBB, #RRGGBBAA, or "r g b" / "r g b a" (0..255).
//
// The keys of Theme are known here; a tool with more colours (OzoneUV's
// seams and views) registers its own struct and keys (theme_register).
// More theme files sit in themes/ folders (next to the program and in the
// settings folder) and show in the Theme menu (menubar.odin).
//
// Taken from OzoneUV's themefile.odin (2026-12-04), which now uses it.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"

Ini_Kind :: enum { Color, Number, Text }

// One key: its name, kind, where it lives in the struct, and (numbers) its range.
Ini_Key :: struct { name: string, kind: Ini_Kind, offset: uintptr, lo, hi: f32 }

// The keys of Theme (the same offsets in a tool's struct that starts with it).
THEME_KEYS := [?]Ini_Key{
	{"background", .Color, offset_of(Theme, background), 0, 0},
	{"panel", .Color, offset_of(Theme, panel), 0, 0},
	{"panel_hover", .Color, offset_of(Theme, panel_hover), 0, 0},
	{"text", .Color, offset_of(Theme, text), 0, 0},
	{"text_bright", .Color, offset_of(Theme, text_bright), 0, 0},
	{"border", .Color, offset_of(Theme, border), 0, 0},
	{"text_dim", .Color, offset_of(Theme, text_dim), 0, 0},
	{"line_dim", .Color, offset_of(Theme, line_dim), 0, 0},
	{"text_on_text", .Color, offset_of(Theme, text_on_text), 0, 0},
	{"font_size", .Number, offset_of(Theme, font_size), 10, 40},
	{"small_size", .Number, offset_of(Theme, small_size), 8, 40},
	{"row_height", .Number, offset_of(Theme, row_height), 16, 80},
	{"panel_width", .Number, offset_of(Theme, panel_width), 330, 1200},
	{"font", .Text, offset_of(Theme, font), 0, 0},
	{"panel_image", .Text, offset_of(Theme, panel_image), 0, 0},
	{"panel_image_dim", .Number, offset_of(Theme, panel_image_dim), 0, 1},
}

// The tool's theme: its struct (Theme, or one that starts with `using base:
// Theme`), the variable holding the current one, the built-in Dark value,
// the two built-in themes as ini text, and the keys beyond THEME_KEYS.
Theme_Kind :: struct {
	size:      int,
	current:   rawptr, // the tool's variable; theme_set fills it
	dark:      rawptr, // the built-in Dark theme (its fields' defaults)
	dark_ini:  string, // themes/dark.ini: Dark with every key (the example in the themes folder)
	light_ini: string, // themes/light.ini: applied over Dark
	keys:      []Ini_Key, // the tool's own keys (offsets in its struct); not .Text
}

theme_kind: Theme_Kind

// Registers the tool's theme; call before anything else of this package.
//   theme_register(&theme, &THEME_DARK_VALUE, DARK_INI, LIGHT_INI, my_keys[:])
theme_register :: proc(current: ^$T, dark: ^T, dark_ini, light_ini: string, keys: []Ini_Key = nil) {
	theme_kind = {size_of(T), current, dark, dark_ini, light_ini, keys}
}

Theme_Choice :: enum i32 { Dark, Light, File }
THEME_NAMES := []string{"Dark", "Light", "File"}

theme_choice: Theme_Choice

// A colour: #RRGGBB, #RRGGBBAA, or 3 or 4 numbers 0..255 (spaces or commas).
parse_color :: proc(text: string) -> (c: rl.Color, ok: bool) {
	s := strings.trim_space(text)
	if strings.has_prefix(s, "#") {
		h := s[1:]
		if len(h) != 6 && len(h) != 8 do return
		v, vok := strconv.parse_u64_of_base(h, 16)
		if !vok do return
		if len(h) == 6 do v = v << 8 | 0xff
		return {u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)}, true
	}
	parts := strings.fields(strings.trim_space(strings.join(strings.split(s, ",", context.temp_allocator), " ", context.temp_allocator)), context.temp_allocator)
	if len(parts) != 3 && len(parts) != 4 do return
	out := [4]u8{0, 0, 0, 255}
	for p, i in parts {
		x, xok := strconv.parse_int(p, 10)
		if !xok || x < 0 || x > 255 do return
		out[i] = u8(x)
	}
	return {out[0], out[1], out[2], out[3]}, true
}

// Applies "key = value" lines over the theme `t` points to (the registered
// struct). Returns the problems found, one per line ("" when none;
// temp-allocated). `source` names the file in them.
theme_parse :: proc(t: rawptr, text: string, source: string) -> string {
	problems := make([dynamic]string, context.temp_allocator)
	text := text
	line_no := 0
	for raw in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strip_ini_comment(raw)
		if line == "" || strings.has_prefix(line, "[") do continue
		eq := strings.index_byte(line, '=')
		if eq < 0 {
			append(&problems, fmt.tprintf("%s:%d: no '=' in \"%s\"", source, line_no, line))
			continue
		}
		key := strings.to_lower(strings.trim_space(line[:eq]), context.temp_allocator)
		value := strings.trim_space(line[eq + 1:])
		if len(value) >= 2 && value[0] == '"' && value[len(value) - 1] == '"' do value = value[1:len(value) - 1]
		if key == "base" {
			switch strings.to_lower(value, context.temp_allocator) {
			case "dark":
				font := (^Theme)(t).font
				mem.copy(t, theme_kind.dark, theme_kind.size)
				(^Theme)(t).font = font
			case "light": _ = theme_parse(t, theme_kind.light_ini, "light.ini")
			case: append(&problems, fmt.tprintf("%s:%d: base must be dark or light, not \"%s\"", source, line_no, value))
			}
			continue
		}
		apply :: proc(t: rawptr, keys: []Ini_Key, key, value, source: string, line_no: int, problems: ^[dynamic]string) -> bool {
			for k in keys do if k.name == key {
				ptr := rawptr(uintptr(t) + k.offset)
				switch k.kind {
				case .Color:
					c, ok := parse_color(value)
					if ok do (^rl.Color)(ptr)^ = c
					else do append(problems, fmt.tprintf("%s:%d: %s: \"%s\" is not a colour (#RRGGBB or r g b)", source, line_no, key, value))
				case .Number:
					x, ok := strconv.parse_f32(value)
					if ok && x >= k.lo && x <= k.hi do (^f32)(ptr)^ = x
					else do append(problems, fmt.tprintf("%s:%d: %s: \"%s\" is not a number from %g to %g", source, line_no, key, value, k.lo, k.hi))
				case .Text:
					(^string)(ptr)^ = value // temp-allocated; theme_set clones it
				}
				return true
			}
			return false
		}
		if !apply(t, THEME_KEYS[:], key, value, source, line_no, &problems) {
			_ = apply(t, theme_kind.keys, key, value, source, line_no, &problems) // unknown keys are ignored
		}
	}
	return strings.join(problems[:], "; ", context.temp_allocator)
}

// A line without its comment: from ";" or "#", except the "#" of a colour
// value right after "=" (a comment after the value needs a space before it).
strip_ini_comment :: proc(line: string) -> string {
	line := line
	if i := strings.index_byte(line, ';'); i >= 0 do line = line[:i]
	eq := strings.index_byte(line, '=')
	start := 0
	if eq >= 0 {
		start = eq + 1
		for start < len(line) && (line[start] == ' ' || line[start] == '\t') do start += 1
		if start < len(line) && line[start] == '#' do start += 1 // the colour's own "#"
	}
	if i := strings.index_byte(line[start:], '#'); i >= 0 do line = line[:start + i]
	return strings.trim_space(line)
}

// A theme file picked in the Theme menu (one of theme_files, or loaded from
// anywhere); "" = theme.ini as found by theme_ini_path. Owned; the tool
// remembers it between sessions.
theme_path: string
// The theme files in the themes folders (next to the program and in the
// settings folder), found when the Theme menu opens. Owned.
theme_files: [dynamic]string

// theme.ini next to the program, else in the settings folder. "" when none.
theme_ini_path :: proc(allocator := context.temp_allocator) -> string {
	if p, _ := filepath.join({exe_dir(), "theme.ini"}, allocator); os.exists(p) do return p
	if dir := settings_dir(); dir != "" {
		if p, _ := filepath.join({dir, "theme.ini"}, allocator); os.exists(p) do return p
	}
	return ""
}

// The theme file in use: the one picked, else theme.ini. "" when none.
theme_file_path :: proc(allocator := context.temp_allocator) -> string {
	if theme_path != "" && os.exists(theme_path) do return theme_path
	return theme_ini_path(allocator)
}

// The folder for the user's theme files: themes/ in the settings folder.
theme_user_dir :: proc(allocator := context.temp_allocator) -> string {
	dir := settings_dir()
	if dir == "" do return ""
	p, _ := filepath.join({dir, "themes"}, allocator)
	return p
}

// Finds the .ini files in themes/ next to the program and in the settings
// folder (dark.ini and light.ini are built in and left out).
theme_scan :: proc() {
	for f in theme_files do delete(f)
	clear(&theme_files)
	dirs: [2]string
	dirs[0], _ = filepath.join({exe_dir(), "themes"}, context.temp_allocator)
	dirs[1] = theme_user_dir()
	for dir in dirs {
		if dir == "" || !os.exists(dir) do continue
		files, err := os.read_all_directory_by_path(dir, context.temp_allocator)
		if err != nil do continue
		for f in files {
			name := strings.to_lower(f.name, context.temp_allocator)
			if !strings.has_suffix(name, ".ini") || name == "dark.ini" || name == "light.ini" do continue
			append(&theme_files, strings.clone(f.fullpath))
		}
	}
}

// Theme > Open themes folder: makes the user's themes folder with an example
// to copy (my_theme.ini, the Dark theme with every key) and opens it.
theme_open_folder :: proc() -> string {
	dir := theme_user_dir()
	if dir == "" do return ""
	_ = os.make_directory_all(dir)
	example, _ := filepath.join({dir, "my_theme.ini"}, context.temp_allocator)
	has_ini := false
	if files, err := os.read_all_directory_by_path(dir, context.temp_allocator); err == nil {
		for f in files do if strings.has_suffix(strings.to_lower(f.name, context.temp_allocator), ".ini") do has_ini = true
	}
	if !has_ini do _ = os.write_entire_file(example, transmute([]u8)string(theme_kind.dark_ini))
	open_in_file_manager(dir)
	return dir
}

// The theme for a choice: built-in Dark or Light, or the theme file (Dark if
// there is none), in a temp-allocated struct of the tool's kind.
// `problems`: what was wrong in the file ("" if nothing).
theme_for :: proc(choice: Theme_Choice) -> (t: rawptr, problems: string) {
	t, _ = mem.alloc(theme_kind.size, allocator = context.temp_allocator)
	mem.copy(t, theme_kind.dark, theme_kind.size)
	switch choice {
	case .Dark:
	case .Light: _ = theme_parse(t, theme_kind.light_ini, "light.ini")
	case .File:
		path := theme_file_path()
		if path == "" do return t, "no theme file found (theme.ini next to the program or in the settings folder, or Theme > Load theme file)"
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do return t, fmt.tprintf("cannot read %s", path)
		problems = theme_parse(t, string(data), filepath.base(path))
		// A picture named relative to the theme file.
		th := (^Theme)(t)
		if th.panel_image != "" && !filepath.is_abs(th.panel_image) do th.panel_image, _ = filepath.join({filepath.dir(path), th.panel_image}, context.temp_allocator)
	}
	return
}

// Sets the theme for `choice`; returns what was wrong in a theme file ("" if nothing).
theme_choose :: proc(choice: Theme_Choice) -> string {
	t, problems := theme_for(choice)
	theme_choice = choice
	theme_set(t)
	return problems
}

// The theme at start: the stored choice (0 = none stored, else choice + 1),
// else the theme file if there is one, else Dark.
theme_startup_choice :: proc(stored: f32) -> Theme_Choice {
	if stored >= 1 && stored <= 3 do return Theme_Choice(i32(stored) - 1)
	return theme_file_path() != "" ? .File : .Dark
}
