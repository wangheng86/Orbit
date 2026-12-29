import Darwin
import Foundation

// Run against the same on-disk fixture, in separate processes for each build.
@main struct Performance {
  static func main() throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let now = { ProcessInfo.processInfo.systemUptime }
    let rounds = Int(CommandLine.arguments[2])!
    weak var previous: Node?
    for _ in 0..<rounds {
      try autoreleasepool {
        precondition(previous == nil)
        let start = now()
        let result = try Scanner().scan(dir)
        let end = now()
        precondition(result.stats.files == 1_000_000 && result.stats.skipped == 0)
        let n = result.root
        previous = n
        let query = { n.children.reduce(0) { $0 + $1.size } }
        precondition(query() == n.size)
        let warm = now()
        for _ in 0..<50 { precondition(query() == n.size) }
        let elapsed = now() - warm
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print((end - start) * 1000, elapsed * 20, usage.ru_maxrss)
      }
    }
    precondition(previous == nil)
  }
}
