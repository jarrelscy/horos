# Horos Performance Baseline (`v4.0.2-arm64`)

## 1. Test Environment & Methodology

| Property | Value |
|---|---|
| **Hardware** | MacBook Pro (Apple M5 Max, 128 GB Unified Memory, 120 Hz ProMotion Built-In Display) |
| **OS & Toolchain** | macOS 27.2.1 (`26B8132`), Xcode 27.2, Instruments `xctrace 27.2 (27B52)` |
| **Target Binary** | `build/Build/Products/Release/Horos.app` (`v4.0.2-arm64`, `ARCHS=arm64`, `MACOSX_DEPLOYMENT_TARGET=12.0`, `GCC_FAST_MATH=YES`, ad-hoc signed) |
| **Instruments Templates Used** | `App Launch`, `Time Profiler`, `Allocations` (+ `vmmap -summary` physical footprint), `Metal System Trace` |
| **Isolation Flags** | `-DATABASELOCATION 1 -DATABASELOCATIONURL /tmp/horos-db-* -moveToApplicationsFolderAlertSuppress YES -STORESCP 0 -USESTORESCP 0 -publishDICOMBonjour 0 -searchDICOMBonjour 0 -CheckHorosUpdates 0 -USEFEEDBACKREPORTER 0` |
| **Synthetic Test Datasets** | Deterministic analytical 3D CT/MR/US DICOM datasets (zero patient data):<br>• `ct_1000_uncompressed`: 1,000 × 512×512 `int16` Explicit VR LE (`504 MiB` on disk, `500.0 MiB` raw voxel payload)<br>• `ct_1000_rle`: 1,000 × 512×512 `int16` RLE Lossless (`1.2.840.10008.1.2.5`, `14 MiB` on disk, `38.5×` compression)<br>• `db_stress`: 250 studies × 10 slices (`2,500` DICOM files across 250 distinct `PatientID`/`StudyInstanceUID`s) |

---

## 2. Executive Summary Baseline Table

| Workload | Metric | Measured Baseline | Primary Measured Bottleneck (Instruments + Source) |
|---|---|---|---|
| **App Start-up (Cold DB)** | Process start → Foreground frame | **735.0 ms** (`190.0 ms` CPU) | `MainMenu.nib` + eager `BrowserController awakeFromNib` (`86.0 ms` / `45.3%` CPU) + OpenGL bitmap font display-list creation (`makeGLDisplayListFirst:`, `12.0 ms`) + synchronous `SkyLight`/TCC & IOKit GPU probes (`AppKit Init`: `537.3 ms` wall). |
| **Import: 1,000-Slice Uncompressed CT (`504 MiB`)** | `INCOMING.noindex` → Core Data indexed | **0.972 s** (`1,029.3 slices/s`, `518.7 MiB/s`) | Single-threaded `importFilesFromIncomingDirThread` (`74.5%` of process CPU) parsing every file **twice** (`gdcm::Scanner::Scan` `20.1%` + `DcmFileFormat::loadFile` `10.8%` under global `PapyrusLock`) + `stringByResolvingSymlinksAndAliases` (`13.0%`). |
| **Import: 1,000-Slice RLE Lossless CT (`14 MiB`)** | `INCOMING.noindex` → Core Data indexed | **0.671 s** (`1,490.7 slices/s`) | Same single-threaded `gdcm::Scanner` (`9.0%`) + `DcmFileFormat::loadFile` (`9.4%`) + symlink resolution (`13.0%`) + `stat`/`open`/`rename` syscalls (`36.2%` kernel CPU). *(Note: standalone `Decompress` helper currently fails `dyld` launch outside bundle signing due to a Team ID mismatch on `DCM.framework`.)* |
| **Import: 250 Studies / 2,500 Images** | `INCOMING.noindex` → 250 Core Data studies | **1.445 s** (`1,729.8 images/s`) | Sequential `addFilesAtPaths:` + $O(N^2)$ duplicate scan in `addFilesDescribedInDictionaries:` (`DicomDatabase.mm:2119-2140`) + `journal_mode=delete` SQLite commits. |
| **Open Series: 1,000-Slice Uncompressed CT** | Click `2D Viewer` → 1,000 slices loaded | **3.710 s** *(42% slower than RLE!)* | **`ViewerController.m:9155` runs single-threaded when `compressed == NO`**, reading each file via `NSData initWithContentsOfFile:` (zero `mmap`), allocating transient `oImage`, and converting `int16 → float` sequentially. |
| **Open Series: 1,000-Slice RLE CT (Decode)** | Click `2D Viewer` → 1,000 RLE slices decoded | **2.606 s** (`383.7 slices/s`) | Uses multi-core `NSOperationQueue` (`ViewerController.m:9196`), but worker threads serialize on global **`[PapyrusLock lock]`** inside `DCMPix.m:5843` (`loadDICOMDCMFramework`). |
| **2D Scrolling (`200` slices, `512×512` CT)** | 200 sequential slice steps (`setIndex:`) | **1.508 s – 1.806 s** (`7.54–9.03 ms/slice`; **86 surface swaps/s** peak on 120 Hz display) | Per-slice `glDeleteTextures` + `glTexImage2D` texture churn forcing `AGXMetalG17X::agxsTwiddleAddressCommon` CPU twiddling, plus `DCMView drawTextualData:` (`67.6%` of `drawRect:`) regenerating `StringTexture` bitmaps on the main thread. |
| **Thumbnail Generation** | Selection / `rebuildThumbnails:` | **7.0 ms** initial UI trigger (`~2.6 ms/series` decode cost) | Synchronous main-thread `matrixLoadIcons:` when `< 5` series lack thumbnails (`BrowserController.m:5103, 5137`); decodes full-frame middle slice via `DCMPix CheckLoad` while holding `[managedObjectContext lock]` and stores JPEG BLOBs inline in `Series.thumbnail`. |
| **Database Browser Search/Filter (250 Studies)** | 6 search/filter queries (`outlineViewRefresh`) | **251 ms total** (**41.86 ms/query** on main thread) | `BrowserController.m:3059` fetches **every `Study` row with `predicate:nil`** on the main thread (completely bypassing SQLite indexes), then filters/sorts in-memory and fires `noFiles` Core Data faults per study ($O(N)$ scaling → ~1.7 s stall at 10,000 studies). |
| **3D Volume Rendering (512×512×1,000 CT)** | Open VR window (`MAPPERMODEVR=0` CPU) | **0.948 s** open; **11.78 ms/frame** (`84.9 fps`) interactive rotation (`LOD=3.0`) | Saturates all CPU worker threads (**`14,945 ms` CPU sampled in 16 s**): `vtkFixedPointCompositeShadeHelperGenerateImageOneSimpleTrilin` (`51.0%`), `vtkVolumeRayCastSpaceLeapingImageFilterMinMaxExecute` (`11.6%`), gradient precompute (`5.6%`), and `vConvert_Fto16U_vec` (`412 ms`) duplicating `1,000 MiB` float → `500 MiB` `uint16`. |
| **3D MPR (512×512×1,000 CT)** | Open 3-pane `3D MPR` window | **1.266 s** open | Instantiates a hidden `VRController` (`engine=0` CPU, `MPRController.m:194-215`), duplicating another `500 MiB` `uint16` volume + VTK space-leaping tables and ray-casting all 3 panes synchronously on the main thread (`MPRDCMView.m:427`). |
| **Memory Footprint (`vmmap` Physical Footprint)** | Empty DB → 250-Study DB → 2D → VR → MPR | **170.7 MiB** (idle) → **440.2 MiB** (250 studies) → **1,843.2–1,945.6 MiB** (2D CT) → **3,686.4 MiB** (+VR) → **3,993.6 MiB** (+MPR) | `500 MiB` `int16` CT expands **3.7×** in 2D (`1,000 MiB` contiguous `float` `volumeData` + `baseAddr`/GL backing) and **7.4×–8.0×** with 3D VR/MPR due to duplicate `data8` (`500 MiB` `uint16`) + VTK precomputed gradient/direction/min-max space-leaping volumes (`~1.2 GiB`). |

---

## 3. Detailed Instruments Profiles & Code-Path Root Causes

### 3.1 App Start-up (`app_launch.trace` — Instruments `App Launch`)

#### Lifecycle Period Breakdown (`life-cycle-period` schema)
| Lifecycle Phase | Duration | Notes |
|---|---:|---|
| System Interface Initialization (`dyld` fixups & `libSystem`) | `19.03 ms` | Chained fixups across static VTK/ITK/DCMTK/GDCM symbols in `Horos` binary |
| Static Runtime Initialization (`_GLOBAL__sub_I_*`) | `17.83 ms` | Includes `gdcm::Global::Global()` (`gdcm::CSAHeaderDict::LoadDefault()`) & `_GLOBAL__sub_I_DicomDatabase.mm` |
| Launching — AppKit Initialization (`MainMenu.nib` + `BrowserController`) | `537.33 ms` | Dominates launch: synchronous `TCCAccessPreflight` / `SLSMainConnection`, `AppController init` (`[VRView testGraphicBoard]`), `BrowserWindow` nib instantiation, and OpenGL font atlas setup |
| Launching — AppKit Scene Creation (pre/post WillFinish) | `20.83 ms` | Window creation and layout |
| `applicationWillFinishLaunching:` | `9.85 ms` | Plugin scan (`PluginManager discoverPlugins`), Core Data SQLite open (`journal_mode=delete`) |
| `applicationDidFinishLaunching:` | `0.22 ms` | Defers `FRFeedbackReporter` by 5 s; spawns update/query threads when enabled |
| Initial Frame Rendering | `110.35 ms` | Initial `BrowserWindow` + `PreviewView` (`NSOpenGLView`) draw |
| **Total Launch to Foreground** | **735.00 ms** | Recorded from `00:00.430` to `00:01.165` |

#### Top Startup CPU Call-Tree Hotspots (`time-profile`, `190.0 ms` total CPU)
| Inclusive CPU | % | Symbol | Root Cause (`file:line`) |
|---:|---:|---|---|
| `128.0 ms` | `67.4%` | `NSApplicationMain` | Main thread launch |
| `86.0 ms` | `45.3%` | `+[NSBundle(NSNibLoading) loadNibNamed:owner:]` | `MainMenu.xib` eagerly instantiates `BrowserController` and its huge view hierarchy |
| `52.0 ms` | `27.4%` | `-[BrowserController awakeFromNib]` | Synchronous DB open (`BrowserController.m:14166`), outline/matrix setup, toolbar creation |
| `16.0 ms` | `8.4%` | `-[BrowserController refreshMatrix:]` / `-[DCMView drawRect:]` | Eager OpenGL context + `PreviewView` draw during launch even when no study is selected |
| `12.0 ms` | `6.3%` | `-[NSFont(withay_OpenGL) makeGLDisplayListFirst:count:base::::]` | Rasterizes glyph bitmaps into legacy `glBitmap` display lists (`NSFont_OpenGL.m`) at startup |
| `8.0 ms` | `4.2%` | `-[BrowserController setupToolbar]` | Builds toolbar items (`AppController.m:2847` `normalizeToolbarItemImage:`) |

---

### 3.2 Large Study Import & Decoding (`import_uncompressed.trace` & `import_rle.trace` — `Time Profiler`)

#### Measured Import & Open/Decode Comparison (`1,000 × 512×512` `int16` CT)
| Dataset | Disk Size | Import Wall Time | Import Throughput | Open-to-Ready in 2D Viewer | Why Open Speed Differs |
|---|---:|---:|---:|---:|---|
| `ct_1000_uncompressed` (Explicit VR LE) | `504 MiB` | **0.972 s** | `1,029.3 slices/s` (`518.7 MiB/s`) | **3.710 s** (`269.5 slices/s`) | `ViewerController.m:9155` forces **1-thread sequential** loading when `compressed == NO`! |
| `ct_1000_rle` (RLE Lossless) | `14 MiB` | **0.671 s** | `1,490.7 slices/s` | **2.606 s** (`383.7 slices/s`) | `ViewerController.m:9196` uses multi-core `NSOperationQueue` (`processorCount - 1`), though throttled by global `PapyrusLock`. |

#### Top CPU Call-Tree Hotspots During 1,000-Slice Uncompressed Import (`648.0 ms` CPU)
| Inclusive CPU | % | Symbol | Root Cause (`file:line`) |
|---:|---:|---|---|
| `483.0 ms` | `74.5%` | `-[DicomDatabase importFilesFromIncomingDirThread]` | Entire incoming scan & metadata parse runs sequentially on **1 thread** |
| `163.0 ms` | `25.2%` | `+[DicomFile isDICOMFile:compressed:image:]` | Probes every incoming file via `gdcm::Scanner::Scan` (`130.0 ms` / `20.1%`) before `addFilesAtPaths:` |
| `119.0 ms` | `18.4%` | `-[DicomDatabase addFilesAtPaths:...]` | Re-opens every file a **second time** (`DicomFile init:DICOMOnly:NO`), testing 8 non-DICOM formats (`DicomFile.mm:2143-2222`) before calling `getDicomFileDCMTK` (`75.0 ms` / `11.6%`) |
| `84.0 ms` | `13.0%` | `-[NSString stringByResolvingSymlinksAndAliases]` | Repeatedly calls `stat`/`lstat`/`getattrlist` on path components for every single slice |
| `70.0 ms` | `10.8%` | `DcmFileFormat::loadFile(..., DCM_MaxReadLength, ...)` | Reads **entire file including `512 KiB` pixel data** (`__read_nocancel` `87.0 ms` leaf) under `[PapyrusLock lock]` (`DicomFileDCMTKCategory.mm:313`) just to extract header tags |

**Additional Import/Decode Findings Verified in Source:**
- **Zero `mmap()` usage**: `DCMDataContainer.m:175` loads every file via `[[NSData alloc] initWithContentsOfFile:path]` into heap memory, then copies pixel bytes into `oImage` (`DCMPix.m:6512`) and converts to `float` (`fImage`), touching memory 3× on open.
- **$O(N^2)$ Core Data duplicate scan**: `DicomDatabase.mm:2119-2140` materializes `[[seriesTable valueForKey:@"images"] allObjects]` and linearly scans it for every imported slice.
- **`Decompress` helper signing bug**: Standalone `build/Build/Products/Release/Decompress` fails `dyld` library validation when loading `DCM.framework` due to mismatched ad-hoc/Team ID code-signing flags (`DicomDatabase+DCMTK.mm:70` batches 200 files per `NSTask` with `0.1 s` polling sleep).

---

### 3.3 Opening a Series & 2D Scrolling (`viewer_2d_scroll_cpu.trace` & `viewer_2d_scroll_metal.trace`)

#### Measured 2D Scrolling Metrics (`512×512 × 1,000` CT, 200-Slice Rapid Scroll)
- **Wall-clock time (200 slices)**: `1.806 s` (`9.03 ms/slice`, `110.7 slices/s` under `Time Profiler`); `1.508 s` (`7.54 ms/slice` under `Metal System Trace`).
- **Metal System Trace (`displayed-surfaces-per-second`)**: Peak **86 surface swaps/s** on the 120 Hz Built-In Display (`33`, `86`, `42` swaps across active scroll seconds) — unable to lock at 120 fps due to main-thread OpenGL texture recreation and CPU text rasterization.

#### Top CPU Hotspots During 2D Scrolling (`297.0 ms` CPU, `74.7%` on Main Thread)
| Inclusive / Self CPU | % | Symbol | Root Cause (`file:line`) |
|---:|---:|---|---|
| `222.0 ms` (incl) | `74.7%` | `Main Thread` | All `setIndex:`, `CheckLoad`, texture deletion/upload, and overlay text generation run on main thread |
| `74.0 ms` (incl) | `24.9%` | `-[DCMView drawRect:withContext:]` | Immediate-mode OpenGL 2D slice + ROI + overlay draw (`DCMView.m:8929`) |
| `50.0 ms` (incl) | `16.8%` | `-[DCMView drawTextualData:...]` | **67.6% of `DCMView drawRect:` time** is spent drawing text overlays, not the CT image! |
| `25.0 ms` (incl) | `8.4%` | `-[StringTexture genTextureWithBackingScaleFactor:]` | Rasterizes `NSAttributedString` into `NSBitmapImageRep` and calls `glTexImage2D` on slice/label changes instead of using a persistent glyph atlas |
| `6.0 ms` (self) | `2.0%` | `vImage :: __vImageCopyBuffer_block_invoke` | CPU pixel buffer copy / WL staging |
| `5.0 ms` (self) | `1.7%` | `AGXMetalG17X :: agxsTwiddleAddressCommon` | Apple's OpenGL-on-Metal bridge CPU-twiddling texture memory on every slice change because `DCMView.m:11922` calls `glDeleteTextures` + `glTexImage2D` per slice with no texture cache/array |

---

### 3.4 Thumbnail Generation & Database Browser Queries (`db_and_thumbnails.trace`)

#### Measured Metrics on 250-Study / 2,500-Image Database (`db_stress`)
- **Thumbnail UI Trigger (`matrixLoadIcons:` / `rebuildThumbnails:`)**: `7.0 ms` main-thread stall on selection; full-frame decode cost ~`2.6 ms/slice` when uncached.
  - **Architectural Flaws (`BrowserController.m:5103-5137`, `DicomSeries.m:370-498`)**:
    1. When `< 5` series lack thumbnails, `matrixLoadIcons:` executes **synchronously on the main thread**.
    2. `[DicomSeries thumbnail]` locks `self.managedObjectContext` for the entire duration of disk I/O + full-resolution `DCMPix CheckLoad` float conversion + JPEG (`0.3` quality) encoding.
    3. JPEG BLOBs are stored directly in the Core Data `Series` table (`StoreThumbnailsInDB = 1`), inflating `Database.sql` page cache footprint, and dirty BLOBs remain unsaved in RAM until context save.
- **Database Browser Queries (`outlineViewRefresh`, 6 Search/Filter Queries)**: **251 ms total (`41.86 ms/query`)** at 250 studies.
  - **Critical Scaling Bug (`BrowserController.m:3053, 3059`)**:
    ```objc
    outlineViewArray = [[_database objectsForEntity:_database.studyEntity predicate:nil error:&error] filteredArrayUsingPredicate:predicate];
    ```
    Every search keystroke, modality filter click, or column sort fetches **100% of `Study` rows from SQLite with `predicate:nil`**, completely bypassing SQLite indexes, then filters and sorts Objective-C `NSManagedObject` instances in-memory on the main thread while faulting `[obj valueForKey:@"noFiles"]` (`BrowserController.m:3271`).
  - **Missing Core Data Indexes (`OsiriXDB_DataModel.xcdatamodeld`)**: Zero compound indexes; `Image` only indexes `series` (leaving `sopInstanceUID`, `instanceNumber`, `sliceLocation` unindexed); `N2ManagedDatabase.mm:356` forces `journal_mode=delete` instead of WAL and sets no `fetchBatchSize`.

---

### 3.5 3D Volume Rendering & MPR on Large CT (`vr_and_mpr_cpu.trace` — `512×512×1,000` CT)

#### Measured 3D VR & MPR Latencies
| Operation | Measured Latency / Rate | Notes |
|---|---:|---|
| **Open `3D Volume Rendering` (`MAPPERMODEVR=0`, CPU Ray Caster)** | **0.948 s** | Allocates `500 MiB` `data8` (`uint16`), runs multi-threaded `vConvert_Fto16U_vec`, builds VTK min-max space-leaping & gradient volumes, renders initial MIP/VR frame |
| **Interactive VR Rotation (30 steps, `LOD = 3.0`)** | **11.78 ms/frame (`84.9 fps`)** | Consumes **all CPU cores** (`14.95 CPU-seconds` over 16 s window) at `3.0×` degraded ray sample distance |
| **Open `3D MPR` (3-Pane Thick-Slab / Crosshair View)** | **1.266 s** | Spawns a hidden `VRController` (`engine = 0` CPU, `MPRController.m:194-215`), duplicating another `500 MiB` `data8` + VTK ray-cast structures |

#### Top CPU Leaf Functions During 3D VR & MPR (`14,945.0 ms` CPU Sampled)
| Self CPU | % | Symbol | Root Cause |
|---:|---:|---|---|
| `7,627.0 ms` | `51.0%` | `vtkFixedPointCompositeShadeHelperGenerateImageOneSimpleTrilin<uint16>` | CPU trilinear shaded ray casting (`vtkFixedPointVolumeRayCastMapper`) |
| `1,731.0 ms` | `11.6%` | `vtkVolumeRayCastSpaceLeapingImageFilterMinMaxExecute<uint16>` | CPU min/max block computation for empty-space skipping |
| `834.0 ms` | `5.6%` | `vtkFixedPointVolumeRayCastMapperComputeCS1CGradients<uint16>` | CPU central-difference 3D normal/gradient precomputation across 262M voxels |
| `662.0 ms` | `4.4%` | `vtkFixedPointVolumeRayCastMapper::ComputeRayInfo` | Per-pixel ray setup on CPU |
| `412.0 ms` | `2.8%` | `vImage :: vConvert_Fto16U_vec` | `VRView.mm:6554` converting `1,000 MiB` `float` volume into duplicate `500 MiB` `uint16` `data8` |
| `351.0 ms` | `2.3%` | `vtkFixedPointVolumeRayCastMapper::ClipRayAgainstVolume` | CPU ray-box intersection |
| `327.0 ms` | `2.2%` | `vtkFixedPointMIPHelperGenerateImageOneSimpleTrilin<uint16>` | CPU MIP ray casting (initial mode & `3D MPR` hidden `VRView`) |
| `265.0 ms` | `1.8%` | `vtkSphericalDirectionEncoder::GetEncodedDirection` | Quantizing 3D gradient normals into `uint16` lookup indices on CPU |

---

### 3.6 Memory Use (`memory_allocations.trace` & `vmmap -summary` Physical Footprint)

#### Measured vs Source-Calculated Memory Progression
| Application State | RSS (`ps`) | Physical Footprint (`vmmap`) | Delta vs Idle | Explanation of Allocations (`Horos` + `VTK`) |
|---|---:|---:|---:|---|
| **1. Idle (Empty DB Launch)** | `204.7 MiB` | **170.7 MiB** | — | AppKit, dyld caches, initial `PreviewView` OpenGL context |
| **2. After Importing 1,000-Slice CT** | `220.9 MiB` | **176.7 MiB** | `+6.0 MiB` | Core Data metadata rows (`1,000` `DicomImage` entities) |
| **3. Browser with 250 Studies (`2,500` Images)** | `332.7 MiB` | **440.2 MiB** | `+269.5 MiB` | Core Data faulted `Study`/`Series` objects + inline `Series.thumbnail` buffers + preview matrices |
| **4. 2D Viewer Open (`512×512×1,000` Uncompressed CT)** | `1,624.0–1,906.3 MiB` | **1,843.2–1,945.6 MiB** | **+1,672.5 MiB** | `1,000.0 MiB` contiguous `float` `volumeData[0]` (`BrowserController.m:12332`) + transient `NSData`/decode heap pages + `baseAddr` / OpenGL backing surfaces |
| **5. 2D Viewer Open (`512×512×1,000` RLE CT)** | `1,403.3 MiB` | **1,638.4 MiB** | **+1,467.7 MiB** | `1,000.0 MiB` `float` `volumeData[0]` + smaller `14 MiB` compressed file `NSData` churn |
| **6. 2D Viewer + `3D Volume Rendering` (`512×512×1,000` CT)** | `3,329.4 MiB` | **3,686.4 MiB** | **+3,515.7 MiB** | Retains `1,000 MiB` `float` + allocates `500 MiB` `uint16` `data8` (`VRView.mm:6554`) + VTK gradient/direction/space-leaping volumes (`~1,200 MiB`) + transient `750 MiB` `malloc` probe (`VRController.mm:512`) |
| **7. 2D Viewer + `3D MPR` (`512×512×1,000` CT)** | `3,301.7 MiB` | **3,993.6 MiB** | **+3,822.9 MiB** | `MPRController` creates a full `hiddenVRController` (`500 MiB` `data8` + VTK buffers) on top of `volumeData[0]` |

> **Key Apple Silicon Unified Memory Opportunity:** A `512×512×1,000` 16-bit CT volume is **`500.0 MiB`** on disk, yet opening it in 2D + 3D VR consumes **`3,686.4 MiB` (`7.4×` raw size)**. Storing native `int16`/`uint16` (or `float` when rescale slope is fractional) in a single page-aligned `MTLResourceStorageModeShared` buffer (`MTLTextureType3D`) eliminates the `1,000 MiB` `float` expansion, the `500 MiB` `data8` copy, and the `~1,200 MiB` CPU gradient/space-leaping tables — cutting 2D+3D memory from **`~3.7 GiB` to `< 0.7 GiB`**.

---

## 4. Non-Rendering UI / Scope Issues Observed During Profiling (Logged per Constraints)

1. **macOS 27 Rounded Toolbar Buttons Clipping Icons (`Horos/Sources/AppController.m:2867-2889`)**:
   - `normalizeToolbarItemImage:` sets `toolbarImageSide = 32` with `toolbarImageSideTolerance = 36`. On macOS 27 (Liquid Glass), AppKit renders image-only `NSToolbarItem`s inside ~36 pt **circular** pills. Square `32×32`–`36×36` icons have corners at `45.3–50.9 pt` diagonal, causing the circular bezel to visibly chop off the edges/corners of toolbar icons (`Import`, `Meta-Data` `"WARNIN..."`, `ROIs & Keys`, `Viewers`, `Report`). Scaling toolbar icons to `22–24 pt` (inscribed square of a 36 pt circle is `25.4 pt`) will prevent clipping.
2. **macOS 27 Search Capsule & Sidebar Header Clipping (`Horos/Resources/en.lproj/BrowserWindow.xib`)**:
   - In the Database window toolbar, the custom `Search by Patient Name` view places the `"Soundex"` checkbox flush against the bottom-left edge, where macOS 27's rounded toolbar capsule clips it; additionally, the first outline row (`Database`) overlaps the `"Albums"` group header in the left source list.
3. **Deprecated `NSOpenGLView` / `CGLContextObj` & Legacy `WebView` Warnings**:
   - Tracked for migration in Phases 1–4 (`security-audit.md` and `inventory.md`).
