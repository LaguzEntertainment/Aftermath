package platform

import "core:os"
import "core:path/filepath"

// The folder the program lives in (not the folder it was started from; any
// letters in the path). Taken from OzoneUV.
exe_dir :: proc(allocator := context.temp_allocator) -> string {
	if d, err := os.get_executable_directory(allocator); err == nil && d != "" do return d
	a := utf8_args()
	return filepath.dir(len(a) > 0 ? a[0] : os.args[0])
}
