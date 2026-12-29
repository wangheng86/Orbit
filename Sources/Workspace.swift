import AppKit

// Only carry appearance and scan preferences forward. Never migrate grants.
enum Preferences {
  static let testing = CommandLine.arguments.contains("--check")
  static let store: UserDefaults = {
    #if ORBIT_TEST
      if CommandLine.arguments.contains("--alpha-check") {
        return UserDefaults(suiteName: "Orbit.AlphaCheck." + UUID().uuidString)!
      }
    #endif
    if testing { return UserDefaults(suiteName: "Orbit.Check." + UUID().uuidString)! }
    let d = UserDefaults.standard
    migrate(d, from: d.persistentDomain(forName: "local.orbit.diskprototype") ?? [:])
    return d
  }()
  static func migrate(_ d: UserDefaults, from old: [String: Any]) {
    if d.integer(forKey: "OrbitSchema") < 2 {
      for key in [
        "OrbitAppearance", "OrbitChartTheme", "OrbitTimeMetric", "OrbitRankWidth",
        "scanProtectedLocations",
      ] {
        if d.object(forKey: key) == nil, let value = old[key] { d.set(value, forKey: key) }
      }
      d.set(2, forKey: "OrbitSchema")
    }
  }
  static var configured: Bool { store.bool(forKey: "OrbitEnabled") && !testing }
  static var external: Bool { configured && store.bool(forKey: "OrbitMCP") }
}

struct Assistant: Equatable {
  let name: String
  let bundle: String
  let commands: [String]
  let embedded: String?
  let link: String
  static let catalog = [
    Assistant(
      name: "LM Studio", bundle: "LM Studio", commands: ["lms"], embedded: nil,
      link: "https://lmstudio.ai/"),
    Assistant(
      name: "Claude Code", bundle: "Claude", commands: ["claude"], embedded: nil,
      link: "https://code.claude.com/docs/en/setup"),
    Assistant(
      name: "DeepSeek Harness", bundle: "DeepSeek Harness", commands: ["dsh"],
      embedded: "Contents/Resources/runtime/cli/bin/dsh",
      link: "https://github.com/deepseek-ai/deepseek-harness"),
    Assistant(
      name: "Codex", bundle: "ChatGPT", commands: ["codex"],
      embedded: "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
      link: "https://developers.openai.com/codex/cli/"),
    Assistant(
      name: "WorkBuddy Code", bundle: "WorkBuddy", commands: ["codebuddy", "cbc"], embedded: nil,
      link: "https://cloud.tencent.com.cn/document/product/1831/137021"),
  ]
  struct Match {
    let product: Assistant
    var applications: [URL] = []
    var commands: [URL] = []
    var found: Bool { !applications.isEmpty || !commands.isEmpty }
  }
  static func discover(
    home: URL = FileManager.default.homeDirectoryForCurrentUser, paths: [String]? = nil,
    apps: [URL]? = nil
  ) -> [Match] {
    // Do not run a login shell, execute a candidate or enumerate unrelated software.
    let fm = FileManager.default
    let bins =
      paths
      ?? ([".local/bin", ".npm-global/bin", ".bun/bin", ".lmstudio/bin"].map {
        home.appendingPathComponent($0).path
      } + ["/opt/homebrew/bin", "/usr/local/bin"]
        + (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":"))
    let roots =
      apps ?? [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
    return catalog.map { product in
      var match = Match(product: product)
      var seen = Set<String>()
      func add(_ url: URL) {
        var dir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &dir), !dir.boolValue,
          fm.isExecutableFile(atPath: url.path),
          seen.insert(url.resolvingSymlinksInPath().path).inserted
        else { return }
        match.commands.append(url)
      }
      for base in roots {
        let names = product.name == "Codex" ? ["ChatGPT", "Codex"] : [product.bundle]
        for name in names {
          let app = base.appendingPathComponent(name + ".app")
          if fm.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path) {
            match.applications.append(app)
            if let embedded = product.embedded { add(app.appendingPathComponent(embedded)) }
          }
        }
      }
      for bin in bins where bin.hasPrefix("/") && !bin.hasPrefix("/Volumes/") {
        for command in product.commands {
          add(URL(fileURLWithPath: bin).appendingPathComponent(command))
        }
      }
      return match
    }
  }
}

@MainActor final class Workspace {
  unowned let map: MapView
  let preferences = Preferences.store
  private(set) var scanID = UUID()
  private(set) var completed: Date?
  private(set) var coverage = ""
  private(set) var calls: [String] = []
  private(set) var matches: [Assistant.Match] = []
  private var discovery: UUID?
  var paused = false
  var enabled: Bool { Preferences.configured && !paused }
  lazy var settings = OrbitSettings(self)
  lazy var questions = QuestionPanel(self)
  lazy var suggestions = SuggestionInbox(self)
  lazy var sharing = Sharing(self)
  lazy var installer = Integration(self)
  init(_ map: MapView) { self.map = map }
  func discover() {
    guard discovery == nil else { return }
    let id = UUID()
    discovery = id
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let result = Assistant.discover()
      DispatchQueue.main.async { [weak self] in
        guard let self, self.discovery == id else { return }
        self.matches = result
        self.map.divider?.chat?.refreshChat()
        self.discovery = nil
        self.settings.refreshIfVisible()
      }
    }
  }
  func record(_ action: String) {
    calls.append(Date().formatted(date: .omitted, time: .standard) + "   " + action)
    if calls.count > 100 { calls.removeFirst(calls.count - 100) }
  }
  func clearActivity() { calls.removeAll() }
  func didScan(_ snapshot: Snapshot) {
    scanID = UUID()
    completed = map.recent.scanDate
    coverage = snapshot.stats.summary + " · 主动跳过 \(snapshot.stats.excluded)"
    suggestions.clear()
    sharing.scanCompleted()
    questions.invalidate()
    settings.refreshIfVisible()
  }
  func reconfigure() {
    if enabled && Preferences.external {
      sharing.revokeAll()
      sharing.start()
    } else {
      sharing.stop()
    }
    if !enabled {
      settings.cancelCheck()
      settings.verified = nil
      settings.message = ""
      suggestions.clear()
    }
    questions.reset()
    settings.refreshIfVisible()
  }
  func disconnect() {
    paused = true
    reconfigure()
  }
  func ask(_ node: Node? = nil) {
    guard !map.panel.cleaning, map.window?.attachedSheet == nil, !map.scanning else { return }
    guard map.source != nil else {
      settings.show(3)
      return
    }
    if node == nil, let chat = map.divider?.chat {
      chat.reveal()
      return
    }
    let targets: [Node]
    if let node {
      targets = [node]
    } else if map.panel.reviewing {
      let row = map.panel.review.table.selectedRow
      guard map.panel.pending.entries.indices.contains(row) else { return }
      targets = [map.panel.pending.entries[row].node]
    } else if map.panel.tally.hasItems {
      targets = map.panel.tally.rows.prefix(2).compactMap(map.rankedNode)
    } else {
      targets = [
        map.rankedNode(map.panel.rows.selectedRow) ?? map.inspector.item ?? map.current
      ]
    }
    guard let first = targets.first, map.root.contains(first) else { return }
    let multi = targets.count > 1
    questions.present(
      first, total: multi ? map.panel.tally.amount : first.size,
      count: multi ? map.panel.tally.rows.count : 1)
    if matches.isEmpty { discover() }
  }
}

extension MapView {
  @objc func orbitSettings() { workspace.settings.show(3) }
  @objc func askOrbit() { workspace.ask() }
}
