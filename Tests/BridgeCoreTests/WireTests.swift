// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network
import Testing
@testable import BridgeCore

@Suite struct WireTests {
    @Test func greetingIsTwelveBytes() {
        #expect(Wire.greeting(tuner: .r828d, gainSteps: 29) == Data([0x52, 0x54, 0x4C, 0x30, 0, 0, 0, 6, 0, 0, 0, 29]))
    }

    @Test func ordersSurviveBeingCutAnywhere() {
        let bytes = Data([0x01, 0x05, 0xF5, 0xE1, 0x00, 0x02, 0x00, 0x0F, 0xA0, 0x00])
        let whole = [Wire.Order(code: 1, value: 100_000_000), Wire.Order(code: 2, value: 1_024_000)]
        for cut in 0 ... bytes.count {
            var reader = Wire.OrderReader()
            #expect(reader.read(bytes.prefix(cut)) + reader.read(Data(bytes.dropFirst(cut))) == whole)
        }
        var reader = Wire.OrderReader()
        #expect(bytes.flatMap { reader.read(Data([$0])) } == whole)
    }

    @Test func onlyTheLastOfEachKindIsKept() {
        let orders = [1, 3, 1, 4, 1].enumerated().map { Wire.Order(code: UInt8($1), value: UInt32($0)) }
        #expect(Wire.latest(orders).map(\.code) == [3, 4, 1])
        #expect(Wire.latest(orders).last?.value == 4)
    }

    private func command(_ code: UInt8, _ value: UInt32) -> Command? {
        Wire.command(Wire.Order(code: code, value: value), gains: [0, 90, 250, 496], coverage: [500 ... 31_000_000, 64_000_000 ... 260_000_000])
    }

    @Test func numbersOutOfRangeNeverReachTheDriver() {
        #expect(command(0x01, 0) == nil)
        #expect(command(0x01, 45_000_000) == nil)
        #expect(command(0x01, 62_000_000) == nil)
        #expect(command(0x01, 260_000_001) == nil)
        #expect(command(0x01, 260_000_000) == .frequency(260_000_000))
        #expect(command(0x01, .max) == nil)
        #expect(command(0x01, 198_000) == .frequency(198_000))
        for rate: UInt32 in [0, 1, 225_000, 300_001, 900_000, 3_200_001, .max] { #expect(command(0x02, rate) == nil) }
        for rate: UInt32 in [225_001, 250_000, 300_000, 900_001, 2_400_000, 3_200_000] { #expect(command(0x02, rate) == .sampleRate(rate)) }
        #expect(command(0x05, UInt32(bitPattern: -52)) == .correction(-52))
        #expect(command(0x05, .max / 2) == nil)
        #expect(command(0x09, 3) == nil)
        #expect(command(0x06, 7 << 16 | 30) == nil)
        #expect(command(0x06, 2 << 16 | UInt32(UInt16(bitPattern: -30))) == .intermediateGain(stage: 2, tenths: -30))
    }

    @Test func gainsAreStepsTheTunerHas() {
        #expect(command(0x04, 240) == .gain(250))
        #expect(command(0x04, UInt32(bitPattern: -10)) == .gain(0))
        #expect(command(0x04, .max / 2) == nil)
        #expect(command(0x0D, 3) == .gain(496))
        #expect(command(0x0D, 4) == nil)
        #expect(command(0x0D, .max) == nil)
        #expect(Wire.command(Wire.Order(code: 0x04, value: 10), gains: [], coverage: []) == nil)
    }

    /// 0x0A too: on these tuners the driver takes offset tuning as "bias tee on".
    @Test func nothingFromTheNetworkPowersTheAntenna() {
        for code: UInt8 in [0x07, 0x0A, 0x0B, 0x0C, 0x0E, 0x00, 0x50, 0xFF] { #expect(command(code, 1) == nil) }
    }

    @Test(arguments: ["127.0.0.1", "10.0.0.1", "172.16.0.1", "172.31.255.254", "192.168.1.7", "169.254.3.4"])
    func homeAddresses(_ address: String) throws { #expect(HomeNetwork.contains(try #require(IPv4Address(address)))) }

    @Test(arguments: ["8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.1.1", "100.64.0.1", "11.0.0.1", "0.0.0.0", "255.255.255.255", "224.0.0.1"])
    func strangers(_ address: String) throws { #expect(!HomeNetwork.contains(try #require(IPv4Address(address)))) }
}
