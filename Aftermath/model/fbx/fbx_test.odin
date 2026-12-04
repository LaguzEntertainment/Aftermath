package fbx

// Export and import round trips for every format, taken from OzoneUV's
// export_test.odin (its lightmap and stacking parts need the UV engine and
// stay with OzoneUV). Here, in package fbx, so .fbx reads too.

import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "aftermath:mesh"
import "aftermath:model"

// Two separate, identical cubes: object "A" (material "red") as it is, object
// "B" (material "blue") with a transform that moves, turns and mirrors it.
// UVs per corner from the positions.
@(private = "file")
two_cubes :: proc() -> (s: model.Scene) {
	c := mesh.make_test_cube()
	defer mesh.destroy(&c)
	mesh.compute_smooth_normals(&c)
	b: mesh.Builder
	defer mesh.builder_destroy(&b)
	world := linalg.matrix4_translate([3]f32{5, 1, 0}) * linalg.matrix4_rotate(f32(0.7), [3]f32{0, 1, 0}) * linalg.matrix4_scale([3]f32{-1, 1, 1})
	for o in 0 ..< 2 {
		w := o == 0 ? linalg.MATRIX4F32_IDENTITY : world
		order := o == 0 ? [3]int{0, 1, 2} : [3]int{0, 2, 1} // mirrored: winding turned, as the loaders do
		for t in 0 ..< mesh.triangle_count(c) {
			for k in order {
				p := c.positions[c.indices[3 * t + k]]
				q := w * [4]f32{p.x, p.y, p.z, 1}
				append(&b.mesh.indices, mesh.builder_add(&b, q.xyz))
				append(&b.mesh.normals, linalg.normalize0(linalg.transpose(linalg.inverse(linalg.matrix3_from_matrix4(w))) * c.normals[3 * t + k]))
				append(&b.mesh.uvs, [2]f32{p.x * 0.5 + p.z * 0.25, p.y * 0.5})
			}
			append(&b.mesh.face_material, i32(o))
		}
	}
	s.mesh = b.mesh
	for t in 0 ..< mesh.triangle_count(s.mesh) do append(&s.face_object, i32(t / 12))
	append(&s.objects, model.Object{name = strings.clone("A"), group = strings.clone("A_mesh"), world = linalg.MATRIX4F32_IDENTITY})
	append(&s.objects, model.Object{name = strings.clone("B"), group = strings.clone("B_mesh"), world = world})
	append(&s.materials, model.Material{name = strings.clone("red"), base_color = {1, 0, 0, 1}})
	append(&s.materials, model.Material{name = strings.clone("blue"), base_color = {0, 0, 1, 1}})
	return
}

// Objects and materials survive every format; positions come back in world
// space (glTF and FBX through the kept, mirroring node transform).
@(test)
test_formats_round_trip :: proc(t: ^testing.T) {
	m := two_cubes()
	defer model.scene_destroy(&m)
	nf := mesh.triangle_count(m.mesh)
	uv_index := make([]u32, len(m.indices), context.temp_allocator)
	for &x, i in uv_index do x = u32(i)
	dir := os.temp_directory(context.temp_allocator) or_else "."
	for ext in ([]string{".obj", ".glb", ".gltf", ".fbx"}) {
		path, _ := filepath.join({dir, strings.concatenate({"aftermath_export", ext}, context.temp_allocator)}, context.temp_allocator)
		saved := model.save_mesh(path, m, m.uvs[:], uv_index)
		m2, err, detail := model.load(path)
		defer model.scene_destroy(&m2)
		os.remove(path)
		if ext == ".obj" do os.remove(strings.concatenate({strings.trim_suffix(path, ".obj"), ".mtl"}, context.temp_allocator))
		same := saved && err == .None && mesh.triangle_count(m2.mesh) == nf && len(m2.face_object) == nf && len(m2.face_material) == nf && len(m2.objects) == 2
		names_ok, mats_ok := false, false
		worst_pos, worst_uv: f32
		if same {
			names_ok = (m2.objects[0].name == "A" || m2.objects[0].group == "A") && (m2.objects[1].name == "B" || m2.objects[1].group == "B")
			mats_ok = true
			for f in 0 ..< nf {
				mt := m2.face_material[f]
				if m2.face_object[f] != m.face_object[f] || mt < 0 || int(mt) >= len(m2.materials) || m2.materials[mt].name != m.materials[m.face_material[f]].name { mats_ok = false; break }
			}
			for c in 0 ..< len(m.indices) {
				worst_pos = max(worst_pos, linalg.length(m2.positions[m2.indices[c]] - m.positions[m.indices[c]]))
				if len(m2.uvs) == len(m2.indices) do worst_uv = max(worst_uv, linalg.length(m2.uvs[c] - m.uvs[c]))
			}
		}
		testing.expectf(t, same && names_ok && mats_ok && worst_pos < 1e-4 && worst_uv < 1e-5,
			"%s: saved %v, load %v %s, %d objects (names %v), materials per face %v, position error %.1e, UV error %.1e",
			ext, saved, err, detail, len(m2.objects), names_ok, mats_ok, worst_pos, worst_uv)
	}
}

// Unused UV entries are not written.
@(test)
test_obj_leaves_out_unused_uvs :: proc(t: ^testing.T) {
	m := two_cubes()
	defer model.scene_destroy(&m)
	uv_index := make([]u32, len(m.indices), context.temp_allocator)
	for &x, i in uv_index do x = u32(i)
	extra := make([][2]f32, len(m.uvs) + 5, context.temp_allocator)
	copy(extra, m.uvs[:])
	dir := os.temp_directory(context.temp_allocator) or_else "."
	path, _ := filepath.join({dir, "aftermath_export_compact.obj"}, context.temp_allocator)
	_ = model.save_obj(path, m, extra, uv_index)
	data, _ := os.read_entire_file(path, context.temp_allocator)
	os.remove(path)
	os.remove(strings.concatenate({strings.trim_suffix(path, ".obj"), ".mtl"}, context.temp_allocator))
	vt := strings.count(string(data), "\nvt ")
	testing.expectf(t, vt == len(m.indices), "%d UVs written, %d used (of %d)", vt, len(m.indices), len(extra))
}
