// Binaries/dcmtk-source/dcmqrdb/dcmqrsec.h
#ifndef DCMQRSEC_H
#define DCMQRSEC_H

#include <stddef.h>
#include <string.h>
#include <limits.h>

/// Strict DICOM UI VR validation (PS3.5): 1..64 chars, only ASCII '0'-'9' and '.',
/// no leading/trailing '.', no "..", no path separators. Blocks CVE-2022-2119/2120/2026-50003.
static inline bool dcmqr_is_valid_uid(const char *uid)
{
    if (uid == NULL || uid[0] == '\0') return false;
    size_t len = 0;
    char prev = '\0';
    for (const unsigned char *p = (const unsigned char *)uid; *p != '\0'; ++p) {
        if (++len > 64) return false;
        unsigned char c = *p;
        if (!((c >= '0' && c <= '9') || c == '.')) return false;
        if (c == '.' && (len == 1 || prev == '.')) return false;
        prev = (char)c;
    }
    if (prev == '.') return false;
    return true;
}

/// Validates that `candidatePath` is a direct child inside `expectedDir` with no traversal.
static inline bool dcmqr_is_path_within_dir(const char *candidatePath, const char *expectedDir)
{
    if (!candidatePath || !expectedDir || expectedDir[0] == '\0') return false;
    size_t dirLen = strlen(expectedDir);
    while (dirLen > 1 && expectedDir[dirLen - 1] == '/') --dirLen;
    if (strncmp(candidatePath, expectedDir, dirLen) != 0) return false;
    if (candidatePath[dirLen] != '/') return false;
    const char *base = candidatePath + dirLen + 1;
    if (base[0] == '\0' || strcmp(base, ".") == 0 || strcmp(base, "..") == 0) return false;
    if (strchr(base, '/') != NULL || strchr(base, '\\') != NULL) return false;
    return true;
}

#endif
