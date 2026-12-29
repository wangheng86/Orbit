import Foundation
import Darwin

// A request is a path in the immutable full scan. User-visible titles, filtered
// projections and external drag payloads are never used as deletion requests.
struct CleanupTarget {
    enum Rejection:String,LocalizedError {
        case protected = "受保护的路径或非原始扫描项目"
        case changed = "项目已移动、被替换或内容已变更，请重新扫描"
        case incomplete = "包含未扫描、不可读、云端或链接项目，请在 Finder 中检查"
        var errorDescription:String? {rawValue}
    }
    private let owner:Storage
    private let base:URL
    private let route:[OrbitEntry]
    let url:URL

    static func protected(_ url:URL)->Bool {
        var parts = url.standardizedFileURL.pathComponents.dropFirst().map{$0.lowercased()}
        if parts.starts(with:["system","volumes","data"]) {parts.removeFirst(3)}
        guard let top = parts.first,parts.count > 1 else {return true}
        if ["system","bin","sbin","usr","etc","dev","cores","library",".vol",".spotlight-v100",".fseventsd"].contains(top) {return true}
        if top == "private" && !parts.starts(with:["private","var","folders"]) && !parts.starts(with:["private","tmp"]) {return true}
        if parts.contains(".trash") || parts.contains(".trashes") {return true}
        if top == "volumes" && parts.count <= 2 {return true}
        if top == "users" && (parts.count <= 2 || (parts.count == 3 && parts[2] == "library")) {return true}
        let path = "/"+parts.joined(separator:"/")
        let home = FileManager.default.homeDirectoryForCurrentUser.path.lowercased()
        let app = Bundle.main.bundleURL.path.lowercased()
        return home == path || home.hasPrefix(path+"/") || app == path || app.hasPrefix(path+"/") || path.hasPrefix(app+"/")
    }

    init(_ node:Node,root:Node,source:URL) throws {
        guard source.isFileURL,let storage = root.storage,storage.original == nil,
              node.storage === storage,node !== root,node.groupStart == nil,
              node.path.first === root,root.parent == nil else {throw Rejection.protected}
        owner = storage
        // Foundation can abbreviate /private/var to /var. The descriptor open
        // below forbids symlinks, including that system alias.
        guard let resolved = realpath(source.path,nil) else {throw Rejection.changed}
        defer {free(resolved)}
        base = URL(fileURLWithPath:String(cString:resolved),isDirectory:true)
        route = node.path.map(\.entry)
        var target = base
        for entry in route.dropFirst() {
            guard let raw = entry.name,let name = String(validatingCString:raw),
                  !name.isEmpty,!name.contains("/"),name != ".",name != ".." else {throw Rejection.protected}
            target.appendPathComponent(name,isDirectory:entry.folder != 0)
        }
        guard !Self.protected(target) else {throw Rejection.protected}
        url = target
    }

    private func systemError()->NSError {NSError(domain:NSPOSIXErrorDomain,code:Int(errno))}
    private func verify(_ st:stat,_ entry:OrbitEntry,checkTime:Bool) throws {
        let type = st.st_mode & S_IFMT
        guard entry.fileID != 0,st.st_dev == entry.device,st.st_ino == entry.fileID,
              type == (entry.folder != 0 ? S_IFDIR : S_IFREG) else {throw Rejection.changed}
        if checkTime {
            guard entry.modified != 0,st.st_mtimespec.tv_sec == entry.modified,
                  st.st_mtimespec.tv_nsec == entry.modifiedNanos,
                  entry.created == 0 || st.st_birthtimespec.tv_sec == entry.created else {throw Rejection.changed}
        }
    }
    private func checkName(_ parent:Int32,_ item:OrbitEntry,time:Bool = true) throws {
        var info = stat()
        guard fstatat(parent,item.name,&info,AT_SYMLINK_NOFOLLOW) == 0 else {throw systemError()}
        try verify(info,item,checkTime:time)
    }
    private func directory(_ fd:Int32,_ item:OrbitEntry) throws ->Int32 {
        guard fd >= 0 else {throw systemError()}
        do {
            var info = stat()
            guard fstat(fd,&info) == 0 else {throw systemError()}
            try verify(info,item,checkTime:false)
            return fd
        } catch {close(fd);throw error}
    }
    private let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK

    // First pass checks every child and the exact directory count (the scanner
    // omits links and special files). The second pass never removes unlisted names.
    private func walk(_ entry:OrbitEntry,parent:Int32,erase:Bool) throws {
        guard entry.note == 0 || entry.note == 4,entry.incomplete == 0,entry.dataless == 0 else {throw Rejection.incomplete}
        try checkName(parent,entry)
        if entry.folder != 0 {
            let contents = entry.directory?.pointee ?? OrbitDirectory()
            let fd = try directory(openat(parent,entry.name,flags),entry)
            guard let stream = fdopendir(fd) else {let error = systemError();close(fd);throw error}
            defer {closedir(stream)}
            var count = 0
            errno = 0
            while let row = readdir(stream) {
                let name = withUnsafePointer(to:&row.pointee.d_name) {
                    $0.withMemoryRebound(to:CChar.self,capacity:1) {String(cString:$0)}
                }
                if name != "." && name != ".." {count += 1}
                errno = 0
            }
            guard errno == 0 else {throw systemError()}
            guard count == contents.count else {throw Rejection.incomplete}
            for child in UnsafeBufferPointer(start:contents.items,count:count) {
                try walk(child,parent:fd,erase:erase)
            }
            try checkName(parent,entry,time:!erase)
        }
        if erase {
            guard unlinkat(parent,entry.name,entry.folder == 0 ? 0 : AT_REMOVEDIR) == 0 else {throw systemError()}
        }
    }

    // Read-only route check before adopting a suggestion. Execution still walks every child.
    func verifyIdentity() throws {
        defer {withExtendedLifetime(owner) {}}
        var fd = try directory(open(base.path,(flags & ~O_NOFOLLOW) | O_NOFOLLOW_ANY),route[0])
        defer {close(fd)}
        for dir in route.dropFirst().dropLast() {
            let next = try directory(openat(fd,dir.name,flags),dir)
            close(fd)
            fd = next
        }
        try walk(route.last!,parent:fd,erase:false)
    }

    @discardableResult func apply(permanent:Bool) throws ->URL? {
        guard !CommandLine.arguments.contains("--check"),!CommandLine.arguments.contains("--alpha-check") else {throw Rejection.protected}
        defer {withExtendedLifetime(owner) {}}
        var fd = try directory(open(base.path,(flags & ~O_NOFOLLOW) | O_NOFOLLOW_ANY),route[0])
        defer {close(fd)}
        for dir in route.dropFirst().dropLast() {
            let next = try directory(openat(fd,dir.name,flags),dir)
            close(fd)
            fd = next
        }
        let item = route.last!
        try walk(item,parent:fd,erase:false)
        var current = stat()
        guard lstat(url.path,&current) == 0 else {throw systemError()}
        try verify(current,item,checkTime:true)
        if permanent {
            try walk(item,parent:fd,erase:true)
            return nil
        }
        // Trash is deliberately a separate operation with no permanent fallback.
        var destination:NSURL?
        try FileManager.default.trashItem(at:url,resultingItemURL:&destination)
        return destination as URL?
    }
}
