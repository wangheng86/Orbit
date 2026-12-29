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
  static func shot(_ window: NSWindow, _ name: String, view: NSView? = nil) {
    let v = view ?? window.contentView!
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
      let suite = "Orbit.Migration." + UUID().uuidString
      let prefs = UserDefaults(suiteName: suite)!
      let old: [String: Any] = [
        "OrbitRankWidth": 356, "OrbitEnabled": true, "OrbitMCP": true, "OrbitAppearance": "Dark",
        "OrbitSuggest": true,
      ]
      Preferences.migrate(prefs, from: old)
      check(
        prefs.integer(forKey: "OrbitRankWidth") == 356 && !prefs.bool(forKey: "OrbitMCP")
          && !prefs.bool(forKey: "OrbitEnabled") && !prefs.bool(forKey: "OrbitSuggest"),
        "migration boundary")
      prefs.set(390, forKey: "OrbitRankWidth")
      Preferences.migrate(prefs, from: old)
      check(prefs.integer(forKey: "OrbitRankWidth") == 390, "migration once")
      prefs.removePersistentDomain(forName: suite)
      print("PASS fresh defaults and 1.0 migration")
      if ProcessInfo.processInfo.environment["ORBIT_NATIVE_FIXTURE"] != nil {
        var failed = 0
        for name in ["Codex", "DeepSeek Harness"]
          + (ProcessInfo.processInfo.environment["ORBIT_TEST_BUDDY"] == nil
            ? [] : ["WorkBuddy Code"])
        {
          do {
            let reply = try await TextInference.ask(.assistant(name), "hello") { _ in }
            check(reply == "ok", "assistant response")
            print("PASS native", name)
          } catch {
            print("FAILED native", name, error)
            failed += 1
          }
        }
        check(failed == 0, "native sessions")
        if ProcessInfo.processInfo.environment["ORBIT_ONLY_NATIVE"] != nil {
          print("PASS all")
          exit(0)
        }
      }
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
      check(!map.panel.askButton.isEnabled, "no questions during scan")
      for _ in 0..<150 where map.scanning { await wait(0.03) }
      check(map.source == base && map.root.children.count == 12, "scan")
      let reg = Registration(binary: w.installer.registration.binary, home: base, environment: [:])
      for agent in ["DeepSeek Harness", "WorkBuddy", "WorkBuddy Code"] {
        let dsh = agent == "DeepSeek Harness"
        let url = base.appendingPathComponent(
          dsh
            ? ".dsh/profiles/desktop/cordis.patch.yml"
            : agent == "WorkBuddy" ? ".workbuddy/mcp.json" : ".codebuddy/.mcp.json")
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let prior =
          dsh ? "# custom\n- id: other\n" : #"{"mcpServers":{"other":{"command":"existing"}}}"#
        try Data(prior.utf8).write(to: url)
        try reg.configureClient(agent, previous: nil, remove: false)
        let saved = try String(contentsOf: url, encoding: .utf8)
        check(saved.contains(reg.binary.path) && saved.contains("other"), "registered")
        do {
          try reg.configureClient(agent, previous: nil, remove: false)
          check(false, "unowned")
        } catch {}
        try reg.configureClient(agent, previous: reg.binary.path, remove: false)
        try reg.configureClient(agent, previous: reg.binary.path, remove: true)
        let after = try String(contentsOf: url, encoding: .utf8)
        check(!after.contains(reg.binary.path) && after.contains("other"), "client remove")
        if dsh {
          try Data("# initial\n[]\n".utf8).write(to: url)
          try reg.configureClient(agent, previous: nil, remove: false)
          let configured = try String(contentsOf: url, encoding: .utf8)
          check(configured.hasPrefix("# initial") && !configured.contains("[]"), "empty YAML array")
          try reg.configureClient(agent, previous: reg.binary.path, remove: true)
        }
      }
      print("PASS DSH and WorkBuddy register, conflict and remove")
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
          let moved = Registration(
            binary: base.appendingPathComponent("中文 副本.app/Contents/MacOS/orbit-cli"), home: base,
            environment: isolated.environment)
          let repaired = try moved.codex(exe, remove: false, owned: receipt)
          check(repaired != nil && repaired != receipt, "move")
          do {
            _ = try isolated.codex(exe, remove: true, owned: receipt)
            check(false, "remove changed registration")
          } catch {}
          _ = try moved.codex(exe, remove: true, owned: repaired)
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
      w.settings.show(9)
      let template = w.settings.templateEditor
      let custom = "请始终使用中文，先列风险，再解释依据。"
      template.input.insertText(
        custom,
        replacementRange: NSRange(location: 0, length: (template.input.string as NSString).length))
      check(PromptTemplate.value(w.preferences) == custom, "template autosave")
      w.settings.show(0)
      w.settings.show(9)
      check(template.input.string == custom, "template reopen")
      let prompt = w.questions.message("示例")
      check(
        prompt.contains(custom) && prompt.contains("禁止执行系统操作") && prompt.contains("本轮无联网搜索权限")
          && !prompt.contains("OrbitDemo"), "template respects privacy")
      template.resetTemplate()
      check(
        template.input.string == PromptTemplate.standard
          && w.preferences.object(forKey: PromptTemplate.key) == nil, "template reset")
      print("PASS template save, reuse, restore, fixed boundaries")
      w.settings.show(3)
      await wait(0.15)
      if let fixture = ProcessInfo.processInfo.environment["ORBIT_NATIVE_FIXTURE"],
        w.installer.registration.environment["CODEX_HOME"] == fixture + "/registration"
      {
        w.preferences.set(false, forKey: "OrbitEnabled")
        w.reconfigure()
        await wait(0.12)
        shot(w.settings.window, "connect-guide", view: w.settings.scroll.documentView)
        func click(_ title: String) async {
          let button = w.settings.page.arrangedSubviews.flatMap { $0.subviews }.compactMap {
            $0 as? NSButton
          }.first { $0.accessibilityLabel() == "Codex " + title }
          check(button?.isEnabled == true, "button " + title)
          button?.performClick(nil)
          for _ in 0..<300 where w.installer.busy { await wait(0.04) }
        }
        await click("开启访问")
        check(
          w.sharing.running && w.sharing.active.isEmpty && Provider.current == nil
            && w.preferences.data(forKey: "OrbitRegistration") != nil, "independent access")
        await click("移除接入")
        check(w.preferences.data(forKey: "OrbitRegistration") == nil, "removed")
        w.preferences.set(false, forKey: "OrbitEnabled")
        w.reconfigure()
        await click("连接问答")
        check(
          w.enabled && !Preferences.external && !w.sharing.running
            && Provider.current?.native == true, "independent chat")
        Provider.saved = []
        w.preferences.set(true, forKey: "OrbitMCP")
        w.reconfigure()
        print("PASS one-click controls and separate permissions")
      }
      w.settings.window.orderOut(nil)
      if let host = map.divider, let window = map.window {
        let saved = host.preferred
        for width: CGFloat in [310, 520] {
          host.preferred = width
          host.arrange()
          await wait(0.2)
          shot(window, "rank-\(Int(width))", view: window.contentView?.superview)
          check(
            map.rankingControl.frame.maxX + 8 <= map.panel.askButton.frame.minX,
            "rank actions spacing")
        }
        host.preferred = saved
        host.arrange()
        await wait(0.2)
      }
      let oldY = map.panel.scroll.contentView.bounds.minY
      check(map.panel.askButton.isEnabled, "questions available after scan")
      map.panel.askButton.performClick(nil)
      check(
        map.divider?.chat === w.questions && w.questions.target === map.current,
        "ask current directory")
      w.questions.close()
      check(map.panel.scroll.contentView.bounds.minY == oldY, "return from directory question")
      let row = (0..<map.rowCount).first { map.rankedNode($0) === item }!
      map.panel.rows.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      map.panel.askButton.performClick(nil)
      check(w.questions.target === item, "ask selected item")
      map.panel.rows.deselectAll(nil)
      await wait(0.18)
      shot(map.window!, "first-question")
      w.questions.input.stringValue = "请分析这个项目"
      let native = Provider.assistant("Codex")
      w.settings.use(native)
      check(
        w.questions.input.stringValue == "请分析这个项目" && w.questions.target === item, "intact draft")
      check(
        w.questions.input.accessibilityLabel() == "问题"
          && w.questions.provider.accessibilityLabel() == "问答助手", "accessible controls")
      if ProcessInfo.processInfo.environment["ORBIT_NATIVE_FIXTURE"] != nil {
        w.settings.show(3)
        w.settings.runCheck(native)
        for _ in 0..<250 where w.settings.checkTask != nil { await wait(0.04) }
        check(
          w.settings.verified == native && w.questions.input.stringValue == "请分析这个项目",
          "verified status and draft")
        shot(w.settings.window, "connected")
        w.settings.window.orderOut(nil)
        w.questions.input.stringValue = "首轮样本"
        w.questions.submit()
        await wait(0.2)
        check(map.window?.attachedSheet != nil && w.questions.task == nil, "first consent")
        if let sheet = map.window?.attachedSheet {
          map.window?.endSheet(sheet, returnCode: .cancel)
        }
        await wait(0.2)
        w.preferences.set(true, forKey: "OrbitChatConsent")
        w.preferences.set(true, forKey: "OrbitNativeToolConsent")
        w.questions.start(native, "hello", "这是什么文件？")
        for _ in 0..<250 where w.questions.task != nil { await wait(0.04) }
        check(w.questions.history.contains("ok"), "native docked reply")
        check(w.questions.answer.string.contains("Codex · gpt-5"), "resolved model on transcript")
        shot(map.window!, "chat")
        w.questions.clear()
        check(w.questions.input.focusRingType == .none, "focus ring")
        check(!w.questions.tools.available, "no implicit permissions")
        w.questions.input.stringValue = "禁用测试"
        w.questions.submit()
        for _ in 0..<300 where w.questions.task != nil { await wait(0.04) }
        check(
          w.questions.answer.string.contains("未授权") && w.questions.history.isEmpty, "denied tool")
        w.questions.clear()
        w.preferences.set(true, forKey: ChatTools.scanKey)
        let stats = w.questions.tools
        for bad in [
          #"{"delete":"x"}"#, #"{"scan":"name:Orbit"}"#, #"{"web":"Xcode"}"#,
          #"{"scan":"largest","shell":"ls"}"#,
        ] {
          check((try? stats.parse(ChatTools.marker + bad)) == nil, "invalid request")
        }
        for query in ["overview", "largest"] {
          let data = try await stats.lookup(query)
          check(
            data.contains("字节") && !data.contains("OrbitDemo") && !data.contains("名称")
              && !data.contains("上级目录") && !data.contains("[]"), "anonymous " + query)
        }
        w.preferences.set(true, forKey: "OrbitChatNames")
        let found = try await w.questions.tools.lookup("name:child")
        check(found.contains("child") && !found.contains("上级目录"), "named scan")
        w.preferences.set(false, forKey: "OrbitChatNames")
        w.preferences.set(true, forKey: ChatTools.webKey)
        check(!w.questions.tools.web, "unsupported model must be text only")
        check(!NativeSearch.supports(nil, model: "gpt-6.2-sol"), "no ambient tool grant")
        check(!NativeSearch.supports(native, model: "gpt-6.2-astra"), "unknown model denied")
        for _ in 0..<300 where w.questions.codex.catalog == nil { await wait(0.03) }
        w.questions.codex.chooseModel("gpt-6.2-sol")
        check(w.questions.tools.web, "Sol search support")
        let sol = AgentSession(
          selection: CodexSelection(model: "gpt-6.2-sol", effort: "medium"), search: true)
        let result = try await TextInference.ask(native, "原生搜索样本", session: sol) { _ in }
        check(result == "ok" && sol.requestedSearch, "hosted search event")
        print("PASS Sol hosted search")
        let astra = AgentSession(
          selection: CodexSelection(model: "gpt-6.3-astra", effort: "medium"), search: true)
        let astraResult = try await TextInference.ask(native, "原生搜索样本 Astra", session: astra) { _ in
        }
        check(astraResult == "ok" && astra.requestedSearch, "Astra hosted search")
        let forbidden = AgentSession(selection: CodexSelection(model: "gpt-6.2-sol"), search: true)
        do {
          _ = try await TextInference.ask(native, "拒绝意外工具样本", session: forbidden) { _ in }
          check(false, "unexpected tool request accepted")
        } catch {
          check(
            !forbidden.requestedSearch && (error as? ConnectError)?.message.contains("已拦截") == true,
            "unexpected event")
        }
        print("PASS unexpected approval request denied")
        w.settings.show(5)
        await wait(0.2)
        shot(w.settings.window, "permissions")
        w.settings.window.orderOut(nil)
        for service in ["DeepSeek Harness"]
          + (ProcessInfo.processInfo.environment["ORBIT_TEST_BUDDY"] == nil
            ? [] : ["WorkBuddy Code"]) + ["Codex"]
        {
          w.questions.clear()
          let assistant = service == "Codex" ? native : .assistant(service)
          w.settings.use(assistant)
          check(w.questions.profile?.agent == service, "provider switched")
          if service == "Codex" {
            for _ in 0..<300 where w.questions.codex.catalog == nil { await wait(0.03) }
            w.questions.codex.chooseModel("gpt-6.2-sol")
          }
          check(w.questions.tools.web, "search eligible " + service)
          let prompt = w.questions.message("工具联测")
          w.questions.start(assistant, prompt, "工具联测")
          for _ in 0..<400 where w.questions.task != nil { await wait(0.04) }
          check(
            w.questions.history.contains("已收到扫描结果")
              && !w.questions.answer.string.contains("ORBIT_QUERY")
              && w.questions.answer.string.contains("已查询扫描"),
            "tool loop " + service + " " + w.questions.answer.string)
          print("PASS tool loop", service)
        }
        shot(map.window!, "tools")
        w.questions.clear()
        w.questions.start(native, w.questions.message("工具联测"), "工具联测")
        w.questions.changeTool(ChatTools.webKey)
        check(
          w.questions.task == nil && !w.questions.tools.web && w.questions.tools.scan != nil
            && w.questions.history.isEmpty, "web permission revocation")
        w.questions.changeTool(ChatTools.scanKey)
        check(!w.questions.tools.available, "scan revocation")
        w.questions.codex.chooseModel(nil)
        print("PASS stop and revoke permissions")
        for q in ["首轮样本", "追问样本"] {
          w.questions.input.stringValue = q
          w.questions.submit()
          check(
            map.window?.attachedSheet == nil && w.questions.input.stringValue.isEmpty,
            "direct message")
          if q == "首轮样本" {
            w.questions.input.stringValue = "下一条草稿"
            for _ in 0..<300 where w.questions.output.isEmpty && w.questions.task != nil {
              await wait(0.015)
            }
            await wait(0.09)
            check(
              w.questions.task != nil && w.questions.answer.string.contains("首段正在显示"),
              "visible stream before done")
            shot(map.window!, "stream")
          }
          for _ in 0..<350 where w.questions.task != nil { await wait(0.04) }
          if q == "首轮样本" { check(w.questions.input.stringValue == "下一条草稿", "draft intact") }
          check(w.questions.history.contains(q), "followup")
        }
        w.questions.remember("长问题", String(repeating: "长", count: 25000), includingPrevious: true)
        check(
          w.questions.history.contains("长问题") && w.questions.history.count <= 20000,
          "bounded context")
        w.questions.remember("新起点", "新回复", includingPrevious: false)
        check(!w.questions.history.contains("长问题"), "no context resurrection")
        let table = ChatMarkdown.render("| 名称 | 风险 |\n| --- | --- |\n| 缓存 | 未知 |")
        check(table.string.contains("风险 未知") && !table.string.contains("|"), "table")
        let md = ChatMarkdown.render("## 归属\n- **依据** 和 `code`\n```swift\n**literal**\n```")
        check(
          md.string.contains("•  依据 和 code") && md.string.contains("**literal**")
            && !md.string.contains("##"), "markdown")
        w.questions.input.stringValue = "请说明依据"
        w.questions.submit()
        for _ in 0..<350 where w.questions.task != nil { await wait(0.04) }
        check(
          w.questions.answer.string.contains("•  根据")
            && !w.questions.answer.string.contains("**根据"), "display markdown")
        check(w.questions.moreMenu().item(withTitle: "加入 AI 建议") != nil, "suggestion after success")
        check(w.questions.moreMenu().item(withTitle: "提示词模板…") != nil, "template menu")
        let scanMenu = NSMenu()
        map.menuNeedsUpdate(scanMenu)
        check(
          scanMenu.item(withTitle: map.modeName)?.state == .on
            && scanMenu.item(withTitle: "扫描设置与权限…") != nil, "scope menu")
        shot(map.window!, "render")
        if let host = map.divider, let window = map.window {
          let saved = host.preferred
          w.questions.codex.chooseModel("gpt-6.2-sol")
          let appearance = window.appearance
          let frame = window.frame
          for width: CGFloat in [310, 520] {
            window.setContentSize(NSSize(width: width == 310 ? 900 : 1260, height: 760))
            host.preferred = width
            window.appearance = NSAppearance(named: width == 310 ? .aqua : .darkAqua)
            host.arrange()
            await wait(0.25)
            shot(window, "layout-\(Int(width))", view: window.contentView?.superview)
            let transcript = w.questions.answer
            check(transcript.subviews.count >= 2, "independent turns")
            let bubble = transcript.subviews.last!.subviews.compactMap { $0 as? NSBox }.first!
            check(
              bubble.frame.width < width * 0.6 && bubble.frame.minX > 0,
              "right aligned short question")
          }
          w.questions.codex.chooseModel(nil)
          window.appearance = appearance
          window.setFrame(frame, display: true)
          host.preferred = saved
          host.arrange()
          await wait(0.15)
        }
        let controls = w.questions.codex
        for _ in 0..<250 where !controls.model.isEnabled { await wait(0.04) }
        check(!controls.model.isHidden && controls.model.isEnabled, "model control")
        w.questions.input.stringValue = "模型切换样本"
        let priorHistory = w.questions.history
        func select(_ menu: NSMenu?, _ value: String) {
          guard let menu,
            let index = menu.items.firstIndex(where: { $0.representedObject as? String == value })
          else {
            check(false, "missing option " + value)
            return
          }
          menu.performActionForItem(at: index)
        }
        select(controls.modelMenu(), "gpt-6.2-astra")
        select(controls.effortMenu(), "high")
        controls.chooseEffort("invalid")
        check(
          controls.effective == CodexSelection(model: "gpt-6.2-astra", effort: "high")
            && w.questions.task == nil && w.questions.history == priorHistory,
          "model and effort selection")
        check(
          w.questions.send.imagePosition == .imageOnly && w.questions.send.title.isEmpty,
          "icon send")
        shot(map.window!, "picker")
        w.questions.submit()
        for _ in 0..<350 where w.questions.task != nil { await wait(0.04) }
        check(w.questions.answer.string.contains("gpt-6.2-astra · 高"), "model and effort on answer")
        select(controls.modelMenu(), "gpt-6.3-astra")
        check(controls.choice.effort == nil, "new model resets effort")
        controls.chooseModel(nil)
        check(controls.effective == CodexSelection(), "reset overrides")
        w.questions.clear()
        print("PASS read-only override, model catalog, selection and effort")
        print("PASS direct send, followup and Markdown")
      }
      w.questions.close()
      check(
        !map.panel.isHidden && map.panel.scroll.contentView.bounds.minY == oldY, "return to ranking"
      )
      print("PASS guided setup, verification, preserved draft, accessibility labels, return")
      w.ask(item)
      map.finishIntro()
      let subfolder = map.root.children.first { $0.name == "subfolder" }!
      func chartEvent(_ type: NSEvent.EventType, _ point: P) -> NSEvent {
        NSEvent.mouseEvent(
          with: type, location: map.convert(point, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: map.window!.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
          pressure: 1)!
      }
      func sectorCenter(_ node: Node) -> P {
        let sector = map.sectors.first { $0.node === node }!
        let a = (sector.start + sector.end) * Double.pi
        let r = map.hole + map.step * (Double(sector.level) + 0.5)
        return P(x: map.center.x + r * sin(a), y: map.center.y - r * cos(a))
      }
      func clickChart(_ point: P) {
        map.mouseDown(with: chartEvent(.leftMouseDown, point))
        map.mouseUp(with: chartEvent(.leftMouseUp, point))
      }
      w.questions.remember("旧问题", "旧回答", includingPrevious: false)
      let field = w.questions.input
      await wait(0.2)
      field.stringValue = "比较"
      map.window?.makeFirstResponder(field)
      if let editor = field.currentEditor() as? NSTextView {
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        editor.insertText("@", replacementRange: editor.selectedRange())
      } else {
        check(false, "missing active editor")
      }
      await wait(0.25)
      check(field.stringValue == "比较", "mention text " + field.stringValue)
      check(w.questions.picker.search.window?.isVisible == true, "popover visibility")
      if let editor = w.questions.picker.search.currentEditor() as? NSTextView {
        editor.insertText("child", replacementRange: editor.selectedRange())
      }
      await wait(0.25)
      check(w.questions.picker.matches.first?.name == "child", "mention finds nested file")
      w.questions.picker.search.currentEditor()?.doCommand(
        by: #selector(NSResponder.insertNewline(_:)))
      await wait(0.18)
      check(
        w.questions.references.first?.name == "child" && w.questions.attached.count == 2, "attach")
      w.preferences.set(true, forKey: "OrbitChatNames")
      check(
        w.questions.message("比较").contains("child")
          && w.questions.message("比较").contains("OrbitDemo.disk"), "mention prompt")
      w.preferences.set(false, forKey: "OrbitChatNames")
      check(!w.questions.message("比较").contains("OrbitDemo.disk"), "mention privacy")
      shot(map.window!, "attached")
      w.questions.input.stringValue = "未发送的草稿"
      map.mouseMoved(with: chartEvent(.mouseMoved, sectorCenter(subfolder)))
      check(w.questions.target === item && !w.questions.history.isEmpty, "hover preserves chat")
      clickChart(sectorCenter(subfolder))
      check(
        w.questions.target === subfolder && w.questions.evidence?.title == "subfolder"
          && w.questions.references.first?.name == "child" && w.questions.history.isEmpty
          && w.questions.input.stringValue == "未发送的草稿", "directory follows")
      await wait(0.48)
      let child = subfolder.children.first!
      clickChart(sectorCenter(child))
      check(
        w.questions.target === child && w.questions.evidence?.optionalName == "child",
        "leaf follows")
      w.questions.remember("重复点选", "保留", includingPrevious: false)
      clickChart(sectorCenter(child))
      check(!w.questions.history.isEmpty, "same leaf keeps history")
      let oldRun = w.questions.runID
      clickChart(map.center)
      check(
        w.questions.target === map.root && w.questions.history.isEmpty
          && w.questions.runID != oldRun, "up follows")
      map.navigate(.back)
      check(w.questions.target === subfolder, "back follows")
      map.navigate(.forward)
      check(w.questions.target === map.root, "forward follows")
      await wait(0.45)
      w.questions.close()
      print("PASS chart hover, directory, leaf, repeat, up and history follow")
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
      w.preferences.set(true, forKey: "OrbitChatConsent")
      w.preferences.set(true, forKey: "OrbitNativeToolConsent")
      print("opening ask")
      w.ask(item)
      await wait(0.2)
      check(w.questions.window === map.window && map.panel.isHidden, "docked")
      check(
        w.questions.codex.model.isHidden && w.questions.codex.effort.isHidden,
        "no Codex options for endpoint")
      shot(map.window!, "ask")
      w.questions.input.stringValue = "文件是什么？"
      w.questions.inspectMessage()
      await wait(0.3)
      check(map.window?.attachedSheet != nil, "preview sheet")
      w.questions.stop()
      w.questions.close()
      await wait(0.35)
      print("PASS settings, ask, cancel preview")
      let launch = w.installer.registration.binary
      let status = try await Task.detached { try reg.run(launch, ["status", "--json"]) }.value
      check(String(decoding: status, as: UTF8.self).contains("authorized"), "signed CLI")
      print("PASS signed status")
      if let sdk = ProcessInfo.processInfo.environment["ORBIT_TEST_SDK"],
        let exe = Assistant.discover().first(where: { $0.product.name == "Codex" })?.commands.first
      {
        let client = Process()
        client.executableURL = URL(fileURLWithPath: sdk)
        client.arguments = [
          ProcessInfo.processInfo.environment["ORBIT_CLIENTS"]!, launch.path, exe.path,
        ]
        try client.run()
        var last: NSWindow?
        for _ in 0..<1200 where client.isRunning {
          if let sheet = map.window?.attachedSheet, sheet !== last {
            last = sheet
            func consent(_ view: NSView) -> NSButton? {
              if let b = view as? NSButton, b.title == "仅共享统计" { return b }
              return view.subviews.compactMap { consent($0) }.first
            }
            consent(sheet.contentView!)?.performClick(nil)
          }
          await wait(0.03)
        }
        if client.isRunning {
          client.terminate()
          check(false, "clients timeout")
        }
        check(client.terminationStatus == 0, "real MCP clients")
        await wait(1.2)
      }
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
          UUID(), foreign, "orbit_withdraw", ["proposalID": proposed["proposalID"]!])["error"]
          != nil,
        "foreign withdrawal")
      w.sharing.revoke(owner)
      check(w.suggestions.items.isEmpty, "revoke")
      w.questions.present(node, total: node.size, count: 1)
      w.questions.remember("问题", "测试回答", includingPrevious: false)
      w.questions.addSuggestion()
      w.questions.close()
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
