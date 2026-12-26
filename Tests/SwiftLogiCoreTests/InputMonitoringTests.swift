import Testing
@testable import SwiftLogiCore

@Test func statusProbeOnlyReportsWhetherAccessIsAvailable() {
    #expect(InputMonitoringAccess.undetermined.permissionStatus == "missing")
    #expect(InputMonitoringAccess.denied.permissionStatus == "missing")
    #expect(InputMonitoringAccess.granted.permissionStatus == "granted")
}

@Test func standalonePanelRequestsOnlyBeforeTheFirstAttempt() {
    for access in [InputMonitoringAccess.denied, .undetermined] {
        #expect(access.shouldRequestOnPanel(alreadyAttempted: false))
        #expect(!access.shouldRequestOnPanel(alreadyAttempted: true))
    }
    #expect(!InputMonitoringAccess.granted.shouldRequestOnPanel(alreadyAttempted: false))
    #expect(!InputMonitoringAccess.granted.shouldRequestOnPanel(alreadyAttempted: true))
}

@Test func backgroundScansWaitForInputMonitoringApproval() {
    #expect(!InputMonitoringAccess.undetermined.canOpenDevices)
    #expect(!InputMonitoringAccess.denied.canOpenDevices)
    #expect(InputMonitoringAccess.granted.canOpenDevices)
}

@Test func firstClickRequestsInputMonitoringWithoutOpeningSettings() {
    #expect(InputMonitoringAccess.undetermined.action(alreadyRequested: false) == .request)
}

@Test func suppressedOrDeniedPromptsHaveAnExplicitFallback() {
    #expect(InputMonitoringAccess.undetermined.action(alreadyRequested: true) == .settings)
    #expect(InputMonitoringAccess.denied.action(alreadyRequested: false) == .request)
    #expect(InputMonitoringAccess.denied.action(alreadyRequested: true) == .settings)
}

@Test func grantedAccessOnlyRefreshesAndDoesNotMislabelDeviceErrors() {
    #expect(InputMonitoringAccess.granted.action(alreadyRequested: true) == .refresh)
    #expect(InputMonitoringAccess.granted.action(alreadyRequested: false) == .refresh)
    #expect(!HIDPPTransport.requiresInputMonitoring(access: .granted, accessError: true, missingReports: true))
}

@Test func unknownPermissionNeedsEvidenceOfBlockedAccess() {
    #expect(HIDPPTransport.requiresInputMonitoring(access: .undetermined, accessError: true, missingReports: true))
    #expect(!HIDPPTransport.requiresInputMonitoring(access: .undetermined, accessError: false, missingReports: true))
    #expect(HIDPPTransport.requiresInputMonitoring(access: .denied, accessError: false, missingReports: true))
}
