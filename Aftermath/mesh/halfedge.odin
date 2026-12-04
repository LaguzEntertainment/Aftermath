package mesh

// An editable triangle mesh: directed edges (Campagna, Kobbelt, Seidel 1998),
// the compact half-edge structure for triangle meshes.
//
// Face f owns the half-edges 3f, 3f+1, 3f+2, in winding order, so next,
// prev and face are arithmetic and need no storage. Each half-edge stores
// its origin vertex and its twin (the half-edge running the other way along
// the same edge, -1 on a boundary). UVs and normals are per half-edge: the
// face's corner at the half-edge's origin, as in Mesh.
//
// Built from a Mesh that is manifold (every edge in at most two faces, in
// opposite directions; every vertex one fan of faces). `repair` makes any
// mesh so. Edits (flip, split, collapse) keep it manifold; collapsed faces
// stay as dead slots until `to_mesh` compacts them. Everything is
// deterministic: no maps are iterated, and edits touch only the faces named.

import "core:fmt"
import "core:math/linalg"

Halfedge_Mesh :: struct {
	positions:     [dynamic][3]f32,
	vert:          [dynamic]u32,    // per half-edge: its origin vertex
	twin:          [dynamic]i32,    // per half-edge: the opposite half-edge; -1 on a boundary
	uvs:           [dynamic][2]f32, // per half-edge (the corner at its origin); empty: none
	normals:       [dynamic][3]f32, // per half-edge; empty: none
	face_material: [dynamic]i32,    // per face; empty: none
	face_alive:    [dynamic]bool,   // per face; false after a collapse removed it
	vert_he:       [dynamic]i32,    // per vertex: an outgoing half-edge, on a boundary the first of the fan; -1: unused
}

Halfedge_Error :: enum {
	None,
	Bad_Index,           // an index past the vertex list
	Degenerate_Face,     // a face uses one vertex twice
	Not_Manifold_Edge,   // an edge in more than two faces, or two faces running it the same way
	Not_Manifold_Vertex, // the faces around a vertex form more than one fan
}

halfedge_destroy :: proc(hm: ^Halfedge_Mesh) {
	delete(hm.positions); delete(hm.vert); delete(hm.twin); delete(hm.uvs); delete(hm.normals)
	delete(hm.face_material); delete(hm.face_alive); delete(hm.vert_he)
	hm^ = {}
}

he_next :: #force_inline proc "contextless" (h: i32) -> i32 { return h - h % 3 + (h + 1) % 3 }
he_prev :: #force_inline proc "contextless" (h: i32) -> i32 { return h - h % 3 + (h + 2) % 3 }
he_face :: #force_inline proc "contextless" (h: i32) -> i32 { return h / 3 }
he_origin :: #force_inline proc "contextless" (hm: ^Halfedge_Mesh, h: i32) -> u32 { return hm.vert[h] }
he_dest :: #force_inline proc "contextless" (hm: ^Halfedge_Mesh, h: i32) -> u32 { return hm.vert[he_next(h)] }

halfedge_face_count :: proc(hm: ^Halfedge_Mesh) -> int { return len(hm.face_alive) }

@(private)
set_twin :: #force_inline proc(hm: ^Halfedge_Mesh, a, b: i32) {
	if a >= 0 do hm.twin[a] = b
	if b >= 0 do hm.twin[b] = a
}

// ---------------------------------------------------------------------------
// Building and converting

// Builds the structure; fails (with the face or vertex at fault) if `m` is
// not manifold.
halfedge_from_mesh :: proc(m: Mesh, allocator := context.allocator) -> (hm: Halfedge_Mesh, err: Halfedge_Error, at: int) {
	context.allocator = allocator
	nv := len(m.positions)
	nf := triangle_count(m)
	nh := 3 * nf
	append(&hm.positions, ..m.positions[:])
	resize(&hm.vert, nh)
	resize(&hm.twin, nh)
	for i in 0 ..< nh {
		if int(m.indices[i]) >= nv { halfedge_destroy(&hm); return {}, .Bad_Index, i / 3 }
		hm.vert[i] = m.indices[i]
	}
	if len(m.uvs) == nh do append(&hm.uvs, ..m.uvs[:])
	if len(m.normals) == nh do append(&hm.normals, ..m.normals[:])
	if len(m.face_material) == nf do append(&hm.face_material, ..m.face_material[:])
	resize(&hm.face_alive, nf)
	for &a in hm.face_alive do a = true
	resize(&hm.vert_he, nv)
	for &v in hm.vert_he do v = -1

	directed := make(map[[2]u32]i32, nh, context.temp_allocator)
	for h in 0 ..< i32(nh) {
		a, b := hm.vert[h], he_dest(&hm, h)
		if a == b || hm.vert[he_prev(h)] == a { halfedge_destroy(&hm); return {}, .Degenerate_Face, int(h / 3) }
		if ([2]u32{a, b} in directed) { halfedge_destroy(&hm); return {}, .Not_Manifold_Edge, int(h / 3) }
		directed[{a, b}] = h
	}
	outgoing := make([]i32, nv, context.temp_allocator)
	for h in 0 ..< i32(nh) {
		hm.twin[h] = directed[{he_dest(&hm, h), hm.vert[h]}] or_else -1
		v := hm.vert[h]
		outgoing[v] += 1
		if hm.vert_he[v] < 0 do hm.vert_he[v] = h
	}
	// One fan per vertex: walking around it must meet every outgoing half-edge.
	for v in 0 ..< nv {
		if hm.vert_he[v] < 0 do continue
		normalize_vert_he(&hm, u32(v))
		if fan_size(&hm, u32(v)) != int(outgoing[v]) { halfedge_destroy(&hm); return {}, .Not_Manifold_Vertex, v }
	}
	return hm, .None, -1
}

// The live faces as a Mesh. Vertices no live face uses are dropped (the
// others keep their order); `new_vertex` maps old vertex indices to new
// ones (-1: dropped).
halfedge_to_mesh :: proc(hm: ^Halfedge_Mesh, allocator := context.allocator) -> (m: Mesh, new_vertex: []i32) {
	context.allocator = allocator
	nv := len(hm.positions)
	new_vertex = make([]i32, nv)
	for &x in new_vertex do x = -1
	used := make([]bool, nv, context.temp_allocator)
	for alive, f in hm.face_alive do if alive do for k in 0 ..< 3 do used[hm.vert[3 * f + k]] = true
	for u, v in used do if u {
		new_vertex[v] = i32(len(m.positions))
		append(&m.positions, hm.positions[v])
	}
	has_uv := len(hm.uvs) == len(hm.vert)
	has_n := len(hm.normals) == len(hm.vert)
	has_mat := len(hm.face_material) == len(hm.face_alive)
	for alive, f in hm.face_alive do if alive {
		for k in 0 ..< 3 {
			h := 3 * f + k
			append(&m.indices, u32(new_vertex[hm.vert[h]]))
			if has_uv do append(&m.uvs, hm.uvs[h])
			if has_n do append(&m.normals, hm.normals[h])
		}
		if has_mat do append(&m.face_material, hm.face_material[f])
	}
	return
}

// ---------------------------------------------------------------------------
// Walking around vertices

// Makes vert_he[v] the first outgoing half-edge of v's fan: on a boundary,
// the one with no face before it.
normalize_vert_he :: proc(hm: ^Halfedge_Mesh, v: u32) {
	h := hm.vert_he[v]
	if h < 0 do return
	start := h
	for {
		p := hm.twin[he_prev(h)] // the outgoing half-edge one face back
		if p < 0 do break
		h = p
		if h == start do break // interior: any start is the first
	}
	hm.vert_he[v] = h
}

// The next outgoing half-edge around the origin of h, or -1 at the end of
// a boundary fan.
he_rotate :: #force_inline proc "contextless" (hm: ^Halfedge_Mesh, h: i32) -> i32 {
	t := hm.twin[h]
	return t < 0 ? -1 : he_next(t)
}

// The outgoing half-edges of v, in order around it (temp-allocated).
vertex_fan :: proc(hm: ^Halfedge_Mesh, v: u32) -> []i32 {
	out := make([dynamic]i32, context.temp_allocator)
	start := hm.vert_he[v]
	for h := start; h >= 0; {
		append(&out, h)
		h = he_rotate(hm, h)
		if h == start do break
		if len(out) > len(hm.vert) do break // a broken structure must not hang the caller
	}
	return out[:]
}

@(private = "file")
fan_size :: proc(hm: ^Halfedge_Mesh, v: u32) -> int { return len(vertex_fan(hm, v)) }

is_boundary_vertex :: proc(hm: ^Halfedge_Mesh, v: u32) -> bool {
	h := hm.vert_he[v]
	return h >= 0 && hm.twin[he_prev(h)] < 0
}

// The vertices joined to v by an edge, in order around it (temp-allocated).
vertex_neighbours :: proc(hm: ^Halfedge_Mesh, v: u32) -> []u32 {
	out := make([dynamic]u32, context.temp_allocator)
	fan := vertex_fan(hm, v)
	for h in fan do append(&out, he_dest(hm, h))
	if len(fan) > 0 && is_boundary_vertex(hm, v) do append(&out, hm.vert[he_prev(fan[0])])
	return out[:]
}

valence :: proc(hm: ^Halfedge_Mesh, v: u32) -> int { return len(vertex_neighbours(hm, v)) }

// Every boundary as a loop of half-edges (each with twin -1), in order
// along the boundary; loops start at their lowest half-edge.
boundary_loops :: proc(hm: ^Halfedge_Mesh, allocator := context.allocator) -> [][]i32 {
	loops := make([dynamic][]i32, allocator)
	seen := make([]bool, len(hm.vert), context.temp_allocator)
	for alive, f in hm.face_alive do if alive do for k in 0 ..< 3 {
		h0 := i32(3 * f + k)
		if hm.twin[h0] >= 0 || seen[h0] do continue
		loop := make([dynamic]i32, allocator)
		for h := h0; !seen[h]; {
			seen[h] = true
			append(&loop, h)
			// The boundary half-edge leaving h's end: the last of that vertex's fan.
			fan := vertex_fan(hm, he_dest(hm, h))
			h = fan[len(fan) - 1]
		}
		append(&loops, loop[:])
	}
	return loops[:]
}

// ---------------------------------------------------------------------------
// Edits

@(private)
Corner :: struct { uv: [2]f32, n: [3]f32 }

@(private)
get_corner :: proc(hm: ^Halfedge_Mesh, h: i32) -> (c: Corner) {
	if len(hm.uvs) == len(hm.vert) do c.uv = hm.uvs[h]
	if len(hm.normals) == len(hm.vert) do c.n = hm.normals[h]
	return
}

@(private)
put :: proc(hm: ^Halfedge_Mesh, h: i32, v: u32, c: Corner) {
	hm.vert[h] = v
	if len(hm.uvs) == len(hm.vert) do hm.uvs[h] = c.uv
	if len(hm.normals) == len(hm.vert) do hm.normals[h] = c.n
}

@(private)
lerp_corner :: proc(a, b: Corner, t: f32) -> Corner {
	return {linalg.lerp(a.uv, b.uv, t), linalg.normalize0(linalg.lerp(a.n, b.n, t))}
}

@(private)
new_face :: proc(hm: ^Halfedge_Mesh, material: i32) -> i32 {
	f := i32(len(hm.face_alive))
	for _ in 0 ..< 3 {
		append(&hm.vert, 0)
		append(&hm.twin, -1)
		if len(hm.uvs) > 0 do append(&hm.uvs, [2]f32{})
		if len(hm.normals) > 0 do append(&hm.normals, [3]f32{})
	}
	append(&hm.face_alive, true)
	if len(hm.face_material) > 0 do append(&hm.face_material, material)
	return 3 * f
}

@(private)
reset_vert_he :: proc(hm: ^Halfedge_Mesh, v: u32, h: i32) {
	hm.vert_he[v] = h
	normalize_vert_he(hm, v)
}

@(private = "file")
corners_match :: proc(hm: ^Halfedge_Mesh, a, b: i32) -> bool {
	ca, cb := get_corner(hm, a), get_corner(hm, b)
	return ca.uv == cb.uv && ca.n == cb.n
}

// Flips the edge of h to join the two vertices opposite it. Refused on a
// boundary, where the new edge exists already, and across a UV or normal
// seam or a material change (a flip there would smear attributes).
flip_edge :: proc(hm: ^Halfedge_Mesh, h: i32) -> bool {
	t := hm.twin[h]
	if t < 0 do return false
	f0, f1 := he_face(h), he_face(t)
	h1, h2, t1, t2 := he_next(h), he_prev(h), he_next(t), he_prev(t)
	a, b, c, d := hm.vert[h], hm.vert[h1], hm.vert[h2], hm.vert[t2]
	if c == d do return false
	for n in vertex_neighbours(hm, c) do if n == d do return false
	if !corners_match(hm, h, t1) || !corners_match(hm, h1, t) do return false
	if len(hm.face_material) > 0 && hm.face_material[f0] != hm.face_material[f1] do return false

	ca, cb, cc, cd := get_corner(hm, h), get_corner(hm, h1), get_corner(hm, h2), get_corner(hm, t2)
	o_bc, o_ca, o_ad, o_db := hm.twin[h1], hm.twin[h2], hm.twin[t1], hm.twin[t2]
	b0, b1 := 3 * f0, 3 * f1
	put(hm, b0, c, cc); put(hm, b0 + 1, a, ca); put(hm, b0 + 2, d, cd) // (c, a, d)
	put(hm, b1, d, cd); put(hm, b1 + 1, b, cb); put(hm, b1 + 2, c, cc) // (d, b, c)
	set_twin(hm, b0, o_ca); set_twin(hm, b0 + 1, o_ad)
	set_twin(hm, b1, o_db); set_twin(hm, b1 + 1, o_bc)
	set_twin(hm, b0 + 2, b1 + 2)
	reset_vert_he(hm, a, b0 + 1); reset_vert_he(hm, b, b1 + 1)
	reset_vert_he(hm, c, b0); reset_vert_he(hm, d, b1)
	return true
}

// Splits the edge of h at `t` (0: its origin, 1: its end) with a new vertex,
// and each face on it in two. Returns the new vertex.
split_edge :: proc(hm: ^Halfedge_Mesh, h: i32, t: f32) -> u32 {
	tw := hm.twin[h]
	h1, h2 := he_next(h), he_prev(h)
	a, b, c := hm.vert[h], hm.vert[h1], hm.vert[h2]
	ca, cb, cc := get_corner(hm, h), get_corner(hm, h1), get_corner(hm, h2)
	o_bc, o_ca := hm.twin[h1], hm.twin[h2]
	mid := u32(len(hm.positions))
	append(&hm.positions, linalg.lerp(hm.positions[a], hm.positions[b], t))
	append(&hm.vert_he, -1)

	f0 := he_face(h)
	b0 := 3 * f0
	g0 := new_face(hm, len(hm.face_material) > 0 ? hm.face_material[f0] : -1)
	cm0 := lerp_corner(ca, cb, t)
	put(hm, b0, a, ca); put(hm, b0 + 1, mid, cm0); put(hm, b0 + 2, c, cc) // (a, m, c)
	put(hm, g0, mid, cm0); put(hm, g0 + 1, b, cb); put(hm, g0 + 2, c, cc) // (m, b, c)
	set_twin(hm, b0 + 2, o_ca)
	set_twin(hm, g0 + 1, o_bc)
	set_twin(hm, b0 + 1, g0 + 2)
	hm.twin[b0] = -1
	hm.twin[g0] = -1
	if tw >= 0 {
		t1, t2 := he_next(tw), he_prev(tw)
		d := hm.vert[t2]
		cb1, ca1, cd := get_corner(hm, tw), get_corner(hm, t1), get_corner(hm, t2)
		o_ad, o_db := hm.twin[t1], hm.twin[t2]
		f1 := he_face(tw)
		b1 := 3 * f1
		g1 := new_face(hm, len(hm.face_material) > 0 ? hm.face_material[f1] : -1)
		cm1 := lerp_corner(ca1, cb1, t)
		put(hm, b1, b, cb1); put(hm, b1 + 1, mid, cm1); put(hm, b1 + 2, d, cd) // (b, m, d)
		put(hm, g1, mid, cm1); put(hm, g1 + 1, a, ca1); put(hm, g1 + 2, d, cd) // (m, a, d)
		set_twin(hm, b1 + 2, o_db)
		set_twin(hm, g1 + 1, o_ad)
		set_twin(hm, b1 + 1, g1 + 2)
		set_twin(hm, b0, g1)  // a->m with m->a
		set_twin(hm, g0, b1)  // m->b with b->m
		reset_vert_he(hm, d, b1 + 2)
	}
	reset_vert_he(hm, a, b0); reset_vert_he(hm, b, g0 + 1)
	reset_vert_he(hm, c, b0 + 2); reset_vert_he(hm, mid, g0)
	return mid
}

// Can the edge of h be collapsed without breaking the mesh? The link
// condition (the two ends share no neighbour but the vertices opposite the
// edge), no pinching of two boundaries through an interior edge, no face
// left hanging, and no opposite vertex left with two faces only.
can_collapse :: proc(hm: ^Halfedge_Mesh, h: i32) -> bool {
	t := hm.twin[h]
	a, b := hm.vert[h], he_dest(hm, h)
	c := hm.vert[he_prev(h)]
	d: u32 = max(u32)
	if t >= 0 do d = hm.vert[he_prev(t)]
	if t >= 0 && is_boundary_vertex(hm, a) && is_boundary_vertex(hm, b) do return false
	if hm.twin[he_next(h)] < 0 && hm.twin[he_prev(h)] < 0 do return false
	if t >= 0 && hm.twin[he_next(t)] < 0 && hm.twin[he_prev(t)] < 0 do return false
	if !is_boundary_vertex(hm, c) && valence(hm, c) <= 3 do return false
	if t >= 0 && !is_boundary_vertex(hm, d) && valence(hm, d) <= 3 do return false
	nb := vertex_neighbours(hm, b)
	for x in vertex_neighbours(hm, a) {
		if x == b || x == c || x == d do continue
		for y in nb do if x == y do return false
	}
	return true
}

// Collapses the edge of h: its end vertex merges into its origin, which
// moves to `p`; the one or two faces on the edge are removed. Returns false
// (and changes nothing) where can_collapse says no. The merged vertex's
// corners keep their UVs and normals.
collapse_edge :: proc(hm: ^Halfedge_Mesh, h: i32, p: [3]f32) -> bool {
	if !can_collapse(hm, h) do return false
	t := hm.twin[h]
	a, b := hm.vert[h], he_dest(hm, h)
	c := hm.vert[he_prev(h)]
	fan_a := vertex_fan(hm, a)
	fan_b := vertex_fan(hm, b)
	fan_c := vertex_fan(hm, c)
	fan_d: []i32
	if t >= 0 do fan_d = vertex_fan(hm, hm.vert[he_prev(t)])

	set_twin(hm, hm.twin[he_next(h)], hm.twin[he_prev(h)])
	if t >= 0 do set_twin(hm, hm.twin[he_next(t)], hm.twin[he_prev(t)])
	for x in fan_b do hm.vert[x] = a
	kill :: proc(hm: ^Halfedge_Mesh, f: i32) {
		hm.face_alive[f] = false
		for k in 0 ..< i32(3) do hm.twin[3 * f + k] = -1
	}
	f0 := he_face(h)
	kill(hm, f0)
	f1: i32 = -1
	if t >= 0 { f1 = he_face(t); kill(hm, f1) }
	hm.positions[a] = p
	hm.vert_he[b] = -1

	live :: proc(hm: ^Halfedge_Mesh, fans: ..[]i32) -> i32 {
		for fan in fans do for x in fan do if hm.face_alive[he_face(x)] do return x
		return -1
	}
	reset_vert_he(hm, a, live(hm, fan_a, fan_b))
	reset_vert_he(hm, c, live(hm, fan_c))
	if t >= 0 do reset_vert_he(hm, hm.vert[he_prev(t)], live(hm, fan_d))
	return true
}

// ---------------------------------------------------------------------------
// Checking

// Checks every invariant; on failure says which, in words (temp-allocated).
// For tests and debugging: it walks every vertex fan.
halfedge_validate :: proc(hm: ^Halfedge_Mesh) -> (ok: bool, problem: string) {
	nh := i32(len(hm.vert))
	outgoing := make([]int, len(hm.positions), context.temp_allocator)
	directed := make(map[[2]u32]bool, int(nh), context.temp_allocator)
	for alive, f in hm.face_alive {
		if !alive do continue
		for k in 0 ..< i32(3) {
			h := i32(3 * f) + k
			a, b := hm.vert[h], he_dest(hm, h)
			if a == b do return false, fmt.tprintf("face %d uses vertex %d twice", f, a)
			if ([2]u32{a, b} in directed) do return false, fmt.tprintf("edge %d->%d appears twice", a, b)
			directed[{a, b}] = true
			outgoing[a] += 1
			t := hm.twin[h]
			if t < 0 do continue
			if t >= nh || !hm.face_alive[he_face(t)] do return false, fmt.tprintf("half-edge %d: twin %d is dead or out of range", h, t)
			if hm.twin[t] != h do return false, fmt.tprintf("half-edge %d: twin %d does not point back", h, t)
			if hm.vert[t] != b || he_dest(hm, t) != a do return false, fmt.tprintf("half-edge %d: twin %d runs along another edge", h, t)
		}
	}
	for v in 0 ..< len(hm.positions) {
		h := hm.vert_he[v]
		if outgoing[v] == 0 {
			if h >= 0 && hm.face_alive[he_face(h)] do return false, fmt.tprintf("unused vertex %d points at a live half-edge", v)
			continue
		}
		if h < 0 || !hm.face_alive[he_face(h)] || hm.vert[h] != u32(v) do return false, fmt.tprintf("vertex %d: vert_he %d is not one of its live outgoing half-edges", v, h)
		if hm.twin[he_prev(h)] >= 0 {
			// An interior start is fine only if the vertex has no boundary at all.
			for x in vertex_fan(hm, u32(v)) do if hm.twin[x] < 0 do return false, fmt.tprintf("vertex %d: vert_he is not the first of its boundary fan", v)
		}
		if n := len(vertex_fan(hm, u32(v))); n != outgoing[v] do return false, fmt.tprintf("vertex %d: fan of %d, but %d outgoing half-edges", v, n, outgoing[v])
	}
	return true, ""
}
