package mesh

import "core:math/linalg"
import "core:testing"

@(private = "file")
must_build :: proc(t: ^testing.T, m: Mesh) -> Halfedge_Mesh {
	hm, err, at := halfedge_from_mesh(m)
	testing.expectf(t, err == .None, "build failed: %v at %d", err, at)
	return hm
}

@(private = "file")
expect_valid :: proc(t: ^testing.T, hm: ^Halfedge_Mesh, what: string) -> bool {
	ok, problem := halfedge_validate(hm)
	testing.expectf(t, ok, "%s: %s", what, problem)
	return ok
}

@(private = "file")
live_area :: proc(hm: ^Halfedge_Mesh) -> f32 {
	a: f32
	for alive, f in hm.face_alive do if alive {
		p := hm.positions[hm.vert[3 * f]]
		q := hm.positions[hm.vert[3 * f + 1]]
		r := hm.positions[hm.vert[3 * f + 2]]
		a += linalg.length(linalg.cross(q - p, r - p)) / 2
	}
	return a
}

@(test)
test_halfedge_cube :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	hm := must_build(t, m)
	defer halfedge_destroy(&hm)
	expect_valid(t, &hm, "cube")
	loops := boundary_loops(&hm, context.temp_allocator)
	testing.expect_value(t, len(loops), 0)
	// Euler characteristic of a sphere: V - E + F = 2.
	testing.expect_value(t, 8 - len(hm.vert) / 2 + 12, 2)
	for v in 0 ..< 8 do testing.expect(t, !is_boundary_vertex(&hm, u32(v)), "a cube has no boundary")
}

@(test)
test_halfedge_grid_boundary_and_round_trip :: proc(t: ^testing.T) {
	m := make_test_grid(4)
	defer destroy(&m)
	for _ in 0 ..< len(m.indices) do append(&m.uvs, [2]f32{0.5, 0.5})
	hm := must_build(t, m)
	defer halfedge_destroy(&hm)
	expect_valid(t, &hm, "grid")
	loops := boundary_loops(&hm, context.temp_allocator)
	testing.expect_value(t, len(loops), 1)
	if len(loops) == 1 do testing.expect_value(t, len(loops[0]), 16)
	testing.expect(t, is_boundary_vertex(&hm, 0) && !is_boundary_vertex(&hm, 6), "boundary flags")
	testing.expect_value(t, valence(&hm, 6), 6) // an interior vertex of this triangulation

	back, nv := halfedge_to_mesh(&hm)
	defer { destroy(&back); delete(nv) }
	same := len(back.indices) == len(m.indices) && len(back.uvs) == len(m.uvs)
	if same do for i in 0 ..< len(m.indices) do if back.indices[i] != m.indices[i] do same = false
	testing.expect(t, same, "round trip changed the mesh")
}

@(test)
test_halfedge_rejects_non_manifold :: proc(t: ^testing.T) {
	bowtie: Mesh // two triangles touching at vertex 0 only
	defer destroy(&bowtie)
	append(&bowtie.positions, [3]f32{0, 0, 0}, [3]f32{1, 0, 0}, [3]f32{1, 1, 0}, [3]f32{-1, 0, 0}, [3]f32{-1, -1, 0})
	append(&bowtie.indices, 0, 1, 2, 0, 3, 4)
	_, err, _ := halfedge_from_mesh(bowtie)
	testing.expect_value(t, err, Halfedge_Error.Not_Manifold_Vertex)

	book: Mesh // three triangles on the edge 0-1
	defer destroy(&book)
	append(&book.positions, [3]f32{0, 0, 0}, [3]f32{0, 0, 1}, [3]f32{1, 0, 0}, [3]f32{0, 1, 0}, [3]f32{-1, 0, 0})
	append(&book.indices, 0, 1, 2, 1, 0, 3, 0, 1, 4)
	_, err2, _ := halfedge_from_mesh(book)
	testing.expect_value(t, err2, Halfedge_Error.Not_Manifold_Edge)
}

@(test)
test_halfedge_edits :: proc(t: ^testing.T) {
	m := make_test_grid(4)
	defer destroy(&m)
	for p in m.positions do _ = p
	for c in 0 ..< len(m.indices) do append(&m.uvs, m.positions[m.indices[c]].xy)
	hm := must_build(t, m)
	defer halfedge_destroy(&hm)
	area := live_area(&hm)

	// An interior edge: face 0's diagonal (corner 2 -> corner 0 runs j+1 -> i).
	inner: i32 = -1
	for h in 0 ..< i32(len(hm.vert)) do if hm.twin[h] >= 0 { inner = h; break }
	testing.expect(t, flip_edge(&hm, inner), "flip refused")
	expect_valid(t, &hm, "after flip")
	testing.expectf(t, abs(live_area(&hm) - area) < 1e-5, "flip changed the area of a flat grid")

	// Split an interior edge and a boundary edge.
	faces := len(hm.face_alive)
	mid := split_edge(&hm, inner, 0.5)
	expect_valid(t, &hm, "after interior split")
	testing.expect_value(t, len(hm.face_alive), faces + 2)
	testing.expect_value(t, valence(&hm, mid), 4)
	boundary: i32 = -1
	for h in 0 ..< i32(len(hm.vert)) do if hm.face_alive[he_face(h)] && hm.twin[h] < 0 { boundary = h; break }
	split_edge(&hm, boundary, 0.25)
	expect_valid(t, &hm, "after boundary split")
	testing.expect_value(t, len(hm.face_alive), faces + 3)
	testing.expectf(t, abs(live_area(&hm) - area) < 1e-5, "splits changed the area")
	// UVs follow positions on this grid, so they must stay equal after splits.
	for alive, f in hm.face_alive do if alive do for k in 0 ..< 3 {
		h := 3 * f + k
		testing.expectf(t, linalg.length(hm.uvs[h] - hm.positions[hm.vert[h]].xy) < 1e-6, "corner %d: uv %v at %v", h, hm.uvs[h], hm.positions[hm.vert[h]])
	}

	// Collapse the new interior vertex back.
	h := hm.vert_he[mid]
	testing.expect(t, collapse_edge(&hm, h, hm.positions[hm.vert[h]]), "collapse refused")
	expect_valid(t, &hm, "after collapse")
}

@(test)
test_collapse_refused_on_tetrahedron :: proc(t: ^testing.T) {
	m: Mesh
	defer destroy(&m)
	append(&m.positions, [3]f32{0, 0, 0}, [3]f32{1, 0, 0}, [3]f32{0, 1, 0}, [3]f32{0, 0, 1})
	append(&m.indices, 0, 2, 1, 0, 1, 3, 1, 2, 3, 0, 3, 2)
	hm := must_build(t, m)
	defer halfedge_destroy(&hm)
	expect_valid(t, &hm, "tetrahedron")
	for h in 0 ..< i32(len(hm.vert)) do testing.expectf(t, !can_collapse(&hm, h), "collapsing half-edge %d of a tetrahedron was allowed", h)
}

// A thousand random flips, splits and collapses on a grid with UVs; every
// one must leave a valid mesh, and the same seed the same mesh.
@(test)
test_random_edits_stay_valid :: proc(t: ^testing.T) {
	run :: proc(t: ^testing.T, seed: u64) -> (hm: Halfedge_Mesh, ok: bool) {
		m := make_test_grid(6)
		defer destroy(&m)
		for c in 0 ..< len(m.indices) do append(&m.uvs, m.positions[m.indices[c]].xy)
		err: Halfedge_Error
		hm, err, _ = halfedge_from_mesh(m)
		if err != .None do return hm, false
		s := seed
		rnd :: proc(s: ^u64) -> u64 { s^ = s^ * 6364136223846793005 + 1442695040888963407; return s^ >> 33 }
		done: [3]int
		defer if seed == 1 do testing.expectf(t, done[0] > 60 && done[1] > 100 && done[2] > 100, "too few edits happened: flips %d, splits %d, collapses %d", done[0], done[1], done[2])
		for step in 0 ..< 1000 {
			h := i32(rnd(&s) % u64(len(hm.vert)))
			if !hm.face_alive[he_face(h)] do continue
			switch rnd(&s) % 3 {
			case 0: if flip_edge(&hm, h) do done[0] += 1
			case 1: split_edge(&hm, h, 0.3); done[1] += 1
			case 2:
				a, b := hm.positions[hm.vert[h]], hm.positions[he_dest(&hm, h)]
				if collapse_edge(&hm, h, (a + b) / 2) do done[2] += 1
			}
			valid, problem := halfedge_validate(&hm)
			if !valid {
				testing.expectf(t, false, "seed %d step %d: %s", seed, step, problem)
				return hm, false
			}
		}
		return hm, true
	}
	for seed in ([]u64{1, 2, 3, 42}) {
		a, ok_a := run(t, seed)
		b, ok_b := run(t, seed)
		same := ok_a && ok_b && len(a.vert) == len(b.vert)
		if same do for i in 0 ..< len(a.vert) do if a.vert[i] != b.vert[i] || a.twin[i] != b.twin[i] do same = false
		testing.expectf(t, same, "seed %d: two runs differ", seed)
		halfedge_destroy(&a)
		halfedge_destroy(&b)
	}
}
