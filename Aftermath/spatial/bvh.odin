package spatial

// Bounding volume hierarchy over a mesh's triangles: ray casts (picking,
// visibility) and occlusion tests (ambient occlusion). Median-of-centroid
// splits, at most 4 triangles per leaf. Deterministic: the build uses no
// threads and no randomness.
//
// Taken from OzoneUV's ao.odin, where it serves the AO bake, hidden faces
// and the seam brush.

import "core:math/linalg"
import "aftermath:mesh"

Bvh_Node :: struct {
	lo, hi: [3]f32,
	first:  i32, // leaf: first triangle (in `order`); inner: left child
	count:  i32, // leaf: triangle count; inner: 0 (right child = left + 1)
}

// Refers to the mesh it was built from: keep that mesh alive and unchanged.
Bvh :: struct {
	nodes: [dynamic]Bvh_Node,
	order: []i32, // triangles, grouped by leaf
	m:     mesh.Mesh,
}

bvh_build :: proc(m: mesh.Mesh, allocator := context.allocator) -> (b: Bvh) {
	nt := mesh.triangle_count(m)
	b.m = m
	b.order = make([]i32, nt, allocator)
	b.nodes = make([dynamic]Bvh_Node, allocator)
	centre := make([][3]f32, nt, context.temp_allocator)
	for t in 0 ..< nt {
		b.order[t] = i32(t)
		centre[t] = mesh.face_centre(m, t)
	}
	Task :: struct { node, first, count: i32 }
	append(&b.nodes, Bvh_Node{})
	stack := make([dynamic]Task, context.temp_allocator)
	append(&stack, Task{0, 0, i32(nt)})
	for len(stack) > 0 {
		task := pop(&stack)
		lo := [3]f32{max(f32), max(f32), max(f32)}
		hi := -lo
		clo, chi := lo, hi
		for i in task.first ..< task.first + task.count {
			t := b.order[i]
			for k in 0 ..< 3 {
				p := mesh.corner(m, int(t), k)
				lo = linalg.min(lo, p)
				hi = linalg.max(hi, p)
			}
			clo = linalg.min(clo, centre[t])
			chi = linalg.max(chi, centre[t])
		}
		node := &b.nodes[task.node]
		node.lo, node.hi = lo, hi
		ext := chi - clo
		axis := ext.x > ext.y && ext.x > ext.z ? 0 : ext.y > ext.z ? 1 : 2
		if task.count <= 4 || ext[axis] <= 0 {
			node.first, node.count = task.first, task.count
			continue
		}
		mid := (clo[axis] + chi[axis]) / 2
		i, j := task.first, task.first + task.count - 1
		for i <= j {
			if centre[b.order[i]][axis] < mid do i += 1
			else { b.order[i], b.order[j] = b.order[j], b.order[i]; j -= 1 }
		}
		left_count := i - task.first
		if left_count == 0 || left_count == task.count do left_count = task.count / 2
		left := i32(len(b.nodes))
		node.first, node.count = left, 0
		append(&b.nodes, Bvh_Node{}, Bvh_Node{})
		append(&stack, Task{left, task.first, left_count}, Task{left + 1, task.first + left_count, task.count - left_count})
	}
	return
}

bvh_destroy :: proc(b: ^Bvh) {
	delete(b.nodes)
	delete(b.order)
	b^ = {}
}

// Möller-Trumbore: distance along the ray, or ok = false. Triangles whose
// determinant is below min_det count as parallel to the ray. raycast and
// occluded use different limits (1e-20 and 1e-12), as in OzoneUV where they
// came from: its seams depend on both, bit for bit.
@(private = "file")
ray_triangle :: #force_inline proc(m: mesh.Mesh, tri: int, origin, dir: [3]f32, min_det: f32) -> (t: f32, ok: bool) {
	p0 := mesh.corner(m, tri, 0)
	e1 := mesh.corner(m, tri, 1) - p0
	e2 := mesh.corner(m, tri, 2) - p0
	pv := linalg.cross(dir, e2)
	det := linalg.dot(e1, pv)
	if abs(det) < min_det do return
	id := 1 / det
	tv := origin - p0
	u := linalg.dot(tv, pv) * id
	if u < 0 || u > 1 do return
	qv := linalg.cross(tv, e1)
	v := linalg.dot(dir, qv) * id
	if v < 0 || u + v > 1 do return
	t = linalg.dot(e2, qv) * id
	return t, t > 0
}

// Closest hit along a ray: distance and triangle, ok = false if none.
// `skip`: a triangle to ignore (e.g. the one the ray starts on).
raycast :: proc(b: ^Bvh, origin, dir: [3]f32, skip := -1) -> (t: f32, face: int, ok: bool) {
	if len(b.nodes) == 0 do return 0, -1, false
	inv := [3]f32{1 / dir.x, 1 / dir.y, 1 / dir.z}
	best := max(f32)
	face = -1
	stack: [64]i32
	stack[0] = 0
	sp := 1
	for sp > 0 {
		sp -= 1
		node := b.nodes[stack[sp]]
		t0 := (node.lo - origin) * inv
		t1 := (node.hi - origin) * inv
		tmin := linalg.max(linalg.min(t0, t1))
		tmax := linalg.min(linalg.max(t0, t1))
		if tmax < max(tmin, 0) || tmin > best do continue
		if node.count == 0 {
			if sp + 2 > len(stack) do continue
			stack[sp] = node.first
			stack[sp + 1] = node.first + 1
			sp += 2
			continue
		}
		for i in node.first ..< node.first + node.count {
			tri := int(b.order[i])
			if tri == skip do continue
			if hit, hit_ok := ray_triangle(b.m, tri, origin, dir, 1e-20); hit_ok && hit < best { best = hit; face = tri }
		}
	}
	return best, face, face >= 0
}

// Does the ray hit any triangle before t_max?
occluded :: proc(b: ^Bvh, origin, dir: [3]f32, t_max: f32) -> bool {
	if len(b.nodes) == 0 do return false
	inv := [3]f32{1 / dir.x, 1 / dir.y, 1 / dir.z}
	stack: [64]i32
	stack[0] = 0
	sp := 1
	for sp > 0 {
		sp -= 1
		node := b.nodes[stack[sp]]
		t0 := (node.lo - origin) * inv
		t1 := (node.hi - origin) * inv
		tmin := linalg.max(linalg.min(t0, t1))
		tmax := linalg.min(linalg.max(t0, t1))
		if tmax < max(tmin, 0) || tmin > t_max do continue
		if node.count == 0 {
			if sp + 2 > len(stack) do continue
			stack[sp] = node.first
			stack[sp + 1] = node.first + 1
			sp += 2
			continue
		}
		for i in node.first ..< node.first + node.count {
			if hit, ok := ray_triangle(b.m, int(b.order[i]), origin, dir, 1e-12); ok && hit < t_max do return true
		}
	}
	return false
}

// The closest point of triangle `tri` to p, with its barycentric weights
// (Ericson, "Real-Time Collision Detection", 5.1.5).
closest_on_triangle :: proc(m: mesh.Mesh, tri: int, p: [3]f32) -> (q: [3]f32, bary: [3]f32) {
	a, b, c := mesh.corner(m, tri, 0), mesh.corner(m, tri, 1), mesh.corner(m, tri, 2)
	ab, ac, ap := b - a, c - a, p - a
	d1, d2 := linalg.dot(ab, ap), linalg.dot(ac, ap)
	if d1 <= 0 && d2 <= 0 do return a, {1, 0, 0}
	bp := p - b
	d3, d4 := linalg.dot(ab, bp), linalg.dot(ac, bp)
	if d3 >= 0 && d4 <= d3 do return b, {0, 1, 0}
	vc := d1 * d4 - d3 * d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 {
		v := d1 / (d1 - d3)
		return a + v * ab, {1 - v, v, 0}
	}
	cp := p - c
	d5, d6 := linalg.dot(ab, cp), linalg.dot(ac, cp)
	if d6 >= 0 && d5 <= d6 do return c, {0, 0, 1}
	vb := d5 * d2 - d1 * d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 {
		w := d2 / (d2 - d6)
		return a + w * ac, {1 - w, 0, w}
	}
	va := d3 * d6 - d5 * d4
	if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 {
		w := (d4 - d3) / ((d4 - d3) + (d5 - d6))
		return b + w * (c - b), {0, 1 - w, w}
	}
	denom := 1 / (va + vb + vc)
	v, w := vb * denom, vc * denom
	return a + ab * v + ac * w, {1 - v - w, v, w}
}

Closest :: struct {
	point: [3]f32,
	bary:  [3]f32, // weights of the triangle's corners 0, 1, 2
	face:  int,    // -1: none found
	dist2: f32,    // squared distance
}

// The closest point of the mesh to p. `facing`: if not zero, triangles whose
// normal points away from it (dot <= 0) are skipped, so a point near two
// sheets of a thin part finds the sheet facing the same way. `max_dist2`:
// nothing farther is looked at. Ties go to the lower triangle in the
// traversal: the same answer on every run. `group`, `want`: if group is
// given (one number per triangle), only triangles of group `want` count.
closest_point :: proc(b: ^Bvh, p: [3]f32, facing := [3]f32{}, max_dist2 := max(f32), group: []i32 = nil, want: i32 = 0) -> (c: Closest) {
	c.face = -1
	c.dist2 = max_dist2
	if len(b.nodes) == 0 do return
	use_facing := facing != {}
	box_d2 :: #force_inline proc(n: Bvh_Node, p: [3]f32) -> f32 {
		d := linalg.max(linalg.max(n.lo - p, p - n.hi), [3]f32{})
		return linalg.dot(d, d)
	}
	stack: [64]i32
	stack[0] = 0
	sp := 1
	for sp > 0 {
		sp -= 1
		node := b.nodes[stack[sp]]
		if box_d2(node, p) >= c.dist2 do continue
		if node.count == 0 {
			if sp + 2 > len(stack) do continue
			l, r := node.first, node.first + 1
			// The nearer child is looked at first (pushed last).
			if box_d2(b.nodes[l], p) <= box_d2(b.nodes[r], p) { stack[sp] = r; stack[sp + 1] = l } else { stack[sp] = l; stack[sp + 1] = r }
			sp += 2
			continue
		}
		for i in node.first ..< node.first + node.count {
			tri := int(b.order[i])
			if group != nil && group[tri] != want do continue
			if use_facing {
				n := linalg.cross(mesh.corner(b.m, tri, 1) - mesh.corner(b.m, tri, 0), mesh.corner(b.m, tri, 2) - mesh.corner(b.m, tri, 0))
				if linalg.dot(n, facing) <= 0 do continue
			}
			q, bary := closest_on_triangle(b.m, tri, p)
			d := q - p
			if d2 := linalg.dot(d, d); d2 < c.dist2 { c = {q, bary, tri, d2} }
		}
	}
	return
}
