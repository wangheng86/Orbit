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
            return Node(result,Storage(owner,cutoff:storage.cutoff,original:storage,report:mode == .busy ? .events : mode == .small ? .smallGroups : .space),root.name)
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
        precondition(rank.rows.allSatisfy{$0.summaryRow && !$0.canQueryUsage})
        precondition(busy.correspondingFolder([folder]) === rank.rows.first?.parent)
        precondition(root.children.first{$0.name == a.name} === a && !root.countsEvents)
        print("事件范围、文件身份、去重、删除、门槛和目录排行通过")

        precondition(project(.busy,30,1_000_000).size == 0)
        let small = project(.small,30,1)
        let groups = FileRanking(small)
        groups.load(10000)
        func files(_ node:Node)->[Node] {
            if node.folder {return node.children.flatMap(files)}
            return node.note == nil && node.entry.dataless == 0 && node.size>0 ? [node] : []
        }
        let leaves = files(root)
        let tiny = leaves.filter{$0.size<1_000_000}
        precondition(small.smallCount == tiny.count && small.size == tiny.map(\.size).reduce(0,+))
        precondition(groups.rows.allSatisfy{$0.summaryRow && $0.smallCount>0 && !$0.canQueryUsage})
        precondition(groups.rows.map(\.smallCount).reduce(0,+) == small.smallCount)
        precondition(project(.small,30,tiny.count).size == small.size)
        precondition(project(.small,30,tiny.count+1).size == 0)
        precondition(project(.small,30,2).size<=small.size)
        print("小文件分组、子目录上推、数量门槛与不重复合计通过")

        let filter = RecentFilter(mode:.added)
        precondition(filter.minimum == 1_000_000 && filter.days == 7 && !filter.needsLog)
        precondition(RecentFilter(mode:.changed).days == 30 && RecentFilter(mode:.changed).minimum == 100_000_000)
        precondition(!RecentFilter(mode:.busy).needsLog && RecentFilter(mode:.busy).minimum == 1_000_000)
        precondition(!RecentFilter(mode:.small).needsLog)
        let cancelled = Operation()
        cancelled.cancel()
        let fallback = RecentJournal(root:root,url:url.appendingPathComponent("AppIcon"))!
        precondition(fallback.query(filter,task:cancelled) == nil)
        for mode in [RecentMode.added,.changed] {
            for minimum:Int64 in [0,1_000_000,100_000_000] {
                let f = RecentFilter(mode:mode,minimum:minimum)
                let end = fallback.asOf
                let start = Calendar.current.date(byAdding:.day,value:-f.days,to:end)!
                func within(_ time:Date?) -> Bool {
                    guard let time else {return false}
                    return floor(start.timeIntervalSince1970)<=time.timeIntervalSince1970 && time<=end
                }
                let expected = leaves.filter{$0.size>=minimum && (within($0.created) || (mode == .changed && within($0.modified)))}
                let result = fallback.query(f,task:Operation(),update:{_ in fatalError("普通筛选不应读取日志")})!
                precondition(result.notice == nil && result.root.size == expected.map(\.size).reduce(0,+))
                var checked = f
                checked.verify = true
                let noLog = fallback.query(checked,task:Operation())!
                precondition(noLog.notice != nil && result.root.size == noLog.root.size)
            }
        }
        for days in [1,7,30] {
            for minimum:Int64 in [0,1_000_000,10_000_000] {
                let busyFilter = RecentFilter(mode:.busy,days:days,minimum:minimum)
                let current = fallback.query(busyFilter,task:Operation()) {_ in fatalError("默认活跃目录不应读取事件")}!
                let cutoff = Calendar.current.date(byAdding:.day,value:-days,to:fallback.asOf)!
                let expected = leaves.filter { item in
                    item.size >= minimum && [item.created,item.modified].compactMap{$0}.contains{
                        $0.timeIntervalSince1970 >= floor(cutoff.timeIntervalSince1970) && $0 <= fallback.asOf
                    }
                }
                precondition(current.notice == nil && current.root.countsFiles && current.root.size == expected.count)
                let list = FileRanking(current.root)
                list.load(10000)
                let expectedGroups = Dictionary(grouping:expected,by:{$0.parent!.entry.fileID})
                precondition(list.rows.count == expectedGroups.count)
                precondition(list.rows.allSatisfy{$0.summaryRow && $0.size == expectedGroups[$0.parent!.entry.fileID]?.count})
                precondition(list.rows.map(\.size).reduce(0,+) == current.root.size)
                var verify = busyFilter
                verify.verify = true
                precondition(verify.needsLog)
                let unavailable = fallback.query(verify,task:Operation())!
                precondition(unavailable.notice != nil && unavailable.root.countsFiles && unavailable.root.size == expected.count)
            }
        }
        let journal = RecentJournal(root:root,url:url)!
        let live = journal.query(RecentFilter(mode:.busy,days:1,verify:true),task:Operation())!
        let all = journal.query(RecentFilter(mode:.busy,days:1,minimum:0,verify:true),task:Operation(),update:{
            _ in fatalError("已有同一时间范围内的目录汇总")
        })!
        precondition(live.root.size<=all.root.size)
        let after = journal.query(RecentFilter(mode:.busy,days:1),task:Operation())!
        precondition(after.root.countsFiles && !after.root.countsEvents)
        print("活跃目录按文件去重、目录汇总、筛选与退出事件核对通过")
        let quick = journal.query(filter,task:Operation())!
        let checked = journal.query(RecentFilter(mode:.added,verify:true),task:Operation())!
        precondition(quick.root.size<=checked.root.size && checked.root.size<=root.size)
        print("时间筛选、大小过滤、取消、核对降级、目录缓存与只读事件查询通过")
    }
}
