[![build](https://github.com/LaguzEntertainment/Aftermath/actions/workflows/build.yml/badge.svg)](https://github.com/LaguzEntertainment/Aftermath/actions/workflows/build.yml)

# Aftermath, OzoneUV, TileIT and Adsorption

Tools for game artists, written in [Odin](https://odin-lang.org), and the
library they share. Each tool is a single executable with no runtime
dependencies.

| Folder | What |
|---|---|
| [`Ozone/`](Ozone/README.md) | **OzoneUV**: a UV unwrapper. Drop a mesh in, press Unwrap, check the seams and the charts, save. **Important**: Seams from other tools: OzoneUV shows the seams of files whose UVs are cut along them. Tools that only mark seams as edge flags (such as Blender) don't put them in exported files, so unwrap before exporting to keep them. We're currently working on a solution to this problem...|
| [`TileIT/`](TileIT/README.md) | **TileIT**: turns a texture or a whole material set into a seamlessly tiling one. |
| [`Adsorption/`](Adsorption/README.md) | **Adsorption**: packs greyscale maps into the R, G, B and A channels of one texture (ORM, Unity mask map, colour + roughness, your own presets), one material or a whole folder at a time. |
| [`Aftermath/`](Aftermath/README.md) | **Aftermath**: the shared library (solvers, BVH, meshes, model files, UV flattening and packing, images, the interface). Its [DESIGN.md](Aftermath/DESIGN.md) has the rules. |

The tools share one look (themes, 13 languages, 14 with Korean in Adsorption,
tooltips everywhere) through
Aftermath's `ui` package.


## Building

Each tool builds from its own folder and finds the library with
`-collection:aftermath=../Aftermath`; the folders' READMEs have the steps,
and [Ozone/BUILD_INSTRUCTIONS.md](Ozone/BUILD_INSTRUCTIONS.md) covers Linux
and macOS. CI ([build.yml](.github/workflows/build.yml)) builds and tests
all three tools on Windows, Linux and macOS.

## Repository tools

- `tools/potgen`: makes a tool's translation template (`lang/*.pot`).
- `tools/golden.ps1`, `tools/golden_tileit.ps1`, `tools/stress.ps1`: check
  that a change keeps the tools' output the same bits. They run on test
  models and textures that are not in the repository; `golden/` holds the
  cases and the expected hashes (the ones on `Ozone/samples` work for
  everyone).
- `tools/gui_shots.ps1`, `tools/gui_compare.ps1`: screenshots of the
  interface, compared between two builds.

## History

OzoneUV and TileIT used to live in their own repositories
([sloppatech/OzoneUV](https://github.com/sloppatech/OzoneUV),
[sloppatech/TileIT](https://github.com/sloppatech/TileIT)); earlier
releases are still there.

## License

MIT, for each of the four (`*/LICENSE`). Third-party code keeps its own
license (xatlas, ufbx, stb: in `Aftermath/*/third_party`, listed in
`Ozone/THIRD_PARTY_NOTICES.md`, `TileIT/THIRD_PARTY_NOTICES.md` and
`Adsorption/THIRD_PARTY_NOTICES.md`).
