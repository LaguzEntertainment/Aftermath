package ozone

// LSCM and strip straightening are Aftermath's (uv/lscm.odin,
// uv/straighten.odin, docs/straighten.md); here they get OzoneUV's solver
// threads, and an unwrap's charts are flattened again with them.

import "core:math"
import "core:math/linalg"
import "aftermath:uv"

STRAIGHTEN_LIMIT :: uv.STRAIGHTEN_LIMIT

// uv.lscm_flatten on OzoneUV's solver threads.
lscm_flatten :: proc(m: Mesh, faces: []i32, allocator := context.allocator) -> (verts: []u32, uvs: [][2]f32, ok: bool) {
	return uv.lscm_flatten(m, faces, allocator, solver_threads())
}

// uv.straighten_strips on OzoneUV's solver threads.
straighten_strips :: proc(m: Mesh, c: ^Uv_Charts, limit: f32) -> (done: int) {
	return uv.straighten_strips(m, &c.charts, limit, solver_threads())
}

// Re-flattens every chart of an unwrap with LSCM and packs the result with
// xatlas's packer (packing is the next part to replace). Charts that cannot be
// flattened keep the previous unwrap's shape.
reflatten_with_lscm :: proc(m: Mesh, r: ^Unwrap_Result, params: Unwrap_Params) -> (failed: int, err: string) {
	slim_iterations, slim_tutte := 0, 0
	defer { r.slim_iterations = slim_iterations; r.slim_tutte = slim_tutte }
	// Faces per chart. xatlas leaves faces it considers degenerate out of every
	// chart (index -1); they go into one extra chart at the end.
	for c in r.face_chart do if c < 0 { r.chart_count += 1; break }
	for &c in r.face_chart do if c < 0 do c = i32(r.chart_count - 1)
	chart_faces := make([][dynamic]i32, r.chart_count, context.temp_allocator)
	for c, t in r.face_chart do append(&chart_faces[c], i32(t))

	// New atlas vertices: one per (chart, mesh vertex); UVs in model units.
	charts := Uv_Charts{charts = {uv_index = make([]u32, len(m.indices)), face_chart = make([]i32, len(r.face_chart)), chart_count = r.chart_count}}
	defer uv_charts_destroy(&charts)
	copy(charts.face_chart, r.face_chart)
	uvs, xref, uv_index := &charts.uvs, &charts.src, charts.uv_index
	for faces in chart_faces {
		if len(faces) == 0 do continue
		verts, cuv, ok := lscm_flatten(m, faces[:], context.temp_allocator)
		if params.flatten == .Slim {
			// SLIM starts from LSCM when that has no flipped triangles, else from Tutte.
			init := ok ? cuv : nil
			suv, stats, sok := uv.slim_flatten(m, verts, faces[:], init, threads = solver_threads())
			if sok {
				cuv, ok = suv, true
				slim_iterations += stats.iterations
				if stats.init == .Tutte do slim_tutte += 1
			}
		}
		base := u32(len(uvs^))
		if ok {
			id := make(map[u32]u32, len(verts), context.temp_allocator)
			for v, i in verts { id[v] = base + u32(i); append(uvs, cuv[i]); append(xref, v) }
			for t in faces do for k in 0 ..< 3 do uv_index[3 * int(t) + k] = id[m.indices[3 * int(t) + k]]
		} else {
			failed += 1
			// Keep xatlas's shape, scaled to model units like the others.
			area3, area2: f32
			for t in faces {
				p0, p1, p2 := m.positions[m.indices[3 * int(t)]], m.positions[m.indices[3 * int(t) + 1]], m.positions[m.indices[3 * int(t) + 2]]
				area3 += linalg.length(linalg.cross(p1 - p0, p2 - p0)) / 2
				q0, q1, q2 := r.uvs[r.uv_index[3 * int(t)]], r.uvs[r.uv_index[3 * int(t) + 1]], r.uvs[r.uv_index[3 * int(t) + 2]]
				area2 += abs(linalg.cross(q1 - q0, q2 - q0)) / 2
			}
			s := area2 > 0 ? math.sqrt(area3 / area2) : 1
			id := make(map[u32]u32, context.temp_allocator)
			for t in faces do for k in 0 ..< 3 {
				old := r.uv_index[3 * int(t) + k]
				if _, found := id[old]; !found {
					id[old] = u32(len(uvs^))
					append(uvs, r.uvs[old] * s)
					append(xref, r.xref[old])
				}
				uv_index[3 * int(t) + k] = id[old]
			}
		}
	}

	if perr := pack_uv_charts(m, charts, params, r); perr != "" do return failed, perr
	return failed, ""
}

// Frees the per-vertex parts of a result before they are rebuilt.
unwrap_result_destroy_uvs :: proc(r: ^Unwrap_Result) {
	uv_atlas_clear(&r.atlas)
}
