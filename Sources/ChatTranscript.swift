import AppKit

// Keep each turn independent so new deltas do not reparse earlier Markdown
// or replace text the user is selecting in a previous reply.
@MainActor final class ChatTranscript: NSView {
  override var isFlipped: Bool { true }
  private var rows = [MessagePair]()
  #if ORBIT_TEST
    var string: String { rows.map(\.visibleText).joined(separator: "\n") }
  #endif
  func show(_ turns: [(String, String, String?)], agent: String, streaming: Bool) {
    let newTurn = streaming && rows.count < turns.count
    let follow = newTurn || atBottom
    while rows.count > turns.count { rows.removeLast().removeFromSuperview() }
    for (index, turn) in turns.enumerated() {
      if rows.count == index {
        let row = MessagePair(frame: .zero)
        addSubview(row)
        rows.append(row)
      }
      rows[index].configure(turn, agent: agent, active: streaming && index == turns.count - 1)
    }
    arrange(follow: follow)
  }
  var atBottom: Bool {
    guard let clip = enclosingScrollView?.contentView else { return true }
    return frame.height - clip.bounds.maxY < 24
  }
  func arrange(follow: Bool? = nil) {
    guard let scroll = enclosingScrollView, scroll.contentSize.width > 40 else { return }
    let pinned = follow ?? atBottom
    let width = scroll.contentSize.width
    var y: CGFloat = 14
    for row in rows {
      y += row.place(width: width - 18, at: y) + 20
    }
    let height = max(scroll.contentSize.height, y - 10)
    if frame.width != width || frame.height != height {
      setFrameSize(NSSize(width: width, height: height))
    }
    if pinned {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, height - scroll.contentSize.height)))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
  }
}

private final class MessagePair: NSView {
  override var isFlipped: Bool { true }
  private let bubble = NSBox()
  private let question = NSTextView(frame: .zero)
  private let text = NSTextView(frame: .zero)
  private let name = NSTextField(labelWithString: "")
  private let detail = NSTextField(labelWithString: "")
  private let copyReply = NSButton()
  private var source: String?
  private var cachedWidth: CGFloat = 0
  private var active = false
  private var feedback: DispatchWorkItem?
  var visibleText: String {
    question.string + "\n" + name.stringValue
      + (detail.stringValue.isEmpty ? "" : " · " + detail.stringValue) + "\n" + text.string
  }
  override init(frame: NSRect) {
    super.init(frame: frame)
    bubble.boxType = .custom
    bubble.borderWidth = 0
    bubble.cornerRadius = 15
    bubble.fillColor = NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? .white.withAlphaComponent(0.09) : .black.withAlphaComponent(0.055)
    }
    for v in [question, text] {
      v.isEditable = false
      v.isSelectable = true
      v.isRichText = false
      v.drawsBackground = false
      v.isAutomaticLinkDetectionEnabled = false
      v.textContainerInset = .zero
      v.textContainer?.lineFragmentPadding = 0
      v.textContainer?.widthTracksTextView = false
      v.isVerticallyResizable = false
      v.isHorizontallyResizable = false
    }
    question.setAccessibilityLabel("我的消息")
    name.font = .systemFont(ofSize: 13, weight: .semibold)
    detail.font = .systemFont(ofSize: 11.5)
    detail.textColor = .secondaryLabelColor
    detail.lineBreakMode = .byTruncatingMiddle
    copyReply.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制回复")
    copyReply.isBordered = false
    copyReply.contentTintColor = .secondaryLabelColor
    copyReply.toolTip = "复制 Markdown 回复"
    copyReply.setAccessibilityLabel("复制回复")
    copyReply.target = self
    copyReply.action = #selector(copyMessage)
    for v: NSView in [bubble, question, name, detail, text, copyReply] { addSubview(v) }
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func copyMessage() {
    guard let source, !source.isEmpty, !active else { return }
    let board = NSPasteboard.general
    board.clearContents()
    guard board.setString(source, forType: .string) else { return }
    feedback?.cancel()
    copyReply.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
    let reset = DispatchWorkItem { [weak self] in
      self?.copyReply.image = NSImage(
        systemSymbolName: "doc.on.doc", accessibilityDescription: "复制回复")
    }
    feedback = reset
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: reset)
  }
  func configure(_ pair: (String, String, String?), agent: String, active: Bool) {
    guard
      question.string != pair.0 || source != pair.1 || self.active != active
        || name.stringValue != agent || detail.stringValue != (pair.2 ?? "")
    else { return }
    cachedWidth = 0
    self.active = active
    if question.string != pair.0 {
      let style = NSMutableParagraphStyle()
      style.lineSpacing = 2
      question.textStorage?.setAttributedString(
        NSAttributedString(
          string: pair.0,
          attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
          ]))
    }
    name.stringValue = agent
    detail.stringValue = pair.2 ?? ""
    detail.toolTip = pair.2
    text.setAccessibilityLabel(agent + " 的回复")
    copyReply.isHidden = active || pair.1.isEmpty
    source = pair.1
    if pair.1.isEmpty {
      text.textStorage?.setAttributedString(
        NSAttributedString(
          string: "正在思考…",
          attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
          ]))
    } else {
      let rich = NSMutableAttributedString(attributedString: ChatMarkdown.render(pair.1))
      if rich.string.hasSuffix("\n") {
        rich.deleteCharacters(in: NSRange(location: rich.length - 1, length: 1))
      }
      text.textStorage?.setAttributedString(rich)
    }
  }
  private func measure(_ view: NSTextView, width: CGFloat) -> NSSize {
    guard let manager = view.layoutManager, let container = view.textContainer else { return .zero }
    container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
    manager.ensureLayout(for: container)
    let used = manager.usedRect(for: container)
    return NSSize(width: ceil(used.width), height: ceil(used.height) + 1)
  }
  func place(width: CGFloat, at y: CGFloat) -> CGFloat {
    if cachedWidth == width {
      setFrameOrigin(NSPoint(x: 9, y: y))
      return frame.height
    }
    cachedWidth = width
    let maxText = floor(width * 0.85) - 24
    let w = min(maxText, max(12, ceil(question.attributedString().size().width) + 2))
    let h = measure(question, width: w).height
    bubble.frame = R(x: width - w - 24, y: 0, width: w + 24, height: h + 16)
    question.frame = R(x: width - w - 12, y: 8, width: w, height: h)
    let header = h + 30
    let labelWidth = min(ceil(name.fittingSize.width) + 2, width * 0.52)
    name.frame = R(x: 0, y: header, width: labelWidth, height: 18)
    detail.frame = R(x: labelWidth + 5, y: header + 1, width: width - labelWidth - 32, height: 17)
    copyReply.frame = R(x: width - 23, y: header - 3, width: 24, height: 23)
    let replyHeight = measure(text, width: width).height
    text.frame = R(x: 0, y: header + 24, width: width, height: replyHeight)
    frame = R(x: 9, y: y, width: width, height: text.frame.maxY)
    return frame.height
  }
}
