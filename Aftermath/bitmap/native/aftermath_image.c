// Aftermath's image decoder: a private copy of stb_image (third_party/stb,
// public domain / MIT). Everything of stb_image is static here, so it cannot
// clash with the restricted copy inside raylib (which reads no JPEG).
// Built into lib/aftermath_image.lib by ../../build_deps.bat and into
// lib/aftermath_image.a by ../../build_deps.sh.
//
// Outside Windows it also serves TileIT's image loading and PNG writing (see
// ../stb_other.odin), with a private, equally static stb_image_write: Odin's
// vendor:stb image libraries and raylib's static macOS library both define
// stb_image, so a program linking both fails with duplicate symbols. The
// committed Windows .lib predates the functions below the marker; Windows keeps
// vendor:stb (../stb_windows.odin).
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_STDIO
#include "../third_party/stb/stb_image.h"

#define STB_IMAGE_WRITE_STATIC
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "../third_party/stb/stb_image_write.h"

// RGBA8 pixels, or NULL (see aftermath_image_error).
unsigned char *aftermath_image_load(const unsigned char *data, int len, int *w, int *h) {
	int channels;
	return stbi_load_from_memory(data, len, w, h, &channels, 4);
}

void aftermath_image_free(void *pixels) { stbi_image_free(pixels); }

const char *aftermath_image_error(void) { return stbi_failure_reason(); }

// --- Not in the committed Windows aftermath_image.lib. ---

// Pixels with `desired` channels, plus the file's own channel count, or NULL.
unsigned char *aftermath_image_load_8(const unsigned char *data, int len, int *w, int *h, int *channels, int desired) {
	return stbi_load_from_memory(data, len, w, h, channels, desired);
}

unsigned short *aftermath_image_load_16(const unsigned char *data, int len, int *w, int *h, int *channels, int desired) {
	return stbi_load_16_from_memory(data, len, w, h, channels, desired);
}

int aftermath_image_is_16_bit(const unsigned char *data, int len) {
	return stbi_is_16_bit_from_memory(data, len);
}

// Sets the text aftermath_image_error returns (a file that cannot be read).
void aftermath_image_set_error(const char *reason) { stbi__g_failure_reason = reason; }

// stb_image_write's PNG encoder; nonzero on success.
int aftermath_image_write_png(const char *path, int w, int h, int comp, const void *data, int stride) {
	return stbi_write_png(path, w, h, comp, data, stride);
}
