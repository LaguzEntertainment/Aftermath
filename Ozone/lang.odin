package ozone

// The interface's languages are Aftermath's (ui/lang.odin): OzoneUV's .po
// files in lang/ are built in (themefile.odin: ui_settings), tools/potgen (at the
// repository's root) makes lang/ozoneuv.pot. This is the self-test of the part OzoneUV adds:
// translated status lines.

import "core:fmt"
import "core:slice"
import "core:unicode/utf8"
import "aftermath:ui"

lang_selftest :: proc(check: proc(failures: ^int, ok: bool, what: string, args: ..any), failures: ^int) {
	fmt.println("languages")
	po := `# test
msgid ""
msgstr ""
"Language: xx\n"
"X-OzoneUV-Name: Test\n"

msgid "Size"
msgstr "Größe"

#, fuzzy
msgid "Padding"
msgstr "Abstand"

msgid "Two\n"
"lines \"quoted\""
msgstr "Zwei\nZeilen"

msgid "%d px"
msgstr ""
`
	h := ui.po_header(po)
	check(failures, h.code == "xx" && h.name == "Test", "the header names the language (%s, %s)", h.code, h.name)
	_, n := ui.lang_load_po(po)
	look := ui.tr // not tr(...) itself: these test texts stay out of the template (tools/potgen)
	check(failures, n == 2 && look("Size") == "Größe" && look("Two\nlines \"quoted\"") =="Zwei\nZeilen", "translations read, continued and escaped strings joined (%d)", n)
	check(failures, look("Padding") == "Padding" && look("%d px") == "%d px" && look("Unknown") == "Unknown", "fuzzy, empty and unknown texts stay English")
	check(failures, slice.contains(ui.lang_runes[:], 'ö') && !slice.contains(ui.lang_runes[:], 'G'), "the letters beyond ASCII are collected for the font")
	lines := ui.wrap_text("这是一个没有空格的很长的句子这是一个没有空格的很长的句子", 100, 16, proc(t: string, s: f32) -> f32 { return f32(utf8.rune_count_in_string(t)) * s })
	check(failures, len(lines) > 1, "text without spaces wraps between letters (%d lines)", len(lines))
	// A translation that picks its arguments by number and leaves the English plural "s" out.
	ui.lang_clear()
	_, _ = ui.lang_load_po("msgid \"Turned %d chart%s\"\nmsgstr \"Käännetty: %[0]d\"\n")
	app: App
	set_status(&app, "Turned %d chart%s", 3, "s")
	check(failures, app.status == "Käännetty: 3", "a translated status may leave out an argument (the plural s): %q", app.status)
	delete(app.status)
	ui.lang_clear()
	check(failures, look("Size") == "Size", "English again")
}
