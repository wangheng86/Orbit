import AppKit

// Keep modifier keys local to Orbit; Finder and other apps never feed this window.
final class OrbitWindow:NSWindow {
    weak var map:MapView?
    var swipe = SwipeNavigation()
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if event.charactersIgnoringModifiers?.lowercased() == "a",
           event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command,
           let map,map.source != nil,!map.scanning,!map.panel.reviewing,
           !map.panel.rows.isHiddenOrHasHiddenAncestor,attachedSheet == nil,!(firstResponder is NSText) {
            if !event.isARepeat {map.panel.selectAllRows()}
            return true
        }
        if event.keyCode == 51,event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command,
           map?.divider?.chat == nil,!(firstResponder is NSText),attachedSheet==nil,let panel = map?.panel,!panel.reviewing {
            if !event.isARepeat {panel.collect(panel.targets(nil))}
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    // Keep the complete selection gesture on the row, even over a cell button.
    private weak var selectionRows:RankingTable?
    override func sendEvent(_ event:NSEvent) {
        if let map {
            if event.type == .leftMouseDown {
                selectionRows = nil
                let rows = map.panel.rows
                if !event.modifierFlags.contains(.control),
                   !map.panel.reviewing,!rows.isHiddenOrHasHiddenAncestor,!map.scanning,
                   map.panel.receiver == nil,attachedSheet == nil {
                    let point = rows.convert(event.locationInWindow,from:nil)
                    if rows.visibleRect.contains(point),rows.row(at:point) >= 0,
                       !event.modifierFlags.intersection([.command,.shift]).isEmpty || rows.iconCell(at:point) != nil {
                        selectionRows = rows
                        rows.mouseDown(with:event)
                        return
                    }
                }
            } else if let rows = selectionRows {
                if event.type == .leftMouseDragged {
                    rows.mouseDragged(with:event)
                    if map.panel.tally.gesture == nil {selectionRows = nil}
                    return
                }
                if event.type == .leftMouseUp {
                    selectionRows = nil
                    rows.mouseUp(with:event)
                    return
                }
            }
            if event.type == .scrollWheel {
                guard map.navigationEnabled,event.modifierFlags.intersection([.control,.command,.shift]).isEmpty else {
                    swipe.reset()
                    super.sendEvent(event)
                    return
                }
                let action = swipe.read(phase:event.phase,momentum:event.momentumPhase,
                    precise:event.hasPreciseScrollingDeltas,inverted:event.isDirectionInvertedFromDevice,
                    dx:event.scrollingDeltaX,dy:event.scrollingDeltaY,region:map.region(at:event.locationInWindow))
                // Always finish the native scroll sequence before changing rows.
                super.sendEvent(event)
                if let action {map.navigate(action)}
                return
            } else if event.type == .flagsChanged {
                map.optionHeld = event.modifierFlags.contains(.option)
            } else if event.type == .keyDown && event.keyCode == 53 {
                if attachedSheet == nil,let chat=map.divider?.chat {chat.close();return}
                if map.panel.reviewing {map.panel.review.back();return}
                if map.recent.cancel() {return}
                if map.divider?.grip.cancelDrag() == true || map.panel.cancelSelection() {return}
                if map.inspector.visible {
                    map.inspector.dismiss()
                    return
                }
            }
        }
        super.sendEvent(event)
    }
    override func resignKey() {
        swipe.reset()
        selectionRows = nil
        map?.panel.rows.clearIconHover()
        map?.optionHeld = false
        map?.inspector.dismiss()
        _ = map?.divider?.grip.cancelDrag()
        map?.panel.endDrag(cancel:true)
        super.resignKey()
    }
}

final class InspectionCard:NSView {
    weak var item:Node?
    private var delay:Timer?
    private var lookup:Operation?
    private var attributionTask:Task<Void,Never>?
    private var index:AttributionIndex?
    private var indexScan:UUID?
    #if ORBIT_TEST
    var hasAttributionIndex:Bool {index != nil}
    #endif
    private weak var classified:Node?
    private(set) var attribution:AppAttribution?
    private var pointer:NSPoint?
    var onChart:Bool {pointer != nil}
    private var lines:[String] = []
    private var pathHeight:CGFloat = 0
    private var pathText = NSAttributedString()
    var visible:Bool {!isHidden}
    override var isFlipped:Bool {true}
    override func hitTest(_ p:NSPoint)->NSView? {nil}
    func dismiss() {
        delay?.invalidate()
        delay = nil
        lookup?.cancel()
        lookup = nil
        clearAttribution()
        pointer = nil
        isHidden = true
        item = nil
    }
    private func clearAttribution() {
        attributionTask?.cancel()
        attributionTask = nil
        classified = nil
        attribution = nil
    }

    // Run only after the preview delay or explicit Space. Row binding, scrolling and
    // scanning never walk installed apps. Refreshing a usage date retains this result.
    private func classify(_ node:Node,in map:MapView) {
        guard classified !== node else {return}
        clearAttribution()
        classified = node
        guard !map.scanning,node.canQueryUsage,node.groupStart == nil,
              let path = map.diskURL(node)?.path else {return}
        let request = ProjectAttribution.request(for:node,path:path)
        if let info = ProjectBindings.card(node,path:path,map:map,fallback:request?.initial) {
            attribution = info
            return
        }
        guard let query = request else {return}
        attribution = query.initial
        guard query.initial.basis == .pending else {return}
        let scan = map.workspace.scanID
        if indexScan != scan {
            index = AttributionIndex(limited:map.lastScope ?? map.limited)
            indexScan = scan
        }
        guard let index else {return}
        attributionTask = Task(priority:.utility) { [weak self,weak map,weak node] in
            guard let result = try? await index.resolve(query),!Task.isCancelled,
                  let self,let map,let node,self.visible,self.item === node,self.classified === node,
                  !map.scanning,map.workspace.scanID == scan else {return}
            // All async states occupy the same number of rows. Do not move the card under the pointer.
            self.attribution = result
            self.refreshDetails()
        }
    }
    private func refreshDetails() {
        let details = attribution?.rows.map{$0.0+" "+$0.1} ?? []
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue((lines+details).joined(separator:"，"))
        needsDisplay = true
    }
    func request(_ cell:RankCell, in map:MapView, immediate:Bool = false) {
        if onChart {dismiss()}
        guard !map.scanning,let node = cell.node,!map.panel.tally.active else {dismiss();return}
        if item === node && !immediate {return}
        delay?.invalidate()
        item = node
        if visible || immediate {present(cell,in:map);return}
        delay = Timer.scheduledTimer(withTimeInterval:0.35,repeats:false) { [weak self,weak map,weak cell] _ in
            MainActor.assumeIsolated {
                guard let self,let map,let cell,let item=self.item,cell.node === item,
                      map.hover === item,!map.panel.isHidden else {return}
                self.present(cell,in:map)
            }
        }
    }
    func present(_ cell:RankCell,in map:MapView) {
        guard let node=cell.node, node === item,cell.isDescendant(of:map.panel) else {dismiss();return}
        let row = cell.convert(cell.bounds,to:map)
        classify(node,in:map)
        lines = cell.inspectionLines
        place(in:map,rowY:row.midY)
    }

    func request(_ node:Node,at point:NSPoint,in map:MapView) {
        guard !map.panel.tally.active,!map.scanning else {dismiss();return}
        if onChart,item === node {
            pointer = point
            if visible && frame.insetBy(dx:-18,dy:-18).contains(point) {place(in:map)}
            return
        }
        dismiss()
        item = node
        pointer = point
        delay = Timer.scheduledTimer(withTimeInterval:0.35,repeats:false) { [weak self,weak map,weak node] _ in
            MainActor.assumeIsolated {
                guard let self,let map,let node,self.onChart,self.item === node,
                      map.hover === node,!map.scanning,!map.panel.tally.active else {return}
                self.showSector(node,in:map)
            }
        }
    }
    private func showSector(_ node:Node,in map:MapView) {
        let url = map.diskURL(node)
        let path = url?.path ?? node.parent.flatMap{map.diskURL($0)}?.path ?? map.current.name
        classify(node,in:map)
        let querying = node.canQueryUsage && url != nil
        lines = node.inspection(path:path,total:map.current.size,usage:querying ? "正在查询" : "—")
        place(in:map)
        guard querying,let url else {return}
        lookup = map.panel.usage.request(url) { [weak self,weak map,weak node] date in
            guard let self,let map,let node,self.onChart,self.item === node,map.hover === node else {return}
            self.lines = node.inspection(path:path,total:map.current.size,usage:ActivityDate.exact(date))
            self.refreshDetails()
        }
    }
    private var attributionHeight:CGFloat {
        guard let attribution else {return 0}
        return CGFloat(attribution.rows.count)*21+14
    }
    private func place(in map:MapView,rowY:CGFloat? = nil) {
        let width = min(342,map.bounds.width-24)
        guard width > 160,lines.count>=2 else {dismiss();return}
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        pathText = NSAttributedString(string:lines[1],attributes:[.font:NSFont.systemFont(ofSize:12),
            .foregroundColor:NSColor.secondaryLabelColor,.paragraphStyle:style])
        let size = pathText.boundingRect(with:NSSize(width:width-30,height:10000),options:[.usesLineFragmentOrigin,.usesFontLeading])
        let fixed = CGFloat(lines.count-1)*21+28+attributionHeight
        let limit = onChart ? min(104,map.bounds.midY-fixed-32) : 104
        pathHeight = max(21,min(limit,ceil(size.height)+5))
        let height = fixed+pathHeight
        guard height < map.bounds.height-16 else {dismiss();return}
        if let pointer {
            // The opposite corner keeps the sector and the pointer unobstructed.
            // Stay put within a sector until the pointer approaches the card.
            let x = pointer.x >= map.center.x ? 12 : map.bounds.width-width-12
            let y = pointer.y >= map.center.y ? 12 : map.bounds.height-height-12
            frame = NSRect(x:x,y:y,width:width,height:height)
        } else if let rowY {
            frame = NSRect(x:map.bounds.width-width-6,y:max(8,min(rowY-height/2,map.bounds.height-height-8)),width:width,height:height)
        } else {return}
        isHidden = false
        refreshDetails()
    }
    override func draw(_ dirtyRect:NSRect) {
        let outline = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:14,yRadius:14)
        panelSurface.setFill()
        outline.fill()
        NSColor.separatorColor.setStroke()
        outline.stroke()
        // Size and attribution form the first section. Existing timestamps stay together.
        let extra = attributionHeight
        if let attribution {
            let top = 55+pathHeight
            let rows = attribution.rows
            for (i,row) in rows.enumerated() {
                let y = top+CGFloat(i)*21
                let protect = i == rows.count-1 && attribution.recovery == .protect
                if protect {
                    let style = NSImage.SymbolConfiguration(pointSize:11,weight:.semibold)
                        .applying(.init(paletteColors:[.systemOrange]))
                    let warning = NSImage(systemSymbolName:"exclamationmark.triangle",accessibilityDescription:nil)?
                        .withSymbolConfiguration(style)
                    warning?.draw(in:R(x:14,y:y+4,width:14,height:13),from:.zero,
                                  operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
                }
                label(row.0,R(x:protect ? 32:15,y:y,width:62,height:21),12,.secondaryLabelColor)
                label(row.1,R(x:95,y:y,width:bounds.width-110,height:21),12,.labelColor,i==0 || protect ? .semibold:.medium,.right)
            }
            box(R(x:15,y:top+extra-9,width:bounds.width-30,height:1),.separatorColor)
        }
        for (i,line) in lines.enumerated() {
            if i==1 {
                pathText.draw(with:NSRect(x:15,y:36,width:bounds.width-30,height:pathHeight-2),
                              options:[.usesLineFragmentOrigin,.usesFontLeading,.truncatesLastVisibleLine])
                continue
            }
            let frame = NSRect(x:15,y:13+CGFloat(i)*21+(i>1 ? pathHeight-21:0)+(i>2 ? extra:0),width:bounds.width-30,height:21)
            let parts = line.components(separatedBy:"\t")
            if parts.count==2 {
                label(parts[0],frame,12,.secondaryLabelColor)
                label(parts[1],frame,12,.labelColor,.medium,.right)
            } else {
                label(line,frame,i==0 ? 14:12,.labelColor,i==0 ? .semibold:.regular)
            }
        }
    }
}

extension MapView {
    var lens:Bool {source != nil && !current.directoryReport && (optionHeld || lensPinned)}
    var reduceMotion:Bool {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}
    @objc func toggleLens() {lensPinned.toggle()}
    func refreshLens() {
        guard source != nil else {return}
        needsDisplay = true
        panel.retint()
        updateAgeSummary()
    }
    func updateAgeSummary() {
        let button = footer.age
        button.isHidden = source == nil || scanning || current.directoryReport
        guard !button.isHidden else {footer.needsLayout=true;return}
        let sum = panel.reviewing ? panel.review.selection : panel.tally
        let age = sum.hasItems ? sum.age : current.age
        let scope = sum.hasItems ? "所选" : "当前"
        button.title = (lens ? "蓝新 · 橙旧   " : "⌥  ") + "超 1 年未修改 " + bytes(age.old)
        button.state = lensPinned ? .on : .off
        button.toolTip = scope+"范围内超过一年未修改的文件占用 "+bytes(age.old)+"，时间未知 "+bytes(age.unknown)+"。\n按住 ⌥ 临时查看，点击固定或退出。橙色表示较旧，蓝色表示较新，灰色表示时间未知。"
        button.setAccessibilityLabel(button.title+"，切换时间透视")
        footer.needsLayout = true
    }
    static let oldInk = Ink(0.74,0.17,51)
    static let recentInk = Ink(0.77,0.059,239)
    static let unknownInk = Ink(0.72,0,0)
    func ageInk(_ node:Node)->Ink {
        let age = node.age
        let dated = node.size-age.unknown
        guard dated>0 else {return Self.unknownInk}
        let ink = Self.recentInk.mixed(Self.oldInk,Double(age.old)/Double(dated))
        return ink.mixed(Self.unknownInk,Double(age.unknown)/Double(node.size))
    }
    func clearEffects() {
        inspector.dismiss()
        flashTimer?.invalidate()
        returnNode = nil
        returnStrength = 0
        finishIntro()
    }
    func flashReturn(_ node:Node) {
        returnNode = node
        let start = CACurrentMediaTime() + (reduceMotion ? 0 : 0.36)
        returnStrength = reduceMotion ? 1 : 0
        panel.retint()
        needsDisplay = true
        flashTimer = Timer.scheduledTimer(withTimeInterval:1/60,repeats:true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {timer.invalidate();return}
                let t = (CACurrentMediaTime()-start)/0.6
                if t<0 {return}
                if t>=1 {
                    timer.invalidate()
                    self.returnNode = nil
                    self.returnStrength = 0
                } else {self.returnStrength = self.reduceMotion ? 1 : min(1,(1-t)*1.6)}
                self.panel.retint()
                self.needsDisplay = true
            }
        }
    }
    func finishIntro() {
        guard intro < 1 else {return}
        introTimer?.invalidate()
        intro = 1
        meter.alphaValue = 1
        meter.update(active:false,fraction:0)
        panel.alphaValue = divider?.fraction ?? 1
        needsDisplay = true
    }
    func introduceScan() {
        guard !reduceMotion else {return}
        intro = 0
        needsLayout = true
        meter.update(active:true,fraction:1)
        panel.alphaValue = 0
        let start = CACurrentMediaTime()
        introTimer = Timer.scheduledTimer(withTimeInterval:1/60,repeats:true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {timer.invalidate();return}
                let t=(CACurrentMediaTime()-start)/0.4
                if t>=1 || self.reduceMotion {self.finishIntro();return}
                self.intro = t
                self.meter.alphaValue = min(1,max(0,1.4-t*4))
                self.panel.alphaValue = min(1,max(0,(t-0.52)/0.48))*(self.divider?.fraction ?? 1)
                self.needsDisplay = true
            }
        }
    }
}
