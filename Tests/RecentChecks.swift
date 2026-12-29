import Foundation
import CoreServices

// Keep the scan read-only. Inject records into the in-memory index so the
// assertions don't depend on what macOS retained in its history.
@main struct RecentChecks {
    static func main() throws {
        let url = URL(fileURLWithPath:"Design",isDirectory:true)
        let root = try Scanner(workers:2).scan(url).root
        let storage = root.storage!
        let a = root.children.first{$0.name == "Palette.swift"}!
        let folder = root.children.first{$0.name == "AppIcon"}!
        let b = folder.children.first{$0.name == "Render.swift"}!
        precondition(a.size > 0 && b.size > 0 && a.entry.fileID != 0)
        let bounds = OrbitWindowBounds(day:90,week:60,month:10,end:100,one:0,seven:0,thirty:0,now:0)
        let index = orbit_index(root.entry,"test",bounds)!
        defer {orbit_index_release(index)}
        let created = UInt32(kFSEventStreamEventFlagItemCreated)
        let modified = UInt32(kFSEventStreamEventFlagItemModified)
        let removed = UInt32(kFSEventStreamEventFlagItemRemoved)
        let renamed = UInt32(kFSEventStreamEventFlagItemRenamed)
        orbit_record(index,"test/Palette.swift",a.entry.fileID,created|modified,100)
        orbit_record(index,"/test/Palette.swift",a.entry.fileID,modified,95)
        orbit_record(index,"test/removed",0,removed,92)
        orbit_record(index,"test/AppIcon/Render.swift",b.entry.fileID,modified,90)
        orbit_record(index,"test/AppIcon/previous",0,renamed,60)
        orbit_record(index,"test/AppIcon/Render.swift",b.entry.fileID+1,created,99)
        orbit_record(index,"test/AppIcon/Render.swift",b.entry.fileID,modified|removed,93)
        orbit_record(index,"test/AppIcon/Render.swift",b.entry.fileID,created,101)
        orbit_record(index,"test/AppIcon/Render.swift",b.entry.fileID,created,10)
        orbit_record(index,"testing/Palette.swift",0,created,97)
        func project(_ mode:RecentMode,_ days:Int,_ minimum:Int = 0)->Node {
            var result = OrbitEntry()
            let owner = orbit_project(index,mode.rawValue,Int32(days),Int64(minimum),storage.cutoff,nil,nil,&result)!
            return Node(result,Storage(owner,cutoff:storage.cutoff,original:storage,countsEvents:mode == .busy),root.name)
        }
        precondition(project(.added,30).size == a.size)
        precondition(project(.changed,1).size == a.size)
        precondition(project(.changed,7).size == a.size+b.size)
        precondition(project(.changed,1,a.size).size == a.size)
        precondition(project(.changed,1,a.size+1).size == 0)
        precondition(project(.busy,1).size == 5 && project(.busy,7).size == 6)
        let busy = project(.busy,30)
        let rank = FileRanking(busy)
        rank.load(10)
        precondition(busy.amount == "7 次" && rank.rows.map(\.size) == [4,3])
        precondition(rank.rows.first?.parent?.name == folder.name)
        precondition(rank.rows.allSatisfy{$0.directEvents && !$0.canQueryUsage})
        precondition(busy.correspondingFolder([folder]) === rank.rows.first?.parent)
        precondition(root.children.first{$0.name == a.name} === a && !root.countsEvents)
        print("事件范围、文件身份、去重、删除、门槛和目录排行通过")

        let filter = RecentFilter(mode:.added,days:7)
        let cancelled = Operation()
        cancelled.cancel()
        // Deliberately mismatch the scope so the history is unavailable.
        let fallback = RecentJournal(root:root,url:url.appendingPathComponent("AppIcon"))!
        precondition(fallback.query(filter,task:cancelled) == nil)
        var preview:Node?
        let result = fallback.query(filter,task:Operation(),preview:{preview = $0})!
        precondition(result.notice != nil && result.root.size == preview?.size)
        let empty = fallback.query(RecentFilter(mode:.busy,days:7),task:Operation())!
        precondition(empty.notice != nil && empty.root.size == 0)
        let journal = RecentJournal(root:root,url:url)!
        let live = journal.query(RecentFilter(mode:.added,days:1),task:Operation())!
        precondition(live.root.size <= root.size)
        print("取消、预览、日志不可用与只读事件查询通过",live.notice ?? "")
    }
}
