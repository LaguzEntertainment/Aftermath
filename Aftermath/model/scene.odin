package model

// Reading and writing model files. A file becomes a Scene: the welded
// geometry (mesh.Mesh, embedded with `using`, so scene.positions and
// scene.mesh both work) plus what the file says beyond geometry: materials
// with their base colour textures, objects, the polygons the triangles came
// from, and textures embedded in the file, so that a writer can give the
// file back the way it came.
//
// Formats in: glTF 2.0 (.gltf, .glb), OBJ, Collada (.dae), Alembic (.abc),
// FBX (package model/fbx, which registers itself), and anything a converter
// plugin turns into glTF (converters.ini). Out: glTF/GLB, OBJ, binary FBX,
// Alembic, and GLB pieces (write_glb).
//
// Taken from OzoneUV's Scene and its export metadata; OzoneUV's parallel
// `images` / `material_names` / `face_mat` lists are one Material list here.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "aftermath:bitmap"
import "aftermath:mesh"

Material :: struct {
	name:       string,
	base_color: [4]f32,       // base colour factor (RGBA, linear; 1 = white)
	image:      bitmap.Image, // decoded base colour texture; w == 0: none
	texture:    string,       // its file: the path found, else as the file wrote it ("" none)
	embedded:   int,          // the texture as embedded in the source: 1 + index into Scene.embedded; 0: none
}

Object :: struct {
	name:  string,          // OBJ "o" / glTF node / FBX model / Collada node name ("" if none)
	group: string,          // OBJ "g" group; glTF / FBX / Collada: the mesh or geometry name
	world: matrix[4, 4]f32, // identity for OBJ
}

Scene :: struct {
	using mesh:  mesh.Mesh,          // face_material indexes materials
	materials:   [dynamic]Material,
	objects:     [dynamic]Object,    // empty if unknown
	face_object: [dynamic]i32,       // per triangle: index into objects; empty if unknown
	face_poly:   [dynamic]i32,       // per triangle: the file's polygon it came from (consecutive); empty if all were triangles
	mtllibs:     [dynamic]string,    // OBJ: the mtllib files, as resolved paths
	embedded:    [dynamic][]u8,      // textures embedded in the source, each once (Material.embedded)
	welded:      int,                // vertices `load` merged to close cracks
}

// The program writing files: the generator / creator field of glTF, FBX and
// Alembic files and the comment at the top of OBJ files. glTF, FBX and OBJ
// get "name (note)" when there is a note (OzoneUV: "OzoneUV (UV unwrapper)").
program_name := "Aftermath"
program_note := ""

@(private)
program_label :: proc() -> string {
	return program_note == "" ? program_name : fmt.tprintf("%s (%s)", program_name, program_note)
}

Error :: enum {
	None,
	Cannot_Read,
	Bad_File,
	Unsupported,
	No_Triangles,
	Cannot_Write,
}

material_destroy :: proc(mat: ^Material) {
	delete(mat.name)
	bitmap.destroy(&mat.image)
	delete(mat.texture)
	mat^ = {}
}

scene_destroy :: proc(s: ^Scene) {
	mesh.destroy(&s.mesh)
	for &mat in s.materials do material_destroy(&mat)
	delete(s.materials)
	for o in s.objects { delete(o.name); delete(o.group) }
	delete(s.objects)
	delete(s.face_object)
	delete(s.face_poly)
	for p in s.mtllibs do delete(p)
	delete(s.mtllibs)
	for b in s.embedded do delete(b)
	delete(s.embedded)
	s^ = {}
}

// Keeps a texture embedded in the source (each distinct byte string once);
// returns 1 + its index, for Material.embedded.
add_embedded :: proc(s: ^Scene, b: []u8) -> int {
	for e, i in s.embedded do if len(e) == len(b) && string(e) == string(b) do return i + 1
	c := make([]u8, len(b))
	copy(c, b)
	append(&s.embedded, c)
	return len(s.embedded)
}

// The encoded texture of a material (embedded or read from its file), or nil.
material_texture_bytes :: proc(s: Scene, mat: Material, allocator := context.temp_allocator) -> []u8 {
	if mat.embedded > 0 && mat.embedded <= len(s.embedded) do return s.embedded[mat.embedded - 1]
	if mat.texture == "" do return nil
	data, err := read_file(mat.texture, allocator)
	return err ? nil : data
}

// A loader for one or more extensions (lower case, with the dot). Packages
// with C libraries (model/fbx) register theirs from an @(init) procedure,
// so only tools that import them link them.
Loader :: proc(path: string) -> (s: Scene, ok: bool) // on failure: set_load_error(reason)

@(private) loaders: map[string]Loader

register_loader :: proc(ext: string, l: Loader) {
	if loaders == nil do loaders = make(map[string]Loader)
	loaders[ext] = l
}

// Loads a model by its extension. On failure, `detail` says why in words
// (temp-allocated). Welds positions, closes float-noise cracks, computes
// smooth normals where the file has none, and records polygons.
load :: proc(path: string) -> (s: Scene, err: Error, detail: string) {
	ext := strings.to_lower(filepath.ext(path), context.temp_allocator)
	mesh_load_error = ""
	ok: bool
	switch ext {
	case ".gltf", ".glb":
		s, ok = load_gltf(path)
	case ".obj":
		s, ok = load_obj(path)
	case ".dae":
		s, ok = load_dae(path)
	case ".abc":
		s, ok = load_abc(path)
	case:
		if l, found := loaders[ext]; found {
			s, ok = l(path)
		} else {
			// Everything else goes through a converter plugin (converters.odin):
			// .blend and USD via Blender, or whatever converters.ini adds.
			glb, cerr := convert_to_glb(path)
			if cerr != "" do return {}, .Unsupported, cerr
			s, ok = load_gltf(glb)
			remove_file(glb)
		}
	}
	if !ok do return {}, .Bad_File, mesh_load_error != "" ? mesh_load_error : "cannot read the file"
	if mesh.triangle_count(s.mesh) == 0 {
		scene_destroy(&s)
		return {}, .No_Triangles, "no triangles in the file"
	}
	s.welded = mesh.weld_cracks(&s.mesh)
	if len(s.normals) != len(s.indices) do mesh.compute_smooth_normals(&s.mesh)
	polygons_finish(&s)
	return
}

@(private)
mime_of :: proc(bytes: []u8) -> string {
	if len(bytes) >= 4 && bytes[0] == 0x89 && bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G' do return "image/png"
	if len(bytes) >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 do return "image/jpeg"
	return ""
}


// For registered loaders: why the load failed (shown to the user).
set_load_error :: proc(reason: string) { mesh_load_error = reason }
