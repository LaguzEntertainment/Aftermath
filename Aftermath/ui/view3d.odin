package ui

// A 3D view inside a rectangle of the window: an orbit camera around a
// target (left drag: orbit, middle or right drag: pan, wheel: zoom), the
// projection set up for raylib drawing, and rays through the mouse for
// picking. The model is expected normalised to about a unit sphere.

import "core:c"
import "core:math"
import "core:math/linalg"
import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"

FOV_DEG :: f32(40)

Orbit :: struct {
	yaw, pitch: f32,
	dist:       f32,
	target:     [3]f32,
}

orbit_default :: proc() -> Orbit {
	return {yaw = 0.6, pitch = 0.25, dist = 3.2}
}

orbit_eye :: proc(o: Orbit) -> [3]f32 {
	cp := math.cos(o.pitch)
	return o.target + o.dist * [3]f32{cp * math.sin(o.yaw), math.sin(o.pitch), cp * math.cos(o.yaw)}
}

@(private = "file")
orbit_basis :: proc(o: Orbit) -> (fwd, right, up: [3]f32) {
	fwd = linalg.normalize(o.target - orbit_eye(o))
	right = linalg.normalize(linalg.cross(fwd, [3]f32{0, 1, 0}))
	up = linalg.cross(right, fwd)
	return
}

// Mouse motion in `area` moves the camera. `orbit_button`: the button that
// orbits (another tool may use the left button for painting).
orbit_update :: proc(o: ^Orbit, area: rl.Rectangle, orbit_button: rl.MouseButton = .LEFT, allow_orbit := true) {
	m := rl.GetMousePosition()
	inside := rl.CheckCollisionPointRec(m, area)
	d := rl.GetMouseDelta()
	if inside {
		wheel := rl.GetMouseWheelMove()
		if wheel != 0 do o.dist = clamp(o.dist * math.pow(f32(0.88), wheel), 0.05, 50)
	}
	@(static) dragging: enum { None, Orbit, Pan }
	if inside && allow_orbit && rl.IsMouseButtonPressed(orbit_button) do dragging = .Orbit
	if inside && (rl.IsMouseButtonPressed(.MIDDLE) || (orbit_button != .RIGHT && rl.IsMouseButtonPressed(.RIGHT))) do dragging = .Pan
	if !rl.IsMouseButtonDown(orbit_button) && !rl.IsMouseButtonDown(.MIDDLE) && !rl.IsMouseButtonDown(.RIGHT) do dragging = .None
	switch dragging {
	case .Orbit:
		o.yaw -= d.x * 0.008
		o.pitch = clamp(o.pitch + d.y * 0.008, -1.55, 1.55)
	case .Pan:
		_, right, up := orbit_basis(o^)
		s := o.dist * 2 * math.tan(math.to_radians(FOV_DEG) / 2) / max(area.height, 1)
		o.target += (-right * d.x + up * d.y) * s
	case .None:
	}
}

// Like BeginMode3D, but inside `area` of the window.
view_begin :: proc(o: Orbit, area: rl.Rectangle) {
	rlgl.DrawRenderBatchActive()
	rlgl.Viewport(c.int(area.x), rl.GetRenderHeight() - c.int(area.y + area.height), c.int(area.width), c.int(area.height))
	rlgl.MatrixMode(rlgl.PROJECTION)
	rlgl.PushMatrix()
	rlgl.LoadIdentity()
	near, far: f64 = 0.01, 100
	top := near * math.tan(f64(math.to_radians(FOV_DEG)) / 2)
	right := top * f64(area.width / area.height)
	rlgl.Frustum(-right, right, -top, top, near, far)
	rlgl.MatrixMode(rlgl.MODELVIEW)
	rlgl.LoadIdentity()
	view := rl.MatrixToFloatV(rl.MatrixLookAt(orbit_eye(o), o.target, {0, 1, 0}))
	rlgl.MultMatrixf(raw_data(view[:]))
	rlgl.EnableDepthTest()
}

view_end :: proc() {
	rlgl.DrawRenderBatchActive()
	rlgl.MatrixMode(rlgl.PROJECTION)
	rlgl.PopMatrix()
	rlgl.MatrixMode(rlgl.MODELVIEW)
	rlgl.LoadIdentity()
	rlgl.DisableDepthTest()
	rlgl.EnableBackfaceCulling()
	rlgl.Viewport(0, 0, rl.GetRenderWidth(), rl.GetRenderHeight())
}

// The ray through a window point, in view space (the space drawn in).
view_ray :: proc(o: Orbit, area: rl.Rectangle, mouse: [2]f32) -> (origin, dir: [3]f32) {
	fwd, right, up := orbit_basis(o)
	th := math.tan(math.to_radians(FOV_DEG) / 2)
	x := (mouse.x - area.x) / area.width * 2 - 1
	y := 1 - (mouse.y - area.y) / area.height * 2
	return orbit_eye(o), linalg.normalize(fwd + right * (x * th * area.width / area.height) + up * (y * th))
}
