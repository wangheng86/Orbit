import AppKit

// An independent --alpha-check entry point for the fixture build.
@MainActor enum AlphaCheck {
  static func snapshot(_ view: NSView, _ name: String) throws {
    view.layoutSubtreeIfNeeded()
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: image)
    try image.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: name + ".png"))
  }
  static func run(_ map: MapView) async {
    do {
      try await verify(map)
      print("PASS attribution cards, delayed hover, cancellation, cache and layout")
      exit(0)
    } catch {
      print(error)
      exit(1)
    }
  }
  static func verifyProjectMarkers(_ fixture: URL) throws {
    let fm = FileManager.default
    let dir = fixture.appendingPathComponent("test-structure")
    defer { try? fm.removeItem(at: dir) }
    for rel in [
      ".git/objects", "venv/bin", "node_modules/test", ".build", "target", "ordinary/venv/bin",
      "ordinary/node_modules",
    ] {
      try fm.createDirectory(at: dir.appendingPathComponent(rel), withIntermediateDirectories: true)
    }
    for rel in [
      ".git/HEAD", "venv/pyvenv.cfg", "package.json", "node_modules/test/index.js", "Package.swift",
      ".build/workspace-state.json", "Cargo.toml", "target/.rustc_info.json", "target/.env.local",
    ] {
      try Data([1]).write(to: dir.appendingPathComponent(rel))
    }
    let tree = try Scanner().scan(dir).root
    func result(_ rel: String) -> AppAttribution? {
      let node = rel.split(separator: "/").reduce(tree) { node, part in
        node.children.first { $0.name == part }!
      }
      return ProjectAttribution.request(for: node, path: dir.appendingPathComponent(rel).path)?
        .initial
    }
    precondition(result(".git")?.recovery == .protect)
    precondition(result("venv")?.category == .environment)
    precondition(result("node_modules/test/index.js")?.category == .packages)
    precondition(result(".build")?.recovery == .mixed)
    precondition(result("target")?.recovery == .rebuild)
    precondition(result("target/.env.local")?.recovery == .protect)
    precondition(result("ordinary/venv") == nil && result("ordinary/node_modules") == nil)
    print("PASS project boundaries and structural evidence")
  }
  static func verify(_ map: MapView) async throws {
    let fm = FileManager.default
    let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: fixture) }
    let dirs = [
      "postgresql@16", "models", "com.apple.TextEdit", "sample", "group.com.apple.reminders",
      "DerivedData", "Archives", "modules-2",
    ]
    for (i, name) in dirs.enumerated() {
      let d = fixture.appendingPathComponent(name, isDirectory: true)
      try fm.createDirectory(at: d, withIntermediateDirectories: false)
      try Data(repeating: 42, count: (dirs.count - i) * 8192).write(
        to: d.appendingPathComponent("example"))
    }
    try verifyProjectMarkers(fixture)
    let window = map.window!
    window.setContentSize(NSSize(width: 900, height: 745))
    window.appearance = NSAppearance(named: .aqua)
    let card = map.inspector
    map.start(fixture)
    while map.scanning { try await Task.sleep(nanoseconds: 10_000_000) }
    precondition(map.source == fixture)
    map.finishIntro()
    let home = NSHomeDirectory()
    // Only rebase fixture labels. No operation here mutates a represented path.
    func display(_ path: String) {
      map.clearFocus()
      map.source = URL(fileURLWithPath: path, isDirectory: true)
      map.panel.show()
      window.contentView!.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
    }
    func inspect(_ n: Int) {
      precondition(map.rankedNode(n)?.name == dirs[n])
      map.panel.rows.inspect(n, immediate: true)
      precondition(card.visible && map.bounds.contains(card.frame))
    }
    func settle() async throws {
      for _ in 0..<300 where card.attribution?.basis == .pending {
        try await Task.sleep(nanoseconds: 30_000_000)
      }
      precondition(card.attribution?.basis != .pending)
    }
    display("/opt/homebrew/var")
    inspect(0)
    precondition(card.attribution?.category == .database && !card.hasAttributionIndex)
    precondition((card.accessibilityValue() as? String)?.contains("PostgreSQL") == true)
    try await Task.sleep(nanoseconds: 180_000_000)
    precondition(card.attribution?.recovery == .protect)
    precondition((card.accessibilityValue() as? String)?.contains("先备份") == true)
    try snapshot(card, "database")
    try snapshot(window.contentView!, "ranking")
    inspect(3)
    precondition(card.attribution == nil)
    display(home + "/Library/Developer/Xcode")
    inspect(5)
    precondition(card.attribution?.recovery == .rebuild)
    try snapshot(card, "build")
    inspect(6)
    precondition(card.attribution?.recovery == .protect)
    try snapshot(card, "archive")
    window.appearance = NSAppearance(named: .darkAqua)
    display(home + "/.gradle/caches")
    inspect(7)
    precondition(card.attribution?.recovery == .download)
    try snapshot(card, "download")
    display(home + "/.lmstudio")
    let n = map.rankedNode(1)!
    map.hover = n
    let point = NSPoint(x: map.bounds.maxX - 52, y: map.bounds.minY + 36)
    card.request(n, at: point, in: map)
    precondition(!card.visible && !card.hasAttributionIndex)
    try await Task.sleep(nanoseconds: 440_000_000)
    precondition(card.onChart && card.visible && !card.frame.contains(point))
    precondition(card.attribution?.category == .models && !card.hasAttributionIndex)
    try snapshot(card, "models")
    display(home + "/Library/Containers")
    map.panel.rows.inspect(2)
    map.clearFocus()
    try await Task.sleep(nanoseconds: 400_000_000)
    precondition(!card.visible && !card.hasAttributionIndex)
    inspect(2)
    let frame = card.frame
    precondition(card.hasAttributionIndex && card.attribution?.basis == .pending)
    try await settle()
    precondition(card.frame == frame && card.attribution?.basis == .sandbox)
    try snapshot(card, "sandbox")
    display(home + "/Library/Group Containers")
    inspect(4)
    try await Task.sleep(nanoseconds: 50_000_000)
    display(home + "/.lmstudio")
    inspect(1)
    try await Task.sleep(nanoseconds: 120_000_000)
    precondition(card.attribution?.category == .models)
    window.appearance = NSAppearance(named: .aqua)
    display(home + "/Library/Group Containers")
    inspect(4)
    try await settle()
    precondition(card.attribution?.basis == .group)
    try snapshot(card, "shared")
    display(fixture.path)
    inspect(3)
    precondition(card.attribution == nil)
    map.clearFocus()
  }
}
