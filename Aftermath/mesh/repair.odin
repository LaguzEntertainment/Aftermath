package mesh

// Repair: turns any triangle soup into a manifold mesh that
// halfedge_from_mesh accepts, changing as little as it can, and reports what
// it did. AI-generated meshes and scans need it before any editing
// (hole filling, remeshing, offsetting).
//
//   1. Faces that use a vertex twice are removed.
//   2. Faces on the same three vertices as an earlier face are removed
//      (either winding: a double-sided sheet keeps one side).
//   3. Orientation: within every piece, faces are turned to agree with their
//      neighbours across ordinary edges. A closed piece ends up facing
//      outwards (positive volume); an open one keeps the winding most of its
//      area had.
//   4. Non-manifold edges (more than two faces, or two faces running the
//      edge the same way) are cut: faces are paired across the edge in
//      opposite directions where they can be, the rest no longer join there.
//   5. Non-manifold vertices (faces around them forming several fans, e.g.
//      two cones touching at the tip, or after step 4) are split: each extra
//      fan gets its own copy of the vertex.
//   6. Should an edge still be used twice in one direction, the later faces
//      get vertices of their own (a last resort; it shows in the report).
//   7. Vertices no face uses are removed.
//
// Faces with no area (three vertices in a line) are kept and counted: they
// are valid topology, and remeshing removes them properly.
//
// Deterministic: every pass runs in face or vertex order and sorts its keys.

import "core:math/linalg"
import "core:slice"

Repair_Report :: struct {
	degenerate_faces:  int, // used a vertex twice: removed
	duplicate_faces:   int, // same three vertices as an earlier face: removed
	flipped_faces:     int, // turned to agree with their neighbours
	nonmanifold_edges: int, // in more than two faces, or two faces the same way: cut
	split_vertices:    int, // extra copies made where separate fans met
	detached_faces:    int, // given vertices of their own as a last resort
	unused_vertices:   int, // no face used them: removed
	zero_area_faces:   int, // kept, counted
}

repair_changed :: proc(r: Repair_Report) -> bool {
	return r.degenerate_faces + r.duplicate_faces + r.flipped_faces + r.nonmanifold_edges + r.split_vertices + r.detached_faces + r.unused_vertices > 0
}

// Keeps the faces with keep[f]; per-corner and per-face data follow.
remove_faces :: proc(m: ^Mesh, keep: []bool) {
	nf := triangle_count(m^)
	has_uv := len(m.uvs) == len(m.indices)
	has_n := len(m.normals) == len(m.indices)
	has_mat := len(m.face_material) == nf
	w := 0
	for f in 0 ..< nf {
		if !keep[f] do continue
		for k in 0 ..< 3 {
			m.indices[3 * w + k] = m.indices[3 * f + k]
			if has_uv do m.uvs[3 * w + k] = m.uvs[3 * f + k]
			if has_n do m.normals[3 * w + k] = m.normals[3 * f + k]
		}
		if has_mat do m.face_material[w] = m.face_material[f]
		w += 1
	}
	resize(&m.indices, 3 * w)
	if has_uv do resize(&m.uvs, 3 * w)
	if has_n do resize(&m.normals, 3 * w)
	if has_mat do resize(&m.face_material, w)
}

// Reverses a face's winding (its corners 1 and 2 swap, with their data).
flip_face :: proc(m: ^Mesh, f: int) {
	i, j := 3 * f + 1, 3 * f + 2
	m.indices[i], m.indices[j] = m.indices[j], m.indices[i]
	if len(m.uvs) == len(m.indices) do m.uvs[i], m.uvs[j] = m.uvs[j], m.uvs[i]
	if len(m.normals) == len(m.indices) do m.normals[i], m.normals[j] = m.normals[j], m.normals[i]
}

// One face's use of an edge: the edge's vertices (smaller first), the face,
// which of its edges (from corner k to corner k+1), and whether the face
// runs it from smaller to larger.
@(private = "file")
Use :: struct { a, b: u32, f: i32, k: i8, forward: bool }

@(private = "file")
edge_uses :: proc(m: Mesh) -> []Use {
	nf := triangle_count(m)
	raw := make([]Use, 3 * nf, context.temp_allocator)
	keys := make([]u64, 3 * nf, context.temp_allocator)
	for f in 0 ..< nf do for k in 0 ..< 3 {
		p, q := m.indices[3 * f + k], m.indices[3 * f + (k + 1) % 3]
		raw[3 * f + k] = {min(p, q), max(p, q), i32(f), i8(k), p < q}
		keys[3 * f + k] = u64(min(p, q)) << 32 | u64(max(p, q))
	}
	// Sorted by (a, b, f, k): input is in (f, k) order and the sort is stable.
	uses := make([]Use, 3 * nf, context.temp_allocator)
	for o, i in radix_order(keys, context.temp_allocator) do uses[i] = raw[o]
	return uses
}

// Runs of uses on one edge: [start, end) into uses.
@(private = "file")
edge_runs :: proc(uses: []Use) -> [][2]int {
	runs := make([dynamic][2]int, context.temp_allocator)
	for i := 0; i < len(uses); {
		j := i
		for j < len(uses) && uses[j].a == uses[i].a && uses[j].b == uses[i].b do j += 1
		append(&runs, [2]int{i, j})
		i = j
	}
	return runs[:]
}

repair :: proc(m: ^Mesh) -> (r: Repair_Report) {
	// 1. Faces using a vertex twice.
	{
		nf := triangle_count(m^)
		keep := make([]bool, nf, context.temp_allocator)
		for f in 0 ..< nf {
			a, b, c := m.indices[3 * f], m.indices[3 * f + 1], m.indices[3 * f + 2]
			keep[f] = a != b && b != c && a != c
			if !keep[f] do r.degenerate_faces += 1
		}
		if r.degenerate_faces > 0 do remove_faces(m, keep)
	}
	// 2. Duplicate faces.
	{
		// In face order, so the first face on three vertices is the one kept
		// (the map is only looked up, never iterated).
		nf := triangle_count(m^)
		first := make(map[[3]u32]bool, nf, context.temp_allocator)
		keep := make([]bool, nf, context.temp_allocator)
		for f in 0 ..< nf {
			v := [3]u32{m.indices[3 * f], m.indices[3 * f + 1], m.indices[3 * f + 2]}
			slice.sort(v[:])
			keep[f] = !(v in first)
			if keep[f] do first[v] = true
			else do r.duplicate_faces += 1
		}
		if r.duplicate_faces > 0 do remove_faces(m, keep)
	}
	// 3. Orientation.
	r.flipped_faces = orient(m)
	// 4.-6. Edges and vertices, until halfedge_from_mesh would accept the mesh.
	for _ in 0 ..< 4 {
		cut, split := cut_and_split(m)
		r.nonmanifold_edges += cut
		r.split_vertices += split
		detached := detach_repeated_edges(m)
		r.detached_faces += detached
		if detached == 0 do break
	}
	// 7. Unused vertices.
	r.unused_vertices = remove_unused_vertices(m)
	lo, hi := bounds(m^)
	diag := linalg.length(hi - lo)
	for t in 0 ..< triangle_count(m^) do if face_area(m^, t) <= 1e-12 * diag * diag do r.zero_area_faces += 1
	return
}

// Step 3: consistent winding within each piece. Returns the faces turned.
@(private = "file")
orient :: proc(m: ^Mesh) -> (flipped: int) {
	nf := triangle_count(m^)
	if nf == 0 do return
	uses := edge_uses(m^)
	// Neighbours across edges with exactly two faces: (g, same) where same
	// means both faces run the edge the same way (one must turn).
	Nb :: struct { f, g: i32, same: bool }
	nbs := make([dynamic]Nb, context.temp_allocator)
	open_edge := make([]bool, nf, context.temp_allocator) // the face touches a boundary or non-manifold edge
	for run in edge_runs(uses) {
		n := run[1] - run[0]
		if n == 2 && uses[run[0]].f != uses[run[0] + 1].f {
			x, y := uses[run[0]], uses[run[0] + 1]
			append(&nbs, Nb{x.f, y.f, x.forward == y.forward}, Nb{y.f, x.f, x.forward == y.forward})
		} else {
			for i in run[0] ..< run[1] do open_edge[uses[i].f] = true
		}
	}
	{
		// By (f, g); ties stay in edge order (stable radix sort).
		keys := make([]u64, len(nbs), context.temp_allocator)
		for nb, i in nbs do keys[i] = u64(nb.f) << 32 | u64(nb.g)
		sorted := make([]Nb, len(nbs), context.temp_allocator)
		for o, i in radix_order(keys, context.temp_allocator) do sorted[i] = nbs[o]
		copy(nbs[:], sorted)
	}
	ptr := make([]int, nf + 1, context.temp_allocator)
	for nb in nbs do ptr[nb.f + 1] += 1
	for f in 0 ..< nf do ptr[f + 1] += ptr[f]

	turn := make([]bool, nf, context.temp_allocator)
	seen := make([]bool, nf, context.temp_allocator)
	piece := make([dynamic]i32, context.temp_allocator)
	for start in 0 ..< nf {
		if seen[start] do continue
		clear(&piece)
		seen[start] = true
		append(&piece, i32(start))
		closed := true
		for h := 0; h < len(piece); h += 1 {
			f := piece[h]
			if open_edge[f] do closed = false
			for i in ptr[f] ..< ptr[f + 1] {
				nb := nbs[i]
				want := turn[f] != nb.same
				if !seen[nb.g] {
					seen[nb.g] = true
					turn[nb.g] = want
					append(&piece, nb.g)
				} else if turn[nb.g] != want {
					closed = false // a Möbius-like twist: step 4 cuts that edge
				}
			}
		}
		// Which way round the whole piece goes.
		invert := false
		if closed {
			vol: f64
			for f in piece {
				a, b, c := corner(m^, int(f), 0), corner(m^, int(f), 1), corner(m^, int(f), 2)
				v := f64(linalg.dot(a, linalg.cross(b, c)))
				vol += turn[f] ? -v : v
			}
			invert = vol < 0
		} else {
			kept, turned: f64
			for f in piece {
				if turn[f] do turned += f64(face_area(m^, int(f)))
				else do kept += f64(face_area(m^, int(f)))
			}
			invert = turned > kept
		}
		for f in piece {
			if turn[f] != invert {
				flip_face(m, int(f))
				flipped += 1
			}
		}
	}
	return
}

// Steps 4 and 5. Returns the edges cut and the vertex copies made.
@(private = "file")
cut_and_split :: proc(m: ^Mesh) -> (cut, split: int) {
	nf := triangle_count(m^)
	uses := edge_uses(m^)
	// partner[3f+k]: the face joined across face f's edge k, -1: none.
	partner := make([]i32, 3 * nf, context.temp_allocator)
	for &p in partner do p = -1
	paired := make([]bool, len(uses), context.temp_allocator)
	for run in edge_runs(uses) {
		n := run[1] - run[0]
		if n == 1 do continue
		if n == 2 {
			x, y := uses[run[0]], uses[run[0] + 1]
			if x.forward != y.forward && x.f != y.f {
				partner[3 * int(x.f) + int(x.k)] = y.f
				partner[3 * int(y.f) + int(y.k)] = x.f
				continue
			}
		}
		cut += 1
		for i in run[0] ..< run[1] {
			if paired[i] do continue
			for j in i + 1 ..< run[1] {
				if paired[j] || uses[j].forward == uses[i].forward || uses[j].f == uses[i].f do continue
				paired[i], paired[j] = true, true
				partner[3 * int(uses[i].f) + int(uses[i].k)] = uses[j].f
				partner[3 * int(uses[j].f) + int(uses[j].k)] = uses[i].f
				break
			}
		}
	}

	// Corners grouped by vertex.
	nv := len(m.positions)
	ptr := make([]int, nv + 1, context.temp_allocator)
	for v in m.indices do ptr[v + 1] += 1
	for v in 0 ..< nv do ptr[v + 1] += ptr[v]
	fill := make([]int, nv, context.temp_allocator)
	corners := make([]i32, len(m.indices), context.temp_allocator)
	for v, c in m.indices { corners[ptr[v] + fill[v]] = i32(c); fill[v] += 1 }

	parent := make([dynamic]int, context.temp_allocator)
	find :: proc(p: []int, x: int) -> int { x := x; for p[x] != x { p[x] = p[p[x]]; x = p[x] }; return x }
	for v in 0 ..< nv {
		cs := corners[ptr[v]:ptr[v + 1]]
		if len(cs) < 2 do continue
		resize(&parent, len(cs))
		for &p, i in parent do p = i
		local :: proc(cs: []i32, f: i32) -> int {
			for c, i in cs do if c / 3 == f do return i
			return -1
		}
		for c, i in cs {
			f := c / 3
			k := c % 3
			// The two edges of face f at this corner: k (out of it) and k-1 (into it).
			for e in ([2]i32{k, (k + 2) % 3}) {
				g := partner[3 * f + e]
				if g < 0 do continue
				j := local(cs, g)
				if j < 0 do continue
				ri, rj := find(parent[:], i), find(parent[:], j)
				if ri != rj do parent[max(ri, rj)] = min(ri, rj)
			}
		}
		// The fan of the first corner keeps v; each other fan gets a copy.
		copy_of := make(map[int]u32, 4, context.temp_allocator)
		for c, i in cs {
			root := find(parent[:], i)
			if root == find(parent[:], 0) do continue
			nv2, found := copy_of[root]
			if !found {
				nv2 = u32(len(m.positions))
				append(&m.positions, m.positions[v])
				copy_of[root] = nv2
				split += 1
			}
			m.indices[c] = nv2
		}
	}
	return
}

// Step 6: a directed edge used by two faces makes the later face (and any
// after it) take vertices of its own. Returns the faces detached.
@(private = "file")
detach_repeated_edges :: proc(m: ^Mesh) -> (detached: int) {
	nf := triangle_count(m^)
	seen := make(map[[2]u32]bool, 3 * nf, context.temp_allocator)
	for f in 0 ..< nf {
		repeat := false
		for k in 0 ..< 3 {
			e := [2]u32{m.indices[3 * f + k], m.indices[3 * f + (k + 1) % 3]}
			if e in seen do repeat = true
		}
		if repeat {
			for k in 0 ..< 3 {
				append(&m.positions, m.positions[m.indices[3 * f + k]])
				m.indices[3 * f + k] = u32(len(m.positions) - 1)
			}
			detached += 1
		}
		for k in 0 ..< 3 do seen[{m.indices[3 * f + k], m.indices[3 * f + (k + 1) % 3]}] = true
	}
	return
}

// Removes pieces (faces connected through edges) of fewer than `min_faces`
// triangles: the specks and floaters scans and generators leave around a
// model. Run before fill_holes, which would otherwise close each speck into
// a two-sided sliver. Returns the pieces and faces removed; vertices left
// unused are removed too.
remove_small_pieces :: proc(m: ^Mesh, min_faces: int) -> (pieces, faces: int) {
	adj := face_adjacency(m^, context.temp_allocator)
	piece, count := face_components(adj, context.temp_allocator)
	size := make([]int, count, context.temp_allocator)
	for p in piece do size[p] += 1
	for s in size do if s < min_faces do pieces += 1
	if pieces == 0 do return
	keep := make([]bool, len(piece), context.temp_allocator)
	for p, f in piece {
		keep[f] = size[p] >= min_faces
		if !keep[f] do faces += 1
	}
	remove_faces(m, keep)
	remove_unused_vertices(m)
	return
}

// Drops vertices no face uses; returns how many.
remove_unused_vertices :: proc(m: ^Mesh) -> (removed: int) {
	used := make([]bool, len(m.positions), context.temp_allocator)
	for i in m.indices do used[i] = true
	new_id := make([]u32, len(m.positions), context.temp_allocator)
	w := 0
	for u, v in used {
		if !u { removed += 1; continue }
		new_id[v] = u32(w)
		m.positions[w] = m.positions[v]
		w += 1
	}
	if removed > 0 {
		resize(&m.positions, w)
		for &i in m.indices do i = new_id[i]
	}
	return
}
