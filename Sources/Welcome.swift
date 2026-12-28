import AppKit
import QuartzCore

// A one-shot, non-interactive illustration. No scan or progress state is implied.
final class WelcomeView:NSView {
    static let duration = 1.42
    private var clock:CADisplayLink?
    private var began:CFTimeInterval?
    private(set) var progress:Double = 1
    override var isFlipped:Bool {true}
    override func hitTest(_ point:NSPoint)->NSView? {nil}

    override init(frame:NSRect) {
        super.init(frame:frame)
        wantsLayer = true
        setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(accessibilityChanged(_:)),
            name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
    }
    required init?(coder:NSCoder) {fatalError()}
    @objc private func accessibilityChanged(_ notification:Notification) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {finish()}
        needsDisplay = true
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if newWindow == nil {finish()}
        super.viewWillMove(toWindow:newWindow)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    func play(reduceMotion:Bool) {
        guard !reduceMotion else {finish();return}
        guard window != nil,!isHidden,clock == nil else {return}
        progress = 0
        needsDisplay = true
        let link = displayLink(target:self,selector:#selector(frameTick(_:)))
        clock = link
        link.add(to:.main,forMode:.common)
    }
    @objc private func frameTick(_ link:CADisplayLink) {
        guard let began else {self.began = link.targetTimestamp;return}
        let t = (link.targetTimestamp-began)/Self.duration
        if t >= 1 || isHidden {finish();return}
        progress = max(0,t)
        needsDisplay = true
    }
    func finish() {
        clock?.invalidate()
        clock = nil
        began = nil
        guard progress != 1 else {return}
        progress = 1
        needsDisplay = true
    }
    override func draw(_ dirtyRect:NSRect) {
        WelcomeArt.draw(in:bounds,progress:progress,dark:effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua,
                        solid:NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }
}

enum WelcomeArt {
    // The balanced preview in Orbit.html, in clockwise degrees from twelve.
    // Only geometry is included. Each row represents siblings of a single parent.
    private static let right:[[Double]] = [
        [0,199.061],
        [0,148.348,182.615,195.908,199.061],
        [0,133.271,144.063,146.298,148.348],
        [0,62.462,90.264,110.453,125.263,129.836,133.271]
    ]
    private static let tips = [294.277,308.549,317.572,325.385,332.691,339.017,344.600,349.393,351.936,354.299,360]
    private static func ease(_ t:Double,_ a:Double,_ b:Double)->Double {
        let s = min(1,max(0,(t-a)/(b-a)))
        return s*s*(3-2*s)
    }
    private static func rgb(_ hex:Int)->NSColor {
        NSColor(srgbRed:Double(hex>>16)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255,alpha:1)
    }
    // The same Bay swatches stay attached to the original arcs during the move.
    // For new branches the gradient spans the ring, not the individual slice.
    private static func wash(_ colors:Int...)->NSGradient {
        NSGradient(colors:colors.map(rgb))!
    }
    private static let blueCore = wash(0x3888e7,0x2457d2)
    private static let blueBand = wash(0x43bff6,0x387ef0)
    private static let blueRim = [
        wash(0x83dbff,0x5bb9fa),wash(0x75dcff,0x49b1fa),
        wash(0x80dfff,0x55c5fc),wash(0xa0f0fd,0x6ad4fc)
    ]
    private static let blueEdge = wash(0xa1ecff,0x80d8ff)
    private static let tealCore = wash(0x03a89e,0x46d7c9)
    private static let tealBand = wash(0x11bbc0,0x149ad2)
    private static let tealRim = [
        wash(0x20d1c7,0x03aaa2),wash(0x51e1df,0x22ccc9),
        wash(0x41d6ce,0x15c2bb),wash(0x60e5db,0x39d4c8),wash(0x60e9d0,0x41d8c3)
    ]
    private static let crown = [0x7dedcd,0x98f4b4,0xbbf69d,0xe4fc9e,0xcaf89b,
                                0xa2f3ae,0x88edbf,0x62dfc2,0x4ad7bd,0x37ccb4].map {wash($0,$0)}
    private static let rings = [
        wash(0x22c9af,0x059fc4,0x3373e1),wash(0x50dec1,0x23c2d8,0x3c93f2),
        wash(0x7aebc9,0x50d9e8,0x54b5fa),wash(0xb4f6aa,0x7deedf,0x87dafe)
    ]
    static func draw(in bounds:NSRect,progress t:Double,dark:Bool,solid:Bool) {
        let pivot = ease(t,0.10,0.60)
        let peel = ease(t,0.11,0.48)
        let split = ease(t,0.32,0.75)
        let size = min(bounds.width,bounds.height)/208
        let origin = NSPoint(x:bounds.midX,y:bounds.midY)
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        let transform = NSAffineTransform()
        transform.translateX(by:origin.x,yBy:origin.y)
        transform.scale(by:size)
        transform.concat()
        let tile = 134.0
        let scale = tile/1049
        // The icon crops a sunburst with its pole just beyond the right edge.
        // Move this same pole into the window as the rings contract into place.
        let center = NSPoint(x:624*scale*(1-pivot)-5*pivot,y:-37*scale*(1-pivot)+3*pivot)
        let hole = 435*scale*(1-pivot)+95*0.34*pivot
        let band = 202*scale*(1-pivot)+42*0.34*pivot
        if peel < 1 {
            let extent = tile/2+37*peel
            let rect = NSRect(x:-extent,y:-extent,width:extent*2,height:extent*2)
            let edge = extent*(0.5+0.5*peel)
            let mask = NSBezierPath(roundedRect:rect,xRadius:edge,yRadius:edge)
            NSGraphicsContext.saveGraphicsState()
            if !solid {
                let shadow = NSShadow()
                shadow.shadowOffset = NSSize(width:0,height:-2)
                shadow.shadowBlurRadius = 6
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.10*(1-peel))
                shadow.set()
            }
            rgb(dark ? 0x28313e:0xfefdfd).withAlphaComponent(1-peel).setFill()
            mask.fill()
            NSGraphicsContext.restoreGraphicsState()
            mask.addClip()
            if !solid {
                let tint = rgb(0x33c4d5)
                let p = NSPoint(x:-6,y:2)
                NSGradient(starting:tint.withAlphaComponent(0.23*(1-peel)),ending:tint.withAlphaComponent(0))?
                    .draw(fromCenter:p,radius:0,toCenter:p,radius:61,options:[])
            }
        }
        let line = rgb(dark ? 0x191b1f:0xffffff)
        func arc(_ level:Int,_ a:Double,_ b:Double,_ paint:NSGradient,radial:Double = 1,index:Int? = nil) {
            guard b-a>0.001,radial>0.001 else {return}
            let inner = hole+Double(level)*band
            let outer = inner+(band-0.34*pivot)*radial
            let shape = NSBezierPath()
            shape.appendArc(withCenter:center,radius:outer,startAngle:a-90,endAngle:b-90)
            shape.appendArc(withCenter:center,radius:inner,startAngle:b-90,endAngle:a-90,clockwise:true)
            shape.close()
            if let index {
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                paint.draw(from:NSPoint(x:center.x,y:center.y-outer),to:NSPoint(x:center.x,y:center.y+outer),options:[])
                if index%2 == 1 {
                    NSColor.white.withAlphaComponent(0.14).setFill()
                    shape.fill()
                }
                NSGraphicsContext.restoreGraphicsState()
            } else {paint.draw(in:shape,angle:24)}
            line.setStroke()
            shape.lineWidth = min(0.58+0.25*pivot,(b-a)*inner*0.011,(outer-inner)*0.75)
            shape.stroke()
        }

        // Keep the blue and turquoise seams registered with the approved artwork.
        let blue = 199.061, teal = 265.604, mint = tips[0]
        arc(0,blue,teal,blueCore)
        arc(0,teal,mint,tealCore)
        let seam = 261.257
        arc(1,blue,seam,blueBand)
        arc(1,seam,teal-0.574*split,tealBand)
        arc(1,teal-0.574*split,teal,tealRim[0])
        let ocean = [blue,blue+25.612*split,244.323,253.233,261.251]
        for i in blueRim.indices {arc(2,ocean[i],ocean[i+1],blueRim[i])}
        let cyan = [teal,280.138,291.55-4.296*split,mint-3.353*split,mint-0.39*split,mint]
        for i in tealRim.indices {arc(1,cyan[i],cyan[i+1],tealRim[i])}
        let seed = [mint,308.549,317.572,325.385,340]
        func edge(_ i:Int)->Double {seed[min(4,i)]*(1-split)+tips[i]*split}
        for i in crown.indices {arc(0,edge(i),edge(i+1),crown[i])}

        // Each outer band follows its parent. The final state has no rotation,
        // moving highlight or repeated animation competing with real progress.
        for (level,stops) in right.enumerated() {
            let onset = [0.30,0.40,0.46,0.52][level]
            let sweep = ease(t,onset,onset+0.48)
            let radial = level==0 ? 1 : ease(t,onset,onset+0.115)
            let start = level==0 ? edge(crown.count) : 360
            let end = start+(360+stops.last!-start)*sweep
            for i in 0..<(stops.count-1) {
                arc(level,i==0 ? start:360+stops[i],min(360+stops[i+1],end),rings[level],radial:radial,index:i)
            }
        }
        let bud = ease(t,0.57,0.95)
        arc(3,blue,214.656,blueEdge,radial:bud)
        arc(3,214.656,224.673,blueEdge,radial:bud)
    }
}
