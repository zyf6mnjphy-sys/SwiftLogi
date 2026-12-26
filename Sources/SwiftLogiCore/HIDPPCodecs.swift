import Foundation

enum FeatureID: UInt16, CaseIterable {
    case featureSet = 0x0001
    case nameAndType = 0x0005
    case batteryStatus = 0x1000
    case batteryVoltage = 0x1001
    case unifiedBattery = 0x1004
    case changeHost = 0x1814
    case hostsInfo = 0x1815
    case backlight = 0x1981
    case backlight2 = 0x1982
    case wheel = 0x2121
    case dpi = 0x2201
    case extendedDPI = 0x2202
    case fnInversion = 0x40a0
    case fnInversionWithDefault = 0x40a2
    case multiHostFn = 0x40a3
    case reportRate = 0x8060
    case extendedReportRate = 0x8061
    case onboardProfiles = 0x8100
}

extension UInt16 {
    var bigEndianBytes: [UInt8] { [UInt8(self >> 8), UInt8(truncatingIfNeeded: self)] }
}

extension Array where Element == UInt8 {
    func word(at offset: Int) throws -> UInt16 {
        guard count >= offset + 2 else { throw HIDPPError.malformedReply }
        return UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
    }
}

enum HIDPPCodec {
    static func name(_ bytes: [UInt8], length: Int) throws -> String {
        guard length > 0, bytes.count >= length,
              let value = String(bytes: bytes.prefix(length), encoding: .utf8) else {
            throw HIDPPError.malformedReply
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard !trimmed.isEmpty else { throw HIDPPError.malformedReply }
        return trimmed
    }

    static func deviceKind(_ wire: UInt8) -> DeviceKind {
        switch wire {
        case 0, 2: .keyboard
        case 3, 4, 5: .mouse
        default: .other
        }
    }

    private static func chargingState(_ value: UInt8) -> BatteryState {
        switch value {
        case 0: .discharging
        case 1, 2, 4: .charging
        case 3: .full
        case 5...7: .fault
        default: .unknown
        }
    }

    static func unifiedBattery(_ payload: [UInt8], capabilities: [UInt8]?) throws -> BatteryReading {
        guard payload.count >= 3 else { throw HIDPPError.malformedReply }
        let reportsPercent = capabilities.flatMap { $0.count >= 2 ? $0[1] & 0x02 != 0 : nil }
        let hasPercent = reportsPercent ?? (payload[0] > 0)
        let percent = hasPercent && payload[0] <= 100 ? Int(payload[0]) : nil
        return BatteryReading(percent: percent, state: chargingState(payload[2]), estimated: false)
    }

    static func batteryStatus(_ payload: [UInt8]) throws -> BatteryReading {
        guard payload.count >= 3 else { throw HIDPPError.malformedReply }
        let state = chargingState(payload[2])
        let measurable = payload[0] <= 100 && (payload[0] > 0 || state == .discharging)
        let percent = state == .full ? 100 : (measurable ? Int(payload[0]) : nil)
        return BatteryReading(percent: percent, state: state, estimated: false)
    }

    static func batteryVoltage(_ payload: [UInt8]) throws -> BatteryReading {
        guard payload.count >= 3 else { throw HIDPPError.malformedReply }
        let millivolts = Int(try payload.word(at: 0))
        guard (2_500...5_000).contains(millivolts) else { throw HIDPPError.malformedReply }
        let flags = payload[2]
        let state: BatteryState
        if flags & 0x80 == 0 {
            state = .discharging
        } else {
            switch flags & 0x07 {
            case 0: state = .charging
            case 1: state = .full
            case 2: state = .externalPower
            default: state = .unknown
            }
        }
        // This feature reports voltage only. Estimate against a single-cell Li-ion curve.
        let curve = [(3_400, 0), (3_600, 5), (3_700, 15), (3_750, 30), (3_800, 50),
                     (3_900, 70), (4_000, 85), (4_100, 95), (4_200, 100)]
        var percent = 100
        for (low, high) in zip(curve, curve.dropFirst()) where millivolts <= high.0 {
            percent = low.1 + max(0, millivolts - low.0) * (high.1 - low.1) / (high.0 - low.0)
            break
        }
        return BatteryReading(percent: state == .full ? 100 : percent, state: state, estimated: true)
    }

    static func dpiValues(_ bytes: [UInt8], terminated: Bool = false) throws -> [Int] {
        var offset = 0
        var values: [Int] = []
        while offset + 1 < bytes.count {
            let word = try bytes.word(at: offset)
            offset += 2
            if word == 0 {
                guard !values.isEmpty else { throw HIDPPError.malformedReply }
                return Array(Set(values)).sorted()
            }
            if word & 0xe000 == 0xe000 {
                let step = Int(word & 0x1fff)
                let end = Int(try bytes.word(at: offset))
                guard let start = values.last, step > 0, end >= start, end < 0xe000 else {
                    throw HIDPPError.malformedReply
                }
                values.append(contentsOf: stride(from: start + step, to: end, by: step))
                values.append(end)
                offset += 2
            } else {
                values.append(Int(word))
            }
        }
        guard !terminated, !values.isEmpty else { throw HIDPPError.malformedReply }
        return Array(Set(values)).sorted()
    }

    static func currentDPI(_ payload: [UInt8]) throws -> Int {
        guard payload.first == 0 else { throw HIDPPError.malformedReply }
        let value = try payload.word(at: 1)
        let dpi = value == 0 ? try payload.word(at: 3) : value
        guard dpi > 0 else { throw HIDPPError.malformedReply }
        return Int(dpi)
    }

    static func dpiCommand(_ value: Int) throws -> [UInt8] {
        guard let word = UInt16(exactly: value), word > 0 else { throw HIDPPError.unsupported }
        return [0] + word.bigEndianBytes
    }

    private static let extendedRates = [125, 250, 500, 1_000, 2_000, 4_000, 8_000]
    private static let legacyRates = (1...8).map { 1_000 / $0 }

    static func rate(_ wire: UInt8, extended: Bool) throws -> Int {
        let index = Int(wire) - (extended ? 0 : 1)
        let rates = extended ? extendedRates : legacyRates
        guard rates.indices.contains(index) else { throw HIDPPError.malformedReply }
        return rates[index]
    }

    static func rates(_ payload: [UInt8], extended: Bool) throws -> [Int] {
        let maskIndex = extended ? 1 : 0
        guard payload.indices.contains(maskIndex) else { throw HIDPPError.malformedReply }
        let rates = (extended ? extendedRates : legacyRates).enumerated().compactMap { index, rate in
            payload[maskIndex] & (1 << index) != 0 ? rate : nil
        }.sorted()
        guard !rates.isEmpty else { throw HIDPPError.malformedReply }
        return rates
    }

    static func rateCommand(_ hertz: Int, extended: Bool) throws -> [UInt8] {
        let rates = extended ? extendedRates : legacyRates
        guard let index = rates.firstIndex(of: hertz) else { throw HIDPPError.unsupported }
        return [UInt8(index + (extended ? 0 : 1))]
    }

    static func fnLock(_ payload: [UInt8], host: UInt8?) throws -> Bool {
        let offset = host == nil ? 0 : 1
        guard payload.count > offset, host == nil || host == 0xff || payload[0] == host,
              payload[offset] <= 1 else { throw HIDPPError.malformedReply }
        return payload[offset] == 0
    }

    static func fnCommand(_ enabled: Bool, host: UInt8?) -> [UInt8] {
        let inversion: UInt8 = enabled ? 0 : 1
        if let host { return [host, inversion] }
        return [inversion]
    }
}

struct BacklightConfiguration {
    let enabled: Bool
    let options: UInt8
    let capabilities: UInt8
    let level: UInt8
    let timeouts: [UInt8]

    init(_ payload: [UInt8]) throws {
        guard payload.count >= 14 else { throw HIDPPError.malformedReply }
        enabled = payload[0] & 1 != 0
        options = payload[1]
        capabilities = payload[2]
        level = payload[5]
        timeouts = Array(payload[6..<14])
    }

    var automatic: Bool { (options >> 3) & 0x03 == 1 }
    var allowsManualLevel: Bool { capabilities & 0x20 != 0 }

    func command(enabled: Bool, level: UInt8? = nil) -> [UInt8] {
        let newOptions = level == nil ? options : (options & ~0x18) | 0x18
        return [enabled ? 1 : 0, newOptions, 0xff, level ?? self.level] + timeouts
    }

    func settings(levelCount: Int) -> BacklightSettings {
        let levels = allowsManualLevel && levelCount > 1 ? Array(1..<levelCount) : []
        return BacklightSettings(enabled: enabled, level: levels.isEmpty ? nil : Int(level),
                                 levels: levels, automatic: automatic)
    }
}

struct WheelConfiguration {
    let mode: [UInt8]
    let settings: WheelSettings

    init(capabilities: [UInt8], mode: [UInt8]) throws {
        guard capabilities.count >= 2, mode.count >= 3 else { throw HIDPPError.malformedReply }
        self.mode = Array(mode.prefix(3))
        settings = WheelSettings(
            highResolution: capabilities[0] > 1 ? mode[0] & 0x02 != 0 : nil,
            inverted: capabilities[1] & 0x08 != 0 ? mode[0] & 0x04 != 0 : nil
        )
    }

    func command(_ mask: UInt8, enabled: Bool) -> [UInt8] {
        var bytes = mode
        bytes[0] = enabled ? bytes[0] | mask : bytes[0] & ~mask
        return bytes
    }
}
