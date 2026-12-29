import Foundation
import CoreServices

enum ActivityMetric:String,CaseIterable {
    case modified = "最近修改"
    case content = "内容修改"
    case used = "最近使用"
    case accessed = "最近访问"

    var hint:String {
        switch self {
        case .modified:return "项目本身的修改时间。文件夹不含子项。"
        case .content:return "文件夹内已扫描文件的最晚修改时间，含子目录。星号表示记录不完整。单个文件显示自身的修改时间。"
        case .used:return "Spotlight 记录的最近使用时间。缺少记录不代表从未使用。"
        case .accessed:return "文件系统记录的最近访问时间，可能来自后台程序。"
        }
    }
}

// One cache per successful scan, shared by visible rows and chart previews.
// Negative results are cached too. Workers never hold the scan tree or the view.
final class UsageLookup {
    private final class ResultBox:NSObject {
        let date:Date?
        init(_ date:Date?) {self.date = date}
    }
    private let cache = NSCache<NSURL,ResultBox>()
    private static let queue:OperationQueue = {
        let q = OperationQueue()
        q.name = "Orbit.LastUsed"
        q.qualityOfService = .utility
        q.maxConcurrentOperationCount = 2
        return q
    }()
    init() {cache.countLimit = 1024}

    func request(_ url:URL, completion:@escaping (Date?)->Void)->Operation? {
        if let hit = cache.object(forKey:url as NSURL) {
            completion(hit.date)
            return nil
        }
        let task = BlockOperation()
        task.addExecutionBlock { [weak task, weak self] in
            guard let task, !task.isCancelled, self != nil else {return}
            let date = MDItemCreateWithURL(nil,url as CFURL).flatMap {
                MDItemCopyAttribute($0,kMDItemLastUsedDate) as? Date
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !task.isCancelled else {return}
                self.cache.setObject(ResultBox(date),forKey:url as NSURL)
                completion(date)
            }
        }
        Self.queue.addOperation(task)
        return task
    }
}

enum ActivityDate {
    // Calendar days keep labels stable across daylight-saving changes.
    static func age(_ date:Date?,now:Date = Date())->String {
        guard let date else {return "—"}
        let calendar = Calendar.current
        let start = calendar.startOfDay(for:date)
        let end = calendar.startOfDay(for:now)
        if start > end {return "未来"}
        let delta = calendar.dateComponents([.year,.month,.day],from:start,to:end)
        if let n = delta.year,n > 0 {return "\(n)年前"}
        if let n = delta.month,n > 0 {return "\(n)个月前"}
        switch delta.day ?? 0 {
        case 0:return "今天"
        case 1:return "昨天"
        case let n:return "\(n)天前"
        }
    }
    private static let formatter:DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
    static func exact(_ date:Date?)->String {
        date.map(formatter.string(from:)) ?? "无可用记录"
    }
}

// Shared by visible rows and arbitrary chart sectors, including descendants
// which have never been materialized in the ranking table.
extension Node {
    func inspection(path:String,total:Int,usage:String)->[String] {
        if let note {return [name,path,note]}
        let share = Double(size)/Double(max(1,total))*100
        if smallGroups {
            let title = summaryRow ? parent?.name ?? name : name
            let count = groupStart == nil ? smallCount.formatted()+" 个文件" : "合并目录"
            return [title,path,"小文件占用\t"+formatted(size)+" · "+String(format:"%.2f%%",share),
                    count+" · 单个占用小于 1 MB",summaryRow ? "不含已单独成组的子目录" : "汇总范围内各组，文件不重复计算"]
        }
        if countsFiles {
            let title = summaryRow ? parent?.name ?? name : name
            let scope = summaryRow ? "只统计该目录直属文件" : "包含子目录内的文件"
            return [title,path,"变动文件\t"+formatted(size)+" · "+String(format:"%.2f%%",share),
                    scope,"按创建或修改时间筛选，同一文件只计一次。"]
        }
        if countsEvents {
            let title = summaryRow ? parent?.name ?? name : name
            let scope = summaryRow ? "仅统计直接发生在该目录的事件" : "包含子目录的事件"
            return [title,path,"事件数\t"+formatted(size)+" · "+String(format:"%.2f%%",share),
                    scope,"系统可能合并事件，条数不代表写入次数。"]
        }
        var lines = [name,path,"占用\t"+bytes(size)+" · "+String(format:"%.2f%%",share)]
        if groupStart != nil {
            lines.append("合并项目\t\(children.count) 项")
            lines.append("点击展开查看组内项目")
        } else {
            lines += ["最近使用\t"+usage,"最近修改\t"+ActivityDate.exact(modified),
                      "最近访问\t"+ActivityDate.exact(accessed)]
            if !folder && storage?.original != nil {lines.append("创建时间\t"+ActivityDate.exact(created))}
            if folder {
                lines.append("内部文件最近修改\t"+ActivityDate.exact(latestFile))
                lines.append("直属子项\t\(children.count) 项")
            }
        }
        if folder || groupStart != nil {
            lines.append("超 1 年未修改\t"+bytes(age.old))
            if age.unknown>0 {lines.append("时间未知\t"+bytes(age.unknown))}
            if incomplete {lines.append("* 部分子项缺少记录，仅统计已扫描的文件。")}
        }
        return lines
    }
}
