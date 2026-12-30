import AppKit

final class Click: NSObject {
  let body: (NSControl) -> Void
  init(_ body: @escaping (NSControl) -> Void) { self.body = body }
  @objc func invoke(_ sender: NSControl) { body(sender) }
}
private final class PreferencesDocument: NSView { override var isFlipped: Bool { true } }
final class StackPage: NSStackView {
  var actions = [Click]()
  var width: CGFloat = 500
  override var isFlipped: Bool { true }
  init(_ w: CGFloat) {
    super.init(frame: .zero)
    width = w
    orientation = .vertical
    alignment = .leading
    spacing = 13
    translatesAutoresizingMaskIntoConstraints = false
    widthAnchor.constraint(equalToConstant: w).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
  func bind(_ c: NSControl, _ f: @escaping (NSControl) -> Void) {
    let click = Click(f)
    actions.append(click)
    c.target = click
    c.action = #selector(Click.invoke(_:))
  }
  func clear() {
    for v in arrangedSubviews {
      removeArrangedSubview(v)
      v.removeFromSuperview()
    }
    actions.removeAll()
  }
  func title(_ text: String, large: Bool = false) {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: large ? 22 : 14, weight: large ? .bold : .semibold)
    addArrangedSubview(field)
  }
  func note(_ text: String) {
    let field = NSTextField(wrappingLabelWithString: text)
    field.font = .systemFont(ofSize: 12)
    field.textColor = .secondaryLabelColor
    field.isSelectable = true
    field.preferredMaxLayoutWidth = width
    field.widthAnchor.constraint(equalToConstant: width).isActive = true
    addArrangedSubview(field)
  }
  func divider() {
    let line = NSBox()
    line.boxType = .separator
    line.widthAnchor.constraint(equalToConstant: width).isActive = true
    addArrangedSubview(line)
  }
  func button(_ text: String, _ f: @escaping () -> Void) -> NSButton {
    let b = NSButton(title: text, target: nil, action: nil)
    b.bezelStyle = .rounded
    bind(b) { _ in f() }
    return b
  }
  func row(_ label: String, _ controls: NSView...) {
    let text = NSTextField(labelWithString: label)
    text.lineBreakMode = .byTruncatingMiddle
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let stack = NSStackView(views: [text] + controls)
    stack.distribution = .fill
    stack.spacing = 8
    stack.widthAnchor.constraint(equalToConstant: width).isActive = true
    addArrangedSubview(stack)
  }
  func toggle(_ text: String, _ value: Bool, _ update: @escaping (Bool) -> Void) {
    let control = NSSwitch()
    control.state = value ? .on : .off
    control.setAccessibilityLabel(text)
    bind(control) { update(($0 as! NSSwitch).state == .on) }
    row(text, control)
  }
  func choose(_ label: String, _ names: [String], _ index: Int, _ update: @escaping (Int) -> Void) {
    let menu = NSPopUpButton(frame: .zero, pullsDown: false)
    menu.addItems(withTitles: names)
    menu.selectItem(at: names.indices.contains(index) ? index : 0)
    menu.setAccessibilityLabel(label)
    bind(menu) { update(($0 as! NSPopUpButton).indexOfSelectedItem) }
    row(label, menu)
  }
}

@MainActor
final class OrbitSettings: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
  static let pages = ["通用", "外观", "扫描", "AI 连接", "协作权限", "隐私与安全", "清理", "开发者", "关于与诊断", "提示词模板"]
  let symbols = [
    "gearshape", "paintpalette", "externaldrive", "sparkles", "arrow.left.arrow.right",
    "hand.raised", "trash", "terminal", "info.circle", "text.quote",
  ]
  let window = NSWindow(
    contentRect: R(x: 0, y: 0, width: 760, height: 550),
    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
  let table = NSTableView()
  let page = StackPage(510)
  let scroll = NSScrollView()
  unowned let w: Workspace
  static let order = [0, 1, 2, 6, 3, 9, 4, 5, 7, 8]
  lazy var templateEditor = TemplateEditor(w.preferences)
  var selected = 3
  var expandChoices = false
  var verified: Provider?
  var checkTask: Task<Void, Never>?
  var checkID = UUID()
  func windowWillClose(_ notification: Notification) {
    cancelCheck()
    message = ""
  }
  var promptOpen = false
  var message = ""
  init(_ workspace: Workspace) {
    w = workspace
    super.init()
    window.title = "Orbit 设置"
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.center()
    let side = NSScrollView(frame: R(x: 0, y: 0, width: 185, height: 550))
    side.drawsBackground = false
    let backing = NSVisualEffectView(frame: side.bounds)
    backing.material = .sidebar
    backing.blendingMode = .behindWindow
    table.addTableColumn(NSTableColumn(identifier: .init("section")))
    table.headerView = nil
    table.setAccessibilityLabel("设置分类")
    table.style = .inset
    table.rowHeight = 35
    table.intercellSpacing = NSSize(width: 0, height: 3)
    table.delegate = self
    table.dataSource = self
    table.allowsEmptySelection = false
    table.backgroundColor = .clear
    side.documentView = table
    backing.addSubview(side)
    window.contentView!.addSubview(backing)
    scroll.frame = R(x: 185, y: 0, width: 575, height: 550)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    let document = PreferencesDocument(frame: scroll.bounds)
    document.addSubview(page)
    scroll.documentView = document
    window.contentView!.addSubview(scroll)
    NSLayoutConstraint.activate([
      page.topAnchor.constraint(equalTo: document.topAnchor, constant: 24),
      page.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
    ])
    table.reloadData()
  }
  func numberOfRows(in tableView: NSTableView) -> Int { Self.pages.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let image = NSImageView(
      image: NSImage(systemSymbolName: symbols[Self.order[row]], accessibilityDescription: nil)!)
    image.contentTintColor = .controlAccentColor
    image.widthAnchor.constraint(equalToConstant: 22).isActive = true
    let label = NSTextField(labelWithString: Self.pages[Self.order[row]])
    let stack = NSStackView(views: [image, label, NSView()])
    stack.spacing = 7
    stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)
    return stack
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    guard table.selectedRow >= 0 else { return }
    selected = Self.order[table.selectedRow]
    render()
    scroll.contentView.scroll(to: .zero)
    if selected == 3 || selected == 7 { w.discover() }
  }
  func show(_ index: Int? = nil) {
    let i = index ?? selected
    let row = Self.order.firstIndex(of: i)!
    if table.selectedRow != row {
      table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    } else {
      render()
      if i == 3 || i == 7 { w.discover() }
    }
    window.makeKeyAndOrderFront(nil)
  }
  func windowDidBecomeKey(_ notification: Notification) { refreshIfVisible() }
  func refreshIfVisible() {
    guard selected != 9, window.isVisible, !promptOpen, window.attachedSheet == nil else { return }
    render()
  }
  func confirm(_ title: String, _ detail: String, _ action: @escaping () -> Void) {
    guard window.attachedSheet == nil else { return }
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "继续")
    alert.beginSheetModal(for: window) { if $0 == .alertSecondButtonReturn { action() } }
  }
  func render() {
    let d = w.preferences
    let m = w.map
    let p = page
    p.clear()
    p.title(Self.pages[selected], large: true)
    switch selected {
    case 0:
      p.title("启动与浏览")
      p.choose("启动时", ["显示欢迎页", "选择文件夹"], d.bool(forKey: "OrbitOpenAtStart") ? 1 : 0) {
        d.set($0 == 1, forKey: "OrbitOpenAtStart")
      }
      p.choose("首次扫描后的排行", ["当前层级", "全部文件"], d.bool(forKey: "OrbitFileMode") ? 1 : 0) {
        d.set($0 == 1, forKey: "OrbitFileMode")
      }
      p.choose(
        "排行时间", ActivityMetric.allCases.map(\.rawValue), m.panel.timeMenu.indexOfSelectedItem
      ) { i in
        m.panel.timeMenu.selectItem(at: i)
        m.panel.changeMetric()
      }
      p.divider()
      p.note("退出后清空扫描、待清理列表与问答。启动时不会自动扫描磁盘。")
    case 1:
      p.choose("外观", ["跟随系统", "浅色", "深色"], d.integer(forKey: "OrbitAppearance")) { i in
        styles.selectStyle(styles.items[i])
      }
      p.choose(
        "图表配色", ChartTheme.allCases.map(\.title), themes.items.firstIndex { $0.state == .on } ?? 0
      ) { i in themes.performActionForItem(at: i) }
      p.choose("窗口布局", ["标准", "专注 · 隐藏排行"], d.bool(forKey: "OrbitFocus") ? 1 : 0) { i in
        d.set(i == 1, forKey: "OrbitFocus")
        if !m.panel.reviewing, m.source != nil { m.divider?.setShown(i == 0, animated: true) }
      }
      p.row(
        "排行宽度",
        p.button("恢复默认") {
          if let host = m.divider {
            host.resizePanel(host.bounds.width * 0.34)
            host.rememberWidth()
          }
        })
      p.note("按 ⌘\\ 临时切换排行。动画遵循系统的减弱动态效果设置。")
    case 2:
      p.choose("下次扫描范围", ["受限扫描", "完整扫描"], m.limited ? 0 : 1) { [weak self] i in
        m.modes.selectedSegment = i
        m.selectScanScope()
        self?.render()
      }
      p.note("受限扫描跳过部分敏感目录。完整扫描会尝试访问更多位置，可能触发系统权限提示。切换范围不会更改系统授权。")
      p.row("完全磁盘访问权限 · 未核实", p.button("打开系统设置…") { m.openSettings() })
      p.divider()
      p.title("最近一次扫描")
      p.note(w.coverage.isEmpty ? "暂无扫描结果" : w.coverage)
      p.note("扫描只读取元数据。近期活动默认使用文件时间，手动核对时才读取系统事件。")
    case 3: assistants()
    case 4:
      p.toggle("启用 AI 协作", d.bool(forKey: "OrbitEnabled")) { [unowned self] on in
        d.set(on, forKey: "OrbitEnabled")
        w.paused = false
        w.reconfigure()
      }
      p.toggle("允许本机 CLI 和 MCP 请求访问", d.bool(forKey: "OrbitMCP")) { [unowned self] on in
        d.set(on, forKey: "OrbitMCP")
        w.reconfigure()
      }
      for (label, key) in [
        ("授权时可允许跟随选区", "OrbitFollow"), ("授权时可允许协同展示", "OrbitShow"), ("授权时可允许临时标注", "OrbitMarks"),
      ] {
        p.toggle(label, d.bool(forKey: key)) { [unowned self] on in
          d.set(on, forKey: key)
          if !on { w.sharing.revokeAll() }
        }
      }
      p.row(
        "AI 建议 · " + (d.bool(forKey: "OrbitSuggest") ? "可授权" : "已关闭"),
        p.button("清理设置…") { [unowned self] in show(6) })
      p.note("默认仅后台分析。每个连接都需单独授权。点击、滚动或按键可接管展示。助手无法改变清理勾选或执行清理。")
      p.divider()
      p.row(
        w.paused ? "已暂停" : w.sharing.running ? "正在监听本机请求" : "未共享",
        p.button(w.paused ? "恢复" : "暂停并断开") { [unowned self] in
          w.paused.toggle()
          w.reconfigure()
        })
      p.row(
        "已授权 · " + String(w.sharing.active.count), p.button("管理授权…") { [unowned self] in show(5) })
      if let problem = w.sharing.problem { p.note(problem) }
    case 5:
      p.title("工具权限 · 应用内问答")
      for (key, label) in [(ChatTools.webKey, "允许助手原生联网搜索"), (ChatTools.scanKey, "允许助手查询当前扫描结果")] {
        p.toggle(label, d.bool(forKey: key)) { [unowned self] value in
          d.set(value, forKey: key)
          d.set(true, forKey: "OrbitNativeToolConsent")
          d.set(true, forKey: "OrbitChatConsent")
          w.questions.reset(keepReferences: true)
        }
      }
      p.note(
        "由已验证的 Codex、DeepSeek Harness 或 WorkBuddy Code 自行搜索。服务可能收到问题或引用中的信息并计费。扫描查询可返回本次扫描内其他项目。更改权限会停止问答并清空对话。"
      )
      p.divider()
      p.title("问答共享范围")
      for (key, label) in [("OrbitChatNames", "附带文件和目录名称"), ("OrbitChatPaths", "附带脱敏路径和应用线索")] {
        p.toggle(label, d.bool(forKey: key)) { [unowned self] value in
          d.set(value, forKey: key)
          d.set(true, forKey: "OrbitChatConsent")
          w.questions.reset(keepReferences: true)
        }
      }
      p.note("问答会附带引用项目的元数据和最近对话。更改共享选项会清空当前对话。发送前可点眼睛查看内容。")
      p.divider()
      p.title("外部助手")
      p.toggle("授权时可选择共享文件名", d.bool(forKey: "OrbitAllowNames")) { [unowned self] on in
        d.set(on, forKey: "OrbitAllowNames")
        if !on { w.sharing.revokeAll() }
      }
      p.note("默认仅共享统计，按连接授权。数据可能被客户端发给远端模型，撤权无法收回已经发送的信息。")
      p.divider()
      p.title("正在共享的目录")
      if w.sharing.active.isEmpty { p.note("没有正在共享的目录。") }
      for (id, name) in w.sharing.active {
        p.row(
          name + " · " + id.uuidString.prefix(6),
          p.button("撤销") { [unowned self] in w.sharing.revoke(id) })
      }
      p.row("", p.button("断开全部并停止问答") { [unowned self] in w.disconnect() })
    case 6:
      p.title("AI 建议")
      p.toggle("允许添加建议并按连接授权", d.bool(forKey: "OrbitSuggest")) { [unowned self] on in
        d.set(on, forKey: "OrbitSuggest")
        if !on {
          w.suggestions.clear()
          w.sharing.revokeAll()
        }
        if w.map.panel.reviewing { w.map.panel.review.refreshSuggestions() }
        render()
      }
      p.row(
        "待审阅 · " + String(w.suggestions.items.count),
        p.button("清空未采纳建议…") { [unowned self] in
          confirm("清空未采纳的建议？", "人工列表和已采纳的项目保持不变。") { [unowned self] in w.suggestions.clear() }
        })
      p.note("建议不会自动勾选。人工父目录已覆盖的项目不能重复采纳。若建议目录包含人工子项，请先单独处理子项。关闭建议会断开共享。")
      p.divider()
      p.title("只能由你在 Orbit 中确认")
      p.row("移入废纸篓", NSTextField(labelWithString: "按住 1.2 秒"))
      p.row("永久删除", NSTextField(labelWithString: "按住 2 秒"))
      p.note("鼠标或空格键持续按住才会执行。提前松开、移出或按 Esc 取消。移入废纸篓失败不会改用永久删除。")
      p.divider()
      p.note("筛选视图中的文件夹包含未显示的内容。清理前请核对完整目录。AI 无法勾选、确认或执行这些操作。")
    case 7: developer()
    case 9: templateEditor.install(p)
    default:
      p.title("Orbit 2.0 Beta 9")
      p.note("Apple Silicon · macOS 26 及以上\n诊断记录仅保留在内存中，最多 100 条，不记录问题、文件名或完整路径。")
      p.row(
        "最近活动", p.button("刷新") { [unowned self] in render() },
        p.button("清空") { [unowned self] in
          w.clearActivity()
          render()
        })
      p.row(
        "",
        p.button("复制诊断摘要") { [unowned self] in
          let board = NSPasteboard.general
          board.clearContents()
          board.setString(w.calls.joined(separator: "\n"), forType: .string)
        },
        p.button("恢复默认偏好…") { [unowned self] in
          confirm("恢复默认偏好？", "将断开所有共享，保留已安装组件、外部注册和服务配置。") { [unowned self] in
            for k in [
              "OrbitAppearance", "OrbitChartTheme", "OrbitRankWidth", "OrbitTimeMetric",
              "OrbitOpenAtStart", "OrbitFileMode", "OrbitFocus", "OrbitEnabled", "OrbitMCP",
              ChatTools.webKey, ChatTools.scanKey, "OrbitToolConsent", "OrbitNativeToolConsent",
              PromptTemplate.key, "OrbitChatWeb",
              "OrbitChatConsent", "OrbitManualReferences", "OrbitChatNames", "OrbitChatPaths",
              "OrbitSuggest", "OrbitAllowNames", "OrbitFollow", "OrbitShow", "OrbitMarks",
              "scanProtectedLocations",
            ] { d.removeObject(forKey: k) }
            styles.apply(0)
            themes.performActionForItem(at: 0)
            m.modes.selectedSegment = 0
            m.selectScanScope()
            m.panel.timeMenu.selectItem(at: 0)
            m.panel.changeMetric()
            m.divider?.preferred = 0
            w.paused = false
            w.reconfigure()
          }
        })
      p.note(w.calls.isEmpty ? "暂无记录" : w.calls.reversed().joined(separator: "\n"))
    }
    window.contentView?.layoutSubtreeIfNeeded()
    scroll.documentView?.setFrameSize(
      NSSize(
        width: scroll.contentSize.width,
        height: max(scroll.contentSize.height, page.fittingSize.height + 54)))
    scroll.reflectScrolledClipView(scroll.contentView)
  }
  func developer() {
    let p = page
    let i = w.installer
    let r = i.registration
    p.title("MCP · 本机标准输入输出")
    p.note(r.binary.path + "\n参数  mcp serve")
    p.row(
      w.sharing.running ? "可接受访问请求" : "桥接已关闭", p.button("协作设置…") { [unowned self] in show(4) },
      p.button("测试连接") { i.run(r.binary, action: "test") }, p.button("复制配置") { i.copyConfig() })
    let known = w.matches.first { $0.product.name == "Codex" }?.commands ?? []
    let chosen = w.preferences.string(forKey: "OrbitCodexPath").map { URL(fileURLWithPath: $0) }
    let exe = chosen ?? known.first
    p.row(
      "Codex",
      p.button("指定程序…") { [unowned self] in
        let panel = NSOpenPanel()
        panel.beginSheetModal(for: window) { [unowned self] response in
          if response == .OK, let url = panel.url {
            w.preferences.set(url.path, forKey: "OrbitCodexPath")
            render()
          }
        }
      },
      p.button("自动检测") { [unowned self] in
        w.preferences.removeObject(forKey: "OrbitCodexPath")
        w.discover()
      })
    if let exe {
      p.note(exe.path)
      func action(_ title: String, _ command: String) -> NSButton {
        let b = p.button(title) { [unowned self] in
          confirm(
            title + "？",
            "将运行 " + exe.path + "\n"
              + (command == "version"
                ? "--version"
                : "用户级 MCP 服务 orbit · " + r.binary.path + " mcp serve\n仅改动 Orbit 注册项。")
          ) { i.run(exe, action: command) }
        }
        b.isEnabled = !i.busy
        return b
      }
      p.row("", action("检查版本", "version"), action("注册 MCP", "add"), action("移除注册", "remove"))
    } else {
      p.note("未发现 Codex，可手动选择可执行文件。")
    }
    p.divider()
    p.title("命令行工具")
    p.note(r.link.path)
    let installed = r.linkTarget() == r.binary.path
    p.row(
      installed ? "已安装" : r.linkTarget() == nil ? "未安装" : "路径已改变",
      p.button(installed ? "卸载 CLI" : "安装或修复 CLI") { [unowned self] in
        confirm(installed ? "移除命令行链接？" : "创建命令行链接？", r.link.path + "\n→ " + r.binary.path) {
          i.link(installed)
        }
      })
    if !i.message.isEmpty { p.note(i.message) }
  }
}
