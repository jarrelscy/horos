# Horos Security Audit (Phase 0)

**Repository:** `/Users/jarrelscy/src/external/horos` (`HEAD 04b7ebf80`, branch `horos`, `v4.0.2-arm64`)  
**Target Build Inspected:** `build/Build/Products/Release/Horos.app` (`Release`, `arm64`, macOS Deployment Target `12.0`, Horos `v4.0.2` / `20260908`)  
**Audit Date:** 2026-12-07  
**Scope:** Full Phase 0 inventory of dependency CVEs, untrusted-input parsers & unsafe C memory safety, network attack surface, and app protections / secrets.

---

## 1. Severity-Ranked Master Findings Register

Findings are ordered from highest to lowest exploitability and impact: **0-click remote network and 0-click file/thumbnail ingestion first**, followed by **1-click file/URL**, **network MITM**, **local/authenticated**, and **defense-in-depth / hygiene**.

| ID | Severity | Attack Vector | Component (`file:line`) | Summary | Phase 1 Remediation Plan |
|---|---|---|---|---|---|
| **SEC-01** | **Critical** | `0-click Network` | [`Binaries/dcmtk-source/dcmqrdb/dcmqrdbq.mm#L353-L406`](file:///Users/jarrelscy/src/external/horos/Binaries/dcmtk-source/dcmqrdb/dcmqrdbq.mm#L353-L406), `#L928-L929`; [`dcmqrsrv.mm#L971`](file:///Users/jarrelscy/src/external/horos/Binaries/dcmtk-source/dcmqrdb/dcmqrsrv.mm#L971); [`Horos/Sources/DCMTKStoreSCU.mm#L855-L856`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMTKStoreSCU.mm#L855-L856) | **Remote stack buffer overflows in C-STORE SCP:** `updateLogEntry()` `strcpy`/`strcat`s incoming `SpecificCharacterSet`, `PatientsName`, `StudyDescription`, `SeriesDescription`, and `SeriesInstanceUID` into fixed 1024-byte stack buffers; unbounded `strcpy` also copies UIDs into `SOPClassUID`/`SOPInstanceUID` and 65-byte `T_DIMSE_C_StoreRQ` fields. | Replace all `strcpy`/`strcat`/`sprintf` in `dcmqrdbq.mm`, `dcmqrsrv.mm`, `DCMTKStoreSCU.mm`, and `OsiriXSCPDataHandler.mm` with `strlcpy`/`snprintf` and explicit length checks. |
| **SEC-02** | **Critical** | `0-click Network` | [`Horos/Sources/DefaultsOsiriX.m#L784`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DefaultsOsiriX.m#L784), `#L873`, `#L1106-L1107`, `#L1137-L1149`, `#L1244`; [`Binaries/dcmtk-source/dcmqrdb/dcmqrsrv.mm#L1621-L1634`](file:///Users/jarrelscy/src/external/horos/Binaries/dcmtk-source/dcmqrdb/dcmqrsrv.mm#L1621-L1634); [`Horos/Sources/DCMTKQueryRetrieveSCP.mm#L243-L245`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMTKQueryRetrieveSCP.mm#L243-L245), `#L347`; [`DCMTK/dcmnet/libsrc/dul.cc#L2227-L2229`](file:///Users/jarrelscy/src/external/horos/DCMTK/dcmnet/libsrc/dul.cc#L2227-L2229) | **Unauthenticated DICOM SCP exposed on `0.0.0.0:11112` by default:** `STORESCP=1`, `USESTORESCP=1`, `activateCFINDSCP=1`, `activateCGETSCP=1`, and `allow_qr_blank_query=1` are ON at first launch; `peerInAETitle` allowlist check is commented out; `restrictMoveToSameAE_`/`SameHost_`/`SameVendor_` are `OFFalse`. Any LAN peer can query/exfiltrate all PHI or push malicious DICOMs. | Default `STORESCP=0` (or bind `127.0.0.1`) for fresh installs while preserving existing user settings; restore `peerInAETitle` Calling AE + IP allowlist enforcement and C-MOVE host/AE restrictions. |
| **SEC-03** | **Critical** | `0-click Network` / `0-click File/Thumbnail` | `Horos.xcodeproj/project.pbxproj#L1922,L2453,L11274,L11768`; `Binaries/dcmtk-source/` | **In-process DCMTK `3.5.3/3.5.4` instead of submodule `3.6.7`:** `Horos.app` compiles 2005–2006 `Binaries/dcmtk-source/` into the main binary (`DCMTK 3.6.7` only builds CLI tools in `Contents/Resources/`), leaving Horos exposed to critical SCP/SCU path traversals (`CVE-2022-2119`, `CVE-2022-2120`, `CVE-2026-50003`) and parser RCE/DoS (`CVE-2024-47796`, `CVE-2024-28130`, `CVE-2021-41689`). | Eliminate `Binaries/dcmtk-source` and link `Horos` against updated `DCMTK >= 3.6.9` / patched `3.7.0+` (retaining custom Horos hooks cleanly), re-running golden-image checks. |
| **SEC-04** | **Critical** | `0-click Network` / `0-click File/Thumbnail` | [`Horos/Sources/DicomFileDCMTKCategory.mm#L1041-L1050`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomFileDCMTKCategory.mm#L1041-L1050); [`SRAnnotation.mm#L537-L562`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/SRAnnotation.mm#L537-L562); [`DCMPix.m#L5306`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMPix.m#L5306); [`DicomStudy.m#L2168-L2271`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomStudy.m#L2168-L2271); [`DCMView.m#L1344,L1569`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMView.m#L1344); [`RemoteDicomDatabase.mm#L433-L439`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/RemoteDicomDatabase.mm#L433-L439) | **Automatic `NSUnarchiver` arbitrary object deserialization:** Any DICOM SR with `SeriesDescription` starting `"OsiriX ROI SR"` triggers `[NSUnarchiver unarchiveObjectWithData:]` automatically during file indexing (0-click via C-STORE/WADO); Bonjour client (`RemoteDicomDatabase`) also calls `NSUnarchiver` on unauthenticated TCP port `8780` replies. | Remove all `NSUnarchiver` / non-secure `NSKeyedUnarchiver` calls; migrate ROI/metadata serialization to JSON/plist or `NSKeyedUnarchiver` with `requiresSecureCoding = YES` and strict class allowlists. |
| **SEC-05** | **Critical** | `0-click Network` (when enabled) | [`Horos/Sources/BonjourPublisher.m#L143`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/BonjourPublisher.m#L143), `#L311-L387`, `#L492-L1012` | **Complete auth bypass on Bonjour Database Sharing (`_osirixdb._tcp.`, port `8780`):** Unencrypted TCP listener; `PASWD` does not set or enforce any session auth state. Unauthenticated peers can execute `DATAB` (full SQLite DB dump), `DICOM` (arbitrary `/` file read), `MFILE`, `SENDD`/`SENDG` (file write), `SETVA` (Core Data mutation), and `DCMSE` (outbound C-STORE SSRF). | Disable or bind localhost by default; enforce TLS + per-connection authenticated state before dispatching any command, remove arbitrary `/` path reads, or retire port `8780` sharing. |
| **SEC-06** | **Critical** | `0-click Network` (when enabled) | [`Horos/Sources/DefaultsOsiriX.m#L986-L987`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DefaultsOsiriX.m#L986-L987); [`WebPortal.mm#L588-L592,L749-L764`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortal.mm#L588-L592); [`WebPortalConnection.mm#L307-L335,L469-L477,L631,L1087-L1103`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalConnection.mm#L307-L335); [`WebPortalConnection+Data.mm#L255-L281,L411-L454,L1725-L1853,L2033-L2058`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalConnection+Data.mm#L255-L281); [`WebPortalResponse.mm#L86-L88,L254,L350,L401-L410`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalResponse.mm#L86-L88) | **Web Portal (`0.0.0.0:3333`) auth bypasses, traversal, injection, & SSTI/XSS:** Unauthenticated & HTTP by default when toggled on; predictable 31-bit `random()` + MD5 `OSID` & timestamp-MD5 tokens; missing cookie flags; WADO 3-UID auth bypass; `DicomImage` IDOR; broken `//../` traversal filter; `NSPredicate` injection (`searchID`/`searchAccessionNumber`); SSTI + XSS via `%Error%`/`%Message%`; no CSRF (`/quitOsiriX` GET). | Require `passwordWebServer=1` & HTTPS (`encryptedWebServer=1`) by default; use `SecRandomCopyBytes` SIDs + `HttpOnly; Secure; SameSite=Strict`; fix traversal via canonicalized prefix containment; remove WADO/IDOR bypasses; parameterize `NSPredicate`s; HTML-escape template outputs; add CSRF tokens. |
| **SEC-07** | **Critical** | `1-click URL` -> `0-click Network` | [`Horos/Sources/AppController.m#L2375-L2470`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/AppController.m#L2375-L2470), `#L4095-L4097`; [`XMLRPCMethods.mm#L71-L144,L185-L234,L521-L648,L727-L738`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/XMLRPCMethods.mm#L71-L144); [`DefaultsOsiriX.m#L984-L985`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DefaultsOsiriX.m#L984-L985) | **`horos://`/`osirix://` URL scheme & unauthenticated `0.0.0.0:8080` XML-RPC server:** Clicking any `horos://` web link prompts to permanently set `httpXMLRPCServer=YES`, opening unauthenticated TCP `0.0.0.0:8080`. `FindObject:`/`DBWindowFind` passes `request` raw to `[NSPredicate predicateWithFormat:]` (`NSPredicate` injection) and honors `execute:"Delete"` (remote deletion of all studies via `request="1==1"`), `KillOsiriX` DoS, `DownloadURL` SSRF/`.osirixzip` ingestion, and `OpenDatabase`. URL links also invoke `XMLRPCServer methodCall:` directly; `AppController.m:2453-2455` has `NSUInteger` underflow / OOB `characterAtIndex:0`. | Bind XML-RPC to `127.0.0.1` with explicit token/auth or remove remote TCP listener; remove `execute:"Delete"` and raw `predicateWithFormat:request`; validate `URL` scheme/allowlist; fix `value.length` bounds check before `characterAtIndex:0` and `substringWithRange:`. |
| **SEC-08** | **Critical** | `0-click File/Thumbnail` / `1-click File/URL` | [`DCM Framework/DCMPixelDataAttributeJPEG8.m#L510-L529`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttributeJPEG8.m#L510-L529); [`JPEG12.m#L454-L482`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttributeJPEG12.m#L454-L482); [`JPEG16.m#L339-L368`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttributeJPEG16.m#L339-L368) | **Heap buffer overflows & `exit(1)` in IJG 8/12/16-bit JPEG decoders:** Output `NSMutableData` is sized from DICOM `_rows * _columns * _samplesPerPixel`, while `jpeg_read_scanlines` writes `output_height * output_width * output_components` from the JPEG SOF header with zero dimension check. Corrupt JPEGs call default `error_exit` -> `exit(1)`. | Enforce `output_width == _columns && output_height == _rows && output_components == _samplesPerPixel` using overflow-checked `size_t` math; install `setjmp` `error_exit` handlers. |
| **SEC-09** | **Critical** | `0-click File/Thumbnail` / `1-click File/URL` | [`DCM Framework/DCMPixelDataAttribute.mm#L1307-L1425`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttribute.mm#L1307-L1425) | **Heap buffer overflow & OOB read in `convertRLEToHost:`:** Unchecked `offsetTable` indices, unchecked `position` reads, unchecked `newData[j++]` / `newData[j+=2]` write loops (up to 127 controlled bytes past end of heap buffer per run), and 32-bit `int` `decompressedLength` overflow. | Rewrite `convertRLEToHost:` with `size_t` bounds validation on `offsetTable`, `[rleData length]`, and `j < decompressedLength`. |
| **SEC-10** | **Critical** | `0-click File/Thumbnail` / `1-click File/URL` | `GDCM 3.0.14`/`3.0.9`, `OpenJPEG 2.3.0`/`2.5.0`, `Grok 2.3.0`, `LibTIFF 4.0.3`/`4.0.9`, `libpng 1.2.44`/`1.6.29`/`1.6.38`, `libjpeg-turbo 1.5.3`, `Expat 1.95.2`/`2.0.0`, `zlib 1.2.3`, `FreeType 2.4.7`, `LZ4 1.8.0`, `Binaries/Ming` | **Severe CVEs in bundled codecs & libraries:** `GDCM` (`CVE-2024-22373` CVSS 8.1, `CVE-2024-22391`, `CVE-2025-11266`); `OpenJPEG 2.3.0` (`CVE-2020-8112` CVSS 8.8) & `Grok 2.3.0` link collision; `LibTIFF` (`CVE-2018-8905` CVSS 8.8, `CVE-2023-52356`); `libpng` (`CVE-2015-8472`, `CVE-2025-65018`); `libjpeg-turbo` (`CVE-2020-17541` CVSS 8.8); `Expat` (`CVE-2022-25236` CVSS 9.8, `CVE-2024-8176`); `zlib` (`CVE-2022-37434`); `FreeType` (`CVE-2014-9674` CVSS 9.8); `LZ4` (`CVE-2021-3520` CVSS 9.8). | Upgrade `GDCM >= 3.2.2`, `OpenJPEG > 2.5.0`, `CharLS`; resolve `Grok` vs `OpenJPEG` link collision; retire `Binaries/Ming`; switch VTK/ITK/GDCM to system/current `libtiff`, `libpng`, `libjpeg-turbo`, `expat`, `zlib`, `freetype`, `lz4` (or upgrade VTK/ITK). |
| **SEC-11** | **High** | `Network MITM` | [`Horos/Sources/DefaultsOsiriX.m#L885,L1002`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DefaultsOsiriX.m#L885); [`url.h#L49,L63-L66,L84-L88`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/url.h#L49); [`AppController.m#L4437-L4443`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/AppController.m#L4437-L4443); [`PluginManager.m#L1625-L1741`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/PluginManager.m#L1625-L1741); [`PluginManagerController.m#L457-L501,L817-L863,L1025-L1129`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/PluginManagerController.m#L457-L501); [`Horos/Info.plist#L255-L259`](file:///Users/jarrelscy/src/external/horos/Horos/Info.plist#L255-L259) | **Cleartext HTTP Plugin Auto-Update -> MITM RCE & Disabled ATS:** `checkForUpdatesPlugins=1` and `CheckHorosUpdates=1` poll `http://www.horosproject.org/...` XML plists (`NSAllowsArbitraryLoads=YES`). Plugin updates download `.zip` over HTTP, unzip, and `[NSBundle load]` unsigned Mach-O code with zero signature/hash check. | Remove `NSAllowsArbitraryLoads=YES`; move update checks & plugin catalogs to HTTPS; require cryptographic signature + SHA-256 verification before loading any downloaded plugin. |
| **SEC-12** | **High** | `Network MITM` | `OpenSSL` (`ff238172e2`, `1.1.1r-dev`); [`Horos/Sources/WADODownload.m#L48-L51,L333-L336`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WADODownload.m#L48-L51); [`DCMTKQueryNode.mm#L367-L368,L997-L1001`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMTKQueryNode.mm#L367-L368) | **EOL `OpenSSL 1.1.1r-dev` & unconditional WADO HTTPS trust bypass:** OpenSSL 1.1.1 reached EOL 2023-09-11 (`CVE-2023-0286`, `CVE-2023-0215`, `CVE-2022-4450`, `CVE-2023-0464`, `CVE-2023-5678`). WADO/DICOMweb calls private `[NSURLRequest setAllowsAnyHTTPSCertificate:YES forHost:]`, enabling trivial active MITM of PHI and credentials. | Upgrade OpenSSL to `3.0 LTS` / `3.3+` (or Security/Network.framework); delete all `setAllowsAnyHTTPSCertificate:YES` calls (use explicit user-pinned certs for self-signed PACS). |
| **SEC-13** | **High** | `0-click File/Thumbnail` / `1-click File/URL` | [`Horos/Sources/DCMPix.m#L3539,L3561,L6565-L6566,L6643-L6644,L6767-L6789`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMPix.m#L6565-L6566); [`DCMPixelDataAttribute.mm#L1442,L3259-L3267,L3331,L3384-L3391,L3469`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttribute.mm#L3331); [`OPJSupport.cpp#L365,L460-L467,L526,L560,L574`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/OPJSupport.cpp#L460-L467) | **32-bit `int` multiplication overflows & LP64 pointer-stride bug:** `height * width * bpp` wraps 32-bit `int` before `malloc()`, followed by multi-GB `vImageConvert_16UToF`/`memcpy`. `DCMPixelDataAttribute.mm` also casts 32-bit offset table bytes to 64-bit `unsigned long *` on `arm64`, reading 2x OOB. | Use overflow-checked 64-bit `size_t` arithmetic (`os_mul_overflow` / `std::numeric_limits`) for all pixel allocations; fix `unsigned long *` to `uint32_t *`; validate `cstr_info` and component dimensions in `OPJSupport.cpp`. |
| **SEC-14** | **High** | `0-click File/Thumbnail` / `1-click File/URL` | [`DCM Framework/DCMObject.m#L1044-L1085`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMObject.m#L1044-L1085); [`DCMDataContainer.m#L106-L143,L1051,L1100-L1108`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMDataContainer.m#L106-L143) | **Infinite-loop DoS & unsafe `SIGBUS`/`SIGFPE` `siglongjmp`:** `readNewSequenceAttribute:` swallows `DCMInvalidLengthException` with `// break; // Horos bug #210`, hanging at 100% CPU on truncated `0xFFFFFFFF` sequences (including in Spotlight `mdworker`). `DCMDataContainer` installs process-global signal handlers calling non-async-signal-safe `NSLog` + `siglongjmp` and has unchecked `vl`/`elementLength + 1024`. | Restore `break;` in `DCMObject.m:1075`; remove process-global `SIGBUS`/`SIGFPE` `siglongjmp` handlers; validate `vl` via `testForLength:` with 64-bit overflow checks. |
| **SEC-15** | **High** | `1-click File/URL` | [`Horos/Sources/DicomFile.mm#L687-L717,L1503-L1687`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomFile.mm#L687-L717); [`DCMPix.m#L4734-L4900,L7315-L7460,L7750-L7800`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMPix.m#L7315-L7460); [`NIfTI_Library/nifti1_io.c#L6082-L6250`](file:///Users/jarrelscy/src/external/horos/NIfTI_Library/nifti1_io.c#L6082-L6250); [`DicomDatabase.mm#L3074-L3082`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomDatabase.mm#L3074-L3082) | **Null dereferences, OOB `memcpy`, & underflows in NIfTI / Analyze / LSM / WADO-RS:** `NIfTI` header/data pointers dereferenced without `NULL` check; negative/huge `dim[1]`/`dim[2]` overflow `malloc`; `case 16`/`case 64` logs length mismatch then `memcpy`s OOB anyway; `LSM` trusts raw file offsets without bounds/`FILE*` checks; `nifti_image_to_ascii` `sprintf`s into fixed 65534-byte buffer; WADO-RS multipart parser triggers `NSRangeException` / `NSUInteger` underflows. | Add `NULL` checks after `nifti_read_header`/`nifti_image_read` and `fopen`; reject negative/overflowing dimensions and abort before `memcpy`; harden `LSM`, `nifti_image_to_ascii`, and WADO-RS boundary math; add libFuzzer + ASan/UBSan harness. |
| **SEC-16** | **High** | `0-click File/Thumbnail` / `Local` | [`Decompress/Decompress.mm#L808-L833`](file:///Users/jarrelscy/src/external/horos/Decompress/Decompress.mm#L808-L833); [`StructuredReport.mm#L647-L656`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/StructuredReport.mm#L647-L656); [`StructuredReportController.mm#L308-L343`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/StructuredReportController.mm#L308-L343); [`DicomFile.mm#L2041-L2076`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomFile.mm#L2041-L2076); [`PluginManagerController.m#L300-L318`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/PluginManagerController.m#L300-L318); [`SplashScreen.m#L133-L177`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/SplashScreen.m#L133-L177); [`IChatTheatreDelegate.h#L16,L22`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/IChatTheatreDelegate.h#L16) | **Deprecated WebKit1 `WebView` with JS enabled on `/tmp` SR files:** `dsr2html` writes to predictable `/tmp/dicomsr_osirix/<name>.xml` (symlink/pre-creation race) and spawns `Decompress pdfFromURL`, which renders `file://` content in legacy `WebView` with `JavaScriptEnabled: YES`. 4 additional Horos classes use legacy `WebView`. | Replace all legacy `WebView` instances with `WKWebView` (JS disabled for SR/local content); replace `/tmp/dicomsr_osirix/` and `/tmp/<StudyUID>.html` with `mkdtemp` in `NSTemporaryDirectory()`. |
| **SEC-17** | **High** | `Local` / `0-click File/Thumbnail` | `Horos.xcodeproj/project.pbxproj#L13300`; `DicomImporter/GetMetadataForFile.m`; `Decompress/Decompress.mm` | **App Sandbox disabled in Release (`ENABLE_APP_SANDBOX = NO`):** Main `Horos.app`, `Decompress`, and `DicomImporter` run unsandboxed with full user filesystem, Keychain, and network access while parsing untrusted DICOMs in-process. | Re-enable App Sandbox (or document exact blockers) and isolate untrusted DICOM/pixel decoding and `DicomImporter` inside a sandboxed XPC service. |
| **SEC-18** | **High** | `Local` | `Horos.xcodeproj/project.pbxproj#L13293-L13301`; [`Horos/Sources/PluginManager.m#L568-L600,L833-L936`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/PluginManager.m#L568-L600) | **Dangerous Release entitlements & unsigned plugin loading:** Built `Horos.app` carries `com.apple.security.get-task-allow=true` (enables arbitrary `task_for_pid` debugging/injection), `com.apple.security.cs.disable-library-validation=true`, and `automation.apple-events=true`. `+isPluginBundleSignatureValid:` hardcodes `return YES`, loading arbitrary unsigned bundles from `--LoadPlugin`, `~/Library/Application Support/Horos/Plugins/`, etc. | Strip `get-task-allow` from Release builds; implement real `SecCodeCheckValidity` + explicit user approval / Team ID validation in `+isPluginBundleSignatureValid:`; restrict `--LoadPlugin`. |
| **SEC-19** | **High** | `Network MITM` / `Local` | [`Horos/Sources/DICOMTLS.h#L48-L52`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DICOMTLS.h#L48-L52); [`DICOMTLS.m#L44-L98,L130-L156`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DICOMTLS.m#L44-L98); [`cocoahttpserver/DDKeychain.m#L186-L286,L788-L831,L1031-L1066,L1141-L1148`](file:///Users/jarrelscy/src/external/horos/cocoahttpserver/DDKeychain.m#L186-L286); [`DCMTKQueryRetrieveSCP.mm#L422-L512`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMTKQueryRetrieveSCP.mm#L422-L512) | **DICOM TLS & WebPortal HTTPS key/cipher weaknesses:** DICOM TLS exports private keys/certs to `/tmp/TLSKey*`/`/tmp/TLSCert*` via `/usr/bin/openssl pkcs12 -passin pass:... -passout pass:...` (exposing passphrase in `ps`), defaults to `IgnorePeerCertificate`, and offers `NULL`/`EXPORT`/`RC4`/`DES`/`DH_anon` ciphers. `DDKeychain createNewIdentity` generates 1024-bit RSA with hardcoded `pass:password`. | Use `0700` per-user temp dirs (`NSTemporaryDirectory()`) or in-memory BIOs without CLI `-passin`/`-passout`; default to `VerifyPeerCertificate`; restrict ciphers to TLS 1.2+ AEAD suites; upgrade `DDKeychain` keys to 2048/4096-bit RSA or P-256 ECDSA. |
| **SEC-20** | **Medium** | `Network MITM` / `Local` | [`Horos/Sources/AppController.m#L5875-L5898`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/AppController.m#L5875-L5898); [`OSILocationsPreferencePanePref.m#L448-L509`](file:///Users/jarrelscy/src/external/horos/Preference%20Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.m#L448-L509); [`DCMTKQueryNode.mm#L989-L992`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMTKQueryNode.mm#L989-L992); [`NSUserDefaults+OsiriX.mm#L200-L203`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/NSUserDefaults+OsiriX.mm#L200-L203); [`WebPortalUser.mm#L102-L240`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalUser.mm#L102-L240); [`PSGenerator.m#L55,L80`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/PSGenerator.m#L55) | **Hardcoded SMTP secrets, leaked defaults, & weak credential storage:** Hardcoded Gmail SMTP creds (`horoscrashreport@gmail.com` / `wmN-7eh-47N-AxJ`); `anonymizePreferencesForFeedbackReport:` returns `NSUserDefaults` unmodified (including `WADOPassword` and `bonjourPassword`); WADO creds embedded in URLs; `WebPortalUser` uses unsalted `SHA1(password + username)`, min length 4, and `srandom(time(NULL))` password generation. | Remove hardcoded SMTP credentials; strip sensitive keys in `anonymizePreferencesForFeedbackReport:`; move `WADOPassword` & `bonjourPassword` to macOS Keychain; migrate `WebPortalUser` to salted PBKDF2/Argon2/bcrypt. |
| **SEC-21** | **Medium** | `1-click File/URL` | [`Horos/Sources/Reports.m#L389-L483,L704-L742,L839-L843`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/Reports.m#L389-L483); [`QTExportHTMLSummary.m#L134-L371`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/QTExportHTMLSummary.m#L134-L371); [`BrowserController.m#L923,L970`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/BrowserController.m#L923); [`WebPortalConnection.mm#L727-L761,L963`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalConnection.mm#L727-L761); [`BLAuthentication.m#L357-L363`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/BLAuthentication.m#L357-L363) | **Unescaped report template injection, predictable `/tmp` ZIP extraction, & `popen`:** `Reports.m` and `QTExportHTMLSummary.m` inject raw DICOM tags into `.odt`/`.pages` XML, RTF, and HTML; ZIP uploads/imports extract into fixed `/tmp/unzip_folder` and `/tmp/osirixUnzippedFolder`; `BLAuthentication.m` interpolates `forProcess` into `popen("/bin/ps ... | grep ...")`. | Escape XML/RTF/HTML entities in all DICOM tag substitutions; use unique `mkdtemp` directories for ZIP extraction; replace `popen` with `sysctl`/`NSRunningApplication`. |
| **SEC-22** | **Medium** | `Network MITM` | [`Horos/Sources/DefaultsOsiriX.m#L1050-L1051`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DefaultsOsiriX.m#L1050-L1051); [`DCMNetServiceDelegate.m#L297-L303`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMNetServiceDelegate.m#L297-L303); [`BonjourBrowser.m#L138-L152`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/BonjourBrowser.m#L138-L152) | **Cleartext HTTP Bonjour/DICOM node list sync:** Fetches `http://list.dicom.dcm/DICOMNodes.plist` and `OsiriXDB.plist` via `[NSArray arrayWithContentsOfURL:]` over HTTP, allowing MITM injection of rogue DICOM/Bonjour servers. | Switch default sync URLs to HTTPS or disable unauthenticated remote node list auto-sync. |
| **SEC-23** | **Medium** | `Local` / `0-click File/Thumbnail` | Build log (`A808D856-...xcactivitylog`); `DCMTK.build/PatchedSource`; `NIfTI_Library/`; `Horos/Sources/`; `Binaries/dcmtk-source/` | **274 `sprintf` build warnings & 790+ unsafe C call sites:** All 274 `sprintf` compiler warnings originate in `DCMTK.build/PatchedSource` (`dcmnet`: 111, `dcmpstat`: 65, `dcmdata`: 43, etc.); 618+ unsafe calls in `Binaries/dcmtk-source/`, 95 in `NIfTI_Library/`, and 78 in `Horos/Sources/`. | Replace `sprintf`/`strcpy`/`strcat` on all untrusted-input paths with `snprintf`/`strlcpy`/`std::string` and upgrade DCMTK. |
| **SEC-24** | **Low** | `Local` / Build Integrity | `Horos.xcodeproj`; `Decompress/` | **`Decompress` standalone binary Team ID code-signing mismatch:** `Decompress` encounters a Team ID signing mismatch when loading `DCM.framework` outside the main bundle context unless both targets are signed consistently with matching Team IDs / bundle embedding. | Align signing settings/Team IDs or embed/load `DCM.framework` with consistent `@rpath` and bundle-relative signing. |
| **SEC-25** | **Low** | `Local` / Supply-Chain Hygiene | `Horos.xcodeproj/project.pbxproj#L3316`; `Binaries/homephone.framework`; `Binaries/dciodvfy`; `Binaries/Jasper/`; `Papyrus3/`; `Binaries/SecureHTTPServer.zip`; `Binaries/weasis/` | **Stale `x86_64` binaries & dead vulnerable source trees:** `homephone.framework` (`x86_64`-only, unlinked because `USEHOMEPHONE` is unset) is still copied into `Horos.app`; `dciodvfy` is `x86_64`-only (Rosetta 2); `JasPer 1.701.0` (critical CVEs), `Papyrus3` stubs, and `SecureHTTPServer.zip` remain in-tree; `weasis-portable-3.6.0.zip` ships 2020 OSGi/OpenCV 4.2.0 JARs. | Remove `homephone.framework` from `Copy Frameworks` and `#if USEHOMEPHONE` dead code; delete `Binaries/Jasper`, `DCM Framework/jasper`, `Papyrus3` stubs, and `SecureHTTPServer.zip`; update/re-evaluate `dciodvfy` and `weasis`. |

---

## 2. Dependency Inventory & Published Advisories (CVEs & Vendor Notes)

### 2.1 Critical Architectural & Supply-Chain Discoveries

1. **Dual-DCMTK Split (`3.5.3/3.5.4` In-Process vs. `3.6.7` CLI Tools Only):**
   - Although the `DCMTK` git submodule (`DCMTK-3.6.7`, commit `a137f1aff4`) is built by CMake and its CLI binaries (`dcmdump`, `dcmprscu`, `dcmpsprt`, `dsr2html`, `echoscu`) are copied into `Horos.app/Contents/Resources/`, **the `Horos` application binary does NOT link `DCMTK.build/Install/lib/*.a`**.
   - Instead, `Horos.xcodeproj` sets `USER_HEADER_SEARCH_PATHS` to `Binaries/dcmtk-source` and compiles the `.cc` sources from **`Binaries/dcmtk-source/`** (a ~2005–2006 **DCMTK `3.5.3` / `3.5.4`** tree with backported `dcmjpls` and IJG `6b`) directly into `Horos` (verified via `dcasccff.d`, `tlslayer.o`, `dul.o`, `dimse.o`). Horos's core DICOM network stack (`dcmnet`), TLS layer (`dcmtls`), Query/Retrieve (`dcmqrdb`), and DICOM parser (`dcmdata`) therefore run ~20-year-old DCMTK code.
2. **End-of-Life Cryptography (`OpenSSL 1.1.1r-dev`):**
   - Statically linked at commit `ff238172e2` (`OpenSSL_1_1_1q-11`, `OPENSSL_VERSION_TEXT "OpenSSL 1.1.1r-dev"`, July 2022). OpenSSL 1.1.1 reached **End of Life on 2023-09-11** (final public release `1.1.1w`), missing fixes from `1.1.1t`–`1.1.1w` and all post-EOL advisories.
3. **2010 Prebuilt Static Libraries (`Binaries/Ming/`):**
   - `Horos` links four 2010-era MacPorts universal (`i386`/`x86_64`) static archives: `libmingOsiriX.a` (**Ming 0.4.3**), `libpng12OsiriX.a` (**libpng 1.2.44**), `libfreetypeOsiriX.a`, and `libgifOsiriX.a`.
4. **Multi-Version Codec & Parser Sprawl:**
   - **libtiff:** `4.0.3` (ITK) and `4.0.9` (VTK) — both compiled into `Horos`.
   - **libpng:** `1.2.44` (`Binaries/Ming`), `1.6.29` (VTK), and `1.6.38.git` (ITK) — all three compiled/linked.
   - **Expat:** `1.95.2` (ITK) and `2.0.0` (GDCM) — both compiled (`ITK_USE_SYSTEM_EXPAT=OFF`, `GDCM_USE_SYSTEM_EXPAT=OFF`).
   - **zlib:** `1.2.3` compiled inside GDCM (`GDCM_USE_SYSTEM_ZLIB=OFF`), while Horos/VTK/ITK/DCMTK use macOS system `libz.1.dylib` (`1.2.12`).
   - **OpenJPEG / Grok Collision:** `OpenJPEG 2.5.0` is linked by `Horos` (Release), `DCM.framework`, and `GDCM 3.0.14`, while **ITK 5.2.1 bundles GDCM 3.0.9 + OpenJPEG 2.3.0** (`libitkgdcmopenjp2-5.2.a`) and **`Grok 2.3.0`** (Jan 2018) builds a colliding `libopenjp2.a` placed first in `LIBRARY_SEARCH_PATHS` for `Decompress` (Release) and `Horos` (Debug).
   - **JPEG (`libjpeg` / `libjpeg-turbo`):** `libjpeg-turbo 1.5.3` (VTK), `IJG 8b` (ITK), and `IJG 6b` (`Binaries/dcmtk-source`, GDCM 3.0.14, ITK-GDCM 3.0.9).

### 2.2 Complete Dependency Version & Linkage Inventory

#### Git Submodules (`.gitmodules`)

| Submodule | Exact Commit | Tag / Version | Build Target / Cache Configuration | Linked / Shipped in `Horos.app` |
|---|---|---|---|---|
| **OpenSSL** | `ff238172e2` | `OpenSSL_1_1_1q-11` (`1.1.1r-dev`, `0x10101120L`) | `OpenSSL` target (`libssl.a`, `libcrypto.a`) | **Yes** — statically linked into `Horos` (`-lssl -lcrypto`) |
| **DCMTK** | `a137f1aff4` | `DCMTK-3.6.7` (`VERSION`: `3.6.7`) | `DCMTK` target (`DCMTK_WITH_OPENSSL=ON`, `WITH_ZLIB=ON`, `WITH_XML=ON`, `WITH_ICONV=ON`, `WITH_TIFF=OFF`, `WITH_PNG=OFF`, `WITH_OPENJPEG=OFF`) | **CLI tools only** (`dcmdump`, `dcmprscu`, `dcmpsprt`, `dsr2html`, `echoscu` in `Contents/Resources/`). **Not linked** by `Horos` binary (uses `Binaries/dcmtk-source` `3.5.3/3.5.4` instead). |
| **GDCM** | `9fb0642b7a` | `v3.0.14` (`CMakeLists.txt`: `3.0.14`) | `GDCM` target (`BUILD_SHARED_LIBS=OFF`, `GDCM_USE_JPEGLS=ON`, `GDCM_USE_SYSTEM_OPENJPEG=ON`) | **Yes** — merged into `libGDCM.a`, linked into `Horos` and `Decompress` |
| **OpenJPEG** | `e3f07dcc07` | `v2.5.0-13` (`CMakeLists.txt`: `2.5.0`) | `OpenJPEG` target (`libopenjp2.a`, `BUILD_STATIC_LIBS=ON`) | **Yes** — linked into `Horos` (Release), `DCM.framework`, and `GDCM` |
| **Grok** | `0f76d791fe` | `2.3.0` (`2018-01-22`) | `Grok` target (outputs `Grok.build/Install/lib/libopenjp2.a`) | **Yes (Decompress / Debug)** — `Grok.build/Install/lib` precedes `OpenJPEG` in `Decompress` (Release) and `Horos` (Debug) `LIBRARY_SEARCH_PATHS` |
| **CharLS** | `29f39e6aa1` | `2.0.0` (`2016-05-18`) | `CharLS` target (`libCharLS.a`, `BUILD_SHARED_LIBS=OFF`) | **Yes** — linked into `Horos`, `DCM.framework`, `Decompress`, and included by `Binaries/dcmtk-source/dcmjpls` |
| **ITK** | `8be208ee1f` | `v5.2.1` | `ITK` target (`ITK_BUILD_DEFAULT_MODULES=OFF`, `ITK_USE_SYSTEM_ZLIB=ON`, all other `ITK_USE_SYSTEM_*=OFF`) | **Yes** — merged into `libITK.a`, linked into `Horos` |
| **VTK** | `e3de2c35c9` | `v8.2.0` (`vtkVersion.cmake`: `8.2.0`) | `VTK` target (`VTK_USE_SYSTEM_ZLIB=ON`, `_EXPAT=ON`, `_EIGEN=ON`, other `_USE_SYSTEM_*=OFF`) | **Yes** — merged into `libVTK.a`, linked into `Horos` |
| **FeedbackReporter** | `92230feade` | `2.0` (`1.3.0-226-g92230fe`, 2019) | `FeedbackReporter` target | **Yes** — embedded in `Contents/Frameworks/FeedbackReporter.framework` |

*(Nested submodules observed in `git submodule status --recursive`: `GDCM/Testing/Data`, `VTK/ThirdParty/vtkm/vtk-m`, and test/CI submodules `OpenSSL/boringssl`, `OpenSSL/krb5`, `OpenSSL/pyca-cryptography`, `OpenSSL/wycheproof` are not compiled into Horos.)*

#### In-Tree & `Binaries/` Dependencies

| Component | Path | Exact Version / Build Info | Status in `Horos.app` |
|---|---|---|---|
| **DCMTK (in-tree)** | `Binaries/dcmtk-source/` | `cfunix.h`: `3.5.3` / `dcuid.h`: `3.5.4` (`OFFIS_DCMTK_VERSION_NUMBER 354`), plus `dcmjpls` (`CharLS Rev 55020 (modified)` header) & `libijg8`/`12`/`16` (`62` / IJG 6b) | **Compiled & Linked into `Horos`** (`dcmdata`, `dcmimage`, `dcmimgle`, `dcmjpeg`, `dcmjpls`, `dcmnet`, `dcmpstat`, `dcmqrdb`, `dcmsign`, `dcmsr`, `dcmtls`, `ofstd`) |
| **Ming + Companion Libs** | `Binaries/Ming/` | `libmingOsiriX.a` (`MING_VERSION_TEXT "0.4.3"`), `libpng12OsiriX.a` (`libpng 1.2.44`, June 26, 2010), `libfreetypeOsiriX.a` (2010 MacPorts), `libgifOsiriX.a` (2010 MacPorts `GIFLIB`); `i386`/`x86_64` fat `.a` | **Linked into `Horos`** (Frameworks build phase) and search-pathed by `Decompress` |
| **NIfTI Library** | `NIfTI_Library/` | `nifti1_io.c`: `"nifti library version 1.43 (7 July, 2010)"` + `znzlib.c` | **Compiled & Linked into `Horos`** (`nifti1_io.o`) |
| **CocoaHTTPServer** | `cocoahttpserver/` | Robbie Hanson SimpleHTTPServer + `AsyncSocket` + `SSCrypto` + `DDKeychain`; last commit `5dde35703` ("OpenSSL 1.1.1 adaptations") | **Compiled & Linked into `Horos`** (`HTTPServer.o`, `AsyncSocket.o`, `SSCrypto.o`, `DDKeychain.o`, etc.) |
| **Weasis Portable** | `Binaries/weasis/` & `weasis-portable-3.6.0.zip` | **Weasis 3.6.0** (March 2020); Apache Felix (`gogo.runtime 1.1.2`, `configadmin 1.9.16`, `scr 2.1.16`, `bundlerepository 2.0.10`), `weasis-opencv-core 4.2.0-dcm`, `slf4j-api 1.7.29`, `jaxb-osgi 2.3.2`, `jakarta.json 1.1.5`, `org.apache.sling.commons.log 3.0.2-r5`, `docking-frames 1.1.3p1`, `bundle-i18n 2.0.0` | **Bundled** in `Horos.app/Contents/Resources/weasis` |
| **dciodvfy** | `Binaries/dciodvfy` (& `.zip`) | David Clunie's `dicom3tools` (`dciodvfy`), Mach-O 64-bit `x86_64` binary dated `2020-03-18` | **Bundled** in `Horos.app/Contents/Resources/dciodvfy` |
| **homephone.framework** | `Binaries/homephone.framework` | `io.horoscloud.homephone` `1.0.0` (build `20180205`, SDK `macosx10.13`, `x86_64`-only) | **Bundled** in `Contents/Frameworks/homephone.framework` (not linked; `USEHOMEPHONE` undefined) |
| **3DconnexionClient.framework** | `Binaries/3DconnexionClient.framework` | `com.3dconnexion.driver.client` `10.2.0` (SDK `macosx10.9`, 2014) | **Weak-linked & Embedded** in `Contents/Frameworks/3DconnexionClient.framework` |
| **JasPer** | `Binaries/Jasper/` & `DCM Framework/jasper/` | `JAS_VERSION "1.701.0"` (+ bundled IJG `62`/6b in `DCM Framework/jasper/jpg/`); `libjasper.a.zip` contains `libjasper2.a` (2010-07-13) | **Present in tree only** (not linked by `Horos`, `DCM.framework`, or `Decompress`; `jasper.h` import commented out) |
| **Papyrus3** | `Papyrus3/` | Headers + `PapyVars3.c` only (no `.c` decoder files in repo) | **Headers only** (`MPR2DController.mm`/`VRControllerVPRO.mm` import `Papyrus3.h`; `PapyVars3.o` not built) |
| **SecureHTTPServer.zip** | `Binaries/SecureHTTPServer.zip` | 2007 archive of `SimpleHTTPServer` | **Unused archive** (superseded by `cocoahttpserver/`) |

#### Bundled Third-Party Libraries Inside VTK 8.2.0, ITK 5.2.1, GDCM 3.0.14, and DCMTK

Verified from `build/Build/Intermediates.noindex/Horos.build/Release/*.build/CMake/CMakeCache.txt`, `Install/lib/`, and `otool -L Horos`:

| Library | VTK 8.2.0 (`VTK.build`) | ITK 5.2.1 (`ITK.build`) | GDCM 3.0.14 (`GDCM.build`) | DCMTK (`Binaries/dcmtk-source` vs `3.6.7`) |
|---|---|---|---|---|
| **libtiff** | **4.0.9** (`libvtktiff-8.2.a`, `USE_SYSTEM=OFF`) | **4.0.3** (`libitktiff-5.2.a`, `USE_SYSTEM=OFF`) | N/A | `DCMTK_WITH_TIFF=OFF` |
| **libpng** | **1.6.29** (`libvtkpng-8.2.a`, `USE_SYSTEM=OFF`) | **1.6.38.git** (`libitkpng-5.2.a`, `USE_SYSTEM=OFF`) | N/A | `DCMTK_WITH_PNG=OFF` |
| **libjpeg** | **libjpeg-turbo 1.5.3** (`JPEG_LIB_VERSION 80`, `libvtkjpeg-8.2.a`) | **IJG 8b** (`JPEG_LIB_VERSION 80`, `libitkjpeg-5.2.a`) + **IJG 6b** inside `itkgdcmjpeg` | **IJG 6b** (`JPEG_LIB_VERSION 62`, `libgdcmjpeg8/12/16.a`) | **IJG 6b** (`62`) in `dcmtk-source/dcmjpeg` and `3.6.7` (`libijg8/12/16.a`) |
| **zlib** | **macOS System `libz.1.dylib`** (`USE_SYSTEM=ON`) | **macOS System `libz.1.dylib`** (`USE_SYSTEM=ON`) | **1.2.3** (`libgdcmzlib.a`, `GDCM_USE_SYSTEM_ZLIB=OFF`) | **macOS System `libz.1.dylib`** (`DCMTK_WITH_ZLIB=ON`) |
| **Expat** | **macOS System** (`VTK_USE_SYSTEM_EXPAT=ON`; bundled `2.2.5` not built) | **1.95.2** (`libITKEXPAT-5.2.a`, `USE_SYSTEM=OFF`) | **2.0.0** (`libgdcmexpat.a`, `GDCM_USE_SYSTEM_EXPAT=OFF`) | N/A |
| **libxml2** | **Not built** (`VTK/ThirdParty/libxml2` unused) | N/A | N/A | **macOS System `libxml2.2.dylib`** (`DCMTK_WITH_XML=ON` in 3.6.7 & `Horos` links `/usr/lib/libxml2.2.dylib`) |
| **FreeType** | **2.4.7** (`libvtkfreetype-8.2.a`, `USE_SYSTEM=OFF`) | N/A | N/A | N/A |
| **OpenJPEG** | N/A | **2.3.0** (`libitkgdcmopenjp2-5.2.a` inside `ITK/GDCM`) | **External OpenJPEG 2.5.0** (`GDCM_USE_SYSTEM_OPENJPEG=ON`) | `DCMTK_WITH_OPENJPEG=OFF` |
| **CharLS** | N/A | **2.0.0** (`libitkgdcmcharls-5.2.a` inside `ITK/GDCM`) | **2.0.0** (`libgdcmcharls.a`, `USE_SYSTEM=OFF`) | `CharLS Rev 55020 (mod)` wrapper in `dcmtk-source/dcmjpls` (`3.6.7` builds `libdcmtkcharls.a`) |
| **GDCM (nested)** | N/A | **3.0.9** (`libitkgdcm*.a`, `ITK_USE_SYSTEM_GDCM=OFF`) | (is GDCM 3.0.14) | N/A |
| **NIfTI** | N/A | **1.44** (2013, `libITKniftiio-5.2.a`) | N/A | N/A |
| **Eigen3** | `VTK_USE_SYSTEM_EIGEN=ON` (bundled `3.3.4` not built) | **3.3.9** (`ITKInternalEigen3`, `USE_SYSTEM=OFF`) | N/A | N/A |
| **LZ4** | **1.8.0** (`libvtklz4-8.2.a`, `USE_SYSTEM=OFF`) | N/A | N/A | N/A |
| **LZMA (XZ Utils)** | **5.2.3** (`libvtklzma-8.2.a`, `USE_SYSTEM=OFF`) | N/A | N/A | N/A |
| **DoubleConversion** | **Compiled** (`libvtkdoubleconversion-8.2.a`) | **Compiled** (`libitkdouble-conversion-5.2.a`) | N/A | N/A |
| **GL2PS / GLEW** | **GL2PS 1.4.0** (`libvtkgl2ps-8.2.a`), **GLEW 2.1.0** (`libvtkglew-8.2.a`) | N/A | N/A | N/A |
| **MetaIO / NrrdIO** | `libvtkmetaio-8.2.a` | `libITKMetaIO-5.2.a`, `libITKNrrdIO-5.2.a` | N/A | N/A |
| **Other VTK/ITK ThirdParty** *(NOT built in Release)* | `hdf5` (1.10.1), `sqlite`, `ogg` (1.3.3), `theora`, `pugixml` (1.8), `jsoncpp` (0.7.0), `libharu` (2.4.0dev), `netcdf` (4.5.0), `libproj`, `expat` (2.2.5) | `HDF5` (1.10.6), `DCMTK`, `MINC`, `TBB` | `gdcmopenjpeg` (2.3.0, overridden by `USE_SYSTEM=ON`) | N/A |

---

### 2.3 Published Security Advisories & CVEs by Dependency

#### 1. OpenSSL (`1.1.1r-dev`, commit `ff238172e2`, EOL 2023-09-11)

Reachable via DICOM TLS (`Binaries/dcmtk-source/dcmtls/tlslayer.cc`, `tlstrans.cc`), `cocoahttpserver` (`SSCrypto.m` / HTTPS), and certificate parsing. `1.1.1r-dev` predates `1.1.1r` (Oct 2022) and misses all fixes from `1.1.1t`–`1.1.1w` plus post-EOL advisories.

| CVE ID | CVSS v3.1 & Severity | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|
| **CVE-2023-0286** | **7.4 High** (`AV:N/AC:H/PR:N/UI:N/S:U/C:H/I:N/A:H`) | X.509 `GeneralName` X.400 address type confusion during CRL checking | Arbitrary memory read (info disclosure) or DoS | `1.1.1t` / `3.0.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-0286) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-0215** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | Use-after-free in `BIO_new_NDEF()` ASN.1 streaming | Crash / DoS on crafted ASN.1/S/MIME/PKCS#7 | `1.1.1t` / `3.0.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-0215) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2022-4450** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | Double-free in `PEM_read_bio_ex()` on 0-byte PEM payload | Crash / DoS on crafted PEM certificates/keys | `1.1.1t` / `3.0.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-4450) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-0464** | **7.5 High** | Exponential policy tree node creation in X.509 certificate verification | CPU exhaustion / DoS via malicious cert chain | `1.1.1u` / `3.0.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-0464) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-2650** | **6.5 Medium** (`AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H`) | Slow `OBJ_obj2txt()` on oversized ASN.1 OID sub-identifiers | DoS via crafted certificate/ASN.1 object | `1.1.1u` / `3.0.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-2650) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2022-4304** | **5.9 Medium** (`AV:N/AC:H/PR:N/UI:N/S:U/C:H/I:N/A:N`) | Bleichenbacher-style timing oracle in RSA decryption | Plaintext / pre-master secret recovery | `1.1.1t` / `3.0.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-4304) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-3817** | **5.3 Medium** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:L`) | Excessive CPU time checking large DH `q` parameters (`DH_check()`) | Network DoS via crafted DH parameters | `1.1.1v` / `3.0.10` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-3817) / [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-0465 / CVE-2023-0466** | Medium/Low | Invalid X.509 leaf certificate policies & `X509_VERIFY_PARAM_add0_policy()` | Policy verification bypass | `1.1.1u` / `3.0.9` | [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-3446** | Medium | `DH_check()` excessive runtime on oversized moduli | DoS | `1.1.1v` / `3.0.10` | [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |
| **CVE-2023-5678** | Medium (post-EOL) | Generating/checking excessively long X9.42 DH keys/parameters | DoS (unpatched in public 1.1.1 due to EOL) | `3.0.13` / `3.1.5` (no public 1.1.1 fix) | [OpenSSL Advisories](https://openssl-library.org/news/vulnerabilities-1.1.1/) |

*(2024 OpenSSL 3.x advisories such as `CVE-2024-0727`, `CVE-2024-2511`, `CVE-2024-4741`, and `CVE-2024-5535` are specific to 3.x implementations and do not directly apply to 1.1.1, though 1.1.1 remains unsupported and unmaintained.)*

#### 2. DCMTK (`Binaries/dcmtk-source` `3.5.3/3.5.4` In-Process + `DCMTK` `3.6.7` CLI Tools)

`Binaries/dcmtk-source` (`3.5.3/3.5.4`) predates **all** 2013–2026 fixes below, while `DCMTK 3.6.7` CLI tools (`dcmdump`, `dsr2html`, `dcmprscu`, `dcmpsprt`, `echoscu`) remain vulnerable to post-3.6.7 flaws.

| CVE ID | CVSS v3.1 & Severity | Affected Versions | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|---|
| **CVE-2022-2119** | **9.8 Critical** (NVD) / **7.5 High** (CISA) | `< 3.6.7` (**affects `3.5.3/3.5.4` in Horos**) | Service Class Provider (SCP) path traversal (`CWE-22`) | Arbitrary file write via network DICOM SCP; potential **RCE** | `3.6.7` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-2119) / [CISA](https://www.cisa.gov/news-events/ics-medical-advisories) |
| **CVE-2022-2120** | **9.8 Critical** (NVD) / **7.5 High** (CISA) | `< 3.6.7` (**affects `3.5.3/3.5.4` in Horos**) | Service Class User (SCU) relative path traversal (`CWE-23`) | Arbitrary file write via malicious DICOM peer; potential **RCE** | `3.6.7` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-2120) |
| **CVE-2026-50003** | **~9.3 Critical** | `<= 3.7.0` (**affects `3.5.4` & `3.6.7`**) | DCMTK client bit-preserving C-GET storage path traversal (`CWE-22`) | Malicious DICOM server writes files outside output dir | Pending / `> 3.7.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2026-50003) / [CVE.org](https://www.cve.org/CVERecord?id=CVE-2026-50003) |
| **CVE-2026-5663** | High / Critical | `<= 3.7.0` (bundled `storescp` CLI pattern) | `storescp` `executeOnReception` / `executeOnEndOfStudy` OS command injection | **RCE** via crafted DICOM metadata when hooks enabled | `> 3.7.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2026-5663) |
| **CVE-2024-47796** | **7.8 High** (`AV:L/AC:L/PR:N/UI:R/S:U/C:H/I:H/A:H`) | `<= 3.6.8` (**affects `3.5.4` & `3.6.7`**) | `nowindow` improper array index validation (`TALOS-2024-2122`) | Out-of-bounds write / **RCE** via crafted DICOM file | `3.6.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-47796) / [Talos](https://talosintelligence.com/vulnerability_reports/TALOS-2024-2122) |
| **CVE-2024-28130** | **7.5 High** | `<= 3.6.8` (**affects `3.5.4` & `3.6.7`**) | `dcmimgle` / `DVPSSoftcopyVOI_PList::createFromImage` bad type conversion | Out-of-bounds write / crash or **RCE** via malformed DICOM | `3.6.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-28130) |
| **CVE-2021-41689** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | `<= 3.6.6` (**affects `3.5.4` in Horos**) | `dcmqrdb` improper string copy on null return | Remote heap error / DoS via crafted query | `3.6.7` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2021-41689) |
| **CVE-2025-2357** | **6.3–7.5 Medium/High** | `<= 3.6.9` (**affects `3.5.4` & `3.6.7`**) | `dcmjpls` JPEG-LS decoder memory corruption | Remote memory corruption / crash via crafted JPEG-LS DICOM | `> 3.6.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2025-2357) |
| **CVE-2022-2121** | **6.5 Medium/High** (`AV:A/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | `< 3.6.7` (**affects `3.5.4` in Horos**) | Core DICOM file processing NULL pointer dereference | Crash / DoS on malformed DICOM file | `3.6.7` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-2121) |
| **CVE-2020-36855** | High | `<= 3.6.5` (**affects `3.5.4` in Horos**) | `dcmqrscp` `parseQuota` stack-based buffer overflow | Stack overflow via `StorageQuota` | `3.6.6` | [CVE.org](https://www.cve.org/CVERecord?id=CVE-2020-36855) |
| **CVE-2021-41687 / 41688 / 41690** | Medium/High | `<= 3.6.6` (**affects `3.5.4` in Horos**) | `dcmqrdb` double-free (`41688`) and memory leaks | Crash / DoS in Query/Retrieve DB | `3.6.7` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2021-41688) |
| **CVE-2022-4981** | **5.5 Medium** (`AV:L/AC:L/PR:L/UI:N/S:U/C:N/I:N/A:H`) | `<= 3.6.7` (**affects `3.5.4` & `3.6.7`**) | `dcmqrscp` `DcmQueryRetrieveConfig::readPeerList` NULL deref | Local crash / DoS | `3.6.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-4981) |
| **CVE-2024-34509** | **5.3 Medium** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:L`) | `< 3.6.9` (**affects `3.5.4` & `3.6.7`**) | `dcmdata` segfault on invalid DIMSE message | Remote DoS | `3.6.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-34509) |
| **CVE-2024-34508** | **4.3 Medium** | `< 3.6.9` (**affects `3.5.4` & `3.6.7`**) | `dcmnet` segfault / NULL deref on invalid DIMSE message | Remote DoS | `3.6.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-34508) |
| **CVE-2025-9732** | Medium | `<= 3.6.9` (**affects `3.5.4` & `3.6.7`**) | `dcmimage` (`diybrpxt.h`) memory corruption in `dcm2img` | Local memory corruption / crash | `> 3.6.9` | [CVE.org](https://www.cve.org/CVERecord?id=CVE-2025-9732) |
| **CVE-2013-6825** | Medium | `3.5.4`–`3.6.0` | Unchecked `setuid()` return value | Privilege drop failure on Unix | `3.6.1` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2013-6825) |

#### 3. GDCM (`3.0.14` Standalone + `3.0.9` Bundled in ITK)

| CVE ID | CVSS v3.1 & Severity | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|
| **CVE-2024-22373** | **8.1 High** (`AV:N/AC:H/PR:N/UI:N/S:U/C:H/I:H/A:H`) | `JPEG2000Codec::DecodeByStreamsCommon` heap buffer overflow | **RCE** / memory corruption via crafted DICOM file | `3.0.24`+ | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-22373) |
| **CVE-2024-22391** | **7.7 High** (`AV:N/AC:H/PR:N/UI:N/S:U/C:L/I:H/A:H`) | `LookupTable::SetLUT` heap buffer overflow (`TALOS-2024-1924`) | Memory corruption / **RCE** via crafted DICOM file | `3.0.24`+ | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-22391) / [Talos](https://talosintelligence.com/vulnerability_reports/TALOS-2024-1924) |
| **CVE-2025-11266** | **6.6 Medium** (CVSS v4: `6.8`) | Encapsulated `PixelData` fragment unsigned integer underflow (`CWE-787`) | Out-of-bounds write / segfault (DoS) on malformed DICOM | `3.2.2` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2025-11266) |
| **CVE-2024-25569** | **6.5 Medium** (`AV:N/AC:L/PR:N/UI:N/S:U/C:L/I:N/A:L`) | `RAWCodec::DecodeBytes` out-of-bounds read (`CWE-125`) | Crash / memory disclosure via crafted DICOM file | `3.0.24`+ | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-25569) |

*(GDCM 3.0.14 also compiles bundled **Expat 2.0.0**, **zlib 1.2.3**, and **IJG libjpeg 6b**; ITK's GDCM 3.0.9 compiles **OpenJPEG 2.3.0** and **IJG libjpeg 6b**.)*

#### 4. OpenJPEG (`2.5.0` Submodule + `2.3.0` Bundled in ITK-GDCM) & Grok (`2.3.0`)

- **OpenJPEG 2.5.0** (linked into `Horos` Release, `DCM.framework`, and `GDCM 3.0.14`):

| CVE ID | CVSS v3.1 & Severity | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|
| **CVE-2023-39329** | **6.5 Medium** (`AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H`) | `opj_t1_decode_cblks` (`tcd.c`) resource exhaustion | DoS via crafted JPEG 2000 stream | `2.5.1`+ / upstream | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-39329) |
| **CVE-2025-50952** | **6.5 Medium** | `/openjp2/dwt.c` NULL pointer dereference (`CWE-476`) | Crash / DoS via crafted J2K input | `> 2.5.0` / upstream | [CVE.org](https://www.cve.org/CVERecord?id=CVE-2025-50952) |
| **CVE-2023-39328** | **5.5 Medium** (`AV:L/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H`) | Excessive memory allocation / crash (variant of `CVE-2019-6988`) | Crash / DoS via crafted J2K file | `2.5.1`+ / upstream | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-39328) |
| **CVE-2023-39327** | **4.3 Medium** (`AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:L`) | Uncontrolled warning loop (`CWE-400`) | Resource consumption / DoS | `2.5.1`+ / upstream | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-39327) |

- **OpenJPEG 2.3.0** (compiled inside `ITK/Modules/ThirdParty/GDCM` as `libitkgdcmopenjp2-5.2.a` — additionally vulnerable to all `2.3.0`–`2.4.0` CVEs):

| CVE ID | CVSS v3.1 & Severity | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|
| **CVE-2020-8112** | **8.8 High** (`AV:N/AC:L/PR:N/UI:R/S:U/C:H/I:H/A:H`) | `opj_t1_clbl_decode_processor` (`t1.c`) heap buffer overflow | **RCE** / memory corruption via crafted J2K | `2.4.0` (partially) / `2.4.0+` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2020-8112) |
| **CVE-2020-27814** | **7.8 High** (`AV:L/AC:L/PR:N/UI:R/S:U/C:H/I:H/A:H`) | Heap buffer overflow | Crash / **RCE** | `2.4.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2020-27814) |
| **CVE-2020-6851** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | `opj_t1_clbl_decode_processor` missing `opj_j2k_update_image_dimensions` check | Heap overflow / crash (DoS) | `2.4.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2020-6851) |
| **CVE-2019-6988** | **6.5 Medium** (`AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H`) | `opj_calloc` (`opj_tcd_init_tile`) excessive allocation | OOM / DoS | `2.3.1` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2019-6988) |
| **CVE-2020-15389** | **6.5 Medium** | Use-after-free / double-free (`opj_image_destroy`) in `opj_decompress.c` | Memory corruption / DoS | `2.4.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2020-15389) |
| **CVE-2020-27824** | **5.5 Medium** | `opj_dwt_calc_explicit_stepsizes` buffer overflow | Crash / DoS | `2.4.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2020-27824) |
| **CVE-2021-29338** | Medium/High | Integer overflow in `opj_compress.c` -> OOB write | Memory corruption / crash | `> 2.4.0` | [Debian Security Tracker](https://security-tracker.debian.org/tracker/CVE-2021-29338) |
| **CVE-2022-1122** | Medium | Uninitialized pointer `free()` in `opj2_decompress` | Crash / DoS | `2.5.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-1122) |

- **Grok (`2.3.0`, commit `0f76d791`, Jan 2018):** Linked instead of OpenJPEG 2.5.0 in `Decompress` (Release) and `Horos` (Debug) due to `LIBRARY_SEARCH_PATHS` ordering (`Grok.build/Install/lib` before `OpenJPEG.build/Install/lib`). Unmaintained fork frozen at Jan 2018 (`2.3.0`, OpenJPEG 2.3.0-era lineage). Published Grok CVEs (`CVE-2021-36089` heap overflow in `apply_palette_clr`, `CVE-2021-45935` heap overflow in `openhtj2k`) formally target Grok `7.6.6`–`9.5.0`, while `2.3.0` predates years of JPEG 2000 hardening and inherits pre-2018 OpenJPEG parser bugs.

#### 5. CharLS (`2.0.0`, commit `29f39e6aa1`, May 2016)

Compiled as `libCharLS.a` and also bundled at `2.0.0` in GDCM `3.0.14` and ITK-GDCM `3.0.9`. No standalone formal CVEs are assigned directly to `CharLS` in NVD, but `2.0.0` (2016) is 8+ years behind current `2.4.x` releases and lacks bounds/stride hardening; JPEG-LS decoding through DCMTK (`Binaries/dcmtk-source/dcmjpls`) is additionally affected by DCMTK `dcmjpls` flaw `CVE-2025-2357`.

#### 6. LibTIFF (`4.0.3` in ITK 5.2.1 & `4.0.9` in VTK 8.2.0)

Both `libitktiff-5.2.a` (`4.0.3`) and `libvtktiff-8.2.a` (`4.0.9`) are compiled into `Horos`:

| CVE ID | CVSS v3.x & Severity | Affected Versions | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|---|
| **CVE-2018-8905** | **8.8 High** (`AV:N/AC:L/PR:N/UI:R/S:U/C:H/I:H/A:H`) | `<= 4.0.9` (**affects ITK `4.0.3` & VTK `4.0.9`**) | `LZWDecodeCompat` (`tif_lzw.c`) heap buffer overflow | **RCE** / crash via crafted TIFF | `4.0.10` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2018-8905) |
| **CVE-2016-10094** | **7.8 High** (`AV:L/AC:L/PR:N/UI:R/S:U/C:H/I:H/A:H`) | `<= 4.0.7` (**affects ITK `4.0.3`**) | `t2p_readwrite_pdf_image_tile` off-by-one heap write | Crash / memory corruption | `4.0.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2016-10094) |
| **CVE-2023-52356** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | `< 4.6.0` (**affects `4.0.3` & `4.0.9`**) | `TIFFReadRGBATileExt()` heap buffer overflow / SEGV | Remote crash / DoS via crafted TIFF | `4.6.0`+ | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2023-52356) |
| **CVE-2024-7006** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | `<= 4.6.0` (**affects `4.0.3` & `4.0.9`**) | `tif_dirinfo.c` NULL pointer dereference | Crash / DoS | `4.7.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-7006) |
| **CVE-2022-0891** | **7.1 High** (`AV:N/AC:L/PR:N/UI:R/S:U/C:L/I:N/A:H`) | `<= 4.3.0` | `ExtractImageSection` (`tiffcrop.c`) heap buffer overflow | Crash / info leak | `4.4.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-0891) |
| **CVE-2018-19210** | **6.5 Medium** | `<= 4.0.9` (**affects `4.0.3` & `4.0.9`**) | `TIFFWriteDirectorySec` (`tif_dirwrite.c`) NULL deref | Crash / DoS | `4.0.10` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2018-19210) |
| **CVE-2023-6277** | **6.5 Medium** | `<= 4.6.0` (**affects `4.0.3` & `4.0.9`**) | `TIFFOpen()` OOM via crafted <379 KB TIFF | Memory exhaustion / DoS | `4.6.0`+ | [CVE.org](https://www.cve.org/CVERecord?id=CVE-2023-6277) |
| **CVE-2022-3597 / 3570 / 48281 / 2023-0795** | **5.5–6.5 Medium** | `<= 4.4.0 / 4.5.0` | `tiffcrop.c` heap buffer overflows & OOB read/write | Crash / memory corruption (CLI tool `tiffcrop`) | `4.5.0` / `4.5.1` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-3597) |
| **CVE-2022-22844** | **5.5 Medium** | `<= 4.3.0` (**affects `4.0.3` & `4.0.9`**) | `_TIFFmemcpy` (`tif_unix.c`) OOB read on custom tag | Crash / DoS | `4.4.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-22844) |
| **CVE-2017-7595** | **5.5 Medium** | `<= 4.0.7` (**affects ITK `4.0.3`**) | `JPEGSetupEncode` divide-by-zero | Crash / DoS | `4.0.8` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2017-7595) |
| **CVE-2013-4231** | Medium | `<= 4.0.3` (**affects ITK `4.0.3`**) | `tif_packbits.c` integer overflow | Crash / OOB read-write | `4.0.4` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2013-4231) |

#### 7. libpng (`1.2.44` in `Binaries/Ming`, `1.6.29` in VTK 8.2.0, `1.6.38.git` in ITK 5.2.1)

| CVE ID | CVSS & Severity | Affected Versions | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|---|
| **CVE-2015-8472** | **7.3 High** (`CVSS:3.0/AV:N/AC:L/PR:N/UI:N/S:U/C:L/I:L/A:L`) | `< 1.2.55`, `< 1.6.20` (**affects Ming `1.2.44`**) | `png_set_PLTE` buffer overflow (incomplete `CVE-2015-8126` fix) | Crash / **RCE** via crafted PNG `IHDR` | `1.2.55` / `1.6.20` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2015-8472) |
| **CVE-2015-8126** | **7.5 High** (CVSS v2) | `< 1.2.54`, `< 1.6.19` (**affects Ming `1.2.44`**) | `png_set_PLTE` / `png_get_PLTE` palette buffer overflow | Crash / **RCE** via crafted PNG | `1.2.54` / `1.6.19` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2015-8126) |
| **CVE-2025-64720** | **7.1 High** (`AV:N/AC:L/PR:N/UI:R/S:U/C:L/I:N/A:H`) | `1.6.0`–`1.6.50` (**affects VTK `1.6.29` & ITK `1.6.38`**) | `png_image_read_composite` OOB read | Crash / info leak via crafted PNG | `1.6.51` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2025-64720) |
| **CVE-2025-65018** | **7.1 High** (`AV:L/AC:L/PR:N/UI:R/S:U/C:N/I:H/A:H`) | `1.6.0`–`1.6.50` (**affects VTK `1.6.29` & ITK `1.6.38`**) | `png_image_finish_read` heap buffer overflow (16-bit interlaced -> 8-bit) | Heap corruption / crash | `1.6.51` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2025-65018) |
| **CVE-2026-33416** | High / Medium | `<= 1.6.55` (**affects VTK `1.6.29` & ITK `1.6.38`**) | Use-after-free pointer aliasing in `png_set_tRNS` / `png_set_PLTE` | Memory corruption / UAF | `> 1.6.55` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2026-33416) |
| **CVE-2018-13785** | **6.5 Medium** (`AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H`) | `<= 1.6.34` (**affects VTK `1.6.29`**) | `png_check_chunk_length` integer overflow & div-by-zero | Crash / DoS | `1.6.35` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2018-13785) |
| **CVE-2019-7317** | **5.3 Medium** (`AV:N/AC:H/PR:N/UI:R/S:U/C:N/I:N/A:H`) | `1.6.x < 1.6.37` (**affects VTK `1.6.29`**) | `png_image_free()` use-after-free | Crash / DoS | `1.6.37` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2019-7317) |
| **CVE-2010-1205 / 2249 / 2015-8540** | High/Medium | `1.2.44` (**affects Ming `1.2.44`**) | Progressive row overflow (`pngpread.c`), `sCAL` leak, `png_check_keyword` underflow | Memory corruption / DoS | `1.2.45+` / `1.2.56` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2015-8540) |

#### 8. JPEG (`libjpeg-turbo 1.5.3` in VTK 8.2.0, `IJG 8b` in ITK 5.2.1, `IJG 6b` in `dcmtk-source` & GDCM)

| CVE ID | CVSS v3.x & Severity | Affected Versions | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|---|
| **CVE-2020-17541** | **8.8 High** (`AV:N/AC:L/PR:N/UI:R/S:U/C:H/I:H/A:H`) | `libjpeg-turbo < 2.0.4` (**affects VTK `1.5.3`**) | Stack-based buffer overflow in JPEG `transform` component | **RCE** / crash via malformed JPEG | `2.0.4` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2020-17541) |
| **CVE-2018-14498** | **6.5 Medium** (`AV:N/AC:L/PR:N/UI:R/S:U/C:N/I:N/A:H`) | `libjpeg-turbo <= 1.5.90` (**affects VTK `1.5.3`**) | `get_8bit_row` (`rdbmp.c`) heap buffer over-read | Crash / DoS | `2.0.x` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2018-14498) |
| **CVE-2013-6629** | **4.3–5.0 Medium** | `libjpeg 6b` (**affects `dcmtk-source` & GDCM**) | `get_sos` (`jdmarker.c`) duplicate SOS component data | Uninitialized heap memory read (info leak) | Patched in `libjpeg-turbo >= 1.3.1` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2013-6629) |

#### 9. Expat (`1.95.2` in ITK 5.2.1 & `2.0.0` in GDCM 3.0.14)

*(VTK uses macOS system Expat, while both ITK `libITKEXPAT-5.2.a` and GDCM `libgdcmexpat.a` compile `USE_SYSTEM_EXPAT=OFF` with 2001–2005 Expat releases.)*

| CVE ID | CVSS v3.1 & Severity | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|
| **CVE-2022-25236** | **9.8 Critical** | `xmlparse.c` namespace separator injection in `xmlns[:prefix]` | Malformed tag names passed to XML consumer / security bypass | `2.4.5` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-25236) |
| **CVE-2024-45491 / 45492** | **9.8 Critical** (NVD; lower on 64-bit) | `dtdCopy` / `nextScaffoldPart` integer overflows (32-bit `UINT_MAX == SIZE_MAX`) | Buffer overflow / **RCE** on 32-bit targets (`arm64` mitigated by 64-bit `size_t`) | `2.6.3` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-45491) |
| **CVE-2024-8176** | **7.5 High** (`AV:N/AC:L/PR:N/UI:N/S:U/C:N/I:N/A:H`) | Recursive XML entity expansion stack overflow | Stack exhaustion / crash (DoS) | `2.7.0` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2024-8176) |
| **CVE-2022-25235** | **~7.5 High** | `xmltok_impl.c` malformed UTF-8 validation bypass | Buffer over-read / downstream parser corruption | `2.4.5` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-25235) |

#### 10. zlib (`1.2.3` Bundled in GDCM 3.0.14)

*(Horos, VTK, ITK, and DCMTK link macOS `libz.1.dylib`, while `GDCM` compiles `libgdcmzlib.a` version `1.2.3` from 2005.)*

| CVE ID | CVSS & Severity | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|
| **CVE-2022-37434** | **9.8 Critical** (NVD) | `inflate.c` heap buffer overflow in `inflateGetHeader()` on oversized gzip extra field | Memory corruption / **RCE** (if `inflateGetHeader()` called) | `1.2.13` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2022-37434) |
| **CVE-2018-25032** | **7.5 High** | Deflate OOB write when compressing input with distant matches | Memory corruption / crash | `1.2.12` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2018-25032) |
| **CVE-2016-9841** | **7.5 High** | `inffast.c` improper pointer arithmetic | Memory corruption during decompression | `1.2.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2016-9841) |

#### 11. FreeType (`2.4.7` in VTK 8.2.0 & 2010 `libfreetypeOsiriX.a` in `Binaries/Ming`)

| CVE ID | CVSS & Severity | Affected Versions | Component / Flaw | Impact | Fixed Version | Authoritative Source |
|---|---|---|---|---|---|---|
| **CVE-2014-9674** | **9.8 Critical** (v3) / **7.5 High** (v2) | `< 2.5.4` | `Mac_Read_POST_Resource` (`ftobjs.c`) integer -> heap overflow | **RCE** / crash via crafted Mac font | `2.5.4` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2014-9674) |
| **CVE-2014-9657** | **9.1 Critical** (v3) / **7.5 High** (v2) | `< 2.5.4` | `tt_face_load_hdmx` (`ttpload.c`) OOB read | Memory disclosure / crash | `2.5.4` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2014-9657) |
| **CVE-2012-1144** | **9.3 High** (v2) | `< 2.4.9` | TrueType bytecode interpreter invalid heap write | **RCE** / crash via crafted `.ttf` | `2.4.9` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2012-1144) |
| **CVE-2014-2240** | **7.5 High** (v2) | `< 2.5.3` | `cf2_hintmap_build` CFF stack buffer overflow | **RCE** / crash | `2.5.3` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2014-2240) |
| **CVE-2012-5669** | **4.3 Medium** (v2) | `< 2.4.11` | `_bdf_parse_glyphs` OOB read | Crash / DoS | `2.4.11` | [NVD](https://nvd.nist.gov/vuln/detail/CVE-2012-5669) |

*(False-positive checks: `CVE-2020-15999` does NOT affect `2.4.7` because embedded PNG `Load_SBit_Png` was added later; `CVE-2023-2004` is REJECTED by CNA.)*

#### 12. Binaries/Ming (`libming 0.4.3` & `giflib` 2010), LZ4 (`1.8.0` in VTK), LZMA (`5.2.3` in VTK)

- **Ming `0.4.3` (`Binaries/Ming/libmingOsiriX.a`, linked into `Horos`):** Affected by numerous `0.4.x` (`<= 0.4.8`) heap/stack overflows and OOB reads in SWF/FDB parsing (`CVE-2018-6358`, `CVE-2019-9114`, `CVE-2021-34341` in `decompileIF()`) — [NVD `libming:0.4.3` CPE](https://nvd.nist.gov/vuln/search/results?form_type=Advanced&cpe_version=cpe%3A2.3%3Aa%3Alibming%3Aming%3A0.4.3).
- **giflib (`Binaries/Ming/libgifOsiriX.a`, 2010 MacPorts build, linked into `Horos`):** Predates `CVE-2016-3977` (heap overflow in `gif2rgb`), `CVE-2019-15133` (divide-by-zero via crafted GIF), `CVE-2021-40633` (OOM/DoS), and `CVE-2022-28506` (`DumpScreen2RGB` heap overflow) — [NVD `CVE-2019-15133`](https://nvd.nist.gov/vuln/detail/CVE-2019-15133), [NVD `CVE-2022-28506`](https://nvd.nist.gov/vuln/detail/CVE-2022-28506).
- **LZ4 `1.8.0` (`VTK/ThirdParty/lz4`, `libvtklz4-8.2.a`):**
  - **CVE-2021-3520** (**9.8 Critical**, `CVSS:3.1`): Integer overflow in C `lz4` leading to `memmove()` with negative size -> out-of-bounds write / **RCE**; fixed in `1.9.3` ([NVD](https://nvd.nist.gov/vuln/detail/CVE-2021-3520)).
  - **CVE-2019-17543** (**8.1 High**, `CVSS:3.1`): Heap buffer overflow in `LZ4_write32` (`< 1.9.2`) ([NVD](https://nvd.nist.gov/vuln/detail/CVE-2019-17543)).
  - *(Note: `CVE-2025-12183` affects Java `org.lz4:lz4-java 1.8.0`, NOT C `lz4`.)*
- **LZMA / XZ Utils `5.2.3` (`VTK/ThirdParty/lzma`, `libvtklzma-8.2.a`):** Not affected by `CVE-2024-3094` (which only impacted `5.6.0` and `5.6.1`).

#### 13. NIfTI (`1.43` / `1.44`), Weasis (`3.6.0`), CocoaHTTPServer, FeedbackReporter, JasPer, dciodvfy, Frameworks, VTK/ITK Core

| Component | Version | CVE / Advisory Findings |
|---|---|---|
| **NIfTI (`nifti1_io.c`)** | `1.43` (in-tree) & `1.44` (ITK) | **CVE-2026-111275** (**6.1 Medium**): Stack-based OOB read/write in `nifti_convert_n2hdr2nim()` on crafted 540-byte NIfTI-2 header (`nifti_clib <= 3.0.1`, [NVD](https://nvd.nist.gov/vuln/detail/CVE-2026-111275)). NIfTI-1 (`1.43`/`1.44`, 2010–2013) predates NIfTI-2 support, though both lack 13+ years of `nifti_clib` bounds hardening. |
| **Weasis Portable** | `3.6.0` (bundled `Contents/Resources/weasis`) | No NVD CVEs indexed directly against `weasis 3.6.0` (`CVE-2024-55557` affects `4.5.1`). Bundles `weasis-opencv-core 4.2.0-dcm` (OpenCV `< 4.2.0` had `CVE-2019-5064`) and Apache Felix OSGi bundles (`gogo`, `scr`, `configadmin`, `slf4j 1.7.29`, `jaxb-osgi 2.3.2`, `sling.commons.log 3.0.2-r5`); no Log4j2 (`log4j-core`) JARs are present in `weasis-portable-3.6.0.zip`. |
| **CocoaHTTPServer** | In-tree (`5dde35703`) | No formal NVD CVEs; uses OpenSSL 1.1.1 via `SSCrypto.m` and legacy `AsyncSocket.m`. |
| **FeedbackReporter** | `2.0` (`92230fe`, 2019) | No formal NVD CVEs; `Info.plist` default `targetURL` is plain HTTP (`http://vafer.org/...`). |
| **dciodvfy** (`dicom3tools`) | `2020-03-18` `x86_64` binary | No formal NVD CVEs indexed under `dicom3tools`; runs as `x86_64` (Rosetta 2 on Apple Silicon). |
| **JasPer** | `1.701.0` (`Binaries/Jasper`, `DCM Framework/jasper`) | **Not linked** into `Horos.app`. If ever re-enabled, `1.701.0` is critically vulnerable (`CVE-2016-8691`, `CVE-2016-9557`, `CVE-2017-1000050`, `CVE-2018-9055` — [NVD `CVE-2016-8691`](https://nvd.nist.gov/vuln/detail/CVE-2016-8691)). |
| **homephone / 3DconnexionClient** | `1.0.0` (2018) / `10.2.0` (2014) | Proprietary vendor binaries; no published NVD CVEs. (`homephone` is `x86_64`-only and unlinked.) |
| **VTK `8.2.0` / ITK `5.2.1` core** | `8.2.0` / `5.2.1` | Core framework CVEs (`CVE-2021-42521` in `vtkXMLTreeReader`, `CVE-2025-57106..57109` in `vtkGLTF*`) target modules (`Infovis`, `GLTF`) **not built** in `VTK.build`; real exposure stems from their bundled third-party codecs (`libtiff`, `libpng`, `libjpeg-turbo`, `freetype`, `expat`, `lz4`, `gdcm 3.0.9`, `openjpeg 2.3.0`). |

---

## 3. Untrusted-Input Paths & Unsafe C / Memory Safety Map

### 3.1 End-to-End File Arrival & Parser Dispatch Map

```
UNTRUSTED SOURCES
 ├── [0-Click Network] C-STORE SCP (DCMTKQueryRetrieveSCP.mm -> Binaries/dcmtk-source/dcmqrdb/dcmqrsrv.mm)
 │      └─> dcmqrdbq.mm (updateLogEntry!) -> writes INCOMING.noindex -> DicomDatabase importFilesFromIncomingDir
 ├── [0-Click OS]      macOS Spotlight mdworker (DicomImporter/GetMetadataForFile.m)
 │      └─> DCMObject initWithContentsOfFile:decodingPixelData:NO (DCM Framework)
 ├── [1-Click Network] WADO / WADO-RS / DICOMweb (WADOXML.m -> WADODownload.m -> INCOMING.noindex)
 │      └─> DicomDatabase.mm:3004-3094 (custom MIME multipart parser) -> importFilesFromIncomingDir
 ├── [1-Click Network] Bonjour / WebPortal / XML-RPC DownloadURL (BonjourBrowser.m, WebPortalConnection+Data.mm, XMLRPCMethods.mm)
 └── [1-Click Local]   Drag-drop / Open / CD-DVD / ZIP (AppController.m:2576 -> BrowserController.m:866 -> DicomDatabase+Scan.mm:534)
        │
        ▼
[INGESTION GATE] DicomDatabase.mm:3113 / DicomDatabase+Scan.mm:636
 ├── DicomFile isDICOMFile:compressed:image: (DicomFile.mm:721) ──> GDCM (gdcm::Scanner tags 0020,000e & 7FE0,0010)
 ├── Optional compression/decompression via NSTask("Decompress") (DicomDatabase+DCMTK.mm, DicomCompressor.mm)
 └── DicomFile init:DICOMOnly: (DicomFile.mm:2143)
        ├── getFVTiffFile        (libtiff)
        ├── getImageFile         (NSImage / ImageIO / CGImage / libtiff / PDF)
        ├── getPluginFile        (PluginManager third-party bundles)
        ├── getBioradPicFile     (raw BioradHeader fread)
        ├── getAnalyze           (raw struct dsr cast)
        ├── getNIfTI             (NIfTI_Library nifti_read_header)
        ├── getLSM               (custom binary TIFF/CZ-LSM parser)
        ├── getNRRDFile          (ITK NrrdIO nrrdLoad)
        └── getDicomFile         ──> getDicomFileDCMTK (DCMTK DcmFileFormat::loadFile)
                                       ├── Encapsulated PDF -> NSPDFImageRep
                                       ├── DICOM SR (1.2.840.10008.5.1.4.1.1.88.*) -> dsr2html -> Decompress pdfFromURL (WebView)
                                       └── "OsiriX ROI SR" -> SRAnnotation -> NSUnarchiver!
        │
        ▼
[INTERACTIVE VIEWING / PIXEL DECODE] DCMPix.m (in-process!)
 ├── DICOM -> loadDICOMDCMFramework (DCMPix.m:5817) -> DCMObject + DCMPixelDataAttribute.mm
 │      ├── Uncompressed / Endian swap
 │      ├── JPEG 8 / 12 / 16-bit -> embedded IJG libjpeg (DCMPixelDataAttributeJPEG{8,12,16}.m)
 │      ├── JPEG 2000            -> OPJSupport.cpp (OpenJPEG 2.5 / Grok) [Jasper commented out]
 │      ├── JPEG-LS              -> CharLS (JpegLsDecode)
 │      ├── RLE Lossless         -> custom convertRLEToHost: (DCMPixelDataAttribute.mm:1307)
 │      └── SR                   -> dsr2html -> Decompress pdfFromURL (WebView)
 ├── NIfTI -> nifti_read_header / nifti_image_read (DCMPix.m:7315)
 ├── Analyze / Biorad / LSM / TIFF / NSImage -> raw fread / memcpy / libtiff (DCMPix.m:3800-4900, 7735)
 └── Papyrus3 -> DEAD / STUBBED OUT (getDicomFilePapyrus returns -1; loadDICOMPapyrus returns NO)
```

#### Dispatch Path Notes
- **Papyrus3 Confirmed Unreachable:** [`Horos/Sources/DicomFile.mm#L555`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomFile.mm#L555) sets `TOOLKITPARSER = 2;` (`getDicomFilePapyrus:` at `#L2083-L2086` unconditionally returns `-1`; `DCMPix.m#L6974-L6977` `loadDICOMPapyrus` unconditionally returns `NO`). Only headers (`Papyrus3/`), `PapyVars3.c`, and `PapyrusLock` remain.
- **`Decompress` Does Not Isolate Interactive Pixel Decoding:** Despite [`Decompress/Decompress.mm#L107-L109`](file:///Users/jarrelscy/src/external/horos/Decompress/Decompress.mm#L107-L109) citing crash isolation, normal interactive viewing (`DCMPix.m#L5817`) runs `DCM Framework` decoders (`JPEG8/12/16`, `OPJSupport`, `CharLS`, `RLE`) directly in-process inside the unsandboxed `Horos` process; `Decompress` itself also runs unsandboxed with identical user privileges for `compress`/`decompressList`, `testDICOMDIR`, `testFiles`, `pdfFromURL`, and `writeMovie`.
- **Spotlight `mdworker` (`DicomImporter/GetMetadataForFile.m`):** Runs `DCMObject initWithContentsOfFile:decodingPixelData:NO` automatically whenever macOS indexes files on disk.
- **Reports & CLI Tools:** `Reports.m` builds Word (`.doc` via `NSAppleScript`), RTF, `.odt` (`/usr/bin/unzip` + XML substitution + `/usr/bin/zip`), and `.pages` (`/usr/bin/unzip` + XML substitution); `DicomStudy+Report.mm` invokes `LibreOffice` (`soffice`), `/usr/sbin/cupsfilter`, and `osascript`; `XMLController.m:1321` invokes `dciodvfy` via `NSTask`.

### 3.2 Unsafe C Function Audit (`274 sprintf` Build Warnings & Source Inventory)

Inspection of `build/Logs/Build/A808D856-18BD-4574-B5A7-98370D4695E6.xcactivitylog` confirms **879 total compiler warnings**, including **274 `sprintf` deprecation warnings** and **40 format warnings**. **100% of the 274 `sprintf` warnings** originate in `DCMTK.build/PatchedSource`:

| DCMTK Module (`PatchedSource/`) | `sprintf` Warnings |
|---|---:|
| `dcmnet` | 111 |
| `dcmpstat` | 65 |
| `dcmdata` | 43 |
| `dcmqrdb` | 11 |
| `ofstd` | 9 |
| `dcmjpeg` | 8 |
| `dcmimgle` | 7 |
| `dcmwlm` | 6 |
| `dcmsign` | 4 |
| `dcmimage` | 3 |
| `dcmiod` | 2 |
| `dcmjpls` | 2 |
| `dcmsr` | 2 |
| `dcmtract` | 1 |
| **Total** | **274** |

Source-level inventory of `sprintf`, `vsprintf`, `strcpy`, `strcat`, `gets`, `sscanf`, `fscanf` outside `DCMTK/` (CMake-built) and `DCM Framework/jasper/` (unused):

| Directory / File | Count | Breakdown & Notes |
|---|---:|---|
| `Binaries/dcmtk-source/` (compiled into `Horos`) | 618+ | `dcmqrdbq.mm` (18), `dcmqrsrv.mm` (12), `dcmqrcbm.mm` (18), `dcmqrcbg.mm` (13), `dcmqrcnf.mm` (11), plus `dcmnet`/`dcmpstat`/`dcmdata` headers & sources |
| `NIfTI_Library/nifti1_io.c`, `znzlib.c` | 95 | `sprintf` (e.g., `nifti_image_to_ascii` fixed 65,534-byte buffer), `strcpy`/`strcat` (filename & header magic manipulation), `sscanf` |
| `Horos/Sources/` | 78 | `OsiriXSCPDataHandler.mm` (10: `sprintf`, `strcpy` into `imageFileName`), `VRView.mm` (13), `BrowserController.m` (7), `DCMTKQueryNode.mm` (6), `VRViewVPRO.mm` (6), `DCMTKStoreSCU.mm` (5: `strcpy` UIDs, `sprintf`), `AppController.m` (5), `VRView+StereoVision.mm` (4), `SRView.mm` (3), `VRPresetPreview.mm` (2), `DCMView.m` (1), `DCMTKVerifySCU.mm` (1), `BLAuthentication.m` (1 `sscanf`) |
| `DCM Framework/DCMPixelDataAttribute.mm` | 4 | `strcpy(optstr, ...)` (constant strings inside `#ifdef` Jasper block) |
| `Papyrus3/PapyMemSystem.h` | 1 | `sprintf` prototype (dead code) |

*(No calls to `gets()` were observed in `Horos/`, `DCM Framework/`, `Decompress/`, or `NIfTI_Library/`.)*

### 3.3 Detailed Memory Safety, Deserialization, & Parser Vulnerabilities

1. **Remote 0-Click Stack Buffer Overflows in C-STORE SCP ([`dcmqrdbq.mm#L353-L406`](file:///Users/jarrelscy/src/external/horos/Binaries/dcmtk-source/dcmqrdb/dcmqrdbq.mm#L353-L406), [`dcmqrsrv.mm#L971`](file:///Users/jarrelscy/src/external/horos/Binaries/dcmtk-source/dcmqrdb/dcmqrsrv.mm#L971)):**
   When `isNetworkLogsActive` is enabled, `updateLogEntry()` declares four 1024-byte stack buffers (`patientName[1024]`, `studyDescription[1024]`, `seriesUID[1024]`, `specificCharacterSet[1024]`) and copies `DCM_SpecificCharacterSet`, `DCM_PatientsName`, `DCM_StudyDescription`, `DCM_SeriesDescription` (`strcat(studyDescription, " "); strcat(studyDescription, sss)`), and `DCM_SeriesInstanceUID` with unbounded `strcpy`/`strcat`. At `dcmqrdbq.mm#L928-L929`, `DCM_SOPClassUID`/`DCM_SOPInstanceUID` are copied via unbounded `strcpy`, and `DCMTKStoreSCU.mm#L855-L856` `strcpy`s into fixed 65-byte `DIC_UI` `T_DIMSE_C_StoreRQ` fields.
2. **Automatic 0-Click `NSUnarchiver` Deserialization ([`DicomFileDCMTKCategory.mm#L1041-L1050`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DicomFileDCMTKCategory.mm#L1041-L1050), [`SRAnnotation.mm#L537,L562`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/SRAnnotation.mm#L537-L562)):**
   Any DICOM SR with `SeriesDescription` prefix `"OsiriX ROI SR"` triggers `[NSUnarchiver unarchiveObjectWithData:[SRAnnotation roiFromDICOM:filePath]]` during ingestion, instantiating arbitrary legacy `NSCoding` classes without `NSSecureCoding` allowlists (also in `DCMPix.m#L5306`, `DicomStudy.m#L2168,L2186,L2271`, `DCMView.m#L1344,L1569`).
3. **IJG 8/12/16-bit JPEG Heap Buffer Overflows ([`DCMPixelDataAttributeJPEG8.m#L510-L529`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttributeJPEG8.m#L510-L529), [`JPEG12.m#L454-L482`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttributeJPEG12.m#L454-L482), [`JPEG16.m#L339-L368`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttributeJPEG16.m#L339-L368)):**
   `rawData` is allocated using DICOM `_rows * _columns * _samplesPerPixel`, while `jpeg_read_scanlines` writes `theCInfo.output_height * theCInfo.output_width * theCInfo.output_components` bytes controlled by the JPEG SOF header (`Rows=1, Columns=1` + larger JPEG SOF = controlled heap overflow). Default `jpeg_std_error` also terminates Horos via `exit(1)` on corrupt JPEGs.
4. **RLE Heap Buffer Overflow & Unchecked Reads ([`DCMPixelDataAttribute.mm#L1307-L1425`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMPixelDataAttribute.mm#L1307-L1425)):**
   `convertRLEToHost:` computes `int decompressedLength = _rows * _columns;` (32-bit `int` overflow), fails to bounds-check `offsetTable[i+1]` (cast from unsigned to signed `int position`) against `[rleData length]`, and fails to check `j < decompressedLength` / `position < [rleData length]` inside literal/repeat loops (writing up to 127 controlled bytes past `NSMutableData` bounds, and overflowing in `case 2` `newData[j+=2]`).
5. **32-bit Signed Integer Overflows & LP64 Offset Bug (`DCMPix.m`, `DCMPixelDataAttribute.mm`, `OPJSupport.cpp`):**
   - `DCMPix.m#L6565-L6566`: `int loop = (int)height * (int)width; tmpImage = malloc(loop * 4L);`
   - `DCMPix.m#L6643-L6644` + `#L6767-L6789`: `totSize = (int)((int)height * (int)width * 2L);` — with `bitsAllocated == 8` and `height = width = 46342`, `totSize` wraps to `185,416` bytes, `malloc` succeeds, and `vImageConvert_16UToF` reads 4.29 GB out of bounds.
   - `DCMPix.m#L3539,L3561`: `malloc(width*height*sizeof(float))` / `malloc(width*height*4)`.
   - `DCMPixelDataAttribute.mm#L3331,L3469`: `int frameLength = _rows * _columns * _samplesPerPixel * depth;` wraps before `malloc(frameLength)` + `memcpy`.
   - `DCMPixelDataAttribute.mm#L1442`: `size_t uncompressedLength = jlsParameters.height * jlsParameters.stride;` (`int * int` overflows before `size_t` promotion and `JpegLsDecode`).
   - `DCMPixelDataAttribute.mm#L3259-L3267,L3384-L3391`: Casts `offsetData.bytes` to `unsigned long *offsets` (8-byte stride on LP64 `arm64`) while looping `numberOfOffsets = [offsetData length]/4`, reading 2x past `offsetData`.
   - `OPJSupport.cpp#L365,L460-L467,L526,L560,L574`: `width * height` signed 32-bit overflow, unchecked `decompressSize`, and missing `cstr_info != NULL` / per-component dimension checks.
6. **Infinite-Loop DoS & Unsafe Signal Handling ([`DCMObject.m#L1044-L1085`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMObject.m#L1044-L1085), [`DCMDataContainer.m#L106-L143,L1051,L1100-L1108`](file:///Users/jarrelscy/src/external/horos/DCM%20Framework/DCMDataContainer.m#L106-L143)):**
   `readNewSequenceAttribute:` catches `DCMInvalidLengthException` at EOF on `0xFFFFFFFF` sequences with `// break; // Horos bug #210`, spinning forever. `DCMDataContainer.m` registers process-wide `SIGBUS`/`SIGFPE` handlers calling `NSLog` + `siglongjmp`, advances `position += vl` without `testForLength:`, and computes `malloc(elementLength + 1024)` in 32-bit `int`.
7. **NIfTI / Analyze / LSM / WADO-RS Parsing Flaws:**
   - `DicomFile.mm#L687-L717` & `DCMPix.m#L7315-L7352`: dereferences `NIfTI->magic[0]` and `nifti_imagedata->data` without `NULL` checks.
   - `DCMPix.m#L7323-L7460,L7750-L7800`: trusts signed 16-bit `dim[1]`/`dim[2]`; in `case 16`/`case 64` logs a length mismatch and proceeds to `memcpy` out of bounds (`case 64` compares against `sizeof(float)` instead of `sizeof(double)`).
   - `DicomFile.mm#L1503-L1687` & `DCMPix.m#L4734-L4900`: `getLSM`/`LoadLSM` lacks `NULL` check on `fp` and trusts 32-bit `TIF_STRIPOFFSETS`/`TIF_STRIPBYTECOUNTS`/`TIF_CZ_LSMINFO` as direct `fseek` offsets.
   - `NIfTI_Library/nifti1_io.c#L6082-L6250`: `nifti_image_to_ascii` uses unbounded `sprintf(buf + strlen(buf), ...)` into a fixed 65,534-byte buffer.
   - `DicomDatabase.mm#L3074-L3082`: inverted check `if (boundaryRange.location != NSNotFound) lastBoundaryLocation = dataLength;` plus `NSUInteger` underflows (`DICMRange.location - 128`, `boundaryRange.location - 2 - datasetOffset`).
8. **Legacy `WebView` with JS Enabled on `/tmp` SR Files & Unescaped Reports:**
   - `DicomFile.mm#L2041-L2076`, `DCMPix.m#L5944-L5977`, `BrowserController.m#L7020-L7053`, and `WebPortalConnection+Data.mm#L2769-L2795` invoke `dsr2html` -> `/tmp/dicomsr_osirix/<filePath lastPathComponent>.xml` -> `Decompress pdfFromURL` (`Decompress.mm#L808-L833`), which loads the `/tmp` file in legacy `WebView` with `[webPrefs setJavaScriptEnabled: YES]`. `StructuredReport.mm#L647-L656` & `StructuredReportController.mm#L339-L341` write `/tmp/<StudyUID>.html` into legacy `WebView`.
   - `Reports.m#L389-L483` & `QTExportHTMLSummary.m#L134-L371` interpolate raw DICOM tags into `.odt`/`.pages`/RTF/HTML templates; `BrowserController.m#L923,L970` extracts ZIPs to `/tmp/unzip_folder`; `BLAuthentication.m#L357-L363` passes `forProcess` to `popen("/bin/ps ... | grep ...")`.

---

## 4. Network Attack Surface

| Service | Default State (`DefaultsOsiriX.m`) | Port & Bind Address | Authentication & Access Control | TLS / Transport Security |
|---|---|---|---|---|
| **DICOM Listener (SCP)** | **ON** (`STORESCP=1`, `USESTORESCP=1`, `activateCFINDSCP=1`, `activateCGETSCP=1`, `allow_qr_*=1`) | `11112` on `0.0.0.0` (`INADDR_ANY`) | **None** (`peerInAETitle` commented out; C-MOVE restrictions disabled) | `STORESCPTLS` **OFF**; exports key to `/tmp/TLSKey*` via CLI `-passin`/`-passout`; `IgnorePeerCertificate` default; `NULL`/`EXPORT`/`RC4`/`DES`/`DH_anon` ciphers |
| **Built-in Web Server / Portal** | **OFF** (`httpWebServer=0`; `wadoServer=YES`; `passwordWebServer` & `encryptedWebServer` unset -> `NO`) | `3333` on `0.0.0.0` / `::` | Predictable `random()`+MD5 SIDs; missing cookie flags; WADO 3-UID bypass; `DicomImage` IDOR; no CSRF (`/quitOsiriX` GET) | Cleartext HTTP default when enabled; 1024-bit RSA self-signed cert with `pass:password` |
| **XML-RPC Server & `horos://` URL** | **OFF** (`httpXMLRPCServer=0`), **1-click alert permanently enables** (`Activate & Restart`) | `8080` on `0.0.0.0` | **None** (`N2ConnectionListener`); URL scheme also invokes `XMLRPCServer methodCall:` directly | Cleartext TCP/HTTP only |
| **Bonjour DB Sharing** | **OFF** (`bonjourSharing=0`; `bonjourPasswordProtected=NO`); `_dicom._tcp.` **ON** | `8780` (`N2ConnectionListener`) | **Complete bypass** (`PASWD` never gates `DATAB`, `DICOM`, `SETVA`, `SENDD`, `DCMSE`) + `NSUnarchiver` RCE | Unencrypted TCP; HTTP plist sync (`syncDICOMNodesURL` / `syncOsiriXDBURL`) |
| **DICOMweb / WADO Client** | On user query/download | Outbound HTTP/HTTPS | Credentials in URL (`user:pass@host`) | **`setAllowsAnyHTTPSCertificate:YES`** disables TLS validation |
| **Update & Plugin Manager** | **ON** (`CheckHorosUpdates=1`, `checkForUpdatesPlugins=1`) | Outbound HTTP | None (unsigned `.zip` -> `[NSBundle load]`) | Cleartext HTTP (`NSAllowsArbitraryLoads=YES`); active MITM -> RCE |

### 4.1 DICOM Listener (`C-STORE` / `C-FIND` / `C-MOVE` / `C-GET` SCP)
- **Enabled by Default on `0.0.0.0:11112`:** `DefaultsOsiriX.m#L784,L873,L1106-L1107,L1137-L1149,L1244` enable `STORESCP`, `USESTORESCP`, `activateCGETSCP`, `activateCFINDSCP`, and all `allow_qr_*` flags (including `allow_qr_blank_query` and `allow_qr_custom_dicom_field`). `AppController.m#L4083` spawns `DCMTKQueryRetrieveSCP` at startup; `DCMTKQueryRetrieveSCP.mm#L347` -> `dul.cc#L2227-L2229` binds `INADDR_ANY` (`0.0.0.0:11112`).
- **No Peer Allowlist or C-MOVE Restriction:** `Binaries/dcmtk-source/dcmqrdb/dcmqrsrv.mm#L1621-L1634` comments out `config_->peerInAETitle(...)`. `DCMTKQueryRetrieveSCP.mm#L243-L245` sets `restrictMoveToSameAE_ = OFFalse`, `restrictMoveToSameHost_ = OFFalse`, and `restrictMoveToSameVendor_ = OFFalse`. Any host reaching port `11112` can enumerate all PHI via `C-FIND`, exfiltrate studies via `C-GET`/`C-MOVE`, or push crafted DICOMs via `C-STORE` (triggering `SEC-01` & `SEC-04`).
- **DICOM TLS Weaknesses:** `STORESCPTLS` defaults to `NO` (`AppController.m#L2240,L2342`). When enabled, `DICOMTLS.h#L48-L52` & `DCMTKQueryRetrieveSCP.mm#L422-L441` export keys/certs to `/tmp/TLSCert*` and `/tmp/TLSKey*` via `DDKeychain.m#L1031-L1066`, which runs `/usr/bin/openssl pkcs12 ... -passin pass:<pw> -passout pass:<pw>` (leaking `TLS_PRIVATE_KEY_PASSWORD` in `ps`), seeds `/tmp/OsiriXTLSSeed` from mouse location + timestamp (`DDKeychain.m#L1141-L1148`), defaults to `IgnorePeerCertificate` (`OSIListenerPreferencePanePref.mm#L231-L234`, `OSILocationsPreferencePanePref.m#L875`, `DCMTKQueryRetrieveSCP.mm#L511-L512`), and exposes `TLS_RSA_WITH_NULL_*`, `EXPORT`, `RC4`, `DES`, `3DES`, and `DH_anon` ciphers (`DICOMTLS.m#L44-L98`) while `tlslayer.cc#L253-L278` permits TLS 1.0/1.1.

### 4.2 Built-in Web Server & Web Portal (`cocoahttpserver` + `WebPortal*`)
- **Defaults & Binding:** `httpWebServer` defaults to `"0"` (`DefaultsOsiriX.m#L986`, port `3333` at `#L987`), while `wadoServer` defaults to `YES` (`#L1739`; `WebPortal.mm#L185-L198` also supports unauthenticated HTTP `wadoOnlyServer`). Crucially, `passwordWebServer` and `encryptedWebServer` are unset (`NO`) in `DefaultsOsiriX.m`—enabling `httpWebServer` starts an **unauthenticated cleartext HTTP server** bound to `0.0.0.0` and `::` (`AsyncSocket.m#L1331,L1339`), advertised via Bonjour (`HTTPServer.m#L267-L270`).
- **Sessions, Cookies & CSRF:**
  - `WebPortal.mm#L749-L764`: `OSID` = `MD5(random())` (31-bit PRNG seeded via `srandom(time(NULL))` at `AppController.m#L2948`, `PSGenerator.m#L55,L80`).
  - `WebPortalSession.mm#L96-L110,L148-L153`: tokens/challenges = `MD5(timeIntervalSinceReferenceDate)`.
  - `WebPortalResponse.mm#L86-L88`: `Set-Cookie: OSID=<sid>; path=/` without `HttpOnly`, `Secure`, or `SameSite`; `WebPortalConnection.mm#L1087-L1103` accepts `?sid=` and `?token=` in `GET` URLs.
  - No CSRF protection on state-changing routes or admin `GET /quitOsiriX` (`WebPortalConnection.mm#L631`).
- **Auth Bypasses & IDOR:**
  - `WebPortalConnection.mm#L307-L335`: excludes `/wado`, `/weasis/`, `/password_forgotten`, etc. from authentication.
  - `WebPortalConnection+Data.mm#L2033-L2058`: `wadoRequestRequireValidToken=1` only returns `401` when `tokenFound == NO` **and** any of `studyUID`, `seriesUID`, or `objectUID` is empty—providing all three UIDs bypasses authentication completely.
  - `WebPortalConnection+Data.mm#L255-L281` (`objectWithXID:`): `if ([o isKindOfClass:[DicomImage class]])` at `#L268` is unreachable inside the outer `if (Study || Series)` block, allowing any authenticated user to read arbitrary images across patients (IDOR).
- **Path Traversal, `NSPredicate` Injection, SSTI & XSS:**
  - `WebPortalConnection.mm#L469-L477`: assigns `requestedPath` from `[urlComponenents objectAtIndex:0]` on every line, so only the final `//../` strip applies; `/../` traverses out of `dirToScanForFile` (`WebPortal.mm#L588-L592`) to read arbitrary files, and `/weasis/` (`#L499-L509`) lacks path canonicalization.
  - `WebPortalConnection+Data.mm#L427-L428,L449-L450`: `searchID` and `searchAccessionNumber` pass unescaped input into `[NSPredicate predicateWithFormat:search]`.
  - `WebPortalResponse.mm#L254,L350,L401-L410` + `errors.pvt.html` / `messages.pvt.html`: `addError:`/`addMessage:` embed raw user params (`originalName`, `destUser.name` at `WebPortalConnection+Data.mm#L1319-L1322,L1725-L1853`), and `IF`/`FOREACH` recursively re-evaluate `%...%` expressions (SSTI + XSS).
  - `WebPortalConnection.mm#L727-L761,L963`: extracts uploads via `/usr/bin/unzip -o -d osirixUnzippedFolder` in `/tmp/`; `WebPortalConnection+Data.mm#L2081-L2097,L2823-L2841` encrypts ZIPs using `user.password` (`"********"` after hash conversion).
- **HTTPS Self-Signed Key:** `DDKeychain.m#L186-L286` generates a 1024-bit RSA key wrapped with hardcoded `pass:password` (`#L271`).

### 4.3 XML-RPC Server & `horos://` / `osirix://` URL Scheme
- **1-Click Permanent Network Listener Activation (`AppController.m#L2375-L2470`, `DefaultsOsiriX.m#L984-L985`):**
  While `httpXMLRPCServer` defaults to `"0"` (port `8080`), clicking any webpage link with `horos://` or `osirix://` triggers an alert (`AppController.m#L2384-L2391`) where clicking **"Activate & Restart"** permanently sets `httpXMLRPCServer = YES`. On next launch (`AppController.m#L4095-L4097`), `XMLRPCInterface init` (`XMLRPCMethods.mm#L71-L83`) binds an **unauthenticated** TCP listener on `0.0.0.0:8080` (`N2ConnectionListener`).
- **Critical Unauthenticated XML-RPC & URL-Scheme Primitives (`XMLRPCMethods.mm#L105-L144,L185-L234,L521-L648,L727-L738`):**
  - `FindObject:` (`DBWindowFind`, `XMLRPCMethods.mm#L545`): passes attacker-controlled `request` straight to `[NSPredicate predicateWithFormat:request]` (**`NSPredicate` format injection**).
  - `execute: "Delete"` (`XMLRPCMethods.mm#L630-L638`): deletes every matched `DicomStudy` from Core Data and saves—an unauthenticated attacker on port `8080` (or via a `horos://` link once enabled) can wipe the entire database via `request="1==1"`.
  - `KillOsiriX` (`#L185-L191`): terminates Horos immediately (remote DoS).
  - `DownloadURL` (`#L203-L307`): arbitrary SSRF + `.xml`/`.dcm`/`.zip`/`.osirixzip` ingestion into `WADODownload`.
  - `OpenDatabase` (`#L727-L738`): switches active database or creates a new DB at an arbitrary filesystem path.
- **Direct URL Invocation & `NSUInteger` Underflow (`AppController.m#L2452-L2469`):**
  Once `httpXMLRPCServer` is enabled, any `horos://?methodName=DBWindowFind&...` link invokes `[XMLRPCServer methodCall:...]` directly from the browser (`#L2465-L2469`). Additionally, `#L2453-L2455` calls `[value characterAtIndex:0]` and `[value substringWithRange:NSMakeRange(1, value.length-2)]`, causing an out-of-bounds read on empty values and an `NSUInteger` underflow on 1-character quote strings (`value = "'"`).

### 4.4 Bonjour Sharing
- **DICOM Bonjour (`_dicom._tcp.`) ON by default** (`DefaultsOsiriX.m#L1078-L1079`): `AppController.m#L2116-L2178` advertises `AETITLE`/`AEPORT`, and `DCMNetServiceDelegate.m#L189,L426-L520` auto-adds discovered nodes.
- **Horos DB Sharing (`_osirixdb._tcp.` TCP `8780`, `BonjourPublisher.m#L143`):** OFF by default (`bonjourSharing` unset -> `NO`). `O2DatabaseConnection` runs unencrypted TCP and **never tracks or enforces `PASWD` authentication state** (`#L311-L387,L629-L656`), exposing `DATAB` (full SQLite DB download), `DICOM` (arbitrary file read when path begins with `'/'` at `#L924`), `MFILE`, `SENDD`/`SENDG`, `SETVA`, and `DCMSE` (outbound C-STORE SSRF) unauthenticated.
- **Client `NSUnarchiver` RCE (`RemoteDicomDatabase.mm#L433-L439`)** & **Cleartext HTTP Sync (`DefaultsOsiriX.m#L1050-L1051`, `DCMNetServiceDelegate.m#L297-L303`, `BonjourBrowser.m#L138-L152`):** Fetches `DICOMNodes.plist` / `OsiriXDB.plist` over HTTP.

### 4.5 DICOMweb & WADO
- **Client TLS Bypass:** `WADODownload.m#L48-L51,L333-L336` and `DCMTKQueryNode.mm#L367-L368,L997-L1001` invoke private `[NSURLRequest setAllowsAnyHTTPSCertificate:YES forHost:]` for all `https://` WADO URLs, enabling trivial MITM.
- **URL Credentials:** `DCMTKQueryNode.mm#L989-L992` & `OSILocationsPreferencePanePref.m#L448-L449` embed `WADOUsername:WADOPassword@host` in URLs (leaking into `NSLog` at `WADODownload.m#L74`).

### 4.6 Update Check, Plugin Auto-Update, `FeedbackReporter`, & `homephone.framework`
- **ATS Disabled:** `Horos/Info.plist#L255-L259` sets `NSAllowsArbitraryLoads = true`.
- **Cleartext App & Plugin Updates -> RCE:** `CheckHorosUpdates=1` (`DefaultsOsiriX.m#L1002`) polls `http://www.horosproject.org/horos-content/version.xml` (`url.h#L64`, `AppController.m#L4437-L4443`). `checkForUpdatesPlugins=1` (`DefaultsOsiriX.m#L885`) polls `http://www.horosproject.org/horos-content/plugins/{osirix,horos}plugins.plist` (`url.h#L84-L88`, `PluginManager.m#L1625-L1741`), downloads `.zip` updates over HTTP to `/tmp/`, unzips, and calls `[PluginManager loadPluginAtPath:]` (`PluginManagerController.m#L817-L863,L1025-L1129`) with zero signature/hash checks.
- **FeedbackReporter (`FeedbackReporter.framework`):** `AppController.m#L5875-L5898` returns `NSUserDefaults` un-anonymized (exposing `WADOPassword`, `bonjourPassword`, etc.) and embeds hardcoded Gmail SMTP credentials (`horoscrashreport@gmail.com` / `wmN-7eh-47N-AxJ`).
- **`homephone.framework`:** `Binaries/homephone.framework/homephone` (`io.horoscloud.homephone`) is **`x86_64`-only** and still copied into `Horos.app/Contents/Frameworks/` (`project.pbxproj#L3316`), though `otool -L` / `nm -u` confirm it is not linked (`USEHOMEPHONE` undefined). Binary inspection shows telemetry (`IOPlatformUUID`, `CFBundleVersion`, plugins, viewer launches) targeting `https://homephone.horoscloud.io/api/horosaction`.

---

## 5. App Protections & Secrets

### 5.1 App Sandbox, Hardened Runtime, & Signing
- **App Sandbox Disabled in Release:** `Horos.xcodeproj/project.pbxproj#L13300` sets `ENABLE_APP_SANDBOX = NO;` (`Debug` sets `YES` at `#L13708`; `Horos/Horos.entitlements` is `<dict/>`).
- **Release Binary Entitlements (`codesign -dvvv --entitlements - build/Build/Products/Release/Horos.app`):**
  - `Mach-O thin (arm64)`, `Flags=0x10002(adhoc,runtime)`, `TeamIdentifier=not set`
  - `com.apple.security.get-task-allow = true` (allows arbitrary debugging / `task_for_pid` memory injection in Release!)
  - `com.apple.security.cs.disable-library-validation = true` (permits loading unsigned / third-party dylibs & plugins)
  - `com.apple.security.automation.apple-events = true`
  - `com.apple.security.app-sandbox`: **ABSENT**
- **`Decompress` Code-Signing Mismatch:** Standalone `Decompress` binary encounters a Team ID code-signing mismatch when loading `DCM.framework` outside the main bundle context unless signed consistently with matching Team IDs / bundle embedding.

### 5.2 Unsigned Plugin Loading (`Horos/Sources/PluginManager.m`)
- **Scanned Sources (`PluginManager.m#L833-L847,L919-L936`):** `--LoadPlugin <path>` CLI argument, bundle `PlugIns/`, `~/Library/Application Support/Horos/Plugins/` (where `HorosCloud.horosplugin.zip` auto-unzips at `#L772-L825`), `~/Library/Application Support/Horos App/Plugins/`, and `/Library/Application Support/Horos/Plugins/`, resolving symlinks/aliases (`#L936`).
- **Disabled Signature Check (`PluginManager.m#L568-L571`):** `+isPluginBundleSignatureValid:` unconditionally returns `YES` before `[plugin load]`. `PluginManager.m#L1124,L1134,L1282,L1428` also invokes `BLAuthentication` (`AuthorizationExecuteWithPrivileges`) for `/bin/mv`, `/bin/cp`, `/bin/mkdir`.

### 5.3 Legacy `WebView` (`<WebKit/WebKit.h>`) Usage
All web views in Horos use deprecated WebKit1 `WebView` rather than `WKWebView`:
1. `Decompress/Decompress.mm#L808-L833` (`pdfFromURL`, JS explicitly enabled on `/tmp` SR files)
2. `Horos/Sources/StructuredReportController.h#L16,L37` & `.mm#L308-L343` (renders SR HTML via `file://` URL)
3. `Horos/Sources/PluginManagerController.h#L40,L66` & `.m#L300-L318,L556,L644` (loads HTTP plugin catalog URLs)
4. `Horos/Sources/SplashScreen.h#L42,L52-L54` & `.m#L133-L177` (loads local `Splash/*.html`)
5. `Horos/Sources/IChatTheatreDelegate.h#L16,L22` (`IBOutlet WebView *web;`)

### 5.4 Stored Credentials & Secrets Inventory

| Credential / Secret | Storage / Location | Protection / Weakness | Citation |
|---|---|---|---|
| **Hardcoded Gmail SMTP creds** | Binary source literal (`horoscrashreport@gmail.com` / `wmN-7eh-47N-AxJ`) | Plaintext in source & compiled Mach-O binary | [`Horos/Sources/AppController.m#L5890-L5898`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/AppController.m#L5890-L5898) |
| **WADO HTTP Basic Auth (`WADOPassword`)** | `NSUserDefaults` (`SERVERS` array in `org.horosproject.horos.plist`) | Plaintext in plist; embedded in `user:pass@host` URLs; leaked in un-anonymized FeedbackReporter reports | [`OSILocationsPreferencePanePref.m#L448-L509`](file:///Users/jarrelscy/src/external/horos/Preference%20Panes/OSILocationsPreferencePane/OSILocationsPreferencePanePref.m#L448-L509); [`DCMTKQueryNode.mm#L989-L992`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DCMTKQueryNode.mm#L989-L992) |
| **Bonjour DB password (`bonjourPassword`)** | `NSUserDefaults` (`org.horosproject.horos.plist`) | Plaintext in plist; sent plaintext over TCP `8780` (`PASWD`) | [`NSUserDefaults+OsiriX.mm#L200-L203`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/NSUserDefaults+OsiriX.mm#L200-L203); [`BonjourPublisher.m#L642-L656`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/BonjourPublisher.m#L642-L656) |
| **Web Portal user passwords (`WebPortalUser`)** | Core Data SQLite (`~/Library/Application Support/Horos/WebUsers.sql`) | Plaintext until `convertPasswordToHashIfNeeded`, then unsalted `SHA1(password + username)`; min 4 chars; `srandom(time(NULL))` in `PSGenerator.m`; static SHA-1 hash sent over wire (pass-the-hash) | [`WebPortalUser.mm#L102-L240`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalUser.mm#L102-L240); [`PSGenerator.m#L55,L80`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/PSGenerator.m#L55); [`WebPortalConnection.mm#L1173-L1180`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/WebPortalConnection.mm#L1173-L1180) |
| **DICOM TLS key passphrase** | Static `TLS_PRIVATE_KEY_PASSWORD` (`arc4random() % 62` x 10) + `/tmp/TLSKey*` | Passed on CLI (`-passin pass:... -passout pass:...`) to `/usr/bin/openssl`; PEM sits in `/tmp` | [`DICOMTLS.m#L130-L156`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/DICOMTLS.m#L130-L156); [`DDKeychain.m#L1051-L1060`](file:///Users/jarrelscy/src/external/horos/cocoahttpserver/DDKeychain.m#L1051-L1060) |
| **Web Portal PKCS#12 passphrase** | Hardcoded `"pass:password"` in `createNewIdentity` | Hardcoded CLI passphrase + 1024-bit RSA key | [`DDKeychain.m#L208,L268-L274`](file:///Users/jarrelscy/src/external/horos/cocoahttpserver/DDKeychain.m#L208) |
| **HTTP Server & Mail SMTP passwords** | macOS Keychain (`"OsiriX HTTP Server"` / `SecKeychainFindInternetPassword`) | Legacy Keychain APIs; `CSMailMailClient.m` reads Mail.app SMTP passwords from Keychain | [`DDKeychain.m#L84-L175`](file:///Users/jarrelscy/src/external/horos/cocoahttpserver/DDKeychain.m#L84-L175); [`CSMailMailClient.m#L392-L425`](file:///Users/jarrelscy/src/external/horos/Horos/Sources/CSMailMailClient.m#L392-L425) |
