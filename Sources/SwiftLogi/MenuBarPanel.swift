import AppKit
import SwiftUI

@MainActor
final class MenuBarPanel: NSObject, NSWindowDelegate {
    static let width: CGFloat = 344

    private final class KeyablePanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }

    private let panel: NSPanel
    private var anchor = NSRect.zero
    private var height: CGFloat = 160
    private var localMonitor: Any?
    private var globalMonitor: Any?

    init(state: LogiState) {
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 160),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.delegate = self
        panel.title = "SwiftLogi"
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.isMovable = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)

        let hosting = NSHostingView(rootView: DevicePanelView(state: state) { [weak self] height in
            self?.refit(height)
        })
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    var isVisible: Bool { panel.isVisible }

    func show(below rect: NSRect?, onBackToHub: (() -> Void)? = nil) {
        if let hosting = panel.contentView as? NSHostingView<DevicePanelView> {
            hosting.rootView.onBackToHub = onBackToHub
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        anchor = rect ?? NSRect(x: visible.maxX - 20, y: visible.maxY + 2, width: 1, height: 1)
        if let content = panel.contentView {
            content.layoutSubtreeIfNeeded()
            let fittingHeight = content.fittingSize.height
            if fittingHeight > 1 { height = ceil(fittingHeight) }
        }
        position()
        panel.orderFrontRegardless()
        panel.makeKey()
        installDismissalMonitors()
        panel.invalidateShadow()
    }

    func hide() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    func windowDidResignKey(_ notification: Notification) {
        // A menu bar click can make the panel resign key before its action fires.
        // The event monitor or the button handles that click.
        if !anchor.contains(NSEvent.mouseLocation) { hide() }
    }

    private func installDismissalMonitors() {
        guard localMonitor == nil, globalMonitor == nil else { return }
        let mouseDown: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDown.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53, event.window == panel {
                    hide()
                    return nil
                }
            } else if event.window != panel && !anchor.contains(NSEvent.mouseLocation) {
                hide()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDown) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.hide()
            }
        }
    }

    private func refit(_ newHeight: CGFloat) {
        guard newHeight.isFinite, newHeight > 1, ceil(newHeight) != height else { return }
        height = ceil(newHeight)
        if panel.isVisible {
            position()
            panel.invalidateShadow()
        }
    }

    private func position() {
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        guard let screen = NSScreen.screens.first(where: {
            $0.frame.contains(center) || $0.frame.intersects(anchor)
        }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = Self.width
        let x = max(visible.minX + 6, min(anchor.midX - width / 2, visible.maxX - width - 6))
        let y = max(visible.minY + 6, min(anchor.minY - 5, visible.maxY) - height)
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: panel.isVisible)
    }
}
