import AppKit

// No application selector, absolute path or arbitrary file operation crosses this boundary.
@MainActor final class Sharing {
  typealias Object = Wire.Object
  unowned let workspace: Workspace
  private var listener: DispatchSourceRead?
  private var peers = [UUID: Int32]()
  private struct Receipt {
    let results: [UUID: Bool]
    var refresh = "pending"
  }
  private var receipts = [UUID: Receipt]()
  private var grants = [UUID: Grant]()
  private var request: (UUID, NSAlert)?
  private var jobs = [UUID: AnalysisJob]()
  private let queue: OperationQueue = {
    let q = OperationQueue()
    q.maxConcurrentOperationCount = 2
    q.qualityOfService = .utility
    return q
  }()
  private var picker: (UUID, NSOpenPanel)?
  private var observer: Any?
  private var presenter: UUID?
  private var marking: UUID?
  private var original: (Visit, NavigationHistory)?
  private var revision = UUID().uuidString
  private var lastPrompt = Date.distantPast
  private(set) var problem: String?
  var running: Bool { listener != nil }
  var active: [(UUID, String)] {
    receipts.keys.map { ($0, "仅保留本次处理回执") }
      + grants.map { ($0.key, $0.value.root.name + ($0.value.names ? " · 含名称" : " · 仅统计")) }
  }
  init(_ w: Workspace) { workspace = w }
  @MainActor final class Grant {
    let root: Node
    let scan: UUID
    let scope = UUID().uuidString
    let names: Bool
    var selection = [Node]()
    var follows = false
    var display = false
    var annotate = false
    var propose = false
    var results = false
    var requests = [UUID: (args: [String: String], proposal: UUID)]()
    var nodes = [String: Node]()
    private var pages = [String: (Node, Int)]()
    init(root: Node, scan: UUID, names: Bool) {
      self.root = root
      self.scan = scan
      self.names = names
    }
    func reply(_ tool: String, _ args: Object, date: Date) -> Object {
      var node = root
      if let key = args["node"] as? String {
        guard let n = nodes[key] else { return Wire.error("OUT_OF_SCOPE") }
        node = n
      }
      var start = 0
      if let token = args["cursor"] as? String {
        guard let page = pages[token], args["node"] == nil || page.0 === node else {
          return Wire.error("INVALID_CURSOR")
        }
        (node, start) = page
      }
      func info(_ n: Node) -> Object {
        var obj: Object = [
          "kind": n.folder ? "folder" : "file", "bytes": n.size,
          "partial": n.incomplete || n.note != nil,
        ]
        if names { obj["name"] = n.name }
        if let note = n.note, names { obj["warning"] = note }
        if n.folder { obj["count"] = n.children.count }
        return obj
      }
      var output = info(node)
      output["overOneYearBytes"] = node.age.old
      output["unknownAgeBytes"] = node.age.unknown
      output["scopeID"] = scope
      output["scanID"] = scan.uuidString
      output["asOf"] = ISO8601DateFormatter().string(from: date)
      output["metric"] = "allocatedBytes"
      if tool == "orbit_children" {
        guard node.folder else { return Wire.error("NOT_DIRECTORY") }
        let end = min(start + (args["limit"] as? Int ?? 50), node.children.count)
        guard nodes.count + end - start <= 10000, pages.count < 500 else {
          return Wire.error("SESSION_LIMIT")
        }
        var rows = [Object]()
        for i in start..<end {
          let child = node.children[i]
          let id = UUID().uuidString
          nodes[id] = child
          var row = info(child)
          row["node"] = id
          rows.append(row)
        }
        output["items"] = rows
        if end < node.children.count {
          let next = UUID().uuidString
          pages[next] = (node, end)
          output["cursor"] = next
        }
      }
      return output
    }
  }
  func start() {
    guard listener == nil, workspace.enabled, Preferences.external else { return }
    let fd = orbit_listen()
    guard fd >= 0 else {
      problem = "无法打开本机连接，请检查是否已有另一个 Orbit 测试版 正在运行。"
      return
    }
    problem = nil
    _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setEventHandler { [weak self] in
      guard let self, self.listener?.handle == UInt(fd) else { return }
      let client = orbit_accept(fd)
      guard client >= 0 else { return }
      guard self.peers.count < 12 else {
        close(client)
        return
      }
      let id = UUID()
      self.peers[id] = client
      self.receive(client, id, verify: true)
    }
    source.setCancelHandler { [weak self] in
      close(fd)
      self?.start()  // A rapid off/on may have raced the asynchronous close.
    }
    listener = source
    source.resume()
    observer = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown, .swipe,
    ]) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.workspace.map.window,
          event.window?.attachedSheet == nil
        else { return }
        self.revision = UUID().uuidString
        if self.presenter != nil { self.takeOver() }
      }
      return event
    }
  }
  func stop() {
    if let observer {
      NSEvent.removeMonitor(observer)
      self.observer = nil
    }
    listener?.cancel()
    listener = nil
    problem = nil
    revokeAll()
  }
  func revokeAll() { for id in Array(peers.keys) { revoke(id) } }
  func revoke(_ id: UUID) {
    if presenter == id {
      takeOver()
      original = nil
    }
    if marking == id { clearMarks() }
    if picker?.0 == id {
      picker?.1.cancel(nil)
      picker = nil
    }
    if let job = jobs.removeValue(forKey: id) { cancel(job) }
    if let fd = peers.removeValue(forKey: id) { shutdown(fd, SHUT_RDWR) }
    if request?.0 == id, let alert = request?.1 {
      request = nil
      alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }
    workspace.suggestions.removeOwner(id)
    let hadReceipt = receipts.removeValue(forKey: id) != nil
    if grants.removeValue(forKey: id) != nil || hadReceipt {
      refreshBadge()
      workspace.record("共享已结束")
      workspace.settings.refreshIfVisible()
    }
  }
  // Each peer has exactly one read or write in flight. Only its completion closes the fd.
  private func receive(_ fd: Int32, _ id: UUID, verify: Bool = false) {
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let msg = (!verify || orbit_trusted(fd, 0) == 1) ? Wire.read(fd) : nil
      DispatchQueue.main.async { [weak self] in
        guard let self, self.peers[id] == fd, let msg, let key = msg["id"] as? String,
          UUID(uuidString: key) != nil,
          msg["version"] as? Int == Wire.version, msg.count == 4,
          let tool = msg["tool"] as? String, let args = msg["arguments"] as? Object,
          Wire.valid(tool, args)
        else {
          self?.revoke(id)
          close(fd)
          return
        }
        self.handle(id, tool, args) { result in
          guard self.peers[id] == fd else {
            close(fd)
            return
          }
          self.workspace.record(tool + " · " + (result["error"] as? String ?? "完成"))
          DispatchQueue.global(qos: .utility).async {
            let ok = Wire.send(fd, ["id": key, "result": result])
            DispatchQueue.main.async {
              if ok, self.peers[id] == fd, tool != "orbit_disconnect" {
                self.receive(fd, id)
              } else {
                self.revoke(id)
                close(fd)
              }
            }
          }
        }
      }
    }
  }
  private func handle(
    _ id: UUID, _ tool: String, _ args: Object, _ reply: @escaping (Object) -> Void
  ) {
    let map = workspace.map
    guard workspace.enabled, Preferences.external else { return reply(Wire.error("DISABLED")) }
    if tool == "orbit_disconnect" { return reply(["disconnected": true]) }
    if tool == "orbit_status" {
      return reply(["version": Wire.version, "authorized": grants[id] != nil])
    }
    if let receipt = receipts[id] {
      guard tool == "orbit_proposal_status", let key = args["proposalID"] as? String,
        let proposal = UUID(uuidString: key), let success = receipt.results[proposal]
      else { return reply(Wire.error("ACCESS_EXPIRED")) }
      if receipt.refresh == "pending" { return reply(["state": "refreshing"]) }
      return reply([
        "proposalID": key, "state": "closed", "outcome": success ? "completed" : "not_completed",
        "refresh": receipt.refresh,
      ])
    }
    if tool == "orbit_job" || tool == "orbit_cancel" {
      guard let job = jobs[id], job.id == args["jobID"] as? String else {
        return reply(Wire.error("UNKNOWN_JOB"))
      }
      if tool == "orbit_cancel" && job.state == "running" { cancel(job) }
      if let token = job.scanToken, job.state == "running" {
        guard map.token == token, map.scanning else {
          job.cancel()
          return reply(job.poll)
        }
        return reply([
          "state": "running", "jobID": job.id, "estimatedProgress": map.estimate ?? 0.0,
        ])
      }
      return reply(job.poll)
    }
    guard !map.panel.reviewing, !map.panel.cleaning, !map.scanning else {
      return reply(Wire.error("UI_BUSY"))
    }
    if tool == "orbit_scan" { return chooseScan(id, reply) }
    guard let date = workspace.completed, map.source != nil else {
      return reply(Wire.error("SCAN_REQUIRED"))
    }
    if let g = grants[id], workspace.scanID == g.scan {
      switch tool {
      case "orbit_propose", "orbit_withdraw", "orbit_proposal_status":
        return reply(proposal(id, g, tool, args))
      case "orbit_context", "orbit_selection": return reply(context(g, tool))
      case "orbit_find", "orbit_recent": return reply(analyze(id, g, args, date))
      case "orbit_present", "orbit_annotate", "orbit_clear_marks":
        return reply(display(id, g, tool, args))
      case "orbit_request_access":
        return reply([
          "authorized": true, "names": g.names, "scopeID": g.scope, "propose": g.propose,
          "results": g.results,
        ])
      default: return reply(g.reply(tool, args, date: date))
      }
    }
    guard map.recentScope == nil else { return reply(Wire.error("NEED_FULL_VIEW")) }
    guard tool == "orbit_request_access" else { return reply(Wire.error("ACCESS_REQUIRED")) }
    guard let window = map.window, window.attachedSheet == nil, request == nil,
      Date().timeIntervalSince(lastPrompt) > 1
    else { return reply(Wire.error("UI_BUSY")) }
    let root = map.realDirectory
    let scan = workspace.scanID
    guard !map.grouped, let path = map.diskURL(root)?.path else {
      return reply(Wire.error("INVALID_SCOPE"))
    }
    let alert = NSAlert()
    lastPrompt = Date()
    request = (id, alert)
    alert.messageText = "允许本机助手查看这个目录的扫描结果？"
    alert.informativeText =
      "\(path)\n\n包含整个目录树。上游助手身份未核实，数据可能发送到远端模型。仅限此连接，断开、重扫或撤权后失效。若不是你发起的请求，请拒绝。"
    let prefs = workspace.preferences
    let share = NSButton(checkboxWithTitle: "共享当前选择（仅限上述目录）", target: nil, action: nil)
    let follow = NSButton(checkboxWithTitle: "持续跟随新的选择", target: nil, action: nil)
    let show = NSButton(checkboxWithTitle: "允许导航和展示筛选", target: nil, action: nil)
    let marks = NSButton(checkboxWithTitle: "允许临时高亮和标注", target: nil, action: nil)
    let suggest = NSButton(checkboxWithTitle: "允许提交 AI 建议（匿名时仅限共享选区）", target: nil, action: nil)
    let results = NSButton(checkboxWithTitle: "允许回传本连接建议的处理结果与刷新状态", target: nil, action: nil)
    suggest.isEnabled = workspace.suggestions.enabled
    results.isEnabled = suggest.isEnabled
    let chosen = selectedNodes(root)
    share.isEnabled = !chosen.isEmpty
    follow.isEnabled = prefs.bool(forKey: "OrbitFollow")
    show.isEnabled = prefs.bool(forKey: "OrbitShow")
    marks.isEnabled = prefs.bool(forKey: "OrbitMarks")
    let options = NSStackView(views: [share, follow, show, marks, suggest, results])
    options.alignment = .leading
    options.orientation = .vertical
    options.frame = R(origin: .zero, size: options.fittingSize)
    alert.accessoryView = options
    alert.addButton(withTitle: "拒绝")
    alert.addButton(withTitle: "仅共享统计")
    if workspace.preferences.bool(forKey: "OrbitAllowNames") {
      alert.addButton(withTitle: "共享统计和名称")
    }
    alert.beginSheetModal(for: window) { response in
      if self.request?.0 == id { self.request = nil }
      guard response == .alertSecondButtonReturn || response == .alertThirdButtonReturn,
        self.peers[id] != nil, self.workspace.enabled, scan == self.workspace.scanID,
        root === map.realDirectory, !map.scanning, !map.panel.reviewing
      else { return reply(Wire.error("DENIED")) }
      let g = Grant(root: root, scan: scan, names: response == .alertThirdButtonReturn)
      g.selection = share.state == .on ? chosen : []
      g.follows = follow.isEnabled && follow.state == .on
      g.display = show.isEnabled && show.state == .on
      g.annotate = marks.isEnabled && marks.state == .on
      g.propose = suggest.isEnabled && suggest.state == .on && self.workspace.suggestions.enabled
      g.results = g.propose && results.state == .on
      self.grants[id] = g
      self.refreshBadge()
      self.workspace.settings.refreshIfVisible()
      reply([
        "scopeID": g.scope, "names": g.names, "authorized": true, "follow": g.follows,
        "display": g.display, "annotate": g.annotate, "propose": g.propose, "results": g.results,
      ])
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
      if self?.request?.0 == id { self?.revoke(id) }
    }
  }
}

extension Sharing {
  func scanCompleted() {
    let owner = jobs.first {
      $0.value.scanToken == workspace.map.token && $0.value.state == "running"
    }?.key
    for id in Array(peers.keys) {
      if receipts[id]?.refresh == "pending" {
        receipts[id]?.refresh = "complete"
      } else if id == owner {
        jobs[id]?.state = "complete"
        grants.removeValue(forKey: id)
        if presenter == id { takeOver() }
      } else {
        revoke(id)
      }
    }
    original = nil
    clearMarks()
    refreshBadge()
  }
  private func cancel(_ job: AnalysisJob) {
    if job.state == "running", job.scanToken == workspace.map.token { workspace.map.cancelScan() }
    job.cancel()
  }
  private func chooseScan(_ id: UUID, _ reply: @escaping (Object) -> Void) {
    let m = workspace.map
    guard let window = m.window, window.attachedSheet == nil, picker == nil, request == nil,
      m.panel.pending.entries.isEmpty, !m.panel.tally.hasItems, m.recentScope == nil,
      !m.recent.loading,
      Date().timeIntervalSince(lastPrompt) > 1
    else { return reply(Wire.error("UI_BUSY")) }
    lastPrompt = Date()
    let dialog = NSOpenPanel()
    dialog.canChooseDirectories = true
    dialog.canChooseFiles = false
    dialog.canCreateDirectories = false
    dialog.title = "助手请求扫描"
    dialog.message = "本机助手身份未核实。请选择要扫描的目录；成功后会替换当前视图，数据共享仍需再次授权。"
    dialog.prompt = "同意并扫描"
    picker = (id, dialog)
    dialog.beginSheetModal(for: window) { [self] r in
      picker = nil
      guard r == .OK, let url = dialog.url, peers[id] != nil, workspace.enabled, !m.scanning,
        !m.panel.reviewing,
        m.panel.pending.entries.isEmpty, !m.panel.tally.hasItems
      else { return reply(Wire.error("DENIED")) }
      jobs[id]?.cancel()
      let job = AnalysisJob()
      jobs[id] = job
      m.start(url)
      job.scanToken = m.token
      reply(job.poll)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 75) { [weak self] in
      if self?.picker?.0 == id { self?.picker?.1.cancel(nil) }
    }
  }
  private func selectedNodes(_ root: Node) -> [Node] {
    let m = workspace.map
    guard m.recentScope == nil, root.contains(m.realDirectory), !m.panel.reviewing else {
      return []
    }
    let t = m.panel.tally
    guard t.rows.count <= 200 else { return [] }
    let nodes =
      t.hasItems
      ? t.rows.compactMap(m.rankedNode) : [m.rankedNode(m.panel.rows.selectedRow)].compactMap { $0 }
    return nodes.filter { root.contains($0) && $0.groupStart == nil && !$0.summaryRow }
  }
  private func identify(_ n: Node, _ g: Grant) -> Object {
    var obj: Object = ["kind": n.folder ? "folder" : "file", "bytes": n.size]
    if g.names { obj["name"] = n.name }
    if g.nodes.count < 10000 {
      let key = UUID().uuidString
      g.nodes[key] = n
      obj["node"] = key
    }
    return obj
  }
  private func context(_ g: Grant, _ tool: String) -> Object {
    let m = workspace.map
    var obj: Object = ["revision": revision, "scanID": g.scan.uuidString, "scopeID": g.scope]
    if tool == "orbit_selection" {
      let snapshot = g.follows ? selectedNodes(g.root) : g.selection
      obj["items"] = snapshot.map { identify($0, g) }
      obj["bytes"] = snapshot.reduce(0) { $0 + $1.size }
      obj["following"] = g.follows
    } else if g.root.contains(m.recentScope ?? m.realDirectory) {
      obj["mode"] = m.recentMode.title
      obj["ranking"] = m.fileMode ? "files" : "level"
      obj["current"] = identify(m.recentScope ?? m.realDirectory, g)
      obj["loading"] = m.recent.loading
    }
    return obj
  }
  private func analyze(_ id: UUID, _ g: Grant, _ args: Object, _ date: Date) -> Object {
    guard jobs[id]?.state != "running" else { return Wire.error("JOB_BUSY") }
    let query = args["query"] as? String
    guard query == nil || g.names else { return Wire.error("NAMES_REQUIRED") }
    let filter = AnalysisJob.filter(args)
    let limit = args["limit"] as? Int ?? 50
    let minimum = args["minimum"] as? Int ?? 0
    guard let store = g.root.storage else { return Wire.error("SCAN_REQUIRED") }
    let snapshot = FrozenRoot(entry: g.root.entry, store: store, title: g.root.name)
    let job = AnalysisJob()
    jobs[id] = job
    job.op.addExecutionBlock { [weak self, weak job, weak g] in
      guard let job, !job.op.isCancelled else { return }
      let root = snapshot.makeNode()
      let projection: Node?
      if filter.mode == .all {
        projection = root
      } else {
        projection =
          RecentJournal(root: root, url: URL(fileURLWithPath: "/"), asOf: date)?.query(
            filter, task: job.op)?.root
      }
      let rows = projection.map {
        AnalysisJob.collect(
          root: $0, filter: filter, limit: limit, query: query, minimum: minimum, op: job.op)
      }
      DispatchQueue.main.async {
        guard let self, let g, self.grants[id] === g, self.jobs[id] === job, !job.op.isCancelled
        else { return }
        guard let (matches, more) = rows else {
          job.state = "failed"
          return
        }
        var items = [Object]()
        for row in matches {
          var value: Object = [
            filter.mode == .busy ? "fileCount" : "bytes": row.size,
            "kind": row.folder ? "folder" : "file",
          ]
          if g.names { value["name"] = row.name }
          if let count = row.count { value["smallCount"] = count }
          if let indices = row.indices {
            let item = indices.reduce(g.root) { $0.children[$1] }
            value = self.identify(item, g)
          }
          items.append(value)
        }
        job.state = "complete"
        job.result = [
          "jobID": job.id, "state": job.state, "items": items, "truncated": more,
          "scopeID": g.scope,
          "asOf": ISO8601DateFormatter().string(from: date), "partial": g.root.incomplete,
          "metric": filter.mode == .busy ? "changedFileCount" : "allocatedBytes",
          "note": filter.mode.hint,
        ]
      }
    }
    queue.addOperation(job.op)
    return job.poll
  }
  func refreshBadge() {
    let m = workspace.map
    m.agentBadge.isHidden = grants.isEmpty && receipts.isEmpty
    let text = presenter == nil ? "共享中 · \(active.count)" : "助手展示 · 接管"
    m.agentBadge.title = text
    m.agentBadge.toolTip = active.map { $0.1 }.joined(separator: "\n") + "\n点击管理共享或接管展示"
    m.footer.restore.isHidden = original == nil
    m.footer.needsLayout = true
  }
  func takeOver() {
    guard let id = presenter else { return }
    grants[id]?.display = false
    grants[id]?.annotate = false
    presenter = nil
    if workspace.map.recent.loading { workspace.map.recent.cancel() }
    clearMarks()
    refreshBadge()
  }
  func clearMarks() {
    marking = nil
    let m = workspace.map
    m.agentMark = nil
    m.agentNote = ""
    m.panel.retint()
    m.needsDisplay = true
  }
  func restorePresentation() {
    let m = workspace.map
    guard let (visit, history) = original, !m.panel.reviewing, !m.scanning,
      let target = visit.route.last
    else { return }
    takeOver()
    if m.recentScope != nil { m.recent.presentFilter(RecentFilter(mode: .all)) }
    if m.root.contains(target) {
      m.go(target, restoring: visit)
      m.history = history
      m.rankingControl.selectedSegment = visit.directoryMode
      m.changeRanking()
      let y = visit.directoryMode == 1 ? visit.fileY : visit.levelY
      m.panel.show(y)
    }
    original = nil
    refreshBadge()
  }
  private func display(_ id: UUID, _ g: Grant, _ tool: String, _ args: Object) -> Object {
    let m = workspace.map
    if tool == "orbit_clear_marks" {
      if marking == id { clearMarks() }
      return ["ok": true]
    }
    guard args["revision"] as? String == revision else { return Wire.error("STALE_VIEW") }
    guard presenter == nil || presenter == id else { return Wire.error("UI_BUSY") }
    guard m.divider?.chat == nil,m.window?.attachedSheet == nil, !m.recent.loading, !m.panel.tally.active, !m.grouped,
      g.root.contains(m.recentScope ?? m.realDirectory), m.panel.rows.selectedRow < 0
    else { return Wire.error("UI_BUSY") }
    let mark = tool == "orbit_annotate"
    guard mark ? g.annotate : g.display else { return Wire.error("PRESENTATION_NOT_GRANTED") }
    let target: Node
    if let key = args["node"] as? String {
      guard let node = g.nodes[key], g.root.contains(node) else {
        return Wire.error("OUT_OF_SCOPE")
      }
      target = node
    } else {
      target = g.root
    }
    if mark && m.recentScope != nil { return Wire.error("NEED_FULL_VIEW") }
    if presenter == nil { original = (m.visit(), m.history) }
    presenter = id
    if !mark {
      if m.recentScope != nil { m.recent.presentFilter(RecentFilter(mode: .all)) }
      m.go(target.folder ? target : target.parent)
      if let previous = original {
        m.history = previous.1
        if previous.0.route.last !== m.current { m.history.record(previous.0) }
      }
      if let ranking = args["ranking"] as? String {
        m.rankingControl.selectedSegment = ranking == "files" ? 1 : 0
        m.changeRanking()
      }
      if let mode = args["mode"] as? String, mode != "all" {
        m.recent.presentFilter(AnalysisJob.filter(args))
      }
    }
    clearMarks()
    if mark || !target.folder {
      marking = id
      m.agentMark = target
      m.agentNote = String((args["text"] as? String ?? "定位文件").prefix(200))
      m.footer.confirm("AI · " + m.agentNote)
      m.panel.retint()
      m.needsDisplay = true
    }
    revision = UUID().uuidString
    refreshBadge()
    return ["revision": revision, "loading": m.recent.loading]
  }
}

extension Sharing {
  func proposal(_ id: UUID, _ grant: Grant, _ tool: String, _ arguments: Object) -> Object {
    let inbox = workspace.suggestions
    guard grant.propose, inbox.enabled, grant.scan == workspace.scanID,
      let args = arguments as? [String: String]
    else { return Wire.error("PROPOSAL_NOT_GRANTED") }
    func status(_ pid: UUID) -> Object {
      let open = inbox.items.contains { $0.owner == id && $0.id == pid }
      return ["proposalID": pid.uuidString, "state": open ? "pending" : "closed"]
    }
    if tool != "orbit_propose" {
      guard let key = args["proposalID"], let pid = UUID(uuidString: key),
        grant.requests.values.contains(where: { $0.proposal == pid })
      else { return Wire.error("UNKNOWN_PROPOSAL") }
      if tool == "orbit_withdraw" { inbox.discard([pid]) }
      return status(pid)
    }
    guard let key = args["requestID"], let request = UUID(uuidString: key),
      let token = args["node"], let node = grant.nodes[token], grant.root.contains(node),
      let reason = args["reason"], let evidence = args["evidence"], let risk = args["risk"]
    else { return Wire.error("OUT_OF_SCOPE") }
    if let prior = grant.requests[request] {
      return prior.args == args ? status(prior.proposal) : Wire.error("REQUEST_CONFLICT")
    }
    let selected = grant.follows ? selectedNodes(grant.root) : grant.selection
    guard grant.names || selected.contains(where: { $0 === node }) else {
      return Wire.error("SELECTION_REQUIRED")
    }
    guard grant.requests.count < 200 else { return Wire.error("SESSION_LIMIT") }
    let item = Suggestion(
      owner: id, scan: grant.scan, node: node, reason: reason, evidence: evidence, risk: risk)
    guard inbox.add(item) else { return Wire.error("NOT_ELIGIBLE_OR_DUPLICATE") }
    grant.requests[request] = (args, item.id)
    return status(item.id)
  }
  // Retire scan authority before refreshing. The old connection can only poll its own receipts.
  func finishReview(_ list: PendingList, success: Set<ObjectIdentifier>) {
    var outcomes = [UUID: Bool]()
    for entry in list.entries where entry.checked {
      if let key = entry.proposal { outcomes[key] = success.contains(ObjectIdentifier(entry.node)) }
    }
    for id in Array(peers.keys) {
      guard let g = grants[id], g.results else {
        revoke(id)
        continue
      }
      let owned = Set(g.requests.values.map(\.proposal))
      let subset = outcomes.filter { owned.contains($0.key) }
      guard !subset.isEmpty else {
        revoke(id)
        continue
      }
      if let job = jobs.removeValue(forKey: id) { cancel(job) }
      grants.removeValue(forKey: id)
      receipts[id] = Receipt(results: subset)
    }
    workspace.suggestions.clear()
    original = nil
    refreshBadge()
    workspace.settings.refreshIfVisible()
  }
  func refreshFailed() {
    for id in Array(receipts.keys) where receipts[id]?.refresh == "pending" {
      receipts[id]?.refresh = "failed"
    }
  }
}
