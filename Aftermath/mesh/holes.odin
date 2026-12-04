package mesh

// Filling holes: Liepa, "Filling Holes in Meshes" (SGP 2003), written from
// the paper. For every boundary loop:
//
//   1. Triangulate: the minimum-weight triangulation of the loop by dynamic
//      programming, the weight being (largest dihedral angle, then total
//      area), so the patch bends as little as it can where it meets the
//      surface. O(n³): loops longer than `dp_limit` are fanned from their
//      centre instead (refinement and fairing make that a good patch too).
//   2. Refine: split patch triangles at their centroid while they are much
//      bigger than the edges around them (Liepa's σ test, α = √2), flipping
//      patch edges towards Delaunay after each pass, so the patch takes the
//      density of the surrounding surface.
//   3. Fair: the new vertices move so the patch is a thin plate (biharmonic,
//      Δ²x = 0) meeting the surface smoothly; the old vertices stay put.
//
// Adding vertices freely is fine here: a remeshing pass can thin them out.
// New corners take the UV and normal of the boundary corner of the same
// vertex (or their average, for new vertices); normals are then recomputed
// for the patch. New faces take the material of the face next to the hole.
//
// Deterministic: loops are filled in boundary_loops order, the DP breaks
// ties towards the lower split vertex, and refinement visits faces in index
// order.

import "core:math"
import "core:math/linalg"

Fill_Options :: struct {
	max_edges:  int,  // holes with more boundary edges stay open; 0: fill all
	refine:     bool, // match the patch's density to the surroundings
	fair_order: int,  // 0: no fairing; 1: membrane; 2: thin plate (the default: steady on small
	                  // holes); 3: also curvature-continuous (best on big curved openings:
	                  // a 46° spherical cap comes out 1.3% off instead of 5%)
	weights:    Weights,
	dp_limit:   int,  // longest loop triangulated by the O(n³) search; longer ones are fanned
	zip_ratio:  f32,  // slits first: two boundary vertices one edge apart along a hole and closer
	                  // than this share of their edges are merged, closing the crack with no
	                  // new triangles; 0: no zipping
	keep_open:  []bool, // per vertex (nil: none): a loop through a marked vertex is (near) a border meant to be there and stays open
}

DEFAULT_FILL :: Fill_Options{refine = true, fair_order = 2, weights = .Cotan_Clamped, dp_limit = 300, zip_ratio = 0.1}

Fill_Report :: struct {
	zipped:          int, // vertex pairs merged to close slits (before holes are counted)
	holes:           int, // boundary loops found after zipping
	filled:          int,
	skipped:         int, // longer than max_edges
	kept_open:       int, // loops through a vertex marked keep_open
	fanned:          int, // filled by a fan from the centre (too long for the search, or no valid triangulation)
	triangles_added: int,
	vertices_added:  int,
	fair_failed:     bool, // the fairing system could not be solved; patches left unfaired
}

// Fills the holes of a manifold mesh (run `repair` first). Returns false if
// the mesh is not manifold.
fill_holes :: proc(m: ^Mesh, opts := DEFAULT_FILL) -> (r: Fill_Report, ok: bool) {
	hm, err, _ := halfedge_from_mesh(m^)
	if err != .None do return {}, false
	defer halfedge_destroy(&hm)
	nv0 := len(hm.positions)
	nf0 := len(hm.face_alive)

	if opts.zip_ratio > 0 do r.zipped = zip_slits(&hm, opts.zip_ratio)
	loops := boundary_loops(&hm, context.temp_allocator)
	r.holes = len(loops)
	// Density of the surroundings: mean edge length at every loop vertex,
	// measured before any patch goes in.
	sigma := make([dynamic]f32, nv0, context.temp_allocator)
	for loop in loops do for h in loop {
		v := hm.vert[h]
		s, n: f32
		for u in vertex_neighbours(&hm, v) { s += linalg.length(hm.positions[u] - hm.positions[v]); n += 1 }
		sigma[v] = n > 0 ? s / n : 0
	}

	for loop in loops {
		if opts.max_edges > 0 && len(loop) > opts.max_edges { r.skipped += 1; continue }
		if opts.keep_open != nil {
			near := false
			for h in loop do if opts.keep_open[hm.vert[h]] { near = true; break }
			if near { r.kept_open += 1; continue }
		}
		first := i32(len(hm.face_alive))
		fanned := fill_loop(&hm, loop, opts.dp_limit)
		if fanned {
			r.fanned += 1
			s: f32
			for h in loop do s += sigma[hm.vert[h]]
			append(&sigma, s / f32(len(loop)))
		}
		if opts.refine do refine_patch(&hm, first, &sigma)
		r.filled += 1
	}
	r.triangles_added = len(hm.face_alive) - nf0
	r.vertices_added = len(hm.positions) - nv0

	out, new_vertex := halfedge_to_mesh(&hm, context.temp_allocator)
	free := make([]bool, len(out.positions), context.temp_allocator)
	for v in nv0 ..< len(hm.positions) do if new_vertex[v] >= 0 do free[new_vertex[v]] = true
	if opts.fair_order > 0 && r.vertices_added > 0 {
		if !fair(&out, free, opts.fair_order, opts.weights) do r.fair_failed = true
	}
	// Patch normals from the patch's own shape (smooth across its vertices).
	if len(out.normals) == len(out.indices) {
		acc := make([][3]f32, len(out.positions), context.temp_allocator)
		for t in 0 ..< triangle_count(out) {
			n := linalg.cross(corner(out, t, 1) - corner(out, t, 0), corner(out, t, 2) - corner(out, t, 0))
			for k in 0 ..< 3 do acc[out.indices[3 * t + k]] += n
		}
		for t in nf0 ..< triangle_count(out) do for k in 0 ..< 3 {
			out.normals[3 * t + k] = linalg.normalize0(acc[out.indices[3 * t + k]])
		}
	}
	// Hand the result back in m's own allocator.
	destroy(m)
	append(&m.positions, ..out.positions[:])
	append(&m.indices, ..out.indices[:])
	if len(out.uvs) > 0 do append(&m.uvs, ..out.uvs[:])
	if len(out.normals) > 0 do append(&m.normals, ..out.normals[:])
	if len(out.face_material) > 0 do append(&m.face_material, ..out.face_material[:])
	return r, true
}

// Triangulates one boundary loop into the half-edge mesh. Returns true if
// it fanned from a new centre vertex (the last vertex) instead.
@(private = "file")
fill_loop :: proc(hm: ^Halfedge_Mesh, loop: []i32, dp_limit: int) -> (fanned: bool) {
	n := len(loop)
	// The polygon to fill runs against the boundary: q_j = p_(n-j), so the
	// patch's edge q_j -> q_(j+1) is the twin of boundary half-edge h_(n-j-1).
	q := make([]u32, n, context.temp_allocator)
	outer := make([]i32, n, context.temp_allocator) // per patch edge j: the boundary half-edge across it
	for j in 0 ..< n {
		q[j] = hm.vert[loop[(n - j) % n]]
		outer[j] = loop[(2 * n - j - 1) % n]
	}
	material: i32 = -1
	if len(hm.face_material) > 0 do material = hm.face_material[he_face(loop[0])]

	tris := make([dynamic][3]u32, context.temp_allocator)
	if n <= dp_limit && min_weight_triangulation(hm, q, outer, &tris) {
		add_patch(hm, loop, tris[:], material)
		return false
	}
	// Fan from the centre.
	c := u32(len(hm.positions))
	centre: [3]f32
	for v in q do centre += hm.positions[v]
	append(&hm.positions, centre / f32(n))
	append(&hm.vert_he, -1)
	clear(&tris)
	for j in 0 ..< n do append(&tris, [3]u32{q[j], q[(j + 1) % n], c})
	add_patch(hm, loop, tris[:], material)
	return true
}

// Liepa's dynamic programme. Fills `tris` and returns true, or false if
// every triangulation would reuse an edge the mesh already has.
@(private = "file")
min_weight_triangulation :: proc(hm: ^Halfedge_Mesh, q: []u32, outer: []i32, tris: ^[dynamic][3]u32) -> bool {
	n := len(q)
	if n == 3 {
		append(tris, [3]u32{q[0], q[1], q[2]})
		return true
	}
	P :: proc(hm: ^Halfedge_Mesh, v: u32) -> [3]f64 { p := hm.positions[v]; return {f64(p.x), f64(p.y), f64(p.z)} }
	normal3 :: proc(a, b, c: [3]f64) -> [3]f64 { return linalg.normalize0(linalg.cross(b - a, c - a)) }
	face_normal_of :: proc(hm: ^Halfedge_Mesh, h: i32) -> [3]f64 {
		f := he_face(h)
		return normal3(P(hm, hm.vert[3 * f]), P(hm, hm.vert[3 * f + 1]), P(hm, hm.vert[3 * f + 2]))
	}
	dihedral :: proc(a, b: [3]f64) -> f64 { return math.acos(clamp(linalg.dot(a, b), -1, 1)) }
	INF :: math.F64_MAX

	angle := make([]f64, n * n, context.temp_allocator)
	area := make([]f64, n * n, context.temp_allocator)
	split := make([]i32, n * n, context.temp_allocator)
	for &x in angle do x = INF
	for i in 0 ..< n - 1 { angle[i * n + i + 1] = 0; area[i * n + i + 1] = 0 }
	// Diagonals the mesh already has (they would make an edge with three faces).
	exists :: proc(hm: ^Halfedge_Mesh, a, b: u32) -> bool {
		for x in vertex_neighbours(hm, a) do if x == b do return true
		return false
	}
	pos := make([][3]f64, n, context.temp_allocator)
	for v, j in q do pos[j] = P(hm, v)
	outer_n := make([][3]f64, n, context.temp_allocator)
	for j in 0 ..< n do outer_n[j] = face_normal_of(hm, outer[j])

	for gap in 2 ..< n {
		for i in 0 ..< n - gap {
			k := i + gap
			if !(i == 0 && k == n - 1) && exists(hm, q[i], q[k]) do continue
			best_a, best_s: f64 = INF, INF
			best_m: i32 = -1
			for mm in i + 1 ..< k {
				if angle[i * n + mm] == INF || angle[mm * n + k] == INF do continue
				nt := normal3(pos[i], pos[mm], pos[k])
				na := mm == i + 1 ? outer_n[i] : normal3(pos[i], pos[split[i * n + mm]], pos[mm])
				nb := k == mm + 1 ? outer_n[mm] : normal3(pos[mm], pos[split[mm * n + k]], pos[k])
				a := max(angle[i * n + mm], angle[mm * n + k], dihedral(nt, na), dihedral(nt, nb))
				if i == 0 && k == n - 1 do a = max(a, dihedral(nt, outer_n[n - 1]))
				s := area[i * n + mm] + area[mm * n + k] + linalg.length(linalg.cross(pos[mm] - pos[i], pos[k] - pos[i])) / 2
				if a < best_a - 1e-9 || (abs(a - best_a) <= 1e-9 && s < best_s) {
					best_a, best_s, best_m = a, s, i32(mm)
				}
			}
			if best_m >= 0 {
				angle[i * n + k], area[i * n + k], split[i * n + k] = best_a, best_s, best_m
			}
		}
	}
	if angle[n - 1] == INF do return false // [0][n-1]
	stack := make([dynamic][2]int, context.temp_allocator)
	append(&stack, [2]int{0, n - 1})
	for len(stack) > 0 {
		s := pop(&stack)
		i, k := s[0], s[1]
		if k - i < 2 do continue
		mm := int(split[i * n + k])
		append(tris, [3]u32{q[i], q[mm], q[k]})
		append(&stack, [2]int{i, mm}, [2]int{mm, k})
	}
	return true
}

// Adds the triangles of a patch (wound like the mesh) into a boundary loop
// and links all twins.
@(private = "file")
add_patch :: proc(hm: ^Halfedge_Mesh, loop: []i32, tris: [][3]u32, material: i32) {
	// Each loop vertex's corner data: from the boundary half-edge leaving it.
	corner_of := make(map[u32]Corner, len(loop), context.temp_allocator)
	avg: Corner
	for h in loop {
		c := get_corner(hm, h)
		corner_of[hm.vert[h]] = c
		avg.uv += c.uv / f32(len(loop))
		avg.n += c.n
	}
	avg.n = linalg.normalize0(avg.n)
	directed := make(map[[2]u32]i32, 2 * len(loop) + 3 * len(tris), context.temp_allocator)
	for h in loop do directed[{hm.vert[h], he_dest(hm, h)}] = h
	first := len(hm.vert)
	for t in tris {
		g := new_face(hm, material)
		for k in 0 ..< i32(3) {
			v := t[k]
			put(hm, g + k, v, corner_of[v] or_else avg)
		}
		for k in 0 ..< i32(3) do directed[{t[k], t[(k + 1) % 3]}] = g + k
	}
	for h in first ..< len(hm.vert) {
		hh := i32(h)
		set_twin(hm, hh, directed[{he_dest(hm, hh), hm.vert[hh]}] or_else -1)
	}
	for t in tris do for k in 0 ..< 3 {
		v := t[k]
		if hm.vert_he[v] < 0 {
			// A new vertex: any half-edge leaving it.
			for h in first ..< len(hm.vert) do if hm.vert[h] == v { hm.vert_he[v] = i32(h); break }
		}
		normalize_vert_he(hm, v)
	}
}

// Splits face f at point p into three around a new vertex; returns it.
split_face :: proc(hm: ^Halfedge_Mesh, f: i32, p: [3]f32) -> u32 {
	b0 := 3 * f
	a, b, d := hm.vert[b0], hm.vert[b0 + 1], hm.vert[b0 + 2]
	ca, cb, cd := get_corner(hm, b0), get_corner(hm, b0 + 1), get_corner(hm, b0 + 2)
	cc := Corner{(ca.uv + cb.uv + cd.uv) / 3, linalg.normalize0(ca.n + cb.n + cd.n)}
	o_bd, o_da := hm.twin[b0 + 1], hm.twin[b0 + 2]
	c := u32(len(hm.positions))
	append(&hm.positions, p)
	append(&hm.vert_he, -1)
	material: i32 = len(hm.face_material) > 0 ? hm.face_material[f] : -1
	g1 := new_face(hm, material)
	g2 := new_face(hm, material)
	put(hm, b0 + 1, b, cb); put(hm, b0 + 2, c, cc) // f: (a, b, c)
	put(hm, g1, b, cb); put(hm, g1 + 1, d, cd); put(hm, g1 + 2, c, cc) // (b, d, c)
	put(hm, g2, d, cd); put(hm, g2 + 1, a, ca); put(hm, g2 + 2, c, cc) // (d, a, c)
	set_twin(hm, g1, o_bd)
	set_twin(hm, g2, o_da)
	set_twin(hm, b0 + 1, g1 + 2) // b->c with c->b
	set_twin(hm, g1 + 1, g2 + 2) // d->c with c->d
	set_twin(hm, g2 + 1, b0 + 2) // a->c with c->a
	reset_vert_he(hm, a, b0); reset_vert_he(hm, b, g1); reset_vert_he(hm, d, g2)
	reset_vert_he(hm, c, b0 + 2)
	return c
}

// Liepa's refinement of the patch made of faces first.. (with relaxation).
@(private = "file")
refine_patch :: proc(hm: ^Halfedge_Mesh, first: i32, sigma: ^[dynamic]f32) {
	ALPHA :: math.SQRT_TWO
	MAX_NEW :: 200_000 // per hole: a guard against runaway splitting
	start_vertices := len(hm.positions)
	in_patch :: #force_inline proc(hm: ^Halfedge_Mesh, f, first: i32) -> bool { return f >= first }
	for {
		split_any := false
		nf := i32(len(hm.face_alive))
		for f in first ..< nf {
			if !hm.face_alive[f] do continue
			v := [3]u32{hm.vert[3 * f], hm.vert[3 * f + 1], hm.vert[3 * f + 2]}
			p := [3][3]f32{hm.positions[v[0]], hm.positions[v[1]], hm.positions[v[2]]}
			c := (p[0] + p[1] + p[2]) / 3
			sc := (sigma[v[0]] + sigma[v[1]] + sigma[v[2]]) / 3
			ok := sc > 0
			for k in 0 ..< 3 {
				d := ALPHA * linalg.length(c - p[k])
				if d <= sc || d <= sigma[v[k]] do ok = false
			}
			if !ok do continue
			split_face(hm, f, c)
			append(sigma, sc)
			split_any = true
		}
		if !split_any || len(hm.positions) - start_vertices > MAX_NEW do break
		relax_patch(hm, first)
	}
	relax_patch(hm, first)
}

// Flips patch-interior edges until every one is locally Delaunay (the two
// angles opposite it sum to at most 180°).
@(private = "file")
relax_patch :: proc(hm: ^Halfedge_Mesh, first: i32) {
	for _ in 0 ..< 50 {
		flipped := false
		for h in 3 * first ..< i32(len(hm.vert)) {
			t := hm.twin[h]
			if t < h || t < 3 * first || !hm.face_alive[he_face(h)] do continue // each edge once, both faces in the patch
			opp :: proc(hm: ^Halfedge_Mesh, h: i32) -> f32 {
				a, b, c := hm.positions[hm.vert[h]], hm.positions[he_dest(hm, h)], hm.positions[hm.vert[he_prev(h)]]
				u, v := linalg.normalize0(a - c), linalg.normalize0(b - c)
				return math.acos(clamp(linalg.dot(u, v), -1, 1))
			}
			if opp(hm, h) + opp(hm, t) > math.PI + 1e-4 && flip_edge(hm, h) do flipped = true
		}
		if !flipped do break
	}
}

// ---------------------------------------------------------------------------
// Zipping slits

// Scans need this before filling: many of their "holes" are cracks where
// the surface was never stitched, two copies of a vertex lying almost on
// top of each other. Filling such a slit makes needle triangles; merging
// the copies closes it. Only a pair one edge apart along a boundary (x, b,
// y) is merged: the two edges x-b and b-y become one, so x stays a single
// fan of faces. Repeating that closes a long crack edge by edge, like a
// zipper. Returns the pairs merged.
@(private = "file")
zip_slits :: proc(hm: ^Halfedge_Mesh, ratio: f32) -> (zipped: int) {
	for _ in 0 ..< 256 {
		before := zipped
		loops := boundary_loops(hm, context.temp_allocator)
		for loop in loops {
			n := len(loop)
			if n < 4 do continue // a 3-edge loop would leave an edge from a vertex to itself
			for i in 0 ..< n {
				h1, h2 := loop[i], loop[(i + 1) % n]
				// Still two consecutive boundary half-edges (earlier zips may have changed the loop)?
				if hm.twin[h1] >= 0 || hm.twin[h2] >= 0 || !hm.face_alive[he_face(h1)] || !hm.face_alive[he_face(h2)] do continue
				if he_dest(hm, h1) != hm.vert[h2] do continue
				fan := vertex_fan(hm, hm.vert[h2])
				if fan[len(fan) - 1] != h2 do continue
				x, b, y := hm.vert[h1], hm.vert[h2], he_dest(hm, h2)
				if x == y do continue
				px, pb, py := hm.positions[x], hm.positions[b], hm.positions[y]
				if linalg.length(px - py) > ratio * (linalg.length(px - pb) + linalg.length(pb - py)) / 2 do continue
				if zip_pair(hm, x, y) do zipped += 1
			}
		}
		if zipped == before do break
	}
	return
}

// Merges boundary vertex y into x and twins every pair of boundary edges
// x->u, u->x that results. Refused if x and y share a neighbour that would
// end up with a third face on one edge.
@(private = "file")
zip_pair :: proc(hm: ^Halfedge_Mesh, x, y: u32) -> bool {
	// Boundary half-edges leaving and entering a vertex (each boundary vertex has one of each).
	out_of :: proc(hm: ^Halfedge_Mesh, v: u32) -> i32 { f := vertex_fan(hm, v); return f[len(f) - 1] }
	into :: proc(hm: ^Halfedge_Mesh, v: u32) -> i32 { return he_prev(hm.vert_he[v]) }
	ox, ix, oy, iy := out_of(hm, x), into(hm, x), out_of(hm, y), into(hm, y)
	if hm.twin[ox] >= 0 || hm.twin[iy] >= 0 || hm.twin[oy] >= 0 || hm.twin[ix] >= 0 do return false
	// The merged boundary pairs: x->b with b->y, and possibly y->d with d->x.
	pairs := 0
	if he_dest(hm, ox) == hm.vert[iy] do pairs += 1
	if he_dest(hm, oy) == hm.vert[ix] do pairs += 1
	if pairs == 0 do return false
	// Any other shared neighbour would get an edge with three faces.
	nx := vertex_neighbours(hm, x)
	for u in vertex_neighbours(hm, y) {
		if (u == he_dest(hm, ox) && u == hm.vert[iy]) || (u == he_dest(hm, oy) && u == hm.vert[ix]) do continue
		for w in nx do if w == u do return false
		if u == x do return false
	}
	fan_x := vertex_fan(hm, x)
	fan_y := vertex_fan(hm, y)
	for h in fan_y do hm.vert[h] = x
	if he_dest(hm, ox) == hm.vert[iy] do set_twin(hm, ox, iy)
	if he_dest(hm, oy) == hm.vert[ix] do set_twin(hm, oy, ix)
	hm.positions[x] = (hm.positions[x] + hm.positions[y]) / 2
	hm.vert_he[y] = -1
	hm.vert_he[x] = fan_x[0]
	normalize_vert_he(hm, x)
	normalize_vert_he(hm, he_dest(hm, ox))
	normalize_vert_he(hm, hm.vert[oy] == x ? he_dest(hm, oy) : x)
	normalize_vert_he(hm, hm.vert[ix])
	return true
}
