package gpu

import "core:testing"

// Many small triangles in one call: the GPU (where there is one) and the CPU
// give the same bits.
@(test)
raster_same_bits :: proc(t: ^testing.T) {
	w, h := i32(512), i32(256)
	words := (w + 63) / 64
	verts := make([dynamic][2]i32, context.temp_allocator)
	tris := make([dynamic][3]i32, context.temp_allocator)
	rng: u64 = 12345
	next :: proc(r: ^u64) -> u64 { r^ ~= r^ << 13; r^ ~= r^ >> 7; r^ ~= r^ << 17; return r^ }
	for _ in 0 ..< 3 * RASTER_MIN {
		ox := i32(next(&rng) % u64((w - 20) * RASTER_ONE)) + 10 * RASTER_ONE
		oy := i32(next(&rng) % u64((h - 20) * RASTER_ONE)) + 10 * RASTER_ONE
		base := i32(len(verts))
		for _ in 0 ..< 3 do append(&verts, [2]i32{ox + i32(next(&rng) % (8 * RASTER_ONE)), oy + i32(next(&rng) % (8 * RASTER_ONE))})
		append(&tris, [3]i32{base, base + 1, base + 2})
	}
	a := make([]u64, int(words) * int(h), context.temp_allocator)
	b := make([]u64, int(words) * int(h), context.temp_allocator)
	for tr in tris do raster_tri({verts[tr[0]], verts[tr[1]], verts[tr[2]]}, w, h, a, words)
	raster_tris(verts[:], tris[:], w, h, b, words)
	same := true
	for i in 0 ..< len(a) do if a[i] != b[i] { same = false; break }
	used, what := status()
	testing.expectf(t, same, "GPU (%v: %s) and CPU differ", used, what)
}
