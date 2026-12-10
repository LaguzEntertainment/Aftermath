# Translating Adsorption

Adsorption's interface is translated the same way as OzoneUV's and TileIT's;
all three use Aftermath's `ui` package. OzoneUV's
[translating guide](../../Ozone/docs/translating.md) has the details (the
rules for `%s` and other codes, fonts, right-to-left languages). What differs:

- The template is `lang/adsorption.pot`. Language files are `lang/<code>.po`;
  those in the repository are built into the program.
- The header names are `X-Adsorption-Name` (the language's name in the
  Language menu, in the language itself) and `X-Adsorption-Font` (optional, a
  font file with the language's letters).
- Language > Add a language... writes a new file into the `lang` folder of
  Adsorption's settings folder (`%LOCALAPPDATA%\Adsorption\lang` on Windows,
  `~/.config/Adsorption/lang` on Linux, `~/Library/Application
  Support/Adsorption/lang` on macOS) and opens that folder.
- Setting names must fit the label column: about 16 characters at most.
  Button texts in the tiles (Source, Invert, Clear) should stay short too.
- The built-in preset names are translated as well (`BUILTIN_PRESET_LABELS`
  in `presets.odin`); a preset a user saves keeps the name they gave it.
- Format strings may reorder their values with `%[n]`, counted from 0:
  `%[1]s ... %[0]d`.

To make the template after changing the source (from the repository's root):

```
odin run tools/potgen -- Adsorption Adsorption/lang/adsorption.pot Adsorption Aftermath/ui
```

The texts shared with OzoneUV and TileIT (the Theme, Language and Layout
menus) carry references like `ui/menubar.odin:71`; their translations can be
copied between the tools' files.

Adsorption comes with 14 languages: ar, de, es, fi, fr, gem (reconstructed
Proto-Germanic), he, ja, ko, ru, sa, uk, vi and zh_CN. They are complete
drafts; each welcomes a native speaker's review.
