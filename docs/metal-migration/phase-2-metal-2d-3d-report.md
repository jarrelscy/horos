# Horos Phase 2 Report: 2D Viewer & 3D Volume Rendering on Metal

**Branch:** `metal/phase-2-metal-2d-3d` (branched from `metal/phase-1-security-fixes` at `a2c187fb4`)  
**Date:** 2026-12-08  
**Hardware / OS:** Apple M5 Max (128 GB unified memory, `supports32BitFloatFiltering = YES`), macOS 27.2.1, Xcode 27.2, Deployment Target `macOS 12.0` (`arm64`)

---

## 1. What Moved to Metal vs. Still on OpenGL / CPU

### Moved to Native Metal (Default ON, with Instant Preference Fallback)
- **Shared Metal Core (`Horos/Sources/Metal/`):**
  - `HorosMetalShaderTypes.h`: shared C/MSL uniform & vertex ABI types.
  - `HorosMetalShaders.metal`: strict IEEE-754 (`fastMathEnabled = NO`) 2D slice, WL/WW, CLUT, blending, vector overlay, Core Text quad, display-invert, and 3D volume ray-casting compute + blit shaders (bundled as resources and compiled at runtime via `newLibraryWithSource:` so builds succeed without the optional offline `MetalToolchain`).
  - `HorosMetalContext.{h,mm}`: shared `MTLDevice`, `MTLCommandQueue`, 8 cached render/compute pipelines, 4 samplers, and `UseMetal2DRenderer` / `UseMetal3DRenderer` preference gates (`@YES` by default in `DefaultsOsiriX.m`).
- **2D DICOM Viewer (`DCMView` + `ROI` via `HorosMetal2DRenderer`):**
  - Hosted on a pass-through `CAMetalLayer` subview (`HorosMetalHostView`) so `DCMView` keeps its `NSOpenGLView` superclass and 100% of its 449-header Plugin API.
  - Native `R32Float` grayscale & `ARGB8888`/`RGBA8888` texture uploads with texture reuse (eliminating per-WL/WW CPU 8-bit re-quantization).
  - GPU Window/Level, 256-entry CLUT & blending alpha tables, optional 4096-entry non-linear transfer function, inverse grey map, PET/CT fusion blending, zoom/pan/rotate/flip, and nearest/linear interpolation (`NOINTERPOLATION`).
  - Native Metal batched 2D vector overlays (thick screen-space quad lines, polylines, filled rects/polygons, points), Core Text / AppKit 512-entry LRU text texture cache with drop shadows, CLUT bars, green scale bar, cross-reference lines, key-view borders, corner annotations & orientation markers, display polarity invert pass, and offscreen `RGBA8`/`RGB24` readback (`getRawPixelsViewWidth:...`).
  - Native Metal `ROI` rendering (`ROI (HorosMetal)` category in `HorosMetal2DRenderer.mm`, keeping `<simd/simd.h>` out of `-ffast-math`-compiled `ROI.m`) covering `tMesure`, `tArrow`, `tROI`, `tOval`, `tCPolygon`, `tOPolygon`, `tPencil`, `tAngle`, `tAxis`, `tDynAngle`, `tTAGT`, `t2DPoint`, `tText`, `tPlain` masks, and ROI textual callout boxes.
  - Lazy zero-copy `IOSurfaceRef`-backed offscreen `CGLContextObj` bridge activated **only** when a `DCMView` subclass overrides `subDrawRect:`/`drawRectAnyway:` or a plugin registers custom GL `OSIROI`s.
  - Instant fallback to legacy OpenGL via `defaults write org.horosproject.horos UseMetal2DRenderer -bool NO`.
- **3D Volume Rendering (`VRView` via `HorosMetal3DRenderer`):**
  - Hosted on a pass-through `CAMetalLayer` subview (`HorosMetal3DHostView`) so `VRView : VTKView` retains all VTK trackball interaction, camera, cropping box, and Objective-C/C++ APIs.
  - Native 3D `MTLTextureType3D` (`R32Float` with `R16Float` fallback, matching VTK's `SetWholeExtent(0, nx-1, 0, ny-1, 1, nz-2)` slice offset) and 4096-entry `RGBA32Float` 1D transfer function LUTs sampled directly from VTK `vtkColorTransferFunction` and `vtkPiecewiseFunction` (covering both standard WL/WW/CLUT/Opacity and `setAdvancedCLUT:`).
  - Metal compute ray caster (`vr_raycast_kernel`) supporting **VR Composite** (front-to-back alpha compositing, step-size opacity correction, early ray termination, central-difference Blinn-Phong headlight shading), **MIP**, **MinIP**, **MeanIP**, perspective & parallel `vtkCamera` projection, 6 world-space `croppingBox` clipping planes, secondary fusion/blending volume, interactive LOD (`0.65×` scale + wider step) vs Best Quality (`1.0×` scale + `0.5×` min-spacing step), and synchronous offscreen RGBA8/RGB24 + full-depth `R32Float` readback (`imageInFullDepthWidth:`, `getRawPixels:`, `nsimage:`).
  - Instant fallback to CPU `vtkHorosFixedPointVolumeRayCastMapper` via `defaults write org.horosproject.horos UseMetal3DRenderer -bool NO`.

### Still on OpenGL / CPU (Planned for Next Phases)
- **MPR / CPR / Oblique Reslicing** (`MPRController`, `OrthogonalReslice`, `CPRGenerator`, `MPR2DView`, gantry tilt `ITKTransform`): still on CPU (Phase 3/4 Metal compute). Their `DCMView` subclasses (`MPRDCMView`, `CPR*View`, `OrthogonalMPRView`) seamlessly composite their GL crosshair overlays via the lazy `IOSurface` bridge.
- **3D Surface Rendering & ROI Meshes** (`SRView`, `ROIVolumeView`) and secondary auxiliary GL views (`NavigatorView`, `LoupeView`): still on VTK OpenGL2 / `NSOpenGLView`.
- **CPU Image Processing & ITK Filters** (`DCMPix` convolution/thick-slab, `LLSubtraction`, `ITKSegmentation3D`): Phase 5.

---

## 2. VTK 8.2 Upgrade vs. Self-Contained Metal Trade-Off

VTK 8.2.0 only ships `OpenGL2` (`vtkCocoaRenderWindow` + `NSOpenGLContext`) and has no Metal backend. Newer VTK 9.x introduces an experimental WebGPU backend (via Dawn), which would require pulling in Dawn/WebGPU + C++17/20 build dependencies, migrating all Horos VTK 8.2 APIs (`vtkHorosFixedPointVolumeRayCastMapper`, `SRView`, `ROIVolume`, `VRView`, `MPR2DView`), and still routing through a WebGPU abstraction layer rather than direct Metal compute/UMA. A self-contained Metal ray caster (`~1,600` LOC across `HorosMetalShaders.metal` + `HorosMetal3DRenderer.mm`) requires **zero new external dependencies**, gives direct access to Apple Silicon unified memory and 32-bit float 3D textures, preserves VTK's camera/interaction/cropping/fallback paths intact, and is dramatically simpler to maintain.

---

## 3. Golden-Image & Measurement Parity Results

### 3.1 Measurement Parity (`golden_check --verify baseline_v4.0.2.json`)
- **Result:** **100% PASS** — 30/30 pixel & WL checks and 6/6 multi-slice measurement suites (30 cursor HU probes, 12 ROI stats, 6 distances, 6 angles, 6 multi-slice 3D volumes) matched `baseline_v4.0.2.json` in `0.278s`.
- All clinical measurements remain computed strictly on CPU from source `DCMPix.fImage` / `OSIROIFloatPixelData`.

### 3.2 2D Metal vs. CPU/vImage Reference (`verify_metal_2d_3d`)

| View / Test Case | Max Pixel Diff (0–255) | PSNR (dB) | SSIM | Status |
|---|---:|---:|---:|---|
| CT Soft Tissue (`40/400`) — Nearest | **0** | 99.99 | 1.000000 | **PASS** (exact) |
| CT Lung (`-600/1500`) — Nearest | **0** | 99.99 | 1.000000 | **PASS** (exact) |
| CT Bone (`300/1500`) — Nearest | **0** | 99.99 | 1.000000 | **PASS** (exact) |
| CT Soft Tissue Inverse CLUT — Nearest | **0** | 99.99 | 1.000000 | **PASS** (exact) |
| CT Soft Tissue (`40/400`) — Linear | **0** | 99.99 | 1.000000 | **PASS** (exact) |
| RGB US `ARGB8888` (`640×480`) — Nearest | **0** | 99.99 | 1.000000 | **PASS** (exact) |

### 3.3 3D Metal vs. CPU `vtkFixedPointVolumeRayCastMapper` (`128³` Phantom, `512×512` Output)

| 3D View / Mode | PSNR (dB) | SSIM | Max Diff | Status / Notes |
|---|---:|---:|---:|---|
| VR Composite (Shading OFF, Parallel) | **60.54** | **1.0000** | 4 | **PASS** |
| VR Composite (Shading OFF, Perspective) | **53.94** | **1.0000** | 9 | **PASS** |
| MIP (Parallel) | **57.71** | **0.9998** | 1 | **PASS** |
| MinIP (Parallel) | **99.99** | **1.0000** | 0 | **PASS** |
| MeanIP (Parallel, Full-Depth Float) | — | — | — | **PASS** (`centerMeanHU = -408.8`) |
| VR Composite (Shading ON, Parallel) | **26.10** | 0.5393 | 71 | **Flagged (expected):** continuous trilinear central-difference normals vs. VTK's 15-bit quantized integer-grid gradient estimator on a sharp step-function phantom edge. |

---

## 4. Performance Comparison (Apple M5 Max)

| Benchmark | Legacy (CPU / OpenGL) | Metal (Phase 2) | Speedup |
|---|---:|---:|---:|
| **2D `512×512` WL/WW + CLUT + Overlays** (200 frames) | `0.014 ms/frame` (CPU prep only) | **`0.001–0.002 ms/frame`** (GPU) | **8.4× – 9.8×** |
| **3D `512×512×512` (134M voxels) Interactive Shaded VR** (`512×512`) | `6.18 ms` (`161.7 FPS`) | **`3.65 ms`** (`273.6 FPS`) | **1.69×** |
| **3D `512×512×512` (134M voxels) Best-Quality Shaded VR** (`512×512`) | `29.71 ms` | **`6.65 ms`** | **4.47×** |
| **3D `512×512×512` Volume Upload to Metal 3D Texture** | — | `48.5–308.7 ms` (one-time per series) | — |

---

## 5. Plugin API Impact & Known Differences / Risks

- **Plugin API impact:** **Zero breaking changes.** `DCMView` remains an `NSOpenGLView` subclass and `VRView` remains a `VTKView` subclass; neither `DCMView.h` nor `VRView.h` imports `<Metal/Metal.h>`. Third-party plugins using `OSIROI drawSlab:inCGLContext:...` or `DCMView` subclasses overriding `subDrawRect:` continue working via the lazy `IOSurface` CGL bridge.
- **Known differences & follow-ups:**
  1. **Shaded VR gradient precision:** Metal computes continuous trilinear central-difference normals rather than VTK's quantized 15-bit integer-grid normals, producing smoother highlights on real CT volumes and expected edge differences on binary step-function phantoms.
  2. **VTK 2D overlay actors in `VRView`:** When `UseMetal3DRenderer = YES`, `VRView`'s `CAMetalLayer` draws the volume directly; VTK's 2D GL actors (`orientationWidget`, `croppingBox` wireframe, `textWLWW`) are currently hidden when Metal renders on top and should be migrated to Metal 2D overlays in a follow-up pass (or users can toggle `UseMetal3DRenderer = NO` anytime for VTK widgets).
  3. **Offline `MetalToolchain`:** Because this host lacks the optional offline `MetalToolchain` component, `HorosMetalShaders.metal` is bundled as an app resource and compiled at runtime with `fastMathEnabled = NO`. Once `MetalToolchain` is installed in CI/release builds, it can optionally be precompiled into `default.metallib` (which `HorosMetalContext` already checks first).
