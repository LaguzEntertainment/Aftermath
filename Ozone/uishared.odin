package ozone

// Aftermath's ui under the names OzoneUV's code uses (procedures and
// types; ui's variables, such as the colours ACCENT... and FONT_SIZE, are
// written ui.X).

import "aftermath:ui"

// Text, translation, right-to-left and Devanagari text (lang, bidi, shape).
tr :: ui.tr
text_width :: ui.text_width
draw_text :: ui.draw_text
draw_text_centred :: ui.draw_text_centred
wrap_text :: ui.wrap_text
display_text :: ui.display_text
needs_shaping :: ui.needs_shaping
shape_draw :: ui.shape_draw
shape_width :: ui.shape_width
bidi_selftest :: ui.bidi_selftest
shape_selftest :: ui.shape_selftest
open_in_file_manager :: ui.open_in_file_manager

// The settings panel and tooltips (panel.odin).
Panel :: ui.Panel
panel_begin :: ui.panel_begin
panel_newline :: ui.panel_newline
panel_section :: ui.panel_section
panel_field :: ui.panel_field
panel_mirror :: ui.panel_mirror
panel_button :: ui.panel_button
panel_choice :: ui.panel_choice
panel_check :: ui.panel_check
panel_slider :: ui.panel_slider
panel_number :: ui.panel_number
panel_note :: ui.panel_note
panel_end :: ui.panel_end
shaped_label :: ui.shaped_label
ui_tip :: ui.ui_tip
ui_tooltip_draw :: ui.ui_tooltip_draw
ui_frame_end :: ui.ui_frame_end
ui_typing :: ui.ui_typing
theme_apply :: ui.theme_apply
theme_unload :: ui.theme_unload

// Layout and the menu bar.
Mirror_Mode :: ui.Mirror_Mode
ui_mirror_update :: ui.ui_mirror_update
window_mirror :: ui.window_mirror
menu_show :: ui.menu_show
menu_bar_h :: ui.menu_bar_h
