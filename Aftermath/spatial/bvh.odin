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
