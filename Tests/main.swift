import Foundation
import Darwin

func check(_ n: Node) {
    let sectors = makeSectors(n)
    var offset = 0.0
    for s in sectors {
        precondition(s.level < 5)
        precondition(abs(s.end-s.start-Double(s.node.size)/Double(n.size)) < 1e-12)
        precondition(s.hit((s.start+s.end)/2,s.level))
        precondition(!s.hit(s.end,s.level))
        if s.level == 0 {
            precondition(offset == s.start)
            offset = s.end
        } else {
            precondition(sectors.contains { $0.node === s.node.parent && $0.start <= s.start && $0.end >= s.end })
        }
    }
    precondition(offset == (n.size == 0 ? 0 : 1))
    for c in n.children where c.folder { check(c) }
}

func verify() throws {
    let fm = FileManager.default
    let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:url,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:url) } // Only the test fixture
    func path(_ name:String)->URL { url.appendingPathComponent(name) }
    try fm.createDirectory(at:path("空目录"),withIntermediateDirectories:false)
    try fm.createDirectory(at:path("子目录"),withIntermediateDirectories:false)
    try Data(repeating:0x45,count:19001).write(to:path("子目录/文件"))
    try fm.linkItem(at:path("子目录/文件"),to:path("硬链接"))
    try fm.createSymbolicLink(at:path("循环"),withDestinationURL:url)
    try Data([0x7a]).write(to:path(".隐藏"))
    try Data().write(to:path("空文件"))
    try Data([0x33]).write(to:path("稀疏"))
    let f = try FileHandle(forWritingTo:path("稀疏"))
    try f.truncate(atOffset:128*1024*1024)
    try f.close()
    var expected = 0
    for name in ["子目录/文件",".隐藏","稀疏"] {
        var info = stat()
        precondition(lstat(path(name).path,&info) == 0)
        expected += Int(info.st_blocks)*512
    }
    let result = try Scanner().scan(url)
    precondition(result.stats.links == 1 && result.stats.duplicates == 1)
    precondition(result.stats.files == 5 && result.stats.folders == 3)
    precondition(result.root.size == expected && expected < 128*1024*1024)
    precondition(result.root.children.contains{$0.name == "空目录" && $0.folder})
    check(result.root)
    var tries = 0
    do {
        _ = try Scanner(cancelled:{tries += 1;return tries > 1}).scan(url)
        fatalError("cancel failed")
    } catch is CancellationError {}
    do {
        _ = try Scanner().scan(path("循环"))
        fatalError("followed a link")
    } catch let err as NSError {precondition(err.domain == NSPOSIXErrorDomain)}
    let wide = Node("大量小文件",(0..<5000).map {Node(String($0),4096)})
    check(wide)
    let all = makeSectors(wide)
    precondition(all.count == 1 && all[0].node.groupStart == 0)
    precondition(all[0].node.children[4999] === wide.children[4999])
    precondition(makeSectors(all[0].node)[0].node === all[0].node)
    let sample = [388290,129800,55930,27840,17600,15240,14250,12340,10890,9350,4960,4610,2920,2500,1960,1520,2220]
    let home = Node("主目录",sample.map{Node(String($0),$0*1_000_000)})
    let balanced = makeSectors(home)
    precondition(balanced.count == 13 && balanced.last!.node.size == 11_120_000_000)
    precondition(balanced.last!.node.groupStart == 12)
    let nested = Node("小分支",[Node("a",6),Node("b",4)])
    let sized = Node("弧长",[Node("big",990),nested])
    precondition(makeSectors(sized,radius:300).count == 2)
    precondition(makeSectors(sized,radius:900).count == 4)
    let absolute = Node("绝对值",[Node("big",995_000_000_000),Node("a",5_000_000_000),Node("b",1)])
    precondition(makeSectors(absolute,radius:400)[1].node.name == "a")
    precondition(makeSectors(absolute,radius:220)[1].node.groupStart == 1)
    let thirteen = Node("十三项",(1...13).map{Node(String($0),100+$0)})
    precondition(makeSectors(thirteen).last!.node.children.count == 2)
    let many = Node("多组",(1...40).map{Node(String($0),100+$0)})
    let first = makeSectors(many).last!.node
    let second = makeSectors(first).last!.node
    precondition(second.groupStart == 24 && second.children[0] === many.children[24])
    check(home)
    print("均衡阈值、弧长、连续合并与空间守恒通过")
    var deep = Node("file",10)
    for i in 0..<12 {deep = Node(String(i),[deep])}
    check(deep)
    print("通过：已分配字节",expected,"隐藏文件、空目录、稀疏文件、硬链接去重、循环链接、扫描中取消、宽目录及深目录")
}
try verify()
