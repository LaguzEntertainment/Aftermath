package model

// What the loaders taken from OzoneUV lean on: a builder that welds into a
// Scene, the reason the last load failed, and texture helpers.

import "core:os"
import "aftermath:bitmap"

// Why the last load on this thread failed (static or temp-allocated text).
// Thread-local, so loads on several threads don't mix their reasons.
@(thread_local, private) mesh_load_error: string

// Builds a Scene from unwelded corners: positions merge when bitwise equal.
@(private)
Builder :: struct {
	mesh:  Scene,
	index: map[[3]f32]u32,
}

@(private)
builder_add :: proc(b: ^Builder, p: [3]f32) -> u32 {
	key := p
	for &k in key do if k == 0 do k = 0 // -0 and +0 are the same position
	if i, found := b.index[key]; found do return i
	i := u32(len(b.mesh.positions))
	append(&b.mesh.positions, p)
	b.index[key] = i
	return i
}

@(private)
mesh_add_embedded :: proc(m: ^Scene, b: []u8) -> int { return add_embedded(m, b) }

image_from_bytes :: proc(bytes: []u8) -> bitmap.Image {
	img, _ := bitmap.decode(bytes)
	return img
}

@(private)
image_from_file :: proc(path: string) -> bitmap.Image {
	img, _ := bitmap.load(path)
	return img
}

// A texture a model names, found and decoded (texture_path_near_model); an
// empty image if not found or not readable.
image_near_model :: proc(model_path, name: string) -> bitmap.Image {
	p, found := texture_path_near_model(model_path, name)
	defer delete(p)
	if !found do return {}
	return image_from_file(p)
}

@(private)
read_file :: proc(path: string, allocator := context.allocator) -> (data: []u8, failed: bool) {
	d, err := os.read_entire_file(path, allocator)
	return d, err != nil
}

@(private)
remove_file :: proc(path: string) { os.remove(path) }
