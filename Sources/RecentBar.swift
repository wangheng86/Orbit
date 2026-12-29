import AppKit
import CoreServices

// This strip belongs to the chart. The inspector never moves as it expands.
final class RecentBar:NSView {
    weak var map:MapView?
    override var isFlipped:Bool {true}
    let modes = NSSegmentedControl(labels:RecentMode.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    let periods = NSSegmentedControl(labels:["1 天","7 天","30 天"],trackingMode:.selectOne,target:nil,action:nil)
    let minimum = NSPopUpButton(frame:.zero,pullsDown:false)
    let groupCount = NSPopUpButton(frame:.zero,pullsDown:false)
    let verify = NSButton()
    let caption = NSTextField(labelWithString:"")
    private let progress = NSProgressIndicator()
    private let history = OperationQueue(), fast = OperationQueue()
    private var journal:RecentJournal?
    private weak var indexed:Node?
    private var stamp = Date()
    private var end:UInt64 = 0
    private var applied:RecentFilter?
    private var message:String?
    private let sizes:[Int64] = [0,1_000_000,10_000_000,100_000_000,1_000_000_000]
    private let counts = [100,1000,10000]
    private let days = [1,7,30]
    private var settings:[RecentMode:RecentFilter] = [:]
    private var selected:RecentMode {RecentMode(rawValue:Int32(modes.selectedSegment)) ?? .all}
    private final class Job {
        let filter:RecentFilter
        let work = BlockOperation()
        var partial:Node?
        var nextFilter:RecentFilter?
        var status:String?
        init(_ filter:RecentFilter) {self.filter = filter}
    }
    // A running directory replay can survive a visit to a metadata view.
    // Only the active job is allowed to replace the chart.
    private var active:Job?
    private var replay:Job?
    var loading:Bool {active != nil}
    var previewing:Bool {active?.partial != nil}
    var checking:Bool {active?.filter.verify == true}
    // The primary control and chart stay put, including while a query is
    // cancelled or replaced. Only the second row changes visibility.
    var space:CGFloat {isHidden ? 0 : 78}

    init(_ map:MapView) {
        self.map = map
        super.init(frame:.zero)
        isHidden = true
        history.maxConcurrentOperationCount = 1
        history.qualityOfService = .utility
        history.name = "Orbit.History"
        fast.maxConcurrentOperationCount = 1
        fast.qualityOfService = .userInitiated
        fast.name = "Orbit.ScanFilters"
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
        for i in days.indices {periods.setToolTip("扫描结束前 \(days[i]) 天",forSegment:i)}
        minimum.addItems(withTitles:["不限大小","≥ 1 MB","≥ 10 MB","≥ 100 MB","≥ 1 GB"])
        minimum.selectItem(at:1)
        minimum.setAccessibilityLabel("最小文件占用")
        groupCount.addItems(withTitles:["至少 100 个","至少 1,000 个","至少 10,000 个"])
        groupCount.selectItem(at:1)
        groupCount.setAccessibilityLabel("每组最少小文件数")
        for popup in [minimum,groupCount] {
            popup.controlSize = .small
            popup.target = self
            popup.action = #selector(change)
        }
        verify.bezelStyle = .accessoryBarAction
        verify.imagePosition = .imageOnly
        verify.controlSize = .small
        verify.target = self
        verify.action = #selector(checkHistory)
        caption.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        caption.alignment = .center
        caption.textColor = .secondaryLabelColor
        caption.lineBreakMode = .byTruncatingTail
        progress.isIndeterminate = true
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        for part:NSView in [minimum,groupCount,verify,caption,progress] {addSubview(part)}
    }
    required init?(coder:NSCoder) {fatalError()}
    override func layout() {
        super.layout()
        let span = min(472,max(1,bounds.width-16))
        let x = round((bounds.width-span)/2)
        modes.frame = NSRect(x:x,y:2,width:span,height:30)
        if selected == .small {
            let mid = round(bounds.midX)
            caption.frame = NSRect(x:mid-139,y:42,width:150,height:18)
            groupCount.frame = NSRect(x:mid+16,y:38,width:124,height:25)
            return
        }
        periods.frame = NSRect(x:x,y:38,width:160,height:25)
        verify.frame = NSRect(x:x+span-26,y:37,width:26,height:26)
        let right = x+span-(verify.isHidden ? 0 : 30)
        minimum.frame = NSRect(x:right-100,y:38,width:100,height:25)
        let start = x+169
        progress.frame = NSRect(x:start,y:42,width:16,height:16)
        let left = start+(active?.filter.needsLog == true ? 20 : 0)
        caption.frame = NSRect(x:left,y:42,width:max(1,right-105-left),height:18)
    }
    func reset() {
        stop()
        stamp = Date()
        end = FSEventsGetCurrentEventId()
        discardIndex()
        applied = nil
        message = nil
        settings.removeAll()
        modes.selectedSegment = 0
        update()
    }
    private func discardIndex() {
        if let old = journal {history.addOperation {withExtendedLifetime(old){}}}
        journal = nil
        indexed = nil
    }
    func sync() {
        guard let map else {return}
        isHidden = map.source == nil
        for control:NSControl in [modes,periods,minimum,groupCount] {control.isEnabled = !map.scanning}
        verify.isEnabled = !map.scanning && (checking || !loading)
        map.divider?.arrange()
    }
    private func update() {
        let timed = selected != .all && selected != .small
        periods.isHidden = !timed
        minimum.isHidden = !timed
        groupCount.isHidden = selected != .small
        caption.isHidden = selected == .all
        verify.isHidden = !selected.fileView
        let checked = !loading && applied?.verify == true
        let icon = checking ? "stop.circle" : checked ? (message == nil ? "checkmark.circle" : "exclamationmark.circle") : "clock.arrow.circlepath"
        let hint = checking ? "取消事件核对，保留扫描结果" : checked ? "返回仅按文件时间筛选" : "用系统事件补充核对，整卷可能需要几分钟"
        verify.image = NSImage(systemSymbolName:icon,accessibilityDescription:hint)
        verify.toolTip = hint
        verify.setAccessibilityLabel(hint)
        minimum.toolTip = selected == .busy ? "按扫描时的文件占用筛选。选择不限大小也计入已移除和无法核实大小的事件。" : "按扫描时的文件占用筛选"
        groupCount.toolTip = "优先归入更深的目录，未成组的文件向上汇总，每个文件只计算一次"
        caption.textColor = message != nil && !loading ? .systemOrange : .secondaryLabelColor
        if active?.filter.needsLog == true {progress.startAnimation(nil)} else {progress.stopAnimation(nil)}
        if selected == .small {
            caption.stringValue = "单个文件占用 < 1 MB"
            caption.toolTip = selected.hint
        } else if timed {
            let interval = days[periods.selectedSegment]
            let start = Calendar.current.date(byAdding:.day,value:-interval,to:stamp)!
            let fmt = DateFormatter()
            fmt.dateFormat = "M/d"
            let dates = fmt.string(from:start)+" – "+fmt.string(from:stamp)
            let status = active?.filter.needsLog == true ? (active?.status ?? "读取事件…") : nil
            caption.stringValue = status ?? (loading ? nil : message) ?? (checked ? "已补充事件" : dates)
            let window = ActivityDate.exact(start)+" – "+ActivityDate.exact(stamp)
            let extra = status != nil ? "按 Esc 取消" : checked || selected == .busy ? "事件时间按系统日志边界近似划分" : nil
            caption.toolTip = [status ?? message,window,selected.hint,extra].compactMap{$0}.joined(separator:"\n")
        }
        let background = replay != nil && replay !== active
        modes.setLabel(background ? "活跃目录…" : RecentMode.busy.title,forSegment:3)
        needsLayout = true
        sync()
        map?.needsDisplay = true
    }
    private func stop() {
        active?.work.cancel()
        replay?.work.cancel()
        active = nil
        replay = nil
    }
    private func select(_ filter:RecentFilter) {
        modes.selectedSegment = Int(filter.mode.rawValue)
        periods.selectedSegment = days.firstIndex(of:filter.days) ?? 1
        minimum.selectItem(at:sizes.firstIndex(of:filter.minimum) ?? 1)
        groupCount.selectItem(at:counts.firstIndex(of:filter.groupCount) ?? 1)
    }
    @discardableResult func cancel()->Bool {
        guard loading || replay != nil else {return false}
        let partial = previewing
        stop()
        if partial || (applied == nil && map?.recentScope != nil) {
            modes.selectedSegment = 0
            chooseMode()
        } else {
            select(applied ?? RecentFilter(mode:.all))
            update()
        }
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
        select(settings[selected] ?? RecentFilter(mode:selected))
        change()
    }
    @objc func checkHistory() {
        guard selected.fileView else {return}
        if checking {cancel();return}
        guard var filter = applied,filter.mode == selected,!loading else {return}
        filter.verify.toggle()
        run(filter)
    }
    @objc func change() {
        guard selected != .all else {return}
        let filter = RecentFilter(mode:selected,days:days[periods.selectedSegment],
            minimum:sizes[minimum.indexOfSelectedItem],groupCount:counts[groupCount.indexOfSelectedItem])
        settings[selected] = filter
        run(filter)
    }
    private func run(_ filter:RecentFilter) {
        guard let map,!map.scanning else {return}
        let scope = map.recentScope ?? map.realDirectory
        guard let base = map.recentURL ?? map.diskURL(scope) else {return}
        if indexed !== scope {
            stop()
            discardIndex()
            journal = RecentJournal(root:scope,url:base,asOf:stamp,end:end)
            indexed = scope
        }
        guard let journal else {modes.selectedSegment = 0;chooseMode();return}
        map.clearEffects()
        map.clearFocus()
        if previewing && replay?.filter != filter {
            applied = nil
            message = nil
        }
        if active !== replay {active?.work.cancel()}
        if let ongoing = replay,ongoing.filter == filter ||
            (filter.mode == .busy && ongoing.filter.mode == .busy && ongoing.filter.days >= filter.days) {
            // The running replay already collects every size band. Changing
            // the cutoff must never restart a long read.
            active = ongoing
            ongoing.nextFilter = ongoing.filter == filter ? nil : filter
            if ongoing.nextFilter == nil,let node = ongoing.partial {
                map.presentRecent(node,filter:filter,scope:scope,url:base)
            }
            update()
            return
        }
        if filter.needsLog || replay?.filter.verify == true {
            replay?.work.cancel()
            replay = nil
        }
        let job = Job(filter)
        active = job
        if filter.needsLog {replay = job}
        update()
        job.work.addExecutionBlock { [weak self,weak job] in
            guard let job,!job.work.isCancelled else {return}
            let result = journal.query(filter,task:job.work,preview:{ [weak self,weak job] part in
                DispatchQueue.main.async { [weak self,weak job] in
                    guard let self,let job,self.replay === job,let map = self.map,!map.scanning else {return}
                    if self.active === job {
                        guard job.nextFilter == nil else {return}
                        // Do not move rows underneath the pointer during navigation or selection.
                        if job.partial != nil && (map.current !== map.root || map.panel.tally.active ||
                            map.hover != nil || map.panel.rows.selectedRow >= 0 || map.panel.scroll.contentView.bounds.minY>0) {return}
                        map.presentRecent(part,filter:filter,scope:scope,url:base)
                    }
                    job.partial = part
                }
            }) { [weak self,weak job] count in
                DispatchQueue.main.async { [weak self,weak job] in
                    guard let self,let job,self.replay === job else {return}
                    let value = count >= 10000 ? String(format:"%.1f 万",Double(count)/10000) : count.formatted()
                    let text = "读取 "+value+" 条"
                    job.status = text
                    if self.active === job {
                        self.caption.stringValue = text
                        self.caption.toolTip = "已读取 "+count.formatted()+" 条系统事件，按 Esc 取消"
                    }
                }
            }
            guard let result,!job.work.isCancelled else {return}
            DispatchQueue.main.async { [weak self,weak job] in
                guard let self,let job,let map = self.map,!map.scanning else {return}
                if self.replay === job {self.replay = nil}
                guard self.active === job else {self.update();return}
                self.active = nil
                if let next = job.nextFilter {self.run(next);return}
                self.applied = filter
                self.message = result.notice
                map.presentRecent(result.root,filter:filter,scope:scope,url:base)
                self.update()
            }
        }
        (filter.needsLog ? history : fast).addOperation(job.work)
    }
}
