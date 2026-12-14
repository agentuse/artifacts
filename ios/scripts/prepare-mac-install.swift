import AppKit
import Foundation

// A running Xcode copy can receive an open even after another copy is installed.
let identifier = "io.agentuse.artifacts"
let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
if running.contains(where: { $0.isActive }) {
    fputs("Artifacts is in use. Finish the active session before replacing the app.\n", stderr)
    exit(1)
}
for app in running {
    guard app.terminate() else {
        fputs("Artifacts declined to quit.\n", stderr)
        exit(1)
    }
}
let deadline = Date().addingTimeInterval(15)
while running.contains(where: { !$0.isTerminated }) {
    guard Date() < deadline else {
        fputs("Timed out waiting for Artifacts to quit.\n", stderr)
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
