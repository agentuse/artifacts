import AppKit
import Foundation

// Compile with xcrun swiftc before running. The Swift interpreter's framework
// search paths can make a cold-launched Catalyst app load the macOS SwiftUI.
// By default exercise the same dispatch as a normal external link.
let arguments = Array(CommandLine.arguments.dropFirst())
guard (arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--universal-only")),
      let link = URL(string: arguments[0]), link.scheme == "https" else {
    fputs("Usage: verify-mac-link HTTPS_URL EXPECTED_APP_PATH [--universal-only]\n", stderr)
    exit(2)
}
let expected = URL(fileURLWithPath: arguments[1]).resolvingSymlinksInPath()
let configuration = NSWorkspace.OpenConfiguration()
configuration.requiresUniversalLinks = arguments.count == 3
configuration.activates = false
// Activation and error UI are independent. A missing handler must return an
// error to the probe, even when nobody is there to dismiss a system dialog.
configuration.promptsUserIfNeeded = false
NSWorkspace.shared.open(link, configuration: configuration) { app, error in
    if let error {
        fputs("LaunchServices failed: \(error as NSError)\n", stderr)
        exit(1)
    }
    guard let actual = app?.bundleURL?.resolvingSymlinksInPath(), actual.path == expected.path else {
        fputs("Unexpected application: \(app?.bundleURL?.path ?? "unknown")\n", stderr)
        exit(1)
    }
    print("\(link.absoluteString) opened by \(actual.path)")
    exit(0)
}
DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
    fputs("Timed out waiting for LaunchServices\n", stderr)
    exit(1)
}
RunLoop.main.run()
