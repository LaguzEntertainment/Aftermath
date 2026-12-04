package bake

import "core:testing"
import "aftermath:mesh"

// A lone convex cube: every vertex is open to the sky (AO 1); 1 and 4
// threads agree.
@(test)
test_ao_convex_cube :: proc(t: ^testing.T) {
	m := mesh.make_test_cube()
	defer mesh.destroy(&m)
	a := vertex_visibility(m, threads = 1)
	b := vertex_visibility(m, threads = 4)
	defer { delete(a); delete(b) }
	for v in 0 ..< len(a) {
		testing.expectf(t, a[v] > 0.99, "vertex %d: visibility %v on a convex cube", v, a[v])
		testing.expect(t, a[v] == b[v], "thread counts differ")
	}
}
