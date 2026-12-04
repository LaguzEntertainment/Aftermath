package ozone

// File dialogs and the command line are Aftermath's (platform); here they get
// OzoneUV's filters and titles and the window they belong to.

import rl "vendor:raylib"
import "aftermath:platform"

OPEN_FILTER :: "Meshes and textures\x00*.obj;*.gltf;*.glb;*.fbx;*.dae;*.abc;*.blend;*.usd;*.usda;*.usdc;*.usdz;*.png;*.jpg;*.jpeg;*.tga;*.bmp\x00Meshes\x00*.obj;*.gltf;*.glb;*.fbx;*.dae;*.abc;*.blend;*.usd;*.usda;*.usdc;*.usdz\x00Textures (preview)\x00*.png;*.jpg;*.jpeg;*.tga;*.bmp\x00All files\x00*.*\x00"

SAVE_FILTER :: "glTF binary (.glb)\x00*.glb\x00glTF (.gltf)\x00*.gltf\x00FBX (.fbx)\x00*.fbx\x00Wavefront OBJ (.obj)\x00*.obj\x00Alembic (.abc)\x00*.abc\x00"

// Lets the user pick one or more files. Returned paths are allocated.
open_files_dialog :: proc(filter := OPEN_FILTER, title := "Open a mesh (or a texture to preview on it)") -> (paths: [dynamic]string, ok: bool) {
	return platform.open_files_dialog(rl.GetWindowHandle(), filter, title)
}

// Asks where to save; `suggested` is the initial file name/path. Allocated.
save_file_dialog :: proc(suggested: string, filter := SAVE_FILTER, defext := "glb", title := "Save unwrapped mesh - the layout PNG goes next to it") -> (path: string, ok: bool) {
	return platform.save_file_dialog(rl.GetWindowHandle(), suggested, filter, defext, title)
}

// Lets the user pick one file of the given extensions (no dots). Allocated.
pick_file_dialog :: proc(kind: string, exts: []string, title: string) -> (path: string, ok: bool) {
	return platform.pick_file_dialog(rl.GetWindowHandle(), kind, exts, title)
}

dialog_unavailable :: platform.dialog_unavailable
utf8_args :: platform.utf8_args
exe_dir :: platform.exe_dir
