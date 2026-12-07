#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "nifti1_io.h"

static bool g_init = false;

int LLVMFuzzerTestOneInput(const uint8_t *Data, size_t Size) {
  if (!g_init) {
    nifti_set_debug_level(0);
    g_init = true;
  }
  if (Size < 4 || Size > 131072) return 0;

  /* 1. Direct header conversion if >= 348 bytes */
  if (Size >= sizeof(nifti_1_header)) {
    nifti_1_header nhdr;
    memcpy(&nhdr, Data, sizeof(nifti_1_header));
    nifti_image *nim = nifti_convert_nhdr2nim(nhdr, "fuzz.nii");
    if (nim) {
      nifti_image_free(nim);
    }
  }

  /* 2. Full file read (handles header, extensions, voxel data) */
  bool is_gz = (Size >= 2 && Data[0] == 0x1f && Data[1] == 0x8b);
  char path[128];
  snprintf(path, sizeof(path), "/tmp/fuzz_nifti_%d.%s", (int)getpid(), is_gz ? "nii.gz" : "nii");
  FILE *f = fopen(path, "wb");
  if (!f) return 0;
  fwrite(Data, 1, Size, f);
  fclose(f);

  nifti_image *nim = nifti_image_read(path, 1);
  if (nim) {
    nifti_image_free(nim);
  }
  unlink(path);
  return 0;
}
