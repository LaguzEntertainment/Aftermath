package remesh

import "core:log"
import "core:os"
import "core:slice"
import "core:math"
import "core:math/linalg"
import "core:testing"
import "aftermath:mesh"

// A torus: radii R (to the tube's centre) and r (the tube).
@(private = "file")
make_torus :: proc(R, r: f32, nu, nv: int) -> (m: mesh.Mesh) {
	for i in 0 ..< nu do for j in 0 ..< nv {
		u := 2 * math.PI * f32(i) / f32(nu)
		v := 2 * math.PI * f32(j) / f32(nv)
		append(&m.positions, [3]f32{(R + r * math.cos(v)) * math.cos(u), (R + r * math.cos(v)) * math.sin(u), r * math.sin(v)})
	}
	idx :: proc(i, j, nu, nv: int) -> u32 { return u32((i % nu) * nv + j % nv) }
	for i in 0 ..< nu do for j in 0 ..< nv {
		a, b, c, d := idx(i, j, nu, nv), idx(i + 1, j, nu, nv), idx(i + 1, j + 1, nu, nv), idx(i, j + 1, nu, nv)
		append(&m.indices, a, b, c, a, c, d)
	}
	return
}

@(private = "file")
Quad_Check :: struct {
	polys, quads, tris:   int,
	manifold, closed:     bool,
	recut_ok:             bool, // still manifold with every quad cut along its other diagonal (as a file reader may)
	edge_p05, edge_p95:   f32, // polygon edges, relative to the target
}

// Polygon counts, manifold or not, and the spread of polygon edge lengths.
@(private = "file")
check_quads :: proc(t: ^testing.T, out: mesh.Mesh, poly: []i32, target: f32) -> (c: Quad_Check) {
	nt := mesh.triangle_count(out)
	testing.expect_value(t, len(poly), nt)
	hm, herr, _ := mesh.halfedge_from_mesh(out, context.temp_allocator)
	c.manifold = herr == .None
	if !c.manifold do log.warnf("not manifold: %v", herr)
	if c.manifold {
		ok, problem := mesh.halfedge_validate(&hm)
		testing.expectf(t, ok, "invalid: %s", problem)
		c.closed = len(mesh.boundary_loops(&hm, context.temp_allocator)) == 0
	}
	// Every quad cut the other way: a file keeps no diagonal.
	{
		alt := slice.clone(out.indices[:], context.temp_allocator)
		for f := 0; f + 1 < nt; f += 1 {
			if poly[f] != poly[f + 1] do continue
			q, _ := polygon_corners(out.indices[:], f, 2)
			copy(alt[3 * f:], []u32{q[0], q[1], q[2], q[0], q[2], q[3]}) // q[1]-q[3] is the cut made
			f += 1
		}
		_, aerr, _ := mesh.halfedge_from_mesh(mesh.Mesh{positions = out.positions, indices = slice.clone_to_dynamic(alt, context.temp_allocator)}, context.temp_allocator)
		c.recut_ok = aerr == .None
	}
	lengths := make([dynamic]f32, context.temp_allocator)
	for f := 0; f < nt; {
		n := 1
		for f + n < nt && poly[f + n] == poly[f] do n += 1
		c.polys += 1
		if n == 2 do c.quads += 1
		else do c.tris += 1
		// Edges of the polygon: triangle edges not shared within it.
		for g in f ..< f + n do for k in 0 ..< 3 {
			a, b := out.indices[3 * g + k], out.indices[3 * g + (k + 1) % 3]
			inner := false
			for h in f ..< f + n do if h != g do for kk in 0 ..< 3 {
				if out.indices[3 * h + kk] == b && out.indices[3 * h + (kk + 1) % 3] == a do inner = true
			}
			if !inner do append(&lengths, linalg.length(out.positions[b] - out.positions[a]) / target)
		}
		f += n
	}
	if len(lengths) > 0 {
		sorted := lengths[:]
		for i in 1 ..< len(sorted) do for j := i; j > 0 && sorted[j - 1] > sorted[j]; j -= 1 do sorted[j - 1], sorted[j] = sorted[j], sorted[j - 1]
		c.edge_p05, c.edge_p95 = sorted[len(sorted) * 5 / 100], sorted[len(sorted) * 95 / 100]
	}
	return
}

// Writes a picture of the result when QUAD_PICTURES names a folder.
@(private = "file")
picture :: proc(name: string, m: mesh.Mesh, poly: []i32, view: [3]f32) {
	dir := os.get_env("QUAD_PICTURES", context.temp_allocator)
	if dir == "" do return
	path, _ := os.join_path({dir, name}, context.temp_allocator)
	debug_png(path, m, poly, view)
}

// A torus has clear curvature directions: quads along and around the tube,
// triangles only where rows must end (the outer ring is longer).
@(test)
test_quad_torus :: proc(t: ^testing.T) {
	m := make_torus(1, 0.4, 64, 32)
	defer mesh.destroy(&m)
	opts := DEFAULT_QUAD
	opts.target = 0.15
	out, poly, rep, err := quad(m, opts)
	defer { mesh.destroy(&out); delete(poly) }
	testing.expect_value(t, err, Error.None)
	c := check_quads(t, out, poly, opts.target)
	picture("torus.png", out, poly, {0.3, -1, -0.5})
	testing.expectf(t, c.manifold && c.closed, "not a closed manifold: %v", c)
	testing.expectf(t, c.recut_ok, "not manifold with the quads cut the other way")
	testing.expectf(t, f32(c.quads) > 0.88 * f32(c.polys), "only %d of %d faces are quads", c.quads, c.polys)
	testing.expectf(t, c.edge_p05 > 0.75 && c.edge_p95 < 1.3, "edge lengths %v..%v of the target", c.edge_p05, c.edge_p95)
	testing.expectf(t, rep.orient_singular == 0, "%d singular triangles in the orientation field", rep.orient_singular)
	// On the torus: distance from the tube's centre circle is r (within the input's sag).
	for p in out.positions {
		ring := linalg.length(p.xy)
		d := linalg.length([2]f32{ring - 1, p.z})
		testing.expectf(t, abs(d - 0.4) < 0.01, "vertex %v off the torus (%v from the tube's centre)", p, d)
	}
}

// The cube's edges are creases: quads in rows along them, faces flat.
@(test)
test_quad_cube :: proc(t: ^testing.T) {
	m := mesh.make_test_cube()
	defer mesh.destroy(&m)
	opts := DEFAULT_QUAD
	opts.target = 0.12
	out, poly, _, err := quad(m, opts)
	defer { mesh.destroy(&out); delete(poly) }
	testing.expect_value(t, err, Error.None)
	c := check_quads(t, out, poly, opts.target)
	picture("cube.png", out, poly, {0.6, -1, -0.8})
	testing.expectf(t, c.manifold && c.closed, "not a closed manifold: %v", c)
	testing.expectf(t, c.recut_ok, "not manifold with the quads cut the other way")
	testing.expectf(t, c.quads >= 140, "%d quads (a perfect result has 150)", c.quads)
	area: f32
	for f in 0 ..< mesh.triangle_count(out) do area += mesh.face_area(out, f)
	testing.expectf(t, abs(area - 6) < 0.12, "area %v", area)
}

// An open square with UVs: the border becomes a row of quad edges, and UVs
// come from the input.
@(test)
test_quad_open_square :: proc(t: ^testing.T) {
	n :: 30
	m: mesh.Mesh
	defer mesh.destroy(&m)
	for y in 0 ..= n do for x in 0 ..= n do append(&m.positions, [3]f32{f32(x) / n, f32(y) / n, 0})
	for y in 0 ..< n do for x in 0 ..< n {
		i := u32(y * (n + 1) + x)
		j := i + u32(n + 1)
		for v in ([6]u32{i, i + 1, j + 1, i, j + 1, j}) {
			append(&m.indices, v)
			append(&m.uvs, m.positions[v].xy)
		}
	}
	opts := DEFAULT_QUAD
	opts.target = 0.1
	out, poly, _, err := quad(m, opts)
	defer { mesh.destroy(&out); delete(poly) }
	testing.expect_value(t, err, Error.None)
	c := check_quads(t, out, poly, opts.target)
	picture("square.png", out, poly, {0, 0, -1})
	testing.expectf(t, c.manifold, "not manifold: %v", c)
	testing.expectf(t, c.recut_ok, "not manifold with the quads cut the other way")
	// The grid's phase decides between 9 and 10 quads a side (both in the edge range).
	testing.expectf(t, c.quads >= 75 && c.tris <= c.quads / 10, "%d quads and %d triangles (a perfect result has 81 or 100 quads)", c.quads, c.tris)
	// Border cells stretch a little where their vertices are snapped onto the border.
	testing.expectf(t, c.edge_p05 > 0.75 && c.edge_p95 < 1.4, "edge lengths %v .. %v of the target", c.edge_p05, c.edge_p95)
	for corner in ([4][3]f32{{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {1, 1, 0}}) {
		testing.expectf(t, slice.contains(out.positions[:], corner), "the square's corner %v is not a vertex", corner)
	}
	hm, _, _ := mesh.halfedge_from_mesh(out, context.temp_allocator)
	loops := mesh.boundary_loops(&hm, context.temp_allocator)
	testing.expect_value(t, len(loops), 1)
	for loop in loops do for h in loop {
		p := hm.positions[hm.vert[h]]
		on := min(abs(p.x), abs(p.x - 1), abs(p.y), abs(p.y - 1)) < 1e-4
		testing.expectf(t, on, "border vertex %v not on the square's border", p)
	}
	for uv, i in out.uvs {
		p := out.positions[out.indices[i]]
		testing.expectf(t, linalg.length(uv - p.xy) < 1e-4, "corner %v: UV %v", p, uv)
	}
}

@(test)
test_quad_same_bits_any_threads :: proc(t: ^testing.T) {
	m := make_torus(1, 0.4, 48, 24)
	defer mesh.destroy(&m)
	opts := DEFAULT_QUAD
	opts.target = 0.12
	opts.threads = 1
	a, pa, _, _ := quad(m, opts)
	defer { mesh.destroy(&a); delete(pa) }
	opts.threads = 8
	b, pb, _, _ := quad(m, opts)
	defer { mesh.destroy(&b); delete(pb) }
	testing.expect(t, slice.equal(a.indices[:], b.indices[:]) && slice.equal(pa, pb), "faces differ between 1 and 8 threads")
	testing.expect(t, slice.equal(a.positions[:], b.positions[:]), "positions differ between 1 and 8 threads")
}

// A bumpy closed blob: curvature in every direction and field singularities
// all over, the kind of surface that leaves doublets and badly bent quads
// to clean up. Checks the result reads back the same whichever way a file
// reader cuts the quads.
@(private = "file")
make_blob :: proc(rings, seg: int) -> (m: mesh.Mesh) {
	radius :: proc(th, ph: f32) -> f32 { return 1 + 0.25 * math.sin(3 * th) * math.cos(2 * ph) + 0.12 * math.sin(5 * ph + th) }
	append(&m.positions, [3]f32{0, 0, radius(0, 0)})
	for r in 1 ..< rings {
		th := math.PI * f32(r) / f32(rings)
		for s in 0 ..< seg {
			ph := 2 * math.PI * f32(s) / f32(seg)
			rr := radius(th, ph)
			append(&m.positions, rr * [3]f32{math.sin(th) * math.cos(ph), math.sin(th) * math.sin(ph), math.cos(th)})
		}
	}
	append(&m.positions, [3]f32{0, 0, -radius(math.PI, 0)})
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

@(test)
test_quad_blob :: proc(t: ^testing.T) {
	m := make_blob(48, 96)
	defer mesh.destroy(&m)
	opts := DEFAULT_QUAD
	opts.target = 0.12
	out, poly, _, err := quad(m, opts)
	defer { mesh.destroy(&out); delete(poly) }
	testing.expect_value(t, err, Error.None)
	c := check_quads(t, out, poly, opts.target)
	picture("blob.png", out, poly, {0.4, -1, -0.3})
	testing.expectf(t, c.manifold && c.closed, "not a closed manifold: %v", c)
	testing.expectf(t, c.recut_ok, "not manifold with the quads cut the other way")
	testing.expectf(t, c.quads >= 5 * c.tris, "%d quads, %d triangles", c.quads, c.tris)
}

// An open tube, flared, with a wavy hem (a skirt; both ends open): the ends are
// borders of the input and stay open; only holes extraction makes are filled.
// (Busy models with many small open pieces are what really test the fill
// rule: there, border vertices often stay off the border.)
@(test)
test_quad_open_tube :: proc(t: ^testing.T) {
	nu, nv :: 64, 24
	m: mesh.Mesh
	defer mesh.destroy(&m)
	for j in 0 ..= nv do for i in 0 ..< nu {
		a := 2 * math.PI * f32(i) / nu
		// Flared, with a wavy hem at the bottom (like a skirt).
		f := 1 - f32(j) / nv
		r := 0.5 + 0.25 * f
		z := 1.5 * f32(j) / nv + 0.08 * f * f * math.sin(6 * a)
		append(&m.positions, [3]f32{r * math.cos(a), r * math.sin(a), z})
	}
	idx :: proc(i, j: int) -> u32 { return u32(j * nu + i % nu) }
	for j in 0 ..< nv do for i in 0 ..< nu do append(&m.indices, idx(i, j), idx(i + 1, j), idx(i + 1, j + 1), idx(i, j), idx(i + 1, j + 1), idx(i, j + 1))
	opts := DEFAULT_QUAD
	opts.target = 0.12
	out, poly, _, err := quad(m, opts)
	defer { mesh.destroy(&out); delete(poly) }
	testing.expect_value(t, err, Error.None)
	c := check_quads(t, out, poly, opts.target)
	picture("tube.png", out, poly, {1, -0.4, -0.3})
	testing.expectf(t, c.manifold, "not manifold: %v", c)
	hm, _, _ := mesh.halfedge_from_mesh(out, context.temp_allocator)
	loops := mesh.boundary_loops(&hm, context.temp_allocator)
	testing.expectf(t, len(loops) == 2, "%d boundary loops, want the tube's two ends", len(loops))
	for p in out.positions do testing.expectf(t, p.z > -0.08 - 1e-4 && p.z < 1.5 + 1e-4, "vertex %v beyond the tube's ends", p)
}
