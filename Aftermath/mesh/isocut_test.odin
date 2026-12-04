package mesh

import "core:math"
import "core:math/linalg"
import "core:testing"

// An n x n grid of squares in the xy plane, from (0,0) to (1,1), facing +z.
make_test_grid :: proc(n: int) -> (m: Mesh) {
	for y in 0 ..= n do for x in 0 ..= n do append(&m.positions, [3]f32{f32(x) / f32(n), f32(y) / f32(n), 0})
	for y in 0 ..< n do for x in 0 ..< n {
		i := u32(y * (n + 1) + x)
		j := i + u32(n + 1)
		append(&m.indices, i, i + 1, j + 1, i, j + 1, j)
	}
	return
}

@(private = "file")
total_area :: proc(m: Mesh) -> f32 {
	a: f32
	for t in 0 ..< triangle_count(m) do a += face_area(m, t)
	return a
}

@(test)
test_split_two_labels :: proc(t: ^testing.T) {
	m := make_test_grid(7) // odd: the border x = 0.47 runs through triangles
	defer destroy(&m)
	nv := len(m.positions)
	s0 := make([]f32, nv, context.temp_allocator)
	s1 := make([]f32, nv, context.temp_allocator)
	for p, v in m.positions { s1[v] = p.x + 0.03; s0[v] = 1 - p.x - 0.03 } // equal at x = 0.47, mid-edge
	out, label, parent := split_by_scores(m, {s0, s1})
	defer { destroy(&out); delete(label); delete(parent) }

	testing.expectf(t, abs(total_area(out) - total_area(m)) < 1e-5, "area %v vs %v", total_area(out), total_area(m))
	for f in 0 ..< triangle_count(out) {
		n := linalg.cross(corner(out, f, 1) - corner(out, f, 0), corner(out, f, 2) - corner(out, f, 0))
		testing.expectf(t, n.z > 0, "face %d flipped", f)
		cx := face_centre(out, f).x
		want := i32(cx < 0.47 ? 0 : 1)
		testing.expectf(t, label[f] == want, "face %d at x=%v has label %d", f, cx, label[f])
	}
	// The crossings lie on the border.
	for p in out.positions[nv:] do testing.expectf(t, abs(p.x - 0.47) < 1e-5, "crossing at x=%v", p.x)
	// Each side is one connected piece.
	for l in 0 ..< 2 {
		keep := make([]bool, triangle_count(out), context.temp_allocator)
		for x, f in label do keep[f] = x == i32(l)
		side, from := extract(out, keep)
		adj := face_adjacency(side)
		_, count := face_components(adj, context.temp_allocator)
		testing.expectf(t, count == 1, "label %d in %d pieces", l, count)
		face_adjacency_destroy(&adj); destroy(&side); delete(from)
	}
}

@(test)
test_split_three_labels :: proc(t: ^testing.T) {
	m := make_test_grid(9)
	defer destroy(&m)
	nv := len(m.positions)
	s := [3][]f32{}
	for l in 0 ..< 3 {
		s[l] = make([]f32, nv, context.temp_allocator)
		ang := f32(l) * 2.0943951
		dir := [2]f32{math.cos(ang), math.sin(ang)}
		for p, v in m.positions do s[l][v] = 2 + linalg.dot(p.xy - 0.5, dir)
	}
	out, label, parent := split_by_scores(m, s[:])
	defer { destroy(&out); delete(label); delete(parent) }
	testing.expectf(t, abs(total_area(out) - total_area(m)) < 1e-5, "area %v vs %v", total_area(out), total_area(m))
	counts: [3]int
	for f in 0 ..< triangle_count(out) {
		n := linalg.cross(corner(out, f, 1) - corner(out, f, 0), corner(out, f, 2) - corner(out, f, 0))
		testing.expectf(t, n.z >= 0, "face %d flipped", f)
		counts[label[f]] += 1
	}
	for c, l in counts do testing.expectf(t, c > 0, "label %d empty", l)

	// Same input, same output.
	out2, label2, parent2 := split_by_scores(m, s[:])
	defer { destroy(&out2); delete(label2); delete(parent2) }
	same := len(out.indices) == len(out2.indices) && len(out.positions) == len(out2.positions)
	if same do for i in 0 ..< len(out.indices) do if out.indices[i] != out2.indices[i] do same = false
	if same do for i in 0 ..< len(out.positions) do if out.positions[i] != out2.positions[i] do same = false
	testing.expect(t, same, "two runs differ")
}

@(test)
test_smooth_fields :: proc(t: ^testing.T) {
	m := make_test_grid(10)
	defer destroy(&m)
	f := make([]f32, len(m.positions), context.temp_allocator)
	f[60] = 1 // a spike in the middle
	fs: Field_Smoother
	defer field_smoother_destroy(&fs)
	testing.expect(t, smooth_fields(&fs, m, 2, {f}))
	sum: f32
	for x in f do sum += x
	testing.expectf(t, abs(sum - 1) < 1e-4, "mass %v (diffusion keeps the sum)", sum)
	testing.expectf(t, f[60] < 0.5 && f[61] > 0, "not spread: %v %v", f[60], f[61])
}
