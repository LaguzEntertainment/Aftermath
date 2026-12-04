package mesh

import "core:math"
import "core:math/linalg"
import "core:testing"

@(private = "file")
signed_volume :: proc(m: Mesh) -> f32 {
	v: f32
	for f in 0 ..< triangle_count(m) do v += linalg.dot(corner(m, f, 0), linalg.cross(corner(m, f, 1), corner(m, f, 2))) / 6
	return v
}

@(private = "file")
builds :: proc(t: ^testing.T, m: Mesh, what: string) {
	hm, err, at := halfedge_from_mesh(m)
	defer halfedge_destroy(&hm)
	testing.expectf(t, err == .None, "%s: still not manifold after repair (%v at %d)", what, err, at)
	if err == .None {
		ok, problem := halfedge_validate(&hm)
		testing.expectf(t, ok, "%s: %s", what, problem)
	}
}

@(test)
test_repair_leaves_clean_mesh_alone :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	before := make([]u32, len(m.indices), context.temp_allocator)
	copy(before, m.indices[:])
	r := repair(&m)
	testing.expectf(t, !repair_changed(r), "report %v", r)
	same := true
	for i in 0 ..< len(before) do if before[i] != m.indices[i] do same = false
	testing.expect(t, same, "a clean mesh changed")
}

@(test)
test_repair_degenerate_duplicate_flipped :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	append(&m.indices, 0, 0, 1)    // degenerate
	append(&m.indices, 2, 1, 0)    // the bottom's first triangle again, wound the other way
	flip_face(&m, 5)               // one face turned wrong
	append(&m.positions, [3]f32{9, 9, 9}) // unused
	r := repair(&m)
	testing.expect_value(t, r.degenerate_faces, 1)
	testing.expect_value(t, r.duplicate_faces, 1)
	testing.expect_value(t, r.flipped_faces, 1)
	testing.expect_value(t, r.unused_vertices, 1)
	testing.expect_value(t, triangle_count(m), 12)
	testing.expectf(t, signed_volume(m) > 0.99, "volume %v (should face outwards)", signed_volume(m))
	builds(t, m, "cube")
}

@(test)
test_repair_turns_inside_out_cube :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	for f in 0 ..< 12 do flip_face(&m, f)
	r := repair(&m)
	testing.expect_value(t, r.flipped_faces, 12)
	testing.expectf(t, signed_volume(m) > 0.99, "volume %v", signed_volume(m))
}

@(test)
test_repair_book_and_bowtie :: proc(t: ^testing.T) {
	book: Mesh // three triangles on the edge 0-1
	defer destroy(&book)
	append(&book.positions, [3]f32{0, 0, 0}, [3]f32{0, 0, 1}, [3]f32{1, 0, 0}, [3]f32{0, 1, 0}, [3]f32{-1, 0, 0})
	append(&book.indices, 0, 1, 2, 1, 0, 3, 0, 1, 4)
	r := repair(&book)
	testing.expect(t, r.nonmanifold_edges >= 1, "the book's spine was not cut")
	testing.expect_value(t, triangle_count(book), 3)
	builds(t, book, "book")

	bowtie: Mesh
	defer destroy(&bowtie)
	append(&bowtie.positions, [3]f32{0, 0, 0}, [3]f32{1, 0, 0}, [3]f32{1, 1, 0}, [3]f32{-1, 0, 0}, [3]f32{-1, -1, 0})
	append(&bowtie.indices, 0, 1, 2, 0, 3, 4)
	r2 := repair(&bowtie)
	testing.expect_value(t, r2.split_vertices, 1)
	builds(t, bowtie, "bowtie")
}

@(test)
test_repair_two_cubes_touching_at_a_corner :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	// A second cube shifted so its vertex 0 lands on the first cube's vertex 6, sharing it.
	base := u32(len(m.positions))
	cube := make_test_cube()
	defer destroy(&cube)
	for p in cube.positions do append(&m.positions, p + 1)
	for i in cube.indices do append(&m.indices, i == 0 ? 6 : base + i)
	r := repair(&m)
	testing.expect_value(t, r.split_vertices, 1)
	builds(t, m, "two cubes")
}

// A Möbius strip has no consistent winding: repair must cut it somewhere.
@(test)
test_repair_mobius_strip :: proc(t: ^testing.T) {
	m: Mesh
	defer destroy(&m)
	N :: 24
	for i in 0 ..< N {
		a := f32(i) / N * 2 * math.PI
		tw := a / 2
		centre := [3]f32{math.cos(a), math.sin(a), 0} * 3
		dir := [3]f32{math.cos(a) * math.cos(tw), math.sin(a) * math.cos(tw), math.sin(tw)}
		append(&m.positions, centre + dir, centre - dir)
	}
	for i in 0 ..< N {
		p0, p1 := u32(2 * i), u32(2 * i + 1)
		q0, q1 := u32(2 * ((i + 1) % N)), u32(2 * ((i + 1) % N) + 1)
		if i == N - 1 do q0, q1 = q1, q0 // the half twist
		append(&m.indices, p0, q0, p1, p1, q0, q1)
	}
	r := repair(&m)
	testing.expect(t, r.nonmanifold_edges + r.split_vertices + r.detached_faces > 0, "the strip was not cut")
	builds(t, m, "Möbius strip")
}

@(test)
test_repair_is_deterministic :: proc(t: ^testing.T) {
	make_bad :: proc() -> (m: Mesh) {
		m = make_test_grid(5)
		flip_face(&m, 7)
		append(&m.indices, 3, 4, 10) // creates a non-manifold edge with existing faces
		append(&m.indices, 3, 4, 10) // and a duplicate
		return
	}
	a, b := make_bad(), make_bad()
	defer { destroy(&a); destroy(&b) }
	ra, rb := repair(&a), repair(&b)
	testing.expect(t, ra == rb, "reports differ")
	same := len(a.indices) == len(b.indices) && len(a.positions) == len(b.positions)
	if same do for i in 0 ..< len(a.indices) do if a.indices[i] != b.indices[i] do same = false
	testing.expect(t, same, "two repairs differ")
	builds(t, a, "grid with extras")
}

@(test)
test_remove_small_pieces :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	// Two specks: a lone triangle and a two-triangle quad, away from the cube.
	b := u32(len(m.positions))
	append(&m.positions, [3]f32{5, 0, 0}, [3]f32{6, 0, 0}, [3]f32{5, 1, 0}, [3]f32{8, 0, 0}, [3]f32{9, 0, 0}, [3]f32{9, 1, 0}, [3]f32{8, 1, 0})
	append(&m.indices, b, b + 1, b + 2, b + 3, b + 4, b + 5, b + 3, b + 5, b + 6)
	pieces, faces := remove_small_pieces(&m, 5)
	testing.expect_value(t, pieces, 2)
	testing.expect_value(t, faces, 3)
	testing.expect_value(t, triangle_count(m), 12)
	testing.expect_value(t, len(m.positions), 8)
}
