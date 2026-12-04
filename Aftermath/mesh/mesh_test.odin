package mesh

import "core:testing"

// A unit cube: 8 vertices, 12 triangles, closed.
make_test_cube :: proc() -> (m: Mesh) {
	p := [8][3]f32{{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}, {0, 0, 1}, {1, 0, 1}, {1, 1, 1}, {0, 1, 1}}
	quads := [6][4]u32{{0, 3, 2, 1}, {4, 5, 6, 7}, {0, 1, 5, 4}, {2, 3, 7, 6}, {1, 2, 6, 5}, {0, 4, 7, 3}}
	for v in p do append(&m.positions, v)
	for q in quads do append(&m.indices, q[0], q[1], q[2], q[0], q[2], q[3])
	return
}

@(test)
test_cube_adjacency :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	adj := face_adjacency(m)
	defer face_adjacency_destroy(&adj)
	for f in 0 ..< 12 do testing.expectf(t, adj.ptr[f + 1] - adj.ptr[f] == 3, "face %d has %d neighbours", f, adj.ptr[f + 1] - adj.ptr[f])
	piece, count := face_components(adj)
	defer delete(piece)
	testing.expect_value(t, count, 1)
}

@(test)
test_extract :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	keep := make([]bool, 12, context.temp_allocator)
	keep[0], keep[1] = true, true // the bottom face
	part, from := extract(m, keep)
	defer { destroy(&part); delete(from) }
	testing.expect_value(t, triangle_count(part), 2)
	testing.expect_value(t, len(part.positions), 4)
	for v, i in from do testing.expect(t, part.positions[i] == m.positions[v])
}

@(test)
test_weld_cracks :: proc(t: ^testing.T) {
	// Two triangles of a square whose diagonal vertices are a hair apart.
	m: Mesh
	defer destroy(&m)
	append(&m.positions, [3]f32{0, 0, 0}, [3]f32{1, 0, 0}, [3]f32{1, 1, 0}, [3]f32{0, 0, 1e-7}, [3]f32{1, 1, 1e-7}, [3]f32{0, 1, 0})
	append(&m.indices, 0, 1, 2, 3, 4, 5)
	merged := weld_cracks(&m)
	testing.expect_value(t, merged, 2)
	testing.expect_value(t, len(m.positions), 4)
}

// The radix sort must give the stable order a comparison sort gives.
@(test)
test_radix_order :: proc(t: ^testing.T) {
	keys := make([]u64, 50_000, context.temp_allocator)
	s: u64 = 7
	for &k in keys {
		s = s * 6364136223846793005 + 1442695040888963407
		k = (s >> 20) % 3000 << 32 | (s >> 50) % 70 // many repeats, both halves varying
	}
	order := radix_order(keys, context.temp_allocator)
	ok := true
	for i in 1 ..< len(order) {
		a, b := order[i - 1], order[i]
		if keys[a] > keys[b] || (keys[a] == keys[b] && a > b) { ok = false; break }
	}
	testing.expect(t, ok, "not sorted, or equal keys out of input order")
}

@(test)
test_quality_of_a_regular_grid :: proc(t: ^testing.T) {
	m := make_test_grid(8)
	defer destroy(&m)
	q := measure_quality(m)
	testing.expect_value(t, q.triangles, 128)
	testing.expect_value(t, q.pieces, 1)
	testing.expect_value(t, q.boundary_loops, 1)
	testing.expect_value(t, q.boundary_edges, 32)
	testing.expect_value(t, q.min_angle_lt_20, 0)
	testing.expectf(t, abs(q.min_angle_median - 45) < 0.01, "median smallest angle %v", q.min_angle_median)
	testing.expectf(t, q.valence_irregular == 0, "irregular share %v (this grid's inside is all valence 6)", q.valence_irregular)
}
