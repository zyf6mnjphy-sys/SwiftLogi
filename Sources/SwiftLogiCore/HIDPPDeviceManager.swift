import Foundation
import IOKit

/// Serializes device discovery, reads and read-modify-write settings on one worker.
public final class HIDPPDeviceManager: @unchecked Sendable {
    private struct Address: Hashable {
        let endpoint: UInt64
        let index: UInt8
    }

    private struct Record {
        var device: LogitechDevice
        var pairing: ReceiverPairing?
    }

    private struct PairedUnit: Hashable {
        let endpoint: UInt64
        let unit: UInt32
    }

    private let worker = DispatchQueue(label: "com.personal.swiftlogi.devices", qos: .utility)
    private var transport: HIDPPTransport
    private let makeTransport: @Sendable () -> HIDPPTransport
    private var blockedByInputMonitoring = false
    private var endpoints: [HIDEndpoint] = []
    private var records: [Address: Record] = [:]

    public init(commandLine: Bool = false, onTopologyChange: @escaping @Sendable () -> Void = {}) {
        makeTransport = { HIDPPTransport(commandLine: commandLine, onTopologyChange: onTopologyChange) }
        transport = makeTransport()
    }

    /// Performs a one-shot read using the same inventory path as the app.
    public func scan() -> DeviceSnapshot {
        worker.sync { readInventory(batteryOnly: false) }
    }

    public func refresh(batteryOnly: Bool = false) async -> DeviceSnapshot {
        await withCheckedContinuation { continuation in
            worker.async { continuation.resume(returning: self.readInventory(batteryOnly: batteryOnly)) }
        }
    }

    public func apply(_ change: DeviceChange, to deviceID: String) async throws -> DeviceSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            worker.async {
                continuation.resume(with: Result { try self.applyChange(change, to: deviceID) })
            }
        }
    }

    private func applyChange(_ change: DeviceChange, to deviceID: String) throws -> DeviceSnapshot {
        guard let (address, existing) = records.first(where: { $0.value.device.id == deviceID }),
              existing.device.online,
              let endpoint = endpoints.first(where: { $0.id == address.endpoint }) else {
            throw HIDPPError.disconnected
        }
        if let previous = existing.pairing,
           let current = try? HIDPPReceiver(transport: transport, endpoint: endpoint).pairing(address.index),
           !previous.matches(current) {
            throw HIDPPError.disconnected
        }
        let client = HIDPPDevice(transport: transport, endpoint: endpoint, deviceIndex: address.index,
                                features: existing.device.features)
        var changed = existing
        try client.apply(change, to: &changed.device)
        records[address] = changed
        return snapshot()
    }

    private func readInventory(batteryOnly: Bool) -> DeviceSnapshot {
        // Reopen on the serialized worker, after any in-flight write has finished.
        // Keep the pairing cache, but discard old handles and their callbacks.
        guard InputMonitoringAccess.current.canOpenDevices else {
            if !blockedByInputMonitoring {
                transport = makeTransport()
                endpoints.removeAll()
            }
            blockedByInputMonitoring = true
            return DeviceSnapshot(receivers: [], devices: [], inputMonitoringRequired: true, hidError: nil)
        }
        let reconnect = blockedByInputMonitoring
        if reconnect {
            transport = makeTransport()
            blockedByInputMonitoring = false
        }
        let batteryOnly = batteryOnly && !reconnect
        endpoints = transport.endpoints()
        let present = Set(endpoints.map(\.id))
        records = records.filter { present.contains($0.key.endpoint) }
        for endpoint in endpoints {
            if let slots = endpoint.transport.receiverSlots {
                readReceiver(endpoint, slots: slots, batteryOnly: batteryOnly)
            } else {
                readDevice(endpoint, slot: 0xff, pairing: nil, batteryOnly: batteryOnly)
            }
        }
        return snapshot()
    }

    private func readReceiver(_ endpoint: HIDEndpoint, slots: ClosedRange<UInt8>, batteryOnly: Bool) {
        let receiver = HIDPPReceiver(transport: transport, endpoint: endpoint)
        let count = receiver.pairingCount()
        var pairings: [UInt8: ReceiverPairing] = [:]
        if count != 0 {
            for slot in slots { pairings[slot] = try? receiver.pairing(slot) }
        }
        if let count, count > pairings.count, endpoint.transport != .bolt {
            // Some receivers only expose the rest of their paired slots through 0x41 arrivals.
            for (slot, packet) in transport.receiverArrivals(endpoint, count: count) where slots.contains(slot) {
                if pairings[slot] == nil { pairings[slot] = ReceiverPairing.arrival(packet) }
            }
        }
        let complete = count.map { pairings.count >= $0 } ?? false
        for slot in slots {
            let address = Address(endpoint: endpoint.id, index: slot)
            if complete && pairings[slot] == nil {
                records.removeValue(forKey: address)
                continue
            }
            readDevice(endpoint, slot: slot, pairing: pairings[slot], batteryOnly: batteryOnly, receiver: receiver)
        }
    }

    private func readDevice(_ endpoint: HIDEndpoint, slot: UInt8, pairing: ReceiverPairing?,
                            batteryOnly: Bool, receiver: HIDPPReceiver? = nil) {
        let address = Address(endpoint: endpoint.id, index: slot)
        let previous = records[address]
        let sameDevice = pairing.map { new in previous?.pairing.map(new.matches) ?? true } ?? true
        let cached = sameDevice ? previous : nil
        let knownPairing = pairing ?? cached?.pairing
        var device = cached?.device ?? LogitechDevice(
            interfaceID: endpoint.id, productID: endpoint.productID, deviceIndex: slot, transport: endpoint.transport,
            wirelessProductID: knownPairing?.wirelessProductID,
            name: knownPairing.flatMap { $0.knownName ?? receiver?.codename(slot) } ??
                (receiver == nil ? endpoint.productName : "Logitech · \(slot)"),
            kind: knownPairing?.kind ?? .other
        )
        device.wirelessProductID = knownPairing?.wirelessProductID
        var client = HIDPPDevice(transport: transport, endpoint: endpoint, deviceIndex: slot, features: device.features)
        let version = client.version(retryOnTimeout: receiver == nil || knownPairing?.linkUp != false && knownPairing != nil)
        let needsDetails = !batteryOnly || !device.online || device.features.count <= 1
        device.online = version != nil
        device.batteryIsFresh = false

        if let version {
            let needsFeatures = device.hidppVersion != version || device.features.count <= 1
            device.hidppVersion = version
            if version != "1.0" {
                if needsFeatures || cached?.device.online == false {
                    client.features = client.discoverFeatures()
                    device.features = client.features
                }
                if needsFeatures || cached?.device.online != true {
                    device.name = (try? client.name()) ?? device.name
                    device.kind = (try? client.kind()) ?? device.kind
                }
                if let reading = client.battery() {
                    device.battery = reading
                    device.batteryIsFresh = true
                }
                if needsDetails {
                    device.dpi = try? client.dpi()
                    device.reportRate = try? client.reportRate()
                    device.hosts = try? client.hosts()
                    device.fnLock = try? client.fnLock(hosts: device.hosts)
                    device.backlight = try? client.backlight()
                    device.wheel = try? client.wheel()
                    device.onboardProfiles = try? client.onboardProfiles()
                }
            }
        }
        if device.online || cached != nil || knownPairing != nil || receiver == nil {
            records[address] = Record(device: device, pairing: knownPairing)
        }
    }

    private func snapshot() -> DeviceSnapshot {
        let receivers = endpoints.compactMap { endpoint -> Receiver? in
            guard endpoint.transport.receiverSlots != nil else { return nil }
            return Receiver(id: endpoint.id, vendorID: 0x046d, productID: endpoint.productID,
                            serial: endpoint.serial, transport: endpoint.transport)
        }
        var units: Set<PairedUnit> = []
        let ordered = records.values.sorted { left, right in
            if left.device.online != right.device.online { return left.device.online }
            if (left.pairing?.linkUp == true) != (right.pairing?.linkUp == true) { return left.pairing?.linkUp == true }
            if (left.device.hidppVersion != nil) != (right.device.hidppVersion != nil) { return left.device.hidppVersion != nil }
            return left.device.deviceIndex < right.device.deviceIndex
        }
        let devices = ordered.compactMap { record -> LogitechDevice? in
            if let unit = record.pairing?.unitID,
               !units.insert(PairedUnit(endpoint: record.device.interfaceID, unit: unit)).inserted { return nil }
            return record.device
        }.sorted { ($0.productID, $0.interfaceID, $0.deviceIndex) < ($1.productID, $1.interfaceID, $1.deviceIndex) }
        let issue = transport.issue()
        blockedByInputMonitoring = issue.permission
        return DeviceSnapshot(receivers: receivers, devices: devices, inputMonitoringRequired: issue.permission, hidError: issue.message)
    }
}
