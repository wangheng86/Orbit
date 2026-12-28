import AppKit

// Keep modifier keys local to Orbit; Finder and other apps never feed this window.
final class OrbitWindow:NSWindow {
    weak var map:MapView?
    override func sendEvent(_ event:NSEvent) {
        if let map {
            if event.type == .flagsChanged {
                map.optionHeld = event.modifierFlags.contains(.option)
            } else if event.type == .keyDown && event.keyCode == 53 {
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
    private var lines:[String] = []
    private var pathHeight:CGFloat = 0
    private var pathText = NSAttributedString()
    var visible:Bool {!isHidden}
    override var isFlipped:Bool {true}
    override func hitTest(_ p:NSPoint)->NSView? {nil}
    func dismiss() {
        delay?.invalidate()
        delay = nil
        isHidden = true
        item = nil
    }
    func request(_ cell:RankCell, in map:MapView, immediate:Bool = false) {
        guard let node = cell.node,!map.panel.tally.active else {dismiss();return}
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
        lines = cell.inspectionLines
        let width = min(342,map.bounds.width-24)
        guard width > 160,lines.count>=2 else {dismiss();return}
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byCharWrapping
        pathText = NSAttributedString(string:lines[1],attributes:[.font:NSFont.systemFont(ofSize:12),
            .foregroundColor:NSColor.secondaryLabelColor,.paragraphStyle:style])
        let size = pathText.boundingRect(with:NSSize(width:width-30,height:10000),options:[.usesLineFragmentOrigin,.usesFontLeading])
        pathHeight = max(21,min(104,ceil(size.height)+5))
        let height = CGFloat(lines.count-1)*21+pathHeight+28
        guard height < map.bounds.height-16 else {dismiss();return}
        frame = NSRect(x:map.bounds.width-width-6,y:max(8,min(row.midY-height/2,map.bounds.height-height-8)),width:width,height:height)
        isHidden = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect:NSRect) {
        let outline = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:14,yRadius:14)
        panelSurface.setFill()
        outline.fill()
        NSColor.separatorColor.setStroke()
        outline.stroke()
        for (i,line) in lines.enumerated() {
            if i==1 {
                pathText.draw(with:NSRect(x:15,y:36,width:bounds.width-30,height:pathHeight-2),
                              options:[.usesLineFragmentOrigin,.usesFontLeading,.truncatesLastVisibleLine])
                continue
            }
            let frame = NSRect(x:15,y:13+CGFloat(i)*21+(i>1 ? pathHeight-21:0),width:bounds.width-30,height:21)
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
    var lens:Bool {source != nil && (optionHeld || lensPinned)}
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
        button.isHidden = source == nil || scanning
        guard !button.isHidden else {footer.needsLayout=true;return}
        let sum = panel.tally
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
