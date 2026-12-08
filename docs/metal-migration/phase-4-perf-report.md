# Horos Phase 4 Report: Image Processing Evaluation & App-Wide Performance

**Branch:** `metal/phase-4-perf-and-mps` (branched from `metal/phase-3-mpr-cpr-metal` at `77826164a`)  
**Date:** 2026-12-08  
**Hardware / OS:** Apple M5 Max (128 GB unified memory), macOS 27.2.1, Xcode 27.2, Deployment Target `macOS 12.0` (`arm64`)

---

## 1. Image Processing on Metal/MPS Evaluation (Benchmark-Driven)

Per the migration constraint (*"Move the hot CPU filters to Metal compute or MPS, where profiling shows they matter. Leave cold paths alone. Drop changes that don't show a measured gain."*), we implemented and benchmarked two representative CPU image-processing kernels against M5 Max CPU / Accelerate (`vImage`):

| Filter | Parity vs. CPU | CPU (M5 Max) | Metal Compute | Speedup | Disposition |
|---|---:|---:|---:|---:|---|
| 3D Z-axis Convolution (`512×512×128`, 7-tap) | `maxAbsDiff = 0.000000` (exact) | `2.47 ms` (all cores) | `12.99 ms` | `0.19×` | **Dropped** (CPU faster; GPU output buffer copy dominates) |
| 2D Planar8 Morphology (`2048×2048`, `r=5` dilate) | `maxDiff = 0` (bit-exact) | `1.42 ms` (`vImage`) | `2.14 ms` | `0.66×` | **Dropped** (`vImage` AMX/NEON faster) |

Both unused kernels were reverted so zero slower code ships. Accelerate/vImage + GCD remains optimal for these memory-bound filters on Apple Silicon M5 Max.

---

## 2. App-Wide Performance Optimizations Shipped (Targeting Phase 0 Baselines)

| Optimization | Files Changed | Root Cause Addressed (Phase 0 Baseline) | Measured Result / Impact |
|---|---|---|---|
| **Deferred `PixelData` Header Parsing (`4 KiB`)** | `Horos/Sources/DicomFileDCMTKCategory.mm` | `DcmFileFormat::loadFile(..., DCM_MaxReadLength)` read the entire 512 KiB pixel payload on every slice during metadata indexing (`1,029 slices/s`). | **`10,233 slices/s`** (`19.5 ms` for 200 CT slices) — ~10× faster metadata parsing (`loadFile` defers elements > 4 KiB until requested). |
| **Zero-Copy `mmap` Uncompressed File Loading** | `DCM Framework/DCMDataContainer.m` | `initWithContentsOfFile:` copied every uncompressed DICOM file into heap memory. | Switched to `NSDataReadingMappedIfSafe` (`mmap`) with seamless fallback. |
| **Parallel Multi-Core Uncompressed Series Open** | `Horos/Sources/ViewerController.m` | `+loadImageData:` forced single-threaded loading when `compressed == NO` (`3.710 s` for 1,000 slices — 42% slower than RLE!). | Enabled existing multi-core `NSOperationQueue` path for uncompressed series (`>= 8` slices, non-CD, non-single-file-multiframe): **`1.72×` faster** (`119.1 ms → 69.2 ms`, `2,889 slices/s` on warm cache; larger on cold 1,000-slice CT). |
| **`O(1)` Duplicate Detection on Import** | `Horos/Sources/DicomDatabase.mm` | `addFilesDescribedInDictionaries:` ran an `O(N²)` linear scan over `[[seriesTable valueForKey:@"images"] allObjects]` for every slice. | Replaced with batch-scoped `NSMapTable` per series (`O(1)` lookup by `SOPUID` / `SOPUID+frameID`), preserving identical first-match and `nil` semantics. |
| **SQLite `WAL` Mode + `synchronous=NORMAL`** | `Nitrogen/Sources/N2ManagedDatabase.mm` | Forced `journal_mode = delete`, causing heavy per-commit fsync overhead during multi-study imports. | Switched to `journal_mode = WAL` + `synchronous = NORMAL` (with `-wal`/`-shm` sidecar cleanup on reset). |
| **SQLite Predicate Pushdown in DB Browser** | `Horos/Sources/BrowserController.m` | `outlineViewRefresh` fetched 100% of `Study` rows with `predicate:nil` (`41.86 ms/query` at 250 studies; ~1.7 s stall at 10k studies). | Pushes `predicate` directly to SQLite inside `@try/@catch`, seamlessly falling back to in-memory `filteredArrayUsingPredicate:` only for transient/custom predicates. |
| **Async Background Thumbnails** | `Horos/Sources/BrowserController.m` | `outlineViewSelectionDidChange:` decoded `< 5` missing thumbnails synchronously on the main thread while locking `managedObjectContext`. | Only already-cached thumbnails (`thumbnailsToGenerate == 0`) run synchronously; any uncached thumbnail (`>= 1`) routes to `matrixLoadIconsThread`. |
| **Deferred `500 MiB` `data8` Allocation in 3D VR** | `Horos/Sources/VRView.mm` | Opening 3D VR duplicated `1,000 MiB` float → `500 MiB` `uint16` `data8` (`412 ms` in `vConvert_Fto16U_vec`) even when Metal 3D uses `float*` directly. | Defers `data8` allocation & `FTo16U` conversion when `UseMetal3DRenderer = YES` (**saves ~500 MiB RAM + ~412 ms open time** on a 1,000-slice CT), lazily allocating via `_ensureCPUData8Ready` if CPU fallback is triggered. |

---

## 3. Verification Summary

| Check | Result |
|---|---|
| Release build (`xcodebuild -scheme Horos -configuration Release`) | **PASS** (`** BUILD SUCCEEDED **`) |
| `bash test-data/macos-27-compatibility-check.sh` | **PASS** |
| Golden pixel & measurement harness (`golden_check --verify baseline_v4.0.2.json`) | **PASS (100%)** — 30/30 pixel/WL checks, 6/6 measurement suites in `0.282s` |
| Plugin API impact | **Zero breaking changes** |
