import Foundation

// The assistant may request one batch before seeing any results. Only Orbit runs it.
// Never interpret a tool result or the final answer as another request.
struct ChatTools {
  static let webKey = "OrbitChatWeb"
  static let scanKey = "OrbitChatScan"
  static let marker = "ORBIT_QUERY "
  let web: Bool
  let scan: FrozenRoot?
  let names: Bool
  let paths: Bool
  var available: Bool { web || scan != nil }
  var instructions: String {
    guard available else { return "不可调用工具，不可声称已联网或查询扫描。" }
    var options = [String]()
    if web {
      options.append(
        "web 为Stack Exchange 技术社区的 1–3 个英文关键词，使用应用名、扩展名或公开标识，不含个人信息、用户文件名、路径或密钥。需要联网时主动搜索。")
    }
    if scan != nil {
      options.append(
        "scan 为 largest（最大文件）、overview（顶层项目）" + (names ? " 或 name:关键词（按名称找文件和目录）" : "")
          + "。询问当前扫描时主动查询。")
    }
    let example = [web ? #""web":"macOS APFS""# : nil, scan == nil ? nil : #""scan":"largest""#]
      .compactMap { $0 }.joined(separator: ",")
    return "如需补充证据，第一轮只输出单行 ORBIT_QUERY {" + example + "}，按需省略不用的键，禁止代码围栏。" + options.joined()
      + "只能请求一次，可同时查两项。不需要查询时直接回答。不得虚构查询。"
  }

  struct Request: Equatable {
    let web: String?
    let scan: String?
  }
  func parse(_ text: String) throws -> Request? {
    let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard raw.hasPrefix("ORBIT_QUERY") else { return nil }
    let denied = ConnectError("查询参数不合法或工具未授权，未执行。请检查「＋」中的工具权限。")
    guard available, raw.hasPrefix(Self.marker), raw.utf8.count <= 1024,
      !raw.contains(where: { $0.isNewline }),
      let dict = try? JSONDecoder().decode(
        [String: String].self, from: Data(raw.dropFirst(Self.marker.count).utf8)),
      !dict.isEmpty, Set(dict.keys).isSubset(of: ["web", "scan"])
    else { throw denied }
    if let query = dict["web"] {
      guard web, Self.validQuery(query) else { throw denied }
    }
    if let query = dict["scan"] {
      guard scan != nil, query.utf8.count <= 192,
        ["largest", "overview"].contains(query)
          || (names && query.hasPrefix("name:")
            && !query.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      else { throw denied }
    }
    return Request(web: dict["web"], scan: dict["scan"])
  }
  static func validQuery(_ q: String) -> Bool {
    let chars = CharacterSet.letters.union(.decimalDigits).union(
      CharacterSet(charactersIn: " ._-+"))
    return (2...96).contains(q.count) && q.unicodeScalars.allSatisfy(chars.contains)
      && q.rangeOfCharacter(from: .letters) != nil && !q.contains("..")
      && q.range(
        of: #"(?i)([0-9]{6}|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+|sk-|ghp_|[a-z0-9_-]{32})"#,
        options: .regularExpression) == nil
      && !q.localizedCaseInsensitiveContains(NSUserName())
  }

  func lookup(_ query: String) async throws -> String {
    guard let scan else { throw ConnectError("扫描查询已关闭。") }
    let op = BlockOperation()
    let names = names
    let paths = paths
    return try await withTaskCancellationHandler(
      operation: {
        try await Task.detached(priority: .userInitiated) {
          let root = scan.makeNode()
          let nodes: [Node]
          var truncated = false
          switch query {
          case "largest":
            let (rows, more) = AnalysisJob.collect(
              root: root, filter: RecentFilter(mode: .all), limit: 12, query: nil, minimum: 0,
              op: op)
            nodes = rows.compactMap { $0.indices?.reduce(root) { $0.children[$1] } }
            truncated = more
          case "overview":
            nodes = Array(root.children.prefix(12))
            truncated = root.children.count > nodes.count
          default:
            guard names, query.hasPrefix("name:") else { throw ConnectError("按名称查找需要共享名称。") }
            let hits = scan.matches(String(query.dropFirst(5)), job: op)
            nodes = hits.prefix(12).map { $0.reduce(root) { $0.children[$1] } }
            truncated = hits.count > nodes.count
          }
          if op.isCancelled { throw CancellationError() }
          let entries: [[String: String]] = nodes.map { node in
            var row = ["类型": node.folder ? "目录" : "文件", "字节": String(node.size)]
            if names { row["名称"] = String(node.name.prefix(160)) }
            if paths {
              let parents = node.path.dropFirst().dropLast().map(\.name).filter {
                !["Users", "Volumes", NSUserName(), NSFullUserName()].contains($0)
              }
              row["上级目录片段"] = parents.suffix(3).map { String($0.prefix(100)) }.joined(
                separator: "/")
            }
            if node.note != nil { row["限制"] = node.note }
            return row
          }
          let info: Wire.Object = [
            "当前扫描总字节": root.size, "顶层项目数": root.children.count, "结果": entries, "结果可能不完整": truncated,
          ]
          return String(decoding: try JSONSerialization.data(withJSONObject: info), as: UTF8.self)
        }.value
      }, onCancel: { op.cancel() })
  }
}

// Hide the control prefix even if the provider splits it over multiple deltas.
final class ChatStream: @unchecked Sendable {
  private let lock = NSLock()
  private var prefix = ""
  private var decided: Bool?
  func forward(_ chunk: String, to emit: @Sendable (String) -> Void) {
    lock.lock()
    defer { lock.unlock() }
    if let decided {
      if decided { emit(chunk) }
      return
    }
    prefix += chunk
    let text = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("ORBIT_QUERY") {
      decided = false
      return
    }
    if "ORBIT_QUERY".hasPrefix(text) { return }
    decided = true
    emit(prefix)
    prefix = ""
  }
}
