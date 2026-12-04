package ozone

// OzoneUV's chart type, and checking and saving tiled packings. The packing
// itself is Aftermath's (packing.odin calls it).

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:path/filepath"

// Flattened charts before packing (Aftermath uv.Charts), plus what only
// OzoneUV's cutting needs.
Uv_Charts :: struct {
	using charts: Uv_Charts_Base,
	edge_cost:   []f32,  // per corner: seam cost of its edge (length x crease/visibility factor); nil = plain length
	no_cut:      []bool, // per triangle: no new seam may touch it (round objects); may be nil
	forced_cuts: int,    // "Only my seams": pieces that needed a cut to lie flat at all (closed, or rings)
}

uv_charts_destroy :: proc(c: ^Uv_Charts) {
	uv_charts_base_destroy(&c.charts)
	delete(c.edge_cost); delete(c.no_cut)
	c^ = {}
}

uv_charts_clone :: proc(c: Uv_Charts) -> (o: Uv_Charts) {
	o.charts = uv_charts_base_clone(c.charts)
	if c.edge_cost != nil { o.edge_cost = make([]f32, len(c.edge_cost)); copy(o.edge_cost, c.edge_cost) }
	if c.no_cut != nil { o.no_cut = make([]bool, len(c.no_cut)); copy(o.no_cut, c.no_cut) }
	return
}

PACKER_NAMES := []string{"OzoneUV", "xatlas"}
MATERIAL_SQUARES_NAMES := []string{"Shared", "Own square", "UDIM"}
STACK_TILE_NAMES := []string{"U + 1", "V + 1"}

// Checks a tiled packing (selftest, OZONE_TILECHECK): every chart inside one
// tile, no texel of a tile shared by two charts (per material with own
// squares), and the texel density per chart over its expected density
// (texel_density x sqrt(weight)): lo..hi, per material group without a fixed density.
Tile_Check :: struct {
	outside:    int, // charts reaching out of their tile
	overlaps:   int, // texels drawn by two charts of the same tile
	spread:     f64, // largest hi / lo of the density ratio within a group (1 = even)
	ratio_lo, ratio_hi: f64, // density / expected, over all charts
	charts:     int,
	mixed:      int, // triangles in a chart of another material (with one square per material)
	even:       f64, // share of the surface whose chart density is within 2% of its group's largest chart
}

check_tiles :: proc(m: Mesh, r: Unwrap_Result, params: Unwrap_Params) -> (out: Tile_Check) {
	n := r.chart_count
	nf := triangle_count(m)
	res := max(params.resolution, 16)
	by_mat := params.material_squares != .Off && len(m.face_material) == nf
	tile := make([][2]int, n, context.temp_allocator)
	seen := make([]bool, n, context.temp_allocator)
	group := make([]int, n, context.temp_allocator)
	a3 := make([]f64, n, context.temp_allocator)
	auv := make([]f64, n, context.temp_allocator)
	wsum := make([]f64, n, context.temp_allocator)
	mat_area := make(map[[2]i32]f64, 64, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		q0, q1, q2 := r.uvs[r.uv_index[3 * f]], r.uvs[r.uv_index[3 * f + 1]], r.uvs[r.uv_index[3 * f + 2]]
		if !seen[ch] {
			cen := (q0 + q1 + q2) / 3
			tile[ch] = {int(math.floor(cen.x)), int(math.floor(cen.y))}
			seen[ch] = true
		}
		p0, p1, p2 := m.positions[m.indices[3 * f]], m.positions[m.indices[3 * f + 1]], m.positions[m.indices[3 * f + 2]]
		a := f64(linalg.length(linalg.cross(p1 - p0, p2 - p0))) / 2
		if by_mat do mat_area[{ch, m.face_material[f]}] += a
		a3[ch] += a
		auv[ch] += abs(f64(linalg.cross(q1 - q0, q2 - q0))) / 2
		wsum[ch] += a * face_weight(m, params, f)
	}
	// A chart's group: its material with the most area (as the packer decides).
	if by_mat {
		best := make([]f64, n, context.temp_allocator)
		for &b in best do b = -1
		for f in 0 ..< nf {
			ch := r.face_chart[f]
			if ch < 0 || int(ch) >= n do continue
			mat := m.face_material[f]
			a := mat_area[{ch, mat}]
			if a > best[ch] || (a == best[ch] && int(mat) + 1 < group[ch]) { best[ch], group[ch] = a, int(mat) + 1 }
		}
		for f in 0 ..< nf do if ch := r.face_chart[f]; ch >= 0 && int(ch) < n && group[ch] != int(m.face_material[f]) + 1 do out.mixed += 1
	}
	bad := make([]bool, n, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		t := tile[ch]
		for k in 0 ..< 3 {
			q := r.uvs[r.uv_index[3 * f + k]]
			if f64(q.x) < f64(t.x) - 1e-6 || f64(q.x) > f64(t.x + 1) + 1e-6 || f64(q.y) < f64(t.y) - 1e-6 || f64(q.y) > f64(t.y + 1) + 1e-6 do bad[ch] = true
		}
	}
	for b in bad do if b do out.outside += 1
	// Owner chart per texel, per (tile, group): triangles sampled at least twice per texel.
	Key :: struct { t: [2]int, g: int }
	grids := make(map[Key][]i32, 16, context.temp_allocator)
	for f in 0 ..< nf {
		ch := r.face_chart[f]
		if ch < 0 || int(ch) >= n do continue
		key := Key{tile[ch], group[ch]}
		g, found := grids[key]
		if !found {
			g = make([]i32, res * res, context.temp_allocator)
			for &o in g do o = -1
			grids[key] = g
		}
		o := [2]f32{f32(tile[ch].x), f32(tile[ch].y)}
		q0, q1, q2 := r.uvs[r.uv_index[3 * f]] - o, r.uvs[r.uv_index[3 * f + 1]] - o, r.uvs[r.uv_index[3 * f + 2]] - o
		longest := max(linalg.length(q1 - q0), linalg.length(q2 - q1), linalg.length(q0 - q2)) * f32(res)
		steps := clamp(int(math.ceil(longest * 2)), 2, 2048)
		for i in 0 ..= steps do for j in 0 ..= steps - i {
			u, v := f32(i) / f32(steps), f32(j) / f32(steps)
			q := q0 + (q1 - q0) * u + (q2 - q0) * v
			x, y := clamp(int(q.x * f32(res)), 0, res - 1), clamp(int(q.y * f32(res)), 0, res - 1)
			cell := &g[y * res + x]
			if cell^ >= 0 && cell^ != ch do out.overlaps += 1
			cell^ = ch
		}
	}
	// Density per chart over its expected one.
	n_groups := 1
	for gi in group do n_groups = max(n_groups, gi + 1)
	glo := make([]f64, n_groups, context.temp_allocator)
	ghi := make([]f64, n_groups, context.temp_allocator)
	for g in 0 ..< n_groups { glo[g] = max(f64); ghi[g] = 0 }
	out.ratio_lo, out.ratio_hi = max(f64), 0
	for ch in 0 ..< n do if a3[ch] > 0 && auv[ch] > 0 {
		w := wsum[ch] / a3[ch]
		d := math.sqrt(auv[ch] / a3[ch]) * f64(res) / math.sqrt(w)
		ratio := d / f64(max(r.texel_density, 1e-30))
		out.ratio_lo, out.ratio_hi = min(out.ratio_lo, ratio), max(out.ratio_hi, ratio)
		glo[group[ch]], ghi[group[ch]] = min(glo[group[ch]], ratio), max(ghi[group[ch]], ratio)
		out.charts += 1
	}
	out.spread = 1
	for g in 0 ..< n_groups do if ghi[g] > 0 do out.spread = max(out.spread, ghi[g] / glo[g])
	big := make([]int, n_groups, context.temp_allocator)
	for &b in big do b = -1
	for ch in 0 ..< n do if a3[ch] > 0 && auv[ch] > 0 && (big[group[ch]] < 0 || a3[ch] > a3[big[group[ch]]]) do big[group[ch]] = ch
	ratio_of :: proc(ch: int, a3, auv, wsum: []f64) -> f64 { return math.sqrt(auv[ch] / a3[ch] / (wsum[ch] / a3[ch])) }
	in_band, total: f64
	for ch in 0 ..< n do if a3[ch] > 0 && auv[ch] > 0 {
		q := ratio_of(ch, a3, auv, wsum) / ratio_of(big[group[ch]], a3, auv, wsum)
		total += a3[ch]
		if abs(q - 1) <= 0.02 do in_band += a3[ch]
	}
	out.even = total > 0 ? in_band / total : 1
	return
}
// The layout PNG per UDIM tile. One tile in use: just `path`. More: every
// tile as <name>.<UDIM>.png (<name>.1001.png, <name>.1002.png...), the
// numbered sequence Mari, Substance, Blender (<UDIM>) and renderers read.
// The tiles are those the charts lie in now (edits can move charts).
save_tile_layouts :: proc(m: Mesh, r: Unwrap_Result, size: int, path: string) -> (ok: bool, written: int) {
	rr := r
	_, used := chart_tiles(&rr)
	if len(used) <= 1 {
		if !save_layout_png(m, r, size, path) do return false, 0
		return true, 1
	}
	shifted := r
	shifted.uvs = make([][2]f32, len(r.uvs))
	defer delete(shifted.uvs)
	for t in used {
		for uv, i in r.uvs do shifted.uvs[i] = uv - {f32(t.x), f32(t.y)}
		p := udim_path(path, tile_udim(t))
		if !save_layout_png(m, shifted, size, p) do return false, written
		written += 1
	}
	return true, written
}

// <name>.<UDIM><ext> for <name><ext>.
udim_path :: proc(path: string, udim: int) -> string {
	ext := filepath.ext(path)
	return fmt.tprintf("%s.%d%s", path[:len(path) - len(ext)], udim, ext)
}
