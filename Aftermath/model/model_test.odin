package model

import "core:os"
import "core:path/filepath"
import "core:testing"
import "aftermath:mesh"

// Writes two parts to a GLB, reads it back: same triangles, same positions,
// and writing twice gives the same bytes.
@(test)
test_glb_round_trip :: proc(t: ^testing.T) {
	cube := mesh.make_test_cube()
	defer mesh.destroy(&cube)
	for _ in 0 ..< len(cube.indices) do append(&cube.uvs, [2]f32{0.25, 0.75})
	mesh.compute_smooth_normals(&cube)
	keep := make([]bool, 12, context.temp_allocator)
	for f in 0 ..< 6 do keep[f] = true
	a, fa := mesh.extract(cube, keep)
	for &k in keep do k = !k
	b, fb := mesh.extract(cube, keep)
	defer { mesh.destroy(&a); mesh.destroy(&b); delete(fa); delete(fb) }
	parts := []Part{{"first", a}, {"second", b}}

	dir := os.get_env("TEMP", context.temp_allocator)
	if dir == "" do dir = "."
	p1, _ := filepath.join({dir, "aftermath_test_1.glb"}, context.temp_allocator)
	p2, _ := filepath.join({dir, "aftermath_test_2.glb"}, context.temp_allocator)
	testing.expect_value(t, write_glb(p1, parts, nil), Error.None)
	testing.expect_value(t, write_glb(p2, parts, nil), Error.None)
	d1, _ := os.read_entire_file(p1, context.temp_allocator)
	d2, _ := os.read_entire_file(p2, context.temp_allocator)
	testing.expect(t, string(d1) == string(d2), "two writes differ")

	s, err, detail := load(p1)
	defer scene_destroy(&s)
	testing.expectf(t, err == .None, "load: %v %s", err, detail)
	testing.expect_value(t, mesh.triangle_count(s.mesh), 12)
	testing.expect_value(t, len(s.mesh.positions), 8)
	testing.expect(t, len(s.mesh.uvs) == 36 && abs(s.mesh.uvs[0].y - 0.75) < 1e-6, "UVs lost or flipped")
	os.remove(p1)
	os.remove(p2)
}
