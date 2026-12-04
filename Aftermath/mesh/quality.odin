package mesh

// How good a mesh is as a surface to work on: triangle shapes, edge
// lengths, vertex valences, pieces and boundaries. The numbers remeshing
// and repair are judged by (the research report's "cut quality" metrics).

import "core:math"
import "core:math/linalg"
import "core:slice"

Quality :: struct {
	triangles, vertices: int,
	pieces:              int,
	tiny_pieces:         int, // pieces of fewer than 20 triangles (specks, floaters)
	largest_piece:       int, // its triangle count
	boundary_loops:      int, // -1: not manifold (no half-edge mesh)
	boundary_edges:      int,
	loop_hist:           [6]int, // boundary loops by edge count: 3, 4, 5-8, 9-32, 33-256, more
	// Smallest angle per triangle, in degrees.
	min_angle_lt_1:      int,
	min_angle_lt_5:      int,
	min_angle_lt_10:     int,
	min_angle_lt_20:     int,
	min_angle_median:    f32,
	// Largest angle per triangle: needles have one tiny angle, caps one near 180°.
	max_angle_gt_170:    int,
	// Edge length relative to the median edge.
	edge_median:         f32,
	edge_ratio_p01:      f32, // 1st percentile / median
	edge_ratio_p99:      f32, // 99th percentile / median
	edge_ratio_max:      f32,
	// Valence of interior vertices (6 is ideal for triangles).
	valence_hist:        [13]int, // 0..11, and 12 or more
	valence_irregular:   f32, // share of interior vertices with valence other than 6
}

@(private = "file")
angles :: proc(a, b, c: [3]f32) -> [3]f32 {
	ang :: proc(p, q, r: [3]f32) -> f32 {
		u, v := linalg.normalize0(q - p), linalg.normalize0(r - p)
		return math.to_degrees(math.acos(clamp(linalg.dot(u, v), -1, 1)))
	}
	return {ang(a, b, c), ang(b, c, a), ang(c, a, b)}
}

// Measures `m`. Builds a half-edge mesh for valences and boundaries if `m`
// is manifold (run `repair` first to be sure).
measure_quality :: proc(m: Mesh) -> (q: Quality) {
	nf := triangle_count(m)
	q.triangles = nf
	q.vertices = len(m.positions)
	if nf == 0 do return

	adj := face_adjacency(m, context.temp_allocator)
	piece, count := face_components(adj, context.temp_allocator)
	q.pieces = count
	sizes := make([]int, count, context.temp_allocator)
	for p in piece do sizes[p] += 1
	for s in sizes {
		if s < 20 do q.tiny_pieces += 1
		q.largest_piece = max(q.largest_piece, s)
	}

	mins := make([]f32, nf, context.temp_allocator)
	for t in 0 ..< nf {
		a := angles(corner(m, t, 0), corner(m, t, 1), corner(m, t, 2))
		mn := min(a[0], a[1], a[2])
		mx := max(a[0], a[1], a[2])
		mins[t] = mn
		if mn < 1 do q.min_angle_lt_1 += 1
		if mn < 5 do q.min_angle_lt_5 += 1
		if mn < 10 do q.min_angle_lt_10 += 1
		if mn < 20 do q.min_angle_lt_20 += 1
		if mx > 170 do q.max_angle_gt_170 += 1
	}
	slice.sort(mins)
	q.min_angle_median = mins[nf / 2]

	lens := make([]f32, 3 * nf, context.temp_allocator)
	for t in 0 ..< nf do for k in 0 ..< 3 do lens[3 * t + k] = linalg.length(corner(m, t, (k + 1) % 3) - corner(m, t, k))
	slice.sort(lens)
	q.edge_median = lens[len(lens) / 2]
	if q.edge_median > 0 {
		q.edge_ratio_p01 = lens[len(lens) / 100] / q.edge_median
		q.edge_ratio_p99 = lens[len(lens) * 99 / 100] / q.edge_median
		q.edge_ratio_max = lens[len(lens) - 1] / q.edge_median
	}

	hm, err, _ := halfedge_from_mesh(m, context.temp_allocator)
	if err != .None {
		q.boundary_loops = -1
		return
	}
	for h in hm.twin do if h < 0 do q.boundary_edges += 1
	loops := boundary_loops(&hm, context.temp_allocator)
	q.boundary_loops = len(loops)
	for l in loops {
		n := len(l)
		q.loop_hist[n <= 3 ? 0 : n == 4 ? 1 : n <= 8 ? 2 : n <= 32 ? 3 : n <= 256 ? 4 : 5] += 1
	}
	interior, irregular := 0, 0
	for v in 0 ..< len(hm.positions) {
		if hm.vert_he[v] < 0 || is_boundary_vertex(&hm, u32(v)) do continue
		val := valence(&hm, u32(v))
		q.valence_hist[min(val, 12)] += 1
		interior += 1
		if val != 6 do irregular += 1
	}
	if interior > 0 do q.valence_irregular = f32(irregular) / f32(interior)
	return
}
