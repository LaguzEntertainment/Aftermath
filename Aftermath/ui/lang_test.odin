package ui

import "core:slice"
import "core:testing"

// Taken from OzoneUV's lang selftest: .po headers, translations, fuzzy and
// empty entries, escaped and continued strings, the letters collected for
// the font.
@(test)
test_po_translations :: proc(t: ^testing.T) {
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
	h := po_header(po)
	testing.expectf(t, h.code == "xx" && h.name == "Test", "the header names the language (%s, %s)", h.code, h.name)
	_, n := lang_load_po(po)
	look := tr
	testing.expectf(t, n == 2 && look("Size") == "Größe" && look("Two\nlines \"quoted\"") == "Zwei\nZeilen", "translations read, continued and escaped strings joined (%d)", n)
	testing.expect(t, look("Padding") == "Padding" && look("%d px") == "%d px" && look("Unknown") == "Unknown", "fuzzy, empty and unknown texts stay English")
	testing.expect(t, slice.contains(lang_runes[:], 'ö') && !slice.contains(lang_runes[:], 'G'), "the letters beyond ASCII are collected for the font")
	lang_clear()
	testing.expect(t, look("Size") == "Size", "English again")
	// The package keeps these between languages; the test frees them.
	delete(lang_arena); lang_arena = nil
	delete(lang_runes); lang_runes = nil
}
