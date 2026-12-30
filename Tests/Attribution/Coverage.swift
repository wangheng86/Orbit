import Foundation

// Per-file differential test only. Never linked into Orbit. P1's parser is compiled from the
// reference commit. Both classifiers see exactly the same allocated bytes and installed catalog.
private struct Pair: Hashable {
  let old: AttributionRequest?
  let new: AttributionRequest?
}
private struct Counts: Codable {
  var bytes: Int64 = 0
  var files = 0
  mutating func add(_ other: Counts) {
    bytes += other.bytes
    files += other.files
  }
}
private struct Report: Codable {
  let limited: Bool
  let skipped: Int64
  let excluded: Int64
  let allocated: Int64
  var totals = [String: Counts]()
  var recovery = [String: Counts]()
  var gainedProducts = [String: Counts]()
  var categories = [String: Counts]()
}
private func baseline(_ path: String, _ home: String) -> AttributionRequest? {
  guard let query = P1Request.make(path: path, folder: false, home: home) else { return nil }
  switch query {
  case .known(let info):
    return .known(
      .init(
        products: info.products,
        category: AppAttribution.Category(rawValue: info.category.rawValue)!, basis: .rule))
  case .group(let key): return .group(key)
  case .package(let path, let root): return .package(path, root: root)
  case .library(let id, let category, let sandbox):
    return .library(id, AppAttribution.Category(rawValue: category.rawValue)!, sandbox: sandbox)
  }
}

private struct Branch {
  let entry: OrbitEntry
  let path: String
  let inherited: AppAttribution?
}
// Each shard is owned by one worker; it borrows an immutable snapshot until concurrentPerform returns.
private final class Shard: @unchecked Sendable {
  var branches = [Branch]()
  var stats = [Pair: Counts]()
  let home = NSHomeDirectory()
  func walk(_ branch: Branch, split: ((Branch) -> Void)? = nil) {
    let entry = branch.entry
    guard let dir = entry.directory?.pointee, let items = dir.items else { return }
    for i in 0..<Int(dir.count) {
      let child = items[i]
      guard child.size > 0 else { continue }
      let name = String(
        decodingCString: UnsafeRawPointer(child.name!).assumingMemoryBound(to: UInt8.self),
        as: UTF8.self)
      let path = branch.path + "/" + name
      if child.folder != 0 {
        let inherited =
          ProjectAttribution.match(name, entry: child, parent: entry) ?? branch.inherited
        let next = Branch(entry: child, path: path, inherited: inherited)
        if let split, child.size < 512_000_000 { split(next) } else { walk(next, split: split) }
      } else {
        let pair: Pair
        if child.note != 0 || child.dataless != 0 {
          pair = Pair(old: nil, new: nil)
        } else {
          let modern =
            AttributionRequest.make(path: path, folder: false, home: home)
            ?? branch.inherited.map { .known($0.protectingFile(name)) }
          pair = Pair(old: baseline(path, home), new: modern)
        }
        stats[pair, default: Counts()].add(Counts(bytes: child.size, files: 1))
      }
    }
  }
}
@main enum Coverage {
  static func main() async throws {
    let limited = CommandLine.arguments.contains("--limited")
    let result = try Scanner().scan(URL(fileURLWithPath: "/System/Volumes/Data"), limited: limited)
    let parts = (0..<5).map { _ in Shard() }
    withExtendedLifetime(result) {
      var i = 0
      parts[4].walk(Branch(entry: result.root.entry, path: "", inherited: nil)) { branch in
        parts[i % 4].branches.append(branch)
        i += 1
      }
      DispatchQueue.concurrentPerform(iterations: 4) { i in
        let part = parts[i]
        for branch in part.branches { part.walk(branch) }
      }
    }
    let index = AttributionIndex(limited: limited)
    func resolve(_ request: AttributionRequest?) async throws -> AppAttribution? {
      guard let request else { return nil }
      if case .known(let result) = request { return result }
      let info = try await index.resolve(request)
      return info.products.isEmpty ? nil : info
    }
    var report = Report(
      limited: limited, skipped: result.stats.skipped, excluded: result.stats.excluded,
      allocated: result.stats.allocated)
    for shard in parts {
      for (pair, n) in shard.stats {
        let old = try await resolve(pair.old)
        let new = try await resolve(pair.new)
        let a = old != nil && old?.basis != .name
        let b = new != nil && new?.basis != .name
        report.totals["all", default: Counts()].add(n)
        if old != nil { report.totals["p1IncludingNames", default: Counts()].add(n) }
        if new != nil { report.totals["p2IncludingNames", default: Counts()].add(n) }
        if a { report.totals["p1", default: Counts()].add(n) }
        if a && !b { report.totals["lost", default: Counts()].add(n) }
        if b, let new {
          report.totals["p2", default: Counts()].add(n)
          report.recovery[new.recovery.rawValue, default: Counts()].add(n)
          report.categories[new.category.rawValue, default: Counts()].add(n)
          if !a {
            let key = new.basis == .rule || new.basis == .structure ? new.products[0] : "identifier"
            report.gainedProducts[key, default: Counts()].add(n)
          }
        }
      }
    }
    precondition(report.totals["all"]?.bytes == report.allocated)
    precondition(report.recovery.values.reduce(0) { $0 + $1.bytes } == report.totals["p2"]?.bytes)
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .prettyPrinted]
    print(String(decoding: try enc.encode(report), as: UTF8.self))
  }
}
