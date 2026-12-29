import Foundation

extension Registration {
  // Only touch a dedicated desktop patch or the CodeBuddy user MCP file.
  func configureClient(_ name: String, previous: String?, remove: Bool) throws {
    let dsh = name == "DeepSeek Harness"
    let conflict = ConnectError("已有同名服务或配置格式不兼容，已保留原文件。可在「开发者」复制配置。")
    let desktop = name == "WorkBuddy"
    guard desktop || dsh || name == "WorkBuddy Code" else { throw conflict }
    let fm = FileManager.default
    let root = home.resolvingSymlinksInPath()
    var url = root.appendingPathComponent(
      dsh ? ".dsh/profiles/desktop/cordis.patch.yml" : ".codebuddy/.mcp.json")
    if desktop {
      let dir = root.appendingPathComponent(".workbuddy")
      guard fm.fileExists(atPath: dir.path) else { throw ConnectError("请先打开 WorkBuddy 桌面版完成初始化。") }
      let hidden = dir.appendingPathComponent(".mcp.json")
      url = fm.fileExists(atPath: hidden.path) ? hidden : dir.appendingPathComponent("mcp.json")
    }
    let parent = url.deletingLastPathComponent()
    guard parent.resolvingSymlinksInPath().path == parent.path else { throw conflict }
    if dsh && !fm.fileExists(atPath: parent.path) {
      throw ConnectError("请先启动 DeepSeek Harness，完成桌面版初始化。")
    }
    if !remove && !fm.fileExists(atPath: parent.path) {
      try fm.createDirectory(
        at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    func read() throws -> Data? {
      guard (try? fm.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw conflict }
      guard fm.fileExists(atPath: url.path) else { return nil }
      let a = try fm.attributesOfItem(atPath: url.path)
      guard a[.type] as? FileAttributeType == .typeRegular, a[.referenceCount] as? Int == 1,
        (a[.size] as? Int ?? .max) < 2_000_000
      else { throw conflict }
      return try Data(contentsOf: url)
    }
    let original = try read()
    guard var raw = String(data: original ?? Data(), encoding: .utf8) else { throw conflict }
    let args = ["mcp", "serve"]
    func entry(_ path: String) -> Wire.Object { ["command": path, "args": args] }
    if dsh {
      func block(_ path: String) throws -> String {
        var cfg = entry(path)
        cfg["transport"] = "stdio"
        cfg["serverName"] = "orbit"
        let record: Wire.Object = [
          "id": "mcp-orbit", "name": "@deepseek-ai/dsh-mcp-client", "config": cfg,
        ]
        let bytes = try JSONSerialization.data(
          withJSONObject: [record], options: [.sortedKeys, .withoutEscapingSlashes])
        return "\n# Orbit MCP begin\n- insert: " + String(decoding: bytes, as: UTF8.self)
          + "\n# Orbit MCP end\n"
      }
      if let previous, let range = raw.range(of: try block(previous)) {
        raw.removeSubrange(range)
      } else if remove {
        throw conflict
      }
      let content = raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
      if content == ["[]"] {
        var lines = raw.components(separatedBy: "\n")
        lines.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "[]" }
        raw = lines.joined(separator: "\n")
      }
      guard content == ["[]"] || (content.first?.hasPrefix("- ") ?? true),
        !content.contains("..."), !content.contains("---"),
        !raw.localizedCaseInsensitiveContains("mcp-orbit"),
        !raw.contains("Orbit MCP begin"),
        !content.contains(where: {
          $0.contains("serverName") && $0.localizedCaseInsensitiveContains("orbit")
        })
      else { throw conflict }
      if !remove { raw += try block(binary.path) } else if content.isEmpty { raw += "\n[]\n" }
    } else {
      var obj: Wire.Object = [:]
      if original != nil {
        guard let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? Wire.Object
        else { throw conflict }
        obj = parsed
      }
      guard var servers = (obj["mcpServers"] ?? Wire.Object()) as? Wire.Object else {
        throw conflict
      }
      if let current = servers["orbit"] {
        guard let previous, let actual = current as? NSDictionary,
          actual.isEqual(to: entry(previous))
        else { throw conflict }
      } else if remove {
        throw conflict
      }
      servers["orbit"] = remove ? nil : entry(binary.path)
      obj["mcpServers"] = servers
      raw =
        String(
          decoding: try JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
          as: UTF8.self) + "\n"
    }
    let bytes = Data(raw.utf8)
    guard try read() == original else { throw conflict }
    if bytes == original { return }
    let tmp = parent.appendingPathComponent(".orbit-" + UUID().uuidString)
    guard fm.createFile(atPath: tmp.path, contents: bytes, attributes: [.posixPermissions: 0o600])
    else { throw conflict }
    defer { try? fm.removeItem(at: tmp) }
    guard try read() == original else { throw conflict }
    if original == nil {
      try fm.moveItem(at: tmp, to: url)
    } else {
      guard rename(tmp.path, url.path) == 0 else { throw conflict }
    }
    guard try read() == bytes else { throw conflict }
  }
}
