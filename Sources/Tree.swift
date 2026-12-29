import Foundation

private extension OrbitEntry {
    var children:UnsafeMutablePointer<OrbitEntry>? {directory?.pointee.items}
    var count:UInt32 {directory?.pointee.count ?? 0}
}

func bytes(_ size:Int) -> String {
    size == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount:Int64(size),countStyle:.decimal)
}

struct AgeBytes:Equatable {
    var old = 0, unknown = 0
    mutating func add(_ other:AgeBytes, factor:Int = 1) {
        old += other.old*factor
        unknown += other.unknown*factor
    }
}

final class Node {
    let name: String
    let size: Int
    private var manual:[Node] = []
    private(set) var storage:Storage?
    fileprivate var record = OrbitEntry()
    var entry:OrbitEntry {record}
    private var visible:[Int:Node] = [:]
    struct Children:RandomAccessCollection {
        let node:Node
        var startIndex:Int {0}
        var endIndex:Int {
            if let start = node.groupStart {return (node.parent?.children.count ?? start)-start}
            return node.storage == nil ? node.manual.count : Int(node.record.count)
        }
        subscript(i:Int)->Node {
            precondition(indices.contains(i))
            if let start = node.groupStart {return node.parent!.children[start+i]}
            guard let storage = node.storage else {return node.manual[i]}
            if let child = node.visible[i] {return child}
            let child = Node(node.record.children![i],storage)
            child.parent = node
            child.rank = i
            node.visible[i] = child
            return child
        }
    }
    var children:Children {Children(node:self)}
    init(_ entry:OrbitEntry,_ storage:Storage,_ title:String? = nil) {
        self.storage = storage
        record = entry
        name = title ?? String(decodingCString:UnsafeRawPointer(entry.name!).assumingMemoryBound(to:UInt8.self),as:UTF8.self)
        size = Int(entry.size)
        folder = entry.folder != 0
        note = [nil,"不可读","其他卷或已变更","云端目录","硬链接","部分可读","主动跳过"][Int(entry.note)]
    }
    let folder: Bool
    let note: String?
    var rank = 0
    var groupStart: Int?
    private var groups:[Int:Node] = [:]
    func group(start:Int,total:Int)->Node {
        // Flatten nested ranges. Members retain their real paths and identities.
        let owner = groupStart == nil ? self : parent!
        let offset = (groupStart ?? 0)+start
        if let n = owner.groups[offset] {return n}
        let n = Node("其余 \(children.count-start) 项",total)
        n.parent = owner
        n.groupStart = offset
        // A virtual range is the parent's total minus the short visible prefix.
        var age = self.age
        for i in 0..<start {age.add(children[i].age,factor:-1)}
        n.groupAge = age
        n.rank = offset
        owner.groups[offset] = n
        return n
    }
    weak var parent: Node?
    init(_ name: String, _ size: Int, note:String? = nil) {
        self.name = name
        self.size = size
        self.note = note
        folder = false

    }
    init(_ name: String, _ items: [Node], note:String? = nil) {
        self.name = name
        self.note = note
        folder = true
        manual = items.sorted { $0.size > $1.size }
        size = items.reduce(0) { $0 + $1.size }
        for (i,item) in manual.enumerated() { item.parent = self; item.rank = i }
    }
    var path: [Node] { (parent?.path ?? []) + [self] }
    func correspondingFolder(_ components:[Node])->Node? {
        var folder = self
        for part in components {
            guard let p = folder.record.children,let i = folder.children.indices.first(where:{
                p[$0].folder != 0 && p[$0].fileID == part.entry.fileID
            }) else {return nil}
            folder = folder.children[i]
        }
        return folder
    }
    private var report:Storage.Report {
        storage?.report ?? (groupStart != nil ? parent?.report ?? .space : .space)
    }
    var countsEvents:Bool {report == .events}
    var countsFiles:Bool {report == .changedFiles}
    var smallGroups:Bool {report == .smallGroups}
    var directoryReport:Bool {report != .space}
    var countName:String {countsFiles ? "变动文件数" : "事件数"}
    var tallyHint:String {countsFiles || countsEvents ? "连续拖选多项，查看合计"+countName : "连续拖选多项，查看合计占用"}
    var summaryRow:Bool {directoryReport && !folder && groupStart == nil}
    var smallCount:UInt64 {
        guard smallGroups,let storage else {return 0}
        let directory = summaryRow ? parent?.record.directory : record.directory
        guard let directory else {return 0}
        return orbit_small_count(storage.handle,directory,summaryRow ? 1 : 0)
    }
    func formatted(_ amount:Int)->String {
        switch report {
        case .changedFiles:return amount.formatted()+" 个"
        case .events:return amount.formatted()+" 次"
        case .space,.smallGroups:return bytes(amount)
        }
    }
    var amount: String { note ?? formatted(size) }
    var created:Date? {timestamp(record.created)}
    var modified:Date? {timestamp(record.modified)}
    var accessed:Date? {timestamp(record.accessed)}
    var latestFile:Date? {folder ? timestamp(record.directory?.pointee.latestFile ?? 0) : modified}
    var incomplete:Bool {record.incomplete != 0}
    private func timestamp(_ seconds:UInt32)->Date? {
        guard seconds > 0, note == nil else {return nil}
        return Date(timeIntervalSince1970:TimeInterval(seconds))
    }
    var canQueryUsage:Bool {storage != nil && !directoryReport && note == nil && record.dataless == 0}
    private var groupAge:AgeBytes?
    var age:AgeBytes {
        if let groupAge {return groupAge}
        if let d = record.directory?.pointee {
            return AgeBytes(old:Int(d.oldBytes),unknown:Int(d.undatedBytes))
        }
        guard let storage,record.modified != 0 else {return AgeBytes(unknown:size)}
        return AgeBytes(old:record.modified < storage.cutoff ? size : 0)
    }
    func contains(_ n: Node) -> Bool {
        if let start = groupStart, let owner = parent {
            var child = n
            while let p = child.parent {
                if p === owner {return child.rank >= start}
                child = p
            }
            return false
        }
        var p:Node? = n
        while let item = p {
            if item === self {return true}
            p = item.parent
        }
        return false
    }
}

struct Sector {
    let node: Node
    let start, end: Double
    let level, branch, index: Int
    func hit(_ turn: Double, _ depth: Int) -> Bool {
        depth == level && start <= turn && turn < end
    }
}

// Children are sorted by allocated bytes. All eligibility tests are monotonic,
// so the first rejected sibling starts a single lazy range, even for huge trees.
func makeSectors(_ root: Node, radius:Double = 306) -> [Sector] {
    guard root.size > 0 else {return []}
    var result = [Sector]()
    func visit(_ n: Node, _ offset: Int, _ level: Int, _ branch: Int) {
        guard level < 5 else {return}
        // Conservative midline for five rings. Shallower charts have more room.
        let mid = radius*(0.307+0.693*(Double(level)+0.5)/5)
        let pointsPerByte = 2 * Double.pi * mid / Double(root.size)
        var pos = offset
        for (i,c) in n.children.enumerated() {
            if c.size == 0 {break}
            let color = level == 0 ? i : branch
            let arc = Double(c.size)*pointsPerByte
            let important = c.size >= 5_000_000_000 || Double(c.size) >= Double(n.size)*0.006
            // If exactly 13 siblings remain in the chart, combine the last
            // pair rather than creating a group containing one item.
            let atLimit = i >= 12 || (i == 11 && n.children.count == 13 && n.children[12].size > 0)
            let merge = atLimit || !important || arc < 4
            let next = merge ? offset+n.size : pos+c.size
            // A lone remaining item needs no synthetic navigation level.
            let item = merge && i+1 < n.children.count ? n.group(start:i,total:next-pos) : c
            result.append(Sector(node:item, start:Double(pos)/Double(root.size),
                end:Double(next)/Double(root.size), level:level, branch:color, index:i))
            if merge {break}
            if c.folder && arc >= 18 {visit(c,pos,level+1,color)}
            pos = next
        }
    }
    visit(root,0,0,0)
    return result
}

// A directory's total bounds every file below it. Merge its sorted children
// lazily: only the first unseen sibling can win the next position.
final class FileRanking {
    private struct Cursor {
        let entry:OrbitEntry
        let siblings:UnsafeMutablePointer<OrbitEntry>
        let count:Int
        let index:Int
        let parent:[Int]
        var size:Int64 {entry.size}
    }
    private let root:Node
    private var heap:[Cursor] = []
    private(set) var rows:[Node] = []
    var finished:Bool {heap.isEmpty}
    init(_ root:Node) {
        let owner = root.groupStart == nil ? root : root.parent ?? root
        self.root = owner
        if let p = owner.record.children {
            push(p,Int(owner.record.count),root.groupStart ?? 0,[])
        }
    }
    private func push(_ p:UnsafeMutablePointer<OrbitEntry>,_ count:Int,_ i:Int,_ path:[Int]) {
        guard i < count, p[i].size > 0 else {return}
        let item = Cursor(entry:p[i],siblings:p,count:count,index:i,parent:path)
        var k = heap.count
        heap.append(item)
        while k > 0 {
            let up = (k-1)/2
            if heap[up].size >= item.size {break}
            heap[k] = heap[up]
            k = up
        }
        heap[k] = item
    }
    private func pop()->Cursor {
        let top = heap[0], last = heap.removeLast()
        if !heap.isEmpty {
            var k = 0
            while k*2+1 < heap.count {
                var next = k*2+1
                if next+1 < heap.count && heap[next+1].size > heap[next].size {next += 1}
                if heap[next].size <= last.size {break}
                heap[k] = heap[next]
                k = next
            }
            heap[k] = last
        }
        return top
    }
    func load(_ count:Int,budget:Int = 4096) {
        var remaining = budget
        while !finished && rows.count < count && remaining > 0 {
            remaining -= 1
            let top = pop()
            push(top.siblings,top.count,top.index+1,top.parent)
            if top.entry.folder != 0 {
                if let children = top.entry.children {
                    push(children,Int(top.entry.count),0,top.parent+[top.index])
                }
            } else if top.entry.note == 0 {
                let parent = top.parent.reduce(root){$0.children[$1]}
                rows.append(parent.children[top.index])
            }
        }
    }
}
