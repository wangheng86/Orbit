import Foundation

typealias Object = Wire.Object
var fd: Int32 = -1
func closeSession() {
  if fd >= 0 {
    close(fd)
    fd = -1
  }
}
func query(_ tool: String, _ args: Object) -> Object {
  guard Wire.valid(tool, args) else { return Wire.error("INVALID_ARGUMENTS") }
  if fd < 0 {
    fd = orbit_dial()
    guard fd >= 0 else { return Wire.error("OPEN_ORBIT_AND_ENABLE_MCP") }
    guard orbit_trusted(fd, 1) == 1 else {
      closeSession()
      return Wire.error("UNTRUSTED_HOST")
    }
  }
  let id = UUID().uuidString
  guard Wire.send(fd, ["version": Wire.version, "id": id, "tool": tool, "arguments": args]),
    let reply = Wire.read(fd), reply["id"] as? String == id, let result = reply["result"] as? Object
  else {
    closeSession()
    return Wire.error("DISCONNECTED")
  }
  return result
}
func json(_ item: Any) -> String {
  guard let data = try? JSONSerialization.data(withJSONObject: item, options: [.sortedKeys]) else {
    return "{}"
  }
  return String(decoding: data, as: UTF8.self)
}
func emit(_ item: Object) {
  print(json(item))
  fflush(stdout)
}
func serve() {
  var initialized = false
  while let line = readLine() {
    guard line.utf8.count <= 262144,
      let msg = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? Object,
      let method = msg["method"] as? String, msg["jsonrpc"] as? String == "2.0"
    else {
      emit([
        "jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"],
      ])
      continue
    }
    guard let id = msg["id"] else { continue }
    let params = msg["params"] as? Object ?? [:]
    func reply(_ value: Object) { emit(["jsonrpc": "2.0", "id": id, "result": value]) }
    func fail(_ code: Int, _ message: String) {
      emit(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }
    if method == "initialize" {
      let requested = params["protocolVersion"] as? String ?? ""
      let supported = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
      closeSession()
      initialized = true
      reply([
        "protocolVersion": supported.contains(requested) ? requested : supported.last!,
        "capabilities": ["tools": ["listChanged": false]],
        "serverInfo": ["name": "orbit", "version": "2.0.0-alpha.2"],
      ])
    } else if method == "ping" {
      reply([:])
    } else if !initialized {
      fail(-32002, "Not initialized")
    } else if method == "tools/list" {
      let list: [Object] = Wire.tools.keys.sorted().map { name in
        var props = Object()
        for k in Wire.allowed(name) { props[k] = Wire.schema(k) }
        let schema: Object = [
          "type": "object", "properties": props, "additionalProperties": false,
          "required": Wire.required(name),
        ]
        return ["name": name, "description": Wire.tools[name]!, "inputSchema": schema]
      }
      reply(["tools": list])
    } else if method == "tools/call" {
      guard let name = params["name"] as? String,
        let args = (params["arguments"] ?? Object()) as? Object, Wire.valid(name, args)
      else {
        fail(-32602, "Unknown tool or invalid arguments")
        continue
      }
      let result = query(name, args)
      reply([
        "content": [["type": "text", "text": json(result)]], "isError": result["error"] != nil,
      ])
    } else {
      fail(-32601, "Method not found")
    }
  }
}
let argv = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--json" }
if argv == ["mcp", "serve"] {
  serve()
} else if argv == ["--version"] {
  print("Orbit 2.0.0-alpha.2")
} else if argv == ["--help"] || argv.isEmpty {
  print(
    "orbit status | summary | children [1-200] | mcp serve | --version\nUse --json for machine-readable output. Approve queries in Orbit."
  )
} else {
  guard let command = argv.first, ["status", "summary", "children"].contains(command),
    argv.count == 1
      || (command == "children" && argv.count == 2 && (1...200).contains(Int(argv[1]) ?? 0))
  else {
    emit(Wire.error("INVALID_ARGUMENTS"))
    exit(2)
  }
  var result = query(command == "status" ? "orbit_status" : "orbit_request_access", [:])
  if result["error"] == nil && command != "status" {
    result = query("orbit_" + command, argv.count == 2 ? ["limit": Int(argv[1])!] : [:])
  }
  if CommandLine.arguments.contains("--json") || result["error"] != nil {
    emit(result)
  } else if let items = result["items"] as? [Object] {
    for i in items {
      print(
        i["bytes"] ?? 0, (i["name"] as? String)?.debugDescription ?? (i["kind"] as? String ?? ""))
    }
  } else {
    for k in result.keys.sorted() { print(k, result[k]!) }
  }
  if result["error"] != nil { exit(1) }
}
closeSession()
