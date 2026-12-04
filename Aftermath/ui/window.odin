package ui

// The window's size from the last session, made to fit: call right after
// rl.InitWindow. The saved size is the window's inside; a maximized window's
// inside plus its frame and title bar is larger than the screen's free area,
// and Windows then may place a new window of that size off every screen
// (seen: at -32768, 32767, running but invisible). So the size is kept a bit
// smaller than the monitor's, and the window is centred on its monitor (or
// the first one when it is on none).

import rl "vendor:raylib"

// Room for the window's frame, title bar and the taskbar.
@(private = "file") FRAME_W :: 40
@(private = "file") FRAME_H :: 100

window_fit :: proc(w, h: f32) {
	pos := rl.GetWindowPosition()
	mon: i32 = 0
	for i in 0 ..< rl.GetMonitorCount() {
		mp := rl.GetMonitorPosition(i)
		r := rl.Rectangle{mp.x, mp.y, f32(rl.GetMonitorWidth(i)), f32(rl.GetMonitorHeight(i))}
		if rl.CheckCollisionPointRec(pos, r) { mon = i; break }
	}
	mp := rl.GetMonitorPosition(mon)
	mw, mh := f32(rl.GetMonitorWidth(mon)), f32(rl.GetMonitorHeight(mon))
	if mw <= 0 || mh <= 0 do return
	ww := clamp(w, 320, max(mw - FRAME_W, 320))
	wh := clamp(h, 240, max(mh - FRAME_H, 240))
	rl.SetWindowSize(i32(ww), i32(wh))
	rl.SetWindowPosition(i32(mp.x + (mw - ww) / 2), i32(mp.y + (mh - wh) / 2))
	rl.TraceLog(.INFO, "WINDOW: %dx%d at %d, %d on monitor %d (was at %d, %d)", i32(ww), i32(wh), i32(mp.x + (mw - ww) / 2), i32(mp.y + (mh - wh) / 2), mon, i32(pos.x), i32(pos.y))
}
