package adsorption

// Batch: every material in a folder packed with one preset. The maps are
// grouped by name (Bricks_Color, Bricks_Roughness, Bricks_AO... are one
// material), each material is packed on its own and written next to its
// maps as <material><suffix>.png. Files that are packed maps already (ORM,
// mask maps, the preset's own suffix) are left alone.

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "aftermath:bitmap"

Batch_Group :: struct {
	dir, base, res: string, // allocated
	res_before:     bool,
	files:          [Semantic]string, // allocated; "" = none
}

batch_groups_destroy :: proc(groups: ^[dynamic]Batch_Group) {
	for &g in groups {
		delete(g.dir); delete(g.base); delete(g.res)
		for f in g.files do delete(f)
	}
	delete(groups^)
	groups^ = nil
}

// The materials in `dir` (and its subfolders when recursive), sorted by
// folder and name. extra_packed: the preset's suffix (its output is skipped).
batch_scan :: proc(dir: string, recursive: bool, extra_packed: string) -> [dynamic]Batch_Group {
	groups: [dynamic]Batch_Group
	scan_dir(&groups, dir, recursive, extra_packed, 0)
	slice.sort_by(groups[:], proc(a, b: Batch_Group) -> bool {
		if a.dir != b.dir do return a.dir < b.dir
		if a.base != b.base do return a.base < b.base
		return a.res < b.res
	})
	return groups
}

@(private = "file")
scan_dir :: proc(groups: ^[dynamic]Batch_Group, dir: string, recursive: bool, extra_packed: string, depth: int) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		full, _ := filepath.join({dir, e.name}, context.temp_allocator)
		if e.type == .Directory {
			if recursive && depth < 16 do scan_dir(groups, full, recursive, extra_packed, depth + 1)
			continue
		}
		if !is_image_name(e.name) do continue
		info := classify(e.name, extra_packed)
		if !info.ok || info.packed do continue
		g: ^Batch_Group
		for &x in groups do if x.dir == dir && strings.equal_fold(x.base, info.base) && strings.equal_fold(x.res, info.res) do g = &x
		if g == nil {
			append(groups, Batch_Group{dir = strings.clone(dir), base = strings.clone(info.base), res = strings.clone(info.res), res_before = info.res_before})
			g = &groups[len(groups) - 1]
		}
		if g.files[info.kind] == "" do g.files[info.kind] = strings.clone(full)
	}
}

// The maps a preset needs, with the ones that can stand in for them.
preset_kinds :: proc(p: Preset) -> (kinds: bit_set[Semantic]) {
	for s in p.slots {
		kinds += {s.kind}
		if s.combine != .None do kinds += {s.second_kind}
	}
	if .Smoothness in kinds do kinds += {.Roughness}
	if .Roughness in kinds do kinds += {.Smoothness}
	if .Opacity in kinds do kinds += {.Albedo}
	kinds -= {.None}
	return
}

// The four channels' inputs for a preset from a material (the sources are
// not retained: the material keeps them).
inputs_from_material :: proc(p: Preset, m: ^Material) -> (inputs: [4]Slot_Input) {
	for def, c in p.slots {
		d := def
		src, flip, pick := material_pick(m, d.kind, d.pick)
		if flip do d.invert = !d.invert
		d.pick = pick
		inputs[c] = {def = d, src = src}
		if d.combine != .None && src != nil {
			s2, flip2, pick2 := material_pick(m, d.second_kind, d.second_pick)
			if flip2 do inputs[c].def.second_invert = !d.second_invert
			inputs[c].def.second_pick = pick2
			inputs[c].second = s2
		}
	}
	return
}

Batch_Outcome :: enum { Packed, Exists, Nothing, Failed }

// Packs one material. out_path: temp-allocated; why: what failed.
batch_pack_one :: proc(g: Batch_Group, p: Preset, overwrite: bool) -> (outcome: Batch_Outcome, out_path: string, why: string) {
	name := packed_name(g.base, g.res, g.res_before, p.suffix)
	out_path, _ = filepath.join({g.dir, name}, context.temp_allocator)
	if !overwrite && os.exists(out_path) do return .Exists, out_path, ""

	m: Material
	defer material_clear(&m)
	for k in preset_kinds(p) {
		if g.files[k] == "" do continue
		s, load_why := source_load(g.files[k])
		if s == nil do return .Failed, out_path, strings.concatenate({filepath.base(g.files[k]), ": ", load_why}, context.temp_allocator)
		m[k] = s
	}
	inputs := inputs_from_material(p, &m)
	any := false
	for s in inputs do if s.src != nil do any = true
	if !any do return .Nothing, out_path, ""
	w, h, _ := target_size(input_sources(inputs[:]), p.size, p.size_px)
	img := pack(inputs, w, h, p.alpha, p.bits16)
	defer bitmap.image_destroy(&img)
	if !bitmap.image_save_png(img, out_path) do return .Failed, out_path, "could not write"
	return .Packed, out_path, ""
}
