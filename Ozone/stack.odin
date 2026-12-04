package ozone

// Stacking: identical pieces share their UV space. A model's buttons, rivets,
// belt loops or mirrored halves of a symmetric part are textured once; their
// charts lie on top of each other in the UV map, which saves texture space
// (the standard "stack identical islands" of DCC packers).
//
//   - Units: pieces cut apart anyway: separate shells of the mesh, split
//     further at part borders when Parts are on.
//   - Candidates: same number of faces and vertices, same area and principal
//     moments (a signature, as in symmetry detection: N. Mitra, L. Guibas,
//     M. Pauly, "Partial and Approximate Symmetry Detection for 3D Geometry",
//     SIGGRAPH 2006: match signatures, align, verify).
//   - Alignment: the best rigid motion between corresponding vertices, by the
//     closed-form quaternion method (B. Horn, "Closed-Form Solution of
//     Absolute Orientation Using Unit Quaternions", JOSA A 4(4), 1987), also
//     for the mirrored copy. Verified: every vertex within 0.1% of the
//     unit's size. Corresponding vertices: in the same order (copies made by
//     copy and paste, array or mirror modifiers, or instancing), with the
//     corner order reversed for mirror copies.
//   - The copy gets the original's charts and UVs exactly; the packer places
//     only the original, and copies sit at the same place moved by one whole
//     UV unit (U + 1): with repeating texture lookup they read the same
//     texels, while bakers and painters, which only look inside 0..1, see one
//     copy (rule 12 in docs/uv-rules.md).
//   - Pieces that touch each other are never stacked (rule 13: the two
//     halves of a face across its centre line would show a seam).

import "aftermath:mesh"

// Replaces the charts of every copy by copies of its original's charts (same
// UVs, so they stack). Returns the number of stacked copies.
stack_charts :: proc(m: Mesh, c: ^Uv_Charts, borders: []bool, mirror := false) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count == 0 do return 0
	unit, count := mesh.find_units(m, borders)
	if count < 2 do return 0
	matches := mesh.find_copies(m, unit, count, mirror)
	return apply_stacking(m, c, unit, count, matches)
}

// Hidden charts (every face hidden, see hidden.odin) are stacked onto a
// visible chart of the same outline, mirrored or not: the bottom of a letter
// onto its top. Returns the number stacked.
stack_hidden_charts :: proc(m: Mesh, c: ^Uv_Charts, hidden: []bool) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count < 2 do return 0
	unit := make([]i32, nf, context.temp_allocator)
	copy(unit, c.face_chart)
	role := make([]i8, c.chart_count, context.temp_allocator)
	for &r in role do r = -1 // hidden until a visible face is seen
	for f in 0 ..< nf do if ch := c.face_chart[f]; ch >= 0 && !hidden[f] do role[ch] = 1
	// Charts that are already stacked copies take no part.
	if c.stack_of != nil do for s, ch in c.stack_of do if s >= 0 do role[ch] = 0
	matches := mesh.find_copies(m, unit, c.chart_count, true, role)
	return apply_stacking(m, c, unit, c.chart_count, matches)
}

// Gives every unit that is a copy its original's charts (same UVs).
@(private = "file")
apply_stacking :: proc(m: Mesh, c: ^Uv_Charts, unit: []i32, count: int, matches: []mesh.Stack_Match) -> int {
	nf := triangle_count(m)
	n_copies := 0
	for s in matches do if s.master >= 0 do n_copies += 1
	if n_copies == 0 do return 0

	// Old chart -> kept? (charts of copies are dropped; charts never cross units)
	is_copy_face := make([]bool, nf, context.temp_allocator)
	for f in 0 ..< nf do is_copy_face[f] = matches[unit[f]].master >= 0
	new_id := make([]i32, c.chart_count, context.temp_allocator)
	for &x in new_id do x = -1
	kept := 0
	for f in 0 ..< nf {
		ch := c.face_chart[f]
		if ch < 0 || is_copy_face[f] || new_id[ch] >= 0 do continue
		new_id[ch] = i32(kept)
		kept += 1
	}
	// Rebuild: kept charts keep their vertices (renumbered), copies get new
	// charts, one per chart of their original.
	out: Uv_Charts
	out.uv_index = make([]u32, len(c.uv_index))
	out.face_chart = make([]i32, nf)
	vmap := make(map[u32]u32, len(c.uvs), context.temp_allocator)
	for f in 0 ..< nf {
		if is_copy_face[f] do continue
		out.face_chart[f] = c.face_chart[f] >= 0 ? new_id[c.face_chart[f]] : -1
		for k in 0 ..< 3 {
			v := c.uv_index[3 * f + k]
			nv, found := vmap[v]
			if !found {
				nv = u32(len(out.uvs))
				append(&out.uvs, c.uvs[v])
				append(&out.src, c.src[v])
				vmap[v] = nv
			}
			out.uv_index[3 * f + k] = nv
		}
	}
	stack := make([dynamic]i32, kept, context.temp_allocator)
	mirror := make([dynamic]bool, kept, context.temp_allocator)
	for &s in stack do s = -1
	// Charts kept from an earlier stacking stay stacked.
	if c.stack_of != nil do for ch in 0 ..< min(len(c.stack_of), len(new_id)) {
		if new_id[ch] < 0 do continue
		if s := c.stack_of[ch]; s >= 0 && int(s) < len(new_id) && new_id[s] >= 0 do stack[new_id[ch]] = new_id[s]
	}
	next := i32(kept)
	for s, u in matches {
		if s.master < 0 do continue
		// Faces of this copy in order, matched to the original's faces.
		copy_faces := make([dynamic]i32, context.temp_allocator)
		for f in 0 ..< nf do if unit[f] == i32(u) do append(&copy_faces, i32(f))
		chart_of := make(map[i32]i32, 8, context.temp_allocator)      // original chart -> new copy chart
		vert_of := make(map[[2]u32]u32, 64, context.temp_allocator)    // (copy chart, original chart vertex) -> new vertex
		for i in 0 ..< len(copy_faces) {
			fc, fo := copy_faces[i], s.faces[i]
			och := new_id[c.face_chart[fo]]
			nch, found := chart_of[och]
			if !found {
				nch = next
				next += 1
				chart_of[och] = nch
				append(&stack, och)
				append(&mirror, s.mirrored)
			}
			out.face_chart[fc] = nch
			for k in 0 ..< 3 {
				kk := k // the copy's corner
				ko := int(s.corner[i][kk]) // the original's corner it matches
				ov := out.uv_index[3 * int(fo) + ko] // the original's (renumbered) vertex at that corner
				key := [2]u32{u32(nch), ov}
				nv, have := vert_of[key]
				if !have {
					nv = u32(len(out.uvs))
					append(&out.uvs, out.uvs[ov])
					append(&out.src, m.indices[3 * int(fc) + kk])
					vert_of[key] = nv
				}
				out.uv_index[3 * int(fc) + kk] = nv
			}
		}
	}
	out.chart_count = int(next)
	out.stack_of = make([]i32, out.chart_count)
	copy(out.stack_of, stack[:])
	out.edge_cost = c.edge_cost; c.edge_cost = nil
	out.no_cut = c.no_cut; c.no_cut = nil
	out.straight = c.straight; c.straight = nil
	// Stacked units are never cut further to pack (their charts must stay equal).
	if out.no_cut == nil do out.no_cut = make([]bool, nf)
	is_master := make([]bool, count, context.temp_allocator)
	for s in matches do if s.master >= 0 do is_master[s.master] = true
	for f in 0 ..< nf do if matches[unit[f]].master >= 0 || is_master[unit[f]] do out.no_cut[f] = true
	uv_charts_destroy(c)
	c^ = out
	return n_copies
}

// Charts of the same outline within one piece (the top and bottom of a
// letter, the front and back of a card), mirrored or not, are stacked
// too. Charts that touch each other never are (rule 13), and charts already
// stacked as copies take no part. Returns the number stacked.
stack_similar_charts :: proc(m: Mesh, c: ^Uv_Charts) -> int {
	nf := triangle_count(m)
	if nf == 0 || c.chart_count < 2 do return 0
	unit := make([]i32, nf, context.temp_allocator)
	copy(unit, c.face_chart)
	role := make([]i8, c.chart_count, context.temp_allocator)
	for &r in role do r = 2
	if c.stack_of != nil do for s, ch in c.stack_of do if s >= 0 do role[ch] = 0
	matches := mesh.find_copies(m, unit, c.chart_count, false, role)
	return apply_stacking(m, c, unit, c.chart_count, matches)
}
