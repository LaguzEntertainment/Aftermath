package remesh

// For looking at results while developing: renders a quad-dominant mesh to
// a PNG (orthographic, z-buffered; quads grey, triangles red, polygon edges
// black). Only the tests use it.

import "core:math"
import "core:math/linalg"
import "core:strings"
import "aftermath:bitmap"
import "aftermath:mesh"

debug_png :: proc(path: string, m: mesh.Mesh, poly: []i32, view: [3]f32, size := 900) {
	W := size
	H := size
	fwd := linalg.normalize(view)
	up0 := abs(fwd.z) < 0.9 ? [3]f32{0, 0, 1} : [3]f32{0, 1, 0}
	right := linalg.normalize(linalg.cross(fwd, up0))
	up := linalg.cross(right, fwd)
	lo, hi := mesh.bounds(m)
	centre := (lo + hi) / 2
	scale := 0.9 * f32(W) / max(linalg.length(hi - lo), 1e-9)
	proj :: proc(p, c, r, u, f: [3]f32, s: f32, W, H: int) -> [3]f32 {
		d := p - c
		return {f32(W) / 2 + linalg.dot(d, r) * s, f32(H) / 2 - linalg.dot(d, u) * s, linalg.dot(d, f)}
	}
	px := make([]u8, W * H * 4, context.temp_allocator)
	for i in 0 ..< W * H do px[4 * i], px[4 * i + 1], px[4 * i + 2], px[4 * i + 3] = 255, 255, 255, 255
	depth := make([]f32, W * H, context.temp_allocator)
	for &d in depth do d = max(f32)
	nt := mesh.triangle_count(m)
	poly_size := make([]int, nt, context.temp_allocator)
	for t := 0; t < nt; {
		n := 1
		for t + n < nt && poly[t + n] == poly[t] do n += 1
		for k in t ..< t + n do poly_size[k] = n
		t += n
	}
	for t in 0 ..< nt {
		nrm := mesh.face_normal(m, t)
		if linalg.dot(nrm, fwd) > 0 do continue // facing away
		shade := 0.35 + 0.65 * abs(linalg.dot(nrm, fwd))
		col := poly_size[t] == 2 ? [3]f32{200, 200, 205} : [3]f32{235, 70, 60}
		a := proj(mesh.corner(m, t, 0), centre, right, up, fwd, scale, W, H)
		b := proj(mesh.corner(m, t, 1), centre, right, up, fwd, scale, W, H)
		c := proj(mesh.corner(m, t, 2), centre, right, up, fwd, scale, W, H)
		x0, x1 := int(max(0, min(a.x, b.x, c.x))), int(min(f32(W - 1), max(a.x, b.x, c.x)))
		y0, y1 := int(max(0, min(a.y, b.y, c.y))), int(min(f32(H - 1), max(a.y, b.y, c.y)))
		area := (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
		if abs(area) < 1e-9 do continue
		for y in y0 ..= y1 do for x in x0 ..= x1 {
			p := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
			w0 := ((b.x - p.x) * (c.y - p.y) - (b.y - p.y) * (c.x - p.x)) / area
			w1 := ((c.x - p.x) * (a.y - p.y) - (c.y - p.y) * (a.x - p.x)) / area
			w2 := 1 - w0 - w1
			if w0 < 0 || w1 < 0 || w2 < 0 do continue
			z := w0 * a.z + w1 * b.z + w2 * c.z
			i := y * W + x
			if z >= depth[i] do continue
			depth[i] = z
			for k in 0 ..< 3 do px[4 * i + k] = u8(col[k] * shade)
		}
	}
	// Polygon edges: triangle edges not shared inside the polygon.
	for t in 0 ..< nt {
		if linalg.dot(mesh.face_normal(m, t), fwd) > 0 do continue
		for k in 0 ..< 3 {
			va, vb := m.indices[3 * t + k], m.indices[3 * t + (k + 1) % 3]
			inner := false
			for u in max(0, t - 1) ..= min(nt - 1, t + 1) do if u != t && poly[u] == poly[t] do for kk in 0 ..< 3 {
				if m.indices[3 * u + kk] == vb && m.indices[3 * u + (kk + 1) % 3] == va do inner = true
			}
			if inner do continue
			a := proj(m.positions[va], centre, right, up, fwd, scale, W, H)
			b := proj(m.positions[vb], centre, right, up, fwd, scale, W, H)
			steps := int(max(abs(b.x - a.x), abs(b.y - a.y))) + 1
			for s in 0 ..= steps {
				f := f32(s) / f32(steps)
				x, y := int(math.lerp(a.x, b.x, f)), int(math.lerp(a.y, b.y, f))
				if x < 0 || y < 0 || x >= W || y >= H do continue
				z := math.lerp(a.z, b.z, f)
				i := y * W + x
				if z > depth[i] + 0.01 / scale * f32(W) do continue
				px[4 * i], px[4 * i + 1], px[4 * i + 2] = 20, 20, 30
			}
		}
	}
	bitmap.img_write_png(strings.clone_to_cstring(path, context.temp_allocator), i32(W), i32(H), 4, &px[0], i32(W * 4))
}
