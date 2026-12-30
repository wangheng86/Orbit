import Foundation

/// A location is a disjoint allocation, not necessarily the entire size of its anchor.
/// The route is valid only for the original scan. No Node or storage survives in the report.
struct ApplicationSpace: Sendable {
  enum Domain: String, CaseIterable, Sendable {
    case application = "应用与工具"
    case project = "项目与服务"
    case system = "系统数据"
    case personal = "个人目录"
    case unknown = "未归属"
  }
  struct Location: Sendable {
    let route: [Int]
    let path: String
    let info: AppAttribution
    let size: Int
    let folder: Bool
  }
  struct Product: Sendable {
    let name: String
    let shared: Bool
    let locations: [Location]
    let size: Int
    var domain: Domain = .application
    var groupID: String?
    var categories: [(AppAttribution.Category, Int)] {
      var totals = [AppAttribution.Category: Int]()
      for row in locations { totals[row.info.category, default: 0] += row.size }
      return totals.sorted { a, b in
        a.value == b.value ? a.key.rawValue < b.key.rawValue : a.value > b.value
      }.map { ($0.key, $0.value) }
    }
  }
  let products: [Product]
  let total: Int
  let assigned: Int
  let shared: Int
  var other: Int { total - assigned - shared }

  private enum Key: Hashable {
    case product(String)
    case shared
  }

  static func build(
    _ snapshot: FrozenRoot, source: String, index: AttributionIndex,
    home: String = NSHomeDirectory(), resolving: @Sendable () -> Void = {}
  ) async throws -> Self {
    try Task.checkCancellation()
    // The worker borrows the scan's immutable C records only during this synchronous pass.
    let segments = try withExtendedLifetime(snapshot.store) {
      try Walk(home: AttributionRequest.canonical(home)).read(snapshot.entry, source: source)
    }
    try Task.checkCancellation()
    resolving()
    var results = [AttributionRequest: AppAttribution]()
    var labels = [AttributionRequest: String]()
    var groups = [Key: [Location]]()
    var assigned = 0
    var shared = 0
    for row in segments where row.size > 0 {
      try Task.checkCancellation()
      let info: AppAttribution
      if case .known(let known) = row.request {
        info = known
      } else if let cached = results[row.request] {
        info = cached
      } else {
        info = try await index.resolve(row.request)
        if !info.products.isEmpty {
          labels[row.request] = await index.productLabel(for: row.request)
        }
        results[row.request] = info
      }
      guard let name = info.products.first, !name.isEmpty, info.basis != .name,
        info.basis != .ambiguous, info.basis != .unknown
      else { continue }
      let isShared = info.category == .shared || info.products.count > 1
      let key: Key = isShared ? .shared : .product(labels[row.request] ?? name)
      if isShared { shared += row.size } else { assigned += row.size }
      groups[key, default: []].append(
        Location(route: row.route, path: row.path, info: info, size: row.size, folder: row.folder))
    }
    var products = [Product]()
    for (key, rows) in groups {
      try Task.checkCancellation()
      let name: String
      switch key {
      case .shared: name = "共享容器"
      case .product(let product): name = product
      }
      let sorted = rows.sorted { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }
      products.append(
        Product(
          name: name, shared: key == .shared, locations: sorted,
          size: rows.reduce(0) { $0 + $1.size }))
    }
    products.sort { $0.size == $1.size ? $0.name < $1.name : $0.size > $1.size }
    return Self(
      products: products, total: Int(snapshot.entry.size), assigned: assigned, shared: shared)
  }
}

private final class Segment {
  let path: String
  let route: [Int]
  let request: AttributionRequest
  let folder: Bool
  var size = 0
  init(_ path: String, _ route: [Int], _ request: AttributionRequest, folder: Bool) {
    self.path = path.isEmpty ? "/" : path
    self.route = route
    self.request = request
    self.folder = folder
  }
}

/// Run on a worker only. Inherit path rules within a branch, testing exceptions at boundaries.
/// Only positive, present leaves contribute bytes. Hard links are already deduplicated by Orbit.
private final class Walk {
  private struct Frame {
    let entry: OrbitEntry
    let path: String
    let segment: Segment?
    let checkFolders: Bool
    let checkFiles: Bool
    let docker: Bool
    let guardFiles: Bool
    var next = 0
  }
  let home: String
  private var route = [Int]()
  private var segments = [Segment]()
  init(home: String) { self.home = home }

  private func start(_ query: AttributionRequest, _ path: String, folder: Bool) -> Segment {
    let row = Segment(path, route, query, folder: folder)
    segments.append(row)
    return row
  }

  private func directory(_ entry: OrbitEntry, path: String, name: String, parent: Frame?) -> Frame {
    let refine = parent?.checkFolders ?? true
    var segment = parent?.segment
    var checkFolders = false
    var checkFiles = false
    if refine {
      if path == home || home.hasPrefix(path + "/") {
        checkFolders = true
      } else {
        let relative =
          path.hasPrefix(home + "/")
          ? String(path.dropFirst(home.count + 1)) : String(path.dropFirst())
        (checkFolders, checkFiles) = DataKnowledge.refinements(below: relative)
      }
    }
    if refine || name.hasSuffix(".app") || DataKnowledge.isLibraryPackage(name) {
      if let q = AttributionRequest.make(path: path, folder: true, home: home) {
        // Keep an app package together, even if it bundles helpers.
        let samePackage: Bool
        if case .package(let oldPath, _) = segment?.request, case .package(let newPath, _) = q {
          samePackage = oldPath == newPath
        } else {
          samePackage = false
        }
        if !samePackage && q != segment?.request {
          segment = start(q, path, folder: true)
        }
      }
    }
    var projects = segment == nil
    if case .known(let info) = segment?.request { projects = info.basis == .structure }
    if projects, let marker = ProjectAttribution.match(name, entry: entry, parent: parent?.entry) {
      let q = AttributionRequest.known(marker)
      if q != segment?.request { segment = start(q, path, folder: true) }
    }
    var guardFiles = false
    var docker = false
    if case .known(let info) = segment?.request {
      guardFiles = info.recovery == .download || info.recovery == .rebuild
    }
    if case .library("com.docker.docker", _, true) = segment?.request { docker = true }
    return Frame(
      entry: entry, path: path, segment: segment, checkFolders: checkFolders,
      checkFiles: checkFiles,
      docker: docker, guardFiles: guardFiles)
  }

  private func file(_ entry: OrbitEntry, index: Int, parent: Frame) {
    let size = Int(entry.size)
    let row = parent.segment
    if parent.checkFiles || (parent.docker && strcmp(entry.name, "Docker.raw") == 0)
      || (parent.guardFiles && strchr(entry.name, 46) != nil)
    {
      let name = String(
        decodingCString: UnsafeRawPointer(entry.name!).assumingMemoryBound(to: UInt8.self),
        as: UTF8.self)
      let query: AttributionRequest?
      if parent.checkFiles || parent.docker {
        query = AttributionRequest.make(path: parent.path + "/" + name, folder: false, home: home)
      } else if case .known(let info) = row?.request {
        query = .known(info.protectingFile(name))
      } else {
        query = nil
      }
      if let query, query != row?.request {
        route.append(index)
        start(query, parent.path + "/" + name, folder: false).size = size
        route.removeLast()
        return
      }
    }
    row?.size += size
  }

  func read(_ root: OrbitEntry, source: String) throws -> [Segment] {
    let base =
      source == "/System/Volumes/Data" || source == "/" ? "" : AttributionRequest.canonical(source)
    var stack = [
      directory(root, path: base, name: String(base.split(separator: "/").last ?? ""), parent: nil)
    ]
    var visits = 0
    while let parent = stack.last {
      let i = parent.next
      guard let dir = parent.entry.directory?.pointee, let items = dir.items, i < Int(dir.count)
      else {
        stack.removeLast()
        if !route.isEmpty { route.removeLast() }
        continue
      }
      stack[stack.count - 1].next += 1
      visits += 1
      if visits & 2047 == 0 { try Task.checkCancellation() }
      let child = items[i]
      guard child.size > 0 else { continue }
      if child.folder == 0 {
        if child.note == 0 && child.dataless == 0 { file(child, index: i, parent: parent) }
      } else {
        let name = String(
          decodingCString: UnsafeRawPointer(child.name!).assumingMemoryBound(to: UInt8.self),
          as: UTF8.self)
        route.append(i)
        stack.append(directory(child, path: parent.path + "/" + name, name: name, parent: parent))
      }
    }
    return segments
  }
}
