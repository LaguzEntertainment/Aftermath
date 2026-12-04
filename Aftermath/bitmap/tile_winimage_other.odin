#+build !windows
package bitmap

// No system decoder fallback outside Windows (see winimage.odin).
os_image_load :: proc(path: string) -> (img: Float_Image, ok: bool) {
	return
}
