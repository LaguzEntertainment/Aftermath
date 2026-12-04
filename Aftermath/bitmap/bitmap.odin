package bitmap

// RGBA8 images: decoding (PNG, JPEG, TGA, BMP, ... through a private copy of
// stb_image, see native/aftermath_image.c) and sampling.

import "core:c"
import "core:math"
import "core:os"

when ODIN_OS == .Windows {
	// Built with /MD (the DLL C runtime, like Odin's raylib.lib); the runtime
	// is named here so a tool without raylib links too.
	foreign import image_lib {"lib/aftermath_image.lib", "system:ucrt.lib", "system:msvcrt.lib"}
} else {
	foreign import image_lib "lib/aftermath_image.a"
}

@(private = "file")
foreign image_lib {
	aftermath_image_load :: proc(data: [^]u8, len: c.int, w, h: ^c.int) -> [^]u8 ---
	aftermath_image_free :: proc(pixels: rawptr) ---
	aftermath_image_error :: proc() -> cstring ---
}

// Row-major, top row first, 4 bytes per pixel.
Image :: struct {
	w, h: int,
	rgba: []u8,
}

destroy :: proc(img: ^Image) {
	delete(img.rgba)
	img^ = {}
}

Error :: enum {
	None,
	Cannot_Read,
	Cannot_Decode,
}

// Decodes encoded bytes (PNG, JPEG, ...). The result owns its pixels.
decode :: proc(bytes: []byte, allocator := context.allocator) -> (img: Image, err: Error) {
	if len(bytes) == 0 do return {}, .Cannot_Decode
	x, y: c.int
	px := aftermath_image_load(raw_data(bytes), c.int(len(bytes)), &x, &y)
	if px == nil || x <= 0 || y <= 0 do return {}, .Cannot_Decode
	defer aftermath_image_free(px)
	img.w, img.h = int(x), int(y)
	img.rgba = make([]u8, img.w * img.h * 4, allocator)
	copy(img.rgba, px[:img.w * img.h * 4])
	return img, .None
}

// stb_image's reason for the last failed decode (static text).
decode_error_text :: proc() -> string {
	return string(aftermath_image_error())
}

load :: proc(path: string, allocator := context.allocator) -> (img: Image, err: Error) {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil do return {}, .Cannot_Read
	defer delete(data)
	return decode(data, allocator)
}

// Bilinear sample at a UV as package mesh stores them (v = 0 at the bottom
// row), wrapping outside [0, 1]. Returns 0..1 per channel.
sample :: proc(img: Image, uv: [2]f32) -> [4]f32 {
	if img.w == 0 || img.h == 0 do return {1, 1, 1, 1}
	v := 1 - uv.y
	x := (uv.x - math.floor(uv.x)) * f32(img.w) - 0.5
	y := (v - math.floor(v)) * f32(img.h) - 0.5
	x0, y0 := math.floor(x), math.floor(y)
	fx, fy := x - x0, y - y0
	px :: proc(img: Image, x, y: int) -> [4]f32 {
		xi := ((x % img.w) + img.w) % img.w
		yi := ((y % img.h) + img.h) % img.h
		p := img.rgba[4 * (yi * img.w + xi):][:4]
		return {f32(p[0]), f32(p[1]), f32(p[2]), f32(p[3])} / 255
	}
	ix, iy := int(x0), int(y0)
	a := px(img, ix, iy)
	b := px(img, ix + 1, iy)
	cc := px(img, ix, iy + 1)
	d := px(img, ix + 1, iy + 1)
	return (a * (1 - fx) + b * fx) * (1 - fy) + (cc * (1 - fx) + d * fx) * fy
}
