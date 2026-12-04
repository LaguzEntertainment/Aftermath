package ui

// Theme files: "key = value" lines (an ini file) over a tool's built-in
// palette, so artists can re-colour the interface. Colours are #RRGGBB,
// #RRGGBBAA or "r g b"; ";" and "#" start comments (but the "#" of a colour
// right after "=" does not). Unknown keys are ignored, so files written for
// a newer or older version still load.
//
// Taken from OzoneUV's themefile.odin, generalised: any struct can be
// filled from an ini text through a key table (Ini_Key), and PALETTE_KEYS
// fills a Palette.

import "core:fmt"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"

Ini_Kind :: enum { Color, Number, Text }

// One key: its name, kind, where it lives in the struct, and (numbers) its range.
Ini_Key :: struct { name: string, kind: Ini_Kind, offset: uintptr, lo, hi: f32 }

PALETTE_KEYS := [?]Ini_Key{
	{"background", .Color, offset_of(Palette, background), 0, 0},
	{"panel", .Color, offset_of(Palette, panel), 0, 0},
	{"panel_hover", .Color, offset_of(Palette, panel_hover), 0, 0},
	{"text", .Color, offset_of(Palette, text), 0, 0},
	{"text_bright", .Color, offset_of(Palette, text_bright), 0, 0},
	{"border", .Color, offset_of(Palette, border), 0, 0},
	{"text_dim", .Color, offset_of(Palette, text_dim), 0, 0},
	{"line_dim", .Color, offset_of(Palette, line_dim), 0, 0},
	{"text_on_text", .Color, offset_of(Palette, text_on_text), 0, 0},
}

// Applies a theme file's lines over `p` (start from the tool's palette).
// Returns the problems found, one per line ("" when none; temp-allocated).
palette_parse :: proc(p: ^Palette, text: string, source: string) -> string {
	return ini_apply(p, PALETTE_KEYS[:], text, source)
}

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

// Applies "key = value" lines over the struct at `dst` (described by `keys`).
// Returns the problems found, one per line ("" when none; temp-allocated).
// `source` names the file in them. Text values are temp-allocated.
ini_apply :: proc(dst: rawptr, keys: []Ini_Key, text: string, source: string) -> string {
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
		found := false
		for k in keys do if k.name == key {
			found = true
			ptr := rawptr(uintptr(dst) + k.offset)
			switch k.kind {
			case .Color:
				c, ok := parse_color(value)
				if ok do (^rl.Color)(ptr)^ = c
				else do append(&problems, fmt.tprintf("%s:%d: %s: \"%s\" is not a colour (#RRGGBB or r g b)", source, line_no, key, value))
			case .Number:
				x, ok := strconv.parse_f32(value)
				if ok && x >= k.lo && x <= k.hi do (^f32)(ptr)^ = x
				else do append(&problems, fmt.tprintf("%s:%d: %s: \"%s\" is not a number from %g to %g", source, line_no, key, value, k.lo, k.hi))
			case .Text:
				(^string)(ptr)^ = value
			}
		}
		_ = found // unknown keys are ignored (newer or older versions' keys)
	}
	return strings.join(problems[:], "; ", context.temp_allocator)
}

// A line without its comment: from ";" or "#", except the "#" of a colour
// value right after "=" (a comment after the value needs a space before it).
@(private = "file")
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
