# Aftermath

The shared Odin library under OzoneUV and TileIT. A better
solver, BVH or file reader written for one tool improves all of them.
MIT-licensed. The full design, the rules and the migration plan are in
[DESIGN.md](DESIGN.md).

## Packages

| Package | What |
|---|---|
| `par` | `parallel_for` with fixed chunking (same results on every machine) |
| `solve` | sparse symmetric matrices, nested-dissection ordering, LDLᵀ (simplicial and supernodal, threaded, same bits for any thread count), PCG |
| `mesh` | the shared mesh type, welding, crack closing, normals, face adjacency, connected pieces, extracting faces as a mesh; feature lines and curvature; cross fields; copies of pieces (find_units, find_copies, rigid fit) and mirror symmetry; a triangle grid for nearest-point queries; **repair** (degenerate and duplicate faces, orientation, non-manifold edges and vertices: any soup becomes manifold, with a report); the editable **half-edge mesh** (directed edges: flip, split, collapse, boundary loops, validation); smoothing vertex fields (implicit diffusion); cutting into labelled regions along iso-lines through the triangles; the **Laplacian toolkit** (uniform, exact or clamped cotangent weights, lumped mass; harmonic, biharmonic and triharmonic fills, factored once and solved many times, optionally screened towards targets; `fair`); **hole filling** (zips slits first, then Liepa: minimum-weight triangulation, density-matching refinement, thin-plate fairing); `remove_small_pieces` for specks; **shells** (`solidify`: an open surface given thickness, with rims); a **quality report** (angles, edge lengths, valences, pieces, holes by size); a stable radix sort for edge and face lists |
| `graph` | min s-t cut (Dinic) |
| `bake` | per-vertex ambient occlusion; texture colour edges along mesh edges |
| `spatial` | BVH: ray casts, occlusion tests and closest points (optionally only triangles facing a direction, or of one group); hidden faces (faces lying against another surface) |
| `remesh` | **isotropic remeshing** (Botsch–Kobbelt: split, collapse, flip, relax, project back): even edges and near-equilateral triangles, keeping borders, UV seams, material changes and creases; **quad remeshing** (Instant Meshes style: orientation and position fields, extraction; borders and creases exact, holes filled, quads kept through export as `face_poly`); UVs, normals and materials taken from the input per UV chart |
| `bitmap` | RGBA8 images: decoding (private stb_image copy) and bilinear sampling; Canny edges; TIFF (16-bit) and EXR (half) writers; TileIT's float images (`Float_Image`): loading (16-bit, GDI+ fallback), 16-bit PNG writing, FFT, masked Poisson, quilting, repeat detection, material-set naming, the Quick and Synth tiling modes |
| `model` | `Scene` (mesh + materials, objects, polygons, embedded textures); in: glTF/GLB, OBJ, Collada, Alembic, and through converters.ini (.blend, USD); out: glTF/GLB, OBJ, binary FBX, Alembic, GLB pieces |
| `model/fbx` | FBX in (ufbx); importing it registers .fbx with `model.load` |
| `platform` | native Open / Save dialogs, the UTF-8 command line |
| `ui` | the tools' shared look: a theme each tool registers (`theme_register`: its own struct starting with `Theme`, its Dark and Light theme files), theme files and the themes folder, panel widgets, slider, tooltips, the menu bar with the shared Theme, Language and Layout menus, mirrored layout, 3D orbit view; fonts; translations (gettext .po, `tr`); right-to-left text; OpenType shaping (Devanagari); spinner |

Each package is imported as `import "aftermath:<package>"`.

## Using it from a tool

Build the tool with the collection flag (the tool sits next to this folder):

```
odin build . -collection:aftermath=..\Aftermath -o:speed -vet -strict-style
```

C code is prebuilt in the repository (`bitmap/lib/aftermath_image.lib`), so a
build needs only the Odin compiler. `build_deps.bat` rebuilds it with MSVC
when a third-party source changes.

## Testing

`test.bat` (or `test.sh`) runs every package's tests and compile-checks the
ones without tests yet (`platform`, `ui`). One package alone:

```
odin test solve -collection:aftermath=. -vet -strict-style
```

The determinism tests: `par` and `solve` give the same bits for any thread
count (`solve` on a system big enough to reach its threaded code);
`mesh.split_by_scores` and `model.write_glb` give the same output twice.

## The rules, in short

- Same input, same bits: no thread-count-dependent splits, no map-order
  dependence, only explicitly seeded randomness.
- No package-level mutable state (`ui` is the one exception), no console
  output, errors are returned.
- Every proc that returns memory takes an allocator and has a matching
  destroy.
- Nothing GPL, AGPL or non-commercial goes in, ever. Third-party notices sit
  next to the code that needs them (`bitmap/NOTICES.md`).
- A change that changes a tool's output on purpose goes into
  [CHANGES.md](CHANGES.md).
