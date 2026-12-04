package bake

import "core:testing"
import "aftermath:mesh"

// Two triangles side by side in UV: the left one red (its own texture), the
// right one blue (the whole-model texture); texels next to them are filled by
// the padding, the far corner stays empty.
@(test)
test_chart_textures :: proc(t: ^testing.T) {
	m: mesh.Mesh
	defer mesh.destroy(&m)
	append(&m.positions, [3]f32{0, 0, 0}, [3]f32{1, 0, 0}, [3]f32{0, 1, 0}, [3]f32{1, 1, 0})
	append(&m.indices, 0, 1, 2, 1, 3, 2)
	uvs := [][2]f32{{0.1, 0.1}, {0.4, 0.1}, {0.1, 0.4}, {0.9, 0.1}, {0.6, 0.1}, {0.9, 0.4}}
	uv_index := []u32{0, 1, 2, 3, 5, 4}
	red := []u8{255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255}
	blue := []u8{0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255}
	SIZE :: 64
	px := chart_textures(m, uvs, uv_index, {0, -1}, {{2, 2, red}}, {2, 2, blue}, 1, SIZE, 2, context.temp_allocator)
	at :: proc(px: []u8, u, v: f32) -> [4]u8 {
		x, y := int(u * SIZE), int((1 - v) * SIZE)
		i := 4 * (y * SIZE + x)
		return {px[i], px[i + 1], px[i + 2], px[i + 3]}
	}
	testing.expect_value(t, at(px, 0.18, 0.18), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, at(px, 0.82, 0.18), [4]u8{0, 0, 255, 255})
	// One texel below the red triangle's bottom edge: grown into by the padding.
	testing.expect_value(t, at(px, 0.2, 0.1 - 1.0 / SIZE), [4]u8{255, 0, 0, 255})
	testing.expect(t, at(px, 0.5, 0.9)[3] == 0, "far from every chart: transparent")
}
