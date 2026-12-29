import AppKit

extension OrbitSettings {
  func assistants() {
    let p = page
    let i = w.installer
    let d = w.preferences
    let live = w.sharing.running
    let service = Provider.current
    let ready = w.enabled && service != nil
    p.note("两项功能可独立使用。连接问答后，选中文件按 ⇧⌘I 即可提问。开启访问后，助手可以申请查看扫描结果，每次连接仍需你批准。")
    let receipt = d.data(forKey: "OrbitRegistration")
    let registered =
      receipt.flatMap { try? JSONSerialization.jsonObject(with: $0) as? Wire.Object }.flatMap {
        $0["transport"] as? Wire.Object
      }?["command"] as? String
    for name in ["Codex", "DeepSeek Harness", "WorkBuddy", "WorkBuddy Code"] {
      let desktop = name == "WorkBuddy"
      let serviceName = desktop ? "WorkBuddy Code" : name
      guard let m = w.matches.first(where: { $0.product.name == serviceName }) else { continue }
      if desktop && m.applications.isEmpty && d.string(forKey: "OrbitRegistration.WorkBuddy") == nil
      {
        continue
      }
      let codex = name == "Codex"
      let buddy = name == "WorkBuddy Code"
      let key = "OrbitRegistration." + name
      let path = codex ? registered : d.string(forKey: key)
      let available = codex || buddy ? !m.commands.isEmpty : !m.applications.isEmpty
      let selected = ready && service?.native == true && service?.agent == serviceName
      let ask = p.button(
        selected
          ? (verified == service ? "问答已验证" : "问答已选用") : m.commands.isEmpty ? "安装指引" : "连接问答"
      ) { [unowned self] in
        if m.commands.isEmpty {
          NSWorkspace.shared.open(URL(string: m.product.link)!)
          return
        }
        use(
          Provider.saved.first { $0.native && $0.agent == serviceName } ?? .assistant(serviceName))
      }
      ask.isEnabled = !selected
      let saved = path == i.registration.binary.path
      let remove = saved && live
      let access = p.button(
        i.busy ? "正在检查…" : remove ? "移除接入" : path != nil && !saved ? "修复接入" : "开启访问"
      ) { [unowned self] in
        if !codex {
          do {
            if name == "DeepSeek Harness" && !remove {
              guard let app = m.applications.first,
                Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                  as? String == "0.2.1-rc.5"
              else { throw ConnectError("请使用已验证的 DeepSeek Harness 0.2.1-rc.5。") }
            }
            try i.registration.configureClient(name, previous: path, remove: remove)
            d.set(remove ? nil : i.registration.binary.path, forKey: key)
            if remove { w.sharing.revokeAll() } else { enableAccess() }
            i.message = (remove ? "已移除接入，请重启 " : "已登记，请重启 ") + name + "。"
          } catch { i.message = error.localizedDescription }
          render()
          return
        }
        guard let exe = m.commands.first else { return }
        i.run(exe.resolvingSymlinksInPath(), action: remove ? "remove" : "add", quick: true)
      }
      access.isEnabled = !i.busy && (available || (!codex && remove))
      access.toolTip = remove ? "移除 Orbit 注册，并撤销所有当前授权" : "启用本机请求并登记 " + name + " MCP 服务"
      for b in [ask, access] {
        b.setAccessibilityLabel(name + " " + b.title)
        b.widthAnchor.constraint(equalToConstant: 118).isActive = true
      }
      if desktop { p.row("WorkBuddy 桌面版", access) } else { p.row(name, ask, access) }
      let state =
        desktop ? "问答使用下方 Code CLI" : !m.found ? "未检测到" : m.commands.isEmpty ? "未找到命令行组件" : "已检测到"
      p.note(
        state + (selected && !desktop ? "  ·  使用助手默认模型" : "")
          + (saved ? (live ? "  ·  已登记" : "  ·  已登记，访问暂停") : "  ·  未接入")
      )
    }
    if w.matches.isEmpty { p.note("正在查找本机助手…") }
    if let problem = w.sharing.problem { p.note(problem) }
    if !i.message.isEmpty { p.note(i.message) }
    if live {
      let count = w.sharing.active.count
      p.row(
        count > 0 ? "已授权 \(count) 个连接" : "本机访问已开启 · 尚未授权",
        p.button("关闭全部访问") { [unowned self] in
          d.set(false, forKey: "OrbitMCP")
          w.sharing.stop()
          i.message = ""
          render()
        })
    }
    p.divider()
    if ready, let service {
      let test = p.button(checkTask == nil ? "测试问答…" : "停止") { [unowned self] in
        if checkTask != nil {
          cancelCheck()
          message = "已停止测试"
          render()
          return
        }
        confirm(
          "向 " + service.name + " 发送测试？", service.destination + "\n只发送「请仅回复 OK。」可能消耗额度，不附带扫描信息。"
        ) { [unowned self] in runCheck(service) }
      }
      p.row(
        service.name
          + (checkTask != nil ? " · 正在测试…" : verified == service ? " · 已验证" : " · 已选用，尚未验证"), test,
        p.button("开始提问") { [unowned self] in
          window.orderOut(nil)
          if w.questions.superview != nil {
            w.questions.reveal()
          } else if w.map.source == nil {
            w.map.choose()
          } else {
            w.ask()
          }
        })
    }
    if !message.isEmpty { p.note(message) }
    p.row(
      "", p.button("重新检测") { [unowned self] in w.discover() },
      p.button(expandChoices ? "收起" : "更多选项") { [unowned self] in
        expandChoices.toggle()
        render()
      })
    if expandChoices { advancedServices() }
  }

  func enableAccess() {
    w.preferences.set(true, forKey: "OrbitEnabled")
    w.preferences.set(true, forKey: "OrbitMCP")
    w.paused = false
    w.sharing.start()
  }

  func advancedServices() {
    let p = page
    let service = Provider.current
    let ready = w.enabled && service != nil
    if !Provider.saved.isEmpty {
      let list = Provider.saved
      let picker = NSPopUpButton()
      for (idx, s) in list.enumerated() { picker.addItem(withTitle: "\(idx+1) · " + s.title) }
      picker.selectItem(at: list.firstIndex { $0.id == service?.id } ?? 0)
      picker.setAccessibilityLabel("当前默认助手")
      picker.widthAnchor.constraint(lessThanOrEqualToConstant: 270).isActive = true
      p.bind(picker) { [unowned self] sender in
        let i = (sender as! NSPopUpButton).indexOfSelectedItem
        if list.indices.contains(i) { use(list[i]) }
      }
      let manage = p.button("移除…") { [unowned self] in
        guard let service else { return }
        confirm("移除 " + service.name + "？", "仅移除 Orbit 内的记录与对应密钥，保留助手账号。") { [unowned self] in
          cancelCheck()
          Provider.remove(service)
          w.questions.reset()
          verified = nil
          message = ""
          render()
        }
      }
      if !ready {
        p.row(
          "", picker, p.button("恢复") { [unowned self] in if let service { use(service) } }, manage)
      } else if service?.native == false {
        p.row("", picker, p.button("编辑…") { [unowned self] in configure(service) }, manage)
      } else {
        p.row("", picker, manage)
      }
    }
    p.row("自有模型服务或 Claude Code", p.button("添加…") { [unowned self] in alternatives() })
  }
  func alternatives() {
    let a = NSAlert()
    a.messageText = "更多连接方式"
    a.informativeText =
      "WorkBuddy 需安装并登录 WorkBuddy Code CLI 2.192.0。Claude Code 当前使用受限客户端，需另配推理服务。直连 LM Studio 或其他兼容服务时才需指定模型。"
    a.addButton(withTitle: "取消")
    a.addButton(withTitle: "直连模型服务…")

    let claude = w.matches.first { $0.product.name == "Claude Code" }
    if claude?.commands.isEmpty == false { a.addButton(withTitle: "Claude Code 兼容服务…") }
    a.beginSheetModal(for: window) { [weak self] r in
      guard let self else { return }
      DispatchQueue.main.async {
        if r == .alertSecondButtonReturn {
          self.configure(nil)
        } else if r == .alertThirdButtonReturn {
          self.configure(nil, match: claude)
        }
      }
    }
  }
  func use(_ profile: Provider) {
    if !Provider.saved.contains(where: { $0.id == profile.id }) { Provider.saved.append(profile) }
    if !w.enabled { w.preferences.set(false, forKey: "OrbitMCP") }
    w.preferences.set(true, forKey: "OrbitEnabled")
    w.paused = false
    if Preferences.external { w.sharing.start() }
    message = ""
    activate(profile)
  }
  func cancelCheck() {
    checkID = UUID()
    checkTask?.cancel()
    checkTask = nil
  }
  func runCheck(_ service: Provider) {
    guard w.enabled, Provider.current == service else { return }
    cancelCheck()
    let id = checkID
    verified = nil
    message = ""
    checkTask = Task { [weak self] in
      guard let self else { return }
      do {
        let reply = try await TextInference.ask(service, "请仅回复 OK。") { _ in }
        guard self.checkID == id, self.w.enabled, Provider.current == service else { return }
        self.verified = service
        self.message = "收到回复 · " + reply.prefix(56)
      } catch {
        guard self.checkID == id else { return }
        self.message = (error as? ConnectError)?.message ?? "未能连接，请先在助手中登录并检查网络。"
      }
      self.checkTask = nil
      self.render()
    }
    render()
  }
}
