package mesh

// Mirror halves for halves that are triangulated differently (sculpts, scans,
// retopologised models): the second half takes the first half's charts.
//
// The artist's requirement for games (2026-11-30): on a symmetric model (an
// aircraft of two halves, a person in symmetric clothing) both halves get
// exactly the same UV charts, laid on top of each other; the texture then
// shows mirrored on one side, which is fine. stack_charts already does this
// when the halves' triangles mirror each other vertex for vertex (a mirror
// modifier). Otherwise every triangle of half B, mirrored across the plane,
// lands on half A's surface:
//   - its chart is the chart of the A triangle nearest to its mirrored
//     centre (smoothed by a majority filter, so B's chart borders don't
//     zig-zag where they cross A's seams);
//   - each of its corners takes the UV of the point on A's surface nearest
//     to the corner's mirror image, looked up per triangle among the A
//     triangles joined in UV to its landing triangle (details at step 3);
//   - a corner is one UV vertex where its triangles agree, split where A's
//     chart meets itself across its own seam.
// A plane whose halves don't really match (chart areas, triangles off the
// surface) is left alone. B's charts are stacked copies of A's (stack_of), so
// the packer places them on top of A's (moved by U + 1 with Offset, for
// baking). B's seams are A's seams mirrored, on B's own edges.

import "core:math"
import "core:math/linalg"

// Closest point on triangle abc to p, as barycentric weights (C. Ericson,
// "Real-Time Collision Detection", 2005, section 5.1.5).
closest_on_triangle :: proc(p, a, b, c: [3]f64) -> (bary: [3]f64) {
	ab, ac, ap := b - a, c - a, p - a
	d1, d2 := linalg.dot(ab, ap), linalg.dot(ac, ap)
	if d1 <= 0 && d2 <= 0 do return {1, 0, 0}
	bp := p - b
	d3, d4 := linalg.dot(ab, bp), linalg.dot(ac, bp)
	if d3 >= 0 && d4 <= d3 do return {0, 1, 0}
	vc := d1 * d4 - d3 * d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 {
		v := d1 / (d1 - d3)
		return {1 - v, v, 0}
	}
	cp := p - c
	d5, d6 := linalg.dot(ab, cp), linalg.dot(ac, cp)
	if d6 >= 0 && d5 <= d6 do return {0, 0, 1}
	vb := d5 * d2 - d1 * d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 {
		w := d2 / (d2 - d6)
		return {1 - w, 0, w}
	}
	va := d3 * d6 - d5 * d4
	if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
		w := (d4 - d3) / ((d4 - d3) + (d5 - d6))
		return {0, 1 - w, w}
	}
	denom := 1 / (va + vb + vc)
	v, w := vb * denom, vc * denom
	return {1 - v - w, v, w}
}

// Linear barycentric weights of q's projection into the plane of triangle f
// (not clamped: outside the triangle some are negative).
plane_bary :: proc(m: Mesh, f: i32, q: [3]f64) -> (w: [3]f64, ok: bool) {
	a, b, c := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
	e0, e1, d := b - a, c - a, q - a
	d00, d01, d11 := linalg.dot(e0, e0), linalg.dot(e0, e1), linalg.dot(e1, e1)
	d20, d21 := linalg.dot(d, e0), linalg.dot(d, e1)
	den := d00 * d11 - d01 * d01
	if den <= 1e-12 * d00 * d11 do return
	v := (d11 * d20 - d01 * d21) / den
	u := (d00 * d21 - d01 * d20) / den
	return {1 - v - u, v, u}, true
}

// Triangles bucketed in a uniform grid, for nearest-triangle queries.
Tri_Grid :: struct {
	cell:  f64,
	cells: map[[3]i32][dynamic]i32,
}

grid_key :: #force_inline proc(g: ^Tri_Grid, p: [3]f64) -> [3]i32 {
	return {i32(math.floor(p.x / g.cell)), i32(math.floor(p.y / g.cell)), i32(math.floor(p.z / g.cell))}
}

tri_pos :: #force_inline proc(m: Mesh, f: int, k: int) -> [3]f64 { return linalg.array_cast(m.positions[m.indices[3 * f + k]], f64) }

grid_build :: proc(m: Mesh, faces: []i32, cell: f64) -> (g: Tri_Grid) {
	g.cell = cell
	g.cells = make(map[[3]i32][dynamic]i32, len(faces), context.temp_allocator)
	for f in faces {
		p0, p1, p2 := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
		lo, hi := grid_key(&g, linalg.min(p0, linalg.min(p1, p2))), grid_key(&g, linalg.max(p0, linalg.max(p1, p2)))
		for x in lo.x ..= hi.x do for y in lo.y ..= hi.y do for z in lo.z ..= hi.z {
			k := [3]i32{x, y, z}
			if !(k in g.cells) do g.cells[k] = make([dynamic]i32, context.temp_allocator)
			append(&g.cells[k], f)
		}
	}
	return
}

// The triangle nearest to p among those `allow` accepts (nil: all), with the
// barycentric weights of the nearest point. Rings of cells are searched
// outwards until no nearer triangle can lie further out.
grid_nearest :: proc(m: Mesh, g: ^Tri_Grid, p: [3]f64, allow: proc(data: rawptr, f: i32) -> bool = nil, data: rawptr = nil) -> (best: i32, bary: [3]f64) {
	best = -1
	best_d := math.inf_f64(1)
	k0 := grid_key(g, p)
	for r in i32(0) ..< 64 {
		if best >= 0 && f64(r - 1) * g.cell > best_d do break
		for x in k0.x - r ..= k0.x + r do for y in k0.y - r ..= k0.y + r do for z in k0.z - r ..= k0.z + r {
			if max(abs(x - k0.x), abs(y - k0.y), abs(z - k0.z)) != r do continue // only the ring's shell
			list, ok := g.cells[{x, y, z}]
			if !ok do continue
			for f in list {
				if allow != nil && !allow(data, f) do continue
				a, b, c := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
				w := closest_on_triangle(p, a, b, c)
				d := linalg.length(a * w[0] + b * w[1] + c * w[2] - p)
				if d < best_d { best_d, best, bary = d, f, w }
			}
		}
	}
	return
}

// Gives half B of every mirror-split unit whose halves were not stacked
// vertex for vertex the charts of half A (see the top of the file). `side`,
// `plane_of`, `planes` come from symmetry_borders. Returns the number of B

tri_area3 :: proc(m: Mesh, f: i32) -> f64 { return linalg.length(linalg.cross(tri_pos(m, int(f), 1) - tri_pos(m, int(f), 0), tri_pos(m, int(f), 2) - tri_pos(m, int(f), 0))) / 2 }

// Whether some triangle of the grid passes within tol of p (the grid's cells
// at least tol wide).
near_surface :: proc(m: Mesh, g: ^Tri_Grid, p: [3]f64, tol: f64) -> bool {
	k0 := grid_key(g, p)
	for x in k0.x - 1 ..= k0.x + 1 do for y in k0.y - 1 ..= k0.y + 1 do for z in k0.z - 1 ..= k0.z + 1 {
		list, ok := g.cells[{x, y, z}]
		if !ok do continue
		for f in list {
			a, b, c := tri_pos(m, int(f), 0), tri_pos(m, int(f), 1), tri_pos(m, int(f), 2)
			w := closest_on_triangle(p, a, b, c)
			if linalg.length(a * w[0] + b * w[1] + c * w[2] - p) <= tol do return true
		}
	}
	return false
}
