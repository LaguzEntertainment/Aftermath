package adsorption

// Adsorption: channel packing for game textures. Drop the maps of a
// material in, pick a preset (ORM, Unity mask map, colour + roughness...),
// save; or point it at a folder and pack every material in it. The GUI is in
// gui.odin, the packing in pack.odin, the presets in presets.odin.

import "core:fmt"
import "core:hash"
import "core:slice"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "aftermath:bitmap"
import "aftermath:platform"

main :: proc() {
	args := platform.utf8_args()[1:]
	// Files only (also what "Open with" / dropping files on the exe gives):
	// the GUI with them loaded.
	all_files := len(args) > 0
	for a in args do if strings.has_prefix(a, "-") do all_files = false
	if all_files {
		gui(args)
		return
	}
	// Hidden: drives the real GUI and saves screenshots (OUT.png and
	// OUT_result.png), then exits.
	if len(args) >= 3 && args[0] == "--autotest" {
		gui(args[1:len(args) - 1], args[len(args) - 1])
		return
	}
	if len(args) > 0 do os.exit(cli(args))
	gui(nil)
}

// ---------------------------------------------------------------------------
// Command line

USAGE :: `adsorption [FILE...]           open the GUI (with the files' material loaded)
adsorption [pack options]       pack one texture:
  --preset NAME|FILE.ini        the recipe (default ORM); --presets lists them
  --set FILE                    fill the channels from FILE's material set (its
                                siblings by name: _Color, _Roughness, _AO...)
  --r FILE[:CH]                 the map for R (also --g, --b, --a); CH is the
                                file's value to take: r, g, b, a or l (luminance)
  --invert CHANNELS             invert these output channels, e.g. --invert ga
  --size S                      largest (default), smallest, or the long side in
                                pixels (1500, 2k...); the aspect is kept
  --bits 8|16                   bits per channel
  --alpha on|off                write an alpha channel
  -o OUT                        the file to write (default: next to the first
                                map, named <material><suffix>.png)
adsorption --batch DIR [--preset NAME] [--recursive] [--overwrite]
                                pack every material in DIR
adsorption --split FILE [DIR]   write each channel of FILE as a greyscale PNG
adsorption --presets            list the presets
adsorption --selftest           check routing, resizing, presets and names
`

cli :: proc(args: []string) -> int {
	switch args[0] {
	case "--help", "-h":
		fmt.print(USAGE)
		return 0
	case "--selftest":
		return selftest()
	case "--presets":
		list := presets_list()
		defer presets_destroy(&list)
		for p in list {
			fmt.printf("%-36s %-20s %-4s%s  R=%s G=%s B=%s A=%s\n", p.name, p.suffix, p.alpha ? "RGBA" : "RGB", p.bits16 ? " 16-bit" : "",
				SEMANTIC_KEYS[p.slots[0].kind], SEMANTIC_KEYS[p.slots[1].kind], SEMANTIC_KEYS[p.slots[2].kind],
				p.alpha ? SEMANTIC_KEYS[p.slots[3].kind] : "-")
		}
		if dir := presets_dir(); dir != "" do fmt.println("\nyour presets:", dir)
		return 0
	case "--split":
		if len(args) < 2 { fmt.eprint(USAGE); return 2 }
		n, _, why := split_channels(args[1], len(args) > 2 ? args[2] : "")
		if why != "" { fmt.eprintfln("split failed: %s", why); return 1 }
		fmt.printfln("wrote %d channel file(s) next to %s", n, args[1])
		list := presets_list()
		defer presets_destroy(&list)
		if i, found := preset_for_packed(args[1], list[:]); found {
			p := list[i]
			fmt.printfln("it looks like %s:", p.name)
			for s, c in p.slots do if c < 3 || p.alpha do fmt.printfln("  %s  %s", CHANNEL_NAMES[c], SEMANTIC_NAMES[s.kind])
		}
		return 0
	case "--batch":
		return cli_batch(args[1:])
	}
	return cli_pack(args)
}

@(private = "file")
cli_preset :: proc(what: string) -> (p: Preset, ok: bool) {
	if strings.has_suffix(strings.to_lower(what, context.temp_allocator), ".ini") && os.exists(what) do return preset_load_file(what)
	list := presets_list()
	defer presets_destroy(&list)
	found, f_ok := preset_find(list[:], what)
	if !f_ok { fmt.eprintfln("no preset %q (--presets lists them)", what); return }
	return preset_clone(found), true
}

@(private = "file")
cli_batch :: proc(args: []string) -> int {
	if len(args) < 1 { fmt.eprint(USAGE); return 2 }
	dir := args[0]
	preset_name := "ORM"
	recursive, overwrite := false, false
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--recursive": recursive = true
		case "--overwrite": overwrite = true
		case "--preset":
			if i + 1 >= len(args) { fmt.eprintln("missing value for --preset"); return 2 }
			preset_name = args[i + 1]; i += 1
		case: fmt.eprintln("unknown option", args[i]); return 2
		}
	}
	p, ok := cli_preset(preset_name)
	if !ok do return 2
	defer preset_destroy(&p)
	groups := batch_scan(dir, recursive, p.suffix)
	defer batch_groups_destroy(&groups)
	t0 := time.tick_now()
	counts: [Batch_Outcome]int
	for g in groups {
		outcome, out, why := batch_pack_one(g, p, overwrite)
		counts[outcome] += 1
		switch outcome {
		case .Packed: fmt.println("packed ", out)
		case .Exists: fmt.println("exists ", out, "(--overwrite replaces it)")
		case .Nothing: fmt.printfln("skipped %s (none of the maps %s needs)", g.base, p.name)
		case .Failed: fmt.eprintfln("FAILED %s: %s", out, why)
		}
		free_all(context.temp_allocator)
	}
	fmt.printfln("%d packed, %d already there, %d without maps, %d failed (%d material(s), %.1f s)",
		counts[.Packed], counts[.Exists], counts[.Nothing], counts[.Failed], len(groups), time.duration_seconds(time.tick_since(t0)))
	return counts[.Failed] > 0 ? 1 : 0
}

@(private = "file")
cli_pack :: proc(args: []string) -> int {
	preset_name, set_file, out := "ORM", "", ""
	files: [4]string
	invert_list := ""
	size, bits, alpha := "", "", ""
	for i := 0; i < len(args); i += 1 {
		if i + 1 >= len(args) { fmt.eprintln("missing value for", args[i]); return 2 }
		v := args[i + 1]
		switch args[i] {
		case "--preset": preset_name = v
		case "--set": set_file = v
		case "--r": files[0] = v
		case "--g": files[1] = v
		case "--b": files[2] = v
		case "--a": files[3] = v
		case "--invert": invert_list = strings.to_lower(v, context.temp_allocator)
		case "--size": size = v
		case "--bits": bits = v
		case "--alpha": alpha = v
		case "-o", "--out": out = v
		case: fmt.eprintln("unknown option", args[i]); fmt.eprint(USAGE); return 2
		}
		i += 1
	}
	p, ok := cli_preset(preset_name)
	if !ok do return 2
	defer preset_destroy(&p)
	if size != "" {
		e, px, s_ok := size_parse(size)
		if !s_ok { fmt.eprintfln("--size takes largest, smallest or the long side in pixels (%d to %d; 2k works too)", SIZE_MIN, SIZE_MAX); return 2 }
		p.size, p.size_px = e, px
	}
	if bits != "" do p.bits16 = bits == "16"
	if alpha != "" do p.alpha = alpha == "on" || alpha == "yes"

	m: Material
	defer material_clear(&m)
	if set_file != "" {
		paths, kinds := find_siblings(set_file)
		defer { for s in paths do delete(s); delete(paths); delete(kinds) }
		for path, i in paths {
			if kinds[i] == .None || m[kinds[i]] != nil do continue
			s, why := source_load(path)
			if s == nil { fmt.eprintfln("could not load %s (%s)", path, why); return 1 }
			m[kinds[i]] = s
		}
	}
	inputs := inputs_from_material(p, &m)
	own: [4]^Source
	defer for &s in own do source_release(&s)
	first_path := ""
	for f, c in files {
		if f == "" do continue
		path, pick_text := f, ""
		// FILE:CH, but not a drive letter (C:\...).
		if i := strings.last_index_byte(f, ':'); i > 1 && len(f) - i <= 2 do path, pick_text = f[:i], f[i + 1:]
		s, why := source_load(path)
		if s == nil { fmt.eprintfln("could not load %s (%s)", path, why); return 1 }
		own[c] = s
		inputs[c].src = s
		inputs[c].second = nil
		if pick_text != "" {
			found := false
			for k, e in PICK_KEYS do if k == strings.to_lower(pick_text, context.temp_allocator) { inputs[c].def.pick = e; found = true }
			if !found { fmt.eprintfln("unknown channel %q (r, g, b, a or l)", pick_text); return 2 }
		}
	}
	for ch, c in ([4]u8{'r', 'g', 'b', 'a'}) do if strings.index_byte(invert_list, ch) >= 0 do inputs[c].def.invert = !inputs[c].def.invert

	for s in inputs do if s.src != nil && first_path == "" do first_path = s.src.path
	w, h, size_ok := target_size(input_sources(inputs[:]), p.size, p.size_px)
	if !size_ok || (first_path == "" && out == "") { fmt.eprintln("no maps given (--set FILE, or --r/--g/--b/--a FILE)"); return 2 }
	if out == "" do out = output_path(first_path, p.suffix, context.temp_allocator)
	t0 := time.tick_now()
	img := pack(inputs, w, h, p.alpha, p.bits16)
	defer bitmap.image_destroy(&img)
	if !bitmap.image_save_png(img, out) { fmt.eprintln("could not write", out); return 1 }
	for s, c in inputs {
		if c == 3 && !p.alpha do continue
		what := s.src != nil ? fmt.tprintf("%s:%s%s", filepath.base(s.src.path), PICK_KEYS[s.def.pick], s.def.invert ? " inverted" : "") : fmt.tprintf("%.3g", s.def.empty)
		fmt.printfln("  %s  %-18s %s", CHANNEL_NAMES[c], SEMANTIC_NAMES[s.def.kind], what)
	}
	fmt.printfln("wrote %s (%dx%d, %s, %d-bit, %.0f ms); import it %s", out, w, h, p.alpha ? "RGBA" : "RGB", p.bits16 ? 16 : 8,
		time.duration_milliseconds(time.tick_since(t0)), p.colour == .Linear ? "with sRGB off (linear)" : "with sRGB on (colour in RGB)")
	return 0
}

// ---------------------------------------------------------------------------
// Self-test: exact routing, inversion, constants, resizing, the Bits
// combine through a real 8-bit file, presets through their text form, file
// names, and the same bits on a second run.

selftest :: proc() -> int {
	failures := 0
	check :: proc(failures: ^int, ok: bool, what: string, args: ..any) {
		if !ok {
			fmt.printf("FAILED: ")
			fmt.printfln(what, ..args)
			failures^ += 1
		}
	}

	// Four sources with different values in every channel, 7 x 5.
	W, H :: 7, 5
	srcs: [4]^Source
	for k in 0 ..< 4 {
		px := make([]f32, W * H * 4, context.temp_allocator)
		for i in 0 ..< W * H do for c in 0 ..< 4 do px[i * 4 + c] = f32((i * 7 + c * 31 + k * 57) % 256) / 255
		srcs[k] = source_from_floats(W, H, px)
	}
	defer for &s in srcs do source_release(&s)
	val :: proc(s: ^Source, i, c: int) -> f32 { return f32(s.px[i * 4 + c]) / 65535 }

	// Routing: R <- source 2's B, G <- source 0's A (inverted), B <- empty 0.25, A <- source 3's R.
	inputs: [4]Slot_Input
	inputs[0] = {def = {pick = .B}, src = srcs[2]}
	inputs[1] = {def = {pick = .A, invert = true}, src = srcs[0]}
	inputs[2] = {def = {empty = 0.25}}
	inputs[3] = {def = {pick = .R}, src = srcs[3]}
	img := pack(inputs, W, H, true, false)
	worst: f32
	for i in 0 ..< W * H {
		want := [4]f32{val(srcs[2], i, 2), 1 - val(srcs[0], i, 3), 0.25, val(srcs[3], i, 0)}
		for c in 0 ..< 4 do worst = max(worst, abs(img.px[i * 4 + c] - want[c]))
	}
	check(&failures, worst < 1e-6, "routing: max error %v", worst)
	bitmap.image_destroy(&img)

	// Luminance of a grey source is the grey.
	{
		px := make([]f32, 4 * 4, context.temp_allocator)
		for i in 0 ..< 4 do px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3] = f32(i) / 3, f32(i) / 3, f32(i) / 3, 1
		g := source_from_floats(4, 1, px)
		defer source_release(&g)
		plane := source_plane(g, .Luma, 4, 1, context.temp_allocator)
		e: f32
		for i in 0 ..< 4 do e = max(e, abs(plane[i] - f32(i) / 3))
		check(&failures, e < 2e-5, "luminance of grey: error %v", e)
	}

	// Resizing: a constant stays constant; halving averages pairs; a ramp
	// enlarged stays monotonic and inside its range.
	{
		c := make([]f32, 13 * 9, context.temp_allocator)
		for &v in c do v = 0.3
		for size in ([][2]int{{5, 3}, {13, 9}, {40, 31}, {1, 1}}) {
			r := resample(c, 13, 9, size.x, size.y, context.temp_allocator)
			e: f32
			for v in r do e = max(e, abs(v - 0.3))
			check(&failures, e < 1e-5, "resize constant to %v: error %v", size, e)
		}
		stripes := []f32{0, 1, 0, 1, 0, 1, 0, 1}
		half := resample(stripes, 8, 1, 4, 1, context.temp_allocator)
		e: f32
		for v in half[1:3] do e = max(e, abs(v - 0.5)) // the ends see the clamped edge
		check(&failures, e < 1e-5, "halving stripes averages them: %v", half)
		ramp := []f32{0, 0.25, 0.5, 0.75, 1}
		big := resample(ramp, 5, 1, 23, 1, context.temp_allocator)
		mono := true
		for i in 1 ..< len(big) do if big[i] < big[i - 1] || big[i] < 0 || big[i] > 1 do mono = false
		check(&failures, mono, "enlarged ramp stays monotonic: %v", big)
	}

	// Sizes from the policy.
	{
		a := source_from_floats(300, 200, make([]f32, 300 * 200 * 4, context.temp_allocator))
		b := source_from_floats(64, 64, make([]f32, 64 * 64 * 4, context.temp_allocator))
		defer { source_release(&a); source_release(&b) }
		list := []^Source{b, nil, a}
		w, h, _ := target_size(list, .Largest, 0); check(&failures, w == 300 && h == 200, "largest: %dx%d", w, h)
		w, h, _ = target_size(list, .Smallest, 0); check(&failures, w == 64 && h == 64, "smallest: %dx%d", w, h)
		w, h, _ = target_size(list, .Custom, 1024); check(&failures, w == 1024 && h == 683, "1024 keeps the aspect: %dx%d", w, h)
		w, h, _ = target_size(list, .Custom, 777); check(&failures, w == 777 && h == 518, "777 keeps the aspect: %dx%d", w, h)
		_, _, ok := target_size([]^Source{nil}, .Largest, 0); check(&failures, !ok, "no inputs, no size")
	}

	// Bits: two maps in one 8-bit channel, through a real PNG file.
	{
		pa := make([]f32, 2 * 4, context.temp_allocator)
		pb := make([]f32, 2 * 4, context.temp_allocator)
		pa[0], pa[4] = 0.4, 1
		pb[0], pb[4] = 0.8, 0
		sa := source_from_floats(2, 1, pa)
		sb := source_from_floats(2, 1, pb)
		defer { source_release(&sa); source_release(&sb) }
		ins: [4]Slot_Input
		ins[0] = {def = {pick = .R, combine = .Bits, second_pick = .R}, src = sa, second = sb}
		packed := pack(ins, 2, 1, false, false)
		defer bitmap.image_destroy(&packed)
		path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "adsorption_selftest.png"}, context.temp_allocator)
		wrote := bitmap.image_save_png(packed, path)
		back, loaded := bitmap.image_load(path)
		defer bitmap.image_destroy(&back)
		os.remove(path)
		got := [2]int{-1, -1}
		if wrote && loaded do for i in 0 ..< 2 do got[i] = int(back.px[i * 4] * 255 + 0.5)
		// 0.4 -> 6 of 15 (high), 0.8 -> 12 (low): 6 * 16 + 12 = 108; 1 and 0 -> 15 * 16 + 0 = 240.
		check(&failures, got == {108, 240}, "bits 4+4 through a PNG: got %v, want [108, 240]", got)
		// 16 bits: 8 + 8.
		v := combine_values(0.4, 0.8, .Bits, 256)
		q := int(v * 65535 + 0.5)
		check(&failures, q == 102 * 256 + 204, "bits 8+8: got %d, want %d", q, 102 * 256 + 204)
	}

	// Presets survive their text form.
	for p in BUILTIN_PRESETS {
		text := preset_to_text(p, context.temp_allocator)
		back, ok := preset_from_text(text, "x")
		check(&failures, ok && preset_same(p, back) && back.name == p.name, "preset %q round trip", p.name)
		preset_destroy(&back)
	}
	// Finding a preset by part of its name or its suffix.
	for c in ([][2]string{{"orm", "_ORM"}, {"HDRP", "_MaskMap"}, {"_NOH", "_NOH"}, {"NRA", "_NRA"}, {"colour + roughness", "_BaseColorRough"}}) {
		p, ok := preset_find(BUILTIN_PRESETS, c[0])
		check(&failures, ok && p.suffix == c[1], "preset_find %q: got %q", c[0], p.suffix)
	}
	_, amb := preset_find(BUILTIN_PRESETS, "roughness")
	check(&failures, !amb, "preset_find: a part shared by several names finds none")
	// Sizes as text.
	{
		Case :: struct { text: string, policy: Size_Policy, px: int, ok: bool }
		for c in ([]Case{{"largest", .Largest, 0, true}, {"Smallest", .Smallest, 0, true}, {"1500", .Custom, 1500, true}, {"2k", .Custom, 2048, true}, {"0", .Largest, 0, false}, {"99999", .Largest, 0, false}, {"big", .Largest, 0, false}}) {
			pol, px, ok := size_parse(c.text)
			check(&failures, ok == c.ok && (!ok || (pol == c.policy && px == c.px)), "size_parse %q: %v %v %v", c.text, pol, px, ok)
		}
		p := preset_clone(BUILTIN_PRESETS[0])
		defer preset_destroy(&p)
		p.size, p.size_px = .Custom, 1500
		p.slots[1].fill, p.slots[1].mix = 0.25, 0.5
		back, ok := preset_from_text(preset_to_text(p, context.temp_allocator), "x")
		defer preset_destroy(&back)
		check(&failures, ok && preset_same(p, back), "custom size, fill and mix round trip: %v %v", back.size_px, back.slots[1])
	}

	// The empty value under transparent parts (fill) and mixed in (mix).
	{
		px := []f32{1, 1, 1, 1, 1, 1, 1, 0, 1, 1, 1, 0.5} // white: opaque, transparent, half
		s := source_from_floats(3, 1, px)
		defer source_release(&s)
		check(&failures, s.transparent, "a source with alpha below 1 is transparent")
		in_ := Slot_Input{def = {pick = .R, empty = 0, fill = 1}, src = s}
		got := pack_channel(in_, 3, 1, false, context.temp_allocator)
		check(&failures, abs(got[0] - 1) < 1e-3 && abs(got[1]) < 1e-3 && abs(got[2] - 0.5) < 1e-3, "fill: got %v, want [1, 0, 0.5]", got)
		in_.def.fill = 0
		got = pack_channel(in_, 3, 1, false, context.temp_allocator)
		check(&failures, abs(got[1] - 1) < 1e-3, "no fill keeps the map: got %v", got)
		in_.def.mix = 0.25
		got = pack_channel(in_, 3, 1, false, context.temp_allocator)
		check(&failures, abs(got[0] - 0.75) < 1e-3, "mix 25%% towards 0: got %v", got)
		in_.def = {pick = .A, empty = 0, fill = 1}
		got = pack_channel(in_, 3, 1, false, context.temp_allocator)
		check(&failures, abs(got[1]) < 1e-3 && abs(got[2] - 0.5) < 1e-3, "a channel taking the alpha isn't filled: got %v", got)
	}

	// A packed texture's kind from its name.
	{
		Case :: struct { name, suffix: string }
		for c in ([]Case{{"Bricks_ORM.png", "_ORM"}, {"Bricks076C_2K_ORM.png", "_ORM"}, {"brick_wall_arm_2k.png", "_ORM"}, {"Rock_Mask_Map.png", "_MaskMap"}, {"T_Rock_MaskMap.tga", "_MaskMap"}, {"rock_NOH_4096.png", "_NOH"}, {"Bricks_Color.png", ""}, {"orm.png", "_ORM"}, {"NW_CITY_WALL_01_FX.png", "_FX"}, {"OW_ROCK_OR.png", "_OR"}}) {
			i, ok := preset_for_packed(c.name, BUILTIN_PRESETS)
			got := ok ? BUILTIN_PRESETS[i].suffix : ""
			check(&failures, got == c.suffix, "preset_for_packed %s: got %q, want %q", c.name, got, c.suffix)
		}
	}
	// The translatable copy of the names must match the presets.
	check(&failures, len(BUILTIN_PRESET_LABELS) == len(BUILTIN_PRESETS), "preset labels: %d for %d presets", len(BUILTIN_PRESET_LABELS), len(BUILTIN_PRESETS))
	for p, i in BUILTIN_PRESETS {
		if i < len(BUILTIN_PRESET_LABELS) {
			check(&failures, BUILTIN_PRESET_LABELS[i] == p.name, "preset label %d: %q, want %q", i, BUILTIN_PRESET_LABELS[i], p.name)
		}
	}

	// File names.
	Case :: struct { name, base, res: string, kind: Semantic, ok, packed: bool }
	cases := []Case {
		{"Bricks076C_2K_Color.png", "Bricks076C", "2K", .Albedo, true, false},
		{"brick_wall_diff_2k.png", "brick_wall", "2k", .Albedo, true, false},
		{"Bricks076C_2K_AmbientOcclusion.png", "Bricks076C", "2K", .AO, true, false},
		{"brick_wall_rough_2k.png", "brick_wall", "2k", .Roughness, true, false},
		{"brick_wall_nor_gl_2k.png", "brick_wall", "2k", .Normal, true, false},
		{"brick_wall_arm_2k.png", "brick_wall", "2k", .None, false, true},
		{"T_Rock_BC.tga", "T_Rock", "", .Albedo, true, false},
		{"T_Rock_ORM.tga", "T_Rock", "", .None, false, true},
		{"Metal_Glossiness.jpg", "Metal", "", .Smoothness, true, false},
		{"leaf-opacity.png", "leaf", "", .Opacity, true, false},
		{"sand.png", "sand", "", .None, false, false},
		{"T_Rock_N.png", "T_Rock_N", "", .None, false, false}, // single letters are too ambiguous
	}
	for c in cases {
		info := classify(c.name)
		good := info.base == c.base && info.res == c.res && info.kind == c.kind && info.ok == c.ok && info.packed == c.packed
		check(&failures, good, "classify %s: got %v", c.name, info)
	}
	out := output_path("C:/tex/Bricks076C_2K_Color.png", "_ORM", context.temp_allocator)
	out2 := output_path("C:/tex/brick_wall_rough_2k.png", "_ORM", context.temp_allocator)
	check(&failures, filepath.base(out2) == "brick_wall_ORM_2k.png", "output name: %s", out2)
	check(&failures, filepath.base(out) == "Bricks076C_2K_ORM.png", "output name: %s", out)
	for c in ([][2]string{{"Bricks_ORM_R.png", "Bricks_MaskMap.png"}, {"NW_CITY_WALL_01_ROUGH.png", "NW_CITY_WALL_01_MaskMap.png"}, {"brick_wall_arm_2k_G.png", "brick_wall_MaskMap_2k.png"}, {"Bricks_Color_R.png", "Bricks_Color_R_MaskMap.png"}}) {
		got := filepath.base(output_path(c[0], "_MaskMap", context.temp_allocator))
		check(&failures, got == c[1], "output name from a split channel: %s, want %s", got, c[1])
	}

	// Same input, same bits: a resized pack twice.
	{
		px := make([]f32, 97 * 61 * 4, context.temp_allocator)
		seed: u32 = 7
		for &v in px { seed = seed * 1664525 + 1013904223; v = f32(seed >> 8) / f32(1 << 24) }
		s := source_from_floats(97, 61, px)
		defer source_release(&s)
		ins: [4]Slot_Input
		for c in 0 ..< 4 do ins[c] = {def = {pick = Pick(c), invert = c == 1}, src = s}
		digest :: proc(ins: [4]Slot_Input, w, h: int) -> u64 {
			img := pack(ins, w, h, true, true)
			defer bitmap.image_destroy(&img)
			return hash.fnv64a(slice.to_bytes(img.px))
		}
		a, b := digest(ins, 211, 150), digest(ins, 211, 150)
		check(&failures, a == b, "same bits on a second run")
		c := digest(ins, 40, 20)
		check(&failures, c == digest(ins, 40, 20), "same bits when shrinking")
	}

	fmt.println(failures == 0 ? "selftest OK" : fmt.tprintf("selftest FAILED (%d)", failures))
	return failures == 0 ? 0 : 1
}
