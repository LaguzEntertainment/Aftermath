package uv

import "core:math"
import "core:testing"
import "aftermath:mesh"

// A grid patch lifted into a bump: a disk with real curvature.
@(private = "file")
bump :: proc(n: int) -> (m: mesh.Mesh) {
	for y in 0 ..= n do for x in 0 ..= n {
		u, v := f32(x) / f32(n) - 0.5, f32(y) / f32(n) - 0.5
		append(&m.positions, [3]f32{u, v, 0.6 * math.exp(-8 * (u * u + v * v))})
	}
	for y in 0 ..< n do for x in 0 ..< n {
		a := u32(y * (n + 1) + x)
		b, c, d := a + 1, a + u32(n + 1), a + u32(n + 2)
		append(&m.indices, a, b, d, a, d, c)
	}
	return
}

@(private = "file")
cross2 :: proc(a, b, c: [2]f32) -> f32 { return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }

@(test)
test_slim_and_polish :: proc(t: ^testing.T) {
	m := bump(12)
	defer mesh.destroy(&m)
	verts := make([]u32, len(m.positions), context.temp_allocator)
	for &v, i in verts do v = u32(i)
	faces := make([]i32, mesh.triangle_count(m), context.temp_allocator)
	for &f, i in faces do f = i32(i)

	uv1, st, ok := slim_flatten(m, verts, faces, nil, threads = 1)
	defer delete(uv1)
	testing.expect(t, ok, "SLIM flattens the bump")
	testing.expect(t, st.init == .Tutte, "started from Tutte (no initial layout given)")
	testing.expectf(t, st.energy_end <= st.energy_start && st.energy_end < 4.5, "energy went down to near isometric: %.4f -> %.4f", st.energy_start, st.energy_end)
	// No flips: every triangle turns the same way.
	sign := cross2(uv1[m.indices[0]], uv1[m.indices[1]], uv1[m.indices[2]])
	flips := 0
	for f in 0 ..< mesh.triangle_count(m) do if cross2(uv1[m.indices[3 * f]], uv1[m.indices[3 * f + 1]], uv1[m.indices[3 * f + 2]]) * sign <= 0 do flips += 1
	testing.expectf(t, flips == 0, "no flipped triangles (%d)", flips)

	// The thread count changes only the speed.
	uv8, _, ok8 := slim_flatten(m, verts, faces, nil, threads = 8)
	defer delete(uv8)
	same := ok8 && len(uv8) == len(uv1)
	for p, i in uv1 do if same && p != uv8[i] do same = false
	testing.expect(t, same, "1 and 8 threads give the same bits")

	// Polish keeps a good layout valid.
	_ = polish_flat(m, uv1)
	flips = 0
	for f in 0 ..< mesh.triangle_count(m) do if cross2(uv1[m.indices[3 * f]], uv1[m.indices[3 * f + 1]], uv1[m.indices[3 * f + 2]]) * sign <= 0 do flips += 1
	testing.expectf(t, flips == 0, "no flipped triangles after polish (%d)", flips)
}
