import AppKit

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
      if CommandLine.arguments.contains("--live") {
        try await live(map)
        exit(0)
      }
      try await verify(map)
      print("PASS application space window")
      exit(0)
    } catch {
      print(error)
      exit(1)
    }
  }
  static func live(_ map: MapView) async throws {
    let window = map.window!
    // Orbit exits when its last visible window is ordered out. Keep this test
    // window alive while scanning without displaying any actual volume data.
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    let limited = CommandLine.arguments.contains("--limited")
    map.limited = limited
    map.start(URL(fileURLWithPath: "/System/Volumes/Data"))
    while map.scanning { try await Task.sleep(nanoseconds: 5_000_000) }
    map.finishIntro()
    let bar = map.recent
    precondition(
      map.lastScope == limited && bar.overview == nil && !map.inspector.hasAttributionIndex)
    let start = ProcessInfo.processInfo.systemUptime
    bar.showApplications()
    let panel = bar.overview!
    try await wait { panel.report != nil }
    panel.sheet.contentView?.layoutSubtreeIfNeeded()
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    let result = panel.report!
    precondition(panel.apps.numberOfRows == result.products.count && result.total == map.root.size)
    precondition(!result.products.isEmpty && !panel.locations.isEmpty)
    let target = panel.locations[0]
    panel.close()
    try await wait { window.attachedSheet == nil }
    let begin = ProcessInfo.processInfo.systemUptime
    bar.showApplications()
    precondition(panel.report != nil && panel.locations[0].route == target.route)
    panel.sheet.contentView?.layoutSubtreeIfNeeded()
    let cached = ProcessInfo.processInfo.systemUptime - begin
    panel.openLocation()
    try await wait { window.attachedSheet == nil }
    let route = target.folder ? target.route : Array(target.route.dropLast())
    precondition(map.current.path.dropFirst().map(\.rank) == route)
    print(
      "PASS live AppKit limited", limited, "first seconds", elapsed, "cached ms", cached * 1000,
      "rows", panel.apps.numberOfRows, "assigned", result.assigned, "shared", result.shared,
      "other", result.other)
  }
  static func verifyIdentities(_ root: URL) async throws {
    let dir = root.appendingPathComponent("test-identities", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for path in [
      "Applications/Editor.app/Contents/executable",
      "Users/fixture/Library/Containers/test.helper/Data/file",
      "Users/fixture/Library/Application Support/Editor/guess",
      "Users/fixture/Library/Preferences/test.editor.plist",
      "Users/fixture/Library/Group Containers/team.group/shared",
      "Applications/One/Viewer.app/executable", "Applications/Two/Viewer.app/executable",
      "opt/homebrew/var/postgresql@16/base/file",
    ] {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(repeating: 3, count: 8192).write(to: url)
    }
    let scan = try Scanner().scan(dir)
    let catalog = AttributionIndex(
      load: {
        [
          .init(
            path: "/Applications/Editor.app", identifier: "test.editor", name: "Editor",
            component: false),
          .init(
            path: "/Applications/Editor.app/Contents/Helpers/Plugin.app", identifier: "test.helper",
            name: "Plugin", component: true),
          .init(
            path: "/Applications/One/Viewer.app", identifier: "test.one", name: "Viewer",
            component: false),
          .init(
            path: "/Applications/Two/Viewer.app", identifier: "test.two", name: "Viewer",
            component: false),
        ]
      }, read: { _ in .init(sandbox: true, groups: ["team.group"]) })
    let frozen = FrozenRoot(
      entry: scan.root.entry, store: scan.root.storage!, title: scan.root.name)
    let report = try await ApplicationSpace.build(
      frozen, source: "/System/Volumes/Data", index: catalog, home: "/Users/fixture")
    precondition(report.products.first { $0.name == "Editor" }?.size == 3 * 8192)
    precondition(
      report.products.first { $0.name == "Editor" }?.locations.contains { $0.info.component }
        == true)
    precondition(report.products.filter { $0.name.hasPrefix("Viewer") }.count == 2)
    precondition(report.products.contains { $0.name == "PostgreSQL" })
    precondition(report.shared == 8192 && report.other == 8192 && report.assigned == 6 * 8192)
    print(
      "PASS helper containment, duplicate app names, exact preferences, package, shared and weak matches"
    )
  }
  static func wait(_ ready: () -> Bool) async throws {
    for _ in 0..<900 {
      if ready() { return }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    throw NSError(domain: "ApplicationSpace.Timeout", code: 1)
  }
  static func verify(_ map: MapView) async throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temp) }
    let root = temp.appendingPathComponent("应用数据示例", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    let window = map.window!
    try await verifyIdentities(root)
    window.setContentSize(NSSize(width: 900, height: 745))
    window.appearance = NSAppearance(named: .aqua)
    func write(_ path: String, _ units: Int) throws {
      let file = root.appendingPathComponent(path)
      try fm.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(repeating: 0xAB, count: units * 8192).write(to: file)
    }
    let xcode = "Library/Developer/Xcode/"
    let code = "Library/Application Support/Code/"
    for (path, size) in [
      (xcode + "DerivedData/Project/Build/first", 320),
      (xcode + "DerivedData/Project/SourcePackages/source", 90),
      (xcode + "DerivedData/Project/Build/secret.sqlite", 21),
      (xcode + "Archives/2026/App.xcarchive/app", 215),
      (xcode + "UserData/snippets", 10), ("Library/Caches/com.apple.dt.Xcode/session", 30),
      (code + "GPUCache/data", 35), (code + "User/History/saved", 25),
      (".lmstudio/models/oss/test.gguf", 410),
      (".codex/sessions/session", 215), (".codex/auth.json", 1),
      (".gradle/caches/modules-2/dist", 115),
      (".cache/huggingface/hub/model", 50), ("Dev/package.json", 1),
      ("Dev/node_modules/module/one", 83),
      ("示例服务/versions/1/bin/start", 1), ("示例服务/versions/1/bin/stop", 1),
      ("示例服务/versions/2/bin/start", 1), ("示例服务/versions/2/bin/stop", 1),
      ("示例服务/storage/state.sqlite", 101), ("示例服务/storage/batch.parquet", 57),
      ("示例服务/backups/archive.zip", 32), ("示例服务/logs/run.log", 8),
      ("Docs/node_modules/readme", 41), ("Docs/unrelated", 280),
      ("Photos/A.photoslibrary/originals/file", 55),
      ("Library/Group Containers/group.com.apple.reminders/one", 10),
      ("Library/Containers/com.apple.TextEdit/Data/Library/Caches/cache", 3),
    ] { try write(path, size) }
    try fm.linkItem(
      at: root.appendingPathComponent("Dev/node_modules/module/one"),
      to: root.appendingPathComponent("Dev/node_modules/module/two"))
    map.start(root)
    try await wait { !map.scanning }
    map.finishIntro()
    let bar = map.recent
    precondition(bar.overview == nil && !bar.applications.isHidden && bar.applications.isEnabled)
    let frame = map.frame
    try snapshot(window.contentView!, "entry")
    // Rebase display paths only, without changing the immutable scan or writing user files.
    map.source = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let service = map.root.children.first { $0.name == "示例服务" }!
    let storage = service.children.first { $0.name == "storage" }!
    let db = storage.children.first { $0.name == "state.sqlite" }!
    let preview = ProjectBindings.card(db, path: map.diskURL(db)!.path, map: map, fallback: nil)
    precondition(
      preview?.basis == .deployment && preview?.category == .dbFile
        && preview?.products == [service.name])
    precondition(bar.overview == nil && !map.inspector.hasAttributionIndex)
    bar.showApplications()
    let panel = bar.overview!
    precondition(panel.report == nil)
    panel.close()
    try await wait { window.attachedSheet == nil }
    precondition(panel.report == nil)
    bar.showApplications()
    try await wait { panel.report != nil }
    precondition(panel.sheet.sheetParent === window && map.frame == frame)
    let result = panel.report!
    precondition(
      result.total == map.root.size
        && result.totals.values.reduce(0, +) == result.total)
    precondition(result.shared == 10 * 8192 && result.other == (280 + 41) * 8192)
    precondition(
      result.products.first?.name == "Xcode" && result.products.first?.size == 686 * 8192)
    precondition(
      result.products.first { $0.name == "Dev" && $0.domain == .project }?.size == 84 * 8192)
    precondition(
      panel.locations.contains {
        $0.path.hasSuffix("secret.sqlite") && $0.info.recovery == .protect
      })
    precondition(
      panel.locations.contains { $0.path.hasSuffix("SourcePackages") && $0.info.recovery == .mixed }
    )
    precondition(
      panel.locations.contains { $0.path.hasSuffix("DerivedData") && $0.size == 320 * 8192 })
    try await Task.sleep(nanoseconds: 180_000_000)
    try snapshot(panel.sheet.contentView!, "overview")
    precondition(panel.apps.tableColumns[0].width > 190 && panel.detail.tableColumns[0].width > 450)
    panel.types.selectItem(at: 1)
    panel.filterType()
    precondition(Set(panel.locations.map { $0.info.category }).count == 1)
    precondition(panel.recovery.numberOfItems == 3)
    panel.recovery.selectItem(at: 2)
    panel.filterRecovery()
    precondition(panel.locations.count == 1 && panel.locations[0].info.recovery == .protect)
    try snapshot(panel.sheet.contentView!, "filtered")
    panel.domains.selectedSegment = 2
    panel.refreshSearch()
    precondition(panel.products.count == 2 && panel.products.first?.name == service.name)
    let after = ProjectBindings.card(db, path: map.diskURL(db)!.path, map: map, fallback: nil)
    precondition(after == preview)
    try snapshot(panel.sheet.contentView!, "projects")
    panel.domains.selectedSegment = 5
    panel.refreshSearch()
    precondition(panel.products.count == 1 && panel.products.first?.name == "Docs")
    try snapshot(panel.sheet.contentView!, "unknown")
    precondition(ProjectBindings.load().isEmpty)
    let folder = map.root.children.first { $0.name == "Docs" }!
    precondition(
      map.panel.actions(for: folder).items.contains {
        $0.action == #selector(RankPanel.editAssociation(_:))
      })
    panel.editAssociation()
    try await wait { panel.sheet.attachedSheet != nil }
    let modal = panel.sheet.attachedSheet!
    try await Task.sleep(nanoseconds: 250_000_000)
    modal.displayIfNeeded()
    try snapshot(modal.contentView!, "binding")
    panel.sheet.endSheet(modal, returnCode: .alertFirstButtonReturn)
    try await wait { panel.report?.manual == (280 + 41) * 8192 }
    precondition(panel.products.isEmpty && ProjectBindings.load().count == 1)
    let card = ProjectBindings.card(
      folder, path: map.diskURL(folder)!.path, map: map, fallback: nil)
    precondition(card?.basis == .manual && card?.products == ["Docs"])
    panel.domains.selectedSegment = 2
    panel.refreshSearch()
    precondition(panel.products.first?.name == "Docs")
    try snapshot(panel.sheet.contentView!, "manual")
    panel.editAssociation()
    try await wait { panel.sheet.attachedSheet != nil }
    panel.sheet.endSheet(panel.sheet.attachedSheet!, returnCode: .alertThirdButtonReturn)
    try await wait { panel.report?.manual == 0 }
    precondition(panel.report?.other == result.other && ProjectBindings.load().isEmpty)
    // Attach another directory to an existing application, then restore it.
    panel.domains.selectedSegment = 5
    panel.refreshSearch()
    panel.editAssociation()
    try await wait { panel.sheet.attachedSheet != nil }
    let dialog = panel.sheet.attachedSheet!
    func popup(_ view: NSView) -> NSPopUpButton? {
      if let input = view as? NSPopUpButton { return input }
      for child in view.subviews { if let found = popup(child) { return found } }
      return nil
    }
    let list = popup(dialog.contentView!)!
    let application = list.itemArray.first { $0.title.hasSuffix("Xcode") }!
    list.select(application)
    list.sendAction(list.action, to: list.target)
    panel.sheet.endSheet(dialog, returnCode: .alertFirstButtonReturn)
    try await wait { panel.report?.manual == (280 + 41) * 8192 }
    let merged = panel.report!.products.first { $0.name == "Xcode" }!
    precondition(merged.domain == .application && merged.size == (686 + 280 + 41) * 8192)
    precondition(
      merged.locations.contains { $0.info.basis == .manual && $0.info.category == .appData })
    ProjectBindings.edit(folder, in: map, parent: panel.sheet)
    try await wait { panel.sheet.attachedSheet != nil }
    panel.sheet.endSheet(panel.sheet.attachedSheet!, returnCode: .alertThirdButtonReturn)
    try await wait { panel.report?.manual == 0 }
    precondition(ProjectBindings.load().isEmpty && panel.report?.other == result.other)
    panel.domains.selectedSegment = 0
    panel.search.stringValue = "no-match"
    panel.refreshSearch()
    precondition(panel.products.isEmpty && panel.locations.isEmpty)
    panel.search.stringValue = "codeX"
    panel.refreshSearch()
    precondition(panel.products.count == 1 && panel.locations.count == 2)
    panel.sheet.appearance = NSAppearance(named: .darkAqua)
    try snapshot(panel.sheet.contentView!, "search")
    panel.close()
    try await wait { window.attachedSheet == nil }
    bar.showApplications()
    precondition(bar.overview === panel && panel.report != nil)
    panel.openLocation()
    try await wait { window.attachedSheet == nil }
    precondition(map.current.name == "sessions" && map.history.canBack)
    map.navigate(.back)
    precondition(map.current === map.root)
    bar.showApplications()
    panel.detail.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    panel.openLocation()
    try await wait { window.attachedSheet == nil }
    precondition(
      map.current.name == ".codex"
        && map.rankedNode(map.panel.rows.selectedRow)?.name == "auth.json")
    map.navigate(.back)
    bar.presentFilter(RecentFilter(mode: .added))
    try await wait { !bar.loading }
    precondition(bar.applications.isHidden)
    bar.presentFilter(RecentFilter(mode: .all))
    precondition(!bar.applications.isHidden)
    map.start(root)
    try await wait { !map.scanning }
    precondition(bar.overview == nil)
    panel.show()
    precondition(window.attachedSheet == nil)
    map.start(root.appendingPathComponent("Docs"))
    try await wait { !map.scanning }
    bar.showApplications()
    try await wait { bar.overview?.report != nil }
    precondition(
      bar.overview?.report?.assigned == 0 && bar.overview?.report?.other == map.root.size
    )
    bar.overview!.domains.selectedSegment = 2
    bar.overview!.refreshSearch()
    precondition(bar.overview!.products.isEmpty)
    try snapshot(bar.overview!.sheet.contentView!, "empty")
    bar.overview?.close()
    print(
      "PASS cancellation, reuse, navigation, rescan, projection guards, search, category, sharing and hard links"
    )
  }
}
