package bake

// Colour edges of a model's own texture along its mesh edges (taken from
// OzoneUV's texedges.odin, where they guide seams): per corner, how much of
// its edge runs along a colour edge of the face's texture.

import "core:math"
import "aftermath:bitmap"
import "aftermath:model"

// Per corner: how much of its edge runs along a colour edge of the face's
// texture (0..1), sampled along the edge in the file's own UVs (the texture
// repeats). Edges between two materials get 1. nil when the mesh has no
// texture or no UVs of its own.
texture_edge_strength :: proc(scene: model.Scene, allocator := context.allocator) -> []f32 {
	m := scene.mesh
	if len(m.uvs) != len(m.indices) || len(scene.materials) == 0 || len(m.face_material) != len(m.indices) / 3 do return nil
	Edge_Map :: struct { e: []bool, w, h: int }
	maps := make([]Edge_Map, len(scene.materials), context.temp_allocator)
	any := false
	for mat, i in scene.materials {
		img := mat.image
		if img.w == 0 do continue
		e, w, h := bitmap.canny(img)
		maps[i] = {e, w, h}
		any = true
	}
	defer for mp in maps do delete(mp.e)
	if !any do return nil

	nc := len(m.indices)
	strength := make([]f32, nc, allocator)
	for c in 0 ..< nc {
		f := c / 3
		mat := m.face_material[f]
		if mat < 0 || int(mat) >= len(maps) || maps[mat].w == 0 do continue
		mp := maps[mat]
		a, b := m.uvs[c], m.uvs[c - c % 3 + (c + 1) % 3]
		// Pixel coordinates (row 0 at v = 1), repeating.
		pa := [2]f32{a.x * f32(mp.w), (1 - a.y) * f32(mp.h)}
		pb := [2]f32{b.x * f32(mp.w), (1 - b.y) * f32(mp.h)}
		length := max(abs(pb.x - pa.x), abs(pb.y - pa.y))
		samples := clamp(int(length), 2, 256)
		hits: f32
		for s in 0 ..< samples {
			t := (f32(s) + 0.5) / f32(samples)
			p := pa + (pb - pa) * t
			x := ((int(math.floor(p.x)) % mp.w) + mp.w) % mp.w
			y := ((int(math.floor(p.y)) % mp.h) + mp.h) % mp.h
			// On an edge pixel: 1; next to one: 0.5 (edges are thin, and the
			// mesh edge that lies exactly on the colour edge should win).
			hit: f32 = mp.e[y * mp.w + x] ? 1 : 0
			for dy in -1 ..= 1 do for dx in -1 ..= 1 {
				xx, yy := (x + dx + mp.w) % mp.w, (y + dy + mp.h) % mp.h
				if mp.e[yy * mp.w + xx] do hit = max(hit, 0.5)
			}
			hits += hit
		}
		strength[c] = hits / f32(samples)
	}
	// Both sides of an edge get the stronger value; material borders get 1.
	first := make(map[[2]u32]int, nc / 2, context.temp_allocator)
	for c in 0 ..< nc {
		va, vb := m.indices[c], m.indices[c - c % 3 + (c + 1) % 3]
		key := [2]u32{min(va, vb), max(va, vb)}
		o, found := first[key]
		if !found { first[key] = c; continue }
		s := max(strength[c], strength[o])
		if m.face_material[c / 3] != m.face_material[o / 3] do s = 1
		strength[c], strength[o] = s, s
	}
	return strength
}
