#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOROS="$(cd "$SCRIPT_DIR/../.." && pwd)"
DCM="$HOROS/DCM Framework"
BUILD_REL="$HOROS/build/Build/Intermediates.noindex/Horos.build/Release"
OUT_DIR="${OUT_DIR:-/tmp/horos_fuzz_build}"
OBJDIR_DICOM="$OUT_DIR/objs_dicom"
OBJDIR_NIFTI="$OUT_DIR/objs_nifti"
mkdir -p "$OBJDIR_DICOM" "$OBJDIR_NIFTI" "$OUT_DIR/corpus_dicom" "$OUT_DIR/corpus_nifti" "$OUT_DIR/artifacts_dicom" "$OUT_DIR/artifacts_nifti"

# Copy plist dictionaries next to binary so NSBundle finds them
cp "$DCM/tagDictionary.plist" "$OUT_DIR/"
cp "$DCM/nameDictionary.plist" "$OUT_DIR/"

INCLUDES=(
  -I"$DCM"
  -I"$HOROS/Horos/Sources"
  -I"$BUILD_REL/CharLS.build/Install/include"
  -I"$BUILD_REL/OpenJPEG.build/Install/include"
  -I"$BUILD_REL/OpenJPEG.build/Install/include/OpenJPEG"
  -I"$BUILD_REL/DCMTK.build/Install/include"
  -I"$BUILD_REL/DCMTK.build/Install/include/dcmtk/config"
  -I"$BUILD_REL/DCMTK.build/Install/include/dcmtk/ofstd"
  -I"$HOROS/DCMTK/dcmjpeg/libijg8"
  -I"$HOROS/DCMTK/dcmjpeg/libijg12"
  -I"$HOROS/DCMTK/dcmjpeg/libijg16"
)

COMMON_FLAGS=(
  -fsanitize=fuzzer-no-link,address,undefined
  -fno-omit-frame-pointer
  -g -O1
  -Wno-deprecated-declarations
  -Wno-objc-method-access
  -Wno-incompatible-pointer-types
  -Wno-int-conversion
  -Wno-pointer-sign
  -Wno-format
  -Wno-switch
  -Wno-unused-value
  -Wno-return-type
  -include "$DCM/prefix.pch"
  "${INCLUDES[@]}"
)

M_FILES=(
  DCMAbstractSyntaxUID.m
  DCMAttribute.m
  DCMAttributeTag.m
  DCMCalendarDate.m
  DCMCharacterSet.m
  DCMDataContainer.m
  DCMEncapsulatedPDF.m
  DCMLimitedObject.m
  DCMObject.m
  DCMPixelDataAttributeJPEG12.m
  DCMPixelDataAttributeJPEG16.m
  DCMPixelDataAttributeJPEG8.m
  DCMPresentationState.m
  DCMSequenceAttribute.m
  DCMTagDictionary.m
  DCMTagForNameDictionary.m
  DCMTransferSyntax.m
  DCMValueRepresentation.m
  jpegdatasrc.m
)

echo "=== Building fuzz_dicom ==="
PIDS=()
for f in "${M_FILES[@]}"; do
  xcrun clang -x objective-c "${COMMON_FLAGS[@]}" -c "$DCM/$f" -o "$OBJDIR_DICOM/${f}.o" &
  PIDS+=($!)
  if [ "${#PIDS[@]}" -ge 4 ]; then
    for p in "${PIDS[@]}"; do wait "$p"; done
    PIDS=()
  fi
done
for p in "${PIDS[@]}"; do wait "$p"; done

xcrun clang++ -x objective-c++ "${COMMON_FLAGS[@]}" -c "$DCM/DCMPixelDataAttribute.mm" -o "$OBJDIR_DICOM/DCMPixelDataAttribute.mm.o" &
P1=$!
xcrun clang++ -fsanitize=fuzzer-no-link,address,undefined -fno-omit-frame-pointer -g -O1 -Wno-deprecated-declarations "${INCLUDES[@]}" -c "$HOROS/Horos/Sources/OPJSupport.cpp" -o "$OBJDIR_DICOM/OPJSupport.cpp.o" &
P2=$!
xcrun clang++ -x objective-c++ "${COMMON_FLAGS[@]}" -c "$SCRIPT_DIR/fuzz_dicom.mm" -o "$OBJDIR_DICOM/fuzz_dicom.o" &
P3=$!
wait $P1 $P2 $P3

xcrun clang++ -fsanitize=address,undefined -fno-omit-frame-pointer -g -O1 \
  "$OBJDIR_DICOM"/*.o \
  "$SCRIPT_DIR/mini_fuzzer.cc" \
  "$BUILD_REL/CharLS.build/Install/lib/libCharLS.a" \
  "$BUILD_REL/OpenJPEG.build/Install/lib/libopenjp2.a" \
  "$BUILD_REL/DCMTK.build/Install/lib/libijg8.a" \
  "$BUILD_REL/DCMTK.build/Install/lib/libijg12.a" \
  "$BUILD_REL/DCMTK.build/Install/lib/libijg16.a" \
  "$BUILD_REL/DCMTK.build/Install/lib/libofstd.a" \
  -lz \
  -framework Cocoa -framework Accelerate -framework IOKit -framework Foundation \
  -o "$OUT_DIR/fuzz_dicom"

echo "=== Building fuzz_nifti ==="
xcrun clang -fsanitize=fuzzer-no-link,address,undefined -fno-omit-frame-pointer -g -O1 \
  -I"$HOROS/NIfTI_Library" -c "$HOROS/NIfTI_Library/nifti1_io.c" -o "$OBJDIR_NIFTI/nifti1_io.o" &
N1=$!
xcrun clang -fsanitize=fuzzer-no-link,address,undefined -fno-omit-frame-pointer -g -O1 \
  -I"$HOROS/NIfTI_Library" -c "$HOROS/NIfTI_Library/znzlib.c" -o "$OBJDIR_NIFTI/znzlib.o" &
N2=$!
xcrun clang -fsanitize=fuzzer-no-link,address,undefined -fno-omit-frame-pointer -g -O1 \
  -I"$HOROS/NIfTI_Library" -c "$SCRIPT_DIR/fuzz_nifti.c" -o "$OBJDIR_NIFTI/fuzz_nifti.o" &
N3=$!
wait $N1 $N2 $N3

xcrun clang++ -fsanitize=address,undefined -fno-omit-frame-pointer -g -O1 \
  "$OBJDIR_NIFTI/nifti1_io.o" "$OBJDIR_NIFTI/znzlib.o" "$OBJDIR_NIFTI/fuzz_nifti.o" \
  "$SCRIPT_DIR/mini_fuzzer.cc" \
  -lm \
  -o "$OUT_DIR/fuzz_nifti"

echo "=== Running All Regression Inputs ==="
export ASAN_OPTIONS="detect_leaks=0:symbolize=1:abort_on_error=1"
export UBSAN_OPTIONS="print_stacktrace=1:halt_on_error=1"

"$OUT_DIR/fuzz_dicom" -timeout=5 "$SCRIPT_DIR"/regressions/dicom_*.dcm
"$OUT_DIR/fuzz_nifti" -timeout=5 "$SCRIPT_DIR"/regressions/nifti_*.nii
echo "ALL REGRESSIONS PASSED (0 crashes, 0 ASan/UBSan errors, 0 timeouts)!"

if [ "${RUN_FUZZ:-0}" = "1" ]; then
  FUZZ_TIME="${FUZZ_TIME:-30}"
  echo "=== Running ${FUZZ_TIME}s fuzz pass on fuzz_dicom ==="
  cp "$SCRIPT_DIR"/regressions/dicom_*.dcm "$OUT_DIR/corpus_dicom/"
  if [ -d "$HOROS/test-data/dicom-samples" ]; then
    cp "$HOROS"/test-data/dicom-samples/*.dcm "$OUT_DIR/corpus_dicom/" 2>/dev/null || true
  fi
  "$OUT_DIR/fuzz_dicom" -max_total_time="$FUZZ_TIME" -timeout=5 -fork=2 \
    -artifact_prefix="$OUT_DIR/artifacts_dicom/" "$OUT_DIR/corpus_dicom"

  echo "=== Running ${FUZZ_TIME}s fuzz pass on fuzz_nifti ==="
  cp "$SCRIPT_DIR"/regressions/nifti_*.nii "$OUT_DIR/corpus_nifti/"
  "$OUT_DIR/fuzz_nifti" -max_total_time="$FUZZ_TIME" -timeout=5 -fork=2 \
    -artifact_prefix="$OUT_DIR/artifacts_nifti/" "$OUT_DIR/corpus_nifti"
fi
