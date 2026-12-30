import Foundation

@main enum Probe {
  static func now() -> Double { ProcessInfo.processInfo.systemUptime }
  static func rss() -> Int {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int(usage.ru_maxrss)
  }

  static func main() async throws {
    if CommandLine.arguments.contains("--volume") {
      try await live()
      return
    }
    try await fixtures()
  }

  static func live() async throws {
    let limited = CommandLine.arguments.contains("--limited")
    let source = "/System/Volumes/Data"
    let start = now()
    let scan = try Scanner().scan(URL(fileURLWithPath: source), limited: limited)
    let tree = FrozenRoot(entry: scan.root.entry, store: scan.root.storage!, title: scan.root.name)
    let base = now()
    let apps = try await ApplicationSpace.build(
      tree, source: source, index: AttributionIndex(limited: limited))
    let middle = now()
    let before = rss()
    let space = try ProjectSpace.extend(apps, snapshot: tree, source: source)
    let end = now()
    let after = rss()
    var byBasis = [String: Int]()
    var byKind = [String: Int]()
    var pieces = 0
    var roots = Set<String>()
    for group in space.products {
      precondition(group.size == group.locations.reduce(0) { $0 + $1.size })
      for row in group.locations {
        pieces += 1
        var entry = tree.entry
        for i in row.route {
          let d = entry.directory!.pointee
          precondition(i < Int(d.count))
          entry = d.items![i]
        }
        precondition(row.size <= entry.size)
        if group.domain == .project {
          byBasis[row.info.basis.rawValue, default: 0] += row.size
          byKind[row.info.category.rawValue, default: 0] += row.size
          roots.insert(group.groupID!)
        }
      }
    }
    precondition(space.products.reduce(0) { $0 + $1.size } == scan.stats.allocated)
    precondition(space.total == apps.total && space.shared == apps.shared && space.manual == 0)
    precondition(space.assigned >= apps.assigned)
    // Keep an independent accounting by old rule boundary. Reclassification
    // of dependencies must neither lose prior coverage nor be called new coverage.
    let oldRows = Dictionary(
      uniqueKeysWithValues: apps.products.flatMap { $0.locations }.map { ($0.path, $0) })
    var retained = [String: Int]()
    var overlap = 0
    var biggestOverlap = 0
    let biggest = space.products.first { $0.domain == .project }
    for group in space.products {
      for row in group.locations {
        guard let old = oldRows[row.path] else { continue }
        precondition(group.domain == .application || group.domain == .project)
        retained[row.path, default: 0] += row.size
        if group.domain == .project {
          precondition(old.info.basis == .structure)
          overlap += row.size
          if group.groupID == biggest?.groupID { biggestOverlap += row.size }
        }
      }
    }
    precondition(oldRows.allSatisfy { retained[$0.key] == $0.value.size })
    precondition(space.totals[.project, default: 0] - overlap == space.assigned - apps.assigned)
    let plain = try ProjectSpace.extend(apps, snapshot: tree, source: source, readServices: false)
    let result: [String: Any] = [
      "limited": limited, "total": space.total, "skipped": scan.stats.skipped,
      "excluded": scan.stats.excluded,
      "p3": apps.assigned, "assigned": space.assigned,
      "app": space.assigned - space.totals[.project, default: 0],
      "project": space.totals[.project, default: 0], "shared": space.shared,
      "personal": space.totals[.personal, default: 0],
      "system": space.totals[.system, default: 0], "other": space.other,
      "filesByTypeOnly": space.byTypeOnly, "manual": space.manual,
      "projectGroups": roots.count, "locations": pieces, "basis": byBasis, "projectTypes": byKind,
      "withoutServices": plain.assigned,
      "overlap": overlap, "largest": biggest?.size ?? 0, "largestOverlap": biggestOverlap,
      "oldBoundaries": oldRows.count,
      "unknownGroups": space.products.filter { $0.domain == .unknown }.count,
      "volumeFiles": scan.stats.files, "volumeFolders": scan.stats.folders,
      "scan": base - start, "p3Time": middle - base, "addedTime": end - middle, "beforeRSS": before,
      "afterRSS": after,
    ]
    print(
      String(
        decoding: try JSONSerialization.data(
          withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    withExtendedLifetime(tree) {}
  }

  static func fixtures() async throws {
    let fm = FileManager.default
    let temp = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
      UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temp) }
    var positive = 0
    var negative = 0
    for prefix in ["Forêt 空间", "Tool.18", "数据工具", "🛠 Lab", "Δelta", "नमस्ते"] {
      let base = temp.appendingPathComponent(prefix + "-" + UUID().uuidString)
      let home = base.path
      func write(_ rel: String, _ contents: Data? = nil) throws {
        let url = base.appendingPathComponent(rel)
        try fm.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (contents ?? Data(repeating: 37, count: 8192)).write(to: url)
      }
      let launchers = [
        "scripts/" + UUID().uuidString + ".sh", "scripts/" + UUID().uuidString + ".py",
      ]
      let versions = ["v1", UUID().uuidString].flatMap { v in
        launchers.map { "versions/" + v + "/" + $0 }
      }
      let good = [
        versions + ["state/a.sqlite", "config/readme"],
        [
          "deployments/1/bin/start", "deployments/1/bin/stop", "deployments/2/bin/start",
          "deployments/2/bin/stop", "storage/db", "run/pid",
        ],
        [".git/HEAD", ".git/objects/pack/file"], ["src/file", "package.json"],
        ["pyproject.toml", "uv.lock"],
        ["Cargo.toml", "src/main.rs"], ["Package.swift", "Sources/one.swift"],
        ["app.xcodeproj/project.pbxproj"],
        ["go.mod", "go.sum"], ["pubspec.yaml", "lib/main.dart"], ["pom.xml", "src/main.java"],
        ["composer.json", "src/index.php"], ["Gemfile", "Gemfile.lock"],
        ["CMakeLists.txt", "src/abc.cc"],
        ["compose.yml", "Dockerfile"], ["releases/01/a", "data/f.db", "bin/run"],
      ]
      let bad = [
        ["releases/layer/readme", "scripts/notes.txt", "data/b.db", ".env"],
        versions, Array(versions.prefix(3)) + ["state/data", "logs/test"],
        [
          "releases/1/scripts/a.sh", "releases/1/scripts/b.sh", "releases/2/scripts/a.sh",
          "releases/2/scripts/c.sh", "data/e", "backups/backup",
        ],
        ["versions/1/bin/a", "versions/1/bin/b", "versions/2/bin/a", "versions/2/bin/b", "data/f"],
        [".git/info/fake"], ["package.json"], ["Cargo.lock"], ["node_modules/not-a-package"],
        ["backup/test.zip"], ["data/example.sqlite", "model.pt"], ["logs/log", "releases/01/fake"],
        ["copy.xcodeproj/file"], ["screenshots/src/snippet"],
        ["models/copy", "results/one.parquet"],
      ]
      var goodPaths = [String]()
      var badPaths = [String]()
      for list in good {
        let dir = "Projects/" + prefix + UUID().uuidString
        for file in list { try write(dir + "/" + file) }
        goodPaths.append(home + "/" + dir)
      }
      for list in bad {
        let dir = "Projects/" + prefix + UUID().uuidString
        for file in list { try write(dir + "/" + file) }
        badPaths.append(home + "/" + dir)
      }
      let service = "jobs/" + UUID().uuidString
      let alias = "storage/" + UUID().uuidString
      try write(service + "/bin/run")
      try write(alias + "/values.db")
      try write(alias + "/a.parquet")
      try write(alias + "/weights.safetensors")
      try write(alias + "/history.log")
      try write("other/" + (service as NSString).lastPathComponent + "/image")
      let spec: [String: Any] = [
        "Label": "org.unit." + UUID().uuidString, "WorkingDirectory": home + "/" + service,
        "ProgramArguments": [home + "/" + service + "/bin/run", "--data-dir", home + "/" + alias],
      ]
      let plist = try PropertyListSerialization.data(
        fromPropertyList: spec, format: .binary, options: 0)
      let launch = "Library/LaunchAgents/" + UUID().uuidString + ".plist"
      try write(launch, plist)
      try write("documentsA/twins/src/a")
      try write("documentsA/twins/package.json")
      try write("documentsB/twins/src/a")
      try write("documentsB/twins/package.json")
      try write("Documents/readme.txt")
      try write("Downloads/file.tar")
      try write("loose/file")
      try write("loose-copy/file")
      try write("vendor/dependency/src/x")
      try write("vendor/dependency/package.json")
      // The tree is later replayed as an external disk, with a different home.
      // Control files deliberately imitate project markers inside bundled dependencies.
      try write("Library/Caches/unrelated/samples/package.json")
      try write("Library/Caches/unrelated/samples/src/a")
      try write("node_modules/third-party/package.json")
      try write("node_modules/third-party/src/a")
      try write("other.app/Contents/Resources/example/go.mod")
      try write("other.app/Contents/Resources/example/go.sum")
      let nested = "Nested/" + UUID().uuidString
      for file in [
        ".git/HEAD", ".git/objects/pack/file", ".git/logs/HEAD", "package.json",
        "node_modules/nested/cache/copied.db", ".venv/pyvenv.cfg", ".venv/bin/python",
        ".venv/lib/models/test.pt",
      ] {
        try write(nested + "/" + file)
      }
      let alt = "Elsewhere/" + UUID().uuidString
      try write(alt + "/build.gradle.kts")
      try write(alt + "/settings.gradle.kts")
      try write(alt + "/src/one.db")
      try write(alt + "/src/one.parquet")
      try write(alt + "/src/credentials.p12")
      let bare = "Partial/" + UUID().uuidString
      try write(bare + "/assets/logo.png")
      try write(bare + "/data/only.sqlite")
      try write(bare + "/store/artifacts.gguf")
      let scan = try Scanner().scan(base)
      let tree = FrozenRoot(
        entry: scan.root.entry, store: scan.root.storage!, title: scan.root.name)
      let index = AttributionIndex(load: { [] }, read: { _ in .none })
      let p3 = try await ApplicationSpace.build(tree, source: home, index: index, home: home)
      let report = try ProjectSpace.extend(p3, snapshot: tree, source: home, home: home)
      for path in goodPaths {
        precondition(report.associations[path] != nil, "positive")
        positive += 1
      }
      for path in badPaths {
        precondition(report.association(at: path) == nil, "negative")
        negative += 1
      }
      for part in [
        "vendor/dependency", "node_modules/third-party", "Library/Caches/unrelated/samples",
        "other.app/Contents/Resources/example", bare,
      ] {
        precondition(report.association(at: home + "/" + part) == nil)
      }
      let nestedProject = report.products.first { $0.groupID == home + "/" + nested }!
      precondition(nestedProject.locations.count == 4)
      precondition(
        nestedProject.locations.first { $0.info.category == .repository }?.size == 3 * 8192)
      precondition(
        nestedProject.locations.first { $0.info.category == .environment }?.size == 3 * 8192)
      precondition(nestedProject.locations.first { $0.info.category == .packages }?.size == 8192)
      let mounted = "/Volumes/" + UUID().uuidString
      let otherHome = "/Users/" + UUID().uuidString
      let moved = try await ProjectSpace.build(
        tree, source: mounted, index: index, home: otherHome, readServices: false)
      for path in goodPaths {
        precondition(
          moved.associations[mounted + path.dropFirst(home.count)]?.basis
            == report.associations[path]?.basis)
      }
      for path in badPaths {
        precondition(moved.association(at: mounted + path.dropFirst(home.count)) == nil)
      }
      precondition(moved.association(at: mounted + "/" + alias) == nil)
      precondition(!ProjectEvidence.eligible(mounted, home: otherHome))
      precondition(!ProjectEvidence.eligible(otherHome, home: otherHome))
      let path = mounted + "/" + alt
      let sub = tree.entry.record(named: "Elsewhere")!.record(
        named: (alt as NSString).lastPathComponent)!
      let subTree = FrozenRoot(entry: sub, store: tree.store, title: "alt")
      let alone = try await ProjectSpace.build(subTree, source: path, index: index, home: otherHome)
      let same = moved.products.first { $0.groupID == path }
      precondition(
        same?.size == alone.assigned && alone.total == alone.assigned && alone.products.count == 1)
      precondition(
        Set(alone.products[0].categories.map { $0.0 }).isSuperset(of: [
          .dataset, .dbFile, .credentials,
        ]))
      precondition(alone.products[0].locations.allSatisfy { $0.info.recovery == .protect })
      precondition(
        report.association(at: home + "/documentsA/twins")?.id
          != report.association(at: home + "/documentsB/twins")?.id)
      precondition(
        report.products.filter { $0.name == "twins" && $0.domain == .project }.count == 2)
      precondition(
        report.associations[home + "/" + alias]?.id == home + "/" + service, "service link")
      let app = report.products.first { $0.groupID == home + "/" + service }!
      precondition(
        app.size == 5 * 8192
          && Set(app.categories.map { $0.0 }).isSuperset(of: [.dbFile, .dataset, .models, .logs]))
      precondition(report.totals[.personal] == 2 * 8192 && report.manual == 0)
      let target = tree.entry.record(named: "loose")!
      let mapping = ProjectBinding(
        name: app.name, groupID: app.groupID!, application: false, fileID: target.fileID,
        created: target.created)
      let withUser = try ProjectSpace.extend(
        p3, snapshot: tree, source: home, home: home, bindings: [home + "/loose": mapping])
      precondition(withUser.manual == 8192 && withUser.assigned == report.assigned + 8192)
      precondition(withUser.association(at: home + "/loose-copy/file") == nil)
      let wrong = try ProjectSpace.extend(
        p3, snapshot: tree, source: home, home: home, bindings: [home + "/loose-copy": mapping])
      precondition(wrong.manual == 0)
      let replaced = ProjectBinding(
        name: mapping.name, groupID: mapping.groupID, application: false, fileID: target.fileID,
        created: target.created &+ 1)
      let recreated = try ProjectSpace.extend(
        p3, snapshot: tree, source: home, home: home, bindings: [home + "/loose": replaced])
      precondition(recreated.manual == 0)
      let stale = try ProjectSpace.extend(
        p3, snapshot: tree, source: home, home: home, readServices: false)
      precondition(stale.associations[home + "/" + alias] == nil)
      try fm.removeItem(at: base.appendingPathComponent(launch))
      try fm.createSymbolicLink(
        at: base.appendingPathComponent(launch),
        withDestinationURL: base.appendingPathComponent("loose/file"))
      let removed = try ProjectSpace.extend(p3, snapshot: tree, source: home, home: home)
      precondition(removed.associations[home + "/" + alias] == nil)
      let script = home + "/" + service + "/scripts/work.py"
      let store = home + "/" + alias
      let link = ServiceEvidence.parse(
        [
          "Label": "org.test",
          "ProgramArguments": ["/usr/bin/python3", script, "--state-dir=" + store],
        ], home: home)
      precondition(link?.root == home + "/" + service && link?.aliases == [store])
      precondition(
        ServiceEvidence.merge([
          .init(root: "/a", aliases: ["/shared"]), .init(root: "/b", aliases: ["/shared"]),
        ])["/shared"] == nil)
      precondition(
        ServiceEvidence.parse(
          ["Label": "org.x", "ProgramArguments": ["/bin/sh", "-c", "echo 1"]], home: home) == nil)
      precondition(
        ServiceEvidence.parse(["Label": "org.x", "Program": home + "/Documents/fake"], home: home)
          == nil)
      precondition(
        ServiceEvidence.parse(["Label": "org.x", "Program": home + "/a/../dir/file"], home: home)
          == nil)
    }
    print(
      "PASS generated layouts", positive, "positives", negative,
      "negative controls, volume replay, partial scope, service, conflict, stale, binding and duplicate names"
    )
  }
}
