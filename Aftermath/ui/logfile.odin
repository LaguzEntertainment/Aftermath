package ui

// The GUI's log file: <settings folder>/<app_name>.log (settings_dir),
// rewritten each time the GUI starts. raylib's messages (the graphics
// driver, fonts, textures, warnings and errors) go there instead of the
// console: on Windows the release GUI has no console window, and elsewhere a
// GUI started from a desktop has none either. Call log_start before
// rl.InitWindow; the command line keeps printing to the console.

import "base:runtime"
import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import rl "vendor:raylib"

// vsnprintf for raylib's messages (a format and a va_list). Not core:c/libc:
// on Windows that links the static C runtime, which clashes with the DLL
// runtime that raylib and Aftermath's C libraries are built with.
when ODIN_OS == .Windows {
	foreign import crt {"system:ucrt.lib", "system:legacy_stdio_definitions.lib"}
} else when ODIN_OS == .Darwin {
	foreign import crt "system:System"
} else {
	foreign import crt "system:c"
}

@(private = "file", default_calling_convention = "c")
foreign crt {
	vsnprintf :: proc(buf: [^]u8, n: c.size_t, format: cstring, args: ^c.va_list) -> c.int ---
}

@(private = "file") log_file: ^os.File

// Where the log goes ("" until log_start found a place for it).
log_path: string

log_start :: proc() {
	if log_file != nil do return
	dir := settings_dir()
	if dir == "" do return
	_ = os.make_directory_all(dir)
	path, _ := filepath.join({dir, strings.concatenate({app_name, ".log"}, context.temp_allocator)}, context.allocator)
	f, err := os.create(path)
	if err != nil {
		delete(path)
		return
	}
	log_file, log_path = f, path
	rl.SetTraceLogLevel(.INFO)
	rl.SetTraceLogCallback(log_trace)
}

@(private = "file")
log_trace :: proc "c" (level: rl.TraceLogLevel, text: cstring, args: ^c.va_list) {
	if log_file == nil do return
	context = runtime.default_context()
	prefix: string
	#partial switch level {
	case .TRACE, .DEBUG: prefix = "DEBUG: "
	case .INFO:          prefix = "INFO: "
	case .WARNING:       prefix = "WARNING: "
	case .ERROR:         prefix = "ERROR: "
	case .FATAL:         prefix = "FATAL: "
	}
	buf: [2048]u8
	n := int(vsnprintf(&buf[0], len(buf) - 1, text, args))
	n = clamp(n, 0, len(buf) - 2)
	buf[n] = '\n'
	os.write_string(log_file, prefix)
	os.write(log_file, buf[:n + 1])
}
