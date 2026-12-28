import Foundation

@main struct Compare {
    static func main() throws {
        let url = URL(fileURLWithPath:CommandLine.arguments[1])
        var reference:[Int64]?
        for legacy in [false,true] {
            var last = 0.0
            var samples = 0
            let scan = try Scanner(workers:legacy ? 1 : 7,legacy:legacy,report:{stats in
                precondition(stats.branchProgress >= last)
                last = stats.branchProgress
                samples += 1
            }).scan(url)
            precondition(abs(last-1)<0.00001)
            print("单向进度回调",samples,"次，最终分支完成比例",last)
            let s = scan.stats
            precondition(scan.root.size == s.allocated)
            let values = [s.files,s.folders,s.skipped,s.links,s.duplicates,s.allocated]
            if let reference {precondition(reference == values,"目录在扫描期间变化或两种计量不一致")}
            reference = values
            print(legacy ? "逐项" : "批量",s.summary,s.allocated,"字节",s.batches,"批次")
        }
        var cancel = false
        do {
            _ = try Scanner(cancelled:{cancel},report:{_ in cancel = true}).scan(url)
            fatalError("取消失败")
        } catch is CancellationError {print("取消通过")}
    }
}
