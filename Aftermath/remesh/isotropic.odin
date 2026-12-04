package remesh

// Isotropic remeshing: every edge close to one target length, every
// triangle close to equilateral, every interior vertex close to valence 6,
// on the same surface (M. Botsch, L. Kobbelt, "A Remeshing Approach to
// Multiresolution Modeling", SGP 2004; Botsch et al., "Polygon Mesh
// Processing", 2010, section 6.5). Each round:
//
//   1. split edges longer than 4/3 of the target at their middle;
//   2. collapse edges shorter than 4/5 of it, unless that makes a new edge
//      longer than 4/3 or folds a triangle;
//   3. flip edges where that brings the four vertices nearer valence 6
//      (4 on a border);
//   4. move every vertex towards the area-weighted centre of its
//      neighbours, in its tangent plane, then back onto the input surface
//      (closest point).
//
// Features stay where they are: open borders, material changes, UV seams
// and creases (where the faces fold more than `crease_angle`, in lines at
// least `crease_min` target lengths long). Feature
// edges are never flipped, a feature vertex never leaves its feature line,
// and vertices where features meet or end (corners) never move. With
// `keep_border`, border edges are neither split nor collapsed, so the
// border keeps its vertices (to stitch the result back to something).
//
// The rounds work on positions only. UVs, normals and materials are taken
// from the input afterwards: each corner looks up the closest point of the
// input from just inside its face, so a corner on a UV seam takes the UV of
// its own side.
//
// Deterministic: edges are visited in a fixed order (by length, then by
// vertex), no map is iterated where order matters, and the parallel steps
// write per vertex or per face.

import "base:runtime"
@(require) import "core:fmt" // the REMESH_CHECK messages
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "core:slice"
import "aftermath:mesh"
import "aftermath:par"
import "aftermath:spatial"

Options :: struct {
	target:       f32,  // edge length; 0: the input's mean edge length
	rounds:       int,  // split-collapse-flip-relax rounds
	crease_angle: f32,  // degrees: edges whose faces fold more than this are kept (>= 180: none)
	crease_min:   f32,  // crease lines shorter than this many target lengths are not kept (noise on scanned and generated meshes)
	keep_border:  bool, // border edges are neither split nor collapsed
	threads:      int,  // 0: one per core (only the speed depends on it)
}

DEFAULT_OPTIONS :: Options{target = 0, rounds = 5, crease_angle = 60, crease_min = 3, keep_border = false}

Report :: struct {
	target:              f32,
	faces_in, faces_out: int,
	splits, collapses:   int,
	flips:               int,
	feature_edges:       int, // in the input, kept: borders, material changes, UV seams, creases
	seam_edges:          int, // of those: UV seams and material changes
	crease_edges:        int, // of those: creases only
	crease_dropped:      int, // crease edges in lines shorter than crease_min
}

Error :: enum {
	None,
	Empty,
	Not_Manifold, // run mesh.repair first
	Out_Of_Memory,
}

// Feature edges, keyed by their two vertices (lower first).
@(private = "file") FEATURE :: u8(1)
@(private = "file") LOCKED :: u8(2) // a feature that is neither split nor collapsed

@(private = "file")
key :: #force_inline proc "contextless" (a, b: u32) -> [2]u32 { return a < b ? {a, b} : {b, a} }

@(private = "file")
State :: struct {
	hm:       mesh.Halfedge_Mesh,
	feature:  map[[2]u32]u8,
	bvh:      spatial.Bvh,
	outer:    runtime.Allocator, // the caller's allocator (context.temp_allocator is scratch here)
	ref:      mesh.Mesh,
	target:   f32,
	lo, hi:   f32, // collapse below, split above
	report:   ^Report,
	threads:  int,
	// per vertex, for the relax step
	class:    []Vertex_Class,
	next_pos: [][3]f32,
	// per input face: its UV chart (faces joined by edges that are no UV seam
	// and no material change); nil without UVs
	chart:    []i32,
}

@(private = "file")
Vertex_Class :: enum u8 { Free, Line, Corner, Unused }

// Remeshes `m` (which must be manifold: mesh.repair) towards edges of
// opts.target. The result is allocated with `allocator`.
isotropic :: proc(m: mesh.Mesh, opts := DEFAULT_OPTIONS, allocator := context.allocator) -> (out: mesh.Mesh, report: Report, err: Error) {
	nf := mesh.triangle_count(m)
	if nf == 0 do return {}, {}, .Empty

	// Scratch for everything but the result, freed per step.
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != .None do return {}, {}, .Out_Of_Memory
	defer virtual.arena_destroy(&arena)
	outer_alloc := context.allocator
	context.temp_allocator = virtual.arena_allocator(&arena)

	s: State
	s.report = &report
	s.threads = opts.threads
	s.ref = m
	s.outer = outer_alloc
	report.faces_in = nf
	herr: mesh.Halfedge_Error
	s.hm, herr, _ = mesh.halfedge_from_mesh(mesh.Mesh{positions = m.positions, indices = m.indices}, outer_alloc)
	if herr != .None do return {}, report, .Not_Manifold
	defer mesh.halfedge_destroy(&s.hm)
	s.feature = make(map[[2]u32]u8, 1024, outer_alloc)
	defer delete(s.feature)
	s.bvh = spatial.bvh_build(m, outer_alloc)
	defer spatial.bvh_destroy(&s.bvh)
	defer delete(s.chart, outer_alloc)

	// Target length.
	target := opts.target
	if target <= 0 {
		sum: f64
		n := 0
		for h in 0 ..< i32(len(s.hm.vert)) {
			if t := s.hm.twin[h]; t >= 0 && t < h do continue
			sum += f64(edge_length(&s.hm, h))
			n += 1
		}
		target = f32(sum / f64(max(n, 1)))
	}
	report.target = target
	s.target = target
	s.lo, s.hi = target * 4 / 5, target * 4 / 3

	find_features(&s, m, opts)
	free_all(context.temp_allocator)

	for round in 0 ..< max(opts.rounds, 0) {
		split_long(&s); check(&s, round, "split")
		collapse_short(&s); check(&s, round, "collapse")
		flip_to_valence(&s); check(&s, round, "flip")
		relax(&s); check(&s, round, "relax")
	}

	positions_only, _ := mesh.halfedge_to_mesh(&s.hm, context.temp_allocator)
	out = resample(&s, positions_only, allocator)
	report.faces_out = mesh.triangle_count(out)
	return out, report, .None
}

// -define:REMESH_CHECK=true: the mesh is validated after every step (slow;
// for tests and debugging). Frees the step's scratch either way.
REMESH_CHECK :: #config(REMESH_CHECK, false)

@(private = "file")
check :: proc(s: ^State, round: int, step: string) {
	when REMESH_CHECK {
		ok, problem := mesh.halfedge_validate(&s.hm)
		if !ok do panic(fmt.tprintf("remesh round %d, after %s: %s", round, step, problem))
		fmt.eprintfln("remesh round %d %s: ok (%d splits, %d collapses, %d flips)", round, step, s.report.splits, s.report.collapses, s.report.flips)
	}
	free_all(context.temp_allocator)
}

@(private = "file")
edge_length ::#force_inline proc(hm: ^mesh.Halfedge_Mesh, h: i32) -> f32 {
	return linalg.length(hm.positions[mesh.he_dest(hm, h)] - hm.positions[hm.vert[h]])
}

// Canonical half-edge of an edge: the one with no twin, or the lower one.
@(private = "file")
canonical :: #force_inline proc(hm: ^mesh.Halfedge_Mesh, h: i32) -> bool {
	if !hm.face_alive[mesh.he_face(h)] do return false
	t := hm.twin[h]
	return t < 0 || h < t
}

// ---------------------------------------------------------------------------
// Features

@(private = "file")
find_features :: proc(s: ^State, m: mesh.Mesh, opts: Options) {
	hm := &s.hm
	has_uv := len(m.uvs) == len(m.indices)
	has_mat := len(m.face_material) == mesh.triangle_count(m)
	cos_crease := math.cos(math.to_radians(clamp(opts.crease_angle, 0, 180)))
	use_crease := opts.crease_angle < 180
	// Charts: union-find over faces, joined across edges that keep their UVs.
	parent: []i32
	if has_uv {
		parent = make([]i32, mesh.triangle_count(m), context.temp_allocator)
		for &p, i in parent do p = i32(i)
	}
	root :: proc(parent: []i32, x: i32) -> i32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	Crease :: struct { a, b: u32, len: f32 }
	creases := make([dynamic]Crease, context.temp_allocator)
	for h in 0 ..< i32(len(hm.vert)) {
		if !canonical(hm, h) do continue
		a, b := hm.vert[h], mesh.he_dest(hm, h)
		t := hm.twin[h]
		kind := u8(0)
		if t < 0 {
			kind = opts.keep_border ? LOCKED : FEATURE
		} else {
			f, g := mesh.he_face(h), mesh.he_face(t)
			if has_mat && m.face_material[f] != m.face_material[g] do kind = FEATURE
			// UV seam: the corners at either end differ across the edge.
			seam := has_uv && (m.uvs[h] != m.uvs[mesh.he_next(t)] || m.uvs[mesh.he_next(h)] != m.uvs[t])
			if seam do kind = FEATURE
			if has_uv && !seam && (!has_mat || m.face_material[f] == m.face_material[g]) {
				ra, rb := root(parent, f), root(parent, g)
				if ra != rb do parent[max(ra, rb)] = min(ra, rb) // the lower face is the root: the same charts on every run
			}
			if kind != 0 do s.report.seam_edges += 1
			if kind == 0 && use_crease && linalg.dot(mesh.face_normal(m, int(f)), mesh.face_normal(m, int(g))) < cos_crease {
				append(&creases, Crease{a, b, edge_length(hm, h)})
				continue
			}
		}
		if kind != 0 {
			s.feature[key(a, b)] = kind
			s.report.feature_edges += 1
		}
	}

	// Crease lines: edges joined at their vertices, kept if the line is long
	// enough. Short creases on a generated or scanned mesh are mostly noise,
	// and every end of a kept line is a corner that never moves.
	line := make([]i32, len(hm.positions), context.temp_allocator)
	for &x, i in line do x = i32(i)
	for e in creases {
		ra, rb := root(line, i32(e.a)), root(line, i32(e.b))
		if ra != rb do line[max(ra, rb)] = min(ra, rb)
	}
	length := make([]f32, len(hm.positions), context.temp_allocator)
	for e in creases do length[root(line, i32(e.a))] += e.len
	for e in creases {
		if length[root(line, i32(e.a))] < opts.crease_min * s.target {
			s.report.crease_dropped += 1
			continue
		}
		s.feature[key(e.a, e.b)] = FEATURE
		s.report.feature_edges += 1
		s.report.crease_edges += 1
	}
	if has_uv {
		s.chart = make([]i32, len(parent), s.outer)
		for i in 0 ..< len(parent) do s.chart[i] = root(parent, i32(i))
	}
}

@(private = "file")
feature_of :: #force_inline proc(s: ^State, a, b: u32) -> u8 { return s.feature[key(a, b)] or_else 0 }

// What kind of vertex v is: on no feature (Free), inside one feature line
// (Line: two feature edges), or where features meet, end or are locked
// (Corner).
@(private = "file")
classify :: proc(s: ^State, v: u32) -> Vertex_Class {
	if s.hm.vert_he[v] < 0 do return .Unused
	deg := 0
	for n in mesh.vertex_neighbours(&s.hm, v) {
		k := feature_of(s, v, n)
		if k == LOCKED do return .Corner
		if k != 0 do deg += 1
	}
	switch deg {
	case 0: return .Free
	case 2: return .Line
	}
	return .Corner
}

// ---------------------------------------------------------------------------
// 1. Split

// Longest edge first, over the edges there are when a pass starts; passes
// repeat while edges are too long. Splitting in index order instead, new
// edges included, can go on without end: on a coarse mesh the splits keep
// adding long spokes to the same vertices. Longest-first bisection ends
// and keeps the triangles' shapes (M.-C. Rivara, 1984).
@(private = "file")
split_long :: proc(s: ^State) {
	hm := &s.hm
	Long :: struct { a, b: u32, len: f32 }
	for _ in 0 ..< 32 {
		long := make([dynamic]Long, context.temp_allocator)
		for h in 0 ..< i32(len(hm.vert)) {
			if !canonical(hm, h) do continue
			a, b := hm.vert[h], mesh.he_dest(hm, h)
			if l := edge_length(hm, h); l > s.hi && feature_of(s, a, b) != LOCKED do append(&long, Long{a, b, l})
		}
		if len(long) == 0 do break
		slice.sort_by(long[:], proc(x, y: Long) -> bool {
			if x.len != y.len do return x.len > y.len
			if x.a != y.a do return x.a < y.a
			return x.b < y.b
		})
		for e in long {
			h := find_halfedge(hm, e.a, e.b)
			if h < 0 do continue // gone: split from the other side already
			a, b := hm.vert[h], mesh.he_dest(hm, h)
			if edge_length(hm, h) <= s.hi do continue
			k := feature_of(s, a, b)
			if k == LOCKED do continue
			mid := mesh.split_edge(hm, h, 0.5)
			if k != 0 {
				delete_key(&s.feature, key(a, b))
				s.feature[key(a, mid)] = k
				s.feature[key(mid, b)] = k
			}
			s.report.splits += 1
		}
		free_all(context.temp_allocator)
	}
}

// The half-edge from a to b, else the one from b to a; -1 if they share no edge.
@(private = "file")
find_halfedge :: proc(hm: ^mesh.Halfedge_Mesh, a, b: u32) -> i32 {
	for v in ([2]u32{a, b}) {
		start := hm.vert_he[v]
		w := v == a ? b : a
		for h := start; h >= 0; {
			if mesh.he_dest(hm, h) == w do return h
			h = mesh.he_rotate(hm, h)
			if h == start do break
		}
	}
	return -1
}

// ---------------------------------------------------------------------------
// 2. Collapse

// Shortest edge first, over the short edges there are when the pass starts.
@(private = "file")
collapse_short :: proc(s: ^State) {
	hm := &s.hm
	Short :: struct { a, b: u32, len: f32 }
	short := make([dynamic]Short, context.temp_allocator)
	for h in 0 ..< i32(len(hm.vert)) {
		if !canonical(hm, h) do continue
		if l := edge_length(hm, h); l < s.lo do append(&short, Short{hm.vert[h], mesh.he_dest(hm, h), l})
	}
	slice.sort_by(short[:], proc(x, y: Short) -> bool {
		if x.len != y.len do return x.len < y.len
		if x.a != y.a do return x.a < y.a
		return x.b < y.b
	})
	for e in short {
		h := find_halfedge(hm, e.a, e.b)
		if h < 0 do continue
		if edge_length(hm, h) >= s.lo do continue
		a, b := hm.vert[h], mesh.he_dest(hm, h)
		k := feature_of(s, a, b)
		if k == LOCKED do continue
		ca, cb := classify(s, a), classify(s, b)
		pa, pb := hm.positions[a], hm.positions[b]
		// Where the merged vertex may go, best first.
		cand: [3][3]f32
		nc := 0
		switch {
		case ca == .Free && cb == .Free: cand = {(pa + pb) / 2, pa, pb}; nc = 3
		case ca == .Free: cand[0] = pb; nc = 1 // a joins b's feature, b stays
		case cb == .Free: cand[0] = pa; nc = 1
		case k == 0: continue // two features not joined by this edge: keep both
		case ca == .Line && cb == .Line: cand[0], cand[1] = pa, pb; nc = 2 // along the line: keep a point that is on it
		case ca == .Line: cand[0] = pb; nc = 1
		case cb == .Line: cand[0] = pa; nc = 1
		case: continue // two corners
		}
		p: [3]f32
		found := false
		for i in 0 ..< nc do if collapse_ok(s, a, b, cand[i]) { p = cand[i]; found = true; break }
		if !found do continue
		if !mesh.can_collapse(hm, h) do continue
		nb := mesh.vertex_neighbours(hm, b)
		if !mesh.collapse_edge(hm, h, p) do continue
		// b's feature edges become a's.
		delete_key(&s.feature, key(a, b))
		for x in nb {
			if x == a do continue
			kb, had := s.feature[key(b, x)]
			if !had do continue
			delete_key(&s.feature, key(b, x))
			s.feature[key(a, x)] = max(kb, feature_of(s, a, x))
		}
		s.report.collapses += 1
	}
}

// Would moving a and b to p (merged) make an edge longer than the split
// length, or turn a triangle over (or nearly so)?
@(private = "file")
collapse_ok :: proc(s: ^State, a, b: u32, p: [3]f32) -> bool {
	hm := &s.hm
	for v in ([2]u32{a, b}) {
		for x in mesh.vertex_neighbours(hm, v) {
			if x == a || x == b do continue
			if linalg.length(hm.positions[x] - p) > s.hi do return false
		}
		for o in mesh.vertex_fan(hm, v) {
			// The face of o, with v moved to p; faces holding both a and b go away.
			f := mesh.he_face(o)
			q0 := hm.vert[3 * f]; q1 := hm.vert[3 * f + 1]; q2 := hm.vert[3 * f + 2]
			has_a := q0 == a || q1 == a || q2 == a
			has_b := q0 == b || q1 == b || q2 == b
			if has_a && has_b do continue
			x0, x1, x2 := hm.positions[q0], hm.positions[q1], hm.positions[q2]
			n_old := linalg.cross(x1 - x0, x2 - x0)
			if q0 == v do x0 = p
			if q1 == v do x1 = p
			if q2 == v do x2 = p
			n_new := linalg.cross(x1 - x0, x2 - x0)
			ln := linalg.length(n_new)
			if ln < 1e-12 * s.hi * s.hi do return false
			if linalg.dot(n_new, n_old) < 0.5 * ln * linalg.length(n_old) do return false // turns by more than 60°
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// 3. Flip

@(private = "file")
flip_to_valence :: proc(s: ^State) {
	hm := &s.hm
	nv := len(hm.positions)
	// Valences, kept up to date as edges flip.
	val := make([]i32, nv, context.temp_allocator)
	border := make([]bool, nv, context.temp_allocator)
	for v in 0 ..< nv {
		if hm.vert_he[v] < 0 do continue
		val[v] = i32(mesh.valence(hm, u32(v)))
		border[v] = mesh.is_boundary_vertex(hm, u32(v))
	}
	target :: #force_inline proc(border: []bool, v: u32) -> i32 { return border[v] ? 4 : 6 }
	for h := i32(0); h < i32(len(hm.vert)); h += 1 {
		if !canonical(hm, h) do continue
		t := hm.twin[h]
		if t < 0 do continue
		a, b := hm.vert[h], mesh.he_dest(hm, h)
		if feature_of(s, a, b) != 0 do continue
		c, d := hm.vert[mesh.he_prev(h)], hm.vert[mesh.he_prev(t)]
		if val[a] <= 3 || val[b] <= 3 do continue
		dev :: #force_inline proc(x, tgt: i32) -> i32 { return abs(x - tgt) }
		before := dev(val[a], target(border, a)) + dev(val[b], target(border, b)) + dev(val[c], target(border, c)) + dev(val[d], target(border, d))
		after := dev(val[a] - 1, target(border, a)) + dev(val[b] - 1, target(border, b)) + dev(val[c] + 1, target(border, c)) + dev(val[d] + 1, target(border, d))
		if after >= before do continue
		// The two new triangles (c, a, d) and (d, b, c) must face the way the old ones did.
		pa, pb, pc, pd := hm.positions[a], hm.positions[b], hm.positions[c], hm.positions[d]
		n_old := linalg.cross(pb - pa, pc - pa) + linalg.cross(pa - pb, pd - pb)
		n1 := linalg.cross(pa - pc, pd - pc)
		n2 := linalg.cross(pb - pd, pc - pd)
		if linalg.dot(n1, n_old) <= 0 || linalg.dot(n2, n_old) <= 0 do continue
		if linalg.dot(n1, n2) < 0.5 * linalg.length(n1) * linalg.length(n2) do continue // would fold by more than 60°
		if !mesh.flip_edge(hm, h) do continue
		val[a] -= 1; val[b] -= 1; val[c] += 1; val[d] += 1
		s.report.flips += 1
	}
}

// ---------------------------------------------------------------------------
// 4. Relax and project

@(private = "file")
relax :: proc(s: ^State) {
	hm := &s.hm
	nv := len(hm.positions)
	s.class = make([]Vertex_Class, nv, context.temp_allocator)
	s.next_pos = make([][3]f32, nv, context.temp_allocator)
	for v in 0 ..< nv do s.class[v] = classify(s, u32(v))
	par.parallel_for(nv, s, relax_chunk, 512, s.threads)
	copy(hm.positions[:], s.next_pos)
}

@(private = "file")
relax_chunk :: proc(data: rawptr, begin, end, _: int) {
	s := (^State)(data)
	hm := &s.hm
	for v in begin ..< end {
		p := hm.positions[v]
		s.next_pos[v] = p
		switch s.class[v] {
		case .Unused, .Corner:
			continue
		case .Line:
			// A vertex on a feature line slides along it: towards the middle of
			// its two feature neighbours, then onto the closest point of the surface.
			q, n: [3]f32
			count := 0
			for h := hm.vert_he[v]; h >= 0; {
				x := mesh.he_dest(hm, h)
				if feature_of(s, u32(v), x) != 0 { q += hm.positions[x]; count += 1 }
				n += linalg.cross(hm.positions[x] - p, hm.positions[hm.vert[mesh.he_prev(h)]] - p)
				h = mesh.he_rotate(hm, h)
				if h == hm.vert_he[v] do break
			}
			// A border vertex's last neighbour is not the end of a fan half-edge.
			first := hm.vert_he[v]
			if hm.twin[mesh.he_prev(first)] < 0 {
				x := hm.vert[mesh.he_prev(first)]
				if feature_of(s, u32(v), x) != 0 { q += hm.positions[x]; count += 1 }
			}
			if count != 2 do continue
			target := linalg.lerp(p, q / 2, 0.5)
			c := spatial.closest_point(&s.bvh, target, n)
			if c.face >= 0 do s.next_pos[v] = c.point
		case .Free:
			// Area-weighted centre of the faces around v, in v's tangent plane.
			centre, n: [3]f32
			area: f32
			start := hm.vert_he[v]
			for h := start; h >= 0; {
				x, y := hm.positions[mesh.he_dest(hm, h)], hm.positions[hm.vert[mesh.he_prev(h)]]
				fn := linalg.cross(x - p, y - p)
				fa := linalg.length(fn)
				centre += fa * (p + x + y) / 3
				area += fa
				n += fn
				h = mesh.he_rotate(hm, h)
				if h == start do break
			}
			if area <= 0 do continue
			centre /= area
			n = linalg.normalize0(n)
			d := centre - p
			d -= linalg.dot(d, n) * n
			c := spatial.closest_point(&s.bvh, p + d, n)
			if c.face >= 0 do s.next_pos[v] = c.point
		}
	}
}

// ---------------------------------------------------------------------------
// Attributes from the input

@(private = "file")
Resample :: struct {
	s:   ^State,
	m:   mesh.Mesh, // positions only
	out: ^mesh.Mesh,
	uv, nrm, mat: bool,
}

@(private = "file")
resample :: proc(s: ^State, m: mesh.Mesh, allocator := context.allocator) -> (out: mesh.Mesh) {
	context.allocator = allocator
	ref := s.ref
	append(&out.positions, ..m.positions[:])
	append(&out.indices, ..m.indices[:])
	r := Resample{s = s, m = m, out = &out}
	r.uv = len(ref.uvs) == len(ref.indices)
	r.nrm = len(ref.normals) == len(ref.indices)
	r.mat = len(ref.face_material) == mesh.triangle_count(ref)
	if r.uv do resize(&out.uvs, len(m.indices))
	if r.nrm do resize(&out.normals, len(m.indices))
	if r.mat do resize(&out.face_material, mesh.triangle_count(m))
	if r.uv || r.nrm || r.mat do par.parallel_for(mesh.triangle_count(m), &r, resample_chunk, 256, s.threads)
	return
}

@(private = "file")
resample_chunk :: proc(data: rawptr, begin, end, _: int) {
	r := (^Resample)(data)
	ref := r.s.ref
	for f in begin ..< end {
		// The face's centre says which material and which UV chart it is on.
		centre := mesh.face_centre(r.m, f)
		n := linalg.cross(mesh.corner(r.m, f, 1) - mesh.corner(r.m, f, 0), mesh.corner(r.m, f, 2) - mesh.corner(r.m, f, 0))
		home := spatial.closest_point(&r.s.bvh, centre, n)
		if home.face < 0 do home = spatial.closest_point(&r.s.bvh, centre)
		if home.face < 0 do continue
		if r.mat do r.out.face_material[f] = ref.face_material[home.face]
		// Each corner: the closest point of the input on that chart only. A
		// straightened seam can run a little into the next chart; a corner
		// there takes the nearest UV of its own chart, so its triangle never
		// spans the gap between two charts in the texture.
		chart := r.s.chart != nil ? r.s.chart[home.face] : 0
		for k in 0 ..< 3 {
			p := mesh.corner(r.m, f, k)
			c := spatial.closest_point(&r.s.bvh, p, n, max(f32), r.s.chart, chart)
			if c.face < 0 do c = spatial.closest_point(&r.s.bvh, p, {}, max(f32), r.s.chart, chart)
			if c.face < 0 do continue
			i := 3 * c.face
			w := c.bary
			if r.uv do r.out.uvs[3 * f + k] = w[0] * ref.uvs[i] + w[1] * ref.uvs[i + 1] + w[2] * ref.uvs[i + 2]
			if r.nrm do r.out.normals[3 * f + k] = linalg.normalize0(w[0] * ref.normals[i] + w[1] * ref.normals[i + 1] + w[2] * ref.normals[i + 2])
		}
	}
}
