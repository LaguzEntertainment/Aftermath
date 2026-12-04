package mesh

// Cutting a mesh into labelled regions along smooth curves instead of
// along its triangle edges.
//
// Every vertex has a score per label; its label is the best one. Where the
// two ends of an edge disagree (labels A and B), the border crosses the
// edge where score_A - score_B = 0, interpolated linearly. Triangles the
// border runs through are split there:
//
//   two corners A, one B:  the A side becomes two triangles, the B side one;
//   three labels A, B, C:  the borders meet at the triangle's centre, and
//                          each corner's region becomes two triangles.
//
// A crossing point is one vertex shared by both triangles of its edge, so
// every region stays connected inside and the regions meet exactly. UVs and
// normals are per corner, interpolated within each triangle (UV seams
// survive). Crossings are kept 5% away from the edge's ends to avoid
// slivers; a remeshing pass around the border can tidy up later.
//
// Deterministic: crossing vertices are numbered in the order triangles
// first meet them.

import "core:math/linalg"

// Per label: one score per vertex of `m`, or nil (label not used).
// Returns the cut mesh (all of m's vertices first, unused ones included,
// then the crossing points), each new face's label (-1: no label scored
// above 0) and the face of `m` it came from.
split_by_scores :: proc(m: Mesh, scores: [][]f32, allocator := context.allocator) -> (out: Mesh, face_label: []i32, face_parent: []i32) {
	context.allocator = allocator
	nv := len(m.positions)
	nf := triangle_count(m)
	has_uv := len(m.uvs) == len(m.indices)
	has_n := len(m.normals) == len(m.indices)
	has_mat := len(m.face_material) == nf

	vlabel := make([]i32, nv, context.temp_allocator)
	for v in 0 ..< nv {
		best: f32 = 0
		vlabel[v] = -1
		for s, l in scores do if s != nil && s[v] > best { best = s[v]; vlabel[v] = i32(l) }
	}
	score :: #force_inline proc(scores: [][]f32, v: u32, l: i32) -> f32 { return l < 0 ? 0 : scores[l][v] }

	append(&out.positions, ..m.positions[:])
	labels := make([dynamic]i32)
	parents := make([dynamic]i32)

	Corner :: struct { v: u32, uv: [2]f32, n: [3]f32 }
	Crossing :: struct { v: u32, t: f32 } // t: from the smaller vertex index to the larger
	crossings := make(map[[2]u32]Crossing, 1024, context.temp_allocator)

	Ctx :: struct {
		m: ^Mesh, out: ^Mesh, scores: [][]f32, vlabel: []i32,
		crossings: ^map[[2]u32]Crossing, labels, parents: ^[dynamic]i32,
		has_uv, has_n, has_mat: bool, t: int,
	}
	m := m
	ctx := Ctx{&m, &out, scores, vlabel, &crossings, &labels, &parents, has_uv, has_n, has_mat, 0}

	corner_of :: proc(c: ^Ctx, k: int) -> Corner {
		i := 3 * c.t + k
		r := Corner{v = c.m.indices[i]}
		if c.has_uv do r.uv = c.m.uvs[i]
		if c.has_n do r.n = c.m.normals[i]
		return r
	}
	// The crossing on the edge from corner i to corner j of the triangle.
	edge_point :: proc(c: ^Ctx, i, j: int) -> Corner {
		a, b := corner_of(c, i), corner_of(c, j)
		lo, hi := min(a.v, b.v), max(a.v, b.v)
		cr, found := c.crossings[{lo, hi}]
		if !found {
			la, lb := c.vlabel[lo], c.vlabel[hi]
			da := score(c.scores, lo, la) - score(c.scores, lo, lb) // >= 0: lo prefers la
			db := score(c.scores, hi, la) - score(c.scores, hi, lb) // <= 0: hi prefers lb
			t: f32 = 0.5
			if da - db > 0 do t = da / (da - db)
			t = clamp(t, 0.05, 0.95)
			cr = Crossing{u32(len(c.out.positions)), t}
			append(&c.out.positions, linalg.lerp(c.m.positions[lo], c.m.positions[hi], t))
			c.crossings[{lo, hi}] = cr
		}
		t := a.v == lo ? cr.t : 1 - cr.t // along a -> b
		return {cr.v, linalg.lerp(a.uv, b.uv, t), linalg.normalize0(linalg.lerp(a.n, b.n, t))}
	}
	emit :: proc(c: ^Ctx, label: i32, p, q, r: Corner) {
		for x in ([3]Corner{p, q, r}) {
			append(&c.out.indices, x.v)
			if c.has_uv do append(&c.out.uvs, x.uv)
			if c.has_n do append(&c.out.normals, x.n)
		}
		if c.has_mat do append(&c.out.face_material, c.m.face_material[c.t])
		append(c.labels, label)
		append(c.parents, i32(c.t))
	}

	for t in 0 ..< nf {
		ctx.t = t
		L := [3]i32{vlabel[m.indices[3 * t]], vlabel[m.indices[3 * t + 1]], vlabel[m.indices[3 * t + 2]]}
		C := [3]Corner{corner_of(&ctx, 0), corner_of(&ctx, 1), corner_of(&ctx, 2)}
		switch {
		case L[0] == L[1] && L[1] == L[2]:
			emit(&ctx, L[0], C[0], C[1], C[2])
		case L[0] != L[1] && L[1] != L[2] && L[0] != L[2]:
			p01, p12, p20 := edge_point(&ctx, 0, 1), edge_point(&ctx, 1, 2), edge_point(&ctx, 2, 0)
			cen := Corner{
				v  = u32(len(out.positions)),
				uv = (p01.uv + p12.uv + p20.uv) / 3,
				n  = linalg.normalize0(p01.n + p12.n + p20.n),
			}
			append(&out.positions, (out.positions[p01.v] + out.positions[p12.v] + out.positions[p20.v]) / 3)
			emit(&ctx, L[0], C[0], p01, cen); emit(&ctx, L[0], C[0], cen, p20)
			emit(&ctx, L[1], C[1], p12, cen); emit(&ctx, L[1], C[1], cen, p01)
			emit(&ctx, L[2], C[2], p20, cen); emit(&ctx, L[2], C[2], cen, p12)
		case:
			// Two corners agree: a, b (in winding order), the odd one c.
			r := L[0] == L[1] ? 0 : L[1] == L[2] ? 1 : 2
			a, b, c := r, (r + 1) % 3, (r + 2) % 3
			pac, pbc := edge_point(&ctx, a, c), edge_point(&ctx, b, c)
			emit(&ctx, L[a], C[a], C[b], pbc)
			emit(&ctx, L[a], C[a], pbc, pac)
			emit(&ctx, L[c], pac, pbc, C[c])
		}
	}
	return out, labels[:], parents[:]
}
