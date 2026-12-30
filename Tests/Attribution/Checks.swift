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
