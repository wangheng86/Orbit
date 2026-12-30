import Darwin
import Foundation
import Security

struct IndexedApplication: Sendable {
  let path: String
  let identifier: String
  let name: String
  let component: Bool

  struct Claims: Sendable {
    let sandbox: Bool
    let groups: [String]
    static let none = Claims(sandbox: false, groups: [])
  }

  // Only inspect installed code, never open the user's data at the hovered path.
  // Verify the native code and identifier for relevant declarations only. This
  // is not a trust assessment or a check of the system's private ownership records.
  func claims() -> Claims {
    var code: SecStaticCode?
    var info: CFDictionary?
    guard
      SecStaticCodeCreateWithPath(URL(fileURLWithPath: path, isDirectory: true) as CFURL, [], &code)
        == errSecSuccess,
      let code,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        == errSecSuccess,
      let dict = info as? [String: Any],
      dict[kSecCodeInfoIdentifier as String] as? String == identifier,
      let ent = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
    else { return .none }
    let claims = Claims(
      sandbox: ent["com.apple.security.app-sandbox"] as? Bool ?? false,
      groups: ent["com.apple.security.application-groups"] as? [String] ?? [])
    guard claims.sandbox || !claims.groups.isEmpty else { return .none }
    let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources).union(.noNetworkAccess)
    return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess ? claims : .none
  }

  static func installed(limited: Bool) throws -> [IndexedApplication] {
    var entries = [IndexedApplication]()
    var roots = [
      "/Applications", "/System/Applications", "/System/Applications/Utilities",
      "/System/Library/CoreServices", "/System/Library/CoreServices/Applications",
      "/System/Library/ExtensionKit/Extensions",
    ]
    if !limited { roots.append(NSHomeDirectory() + "/Applications") }
    func localDirectory(_ path: String) -> Bool {
      var s = stat()
      return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR
        && s.st_flags & UInt32(SF_DATALESS) == 0
    }
    func list(_ root: String, component: Bool = false, descend: Bool = false) throws {
      try Task.checkCancellation()
      guard localDirectory(root),
        let children = try? FileManager.default.contentsOfDirectory(atPath: root)
      else { return }
      for name in children where !name.hasPrefix(".") {
        try Task.checkCancellation()
        let path = root + "/" + name
        guard localDirectory(path) else { continue }
        guard name.hasSuffix(".app") || name.hasSuffix(".xpc") || name.hasSuffix(".appex") else {
          if descend { try list(path) }
          continue
        }
        let child = component || !name.hasSuffix(".app")
        let item: IndexedApplication? = autoreleasepool {
          let url = URL(fileURLWithPath: path, isDirectory: true)
          guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else { return nil }
          let display = url.deletingPathExtension().lastPathComponent.components(
            separatedBy: .controlCharacters
          ).joined(separator: " ")
          return IndexedApplication(
            path: AttributionRequest.canonical(path), identifier: id, name: display,
            component: child)
        }
        if let item { entries.append(item) }
        if !child && localDirectory(path + "/Contents") {
          for sub in ["PlugIns", "Extensions", "Helpers", "XPCServices"] {
            try list(path + "/Contents/" + sub, component: true)
          }
          if localDirectory(path + "/Contents/Library") {
            try list(path + "/Contents/Library/LoginItems", component: true)
          }
        }
      }
    }
    for root in roots { try list(root, descend: root == "/Applications") }
    return entries
  }
}

/// Owned by a card or an explicitly opened overview for one scan. No node or scan storage
/// crosses actors. Signature reads can resume after cancellation.
actor AttributionIndex {
  typealias Application = IndexedApplication
  private let load: @Sendable () throws -> [Application]
  private let read: @Sendable (Application) -> Application.Claims
  private var entries: [Application]?
  private var paths = [String: Application]()
  private var ids = [String: [Application]]()
  private var names = [String: [Application]]()
  private var signatures = [String: Application.Claims]()
  private var groups: [String: Set<String>]?
  private var results = [AttributionRequest: AppAttribution]()

  init(limited: Bool) {
    load = { try Application.installed(limited: limited) }
    read = { $0.claims() }
  }
  init(
    load: @escaping @Sendable () throws -> [Application],
    read: @escaping @Sendable (Application) -> Application.Claims
  ) {
    self.load = load
    self.read = read
  }
  private func claims(_ app: Application) throws -> Application.Claims {
    try Task.checkCancellation()
    if let hit = signatures[app.path] { return hit }
    let value = autoreleasepool { read(app) }
    signatures[app.path] = value
    return value
  }
  private func sharedNames(_ id: String) throws -> [String] {
    if groups == nil {
      var table = [String: Set<String>]()
      for app in entries ?? [] {
        for key in try claims(app).groups { table[key, default: []].insert(app.name) }
      }
      groups = table
    }
    return groups?[id]?.sorted() ?? []
  }
  /// Only merge an identified helper when its actual enclosing app is in this catalog.
  /// Never infer containment from a shared identifier prefix or a similar app name.
  func productLabel(for query: AttributionRequest) -> String? {
    let match: Application?
    switch query {
    case .library(let id, _, _):
      guard let candidates = ids[id], candidates.count == 1 else { return nil }
      match = candidates.first
    case .package(let path, _): match = paths[path]
    default: return nil
    }
    guard var item = match else { return nil }
    if item.component, let boundary = item.path.range(of: ".app/Contents/") {
      let parent = String(item.path[..<boundary.lowerBound]) + ".app"
      if let host = paths[parent], !host.component { item = host }
    }
    if names[item.name]?.contains(where: { $0.identifier != item.identifier }) == true {
      return item.name + " · " + item.identifier
    }
    return item.name
  }
  func resolve(_ query: AttributionRequest) throws -> AppAttribution {
    try Task.checkCancellation()
    if case .known(let known) = query { return known }
    if let cached = results[query] { return cached }
    if entries == nil {
      let catalog = try load()
      try Task.checkCancellation()
      for item in catalog {
        paths[item.path] = item
        ids[item.identifier, default: []].append(item)
        if !item.component { names[item.name, default: []].append(item) }
      }
      entries = catalog
    }
    let category = query.initial.category
    var result = AppAttribution(products: [], category: category, basis: .unknown)
    switch query {
    case .known(let value): return value
    case .package(let path, _):
      if let app = paths[path] {
        result = .init(
          products: [app.name], category: category, basis: .package, component: app.component)
      }
    case .group(let key):
      let matches = try sharedNames(key)
      if !matches.isEmpty { result = .init(products: matches, category: .shared, basis: .group) }
    case .library(let key, _, let sandbox):
      if let exact = ids[key] {
        if exact.count == 1, let app = exact.first {
          let declared = sandbox ? try claims(app).sandbox : false
          result = .init(
            products: [app.name], category: category, basis: declared ? .sandbox : .identifier,
            component: app.component)
        } else {
          result = .init(products: [], category: category, basis: .ambiguous)
        }
      } else if !sandbox, let candidates = names[key] {
        result =
          candidates.count == 1
          ? .init(products: [key], category: category, basis: .name)
          : .init(products: [], category: category, basis: .ambiguous)
      }
    }
    if results.count >= 512 { results.removeAll(keepingCapacity: true) }
    results[query] = result
    return result
  }
}
