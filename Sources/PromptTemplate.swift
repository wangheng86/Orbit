import AppKit

enum PromptTemplate {
  static let key = "OrbitQuestionTemplate"
  static let standard = """
    结合元数据和历史问答理解追问，优先回答本轮问题。使用用户的语言简明回答。

    首次分析文件时，先说明它可能属于哪个应用，以及判断的把握程度。再解释依据、仍需核实的信息、移动它可能产生的影响，以及如何安全地验证。

    把推测和事实分开。没有直接证据时明确说未知，不要断言应用一定依赖这个文件。
    """
  static func value(_ prefs: UserDefaults) -> String {
    let text = prefs.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return text.isEmpty ? standard : text
  }
}

@MainActor final class TemplateEditor: NSObject, NSTextViewDelegate {
  let input = NSTextView(frame: R(x: 0, y: 0, width: 480, height: 245))
  private let state = NSTextField(labelWithString: "")
  private let scroll = NSScrollView()
  private let prefs: UserDefaults
  private let restore = NSButton(title: "恢复默认模板", target: nil, action: nil)
  init(_ prefs: UserDefaults) {
    self.prefs = prefs
    super.init()
    input.isRichText = false
    input.allowsUndo = true
    input.isAutomaticQuoteSubstitutionEnabled = false
    input.isAutomaticDashSubstitutionEnabled = false
    input.font = .systemFont(ofSize: 14)
    input.textContainerInset = NSSize(width: 10, height: 10)
    input.isVerticallyResizable = true
    input.autoresizingMask = .width
    input.textContainer?.widthTracksTextView = true
    input.setAccessibilityLabel("问答提示词模板")
    input.delegate = self
    scroll.borderType = .bezelBorder
    scroll.hasVerticalScroller = true
    scroll.documentView = input
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.widthAnchor.constraint(equalToConstant: 510).isActive = true
    scroll.heightAnchor.constraint(equalToConstant: 246).isActive = true
    state.font = .systemFont(ofSize: 12)
    state.textColor = .secondaryLabelColor
    restore.target = self
    restore.action = #selector(resetTemplate)
    restore.bezelStyle = .rounded
  }
  func install(_ page: StackPage) {
    page.note("设置助手的分析重点、回答语言和格式。修改自动保存在本机，从下一条提问开始生效，适用于所有问答助手。")
    page.addArrangedSubview(scroll)
    let row = NSStackView(views: [state, NSView(), restore])
    row.widthAnchor.constraint(equalToConstant: page.width).isActive = true
    page.addArrangedSubview(row)
    page.divider()
    page.note("Orbit 会自动附上本轮问题和获准共享的上下文。模板不能修改工具权限或清理规则。模板内容会随问题发送，请勿填写密钥或隐私信息。")
    let value = PromptTemplate.value(prefs)
    if input.string != value { input.string = value }
    update()
  }
  func textDidChange(_ notification: Notification) {
    guard !input.hasMarkedText() else { return }
    let value = input.string.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty || value == PromptTemplate.standard {
      prefs.removeObject(forKey: PromptTemplate.key)
    } else {
      prefs.set(value, forKey: PromptTemplate.key)
    }
    update()
  }
  private func update() {
    let custom = prefs.string(forKey: PromptTemplate.key) != nil
    state.stringValue = custom ? "已自动保存 · " + String(input.string.count) + " 字" : "使用默认模板"
    restore.isEnabled = input.string != PromptTemplate.standard
  }
  @objc func resetTemplate() {
    input.insertText(
      PromptTemplate.standard,
      replacementRange: NSRange(location: 0, length: (input.string as NSString).length))
    prefs.removeObject(forKey: PromptTemplate.key)
    update()
  }
}
