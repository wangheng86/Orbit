import Foundation
import Darwin

extension OrbitStats {
    var summary:String {
        "\(files) 个文件   ·   \(folders) 个目录   ·   跳过 \(skipped)   ·   链接 \(links)   ·   去重 \(duplicates)"
    }
}
struct Snapshot {
    let root:Node
    let stats:OrbitStats
}

final class Storage {
    let handle:UnsafeMutableRawPointer
    let cutoff:UInt32
    // Projections borrow names from the original scan, never from the journal.
    let original:Storage?
    let countsEvents:Bool
    let smallGroups:Bool
    init(_ handle:UnsafeMutableRawPointer,cutoff:UInt32,original:Storage? = nil,countsEvents:Bool = false,smallGroups:Bool = false) {
        self.handle = handle
        self.cutoff = cutoff
        self.original = original
        self.countsEvents = countsEvents
        self.smallGroups = smallGroups
    }
    deinit {orbit_release(handle)}
}

final class Scanner {
    private let cancelled:()->Bool
    private let report:(OrbitStats)->Void
    let parallelism:Int
    private let legacy:Bool
    init(workers:Int = ProcessInfo.processInfo.activeProcessorCount/2, legacy:Bool = false,
         cancelled:@escaping ()->Bool = {false}, report:@escaping (OrbitStats)->Void = {_ in}) {
        self.cancelled = cancelled
        self.report = report
        parallelism = max(1,min(8,workers))
        self.legacy = legacy
    }
    func scan(_ url:URL, limited:Bool = false) throws -> Snapshot {
        if cancelled() {throw CancellationError()}
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        let fd = url.withUnsafeFileSystemRepresentation { open($0!, flags) }
        guard fd >= 0 else {throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))}
        var entry = OrbitEntry(), stats = OrbitStats(), error:Int32 = 0
        let anniversary = Calendar(identifier:.gregorian).date(byAdding:.year,value:-1,to:Date())!
        let cutoff = UInt32(clamping:Int(anniversary.timeIntervalSince1970))
        let result = orbit_scan(fd,Int32(parallelism),legacy ? 1 : 0,cutoff,limited ? url.standardizedFileURL.path : nil,{context,stats in
            let scanner = Unmanaged<Scanner>.fromOpaque(context!).takeUnretainedValue()
            scanner.report(stats)
            return scanner.cancelled() ? 1 : 0
        },Unmanaged.passUnretained(self).toOpaque(),&entry,&stats,&error)
        guard let result else {
            if error == ECANCELED {throw CancellationError()}
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(error))
        }
        let owner = Storage(result,cutoff:cutoff)
        report(stats)
        if cancelled() {throw CancellationError()}
        let name = url.path == "/System/Volumes/Data" ? "启动磁盘 · 数据卷" : url.lastPathComponent
        return Snapshot(root:Node(entry,owner,name),stats:stats)
    }
}

extension OrbitStats {
    // Each hard link already counts as a file entry. Do not add duplicates twice.
    var visited:Int64 {files + folders + links + skipped}
}

enum ScanEstimate {
    static func volumeEntries(_ url:URL)->Int64? {
        var info = statfs()
        guard url.withUnsafeFileSystemRepresentation({statfs($0!,&info)}) == 0 else {return nil}
        let mount = withUnsafeBytes(of:&info.f_mntonname) {
            String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self)
        }
        guard mount == url.path, info.f_files > info.f_ffree else {return nil}
        return Int64(exactly:info.f_files-info.f_ffree)
    }
    static func fraction(_ count:Int64,_ total:Int64?)->Double? {
        guard let total,total > 0 else {return nil}
        return min(0.99,max(0,Double(count)/Double(total)))
    }
}
