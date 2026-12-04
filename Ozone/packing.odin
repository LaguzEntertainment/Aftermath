package ozone

// Packing through Aftermath's packer (uv/pack.odin, uv/packer.odin), with
// what only OzoneUV does around it: cutting charts that hold the packing
// back (boxcut.odin) and its debug output.

import "core:fmt"
import "core:math"
import "core:os"
import "aftermath:uv"

// Packs the charts and fills the UV parts of `r` (then measures it).
// `layout` (may be nil) keeps the layout for stable repacks (OzoneUV packer).
pack_uv_charts :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result, layout: ^Pack_Layout = nil, stable := false) -> string {
	// Texel weights per material: the charts are scaled first, then packed as usual.
	c := c
	k, has_weights := uv.chart_weights(m, c.charts, params.pack)
	weighted: Uv_Charts
	defer if has_weights do uv_charts_destroy(&weighted)
	if has_weights {
		weighted = uv_charts_clone(c)
		uv.scale_charts(&weighted.charts, k)
		c = weighted
	}
	if params.packer == .Own {
		cache: uv.Shape_Cache
		defer uv.shape_cache_destroy(&cache)
		uv.shared_shapes = &cache
		defer uv.shared_shapes = nil
		return pack_ozone(m, c, params, r, layout, stable)
	}
	if os.get_env("OZONE_PREPACK", context.temp_allocator) != "" do debug_prepack(m, c)
	return uv.pack_xatlas(m, c.charts, params.pack, &r.atlas)
}

// Aftermath's own packer (uv.pack_own), with OzoneUV's box cut before the
// packing into one square.
pack_ozone :: proc(m: Mesh, c: Uv_Charts, params: Unwrap_Params, r: ^Unwrap_Result, layout: ^Pack_Layout, stable: bool) -> string {
	// A fixed texel density, or one square per material: packed tile by tile
	// (no cuts for packing, no stable layout).
	tiled := uv.pack_is_tiled(m, c.charts, params.pack)
	if tiled && uv.pack_one_square_first(params.pack) {
		err := uv.pack_tiled(m, c.charts, params.pack, &r.atlas, layout)
		if err == "" && r.tiles <= 1 && r.shrunk == 0 do return ""
		uv.pack_tiled_undo(&r.atlas)
		largest := params
		largest.density = 0
		err = pack_ozone(m, c, largest, r, layout, stable)
		if err == "" do r.density_lowered = params.density
		return err
	}
	if tiled do return uv.pack_tiled(m, c.charts, params.pack, &r.atlas, layout)
	// Charts that hold the scale down are cut first (boxcut.odin). Not on a
	// stable repack: that keeps the charts as they were.
	if params.pack_cuts != .Off && !params.only_my_seams && !stable { // only my seams: no cuts for packing either
		refined, n_cuts, seam_ratio := box_cut(m, c, params)
		if n_cuts > 0 {
			defer uv_charts_destroy(&refined)
			// The cuts were chosen with the quick estimate. Pack both versions
			// with the full search and keep the cuts only if they still win on
			// the same score (fill x seam ratio^-0.2).
			plain := params
			plain.pack_cuts = .Off
			uncut: Unwrap_Result
			err0 := pack_ozone(m, c, plain, &uncut, nil, false)
			err1 := pack_ozone(m, refined, plain, r, layout, false)
			if err1 == "" && (err0 != "" || f64(r.utilization) * math.pow(seam_ratio, -0.2) > f64(uncut.utilization)) {
				unwrap_result_destroy(&uncut)
				r.pack_cuts = n_cuts
				return ""
			}
			unwrap_result_destroy(&uncut)
			if os.get_env("OZONE_TRACE", context.temp_allocator) != "" do fmt.printfln("box cut: the full packing without the cuts is as good; cuts dropped")
			// Only the packed arrays go: the counts set before packing (parts,
			// plates, hidden, forced cuts, file seams, repacked) stay.
			unwrap_result_destroy_uvs(r)
			return pack_ozone(m, c, plain, r, layout, false)
		}
	}
	return uv.pack_untiled(m, c.charts, params.pack, &r.atlas, layout, stable)
}
