// Included in Bulk.cpp to reuse the scan arena, postorder totals and sort order.
// The event stream is consumed on a serial queue. No event paths are persisted.
#include <CoreServices/CoreServices.h>

namespace {
constexpr int64_t smallLimit = 1'000'000;
constexpr int64_t levels[] = {0,smallLimit,10'000'000,100'000'000,1'000'000'000};
int sizeBand(int64_t size) {
    int i = 0;
    while (i<4 && size>=levels[i+1]) ++i;
    return i;
}
struct DirectoryEvents {uint32_t direct[3][5]{};};
struct WindowFacts {
    uint8_t created = 0, changed = 0;
};
struct RecentIndex {
    OrbitEntry root;
    std::string prefix;
    OrbitWindowBounds bounds;
    std::unordered_map<const OrbitEntry*,WindowFacts> facts;
    std::unordered_map<const OrbitEntry*,DirectoryEvents> directories;
    int64_t floor = 0;
    bool allDirectories = true;
    std::unordered_set<uint64_t> candidates;
    void select(const OrbitEntry &source) {
        auto d = source.directory;
        if (!d) return;
        // Scan order is descending by allocated space. A directory total
        // bounds every file in its subtree.
        for (uint32_t i=0;i<d->count;++i) {
            const auto &e = d->items[i];
            if (e.size < floor) break;
            if (e.note && e.note != 5) continue;
            if (e.folder) select(e);
            else if (!e.dataless && e.fileID) candidates.insert(e.fileID);
        }
    }
    using Lookup = std::vector<const OrbitEntry*>;
    std::unordered_map<const OrbitEntry*,Lookup> indexes;
    std::string lastPath;
    const OrbitEntry *lastDir = nullptr;
    RecentIndex(OrbitEntry top,const char *p,OrbitWindowBounds b):root(top),prefix(p),bounds(b) {
        if (!prefix.empty()) prefix.push_back('/');
    }

    // Build name lookups lazily for large directories only. Never create a
    // Swift node for each of the millions of files on a startup volume.
    const OrbitEntry *find(const OrbitEntry *dir, std::string_view name) {
        auto d = dir->directory;
        if (!d) return nullptr;
        if (d->count < 20) {
            for (uint32_t i=0;i<d->count;++i)
                if (d->items[i].name == name) return d->items+i;
            return nullptr;
        }
        auto &v = indexes[dir];
        if (v.empty()) {
            v.reserve(d->count);
            for (uint32_t i=0;i<d->count;++i) v.push_back(d->items+i);
            std::sort(v.begin(),v.end(),[](auto a,auto b){return strcmp(a->name,b->name)<0;});
        }
        auto it = std::lower_bound(v.begin(),v.end(),name,[](auto a,auto b){return a->name < b;});
        return it != v.end() && (*it)->name == name ? *it : nullptr;
    }
    const OrbitEntry *parent(std::string_view path) {
        if (path.empty()) return &root;
        if (path == lastPath) return lastDir;
        const auto *dir = &root;
        lastPath = path;
        lastDir = nullptr;
        while (!path.empty()) {
            size_t sep = path.find('/');
            auto child = find(dir,path.substr(0,sep));
            if (!child || !child->folder || (child->note && child->note != 5)) return nullptr;
            if (sep == path.npos) return lastDir = child;
            path.remove_prefix(sep+1);
            dir = child;
        }
        return nullptr;
    }
    void record(std::string_view path,uint64_t fileID,uint32_t flags,uint64_t id) {
        constexpr auto created = kFSEventStreamEventFlagItemCreated;
        constexpr auto modified = kFSEventStreamEventFlagItemModified;
        constexpr auto removed = kFSEventStreamEventFlagItemRemoved;
        constexpr auto renamed = kFSEventStreamEventFlagItemRenamed;
        if (!(flags & (created|modified|removed|renamed)) || !id || id<=bounds.month || id>bounds.end) return;
        if (path.starts_with('/')) path.remove_prefix(1);
        if (!path.starts_with(prefix)) return;
        path.remove_prefix(prefix.size());
        auto slash = path.rfind('/');
        auto dir = parent(slash == path.npos ? std::string_view{} : path.substr(0,slash));
        auto name = path.substr(slash == path.npos ? 0 : slash+1);
        if (!dir || name.empty() || name=="." || name=="..") return;
        auto item = find(dir,name);
        if (item && item->note) return;
        int bucket = id>bounds.day ? 0 : id>bounds.week ? 1 : 2;
        // With a size cutoff, count only files we can still match. Unknown
        // sizes (including removed items) only contribute in unrestricted mode.
        const bool known = item && !item->folder && item->size && !item->dataless &&
            (!fileID || item->fileID == fileID) && (!(flags & removed) || (flags & created));
        int64_t size = known ? item->size : 0;
        if (!allDirectories && size < floor) return;
        ++directories[dir].direct[bucket][sizeBand(size)];
        // The unrestricted activity total needs just one counter per
        // directory and period, never a record for every tiny file.
        if (size < floor || !known || !(flags & (created|modified))) return;
        auto &f = facts[item];
        if (flags & created) f.created |= 1u<<bucket;
        f.changed |= 1u<<bucket;
    }
};
struct Projection {
    RecentIndex &index;
    int mode, bucket;
    int64_t minimum;
    uint32_t since;
    OrbitCancelled cancel;
    void *context;
    Engine &owner;
    uint32_t visits = 0;
    bool stopped = false;
    struct Remainder {uint64_t count = 0; int64_t bytes = 0;};
    bool cancelled() {
        if (!(++visits % 4096) && cancel && cancel(context)) stopped = true;
        return stopped;
    }
    bool during(uint32_t time) const {
        return time && time>=since && time<=index.bounds.now;
    }
    bool matches(const OrbitEntry &source) const {
        if (!source.size || source.dataless || source.size<minimum) return false;
        if (during(source.created) || (mode==2 && during(source.modified))) return true;
        auto it = index.facts.find(&source);
        if (it == index.facts.end()) return false;
        int mask = (1 << (bucket+1))-1;
        return (mode == 1 ? it->second.created : it->second.changed) & mask;
    }
    bool build(const OrbitEntry &source,OrbitEntry &dst,Remainder &parent) {
        dst = source;
        dst.directory = nullptr;
        dst.size = 0;
        dst.note = 0;
        if (cancelled() || (source.note && source.note != 5)) return false;
        std::vector<OrbitEntry> children;
        int64_t changedFiles = 0;
        if (mode == OrbitDirectoryEvents) {
            auto it = index.directories.find(&source);
            if (it != index.directories.end()) {
                OrbitEntry local{};
                local.name = "本级事件";
                for (int j=0;j<=bucket;++j)
                    for (int k=sizeBand(minimum);k<5;++k) local.size += it->second.direct[j][k];
                if (local.size) children.push_back(local);
            }
        }
        Remainder loose;
        Engine::SmallCount counts;
        if (auto dir = source.directory) {
            for (uint32_t i=0;i<dir->count;++i) {
                const auto &entry = dir->items[i];
                if (mode!=4 && entry.size<minimum) break;
                if (entry.note && entry.note!=5) continue;
                if (entry.folder) {
                    OrbitEntry child{};
                    if (build(entry,child,loose)) {
                        children.push_back(child);
                        if (mode==4) counts.total += owner.smallCounts.at(child.directory).total;
                    }
                    if (stopped) return false;
                } else {
                    if (cancelled()) return false;
                    if (mode==4) {
                        if (entry.size>0 && entry.size<smallLimit && !entry.dataless && !entry.note) {
                            ++loose.count;
                            loose.bytes += entry.size;
                        }
                    } else if (mode==OrbitDirectoryFiles) {
                        // The scan has already eliminated duplicate hard links.
                        // One file contributes at most once, even if both dates match.
                        if (!entry.note && !entry.dataless && (during(entry.created) || during(entry.modified)))
                            ++changedFiles;
                    } else if (mode!=OrbitDirectoryEvents && matches(entry)) children.push_back(entry);
                }
            }
        }
        if (changedFiles) {
            OrbitEntry local{};
            local.name = "本级变动文件";
            local.size = changedFiles;
            children.push_back(local);
        }
        if (mode==4) {
            // Group at the deepest qualifying directory. Only unclaimed
            // descendants bubble up, so a file contributes to one group.
            if (loose.count && loose.count>=uint64_t(minimum)) {
                OrbitEntry local{};
                local.name = "本组小文件";
                local.size = loose.bytes;
                children.push_back(local);
                counts.local = loose.count;
                counts.total += loose.count;
            } else {
                parent.count += loose.count;
                parent.bytes += loose.bytes;
            }
        }
        if (children.empty()) return false;
        auto &pool = owner.workers[0].nodes;
        const auto bytes = children.size()*sizeof(OrbitEntry);
        auto items = reinterpret_cast<OrbitEntry*>(pool.take(bytes));
        memcpy(items,children.data(),bytes);
        dst.directory = new (pool.take(sizeof(OrbitDirectory)))
            OrbitDirectory{items,uint32_t(children.size()),0,0,0};
        if (mode==4) owner.smallCounts.emplace(dst.directory,counts);
        return true;
    }
};
}
extern "C" uint64_t orbit_small_count(void *owner,const OrbitDirectory *directory,int direct) {
    auto &counts = static_cast<Engine*>(owner)->smallCounts;
    auto it = counts.find(directory);
    if (it == counts.end()) return 0;
    return direct ? it->second.local : it->second.total;
}
extern "C" void orbit_select_candidates(void *index,int64_t floor,int allDirectories) {
    auto &history = *static_cast<RecentIndex*>(index);
    history.floor = floor;
    history.allDirectories = allDirectories;
    if (!allDirectories && floor>0) history.select(history.root);
}
extern "C" int orbit_candidate(void *index,uint64_t fileID) {
    auto &history = *static_cast<RecentIndex*>(index);
    return history.allDirectories || !fileID || !history.floor || history.candidates.contains(fileID);
}
extern "C" void *orbit_index(OrbitEntry root,const char *prefix,OrbitWindowBounds bounds) {
    return new RecentIndex(root,prefix,bounds);
}
extern "C" void orbit_index_release(void *index) {delete static_cast<RecentIndex*>(index);}
extern "C" void orbit_record(void *index,const char *path,uint64_t fileID,uint32_t flags,uint64_t id) {
    static_cast<RecentIndex*>(index)->record(path,fileID,flags,id);
}
extern "C" void *orbit_project(void *index,int mode,int days,int64_t minimum,uint32_t cutoff,
                              OrbitCancelled cancel,void *context,OrbitEntry *root) {
    auto &history = *static_cast<RecentIndex*>(index);
    auto bounds = history.bounds;
    auto since = days==1 ? bounds.one : days==7 ? bounds.seven : bounds.thirty;
    auto owner = std::make_unique<Engine>();
    owner->cutoff = cutoff;
    owner->workers.reset(new Worker[1]);
    Projection p{history,mode,days==1 ? 0 : days==7 ? 1 : 2,minimum,since,cancel,context,*owner};
    Projection::Remainder remainder;
    p.build(history.root,*root,remainder);
    if (p.stopped || (cancel && cancel(context))) return nullptr;
    owner->sum(*root);
    return owner.release();
}
