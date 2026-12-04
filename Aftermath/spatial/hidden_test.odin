package spatial

import "core:testing"
import "aftermath:mesh"

// A cube lying on a bigger flat plate: the cube's bottom faces sit against
// the plate and can never be seen; its other faces can.
@(test)
test_hidden_faces :: proc(t: ^testing.T) {
	m := mesh.make_test_cube()
	defer mesh.destroy(&m)
	b := u32(len(m.positions))
	append(&m.positions, [3]f32{-2, -2, 0}, [3]f32{3, -2, 0}, [3]f32{3, 3, 0}, [3]f32{-2, 3, 0})
	append(&m.indices, b, b + 1, b + 2, b, b + 2, b + 3) // facing +z, under the cube's bottom (z = 0)
	hidden := hidden_faces(m)
	defer delete(hidden)
	for f in 0 ..< 12 {
		bottom := mesh.face_centre(m, f).z < 0.01
		testing.expectf(t, hidden[f] == bottom, "cube face %d (bottom %v): hidden %v", f, bottom, hidden[f])
	}
}
