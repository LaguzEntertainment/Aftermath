package spatial

// Hidden faces: faces that lie against another surface and can never be
// seen, such as the bottom of a letter sitting on a dial, or the underside
// of a part glued onto a body. Found by short-range occlusion: from just
// above the face, rays in a fixed set of directions over its hemisphere
// (cosine-weighted, as for ambient occlusion in bake/ao.odin) hit something
// within 1% of the model's size. A face counts as hidden if 90% of them do.
// That is contact, not merely facing down: the underside of a model is
// still visible from below.
//
// hidden_borders gives the edges between hidden and visible faces, e.g. as
// seams (OzoneUV gives hidden areas charts of their own and shrinks them).

import "core:math"
import "core:log"
import "core:math/linalg"
import "aftermath:mesh"

// Per triangle: hidden (in contact with another surface).
hidden_faces :: proc(m: mesh.Mesh) -> []bool {
	nf := mesh.triangle_count(m)
	if nf == 0 do return nil
	lo, hi := mesh.bounds(m)
	size := linalg.length(hi - lo)
	reach := 0.01 * size
	gap := 0.002 * size // a face this close to a surface facing it (in contact) is covered
	lift := 1e-4 * size
	b := bvh_build(m)
	defer bvh_destroy(&b)
	// Fixed directions in the hemisphere around +z (Hammersley, cosine-weighted).
	RAYS :: 16
	dirs: [RAYS][3]f32
	for i in 0 ..< RAYS {
		u := (f32(i) + 0.5) / RAYS
		v: f32
		bits := u32(i)
		bits = (bits << 16) | (bits >> 16)
		bits = ((bits & 0x55555555) << 1) | ((bits & 0xAAAAAAAA) >> 1)
		bits = ((bits & 0x33333333) << 2) | ((bits & 0xCCCCCCCC) >> 2)
		bits = ((bits & 0x0F0F0F0F) << 4) | ((bits & 0xF0F0F0F0) >> 4)
		bits = ((bits & 0x00FF00FF) << 8) | ((bits & 0xFF00FF00) >> 8)
		v = f32(bits) * 2.3283064365386963e-10
		r := math.sqrt(u)
		phi := 2 * math.PI * v
		dirs[i] = {r * math.cos(phi), r * math.sin(phi), math.sqrt(max(1 - u, 0))}
	}
	hidden := make([]bool, nf)
	for t in 0 ..< nf {
		p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		n := linalg.normalize0(linalg.cross(p1 - p0, p2 - p0))
		if n == {} do continue
		// Covered: from the centre and from three points near the corners, a ray
		// straight out along the normal hits a surface within the gap that faces
		// back towards it (a letter resting on a dial, a part glued on a body).
		// Or in contact: 90% of the hemisphere rays hit within 1% of the size.
		centre := (p0 + p1 + p2) / 3
		covered := true
		for q in ([4][3]f32{centre, centre + (p0 - centre) * 0.8, centre + (p1 - centre) * 0.8, centre + (p2 - centre) * 0.8}) {
			// From just inside the face, skipping it: a coplanar surface facing back
			// (a letter standing on a floor) is hit at distance ~0.
			dist, face, ok := raycast(&b, q - n * lift, n, t)
			if !ok || dist > gap + lift { covered = false; break }
			h0, h1, h2 := m.positions[m.indices[3 * face]], m.positions[m.indices[3 * face + 1]], m.positions[m.indices[3 * face + 2]]
			if linalg.dot(linalg.normalize0(linalg.cross(h1 - h0, h2 - h0)), n) > -0.5 { covered = false; break }
		}
		if covered { hidden[t] = true; continue }
		helper := abs(n.x) < 0.9 ? [3]f32{1, 0, 0} : [3]f32{0, 1, 0}
		e1 := linalg.normalize(linalg.cross(n, helper))
		e2 := linalg.cross(n, e1)
		origin := (p0 + p1 + p2) / 3 + n * lift
		hits := 0
		for d in dirs {
			dir := e1 * d.x + e2 * d.y + n * d.z
			dist, face, ok := raycast(&b, origin, dir)
			if ok && face != t && dist <= reach do hits += 1
		}
		hidden[t] = hits * 10 >= RAYS * 9
	}
	if debug_logging() {
		c1, c3, c10, nh := 0, 0, 0, 0
		for t in 0 ..< nf {
			if hidden[t] do nh += 1
			p0, p1, p2 := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
			n := linalg.normalize0(linalg.cross(p1 - p0, p2 - p0))
			d, _, ok := raycast(&b, (p0 + p1 + p2) / 3 + n * lift, n)
			if ok && d <= reach do c1 += 1
			if ok && d <= 3 * reach do c3 += 1
			if ok && d <= 10 * reach do c10 += 1
		}
		log.debugf("hidden: %d of %d faces; along the normal a hit within 1x reach: %d, 3x: %d, 10x: %d (reach %.4g)", nh, nf, c1, c3, c10, reach)
	}
	return hidden
}

// Per corner: the border between hidden and visible faces.
hidden_borders :: proc(m: mesh.Mesh, hidden: []bool) -> (cut: []bool, any: bool) {
	nc := len(m.indices)
	cut = make([]bool, nc)
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		k := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[k]
		if !found { first[k] = c; continue }
		if hidden[c / 3] != hidden[o / 3] { cut[c] = true; cut[o] = true; any = true }
	}
	return
}
