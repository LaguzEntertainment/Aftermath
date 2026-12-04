package ozone

// One unwrap: seams + flattening + packing (all by xatlas for now), then the
// numbers that say how good the result is: charts, seam length, stretch, how
// much of the square is used.
//
// The charted atlas is kept between runs (Atlas_Cache): settings that only
// affect packing (size, padding, rotation) just pack again, which takes a
// fraction of a second instead of redoing the seams.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:sync"
import "core:time"
import "aftermath:spatial"
import "aftermath:bake"
import "aftermath:mesh"
import "aftermath:uv"
import "aftermath:uv/xatlas"
import "aftermath:gpu"

// How the seams are searched for. All three give the same kind of charts;
// see docs/speed-research.md.
Seam_Mode :: enum i32 {
	Standard,  // xatlas as published
	Fast,      // same charts, grown incrementally (A)
	Ozone,     // OzoneUV's own cutting (cut.odin): few seams, in creases; flattened with SLIM
}
SEAM_MODE_NAMES := []string{"xatlas", "xatlas fast", "OzoneUV"}

Unwrap_Params :: struct {
	using pack: Pack_Options, // resolution, padding, rotation, up, packer, density, materials, stack tile (Aftermath uv)
	quality:    f32, // 0 = fewest seams .. 1 = least stretch
	mode:       Seam_Mode,
	flatten:    Flatten,
	hide:       f32,     // 0..1: how strongly seams are pulled into hidden places (OzoneUV)
	pack_cuts:  Pack_Cuts, // cut charts that hold the packing back (boxcut.odin)
	texture_edges: f32,   // 0..1: pull seams onto colour edges of the model's own texture (Aftermath bake/texedges.odin)
	feature_lines: f32,   // 0..1: pull seams onto valleys and ridges of the surface (featurelines.odin)
	parts:      Parts_Mode, // cut the model into texturable parts first (parts.odin)
	stack:      bool,       // identical pieces share their UV space (stack.odin)
	mirror:     bool,       // with stack: split symmetric pieces into mirrored halves that stack
	stack_offset: bool,     // stacked copies moved by U + 1 (for bakers); false: exactly on their original
	hidden:     Hidden_Mode, // faces nobody can see: Normal, Shrink or Stack onto a visible match (hidden.odin)
	plates:     bool,        // thin plates (a pull tab, a card) get front, back and edge charts (plates.odin)
	file_uv_seams: bool,     // the file's own UV seams are kept as seams (fileseams.odin)
	hard_edges: bool,        // the file's hard edges (split normals) are seams (fileseams.odin)
	keep_polygons: bool,     // the file's quads / polygons stay whole: no seam along their diagonals (Aftermath model/quads.odin)
	follow_field: f32,       // 0..1: seams follow the cross field, as in pattern making (crossfield.odin)
	only_my_seams: bool,     // no seams but the painted ones and the file's (if taken): no automatic cuts; a piece that can't lie flat gets only the cut it needs
	straighten: f32,         // > 0: strips (walls, bevels, rims cut open) laid straight if that adds at most this much stretch (0.05 = 5%) (Aftermath uv/straighten.odin)
	darts: bool,             // a dart (slit) instead of a split where that is enough and cheaper (cut.odin)
	sym_seams: bool,         // mirror-symmetric pieces get mirrored seams (symseams.odin); the plane itself stays open
}

UP_NAMES := []string{"Y", "Z"}

// Who flattens the charts: xatlas, or OzoneUV's own LSCM on its own sparse
// solver (packing is still xatlas's either way).
Flatten :: enum i32 {
	Xatlas,
	Lscm,
	Slim, // LSCM (or Tutte), then SLIM: balances angles and areas, never flips
}
FLATTEN_NAMES := []string{"xatlas", "LSCM", "SLIM"}

DEFAULT_UNWRAP :: Unwrap_Params{pack = {resolution = 2048, padding = 4, rotate = true, up = .Y, packer = .Own, upright = false}, quality = 0.4, mode = .Ozone, flatten = .Slim, hide = 0.6, pack_cuts = .Few, feature_lines = 0.5, plates = true, keep_polygons = true, follow_field = 0.5}

// The artist's own marks, painted with the seam brush (brush.odin):
// edges that must be seams, faces where no seam may go.
Seam_Marks :: struct {
	cut:     []bool, // per corner: the edge from this corner is a seam (both half-edges set)
	keep:    []bool, // per face: no seam through or around it
	version: int,    // changes with every edit (part of the cache key)
	join:    []bool, // per corner: never a hard edge (a bar's long sides, bars.odin); nil mostly. Not painted.
}

seam_marks_clone :: proc(s: Seam_Marks) -> (c: Seam_Marks) {
	c.cut = make([]bool, len(s.cut)); copy(c.cut, s.cut)
	c.keep = make([]bool, len(s.keep)); copy(c.keep, s.keep)
	c.version = s.version
	return
}

seam_marks_destroy :: proc(s: ^Seam_Marks) {
	delete(s.cut); delete(s.keep); delete(s.join)
	s^ = {}
}

// What decides the charts; anything else only needs packing again.
@(private = "file")
Chart_Key :: struct {
	marks:   int, // Seam_Marks.version
	quality: f32,
	mode:    Seam_Mode,
	hide:    f32,
	up:      Up_Axis,
	texture_edges: f32,
	feature_lines: f32,
	parts:   Parts_Mode,
	stack:   bool,
	mirror:  bool,
	hidden:  Hidden_Mode,
	plates:  bool,
	file_uv_seams: bool,
	hard_edges: bool,
	keep_polygons: bool,
	follow_field: f32,
	only_my_seams: bool,
	straighten: f32,
	sym_seams: bool,
	darts: bool,
}

// A charted atlas, kept so that packing-only changes skip the seam search.
// Belongs to one mesh; destroy it when the mesh changes. Not thread-safe:
// only one unwrap may use it at a time.
Atlas_Cache :: struct {
	atlas: ^xatlas.Atlas,
	key:   Chart_Key,
	ozone: Uv_Charts, // OzoneUV mode: our own charts, flattened, before packing
	has_ozone: bool,
	layout: Pack_Layout, // the last packing (OzoneUV mode), for stable repacks
	parts:  int,         // parts found for the cached charts
	hidden: int,         // hidden charts stacked or shrunk
	plates: int,         // thin plates given front, back and edge charts
	forced: int,         // "Only my seams": charts that needed a cut to lie flat
	straightened: int,   // strips laid straight (Aftermath uv/straighten.odin)
	file_seams: File_Seams, // seams taken from the file
}

atlas_cache_destroy :: proc(c: ^Atlas_Cache) {
	if c.atlas != nil do xatlas.Destroy(c.atlas)
	if c.has_ozone do uv_charts_destroy(&c.ozone)
	pack_layout_destroy(&c.layout)
	c^ = {}
}

Unwrap_Result :: struct {
	using atlas: Uv_Atlas, // the packed charts (Aftermath uv.Atlas)
	ms:           f64,
	repacked:     bool, // charts came from the cache; only packing ran
	pack_cuts:    int,  // cuts made to pack tighter (boxcut.odin)
	parts:        int,  // parts found (parts.odin; 0 = not used)
	hidden:       int,  // hidden charts stacked onto a visible match or shrunk (hidden.odin)
	plates:       int,  // thin plates given front, back and edge charts (plates.odin)
	forced_cuts:  int,  // "Only my seams": charts that needed a cut nobody painted, to lie flat at all (closed, rings, handles)
	file_seams:   File_Seams, // seams taken from the file (fileseams.odin)
	straightened: int,  // strips laid straight (Aftermath uv/straighten.odin)
	lscm_failed:  int,  // charts LSCM could not flatten (kept xatlas's shape)
	slim_iterations: int, // total SLIM iterations over all charts
	slim_tutte:      int, // charts where SLIM had to start from Tutte (LSCM had flips)
}

unwrap_result_destroy :: proc(r: ^Unwrap_Result) {
	uv_atlas_destroy(&r.atlas)
	r^ = {}
}

// Progress of the running unwrap, 0..1 (read by the GUI from another thread).
unwrap_progress: f32

// Set from another thread to stop the running unwrap early (the library's
// progress callback, dll/): checked between phases and by the cutter, which
// then accepts every piece as it is. unwrap then returns UNWRAP_CANCELLED.
unwrap_cancel: bool
UNWRAP_CANCELLED :: "cancelled"

@(private = "file")
on_progress :: proc "c" (category: xatlas.ProgressCategory, progress: i32, user: rawptr) -> bool {
	spans := [xatlas.ProgressCategory][2]f32{
		.ADDMESH = {0, 0.05}, .COMPUTECHARTS = {0.05, 0.6}, .PACKCHARTS = {0.6, 0.95}, .BUILDOUTPUTMESHES = {0.95, 1},
	}
	s := spans[category]
	sync.atomic_store(&unwrap_progress, s[0] + (s[1] - s[0]) * f32(progress) / 100)
	return !sync.atomic_load(&unwrap_cancel) // false stops xatlas
}

// Quality slider -> xatlas's chart cost limit. Lower cost = smaller, flatter
// charts (more seams, less stretch). 0.4 gives xatlas's default of 2.
quality_to_max_cost :: proc(q: f32) -> f32 {
	return math.exp(math.lerp(math.ln(f32(8)), math.ln(f32(0.25)), clamp(q, 0, 1)))
}

// One-off unwrap (CLI, tests): nothing is kept.
unwrap :: proc(m: Mesh, params: Unwrap_Params, marks: ^Seam_Marks = nil) -> (r: Unwrap_Result, err: string) {
	cache: Atlas_Cache
	defer atlas_cache_destroy(&cache)
	return unwrap_cached(&cache, m, params, marks)
}

unwrap_cached :: proc(cache: ^Atlas_Cache, m: Mesh, params: Unwrap_Params, marks: ^Seam_Marks = nil) -> (r: Unwrap_Result, err: string) {
	sync.atomic_store(&unwrap_progress, 0)
	phase_start()
	// Keep polygons off: the cutter sees triangles only (a shallow copy without
	// the polygon list; nothing in it is freed here).
	m := m
	if !params.keep_polygons do m.face_poly = nil
	key := Chart_Key{quality = params.quality, mode = params.mode, hide = params.hide, up = params.up, texture_edges = params.texture_edges, feature_lines = params.feature_lines, parts = params.parts, stack = params.stack, mirror = params.mirror, hidden = params.hidden, plates = params.plates, file_uv_seams = params.file_uv_seams, hard_edges = params.hard_edges, keep_polygons = params.keep_polygons, follow_field = params.follow_field, only_my_seams = params.only_my_seams, straighten = params.straighten, sym_seams = params.sym_seams, darts = params.darts, marks = marks != nil ? marks.version : 0}
	if params.mode == .Ozone {
		// Only the painted seams changed: unchanged charts keep their place
		// (a texture already painted for them still fits).
		old := cache.key
		stable := cache.has_ozone && old.marks != key.marks && old.quality == key.quality && old.mode == key.mode && old.hide == key.hide && old.up == key.up && old.texture_edges == key.texture_edges && old.feature_lines == key.feature_lines && old.parts == key.parts && old.stack == key.stack && old.mirror == key.mirror && old.hidden == key.hidden
		if !cache.has_ozone || cache.key != key {
			layout := cache.layout
			cache.layout = {}
			atlas_cache_destroy(cache)
			cache.layout = layout
			guide: []f32
			auto := !params.only_my_seams // "Only my seams": none of the automatic seams below
			if auto && (params.texture_edges > 0 || params.parts != .Off) { // parts lay their borders on colour edges
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				guide = bake.texture_edge_strength(m)
				phase_mark("texture edges")
			}
			defer delete(guide)
			lines: []f32
			if auto && (params.feature_lines > 0 || params.parts != .Off) {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				lines = mesh.feature_line_strength(m)
				phase_mark("feature lines")
			}
			defer delete(lines)
			// Parts (parts.odin): their borders are seams from the start, like
			// painted ones (never where the artist painted Keep).
			cut_marks := marks
			part_marks: Seam_Marks
			defer seam_marks_destroy(&part_marks)
			if auto && params.parts != .Off {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				part, n_parts := find_parts(m, params.parts, lines, guide)
				defer delete(part)
				if n_parts > 1 {
					borders := part_borders(m, part)
					part_marks = {cut = borders, keep = make([]bool, triangle_count(m)), version = key.marks}
					if marks != nil {
						for c in 0 ..< len(borders) do if c < len(marks.cut) && marks.cut[c] do part_marks.cut[c] = true
						if len(marks.keep) == len(part_marks.keep) do copy(part_marks.keep, marks.keep)
					}
					if len(part_marks.keep) == triangle_count(m) do for c in 0 ..< len(borders) do if borders[c] && part_marks.keep[c / 3] && !(marks != nil && c < len(marks.cut) && marks.cut[c]) do part_marks.cut[c] = false
					cut_marks = &part_marks
				}
				cache.parts = n_parts
			}
			// Mirror halves (stack.odin): symmetric units are split along their
			// plane of symmetry, so the halves stack as mirrored copies. What was
			// split is kept for halves triangulated differently (mirrortransfer.odin).
			mirror_side: []i8
			mirror_plane_of: []i32
			mirror_planes: [dynamic]mesh.Mirror_Plane
			defer { delete(mirror_side); delete(mirror_plane_of); delete(mirror_planes) }
			if auto && params.stack && params.mirror {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				sym, n_planes := mesh.symmetry_borders(m, part_marks.cut, &mirror_side, &mirror_plane_of, &mirror_planes)
				if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" { nt := 0; for x in sym do if x do nt += 1; fmt.printfln("mirror: %d planes, %d border half-edges", n_planes, nt) }
				if n_planes > 0 {
					if part_marks.cut == nil {
						part_marks = {cut = sym, keep = make([]bool, triangle_count(m)), version = key.marks}
						if marks != nil {
							for c in 0 ..< len(sym) do if c < len(marks.cut) && marks.cut[c] do part_marks.cut[c] = true
							if len(marks.keep) == len(part_marks.keep) do copy(part_marks.keep, marks.keep)
						}
					} else {
						for c in 0 ..< len(sym) do if sym[c] do part_marks.cut[c] = true
						delete(sym)
					}
					// Never through faces the artist painted Keep.
					for c in 0 ..< len(part_marks.cut) do if part_marks.cut[c] && part_marks.keep[c / 3] && !(marks != nil && c < len(marks.cut) && marks.cut[c]) do part_marks.cut[c] = false
					cut_marks = &part_marks
				}
			}
			// Seams from the file (fileseams.odin): its UV seams and hard edges.
			cache.file_seams = {}
			if params.file_uv_seams || params.hard_edges {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				fb, info := file_seam_borders(m, params.file_uv_seams, params.hard_edges)
				cache.file_seams = info
				if fb != nil {
					if part_marks.cut == nil {
						part_marks = {cut = fb, keep = make([]bool, triangle_count(m)), version = key.marks}
						if marks != nil {
							for c in 0 ..< len(fb) do if c < len(marks.cut) && marks.cut[c] do part_marks.cut[c] = true
							if len(marks.keep) == len(part_marks.keep) do copy(part_marks.keep, marks.keep)
						}
					} else {
						for c in 0 ..< len(fb) do if fb[c] do part_marks.cut[c] = true
						delete(fb)
					}
					for c in 0 ..< len(part_marks.cut) do if part_marks.cut[c] && part_marks.keep[c / 3] && !(marks != nil && c < len(marks.cut) && marks.cut[c]) do part_marks.cut[c] = false
					cut_marks = &part_marks
				}
			}
			// Thin plates (plates.odin): front, back and edge apart from the start.
			cache.plates = 0
			if auto && params.plates {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				pb, n_plates := plate_borders(m)
				if n_plates > 0 {
					if part_marks.cut == nil {
						part_marks = {cut = pb, keep = make([]bool, triangle_count(m)), version = key.marks}
						if marks != nil {
							for c in 0 ..< len(pb) do if c < len(marks.cut) && marks.cut[c] do part_marks.cut[c] = true
							if len(marks.keep) == len(part_marks.keep) do copy(part_marks.keep, marks.keep)
						}
					} else {
						for c in 0 ..< len(pb) do if pb[c] do part_marks.cut[c] = true
						delete(pb)
					}
					for c in 0 ..< len(part_marks.cut) do if part_marks.cut[c] && part_marks.keep[c / 3] && !(marks != nil && c < len(marks.cut) && marks.cut[c]) do part_marks.cut[c] = false
					cut_marks = &part_marks
				}
				cache.plates = n_plates
				// Frames (bars.odin): bars apart at their mitred joints.
				if bc, bj, n_joints := bar_joints(m); n_joints > 0 {
					if part_marks.cut == nil {
						part_marks = {cut = bc, keep = make([]bool, triangle_count(m)), version = key.marks}
						if marks != nil {
							for c in 0 ..< len(bc) do if c < len(marks.cut) && marks.cut[c] do part_marks.cut[c] = true
							if len(marks.keep) == len(part_marks.keep) do copy(part_marks.keep, marks.keep)
						}
					} else {
						for c in 0 ..< len(bc) do if bc[c] do part_marks.cut[c] = true
						delete(bc)
					}
					for c in 0 ..< len(part_marks.cut) do if part_marks.cut[c] && part_marks.keep[c / 3] && !(marks != nil && c < len(marks.cut) && marks.cut[c]) do part_marks.cut[c] = false
					part_marks.join = bj
					cut_marks = &part_marks
				} else do delete(bj)
			}
			// Hidden faces (hidden.odin): their borders are seams from the start.
			hidden: []bool
			defer delete(hidden)
			if auto && params.hidden != .Normal {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				hidden = spatial.hidden_faces(m.mesh)
				hb, any_border := spatial.hidden_borders(m.mesh, hidden)
				if any_border {
					if part_marks.cut == nil {
						part_marks = {cut = hb, keep = make([]bool, triangle_count(m)), version = key.marks}
						if marks != nil {
							for c in 0 ..< len(hb) do if c < len(marks.cut) && marks.cut[c] do part_marks.cut[c] = true
							if len(marks.keep) == len(part_marks.keep) do copy(part_marks.keep, marks.keep)
						}
					} else {
						for c in 0 ..< len(hb) do if hb[c] do part_marks.cut[c] = true
						delete(hb)
					}
					for c in 0 ..< len(part_marks.cut) do if part_marks.cut[c] && part_marks.keep[c / 3] && !(marks != nil && c < len(marks.cut) && marks.cut[c]) do part_marks.cut[c] = false
					cut_marks = &part_marks
				} else do delete(hb)
			}
			// The cross field (crossfield.odin), for pattern-making seams.
			field: mesh.Cross_Field
			defer mesh.cross_field_destroy(&field)
			if auto && params.follow_field > 0 {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				field = mesh.cross_field(m, field_lambda())
				phase_mark("cross field")
			}
			if sync.atomic_load(&unwrap_cancel) do return {}, UNWRAP_CANCELLED
			if auto && params.sym_seams && !(params.stack && params.mirror) {
				cache.ozone, _ = symmetric_cut(m, params.quality, params.hide, up_vector(params.up), cut_marks, guide, params.texture_edges, lines, params.feature_lines, params.follow_field > 0 ? &field : nil, params.follow_field, params.darts)
			} else do cache.ozone = ozone_cut(m, params.quality, params.hide, up_vector(params.up), cut_marks, guide, params.texture_edges, lines, params.feature_lines, params.follow_field > 0 && auto ? &field : nil, params.follow_field, params.only_my_seams, params.darts)
			phase_mark("cutting and flattening")
			cache.forced = cache.ozone.forced_cuts
			// Strips laid straight (Aftermath uv/straighten.odin), before stacking copies them.
			cache.straightened = 0
			if params.straighten > 0 {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				cache.straightened = straighten_strips(m, &cache.ozone, params.straighten)
				phase_mark("straightening")
			}
			// Stacking (stack.odin): identical pieces get their original's charts.
			if params.stack {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				stack_charts(m, &cache.ozone, part_marks.cut, params.mirror)
				phase_mark("stacking")
				// Halves that didn't match vertex for vertex: the second takes the first's charts.
				if params.mirror && len(mirror_planes) > 0 {
					made := transfer_mirror_halves(m, &cache.ozone, mirror_side, mirror_plane_of, mirror_planes[:])
					if os.get_env("OZONE_STACKDEBUG", context.temp_allocator) != "" do fmt.printfln("mirror transfer: %d charts copied to second halves", made)
				}
				stack_similar_charts(m, &cache.ozone) // also charts of the same outline within a piece
			}
			// Hidden charts: stacked onto a visible chart of the same outline (Stack),
			// the rest shrunk.
			cache.hidden = 0
			if hidden != nil {
				arena: mem.Dynamic_Arena
				mem.dynamic_arena_init(&arena)
				defer mem.dynamic_arena_destroy(&arena)
				context.temp_allocator = mem.dynamic_arena_allocator(&arena)
				if params.hidden == .Stack do cache.hidden += stack_hidden_charts(m, &cache.ozone, hidden)
				cache.hidden += shrink_hidden_charts(m, &cache.ozone, hidden)
			}
			cache.has_ozone, cache.key = true, key
		} else {
			r.repacked = true
		}
		r.parts = cache.parts
		cache.ozone.stack_overlap = !params.stack_offset // packing only: no new cut needed
		r.hidden = cache.hidden
		r.plates = cache.plates
		r.forced_cuts = cache.forced
		r.file_seams = cache.file_seams
		if sync.atomic_load(&unwrap_cancel) do return {}, UNWRAP_CANCELLED
		uv.prof_find, uv.prof_shape, uv.prof_find_calls = 0, 0, 0
		if os.get_env("OZONE_TRACE", context.temp_allocator) != "" { uv.prof_seen = make(map[[3]u64]int); uv.prof_on = true }
		err = pack_uv_charts(m, cache.ozone, params, &r, &cache.layout, stable)
		r.straightened = cache.straightened // after packing: a dropped Box Cutter result clears r
		if os.get_env("OZONE_TRACE", context.temp_allocator) != "" { used, what := gpu.status(); fmt.eprintfln("packing work (all threads): placement search %.0f ms in %d searches, rasterising %.0f ms; GPU %s: %s, %d rasterisations there (%.0f ms inside, %.0f ms waiting)", f64(uv.prof_find) / 1e6, uv.prof_find_calls, f64(uv.prof_shape) / 1e6, used ? "used" : "not used", what, gpu.raster_calls(), f64(gpu.work_ns) / 1e6, f64(gpu.wait_ns) / 1e6); total := 0; for _, n in uv.prof_seen do total += n; fmt.eprintfln("shapes: %d asked for, %d different (chart, angle, scale); cache %d hits, %d made (%d with the cache full)", total, len(uv.prof_seen), uv.prof_hits, uv.prof_misses, uv.prof_full); uv.prof_hits, uv.prof_misses, uv.prof_full = 0, 0, 0; delete(uv.prof_seen); uv.prof_seen = nil; uv.prof_on = false }
		phase_mark("packing")
		return
	}
	if cache.atlas == nil || cache.key != key {
		atlas_cache_destroy(cache)
		atlas := xatlas.Create()
		xatlas.SetProgressCallback(atlas, on_progress, nil)

		decl: xatlas.MeshDecl
		xatlas.MeshDeclInit(&decl)
		decl.vertexPositionData = raw_data(m.positions)
		decl.vertexPositionStride = size_of([3]f32)
		decl.vertexCount = u32(len(m.positions))
		decl.indexData = raw_data(m.indices)
		decl.indexCount = u32(len(m.indices))
		decl.indexFormat = .UINT32
		if e := xatlas.AddMesh(atlas, &decl, 1); e != .SUCCESS {
			xatlas.Destroy(atlas)
			return {}, fmt.tprintf("xatlas could not take the mesh: %s", xatlas.AddMeshErrorString(e))
		}
		chart: xatlas.ChartOptions
		xatlas.ChartOptionsInit(&chart)
		chart.maxCost = quality_to_max_cost(params.quality)
		chart.incrementalGrowing = params.mode != .Standard
		xatlas.ComputeCharts(atlas, &chart)
		if sync.atomic_load(&unwrap_cancel) { xatlas.Destroy(atlas); return {}, UNWRAP_CANCELLED }
		cache.atlas, cache.key = atlas, key
	} else {
		r.repacked = true
	}
	atlas := cache.atlas

	pack: xatlas.PackOptions
	xatlas.PackOptionsInit(&pack)
	pack.resolution = u32(params.resolution)
	pack.padding = u32(params.padding)
	pack.bilinear = true
	pack.rotateCharts = params.rotate
	pack.rotateChartsToAxis = params.rotate
	xatlas.PackCharts(atlas, &pack)

	if atlas.meshCount != 1 || atlas.width == 0 do return {}, "xatlas produced no atlas"
	out := atlas.meshes[0]
	if int(out.indexCount) != len(m.indices) do return {}, "xatlas changed the triangle count"

	r.chart_count = int(atlas.chartCount)
	if atlas.atlasCount > 0 do r.utilization = atlas.utilization[0]
	// One scale for both axes: xatlas may return a non-square atlas, and
	// dividing u and v by different sizes would stretch every chart.
	side := f32(max(atlas.width, atlas.height))
	r.uvs = make([][2]f32, out.vertexCount)
	r.xref = make([]u32, out.vertexCount)
	for i in 0 ..< int(out.vertexCount) {
		v := out.vertexArray[i]
		r.uvs[i] = {v.uv.x / side, 1 - v.uv.y / side}
		r.xref[i] = v.xref
	}
	r.uv_index = make([]u32, len(m.indices))
	for i in 0 ..< len(m.indices) do r.uv_index[i] = out.indexArray[i]
	r.face_chart = make([]i32, triangle_count(m))
	for t in 0 ..< len(r.face_chart) do r.face_chart[t] = out.vertexArray[out.indexArray[3 * t]].chartIndex

	unmirror_charts(m, &r)
	measure(m, &r)
	if params.flatten != .Xatlas {
		failed, lerr := reflatten_with_lscm(m, &r, params)
		if lerr != "" do return r, lerr
		r.lscm_failed = failed
		unmirror_charts(m, &r)
	}
	return r, ""
}

// Charts that came out mirrored (most of their UV area turned the other way
// than the surface: a texture would read backwards on them) are flipped back
// across their own vertical centre line, so they stay where they were packed.
// xatlas's pipeline mirrored 5-37% of the UV area. Every chart has its own
// atlas vertices, so flipping one moves no other.
unmirror_charts :: proc(m: Mesh, r: ^Unwrap_Result) {
	n := r.chart_count
	if n == 0 do return
	signed := make([]f64, n, context.temp_allocator)
	lo := make([]f32, n, context.temp_allocator)
	hi := make([]f32, n, context.temp_allocator)
	for i in 0 ..< n { lo[i] = max(f32); hi[i] = -max(f32) }
	for t in 0 ..< triangle_count(m) {
		ch := r.face_chart[t]
		if ch < 0 || int(ch) >= n do continue
		q0, q1, q2 := r.uvs[r.uv_index[3 * t]], r.uvs[r.uv_index[3 * t + 1]], r.uvs[r.uv_index[3 * t + 2]]
		signed[ch] += f64(linalg.cross(q1 - q0, q2 - q0))
		lo[ch] = min(lo[ch], q0.x, q1.x, q2.x)
		hi[ch] = max(hi[ch], q0.x, q1.x, q2.x)
	}
	done := make([]bool, len(r.uvs), context.temp_allocator)
	for t in 0 ..< triangle_count(m) {
		ch := r.face_chart[t]
		if ch < 0 || int(ch) >= n || signed[ch] >= 0 do continue
		for k in 0 ..< 3 {
			v := r.uv_index[3 * t + k]
			if done[v] do continue
			done[v] = true
			r.uvs[v].x = lo[ch] + hi[ch] - r.uvs[v].x
		}
	}
}

// The file's own UVs as a result, so they can be shown and measured the same
// way (and compared with a fresh unwrap). Corners share an atlas vertex when
// they share both the mesh vertex and the UV.
result_from_mesh_uvs :: proc(m: Mesh) -> (r: Unwrap_Result, ok: bool) {
	if len(m.uvs) != len(m.indices) || len(m.indices) == 0 do return
	Key :: struct { v: u32, uv: [2]f32 }
	ids := make(map[Key]u32, context.temp_allocator)
	uvs: [dynamic][2]f32
	xref: [dynamic]u32
	r.uv_index = make([]u32, len(m.indices))
	for c in 0 ..< len(m.indices) {
		k := Key{m.indices[c], m.uvs[c]}
		id, found := ids[k]
		if !found {
			id = u32(len(uvs))
			ids[k] = id
			append(&uvs, m.uvs[c])
			append(&xref, m.indices[c])
		}
		r.uv_index[c] = id
	}
	r.uvs = uvs[:]
	r.xref = xref[:]

	// Charts: atlas vertices connected through triangles (union-find).
	parent := make([]u32, len(uvs), context.temp_allocator)
	for &p, i in parent do p = u32(i)
	find :: proc(parent: []u32, x: u32) -> u32 {
		x := x
		for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
		return x
	}
	for t in 0 ..< triangle_count(m) {
		a := find(parent, r.uv_index[3 * t])
		for k in 1 ..< 3 {
			b := find(parent, r.uv_index[3 * t + k])
			if a != b do parent[b] = a
		}
	}
	chart_of := make(map[u32]i32, context.temp_allocator)
	r.face_chart = make([]i32, triangle_count(m))
	for t in 0 ..< len(r.face_chart) {
		root := find(parent, r.uv_index[3 * t])
		id, found := chart_of[root]
		if !found { id = i32(len(chart_of)); chart_of[root] = id }
		r.face_chart[t] = id
	}
	r.chart_count = len(chart_of)
	measure(m, &r)
	if r.uv_area < 1e-9 {
		// All UVs on one spot (placeholder UVs): treat as having none.
		unwrap_result_destroy(&r)
		return {}, false
	}
	// The same numbers as after an unwrap (the result line): seams are mesh
	// edges whose two triangles have different UVs on them; tiles are the UDIM
	// squares the charts lie in (by each chart's lower corner).
	// The seam edges are kept too: the 3D view draws r.seams, and without them a
	// model's own UVs showed none of their seams until it was unwrapped.
	Edge_Uv :: struct { a, b: u32 } // the UV ids at the edge's lower and higher vertex
	seen := make(map[[2]u32]Edge_Uv, len(m.indices), context.temp_allocator)
	seams: [dynamic][2]u32
	for t in 0 ..< triangle_count(m) do for k in 0 ..< 3 {
		c0, c1 := 3 * t + k, 3 * t + (k + 1) % 3
		v0, v1 := m.indices[c0], m.indices[c1]
		u0, u1 := r.uv_index[c0], r.uv_index[c1]
		if v0 > v1 { v0, v1 = v1, v0; u0, u1 = u1, u0 }
		key := [2]u32{v0, v1}
		if e, found := seen[key]; found {
			if r.uvs[e.a] != r.uvs[u0] || r.uvs[e.b] != r.uvs[u1] {
				r.seam_length += linalg.length(m.positions[v1] - m.positions[v0])
				append(&seams, key)
			}
		} else do seen[key] = {u0, u1}
	}
	r.seams = seams[:]
	lo := make([][2]f32, r.chart_count, context.temp_allocator)
	for &l in lo do l = {1e30, 1e30}
	for ch, t in r.face_chart do for k in 0 ..< 3 do lo[ch] = linalg.min(lo[ch], r.uvs[r.uv_index[3 * t + k]])
	tiles := make(map[[2]i32]bool, 16, context.temp_allocator)
	for l in lo do tiles[{i32(math.floor(l.x + 1e-4)), i32(math.floor(l.y + 1e-4))}] = true
	r.tiles = max(len(tiles), 1)
	tu, tv: [2]i32 = {1 << 30, -(1 << 30)}, {1 << 30, -(1 << 30)}
	for k in tiles { tu = {min(tu[0], k.x), max(tu[1], k.x)}; tv = {min(tv[0], k.y), max(tv[1], k.y)} }
	r.tiles_u, r.tiles_v = int(tu[1] - tu[0] + 1), int(tv[1] - tv[0] + 1)
	r.utilization = r.uv_area / f32(r.tiles) // overlapping charts count twice: only a rough figure
	// Texel density at a texture size of 1 (the result line multiplies by Size).
	r.texel_density = r.surface_area > 0 ? math.sqrt(r.uv_area / r.surface_area) : 0
	return r, true
}

describe_result :: proc(r: Unwrap_Result, allocator := context.temp_allocator) -> string {
	return fmt.aprintf("%d charts  seams %.3g  stretch %.3f, %.0f%% over 10%%, worst %.2f  packed %.0f%%  %.2fs",
		r.chart_count, r.seam_length, r.stretch_l2, r.distorted * 100, r.stretch_max, r.utilization * 100, r.ms / 1000, allocator = allocator)
}

// OZONE_TRACE: time since the last mark, per phase of an unwrap.
@(private = "file")
phase_t: time.Tick

phase_mark :: proc(what: string) {
	if os.get_env("OZONE_TRACE", context.temp_allocator) == "" do return
	now := time.tick_now()
	if phase_t != {} do fmt.eprintfln("phase: %s %.0f ms (since the last mark)", what, time.duration_milliseconds(time.tick_diff(phase_t, now)))
	phase_t = now
}

phase_start :: proc() { phase_t = time.tick_now() }

// The cross field's alignment weight: Aftermath's default, or
// OZONE_FIELD_LAMBDA to try others.
field_lambda :: proc() -> f64 {
	if s := os.get_env("OZONE_FIELD_LAMBDA", context.temp_allocator); s != "" {
		if v, ok := strconv.parse_f64(s); ok do return v
	}
	return mesh.FIELD_LAMBDA
}
