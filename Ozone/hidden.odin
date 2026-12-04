package ozone

// Hidden faces (faces in contact with another surface, which nobody can see)
// come from Aftermath (spatial.hidden_faces). Their borders with visible
// faces become seams, so hidden areas get charts of their own, which are then
//   - Shrink: packed at a tenth of the size in each direction (1% of the
//     texture space), or
//   - Stack: stacked onto a visible chart of the same outline (mirrored or
//     not, stack.odin), and shrunk if there is none.

Hidden_Mode :: enum i32 { Normal, Shrink, Stack }
HIDDEN_NAMES := []string{"Normal", "Shrink", "Stack"}

HIDDEN_SHRINK :: 0.1 // hidden charts: their size in each direction

// Scales every chart made only of hidden faces (and not a stacked copy)
// down to HIDDEN_SHRINK about its centre. Returns how many.
shrink_hidden_charts :: proc(m: Mesh, c: ^Uv_Charts, hidden: []bool) -> int {
	n := c.chart_count
	all_hidden := make([]bool, n, context.temp_allocator)
	for &x in all_hidden do x = true
	for f in 0 ..< len(c.face_chart) do if ch := c.face_chart[f]; ch >= 0 && !hidden[f] do all_hidden[ch] = false
	if c.stack_of != nil do for s, ch in c.stack_of do if s >= 0 do all_hidden[ch] = false
	centre := make([][2]f64, n, context.temp_allocator)
	count := make([]int, n, context.temp_allocator)
	chart_of_vertex := make([]i32, len(c.uvs), context.temp_allocator)
	for &x in chart_of_vertex do x = -1
	for f in 0 ..< len(c.face_chart) do for k in 0 ..< 3 do chart_of_vertex[c.uv_index[3 * f + k]] = c.face_chart[f]
	for v in 0 ..< len(c.uvs) do if ch := chart_of_vertex[v]; ch >= 0 {
		centre[ch] += {f64(c.uvs[v].x), f64(c.uvs[v].y)}
		count[ch] += 1
	}
	shrunk := 0
	for ch in 0 ..< n do if all_hidden[ch] && count[ch] > 0 do shrunk += 1
	for v in 0 ..< len(c.uvs) do if ch := chart_of_vertex[v]; ch >= 0 && all_hidden[ch] && count[ch] > 0 {
		cen := centre[ch] / f64(count[ch])
		q := [2]f64{f64(c.uvs[v].x), f64(c.uvs[v].y)}
		q = cen + (q - cen) * HIDDEN_SHRINK
		c.uvs[v] = {f32(q.x), f32(q.y)}
	}
	return shrunk
}
