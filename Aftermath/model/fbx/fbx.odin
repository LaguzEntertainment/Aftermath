package fbx

// FBX import through ufbx (third_party/ufbx, MIT) and a small C shim
// (native/aftermath_fbx.c), both in lib/aftermath_fbx.lib (see
// ../../build_deps.bat). The shim returns world-space triangle corners with
// normals and the first UV set, converted to Y up; here they are welded into
// a model.Scene like every other format.
//
// Importing this package registers the loader: model.load then reads .fbx.
// A tool that doesn't import it doesn't link ufbx.
//
// Taken from OzoneUV's fbx.odin and native/ozone_fbx.c.

import "base:runtime"
import "core:fmt"
import "core:math/linalg"
import "core:strings"
import "aftermath:mesh"
import "aftermath:model"

when ODIN_OS == .Windows {
	foreign import ufbx_lib {"lib/aftermath_fbx.lib", "system:ucrt.lib", "system:msvcrt.lib"}
} else {
	foreign import ufbx_lib {"lib/aftermath_fbx.a", "system:m"}
}

@(init)
register :: proc "contextless" () {
	context = runtime.default_context()
	model.register_loader(".fbx", load_fbx)
}

@(private = "file")
Fbx_Mesh :: struct {
	positions:   [^]f32,
	normals:     [^]f32,
	uvs:         [^]f32,
	face_ids:    [^]u32, // per triangle: the file's polygon
	face_material: [^]i32, // per triangle: material (-1: none)
	corners:     u32,
	material_count: u32,
	tex_file:     [^]cstring, // per material: base colour texture file (resolved), or nil
	tex_relative: [^]cstring, // per material: as written in the file, or nil
	tex_data:     [^][^]u8,   // per material: embedded texture bytes, or nil
	tex_size:     [^]uint,
	has_uvs:     i32,
	has_normals: i32,
	error:       [512]u8,
	face_node:      [^]u32,     // per triangle: index into the mesh nodes
	node_count:     u32,
	node_names:     [^]cstring, // per node (may be nil)
	node_matrix:    [^]f64,     // per node: 12 doubles, 4 columns
	material_names: [^]cstring, // per material (may be nil)
	material_color: [^]f32,     // per material: RGBA
}

@(private = "file", default_calling_convention = "c")
foreign ufbx_lib {
	aftermath_fbx_load :: proc(path: cstring, out: ^Fbx_Mesh) -> i32 ---
	aftermath_fbx_free :: proc(m: ^Fbx_Mesh) ---
}

load_fbx :: proc(path: string) -> (s: model.Scene, ok: bool) {
	fm: Fbx_Mesh
	if aftermath_fbx_load(strings.clone_to_cstring(path, context.temp_allocator), &fm) == 0 {
		model.set_load_error(fmt.tprintf("FBX: %s", strings.trim_right_null(string(fm.error[:]))))
		return
	}
	defer aftermath_fbx_free(&fm)
	b: mesh.Builder
	defer mesh.builder_destroy(&b)
	for c in 0 ..< int(fm.corners) {
		p := [3]f32{fm.positions[3 * c], fm.positions[3 * c + 1], fm.positions[3 * c + 2]}
		append(&b.mesh.indices, mesh.builder_add(&b, p))
		append(&b.mesh.normals, [3]f32{fm.normals[3 * c], fm.normals[3 * c + 1], fm.normals[3 * c + 2]})
		if fm.has_uvs != 0 do append(&b.mesh.uvs, [2]f32{fm.uvs[2 * c], fm.uvs[2 * c + 1]})
	}
	s.mesh = b.mesh
	nt := int(fm.corners) / 3
	for t in 0 ..< nt do append(&s.face_poly, i32(fm.face_ids[t]))
	// The mesh nodes (name, transform).
	for i in 0 ..< int(fm.node_count) {
		w := linalg.MATRIX4F32_IDENTITY
		for k in 0 ..< 4 do for j in 0 ..< 3 do w[j, k] = f32(fm.node_matrix[12 * i + 3 * k + j])
		name := fm.node_names[i] != nil ? string(fm.node_names[i]) : fmt.tprintf("object_%d", i)
		append(&s.objects, model.Object{name = strings.clone(name), group = strings.clone(name), world = w})
	}
	for t in 0 ..< nt do append(&s.face_object, i32(fm.face_node[t]))
	// Materials with their base colour textures: embedded in the FBX, else
	// the file found as written, next to the FBX, or in a textures folder there.
	for i in 0 ..< int(fm.material_count) {
		name := fm.material_names[i] != nil ? string(fm.material_names[i]) : fmt.tprintf("material_%d", i)
		mt := model.Material{name = strings.clone(name)}
		for k in 0 ..< 4 do mt.base_color[k] = fm.material_color[4 * i + k]
		if fm.tex_data[i] != nil && fm.tex_size[i] > 0 {
			bytes := fm.tex_data[i][:fm.tex_size[i]]
			mt.embedded = model.add_embedded(&s, bytes)
			mt.image = model.image_from_bytes(bytes)
		}
		found := false
		if fm.tex_relative[i] != nil do mt.texture, found = model.texture_path_near_model(path, string(fm.tex_relative[i]))
		if !found && fm.tex_file[i] != nil {
			delete(mt.texture)
			mt.texture, found = model.texture_path_near_model(path, string(fm.tex_file[i]))
		}
		if mt.image.w == 0 && found do mt.image = model.image_near_model(path, mt.texture)
		append(&s.materials, mt)
	}
	if fm.material_count > 0 do for t in 0 ..< nt {
		mat := fm.face_material[t]
		append(&s.face_material, mat >= 0 && int(mat) < len(s.materials) ? mat : -1)
	}
	return s, true
}
