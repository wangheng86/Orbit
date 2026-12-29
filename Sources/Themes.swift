import AppKit

enum ChartTheme:String, CaseIterable {
    case standard, dawn, bay

    var title:String {
        switch self {
        case .standard:return "默认"
        case .dawn:return "朝霞"
        case .bay:return "海湾"
        }
    }
    // Alternate warm and cool neighbours within each theme. The first 12
    // positions cover every individually drawn sibling of a directory.
    var hues:[Double] {
        switch self {
        case .standard:return BranchColors.hues
        case .dawn:return [24,320,72,351,288,47,335,86,6,304,58,343,16,278,39,314]
        case .bay:return [257,178,219,128,238,156,195,265,113,166,207,141,227,186,248,148]
        }
    }
    func branch(_ hue:Double)->Ink {
        switch self {
        case .standard:return Ink(0.69,0.145,hue)
        case .dawn:
            let light = hue < 95 && hue > 40 ? 0.77 : hue >= 275 && hue < 330 ? 0.645 : 0.705
            return Ink(light,0.156,hue)
        case .bay:
            let light = hue < 155 ? 0.78 : hue > 230 ? 0.635 : 0.705
            return Ink(light,hue > 230 ? 0.162 : 0.128,hue)
        }
    }
    var swatch:NSImage {
        let inks = hues.prefix(4).map {branch($0).color}
        return NSImage(size:NSSize(width:43,height:14),flipped:false) { _ in
            for (i,ink) in inks.enumerated() {
                ink.setFill()
                NSBezierPath(ovalIn:NSRect(x:i*11,y:2,width:10,height:10)).fill()
            }
            return true
        }
    }
}

final class ThemeMenu:NSMenu {
    private weak var map:MapView?
    private let key = "OrbitChartTheme"
    private var save = true
    func configure(_ map:MapView) {
        self.map = map
        save = !CommandLine.arguments.contains("--check")
        for theme in ChartTheme.allCases {
            let choice = addItem(withTitle:theme.title,action:#selector(selectTheme(_:)),keyEquivalent:"")
            choice.representedObject = theme.rawValue
            choice.target = self
            choice.image = theme.swatch
        }
        let value = save ? UserDefaults.standard.string(forKey:key) : nil
        apply(value.flatMap(ChartTheme.init(rawValue:)) ?? .standard)
    }
    @objc private func selectTheme(_ item:NSMenuItem) {
        guard let value = item.representedObject as? String,let theme = ChartTheme(rawValue:value) else {return}
        apply(theme)
        if save {UserDefaults.standard.set(value,forKey:key)}
    }
    private func apply(_ theme:ChartTheme) {
        for item in items {item.state = (item.representedObject as? String) == theme.rawValue ? .on : .off}
        map?.applyTheme(theme)
    }
}
