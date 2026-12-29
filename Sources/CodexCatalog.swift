import Foundation

struct CodexSelection: Equatable, Sendable {
  var model: String?
  var effort: String?
  static func title(_ value: String) -> String {
    [
      "none": "关闭", "minimal": "极低", "low": "低", "medium": "中", "high": "高", "xhigh": "超高",
      "max": "最大", "ultra": "Ultra", "persistent": "持续",
    ][value] ?? value
  }
}

struct CodexCatalog: Sendable {
  struct Model: Sendable {
    let id: String
    let title: String
    let efforts: [String]
    let standard: String?
  }
  let models: [Model]
  let nativeProvider:Bool
  let configured: String?
  let effort: String?
  func current(_ selection: CodexSelection) -> Model? {
    models.first { $0.id == (selection.model ?? configured) }
  }
  static func read(_ call: AgentSession.Call) throws -> Self {
    typealias Obj = Wire.Object
    let config =
      (try call(2, "config/read", ["includeLayers": false])["result"] as? Obj)?["config"] as? Obj
    var nativeProvider = config != nil && (config?["model_provider"] as? String ?? "openai") == "openai" && config?["openai_base_url"] as? String == nil
    #if ORBIT_TEST
    if CommandLine.arguments.contains("--alpha-check") && config?["model_provider"] as? String=="stub" {nativeProvider=true}
    #endif
    var result = [Model]()
    var cursor: String?
    var defaultID: String?
    for index in 3...12 {
      var request: Obj = ["limit": 100, "includeHidden": false]
      if let cursor { request["cursor"] = cursor }
      guard let page = try call(index, "model/list", request)["result"] as? Obj,
        let rows = page["data"] as? [Obj]
      else { throw ConnectError("无法读取 Codex 模型列表。") }
      for row in rows {
        guard row["hidden"] as? Bool != true, let id = row["model"] as? String, !id.isEmpty,
          !result.contains(where: { $0.id == id })
        else { continue }
        let levels = (row["supportedReasoningEfforts"] as? [Obj] ?? []).compactMap {
          $0["reasoningEffort"] as? String
        }
        result.append(
          Model(
            id: id, title: row["displayName"] as? String ?? id, efforts: levels,
            standard: row["defaultReasoningEffort"] as? String))
        if row["isDefault"] as? Bool == true { defaultID = id }
      }
      cursor = page["nextCursor"] as? String
      if cursor?.isEmpty != false { break }
    }
    guard !result.isEmpty else { throw ConnectError("Codex 未返回可选模型。") }
    return Self(
      models: result,nativeProvider:nativeProvider, configured: config?["model"] as? String ?? defaultID,
      effort: config?["model_reasoning_effort"] as? String)
  }
}
