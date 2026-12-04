package remesh

// Quad remeshing: a quad-dominant mesh whose edges follow the shape, of one
// edge length, on the same surface (W. Jakob, M. Tarini, D. Panozzo,
// O. Sorkine-Hornung, "Instant Field-Aligned Meshes", SIGGRAPH Asia 2015).
//
//   1. The input is remeshed isotropically at half the quad size: dense and
//      even, so every vertex is a good sample of the surface.
//   2. A hierarchy of ever coarser vertex graphs: each level merges pairs of
//      neighbouring vertices with similar normals.
//   3. Orientation field: per vertex one direction q in the tangent plane,
//      standing for the cross q, n x q, -q, -(n x q). Smoothed from the
//      coarsest level to the finest: each vertex turns its cross to agree
//      with its neighbours' (each neighbour's cross turned by the multiple
//      of 90 degrees that fits best). Along borders and creases the cross
//      follows the line.
//   4. Position field: per vertex a point o near it, a corner of a square
//      grid of spacing `target` laid along its cross. Smoothed the same way:
//      a vertex moves its grid to agree with its neighbours' (the nearest
//      grid corners of the two, near the middle between them). Along borders
//      and creases a grid line runs through the line.
//   5. Extraction: neighbours whose grid corners are the same become one
//      output vertex; neighbours one grid step apart are joined by an edge.
//      Faces are traced around the vertices (edges sorted by angle). Faces of
//      3 and 4 corners are kept, 5 to 8 are cut into quads (and a triangle),
//      larger ones are left open. Doublets (a vertex with only two faces
//      around it) are dissolved.
//   6. Borders and creases exactly: border vertices move onto the input's
//      border, crease vertices onto its creases, and each corner where
//      lines meet takes the nearest vertex.
//   7. Closing up: loose specks go, the loops extraction left open are
//      filled (mesh.fill_holes; the input's own borders stay open), and a
//      quad whose other diagonal is an edge already becomes two triangles,
//      so the result is the same mesh whichever way a file reader cuts the
//      quads.
//
// The result is triangles in pairs: `face_poly` gives each triangle its
// polygon (as model.Scene.face_poly), so OBJ, FBX and Alembic export write
// quads. UVs, normals and materials are taken from the input (sample.odin).
// Deterministic: every step runs in a fixed order.

@(require) import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem/virtual"
import "core:slice"
import "aftermath:mesh"
import "aftermath:spatial"

Quad_Options :: struct {
	target:       f32, // quad edge length; 0: four times the input's mean edge length
	iterations:   int, // smoothing passes per level, for each field
	crease_angle: f32, // degrees: the field follows creases sharper than this (>= 180: only borders)
	threads:      int, // 0: one per core (only the speed depends on it)
}

DEFAULT_QUAD :: Quad_Options{target = 0, iterations = 10, crease_angle = 60}

Quad_Report :: struct {
	target:           f32,
	dense_vertices:   int, // of the isotropic mesh the fields live on
	levels:           int, // of the hierarchy
	quads, triangles: int, // output faces
	split_polygons:   int, // faces of 5 to 8 corners, cut into quads
	open_faces:       int, // loops of more than 8 corners, left open (borders included)
	paired:           int, // triangle pairs joined into quads
	orient_singular:  int, // dense triangles around which the cross turns (field singularities)
	pos_singular:     int, // dense triangles around which the grid steps do not add up
	merges_refused:   int, // vertices on one grid corner kept apart (too far)
	speck_faces:      int, // triangles in loose pieces of fewer than MIN_PIECE, dropped
	vertices_split:   int, // vertices where holes touched, given one copy per fan before filling
	holes_filled:     int, // holes extraction left, filled with triangles (counted in triangles)
	bent_quads:       int, // quads whose other diagonal was an edge already, written as two triangles
	doublets:         int, // vertices with only two polygons around them, dissolved (the two became one)
}

// Remeshes `m` (manifold: mesh.repair) into quads of edge length
// opts.target. Returns triangles in pairs, with each triangle's polygon in
// `face_poly`; both are allocated with `allocator`.
quad :: proc(m: mesh.Mesh, opts := DEFAULT_QUAD, allocator := context.allocator) -> (out: mesh.Mesh, face_poly: []i32, report: Quad_Report, err: Error) {
	if mesh.triangle_count(m) == 0 do return {}, nil, {}, .Empty
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != .None do return {}, nil, {}, .Out_Of_Memory
	defer virtual.arena_destroy(&arena)
	outer := context.allocator
	scratch := virtual.arena_allocator(&arena)

	// The input as the reference for projecting and for UVs.
	hm_in, herr, _ := mesh.halfedge_from_mesh(mesh.Mesh{positions = m.positions, indices = m.indices}, scratch)
	if herr != .None do return {}, nil, {}, .Not_Manifold
	ref := reference_make(m, &hm_in, scratch)

	target := opts.target
	if target <= 0 do target = 4 * mean_edge(m)
	report.target = target

	// 1. Dense, even samples.
	iso := DEFAULT_OPTIONS
	iso.target = target / 2
	iso.crease_angle = opts.crease_angle
	iso.positions_only = true
	iso.threads = opts.threads
	dense, _, ierr := isotropic(m, iso, scratch)
	if ierr != .None do return {}, nil, report, ierr
	context.allocator = scratch
	context.temp_allocator = scratch

	f := fields_make(dense, opts.crease_angle)
	report.dense_vertices = len(f.levels[0].p)
	report.levels = len(f.levels)
	when REMESH_CHECK do for l, i in f.levels do fmt.eprintfln("level %d: %d vertices, %d links", i, len(l.p), len(l.adj))
	orientations_from_cross_field(&f, dense, opts.iterations)
	positions(&f, target, opts.iterations)
	count_singular(&f.levels[0], dense, target, &report)

	// 5. Extraction.
	g := extract(&f.levels[0], target, &report)
	for &p in g.p {
		c := spatial.closest_point(&ref.bvh, p)
		if c.face >= 0 do p = c.point
	}
	tris, poly := faces_from_graph(&g, &report)
	dissolve_doublets(&tris, &poly, g.p, &report)
	on_border := snap_to_features(&g, tris[:], m, &hm_in, opts.crease_angle, target)
	pos := make([dynamic][3]f32, 0, len(g.p))
	append(&pos, ..g.p)

	// 7. Close up: drop loose specks, fill the holes extraction left, and
	// put the patches' new vertices on the surface.
	res := mesh.Mesh{positions = pos, indices = tris}
	first_new := close_up(&res, &poly, on_border, &report)
	for &p in res.positions[first_new:] {
		c := spatial.closest_point(&ref.bvh, p)
		if c.face >= 0 do p = c.point
	}
	out = transfer(&ref, res, opts.threads, outer, poly[:])
	face_poly = slice.clone(poly[:], outer)
	return
}

@(private = "file")
mean_edge :: proc(m: mesh.Mesh) -> f32 {
	sum: f64
	for t in 0 ..< mesh.triangle_count(m) do for k in 0 ..< 3 do sum += f64(linalg.length(mesh.corner(m, t, (k + 1) % 3) - mesh.corner(m, t, k)))
	return f32(sum / f64(max(len(m.indices), 1)))
}

// ---------------------------------------------------------------------------
// 2. The hierarchy

@(private = "file")
Level :: struct {
	p, n:     [][3]f32,
	area:     []f32,
	adj_ptr:  []i32, // neighbours of v: adj[adj_ptr[v]:adj_ptr[v + 1]]
	adj:      []i32,
	up:       []i32,    // per vertex: its vertex on the next coarser level (nil on the coarsest)
	down:     [][2]i32, // per vertex: its vertices on the next finer level (-1: none; nil on the finest)
	line:     [][3]f32, // per vertex: the direction of the border or crease it is on (0: none)
	pin:      []bool,   // per vertex: a corner of borders or creases (finest level only; nil elsewhere)
	q, o:     [][3]f32, // orientation and position fields
}

@(private = "file")
Fields :: struct {
	levels: [dynamic]Level, // [0]: the finest
}

@(private = "file")
fields_make :: proc(m: mesh.Mesh, crease_angle: f32) -> (f: Fields) {
	nv := len(m.positions)
	l0: Level
	l0.p = m.positions[:]
	l0.n = make([][3]f32, nv)
	l0.area = make([]f32, nv)
	for t in 0 ..< mesh.triangle_count(m) {
		a, b, c := mesh.corner(m, t, 0), mesh.corner(m, t, 1), mesh.corner(m, t, 2)
		cr := linalg.cross(b - a, c - a)
		for k in 0 ..< 3 {
			v := m.indices[3 * t + k]
			l0.n[v] += cr
			l0.area[v] += linalg.length(cr) / 6
		}
	}
	for &n in l0.n do n = linalg.normalize0(n)

	// Neighbours, and border and crease lines.
	hm, _, _ := mesh.halfedge_from_mesh(m)
	l0.adj_ptr = make([]i32, nv + 1)
	adj := make([dynamic]i32)
	l0.line = make([][3]f32, nv)
	l0.pin = make([]bool, nv)
	cos_crease := math.cos(math.to_radians(clamp(crease_angle, 0, 180)))
	for v in 0 ..< nv {
		l0.adj_ptr[v] = i32(len(adj))
		if hm.vert_he[v] < 0 do continue
		ends: [2][3]f32
		count := 0
		nb := mesh.vertex_neighbours(&hm, u32(v))
		for x in nb {
			append(&adj, i32(x))
			// Is (v, x) a border or a sharp crease?
			h := edge_from(&hm, u32(v), x)
			on_line := false
			if h >= 0 {
				t := hm.twin[h]
				if t < 0 do on_line = true
				else if crease_angle < 180 && linalg.dot(mesh.face_normal(m, int(mesh.he_face(h))), mesh.face_normal(m, int(mesh.he_face(t)))) < cos_crease do on_line = true
			}
			if on_line {
				if count < 2 do ends[count] = m.positions[x]
				count += 1
			}
		}
		// A vertex inside one line (two line edges, nearly straight on) follows
		// it. Where a line turns sharply or lines meet, the vertex is a corner:
		// a grid corner sits on it. The end of a line is left free.
		p := m.positions[v]
		straight := count == 2 && linalg.dot(linalg.normalize0(ends[0] - p), linalg.normalize0(ends[1] - p)) < -0.7
		if straight {
			d := ends[1] - ends[0]
			d -= l0.n[v] * linalg.dot(l0.n[v], d)
			l0.line[v] = linalg.normalize0(d)
		} else if count >= 2 {
			l0.pin[v] = true
		}
	}
	l0.adj_ptr[nv] = i32(len(adj))
	l0.adj = adj[:]
	append(&f.levels, l0)

	for len(f.levels) < 40 {
		fine := &f.levels[len(f.levels) - 1]
		coarse, merged := coarsen(fine)
		if merged == 0 || len(coarse.p) <= 1 { if merged > 0 do append(&f.levels, coarse); break }
		append(&f.levels, coarse)
	}
	return
}

// The half-edge from a to b or from b to a; -1 if none.
@(private = "file")
edge_from :: proc(hm: ^mesh.Halfedge_Mesh, a, b: u32) -> i32 {
	for v in ([2]u32{a, b}) {
		w := v == a ? b : a
		start := hm.vert_he[v]
		for h := start; h >= 0; {
			if mesh.he_dest(hm, h) == w do return h
			h = mesh.he_rotate(hm, h)
			if h == start do break
		}
	}
	return -1
}

// Merges pairs of neighbours, best pairs first: normals that agree, and a
// small vertex with a large one (so small leftovers are taken up instead of
// stalling the hierarchy). Every vertex is in at most one pair.
@(private = "file")
coarsen :: proc(fine: ^Level) -> (c: Level, merged: int) {
	nv := len(fine.p)
	Pair :: struct { a, b: i32, score: f32 }
	pairs := make([dynamic]Pair)
	for v in 0 ..< nv do for k in fine.adj_ptr[v] ..< fine.adj_ptr[v + 1] {
		w := fine.adj[k]
		if w <= i32(v) do continue
		ra, rb := fine.area[v], fine.area[w]
		score := linalg.dot(fine.n[v], fine.n[w]) * max(ra, rb) / max(min(ra, rb), 1e-30)
		append(&pairs, Pair{i32(v), w, score})
	}
	slice.sort_by(pairs[:], proc(x, y: Pair) -> bool {
		if x.score != y.score do return x.score > y.score
		if x.a != y.a do return x.a < y.a
		return x.b < y.b
	})
	fine.up = make([]i32, nv)
	for &u in fine.up do u = -1
	down := make([dynamic][2]i32)
	for pr in pairs {
		if fine.up[pr.a] >= 0 || fine.up[pr.b] >= 0 do continue
		fine.up[pr.a] = i32(len(down)); fine.up[pr.b] = i32(len(down))
		append(&down, [2]i32{pr.a, pr.b})
		merged += 1
	}
	for v in 0 ..< nv do if fine.up[v] < 0 {
		fine.up[v] = i32(len(down))
		append(&down, [2]i32{i32(v), -1})
	}
	nc := len(down)
	c.down = down[:]
	c.p = make([][3]f32, nc)
	c.n = make([][3]f32, nc)
	c.area = make([]f32, nc)
	c.line = make([][3]f32, nc)
	for d, i in c.down {
		for k in d do if k >= 0 {
			c.p[i] += fine.area[k] * fine.p[k]
			c.n[i] += fine.area[k] * fine.n[k]
			c.area[i] += fine.area[k]
			if c.line[i] == {} do c.line[i] = fine.line[k]
		}
		c.p[i] /= max(c.area[i], 1e-30)
		c.n[i] = linalg.normalize0(c.n[i])
		if c.line[i] != {} do c.line[i] = linalg.normalize0(c.line[i] - c.n[i] * linalg.dot(c.n[i], c.line[i]))
	}
	// Neighbours: the coarse vertices of the fine neighbours.
	c.adj_ptr = make([]i32, nc + 1)
	adj := make([dynamic]i32)
	row := make([dynamic]i32, context.temp_allocator)
	for i in 0 ..< nc {
		c.adj_ptr[i] = i32(len(adj))
		clear(&row)
		for k in c.down[i] do if k >= 0 {
			for j in fine.adj_ptr[k] ..< fine.adj_ptr[k + 1] {
				u := fine.up[fine.adj[j]]
				if u != i32(i) do append(&row, u)
			}
		}
		slice.sort(row[:])
		for u, j in row do if j == 0 || row[j - 1] != u do append(&adj, u)
	}
	c.adj_ptr[nc] = i32(len(adj))
	c.adj = adj[:]
	return
}

// ---------------------------------------------------------------------------
// 3. Orientation field

// Of the two crosses (q0 on normal n0, q1 on n1), the pair of arms that
// agree best: an arm of the first and the matching arm of the second.
@(private = "file")
compat_orientation :: #force_inline proc(q0, n0, q1, n1: [3]f32) -> (a, b: [3]f32) {
	A := [2][3]f32{q0, linalg.cross(n0, q0)}
	B := [2][3]f32{q1, linalg.cross(n1, q1)}
	best: f32 = -1
	for i in 0 ..< 2 do for j in 0 ..< 2 {
		d := linalg.dot(A[i], B[j])
		if abs(d) > best { best = abs(d); a = A[i]; b = d < 0 ? -B[j] : B[j] }
	}
	return
}

@(private = "file")
any_tangent :: proc(n: [3]f32) -> [3]f32 {
	axis := abs(n.x) < abs(n.y) ? (abs(n.x) < abs(n.z) ? [3]f32{1, 0, 0} : [3]f32{0, 0, 1}) : (abs(n.y) < abs(n.z) ? [3]f32{0, 1, 0} : [3]f32{0, 0, 1})
	return linalg.normalize0(linalg.cross(n, axis))
}

@(private = "file")
orientations :: proc(f: ^Fields, iterations: int) {
	for li := len(f.levels) - 1; li >= 0; li -= 1 {
		l := &f.levels[li]
		nv := len(l.p)
		l.q = make([][3]f32, nv)
		if li == len(f.levels) - 1 {
			for v in 0 ..< nv do l.q[v] = l.line[v] != {} ? l.line[v] : any_tangent(l.n[v])
		} else {
			// From the coarser level: the parent's direction in this tangent plane.
			up := &f.levels[li + 1]
			for v in 0 ..< nv {
				q := up.q[l.up[v]]
				q -= l.n[v] * linalg.dot(l.n[v], q)
				l.q[v] = linalg.length(q) > 1e-6 ? linalg.normalize(q) : any_tangent(l.n[v])
			}
		}
		for _ in 0 ..< iterations do for v in 0 ..< nv {
			if l.line[v] != {} { l.q[v] = l.line[v]; continue }
			n := l.n[v]
			sum := l.q[v]
			wsum: f32 = 0
			for k in l.adj_ptr[v] ..< l.adj_ptr[v + 1] {
				w := l.adj[k]
				a, b := compat_orientation(sum, n, l.q[w], l.n[w])
				sum = a * wsum + b
				sum -= n * linalg.dot(n, sum)
				wsum += 1
				sum = linalg.normalize0(sum)
			}
			if wsum > 0 && sum != {} do l.q[v] = sum
		}
	}
}

// ---------------------------------------------------------------------------
// 4. Position field

// The point closest to p0 and p1 that lies on both tangent planes (nearly:
// a small term keeps it defined when the planes are parallel).
@(private = "file")
middle_point :: #force_inline proc(p0, n0, p1, n1: [3]f32) -> [3]f32 {
	n0p0, n0p1 := linalg.dot(n0, p0), linalg.dot(n0, p1)
	n1p0, n1p1 := linalg.dot(n1, p0), linalg.dot(n1, p1)
	n0n1 := linalg.dot(n0, n1)
	denom := 1 / (1 - n0n1 * n0n1 + 1e-4)
	l0 := 2 * (n0p1 - n0p0 - n0n1 * (n1p0 - n1p1)) * denom
	l1 := 2 * (n1p0 - n1p1 - n0n1 * (n0p1 - n0p0)) * denom
	return 0.5 * (p0 + p1) - 0.25 * (n0 * l0 + n1 * l1)
}

// The grid corner (origin o, axes q and t, spacing s) at or below p.
@(private = "file")
grid_floor :: #force_inline proc(o, q, t, p: [3]f32, s: f32) -> [3]f32 {
	d := p - o
	return o + q * math.floor(linalg.dot(q, d) / s) * s + t * math.floor(linalg.dot(t, d) / s) * s
}

// The grid corner nearest p.
@(private = "file")
grid_round :: #force_inline proc(o, q, t, p: [3]f32, s: f32) -> [3]f32 {
	d := p - o
	return o + q * math.round(linalg.dot(q, d) / s) * s + t * math.round(linalg.dot(t, d) / s) * s
}

// The grid corners of two vertices (grids o0 on q0, n0 and o1 on q1, n1)
// that are nearest each other, near the middle between the vertices.
@(private = "file")
compat_position :: #force_inline proc(p0, n0, q0, o0, p1, n1, q1, o1: [3]f32, s: f32) -> (a, b: [3]f32) {
	t0, t1 := linalg.cross(n0, q0), linalg.cross(n1, q1)
	mid := middle_point(p0, n0, p1, n1)
	a0 := grid_floor(o0, q0, t0, mid, s)
	b0 := grid_floor(o1, q1, t1, mid, s)
	best := max(f32)
	for i in 0 ..< 4 {
		ai := a0 + (q0 * f32(i & 1) + t0 * f32(i >> 1)) * s
		for j in 0 ..< 4 {
			bj := b0 + (q1 * f32(j & 1) + t1 * f32(j >> 1)) * s
			if d := linalg.length2(ai - bj); d < best { best = d; a = ai; b = bj }
		}
	}
	return
}

@(private = "file")
positions :: proc(f: ^Fields, s: f32, iterations: int) {
	for li := len(f.levels) - 1; li >= 0; li -= 1 {
		l := &f.levels[li]
		nv := len(l.p)
		l.o = make([][3]f32, nv)
		if li == len(f.levels) - 1 {
			copy(l.o, l.p)
		} else {
			up := &f.levels[li + 1]
			for v in 0 ..< nv {
				o := up.o[l.up[v]]
				l.o[v] = o - l.n[v] * linalg.dot(l.n[v], o - l.p[v])
			}
		}
		for _ in 0 ..< iterations do for v in 0 ..< nv {
			n, p, q := l.n[v], l.p[v], l.q[v]
			t := linalg.cross(n, q)
			sum := l.o[v]
			wsum: f32 = 0
			for k in l.adj_ptr[v] ..< l.adj_ptr[v + 1] {
				w := l.adj[k]
				a, b := compat_position(p, n, q, sum, l.p[w], l.n[w], l.q[w], l.o[w], s)
				sum = (a * wsum + b) / (wsum + 1)
				wsum += 1
				sum -= n * linalg.dot(n, sum - p)
			}
			if wsum > 0 do l.o[v] = grid_round(sum, q, t, p, s)
			// On a border or crease: a grid line runs through the vertex.
			if l.line[v] != {} {
				perp := linalg.cross(n, l.line[v])
				l.o[v] -= perp * linalg.dot(perp, l.o[v] - p)
			}
			// On a corner: a grid corner.
			if l.pin != nil && l.pin[v] do l.o[v] = p
		}
	}
}

// ---------------------------------------------------------------------------
// 5. Extraction

@(private = "file")
Graph :: struct {
	p, n:    [][3]f32,
	q:       [][3]f32,
	nb_ptr:  []i32,
	nb:      []i32, // sorted by angle around the vertex
	rank:    []u8,  // 2: placed on a border or crease corner, 1: on a border or crease line, 0: free
}

// The grid step from vertex i's corner to vertex j's corner, in i's grid
// (j's cross turned to match i's).
@(private = "file")
grid_step :: proc(l: ^Level, i, j: int, s: f32) -> [2]i32 {
	ni, qi, oi := l.n[i], l.q[i], l.o[i]
	ti := linalg.cross(ni, qi)
	nj, oj := l.n[j], l.o[j]
	// j's arm closest to qi, and the arm a quarter turn on.
	cands := [4][3]f32{l.q[j], linalg.cross(nj, l.q[j]), -l.q[j], -linalg.cross(nj, l.q[j])}
	qj := cands[0]
	best: f32 = -2
	for c in cands do if d := linalg.dot(c, qi); d > best { best = d; qj = c }
	a, b := compat_position(l.p[i], ni, qi, oi, l.p[j], nj, qj, oj, s)
	tj := linalg.cross(nj, qj)
	ia := [2]i32{i32(math.round(linalg.dot(qi, a - oi) / s)), i32(math.round(linalg.dot(ti, a - oi) / s))}
	jb := [2]i32{i32(math.round(linalg.dot(qj, b - oj) / s)), i32(math.round(linalg.dot(tj, b - oj) / s))}
	return ia - jb
}

@(private = "file")
extract :: proc(l: ^Level, s: f32, report: ^Quad_Report) -> (g: Graph) {
	nv := len(l.p)
	Link :: struct { a, b: i32, dist: f32 }
	same := make([dynamic]Link)
	step := make([dynamic]Link)
	for v in 0 ..< nv do for k in l.adj_ptr[v] ..< l.adj_ptr[v + 1] {
		w := int(l.adj[k])
		if w <= v do continue
		d := grid_step(l, v, w, s)
		dist := linalg.length(l.o[v] - l.o[w])
		if d == {} do append(&same, Link{i32(v), i32(w), dist})
		else if abs(d.x) + abs(d.y) == 1 do append(&step, Link{i32(v), i32(w), dist})
	}
	// Vertices on the same grid corner become one, nearest first, as long as
	// the merged corners stay close together.
	slice.sort_by(same[:], proc(x, y: Link) -> bool {
		if x.dist != y.dist do return x.dist < y.dist
		if x.a != y.a do return x.a < y.a
		return x.b < y.b
	})
	parent := make([]i32, nv)
	for &p, i in parent do p = i32(i)
	sum := make([][3]f32, nv)
	count := make([]i32, nv)
	for v in 0 ..< nv { sum[v] = l.o[v]; count[v] = 1 }
	for e in same {
		ra, rb := uf_root(parent, e.a), uf_root(parent, e.b)
		if ra == rb do continue
		ca, cb := sum[ra] / f32(count[ra]), sum[rb] / f32(count[rb])
		if linalg.length(ca - cb) > 0.5 * s { report.merges_refused += 1; continue }
		lo, hi := min(ra, rb), max(ra, rb)
		parent[hi] = lo
		sum[lo] += sum[hi]; count[lo] += count[hi]
	}
	// Output vertices, numbered by their lowest input vertex.
	index := make([]i32, nv)
	np := 0
	for v in 0 ..< nv {
		r := uf_root(parent, i32(v))
		if r == i32(v) { index[v] = i32(np); np += 1 }
	}
	g.p = make([][3]f32, np)
	g.n = make([][3]f32, np)
	g.q = make([][3]f32, np)
	g.rank = make([]u8, np)
	// Where an output vertex is: the mean of its members' grid corners; of
	// only the corners pinned to border or crease corners if it has any,
	// else of only those on a border or crease line, so it lies on them.
	rank :: proc(l: ^Level, v: int) -> int { return l.pin[v] ? 2 : (l.line[v] != {} ? 1 : 0) }
	best_rank := make([]int, np)
	pos_count := make([]f32, np)
	for v in 0 ..< nv {
		r := uf_root(parent, i32(v))
		i := index[r]
		if r == i32(v) do g.q[i] = l.q[v]
		g.n[i] += l.n[v]
		k := rank(l, v)
		if k > best_rank[i] || pos_count[i] == 0 { best_rank[i] = k; g.p[i] = {}; pos_count[i] = 0 }
		if k == best_rank[i] { g.p[i] += l.o[v]; pos_count[i] += 1 }
	}
	for i in 0 ..< np {
		g.p[i] /= pos_count[i]
		g.rank[i] = u8(best_rank[i])
		g.n[i] = linalg.normalize0(g.n[i])
		g.q[i] = linalg.normalize0(g.q[i] - g.n[i] * linalg.dot(g.n[i], g.q[i]))
	}
	// Edges between output vertices, both ways, without repeats.
	Pair :: struct { a, b: i32 }
	pairs := make([dynamic]Pair)
	for e in step {
		a, b := index[uf_root(parent, e.a)], index[uf_root(parent, e.b)]
		if a == b do continue
		append(&pairs, Pair{a, b}, Pair{b, a})
	}
	slice.sort_by(pairs[:], proc(x, y: Pair) -> bool { return x.a < y.a || (x.a == y.a && x.b < y.b) })
	g.nb_ptr = make([]i32, np + 1)
	nb := make([dynamic]i32)
	k := 0
	for i in 0 ..< np {
		g.nb_ptr[i] = i32(len(nb))
		for k < len(pairs) && pairs[k].a == i32(i) {
			if len(nb) == int(g.nb_ptr[i]) || nb[len(nb) - 1] != pairs[k].b do append(&nb, pairs[k].b)
			k += 1
		}
	}
	g.nb_ptr[np] = i32(len(nb))
	g.nb = nb[:]
	sort_by_angle(&g)
	remove_close_edges(&g)
	return
}

@(private = "file")
angle_of :: #force_inline proc(g: ^Graph, v, w: i32) -> f32 {
	d := g.p[w] - g.p[v]
	t := linalg.cross(g.n[v], g.q[v])
	return math.atan2(linalg.dot(t, d), linalg.dot(g.q[v], d))
}

// Each vertex's neighbours counter-clockwise around its normal.
@(private = "file")
sort_by_angle :: proc(g: ^Graph) {
	for v in 0 ..< i32(len(g.p)) {
		row := g.nb[g.nb_ptr[v]:g.nb_ptr[v + 1]]
		Ang :: struct { w: i32, a: f32 }
		tmp := make([]Ang, len(row), context.temp_allocator)
		for w, i in row do tmp[i] = {w, angle_of(g, v, w)}
		slice.sort_by(tmp, proc(x, y: Ang) -> bool { return x.a < y.a || (x.a == y.a && x.w < y.w) })
		for t, i in tmp do row[i] = t.w
	}
}

// Two edges of a vertex in nearly the same direction cross the face
// between them: the longer one goes.
@(private = "file")
remove_close_edges :: proc(g: ^Graph) {
	MIN_ANGLE :: 0.35 // radians, 20 degrees
	drop := make(map[[2]i32]bool, 64)
	for v in 0 ..< i32(len(g.p)) {
		row := g.nb[g.nb_ptr[v]:g.nb_ptr[v + 1]]
		if len(row) < 2 do continue
		for i in 0 ..< len(row) {
			a, b := row[i], row[(i + 1) % len(row)]
			da := angle_of(g, v, a)
			db := angle_of(g, v, b)
			diff := db - da
			if diff < 0 do diff += 2 * math.PI
			if diff >= MIN_ANGLE do continue
			far := linalg.length(g.p[a] - g.p[v]) > linalg.length(g.p[b] - g.p[v]) ? a : b
			drop[{min(v, far), max(v, far)}] = true
		}
	}
	if len(drop) == 0 do return
	nb := make([dynamic]i32)
	ptr := make([]i32, len(g.p) + 1)
	for v in 0 ..< i32(len(g.p)) {
		ptr[v] = i32(len(nb))
		for w in g.nb[g.nb_ptr[v]:g.nb_ptr[v + 1]] do if !(([2]i32{min(v, w), max(v, w)}) in drop) do append(&nb, w)
	}
	ptr[len(g.p)] = i32(len(nb))
	g.nb, g.nb_ptr = nb[:], ptr
}

// Faces: each directed edge (v, w) lies on the face to its left; the face
// goes on from w along the edge just clockwise of (w, v).
@(private = "file")
faces_from_graph :: proc(g: ^Graph, report: ^Quad_Report) -> (tris: [dynamic]u32, poly: [dynamic]i32) {
	MAX_CORNERS :: 8
	used := make([]bool, len(g.nb))
	e := Emitter{g = g, report = report, edges = make(map[[2]i32]bool, len(g.nb))}
	for v in 0 ..< i32(len(g.p)) do for w in g.nb[g.nb_ptr[v]:g.nb_ptr[v + 1]] do add_edge(&e, v, w)
	face := make([dynamic]i32, context.temp_allocator)
	for v in 0 ..< i32(len(g.p)) do for k in g.nb_ptr[v] ..< g.nb_ptr[v + 1] {
		if used[k] do continue
		clear(&face)
		used[k] = true
		append(&face, v)
		prev, cur := v, g.nb[k]
		closed := false
		for len(face) <= MAX_CORNERS {
			if cur == v { closed = true; break }
			append(&face, cur)
			row := g.nb[g.nb_ptr[cur]:g.nb_ptr[cur + 1]]
			at := -1
			for x, i in row do if x == prev { at = i; break }
			if at < 0 do break
			nk := g.nb_ptr[cur] + i32((at - 1 + len(row)) % len(row))
			if used[nk] do break
			used[nk] = true
			prev, cur = cur, g.nb[nk]
		}
		if !closed || len(face) < 3 { report.open_faces += 1; continue }
		// Corners must differ.
		dup := false
		for a, i in face do for b in face[i + 1:] do if a == b do dup = true
		if dup { report.open_faces += 1; continue }
		// A loop running clockwise around the surface normal is the outside
		// of a border (a hole), not a face.
		area, nsum: [3]f32
		for a, i in face {
			area += linalg.cross(g.p[a], g.p[face[(i + 1) % len(face)]])
			nsum += g.n[a]
		}
		if linalg.dot(area, nsum) <= 0 { report.open_faces += 1; continue }
		if len(face) > 4 do report.split_polygons += 1
		if !emit_polygon(&e, face[:]) do report.open_faces += 1
	}
	pair_triangles(&e)
	return e.tris, e.poly
}

// Writes faces as triangles. `edges` holds every edge so far (the graph's
// and the cuts made inside faces), so a cut never runs along an edge that
// is already there: that would put three faces on one edge.
@(private = "file")
Emitter :: struct {
	g:      ^Graph,
	tris:   [dynamic]u32,
	poly:   [dynamic]i32,
	npoly:  i32,
	edges:  map[[2]i32]bool,
	report: ^Quad_Report,
}

@(private = "file")
has_edge :: #force_inline proc(e: ^Emitter, a, b: i32) -> bool { return ([2]i32{min(a, b), max(a, b)}) in e.edges }

@(private = "file")
add_edge :: #force_inline proc(e: ^Emitter, a, b: i32) { e.edges[{min(a, b), max(a, b)}] = true }

// A face of 3 or 4 corners as it is; 5 to 8 corners cut into quads (and a
// triangle if the count is odd), each cut from a corner where it makes no
// edge twice. Returns false (and writes nothing) if no such cuts exist.
@(private = "file")
emit_polygon :: proc(e: ^Emitter, face: []i32) -> bool {
	n := len(face)
	if n == 3 {
		append(&e.tris, u32(face[0]), u32(face[1]), u32(face[2]))
		append(&e.poly, e.npoly)
		e.npoly += 1
		e.report.triangles += 1
		return true
	}
	if n == 4 do return emit_quad(e, {face[0], face[1], face[2], face[3]})
	// Cut off the quad (r, r+1, r+2, r+3) for the first start r whose cut
	// (r, r+3) is new, then the rest.
	for r in 0 ..< n {
		a, d := face[r], face[(r + 3) % n]
		if has_edge(e, a, d) do continue
		q := [4]i32{a, face[(r + 1) % n], face[(r + 2) % n], d}
		if !quad_fits(e, q) do continue
		rest := make([]i32, n - 2, context.temp_allocator)
		rest[0] = a
		for i in 0 ..< n - 3 do rest[i + 1] = face[(r + 3 + i) % n]
		add_edge(e, a, d)
		emit_quad(e, q)
		if emit_polygon(e, rest) do return true
		// The rest did not fit: undo is not possible, so leave it open.
		e.report.open_faces += 1
		return true
	}
	return false
}

// Can quad c be written: one of its diagonals is no edge yet?
@(private = "file")
quad_fits :: proc(e: ^Emitter, c: [4]i32) -> bool {
	return !has_edge(e, c[0], c[2]) || !has_edge(e, c[1], c[3])
}

// A quad as two triangles, cut along its shorter diagonal, or the other one
// if the shorter is an edge already.
@(private = "file")
emit_quad :: proc(e: ^Emitter, c: [4]i32) -> bool {
	g := e.g
	use02 := linalg.length(g.p[c[0]] - g.p[c[2]]) <= linalg.length(g.p[c[1]] - g.p[c[3]])
	if use02 && has_edge(e, c[0], c[2]) do use02 = false
	else if !use02 && has_edge(e, c[1], c[3]) do use02 = true
	if use02 && has_edge(e, c[0], c[2]) do return false
	// The other diagonal already an edge (a badly bent quad): two triangles,
	// since a file keeps no diagonal and a reader cutting the quad the other
	// way would put three faces on that edge.
	two := use02 ? has_edge(e, c[1], c[3]) : has_edge(e, c[0], c[2])
	if use02 {
		append(&e.tris, u32(c[0]), u32(c[1]), u32(c[2]), u32(c[0]), u32(c[2]), u32(c[3]))
		add_edge(e, c[0], c[2])
	} else {
		append(&e.tris, u32(c[0]), u32(c[1]), u32(c[3]), u32(c[1]), u32(c[2]), u32(c[3]))
		add_edge(e, c[1], c[3])
	}
	if two {
		append(&e.poly, e.npoly, e.npoly + 1)
		e.npoly += 2
		e.report.triangles += 2
		e.report.bent_quads += 1
		return true
	}
	append(&e.poly, e.npoly, e.npoly)
	e.npoly += 1
	e.report.quads += 1
	return true
}

// The outline of the polygon of triangles t ..< t + n (n = 1 or 2: a
// triangle or a quad), in winding order.
@(private)
polygon_corners :: proc(tris: []u32, t, n: int) -> (c: [4]u32, count: int) {
	if n == 1 do return {tris[3 * t], tris[3 * t + 1], tris[3 * t + 2], 0}, 3
	a := tris[3 * t:][:3]
	b := tris[3 * t + 3:][:3]
	// x: the corner of a not in b; y: the corner of b not in a.
	k := 0
	for i in 0 ..< 3 do if a[i] != b[0] && a[i] != b[1] && a[i] != b[2] do k = i
	y: u32
	for v in b do if v != a[0] && v != a[1] && v != a[2] do y = v
	return {a[k], a[(k + 1) % 3], y, a[(k + 2) % 3]}, 4
}

// A doublet: a vertex inside the surface with only two quads around it,
// sharing both its edges. A reader cutting both quads from that vertex's
// neighbour makes one triangle twice, and artists don't want them either:
// the vertex goes and the two quads become one (a quad and a triangle
// become a triangle). Repeated while there are any.
@(private = "file")
dissolve_doublets :: proc(tris: ^[dynamic]u32, poly: ^[dynamic]i32, p: [][3]f32, report: ^Quad_Report) {
	for _ in 0 ..< 4 {
		nt := len(tris) / 3
		// Polygons as runs: start triangle and size.
		Poly :: struct { t, n: int, c: [4]u32, count: int, gone: bool }
		polys := make([dynamic]Poly, context.temp_allocator)
		for t := 0; t < nt; {
			n := 1
			for t + n < nt && poly[t + n] == poly[t] do n += 1
			pg := Poly{t = t, n = n}
			if n <= 2 do pg.c, pg.count = polygon_corners(tris[:], t, n)
			append(&polys, pg)
			t += n
		}
		// Per vertex: its polygons (up to 3 counted) and whether its edges all have two triangles.
		around := make([][2]i32, len(p), context.temp_allocator)
		count := make([]i32, len(p), context.temp_allocator)
		for pg, i in polys do for t in pg.t ..< pg.t + pg.n do for k in 0 ..< 3 {
			v := tris[3 * t + k]
			if count[v] > 0 && around[v][min(count[v], 2) - 1] == i32(i) do continue
			if count[v] < 2 do around[v][count[v]] = i32(i)
			count[v] += 1
		}
		uses := make(map[[2]u32]i32, len(tris), context.temp_allocator)
		for c in 0 ..< len(tris) {
			a, b := tris[c], tris[c - c % 3 + (c + 1) % 3]
			uses[{min(a, b), max(a, b)}] += 1
		}
		edge_ok :: proc(uses: map[[2]u32]i32, a, b: u32) -> bool { return uses[{min(a, b), max(a, b)}] == 2 }
		has :: proc(uses: map[[2]u32]i32, a, b: u32) -> bool { return ([2]u32{min(a, b), max(a, b)}) in uses }
		merged := make(map[i32][4]u32, 16, context.temp_allocator) // first polygon -> new outline (3 or 4 corners; [3] = max(u32) for a triangle)
		found := 0
		for v in 0 ..< u32(len(p)) {
			if count[v] != 2 do continue
			i, j := around[v][0], around[v][1]
			A, B := &polys[i], &polys[j]
			if A.gone || B.gone || A.count == 0 || B.count == 0 || A.count + B.count < 7 do continue
			// v's neighbours in A: prev and next along A's outline; in B the same pair the other way.
			ka, kb := -1, -1
			for k in 0 ..< A.count do if A.c[k] == v do ka = k
			for k in 0 ..< B.count do if B.c[k] == v do kb = k
			if ka < 0 || kb < 0 do continue
			an, ap := A.c[(ka + 1) % A.count], A.c[(ka + A.count - 1) % A.count]
			bn, bp := B.c[(kb + 1) % B.count], B.c[(kb + B.count - 1) % B.count]
			if an != bp || ap != bn || !edge_ok(uses, v, an) || !edge_ok(uses, v, ap) do continue
			// A's corners from an round to ap, then B's corners after an (= bp)... before ap (= bn).
			out: [4]u32
			n := 0
			for k in 1 ..< A.count { out[n] = A.c[(ka + k) % A.count]; n += 1 }
			for k in 2 ..< B.count - 1 { out[n] = B.c[(kb + k) % B.count]; n += 1 }
			if n == 4 && has(uses, out[0], out[2]) && has(uses, out[1], out[3]) do continue
			if n == 3 do out[3] = max(u32)
			A.gone, B.gone = true, true
			merged[i32(i)] = out
			found += 1
		}
		if found == 0 do return
		report.doublets += found
		report.quads -= found // two polygons became one, and a quad went either way
		new_tris := make([dynamic]u32, 0, len(tris))
		new_poly := make([dynamic]i32, 0, nt)
		id: i32 = 0
		for pg, i in polys {
			if out, ok := merged[i32(i)]; ok {
				if out[3] == max(u32) {
					append(&new_tris, out[0], out[1], out[2])
					append(&new_poly, id)
				} else {
					d02 := linalg.length(p[out[0]] - p[out[2]]) <= linalg.length(p[out[1]] - p[out[3]])
					if d02 && has(uses, out[0], out[2]) do d02 = false
					else if !d02 && has(uses, out[1], out[3]) do d02 = true
					if d02 do append(&new_tris, out[0], out[1], out[2], out[0], out[2], out[3])
					else do append(&new_tris, out[0], out[1], out[3], out[1], out[2], out[3])
					append(&new_poly, id, id)
				}
				id += 1
				continue
			}
			if pg.gone do continue
			for t in pg.t ..< pg.t + pg.n {
				append(&new_tris, tris[3 * t], tris[3 * t + 1], tris[3 * t + 2])
				append(&new_poly, id)
			}
			id += 1
		}
		tris^, poly^ = new_tris, new_poly
	}
}

// ---------------------------------------------------------------------------
// 6. Borders and creases, exactly

// Returns per output vertex: it lies on the input's border (snapped onto it).
//
// The fields put border and crease vertices near their lines, not on them,
// and a border corner can fall between two grid corners. So: an output
// vertex on the output's border moves onto the nearest border of the input,
// one placed on a crease onto the nearest crease (both only if within half
// a quad), and each corner of the input's borders and creases takes the
// nearest of those vertices (within three quarters of a quad, nearest pairs
// first, one vertex per corner).
@(private = "file")
snap_to_features :: proc(g: ^Graph, tris: []u32, m: mesh.Mesh, hm: ^mesh.Halfedge_Mesh, crease_angle, s: f32) -> (on_input_border: []bool) {
	cos_crease := math.cos(math.to_radians(clamp(crease_angle, 0, 180)))
	Seg :: struct { a, b: [3]f32, border: bool }
	segs := make([dynamic]Seg)
	nv := len(m.positions)
	ends := make([][2][3]f32, nv)
	count := make([]i32, nv)
	count_border := make([]i32, nv)
	for h in 0 ..< i32(len(hm.vert)) {
		t := hm.twin[h]
		if t >= 0 && t < h do continue
		border := t < 0
		if !border && (crease_angle >= 180 || linalg.dot(mesh.face_normal(m, int(mesh.he_face(h))), mesh.face_normal(m, int(mesh.he_face(t)))) >= cos_crease) do continue
		a, b := hm.vert[h], hm.vert[mesh.he_next(h)]
		append(&segs, Seg{m.positions[a], m.positions[b], border})
		if border { count_border[a] += 1; count_border[b] += 1 }
		for e in ([2][2]u32{{a, b}, {b, a}}) {
			if count[e[0]] < 2 do ends[e[0]][count[e[0]]] = m.positions[e[1]]
			count[e[0]] += 1
		}
	}
	on_input_border = make([]bool, len(g.p))
	if len(segs) == 0 do return

	// The output's border: edges of one triangle only.
	uses := make(map[[2]u32]i32)
	for t := 0; t + 2 < len(tris); t += 3 do for k in 0 ..< 3 {
		a, b := tris[t + k], tris[t + (k + 1) % 3]
		uses[{min(a, b), max(a, b)}] += 1
	}
	on_border := make([]bool, len(g.p))
	for e, n in uses do if n == 1 { on_border[e[0]] = true; on_border[e[1]] = true }

	limit := 0.5 * s
	candidate := make([]bool, len(g.p))
	for &p, i in g.p {
		if !on_border[i] && g.rank[i] == 0 do continue
		candidate[i] = true
		// Searched within a quad: nearer than that, a border vertex counts as on
		// the input's border (its loop is no hole to fill); within half a quad
		// it moves onto it.
		best, best_d := p, s * s
		for sg in segs {
			if sg.border != on_border[i] do continue
			d := sg.b - sg.a
			l2 := linalg.dot(d, d)
			u := l2 > 0 ? clamp(linalg.dot(p - sg.a, d) / l2, 0, 1) : 0
			q := sg.a + u * d
			if dq := linalg.dot(q - p, q - p); dq < best_d { best, best_d = q, dq }
		}
		if best_d < limit * limit do p = best
		if on_border[i] && best_d < s * s do on_input_border[i] = true
	}

	// Corners: where lines meet or one turns sharply (the rule of fields_make).
	Pick :: struct { corner, v: i32, d: f32 }
	picks := make([dynamic]Pick)
	reach := 0.75 * s
	for c in 0 ..< nv {
		if count[c] < 2 do continue
		pc := m.positions[c]
		if count[c] == 2 && linalg.dot(linalg.normalize0(ends[c][0] - pc), linalg.normalize0(ends[c][1] - pc)) < -0.7 do continue
		best, best_d := i32(-1), reach * reach
		for p, i in g.p do if candidate[i] {
			if d := linalg.dot(p - pc, p - pc); d < best_d { best, best_d = i32(i), d }
		}
		if best >= 0 do append(&picks, Pick{i32(c), best, best_d})
	}
	slice.sort_by(picks[:], proc(x, y: Pick) -> bool {
		if x.d != y.d do return x.d < y.d
		return x.corner < y.corner
	})
	taken := make([]bool, len(g.p))
	for pk in picks {
		if taken[pk.v] do continue
		taken[pk.v] = true
		g.p[pk.v] = m.positions[pk.corner]
		if count_border[pk.corner] >= 2 do on_input_border[pk.v] = true
	}
	return
}

// ---------------------------------------------------------------------------
// 7. Closing up

// Pieces of fewer faces than this are specks extraction left (a stray
// triangle beside a hole), not parts of the shape.
@(private = "file")
MIN_PIECE :: 4

// Drops specks and the vertices no face uses (the rest keep their order),
// then fills every hole except the loops along the input's border
// (mesh.fill_holes: triangles, refined to the surrounding density and
// faired). Each new triangle is a polygon of its own. Returns the first
// vertex the fill added.
@(private = "file")
close_up :: proc(res: ^mesh.Mesh, poly: ^[dynamic]i32, on_border: []bool, report: ^Quad_Report) -> int {
	nf := mesh.triangle_count(res^)
	adj := mesh.face_adjacency(res^, context.temp_allocator)
	piece, count := mesh.face_components(adj, context.temp_allocator)
	size := make([]int, count)
	for p in piece do size[p] += 1
	w := 0
	for f in 0 ..< nf {
		if size[piece[f]] < MIN_PIECE { report.speck_faces += 1; continue }
		for k in 0 ..< 3 do res.indices[3 * w + k] = res.indices[3 * f + k]
		poly[w] = poly[f]
		w += 1
	}
	resize(&res.indices, 3 * w)
	resize(poly, w)

	used := make([]bool, len(res.positions))
	for i in res.indices do used[i] = true
	new_id := make([]u32, len(res.positions))
	keep_open := make([]bool, len(res.positions))
	nv := 0
	for u, v in used do if u {
		new_id[v] = u32(nv)
		res.positions[nv] = res.positions[v]
		keep_open[nv] = on_border[v]
		nv += 1
	}
	resize(&res.positions, nv)
	for &i in res.indices do i = new_id[i]

	// Where two holes touch, a vertex has two fans of faces: repair gives
	// each fan its own copy (the copies go at the end; faces keep their
	// order unless repair had to remove some, and then the polygons would
	// no longer line up: no fill).
	nf0 := mesh.triangle_count(res^)
	nv_orig := nv
	if _, herr, _ := mesh.halfedge_from_mesh(res^, context.temp_allocator); herr != .None {
		rr := mesh.repair(res)
		report.vertices_split = rr.split_vertices
		if mesh.triangle_count(res^) != nf0 do return len(res.positions)
		grown := make([]bool, len(res.positions))
		copy(grown, keep_open[:nv])
		keep_open = grown
		nv = len(res.positions)
	}
	fill := mesh.DEFAULT_FILL
	fill.zip_ratio = 0
	fill.keep_open = keep_open[:nv]
	fr, ok := mesh.fill_holes(res, fill)
	if !ok do return nv
	report.holes_filled = fr.filled
	next: i32 = 0
	for p in poly do next = max(next, p + 1)
	for _ in nf0 ..< mesh.triangle_count(res^) {
		append(poly, next)
		next += 1
	}
	report.triangles += mesh.triangle_count(res^) - nf0
	first_new := nv
	if nv > nv_orig && weld_copies(res, poly, nv_orig, nv, report) do first_new = nv_orig
	unbend_quads(res^, poly[:], report)
	return first_new
}

// A quad whose other diagonal is an edge of the finished mesh (the cut
// emit_quad checks for can come later, from another quad or a patch)
// becomes two triangles: a file keeps no diagonal, and a reader cutting
// the quad the other way would put three faces on that edge.
@(private = "file")
unbend_quads :: proc(res: mesh.Mesh, poly: []i32, report: ^Quad_Report) {
	nt := mesh.triangle_count(res)
	edges := make(map[[2]u32]bool, len(res.indices))
	for c in 0 ..< len(res.indices) {
		a, b := res.indices[c], res.indices[c - c % 3 + (c + 1) % 3]
		edges[{min(a, b), max(a, b)}] = true
	}
	next: i32 = 0
	for p in poly do next = max(next, p + 1)
	for t := 0; t + 1 < nt; t += 1 {
		if poly[t] != poly[t + 1] || (t + 2 < nt && poly[t + 2] == poly[t]) do continue
		// The corners each triangle has alone: the quad's other diagonal.
		x, y: u32
		for k in 0 ..< 3 {
			a := res.indices[3 * t + k]
			if a != res.indices[3 * t + 3] && a != res.indices[3 * t + 4] && a != res.indices[3 * t + 5] do x = a
			b := res.indices[3 * t + 3 + k]
			if b != res.indices[3 * t] && b != res.indices[3 * t + 1] && b != res.indices[3 * t + 2] do y = b
		}
		if (([2]u32{min(x, y), max(x, y)}) in edges) {
			poly[t + 1] = next
			next += 1
			report.bent_quads += 1
			report.quads -= 1
			report.triangles += 2
		}
		t += 1
	}
}

// The copies repair made (vertices nv_orig ..< nv_split) go back into their
// originals now that the holes are filled: a reader welding equal positions
// would otherwise do it and find triangles of the patch that use both. Those
// triangles (collapsed to a line) go. Kept only if every copy finds its
// original and the result is manifold; returns whether it was.
@(private = "file")
weld_copies :: proc(res: ^mesh.Mesh, poly: ^[dynamic]i32, nv_orig, nv_split: int, report: ^Quad_Report) -> bool {
	at := make(map[[3]f32]u32, nv_orig)
	for v in 0 ..< nv_orig do at[res.positions[v]] = u32(v)
	shift := u32(nv_split - nv_orig)
	idx := make([dynamic]u32, 0, len(res.indices))
	pl := make([dynamic]i32, 0, len(poly))
	for f in 0 ..< mesh.triangle_count(res^) {
		t: [3]u32
		for k in 0 ..< 3 {
			i := res.indices[3 * f + k]
			if int(i) >= nv_orig && int(i) < nv_split {
				o, found := at[res.positions[i]]
				if !found do return false
				i = o
			} else if int(i) >= nv_split {
				i -= shift
			}
			t[k] = i
		}
		if t[0] == t[1] || t[1] == t[2] || t[0] == t[2] do continue
		append(&idx, t[0], t[1], t[2])
		append(&pl, poly[f])
	}
	pos := make([dynamic][3]f32, 0, len(res.positions) - int(shift))
	append(&pos, ..res.positions[:nv_orig])
	append(&pos, ..res.positions[nv_split:])
	trial := mesh.Mesh{positions = pos, indices = idx}
	if _, herr, _ := mesh.halfedge_from_mesh(trial, context.temp_allocator); herr != .None do return false
	dropped := mesh.triangle_count(res^) - len(pl)
	report.triangles -= dropped
	report.vertices_split = 0
	res.positions, res.indices = pos, idx
	clear(poly)
	append(poly, ..pl[:])
	return true
}

// ---------------------------------------------------------------------------
// Diagnostics

// Which arm of j's cross (0..3, a quarter turn each) matches i's q.
@(private = "file")
arm_of :: proc(l: ^Level, i, j: int) -> int {
	nj := l.n[j]
	arms := [4][3]f32{l.q[j], linalg.cross(nj, l.q[j]), -l.q[j], -linalg.cross(nj, l.q[j])}
	best, k := f32(-2), 0
	for a, i2 in arms do if d := linalg.dot(a, l.q[i]); d > best { best = d; k = i2 }
	return k
}

// A grid step in j's frame, in i's frame (i's q is j's arm k).
@(private = "file")
turn_step :: proc(d: [2]i32, k: int) -> [2]i32 {
	r := d
	for _ in 0 ..< (4 - k) % 4 do r = {-r.y, r.x}
	return r
}

@(private = "file")
count_singular :: proc(l: ^Level, m: mesh.Mesh, s: f32, report: ^Quad_Report) {
	for t in 0 ..< mesh.triangle_count(m) {
		v := [3]int{int(m.indices[3 * t]), int(m.indices[3 * t + 1]), int(m.indices[3 * t + 2])}
		turn := (arm_of(l, v[0], v[1]) + arm_of(l, v[1], v[2]) + arm_of(l, v[2], v[0])) % 4
		if turn != 0 { report.orient_singular += 1; continue }
		// Steps 0->1, 1->2, 2->0, each in v0's frame.
		k01 := arm_of(l, v[0], v[1])
		k02 := (k01 + arm_of(l, v[1], v[2])) % 4
		total := grid_step(l, v[0], v[1], s) + turn_step(grid_step(l, v[1], v[2], s), k01) + turn_step(grid_step(l, v[2], v[0], s), k02)
		if total != {} do report.pos_singular += 1
	}
}

// The orientation field from mesh.cross_field (one global solve: smooth,
// along the curvature directions where they are clear, along borders), on
// the vertices, then smoothed a little with borders and creases held. The
// coarser levels get their children's crosses, for the position field.
@(private = "file")
orientations_from_cross_field :: proc(f: ^Fields, m: mesh.Mesh, iterations: int) {
	cf := mesh.cross_field(m)
	l := &f.levels[0]
	nv := len(l.p)
	l.q = make([][3]f32, nv)
	wsum := make([]f32, nv)
	for t in 0 ..< mesh.triangle_count(m) {
		fn := mesh.face_normal(m, t)
		for k in 0 ..< 3 {
			v := m.indices[3 * t + k]
			n := l.n[v]
			if wsum[v] == 0 {
				d := cf.dir[t] - n * linalg.dot(n, cf.dir[t])
				if linalg.length(d) < 1e-6 do continue
				l.q[v] = linalg.normalize(d)
			} else {
				a, b := compat_orientation(l.q[v], n, cf.dir[t], fn)
				s := a * wsum[v] + b
				s -= n * linalg.dot(n, s)
				if linalg.length(s) > 1e-6 do l.q[v] = linalg.normalize(s)
			}
			wsum[v] += 1
		}
	}
	for v in 0 ..< nv {
		if l.line[v] != {} do l.q[v] = l.line[v]
		else if l.q[v] == {} do l.q[v] = any_tangent(l.n[v])
	}
	smooth_orientations(l, iterations)
	// Up the hierarchy: each coarse vertex takes its children's crosses.
	for li in 1 ..< len(f.levels) {
		fine, c := &f.levels[li - 1], &f.levels[li]
		c.q = make([][3]f32, len(c.p))
		for d, i in c.down {
			n := c.n[i]
			q := fine.q[d[0]] - n * linalg.dot(n, fine.q[d[0]])
			if d[1] >= 0 {
				a, b := compat_orientation(q, n, fine.q[d[1]], fine.n[d[1]])
				q = a + b
				q -= n * linalg.dot(n, q)
			}
			if c.line[i] != {} do q = c.line[i]
			c.q[i] = linalg.length(q) > 1e-6 ? linalg.normalize(q) : any_tangent(n)
		}
	}
}

@(private = "file")
smooth_orientations :: proc(l: ^Level, iterations: int) {
	for _ in 0 ..< iterations do for v in 0 ..< len(l.p) {
		if l.line[v] != {} { l.q[v] = l.line[v]; continue }
		n := l.n[v]
		sum := l.q[v]
		wsum: f32 = 1 // the vertex's own cross counts too: the global field stays
		for k in l.adj_ptr[v] ..< l.adj_ptr[v + 1] {
			w := l.adj[k]
			a, b := compat_orientation(sum, n, l.q[w], l.n[w])
			sum = a * wsum + b
			sum -= n * linalg.dot(n, sum)
			wsum += 1
			sum = linalg.normalize0(sum)
		}
		if sum != {} do l.q[v] = sum
	}
}

// Neighbouring triangles (polygons of one triangle) become a quad where the
// quad is well shaped: convex, every corner between 30 and 150 degrees.
// Best pairs first.
@(private = "file")
pair_triangles :: proc(e: ^Emitter) {
	g := e.g
	nt := len(e.tris) / 3
	// Triangles alone in their polygon.
	alone := make([]bool, nt, context.temp_allocator)
	for t in 0 ..< nt {
		before := t > 0 && e.poly[t - 1] == e.poly[t]
		after := t + 1 < nt && e.poly[t + 1] == e.poly[t]
		alone[t] = !before && !after
	}
	// The triangle on each directed edge.
	on_edge := make(map[[2]u32]i32, 64, context.temp_allocator)
	for t in 0 ..< nt do if alone[t] do for k in 0 ..< 3 do on_edge[{e.tris[3 * t + k], e.tris[3 * t + (k + 1) % 3]}] = i32(t)
	Cand :: struct { a, b: i32, score: f32 }
	cands := make([dynamic]Cand, context.temp_allocator)
	for t in 0 ..< nt do if alone[t] do for k in 0 ..< 3 {
		x, y := e.tris[3 * t + k], e.tris[3 * t + (k + 1) % 3]
		u, ok := on_edge[{y, x}]
		if !ok || u <= i32(t) do continue
		// The quad: t's corners from y round to x, then u's corner opposite the edge.
		z := e.tris[3 * t + (k + 2) % 3]
		w: u32
		for j in 0 ..< 3 do if c := e.tris[3 * int(u) + j]; c != x && c != y do w = c
		quad := [4]u32{x, w, y, z}
		if has_edge(e, i32(z), i32(w)) do continue // as in emit_quad
		worst := quad_worst_angle(g, quad)
		if worst > 150 do continue
		append(&cands, Cand{i32(t), u, worst})
	}
	slice.sort_by(cands[:], proc(x, y: Cand) -> bool {
		if x.score != y.score do return x.score < y.score
		if x.a != y.a do return x.a < y.a
		return x.b < y.b
	})
	done := make([]bool, nt, context.temp_allocator)
	for c in cands {
		if done[c.a] || done[c.b] do continue
		done[c.a], done[c.b] = true, true
		e.poly[c.b] = e.poly[c.a]
		e.report.paired += 1
		e.report.triangles -= 2
		e.report.quads += 1
	}
	if e.report.paired == 0 do return
	// A polygon.s triangles must be next to each other: each joined triangle
	// moves next to its partner.
	grouped := make([dynamic]i32, 0, nt, context.temp_allocator)
	placed := make([]bool, nt, context.temp_allocator)
	partner := make(map[i32]i32, 64, context.temp_allocator)
	for c in cands do if e.poly[c.b] == e.poly[c.a] && done[c.a] { partner[c.a] = c.b; partner[c.b] = c.a }
	for t in 0 ..< i32(nt) {
		if placed[t] do continue
		append(&grouped, t)
		placed[t] = true
		if p, ok := partner[t]; ok && e.poly[p] == e.poly[t] && !placed[p] { append(&grouped, p); placed[p] = true }
	}
	tris := make([dynamic]u32, 0, len(e.tris))
	poly := make([dynamic]i32, 0, nt)
	// Renumber polygons in their new order.
	renum := make(map[i32]i32, 64, context.temp_allocator)
	for t in grouped {
		append(&tris, e.tris[3 * t], e.tris[3 * t + 1], e.tris[3 * t + 2])
		id, ok := renum[e.poly[t]]
		if !ok { id = i32(len(renum)); renum[e.poly[t]] = id }
		append(&poly, id)
	}
	e.tris, e.poly = tris, poly
}

// The quad's corner angle farthest from 90 degrees, as the angle itself
// mirrored above 90 (so smaller is better: 90 for a square); 180 if not convex.
@(private = "file")
quad_worst_angle :: proc(g: ^Graph, q: [4]u32) -> f32 {
	n: [3]f32
	for i in 0 ..< 4 do n += linalg.cross(g.p[q[i]], g.p[q[(i + 1) % 4]])
	worst: f32 = 0
	for i in 0 ..< 4 {
		p, a, b := g.p[q[i]], g.p[q[(i + 3) % 4]], g.p[q[(i + 1) % 4]]
		u, v := linalg.normalize0(b - p), linalg.normalize0(a - p)
		ang := math.to_degrees(math.acos(clamp(linalg.dot(u, v), -1, 1)))
		if linalg.dot(linalg.cross(u, v), n) < 0 do return 180 // reflex corner
		worst = max(worst, max(ang, 180 - ang))
	}
	return worst
}
