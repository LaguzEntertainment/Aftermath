package bitmap

// Canny edge detection (taken from OzoneUV texedges.odin): colour edges of
// a texture, for seams and borders that should follow them.

import "core:math"
import "core:slice"

// Canny edges of an image (true = edge pixel). Images over 2048 pixels are
// halved first (colour edges don't need more, and it keeps memory down).

canny :: proc(src: Image) -> (edges: []bool, w, h: int) {
	// Down to at most 2048 on the longer side (box filter).
	img := src
	owned := false
	for max(img.w, img.h) > 2048 {
		nw, nh := max(img.w / 2, 1), max(img.h / 2, 1)
		small := Image{w = nw, h = nh, rgba = make([]u8, nw * nh * 4)}
		for y in 0 ..< nh do for x in 0 ..< nw do for k in 0 ..< 4 {
			s := 0
			for dy in 0 ..< 2 do for dx in 0 ..< 2 {
				xx, yy := min(2 * x + dx, img.w - 1), min(2 * y + dy, img.h - 1)
				s += int(img.rgba[(yy * img.w + xx) * 4 + k])
			}
			small.rgba[(y * nw + x) * 4 + k] = u8(s / 4)
		}
		if owned do delete(img.rgba)
		img, owned = small, true
	}
	defer if owned do delete(img.rgba)
	w, h = img.w, img.h
	n := w * h

	// Gaussian smoothing (sigma 1.4, a common choice for Canny), per channel,
	// separable; the texture repeats at its borders.
	SIGMA :: 1.4
	R :: 4
	kern: [2 * R + 1]f32
	ksum: f32
	for i in -R ..= R { kern[i + R] = math.exp(-f32(i * i) / (2 * SIGMA * SIGMA)); ksum += kern[i + R] }
	for &k in kern do k /= ksum
	chan := make([][3]f32, n, context.temp_allocator)
	tmp := make([][3]f32, n, context.temp_allocator)
	for i in 0 ..< n do for k in 0 ..< 3 do chan[i][k] = f32(img.rgba[i * 4 + k]) / 255
	wrap :: #force_inline proc(a, n: int) -> int { return ((a % n) + n) % n }
	for y in 0 ..< h do for x in 0 ..< w {
		s: [3]f32
		for i in -R ..= R do s += chan[y * w + wrap(x + i, w)] * kern[i + R]
		tmp[y * w + x] = s
	}
	for y in 0 ..< h do for x in 0 ..< w {
		s: [3]f32
		for i in -R ..= R do s += tmp[wrap(y + i, h) * w + x] * kern[i + R]
		chan[y * w + x] = s
	}

	// Di Zenzo gradient: Sobel per channel, summed into the structure tensor;
	// its largest eigenvalue gives the size, its eigenvector the direction.
	mag := make([]f32, n, context.temp_allocator)
	dir := make([]u8, n, context.temp_allocator) // 0: horizontal gradient, 1: 45°, 2: vertical, 3: 135°
	for y in 0 ..< h do for x in 0 ..< w {
		at :: #force_inline proc(chan: [][3]f32, w, h, x, y: int) -> [3]f32 { return chan[wrap(y, h) * w + wrap(x, w)] }
		gx := (at(chan, w, h, x + 1, y - 1) + 2 * at(chan, w, h, x + 1, y) + at(chan, w, h, x + 1, y + 1)) - (at(chan, w, h, x - 1, y - 1) + 2 * at(chan, w, h, x - 1, y) + at(chan, w, h, x - 1, y + 1))
		gy := (at(chan, w, h, x - 1, y + 1) + 2 * at(chan, w, h, x, y + 1) + at(chan, w, h, x + 1, y + 1)) - (at(chan, w, h, x - 1, y - 1) + 2 * at(chan, w, h, x, y - 1) + at(chan, w, h, x + 1, y - 1))
		gxx := gx.r * gx.r + gx.g * gx.g + gx.b * gx.b
		gyy := gy.r * gy.r + gy.g * gy.g + gy.b * gy.b
		gxy := gx.r * gy.r + gx.g * gy.g + gx.b * gy.b
		lmax := 0.5 * (gxx + gyy + math.sqrt((gxx - gyy) * (gxx - gyy) + 4 * gxy * gxy))
		mag[y * w + x] = math.sqrt(max(lmax, 0))
		theta := 0.5 * math.atan2(2 * gxy, gxx - gyy) // gradient direction
		deg := math.to_degrees(theta)
		if deg < 0 do deg += 180
		d: u8 = 0
		if deg >= 22.5 && deg < 67.5 do d = 1
		else if deg >= 67.5 && deg < 112.5 do d = 2
		else if deg >= 112.5 && deg < 157.5 do d = 3
		dir[y * w + x] = d
	}

	// Thin edges: keep a pixel only where it is a maximum across the edge.
	thin := make([]f32, n, context.temp_allocator)
	offs := [4][2]int{{1, 0}, {1, 1}, {0, 1}, {-1, 1}}
	for y in 0 ..< h do for x in 0 ..< w {
		m := mag[y * w + x]
		if m <= 0 do continue
		o := offs[dir[y * w + x]]
		a := mag[wrap(y + o.y, h) * w + wrap(x + o.x, w)]
		b := mag[wrap(y - o.y, h) * w + wrap(x - o.x, w)]
		if m >= a && m >= b do thin[y * w + x] = m
	}

	// Hysteresis. High threshold: the 85th percentile of the thinned
	// magnitudes, but at least a clear colour step (0.25 in 0..1 per channel
	// across the Sobel stencil); low = high / 2.5.
	vals := make([dynamic]f32, context.temp_allocator)
	for v in thin do if v > 0 do append(&vals, v)
	edges = make([]bool, n)
	if len(vals) == 0 do return
	slice.sort(vals[:])
	high := max(vals[int(f32(len(vals) - 1) * 0.85)], 0.25)
	low := high / 2.5
	stack := make([dynamic]int, context.temp_allocator)
	for v, i in thin do if v >= high && !edges[i] {
		edges[i] = true
		append(&stack, i)
		for len(stack) > 0 {
			j := pop(&stack)
			jx, jy := j % w, j / w
			for dy in -1 ..= 1 do for dx in -1 ..= 1 {
				k := wrap(jy + dy, h) * w + wrap(jx + dx, w)
				if !edges[k] && thin[k] >= low { edges[k] = true; append(&stack, k) }
			}
		}
	}
	return
}
