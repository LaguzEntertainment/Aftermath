package par

import "core:testing"

@(private = "file")
Sum_Job :: struct {
	values: []f64,
	partial: []f64, // per chunk
}

@(private = "file")
sum_chunk :: proc(data: rawptr, begin, end, chunk: int) {
	j := (^Sum_Job)(data)
	s: f64
	for i in begin ..< end do s += j.values[i]
	j.partial[chunk] = s
}

@(private = "file")
parallel_sum :: proc(values: []f64, threads: int) -> f64 {
	j := Sum_Job{values, make([]f64, chunk_count(len(values)), context.temp_allocator)}
	parallel_for(len(values), &j, sum_chunk, threads = threads)
	total: f64
	for p in j.partial do total += p // fixed order: chunk 0, 1, 2...
	return total
}

// A floating-point sum whose bits depend on the summation order: the fixed
// chunks must make it the same for any thread count.
@(test)
test_same_bits_any_threads :: proc(t: ^testing.T) {
	values := make([]f64, 100_000, context.temp_allocator)
	for &v, i in values do v = 1 / f64(i + 1) * (i % 3 == 0 ? -1 : 1)
	s1 := parallel_sum(values, 1)
	for n in ([]int{2, 3, 8, 0}) {
		s := parallel_sum(values, n)
		testing.expectf(t, transmute(u64)s == transmute(u64)s1, "%d threads: %v, 1 thread: %v", n, s, s1)
	}
}

@(test)
test_every_index_once :: proc(t: ^testing.T) {
	Mark :: struct { hits: []int }
	m := Mark{make([]int, 10_007, context.temp_allocator)}
	parallel_for(len(m.hits), &m, proc(data: rawptr, begin, end, chunk: int) {
		mm := (^Mark)(data)
		for i in begin ..< end do mm.hits[i] += 1
	}, min_chunk = 100, threads = 4)
	ok := true
	for h in m.hits do if h != 1 do ok = false
	testing.expect(t, ok, "an index was skipped or done twice")
}
