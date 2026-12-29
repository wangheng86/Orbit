import Foundation

// Search is performed by the selected assistant. Orbit never proxies a search,
// opens a result or accepts a model-supplied URL as a local command.
enum NativeSearch {
  static let models: Set<String> = ["gpt-6.2-sol", "gpt-6.3-astra"]
  static let codexBuild = "714d76c7a517ce0059a9fe05e528fed90c25511a"
  static let disabled = [
    "shell_tool", "unified_exec", "view_image", "multi_agent", "apps", "plugins", "hooks",
    "image_generation", "sleep_tool", "code_mode", "tool_suggest", "shell_snapshot",
    "goals", "multi_agent_v2", "default_mode_request_user_input", "skill_mcp_dependency_install",
  ]
  static func supports(_ profile: Provider?, model: String?) -> Bool {
    guard let profile, profile.native else { return false }
    switch profile.agent {
    case "Codex": return models.contains(model ?? "")
    case "DeepSeek Harness", "WorkBuddy Code": return true
    default: return false
    }
  }

  // Derive a reduced, per-turn catalog from the checked CLI's bundled data.
  // Do not load user plugins, profiles, hooks, skills, project config or MCP.
  static func catalog(_ data: Data, model: String) throws -> Data {
    guard models.contains(model),
      let obj = try JSONSerialization.jsonObject(with: data) as? Wire.Object,
      let rows = obj["models"] as? [Wire.Object],
      var m = rows.first(where: { $0["slug"] as? String == model }),
      m["web_search_tool_type"] as? String == "text_and_image"
    else { throw ConnectError("当前模型未验证原生搜索隔离。请关闭联网搜索。") }
    for key in [
      "tool_mode", "multi_agent_version", "multi_agent_reasoning_effort", "apply_patch_tool_type",
    ] { m.removeValue(forKey: key) }
    for key in [
      "supports_search_tool", "use_responses_lite", "include_skills_usage_instructions",
      "include_plugin_usage_instructions", "include_apps_usage_instructions",
    ] { m[key] = false }
    m["experimental_supported_tools"] = [String]()
    m["node_repl_disabled"] = true
    return try JSONSerialization.data(withJSONObject: ["models": [m]])
  }
}
