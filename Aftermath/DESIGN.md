# Aftermath: design

Aftermath is the shared Odin library under OzoneUV and TileIT.
Its job is to make improvements **stack**: a faster solver, a better BVH or a
cleaner remesher written for one tool makes every tool better, and a
test catches any change in output that nobody meant.

Status (2026-12-04): OzoneUV and TileIT use Aftermath; §12 has the progress.
Decided so far: the name, the monorepo, MIT, and deterministic output.

At first the code was **copied** from OzoneUV and TileIT, not moved: both tools are
unchanged and don't use Aftermath yet (their QoL work goes on undisturbed).
The packages so far are `par`, `solve`, `mesh`, `spatial`, `bitmap`,
`model`, `platform` and `ui`. Moving OzoneUV and TileIT over (§12) comes
later, one package at a time, with the byte-identical check.

**Two names changed against the plan below:** `io` is called **`model`** and
`image` is called **`bitmap`**. Odin requires package names to be unique in a
build, and `core:io` and `core:image` already exist.

---

## 1. Principles

1. **Same input, same bits.** Results don't depend on the thread count, the
   GPU or the OS. OzoneUV already works this way ("same bits for any thread
   count"), and the library makes it a rule that every package must keep (§5).
2. **No surprises in a tool's output.** Code moves into the library only when
   the tool's output stays byte-identical. A change in output must be meant,
   and it gets recorded (§8).
3. **Small packages, imports only go down.** A tool imports only what it uses.
   C libraries sit in their own leaf packages, so TileIT never links ufbx.
4. **A plain library.** No global state, no console output, no GUI except in
   `ui/`. Anything in it must also work inside `ozoneuv.dll`.
5. **Pure Odin first.** C goes in only where it already exists (xatlas, ufbx,
   stb) or where rewriting it would gain nothing. Nothing GPL, AGPL or
   non-commercial goes in, ever.
6. **Move code in when it's needed, not all at once.** Code moves into
   Aftermath when a second tool needs it, or when a package exists only
   because the move made sense on its own (§12).

## 2. Repository: the monorepo

```
(repository root)/           one git repository
  .github/workflows/          one CI: library tests + every tool, 3 OSes
  Aftermath/                  the library (this file)
  Ozone/                      OzoneUV (history imported from Ozone/.git)
  TileIT/                     TileIT  (history imported from TileIT/tileit/.git, moved up one level)
  golden/                     recorded output hashes per tool (small, committed)
  tools/                      golden runner, release helpers
```

- **History is kept.** Each existing repository is imported with its full
  history under its folder (§12, step 0).
- **Releases are tagged per tool:** `ozoneuv-v1.3`, `tileit-v1.1`.
  Aftermath has no version of its own. Its version is the commit, and `Aftermath/CHANGES.md` records what changed.
- **Large assets stay local and untracked**, as they are now (Ozone
  `test_assets/` is 2.1 GB, TileIT `test_materials/` is 476 MB). §7 says how
  tests work with that.
- **Every tool builds with**
  `-collection:aftermath=../Aftermath`, and imports read
  `import "aftermath:solve"`.

## 3. Packages

Each folder is one Odin package. Arrows show imports, which only go down (Odin
refuses import cycles anyway).

```
              ui ───────────────┐            (raylib, raygui: the only GUI package)
               │                │
   model ── model/fbx (ufbx)  platform         (dialogs, args)
    │                           │
   uv ── uv/xatlas            bake ─── gpu   (D3D11 on Windows, CPU elsewhere, same result)
    │                           │
    └──────── mesh ─────────────┤
               │                │
     spatial  graph  solve   bitmap
         └──────┴──┬───┴────────┘
                   par                       (deterministic parallel_for, threads policy)
```

| Package | Holds | Comes from |
|---|---|---|
| `par` | `parallel_for` with fixed chunking, thread-count option, per-chunk seeds | TileIT `parallel.odin`, the thread handling scattered in Ozone (`supernodal`, `ordering`, `ao`, `cut`, `packer`) |
| `solve` | sparse symmetric matrices, nested-dissection / AMD ordering, LDLᵀ (simplicial and supernodal), PCG | Ozone `sparse`, `ordering`, `cholesky`, `supernodal`, `cg`, `solver_test` |
| `graph` | min s-t cut (Dinic), later multi-label alpha-expansion | Ozone `mincut` |
| `spatial` | BVH, ray cast, closest point, generalised winding number | the BVH code inside Ozone `mesh`, `ao`, `hidden`, `brush` (gathered into one) |
| `bitmap` | float/8/16-bit buffers, PNG16 writer, FFT, Poisson on grids, quilting, sibling-map (material set) detection | TileIT `png16`, `fft`, `poisson`, `quilt`, `material` |
| `mesh` | the mesh type, welding, adjacency, normals, curvature, feature lines, isoline cut, isotropic remesh, hole fill, mirror transfer | Ozone `mesh` (type and welding only), `featurelines`, `quads`, `mirrortransfer` |
| `uv` | LSCM, SLIM, polish, straighten, packer, layout raster; `uv/xatlas` binding | Ozone `lscm`, `slim`, `polish`, `straighten`, `pack`, `packer`, `raster`, `layout`, `xatlas` |
| `bake` | texture transfer between meshes, AO, edge dilation, surface Poisson fill | Ozone `texbake` (without raylib), `ao`, `texedges` |
| `gpu` | the exact-result GPU rasteriser with its CPU twin | Ozone `gpu`, `gpu_other` |
| `model` | OBJ, glTF/GLB, DAE in and out, scene metadata (objects, materials); `model/fbx` | Ozone `mesh` (loaders), `gltf`, `dae`, `export`, `exportmeta`, `fbx`, `converters` |
| `platform` | file dialogs, UTF-8 command line, native image decode (GDI+, stb copy) | `dialogs*` (both tools, already 57 lines apart), Ozone `args_*`, TileIT `winimage*`, Ozone `native/ozone_image.c` |
| `ui` | theme engine (ini palettes), widgets (own slider, value box), layout helpers, 3D viewport, mesh brush | Ozone `theme`, `themefile`, `guiprefs`, `brush`, the generic part of `gui`; TileIT `theme` |

**Stays in the tools:** whatever makes a tool what it is. That means Ozone's
seam logic (`cut`, `boxcut`, `symseams`, `seammarks`, `parts`, `plates`,
`bars`, `corners`, `hidden`, `stack`, `crossfield`, `unwrap`, `chartedit`,
`hostapi`) and TileIT's `tile`, `synth`, `repeat`. A tool's code can graduate into
Aftermath later, when a second tool needs it.

### The mesh type is the hard part

Ozone's `Mesh` mixes geometry (`positions`, `indices`, per-corner
`normals`/`uvs`) with file and export data (`images`, `objects`,
`materials`, `material_names`, `face_poly`). The split:

- `mesh.Mesh`: geometry only. `[3]f32` positions are kept as Ozone has them,
  so the output stays byte-identical. Solvers keep computing in `f64`.
- `io.Scene`: everything a file brings besides geometry. It holds the
  `mesh.Mesh` and keeps per-face indices into its own tables.
- Tool-specific data (seam flags, labels, chart ids) lives in the tool, as
  parallel arrays indexed by face or vertex, not as fields added to
  `mesh.Mesh`.

## 4. API rules

Code review checks these:

- **No package-level mutable state** (one exception: `ui`, which is
  immediate-mode and runs on the GUI thread only, keeps the palette, the font
  and the slider being dragged in package variables). Settings arrive in an options struct whose
  zero value is the sensible default (`solve.Options{}`). Example to fix while
  moving: Ozone's `solver_threads_override` becomes `Options.threads`; the
  `OZONE_SOLVER_THREADS` environment variable is read in the tool, not the
  library.
- **Memory ownership is explicit.** Every proc that returns memory takes
  `allocator := context.allocator` and has a matching `destroy` / `delete_*`.
  Scratch memory goes in `context.temp_allocator` and is never returned. The
  library never frees temp memory itself: the caller decides when.
- **Errors are returned.** Use `(T, Error)` with `or_return`. Each package has
  one `Error` enum or union. No `panic` on bad input; `assert` is only for
  internal invariants (release builds use `-disable-assert`).
- **No console output.** Diagnostics go through `context.logger`
  (`core:log`); the tool decides where they go. Debug switches that read
  environment variables (Ozone `debug.odin`) stay in the tool.
- **Long work can be stopped and shows progress.** Every proc that can take
  more than about 100 ms accepts `^Task` (a cancel flag that is polled, plus an
  optional progress callback). The GUIs rerun jobs when a slider is released,
  and the old run has to stop.
- **The public surface is small and documented.** `@(private)` and
  `@(private="file")` are used freely. Every public proc and type has a doc
  comment that names units, ownership and what is deterministic.
- **Style:** OzoneUV's existing conventions (`snake_case` procs, `Ada_Case`
  types, comments that say what the code is for, with references to the
  papers), and every build uses `-vet -strict-style`.
- **One Odin version for everything.** It's pinned in CI (today
  `dev-2026-10`, commit 84bc3fc) and updated in one commit that also checks
  that all golden hashes are unchanged.

## 5. The determinism contract

These hold in every package and on every OS:

1. Work is split in a way that depends only on the problem size, never on the
   thread count (`par.parallel_for` does it this way).
2. Sums across chunks are combined in a fixed order: chunk 0, 1, 2…
3. No result depends on the order a map is iterated in. Sort keys first, or use
   arrays.
4. Random numbers come only from explicitly seeded generators, one seed per
   chunk. No time, address or `rand` default seeds.
5. A GPU path must give the CPU's bits exactly (as Ozone `gpu.odin` does), or
   it doesn't ship.
6. Floating point: no `-ffast-math`-style flags. A SIMD variant must give the
   same bits as the scalar code (Ozone already handles AVX this way for the
   supernodal factor), or it's chosen once per build, never at run time per
   machine.

Every package has a test that runs its work with 1 thread and with 8 threads
and compares hashes.

## 6. Building

- Library packages are built only as part of a tool. There's no separate
  library binary.
- **C libraries live in the package that uses them,** prebuilt for Windows
  (`Aftermath/io/fbx/lib/ufbx.lib`, `Aftermath/uv/xatlas/lib/xatlas.lib`,
  `Aftermath/platform/lib/aftermath_image.lib`) and rebuilt by one
  `Aftermath/build_deps.bat` / `build_deps.sh`. Contributors on Windows still
  need only the Odin compiler.
- The tools' build scripts keep their current flags (`-o:speed`,
  `-disable-assert -vet`, `/DEBUG:NONE /OPT:REF /OPT:ICF`) and add the
  collection flag.
- `ozoneuv.dll` keeps working the way it does now: the DLL package never
  reaches `ui`, so no raylib gets linked.

## 7. Testing

Four levels, from fastest to slowest:

| Level | What | Runs |
|---|---|---|
| Unit | `@(test)` procs per package: `odin test Aftermath/solve -collection:aftermath=Aftermath` | every commit, CI on 3 OSes |
| Determinism | per package, 1 vs 8 threads, hashes equal (§5) | every commit, CI |
| Tool selftest | each tool's `--selftest`, as today | every commit, CI |
| Golden | each tool's CLI on the shared corpus; the output hashes are compared with `golden/<tool>.txt` | **locally** before a library change is merged (the corpus is 2.5 GB and not in git); CI runs a small committed corpus |

- **Corpus manifest.** `golden/corpus.txt` lists each asset by path and
  SHA-256 (`waifu026.glb`, the dog, the teapot, TileIT's materials…), so
  everyone knows exactly which files the hashes belong to.
- **Small CI corpus.** Procedural meshes (built by the tests themselves) plus
  a few small models with clear licences, committed under `golden/ci/`.
- **Speed.** The golden runner also records times (`waifu026 131 s → 44 s`
  style). A slowdown above 10 % is reported, not failed.

## 8. When output changes

This is how stacking happens: a library change changes a tool's output on
purpose. The rule:

1. The golden runner shows which tools and which assets changed.
2. The same commit updates `golden/*.txt` and adds an entry to
   `Aftermath/CHANGES.md`: what changed, why, which tools are affected,
   before/after numbers (stretch, seam length, time…).
3. A change nobody meant is a bug. The commit that causes it doesn't land.

Each package also keeps a `decisions.md` (the Ozone `docs/decisions.md`
style): what was chosen and why, what was tried and dropped.

## 9. Licences

- **Aftermath is MIT, like the tools.**
- Each package with third-party code has a `NOTICES.md`. A tool's release
  script merges the notices of the packages it actually uses into its
  `THIRD_PARTY_NOTICES.md`.
- Allowed: MIT, BSD, Apache-2.0, zlib, public domain, CC0, CC-BY (data). Not
  allowed: GPL, LGPL (static linking), AGPL, MPL code copied in, and anything
  non-commercial. Reference code with a bad licence (CGAL, libigl's MPL parts,
  PatchMatch) can be read for ideas, but nothing is copied.

## 10. UI and themes

- `ui` holds the theme engine (Ozone's ini theme files, generalised), the
  shared widgets and the layout helpers.
- Each tool supplies its default palette and can be re-themed with a
  `theme.ini`:
  - **OzoneUV:** blue on near-black (`#64B9FF` text)
  - **TileIT:** amber on black (`#FFB000`)
- The font, row height and control sizes are shared, so the tools look like
  one family.

## 11. Documentation

- `Aftermath/README.md`: what's in it, how to build and test, the rules from
  §4 and §5 in short form.
- One `README.md` per package: what it does, entry points, papers, a minimal
  example.
- `decisions.md` per package (§8) and `CHANGES.md` for the library as a whole.

## 12. Migration plan

Progress: step 0 done (2026-12-02; TileIT imported 2026-12-03 with its one
commit, its old `.git` in `backup/TileIT.git`; golden run:
`tools/golden_tileit.ps1`, baseline `golden/tileit-baseline-2285bee.txt`). TileIT uses `par` and
`bitmap`'s tiling engine (2026-12-04): its own copies are gone. OzoneUV uses
`solve`, `graph`, `spatial` and the visibility part of `bake` (steps 2-4,
2026-12-03) and `model` (step 5, 2026-12-03: its `Mesh` is `model.Scene`).
Its mesh helpers (cross field, feature lines, copies, triangle grid) are
`mesh`'s. Step 6 done (2026-12-03): `uv` has LSCM, SLIM, polish, straightening, the packer,
measuring, `uv/xatlas` and the shared types (`Charts`, `Atlas`,
`Pack_Options`), which OzoneUV embeds; `gpu` has the exact rasteriser; `bake`
has chart texture baking (without raylib). OzoneUV keeps its cutting, box cut,
stacking and the pipeline around them. Step 7 done (2026-12-04): TileIT's
image code is `bitmap`'s, and both tools use `platform`'s dialogs and command
line. Step 8 done (2026-12-04): OzoneUV and TileIT use `ui` for the theme,
the panel, tooltips, the menu bar (Theme, Language and Layout are shared),
fonts, translations and right-to-left layout; each registers its own theme
struct and palette. OzoneUV looks the same (GUI screenshots, `tools/gui_shots.ps1`,
identical to before the move) and TileIT gained OzoneUV's menus, themes, languages
and tooltips. The migration is complete.

Each step is one commit (or a few). After each, every tool builds, its selftest
passes and its golden hashes are unchanged.

**Before starting:** both repositories have uncommitted changes (Ozone: CI,
README, density docs, GUI; TileIT: README, main, material, repeat, tile). They
have to be committed or set aside first.

0. **Create the monorepo.**
   - Make a new repository in the folder that holds `Ozone/` and `TileIT/`.
   - Import Ozone's history under `Ozone/` and TileIT's history under
     `TileIT/`, rewriting the paths into the subfolder
     (`git filter-repo --to-subdirectory-filter`, or `git subtree add`), then
     merge with `--allow-unrelated-histories`.
   - Move TileIT's files up from `TileIT/tileit/`.
   - Merge both `.gitignore` files into the root one, keeping all local assets
     ignored.
   - Move CI to the root.
   - Keep the old `.git` folders as a backup until the new history is
     checked.
1. **`par`:** TileIT `parallel.odin` → `Aftermath/par`. TileIT switches over.
   Ozone keeps its own threads for now.
2. **`solve`:** the five solver files and their tests. Ozone switches over;
   `solver_threads_override` becomes an option. TileIT's `poisson` gets the
   sparse solver here only if its output stays identical. Otherwise that waits
   for a deliberate change (§8).
3. **`graph`:** `mincut`.
4. **`spatial`:** gather the BVH code from Ozone into one package. Ozone uses
   it everywhere.
5. **`mesh` + `io`:** split `Mesh` (§3), move loaders and exporters, `io/fbx`.
   This is the biggest step; it may take several commits.
6. **`uv`, `bake`, `gpu`:** move the flattening, packing and baking code;
   `texbake` loses its raylib dependency.
7. **`image`, `platform`:** TileIT's image code; join the two `dialogs`
   versions.
8. **`ui`:** the theme engine and widgets last, after the two themes are
   reconciled.

Steps 1–4 can start right away.

### What changed while copying (2026-12-01)

These matter when OzoneUV switches over, because its output must stay
byte-identical:

- **`solve`:** no global thread settings any more. `OZONE_SOLVER_THREADS`, the
  `solver_busy` count and `solver_set_threads` are gone; every factorization
  has its own `Cholesky.threads` (0: one per core). When OzoneUV switches
  over, it sets `ch.threads` to the cores its other flattening jobs leave
  idle, as `solver_busy` did. The supernodal factor's
  update matrices (`fronts`) now always use the heap allocator, because they
  are made on one thread and freed on another. Before, they used whatever
  `context.allocator` each thread had. The numbers are unchanged; the 1-vs-8
  thread test checks the bits.
- **`mesh.Mesh`** keeps geometry only (positions, indices, per-corner normals
  and UVs, per-face material). UVs keep OzoneUV's convention: v = 0 at the
  bottom of the image.
- **`model`:** OzoneUV's readers and writers, with its three material lists
  (`images`, `material_names`, `face_mat`) as one `materials` list that
  `face_material` indexes. The GLB writer is new.
- **`spatial`:** OzoneUV's BVH from `ao.odin`, with the ray test shared by
  `raycast` and `occluded`.
- **`ui`:** OzoneUV's panel widgets and slider without translations; the
  palette is passed in (`ui.Palette`).
- **`platform`:** the dialogs take the window handle as a parameter, so the
  package doesn't import raylib.

## 13. Open questions

- **Folder names:** keep `Ozone/` (the product is OzoneUV) as it is? A rename would mean changing paths in the docs.
- **`TileIT/UnwrapIT-design.md`** is the research that led to OzoneUV. Move it
  into `Ozone/docs/`?
