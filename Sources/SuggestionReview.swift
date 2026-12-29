import AppKit

extension PendingReview {
  @objc func selectSection() {
    guard confirmation == nil, panel?.cleaning == false else { return }
    window?.makeFirstResponder(sections)
    refresh()
  }
  func refreshSuggestions() {
    guard let p = panel, let w = p.map?.workspace else { return }
    let count = w.suggestions.items.count
    sections.setLabel("人工 · " + String(p.pending.entries.count), forSegment: 0)
    sections.setLabel("AI 建议 · " + String(count), forSegment: 1)
    sections.isHidden = !w.suggestions.enabled && !showingSuggestions
    heading.isHidden = !sections.isHidden
    suggestions.isHidden = !showingSuggestions
    if showingSuggestions {
      for v: NSView in [
        clear, amount, caption, scroll, note, trash, alternate, packageIcon, empty, emptyTitle,
      ] { v.isHidden = true }
      trash.isEnabled = false
      alternate.isEnabled = false
      suggestions.reload()
    } else {
      suggestions.releaseRows()
    }
    needsLayout = true
  }
}

final class SuggestionReview: NSView, NSTableViewDataSource, NSTableViewDelegate {
  weak var panel: RankPanel?
  let table = NSTableView()
  let list = NSScrollView()
  let detail = NSScrollView()
  let field = NSTextView()
  let hint = NSTextField(labelWithString: "")
  let ignore = NSButton(title: "忽略", target: nil, action: nil)
  let accept = NSButton(title: "采纳到人工列表…", target: nil, action: nil)
  var rows = [Suggestion]()
  private var verification: Task<Void, Never>?
  override var isFlipped: Bool { true }
  func setup(_ panel: RankPanel) {
    self.panel = panel
    isHidden = true
    table.headerView = nil
    table.style = .inset
    table.rowHeight = 54
    table.backgroundColor = .clear
    table.allowsMultipleSelection = true
    table.addTableColumn(NSTableColumn(identifier: .init("proposals")))
    table.delegate = self
    table.dataSource = self
    table.setAccessibilityLabel("AI 建议，支持多选")
    list.documentView = table
    field.isEditable = false
    field.drawsBackground = false
    field.font = .systemFont(ofSize: 13)
    field.textColor = .labelColor
    field.textContainerInset = NSSize(width: 5, height: 6)
    field.autoresizingMask = .width
    field.isVerticallyResizable = true
    field.textContainer?.widthTracksTextView = true
    field.setAccessibilityLabel("建议详情与完整目录影响")
    detail.documentView = field
    for scroll in [list, detail] {
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
    }
    hint.font = .systemFont(ofSize: 12)
    hint.textColor = .secondaryLabelColor
    hint.alignment = .center
    hint.lineBreakMode = .byTruncatingTail
    for b in [accept, ignore] {
      b.target = self
      b.controlSize = .large
    }
    ignore.action = #selector(dismissRows)
    accept.action = #selector(preview)
    for v: NSView in [list, detail, hint, ignore, accept] { addSubview(v) }
  }
  override func layout() {
    super.layout()
    let w = bounds.width
    let h = bounds.height
    guard w > 200, h > 170 else { return }
    hint.frame = R(x: 10, y: 3, width: w - 20, height: 22)
    let top = floor((h - 85) * 0.54) + 30
    list.frame = R(x: 0, y: 30, width: w, height: top - 30)
    table.sizeLastColumnToFit()
    detail.frame = R(x: 10, y: top + 3, width: w - 20, height: max(0, h - top - 65))
    field.setFrameSize(
      NSSize(
        width: detail.contentSize.width, height: max(field.frame.height, detail.contentSize.height))
    )
    ignore.frame = R(x: 12, y: h - 51, width: 90, height: 38)
    accept.frame = R(x: 106, y: h - 51, width: w - 118, height: 38)
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.separatorColor.setFill()
    R(x: 16, y: list.frame.maxY, width: max(0, bounds.width - 32), height: 0.5).fill()
  }
  func releaseRows() {
    verification?.cancel()
    verification = nil
    rows = []
    table.deselectAll(nil)
    table.reloadData()
    field.string = ""
  }
  func reload() {
    table.deselectAll(nil)
    rows = panel?.map?.workspace.suggestions.items ?? []
    table.reloadData()
    update()
  }
  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
  func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
    let s = rows[row]
    let cell = NSTableCellView()
    let conflict = panel?.pending.conflict(s.node)
    let name = NSTextField(labelWithString: s.node.name)
    let caption = NSTextField(labelWithString: conflict ?? (s.source + " · " + bytes(s.node.size)))
    name.font = .systemFont(ofSize: 14, weight: .medium)
    caption.font = .systemFont(ofSize: 12)
    caption.textColor = conflict == nil ? .secondaryLabelColor : .systemOrange
    cell.frame = R(x: 0, y: 0, width: max(80, tableView.bounds.width - 28), height: 54)
    for (i, f) in [name, caption].enumerated() {
      f.frame = R(x: 6, y: i == 0 ? 27 : 6, width: cell.bounds.width - 12, height: 20)
      f.lineBreakMode = .byTruncatingMiddle
      f.autoresizingMask = .width
      cell.addSubview(f)
    }
    cell.toolTip = s.details(in: panel?.map)
    return cell
  }
  var selected: [Suggestion] {
    table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
  }
  func tableViewSelectionDidChange(_ notification: Notification) { update() }
  func update() {
    let chosen = selected
    let conflict = chosen.compactMap { panel?.pending.conflict($0.node) }.first
    let overlap = chosen.contains { a in
      chosen.contains { b in a.id != b.id && a.node.contains(b.node) }
    }
    let issue = conflict ?? (overlap ? "选择项重叠，请分开审阅" : nil)
    hint.stringValue = issue ?? (rows.isEmpty ? "暂无 AI 建议" : "建议不计入清理合计，采纳后仍需手动勾选")
    field.string =
      chosen.isEmpty
      ? (rows.isEmpty
        ? "在「设置 → 清理」允许 AI 建议后，可从应用内问答添加，也可对单个连接授权。" : "选择建议查看理由、依据和风险。按住 ⌘ 可多选。请核实助手提供的信息。")
      : chosen.map { $0.details(in: panel?.map) }.joined(separator: "\n\n")
    field.scrollToBeginningOfDocument(nil)
    ignore.isEnabled = !chosen.isEmpty && verification == nil
    accept.isEnabled = ignore.isEnabled && issue == nil
  }
  @objc func dismissRows() {
    guard let panel, panel.reviewing, panel.review.showingSuggestions, !panel.cleaning,
      window?.attachedSheet == nil
    else { return }
    panel.map?.workspace.suggestions.discard(Set(selected.map(\.id)))
  }
  @objc func preview() {
    guard let panel, let w = panel.map?.workspace, let window, window.attachedSheet == nil,
      accept.isEnabled, panel.review.showingSuggestions
    else { return }
    let chosen = selected
    let ids = Set(chosen.map(\.id))
    let version = panel.pending.version
    let session = panel.review.reviewSession
    let a = NSAlert()
    a.messageText = "将 \(chosen.count) 项加入人工列表？"
    a.informativeText = "采纳后均不勾选。文件夹包含全部子项，包括筛选时未显示的内容。以下理由和风险由助手提供，请自行核实。"
    let scroll = NSScrollView(
      frame: R(x: 0, y: 0, width: 420, height: chosen.count > 1 ? 270 : 200))
    let text = NSTextView(frame: scroll.bounds)
    text.isEditable = false
    text.isSelectable = false
    text.autoresizingMask = .width
    text.textContainerInset = NSSize(width: 6, height: 6)
    text.font = .systemFont(ofSize: 13)
    text.string = chosen.map { $0.details(in: panel.map) }.joined(separator: "\n\n")
    scroll.hasVerticalScroller = true
    scroll.documentView = text
    text.scrollToBeginningOfDocument(nil)
    a.accessoryView = scroll
    a.addButton(withTitle: "取消")
    a.addButton(withTitle: "采纳（不勾选）")
    a.window.initialFirstResponder = a.buttons.first
    a.beginSheetModal(for: window) { [weak self] response in
      guard let self, response == .alertSecondButtonReturn, panel.review.reviewSession == session
      else { return }
      self.hint.stringValue = "正在核对项目身份和完整目录…"
      self.ignore.isEnabled = false
      self.accept.isEnabled = false
      self.verification = Task { [weak self] in
        guard let self else { return }
        do {
          try await w.suggestions.adopt(ids, version: version)
          self.verification = nil
          self.update()
          self.hint.stringValue = "已采纳 \(ids.count) 项，请到人工列表核对并勾选"
        } catch {
          guard !Task.isCancelled else { return }
          self.verification = nil
          self.update()
          self.hint.stringValue = error.localizedDescription
          self.field.string = error.localizedDescription
        }
      }
    }
  }
}
