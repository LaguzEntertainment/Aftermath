package ozone

// The model OzoneUV works on: Aftermath's model.Scene (welded geometry,
// materials with their base colour textures, objects, the file's polygons),
// loaded by model.load. FBX comes from aftermath:model/fbx, which registers
// itself.

import "core:fmt"
import "core:math/linalg"

import "core:strings"
import "aftermath:mesh"
import "aftermath:model"
import _ "aftermath:model/fbx"

Mesh :: model.Scene

mesh_destroy :: model.scene_destroy

triangle_count :: proc(m: Mesh) -> int { return len(m.indices) / 3 }

mesh_load_error: string // why the last load failed (static or temp-allocated text)
mesh_load_welded: int   // vertices the last load merged to close cracks (weld_cracks)

mesh_load :: proc(path: string) -> (m: Mesh, ok: bool) {
	err: model.Error
	detail: string
	m, err, detail = model.load(path)
	if err != .None {
		mesh_load_error = detail
		if err == .Unsupported do mesh_load_error = fmt.tprintf("%s (OzoneUV reads .obj, .gltf, .glb, .fbx, .dae, .abc itself)", detail)
		return {}, false
	}
	mesh_load_welded = m.welded
	return m, true
}

// Does any material have a base colour texture?
mesh_has_texture :: proc(m: Mesh) -> bool {
	for mat in m.materials do if mat.image.w > 0 do return true
	return false
}

// Builds a model from unwelded corners: positions per corner are merged when
// they are bitwise equal (-0 and +0 alike).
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

// The OBJ "usemtl" material named `name`, added if new (tests build models
// with named materials this way).
obj_material :: proc(names: ^map[string]i32, m: ^Mesh, name: string) -> i32 {
	if id, found := names[name]; found do return id
	id := i32(len(names))
	names[strings.clone(name)] = id
	append(&m.materials, model.Material{name = strings.clone(name), base_color = 1})
	return id
}

compute_smooth_normals :: proc(m: ^Mesh) { mesh.compute_smooth_normals(&m.mesh) }
face_normal :: proc(m: Mesh, t: int) -> [3]f32 { return mesh.face_normal(m.mesh, t) }
mesh_bounds :: proc(m: Mesh) -> (lo, hi: [3]f32) { return mesh.bounds(m.mesh) }

// Closes cracks: open borders that run along each other, in opposite
// directions, within 1e-5 of the model's size (vertices duplicated with a
// little float noise, so they didn't weld bitwise: a closed sphere then
// looks open). Only such edge pairs are joined: two parts that merely touch
// keep their own vertices. Returns the number of vertices merged away.
weld_cracks :: proc(m: ^Mesh) -> (merged: int) { return mesh.weld_cracks(&m.mesh) }

// ---------------------------------------------------------------------------
// Test meshes (selftest, --make-test)

// A UV sphere-like closed surface: subdivided cube projected onto a sphere.
make_test_sphere :: proc(n: int, radius: f32 = 1) -> Mesh {
	m := make_test_cube(n)
	for &p in m.positions do p = linalg.normalize(p) * radius
	compute_smooth_normals(&m)
	return m
}

// A cube with each face split into n x n quads; shared edges are welded.
make_test_cube :: proc(n: int) -> Mesh {
	b: Builder
	defer delete(b.index)
	axes := [6][3][3]f32{
		{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}, {{-1, 0, 0}, {0, 1, 0}, {0, 0, -1}},
		{{0, 1, 0}, {0, 0, 1}, {1, 0, 0}}, {{0, -1, 0}, {0, 0, 1}, {-1, 0, 0}},
		{{0, 0, 1}, {1, 0, 0}, {0, 1, 0}}, {{0, 0, -1}, {1, 0, 0}, {0, -1, 0}},
	}
	for ax in axes {
		normal, u, v := ax[0], ax[1], ax[2]
		pt :: proc(normal, u, v: [3]f32, i, j, n: int) -> [3]f32 {
			// (2i - n) / n: exactly the negative of the mirrored index, so points
			// shared by two cube faces get identical bits and weld.
			s := f32(2 * i - n) / f32(n)
			t := f32(2 * j - n) / f32(n)
			return normal + u * s + v * t
		}
		for i in 0 ..< n do for j in 0 ..< n {
			p00, p10 := pt(normal, u, v, i, j, n), pt(normal, u, v, i + 1, j, n)
			p01, p11 := pt(normal, u, v, i, j + 1, n), pt(normal, u, v, i + 1, j + 1, n)
			for p in ([6][3]f32{p00, p10, p11, p00, p11, p01}) do append(&b.mesh.indices, builder_add(&b, p))
		}
	}
	// Faces must face outwards: flip any triangle whose normal points inwards.
	for t in 0 ..< len(b.mesh.indices) / 3 {
		i := b.mesh.indices[3 * t:][:3]
		a, bb, c := b.mesh.positions[i[0]], b.mesh.positions[i[1]], b.mesh.positions[i[2]]
		if linalg.dot(linalg.cross(bb - a, c - a), a + bb + c) < 0 do i[1], i[2] = i[2], i[1]
	}
	for t in 0 ..< len(b.mesh.indices) / 3 {
		n := face_normal(b.mesh, t)
		for _ in 0 ..< 3 do append(&b.mesh.normals, n)
	}
	return b.mesh
}
