import AppKit

@MainActor enum AlphaCheck {
  static func wait(_ seconds: Double) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
  }
  static func check(_ ok: Bool, _ issue: String) {
    if !ok {
      print("FAILED", issue)
      fflush(stdout)
      exit(1)
    }
  }
  static func shot(_ window: NSWindow, _ name: String) {
    let v = window.contentView!
    v.layoutSubtreeIfNeeded()
    guard let bmp = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: bmp)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)
    NSColor.windowBackgroundColor.setFill()
    v.bounds.fill(using: .destinationOver)
    NSGraphicsContext.restoreGraphicsState()
    try? bmp.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: name + ".png"))
  }
  static func run(_ map: MapView) async {
    setbuf(stdout, nil)
    let w = map.workspace
    do {
      check(!w.enabled, "default off")
      let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: base) }
      let sample = base.appendingPathComponent("OrbitDemo.disk")
      try Data(repeating: 42, count: 8192).write(to: sample)
      for i in 0..<10 { try Data([1]).write(to: base.appendingPathComponent("item-\(i)")) }
      let folder = base.appendingPathComponent("subfolder")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      try Data([2]).write(to: folder.appendingPathComponent("child"))
      map.start(base)
      for _ in 0..<150 where map.scanning { await wait(0.03) }
      check(map.source == base && map.root.children.count == 12, "scan")
      let reg = Registration(binary: w.installer.registration.binary, home: base, environment: [:])
      try reg.linkCLI(remove: false, previous: nil)
      check(reg.linkTarget() == reg.binary.path, "install")
      try reg.linkCLI(remove: true, previous: reg.binary.path)
      try Data([23]).write(to: reg.link)
      do {
        try reg.linkCLI(remove: false, previous: nil)
        check(false, "overwrite")
      } catch {}
      check((try? Data(contentsOf: reg.link)) == Data([23]), "conflict")
      if let exe = Assistant.discover().first(where: { $0.product.name == "Codex" })?.commands.first
      {
        let conf = base.appendingPathComponent("config.toml")
        try "# preserved\n[mcp_servers.existing]\ncommand = \"/usr/bin/true\"\n".write(
          to: conf, atomically: true, encoding: .utf8)
        let isolated = Registration(
          binary: reg.binary, home: base,
          environment: [
            "HOME": base.path, "CODEX_HOME": base.path, "PATH": "/usr/bin:/bin",
            "TMPDIR": base.path,
          ])
        for _ in 0..<2 {
          let receipt = try isolated.codex(exe, remove: false, owned: nil)
          check(receipt != nil, "Codex add")
          _ = try isolated.codex(exe, remove: true, owned: receipt)
        }
        let content = try String(contentsOf: conf, encoding: .utf8)
        check(
          content.contains("preserved") && content.contains("mcp_servers.existing")
            && !content.contains("mcp_servers.orbit"), "Codex preserve")
        print("PASS isolated Codex add/remove twice")
      }
      let grant = Sharing.Grant(root: map.root, scan: w.scanID, names: false)
      let result = grant.reply("orbit_children", ["limit": 2], date: Date())
      let rows = result["items"] as! [Wire.Object]
      check(rows.count == 2 && rows.first?["name"] == nil && result["cursor"] != nil, "scope")
      let other = Sharing.Grant(root: map.root, scan: w.scanID, names: true)
      check(
        other.reply("orbit_item", ["node": rows[0]["node"]!], date: Date())["error"] != nil,
        "cross grant")
      let item = map.root.children.first { $0.name == "OrbitDemo.disk" }!
      let facts = Evidence(item, count: 1, total: item.size, url: sample, filtered: false)
      let preview = facts.preview(name: false, path: false, history: "", question: "是什么？")
      check(!preview.contains("OrbitDemo") && !preview.contains(base.path), "redaction")
      print("PASS scan, registration, scope, preview")
      w.preferences.set(true, forKey: "OrbitEnabled")
      w.preferences.set(true, forKey: "OrbitMCP")
      w.reconfigure()
      for i in OrbitSettings.pages.indices {
        w.settings.show(i)
        await wait(0.12)
        check(w.settings.page.frame.height > 75, "layout \(i)")
        shot(w.settings.window, "page-\(i)")
      }
      let model = ProcessInfo.processInfo.environment["ORBIT_TEST_MODEL"] ?? "sample"
      let url = ProcessInfo.processInfo.environment["ORBIT_TEST_URL"] ?? "http://127.0.0.1:1234/v1"
      let provider = Provider(name: "测试服务", base: url, model: model)
      Provider.saved = [provider]
      w.settings.activate(provider)
      w.settings.show(3)
      w.settings.configure(nil)
      await wait(0.25)
      if let sheet = w.settings.window.attachedSheet {
        shot(sheet, "add")
        w.settings.window.endSheet(sheet, returnCode: .cancel)
      }
      await wait(0.15)
      print("settings sheet closed")
      w.settings.window.orderOut(nil)
      print("opening ask")
      w.ask(item)
      await wait(0.2)
      shot(w.questions.window, "ask")
      w.questions.input.stringValue = "文件是什么？"
      w.questions.submit()
      await wait(0.3)
      check(w.questions.window.attachedSheet != nil, "preview sheet")
      w.questions.stop()
      w.questions.window.orderOut(nil)
      print("PASS settings, ask, cancel preview")
      let launch = w.installer.registration.binary
      let status = try await Task.detached { try reg.run(launch, ["status", "--json"]) }.value
      check(String(decoding: status, as: UTF8.self).contains("authorized"), "signed CLI")
      print("PASS signed status")
      check(!w.suggestions.enabled, "proposals default off")
      for key in ["OrbitShow", "OrbitMarks", "OrbitFollow", "OrbitSuggest", "OrbitAllowNames"] {
        w.preferences.set(true, forKey: key)
      }
      guard let script = ProcessInfo.processInfo.environment["ORBIT_TEST_MCP"] else { exit(3) }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
      let marker = base.appendingPathComponent("takeover")
      process.arguments = [script, launch.path, marker.path]
      try process.run()
      for _ in 0..<200 where map.window?.attachedSheet == nil && process.isRunning {
        await wait(0.02)
      }
      if let sheet = map.window?.attachedSheet {
        func controls(_ view: NSView) -> [NSButton] {
          view.subviews.flatMap { controls($0) } + ([view as? NSButton].compactMap { $0 })
        }
        let list = controls(sheet.contentView!)
        for b in list where b.title.hasPrefix("允许") && b.isEnabled { b.state = .on }
        check(list.contains { $0.title == "仅共享统计" }, "permission sheet")
        list.first { $0.title == "仅共享统计" }?.performClick(nil)
      }
      var restored = false
      var second = false
      var reviewed = false
      for _ in 0..<500 where process.isRunning {
        if !restored && FileManager.default.fileExists(atPath: marker.path) {
          check(map.realDirectory !== map.root, "presented folder")
          w.sharing.restorePresentation()
          check(map.realDirectory === map.root && map.agentMark == nil, "restored")
          restored = true
        }
        if restored && !second, let sheet = map.window?.attachedSheet {
          func controls(_ view: NSView) -> [NSButton] {
            view.subviews.flatMap { controls($0) } + ([view as? NSButton].compactMap { $0 })
          }
          let list = controls(sheet.contentView!)
          for b in list where b.title.hasPrefix("允许") && b.isEnabled { b.state = .on }
          check(list.contains { $0.title == "共享统计和名称" }, "name consent")
          list.first { $0.title == "共享统计和名称" }?.performClick(nil)
          second = true
        }
        if !reviewed
          && FileManager.default.fileExists(atPath: marker.appendingPathExtension("review").path)
        {
          reviewed = true
          let p = map.panel
          let r = p.review
          let v = r.suggestions
          let sub = map.root.children.first { $0.name == "subfolder" }!
          let child = sub.children[0]
          check(
            w.suggestions.items.count == 5 && p.pending.entries.isEmpty && !p.pending.canUndo,
            "separate inbox")
          p.pending.change([child], remove: false)
          let version = p.pending.version
          p.openPending()
          map.start(base)
          check(!map.scanning && p.reviewing, "rescan frozen")
          r.sections.selectedSegment = 1
          r.selectSection()
          await wait(0.15)
          check(
            !v.isHidden && v.rows.count == 5 && r.trash.isHidden && r.alternate.isHidden, "review")
          v.table.selectRowIndexes([0], byExtendingSelection: false)
          check(!v.accept.isEnabled && p.pending.conflict(sub) != nil, "parent blocked")
          do {
            try await w.suggestions.adopt([v.rows[0].id], version: version)
            check(false, "conflict")
          } catch {}
          v.table.selectRowIndexes([1, 2], byExtendingSelection: false)
          check(
            v.accept.isEnabled && p.pending.checked.count == 1 && p.pending.checked[0] === child,
            "manual checks preserved")
          shot(map.window!, "p5-review")
          try Data().write(to: marker.appendingPathExtension("busy"))
          for _ in 0..<200
          where !FileManager.default.fileExists(
            atPath: marker.appendingPathExtension("tested").path)
          { await wait(0.02) }
          v.accept.performClick(nil)
          await wait(0.2)
          guard let sheet = map.window?.attachedSheet else {
            check(false, "adoption preview")
            return
          }
          shot(sheet, "p5-adopt")
          map.window!.endSheet(sheet, returnCode: .alertSecondButtonReturn)
          await wait(0.5)
          check(
            p.pending.entries.count == 3 && p.pending.checked.count == 1
              && w.suggestions.items.count == 3, "unchecked adoption " + v.hint.stringValue)
          var copy = p.pending
          copy.toggle(1)
          copy.change([item], remove: true)
          copy.undo()
          check(copy.checked.count == 1 && copy.contains(item), "undo cannot recheck")
          copy.undo()
          check(copy.entries.count == 1 && copy.checked.first === child, "atomic batch undo")
          r.sections.selectedSegment = 0
          r.selectSection()
          shot(map.window!, "p5-manual")
          p.pending.toggle(1)
          p.pending.toggle(2)
          let success: Set<ObjectIdentifier> = [ObjectIdentifier(child), ObjectIdentifier(item)]
          w.sharing.finishReview(p.pending, success: success)
          p.pending.finish(success)
          check(
            p.pending.checked.isEmpty && p.pending.entries.count == 1 && !p.pending.canUndo,
            "failed item reset")
          map.start(base, afterCleanup: true)
          for _ in 0..<150 where map.scanning { await wait(0.02) }
          check(
            p.pending.entries.count == 1 && p.pending.checked.isEmpty
              && w.suggestions.items.isEmpty, "rescan")
          p.pending = PendingList()
          p.refreshPending()
          print(
            "PASS P5 native review, overlap, unchecked adoption, undo, partial outcomes and rescan")
        }
        await wait(0.03)
      }
      check(reviewed, "P5 review started")
      check(restored, "takeover")
      if process.isRunning {
        process.terminate()
        check(false, "MCP timeout")
      }
      check(process.terminationStatus == 0 && w.sharing.active.isEmpty, "session ended")
      check(
        map.panel.pending.entries.isEmpty && map.agentMark == nil, "no staged or remaining targets")
      let node = map.root.children.first { $0.name == "item-7" }!
      check(
        !Suggestion.eligible(map.root, root: map.root)
          && !Suggestion.eligible(item, root: map.root), "root and stale nodes")
      let p = map.panel
      let g = Sharing.Grant(root: map.root, scan: w.scanID, names: false)
      let owner = UUID()
      let handle = UUID().uuidString
      g.nodes[handle] = node
      g.selection = [node]
      let args = [
        "node": handle, "requestID": UUID().uuidString, "reason": "reason", "evidence": "evidence",
        "risk": "risk",
      ]
      check(w.sharing.proposal(owner, g, "orbit_propose", args)["error"] != nil, "grant required")
      g.propose = true
      let proposed = w.sharing.proposal(owner, g, "orbit_propose", args)
      check(proposed["proposalID"] != nil && w.suggestions.items.count == 1, "explicit selection")
      let foreign = Sharing.Grant(root: map.root, scan: w.scanID, names: true)
      foreign.propose = true
      check(
        w.sharing.proposal(
          UUID(), foreign, "orbit_withdraw", ["proposalID": proposed["proposalID"]!])["error"] != nil,
        "foreign withdrawal")
      w.sharing.revoke(owner)
      check(w.suggestions.items.isEmpty, "revoke")
      w.questions.present(node, total: node.size, count: 1)
      w.questions.history = "测试回答"
      w.questions.addSuggestion()
      w.questions.window.orderOut(nil)
      check(w.suggestions.items.count == 1, "local question")
      let key = w.suggestions.items[0].id
      let replaced = base.appendingPathComponent("item-7")
      try FileManager.default.moveItem(at: replaced, to: base.appendingPathComponent("moved"))
      try Data([1]).write(to: replaced)
      p.openPending()
      p.review.sections.selectedSegment = 1
      p.review.selectSection()
      do {
        try await w.suggestions.adopt([key], version: p.pending.version)
        check(false, "replaced target accepted")
      } catch CleanupTarget.Rejection.changed {}
      check(p.pending.entries.isEmpty && w.suggestions.items.count == 1, "changed item not staged")
      w.suggestions.clear()
      p.closePending()
      print(
        "PASS P5 explicit selection, foreign withdrawal, revocation, local question, stale scan, replacement"
      )
      if ProcessInfo.processInfo.environment["ORBIT_TEST_UI_ONLY"] == "1" {
        w.disconnect()
        print("PASS all")
        exit(0)
      }
      if ProcessInfo.processInfo.environment["ORBIT_TEST_URL"] != nil {
        var failures = 0
        for agent: String? in [nil, "Claude Code", "DeepSeek Harness"] {
          var service = provider
          service.agent = agent
          print("Testing", agent ?? "direct")
          do {
            let answer = try await TextInference.ask(service, preview) { _ in }
            check(!answer.isEmpty, "empty")
            print("PASS answer", agent ?? "direct", String(answer.prefix(110)))
          } catch {
            print("ERROR", agent ?? "direct", error)
            failures += 1
          }
        }
        check(failures == 0, "adapters")
      }
      check((try? Data(contentsOf: sample)) == Data(repeating: 42, count: 8192), "sample intact")
      w.disconnect()
      print("PASS all")
    } catch {
      print("FAILED", error)
      exit(1)
    }
    exit(0)
  }
}
