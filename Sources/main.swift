import AppKit

typealias R = NSRect
typealias P = NSPoint
typealias C = NSColor
func surface(_ light:Int,_ dark:Int)->C {
    C(name:nil) { appearance in
        let rgb = appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? dark : light
        return C(srgbRed:Double(rgb >> 16)/255,green:Double((rgb >> 8)&255)/255,
                 blue:Double(rgb&255)/255,alpha:1)
    }
}
let bg = surface(0xF1F3F5,0x191B1F)
let panelSurface = surface(0xFDFDFE,0x292B30)
let white = C.labelColor, muted = C.secondaryLabelColor
let accent = C.controlAccentColor

func box(_ r:R,_ c:C,_ radius:Double=0) {
    c.setFill()
    NSBezierPath(roundedRect:r,xRadius:radius,yRadius:radius).fill()
}
func label(_ text:String,_ r:R,_ size:Double=14,_ color:C=white,_ weight:NSFont.Weight = .regular,_ align:NSTextAlignment = .left) {
    let style = NSMutableParagraphStyle()
    style.alignment = align
    style.lineBreakMode = .byTruncatingMiddle
    let font = NSFont.systemFont(ofSize:size,weight:weight)
    let attributes:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:color,.paragraphStyle:style]
    let height = (text as NSString).size(withAttributes:attributes).height
    (text as NSString).draw(in:R(x:r.minX,y:round(r.midY-height/2),width:r.width,height:height+2),withAttributes:attributes)
}
func symbol(_ name:String,_ x:Double,_ y:Double,_ size:Double,_ color:C) {
    let cfg = NSImage.SymbolConfiguration(pointSize:size,weight:.medium).applying(.init(paletteColors:[color]))
    guard let img = NSImage(systemSymbolName:name,accessibilityDescription:nil)?.withSymbolConfiguration(cfg) else {return}
    img.draw(at:P(x:x-img.size.width/2,y:y-img.size.height/2),from:.zero,operation:.sourceOver,fraction:1)
}

final class MapView:NSView, NSToolbarDelegate, NSMenuDelegate {
    override var isFlipped:Bool { true }
    override var acceptsFirstResponder:Bool { true }
    lazy var workspace = Workspace(self)
    weak var agentMark:Node?
    var agentNote=""
    var agentBadge:NSButton {footer.agentBadge}
    @objc func sharingSettings(){workspace.settings.show(5)}
    @objc func returnFromDemo(){workspace.sharing.restorePresentation()}
    var history = NavigationHistory()
    var root = Node("Orbit",[]) {
        didSet {
            history = NavigationHistory()
            (window as? OrbitWindow)?.swipe.reset()
        }
    }
    lazy var current = root
    lazy var sectors = makeSectors(root)
    var hover:Node? {didSet {panel.retint()}}
    let panel = RankPanel()
    lazy var recent = RecentBar(self)
    private(set) var recentScope:Node?
    private(set) var recentURL:URL?
    private(set) var recentMode:RecentMode = .all
    let footer = Footer()
    let meter = CenterMeter(frame:.zero)
    let welcome = WelcomeView(frame:.zero)
    let inspector = InspectionCard(frame:.zero)
    var optionHeld = false {didSet {if optionHeld != oldValue {refreshLens()}}}
    var lensPinned = false {didSet {refreshLens()}}
    var returnNode:Node?
    var returnStrength = 0.0
    var flashTimer:Timer?
    var intro = 1.0
    var introTimer:Timer?
    var estimate:Double?
    var lastCount:Int64?
    var lastScope:Bool?
    func updateMeters() {
        meter.update(active:scanning && source == nil,fraction:estimate ?? 0)
        footer.meter.update(active:scanning && source != nil,fraction:estimate)
        footer.needsLayout = true
    }
    weak var divider:OrbitSplit?
    let pathBar = OrbitPathControl()
    private lazy var pathWidth = pathBar.widthAnchor.constraint(equalToConstant:80)
    private var volumeRoot = false
    private static func pathIcon(_ symbol:String)->NSImage? {
        guard let glyph = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)?
            .withSymbolConfiguration(.init(pointSize:14,weight:.regular)) else {return nil}
        let result = NSImage(size:NSSize(width:16,height:16),flipped:false) { rect in
            let ratio = min(rect.width/glyph.size.width,rect.height/glyph.size.height)
            let w = glyph.size.width*ratio, h = glyph.size.height*ratio
            glyph.draw(in:NSRect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h),
                       from:.zero,operation:.sourceOver,fraction:1)
            return true
        }
        result.isTemplate = true
        return result
    }
    private static let folderIcon = pathIcon("folder")
    private static let diskIcon = pathIcon("internaldrive")
    // Include virtual groups in back navigation without changing filesystem paths.
    private var trail = [Node]()
    var route:[Node] {trail.last === current ? trail : current.path}
    func updateBreadcrumbs() {
        let icon = current === root && volumeRoot && (recentURL ?? source) == source ? Self.diskIcon : Self.folderIcon
        pathBar.setPath(route.map(\.name),icon:grouped ? nil : icon)
        if let bar = window?.toolbar, bar.items.contains(where:{$0.itemIdentifier == pathID}) {
            if route.count > 1 {
                if !bar.items.contains(where:{$0 === back}) {bar.insertItem(withItemIdentifier:back.itemIdentifier,at:0)}
            } else if let index = bar.items.firstIndex(where:{$0 === back}) {
                bar.removeItem(at:index)
            }
        }
        resizePath()
    }
    @objc func resizePath() {
        // Reserve the leading controls, scan actions and a draggable gap.
        let available = (window?.frame.width ?? 900)-516
        let width = min(640,max(80,pathBar.preferredWidth),max(270,available))
        if width != pathWidth.constant {pathWidth.constant = width}
    }
    let back = NSToolbarItem(itemIdentifier:.init("Orbit.Back"))
    let reloadButton = NSToolbarItem(itemIdentifier:.init("Orbit.Reload"))
    let toggle = NSToolbarItem(itemIdentifier:.init("Orbit.Ranking"))
    let openButton = NSMenuToolbarItem(itemIdentifier:.init("Orbit.Open"))
    let pathID = NSToolbarItem.Identifier("Orbit.Path")
    lazy var start = NSButton(title:"选择文件夹…",target:self,action:#selector(choose))
    lazy var drive = NSButton(title:"扫描启动数据卷",target:self,action:#selector(scanVolume))
    lazy var learn = NSButton(title:"了解扫描范围与权限",target:self,action:#selector(permissions))
    var dark:Bool {effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua}
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        panel.retint()
    }
    func prepare() {
        panel.setup(self)
        footer.setup(self)
        addSubview(welcome)
        addSubview(meter)
        inspector.isHidden = true
        addSubview(inspector)
        footer.age.target = self
        footer.age.action = #selector(toggleLens)
        pathBar.map = self
        pathBar.frame.size = NSSize(width:pathWidth.constant,height:28)
        pathWidth.isActive = true
        for b in [start,drive,learn] {addSubview(b)}
        start.controlSize = .large
        drive.controlSize = .large
        start.bezelStyle = .rounded
        drive.bezelStyle = .rounded
        start.image = NSImage(systemSymbolName:"folder",accessibilityDescription:nil)
        drive.image = NSImage(systemSymbolName:"internaldrive",accessibilityDescription:nil)
        for b in [start,drive] {b.imagePosition = .imageLeading}
        learn.isBordered = false
        learn.font = .systemFont(ofSize:12)
        learn.contentTintColor = .secondaryLabelColor
        syncUI()
    }
    func syncUI() {
        recent.sync()
        welcome.isHidden = source != nil
        modes.isEnabled = !scanning
        panel.askButton.isEnabled = source != nil && !scanning
        back.isEnabled = current.parent != nil
        reloadButton.isEnabled = source != nil && !scanning
        openButton.label = scanning ? "取消扫描" : "选择文件夹"
        openButton.toolTip = openButton.label
        openButton.image = NSImage(systemSymbolName:scanning ? "stop.circle" : "folder",accessibilityDescription:openButton.label)
        updateMeters()
        updateAgeSummary()
        updateToggle()
        footer.status.stringValue = source == nil ? status : detail
        footer.status.toolTip = status + "\n" + detail
        if !elapsed.isEmpty && !scanning {footer.status.toolTip = status + "\n" + detail + "\n扫描耗时 " + elapsed}
        start.title = scanning ? "取消扫描" : "选择文件夹…"
        start.image = NSImage(systemSymbolName:scanning ? "stop.circle" : "folder",accessibilityDescription:nil)
        start.isHidden = source != nil
        drive.isHidden = source != nil || scanning
        learn.isHidden = source != nil || scanning
        needsLayout = true
        needsDisplay = true
    }
    func updateToggle() {
        toggle.label = divider?.shown == true ? "隐藏排行" : "显示排行"
        toggle.toolTip = toggle.label + " (⌘\\)"
        toggle.isEnabled = source != nil
    }
    @objc func toggleRanking() {
        guard source != nil,let divider else {return}
        divider.setShown(!divider.shown,animated:true)
    }
    @objc func scanVolume() {start(URL(fileURLWithPath:"/System/Volumes/Data"))}
    @objc func up() {go(route.dropLast().last)}

    var source:URL?
    var limited = !Preferences.store.bool(forKey:"scanProtectedLocations")
    var modeName:String {limited ? "受限扫描" : "完整扫描"}
    lazy var modes:NSSegmentedControl = {
        let control = NSSegmentedControl(labels:["受限","完整"],trackingMode:.selectOne,target:self,action:#selector(selectScanScope))
        control.segmentStyle = .automatic
        control.selectedSegment = limited ? 0 : 1
        control.setAccessibilityLabel("扫描范围")
        control.setToolTip("跳过部分敏感目录",forSegment:0)
        control.setToolTip("尝试访问所有可读目录，可能出现权限提示",forSegment:1)
        control.sizeToFit()
        return control
    }()
    private let modeID = NSToolbarItem.Identifier("Orbit.Scope")
    func toolbarDefaultItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier] {
        if source == nil {return [.flexibleSpace,modeID,.space,openButton.itemIdentifier]}
        let items = [pathID,.flexibleSpace,reloadButton.itemIdentifier,.space,openButton.itemIdentifier,.space,toggle.itemIdentifier]
        return route.count > 1 ? [back.itemIdentifier]+items : items
    }
    func toolbarAllowedItemIdentifiers(_ toolbar:NSToolbar)->[NSToolbarItem.Identifier] {
        [back.itemIdentifier,pathID,.flexibleSpace,modeID,reloadButton.itemIdentifier,openButton.itemIdentifier,.space,toggle.itemIdentifier]
    }
    private func showResultTools() {
        guard let bar = window?.toolbar, !bar.items.contains(where:{$0.itemIdentifier == pathID}) else {return}
        for index in bar.items.indices.reversed() where bar.items[index].itemIdentifier == modeID || bar.items[index].itemIdentifier == .space {
            bar.removeItem(at:index)
        }
        bar.insertItem(withItemIdentifier:pathID,at:0)
        if let index = bar.items.firstIndex(where:{$0.itemIdentifier == openButton.itemIdentifier}) {
            bar.insertItem(withItemIdentifier:reloadButton.itemIdentifier,at:index)
            bar.insertItem(withItemIdentifier:.space,at:index+1)
        }
        for id in [NSToolbarItem.Identifier.space,toggle.itemIdentifier] {
            bar.insertItem(withItemIdentifier:id,at:bar.items.count)
        }
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        func add(_ label:String,_ action:Selector)->NSMenuItem {
            let option = menu.addItem(withTitle:label,action:action,keyEquivalent:"")
            option.target = self
            return option
        }
        _ = add(scanning ? "取消扫描" : "选择文件夹…",#selector(choose))
        add("扫描启动数据卷",#selector(scanVolume)).isEnabled = !scanning
        menu.addItem(.separator())
        if source != nil {
            menu.addItem(.sectionHeader(title:"下次扫描范围"))
            for (i,label) in ["受限扫描","完整扫描"].enumerated() {
                let option = add(label,#selector(selectFromMenu(_:)))
                option.tag = i
                option.state = modes.selectedSegment == i ? .on:.off
                option.isEnabled = !scanning
                option.toolTip = modes.toolTip(forSegment:i)
            }
            menu.addItem(.separator())
        }
        _ = add("扫描设置与权限…",#selector(permissions))
    }
    @objc private func selectFromMenu(_ item:NSMenuItem) {
        guard !scanning else {return}
        modes.selectedSegment = item.tag
        selectScanScope()
    }
    func toolbar(_ toolbar:NSToolbar,itemForItemIdentifier id:NSToolbarItem.Identifier,willBeInsertedIntoToolbar flag:Bool)->NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier:id)
        item.autovalidates = false
        if id == back.itemIdentifier {
            back.isBordered = true
            back.visibilityPriority = .high
            back.label = "上一级"
            back.toolTip = back.label
            back.image = NSImage(systemSymbolName:"chevron.left",accessibilityDescription:back.label)
            back.target = self
            back.action = #selector(up)
            back.autovalidates = false
            back.isEnabled = current.parent != nil
            return back
        } else if id == pathID {
            item.label = "当前位置"
            item.view = pathBar
            item.isBordered = false
            item.visibilityPriority = .high
        } else if id == reloadButton.itemIdentifier {
            reloadButton.image = NSImage(systemSymbolName:"arrow.clockwise",accessibilityDescription:"重新扫描")
            reloadButton.label = "重新扫描"
            reloadButton.toolTip = reloadButton.label
            reloadButton.target = self
            reloadButton.action = #selector(refresh)
            reloadButton.autovalidates = false
            reloadButton.isEnabled = source != nil && !scanning
            return reloadButton
        } else if id == openButton.itemIdentifier {
            let menu = NSMenu()
            menu.delegate = self
            menuNeedsUpdate(menu)
            openButton.menu = menu
            openButton.target = self
            openButton.action = #selector(choose)
            openButton.autovalidates = false
            return openButton
        } else if id == toggle.itemIdentifier {
            toggle.image = NSImage(systemSymbolName:"sidebar.right",accessibilityDescription:"空间排行")
            toggle.autovalidates = false
            toggle.target = self
            toggle.action = #selector(toggleRanking)
            updateToggle()
            return toggle
        } else if id == modeID {
            item.label = "扫描范围"
            item.view = modes
        } else {return nil}
        return item
    }
    @objc func selectScanScope() {
        guard !scanning else {modes.selectedSegment = limited ? 0 : 1;return}
        limited = modes.selectedSegment == 0
        if !CommandLine.arguments.contains("--check") {
            Preferences.store.set(!limited,forKey:"scanProtectedLocations")
        }
        if source != nil {footer.status.stringValue = "已切换为" + modeName + "，重新扫描后更新结果"}
        needsDisplay = true
    }
    var elapsed = ""
    @objc func permissions() {workspace.settings.show(2)}
    @objc func openSettings() {
        let settings = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        if !NSWorkspace.shared.open(settings) {
            NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))
        }
    }
    var job:DispatchWorkItem? {didSet {syncUI()}}
    var token = UUID()
    var status = "只读扫描，不会修改任何文件"
    var detail = "按磁盘分配空间统计，包含隐藏文件"
    var scanning:Bool { job != nil }
    @objc func choose() {
        if scanning {cancelScan();return}
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "只读扫描"
        panel.message = "选择文件夹或磁盘。选择启动磁盘根目录时将扫描数据卷。"
        if panel.runModal() == .OK,let url = panel.url {start(url)}
    }
    @objc func refresh() {
        if let source,!scanning {start(source)}
    }
    func cancelScan() {
        guard let job else {return}
        workspace.sharing.refreshFailed()
        cancellation?.cancel()
        job.cancel()
        token = UUID()
        self.job = nil
        elapsed = ""
        status = "已取消扫描"
        detail = status
        syncUI()
    }
    func start(_ selected:URL,afterCleanup:Bool = false) {
        guard !scanning,!panel.cleaning,afterCleanup || !panel.reviewing else {return}
        panel.closePending()
        recent.cancel()
        welcome.finish()
        clearEffects()
        let url = selected.path == "/" ? URL(fileURLWithPath:"/System/Volumes/Data") : selected
        let restrictScan = afterCleanup ? (lastScope ?? limited) : limited
        let started = ProcessInfo.processInfo.systemUptime
        elapsed = ""
        let previousCount = source?.path == url.path && lastScope == restrictScan ? lastCount : nil
        estimate = source == nil ? 0 : ScanEstimate.fraction(0,previousCount)
        let id = UUID()
        token = id
        status = "正在扫描 · " + url.path
        detail = "正在读取文件信息…"
        clearFocus()
        let stop = Progress(totalUnitCount:1)
        let work = DispatchWorkItem { [weak self] in
            let total = previousCount ?? ScanEstimate.volumeEntries(url)
            let scanner = Scanner(cancelled:{stop.isCancelled},report:{ stats in
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.token == id else {return}
                    let byCount = ScanEstimate.fraction(stats.visited,total)
                    if self.source == nil {
                        let value = byCount ?? min(0.99,stats.branchProgress)
                        self.estimate = max(self.estimate ?? 0,value)
                        self.meter.toolTip = byCount == nil ? "按已完成目录分支估算" : "按已扫描项目数量估算"
                    } else {
                        self.estimate = byCount
                    }
                    self.detail = "\(stats.files) 个文件   ·   \(stats.folders) 个目录   ·   \(bytes(Int(stats.allocated)))"
                    self.updateMeters()
                    if self.source == nil {self.needsDisplay = true}
                    else {self.footer.status.stringValue = self.detail}
                }
            })
            let result = Result {try scanner.scan(url,limited:restrictScan)}
            let duration = ProcessInfo.processInfo.systemUptime-started
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == id else {return}
                self.elapsed = String(format:"%.2f 秒",duration)
                self.job = nil
                let firstScan = self.source == nil
                switch result {
                case .success(let snapshot):
                    self.clearEffects()
                    self.recent.reset()
                    if let saved = self.savedView {
                        self.directoryMode = saved.visit.directoryMode
                        self.groupMode = saved.visit.groupMode
                    }
                    self.savedView = nil
                    self.recentScope = nil
                    self.recentURL = nil
                    self.recentMode = .all
                    self.panel.tally = Tally()
                    self.lensPinned = false
                    self.lastCount = snapshot.stats.visited
                    self.lastScope = restrictScan
                    self.timer?.invalidate()
                    self.departing.removeAll()
                    self.origins.removeAll()
                    self.colors.reset(url.path)
                    self.progress = 1
                    self.clearFocus()
                    self.press = nil
                    let previous = self.root
                    self.volumeRoot = url.path == "/System/Volumes/Data" || (try? url.resourceValues(forKeys:[.isVolumeKey]).isVolume) == true
                    self.panel.closePending()
                    self.panel.pending = afterCleanup ? self.panel.pending.restored(in:snapshot.root) : PendingList()
                    self.panel.refreshPending()
                    self.workspace.didScan(snapshot)
                    if firstScan {self.directoryMode = Preferences.store.bool(forKey:"OrbitFileMode") ? 1 : 0}
                    self.root = snapshot.root
                    self.trail.removeAll()
                    self.parentLists.removeAll()
                    self.current = self.root
                    self.divider?.reveal(self.panel)
                    // reveal checks the previous source. New cells must resolve paths against this scan.
                    self.source = url
                    self.panel.usage = UsageLookup()
                    self.layoutRings()
                    DispatchQueue.global(qos:.utility).async {withExtendedLifetime(previous) {}}
                    self.window?.contentView?.layoutSubtreeIfNeeded()
                    self.showResultTools()
                    self.status = (restrictScan ? "受限范围 · " : "完整范围 · ") + url.path
                    self.detail = snapshot.stats.summary + (restrictScan ? "   ·   其中主动跳过 \(snapshot.stats.excluded)" : "")
                    if CommandLine.arguments.contains("--check") {
                        print("bulk",snapshot.stats.batches,"fallback",snapshot.stats.fallback)
                    }
                case .failure(let error):
                    self.workspace.sharing.refreshFailed()
                    self.status = "扫描失败 · " + error.localizedDescription
                    self.detail = error.localizedDescription
                }
                self.syncUI()
                if firstScan && self.source != nil {self.introduceScan()}
            }
        }
        cancellation = stop
        job = work
        DispatchQueue.global(qos:.userInitiated).async(execute:work)
    }
    var cancellation:Progress?
    var press:Node?
    let colors = BranchColors()
    func applyTheme(_ theme:ChartTheme) {
        guard colors.theme != theme else {return}
        colors.theme = theme
        if source != nil {
            timer?.invalidate()
            progress = 1
            origins.removeAll()
            departing.removeAll()
            colors.enter(current)
            rebuildChart()
            panel.refreshPending()
            needsDisplay = true
        } else {
            anchorInk = theme.branch(theme.hues[0])
            window?.contentView?.needsDisplay = true
        }
    }
    var frames = [RingFrame]()
    var destinations = [ObjectIdentifier:Ink]()
    var origins = [ObjectIdentifier:RingFrame]()
    var departing = [RingFrame]()
    var progress = 1.0, timer:Timer?
    var anchorInk = Ink(0.76,0.135,177)
    var anchorStart = Ink(0.76,0.135,177)
    var displayedAnchor:Ink {anchorStart.mixed(anchorInk,progress)}
    var track:NSTrackingArea?
    var w:Double { bounds.width }
    var h:Double { bounds.height }
    var center:P { P(x:w/2,y:h/2) }
    var radius:Double { max(1,min(w,h)/2-26) }
    var hole:Double { radius*0.307 }
    var levels:Int { max(1,(sectors.map(\.level).max() ?? 0)+1) }
    var step:Double { (radius-hole)/Double(levels) }
    lazy var rankingControl:NSSegmentedControl = {
        let control = NSSegmentedControl(labels:["当前层级","全部文件"],trackingMode:.selectOne,target:self,action:#selector(changeRanking))
        control.segmentStyle = .automatic
        control.segmentDistribution = .fillEqually
        control.setAccessibilityLabel("空间排行")
        control.setToolTip("直属文件和文件夹一起排序，文件夹按总占用计算",forSegment:0)
        control.setToolTip("展开所有子目录，仅按单个文件的磁盘占用排序",forSegment:1)
        control.selectedSegment = 0
        control.isHidden = true
        return control
    }()
    private var directoryMode = 0
    private var groupMode = 0
    var files:FileRanking?
    private var levelOffset:CGFloat = 0, fileOffset:CGFloat = 0
    // Keep parent rankings available on the current path. History only keeps
    // a ranking if the user actually scrolled down the file list.
    private struct ListPosition {
        let level,file:CGFloat
        let ranking:FileRanking?
        let originFile:Node?
    }
    private var parentLists:[ObjectIdentifier:ListPosition] = [:]
    private struct SavedView {
        let visit:Visit
        let history:NavigationHistory
        let lists:[ObjectIdentifier:ListPosition]
    }
    private var savedView:SavedView?

    private func prepareViewChange() {
        clearEffects()
        clearFocus()
        timer?.invalidate()
        progress = 1
        press = nil
        origins.removeAll()
        departing.removeAll()
        parentLists.removeAll()
        if panel.tally.active {panel.setSum(false)}
        window?.makeFirstResponder(self)
    }
    func presentRecent(_ result:Node,filter:RecentFilter,scope:Node,url:URL) {
        let refresh = recentMode == filter.mode && recentScope === scope
        let previous = recentScope == nil ? [] : Array(realDirectory.path.dropFirst())
        if savedView == nil {savedView = SavedView(visit:visit(),history:history,lists:parentLists)}
        prepareViewChange()
        recentMode = filter.mode
        recentScope = scope
        recentURL = url
        trail.removeAll()
        root = result
        current = result.correspondingFolder(previous) ?? result
        if !refresh {
            directoryMode = filter.mode == .added ? 0 : 1
            groupMode = 0
        }
        colors.reset(source?.path ?? url.path)
        layoutRings()
        needsDisplay = true
    }
    func endRecent() {
        guard let saved = savedView,let first = saved.visit.route.first,let last = saved.visit.route.last else {return}
        prepareViewChange()
        savedView = nil
        recentMode = .all
        recentScope = nil
        recentURL = nil
        root = first
        current = last
        trail = saved.visit.route
        history = saved.history
        directoryMode = saved.visit.directoryMode
        groupMode = saved.visit.groupMode
        parentLists = saved.lists
        parentLists[ObjectIdentifier(last)] = ListPosition(level:saved.visit.levelY,file:saved.visit.fileY,
            ranking:saved.visit.ranking,originFile:nil)
        colors.reset(source?.path ?? "")
        layoutRings()
        needsDisplay = true
    }
    var grouped:Bool {current.groupStart != nil}
    private var inGroupRoute:Bool {route.contains{$0.groupStart != nil}}
    var fileMode:Bool {rankingControl.selectedSegment == 1}
    let rowHeight:Double = 62
    var rowCount:Int {fileMode ? files?.rows.count ?? 0 : current.children.count}
    func rankedNode(_ index:Int)->Node? {
        guard index >= 0,index < rowCount else {return nil}
        return fileMode ? files?.rows[index] : current.children[index]
    }
    private var lastMapSize = NSSize.zero
    override func layout() {
        super.layout()
        if lastMapSize != bounds.size {
            lastMapSize = bounds.size
            inspector.dismiss()
        }
        if source != nil && layoutRadius != radius {
            rebuildChart()
            // A resize can reintroduce an outgoing sector during a transition.
            departing.removeAll {destinations[$0.id] != nil}
            hover = nil
            press = nil
            needsDisplay = true
        }
        let span = min(408,w-60)
        welcome.frame = R(x:round(w/2)-104,y:round(h/2)-209,width:208,height:208)
        if intro < 1 {
            meter.frame = R(x:center.x-hole*0.84,y:center.y+21,width:hole*1.68,height:28)
        } else {meter.frame = R(x:(w-span)/2,y:h/2+88,width:span,height:28)}
        start.frame = R(x:scanning ? w/2-82 : w/2-174,y:h/2+(scanning ? 130 : 99),width:164,height:42)
        drive.frame = R(x:w/2+4,y:h/2+99,width:170,height:42)
        learn.frame = R(x:w/2-115,y:h/2+152,width:230,height:25)
    }
    @objc func changeRanking() {
        clearEffects()
        if inGroupRoute {groupMode = rankingControl.selectedSegment}
        else {directoryMode = rankingControl.selectedSegment}
        let y = panel.scroll.contentView.bounds.minY
        if fileMode {levelOffset = y} else {fileOffset = y}
        clearFocus()
        panel.show(fileMode ? fileOffset : levelOffset)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let track { removeTrackingArea(track) }
        track = NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self)
        addTrackingArea(track!)
    }
    func layoutRings() {
        let position = parentLists.removeValue(forKey:ObjectIdentifier(current))
        levelOffset = position?.level ?? 0
        fileOffset = position?.file ?? 0
        files = position?.ranking ?? FileRanking(current)
        rankingControl.selectedSegment = inGroupRoute ? groupMode : directoryMode
        rankingControl.setLabel(current.directoryReport ? "全部目录":"全部文件",forSegment:1)
        rankingControl.setToolTip(current.smallGroups ? "按子树合计已成组小文件的占用" : current.directoryReport ? "各目录含子目录的"+current.countName:"直属文件和文件夹一起排序，文件夹按总占用计算",forSegment:0)
        rankingControl.setToolTip(current.smallGroups ? "按各组小文件占用排序，不重复计算" : current.directoryReport ? "按各目录本级"+current.countName+"排序，不重复计入祖先":"展开所有子目录，仅按单个文件的磁盘占用排序",forSegment:1)
        rankingControl.isHidden = false
        colors.enter(current)
        rebuildChart()
        back.isEnabled = current.parent != nil
        updateBreadcrumbs()
        panel.show(fileMode ? fileOffset : levelOffset)
        divider?.chat?.follow(current)
    }
    private var layoutRadius = 0.0
    private func rebuildChart() {
        window?.contentView?.needsDisplay = true
        layoutRadius = radius
        sectors = makeSectors(current,radius:radius)
        let span = 1/Double(levels)
        frames = sectors.map { s in
            RingFrame(node:s.node,a:s.start,b:s.end,inner:Double(s.level)*span,
                      outer:Double(s.level+1)*span,opacity:s.node.groupStart == nil ? 1 : 0.8,
                      ink:colors.ink(s.node))
        }
        destinations = Dictionary(uniqueKeysWithValues:frames.map{($0.id,$0.ink)})
        anchorInk = colors.ink(current)
    }
    func color(_ n:Node) -> C {
        if lens {return resolved(ageInk(n))}
        let key = ObjectIdentifier(n)
        let ink = destinations[key] ?? colors.ink(n)
        return resolved(origins[key]?.ink.mixed(ink,progress) ?? ink)
    }
    func resolved(_ ink:Ink)->C {
        var result = ink
        result.l = dark ? min(0.88,ink.l+0.02) : min(0.79,ink.l-0.07)
        if !dark {result.a *= 1.04;result.b *= 1.04}
        return result.color
    }
    func displayedRings()->[RingFrame] {
        let sum = panel.reviewing ? panel.review.chartSelection : panel.tally
        let focus = sum.active ? nil : (hover ?? agentMark)
        if progress == 1 && focus == nil && !sum.hasItems && returnNode == nil {return frames}
        var result = [RingFrame]()
        for var old in departing {
            old.opacity *= 1-progress
            if old.opacity > 0.002 {result.append(old)}
        }
        for var ring in frames {
            if progress < 1 {
                if let from = origins[ring.id] {
                    ring = from.blended(to:ring,by:progress)
                } else {ring.opacity *= progress}
            } else if sum.hasItems {
                if !sum.related(ring.node) {ring.opacity *= 0.22}
            } else if let focus {
                if focus === ring.node {
                    ring.ink.l += dark ? 0.085 : -0.065
                } else if !focus.contains(ring.node) && !ring.node.contains(focus) {
                    ring.ink = ring.ink.mixed(Ink(dark ? 0.21 : 0.96,0.006,260),0.53)
                }
            } else if let target = returnNode,returnStrength>0 {
                if ring.node === target || (ring.node.groupStart != nil && ring.node.contains(target)) {
                    ring.ink.l += (dark ? 0.11 : -0.12)*returnStrength
                } else {ring.opacity *= 1-0.30*returnStrength}
            }
            result.append(ring)
        }
        return result
    }
    func sectorAt(_ p:P) -> Node? {
        let dx = p.x-center.x, dy = p.y-center.y
        let r = hypot(dx,dy)
        guard r >= hole && r < radius else {return nil}
        let a = atan2(dx,-dy)/(2 * .pi)
        let angle = a < 0 ? a+1 : a
        if progress < 1 {
            let u = (r-hole)/(radius-hole)
            return displayedRings().last {
                $0.opacity > 0.2 && destinations[$0.id] != nil &&
                $0.a <= angle && angle < $0.b && $0.inner <= u && u < $0.outer
            }?.node
        }
        return sectors.first{$0.hit(angle,Int((r-hole)/step))}?.node
    }
    func wedge(_ a:Double,_ b:Double,_ inner:Double,_ outer:Double,_ c:C,_ stroke:Double) {
        guard outer > inner+0.1, b-a > 0.000001 else {return}
        let p = NSBezierPath()
        p.appendArc(withCenter:center,radius:outer,startAngle:a*360-90,endAngle:b*360-90)
        p.appendArc(withCenter:center,radius:inner,startAngle:b*360-90,endAngle:a*360-90,clockwise:true)
        p.close()
        c.setFill()
        p.fill()
        guard stroke > 0.01 else {return}
        bg.withAlphaComponent(min(1,c.alphaComponent*2)).setStroke()
        p.lineWidth = stroke
        p.stroke()
    }
    func chart() {
        let sum = panel.reviewing ? panel.review.chartSelection : panel.tally
        let focus = sum.active ? nil : (hover ?? agentMark)
        if recentMode != .all && current.size == 0 {
            let empty = recentMode == .small ? "没有小文件集中的目录" : current.countsEvents ? "没有匹配的目录事件" : current.countsFiles ? "没有匹配的变动文件" : "没有匹配的文件"
            label(empty,R(x:0,y:center.y-27,width:w,height:28),17,white,.semibold,.center)
            label(recentMode == .small ? "试试降低每组的数量门槛" : "试试不限大小或更长的时间范围",R(x:0,y:center.y+6,width:w,height:23),13,muted,.regular,.center)
            return
        }
        let widthAvailable = radius-hole
        for ring in displayedRings() {
            let inner = hole+ring.inner*widthAvailable
            let t = min(1,max(0,(intro-0.18-0.42*ring.inner)/0.40))
            let reveal = 1-pow(1-t,3)
            let outer = inner+(ring.outer-ring.inner)*widthAvailable*reveal
            var opacity = ring.opacity*reveal
            if let mark=agentMark,!ring.node.contains(mark),!mark.contains(ring.node){opacity *= 0.36}
            if lens,let focus,!focus.contains(ring.node),!ring.node.contains(focus) {opacity *= 0.42}
            wedge(ring.a,ring.b,inner,outer,resolved(lens ? ageInk(ring.node) : ring.ink).withAlphaComponent(opacity),
                  min(2.4,(ring.b-ring.a)*inner*2)*opacity)
        }
        let n = focus ?? current
        let x = center.x-hole+5, y = center.y, width = hole*2-10
        let size = sum.hasItems ? sum.amount : n.size
        let age = sum.hasItems ? sum.age : n.age
        let title:String
        if sum.hasItems {title = (panel.reviewing ? "待清理 · " : "已选 ")+"\(sum.rows.count) 项"}
        else {title = n.summaryRow && fileMode ? n.parent?.name ?? n.name : n.name}
        let amount = lens ? (age.unknown == size ? "—" : bytes(age.old)) : sum.hasItems ? current.formatted(size) : n.amount
        let lineWidth = min(width,2*sqrt(max(1,hole*hole-41*41))-6)
        let side = center.x-lineWidth/2
        label(title,R(x:side,y:y-45,width:lineWidth,height:24),hole<75 ? 12 : 14,focus == nil ? muted : white,.medium,.center)
        label(amount,R(x:x,y:y-18,width:width,height:36),min(28,hole*0.265),white,.semibold,.center)
        if intro < 0.36 {return}
        let info:String
        if lens {
            info = size == 0 || size == age.unknown ? "时间未知" :
                String(format:"超 1 年 · %.1f%%",Double(age.old)*100/Double(size))
        } else if sum.hasItems || focus != nil {
            info = String(format:"%.1f%%",Double(size)*100/Double(max(1,panel.reviewing ? root.size : current.size)))
        } else if current !== root {info = "↑  返回上级"}
        else if current.countsFiles {info = "变动文件"}
        else if current.smallGroups {
            info = current.smallCount.formatted()+(hole<85 ? " 个" : " 个小文件")
        }
        else {info = current.countsEvents ? "目录事件" : recentMode == .all ? "已统计占用" : "当前占用"}
        label(info,R(x:side,y:y+21,width:lineWidth,height:24),hole<75 ? 11 : 13,focus == nil ? (current === root ? muted : oklch(dark ? 0.78 : 0.45,0.12,displayedAnchor.hue)) : accent,.medium,.center)
    }
    override func draw(_ dirtyRect:R) {
        if source == nil {
            let pt = P(x:w/2,y:h/2-95)
            label(scanning ? "正在分析空间占用" : "查看磁盘空间分布",R(x:0,y:pt.y+96,width:w,height:42),26,white,.semibold,.center)
            let hint = limited ? "受限扫描会跳过部分敏感目录，统计结果可能偏小。" : "完整扫描可能触发系统提示，请先设置完全磁盘访问权限。"
            label(scanning ? detail : hint,R(x:0,y:pt.y+144,width:w,height:28),15,muted,.regular,.center)
            return
        }
        chart()
    }
    func clearFocus() {inspector.dismiss(); hover = nil; needsDisplay = true}
    func visit()->Visit {
        let y = panel.scroll.contentView.bounds.minY
        let fileY = fileMode ? y : fileOffset
        return Visit(route:route,directoryMode:directoryMode,groupMode:groupMode,
                     levelY:fileMode ? levelOffset : y,fileY:fileY,ranking:fileY>0 ? files:nil)
    }
    func go(_ n:Node?,originFile:Node? = nil,restoring:Visit? = nil) {
        guard let n,n.folder || n.groupStart != nil else {return}
        if recent.loading && !recent.checking {recent.cancel()}
        if n.groupStart != nil, divider?.shown == false {divider?.setShown(true,animated:false)}
        guard n !== current else {return}
        clearEffects()
        if panel.tally.active {panel.setSum(false)}
        let previous = route
        let outgoing = visit()
        if restoring == nil {history.record(outgoing)}
        var returning:Node?
        if let i = previous.firstIndex(where:{$0 === n}) {
            returning = parentLists[ObjectIdentifier(n)]?.originFile ?? previous[i+1]
            trail = Array(previous[...i])
        } else if current.contains(n) {
            let owner = grouped ? current.parent : current
            trail = previous + n.path.dropFirst(owner?.path.count ?? 0)
        } else {trail = n.path}
        if let restoring {
            trail = restoring.route
            directoryMode = restoring.directoryMode
            groupMode = restoring.groupMode
            parentLists[ObjectIdentifier(n)] = ListPosition(level:restoring.levelY,file:restoring.fileY,
                ranking:restoring.ranking,originFile:nil)
        }
        // layoutRings consumes the destination's saved offsets after the move.
        let pathIDs = Set(trail.map(ObjectIdentifier.init))
        parentLists = parentLists.filter{pathIDs.contains($0.key)}
        if pathIDs.contains(ObjectIdentifier(current)) {
            parentLists[ObjectIdentifier(current)] = ListPosition(level:outgoing.levelY,
                file:outgoing.fileY,ranking:files,originFile:originFile)
        }
        let startFrame = displayedRings()
        anchorStart = startFrame.first{$0.node === n}?.ink ?? displayedAnchor
        clearFocus()
        timer?.invalidate()
        current = n
        layoutRings()
        origins = Dictionary(uniqueKeysWithValues:startFrame.map{($0.id,$0)})
        // Newly revealed members fan out from their share of the clicked wedge.
        if n.groupStart != nil,let from = origins[ObjectIdentifier(n)] {
            for ring in frames where origins[ring.id] == nil {
                origins[ring.id] = RingFrame(node:ring.node,
                    a:from.a + ring.a*(from.b-from.a),b:from.a + ring.b*(from.b-from.a),
                    inner:from.inner,outer:from.outer,opacity:0,ink:from.ink)
            }
        }
        departing = startFrame.filter {destinations[$0.id] == nil}
        let start = CACurrentMediaTime()
        progress = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
        if let returning {flashReturn(returning)}
        if progress == 1 {departing.removeAll(); origins.removeAll(); return}
        timer = Timer.scheduledTimer(timeInterval:1/120,target:self,selector:#selector(tick(_:)),userInfo:start,repeats:true)
    }
    @objc func tick(_ clock:Timer) {
        let f = min(1,(CACurrentMediaTime()-(clock.userInfo as! Double))/0.36)
        progress = f*f*(3-2*f)
        window?.contentView?.needsDisplay = true
        panel.retint()
        needsDisplay = true
        if f >= 1 {clock.invalidate(); departing.removeAll(); origins.removeAll()}
    }
    func point(_ e:NSEvent)->P {convert(e.locationInWindow,from:nil)}
    override func mouseMoved(with e:NSEvent) {
        guard source != nil,progress == 1,intro == 1 else {return}
        let p = point(e)
        let node = sectorAt(p)
        if node !== hover {hover = node;needsDisplay = true}
        if let node {inspector.request(node,at:p,in:self)}
        else {inspector.dismiss()}
    }
    override func mouseExited(with e:NSEvent) {clearFocus()}
    override func mouseDown(with e:NSEvent) {
        finishIntro()
        inspector.dismiss()
        window?.makeFirstResponder(self)
        press = sectorAt(point(e))
    }
    override func mouseDragged(with e:NSEvent) {
        guard let n = press,n.groupStart == nil,!panel.reviewing else {return}
        press = nil
        dragPending(panel.targets(n),e)
    }
    override func mouseUp(with e:NSEvent) {
        let p = point(e)
        defer {press = nil; needsDisplay = true}
        if hypot(p.x-center.x,p.y-center.y)<hole {
            up()
            divider?.chat?.follow(current)
        }
        else if let n = press {
            if n.groupStart != nil || n.folder {go(n)}
            else {hover = n; divider?.chat?.follow(n)}
        } else {clearFocus()}
    }
    override func keyDown(with e:NSEvent) {
        switch e.keyCode {
        case 53: if scanning {cancelScan()} else {clearFocus()}
        case 125,126:
            if let divider,source != nil {
                if !divider.shown {divider.setShown(true,animated:false)}
                window?.makeFirstResponder(panel.rows)
                panel.rows.keyDown(with:e)
            }
        case 123:up()
        case 36,124:go(hover)
        default:super.keyDown(with:e)
        }
    }
}

final class Delegate:NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification:Notification) {
        // Dock may keep a placeholder for an app replaced at the same path.
        // Supply the signed bundle's multi-resolution image directly at launch.
        guard let name = Bundle.main.object(forInfoDictionaryKey:"CFBundleIconFile") as? String,
              let url = Bundle.main.url(forResource:name,withExtension:nil),
              let icon = NSImage(contentsOf:url),icon.isValid else {return}
        NSApp.applicationIconImage = icon
    }
    func applicationWillTerminate(_ notification:Notification) {view.workspace.disconnect()}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        view.panel.cleaning ? .terminateCancel : .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool {true}
}
let delegate = Delegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.regular)

let menu = NSMenu()
let item = menu.addItem(withTitle:"Orbit",action:nil,keyEquivalent:"")
item.submenu = NSMenu()
item.submenu?.addItem(withTitle:"关于 Orbit",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
item.submenu?.addItem(withTitle:"退出 Orbit",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
let styles = AppearanceMenu(title:"外观")
styles.configure()
let styleMenu = menu.addItem(withTitle:"外观",action:nil,keyEquivalent:"")
styleMenu.submenu = styles
app.mainMenu = menu
let frame = R(x:0,y:0,width:1080,height:802)
let window = OrbitWindow(contentRect:frame,styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
window.title = "Orbit"
window.titleVisibility = .hidden
window.titlebarAppearsTransparent = true
window.titlebarSeparatorStyle = .none
window.backgroundColor = bg
let view = MapView(frame:frame)
window.map = view
view.prepare()
let themes = ThemeMenu(title:"图表配色")
themes.configure(view)
styles.addItem(.separator())
styles.addItem(withTitle:themes.title,action:nil,keyEquivalent:"").submenu = themes
styles.addItem(.separator())
let actionsItem = NSMenuItem(title:"操作",action:nil,keyEquivalent:"")
menu.insertItem(actionsItem,at:1)
actionsItem.submenu = view.panel.actions()
let shell = NSViewController()
final class CanvasBackground:NSView {
    weak var map:MapView?
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    @objc func refreshTint() {needsDisplay = true}
    override func draw(_ dirtyRect:NSRect) {
        box(dirtyRect,bg)
        guard let map,!NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {return}
        let center = convert(map.center,from:map)
        let tint = oklch(0.71,0.16,map.displayedAnchor.hue)
        let glow = NSGradient(starting:tint.withAlphaComponent(map.dark ? 0.055 : 0.035),ending:tint.withAlphaComponent(0))
        glow?.draw(fromCenter:center,radius:0,toCenter:center,radius:max(map.radius*1.35,bounds.height*0.65),options:[])
    }
}
let canvas = CanvasBackground(frame:frame)
canvas.map = view
shell.view = canvas
NSWorkspace.shared.notificationCenter.addObserver(canvas,selector:#selector(CanvasBackground.refreshTint),
    name:NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,object:nil)
let body = OrbitSplit(frame:frame)
body.prepare(view)
view.divider = body
let footer = view.footer
for part in [body,footer] {
    shell.view.addSubview(part)
    part.translatesAutoresizingMaskIntoConstraints = false
    part.leadingAnchor.constraint(equalTo:shell.view.leadingAnchor).isActive = true
    part.trailingAnchor.constraint(equalTo:shell.view.trailingAnchor).isActive = true
}
NSLayoutConstraint.activate([
    body.topAnchor.constraint(equalTo:shell.view.safeAreaLayoutGuide.topAnchor),
    body.bottomAnchor.constraint(equalTo:footer.topAnchor),
    footer.bottomAnchor.constraint(equalTo:shell.view.bottomAnchor),
    footer.heightAnchor.constraint(equalToConstant:40)
])
window.contentViewController = shell
let toolbar = NSToolbar(identifier:"Orbit.Main")
toolbar.delegate = view
toolbar.displayMode = .iconOnly
toolbar.allowsUserCustomization = false
window.toolbarStyle = .unified
window.toolbar = toolbar
// Only the background extends behind the toolbar. Preserve the usable canvas size.
let chromeHeight = canvas.bounds.height-window.contentLayoutRect.height
window.contentMinSize = NSSize(width:900,height:670+chromeHeight)
window.setContentSize(NSSize(width:frame.width,height:frame.height+chromeHeight))
NotificationCenter.default.addObserver(view,selector:#selector(MapView.resizePath),name:NSWindow.didResizeNotification,object:window)
window.makeFirstResponder(view)
window.acceptsMouseMovedEvents = true
window.center()
let openItem = NSMenuItem(title:"选择文件夹…",action:#selector(MapView.choose),keyEquivalent:"o")
openItem.target = view
item.submenu?.insertItem(openItem,at:0)
let reload = NSMenuItem(title:"重新扫描",action:#selector(MapView.refresh),keyEquivalent:"r")
reload.target = view
item.submenu?.insertItem(reload,at:1)
let permissionItem = NSMenuItem(title:"设置…",action:#selector(MapView.orbitSettings),keyEquivalent:",")
permissionItem.target = view
item.submenu?.insertItem(permissionItem,at:2)
let restoreMenu = actionsItem.submenu!.addItem(withTitle:"返回 AI 展示前的位置",action:#selector(MapView.returnFromDemo),keyEquivalent:"")
restoreMenu.target=view
let askMenu = item.submenu!.addItem(withTitle:"询问 AI…",action:#selector(MapView.askOrbit),keyEquivalent:"i")
askMenu.keyEquivalentModifierMask = [.command,.shift]
askMenu.target = view
let editMenu = NSMenu(title:"编辑")
for (title,action,key) in [("剪切","cut:","x"),("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
    editMenu.addItem(withTitle:title,action:NSSelectorFromString(action),keyEquivalent:key)
}
menu.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu=editMenu
let toggleMenu = styles.addItem(withTitle:"显示或隐藏排行",action:#selector(MapView.toggleRanking),keyEquivalent:"\\")
toggleMenu.target = view
#if ORBIT_TEST
if CommandLine.arguments.contains("--alpha-check") {
    window.makeKeyAndOrderFront(nil)
    DispatchQueue.main.async {Task { @MainActor in await AlphaCheck.run(view) }}
    app.run()
    exit(1)
}
#endif
if CommandLine.arguments.contains("--check") {
    // A failed UI regression is a test result, not an application crash.
    func expect(_ condition:@autoclosure ()->Bool,line:Int = #line) {
        guard condition() else {
            print("界面检查未通过 main.swift 第 \(line) 行")
            exit(1)
        }
    }
    let url = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
    func verifyHome() {
        canvas.layoutSubtreeIfNeeded()
        expect(!view.welcome.isHidden && view.welcome.hitTest(view.welcome.frame.origin) == nil)
        expect(view.welcome.frame.maxY < view.start.frame.minY)
        expect(window.styleMask.contains(.fullSizeContentView))
        expect(window.titlebarAppearsTransparent && window.titlebarSeparatorStyle == .none)
        expect(canvas.bounds.height > body.frame.maxY)
        expect(abs(body.frame.maxY-window.contentLayoutRect.maxY) < 1)
        expect(!toolbar.items.contains{$0 === view.back || $0.view === view.pathBar || $0 === view.reloadButton || $0 === view.toggle})
    }
    verifyHome()
    let leaf = Node("当前目录",[])
    view.root = Node("启动磁盘 · 数据卷",[Node("Users",[Node("demo",[leaf])])])
    view.current = leaf
    view.updateBreadcrumbs()
    expect(view.pathBar.titles == ["启动磁盘 · 数据卷","Users","demo","当前目录"])
    expect(view.pathBar.icon?.size == NSSize(width:16,height:16))
    view.current = view.root
    view.updateBreadcrumbs()
    let original = view.modes.selectedSegment
    expect(toolbar.items.contains{$0.view === view.modes})
    view.modes.selectedSegment = 1-original
    view.selectScanScope()
    expect(view.limited == (original == 1))
    view.modes.selectedSegment = original
    view.selectScanScope()
    expect(ScanEstimate.fraction(50,100) == 0.5 && ScanEstimate.fraction(125,100) == 0.99)
    expect(ScanEstimate.fraction(0,nil) == nil)
    view.welcome.play(reduceMotion:true)
    expect(view.welcome.progress == 1)
    view.welcome.play(reduceMotion:false)
    expect(view.welcome.progress == 0)
    view.start(url)
    expect(view.welcome.progress == 1)
    expect(!view.modes.isEnabled && !view.meter.isHidden && view.footer.meter.isHidden)
    expect(view.meter.percent == 0)
    view.cancelScan()
    expect(view.modes.isEnabled)
    expect(!view.scanning && view.source == nil && view.meter.isHidden)
    verifyHome()
    expect(view.welcome.progress == 1)
    view.start(url)
    while view.scanning {RunLoop.current.run(until:Date().addingTimeInterval(0.03))}
    expect(view.welcome.isHidden)
    print("启动插图、减少动态效果、立即扫描、取消及扫描结果接管通过")
    expect(view.source == url && view.root.size > 0)
    expect(body.shown && !view.panel.isHidden)
    expect(view.estimate == 0.99)
    if view.intro < 1 {
        expect(view.meter.percent == 100)
        RunLoop.current.run(until:Date().addingTimeInterval(0.47))
    }
    expect(view.intro == 1 && view.panel.alphaValue == 1)
    print("首次扫描、100% 确定进度和逐层展开通过")
    expect(toolbar.items.map(\.itemIdentifier) == view.toolbarDefaultItemIdentifiers(toolbar))
    expect(toolbar.items.first?.view === view.pathBar && toolbar.items.first?.isBordered == false)
    expect(!toolbar.items.contains{$0 === view.back})
    expect(view.pathBar.titles.last == view.root.name)
    expect(view.meter.isHidden && view.footer.meter.isHidden)
    let originalTree = view.root
    view.refresh()
    expect(!view.footer.meter.isHidden && !view.footer.meter.bar.isIndeterminate)
    view.cancelScan()
    expect(view.footer.meter.isHidden && view.root === originalTree)
    view.refresh()
    while view.scanning {RunLoop.current.run(until:Date().addingTimeInterval(0.03))}
    expect(view.footer.meter.isHidden && view.root !== originalTree)
    print("首页、取消、重新扫描、进度估算与结果页导航通过")
    func render() -> NSBitmapImageRep {
        let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:bitmap)
        return bitmap
    }
    shell.view.layoutSubtreeIfNeeded()
    let beforeWidth = view.panel.frame.width
    let dragWidth = min(540,beforeWidth+80)
    let grip = body.grip
    func dragEvent(_ kind:NSEvent.EventType,_ x:Double)->NSEvent {
        NSEvent.mouseEvent(with:kind,location:P(x:x,y:320),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    grip.mouseDown(with:dragEvent(.leftMouseDown,680))
    grip.mouseDragged(with:dragEvent(.leftMouseDragged,720))
    expect(grip.cancelDrag() && abs(view.panel.frame.width-beforeWidth)<1)
    grip.mouseUp(with:dragEvent(.leftMouseUp,720))
    expect(abs(view.panel.frame.width-beforeWidth)<1)
    grip.mouseDown(with:dragEvent(.leftMouseDown,680))
    grip.mouseDragged(with:dragEvent(.leftMouseDragged,600))
    grip.mouseUp(with:dragEvent(.leftMouseUp,600))
    expect(abs(view.panel.frame.width-dragWidth)<1)
    print("拖动宽度",beforeWidth,view.panel.frame.width)
    body.setShown(false,animated:false)
    expect(view.panel.isHidden && view.frame.width == body.bounds.width)
    body.setShown(true,animated:false)
    body.resizePanel(beforeWidth)
    expect(!view.panel.isHidden && view.panel.rows.numberOfRows == view.rowCount)
    expect(bytes(0) == "0 KB")
    func checkActivity(_ cell:RankCell) {
        guard let node = cell.node else {exit(1)}
        expect(cell.time.frame.minX >= cell.subtitle.frame.maxX)
        expect(cell.time.frame.maxY < cell.meter.frame.minY)
        expect(abs(cell.time.frame.maxX-cell.amount.frame.maxX)<0.5)
        expect(!cell.subtitle.stringValue.isEmpty)
        expect(view.panel.summary.frame.maxX < view.panel.timeMenu.frame.minX)
        guard node.note == nil else {return}
        let panel = view.panel
        let previous = panel.scroll.contentView.bounds.minY
        for metric in [ActivityMetric.used,.accessed,.content,.modified] {
            panel.timeMenu.selectItem(withTitle:metric.rawValue)
            panel.changeMetric()
            expect(panel.metric == metric && cell.node === node && panel.scroll.contentView.bounds.minY == previous)
            switch metric {
            case .modified:expect(cell.time.stringValue == ActivityDate.age(node.modified))
            case .accessed:expect(cell.time.stringValue == ActivityDate.age(node.accessed))
            case .used:expect(!cell.time.stringValue.isEmpty)
            case .content:expect(cell.time.stringValue.hasPrefix(ActivityDate.age(node.latestFile)))
            }
        }
        expect(cell.inspectionLines.contains{$0.hasPrefix("最近使用")})
        let widest = ("11个月前*" as NSString).size(withAttributes:[.font:cell.time.font!]).width
        expect(cell.time.frame.width >= widest+4)
    }
    for width:CGFloat in [310,387,540,beforeWidth] {
        body.resizePanel(width)
        shell.view.layoutSubtreeIfNeeded()
        let panel = view.panel
        expect(panel.rows.effectiveStyle == .inset)
        guard let cell = panel.rows.view(atColumn:0,row:0,makeIfNecessary:true) as? RankCell else {exit(1)}
        cell.layoutSubtreeIfNeeded()
        checkActivity(cell)
        expect(cell.leadingItem.minX >= 5)
        expect(cell.leadingItem.maxX < cell.name.frame.minX)
        let name = cell.convert(cell.name.frame,to:panel)
        let amount = cell.convert(cell.amount.frame,to:panel)
        let meter = cell.convert(cell.meter.frame,to:panel)
        expect(abs(name.minX-panel.heading.frame.minX)<0.5)
        expect(abs(amount.maxX-panel.total.frame.maxX)<0.5)
        expect(abs(meter.minX-name.minX-2)<0.5 && abs(meter.maxX-amount.maxX+2)<0.5)
        expect(abs(cell.convert(cell.arrow.frame,to:panel).midX-panel.folderButton.frame.midX)<0.5)
    }
    print("面板宽度 310、387、540 点的标题、容量、占用条和操作列对齐通过")
    let ranking = view.panel
    let scratch = NSPasteboard.withUniqueName()
    ranking.copy("Orbit",name:true,to:scratch)
    expect(scratch.string(forType:.string)=="Orbit" && footer.message.stringValue == "已复制名称")
    ranking.copy(url.path,name:false,to:scratch)
    expect(scratch.string(forType:.string)==url.path && footer.message.stringValue == "已复制路径")
    scratch.releaseGlobally()
    ranking.rows.inspect(0)
    expect(!view.inspector.visible)
    RunLoop.current.run(until:Date().addingTimeInterval(0.39))
    expect(view.inspector.visible && view.bounds.contains(view.inspector.frame))
    if view.rowCount>1 {
        ranking.rows.inspect(1)
        expect(view.inspector.item === view.rankedNode(1) && view.inspector.visible)
    }
    view.clearFocus()
    expect(!view.inspector.visible)
    let last = min(4,view.rowCount-1)
    ranking.beginRange(0,extend:false)
    ranking.dragRange(last)
    let expected = (0...last).reduce(0){$0+view.rankedNode($1)!.size}
    expect(ranking.tally.amount == expected)
    func checkTallyStyle() {
        expect(ranking.rows.selectionHighlightStyle == .none)
        let cells = (0...last).compactMap{ranking.rows.view(atColumn:0,row:$0,makeIfNecessary:true) as? RankCell}
        expect(cells.count == last+1)
        let highlight = cells.first?.highlight
        expect(highlight != nil && cells.allSatisfy{$0.highlight == highlight})
        for cell in cells {
            guard let node = cell.node else {expect(false);return}
            let fill = view.lens ? view.resolved(MapView.recentInk) : view.color(node)
            expect(cell.fill.layer?.backgroundColor == fill.cgColor)
            expect(abs(cell.fill.frame.width-cell.fraction*cell.meter.bounds.width)<0.5)
        }
    }
    for theme in [ChartTheme.dawn,.bay,.standard] {
        view.applyTheme(theme)
        checkTallyStyle()
    }
    ranking.dragRange(0)
    expect(ranking.tally.rows == IndexSet(integer:0))
    if last > 0 {
        let cleared = ranking.rows.view(atColumn:0,row:last,makeIfNecessary:true) as? RankCell
        expect(cleared?.highlight == nil)
    }
    ranking.endDrag(cancel:true)
    expect(!ranking.tally.hasItems && ranking.tally.amount == 0)
    ranking.toggleRow(0)
    ranking.beginRange(last,extend:true)
    ranking.endDrag(cancel:false)
    expect(ranking.tally.amount == expected)
    let boundsBefore = view.frames
    view.optionHeld = true
    _ = render()
    checkTallyStyle()
    expect(view.lens && view.frames.count == boundsBefore.count)
    expect(zip(view.frames,boundsBefore).allSatisfy{$0.a == $1.a && $0.b == $1.b && $0.node === $1.node})
    view.optionHeld = false
    expect(ranking.cancelSelection())
    expect(!view.lens && !ranking.tally.active)
    expect(ranking.rows.selectionHighlightStyle == .none)
    print("三套配色与时间透视下的合计统一高亮、容量条颜色与长度、撤选通过")
    let table = ranking.rows
    func selectEvent(_ kind:NSEvent.EventType,_ row:Int,_ flags:NSEvent.ModifierFlags = [],x:CGFloat = 24)->NSEvent {
        let at = table.convert(P(x:x,y:table.rect(ofRow:row).midY),to:nil)
        return NSEvent.mouseEvent(with:kind,location:at,modifierFlags:flags,timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    if last >= 2 {
        let directory = view.current
        func commandClick(_ row:Int,_ x:CGFloat) {
            window.sendEvent(selectEvent(.leftMouseDown,row,.command,x:x))
            window.sendEvent(selectEvent(.leftMouseUp,row,.command,x:x))
            expect(view.current === directory && ranking.tally.gesture == nil)
        }
        table.deselectAll(nil)
        commandClick(0,78)
        commandClick(2,24)
        expect(ranking.tally.rows == IndexSet([0,2]))
        commandClick(0,112)
        expect(ranking.tally.rows == IndexSet(integer:2))
        expect(ranking.cancelSelection())
        table.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        commandClick(2,96)
        expect(ranking.tally.rows == IndexSet([0,2]))
        expect(ranking.targets(view.rankedNode(2)).count == 2)
        let key = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,
            windowNumber:window.windowNumber,context:nil,characters:"\u{7f}",charactersIgnoringModifiers:"\u{7f}",isARepeat:false,keyCode:51)!
        expect(window.performKeyEquivalent(with:key) && ranking.pending.entries.count == 2)
        ranking.undoPending()
        expect(ranking.cancelSelection() && ranking.pending.entries.isEmpty)
        print("默认列表 ⌘ 跨行加选、撤选、保留原单选、整组加入及撤销通过")
    }
    let firstCell = table.view(atColumn:0,row:0,makeIfNecessary:true) as! RankCell
    let iconPoint = firstCell.convert(P(x:firstCell.icon.frame.midX,y:firstCell.icon.frame.midY),to:table)
    func iconEvent(_ type:NSEvent.EventType)->NSEvent {
        NSEvent.mouseEvent(with:type,location:table.convert(iconPoint,to:nil),modifierFlags:[],timestamp:0,
            windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    table.mouseMoved(with:iconEvent(.mouseMoved))
    expect(firstCell.icon.isHidden && !ranking.tally.active)
    expect(firstCell.leadingItem.midY == firstCell.icon.frame.midY)
    expect(abs(firstCell.convert(firstCell.leadingItem,to:ranking).midX-ranking.selectAllBox.frame.midX)<1)
    table.mouseMoved(with:selectEvent(.mouseMoved,0,x:96))
    expect(!firstCell.icon.isHidden)
    let iconDirectory = view.current
    func clickIcon() {
        window.sendEvent(iconEvent(.leftMouseDown))
        window.sendEvent(iconEvent(.leftMouseUp))
        expect(view.current === iconDirectory)
    }
    clickIcon()
    expect(ranking.tally.rows == IndexSet(integer:0))
    clickIcon()
    expect(!ranking.tally.active && !firstCell.icon.isHidden && ranking.selectAllBox.state == .off)
    if last > 0 {
        table.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        window.sendEvent(selectEvent(.leftMouseDown,1,.shift,x:96))
        window.sendEvent(selectEvent(.leftMouseUp,1,.shift,x:96))
        expect(ranking.tally.rows == IndexSet([0,1]) && view.current === iconDirectory)
        expect(ranking.cancelSelection())
        clickIcon()
        expect(ranking.selectAllBox.state == .mixed)
    }
    ranking.selectAllBox.performClick(nil)
    expect(ranking.selectAllBox.state == .on && ranking.tally.rows.count == view.rowCount)
    ranking.selectAllBox.performClick(nil)
    expect(!ranking.tally.active && ranking.selectAllBox.state == .off)
    let selectKey = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,
        windowNumber:window.windowNumber,context:nil,characters:"a",charactersIgnoringModifiers:"a",isARepeat:false,keyCode:0)!
    expect(window.performKeyEquivalent(with:selectKey) && ranking.selectAllBox.state == .on)
    let escape = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
        windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
    window.sendEvent(escape)
    expect(!ranking.tally.active && ranking.selectAllBox.state == .off)
    print("图标悬停、点击、末项撤选、Shift 范围、三态全选、⌘A、Esc 通过")
    table.mouseDown(with:iconEvent(.leftMouseDown))
    table.mouseDragged(with:selectEvent(.leftMouseDragged,last))
    table.mouseUp(with:selectEvent(.leftMouseUp,last))
    expect(ranking.tally.amount == expected && ranking.tally.gesture == nil)
    do {
        let context = table.menu(for:selectEvent(.rightMouseDown,0))!
        let command = context.items.first{$0.action == #selector(RankPanel.changePending(_:))}!
        expect(last == 0 || command.title.contains("\(last+1) 项"))
        expect(ranking.validateMenuItem(command))
        ranking.changePending(command)
        expect(ranking.pending.amount == expected && ranking.pending.entries.count == last+1)
        let marked = table.view(atColumn:0,row:0,makeIfNecessary:true) as! RankCell
        func struck(_ cell:RankCell)->Bool {
            cell.name.attributedStringValue.attribute(.strikethroughStyle,at:0,effectiveRange:nil) as? Int == NSUnderlineStyle.single.rawValue
        }
        expect(marked.accessibilityLabel()?.hasPrefix("待清理，") == true && struck(marked) && marked.name.alphaValue < 1)
        marked.layoutSubtreeIfNeeded()
        expect(marked.leadingItem.minX >= 5)
        expect(marked.leadingItem.maxX < marked.name.frame.minX)
        expect((ranking.tray.flight == nil) == view.reduceMotion)
        if !view.reduceMotion {
            RunLoop.current.run(until:Date().addingTimeInterval(0.19))
            capture("menu-flight")
            RunLoop.current.run(until:Date().addingTimeInterval(0.37))
            expect(ranking.tray.flight == nil)
        }
        ranking.undoPending()
        expect(marked.accessibilityLabel()?.hasPrefix("待清理，") == false && !struck(marked) && marked.name.alphaValue == 1)
        expect(ranking.pending.entries.isEmpty)
        expect(!ranking.addSelection.isHidden && ranking.timeMenu.isHidden)
        func checkFlight(from start:P,_ name:String) {
            guard !view.reduceMotion else {expect(ranking.tray.flight == nil);return}
            guard let flight = ranking.tray.flight else {expect(false);return}
            expect(flight.superview === body)
            expect(hypot(flight.frame.midX-start.x,flight.frame.midY-start.y)<2)
            if last > 0 {expect(flight.badge.stringValue == String(last+1))}
            let box = ranking.tray.symbol
            let end = box.convert(P(x:box.bounds.midX,y:box.bounds.midY),to:body)
            RunLoop.current.run(until:Date().addingTimeInterval(0.22))
            expect(flight.frame.midY < start.y && flight.frame.midY > end.y && flight.alphaValue > 0)
            capture(name)
            RunLoop.current.run(until:Date().addingTimeInterval(0.38))
            expect(ranking.tray.flight == nil && flight.superview == nil)
            expect(hypot(flight.frame.midX-end.x,flight.frame.midY-end.y)<1)
        }
        ranking.layoutSubtreeIfNeeded()
        let button = ranking.addSelection
        let buttonStart = button.convert(P(x:button.bounds.midX,y:button.bounds.midY),to:body)
        button.performClick(nil)
        expect(ranking.pending.amount == expected)
        checkFlight(from:buttonStart,"button-flight")
        button.performClick(nil)
        expect(ranking.tray.flight == nil && ranking.pending.entries.count == last+1)
        ranking.undoPending()
        if last > 0 {
            expect(ranking.collect([view.rankedNode(0)!]))
            button.performClick(nil)
            expect(ranking.pending.entries.count == last+1)
            if !view.reduceMotion {
                let partial = ranking.tray.flight
                expect(partial?.badge.stringValue == (last == 1 ? "" : String(last)))
                ranking.collectSelection()
                expect(ranking.tray.flight === partial)
            }
            ranking.undoPending()
            expect(ranking.pending.entries.count == 1 && ranking.tray.flight == nil)
            ranking.undoPending()
            expect(ranking.pending.entries.isEmpty)
        }
        let shortcut = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:0,
            windowNumber:window.windowNumber,context:nil,characters:"\u{7f}",charactersIgnoringModifiers:"\u{7f}",isARepeat:false,keyCode:51)!
        let rowStart = marked.convert(P(x:marked.leadingItem.midX,y:marked.leadingItem.midY),to:body)
        expect(window.performKeyEquivalent(with:shortcut))
        expect(ranking.pending.amount == expected && ranking.pending.entries.count == last+1)
        checkFlight(from:rowStart,"keyboard-flight")
        print("表头按钮和 ⌘⌫ 的飞入起点、途中位置、新增数量、落箱、重复加入和撤销通过")
        ranking.collect(ranking.targets(nil))
        expect(ranking.pending.entries.count == last+1)
        let review = ranking.review
        func capture(_ name:String) {
            shell.view.layoutSubtreeIfNeeded()
            let snap = shell.view.bitmapImageRepForCachingDisplay(in:shell.view.bounds)!
            shell.view.cacheDisplay(in:shell.view.bounds,to:snap)
            if let dir = ProcessInfo.processInfo.environment["ORBIT_CHECK_PREVIEW"] {
                try? snap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:dir).appendingPathComponent(name+".png"))
            }
        }
        capture("tray")
        expect(!ranking.tray.countLabel.isHidden && !ranking.tray.countLabel.stringValue.isEmpty)
        let origin = table.convert(P(x:120,y:table.rect(ofRow:0).midY),to:nil)
        let dock = ranking.tray.convert(ranking.tray.bounds,to:body)
        let near = P(x:dock.midX,y:dock.maxY+90)
        let expanded = PendingReceiver.position(near,in:body.bounds,dock:dock)
        expect(expanded.contains(dock) && near.y-expanded.maxY >= PendingReceiver.gap)
        for start in [P(x:8,y:8),P(x:body.bounds.width-5,y:body.bounds.height-5),view.center] {
            let target = PendingReceiver.position(start,in:body.bounds,dock:dock)
            expect(body.bounds.contains(target) && target.minY == dock.minY && target.width == dock.width)
        }
        ranking.undoPending()
        expect(ranking.pending.entries.isEmpty)
        capture("tray-empty")
        expect(ranking.tray.countLabel.isHidden && ranking.tray.countLabel.stringValue.isEmpty)
        let closeStart = P(x:dock.midX,y:dock.maxY+6)
        expect(ranking.beginPendingDrag(ranking.targets(nil),at:body.convert(closeStart,to:nil)))
        let compact = ranking.receiver!
        expect(!compact.receive(at:P(x:dock.midX,y:dock.maxY-2)))
        ranking.endPendingDrag()
        RunLoop.current.run(until:Date().addingTimeInterval(0.24))
        expect(compact.superview == nil && ranking.pending.entries.isEmpty && !ranking.tray.isHidden)
        for accept in [false,true] {
            expect(ranking.beginPendingDrag(ranking.targets(nil),at:origin))
            let receiver = ranking.receiver!
            expect(ranking.tray.isHidden && receiver.frame.minY == dock.minY)
            RunLoop.current.run(until:Date().addingTimeInterval(0.26))
            expect(receiver.frame.height > dock.height && receiver.frame.minY == dock.minY)
            expect(!receiver.receive(at:body.convert(origin,from:nil)))
            if accept {
                capture("drag")
                expect(receiver.icon.contentTintColor == .secondaryLabelColor)
                let target = P(x:receiver.frame.midX+76,y:receiver.frame.maxY-36)
                expect(receiver.updateTarget(at:target) == .copy && receiver.icon.contentTintColor == .systemBlue)
                capture("drag-ready")
                expect(receiver.receive(at:target))
                expect(ranking.tray.flight == nil)
            }
            ranking.endPendingDrag()
            RunLoop.current.run(until:Date().addingTimeInterval(0.12))
            if accept && !view.reduceMotion {capture("return")}
            RunLoop.current.run(until:Date().addingTimeInterval(0.27))
            expect(receiver.superview == nil && ranking.dragNodes.isEmpty && !ranking.tray.isHidden && ranking.tray.alphaValue == 1)
            expect(ranking.pending.amount == (accept ? expected : 0))
        }
        print("底部展开、防误触距离、空手收回、带项目收回和入口恢复通过")
        ranking.setSum(false)
        for theme in ChartTheme.allCases {
            view.applyTheme(theme)
            ranking.tray.setHover(false)
            expect(ranking.tray.symbol.contentTintColor == .secondaryLabelColor && ranking.pending.amount == expected)
            capture("tray-"+theme.rawValue)
            ranking.tray.setHover(true)
            expect(ranking.tray.symbol.contentTintColor == .systemBlue)
            capture("tray-hover-"+theme.rawValue)
            ranking.tray.setHover(false)
        }
        view.applyTheme(.standard)
        capture("pending-icons")
        let originalAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named:.darkAqua)
        capture("pending-icons-dark")
        ranking.tray.setHover(true)
        capture("tray-hover-dark")
        ranking.tray.setHover(false)
        NSApp.appearance = originalAppearance
        for row in 0...last {
            guard let cell = table.view(atColumn:0,row:row,makeIfNecessary:true) as? RankCell else {exit(1)}
            cell.layoutSubtreeIfNeeded()
            expect(cell.subtitle.frame.minX == cell.name.frame.minX && !cell.icon.isHidden && struck(cell))
            expect(cell.icon.frame.minX >= 5)
            expect(cell.icon.frame.maxX < cell.name.frame.minX)
        }
        body.resizePanel(310)
        capture("tray-narrow")
        expect(ranking.tray.detail.frame.width >= ranking.tray.detail.intrinsicContentSize.width)
        expect(ranking.tray.countLabel.frame.maxX < ranking.tray.detail.frame.minX)
        body.resizePanel(beforeWidth)
        ranking.openPending()
        expect(ranking.reviewing && review.selection.amount == expected)
        for width:CGFloat in [310,387,540,beforeWidth] {
            body.resizePanel(width)
            shell.view.layoutSubtreeIfNeeded()
            let left = review.trash.frame, right = review.alternate.frame
            expect(left.size == right.size && left.minY == right.minY && left.maxX+8 <= right.minX)
            expect(left.width >= review.trash.intrinsicContentSize.width && right.width >= review.alternate.intrinsicContentSize.width)
            expect(review.scroll.frame.maxY < review.note.frame.minY && review.note.frame.maxY < left.minY)
            expect(review.packageIcon.frame.maxX < review.caption.frame.minX)
            expect(review.amount.frame.width >= review.amount.intrinsicContentSize.width)
            expect(review.caption.frame.maxX < review.amount.frame.minX && review.amount.frame.maxY < review.scroll.frame.minY)
            expect(review.packageIcon.contentTintColor == .secondaryLabelColor && !review.scroll.isHidden)
            if width == 310 {capture("review-narrow")}
        }
        print("待清理删除线与撤销、图标和复选框间距及并排操作按钮通过")
        capture("review")
        let oldAppearance = NSApp.appearance
        NSApp.appearance = NSAppearance(named:.darkAqua)
        capture("review-dark")
        NSApp.appearance = oldAppearance
        ranking.pending.toggle(0)
        ranking.refreshPending()
        expect(!review.amount.isHidden && review.selection.amount == expected-view.rankedNode(0)!.size)
        expect(review.amount.stringValue == bytes(review.selection.amount))
        capture("review-partial")
        ranking.pending.toggle(0)
        ranking.refreshPending()
        // The sheet exercises real input states, but --check blocks mutations
        // both at the UI boundary and inside CleanupTarget.apply.
        func settleSheet() {
            let until = Date().addingTimeInterval(2)
            while review.confirmation != nil && Date() < until {
                RunLoop.current.run(until:Date().addingTimeInterval(0.02))
            }
            RunLoop.current.run(until:Date().addingTimeInterval(0.04))
            expect(review.confirmation == nil && !ranking.cleaning && ranking.pending.amount == expected)
        }
        func captureSheet(_ sheet:CleanupConfirmation,_ name:String) {
            guard let dir = ProcessInfo.processInfo.environment["ORBIT_CHECK_PREVIEW"],let content = sheet.contentView else {return}
            content.layoutSubtreeIfNeeded()
            content.wantsLayer = true
            content.layer?.backgroundColor = C.windowBackgroundColor.cgColor
            let snap = content.bitmapImageRepForCachingDisplay(in:content.bounds)!
            content.cacheDisplay(in:content.bounds,to:snap)
            try? snap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:dir).appendingPathComponent(name+".png"))
        }
        for permanent in [false,true] {
            let button = permanent ? review.alternate : review.trash
            button.performClick(nil)
            guard let invalidated = review.confirmation else {expect(false);exit(1)}
            let stale = invalidated.hold
            stale.performClick(nil)
            let repeated = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:invalidated.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",isARepeat:true,keyCode:49)!
            stale.keyDown(with:repeated)
            expect(stale.phase == .idle && !invalidated.confirmed)
            stale.mouseDown(with:selectEvent(.leftMouseDown,0))
            stale.advance(stale.started+stale.duration+0.01)
            // Even a change that restores the identical selection invalidates the sheet.
            ranking.pending.toggle(0)
            ranking.pending.toggle(0)
            stale.advance(stale.started+0.17)
            settleSheet()
            expect(invalidated.confirmed && review.checkedActions == (permanent ? [false] : []))
            button.performClick(nil)
            guard let first = review.confirmation else {expect(false);exit(1)}
            expect(first.hold.permanent == permanent && !first.confirmed)
            first.cancelOperation(nil)
            settleSheet()
            expect(!first.confirmed && review.checkedActions == (permanent ? [false] : []))
            button.performClick(nil)
            guard let sheet = review.confirmation else {expect(false);exit(1)}
            let hold = sheet.hold
            expect(hold.bounds.width < 170 && hold.bounds.width > 120)
            captureSheet(sheet,permanent ? "permanent-idle" : "trash-idle")
            let down = selectEvent(.leftMouseDown,0)
            hold.mouseDown(with:down)
            hold.advance(hold.started+0.6)
            expect(hold.fraction > 0 && hold.phase == .holding)
            hold.mouseUp(with:selectEvent(.leftMouseUp,0))
            hold.advance(hold.started+0.2)
            expect(hold.phase == .idle && hold.fraction == 0 && !sheet.confirmed)
            hold.mouseDown(with:down)
            hold.advance(hold.started+0.4)
            hold.mouseDragged(with:NSEvent.mouseEvent(with:.leftMouseDragged,location:P(x:-2,y:-2),modifierFlags:[],timestamp:0,windowNumber:sheet.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!)
            expect(hold.phase != .holding && !sheet.confirmed)
            hold.mouseDown(with:down)
            expect(hold.fraction == 0)
            hold.advance(hold.started+0.3)
            sheet.resignKey()
            expect(hold.phase == .idle && !sheet.confirmed)
            let space = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:sheet.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",isARepeat:false,keyCode:49)!
            hold.keyDown(with:space)
            expect(hold.phase == .holding)
            hold.keyUp(with:space)
            expect(!sheet.confirmed && hold.phase != .holding)
            hold.mouseDown(with:down)
            hold.advance(hold.started+hold.duration*0.53)
            expect(abs(hold.fraction-0.53)<0.001)
            captureSheet(sheet,permanent ? "permanent" : "trash")
            hold.advance(hold.started+hold.duration-0.01)
            expect(!sheet.confirmed && hold.phase == .holding)
            hold.advance(hold.started+hold.duration+0.01)
            expect(hold.phase == .confirmed && !sheet.confirmed)
            hold.advance(hold.started+0.17)
            expect(sheet.confirmed)
            settleSheet()
            expect(review.checkedActions == (permanent ? [false,true] : [false]))
        }
        print("两种操作先弹窗、Esc、短按、滑出、失焦、空格、重新计时和长按确认通过")
        review.clear.performClick(nil)
        expect(ranking.pending.entries.isEmpty && !review.trash.isEnabled && !review.alternate.isEnabled)
        capture("review-empty")
        expect(!review.packageIcon.isHidden && review.scroll.isHidden && !review.empty.isHidden && review.trash.isHidden)
        expect(ranking.upButton.isHiddenOrHasHiddenAncestor && !review.previous.isHiddenOrHasHiddenAncestor)
        expect(window.firstResponder === review)
        print("三套主题下的纸箱、待清理摘要、部分勾选和空列表通过")
        ranking.undoPending()
        expect(ranking.pending.amount == expected && window.firstResponder === review.table)
        ranking.closePending()
        let removed = ranking.pending.entries[0].node
        ranking.pending.finish([ObjectIdentifier(removed)])
        expect(!ranking.pending.canUndo && ranking.pending.checked.isEmpty && !ranking.pending.contains(removed))
        let restored = ranking.pending.restored(in:view.root)
        expect(restored.entries.count == last && restored.checked.isEmpty)
        ranking.pending = PendingList()
        ranking.refreshPending()
        let leaf = Node("子项",10), folder = Node("目录",[leaf])
        let root = Node("根",[folder])
        var list = PendingList()
        list.change([leaf,folder,root],remove:false)
        expect(list.entries.count == 1 && list.contains(folder))
        print("待清理多选菜单、⌘⌫、去重、审阅、取消、两种按住确认回调和撤销通过")
    }
    expect(!ranking.tally.active)
    expect(ranking.selectAllBox.state == .off && ranking.addSelection.isHidden && !ranking.timeMenu.isHidden)
    print("延时卡片、相邻预览、连续拖选、回退、范围合计、时间透视与几何不变通过")
    for mode in [1,2,0] {
        styles.apply(mode)
        shell.view.layoutSubtreeIfNeeded()
        let snap = shell.view.bitmapImageRepForCachingDisplay(in:shell.view.bounds)!
        shell.view.cacheDisplay(in:shell.view.bounds,to:snap)
        if mode != 0 {expect(view.dark == (mode == 2))}
        expect(snap.pixelsWide > 0)
        table.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
        view.clearFocus()
        guard let single = table.view(atColumn:0,row:0,makeIfNecessary:true) as? RankCell else {exit(1)}
        let tint = single.highlight
        let bar = single.fill.layer?.backgroundColor
        expect(tint != nil && tint?.alphaComponent == (view.dark ? 0.16 : 0.09))
        expect(single.backgroundStyle != .emphasized)
        if last > 0 {
            table.inspect(1)
            expect(single.highlight == tint && table.selectedRow == 0)
            table.selectRowIndexes(IndexSet(integer:1),byExtendingSelection:false)
            expect(single.highlight == nil)
        }
        table.deselectAll(nil)
        expect(single.highlight == nil)
        ranking.toggleRow(0)
        expect(single.highlight == tint && single.fill.layer?.backgroundColor == bar)
        ranking.setSum(false)
        expect(single.highlight == nil)
    }
    print("普通选择、移动指针、切换行、撤选与合计在浅色和深色下的高亮及容量条一致")
    do {
        let bar = view.recent
        let original = view.root, frame = view.panel.frame
        let scope = original.children.first{$0.name == "Design" && $0.folder} ?? original
        if scope !== original {view.go(scope)}
        expect(!bar.isHidden && bar.frame.maxX < frame.minX)
        canvas.layoutSubtreeIfNeeded()
        let chartFrame = view.frame, fixedCenter = view.convert(view.center,to:canvas)
        let fixedRadius = view.radius, fixedModes = bar.modes.frame
        func verifyGeometry() {
            canvas.layoutSubtreeIfNeeded()
            expect(view.frame == chartFrame && view.convert(view.center,to:canvas) == fixedCenter)
            expect(view.radius == fixedRadius && bar.modes.frame == fixedModes && view.panel.frame == frame)
        }
        bar.modes.selectedSegment = 2
        bar.chooseMode()
        expect(bar.periods.selectedSegment == 2 && bar.minimum.indexOfSelectedItem == 3)
        verifyGeometry()
        expect(bar.cancel() && view.root === original)
        verifyGeometry()
        for mode in [RecentMode.added,.changed,.busy,.small] {
            bar.modes.selectedSegment = Int(mode.rawValue)
            bar.periods.selectedSegment = 0
            bar.minimum.selectItem(at:0)
            bar.change()
            verifyGeometry()
            let until = Date().addingTimeInterval(30)
            while bar.loading && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
            expect(!bar.loading && view.recentMode == mode)
            verifyGeometry()
            expect(view.panel.frame == frame && view.recentScope === scope)
            expect(view.diskURL(view.root)?.path == (scope === original ? url : url.appendingPathComponent(scope.name)).path)
            expect(!view.current.countsEvents && view.current.countsFiles == (mode == .busy))
            expect(view.current.smallGroups == (mode == .small))
            expect(view.fileMode == (mode != .added))
            expect(bar.verify.isHidden != mode.canVerify)
            expect(bar.periods.isHidden == (mode == .small) && bar.groupCount.isHidden != (mode == .small))
            if mode.canVerify {
                let metadata = view.root
                bar.checkHistory()
                expect(bar.checking && bar.cancel() && view.root === metadata)
            }
            if mode == .small {expect(!view.lens && bar.groupCount.indexOfSelectedItem == 1)}
            if mode == .busy {
                expect(view.current.amount.hasSuffix("个") && !view.lens)
                expect(view.rankingControl.label(forSegment:1) == "全部目录")
                if let row = view.rankedNode(0) {
                    expect(row.summaryRow && view.diskURL(row) == view.diskURL(row.parent!))
                }
                let count = view.current.size
                bar.checkHistory()
                expect(bar.checking && view.current.countsFiles)
                let timeout = Date().addingTimeInterval(15)
                while bar.loading && Date()<timeout {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
                expect(!bar.loading)
                expect(view.current.countsEvents ? view.current.amount.hasSuffix("次") : view.current.size == count)
                bar.checkHistory()
                while bar.loading && Date()<timeout {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
                expect(!bar.loading && view.current.countsFiles && view.current.size == count)
                verifyGeometry()
            }
            _ = render()
        }
        bar.modes.selectedSegment = 0
        bar.chooseMode()
        verifyGeometry()
        expect(view.current === scope && view.root === original && !view.fileMode)
        print("五种视图切换、读取和取消时，旭日图圆心、半径、主控件与面板位置保持不变")
        if scope !== original {
            view.go(original)
            RunLoop.current.run(until:Date().addingTimeInterval(0.44))
            expect(view.progress == 1)
        }
        print("时间筛选、手动核对、取消、小文件分组、事件单位、排行布局与返回原图通过")
    }
    _ = render()
    let s = view.sectors.first{$0.level == 0 && $0.node.folder}!
    let theta = (s.start+s.end)*Double.pi
    let r = view.hole+view.step/2
    let p = P(x:view.center.x+r*sin(theta),y:view.center.y-r*cos(theta))
    func event(_ kind:NSEvent.EventType,_ p:P) -> NSEvent {
        NSEvent.mouseEvent(with:kind,location:view.convert(p,to:nil),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    func click(_ p:P) {
        view.mouseDown(with:event(.leftMouseDown,p))
        view.mouseUp(with:event(.leftMouseUp,p))
    }
    let chartMenu = view.menu(for:event(.rightMouseDown,p))!
    let addToPending = chartMenu.items.first{$0.action == #selector(RankPanel.changePending(_:))}!
    ranking.changePending(addToPending)
    expect(ranking.pending.contains(s.node) && (ranking.tray.flight == nil) == view.reduceMotion)
    ranking.undoPending()
    expect(ranking.tray.flight == nil && ranking.pending.entries.isEmpty)
    print("排行及旭日图右键加入、动画回收、待清理标记和撤销通过")
    expect(view.rowCount == view.root.children.count)
    expect((0..<min(100,view.rowCount)).allSatisfy{view.rankedNode($0) === view.root.children[$0]})
    view.rankingControl.selectedSegment = 1
    view.changeRanking()
    shell.view.layoutSubtreeIfNeeded()
    _ = render()
    let ranked = FileRanking(view.root)
    ranked.load(10000)
    func flat(_ n:Node)->[Int] {
        n.children.flatMap { item -> [Int] in
            if item.folder {return flat(item)}
            return item.note == nil && item.size > 0 ? [item.size] : []
        }
    }
    expect(view.rowCount > 0 && view.rankedNode(0)?.folder == false)
    if let cell = view.panel.rows.view(atColumn:0,row:0,makeIfNecessary:true) as? RankCell {
        cell.layoutSubtreeIfNeeded()
        checkActivity(cell)
    } else {exit(1)}
    if ranked.finished {
        if ranked.rows.count > 2048 {
            ranking.selectAllRows()
            expect(ranking.tally.selectingAll && ranking.targets(nil).isEmpty)
            window.sendEvent(escape)
            RunLoop.current.run(until:Date().addingTimeInterval(0.05))
            expect(!ranking.tally.active && ranking.selectAllBox.state == .off)
        }
        ranking.selectAllRows()
        let deadline = Date().addingTimeInterval(3)
        while ranking.tally.selectingAll && Date() < deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        expect(ranking.selectAllBox.state == .on && ranking.tally.rows.count == ranked.rows.count)
        expect(ranking.cancelSelection())
    }
    print("当前层级和全部文件的全选、时间、路径及窄面板布局通过")
    if ranked.finished && view.root.children.count < 500 {expect(ranked.rows.map(\.size) == flat(view.root).sorted(by:>))}
    if ranked.finished && view.root.children.count > 1 && view.root.children.count < 500 {
        let rest = view.root.group(start:1,total:view.root.size-view.root.children[0].size)
        let subset = FileRanking(rest)
        while !subset.finished {subset.load(subset.rows.count+1000)}
        expect(subset.rows.map(\.size) == flat(rest).sorted(by:>))
        expect(subset.rows.allSatisfy{rest.contains($0)})
        print("分组文件排行与递归遍历结果一致",subset.rows.count)
    }
    print("排行通过",ranked.rows.count,"个非零占用文件")
    view.rankingControl.selectedSegment = 0
    view.changeRanking()
    _ = render()
    let home = view.frames
    expect(home.allSatisfy{view.color($0.node) == view.resolved($0.ink)})
    let firstColors = view.frames.map(\.ink)
    for i in [1,2,0] {
        themes.performActionForItem(at:i)
        let selected = ChartTheme.allCases[i]
        expect(view.colors.theme == selected && themes.items[i].state == .on)
        expect(themes.items.filter{$0.state == .on}.count == 1)
        expect(view.frames.count == home.count && view.current === view.root)
        expect(zip(view.frames,home).allSatisfy{$0.node === $1.node && $0.a == $1.a && $0.b == $1.b})
        expect(view.frames.allSatisfy{view.color($0.node) == view.resolved($0.ink)})
        expect((view.frames.map(\.ink) == firstColors) == (i == 0))
        view.optionHeld = true
        expect(view.color(s.node) == view.resolved(view.ageInk(s.node)))
        view.optionHeld = false
    }
    print("配色切换、默认复原、图表排行同色、时间透视不变通过")
    view.mouseMoved(with:event(.mouseMoved,p))
    expect(view.hover === s.node && view.current === view.root)
    expect(!view.inspector.visible)
    view.mouseMoved(with:event(.mouseMoved,view.center))
    RunLoop.current.run(until:Date().addingTimeInterval(0.40))
    expect(!view.inspector.visible && view.inspector.item == nil)
    body.setShown(false,animated:false)
    canvas.layoutSubtreeIfNeeded()
    let deep = view.sectors.first{$0.level>0}!
    let deepAngle = (deep.start+deep.end)*Double.pi
    let deepRadius = view.hole+view.step*(Double(deep.level)+0.5)
    let deepPoint = P(x:view.center.x+deepRadius*sin(deepAngle),y:view.center.y-deepRadius*cos(deepAngle))
    view.mouseMoved(with:event(.mouseMoved,deepPoint))
    RunLoop.current.run(until:Date().addingTimeInterval(0.40))
    expect(view.inspector.visible && view.inspector.onChart && view.inspector.item === deep.node)
    expect(view.bounds.contains(view.inspector.frame) && !view.inspector.frame.contains(deepPoint))
    expect(view.inspector.hitTest(view.inspector.frame.origin) == nil)
    body.setShown(true,animated:false)
    canvas.layoutSubtreeIfNeeded()
    view.mouseMoved(with:event(.mouseMoved,p))
    RunLoop.current.run(until:Date().addingTimeInterval(0.40))
    expect(view.inspector.visible && view.inspector.item === s.node && !view.inspector.frame.contains(p))
    let stableFrame = view.inspector.frame
    view.mouseMoved(with:event(.mouseMoved,p))
    expect(view.inspector.frame == stableFrame)
    print("旭日图卡片延时、移出取消、隐藏排行、深层命中、避让鼠标通过")
    click(p)
    expect(!view.inspector.visible)
    expect(view.current === s.node)
    _ = render()
    expect((0..<min(20,view.rowCount)).allSatisfy{view.rankedNode($0)?.parent === s.node})
    view.rankingControl.selectedSegment = 1
    view.changeRanking()
    _ = render()
    expect((0..<min(20,view.rowCount)).allSatisfy{s.node.contains(view.rankedNode($0)!)})
    if view.progress < 1 {
        view.progress = 0.45
        let midway = view.displayedRings()
        _ = render()
        view.go(view.root)
        let reversed = view.displayedRings()
        for ring in midway where ring.opacity > 0.01 {
            let next = reversed.first{$0.node === ring.node}!
            expect(next.ink.distance(ring.ink)<1e-8 && next.inner == ring.inner && next.a == ring.a && next.opacity == ring.opacity)
        }
        view.go(s.node)
    }
    RunLoop.current.run(until:Date().addingTimeInterval(0.43))
    _ = render()
    click(view.center)
    expect(view.current === view.root)
    expect(view.returnNode === s.node)
    expect(home.allSatisfy{view.destinations[$0.id] == $0.ink})
    print("通过：原生分段、扫描锁定、取消、图表列表同色、悬停、下钻、中断反向和返回复色",version,view.elapsed,view.detail,view.root.size)
    let small = Node("尾部目录",[Node("内部文件",9)])
    view.root = Node("模拟目录",(1...12).map{Node("文件"+String($0),100+$0)}+[small,Node("单文件",8)])
    view.current = view.root
    view.colors.reset("fixture")
    view.layoutRings()
    view.progress = 1
    let group = view.sectors.last!
    expect(group.node.groupStart == 12 && group.node.size == 17)
    let angle = (group.start+group.end)*Double.pi
    let mid = view.hole+view.step/2
    click(P(x:view.center.x+mid*sin(angle),y:view.center.y-mid*cos(angle)))
    expect(view.grouped && view.rowCount == 2 && view.rankedNode(0) === small)
    expect(view.rankedNode(1)?.name == "单文件" && view.route.count == 2)
    expect(!view.rankingControl.isHidden && !view.fileMode)
    expect(view.sectors.first?.node === small && small.parent === view.root)
    _ = render()
    view.panel.open(0)
    expect(view.current === small && view.route.count == 3 && view.rowCount == 1 && !view.fileMode)
    view.navigate(.back)
    expect(view.current === group.node && view.history.canForward)
    view.navigate(.forward)
    expect(view.current === small && view.route.count == 3 && view.route[1] === group.node)
    expect(!view.history.canForward)
    let groupInfo = group.node.inspection(path:"模拟目录",total:view.root.size,usage:"—")
    expect(groupInfo.contains{$0.hasPrefix("合并项目")} && !groupInfo.contains{$0.hasPrefix("最近访问")})
    view.up()
    expect(view.current === group.node)
    view.up()
    expect(view.current === view.root && view.fileMode)
    view.rankingControl.selectedSegment = 0
    view.changeRanking()
    expect(view.rowCount == 14 && view.rankedNode(12) === small)
    view.panel.open(12)
    expect(view.rowCount == 1 && view.rankedNode(0)?.name == "内部文件")
    view.panel.open(0)
    expect(view.current === small && view.hover === small.children[0])
    shell.view.layoutSubtreeIfNeeded()
    view.pathBar.layoutSubtreeIfNeeded()
    let link = view.pathBar.subviews.compactMap{$0 as? NSButton}.first!
    link.performClick(nil)
    expect(view.current === view.root && view.rowCount == 14)
    expect(view.diskURL(small.children[0])?.path == url.appendingPathComponent("尾部目录/内部文件").path)
    expect(view.diskURL(group.node) == nil && view.diskURL(originalTree) == nil)
    let longList = Node("长列表",(0..<80).map {Node("目录 #"+String($0),[Node("file",100+$0)])})
    view.root = longList
    view.current = longList
    view.layoutRings()
    shell.view.layoutSubtreeIfNeeded()
    let panel = view.panel
    panel.rows.scrollRowToVisible(60)
    let saved = panel.scroll.contentView.bounds.minY
    let savedRanking = view.files
    expect(saved > 0 && !panel.upButton.isEnabled)
    let target = longList.children[60]
    let actions = panel.actions(for:target)
    expect(actions.items.contains{$0.title == "在 Finder 中显示" && $0.representedObject as? Node === target})
    expect(view.diskURL(target)?.lastPathComponent == target.name)
    panel.open(60)
    expect(panel.upButton.isEnabled && view.current === target)
    // In a subdirectory the underlying parent button is also enabled.
    // Clearing the review must not expose it or send focus to the ranking.
    expect(panel.collect([target.children[0]]))
    panel.openPending()
    expect(window.firstResponder === panel.review.table)
    panel.review.clear.performClick(nil)
    expect(panel.upButton.isHiddenOrHasHiddenAncestor && window.firstResponder === panel.review)
    panel.review.previous.performClick(nil)
    expect(!panel.reviewing && view.current === target && !panel.upButton.isHiddenOrHasHiddenAncestor)
    expect(window.firstResponder === panel.rows)
    panel.openPending()
    expect(window.firstResponder === panel.review)
    window.sendEvent(escape)
    expect(!panel.reviewing && view.current === target && window.firstResponder === panel.rows)
    panel.pending = PendingList()
    panel.refreshPending()
    print("子目录清空待清理、返回按钮、重开空列表与 Esc 焦点恢复通过")
    panel.upButton.performClick(nil)
    expect(view.files === savedRanking)
    print("返回目录",view.current.name,"原位置",saved,"返回后",panel.scroll.contentView.bounds.minY,"列表高度",panel.rows.frame.height,"行数",panel.rows.numberOfRows)
    expect(view.current === longList && abs(panel.scroll.contentView.bounds.minY-saved)<1)
    view.navigate(.back)
    expect(view.current === target)
    view.navigate(.forward)
    expect(view.current === longList && abs(panel.scroll.contentView.bounds.minY-saved)<1)
    panel.rows.scrollRowToVisible(19)
    let moved = panel.scroll.contentView.bounds.minY
    expect(abs(moved-saved) > view.rowHeight)
    view.navigate(.back)
    view.navigate(.forward)
    expect(view.current === longList && abs(panel.scroll.contentView.bounds.minY-moved)<1)
    print("操作菜单、真实路径、虚拟分组、旧扫描隔离、面板返回与位置恢复通过")
    print("混合层级、纯文件层级、文件定位和路径按钮通过")
    print("合并扇区点击、文件与目录混排、原路径、连续下钻返回和排行模式恢复通过")
    let deepest = Node("Documents",[Node("sample",10000)])
    let parent = Node("work",[deepest])
    let chain = (1...8).reversed().reduce(parent) { Node("Archive directory number \($1)",[$0]) }
    view.root = Node("启动磁盘 · 数据卷",[chain])
    view.current = view.root
    view.layoutRings()
    view.go(deepest)
    for width:CGFloat in [1080,900,1440,900] {
        window.setContentSize(NSSize(width:width,height:740))
        view.resizePath()
        canvas.superview?.layoutSubtreeIfNeeded()
        view.pathBar.layoutSubtreeIfNeeded()
        expect(abs(body.frame.maxY-window.contentLayoutRect.maxY)<1)
        expect(view.panel.convert(view.panel.bounds,to:nil).maxY <= body.frame.maxY)
        expect(toolbar.items.first === view.back && view.back.isEnabled && view.back.isBordered)
        expect(toolbar.items.filter{$0 === view.back}.count == 1)
        expect(toolbar.items[1].view === view.pathBar && !toolbar.items[1].isBordered)
        let path = view.pathBar
        let links = path.subviews.compactMap{$0 as? NSButton}.filter{!($0 is NSPopUpButton)}
        expect(links.contains{$0.title == parent.name})
        expect(path.subviews.allSatisfy{path.bounds.contains($0.frame)})
        let hidden = path.subviews.compactMap{$0 as? NSPopUpButton}.first
        expect(hidden != nil)
        let indices = links.map(\.tag) + (hidden?.itemArray.dropFirst().map(\.tag) ?? [])
        expect(indices.sorted() == Array(0..<(view.route.count-1)))
    }
    let pathMenu = view.pathBar.subviews.compactMap{$0 as? NSPopUpButton}.first!
    let ancestor = pathMenu.item(at:1)!
    let destination = view.route[ancestor.tag]
    pathMenu.menu?.performActionForItem(at:1)
    expect(view.current === destination)
    view.go(view.root)
    expect(!toolbar.items.contains{$0 === view.back})
    expect(view.pathBar.titles == [view.root.name])
    print("全窗口背景、工具栏安全区域、独立返回键、深路径折叠与菜单跳转通过")
    var drag = SwipeNavigation()
    func swipe(_ x:CGFloat,_ y:CGFloat,_ region:SwipeNavigation.Region = .chart,
               inverted:Bool = true, cancel:Bool = false)->NavigationAction? {
        func read(_ phase:NSEvent.Phase,_ dx:CGFloat,_ dy:CGFloat)->NavigationAction? {
            drag.read(phase:phase,momentum:[],precise:true,inverted:inverted,
                      dx:dx,dy:dy,region:region)
        }
        expect(read(.began,0,0)==nil && read(.changed,x,y)==nil)
        return read(cancel ? .cancelled:.ended,0,0)
    }
    expect(swipe(90,4) == .back && swipe(-88,1) == .forward)
    expect(swipe(-90,0,inverted:false) == .back && swipe(90,0,inverted:false) == .forward)
    expect(swipe(2,-80) == .up && swipe(0,76,inverted:false) == .up)
    expect(swipe(0,-125,.ranking) == nil && swipe(105,5,.ranking) == .back)
    expect(swipe(5,110) == nil && swipe(120,5,.outside) == nil)
    expect(swipe(80,72) == nil && swipe(9,0) == nil && swipe(125,1,cancel:true) == nil)
    expect(drag.read(phase:[],momentum:.changed,precise:true,inverted:true,dx:120,dy:0,region:.chart) == nil)
    expect(drag.read(phase:.began,momentum:[],precise:false,inverted:true,dx:120,dy:0,region:.chart) == nil)
    expect(view.region(at:view.convert(view.center,to:nil)) == .chart)
    expect(view.region(at:panel.convert(P(x:100,y:170),to:nil)) == .ranking)
    // Real NSEvents sent only to this test window. No global input injection.
    func scroll(_ x:Int32,_ y:Int32) {
        for phase in [1,2,4] {
            let cg = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,
                             wheel1:phase==2 ? y:0,wheel2:phase==2 ? x:0,wheel3:0)!
            cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:Int64(phase))
            cg.location = P(x:180,y:NSScreen.screens[0].frame.maxY-200)
            window.sendEvent(NSEvent(cgEvent:cg)!)
        }
    }
    view.go(deepest)
    scroll(-100,0)
    expect(view.current === view.root && view.history.canForward)
    scroll(100,0)
    expect(view.current === deepest && !view.history.canForward)
    scroll(0,100)
    expect(view.current === parent)
    view.navigate(.back)
    expect(view.current === deepest && view.history.canForward)
    view.go(view.root)
    expect(!view.history.canForward)
    view.root = Node("新扫描",[])
    expect(!view.history.canBack && !view.history.canForward)
    print("双指事件、自然滚动方向、上一级、历史跳转、分组、滚动恢复与新扫描隔离通过")
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of:"--scan"),i+1 < CommandLine.arguments.count {
    view.start(URL(fileURLWithPath:CommandLine.arguments[i+1]))
}
if view.source == nil && !view.scanning {view.welcome.play(reduceMotion:view.reduceMotion)}
if Preferences.external {DispatchQueue.main.async {view.workspace.sharing.start()}}
window.makeKeyAndOrderFront(nil)
if Preferences.store.bool(forKey:"OrbitOpenAtStart") && !view.scanning {DispatchQueue.main.async {view.choose()}}
app.activate(ignoringOtherApps:true)
app.run()
