package bitmap

import "core:os"
import "core:strings"
import "core:testing"

// Taken from OzoneUV's imagefile selftest.
@(test)
test_tiff_exr :: proc(t: ^testing.T) {
	testing.expect(t, f32_to_half(1) == 0x3c00 && f32_to_half(0.5) == 0x3800 && f32_to_half(-2) == 0xc000 && f32_to_half(0) == 0 && f32_to_half(65504) == 0x7bff && f32_to_half(1e6) == 0x7c00 && f32_to_half(5.960464e-8) == 1,
		"half floats: 1, 0.5, -2, 0, 65504, overflow, smallest subnormal")
	px := []u8{255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 255, 255, 255, 255} // 2 x 2
	dir := os.temp_directory(context.temp_allocator) or_else "."
	tif := strings.concatenate({dir, "/ozone_img_test.tif"}, context.temp_allocator)
	exr := strings.concatenate({dir, "/ozone_img_test.exr"}, context.temp_allocator)
	defer { os.remove(tif); os.remove(exr) }
	ok1 := save_image_rgba(tif, px, 2, 2)
	ok2 := save_image_rgba(exr, px, 2, 2)
	tb, _ := os.read_entire_file(tif, context.temp_allocator)
	e, _ := os.read_entire_file(exr, context.temp_allocator)
	// TIFF: the first pixel's red is 65535, the second pixel's alpha 128 * 257.
	tok := ok1 && len(tb) > 40 && tb[0] == 'I' && tb[2] == 42 && tb[8] == 0xff && tb[9] == 0xff && u16(tb[8 + 14]) | u16(tb[8 + 15]) << 8 == 128 * 257
	eok := ok2 && len(e) > 300 && e[0] == 0x76 && e[1] == 0x2f && e[2] == 0x31 && e[3] == 0x01 && strings.contains(string(e[:300]), "dataWindow")
	testing.expectf(t, tok && eok, "16-bit TIFF and half-float EXR written (%d and %d bytes)", len(tb), len(e))
}
