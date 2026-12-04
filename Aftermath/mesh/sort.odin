package mesh

// Stable radix sort of 64-bit keys: the order that sorts `keys` ascending,
// equal keys keeping their input order. Edge and face lists are sorted this
// way (an edge (a, b) packs into a << 32 | b); with the input in face order,
// "stable" gives exactly the order a comparison sort on (key, face) would,
// at a fraction of the time on million-face meshes.

// Returns indices into `keys`, in sorted order.
radix_order :: proc(keys: []u64, allocator := context.allocator) -> []i32 {
	n := len(keys)
	order := make([]i32, n, allocator)
	for &o, i in order do o = i32(i)
	if n < 2 do return order
	tmp := make([]i32, n, context.temp_allocator)
	// Which 16-bit digits vary at all: the others need no pass.
	lo, hi := keys[0], keys[0]
	diff: u64
	for k in keys { diff |= k ~ keys[0]; lo = min(lo, k); hi = max(hi, k) }
	src, dst := order, tmp
	count := make([]int, 1 << 16, context.temp_allocator)
	for shift := u64(0); shift < 64; shift += 16 {
		if (diff >> shift) & 0xFFFF == 0 do continue
		for &c in count do c = 0
		for i in src do count[(keys[i] >> shift) & 0xFFFF] += 1
		sum := 0
		for &c in count { x := c; c = sum; sum += x }
		for i in src {
			d := (keys[i] >> shift) & 0xFFFF
			dst[count[d]] = i
			count[d] += 1
		}
		src, dst = dst, src
	}
	if raw_data(src) != raw_data(order) do copy(order, src)
	return order
}
