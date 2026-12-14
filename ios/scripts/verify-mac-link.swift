#!/usr/bin/env swift
import AppKit
import Foundation

// Probe LaunchServices with the URL an agent actually printed. Requiring a
// universal link makes a browser fallback fail instead of looking like success.
guard CommandLine.arguments.count == 3,
      let link = URL(string: CommandLine.arguments[1]), link.scheme == "https" else {
    fputs("Usage: swift verify-mac-link.swift HTTPS_VIEWER_URL INSTALLED_APP_PATH\n", stderr)
    exit(2)
}
let expected = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
let configuration = NSWorkspace.OpenConfiguration()
configuration.requiresUniversalLinks = true
configuration.activates = false
NSWorkspace.shared.open(link, configuration: configuration) { app, error in
    if let error {
        fputs("Universal link failed: \(error as NSError)\n", stderr)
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
