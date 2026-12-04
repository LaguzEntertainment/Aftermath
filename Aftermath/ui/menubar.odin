package ui

// The menu bar at the top of the window. A tool describes its menus (File,
// Theme, Language, Layout...) each frame; theme_menu_items,
// language_menu_items and mirror_menu_items add the shared ones. A click on
// a title opens its menu; while one is open, moving over another title opens
// that one. A click on an item picks it, a click elsewhere or Esc closes the
// menu. While the mouse is over the bar or an open menu, the panel and the
// views below don't see it (ui_mouse_blocked), and while a menu is open the
// tool's keyboard shortcuts should wait. An item's tooltip shows after the
// mouse rests on it.
//
// menu_frame runs at the start of a frame (input) and returns the item
// picked; the tool runs its own actions and passes the shared ones (action
// < 0) to menu_shared_action. menu_draw runs near the frame's end, over
// everything but the tooltips.
//
// Taken from OzoneUV's menubar.odin (2026-12-04), which now uses it.

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "aftermath:platform"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

Menu_Item :: struct {
	label, shortcut: string, // English (translated when drawn)
	tip:             string, // English: shown when the mouse rests on the item
	action:          int, // the tool's own (>= 0) or a shared one (Menu_Shared, < 0)
	arg:             int,
	enabled, checked, radio: bool,
	check:           bool, // an on / off item (a tick when checked)
	separator:       bool, // a line, not an item
	raw:             bool, // the label is a name of its own (a language, a file), not translated
}

Menu :: struct {
	title:  string, // English
	items:  []Menu_Item,
	opened: proc(), // called when the menu is opened by a click (to look for files added meanwhile)
}

// The shared items' actions (menu_shared_action runs them).
Menu_Shared :: enum int {
	Theme        = -1, // arg: the Theme_Choice
	Theme_File   = -2, // arg: an index of theme_files, -1: theme.ini, -2: theme_path
	Theme_Load   = -3,
	Theme_Folder = -4,
	Language     = -5, // arg: 0 English, else an index of langs + 1
	Add_Language = -6,
	Mirror       = -7, // arg: the Mirror_Mode
}

@(private = "file") menu_open := -1 // the menu shown, -1: none
@(private = "file") menu_holds_mouse: bool // a click the menu took: the mouse stays its until the button is released

// The bar's height.
menu_bar_h :: proc() -> f32 { return math.round(FONT_SIZE + 12) }

// Autotests: show menu i open (-1: none).
menu_show :: proc(i: int) { menu_open = i }

// Appends the Theme menu's shared items: Dark, Light, theme.ini if there is
// one, the theme files of the themes folders (and one loaded from
// elsewhere) by name, Load theme file..., Open themes folder.
theme_menu_items :: proc(out: ^[dynamic]Menu_Item) {
	T :: Menu_Shared.Theme
	append(out,
		Menu_Item{label = "Dark", tip = "The built-in dark theme.", action = int(T), arg = int(Theme_Choice.Dark), enabled = true, radio = true, checked = theme_choice == .Dark},
		Menu_Item{label = "Light", tip = "The built-in light theme.", action = int(T), arg = int(Theme_Choice.Light), enabled = true, radio = true, checked = theme_choice == .Light})
	file_on := theme_choice == .File
	F :: int(Menu_Shared.Theme_File)
	FILE_TIP :: "A theme file: colours and sizes over the dark or light theme."
	if theme_ini_path() != "" do append(out, Menu_Item{label = "File (theme.ini)", tip = FILE_TIP, action = F, arg = -1, enabled = true, radio = true, checked = file_on && theme_path == ""})
	listed := false
	for f, i in theme_files {
		append(out, Menu_Item{label = filepath.stem(f), tip = FILE_TIP, action = F, arg = i, enabled = true, radio = true, checked = file_on && theme_path == f, raw = true})
		if f == theme_path do listed = true
	}
	if theme_path != "" && !listed && os.exists(theme_path) do append(out, Menu_Item{label = filepath.stem(theme_path), tip = FILE_TIP, action = F, arg = -2, enabled = true, radio = true, checked = file_on, raw = true})
	append(out,
		Menu_Item{separator = true},
		Menu_Item{label = "Load theme file...", tip = "Use a theme file from anywhere (.ini).", action = int(Menu_Shared.Theme_Load), enabled = true},
		Menu_Item{label = "Open themes folder", tip = "Opens the folder for your theme files, with an example to copy. Each .ini there shows in this menu.", action = int(Menu_Shared.Theme_Folder), enabled = true})
}

// Appends the Language menu's items: English, the languages found (each
// by its own name), Add a language....
language_menu_items :: proc(out: ^[dynamic]Menu_Item) {
	L :: int(Menu_Shared.Language)
	append(out, Menu_Item{label = "English", action = L, arg = 0, enabled = true, radio = true, checked = lang_code == "", raw = true})
	for l, i in langs do append(out, Menu_Item{label = l.name, action = L, arg = i + 1, enabled = true, radio = true, checked = lang_code == l.code, raw = true})
	append(out, Menu_Item{separator = true}, Menu_Item{label = "Add a language...", tip = "Makes a new language file from the template and opens its folder.", action = int(Menu_Shared.Add_Language), enabled = true})
}

// Appends the three Mirror layout choices.
mirror_menu_items :: proc(out: ^[dynamic]Menu_Item) {
	for mm in Mirror_Mode do append(out, Menu_Item{label = MIRROR_LABELS[mm], tip = MIRROR_TIPS[mm], action = int(Menu_Shared.Mirror), arg = int(mm), enabled = true, radio = true, checked = mirror_mode == mm})
}

// What a shared item did: the tool reacts (a theme change may need its
// textures remade) and shows the status (an English format with one
// argument, to translate as the tool's other status lines).
Shared_Event :: enum { None, Theme, Language, Mirror }
Shared_Result :: struct {
	event:         Shared_Event,
	status, arg:   string, // status: "" when there is nothing to say
}

// A Shared_Result (its status is picked up for the translation template:
// tools/potgen).
shared_status :: proc(event: Shared_Event, status, arg: string) -> Shared_Result { return {event, status, arg} }

// Runs a shared item (action < 0).
menu_shared_action :: proc(it: Menu_Item) -> (r: Shared_Result) {
	switch Menu_Shared(it.action) {
	case .Theme:
		if Theme_Choice(it.arg) != theme_choice do r = theme_switch(Theme_Choice(it.arg))
	case .Theme_File:
		path := ""
		if it.arg >= 0 do path = theme_files[it.arg]
		else if it.arg == -2 do path = theme_path
		r = theme_use_file(path)
	case .Theme_Load:
		if path, ok := platform.pick_file_dialog(rl.GetWindowHandle(), "Theme files", {"ini"}, "Load a theme file (.ini; docs/gui.md lists the keys)"); ok {
			r = theme_use_file(path)
			delete(path)
		} else if why := platform.dialog_unavailable(); why != "" do r = shared_status(.None, "%s", why)
	case .Theme_Folder:
		if dir := theme_open_folder(); dir != "" do r = shared_status(.None, "Themes folder: %s. Each .ini there shows in the Theme menu; my_theme.ini is the Dark theme with every key, to copy and change.", dir)
		else do r = shared_status(.None, "Couldn't make the themes folder in the settings folder.", "")
	case .Language:
		code := it.arg == 0 ? "" : langs[it.arg - 1].code
		if code != lang_code do r = lang_switch(code)
	case .Add_Language:
		if path := lang_add_starter(); path != "" do r = shared_status(.None, "A new language: %s is opened. Rename it to <code>.po (pt_BR.po...), fill in its name and translations; it then shows in this menu. docs/translating.md has the details.", path)
		else do r = shared_status(.None, "Couldn't make a language file in the settings folder.", "")
	case .Mirror:
		mirror_mode = Mirror_Mode(it.arg)
		ui_mirror_update()
		r.event = .Mirror
	}
	return
}

// Switches the theme (the Theme menu).
theme_switch :: proc(choice: Theme_Choice) -> Shared_Result {
	rlgl.DrawRenderBatchActive() // text drawn so far still uses the old font
	problems := theme_choose(choice)
	switch {
	case problems != "": return shared_status(.Theme, "Theme: %s", problems)
	case choice == .File: return shared_status(.Theme, "Theme: %s", filepath.base(theme_file_path()))
	}
	return shared_status(.Theme, "Theme: %s", tr(THEME_NAMES[choice]))
}

// Uses a theme file ("" = theme.ini), reloaded also when already in use.
theme_use_file :: proc(path: string) -> Shared_Result {
	p := strings.clone(path) // path may be theme_path itself
	delete(theme_path)
	theme_path = p
	return theme_switch(.File)
}

// Switches the interface language: "" = English, else a code of `langs`.
lang_switch :: proc(code: string) -> Shared_Result {
	rlgl.DrawRenderBatchActive() // text drawn so far still uses the old font
	problem := lang_set(code)
	theme_apply() // the font, with the language's letters
	if problem != "" do return shared_status(.Language, "Language: %s", problem)
	return shared_status(.Language, "Language: %s", lang_name())
}

@(private = "file")
item_label :: proc(it: Menu_Item) -> string { return it.raw ? it.label : tr(it.label) }

@(private = "file")
title_rects :: proc(ms: []Menu) -> []rl.Rectangle {
	out := make([]rl.Rectangle, len(ms), context.temp_allocator)
	x: f32 = 6
	for m, i in ms {
		w := text_width(tr(m.title)) + 20
		out[i] = window_mirror({x, 0, w, menu_bar_h()}) // from the right in a right-to-left language
		x += w
	}
	return out
}

SEPARATOR_H :: 9

// The open menu's box and each item's line in it.
@(private = "file")
dropdown :: proc(ms: []Menu, titles: []rl.Rectangle, i: int) -> (box: rl.Rectangle, rows: []rl.Rectangle) {
	w: f32 = 200
	for it in ms[i].items do if !it.separator do w = max(w, 34 + text_width(item_label(it)) + (it.shortcut != "" ? 30 + text_width(it.shortcut) : 0) + 16)
	rows = make([]rl.Rectangle, len(ms[i].items), context.temp_allocator)
	y := menu_bar_h() + 4
	for it, k in ms[i].items {
		h := it.separator ? SEPARATOR_H : ROW_H
		bx := ui_rtl ? titles[i].x + titles[i].width - w : titles[i].x // under its title, aligned to the reading side
		rows[k] = {bx + 1, y, w - 2, h}
		y += h
	}
	box = {ui_rtl ? titles[i].x + titles[i].width - w : titles[i].x, menu_bar_h(), w, y - menu_bar_h() + 4}
	return
}

// Start of a frame: opens / closes menus and returns the item picked (ok).
// busy: a menu was open or opened this frame (the keyboard shortcuts wait).
menu_frame :: proc(ms: []Menu) -> (picked: Menu_Item, ok: bool, busy: bool) {
	// raygui buttons fire on release: a click the menu took stays blocked until then.
	if menu_holds_mouse && !rl.IsMouseButtonDown(.LEFT) && !rl.IsMouseButtonReleased(.LEFT) do menu_holds_mouse = false
	ui_mouse_blocked = menu_holds_mouse
	titles := title_rects(ms)
	m := rl.GetMousePosition()
	pressed := rl.IsMouseButtonPressed(.LEFT)
	busy = menu_open >= 0
	if pressed && (menu_open >= 0 || (m.y >= 0 && m.y < menu_bar_h())) do menu_holds_mouse = true // on the bar, or anywhere while a menu is open
	if m.y >= 0 && m.y < menu_bar_h() do ui_mouse_blocked = true
	for r, i in titles {
		if !rl.CheckCollisionPointRec(m, r) do continue
		if pressed {
			menu_open = menu_open == i ? -1 : i
			if menu_open >= 0 && ms[menu_open].opened != nil do ms[menu_open].opened()
		} else if menu_open >= 0 {
			menu_open = i
		} // moving along the bar while a menu is open
	}
	if menu_open < 0 || menu_open >= len(ms) {
		menu_open = -1
		busy = busy || (pressed && ui_mouse_blocked)
		return
	}
	busy = true
	box, rows := dropdown(ms, titles, menu_open)
	over := rl.CheckCollisionPointRec(m, box)
	if over do ui_mouse_blocked = true
	if rl.IsKeyPressed(.ESCAPE) { menu_open = -1; return }
	if !pressed do return
	if !over {
		on_title := false
		for r in titles do if rl.CheckCollisionPointRec(m, r) do on_title = true
		if !on_title { menu_open = -1; ui_mouse_blocked = true } // this click only closes the menu
		return
	}
	for it, k in ms[menu_open].items {
		if it.separator || !it.enabled || !rl.CheckCollisionPointRec(m, rows[k]) do continue
		menu_open = -1
		return it, true, busy
	}
	return
}

menu_draw :: proc(ms: []Menu) {
	titles := title_rects(ms)
	sw := f32(rl.GetScreenWidth())
	h := menu_bar_h()
	m := rl.GetMousePosition()
	rl.DrawRectangleRec({0, 0, sw, h}, PANEL)
	rl.DrawRectangleRec({0, h - 1, sw, 1}, ACCENT_DARK)
	for mn, i in ms {
		r := titles[i]
		hot := menu_open == i || (menu_open < 0 && rl.CheckCollisionPointRec(m, r))
		if menu_open == i do rl.DrawRectangleRec(r, ACCENT)
		else if hot do rl.DrawRectangleRec(r, PANEL_HOVER)
		draw_text_centred(tr(mn.title), r.x + r.width / 2, r.y + h / 2, FONT_SIZE, menu_open == i ? theme.text_on_text : hot ? ACCENT_BRIGHT : ACCENT)
	}
	if menu_open < 0 || menu_open >= len(ms) do return
	box, rows := dropdown(ms, titles, menu_open)
	rl.DrawRectangleRec({box.x + 4, box.y + 4, box.width, box.height}, {0, 0, 0, 90}) // shadow
	rl.DrawRectangleRec(box, PANEL)
	rl.DrawRectangleLinesEx(box, 1, ACCENT_MID)
	for it, k in ms[menu_open].items {
		r := rows[k]
		if it.separator {
			rl.DrawRectangleRec({r.x + 8, r.y + SEPARATOR_H / 2, r.width - 16, 1}, ACCENT_DARK)
			continue
		}
		hot := it.enabled && rl.CheckCollisionPointRec(m, r)
		if hot do rl.DrawRectangleRec(r, PANEL_HOVER)
		// The item's tooltip (ui_tip would ignore it: the menu blocks the mouse).
		if it.tip != "" && rl.CheckCollisionPointRec(tip_mouse(), r) do tip_now = tr(it.tip)
		color := !it.enabled ? ACCENT_DIM : hot ? ACCENT_BRIGHT : ACCENT
		cy := r.y + r.height / 2
		if it.check {
			dx := ui_rtl ? r.x + r.width - 16 : r.x + 16
			rl.DrawRectangleLinesEx({dx - 5, cy - 5, 10, 10}, 1, it.enabled ? ACCENT_MID : ACCENT_DARK)
			if it.checked do rl.DrawRectangleRec({dx - 3, cy - 3, 6, 6}, color)
		}
		if it.radio {
			dx := ui_rtl ? r.x + r.width - 16 : r.x + 16
			rl.DrawCircleLinesV({dx, cy}, 5, it.enabled ? ACCENT_MID : ACCENT_DARK)
			if it.checked do rl.DrawCircleV({dx, cy}, 3, color)
		}
		// Mirrored in a right-to-left language: the mark and the label on the right, the shortcut on the left.
		label := item_label(it)
		draw_text(label, ui_rtl ? r.x + r.width - 30 - text_width(label) : r.x + 30, cy - FONT_SIZE / 2, FONT_SIZE, color)
		if it.shortcut != "" do draw_text(it.shortcut, ui_rtl ? r.x + 12 : r.x + r.width - 12 - text_width(it.shortcut), cy - FONT_SIZE / 2, FONT_SIZE, ACCENT_DIM)
	}
}
