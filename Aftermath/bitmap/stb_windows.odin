#+build windows
#+private
package bitmap

// stb_image / stb_image_write for TileIT's Float_Image and the PNG writer:
// on Windows Odin's vendor:stb, as before (TileIT's output there is checked
// byte for byte). Elsewhere see stb_other.odin.

import stbi "vendor:stb/image"

img_is_16_bit :: stbi.is_16_bit
img_load :: stbi.load
img_load_16 :: stbi.load_16
img_free :: stbi.image_free
img_failure_reason :: stbi.failure_reason
img_write_png :: stbi.write_png
