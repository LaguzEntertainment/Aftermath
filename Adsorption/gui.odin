package adsorption

// GUI: the settings panel on the left (on the right in a right-to-left
// layout), the four channel tiles R, G, B and A in the main window, the
// menu bar on top and the status line below. Drop a material set anywhere
// (its maps fill the channels the preset names), or drop one map onto one
// tile; pick a preset; Ctrl+S saves the packed texture next to the maps.
// Every control has a tooltip; the look, the language and the layout come
// from Aftermath's ui, as in OzoneUV and TileIT.

import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "aftermath:bitmap"
import "aftermath:platform"
import "aftermath:ui"

// The longest side of the previews (the tiles and the result).
PREVIEW_MAX :: 640

Plane_Key :: struct { id: u64, pick: Pick, w, h: int }

// What a tile's preview was made from: when it changes, it is made again.
Shown_State :: struct {
	def:        Slot_Def,
	key, key2, key_a: Plane_Key,
	has, has2:  bool,
	bits16:     bool,
}

// One output channel in the window.
Tile :: struct {
	src, second:  ^Source, // counted references; nil: none
	flip, flip2:  bool, // inverted to stand in for the wanted map (roughness for smoothness)
	auto_pick, auto_pick2: Maybe(Pick), // a value taken to stand in (an albedo's alpha for opacity)
	// Preview
	plane, plane2: []f32, // the source's value at the preview size
	plane_a:       []f32, // the source's alpha at the preview size (when it has transparent parts)
	key, key2, key_a: Plane_Key,
	shown:         []f32, // the channel as it will be packed, at the preview size
	shown_state:   Shown_State,
	tex:           rl.Texture2D,
	tex_w, tex_h:  int,
	tex_ok:        bool,
}

Job_Kind :: enum { Save, Batch }

// A save or a batch on a background thread, so the window stays responsive.
Job :: struct {
	kind:      Job_Kind,
	inputs:    [4]Slot_Input, // Save: the sources are retained for the job
	w, h:      int,
	preset:    Preset, // own copy
	out_path:  string, // Save: owned
	dir:       string, // Batch: owned
	recursive, overwrite: bool,
	done_n, total: int, // Batch progress (atomic)
	counts:    [Batch_Outcome]int,
	failed:    string, // the first failure, owned
	ok:        bool,
	ms:        f64,
	done:      bool, // set atomically by the worker
	thread:    ^thread.Thread,
}

View :: enum { Channels, Result }

App :: struct {
	presets:      [dynamic]Preset,
	preset_i:     int, // the preset the working one came from
	preset:       Preset, // the working recipe (own copy; edits mark it changed)
	tiles:        [4]Tile,
	material:     Material, // every map loaded, by kind: a preset switch fills its channels from it
	sel:          int, // the tile the panel's channel section shows
	view:         View,
	result_show:  i32, // 0 RGB, 1..4 R, G, B, A
	result_tex:   rl.Texture2D,
	result_ok:    bool,
	result_dirty: bool,
	pw, ph:       int, // preview size
	out_w, out_h: int, // the packed size (0: unknown)
	job:          ^Job,
	status:       string,
	batch_dir:    string,
	recursive:    bool,
	overwrite:    bool,
	panel_scroll: f32,
	panel_h:      f32,
	last_click:   f64, // for double-clicks on a tile
	last_tile:    int,
	delete_armed: f64, // Delete preset was clicked once at this time (a second click deletes)
	edit:         Text_Edit,
	size_edit, size_seen: f32, // the Long side slider's value, and what it was set to this frame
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

// ---------------------------------------------------------------------------
// Channels and maps

// A tile's recipe as it applies now: the preset's, with what stands in.
tile_def :: proc(app: ^App, c: int) -> Slot_Def {
	d := app.preset.slots[c]
	t := &app.tiles[c]
	if t.flip do d.invert = !d.invert
	if p, ok := t.auto_pick.?; ok do d.pick = p
	if t.flip2 do d.second_invert = !d.second_invert
	if p, ok := t.auto_pick2.?; ok do d.second_pick = p
	return d
}

// The tile's name: the map it wants, with the part of it for normals and colour.
tile_label :: proc(d: Slot_Def) -> string {
	name := tr(SEMANTIC_NAMES[d.kind])
	#partial switch d.kind {
	case .Normal:
		axis := [Pick]string{.R = "X", .G = "Y", .B = "Z", .A = "A", .Luma = "L"}
		return fmt.tprintf("%s %s", name, axis[d.pick])
	case .Albedo, .Specular, .Emissive:
		if d.pick != .Luma do return fmt.tprintf("%s %s", name, PICK_LABELS[int(d.pick)])
	}
	return name
}

tile_set_source :: proc(t: ^Tile, s: ^Source) {
	source_release(&t.src)
	t.src = source_retain(s)
	t.flip, t.auto_pick = false, nil
}

tile_set_second :: proc(t: ^Tile, s: ^Source) {
	source_release(&t.second)
	t.second = source_retain(s)
	t.flip2, t.auto_pick2 = false, nil
}

// Fills every channel from the material, as the preset says.
refill :: proc(app: ^App) {
	for c in 0 ..< 4 {
		t := &app.tiles[c]
		d := app.preset.slots[c]
		src, flip, pick := material_pick(&app.material, d.kind, d.pick)
		tile_set_source(t, src)
		t.flip = flip
		if pick != d.pick do t.auto_pick = pick
		s2, flip2, pick2 := material_pick(&app.material, d.second_kind, d.second_pick)
		tile_set_second(t, s2)
		t.flip2 = flip2
		if pick2 != d.second_pick do t.auto_pick2 = pick2
	}
}

// Puts a loaded map into the material under its kind (the name's, else `kind`).
material_put :: proc(app: ^App, s: ^Source, kind: Semantic) {
	info := classify(s.path)
	k := info.ok ? info.kind : kind
	if k == .None do return
	source_release(&app.material[k])
	app.material[k] = source_retain(s)
}

// Loads maps: one file brings its siblings (by name), several files are
// exactly those. Every channel is filled from them as the preset says; files
// whose names say nothing fill the empty channels in order.
load_material :: proc(app: ^App, paths: []string) {
	if app.job != nil { set_status(app, "Busy - wait until the current job is done"); return }
	files := make([dynamic]string, context.temp_allocator)
	kinds := make([dynamic]Semantic, context.temp_allocator)
	if len(paths) == 1 {
		p, k := find_siblings(paths[0], context.temp_allocator)
		append(&files, ..p[:]); append(&kinds, ..k[:])
	} else {
		sorted := slice.clone(paths, context.temp_allocator)
		slice.sort(sorted)
		for p in sorted {
			if !is_image_name(p) do continue
			info := classify(p)
			append(&files, p); append(&kinds, info.packed ? .None : info.kind)
		}
	}
	loaded: [dynamic]^Source
	loaded.allocator = context.temp_allocator
	failed := make([dynamic]string, context.temp_allocator)
	for p in files {
		s, why := source_load(p)
		if s == nil { append(&failed, fmt.tprintf("%s (%s)", filepath.base(p), why)); append(&loaded, nil); continue }
		append(&loaded, s)
	}
	defer for &s in loaded do source_release(&s)
	any := false
	for s in loaded do if s != nil do any = true
	if !any {
		set_status(app, "Could not load %s", strings.join(failed[:], ", ", context.temp_allocator))
		return
	}
	material_clear(&app.material)
	unnamed := make([dynamic]^Source, context.temp_allocator)
	for s, i in loaded {
		if s == nil do continue
		if kinds[i] == .None do append(&unnamed, s)
		else if app.material[kinds[i]] == nil do app.material[kinds[i]] = source_retain(s)
	}
	refill(app)
	// Files without a map word: the empty channels, in order.
	for s in unnamed {
		for c in 0 ..< 4 do if app.tiles[c].src == nil && (c < 3 || app.preset.alpha) { tile_set_source(&app.tiles[c], s); break }
	}
	// The status: what went where.
	b := strings.builder_make(context.temp_allocator)
	for c in 0 ..< 4 {
		t := &app.tiles[c]
		if t.src == nil || (c == 3 && !app.preset.alpha) do continue
		fmt.sbprintf(&b, "  %s=%s", CHANNEL_NAMES[c], filepath.base(t.src.path))
	}
	info := classify(files[0])
	extra := len(failed) > 0 ? fmt.tprintf("  (%s: %s)", tr("not loaded"), strings.join(failed[:], ", ", context.temp_allocator)) : ""
	set_status(app, "%s: %d map(s)%s%s", info.base, len(loaded) - len(failed), strings.to_string(b), extra)
}

// One map onto one tile (second: as the tile's second map).
load_into_tile :: proc(app: ^App, c: int, path: string, second := false) {
	if app.job != nil { set_status(app, "Busy - wait until the current job is done"); return }
	s, why := source_load(path)
	if s == nil { set_status(app, "Could not load %s (%s)", filepath.base(path), why); return }
	defer source_release(&s)
	t := &app.tiles[c]
	d := app.preset.slots[c]
	info := classify(path)
	if second {
		tile_set_second(t, s)
		if app.preset.slots[c].combine == .None do app.preset.slots[c].combine = .Multiply
		material_put(app, s, d.second_kind)
	} else {
		tile_set_source(t, s)
		// Roughness dropped where smoothness is wanted (or the other way round): inverted.
		if info.ok && ((d.kind == .Smoothness && info.kind == .Roughness) || (d.kind == .Roughness && info.kind == .Smoothness)) do t.flip = true
		material_put(app, s, d.kind)
	}
	app.sel = c
	set_status(app, "%s: %s%s", CHANNEL_NAMES[c], filepath.base(path), t.flip && !second ? fmt.tprintf(" (%s)", tr("inverted")) : "")
}

clear_tile :: proc(app: ^App, c: int) {
	tile_set_source(&app.tiles[c], nil)
	tile_set_second(&app.tiles[c], nil)
}

clear_all :: proc(app: ^App) {
	for c in 0 ..< 4 do clear_tile(app, c)
	material_clear(&app.material)
}

// Makes preset i the working one and fills the channels from the material.
choose_preset :: proc(app: ^App, i: int) {
	if len(app.presets) == 0 do return
	app.preset_i = (i + len(app.presets)) % len(app.presets)
	preset_destroy(&app.preset)
	app.preset = preset_clone(app.presets[app.preset_i])
	app.delete_armed = 0
	refill(app)
}

preset_changed :: proc(app: ^App) -> bool {
	return app.preset_i < len(app.presets) && !preset_same(app.preset, app.presets[app.preset_i])
}

reload_presets :: proc(app: ^App, select_name: string) {
	presets_destroy(&app.presets)
	app.presets = presets_list()
	app.preset_i = 0
	for p, i in app.presets do if p.name == select_name do app.preset_i = i
}

// ---------------------------------------------------------------------------
// Files: dialogs, save, batch, split

OPEN_FILTER :: "Images (png, jpg, tga, bmp, psd, hdr)\x00*.png;*.jpg;*.jpeg;*.tga;*.bmp;*.psd;*.hdr\x00All files\x00*.*\x00"
SAVE_FILTER :: "PNG image\x00*.png\x00"
PRESET_FILTER :: "Adsorption preset\x00*.ini\x00"

dialog_failed :: proc(app: ^App) {
	if why := platform.dialog_unavailable(); why != "" do set_status(app, "%s", why)
}

open_dialog :: proc(app: ^App) {
	paths, ok := platform.open_files_dialog(rl.GetWindowHandle(), OPEN_FILTER, tr("Open maps - one map brings its material set, or pick several"))
	if !ok { dialog_failed(app); return }
	defer { for p in paths do delete(p); delete(paths) }
	load_material(app, paths[:])
}

open_tile_dialog :: proc(app: ^App, c: int, second := false) {
	title := fmt.tprintf("%s %s", tr(second ? "Open the second map for" : "Open a map for"), CHANNEL_NAMES[c])
	path, ok := platform.pick_file_dialog(rl.GetWindowHandle(), tr("Images"), {"png", "jpg", "jpeg", "tga", "bmp", "psd", "hdr"}, title)
	if !ok { dialog_failed(app); return }
	defer delete(path)
	load_into_tile(app, c, path, second)
}

// The inputs as they will be packed (the sources not retained).
current_inputs :: proc(app: ^App) -> (inputs: [4]Slot_Input) {
	for c in 0 ..< 4 {
		d := tile_def(app, c)
		t := &app.tiles[c]
		inputs[c] = {def = d, src = t.src, second = d.combine != .None ? t.second : nil}
	}
	if !app.preset.alpha do inputs[3] = {def = {empty = 1}}
	return
}

// Where Save writes: next to the first map, named after its material.
default_out_path :: proc(app: ^App) -> string {
	for t in app.tiles do if t.src != nil do return output_path(t.src.path, app.preset.suffix, context.temp_allocator)
	return ""
}

start_save :: proc(app: ^App, path: string) {
	if app.job != nil || path == "" do return
	inputs := current_inputs(app)
	w, h, ok := target_size(input_sources(inputs[:]), app.preset.size, app.preset.size_px)
	if !ok { set_status(app, "Nothing to save: drop some maps first"); return }
	job := new(Job)
	job.kind = .Save
	job.inputs = inputs
	for &s in job.inputs { source_retain(s.src); source_retain(s.second) }
	job.w, job.h = w, h
	job.preset = preset_clone(app.preset)
	job.out_path = strings.clone(path)
	job.thread = thread.create_and_start_with_poly_data(job, job_run)
	app.job = job
	set_status(app, "Saving %s...", filepath.base(path))
}

save_output :: proc(app: ^App) { start_save(app, default_out_path(app)) }

save_output_as :: proc(app: ^App) {
	suggest := default_out_path(app)
	if suggest == "" { set_status(app, "Nothing to save: drop some maps first"); return }
	path, ok := platform.save_file_dialog(rl.GetWindowHandle(), suggest, SAVE_FILTER, "png", tr("Save the packed texture"))
	if !ok { dialog_failed(app); return }
	defer delete(path)
	start_save(app, path)
}

choose_batch_folder :: proc(app: ^App) {
	path, ok := platform.pick_file_dialog(rl.GetWindowHandle(), tr("Images"), {"png", "jpg", "jpeg", "tga", "bmp", "psd"}, tr("Pick any texture in the folder to pack"))
	if !ok { dialog_failed(app); return }
	defer delete(path)
	delete(app.batch_dir)
	app.batch_dir = strings.clone(filepath.dir(path))
	set_status(app, "Batch folder: %s", app.batch_dir)
}

start_batch :: proc(app: ^App) {
	if app.job != nil || app.batch_dir == "" do return
	job := new(Job)
	job.kind = .Batch
	job.preset = preset_clone(app.preset)
	job.dir = strings.clone(app.batch_dir)
	job.recursive, job.overwrite = app.recursive, app.overwrite
	job.total = -1
	job.thread = thread.create_and_start_with_poly_data(job, job_run)
	app.job = job
	set_status(app, "Packing the folder %s...", app.batch_dir)
}

job_run :: proc(job: ^Job) {
	t0 := time.tick_now()
	switch job.kind {
	case .Save:
		img := pack(job.inputs, job.w, job.h, job.preset.alpha, job.preset.bits16)
		job.ok = bitmap.image_save_png(img, job.out_path)
		bitmap.image_destroy(&img)
	case .Batch:
		groups := batch_scan(job.dir, job.recursive, job.preset.suffix)
		defer batch_groups_destroy(&groups)
		sync.atomic_store(&job.total, len(groups))
		for g in groups {
			outcome, _, why := batch_pack_one(g, job.preset, job.overwrite)
			job.counts[outcome] += 1
			if outcome == .Failed && job.failed == "" do job.failed = strings.clone(why)
			sync.atomic_add(&job.done_n, 1)
			free_all(context.temp_allocator)
		}
		job.ok = job.counts[.Failed] == 0
	}
	job.ms = time.duration_milliseconds(time.tick_since(t0))
	sync.atomic_store(&job.done, true)
}

// Picks up a finished job, if any.
poll_job :: proc(app: ^App) {
	job := app.job
	if job == nil || !sync.atomic_load(&job.done) do return
	thread.join(job.thread)
	thread.destroy(job.thread)
	app.job = nil
	defer {
		for &s in job.inputs { source_release(&s.src); source_release(&s.second) }
		preset_destroy(&job.preset)
		delete(job.out_path); delete(job.dir); delete(job.failed)
		free(job)
	}
	switch job.kind {
	case .Save:
		if !job.ok { set_status(app, "Could not write %s", job.out_path); return }
		set_status(app, "Saved %s  %dx%d %s %d-bit (%.1fs) - import it %s", job.out_path, job.w, job.h,
			job.preset.alpha ? "RGBA" : "RGB", job.preset.bits16 ? 16 : 8, job.ms / 1000,
			tr(job.preset.colour == .Linear ? "with sRGB off (linear)" : "with sRGB on (colour in RGB)"))
	case .Batch:
		c := job.counts
		set_status(app, "Folder: %d packed, %d already there, %d without maps, %d failed (%.1fs)%s",
			c[.Packed], c[.Exists], c[.Nothing], c[.Failed], job.ms / 1000, job.failed != "" ? fmt.tprintf(" - %s", job.failed) : "")
	}
}

split_dialog :: proc(app: ^App) {
	path, ok := platform.pick_file_dialog(rl.GetWindowHandle(), tr("Images"), {"png", "jpg", "jpeg", "tga", "bmp", "psd"}, tr("Split a packed texture into its channels"))
	if !ok { dialog_failed(app); return }
	defer delete(path)
	split_and_load(app, path)
}

// Splits a packed texture into greyscale files next to it, then loads them:
// the preset its name says it was made with (Bricks_ORM: ORM) is chosen and
// each file goes where that preset has it, so another preset repacks the
// maps at once (ORM in, HDRP mask map out). A name that says nothing loads
// the channels as they are, into Custom.
split_and_load :: proc(app: ^App, path: string) {
	if app.job != nil { set_status(app, "Busy - wait until the current job is done"); return }
	n, files, why := split_channels(path)
	if why != "" { set_status(app, "Could not split %s (%s)", filepath.base(path), why); return }
	idx, known := preset_for_packed(path, app.presets[:])
	if !known {
		for p, i in app.presets do if p.builtin && p.name == "Custom" do idx = i
		if idx < 0 { set_status(app, "Wrote %d greyscale file(s) next to %s (_R, _G, _B, _A)", n, filepath.base(path)); return }
	}
	p := app.presets[idx]
	// Colour, normal and specular maps span several channels: those come
	// from the packed file itself (without its alpha when the alpha holds
	// another map); single maps from the channel's file.
	packed, _ := source_load(path)
	defer source_release(&packed)
	whole := packed
	if packed != nil && p.alpha && p.slots[3].kind != .None && source_has_alpha(packed) do whole = source_without_alpha(packed)
	else do whole = source_retain(packed)
	defer source_release(&whole)
	clear_all(app)
	direct: [4]^Source // channels the preset has no map kind for: loaded straight
	defer for &s in direct do source_release(&s)
	for s, c in p.slots {
		if files[c] == "" || (c == 3 && !p.alpha) do continue
		#partial switch s.kind {
		case .Albedo, .Normal, .Specular:
			if whole != nil && app.material[s.kind] == nil do app.material[s.kind] = source_retain(whole)
		case:
			src, _ := source_load(files[c])
			if src == nil do continue
			if s.kind == .None { direct[c] = src; continue }
			source_release(&app.material[s.kind])
			app.material[s.kind] = src
		}
	}
	choose_preset(app, idx)
	for s, c in direct do if s != nil && app.tiles[c].src == nil do tile_set_source(&app.tiles[c], s)
	name := p.builtin ? tr(p.name) : p.name
	if known do set_status(app, "%s looks like %s: its %d channels are loaded (and saved next to it as _R, _G...)", filepath.base(path), name, n)
	else do set_status(app, "%s: its kind is not known from its name, so its %d channels are loaded as they are (Custom; saved next to it as _R, _G...)", filepath.base(path), n)
}

save_preset_dialog :: proc(app: ^App) {
	dir := presets_dir()
	if dir == "" { set_status(app, "There is no settings folder to keep presets in"); return }
	_ = os.make_directory_all(dir)
	name := app.preset.name
	if app.preset.builtin do name = fmt.tprintf("%s (%s)", tr(name), tr("mine"))
	suggest, _ := filepath.join({dir, preset_file_name(name)}, context.temp_allocator)
	path, ok := platform.save_file_dialog(rl.GetWindowHandle(), suggest, PRESET_FILTER, "ini", tr("Save preset - the file name is its name"))
	if !ok { dialog_failed(app); return }
	defer delete(path)
	p := app.preset
	spaced, _ := strings.replace_all(filepath.stem(path), "_", " ", context.temp_allocator)
	p.name = strings.trim_space(spaced)
	p.builtin = false
	if !preset_save_file(p, path) { set_status(app, "Could not write %s", path); return }
	saved_name := strings.clone(p.name, context.temp_allocator)
	reload_presets(app, saved_name)
	preset_destroy(&app.preset)
	app.preset = preset_clone(app.presets[app.preset_i])
	set_status(app, "Saved the preset %s (%s)", saved_name, path)
}

import_preset_dialog :: proc(app: ^App) {
	path, ok := platform.pick_file_dialog(rl.GetWindowHandle(), tr("Adsorption preset"), {"ini"}, tr("Import a preset"))
	if !ok { dialog_failed(app); return }
	defer delete(path)
	p, p_ok := preset_load_file(path)
	if !p_ok { set_status(app, "%s is not a preset", filepath.base(path)); return }
	defer preset_destroy(&p)
	dst, _ := filepath.join({presets_dir(), filepath.base(path)}, context.temp_allocator)
	if !preset_save_file(p, dst) { set_status(app, "Could not write %s", dst); return }
	name := strings.clone(p.name, context.temp_allocator)
	reload_presets(app, name)
	choose_preset(app, app.preset_i)
	set_status(app, "Imported the preset %s", name)
}

delete_preset :: proc(app: ^App) {
	p := app.presets[app.preset_i]
	if p.builtin || p.path == "" do return
	now := rl.GetTime()
	if app.delete_armed == 0 || now - app.delete_armed > 4 {
		app.delete_armed = now
		set_status(app, "Click Delete again to delete the preset %s", p.name)
		return
	}
	app.delete_armed = 0
	name := strings.clone(p.name, context.temp_allocator)
	if os.remove(p.path) != nil { set_status(app, "Could not delete %s", p.path); return }
	reload_presets(app, "")
	choose_preset(app, 0)
	set_status(app, "Deleted the preset %s", name)
}

// ---------------------------------------------------------------------------
// Previews: each tile shows its channel as it will be packed (greyscale, at
// the packed texture's aspect); the result view shows the packed texture.

update_previews :: proc(app: ^App) {
	inputs := current_inputs(app)
	ow, oh, ok := target_size(input_sources(inputs[:]), app.preset.size, app.preset.size_px)
	app.out_w, app.out_h = ok ? ow : 0, ok ? oh : 0
	if !ok do ow, oh = 256, 256
	s := min(1, f64(PREVIEW_MAX) / f64(max(ow, oh)))
	pw, ph := max(1, int(f64(ow) * s + 0.5)), max(1, int(f64(oh) * s + 0.5))
	if pw != app.pw || ph != app.ph do app.result_dirty = true
	app.pw, app.ph = pw, ph
	n := pw * ph
	for c in 0 ..< 4 {
		t := &app.tiles[c]
		d := inputs[c].def
		st := Shown_State{def = d, has = t.src != nil, has2 = inputs[c].second != nil, bits16 = app.preset.bits16}
		if t.src != nil {
			st.key = {t.src.id, d.pick, pw, ph}
			if t.key != st.key || t.plane == nil {
				delete(t.plane)
				t.plane = source_plane(t.src, d.pick, pw, ph)
				t.key = st.key
			}
			if fills_transparency(t.src, d.pick) && d.fill > 0 {
				st.key_a = {t.src.id, .A, pw, ph}
				if t.key_a != st.key_a || t.plane_a == nil {
					delete(t.plane_a)
					t.plane_a = source_plane(t.src, .A, pw, ph)
					t.key_a = st.key_a
				}
			}
		}
		if inputs[c].second != nil {
			st.key2 = {t.second.id, d.second_pick, pw, ph}
			if t.key2 != st.key2 || t.plane2 == nil {
				delete(t.plane2)
				t.plane2 = source_plane(t.second, d.second_pick, pw, ph)
				t.key2 = st.key2
			}
		}
		if st == t.shown_state && len(t.shown) == n do continue
		t.shown_state = st
		app.result_dirty = true
		if len(t.shown) != n { delete(t.shown); t.shown = make([]f32, n) }
		levels: f32 = app.preset.bits16 ? 256 : 16
		for i in 0 ..< n {
			v := clamp(d.empty, 0, 1)
			if st.has {
				v = t.plane[i]
				if d.invert do v = 1 - v
				if st.key_a.w > 0 do v = apply_empty(v, t.plane_a[i], d)
				else if d.mix > 0 do v = apply_empty(v, 1, d)
				if st.has2 {
					b := t.plane2[i]
					if d.second_invert do b = 1 - b
					v = combine_values(v, b, d.combine, levels)
				}
				v = clamp(v, 0, 1)
			}
			t.shown[i] = v
		}
		grey := make([]u8, n, context.temp_allocator)
		for v, i in t.shown do grey[i] = u8(v * 255 + 0.5)
		upload(&t.tex, &t.tex_ok, &t.tex_w, &t.tex_h, raw_data(grey), pw, ph, .UNCOMPRESSED_GRAYSCALE)
	}
	if app.result_dirty && app.view == .Result {
		app.result_dirty = false
		rgba := make([]u8, n * 4, context.temp_allocator)
		for i in 0 ..< n {
			px := rgba[i * 4:][:4]
			switch app.result_show {
			case 0:
				for c in 0 ..< 3 do px[c] = u8(app.tiles[c].shown[i] * 255 + 0.5)
			case:
				g := u8(app.tiles[app.result_show - 1].shown[i] * 255 + 0.5)
				px[0], px[1], px[2] = g, g, g
			}
			px[3] = 255
		}
		dummy_w, dummy_h: int
		upload(&app.result_tex, &app.result_ok, &dummy_w, &dummy_h, raw_data(rgba), pw, ph, .UNCOMPRESSED_R8G8B8A8)
	}
}

upload :: proc(tex: ^rl.Texture2D, ok: ^bool, tw, th: ^int, data: rawptr, w, h: int, format: rl.PixelFormat) {
	if ok^ && tex.width == i32(w) && tex.height == i32(h) && tex.format == format {
		rl.UpdateTexture(tex^, data)
		return
	}
	if ok^ do rl.UnloadTexture(tex^)
	tex^ = rl.LoadTextureFromImage(rl.Image{data, i32(w), i32(h), 1, format})
	rl.SetTextureFilter(tex^, .BILINEAR)
	ok^, tw^, th^ = true, w, h
}

// ---------------------------------------------------------------------------
// The tiles

// Where a picture of iw x ih pixels sits in an area (fitted, with a margin).
fit :: proc(a: rl.Rectangle, iw, ih: f32, pad: f32 = 10) -> rl.Rectangle {
	s := min((a.width - 2 * pad) / iw, (a.height - 2 * pad) / ih)
	dw, dh := iw * s, ih * s
	return {a.x + (a.width - dw) / 2, a.y + (a.height - dh) / 2, dw, dh}
}

PICK_LABELS := []string{"R", "G", "B", "A", "L"}
PICK_TIPS := []string {
	"Take the map's red channel (for a greyscale map: its grey).",
	"Take the map's green channel (for a greyscale map: its grey).",
	"Take the map's blue channel (for a greyscale map: its grey).",
	"Take the map's alpha channel (white where it has none).",
	"Take the map's luminance: a colour map as grey (Rec. 709 weights on the stored values).",
}

TILE_TIP :: "One channel of the packed texture, as it will be saved. Drop a map onto it (Shift: as its second map), double-click to open one, right-click to empty it."

// A tile: its letter, what it holds, the picture, and a row of controls.
draw_tile :: proc(app: ^App, c: int, area: rl.Rectangle) {
	t := &app.tiles[c]
	d := tile_def(app, c)
	unused := c == 3 && !app.preset.alpha
	selected := app.sel == c
	rl.DrawRectangleRec(area, ui.PANEL)
	rl.DrawRectangleLinesEx(area, selected ? 2 : 1, selected ? ui.ACCENT : ui.ACCENT_DARK)

	// Header: the channel's letter, the map it wants, the file.
	hh := ui.FONT_SIZE + 16
	letter := CHANNEL_NAMES[c]
	lx := ui.ui_rtl ? area.x + area.width - 12 - text_width(letter) : area.x + 12
	draw_text(letter, lx, area.y + 8, ui.FONT_SIZE, CHANNEL_COLOURS[c])
	label := unused ? tr("Not written (Alpha is off)") : tile_label(d)
	if t.src != nil && t.flip do label = fmt.tprintf("%s (%s)", label, tr("inverted"))
	name := ""
	if t.src != nil && !unused {
		name = filepath.base(t.src.path)
		if p, ok := t.auto_pick.?; ok do name = fmt.tprintf("%s:%s", name, PICK_LABELS[int(p)])
		if d.combine != .None && t.second != nil do name = fmt.tprintf("%s %s %s", name, COMBINE_SIGNS[d.combine], filepath.base(t.second.path))
	}
	head_x := area.x + 12 + text_width("W") + 12
	room := area.width - (head_x - area.x) - 12
	lw := text_width(label, ui.SMALL_SIZE)
	name_room := room - lw - 18
	for len(name) > 4 && text_width(name, ui.SMALL_SIZE) > name_room do name = fmt.tprintf("...%s", name[min(len(name), 8):])
	ty := area.y + 8 + (ui.FONT_SIZE - ui.SMALL_SIZE) / 2
	if ui.ui_rtl {
		rx := area.x + area.width - (head_x - area.x)
		draw_text(label, rx - lw, ty, ui.SMALL_SIZE, ui.ACCENT_MID)
		if name_room > 30 do draw_text(name, rx - lw - 18 - text_width(name, ui.SMALL_SIZE), ty, ui.SMALL_SIZE, ui.ACCENT_DIM)
	} else {
		draw_text(label, head_x, ty, ui.SMALL_SIZE, ui.ACCENT_MID)
		if name_room > 30 do draw_text(name, head_x + lw + 18, ty, ui.SMALL_SIZE, ui.ACCENT_DIM)
	}

	// Footer: From, Invert, Clear (wrapped onto two lines when narrow).
	foot_w := text_width(tr("From")) + 14
	for l in PICK_LABELS do foot_w += text_width(tr(l)) + 19
	foot_w += 20 + 8 + text_width(tr("Invert")) + 6 + ui.GAP + text_width(tr("Clear")) + 28 + 24
	rows: f32 = foot_w > area.width - 20 ? 2 : 1
	foot_h := rows * ui.ROW_STEP + 8
	body := rl.Rectangle{area.x + 1, area.y + hh, area.width - 2, area.height - hh - foot_h}

	m := rl.GetMousePosition()
	over := !ui.ui_mouse_blocked && rl.CheckCollisionPointRec(m, area)
	over_body := over && rl.CheckCollisionPointRec(m, body)
	if !unused do ui_tip(body, TILE_TIP)

	// The picture, or the constant it writes when empty.
	if unused {
		draw_text_centred(tr("Alpha is off: this channel is not written."), body.x + body.width / 2, body.y + body.height / 2 - 10, ui.SMALL_SIZE, ui.ACCENT_DIM)
	} else if t.src != nil && t.tex_ok {
		dest := fit(body, f32(t.tex_w), f32(t.tex_h))
		rl.DrawTexturePro(t.tex, {0, 0, f32(t.tex_w), f32(t.tex_h)}, dest, {}, 0, rl.WHITE)
	} else {
		sw := min(body.width, body.height) * 0.38
		sq := rl.Rectangle{body.x + (body.width - sw) / 2, body.y + body.height * 0.42 - sw / 2, sw, sw}
		g := u8(clamp(d.empty, 0, 1) * 255 + 0.5)
		rl.DrawRectangleRec(sq, {g, g, g, 255})
		rl.DrawRectangleLinesEx(sq, 1, ui.ACCENT_DARK)
		draw_text_centred(fmt.tprintf("%s %.2f", tr("Empty:"), d.empty), body.x + body.width / 2, sq.y + sq.height + 10, ui.SMALL_SIZE, ui.ACCENT_MID)
		hint := ui.wrap_text(tr("Drop a map here, or double-click to open one"), body.width - 30, ui.SMALL_SIZE)
		y := sq.y + sq.height + 34
		for l in hint { draw_text_centred(l, body.x + body.width / 2, y, ui.SMALL_SIZE, ui.ACCENT_DIM); y += ui.SMALL_SIZE + 4 }
	}

	// Clicks on the picture: select; double-click opens a map; right-click empties.
	if over_body && !unused && app.edit.id == 0 {
		if rl.IsMouseButtonPressed(.LEFT) {
			now := rl.GetTime()
			if app.last_tile == c && now - app.last_click < 0.4 {
				app.last_click = 0
				open_tile_dialog(app, c)
			} else do app.last_click = now
			app.last_tile = c
			app.sel = c
		}
		if rl.IsMouseButtonPressed(.RIGHT) && t.src != nil { clear_tile(app, c); set_status(app, "%s emptied", CHANNEL_NAMES[c]) }
	} else if over && rl.IsMouseButtonPressed(.LEFT) do app.sel = c

	if unused do return
	p := panel_begin(area.x + 10, area.y + area.height - foot_h + 4, area.width - 20, text_width(tr("From")) + 14)
	panel_field(&p, "From", "Which value of the map this channel takes.", t.src != nil)
	pick := i32(d.pick)
	if panel_choice(&p, PICK_LABELS, &pick, PICK_TIPS, t.src != nil) {
		app.preset.slots[c].pick = Pick(pick)
		t.auto_pick = nil
	}
	inv := d.invert
	panel_check(&p, "Invert", &inv, "Write 1 - value (roughness <-> smoothness, a DirectX <-> OpenGL normal's green).", t.src != nil)
	if inv != d.invert do app.preset.slots[c].invert = !app.preset.slots[c].invert
	if panel_button(&p, "Clear", "Remove the map: the channel writes its empty value.", t.src != nil) do clear_tile(app, c)
}

COMBINE_SIGNS := [Combine]string{.None = "", .Multiply = "*", .Min = "min", .Max = "max", .Add = "+", .Average = "avg", .Bits = "|"}

// The packed texture (the result view).
draw_result :: proc(app: ^App, area: rl.Rectangle) {
	rl.DrawRectangleRec(area, ui.PANEL)
	rl.DrawRectangleLinesEx(area, 1, ui.ACCENT_DARK)
	title := tr("PACKED TEXTURE")
	draw_text(title, area.x + 12, area.y + 8, ui.SMALL_SIZE, ui.ACCENT_MID)
	if app.out_w > 0 do draw_text(fmt.tprintf("%d x %d  %s  %d-bit", app.out_w, app.out_h, app.preset.alpha ? "RGBA" : "RGB", app.preset.bits16 ? 16 : 8),
		area.x + 12 + text_width(title, ui.SMALL_SIZE) + 24, area.y + 8, ui.SMALL_SIZE, ui.ACCENT_DIM)
	body := rl.Rectangle{area.x, area.y + ui.SMALL_SIZE + 14, area.width, area.height - ui.SMALL_SIZE - 14}
	if app.result_ok {
		dest := fit(body, f32(app.pw), f32(app.ph), 14)
		rl.DrawTexturePro(app.result_tex, {0, 0, f32(app.pw), f32(app.ph)}, dest, {}, 0, rl.WHITE)
	}
	ui_tip(body, "The packed texture: RGB together, or one channel as grey (View > Result). Alpha is not shown in RGB.")
}

// ---------------------------------------------------------------------------
// A text box (the suffix): click to type, Enter or a click elsewhere applies,
// Esc cancels.

Text_Edit :: struct {
	id:  u64, // 0: none
	buf: [64]u8,
	n:   int,
}

text_field :: proc(app: ^App, p: ^Panel, id: u64, value: string, tip: string) -> (result: string, changed: bool) {
	right := p.x0 + p.w
	if p.used && right - p.x < 120 { p.y += ui.ROW_STEP; p.x = p.col }
	r := ui.panel_mirror(p, {p.x, p.y + 2, right - p.x, ui.ROW_H - 4})
	p.x = right + ui.GAP
	p.used = true
	e := &app.edit
	m := rl.GetMousePosition()
	over := !ui.ui_mouse_blocked && rl.CheckCollisionPointRec(m, r)
	if over && rl.IsMouseButtonPressed(.LEFT) && e.id != id {
		e.id = id
		e.n = min(len(value), len(e.buf))
		copy(e.buf[:], value)
		for rl.GetCharPressed() != 0 {}
	} else if e.id == id {
		commit := rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) || (rl.IsMouseButtonPressed(.LEFT) && !over)
		if rl.IsKeyPressed(.ESCAPE) do e.id = 0
		else if commit {
			e.id = 0
			return strings.clone(string(e.buf[:e.n]), context.temp_allocator), string(e.buf[:e.n]) != value
		} else {
			for ch := rl.GetCharPressed(); ch != 0; ch = rl.GetCharPressed() {
				ok := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-' || ch == '.'
				if ok && e.n < len(e.buf) { e.buf[e.n] = u8(ch); e.n += 1 }
			}
			if (rl.IsKeyPressed(.BACKSPACE) || rl.IsKeyPressedRepeat(.BACKSPACE)) && e.n > 0 do e.n -= 1
		}
	}
	editing := e.id == id
	rl.DrawRectangleRec(r, editing ? ui.PANEL_HOVER : ui.PANEL)
	rl.DrawRectangleLinesEx(r, 1, editing ? ui.ACCENT_BRIGHT : (over ? ui.ACCENT_MID : ui.ACCENT_DARK))
	s := editing ? string(e.buf[:e.n]) : value
	ty := r.y + (r.height - ui.FONT_SIZE) / 2
	draw_text(s, r.x + 6, ty, ui.FONT_SIZE, editing ? ui.ACCENT_BRIGHT : ui.ACCENT)
	if editing && int(rl.GetTime() * 2.5) % 2 == 0 do rl.DrawRectangleRec({r.x + 7 + text_width(s), ty + 1, 2, ui.FONT_SIZE - 2}, ui.ACCENT_BRIGHT)
	if over do rl.SetMouseCursor(.IBEAM)
	if !editing do ui_tip(r, tip)
	return value, false
}

// ---------------------------------------------------------------------------
// The settings panel

SIZE_LABELS := []string{"Largest", "Smallest"}
SIZE_TIPS := []string {
	"The size of the largest map; smaller maps are enlarged.",
	"The size of the smallest map; larger maps are reduced.",
}
DEPTH_LABELS := []string{"8-bit", "16-bit"}
DEPTH_TIPS := []string {
	"8 bits per channel: what game engines usually import.",
	"16 bits per channel: for height and other maps that need the precision. Larger files.",
}
COLOUR_LABELS := []string{"Linear", "sRGB"}
COLOUR_TIPS := []string {
	"Import the packed file with sRGB off: every channel is data (ORM, masks, normals). Shown as a reminder; the pixels are written as they are.",
	"Import with sRGB on: RGB is colour, A stays linear data in every GPU format. Shown as a reminder; the pixels are written as they are.",
}
COMBINE_LABELS := []string{"None", "Multiply", "Min", "Max", "Add", "Average", "Bits"}
COMBINE_TIPS := []string {
	"Only the first map.",
	"First map times the second (AO times cavity).",
	"The darker of the two.",
	"The brighter of the two.",
	"Their sum, up to white.",
	"Their average.",
	"Two maps in one channel: the first in the high bits, the second in the low bits (4 + 4 bits at 8-bit, 8 + 8 at 16-bit). Your shader splits them again.",
}
VIEW_LABELS := []string{"Channels", "Result"}
VIEW_TIPS := []string {
	"The four channels, each as grey (Tab switches).",
	"The packed texture (Tab switches).",
}
RESULT_LABELS := []string{"RGB", "R", "G", "B", "A"}
RESULT_TIPS := []string {
	"The packed texture's colour (R, G and B together).",
	"Only R, as grey.",
	"Only G, as grey.",
	"Only B, as grey.",
	"Only A, as grey.",
}

PRESET_TIP :: "The channel layout. Your own: change anything and Save preset. Page Up / Page Down step through them."
MAP_TIP :: "The map this channel wants. A dropped material set fills each channel with the map named so (Bricks_Roughness.png...)."
SECOND_TIP :: "The map combined with the first one."

// Steps through a list: [<] value [>]. Returns the step taken (-1, 0, 1).
// The value's button is as wide as the list's widest value (`widest`, its
// text width), so the arrows stay put while stepping; on a line too narrow
// for that it takes the room there is, and a long value is shortened with "...".
cycler :: proc(p: ^Panel, value, tip: string, widest: f32, enabled := true) -> int {
	step := 0
	arrow := text_width("<") + 28
	mid := widest + 28
	room := p.x0 + p.w - p.x - 2 * (arrow + ui.GAP)
	if p.used && room < min(mid, 120) {
		panel_newline_at_col(p)
		room = p.x0 + p.w - p.x - 2 * (arrow + ui.GAP)
	}
	mid = max(min(mid, room), 60)
	shown := value
	if text_width(shown) > mid - 28 {
		for len(shown) > 1 && text_width(fmt.tprintf("%s...", shown)) > mid - 28 {
			_, n := utf8.decode_last_rune_in_string(shown)
			shown = shown[:len(shown) - n]
		}
		shown = fmt.tprintf("%s...", shown)
	}
	if panel_button(p, "<", tip, enabled, arrow) do step = -1
	if panel_button(p, shown, tip, enabled, mid) do step = 1
	if panel_button(p, ">", tip, enabled, arrow) do step = 1
	return step
}

// The widest map name (translated).
widest_semantic :: proc() -> f32 {
	w: f32 = 0
	for n in SEMANTIC_NAMES do w = max(w, text_width(tr(n)))
	return w
}

// The widest preset name as the cycler shows it (with " *" when changed).
widest_preset :: proc(app: ^App) -> f32 {
	w: f32 = 0
	for p in app.presets do w = max(w, text_width(p.builtin ? tr(p.name) : p.name))
	return w + text_width(" *")
}

// The rest of the line from the control column on the next line.
panel_newline_at_col :: proc(p: ^Panel) {
	p.y += ui.ROW_STEP
	p.x = p.col
}

next_semantic :: proc(k: Semantic, step: int) -> Semantic {
	n := len(Semantic)
	return Semantic((int(k) + step + n) % n)
}

// Every setting, with a tooltip each. Returns the content's height.
settings_panel :: proc(app: ^App, x, y, w: f32) -> f32 {
	p := panel_begin(x, y, w)
	ui.ui_why = ""
	busy := app.job != nil
	has_any := false
	for t in app.tiles do if t.src != nil do has_any = true

	panel_section(&p, "PRESET")
	panel_field(&p, "Preset", PRESET_TIP)
	name := app.presets[app.preset_i].builtin ? tr(app.preset.name) : app.preset.name
	if preset_changed(app) do name = fmt.tprintf("%s *", name)
	if step := cycler(&p, name, PRESET_TIP, widest_preset(app)); step != 0 do choose_preset(app, app.preset_i + step)
	user := !app.presets[app.preset_i].builtin
	panel_field(&p, "", PRESET_TIP)
	if panel_button(&p, "Save preset...", "Save the layout and output settings as a preset of your own (a small file in the presets folder).") do save_preset_dialog(app)
	if panel_button(&p, "Revert", "Undo your changes to this preset.", preset_changed(app)) do choose_preset(app, app.preset_i)
	ui.ui_why = "built-in presets stay"
	armed := app.delete_armed > 0 && rl.GetTime() - app.delete_armed < 4
	if panel_button(&p, armed ? "Really delete?" : "Delete", "Delete this preset of yours (click twice).", user) do delete_preset(app)
	ui.ui_why = ""

	panel_section(&p, "FILE")
	panel_field(&p, "Maps", "Open the maps to pack.")
	if panel_button(&p, "Open...", "Open maps (Ctrl+O): one map brings the rest of its material set by name, or pick several. Dropping files into the window works too.", !busy) do open_dialog(app)
	if panel_button(&p, "Clear all", "Empty every channel and forget the loaded maps.", has_any && !busy) do clear_all(app)
	panel_field(&p, "Packed", "Save the packed texture.")
	ui.ui_why = "no maps yet"
	if panel_button(&p, "Save", "Save next to the maps as <material><suffix>.png (Ctrl+S).", has_any && !busy) do save_output(app)
	if panel_button(&p, "Save as...", "Choose where to save the packed texture.", has_any && !busy) do save_output_as(app)
	ui.ui_why = ""
	if out := default_out_path(app); out != "" do panel_note(&p, fmt.tprintf("%s %s  (%d x %d)", tr("Saves as"), filepath.base(out), app.out_w, app.out_h))

	// The selected channel.
	c := app.sel
	t := &app.tiles[c]
	def := &app.preset.slots[c]
	d := tile_def(app, c)
	panel_section(&p, fmt.tprintf("%s %s", tr("CHANNEL"), CHANNEL_NAMES[c]))
	panel_field(&p, "Map", MAP_TIP)
	if step := cycler(&p, tr(SEMANTIC_NAMES[def.kind]), MAP_TIP, widest_semantic()); step != 0 {
		def.kind = next_semantic(def.kind, step)
		src, flip, pick := material_pick(&app.material, def.kind, def.pick)
		if src != nil { tile_set_source(t, src); t.flip = flip; if pick != def.pick do t.auto_pick = pick }
	}
	panel_field(&p, "File", "The map in this channel.")
	if panel_button(&p, "Open...", "Open a map for this channel (or drop one onto its tile).", !busy) do open_tile_dialog(app, c)
	ui.ui_why = "no map in this channel"
	if panel_button(&p, "Clear", "Remove the map: the channel writes its empty value.", t.src != nil) do clear_tile(app, c)
	ui.ui_why = ""
	panel_field(&p, "From", "Which value of the map this channel takes.", t.src != nil)
	pick := i32(d.pick)
	if panel_choice(&p, PICK_LABELS, &pick, PICK_TIPS, t.src != nil) { def.pick = Pick(pick); t.auto_pick = nil }
	panel_field(&p, "Invert", "Write 1 - value.", t.src != nil)
	inv := d.invert
	panel_check(&p, "1 - value", &inv, "Write 1 - value (roughness <-> smoothness, a DirectX <-> OpenGL normal's green).", t.src != nil)
	if inv != d.invert do def.invert = !def.invert
	EMPTY_TIP :: "The value this channel writes where it has no map, and under the map's transparent parts (0 black, 1 white)."
	panel_field(&p, "Empty value", EMPTY_TIP)
	panel_slider(&p, &def.empty, 0, 1, fmt.tprintf("%.2f", def.empty), EMPTY_TIP, step = 0.01)
	FILL_TIP :: "How strongly the map's transparent parts take the empty value (0%: not at all, 100%: fully)."
	fills := fills_transparency(t.src, d.pick)
	ui.ui_why = "the map has no transparent parts"
	if d.pick == .A do ui.ui_why = "the channel takes the alpha itself"
	if t.src == nil do ui.ui_why = "no map in this channel"
	panel_field(&p, "Fill", FILL_TIP, fills)
	panel_slider(&p, &def.fill, 0, 1, fmt.tprintf("%.0f%%", def.fill * 100), FILL_TIP, fills, widest = "100%", step = 0.01, scale = 100)
	MIX_TIP :: "Mix the whole map towards the empty value (0%: the map as it is, 100%: only the empty value)."
	ui.ui_why = "no map in this channel"
	panel_field(&p, "Mix", MIX_TIP, t.src != nil)
	panel_slider(&p, &def.mix, 0, 1, fmt.tprintf("%.0f%%", def.mix * 100), MIX_TIP, t.src != nil, widest = "100%", step = 0.01, scale = 100)
	ui.ui_why = ""
	COMBINE_TIP :: "Combine the map with a second one, or put two maps into this one channel (Bits)."
	panel_field(&p, "Combine", COMBINE_TIP, t.src != nil)
	ui.ui_why = "no map in this channel"
	comb := i32(def.combine)
	if panel_choice(&p, COMBINE_LABELS, &comb, COMBINE_TIPS, t.src != nil) do def.combine = Combine(comb)
	ui.ui_why = ""
	if def.combine != .None {
		panel_field(&p, "Second map", SECOND_TIP)
		if step := cycler(&p, tr(SEMANTIC_NAMES[def.second_kind]), SECOND_TIP, widest_semantic()); step != 0 {
			def.second_kind = next_semantic(def.second_kind, step)
			s2, flip2, pick2 := material_pick(&app.material, def.second_kind, def.second_pick)
			if s2 != nil { tile_set_second(t, s2); t.flip2 = flip2; if pick2 != def.second_pick do t.auto_pick2 = pick2 }
		}
		panel_field(&p, "Second file", SECOND_TIP)
		if panel_button(&p, "Open...", "Open the second map (or Shift + drop one onto the tile).", !busy) do open_tile_dialog(app, c, true)
		if panel_button(&p, "Clear", "Remove the second map.", t.second != nil) do tile_set_second(t, nil)
		if t.second != nil do panel_note(&p, filepath.base(t.second.path))
		panel_field(&p, "Second from", "Which value of the second map is taken.", t.second != nil)
		pick2 := i32(d.second_pick)
		if panel_choice(&p, PICK_LABELS, &pick2, PICK_TIPS, t.second != nil) { def.second_pick = Pick(pick2); t.auto_pick2 = nil }
		inv2 := d.second_invert
		panel_check(&p, "1 - value", &inv2, "Invert the second map before combining.", t.second != nil)
		if inv2 != d.second_invert do def.second_invert = !def.second_invert
	}

	panel_section(&p, "OUTPUT")
	SUFFIX_TIP :: "Added to the material's name: Bricks + _ORM = Bricks_ORM.png."
	panel_field(&p, "Suffix", SUFFIX_TIP)
	if s, changed := text_field(app, &p, 0x5f, app.preset.suffix, SUFFIX_TIP); changed {
		delete(app.preset.suffix)
		app.preset.suffix = strings.clone(s)
	}
	SIZE_TIP :: "The packed texture's size. Maps of other sizes are resized (smoothly when reduced)."
	panel_field(&p, "Size", SIZE_TIP)
	size := app.preset.size == .Custom ? -1 : i32(app.preset.size)
	if panel_choice(&p, SIZE_LABELS, &size, SIZE_TIPS) do app.preset.size = Size_Policy(size)
	// The long side: the size Largest or Smallest gives, or one of your own.
	// A typed value may arrive after this frame's check (a click elsewhere
	// applies it): size_seen catches it on the next.
	LONG_TIP :: "The packed texture's long side in pixels, for odd and custom sizes; the other side keeps the maps' aspect. Drag or type a size, or pick Largest or Smallest again."
	set_custom :: proc(app: ^App) {
		app.preset.size = .Custom
		app.preset.size_px = clamp(int(math.round(app.size_edit)), SIZE_MIN, SIZE_MAX)
	}
	if app.size_seen != 0 && app.size_edit != app.size_seen do set_custom(app)
	long := app.preset.size == .Custom ? app.preset.size_px : max(app.out_w, app.out_h)
	if long == 0 do long = 2048
	app.size_edit = f32(long)
	app.size_seen = app.size_edit
	panel_field(&p, "Long side", LONG_TIP)
	panel_slider(&p, &app.size_edit, 16, SIZE_MAX, fmt.tprintf("%d px", long), LONG_TIP, widest = "16384 px", step = 1, log = true)
	if app.size_edit != app.size_seen { set_custom(app); app.size_seen = app.size_edit }
	panel_field(&p, "Depth", "Bits per channel of the saved file.")
	depth := i32(app.preset.bits16 ? 1 : 0)
	panel_choice(&p, DEPTH_LABELS, &depth, DEPTH_TIPS)
	app.preset.bits16 = depth == 1
	panel_field(&p, "Alpha", "Write an alpha channel (RGBA), or only RGB.")
	panel_check(&p, "Write alpha", &app.preset.alpha, "Write an alpha channel (RGBA), or only RGB.")
	panel_field(&p, "Import as", "How the packed file should be imported in your engine.")
	col := i32(app.preset.colour)
	panel_choice(&p, COLOUR_LABELS, &col, COLOUR_TIPS)
	app.preset.colour = Colour_Space(col)

	panel_section(&p, "BATCH")
	panel_field(&p, "Folder", "Pack every material in a folder with this preset; each is saved next to its maps.")
	if panel_button(&p, "Choose...", "Choose the folder (pick any texture in it), or drop the folder into the window.", !busy) do choose_batch_folder(app)
	ui.ui_why = "no folder chosen"
	if panel_button(&p, "Pack folder", "Pack every material in the folder with this preset.", app.batch_dir != "" && !busy) do start_batch(app)
	ui.ui_why = ""
	if app.batch_dir != "" do panel_note(&p, app.batch_dir)
	panel_field(&p, "", "")
	panel_check(&p, "Subfolders", &app.recursive, "Also pack the materials in subfolders.")
	panel_check(&p, "Overwrite", &app.overwrite, "Replace packed files that are there already (else they are skipped).")

	panel_section(&p, "VIEW")
	panel_field(&p, "Show", "The four channels, or the packed texture.")
	view := i32(app.view)
	if panel_choice(&p, VIEW_LABELS, &view, VIEW_TIPS) { app.view = View(view); app.result_dirty = true }
	ui.ui_why = "Show is Channels"
	panel_field(&p, "Result", "What the result view shows.", app.view == .Result)
	if panel_choice(&p, RESULT_LABELS, &app.result_show, RESULT_TIPS, app.view == .Result) do app.result_dirty = true
	ui.ui_why = ""

	panel_section(&p, "TOOLS")
	panel_field(&p, "Unpack", "The other way round.")
	if panel_button(&p, "Split channels...", "Write each channel of a packed texture as a greyscale PNG next to it (_R, _G, _B, _A) and load them. When the name tells the kind (Bricks_ORM: ORM), that preset is chosen, so another preset repacks the maps at once.", !busy) do split_dialog(app)

	if app.preset.colour == .Srgb && app.preset.alpha do panel_note(&p, "Import with sRGB on: RGB is colour; A stays linear data.")
	else do panel_note(&p, "Import with sRGB off (linear): the channels are data.")
	return panel_end(&p) - y
}

// ---------------------------------------------------------------------------
// The menu bar

@(private = "file")
Menu_Action :: enum { None, Open, Save, Save_As, Batch_Folder, Pack_Folder, Split, Quit, Preset, Save_Preset, Import_Preset, Presets_Folder, Clear }

menu_quit: bool // File > Quit was chosen

@(private = "file")
item :: proc(label: string, action: Menu_Action, enabled := true, shortcut := "", tip := "") -> ui.Menu_Item {
	return {label = label, action = int(action), enabled = enabled, shortcut = shortcut, tip = tip}
}

@(private = "file")
menus :: proc(app: ^App) -> []ui.Menu {
	free := app.job == nil
	has_any := false
	for t in app.tiles do if t.src != nil do has_any = true
	file := make([dynamic]ui.Menu_Item, context.temp_allocator)
	append(&file,
		item("Open...", .Open, free, shortcut = "Ctrl+O", tip = "Open maps: one brings the rest of its material set by name."),
		item("Save", .Save, free && has_any, shortcut = "Ctrl+S", tip = "Save next to the maps as <material><suffix>.png."),
		item("Save as...", .Save_As, free && has_any, tip = "Choose where to save the packed texture."),
		item("Clear all", .Clear, free && has_any, tip = "Empty every channel."),
		ui.Menu_Item{separator = true},
		item("Batch folder...", .Batch_Folder, free, tip = "Choose a folder to pack every material in."),
		item("Pack folder", .Pack_Folder, free && app.batch_dir != "", tip = "Pack every material in the batch folder."),
		item("Split channels...", .Split, free, tip = "Write each channel of a packed texture as a greyscale PNG and load them."),
		ui.Menu_Item{separator = true},
		item("Quit", .Quit))
	presets := make([dynamic]ui.Menu_Item, context.temp_allocator)
	for pr, i in app.presets {
		it := item(pr.name, .Preset, free)
		it.arg, it.radio, it.checked, it.raw = i, true, i == app.preset_i, !pr.builtin
		append(&presets, it)
	}
	append(&presets, ui.Menu_Item{separator = true},
		item("Save preset...", .Save_Preset, tip = "Save the current layout as a preset of your own."),
		item("Import preset...", .Import_Preset, tip = "Add a preset file someone shared with you."),
		item("Open presets folder", .Presets_Folder, tip = "Where your presets are kept, one .ini file each."))
	themes := make([dynamic]ui.Menu_Item, context.temp_allocator)
	ui.theme_menu_items(&themes)
	languages := make([dynamic]ui.Menu_Item, context.temp_allocator)
	ui.language_menu_items(&languages)
	layout := make([dynamic]ui.Menu_Item, context.temp_allocator)
	ui.mirror_menu_items(&layout)
	out := make([]ui.Menu, 5, context.temp_allocator)
	out[0] = {title = "File", items = file[:]}
	out[1] = {title = "Preset", items = presets[:]}
	out[2] = {title = "Theme", items = themes[:], opened = ui.theme_scan}
	out[3] = {title = "Language", items = languages[:], opened = ui.lang_scan}
	out[4] = {title = "Layout", items = layout[:]}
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
	case .Open: open_dialog(app)
	case .Save: save_output(app)
	case .Save_As: save_output_as(app)
	case .Clear: clear_all(app)
	case .Batch_Folder: choose_batch_folder(app)
	case .Pack_Folder: start_batch(app)
	case .Split: split_dialog(app)
	case .Quit: menu_quit = true
	case .Preset: choose_preset(app, chosen.arg)
	case .Save_Preset: save_preset_dialog(app)
	case .Import_Preset: import_preset_dialog(app)
	case .Presets_Folder:
		dir := presets_dir()
		if dir != "" { _ = os.make_directory_all(dir); ui.open_in_file_manager(dir) }
	}
	return
}

// ---------------------------------------------------------------------------

// The theme and the language at start: the stored ones. Autotests: Dark and
// English, or ADSORPTION_THEME=light|file and ADSORPTION_LANG=<code>.
gui_theme_start :: proc(autotest: bool, prefs: Gui_Prefs) -> string {
	choice := ui.Theme_Choice.Dark
	lang := prefs.language
	if autotest {
		switch os.get_env("ADSORPTION_THEME", context.temp_allocator) {
		case "light": choice = .Light
		case "file": choice = .File
		}
		lang = os.get_env("ADSORPTION_LANG", context.temp_allocator)
	} else {
		if prefs.theme_file != "" do ui.theme_path = strings.clone(prefs.theme_file)
		choice = ui.theme_startup_choice(prefs.theme)
	}
	ui.lang_scan()
	lang_problem := ui.lang_set(lang)
	problems := ui.theme_choose(choice)
	if lang_problem != "" do return problems == "" ? lang_problem : strings.concatenate({problems, "; ", lang_problem}, context.temp_allocator)
	return problems
}

// Dropped files: a folder sets the batch folder; one file onto a tile goes
// into that tile (Shift: as its second map); anything else is a material.
handle_drop :: proc(app: ^App, paths: []string, tile_rects: [4]rl.Rectangle) {
	if len(paths) == 1 && os.is_dir(paths[0]) {
		delete(app.batch_dir)
		app.batch_dir = strings.clone(paths[0])
		set_status(app, "Batch folder: %s - press Pack folder", app.batch_dir)
		return
	}
	m := rl.GetMousePosition()
	if len(paths) == 1 && app.view == .Channels {
		for r, c in tile_rects {
			if !rl.CheckCollisionPointRec(m, r) || (c == 3 && !app.preset.alpha) do continue
			load_into_tile(app, c, paths[0], rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT))
			return
		}
	}
	load_material(app, paths)
}

gui :: proc(initial: []string, autotest_out := "") {
	autotest := autotest_out != ""
	prefs, _ := gui_prefs_load()
	if autotest do prefs = {} // autotests: the same pictures whatever was stored
	rl.SetTraceLogLevel(.WARNING)
	ui.log_start()
	rl.SetConfigFlags({.WINDOW_RESIZABLE, .VSYNC_HINT})
	rl.InitWindow(1440, 900, "Adsorption")
	defer rl.CloseWindow()
	if prefs.window.x >= 640 && prefs.window.y >= 480 do ui.window_fit(prefs.window.x, prefs.window.y)
	rl.SetTargetFPS(60)
	if autotest do rl.SetMouseOffset(-1_000_000, -1_000_000)
	rl.SetExitKey(.KEY_NULL)
	theme_problems := strings.clone(gui_theme_start(autotest, prefs))
	defer delete(theme_problems)
	defer ui.theme_unload()

	app := App{last_tile = -1}
	app.presets = presets_list()
	want := autotest ? os.get_env("ADSORPTION_PRESET", context.temp_allocator) : prefs.preset
	app.preset_i = 0
	if want != "" do for pr, i in app.presets do if strings.equal_fold(pr.name, want) do app.preset_i = i
	app.preset = preset_clone(app.presets[app.preset_i])
	app.recursive = prefs.recursive == 2
	app.overwrite = prefs.overwrite == 2
	if prefs.batch_dir != "" && !autotest do app.batch_dir = strings.clone(prefs.batch_dir)
	if prefs.mirror >= 1 && prefs.mirror <= 3 do ui.mirror_mode = ui.Mirror_Mode(prefs.mirror - 1)
	set_status(&app, "Drop the maps of a material into the window, or one map onto a channel")
	if theme_problems != "" do set_status(&app, "Theme: %s", theme_problems)
	defer if app.job != nil do thread.join(app.job.thread)
	defer if !autotest do gui_prefs_save({
		window = {f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())},
		theme = f32(ui.theme_choice) + 1, language = ui.lang_code, theme_file = ui.theme_path,
		mirror = f32(ui.mirror_mode) + 1, preset = app.presets[app.preset_i].name, batch_dir = app.batch_dir,
		recursive = app.recursive ? 2 : 1, overwrite = app.overwrite ? 2 : 1,
	})
	if len(initial) > 0 do load_material(&app, initial)

	// Autotest: ADSORPTION_WINDOW="w h", ADSORPTION_MIRROR=on|off,
	// ADSORPTION_TIPAT="x y" (a tooltip as if the mouse rested there),
	// ADSORPTION_MENU=i (menu i open), ADSORPTION_SPLIT=FILE (split and load
	// it), ADSORPTION_SLOT="c empty fill mix"; captures the channels (OUT.png) and
	// the result (OUT_result.png).
	frame := 0
	stem := strings.trim_suffix(autotest_out, ".png")

	for !rl.WindowShouldClose() {
		free_all(context.temp_allocator)
		ui.ui_mirror_update()
		poll_job(&app)
		shot: cstring
		quit := false
		if autotest {
			frame += 1
			switch frame {
			case 2:
				if ws := os.get_env("ADSORPTION_WINDOW", context.temp_allocator); ws != "" {
					v: [2]f32
					for s, i in strings.fields(ws, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					rl.SetWindowSize(i32(v[0]), i32(v[1]))
				}
				switch os.get_env("ADSORPTION_MIRROR", context.temp_allocator) {
				case "on": ui.mirror_mode = .On
				case "off": ui.mirror_mode = .Off
				}
				ui.tip_mouse_at = [2]f32{-1e6, -1e6}
				if at := os.get_env("ADSORPTION_TIPAT", context.temp_allocator); at != "" {
					v: [2]f32
					for s, i in strings.fields(at, context.temp_allocator) do if i < 2 { x, _ := strconv.parse_f32(s); v[i] = x }
					ui.tip_mouse_at = v
				}
				if mo := os.get_env("ADSORPTION_MENU", context.temp_allocator); mo != "" { v, _ := strconv.parse_int(mo); ui.menu_show(v) }
				if sp := os.get_env("ADSORPTION_SPLIT", context.temp_allocator); sp != "" do split_and_load(&app, sp)
				if sl := os.get_env("ADSORPTION_SLOT", context.temp_allocator); sl != "" {
					// "c empty fill mix": channel c selected with those values
					v: [4]f32
					for s, i in strings.fields(sl, context.temp_allocator) do if i < 4 { x, _ := strconv.parse_f32(s); v[i] = x }
					app.sel = clamp(int(v[0]), 0, 3)
					app.preset.slots[app.sel].empty, app.preset.slots[app.sel].fill, app.preset.slots[app.sel].mix = v[1], v[2], v[3]
				}
			case 40: shot = strings.clone_to_cstring(autotest_out, context.temp_allocator)
			case 41: app.view = .Result; app.result_dirty = true; ui.menu_show(-1)
			case 44: shot = fmt.ctprintf("%s_result.png", stem); quit = true
			}
		}

		menu_busy := menu_frame(&app)
		if menu_quit do break

		sw, sh := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
		top := ui.menu_bar_h() + 10
		foot: f32 = 34
		panel_w := clamp(theme.panel_width, 320, sw * 0.5)
		panel_area := ui.window_mirror({12, top, panel_w, sh - top - foot - 8})
		views := ui.window_mirror({12 + panel_w + 18, top, sw - panel_w - 42, sh - top - foot - 8})
		gap: f32 = 10
		tw, th := (views.width - gap) / 2, (views.height - gap) / 2
		tile_rects: [4]rl.Rectangle
		for c in 0 ..< 4 {
			col, row := f32(c % 2), f32(c / 2)
			if ui.ui_rtl do col = 1 - col
			tile_rects[c] = {views.x + col * (tw + gap), views.y + row * (th + gap), tw, th}
		}

		if rl.IsFileDropped() {
			files := rl.LoadDroppedFiles()
			paths := make([]string, files.count, context.temp_allocator)
			for i in 0 ..< int(files.count) do paths[i] = strings.clone(string(files.paths[i]), context.temp_allocator)
			rl.UnloadDroppedFiles(files)
			if len(paths) > 0 do handle_drop(&app, paths, tile_rects)
		}

		// Keyboard shortcuts - not while a menu is open or a box is typed into.
		keys := !menu_busy && !ui.ui_typing() && app.edit.id == 0
		ctrl := rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL)
		if keys && app.job == nil {
			if ctrl && rl.IsKeyPressed(.S) do save_output(&app)
			if ctrl && rl.IsKeyPressed(.O) do open_dialog(&app)
			if rl.IsKeyPressed(.PAGE_DOWN) do choose_preset(&app, app.preset_i + 1)
			if rl.IsKeyPressed(.PAGE_UP) do choose_preset(&app, app.preset_i - 1)
			if rl.IsKeyPressed(.DELETE) do clear_tile(&app, app.sel)
		}
		if keys {
			if rl.IsKeyPressed(.TAB) { app.view = app.view == .Channels ? .Result : .Channels; app.result_dirty = true }
			for k in 0 ..< 4 do if rl.IsKeyPressed(rl.KeyboardKey(int(rl.KeyboardKey.ONE) + k)) do app.sel = k
			if !ctrl && rl.IsKeyPressed(.I) do app.preset.slots[app.sel].invert = !app.preset.slots[app.sel].invert
		}

		update_previews(&app)

		rl.SetMouseCursor(.DEFAULT)
		rl.BeginDrawing()
		rl.ClearBackground(ui.BLACK)

		if app.view == .Channels {
			for c in 0 ..< 4 do draw_tile(&app, c, tile_rects[c])
		} else do draw_result(&app, views)
		if app.job != nil {
			rl.DrawRectangleRec(views, rl.Fade(ui.BLACK, 0.75))
			cx, cy := views.x + views.width / 2, views.y + views.height / 2
			if app.job.kind == .Save {
				draw_text_centred(tr("Saving..."), cx, cy - 12, 24, ui.ACCENT)
			} else {
				total := sync.atomic_load(&app.job.total)
				done := sync.atomic_load(&app.job.done_n)
				draw_text_centred(tr("Packing the folder..."), cx, cy - 40, 24, ui.ACCENT)
				if total > 0 {
					bw: f32 = 360
					rl.DrawRectangleLinesEx({cx - bw / 2, cy, bw, 18}, 1, ui.ACCENT_MID)
					rl.DrawRectangleRec({cx - bw / 2 + 3, cy + 3, (bw - 6) * f32(done) / f32(total), 12}, ui.ACCENT)
					draw_text_centred(fmt.tprintf("%d / %d", done, total), cx, cy + 34, ui.FONT_SIZE, ui.ACCENT_BRIGHT)
				}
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

		ui.menu_draw(menus(&app))
		ui.ui_tooltip_draw()
		if shot != nil {
			rlgl.DrawRenderBatchActive()
			rl.TakeScreenshot(shot)
		}
		rl.EndDrawing()
		if quit do break
	}

	// Free what the GUI holds (the program ends next; this keeps leak checks quiet).
	for &t in app.tiles {
		source_release(&t.src); source_release(&t.second)
		delete(t.plane); delete(t.plane2); delete(t.plane_a); delete(t.shown)
		if t.tex_ok do rl.UnloadTexture(t.tex)
	}
	if app.result_ok do rl.UnloadTexture(app.result_tex)
	material_clear(&app.material)
	preset_destroy(&app.preset)
	presets_destroy(&app.presets)
	delete(app.status); delete(app.batch_dir)
}
