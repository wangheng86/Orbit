import Foundation

struct ProjectBinding: Codable, Sendable, Equatable {
  let name: String
  let groupID: String
  let application: Bool
  let fileID: UInt64
  let created: UInt32
  func matches(_ entry: OrbitEntry) -> Bool {
    entry.folder != 0 && entry.fileID != 0 && entry.fileID == fileID && entry.created == created
  }
  var evidence: ProjectEvidence {
    ProjectEvidence(
      id: groupID, name: name, basis: .manual, reason: "用户指定的目录关联",
      domain: application ? .application : .project)
  }
}

/// P3's package/identifier/rule assignments are the baseline. This second pass is only
/// requested from the explicit overview. Nothing is added to the scanner's entry layout.
struct ProjectSpace: Sendable {
  typealias Product = ApplicationSpace.Product
  typealias Domain = ApplicationSpace.Domain
  let products: [Product]
  let total: Int
  let totals: [Domain: Int]
  let shared: Int
  let manual: Int
  let byTypeOnly: Int
  let associations: [String: ProjectEvidence]
  let boundaries: [String: AppAttribution]
  var other: Int { totals[.unknown, default: 0] }
  var assigned: Int { totals[.application, default: 0] - shared + totals[.project, default: 0] }

  static func build(
    _ snapshot: FrozenRoot, source: String, index: AttributionIndex,
    home: String = NSHomeDirectory(), bindings: [String: ProjectBinding] = [:],
    readServices: Bool = true,
    resolving: @Sendable () -> Void = {}
  ) async throws -> Self {
    let apps = try await ApplicationSpace.build(
      snapshot, source: source, index: index, home: home, resolving: resolving)
    return try extend(
      apps, snapshot: snapshot, source: source, home: home, bindings: bindings,
      readServices: readServices)
  }

  static func extend(
    _ original: ApplicationSpace, snapshot: FrozenRoot, source: String,
    home: String = NSHomeDirectory(), bindings: [String: ProjectBinding] = [:],
    readServices: Bool = true
  ) throws -> Self {
    let base =
      source == "/" || source == "/System/Volumes/Data" ? "" : AttributionRequest.canonical(source)
    let user = AttributionRequest.canonical(home)
    return try withExtendedLifetime(snapshot.store) {
      try Task.checkCancellation()
      let services =
        readServices ? try ServiceEvidence.catalog(snapshot.entry, base: base, home: user) : [:]
      let walk = ProjectWalk(original, home: user, bindings: bindings, services: services)
      return try walk.run(snapshot.entry, base: base)
    }
  }

  func association(at path: String) -> ProjectEvidence? {
    var key = AttributionRequest.canonical(path)
    while key.count > 1 {
      if let owner = associations[key] { return owner }
      if let limit = boundaries[key],
        limit.basis != .workspace && limit.basis != .deployment
          && limit.basis != .manual && limit.basis != .service
      {
        return nil
      }
      key = (key as NSString).deletingLastPathComponent
    }
    return nil
  }

  static func type(forFile name: String) -> AppAttribution.Category? {
    guard let dot = name.lastIndex(of: ".") else { return nil }
    switch name[name.index(after: dot)...].lowercased() {
    case "db", "sqlite", "sqlite3", "duckdb", "sqlite-wal", "sqlite3-wal", "db-wal", "mdb", "db3":
      return .dbFile
    case "parquet", "arrow", "feather", "npz", "tfrecord", "tfrecords", "jsonl", "ndjson", "npy":
      return .dataset
    case "safetensors", "gguf", "onnx", "ckpt", "mlmodel", "tflite", "pth", "pt": return .models
    case "log": return .logs
    case "tar", "gz", "tgz", "zip", "7z", "rar", "bak", "xcarchive": return .archive
    case "p12", "pem", "kdbx", "pfx", "key", "env": return .credentials
    default: return nil
    }
  }
}

private final class ProjectWalk {
  typealias Domain = ApplicationSpace.Domain
  typealias Category = AppAttribution.Category
  typealias Location = ApplicationSpace.Location
  private struct Key: Hashable {
    let domain: Domain
    let id: String
  }
  private struct Owner {
    let key: Key
    let name: String
    var shared = false
    init(_ domain: Domain, _ id: String, _ name: String, shared: Bool = false) {
      key = Key(domain: domain, id: id)
      self.name = name
      self.shared = shared
    }
    init(_ evidence: ProjectEvidence) { self.init(evidence.domain, evidence.id, evidence.name) }
  }
  /// Amounts stay at the smallest rule boundary, split by purpose. Only these
  /// anchors retain a path and indices; ordinary files do not allocate UI Nodes.
  private final class Anchor {
    let owner: Owner
    let info: AppAttribution
    let path: String
    let route: [Int]
    let folder: Bool
    let inspect: Bool
    var amount = 0
    var types = [Category: Int]()
    init(
      _ owner: Owner, _ info: AppAttribution, _ path: String, _ route: [Int], folder: Bool = true,
      inspect: Bool = false
    ) {
      self.owner = owner
      self.info = info
      self.path = path.isEmpty ? "/" : path
      self.route = route
      self.folder = folder
      self.inspect = inspect
    }
    func add(_ entry: OrbitEntry) {
      if inspect, strchr(entry.name, 46) != nil,
        let category = ProjectSpace.type(forFile: String(cString: entry.name)),
        category != info.category, !(category == .archive && info.category == .backup)
      {
        types[category, default: 0] += Int(entry.size)
      } else {
        amount += Int(entry.size)
      }
    }
  }
  private struct Frame {
    let entry: OrbitEntry
    let path: String
    let anchor: Anchor
    let project: ProjectEvidence?
    let pinned: Bool
    let canDetect: Bool
    let specialFiles: Bool
    var next = 0
  }
  private let home: String
  private let bindings: [String: ProjectBinding]
  private let services: [String: ProjectEvidence]
  private var baseline = [String: (Owner, Location)]()
  private var fileParents = Set<String>()
  private var anchors = [Anchor]()
  private var overrideParents = Set<String>()
  private var route = [Int]()
  private var associations = [String: ProjectEvidence]()
  private let broad: Set<String>
  private let personal: Set<String>

  init(
    _ original: ApplicationSpace, home: String, bindings: [String: ProjectBinding],
    services: [String: ProjectEvidence]
  ) {
    self.home = home
    self.bindings = bindings
    self.services = services
    broad = Set(
      ["", "/Users", "/opt", "/Library", "/private", "/private/var", "/System", home]
        + [
          "/Library", "/Library/Application Support", "/Library/Containers", "/Library/Caches",
          "/Library/Group Containers", "/.local", "/.local/share", "/.local/opt", "/Applications",
          "/.config", "/.cache",
        ].map { home + $0 })
    personal = Set(
      ["Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures"].map { home + "/" + $0 })
    for path in Array(bindings.keys) + Array(services.keys) {
      var key = path
      while key.count > 1 {
        key = (key as NSString).deletingLastPathComponent
        if !overrideParents.insert(key).inserted { break }
      }
    }
    for p in original.products {
      let owner = Owner(
        .application, p.shared ? "shared" : "app/" + p.name, p.name, shared: p.shared)
      for row in p.locations {
        baseline[row.path] = (owner, row)
        if !row.folder { fileParents.insert((row.path as NSString).deletingLastPathComponent) }
      }
    }
  }

  private func start(
    _ owner: Owner, _ info: AppAttribution, _ path: String, folder: Bool = true,
    inspect: Bool = false
  ) -> Anchor {
    let a = Anchor(owner, info, path, route, folder: folder, inspect: inspect)
    anchors.append(a)
    return a
  }

  private func placement(_ path: String, _ name: String) -> Anchor {
    if let root = personal.first(where: { path == $0 || path.hasPrefix($0 + "/") }) {
      let folder = (root as NSString).lastPathComponent
      return start(
        Owner(.personal, root, folder),
        .init(products: [folder], category: .personal, basis: .placement), path, inspect: true)
    }
    if let root = ["/System/Library", "/private/var/vm"].first(where: {
      path == $0 || path.hasPrefix($0 + "/")
    }) {
      let label = root == "/System/Library" ? "系统资源" : "虚拟内存"
      return start(
        Owner(.system, root, label), .init(products: [label], category: .system, basis: .placement),
        path)
    }
    let title = name.isEmpty ? "扫描根目录" : ProjectEvidence.clean(name)
    return start(
      Owner(.unknown, path, title), .init(products: [], category: .unclassified, basis: .unknown),
      path, inspect: true)
  }

  private func subcategory(_ name: String) -> Category? {
    switch name.lowercased() {
    case "data", "storage", "state", "shared": return .project
    case "releases", "deployments", "versions": return .release
    case "datasets", "training_data", "training-data": return .dataset
    case "models", "checkpoints": return .models
    case "logs": return .logs
    case "archives", "backups", "backup": return .backup
    case "cache", "caches": return .cache
    case "credentials", "secrets": return .credentials
    default: return nil
    }
  }

  private func frame(_ entry: OrbitEntry, _ path: String, _ name: String, _ parent: Frame?) -> Frame
  {
    var project = parent?.project
    var pinned = parent?.pinned ?? false
    var anchor = parent?.anchor
    let known = baseline[path]
    let shared = known?.0.shared == true || anchor?.owner.shared == true
    let structure = known?.1.info.basis == .structure
    var detect = parent?.canDetect ?? true
    if ProjectEvidence.stopsDiscovery(name) { detect = false }
    if let rule = bindings[path], rule.matches(entry), !shared {
      project = rule.evidence
      pinned = true
    } else if shared || (known != nil && !structure && !pinned) {
      project = nil
    } else if !pinned {
      if let service = services[path] {
        project = service
      } else if detect && project == nil && known == nil && !broad.contains(path)
        && ProjectEvidence.eligible(path, home: home)
      {
        project = ProjectEvidence.detect(entry, path: path, name: name)
      }
    }
    if known != nil || shared { detect = false }
    if let project, !shared {
      let newRoot =
        parent?.project?.id != project.id || parent?.project?.basis != project.basis
        || services[path] != nil
      // Keep a stronger P3 classification through its subtree. For example
      // .git/logs belongs to the protected repository, not the service log bucket.
      let sub = parent?.anchor.inspect == true ? subcategory(name) : nil
      if newRoot || known != nil || sub != nil {
        let original = known?.1.info
        let cat =
          original?.category
          ?? (newRoot ? project.defaultCategory : (sub ?? project.defaultCategory))
        let info = AppAttribution(
          products: [project.name], category: cat, basis: project.basis, hint: original?.recovery,
          evidence: project.reason)
        anchor = start(Owner(project), info, path, inspect: original == nil)
        if newRoot { associations[path] = project }
      }
    } else if let (owner, row) = known {
      anchor = start(owner, row.info, path)
    } else if parent == nil || broad.contains(parent!.path)
      || (route.count == 1 && anchor?.owner.key.domain == .unknown)
      || path == "/System/Library"
      || path == "/private/var/vm"
    {
      anchor = placement(path, name)
    }
    return Frame(
      entry: entry, path: path, anchor: anchor!, project: project, pinned: pinned,
      canDetect: detect,
      specialFiles: fileParents.contains(path))
  }

  func run(_ root: OrbitEntry, base: String) throws -> ProjectSpace {
    var stack = [frame(root, base, (base as NSString).lastPathComponent, nil)]
    var visited = 0
    while let parent = stack.last {
      let i = parent.next
      guard let dir = parent.entry.directory?.pointee, let items = dir.items, i < Int(dir.count)
      else {
        stack.removeLast()
        if !route.isEmpty { route.removeLast() }
        continue
      }
      stack[stack.count - 1].next += 1
      visited += 1
      if visited & 2047 == 0 { try Task.checkCancellation() }
      let child = items[i]
      guard child.size > 0 else { continue }
      if child.folder != 0 {
        let name = String(
          decodingCString: UnsafeRawPointer(child.name!).assumingMemoryBound(to: UInt8.self),
          as: UTF8.self)
        route.append(i)
        let path = parent.path + "/" + name
        let next = frame(child, path, name, parent)
        // A P3 row owning the full subtree cannot contain a second, disjoint P3 row.
        // Retain it without re-enumerating packages that have no overrides below.
        if next.project == nil, baseline[path]?.1.size == Int(child.size),
          !overrideParents.contains(path)
        {
          next.anchor.amount = Int(child.size)
          route.removeLast()
        } else {
          stack.append(next)
        }
      } else if parent.specialFiles {
        let path = parent.path + "/" + String(cString: child.name)
        if let (owner, row) = baseline[path] {
          route.append(i)
          if let p = parent.project, parent.pinned || row.info.basis == .structure {
            let info = AppAttribution(
              products: [p.name], category: row.info.category, basis: p.basis,
              hint: row.info.recovery, evidence: p.reason)
            start(Owner(p), info, path, folder: false).amount = Int(child.size)
          } else {
            start(owner, row.info, path, folder: false).amount = Int(child.size)
          }
          route.removeLast()
        } else {
          parent.anchor.add(child)
        }
      } else {
        parent.anchor.add(child)
      }
    }
    try Task.checkCancellation()
    return try collect(total: Int(root.size))
  }

  private func collect(total: Int) throws -> ProjectSpace {
    var groups = [Key: [Location]]()
    var owners = [Key: Owner]()
    var totals = [Domain: Int]()
    var shared = 0
    var manual = 0
    var typed = 0
    var boundaries = [String: AppAttribution]()
    for a in anchors {
      boundaries[a.path] = a.info
      try Task.checkCancellation()
      func append(_ value: Int, _ info: AppAttribution) {
        guard value > 0 else { return }
        let key = a.owner.key
        owners[key] = a.owner
        groups[key, default: []].append(
          Location(route: a.route, path: a.path, info: info, size: value, folder: a.folder))
        totals[key.domain, default: 0] += value
        if a.owner.shared { shared += value }
        if info.basis == .manual { manual += value }
        if info.basis == .format { typed += value }
      }
      append(a.amount, a.info)
      for (category, size) in a.types {
        let info = AppAttribution(
          products: a.info.products, category: category,
          basis: a.owner.key.domain == .unknown ? .format : a.info.basis,
          evidence: [a.info.evidence, "按文件后缀分项"].compactMap { $0 }.joined(separator: " · "))
        append(size, info)
      }
    }
    guard totals.values.reduce(0, +) == total else { throw CocoaError(.fileReadCorruptFile) }
    var products = [ApplicationSpace.Product]()
    for (key, rows) in groups {
      let owner = owners[key]!
      let sorted = rows.sorted {
        if $0.size != $1.size { return $0.size > $1.size }
        if $0.path != $1.path { return $0.path < $1.path }
        return $0.info.category.rawValue < $1.info.category.rawValue
      }
      products.append(
        .init(
          name: owner.name, shared: owner.shared, locations: sorted,
          size: rows.reduce(0) { $0 + $1.size }, domain: key.domain, groupID: key.id))
    }
    products.sort {
      $0.size == $1.size ? ($0.groupID ?? "") < ($1.groupID ?? "") : $0.size > $1.size
    }
    return ProjectSpace(
      products: products, total: total, totals: totals, shared: shared, manual: manual,
      byTypeOnly: typed, associations: associations, boundaries: boundaries)
  }
}
