package ozone

// The Target buttons (UNWRAP): settings for a game asset (one UV map, every
// chart in the 0-1 square, optionally at a fixed texel density) or for UDIM
// tiles (VFX: a fixed density spilling over tiles, each material in its own).
//
// Each target remembers its own settings and its last result while the model
// stays loaded. Switching back to a target whose result was made with the
// same other settings and the same painted seams shows that result at once
// (with its chart edits) instead of unwrapping again.

import "core:math"
import "core:math/linalg"
import "core:slice"

Target :: enum i32 { Game, Udim, None } // None: the settings match neither (changed by hand)
TARGET_NAMES := []string{"Game asset", "UDIM (VFX)"}

Target_Memory :: struct {
	params: Unwrap_Params, // the settings of its last result
	result: Unwrap_Result,
	marks:  int, // the painted seams' version it was made with
	has:    bool,
}

target_of :: proc(p: Unwrap_Params) -> Target {
	if p.material_squares == .Off && !p.stack_offset && (p.density == 0 || p.one_square) do return .Game
	if p.density > 0 && !p.one_square do return .Udim // a fixed density spills into tiles (each material in its own or not)
	return .None
}

// --target udim without --density: udim_density once the model is loaded.
UDIM_AUTO_DENSITY :: -1

// About the texel density at which the charts fill one square (texels per
// model unit at `resolution`), from the surface area alone: before any
// unwrap, and the same for a model in centimetres as in metres.
fill_density :: proc(m: Mesh, resolution: int) -> f32 {
	area: f64
	for t in 0 ..< triangle_count(m) {
		a, b, c := m.positions[m.indices[3 * t]], m.positions[m.indices[3 * t + 1]], m.positions[m.indices[3 * t + 2]]
		area += 0.5 * f64(linalg.length(linalg.cross(b - a, c - a)))
	}
	if !(area > 0) do return 256
	return f32(f64(resolution) * math.sqrt(0.7 / area)) // packed charts cover about 70% of the square
}

// The UDIM target's density when none is set: twice the density that fills
// one square, a power of two (about four tiles).
udim_density :: proc(fill: f32) -> f32 {
	return clamp(math.pow(2, math.round(math.log2(2 * max(fill, 1e-6)))), 4, 65536)
}

unwrap_result_clone :: proc(r: Unwrap_Result) -> Unwrap_Result {
	out := r
	out.uvs = slice.clone(r.uvs)
	out.uv_index = slice.clone(r.uv_index)
	out.xref = slice.clone(r.xref)
	out.face_chart = slice.clone(r.face_chart)
	out.face_heat = slice.clone(r.face_heat)
	out.seams = slice.clone(r.seams)
	out.face_stacked = slice.clone(r.face_stacked)
	return out
}

// Forgets the remembered results (a new model).
target_memory_clear :: proc(app: ^App) {
	for &tm in app.target_mem {
		if tm.has do unwrap_result_destroy(&tm.result)
		tm = {}
	}
}

// The settings that make up a target.
@(private = "file")
take_target_fields :: proc(to: ^Unwrap_Params, from: Unwrap_Params) {
	to.density, to.material_squares, to.stack_offset, to.one_square = from.density, from.material_squares, from.stack_offset, from.one_square
}

apply_target :: proc(app: ^App, t: Target) {
	if t == .None do return
	// The result on screen belongs to the target being left: remember it.
	if old := target_of(app.params); old != .None && app.has_result && app.job == nil && app.params == app.last_params {
		tm := &app.target_mem[old]
		if tm.has do unwrap_result_destroy(&tm.result)
		tm^ = {params = app.params, result = unwrap_result_clone(app.result), marks = app.last_marks, has = true}
	}
	tm := &app.target_mem[t]
	if tm.has {
		take_target_fields(&app.params, tm.params) // this target's own settings, as last used
	} else {
		switch t {
		case .Game:
			// A fixed density stays (charts that don't fit the square get the largest density that does).
			app.params.material_squares = .Off
			app.params.stack_offset = false
			app.params.one_square = true
			if target_of(app.params) == .Udim do app.params.density = 0
		case .Udim:
			// Twice the density that fills one square now (a power of two): about four tiles.
			if app.params.density <= 0 || app.params.one_square {
				// Without a result, from the model's size: a fixed 512 px/unit put every chart of a
				// centimetre-scale model (an FBX from Blender) in a tile of its own, shrunk.
				fill: f32 = 256
				if app.has_result && app.result.texel_density > 0 do fill = app.result.texel_density
				else if app.has_mesh do fill = fill_density(app.mesh, app.params.resolution)
				app.params.density = udim_density(fill)
			}
			app.params.one_square = false
			app.params.material_squares = .Udim
		case .None:
		}
	}
	// Nothing else changed since this target's last result: show it at once.
	if tm.has && app.has_result && app.job == nil && tm.params == app.params && tm.marks == app.last_marks {
		unwrap_result_destroy(&app.result)
		app.result = unwrap_result_clone(tm.result)
		app.last_params = app.params
		pinned := chart_edit_new_result(app)
		build_gpu(app)
		udim_frame_new_result(app)
		set_status(app, "Target: %s, its last result (nothing else changed)%s", tr(TARGET_NAMES[t]), pinned)
		return
	}
	switch t {
	case .Game:
		if app.params.density > 0 do set_status(app, "Target: game asset. One UV map at %.6g px/unit (lowered if the charts don't fit the square)", app.params.density)
		else do set_status(app, "%s", tr("Target: game asset. One UV map: every chart in the 0-1 square, as large as fits"))
	case .Udim:
		set_status(app, "Target: UDIM tiles at %.6g px/unit (Density sets how many tiles: higher, more texels and tiles)", app.params.density)
	case .None:
	}
}
