package remesh

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"
import "aftermath:mesh"
import "aftermath:spatial"

// A latitude-longitude sphere of radius 1: thin triangles near the poles
// and one vertex of valence `seg` at each pole, the kind of mesh remeshing
// is for.
@(private = "file")
make_uv_sphere :: proc(rings, seg: int) -> (m: mesh.Mesh) {
	append(&m.positions, [3]f32{0, 0, 1})
	for r in 1 ..< rings {
		th := math.PI * f32(r) / f32(rings)
		for s in 0 ..< seg {
			ph := 2 * math.PI * f32(s) / f32(seg)
			append(&m.positions, [3]f32{math.sin(th) * math.cos(ph), math.sin(th) * math.sin(ph), math.cos(th)})
		}
	}
	append(&m.positions, [3]f32{0, 0, -1})
	south := u32(len(m.positions) - 1)
	ring :: proc(r, s, seg: int) -> u32 { return u32(1 + (r - 1) * seg + s % seg) }
	for s in 0 ..< seg do append(&m.indices, 0, ring(1, s, seg), ring(1, s + 1, seg))
	for r in 1 ..< rings - 1 do for s in 0 ..< seg {
		a, b, c, d := ring(r, s, seg), ring(r, s + 1, seg), ring(r + 1, s + 1, seg), ring(r + 1, s, seg)
		append(&m.indices, a, d, c, a, c, b)
	}
	for s in 0 ..< seg do append(&m.indices, south, ring(rings - 1, s + 1, seg), ring(rings - 1, s, seg))
	return
}

@(private = "file")
total_area :: proc(m: mesh.Mesh) -> f64 {
	a: f64
	for t in 0 ..< mesh.triangle_count(m) do a += f64(mesh.face_area(m, t))
	return a
}

// Edge lengths of every edge (each counted from both sides), sorted.
@(private = "file")
edge_lengths :: proc(m: mesh.Mesh) -> []f32 {
	out := make([]f32, len(m.indices), context.temp_allocator)
	for t in 0 ..< mesh.triangle_count(m) do for k in 0 ..< 3 do out[3 * t + k] = linalg.length(mesh.corner(m, t, (k + 1) % 3) - mesh.corner(m, t, k))
	slice.sort(out)
	return out
}

@(test)
test_sphere_becomes_even :: proc(t: ^testing.T) {
	m := make_uv_sphere(24, 48)
	defer mesh.destroy(&m)
	opts := DEFAULT_OPTIONS
	opts.target = 0.1
	out, rep, err := isotropic(m, opts)
	defer mesh.destroy(&out)
	testing.expect_value(t, err, Error.None)

	hm, herr, _ := mesh.halfedge_from_mesh(out, context.temp_allocator)
	testing.expectf(t, herr == .None, "result not manifold: %v", herr)
	ok, problem := mesh.halfedge_validate(&hm)
	testing.expectf(t, ok, "result invalid: %s", problem)
	testing.expectf(t, len(mesh.boundary_loops(&hm, context.temp_allocator)) == 0, "the sphere got a hole")

	// Every vertex on the sphere (the input is a polyhedron inside it: within its sag).
	for p in out.positions {
		r := linalg.length(p)
		testing.expectf(t, r > 0.99 && r < 1.0001, "vertex off the surface: radius %v", r)
	}
	a0, a1 := total_area(m), total_area(out)
	testing.expectf(t, abs(a1 - a0) / a0 < 0.01, "area %v -> %v", a0, a1)

	// Edges near the target: the middle 98 % within 0.6 .. 1.45 of it.
	e := edge_lengths(out)
	p01, p99 := e[len(e) / 100], e[len(e) * 99 / 100]
	testing.expectf(t, p01 > 0.6 * opts.target && p99 < 1.45 * opts.target, "edge lengths 1st %v, 99th percentile %v (target %v)", p01, p99, opts.target)

	// Valence 6 for most vertices (the poles had 48).
	irregular, maxval := 0, 0
	for v in 0 ..< len(hm.positions) {
		if hm.vert_he[v] < 0 do continue
		n := mesh.valence(&hm, u32(v))
		if n != 6 do irregular += 1
		maxval = max(maxval, n)
	}
	testing.expectf(t, f32(irregular) < 0.25 * f32(len(out.positions)), "%d of %d vertices not valence 6", irregular, len(out.positions))
	testing.expectf(t, maxval <= 9, "a vertex of valence %d", maxval)
	testing.expectf(t, rep.splits > 0 && rep.collapses > 0 && rep.flips > 0, "report %v", rep)
}

@(test)
test_same_bits_any_threads :: proc(t: ^testing.T) {
	m := make_uv_sphere(16, 32)
	defer mesh.destroy(&m)
	opts := DEFAULT_OPTIONS
	opts.target = 0.15
	opts.threads = 1
	a, _, _ := isotropic(m, opts)
	defer mesh.destroy(&a)
	opts.threads = 8
	b, _, _ := isotropic(m, opts)
	defer mesh.destroy(&b)
	testing.expect(t, slice.equal(a.indices[:], b.indices[:]), "indices differ between 1 and 8 threads")
	testing.expect(t, slice.equal(a.positions[:], b.positions[:]), "positions differ between 1 and 8 threads")
}

// The cube's edges are creases and its corners stay exactly where they are.
@(test)
test_cube_keeps_corners_and_edges :: proc(t: ^testing.T) {
	m := mesh.make_test_cube()
	defer mesh.destroy(&m)
	opts := DEFAULT_OPTIONS
	opts.target = 0.2
	out, rep, err := isotropic(m, opts)
	defer mesh.destroy(&out)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, rep.feature_edges, 12)
	for c in m.positions {
		found := false
		for p in out.positions do if p == c do found = true
		testing.expectf(t, found, "corner %v moved or vanished", c)
	}
	// On the cube's surface: one coordinate is 0 or 1 and the others inside.
	for p in out.positions {
		on := false
		for k in 0 ..< 3 do if abs(p[k]) < 1e-5 || abs(p[k] - 1) < 1e-5 do on = true
		inside := p.x > -1e-5 && p.x < 1 + 1e-5 && p.y > -1e-5 && p.y < 1 + 1e-5 && p.z > -1e-5 && p.z < 1 + 1e-5
		testing.expectf(t, on && inside, "vertex %v off the cube", p)
	}
	// No triangle spans two sides: each is flat on one side of the cube.
	for f in 0 ..< mesh.triangle_count(out) {
		n := mesh.face_normal(out, f)
		testing.expectf(t, max(abs(n.x), abs(n.y), abs(n.z)) > 0.999, "face %d bends over an edge: normal %v", f, n)
	}
	testing.expectf(t, abs(total_area(out) - 6) < 1e-4, "area %v", total_area(out))
	testing.expectf(t, mesh.triangle_count(out) > 100, "only %d triangles", mesh.triangle_count(out))
}

// A grid with two materials and a UV seam down the middle: both stay on
// their side, the border keeps its vertices with keep_border, and UVs come
// from the input.
@(test)
test_grid_border_materials_uvs :: proc(t: ^testing.T) {
	n :: 12
	m: mesh.Mesh
	defer mesh.destroy(&m)
	for y in 0 ..= n do for x in 0 ..= n do append(&m.positions, [3]f32{f32(x) / n, f32(y) / n, 0})
	for y in 0 ..< n do for x in 0 ..< n {
		i := u32(y * (n + 1) + x)
		j := i + u32(n + 1)
		tris := [2][3]u32{{i, i + 1, j + 1}, {i, j + 1, j}}
		for tri in tris {
			left := x < n / 2
			append(&m.face_material, left ? 0 : 1)
			append(&m.indices, tri[0], tri[1], tri[2])
			for v in tri {
				p := m.positions[v]
				// UV = position, but the right half's UVs are shifted by 2 (a seam at x = 0.5).
				append(&m.uvs, left ? [2]f32{p.x, p.y} : [2]f32{p.x + 2, p.y})
			}
		}
	}
	border_in := make([dynamic][3]f32, context.temp_allocator)
	for p in m.positions do if p.x == 0 || p.x == 1 || p.y == 0 || p.y == 1 do append(&border_in, p)

	opts := DEFAULT_OPTIONS
	opts.target = 0.04
	opts.keep_border = true
	out, _, err := isotropic(m, opts)
	defer mesh.destroy(&out)
	testing.expect_value(t, err, Error.None)

	hm, _, _ := mesh.halfedge_from_mesh(out, context.temp_allocator)
	loops := mesh.boundary_loops(&hm, context.temp_allocator)
	testing.expect_value(t, len(loops), 1)
	if len(loops) == 1 do testing.expectf(t, len(loops[0]) == len(border_in), "border has %d edges, was %d", len(loops[0]), len(border_in))
	for p in border_in {
		found := false
		for q in out.positions do if q == p do found = true
		if !found {
			best: [3]f32
			for q in out.positions do if linalg.length(q - p) < linalg.length(best - p) do best = q
			testing.expectf(t, found, "border vertex %v moved (nearest now %v)", p, best)
		}
	}
	bad_mat, bad_uv := 0, 0
	for f in 0 ..< mesh.triangle_count(out) {
		c := mesh.face_centre(out, f)
		want := c.x < 0.5 ? i32(0) : i32(1)
		if out.face_material[f] != want do bad_mat += 1
		for k in 0 ..< 3 {
			p := mesh.corner(out, f, k)
			uv := want == 0 ? [2]f32{p.x, p.y} : [2]f32{p.x + 2, p.y}
			if linalg.length(out.uvs[3 * f + k] - uv) > 1e-4 {
				if bad_uv < 3 do log.warnf("corner %v: uv %v, expected %v", p, out.uvs[3 * f + k], uv)
				bad_uv += 1
			}
		}
	}
	testing.expectf(t, bad_mat == 0, "%d faces with the other side's material", bad_mat)
	testing.expectf(t, bad_uv == 0, "%d corners with a wrong UV", bad_uv)
}

// closest_point against every triangle, on the sphere.
@(test)
test_closest_point_matches_brute_force :: proc(t: ^testing.T) {
	m := make_uv_sphere(10, 20)
	defer mesh.destroy(&m)
	b := spatial.bvh_build(m)
	defer spatial.bvh_destroy(&b)
	pts := [][3]f32{{0, 0, 0}, {2, 0.3, -0.4}, {0.1, 0.9, 0.2}, {-0.5, -0.5, 1.5}, {0.3, -0.2, -0.95}}
	for p, i in pts {
		c := spatial.closest_point(&b, p)
		best := max(f32)
		for f in 0 ..< mesh.triangle_count(m) {
			q, _ := spatial.closest_on_triangle(m, f, p)
			best = min(best, linalg.dot(q - p, q - p))
		}
		testing.expectf(t, abs(c.dist2 - best) < 1e-6, "point %d: %v vs brute force %v", i, c.dist2, best)
		q := c.bary[0] * mesh.corner(m, c.face, 0) + c.bary[1] * mesh.corner(m, c.face, 1) + c.bary[2] * mesh.corner(m, c.face, 2)
		testing.expectf(t, linalg.length(q - c.point) < 1e-5, "point %d: barycentric weights miss the point", i)
	}
}
