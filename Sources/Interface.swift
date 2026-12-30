import AppKit

final class AppearanceMenu:NSMenu {
    func configure() {
        for (i,title) in ["跟随系统","浅色","深色"].enumerated() {
            let item = addItem(withTitle:title,action:#selector(selectStyle(_:)),keyEquivalent:"")
            item.target = self
            item.tag = i
        }
        apply(Preferences.store.integer(forKey:"OrbitAppearance"))
    }
    func apply(_ mode:Int) {
        NSApp.appearance = mode == 0 ? nil : NSAppearance(named:mode == 1 ? .aqua : .darkAqua)
        for item in items where item.action == #selector(selectStyle(_:)) {item.state = item.tag == mode ? .on : .off}
    }
    @objc func selectStyle(_ item:NSMenuItem) {
        Preferences.store.set(item.tag,forKey:"OrbitAppearance")
        apply(item.tag)
    }
}

final class RankingTable:NSTableView {
    weak var panel:RankPanel?
    override func hitTest(_ point:NSPoint)->NSView? {
        guard let hit = super.hitTest(point) else {return nil}
        // Own the drag across rows; a checkbox would otherwise track only its own cell.
        return panel?.tally.active == true ? self : hit
    }
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {
        panel?.tally.active == true || event?.modifierFlags.contains(.command) == true || super.acceptsFirstMouse(for:event)
    }
    func inspect(_ index:Int,immediate:Bool = false) {
        guard let map=panel?.map,map.progress==1,map.intro==1 else {return}
        guard let n=map.rankedNode(index),let cell=view(atColumn:0,row:index,makeIfNecessary:false) as? RankCell else {
            map.clearFocus();return
        }
        if map.hover !== n {map.hover = n; map.needsDisplay = true}
        map.inspector.request(cell,in:map,immediate:immediate)
    }
    private weak var hoveredIcon:RankCell?
    func clearIconHover() {
        hoveredIcon?.previewCheck(false)
        hoveredIcon = nil
    }
    func iconCell(at point:NSPoint)->RankCell? {
        let index = row(at:point)
        guard index >= 0,let cell = view(atColumn:0,row:index,makeIfNecessary:false) as? RankCell,
              cell.icon.frame.insetBy(dx:-4,dy:-4).contains(cell.convert(point,from:self)) else {return nil}
        return cell
    }
    private var startPoint:NSPoint?
    private var selectingWithMouse = false
    override func mouseDown(with event:NSEvent) {
        selectingWithMouse = false
        startPoint = event.locationInWindow
        let point = convert(event.locationInWindow,from:nil)
        let index = row(at:point)
        let modified = !event.modifierFlags.intersection([.command,.shift]).isEmpty
        guard let panel,index>=0,panel.tally.active || modified || iconCell(at:point) != nil else {
            super.mouseDown(with:event);return
        }
        selectingWithMouse = true
        let prior = selectedRow
        window?.makeFirstResponder(self)
        if modified,!panel.tally.active,let map = panel.map,map.rankedNode(prior) != nil {
            panel.setSum(true)
            panel.tally.replace(IndexSet(integer:prior),lookup:map.rankedNode)
            panel.tally.anchor = prior
        }
        panel.beginRange(index,extend:event.modifierFlags.contains(.shift))
        deselectAll(nil)
    }
    override func mouseDragged(with event:NSEvent) {
        guard let panel,panel.tally.gesture != nil else {return}
        if let startPoint,let gesture = panel.tally.gesture,gesture.base.contains(gesture.start),
           abs(event.locationInWindow.x-startPoint.x)>6,abs(event.locationInWindow.y-startPoint.y)<10 {
            selectingWithMouse = false
            panel.endDrag(cancel:true)
            panel.map?.dragPending(panel.targets(nil),event)
            return
        }
        autoscroll(with:event)
        let p = convert(event.locationInWindow,from:nil)
        let r = row(at:p)
        panel.dragRange(r>=0 ? r : p.y < visibleRect.midY ? 0 : numberOfRows-1)
    }
    override func mouseUp(with event:NSEvent) {
        guard selectingWithMouse else {super.mouseUp(with:event);return}
        selectingWithMouse = false
        panel?.endDrag(cancel:false)
    }
    override func menu(for event:NSEvent)->NSMenu? {
        panel?.map?.inspector.dismiss()
        let index = row(at:convert(event.locationInWindow,from:nil))
        guard let panel,let node = panel.map?.rankedNode(index) else {return nil}
        let column = RankGrid(width:panel.bounds.width).icon
        let origin = convert(P(x:convert(.zero as NSPoint,from:panel).x+column,y:rect(ofRow:index).minY+20),to:nil)
        return panel.actions(for:node,origin:origin)
    }
    private var tracker:NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracker {removeTrackingArea(tracker)}
        let t = NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect],owner:self)
        addTrackingArea(t)
        tracker = t
    }
    override func mouseMoved(with event:NSEvent) {
        if panel?.tally.active == true {return}
        let point = convert(event.locationInWindow,from:nil)
        let cell = iconCell(at:point)
        if cell !== hoveredIcon {
            clearIconHover()
            hoveredIcon = cell
            cell?.previewCheck(true)
            if cell != nil {panel?.map?.clearFocus()}
        }
        if cell != nil {return}
        inspect(row(at:point))
    }
    override func mouseExited(with event:NSEvent) {clearIconHover();panel?.map?.clearFocus()}
    override func mouseEntered(with event:NSEvent) {mouseMoved(with:event)}
    override func keyDown(with event:NSEvent) {
        if let panel,panel.tally.active {
            switch event.keyCode {
            case 49,36,76:
                panel.toggleRow(max(0,selectedRow));return
            case 125,126:
                let next = min(numberOfRows-1,max(0,selectedRow+(event.keyCode==125 ? 1 : -1)))
                guard next>=0 else {return}
                if event.modifierFlags.contains(.shift) {
                    if panel.tally.gesture == nil {panel.beginRange(max(0,selectedRow),extend:true)}
                    panel.dragRange(next)
                } else {panel.endDrag(cancel:false)}
                selectRowIndexes(IndexSet(integer:next),byExtendingSelection:false)
                scrollRowToVisible(next)
                return
            default:break
            }
        }
        switch event.keyCode {
        case 49:inspect(selectedRow,immediate:true)
        case 36,76,124:panel?.open(selectedRow)
        case 123,51:panel?.map?.up()
        case 53:deselectAll(nil);panel?.map?.clearFocus()
        default:super.keyDown(with:event)
        }
    }
    override func flagsChanged(with event:NSEvent) {
        if !selectingWithMouse && !event.modifierFlags.contains(.shift) {panel?.endDrag(cancel:false)}
        super.flagsChanged(with:event)
    }
}

// Use panel coordinates so AppKit's inset table margins do not shift the columns.
private struct RankGrid {
    let width:CGFloat
    let margin:CGFloat = 16
    // Reserve the same leading gutter for both queued and ordinary rows.
    var icon:CGFloat {margin+18}
    var text:CGFloat {icon+15}
    var action:CGFloat {width-margin-11}
    var amount:CGFloat {action-15}
    var valueWidth:CGFloat {width < 350 ? 80 : 90}
    var nameWidth:CGFloat {max(10,amount-valueWidth-text-6)}
}

final class RankCell:NSTableCellView {
    let name = NSTextField(labelWithString:"")
    let amount = NSTextField(labelWithString:"")
    let subtitle = NSTextField(labelWithString:"")
    var leadingItem:R {check.isHidden ? icon.frame : check.frame}
    let time = NSTextField(labelWithString:"")
    private var usageTask:Operation?
    private var lastUse:Date?
    private var waiting = false
    private var detail = ""
    let icon = NSImageView()
    private let check = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    private var previewing = false
    func previewCheck(_ show:Bool) {
        guard previewing != show else {return}
        previewing = show
        let active = panel?.tally.active == true
        icon.isHidden = active || show
        check.isHidden = !icon.isHidden
        if show && !active && panel?.map?.reduceMotion == false {
            check.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                check.animator().alphaValue = 1
            }
        } else {check.alphaValue = 1}
    }
    private(set) var inspectionLines:[String] = []
    @objc private func mark() {
        guard let panel else {return}
        panel.toggleRow(panel.rows.row(for:self))
    }
    let arrow = NSImageView()
    private let finder = RankPanel.actionButton("magnifyingglass","在 Finder 中显示")
    private weak var panel:RankPanel?
    private var hasArrow = false
    @objc private func showItem() {
        if let node {panel?.reveal(node)}
    }
    let meter = NSView()
    let fill = NSView()
    private let oldPart = NSView()
    private let unknownPart = NSView()
    var fraction:CGFloat = 0
    weak var node:Node?
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        check.target = self
        check.action = #selector(mark)
        check.controlSize = .small
        addSubview(check)
        name.font = .systemFont(ofSize:13,weight:.medium)
        name.lineBreakMode = .byTruncatingMiddle
        amount.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        amount.alignment = .right
        amount.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize:11)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingMiddle
        time.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        time.textColor = .secondaryLabelColor
        time.alignment = .right
        time.maximumNumberOfLines = 1
        addSubview(time)
        arrow.contentTintColor = .tertiaryLabelColor
        finder.target = self
        finder.action = #selector(showItem)
        finder.isHidden = true
        for v:NSView in [name,amount,subtitle,icon,arrow,meter,finder] {addSubview(v)}
        textField = name
        imageView = icon
        meter.addSubview(fill)
        fill.addSubview(oldPart)
        fill.addSubview(unknownPart)
        oldPart.wantsLayer = true
        unknownPart.wantsLayer = true
        for v in [meter,fill] {
            v.wantsLayer = true
            v.layer?.cornerRadius = 1.5
        }
        meter.setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {needsLayout = true}
    }
    override func layout() {
        super.layout()
        guard let panel else {return}
        let grid = RankGrid(width:panel.bounds.width)
        // NSTableView lays out layer-backed cells before attaching their row.
        let dx = isDescendant(of:panel) ? convert(.zero as NSPoint,from:panel).x : -frame.minX
        let text = grid.text+dx, end = grid.amount+dx, action = grid.action+dx
        // NSTextField adds two points of text padding on either side.
        let gutter:CGFloat = 5
        icon.frame = R(x:max(gutter,grid.icon+dx-8),y:10,width:16,height:18)
        check.frame = R(x:max(gutter,grid.icon+dx-9),y:icon.frame.midY-11,width:19,height:22)
        name.frame = R(x:text-2,y:10,width:grid.nameWidth+4,height:21)
        amount.frame = R(x:end-grid.valueWidth-2,y:11,width:grid.valueWidth+4,height:19)
        arrow.frame = R(x:action-6,y:13,width:12,height:13)
        finder.frame = R(x:action-11,y:5,width:22,height:28)
        let timeWidth:CGFloat = 72
        subtitle.frame = R(x:text-2,y:29,width:max(1,end-text-timeWidth-4),height:17)
        time.frame = R(x:end-timeWidth-2,y:29,width:timeWidth+4,height:17)
        meter.frame = R(x:text,y:bounds.height-9,width:end-text,height:3)
        fill.frame = R(x:0,y:0,width:fraction*meter.bounds.width,height:3)
        if let node,node.size>0 {
            let unit = fill.bounds.width/CGFloat(node.size)
            let old = CGFloat(node.age.old)*unit
            let unknown = CGFloat(node.age.unknown)*unit
            oldPart.frame = R(x:0,y:0,width:old,height:3)
            unknownPart.frame = R(x:fill.bounds.width-unknown,y:0,width:unknown,height:3)
        }
    }
    func tint(_ map:MapView) {
        guard let node else {return}
        let color = map.color(node)
        let zero = node.size == 0
        icon.contentTintColor = zero ? .tertiaryLabelColor : color
        meter.isHidden = zero
        oldPart.isHidden = !map.lens
        unknownPart.isHidden = !map.lens
        if map.lens {
            oldPart.layer?.backgroundColor = map.resolved(MapView.oldInk).cgColor
            unknownPart.layer?.backgroundColor = map.resolved(MapView.unknownInk).cgColor
        }
        fill.layer?.backgroundColor = (map.lens ? map.resolved(MapView.recentInk) : color).cgColor
        let tally = map.panel.tally
        let selected = map.rankedNode(map.panel.rows.selectedRow) === node
        let marked = tally.active ? tally.contains(node) : selected
        // Selection is independent of both the branch palette and the time lens.
        // Keep the fill opaque and avoid darkening its track twice.
        meter.layer?.backgroundColor = NSColor(white:map.dark ? 1 : 0,alpha:marked ? 0.055 : 0.08).cgColor
        check.isHidden = !tally.active && !previewing
        check.state = tally.active && marked ? .on : .off
        icon.isHidden = !check.isHidden
        let flash = !tally.active && map.returnNode === node ? map.returnStrength : 0
        let strength = marked ? 1 : flash
        highlight = strength > 0 ? NSColor.controlAccentColor.withAlphaComponent((map.dark ? 0.16 : 0.09)*strength) : nil
        keyboardFocus = tally.active && selected
        let focused = !tally.active && map.hover === node
        finder.isHidden = !focused
        finder.contentTintColor = .controlAccentColor
        let queued = map.panel.isPending(node)
        if titleStyle?.queued != queued {updateAccessibilityLabel(queued)}
        arrow.isHidden = focused || tally.active || !hasArrow
        let annotated=map.agentMark===node
        if annotated {icon.contentTintColor = .systemOrange}
        name.toolTip=annotated ? "AI · "+map.agentNote : nil
        let active = annotated || marked || focused || (!tally.active && node.folder && map.hover.map{node.contains($0)} == true)
        guard titleStyle?.queued != queued || titleStyle?.active != active else {return}
        titleStyle = (queued,active)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        name.alphaValue = queued ? 0.68 : 1
        var attributes:[NSAttributedString.Key:Any] = [
            .paragraphStyle:paragraph,
            .font:NSFont.systemFont(ofSize:13,weight:active ? .bold : .medium),
            .foregroundColor:zero && !queued ? NSColor.secondaryLabelColor : NSColor.labelColor
        ]
        if queued {attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue}
        name.attributedStringValue = NSAttributedString(string:name.stringValue,attributes:attributes)
    }
    private var titleStyle:(queued:Bool,active:Bool)?
    private(set) var highlight:NSColor? {didSet {if oldValue != highlight {needsDisplay = true}}}
    private var keyboardFocus = false {didSet {if oldValue != keyboardFocus {needsDisplay = true}}}
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        let rect = bounds.insetBy(dx:0,dy:1)
        if let highlight {box(rect,highlight,8)}
        if keyboardFocus {
            NSColor.controlAccentColor.withAlphaComponent(0.6).setStroke()
            NSBezierPath(roundedRect:rect.insetBy(dx:0.5,dy:0.5),xRadius:8,yRadius:8).stroke()
        }
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        previewCheck(false)
        usageTask?.cancel()
        usageTask = nil
        node = nil
    }
    private func updateAccessibilityLabel(_ queued:Bool) {
        setAccessibilityLabel((queued ? "待清理，" : "")+inspectionLines.joined(separator:"，"))
    }
    func updateDates() {
        guard let node else {return}
        guard let panel,let map = panel.map else {return}
        let metric = panel.metric
        if node.smallGroups {
            time.stringValue = node.smallCount.formatted()+" 个"
        } else if node.countsEvents || node.countsFiles {
            time.stringValue = fraction > 0 && fraction < 0.001 ? "<0.1%" : String(format:"%.1f%%",fraction*100)
        } else if node.note != nil {
            time.stringValue = "—"
        } else {
            switch metric {
            case .used:time.stringValue = waiting ? "…" : ActivityDate.age(lastUse)
            case .modified:time.stringValue = ActivityDate.age(node.modified)
            case .accessed:time.stringValue = ActivityDate.age(node.accessed)
            case .content:time.stringValue = ActivityDate.age(node.latestFile) + (node.incomplete ? "*" : "")
            }
        }
        let usage = waiting ? "正在查询" : ActivityDate.exact(lastUse)
        inspectionLines = node.inspection(path:detail,total:map.current.size,usage:usage)
        time.setAccessibilityLabel((node.smallGroups ? "小文件数" : node.countsEvents ? "事件占比" : node.countsFiles ? "变动文件占比" : metric.rawValue)+" "+time.stringValue)
        updateAccessibilityLabel(panel.isPending(node))
        if map.inspector.visible,map.inspector.item === node,!map.inspector.onChart {map.inspector.present(self,in:map)}
    }
    func bind(_ item:Node,_ map:MapView) {
        usageTask?.cancel()
        usageTask = nil
        node = item
        titleStyle = nil
        name.stringValue = item.summaryRow && map.fileMode ? item.parent?.name ?? item.name : item.name
        amount.stringValue = item.formatted(item.size)
        let owner = map.realDirectory
        fraction = CGFloat(item.size)/CGFloat(max(1,map.current.size))
        let share = fraction > 0 && fraction < 0.001 ? "<0.1%" : String(format:"%.1f%%",fraction*100)
        if item.directoryReport {
            if item.summaryRow && map.fileMode {
                let path = item.path.dropFirst(owner.path.count).dropLast(2).map(\.name).joined(separator:"/")
                subtitle.stringValue = item.parent === owner ? (item.smallGroups ? "当前目录 · 本组" : "当前目录 · 仅本级") : path.isEmpty ? owner.name : path
            } else {
                subtitle.stringValue = item.smallGroups ? (item.summaryRow ? "不含已单列子组" : "含子组") :
                    (item.summaryRow ? "仅本级，不含子目录" : "含子目录")
            }
        } else if let note = item.note {
            subtitle.stringValue = note
        } else if map.fileMode {
            let path = item.path.dropFirst(owner.path.count).dropLast().map(\.name).joined(separator:"/")
            subtitle.stringValue = path.isEmpty ? "当前目录" : path
        } else {
            subtitle.stringValue = item.folder ? "\(item.children.count) 个子项 · "+share : "占比 "+share
        }
        let folder = item.folder || item.summaryRow
        icon.image = NSImage(systemSymbolName:folder ? "folder.fill" : "doc.fill",accessibilityDescription:folder ? "文件夹" : "文件")
        arrow.image = NSImage(systemSymbolName:item.folder ? "chevron.right" : "arrow.turn.down.right",accessibilityDescription:nil)
        panel = map.panel
        hasArrow = item.folder || item.parent !== owner
        check.setAccessibilityLabel("选择 "+name.stringValue)
        detail = map.diskURL(item)?.path ?? item.path.map(\.name).joined(separator:"/")
        lastUse = nil
        let url = item.canQueryUsage ? map.diskURL(item) : nil
        waiting = url != nil
        updateDates()
        if let url {
            usageTask = map.panel.usage.request(url) { [weak self, weak item] date in
                guard let self,let item,self.node === item else {return}
                self.waiting = false
                self.lastUse = date
                self.updateDates()
            }
        }
        tint(map)
        needsLayout = true
    }
}

private final class PanelBacking:NSView {
    override var isFlipped:Bool {true}
    override func draw(_ dirtyRect:NSRect) {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        box(bounds,panelSurface.withAlphaComponent(opaque ? 1 : 0.94),20)
        NSColor.separatorColor.withAlphaComponent(0.12).setStroke()
        let outline = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:19.5,yRadius:19.5)
        outline.stroke()
    }
}

final class RankPanel:NSVisualEffectView,NSTableViewDelegate,NSTableViewDataSource {
    var usage = UsageLookup()
    var tally = Tally()
    var pending = PendingList()
    var cleaning = false
    let tray = PendingTray()
    let review = PendingReview()
    // A covered view can still receive keyboard focus and draw a focus ring
    // above its sibling. Only the current page belongs in the key-view loop.
    var reviewing:Bool {
        get {!review.isHidden}
        set {
            backing.isHidden = newValue
            review.isHidden = !newValue
        }
    }
    var dragNodes:[Node] = []
    var receiver:PendingReceiver?
    let addSelection = NSButton(title:"加入待清理",target:nil,action:nil)
    let selectAllBox = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    private let backing = PanelBacking()
    weak var map:MapView?
    let rows = RankingTable()
    let scroll = NSScrollView()
    let upButton = RankPanel.actionButton("chevron.left","返回上一级 (⌘↑)")
    let askButton = NSButton(title:"询问 AI",target:nil,action:nil)
    let folderButton = RankPanel.actionButton("folder","在 Finder 中打开当前目录")
    let heading = NSTextField(labelWithString:"")
    let total = NSTextField(labelWithString:"")
    let summary = NSTextField(labelWithString:"")
    let timeMenu = NSPopUpButton(frame:.zero,pullsDown:false)
    private(set) var metric = ActivityMetric.modified
    let empty = NSTextField(labelWithString:"")
    let column = NSTableColumn(identifier:.init("rank"))
    override var isFlipped:Bool {true}
    var updating = false
    func setup(_ map:MapView) {
        self.map = map
        material = .contentBackground
        blendingMode = .withinWindow
        addSubview(backing)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        heading.font = .systemFont(ofSize:19,weight:.semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        total.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
        total.alignment = .right
        for field in [total,summary,empty] {field.textColor = .secondaryLabelColor}
        for field in [summary,empty] {field.font = .systemFont(ofSize:12)}
        empty.alignment = .center
        rows.panel = self
        rows.setDraggingSourceOperationMask(.copy,forLocal:true)
        rows.setDraggingSourceOperationMask([],forLocal:false)
        rows.headerView = nil
        rows.style = .inset
        // Keep AppKit selection and keyboard navigation, draw one tint in RankCell.
        rows.selectionHighlightStyle = .none
        rows.backgroundColor = .clear
        rows.intercellSpacing = NSSize(width:4,height:0)
        rows.allowsColumnReordering = false
        rows.allowsColumnResizing = false
        rows.allowsMultipleSelection = false
        rows.focusRingType = .none
        rows.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        column.resizingMask = .autoresizingMask
        column.title = "空间占用"
        rows.addTableColumn(column)
        rows.delegate = self
        rows.dataSource = self
        rows.target = self
        rows.action = #selector(activate)
        rows.setAccessibilityLabel("空间排行")
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = rows
        upButton.target = self
        upButton.action = #selector(returnToParent)
        askButton.target = map
        askButton.action = #selector(MapView.askOrbit)
        askButton.image = NSImage(systemSymbolName:"sparkles",accessibilityDescription:nil)
        askButton.imagePosition = .imageLeading
        askButton.toolTip = "询问所选项目或当前目录（⇧⌘I）"
        folderButton.target = self
        folderButton.action = #selector(openDirectory)
        if !CommandLine.arguments.contains("--check"),
           let value = Preferences.store.string(forKey:"OrbitTimeMetric"),
           let saved = ActivityMetric(rawValue:value) {metric = saved}
        for option in ActivityMetric.allCases {
            timeMenu.addItem(withTitle:option.rawValue)
            timeMenu.lastItem?.toolTip = option.hint
        }
        timeMenu.controlSize = .small
        timeMenu.font = .systemFont(ofSize:12)
        timeMenu.selectItem(withTitle:metric.rawValue)
        timeMenu.toolTip = metric.hint
        timeMenu.setAccessibilityLabel("列表显示时间")
        timeMenu.target = self
        timeMenu.action = #selector(changeMetric)
        summary.lineBreakMode = .byTruncatingTail
        selectAllBox.target = self
        selectAllBox.action = #selector(toggleAllRows)
        selectAllBox.controlSize = .small
        selectAllBox.allowsMixedState = true
        selectAllBox.setAccessibilityLabel("全选当前列表")
        for v:NSView in [upButton,heading,total,folderButton,askButton,map.rankingControl,summary,selectAllBox,timeMenu,scroll,empty] {backing.addSubview(v)}
        addSelection.controlSize = .small
        addSelection.bezelStyle = .rounded
        addSelection.target = self
        addSelection.action = #selector(collectSelection)
        addSelection.toolTip = "将已选项目加入待清理（⌘⌫）"
        addSelection.isHidden = true
        backing.addSubview(addSelection)
        tray.setup(self)
        backing.addSubview(tray)
        review.setup(self)
        addSubview(review)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(scrolled),name:NSView.boundsDidChangeNotification,object:scroll.contentView)
        for event in [NSNotification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(self,selector:#selector(calendarChanged(_:)),name:event,object:nil)
        }
    }
    @objc nonisolated private func calendarChanged(_ notification:Notification) {
        DispatchQueue.main.async { [weak self] in self?.refreshDates() }
    }
    private func refreshDates() {
        rows.enumerateAvailableRowViews { row,_ in (row.view(atColumn:0) as? RankCell)?.updateDates() }
    }
    @objc func changeMetric() {
        guard let value = timeMenu.titleOfSelectedItem,let selected = ActivityMetric(rawValue:value) else {return}
        metric = selected
        timeMenu.toolTip = metric.hint
        if !CommandLine.arguments.contains("--check") {
            Preferences.store.set(value,forKey:"OrbitTimeMetric")
        }
        refreshDates()
    }
    func tableView(_ tableView:NSTableView,pasteboardWriterForRow row:Int)->NSPasteboardWriting? {
        guard let node = map?.rankedNode(row),node.groupStart == nil,!node.summaryRow else {return nil}
        let data = NSPasteboardItem()
        data.setString("preview",forType:PendingTray.typeID)
        return data
    }
    func tableView(_ tableView:NSTableView,draggingSession session:NSDraggingSession,willBeginAt screenPoint:NSPoint,forRowIndexes indexes:IndexSet) {
        guard let window else {return}
        beginPendingDrag(indexes.compactMap{map?.rankedNode($0)},at:window.mouseLocationOutsideOfEventStream)
    }
    func tableView(_ tableView:NSTableView,draggingSession session:NSDraggingSession,endedAt screenPoint:NSPoint,operation:NSDragOperation) {
        endPendingDrag()
    }
    func numberOfRows(in tableView:NSTableView)->Int {map?.rowCount ?? 0}
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        guard let map,let n = map.rankedNode(row) else {return nil}
        let cell = rows.makeView(withIdentifier:column.identifier,owner:self) as? RankCell ?? RankCell(frame:.zero)
        cell.identifier = column.identifier
        cell.bind(n,map)
        return cell
    }
    func tableViewSelectionDidChange(_ notification:Notification) {
        guard !updating,let map else {return}
        map.hover = map.rankedNode(rows.selectedRow)
        map.needsDisplay = true
    }
    @objc func activate() {if !tally.active {open(rows.clickedRow)}}
    func open(_ index:Int) {
        guard let map,let n = map.rankedNode(index) else {return}
        if n.folder {map.go(n)}
        else {
            let owner = map.grouped ? map.current.parent : map.current
            if map.fileMode && n.parent !== owner {map.go(n.parent,originFile:n)}
            map.hover = n
            map.needsDisplay = true
            if map.fileMode,let i = map.files?.rows.firstIndex(where:{$0 === n}) {
                rows.selectRowIndexes(IndexSet(integer:i),byExtendingSelection:false)
                rows.scrollRowToVisible(i)
            }
        }
    }
    func retint() {
        guard let map,!updating,!isHidden,rows.numberOfRows>0 else {return}
        rows.enumerateAvailableRowViews { row,_ in (row.view(atColumn:0) as? RankCell)?.tint(map) }
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        guard w > 150 else {return}
        backing.frame = bounds
        let grid = RankGrid(width:w)
        upButton.frame = R(x:grid.icon-15,y:13,width:30,height:32)
        let compact = w < 350
        let titleSize:CGFloat = compact ? 17 : 19
        if heading.font?.pointSize != titleSize {heading.font = .systemFont(ofSize:titleSize,weight:.semibold)}
        heading.frame = R(x:grid.text-2,y:compact ? 18 : 17,width:grid.nameWidth+4,height:28)
        total.frame = R(x:grid.amount-grid.valueWidth-2,y:20,width:grid.valueWidth+4,height:22)
        folderButton.frame = R(x:grid.action-15,y:13,width:30,height:32)
        askButton.frame = R(x:w-grid.margin-86,y:53,width:86,height:30)
        map?.rankingControl.frame = R(x:grid.margin,y:53,width:askButton.frame.minX-grid.margin-10,height:30)
        timeMenu.frame = R(x:w-grid.margin-87,y:87,width:90,height:23)
        addSelection.frame = timeMenu.frame
        selectAllBox.frame = R(x:grid.icon-9,y:87,width:19,height:22)
        let end = timeMenu.isHidden && addSelection.isHidden ? w-grid.margin : timeMenu.frame.minX-4
        summary.frame = R(x:grid.text-2,y:91,width:end-grid.text,height:19)
        // The native inset style contributes ten points above the first row.
        scroll.frame = R(x:0,y:107,width:w,height:max(0,bounds.height-165))
        tray.frame = R(x:14,y:bounds.height-58,width:w-28,height:48)
        review.frame = bounds
        rows.sizeLastColumnToFit()
        empty.frame = R(x:6,y:156,width:w-12,height:24)
        updatePage()
    }
    func show(_ y:CGFloat = 0) {
        guard let map else {return}
        closePending()
        tally = Tally()
        rows.clearIconHover()
        summary.toolTip = nil
        map.updateAgeSummary()
        upButton.isEnabled = map.current !== map.root
        let label = map.grouped ? "在 Finder 中打开分组所在目录" : "在 Finder 中打开当前目录"
        folderButton.toolTip = label
        folderButton.setAccessibilityLabel(label)
        heading.stringValue = map.current.name
        heading.toolTip = map.current.name
        total.stringValue = map.current.amount
        addSelection.isHidden = true
        timeMenu.isHidden = map.current.directoryReport
        needsLayout = true
        empty.stringValue = map.current.smallGroups ? "没有达到数量门槛的目录" : map.current.countsEvents ? "没有匹配的目录事件" : map.current.countsFiles ? "没有匹配的变动文件" : map.fileMode ? "没有占用磁盘空间的文件" : "当前层级没有项目"
        updating = true
        rows.deselectAll(nil)
        rows.rowHeight = map.rowHeight
        // Materialize the first ranked rows before asking NSTableView for
        // its initial row count. A later page update must not paint a blank frame.
        if map.fileMode,let files = map.files,files.rows.isEmpty {
            files.load(Int(scroll.contentSize.height/map.rowHeight)+40)
        }
        rows.reloadData()
        scroll.contentView.scroll(to:.zero)
        updating = false
        updatePage()
        if y > 0 && rows.numberOfRows > 0 {
            // NSTableView can still report the child directory's document height
            // immediately after reloadData. Materialize the saved row first.
            let index = min(rows.numberOfRows-1,Int(y/map.rowHeight))
            rows.scrollRowToVisible(index)
            rows.layoutSubtreeIfNeeded()
            let origin = min(y,max(0,rows.frame.height-scroll.contentSize.height))
            scroll.contentView.scroll(to:P(x:0,y:origin))
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    @objc func scrolled() {
        if updating {return}
        rows.clearIconHover()
        map?.clearFocus()
        updatePage()
    }
    func updatePage() {
        guard let map, !updating else {return}
        updating = true
        defer {updating = false}
        let limit = Int(max(0,scroll.contentView.bounds.maxY)/map.rowHeight)+40
        if map.fileMode,let files = map.files,files.rows.count < limit && !files.finished {
            files.load(limit)
            if !files.finished && files.rows.count < limit {
                DispatchQueue.main.async { [weak self] in self?.updatePage() }
            }
        }
        let more = map.fileMode && map.files?.finished == false
        let count = map.rowCount
        if rows.numberOfRows != count {rows.noteNumberOfRowsChanged()}
        empty.isHidden = count > 0 || more
        updateSelectAll()
        guard !tally.active else {return}
        let text = map.current.smallGroups ? ("小文件 "+map.current.smallCount.formatted()+" 个 · 占用降序")
            : map.current.directoryReport ? (map.fileMode ? "本级" : "含子目录 · ")+map.current.countName+"降序"
            : map.fileMode ? "含子目录 · 占用降序" : "\(count) 项 · 占用降序"
        if summary.stringValue != text {summary.stringValue = text}
    }
}

// One value drives both the caption and a stationary, left-anchored fill.
// No activity animation or implicit layer transition runs on the main screen.
final class CenterMeter:NSView {
    private(set) var percent = 0
    override init(frame:NSRect) {
        super.init(frame:frame)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("扫描进度")
        setAccessibilityMinValue(0)
        setAccessibilityMaxValue(100)
    }
    required init?(coder:NSCoder) {fatalError()}
    func update(active:Bool,fraction:Double) {
        isHidden = !active
        percent = active ? max(percent,min(100,Int(fraction*100+1e-9))) : 0
        setAccessibilityValue(percent)
        needsDisplay = true
    }
    override func draw(_ dirtyRect:NSRect) {
        let track = R(x:0,y:bounds.midY-4,width:max(1,bounds.width-74),height:8)
        box(track,C.labelColor.withAlphaComponent(0.13),4)
        if percent > 0 {
            let width = track.width*Double(percent)/100
            box(R(x:track.minX,y:track.minY,width:width,height:8),C.controlAccentColor,min(4,width/2))
        }
        let caption = "约 \(percent)%"
        let font = NSFont.monospacedDigitSystemFont(ofSize:13,weight:.medium)
        let attrs:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:C.labelColor]
        let size = (caption as NSString).size(withAttributes:attrs)
        (caption as NSString).draw(at:P(x:bounds.maxX-size.width,y:round(bounds.midY-size.height/2)),withAttributes:attrs)
    }
}

final class ScanMeter:NSView {
    let bar = NSProgressIndicator()
    let caption = NSTextField(labelWithString:"")
    override init(frame:NSRect) {
        super.init(frame:frame)
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        bar.setAccessibilityLabel("扫描进度")
        caption.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        caption.textColor = .secondaryLabelColor
        caption.alignment = .right
        addSubview(bar)
        addSubview(caption)
        isHidden = true
    }
    required init?(coder:NSCoder) {fatalError()}
    override func layout() {
        super.layout()
        bar.frame = R(x:0,y:(bounds.height-16)/2,width:max(1,bounds.width-74),height:16)
        caption.frame = R(x:bounds.width-72,y:(bounds.height-18)/2,width:72,height:18)
    }
    func update(active:Bool,fraction:Double?) {
        if !active {
            if !isHidden {bar.stopAnimation(nil);isHidden = true}
            return
        }
        let changed = isHidden || bar.isIndeterminate != (fraction == nil)
        isHidden = false
        if changed {
            bar.stopAnimation(nil)
            bar.isIndeterminate = fraction == nil
            if fraction == nil {bar.startAnimation(nil)}
        }
        if let fraction {
            bar.doubleValue = fraction
            caption.stringValue = "约 \(Int(fraction*100))%"
        } else {caption.stringValue = "扫描中…"}
    }
}

final class Footer:NSView {
    let agentBadge=NSButton(title:"正在共享",target:nil,action:nil)
    let restore=NSButton(title:"返回展示前",target:nil,action:nil)
    let status = NSTextField(labelWithString:"")
    let meter = ScanMeter(frame:.zero)
    let age = NSButton(title:"超 1 年未修改",target:nil,action:nil)
    let message = NSTextField(labelWithString:"")
    private var reset:Timer?
    func confirm(_ text:String) {
        reset?.invalidate()
        message.stringValue = text
        message.isHidden = false
        status.isHidden = true
        NSAccessibility.post(element:self,notification:.announcementRequested,
                             userInfo:[.announcement:text,.priority:NSAccessibilityPriorityLevel.medium.rawValue])
        reset = Timer.scheduledTimer(withTimeInterval:1.3,repeats:false) { [weak self] _ in
            MainActor.assumeIsolated {self?.message.isHidden = true; self?.status.isHidden = false}
        }
    }

    func setup(_ map:MapView) {
        status.lineBreakMode = .byTruncatingTail
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize:12)
        age.controlSize = .small
        age.bezelStyle = .rounded
        age.setButtonType(.pushOnPushOff)
        message.font = .systemFont(ofSize:12,weight:.medium)
        message.isHidden = true
        for b in [agentBadge,restore] {b.isHidden=true;b.controlSize = .small;b.target=map;addSubview(b)}
        agentBadge.action = #selector(MapView.sharingSettings)
        restore.action = #selector(MapView.returnFromDemo)
        for v:NSView in [meter,status,age,message] {addSubview(v)}
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        let length = min(380,w*0.38)
        meter.frame = R(x:w-length-14,y:6,width:length,height:28)
        let buttonWidth = age.isHidden ? 0 : min(280,age.intrinsicContentSize.width+12)
        age.frame = R(x:w-14-buttonWidth,y:8,width:buttonWidth,height:24)
        let space:CGFloat=(agentBadge.isHidden ? 0:126)+(restore.isHidden ? 0:102)
        agentBadge.frame=R(x:10,y:7,width:123,height:26)
        restore.frame=R(x:agentBadge.isHidden ? 10:136,y:7,width:96,height:26)
        status.frame = R(x:14+space,y:11,width:max(1,w-38-space-(meter.isHidden ? buttonWidth : length)),height:18)
        message.frame = status.frame
    }
}

final class WidthHandle:NSView {
    weak var host:OrbitSplit?
    private var tracking:NSTrackingArea?
    private var hovering = false {didSet {needsDisplay = true}}
    private var dragging = false {didSet {needsDisplay = true}}
    private var reveal:Timer?
    private var gripY:CGFloat = 0
    private func follow(_ event:NSEvent) {
        gripY = max(20,min(bounds.height-20,convert(event.locationInWindow,from:nil).y))
        needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {removeTrackingArea(tracking)}
        let area = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.mouseMoved,.activeInKeyWindow,.inVisibleRect],owner:self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event:NSEvent) {
        follow(event)
        reveal?.invalidate()
        reveal = Timer.scheduledTimer(withTimeInterval:0.06,repeats:false) { [weak self] _ in
            MainActor.assumeIsolated {self?.hovering = true}
        }
    }
    override func mouseMoved(with event:NSEvent) {follow(event)}
    override func mouseExited(with event:NSEvent) {reveal?.invalidate(); hovering = false}
    func cancelDrag()->Bool {
        guard dragging else {return false}
        dragging = false
        host?.resizePanel(initialWidth)
        return true
    }
    var originX:CGFloat = 0, initialWidth:CGFloat = 0
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}
    override func resetCursorRects() {addCursorRect(bounds,cursor:.resizeLeftRight)}
    override func draw(_ dirtyRect:NSRect) {
        guard hovering || dragging else {return}
        box(R(x:bounds.midX-2,y:gripY-18,width:4,height:36),
            C.labelColor.withAlphaComponent(dragging ? 0.52 : 0.36),2)
    }
    override func mouseDown(with event:NSEvent) {
        guard let host else {return}
        follow(event)
        host.map?.finishIntro()
        host.map?.clearFocus()
        dragging = true
        if event.clickCount == 2 {host.resizePanel(host.bounds.width*0.34)}
        originX = event.locationInWindow.x
        initialWidth = host.actualWidth
    }
    override func mouseDragged(with event:NSEvent) {
        guard dragging else {return}
        follow(event)
        host?.resizePanel(initialWidth+originX-event.locationInWindow.x)
    }
    override func mouseUp(with event:NSEvent) {
        guard dragging else {return}
        mouseDragged(with:event)
        dragging = false
        host?.rememberWidth()
    }
}

// Draw the map and panel on one canvas. Fraction animates both frames together.
final class OrbitSplit:NSView {
    weak var map:MapView?
    weak var chat:QuestionPanel?
    let grip = WidthHandle()
    var preferred = Preferences.store.double(forKey:"OrbitRankWidth")
    var actualWidth:CGFloat {min(max(310,preferred),540,max(0,bounds.width-476))}
    var shown = false
    var fraction:CGFloat = 0
    var timer:Timer?
    func prepare(_ map:MapView) {
        self.map = map
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(map)
        addSubview(map.recent)
        map.frame = bounds
        grip.host = self
        grip.toolTip = "拖动调整排行宽度，双击恢复默认"
        grip.setAccessibilityLabel("调整排行宽度")
        map.panel.isHidden = true
        grip.isHidden = true
        addSubview(map.panel)
        addSubview(grip)
    }
    func reveal(_ panel:RankPanel) {
        if preferred == 0 {preferred = bounds.width*0.34}
        if map?.source == nil {setShown(!Preferences.store.bool(forKey:"OrbitFocus"),animated:false)}
    }
    func resizePanel(_ width:CGFloat) {
        preferred = min(540,max(310,min(bounds.width-476,width)))
        arrange()
    }
    func rememberWidth() {
        if !CommandLine.arguments.contains("--check") {Preferences.store.set(actualWidth,forKey:"OrbitRankWidth")}
    }
    func setShown(_ value:Bool,animated:Bool) {
        guard let map else {return}
        map.finishIntro()
        if !value {chat?.close()}
        if !value && map.panel.tally.active {map.panel.setSum(false)}
        timer?.invalidate()
        shown = value
        map.clearFocus()
        map.window?.makeFirstResponder(map)
        map.updateToggle()
        let target:CGFloat = value ? 1 : 0
        let initial = fraction
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            fraction = target
            arrange()
            return
        }
        let start = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval:1/120,repeats:true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {timer.invalidate();return}
                let t = min(1,(CACurrentMediaTime()-start)/0.26)
                self.fraction = initial+(target-initial)*t*t*(3-2*t)
                self.arrange()
                if t == 1 {timer.invalidate()}
            }
        }
    }
    override func layout() {super.layout();arrange()}
    func arrange() {
        guard let map else {return}
        let width = actualWidth
        let leading = round(bounds.width-(width+12)*fraction)
        let panel = map.panel
        panel.isHidden = fraction == 0 || chat != nil
        grip.isHidden = fraction != 1
        panel.alphaValue = fraction
        panel.frame = R(x:leading,y:1,width:width,height:max(0,bounds.height-13))
        chat?.frame = panel.frame
        grip.frame = R(x:leading-16,y:20,width:16,height:max(0,bounds.height-40))
        let canvasWidth = max(0,leading-16*fraction)
        let strip = map.recent.space
        map.recent.frame = R(x:0,y:0,width:canvasWidth,height:strip)
        map.frame = R(x:0,y:strip,width:canvasWidth,height:max(0,bounds.height-strip))
        superview?.needsDisplay = true
        map.needsDisplay = true
        window?.invalidateCursorRects(for:grip)
    }
}
