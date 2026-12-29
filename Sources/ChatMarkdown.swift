import AppKit

// Text only. Never create attachments, fetch images or activate model-supplied URLs.
enum ChatMarkdown {
  static func render(_ text: String) -> NSAttributedString {
    let out = NSMutableAttributedString()
    var fence: String?
    let lines = text.components(separatedBy: .newlines)
    var columns = [String]()
    func cells(_ source: String) -> [String] {
      let row = source.trimmingCharacters(in: .whitespaces)
      guard row.hasPrefix("|"), row.hasSuffix("|"), row.count > 2 else { return [] }
      return row.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false).map
      { $0.trimmingCharacters(in: .whitespaces) }
    }
    for (index, part) in lines.enumerated() {
      let raw = String(part)
      var line = raw.trimmingCharacters(in: .whitespaces)
      if fence == nil {
        let fields = cells(line)
        if !columns.isEmpty && fields.count == columns.count {
          if fields.allSatisfy({ $0.range(of: "^:?-{2,}:?$", options: .regularExpression) != nil })
          {
            continue
          }
          line = zip(columns, fields).map { "**" + $0 + "** " + $1 }.joined(separator: "   ·   ")
        } else {
          columns = []
          if fields.count > 1, index + 1 < lines.count {
            let sep = cells(lines[index + 1])
            if sep.count == fields.count
              && sep.allSatisfy({ $0.range(of: "^:?-{2,}:?$", options: .regularExpression) != nil })
            {
              columns = fields
              continue
            }
          }
        }
      }
      let marker = String(line.prefix(3))
      if marker == "```" || marker == "~~~" {
        if fence == nil {
          fence = marker
          continue
        }
        if fence == marker {
          fence = nil
          continue
        }
      }
      let style = NSMutableParagraphStyle()
      style.lineSpacing = 3
      style.paragraphSpacing = 4
      var size: CGFloat = 14
      var bold = false
      var color = NSColor.labelColor
      let code = fence != nil
      if code {
        line = raw
        style.paragraphSpacing = 1
      } else {
        let depth = line.prefix(while: { $0 == "#" }).count
        if (1...6).contains(depth), line.dropFirst(depth).first == " " {
          line = String(line.dropFirst(depth + 1))
          bold = true
          size = depth == 1 ? 18 : 16
          style.paragraphSpacingBefore = 6
        } else if line.hasPrefix("> ") {
          line = "│  " + line.dropFirst(2)
          color = .secondaryLabelColor
          style.headIndent = 14
        } else if ["- ", "* ", "+ "].contains(String(line.prefix(2))) {
          line = "•  " + line.dropFirst(2)
          style.headIndent = 14
          style.firstLineHeadIndent = CGFloat(min(6, raw.prefix(while: { $0 == " " }).count)) * 5
          style.headIndent += style.firstLineHeadIndent
        } else if line == "---" || line == "***" {
          line = "────────"
          color = .separatorColor
        }
      }
      var parsed = AttributedString(line)
      if !code,
        let rich = try? AttributedString(
          markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
      {
        parsed = rich
      }
      for run in parsed.runs {
        let intent = run.inlinePresentationIntent ?? []
        let mono = code || intent.contains(.code)
        var font: NSFont =
          mono
          ? .monospacedSystemFont(ofSize: 13, weight: .regular)
          : .systemFont(
            ofSize: size, weight: bold || intent.contains(.stronglyEmphasized) ? .bold : .regular)
        if intent.contains(.emphasized) {
          font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        var attrs: [NSAttributedString.Key: Any] = [
          .paragraphStyle: style, .font: font, .foregroundColor: color,
        ]
        if mono { attrs[.backgroundColor] = NSColor.quaternaryLabelColor }
        if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = 1 }
        if let link = run.link, ["https", "http"].contains(link.scheme?.lowercased() ?? "") {
          attrs[.toolTip] = link.absoluteString
          attrs[.underlineStyle] = 1
        }
        out.append(
          NSAttributedString(string: String(parsed[run.range].characters), attributes: attrs))
      }
      out.append(
        NSAttributedString(
          string: "\n",
          attributes: [
            .paragraphStyle: style, .font: NSFont.systemFont(ofSize: line.isEmpty ? 6 : 14),
          ]))
    }
    return out
  }
}
