import Foundation

/// A relationship to a product, not evidence of who wrote a file or permission to remove it.
struct AppAttribution: Hashable, Sendable {
  enum Category: String, Sendable {
    case application = "应用程序"
    case resource = "应用组件"
    case container = "应用容器"
    case shared = "共享容器"
    case support = "应用支持数据"
    case cache = "缓存目录"
    case preference = "偏好设置"
    case logs = "日志"
    case state = "恢复状态"
    case web = "网站数据"
    case network = "网络存储"
    case build = "构建产物"
    case archive = "项目归档"
    case userData = "用户数据"
    case simulator = "模拟器数据"
    case sdk = "开发工具包"
    case tools = "开发工具"
    case packages = "依赖包"
    case models = "本地模型"
    case database = "数据库目录"
    case disk = "虚拟磁盘"
    case environment = "运行环境"
    case appData = "应用数据"
  }
  enum Basis: String, Sendable {
    case rule = "目录规则"
    case package = "应用包"
    case identifier = "标识匹配"
    case sandbox = "沙盒声明"
    case group = "签名声明"
    case name = "名称相符"
    case ambiguous = "多个匹配"
    case unknown = "目录类型"
    case pending = "正在核对"
  }
  let products: [String]
  let category: Category
  let basis: Basis
  var manager: String? = nil
  var component = false

  var rows: [(String, String)] {
    let key: String
    if category == .shared {
      key = "共享成员"
    } else if basis == .name {
      key = "可能关联"
    } else if component {
      key = "关联组件"
    } else if basis == .rule {
      key = "关联产品"
    } else {
      key = "关联应用"
    }
    let value: String
    if basis == .pending {
      value = "正在核对…"
    } else if basis == .ambiguous {
      value = "多个匹配，未确定"
    } else if products.isEmpty {
      value = "未识别"
    } else {
      value =
        products.prefix(2).joined(separator: "、")
        + (products.count > 2 ? " 等 \(products.count) 项" : "")
    }
    let detail =
      basis == .unknown || basis == .pending || basis == .ambiguous
      ? category.rawValue : category.rawValue + " · " + basis.rawValue
    var result = [(key, value), ("数据类型", detail)]
    if let manager { result.append(("管理工具", manager)) }
    return result
  }
}

/// Path analysis is purely lexical. Use exact roots and whole components, including the selected
/// directory itself. A project called Library/Containers or another volume's home must not match.
enum AttributionRequest: Equatable, Hashable, Sendable {
  case known(AppAttribution)
  case package(String, root: Bool)
  case library(String, AppAttribution.Category, sandbox: Bool)
  case group(String)

  var initial: AppAttribution {
    switch self {
    case .known(let info): return info
    case .package(_, let root):
      return .init(products: [], category: root ? .application : .resource, basis: .pending)
    case .library(_, let category, _):
      return .init(products: [], category: category, basis: .pending)
    case .group: return .init(products: [], category: .shared, basis: .pending)
    }
  }

  static func canonical(_ path: String) -> String {
    let prefix = "/System/Volumes/Data"
    return path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count)) : path
  }

  private typealias Kind = AppAttribution.Category
  private struct Rule {
    let product: String
    let category: Kind
    let manager: String?
    init(_ product: String, _ category: Kind, _ manager: String? = nil) {
      self.product = product
      self.category = category
      self.manager = manager
    }
    var request: AttributionRequest {
      .known(.init(products: [product], category: category, basis: .rule, manager: manager))
    }
  }
  private static let personal: [String: Rule] = [
    "Library/Developer/Xcode/DerivedData": Rule("Xcode", .build),
    "Library/Developer/Xcode/Archives": Rule("Xcode", .archive),
    "Library/Developer/Xcode/UserData": Rule("Xcode", .userData),
    "Library/Developer/Xcode/iOS DeviceSupport": Rule("Xcode", .support),
    "Library/Developer/CoreSimulator": Rule("CoreSimulator", .simulator),
    "Library/Android/sdk": Rule("Android SDK", .sdk),
    ".android/avd": Rule("Android Emulator", .simulator),
    ".android/cache": Rule("Android SDK", .cache),
    ".gradle/caches": Rule("Gradle", .cache), ".gradle/wrapper": Rule("Gradle", .tools),
    ".gradle/daemon": Rule("Gradle", .appData),
    ".lmstudio": Rule("LM Studio", .appData), ".lmstudio/models": Rule("LM Studio", .models),
    ".lmstudio/conversations": Rule("LM Studio", .userData),
    ".lmstudio/projects": Rule("LM Studio", .userData),
    ".ollama/models": Rule("Ollama", .models), ".cache/huggingface": Rule("Hugging Face", .cache),
    ".cache/uv": Rule("uv", .cache), ".local/share/uv": Rule("uv", .tools),
    ".codex": Rule("Codex", .appData), ".codex/sessions": Rule("Codex", .userData),
    ".cache/codex-runtimes": Rule("Codex", .environment),
    ".claude": Rule("Claude Code", .appData), ".local/share/claude": Rule("Claude Code", .tools),
    ".cargo": Rule("Cargo", .appData), ".cargo/registry": Rule("Cargo", .packages),
    ".npm": Rule("npm", .appData), ".npm/_cacache": Rule("npm", .cache),
    ".npm/_logs": Rule("npm", .logs), ".pub-cache": Rule("Dart pub", .cache),
    ".dartServer": Rule("Dart", .appData), "Library/pnpm": Rule("pnpm", .appData),
    ".nuget": Rule("NuGet", .appData), ".local/share/NuGet": Rule("NuGet", .appData),
    "miniconda3": Rule("Miniconda", .environment),
    "Library/Caches/Homebrew": Rule("Homebrew", .cache),
    "Library/Caches/ms-playwright": Rule("Playwright", .cache),
    "Library/Caches/node-gyp": Rule("node-gyp", .cache), "Library/Caches/pip": Rule("pip", .cache),
    "Library/Caches/Google/Chrome": Rule("Google Chrome", .cache),
    "Library/Application Support/Google/Chrome": Rule("Google Chrome", .support),
  ]
  private static let system: [String: Rule] = [
    "Library/Developer/CommandLineTools": Rule("Command Line Tools", .tools),
    "Library/Developer/CoreSimulator": Rule("CoreSimulator", .simulator),
    "opt/homebrew/Cellar": Rule("Homebrew", .packages),
    "opt/homebrew/Caskroom": Rule("Homebrew", .packages),
    "usr/local/Cellar": Rule("Homebrew", .packages),
    "usr/local/Caskroom": Rule("Homebrew", .packages),
  ]
  private static let areas: [String: Kind] = [
    "Containers": .container, "Group Containers": .shared, "Application Support": .support,
    "Caches": .cache, "Preferences": .preference, "Logs": .logs, "HTTPStorages": .network,
    "WebKit": .web, "Saved Application State": .state,
  ]

  static func make(path: String, folder: Bool, home: String = NSHomeDirectory()) -> Self? {
    let disk = canonical(path)
    let user = canonical(home) + "/"
    let personalPath = disk.hasPrefix(user)
    let parts = disk.dropFirst(personalPath ? user.count : 1).split(separator: "/").map(String.init)
    guard disk.hasPrefix("/"), !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else {
      return nil
    }
    let depth = parts.count - (folder ? 0 : 1)
    guard depth > 0 else { return nil }
    if parts[0] == "Applications" || (!personalPath && parts[0] == "System") {
      guard let i = parts.prefix(depth).firstIndex(where: { $0.hasSuffix(".app") }) else {
        return nil
      }
      return .package(
        (personalPath ? user : "/") + parts[0...i].joined(separator: "/"),
        root: i == parts.count - 1)
    }
    if !personalPath, depth >= 4, parts[2] == "var",
      parts[0] == "opt" && parts[1] == "homebrew" || parts[0] == "usr" && parts[1] == "local"
    {
      let pg = parts[3]
      if pg == "postgresql"
        || pg.range(of: "^postgresql@[0-9]+$", options: .regularExpression) != nil
      {
        return Rule("PostgreSQL", .database, "Homebrew").request
      }
    }
    // Longest prefix wins. Limit to the maximum rule depth even for very deep paths.
    let rules = personalPath ? personal : system
    for n in (1...min(depth, 4)).reversed() {
      if let rule = rules[parts.prefix(n).joined(separator: "/")] { return rule.request }
    }
    guard parts[0] == "Library", parts.count >= 3, var area = areas[parts[1]] else { return nil }
    var id = parts[2]
    if area == .shared { return depth >= 3 ? .group(id) : nil }
    let sandbox = area == .container
    if sandbox {
      guard depth >= 3 else { return nil }
      if depth >= 6, parts[3] == "Data", parts[4] == "Library", let nested = areas[parts[5]],
        nested != .shared && nested != .container
      {
        area = nested
      }
      if id == "com.docker.docker", parts.last == "Docker.raw", !folder { area = .disk }
    }
    if area == .preference && !sandbox && id.hasSuffix(".plist") { id.removeLast(6) }
    if area == .state && !sandbox && id.hasSuffix(".savedState") { id.removeLast(11) }
    guard !id.isEmpty else { return nil }
    return .library(id, area, sandbox: sandbox)
  }
}
