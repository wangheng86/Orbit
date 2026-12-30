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
  static func verify(_ map: MapView) async throws {
    let fm = FileManager.default
    let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: fixture) }
    let dirs = [
      "postgresql@16", "models", "com.apple.TextEdit", "sample", "group.com.apple.reminders",
    ]
    for (i, name) in dirs.enumerated() {
      let d = fixture.appendingPathComponent(name, isDirectory: true)
      try fm.createDirectory(at: d, withIntermediateDirectories: false)
      try Data(repeating: 42, count: (dirs.count - i) * 8192).write(
        to: d.appendingPathComponent("example"))
    }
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
    try snapshot(card, "database")
    try snapshot(window.contentView!, "ranking")
    inspect(3)
    precondition(card.attribution == nil)
    window.appearance = NSAppearance(named: .darkAqua)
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
