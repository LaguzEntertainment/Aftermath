#+build !windows
package gpu

// No GPU path outside Windows (gpu_windows.odin uses Direct3D 11): the CPU does it all, with the same result.

RASTER_MIN :: 2048

status :: proc() -> (used: bool, what: string) { return false, "only on Windows (Direct3D 11)" }
raster_calls :: proc() -> int { return 0 }
device_raster :: proc(verts: [][2]i32, tris: [][3]i32, w, h: i32, bits: []u64, words: i32) -> bool { return false }
wait_ns, work_ns: i64
off_for_test: bool
disabled: string
