import Foundation

enum Wire {
  typealias Object = [String: Any]
  static let version = 1
  static let tools = [
    "orbit_status": "Check Orbit connectivity. No scan data.",
    "orbit_request_access":
      "Ask the user to share the currently displayed folder in Orbit for this connection.",
    "orbit_summary": "Read aggregate allocated bytes in the shared snapshot.",
    "orbit_children":
      "List one page of direct children. Optional node, cursor and limit. Names require approval.",
    "orbit_item": "Inspect an opaque node returned by orbit_children.",
    "orbit_context":
      "Get in-scope view state and revision. Outside the grant no current path is exposed.",
    "orbit_selection":
      "Read only explicitly shared selection. Snapshot unless follow mode was granted.",
    "orbit_find":
      "Find largest files in the shared tree. Returns job. Optional minimum in bytes, query substring requires name access.",
    "orbit_recent":
      "Query added, changed, busy or small over the granted scan. Poll orbit_job. No event log access.",
    "orbit_scan":
      "Ask user to select a directory in Orbit. Requires native approval. Reauthorize on completion.",
    "orbit_job": "Poll your latest scan or analysis job using jobID.",
    "orbit_cancel": "Cancel only your own pending job.",
    "orbit_present":
      "Show a node or a recent filter if granted. Pass revision from orbit_context. User gestures end presentation.",
    "orbit_annotate":
      "Highlight one node with a short untrusted note. Requires presentation and annotation permission.",
    "orbit_clear_marks": "Clear your own temporary mark.",
    "orbit_propose":
      "Submit one suggestion for human review only. Requires proposal permission and names or an explicitly shared selection. Use a fresh UUID requestID per suggestion and reuse it on retries. Supply reason, evidence and risk. Never changes checkmarks.",
    "orbit_proposal_status":
      "Check your own proposal. Closed does not imply action. Results require separate consent and a completed refresh attempt.",
    "orbit_withdraw": "Withdraw your own open proposal. Cannot change the user's list.",
    "orbit_disconnect": "Revoke this session.",
  ]
  static func error(_ code: String) -> Object { ["error": code] }
  static func allowed(_ tool: String) -> [String] {
    switch tool {
    case "orbit_children": return ["node", "cursor", "limit"]
    case "orbit_item": return ["node"]
    case "orbit_find": return ["query", "minimum", "limit"]
    case "orbit_recent": return ["mode", "days", "minimum", "limit", "groupCount"]
    case "orbit_present":
      return ["node", "ranking", "mode", "days", "minimum", "groupCount", "revision"]
    case "orbit_annotate": return ["node", "text", "revision"]
    case "orbit_propose": return ["requestID", "node", "reason", "evidence", "risk"]
    case "orbit_proposal_status", "orbit_withdraw": return ["proposalID"]
    case "orbit_cancel", "orbit_job": return ["jobID"]
    default: return []
    }
  }
  static func required(_ tool: String) -> [String] {
    switch tool {
    case "orbit_item": return ["node"]
    case "orbit_recent": return ["mode"]
    case "orbit_present": return ["revision"]
    case "orbit_annotate": return ["node", "text", "revision"]
    case "orbit_propose": return ["requestID", "node", "reason", "evidence", "risk"]
    case "orbit_proposal_status", "orbit_withdraw": return ["proposalID"]
    case "orbit_cancel", "orbit_job": return ["jobID"]
    default: return []
    }
  }
  static func schema(_ k: String) -> Object {
    switch k {
    case "limit": return ["type": "integer", "minimum": 1, "maximum": 200]
    case "days": return ["type": "integer", "enum": [1, 7, 30]]
    case "groupCount": return ["type": "integer", "enum": [100, 1000, 10000]]
    case "minimum": return ["type": "integer", "minimum": 0]
    case "mode": return ["type": "string", "enum": ["all", "added", "changed", "busy", "small"]]
    case "ranking": return ["type": "string", "enum": ["files", "level"]]
    case "text", "query", "reason", "evidence", "risk": return ["type": "string", "maxLength": 200]
    default: return ["type": "string", "format": "uuid"]
    }
  }
  static func valid(_ tool: String, _ args: Object) -> Bool {
    guard tools[tool] != nil, required(tool).allSatisfy({ args[$0] != nil }) else { return false }
    for (k, v) in args {
      guard allowed(tool).contains(k) else { return false }
      let rule = schema(k)
      if rule["type"] as? String == "integer" {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let i = v as? Int,
          i >= 0
        else { return false }
        if let options = rule["enum"] as? [Int], !options.contains(i) { return false }
        if k == "limit" && !(1...200).contains(i) { return false }
        if k == "minimum", tool != "orbit_find",
          ![0, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000].contains(i)
        {
          return false
        }
      } else {
        guard let s = v as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !s.unicodeScalars.contains(where: { $0.properties.isBidiControl }), s.utf8.count <= 800,
          s.count <= 200,
          s.rangeOfCharacter(from: .controlCharacters) == nil
        else { return false }
        if let options = rule["enum"] as? [String], !options.contains(s) { return false }
        if rule["format"] != nil && UUID(uuidString: s) == nil { return false }
      }
    }
    return !(tool == "orbit_recent" && args["mode"] as? String == "all")
  }
  static func send(_ fd: Int32, _ item: Object) -> Bool {
    guard let data = try? JSONSerialization.data(withJSONObject: item), data.count <= 262144 else {
      return false
    }
    return data.withUnsafeBytes { orbit_send(fd, $0.baseAddress, Int32(data.count)) == 1 }
  }
  static func read(_ fd: Int32) -> Object? {
    var data = Data(count: 262144)
    let n = data.withUnsafeMutableBytes { orbit_receive(fd, $0.baseAddress, 262144) }
    guard n > 0 else { return nil }
    return (try? JSONSerialization.jsonObject(with: data.prefix(Int(n)))) as? Object
  }
}
