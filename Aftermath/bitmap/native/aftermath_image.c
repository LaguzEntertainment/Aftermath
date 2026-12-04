// Aftermath's image decoder: a private copy of stb_image (third_party/stb,
// public domain / MIT). Everything of stb_image is static here, so it cannot
// clash with the restricted copy inside raylib (which reads no JPEG).
// Built into lib/aftermath_image.lib by ../../build_deps.bat.
#define STB_IMAGE_STATIC
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_STDIO
#include "../third_party/stb/stb_image.h"

// RGBA8 pixels, or NULL (see aftermath_image_error).
unsigned char *aftermath_image_load(const unsigned char *data, int len, int *w, int *h) {
	int channels;
	return stbi_load_from_memory(data, len, w, h, &channels, 4);
}

void aftermath_image_free(void *pixels) { stbi_image_free(pixels); }

const char *aftermath_image_error(void) { return stbi_failure_reason(); }
