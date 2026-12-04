package bake

// Textures on charts baked into one atlas image. Each texel of a chart takes
// the colour its chart's texture shows there: a chart's texture is sampled at
// the chart's own UVs (times `tiles`, repeating), so the texel at (u, v) gets
// the texture's pixel at (u * tiles, (1 - v) * tiles). Charts without a
// texture of their own get `whole` (the texture on the whole model), if any;
// the rest stays transparent. Charts are then grown by the padding (each
// empty texel next to a chart takes its neighbour's colour), so filtering and
// mip levels don't pull in the transparent background. (From OzoneUV.)

import "core:math"
import "aftermath:bitmap"
import "aftermath:mesh"

// Bilinear, repeating; (s, t) in image units (0..1 = the whole image once).
@(private = "file")
sample_repeat :: proc(img: bitmap.Image, s, t: f32) -> [4]f32 {
	x := s * f32(img.w) - 0.5
	y := t * f32(img.h) - 0.5
	x0, y0 := math.floor(x), math.floor(y)
	fx, fy := x - x0, y - y0
	px :: proc(img: bitmap.Image, x, y: int) -> [4]f32 {
		xi := ((x % img.w) + img.w) % img.w
		yi := ((y % img.h) + img.h) % img.h
		i := 4 * (yi * img.w + xi)
		return {f32(img.rgba[i]), f32(img.rgba[i + 1]), f32(img.rgba[i + 2]), f32(img.rgba[i + 3])}
	}
	ix, iy := int(x0), int(y0)
	a, b := px(img, ix, iy), px(img, ix + 1, iy)
	c, d := px(img, ix, iy + 1), px(img, ix + 1, iy + 1)
	return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
}

// The atlas, size x size RGBA (row 0 at v = 1), from the UVs `uvs` indexed
// per corner by `uv_index`. face_tex: per triangle an index into `charts`,
// -1 = `whole` (may have no pixels: transparent).
chart_textures :: proc(m: mesh.Mesh, uvs: [][2]f32, uv_index: []u32, face_tex: []i32, charts: []bitmap.Image, whole: bitmap.Image, tiles: f32, size, padding: int, allocator := context.allocator) -> []u8 {
	px := make([]u8, size * size * 4, allocator)
	S := f32(size)
	for t in 0 ..< len(m.indices) / 3 {
		img := whole
		if t < len(face_tex) && face_tex[t] >= 0 && int(face_tex[t]) < len(charts) do img = charts[face_tex[t]]
		if img.w == 0 do continue
		p: [3][2]f32
		for k in 0 ..< 3 { uv := uvs[uv_index[3 * t + k]]; p[k] = {uv.x * S, (1 - uv.y) * S} }
		area := edge(p[0], p[1], p[2])
		if area == 0 do continue
		x0 := max(int(math.floor(min(p[0].x, p[1].x, p[2].x))), 0)
		x1 := min(int(math.ceil(max(p[0].x, p[1].x, p[2].x))), size - 1)
		y0 := max(int(math.floor(min(p[0].y, p[1].y, p[2].y))), 0)
		y1 := min(int(math.ceil(max(p[0].y, p[1].y, p[2].y))), size - 1)
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			q := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
			w0, w1, w2 := edge(p[1], p[2], q), edge(p[2], p[0], q), edge(p[0], p[1], q)
			if !(area > 0 ? (w0 >= 0 && w1 >= 0 && w2 >= 0) : (w0 <= 0 && w1 <= 0 && w2 <= 0)) do continue
			col := sample_repeat(img, q.x / S * tiles, q.y / S * tiles)
			i := 4 * (y * size + x)
			for k in 0 ..< 4 do px[i + k] = u8(clamp(math.round(col[k]), 0, 255))
			if px[i + 3] == 0 do px[i + 3] = 1 // covered: counts as chart for the growing below
		}
	}
	// Grow the charts by the padding, one texel ring at a time.
	covered := make([]bool, size * size, context.temp_allocator)
	for i in 0 ..< size * size do covered[i] = px[4 * i + 3] > 0
	next := make([]bool, size * size, context.temp_allocator)
	for _ in 0 ..< max(padding, 1) {
		copy(next, covered)
		any := false
		for y in 0 ..< size do for x in 0 ..< size {
			i := y * size + x
			if covered[i] do continue
			for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
				nx, ny := x + d.x, y + d.y
				if nx < 0 || ny < 0 || nx >= size || ny >= size do continue
				j := ny * size + nx
				if !covered[j] do continue
				copy(px[4 * i:][:4], px[4 * j:][:4])
				next[i] = true
				any = true
				break
			}
		}
		copy(covered, next)
		if !any do break
	}
	return px
}

@(private = "file")
edge :: proc(a, b, p: [2]f32) -> f32 { return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }

