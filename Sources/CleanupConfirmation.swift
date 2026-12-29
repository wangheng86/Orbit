import AppKit

// Timing and the shared text/fill edge follow microinteractions.dev/hold-confirm/.
// The timer measures uninterrupted input, independently of animation frame rate.
final class CleanupHold:NSButton {
    enum Phase {case idle,holding,returning,confirmed}
    private(set) var phase = Phase.idle
    private(set) var started:TimeInterval = 0
    private(set) var fraction:CGFloat = 0
    private var released:CGFloat = 0
    private var timer:Timer?
    private var key:UInt16?
    var completed:(()->Void)?
    let permanent:Bool
    private var prompt:String {permanent ? "按住永久删除" : "按住移入废纸篓"}
    var duration:Double {permanent ? 2 : 1.2}
    private var now:Double {ProcessInfo.processInfo.systemUptime}
    init(permanent:Bool) {
        self.permanent = permanent
        super.init(frame:.zero)
        title = ""
        bezelStyle = .rounded
        controlSize = .large
        setAccessibilityLabel(prompt)
        setAccessibilityHelp("持续按住鼠标或空格键 \(duration) 秒，提前松开取消")
    }
    required init?(coder:NSCoder) {fatalError()}
    override var acceptsFirstResponder:Bool {true}
    override func draw(_ dirtyRect:NSRect) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let done = phase == .confirmed
        let transition = done ? (reduce ? 1 : min(1,(now-started)/0.16)) : 0
        // Let AppKit draw the same bezel as Cancel. Clip only elapsed progress.
        super.draw(dirtyRect)
        // The large rounded bezel is 28 pt high in its 40 pt hit target.
        let rect = bounds.insetBy(dx:0,dy:max(0,(bounds.height-28)/2))
        // Inset the fill one point so the native antialiased rim stays visible.
        let interior = rect.insetBy(dx:1,dy:1)
        let radius = interior.height/2
        let shape = NSBezierPath(roundedRect:interior,xRadius:radius,yRadius:radius)
        let text = phase == .holding || done ? "继续按住…" : prompt
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        label(text,rect,14,permanent ? .systemRed : .controlAccentColor,.semibold,.center)
        if fraction > 0 {
            R(x:interior.minX,y:interior.minY,width:interior.width*fraction,height:interior.height).clip()
            (permanent ? C(srgbRed:0.76,green:0.13,blue:0.15,alpha:1) : C(srgbRed:0.02,green:0.37,blue:0.78,alpha:1)).setFill()
            rect.fill()
            label(text,rect.offsetBy(dx:0,dy:-5*transition),14,C.white.withAlphaComponent(1-transition),.semibold,.center)
            if done {
                let color = C.white.withAlphaComponent(transition)
                let line = rect.offsetBy(dx:8,dy:5*(1-transition))
                symbol("checkmark",rect.midX-30,line.midY,13,color)
                label("已确认",line,14,color,.semibold,.center)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }
    private func startTimer() {
        timer?.invalidate()
        let tick = Timer(timeInterval:1/60,repeats:true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {timer.invalidate();return}
                guard let window = self.window,window.isKeyWindow,NSApp.isActive else {self.reset();return}
                if self.phase == .holding {
                    if let key = self.key {
                        if window.firstResponder !== self || !CGEventSource.keyState(.combinedSessionState,key:key) {self.releaseHold()}
                    } else if NSEvent.pressedMouseButtons & 1 == 0 ||
                              !self.bounds.contains(self.convert(window.mouseLocationOutsideOfEventStream,from:nil)) {
                        self.releaseHold()
                    }
                }
                self.advance(self.now)
            }
        }
        timer = tick
        RunLoop.main.add(tick,forMode:.common)
    }
    private func begin(_ key:UInt16? = nil) {
        guard phase == .idle || phase == .returning else {return}
        self.key = key
        phase = .holding
        fraction = 0
        started = now
        needsDisplay = true
        startTimer()
    }
    func advance(_ time:TimeInterval) {
        let elapsed = max(0,time-started)
        switch phase {
        case .idle:return
        case .holding:
            fraction = min(1,elapsed/duration)
            if elapsed >= duration {
                phase = .confirmed
                started = time
                key = nil
            }
        case .returning:
            fraction = released*pow(max(0,1-elapsed/0.18),3)
            if elapsed >= 0.18 {reset()}
        case .confirmed:
            if elapsed >= 0.16 {
                timer?.invalidate()
                timer = nil
                let action = completed
                completed = nil
                action?()
            }
        }
        needsDisplay = true
    }
    func reset() {
        timer?.invalidate()
        timer = nil
        key = nil
        phase = .idle
        fraction = 0
        needsDisplay = true
    }
    private func releaseHold() {
        guard phase == .holding else {return}
        key = nil
        started = now
        released = fraction
        phase = .returning
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || fraction == 0 {reset()}
        needsDisplay = true
    }
    override func mouseDown(with event:NSEvent) {
        guard key == nil else {return}
        window?.makeFirstResponder(self)
        begin()
    }
    override func mouseDragged(with event:NSEvent) {
        if key == nil && !bounds.contains(convert(event.locationInWindow,from:nil)) {releaseHold()}
    }
    override func mouseUp(with event:NSEvent) {if key == nil {releaseHold()}}
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 49 {
            if !event.isARepeat {begin(49)}
        } else {super.keyDown(with:event)}
    }
    override func keyUp(with event:NSEvent) {
        if event.keyCode == key {releaseHold()} else {super.keyUp(with:event)}
    }
    override func resignFirstResponder()->Bool {
        if key != nil {releaseHold()}
        return super.resignFirstResponder()
    }
}

final class CleanupConfirmation:NSPanel {
    let hold:CleanupHold
    private(set) var confirmed = false
    private let cancelButton = NSButton(title:"取消",target:nil,action:nil)
    init(permanent:Bool,items:[Node],amount:Int) {
        hold = CleanupHold(permanent:permanent)
        super.init(contentRect:R(x:0,y:0,width:344,height:230),styleMask:[.titled],backing:.buffered,defer:false)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName:permanent ? "exclamationmark.triangle.fill" : "trash",accessibilityDescription:nil)
        icon.contentTintColor = permanent ? .systemRed : .controlAccentColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = R(x:152,y:171,width:40,height:40)
        let subject = items.count == 1 ? "「"+items[0].name+"」" : "\(items.count) 个项目"
        let heading = NSTextField(labelWithString:permanent ? "永久删除"+subject+"？" : "将"+subject+"移入废纸篓？")
        heading.font = .systemFont(ofSize:17,weight:.semibold)
        heading.lineBreakMode = .byTruncatingMiddle
        heading.alignment = .center
        heading.toolTip = heading.stringValue
        heading.frame = R(x:18,y:139,width:308,height:25)
        let folders = items.filter(\.folder).count
        let summary = NSTextField(labelWithString:"合计 "+bytes(amount)+(folders > 0 ? " · 含 \(folders) 个文件夹的全部内容" : ""))
        summary.alignment = .center
        summary.textColor = .secondaryLabelColor
        summary.frame = R(x:12,y:114,width:320,height:20)
        let note = NSTextField(labelWithString:permanent ? "将跳过废纸篓，此操作无法撤销。" : "可在 Finder 的废纸篓中恢复这些项目。")
        note.alignment = .center
        note.textColor = permanent ? .systemRed : .labelColor
        note.frame = R(x:12,y:91,width:320,height:21)
        let hint = NSTextField(labelWithString:permanent ? "持续按住 2 秒确认，提前松开取消" : "持续按住 1.2 秒确认，提前松开取消")
        hint.font = .systemFont(ofSize:12)
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        hint.frame = R(x:10,y:65,width:324,height:19)
        hold.frame = R(x:147,y:16,width:156,height:40)
        cancelButton.target = self
        cancelButton.action = #selector(cancelSheet)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.controlSize = .large
        cancelButton.bezelStyle = .rounded
        cancelButton.frame = R(x:41,y:16,width:98,height:40)
        for v:NSView in [icon,heading,summary,note,hint,hold,cancelButton] {contentView?.addSubview(v)}
        initialFirstResponder = hold
        hold.completed = { [weak self] in
            guard let self,let parent = self.sheetParent else {return}
            self.confirmed = true
            parent.endSheet(self,returnCode:.OK)
        }
    }
    override func resignKey() {
        hold.reset()
        super.resignKey()
    }
    override func cancelOperation(_ sender:Any?) {cancelSheet()}
    @objc func cancelSheet() {
        hold.reset()
        sheetParent?.endSheet(self,returnCode:.cancel)
    }
}
