import Foundation

struct ReceiverPairing {
    let wirelessProductID: UInt16
    let kind: DeviceKind
    let unitID: UInt32?
    let linkUp: Bool?

    var knownName: String? {
        switch wirelessProductID {
        case 0x409f: "G502 X LIGHTSPEED"
        case 0xb378: "MX Keys S"
        case 0x40a9: "PRO X 2"
        default: nil
        }
    }

    func matches(_ other: Self) -> Bool {
        wirelessProductID == other.wirelessProductID &&
            (unitID == nil || other.unitID == nil || unitID == other.unitID)
    }

    static func pairingKind(_ flags: UInt8) -> DeviceKind {
        switch flags & 0x0f {
        case 1, 3: .keyboard
        case 2, 8, 9: .mouse
        default: .other
        }
    }

    static func modern(_ bytes: [UInt8]) throws -> Self {
        guard bytes.count >= 8 else { throw HIDPPError.malformedReply }
        let wpid = UInt16(bytes[2]) | UInt16(bytes[3]) << 8
        guard wpid > 0 && wpid != 0xffff else { throw HIDPPError.malformedReply }
        let unit = bytes[4..<8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return Self(wirelessProductID: wpid, kind: pairingKind(bytes[1]),
                    unitID: unit == 0 ? nil : unit, linkUp: bytes[1] & 0x40 == 0)
    }

    static func legacy(_ bytes: [UInt8]) throws -> Self {
        guard bytes.count >= 8 else { throw HIDPPError.malformedReply }
        let wpid = try bytes.word(at: 3)
        guard wpid > 0 && wpid != 0xffff else { throw HIDPPError.malformedReply }
        return Self(wirelessProductID: wpid, kind: pairingKind(bytes[7]), unitID: nil, linkUp: nil)
    }

    static func arrival(_ packet: HIDPPPacket) -> Self? {
        let flags = packet.payload[0]
        let wpid = UInt16(packet.payload[1]) | UInt16(packet.payload[2]) << 8
        guard wpid > 0 && wpid != 0xffff else { return nil }
        return Self(wirelessProductID: wpid, kind: pairingKind(flags), unitID: nil, linkUp: flags & 0x40 == 0)
    }
}

struct HIDPPReceiver {
    let transport: HIDPPTransport
    let endpoint: HIDEndpoint

    func pairingCount() -> Int? {
        (try? transport.receiverRegister(endpoint, 0x81, 0x02)).map { Int($0[1]) }
    }

    func pairing(_ slot: UInt8) throws -> ReceiverPairing {
        if endpoint.transport == .bolt {
            return try ReceiverPairing.modern(info(0x50 + slot))
        }
        if let legacy = try? ReceiverPairing.legacy(info(0x20 + slot - 1)) {
            return legacy
        }
        return try ReceiverPairing.modern(info(0x50 + slot))
    }

    func codename(_ slot: UInt8) -> String? {
        if endpoint.transport == .bolt {
            let selector = 0x60 + slot
            guard let first = try? info(selector, chunk: 1) else { return nil }
            let length = Int(first[2])
            var bytes = Array(first.dropFirst(3))
            if length > bytes.count, let second = try? info(selector, chunk: 2) {
                bytes += second.dropFirst(2)
            }
            return try? HIDPPCodec.name(bytes, length: min(length, bytes.count))
        }
        guard let reply = try? info(0x40 + slot - 1) else { return nil }
        return try? HIDPPCodec.name(Array(reply.dropFirst(2)), length: Int(reply[1]))
    }

    private func info(_ selector: UInt8, chunk: UInt8? = nil) throws -> [UInt8] {
        let args = [selector] + (chunk.map { [$0] } ?? [])
        return try transport.receiverRegister(endpoint, 0x83, 0xb5, args, reply: .long, prefix: args)
    }
}
