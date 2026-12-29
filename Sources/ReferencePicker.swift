import AppKit

// Traverse the immutable scan on a worker. Materialize only matched UI nodes.
extension FrozenRoot {
  func matches(_ term: String, job: Operation) -> [[Int]] {
    var stack: [(OrbitEntry, Int)] = [(entry, 0)]
    var path = [Int]()
    var found = [[Int]]()
    while let (row, index) = stack.last, !job.isCancelled {
      guard let directory = row.directory?.pointee, let items = directory.items,
        index < Int(directory.count)
      else {
        stack.removeLast()
        if !path.isEmpty { path.removeLast() }
        continue
      }
      stack[stack.count - 1].1 += 1
      let child = items[index]
      if let name = child.name,
        term.isEmpty || String(cString: name).localizedCaseInsensitiveContains(term)
      {
        found.append(path + [index])
        if found.count == 40 { break }
      }
      if child.directory != nil && !term.isEmpty {
        path.append(index)
        stack.append((child, 0))
      }
    }
    return found
  }
}

@MainActor
final class ReferencePicker: NSViewController, NSTableViewDataSource, NSTableViewDelegate,
  NSSearchFieldDelegate, NSPopoverDelegate
{
  weak var panel: QuestionPanel?
  weak var root: Node?
  private let popup = NSPopover()
  let search = NSSearchField()
  let table = NSTableView()
  private let hint = NSTextField(labelWithString: "")
  private var job: BlockOperation?
  private(set) var matches = [Node]()
  override func loadView() {
    view = NSView(frame: R(x: 0, y: 0, width: 330, height: 295))
    search.frame = R(x: 12, y: 251, width: 306, height: 30)
    search.placeholderString = "搜索扫描结果中的文件或文件夹"
    search.delegate = self
    view.addSubview(search)
    table.addTableColumn(NSTableColumn(identifier: .init("node")))
    table.headerView = nil
    table.rowHeight = 39
    table.style = .inset
    table.delegate = self
    table.dataSource = self
    table.target = self
    table.action = #selector(accept)
    table.setAccessibilityLabel("引用扫描项目")
    let scroll = NSScrollView(frame: R(x: 0, y: 26, width: 330, height: 220))
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    table.backgroundColor = .clear
    scroll.documentView = table
    view.addSubview(scroll)
    hint.font = .systemFont(ofSize: 11)
    hint.textColor = .secondaryLabelColor
    hint.frame = R(x: 14, y: 4, width: 302, height: 19)
    view.addSubview(hint)
  }
  func show(_ owner: QuestionPanel) {
    panel = owner
    root = owner.w.map.root
    popup.contentViewController = self
    popup.behavior = .transient
    popup.delegate = self
    popup.show(relativeTo: owner.input.bounds, of: owner.input, preferredEdge: .minY)
    search.stringValue = ""
    view.window?.makeFirstResponder(search)
    reload()
  }
  func close() {
    job?.cancel()
    popup.performClose(nil)
  }
  func popoverDidClose(_ notification: Notification) {
    job?.cancel()
    matches = []
    root = nil
    table.reloadData()
    popup.contentViewController = nil
  }
  func controlTextDidChange(_ notification: Notification) { reload() }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    switch command {
    case #selector(NSResponder.cancelOperation(_:)):
      close()
      return true
    case #selector(NSResponder.insertNewline(_:)):
      accept()
      return true
    case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
      if !matches.isEmpty {
        let step = command == #selector(NSResponder.moveUp(_:)) ? -1 : 1
        let next = min(matches.count - 1, max(0, table.selectedRow + step))
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
      }
      return true
    default: return false
    }
  }
  func reload() {
    job?.cancel()
    matches = []
    table.reloadData()
    guard let root, let storage = root.storage else {
      hint.stringValue = "请先扫描目录"
      return
    }
    let term = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let snapshot = FrozenRoot(entry: root.entry, store: storage, title: root.name)
    let op = BlockOperation()
    job = op
    hint.stringValue = "正在查找…"
    op.addExecutionBlock { [weak self, weak op] in
      guard let op, !op.isCancelled else { return }
      let rows = snapshot.matches(term, job: op)
      DispatchQueue.main.async {
        guard let self, !op.isCancelled, let root = self.root, root === self.panel?.w.map.root
        else { return }
        self.matches = rows.map { $0.reduce(root) { $0.children[$1] } }
        self.table.reloadData()
        if !self.matches.isEmpty {
          self.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
          self.table.scrollRowToVisible(0)
        }
        self.hint.stringValue =
          rows.isEmpty ? "没有匹配项目" : rows.count == 40 ? "显示前 40 项，请细化搜索" : "↑ ↓ 选择，回车添加引用"
      }
    }
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.1) {
      if !op.isCancelled { op.start() }
    }
  }
  func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView?
  {
    let node = matches[row]
    let cell = NSTableCellView()
    let icon = NSImageView(
      image: NSImage(
        systemSymbolName: node.folder ? "folder" : "doc", accessibilityDescription: nil)!)
    icon.frame = R(x: 4, y: 9, width: 21, height: 21)
    cell.addSubview(icon)
    let label = NSTextField(labelWithString: node.name)
    label.frame = R(x: 32, y: 19, width: 250, height: 18)
    label.lineBreakMode = .byTruncatingMiddle
    cell.addSubview(label)
    let path = node.path.dropLast().map(\.name).joined(separator: "/")
    let detail = NSTextField(labelWithString: node.amount + "  ·  " + path)
    detail.frame = R(x: 32, y: 2, width: 250, height: 16)
    detail.font = .systemFont(ofSize: 11)
    detail.textColor = .secondaryLabelColor
    detail.lineBreakMode = .byTruncatingMiddle
    cell.toolTip = path + "/" + node.name
    cell.addSubview(detail)
    return cell
  }
  @objc func accept() {
    guard let panel, root === panel.w.map.root, matches.indices.contains(table.selectedRow) else {
      return
    }
    let node = matches[table.selectedRow]
    close()
    panel.attach(node)
    panel.window?.makeFirstResponder(panel.input)
  }
}
