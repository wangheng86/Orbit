import CoreGraphics
import Foundation

// Observe the first on-screen standard window of each signed --check process.
// Only the test process's PID and layer are used; no screen content is captured.
let programs = Array(CommandLine.arguments.dropFirst())
precondition(programs.count == 2)
for round in 0..<6 {
  for index in [round % 2, 1 - round % 2] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: programs[index])
    process.arguments = ["--check"]
    process.standardOutput = FileHandle.nullDevice
    let now = { ProcessInfo.processInfo.systemUptime }
    let start = now()
    try process.run()
    var elapsed: Double?
    while process.isRunning && now() - start < 15 {
      let visible = autoreleasepool {
        let rows =
          CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return rows?.contains {
          $0[kCGWindowOwnerPID as String] as? Int32 == process.processIdentifier
            && $0[kCGWindowLayer as String] as? Int == 0
        } == true
      }
      if visible {
        elapsed = (now() - start) * 1000
        break
      }
      usleep(3000)
    }
    process.waitUntilExit()
    guard let elapsed, process.terminationStatus == 0 else {
      print("unavailable", index, process.terminationStatus)
      exit(1)
    }
    print(round, index, elapsed)
    fflush(stdout)
  }
}
