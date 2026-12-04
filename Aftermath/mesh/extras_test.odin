package mesh

import "core:testing"

// Smoke tests for the code taken from OzoneUV (feature lines, cross field,
// copies): they run, give values of the right size and range, and repeat.

@(private = "file")
two_cubes :: proc() -> (m: Mesh) {
	m = make_test_cube()
	c := make_test_cube()
	defer destroy(&c)
	base := u32(len(m.positions))
	for p in c.positions do append(&m.positions, p + {3, 0, 0})
	for i in c.indices do append(&m.indices, base + i)
	return
}

@(test)
test_feature_lines_and_cross_field :: proc(t: ^testing.T) {
	m := make_test_cube()
	defer destroy(&m)
	s := feature_line_strength(m)
	defer delete(s)
	testing.expect_value(t, len(s), len(m.indices)) // per corner
	for x in s do testing.expect(t, x >= 0 && x <= 1, "strength outside 0..1")
	f := cross_field(m)
	defer cross_field_destroy(&f)
	testing.expect_value(t, len(f.dir), triangle_count(m))
	for d, i in f.dir {
		n := face_normal(m, i)
		testing.expectf(t, abs(d.x * n.x + d.y * n.y + d.z * n.z) < 1e-4, "face %d: the cross is not in the face's plane", i)
	}
}

@(test)
test_find_copies_of_a_cube :: proc(t: ^testing.T) {
	m := two_cubes()
	defer destroy(&m)
	borders := make([]bool, len(m.indices), context.temp_allocator)
	unit, count := find_units(m, borders)
	defer delete(unit)
	testing.expect_value(t, count, 2)
	matches := find_copies(m, unit, count) // per unit; master < 0: not a copy
	defer { for mt in matches { delete(mt.faces); delete(mt.corner) }; delete(matches) }
	testing.expect_value(t, len(matches), 2)
	copies := 0
	for mt in matches do if mt.master >= 0 do copies += 1
	testing.expectf(t, copies == 1 && matches[1].master == 0, "copies %d, second cube's master %d", copies, matches[1].master)
}
