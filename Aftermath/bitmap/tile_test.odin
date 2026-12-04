package bitmap

// TileIT's selftest (FFT against a naive DFT, texture-map name
// classification, 16-bit PNG round trip), as unit tests.

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:testing"

@(test)
test_fft_against_dft :: proc(t: ^testing.T) {
	worst: f64
	for n in ([]int{1, 2, 7, 8, 12, 64, 100, 127, 1000}) {
		plan := fft_plan_make(n)
		defer fft_plan_destroy(&plan)
		x := make([]complex64, n); defer delete(x)
		y := make([]complex64, n); defer delete(y)
		scratch := make([]complex64, fft_scratch_len(&plan)); defer delete(scratch)
		for i in 0 ..< n do x[i] = complex(f32(math.sin(f64(i) * 1.3)), f32(math.cos(f64(i * i) * 0.1)))
		copy(y, x)
		fft_forward(&plan, y, scratch)
		err: f64
		for k in 0 ..< n {
			ref: complex128
			for j in 0 ..< n {
				a := -2 * math.PI * f64(j * k % n) / f64(n)
				ref += complex128(x[j]) * complex(math.cos(a), math.sin(a))
			}
			err = max(err, abs(complex128(y[k]) - ref) / f64(n))
		}
		fft_inverse(&plan, y, scratch)
		for k in 0 ..< n do err = max(err, f64(abs(y[k] - x[k])))
		worst = max(worst, err)
	}
	testing.expectf(t, worst < 1e-4, "largest FFT error %v", worst)
}

@(test)
test_classify_map_names :: proc(t: ^testing.T) {
	// Map-name classification, using naming styles of common texture sites.
	Case :: struct { name, base: string, kind: Map_Kind, found: bool }
	cases := []Case{
		{"Bricks076C_2K_Color.png", "bricks076c_2k", .Albedo, true},
		{"Bricks076C_2K_NormalGL.png", "bricks076c_2k", .Normal, true},
		{"Bricks076C_2K_Roughness.jpg", "bricks076c_2k", .Roughness, true},
		{"Bricks076C_2K_Displacement.png", "bricks076c_2k", .Height, true},
		{"Bricks076C_2K_AmbientOcclusion.png", "bricks076c_2k", .AO, true},
		{"brick_wall_diff_2k.png", "brick_wall", .Albedo, true},
		{"brick_wall_nor_gl_2k.png", "brick_wall", .Normal, true},
		{"brick_wall_rough_2k.png", "brick_wall", .Roughness, true},
		{"brick_wall_arm_4k.png", "brick_wall", .Other, true},
		{"wood-basecolor.tga", "wood", .Albedo, true},
		{"wood-normal.tga", "wood", .Normal, true},
		{"wood-metallic.tga", "wood", .Metallic, true},
		{"T_Rock_N.png", "t_rock_n", .Albedo, false}, // single letters are too ambiguous
		{"sand.png", "sand", .Albedo, false},
		{"decorative.png", "decorative", .Albedo, false}, // "...col"-like words don't count without a separator
	}
	for c in cases {
		base, kind, found := classify_name(c.name)
		good := base == c.base && kind == c.kind && found == c.found
		testing.expectf(t, good, "classify %s: got (%s, %v, %v), want (%s, %v, %v)", c.name, base, kind, found, c.base, c.kind, c.found)
	}
}

@(test)
test_png16_round_trip :: proc(t: ^testing.T) {
	for comp in 1 ..= 4 {
		img := image_make(257, 131, comp)
		img.bits16 = true
		seed: u32 = 12345
		for &v, i in img.px {
			seed = seed * 1664525 + 1013904223
			// Smooth ramp + noise, like a height map.
			v = clamp(f32(i % (257 * 4)) / f32(257 * 4) + f32(seed >> 20) / 4096 * 0.05, 0, 1)
		}
		path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "tileit_selftest16.png"}, context.temp_allocator)
		wrote := image_save_png(img, path)
		back, loaded := image_load(path)
		worst: f32
		if wrote && loaded && back.bits16 && back.w == img.w && back.h == img.h {
			for i in 0 ..< img.w * img.h {
				// Compare the channels the format stores.
				chans := comp == 1 ? []int{0} : comp == 2 ? []int{0, 3} : comp == 3 ? []int{0, 1, 2} : []int{0, 1, 2, 3}
				for c in chans do worst = max(worst, abs(img.px[i * 4 + c] - back.px[i * 4 + c]))
			}
		} else do worst = 1
		image_destroy(&img); image_destroy(&back)
		os.remove(path)
		good := worst <= 0.6 / 65535
		testing.expectf(t, good, "png16: %d channel(s): largest error %v", comp, worst)
	}
}
