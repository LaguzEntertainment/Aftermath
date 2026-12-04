package graph

import "core:testing"

// A chain source - 1 - 2 - sink with one weak link: the cut must fall there.
@(test)
test_min_cut_chain :: proc(t: ^testing.T) {
	links := []Cut_Link{{0, 1, 5, 5}, {1, 2, 1, 1}, {2, 3, 5, 5}}
	side := min_cut(4, 0, 3, links)
	defer delete(side)
	testing.expect(t, side[0] && side[1] && !side[2] && !side[3], "the cut is not at the weak link")
}
