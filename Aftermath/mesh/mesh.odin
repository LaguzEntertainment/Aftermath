package mesh

// Triangle meshes: the geometry every tool shares. Positions are welded (one
// per distinct position); normals and UVs are per corner, so hard edges and
// UV seams survive welding. What a file brings besides geometry (objects,
// materials, textures) lives in package io (io.Scene), and what a tool adds
// (seams, labels, charts) lives in the tool as arrays indexed by face or
// vertex.
//
// Taken from OzoneUV's mesh.odin (type, welding, normals, weld_cracks);
// OzoneUV switches to this package in the migration (DESIGN.md §12).

import "core:math"
import "core:math/linalg"

Mesh :: struct {
	positions:     [dynamic][3]f32, // welded: one per distinct position
	indices:       [dynamic]u32,    // 3 per triangle, into positions
	normals:       [dynamic][3]f32, // per corner (len == len(indices)); empty: none
	uvs:           [dynamic][2]f32, // per corner, v = 0 at the bottom of the image (OBJ, OpenGL); empty: none
	face_material: [dynamic]i32,    // per triangle: index into the scene's materials (-1: none); empty: none
}

destroy :: proc(m: ^Mesh) {
	delete(m.positions)
	delete(m.indices)
	delete(m.normals)
	delete(m.uvs)
	delete(m.face_material)
	m^ = {}
}

triangle_count :: proc(m: Mesh) -> int { return len(m.indices) / 3 }

corner :: #force_inline proc(m: Mesh, t, k: int) -> [3]f32 { return m.positions[m.indices[3 * t + k]] }

face_normal :: proc(m: Mesh, t: int) -> [3]f32 {
	a, b, c := corner(m, t, 0), corner(m, t, 1), corner(m, t, 2)
	return linalg.normalize0(linalg.cross(b - a, c - a))
}

face_area :: proc(m: Mesh, t: int) -> f32 {
	a, b, c := corner(m, t, 0), corner(m, t, 1), corner(m, t, 2)
	return linalg.length(linalg.cross(b - a, c - a)) / 2
}

face_centre :: proc(m: Mesh, t: int) -> [3]f32 {
	return (corner(m, t, 0) + corner(m, t, 1) + corner(m, t, 2)) / 3
}

bounds :: proc(m: Mesh) -> (lo, hi: [3]f32) {
	lo, hi = math.F32_MAX, -math.F32_MAX
	for p in m.positions { lo = linalg.min(lo, p); hi = linalg.max(hi, p) }
	return
}

// Area-weighted smooth normals, one per corner.
compute_smooth_normals :: proc(m: ^Mesh) {
	acc := make([][3]f32, len(m.positions))
	defer delete(acc)
	for t in 0 ..< triangle_count(m^) {
		a, b, c := corner(m^, t, 0), corner(m^, t, 1), corner(m^, t, 2)
		n := linalg.cross(b - a, c - a) // length = 2 * area
		for k in 0 ..< 3 do acc[m.indices[3 * t + k]] += n
	}
	clear(&m.normals)
	for v in m.indices do append(&m.normals, linalg.normalize0(acc[v]))
}

// ---------------------------------------------------------------------------
// Welding

// Builds a mesh from unwelded corners: positions are merged when they are
// bitwise equal (-0 and +0 count as equal).
Builder :: struct {
	mesh:  Mesh,
	index: map[[3]f32]u32,
}

builder_add :: proc(b: ^Builder, p: [3]f32) -> u32 {
	key := p
	for &k in key do if k == 0 do k = 0
	if i, found := b.index[key]; found do return i
	i := u32(len(b.mesh.positions))
	append(&b.mesh.positions, p)
	b.index[key] = i
	return i
}

builder_destroy :: proc(b: ^Builder) {
	delete(b.index)
}

// Closes cracks: open borders that run along each other, in opposite
// directions, within 1e-5 of the model's size (vertices duplicated with a
// little float noise, so they didn't weld bitwise: a closed sphere then
// looks open). Only such edge pairs are joined: two parts that merely touch
// keep their own vertices. Returns the number of vertices merged away.
// Deterministic: union-find always keeps the smallest index as the root.
weld_cracks :: proc(m: ^Mesh) -> (merged: int) {
	nf := triangle_count(m^)
	nv := len(m.positions)
	if nf == 0 do return
	lo, hi := bounds(m^)
	tol := 1e-5 * f64(linalg.length(hi - lo))
	if tol <= 0 do return
	uses := make(map[[2]u32]int, 3 * nf / 2, context.temp_allocator)
	for c in 0 ..< 3 * nf {
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		uses[{min(a, b), max(a, b)}] += 1
	}
	border := make(map[[2]u32]bool, 64, context.temp_allocator) // directed, as the triangle runs
	for c in 0 ..< 3 * nf {
		a, b := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		if uses[{min(a, b), max(a, b)}] == 1 do border[{a, b}] = true
	}
	if len(border) == 0 do return
	key :: proc(p: [3]f32, tol: f64) -> [3]i64 { return {i64(math.floor(f64(p.x) / tol)), i64(math.floor(f64(p.y) / tol)), i64(math.floor(f64(p.z) / tol))} }
	grid := make(map[[3]i64][dynamic]u32, 2 * len(border), context.temp_allocator)
	on_border := make(map[u32]bool, 2 * len(border), context.temp_allocator)
	for e in border do for v in e do if !(v in on_border) {
		on_border[v] = true
		k := key(m.positions[v], tol)
		if !(k in grid) do grid[k] = make([dynamic]u32, context.temp_allocator)
		append(&grid[k], v)
	}
	near :: proc(m: ^Mesh, grid: ^map[[3]i64][dynamic]u32, v: u32, tol: f64, out: ^[dynamic]u32) {
		clear(out)
		p := m.positions[v]
		k := key(p, tol)
		for dx in -1 ..= 1 do for dy in -1 ..= 1 do for dz in -1 ..= 1 {
			if list, ok := grid[{k.x + i64(dx), k.y + i64(dy), k.z + i64(dz)}]; ok do for w in list {
				if w != v && f64(linalg.length(m.positions[w] - p)) <= tol do append(out, w)
			}
		}
	}
	parent := make([]u32, nv, context.temp_allocator)
	for &p, i in parent do p = u32(i)
	find :: proc(parent: []u32, x: u32) -> u32 { x := x; for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
	na := make([dynamic]u32, context.temp_allocator)
	nb := make([dynamic]u32, context.temp_allocator)
	for e in border {
		a, b := e[0], e[1]
		if f64(linalg.length(m.positions[a] - m.positions[b])) <= 2 * tol do continue // shorter than the tolerance: ambiguous
		near(m, &grid, a, tol, &na)
		near(m, &grid, b, tol, &nb)
		for c in nb do for d in na {
			partner := [2]u32{c, d}
			if !(partner in border) do continue
			ra, rd := find(parent, a), find(parent, d)
			if ra != rd do parent[max(ra, rd)] = min(ra, rd)
			rb, rc := find(parent, b), find(parent, c)
			if rb != rc do parent[max(rb, rc)] = min(rb, rc)
		}
	}
	for t in 0 ..< nf {
		r0, r1, r2 := find(parent, m.indices[3 * t]), find(parent, m.indices[3 * t + 1]), find(parent, m.indices[3 * t + 2])
		if r0 == r1 || r1 == r2 || r0 == r2 do return 0 // a sliver thinner than the tolerance: leave the mesh as it is
	}
	new_id := make([]i32, nv, context.temp_allocator)
	for &x in new_id do x = -1
	positions := make([dynamic][3]f32, 0, nv)
	for v in 0 ..< nv {
		r := find(parent, u32(v))
		if new_id[r] < 0 { new_id[r] = i32(len(positions)); append(&positions, m.positions[r]) }
		new_id[v] = new_id[r]
	}
	merged = nv - len(positions)
	if merged == 0 { delete(positions); return }
	for &i in m.indices do i = u32(new_id[i])
	delete(m.positions)
	m.positions = positions
	return
}

// ---------------------------------------------------------------------------
// Pieces

// The faces with keep[f] == true as a mesh of their own: vertices renumbered
// in order of first use, per-corner attributes copied. Also returns, per new
// vertex, the vertex it came from.
extract :: proc(m: Mesh, keep: []bool, allocator := context.allocator) -> (out: Mesh, from_vertex: []u32) {
	context.allocator = allocator
	nf := triangle_count(m)
	new_id := make([]i32, len(m.positions), context.temp_allocator)
	for &x in new_id do x = -1
	src := make([dynamic]u32)
	for t in 0 ..< nf do if keep[t] {
		for k in 0 ..< 3 {
			c := 3 * t + k
			v := m.indices[c]
			if new_id[v] < 0 {
				new_id[v] = i32(len(out.positions))
				append(&out.positions, m.positions[v])
				append(&src, v)
			}
			append(&out.indices, u32(new_id[v]))
			if len(m.normals) == len(m.indices) do append(&out.normals, m.normals[c])
			if len(m.uvs) == len(m.indices) do append(&out.uvs, m.uvs[c])
		}
		if len(m.face_material) == nf do append(&out.face_material, m.face_material[t])
	}
	return out, src[:]
}
