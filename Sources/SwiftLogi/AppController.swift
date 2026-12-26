import AppKit
import OSLog

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    var requestInputOnLaunch = false
    private let state = LogiState()
    private let log = Logger(subsystem: "com.personal.swiftlogi", category: "ToolHub")
    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private lazy var toolHub = ToolHubBridge(
        tool: "swiftlogi",
        onMergedMode: { [weak self] merged in self?.setMergedMode(merged) },
        onRequestStatus: { [weak self] in self?.publishStatus() },
        onCommand: { [weak self] command, anchor in self?.handleCommand(command, anchor: anchor) }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.onStatusChange = { [weak self] in self?.publishStatus() }
        state.onDismissForAuthorization = { [weak self] in self?.panel?.hide() }
        state.start()
        toolHub.start()
        MacUpdater.shared.start()
        if requestInputOnLaunch { state.openInputMonitoring() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        panel?.hide()
        state.stop()
        toolHub.stop()
    }

    private func setMergedMode(_ merged: Bool) {
        panel?.hide()
        if merged {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
        } else if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "SwiftLogi")
            item.button?.image?.isTemplate = true
            item.button?.toolTip = "SwiftLogi · \(state.summary)"
            item.button?.setAccessibilityLabel("SwiftLogi")
            item.button?.target = self
            item.button?.action = #selector(statusItemPressed)
            statusItem = item
        }
        log.info("Merged mode: \(merged, privacy: .public), status item visible: \(self.statusItem?.isVisible == true, privacy: .public)")
    }

    private func publishStatus() {
        statusItem?.button?.toolTip = "SwiftLogi · \(state.summary)"
        toolHub.publish(state.statusPayload)
    }

    @objc private func statusItemPressed() {
        if panel?.isVisible == true {
            panel?.hide()
        } else if !state.requestOnFirstPanelIfNeeded() {
            showPanel(anchor: nil)
        }
    }

    private func statusAnchor() -> NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func showPanel(anchor: NSRect?, onBackToHub: (() -> Void)? = nil) {
        let view = panel ?? MenuBarPanel(state: state)
        panel = view
        view.show(below: anchor ?? statusAnchor(), onBackToHub: onBackToHub)
        state.refresh()
    }

    private func handleCommand(_ command: String, anchor: NSRect?) {
        switch command {
        case "openPanel":
            showPanel(anchor: anchor) { [weak self] in
                guard let self else { return }
                self.panel?.hide()
                self.toolHub.returnToHub()
            }
        case "requestPermission": state.openInputMonitoring()
        case "closePanel": panel?.hide()
        case "refresh": state.refresh(clearMessage: true)
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
}
