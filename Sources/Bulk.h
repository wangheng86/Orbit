#pragma once
#include <stdint.h>
#include <stddef.h>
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
    uint32_t modified, accessed, created;
    uint64_t fileID;
    uint32_t modifiedNanos;
    int32_t device;
} OrbitEntry;
typedef struct {
    int64_t files, folders, skipped, links, duplicates, allocated, batches, fallback, excluded;
    double branchProgress;
} OrbitStats;
typedef int (*OrbitReport)(void *, OrbitStats);
void *orbit_scan(int fd, int workers, int legacy, uint32_t cutoff, const char *limitedRoot, OrbitReport report, void *context,
                 OrbitEntry *root, OrbitStats *stats, int *error);
void orbit_release(void *owner);
// A journal index borrows the immutable scan. It never opens event paths.
typedef int (*OrbitCancelled)(void *);
typedef struct {
    uint64_t day, week, month, end;
    uint32_t one, seven, thirty, now;
} OrbitWindowBounds;
void *orbit_index(OrbitEntry root, const char *relative, OrbitWindowBounds bounds);
void orbit_select_candidates(void *index, int64_t floor, int allDirectories);
int orbit_candidate(void *index, uint64_t fileID);
uint64_t orbit_small_count(void *owner, const OrbitDirectory *directory, int direct);
void orbit_index_release(void *index);
void orbit_record(void *index, const char *path, uint64_t fileID, uint32_t flags, uint64_t event);
int orbit_batch(void *index, void *paths, const uint32_t *flags, const uint64_t *ids, size_t count);
// The directory view has two independent metrics. 3 is the manual log
// projection, 5 counts current files using scan timestamps alone.
enum { OrbitDirectoryEvents = 3, OrbitDirectoryFiles = 5 };
void *orbit_project(void *index, int mode, int days, int64_t minimum, uint32_t cutoff,
                    OrbitCancelled cancelled, void *context, OrbitEntry *root);
#ifdef __cplusplus
}
#endif
