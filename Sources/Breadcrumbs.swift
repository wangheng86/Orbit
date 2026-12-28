import AppKit

// Ancestors are real buttons, so each level is independently focusable.
private final class PathLink:NSButton {
    private var tracking:NSTrackingArea?
    override func resetCursorRects() {addCursorRect(bounds,cursor:.pointingHand)}
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {removeTrackingArea(tracking)}
        let area = NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited],owner:self)
        addTrackingArea(area)
        tracking = area
    }
    func style(_ hovered:Bool) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingMiddle
        attributedTitle = NSAttributedString(string:title,attributes:[
            .font:NSFont.systemFont(ofSize:13,weight:.medium),
            .foregroundColor:NSColor.linkColor,
            .paragraphStyle:paragraph,
            .underlineStyle:hovered ? NSUnderlineStyle.single.rawValue : 0])
    }
    override func mouseEntered(with event:NSEvent) {style(true)}
    override func mouseExited(with event:NSEvent) {style(false)}
}

final class OrbitPathControl:NSView {
    weak var map:MapView?
    private(set) var titles:[String] = []
    private(set) var icon:NSImage?
    private var widths:[CGFloat] = []
    private var lastWidth:CGFloat = -1
    override var intrinsicContentSize:NSSize {NSSize(width:NSView.noIntrinsicMetric,height:28)}
    var preferredWidth:CGFloat {widths.reduce(0,+)+CGFloat(max(0,widths.count-1))*18+8}

    func setPath(_ names:[String],icon:NSImage?) {
        titles = names
        self.icon = icon
        toolTip = names.joined(separator:" / ")
        widths = names.enumerated().map { i,name in
            let last = i == names.count-1
            let font = NSFont.systemFont(ofSize:13,weight:last ? .semibold : .medium)
            let text = ceil((name as NSString).size(withAttributes:[.font:font]).width)
            return min(last ? 244 : 156,text + (last && icon != nil ? 28 : 12))
        }
        lastWidth = -1
        needsLayout = true
    }
    @objc private func jump(_ sender:NSObject) {
        guard let map,let index = (sender as? NSButton)?.tag ?? (sender as? NSMenuItem)?.tag,
              map.route.indices.contains(index) else {return}
        map.go(map.route[index])
        window?.makeFirstResponder(map)
    }
    private func overflow(_ hidden:Range<Int>)->NSPopUpButton {
        let menu = NSPopUpButton(frame:.zero,pullsDown:true)
        menu.isBordered = false
        menu.addItem(withTitle:"…")
        menu.item(at:0)?.image = NSImage(systemSymbolName:"ellipsis.circle",accessibilityDescription:"上层目录")
        menu.item(at:0)?.title = ""
        menu.setAccessibilityLabel("显示上层目录")
        menu.toolTip = "显示上层目录"
        for index in hidden {
            let item = NSMenuItem(title:titles[index],action:#selector(jump),keyEquivalent:"")
            item.target = self
            item.tag = index
            menu.menu?.addItem(item)
        }
        return menu
    }
    override func layout() {
        super.layout()
        guard lastWidth != bounds.width,!titles.isEmpty,bounds.width > 0 else {return}
        lastWidth = bounds.width
        subviews.forEach{$0.removeFromSuperview()}
        var x:CGFloat = 4
        let midY = round(bounds.midY)
        func place(_ view:NSView,_ width:CGFloat) {
            view.frame = NSRect(x:x,y:midY-13,width:width,height:26)
            addSubview(view)
            x += width
        }
        func separator() {
            let arrow = NSImageView()
            arrow.image = NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)?
                .withSymbolConfiguration(.init(pointSize:10,weight:.semibold))
            arrow.contentTintColor = .secondaryLabelColor
            arrow.setAccessibilityElement(false)
            place(arrow,18)
        }
        func link(_ i:Int,width:CGFloat) {
            let button = PathLink(title:titles[i],target:self,action:#selector(jump))
            button.isBordered = false
            button.tag = i
            button.style(false)
            button.toolTip = "返回 "+titles[i]
            button.setAccessibilityLabel("返回 "+titles[i])
            place(button,width)
            separator()
        }
        let last = titles.count-1
        var first = 0
        let overflowWidth:CGFloat = 36
        let deficit = preferredWidth-bounds.width
        if deficit > 0 && last > 1 {
            // A slightly shorter volume name often saves an entire level.
            let minimumRoot = min(widths[0],76)
            if widths[0]-deficit >= minimumRoot {
                link(0,width:widths[0]-deficit)
                first = 1
            } else {
                // Protect the parent and current folder. Show the volume before
                // the menu when it fits, then fill from the most recent end.
                first = last-1
                var room = bounds.width-8-widths[last]-18-widths[first]-18-overflowWidth
                let keepRoot = first > 1 && room >= widths[0]+18
                if keepRoot {
                    link(0,width:widths[0])
                    room -= widths[0]+18
                }
                let start = keepRoot ? 1 : 0
                while first > start+1 && widths[first-1]+18 <= room {
                    first -= 1
                    room -= widths[first]+18
                }
                place(overflow(start..<first),overflowWidth)
                separator()
            }
        }
        for i in first..<last {
            let available = bounds.width-x-4
            let width = min(widths[i],max(40,available-18-min(widths[last],available*0.55)))
            link(i,width:width)
        }
        if let icon {
            let image = NSImageView()
            image.image = icon
            image.imageScaling = .scaleProportionallyDown
            image.contentTintColor = .labelColor
            place(image,16)
            x += 5
        }
        let label = NSTextField(labelWithString:titles[last])
        label.font = .systemFont(ofSize:13,weight:.semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = titles[last]
        label.setAccessibilityLabel("当前位置 "+titles[last])
        label.frame = NSRect(x:x,y:midY-9,width:max(1,bounds.width-x-2),height:18)
        addSubview(label)
    }
}
