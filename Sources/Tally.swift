import AppKit

// A level contains siblings and a file ranking contains leaves, so within a
// single ranking no selected row can be a descendant of another selected row.
final class Tally {
    let active:Bool
    init(active:Bool = false) {self.active = active}
    var selectingAll = false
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
    private var allSelected:Bool {
        guard let map,tally.hasItems else {return false}
        return tally.rows.count == map.rowCount && (!map.fileMode || map.files?.finished == true)
    }
    func updateSelectAll() {
        guard let map else {return}
        selectAllBox.isEnabled = map.rowCount > 0 || (map.fileMode && map.files?.finished == false)
        selectAllBox.state = tally.selectingAll ? .mixed : allSelected ? .on : tally.hasItems ? .mixed : .off
        selectAllBox.toolTip = tally.selectingAll || allSelected ? "取消全选（Esc）" : "全选当前列表（⌘A）"
    }
    @objc func toggleAllRows() {
        if allSelected || tally.selectingAll {setSum(false)}
        else {selectAllRows()}
    }
    func selectAllRows() {
        guard !allSelected,!tally.selectingAll,!reviewing,selectAllBox.isEnabled else {return}
        window?.makeFirstResponder(rows)
        rows.deselectAll(nil)
        setSum(true)
        tally.selectingAll = true
        selectNextBatch()
    }
    // File rankings are lazy. Yield between batches so Escape and navigation can cancel.
    private func selectNextBatch() {
        guard let map else {return}
        if map.scanning {setSum(false);return}
        let limit = tally.rows.count+2048
        if map.fileMode {map.files?.load(limit)}
        let end = min(limit,map.rowCount)
        tally.replace(IndexSet(integersIn:0..<end),lookup:map.rankedNode)
        if end < map.rowCount || (map.fileMode && map.files?.finished == false) {
            DispatchQueue.main.async { [weak self,weak batch = tally] in
                guard let self,let batch,self.tally === batch,batch.selectingAll else {return}
                self.selectNextBatch()
            }
        } else {
            tally.selectingAll = false
            if !tally.hasItems {setSum(false);return}
            tally.anchor = 0
        }
        if rows.numberOfRows != map.rowCount {rows.noteNumberOfRowsChanged()}
        updateTally()
    }
    func setSum(_ active:Bool) {
        rows.clearIconHover()
        tally = Tally(active:active)
        if !active {rows.deselectAll(nil)}
        map?.clearFocus()
        updateTally()
    }
    @objc func collectSelection() {
        guard tally.hasItems,!reviewing else {return}
        let origin = convert(P(x:addSelection.frame.midX,y:addSelection.frame.midY),to:nil)
        collect(targets(nil),originInWindow:origin)
    }
    private func updateTally() {
        guard let map else {return}
        updateSelectAll()
        let canAdd = tally.hasItems && !tally.selectingAll && !map.current.directoryReport
        if addSelection.isHidden == canAdd {
            addSelection.isHidden = !canAdd
            timeMenu.isHidden = canAdd || map.current.directoryReport
            needsLayout = true
        }
        if tally.active {
            summary.stringValue = tally.selectingAll ? "正在全选 · \(tally.rows.count) 项" : "已选 \(tally.rows.count) 项 · "+map.current.formatted(tally.amount)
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
        if tally.selectingAll {setSum(false)}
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
        }
        if !tally.hasItems {setSum(false)}
        else if cancel {updateTally()}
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
