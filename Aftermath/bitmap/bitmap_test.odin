package bitmap

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import stbi "vendor:stb/image"

// Writes a small PNG with Odin's stb_image_write, reads it back: same
// pixels, top row first; sampling at a pixel's centre gives that pixel.
@(test)
test_png_round_trip_and_sample :: proc(t: ^testing.T) {
	W, H :: 4, 3
	px: [W * H * 4]u8
	for y in 0 ..< H do for x in 0 ..< W {
		i := 4 * (y * W + x)
		px[i], px[i + 1], px[i + 2], px[i + 3] = u8(x * 60), u8(y * 100), u8(10 + x + y), 255
	}
	dir := os.get_env("TEMP", context.temp_allocator)
	if dir == "" do dir = "."
	path, _ := filepath.join({dir, "aftermath_bitmap_test.png"}, context.temp_allocator)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	testing.expect(t, stbi.write_png(cpath, W, H, 4, &px[0], W * 4) != 0, "writing the PNG failed")
	defer os.remove(path)

	img, err := load(path)
	defer destroy(&img)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, img.w == W && img.h == H, "wrong size")
	same := len(img.rgba) == len(px)
	if same do for i in 0 ..< len(px) do if img.rgba[i] != px[i] do same = false
	testing.expect(t, same, "pixels differ after decoding")

	// The top-left pixel: u at its centre, v near 1 (package mesh's UVs have v = 0 at the bottom).
	c := sample(img, {0.5 / W, 1 - 0.5 / H})
	testing.expectf(t, abs(c.r - 0) < 1e-6 && abs(c.g - 0) < 1e-6 && abs(c.b - 10.0 / 255) < 1e-6, "top-left sample %v", c)
	// The bottom-right pixel.
	c = sample(img, {1 - 0.5 / W, 0.5 / H})
	testing.expectf(t, abs(c.r - 180.0 / 255) < 1e-6 && abs(c.g - 200.0 / 255) < 1e-6, "bottom-right sample %v", c)

	_, derr := decode({1, 2, 3, 4})
	testing.expect_value(t, derr, Error.Cannot_Decode)
}
