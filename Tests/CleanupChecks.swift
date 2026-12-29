import Foundation
import Darwin

// No arguments, no user paths, no listing or emptying the Trash. Every mutating
// test is confined to a fresh private fixture or its own returned Trash item.
@main struct CleanupChecks {
    static func main() throws {
        let fm = FileManager.default
        let id = UUID().uuidString
        let resolved = realpath(fm.temporaryDirectory.path,nil)!
        defer {free(resolved)}
        let temp = URL(fileURLWithPath:String(cString:resolved),isDirectory:true)
        let dir = temp.appendingPathComponent("Orbit-test-"+id,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var initial = stat()
        precondition(lstat(dir.path,&initial) == 0 && initial.st_uid == getuid())
        func checkRoot() {
            var info = stat()
            precondition(dir.deletingLastPathComponent().path == temp.path &&
                         lstat(dir.path,&info) == 0 && initial.st_ino == info.st_ino && initial.st_dev == info.st_dev)
        }
        func path(_ name:String)->URL {dir.appendingPathComponent(name)}
        let sample = Data(id.utf8)
        let trash = "Orbit-"+id+".txt"
        for folder in ["folder","folder/empty","linked","changed","parent"] {
            try fm.createDirectory(at:path(folder),withIntermediateDirectories:false)
        }
        for file in [trash,"folder/文件","keep","stale","edit","changed/one","parent/child","erase"] {
            try sample.write(to:path(file),options:.withoutOverwriting)
        }
        try fm.createSymbolicLink(at:path("linked/alias"),withDestinationURL:path("keep"))
        let root = try Scanner().scan(dir).root
        func target(_ relative:String) throws ->CleanupTarget {
            checkRoot()
            var node = root
            for part in relative.split(separator:"/") {node = node.children.first{$0.name == part}!}
            let request = try CleanupTarget(node,root:root,source:dir)
            precondition(request.url.path == path(relative).path)
            return request
        }
        func rejected(_ action:() throws ->Void) {
            do {try action();fatalError("意外接受了不安全的请求")} catch {}
        }
        rejected {_ = try CleanupTarget(root,root:root,source:dir)}
        for path in ["/","/System/Volumes/Data","/System/Volumes/Data/Users/test","/Library","/Users/test/.Trash/a","/Volumes/test"] {
            precondition(CleanupTarget.protected(URL(fileURLWithPath:path)))
        }
        try fm.moveItem(at:path("stale"),to:path("old"))
        try sample.write(to:path("stale"),options:.withoutOverwriting)
        try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:100)],ofItemAtPath:path("edit").path)
        try sample.write(to:path("changed/two"),options:.withoutOverwriting)
        try fm.moveItem(at:path("parent"),to:path("original"))
        try fm.createSymbolicLink(at:path("parent"),withDestinationURL:path("original"))
        for name in ["stale","edit","changed","linked","parent/child"] {
            let request = try target(name)
            rejected {_ = try request.apply(permanent:true)}
        }
        for name in ["stale","edit","changed/one","changed/two","original/child","keep"] {
            let actual = try Data(contentsOf:path(name))
            precondition(actual == sample)
        }
        for name in ["erase","folder"] {
            try target(name).apply(permanent:true)
            precondition(!fm.fileExists(atPath:path(name).path))
        }
        print("临时样本永久删除、空目录、同名替换、变更、链接和保留项检查通过")
        var before = stat()
        precondition(lstat(path(trash).path,&before) == 0)
        guard let moved = try target(trash).apply(permanent:false) else {fatalError("未返回废纸篓位置")}
        precondition(!fm.fileExists(atPath:path(trash).path) && moved.lastPathComponent == trash)
        var after = stat()
        if lstat(moved.path,&after) == 0 && before.st_dev == after.st_dev && before.st_ino == after.st_ino {
            checkRoot()
            try fm.moveItem(at:moved,to:path(trash))
            let restored = try Data(contentsOf:path(trash))
            precondition(restored == sample)
            print("废纸篓真实移入、身份核对与原样取回通过")
        } else {
            print("系统已接收本次样本，未获读取权限或身份不匹配，保留样本",trash)
        }
        checkRoot()
        // No recursive cleanup: unexpected entries must survive and fail the test.
        for name in [trash,"linked/alias","parent","old","keep","stale","edit","changed/one","changed/two","original/child"] {
            if name == trash && !fm.fileExists(atPath:path(name).path) {continue}
            precondition(unlink(path(name).path) == 0)
        }
        for name in ["linked","changed","original"] {precondition(rmdir(path(name).path) == 0)}
        checkRoot()
        precondition(rmdir(dir.path) == 0)
    }
}
