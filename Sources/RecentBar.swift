import AppKit
import CoreServices

// Sibling of the chart, not a window footer. Opening the date controls only
// changes the chart's canvas. The table and its scroll view keep their frames.
final class RecentBar:NSView {
    weak var map:MapView?
    override var isFlipped:Bool {true}
    let modes = NSSegmentedControl(labels:RecentMode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    let periods = NSSegmentedControl(labels:["1 天","7 天","30 天"],trackingMode:.selectOne,target:nil,action:nil)
    let minimum = NSPopUpButton(frame:.zero,pullsDown:false)
    let caption = NSTextField(labelWithString:"")
    private let progress = NSProgressIndicator()
    private let queue = OperationQueue()
    private var task:BlockOperation?
    private var journal:RecentJournal?
    private weak var indexed:Node?
    private var stamp = Date()
    private var end:UInt64 = 0
    private var request = UUID()
    private var applied:RecentFilter?
    private var message:String?
    private let sizes:[Int64] = [0,10_000_000,100_000_000,1_000_000_000]
    private let days = [1,7,30]
    private var selected:RecentMode {RecentMode(rawValue:Int32(modes.selectedSegment)) ?? .all}
    var loading:Bool {task != nil}
    private(set) var previewing = false
    var previewTitle:String {selected == .added ? "创建时间预览" : "修改时间预览"}
    var space:CGFloat {isHidden ? 0 : selected == .all ? 43 : 78}

    init(_ map:MapView) {
        self.map = map
        super.init(frame:.zero)
        isHidden = true
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        queue.name = "Orbit.History"
        for view in [modes,periods] {
            view.target = self
            view.segmentStyle = .automatic
            view.segmentDistribution = .fillEqually
            addSubview(view)
        }
        modes.action = #selector(chooseMode)
        modes.selectedSegment = 0
        modes.setAccessibilityLabel("空间与近期活动")
        for (i,mode) in RecentMode.allCases.enumerated() {modes.setToolTip(mode.hint,forSegment:i)}
        periods.action = #selector(change)
        periods.controlSize = .small
        periods.selectedSegment = 1
        periods.setAccessibilityLabel("截至扫描时的时间范围")
        minimum.addItems(withTitles:["不限大小","≥ 10 MB","≥ 100 MB","≥ 1 GB"])
        minimum.controlSize = .small
        minimum.selectItem(at:2)
        minimum.setAccessibilityLabel("最小文件占用")
        minimum.target = self
        minimum.action = #selector(change)
        caption.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        caption.alignment = .center
        caption.textColor = .secondaryLabelColor
        caption.lineBreakMode = .byTruncatingTail
        progress.isIndeterminate = true
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        for part:NSView in [minimum,caption,progress] {addSubview(part)}
    }
    required init?(coder:NSCoder) {fatalError()}
    override func layout() {
        super.layout()
        let span = min(404,bounds.width-24)
        let x = round((bounds.width-span)/2)
        modes.frame = NSRect(x:x,y:2,width:span,height:30)
        periods.frame = NSRect(x:x,y:38,width:160,height:25)
        minimum.frame = NSRect(x:x+span-99,y:38,width:99,height:25)
        let start = x+168
        progress.frame = NSRect(x:start,y:42,width:16,height:16)
        let left = start+(loading ? 21 : 0)
        caption.frame = NSRect(x:left,y:42,width:max(1,x+span-left-(minimum.isHidden ? 2:102)),height:18)
    }
    func reset() {
        stop()
        stamp = Date()
        end = FSEventsGetCurrentEventId()
        discardIndex()
        applied = nil
        message = nil
        modes.selectedSegment = 0
        minimum.selectItem(at:2)
        update()
    }
    private func discardIndex() {
        if let old = journal {queue.addOperation {withExtendedLifetime(old){}}}
        journal = nil
        indexed = nil
    }
    func sync() {
        guard let map else {return}
        isHidden = map.source == nil
        for control in [modes,periods] {control.isEnabled = !map.scanning}
        minimum.isEnabled = !map.scanning && !loading
        map.divider?.arrange()
    }
    private func update(_ status:String? = nil) {
        let expanded = selected != .all
        periods.isHidden = !expanded
        minimum.isHidden = selected != .changed
        caption.isHidden = !expanded
        if loading {progress.startAnimation(nil)} else {progress.stopAnimation(nil)}
        let interval = days[periods.selectedSegment]
        let start = Calendar.current.date(byAdding:.day,value:-interval,to:stamp)!
        let fmt = DateFormatter()
        fmt.dateFormat = "M/d"
        let dates = fmt.string(from:start)+" – "+fmt.string(from:stamp)
        let window = ActivityDate.exact(start)+" – "+ActivityDate.exact(stamp)
        caption.stringValue = status ?? message ?? dates
        caption.textColor = message != nil && !loading ? .systemOrange : .secondaryLabelColor
        caption.toolTip = [status ?? message,window,selected.hint,"事件时间按系统日志边界近似划分"].compactMap{$0}.joined(separator:"\n")
        for i in days.indices {
            periods.setToolTip("扫描结束前 \(days[i]) 天",forSegment:i)
        }
        needsLayout = true
        sync()
    }
    private func stop() {
        request = UUID()
        task?.cancel()
        task = nil
        previewing = false
    }
    @discardableResult func cancel()->Bool {
        guard loading else {return false}
        if previewing {
            modes.selectedSegment = 0
            chooseMode()
            return true
        }
        stop()
        modes.selectedSegment = Int(applied?.mode.rawValue ?? 0)
        if let applied {
            periods.selectedSegment = days.firstIndex(of:applied.days) ?? 1
            minimum.selectItem(at:sizes.firstIndex(of:applied.minimum) ?? 2)
        }
        update()
        return true
    }
    @objc func chooseMode() {
        if selected == .all {
            stop()
            applied = nil
            message = nil
            map?.endRecent()
            update()
            return
        }
        periods.selectedSegment = selected == .changed ? 2 : 1
        change()
    }
    @objc func change() {
        guard let map,!map.scanning,selected != .all else {return}
        let scope = map.recentScope ?? map.realDirectory
        guard let base = map.recentURL ?? map.diskURL(scope) else {return}
        if previewing {
            applied = nil
            message = nil
            map.endRecent()
        }
        stop()
        if indexed !== scope {
            discardIndex()
            journal = RecentJournal(root:scope,url:base,asOf:stamp,end:end)
            indexed = scope
        }
        guard let journal else {modes.selectedSegment = 0;update();return}
        map.clearEffects()
        map.clearFocus()
        let filter = RecentFilter(mode:selected,days:days[periods.selectedSegment],minimum:sizes[minimum.indexOfSelectedItem])
        let key = request
        let work = BlockOperation()
        task = work
        update("读取事件…")
        work.addExecutionBlock { [weak self,weak work] in
            guard let work,!work.isCancelled else {return}
            let result = journal.query(filter,task:work,preview:{ [weak self] initial in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.request == key,self.loading,let map = self.map,!map.scanning else {return}
                    self.previewing = true
                    self.applied = filter
                    map.presentRecent(initial,filter:filter,scope:scope,url:base)
                    self.update(self.previewTitle)
                }
            }) { count in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.request == key,self.loading else {return}
                    let value = count >= 10000 ? String(format:"%.1f 万",Double(count)/10000) : count.formatted()
                    self.caption.stringValue = "读取 "+value+" 条"
                    self.caption.toolTip = "已读取 "+count.formatted()+" 条系统事件，按 Esc 取消"
                }
            }
            guard let result,!work.isCancelled else {return}
            DispatchQueue.main.async { [weak self] in
                guard let self,self.request == key,let map = self.map,!map.scanning else {return}
                self.task = nil
                self.previewing = false
                self.applied = filter
                self.message = result.notice
                map.presentRecent(result.root,filter:filter,scope:scope,url:base)
                self.update()
            }
        }
        queue.addOperation(work)
    }
}
