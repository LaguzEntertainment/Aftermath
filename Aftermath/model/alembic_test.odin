package model

import "core:os"
import "core:path/filepath"
import "core:testing"
import "aftermath:mesh"
import "core:math/linalg"

// Taken from OzoneUV's Alembic selftest.
@(test)
test_alembic_round_trip :: proc(t: ^testing.T) {
	// A cube of quads with a UV per corner, written and read back.
	cube: Scene
	defer scene_destroy(&cube)
	quads := [6][4][3]f32{
		{{0, 0, 0}, {0, 1, 0}, {1, 1, 0}, {1, 0, 0}}, {{0, 0, 1}, {1, 0, 1}, {1, 1, 1}, {0, 1, 1}},
		{{0, 0, 0}, {1, 0, 0}, {1, 0, 1}, {0, 0, 1}}, {{0, 1, 0}, {0, 1, 1}, {1, 1, 1}, {1, 1, 0}},
		{{0, 0, 0}, {0, 0, 1}, {0, 1, 1}, {0, 1, 0}}, {{1, 0, 0}, {1, 1, 0}, {1, 1, 1}, {1, 0, 1}},
	}
	b: Builder
	defer delete(b.index)
	uvs := make([dynamic][2]f32, context.temp_allocator)
	uv_index := make([dynamic]u32, context.temp_allocator)
	for qi in 0 ..< 6 do for c in 0 ..< 4 do append(&uvs, [2]f32{f32(qi) / 6 + 0.1 * f32(c % 2), 0.1 * f32(c / 2)})
	for q, qi in quads {
		for k in 1 ..< 3 {
			append(&b.mesh.face_poly, i32(qi + 1))
			for c in ([3]int{0, k, k + 1}) {
				append(&b.mesh.indices, builder_add(&b, q[c]))
				append(&uv_index, u32(4 * qi + c))

			}
		}
	}
	cube = b.mesh
	mesh.compute_smooth_normals(&cube.mesh)
	polygons_finish(&cube)
	dir := os.temp_directory(context.temp_allocator) or_else "."
	path, _ := filepath.join({dir, "ozone_abc_test.abc"}, context.temp_allocator)
	defer os.remove(path)
	saved := save_abc(path, cube, uvs[:], uv_index[:])
	back, ok := load_abc(path)
	defer scene_destroy(&back)
	worst: f32
	if ok && len(back.uvs) == len(back.indices) && len(back.indices) == len(cube.indices) {
		// Same triangles: each read corner's UV is that of the same position in the cube.
		for c in 0 ..< len(back.indices) {
			pos := back.positions[back.indices[c]]
			best := f32(1e9)
			for c2 in 0 ..< len(cube.indices) do if cube.positions[cube.indices[c2]] == pos do best = min(best, linalg.length(uvs[uv_index[c2]] - back.uvs[c]))
			worst = max(worst, best)
		}
	} else do worst = 1e9
	same_winding := true
	if ok do for t in 0 ..< mesh.triangle_count(back) {
		a, bb, c := back.positions[back.indices[3 * t]], back.positions[back.indices[3 * t + 1]], back.positions[back.indices[3 * t + 2]]
		n := linalg.cross(bb - a, c - a)
		ctr := (a + bb + c) / 3 - {0.5, 0.5, 0.5}
		if linalg.dot(n, ctr) <= 0 do same_winding = false // outward, as written
	}
	polys := 0
	if ok do for t in 0 ..< len(back.face_poly) do if t == 0 || back.face_poly[t] != back.face_poly[t - 1] do polys += 1
	testing.expectf(t, saved && ok && len(back.positions) == 8 && polys == 6 && worst < 1e-6 && same_winding,
		"cube of quads written and read back: %d vertices, %d polygons, UV error %.1e, winding kept %v (%s)", len(back.positions), polys, worst, same_winding, ok ? "" : mesh_load_error)
}
