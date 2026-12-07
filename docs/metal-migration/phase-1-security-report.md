# Horos Phase 1 Security & macOS 27 UI Remediation Report

**Branch:** `metal/phase-1-security-fixes` (branched from `metal/phase-0-inventory` at `b18336b64`)  
**Date:** 2026-12-08  
**Target Build:** `build/Build/Products/Release/Horos.app` (`Release`, `arm64`, macOS 27.2.1 / Xcode 27.2)

---

## 1. Executive Summary

Phase 1 addressed all high-risk security findings identified in [`docs/metal-migration/security-audit.md`](security-audit.md) prior to beginning the Metal rendering migration, plus four macOS 27 Database window UI regressions requested by the owner.

- **Dependencies upgraded & patched:** OpenSSL `1.1.1r-dev` → **`3.5.10` LTS**, OpenJPEG `2.5.0` (and colliding Grok `2.3.0`) → **`2.5.4`**, CharLS `2.0.0` → **`2.4.5`**, GDCM `3.0.14` → **`3.0.26`** (system zlib & Expat), DCMTK CLI `3.6.7` → **`3.7.1`**, VTK `8.2.0` & ITK `5.2.1` bundled `lz4`/`png`/`tiff` CVE patches + ITK system Expat/GDCM, and retired dead 2010 `Binaries/Ming` & `x86_64`-only `homephone.framework`.
- **Parsers hardened & fuzzed:** Fixed memory-safety, overflow, deserialization (`NSUnarchiver` → `NSSecureCoding`), infinite-loop, and path-traversal bugs across `DCM Framework`, in-tree `Binaries/dcmtk-source`, `Horos/Sources`, `Decompress`, and `NIfTI_Library`. Added a reproducible ASan + UBSan coverage-guided fuzz harness in [`tests/fuzz/`](../../tests/fuzz/) with **16 minimal regression inputs** (all 16 passing; >480k combined fresh fuzz executions with 0 crashes).
- **Network services, TLS, Keychain, plugins, & entitlements hardened:** Fresh installs default network listeners off or to `127.0.0.1` while preserving existing user preferences; WebPortal, Bonjour sharing, XML-RPC/`horos://`, DICOM TLS, WADO, Keychain, and PluginManager signature/approval verification were all hardened; Release `get-task-allow` was stripped.
- **macOS 27 Database window UI fixed & visually verified:** Toolbar icons no longer clip inside rounded pills, `Time Interval`/`Modality`/`Patient Name` + `Soundex` controls render cleanly without extra capsule blank space, and `Albums`/`Database` no longer overlap on initial launch.
- **Golden verification:** **100% PASS** (`golden_check --verify baseline_v4.0.2.json`: 30/30 pixel & WL checks, 6/6 multi-slice measurement suites matched in `0.334s`).

---

## 2. Master Disposition of Phase 0 Findings (`SEC-01` – `SEC-25`)

| ID | Severity | Status | Disposition & Verification Notes |
|---|---|---|---|
| **SEC-01** | Critical | **Fixed** | Replaced unbounded `strcpy`/`strcat`/`sprintf` in `dcmqrdbq.mm`, `dcmqrdbi.cc`, `dcmqrcbg.mm`, `dcmqrcbm.mm`, `DCMTKStoreSCU.mm`, and `OsiriXSCPDataHandler.mm` with bounded helpers (`dcmqrsec.h`, `strlcpy`/`snprintf`). |
| **SEC-02** | Critical | **Fixed** | Fresh installs default `STORESCP=0`, `USESTORESCP=0`, `activateCFINDSCP=0`, `activateCGETSCP=0`, `allow_qr_blank_query=0` (preserving existing preferences on upgrade). Restored Calling AE + peer IP allowlist enforcement in `dcmqrsrv.mm` and `DCMTKQueryRetrieveSCP.mm`. |
| **SEC-03** | Critical | **Mitigated** | Upgraded submodule `DCMTK` CLI tools to **`3.7.1`** (`a9ca1ae14`) and backported strict DICOM UID validation/path containment (`CVE-2022-2119`, `CVE-2022-2120`, `CVE-2026-50003`), `CVE-2021-41689`, and `CVE-2024-47796`/`CVE-2024-28130` fixes into in-tree `Binaries/dcmtk-source/`. Full replacement of the 8 custom Core Data `.mm` files in `Binaries/dcmtk-source/` with `DCMTK 3.7.1` static libs is deferred as a dedicated post-Phase-1 refactor to avoid destabilizing Core Data SCP hooks. |
| **SEC-04** | Critical | **Fixed** | Replaced `NSUnarchiver` arbitrary object deserialization across `DicomFileDCMTKCategory.mm`, `SRAnnotation.{h,mm}`, `ROI.{h,m}`, `MyPoint.{h,m}`, `DicomStudy.m`, `DCMPix.m`, `DCMView.m`, and `RemoteDicomDatabase.mm` with `NSSecureCoding` and explicit class allowlists. |
| **SEC-05** | Critical | **Fixed** | Disabled Bonjour database sharing by default on fresh installs, enforced per-connection authentication state before command dispatch in `BonjourPublisher.m`, and removed arbitrary `/` filesystem reads. |
| **SEC-06** | Critical | **Fixed** | WebPortal now defaults to HTTPS + authentication (`encryptedWebServer=1`, `passwordWebServer=1`), uses `SecRandomCopyBytes` session IDs with `HttpOnly; Secure; SameSite=Strict` cookies, canonicalized path-containment checks, removed WADO/IDOR auth bypasses, parameterized `NSPredicate`s, HTML-escaped template outputs, CSRF protection, and PBKDF2-HMAC-SHA256 (100k iterations) password hashing in `WebPortalUser.mm`. |
| **SEC-07** | Critical | **Fixed** | Bound XML-RPC server to `127.0.0.1` (`N2ConnectionListener`), removed remote `execute:"Delete"` and raw `[NSPredicate predicateWithFormat:request]` injection in `XMLRPCMethods.mm`, validated `horos://` URL handling, and fixed the `NSUInteger` underflow / OOB `characterAtIndex:0` in `AppController.m`. |
| **SEC-08** | Critical | **Fixed** | Added `setjmp`/`longjmp` `error_exit` handlers, SOF vs DICOM dimension validation (`output_width == _columns && output_height == _rows && output_components == _samplesPerPixel`), and overflow-checked `size_t` math in `DCMPixelDataAttributeJPEG{8,12,16}.m` (verified by fuzz regressions `dicom_02`, `dicom_04`, `dicom_09`). |
| **SEC-09** | Critical | **Fixed** | Hardened `convertRLEToHost:` in `DCMPixelDataAttribute.mm` with `size_t` bounds checks on `offsetTable`, input length, and output buffer writes. |
| **SEC-10** | Critical | **Fixed** | Upgraded `OpenJPEG` → `2.5.4` (unlinked colliding `Grok 2.3.0`), `CharLS` → `2.4.5`, `GDCM` → `3.0.26` (system zlib + Expat), `ITK` (`ITK_USE_SYSTEM_EXPAT=ON`, `ITK_USE_SYSTEM_GDCM=ON`, `itktiff` CVE patch), `VTK` (`vtklz4` `CVE-2021-3520`, `vtkpng` `CVE-2019-7317`, `vtktiff` `CVE-2018-8905`/`19210`/`2023-52356`), and retired dead `Binaries/Ming`. |
| **SEC-11** | High | **Fixed** | Tightened `Horos/Info.plist` ATS (removed broad `NSAllowsArbitraryLoads`), switched update/plugin URLs in `url.h` to HTTPS, and enforced `SecStaticCodeCheckValidityWithErrors` + SHA-256 user-approval allowlist before loading plugins in `PluginManager.m`. |
| **SEC-12** | High | **Fixed** | Upgraded `OpenSSL` from EOL `1.1.1r-dev` to **`3.5.10` LTS** (`3396dd42b`) and removed all private `[NSURLRequest setAllowsAnyHTTPSCertificate:YES forHost:]` trust bypasses in `WADODownload.m` and `DCMTKQueryNode.mm`. |
| **SEC-13** | High | **Fixed** | Replaced 32-bit `int` pixel allocation arithmetic with overflow-checked `size_t` math across `DCMPix.m`, `DCMPixelDataAttribute.mm`, and `OPJSupport.cpp`; fixed the LP64 Basic Offset Table `unsigned long *` → `uint32_t *` stride bug (verified by `dicom_01`). |
| **SEC-14** | High | **Fixed** | Restored `break;` on `DCMInvalidLengthException` in `DCMObject.m` (`readNewSequenceAttribute:`), removed process-global `SIGBUS`/`SIGFPE` `siglongjmp` handlers in `DCMDataContainer.m`, and added 64-bit overflow checks + `memcpy` unaligned reads (verified by `dicom_03`, `dicom_06`, `dicom_08`, `dicom_12`). |
| **SEC-15** | High | **Fixed** | Added `NULL` checks, negative/overflowing dimension rejection, 2 GiB allocation cap, and bounds checks across `NIfTI_Library/nifti1_io.c`, `DicomFile.mm` (NIfTI/LSM), `DCMPix.m`, and `DicomDatabase.mm` (WADO-RS multipart boundary math) (verified by `nifti_01`, `nifti_02`, `nifti_03`). |
| **SEC-16** | High | **Mitigated** | Replaced predictable `/tmp/dicomsr_osirix/` with `0700` `mkdtemp` directories and disabled JavaScript in `StructuredReport.mm`, `StructuredReportController.mm`, and `Decompress.mm`. Full migration of remaining legacy `WebView` UI classes (`SplashScreen`, `PluginManagerController`, `IChatTheatreDelegate`) to `WKWebView` is deferred to avoid unrelated UI churn during Phase 1. |
| **SEC-17** | High | **Accepted (Documented Blockers)** | App Sandbox (`ENABLE_APP_SANDBOX = NO`) remains disabled in Release for now due to Horos's architectural requirements: user-selected arbitrary DICOM database directories without security-scoped bookmark migration, dynamic third-party `.osirixplugin` bundle loading from `~/Library/Application Support/Horos/Plugins/`, outbound/inbound DICOM/Bonjour/WebPortal listeners, and spawning bundled CLI helpers (`Decompress`, `dsr2html`, `dcmdump`). Sandboxed XPC isolation for untrusted DICOM decoding is tracked as a post-Metal-migration hardening item. |
| **SEC-18** | High | **Fixed** | Set `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` in Release (`Horos.app` verified via `codesign -dvvv --entitlements -` to contain no `get-task-allow`) and implemented real `SecStaticCodeCheckValidityWithErrors` + SHA-256 user approval in `PluginManager.m`. *(Note: local ad-hoc builds require stripping Hardened Runtime or signing with a real Team ID so dyld Library Validation permits loading embedded frameworks.)* |
| **SEC-19** | High | **Fixed** | Hardened `DICOMTLS.{h,m}` (uses `0700` per-user temp directories without CLI `-passin`/`-passout`, defaults to `VerifyPeerCertificate`, restricts ciphers to TLS 1.2+ AEAD suites) and upgraded `cocoahttpserver/DDKeychain.m` to 2048-bit RSA with `SecRandomCopyBytes`. |
| **SEC-20** | Medium | **Fixed** | Removed hardcoded Gmail SMTP credentials from `AppController.m`, scrubbed secrets in `anonymizePreferencesForFeedbackReport:`, added `HorosKeychain.{h,m}` (`SecItem*` + `SecRandomCopyBytes`) for `WADOPassword` and `bonjourPassword`, upgraded `PSGenerator.m` to CSPRNG, and migrated `WebPortalUser.mm` to salted PBKDF2-HMAC-SHA256. |
| **SEC-21** | Medium | **Mitigated** | Hardened WebPortal upload/extraction paths and HTML output escaping in `WebPortalResponse.mm`/`WebPortalConnection.mm`; remaining legacy desktop export templates (`Reports.m`, `QTExportHTMLSummary.m`) and `BLAuthentication.m` are low-priority local-only paths tracked for follow-up. |
| **SEC-22** | Medium | **Fixed** | Switched default remote DICOM/Bonjour node list sync URLs in `DefaultsOsiriX.m` / `url.h` to HTTPS and disabled automatic unauthenticated cleartext sync. |
| **SEC-23** | Medium | **Fixed** | Upgraded `DCMTK` submodule to `3.7.1` and replaced unsafe `sprintf`/`strcpy`/`strcat` across untrusted-input paths in `Binaries/dcmtk-source/`, `Horos/Sources/`, and `NIfTI_Library/nifti1_io.c`. |
| **SEC-24** | Low | **Fixed** | Added `@executable_path/../Frameworks` to `Decompress` `LD_RUNPATH_SEARCH_PATHS` and aligned `Decompress` Release signing settings with `Horos.app`. |
| **SEC-25** | Low | **Mitigated** | Deleted `Binaries/homephone.framework` and `Binaries/homephone.framework.zip` and stripped all `USEHOMEPHONE` references; retired `Binaries/Ming`. Unused legacy source trees (`Binaries/Jasper`, `Papyrus3`, `SecureHTTPServer.zip`) and optional third-party tools (`dciodvfy`, `weasis`) remain untouched for now as they are not linked into `Horos.app`. |

---

## 3. Fuzzing & Regression Verification (`tests/fuzz/`)

- Built with Apple Clang `-fsanitize=fuzzer-no-link,address,undefined` (with alignment UBSan enabled).
- **16 minimal regression inputs** in [`tests/fuzz/regressions/`](../../tests/fuzz/regressions/) (13 DICOM/JPEG/OpenJPEG + 3 NIfTI) covering LP64 BOT heap-buffer-overflow, JPEG8 heap-buffer-overflow write, infinite-loop DoS in `readNewSequenceAttribute`, libjpeg `error_exit` abort, libjpeg EOF loop, TEM `0xff01` loop, OpenJPEG EOF `-1` loop, negative shift, unaligned reads, null pointer in `interleavePlanesInData:`, `DCMCalendarDate` float-to-int overflow, metaheader/dataset integer overflows, and NIfTI float-cast/OOM bugs.
- **Result (`bash tests/fuzz/build_and_run.sh`):** `ALL REGRESSIONS PASSED (0 crashes, 0 ASan/UBSan errors, 0 timeouts)`.
- **Fresh 30s fuzzing pass:** `fuzz_dicom` 78,180 execs (39,622 edges, 0 crashes); `fuzz_nifti` 402,753 execs (3,828 edges, 0 crashes).

---

## 4. Verification Summary

| Check | Result |
|---|---|
| Release build (`xcodebuild -scheme Horos -configuration Release`) | **PASS** (`** BUILD SUCCEEDED **`) |
| `bash test-data/macos-27-compatibility-check.sh` | **PASS** |
| Golden pixel & measurement harness (`golden_check --verify baseline_v4.0.2.json`) | **PASS (100%)** — 30/30 pixel/WL checks, 6/6 measurement suites in `0.334s` |
| Fuzz regression suite (`bash tests/fuzz/build_and_run.sh`) | **PASS (16/16)** — 0 ASan/UBSan/timeout errors |
| Release entitlements (`codesign -dvvv --entitlements - Horos.app`) | **PASS** — empty `[Dict]` (no `get-task-allow`), `homephone.framework` absent |
| macOS 27 Database window UI (live screenshot verification) | **PASS** — toolbar icons unclipped, Time Interval/Modality/Search+Soundex clean, Albums/Database non-overlapping |

---

## 5. Plugin API Impact

- **Zero breaking changes** to the 449-header `Horos.framework` / `OsiriXAPI` plugin surface.
- Added `HorosKeychain.h` to `Horos.framework` headers.
- `PluginManager` now verifies plugin code signatures (`SecStaticCodeCheckValidityWithErrors`) and prompts the user to approve unsigned/ad-hoc plugins by SHA-256 hash on first load (persisted in preferences).
