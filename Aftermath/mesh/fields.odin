package mesh

// Smoothing scalar fields on the vertices: one implicit diffusion step,
//
//     (I + t L) u = u0
//
// with L the uniform graph Laplacian over the mesh's edges (every edge
// weight 1). Uniform, not cotangent, weights: AI-generated and scanned
// meshes are full of slivers, where cotangent weights turn negative and the
// system stops being positive definite. `t` is roughly the number of edge
// rings a feature is spread over (t = 4: about 2 rings each way).
//
// The ordering is computed once per mesh; a new t only refactors the
// numbers; every field is one back-substitution.

import "core:slice"
import "aftermath:solve"

Field_Smoother :: struct {
	nv:       int,
	edges:    [][2]u32, // every edge once, (smaller, larger), sorted
	trip:     [dynamic]solve.Triplet,
	sa:       solve.Sparse_Assembly,
	ch:       solve.Cholesky,
	analyzed: bool,
	t:        f32, // t of the current factor; 0: none
}

field_smoother_destroy :: proc(fs: ^Field_Smoother) {
	delete(fs.edges)
	delete(fs.trip)
	if fs.analyzed {
		solve.sparse_assembly_destroy(&fs.sa)
		solve.cholesky_destroy(&fs.ch)
	}
	fs^ = {}
}

@(private = "file")
smoother_prepare :: proc(fs: ^Field_Smoother, m: Mesh) {
	fs.nv = len(m.positions)
	all := make([dynamic][2]u32, 0, len(m.indices), context.temp_allocator)
	for t in 0 ..< triangle_count(m) do for k in 0 ..< 3 {
		a, b := m.indices[3 * t + k], m.indices[3 * t + (k + 1) % 3]
		if a != b do append(&all, [2]u32{min(a, b), max(a, b)})
	}
	slice.sort_by(all[:], proc(x, y: [2]u32) -> bool { return x[0] != y[0] ? x[0] < y[0] : x[1] < y[1] })
	unique := make([dynamic][2]u32, 0, len(all))
	for e, i in all do if i == 0 || e != all[i - 1] do append(&unique, e)
	fs.edges = unique[:]
}

// Smooths every non-nil field (one value per vertex of `m`) in place.
// Keep `m` the same between calls on one smoother.
smooth_fields :: proc(fs: ^Field_Smoother, m: Mesh, t: f32, fields: [][]f32) -> bool {
	if t <= 0 do return true
	if fs.edges == nil do smoother_prepare(fs, m)
	nv := fs.nv
	if fs.t != t {
		clear(&fs.trip)
		degree := make([]f64, nv, context.temp_allocator)
		for e in fs.edges {
			append(&fs.trip, solve.Triplet{i32(e[0]), i32(e[1]), -f64(t)})
			degree[e[0]] += f64(t)
			degree[e[1]] += f64(t)
		}
		for v in 0 ..< nv do append(&fs.trip, solve.Triplet{i32(v), i32(v), 1 + degree[v]})
		if !fs.analyzed {
			fs.sa = solve.sparse_assemble(nv, fs.trip[:])
			fs.ch = solve.cholesky_analyze(fs.sa.matrix_)
			fs.analyzed = true
		} else {
			solve.sparse_refill(&fs.sa, fs.trip[:])
		}
		if !solve.cholesky_factor(&fs.ch, fs.sa.matrix_) { fs.t = 0; return false }
		fs.t = t
	}
	b := make([]f64, nv, context.temp_allocator)
	x := make([]f64, nv, context.temp_allocator)
	for f in fields {
		if f == nil do continue
		for v in 0 ..< nv do b[v] = f64(f[v])
		solve.cholesky_solve(&fs.ch, b, x)
		for v in 0 ..< nv do f[v] = f32(x[v])
	}
	return true
}
