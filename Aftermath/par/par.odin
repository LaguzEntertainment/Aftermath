package par

// Deterministic parallel loops. Taken from TileIT's parallel.odin.

import "core:os"
import "core:sync"
import "core:thread"

MAX_CHUNKS :: 64

// Splits [0, count) into a number of contiguous chunks that depends only on
// count and min_chunk (never on the CPU or `threads`), and runs fn on each
// chunk using a pool of threads. Because the chunking is fixed, per-chunk
// seeds and per-chunk partial sums give identical results on every machine.
// Blocks until all chunks finish.
//
// `threads`: how many threads work (the caller's included); 0: one per
// core. Only the speed depends on it.
//
// fn runs on other threads with their own fresh context: anything it
// allocates for the caller must use an allocator passed in `data`, never
// context.allocator or context.temp_allocator.
parallel_for :: proc(count: int, data: rawptr, fn: proc(data: rawptr, begin, end, chunk: int), min_chunk := 256, threads := 0) {
	if count <= 0 do return
	chunks := chunk_count(count, min_chunk)
	Shared :: struct {
		data:   rawptr,
		fn:     proc(data: rawptr, begin, end, chunk: int),
		count:  int,
		chunks: int,
		next:   int,
	}
	shared := Shared{data, fn, count, chunks, 0}
	run :: proc(s: ^Shared) {
		for {
			c := sync.atomic_add(&s.next, 1)
			if c >= s.chunks do return
			s.fn(s.data, s.count * c / s.chunks, s.count * (c + 1) / s.chunks, c)
		}
	}
	workers := clamp(threads > 0 ? threads : os.get_processor_core_count(), 1, chunks)
	pool := make([]^thread.Thread, workers)
	defer delete(pool)
	for i in 1 ..< workers do pool[i] = thread.create_and_start_with_poly_data(&shared, run)
	run(&shared)
	for i in 1 ..< workers { thread.join(pool[i]); thread.destroy(pool[i]) }
}

// How many chunks parallel_for makes: size per-chunk results with it.
chunk_count :: proc(count: int, min_chunk := 256) -> int {
	return clamp(count / max(min_chunk, 1), 1, MAX_CHUNKS)
}
