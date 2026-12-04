package ui

// Settings panel: one labelled line per setting, grouped in sections, with
// a tooltip on every control. A control that doesn't fit the rest of its
// line wraps to the next one.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"
import rl "vendor:raylib"

Panel :: struct {
	x0, w: f32, // left edge and width
	col:   f32, // where controls start (labels to the left of it)
	x, y:  f32, // cursor
	used:  bool, // something is on the current line
}

panel_begin :: proc(x, y, w: f32, label_w: f32 = 124) -> Panel {
	return {x0 = x, w = w, col = x + label_w, x = x, y = y}
}

panel_newline :: proc(p: ^Panel) {
	if p.used do p.y += ROW_STEP
	p.x = p.x0
	p.used = false
}

panel_section :: proc(p: ^Panel, title: string) {
	panel_newline(p)
	p.y += 4
	draw_text(title, p.x0, p.y + 1, SMALL_SIZE, pal.border)
	tw := text_width(title, SMALL_SIZE)
	rl.DrawRectangleRec({p.x0 + tw + 10, p.y + math.round(SMALL_SIZE * 0.6), p.w - tw - 10, 1}, pal.line_dim)
	p.y += SMALL_SIZE + 5
}

// A setting's name in the label column; the controls for it follow.
panel_field :: proc(p: ^Panel, label: string, tip: string, enabled := true) {
	panel_newline(p)
	draw_text(label, p.x0, p.y + (ROW_H - FONT_SIZE) / 2, FONT_SIZE, enabled ? pal.text : pal.text_dim)
	tip_area({p.x0, p.y, p.col - p.x0 - 6, ROW_H}, tip)
	p.x = p.col
	p.used = true
}

// Room for a control `w` wide: on this line, else the next.
panel_place :: proc(p: ^Panel, w: f32) -> rl.Rectangle {
	right := p.x0 + p.w
	if p.used && p.x + w > right + 0.5 {
		p.y += ROW_STEP
		p.x = p.col
		if p.x + w > right + 0.5 do p.x = p.x0
	} else if !p.used && p.x + w > right + 0.5 {
		p.x = p.x0
	}
	p.used = true
	r := rl.Rectangle{p.x, p.y, w, ROW_H}
	p.x += w + GAP
	return r
}

panel_button :: proc(p: ^Panel, label: string, tip: string, enabled := true, w: f32 = 0) -> bool {
	bw := w > 0 ? w : text_width(label) + 28
	r := panel_place(p, bw)
	if !enabled do rl.GuiDisable()
	hit := rl.GuiButton(r, strings.clone_to_cstring(label, context.temp_allocator))
	rl.GuiEnable()
	tip_area(r, tip)
	return hit && enabled
}

// Exclusive choice; returns true when the selection changed.
panel_choice :: proc(p: ^Panel, labels: []string, active: ^i32, tips: []string = nil, enabled := true) -> bool {
	PAD :: 16
	right := p.x0 + p.w
	p.used = true
	before := active^
	if !enabled do rl.GuiDisable()
	for l, i in labels {
		bw := text_width(l) + PAD
		if p.x + bw > right + 0.5 && p.x > p.col + 0.5 { p.y += ROW_STEP; p.x = p.col }
		on := active^ == i32(i)
		b := rl.Rectangle{p.x, p.y, bw, ROW_H}
		rl.GuiToggle(b, strings.clone_to_cstring(l, context.temp_allocator), &on)
		if on && active^ != i32(i) && enabled do active^ = i32(i)
		if i < len(tips) do tip_area(b, tips[i])
		p.x += bw + 3
	}
	p.x += GAP - 3
	rl.GuiEnable()
	return active^ != before
}

panel_check :: proc(p: ^Panel, label: string, value: ^bool, tip: string, enabled := true) {
	box: f32 = 20
	r := panel_place(p, box + 8 + text_width(label) + 6)
	if !enabled do rl.GuiDisable()
	rl.GuiCheckBox({r.x, r.y + (ROW_H - box) / 2, box, box}, strings.clone_to_cstring(label, context.temp_allocator), value)
	rl.GuiEnable()
	tip_area(r, tip)
}

// A line of smaller text, wrapped at the panel width.
panel_note :: proc(p: ^Panel, text: string, color: Maybe(rl.Color) = nil) {
	panel_newline(p)
	for l in wrap_text(text, p.w, SMALL_SIZE) {
		draw_text(l, p.x0, p.y, SMALL_SIZE, color.? or_else pal.text_dim)
		p.y += SMALL_SIZE + 3
	}
	p.y += 2
}

panel_end :: proc(p: ^Panel) -> f32 {
	panel_newline(p)
	return p.y
}

// ---------------------------------------------------------------------------
// Slider: a thin track with a round handle and a value box on its right.
// Once grabbed, dragging follows the mouse until the button is released.
// Clicking the value box types a number instead (Enter applies, Esc cancels).
// Returns true while the value changes; `released` is true on the frame the
// drag ends (the moment to rerun expensive work).

@(private = "file") slider_drag: u64
@(private = "file") slider_edit: struct { id: u64, value: ^f32, lo, hi: f32 }
@(private = "file") slider_seen: bool
@(private = "file") slider_buf: [24]u8
@(private = "file") slider_len: int

@(private = "file")
slider_id :: proc(tip: string) -> u64 {
	h: u64 = 1469598103934665603
	for b in transmute([]u8)tip do h = (h ~ u64(b)) * 1099511628211
	return h | 1
}

@(private = "file")
slider_commit :: proc() -> bool {
	e := slider_edit
	slider_edit = {}
	if e.id == 0 || e.value == nil do return false
	n, ok := strconv.parse_f32(string(slider_buf[:slider_len]))
	if !ok do return false
	e.value^ = clamp(n, e.lo, e.hi)
	return true
}

panel_slider :: proc(p: ^Panel, value: ^f32, lo, hi: f32, value_text: string, tip: string, enabled := true) -> (changed, released: bool) {
	id := slider_id(tip)
	bw := max(text_width(value_text), text_width("0000000")) + 16
	w := p.x0 + p.w - p.x - bw - 8
	if w < 100 && p.used do w = p.x0 + p.w - p.col - bw - 8
	if w < 80 do w = 80
	r := panel_place(p, w + 8 + bw)
	track := rl.Rectangle{r.x + 8, r.y, w - 16, ROW_H}
	box := rl.Rectangle{r.x + w + 8, r.y + 2, bw, ROW_H - 4}
	m := rl.GetMousePosition()
	before := value^

	if !enabled && slider_drag == id do slider_drag = 0
	over_track := rl.CheckCollisionPointRec(m, {r.x, r.y, w, ROW_H})
	if enabled && over_track && rl.IsMouseButtonPressed(.LEFT) {
		if slider_commit() do released = true
		slider_drag = id
	}
	dragging := slider_drag == id
	if dragging {
		if rl.IsMouseButtonDown(.LEFT) {
			value^ = clamp(lo + clamp((m.x - track.x) / track.width, 0, 1) * (hi - lo), lo, hi)
		} else {
			slider_drag = 0
			released = true
		}
	}
	over_box := rl.CheckCollisionPointRec(m, box)
	if enabled && over_box && rl.IsMouseButtonPressed(.LEFT) && slider_edit.id != id {
		if slider_commit() do released = true
		slider_edit = {id, value, lo, hi}
		slider_seen = true
		slider_len = len(fmt.bprintf(slider_buf[:], "%.4g", value^))
		for rl.GetCharPressed() != 0 {}
	} else if slider_edit.id == id {
		slider_seen = true
		if rl.IsKeyPressed(.ESCAPE) {
			slider_edit = {}
		} else if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) || (rl.IsMouseButtonPressed(.LEFT) && !over_box) {
			if slider_commit() do released = true
		} else {
			for ch := rl.GetCharPressed(); ch != 0; ch = rl.GetCharPressed() {
				c := ch == ',' ? '.' : ch
				if slider_len < len(slider_buf) && ((c >= '0' && c <= '9') || c == '.' || c == '-') {
					slider_buf[slider_len] = u8(c)
					slider_len += 1
				}
			}
			if (rl.IsKeyPressed(.BACKSPACE) || rl.IsKeyPressedRepeat(.BACKSPACE)) && slider_len > 0 do slider_len -= 1
		}
	}
	editing := slider_edit.id == id

	hot := enabled && (dragging || (over_track && slider_drag == 0))
	t := clamp((value^ - lo) / (hi - lo), 0, 1)
	cy := r.y + ROW_H / 2
	hx := track.x + t * track.width
	rl.DrawRectangleRounded({track.x, cy - 2, track.width, 4}, 1, 4, pal.line_dim)
	if enabled do rl.DrawRectangleRounded({track.x, cy - 2, hx - track.x + 2, 4}, 1, 4, hot ? pal.text : pal.border)
	rad: f32 = dragging ? 8 : (hot ? 7.5 : 6.5)
	rl.DrawCircleV({hx, cy}, rad + 2, pal.background)
	rl.DrawCircleV({hx, cy}, rad, enabled ? (hot ? pal.text_bright : pal.text) : pal.line_dim)
	if enabled do rl.DrawCircleV({hx, cy}, rad * 0.35, pal.panel)

	hot_box := enabled && over_box && slider_drag == 0
	rl.DrawRectangleRec(box, editing ? pal.panel_hover : pal.panel)
	rl.DrawRectangleLinesEx(box, 1, editing ? pal.text_bright : (hot_box ? pal.border : pal.line_dim))
	ty := box.y + (box.height - FONT_SIZE) / 2
	if editing {
		s := string(slider_buf[:slider_len])
		draw_text(s, box.x + 6, ty, FONT_SIZE, pal.text_bright)
		if int(rl.GetTime() * 2.5) % 2 == 0 do rl.DrawRectangleRec({box.x + 7 + text_width(s), ty + 1, 2, FONT_SIZE - 2}, pal.text_bright)
	} else {
		draw_text(value_text, box.x + box.width - 8 - text_width(value_text), ty, FONT_SIZE, enabled ? (hot_box ? pal.text_bright : pal.text) : pal.text_dim)
	}
	if !editing do tip_area(r, tip)
	changed = value^ != before
	return
}

// True while a number is typed into a slider's box: keyboard shortcuts wait.
typing :: proc() -> bool { return slider_edit.id != 0 }

// ---------------------------------------------------------------------------
// Tooltips: controls register their rectangle and text; after the mouse has
// rested on one for a moment, its text is drawn at the end of the frame.

TIP_DELAY :: 0.45 // seconds

@(private = "file") tip_now: string
@(private = "file") tip_last: [dynamic]u8
@(private = "file") tip_since: f64

tip_area :: proc(r: rl.Rectangle, text: string) {
	if text == "" do return
	if rl.CheckCollisionPointRec(rl.GetMousePosition(), r) do tip_now = text
}

// Once per frame, after everything else is drawn.
frame_end :: proc() {
	if slider_edit.id != 0 && !slider_seen do slider_edit = {}
	slider_seen = false
	if !rl.IsMouseButtonDown(.LEFT) do slider_drag = 0

	defer tip_now = ""
	now := rl.GetTime()
	if tip_now == "" || rl.IsMouseButtonDown(.LEFT) {
		clear(&tip_last)
		return
	}
	if string(tip_last[:]) != tip_now {
		clear(&tip_last)
		append(&tip_last, ..transmute([]u8)tip_now)
		tip_since = now
	}
	if now - tip_since < TIP_DELAY do return
	MAX_W :: 440
	size := FONT_SIZE - 2
	lines := wrap_text(tip_now, MAX_W, size)
	w: f32 = 0
	for l in lines do w = max(w, text_width(l, size))
	h := f32(len(lines)) * (size + 4) + 12
	w += 20
	m := rl.GetMousePosition()
	x, y := m.x + 16, m.y + 22
	sw, sh := f32(rl.GetScreenWidth()), f32(rl.GetScreenHeight())
	if x + w > sw - 4 do x = sw - 4 - w
	if y + h > sh - 4 do y = m.y - 8 - h
	x, y = max(x, 4), max(y, 4)
	rl.DrawRectangleRec({x, y, w, h}, pal.panel_hover)
	rl.DrawRectangleLinesEx({x, y, w, h}, 1, pal.text)
	for l, i in lines do draw_text(l, x + 10, y + 6 + f32(i) * (size + 4), size, pal.text_bright)
}

theme_free :: proc() {
	delete(tip_last)
}
