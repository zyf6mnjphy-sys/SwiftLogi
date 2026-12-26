import Foundation

enum HIDReportID: UInt8 {
    case short = 0x10
    case long = 0x11

    var length: Int { self == .short ? 7 : 20 }
}

struct HIDPPPacket {
    let reportID: HIDReportID
    let deviceIndex: UInt8
    let feature: UInt8
    let address: UInt8
    let payload: [UInt8]

    init?(reportID: HIDReportID, bytes: [UInt8]) {
        // USB generally includes the report ID. Some HID backends supply it separately.
        let body: ArraySlice<UInt8>
        if bytes.count == reportID.length, bytes.first == reportID.rawValue {
            body = bytes.dropFirst()
        } else if bytes.count == reportID.length - 1 {
            body = bytes[...]
        } else {
            return nil
        }
        self.reportID = reportID
        deviceIndex = body[body.startIndex]
        feature = body[body.startIndex + 1]
        address = body[body.startIndex + 2]
        payload = Array(body.dropFirst(3))
    }
}

struct HIDPPRequest {
    enum Reply {
        case feature
        case register(HIDReportID, prefix: [UInt8])
    }

    let deviceIndex: UInt8
    let feature: UInt8
    let address: UInt8
    let payload: [UInt8]
    let reply: Reply

    static func feature(
        deviceIndex: UInt8, index: UInt8, function: UInt8, softwareID: UInt8, payload: [UInt8]
    ) -> Self {
        precondition(function < 16 && (1...15).contains(softwareID))
        return Self(deviceIndex: deviceIndex, feature: index, address: function << 4 | softwareID,
                    payload: payload, reply: .feature)
    }

    static func receiverRegister(_ command: UInt8, _ register: UInt8, _ payload: [UInt8],
                                 reply reportID: HIDReportID, prefix: [UInt8] = []) -> Self {
        Self(deviceIndex: 0xff, feature: command, address: register, payload: payload,
             reply: .register(reportID, prefix: prefix))
    }

    func encode(_ reportID: HIDReportID) throws -> [UInt8] {
        var bytes = [reportID.rawValue, deviceIndex, feature, address]
        guard payload.count <= reportID.length - bytes.count else { throw HIDPPError.unsupported }
        bytes += payload
        bytes += repeatElement(0, count: reportID.length - bytes.count)
        return bytes
    }

    func response(to packet: HIDPPPacket) -> Result<[UInt8], HIDPPError>? {
        guard packet.deviceIndex == deviceIndex else { return nil }
        if packet.feature == 0x8f && packet.reportID == .short,
           packet.address == feature, packet.payload[0] == address {
            return .failure(.receiverError(packet.payload[1]))
        }
        if case .feature = reply, packet.feature == 0xff, packet.reportID == .long,
           packet.address == feature, packet.payload[0] == address {
            return .failure(.featureError(packet.payload[1]))
        }
        guard packet.feature == feature, packet.address == address else { return nil }
        // HID++ 2.0 replies can use either legitimate report size, regardless of
        // the request's report ID. Register replies have a fixed size.
        if case let .register(expectedID, prefix) = reply {
            guard packet.reportID == expectedID, packet.payload.starts(with: prefix) else { return nil }
        }
        return .success(packet.payload)
    }
}

enum HIDPPError: LocalizedError, Equatable {
    case timeout, disconnected, unsupported, malformedReply, didNotApply
    case io(Int32)
    case featureError(UInt8)
    case receiverError(UInt8)

    var errorDescription: String? {
        switch self {
        case .timeout: "设备未响应"
        case .disconnected: "设备已断开连接"
        case .unsupported: "设备不支持此设置"
        case .malformedReply: "设备返回了无法识别的数据"
        case .didNotApply: "设备没有应用此设置"
        case let .io(code): String(format: "HID I/O 0x%08X", UInt32(bitPattern: code))
        case let .featureError(code): String(format: "HID++ 2.0 0x%02X", code)
        case let .receiverError(code): String(format: "HID++ 1.0 0x%02X", code)
        }
    }
}
