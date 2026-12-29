import AppKit

// Staging and undo are in-memory only. Execution invalidates the undo history.
struct PendingList {
    struct Entry {
        let node:Node
        var checked = true
    }
    private(set) var entries:[Entry] = []
    private var history:[[Entry]] = []
    var amount:Int {entries.reduce(0){$0+$1.node.size}}
    var checked:[Node] {entries.compactMap{$0.checked ? $0.node : nil}}
    func contains(_ n:Node)->Bool {entries.contains{$0.node === n}}
    private mutating func save() {
        history.append(entries)
        if history.count > 30 {history.removeFirst()}
    }
    mutating func undo() {
        if let old = history.popLast() {entries = old}
    }
    var canUndo:Bool {!history.isEmpty}
    mutating func change(_ nodes:[Node],remove:Bool) {
        let targets = Set(nodes.map(ObjectIdentifier.init))
        if remove {
            guard entries.contains(where:{targets.contains(ObjectIdentifier($0.node))}) else {return}
            save()
            entries.removeAll{targets.contains(ObjectIdentifier($0.node))}
            return
        }
        var seen = Set(entries.map{ObjectIdentifier($0.node)})
        let added = nodes.filter { n in
            n.parent != nil && n.groupStart == nil && !n.summaryRow &&
            !n.path.dropLast().contains{seen.contains(ObjectIdentifier($0))} &&
            seen.insert(ObjectIdentifier(n)).inserted
        }
        guard !added.isEmpty else {return}
        save()
        entries += added.map{Entry(node:$0)}
        entries.removeAll{e in e.node.path.dropLast().contains{seen.contains(ObjectIdentifier($0))}}
    }
    mutating func finish(_ successful:Set<ObjectIdentifier>) {
        history.removeAll()
        entries.removeAll{successful.contains(ObjectIdentifier($0.node))}
        for i in entries.indices {entries[i].checked = false}
    }
    // After cleanup, carry forward only the same objects, never a replacement
    // at the old name. Require a fresh checkmark before a retry.
    func restored(in root:Node)->PendingList {
        var result = PendingList()
        for entry in entries {
            var current:Node? = root
            for part in entry.node.path.dropFirst() {
                current = current?.children.first {
                    $0.name == part.name && $0.entry.fileID == part.entry.fileID && $0.entry.device == part.entry.device
                }
                if current == nil {break}
            }
            if let node = current,node !== root {result.entries.append(Entry(node:node,checked:false))}
        }
        return result
    }
    mutating func toggle(_ row:Int) {entries[row].checked.toggle()}
}

extension MapView {
    // Filtered folders only represent a subset. Resolve to the full scan before adding.
    func originalNode(_ n:Node)->Node? {
        guard root.contains(n),n !== root,n.groupStart == nil,!n.summaryRow else {return nil}
        guard var base = recentScope else {return n}
        for part in n.path.dropFirst() {
            guard let child = base.children.first(where:{$0.name == part.name && $0.folder == part.folder}) else {return nil}
            base = child
        }
        return base
    }
    override func menu(for event:NSEvent)->NSMenu? {
        guard let n = sectorAt(point(event)),n.groupStart == nil else {return nil}
        inspector.dismiss()
        return panel.actions(for:n,origin:event.locationInWindow)
    }
}

extension RankPanel {
    func isPending(_ node:Node)->Bool {
        guard let scope = map?.recentScope,!pending.entries.isEmpty else {return pending.contains(node)}
        guard node.groupStart == nil,!node.summaryRow else {return false}
        // A filtered node belongs to a different tree. Compare the full route
        // only on file-ID matches, including names to distinguish hard links.
        return pending.entries.contains { entry in
            guard entry.node.entry.fileID == node.entry.fileID else {return false}
            return entry.node.path.map(\.name) == scope.path.map(\.name)+node.path.dropFirst().map(\.name)
        }
    }
    func targets(_ node:Node?)->[Node] {
        guard let map,!map.scanning,!cleaning,!reviewing else {return []}
        if tally.hasItems && (node == nil || node.map(tally.contains) == true) {
            return tally.rows.compactMap(map.rankedNode)
        }
        if let node {return [node]}
        if window?.firstResponder === rows,let n = map.rankedNode(rows.selectedRow) {return [n]}
        return map.hover.map{[$0]} ?? []
    }
    func refreshPending() {
        guard let map else {return}
        let count = pending.entries.count
        tray.cancelFlight()
        tray.update(count,pending.amount)
        retint()
        if reviewing {review.refresh()}
        map.needsDisplay = true
    }
    @discardableResult func collect(_ nodes:[Node],remove:Bool = false)->Bool {
        guard let map,!map.scanning,!cleaning,!nodes.isEmpty else {return false}
        let items = nodes.compactMap(map.originalNode)
        guard items.count == nodes.count else {map.footer.confirm("请在全部占用中选择实际文件或文件夹");return false}
        pending.change(items,remove:remove)
        if map.divider?.shown == false {map.divider?.setShown(true,animated:false)}
        refreshPending()
        map.inspector.dismiss()
        map.footer.confirm(remove ? "已从待清理中移除" : "待清理 · \(pending.entries.count) 项 · "+bytes(pending.amount))
        return true
    }
    @objc func changePending(_ item:NSMenuItem) {
        let node = item.representedObject as? Node
        let before = Set(pending.entries.map{ObjectIdentifier($0.node)})
        guard collect(targets(node),remove:item.tag == 1),item.tag != 1,
              let node,let point = (item.menu as? RankActionMenu)?.originInWindow,
              let map,!map.reduceMotion,let host = map.divider else {return}
        let count = pending.entries.lazy.filter{!before.contains(ObjectIdentifier($0.node))}.count
        guard count > 0 else {return}
        host.layoutSubtreeIfNeeded()
        tray.receive(from:host.convert(point,from:nil),in:host,node:node,count:count,color:map.color(node))
    }
    @objc func undoPending() {guard !cleaning else {return};pending.undo();refreshPending()}
    @objc func openPending() {
        guard let map,!cleaning,!map.scanning else {return}
        if map.recentScope != nil || map.recent.loading {
            map.recent.modes.selectedSegment = 0
            map.recent.chooseMode()
        }
        map.clearFocus()
        if map.divider?.shown == false {map.divider?.setShown(true,animated:false)}
        review.isHidden = false
        window?.makeFirstResponder(review.table)
        refreshPending()
    }
    func closePending() {
        guard reviewing else {return}
        review.confirmation?.cancelSheet()
        review.selection = Tally(active:true)
        review.focus = nil
        review.isHidden = true
        review.table.deselectAll(nil)
        window?.makeFirstResponder(rows)
        map?.updateAgeSummary()
        map?.needsDisplay = true
    }
}

extension RankPanel {
    @discardableResult func beginPendingDrag(_ nodes:[Node],at point:NSPoint)->Bool {
        guard let map,let host = map.divider,!reviewing,!map.scanning,!nodes.isEmpty,
              nodes.allSatisfy({!$0.summaryRow && $0.groupStart == nil && map.root.contains($0)}) else {return false}
        map.inspector.dismiss()
        receiver?.dismiss()
        dragNodes = nodes
        let dock = host.shown ? tray.convert(tray.bounds,to:host) :
            R(x:host.bounds.maxX-host.actualWidth+2,y:11,width:host.actualWidth-28,height:48)
        let target = PendingReceiver(frame:dock)
        receiver = target
        host.addSubview(target)
        tray.isHidden = true
        target.present(self,origin:host.convert(point,from:nil))
        return true
    }
    func endPendingDrag() {
        dragNodes = []
        receiver?.retract()
    }
    func acceptsPending(_ sender:NSDraggingInfo)->Bool {
        guard !dragNodes.isEmpty,!reviewing,let map,!map.scanning else {return false}
        return sender.draggingSource as? MapView === map || sender.draggingSource as? RankingTable === rows
    }
}

// OrbitSplit has a bottom-left origin. Grow only the upper edge, moving the
// actual destination with the glass so invisible space never accepts a drop.
final class PendingReceiver:NSView {
    weak var panel:RankPanel?
    private let glass = NSGlassEffectView()
    private let icon = NSImageView()
    private let caption = NSTextField(labelWithString:"")
    private let detail = NSTextField(labelWithString:"")
    private let cargo = NSImageView()
    private var timer:Timer?
    private var origin = P.zero
    private var dock = R.zero
    private var drop:P?
    private var inside = false
    private var closing = false
    static let gap:CGFloat = 48
    static func position(_ start:P,in bounds:R,dock:R)->R {
        var target = dock
        let cap = min(320,bounds.height*0.40)
        let nearColumn = start.x >= dock.minX-gap && start.x <= dock.maxX+gap
        target.size.height = max(dock.height,nearColumn ? min(cap,start.y-dock.minY-gap) : cap)
        return target
    }
    func present(_ panel:RankPanel,origin:P) {
        guard let host = superview else {return}
        self.panel = panel
        self.origin = origin
        dock = frame
        registerForDraggedTypes([PendingTray.typeID])
        let content = NSView(frame:bounds)
        glass.contentView = content
        addSubview(glass)
        let theme = panel.map?.colors.theme ?? .standard
        icon.contentTintColor = panel.map?.resolved(theme.branch(theme.hues[0]))
        caption.font = .systemFont(ofSize:14,weight:.semibold)
        detail.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        detail.textColor = .secondaryLabelColor
        detail.stringValue = "\(panel.dragNodes.count) 项"
        if panel.map?.recentScope == nil {
            detail.stringValue += " · "+bytes(panel.dragNodes.reduce(0){$0+$1.size})
        }
        for f in [caption,detail] {f.alignment = .center}
        for v:NSView in [icon,caption,detail] {content.addSubview(v)}
        for v in [icon,cargo] {v.imageScaling = .scaleProportionallyUpOrDown}
        setInside(false)
        animate(to:Self.position(origin,in:host.bounds,dock:dock).height)
    }
    private func smooth(_ value:CGFloat)->CGFloat {
        let t = min(1,max(0,value))
        return t*t*(3-2*t)
    }
    private func arrange(_ height:CGFloat,_ elapsed:CGFloat) {
        frame.size.height = height
        glass.frame = bounds
        glass.cornerRadius = min(24,height/2)
        // Keep the label legible on short drags. Fade details before folding.
        let spread = smooth((height-dock.height)/90)
        let mid = bounds.midY
        let size = 17+21*spread
        let x = bounds.midX-80*(1-smooth((spread-0.48)/0.52))
        let y = mid+26*smooth(spread/0.65)
        icon.frame = R(x:x-size/2,y:y-size/2,width:size,height:size)
        caption.frame = R(x:12*(1-spread),y:mid-11-20*spread,width:bounds.width,height:22)
        detail.frame = R(x:0,y:caption.frame.minY-21,width:bounds.width,height:18)
        detail.alphaValue = smooth((height-92)/38)
        if closing {
            // Hand off to the actual button at the end of the return.
            let reveal = smooth((elapsed-0.79)/0.21)
            panel?.tray.alphaValue = reveal
            glass.alphaValue = 1-reveal
        }
        if let drop,closing {
            // The file reaches the moving box before it settles into the tray.
            let flight = smooth(elapsed/0.56)
            let side = 30-19*flight
            let cx = drop.x+(x-drop.x)*flight
            let lift = min(26,bounds.height*0.14)
            let cy = drop.y+(y-drop.y)*flight+4*lift*flight*(1-flight)
            cargo.frame = R(x:cx-side/2,y:cy-side/2,width:side,height:side)
            cargo.alphaValue = 1-smooth((flight-0.75)/0.25)
        }
    }
    private func animate(to end:CGFloat) {
        timer?.invalidate()
        let start = frame.height
        let duration = closing ? (drop == nil ? 0.19 : 0.32) : 0.24
        if panel?.map?.reduceMotion == true || (start == end && drop == nil) {
            arrange(end,1)
            if closing {dismiss()}
            return
        }
        arrange(start,0)
        let began = CACurrentMediaTime()
        let tick = Timer(timeInterval:1/120,repeats:true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {timer.invalidate();return}
                let t = min(1,(CACurrentMediaTime()-began)/duration)
                let p:CGFloat
                if self.closing {
                    p = self.drop == nil ? self.smooth(t) : self.smooth((t-0.16)/0.84)
                } else {
                    // Ease into movement, then decelerate into the fixed upper edge.
                    p = 1-pow(1-t,4)*(1+4*t)
                }
                self.arrange(start+(end-start)*p,t)
                if t == 1 {
                    timer.invalidate()
                    if self.closing {self.dismiss()}
                }
            }
        }
        timer = tick
        RunLoop.main.add(tick,forMode:.common)
        RunLoop.main.add(tick,forMode:.eventTracking)
    }
    func dismiss() {
        timer?.invalidate()
        removeFromSuperview()
        if let panel,panel.receiver === self {
            panel.receiver = nil
            panel.tray.alphaValue = 1
            panel.tray.isHidden = false
        }
    }
    func retract() {
        guard !closing else {return}
        closing = true
        panel?.tray.alphaValue = 0
        panel?.tray.isHidden = false
        unregisterDraggedTypes()
        setInside(false)
        caption.stringValue = drop == nil ? "待清理" : "已加入待清理"
        if drop != nil || panel?.pending.entries.isEmpty == false {icon.image = NSImage(systemSymbolName:"shippingbox.fill",accessibilityDescription:nil)}
        animate(to:dock.height)
    }
    private func setInside(_ value:Bool) {
        inside = value
        icon.image = NSImage(systemSymbolName:value ? "shippingbox.fill" : "shippingbox",accessibilityDescription:nil)
        caption.stringValue = value ? "松开加入待清理" : "拖到这里加入待清理"
    }
    func canReceive(at point:P)->Bool {
        !closing && drop == nil && frame.contains(point) && hypot(point.x-origin.x,point.y-origin.y) >= Self.gap
    }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {draggingUpdated(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {
        guard let host = superview,panel?.acceptsPending(sender) == true else {return []}
        let eligible = canReceive(at:host.convert(sender.draggingLocation,from:nil))
        if eligible != inside {setInside(eligible)}
        return eligible ? .copy : []
    }
    override func draggingExited(_ sender:NSDraggingInfo?) {
        if !closing && drop == nil {setInside(false)}
    }
    override func performDragOperation(_ sender:NSDraggingInfo)->Bool {
        guard let host = superview,panel?.acceptsPending(sender) == true else {return false}
        return receive(at:host.convert(sender.draggingLocation,from:nil))
    }
    func receive(at point:P)->Bool {
        guard canReceive(at:point),let panel,let map = panel.map,let first = panel.dragNodes.first else {return false}
        let nodes = panel.dragNodes
        guard panel.collect(nodes) else {return false}
        drop = convert(point,from:superview)
        let symbol = nodes.count > 1 ? "doc.on.doc.fill" : first.folder ? "folder.fill" : "doc.fill"
        cargo.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        cargo.contentTintColor = map.color(first)
        addSubview(cargo)
        return true
    }
}

final class PendingTray:NSButton {
    weak var panel:RankPanel?
    static let typeID = NSPasteboard.PasteboardType("local.orbit.pending")
    private let line = NSBox()
    private(set) var flight:PendingFlight?
    func cancelFlight() {
        flight?.removeFromSuperview()
        flight = nil
    }
    func receive(from start:P,in host:OrbitSplit,node:Node,count:Int,color:C) {
        cancelFlight()
        let destination = symbol.convert(P(x:symbol.bounds.midX,y:symbol.bounds.midY),to:host)
        let flying = PendingFlight(frame:R(x:0,y:0,width:68,height:56))
        flight = flying
        host.addSubview(flying)
        flying.fly(from:start,to:destination,folder:node.folder,count:count,color:color) { [weak self,weak flying] in
            guard let self,self.flight === flying else {return}
            self.flight = nil
            if self.panel?.pending.entries.isEmpty == false {self.symbol.addSymbolEffect(.bounce)}
        }
    }
    private let symbol = NSImageView()
    private let heading = NSTextField(labelWithString:"待清理")
    private let detail = NSTextField(labelWithString:"")
    private let arrow = NSImageView()
    func setup(_ panel:RankPanel) {
        self.panel = panel
        target = panel
        action = #selector(RankPanel.openPending)
        isBordered = false
        title = ""
        line.boxType = .separator
        heading.font = .systemFont(ofSize:14,weight:.medium)
        detail.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        detail.alignment = .right
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        arrow.image = NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)
        arrow.contentTintColor = .tertiaryLabelColor
        symbol.imageScaling = .scaleProportionallyUpOrDown
        for v:NSView in [line,symbol,heading,detail,arrow] {addSubview(v)}
        update(0,0)
    }
    override var isFlipped:Bool {true}
    override func hitTest(_ point:P)->NSView? {super.hitTest(point) == nil ? nil : self}
    override func layout() {
        super.layout()
        let w = bounds.width
        line.frame = R(x:0,y:0,width:w,height:1)
        symbol.frame = R(x:3,y:16,width:20,height:20)
        heading.frame = R(x:30,y:16,width:59,height:21)
        detail.frame = R(x:90,y:18,width:max(0,w-115),height:19)
        arrow.frame = R(x:w-16,y:18,width:11,height:15)
    }
    func update(_ count:Int,_ size:Int) {
        let theme = panel?.map?.colors.theme ?? .standard
        symbol.contentTintColor = count == 0 ? .secondaryLabelColor : panel?.map?.resolved(theme.branch(theme.hues[0]))
        symbol.image = NSImage(systemSymbolName:count == 0 ? "shippingbox" : "shippingbox.fill",accessibilityDescription:nil)
        detail.stringValue = count == 0 ? "拖到这里" : "\(count) 项 · "+bytes(size)
        setAccessibilityLabel("待清理，"+detail.stringValue)
        toolTip = "拖入文件或文件夹，也可选中后按 ⌘⌫。点击查看待清理列表。"
    }
}

extension MapView:NSDraggingSource {
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext)->NSDragOperation {
        context == .withinApplication ? .copy : []
    }
    func draggingSession(_ session:NSDraggingSession,endedAt screenPoint:NSPoint,operation:NSDragOperation) {
        panel.endPendingDrag()
    }
    func dragPending(_ nodes:[Node],_ event:NSEvent) {
        guard !nodes.isEmpty,!panel.reviewing else {return}
        inspector.dismiss()
        guard panel.beginPendingDrag(nodes,at:event.locationInWindow) else {return}
        let data = NSPasteboardItem()
        data.setString("preview",forType:PendingTray.typeID)
        let item = NSDraggingItem(pasteboardWriter:data)
        let p = point(event)
        let icon = NSImage(systemSymbolName:"shippingbox.fill",accessibilityDescription:nil)!
        item.setDraggingFrame(R(x:p.x-15,y:p.y-15,width:30,height:30),contents:icon)
        let session = beginDraggingSession(with:[item],event:event,source:self)
        session.draggingFormation = .none
    }
}

final class PendingReview:NSView,NSTableViewDataSource,NSTableViewDelegate {
    weak var panel:RankPanel?
    let table = NSTableView()
    let scroll = NSScrollView()
    let previous = RankPanel.actionButton("chevron.left","返回排行")
    let heading = NSTextField(labelWithString:"待清理")
    let clear = NSButton(title:"清空列表",target:nil,action:nil)
    let packageIcon = NSImageView()
    let amount = NSTextField(labelWithString:"")
    let caption = NSTextField(labelWithString:"")
    let empty = NSTextField(labelWithString:"在排行或旭日图上右键加入项目\n也可以拖到「待清理」或按 ⌘⌫")
    let note = NSTextField(labelWithString:"")
    let trash = NSButton(title:"移入废纸篓…",target:nil,action:nil)
    private(set) var confirmation:CleanupConfirmation?
    private(set) var checkedActions:[Bool] = []
    let alternate = NSButton(title:"永久删除…",target:nil,action:nil)
    var selection = Tally(active:true)
    var focus:Tally?
    var chartSelection:Tally {focus ?? selection}
    var segments:[(Double,Double,C)] = []
    override var isFlipped:Bool {true}
    func setup(_ panel:RankPanel) {
        self.panel = panel
        isHidden = true
        previous.target = self
        previous.action = #selector(back)
        heading.font = .systemFont(ofSize:19,weight:.semibold)
        clear.target = self
        clear.action = #selector(clearAll)
        alternate.target = self
        alternate.action = #selector(ask(_:))
        for b in [clear,alternate] {
            b.isBordered = false
            b.font = .systemFont(ofSize:13)
            b.contentTintColor = .controlAccentColor
        }
        for f in [caption,note,empty,amount] {
            f.alignment = .center
            f.textColor = .secondaryLabelColor
            f.font = .systemFont(ofSize:12)
        }
        empty.maximumNumberOfLines = 2
        empty.lineBreakMode = .byWordWrapping
        amount.font = .monospacedDigitSystemFont(ofSize:28,weight:.semibold)
        amount.textColor = .labelColor
        packageIcon.imageScaling = .scaleProportionallyUpOrDown
        packageIcon.contentTintColor = .controlAccentColor
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 66
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.addTableColumn(NSTableColumn(identifier:.init("pending")))
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(locate)
        table.doubleAction = #selector(openItem)
        table.setAccessibilityLabel("待清理列表")
        scroll.drawsBackground = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        trash.target = self
        trash.action = #selector(ask(_:))
        trash.bezelStyle = .rounded
        trash.controlSize = .large
        trash.image = NSImage(systemSymbolName:"trash",accessibilityDescription:nil)
        trash.imagePosition = .imageLeading
        alternate.contentTintColor = .systemRed
        for v:NSView in [previous,heading,clear,packageIcon,amount,caption,scroll,empty,note,trash,alternate] {addSubview(v)}
    }
    override func draw(_ dirtyRect:NSRect) {
        panelSurface.setFill()
        bounds.fill()
        let center = P(x:bounds.midX,y:84)
        for (start,end,color) in segments {
            let arc = NSBezierPath()
            arc.appendArc(withCenter:center,radius:28,startAngle:start,endAngle:end)
            arc.lineWidth = 4
            color.setStroke()
            arc.stroke()
        }
        NSColor.separatorColor.setFill()
        for y in [scroll.frame.minY,scroll.frame.maxY] {R(x:18,y:y,width:bounds.width-36,height:0.5).fill()}
    }
    override func layout() {
        super.layout()
        let w = bounds.width,h = bounds.height
        guard w>200 else {return}
        previous.frame = R(x:9,y:13,width:32,height:32)
        heading.frame = R(x:42,y:16,width:130,height:28)
        clear.frame = R(x:w-90,y:14,width:78,height:30)
        packageIcon.frame = R(x:w/2-16,y:68,width:32,height:32)
        amount.frame = R(x:10,y:119,width:w-20,height:38)
        caption.frame = R(x:10,y:157,width:w-20,height:22)
        scroll.frame = R(x:0,y:190,width:w,height:max(0,h-315))
        table.sizeLastColumnToFit()
        empty.frame = R(x:8,y:scroll.frame.midY-25,width:w-16,height:58)
        note.frame = R(x:5,y:h-111,width:w-10,height:19)
        trash.frame = R(x:16,y:h-87,width:w-32,height:40)
        alternate.frame = R(x:10,y:h-38,width:w-20,height:27)
    }
    func refresh() {
        guard let panel else {return}
        let items = panel.pending.checked
        selection = Tally(active:true)
        selection.replace(IndexSet(integersIn:items.indices)){items[$0]}
        focus = nil
        segments = []
        if let map = panel.map {
            let theme = map.colors.theme
            packageIcon.contentTintColor = items.isEmpty ? .secondaryLabelColor : map.resolved(theme.branch(theme.hues[0]))
            var angle = -90.0
            for node in items {
                let span = 360 * Double(node.size) / Double(max(1,selection.amount))
                let gap = items.count > 1 ? min(2,span/5) : 0
                if span > 0 {segments.append((angle+gap,angle+span-gap,map.color(node)))}
                angle += span
            }
        }
        needsDisplay = true
        let count = panel.pending.entries.count
        amount.stringValue = bytes(selection.amount)
        caption.stringValue = "已勾选 \(items.count) / \(count) 项 · 合计占用"
        packageIcon.image = NSImage(systemSymbolName:count == 0 ? "shippingbox" : "shippingbox.fill",accessibilityDescription:"待清理")
        clear.isEnabled = count>0
        empty.isHidden = count>0
        trash.isEnabled = !items.isEmpty && !panel.cleaning && panel.map?.scanning == false
        alternate.isEnabled = trash.isEnabled
        note.stringValue = items.isEmpty ? "勾选要处理的项目" : "下一步将核对所选项目并长按确认"
        table.deselectAll(nil)
        table.reloadData()
        panel.map?.updateAgeSummary()
        panel.map?.needsDisplay = true
    }
    @objc func ask(_ sender:NSButton) {
        guard let window,window.attachedSheet == nil,confirmation == nil,
              let panel,panel.reviewing,!panel.cleaning,let map = panel.map,!map.scanning,
              sender.isEnabled,sender === trash || sender === alternate else {return}
        let chosen = panel.pending.checked
        guard !chosen.isEmpty else {return}
        let permanent = sender === alternate
        let sheet = CleanupConfirmation(permanent:permanent,items:chosen,amount:selection.amount)
        confirmation = sheet
        window.beginSheet(sheet) { [weak self] result in
            guard let self,self.confirmation === sheet else {return}
            self.confirmation = nil
            sheet.hold.reset()
            guard result == .OK,sheet.confirmed,panel.reviewing else {return}
            // AppKit may still be detaching the confirmation sheet here.
            DispatchQueue.main.async {
                guard panel.pending.checked.elementsEqual(chosen,by:{$0 === $1}) else {return}
                self.execute(permanent:permanent,chosen:chosen)
            }
        }
    }
    @objc func back() {panel?.closePending()}
    @objc func clearAll() {
        guard let panel else {return}
        panel.pending.change(panel.pending.entries.map(\.node),remove:true)
        panel.refreshPending()
    }
    @objc func locate() {
        guard let panel,let map = panel.map,panel.pending.entries.indices.contains(table.clickedRow) else {return}
        let node = panel.pending.entries[table.clickedRow].node
        if !map.current.contains(node) || map.current === node {map.go(node.parent);panel.openPending()}
        let single = Tally(active:true)
        single.replace(IndexSet(integer:0)){_ in node}
        focus = single
        map.needsDisplay = true
    }
    @objc func openItem() {
        guard let panel,panel.pending.entries.indices.contains(table.clickedRow) else {return}
        let n = panel.pending.entries[table.clickedRow].node
        panel.closePending()
        panel.map?.go(n.folder ? n : n.parent)
    }
    func numberOfRows(in tableView:NSTableView)->Int {panel?.pending.entries.count ?? 0}
    func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int)->NSView? {
        guard let panel,let map = panel.map else {return nil}
        let entry = panel.pending.entries[row]
        let cell = table.makeView(withIdentifier:.init("entry"),owner:self) as? PendingRow ?? PendingRow(frame:.zero)
        cell.bind(entry,map)
        return cell
    }
}

final class PendingRow:NSView {
    let check = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    let icon = NSImageView()
    let name = NSTextField(labelWithString:"")
    let amount = NSTextField(labelWithString:"")
    let path = NSTextField(labelWithString:"")
    let finder = RankPanel.actionButton("magnifyingglass","在 Finder 中显示")
    let remove = RankPanel.actionButton("xmark","从待清理中移除")
    weak var map:MapView?
    weak var node:Node?
    override var isFlipped:Bool {true}
    override init(frame:NSRect) {
        super.init(frame:frame)
        identifier = .init("entry")
        name.font = .systemFont(ofSize:13,weight:.medium)
        path.font = .systemFont(ofSize:11)
        path.textColor = .secondaryLabelColor
        amount.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        amount.alignment = .right
        for f in [path,name] {f.lineBreakMode = .byTruncatingMiddle}
        for b in [check,remove,finder] {b.target = self;b.action = #selector(act(_:))}
        remove.contentTintColor = .secondaryLabelColor
        for v:NSView in [check,icon,name,path,amount,finder,remove] {addSubview(v)}
    }
    required init?(coder:NSCoder) {fatalError()}
    func bind(_ entry:PendingList.Entry,_ map:MapView) {
        self.map = map
        let n = entry.node
        node = n
        name.stringValue = n.name
        check.state = entry.checked ? .on : .off
        check.setAccessibilityLabel("勾选 "+n.name)
        icon.image = NSImage(systemSymbolName:n.folder ? "folder.fill" : "doc.fill",accessibilityDescription:nil)
        icon.contentTintColor = map.color(n)
        amount.stringValue = bytes(n.size)
        path.stringValue = map.diskURL(n)?.deletingLastPathComponent().path ?? ""
        toolTip = (map.diskURL(n)?.path ?? n.name)+"\n最近修改  "+ActivityDate.exact(n.modified)
    }
    @objc func act(_ sender:NSButton) {
        guard let node,let panel = map?.panel,let i = panel.pending.entries.firstIndex(where:{$0.node === node}) else {return}
        if sender === finder {panel.reveal(node);return}
        if sender === check {panel.pending.toggle(i)}
        else {panel.pending.change([node],remove:true)}
        panel.refreshPending()
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        check.frame = R(x:4,y:21,width:22,height:23)
        icon.frame = R(x:29,y:13,width:16,height:16)
        name.frame = R(x:51,y:11,width:max(1,w-157),height:21)
        amount.frame = R(x:w-105,y:12,width:74,height:20)
        path.frame = R(x:29,y:35,width:max(1,w-62),height:19)
        remove.frame = R(x:w-26,y:7,width:25,height:26)
        finder.frame = R(x:w-26,y:31,width:25,height:26)
    }
}

extension PendingReview {
    // The only UI route to a filesystem mutation. The sheet freezes the reviewed
    // selection while a background worker walks immutable scan records.
    private func execute(permanent:Bool,chosen:[Node]) {
        guard let panel,panel.reviewing,!panel.cleaning,let map = panel.map,!map.scanning,
              map.recentScope == nil,let source = map.source,let window,window.attachedSheet == nil,
              confirmation == nil,trash.isEnabled else {return}
        if CommandLine.arguments.contains("--check") {
            checkedActions.append(permanent)
            return
        }
        let root = map.root
        panel.cleaning = true
        trash.isEnabled = false
        alternate.isEnabled = false
        let sheet = NSPanel(contentRect:R(x:0,y:0,width:360,height:106),styleMask:[.titled],backing:.buffered,defer:false)
        let message = NSTextField(labelWithString:permanent ? "正在核对并永久删除…" : "正在核对并移入废纸篓…")
        message.frame = R(x:24,y:59,width:312,height:23)
        let bar = NSProgressIndicator(frame:R(x:24,y:26,width:312,height:18))
        bar.isIndeterminate = true
        sheet.contentView?.addSubview(message)
        sheet.contentView?.addSubview(bar)
        bar.startAnimation(nil)
        window.beginSheet(sheet)
        DispatchQueue.global(qos:.userInitiated).async {
            var success = Set<ObjectIdentifier>()
            var failures:[String] = []
            for node in chosen {
                do {
                    let request = try CleanupTarget(node,root:root,source:source)
                    try request.apply(permanent:permanent)
                    success.insert(ObjectIdentifier(node))
                } catch {failures.append(node.name+" · "+error.localizedDescription)}
            }
            DispatchQueue.main.async { [success,failures] in
                window.endSheet(sheet)
                panel.cleaning = false
                panel.pending.finish(success)
                panel.refreshPending()
                let summary = (permanent ? "已永久删除 " : "已移入废纸篓 ")+String(success.count)+" 项"
                if !success.isEmpty {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment,performanceTime:.now)
                    if !map.reduceMotion {self.packageIcon.addSymbolEffect(.bounce)}
                }
                if !failures.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = summary+"，未完成 \(failures.count) 项"
                    alert.informativeText = failures.prefix(6).joined(separator:"\n") +
                        (failures.count > 6 ? "\n另有 \(failures.count-6) 项" : "") +
                        (permanent ? "\n文件夹可能只删除了部分内容，请重新核对。" : "\n未改用永久删除。")
                    alert.beginSheetModal(for:window)
                }
                map.footer.confirm(summary)
                if !success.isEmpty || permanent {map.start(source,afterCleanup:true)}
            }
        }
    }
}

// A non-interactive overlay for the menu gesture. The list changes immediately,
// so leaving this view or disabling animation never delays a queued operation.
final class PendingFlight:NSView {
    private let image = NSImageView()
    private let badge = NSTextField(labelWithString:"")
    private var timer:Timer?
    override func hitTest(_ point:P)->NSView? {nil}
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {timer?.invalidate();timer = nil}
    }
    func fly(from start:P,to end:P,folder:Bool,count:Int,color:C,completion:@escaping ()->Void) {
        wantsLayer = true
        layer?.shadowOpacity = 0.2
        layer?.shadowRadius = 3
        layer?.shadowOffset = CGSize(width:0,height:-1)
        let glyph = count > 1 ? "doc.on.doc.fill" : folder ? "folder.fill" : "doc.fill"
        image.image = NSImage(systemSymbolName:glyph,accessibilityDescription:nil)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.contentTintColor = color
        addSubview(image)
        if count > 1 {
            badge.stringValue = count > 99 ? "99+" : String(count)
            badge.font = .monospacedDigitSystemFont(ofSize:11,weight:.semibold)
            badge.alignment = .center
            badge.textColor = .white
            badge.wantsLayer = true
            badge.layer?.backgroundColor = C.systemBlue.cgColor
            badge.layer?.cornerRadius = 9
            badge.layer?.masksToBounds = true
            badge.frame = R(x:37,y:34,width:count < 10 ? 18 : 30,height:18)
            addSubview(badge)
        }
        let distance = hypot(end.x-start.x,end.y-start.y)
        let duration = min(0.52,0.32+distance/3500)
        let direction:CGFloat = start.x > end.x-60 ? -1 : 1
        let bend = min(72,distance*0.21)
        let began = CACurrentMediaTime()
        func position(_ view:PendingFlight,_ t:Double) {
            let p = t*t*(3-2*t)
            let arc = 4*p*(1-p)
            let x = start.x+(end.x-start.x)*p+direction*bend*arc
            let y = start.y+(end.y-start.y)*p+min(26,bend)*arc
            view.setFrameOrigin(P(x:x-34,y:y-28))
            let size = 18+13*arc-5*p
            view.image.frame = R(x:34-size/2,y:28-size/2,width:size,height:size)
            view.alphaValue = min(1,(1-t)*6)
            view.badge.alphaValue = min(1,(1-t)*3)
        }
        position(self,0)
        let tick = Timer(timeInterval:1/120,repeats:true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {timer.invalidate();return}
                let t = min(1,(CACurrentMediaTime()-began)/duration)
                position(self,t)
                if t == 1 {
                    self.removeFromSuperview()
                    completion()
                }
            }
        }
        timer = tick
        RunLoop.main.add(tick,forMode:.common)
    }
}
