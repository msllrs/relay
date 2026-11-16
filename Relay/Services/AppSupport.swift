import Foundation

/// Where Relay keeps its data (capture history, history images, MCP bridge).
/// Dev builds get their own folder so testing one can't rewrite production's
/// history or the bridge Claude Code reads.
enum AppSupport {
    static let devBundleIdentifier = "com.msllrs.relay.dev"

    /// The folder for the running app.
    static let current = directory(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// Unbundled binaries (nil id) fall back to production's folder.
    /// `RelayMCPServer.swift` mirrors this rule — keep the two in sync.
    static func directory(bundleIdentifier: String?) -> URL {
        let folder = bundleIdentifier == devBundleIdentifier ? "Relay Dev" : "Relay"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true)
    }
}
