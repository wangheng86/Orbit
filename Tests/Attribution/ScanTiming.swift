import AppKit

// Fixture for the isolated optimized A/B builds, never part of the deployed app.
@MainActor enum AlphaCheck {
  static func run(_ map: MapView) async {
    map.window?.orderOut(nil)
    let limited = CommandLine.arguments.contains("--limited")
    map.limited = limited
    let start = ProcessInfo.processInfo.systemUptime
    map.start(URL(fileURLWithPath: "/System/Volumes/Data"))
    while map.scanning { try? await Task.sleep(nanoseconds: 2_000_000) }
    guard let count = map.lastCount, map.lastScope == limited, count > 0 else { exit(2) }
    map.window?.contentView?.layoutSubtreeIfNeeded()
    let ready = ProcessInfo.processInfo.systemUptime - start
    #if WITH_ATTRIBUTION
      precondition(!map.inspector.hasAttributionIndex && map.inspector.attribution == nil)
    #endif
    #if WITH_OVERVIEW
      precondition(map.recent.overview == nil && map.recent.applications.isEnabled)
    #endif
    var rss = rusage()
    getrusage(RUSAGE_SELF, &rss)
    print(
      "\(limited),\(map.elapsed.split(separator:" ")[0]),\(ready),\(count),\(map.root.size),\(rss.ru_maxrss)"
    )
    exit(0)
  }
}
