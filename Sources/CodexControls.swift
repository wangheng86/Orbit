import AppKit

// Choices belong to this Orbit panel. The assistant's settings file is never edited.
@MainActor final class CodexControls: NSObject {
  var changed:(()->Void)?
  let model = NSButton()
  let effort = NSButton()
  private(set) var catalog: CodexCatalog?
  private(set) var choice = CodexSelection()
  private var loading: Task<Void, Never>?
  private var failed = false
  private var busy = false
  private var visible = false
  private var generation = UUID()
  var effective: CodexSelection {
    guard visible else { return CodexSelection() }
    var result = choice
    if result.model != nil && result.effort == nil {
      result.effort = catalog?.current(choice)?.standard
    }
    return result
  }
  override init() {
    super.init()
    // A launch-only choice; never write to the assistant's or the user's preferences.
    if let initial=UserDefaults.standard.volatileDomain(forName:UserDefaults.argumentDomain)["OrbitInitialCodexModel"] as? String,NativeSearch.models.contains(initial){
      choice=CodexSelection(model:initial)
    }
    for (control, title, action) in [
      (model, "切换模型", #selector(openModels)), (effort, "思考强度", #selector(openEfforts)),
    ] {
      control.setAccessibilityLabel(title)
      control.target = self
      control.action = action
      control.isBordered = false
      control.font = .systemFont(ofSize: 12, weight: .medium)
      control.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
      control.imagePosition = .imageTrailing
      control.imageHugsTitle = true
      control.alignment = .left
      control.cell?.lineBreakMode = .byTruncatingTail
      control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
  }
  func update(visible: Bool, busy: Bool) {
    self.busy = busy
    self.visible = visible
    if !visible {
      generation = UUID()
      loading?.cancel()
      loading = nil
      catalog = nil
      failed = false
    } else if catalog == nil && loading == nil && !failed && !busy {
      load()
    }
    refresh()
  }
  private func load() {
    let key = UUID()
    generation = key
    failed = false
    loading = Task { [weak self] in
      let data = try? await AgentSession().models()
      guard let self, self.generation == key else { return }
      self.catalog = data
      self.failed = data == nil
      self.loading = nil
      self.refresh()
      self.changed?()
    }
  }
  private func refresh() {
    model.isHidden = !visible
    effort.isHidden = !visible
    let entry = catalog?.current(choice)
    let level = effective.effort ?? catalog?.effort ?? entry?.standard
    model.title =
      entry?.title ?? choice.model ?? catalog?.configured ?? (failed ? "重试读取模型" : "跟随 Codex")
    effort.title = level.map { "思考 · " + CodexSelection.title($0) } ?? "思考强度"
    model.toolTip = failed ? "读取失败，点击重试。仍可按当前设置发送。" : "模型 · " + model.title
    effort.toolTip = "切换思考强度"
    model.isEnabled = !busy && loading == nil
    effort.isEnabled = !busy && (entry?.efforts.isEmpty == false || choice.effort != nil)
    model.setAccessibilityValue(model.title)
    effort.setAccessibilityValue(effort.title)
  }
  func chooseModel(_ id: String?) {
    guard !busy, id == nil || catalog?.models.contains(where: { $0.id == id }) == true else {
      return
    }
    if choice.model != id { choice = CodexSelection(model: id);changed?() }
    refresh()
  }
  func chooseEffort(_ value: String?) {
    guard !busy else { return }
    if let value, catalog?.current(choice)?.efforts.contains(value) != true { return }
    choice.effort = value
    refresh()
  }
  private func option(_ title: String, _ id: String?, _ selected: String?, _ action: Selector)
    -> NSMenuItem
  {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.representedObject = id
    item.state = id == selected ? .on : .off
    return item
  }
  @objc private func selectModel(_ item: NSMenuItem) {
    chooseModel(item.representedObject as? String)
  }
  @objc private func selectEffort(_ item: NSMenuItem) {
    chooseEffort(item.representedObject as? String)
  }
  @objc private func reload() {
    load()
    refresh()
  }
  @objc private func openModels() {
    guard let menu = modelMenu() else {
      reload()
      return
    }
    menu.popUp(
      positioning: menu.items.first { $0.state == .on }, at: NSPoint(x: 0, y: model.bounds.midY),
      in: model)
  }
  func modelMenu() -> NSMenu? {
    guard let catalog else { return nil }
    let menu = NSMenu()
    menu.addItem(.sectionHeader(title: "模型"))
    menu.addItem(option("跟随 Codex", nil, choice.model, #selector(selectModel)))
    menu.addItem(.separator())
    for entry in catalog.models {
      menu.addItem(option(entry.title, entry.id, choice.model, #selector(selectModel)))
    }
    menu.addItem(.separator())
    menu.addItem(withTitle: "刷新模型列表", action: #selector(reload), keyEquivalent: "").target = self
    return menu
  }
  func effortMenu() -> NSMenu {
    let menu = NSMenu()
    menu.addItem(.sectionHeader(title: "思考强度"))
    menu.addItem(
      option(choice.model == nil ? "跟随 Codex" : "模型默认", nil, choice.effort, #selector(selectEffort))
    )
    menu.addItem(.separator())
    for level in catalog?.current(choice)?.efforts ?? [] {
      menu.addItem(
        option(CodexSelection.title(level), level, choice.effort, #selector(selectEffort)))
    }
    return menu
  }
  @objc private func openEfforts() {
    let menu = effortMenu()
    menu.popUp(
      positioning: menu.items.first { $0.state == .on }, at: NSPoint(x: 0, y: effort.bounds.midY),
      in: effort)
  }
}
