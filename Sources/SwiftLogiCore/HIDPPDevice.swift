import Foundation

struct HIDPPDevice {
    let transport: HIDPPTransport
    let endpoint: HIDEndpoint
    let deviceIndex: UInt8
    var features: [HIDFeature] = []

    private func call(_ index: UInt8, _ function: UInt8, _ payload: [UInt8] = [],
                      waitForReply: Bool = true) throws -> [UInt8] {
        try transport.feature(endpoint, deviceIndex: deviceIndex, index: index,
                              function: function, payload: payload, waitForReply: waitForReply)
    }

    private func feature(_ id: FeatureID) -> HIDFeature? {
        features.first { $0.id == id.rawValue }
    }

    func version(retryOnTimeout: Bool) -> String? {
        // A sleeping Bolt endpoint can take a second request to wake its radio.
        for _ in 0..<(retryOnTimeout ? 2 : 1) {
            let cookie = UInt8.random(in: 1...255)
            do {
                let reply = try call(0, 1, [0, 0, cookie])
                if reply[2] == cookie, (2...15).contains(reply[0]) {
                    return "\(reply[0]).\(reply[1])"
                }
            } catch HIDPPError.receiverError(0x01) {
                return "1.0"
            } catch HIDPPError.timeout {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    private func lookup(_ id: FeatureID) throws -> HIDFeature? {
        let reply = try call(0, 0, id.rawValue.bigEndianBytes)
        guard reply[0] != 0 else { return nil }
        return HIDFeature(id: id.rawValue, index: reply[0], version: reply[2])
    }

    func discoverFeatures() -> [HIDFeature] {
        var found = [HIDFeature(id: 0, index: 0, version: 0)]
        do {
            if let set = try lookup(.featureSet) {
                found.append(set)
                let count = try call(set.index, 0)[0]
                if (1..<0xff).contains(count) {
                    for index in 1...count where index != set.index {
                        let bytes = try call(set.index, 1, [index])
                        guard bytes.count >= 4 else { throw HIDPPError.malformedReply }
                        let id = try bytes.word(at: 0)
                        if id != 0 {
                            found.append(HIDFeature(id: id, index: index, version: bytes[3]))
                        }
                    }
                    return found.sorted { $0.index < $1.index }
                }
            }
        } catch HIDPPError.receiverError(0x08) {
            return found
        } catch {
            // Devices without a complete IFeatureSet can still resolve individual IDs.
        }
        for id in FeatureID.allCases where !found.contains(where: { $0.id == id.rawValue }) {
            do {
                if let item = try lookup(id) { found.append(item) }
            } catch HIDPPError.timeout {
                break
            } catch HIDPPError.disconnected {
                break
            } catch {
                continue
            }
        }
        return found.sorted { $0.index < $1.index }
    }

    func name() throws -> String {
        guard let info = feature(.nameAndType) else { throw HIDPPError.unsupported }
        let length = Int(try call(info.index, 0)[0])
        guard length > 0 else { throw HIDPPError.malformedReply }
        var bytes: [UInt8] = []
        while bytes.count < length {
            bytes += try call(info.index, 1, [UInt8(bytes.count)])
        }
        return try HIDPPCodec.name(bytes, length: length)
    }

    func kind() throws -> DeviceKind {
        guard let info = feature(.nameAndType) else { throw HIDPPError.unsupported }
        return HIDPPCodec.deviceKind(try call(info.index, 2)[0])
    }

    func battery() -> BatteryReading? {
        var unified: BatteryReading?
        if let item = feature(.unifiedBattery), let status = try? call(item.index, 1) {
            unified = try? HIDPPCodec.unifiedBattery(status, capabilities: try? call(item.index, 0))
            if unified?.percent != nil { return unified }
        }
        var legacy: BatteryReading?
        if let item = feature(.batteryStatus) {
            legacy = try? HIDPPCodec.batteryStatus(call(item.index, 0))
            if legacy?.percent != nil { return legacy }
        }
        if let item = feature(.batteryVoltage), let voltage = try? HIDPPCodec.batteryVoltage(call(item.index, 0)) {
            return voltage
        }
        return unified ?? legacy
    }

    private var dpiFeature: HIDFeature? { feature(.dpi) ?? feature(.extendedDPI) }

    func dpi() throws -> DPISettings {
        guard let item = dpiFeature else { throw HIDPPError.unsupported }
        let count = Int(try call(item.index, 0)[0])
        guard count > 0 else { throw HIDPPError.malformedReply }
        let extended = item.id == FeatureID.extendedDPI.rawValue
        let supported: [Int]
        if extended {
            supported = try extendedDPIRange(item, axis: 0)
        } else {
            let reply = try call(item.index, 1, [0])
            guard reply[0] == 0 else { throw HIDPPError.malformedReply }
            supported = try HIDPPCodec.dpiValues(Array(reply.dropFirst()))
        }
        let current = try HIDPPCodec.currentDPI(call(item.index, extended ? 5 : 2, [0]))
        return DPISettings(current: current, supported: supported, sensorCount: count)
    }

    private func extendedDPIRange(_ item: HIDFeature, axis: UInt8) throws -> [Int] {
        var bytes: [UInt8] = []
        for page: UInt8 in 0..<16 {
            let reply = try call(item.index, 2, [0, axis, page])
            guard reply.count == 16, reply.starts(with: [0, axis, page]) else {
                throw HIDPPError.malformedReply
            }
            bytes += reply.dropFirst(3)
            if stride(from: 0, to: bytes.count - 1, by: 2).contains(where: { bytes[$0] == 0 && bytes[$0 + 1] == 0 }) {
                return try HIDPPCodec.dpiValues(bytes, terminated: true)
            }
        }
        throw HIDPPError.malformedReply
    }

    private func setDPI(_ value: Int, supported: DPISettings?) throws -> DPISettings {
        guard let item = dpiFeature, let supported, supported.supported.contains(value) else {
            throw HIDPPError.unsupported
        }
        var payload = try HIDPPCodec.dpiCommand(value)
        let extended = item.id == FeatureID.extendedDPI.rawValue
        if extended {
            let capabilities = try call(item.index, 1, [0])
            let current = try call(item.index, 5, [0])
            guard capabilities[0] == 0, current[0] == 0, current.count >= 10 else {
                throw HIDPPError.malformedReply
            }
            var y: UInt16 = 0
            if capabilities[2] & 0x01 != 0 {
                y = try current.word(at: 5)
                if y == 0 { y = try current.word(at: 7) }
                // A single DPI adjustment keeps axes that were already linked in sync.
                if Int(y) == (try HIDPPCodec.currentDPI(current)),
                   try extendedDPIRange(item, axis: 1).contains(value) {
                    y = UInt16(value)
                }
            }
            payload += y.bigEndianBytes
            payload.append(capabilities[2] & 0x02 != 0 ? current[9] : 0)
        }
        _ = try call(item.index, extended ? 6 : 3, payload)
        let current = try HIDPPCodec.currentDPI(call(item.index, extended ? 5 : 2, [0]))
        guard current == value else { throw HIDPPError.didNotApply }
        return DPISettings(current: current, supported: supported.supported, sensorCount: supported.sensorCount)
    }

    private var reportRateConnection: UInt8 { endpoint.transport == .usb ? 0 : 1 }

    private func rateConfiguration() throws -> (HIDFeature, ReportRateSettings) {
        if let extended = feature(.extendedReportRate),
           let settings = try? rateSettings(extended, extended: true) {
            return (extended, settings)
        }
        guard let legacy = feature(.reportRate) else { throw HIDPPError.unsupported }
        return (legacy, try rateSettings(legacy, extended: false))
    }

    private func rateSettings(_ item: HIDFeature, extended: Bool) throws -> ReportRateSettings {
        let supported: [Int]
        let current: UInt8
        if extended {
            if let actual = try? HIDPPCodec.rates(call(item.index, 1), extended: true) {
                supported = actual
            } else {
                supported = try HIDPPCodec.rates(call(item.index, 0, [reportRateConnection]), extended: true)
            }
            current = try call(item.index, 2, [reportRateConnection])[0]
        } else {
            supported = try HIDPPCodec.rates(call(item.index, 0), extended: false)
            current = try call(item.index, 1)[0]
        }
        return ReportRateSettings(hertz: try HIDPPCodec.rate(current, extended: extended), supported: supported)
    }

    func reportRate() throws -> ReportRateSettings { try rateConfiguration().1 }

    func hosts() throws -> HostSettings {
        let hostsInfo = feature(.hostsInfo)
        let changeHost = feature(.changeHost)
        let count: Int
        let current: Int
        if let hostsInfo, let reply = try? call(hostsInfo.index, 0), reply.count >= 4 {
            count = Int(reply[2])
            current = Int(reply[3]) + 1
        } else if let changeHost {
            let reply = try call(changeHost.index, 0)
            count = Int(reply[0])
            current = Int(reply[1]) + 1
        } else {
            throw HIDPPError.unsupported
        }
        guard (1...8).contains(count), (1...count).contains(current) else { throw HIDPPError.malformedReply }
        var switchable: [Int] = []
        if changeHost != nil {
            for slot in 1...count where slot != current {
                if let hostsInfo {
                    let reply = try? call(hostsInfo.index, 1, [UInt8(slot - 1)])
                    if let reply, reply[0] == UInt8(slot - 1), reply[1] == 0 { continue }
                }
                switchable.append(slot)
            }
        }
        return HostSettings(count: count, current: current, switchable: switchable)
    }

    private var fnFeature: HIDFeature? { feature(.multiHostFn) ?? feature(.fnInversionWithDefault) ?? feature(.fnInversion) }

    private func fnHost(_ item: HIDFeature, hosts: HostSettings?) -> UInt8? {
        guard item.id == FeatureID.multiHostFn.rawValue else { return nil }
        return hosts.map { UInt8($0.current - 1) } ?? 0xff
    }

    func fnLock(hosts: HostSettings?) throws -> Bool {
        guard let item = fnFeature else { throw HIDPPError.unsupported }
        let host = fnHost(item, hosts: hosts)
        let payload = host.map { [$0] } ?? []
        return try HIDPPCodec.fnLock(call(item.index, 0, payload), host: host)
    }

    private func backlightConfiguration(_ item: HIDFeature) throws -> (BacklightConfiguration, Int) {
        let config = try BacklightConfiguration(call(item.index, 0))
        let levelCount = item.version >= 3 ? Int((try? call(item.index, 2)[0]) ?? 0) : 0
        return (config, levelCount)
    }

    func backlight() throws -> BacklightSettings {
        if let item = feature(.backlight2) {
            let (config, count) = try backlightConfiguration(item)
            return config.settings(levelCount: count)
        }
        guard let item = feature(.backlight) else { throw HIDPPError.unsupported }
        return BacklightSettings(enabled: try call(item.index, 0)[0] > 0, level: nil, levels: [], automatic: false)
    }

    func wheel() throws -> WheelSettings { try wheelConfiguration().1.settings }

    private func wheelConfiguration() throws -> (HIDFeature, WheelConfiguration) {
        guard let item = feature(.wheel) else { throw HIDPPError.unsupported }
        return (item, try WheelConfiguration(capabilities: call(item.index, 0), mode: call(item.index, 1)))
    }

    func onboardProfiles() throws -> OnboardProfiles {
        guard let item = feature(.onboardProfiles) else { throw HIDPPError.unsupported }
        let info = try call(item.index, 0)
        let mode = try call(item.index, 2)[0]
        guard info.count >= 4, mode == 1 || mode == 2 else { throw HIDPPError.malformedReply }
        let profile = mode == 1 ? try call(item.index, 4)[1] : 0
        return OnboardProfiles(enabled: mode == 1, count: Int(info[3]), active: profile == 0 ? nil : Int(profile))
    }

    func apply(_ change: DeviceChange, to device: inout LogitechDevice) throws {
        switch change {
        case let .dpi(value):
            device.dpi = try setDPI(value, supported: device.dpi)
        case let .reportRate(hertz):
            if (try? onboardProfiles().enabled) == true { throw HIDPPError.unsupported }
            let (item, settings) = try rateConfiguration()
            guard settings.supported.contains(hertz) else { throw HIDPPError.unsupported }
            let extended = item.id == FeatureID.extendedReportRate.rawValue
            _ = try call(item.index, extended ? 3 : 2, HIDPPCodec.rateCommand(hertz, extended: extended))
            let updated = try rateSettings(item, extended: extended)
            guard updated.hertz == hertz else { throw HIDPPError.didNotApply }
            device.reportRate = updated
        case let .fnLock(value):
            guard let item = fnFeature else { throw HIDPPError.unsupported }
            let currentHost = item.id == FeatureID.multiHostFn.rawValue ? try hosts() : nil
            let host = fnHost(item, hosts: currentHost)
            _ = try call(item.index, 1, HIDPPCodec.fnCommand(value, host: host))
            let updated = try fnLock(hosts: currentHost)
            guard updated == value else { throw HIDPPError.didNotApply }
            device.fnLock = updated
            if let currentHost { device.hosts = currentHost }
        case let .backlight(enabled):
            device.backlight = try setBacklight(enabled: enabled)
        case let .backlightLevel(level):
            device.backlight = try setBacklight(enabled: true, level: level)
        case let .highResolutionWheel(enabled):
            device.wheel = try setWheel(0x02, enabled: enabled)
        case let .invertedWheel(enabled):
            device.wheel = try setWheel(0x04, enabled: enabled)
        case let .host(slot):
            guard let item = feature(.changeHost), try hosts().switchable.contains(slot) else {
                throw HIDPPError.unsupported
            }
            // A successful host change can drop the link before a reply comes back.
            _ = try call(item.index, 1, [UInt8(slot - 1)], waitForReply: false)
            device.online = false
            device.batteryIsFresh = false
        case let .onboardMode(enabled):
            guard let item = feature(.onboardProfiles) else { throw HIDPPError.unsupported }
            _ = try call(item.index, 1, [enabled ? 1 : 2])
            let updated = try onboardProfiles()
            guard updated.enabled == enabled else { throw HIDPPError.didNotApply }
            device.onboardProfiles = updated
            device.dpi = try? dpi()
            device.reportRate = try? reportRate()
        }
    }

    private func setBacklight(enabled: Bool, level: Int? = nil) throws -> BacklightSettings {
        if let item = feature(.backlight2) {
            let (config, count) = try backlightConfiguration(item)
            if let level, !config.settings(levelCount: count).levels.contains(level) {
                throw HIDPPError.unsupported
            }
            _ = try call(item.index, 1, config.command(enabled: enabled, level: level.flatMap(UInt8.init(exactly:))))
        } else if let item = feature(.backlight), level == nil {
            _ = try call(item.index, 1, [enabled ? 20 : 0])
        } else {
            throw HIDPPError.unsupported
        }
        let updated = try backlight()
        guard updated.enabled == enabled, level == nil || level == updated.level else { throw HIDPPError.didNotApply }
        return updated
    }

    private func setWheel(_ mask: UInt8, enabled: Bool) throws -> WheelSettings {
        let (item, config) = try wheelConfiguration()
        let isResolution = mask == 0x02
        guard (isResolution ? config.settings.highResolution : config.settings.inverted) != nil else {
            throw HIDPPError.unsupported
        }
        _ = try call(item.index, 2, config.command(mask, enabled: enabled))
        let updated = try wheel()
        guard (isResolution ? updated.highResolution : updated.inverted) == enabled else { throw HIDPPError.didNotApply }
        return updated
    }
}
