import Testing
@testable import SwiftLogiCore

private func packet(_ id: HIDReportID, _ headerAndPayload: [UInt8]) throws -> HIDPPPacket {
    let bytes = [id.rawValue] + headerAndPayload
    let padded = bytes + Array(repeating: 0, count: id.length - bytes.count)
    return try #require(HIDPPPacket(reportID: id, bytes: padded))
}

@Test func featurePacketsMatchDeviceFeatureFunctionAndSoftwareID() throws {
    let request = HIDPPRequest.feature(deviceIndex: 3, index: 0, function: 0, softwareID: 0x0c,
                                       payload: FeatureID.nameAndType.rawValue.bigEndianBytes)
    #expect(try request.encode(.short) == [0x10, 3, 0, 0x0c, 0, 5, 0])
    #expect(try request.encode(.long).count == 20)

    let response = try packet(.long, [3, 0, 0x0c, 7, 0, 2])
    #expect(try request.response(to: response)?.get().prefix(3) == [7, 0, 2])
    #expect(request.response(to: try packet(.long, [2, 0, 0x0c])) == nil)
    #expect(request.response(to: try packet(.long, [3, 1, 0x0c])) == nil)
    #expect(request.response(to: try packet(.long, [3, 0, 0x1c])) == nil)
    #expect(request.response(to: try packet(.long, [3, 0, 0x0d])) == nil)
    #expect(request.response(to: try packet(.long, [3, 0, 0x00])) == nil)
    #expect(HIDPPPacket(reportID: .long, bytes: [0x11, 3, 0, 0x0c]) == nil)
    #expect(HIDPPPacket(reportID: .short, bytes: [3, 0, 0x0c, 1, 2, 3])?.payload == [1, 2, 3])
}

@Test func registerRepliesMatchReportAndSubRegisterAndReturnWireErrors() throws {
    let request = HIDPPRequest.receiverRegister(0x83, 0xb5, [0x53], reply: .long, prefix: [0x53])
    #expect(try request.encode(.short) == [0x10, 0xff, 0x83, 0xb5, 0x53, 0, 0])
    #expect(request.response(to: try packet(.short, [0xff, 0x83, 0xb5, 0x53])) == nil)
    #expect(request.response(to: try packet(.long, [0xff, 0x83, 0xb5, 0x54])) == nil)
    #expect(request.response(to: try packet(.short, [0xff, 0x8f, 0x83, 0xb5, 0x08])) == .failure(.receiverError(0x08)))

    let feature = HIDPPRequest.feature(deviceIndex: 1, index: 6, function: 1, softwareID: 9, payload: [])
    #expect(feature.response(to: try packet(.long, [1, 0xff, 6, 0x19, 2])) == .failure(.featureError(2)))
    #expect(feature.response(to: try packet(.long, [1, 0xff, 6, 0x1a, 2])) == nil)
}

@Test func unifiedBattery1004RespectsPercentageCapabilityAndChargingState() throws {
    let request = HIDPPRequest.feature(deviceIndex: 3, index: 8, function: 1, softwareID: 0x0e, payload: [])
    let report = try packet(.long, [3, 8, 0x1e, 80, 0x08, 0])
    let payload = try #require(request.response(to: report)).get()
    let reading = try HIDPPCodec.unifiedBattery(payload, capabilities: [0x0f, 0x03])
    #expect(reading == BatteryReading(percent: 80, state: .discharging, estimated: false))
    #expect(try HIDPPCodec.unifiedBattery([0, 1, 0], capabilities: [0x0f, 0x01]).percent == nil)
    #expect(try HIDPPCodec.unifiedBattery([0, 1, 1], capabilities: [0x0f, 0x03]).percent == 0)
    #expect(try HIDPPCodec.unifiedBattery([95, 8, 2], capabilities: [0x0f, 0x03]).state == .charging)
}

@Test func legacyBattery1000AndVoltage1001KeepRawPercentAndEstimatesDistinct() throws {
    let status = try HIDPPCodec.batteryStatus([15, 5, 0])
    #expect(status.percent == 15)
    #expect(status.isLow)
    #expect(!status.estimated)
    #expect(try HIDPPCodec.batteryStatus([100, 0, 3]).state == .full)
    #expect(try HIDPPCodec.batteryStatus([0, 0, 1]).percent == nil)
    #expect(try HIDPPCodec.batteryStatus([0, 0, 3]).percent == 100)
    #expect(try HIDPPCodec.batteryStatus([0xff, 0, 0]).percent == nil)

    let voltage = try HIDPPCodec.batteryVoltage([0x0e, 0x74, 0])
    #expect(voltage.percent == 15)
    #expect(voltage.estimated)
    #expect(try HIDPPCodec.batteryVoltage([0x10, 0x35, 0x81]).state == .full)
}

@Test func adjustableDPI2201DecodesListsAndBuildsAWrite() throws {
    let request = HIDPPRequest.feature(deviceIndex: 1, index: 9, function: 3, softwareID: 0x0b,
                                       payload: try HIDPPCodec.dpiCommand(1600))
    #expect(try request.encode(.short) == [0x10, 1, 9, 0x3b, 0, 0x06, 0x40])
    #expect(try HIDPPCodec.currentDPI([0, 0x06, 0x40, 0x03, 0x20]) == 1600)
    #expect(try HIDPPCodec.currentDPI([0, 0, 0, 0x03, 0x20]) == 800)
    #expect(try HIDPPCodec.dpiValues([0x03, 0x20, 0xe0, 0x32, 0x03, 0xe8, 0, 0]) == [800, 850, 900, 950, 1000])
    #expect(throws: HIDPPError.malformedReply) {
        try HIDPPCodec.dpiValues([0x03, 0x20, 0xe0, 0, 0x03, 0xe8])
    }
}

@Test func extendedDPI2202RangesCanSpanPages() throws {
    // The endpoint of the final stepped range crosses the 13-byte page boundary.
    let first: [UInt8] = [0x00, 0x64, 0xe0, 0x01, 0x00, 0xc8, 0xe0, 0x02,
                          0x01, 0xf4, 0xe0, 0x05, 0x03]
    let second: [UInt8] = [0x20, 0, 0]
    let values = try HIDPPCodec.dpiValues(first + second, terminated: true)
    #expect(values.first == 100)
    #expect(values.last == 800)
    #expect(values.contains(795))
    #expect(!values.contains(796))
    #expect(throws: HIDPPError.malformedReply) { try HIDPPCodec.dpiValues(first, terminated: true) }
}

@Test func legacyReportRate8060UsesMillisecondIntervals() throws {
    #expect(try HIDPPCodec.rates([0x8b], extended: false) == [125, 250, 500, 1000])
    #expect(try HIDPPCodec.rate(4, extended: false) == 250)
    #expect(try HIDPPCodec.rateCommand(500, extended: false) == [2])
    #expect(throws: HIDPPError.unsupported) { try HIDPPCodec.rateCommand(2000, extended: false) }
}

@Test func extendedReportRate8061UsesItsSecondByteMaskAndRateIndices() throws {
    #expect(try HIDPPCodec.rates([0xe0, 0x1f], extended: true) == [125, 250, 500, 1000, 2000])
    #expect(try HIDPPCodec.rate(6, extended: true) == 8000)
    #expect(try HIDPPCodec.rateCommand(2000, extended: true) == [4])
    #expect(throws: HIDPPError.malformedReply) { try HIDPPCodec.rate(7, extended: true) }
}

@Test func multiHostFnLock40A3InvertsTheMediaFlagAndAddressesTheHost() throws {
    let args = HIDPPCodec.fnCommand(true, host: 1)
    let request = HIDPPRequest.feature(deviceIndex: 3, index: 13, function: 1, softwareID: 0x0e, payload: args)
    #expect(try request.encode(.short) == [0x10, 3, 13, 0x1e, 1, 0, 0])
    #expect(try HIDPPCodec.fnLock([1, 0, 1, 1], host: 1))
    #expect(try !HIDPPCodec.fnLock([1, 1, 1, 1], host: 1))
    #expect(HIDPPCodec.fnCommand(false, host: nil) == [1])
    #expect(throws: HIDPPError.malformedReply) { try HIDPPCodec.fnLock([1, 0, 0, 0], host: 2) }
}

@Test func backlight1982PreservesOptionsEffectAndAllFourTimeouts() throws {
    let config = try BacklightConfiguration([1, 0x0d, 0x3d, 3, 0, 2, 6, 0, 6, 0, 60, 0, 0x23, 1])
    #expect(config.enabled)
    #expect(config.automatic)
    #expect(config.settings(levelCount: 8).levels == Array(1...7))
    let off = config.command(enabled: false)
    #expect(off == [0, 0x0d, 0xff, 2, 6, 0, 6, 0, 60, 0, 0x23, 1])
    let setLevel = config.command(enabled: true, level: 5)
    #expect(setLevel.prefix(4) == [1, 0x1d, 0xff, 5])
    let request = HIDPPRequest.feature(deviceIndex: 3, index: 12, function: 1, softwareID: 0x0e, payload: setLevel)
    #expect(throws: HIDPPError.unsupported) { try request.encode(.short) }
    #expect(try request.encode(.long).prefix(8) == [0x11, 3, 12, 0x1e, 1, 0x1d, 0xff, 5])
}

@Test func deviceName0005UsesAdvertisedByteLengthAndDeviceType() throws {
    let count = try packet(.long, [3, 3, 0x0e, 9])
    let reply = try packet(.long, [3, 3, 0x1e] + Array("MX Keys S".utf8))
    let type = try packet(.long, [3, 3, 0x2e, 0])
    #expect(try HIDPPCodec.name(reply.payload, length: Int(count.payload[0])) == "MX Keys S")
    #expect(HIDPPCodec.deviceKind(type.payload[0]) == .keyboard)
    #expect(HIDPPCodec.deviceKind(3) == .mouse)
    #expect(throws: HIDPPError.malformedReply) { try HIDPPCodec.name([0x4d, 0x58], length: 9) }
}

@Test func boltAndLightspeedPairingRegistersUseDifferentWireLayouts() throws {
    let bolt = try ReceiverPairing.modern([0x53, 0x01, 0x78, 0xb3, 0x3c, 0x06, 0x36, 0x47])
    let staleBolt = try ReceiverPairing.modern([0x51, 0x41, 0x78, 0xb3, 0x3c, 0x06, 0x36, 0x47])
    #expect(bolt.knownName == "MX Keys S")
    #expect(bolt.kind == .keyboard)
    #expect(bolt.linkUp == true)
    #expect(staleBolt.linkUp == false)
    #expect(bolt.matches(staleBolt))

    let lightspeed = try ReceiverPairing.legacy([0x20, 0x0c, 0x08, 0x40, 0x9f, 0x11, 0, 0x02])
    #expect(lightspeed.wirelessProductID == 0x409f)
    #expect(lightspeed.knownName == "G502 X LIGHTSPEED")
    #expect(lightspeed.kind == .mouse)
}
