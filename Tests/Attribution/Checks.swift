import Foundation

@main enum TestAttribution {
  static func main() async throws {
    let home = "/Users/orbit-test"
    func request(_ path: String, _ folder: Bool = true) -> AttributionRequest? {
      AttributionRequest.make(
        path: path.replacingOccurrences(of: "~", with: home), folder: folder, home: home)
    }
    for (path, kind) in [
      ("~/.lmstudio", AppAttribution.Category.appData), ("~/.lmstudio/models", .models),
      ("/System/Volumes/Data~/.lmstudio/models/model.gguf", .models),
      ("~/.lmstudio/projects", .userData), ("~/.lmstudio/models-backup", .appData),
      ("~/Library/Developer/Xcode/Archives", .archive),
      ("~/Library/Developer/Xcode/UserData", .userData),
      ("~/Library/Developer/Xcode/DerivedData/Project", .build),
      ("~/.gradle/caches", .cache), ("~/.ollama/models/blobs", .models),
      ("/opt/homebrew/Cellar/tools", .packages), ("~/.android/avd", .simulator),
      ("/usr/local/var/postgresql", .database), ("/opt/homebrew/var/postgresql@16/base", .database),
    ] {
      precondition(request(path)?.initial.category == kind, path)
    }
    precondition(request("/opt/homebrew/var/postgresql@16")?.initial.manager == "Homebrew")
    for path in [
      "/opt/homebrew/var", "/opt/homebrew/var/postgresql@16-tmp",
      "~/project/Library/Containers/com.fake", "/Volumes/Backup~/.lmstudio/models",
      "/Users/orbit-test2/.codex", "~/.codex-backup", "~/Downloads/Containers/com.fake",
      "~/.codex/../secret", "~/Documents/Other.app", "/usr/local/myproject/Library/Caches",
    ] {
      precondition(request(path) == nil, path)
    }
    precondition(request("~/.codex", false) == nil)
    precondition(
      request("~/Library/Preferences/org.editor.plist", false)
        == .library("org.editor", .preference, sandbox: false))
    precondition(
      request("~/Library/Containers/com.docker.docker/Data/Docker.raw", false)?.initial.category
        == .disk)
    let recoveryCases: [(String, Bool, AppAttribution.Recovery)] = [
      ("~/Library/Developer/Xcode/DerivedData", true, .rebuild),
      ("~/Library/Developer/Xcode/DerivedData/MyApp/SourcePackages/checkouts", true, .mixed),
      ("~/Library/Developer/Xcode/DerivedData/MyApp/Settings.sqlite", false, .protect),
      ("~/Library/Developer/Xcode/DerivedData/MyApp/Settings.sqlite-wal", false, .protect),
      ("~/Library/Developer/Xcode/Archives", true, .protect),
      ("~/Library/Developer/Xcode/UserData", true, .protect),
      ("~/Library/Developer/CoreSimulator/Devices", true, .protect),
      ("~/Library/Developer/CoreSimulator/Caches", true, .rebuild),
      ("~/.gradle/caches/modules-2", true, .download),
      ("~/.dsh/sessions/session.json", false, .protect),
      ("~/.codex/auth.json", false, .protect),
      ("~/.codex/sessions", true, .protect),
      ("~/.lmstudio/models", true, .mixed),
      ("~/.lmstudio/credentials", true, .protect),
      ("~/.ollama/models/blobs", true, .mixed),
      ("~/Library/Application Support/MobileSync/Backup", true, .protect),
      ("~/Library/Application Support/Google/Chrome/Default/Bookmarks", false, .protect),
      ("~/Library/Application Support/Google/Chrome/Default/Code Cache", true, .rebuild),
      ("~/Library/Caches/Google/Chrome/Profile 1/Cache/secret.p12", false, .protect),
      ("~/Library/Application Support/Code/Backups", true, .protect),
      ("~/Library/Application Support/Code/User/History", true, .protect),
      ("~/Library/Application Support/Code/Cache", true, .unknown),
      ("~/Library/Application Support/Code/CachedData", true, .rebuild),
      ("~/Library/Application Support/Cursor/GPUCache", true, .rebuild),
      ("~/Library/Application Support/Code/node_modules/GPUCache", true, .mixed),
      ("~/Library/Caches/Unrecognized", true, .unknown),
      ("~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", false, .protect),
      ("~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", true, .protect),
      ("~/Library/Group Containers/group.shared", true, .mixed),
      ("~/Pictures/Example.photoslibrary/originals", true, .protect),
      ("~/Movies/Events.fcpbundle", true, .protect),
      ("~/Documents/Example.pvm", true, .protect),
      ("/opt/homebrew/var/postgresql@16/base", true, .protect),
      ("/opt/homebrew/var/mysql@8.4", true, .protect),
      ("/opt/homebrew/Cellar", true, .required),
      ("/System/Volumes/Data~/Library/Caches/Homebrew/downloads", true, .download),
    ]
    for (path, folder, expected) in recoveryCases {
      let result = request(path, folder)?.initial
      precondition(result?.recovery == expected, path)
      precondition(result?.rows.last?.1 == expected.rawValue, path)
    }
    for path in [
      "~/Documents/file.photoslibrary", "~/project/Code/Backups/db",
      "~/project/Library/Caches/Code",
      "/opt/homebrew/var/mysql@8.", "/opt/homebrew/var/mariadb-test",
    ] {
      precondition(request(path, false) == nil, path)
    }
    precondition(request("/opt/homebrew/var/mysql@8.") == nil)
    precondition(
      request("~/Library/Application Support/Code-Old/User")?.initial.category == .support)
    precondition(request("~/.codex/auth.json", true)?.initial.category != .credentials)
    print(
      "PASS recovery policy", recoveryCases.count, "paths, unknown, near misses and file boundaries"
    )
    let editor = IndexedApplication(
      path: "/Applications/Editor.app", identifier: "org.editor", name: "Editor", component: false)
    let helper = IndexedApplication(
      path: "/Applications/Editor.app/Contents/PlugIns/Editor.appex",
      identifier: "org.editor.helper", name: "Helper", component: true)
    let viewer = IndexedApplication(
      path: "/Applications/Viewer.app", identifier: "org.viewer", name: "Viewer", component: false)
    let index = AttributionIndex(
      load: { [editor, viewer, helper] },
      read: { app in
        .init(sandbox: !app.component, groups: app.component ? [] : ["group.example"])
      })
    let pkg = try await index.resolve(request("/System/Volumes/Data/Applications/Editor.app")!)
    precondition(pkg.category == .application && pkg.basis == .package)
    let sub = try await index.resolve(
      request("/Applications/Editor.app/Contents/Info.plist", false)!)
    precondition(sub.category == .resource && sub.products == ["Editor"])
    let direct = try await index.resolve(request("~/Library/Containers/org.editor")!)
    precondition(direct.products == ["Editor"] && direct.basis == .sandbox)
    let nested = try await index.resolve(
      request("~/Library/Containers/org.editor/Data/Library/Caches/x", false)!)
    precondition(nested.products == ["Editor"] && nested.category == .cache)
    let shared = try await index.resolve(request("~/Library/Group Containers/group.example/sub")!)
    precondition(shared.products == ["Editor", "Viewer"] && shared.basis == .group)
    let component = try await index.resolve(request("~/Library/Containers/org.editor.helper")!)
    precondition(component.component && component.basis == .identifier)
    let suggested = try await index.resolve(request("~/Library/Application Support/Editor")!)
    precondition(suggested.basis == .name)
    let unmatched = try await index.resolve(request("~/Library/Containers/Editor")!)
    precondition(unmatched.products.isEmpty && unmatched.basis == .unknown)
    let duplicate = AttributionIndex(
      load: {
        [
          editor,
          IndexedApplication(
            path: "/Applications/Editor-2.app", identifier: editor.identifier, name: "Editor 2",
            component: false),
        ]
      }, read: { _ in fatalError() })
    let collision = try await duplicate.resolve(request("~/Library/Containers/org.editor")!)
    precondition(collision.basis == .ambiguous && collision.products.isEmpty)
    let rulesOnly = AttributionIndex(
      load: { fatalError("eager catalog") }, read: { _ in fatalError() })
    let fast = try await rulesOnly.resolve(request("~/.lmstudio/models")!)
    precondition(fast.basis == .rule)
    print(
      "PASS attribution boundaries, products, types, package roots, app groups, components, ambiguous and unknown"
    )
    if CommandLine.arguments.contains("--local") {
      let live = AttributionIndex(limited: true)
      let start = ProcessInfo.processInfo.systemUptime
      let app = try await live.resolve(.library("com.apple.TextEdit", .container, sandbox: true))
      let indexed = ProcessInfo.processInfo.systemUptime
      precondition(app.basis == .sandbox && !app.products.isEmpty)
      let group = try await live.resolve(.group("group.com.apple.reminders"))
      let filled = ProcessInfo.processInfo.systemUptime
      precondition(group.basis == .group && !group.products.isEmpty)
      for _ in 0..<1000 { _ = try await live.resolve(.group("group.com.apple.reminders")) }
      print(
        "PASS real sandbox, group members", group.products.count, "index ms",
        (indexed - start) * 1000, "groups ms", (filled - indexed) * 1000, "cached us/request",
        (ProcessInfo.processInfo.systemUptime - filled) * 1000)
    }
  }
}
