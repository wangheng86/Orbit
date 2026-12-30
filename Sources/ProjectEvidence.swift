import Darwin
import Foundation

/// Absolute, component-bounded roots only. Names are presentation, never identities.
struct ProjectEvidence: Sendable {
  let id: String
  let name: String
  let basis: AppAttribution.Basis
  let reason: String
  var domain: ApplicationSpace.Domain = .project

  static func clean(_ s: String) -> String {
    String(
      s.components(separatedBy: .controlCharacters).joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
  }

  var defaultCategory: AppAttribution.Category {
    domain == .application ? .appData : .project
  }

  static func stopsDiscovery(_ name: String) -> Bool {
    [
      "node_modules", "vendor", ".git", ".venv", "venv", "site-packages", ".build", "Pods",
      "DerivedData",
    ].contains(name) || name.hasSuffix(".app") || name.hasSuffix(".framework")
  }

  static func eligible(_ path: String, home: String) -> Bool {
    guard !path.isEmpty, path != "/", path != home, !home.hasPrefix(path + "/"),
      !path.hasPrefix("/System/"), !path.hasPrefix("/private/"), !path.hasPrefix("/usr/"),
      !path.hasPrefix("/Applications/"), !path.hasPrefix("/Library/"),
      !["/Library", "/Users", "/Applications", "/System", "/opt", "/usr", "/private", "/Volumes"]
        .contains(path)
    else { return false }
    if (path.hasPrefix("/Volumes/") || path.hasPrefix("/Users/"))
      && path.split(separator: "/", maxSplits: 3).count == 2
    {
      return false
    }
    if path.hasPrefix(home + "/") {
      let rel = path.dropFirst(home.count + 1)
      if [
        "Documents", "Desktop", "Music", "Pictures", "Downloads", "Movies", "Public",
        "Applications", "Library", ".local", ".config", ".cache", ".Trash", ".local/share",
        ".local/opt",
      ].contains(rel) {
        return false
      }
      if rel.hasPrefix(".Trash/") { return false }
      if rel.hasPrefix("Library/") && !rel.hasPrefix("Library/Application Support/") {
        return false
      }
    }
    return true
  }

  // Different releases of one deployment repeat the launch layout. Compare only
  // names from distinct version directories, never read script or dataset contents.
  private static func repeatedLaunchers(_ versions: OrbitEntry?) -> Bool {
    guard let d = versions?.directory?.pointee, let items = d.items else { return false }
    var seen = [Set<String>]()
    let suffixes: Set<String> = [
      "sh", "zsh", "bash", "ps1", "py", "rb", "js", "mjs", "ts", "php", "pl",
    ]
    for i in 0..<min(32, Int(d.count)) {
      let version = items[i]
      guard version.note == 0, version.dataless == 0, version.folder != 0 else { continue }
      var keys = Set<String>()
      for bin in ["scripts", "bin", "sbin"] {
        guard let dir = version.record(named: bin, limit: 128)?.directory?.pointee,
          let list = dir.items
        else { continue }
        for k in 0..<min(128, Int(dir.count)) {
          let child = list[k]
          guard child.folder == 0, child.note == 0, child.dataless == 0, child.size > 0 else {
            continue
          }
          let file = String(cString: child.name)
          if file.hasPrefix(".") { continue }
          if suffixes.contains((file as NSString).pathExtension.lowercased())
            || (bin != "scripts" && !file.contains("."))
          {
            keys.insert(bin + "/" + file)
          }
        }
      }
      if keys.count < 2 { continue }
      if seen.contains(where: { $0.intersection(keys).count >= 2 }) { return true }
      seen.append(keys)
    }
    return false
  }

  static func detect(_ entry: OrbitEntry, path: String, name: String) -> Self? {
    guard entry.note == 0, let d = entry.directory?.pointee, d.count > 0, let items = d.items else {
      return nil
    }
    var files = Set<String>()
    var folders = Set<String>()
    var repo = false
    var xcode = false
    for i in 0..<min(512, Int(d.count)) {
      let child = items[i]
      guard child.note == 0, child.dataless == 0 else { continue }
      let key = String(cString: child.name)
      if child.folder != 0 {
        if key == ".git" {
          repo = ProjectAttribution.match(key, entry: child, parent: entry) != nil
        }
        if key.hasSuffix(".xcodeproj"), child.record(named: "project.pbxproj")?.folder == 0 {
          xcode = true
        }
        folders.insert(key)
      } else {
        files.insert(key)
      }
    }
    func pair(_ manifest: String, _ companion: [String], _ source: [String]) -> Bool {
      files.contains(manifest)
        && (!files.isDisjoint(with: companion) || !folders.isDisjoint(with: source))
    }
    var basis = AppAttribution.Basis.workspace
    let reason: String
    if repo {
      reason = "Git HEAD + objects"
    } else if xcode {
      reason = "Xcode 工程 + project.pbxproj"
    } else if pair(
      "package.json",
      [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lock", "tsconfig.json", "index.js",
      ], ["src", "node_modules", "app"])
    {
      reason = "Node 清单与源码或依赖"
    } else if pair(
      "pyproject.toml", ["uv.lock", "poetry.lock", "requirements.txt", "setup.py"],
      ["src", "tests", ".venv"])
      || pair(
        "requirements.txt", ["manage.py", "main.py", "app.py", "setup.py"], [".venv", "venv"])
    {
      reason = "Python 清单与源码或环境"
    } else if pair("Cargo.toml", ["Cargo.lock"], ["src"]) {
      reason = "Cargo.toml 与源码或锁文件"
    } else if pair("Package.swift", ["Package.resolved"], ["Sources", "Tests"]) {
      reason = "Swift 包清单与源码或依赖"
    } else if pair("go.mod", ["go.sum", "main.go"], ["cmd", "internal"]) {
      reason = "Go 模块与源码或依赖"
    } else if pair("pubspec.yaml", ["pubspec.lock"], ["lib"]) {
      reason = "Dart 包清单与源码或依赖"
    } else if pair("pom.xml", ["mvnw"], ["src"])
      || pair("build.gradle", ["gradlew", "settings.gradle"], ["src"])
      || pair("build.gradle.kts", ["gradlew", "settings.gradle.kts"], ["src"])
    {
      reason = "JVM 工程与源码或构建脚本"
    } else if pair("composer.json", ["composer.lock"], ["src"])
      || pair("Gemfile", ["Gemfile.lock"], ["lib", "app"])
      || pair("CMakeLists.txt", ["CMakePresets.json"], ["src"])
    {
      reason = "工程清单与源码或依赖"
    } else if !files.isDisjoint(with: [
      "compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml",
    ]) && (files.contains("Dockerfile") || folders.contains("data")) {
      basis = .deployment
      reason = "Compose 清单与部署文件"
    } else if !folders.isDisjoint(with: ["releases", "deployments", "versions"])
      && !folders.isDisjoint(with: ["data", "shared", "storage", "state"])
      && !folders.isDisjoint(with: ["backups", "logs", "config", "run"])
      && ["releases", "deployments", "versions"].contains(where: {
        folders.contains($0) && repeatedLaunchers(entry.record(named: $0, limit: 512))
      })
    {
      basis = .deployment
      reason = "多个版本含相同启动文件，并有独立运行数据"
    } else if folders.contains("releases")
      && !folders.isDisjoint(with: ["data", "shared", "config", "logs"])
      && (entry.record(named: "releases", limit: 512)?.size ?? 0) > 0
      && (!files.isDisjoint(with: ["package.json", "run.sh", "start.sh"])
        || ["bin", "scripts"].contains(where: { folder in
          guard folders.contains(folder),
            let dir = entry.record(named: folder, limit: 512)?.directory?.pointee,
            let list = dir.items
          else { return false }
          return (0..<min(128, Int(dir.count))).contains { i in
            let file = list[i]
            guard file.folder == 0, file.note == 0, file.dataless == 0, file.size > 0 else {
              return false
            }
            let name = String(cString: file.name)
            return ["run", "start", "server", "launch", "deploy"].contains(
              (name as NSString).deletingPathExtension)
          }
        }))
    {
      basis = .deployment
      reason = "发布目录、运行数据与启动环境"
    } else {
      return nil
    }
    return Self(id: path, name: clean(name), basis: basis, reason: reason)
  }
}

extension OrbitEntry {
  func record(named key: String, limit: Int = .max) -> OrbitEntry? {
    guard let d = directory?.pointee, let list = d.items else { return nil }
    return key.withCString { target in
      for i in 0..<min(limit, Int(d.count)) {
        let child = list[i]
        if child.note == 0, child.dataless == 0, strcmp(child.name, target) == 0 { return child }
      }
      return nil
    }
  }
}

/// Only inspect small launchd property lists present in the current snapshot.
/// No shell parsing, arbitrary configuration traversal, process inspection or executable launch.
enum ServiceEvidence {
  struct Link {
    let root: String
    let aliases: [String]
    var launchPath: String? = nil
  }
  private static let sharedNames: Set<String> = [
    "bin", "sbin", "scripts", "src", "lib", "share", "var", "opt", "usr", "etc", "tmp", "data",
    "logs", "cache", "projects", "workspace", "workspaces", "development", "code", "repos",
    "services", "applications", "downloads", "desktop", "documents", "users", "home", "library",
    "application support",
  ]
  private static func narrow(_ path: String, home: String) -> Bool {
    guard path.hasPrefix(home + "/") || path.hasPrefix("/opt/") || path.hasPrefix("/srv/"),
      ProjectEvidence.eligible(path, home: home), let last = path.split(separator: "/").last,
      !sharedNames.contains(last.lowercased()), !path.hasSuffix("/opt/homebrew")
    else { return false }
    return true
  }
  static func parse(_ dict: [String: Any], home: String) -> Link? {
    guard let label = dict["Label"] as? String, !label.isEmpty else { return nil }
    func absolute(_ raw: String?) -> String? {
      guard let raw, raw.hasPrefix("/"), !raw.contains("//"), !raw.contains("\0"),
        !raw.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
      else { return nil }
      return AttributionRequest.canonical(raw.hasSuffix("/") ? String(raw.dropLast()) : raw)
    }
    let args = dict["ProgramArguments"] as? [String] ?? []
    guard let executable = absolute(dict["Program"] as? String ?? args.first) else { return nil }
    var executablePath = executable
    let tool = (executable as NSString).lastPathComponent
    if ["bash", "sh", "zsh", "node", "python", "python3", "ruby", "perl", "php", "deno", "bun"]
      .contains(tool) || tool.hasPrefix("python3.")
    {
      guard let script = args.dropFirst().first, let path = absolute(script) else { return nil }
      executablePath = path
    }
    let dir = (executablePath as NSString).deletingLastPathComponent
    let cwd = absolute(dict["WorkingDirectory"] as? String)
    var root = dir
    if let cwd, narrow(cwd, home: home), executablePath.hasPrefix(cwd + "/") {
      root = cwd
    } else if ["bin", "scripts", "sbin"].contains((dir as NSString).lastPathComponent) {
      root = (dir as NSString).deletingLastPathComponent
    }
    guard narrow(root, home: home), !root.contains(".app/"), !root.hasSuffix(".app") else {
      return nil
    }
    var links = [String]()
    let options: Set<String> = [
      "--data-dir", "--storage-dir", "--state-dir", "--model-dir", "--models-dir", "--backup-dir",
      "--cache-dir",
    ]
    for (i, arg) in args.enumerated() {
      let pair = arg.split(separator: "=", maxSplits: 1)
      guard let flag = pair.first, options.contains(String(flag)) else { continue }
      let value = pair.count == 2 ? String(pair[1]) : (i + 1 < args.count ? args[i + 1] : nil)
      if let candidate = absolute(value), narrow(candidate, home: home), candidate != root,
        !candidate.contains(".app/"), !candidate.hasSuffix(".app"),
        !root.hasPrefix(candidate + "/")
      {
        links.append(candidate)
      }
    }
    return Link(root: root, aliases: links, launchPath: executablePath)
  }

  static func catalog(_ root: OrbitEntry, base: String, home: String) throws -> [String:
    ProjectEvidence]
  {
    func find(_ path: String) -> OrbitEntry? {
      guard path == base || path.hasPrefix(base + "/") else { return nil }
      var e = root
      for name in path.dropFirst(base.count).split(separator: "/") {
        guard let child = e.record(named: String(name)) else { return nil }
        e = child
      }
      return e
    }
    var links = [Link]()
    for folder in [
      home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons",
    ] {
      guard let d = find(folder)?.directory?.pointee, let items = d.items else { continue }
      for i in 0..<min(1024, Int(d.count)) {
        try Task.checkCancellation()
        let file = items[i]
        guard file.note == 0, file.dataless == 0, file.folder == 0, file.size <= 262144 else {
          continue
        }
        let name = String(cString: file.name)
        guard name.hasSuffix(".plist"), !name.contains("/"),
          let spec = read(folder + "/" + name, file),
          let link = parse(spec, home: home), let target = link.launchPath,
          find(target)?.folder == 0, let serviceRoot = find(link.root), serviceRoot.folder != 0
        else { continue }
        links.append(link)
      }
    }
    return merge(links)
  }

  static func merge(_ links: [Link]) -> [String: ProjectEvidence] {
    var owners = [String: Set<String>]()
    for link in links {
      for path in [link.root] + link.aliases { owners[path, default: []].insert(link.root) }
    }
    var result = [String: ProjectEvidence]()
    for (path, roots) in owners where roots.count == 1 {
      let root = roots.first!
      result[path] = ProjectEvidence(
        id: root, name: ProjectEvidence.clean((root as NSString).lastPathComponent),
        basis: .service,
        reason: path == root ? "服务启动目录" : "同一服务声明的存储目录")
    }
    return result
  }

  private static func read(_ path: String, _ entry: OrbitEntry) -> [String: Any]? {
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size > 0, s.st_size <= 262144,
      s.st_flags & UInt32(SF_DATALESS) == 0, s.st_ino == entry.fileID, s.st_dev == entry.device,
      s.st_mtimespec.tv_sec == Int(entry.modified),
      s.st_mtimespec.tv_nsec == Int(entry.modifiedNanos)
    else { return nil }
    var data = Data(count: Int(s.st_size))
    let n = data.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
    guard n == s.st_size else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
  }
}
