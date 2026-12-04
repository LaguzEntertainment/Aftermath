#+build !windows
#+private
package bitmap

// stb_image / stb_image_write for TileIT's Float_Image and the PNG writer,
// outside Windows: Aftermath's own static copy (native/aftermath_image.c).
// Odin's vendor:stb image libraries cannot be used here: raylib's static macOS
// library defines stb_image as well, and a program linking both (TileIT) fails
// with duplicate symbols. Same signatures as the vendor:stb procedures that
// stb_windows.odin uses on Windows.

import "core:c"
import "core:os"

foreign import image_lib_more "lib/aftermath_image.a"

@(private = "file")
foreign image_lib_more {
	aftermath_image_load_8 :: proc(data: [^]u8, len: c.int, w, h, channels: ^c.int, desired: c.int) -> [^]u8 ---
	aftermath_image_load_16 :: proc(data: [^]u8, len: c.int, w, h, channels: ^c.int, desired: c.int) -> [^]u16 ---
	aftermath_image_is_16_bit :: proc(data: [^]u8, len: c.int) -> c.int ---
	aftermath_image_set_error :: proc(reason: cstring) ---
	aftermath_image_write_png :: proc(path: cstring, w, h, comp: c.int, data: rawptr, stride: c.int) -> c.int ---
}

// The whole file, or false with stb's own reason for an unopenable file set.
@(private = "file")
read_file :: proc(path: cstring) -> (data: []u8, ok: bool) {
	d, err := os.read_entire_file(string(path), context.allocator)
	if err != nil || len(d) > int(max(c.int)) {
		delete(d)
		aftermath_image_set_error("can't fopen")
		return nil, false
	}
	return d, true
}

img_is_16_bit :: proc(path: cstring) -> b32 {
	data := read_file(path) or_return
	defer delete(data)
	return aftermath_image_is_16_bit(raw_data(data), c.int(len(data))) != 0
}

img_load :: proc(path: cstring, x, y, channels: ^c.int, desired: c.int) -> [^]u8 {
	data, ok := read_file(path)
	if !ok do return nil
	defer delete(data)
	return aftermath_image_load_8(raw_data(data), c.int(len(data)), x, y, channels, desired)
}

img_load_16 :: proc(path: cstring, x, y, channels: ^c.int, desired: c.int) -> [^]u16 {
	data, ok := read_file(path)
	if !ok do return nil
	defer delete(data)
	return aftermath_image_load_16(raw_data(data), c.int(len(data)), x, y, channels, desired)
}

img_free :: proc(pixels: rawptr) { aftermath_image_free(pixels) }

img_failure_reason :: proc() -> cstring { return aftermath_image_error() }

img_write_png :: proc(path: cstring, w, h, comp: c.int, data: rawptr, stride: c.int) -> c.int {
	return aftermath_image_write_png(path, w, h, comp, data, stride)
}
