#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    struct OrbitEntry *items;
    uint32_t count, latestFile;
    int64_t oldBytes, undatedBytes;
} OrbitDirectory;
typedef struct OrbitEntry {
    const char *name;
    OrbitDirectory *directory;
    int64_t size;
    uint8_t folder, note, dataless, incomplete;
    // Whole Unix seconds at enumeration, zero when unavailable.
    uint32_t modified, accessed;
} OrbitEntry;
typedef struct {
    int64_t files, folders, skipped, links, duplicates, allocated, batches, fallback, excluded;
    double branchProgress;
} OrbitStats;
typedef int (*OrbitReport)(void *, OrbitStats);
void *orbit_scan(int fd, int workers, int legacy, uint32_t cutoff, const char *limitedRoot, OrbitReport report, void *context,
                 OrbitEntry *root, OrbitStats *stats, int *error);
void orbit_release(void *owner);
#ifdef __cplusplus
}
#endif
