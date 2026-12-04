package mesh

// The Laplacian toolkit: "assemble a Laplacian-like system, factor once,
// solve".
//
//   Laplacian      the vertex graph with edge weights (uniform or cotangent)
//                  and a lumped mass per vertex
//   harmonic_fill  values on free vertices from fixed ones: order 1
//                  (harmonic, a membrane: ΔF = 0) or order 2 (biharmonic, a
//                  thin plate: Δ²F = 0, smooth across the fixed border)
//   Fill_Solver    the same, factored once and solved for many fields, with
//                  an optional screen pulling each vertex towards a target
//   fair           harmonic_fill on positions: smooth a patch in place
//
// Sign convention: K = -L is positive semidefinite, K_ii = Σ w_ij,
// K_ij = -w_ij. Cotangent weights come exact (Cotan) or clamped to a small positive
// value (Cotan_Clamped), which keeps K an M-matrix on bad triangles (slivers
// give negative cotangents).
// Order 2 uses K M⁻¹ K with M the lumped mass (area / 3 per vertex for
// cotangent weights, 1 for uniform ones).

import "core:math/linalg"
import "aftermath:solve"

Weights :: enum {
	Uniform, // every edge 1: ignores the geometry, robust on any triangles
	Cotan,   // (cot α + cot β) / 2: exact for linear functions on any flat mesh, but
	         // negative on obtuse pairs, so a system may be indefinite on bad triangles
	Cotan_Clamped, // the same, each weight at least COTAN_MIN: always solvable (an
	               // M-matrix); loses exactness where it clamps (a flat patch stays flat)
}

COTAN_MIN :: 1e-3

Laplacian :: struct {
	n:    int,
	ptr:  []i32, // neighbours of v: nbr[ptr[v]:ptr[v+1]], weights w[...]
	nbr:  []i32,
	w:    []f64,
	diag: []f64, // Σ w over v's neighbours
	mass: []f64, // lumped mass per vertex
}

laplacian_destroy :: proc(l: ^Laplacian) {
	delete(l.ptr); delete(l.nbr); delete(l.w); delete(l.diag); delete(l.mass)
	l^ = {}
}

laplacian_build :: proc(m: Mesh, weights: Weights, allocator := context.allocator) -> (l: Laplacian) {
	context.allocator = allocator
	nv := len(m.positions)
	nf := triangle_count(m)
	l.n = nv
	// Every edge once per face side: (a, b, weight contribution); summed below.
	Half :: struct { a, b: u32, w: f64 }
	halves := make([dynamic]Half, 0, 6 * nf, context.temp_allocator)
	l.mass = make([]f64, nv)
	for t in 0 ..< nf {
		p := [3][3]f32{corner(m, t, 0), corner(m, t, 1), corner(m, t, 2)}
		area := f64(linalg.length(linalg.cross(p[1] - p[0], p[2] - p[0]))) / 2
		for k in 0 ..< 3 {
			a, b := m.indices[3 * t + (k + 1) % 3], m.indices[3 * t + (k + 2) % 3] // the edge opposite corner k
			w := 0.5
			if weights != .Uniform {
				u, v := p[(k + 1) % 3] - p[k], p[(k + 2) % 3] - p[k]
				s := f64(linalg.length(linalg.cross(u, v)))
				w = s > 0 ? 0.5 * f64(linalg.dot(u, v)) / s : 0 // half the cotangent at corner k
			}
			append(&halves, Half{a, b, w}, Half{b, a, w})
			l.mass[m.indices[3 * t + k]] += weights != .Uniform ? area / 3 : 0
		}
	}
	if weights == .Uniform do for &x in l.mass do x = 1
	keys := make([]u64, len(halves), context.temp_allocator)
	for h, i in halves do keys[i] = u64(h.a) << 32 | u64(h.b)
	order := radix_order(keys, context.temp_allocator)
	l.ptr = make([]i32, nv + 1)
	nbr := make([dynamic]i32, 0, len(halves) / 2)
	ws := make([dynamic]f64, 0, len(halves) / 2)
	for i := 0; i < len(order); {
		h := halves[order[i]]
		w: f64
		j := i
		for j < len(order) && halves[order[j]].a == h.a && halves[order[j]].b == h.b { w += halves[order[j]].w; j += 1 }
		if weights == .Uniform do w = 1
		append(&nbr, i32(h.b))
		if weights == .Cotan_Clamped do w = max(w, COTAN_MIN)
		append(&ws, w)
		l.ptr[h.a + 1] += 1
		i = j
	}
	for v in 0 ..< nv do l.ptr[v + 1] += l.ptr[v]
	l.nbr, l.w = nbr[:], ws[:]
	l.diag = make([]f64, nv)
	for v in 0 ..< nv do for i in l.ptr[v] ..< l.ptr[v + 1] do l.diag[v] += l.w[i]
	for &x in l.mass do x = max(x, 1e-30)
	return
}
// A factored fill: the system of harmonic_fill, set up once for a set of
// free vertices, then solved for any number of fields and targets.
// `screen` > 0 also pulls each free vertex towards a target value (a
// screened fill: the result minimises the fill energy plus
// screen * A_ii * (x_i - target_i)² per free vertex, with A_ii the system's
// own diagonal, so `screen` has no units. About 1e-3 removes most noise
// from vertex to vertex; weaker screens also pull the free vertices towards
// the plain fill (a cap flattens, a surface with no fixed vertex shrinks);
// 0 is the plain fill).
Fill_Solver :: struct {
	n, nfree: int,
	index:    []i32, // per vertex: its row, or -1 if fixed
	coupling: []Fill_Coupling, // the fixed vertices' share of each free row
	screen:   []f64, // per free row: the weight pulling it to its target
	matrix_:  solve.Sparse_Assembly,
	ch:       solve.Cholesky,
}

Fill_Coupling :: struct { row, vertex: i32, a: f64 }

fill_destroy :: proc(s: ^Fill_Solver) {
	delete(s.index)
	delete(s.coupling)
	delete(s.screen)
	solve.sparse_assembly_destroy(&s.matrix_)
	solve.cholesky_destroy(&s.ch)
	s^ = {}
}

// Sets up and factors the fill of the free vertices (see harmonic_fill for
// `order`). False if the system is singular (a free vertex that reaches no
// fixed one, with no screen).
fill_prepare :: proc(l: Laplacian, free: []bool, order := 2, screen: f64 = 0, allocator := context.allocator) -> (s: Fill_Solver, ok: bool) {
	context.allocator = allocator
	n := l.n
	s.n = n
	s.index = make([]i32, n)
	for v in 0 ..< n {
		s.index[v] = -1
		if free[v] { s.index[v] = i32(s.nfree); s.nfree += 1 }
	}
	if s.nfree == 0 do return s, true
	// K entries of a row as (column, value), the diagonal included.
	Entry :: struct { j: i32, v: f64 }
	row_k :: proc(l: Laplacian, i: int, out: ^[dynamic]Entry) {
		clear(out)
		append(out, Entry{i32(i), l.diag[i]})
		for x in l.ptr[i] ..< l.ptr[i + 1] do append(out, Entry{l.nbr[x], -l.w[x]})
	}
	trip := make([dynamic]solve.Triplet, context.temp_allocator)
	coupling := make([dynamic]Fill_Coupling)
	if screen > 0 do s.screen = make([]f64, s.nfree)
	rk := make([dynamic]Entry, context.temp_allocator)
	// A sparse row as a map plus its columns in first-seen order (the map
	// is only looked up, so the order of everything stays fixed).
	Row :: struct { acc: map[i32]f64, cols: [dynamic]i32 }
	cur := Row{make(map[i32]f64, 64, context.temp_allocator), make([dynamic]i32, context.temp_allocator)}
	nxt := Row{make(map[i32]f64, 64, context.temp_allocator), make([dynamic]i32, context.temp_allocator)}
	for i in 0 ..< n {
		fi := s.index[i]
		if fi < 0 do continue
		// Row i of A = K (M⁻¹ K)^(order-1): start from row i of K, then
		// multiply by M⁻¹ K once per extra order.
		clear(&cur.acc); clear(&cur.cols)
		row_k(l, i, &rk)
		for e in rk { append(&cur.cols, e.j); cur.acc[e.j] = e.v }
		for _ in 1 ..< max(order, 1) {
			clear(&nxt.acc); clear(&nxt.cols)
			for k in cur.cols {
				sk := cur.acc[k] / l.mass[k]
				row_k(l, int(k), &rk)
				for e in rk {
					if !(e.j in nxt.acc) do append(&nxt.cols, e.j)
					nxt.acc[e.j] += sk * e.v
				}
			}
			cur, nxt = nxt, cur
		}
		for j in cur.cols {
			a := cur.acc[j]
			if fj := s.index[j]; fj >= 0 {
				if fj == fi && screen > 0 {
					s.screen[fi] = screen * a
					a += s.screen[fi]
				}
				if fj >= fi do append(&trip, solve.Triplet{fi, fj, a}) // upper triangle; symmetric
			} else {
				append(&coupling, Fill_Coupling{fi, j, a})
			}
		}
	}
	s.coupling = coupling[:]
	s.matrix_ = solve.sparse_assemble(s.nfree, trip[:])
	s.ch = solve.cholesky_analyze(s.matrix_.matrix_)
	return s, solve.cholesky_factor(&s.ch, s.matrix_.matrix_)
}

// Fills the free entries of each field from its fixed entries (and, with a
// screen, from `targets`: one per field, a value per vertex; nil: the
// field's own values).
fill_solve :: proc(s: ^Fill_Solver, fields: [][]f64, targets: [][]f64 = nil) {
	if s.nfree == 0 do return
	rhs := make([]f64, s.nfree, context.temp_allocator)
	x := make([]f64, s.nfree, context.temp_allocator)
	for f, d in fields {
		for &r in rhs do r = 0
		for c in s.coupling do rhs[c.row] -= c.a * f[c.vertex]
		if len(s.screen) > 0 {
			t := targets != nil ? targets[d] : f
			for v in 0 ..< s.n do if r := s.index[v]; r >= 0 do rhs[r] += s.screen[r] * t[v]
		}
		solve.cholesky_solve(&s.ch, rhs, x)
		for v in 0 ..< s.n do if s.index[v] >= 0 do f[v] = x[s.index[v]]
	}
}

// Fills the free entries of every field (one value per vertex) from the
// fixed ones so that the field is harmonic (order 1), biharmonic (order 2) or
// triharmonic (order 3) over the free vertices. Order k reaches k rings into
// the fixed vertices: order 2 meets them with matching slope, order 3 also
// with matching curvature. Every free vertex must reach a fixed one through
// edges (else the system is singular and this returns false).
harmonic_fill :: proc(l: Laplacian, free: []bool, fields: [][]f64, order := 2) -> bool {
	s, ok := fill_prepare(l, free, order)
	defer fill_destroy(&s)
	if !ok do return false
	fill_solve(&s, fields)
	return true
}

// Moves the free vertices so the surface is smooth there (order 2: a thin
// plate, meeting the fixed surface smoothly; order 1: a membrane).
fair :: proc(m: ^Mesh, free: []bool, order := 2, weights := Weights.Cotan_Clamped) -> bool {
	l := laplacian_build(m^, weights, context.temp_allocator)
	nv := len(m.positions)
	xyz: [3][]f64
	for d in 0 ..< 3 {
		xyz[d] = make([]f64, nv, context.temp_allocator)
		for p, v in m.positions do xyz[d][v] = f64(p[d])
	}
	if !harmonic_fill(l, free, xyz[:], order) do return false
	for v in 0 ..< nv do if free[v] do m.positions[v] = {f32(xyz[0][v]), f32(xyz[1][v]), f32(xyz[2][v])}
	return true
}
