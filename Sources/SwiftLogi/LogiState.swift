import AppKit
import OSLog
import SwiftUI
import SwiftLogiCore
import UserNotifications

@MainActor
final class LogiState: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var snapshot = DeviceSnapshot.empty
    @Published var preferredDeviceID: String?
    @Published private(set) var refreshing = false
    @Published private(set) var writing = false
    @Published private(set) var legacyConflict = false
    @Published private(set) var batteryAlerts = UserDefaults.standard.bool(forKey: "batteryAlerts")
    @Published private(set) var launchAtLogin = LaunchAgent.enabled
    @Published private(set) var message: String?

    @Published private(set) var access = InputMonitoringAccess.current
    @Published private var requestedAccess = false
    var accessAction: InputMonitoringAccess.Action { access.action(alreadyRequested: requestedAccess) }
    var onDismissForAuthorization: (() -> Void)?
    private var accessWatch: Task<Void, Never>?
    private var askingForAccess = false
    private static let attemptedKey = "inputMonitoringRequestAttempted"
    private var guidance: NSAlert?
    private let permissionLog = Logger(subsystem: "com.personal.swiftlogi", category: "InputMonitoring")
    var onStatusChange: (() -> Void)?
    private var pendingFullRefresh = false
    private var batteryTimer: Timer?
    private var pendingHotplug: Task<Void, Never>?
    private var requestingNotifications = false
    private var alertedDevices: Set<String> = []

    private lazy var manager = HIDPPDeviceManager { [weak self] in
        Task { @MainActor [weak self] in self?.handleHotplug() }
    }

    var selected: LogitechDevice? {
        snapshot.devices.first { $0.id == preferredDeviceID } ??
            snapshot.devices.first(where: \.online) ?? snapshot.devices.first
    }

    var onlineCount: Int { snapshot.devices.count(where: \.online) }

    var summary: String {
        if snapshot.inputMonitoringRequired { return "需要输入监控权限" }
        let online = snapshot.devices.filter(\.online)
        let included = online.isEmpty ? snapshot.devices : online
        guard !included.isEmpty else { return refreshing ? "正在读取罗技设备" : "未检测到罗技设备" }
        var parts = included.prefix(3).map { device in
            if !device.online { return "\(device.shortName) 休眠" }
            guard device.batteryIsFresh, let battery = device.battery, let percent = battery.percent else {
                return device.shortName
            }
            return "\(device.shortName) \(battery.estimated ? "~" : "")\(percent)%"
        }
        if included.count > 3 { parts.append("+\(included.count - 3)") }
        return parts.joined(separator: " · ")
    }

    var statusPayload: [String: Any] {
        [
            "deviceCount": snapshot.devices.count,
            "onlineCount": onlineCount,
            "summary": summary,
            "lowestBattery": snapshot.devices.filter { $0.online && $0.batteryIsFresh }
                .compactMap { $0.battery?.percent }.min() ?? -1,
            "inputMonitoring": access.rawValue,
            "inputMonitoringRequired": snapshot.inputMonitoringRequired,
            "legacyConflict": legacyConflict
        ]
    }

    private static let legacyIDs = ["org.openlogi.openlogi", "org.openlogi.agent"]

    func start() {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
        legacyConflict = !legacyApplications().isEmpty
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(workspaceApplicationChanged(_:)),
                              name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceApplicationChanged(_:)),
                              name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(workspaceWoke(_:)),
                              name: NSWorkspace.didWakeNotification, object: nil)

        let timer = Timer(timeInterval: 5 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(batteryOnly: true) }
        }
        timer.tolerance = 30
        RunLoop.main.add(timer, forMode: .common)
        batteryTimer = timer
        refresh()
    }

    func stop() {
        guidance?.window.orderOut(nil)
        guidance = nil
        accessWatch?.cancel()
        accessWatch = nil
        batteryTimer?.invalidate()
        batteryTimer = nil
        pendingHotplug?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func refresh(batteryOnly: Bool = false, clearMessage: Bool = false) {
        if !batteryOnly { launchAtLogin = LaunchAgent.enabled }
        if clearMessage { message = nil }
        if refreshing || writing {
            pendingFullRefresh = pendingFullRefresh || !batteryOnly
            return
        }
        refreshing = true
        Task { [weak self, manager] in
            let result = await manager.refresh(batteryOnly: batteryOnly)
            guard let self else { return }
            accept(result)
            refreshing = false
            updateLegacyConflict()
            onStatusChange?()
            runPendingRefresh()
        }
    }

    func apply(_ change: DeviceChange, to id: String) {
        guard !writing, !refreshing else { return }
        message = nil
        writing = true
        Task { [weak self, manager] in
            do {
                let result = try await manager.apply(change, to: id)
                self?.accept(result)
                if case .host = change { self?.pendingFullRefresh = true }
            } catch {
                self?.message = "设置失败 · \(error.localizedDescription)"
                self?.pendingFullRefresh = true
            }
            guard let self else { return }
            writing = false
            onStatusChange?()
            runPendingRefresh()
        }
    }

    func quitLegacy() {
        // Terminate the GUI first, then its independent agent.
        let apps = legacyApplications()
        let accepted = apps.map { $0.terminate() }
        if accepted.contains(false) {
            message = "OpenLogi 未接受退出请求"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1)) { [weak self] in
            self?.updateLegacyConflict()
        }
    }

    // Only the standalone menu icon uses this automatic path. Launching the
    // app or reading its status from ToolHub must stay silent.
    func requestOnFirstPanelIfNeeded() -> Bool {
        let attempted = UserDefaults.standard.bool(forKey: Self.attemptedKey)
        guard InputMonitoringAccess.current.shouldRequestOnPanel(alreadyAttempted: attempted) else { return false }
        openInputMonitoring()
        return true
    }

    func openInputMonitoring() {
        guard !askingForAccess else { return }
        access = .current
        let action = accessAction
        if action == .refresh { refresh(clearMessage: true); return }
        askingForAccess = true
        if action == .request { UserDefaults.standard.set(true, forKey: Self.attemptedKey) }
        onDismissForAuthorization?()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { askingForAccess = false }
            if action == .settings {
                showPermissionHelp()
                showInputSettings()
            } else {
                NSApp.activate(ignoringOtherApps: true)
                for _ in 0..<20 where !NSApp.isActive {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                let granted = await InputMonitoringAccess.request()
                permissionLog.notice("HID request returned \(granted), active=\(NSApp.isActive)")
                requestedAccess = !granted
                // A suppressed request can return immediately with no alert.
                // Present guidance out of the way without taking focus.
                if !granted {
                    try? await Task.sleep(for: .milliseconds(1200))
                    if InputMonitoringAccess.current != .granted {
                        showPermissionHelp()
                    }
                }
            }
            watchInputMonitoring()
        }
    }

    private func showPermissionHelp() {
        if let guidance { guidance.window.orderFrontRegardless(); return }
        let alert = NSAlert()
        alert.messageText = "SwiftLogi 需要输入监控权限"
        alert.informativeText = "macOS 尚未允许读取罗技设备。请在「输入监控」中打开 SwiftLogi。若列表为空，可将下方的应用图标拖入列表，再确认授权。"
        let settings = alert.addButton(withTitle: "打开输入监控")
        settings.target = self
        settings.action = #selector(showInputSettings)
        let dismiss = alert.addButton(withTitle: "稍后")
        dismiss.target = self
        dismiss.action = #selector(dismissGuidance)
        let path = PermissionAppPath(frame: NSRect(x: 0, y: 0, width: 290, height: 28))
        path.url = Bundle.main.bundleURL
        if let app = path.pathItems.last { path.pathItems = [app] }
        path.isEditable = false
        path.delegate = path
        path.toolTip = "将 SwiftLogi 拖入输入监控列表"
        path.setDraggingSourceOperationMask(.copy, forLocal: false)
        alert.accessoryView = path
        guidance = alert
        alert.layout()
        let window = alert.window
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        if let bounds = (NSScreen.main ?? window.screen)?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: bounds.minX + 16, y: bounds.maxY - 44))
        }
        window.orderFrontRegardless()
        permissionLog.notice("Showing SwiftLogi permission guidance, visible=\(window.isVisible)")
    }

    @objc private func dismissGuidance() {
        guidance?.window.orderOut(nil)
        guidance = nil
    }

    @objc private func showInputSettings() {
        if let window = guidance?.window, let bounds = window.screen?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: bounds.minX + 16, y: bounds.maxY - 44))
        }
        for pane in ["com.apple.settings.PrivacySecurity.extension", "com.apple.preference.security"] {
            if let url = URL(string: "x-apple.systempreferences:\(pane)?Privacy_ListenEvent"),
               NSWorkspace.shared.open(url) { return }
        }
        message = "请打开系统设置 → 隐私与安全性 → 输入监控"
    }

    private func watchInputMonitoring() {
        accessWatch?.cancel()
        accessWatch = Task { @MainActor [weak self] in
            for _ in 0..<120 {
                guard !Task.isCancelled, let self else { return }
                let status = InputMonitoringAccess.current
                if status != access { access = status; onStatusChange?() }
                if status == .granted {
                    requestedAccess = false
                    dismissGuidance()
                    refresh(clearMessage: true)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAgent.setEnabled(enabled)
            message = nil
        } catch {
            message = "无法保存开机自启 · \(error.localizedDescription)"
        }
        launchAtLogin = LaunchAgent.enabled
    }

    func setBatteryAlerts(_ enabled: Bool) {
        guard !requestingNotifications else { return }
        if !enabled {
            saveBatteryAlerts(false)
            alertedDevices.removeAll()
            return
        }
        guard Bundle.main.bundleIdentifier != nil else { return }
        requestingNotifications = true
        Task { [weak self] in
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            guard let self else { return }
            requestingNotifications = false
            saveBatteryAlerts(granted)
            message = granted ? nil : "请在系统设置的通知中允许 SwiftLogi"
            checkLowBattery()
        }
    }

    private func accept(_ value: DeviceSnapshot) {
        snapshot = value
        access = .current
        if access == .granted {
            requestedAccess = false
            dismissGuidance()
        }
        checkLowBattery()
    }

    private func saveBatteryAlerts(_ enabled: Bool) {
        batteryAlerts = enabled
        UserDefaults.standard.set(enabled, forKey: "batteryAlerts")
    }

    private func checkLowBattery() {
        guard batteryAlerts, Bundle.main.bundleIdentifier != nil else { return }
        alertedDevices.formIntersection(snapshot.devices.map(\.id))
        for device in snapshot.devices where device.online && device.batteryIsFresh {
            guard let battery = device.battery, let percent = battery.percent else { continue }
            guard battery.isLow else {
                alertedDevices.remove(device.id)
                continue
            }
            guard alertedDevices.insert(device.id).inserted else { continue }
            let content = UNMutableNotificationContent()
            content.title = "\(device.name) 电量低"
            content.body = "剩余电量 \(battery.estimated ? "约 " : "")\(percent)%"
            let request = UNNotificationRequest(identifier: device.id, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list] }

    private func handleHotplug() {
        pendingHotplug?.cancel()
        pendingHotplug = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func runPendingRefresh() {
        guard pendingFullRefresh else { return }
        pendingFullRefresh = false
        refresh()
    }

    private func legacyApplications() -> [NSRunningApplication] {
        Self.legacyIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
            .filter { !$0.isTerminated }
    }

    private func updateLegacyConflict() {
        let detected = !legacyApplications().isEmpty
        guard legacyConflict != detected else { return }
        legacyConflict = detected
        onStatusChange?()
    }

    @objc private nonisolated func workspaceApplicationChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              let id = app.bundleIdentifier, id == "org.openlogi.openlogi" || id == "org.openlogi.agent" else { return }
        Task { @MainActor [weak self] in self?.updateLegacyConflict() }
    }

    @objc private nonisolated func workspaceWoke(_ note: Notification) {
        Task { @MainActor [weak self] in self?.refresh() }
    }
}

// Restrict the drag source to this app, even with System Settings in front.
@MainActor
private final class PermissionAppPath: NSPathControl, NSPathControlDelegate {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func pathControl(_ pathControl: NSPathControl, shouldDrag pathItem: NSPathControlItem,
                     with pasteboard: NSPasteboard) -> Bool {
        // NSPathControl can strip the directory URL's trailing slash.
        guard pathItem.url?.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path else { return false }
        pasteboard.setString(Bundle.main.bundleURL.absoluteString, forType: .fileURL)
        return true
    }
}

extension LogitechDevice {
    var shortName: String {
        switch wirelessProductID {
        case 0x409f: "G502 X"
        case 0xb378: "MX Keys S"
        case 0x40a9: "PRO X 2"
        default: name
        }
    }
}

extension DeviceKind {
    var symbol: String {
        switch self {
        case .keyboard: "keyboard"
        case .mouse: "computermouse"
        case .other: "usb"
        }
    }
}
