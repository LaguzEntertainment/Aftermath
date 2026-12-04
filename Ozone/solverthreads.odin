package ozone

// The solver's thread count. Pieces are cut and flattened several at a time
// (cut.odin); each factorization uses the cores the others leave idle, so a
// big piece factored alone gets them all. Only the speed depends on it, never
// the result (Aftermath's solve tests compare 1 against 8 threads).
// Set as ch.threads before every solve.cholesky_factor.

import "core:os"
import "core:strconv"
import "core:sync"

// Pieces being cut and flattened right now.
solver_busy: int

@(private = "file")
solver_threads_override := -2 // OZONE_SOLVER_THREADS (for tests); -2 not read yet, -1 not set

solver_threads :: proc() -> int {
	if sync.atomic_load(&solver_threads_override) == -2 {
		v := -1
		if s := os.get_env("OZONE_SOLVER_THREADS", context.temp_allocator); s != "" {
			if x, ok := strconv.parse_int(s); ok do v = clamp(x, 1, 64)
		}
		sync.atomic_store(&solver_threads_override, v)
	}
	if o := sync.atomic_load(&solver_threads_override); o > 0 do return o
	cores := clamp(os.get_processor_core_count(), 1, 32)
	busy := sync.atomic_load(&solver_busy)
	return clamp(cores - busy + 1, 1, cores)
}

// For tests: the solver's thread count (0: automatic).
solver_set_threads :: proc(n: int) {
	sync.atomic_store(&solver_threads_override, n > 0 ? n : -1)
}
