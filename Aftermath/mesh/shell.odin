package mesh

// Shells: an open surface (a garment's outside, a leaf, a cape) given
// thickness, so it is a closed solid of its own.

import "core:math"
import "core:math/linalg"

// Angle-weighted vertex normals (the angle of each triangle at the vertex
// weights its normal), so a fan of thin triangles does not tilt the normal.
// Zero where the faces cancel out.
vertex_normals :: proc(m: Mesh, allocator := context.allocator) -> [][3]f32 {
	acc := make([][3]f32, len(m.positions), allocator)
	for t in 0 ..< triangle_count(m) {
		n := face_normal(m, t)
		for k in 0 ..< 3 {
			p := corner(m, t, k)
			e1 := linalg.normalize0(corner(m, t, (k + 1) % 3) - p)
			e2 := linalg.normalize0(corner(m, t, (k + 2) % 3) - p)
			angle := math.acos(clamp(linalg.dot(e1, e2), -1, 1))
			acc[m.indices[3 * t + k]] += angle * n
		}
	}
	for &n in acc do n = linalg.normalize0(n)
	return acc
}

Solidify_Report :: struct {
	rim_edges: int, // border edges that got a rim
	clamped:   int, // vertices whose offset the even-thickness correction would have more than doubled
}

// `m` with thickness: the surface itself, a copy of it moved `thickness`
// against its normals (negative: along them) with the faces turned round,
// and a rim of two triangles on every border edge joining the two. Most
// offsets are `thickness` along the vertex normal, made longer where the
// surface bends so the walls stay `thickness` apart (at most twice as
// long). A closed `m` gives two nested closed surfaces.
//
// Vertices: m's, then their copies in the same order (v + len(m.positions)).
// Faces: m's, then the copies in the same order, then the rims. The inside
// and the rims keep the UVs and material of the face they come from; given
// normals are turned round on the inside, and the rims get flat ones.
solidify :: proc(m: Mesh, thickness: f32, allocator := context.allocator) -> (out: Mesh, report: Solidify_Report) {
	context.allocator = allocator
	nv := len(m.positions)
	nf := triangle_count(m)
	has_uv := len(m.uvs) == len(m.indices)
	has_n := len(m.normals) == len(m.indices)
	has_mat := len(m.face_material) == nf

	// Each vertex's offset: the even-thickness factor is 1 / the smallest
	// cosine between its normal and its faces' normals.
	vn := vertex_normals(m, context.temp_allocator)
	min_cos := make([]f32, nv, context.temp_allocator)
	for &c in min_cos do c = 1
	for t in 0 ..< nf {
		fn := face_normal(m, t)
		for k in 0 ..< 3 {
			v := m.indices[3 * t + k]
			min_cos[v] = min(min_cos[v], linalg.dot(vn[v], fn))
		}
	}
	reserve(&out.positions, 2 * nv)
	for p in m.positions do append(&out.positions, p)
	for p, v in m.positions {
		factor := f32(1)
		if min_cos[v] < 0.5 { factor = 2; report.clamped += 1 }
		else do factor = 1 / min_cos[v]
		append(&out.positions, p - vn[v] * thickness * factor)
	}

	// The outside, then the inside turned round (corners 0, 2, 1).
	for i in m.indices do append(&out.indices, i)
	for t in 0 ..< nf do append(&out.indices, m.indices[3 * t] + u32(nv), m.indices[3 * t + 2] + u32(nv), m.indices[3 * t + 1] + u32(nv))
	if has_uv {
		for uv in m.uvs do append(&out.uvs, uv)
		for t in 0 ..< nf do append(&out.uvs, m.uvs[3 * t], m.uvs[3 * t + 2], m.uvs[3 * t + 1])
	}
	if has_n {
		for n in m.normals do append(&out.normals, n)
		for t in 0 ..< nf do append(&out.normals, -m.normals[3 * t], -m.normals[3 * t + 2], -m.normals[3 * t + 1])
	}
	if has_mat {
		for x in m.face_material do append(&out.face_material, x)
		for x in m.face_material do append(&out.face_material, x)
	}

	// Border edges: directed edges a->b of a face with no face running b->a.
	directed := make(map[[2]u32]bool, 3 * nf, context.temp_allocator)
	for c in 0 ..< 3 * nf do directed[{m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]}] = true
	for c in 0 ..< 3 * nf {
		t := c / 3
		cb := c - c % 3 + (c + 1) % 3
		a, b := m.indices[c], m.indices[cb]
		if a == b || ([2]u32{b, a} in directed) do continue
		a2, b2 := a + u32(nv), b + u32(nv)
		// (b, a, a') and (b, a', b'): the outside's a->b is matched by b->a,
		// the inside's b'->a' by a'->b'.
		append(&out.indices, b, a, a2, b, a2, b2)
		if has_uv {
			ua, ub := m.uvs[c], m.uvs[cb]
			append(&out.uvs, ub, ua, ua, ub, ua, ub)
		}
		if has_n {
			n := linalg.normalize0(linalg.cross(out.positions[a] - out.positions[b], out.positions[a2] - out.positions[b]))
			for _ in 0 ..< 6 do append(&out.normals, n)
		}
		if has_mat do append(&out.face_material, m.face_material[t], m.face_material[t])
		report.rim_edges += 1
	}

	// Moved along the normals, m is the inner wall: turn everything round
	// so the solid's normals point out.
	if thickness < 0 {
		for t in 0 ..< triangle_count(out) {
			out.indices[3 * t + 1], out.indices[3 * t + 2] = out.indices[3 * t + 2], out.indices[3 * t + 1]
			if has_uv do out.uvs[3 * t + 1], out.uvs[3 * t + 2] = out.uvs[3 * t + 2], out.uvs[3 * t + 1]
			if has_n do out.normals[3 * t + 1], out.normals[3 * t + 2] = out.normals[3 * t + 2], out.normals[3 * t + 1]
		}
		for &n in out.normals do n = -n
	}
	return
}

// The volume a closed, consistently wound surface encloses (positive when
// its normals point out).
signed_volume :: proc(m: Mesh) -> f64 {
	v: f64
	for t in 0 ..< triangle_count(m) {
		a, b, c := corner(m, t, 0), corner(m, t, 1), corner(m, t, 2)
		v += f64(linalg.dot(a, linalg.cross(b, c)))
	}
	return v / 6
}
