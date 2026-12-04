package ui

// Mirroring: for a right-to-left language the window is laid out from the
// right (panes in reverse order, the panel's labels on the right, menus and
// status lines from the right). Layout > Mirror layout chooses: automatic
// (by the language), or on / off for anyone.
//
// Taken from OzoneUV's panes.odin and gui.odin (2026-12-04).

import rl "vendor:raylib"

Mirror_Mode :: enum u8 { Auto, Off, On }
mirror_mode: Mirror_Mode
MIRROR_LABELS := [Mirror_Mode]string{.Auto = "Mirror layout: automatic (by language)", .Off = "Left to right", .On = "Right to left (mirrored)"}
MIRROR_TIPS := [Mirror_Mode]string{
	.Auto = "Lay the window out from the right for a right-to-left language (Arabic, Hebrew), from the left otherwise.",
	.Off = "Always lay the window out from the left.",
	.On = "Always lay the window out from the right, mirrored.",
}

// Called once per frame: whether the layout is mirrored now (ui_rtl).
ui_mirror_update :: proc() {
	switch mirror_mode {
	case .Auto: ui_rtl = lang_rtl
	case .Off: ui_rtl = false
	case .On: ui_rtl = true
	}
}

// A rectangle of the window, reflected when the layout is mirrored.
window_mirror :: proc(r: rl.Rectangle) -> rl.Rectangle {
	if !ui_rtl do return r
	return {f32(rl.GetScreenWidth()) - r.x - r.width, r.y, r.width, r.height}
}
