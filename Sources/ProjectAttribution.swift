import Foundation

/// Recognize a few layouts only with a second marker in the SAME scan.
/// Never stat a live project, read file contents, or materialize children to answer a hover.
enum ProjectAttribution {
  static func match(_ name: String, entry: OrbitEntry, parent: OrbitEntry?) -> AppAttribution? {
    guard entry.folder != 0, entry.note == 0 else { return nil }
    func has(_ dir: OrbitEntry?, _ marker: String, _ folder: Bool = false) -> Bool {
      guard let dir = dir?.directory?.pointee, let items = dir.items else { return false }
      return marker.withCString { expected in
        for i in 0..<min(Int(dir.count), 512) {
          let child = items[i]
          if child.note == 0, child.dataless == 0, (child.folder != 0) == folder,
            strcmp(child.name, expected) == 0
          {
            return true
          }
        }
        return false
      }
    }
    switch name {
    case ".git" where has(entry, "HEAD") && has(entry, "objects", true):
      return .init(products: ["Git"], category: .repository, basis: .structure)
    case "node_modules" where has(parent, "package.json"):
      return .init(products: ["Node.js"], category: .packages, basis: .structure, hint: .mixed)
    case ".venv", "venv", "env":
      guard has(entry, "pyvenv.cfg") && has(entry, "bin", true) else { return nil }
      return .init(products: ["Python"], category: .environment, basis: .structure)
    case ".build" where has(parent, "Package.swift") && has(entry, "workspace-state.json"):
      return .init(products: ["SwiftPM"], category: .build, basis: .structure, hint: .mixed)
    case "target" where has(parent, "Cargo.toml") && has(entry, ".rustc_info.json"):
      return .init(products: ["Cargo"], category: .build, basis: .structure, hint: .rebuild)
    default: return nil
    }
  }
  static func request(for node: Node, path: String) -> AttributionRequest? {
    if let request = AttributionRequest.make(path: path, folder: node.folder) { return request }
    var cursor: Node? = node
    while let current = cursor {
      if let result = match(current.name, entry: current.entry, parent: current.parent?.entry) {
        return .known(result.protectingFile(node.folder ? nil : node.name))
      }
      cursor = current.parent
    }
    return nil
  }
}
