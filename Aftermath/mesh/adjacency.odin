package mesh

// Which faces meet at which edges. Works on any triangle soup: an edge shared
// by more than two faces (non-manifold) joins every pair of them, and faces
// that only touch at a vertex are not neighbours.
//
// Deterministic: built by sorting (edge, face) keys, never by map order.


// Faces around each face, compressed: the neighbours of face f are
// face[ptr[f]:ptr[f+1]], and edge[i] is the shared edge (two vertex indices,
// smaller first) of entry i. Every neighbour pair is listed from both sides.
Face_Adjacency :: struct {
	ptr:  []i32,     // face count + 1
	face: []i32,
	edge: [][2]u32,
}

face_adjacency_destroy :: proc(a: ^Face_Adjacency) {
	delete(a.ptr); delete(a.face); delete(a.edge)
	a^ = {}
}

face_adjacency :: proc(m: Mesh, allocator := context.allocator) -> (adj: Face_Adjacency) {
	nf := triangle_count(m)
	Use :: struct { a, b: u32, f: i32 }
	uses := make([]Use, 3 * nf, context.temp_allocator)
	{
		// Sorted by (a, b, f): a stable radix sort on (a, b) keeps face order.
		raw := make([]Use, 3 * nf, context.temp_allocator)
		keys := make([]u64, 3 * nf, context.temp_allocator)
		for t in 0 ..< nf do for k in 0 ..< 3 {
			a, b := m.indices[3 * t + k], m.indices[3 * t + (k + 1) % 3]
			raw[3 * t + k] = {min(a, b), max(a, b), i32(t)}
			keys[3 * t + k] = u64(min(a, b)) << 32 | u64(max(a, b))
		}
		for o, i in radix_order(keys, context.temp_allocator) do uses[i] = raw[o]
	}
	// Pairs (f, g) per shared edge, both directions.
	Pair :: struct { f, g: i32, e: [2]u32 }
	pairs := make([dynamic]Pair, 0, 3 * nf, context.temp_allocator)
	for i := 0; i < len(uses); {
		j := i
		for j < len(uses) && uses[j].a == uses[i].a && uses[j].b == uses[i].b do j += 1
		for x in i ..< j do for y in i ..< j {
			if x != y && uses[x].f != uses[y].f do append(&pairs, Pair{uses[x].f, uses[y].f, {uses[i].a, uses[i].b}})
		}
		i = j
	}
	// Sorted by (f, g), then edge: pairs were made in edge order, and the
	// radix sort is stable.
	pkeys := make([]u64, len(pairs), context.temp_allocator)
	for p, i in pairs do pkeys[i] = u64(p.f) << 32 | u64(p.g)
	porder := radix_order(pkeys, context.temp_allocator)
	adj.ptr = make([]i32, nf + 1, allocator)
	adj.face = make([]i32, len(pairs), allocator)
	adj.edge = make([][2]u32, len(pairs), allocator)
	for o, i in porder {
		p := pairs[o]
		adj.ptr[p.f + 1] += 1
		adj.face[i] = p.g
		adj.edge[i] = p.e
	}
	for f in 0 ..< nf do adj.ptr[f + 1] += adj.ptr[f]
	return
}

// Connected pieces over shared edges: per face its piece (0, 1, ... in order
// of each piece's first face), and the piece count.
face_components :: proc(adj: Face_Adjacency, allocator := context.allocator) -> (piece: []i32, count: int) {
	nf := len(adj.ptr) - 1
	piece = make([]i32, nf, allocator)
	for &p in piece do p = -1
	stack := make([dynamic]i32, context.temp_allocator)
	for start in 0 ..< nf {
		if piece[start] >= 0 do continue
		piece[start] = i32(count)
		append(&stack, i32(start))
		for len(stack) > 0 {
			f := pop(&stack)
			for i in adj.ptr[f] ..< adj.ptr[f + 1] {
				g := adj.face[i]
				if piece[g] < 0 { piece[g] = i32(count); append(&stack, g) }
			}
		}
		count += 1
	}
	return
}
