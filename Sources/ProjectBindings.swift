import AppKit

/// Local preferences only. Never fall back to matching a directory by basename.
@MainActor enum ProjectBindings {
  private static let key = "OrbitFolderAssociations.v1"
  static func load() -> [String: ProjectBinding] {
    guard let data = Preferences.store.data(forKey: key) else { return [:] }
    return (try? JSONDecoder().decode([String: ProjectBinding].self, from: data)) ?? [:]
  }

  static func save(_ value: ProjectBinding?, at path: String) throws {
    var values = load()
    values[AttributionRequest.canonical(path)] = value
    if values.isEmpty {
      Preferences.store.removeObject(forKey: key)
    } else {
      Preferences.store.set(try JSONEncoder().encode(values), forKey: key)
    }
  }

  static func path(_ node: Node, in map: MapView) -> String? {
    guard node.folder, node.groupStart == nil, node.canQueryUsage, node.entry.fileID != 0,
      !map.scanning, map.recentScope == nil, let url = map.diskURL(node)
    else { return nil }
    let path = AttributionRequest.canonical(url.path)
    return allowed(path) ? path : nil
  }

  static func allowed(_ path: String) -> Bool {
    ProjectEvidence.eligible(path, home: NSHomeDirectory()) && !path.hasSuffix(".app")
      && !path.contains(".app/")
  }

  static func card(_ node: Node, path: String, map: MapView, fallback: AppAttribution?)
    -> AppAttribution?
  {
    guard map.recentScope == nil, fallback?.category != .shared else { return nil }
    let report = map.recent.overview?.report
    let rules = report == nil ? load() : [:]
    // A delayed preview can use structural evidence before opening the overview.
    // Only inspect the ancestor chain in the existing snapshot, never launchd or disk.
    let preview = report == nil && fallback == nil
    if report == nil && rules.isEmpty && !preview { return nil }
    var candidate: ProjectEvidence?
    var inspected = 0
    var key = AttributionRequest.canonical(path)
    var cursor: Node? = node
    while let current = cursor {
      if let report, let info = report.boundaries[key] {
        guard
          info.basis == .workspace || info.basis == .deployment || info.basis == .service
            || info.basis == .manual
        else { return nil }
        let type = node.folder ? nil : ProjectSpace.type(forFile: node.name)
        if [.repository, .environment, .packages, .build].contains(info.category) {
          return info.protectingFile(node.folder ? nil : node.name)
        }
        if let type, !(type == .archive && info.category == .backup) {
          return .init(
            products: info.products, category: type, basis: info.basis, evidence: info.evidence)
        }
        return info
      }
      if let rule = rules[key], rule.matches(current.entry) {
        let type = node.folder ? nil : ProjectSpace.type(forFile: node.name)
        return .init(
          products: [rule.name],
          category: type ?? fallback?.category ?? rule.evidence.defaultCategory, basis: .manual,
          hint: type == nil ? fallback?.recovery : nil)
      }
      if preview && current.folder {
        let name = (key as NSString).lastPathComponent
        if ProjectEvidence.stopsDiscovery(name) {
          candidate = nil
        } else if inspected < 8, ProjectEvidence.eligible(key, home: NSHomeDirectory()) {
          inspected += 1
          if let owner = ProjectEvidence.detect(current.entry, path: key, name: name) {
            candidate = owner
          }
        }
      }
      key = (key as NSString).deletingLastPathComponent
      cursor = current.parent
    }
    if let candidate {
      let type = node.folder ? nil : ProjectSpace.type(forFile: node.name)
      return .init(
        products: [candidate.name], category: type ?? candidate.defaultCategory,
        basis: candidate.basis, evidence: candidate.reason)
    }
    return nil
  }

  static func edit(_ node: Node, in map: MapView, parent: NSWindow) {
    guard let path = path(node, in: map), parent.attachedSheet == nil else { return }
    let scanID = map.workspace.scanID
    let saved = load()
    let old = saved[path]
    let alert = NSAlert()
    alert.messageText = "关联到应用或项目"
    alert.informativeText =
      (path as NSString).abbreviatingWithTildeInPath + "\n仅修改本机的归属标签，覆盖此目录及子项的自动判断。不会移动文件。"
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    if old != nil { alert.addButton(withTitle: "解除关联") }
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 348, height: 110))
    let options = NSPopUpButton(
      frame: NSRect(x: 0, y: 77, width: 348, height: 28), pullsDown: false)
    let name = NSTextField(frame: NSRect(x: 3, y: 4, width: 342, height: 25))
    name.placeholderString = "输入名称"
    name.stringValue = node.name
    name.setAccessibilityLabel("归属名称")
    let kind = NSSegmentedControl(
      labels: ["项目或服务", "应用"], trackingMode: .selectOne, target: nil, action: nil)
    kind.selectedSegment = 0
    kind.frame = NSRect(x: 0, y: 40, width: 348, height: 26)
    var choices = [String: ProjectBinding]()
    for rule in saved.values { choices[rule.groupID] = rule }
    for item in map.recent.overview?.report?.products ?? [] {
      guard !item.shared, item.domain == .application || item.domain == .project,
        let id = item.groupID
      else { continue }
      choices[id] = .init(
        name: item.name, groupID: id, application: item.domain == .application,
        fileID: node.entry.fileID, created: node.entry.created)
    }
    let sorted = choices.values.sorted {
      $0.name == $1.name
        ? $0.groupID < $1.groupID : $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    options.addItem(withTitle: "新建关联…")
    options.setAccessibilityLabel("选择已有归属或新建")
    for (i, rule) in sorted.enumerated() {
      let suffix =
        rule.groupID.hasPrefix("/")
        ? "  ·  " + (rule.groupID as NSString).abbreviatingWithTildeInPath : ""
      let title = (rule.application ? "应用" : "项目") + "  ·  " + rule.name + suffix
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      options.menu?.addItem(item)
      if rule.groupID == old?.groupID && old?.matches(node.entry) == true {
        options.selectItem(at: i + 1)
      }
    }
    let control = BindingChoice(options, name, kind, sorted)
    control.update()
    for v: NSView in [options, kind, name] { view.addSubview(v) }
    alert.accessoryView = view
    alert.beginSheetModal(for: parent) { [weak map, control] response in
      guard let map, map.workspace.scanID == scanID, self.path(node, in: map) == path else {
        return
      }
      let rule: ProjectBinding?
      if response == .alertThirdButtonReturn && old != nil {
        rule = nil
      } else if response == .alertFirstButtonReturn {
        let title = ProjectEvidence.clean(name.stringValue)
        guard !title.isEmpty else {
          map.footer.confirm("未保存，请填写名称")
          return
        }
        let chosen = control.selection
        rule = .init(
          name: title, groupID: chosen?.groupID ?? "manual/" + UUID().uuidString,
          application: kind.selectedSegment == 1, fileID: node.entry.fileID,
          created: node.entry.created)
      } else {
        return
      }
      do { try save(rule, at: path) } catch {
        map.footer.confirm("未能保存关联")
        return
      }
      map.clearFocus()
      map.recent.overview?.invalidate()
      map.footer.confirm(rule == nil ? "已解除关联" : "已保存关联")
    }
  }
}

@MainActor private final class BindingChoice: NSObject {
  let options: NSPopUpButton
  let name: NSTextField
  let kind: NSSegmentedControl
  let rules: [ProjectBinding]
  var selection: ProjectBinding? {
    let i = options.indexOfSelectedItem - 1
    return rules.indices.contains(i) ? rules[i] : nil
  }
  init(
    _ options: NSPopUpButton, _ name: NSTextField, _ kind: NSSegmentedControl,
    _ rules: [ProjectBinding]
  ) {
    self.options = options
    self.name = name
    self.kind = kind
    self.rules = rules
    super.init()
    options.target = self
    options.action = #selector(update)
  }
  @objc func update() {
    name.isEnabled = selection == nil
    kind.isEnabled = selection == nil
    if let selection {
      name.stringValue = selection.name
      kind.selectedSegment = selection.application ? 1 : 0
    }
  }
}
