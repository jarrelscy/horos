# Horos Phase 3 Report: MPR, CPR & Reslicing as Metal Compute

**Branch:** `metal/phase-3-mpr-cpr-metal` (branched from `metal/phase-2-metal-2d-3d` at `7a4f8481c`)  
**Date:** 2026-12-08  
**Hardware / OS:** Apple M5 Max (128 GB unified memory), macOS 27.2.1, Xcode 27.2, Deployment Target `macOS 12.0` (`arm64`)

---

## 1. What Moved to Metal Compute vs. Kept on CPU (Benchmark-Driven)

### Moved to Native Metal Compute (Measured Speedup + Verified Parity)
- **Metal Compute Engine (`Horos/Sources/Metal/HorosMetalCompute.{h,mm}` + `HorosMetalShaders.metal` + `HorosMetalContext.{h,mm}`):**
  - Pure Objective-C public header (`HorosMetalCompute.h`, zero `<Metal/Metal.h>` or `<simd/simd.h>` imports so `-ffast-math` callers stay unaffected).
  - Thread-safe (`std::mutex`) cached volume `MTLBuffer` management for zero-reupload interactive CPR scrubbing across 512 MB+ CT volumes.
  - Gated by `UseMetalComputeReslice` (`@YES` by default in `DefaultsOsiriX.m`; instant CPU fallback when `NO` or `HOROS_DISABLE_METAL_COMPUTE=1`).
- **Curved Planar Reformation (`CPRStraightenedOperation.m`, `CPRStretchedOperation.m`, `CPRObliqueSliceOperation.m`, `CPRProjectionOperation.m`):**
  - **Fused fill + slab projection kernel (`cpr_fill_and_project_kernel`)**: resamples the 3D volume (Linear, Nearest-Neighbor, or 4×4×4 Catmull-Rom Cubic — matching `CPRVolumeData.h`'s exact bounds and weights) AND reduces along the slab depth axis (`MIP`, `MinIP`, `Mean`) in GPU registers in a single pass, eliminating intermediate `(W × H × D)` slab allocations and dozens of `CPRHorizontalFillOperation` CPU threads.
  - **Standalone slab projection kernel (`cpr_project_slab_kernel`)**: accelerates `CPRProjectionOperation` for pre-filled 3D slabs.
- **Blended / Fused Oblique MPR (`VRView.mm`):**
  - Primary Oblique MPR (`MPRController.hiddenVRController` → `VRView -render` & `-imageInFullDepthWidth:`) already ran on Metal via Phase 2 `HorosMetal3DRenderer`.
  - Phase 3 extends `VRView -renderBlendedVolume` and `-imageInFullDepthWidth:height:isRGB:blendingView:YES` to also execute fused/blended oblique MPR on `HorosMetal3DRenderer` (with automatic fallback to CPU VTK if the blending volume is unavailable).

### Evaluated and Intentionally Kept on CPU (Per Measurement Rule)
Per the migration constraint (*"Measure every change again against the baseline, and drop changes that don't show a measured gain"*), we implemented, verified, and benchmarked two additional kernels against the Apple M5 Max CPU and **dropped their call-site hooks** because GPU dispatch + buffer copyback was slower than native M5 Max CPU execution:
- **Orthogonal MPR (`OrthogonalReslice.m`):** `mpr_ortho_reslice_kernel` achieved bit-exact parity (`0.000000` diff), but copying a 16-slice `512×512` sagittal slab back from GPU took `1.70 ms` vs. `1.20 ms` (`0.70×`) on M5 Max CPU unified memory. Kept on CPU.
- **Per-slice Gantry-Tilt (`ITKTransform.mm +reorient2Dimage:`):** Single-slice `512×512` dispatch took `0.33 ms` on Metal vs. `0.29 ms` (`0.88×`) in `ITKTransform` due to per-slice command-buffer synchronization overhead. Kept on CPU.

---

## 2. Parity & Measurement Verification

### 2.1 Golden Measurement Harness (`golden_check --verify baseline_v4.0.2.json`)
- **Result:** **100% PASS** — 30/30 pixel & WL checks, 6/6 multi-slice measurement suites matched in `0.285s`.

### 2.2 CPR Compute Parity vs. `CPRVolumeData` CPU Inline Reference (`verify_metal_compute`)

| CPR Mode (`128×128×8` curved slab over `128×128×64` CT) | Max Abs Diff (HU) | Tolerance (HU) | Status |
|---|---:|---:|---|
| CPR Linear + MIP | `0.000122` | `0.0010` | **PASS** |
| CPR Linear + MinIP | `0.000122` | `0.0010` | **PASS** |
| CPR Linear + Mean | `0.000183` | `0.0010` | **PASS** |
| CPR Nearest + MIP | **`0.000000`** | `0.0000` | **PASS (bit-exact)** |
| CPR Cubic (Catmull-Rom) + MIP | `0.000183` | `0.0020` | **PASS** |
| CPR Cubic (Catmull-Rom) + Mean | `0.000183` | `0.0020` | **PASS** |
| CPR Linear Full Slab (`ProjectionModeNone`) | `0.000183` | `0.0010` | **PASS** |

---

## 3. Performance Benchmarks (`512×512×512` CT Volume, 512 MB Float, Apple M5 Max)

| Operation | CPU (All Cores) | Metal Compute (Phase 3) | Speedup | Disposition |
|---|---:|---:|---:|---|
| **CPR Linear + MIP (`512×512×16` slab)** | `1.72 – 1.96 ms` | **`0.62 – 0.68 ms`** | **2.78× – 2.87×** | **Shipped (Default ON)** |
| **CPR Cubic + MIP (`512×512×16` slab)** | `7.98 – 8.69 ms` | **`2.32 – 2.42 ms`** | **3.44× – 3.60×** | **Shipped (Default ON)** |
| **Oblique MPR (Primary & Blended, `512³`)** | `6.18 – 29.71 ms` | **`3.65 – 6.65 ms`** | **1.69× – 4.47×** | **Shipped (Default ON)** |
| Orthogonal Sagittal (`512×512×16`) | `1.20 ms` | `1.70 ms` | `0.70×` | **Dropped (CPU faster)** |
| Single-slice Gantry-Tilt (`512×512`) | `0.29 ms` | `0.33 ms` | `0.88×` | **Dropped (CPU faster)** |

---

## 4. Plugin API Impact & Risks

- **Plugin API impact:** **Zero breaking changes.** `HorosMetalCompute.h` is pure Objective-C (no Metal/SIMD headers); all `CPR*Operation` and `VRView` public selectors remain unchanged.
- **Fallback:** Setting `UseMetalComputeReslice` to `NO` (or `HOROS_DISABLE_METAL_COMPUTE=1`) instantly reverts all CPR operations to the original `CPRHorizontalFillOperation` + `CPRProjectionOperation` CPU paths.
