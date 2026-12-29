import Foundation
import CoreServices

// Use an existing stable folder. Read each direct child's times before the scanner can enter it.
@main struct ActivityChecks {
    static func main() throws {
        let folder = URL(fileURLWithPath:"Design",isDirectory:true)
        let sample = folder.appendingPathComponent("IconStudies/Orbit-palette-C.png")
        for legacy in [false,true] {
            var before:[String:stat] = [:]
            for child in try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
                var st = stat()
                precondition(lstat(child.path,&st) == 0)
                before[child.lastPathComponent] = st
            }
            let snapshot = try Scanner(workers:2,legacy:legacy).scan(folder)
            var tested = 0
            for node in snapshot.root.children where node.note == nil {
                let st = before[node.name]!
                precondition(node.created?.timeIntervalSince1970 == Double(st.st_birthtimespec.tv_sec))
                precondition(node.entry.fileID == st.st_ino)
                precondition(node.accessed?.timeIntervalSince1970 == Double(st.st_atimespec.tv_sec))
                precondition(node.modified?.timeIntervalSince1970 == Double(st.st_mtimespec.tv_sec))
                tested += 1
            }
            precondition(tested > 0)
            func verifyTree(_ node:Node)->Date? {
                if !node.folder {return node.modified}
                let expected = node.children.compactMap(verifyTree).max()
                precondition(node.latestFile == expected)
                var total = AgeBytes()
                for child in node.children {total.add(child.age)}
                precondition(node.age == total && total.old + total.unknown <= node.size)
                if node.children.count>1 {
                    let tail = node.group(start:1,total:node.size-node.children[0].size)
                    total.add(node.children[0].age,factor:-1)
                    precondition(tail.age == total)
                }
                return expected
            }
            precondition(verifyTree(snapshot.root) != nil)
            if !legacy {precondition(snapshot.stats.batches > 0 && snapshot.stats.fallback == 0)}
            print(legacy ? "逐项" : "批量",tested,"项与扫描前 stat 时间一致")
        }
        let now = Date()
        func shifted(_ component:Calendar.Component,_ n:Int)->Date {
            Calendar.current.date(byAdding:component,value:n,to:now)!
        }
        precondition(ActivityDate.age(nil) == "—")
        precondition(ActivityDate.age(now,now:now) == "今天")
        precondition(ActivityDate.age(shifted(.day,-1),now:now) == "昨天")
        precondition(ActivityDate.age(shifted(.day,-12),now:now) == "12天前")
        precondition(ActivityDate.age(shifted(.month,-3),now:now) == "3个月前")
        precondition(ActivityDate.age(shifted(.year,-2),now:now) == "2年前")
        precondition(ActivityDate.age(shifted(.day,2),now:now) == "未来")
        let skipped = Node("跳过",0,note:"主动跳过")
        precondition(!skipped.canQueryUsage && skipped.accessed == nil && skipped.modified == nil)
        let lookup = UsageLookup()
        for url in [sample,URL(fileURLWithPath:"Orbit.app",isDirectory:true)] {
            let reference = MDItemCreateWithURL(nil,url as CFURL).flatMap {
                MDItemCopyAttribute($0,kMDItemLastUsedDate) as? Date
            }
            var calls = 0
            func verify(_ date:Date?) {
                precondition(Thread.isMainThread && date == reference)
                calls += 1
            }
            let cancelled = lookup.request(url) {_ in fatalError("已取消请求仍更新单元格")}
            cancelled?.cancel()
            let task = lookup.request(url,completion:verify)
            precondition(task != nil)
            let deadline = Date().addingTimeInterval(5)
            while calls == 0 && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
            precondition(calls == 1)
            let cached = lookup.request(url,completion:verify)
            precondition(cached == nil && calls == 2)
            print(url.lastPathComponent,ActivityDate.exact(reference),"Spotlight 查询、取消与缓存通过")
        }
    }
}
