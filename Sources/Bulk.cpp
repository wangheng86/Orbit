#include "Bulk.h"
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_set>
#include <unordered_map>
#include <vector>
#include <string>
#include <string_view>
#include <strings.h>

namespace {
constexpr int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK;

// Fixed blocks keep pointers stable. Each worker allocates independently.
struct Pool {
    std::vector<std::unique_ptr<char[]>> blocks;
    char *next = nullptr;
    size_t left = 0;
    char *take(size_t bytes) {
        if (bytes > left) {
            left = std::max<size_t>(bytes, 256*1024);
            blocks.emplace_back(new char[left]);
            next = blocks.back().get();
        }
        char *p = next;
        next += bytes;
        left -= bytes;
        return p;
    }
};

// Carry only a path category through the queue. Never open an excluded child.
enum class Area { other, root, users, home, library, support, systemLibrary, priv, var, exclude };
Area descend(Area parent,const char *name) {
    using enum Area;
    auto is = [&](const char *part){return !strcasecmp(part,name);};
    switch (parent) {
    case root:
        if (is("Users")) return users;
        if (is("Library")) return systemLibrary;
        if (is("private")) return priv;
        if (is("Volumes") || is(".Spotlight-V100") || is(".Trashes")) return exclude;
        break;
    case users: return home;
    case home:
        if (is("Library")) return library;
        if (is("Documents") || is("Desktop") || is("Downloads") || is("Pictures") ||
            is("Music") || is("Movies") || is(".Trash") || is("Applications")) return exclude;
        break;
    case library:
        if (is("Application Support")) return support;
        if (is("Containers") || is("Group Containers") || is("Daemon Containers") ||
            is("Mail") || is("Messages") || is("Safari") || is("Calendars") ||
            is("CloudStorage") || is("Mobile Documents") || is("Sharing") ||
            is("HomeKit") || is("IdentityServices") || is("Accounts") ||
            is("PersonalizationPortrait") || is("Metadata") || is("Cookies") ||
            is("Suggestions") || is("IntelligencePlatform") || is("Photos") ||
            is("Biomes") || is("Trial") || is("Caches")) return exclude;
        break;
    case systemLibrary:
        if (is("Application Support")) return support;
        if (is("Apple") || is("Caches")) return exclude;
        break;
    case support:
        if (is("AddressBook") || is("CallHistoryDB") || is("CallHistoryTransactions") ||
            is("MobileSync") || is("com.apple.TCC") || is("FileProvider") ||
            is("Knowledge") || is("CloudDocs") || is("com.apple.sharedfilelist")) return exclude;
        break;
    case priv: if (is("var")) return var; break;
    case var: if (is("folders") || is("db") || is("root")) return exclude; break;
    default: break;
    }
    return other;
}
Area initialArea(const char *path) {
    if (!path) return Area::other;
    std::string_view rest(path);
    if (rest == "/System/Volumes/Data") return Area::root;
    if (rest.starts_with("/System/Volumes/Data/")) rest.remove_prefix(sizeof("/System/Volumes/Data")-1);
    Area area = Area::root;
    while (!rest.empty()) {
        if (rest.front() == '/') {rest.remove_prefix(1); continue;}
        auto next = rest.find('/');
        std::string part(rest.substr(0,next));
        area = descend(area,part.c_str());
        if (next == rest.npos) break;
        rest.remove_prefix(next);
    }
    return area;
}
struct Job { int fd; OrbitEntry *node; Area area; double share; };
struct Pending { size_t index; uint64_t inode; };
struct Worker {
    Pool names, nodes;
    alignas(8) char buffer[32768];
    std::vector<OrbitEntry> items;
    std::vector<Pending> dirs;
};
#pragma pack(push,4)
struct Record {
    uint32_t length;
    attribute_set_t attrs;
    uint32_t error;
    attrreference_t name;
    dev_t device;
    fsobj_type_t type;
    struct timespec created, modified, accessed;
    uint32_t flags;
    uint64_t id;
    uint32_t links;
    int64_t allocated;
};
#pragma pack(pop)
constexpr auto common = ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE |
                        ATTR_CMN_FLAGS | ATTR_CMN_FILEID;
constexpr auto fileAttrs = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE;
constexpr auto timeAttrs = ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME;
uint32_t seconds(time_t t) {
    return t > 0 && t <= UINT32_MAX ? static_cast<uint32_t>(t) : 0;
}

struct Engine {
    uint32_t cutoff = 0;
    dev_t device;
    bool legacy;
    std::unique_ptr<Worker[]> workers;
    std::mutex queueLock, inodeLock;
    std::condition_variable wake;
    std::deque<Job> jobs;
    int active = 0;
    bool finished = false;
    std::atomic<bool> stop{false};
    std::unordered_set<uint64_t> seen;
    // Only populated for the small-file report. No per-entry cost on a normal scan.
    struct SmallCount { uint64_t total = 0, local = 0; };
    std::unordered_map<const OrbitDirectory*,SmallCount> smallCounts;
    std::atomic<int64_t> files{0}, folders{0}, skipped{0}, links{0}, duplicates{0},
                         allocated{0}, batches{0}, fallback{0}, excluded{0};
    std::atomic<double> completed{0};
    void credit(double share) {completed.fetch_add(share,std::memory_order_relaxed);}
    OrbitStats stats() {
        return {files,folders,skipped,links,duplicates,allocated,batches,fallback,excluded,completed.load(std::memory_order_relaxed)};
    }
    void append(Worker &w, int fd, const char *name, const Record *rec) {
        if (!strcmp(name,".") || !strcmp(name,"..")) return;
        uint32_t type = 0, bits = 0, nlink = 0;
        uint64_t id = 0;
        int64_t size = 0;
        uint8_t note = 0;
        uint32_t modified = 0, accessed = 0, created = 0, nanos = 0;
        if (rec && !rec->error && (rec->attrs.commonattr & common) == common &&
            (rec->type != VREG || (rec->attrs.fileattr & fileAttrs) == fileAttrs)) {
            type = rec->type;
            bits = rec->flags;
            id = rec->id;
            nlink = rec->links;
            size = std::max<int64_t>(0,rec->allocated);
            // Optional attributes must not turn into per-entry stat calls on other filesystems.
            if (rec->attrs.commonattr & ATTR_CMN_CRTIME) created = seconds(rec->created.tv_sec);
            if (rec->attrs.commonattr & ATTR_CMN_MODTIME) {
                modified = seconds(rec->modified.tv_sec);
                nanos = rec->modified.tv_nsec;
            }
            if (rec->attrs.commonattr & ATTR_CMN_ACCTIME) accessed = seconds(rec->accessed.tv_sec);
            if (rec->device != device) note = 2;
        } else {
            ++fallback;
            struct stat st;
            if (fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW)) note = 1;
            else if (st.st_dev != device) note = 2;
            else {
                type = S_ISREG(st.st_mode) ? VREG : S_ISDIR(st.st_mode) ? VDIR :
                       S_ISLNK(st.st_mode) ? VLNK : VNON;
                bits = st.st_flags;
                id = st.st_ino;
                nlink = st.st_nlink;
                size = std::max<int64_t>(0,st.st_blocks)*512;
                created = seconds(st.st_birthtimespec.tv_sec);
                modified = seconds(st.st_mtimespec.tv_sec);
                nanos = st.st_mtimespec.tv_nsec;
                accessed = seconds(st.st_atimespec.tv_sec);
            }
        }
        if (!note && type == VLNK) {++links;return;}
        if (!note && type != VREG && type != VDIR) {++skipped;return;}
        if (!note && type == VDIR && (bits & SF_DATALESS)) note = 3;
        size_t len = strlen(name)+1;
        auto stored = w.names.take(len);
        memcpy(stored,name,len);
        OrbitEntry e{stored,nullptr,0,0,note,uint8_t((bits & SF_DATALESS) != 0),0,modified,accessed,created,id,nanos,device};
        if (note) ++skipped;
        else if (type == VDIR) {
            e.folder = 1;
            w.dirs.push_back({w.items.size(),id});
        } else {
            ++files;
            if (nlink > 1) {
                std::lock_guard<std::mutex> lock(inodeLock);
                if (!seen.insert(id).second) {++duplicates;e.note = 4;size = 0;}
            }
            allocated += size;
            e.size = size;
        }
        w.items.push_back(e);
    }
    // A failed first bulk read restarts on a fresh descriptor. Never mix
    // readdir and getattrlistbulk on one open file description.
    bool enumerate(Worker &w,int fd) {
        attrlist attrs{};
        attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
        attrs.commonattr = common | timeAttrs | ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR;
        attrs.fileattr = fileAttrs;
        bool first = true;
        while (!stop && !legacy) {
            int n = getattrlistbulk(fd,&attrs,w.buffer,sizeof w.buffer,FSOPT_PACK_INVAL_ATTRS);
            if (n == 0) return true;
            if (n < 0) {
                if (errno == EINTR) continue;
                if (!first) return false;
                break;
            }
            first = false;
            ++batches;
            size_t pos = 0;
            for (int i=0;i<n;++i) {
                // Directory records omit the file-only suffix even with PACK_INVAL.
                constexpr size_t prefix = offsetof(Record,links);
                if (sizeof(w.buffer)-pos < prefix) return false;
                Record r{};
                memcpy(&r,w.buffer+pos,prefix);
                int64_t start = int64_t(offsetof(Record,name))+r.name.attr_dataoffset;
                size_t fixed = r.type == VREG && !r.error ? sizeof r : prefix;
                if (r.length < fixed || r.length > sizeof(w.buffer)-pos ||
                    start < int64_t(fixed) || !r.name.attr_length ||
                    start+r.name.attr_length > r.length) return false;
                if (fixed > prefix) memcpy(&r,w.buffer+pos,fixed);
                auto name = w.buffer+pos+start;
                if (name[r.name.attr_length-1] || strchr(name,'/')) return false;
                append(w,fd,name,&r);
                pos += r.length;
            }
        }
        if (stop) return false;
        int copy = openat(fd,".",flags);
        if (copy < 0) return false;
        DIR *dir = fdopendir(copy);
        if (!dir) {close(copy);return false;}
        bool ok = true;
        while (!stop) {
            errno = 0;
            auto e = readdir(dir);
            if (!e) {ok = !errno;break;}
            append(w,fd,e->d_name,nullptr);
        }
        closedir(dir);
        return ok;
    }
    void visit(Worker &w, Job job) {
        int fd = job.fd;
        auto &node = *job.node;
        ++folders;
        w.items.clear();
        w.dirs.clear();
        if (!enumerate(w,fd)) {++skipped;node.note = 5;}
        if (!w.items.empty()) {
            // Store the subtree statistic once per nonempty directory, not per file.
            auto bytes = sizeof(OrbitEntry)*w.items.size();
            auto items = reinterpret_cast<OrbitEntry*>(w.nodes.take(bytes));
            memcpy(items,w.items.data(),bytes);
            node.directory = new (w.nodes.take(sizeof(OrbitDirectory)))
                OrbitDirectory{items,uint32_t(w.items.size()),0,0,0};
        }
        // A saturated queue falls back to local depth-first traversal.
        // Preserve pending indices across recursive reuse of the read buffer.
        auto pending = std::move(w.dirs);
        // Partition the parent share across its discovered subtrees. Credit
        // leaf or skipped branches exactly once, never on enqueue.
        const double share = pending.empty() ? 0 : job.share / pending.size();
        if (pending.empty() && !stop) credit(job.share);
        for (auto d:pending) {
            if (stop) break;
            auto &e = node.directory->items[d.index];
            auto area = job.area == Area::other ? Area::other : descend(job.area,e.name);
            if (area == Area::exclude) {
                credit(share);
                ++excluded;
                ++skipped;
                e.folder = 0;
                e.note = 6;
                continue;
            }
            int sub = openat(fd,e.name,flags);
            struct stat check;
            if (sub < 0 || fstat(sub,&check) || check.st_dev != device || check.st_ino != d.inode) {
                e.folder = 0;
                e.note = sub < 0 ? 1 : 2;
                ++skipped;
                credit(share);
                if (sub >= 0) close(sub);
                continue;
            }
            std::unique_lock<std::mutex> lock(queueLock);
            if (jobs.size() < 64) {
                jobs.push_back({sub,&e,area,share});
                lock.unlock();
                wake.notify_one();
            } else {
                lock.unlock();
                visit(w,{sub,&e,area,share});
            }
        }
        if (pending.capacity() > w.dirs.capacity()) w.dirs = std::move(pending);
        close(fd);
    }
    void run(Worker &w) {
        std::unique_lock<std::mutex> lock(queueLock);
        while (true) {
            wake.wait(lock,[&]{return finished || !jobs.empty();});
            if (finished) return;
            auto job = jobs.front();
            jobs.pop_front();
            ++active;
            lock.unlock();
            if (stop) close(job.fd);
            else visit(w,job);
            lock.lock();
            if (--active == 0 && jobs.empty()) {finished = true;wake.notify_all();}
        }
    }
    uint32_t sum(OrbitEntry &node) {
        auto dir = node.directory;
        if (!dir) return 0;
        for (uint32_t i=0;i<dir->count;++i) {
            auto &child = dir->items[i];
            // A duplicate hard link still has a valid modification date.
            auto modified = child.folder ? sum(child) : child.modified;
            if ((child.note && child.note != 4) || child.incomplete || (!child.folder && !modified))
                node.incomplete = 1;
            if (child.folder || !child.note || child.note == 4)
                dir->latestFile = std::max(dir->latestFile,modified);
            // Count allocated bytes once. Never classify a whole tree by its newest file.
            if (child.directory) {
                dir->oldBytes += child.directory->oldBytes;
                dir->undatedBytes += child.directory->undatedBytes;
            } else if (!modified) dir->undatedBytes += child.size;
            else if (modified < cutoff) dir->oldBytes += child.size;
            node.size += child.size;
        }
        if (dir->count > 1)
            std::sort(dir->items,dir->items+dir->count,[](auto &a,auto &b){
                return a.size > b.size;
            });
        return dir->latestFile;
    }
};
}

extern "C" void *orbit_scan(int fd,int workers,int legacy,uint32_t cutoff,const char *limitedRoot,OrbitReport report,void *context,
                            OrbitEntry *root,OrbitStats *stats,int *error) {
    struct stat info;
    if (fstat(fd,&info)) {*error = errno;close(fd);return nullptr;}
    auto engine = std::make_unique<Engine>();
    engine->device = info.st_dev;
    engine->legacy = legacy;
    engine->cutoff = cutoff;
    engine->workers.reset(new Worker[workers]);
    root->folder = 1;
    root->fileID = info.st_ino;
    root->device = info.st_dev;
    engine->jobs.push_back({fd,root,initialArea(limitedRoot),1.0});
    std::vector<std::thread> pool;
    for (int i=0;i<workers;++i)
        pool.emplace_back([&,i]{engine->run(engine->workers[i]);});
    std::unique_lock<std::mutex> lock(engine->queueLock);
    while (!engine->finished) {
        lock.unlock();
        if (report(context,engine->stats())) engine->stop = true;
        lock.lock();
        engine->wake.wait_for(lock,std::chrono::milliseconds(100),[&]{return engine->finished;});
    }
    lock.unlock();
    for (auto &t:pool) t.join();
    if (engine->stop) {*error = ECANCELED;return nullptr;}
    engine->sum(*root);
    *stats = engine->stats();
    return engine.release();
}
extern "C" void orbit_release(void *owner) { delete static_cast<Engine*>(owner); }

#include "Recent.hpp"
