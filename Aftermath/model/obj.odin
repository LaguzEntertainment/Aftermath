package model


// Wavefront OBJ reader (taken from OzoneUV mesh.odin).

import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"


@(private = "file")
obj_index :: proc(s: string, count: int) -> (int, bool) {
	if s == "" do return -1, true
	v, ok := strconv.parse_int(s)
	if !ok || v == 0 do return 0, false
	i := v > 0 ? v - 1 : count + v // negative = relative to the end
	if i < 0 || i >= count do return 0, false
	return i, true
}

load_obj :: proc(path: string) -> (m: Scene, ok: bool) {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		mesh_load_error = "cannot read the file"
		return
	}
	defer delete(data)

	pos: [dynamic][3]f32
	tex: [dynamic][2]f32
	nrm: [dynamic][3]f32
	defer { delete(pos); delete(tex); delete(nrm) }
	b: Builder
	defer delete(b.index)

	// Each face corner: position, texcoord, normal indices (-1 = absent).
	Corner :: struct { v, t, n: int }
	face: [dynamic]Corner
	defer delete(face)
	all_have_uv, all_have_normal := true, true
	corner_uv: [dynamic][2]f32
	corner_n: [dynamic][3]f32 // zero vector = "compute it"
	corner_v: [dynamic]int
	defer { delete(corner_uv); delete(corner_n); delete(corner_v) }
	// Materials: "usemtl" per face, base colour textures from the "mtllib" files.
	mat_names := make(map[string]i32)
	defer { for k in mat_names do delete(k); delete(mat_names) }
	mtl_files: [dynamic]string
	defer { for f in mtl_files do delete(f); delete(mtl_files) }
	tri_mat: [dynamic]i32
	poly_count: i32 // the polygon being added (Scene.face_poly)
	defer delete(tri_mat)
	current_mat: i32 = -1
	// Objects ("o") and groups ("g") for the export: one Object per pair.
	obj_ids := make(map[[2]string]i32)
	defer { for k in obj_ids { delete(k[0]); delete(k[1]) }; delete(obj_ids) }
	cur_o, cur_g := "", ""
	defer { delete(cur_o); delete(cur_g) }
	cur_obj: i32 = -1

	text := string(data)
	line_no := 0
	for line_raw in strings.split_lines_iterator(&text) {
		line_no += 1
		line := strings.trim_space(line_raw)
		if len(line) < 2 || line[0] == '#' do continue
		// Split without allocating (a face with more than 64 corners is cut short).
		field_buf: [64]string
		nf := 0
		rest := line
		for f in strings.fields_iterator(&rest) {
			if nf < len(field_buf) { field_buf[nf] = f; nf += 1 }
		}
		fields := field_buf[:nf]
		switch fields[0] {
		case "v":
			if len(fields) < 4 do continue
			p: [3]f32
			for k in 0 ..< 3 do p[k], _ = strconv.parse_f32(fields[1 + k])
			append(&pos, p)
		case "vt":
			if len(fields) < 3 do continue
			t: [2]f32
			for k in 0 ..< 2 do t[k], _ = strconv.parse_f32(fields[1 + k])
			append(&tex, t)
		case "usemtl":
			name := strings.trim_space(line[len("usemtl"):])
			current_mat = obj_material(&mat_names, &b.mesh, name)
		case "mtllib":
			append(&mtl_files, strings.clone(strings.trim_space(line[len("mtllib"):])))
		case "o", "g":
			name := strings.trim_space(line[1:])
			if fields[0] == "o" { delete(cur_o); cur_o = strings.clone(name) }
			else { delete(cur_g); cur_g = strings.clone(name) }
			cur_obj = -1 // looked up at the next face
		case "vn":
			if len(fields) < 4 do continue
			n: [3]f32
			for k in 0 ..< 3 do n[k], _ = strconv.parse_f32(fields[1 + k])
			append(&nrm, n)
		case "f":
			clear(&face)
			for f in fields[1:] {
				part_buf: [3]string
				nparts := 0
				f_rest := f
				for p in strings.split_iterator(&f_rest, "/") {
					if nparts < 3 { part_buf[nparts] = p; nparts += 1 }
				}
				parts := part_buf[:nparts]
				c := Corner{-1, -1, -1}
				good: bool
				c.v, good = obj_index(parts[0], len(pos))
				if !good || c.v < 0 {
					mesh_load_error = fmt.tprintf("bad face index on line %d", line_no)
					scene_destroy(&b.mesh)
					return {}, false
				}
				if len(parts) > 1 do c.t, good = obj_index(parts[1], len(tex))
				if good && len(parts) > 2 do c.n, good = obj_index(parts[2], len(nrm))
				if !good {
					mesh_load_error = fmt.tprintf("bad face index on line %d", line_no)
					scene_destroy(&b.mesh)
					return {}, false
				}
				append(&face, c)
			}
			if cur_obj < 0 {
				key := [2]string{cur_o, cur_g}
				found: bool
				if cur_obj, found = obj_ids[key]; !found {
					cur_obj = i32(len(b.mesh.objects))
					obj_ids[{strings.clone(cur_o), strings.clone(cur_g)}] = cur_obj
					append(&b.mesh.objects, Object{name = strings.clone(cur_o), group = strings.clone(cur_g), world = linalg.MATRIX4F32_IDENTITY})
				}
			}
			// Fan triangulation (fine for the convex polygons OBJ files hold).
			for k in 1 ..< len(face) - 1 {
				append(&b.mesh.face_object, cur_obj)
				append(&tri_mat, current_mat)
				append(&b.mesh.face_poly, poly_count)
				for c in ([3]Corner{face[0], face[k], face[k + 1]}) {
					append(&corner_v, c.v)
					if c.t >= 0 do append(&corner_uv, tex[c.t])
					else { append(&corner_uv, [2]f32{}); all_have_uv = false }
					if c.n >= 0 do append(&corner_n, nrm[c.n])
					else { append(&corner_n, [3]f32{}); all_have_normal = false }
				}
			}
			poly_count += 1
		}
	}

	// OBJ positions are already shared by index; weld them anyway, since some
	// exporters write duplicates at UV seams.
	for v in corner_v do append(&b.mesh.indices, builder_add(&b, pos[v]))
	if all_have_uv do for t in corner_uv do append(&b.mesh.uvs, t)
	if all_have_normal do for n in corner_n do append(&b.mesh.normals, linalg.normalize0(n))
	if len(mat_names) > 0 {
		for t in tri_mat do append(&b.mesh.face_material, t)
		load_mtl_textures(path, mtl_files[:], mat_names, &b.mesh)
	}
	for f in mtl_files {
		p, _ := filepath.join({filepath.dir(path), f}, context.temp_allocator)
		append(&b.mesh.mtllibs, strings.clone(p))
	}
	return b.mesh, true
}

// Base colour textures ("map_Kd") of the materials the faces use. The file
// name is the last field (options such as -s come before it); it is looked
// for next to the .mtl, then by its bare name.
@(private = "file")
load_mtl_textures :: proc(obj_path: string, files: []string, names: map[string]i32, m: ^Scene) {
	dir := filepath.dir(obj_path)
	for f in files {
		mtl_path, _ := filepath.join({dir, f}, context.temp_allocator)
		data, err := os.read_entire_file(mtl_path, context.temp_allocator)
		if err != nil do continue
		text := string(data)
		current: i32 = -1
		for line_raw in strings.split_lines_iterator(&text) {
			line := strings.trim_space(line_raw)
			switch {
			case strings.has_prefix(line, "newmtl"):
				current = names[strings.trim_space(line[len("newmtl"):])] or_else -1
			case strings.has_prefix(line, "Kd ") && current >= 0:
				f := strings.fields(line, context.temp_allocator)
				if len(f) >= 4 do for k in 0 ..< 3 do m.materials[current].base_color[k], _ = strconv.parse_f32(f[1 + k])
			case strings.has_prefix(line, "map_Kd") && current >= 0 && m.materials[current].image.w == 0:
				rest := strings.trim_space(line[len("map_Kd"):])
				fields := strings.fields(rest, context.temp_allocator)
				if len(fields) == 0 do continue
				name := fields[len(fields) - 1]
				if !strings.has_prefix(fields[0], "-") do name = rest // a plain name may contain spaces
				name, _ = strings.replace_all(name, "\\", "/", context.temp_allocator)
				p, _ := filepath.join({dir, name}, context.temp_allocator)
				img := image_from_file(p)
				if img.w == 0 {
					p2, _ := filepath.join({dir, filepath.base(name)}, context.temp_allocator)
					img = image_from_file(p2)
					if img.w > 0 do p = p2
				}
				m.materials[current].image = img
				delete(m.materials[current].texture)
				m.materials[current].texture = strings.clone(p)
			}
		}
	}
}
// The material of an OBJ "usemtl" name, added if new.
@(private = "package")
obj_material :: proc(names: ^map[string]i32, m: ^Scene, name: string) -> i32 {
	if id, found := names[name]; found do return id
	id := i32(len(names))
	names[strings.clone(name)] = id
	append(&m.materials, Material{name = strings.clone(name), base_color = 1})
	return id
}
