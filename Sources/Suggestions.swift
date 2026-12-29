import AppKit

// Proposals never own checkmarks. Only the local review action can create a pending entry.
struct Suggestion {
  let id = UUID()
  let owner: UUID?
  let scan: UUID
  let node: Node
  let reason: String
  let evidence: String
  let risk: String
  var source: String { owner.map { "本机连接 · " + $0.uuidString.prefix(6) } ?? "应用内问答" }
  var impact: String { (node.folder ? "整个文件夹及所有内容" : "单个文件") + " · " + bytes(node.size) }
  func details(in map: MapView?) -> String {
    let raw = map?.diskURL(node)?.path ?? node.path.map(\.name).joined(separator: "/")
    let path = String(raw.debugDescription.dropFirst().dropLast())
    return [path, impact, source, "理由  " + reason, "依据  " + evidence, "风险  " + risk].joined(
      separator: "\n")
  }

  static func eligible(_ n: Node, root: Node) -> Bool {
    n !== root && n.path.first === root && n.storage != nil && n.storage === root.storage
      && root.storage?.original == nil && n.groupStart == nil && !n.summaryRow && !n.directoryReport
      && n.entry.fileID != 0 && !n.incomplete && n.entry.dataless == 0 && n.note == nil
  }
}

extension PendingList {
  func conflict(_ node: Node) -> String? {
    if contains(node) { return "已在人工列表" }
    if entries.contains(where: { $0.node.contains(node) }) { return "已被人工列表中的目录覆盖" }
    if entries.contains(where: { node.contains($0.node) }) { return "与人工子项冲突，请先单独处理子项" }
    return nil
  }
}

@MainActor final class SuggestionInbox {
  unowned let workspace: Workspace
  init(_ w: Workspace) { workspace = w }
  private(set) var items = [Suggestion]()
  var enabled: Bool { workspace.enabled && workspace.preferences.bool(forKey: "OrbitSuggest") }
  func add(_ item: Suggestion) -> Bool {
    let m = workspace.map
    guard enabled, !m.panel.reviewing, !m.panel.cleaning, !m.scanning,
      workspace.scanID == item.scan,
      let root = (m.recentScope ?? m.root).path.first, Suggestion.eligible(item.node, root: root),
      items.filter({ $0.owner == item.owner }).count < 50,
      !items.contains(where: { $0.owner == item.owner && $0.node === item.node })
    else { return false }
    items.append(item)
    changed()
    return true
  }
  func discard(_ ids: Set<UUID>) {
    guard !ids.isEmpty else { return }
    items.removeAll { ids.contains($0.id) }
    changed()
  }
  func clear() { discard(Set(items.map(\.id))) }
  func removeOwner(_ owner: UUID) { discard(Set(items.filter { $0.owner == owner }.map(\.id))) }
  private func changed() {
    let p = workspace.map.panel
    p.tray.update(p.pending.entries.count, p.pending.amount)
    if p.reviewing { p.review.refreshSuggestions() }
    workspace.settings.refreshIfVisible()
  }
  // The list version ties the native preview to the exact set of conflicts reviewed.
  func adopt(_ ids: Set<UUID>, version: UUID) async throws {
    let m = workspace.map
    let p = m.panel
    let chosen = items.filter { ids.contains($0.id) }
    guard enabled, !ids.isEmpty, chosen.count == ids.count, p.reviewing, !p.cleaning, !m.scanning,
      p.review.showingSuggestions, p.pending.version == version, m.recentScope == nil,
      let source = m.source
    else { throw ConnectError("建议或列表已变化，请重新核对。") }
    let session = p.review.reviewSession
    var next = p.pending
    try next.adopt(chosen)
    var targets = [CleanupTarget]()
    for s in chosen {
      guard s.scan == workspace.scanID, Suggestion.eligible(s.node, root: m.root) else {
        throw CleanupTarget.Rejection.changed
      }
      targets.append(try CleanupTarget(s.node, root: m.root, source: source))
    }
    // Directory checks may walk a large tree. No UI state crosses to this worker.
    try await Task.detached(priority: .userInitiated) { [targets] in
      for target in targets { try target.verifyIdentity() }
    }.value
    guard !Task.isCancelled, enabled, p.reviewing, p.review.showingSuggestions,
      !p.cleaning, !m.scanning, p.review.reviewSession == session, m.recentScope == nil,
      p.pending.version == version, ids.isSubset(of: Set(items.map(\.id))),
      chosen.allSatisfy({ $0.scan == workspace.scanID })
    else { throw ConnectError("审阅或建议已变化，未采纳。") }
    p.pending = next
    discard(ids)
    p.refreshPending()
  }
}
