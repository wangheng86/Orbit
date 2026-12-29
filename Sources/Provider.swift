import AppKit
import Security

struct Provider: Codable, Equatable {
  var id = UUID().uuidString
  var name: String
  var base: String
  var model: String
  var agent: String?
  var hasKey = false
  // Optional for compatibility with Alpha's endpoint-based profiles.
  var managedByAssistant: Bool?
  var native: Bool { managedByAssistant == true }
  var title: String { native ? name + " · 默认模型" : name + " · " + model }
  var destination: String { native ? name + " 使用自己的登录状态、模型和服务，可能联网并保留记录。" : base }
  static func assistant(_ name: String) -> Provider {
    var p = Provider(name: name, base: "", model: "", agent: name)
    p.managedByAssistant = true
    return p
  }
  var local: Bool { URL(string: base)?.host == "127.0.0.1" }
  static var saved: [Provider] {
    get {
      guard let data = Preferences.store.data(forKey: "OrbitServices") else { return [] }
      return (try? JSONDecoder().decode([Provider].self, from: data)) ?? []
    }
    set { Preferences.store.set(try? JSONEncoder().encode(newValue), forKey: "OrbitServices") }
  }
  static var current: Provider? {
    saved.first { $0.id == Preferences.store.string(forKey: "OrbitDefaultService") } ?? saved.first
  }
  static func remove(_ item: Provider) {
    if item.hasKey { SecItemDelete(item.keyQuery as CFDictionary) }
    saved.removeAll { $0.id == item.id }
  }
  private var keyQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "local.orbit.alpha.inference", kSecAttrAccount as String: id,
    ]
  }
  func token() throws -> String? {
    guard hasKey else { return nil }
    var query = keyQuery
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { throw ConnectError("无法从钥匙串读取凭据。") }
    return String(decoding: data, as: UTF8.self)
  }
  mutating func storeKey(_ value: String) throws {
    guard !value.isEmpty else { return }
    let attrs = [kSecValueData as String: Data(value.utf8)]
    var result = SecItemUpdate(keyQuery as CFDictionary, attrs as CFDictionary)
    if result == errSecItemNotFound {
      result = SecItemAdd(keyQuery.merging(attrs) { _, b in b } as CFDictionary, nil)
    }
    guard result == errSecSuccess else { throw ConnectError("无法保存到钥匙串。") }
    hasKey = true
  }
  func validate() throws -> URL {
    guard let parts = URLComponents(string: base), let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
      parts.scheme == "https" || (parts.scheme == "http" && host == "127.0.0.1"),
      let url = parts.url, !name.isEmpty, !model.isEmpty, model.count < 240
    else { throw ConnectError("请输入名称、模型 ID 和有效的 HTTPS 地址。本地 HTTP 只允许 127.0.0.1。") }
    return url.appendingPathComponent("chat/completions")
  }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

enum TextInference {
  static func generate(
    _ service: Provider, prompt: String, chunk: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    let endpoint = try service.validate()
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 300
    config.timeoutIntervalForResource = 360
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let key = try service.token() {
      req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: [
      "model": service.model, "stream": true, "messages": [["role": "user", "content": prompt]],
      "max_tokens": 4096,
    ])
    let (bytes, response) = try await session.bytes(for: req)
    guard let http = response as? HTTPURLResponse else { throw ConnectError("没有收到有效响应。") }
    switch http.statusCode {
    case 200: break
    case 401, 403: throw ConnectError("服务拒绝访问，请检查凭据或账号权限。")
    case 402, 429: throw ConnectError("服务额度不足或调用过于频繁，请稍后再试。")
    default: throw ConnectError("模型服务返回 HTTP \(http.statusCode)，请检查地址与模型 ID。")
    }
    var text = ""
    var ended = false
    var count = 0
    for try await raw in bytes.lines {
      try Task.checkCancellation()
      count += raw.utf8.count
      guard count < 16_777_216 else { throw ConnectError("响应超过限制。") }
      let line =
        raw.hasPrefix("data:") ? String(raw.dropFirst(5)).trimmingCharacters(in: .whitespaces) : raw
      if line == "[DONE]" {
        ended = true
        break
      }
      guard line.first == "{" else { continue }
      let part = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? Wire.Object
      guard let choice = (part?["choices"] as? [Wire.Object])?.first else {
        if part?["error"] != nil { throw ConnectError("模型未能生成回答。") }
        continue
      }
      let body = (choice["delta"] ?? choice["message"]) as? Wire.Object
      if body?["tool_calls"] != nil || body?["function_call"] != nil {
        throw ConnectError("已拒绝工具请求。")
      }
      if let content = body?["content"] as? String, !content.isEmpty {
        text += content
        guard text.utf8.count <= 65536 else { throw ConnectError("回答过长。") }
        chunk(content)
      }
      if let reason = choice["finish_reason"] as? String {
        guard reason == "stop" else { throw ConnectError("回答被截断或包含不受支持的操作。") }
        ended = true
      }
    }
    guard ended, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw ConnectError("服务没有返回完整正文，请检查模型或输出限制。")
    }
    return text
  }
  static func ask(
    _ provider: Provider, _ prompt: String, session: AgentSession = AgentSession(),
    chunk: @escaping @Sendable (String) -> Void
  ) async throws -> String {
    if provider.native {
      guard let agent = provider.agent,
        ["Codex", "DeepSeek Harness", "WorkBuddy Code"].contains(agent)
      else {
        throw ConnectError("此助手尚不支持隔离问答。")
      }
      return try await session.answer(agent, provider, prompt, chunk: chunk)
    }
    if let agent = provider.agent {
      return try await session.answer(agent, provider, prompt, chunk: chunk)
    }
    return try await generate(provider, prompt: prompt, chunk: chunk)
  }
}

extension OrbitSettings {
  func activate(_ profile: Provider) {
    cancelCheck()
    expandChoices = false
    verified = nil
    w.preferences.set(profile.id, forKey: "OrbitDefaultService")
    w.preferences.set(profile.model, forKey: "OrbitModel")
    w.questions.switchProvider(profile)
    render()
  }
  func configure(_ existing: Provider?, match: Assistant.Match? = nil) {
    let a = NSAlert()
    a.messageText = existing == nil ? "添加问答服务" : "编辑问答服务"
    let agent = existing?.agent ?? (match?.product.name == "LM Studio" ? nil : match?.product.name)
    a.informativeText =
      (agent.map { $0 + " 作为受限客户端，由下方模型执行推理，不使用厂商订阅。" } ?? "使用兼容 Chat Completions 的模型服务。")
      + "\n保存并启用问答。仅在你发送时传递预览内容，远端服务可能收费和保留记录。"
    let form = NSStackView()
    form.orientation = .vertical
    form.alignment = .leading
    form.spacing = 9
    func field(_ label: String, _ value: String, _ secret: Bool = false) -> NSTextField {
      let line = NSTextField(labelWithString: label)
      line.font = .systemFont(ofSize: 12)
      let control: NSTextField = secret ? NSSecureTextField(frame: .zero) : NSTextField()
      control.stringValue = value
      control.setAccessibilityLabel(label)
      control.widthAnchor.constraint(equalToConstant: 375).isActive = true
      form.addArrangedSubview(line)
      form.addArrangedSubview(control)
      return control
    }
    let title = field("显示名称", existing?.name ?? match?.product.name ?? "本地模型")
    let url = field("服务地址 · 包含 /v1", existing?.base ?? "http://127.0.0.1:1234/v1")
    let model = field("模型 ID", existing?.model ?? "")
    let key = field("API 密钥 · 可选，留空沿用同一地址的现有密钥", "", true)
    let fetch = NSButton(title: "读取本机已加载模型", target: nil, action: nil)
    let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    picker.widthAnchor.constraint(equalToConstant: 180).isActive = true
    picker.isHidden = true
    let pick = Click { _ in model.stringValue = picker.titleOfSelectedItem ?? "" }
    picker.target = pick
    picker.action = #selector(Click.invoke(_:))
    let read = Click { _ in
      guard url.stringValue == "http://127.0.0.1:1234/v1" else {
        fetch.title = "仅限本机 LM Studio"
        return
      }
      fetch.isEnabled = false
      Task {
        defer { fetch.isEnabled = true }
        do {
          let session = URLSession(
            configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
          defer { session.invalidateAndCancel() }
          let (data, _) = try await session.data(
            from: URL(string: "http://127.0.0.1:1234/api/v1/models")!)
          let object = try JSONSerialization.jsonObject(with: data) as? Wire.Object
          let names = (object?["models"] as? [Wire.Object] ?? []).flatMap {
            ($0["loaded_instances"] as? [Wire.Object] ?? []).compactMap { $0["id"] as? String }
          }
          picker.removeAllItems()
          picker.addItems(withTitles: names)
          picker.isHidden = names.isEmpty
          fetch.title = names.isEmpty ? "未加载模型" : "重新读取"
          if let first = names.first { model.stringValue = first }
        } catch { fetch.title = "无法连接，请重试" }
      }
    }
    fetch.target = read
    fetch.action = #selector(Click.invoke(_:))
    form.addArrangedSubview(NSStackView(views: [fetch, picker]))
    form.frame = R(origin: .zero, size: form.fittingSize)
    a.accessoryView = form
    a.addButton(withTitle: "保存并启用")
    a.addButton(withTitle: "取消")
    a.beginSheetModal(for: window) { [unowned self] r in
      withExtendedLifetime([pick, read]) {}
      guard r == .alertFirstButtonReturn else { return }
      var profile = Provider(
        name: title.stringValue.trimmingCharacters(in: .whitespaces),
        base: url.stringValue.trimmingCharacters(in: .whitespaces),
        model: model.stringValue.trimmingCharacters(in: .whitespaces), agent: agent)
      if let existing, existing.base == profile.base {
        profile.id = existing.id
        profile.hasKey = existing.hasKey
      }
      do {
        _ = try profile.validate()
        try profile.storeKey(key.stringValue)
        if let existing, existing.id != profile.id { Provider.remove(existing) }
        var items = Provider.saved
        items.removeAll { $0.id == profile.id }
        items.append(profile)
        Provider.saved = items
        use(profile)
      } catch {
        message = error.localizedDescription
        render()
      }
    }
  }
}
