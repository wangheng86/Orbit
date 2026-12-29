import Foundation
import CoreServices
import Darwin

enum RecentMode:Int32,CaseIterable {
    case all, added, changed, busy, small
    var title:String {
        switch self {
        case .all:return "全部占用"
        case .added:return "新增文件"
        case .changed:return "变动大文件"
        case .busy:return "活跃目录"
        case .small:return "小文件很多"
        }
    }
    var hint:String {
        switch self {
        case .all:return "返回原始扫描结果"
        case .added:return "按创建时间筛选，统计现存文件占用。可选用系统创建事件补充。"
        case .changed:return "按创建或修改时间筛选，按当前占用排序。可选用系统事件补充。"
        case .busy:return "按创建、移除、重命名和内容修改事件排行。筛选大小时仅统计能匹配的现存文件，不限大小时也计入已移除项。"
        case .small:return "只用本次扫描识别小文件集中的目录，按占用排序，每个文件只归入一个组。"
        }
    }
}
extension RecentMode {
    var fileView:Bool {self == .added || self == .changed}
    var defaultDays:Int {self == .changed ? 30 : 7}
    var defaultMinimum:Int64 {self == .changed ? 100_000_000 : 1_000_000}
}
struct RecentFilter:Equatable {
    var mode:RecentMode
    var days:Int
    var minimum:Int64
    var groupCount:Int
    var verify:Bool
    var needsLog:Bool {mode == .busy || (mode.fileView && verify)}
    init(mode:RecentMode,days:Int? = nil,minimum:Int64? = nil,groupCount:Int = 1000,verify:Bool = false) {
        self.mode = mode
        self.days = days ?? mode.defaultDays
        self.minimum = minimum ?? mode.defaultMinimum
        self.groupCount = groupCount
        self.verify = verify
    }
}

struct RecentResult {
    let root:Node
    let notice:String?
}

// One bounded replay at a time. Never write a database, enumerate event paths
// on disk, follow a symlink, or keep a stream open after HistoryDone.
private final class Replay {
    let index:UnsafeMutableRawPointer
    let completed = DispatchSemaphore(value:0)
    var finished = false, partial = false
    var records:Int64 = 0
    let update:(Int64)->Void
    private var lastUpdate = ProcessInfo.processInfo.systemUptime
    init(_ index:UnsafeMutableRawPointer,update:@escaping (Int64)->Void) {
        self.index = index
        self.update = update
    }
    func accept(_ n:Int,_ paths:UnsafeMutableRawPointer,_ flags:UnsafePointer<UInt32>,_ ids:UnsafePointer<UInt64>) {
        if finished {return}
        let status = orbit_batch(index,paths,flags,ids,n)
        records += Int64(n)
        if status & 2 != 0 {partial = true}
        let tick = ProcessInfo.processInfo.systemUptime
        if tick-lastUpdate>0.35 {lastUpdate = tick;update(records)}
        if status & 1 != 0 {finished = true;completed.signal()}
    }
    func read(device:dev_t,path:String,start:UInt64,task:Operation)->Bool {
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes |
                           kFSEventStreamCreateFlagUseExtendedData)
        var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),
                                           retain:nil,release:nil,copyDescription:nil)
        guard let stream = FSEventStreamCreateRelativeToDevice(nil,{_,raw,n,paths,flags,ids in
            guard let raw else {return}
            Unmanaged<Replay>.fromOpaque(raw).takeUnretainedValue().accept(n,paths,flags,ids)
        },&context,device,[path] as CFArray,start,0.15,flags) else {return false}
        let queue = DispatchQueue(label:"Orbit.History.events",qos:.utility)
        FSEventStreamSetDispatchQueue(stream,queue)
        let running = FSEventStreamStart(stream)
        if running {
            // A busy volume can have millions of records. Bound a stalled
            // stream, not the duration of a healthy replay.
            while !task.isCancelled {
                if completed.wait(timeout:.now()+0.10) == .success {break}
                if queue.sync(execute:{ProcessInfo.processInfo.systemUptime-lastUpdate>60}) {break}
            }
            FSEventStreamStop(stream)
        }
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        queue.sync {}
        return running && finished
    }
}

// The original scan fixes both the endpoint and the file identities. Presets
// reuse one pass through the journal for every shorter interval.
final class RecentJournal {
    private let original:Storage
    private let entry:OrbitEntry
    private let title:String
    private let url:URL
    let asOf:Date
    private let end:UInt64
    private var cache:Index?
    private final class Index {
        let handle:UnsafeMutableRawPointer
        let days:Int
        let floor:Int64
        var allDirectories = false
        var coverage = 0
        var partial = false
        init(_ root:OrbitEntry,_ prefix:String,_ bounds:OrbitWindowBounds,_ days:Int,floor:Int64 = 0) {
            self.days = days
            self.floor = floor
            handle = orbit_index(root,prefix,bounds)
        }
        deinit {orbit_index_release(handle)}
    }
    init?(root:Node,url:URL,asOf:Date = Date(),end:UInt64 = FSEventsGetCurrentEventId()) {
        guard let storage = root.storage,storage.original == nil else {return nil}
        original = storage
        entry = root.entry
        title = root.name
        self.url = url
        self.asOf = asOf
        self.end = end
    }
    private func volume()->(dev_t,String)? {
        var st = stat(),fs = statfs()
        let path = url.standardizedFileURL.path
        guard lstat(path,&st) == 0,st.st_ino == entry.fileID,statfs(path,&fs) == 0,
              let _ = FSEventsCopyUUIDForDevice(st.st_dev) else {return nil}
        let mount = withUnsafeBytes(of:&fs.f_mntonname) {
            String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)
        }
        let relative:String
        if path == mount {relative = ""}
        else if path.hasPrefix(mount+"/") {relative = String(path.dropFirst(mount.count+1))}
        else if mount == "/" || mount == "/System/Volumes/Data" {relative = String(path.dropFirst())}
        else {return nil}
        return (st.st_dev,relative)
    }
    private func dates()->OrbitWindowBounds {
        let now = asOf.timeIntervalSince1970
        func cutoff(_ days:Int)->UInt32 {
            UInt32(Calendar.current.date(byAdding:.day,value:-days,to:asOf)?.timeIntervalSince1970 ?? now-Double(days)*86400)
        }
        return OrbitWindowBounds(day:0,week:0,month:0,end:end,one:cutoff(1),seven:cutoff(7),thirty:cutoff(30),now:UInt32(now))
    }
    // Only the serial history queue touches the cache. A metadata query can
    // run independently while the user visits another view during a replay.
    private func load(_ filter:RecentFilter,task:Operation,preview:((Node)->Void)?,
                      update:@escaping(Int64)->Void)->Index? {
        let days = filter.days
        let floor:Int64 = filter.mode == .busy ? 1_000_000 : min(filter.minimum,1_000_000)
        if let cache,cache.days>=days,cache.floor<=floor,
           filter.mode != .busy || filter.minimum>=cache.floor || cache.allDirectories {return cache}
        let volume = volume()
        let now = asOf.timeIntervalSince1970
        func cutoff(_ days:Int)->Double {
            Calendar.current.date(byAdding:.day,value:-days,to:asOf)?.timeIntervalSince1970 ?? now-Double(days)*86400
        }
        func boundary(_ days:Int)->UInt64 {
            guard let (device,_) = volume else {return 0}
            // FSEvents.h specifies Unix seconds for this API despite its CFAbsoluteTime typedef.
            return FSEventsGetLastEventIdForDeviceBeforeTime(device,cutoff(days))
        }
        let one = boundary(1),seven = boundary(7),thirty = boundary(30)
        var bounds = dates()
        bounds.day = one
        bounds.week = seven
        bounds.month = thirty
        let index = Index(entry,volume?.1 ?? "",bounds,days,floor:floor)
        guard let (device,path) = volume else {return index}
        var available = days
        var start = days==30 ? thirty : days==7 ? seven : one
        while start == 0 && available > 1 && !task.isCancelled {
            available -= 1
            start = boundary(available)
        }
        guard start>0,start<=end,!task.isCancelled else {return index}
        index.allDirectories = filter.mode == .busy || floor == 0
        orbit_select_candidates(index.handle,floor,index.allDirectories ? 1 : 0)
        var nextFrame = 0.0
        let replay = Replay(index.handle) { [self] count in
            update(count)
            // Called on the event stream's serial queue between batches. The
            // published tree owns its own arena and never borrows mutable facts.
            guard let preview,filter.mode == .busy,!task.isCancelled else {return}
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= nextFrame else {return}
            nextFrame = now+1
            if let part = project(filter,index:index,task:task),part.size>0 {
                preview(part)
                nextFrame = now+3
            }
        }
        guard replay.read(device:device,path:path,start:start,task:task) else {
            if task.isCancelled {return nil}
            // Never present an interrupted prefix as a complete query.
            return Index(entry,path,bounds,days)
        }
        index.coverage = available
        index.partial = replay.partial
        if task.isCancelled {return nil}
        cache = index
        return index
    }
    private func project(_ filter:RecentFilter,index:Index,task:Operation)->Node? {
        guard !task.isCancelled else {return nil}
        var projected = OrbitEntry()
        let minimum = filter.mode == .small ? Int64(filter.groupCount) : filter.minimum
        guard let handle = orbit_project(index.handle,filter.mode.rawValue,Int32(filter.days),minimum,
            original.cutoff,{ptr in
                Unmanaged<Operation>.fromOpaque(ptr!).takeUnretainedValue().isCancelled ? 1 : 0
            },Unmanaged.passUnretained(task).toOpaque(),&projected) else {return nil}
        let storage = Storage(handle,cutoff:original.cutoff,original:original,countsEvents:filter.mode == .busy,smallGroups:filter.mode == .small)
        return Node(projected,storage,title)
    }
    func query(_ filter:RecentFilter,task:Operation,preview:((Node)->Void)? = nil,
               update:@escaping(Int64)->Void = {_ in})->RecentResult? {
        guard !task.isCancelled,filter.mode != .all else {return nil}
        if !filter.needsLog {
            let metadata = Index(entry,"",dates(),filter.days)
            guard let result = project(filter,index:metadata,task:task) else {return nil}
            return RecentResult(root:result,notice:nil)
        }
        guard let index = load(filter,task:task,preview:preview,update:update),
              let result = project(filter,index:index,task:task) else {return nil}
        let notice:String?
        if index.coverage == 0 {
            notice = filter.mode == .busy ? "事件历史不可用" : "仅按扫描时间戳"
        } else if index.partial {notice = "事件可能缺失"}
        else if index.coverage < filter.days {notice = "事件仅覆盖近 \(index.coverage) 天"}
        else {notice = nil}
        return RecentResult(root:result,notice:notice)
    }
}
