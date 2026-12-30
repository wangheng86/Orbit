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
    case backup = "备份"
    case profile = "个人资料"
    case originals = "媒体资料库"
    case messages = "消息与附件"
    case credentials = "凭据与密钥"
    case repository = "版本库"
    case extensions = "扩展与插件"
    case updater = "更新文件"
    case history = "历史记录"
    case project = "项目文件"
    case download = "下载资源"
    case dataset = "数据集与训练数据"
    case dbFile = "数据库文件"
    case release = "部署版本"
    case personal = "个人目录"
    case system = "系统数据"
    case unclassified = "用途待核实"
  }
  // Recovery describes the consequence of losing this data, never permission to remove it.
  enum Recovery: String, Sendable, CaseIterable {
    case rebuild = "通常可重建"
    case download = "可能需重新下载"
    case protect = "重要数据 · 请先备份"
    case mixed = "可能含用户数据 · 逐项核实"
    case required = "可能影响应用运行"
    case unknown = "无法确定 · 请先核实"
  }
  var recovery: Recovery {
    if let hint { return hint }
    switch category {
    case .database, .disk, .archive, .backup, .userData, .profile, .originals, .messages,
      .credentials, .repository, .history, .project, .dataset, .dbFile, .personal:
      return .protect
    case .application, .resource, .tools, .extensions, .environment, .system, .release: return .required
    case .network, .web, .state, .container, .shared, .support, .preference, .appData, .simulator,
      .models:
      return .mixed
    case .cache, .logs, .build, .packages, .sdk, .download, .updater, .unclassified: return .unknown
    }
  }
  enum Basis: String, Sendable {
    case rule = "目录规则"
    case structure = "目录结构"
    case package = "应用包"
    case identifier = "标识匹配"
    case sandbox = "沙盒声明"
    case group = "签名声明"
    case name = "名称相符"
    case ambiguous = "多个匹配"
    case unknown = "目录类型"
    case pending = "正在核对"
    case workspace = "项目结构"
    case service = "服务声明"
    case deployment = "部署结构"
    case manual = "手动关联"
    case placement = "目录位置"
    case format = "文件类型"
  }
  let products: [String]
  let category: Category
  let basis: Basis
  var manager: String? = nil
  var component = false
  var hint: Recovery? = nil
  var evidence: String? = nil

  // Even a build or download directory can contain a local database, model or credential.
  func protectingFile(_ filename: String?) -> Self {
    guard recovery == .rebuild || recovery == .download, let name = filename?.lowercased() else {
      return self
    }
    let ext = name.split(separator: ".").last ?? ""
    guard
      [
        "db", "sqlite", "sqlite3", "db-wal", "sqlite-wal", "sqlite3-wal", "key", "pem",
        "p12", "pfx", "kdbx", "sql", "wallet", "bak", "gguf", "safetensors", "ckpt",
      ].contains(ext) || name == ".env" || name.hasPrefix(".env.")
    else { return self }
    var protected = self
    protected.hint = .protect
    return protected
  }

  var rows: [(String, String)] {
    let key: String
    if category == .shared {
      key = "共享成员"
    } else if basis == .name {
      key = "可能关联"
    } else if component {
      key = "关联组件"
    } else if basis == .manual || basis == .workspace || basis == .deployment || basis == .service {
      key = "关联归属"
    } else if basis == .rule || basis == .structure {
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
    result.append(("恢复提示", recovery.rawValue))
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

  private static let areas: [String: AppAttribution.Category] = [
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
    if let hit = DataKnowledge.lookup(parts, directoryDepth: depth, personal: personalPath) {
      return .known(hit)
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
