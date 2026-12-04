package remesh

// UVs, normals and materials for a new mesh on the same surface as an input
// mesh (a remeshed one), looked up on the input. Each new face finds its
// material and UV chart from its centre; each corner then takes the closest
// point of the input on that chart only. A straightened seam can run a
// little into the next chart; a corner there takes the nearest UV of its own
// chart, so its face never spans the gap between two charts in the texture.

import "core:math/linalg"
import "aftermath:mesh"
import "aftermath:par"
import "aftermath:spatial"

// The input, ready for lookups. Refers to `m`: keep it alive and unchanged.
Reference :: struct {
	m:     mesh.Mesh,
	bvh:   spatial.Bvh,
	chart: []i32, // per face: its UV chart (faces joined by edges that are no UV seam and no material change); nil without UVs
}

// `hm`: the half-edge mesh of m as built by halfedge_from_mesh (half-edge
// h is m's corner h).
reference_make :: proc(m: mesh.Mesh, hm: ^mesh.Halfedge_Mesh, allocator := context.allocator) -> (r: Reference) {
	r.m = m
	r.bvh = spatial.bvh_build(m, allocator)
	r.chart = uv_charts(m, hm, allocator)
	return
}

reference_destroy :: proc(r: ^Reference, allocator := context.allocator) {
	spatial.bvh_destroy(&r.bvh)
	delete(r.chart, allocator)
	r^ = {}
}

// UV seam: the corners at either end of the edge of h differ across it.
is_uv_seam :: proc(m: mesh.Mesh, hm: ^mesh.Halfedge_Mesh, h: i32) -> bool {
	t := hm.twin[h]
	if t < 0 || len(m.uvs) != len(m.indices) do return false
	return m.uvs[h] != m.uvs[mesh.he_next(t)] || m.uvs[mesh.he_next(h)] != m.uvs[t]
}

// Per face, its UV chart: the lowest face of its piece of faces joined by
// edges that are no UV seam and no material change. nil without UVs.
uv_charts :: proc(m: mesh.Mesh, hm: ^mesh.Halfedge_Mesh, allocator := context.allocator) -> []i32 {
	if len(m.uvs) != len(m.indices) do return nil
	nf := mesh.triangle_count(m)
	has_mat := len(m.face_material) == nf
	parent := make([]i32, nf, allocator)
	for &p, i in parent do p = i32(i)
	for h in 0 ..< i32(len(hm.vert)) {
		t := hm.twin[h]
		if t < 0 || t < h do continue
		f, g := mesh.he_face(h), mesh.he_face(t)
		if is_uv_seam(m, hm, h) || (has_mat && m.face_material[f] != m.face_material[g]) do continue
		ra, rb := uf_root(parent, f), uf_root(parent, g)
		if ra != rb do parent[max(ra, rb)] = min(ra, rb) // the lower face is the root: the same charts on every run
	}
	for i in 0 ..< nf do parent[i] = uf_root(parent, i32(i))
	return parent
}

// Union-find: the root of x, halving the path on the way.
uf_root :: proc(parent: []i32, x: i32) -> i32 {
	x := x
	for parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
	return x
}

// The mesh `m` (positions and faces) with UVs, normals and materials from
// the reference, where the reference has them. Allocated with `allocator`.
// `face_poly` (optional, as model.Scene.face_poly: a polygon's triangles
// are consecutive): each polygon takes one material and one chart, and
// each of its vertices one UV and normal, so the polygon stays whole in
// export.
transfer :: proc(ref: ^Reference, m: mesh.Mesh, threads := 0, allocator := context.allocator, face_poly: []i32 = nil) -> (out: mesh.Mesh) {
	context.allocator = allocator
	append(&out.positions, ..m.positions[:])
	append(&out.indices, ..m.indices[:])
	nf := mesh.triangle_count(m)
	t := Transfer{ref = ref, m = m, out = &out}
	t.uv = len(ref.m.uvs) == len(ref.m.indices)
	t.nrm = len(ref.m.normals) == len(ref.m.indices)
	t.mat = len(ref.m.face_material) == mesh.triangle_count(ref.m)
	if t.uv do resize(&out.uvs, len(m.indices))
	if t.nrm do resize(&out.normals, len(m.indices))
	if t.mat do resize(&out.face_material, nf)
	if !(t.uv || t.nrm || t.mat) do return
	// Polygons as face ranges: start[i] .. start[i + 1].
	start := make([dynamic]i32, 0, nf + 1, context.temp_allocator)
	for f in 0 ..< nf do if f == 0 || len(face_poly) != nf || face_poly[f] != face_poly[f - 1] do append(&start, i32(f))
	append(&start, i32(nf))
	t.start = start[:]
	par.parallel_for(len(start) - 1, &t, transfer_chunk, 256, threads)
	return
}

@(private = "file")
Transfer :: struct {
	ref:          ^Reference,
	m:            mesh.Mesh,
	out:          ^mesh.Mesh,
	start:        []i32,
	uv, nrm, mat: bool,
}

@(private = "file")
transfer_chunk :: proc(data: rawptr, begin, end, _: int) {
	t := (^Transfer)(data)
	ref := t.ref.m
	for pi in begin ..< end {
		f0, f1 := int(t.start[pi]), int(t.start[pi + 1])
		// The polygon's centre (area-weighted) and normal.
		centre: [3]f32
		n: [3]f32
		if f1 - f0 == 1 {
			centre = mesh.face_centre(t.m, f0)
			n = linalg.cross(mesh.corner(t.m, f0, 1) - mesh.corner(t.m, f0, 0), mesh.corner(t.m, f0, 2) - mesh.corner(t.m, f0, 0))
		} else {
			wsum: f32
			for f in f0 ..< f1 {
				cr := linalg.cross(mesh.corner(t.m, f, 1) - mesh.corner(t.m, f, 0), mesh.corner(t.m, f, 2) - mesh.corner(t.m, f, 0))
				a := linalg.length(cr)
				centre += a * mesh.face_centre(t.m, f)
				wsum += a
				n += cr
			}
			centre = wsum > 0 ? centre / wsum : mesh.face_centre(t.m, f0)
		}
		home := spatial.closest_point(&t.ref.bvh, centre, n)
		if home.face < 0 do home = spatial.closest_point(&t.ref.bvh, centre)
		if home.face < 0 do continue
		if t.mat do for f in f0 ..< f1 do t.out.face_material[f] = ref.face_material[home.face]
		chart := t.ref.chart != nil ? t.ref.chart[home.face] : 0
		for c0 in 3 * f0 ..< 3 * f1 {
			v := t.m.indices[c0]
			// Each vertex once: its first corner in the polygon does the lookup.
			first := true
			for c in 3 * f0 ..< c0 do if t.m.indices[c] == v { first = false; break }
			if !first do continue
			p := t.m.positions[v]
			c := spatial.closest_point(&t.ref.bvh, p, n, max(f32), t.ref.chart, chart)
			if c.face < 0 do c = spatial.closest_point(&t.ref.bvh, p, {}, max(f32), t.ref.chart, chart)
			if c.face < 0 do continue
			i := 3 * c.face
			w := c.bary
			uv: [2]f32
			nrm: [3]f32
			if t.uv do uv = w[0] * ref.uvs[i] + w[1] * ref.uvs[i + 1] + w[2] * ref.uvs[i + 2]
			if t.nrm do nrm = linalg.normalize0(w[0] * ref.normals[i] + w[1] * ref.normals[i + 1] + w[2] * ref.normals[i + 2])
			for c1 in c0 ..< 3 * f1 do if t.m.indices[c1] == v {
				if t.uv do t.out.uvs[c1] = uv
				if t.nrm do t.out.normals[c1] = nrm
			}
		}
	}
}
