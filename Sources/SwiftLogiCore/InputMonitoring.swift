import IOKit

public enum InputMonitoringAccess: String, Sendable {
    case undetermined, denied, granted

    public static var current: Self {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: .granted
        case kIOHIDAccessTypeDenied: .denied
        default: .undetermined
        }
    }

    public enum Action: Sendable { case request, settings, refresh }

    public func action(alreadyRequested: Bool) -> Action {
        // IOHID can report denied while TCC has no decision on file.
        // Give macOS one chance to present its own prompt on an explicit click.
        if self == .granted { return .refresh }
        return alreadyRequested ? .settings : .request
    }

    // Opening a device can implicitly request access before the user clicks.
    public var canOpenDevices: Bool { self == .granted }

    public var permissionStatus: String { self == .granted ? "granted" : "missing" }

    public func shouldRequestOnPanel(alreadyAttempted: Bool) -> Bool {
        self != .granted && !alreadyAttempted
    }

    // The consent dialog can block until the user responds. Keep the menu
    // and ToolHub status requests responsive while the system owns the prompt.
    public static func request() async -> Bool {
        await Task.detached(priority: .userInitiated) { requestSynchronously() }.value
    }

    private static func requestSynchronously() -> Bool {
        guard current != .granted else { return true }
        return IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }
}
