import AppKit

// Interpolate the Cartesian components to avoid hue wrap at 360 degrees.
struct Ink:Equatable {
    var l:Double, a:Double, b:Double
    init(_ light:Double,_ chroma:Double,_ hue:Double) {
        l = light
        a = chroma*cos(hue * .pi/180)
        b = chroma*sin(hue * .pi/180)
    }
    var hue:Double { atan2(b,a)*180 / .pi }
    func mixed(_ other:Ink,_ t:Double)->Ink {
        var result = self
        result.l += (other.l-l)*t
        result.a += (other.a-a)*t
        result.b += (other.b-b)*t
        return result
    }
    func distance(_ other:Ink)->Double {
        hypot(l-other.l,hypot(a-other.a,b-other.b))
    }
    var color:NSColor {
        // Reduce chroma at constant lightness and hue until the color fits sRGB.
        var xA = a, xB = b
        for _ in 0..<64 {
            let x=pow(l+0.3963377774*xA+0.2158037573*xB,3)
            let y=pow(l-0.1055613458*xA-0.0638541728*xB,3)
            let z=pow(l-0.0894841775*xA-1.291485548*xB,3)
            let v=[4.0767416621*x-3.3077115913*y+0.2309699292*z,-1.2684380046*x+2.6097574011*y-0.3413193965*z,-0.0041960863*x-0.7034186147*y+1.707614701*z]
            if v.allSatisfy({$0>=0 && $0<=1}) {
                let s=v.map{$0<=0.0031308 ? 12.92*$0 : 1.055*pow($0,1/2.4)-0.055}
                return NSColor(srgbRed:s[0],green:s[1],blue:s[2],alpha:1)
            }
            xA *= 0.94; xB *= 0.94
        }
        return NSColor(white:l,alpha:1)
    }
}
func oklch(_ l:Double,_ c:Double,_ h:Double)->NSColor {Ink(l,c,h).color}

final class BranchColors {
    // Scheme B. For wider directories, separate recent neighbors in OKLab.
    static let hues:[Double] = {
        var angles:[Double] = [177,259,329,55,139,294,212,22,93,158]
        while angles.count < 64 {
            let previous = angles.suffix(4).map {Ink(0.69,0.145,$0)}
            func score(_ angle:Double)->Double {
                let ink = Ink(0.69,0.145,angle)
                return previous.map{ink.distance($0)}.min()! + 0.3*ink.distance(previous.last!)
            }
            let candidates = (0..<12).map{Double(angles.count*12+$0)*137.507764}
            angles.append(candidates.max {score($0)<score($1)}!.truncatingRemainder(dividingBy:360))
        }
        return angles
    }()
    var theme:ChartTheme = .standard {
        didSet {
            guard oldValue != theme else {return}
            anchors.removeAll()
            branches.removeAll()
        }
    }
    private var assignments:[ChartTheme:[String:Double]] = [:]
    private var anchors:[ObjectIdentifier:Double] = [:]
    private var source:String?
    private var base = 177.0
    private var branches:[ObjectIdentifier:Double] = [:]
    private weak var center:Node?

    func reset(_ path:String) {
        if path != source {assignments.removeAll(); source = path}
        anchors.removeAll()
        branches.removeAll()
    }
    // Directory identity outlives size reordering in this session.
    private func anchor(_ node:Node)->Double {
        let palette = theme.hues
        guard let parent = node.parent else {return palette[0]}
        let id = ObjectIdentifier(node)
        if let value = anchors[id] {return value}
        let start = anchor(parent)
        // Bound lazy materialization even for folders with millions of items.
        let siblings = parent.children.prefix(96).filter{$0.folder && $0.size>0}
        let rotation = start-palette[0]
        let slot = palette.firstIndex(of:start) ?? 0
        func candidate(_ index:Int)->Double {
            if theme == .standard {return rotation+palette[index%palette.count]}
            return palette[(index+slot)%palette.count]
        }
        var used = [Double]()
        let prefix = parent.path.map(\.name).joined(separator:"/")+"/"
        for child in siblings {
            if let hue = assignments[theme]?[prefix+child.name] { used.append(hue) }
        }
        var last:Double?
        for (i,child) in siblings.enumerated() {
            let key = prefix+child.name
            let childID = ObjectIdentifier(child)
            let hue:Double
            if let existing = assignments[theme]?[key] {hue = existing}
            else {
                let proposed = candidate(i)
                func distance(_ x:Double,_ y:Double)->Double {Ink(0.69,0.145,x).distance(Ink(0.69,0.145,y))}
                if (theme == .standard || i < palette.count) && used.contains(where:{distance($0,proposed)<0.015}) {
                    let choices = theme == .standard ? (0..<16).map{proposed+Double($0)*137.507764} : palette
                    func score(_ x:Double)->Double {
                        let adjacent = last.map{distance(x,$0)} ?? 0
                        return (used.map{distance(x,$0)}.min() ?? 0)+0.2*adjacent
                    }
                    hue = choices.max{score($0)<score($1)}!
                } else {hue = proposed}
                used.append(hue)
                assignments[theme,default:[:]][key] = hue
            }
            anchors[childID] = hue
            last = hue
        }
        return anchors[id] ?? candidate(node.rank)
    }
    func enter(_ root:Node) {
        center = root
        base = anchor(root.groupStart == nil ? root : root.parent ?? root)
        branches.removeAll(keepingCapacity:true)
    }
    func ink(_ n:Node)->Ink {
        if n.groupStart != nil, let parent = n.parent {
            return Ink(0.73,0.056,parent === center || center?.parent === parent && center?.groupStart != nil ? base : ink(parent).hue)
        }
        if n.note != nil {return Ink(0.66,0.048,303)}
        if n === center {return Ink(0.76,0.135,base)}
        var first = n
        var depth = 0
        let owner = center?.groupStart == nil ? center : center?.parent
        while let p = first.parent,p !== owner {first = p;depth += 1}
        let id = ObjectIdentifier(first)
        let h:Double
        if !first.folder {h = base}
        else if let hue = branches[id] {h = hue}
        else {h = anchor(first);branches[id] = h}
        if !n.folder {return Ink(0.65+0.044*Double(n.rank%3),0.034,h)}
        let tone = theme.branch(h)
        if depth == 0 {return tone}
        let d = Double(min(4,depth))
        let delta = [0.02,-0.045,0.04,-0.01][n.rank%4]
        let shift = [-7.0,8,0,4][n.rank%4]
        if theme == .standard {return Ink(0.69+0.053*d+delta,0.145-0.014*d,h+shift)}
        let drift = theme == .bay && h >= 210 ? -12*d : 0
        return Ink(tone.l+0.053*d+delta,hypot(tone.a,tone.b)-0.014*d,h+drift+shift)
    }
}

// Radii are expressed as fractions of the available ring width, so resizing
// or reversing a transition keeps the geometry on screen continuous.
struct RingFrame {
    let node:Node
    var a,b,inner,outer,opacity:Double
    var ink:Ink
    var id:ObjectIdentifier {ObjectIdentifier(node)}
    func blended(to target:RingFrame,by t:Double)->RingFrame {
        var result = self
        result.a += (target.a-a)*t
        result.b += (target.b-b)*t
        result.inner += (target.inner-inner)*t
        result.outer += (target.outer-outer)*t
        result.opacity += (target.opacity-opacity)*t
        result.ink = ink.mixed(target.ink,t)
        return result
    }
}
