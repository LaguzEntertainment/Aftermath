package uv

// How good a UV map is: distortion per triangle (Sander's L2 stretch) and
// seams.

import "core:math"
import "core:math/linalg"
import "aftermath:mesh"

// Distortion per triangle and seams.
measure :: proc(m: mesh.Mesh, r: ^Atlas) {
	n := len(m.indices) / 3
	r.face_heat = make([]f32, n)

	area3 := make([]f32, n, context.temp_allocator)
	area_uv := make([]f32, n, context.temp_allocator)
	total3, total_uv: f32
	for t in 0 ..< n {
		p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		area3[t] = linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
		area_uv[t] = abs(linalg.cross(q1 - q0, q2 - q0)) / 2
		total3 += area3[t]
		total_uv += area_uv[t]
	}
	r.surface_area = total3
	r.uv_area = total_uv
	// UV length per model length, from the totals (Sander's normalisation:
	// stretch_l2 >= 1, and 1 only for a perfect map).
	g := total3 > 0 ? math.sqrt(total_uv / total3) : 1

	sum_l2: f32
	for t in 0 ..< n {
		// Degenerate in 3D (a millionth of the average area or less): nothing to
		// measure; such slivers only give numerical noise.
		if area3[t] <= 1e-6 * total3 / f32(max(n, 1)) do continue
		p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		// Needles (more than 10,000 times longer than wide, e.g. crack
		// fillers in CAD models): their width is far below a texel, so any
		// "stretch" across it can't be seen; only float noise is measured.
		longest := max(linalg.length(p1 - p0), linalg.length(p2 - p1), linalg.length(p0 - p2))
		if 2 * area3[t] / longest < 1e-4 * longest do continue
		q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		if area_uv[t] <= 1e-14 * total_uv {
			// Collapsed in UV: the texture is infinitely stretched over it.
			r.face_heat[t] = 1
			r.stretch_max = max(r.stretch_max, 100)
			sum_l2 += area3[t] * 100 * 100
			continue
		}
		// Triangle in its own plane: p0 at the origin, p1 on the x axis.
		e1, e2 := p1 - p0, p2 - p0
		x := linalg.normalize(e1)
		y := linalg.normalize(linalg.cross(linalg.cross(e1, e2), e1))
		a := [2]f32{linalg.length(e1), 0}
		b := [2]f32{linalg.dot(e2, x), linalg.dot(e2, y)}
		// Jacobian J with J [a b] = [q1-q0 q2-q0], so J = Q P^-1.
		P := matrix[2, 2]f32{a.x, b.x, a.y, b.y}
		Q := matrix[2, 2]f32{(q1.x - q0.x) / g, (q2.x - q0.x) / g, (q1.y - q0.y) / g, (q2.y - q0.y) / g}
		J := Q * linalg.inverse(P)
		s1, s2 := singular_values_2x2(J)
		if s2 < 1e-6 {
			// Collapsed to a line in UV (numerically): capped like a zero-area UV.
			r.face_heat[t] = 1
			r.stretch_max = max(r.stretch_max, 100)
			sum_l2 += area3[t] * 100 * 100
			continue
		}
		// Sander's L2 stretch of the texture on the surface (inverse map).
		l2 := math.sqrt((1 / (s1 * s1) + 1 / (s2 * s2)) / 2)
		sum_l2 += area3[t] * l2 * l2
		stretched, compressed := 1 / s2, s1 // >= 1 each when off
		r.stretch_max = max(r.stretch_max, stretched)
		r.face_heat[t] = stretched >= compressed ? math.log2(stretched) : -math.log2(compressed)
	}
	r.stretch_l2 = total3 > 0 ? math.sqrt(sum_l2 / total3) : 1
	off: f32
	for h, t in r.face_heat do if abs(h) > 0.1375 do off += area3[t] // log2(1.1)
	r.distorted = total3 > 0 ? off / total3 : 0

	// Seams: an edge whose two triangles use different atlas vertices.
	Side :: struct { uva, uvb: u32 } // atlas vertices at the edge's min and max mesh vertex
	first := make(map[[2]u32]Side, context.temp_allocator)
	seams: [dynamic][2]u32
	for t in 0 ..< n do for k in 0 ..< 3 {
		c0, c1 := 3 * t + k, 3 * t + (k + 1) % 3
		va, vb := m.indices[c0], m.indices[c1]
		ua, ub := r.uv_index[c0], r.uv_index[c1]
		if va > vb { va, vb = vb, va; ua, ub = ub, ua }
		key := [2]u32{va, vb}
		if s, found := first[key]; found {
			if s.uva != ua || s.uvb != ub {
				append(&seams, key)
				r.seam_length += linalg.length(m.positions[va] - m.positions[vb])
			}
		} else {
			first[key] = {ua, ub}
		}
	}
	r.seams = seams[:]
}

// Singular values of a 2x2 matrix, largest first.
singular_values_2x2 :: proc(m: matrix[2, 2]f32) -> (s1, s2: f32) {
	a, b, c, d := m[0, 0], m[0, 1], m[1, 0], m[1, 1]
	e, f := (a + d) / 2, (a - d) / 2
	g, h := (c + b) / 2, (c - b) / 2
	q := math.sqrt(e * e + h * h)
	r := math.sqrt(f * f + g * g)
	return q + r, abs(q - r)
}
