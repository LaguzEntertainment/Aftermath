package solve

import "core:math"
import "core:testing"

// A shifted 2D grid Laplacian (w x h unknowns): symmetric positive definite.
@(private = "file")
grid_triplets :: proc(w, h: int, shift: f64) -> [dynamic]Triplet {
	t := make([dynamic]Triplet, context.temp_allocator)
	id :: proc(x, y, w: int) -> i32 { return i32(y * w + x) }
	for y in 0 ..< h do for x in 0 ..< w {
		i := id(x, y, w)
		append(&t, Triplet{i, i, shift})
		if x + 1 < w { j := id(x + 1, y, w); append(&t, Triplet{i, i, 1}, Triplet{j, j, 1}, Triplet{i, j, -1}) }
		if y + 1 < h { j := id(x, y + 1, w); append(&t, Triplet{i, i, 1}, Triplet{j, j, 1}, Triplet{i, j, -1}) }
	}
	return t
}

@(private = "file")
residual :: proc(a: Sym_Matrix, x, b: []f64) -> f64 {
	y := make([]f64, len(x), context.temp_allocator)
	sym_mul(a, x, y)
	num, den: f64
	for i in 0 ..< len(x) { d := y[i] - b[i]; num += d * d; den += b[i] * b[i] }
	return math.sqrt(num / max(den, 1e-300))
}

@(private = "file")
solve_grid :: proc(w, h: int, threads := 0) -> (x: []f64, rel: f64, threaded: bool) {
	trip := grid_triplets(w, h, 1e-3)
	sa := sparse_assemble(w * h, trip[:])
	defer sparse_assembly_destroy(&sa)
	ch := cholesky_analyze(sa.matrix_)
	defer cholesky_destroy(&ch)
	ch.threads = threads
	cholesky_factor(&ch, sa.matrix_)
	threaded = ch.sn != nil && len(ch.sn.lx) >= 2_000_000 // the threaded solve's threshold (supernodal_solve)
	b := make([]f64, w * h, context.temp_allocator)
	for i in 0 ..< len(b) do b[i] = math.sin(f64(i) * 0.37)
	x = make([]f64, w * h, context.temp_allocator)
	cholesky_solve(&ch, b, x)
	return x, residual(sa.matrix_, x, b), threaded
}

@(test)
test_small_system :: proc(t: ^testing.T) {
	_, rel, _ := solve_grid(30, 20)
	testing.expectf(t, rel < 1e-10, "relative residual %v", rel)
}

// Big enough for the supernodal path with threads in factor and solve;
// 1 and 8 threads must give the same bits.
@(test)
test_supernodal_same_bits :: proc(t: ^testing.T) {
	x1, rel1, _ := solve_grid(320, 320, threads = 1)
	x8, rel8, threaded := solve_grid(320, 320, threads = 8)
	testing.expect(t, threaded, "the test system is too small to reach the threaded code")
	testing.expectf(t, rel1 < 1e-9 && rel8 < 1e-9, "relative residuals %v %v", rel1, rel8)
	same := true
	for i in 0 ..< len(x1) do if transmute(u64)x1[i] != transmute(u64)x8[i] { same = false; break }
	testing.expect(t, same, "1 thread and 8 threads differ")
}

@(test)
test_pcg :: proc(t: ^testing.T) {
	trip := grid_triplets(40, 40, 1e-2)
	sa := sparse_assemble(1600, trip[:])
	defer sparse_assembly_destroy(&sa)
	b := make([]f64, 1600, context.temp_allocator)
	for i in 0 ..< len(b) do b[i] = f64(i % 7) - 3
	x := make([]f64, 1600, context.temp_allocator)
	_, res := pcg_solve(sa.matrix_, b, x)
	testing.expectf(t, residual(sa.matrix_, x, b) < 1e-8, "pcg residual %v", res)
}
