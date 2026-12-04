package tileit

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "aftermath:bitmap"
import "aftermath:platform"
import "aftermath:ui"

main :: proc() {
	args := os.args[1:]
	// A single file argument (also what "Open with" / dropping a file on the
	// exe produces) opens the GUI with that file loaded.
	if len(args) == 1 && !strings.has_prefix(args[0], "-") {
		gui(args[0])
		return
	}
	// Hidden: drives the real GUI end to end and saves screenshots
	// (OUT_running.png mid-job, OUT.png with the result), then exits.
	if len(args) == 3 && args[0] == "--autotest" {
		gui(args[1], args[2])
		return
	}
	if len(args) > 0 do os.exit(cli(args))
	gui()
}

// ---------------------------------------------------------------------------
// CLI (headless use and testing)

USAGE :: `tileit [FILE]               open the GUI (optionally with FILE loaded)
tileit IN OUT [options]     make IN tileable, write OUT (.png)
  --mode quick|synth        quick = smooth the seams only; synth (default) also
                            rebuilds structure across the seams from texture patches
  --band B                  synth: half-width of rebuilt band, fraction of short side (default 0.06)
  --seed N                  synth: different seeds give different fills
  --crop N                  centre-crop to at most N x N first (e.g. 2048, 4096; 0 = off)
  --region X,Y,W,H          use only this rectangle of the input (overrides --crop)
  --repeat crop|stretch|off detect a regular repeat (bricks, tiles) and fit the
                            tile to whole repeats by cropping (default) or by
                            rescaling slightly (keeps the whole selection)
  --straighten on|off       rotate out a slight tilt (0.3-15 degrees; default on)
  --center F                trusted central fraction (default 0.65): the repeat is
                            measured there and synth copies only from there
  --flatten F               lighting flatten strength 0..1 (default 0)
  --scale S                 flatten/even blur size, fraction of short side (default 0.15)
  --even E                  even out local contrast 0..1 (default 0)
  --size S                  output size: input (default: same as the selection or
                            photo), fitted (as fitted to repeats), 1024, 2048, 4096
  --preview PATH            also write a 3x3 tiled preview
tileit --set FILE [options] tile a whole material set: finds FILE's siblings
                            (Color/Normal/Roughness/Height/AO/...) and writes
                            <name>_tiled.png next to each
tileit --make-test OUT [W H]  write a non-tileable test texture
tileit --selftest           check the FFT against a naive DFT
tileit --compare A B        mean/max pixel difference between two images
`

cli :: proc(args: []string) -> int {
	switch args[0] {
	case "--help", "-h":
		fmt.print(USAGE)
		return 0
	case "--selftest":
		return selftest()
	case "--compare":
		if len(args) < 3 { fmt.eprint(USAGE); return 2 }
		a, ok_a := bitmap.image_load(args[1])
		b, ok_b := bitmap.image_load(args[2])
		defer { bitmap.image_destroy(&a); bitmap.image_destroy(&b) }
		if !ok_a || !ok_b || a.w != b.w || a.h != b.h { fmt.eprintln("cannot compare (missing file or size mismatch)"); return 1 }
		sum, worst: f64
		for v, i in a.px {
			d := f64(abs(v - b.px[i])) * 255
			sum += d
			worst = max(worst, d)
		}
		fmt.printfln("mean abs diff %.3f, max %.0f (0..255 scale)", sum / f64(len(a.px)), worst)
		return 0
	case "--bluish":
		// Hidden diagnostic: share of pixels whose blue clearly exceeds red,
		// per tenth of the image height (finds colour drift in rebuilt bands).
		img, ok := bitmap.image_load(args[1])
		if !ok do return 1
		defer bitmap.image_destroy(&img)
		total := 0
		rows: [10]int
		for i in 0 ..< img.w * img.h {
			p := img.px[i * 4:][:3]
			if p[2] > p[0] + 0.04 && p[2] > p[1] {
				total += 1
				rows[min(i / img.w * 10 / img.h, 9)] += 1
			}
		}
		fmt.printfln("bluish pixels: %.3f%%  by tenth of height: %v", 100 * f64(total) / f64(img.w * img.h), rows)
		return 0
	case "--rotate":
		// Hidden test helper: rotate IN by DEG degrees (cropped inside), write OUT.
		if len(args) < 4 { fmt.eprintln("usage: --rotate IN OUT DEG"); return 2 }
		img, ok := bitmap.image_load(args[1])
		if !ok do return 1
		defer bitmap.image_destroy(&img)
		rot := bitmap.rotate_for_test(img, f32(strconv.parse_f64(args[3]) or_else 0))
		defer bitmap.image_destroy(&rot)
		return bitmap.image_save_png(rot, args[2]) ? 0 : 1
	case "--make-test-set":
		if len(args) < 4 { fmt.eprintln("usage: --make-test-set ALBEDO OUT_DIR NAME"); return 2 }
		return cli_make_test_set(args[1], args[2], args[3])
	case "--check-normals":
		// Hidden test: does NORMAL match the normal derived from HEIGHT?
		if len(args) < 3 { fmt.eprintln("usage: --check-normals HEIGHT NORMAL"); return 2 }
		hm, ok_h := bitmap.image_load(args[1])
		nm, ok_n := bitmap.image_load(args[2])
		defer { bitmap.image_destroy(&hm); bitmap.image_destroy(&nm) }
		if !ok_h || !ok_n || hm.w != nm.w || hm.h != nm.h { fmt.eprintln("cannot load or size mismatch"); return 1 }
		derived := bitmap.normal_from_height(hm)
		defer bitmap.image_destroy(&derived)
		fmt.printfln("mean angle between normal map and normals derived from height: %.2f deg", bitmap.normal_angle_diff(derived, nm))
		return 0
	case "--make-test":
		if len(args) < 2 { fmt.eprint(USAGE); return 2 }
		w, h := 512, 512
		if len(args) >= 4 {
			w, _ = strconv.parse_int(args[2])
			h, _ = strconv.parse_int(args[3])
		}
		img := bitmap.make_test_texture(w, h)
		img.bits16 = len(args) >= 5 && args[4] == "16" // hidden: 16-bit test file
		defer bitmap.image_destroy(&img)
		if !bitmap.image_save_png(img, args[1]) { fmt.eprintln("could not write", args[1]); return 1 }
		fmt.printfln("wrote %s (%dx%d), seam score %.2f", args[1], w, h, bitmap.seam_score(img))
		return 0
	}

	if args[0] == "--set" {
		if len(args) < 2 { fmt.eprint(USAGE); return 2 }
		params, _, opt_ok := parse_options(args[2:])
		if !opt_ok do return 2
		return cli_set(args[1], params)
	}

	if len(args) < 2 { fmt.eprint(USAGE); return 2 }
	params, preview, opt_ok := parse_options(args[2:])
	if !opt_ok do return 2

	src, ok := bitmap.image_load(args[0])
	if !ok { fmt.eprintfln("could not load %s (%s)", args[0], bitmap.load_error); return 1 }
	defer bitmap.image_destroy(&src)

	// The file name decides how it's treated (a *_Normal map is re-normalised
	// and processed linearly, a colour map in log space, ...).
	_, kind, _ := bitmap.classify_name(args[0])
	t0 := time.tick_now()
	outs, info := bitmap.tile_material({{kind = kind, img = src}}, params)
	dst := outs[0]
	delete(outs)
	defer bitmap.image_destroy(&dst)
	ms := time.duration_milliseconds(time.tick_since(t0))

	if !bitmap.image_save_png(dst, args[1]) { fmt.eprintln("could not write", args[1]); return 1 }
	seed_note := info.synth_ran ? fmt.tprintf("; synth seed %d", params.seed) : ""
	fmt.printfln("%dx%d in %.0f ms; %s%s; seam score %.2f -> %.2f (1.0 = as smooth as the interior)",
		src.w, src.h, ms, bitmap.describe_info(info, src.w, src.h), seed_note, bitmap.seam_score(src), bitmap.seam_score(dst))
	if preview != "" {
		rep := bitmap.image_repeat(dst, 3)
		defer bitmap.image_destroy(&rep)
		bitmap.image_save_png(rep, preview)
	}
	return 0
}

parse_options :: proc(args: []string) -> (params: bitmap.Tile_Params, preview: string, ok: bool) {
	params = bitmap.DEFAULT_PARAMS
	for i := 0; i < len(args); i += 1 {
		if i + 1 >= len(args) { fmt.eprintln("missing value for", args[i]); return }
		switch args[i] {
		case "--flatten": params.flatten = f32(strconv.parse_f64(args[i + 1]) or_else 0)
		case "--scale":   params.flatten_scale = f32(strconv.parse_f64(args[i + 1]) or_else 0.15)
		case "--even":    params.even = clamp(f32(strconv.parse_f64(args[i + 1]) or_else 0), 0, 1)
		case "--size":
			switch args[i + 1] {
			case "fitted": params.out_size = .Fitted
			case "input":  params.out_size = .Input
			case "1024", "1k", "1K": params.out_size = .S1K
			case "2048", "2k", "2K": params.out_size = .S2K
			case "4096", "4k", "4K": params.out_size = .S4K
			case: fmt.eprintln("--size takes fitted|input|1024|2048|4096"); return
			}
		case "--preview": preview = args[i + 1]
		case "--band":    params.band = f32(strconv.parse_f64(args[i + 1]) or_else 0.06)
		case "--seed":    params.seed = u32(strconv.parse_int(args[i + 1]) or_else 1)
		case "--crop":    params.crop = strconv.parse_int(args[i + 1]) or_else 0
		case "--region":
			parts := strings.split(args[i + 1], ",", context.temp_allocator)
			if len(parts) != 4 { fmt.eprintln("--region takes X,Y,W,H"); return }
			for p, k in parts do params.region[k] = strconv.parse_int(strings.trim_space(p)) or_else 0
		case "--center":  params.center = clamp(f32(strconv.parse_f64(args[i + 1]) or_else 0.65), 0.2, 1)
		case "--straighten":
			switch args[i + 1] {
			case "on", "auto": params.straighten = true
			case "off":        params.straighten = false
			case: fmt.eprintln("--straighten takes on|off"); return
			}
		case "--repeat":
			switch args[i + 1] {
			case "on", "auto", "crop": params.fit_repeat = true; params.stretch = false
			case "stretch":            params.fit_repeat = true; params.stretch = true
			case "off":                params.fit_repeat = false
			case: fmt.eprintln("--repeat takes crop|stretch|off"); return
			}
		case "--mode":
			switch args[i + 1] {
			case "quick": params.mode = .Quick
			case "synth": params.mode = .Synth
			case: fmt.eprintln("unknown mode", args[i + 1]); return
			}
		case: fmt.eprintln("unknown option", args[i]); return
		}
		i += 1
	}
	return params, preview, true
}

// Tiles a whole material set found from one of its maps; writes
// <stem>_tiled.png next to each original.
cli_set :: proc(path: string, params: bitmap.Tile_Params) -> int {
	set := bitmap.find_material_set(path)
	defer bitmap.material_set_destroy(&set)
	skipped := bitmap.load_material_set(&set)
	defer delete(skipped)
	for s in skipped do fmt.eprintfln("skipped %s (could not load, or size differs)", s)
	if len(set) == 0 { fmt.eprintln("nothing to tile"); return 1 }

	t0 := time.tick_now()
	outs, info := bitmap.tile_material(set[:], params)
	defer { for &o in outs do bitmap.image_destroy(&o); delete(outs) }
	ms := time.duration_milliseconds(time.tick_since(t0))

	fmt.printfln("%d map(s), %dx%d, %.0f ms; %s", len(set), set[0].img.w, set[0].img.h, ms,
		bitmap.describe_info(info, set[0].img.w, set[0].img.h))
	failed := false
	for m, i in set {
		dst := bitmap.tiled_path(m.path, context.temp_allocator)
		ok := bitmap.image_save_png(outs[i], dst)
		if !ok do failed = true
		fmt.printfln("  %-9s %s -> %s%s  seam %.2f -> %.2f", bitmap.MAP_KIND_NAMES[m.kind], filepath.base(m.path),
			filepath.base(dst), ok ? "" : " (WRITE FAILED)", bitmap.seam_score(m.img), bitmap.seam_score(outs[i]))
	}
	return failed ? 1 : 0
}

// Hidden test helper: a fake but self-consistent material set from a colour
// texture (height = luminance, normal derived from that height).
cli_make_test_set :: proc(albedo_path, out_dir, name: string) -> int {
	src, ok := bitmap.image_load(albedo_path)
	if !ok { fmt.eprintln("could not load", albedo_path); return 1 }
	defer bitmap.image_destroy(&src)
	height := bitmap.height_from_colour(src)
	defer bitmap.image_destroy(&height)
	normal := bitmap.normal_from_height(height)
	defer bitmap.image_destroy(&normal)
	rough := bitmap.image_clone(height)
	defer bitmap.image_destroy(&rough)
	for &v, i in rough.px do if i % 4 != 3 do v = 1 - v
	files := [?]struct{ suffix: string, img: bitmap.Float_Image }{
		{"_Color.png", src}, {"_Height.png", height}, {"_NormalGL.png", normal}, {"_Roughness.png", rough},
	}
	for f in files {
		p, _ := filepath.join({out_dir, strings.concatenate({name, f.suffix}, context.temp_allocator)}, context.temp_allocator)
		if !bitmap.image_save_png(f.img, p) { fmt.eprintln("could not write", p); return 1 }
		fmt.println("wrote", p)
	}
	return 0
}

selftest :: proc() -> int {
	worst: f64
	for n in ([]int{1, 2, 7, 8, 12, 64, 100, 127, 1000}) {
		plan := bitmap.fft_plan_make(n)
		defer bitmap.fft_plan_destroy(&plan)
		x := make([]complex64, n); defer delete(x)
		y := make([]complex64, n); defer delete(y)
		scratch := make([]complex64, bitmap.fft_scratch_len(&plan)); defer delete(scratch)
		for i in 0 ..< n do x[i] = complex(f32(math.sin(f64(i) * 1.3)), f32(math.cos(f64(i * i) * 0.1)))
		copy(y, x)
		bitmap.fft_forward(&plan, y, scratch)
		err: f64
		for k in 0 ..< n {
			ref: complex128
			for j in 0 ..< n {
				a := -2 * math.PI * f64(j * k % n) / f64(n)
				ref += complex128(x[j]) * complex(math.cos(a), math.sin(a))
			}
			err = max(err, abs(complex128(y[k]) - ref) / f64(n))
		}
		bitmap.fft_inverse(&plan, y, scratch)
		for k in 0 ..< n do err = max(err, f64(abs(y[k] - x[k])))
		fmt.printfln("n=%4d  max error %.2e", n, err)
		worst = max(worst, err)
	}
	ok := worst < 1e-4

	// Map-name classification, using naming styles of common texture sites.
	Case :: struct { name, base: string, kind: bitmap.Map_Kind, found: bool }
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
		base, kind, found := bitmap.classify_name(c.name)
		good := base == c.base && kind == c.kind && found == c.found
		if !good {
			fmt.printfln("classify %s: got (%s, %v, %v), want (%s, %v, %v)", c.name, base, kind, found, c.base, c.kind, c.found)
			ok = false
		}
	}
	fmt.printfln("classify: %d name cases checked", len(cases))

	// 16-bit PNG round trip through our writer and stb's reader, for each
	// channel count.
	for comp in 1 ..= 4 {
		img := bitmap.image_make(257, 131, comp)
		img.bits16 = true
		seed: u32 = 12345
		for &v, i in img.px {
			seed = seed * 1664525 + 1013904223
			// Smooth ramp + noise, like a height map.
			v = clamp(f32(i % (257 * 4)) / f32(257 * 4) + f32(seed >> 20) / 4096 * 0.05, 0, 1)
		}
		path, _ := filepath.join({os.temp_directory(context.temp_allocator) or_else ".", "tileit_selftest16.png"}, context.temp_allocator)
		wrote := bitmap.image_save_png(img, path)
		back, loaded := bitmap.image_load(path)
		worst: f32
		if wrote && loaded && back.bits16 && back.w == img.w && back.h == img.h {
			for i in 0 ..< img.w * img.h {
				// Compare the channels the format stores.
				chans := comp == 1 ? []int{0} : comp == 2 ? []int{0, 3} : comp == 3 ? []int{0, 1, 2} : []int{0, 1, 2, 3}
				for c in chans do worst = max(worst, abs(img.px[i * 4 + c] - back.px[i * 4 + c]))
			}
		} else do worst = 1
		bitmap.image_destroy(&img); bitmap.image_destroy(&back)
		os.remove(path)
		good := worst <= 0.6 / 65535
		fmt.printfln("png16: %d channel(s) round trip, max error %.1e %s", comp, worst, good ? "ok" : "FAILED")
		if !good do ok = false
	}

	fmt.println(ok ? "selftest OK" : "selftest FAILED")
	return ok ? 0 : 1
}

// ---------------------------------------------------------------------------
// GUI: the settings panel on the left (on the right in a right-to-left
// layout), the input and the tiled output side by side, the menu bar on
// top and the status line below. Drop a texture (or a whole material set)
// in, "Tile it", see the result tiled. Every control has a tooltip; the
// look, the language and the layout come from Aftermath's ui, as in OzoneUV.

// A GPU texture showing one image; the image itself lives elsewhere.
Pane :: struct {
	tex:    rl.Texture2D,
	w, h:   int,
	loaded: bool,
}

pane_show :: proc(p: ^Pane, img: bitmap.Float_Image) {
	if p.loaded do rl.UnloadTexture(p.tex)
	bytes := bitmap.image_to_rgba8(img, context.temp_allocator)
	p.tex = rl.LoadTextureFromImage(rl.Image{raw_data(bytes), i32(img.w), i32(img.h), 1, .UNCOMPRESSED_R8G8B8A8})
	rl.SetTextureFilter(p.tex, .BILINEAR)
	rl.SetTextureWrap(p.tex, .REPEAT)
	p.w, p.h = img.w, img.h
	p.loaded = true
}

pane_clear :: proc(p: ^Pane) {
	if p.loaded do rl.UnloadTexture(p.tex)
	p^ = {}
}

// One tiling run on a background thread, so the window stays responsive.
Job :: struct {
	maps:   []bitmap.Material_Map, // private copies of the inputs (images only)
	params: bitmap.Tile_Params,
	result: []bitmap.Float_Image,
	info:   bitmap.Tile_Info,
	ms:     f64,
	done:   bool, // set atomically by the worker
	thread: ^thread.Thread,
}

App :: struct {
	set:           [dynamic]bitmap.Material_Map, // inputs: albedo, normal, ...
	results:       []bitmap.Float_Image, // outputs, same order; nil until tiled
	sel:           int, // which map the panes show
	input, output: Pane,
	params:        bitmap.Tile_Params,
	last_params:   bitmap.Tile_Params,
	tiles:         f32,
	tile_input:    bool,
	swap:          bool,
	job:           ^Job,
	rerun:         bool, // params changed while a job was running
	pending_drop:  []string, // files dropped while a job was running
	status:        string,
	info:          bitmap.Tile_Info, // crop/repeat decision of the last result
	drag:          enum { None, Creating, Moving }, // selection on the input pane
	drag_from:     [2]int, // Creating: start corner; Moving: grab offset (image px)
	panel_scroll:  f32, // how far the settings panel is scrolled down
	panel_h:       f32, // the panel's content height (last frame)
}

// The status line: translated (tr); the arguments as they are. A
// translation may pick its arguments by number (%[0]d) and leave one out:
// the note fmt adds for an unused argument is dropped then.
set_status :: proc(app: ^App, format: string, args: ..any) {
	delete(app.status)
	f := tr(format)
	s := fmt.tprintf(f, ..args)
	if f != format do if i := strings.index(s, "%!(EXTRA"); i >= 0 do s = s[:i]
	app.status = strings.clone(s)
}

clear_results :: proc(app: ^App) {
	for &r in app.results do bitmap.image_destroy(&r)
	delete(app.results)
	app.results = nil
	pane_clear(&app.output)
}

show_selected :: proc(app: ^App) {
	if len(app.set) == 0 do return
	app.sel = clamp(app.sel, 0, len(app.set) - 1)
	pane_show(&app.input, app.set[app.sel].img)
	if app.results != nil do pane_show(&app.output, app.results[app.sel])
}

// One path: that file plus its siblings (by name). Several paths: exactly
// those files, grouped by kind.
load_input :: proc(app: ^App, paths: []string) {
	set := len(paths) == 1 ? bitmap.find_material_set(paths[0]) : bitmap.group_material_files(paths)
	skipped := bitmap.load_material_set(&set)
	defer delete(skipped)
	if len(set) == 0 {
		bitmap.material_set_destroy(&set)
		set_status(app, "Could not load %s (%s)", filepath.base(paths[0]), bitmap.load_error)
		return
	}
	clear_results(app)
	bitmap.material_set_destroy(&app.set)
	app.params.region = {} // a selection belongs to the previous image
	app.set = set
	// Show the map that was dropped, if it's in the set.
	app.sel = 0
	for m, i in app.set do if strings.equal_fold(filepath.base(m.path), filepath.base(paths[0])) do app.sel = i
	show_selected(app)

	kinds := make([dynamic]string, context.temp_allocator)
	for m in app.set do append(&kinds, tr(bitmap.MAP_KIND_NAMES[m.kind]))
	extra := len(skipped) > 0 ? fmt.tprintf("  (%s: %s)", tr("skipped"), strings.join(skipped[:], ", ", context.temp_allocator)) : ""
	base, _, _ := bitmap.classify_name(app.set[0].path)
	set_status(app, "%s  %dx%d  %s  seam score %.2f%s  -  press Tile it (or Space)",
		base, app.set[0].img.w, app.set[0].img.h, strings.join(kinds[:], ", ", context.temp_allocator),
		bitmap.seam_score(app.set[app.sel].img), extra)
}

job_run :: proc(job: ^Job) {
	t0 := time.tick_now()
	job.result, job.info = bitmap.tile_material(job.maps, job.params)
	job.ms = time.duration_milliseconds(time.tick_since(t0))
	sync.atomic_store(&job.done, true)
}

start_job :: proc(app: ^App) {
	if app.job != nil { app.rerun = true; return }
	if len(app.set) == 0 do return
	job := new(Job)
	job.maps = make([]bitmap.Material_Map, len(app.set))
	for m, i in app.set do job.maps[i] = {kind = m.kind, img = bitmap.image_clone(m.img)}
	job.params = app.params
	app.last_params = app.params
	sync.atomic_store(&bitmap.synth_progress, 0)
	job.thread = thread.create_and_start_with_poly_data(job, job_run)
	app.job = job
	app.rerun = false
}

// Picks up a finished job, if any.
poll_job :: proc(app: ^App) {
	job := app.job
	if job == nil || !sync.atomic_load(&job.done) do return
	thread.join(job.thread)
	thread.destroy(job.thread)
	for &m in job.maps do bitmap.image_destroy(&m.img)
	delete(job.maps)
	app.job = nil
	defer free(job)

	if app.pending_drop != nil {
		for &r in job.result do bitmap.image_destroy(&r) // input is being replaced; result is stale
		delete(job.result)
		load_input(app, app.pending_drop)
		for p in app.pending_drop do delete(p)
		delete(app.pending_drop)
		app.pending_drop = nil
		return
	}
	clear_results(app)
	app.results = job.result // takes ownership
	app.info = job.info
	show_selected(app)
	src := app.set[app.sel].img
	// The seed only matters when Synth actually rebuilt a seam; say which one
	// it was then, so a result can be reproduced.
	mode := job.params.mode == .Quick ? tr("Quick") : job.info.synth_ran ? fmt.tprintf(tr("Synth seed %d"), job.params.seed) : tr("Synth")
	set_status(app, "%s %.1fs  %d map(s)  %s  seam %.2f -> %.2f  (Ctrl+S: save)",
		mode, job.ms / 1000, len(app.set),
		bitmap.describe_info(job.info, src.w, src.h), bitmap.seam_score(src), bitmap.seam_score(app.results[app.sel]))
	if app.rerun || app.params != app.last_params do start_job(app)
}

// File dialog filters (Aftermath platform: the Windows form, on every system).
OPEN_FILTER :: "Images (png, jpg, tga, bmp, psd, hdr)\x00*.png;*.jpg;*.jpeg;*.tga;*.bmp;*.psd;*.hdr\x00All files\x00*.*\x00"
SAVE_FILTER :: "PNG image\x00*.png\x00"

// File > Open: one texture, or several maps of one material.
open_dialog :: proc(app: ^App) {
	paths, ok := platform.open_files_dialog(rl.GetWindowHandle(), OPEN_FILTER, tr("Open texture(s) - several maps of one material can be picked together"))
	if !ok {
		if why := platform.dialog_unavailable(); why != "" do set_status(app, "%s", why)
		return
	}
	if app.job != nil {
		for p in app.pending_drop do delete(p)
		delete(app.pending_drop)
		app.pending_drop = paths[:]
	} else {
		load_input(app, paths[:])
		for p in paths do delete(p)
		delete(paths)
	}
}

// Asks for a file name for the shown map; the other maps of the set are saved
// into the same folder as <their name>_tiled.png.
save_output_as :: proc(app: ^App) {
	if app.results == nil do return
	path, ok := platform.save_file_dialog(rl.GetWindowHandle(), bitmap.tiled_path(app.set[app.sel].path, context.temp_allocator), SAVE_FILTER, "png", tr("Save tiled texture - other maps of the set go next to it"))
	if !ok {
		if why := platform.dialog_unavailable(); why != "" do set_status(app, "%s", why)
		return
	}
	defer delete(path)
	dir := filepath.dir(path)
	saved, failed := 0, 0
	for m, i in app.set {
		dst := path
		if i != app.sel {
			name := strings.concatenate({filepath.stem(m.path), "_tiled.png"}, context.temp_allocator)
			dst, _ = filepath.join({dir, name}, context.temp_allocator)
		}
		if bitmap.image_save_png(app.results[i], dst) do saved += 1
		else do failed += 1
	}
	if failed == 0 do set_status(app, "Saved %d map(s) to %s", saved, dir)
	else do set_status(app, "Saved %d, FAILED %d map(s) in %s", saved, failed, dir)
}

save_output :: proc(app: ^App) {
	if app.results == nil do return
	saved, failed := 0, 0
	for m, i in app.set {
		if bitmap.image_save_png(app.results[i], bitmap.tiled_path(m.path, context.temp_allocator)) do saved += 1
		else do failed += 1
	}
	dir := filepath.dir(app.set[0].path)
	if failed == 0 do set_status(app, "Saved %d map(s) as *_tiled.png in %s", saved, dir)
	else do set_status(app, "Saved %d, FAILED %d map(s) in %s", saved, failed, dir)
}

// ---------------------------------------------------------------------------
// Panes

// The part of a pane below its title row, where the picture goes.
pane_picture_area :: proc(area: rl.Rectangle) -> rl.Rectangle {
	th := ui.SMALL_SIZE + 14
	return {area.x, area.y + th, area.width, area.height - th}
}

// Where a picture of iw x ih pixels sits in a pane (fitted, 12 px margin).
pane_fit :: proc(area: rl.Rectangle, iw, ih: f32) -> (dest: rl.Rectangle, scale: f32) {
	a := pane_picture_area(area)
	pad: f32 = 12
	s := min((a.width - 2 * pad) / iw, (a.height - 2 * pad) / ih)
	dw, dh := iw * s, ih * s
	return {a.x + (a.width - dw) / 2, a.y + (a.height - dh) / 2, dw, dh}, s
}

// A pane: its title (and the map's file name), the picture tiled `tiles`
// times per side, or a hint when empty. Its tooltip covers the whole pane.
draw_pane :: proc(p: ^Pane, area: rl.Rectangle, tiles: int, title, name, hint, tip: string) {
	rl.DrawRectangleRec(area, ui.PANEL)
	rl.DrawRectangleLinesEx(area, 1, ui.ACCENT_DARK)
	t := tr(title)
	ty := area.y + 8
	if ui.ui_rtl {
		tw := text_width(t, ui.SMALL_SIZE)
		draw_text(t, area.x + area.width - 10 - tw, ty, ui.SMALL_SIZE, ui.ACCENT_MID)
		if name != "" do draw_text(name, area.x + area.width - 10 - tw - 24 - text_width(name, ui.SMALL_SIZE), ty, ui.SMALL_SIZE, ui.ACCENT_DIM)
	} else {
		draw_text(t, area.x + 10, ty, ui.SMALL_SIZE, ui.ACCENT_MID)
		if name != "" do draw_text(name, area.x + 10 + text_width(t, ui.SMALL_SIZE) + 24, ty, ui.SMALL_SIZE, ui.ACCENT_DIM)
	}
	if !ui.ui_mouse_blocked do ui_tip(area, tip)
	if !p.loaded {
		if hint != "" {
			a := pane_picture_area(area)
			lines := ui.wrap_text(tr(hint), a.width - 40, 20)
			y := a.y + a.height / 2 - f32(len(lines)) * 13
			for l in lines { draw_text_centred(l, a.x + a.width / 2, y, 20, ui.ACCENT_MID); y += 26 }
		}
		return
	}
	iw, ih := f32(p.w * tiles), f32(p.h * tiles)
	dest, _ := pane_fit(area, iw, ih)
	rl.DrawTexturePro(p.tex, {0, 0, iw, ih}, dest, {}, 0, rl.WHITE)
}

INPUT_TIP :: "The texture as loaded. Drag on it to choose the part to use (Shift: a square), drag the selection to move it, right-click or Esc clears it. The thin outline is the trusted centre; a white one shows what the last result used."
OUTPUT_TIP :: "The result, repeated as often as Preview says, so you can check the seams. Save it with Ctrl+S."

// The selection on the input pane: drag to draw, drag inside to move,
// right-click clears; then its overlays.
input_selection :: proc(app: ^App, in_rect: rl.Rectangle) {
	iw, ih := f32(app.input.w), f32(app.input.h)
	img_rect, sc := pane_fit(in_rect, iw, ih)
	ox, oy := img_rect.x, img_rect.y
	to_screen :: proc(r: [4]int, ox, oy, sc: f32) -> rl.Rectangle {
		return {ox + f32(r[0]) * sc, oy + f32(r[1]) * sc, f32(r[2]) * sc, f32(r[3]) * sc}
	}

	mouse := rl.GetMousePosition()
	mx := clamp(int((mouse.x - ox) / sc), 0, app.input.w)
	my := clamp(int((mouse.y - oy) / sc), 0, app.input.h)
	has_sel := app.params.region[2] > 0
	sel_screen := to_screen(app.params.region, ox, oy, sc)
	over_img := !ui.ui_mouse_blocked && rl.CheckCollisionPointRec(mouse, img_rect)
	over_sel := has_sel && over_img && rl.CheckCollisionPointRec(mouse, sel_screen)
	if rl.IsMouseButtonPressed(.LEFT) && over_img {
		if over_sel {
			app.drag = .Moving
			app.drag_from = {mx - app.params.region[0], my - app.params.region[1]}
		} else {
			app.drag = .Creating
			app.drag_from = {mx, my}
		}
	}
	if app.drag != .None && rl.IsMouseButtonDown(.LEFT) {
		switch app.drag {
		case .Creating:
			x0, y0 := min(app.drag_from.x, mx), min(app.drag_from.y, my)
			w_, h_ := abs(mx - app.drag_from.x), abs(my - app.drag_from.y)
			if rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT) {
				// Square, growing from the start corner.
				s := max(w_, h_)
				w_, h_ = s, s
				x0 = mx < app.drag_from.x ? app.drag_from.x - s : app.drag_from.x
				y0 = my < app.drag_from.y ? app.drag_from.y - s : app.drag_from.y
				x0, y0 = clamp(x0, 0, app.input.w), clamp(y0, 0, app.input.h)
				w_, h_ = min(w_, app.input.w - x0), min(h_, app.input.h - y0)
			}
			app.params.region = {x0, y0, w_, h_}
		case .Moving:
			r := app.params.region
			r[0] = clamp(mx - app.drag_from.x, 0, app.input.w - r[2])
			r[1] = clamp(my - app.drag_from.y, 0, app.input.h - r[3])
			app.params.region = r
		case .None:
		}
	}
	if app.drag != .None && rl.IsMouseButtonReleased(.LEFT) {
		// A plain click (no real drag) outside the selection clears it.
		if app.drag == .Creating && (app.params.region[2] < 16 || app.params.region[3] < 16) {
			app.params.region = {}
		}
		app.drag = .None
	}
	if over_img && rl.IsMouseButtonPressed(.RIGHT) do app.params.region = {}
	if !ui.ui_typing() && rl.IsKeyPressed(.ESCAPE) && app.params.region[2] > 0 do app.params.region = {}
	if !ui.ui_mouse_blocked do rl.SetMouseCursor(app.drag == .Moving || (app.drag == .None && over_sel) ? .RESIZE_ALL : over_img ? .CROSSHAIR : .DEFAULT)

	// Overlays.
	has_sel = app.params.region[2] > 0
	used := has_sel ? app.params.region : [4]int{0, 0, app.input.w, app.input.h}
	if has_sel {
		// Dim everything outside the selection.
		s := to_screen(used, ox, oy, sc)
		dim := rl.Color{0, 0, 0, 165}
		rl.DrawRectangleRec({img_rect.x, img_rect.y, img_rect.width, s.y - img_rect.y}, dim)
		rl.DrawRectangleRec({img_rect.x, s.y + s.height, img_rect.width, img_rect.y + img_rect.height - s.y - s.height}, dim)
		rl.DrawRectangleRec({img_rect.x, s.y, s.x - img_rect.x, s.height}, dim)
		rl.DrawRectangleRec({s.x + s.width, s.y, img_rect.x + img_rect.width - s.x - s.width, s.height}, dim)
		rl.DrawRectangleLinesEx(s, 2, ui.ACCENT) // your selection
	}
	// Trusted centre of the used part: thin outline.
	cw, ch := f32(used[2]) * app.params.center, f32(used[3]) * app.params.center
	cx0 := f32(used[0]) + (f32(used[2]) - cw) / 2
	cy0 := f32(used[1]) + (f32(used[3]) - ch) / 2
	rl.DrawRectangleLinesEx({ox + cx0 * sc, oy + cy0 * sc, cw * sc, ch * sc}, 1, ui.ACCENT_DIM)
	// Region the last result was made from (selection + whole repeats).
	if app.results != nil && (app.info.crop_w != app.input.w || app.info.crop_h != app.input.h) {
		r := [4]int{app.info.crop_x, app.info.crop_y, app.info.crop_w, app.info.crop_h}
		rl.DrawRectangleLinesEx(to_screen(r, ox, oy, sc), 2, ui.WHITE) // what was actually used
	}
}

// ---------------------------------------------------------------------------
// The settings panel

MODE_LABELS := []string{"Quick", "Synth"}
MODE_TIPS := []string{
	"Quick: smooth the seams only. Fast; good for noise-like textures (sand, gravel, concrete).",
	"Synth: also rebuild the structure across the seams from patches of the texture. Slower; for bricks, planks, stones.",
}
CROP_LABELS := []string{"Full", "1K", "2K", "4K"}
CROP_TIPS := []string{
	"Use the whole image.",
	"Use a centred 1024 x 1024 part (drag it on the input to move it).",
	"Use a centred 2048 x 2048 part (drag it on the input to move it).",
	"Use a centred 4096 x 4096 part (drag it on the input to move it).",
}
FIT_LABELS := []string{"Crop", "Stretch"}
FIT_TIPS := []string{
	"Fit to whole repeats by cutting the tile down.",
	"Fit to whole repeats by rescaling the tile slightly (keeps the whole selection).",
}
SIZE_LABELS := []string{"Fitted", "Input", "1K", "2K", "4K"}
SIZE_TIPS := []string{
	"The size the fit gave (whole repeats, straightened).",
	"The size of the selection, or of the whole photo.",
	"1024 x 1024 pixels.",
	"2048 x 2048 pixels.",
	"4096 x 4096 pixels.",
}

// Every setting, with a tooltip each. Returns the content's height.
settings_panel :: proc(app: ^App, x, y, w: f32) -> f32 {
	p := panel_begin(x, y, w)
	has_input := len(app.set) > 0
	synth := app.params.mode == .Synth
	ui.ui_why = ""

	panel_section(&p, "FILE")
	if panel_button(&p, "Tile it", "Make the texture tileable with the settings below (Space). Changing a setting afterwards runs it again by itself.", has_input) do start_job(app)
	if panel_button(&p, "Open...", "Open a texture, or several maps of one material at once (Ctrl+O). Dropping files into the window works too.") do open_dialog(app)
	if panel_button(&p, len(app.set) > 1 ? "Save all" : "Save", "Save next to the input as <name>_tiled.png (Ctrl+S); for a material set, every map.", app.results != nil) do save_output(app)
	if panel_button(&p, "Save as...", "Choose where to save the shown map; the set's other maps go next to it.", app.results != nil) do save_output_as(app)

	panel_section(&p, "TILING")
	METHOD_TIP :: "How the seams are made to disappear."
	panel_field(&p, "Method", METHOD_TIP)
	mode := i32(app.params.mode)
	panel_choice(&p, MODE_LABELS, &mode, MODE_TIPS)
	app.params.mode = bitmap.Mode(mode)
	synth = app.params.mode == .Synth
	ui.ui_why = "Synth only"
	BAND_TIP :: "Synth: how wide the rebuilt band along each seam is, as a share of the short side."
	panel_field(&p, "Band", BAND_TIP, synth)
	panel_slider(&p, &app.params.band, 0.02, 0.2, fmt.tprintf("%.2f", app.params.band), BAND_TIP, synth, step = 0.01)
	SEED_TIP :: "Synth: which random patches fill the seams. The same seed gives the same result; type one to get a result back."
	panel_field(&p, "Seed", SEED_TIP, synth)
	seed := f32(min(app.params.seed, 9_999_999))
	panel_number(&p, &seed, 0, 9_999_999, fmt.tprintf("%d", app.params.seed), SEED_TIP, synth, "00000000", 1)
	if u32(seed) != min(app.params.seed, 9_999_999) do app.params.seed = u32(seed)
	if panel_button(&p, "New seed", "Synth: try another random fill.", synth) do app.params.seed += 1
	ui.ui_why = ""

	panel_section(&p, "FIT")
	CROP_TIP :: "Which part of the photo is used. Drag on the input to choose any part."
	panel_field(&p, "Crop", CROP_TIP, has_input)
	{
		// Presets make a centred square selection of that size (which can
		// then be dragged around); Full clears the selection.
		sizes := [4]int{0, 1024, 2048, 4096}
		current: i32 = -1
		reg := app.params.region
		if reg[2] == 0 do current = 0
		else if has_input {
			img := app.set[0].img
			for s, i in sizes[1:] do if reg[2] == min(s, img.w) && reg[3] == min(s, img.h) do current = i32(i + 1)
		}
		picked := current
		if panel_choice(&p, CROP_LABELS, &picked, CROP_TIPS, has_input) && has_input {
			img := app.set[0].img
			if picked == 0 do app.params.region = {}
			else {
				s := sizes[picked]
				cw, ch := min(s, img.w), min(s, img.h)
				app.params.region = {(img.w - cw) / 2, (img.h - ch) / 2, cw, ch}
			}
		}
	}
	REPEAT_TIP :: "Find a regular repeat (bricks, tiles, planks) and fit the tile to whole repeats, so the pattern runs on across the seams."
	panel_field(&p, "Repeat", REPEAT_TIP)
	panel_check(&p, "Fit to repeat", &app.params.fit_repeat, REPEAT_TIP)
	{
		ui.ui_why = "Fit to repeat is off"
		fit := i32(app.params.stretch ? 1 : 0)
		panel_choice(&p, FIT_LABELS, &fit, FIT_TIPS, app.params.fit_repeat)
		app.params.stretch = fit == 1
		ui.ui_why = ""
	}
	TILT_TIP :: "Rotate out a slight tilt (0.3 to 15 degrees) before tiling, so rows and joints run straight."
	panel_field(&p, "Tilt", TILT_TIP)
	panel_check(&p, "Straighten", &app.params.straighten, TILT_TIP)
	CENTRE_TIP :: "The middle part of the selection that is trusted: the repeat is measured there, and Synth copies only from there (the thin outline on the input)."
	panel_field(&p, "Trusted centre", CENTRE_TIP)
	panel_slider(&p, &app.params.center, 0.4, 1, fmt.tprintf("%d%%", int(app.params.center * 100 + 0.5)), CENTRE_TIP, widest = "100%", step = 0.05, scale = 100)

	panel_section(&p, "TONE")
	FLATTEN_TIP :: "Even out the lighting: a vignette or a soft shadow would otherwise repeat visibly in every tile."
	panel_field(&p, "Flatten", FLATTEN_TIP)
	panel_slider(&p, &app.params.flatten, 0, 1, fmt.tprintf("%.2f", app.params.flatten), FLATTEN_TIP, step = 0.01)
	EVEN_TIP :: "Even out local contrast, so busy and calm areas look alike across the tile."
	panel_field(&p, "Even contrast", EVEN_TIP)
	panel_slider(&p, &app.params.even, 0, 1, fmt.tprintf("%.2f", app.params.even), EVEN_TIP, step = 0.01)
	SCALE_TIP :: "How large the areas are that Flatten and Even contrast look at, as a share of the short side."
	panel_field(&p, "Scale", SCALE_TIP)
	panel_slider(&p, &app.params.flatten_scale, 0.02, 0.5, fmt.tprintf("%.2f", app.params.flatten_scale), SCALE_TIP, step = 0.01)

	panel_section(&p, "OUTPUT")
	SIZE_TIP :: "The size of the saved tile."
	panel_field(&p, "Size", SIZE_TIP)
	size := i32(app.params.out_size)
	panel_choice(&p, SIZE_LABELS, &size, SIZE_TIPS)
	app.params.out_size = bitmap.Out_Size(size)

	panel_section(&p, "VIEW")
	PREVIEW_TIP :: "How many copies of the result are shown per side, to check the seams."
	panel_field(&p, "Preview", PREVIEW_TIP)
	n := int(app.tiles)
	panel_slider(&p, &app.tiles, 1, 6, fmt.tprintf("%dx%d", n, n), PREVIEW_TIP, widest = "6x6", step = 1)
	SHOW_TIP :: "How the two panes show the pictures."
	panel_field(&p, "Show", SHOW_TIP)
	panel_check(&p, "Tile input too", &app.tile_input, "Show the input repeated the same way, to compare it with the result.")
	panel_check(&p, "Swap sides", &app.swap, "Show the result first and the input second.")
	if len(app.set) > 1 {
		MAP_TIP :: "Which map of the material set the panes show (Tab, or the keys 1 to 9)."
		panel_field(&p, "Map", MAP_TIP)
		names := make([dynamic]string, context.temp_allocator)
		tips := make([dynamic]string, context.temp_allocator)
		for m in app.set { append(&names, bitmap.MAP_KIND_NAMES[m.kind]); append(&tips, MAP_TIP) }
		sel := i32(app.sel)
		if panel_choice(&p, names[:], &sel, tips[:]) { app.sel = int(sel); show_selected(app) }
	}

	if app.params.region[2] > 0 {
		panel_note(&p, fmt.tprintf(tr("Selection %d x %d at %d, %d (right-click on the input clears it)"),
			app.params.region[2], app.params.region[3], app.params.region[0], app.params.region[1]))
	} else if app.input.loaded {
		panel_note(&p, "Drag on the input to use only part of it.")
	}
	return panel_end(&p) - y
}

// ---------------------------------------------------------------------------
// The menu bar

@(private = "file")
Menu_Action :: enum { None, Tile, Open, Save, Save_As, Quit, Swap }

menu_quit: bool // File > Quit was chosen

@(private = "file")
item :: proc(label: string, action: Menu_Action, enabled := true, shortcut := "", tip := "") -> ui.Menu_Item {
	return {label = label, action = int(action), enabled = enabled, shortcut = shortcut, tip = tip}
}

@(private = "file")
menus :: proc(app: ^App) -> []ui.Menu {
	file := make([dynamic]ui.Menu_Item, context.temp_allocator)
	append(&file,
		item("Open...", .Open, shortcut = "Ctrl+O", tip = "Open a texture, or several maps of one material at once."),
		item("Tile it", .Tile, len(app.set) > 0, shortcut = "Space", tip = "Make the texture tileable with the panel's settings."),
		item(len(app.set) > 1 ? "Save all" : "Save", .Save, app.results != nil, shortcut = "Ctrl+S", tip = "Save next to the input as <name>_tiled.png (every map of a set)."),
		item("Save as...", .Save_As, app.results != nil, tip = "Choose where to save the shown map; the set's other maps go next to it."),
		ui.Menu_Item{separator = true},
		item("Quit", .Quit))
	themes := make([dynamic]ui.Menu_Item, context.temp_allocator)
	ui.theme_menu_items(&themes)
	languages := make([dynamic]ui.Menu_Item, context.temp_allocator)
	ui.language_menu_items(&languages)
	layout := make([dynamic]ui.Menu_Item, context.temp_allocator)
	ui.mirror_menu_items(&layout)
	swap := item("Swap input and output", .Swap, tip = "Show the result first and the input second.")
	swap.check, swap.checked = true, app.swap
	append(&layout, ui.Menu_Item{separator = true}, swap)
	out := make([]ui.Menu, 4, context.temp_allocator)
	out[0] = {title = "File", items = file[:]}
	out[1] = {title = "Theme", items = themes[:], opened = ui.theme_scan} // theme files added meanwhile show up
	out[2] = {title = "Language", items = languages[:], opened = ui.lang_scan} // and language files
	out[3] = {title = "Layout", items = layout[:]}
	return out
}

// Start of a frame: opens / closes menus and runs the chosen item. busy:
// a menu was open or opened this frame (the keyboard shortcuts wait).
menu_frame :: proc(app: ^App) -> (busy: bool) {
	chosen: ui.Menu_Item
	picked: bool
	chosen, picked, busy = ui.menu_frame(menus(app))
	if !picked do return
	if chosen.action < 0 {
		r := ui.menu_shared_action(chosen)
		if r.status != "" do set_status(app, r.status, r.arg)
		return
	}
	switch Menu_Action(chosen.action) {
	case .None:
	case .Tile: start_job(app)
	case .Open: open_dialog(app)
	case .Save: save_output(app)
	case .Save_As: save_output_as(app)
	case .Quit: menu_quit = true
	case .Swap: app.swap = !app.swap
	}
	return
}

menu_draw :: proc(app: ^App) { ui.menu_draw(menus(app)) }

// ---------------------------------------------------------------------------

// The theme and the language at start: the stored ones (or the theme file
// if there is one). Autotests: Dark and English, or TILEIT_THEME=light|file
// and TILEIT_LANG=<code>. Returns what was wrong ("" if nothing).
gui_theme_start :: proc(autotest: bool, prefs: Gui_Prefs) -> string {
	choice := ui.Theme_Choice.Dark
	lang := prefs.language
	if autotest {
		switch os.get_env("TILEIT_THEME", context.temp_allocator) {
		case "light": choice = .Light
		case "file": choice = .File
		}
		lang = os.get_env("TILEIT_LANG", context.temp_allocator)
	} else {
		if prefs.theme_file != "" do ui.theme_path = strings.clone(prefs.theme_file)
		choice = ui.theme_startup_choice(prefs.theme)
	}
	// The language first: the theme's font is loaded with its letters.
	ui.lang_scan()
	lang_problem := ui.lang_set(lang)
	problems := ui.theme_choose(choice)
	if lang_problem != "" do return problems == "" ? lang_problem : strings.concatenate({problems, "; ", lang_problem}, context.temp_allocator)
	return problems
}

gui :: proc(initial_file := "", autotest_out := "") {
	autotest := autotest_out != ""
	prefs, _ := gui_prefs_load()
	if autotest do prefs = {} // autotests: the same pictures whatever was stored
	// raylib's messages go to the log file (TileIT.log in the settings folder); a
	// console, if there is one, only hears problems.
	rl.SetTraceLogLevel(.WARNING)
	ui.log_start()
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(1440, 900, "TileIT")
	defer rl.CloseWindow()
	if prefs.window.x >= 640 && prefs.window.y >= 480 do ui.window_fit(prefs.window.x, prefs.window.y) // the last session's size, on screen
	rl.SetTargetFPS(60)
	// Autotests: the real pointer, wherever it is, hovers nothing in the pictures.
	if autotest_out != "" do rl.SetMouseOffset(-1_000_000, -1_000_000)
	rl.SetExitKey(.KEY_NULL) // Esc clears the selection instead of quitting
	theme_problems := strings.clone(gui_theme_start(autotest, prefs))
	rl.TraceLog(.INFO, "TILEIT: theme, fonts and languages ready")
	defer delete(theme_problems)
	defer ui.theme_unload()

	app := App{params = bitmap.DEFAULT_PARAMS, tiles = 3}
	if prefs.tiles >= 1 && prefs.tiles <= 6 do app.tiles = prefs.tiles
	app.swap = prefs.swap == 2
	app.tile_input = prefs.tile_input == 2
	if prefs.mirror >= 1 && prefs.mirror <= 3 do ui.mirror_mode = ui.Mirror_Mode(prefs.mirror - 1)
	set_status(&app, "Drop a texture, or several maps of one material, into the window")
	if theme_problems != "" do set_status(&app, "Theme: %s", theme_problems)
	defer if app.job != nil do thread.join(app.job.thread) // let a running job finish before exit
	defer if !autotest do gui_prefs_save({
		window = {f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		theme = f32(ui.theme_choice) + 1, language = ui.lang_code, theme_file = ui.theme_path,
		mirror = f32(ui.mirror_mode) + 1, tiles = app.tiles, swap = app.swap ? 2 : 1, tile_input = app.tile_input ? 2 : 1,
	})
	if initial_file != "" do load_input(&app, {initial_file})

	// Autotest: start a job, capture mid-run, capture the result, switch to
	// the second map and capture again, quit. Before the start, TILEIT_MENU=i
	// opens menu i (0 File, 1 Theme, 2 Language, 3 Layout), TILEIT_TIPAT="x y"
	// shows the tooltips as if the mouse rested there, TILEIT_MIRROR=on|off
	// sets the layout's direction and TILEIT_WINDOW="w h" the window's size.
	autotest_stem := strings.trim_suffix(autotest_out, ".png")
	frame, phase := 0, 0

	for !rl.WindowShouldClose() {
		free_all(context.temp_allocator)
		ui.ui_mirror_update()
		poll_job(&app)

		shot: cstring
		quit := false
		if autotest {
			frame += 1
			switch {
			case phase == 0 && frame == 2:
				if mo := os.get_env("TILEIT_MENU", context.temp_allocator); mo != "" { v, _ := strconv.parse_int(mo); ui.menu_show(v) }
				ui.tip_mouse_at = [2]f32{-1e6, -1e6} // no tooltip from wherever the real mouse is
				if at := os.get_env("TILEIT_TIPAT", context.temp_allocator); at != "" {
					v: [2]f32
					for s, i in strings.fields(at, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					ui.tip_mouse_at = v
				}
				switch os.get_env("TILEIT_MIRROR", context.temp_allocator) {
				case "on": ui.mirror_mode = .On
				case "off": ui.mirror_mode = .Off
				}
				if ws := os.get_env("TILEIT_WINDOW", context.temp_allocator); ws != "" {
					v: [2]f32
					for s, i in strings.fields(ws, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					rl.SetWindowSize(i32(v[0]), i32(v[1]))
				}
			case phase == 0 && frame == 3 && len(app.set) > 0:
				// Exercise the selection path: an off-centre selection.
				img := app.set[0].img
				app.params.region = {img.w / 8, img.h / 6, img.w * 5 / 8, img.h * 5 / 8}
			case phase == 0 && frame == 5:
				start_job(&app); phase = 1
			case phase == 1 && app.job != nil && sync.atomic_load(&bitmap.synth_progress) > 0.2:
				shot = fmt.ctprintf("%s_running.png", autotest_stem); phase = 2
			case phase >= 1 && phase <= 2 && app.job == nil && app.results != nil:
				phase = 3; frame = 0
			case phase == 3 && frame >= 40:
				// The result, after a pause long enough for a tooltip to show.
				shot = strings.clone_to_cstring(autotest_out, context.temp_allocator)
				phase = 4
				if len(app.set) < 2 do quit = true
			case phase == 4:
				app.sel = (app.sel + 1) % len(app.set); show_selected(&app); phase = 5
				// Also show disabled controls in the second capture.
				app.params.mode = .Quick
				app.params.fit_repeat = false
			case phase == 5:
				shot = fmt.ctprintf("%s_map2.png", autotest_stem); quit = true
			}
		}

		menu_busy := menu_frame(&app)
		if menu_quit do break

		if rl.IsFileDropped() {
			files := rl.LoadDroppedFiles()
			if files.count > 0 {
				paths := make([]string, files.count)
				for i in 0 ..< int(files.count) do paths[i] = strings.clone(string(files.paths[i]))
				if app.job != nil {
					for p in app.pending_drop do delete(p)
					delete(app.pending_drop)
					app.pending_drop = paths
					set_status(&app, "Will load %s when the current run finishes", filepath.base(paths[0]))
				} else {
					load_input(&app, paths)
					for p in paths do delete(p)
					delete(paths)
				}
			}
			rl.UnloadDroppedFiles(files)
		}

		// Keyboard shortcuts - not while a menu is open or a number is typed
		// into a box, where digits, Enter and Esc belong to the box.
		keys := !menu_busy && !ui.ui_typing()
		ctrl := rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL)
		if keys && (rl.IsKeyPressed(.SPACE) || rl.IsKeyPressed(.ENTER)) do start_job(&app)
		if keys && ctrl && rl.IsKeyPressed(.S) do save_output(&app)
		if keys && ctrl && rl.IsKeyPressed(.O) do open_dialog(&app)
		// Tab / number keys switch the map shown.
		if keys && len(app.set) > 1 {
			if rl.IsKeyPressed(.TAB) { app.sel = (app.sel + 1) % len(app.set); show_selected(&app) }
			for k in 0 ..< min(len(app.set), 9) {
				if rl.IsKeyPressed(rl.KeyboardKey(int(rl.KeyboardKey.ONE) + k)) { app.sel = k; show_selected(&app) }
			}
		}

		// Re-run automatically once a control is released.
		if app.results != nil && app.job == nil && app.params != app.last_params && !rl.IsMouseButtonDown(.LEFT) && !ui.ui_typing() do start_job(&app)

		sw, sh := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
		top := ui.menu_bar_h() + 10
		foot: f32 = 34
		panel_w := clamp(theme.panel_width, 300, sw * 0.5)
		panel_area := ui.window_mirror({12, top, panel_w, sh - top - foot - 8})
		views := ui.window_mirror({12 + panel_w + 18, top, sw - panel_w - 42, sh - top - foot - 8})

		// The arrow unless something below wants another (the input picture, a
		// slider's number box): without an input nothing else would reset it.
		rl.SetMouseCursor(.DEFAULT)
		rl.BeginDrawing()
		rl.ClearBackground(ui.BLACK)

		// Panes: input and output (the other way round when swapped or mirrored).
		half := (views.width - 12) / 2
		first := rl.Rectangle{views.x, views.y, half, views.height}
		second := rl.Rectangle{views.x + half + 12, views.y, half, views.height}
		in_rect, out_rect := first, second
		if app.swap != ui.ui_rtl do in_rect, out_rect = second, first
		in_name := len(app.set) > 0 ? filepath.base(app.set[app.sel].path) : ""
		draw_pane(&app.input, in_rect, app.tile_input ? int(app.tiles) : 1, "INPUT", in_name, "Drop a texture or material set here", INPUT_TIP)
		if app.input.loaded && !app.tile_input do input_selection(&app, in_rect)
		draw_pane(&app.output, out_rect, int(app.tiles), "OUTPUT", "", app.input.loaded && app.job == nil ? "Press \"Tile it\" (or Space)" : "", OUTPUT_TIP)
		if app.job != nil {
			// Dim the old result and show progress on top.
			a := pane_picture_area(out_rect)
			rl.DrawRectangleRec(a, rl.Fade(ui.BLACK, 0.8))
			cx := a.x + a.width / 2
			cy := a.y + a.height / 2
			draw_text_centred(tr(app.job.params.mode == .Quick ? "Working..." : "Rebuilding seams..."), cx, cy - 30, 24, ui.ACCENT)
			if app.job.params.mode == .Synth {
				p := sync.atomic_load(&bitmap.synth_progress)
				bw: f32 = 320
				rl.DrawRectangleLinesEx({cx - bw / 2, cy, bw, 18}, 1, ui.ACCENT_MID)
				rl.DrawRectangleRec({cx - bw / 2 + 3, cy + 3, (bw - 6) * clamp(p, 0, 1), 12}, ui.ACCENT)
				draw_text_centred(fmt.tprintf("%d%%", int(p * 100)), cx, cy + 34, ui.FONT_SIZE, ui.ACCENT_BRIGHT)
			}
		}

		// The settings panel, scrolled with the wheel when it is taller than the window.
		m := rl.GetMousePosition()
		if !menu_busy && rl.CheckCollisionPointRec(m, panel_area) do app.panel_scroll -= rl.GetMouseWheelMove() * ui.ROW_STEP * 3
		app.panel_scroll = clamp(app.panel_scroll, 0, max(app.panel_h - panel_area.height, 0))
		rl.BeginScissorMode(i32(panel_area.x) - 2, i32(panel_area.y), i32(panel_area.width) + 4, i32(panel_area.height))
		app.panel_h = settings_panel(&app, panel_area.x, panel_area.y - app.panel_scroll, panel_area.width)
		rl.EndScissorMode()
		if app.panel_h > panel_area.height {
			// A thin bar shows where the panel is scrolled to.
			bx := ui.ui_rtl ? panel_area.x - 8 : panel_area.x + panel_area.width + 5
			frac := panel_area.height / app.panel_h
			rl.DrawRectangleRec({bx, panel_area.y + app.panel_scroll * frac, 3, panel_area.height * frac}, ui.ACCENT_DARK)
		}
		ui.ui_frame_end()

		// Status bar.
		rl.DrawRectangleRec({0, sh - foot, sw, foot}, ui.PANEL)
		rl.DrawRectangleRec({0, sh - foot, sw, 1}, ui.ACCENT_DARK)
		sy := sh - foot + (foot - ui.FONT_SIZE) / 2
		if ui.ui_rtl do draw_text(app.status, sw - 14 - text_width(app.status), sy, ui.FONT_SIZE)
		else do draw_text(app.status, 14, sy, ui.FONT_SIZE)

		menu_draw(&app)
		ui.ui_tooltip_draw()
		if shot != nil {
			rlgl.DrawRenderBatchActive() // flush queued draws so the capture is this frame
			rl.TakeScreenshot(shot)
		}
		rl.EndDrawing()
		if quit do break
	}
}
