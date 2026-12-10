package adsorption

// Presets: a named recipe for the four channels plus the output settings.
// The common layouts are built in; the user's own are small text files in
// the presets folder of the settings folder (%LOCALAPPDATA%\Adsorption\presets
// on Windows), one per preset, easy to share:
//
//   # Adsorption preset
//   name = ORM
//   suffix = _ORM
//   alpha = no
//   bits = 8
//   size = largest          (smallest, or the long side in pixels: 1500)
//   colour = linear
//   [R]
//   map = ao
//   channel = r
//   invert = no
//   empty = 1
//   fill = 1                (the empty value under the map's transparent parts)
//   mix = 0                 (the whole map mixed towards the empty value)
//   combine = none
//   second_map = none
//   second_channel = r
//   second_invert = no
//
// Keys left out keep their defaults; a line this version can't read is
// skipped.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"

Preset :: struct {
	name:    string,
	suffix:  string, // added to the material's name: Bricks + _ORM
	slots:   [4]Slot_Def,
	alpha:   bool, // write an alpha channel (RGBA), else RGB
	bits16:  bool, // 16 bits per channel
	size:    Size_Policy,
	size_px: int, // the long side for .Custom
	colour:  Colour_Space,
	builtin: bool,
	path:    string, // a user preset's file ("" for built-in ones)
}

@(private = "file")
S :: proc "contextless" (kind: Semantic, pick: Pick = .R, empty: f32 = 0, invert := false) -> Slot_Def {
	// A colour map keeps its colour under its transparent parts (cut-outs, mip bleeding).
	return {kind = kind, pick = pick, empty = empty, invert = invert, fill = kind == .Albedo ? 0 : 1}
}

// The built-in presets. Engines and shaders differ: these are the common
// conventions, named after them, and every one can be changed and saved
// under a name of your own.
BUILTIN_PRESETS := []Preset {
	{name = "ORM (glTF, Unreal)", suffix = "_ORM", builtin = true,
	 slots = {S(.AO, empty = 1), S(.Roughness, empty = 1), S(.Metallic), S(.None, empty = 1)}},
	{name = "RMA", suffix = "_RMA", builtin = true,
	 slots = {S(.Roughness, empty = 1), S(.Metallic), S(.AO, empty = 1), S(.None, empty = 1)}},
	{name = "Unity HDRP mask map", suffix = "_MaskMap", alpha = true, builtin = true,
	 slots = {S(.Metallic), S(.AO, empty = 1), S(.Mask), S(.Smoothness, empty = 0)}},
	{name = "Unity metallic + smoothness", suffix = "_MetallicSmoothness", alpha = true, builtin = true,
	 slots = {S(.Metallic), S(.None), S(.None), S(.Smoothness, empty = 0)}},
	{name = "Colour + roughness (A)", suffix = "_BaseColorRough", alpha = true, colour = .Srgb, builtin = true,
	 slots = {S(.Albedo, .R, 0.5), S(.Albedo, .G, 0.5), S(.Albedo, .B, 0.5), S(.Roughness, empty = 1)}},
	{name = "Colour + opacity (A)", suffix = "_BaseColorAlpha", alpha = true, colour = .Srgb, builtin = true,
	 slots = {S(.Albedo, .R, 0.5), S(.Albedo, .G, 0.5), S(.Albedo, .B, 0.5), S(.Opacity, empty = 1)}},
	{name = "Colour + height (A)", suffix = "_BaseColorHeight", alpha = true, colour = .Srgb, builtin = true,
	 slots = {S(.Albedo, .R, 0.5), S(.Albedo, .G, 0.5), S(.Albedo, .B, 0.5), S(.Height, empty = 0.5)}},
	{name = "NOH: normal XY, AO, height", suffix = "_NOH", alpha = true, builtin = true,
	 slots = {S(.Normal, .R, 0.5), S(.Normal, .G, 0.5), S(.AO, empty = 1), S(.Height, empty = 0.5)}},
	{name = "Normal XY + roughness + AO", suffix = "_NRA", alpha = true, builtin = true,
	 slots = {S(.Normal, .R, 0.5), S(.Normal, .G, 0.5), S(.Roughness, empty = 1), S(.AO, empty = 1)}},
	{name = "Specular + gloss (A)", suffix = "_SpecGloss", alpha = true, colour = .Srgb, builtin = true,
	 slots = {S(.Specular, .R), S(.Specular, .G), S(.Specular, .B), S(.Smoothness, empty = 0)}},
	// Gothic and Gothic II with the GD3D11 renderer (github.com/kirides/GD3D11): maps
	// named after the game's texture (NW_CITY_WALL_01 -> NW_CITY_WALL_01_FX.DDS).
	// Its D3D11 path reads <tex>_FX: R specular intensity, G specular power (1 where
	// there is no FX map). Its D3D12 path reads <tex>_ORM (as glTF) or <tex>_OR
	// (AO, roughness), defaulting to AO 1, roughness 0.5, metallic 0.
	{name = "Gothic: FX (specular)", suffix = "_FX", builtin = true,
	 slots = {S(.Specular, .Luma, 1), S(.Smoothness, empty = 1), S(.None), S(.None, empty = 1)}},
	{name = "Gothic: ORM (DX12)", suffix = "_ORM", builtin = true,
	 slots = {S(.AO, empty = 1), S(.Roughness, empty = 0.5), S(.Metallic), S(.None, empty = 1)}},
	{name = "Gothic: OR (DX12)", suffix = "_OR", builtin = true,
	 slots = {S(.AO, empty = 1), S(.Roughness, empty = 0.5), S(.None), S(.None, empty = 1)}},
	{name = "Custom", suffix = "_packed", alpha = true, builtin = true,
	 slots = {S(.None), S(.None), S(.None), S(.None, empty = 1)}},
}

// A copy with its own strings.
preset_clone :: proc(p: Preset) -> Preset {
	out := p
	out.name = strings.clone(p.name)
	out.suffix = strings.clone(p.suffix)
	out.path = strings.clone(p.path)
	return out
}

preset_destroy :: proc(p: ^Preset) {
	delete(p.name); delete(p.suffix); delete(p.path)
	p^ = {}
}

// The same recipe and output (names and files aside).
preset_same :: proc(a, b: Preset) -> bool {
	return a.suffix == b.suffix && a.slots == b.slots && a.alpha == b.alpha && a.bits16 == b.bits16 && a.size == b.size && (a.size != .Custom || a.size_px == b.size_px) && a.colour == b.colour
}

// ---------------------------------------------------------------------------
// Files

preset_to_text :: proc(p: Preset, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	yes :: proc(v: bool) -> string { return v ? "yes" : "no" }
	fmt.sbprintf(&b, "# Adsorption preset (docs: README.md, \"Presets\")\nname = %s\nsuffix = %s\nalpha = %s\nbits = %d\nsize = %s\ncolour = %s\n",
		p.name, p.suffix, yes(p.alpha), p.bits16 ? 16 : 8, p.size == .Custom ? fmt.tprint(clamp(p.size_px, SIZE_MIN, SIZE_MAX)) : SIZE_KEYS[p.size], COLOUR_KEYS[p.colour])
	for s, c in p.slots {
		fmt.sbprintf(&b, "\n[%s]\nmap = %s\nchannel = %s\ninvert = %s\nempty = %.4g\nfill = %.4g\nmix = %.4g\ncombine = %s\nsecond_map = %s\nsecond_channel = %s\nsecond_invert = %s\n",
			CHANNEL_NAMES[c], SEMANTIC_KEYS[s.kind], PICK_KEYS[s.pick], yes(s.invert), s.empty, s.fill, s.mix, COMBINE_KEYS[s.combine],
			SEMANTIC_KEYS[s.second_kind], PICK_KEYS[s.second_pick], yes(s.second_invert))
	}
	return strings.to_string(b)
}

@(private = "file")
key_of :: proc(keys: [$E]string, v: string) -> (E, bool) {
	for k, e in keys do if strings.equal_fold(k, v) do return e, true
	return {}, false
}

// Reads a preset; unknown or bad lines are skipped. Allocated strings.
preset_from_text :: proc(text: string, fallback_name: string) -> (p: Preset, ok: bool) {
	p = BUILTIN_PRESETS[len(BUILTIN_PRESETS) - 1] // Custom's defaults
	p.builtin = false
	name, suffix := fallback_name, p.suffix
	slot := -1
	seen := false
	text := text
	for raw in strings.split_lines_iterator(&text) {
		line := raw
		if i := strings.index_byte(line, '#'); i >= 0 do line = line[:i]
		line = strings.trim_space(line)
		if line == "" do continue
		if strings.has_prefix(line, "[") && strings.has_suffix(line, "]") {
			slot = -1
			for c, i in CHANNEL_NAMES do if strings.equal_fold(line[1:len(line) - 1], c) do slot = i
			continue
		}
		k, _, v := strings.partition(line, "=")
		k, v = strings.trim_space(k), strings.trim_space(v)
		bool_of :: proc(v: string) -> bool { return v == "yes" || v == "on" || v == "true" || v == "1" }
		if slot < 0 {
			switch k {
			case "name": name = v
			case "suffix": suffix = v
			case "alpha": p.alpha = bool_of(v)
			case "bits": p.bits16 = v == "16"
			case "size": if e, px, k_ok := size_parse(v); k_ok { p.size = e; p.size_px = px }
			case "colour", "color": if e, k_ok := key_of(COLOUR_KEYS, v); k_ok do p.colour = e
			case: continue
			}
			seen = true
			continue
		}
		s := &p.slots[slot]
		switch k {
		case "map": if e, k_ok := key_of(SEMANTIC_KEYS, v); k_ok do s.kind = e
		case "channel": if e, k_ok := key_of(PICK_KEYS, v); k_ok do s.pick = e
		case "invert": s.invert = bool_of(v)
		case "empty": s.empty = clamp(f32(strconv.parse_f64(v) or_else f64(s.empty)), 0, 1)
		case "fill": s.fill = clamp(f32(strconv.parse_f64(v) or_else f64(s.fill)), 0, 1)
		case "mix": s.mix = clamp(f32(strconv.parse_f64(v) or_else f64(s.mix)), 0, 1)
		case "combine": if e, k_ok := key_of(COMBINE_KEYS, v); k_ok do s.combine = e
		case "second_map": if e, k_ok := key_of(SEMANTIC_KEYS, v); k_ok do s.second_kind = e
		case "second_channel": if e, k_ok := key_of(PICK_KEYS, v); k_ok do s.second_pick = e
		case "second_invert": s.second_invert = bool_of(v)
		case: continue
		}
		seen = true
	}
	p.name = strings.clone(name)
	p.suffix = strings.clone(suffix)
	p.path = ""
	return p, seen
}

// The user's presets folder ("" when there is no settings folder).
presets_dir :: proc(allocator := context.temp_allocator) -> string {
	dir := settings_dir(allocator)
	if dir == "" do return ""
	p, _ := filepath.join({dir, "presets"}, allocator)
	return p
}

preset_load_file :: proc(path: string) -> (p: Preset, ok: bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil do return
	p, ok = preset_from_text(string(data), filepath.stem(path))
	if !ok { preset_destroy(&p); return }
	p.path = strings.clone(path)
	return p, true
}

preset_save_file :: proc(p: Preset, path: string) -> bool {
	_ = os.make_directory_all(filepath.dir(path))
	text := preset_to_text(p, context.temp_allocator)
	return os.write_entire_file(path, transmute([]u8)text) == nil
}

// Every preset: the built-in ones, then the user's (sorted by name).
presets_list :: proc(allocator := context.allocator) -> [dynamic]Preset {
	out := make([dynamic]Preset, allocator)
	for p in BUILTIN_PRESETS do append(&out, preset_clone(p))
	dir := presets_dir()
	if dir == "" do return out
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return out
	user := make([dynamic]Preset, context.temp_allocator)
	for e in entries {
		if e.type == .Directory || !strings.equal_fold(filepath.ext(e.name), ".ini") do continue
		path, _ := filepath.join({dir, e.name}, context.temp_allocator)
		if p, ok := preset_load_file(path); ok do append(&user, p)
	}
	slice.sort_by(user[:], proc(a, b: Preset) -> bool { return strings.to_lower(a.name, context.temp_allocator) < strings.to_lower(b.name, context.temp_allocator) })
	append(&out, ..user[:])
	return out
}

presets_destroy :: proc(list: ^[dynamic]Preset) {
	for &p in list do preset_destroy(&p)
	delete(list^)
	list^ = nil
}

// A preset by name (case ignored), a key of its name ("orm"), or a file.
preset_find :: proc(list: []Preset, what: string) -> (Preset, bool) {
	for p in list do if strings.equal_fold(p.name, what) do return p, true
	for p in list {
		// The first word of the name, or the suffix without its "_".
		first := p.name
		if i := strings.index_any(first, " :("); i > 0 do first = first[:i]
		if strings.equal_fold(first, what) || strings.equal_fold(strings.trim_left(p.suffix, "_"), strings.trim_left(what, "_")) do return p, true
	}
	// A part of one name only ("HDRP", "Colour + roughness").
	want := strings.to_lower(strings.trim_space(what), context.temp_allocator)
	found, n := Preset{}, 0
	if want != "" {
		for p in list do if strings.contains(strings.to_lower(p.name, context.temp_allocator), want) { found = p; n += 1 }
	}
	if n == 1 do return found, true
	return {}, false
}

// A file name made from a preset's name: letters, digits, - and _.
preset_file_name :: proc(name: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for r in name {
		switch {
		case (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_': strings.write_rune(&b, r)
		case r == ' ' || r == '+': strings.write_byte(&b, '_')
		case r > 127: strings.write_rune(&b, r)
		}
	}
	if strings.builder_len(b) == 0 do strings.write_string(&b, "preset")
	strings.write_string(&b, ".ini")
	return strings.to_string(b)
}

// The built-in presets' names once more, as a list the translation template
// picks up (tools/potgen reads *_LABELS); the self-test checks they match.
BUILTIN_PRESET_LABELS := []string {
	"ORM (glTF, Unreal)", "RMA", "Unity HDRP mask map", "Unity metallic + smoothness",
	"Colour + roughness (A)", "Colour + opacity (A)", "Colour + height (A)",
	"NOH: normal XY, AO, height", "Normal XY + roughness + AO", "Specular + gloss (A)",
	"Gothic: FX (specular)", "Gothic: ORM (DX12)", "Gothic: OR (DX12)", "Custom",
}

// Names packed textures go by besides the presets' suffixes.
@(private = "file")
PACKED_ALIASES := [][2]string {
	{"arm", "_ORM"}, {"orm", "_ORM"},
	{"maskmap", "_MaskMap"}, {"mods", "_MaskMap"},
	{"metallicsmoothness", "_MetallicSmoothness"}, {"metalsmooth", "_MetallicSmoothness"},
	{"basecolorroughness", "_BaseColorRough"}, {"basecoloropacity", "_BaseColorAlpha"},
	{"albedotransparency", "_BaseColorAlpha"}, {"specularsmoothness", "_SpecGloss"},
}

// Which preset a packed texture was made with, by its name: its last word
// (a resolution tag aside: Bricks_ORM_2k, Bricks076C_2K_ORM) is a preset's
// suffix or a common name for one (ARM, MaskMap...). Two words joined count
// too (Mask_Map). Returns the preset's index in `list`.
preset_for_packed :: proc(path: string, list: []Preset) -> (index: int, ok: bool) {
	stem := strings.to_lower(filepath.stem(filepath.base(path)), context.temp_allocator)
	words := strings.fields_proc(stem, proc(r: rune) -> bool { return r == '_' || r == '-' || r == '.' || r == ' ' })
	defer delete(words)
	is_res :: proc(w: string) -> bool {
		digits := strings.trim_right(w, "kpx")
		if len(digits) == 0 || len(digits) == len(w) && len(w) < 3 do return false
		for c in digits do if c < '0' || c > '9' do return false
		return true
	}
	n := len(words)
	for n > 1 && is_res(words[n - 1]) do n -= 1
	find :: proc(word: string, list: []Preset) -> (int, bool) {
		for p, i in list do if strings.equal_fold(strings.trim_left(p.suffix, "_-"), word) do return i, true
		for a in PACKED_ALIASES do if a[0] == word {
			for p, i in list do if p.suffix == a[1] do return i, true
		}
		return -1, false
	}
	if n >= 1 {
		if i, f := find(words[n - 1], list); f do return i, true
	}
	if n >= 2 {
		if i, f := find(strings.concatenate({words[n - 2], words[n - 1]}, context.temp_allocator), list); f do return i, true
	}
	return -1, false
}
