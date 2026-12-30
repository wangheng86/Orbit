import Foundation

// Exhaustive, per-file oracle. Never compiled into the app. Compare aggregate keys without
// persisting user paths, filenames or installed application names.
private struct Key: Hashable {
  var product: String
  var category: AppAttribution.Category
  var recovery: AppAttribution.Recovery
  init?(_ info: AppAttribution) {
    guard let first = info.products.first, !first.isEmpty, info.basis != .name,
      info.basis != .ambiguous, info.basis != .unknown
    else { return nil }
    product = info.category == .shared || info.products.count > 1 ? "" : first
    category = info.category == .application ? .resource : info.category
    recovery = info.recovery
  }
}

private func reference(_ root: OrbitEntry, index: AttributionIndex) async throws -> [Key: Int] {
  let home = NSHomeDirectory()
  var queries = [AttributionRequest: Int]()
  func visit(_ entry: OrbitEntry, _ path: String, _ marker: AppAttribution?) {
    guard let dir = entry.directory?.pointee, let items = dir.items else { return }
    for i in 0..<Int(dir.count) {
      let item = items[i]
      guard item.size > 0 else { continue }
      let name = String(
        decodingCString: UnsafeRawPointer(item.name!).assumingMemoryBound(to: UInt8.self),
        as: UTF8.self)
      let next = path + "/" + name
      if item.folder != 0 {
        visit(item, next, ProjectAttribution.match(name, entry: item, parent: entry) ?? marker)
      } else if item.note == 0 && item.dataless == 0,
        let q = AttributionRequest.make(path: next, folder: false, home: home)
          ?? marker.map({ .known($0.protectingFile(name)) })
      {
        queries[q, default: 0] += Int(item.size)
      }
    }
  }
  visit(root, "", nil)
  var result = [Key: Int]()
  for (q, size) in queries {
    if let k = Key(try await index.resolve(q)) { result[k, default: 0] += size }
  }
  return result
}

@main enum Live {
  static func now() -> Double { ProcessInfo.processInfo.systemUptime }
  static func peak() -> Int {
    var rss = rusage()
    getrusage(RUSAGE_SELF, &rss)
    return Int(rss.ru_maxrss)
  }
  static func main() async throws {
    let limited = CommandLine.arguments.contains("--limited")
    let source = "/System/Volumes/Data"
    let start = now()
    let scan = try Scanner().scan(URL(fileURLWithPath: source), limited: limited)
    let snapshot = FrozenRoot(
      entry: scan.root.entry, store: scan.root.storage!, title: scan.root.name)
    let index = AttributionIndex(limited: limited)
    let base = peak()
    let scanned = now()
    let report = try await ApplicationSpace.build(snapshot, source: source, index: index) {
      print("walk", now() - scanned)
    }
    let finished = now()
    let used = peak()
    var stats = [Key: Int]()
    var locations = 0
    for p in report.products {
      precondition(p.size == p.locations.reduce(0) { $0 + $1.size })
      for row in p.locations {
        stats[Key(row.info)!, default: 0] += row.size
        locations += 1
        var item = snapshot.entry
        for i in row.route {
          let dir = item.directory!.pointee
          precondition(i < Int(dir.count))
          item = dir.items![i]
        }
        precondition(row.size <= item.size && row.folder == (item.folder != 0))
      }
    }
    precondition(scan.stats.allocated == report.total && report.other >= 0)
    print(
      "limited", limited, "scan", scanned - start, "overview", finished - scanned, "rssBefore",
      base, "rssAfter", used)
    print(
      "products", report.products.filter { !$0.shared }.count, "locations", locations, "total",
      report.total,
      "assigned", report.assigned, "shared", report.shared, "other", report.other, "skipped",
      scan.stats.skipped)
    print(
      "recovery",
      Dictionary(grouping: stats, by: { $0.key.recovery.rawValue }).mapValues {
        $0.reduce(0) { $0 + $1.value }
      })
    if CommandLine.arguments.contains("--reference") {
      let expected = try await reference(snapshot.entry, index: index)
      let mismatch = Set(stats.keys).union(expected.keys).filter { stats[$0] != expected[$0] }
      for k in mismatch.prefix(8) {
        print(
          "difference", k.category.rawValue, k.recovery.rawValue, stats[k] ?? 0, expected[k] ?? 0)
      }
      print(
        "expected", expected.values.reduce(0, +), "keys", expected.count, "mismatches",
        mismatch.count)
      if !mismatch.isEmpty { exit(1) }
    }
    withExtendedLifetime(snapshot) {}
  }
}
