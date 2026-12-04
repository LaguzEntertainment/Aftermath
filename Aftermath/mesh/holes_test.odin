package mesh

import "core:math"
import "core:math/linalg"
import "core:testing"

// A closed UV sphere of radius 1: `rings` bands, `segments` around, poles.
@(private = "file")
make_sphere :: proc(rings, segments: int) -> (m: Mesh) {
	append(&m.positions, [3]f32{0, 1, 0})
	for r in 1 ..< rings {
		phi := f32(r) / f32(rings) * math.PI
		for s in 0 ..< segments {
			th := f32(s) / f32(segments) * 2 * math.PI
			append(&m.positions, [3]f32{math.sin(phi) * math.cos(th), math.cos(phi), math.sin(phi) * math.sin(th)})
		}
	}
	append(&m.positions, [3]f32{0, -1, 0})
	south := u32(len(m.positions) - 1)
	ring :: proc(r, s, segments: int) -> u32 { return u32(1 + (r - 1) * segments + (s % segments)) }
	for s in 0 ..< segments do append(&m.indices, 0, ring(1, s + 1, segments), ring(1, s, segments))
	for r in 1 ..< rings - 1 do for s in 0 ..< segments {
		a, b := ring(r, s, segments), ring(r, s + 1, segments)
		c, d := ring(r + 1, s, segments), ring(r + 1, s + 1, segments)
		append(&m.indices, a, b, d, a, d, c)
	}
	for s in 0 ..< segments do append(&m.indices, south, ring(rings - 1, s, segments), ring(rings - 1, s + 1, segments))
	for _ in 0 ..< len(m.indices) do append(&m.normals, [3]f32{0, 1, 0})
	return
}

@(private = "file")
volume :: proc(m: Mesh) -> f32 {
	v: f32
	for f in 0 ..< triangle_count(m) do v += linalg.dot(corner(m, f, 0), linalg.cross(corner(m, f, 1), corner(m, f, 2))) / 6
	return v
}

@(private = "file")
closed_and_valid :: proc(t: ^testing.T, m: Mesh, what: string) {
	hm, err, at := halfedge_from_mesh(m)
	defer halfedge_destroy(&hm)
	testing.expectf(t, err == .None, "%s: not manifold after filling (%v at %d)", what, err, at)
	if err != .None do return
	ok, problem := halfedge_validate(&hm)
	testing.expectf(t, ok, "%s: %s", what, problem)
	loops := boundary_loops(&hm, context.temp_allocator)
	testing.expectf(t, len(loops) == 0, "%s: %d holes left", what, len(loops))
}

@(private = "file")
remove_where :: proc(m: ^Mesh, cut: proc(c: [3]f32) -> bool) {
	keep := make([]bool, triangle_count(m^), context.temp_allocator)
	for &k, f in keep do k = !cut(face_centre(m^, f))
	remove_faces(m, keep)
}

@(test)
test_fill_cube_side :: proc(t: ^testing.T) {
	for refine in ([]bool{false, true}) {
		m := make_test_cube()
		defer destroy(&m)
		remove_where(&m, proc(c: [3]f32) -> bool { return c.z > 0.99 })
		testing.expect_value(t, triangle_count(m), 10)
		opts := DEFAULT_FILL
		opts.refine = refine
		r, ok := fill_holes(&m, opts)
		testing.expect(t, ok, "fill_holes refused a manifold mesh")
		testing.expect_value(t, r.holes, 1)
		testing.expect_value(t, r.filled, 1)
		closed_and_valid(t, m, "cube")
		testing.expectf(t, abs(volume(m) - 1) < 1e-4, "refine %v: volume %v (the patch should be the flat side)", refine, volume(m))
	}
}

// The filled cap of a sphere should come out round. A sphere is not a thin
// plate, so order 2 sits a little flat on a big cap (46° here); order 3
// (curvature-continuous) follows it closely.
@(test)
test_fill_sphere_cap :: proc(t: ^testing.T) {
	for order in 2 ..= 3 {
	m := make_sphere(24, 32)
	defer destroy(&m)
	remove_where(&m, proc(c: [3]f32) -> bool { return c.y > 0.7 })
	opts := DEFAULT_FILL
	opts.fair_order = order
	r, ok := fill_holes(&m, opts)
	testing.expect(t, ok, "refused")
	testing.expect_value(t, r.filled, 1)
	testing.expect(t, r.vertices_added > 10, "refinement added no vertices")
	closed_and_valid(t, m, "sphere cap")
	worst: f32
	for p in m.positions[len(m.positions) - r.vertices_added:] do worst = max(worst, abs(linalg.length(p) - 1))
	limit: f32 = order == 2 ? 0.06 : 0.02
	testing.expectf(t, worst < limit, "order %d: the patch is %v off the sphere (radius 1)", order, worst)
	for n in m.normals do testing.expect(t, abs(linalg.length(n) - 1) < 1e-3, "a patch normal is not unit length")
	}
}

@(test)
test_fill_many_small_holes :: proc(t: ^testing.T) {
	m := make_sphere(20, 24)
	defer destroy(&m)
	// Every 7th quad of the bands goes (not touching each other).
	keep := make([]bool, triangle_count(m), context.temp_allocator)
	for &k in keep do k = true
	holes := 0
	for q := 30; q < (triangle_count(m) - 48) / 2; q += 7 {
		f := 24 + 2 * q
		keep[f], keep[f + 1] = false, false
		holes += 1
	}
	remove_faces(&m, keep)
	r, ok := fill_holes(&m)
	testing.expect(t, ok, "refused")
	testing.expect_value(t, r.holes, holes)
	testing.expect_value(t, r.filled, holes)
	closed_and_valid(t, m, "many holes")
}

@(test)
test_fill_fan_and_limits :: proc(t: ^testing.T) {
	m := make_sphere(24, 32)
	defer destroy(&m)
	remove_where(&m, proc(c: [3]f32) -> bool { return c.y > 0.7 })
	skip := DEFAULT_FILL
	skip.max_edges = 8
	r, _ := fill_holes(&m, skip)
	testing.expect_value(t, r.skipped, 1)
	testing.expect_value(t, r.filled, 0)

	fan := DEFAULT_FILL
	fan.dp_limit = 4
	r2, _ := fill_holes(&m, fan)
	testing.expect_value(t, r2.fanned, 1)
	closed_and_valid(t, m, "fan")
}

@(test)
test_fill_is_deterministic :: proc(t: ^testing.T) {
	run :: proc() -> Mesh {
		m := make_sphere(16, 20)
		remove_where(&m, proc(c: [3]f32) -> bool { return c.y > 0.6 || (c.x > 0.8 && c.z > 0) })
		fill_holes(&m)
		return m
	}
	a, b := run(), run()
	defer { destroy(&a); destroy(&b) }
	same := len(a.indices) == len(b.indices) && len(a.positions) == len(b.positions)
	if same do for i in 0 ..< len(a.indices) do if a.indices[i] != b.indices[i] do same = false
	if same do for i in 0 ..< len(a.positions) do if a.positions[i] != b.positions[i] do same = false
	testing.expect(t, same, "two fills differ")
}

// A crack inside a grid: the vertices on the middle column (but its two
// ends, which stay inside the grid) are duplicated a hair apart, the right-hand faces using the copies.
// Zipping must close it with no new triangles; no hole may remain.
@(test)
test_zip_crack :: proc(t: ^testing.T) {
	n := 8
	m := make_test_grid(n)
	defer destroy(&m)
	copy_of := make(map[u32]u32, 16, context.temp_allocator)
	for y in 2 ..< n - 1 {
		v := u32(y * (n + 1) + n / 2)
		copy_of[v] = u32(len(m.positions))
		append(&m.positions, m.positions[v] + {1e-5, 0, 0})
	}
	for f in 0 ..< triangle_count(m) {
		if face_centre(m, f).x <= 0.5 do continue
		for k in 0 ..< 3 do if c, ok := copy_of[m.indices[3 * f + k]]; ok do m.indices[3 * f + k] = c
	}
	faces := triangle_count(m)
	hm0, err, _ := halfedge_from_mesh(m)
	testing.expect_value(t, err, Halfedge_Error.None)
	testing.expect_value(t, len(boundary_loops(&hm0, context.temp_allocator)), 2) // the outline and the crack
	halfedge_destroy(&hm0)

	opts := DEFAULT_FILL
	opts.max_edges = 20 // leave the grid's outline (32 edges) open
	r, ok := fill_holes(&m, opts)
	testing.expect(t, ok, "refused")
	testing.expectf(t, r.zipped == n - 3, "zipped %d pairs, want %d", r.zipped, n - 3)
	testing.expect_value(t, r.triangles_added, 0)
	testing.expect_value(t, triangle_count(m), faces)
	testing.expect_value(t, r.skipped, 1) // the outline
	hm, err2, _ := halfedge_from_mesh(m)
	defer halfedge_destroy(&hm)
	testing.expect_value(t, err2, Halfedge_Error.None)
	ok2, problem := halfedge_validate(&hm)
	testing.expectf(t, ok2, "%s", problem)
	testing.expect_value(t, len(m.positions), (n + 1) * (n + 1))
}
