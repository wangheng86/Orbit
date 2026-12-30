import AppKit

private final class SpaceContent: NSView {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    bounds.fill()
  }
}

private final class SpaceBar: NSView {
  var parts: [(Int, NSColor)] = [] { didSet { needsDisplay = true } }
  override func draw(_ dirtyRect: NSRect) {
    let total = parts.reduce(0) { $0 + $1.0 }
    guard total > 0 else { return }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
      .addClip()
    var edge: CGFloat = 0
    for (amount, color) in parts where amount > 0 {
      let width = CGFloat(amount) / CGFloat(total) * bounds.width
      color.setFill()
      R(x: edge, y: 0, width: width, height: bounds.height).fill()
      edge += width
    }
  }
}

private final class SpaceRow: NSTableCellView {
  private let name = NSTextField(labelWithString: "")
  private let amount = NSTextField(labelWithString: "")
  private let path = NSTextField(labelWithString: "")
  private let hint = NSTextField(labelWithString: "")
  private let bar = SpaceBar()
  private var important = false
  override var isFlipped: Bool { true }
  override var backgroundStyle: NSView.BackgroundStyle {
    didSet { updateColors() }
  }
  private func updateColors() {
    let selected = backgroundStyle == .emphasized
    name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
    amount.textColor = name.textColor
    path.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    hint.textColor =
      selected ? .alternateSelectedControlTextColor : important ? .labelColor : .secondaryLabelColor
  }
  init(detail: Bool) {
    super.init(frame: .zero)
    identifier = NSUserInterfaceItemIdentifier(detail ? "location" : "product")
    name.font = .systemFont(ofSize: 13, weight: .medium)
    amount.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    amount.alignment = .right
    path.font = .systemFont(ofSize: 11)
    hint.font = .systemFont(ofSize: 11, weight: .medium)
    for field in [name, amount, path, hint] {
      field.lineBreakMode = .byTruncatingMiddle
      addSubview(field)
    }
    addSubview(bar)
    bar.isHidden = detail
    path.isHidden = !detail
    hint.isHidden = !detail
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    let width = bounds.width - 16
    let amountWidth = max(60, ceil(amount.intrinsicContentSize.width) + 2)
    amount.frame = R(x: width + 8 - amountWidth, y: 8, width: amountWidth, height: 18)
    if bar.isHidden {
      name.frame = R(x: 8, y: 7, width: 122, height: 19)
      hint.frame = R(x: 136, y: 9, width: max(1, width - 216), height: 17)
      path.frame = R(x: 8, y: 29, width: width, height: 17)
    } else {
      name.frame = R(x: 8, y: 7, width: max(1, width - amountWidth - 6), height: 19)
      bar.frame = R(x: 8, y: 31, width: width, height: 4)
    }
  }
  func bind(_ product: ApplicationSpace.Product, maxSize: Int) {
    name.stringValue = product.name
    amount.stringValue = bytes(product.size)
    needsLayout = true
    bar.parts = [
      (product.size, product.shared ? .systemPurple : .controlAccentColor),
      (maxSize - product.size, .quaternaryLabelColor),
    ]
    toolTip = product.name + " · " + amount.stringValue
    setAccessibilityLabel(toolTip)
    updateColors()
  }
  func bind(_ location: ApplicationSpace.Location) {
    let info = location.info
    important = info.recovery == .protect
    name.stringValue = info.category.rawValue
    amount.stringValue = bytes(location.size)
    needsLayout = true
    path.stringValue = (location.path as NSString).abbreviatingWithTildeInPath
    hint.stringValue =
      info.category == .shared ? info.products.joined(separator: "、") : info.recovery.rawValue
    hint.font = .systemFont(ofSize: 11, weight: important ? .semibold : .regular)
    if important {
      let text = NSMutableAttributedString(
        string: "⚠︎  ", attributes: [.foregroundColor: NSColor.systemOrange])
      text.append(NSAttributedString(string: info.recovery.rawValue))
      hint.attributedStringValue = text
    }
    toolTip = [
      location.path, info.products.joined(separator: "、"),
      name.stringValue + " · " + info.basis.rawValue,
      info.recovery.rawValue, amount.stringValue,
    ].joined(separator: "\n")
    setAccessibilityLabel(toolTip)
    updateColors()
  }
}

/// Owned by the all-space view for one scan. Closing cancels pending work; a completed
/// report can be reopened without walking the tree again.
@MainActor
final class ApplicationSpacePanel: NSObject, NSTableViewDelegate, NSTableViewDataSource,
  NSSearchFieldDelegate
{
  private weak var map: MapView?
  private let scanID: UUID
  private weak var root: Node?
  private var task: Task<Void, Never>?
  private var request: UUID?
  private(set) var report: ApplicationSpace?
  private(set) var products = [ApplicationSpace.Product]()
  private(set) var locations = [ApplicationSpace.Location]()
  private var categories: [AppAttribution.Category] = []
  private var hints: [AppAttribution.Recovery] = []
  private var typedRows = [ApplicationSpace.Location]()
  let sheet = NSPanel(
    contentRect: R(x: 0, y: 0, width: 826, height: 554), styleMask: [.titled], backing: .buffered,
    defer: false)
  private let content = SpaceContent(frame: R(x: 0, y: 0, width: 826, height: 554))
  private let body = SpaceContent(frame: R(x: 0, y: 88, width: 826, height: 406))
  private let scope = NSTextField(labelWithString: "")
  private let totals = NSTextField(labelWithString: "")
  private let allocation = SpaceBar()
  private let status = NSTextField(labelWithString: "")
  private let spinner = NSProgressIndicator()
  let search = NSSearchField()
  let apps = NSTableView(), detail = NSTableView()
  private let title = NSTextField(labelWithString: "")
  private let total = NSTextField(labelWithString: "")
  private let breakdown = SpaceBar()
  private let legend = NSTextField(labelWithString: "")
  let types = NSPopUpButton(frame: .zero, pullsDown: false)
  let recovery = NSPopUpButton(frame: .zero, pullsDown: false)
  private let count = NSTextField(labelWithString: "")
  private let placeholder = NSTextField(labelWithString: "")
  private let note = NSTextField(labelWithString: "")
  private let done = NSButton(title: "完成", target: nil, action: nil)
  private let locate = NSButton(title: "在图中定位", target: nil, action: nil)
  private var switching = false

  init(_ map: MapView) {
    self.map = map
    self.scanID = map.workspace.scanID
    self.root = map.root
    super.init()
    sheet.title = "应用空间总览"
    sheet.contentView = content
    sheet.isReleasedWhenClosed = false
    let heading = NSTextField(labelWithString: "应用空间总览")
    heading.font = .systemFont(ofSize: 19, weight: .semibold)
    heading.frame = R(x: 22, y: 16, width: 180, height: 26)
    scope.font = .systemFont(ofSize: 12)
    scope.textColor = .secondaryLabelColor
    scope.lineBreakMode = .byTruncatingMiddle
    scope.frame = R(x: 22, y: 45, width: 296, height: 18)
    totals.frame = R(x: 308, y: 29, width: 496, height: 21)
    totals.alignment = .right
    totals.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    allocation.frame = R(x: 22, y: 71, width: 782, height: 7)
    for v: NSView in [
      heading, scope, totals, allocation, body, spinner, status, note, locate, done,
    ] { content.addSubview(v) }
    spinner.style = .spinning
    spinner.isDisplayedWhenStopped = false
    spinner.frame = R(x: 397, y: 230, width: 32, height: 32)
    status.frame = R(x: 25, y: 277, width: 776, height: 44)
    status.alignment = .center
    status.textColor = .secondaryLabelColor
    status.maximumNumberOfLines = 2
    search.frame = R(x: 19, y: 8, width: 235, height: 28)
    search.placeholderString = "搜索应用或工具"
    search.delegate = self
    search.setAccessibilityLabel("搜索应用或工具")
    let divider = NSBox()
    divider.boxType = .separator
    divider.frame = R(x: 271, y: 8, width: 1, height: 385)
    title.font = .systemFont(ofSize: 18, weight: .semibold)
    title.lineBreakMode = .byTruncatingMiddle
    title.frame = R(x: 292, y: 8, width: 370, height: 25)
    total.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
    total.alignment = .right
    total.frame = R(x: 662, y: 8, width: 142, height: 25)
    breakdown.frame = R(x: 292, y: 42, width: 512, height: 9)
    legend.frame = R(x: 292, y: 60, width: 512, height: 19)
    legend.font = .systemFont(ofSize: 12)
    legend.lineBreakMode = .byTruncatingTail
    types.frame = R(x: 288, y: 88, width: 172, height: 26)
    types.target = self
    types.action = #selector(filterType)
    types.setAccessibilityLabel("按数据类型筛选")
    recovery.frame = R(x: 468, y: 88, width: 188, height: 26)
    recovery.target = self
    recovery.action = #selector(filterRecovery)
    recovery.setAccessibilityLabel("按恢复提示筛选")
    count.font = .systemFont(ofSize: 12)
    count.textColor = .secondaryLabelColor
    count.alignment = .right
    count.frame = R(x: 662, y: 94, width: 142, height: 18)
    placeholder.frame = R(x: 294, y: 172, width: 508, height: 35)
    placeholder.alignment = .center
    placeholder.textColor = .secondaryLabelColor
    for v: NSView in [
      divider, search, title, total, breakdown, legend, types, recovery, count, placeholder,
    ] {
      body.addSubview(v)
    }
    configure(apps, frame: R(x: 8, y: 43, width: 255, height: 355), height: 44, label: "关联产品，按占用降序")
    configure(
      detail, frame: R(x: 279, y: 120, width: 538, height: 278), height: 53, label: "数据位置，按占用降序")
    detail.target = self
    detail.doubleAction = #selector(openLocation)
    let separator = NSBox()
    separator.boxType = .separator
    separator.frame = R(x: 0, y: 495, width: 826, height: 1)
    content.addSubview(separator)
    note.font = .systemFont(ofSize: 11)
    note.textColor = .secondaryLabelColor
    note.frame = R(x: 22, y: 516, width: 556, height: 21)
    for b in [done, locate] {
      b.target = self
      b.bezelStyle = .rounded
    }
    done.action = #selector(close)
    done.keyEquivalent = "\u{1b}"
    done.frame = R(x: 720, y: 507, width: 86, height: 36)
    locate.frame = R(x: 590, y: 507, width: 118, height: 36)
    locate.action = #selector(openLocation)
    locate.keyEquivalent = "\r"
  }

  private func configure(_ table: NSTableView, frame: R, height: CGFloat, label: String) {
    let scroll = NSScrollView(frame: frame)
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    table.headerView = nil
    table.style = .inset
    table.backgroundColor = .clear
    table.rowHeight = height
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    let column = NSTableColumn(identifier: .init("space"))
    column.width = frame.width - 22
    table.addTableColumn(column)
    table.delegate = self
    table.dataSource = self
    table.allowsEmptySelection = false
    table.setAccessibilityLabel(label)
    scroll.documentView = table
    body.addSubview(scroll)
    table.sizeLastColumnToFit()
  }

  private var current: Bool {
    guard let map, !map.scanning, map.workspace.scanID == scanID, map.root === root,
      map.recentScope == nil
    else { return false }
    return true
  }
  func show() {
    guard current, let map, let window = map.window, window.attachedSheet == nil,
      let source = map.source, let root, let store = root.storage
    else { return }
    let limited = map.lastScope ?? map.limited
    map.clearFocus()
    scope.stringValue = (limited ? "受限扫描" : "完整扫描") + " · " + root.name + " · " + bytes(root.size)
    scope.toolTip = source.path + "\n" + map.workspace.coverage
    window.beginSheet(sheet)
    if report != nil {
      sheet.makeFirstResponder(search)
      return
    }
    let snapshot = FrozenRoot(entry: root.entry, store: store, title: root.name)
    let token = UUID()
    request = token
    body.isHidden = true
    status.isHidden = false
    locate.isHidden = true
    done.title = "取消"
    spinner.startAnimation(nil)
    status.stringValue = "正在汇总扫描结果…"
    note.stringValue = "仅在本机核对，无需再次扫描。"
    let update: @Sendable () -> Void = { [weak self] in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.request == token else { return }
        self.status.stringValue = "正在核对应用与共享容器…"
      }
    }
    task = Task.detached(priority: .userInitiated) { [weak self] in
      do {
        let data = try await ApplicationSpace.build(
          snapshot, source: source.path, index: AttributionIndex(limited: limited),
          resolving: update)
        try Task.checkCancellation()
        await self?.finish(data, token: token)
      } catch {
        if !Task.isCancelled { await self?.finish(nil, token: token) }
      }
    }
  }

  private func finish(_ data: ApplicationSpace?, token: UUID) {
    guard request == token, current, sheet.sheetParent != nil else { return }
    request = nil
    task = nil
    spinner.stopAnimation(nil)
    done.title = "完成"
    guard let data else {
      status.stringValue = "无法汇总本次扫描。请关闭后重试。"
      return
    }
    report = data
    let summary = NSMutableAttributedString()
    let parts: [(String, Int, NSColor)] = [
      ("应用与工具", data.assigned, .controlAccentColor),
      ("共享", data.shared, .systemPurple), ("其他", data.other, .secondaryLabelColor),
    ]
    for (i, part) in parts.enumerated() {
      summary.append(
        NSAttributedString(
          string: (i == 0 ? "" : "    ") + "● ", attributes: [.foregroundColor: part.2]))
      summary.append(
        NSAttributedString(
          string: part.0 + " " + bytes(part.1), attributes: [.foregroundColor: NSColor.labelColor]))
    }
    totals.attributedStringValue = summary
    totals.toolTip = "共享容器只统计一次。其他包括普通文件、未识别或仅名称相符的项目。"
    allocation.parts = [
      (data.assigned, .controlAccentColor), (data.shared, .systemPurple),
      (data.other, .quaternaryLabelColor),
    ]
    note.stringValue = "每个文件只计一次，父目录已扣除单列的子项。占用不代表可清理空间。"
    if data.products.isEmpty {
      status.stringValue = data.total == 0 ? "本次扫描没有可统计的占用。" : "本次扫描没有明确关联的应用或工具。\n可以尝试扫描更大的目录范围。"
      return
    }
    status.isHidden = true
    locate.isHidden = false
    body.isHidden = false
    refreshSearch()
    sheet.makeFirstResponder(search)
  }

  @objc func close() {
    request = nil
    task?.cancel()
    task = nil
    spinner.stopAnimation(nil)
    sheet.sheetParent?.endSheet(sheet)
  }

  func controlTextDidChange(_ obj: Notification) { refreshSearch() }
  func refreshSearch() {
    let text = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    products =
      report?.products.filter { p in
        text.isEmpty || p.name.localizedCaseInsensitiveContains(text)
          || p.locations.contains {
            $0.info.products.contains { $0.localizedCaseInsensitiveContains(text) }
          }
      } ?? []
    reload(apps, count: products.count)
    selectProduct()
  }
  private func reload(_ table: NSTableView, count: Int) {
    switching = true
    table.reloadData()
    table.sizeLastColumnToFit()
    if count > 0 {
      table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      table.scrollRowToVisible(0)
    }
    switching = false
  }

  private func selectProduct() {
    let selected = products.indices.contains(apps.selectedRow)
    for v: NSView in [title, total, breakdown, legend, types, recovery, count] {
      v.isHidden = !selected
    }
    placeholder.isHidden = selected
    placeholder.stringValue = "没有匹配的应用或工具"
    types.removeAllItems()
    categories = []
    guard selected else {
      filterType()
      return
    }
    let p = products[apps.selectedRow]
    title.stringValue = p.name
    title.toolTip = p.name
    total.stringValue = bytes(p.size)
    let totals = p.categories
    categories = totals.map { $0.0 }
    let colors: [NSColor] = [.controlAccentColor, .systemTeal, .systemPurple, .secondaryLabelColor]
    var pieces = Array(totals.prefix(3)).map { ($0.0.rawValue, $0.1) }
    if totals.count > 3 { pieces.append(("其他", totals.dropFirst(3).reduce(0) { $0 + $1.1 })) }
    breakdown.parts = pieces.enumerated().map { ($1.1, colors[$0]) }
    let line = NSMutableAttributedString()
    for (i, part) in pieces.enumerated() {
      line.append(
        NSAttributedString(
          string: (i == 0 ? "" : "   ") + "● ", attributes: [.foregroundColor: colors[i]]))
      line.append(
        NSAttributedString(
          string: part.0 + " " + bytes(part.1), attributes: [.foregroundColor: NSColor.labelColor]))
    }
    legend.attributedStringValue = line
    legend.toolTip = totals.map { $0.0.rawValue + "  " + bytes($0.1) }.joined(separator: "\n")
    types.addItem(withTitle: "全部数据类型")
    for (key, value) in totals { types.addItem(withTitle: key.rawValue + "  ·  " + bytes(value)) }
    types.isEnabled = categories.count > 1
    types.selectItem(at: 0)
    filterType()
  }
  @objc func filterType() {
    let selected = types.indexOfSelectedItem - 1
    let rows =
      products.indices.contains(apps.selectedRow) ? products[apps.selectedRow].locations : []
    typedRows =
      categories.indices.contains(selected)
      ? rows.filter { $0.info.category == categories[selected] } : rows
    var values = [AppAttribution.Recovery: Int]()
    for row in typedRows { values[row.info.recovery, default: 0] += row.size }
    hints = AppAttribution.Recovery.allCases.filter { values[$0] != nil }
    recovery.removeAllItems()
    recovery.addItem(withTitle: "全部恢复提示")
    for key in hints {
      let name = key.rawValue.components(separatedBy: " · ").first ?? key.rawValue
      recovery.addItem(withTitle: name + "  ·  " + bytes(values[key] ?? 0))
    }
    recovery.selectItem(at: 0)
    recovery.isEnabled = hints.count > 1
    filterRecovery()
  }
  @objc func filterRecovery() {
    let index = recovery.indexOfSelectedItem - 1
    locations =
      hints.indices.contains(index)
      ? typedRows.filter { $0.info.recovery == hints[index] } : typedRows
    count.stringValue = "\(locations.count) 项  ·  " + bytes(locations.reduce(0) { $0 + $1.size })
    reload(detail, count: locations.count)
    locate.isEnabled = locations.indices.contains(detail.selectedRow)
  }
  func numberOfRows(in tableView: NSTableView) -> Int {
    tableView === apps ? products.count : locations.count
  }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let second = tableView === detail
    let id = NSUserInterfaceItemIdentifier(second ? "location" : "product")
    let cell =
      tableView.makeView(withIdentifier: id, owner: self) as? SpaceRow ?? SpaceRow(detail: second)
    if second {
      cell.bind(locations[row])
    } else {
      cell.bind(products[row], maxSize: products.first?.size ?? 0)
    }
    return cell
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !switching else { return }
    if notification.object as? NSTableView === apps {
      selectProduct()
    } else {
      locate.isEnabled = locations.indices.contains(detail.selectedRow)
    }
  }

  @objc func openLocation() {
    guard current, let map, let root, locations.indices.contains(detail.selectedRow) else { return }
    let row = locations[detail.selectedRow]
    var node = root
    for i in row.route {
      guard node.children.indices.contains(i) else { return }
      node = node.children[i]
    }
    close()
    let destination = node.folder ? node : node.parent
    map.go(destination)
    if !node.folder, map.current === destination, map.divider?.chat == nil {
      let index = node.rank
      map.divider?.setShown(true, animated: false)
      if map.fileMode {
        map.rankingControl.selectedSegment = 0
        map.changeRanking()
      }
      if map.rankedNode(index) === node {
        map.panel.rows.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        map.panel.rows.scrollRowToVisible(index)
      }
    }
  }
}
