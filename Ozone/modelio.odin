package ozone

// OzoneUV's part of reading and writing models; the readers and writers
// themselves are Aftermath's (aftermath:model). Here: the settings OzoneUV
// gives them, lightmap UVs and --describe.

import "base:runtime"
import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "aftermath:gpu"
import "aftermath:model"
import "aftermath:uv"

// Before main (also in ozoneuv.dll): the name written into exported files,
// and OzoneUV's environment variables for the converter plugins.
@(init)
model_settings :: proc "contextless" () {
	context = runtime.default_context()
	model.program_name = "OzoneUV"
	model.program_note = "UV unwrapper"
	model.converters_ini = os.get_env("OZONE_CONVERTERS", context.allocator)
	model.blender_path = os.get_env("OZONE_BLENDER", context.allocator)
	if os.get_env("OZONE_GPU", context.temp_allocator) == "0" do gpu.disabled = "switched off (OZONE_GPU=0)"
	uv.trace_packing = os.get_env("OZONE_TRACE", context.temp_allocator) != ""
	uv.debug_stack = os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != ""
	uv.debug_xatlas = os.get_env("OZONE_PREPACK", context.temp_allocator) != ""
	uv.debug_straighten = os.get_env("OZONE_STRAIGHTDEBUG", context.temp_allocator) != ""
	uv.force_straighten = os.get_env("OZONE_STRAIGHTFORCE", context.temp_allocator) != ""
}

// ---------------------------------------------------------------------------
// Lightmap UVs (docs/export.md): a second unwrap made for lightmaps. No
// overlaps at all (stacking and hidden-face stacking off), padding in
// lightmap texels, fewer and rounder charts (lower quality), no pack cuts.

LIGHTMAP_RES :: 128
LIGHTMAP_PADDING :: 2

lightmap_params :: proc(p: Unwrap_Params, res := LIGHTMAP_RES, padding := LIGHTMAP_PADDING) -> Unwrap_Params {
	q := p
	q.resolution = clamp(res, 64, 16384)
	q.padding = clamp(max(padding, 2), 2, 64)
	q.stack, q.mirror, q.stack_offset = false, false, false
	if q.hidden == .Stack do q.hidden = .Shrink // shrunk hidden charts still have their own space
	q.quality = min(q.quality, 0.2)
	return q
}

// Overlap check for the selftest: lightmap UV triangles sampled on a grid
// `n` x `n` (sample points at cell centres); returns the samples covered by
// two different charts, and the texels (at `res`) a conservative footprint
// of two different charts shares (0 with padding >= 2 texels).
lightmap_overlaps :: proc(m: Mesh, r: Unwrap_Result, res: int) -> (shared_samples, shared_texels: int) {
	n := 4 * res
	owner := make([]i32, n * n, context.temp_allocator)
	tex_owner := make([]i32, res * res, context.temp_allocator)
	for &o in owner do o = -1
	for &o in tex_owner do o = -1
	shared_s := make([]bool, n * n, context.temp_allocator)
	shared_t := make([]bool, res * res, context.temp_allocator)
	for t in 0 ..< triangle_count(m) {
		ch := r.face_chart[t]
		a, b, c := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		lo := linalg.min(a, linalg.min(b, c))
		hi := linalg.max(a, linalg.max(b, c))
		// Samples strictly inside.
		area := linalg.cross(b - a, c - a)
		if area != 0 {
			x0, x1 := max(int(lo.x * f32(n)) - 1, 0), min(int(hi.x * f32(n)) + 1, n - 1)
			y0, y1 := max(int(lo.y * f32(n)) - 1, 0), min(int(hi.y * f32(n)) + 1, n - 1)
			for y in y0 ..= y1 do for x in x0 ..= x1 {
				q := [2]f32{(f32(x) + 0.5) / f32(n), (f32(y) + 0.5) / f32(n)}
				w0 := linalg.cross(b - q, c - q) / area
				w1 := linalg.cross(c - q, a - q) / area
				w2 := 1 - w0 - w1
				if w0 <= 1e-6 || w1 <= 1e-6 || w2 <= 1e-6 do continue
				i := y * n + x
				if owner[i] >= 0 && owner[i] != ch do shared_s[i] = true
				owner[i] = ch
			}
		}
		// Texels the triangle's bounding box touches (conservative).
		x0, x1 := max(int(lo.x * f32(res)), 0), min(int(hi.x * f32(res)), res - 1)
		y0, y1 := max(int(lo.y * f32(res)), 0), min(int(hi.y * f32(res)), res - 1)
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			// Only texels the triangle really reaches: distance from the texel's
			// square to the triangle, tested with the corners and centre.
			if !tri_touches_cell(a * f32(res), b * f32(res), c * f32(res), f32(x), f32(y)) do continue
			i := y * res + x
			if tex_owner[i] >= 0 && tex_owner[i] != ch do shared_t[i] = true
			tex_owner[i] = ch
		}
	}
	for s in shared_s do if s do shared_samples += 1
	for s in shared_t do if s do shared_texels += 1
	return
}

// Whether triangle abc (in texel units) overlaps the unit cell at (x, y):
// separating axes of the cell and the triangle's edges.
@(private = "file")
tri_touches_cell :: proc(a, b, c: [2]f32, x, y: f32) -> bool {
	lo := linalg.min(a, linalg.min(b, c))
	hi := linalg.max(a, linalg.max(b, c))
	if hi.x < x || lo.x > x + 1 || hi.y < y || lo.y > y + 1 do return false
	pts := [3][2]f32{a, b, c}
	cell := [4][2]f32{{x, y}, {x + 1, y}, {x + 1, y + 1}, {x, y + 1}}
	for k in 0 ..< 3 {
		e := pts[(k + 1) % 3] - pts[k]
		nrm := [2]f32{-e.y, e.x}
		tri_min, tri_max := max(f32), -max(f32)
		for q in pts { d := linalg.dot(nrm, q); tri_min = min(tri_min, d); tri_max = max(tri_max, d) }
		cmin, cmax := max(f32), -max(f32)
		for q in cell { d := linalg.dot(nrm, q); cmin = min(cmin, d); cmax = max(cmax, d) }
		if cmax < tri_min || cmin > tri_max do return false
	}
	return true
}

// --describe FILE: what a model file holds as OzoneUV reads it (objects,
// materials, UV sets), to check export round trips.
describe_model :: proc(path: string) -> int {
	m, ok := mesh_load(path)
	if !ok { fmt.eprintf("%s: %s\n", path, mesh_load_error); return 1 }
	defer mesh_destroy(&m)
	fmt.printfln("%s: %d vertices, %d triangles, UVs %v", filepath.base(path), len(m.positions), triangle_count(m), len(m.uvs) == len(m.indices))
	tris := make([]int, len(m.objects), context.temp_allocator)
	for o in m.face_object do if o >= 0 && int(o) < len(tris) do tris[o] += 1
	fmt.printfln("objects: %d", len(m.objects))
	for o, i in m.objects {
		t, r, s, trs := model.matrix_to_trs(o.world)
		fmt.printfln("  %q / %q: %d triangles, T %.3g R %.3g S %.3g%s", o.name, o.group, tris[i], t, r, s, trs ? "" : " (shear)")
	}
	used := make([]int, len(m.materials), context.temp_allocator)
	for mt in m.face_material do if mt >= 0 && int(mt) < len(used) do used[mt] += 1
	fmt.printfln("materials: %d", len(m.materials))
	for mt, i in m.materials do fmt.printfln("  %q: %d triangles, colour %.3g, texture %q%s", mt.name, used[i], mt.base_color, mt.texture, mt.embedded > 0 ? fmt.tprintf(" (embedded, %d bytes)", len(m.embedded[mt.embedded - 1])) : "")
	if len(m.mtllibs) > 0 do fmt.printfln("mtllib: %v", m.mtllibs[:])
	return 0
}
