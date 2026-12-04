package mesh

import "core:math"
import "core:testing"

// A grid with its inside vertices jittered, so the triangles are irregular.
@(private = "file")
jittered_grid :: proc(n: int) -> Mesh {
	m := make_test_grid(n)
	for &p, v in m.positions {
		x, y := v % (n + 1), v / (n + 1)
		if x == 0 || y == 0 || x == n || y == n do continue
		p.x += 0.3 / f32(n) * math.sin(f32(v) * 1.7)
		p.y += 0.3 / f32(n) * math.cos(f32(v) * 2.3)
	}
	return m
}

// Cotangent weights reproduce linear functions on any flat mesh, for
// orders 1 to 3 (order k fixes k rings at the border).
@(test)
test_harmonic_fill_reproduces_linear :: proc(t: ^testing.T) {
	n := 10
	m := jittered_grid(n)
	defer destroy(&m)
	l := laplacian_build(m, .Cotan)
	defer laplacian_destroy(&l)
	for order in 1 ..= 3 {
		free := make([]bool, len(m.positions), context.temp_allocator)
		f := make([]f64, len(m.positions), context.temp_allocator)
		ring := order // fixed rings at the border
		for p, v in m.positions {
			x, y := v % (n + 1), v / (n + 1)
			free[v] = x >= ring && y >= ring && x <= n - ring && y <= n - ring
			f[v] = free[v] ? 0 : f64(2 * p.x + 3 * p.y + 1)
		}
		testing.expect(t, harmonic_fill(l, free, {f}, order), "solve failed")
		worst: f64
		for p, v in m.positions do worst = max(worst, abs(f[v] - f64(2 * p.x + 3 * p.y + 1)))
		testing.expectf(t, worst < 1e-5, "order %d: largest error %v", order, worst) // positions are f32
	}
}

@(test)
test_fair_flattens_a_bump :: proc(t: ^testing.T) {
	m := make_test_grid(12)
	defer destroy(&m)
	free := make([]bool, len(m.positions), context.temp_allocator)
	for &p, v in m.positions {
		x, y := v % 13, v / 13
		if x >= 3 && x <= 9 && y >= 3 && y <= 9 { free[v] = true; p.z = 0.5 }
	}
	for weights in ([]Weights{.Uniform, .Cotan_Clamped, .Cotan}) {
		mm := m
		mm.positions = make([dynamic][3]f32, context.temp_allocator)
		append(&mm.positions, ..m.positions[:])
		testing.expect(t, fair(&mm, free, 2, weights), "fair failed")
		worst: f32
		for p in mm.positions do worst = max(worst, abs(p.z))
		testing.expectf(t, worst < 1e-5, "%v: still %v off the plane", weights, worst)
	}
}

@(test)
test_laplacian_rows :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	for weights in ([]Weights{.Uniform, .Cotan_Clamped}) {
		l := laplacian_build(m, weights)
		defer laplacian_destroy(&l)
		for v in 0 ..< 8 {
			s: f64
			for i in l.ptr[v] ..< l.ptr[v + 1] { s += l.w[i]; testing.expect(t, l.w[i] > 0, "a non-positive weight") }
			testing.expectf(t, abs(s - l.diag[v]) < 1e-12, "%v: vertex %d diagonal", weights, v)
		}
		// Symmetric: w(a, b) == w(b, a).
		for a in 0 ..< 8 do for i in l.ptr[a] ..< l.ptr[a + 1] {
			b := l.nbr[i]
			found := false
			for j in l.ptr[b] ..< l.ptr[b + 1] do if l.nbr[j] == i32(a) { found = abs(l.w[j] - l.w[i]) < 1e-12 }
			testing.expectf(t, found, "%v: edge %d-%d not symmetric", weights, a, b)
		}
	}
}

// A screened fill: screen 0 is the plain fill; a strong screen keeps the
// targets; a weak one smooths a noisy cap of a sphere (the rest fixed) and
// keeps it round.
@(test)
test_screened_fill :: proc(t: ^testing.T) {
	m := make_sphere(24, 32)
	defer destroy(&m)
	l := laplacian_build(m, .Cotan_Clamped)
	defer laplacian_destroy(&l)
	nv := len(m.positions)

	// Screen 0, prepared once: the same bits as harmonic_fill.
	free := make([]bool, nv, context.temp_allocator)
	for p, v in m.positions do free[v] = p.z > -0.2
	a := make([]f64, nv, context.temp_allocator)
	b := make([]f64, nv, context.temp_allocator)
	for p, v in m.positions do a[v] = free[v] ? 0 : f64(p.x * p.x + p.z)
	copy(b, a)
	testing.expect(t, harmonic_fill(l, free, {a}, 2), "harmonic_fill failed")
	s, ok := fill_prepare(l, free, 2)
	testing.expect(t, ok, "fill_prepare failed")
	fill_solve(&s, {b})
	fill_destroy(&s)
	same := true
	for v in 0 ..< nv do if a[v] != b[v] do same = false
	testing.expect(t, same, "fill_solve differs from harmonic_fill")

	// The cap free; targets: the sphere with noise on the radius there.
	cap_ := make([]bool, nv, context.temp_allocator)
	for p, v in m.positions do cap_[v] = p.y > 0.3
	target: [3][]f64
	for d in 0 ..< 3 do target[d] = make([]f64, nv, context.temp_allocator)
	for p, v in m.positions {
		r := cap_[v] ? 1 + 0.05 * math.sin(f32(v) * 12.9898) : 1 // noise from vertex to vertex
		for d in 0 ..< 3 do target[d][v] = f64(p[d] * r)
	}
	// How far the cap is from the true sphere (root mean square).
	off_sphere :: proc(xyz: [3][]f64, cap_: []bool) -> f64 {
		sum, n: f64
		for v in 0 ..< len(xyz[0]) do if cap_[v] {
			r := math.sqrt(xyz[0][v] * xyz[0][v] + xyz[1][v] * xyz[1][v] + xyz[2][v] * xyz[2][v])
			sum += (r - 1) * (r - 1)
			n += 1
		}
		return math.sqrt(sum / n)
	}
	noisy := off_sphere(target, cap_)
	for screen in ([]f64{1e3, 1e-3}) {
		out: [3][]f64
		for d in 0 ..< 3 { out[d] = make([]f64, nv, context.temp_allocator); copy(out[d], target[d]) }
		sv, okv := fill_prepare(l, cap_, 2, screen)
		testing.expectf(t, okv, "screen %v: fill_prepare failed", screen)
		fill_solve(&sv, out[:], target[:])
		fill_destroy(&sv)
		if screen > 1 {
			worst: f64
			for d in 0 ..< 3 do for v in 0 ..< nv do worst = max(worst, abs(out[d][v] - target[d][v]))
			testing.expectf(t, worst < 1e-3, "strong screen: moved %v from the targets", worst)
		} else {
			off := off_sphere(out, cap_)
			testing.expectf(t, off < noisy / 2, "weak screen: %v off the sphere (the noise: %v)", off, noisy)
		}
	}
}
