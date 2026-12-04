package model

// GLB writer: several named meshes (one node each) sharing a list of
// materials. Corners are turned into glTF vertices by merging corners with
// the same position, UV and normal; textures are written back as the file
// gave them (Material.encoded). Output is deterministic: same input, same
// bytes.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "aftermath:mesh"

Part :: struct {
	name: string,
	mesh: mesh.Mesh, // face_material indexes the materials passed to write_glb
}

@(private = "file")
Blob :: struct {
	bin:   [dynamic]u8,
	views: strings.Builder, // bufferViews JSON
	accs:  strings.Builder, // accessors JSON
	nview: int,
	nacc:  int,
}

@(private = "file")
add_view :: proc(b: ^Blob, bytes: []u8, target: int) -> int {
	for len(b.bin) % 4 != 0 do append(&b.bin, 0)
	off := len(b.bin)
	append(&b.bin, ..bytes)
	if b.nview > 0 do strings.write_string(&b.views, ",")
	if target > 0 {
		fmt.sbprintf(&b.views, `{{"buffer":0,"byteOffset":%d,"byteLength":%d,"target":%d}}`, off, len(bytes), target)
	} else {
		fmt.sbprintf(&b.views, `{{"buffer":0,"byteOffset":%d,"byteLength":%d}}`, off, len(bytes))
	}
	b.nview += 1
	return b.nview - 1
}

@(private = "file")
add_accessor :: proc(b: ^Blob, view, component, count: int, type: string, extra := "") -> int {
	if b.nacc > 0 do strings.write_string(&b.accs, ",")
	fmt.sbprintf(&b.accs, `{{"bufferView":%d,"componentType":%d,"count":%d,"type":"%s"%s}}`, view, component, count, type, extra)
	b.nacc += 1
	return b.nacc - 1
}

@(private = "file")
json_string :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for r in s {
		switch r {
		case '"': strings.write_string(sb, `\"`)
		case '\\': strings.write_string(sb, `\\`)
		case 0 ..< 0x20: fmt.sbprintf(sb, `\u%04x`, int(r))
		case: strings.write_rune(sb, r)
		}
	}
	strings.write_byte(sb, '"')
}

@(private = "file")
fmt_f32 :: proc(sb: ^strings.Builder, v: f32) {
	fmt.sbprintf(sb, "%.9g", math.is_nan(v) || math.is_inf(v) ? 0 : v)
}

// `embedded`: the scene's embedded textures (Material.embedded indexes them).
write_glb :: proc(path: string, parts: []Part, materials: []Material, embedded: [][]u8 = nil) -> Error {
	b: Blob
	b.views = strings.builder_make(context.temp_allocator)
	b.accs = strings.builder_make(context.temp_allocator)
	b.bin = make([dynamic]u8, context.temp_allocator)
	meshes := strings.builder_make(context.temp_allocator)
	nodes := strings.builder_make(context.temp_allocator)

	// Images and textures: one per material that has encoded bytes.
	images := strings.builder_make(context.temp_allocator)
	textures := strings.builder_make(context.temp_allocator)
	mats := strings.builder_make(context.temp_allocator)
	ntex := 0
	for m, i in materials {
		if i > 0 do strings.write_string(&mats, ",")
		strings.write_string(&mats, `{"name":`)
		json_string(&mats, m.name)
		strings.write_string(&mats, `,"pbrMetallicRoughness":{"baseColorFactor":[`)
		for k in 0 ..< 4 { if k > 0 do strings.write_string(&mats, ","); fmt_f32(&mats, m.base_color[k]) }
		strings.write_string(&mats, "]")
		bytes: []u8
		if m.embedded > 0 && m.embedded <= len(embedded) do bytes = embedded[m.embedded - 1]
		else if m.texture != "" do bytes, _ = read_file(m.texture, context.temp_allocator)
		if mime := mime_of(bytes); mime != "" {
			view := add_view(&b, bytes, 0)
			if ntex > 0 { strings.write_string(&images, ","); strings.write_string(&textures, ",") }
			fmt.sbprintf(&images, `{{"bufferView":%d,"mimeType":"%s"}}`, view, mime)
			fmt.sbprintf(&textures, `{{"source":%d}}`, ntex)
			fmt.sbprintf(&mats, `,"baseColorTexture":{{"index":%d}}`, ntex)
			ntex += 1
		}
		strings.write_string(&mats, `,"metallicFactor":0,"roughnessFactor":1},"doubleSided":false}`)
	}

	for part, pi in parts {
		m := part.mesh
		nf := mesh.triangle_count(m)
		has_uv := len(m.uvs) == len(m.indices)
		has_n := len(m.normals) == len(m.indices)
		// Materials this part uses, in ascending order (-1 first: none).
		used := make(map[i32]bool, 8, context.temp_allocator)
		for t in 0 ..< nf do used[len(m.face_material) == nf ? m.face_material[t] : -1] = true
		order := make([dynamic]i32, context.temp_allocator)
		for mat in -1 ..< i32(len(materials)) do if mat in used do append(&order, mat)

		if pi > 0 { strings.write_string(&meshes, ","); strings.write_string(&nodes, ",") }
		strings.write_string(&nodes, `{"name":`)
		json_string(&nodes, part.name)
		fmt.sbprintf(&nodes, `,"mesh":%d}}`, pi)
		strings.write_string(&meshes, `{"name":`)
		json_string(&meshes, part.name)
		strings.write_string(&meshes, `,"primitives":[`)
		for mat, oi in order {
			Key :: struct { p: u32, uv: [2]f32, n: [3]f32 }
			ids := make(map[Key]u32, 1024, context.temp_allocator)
			pos := make([dynamic][3]f32, context.temp_allocator)
			uvs := make([dynamic][2]f32, context.temp_allocator)
			nrm := make([dynamic][3]f32, context.temp_allocator)
			idx := make([dynamic]u32, context.temp_allocator)
			for t in 0 ..< nf {
				if (len(m.face_material) == nf ? m.face_material[t] : -1) != mat do continue
				for k in 0 ..< 3 {
					c := 3 * t + k
					key := Key{p = m.indices[c]}
					if has_uv do key.uv = {m.uvs[c].x, 1 - m.uvs[c].y} // glTF's v points down
					if has_n do key.n = m.normals[c]
					id, found := ids[key]
					if !found {
						id = u32(len(pos))
						ids[key] = id
						append(&pos, m.positions[key.p])
						append(&uvs, key.uv)
						append(&nrm, key.n)
					}
					append(&idx, id)
				}
			}
			lo, hi := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
			for p in pos do for k in 0 ..< 3 { lo[k] = min(lo[k], p[k]); hi[k] = max(hi[k], p[k]) }
			mm := strings.builder_make(context.temp_allocator)
			strings.write_string(&mm, `,"min":[`)
			for k in 0 ..< 3 { if k > 0 do strings.write_string(&mm, ","); fmt_f32(&mm, lo[k]) }
			strings.write_string(&mm, `],"max":[`)
			for k in 0 ..< 3 { if k > 0 do strings.write_string(&mm, ","); fmt_f32(&mm, hi[k]) }
			strings.write_string(&mm, "]")
			a_pos := add_accessor(&b, add_view(&b, (cast([^]u8)raw_data(pos))[:12 * len(pos)], 34962), 5126, len(pos), "VEC3", strings.to_string(mm))
			attrs := fmt.tprintf(`"POSITION":%d`, a_pos)
			if has_n {
				a_n := add_accessor(&b, add_view(&b, (cast([^]u8)raw_data(nrm))[:12 * len(nrm)], 34962), 5126, len(nrm), "VEC3")
				attrs = fmt.tprintf(`%s,"NORMAL":%d`, attrs, a_n)
			}
			if has_uv {
				a_t := add_accessor(&b, add_view(&b, (cast([^]u8)raw_data(uvs))[:8 * len(uvs)], 34962), 5126, len(uvs), "VEC2")
				attrs = fmt.tprintf(`%s,"TEXCOORD_0":%d`, attrs, a_t)
			}
			a_i := add_accessor(&b, add_view(&b, (cast([^]u8)raw_data(idx))[:4 * len(idx)], 34963), 5125, len(idx), "SCALAR")
			if oi > 0 do strings.write_string(&meshes, ",")
			fmt.sbprintf(&meshes, `{{"attributes":{{%s}},"indices":%d`, attrs, a_i)
			if mat >= 0 do fmt.sbprintf(&meshes, `,"material":%d`, mat)
			strings.write_string(&meshes, "}")
		}
		strings.write_string(&meshes, "]}")
	}
	for len(b.bin) % 4 != 0 do append(&b.bin, 0)

	j := strings.builder_make(context.temp_allocator)
	strings.write_string(&j, `{"asset":{"version":"2.0","generator":`)
	strings.write_quoted_string(&j, program_label())
	strings.write_string(&j, `},"scene":0,"scenes":[{"nodes":[`)
	for i in 0 ..< len(parts) { if i > 0 do strings.write_string(&j, ","); fmt.sbprintf(&j, "%d", i) }
	fmt.sbprintf(&j, `]}}],"nodes":[%s],"meshes":[%s]`, strings.to_string(nodes), strings.to_string(meshes))
	if len(materials) > 0 do fmt.sbprintf(&j, `,"materials":[%s]`, strings.to_string(mats))
	if ntex > 0 do fmt.sbprintf(&j, `,"images":[%s],"textures":[%s]`, strings.to_string(images), strings.to_string(textures))
	fmt.sbprintf(&j, `,"accessors":[%s],"bufferViews":[%s],"buffers":[{{"byteLength":%d}}]}}`, strings.to_string(b.accs), strings.to_string(b.views), len(b.bin))
	for strings.builder_len(j) % 4 != 0 do strings.write_byte(&j, ' ')
	json_bytes := j.buf[:]

	out := make([dynamic]u8, 0, 28 + len(json_bytes) + len(b.bin), context.temp_allocator)
	put :: proc(out: ^[dynamic]u8, v: u32) { x := u32le(v); append(out, ..(cast([^]u8)&x)[:4]) }
	put(&out, 0x46546C67) // "glTF"
	put(&out, 2)
	put(&out, u32(12 + 8 + len(json_bytes) + 8 + len(b.bin)))
	put(&out, u32(len(json_bytes)))
	put(&out, 0x4E4F534A) // "JSON"
	append(&out, ..json_bytes)
	put(&out, u32(len(b.bin)))
	put(&out, 0x004E4942) // "BIN\0"
	append(&out, ..b.bin[:])
	if os.write_entire_file(path, out[:]) != nil do return .Cannot_Write
	return .None
}
