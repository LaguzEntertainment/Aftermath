# Changes

Changes to Aftermath that change a tool's output, newest first (DESIGN.md §8).

## 2026-12-01: first version

Aftermath created from copies of OzoneUV and TileIT code (`par`, `solve`,
`mesh`, `spatial`, `bitmap`, `model`, `platform`, `ui`). OzoneUV and TileIT
don't use it yet, so no tool's output changed.

## 2026-12-01: smooth borders

New in `mesh`: `smooth_fields` (one implicit diffusion step on vertex
fields, uniform weights, ordering cached per mesh) and `split_by_scores`
(cuts triangles where two label scores are equal; shared crossing vertices,
per-corner UVs and normals interpolated, crossings kept 5–95 % along an
edge). No other tool uses them yet.

## 2026-12-01: thread counts are options

`solve`: the global thread settings (`solver_busy`, `solver_set_threads`)
are replaced by `Cholesky.threads`. `par.parallel_for` takes `threads` and
has `chunk_count` for sizing per-chunk results. Results unchanged (the
tests compare 1 against 8 threads, now on a system that reaches the
threaded code). Tests added for `par`, `spatial`, `bitmap`; `test.bat` runs
them all.

## 2026-12-01: repair and the half-edge mesh

New in `mesh`: `repair` (any triangle soup becomes manifold; reports what
it changed) and `Halfedge_Mesh` (directed edges; flip, split, collapse with
link condition, boundary loops, `halfedge_validate`). Tested with 1000
random edits per seed and on 13 real models (AI-generated, scans, game
assets): all come out manifold and valid.

`face_adjacency` now sorts with a stable radix sort (`radix_order`): same
order as before, 1.3 s -> 0.19 s on a 647k-triangle mesh. Output unchanged.

## 2026-12-02: Laplacian toolkit and hole filling

New in `mesh`:
- `Laplacian` (uniform, exact cotangent, clamped cotangent weights; lumped
  mass), `harmonic_fill` (orders 1-3) and `fair`. Exact cotangent weights
  reproduce linear functions to f32 precision; clamped ones are always
  solvable.
- `fill_holes`: zips slits (merging near-coincident boundary vertices one
  edge apart), then fills each remaining loop after Liepa 2003 (written
  from the paper; US 7,239,313 expired 2024-11-11): minimum-weight
  triangulation (fan for loops over 300 edges), σ-refinement with Delaunay
  flips, thin-plate fairing (order 3 optional: a 46° spherical cap comes out
  1.3 % off instead of 5 %).
- `split_face` on the half-edge mesh; `remove_small_pieces`;
  `remove_unused_vertices`.

On the goddess scan (2.4M triangles, 33,850 holes, 701 specks): specks
removed, 48,997 slit pairs zipped, 3,093 holes filled in about 4 s; it ends
as one closed piece. Without zipping, filling the slits had made 86,000
sliver triangles.

## 2026-12-02: taken from OzoneUV and TileIT (group A)

Copied (OzoneUV and TileIT unchanged): `graph` (min-cut); in `mesh`
feature lines, cross field, copies and symmetry (stack.odin's geometry),
the triangle grid (mirrortransfer.odin's geometry); `spatial` hidden faces;
`bake` (vertex AO, texture colour edges); in `bitmap` Canny, the TIFF/EXR
writer and all of TileIT's image code as `Float_Image`; in `platform` the
Linux/macOS dialogs and `pick_file_dialog`; in `ui` fonts, translations,
right-to-left text, text shaping, spinner and theme files.

Changed on the way: chart-specific code left behind (group C, the UV
engine); environment-variable debugging became `log.debugf`, computed only
when a debug logger listens; the lighting term of the AO is optional (`up`);
translations take the tool's name and built-in languages as settings; the
theme parser fills any struct from a key table. OzoneUV and TileIT selftests
for these parts became unit tests.

## 2026-12-03: file formats from OzoneUV (group B)

`model.Scene` grew into OzoneUV's mesh: it embeds `mesh.Mesh` (`using`) and
adds objects, per-face objects, polygons, OBJ material libraries and
embedded textures. OzoneUV's parallel material lists are one `Material`
(name, base colour, decoded image, texture path, embedded index).

Taken from OzoneUV: the glTF, OBJ, Collada and Alembic readers, the glTF,
OBJ, binary FBX and Alembic writers with their export preparation, polygon
tracking, converter plugins (converters.ini; the paths are settings, not
environment variables), and FBX reading as package `model/fbx` (ufbx), which
registers itself with `model.load`. Lightmap and unwrap-related export
helpers stay with OzoneUV (group C).

Found on the way: build_deps.bat still pointed at the old image/ folder
(fixed). Round trips through OBJ, GLB, glTF and FBX keep objects, names,
materials per face, positions and UVs (tests in model/fbx).

## 2026-12-03: OzoneUV uses `solve`, `graph`, `spatial` and `bake`

OzoneUV's copies are gone: the solver (`sparse`, `cholesky`, `ordering`,
`supernodal`, `cg`), `mincut`, the BVH and seam visibility (`ao.odin`) and
`hidden_faces` / `hidden_borders`. Its `Mesh` now embeds `mesh.Mesh`
(`using mesh: mesh.Mesh`, the same first five fields as before), so `m.mesh`
goes to Aftermath without copying.

- `solve`: OzoneUV's rule of giving each factorization the cores the other
  flattening jobs leave idle stays in OzoneUV (`solverthreads.odin`, setting
  `ch.threads`), as does `OZONE_SOLVER_THREADS`.
- `spatial`: `raycast` and `occluded` share one ray test again, but with
  their own determinant limits, 1e-20 and 1e-12, as in OzoneUV. The copy had
  used 1e-20 for both, which could change `bake.vertex_visibility` (and so
  OzoneUV's results) on tiny triangles.
- `spatial`: `Hidden_Mode`, `HIDDEN_NAMES` and `HIDDEN_SHRINK` are OzoneUV
  settings and went back to it.
- OzoneUV's `OZONE_HIDDENDEBUG` printout is now Aftermath's debug log.

Output unchanged: all 108 golden hashes identical to the baseline, the
self-test passes, and the stress test gives one result for 24 runs.

## 2026-12-03: OzoneUV uses `model`

OzoneUV's readers and writers are gone (glTF, OBJ, FBX, Collada, Alembic,
polygons, converters, export, the image decoder and texture edges); its
`Mesh` is `model.Scene`. Its copies of ufbx and stb_image went with them.

- New: `model.program_name` / `program_note`, the name written into
  exported files (glTF generator, FBX Creator, Alembic application, the OBJ
  comment). The writers had carried OzoneUV's name, except Alembic, which
  said Aftermath. OzoneUV sets "OzoneUV" / "UV unwrapper".
- New: `build_deps.sh` for Linux and macOS (`aftermath_image.a`,
  `aftermath_fbx.a`); OzoneUV's calls it.
- Behaviour, OzoneUV: FBX and Collada files now give every face its
  material, as glTF and OBJ always did. OzoneUV's own FBX and Collada
  readers had kept only materials with a base colour texture for material
  squares, Parts and Texture edges (and none when no material had one).
  Models with several untextured materials can now get a material square,
  a part border or a texture-edge seam per material. None of the golden
  cases changed.
- Behaviour, edge cases: a texture that exists but can't be decoded no
  longer makes the search try the next place; FBX takes the texture image
  from the same file it records for export (OzoneUV looked at the absolute
  path first). Material names in `--weight` now work for every format (they
  did for OBJ only).

Output unchanged on the golden set: all 108 hashes identical, the
self-test passes, the stress test gives one result in 24 runs.

## 2026-12-03: determinism fixes in `mesh`; OzoneUV uses its helpers

- `mesh.cross_field` and `mesh.find_copies` had been copied from OzoneUV
  before its fix of the same day: they iterated maps, whose order depends
  on the map's address, so the field on models with open borders and the
  stacking covariance could differ from run to run. Now in corner and face
  order, as in OzoneUV. Results change only where they used to vary.
- `mesh.cross_field` takes `lambda` (default `FIELD_LAMBDA`).
- OzoneUV's copies are gone: cross field, feature lines, copy finding and
  symmetry borders (stack.odin), the triangle grid (mirrortransfer.odin).
  Its debug printouts for these (OZONE_FIELDDEBUG, OZONE_FLDEBUG,
  OZONE_HIDDENDEBUG) are now Aftermath's debug log: `OZONE_DEBUG=1` shows it.
  `OZONE_FIELD_LAMBDA` still works.
- Checked every remaining loop over a map in Aftermath: each either sorts
  afterwards or doesn't depend on the order.

## 2026-12-03: `uv` (SLIM, polish) and `uv/xatlas`

- New package `uv`: OzoneUV's SLIM (`slim_flatten`, now with a `threads`
  option) and `polish_flat`, with a test (a curved patch flattens without
  flips, the same bits on 1 and 8 threads, polish keeps it valid).
- New package `uv/xatlas`: OzoneUV's xatlas binding with its source copy
  (including OzoneUV's opt-in `incrementalGrowing` patch) and prebuilt
  `lib/xatlas.lib`. The C names lose their prefix (`xatlasAtlas` is
  `xatlas.Atlas`, linked through `link_prefix`). `build_deps.bat` / `.sh`
  build it.
- OzoneUV now has no C libraries of its own: its build_deps scripts call
  Aftermath's.

## 2026-12-03: `uv` types

- `uv.Charts` (flattened charts before packing), `uv.Atlas` (packed
  charts) and `uv.Pack_Options` (resolution, padding, rotation, up axis,
  packer, density, material weights and squares, stack tile), with the
  enums they use (`Up_Axis`, `Packer`, `Material_Squares`, `Stack_Tile`).
- OzoneUV's `Uv_Charts`, `Unwrap_Result` and `Unwrap_Params` embed them
  (`using`) and keep only their own fields. The packer value OzoneUV called
  `.Ozone` is `.Own` (Aftermath's packer); `--packer ozoneuv` is unchanged.

## 2026-12-03: `gpu` (exact rasterising, CPU and Direct3D 11)

- New package `gpu`: OzoneUV's conservative integer rasteriser
  (`raster_tri`, `raster_tris`) and its Direct3D 11 compute twin
  (`gpu_windows.odin`; other systems use the CPU, `gpu_other.odin`). The
  GPU is trusted only after a bit-for-bit check against the CPU, so results
  never depend on the machine. Test: the same bits from `raster_tris` as
  from the CPU alone.
- The environment is the program's business: `gpu.disabled` (a reason
  string) switches the GPU off before first use. OzoneUV sets it from
  `OZONE_GPU=0`, as before.

## 2026-12-03: the packer and measuring move into `uv`

- `uv.pack`: weights per material, then the own packer (`pack_own`: one
  square, tiles at a fixed density, one square per material, stable
  repacks, stacked copies) or xatlas's (`pack_xatlas`). Its pieces are
  public, so a program can add steps of its own: `pack_is_tiled`,
  `pack_tiled`, `pack_untiled`, `chart_weights`, `scale_charts`,
  `pack_into_free_space`, `charts_overlapping`, `pack_estimate_layout`.
- `uv.measure`: Sander's L2 stretch, worst stretch, distorted share,
  stretch per triangle and the seams. Its figures are now `Atlas` fields.
  `measure_even` measures against each chart's intended density.
- Debug output is switched on by the program: `uv.trace_packing`,
  `uv.debug_stack`, `uv.debug_xatlas`. OzoneUV sets them from OZONE_TRACE,
  OZONE_STACKDEBUG and OZONE_PREPACK.
- OzoneUV keeps its box cut (cutting charts that hold the packing back),
  wrapped around `uv.pack_untiled` in its `packing.odin`, and its tile
  check and layout images.
- Test: twelve rectangles pack into the square without touching, keep
  their shape, and give the same bits twice.

## 2026-12-03: LSCM and strip straightening move into `uv`

- `uv.lscm_flatten`: least squares conformal maps on `solve`'s Cholesky,
  one chart at a time, keeping the chart's 3D area.
- `uv.straighten_strips`: long, thin charts (walls, bevels, rims cut open)
  laid out with their long sides on two parallel lines when that adds less
  stretch than the limit (`STRAIGHTEN_LIMIT`, 5%); marks `Charts.straight`
  so the packer keeps them horizontal.
- Both take `threads` (0: all cores); results are the same bits on any
  number. Debug switches: `uv.debug_straighten`, `uv.force_straighten`
  (OzoneUV: OZONE_STRAIGHTDEBUG, OZONE_STRAIGHTFORCE).
- OzoneUV keeps `reflatten_with_lscm` (flattening an unwrap's charts again,
  then packing) and thin wrappers that pass its solver threads.
- Tests: LSCM flattens a leaning wall without flips, keeping its area;
  straightening puts its long sides on lines, the same on 1 thread as on
  all, and leaves a wide flat ring as it is.

## 2026-12-03: chart texture baking moves into `bake`; step 6 done

- `bake.chart_textures`: textures on charts baked into one atlas image
  (each chart's own texture, else the whole model's), grown by the padding.
  Images are `bitmap.Image`. It keeps its own repeating bilinear sampler
  (unlike `bitmap.sample`: no wrapping of the coordinate first, 0..255), so
  OzoneUV's baked textures stay the same bits. No raylib: reading the GUI's
  textures back stays in OzoneUV.
- Test: two triangles, each with its colour, grown by the padding, empty
  elsewhere.

## 2026-12-04: TileIT uses `par` and `bitmap`

- TileIT's own copies of the tiling engine (FFT, Poisson, quilting, repeat
  detection, synthesis, Quick mode, material sets, PNG16, GDI+ decoding)
  and of `parallel_for` are deleted; it calls `bitmap` and `par`. The
  copies were identical apart from the package names, so TileIT's output is
  the same bits (golden run on its test materials: 22 lines, 0 differ).
- Comments: three paper titles had been caught by the `Image` ->
  `Float_Image` rename when the engine was copied ("Periodic plus Smooth
  Image Decomposition", "Image Quilting", "Poisson Image Editing").

## 2026-12-04: `platform` dialogs joined; OzoneUV and TileIT use them (step 7)

- The file dialogs take the filter from the program, in the Windows form
  ("Name\x00*.a;*.b\x00..."), on every system: the built-in `MESH_FILTER`
  and `GLB_FILTER` (OzoneUV's old filters) and the hard-coded list of
  OzoneUV's file types outside Windows are gone. Outside Windows zenity and
  kdialog get one filter per entry, built from that string.
  - For OzoneUV nothing changes on Windows. Outside Windows its open dialog
    now also offers "Meshes" and "Textures (preview)" after the first
    filter (the same as before), and kdialog's save dialog lists its five
    save formats (it had a fixed list of four).
  - `save_file_dialog` takes `filter` and `defext` without defaults.
- OzoneUV's `dialogs.odin`, `dialogs_other.odin`, `args_*.odin` and its
  `exe_dir` are gone; a short `dialogs.odin` keeps its filters and titles
  and passes the raylib window. TileIT's Windows-only `dialogs.odin` is gone
  too, so TileIT now type-checks for macOS (`odin check`; not built, linked or
  run outside Windows, and CI has not run on the monorepo yet).
- `solve/supernodal.odin` imported `core:sys/info` for the AVX check, which
  exists on amd64 only, so `-vet` failed on Apple Silicon (OzoneUV's
  `build.sh release` on macOS). Fixed; every package now type-checks with
  `-vet` for macOS and, apart from Odin's stb libraries (not built on the
  Windows machine), Linux. Not yet built or run there: no CI since the move.

## 2026-12-04: `ui` is the tools' interface; TileIT gets OzoneUV's (step 8)

- `ui` holds what OzoneUV's `theme.odin`, `themefile.odin`, `bidi.odin`,
  `fonts.odin`, `shape.odin` and the generic part of its `menubar.odin`
  were: the theme, the panel widgets and tooltips, theme files and the
  themes folder, fonts, translations, right-to-left text and Devanagari
  shaping, mirrored layout (`layout.odin`) and a menu bar (`menubar.odin`)
  with the shared Theme, Language and Layout items. OzoneUV's copies are
  gone.
- A tool registers its theme at start (`theme_register`): its own struct,
  which starts with `using base: ui.Theme` when it has more colours
  (OzoneUV's seam and view colours), and its built-in Dark and Light theme
  files. `ui.Palette` and `palette_parse` are gone; `theme_parse` reads a
  theme file into the registered struct.
- The settings folder is `settings_dir()` (the tool's name under the user's
  config folder); the language template is `<tool>.pot`, and `.po` headers
  use `X-<Tool>-Name`, `-Font` and `-Direction`.
- OzoneUV: same pictures (19 GUI screenshots without a model pixel-identical
  to before the move; the ones with a model within run-to-run noise), same
  output (golden run 108 lines, 0 differ; stress run). New: tooltips on the
  File and Layout menu items.
- TileIT: OzoneUV's look and feel. Settings panel on the left with sections
  and a tooltip on every control (disabled ones say why); menu bar (File,
  Theme, Language, Layout); Dark (amber on black) and Light themes plus
  theme files; 13 languages; mirrored layout for Arabic and Hebrew; window,
  theme, language and view options kept in `gui.ini`. The command line and
  its output are unchanged (golden run 22 lines, 0 differ).
- `tools/potgen` moved to the repository's root and takes the tool's name and
  several sources, so a template holds the tool's texts and the shared ones
  from `ui`. It also picks up `*_TIPS` lists, `*_TIP` constants, `tip =`
  arguments and `item(...)` menu items, and leaves out `shortcut =` keys.
- GUI checks: `tools/gui_shots.ps1` and `tools/gui_compare.ps1`, with cases in
  `golden/ozoneuv_gui*.txt` and `golden/tileit_gui.txt`. Autotests ignore the
  real mouse pointer (`SetMouseOffset`), so the pictures no longer depend on
  where it rests; OzoneUV's screenshots without a model are the same on
  every run (`golden/ozoneuv-gui-baseline-step8.txt`). TileIT's show timings
  and the tiling result, so they are checked by eye.

## 2026-12-04: OBJ texture paths outside Windows

- `model.relative_to` (the texture path an .mtl or glTF names) made paths
  absolute with `filepath.abs`, which outside Windows asks the system
  (realpath): it fails for a file not written yet, such as the baked chart
  texture, and resolves symbolic links (macOS's /var). The .mtl then named
  the texture by its absolute path. Paths are now made absolute from the
  text alone there; Windows is unchanged. Found by the first CI run of the
  public repository (OzoneUV's selftest, Linux and macOS).

## 2026-12-04: TileIT links on macOS

- TileIT did not link on macOS: it reached Odin's `vendor:stb/image`
  through `bitmap` (Float_Image loading, `image_save_png`,
  `save_image_rgba`), and Odin's macOS stb image libraries and raylib's
  static library both define stb_image's functions (duplicate symbols).
  OzoneUV linked because on macOS it never calls `vendor:stb/image`
  (`png_darwin.odin` writes through raylib).
- Outside Windows `bitmap` now uses its private, all-static stb copy for
  this as well (`stb_other.odin`): `native/aftermath_image.c` gains 8/16-bit
  loading with the file's channel count and a static stb_image_write
  (v1.16, the version Odin ships, in `third_party/stb`). Windows keeps
  `vendor:stb` (`stb_windows.odin`); the committed `aftermath_image.lib` is
  not rebuilt. TileIT's Windows output is unchanged
  (`golden/tileit-baseline-2285bee.txt`: 22 lines, 0 differ).
- On Linux and macOS TileIT now reads JPEGs (Aftermath's copy has JPEG;
  raylib's, which shadowed vendor:stb's before, does not). CI builds and
  runs TileIT on macOS without `continue-on-error`.

## 2026-12-04: `ui` log file, menu clicks, missing letters

- `ui.log_start` (new, `logfile.odin`): raylib's messages go to
  `<settings folder>/<tool>.log`, rewritten at each start, instead of the
  console. OzoneUV and TileIT call it before opening the window. TileIT's
  Windows release is now a GUI program without a console window
  (`tileit.exe`) plus `tileit-cli.exe` for the command line, as OzoneUV's
  already was.
- The panel's raygui controls (buttons, choices, check boxes) are locked
  while the mouse belongs to the menu (`ui_mouse_blocked`): picking a menu
  item no longer also pressed the control below it when the button was
  released.
- `build_ui_font` leaves out letters that no font has instead of asking the
  main font for them (raylib warned: U+FE75, inside the Arabic forms range,
  is not a character). They are drawn as before, as raylib's "?".
- TileIT resets the mouse cursor each frame: without an input picture a
  slider's I-beam stayed after the mouse left the number box.
- `ui.window_fit` (new, `window.odin`): the last session's window size, kept
  a little smaller than the monitor and centred on it. TileIT passed the
  saved size (a maximized window's inside) straight to `InitWindow`, and
  Windows could then place the window off every screen (seen at -32768,
  32767: running, but invisible). OzoneUV and TileIT use it. Log lines
  start with the seconds since the GUI started.

## 2026-12-04: `build_deps.sh` only rebuilds what changed

`build_deps.sh` rebuilds a C library only when it is missing or one of its
sources (or the script) is newer (`force` rebuilds all), and it also builds
Odin's vendor:stb on Linux. OzoneUV's and TileIT's `build.sh` run it before
every build, so no separate step is needed. CI's Windows release step runs
the batch files from bash (cmd did not find Odin there).

## 2026-12-04: isotropic remeshing

New package `remesh` with `isotropic`: remeshes a manifold mesh towards one
edge length (Botsch–Kobbelt: split long edges longest first, collapse short
edges shortest first, flip towards valence 6, relax tangentially and project
back onto the input). Borders, UV seams, material changes and creases are
kept as feature lines; crease lines shorter than `crease_min` target
lengths are dropped as noise. `keep_border` keeps the border's vertices.
UVs, normals and materials are looked up on the input afterwards, per UV
chart, so straightened seams don't smear the texture. Deterministic for any
thread count; `-define:REMESH_CHECK=true` validates the mesh after each
step.

On a 647k-triangle AI-generated character: 13.5 s at the mean edge length
(triangles with an angle under 20°: 11.8 % -> 0.23 %; interior vertices
not of valence 6: 63 % -> 21 %; 99th percentile edge 7.7x -> 1.26x the
median), 3.9 s at three times that (94k triangles).

`spatial`: `closest_point` (BVH nearest point with barycentric weights;
optional facing direction and triangle-group filter) and
`closest_on_triangle`. No tool's output changed.

## 2026-12-04: quad remeshing

New in `remesh`: `quad`, a quad-dominant remesh of one edge length after
Instant Meshes (Jakob et al. 2015). The input is remeshed isotropically at
half the quad size, a hierarchy of vertex graphs is built by merging
neighbour pairs, the orientation field comes from `mesh.cross_field`, the
position field is smoothed coarse to fine, and the quads are extracted from
grid corners. Borders and creases guide both fields; border and crease
vertices are then snapped exactly onto the input's lines and each corner
takes a vertex. Doublets are dissolved, loose specks dropped, the holes
extraction leaves are filled, and a quad whose other diagonal is an edge
already is written as two triangles, so the result is the same mesh
whichever way a file reader cuts the quads. The result is triangles in
pairs with `face_poly`, so OBJ, FBX and Alembic export write quads.
Deterministic for any thread count.

On a 647k-triangle AI-generated character: 9.4 s at four times the mean
edge length, 20.7k quads and 1.9k triangles, closed and manifold, and it
reads back from OBJ unchanged.

`remesh.transfer` takes an optional `face_poly`: each polygon takes one
material and one UV chart, and each of its vertices one UV, so polygons
stay whole on export. Without it the result is as before (isotropic output
unchanged).

`mesh`: `Fill_Options.keep_open` (per vertex: a loop through a marked vertex
stays open) and `Fill_Report.kept_open`. Fill results are unchanged; a
printed `Fill_Report` has the new field.

## 2026-12-04: cross fields on meshes with slivers, quads on many-piece models

`mesh.cross_field`: an edge's smoothness weight is capped at `FIELD_W_MAX`
(1e4; ordinary triangles weigh about 1). A sliver face of near-zero area
gave weights up to 1e20, and conjugate gradients then ran into their
5000-step limit without converging (a residual of 1e8): the field was
noise there and the solve took a minute. Output changes only on meshes
with such slivers. OzoneUV's golden run: 17 of 18 cases unchanged; the
clock (a model with slivers) keeps its charts, seams and stretch, its UVs
within the charts change, and the unwrap takes 22 s instead of 52 s
(the solve: 655 iterations instead of 5000 unconverged).

`remesh.quad`: a hole is filled only if none of its vertices lies within a
quad of the input's border (`Fill_Options.keep_open` now keeps a loop open
if any vertex is marked). On models of many open pieces, border vertices
often stay off the border, and loops along a skirt's hem or a sleeve were
filled with sheets spanning the model.

On an 84k-triangle hand-made game character of 199 pieces (hair cards,
armour plates, open cloth), at a quad size of 0.6 % of its height: 83 s ->
15 s, 27.4k quads and 3.9k triangles, every open border of the input kept.

## 2026-12-04: shells

New in `mesh`: `solidify` (an open surface given thickness: the surface, an
offset copy turned round, and a rim on every border edge; the offset
follows angle-weighted vertex normals and is lengthened where the surface
bends so the walls stay the given distance apart, at most twice), with
`vertex_normals` (angle-weighted) and `signed_volume`. No tool's output
changes. On a 647k-triangle character cut into seven garments (hair,
top, shorts, gloves, boots, an armband, a choker) at 0.2 % of its size:
every piece closed, double walls clean except where a fold is tighter than
the thickness.

## 2026-12-04: factored and screened fills

`mesh.Fill_Solver` (`fill_prepare`, `fill_solve`, `fill_destroy`): the
system of `harmonic_fill` set up and factored once, then solved for any
number of fields; with `screen` > 0 each free vertex is also pulled
towards a target (a screened fill, the weight relative to the system's
diagonal, so it has no units). Alternating solves with moved targets costs
one factorisation. `harmonic_fill` is now prepare + solve, in the same
order of operations: OzoneUV's golden run is unchanged (18 of 18 cases
identical). The tests' `make_sphere` is shared within the package.
