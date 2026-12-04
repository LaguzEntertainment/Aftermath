package uv

import "core:testing"
import "aftermath:mesh"

// Rectangles of different sizes, each its own chart, flattened as they lie.
@(private = "file")
rect_charts :: proc() -> (m: mesh.Mesh, c: Charts) {
	sizes := [][2]f32{{3, 1}, {1, 1}, {2, 2}, {0.5, 2.5}, {1.5, 0.7}, {1, 3}, {0.8, 0.8}, {2.2, 1.1}, {0.4, 0.4}, {1.2, 1.9}, {2.7, 0.6}, {0.9, 1.4}}
	for s, k in sizes {
		base := u32(len(m.positions))
		z := f32(k) // apart in 3D
		append(&m.positions, [3]f32{0, 0, z}, [3]f32{s.x, 0, z}, [3]f32{s.x, s.y, z}, [3]f32{0, s.y, z})
		append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
		for j in 0 ..< 4 {
			p := m.positions[int(base) + j]
			append(&c.uvs, [2]f32{p.x, p.y})
			append(&c.src, base + u32(j))
		}
	}
	c.uv_index = make([]u32, len(m.indices))
	for v, i in m.indices do c.uv_index[i] = v
	c.face_chart = make([]i32, len(m.indices) / 3)
	for &ch, f in c.face_chart do ch = i32(f / 2)
	c.chart_count = len(sizes)
	return
}

@(test)
test_pack_own :: proc(t: ^testing.T) {
	m, c := rect_charts()
	defer mesh.destroy(&m)
	defer charts_destroy(&c)
	opts := Pack_Options{resolution = 512, padding = 4, rotate = true, packer = .Own}

	a: Atlas
	defer atlas_destroy(&a)
	err := pack(m, c, opts, &a)
	testing.expectf(t, err == "", "packed: %q", err)
	testing.expect(t, a.chart_count == c.chart_count, "every chart placed")
	inside := true
	for p in a.uvs do if p.x < 0 || p.x > 1 || p.y < 0 || p.y > 1 do inside = false
	testing.expect(t, inside, "UVs inside the square")
	testing.expectf(t, a.utilization > 0.3, "the square is used: %.3f", a.utilization)
	testing.expectf(t, a.stretch_l2 < 1.0001, "rectangles keep their shape: stretch %.5f", a.stretch_l2)

	// No chart touches another: each against all the others.
	fixed := make([]bool, c.chart_count, context.temp_allocator)
	apart := true
	for ch in 0 ..< c.chart_count {
		for &f, i in fixed do f = i != ch
		if charts_overlapping(a, fixed, opts.resolution, 0)[ch] do apart = false
	}
	testing.expect(t, apart, "no two charts share a texel")

	// The same input gives the same bits.
	b: Atlas
	defer atlas_destroy(&b)
	_ = pack(m, c, opts, &b)
	same := len(a.uvs) == len(b.uvs)
	if same do for p, i in a.uvs do if p != b.uvs[i] do same = false
	testing.expect(t, same, "deterministic")
}
