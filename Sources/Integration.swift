import AppKit

struct ConnectError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
struct Registration {
  let binary: URL
  let home: URL
  let environment: [String: String]
  var link: URL { home.appendingPathComponent(".local/bin/orbit") }
  var entry: String {
    let server: [String: Any] = ["command": binary.path, "args": ["mcp", "serve"]]
    let data = try! JSONSerialization.data(
      withJSONObject: ["mcpServers": ["orbit": server]],
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }
  func linkTarget() -> String? {
    try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
  }
  func linkCLI(remove: Bool, previous: String?) throws {
    let fm = FileManager.default
    if let target = linkTarget() {
      guard target == binary.path || target == previous else {
        throw ConnectError("发现其他程序的链接，已保留。")
      }
      if remove {
        try fm.removeItem(at: link)
        return
      }
      if target == binary.path { return }
      let tmp = link.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
      try fm.createSymbolicLink(at: tmp, withDestinationURL: binary)
      defer { try? fm.removeItem(at: tmp) }
      guard linkTarget() == target, rename(tmp.path, link.path) == 0 else {
        throw ConnectError("原链接已改变，请重新检查。")
      }
    } else if !remove {
      try fm.createDirectory(
        at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.createSymbolicLink(at: link, withDestinationURL: binary)
    } else {
      throw ConnectError("没有可移除的 Orbit 链接。")
    }
  }
  func run(_ executable: URL, _ args: [String]) throws -> Data {
    let process = Process()
    let out = Pipe()
    process.executableURL = executable
    process.arguments = args
    process.environment = environment
    process.currentDirectoryURL = home
    process.standardInput = FileHandle.nullDevice
    process.standardError = out
    process.standardOutput = out
    do { try process.run() } catch { throw ConnectError("无法启动所选程序，请重新定位或修复。") }
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
    defer { timeout.cancel() }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      if args.starts(with: ["mcp", "get"]),
        String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
          == "Error: No MCP server named 'orbit' found."
      {
        return Data()
      }
      throw ConnectError("客户端未正常完成。未覆盖现有配置，请检查版本与路径。")
    }
    return data
  }
  func codex(_ exe: URL, remove: Bool, owned: Data?) throws -> Data? {
    func command(_ data: Data) -> String? {
      guard let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let t = item["transport"] as? [String: Any]
      else { return nil }
      return t["command"] as? String
    }
    func read() throws -> Data {
      let data = try run(exe, ["mcp", "get", "orbit", "--json"])
      if data.isEmpty { return data }
      guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let transport = obj["transport"] as? [String: Any],
        transport["args"] as? [String] == ["mcp", "serve"],
        transport["command"] is String,
        (transport["env"] as? [String: Any] ?? [:]).isEmpty
      else { throw ConnectError("同名配置属其他程序或已改变，已保留。") }
      return try JSONSerialization.data(withJSONObject: obj, options: .sortedKeys)
    }
    let old = try read()
    if remove {
      guard !old.isEmpty, old == owned else { throw ConnectError("无法确认配置归属，未移除。") }
      _ = try run(exe, ["mcp", "remove", "orbit"])
      guard try read().isEmpty else { throw ConnectError("请检查 Codex 中的 Orbit 配置。") }
      return nil
    }
    if !old.isEmpty {
      guard old == owned else { throw ConnectError("同名服务已存在，未接管外部注册。") }
      if command(old) == binary.path { return old }
      guard try read() == old else { throw ConnectError("注册项已变化，请重新核对。") }
    }
    _ = try run(exe, ["mcp", "add", "orbit", "--", binary.path, "mcp", "serve"])
    let verified = try read()
    guard !verified.isEmpty, command(verified) == binary.path else {
      throw ConnectError("注册后未找到服务，请检查 Codex。")
    }
    return verified
  }
}

@MainActor final class Integration {
  unowned let workspace: Workspace
  let registration: Registration
  var message = ""
  var busy = false
  init(_ workspace: Workspace) {
    self.workspace = workspace
    let home = FileManager.default.homeDirectoryForCurrentUser
    var env = [
      "HOME": home.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin",
      "TMPDIR": NSTemporaryDirectory(),
    ]
    if let location = ProcessInfo.processInfo.environment["CODEX_HOME"], location.hasPrefix("/") {
      env["CODEX_HOME"] = location
    }
    registration = Registration(
      binary: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/orbit-cli"), home: home,
      environment: env)
  }
  func copyConfig() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(registration.entry, forType: .string)
    message = "已复制通用 MCP 配置"
    workspace.settings.refreshIfVisible()
  }
  func link(_ remove: Bool) {
    let d = workspace.preferences
    do {
      try registration.linkCLI(remove: remove, previous: d.string(forKey: "OrbitLink"))
      d.set(remove ? nil : registration.binary.path, forKey: "OrbitLink")
      message = remove ? "已移除命令行链接" : "已建立链接。终端需要将 ~/.local/bin 加入 PATH。"
    } catch { message = error.localizedDescription }
    workspace.settings.refreshIfVisible()
  }
  func run(_ exe: URL, action: String, quick: Bool = false) {
    guard !busy else { return }
    busy = true
    message = "正在检查…"
    let d = workspace.preferences
    let reg = registration
    let old = d.data(forKey: "OrbitRegistration")
    workspace.settings.refreshIfVisible()
    DispatchQueue.global(qos: .utility).async {
      let result = Result { () throws -> (String, Data?) in
        if action == "test" {
          let data = try reg.run(reg.binary, ["status", "--json"])
          guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            obj["version"] as? Int == Wire.version
          else { throw ConnectError("桥接程序不可用") }
          return ("签名桥接与协议正常。此测试未授权任何数据。", nil)
        }
        if action == "version" {
          let data = try reg.run(exe, ["--version"])
          return ("版本检查 · " + String(String(decoding: data, as: UTF8.self).prefix(80)), nil)
        }
        if quick {
          try AgentSession.checked(
            exe, rule: #"identifier "codex" and certificate leaf[subject.OU] = "2DC432GLL2""#)
        }
        let receipt = try reg.codex(exe, remove: action == "remove", owned: old)
        return (receipt == nil ? "已移除 Codex 注册" : "已注册，请在 Codex 重新加载 MCP 服务。", receipt)
      }
      DispatchQueue.main.async {
        self.busy = false
        switch result {
        case .success(let value):
          self.message = value.0
          if action == "add" || action == "remove" {
            self.workspace.preferences.set(value.1, forKey: "OrbitRegistration")
            if action == "add" && quick { self.workspace.settings.enableAccess() }
            if action == "remove" { self.workspace.sharing.revokeAll() }
          }
        case .failure(let error): self.message = error.localizedDescription
        }
        self.workspace.settings.refreshIfVisible()
      }
    }
  }
}
