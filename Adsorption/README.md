# Adsorption

Pack greyscale maps into the R, G, B and A channels of one texture: ORM for
glTF and Unreal, Unity's mask map, colour plus roughness in alpha, normal XY
plus AO and height, or your own recipe. Drop a material into the window and
the right map lands in each channel. Point it at a folder and every material
in it is packed. Written in [Odin](https://odin-lang.org): a single executable with no runtime dependencies.

Adsorption shares its foundation with OzoneUV and TileIT:
[Aftermath](../Aftermath/README.md) (image loading and saving, the parallel
loops and the interface).

## Building

Needs an Odin compiler (any recent nightly). raylib and stb ship with Odin.
Aftermath must be in the folder next to this one; `build_release.bat` on
Windows and `build.sh` on Linux and macOS pass it for you:

```
odin build . -collection:aftermath=../Aftermath -o:speed
```

`build_release.bat` writes `release\adsorption.exe` (the GUI, with no
console window) and `release\adsorption-cli.exe` (the same program for the
command line and scripts). Run `adsorption --selftest` after a change.

## Using it

Run `adsorption.exe`, or `adsorption.exe some_map.png` (this also makes
"Open with…" in Explorer work). The window has the settings on the left and
four tiles on the right: one tile for each channel of the texture you are
making.

- **Drop a material** (one map or several) anywhere in the window. Its
  sibling maps in the same folder are found by name (`Bricks_Color`,
  `_Roughness`, `_AmbientOcclusion`, `_Metalness`, `brick_wall_diff_2k`,
  `_rough_2k`, `wood-basecolor`…). Every channel then takes the map the
  preset asks for.
- **Drop one file on a tile** to put that map in that channel, whatever its
  name. Hold **Shift** while dropping to make it the tile's second map (see
  "Two maps in one channel"). Double-click a tile to open a map for it;
  right-click a tile to clear it.
- **Drop a folder** to make it the batch folder, then press **Pack folder**.
- **Save** (Ctrl+S) writes `<material><suffix>.png` next to the maps, for
  example `Bricks_ORM.png` or `brick_wall_ORM_2k.png` (a resolution tag stays
  where the source names had it). **Save as…** lets you choose.

Each tile shows the value the channel will hold, as grey. Under it:

| Control | What it does |
| --- | --- |
| Source: R G B A L | Which value of the map to take. L is luminance (Rec. 709 weights on the stored values), for colour maps used as grey |
| Invert | Write 1 − value: roughness ↔ smoothness, or a DirectX ↔ OpenGL normal's green |
| Clear | Remove the map. The channel then writes its **Empty value** (0 black, 1 white) |

A channel without a map writes its empty value. This is how ORM gets a white
AO when the material has none, and a black metallic.

With a map loaded, the empty value still counts, and the tile shows the
effect as you drag:

- **Fill** (default 100%): the map's transparent parts take the empty value,
  and half-transparent pixels get a mix of the two. A roughness map with a
  transparent background gets the empty roughness there. Colour channels of
  the built-in presets start at 0%, so the colour under a cut-out stays as
  it is. A map without transparent parts, or a channel that takes the
  alpha itself, has nothing to fill.
- **Mix** (default 0%): blends the whole map towards the empty value. At
  100% only the empty value is left.

Both work on the channel's first map, before it is combined with a second
one.

The settings pane has the rest:

| Section | Controls |
| --- | --- |
| Preset | Choose a preset (Page Up / Page Down), save your own, revert your changes, delete one of yours |
| File | Open maps (Ctrl+O), clear all, Save, Save as… |
| Channel R/G/B/A | The selected tile's settings (Tab or 1–4 selects a tile): the map it wants, its file, source, invert, empty value, fill and mix, and a second map |
| Output | Suffix; size (Largest or Smallest map, or drag or type the long side in pixels); 8 or 16 bits per channel; alpha on or off; how to import it (linear or sRGB) |
| Batch | Folder, subfolders, overwrite, Pack folder |
| View | The four channels, or the packed result as RGB or one channel |
| Tools | Split channels…: write each channel of a packed texture back out as a grey PNG (`_R`, `_G`, `_B`, `_A`) and load them (see "Unpacking") |

**Import as** does not change any pixel. It reminds you how to import the
file in your engine. Data textures (ORM, masks, normals) need sRGB off.
Colour + something needs sRGB on, and its alpha stays linear in every GPU
format.

**Sizes**: Largest and Smallest take the size of the largest or smallest map.
The **Long side** slider shows that size; drag it, or click its number and
type one (16 to 16384 pixels), for any size of your own, odd ones included.
The other side keeps the maps' aspect ratio. Maps of other sizes are
resized to the packed size: shrinking uses a filter as wide as the scale
(no aliasing), enlarging is bilinear.

**Unpacking**: **Split channels…** writes each channel of a packed texture
as a grey PNG next to it (`Bricks_ORM_R.png`, `_G`…) and loads them. When
the name tells what the texture is (`Bricks_ORM`, `brick_wall_arm_2k`,
`Rock_MaskMap`, `_NOH`, or the suffix of one of your presets), that preset
is chosen and each channel goes to the map it holds. Pick another preset
and the maps are repacked at once: ORM in, HDRP mask map out. A name that
says nothing loads the channels as they are, into Custom. Saving names the
new file after the packed one (`Bricks_MaskMap.png`).

**Stand-ins**: if a preset wants smoothness and the material only has
roughness, the roughness is used inverted (and the other way round). If it
wants opacity and there is no opacity map, the colour map's alpha is used.

### Two maps in one channel

Each channel can combine its map with a second one:

| Combine | Result |
| --- | --- |
| Multiply | a × b, e.g. AO × cavity |
| Min, Max | the darker or the brighter of the two |
| Add | a + b, clipped at white |
| Average | (a + b) / 2 |
| Bits | Both maps, each at reduced precision: the first in the high bits, the second in the low bits. That is 4 + 4 bits in an 8-bit file and 8 + 8 in a 16-bit file |

To read Bits back in a shader, with `L` = 16 for an 8-bit texture or 256 for
16-bit:

```
q  = round(v * (L * L - 1));
hi = floor(q / L) / (L - 1);   // the first map
lo = mod(q, L)    / (L - 1);   // the second map
```

Bits needs exact values: sample the texture without filtering or mipmaps,
and import it without compression.

### Keys

| Key | Action |
| --- | --- |
| Ctrl+O, Ctrl+S | Open, Save |
| Page Up / Page Down | Previous / next preset |
| Tab, 1–4 | Select a channel |
| I | Invert the selected channel |
| Delete | Clear the selected channel |

## Presets

| Preset | R | G | B | A | Suffix |
| --- | --- | --- | --- | --- | --- |
| ORM (glTF, Unreal) | AO | Roughness | Metallic | – | `_ORM` |
| RMA | Roughness | Metallic | AO | – | `_RMA` |
| Unity HDRP mask map | Metallic | AO | Detail mask | Smoothness | `_MaskMap` |
| Unity metallic + smoothness | Metallic | – | – | Smoothness | `_MetallicSmoothness` |
| Colour + roughness (A) | Colour R | Colour G | Colour B | Roughness | `_BaseColorRough` |
| Colour + opacity (A) | Colour R | Colour G | Colour B | Opacity | `_BaseColorAlpha` |
| Colour + height (A) | Colour R | Colour G | Colour B | Height | `_BaseColorHeight` |
| NOH: normal XY, AO, height | Normal X | Normal Y | AO | Height | `_NOH` |
| Normal XY + roughness + AO | Normal X | Normal Y | Roughness | AO | `_NRA` |
| Specular + gloss (A) | Specular R | Specular G | Specular B | Smoothness | `_SpecGloss` |
| Gothic: FX (specular) | Specular | Gloss | – | – | `_FX` |
| Gothic: ORM (DX12) | AO | Roughness | Metallic | – | `_ORM` |
| Gothic: OR (DX12) | AO | Roughness | – | – | `_OR` |
| Custom | – | – | – | – | `_packed` |

### Gothic and Gothic II

The original ZenGin only knows a colour texture (TGA, compiled to TEX) with
an optional alpha for cut-outs. For that, **Colour + opacity (A)** does the
job. The three Gothic presets are for the
[GD3D11 renderer](https://github.com/kirides/GD3D11), which adds material
maps. It finds them by the game's texture name plus a suffix, in a mod's
VDFS or in `system\GD3D11\Textures\Replacements\Normalmaps_<game or mod>\`:

| File | Read by | Channels |
| --- | --- | --- |
| `<TEXTURE>_NORMAL.DDS` | D3D11 and D3D12 | A normal map as it is: nothing to pack |
| `<TEXTURE>_FX.DDS` | D3D11 | R specular intensity, G specular power (glossiness). Where there is no FX map, both count as 1 |
| `<TEXTURE>_ORM.DDS` | D3D12 (current nightlies) | R AO, G roughness, B metallic |
| `<TEXTURE>_OR.DDS` | D3D12 (current nightlies) | R AO, G roughness; metallic 0 |

Name your maps after the game texture (`NW_CITY_WALL_01_SPEC.tga`,
`NW_CITY_WALL_01_ROUGH.tga`). The packed file then gets the name GD3D11
looks for (`NW_CITY_WALL_01_FX.png`). In the FX preset, a roughness map
stands in for gloss, inverted. Empty channels write what GD3D11 assumes
without a map: specular 1, gloss 1 for FX, and AO 1, roughness 0.5 for the
D3D12 maps. Adsorption saves PNG; convert it to DDS (BC1 or BC7, linear)
with a tool such as texconv. Splitting an `_FX` or `_OR` file picks the
matching Gothic preset; an `_ORM` file picks the general ORM preset, which
has the same layout.

Change anything and press **Save preset…** to keep it as your own. Your
presets are small text files in the `presets` folder of Adsorption's settings
folder (`%LOCALAPPDATA%\Adsorption\presets` on Windows,
`~/.config/Adsorption/presets` on Linux, `~/Library/Application
Support/Adsorption/presets` on macOS). **Preset > Import preset…** copies a
file someone shared with you into that folder. The file name is the preset's
name.

A preset file:

```ini
# Adsorption preset
name = My ORM
suffix = _ORM
alpha = no            # yes: write RGBA
bits = 8              # 8 or 16
size = largest        # largest, smallest, or the long side in pixels (1500)
colour = linear       # linear or srgb (how to import it; a reminder only)

[R]
map = ao              # none albedo normal ao roughness smoothness metallic height
                      # opacity specular emissive cavity curvature thickness mask
channel = l           # r g b a l: which value of the map
invert = no
empty = 1             # the value written without a map
fill = 1              # 0..1: the empty value under the map's transparent parts
mix = 0               # 0..1: the whole map mixed towards the empty value
combine = multiply    # none multiply min max add average bits
second_map = cavity
second_channel = l
second_invert = no

[G]
map = roughness
empty = 1

[B]
map = metallic
```

Missing keys keep the Custom preset's defaults; unknown lines are skipped.

## Command line

`adsorption-cli.exe` (or `adsorption` on Linux and macOS) does the same work
without a window:

```
adsorption --set Bricks_Color.png --preset ORM
adsorption --r ao.png --g rough.png --b metal.png:r -o packed.png
adsorption --set rock_diff_2k.png --preset "Colour + roughness" --bits 16
adsorption --batch textures/ --preset HDRP --recursive
adsorption --split Bricks_ORM.png
adsorption --presets
```

| Option | Meaning |
| --- | --- |
| `--preset NAME\|FILE.ini` | The recipe (default ORM). A name may be shortened to its first word or given as its suffix |
| `--set FILE` | Fill the channels from FILE's material set |
| `--r FILE[:CH]` (also `--g`, `--b`, `--a`) | The map for that channel; CH is r, g, b, a or l |
| `--invert CHANNELS` | Invert these output channels, e.g. `--invert ga` |
| `--size S` | largest, smallest, or the long side in pixels (`1500`, `2k`) |
| `--bits 8\|16`, `--alpha on\|off` | Depth and alpha |
| `-o OUT` | The file to write |
| `--batch DIR [--recursive] [--overwrite]` | Pack every material in DIR; existing packed files are skipped unless `--overwrite` |
| `--split FILE [DIR]` | Write each channel as a grey PNG, and say what the name tells the texture is |
| `--selftest` | Check routing, resizing, presets and names |

Batch mode never packs a file that is already packed: names ending in
`_ORM`, `_ARM`, `_MaskMap`, `_NOH`, the active preset's suffix and the like
are skipped as inputs.

## Output

PNG, 8 or 16 bits per channel, RGB or RGBA. The same inputs and settings
always give the same file, bit for bit, whatever the number of CPU cores.
16-bit files are slower to save than 8-bit ones.

## Languages

The interface comes in English, Arabic, Chinese (simplified), Finnish,
French, German, Hebrew, Japanese, Korean, Russian, Sanskrit, Spanish,
Ukrainian, Vietnamese and reconstructed Proto-Germanic. Pick one under
**Language**. To add or improve one, see [docs/translating.md](docs/translating.md).

## References

The channel layouts follow these conventions:

- glTF 2.0 (Khronos Group): the occlusion texture reads R, the
  metallic-roughness texture reads roughness from G and metallic from B, so one ORM file serves both.
- Unreal Engine's ORM / ARM convention for packed occlusion, roughness and
  metallic.
- Unity HDRP Lit shader's mask map: metallic R, AO G, detail mask B,
  smoothness A. Unity Standard shader: metallic R, smoothness A.
- GD3D11 (Gothic and Gothic II renderer, kirides/GD3D11): its `_FX` map in
  `PS_Diffuse.hlsl` and its `_ORM` / `_OR` maps in `PBRLighting.hlsl` and
  `MyDirectDrawSurface7.cpp`. Only the file conventions are followed; no code is used.
- The naming of ambientCG (`Bricks076C_2K_Roughness`) and Poly Haven
  (`brick_wall_rough_2k`) material sets, which the sibling search reads.

The two channel-packing research reports in this folder (not in the
repository) collected these conventions and the tools that already exist.

## Licence

MIT, see [LICENSE](LICENSE). Third-party code and its licences:
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
