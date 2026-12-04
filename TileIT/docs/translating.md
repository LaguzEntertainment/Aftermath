# Translating TileIT

TileIT's interface is translated the same way as OzoneUV's; both use
Aftermath's `ui` package. OzoneUV's
[translating guide](../../Ozone/docs/translating.md) has the details (the
rules for `%s` and other codes, fonts, right-to-left languages). What differs:

- The template is `lang/tileit.pot`. Language files are `lang/<code>.po`;
  those in the repository are built into the program.
- The header names are `X-TileIT-Name` (the language's name in the Language
  menu, in the language itself) and `X-TileIT-Font` (optional, a font file
  with the language's letters).
- Language > Add a language... writes a new file into the `lang` folder of
  TileIT's settings folder (`%LOCALAPPDATA%\TileIT\lang` on Windows,
  `~/.config/TileIT/lang` on Linux, `~/Library/Application
  Support/TileIT/lang` on macOS) and opens that folder.
- Setting names must fit the label column: about 16 characters at most.

To make the template after changing the source (from the repository's root):

```
odin run tools/potgen -- TileIT TileIT/lang/tileit.pot TileIT Aftermath/ui Aftermath/bitmap/tile_material.odin
```

The texts shared with OzoneUV (the Theme, Language and Layout menus) carry
references like `ui/menubar.odin:71`; their translations can be copied
between the two tools' files. `tile_material.odin` adds the map names
(Albedo, Normal...).

The translations that come with TileIT are complete drafts; each welcomes a
native speaker's review.
