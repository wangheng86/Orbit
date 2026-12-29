import Foundation

// Fixed HTTPS origin. Never follow a URL supplied by the model or by a search result.
enum WebSearch {
  struct Hit: Codable {
    let title: String
    let link: String
    let excerpt: String
    let kind: String
  }
  struct Page: Decodable {
    struct Row: Decodable {
      let title: String
      let question_id: Int
      let answer_id: Int?
      let excerpt: String
      let item_type: String
    }
    let items: [Row]
    let backoff: Int?
  }
  enum Site: String {
    case stackoverflow, apple
    var host: String { self == .apple ? "apple.stackexchange.com" : "stackoverflow.com" }
    init(_ query: String) {
      let dev = [
        "xcode", "deriveddata", "swift", "build", "npm", "node_modules", "python", "docker",
        "cocoapods", "git", "gradle", "android", "rust", "pip", "java", "simulator",
      ]
      self =
        dev.contains(where: { query.localizedCaseInsensitiveContains($0) })
        ? .stackoverflow : .apple
    }
  }
  static func clean(_ text: String) -> String {
    text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
      .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: #"/Users/[^/\s]+"#, with: "~", options: .regularExpression)
      .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
  }
  static func matches(_ page: Page, query: String, site: Site) throws -> [Hit] {
    let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
    let ranked = page.items.compactMap { row -> (Int, Hit)? in
      guard row.question_id > 0 else { return nil }
      let title = clean(row.title)
      let snippet = clean(row.excerpt)
      var score = 0
      for word in words where word.count >= 2 {
        if title.localizedCaseInsensitiveContains(word) { score += 3 }
        if snippet.localizedCaseInsensitiveContains(word) { score += 1 }
      }
      guard score > 0 else { return nil }
      let answer = row.item_type == "answer" ? row.answer_id : nil
      let link =
        "https://" + site.host + (answer == nil ? "/q/" : "/a/") + String(answer ?? row.question_id)
      return (
        score,
        Hit(
          title: String(title.prefix(160)), link: link, excerpt: String(snippet.prefix(550)),
          kind: answer == nil ? "社区提问，不能当作结论" : "社区回答")
      )
    }.sorted { $0.0 > $1.0 }
    guard !ranked.isEmpty else { throw ConnectError("没有匹配的技术搜索结果。") }
    return ranked.prefix(5).map { $0.1 }
  }
  private actor Gate {
    var next = Date.distantPast
    func begin() throws {
      guard next <= Date() else { throw ConnectError("搜索过于频繁，请稍后再试。") }
      next = Date().addingTimeInterval(1)
    }
    func pause(_ seconds: Int) {
      next = max(next, Date().addingTimeInterval(Double(min(3600, seconds))))
    }
  }
  private static let gate = Gate()
  static func run(_ query: String) async throws -> [Hit] {
    guard ChatTools.validQuery(query) else { throw ConnectError("搜索词不合规。") }
    let site = Site(query)
    #if ORBIT_TEST
      if ProcessInfo.processInfo.environment["ORBIT_NATIVE_FIXTURE"] != nil {
        guard query == "Xcode DerivedData" else { throw ConnectError("unexpected fixture query") }
        return try matches(
          Page(
            items: [
              Page.Row(
                title: "Xcode DerivedData test", question_id: 123, answer_id: nil,
                excerpt: "fixtureWebHit", item_type: "question")
            ], backoff: nil), query: query, site: site)
      }
    #endif
    var c = URLComponents(string: "https://api.stackexchange.com/2.3/search/excerpts")!
    c.queryItems = [
      URLQueryItem(name: "site", value: site.rawValue), URLQueryItem(name: "q", value: query),
      URLQueryItem(name: "sort", value: "relevance"), URLQueryItem(name: "pagesize", value: "12"),
    ]
    c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    try await gate.begin()
    let data = try await fetch(c)
    let page = try JSONDecoder().decode(Page.self, from: data)
    if let seconds = page.backoff { await gate.pause(seconds) }
    var hits = try matches(page, query: query, site: site)
    // Pull only public answers for the ranked questions, never a result-supplied URL.
    let ids = hits.compactMap { hit -> Int? in
      guard hit.link.contains("/q/"), let id = hit.link.split(separator: "/").last else {
        return nil
      }
      return Int(id)
    }
    guard !ids.isEmpty, page.backoff == nil else { return hits }
    let path = ids.map(String.init).joined(separator: ";")
    var answers = URLComponents(
      string: "https://api.stackexchange.com/2.3/questions/" + path + "/answers")!
    answers.queryItems = [
      URLQueryItem(name: "site", value: site.rawValue),
      URLQueryItem(name: "filter", value: "withbody"), URLQueryItem(name: "sort", value: "votes"),
      URLQueryItem(name: "pagesize", value: "15"),
    ]
    do {
      let content = try await fetch(answers)
      let response = try JSONDecoder().decode(Answers.self, from: content)
      if let delay = response.backoff { await gate.pause(delay) }
      for i in hits.indices {
        guard
          let a = response.items.first(where: {
            hits[i].link == "https://" + site.host + "/q/" + String($0.question_id) && $0.score >= 0
              && $0.answer_id > 0
          })
        else { continue }
        hits[i] = Hit(
          title: hits[i].title, link: "https://" + site.host + "/a/" + String(a.answer_id),
          excerpt: String(clean(String(a.body.prefix(3500))).prefix(700)), kind: "社区回答，需核实")
      }
    } catch { try Task.checkCancellation() }
    return hits
  }
  private struct Answers: Decodable {
    struct Answer: Decodable {
      let question_id: Int
      let answer_id: Int
      let score: Int
      let body: String
    }
    let items: [Answer]
    let backoff: Int?
  }
  private static func fetch(_ c: URLComponents) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 14
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    try Task.checkCancellation()
    let (bytes, response) = try await session.bytes(from: c.url!)
    let failed = ConnectError("技术搜索暂不可用。")
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw failed }
    var data = Data()
    for try await b in bytes {
      guard data.count < 512 * 1024 else { throw failed }
      data.append(b)
    }
    return data
  }
}
