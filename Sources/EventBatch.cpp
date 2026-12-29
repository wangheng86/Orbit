#include "Bulk.h"
#include <CoreServices/CoreServices.h>
#include <limits.h>

// Callback payloads belong to FSEvents. Decode them in place, without
// constructing a Swift dictionary or retaining a path for every record.
extern "C" int orbit_batch(void *index,void *paths,const uint32_t *flags,const uint64_t *ids,size_t count) {
    auto array = static_cast<CFArrayRef>(paths);
    int status = 0;
    for (size_t i=0;i<count;++i) {
        if (flags[i] & kFSEventStreamEventFlagHistoryDone) return status|1;
        if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs|kFSEventStreamEventFlagKernelDropped|
                        kFSEventStreamEventFlagUserDropped|kFSEventStreamEventFlagEventIdsWrapped|
                        kFSEventStreamEventFlagRootChanged)) status |= 2;
        constexpr auto relevant = kFSEventStreamEventFlagItemCreated|kFSEventStreamEventFlagItemModified|
                                  kFSEventStreamEventFlagItemRemoved|kFSEventStreamEventFlagItemRenamed;
        if (!(flags[i] & relevant)) continue;
        auto item = static_cast<CFDictionaryRef>(CFArrayGetValueAtIndex(array,i));
        int64_t inode = 0;
        auto number = static_cast<CFNumberRef>(CFDictionaryGetValue(item,kFSEventStreamEventExtendedFileIDKey));
        if (number) CFNumberGetValue(number,kCFNumberSInt64Type,&inode);
        if (!orbit_candidate(index,uint64_t(inode))) continue;
        auto value = static_cast<CFStringRef>(CFDictionaryGetValue(item,kFSEventStreamEventExtendedDataPathKey));
        if (!value) {status |= 2; continue;}
        char buffer[PATH_MAX*3];
        const char *path = CFStringGetCStringPtr(value,kCFStringEncodingUTF8);
        if (!path) {
            if (!CFStringGetCString(value,buffer,sizeof buffer,kCFStringEncodingUTF8)) {status |= 2; continue;}
            path = buffer;
        }
        orbit_record(index,path,uint64_t(inode),flags[i],ids[i]);
    }
    return status;
}
