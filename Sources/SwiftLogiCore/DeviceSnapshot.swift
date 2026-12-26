import Foundation

public enum DeviceTransport: String, Encodable, Sendable {
    case bolt = "Logi Bolt"
    case lightspeed = "Lightspeed"
    case unifying = "Unifying"
    case usb = "USB"
    case bluetooth = "BLE"

    init(productID: UInt16, hidTransport: String) {
        switch productID {
        case 0xc548: self = .bolt
        case 0xc547, 0xc54d, 0xc539, 0xc53f, 0xc545: self = .lightspeed
        case 0xc52b: self = .unifying
        default: self = hidTransport.localizedCaseInsensitiveContains("Bluetooth") ? .bluetooth : .usb
        }
    }

    var receiverSlots: ClosedRange<UInt8>? {
        switch self {
        case .bolt, .unifying: 1...6
        case .lightspeed: 1...2
        case .usb, .bluetooth: nil
        }
    }
}

public enum DeviceKind: String, Encodable, Sendable {
    case keyboard, mouse, other
}

public struct Receiver: Encodable, Sendable, Identifiable {
    public let id: UInt64
    public let vendorID: UInt16
    public let productID: UInt16
    public let serial: String?
    public let transport: DeviceTransport

    public var name: String { "\(transport.rawValue) Receiver" }
}

public enum BatteryState: String, Encodable, Sendable {
    case discharging, charging, full, externalPower, fault, unknown
}

public struct BatteryReading: Encodable, Sendable, Equatable {
    public let percent: Int?
    public let state: BatteryState
    public let estimated: Bool

    public var isLow: Bool {
        guard let percent, state != .charging, state != .full, state != .externalPower else { return false }
        return percent <= 15
    }
}

public struct DPISettings: Encodable, Sendable, Equatable {
    public let current: Int
    public let supported: [Int]
    public let sensorCount: Int
}

public struct ReportRateSettings: Encodable, Sendable, Equatable {
    public let hertz: Int
    public let supported: [Int]
}

public struct BacklightSettings: Encodable, Sendable, Equatable {
    public let enabled: Bool
    public let level: Int?
    public let levels: [Int]
    public let automatic: Bool
}

public struct WheelSettings: Encodable, Sendable, Equatable {
    public let highResolution: Bool?
    public let inverted: Bool?
}

public struct HostSettings: Encodable, Sendable, Equatable {
    public let count: Int
    public let current: Int
    public let switchable: [Int]
}

public struct OnboardProfiles: Encodable, Sendable, Equatable {
    public let enabled: Bool
    public let count: Int
    public let active: Int?
}

public struct HIDFeature: Encodable, Sendable, Equatable {
    public let id: UInt16
    public let index: UInt8
    public let version: UInt8
}

public struct LogitechDevice: Encodable, Sendable, Identifiable {
    public var id: String { "\(interfaceID):\(deviceIndex)" }
    public let interfaceID: UInt64
    public let productID: UInt16
    public let deviceIndex: UInt8
    public let transport: DeviceTransport
    public var wirelessProductID: UInt16?
    public var name: String
    public var kind: DeviceKind
    public var online = false
    public var hidppVersion: String?
    public var features: [HIDFeature] = []
    public var battery: BatteryReading?
    public var batteryIsFresh = false
    public var dpi: DPISettings?
    public var reportRate: ReportRateSettings?
    public var fnLock: Bool?
    public var backlight: BacklightSettings?
    public var wheel: WheelSettings?
    public var hosts: HostSettings?
    public var onboardProfiles: OnboardProfiles?
}

public struct DeviceSnapshot: Encodable, Sendable {
    public let receivers: [Receiver]
    public let devices: [LogitechDevice]
    public let inputMonitoringRequired: Bool
    public let hidError: String?

    public static let empty = DeviceSnapshot(
        receivers: [], devices: [], inputMonitoringRequired: false, hidError: nil
    )
}

public enum DeviceChange: Sendable {
    case dpi(Int)
    case reportRate(Int)
    case fnLock(Bool)
    case backlight(Bool)
    case backlightLevel(Int)
    case highResolutionWheel(Bool)
    case invertedWheel(Bool)
    case host(Int)
    case onboardMode(Bool)
}
