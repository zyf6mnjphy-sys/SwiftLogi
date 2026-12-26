import Foundation
import IOKit
import IOKit.hid

struct HIDEndpoint {
    let id: UInt64
    let productID: UInt16
    let productName: String
    let serial: String?
    let transport: DeviceTransport
    let outputReports: Set<HIDReportID>

    init?(_ device: IOHIDDevice) {
        guard let id = Self.registryID(device),
              let productID = IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? UInt16,
              let size = IOHIDDeviceGetProperty(device, kIOHIDMaxOutputReportSizeKey as CFString) as? Int,
              size >= HIDReportID.short.length else { return nil }
        self.id = id
        self.productID = productID
        productName = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "Logitech"
        let serialProperty = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String
        serial = serialProperty.flatMap { $0.isEmpty ? nil : $0 }
        let hidTransport = IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String ?? ""
        transport = DeviceTransport(productID: productID, hidTransport: hidTransport)

        let matching = [kIOHIDElementTypeKey: kIOHIDElementTypeOutput.rawValue] as CFDictionary
        let elements = IOHIDDeviceCopyMatchingElements(device, matching, 0) as? [IOHIDElement] ?? []
        let reports = Set(elements.compactMap { element in
            UInt8(exactly: IOHIDElementGetReportID(element)).flatMap(HIDReportID.init(rawValue:))
        })
        if !elements.isEmpty {
            guard !reports.isEmpty else { return nil }
            outputReports = reports
        } else {
            outputReports = size >= HIDReportID.long.length ? [.short, .long] : [.short]
        }
    }

    static func registryID(_ device: IOHIDDevice) -> UInt64? {
        let service = IOHIDDeviceGetService(device)
        var id: UInt64 = 0
        guard service != 0, IORegistryEntryGetRegistryEntryID(service, &id) == kIOReturnSuccess else { return nil }
        return id
    }
}

/// IOKit callbacks, native handles and pending exchanges are confined to `queue`.
/// Only the manager's separate worker waits for replies.
final class HIDPPTransport: @unchecked Sendable {
    private final class CallbackContext: @unchecked Sendable {
        weak var owner: HIDPPTransport?

        init(_ owner: HIDPPTransport) { self.owner = owner }

        static func from(_ pointer: UnsafeMutableRawPointer?) -> CallbackContext? {
            pointer.map { Unmanaged<CallbackContext>.fromOpaque($0).takeUnretainedValue() }
        }
    }

    private final class Pending {
        let endpointID: UInt64
        let request: HIDPPRequest
        let signal = DispatchSemaphore(value: 0)
        var result: Result<[UInt8], HIDPPError>?

        init(endpointID: UInt64, request: HIDPPRequest) {
            self.endpointID = endpointID
            self.request = request
        }

        func finish(_ result: Result<[UInt8], HIDPPError>) {
            guard self.result == nil else { return }
            self.result = result
            signal.signal()
        }
    }

    private final class ArrivalCapture {
        let endpointID: UInt64
        let expected: Int
        let signal = DispatchSemaphore(value: 0)
        var packets: [UInt8: HIDPPPacket] = [:]

        init(endpointID: UInt64, expected: Int) {
            self.endpointID = endpointID
            self.expected = expected
        }
    }

    private let queue = DispatchQueue(label: "com.personal.swiftlogi.hid", qos: .utility)
    private let onTopologyChange: @Sendable () -> Void
    private let softwareIDs: ClosedRange<UInt8>
    private var softwareID: UInt8
    private var manager: IOHIDManager?
    private var devices: [UInt64: IOHIDDevice] = [:]
    private var pending: Pending?
    private var arrivalCapture: ArrivalCapture?
    private var openResult: IOReturn = kIOReturnSuccess
    private var accessError = false
    private var receivedReport = false

    init(commandLine: Bool, onTopologyChange: @escaping @Sendable () -> Void) {
        // An installed GUI and an independent CLI scan can receive each other's reports.
        softwareIDs = commandLine ? 0x0c...0x0f : 0x08...0x0b
        softwareID = softwareIDs.lowerBound
        self.onTopologyChange = onTopologyChange
    }

    deinit {
        // The cancellation handler retains the manager and callback context until drained.
        if let manager { IOHIDManagerCancel(manager) }
    }

    func endpoints() -> [HIDEndpoint] {
        queue.sync {
            accessError = false
            receivedReport = false
            let manager = manager ?? start()
            let all = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
            devices.removeAll(keepingCapacity: true)
            return all.compactMap { device in
                guard let endpoint = HIDEndpoint(device) else { return nil }
                devices[endpoint.id] = device
                return endpoint
            }.sorted { ($0.productID, $0.id) < ($1.productID, $1.id) }
        }
    }

    func issue() -> (permission: Bool, message: String?) {
        queue.sync {
            let permission = Self.requiresInputMonitoring(
                access: .current, accessError: accessError || Self.denied(openResult),
                missingReports: !receivedReport && !devices.isEmpty)
            let message = openResult == kIOReturnSuccess ? nil : HIDPPError.io(openResult).localizedDescription
            return (permission, message)
        }
    }

    func feature(_ endpoint: HIDEndpoint, deviceIndex: UInt8, index: UInt8,
                 function: UInt8, payload: [UInt8], waitForReply: Bool = true) throws -> [UInt8] {
        let nextSoftwareID = queue.sync {
            let value = softwareID
            softwareID = softwareID == softwareIDs.upperBound ? softwareIDs.lowerBound : softwareID + 1
            return value
        }
        let request = HIDPPRequest.feature(deviceIndex: deviceIndex, index: index,
                                           function: function, softwareID: nextSoftwareID, payload: payload)
        // Long requests work on Bluetooth as well as on receivers. A device
        // with only a short output report can still answer with a long input.
        let reportID: HIDReportID = endpoint.outputReports.contains(.long) ? .long : .short
        return try exchange(endpoint, request, reportID: reportID, waitForReply: waitForReply)
    }

    func receiverRegister(_ endpoint: HIDEndpoint, _ command: UInt8, _ register: UInt8,
                          _ payload: [UInt8] = [], reply: HIDReportID = .short,
                          prefix: [UInt8] = []) throws -> [UInt8] {
        let request = HIDPPRequest.receiverRegister(command, register, payload, reply: reply, prefix: prefix)
        let reportID: HIDReportID = endpoint.outputReports.contains(.short) ? .short : .long
        return try exchange(endpoint, request, reportID: reportID, waitForReply: true)
    }

    func receiverArrivals(_ endpoint: HIDEndpoint, count: Int) -> [UInt8: HIDPPPacket] {
        let capture = ArrivalCapture(endpointID: endpoint.id, expected: count)
        queue.sync { arrivalCapture = capture }
        _ = try? receiverRegister(endpoint, 0x80, 0x02, [0x02])
        _ = capture.signal.wait(timeout: .now() + .milliseconds(120))
        return queue.sync {
            arrivalCapture = nil
            return capture.packets
        }
    }

    private func exchange(_ endpoint: HIDEndpoint, _ request: HIDPPRequest,
                          reportID: HIDReportID, waitForReply: Bool) throws -> [UInt8] {
        let bytes = try request.encode(reportID)
        let transaction = Pending(endpointID: endpoint.id, request: request)
        try queue.sync {
            guard openResult == kIOReturnSuccess else { throw HIDPPError.io(openResult) }
            guard let device = devices[endpoint.id] else { throw HIDPPError.disconnected }
            if waitForReply { pending = transaction }
            let result = bytes.withUnsafeBufferPointer { buffer in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID.rawValue),
                                     buffer.baseAddress!, buffer.count)
            }
            if result != kIOReturnSuccess {
                pending = nil
                accessError = accessError || Self.denied(result)
                throw HIDPPError.io(result)
            }
        }
        guard waitForReply else { return [] }
        _ = transaction.signal.wait(timeout: .now() + .milliseconds(350))
        return try queue.sync {
            pending = nil
            return try (transaction.result ?? .failure(.timeout)).get()
        }
    }

    private func start() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matches = [0xff00, 0xff43].map {
            [kIOHIDVendorIDKey: 0x046d, kIOHIDDeviceUsagePageKey: $0]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        accessError = false
        guard openResult == kIOReturnSuccess else { return manager }

        let context = CallbackContext(self)
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { pointer, result, _, device in
            guard result == kIOReturnSuccess, HIDEndpoint(device) != nil else { return }
            CallbackContext.from(pointer)?.owner?.onTopologyChange()
        }, pointer)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { pointer, _, _, device in
            CallbackContext.from(pointer)?.owner?.removed(device)
        }, pointer)
        IOHIDManagerRegisterInputReportCallback(manager, { pointer, result, sender, type, id, bytes, count in
            guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput, let sender,
                  let rawID = UInt8(exactly: id), let reportID = HIDReportID(rawValue: rawID),
                  count == reportID.length || count == reportID.length - 1,
                  let owner = CallbackContext.from(pointer)?.owner else { return }
            let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
            guard let endpointID = HIDEndpoint.registryID(device),
                  let packet = HIDPPPacket(reportID: reportID, bytes: Array(UnsafeBufferPointer(start: bytes, count: count)))
            else { return }
            owner.received(packet, from: endpointID)
        }, pointer)

        IOHIDManagerSetDispatchQueue(manager, queue)
        let retained = Unmanaged.passRetained(manager)
        IOHIDManagerSetCancelHandler(manager) {
            withExtendedLifetime(context) { retained.release() }
        }
        self.manager = manager
        IOHIDManagerActivate(manager)
        return manager
    }

    private func received(_ packet: HIDPPPacket, from endpointID: UInt64) {
        receivedReport = true
        if let pending, pending.endpointID == endpointID, let result = pending.request.response(to: packet) {
            pending.finish(result)
        } else if packet.feature == 0x41, (1...6).contains(packet.deviceIndex),
                  let capture = arrivalCapture, capture.endpointID == endpointID {
            capture.packets[packet.deviceIndex] = packet
            if capture.packets.count >= capture.expected { capture.signal.signal() }
        }
    }

    private func removed(_ device: IOHIDDevice) {
        if let id = HIDEndpoint.registryID(device) ?? devices.first(where: { $0.value === device })?.key {
            devices.removeValue(forKey: id)
            if pending?.endpointID == id { pending?.finish(.failure(.disconnected)) }
        }
        onTopologyChange()
    }

    static func requiresInputMonitoring(access: InputMonitoringAccess, accessError: Bool, missingReports: Bool) -> Bool {
        access != .granted && (accessError || (missingReports && access == .denied))
    }

    private static func denied(_ result: IOReturn) -> Bool {
        result == kIOReturnNotPermitted || result == kIOReturnNotPrivileged
    }
}
