import AppKit

// Staging and undo are in-memory only. Execution invalidates the undo history.
struct PendingList {
    struct Entry {
        let node:Node
        var checked = true
        var proposal:UUID?
    }
    private(set) var version = UUID()
    private(set) var entries:[Entry] = [] {didSet {version = UUID()}}
    mutating func adopt(_ batch:[Suggestion]) throws {
        guard !batch.isEmpty else{return}
        var staged = self
        staged.save()
        for s in batch {
            if let issue = staged.conflict(s.node) {throw ConnectError(issue+"。请分开选择，不会合并父子项目。")}
            staged.entries.append(Entry(node:s.node,checked:false,proposal:s.id))
        }
        self = staged
    }
    private var history:[[Entry]] = []
    var amount:Int {entries.reduce(0){$0+$1.node.size}}
    var checked:[Node] {entries.compactMap{$0.checked ? $0.node : nil}}
    func contains(_ n:Node)->Bool {entries.contains{$0.node === n}}
    private mutating func save() {
        history.append(entries)
        if history.count > 30 {history.removeFirst()}
    }
    mutating func undo() {
        if var old = history.popLast() {
            let checkedIDs = Set(entries.filter(\.checked).compactMap(\.proposal))
            for i in old.indices {
                if let id = old[i].proposal,!checkedIDs.contains(id) {old[i].checked = false}
            }
            entries = old
        }
    }
    var canUndo:Bool {!history.isEmpty}
    mutating func change(_ nodes:[Node],remove:Bool) {
        if remove {
            let targets = Set(nodes.map(ObjectIdentifier.init))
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
            guard let child = base.children.first(where:{$0.name == part.name && $0.folder == part.folder && $0.entry.fileID == part.entry.fileID && $0.entry.device == part.entry.device}) else {return nil}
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
        guard let map,!map.scanning,!cleaning,!reviewing,!tally.selectingAll else {return []}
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
    // Keyboard and main-menu actions have no pointer event. Prefer the
    // visible selection, then its header or the corresponding chart sector.
    private func pendingOrigin(_ node:Node,in map:MapView)->P {
        if !rows.isHiddenOrHasHiddenAncestor {
            let visible = rows.rows(in:rows.visibleRect)
            for index in visible.location..<NSMaxRange(visible) {
                guard let item = map.rankedNode(index),item === node || tally.contains(item),
                      let cell = rows.view(atColumn:0,row:index,makeIfNecessary:false) as? RankCell else {continue}
                let point = P(x:cell.leadingItem.midX,y:cell.leadingItem.midY)
                if cell.visibleRect.contains(point) {return cell.convert(point,to:nil)}
            }
            if !addSelection.isHidden {return convert(P(x:addSelection.frame.midX,y:addSelection.frame.midY),to:nil)}
        }
        if let sector = map.sectors.first(where:{$0.node === node}) {
            let angle = (sector.start+sector.end)*Double.pi
            let radius = map.hole+map.step*(Double(sector.level)+0.5)
            return map.convert(P(x:map.center.x+radius*sin(angle),y:map.center.y-radius*cos(angle)),to:nil)
        }
        return map.convert(map.center,to:nil)
    }
    @discardableResult func collect(_ nodes:[Node],remove:Bool = false,originInWindow:P? = nil)->Bool {
        guard let map,!map.scanning,!cleaning,!nodes.isEmpty else {return false}
        let items = nodes.compactMap(map.originalNode)
        guard items.count == nodes.count else {map.footer.confirm("请在全部占用中选择实际文件或文件夹");return false}
        // A drop already carries its own cargo back to the tray.
        let animate = !remove && receiver == nil && !map.reduceMotion
        let before = animate ? Set(pending.entries.map{ObjectIdentifier($0.node)}) : []
        pending.change(items,remove:remove)
        let added = pending.entries.lazy.filter{!before.contains(ObjectIdentifier($0.node))}
        // A repeated click must not interrupt an in-flight addition.
        if animate && added.isEmpty && tray.flight != nil {return true}
        if map.divider?.shown == false {map.divider?.setShown(true,animated:false)}
        refreshPending()
        map.inspector.dismiss()
        map.footer.confirm(remove ? "已从待清理中移除" : "待清理 · \(pending.entries.count) 项 · "+bytes(pending.amount))
        if animate,let host = map.divider,let first = added.first,
           let index = items.firstIndex(where:{$0 === first.node}) {
            let node = nodes[index]
            host.layoutSubtreeIfNeeded()
            let origin = originInWindow ?? pendingOrigin(node,in:map)
            tray.receive(from:host.convert(origin,from:nil),in:host,node:node,count:added.count,color:map.color(node))
        }
        return true
    }
    @objc func changePending(_ item:NSMenuItem) {
        let node = item.representedObject as? Node
        collect(targets(node),remove:item.tag == 1,originInWindow:(item.menu as? RankActionMenu)?.originInWindow)
    }
    @objc func undoPending() {guard !cleaning else {return};pending.undo();refreshPending()}
    @objc func openPending() {
        guard let map,!cleaning,!map.scanning else {return}
        if tally.selectingAll {setSum(false)}
        if map.recentScope != nil || map.recent.loading {
            map.recent.modes.selectedSegment = 0
            map.recent.chooseMode()
        }
        map.workspace.sharing.takeOver()
        map.clearFocus()
        if map.divider?.shown == false {map.divider?.setShown(true,animated:false)}
        tray.setHover(false)
        reviewing = true
        window?.makeFirstResponder(review)
        refreshPending()
    }
    func closePending() {
        guard reviewing else {return}
        review.reviewSession = UUID()
        review.confirmation?.cancelSheet()
        review.sections.selectedSegment = 0
        review.suggestions.releaseRows()
        review.selection = Tally(active:true)
        review.focus = nil
        reviewing = false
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
        tray.setHover(false)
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

// Only files carry chart colours. The outline box uses system blue for interaction.
private func cartonSymbol(size:CGFloat = 20)->NSImageView {
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName:"shippingbox",accessibilityDescription:nil)
    icon.symbolConfiguration = .init(pointSize:size,weight:.regular)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.contentTintColor = .secondaryLabelColor
    icon.setAccessibilityElement(false)
    return icon
}

// OrbitSplit has a bottom-left origin. Grow only the upper edge, moving the
// actual destination with the glass so invisible space never accepts a drop.
final class PendingReceiver:NSView {
    weak var panel:RankPanel?
    private let glass = NSGlassEffectView()
    let icon = cartonSymbol(size:40)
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
        caption.font = .systemFont(ofSize:14,weight:.semibold)
        detail.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        detail.textColor = .secondaryLabelColor
        detail.stringValue = "\(panel.dragNodes.count) 项"
        if panel.map?.recentScope == nil {
            detail.stringValue += " · "+bytes(panel.dragNodes.reduce(0){$0+$1.size})
        }
        for f in [caption,detail] {f.alignment = .center}
        for v:NSView in [icon,caption,detail] {content.addSubview(v)}
        cargo.imageScaling = .scaleProportionallyUpOrDown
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
        let rest = PendingTray.cartonFrame
        let size = rest.width+(48-rest.width)*spread
        let x = rest.midX+(bounds.midX-rest.midX)*smooth((spread-0.18)/0.82)
        let y = mid+29*spread
        icon.frame = R(x:x-size/2,y:y-size/2,width:size,height:size)
        let inset = (rest.maxX+8)*(1-spread)
        caption.frame = R(x:inset,y:mid-11-25*spread,width:bounds.width-inset,height:22)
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
        animate(to:dock.height)
    }
    private func setInside(_ value:Bool) {
        inside = value
        icon.contentTintColor = value || drop != nil ? .systemBlue : .secondaryLabelColor
        if value,panel?.map?.reduceMotion == false {icon.addSymbolEffect(.bounce)}
        caption.stringValue = value ? "松开加入待清理" : "拖到这里加入待清理"
    }
    func canReceive(at point:P)->Bool {
        !closing && drop == nil && frame.contains(point) && hypot(point.x-origin.x,point.y-origin.y) >= Self.gap
    }
    override func draggingEntered(_ sender:NSDraggingInfo)->NSDragOperation {draggingUpdated(sender)}
    override func draggingUpdated(_ sender:NSDraggingInfo)->NSDragOperation {
        guard let host = superview,panel?.acceptsPending(sender) == true else {return []}
        return updateTarget(at:host.convert(sender.draggingLocation,from:nil))
    }
    func updateTarget(at point:P)->NSDragOperation {
        let eligible = canReceive(at:point)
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
    static let cartonFrame = R(x:8,y:12,width:24,height:24)
    let symbol = cartonSymbol()
    let countLabel = NSTextField(labelWithString:"")
    private let heading = NSTextField(labelWithString:"待清理")
    let detail = NSTextField(labelWithString:"")
    private let arrow = NSImageView()
    func setup(_ panel:RankPanel) {
        self.panel = panel
        target = panel
        action = #selector(RankPanel.openPending)
        isBordered = false
        title = ""
        line.boxType = .separator
        heading.font = .systemFont(ofSize:14,weight:.semibold)
        countLabel.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byTruncatingTail
        detail.alignment = .right
        detail.lineBreakMode = .byTruncatingTail
        addTrackingArea(NSTrackingArea(rect:.zero,options:[.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited],owner:self))
        arrow.image = NSImage(systemSymbolName:"chevron.right",accessibilityDescription:nil)
        arrow.contentTintColor = .tertiaryLabelColor
        for v:NSView in [line,symbol,heading,countLabel,detail,arrow] {addSubview(v)}
        update(0,0)
    }
    override var isFlipped:Bool {true}
    override func hitTest(_ point:P)->NSView? {super.hitTest(point) == nil ? nil : self}
    override func mouseEntered(with event:NSEvent) {setHover(true)}
    override func mouseExited(with event:NSEvent) {setHover(false)}
    func setHover(_ active:Bool) {
        let highlight = active && panel?.reviewing == false && panel?.receiver == nil
        symbol.contentTintColor = highlight ? .systemBlue : .secondaryLabelColor
        arrow.contentTintColor = highlight ? .systemBlue : .tertiaryLabelColor
    }
    override func layout() {
        super.layout()
        let w = bounds.width
        line.frame = R(x:0,y:0,width:w,height:1)
        symbol.frame = Self.cartonFrame
        heading.frame = R(x:40,y:15,width:48,height:21)
        arrow.frame = R(x:w-18,y:17,width:11,height:15)
        let end = w-26
        let countWidth = min(ceil(countLabel.intrinsicContentSize.width)+6,max(0,end-91-6-74))
        countLabel.frame = R(x:91,y:16,width:countWidth,height:19)
        let start = countLabel.isHidden ? 91 : countLabel.frame.maxX+6
        detail.frame = R(x:start,y:countLabel.isHidden ? 16 : 15,width:max(0,end-start),height:21)
    }
    func update(_ count:Int,_ size:Int) {
        let ai = panel?.map?.workspace.suggestions.items.count ?? 0
        let empty = count == 0 && ai == 0
        countLabel.isHidden = empty
        countLabel.stringValue = ai > 0 ? "人工 \(count) · AI \(ai)" : (empty ? "" : count.formatted()+" 项")
        detail.stringValue = empty ? "拖入项目或按 ⌘⌫" : bytes(size)
        if ai > 0 && count == 0 {detail.stringValue = "查看建议"}
        detail.font = empty ? .systemFont(ofSize:12) : .monospacedDigitSystemFont(ofSize:14,weight:.semibold)
        detail.textColor = empty ? .secondaryLabelColor : .labelColor
        needsLayout = true
        setAccessibilityLabel(empty ? "待清理，列表为空" : "待清理，"+countLabel.stringValue+"，"+detail.stringValue)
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
        let glyph = nodes.count > 1 ? "doc.on.doc.fill" : nodes.first?.folder == true ? "folder.fill" : "doc.fill"
        let icon = NSImage(systemSymbolName:glyph,accessibilityDescription:nil)!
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
    let sections = NSSegmentedControl(labels:["人工","AI 建议"],trackingMode:.selectOne,target:nil,action:nil)
    var showingSuggestions:Bool {sections.selectedSegment == 1}
    let suggestions = SuggestionReview()
    var reviewSession = UUID()
    let heading = NSTextField(labelWithString:"待清理")
    let clear = NSButton(title:"清空列表",target:nil,action:nil)
    let packageIcon = cartonSymbol(size:52)
    let amount = NSTextField(labelWithString:"")
    let caption = NSTextField(labelWithString:"")
    let emptyTitle = NSTextField(labelWithString:"还没有待清理的项目")
    let empty = NSTextField(labelWithString:"返回排行，将项目拖到下方的纸箱\n或选中后按 ⌘⌫ 加入")
    let note = NSTextField(labelWithString:"")
    let trash = NSButton(title:"移入废纸篓…",target:nil,action:nil)
    private(set) var confirmation:CleanupConfirmation?
    private(set) var checkedActions:[Bool] = []
    let alternate = NSButton(title:"永久删除…",target:nil,action:nil)
    var selection = Tally(active:true)
    var focus:Tally?
    var chartSelection:Tally {focus ?? selection}
    override var isFlipped:Bool {true}
    override var acceptsFirstResponder:Bool {true}
    func setup(_ panel:RankPanel) {
        self.panel = panel
        isHidden = true
        sections.target = self
        sections.action = #selector(selectSection)
        sections.selectedSegment = 0
        sections.segmentDistribution = .fillEqually
        sections.controlSize = .small
        suggestions.setup(panel)
        addSubview(sections)
        addSubview(suggestions)
        previous.target = self
        previous.action = #selector(back)
        heading.font = .systemFont(ofSize:19,weight:.semibold)
        clear.target = self
        clear.action = #selector(clearAll)
        clear.isBordered = false
        clear.font = .systemFont(ofSize:13)
        clear.contentTintColor = .controlAccentColor
        for f in [caption,note,empty,amount] {
            f.alignment = .center
            f.textColor = .secondaryLabelColor
            f.font = .systemFont(ofSize:12)
        }
        empty.maximumNumberOfLines = 2
        empty.lineBreakMode = .byWordWrapping
        emptyTitle.font = .systemFont(ofSize:16,weight:.semibold)
        emptyTitle.alignment = .center
        amount.font = .monospacedDigitSystemFont(ofSize:20,weight:.semibold)
        amount.textColor = .labelColor
        amount.alignment = .right
        caption.alignment = .left
        caption.font = .monospacedDigitSystemFont(ofSize:13,weight:.medium)
        caption.lineBreakMode = .byTruncatingMiddle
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
        for button in [trash,alternate] {
            button.target = self
            button.action = #selector(ask(_:))
            button.bezelStyle = .rounded
            button.controlSize = .large
        }
        trash.contentTintColor = .controlAccentColor
        alternate.contentTintColor = .systemRed
        for v:NSView in [previous,heading,clear,packageIcon,amount,caption,scroll,emptyTitle,empty,note,trash,alternate] {addSubview(v)}
    }
    override func draw(_ dirtyRect:NSRect) {
        panelSurface.setFill()
        bounds.fill()
        guard !scroll.isHidden else {return}
        NSColor.separatorColor.setFill()
        for y in [scroll.frame.minY,scroll.frame.maxY] {R(x:18,y:y,width:bounds.width-36,height:0.5).fill()}
    }
    override func layout() {
        super.layout()
        let w = bounds.width,h = bounds.height
        guard w>200 else {return}
        sections.frame = R(x:42,y:15,width:w-136,height:29)
        suggestions.frame = R(x:0,y:54,width:w,height:h-54)
        previous.frame = R(x:9,y:13,width:32,height:32)
        heading.frame = R(x:42,y:16,width:130,height:28)
        clear.frame = R(x:w-90,y:14,width:78,height:30)
        if scroll.isHidden {
            packageIcon.frame = R(x:w/2-32,y:h/2-79,width:64,height:64)
            emptyTitle.frame = R(x:8,y:h/2+2,width:w-16,height:24)
            empty.frame = R(x:8,y:h/2+33,width:w-16,height:48)
            return
        }
        packageIcon.frame = R(x:22,y:61,width:24,height:24)
        let valueWidth = min(ceil(amount.intrinsicContentSize.width)+8,w-166)
        amount.frame = R(x:w-18-valueWidth,y:60,width:valueWidth,height:29)
        caption.frame = R(x:54,y:65,width:amount.frame.minX-60,height:21)
        scroll.frame = R(x:0,y:105,width:w,height:max(0,h-201))
        table.sizeLastColumnToFit()
        note.frame = R(x:12,y:h-83,width:w-24,height:19)
        let gap:CGFloat = 8
        let width = floor((w-32-gap)/2)
        trash.frame = R(x:16,y:h-56,width:width,height:40)
        alternate.frame = R(x:w-16-width,y:h-56,width:width,height:40)
    }
    func refresh() {
        guard let panel else {return}
        let items = panel.pending.checked
        selection = Tally(active:true)
        selection.replace(IndexSet(integersIn:items.indices)){items[$0]}
        focus = nil
        let count = panel.pending.entries.count
        let isEmpty = count == 0
        // Move focus before AppKit hides the focused table or clear button.
        if isEmpty && !scroll.isHidden {window?.makeFirstResponder(self)}
        amount.stringValue = bytes(selection.amount)
        caption.stringValue = "已选 \(items.count.formatted()) / \(count.formatted()) 项"
        amount.setAccessibilityLabel("已勾选项目占用 "+amount.stringValue)
        clear.isEnabled = !isEmpty
        for v:NSView in [clear,amount,caption,scroll,note,trash,alternate] {v.isHidden = isEmpty}
        packageIcon.isHidden = false
        emptyTitle.isHidden = !isEmpty
        empty.isHidden = !isEmpty
        needsDisplay = true
        needsLayout = true
        trash.isEnabled = !items.isEmpty && !panel.cleaning && panel.map?.scanning == false
        alternate.isEnabled = trash.isEnabled
        note.stringValue = items.isEmpty ? "勾选要处理的项目" : "选择操作后，在弹窗中长按确认"
        table.deselectAll(nil)
        table.reloadData()
        refreshSuggestions()
        if !showingSuggestions && !isEmpty && window?.firstResponder === self {window?.makeFirstResponder(table)}
        panel.map?.updateAgeSummary()
        panel.map?.needsDisplay = true
    }
    @objc func ask(_ sender:NSButton) {
        guard !showingSuggestions,let window,window.attachedSheet == nil,confirmation == nil,
              let panel,panel.reviewing,!panel.cleaning,let map = panel.map,!map.scanning,
              sender.isEnabled,sender === trash || sender === alternate else {return}
        let chosen = panel.pending.checked
        guard !chosen.isEmpty else {return}
        let permanent = sender === alternate
        let scan = map.workspace.scanID, version = panel.pending.version, session = reviewSession
        let sheet = CleanupConfirmation(permanent:permanent,items:chosen,amount:selection.amount)
        confirmation = sheet
        window.beginSheet(sheet) { [weak self] result in
            guard let self,self.confirmation === sheet else {return}
            self.confirmation = nil
            sheet.hold.reset()
            guard result == .OK,sheet.confirmed,panel.reviewing else {return}
            // AppKit may still be detaching the confirmation sheet here.
            DispatchQueue.main.async {
                guard self.reviewSession == session,map.workspace.scanID == scan,panel.pending.version == version,
                      sheet.hold.permanent == permanent,!self.showingSuggestions,
                      panel.pending.checked.elementsEqual(chosen,by:{$0 === $1}) else {return}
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
        finder.contentTintColor = .secondaryLabelColor
        remove.contentTintColor = .secondaryLabelColor
        for v:NSView in [check,icon,name,path,amount,finder,remove] {addSubview(v)}
    }
    required init?(coder:NSCoder) {fatalError()}
    override func menu(for event:NSEvent)->NSMenu? {
        guard let node,let map else{return nil}
        let menu=NSMenu()
        let item=menu.addItem(withTitle:"询问 AI…",action:#selector(askAboutRow),keyEquivalent:"")
        item.representedObject=node
        item.target=self
        item.isEnabled = !map.panel.cleaning
        return menu
    }
    @objc private func askAboutRow(_ sender:NSMenuItem) {
        if let n=sender.representedObject as? Node {map?.workspace.ask(n)}
    }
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
        if CommandLine.arguments.contains("--check") || CommandLine.arguments.contains("--alpha-check") {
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
                } catch {
                    let path = node.path.dropFirst().map{$0.name}.joined(separator:"/")
                    failures.append(path.debugDescription+" · "+error.localizedDescription)
                }
            }
            DispatchQueue.main.async { [success,failures] in
                window.endSheet(sheet)
                panel.cleaning = false
                map.workspace.sharing.finishReview(panel.pending,success:success)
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
                    alert.informativeText = permanent ? "文件夹可能只删除了部分内容，请重新核对。" : "未改用永久删除。"
                    let scroll = NSScrollView(frame:R(x:0,y:0,width:420,height:180))
                    let details = NSTextView(frame:scroll.bounds)
                    details.isEditable = false
                    details.autoresizingMask = .width
                    details.font = .systemFont(ofSize:13)
                    details.textContainerInset = NSSize(width:6,height:6)
                    details.string = failures.joined(separator:"\n\n")
                    scroll.documentView = details
                    scroll.hasVerticalScroller = true
                    alert.accessoryView = scroll
                    alert.beginSheetModal(for:window)
                }
                map.footer.confirm(summary)
                map.start(source,afterCleanup:true)
            }
        }
    }
}

// A non-interactive overlay for button, keyboard and menu actions. The list changes immediately,
// so leaving this view or disabling animation never delays a queued operation.
final class PendingFlight:NSView {
    private let image = NSImageView()
    let badge = NSTextField(labelWithString:"")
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
        image.symbolConfiguration = .init(pointSize:26,weight:.medium)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.contentTintColor = color
        addSubview(image)
        if count > 1 {
            badge.stringValue = count > 99 ? "99+" : String(count)
            badge.font = .monospacedDigitSystemFont(ofSize:11,weight:.semibold)
            badge.alignment = .center
            badge.textColor = .white
            badge.wantsLayer = true
            badge.layer?.backgroundColor = C.darkGray.cgColor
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
