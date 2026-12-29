import AppKit

enum NavigationAction {case back,forward,up}

// History is scoped to one successful scan. A visit retains the route (including
// virtual groups) and scroll position, never a copy of the directory tree.
struct Visit {
    let route:[Node]
    let directoryMode:Int
    let groupMode:Int
    let levelY:CGFloat
    let fileY:CGFloat
    let ranking:FileRanking?
}

struct NavigationHistory {
    private var prior = [Visit]()
    private var next = [Visit]()
    var canBack:Bool {!prior.isEmpty}
    var canForward:Bool {!next.isEmpty}
    mutating func record(_ current:Visit) {
        next.removeAll()
        if prior.count >= 48 {prior.removeFirst()}
        prior.append(current)
    }
    mutating func move(_ action:NavigationAction,leaving current:Visit)->Visit? {
        switch action {
        case .back:
            guard let target = prior.popLast() else {return nil}
            next.append(current)
            return target
        case .forward:
            guard let target = next.popLast() else {return nil}
            prior.append(current)
            return target
        case .up:return nil
        }
    }
}

// Track only direct, phased scroll gestures. A physical swipe commits once,
// when fingers lift, so reversing a short movement or cancelling is harmless.
struct SwipeNavigation {
    enum Region {case chart,ranking,outside}
    private var start:Region = .outside
    private var x:CGFloat = 0, y:CGFloat = 0
    mutating func reset() {self = SwipeNavigation()}
    mutating func read(phase:NSEvent.Phase, momentum:NSEvent.Phase, precise:Bool,
                       inverted:Bool, dx:CGFloat, dy:CGFloat, region:Region)->NavigationAction? {
        if phase.contains(.cancelled) || !precise || !momentum.isEmpty || phase.isEmpty {
            reset()
            return nil
        }
        if phase.contains(.began) {
            reset()
            start = region
        }
        guard start != .outside else {return nil}
        // Positive x = fingers right. Positive y = fingers up.
        x += inverted ? dx : -dx
        y += inverted ? -dy : dy
        guard phase.contains(.ended) else {return nil}
        defer {reset()}
        if abs(x) >= 64 && abs(x) > abs(y)*1.65 {return x>0 ? .back : .forward}
        if start == .chart && y >= 68 && y > abs(x)*1.65 {return .up}
        return nil
    }
}

extension MapView {
    func region(at p:NSPoint)->SwipeNavigation.Region {
        if bounds.contains(convert(p,from:nil)) {return .chart}
        if !panel.isHidden,panel.bounds.contains(panel.convert(p,from:nil)) {return .ranking}
        return .outside
    }
    var navigationEnabled:Bool {source != nil && !scanning && panel.tally.gesture == nil && press == nil}
    func navigate(_ action:NavigationAction) {
        guard navigationEnabled else {return}
        if action == .up {up();return}
        let leaving = visit()
        guard let target = history.move(action,leaving:leaving),let node = target.route.last else {return}
        go(node,restoring:target)
    }
}
