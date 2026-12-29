import Foundation

// Each worker owns a private Node wrapper. Only its immutable backing storage
// is shared with the UI. Values and child indices cross back to the main actor.
struct FrozenRoot: @unchecked Sendable {
  let entry: OrbitEntry
  let store: Storage
  let title: String
  func makeNode() -> Node { Node(entry, store, title) }
}
@MainActor final class AnalysisJob {
  struct Row {
    let name: String
    let size: Int
    let folder: Bool
    let indices: [Int]?
    let count: UInt64?
  }
  let id = UUID().uuidString
  nonisolated let op = BlockOperation()
  var state = "running"
  var result: Wire.Object?
  var scanToken: UUID?
  var poll: Wire.Object { result ?? ["state": state, "jobID": id] }
  static func filter(_ args: Wire.Object) -> RecentFilter {
    let mode: RecentMode
    switch args["mode"] as? String {
    case "added": mode = .added
    case "changed": mode = .changed
    case "busy": mode = .busy
    case "small": mode = .small
    default: mode = .all
    }
    return RecentFilter(
      mode: mode, days: args["days"] as? Int, minimum: (args["minimum"] as? Int).map(Int64.init),
      groupCount: args["groupCount"] as? Int ?? 1000)
  }
  func cancel() {
    op.cancel()
    state = "cancelled"
  }
  nonisolated static func collect(
    root: Node, filter: RecentFilter, limit: Int, query: String?, minimum: Int, op: Operation
  ) -> ([Row], Bool) {
    var rows = [Row]()
    if filter.mode == .busy || filter.mode == .small {
      for n in root.children.prefix(limit) {
        rows.append(
          Row(
            name: n.name, size: n.size, folder: n.folder, indices: nil,
            count: n.smallGroups ? n.smallCount : nil))
      }
      return (rows, root.children.count > limit)
    }
    let ranking = FileRanking(root)
    var seen = 0
    var iterations = 0
    while !ranking.finished && !op.isCancelled && iterations < 128 {
      ranking.load(seen + 512, budget: 4096)
      iterations += 1
      for n in ranking.rows.dropFirst(seen) {
        if n.size < minimum { return (rows, false) }
        if let query, !n.name.localizedCaseInsensitiveContains(query) { continue }
        if rows.count == limit { return (rows, true) }
        rows.append(
          Row(
            name: n.name, size: n.size, folder: false,
            indices: filter.mode == .all ? n.path.dropFirst().map(\.rank) : nil, count: nil))
      }
      seen = ranking.rows.count
    }
    return (rows, !ranking.finished)
  }
}
