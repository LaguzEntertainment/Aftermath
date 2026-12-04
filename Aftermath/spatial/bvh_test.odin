package spatial

import "core:math/linalg"
import "core:testing"
import "aftermath:mesh"

// Rays against the unit cube: the BVH must find what a brute-force test over
// every triangle finds.
@(test)
test_raycast_matches_brute_force :: proc(t: ^testing.T) {
	m := mesh.make_test_cube()
	defer mesh.destroy(&m)
	b := bvh_build(m)
	defer bvh_destroy(&b)
	origins := [][3]f32{{0.3, 0.4, -2}, {0.5, 3, 0.5}, {-1, 0.2, 0.7}, {2, 2, 2}, {0.5, 0.5, 0.5}}
	targets := [][3]f32{{0.3, 0.4, 0.5}, {0.5, 0, 0.5}, {1, 0.2, 0.7}, {0.5, 0.5, 0.5}, {0.9, 0.1, 0.2}}
	for o, i in origins {
		d := linalg.normalize(targets[i] - o)
		tb, fb, okb := raycast(&b, o, d)
		// brute force
		best := max(f32)
		bf := -1
		for f in 0 ..< mesh.triangle_count(m) {
			p0 := mesh.corner(m, f, 0)
			e1, e2 := mesh.corner(m, f, 1) - p0, mesh.corner(m, f, 2) - p0
			pv := linalg.cross(d, e2)
			det := linalg.dot(e1, pv)
			if abs(det) < 1e-12 do continue
			tv := o - p0
			u := linalg.dot(tv, pv) / det
			qv := linalg.cross(tv, e1)
			v := linalg.dot(d, qv) / det
			h := linalg.dot(e2, qv) / det
			if u >= 0 && v >= 0 && u + v <= 1 && h > 0 && h < best { best = h; bf = f }
		}
		testing.expectf(t, okb == (bf >= 0), "ray %d: hit %v, brute force %v", i, okb, bf >= 0)
		if okb && bf >= 0 do testing.expectf(t, abs(tb - best) < 1e-5, "ray %d: distance %v vs %v (faces %d, %d)", i, tb, best, fb, bf)
	}
}

@(test)
test_occluded :: proc(t: ^testing.T) {
	m := mesh.make_test_cube()
	defer mesh.destroy(&m)
	b := bvh_build(m)
	defer bvh_destroy(&b)
	testing.expect(t, occluded(&b, {0.5, 0.5, -1}, {0, 0, 1}, 10), "the cube blocks a ray through it")
	testing.expect(t, !occluded(&b, {0.5, 0.5, -1}, {0, 0, 1}, 0.5), "nothing before t_max")
	testing.expect(t, !occluded(&b, {0.5, 0.5, -1}, {0, 0, -1}, 10), "a ray away from the cube")
}
