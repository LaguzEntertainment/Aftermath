package bake

// Ambient occlusion per vertex (taken from OzoneUV's ao.odin, where it says
// where a seam would be seen): the share of a cosine-weighted hemisphere of
// rays that leave the surface without hitting it within a quarter of the
// model's size, optionally times a facing term that counts surfaces turned
// to the ground as less visible.
//
// Deterministic: fixed Hammersley directions, turned by a per-vertex angle
// from a hash of the vertex index; every vertex is computed on its own, so
// the thread count changes nothing.

import "core:math"
import "core:math/linalg"
import "core:os"
import "core:thread"
import "aftermath:mesh"
import "aftermath:spatial"

AO_RAYS :: 48

// Per vertex 0..1 (1: in plain view). `up`: zero for plain AO, or the up
// direction to also dim surfaces facing down (down to 0.55). `threads`: 0
// for one per core.
vertex_visibility :: proc(m: mesh.Mesh, up: [3]f32 = {}, threads := 0, allocator := context.allocator) -> []f32 {
	nv := len(m.positions)
	vis := make([]f32, nv, allocator)
	if nv == 0 || mesh.triangle_count(m) == 0 do return vis
	normal := make([][3]f32, nv, context.temp_allocator)
	for t in 0 ..< mesh.triangle_count(m) {
		a, b, c := mesh.corner(m, t, 0), mesh.corner(m, t, 1), mesh.corner(m, t, 2)
		n := linalg.cross(b - a, c - a)
		for k in 0 ..< 3 do normal[m.indices[3 * t + k]] += n
	}
	for &n in normal do n = linalg.normalize0(n)
	lo, hi := mesh.bounds(m)
	radius := 0.25 * linalg.length(hi - lo) // local occlusion only
	eps := 1e-4 * linalg.length(hi - lo)
	bvh := spatial.bvh_build(m)
	defer spatial.bvh_destroy(&bvh)

	// Cosine-weighted Hammersley directions in a local frame (z = normal).
	dirs: [AO_RAYS][3]f32
	for i in 0 ..< AO_RAYS {
		u1 := (f32(i) + 0.5) / AO_RAYS
		bits := u32(i)
		bits = (bits << 16) | (bits >> 16)
		bits = ((bits & 0x55555555) << 1) | ((bits & 0xAAAAAAAA) >> 1)
		bits = ((bits & 0x33333333) << 2) | ((bits & 0xCCCCCCCC) >> 2)
		bits = ((bits & 0x0F0F0F0F) << 4) | ((bits & 0xF0F0F0F0) >> 4)
		bits = ((bits & 0x00FF00FF) << 8) | ((bits & 0xFF00FF00) >> 8)
		u2 := f32(bits) / 4294967296.0
		r := math.sqrt(u1)
		phi := 2 * math.PI * u2
		dirs[i] = {r * math.cos(phi), r * math.sin(phi), math.sqrt(max(0, 1 - u1))}
	}
	Job :: struct {
		bvh:         ^spatial.Bvh,
		m:           mesh.Mesh,
		normal:      [][3]f32,
		vis:         []f32,
		dirs:        ^[AO_RAYS][3]f32,
		up:          [3]f32,
		radius, eps: f32,
		begin, end:  int,
	}
	run :: proc(j: ^Job) {
		for v in j.begin ..< j.end {
			n := j.normal[v]
			if n == {} { j.vis[v] = 1; continue }
			// Frame around n, turned by a per-vertex angle (no banding).
			t := linalg.normalize(abs(n.x) < 0.9 ? linalg.cross(n, [3]f32{1, 0, 0}) : linalg.cross(n, [3]f32{0, 1, 0}))
			b := linalg.cross(n, t)
			h := u32(v) * 2654435761
			ang := f32(h >> 8) / f32(1 << 24) * 2 * math.PI
			ca, sa := math.cos(ang), math.sin(ang)
			t, b = t * ca + b * sa, b * ca - t * sa
			origin := j.m.positions[v] + n * j.eps
			open := 0
			for d in j.dirs {
				dir := t * d.x + b * d.y + n * d.z
				if !spatial.occluded(j.bvh, origin, dir, j.radius) do open += 1
			}
			ao := f32(open) / AO_RAYS
			facing: f32 = 1
			if j.up != {} do facing = 0.55 + 0.45 * clamp(linalg.dot(n, linalg.normalize(j.up)) + 1, 0, 1)
			j.vis[v] = ao * facing
		}
	}
	workers := clamp(threads > 0 ? threads : os.get_processor_core_count(), 1, 32)
	jobs := make([]Job, workers, context.temp_allocator)
	pool := make([]^thread.Thread, workers, context.temp_allocator)
	for i in 0 ..< workers do jobs[i] = {&bvh, m, normal, vis, &dirs, up, radius, eps, nv * i / workers, nv * (i + 1) / workers}
	for i in 1 ..< workers do pool[i] = thread.create_and_start_with_poly_data(&jobs[i], run)
	run(&jobs[0])
	for i in 1 ..< workers { thread.join(pool[i]); thread.destroy(pool[i]) }
	return vis
}
