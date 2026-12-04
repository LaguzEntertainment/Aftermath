package uv

import "core:math"
import "core:math/linalg"
import "core:testing"
import "aftermath:mesh"

// Half a band around the z axis: radius r0 -> r1 and height z0 -> z1 across
// the strip, 48 segments along, 3 rows across.
@(private = "file")
band :: proc(r0, r1, z0, z1: f32) -> (m: mesh.Mesh) {
	SEG :: 48
	ROWS :: 3
	for i in 0 ..= SEG do for j in 0 ..= ROWS {
		t := f32(j) / ROWS
		a := math.PI * f32(i) / SEG
		r := r0 + (r1 - r0) * t
		append(&m.positions, [3]f32{r * math.cos(a), r * math.sin(a), z0 + (z1 - z0) * t})
	}
	for i in 0 ..< SEG do for j in 0 ..< ROWS {
		a := u32(i * (ROWS + 1) + j)
		b, c, d := a + ROWS + 1, a + 1, a + ROWS + 2
		append(&m.indices, a, b, d, a, d, c)
	}
	return
}

@(private = "file")
flips :: proc(m: mesh.Mesh, uvs: [][2]f32, index: []u32) -> (n: int) {
	for t in 0 ..< len(m.indices) / 3 {
		q0, q1, q2 := uvs[index[3 * t]], uvs[index[3 * t + 1]], uvs[index[3 * t + 2]]
		if linalg.cross(q1 - q0, q2 - q0) <= 0 do n += 1
	}
	return
}

// One chart, flattened with LSCM then SLIM (as a cutter would).
@(private = "file")
chart_of :: proc(m: mesh.Mesh) -> (c: Charts) {
	faces := make([]i32, len(m.indices) / 3, context.temp_allocator)
	for &f, i in faces do f = i32(i)
	verts, luv, lok := lscm_flatten(m, faces, context.temp_allocator)
	suv, _, _ := slim_flatten(m, verts, faces, lok ? luv : nil)
	defer delete(suv)
	local := make(map[u32]u32, context.temp_allocator)
	for v, i in verts { local[v] = u32(i); append(&c.uvs, suv[i]); append(&c.src, v) }
	c.uv_index = make([]u32, len(m.indices))
	for v, i in m.indices do c.uv_index[i] = local[v]
	c.face_chart = make([]i32, len(m.indices) / 3)
	c.chart_count = 1
	return
}

@(test)
test_lscm :: proc(t: ^testing.T) {
	wall := band(1, 0.95, 0, 0.1)
	defer mesh.destroy(&wall)
	faces := make([]i32, len(wall.indices) / 3, context.temp_allocator)
	for &f, i in faces do f = i32(i)
	verts, uvs, ok := lscm_flatten(wall, faces, context.temp_allocator)
	testing.expect(t, ok, "LSCM flattens the wall")
	testing.expect(t, len(verts) == len(wall.positions), "every vertex in the chart")
	// Same order as the mesh here (vertices come in face order), so index by mesh vertex.
	at := make([][2]f32, len(wall.positions), context.temp_allocator)
	for v, i in verts do at[v] = uvs[i]
	idx := make([]u32, len(wall.indices), context.temp_allocator)
	for v, i in wall.indices do idx[i] = v
	testing.expect(t, flips(wall, at, idx) == 0, "no flipped triangles")
	area3, area2: f64
	for f in 0 ..< len(wall.indices) / 3 {
		p0, p1, p2 := wall.positions[wall.indices[3 * f]], wall.positions[wall.indices[3 * f + 1]], wall.positions[wall.indices[3 * f + 2]]
		area3 += f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
		q0, q1, q2 := at[idx[3 * f]], at[idx[3 * f + 1]], at[idx[3 * f + 2]]
		area2 += f64(abs(linalg.cross(q1 - q0, q2 - q0))) / 2
	}
	testing.expectf(t, abs(area2 / area3 - 1) < 1e-3, "keeps the 3D area: %.5f", area2 / area3)
}

@(test)
test_straighten :: proc(t: ^testing.T) {
	wall := band(1, 0.95, 0, 0.1) // leaning in: an arc when flattened
	defer mesh.destroy(&wall)
	c := chart_of(wall)
	defer charts_destroy(&c)
	n := straighten_strips(wall, &c, STRAIGHTEN_LIMIT)
	testing.expect(t, n == 1 && c.straight != nil && c.straight[0], "the leaning wall is straightened")
	testing.expect(t, flips(wall, c.uvs[:], c.uv_index) == 0, "no flipped triangles")
	lo, hi := [2]f32{max(f32), -max(f32)}, [2]f32{max(f32), -max(f32)}
	for v, i in c.src {
		z, y := wall.positions[v].z, c.uvs[i].y
		if z < 0.001 do lo = {min(lo[0], y), max(lo[1], y)}
		if z > 0.099 do hi = {min(hi[0], y), max(hi[1], y)}
	}
	testing.expectf(t, lo[1] - lo[0] < 1e-5 && hi[1] - hi[0] < 1e-5, "long sides on lines: spread %.2g, %.2g", lo[1] - lo[0], hi[1] - hi[0])

	c2 := chart_of(wall)
	defer charts_destroy(&c2)
	straighten_strips(wall, &c2, STRAIGHTEN_LIMIT, threads = 1)
	same := len(c.uvs) == len(c2.uvs)
	if same do for p, i in c.uvs do if p != c2.uvs[i] do same = false
	testing.expect(t, same, "the same bits on 1 thread as on all")

	ring := band(1, 1.5, 0, 0) // a wide flat ring: too curved
	defer mesh.destroy(&ring)
	cr := chart_of(ring)
	defer charts_destroy(&cr)
	testing.expect(t, straighten_strips(ring, &cr, STRAIGHTEN_LIMIT) == 0, "a wide flat ring keeps its arc")
}
