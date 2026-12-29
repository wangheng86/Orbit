// Included in Bulk.cpp to reuse the scan arena, postorder totals and sort order.
// The event stream is consumed on a serial queue. No event paths are persisted.
#include <CoreServices/CoreServices.h>
#include <unordered_map>
namespace {
struct WindowFacts {
    uint32_t direct[3]{};
    uint8_t created = 0, changed = 0;
};
struct RecentIndex {
    OrbitEntry root;
    std::string prefix;
    OrbitWindowBounds bounds;
    std::unordered_map<const OrbitEntry*,WindowFacts> facts;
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
            if (!child || !child->folder || child->note) return nullptr;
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
        if (!(flags & (created|modified|removed|renamed)) || !id || id>bounds.end) return;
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
        if (id<=bounds.month) return;
        // Count a multi-flag record only once. Removed children contribute
        // activity in their surviving directory but never current bytes.
        ++facts[dir].direct[bucket];
        if (!item || item->folder || !item->size || item->dataless ||
            (fileID && item->fileID != fileID) || !(flags & (created|modified))) return;
        if ((flags & removed) && !(flags & created)) return;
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
    Pool pool;
    uint32_t visits = 0;
    bool stopped = false;

    bool build(const OrbitEntry &source,OrbitEntry &dst) {
        if (!(++visits % 4096) && cancel && cancel(context)) {
            stopped = true;
            return false;
        }
        if (source.note && source.note != 5) return false;
        dst = source;
        if (!source.folder) {
            if (mode == 3 || !source.size || source.dataless || source.size<minimum) return false;
            if (mode == 1 && source.created>=since && source.created<=index.bounds.now && source.created) return true;
            // Mode 4 is the explicitly labelled metadata preview during replay.
            if (mode == 4) return source.modified && source.modified>=since && source.modified<=index.bounds.now;
            auto it = index.facts.find(&source);
            if (it == index.facts.end()) return false;
            int mask = (1 << (bucket+1))-1;
            return (mode == 1 ? it->second.created : it->second.changed) & mask;
        }
        dst.directory = nullptr;
        dst.size = 0;
        dst.note = 0;
        std::vector<OrbitEntry> children;
        if (mode == 3) {
            auto it = index.facts.find(&source);
            if (it != index.facts.end()) {
                OrbitEntry local{};
                local.name = "本级事件";
                for (int j=0;j<=bucket;++j) local.size += it->second.direct[j];
                if (local.size) children.push_back(local);
            }
        }
        if (auto dir = source.directory) {
            for (uint32_t i=0;i<dir->count;++i) {
                OrbitEntry child{};
                if (build(dir->items[i],child)) children.push_back(child);
                if (stopped) return false;
            }
        }
        if (children.empty()) return false;
        const auto bytes = children.size()*sizeof(OrbitEntry);
        auto items = reinterpret_cast<OrbitEntry*>(pool.take(bytes));
        memcpy(items,children.data(),bytes);
        dst.directory = new (pool.take(sizeof(OrbitDirectory)))
            OrbitDirectory{items,uint32_t(children.size()),0,0,0};
        return true;
    }
};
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
    Projection p{history,mode,days==1 ? 0 : days==7 ? 1 : 2,minimum,since,cancel,context,{}};
    p.build(history.root,*root);
    if (p.stopped || (cancel && cancel(context))) return nullptr;
    auto owner = std::make_unique<Engine>();
    owner->cutoff = cutoff;
    owner->workers.reset(new Worker[1]);
    owner->workers[0].nodes = std::move(p.pool);
    owner->sum(*root);
    return owner.release();
}
