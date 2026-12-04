package ozone

// Textures dropped on charts (GUI) baked into one atlas image on Save
// (Aftermath bake/charttex.odin):
// <name>_uv_texture.png at the packing size. Each texel of a chart takes the
// colour its chart's texture shows there in the preview: the preview samples
// a chart's texture at the chart's own UVs (times Tiles, repeating), so the
// texel at (u, v) gets the texture's pixel at (u * tiles, (1 - v) * tiles).
// Charts without a texture of their own get the texture dropped on the whole
// model, if any; the rest stays transparent. Charts are then grown by the
// padding (each empty texel next to a chart takes its neighbour's colour),
// so filtering and mip levels don't pull in the transparent background.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"
import "aftermath:bake"
import "aftermath:bitmap"
import "aftermath:model"

Bake_Image :: bitmap.Image

// The atlas, size x size RGBA (row 0 at v = 1); Aftermath bake.chart_textures.
bake_chart_textures :: proc(m: Mesh, r: Unwrap_Result, face_tex: []i32, charts: []Bake_Image, whole: Bake_Image, tiles: f32, size, padding: int, allocator := context.allocator) -> []u8 {
	return bake.chart_textures(m, r.uvs, r.uv_index, face_tex, charts, whole, tiles, size, padding, allocator)
}

// GUI: when charts carry textures of their own, bakes the atlas next to the
// saved model (<model path without extension>_texture.png). baked is false
// when there is nothing to bake.
save_chart_texture :: proc(app: ^App, model_path: string) -> (path: string, baked, ok: bool) {
	if len(app.part_tex) == 0 || !app.has_result || len(app.face_tex) != triangle_count(app.mesh) do return
	any := false
	for x in app.face_tex do if x >= 0 do any = true
	if !any do return
	// FILE: Images; glTF materials can only name PNG or JPEG, so glTF keeps PNG.
	mext := strings.to_lower(filepath.ext(model_path), context.temp_allocator)
	ext := mext == ".gltf" || mext == ".glb" ? ".png" : IMAGE_FORMAT_EXTS[image_format]
	path = strings.concatenate({strings.trim_suffix(model_path, filepath.ext(model_path)), "_texture", ext}, context.temp_allocator)
	baked = true
	cpu :: proc(tex: rl.Texture2D) -> (b: Bake_Image, img: rl.Image) {
		img = rl.LoadImageFromTexture(tex)
		if img.data == nil do return
		if img.format != .UNCOMPRESSED_R8G8B8A8 do rl.ImageFormat(&img, .UNCOMPRESSED_R8G8B8A8)
		b = {int(img.width), int(img.height), ([^]u8)(img.data)[:img.width * img.height * 4]}
		return
	}
	charts := make([]Bake_Image, len(app.part_tex), context.temp_allocator)
	images := make([dynamic]rl.Image, context.temp_allocator)
	defer for img in images do rl.UnloadImage(img)
	for pt, i in app.part_tex { b, img := cpu(pt.tex); charts[i] = b; append(&images, img) }
	model: Bake_Image
	if app.has_user_tex { b, img := cpu(app.user_tex); model = b; append(&images, img) }
	size := min(app.params.resolution, 4096)
	rr := app.result
	_, used := chart_tiles(&rr)
	if len(used) <= 1 {
		px := bake_chart_textures(app.mesh, app.result, app.face_tex, charts, model, app.tiles, size, app.params.padding, context.temp_allocator)
		ok = save_png_rgba(path, px, size)
		return
	}
	// UDIM: one image per tile in use, <name>_texture.1001.png, .1002...; the
	// model's material names 1001 (pack.odin's udim_path).
	shifted := app.result
	shifted.uvs = make([][2]f32, len(app.result.uvs), context.temp_allocator)
	ok = true
	for t in used {
		for uv, i in app.result.uvs do shifted.uvs[i] = uv - {f32(t.x), f32(t.y)}
		px := bake_chart_textures(app.mesh, shifted, app.face_tex, charts, model, app.tiles, size, app.params.padding, context.temp_allocator)
		if !save_png_rgba(udim_path(path, tile_udim(t)), px, size) do ok = false
	}
	path = udim_path(path, 1001)
	return
}

texbake_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("chart textures baked")
	cube := make_test_cube(2)
	defer mesh_destroy(&cube)
	p := DEFAULT_UNWRAP
	p.resolution = 256
	r, err := unwrap(cube, p)
	defer unwrap_result_destroy(&r)
	if err != "" { check(failures, false, "unwrap: %s", err); return }
	// Chart of face 0: a red texture; the rest: none (transparent).
	face_tex := make([]i32, triangle_count(cube), context.temp_allocator)
	for &x, f in face_tex do x = r.face_chart[f] == r.face_chart[0] ? 0 : -1
	red := []u8{255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 0, 255}
	px := bake_chart_textures(cube, r, face_tex, {{2, 2, red}}, {}, 1, 256, 0, context.temp_allocator)
	// Centre of face 0 is red; a texel far from that chart (a face of another chart) is transparent.
	at :: proc(r: Unwrap_Result, t: int, px: []u8) -> [4]u8 {
		c := (r.uvs[r.uv_index[3 * t]] + r.uvs[r.uv_index[3 * t + 1]] + r.uvs[r.uv_index[3 * t + 2]]) / 3
		x, y := int(c.x * 256), int((1 - c.y) * 256)
		i := 4 * (y * 256 + x)
		return {px[i], px[i + 1], px[i + 2], px[i + 3]}
	}
	other := -1
	for ch, f in r.face_chart do if ch != r.face_chart[0] { other = f; break }
	a, b := at(r, 0, px), at(r, other, px)
	check(failures, a == {255, 0, 0, 255} && b[3] == 0, "the textured chart's texels carry its texture %v, another chart's are empty %v", a, b)
	// OBJ with the texture: an .mtl that names it.
	dir := os.temp_directory(context.temp_allocator) or_else "."
	obj, _ := filepath.join({dir, "ozone_bake.obj"}, context.temp_allocator)
	mtl, _ := filepath.join({dir, "ozone_bake.mtl"}, context.temp_allocator)
	defer { os.remove(obj); os.remove(mtl) }
	tex, _ := filepath.join({dir, "ozone_bake_texture.png"}, context.temp_allocator)
	saved := model.save_obj(obj, cube, r.uvs, r.uv_index, {texture = tex})
	data, rerr := os.read_entire_file(mtl, context.temp_allocator)
	check(failures, saved && rerr == nil && strings.contains(string(data), "map_Kd ozone_bake_texture.png"), "OBJ: material file names the baked texture")
}

save_png_rgba :: proc(path: string, px: []u8, size: int) -> bool {
	return save_image_rgba(path, px, size, size)
}
