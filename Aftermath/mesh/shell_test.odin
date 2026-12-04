package mesh

import "core:math"
import "core:testing"

// An n x n grid on the unit square at z = 0, facing +z, with UVs and normals.
@(private = "file")
test_sheet :: proc(n: int) -> (m: Mesh) {
	for j in 0 ..= n do for i in 0 ..= n do append(&m.positions, [3]f32{f32(i) / f32(n), f32(j) / f32(n), 0})
	for j in 0 ..< n do for i in 0 ..< n {
		a := u32(j * (n + 1) + i)
		quad := [4]u32{a, a + 1, a + u32(n) + 2, a + u32(n) + 1}
		for c in ([6]int{0, 1, 2, 0, 2, 3}) {
			append(&m.indices, quad[c])
			p := m.positions[quad[c]]
			append(&m.uvs, [2]f32{p.x, p.y})
			append(&m.normals, [3]f32{0, 0, 1})
		}
		append(&m.face_material, 3, 3)
	}
	return
}

// A tube of `around` sides, radius 1, height 2, open at both ends, facing out.
@(private = "file")
test_open_tube :: proc(around, rings: int) -> (m: Mesh) {
	for r in 0 ..= rings do for a in 0 ..< around {
		ang := f32(a) / f32(around) * 2 * math.PI
		append(&m.positions, [3]f32{math.cos(ang), f32(r) / f32(rings) * 2, math.sin(ang)})
	}
	for r in 0 ..< rings do for a in 0 ..< around {
		i0 := u32(r * around + a)
		i1 := u32(r * around + (a + 1) % around)
		append(&m.indices, i0, i0 + u32(around), i1, i1, i0 + u32(around), i1 + u32(around))
	}
	return
}

@(private = "file")
closed_and_valid :: proc(t: ^testing.T, m: Mesh, what: string) {
	hm, err, at := halfedge_from_mesh(m)
	defer halfedge_destroy(&hm)
	testing.expectf(t, err == .None, "%s: not manifold (%v at %d)", what, err, at)
	if err != .None do return
	ok, problem := halfedge_validate(&hm)
	testing.expectf(t, ok, "%s: %s", what, problem)
	loops := boundary_loops(&hm, context.temp_allocator)
	testing.expectf(t, len(loops) == 0, "%s: %d open borders", what, len(loops))
}

@(test)
test_solidify_sheet :: proc(t: ^testing.T) {
	m := test_sheet(8)
	defer destroy(&m)
	s, report := solidify(m, 0.1)
	defer destroy(&s)
	nf := triangle_count(m)
	testing.expect_value(t, report.rim_edges, 32)
	testing.expect_value(t, report.clamped, 0)
	testing.expect_value(t, triangle_count(s), 2 * nf + 2 * 32)
	testing.expect_value(t, len(s.positions), 2 * len(m.positions))
	testing.expect(t, len(s.uvs) == len(s.indices) && len(s.normals) == len(s.indices) && len(s.face_material) == triangle_count(s), "attributes lost")
	closed_and_valid(t, s, "sheet")
	vol := signed_volume(s)
	testing.expectf(t, abs(vol - 0.1) < 1e-5, "volume %v, want 0.1", vol)
	for p in s.positions[len(m.positions):] do testing.expectf(t, abs(p.z + 0.1) < 1e-6, "inside at z = %v", p.z)
	// The inside faces down, the rims sideways.
	for k in 0 ..< 3 do testing.expect(t, s.normals[3 * nf + k] == {0, 0, -1}, "inside normal")
	for n in s.normals[6 * nf:] do testing.expectf(t, abs(n.z) < 1e-6 && abs(n.x * n.x + n.y * n.y - 1) < 1e-5, "rim normal %v", n)
	for x in s.face_material do testing.expect_value(t, x, 3)

	// Negative: the sheet becomes the bottom wall; still facing out.
	s2, _ := solidify(m, -0.1)
	defer destroy(&s2)
	closed_and_valid(t, s2, "sheet, negative")
	vol2 := signed_volume(s2)
	testing.expectf(t, abs(vol2 - 0.1) < 1e-5, "negative: volume %v, want 0.1", vol2)
	testing.expect(t, s2.normals[0] == {0, 0, -1}, "negative: the sheet should face down")
}

@(test)
test_solidify_tube :: proc(t: ^testing.T) {
	n := 24
	m := test_open_tube(n, 6)
	defer destroy(&m)
	s, report := solidify(m, 0.1)
	defer destroy(&s)
	testing.expect_value(t, report.rim_edges, 2 * n)
	closed_and_valid(t, s, "tube")
	// Even thickness: the inner polygon's sides sit 0.1 inside the outer's.
	half := math.PI / f64(n)
	r_in := 1 - 0.1 / math.cos(half)
	want := 2 * f64(n) / 2 * math.sin(2 * half) * (1 - r_in * r_in)
	vol := signed_volume(s)
	testing.expectf(t, abs(vol - want) < 1e-4 * want, "volume %v, want %v", vol, want)
}

@(test)
test_vertex_normals_fan :: proc(t: ^testing.T) {
	// A roof: one wide face on the left, a fan of five thin ones on the right.
	// Both sides span the same angle at the apex, so its normal is straight
	// up; weighted by face count it would lean towards the fan.
	m: Mesh
	append(&m.positions, [3]f32{0, 0, 0}, [3]f32{-1, -1, 1}, [3]f32{-1, 1, 1})
	for i in 0 ..= 5 do append(&m.positions, [3]f32{1, -1 + f32(i) * 0.4, 1})
	append(&m.indices, 0, 2, 1)
	for i in 0 ..< 5 do append(&m.indices, 0, u32(3 + i), u32(4 + i))
	defer destroy(&m)
	vn := vertex_normals(m, context.temp_allocator)
	testing.expectf(t, abs(vn[0].x) < 1e-5 && vn[0].z > 0.99, "apex normal %v", vn[0])
}
