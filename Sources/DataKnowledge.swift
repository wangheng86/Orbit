import Foundation

/// All rules are local and relative to the current home or the startup volume.
/// Directory matches may be inherited; exact-file rules never apply to a subtree.
enum DataKnowledge {
  typealias Category = AppAttribution.Category
  typealias Recovery = AppAttribution.Recovery
  struct Rule {
    let product: String
    let category: Category
    let hint: Recovery?
    init(_ product: String, _ category: Category, _ hint: Recovery? = nil) {
      self.product = product
      self.category = category
      self.hint = hint
    }
  }
  private struct Table {
    var directories = [String: Rule]()
    var files = [String: Rule]()
    var maxDepth = 0
    mutating func add(
      _ product: String, _ category: Category, _ hint: Recovery? = nil, _ paths: String...
    ) {
      for path in paths {
        precondition(directories[path] == nil, "Duplicate directory rule: " + path)
        directories[path] = Rule(product, category, hint)
        maxDepth = max(maxDepth, path.split(separator: "/").count)
      }
    }
    mutating func file(_ product: String, _ category: Category, _ path: String) {
      precondition(files[path] == nil)
      files[path] = Rule(product, category)
    }
  }
  private static let personal: Table = {
    var t = Table()
    let support = "Library/Application Support/"
    let caches = "Library/Caches/"
    // Product roots can contain both persistent and replaceable data.
    for (app, dir) in [
      ("Google Chrome", "Google/Chrome"), ("Microsoft Edge", "Microsoft Edge"),
      ("Brave", "BraveSoftware/Brave-Browser"),
      ("Chromium", "Chromium"), ("Firefox", "Firefox"), ("Arc", "Arc"),
      ("Opera", "com.operasoftware.Opera"),
      ("Visual Studio Code", "Code"), ("VS Code Insiders", "Code - Insiders"), ("Cursor", "Cursor"),
      ("Windsurf", "Windsurf"), ("Zed", "Zed"), ("JetBrains", "JetBrains"),
      ("Sublime Text", "Sublime Text"),
      ("Codex", "Codex"), ("Claude", "Claude"), ("Ollama", "Ollama"), ("LM Studio", "LM Studio"),
      ("Unsloth Studio", "Unsloth Studio"), ("DeepSeek Harness", "@deepseek-ai/dsh-desktop"),
      ("微信输入法", "WeType"), ("Slack", "Slack"), ("Discord", "discord"),
      ("Telegram", "Telegram Desktop"),
      ("Spotify", "Spotify"), ("Notion", "Notion"), ("Obsidian", "obsidian"), ("Figma", "Figma"),
      ("Postman", "Postman"), ("Zoom", "zoom.us"), ("Xcode", "Xcode"),
      ("Docker Desktop", "Docker Desktop"),
      ("Adobe", "Adobe"), ("Steam", "Steam"),
    ] {
      t.add(app, .support, nil, support + dir)
      t.add(app, .cache, nil, caches + dir)
    }
    // Do not infer recoverability for all of Application Support or Library/Caches.
    for (app, dir) in [
      ("Visual Studio Code", "Code"), ("VS Code Insiders", "Code - Insiders"),
      ("Cursor", "Cursor"), ("Windsurf", "Windsurf"), ("Codex", "Codex"),
      ("Claude", "Claude"), ("Slack", "Slack"), ("Discord", "discord"),
      ("Notion", "Notion"), ("Obsidian", "obsidian"), ("Figma", "Figma"), ("Postman", "Postman"),
    ] {
      let base = support + dir + "/"
      t.add(
        app, .cache, .rebuild, base + "Code Cache", base + "GPUCache", base + "DawnCache",
        base + "ShaderCache")
      t.add(app, .cache, nil, base + "Cache")
      t.add(
        app, .userData, nil, base + "Local Storage", base + "IndexedDB", base + "Session Storage")
      t.add(app, .logs, nil, base + "logs")
    }
    for app in ["Codex", "Claude", "Slack", "Discord", "Notion", "Figma"] {
      let base = caches + app + "/Default/"
      t.add(app, .cache, .rebuild, base + "Code Cache", base + "GPUCache")
    }
    for (app, dir) in [
      ("Visual Studio Code", "Code"), ("VS Code Insiders", "Code - Insiders"),
      ("Cursor", "Cursor"), ("Windsurf", "Windsurf"),
    ] {
      let base = support + dir + "/"
      t.add(app, .backup, nil, base + "Backups")
      t.add(app, .userData, nil, base + "User", base + "User/snippets")
      t.add(app, .history, nil, base + "User/History")
      t.add(app, .cache, .rebuild, base + "CachedData")
      t.add(app, .download, .download, base + "CachedExtensionVSIXs")
    }
    t.add("Visual Studio Code", .extensions, nil, ".vscode/extensions")
    t.add("Cursor", .extensions, nil, ".cursor/extensions")
    t.add("Firefox", .profile, nil, support + "Firefox/Profiles")
    t.add("Firefox", .cache, nil, caches + "Firefox/Profiles")
    t.add("Safari", .profile, nil, "Library/Safari")
    t.add("Safari", .cache, nil, caches + "com.apple.Safari")
    t.add(
      "Google Updater", .updater, nil, support + "Google/GoogleUpdater",
      "Library/Google/GoogleSoftwareUpdate")
    t.add("DeepSeek Harness", .appData, nil, ".dsh")
    t.add("DeepSeek Harness", .history, nil, ".dsh/sessions")
    t.add("DeepSeek Harness", .profile, nil, ".dsh/profiles")
    t.add("DeepSeek Harness", .updater, .download, caches + "@deepseek-aidsh-desktop-updater")
    t.add("微信输入法", .cache, nil, caches + "com.tencent.inputmethod.wetype")
    t.add("邮件", .messages, nil, "Library/Mail")
    t.add("信息", .messages, nil, "Library/Messages")
    t.add("钥匙串", .credentials, nil, "Library/Keychains")
    t.add("iPhone / iPad", .backup, nil, support + "MobileSync/Backup")
    t.add(
      "微信", .messages, nil,
      "Library/Containers/com.tencent.xinWeChat/Data/Library/Application Support/com.tencent.xinWeChat"
    )
    t.add(
      "微信", .messages, nil, "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files")
    t.add("微信", .messages, nil, "Documents/WeChat Files")
    t.add(
      "QQ", .messages, nil, "Library/Containers/com.tencent.qq/Data/Library/Application Support/QQ")
    t.add("Steam", .userData, nil, support + "Steam/userdata")
    t.add("Steam", .appData, .mixed, support + "Steam/steamapps")
    t.add("Telegram", .userData, nil, support + "Telegram Desktop/tdata")
    t.add(
      "Adobe", .cache, nil, support + "Adobe/Common/Media Cache",
      support + "Adobe/Common/Media Cache Files")
    t.add("Spotify", .download, .mixed, support + "Spotify/PersistentCache/Storage")
    // Developer tools: keep release artifacts, simulators and offline inputs separate.
    let x = "Library/Developer/Xcode/"
    t.add("Xcode", .build, .rebuild, x + "DerivedData")
    t.add("Xcode", .archive, nil, x + "Archives")
    t.add("Xcode", .userData, nil, x + "UserData", x + "CodeSnippets")
    t.add(
      "Xcode", .support, nil, x + "iOS DeviceSupport", x + "watchOS DeviceSupport",
      x + "tvOS DeviceSupport")
    t.add("Xcode", .cache, nil, caches + "com.apple.dt.Xcode", caches + "com.apple.dt.xcodebuild")
    t.add("CoreSimulator", .simulator, nil, "Library/Developer/CoreSimulator")
    t.add("CoreSimulator", .cache, .rebuild, "Library/Developer/CoreSimulator/Caches")
    t.add("CoreSimulator", .userData, nil, "Library/Developer/CoreSimulator/Devices")
    t.add("SwiftPM", .packages, nil, "Library/org.swift.swiftpm", ".swiftpm")
    t.add("SwiftPM", .cache, .download, caches + "org.swift.swiftpm")
    t.add("Android SDK", .sdk, .required, "Library/Android/sdk")
    t.add("Android SDK", .download, .download, "Library/Android/sdk/system-images")
    t.add("Android Emulator", .simulator, .protect, ".android/avd")
    t.add("Android SDK", .cache, nil, ".android/cache")
    t.add("Gradle", .cache, nil, ".gradle/caches")
    t.add("Gradle", .packages, .download, ".gradle/caches/modules-2")
    t.add("Gradle", .tools, nil, ".gradle/wrapper")
    t.add("Gradle", .download, .download, ".gradle/wrapper/dists")
    t.add("Gradle", .appData, nil, ".gradle/daemon")
    t.add("Maven", .packages, .mixed, ".m2/repository")
    t.add("Cargo", .appData, nil, ".cargo")
    t.add("Cargo", .packages, .download, ".cargo/registry")
    t.add("Rust", .tools, nil, ".rustup/toolchains")
    t.add("Go", .packages, .download, "go/pkg/mod")
    t.add("Go", .build, .rebuild, caches + "go-build")
    t.add("CocoaPods", .cache, .download, caches + "CocoaPods")
    t.add("Homebrew", .cache, nil, caches + "Homebrew")
    t.add("Homebrew", .download, .download, caches + "Homebrew/downloads")
    t.add("Playwright", .download, .download, caches + "ms-playwright")
    t.add("node-gyp", .cache, .download, caches + "node-gyp")
    t.add("npm", .appData, nil, ".npm")
    t.add("npm", .cache, .download, ".npm/_cacache", ".npm/_npx")
    t.add("npm", .logs, nil, ".npm/_logs")
    t.add("nvm", .environment, nil, ".nvm/versions/node")
    t.add("Yarn", .cache, .download, caches + "Yarn")
    t.add("pnpm", .appData, nil, "Library/pnpm")
    t.add("pnpm", .packages, .required, "Library/pnpm/store", ".local/share/pnpm/store")
    t.add("Dart pub", .cache, nil, ".pub-cache")
    t.add("Dart", .appData, nil, ".dartServer")
    t.add("NuGet", .appData, nil, ".nuget", ".local/share/NuGet")
    t.add("NuGet", .packages, .download, ".nuget/packages")
    t.add("Miniconda", .environment, nil, "miniconda3")
    t.add("Anaconda", .environment, nil, "anaconda3")
    t.add("Conda", .environment, nil, ".conda/envs")
    t.add("pip", .cache, .download, caches + "pip", ".cache/pip")
    t.add("uv", .cache, nil, ".cache/uv")
    t.add("uv", .tools, nil, ".local/share/uv")
    t.add("pyenv", .environment, nil, ".pyenv/versions")
    t.add("Docker", .appData, nil, ".docker")
    t.add("Docker", .userData, nil, ".docker/contexts", ".docker/volumes")
    t.file("Docker", .credentials, ".docker/config.json")
    t.add("Kubernetes", .appData, nil, ".kube")
    t.file("Kubernetes", .credentials, ".kube/config")
    // Locally trained, private or retired models may not be available to download again.
    t.add("LM Studio", .appData, nil, ".lmstudio")
    t.add("LM Studio", .models, .mixed, ".lmstudio/models")
    t.add(
      "LM Studio", .userData, nil, ".lmstudio/conversations", ".lmstudio/projects",
      ".lmstudio/user-files")
    t.add("LM Studio", .credentials, nil, ".lmstudio/credentials")
    t.add("Ollama", .models, .mixed, ".ollama/models")
    t.add("Hugging Face", .cache, nil, ".cache/huggingface")
    t.add("Hugging Face", .models, .mixed, ".cache/huggingface/hub")
    t.add("Unsloth", .appData, nil, ".unsloth", ".local/share/unsloth")
    t.add("Codex", .appData, nil, ".codex")
    t.add("Codex", .history, nil, ".codex/sessions", ".codex/archived_sessions")
    t.add("Codex", .userData, nil, ".codex/memories", ".codex/skills", ".codex/automations")
    t.add("Codex", .environment, nil, ".cache/codex-runtimes")
    t.file("Codex", .credentials, ".codex/auth.json")
    t.file("Codex", .history, ".codex/history.jsonl")
    t.add("Claude Code", .appData, nil, ".claude")
    t.add(
      "Claude Code", .userData, nil, ".claude/projects", ".claude/plans", ".claude/file-history")
    t.add("Claude Code", .tools, nil, ".local/share/claude")
    t.add("Claude Code", .cache, nil, ".cache/claude", caches + "claude-cli-nodejs")
    return t
  }()
  private static let system: Table = {
    var t = Table()
    t.add("Command Line Tools", .tools, nil, "Library/Developer/CommandLineTools")
    t.add("CoreSimulator", .simulator, nil, "Library/Developer/CoreSimulator")
    t.add("CoreSimulator", .cache, .rebuild, "Library/Developer/CoreSimulator/Caches")
    t.add(
      "Apple 开发工具", .support, nil, "Library/Developer/CoreDevice",
      "Library/Developer/DeveloperDiskImages")
    t.add("Android SDK", .sdk, .required, "Library/Android/sdk")
    t.add(
      "Homebrew", .packages, .required, "opt/homebrew/Cellar", "opt/homebrew/Caskroom",
      "usr/local/Cellar", "usr/local/Caskroom")
    t.add(
      "Homebrew", .tools, nil, "opt/homebrew/Library/Homebrew",
      "usr/local/Homebrew/Library/Homebrew")
    t.add("Homebrew", .logs, nil, "opt/homebrew/var/log/homebrew")
    t.add("Docker Desktop", .support, nil, "Library/Application Support/com.docker.docker")
    return t
  }()

  private static let libraryPackages: [String: Rule] = [
    "photoslibrary": Rule("照片", .originals), "imovielibrary": Rule("iMovie", .originals),
    "fcpbundle": Rule("Final Cut Pro", .originals), "logicx": Rule("Logic Pro", .project),
    "band": Rule("GarageBand", .project), "pvm": Rule("Parallels Desktop", .disk),
    "vmwarevm": Rule("VMware Fusion", .disk),
  ]

  // Reuse the enclosing rule until a more specific one can start. Only the overview
  // needs these prefix sets. They are never built during disk enumeration.
  private static let directoryParents: Set<String> = {
    var parents: Set<String> = [
      "", "opt", "opt/homebrew", "opt/homebrew/var", "usr", "usr/local", "usr/local/var",
    ]
    for key in Array(personal.directories.keys) + Array(system.directories.keys)
      + Array(personal.files.keys) + Array(system.files.keys)
    {
      var p = key[...]
      while let end = p.lastIndex(of: "/") {
        p = p[..<end]
        parents.insert(String(p))
      }
    }
    return parents
  }()
  private static let fileParents = Set(
    (Array(personal.files.keys) + Array(system.files.keys)).map {
      String($0[..<($0.lastIndex(of: "/") ?? $0.startIndex)])
    })

  static func refinements(below relative: String) -> (folders: Bool, files: Bool) {
    let area = relative.hasPrefix("Library/") && relative.filter({ $0 == "/" }).count == 1
    let files = area || fileParents.contains(relative)
    if area || directoryParents.contains(relative) { return (true, files) }
    if relative.hasPrefix("Library/Containers/") {
      return (relative.split(separator: "/").count < 6, files)
    }
    if relative == "Library/Developer/Xcode/DerivedData"
      || relative.hasPrefix("Library/Developer/Xcode/DerivedData/") {
      return (relative.split(separator: "/").count < 6, files)
    }
    if relative.hasPrefix("Library/Application Support/") || relative.hasPrefix("Library/Caches/") {
      // Browser profiles and their caches can appear one and two levels below the product.
      return (relative.split(separator: "/").count < 6, files)
    }
    return (false, files)
  }

  static func isLibraryPackage(_ name: String) -> Bool {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
    return libraryPackages[name[name.index(after: dot)...].lowercased()] != nil
  }
  static func lookup(_ parts: [String], directoryDepth depth: Int, personal user: Bool)
    -> AppAttribution?
  {
    for part in parts.prefix(depth) {
      guard let dot = part.lastIndex(of: "."), dot != part.startIndex else { continue }
      let ext = part[part.index(after: dot)...].lowercased()
      if let product = libraryPackages[ext] {
        return .init(products: [product.product], category: product.category, basis: .rule)
      }
    }
    let table = user ? personal : system
    var rule: Rule?
    var manager: String?
    let file = depth < parts.count
    if file, parts.count <= table.maxDepth + 1 { rule = table.files[parts.joined(separator: "/")] }
    if rule == nil, !user, depth >= 4, parts[2] == "var",
      parts[0] == "opt" && parts[1] == "homebrew" || parts[0] == "usr" && parts[1] == "local"
    {
      let db = parts[3]
      for (prefix, name) in [
        ("postgresql", "PostgreSQL"), ("mysql", "MySQL"), ("mongodb", "MongoDB"),
        ("redis", "Redis"), ("mariadb", "MariaDB"),
      ] {
        let version = db.dropFirst(prefix.count + 1)
        if db == prefix
          || (db.hasPrefix(prefix + "@") && !version.isEmpty
            && version.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
              !$0.isEmpty && $0.allSatisfy(\.isNumber)
            }))
        {
          rule = Rule(name, .database)
          if parts[0] == "opt" { manager = "Homebrew" }
          break
        }
      }
    }
    if rule == nil {
      for n in (1...min(depth, table.maxDepth)).reversed() {
        if let hit = table.directories[parts.prefix(n).joined(separator: "/")] {
          rule = hit
          break
        }
      }
    }
    if user, let base = rule {
      if base.product == "Xcode", base.category == .build, depth >= 6, parts[5] == "SourcePackages"
      {
        rule = Rule("Xcode", .packages, .mixed)
      }
      if ["Google Chrome", "Microsoft Edge", "Brave", "Chromium"].contains(base.product) {
        let level = base.product == "Google Chrome" || base.product == "Brave" ? 4 : 3
        if depth > level {
          let profile = parts[level]
          if profile == "Default" || profile.hasPrefix("Profile ") {
            if parts[1] == "Application Support" { rule = Rule(base.product, .profile) }
            if depth > level + 1,
              ["Cache", "Code Cache", "GPUCache", "ShaderCache"].contains(parts[level + 1])
            {
              rule = Rule(base.product, .cache, .rebuild)
            }
          }
        }
      }
    }
    guard let result = rule else { return nil }
    return AppAttribution(
      products: [result.product], category: result.category, basis: .rule, manager: manager,
      hint: result.hint
    ).protectingFile(file ? parts.last : nil)
  }
}
