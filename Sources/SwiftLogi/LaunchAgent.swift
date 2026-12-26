import Foundation

enum LaunchAgent {
    private static let label = "com.personal.swiftlogi"
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
        .appendingPathComponent("\(label).plist")

    static var enabled: Bool { FileManager.default.fileExists(atPath: url.path) }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // launchd runs a one-shot opener, so turning this off never terminates SwiftLogi.
            let agent: [String: Any] = [
                "Label": label,
                "ProgramArguments": ["/usr/bin/open", "-g", "/Applications/SwiftLogi.app"],
                "LimitLoadToSessionType": "Aqua",
                "RunAtLoad": true
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
        } else if self.enabled {
            try FileManager.default.removeItem(at: url)
        }
    }
}
