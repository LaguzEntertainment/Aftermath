#+build !windows
package platform

// Open / Save As dialogs outside Windows, through a helper program: zenity or
// kdialog on Linux (whichever is installed), osascript on macOS. Without one,
// the dialogs report why (dialog_unavailable) and files can still be dropped
// into the window or given on the command line. Filters come in the Windows
// form (see dialogs_windows.odin) and are turned into the helpers' own.

import "core:os"
import "core:path/filepath"
import "core:strings"

// The entries of a Windows-style filter: name, then patterns separated by
// spaces ("*.png *.jpg"); entries for all files ("*.*") are left out.
@(private = "file")
filter_entries :: proc(filter: string) -> (names, patterns: [dynamic]string) {
	names = make([dynamic]string, context.temp_allocator)
	patterns = make([dynamic]string, context.temp_allocator)
	parts := strings.split(strings.trim_right(filter, "\x00"), "\x00", context.temp_allocator)
	for i := 0; i + 1 < len(parts); i += 2 {
		if parts[i + 1] == "*.*" do continue
		p, _ := strings.replace_all(parts[i + 1], ";", " ", context.temp_allocator)
		append(&names, parts[i])
		append(&patterns, p)
	}
	return
}

// kdialog's filter: "patterns|name" lines.
@(private = "file")
kdialog_filter :: proc(filter: string, all_files: bool) -> string {
	names, patterns := filter_entries(filter)
	b := strings.builder_make(context.temp_allocator)
	for n, i in names {
		if i > 0 do strings.write_byte(&b, '\n')
		strings.write_string(&b, patterns[i])
		strings.write_byte(&b, '|')
		strings.write_string(&b, n)
	}
	if all_files do strings.write_string(&b, len(names) > 0 ? "\n*|All files" : "*|All files")
	return strings.to_string(b)
}

@(private = "file")
dialog_tool_state: enum { Unknown, Zenity, Kdialog, Osascript, None }

@(private = "file")
on_path :: proc(name: string) -> bool {
	for dir in strings.split(os.get_env("PATH", context.temp_allocator), ":", context.temp_allocator) {
		if dir == "" do continue
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		if os.exists(p) do return true
	}
	return false
}

@(private = "file")
dialog_tool :: proc() -> type_of(dialog_tool_state) {
	if dialog_tool_state == .Unknown {
		when ODIN_OS == .Darwin {
			dialog_tool_state = on_path("osascript") ? .Osascript : .None
		} else {
			dialog_tool_state = on_path("zenity") ? .Zenity : on_path("kdialog") ? .Kdialog : .None
		}
	}
	return dialog_tool_state
}

// Why the file dialogs can't open ("" if they can).
dialog_unavailable :: proc() -> string {
	if dialog_tool() != .None do return ""
	when ODIN_OS == .Darwin {
		return "No file dialog (osascript not found): drop files into the window instead"
	} else {
		return "No file dialog (install zenity or kdialog): drop files into the window instead"
	}
}

// Runs a dialog program; its trimmed standard output, or false if it was
// cancelled or failed.
@(private = "file")
run_dialog :: proc(args: []string) -> (out: string, ok: bool) {
	state, stdout, _, err := os.process_exec({command = args}, context.temp_allocator)
	if err != nil || !state.exited || state.exit_code != 0 do return "", false
	out = strings.trim_right(string(stdout), "\r\n")
	return out, out != ""
}

// A string inside AppleScript double quotes.
@(private = "file")
applescript_quote :: proc(s: string) -> string {
	r, _ := strings.replace_all(s, `\`, `\\`, context.temp_allocator)
	r, _ = strings.replace_all(r, `"`, `\"`, context.temp_allocator)
	return strings.concatenate({`"`, r, `"`}, context.temp_allocator)
}

// Lets the user pick one or more files. Returned paths are allocated.
open_files_dialog :: proc(owner: rawptr, filter: string, title := "Open") -> (paths: [dynamic]string, ok: bool) {
	out: string
	switch dialog_tool() {
	case .Zenity:
		args := make([dynamic]string, context.temp_allocator)
		append(&args, "zenity", "--file-selection", "--multiple", "--separator=\n", strings.concatenate({"--title=", title}, context.temp_allocator))
		names, patterns := filter_entries(filter)
		for n, i in names do append(&args, strings.concatenate({"--file-filter=", n, " | ", patterns[i]}, context.temp_allocator))
		append(&args, "--file-filter=All files | *")
		out, ok = run_dialog(args[:])
	case .Kdialog:
		out, ok = run_dialog({"kdialog", "--title", title, "--getopenfilename", ".", kdialog_filter(filter, true), "--multiple", "--separate-output"})
	case .Osascript:
		script := strings.concatenate({
			"set fs to choose file with prompt ", applescript_quote(title), " with multiple selections allowed\n",
			"set out to \"\"\n",
			"repeat with f in fs\n",
			"set out to out & POSIX path of f & linefeed\n",
			"end repeat\n",
			"return out",
		}, context.temp_allocator)
		out, ok = run_dialog({"osascript", "-e", script})
	case .Unknown, .None:
		return
	}
	if !ok do return
	rest := out
	for line in strings.split_lines_iterator(&rest) {
		if line != "" do append(&paths, strings.clone(line))
	}
	return paths, len(paths) > 0
}

// Asks where to save; `suggested` is the initial file name/path. Allocated.
save_file_dialog :: proc(owner: rawptr, suggested: string, filter: string, defext: string, title := "Save") -> (path: string, ok: bool) {
	out: string
	switch dialog_tool() {
	case .Zenity:
		out, ok = run_dialog({"zenity", "--file-selection", "--save", strings.concatenate({"--title=", title}, context.temp_allocator),
			strings.concatenate({"--filename=", suggested}, context.temp_allocator)})
	case .Kdialog:
		out, ok = run_dialog({"kdialog", "--title", title, "--getsavefilename", suggested, kdialog_filter(filter, false)})
	case .Osascript:
		dir := filepath.dir(suggested)
		script := strings.concatenate({
			"POSIX path of (choose file name with prompt ", applescript_quote(title),
			" default name ", applescript_quote(filepath.base(suggested)),
			os.is_dir(dir) ? strings.concatenate({" default location (POSIX file ", applescript_quote(dir), " as alias)"}, context.temp_allocator) : "",
			")",
		}, context.temp_allocator)
		out, ok = run_dialog({"osascript", "-e", script})
	case .Unknown, .None:
		return
	}
	if !ok do return
	if filepath.ext(out) == "" do return strings.concatenate({out, ".", defext}), true
	return strings.clone(out), true
}

// Lets the user pick one file of the given extensions (no dots). Allocated.
pick_file_dialog :: proc(owner: rawptr, kind: string, exts: []string, title: string) -> (path: string, ok: bool) {
	patterns := strings.builder_make(context.temp_allocator)
	for e, i in exts {
		if i > 0 do strings.write_byte(&patterns, ' ')
		strings.write_string(&patterns, "*.")
		strings.write_string(&patterns, e)
	}
	out: string
	switch dialog_tool() {
	case .Zenity:
		out, ok = run_dialog({"zenity", "--file-selection", strings.concatenate({"--title=", title}, context.temp_allocator),
			strings.concatenate({"--file-filter=", kind, " | ", strings.to_string(patterns)}, context.temp_allocator), "--file-filter=All files | *"})
	case .Kdialog:
		out, ok = run_dialog({"kdialog", "--title", title, "--getopenfilename", ".", strings.concatenate({strings.to_string(patterns), "|", kind}, context.temp_allocator)})
	case .Osascript:
		out, ok = run_dialog({"osascript", "-e", strings.concatenate({"return POSIX path of (choose file with prompt ", applescript_quote(title), ")"}, context.temp_allocator)})
	case .Unknown, .None:
		return
	}
	if !ok do return
	p := strings.trim_space(out)
	if p == "" do return "", false
	return strings.clone(p), true
}
