# Third-Party Notices — SJ Cad Custom `occt-wasm` Distribution

SJ Cad distributes a reproducible, patched build of `occt-wasm` (`5.18.6-sjcad.1`) compiled from upstream open-source projects using the patchset under `wasm/patches/`.

## 1. Open CASCADE Technology (OCCT) `V8.0.2` (patched)
- **Upstream Repository:** `https://github.com/andymai/OCCT` (fork of `Open-Cascade-SAS/OCCT` `V8.0.2`, pinned commit `a9620f61e167ebaef90a15d61d25ebe00a6a8720`)
- **License:** `LGPL-2.1-only` WITH `OCCT-exception-1.0` (Open CASCADE Technology Public License Exception)
- **Modifications:** Text patches in `wasm/patches/occt/`:
  - `001-brepfill-filling-g2.patch`: Maps `GeomAbs_C0`/`G1`/`G2` enum values to curve constraint tangential orders `0`/`1`/`2` in `BRepFill_Filling::AddConstraints`.
  - `002-cmake-selective-oz.patch`: Applies `-Oz` to `DataExchange` and `ApplicationFramework` toolkits on Emscripten while preserving `-O3 -msimd128` on `FoundationClasses`, `ModelingData`, and `ModelingAlgorithms`.
  - `003-osd-parallel-bounded-emscripten.patch`: Bounds `OSD_Parallel::NbLogicalProcessors()` on `__EMSCRIPTEN__` to at most `7` logical workers (`6` pthread workers + `1` calling thread) matching the pre-allocated Emscripten pthread pool.
  - `004-bopalgo-pavefiller-indexing-and-parallel.patch`: Indexes `InterfEF` by opposite face in `BOPAlgo_PaveFiller::PerformFF`, parallelizes `PrepareLines3D`/`ApplyTrsf`, adds per-face BVH + `SubShapesOnIn`/full-shape caching in `BOPAlgo_PaveFiller::MakeBlocks`, and reuses `NCollection_IncAllocator` maps in `PostTreatFF` (preserving exact OCCT `BOPAlgo_GlueOff` semantics).
  - `005-bopalgo-shellsplitter-and-buildersolid.patch`: Adds orientation-aware face-edge lookup caching in `BOPAlgo_ShellSplitter` (`fastGetEdgeOff` / `RefineShell`), parallelizes read-only `IsHole` shell classification in `BOPAlgo_BuilderSolid::PerformAreas`, and fast-exits `BOPAlgo_Builder::FillInternalShapes` when no internal shapes exist.
- **LGPL-2.1 Compliance & Relinking:** Full build instructions, pinned upstream commits, and patches to reproduce or relink the OCCT static libraries are provided in `wasm/upstream.json`, `wasm/patches/`, `wasm/scripts/build-local.sh`, and `.github/workflows/build-occt-wasm.yml`.

## 2. `occt-wasm` (`v5.18.6`)
- **Upstream Repository:** `https://github.com/andymai/occt-wasm` (pinned tag `v5.18.6`, commit `b0897c0420c0786ffee89af2e94e4554ce87fef5`)
- **License:** Dual-licensed under `MIT OR Apache-2.0`
- **Modifications:** Text patches in `wasm/patches/facade/`:
  - Drops unused GLTF (`TKDEGLTF`/`TKRWMesh`), OCCT STL (`TKDESTL`), and JS PNG rasterizer (`png.js`) bindings.
  - Fixes `#curvatureDataFromEmbind` unpacking order (`mean`, `gaussian`, `max`, `min`).
  - Adds `xcafAddComponentMatrix`, `xcafAddComponentRef`, `xcafAddDatum`, `xcafAddGeomTolerance`, `xcafGetGeomTolerances`, and `shutdownThreadPool` with clean pthread pool teardown in `Symbol.dispose`.
  - Adds conservative O(E+V) pre-check in `unifyCopy` (avoiding redundant `SharedCopy`/`ShapeUpgrade_UnifySameDomain` when no adjacent coplanar/non-planar faces or collinear/non-linear 2-valent edges exist) and a `mallinfo` stub for Emscripten `-sMALLOC=mimalloc`.

## 3. Emscripten SDK (`5.0.3`) & Binaryen (`wasm-opt`)
- **Upstream:** `https://github.com/emscripten-core/emsdk` (`5.0.3`)
- **License:** Emscripten (`MIT` / `NCSA`), LLVM/Clang (`Apache-2.0 WITH LLVM-exception`), Binaryen (`Apache-2.0`).
