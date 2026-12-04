package uv

// The types the UV steps share: flattened charts before packing, the packed
// atlas, and the packing options. Programs embed them (`using`) in their own
// types and add what only they need.

// Flattened charts in model units (each chart keeps its 3D area), not yet
// placed: charts may overlap each other.
Charts :: struct {
	uvs:           [dynamic][2]f32, // per chart vertex
	src:           [dynamic]u32,    // chart vertex -> mesh vertex
	uv_index:      []u32,           // per mesh corner -> chart vertex
	face_chart:    []i32,           // per triangle
	chart_count:   int,
	stack_of:      []i32, // per chart: the chart it is a stacked copy of (-1: none); nil = no stacking
	stack_overlap: bool,  // stacked copies exactly on their original (else moved a tile over, for baking)
	straight:      []bool, // per triangle: its chart was straightened into a strip; packed horizontal; may be nil
}

charts_destroy :: proc(c: ^Charts) {
	delete(c.uvs); delete(c.src); delete(c.uv_index); delete(c.face_chart)
	delete(c.stack_of); delete(c.straight)
	c^ = {}
}

// A copy that owns its own arrays.
charts_clone :: proc(c: Charts) -> (o: Charts) {
	o.uvs = make([dynamic][2]f32, len(c.uvs)); copy(o.uvs[:], c.uvs[:])
	o.src = make([dynamic]u32, len(c.src)); copy(o.src[:], c.src[:])
	o.uv_index = make([]u32, len(c.uv_index)); copy(o.uv_index, c.uv_index)
	o.face_chart = make([]i32, len(c.face_chart)); copy(o.face_chart, c.face_chart)
	o.chart_count = c.chart_count
	o.stack_overlap = c.stack_overlap
	if c.stack_of != nil { o.stack_of = make([]i32, len(c.stack_of)); copy(o.stack_of, c.stack_of) }
	if c.straight != nil { o.straight = make([]bool, len(c.straight)); copy(o.straight, c.straight) }
	return
}

// Charts placed in the texture: what packing produces.
Atlas :: struct {
	uvs:           [][2]f32, // per atlas vertex, 0..1 per tile, v up (OBJ/Blender convention)
	uv_index:      []u32,    // per corner: which atlas vertex
	xref:          []u32,    // per atlas vertex: which mesh vertex it came from
	face_chart:    []i32,    // per triangle
	chart_count:   int,
	utilization:   f32, // fraction of the square covered by charts
	uv_area:       f32, // total area of all triangles in UV space (1 = the square)
	texel_density: f32, // texels per model unit at the packing size
	tiles:         int, // texture squares used (UDIM tiles, or one square per material); 1 normally
	tiles_u, tiles_v: int, // UDIM tile columns and rows used
	kept_charts:   int, // charts that kept their place from the last layout (stable repack)
	stacked:       int, // charts stacked onto an identical original
	shrunk:        int, // fixed density: charts larger than a tile, scaled down to fit one
	fits_size:     int, // fixed density, one tile: the smallest power-of-two size the charts span (0: not measured)
	density_lowered: f32, // one_square: the fixed density asked for, which didn't fit (texel_density is the one used); 0: not lowered
	face_stacked:  []bool, // per triangle: part of a stacked copy (nil: nothing stacked)
	// Measured (measure): distortion and seams.
	face_heat:     []f32,    // per triangle: + stretched, - compressed (log2, 0 = ideal)
	seams:         [][2]u32, // mesh vertex pairs where the surface was cut
	seam_length:   f32, // in model units
	surface_area:  f32,
	stretch_l2:    f32, // area-weighted L2 stretch, 1.0 = no distortion
	stretch_max:   f32, // worst triangle (how much the texture is stretched on it)
	distorted:     f32, // fraction of the surface more than 10% off (stretched or squashed)
}

atlas_destroy :: proc(a: ^Atlas) {
	atlas_clear(a)
	a^ = {}
}

// Frees the arrays and clears the measurements; the counts stay.
atlas_clear :: proc(a: ^Atlas) {
	delete(a.uvs); delete(a.uv_index); delete(a.xref)
	delete(a.face_chart); delete(a.face_heat); delete(a.seams); delete(a.face_stacked)
	a.uvs, a.uv_index, a.xref, a.face_chart, a.face_heat, a.seams, a.face_stacked = nil, nil, nil, nil, nil, nil, nil
	a.stretch_l2, a.stretch_max, a.distorted, a.seam_length = 0, 0, 0, 0
}

// Materials whose texel weight can be set (Pack_Options.material_weight).
MAX_MATERIAL_WEIGHTS :: 32

// Which way is up in the model.
Up_Axis :: enum i32 { Y, Z }
up_vector :: proc(u: Up_Axis) -> [3]f32 { return u == .Z ? {0, 0, 1} : {0, 1, 0} }

// Who packs the charts.
Packer :: enum i32 {
	Own,    // Aftermath's packer
	Xatlas, // xatlas's, in UV-mesh mode (charts taken as given)
}

// Each material on its own (one texture per material).
Material_Squares :: enum i32 {
	Off,     // all charts share the squares
	Overlap, // each material fills its own 0-1 square (they overlap in UV; separate textures)
	Udim,    // each material in its own UDIM tile(s), side by side (1001, 1002, ...)
}

// Where stacked copies go when they are offset.
Stack_Tile :: enum i32 {
	Right, // U + 1 (past the last tile column used)
	Up,    // V + 1 (above the last tile row used)
}

Pack_Options :: struct {
	resolution: int,  // atlas size in texels (square)
	padding:    int,  // texels between charts
	rotate:     bool, // charts may be rotated
	upright:    bool, // turn charts so the model's up points up in the UV map
	up:         Up_Axis,
	packer:     Packer,
	density:    f32, // texels per model unit at `resolution`; 0 = the largest that fits one square
	material_weight:  [MAX_MATERIAL_WEIGHTS]f32, // per material: texel area factor (0 = 1, normal)
	material_squares: Material_Squares,
	one_square: bool,       // with a fixed density: everything in the 0-1 square; charts that don't fit get the largest density that fits
	stack_tile: Stack_Tile, // where offset stacked copies go
}
