package model

import "aftermath:mesh"

// What the export writes besides positions, normals and UVs (export.odin,
// mesh.odin): the source file's objects and materials as the loaders
// recorded them, and the export options (a second UV set for lightmaps,
// leaving stacked copies out). Export_Prep is the part every writer shares:
// the triangles to write in object order, and the UV arrays compacted to the
// entries those triangles use (unused UV entries are not written).

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:strings"

// One object of the source file. The mesh is in world space; `world` is the
// transform the loader applied, so writers that keep transforms (glTF, FBX)
// write positions in the object's own space and the transform on its node.
texture_path_near_model :: proc(model_path, name: string) -> (path: string, found: bool) {
	n := name
	n = strings.trim_prefix(n, "file:///")
	n = strings.trim_prefix(n, "file://")
	n, _ = strings.replace_all(n, "%20", " ", context.temp_allocator)
	n, _ = strings.replace_all(n, "\\", "/", context.temp_allocator)
	if n == "" do return "", false
	dir := filepath.dir(model_path)
	base := filepath.base(n)
	tries := [4]string{
		n,
		filepath.join({dir, n}, context.temp_allocator) or_else "",
		filepath.join({dir, base}, context.temp_allocator) or_else "",
		filepath.join({dir, "textures", base}, context.temp_allocator) or_else "",
	}
	for t in tries do if t != "" && os.exists(t) && !os.is_dir(t) do return strings.clone(t), true
	return strings.clone(n), false
}

// `target` as a path relative to the folder `dir` (forward slashes), or as it
// is when no relative path exists (another drive).
relative_to :: proc(dir, target: string, allocator := context.temp_allocator) -> string {
	if target == "" do return ""
	abs_t, abs_d := absolute(target), absolute(dir)
	rel, err := filepath.rel(abs_d, abs_t, context.temp_allocator)
	out := err == nil ? rel : target
	s, _ := strings.replace_all(out, "\\", "/", allocator)
	return s
}

// `p` as an absolute path, worked out from the text alone (temp-allocated).
// Outside Windows filepath.abs asks the system (realpath), which fails for
// a file not written yet (the baked texture, written after the .mtl that
// names it) and resolves symbolic links in one path but not the other
// (macOS's /var -> /private/var); both gave an absolute path in the .mtl.
@(private = "file")
absolute :: proc(p: string) -> string {
	when ODIN_OS == .Windows {
		a, _ := filepath.abs(p, context.temp_allocator) // GetFullPathName: also from the text alone
		return a
	} else {
		if filepath.is_abs(p) {
			c, _ := filepath.clean(p, context.temp_allocator)
			return c
		}
		cwd, _ := os.get_working_directory(context.temp_allocator)
		j, _ := filepath.join({cwd, p}, context.temp_allocator)
		return j
	}
}

// Export options. Defaults write what the unwrap made, nothing more.
Export_Options :: struct {
	lightmap_uvs:   [][2]f32, // a second UV set (UV1 / TEXCOORD_1); nil: none
	lightmap_index: []u32,    // per corner, into lightmap_uvs
	drop_faces:     []bool,   // per triangle: leave it out (stacked copies); nil keeps all
	texture:        string,   // the baked chart texture (texbake.odin): one material with it on every face; "" keeps the file's materials
}

// One object as written: its polygons are prep.polys[first:end].
Export_Object :: struct {
	name:      string,
	group:     string,
	world:     matrix[4, 4]f32,
	first, end: int,
}

Export_Prep :: struct {
	uvs:      [][2]f32, // compacted: only entries the written corners use, in their original order
	uv_index: []u32,    // per corner, into uvs (dropped corners: 0)
	lm_uvs:   [][2]f32, // the same for the lightmap set (nil: none)
	lm_index: []u32,
	polys:    [][2]int, // polygons to write (face ranges, quads.odin), grouped by object
	objects:  []Export_Object,
	face_mat: []i32,    // per triangle: material (-1 none); nil without materials
	materials: []Material,
	embedded:  [][]u8,
	keep_vertex: []bool, // per mesh vertex: used by a written corner
	own_materials: bool, // materials made here (the baked texture), not the file's: OBJ writes its own .mtl
}

// Everything is in the temp allocator.
export_prepare :: proc(m: Scene, uvs: [][2]f32, uv_index: []u32, opt: Export_Options) -> (p: Export_Prep) {
	nf := mesh.triangle_count(m)
	keep := make([]bool, nf, context.temp_allocator)
	for f in 0 ..< nf do keep[f] = !(len(opt.drop_faces) == nf && opt.drop_faces[f])
	compact :: proc(keep: []bool, uvs: [][2]f32, index: []u32) -> ([][2]f32, []u32) {
		used := make([]i32, len(uvs), context.temp_allocator)
		for &u in used do u = -1
		for f in 0 ..< len(keep) do if keep[f] do for k in 0 ..< 3 do used[index[3 * f + k]] = 0
		out := make([dynamic][2]f32, 0, len(uvs), context.temp_allocator)
		for &u, i in used do if u == 0 { u = i32(len(out)); append(&out, uvs[i]) }
		idx := make([]u32, len(index), context.temp_allocator)
		for f in 0 ..< len(keep) do if keep[f] do for k in 0 ..< 3 do idx[3 * f + k] = u32(used[index[3 * f + k]])
		return out[:], idx
	}
	p.uvs, p.uv_index = compact(keep, uvs, uv_index)
	has_lm := len(opt.lightmap_index) == len(m.indices) && len(opt.lightmap_uvs) > 0
	if has_lm do p.lm_uvs, p.lm_index = compact(keep, opt.lightmap_uvs, opt.lightmap_index)
	p.keep_vertex = make([]bool, len(m.positions), context.temp_allocator)
	for f in 0 ..< nf do if keep[f] do for k in 0 ..< 3 do p.keep_vertex[m.indices[3 * f + k]] = true

	// Polygons by object (stable: file order within an object).
	has_obj := len(m.face_object) == nf && len(m.objects) > 0
	nobj := has_obj ? len(m.objects) : 1
	buckets := make([][dynamic][2]int, nobj, context.temp_allocator)
	for r in polygon_ranges(m) {
		if !keep[r.x] do continue // a polygon's triangles all belong to one chart
		o := has_obj ? int(m.face_object[r.x]) : 0
		if o < 0 || o >= nobj do o = 0
		if buckets[o] == nil do buckets[o] = make([dynamic][2]int, context.temp_allocator)
		append(&buckets[o], r)
	}
	polys := make([dynamic][2]int, 0, nf, context.temp_allocator)
	objects := make([dynamic]Export_Object, context.temp_allocator)
	for b, o in buckets {
		if len(b) == 0 do continue
		eo := Export_Object{world = linalg.MATRIX4F32_IDENTITY, first = len(polys)}
		if has_obj {
			src := m.objects[o]
			eo.name, eo.group, eo.world = src.name, src.group, src.world
		}
		append(&polys, ..b[:])
		eo.end = len(polys)
		append(&objects, eo)
	}
	p.polys, p.objects = polys[:], objects[:]
	if opt.texture != "" {
		// The baked texture replaces the file's materials: it holds every chart's texture.
		p.face_mat = make([]i32, nf, context.temp_allocator)
		p.materials = make([]Material, 1, context.temp_allocator)
		p.materials[0] = {name = "baked_texture", base_color = {1, 1, 1, 1}, texture = opt.texture}
		p.own_materials = true
	} else if len(m.face_material) == nf && len(m.materials) > 0 {
		p.face_mat = m.face_material[:]
		p.materials = m.materials[:]
		p.embedded = m.embedded[:]
	}
	return
}

// The display name of an object (glTF node, FBX model).
export_object_name :: proc(o: Export_Object, i: int) -> string {
	if o.name != "" do return o.name
	if o.group != "" do return o.group
	return fmt.tprintf("object_%d", i)
}

// The corners of polygon r to write as one face (both UV sets must keep it
// whole), else nil: write its triangles.
export_polygon :: proc(m: Scene, p: Export_Prep, r: [2]int) -> []int {
	corners, ok := polygon_outline(m, r, p.uv_index)
	if !ok do return nil
	if p.lm_index != nil {
		c2, ok2 := polygon_outline(m, r, p.lm_index)
		if !ok2 || len(c2) != len(corners) do return nil
		for c, i in corners do if c2[i] != c do return nil
	}
	return corners
}

// How an object's transform is kept: positions go through `to_local`,
// normals through `normal_to_local` (then normalised); a mirroring
// transform (det < 0) reverses the winding the loader had turned back.
// ok = false: not invertible; the writer keeps world space.
Object_Frame :: struct {
	to_local:        matrix[4, 4]f32,
	normal_to_local: matrix[3, 3]f32,
	flip:            bool,
	identity:        bool,
}

object_frame :: proc(world: matrix[4, 4]f32) -> (fr: Object_Frame, ok: bool) {
	if world == linalg.MATRIX4F32_IDENTITY do return {to_local = linalg.MATRIX4F32_IDENTITY, normal_to_local = linalg.MATRIX3F32_IDENTITY, identity = true}, true
	m3 := linalg.matrix3_from_matrix4(world)
	det := linalg.determinant(m3)
	scale: f32
	for i in 0 ..< 3 do for j in 0 ..< 3 do scale = max(scale, abs(m3[i, j]))
	if !(abs(det) > 1e-9 * scale * scale * scale) || math.is_nan(det) do return {}, false
	fr.to_local = linalg.inverse(world)
	fr.normal_to_local = linalg.transpose(m3)
	fr.flip = det < 0
	return fr, true
}

// A transform as FBX translation, rotation (Euler XYZ, degrees) and scaling.
// ok = false when it has shear (no exact TRS).
matrix_to_trs :: proc(w: matrix[4, 4]f32) -> (t, r_deg, s: [3]f64, ok: bool) {
	m: matrix[4, 4]f64
	for i in 0 ..< 4 do for j in 0 ..< 4 do m[i, j] = f64(w[i, j])
	t = {m[0, 3], m[1, 3], m[2, 3]}
	col := [3][3]f64{{m[0, 0], m[1, 0], m[2, 0]}, {m[0, 1], m[1, 1], m[2, 1]}, {m[0, 2], m[1, 2], m[2, 2]}}
	for k in 0 ..< 3 do s[k] = linalg.length(col[k])
	if s.x == 0 || s.y == 0 || s.z == 0 do return
	if linalg.dot(linalg.cross(col[0], col[1]), col[2]) < 0 do s.x = -s.x
	rm: matrix[3, 3]f64
	for k in 0 ..< 3 do for j in 0 ..< 3 do rm[j, k] = col[k][j] / s[k]
	// R = Rz * Ry * Rx (FBX's default rotation order, X first).
	sy := clamp(-rm[2, 0], -1, 1)
	ry := math.asin(sy)
	rx, rz: f64
	if abs(sy) < 0.99999 {
		rx = math.atan2(rm[2, 1], rm[2, 2])
		rz = math.atan2(rm[1, 0], rm[0, 0])
	} else {
		rx = math.atan2(-rm[1, 2], rm[1, 1])
		rz = 0
	}
	r_deg = {math.to_degrees(rx), math.to_degrees(ry), math.to_degrees(rz)}
	// Check: put it back together.
	cx, sx := math.cos(rx), math.sin(rx)
	cy, sny := math.cos(ry), math.sin(ry)
	cz, sz := math.cos(rz), math.sin(rz)
	Rx := matrix[3, 3]f64{1, 0, 0, 0, cx, -sx, 0, sx, cx}
	Ry := matrix[3, 3]f64{cy, 0, sny, 0, 1, 0, -sny, 0, cy}
	Rz := matrix[3, 3]f64{cz, -sz, 0, sz, cz, 0, 0, 0, 1}
	back := Rz * Ry * Rx * matrix[3, 3]f64{s.x, 0, 0, 0, s.y, 0, 0, 0, s.z}
	worst: f64
	big := max(abs(s.x), abs(s.y), abs(s.z))
	for k in 0 ..< 3 do for j in 0 ..< 3 do worst = max(worst, abs(back[j, k] - m[j, k]))
	return t, r_deg, s, worst <= 1e-4 * big
}
