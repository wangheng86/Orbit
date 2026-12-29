import AppKit

// A level contains siblings and a file ranking contains leaves, so within a
// single ranking no selected row can be a descendant of another selected row.
final class Tally {
    let active:Bool
    init(active:Bool = false) {self.active = active}
    var anchor:Int?
    var rows = IndexSet()
    var amount = 0
    var age = AgeBytes()
    var hasItems:Bool {!rows.isEmpty}
    private var marked = Set<ObjectIdentifier>()
    private var counts = [ObjectIdentifier:Int]()
    struct Gesture {
        let base:IndexSet
        let start:Int
        let adding:Bool
        let oldAnchor:Int?
    }
    var gesture:Gesture?
    func contains(_ node:Node)->Bool {marked.contains(ObjectIdentifier(node))}
    func related(_ node:Node)->Bool {
        if counts[ObjectIdentifier(node)] != nil {return true}
        var parent = node.parent
        while let p = parent {
            if contains(p) {return true}
            parent = p.parent
        }
        if let start = node.groupStart,let owner=node.parent {
            var hits = counts[ObjectIdentifier(owner)] ?? 0
            if hits == 0 {return false}
            for i in 0..<start {hits -= counts[ObjectIdentifier(owner.children[i])] ?? 0}
            return hits > 0
        }
        return false
    }
    func replace(_ new:IndexSet,lookup:(Int)->Node?) {
        for row in rows.symmetricDifference(new) {
            guard let node = lookup(row) else {continue}
            let sign = new.contains(row) ? 1 : -1
            if sign>0 {marked.insert(ObjectIdentifier(node))}
            else {marked.remove(ObjectIdentifier(node))}
            amount += sign * node.size
            age.add(node.age,factor:sign)
            var part:Node? = node
            while let n = part {
                let key = ObjectIdentifier(n)
                let count = (counts[key] ?? 0) + sign
                counts[key] = count == 0 ? nil : count
                part = n.parent
            }
        }
        rows = new
    }
}

extension RankPanel {
    @objc func toggleSum() {
        setSum(!tally.active)
        if tally.active {window?.makeFirstResponder(rows)}
    }
    func setSum(_ active:Bool) {
        tally = Tally(active:active)
        sumButton.title = active ? "完成" : "选择"
        sumButton.toolTip = active ? "完成并清除选择" : map?.current.tallyHint ?? "连续拖选多项，查看合计占用"
        map?.clearFocus()
        updateTally()
    }
    @objc func collectSelection() {
        guard tally.hasItems,!reviewing else {return}
        collect(targets(nil))
    }
    private func updateTally() {
        guard let map else {return}
        let canAdd = tally.hasItems && !map.current.directoryReport
        if addSelection.isHidden == canAdd {
            addSelection.isHidden = !canAdd
            timeMenu.isHidden = canAdd || map.current.directoryReport
            needsLayout = true
        }
        if tally.active {
            summary.stringValue = tally.hasItems ? "已选 \(tally.rows.count) 项 · "+map.current.formatted(tally.amount) : "拖选多项"
            summary.toolTip = summary.stringValue+(map.current.countsEvents ? "，仅合计可归属的事件" : map.current.countsFiles ? "，合计不同的变动文件" : "，仅合计已统计占用")
        } else {
            summary.toolTip = nil
            updatePage()
        }
        map.updateAgeSummary()
        map.needsDisplay = true
        retint()
    }
    func beginRange(_ index:Int,extend:Bool) {
        guard let map,map.rankedNode(index) != nil else {return}
        if !tally.active {setSum(true)}
        let start = extend ? tally.anchor ?? index : index
        tally.gesture = Tally.Gesture(base:tally.rows,start:start,
            adding:extend || !tally.rows.contains(index),oldAnchor:tally.anchor)
        tally.anchor = start
        map.clearFocus()
        dragRange(index)
    }
    func dragRange(_ index:Int) {
        guard let map,let g = tally.gesture,index>=0,index<map.rowCount else {return}
        var next = g.base
        let range = min(g.start,index)...max(g.start,index)
        if g.adding {next.insert(integersIn:range)} else {next.remove(integersIn:range)}
        guard next != tally.rows else {return}
        tally.replace(next,lookup:map.rankedNode)
        updateTally()
    }
    func endDrag(cancel:Bool) {
        guard let g = tally.gesture,let map else {return}
        tally.gesture = nil
        if cancel {
            tally.anchor = g.oldAnchor
            tally.replace(g.base,lookup:map.rankedNode)
            updateTally()
        }
    }
    func cancelSelection()->Bool {
        if tally.gesture != nil {endDrag(cancel:true);return true}
        if tally.active {setSum(false);return true}
        return false
    }
    func toggleRow(_ index:Int) {
        beginRange(index,extend:false)
        endDrag(cancel:false)
    }
}
