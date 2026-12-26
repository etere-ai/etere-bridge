// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Synchronization
import Testing
@testable import BridgeCore

/// The other end of the cable of a Mini, with one steady carrier on the air:
/// real samples, the band upside down around a quarter of the sampling rate,
/// twelve bits, 2048 for silence.
final class MiniOnTheBench: AirspyCable {
    struct State {
        var asked: [String] = []
        var center = 0.0
        var closed = false
        var plugged = true
        var isOn = false
    }

    let rates: [UInt32]
    private let carrier: Double
    private let shared = Mutex(State())

    init(rates: [UInt32] = [6_000_000, 3_000_000], carrier: Double = 145_500_000) {
        self.rates = rates
        self.carrier = carrier
    }

    var state: State { shared.withLock { $0 } }
    func pullOut() { shared.withLock { $0.plugged = false } }

    func ask(_ request: AirspyMini.Request, index: UInt16, length: Int) -> [UInt8]? {
        shared.withLock { $0.asked.append("\(request) \(index)") }
        guard state.plugged else { return nil }
        switch request {
        case .sampleRates:
            let words = index == 0 ? [UInt32(rates.count)] : rates
            return Array(words.flatMap { word in (0 ..< 4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }.prefix(length))
        case .firmware: return Array("AirSpy MINI v1.0.0-rc10".utf8)
        default: return [1]
        }
    }

    func tell(_ request: AirspyMini.Request, value: UInt16, _ data: [UInt8]) -> Bool {
        shared.withLock {
            guard $0.plugged else { return false }
            if request == .setFrequency {
                let hz = data.reversed().reduce(0) { $0 << 8 | UInt32($1) }
                $0.asked.append("\(request) \(hz)")
                $0.center = Double(hz)
            } else {
                $0.asked.append("\(request) \(value)")
                $0.isOn = value == 1
            }
            return true
        }
    }

    func stream(ready: () -> Bool, stopped: () -> Bool, take: @escaping (UnsafeBufferPointer<UInt16>) -> Bool) {
        guard ready() else { return }
        let count = AirspyMini.blockSamples * 2, rate = Double(rates.min()!) * 2
        var phase = 0.0, due = ContinuousClock.now
        while state.plugged, !stopped() {
            let step = 0.25 - (carrier - state.center) / rate
            let block = (0 ..< count).map { UInt16((2_048 + 200 * cos(2 * .pi * (phase + step * Double($0)))).rounded()) }
            phase = (phase + step * Double(count)).truncatingRemainder(dividingBy: 1)
            guard block.withUnsafeBufferPointer(take) else { return }
            due += .seconds(Double(count) / rate)
            let early = ContinuousClock.now.duration(to: due)
            if early > .zero { Thread.sleep(forTimeInterval: early / .seconds(1)) }
        }
    }

    func close() { shared.withLock { $0.closed = true } }
}

private struct Bench: ReceiverSource {
    let mini: MiniOnTheBench
    func list() -> [ReceiverInfo] {
        mini.state.plugged ? [ReceiverInfo(id: .init(family: .airspyMini, index: 0), name: "Airspy Mini / R2", serial: "0123456789ABCDEF")] : []
    }

    func open(_ info: ReceiverInfo) throws(ReceiverError) -> any Receiver { try AirspyMini(cable: mini) }
}

@Suite(.serialized) struct AirspyMiniTests {
    @Test func speaksInOrder() throws {
        let bench = MiniOnTheBench()
        let mini = try AirspyMini(cable: bench)
        #expect(bench.state.asked == ["sampleRates 0", "sampleRates 2", "setPacking 0", "setSampleRate 1"])
        func said(_ command: Command) -> [String] {
            let before = bench.state.asked.count
            #expect(mini.apply(command))
            return Array(bench.state.asked[before...])
        }
        #expect(said(.frequency(145_500_000)) == ["setFrequency 145500000"])
        #expect(said(.correction(10)) == ["setFrequency 145498545"])
        #expect(said(.manualGain(false)) == ["setVGAGain 10", "setLNAAGC 1", "setMixerAGC 1"])
        #expect(said(.manualGain(true)) == ["setMixerAGC 0", "setLNAAGC 0"])
        #expect(said(.gain(0)) == ["setVGAGain 4", "setMixerGain 0", "setLNAGain 0"])
        #expect(said(.gain(496)) == ["setVGAGain 13", "setMixerGain 12", "setLNAGain 14"])
        #expect(said(.directSampling(2)).isEmpty && said(.sampleRate(1_024_000)).isEmpty)
        #expect(mini.biasTee == .notDriven)
        #expect(AirspyMiniGain.ladder.count == 22)
        mini.close()
        #expect(bench.state.closed)
    }

    @Test(arguments: [[], [0], [.max]] as [[UInt32]]) func nonsenseIsRefused(rates: [UInt32]) {
        let bench = MiniOnTheBench(rates: rates)
        #expect(throws: ReceiverError.failed) { try AirspyMini(cable: bench) }
        #expect(bench.state.closed)
    }

    /// dB under full scale of what comes out at `hz` when one tone goes in `away` from the centre.
    private func level(of away: Double, at hz: Double, blocks: [Int] = [32_768]) -> Double {
        let rate = 3_000_000.0, folding = RealToIQ(scale: 1 / 2_048, capacity: 16_384)
        var out: [Float] = [], made: [Float] = [], at = 0, turn = 0
        while at < 65_536 {
            let n = min(blocks[turn % blocks.count], 65_536 - at)
            let raw = (at ..< at + n).map { UInt16((2_048 + 1_024 * cos(2 * .pi * (0.25 - away / rate / 2) * Double($0))).rounded()) }
            raw.withUnsafeBufferPointer { folding.process($0, into: &made) }
            out += made
            at += n
            turn += 1
        }
        let from = 64, n = out.count / 2 - from
        var re = 0.0, im = 0.0, weight = 0.0
        for k in 0 ..< n {
            let turn = 2 * .pi * Double(k) / Double(n)
            let w = 0.35875 - 0.48829 * cos(turn) + 0.14128 * cos(2 * turn) - 0.01168 * cos(3 * turn)
            let a = 2 * .pi * hz * Double(k) / rate
            let x = Double(out[2 * (from + k)]), y = Double(out[2 * (from + k) + 1])
            re += w * (x * cos(a) + y * sin(a))
            im += w * (y * cos(a) - x * sin(a))
            weight += w
        }
        return 20 * log10(max(1e-12, hypot(re, im) / weight))
    }

    @Test(arguments: [-1_199_000.0, -431_000, 1_000, 60_000, 900_000, 1_199_000]) func tonesKeepTheirPlaceAndLeaveNoImage(hz: Double) {
        #expect(abs(level(of: hz, at: hz) - 20 * log10(0.5)) < 0.01)
        #expect(abs(level(of: hz, at: hz, blocks: [4_096, 12, 1_000]) - 20 * log10(0.5)) < 0.01)
        #expect(level(of: hz, at: -hz) - level(of: hz, at: hz) < -75)
    }

    @MainActor @Test func aProgramHearsTheCarrierWhereItIs() async throws {
        let bench = MiniOnTheBench()
        let (changes, plug) = AsyncStream.makeStream(of: Void.self)
        let bridge = Bridge(sources: [.airspyMini: Bench(mini: bench)], changes: changes, port: BridgeTests.freePort(), advertised: false)
        bridge.turn(on: true)
        let helper = BridgeTests()
        try await helper.until("on") { bridge.stage == .ready }
        for rate: UInt32 in [2_048_000, 1_024_000, 250_000] {
            let listener = try Listener(port: bridge.port)
            #expect(try await helper.away { try listener.greeting() }.tuner == 5)
            // Shortwave is not in its band: the order goes nowhere.
            listener.write(Listener.order(0x02, rate) + Listener.order(0x01, 7_100_000) + Listener.order(0x01, 145_450_000))
            try await helper.until("tuned") { bench.state.center == 145_450_000 }
            _ = try await helper.away { try listener.read(3 * Int(rate)) }
            #expect(abs(try await helper.away { try listener.strongest(rate: Double(rate)) } - 50_000) < 1_200)
        }
        let last = try Listener(port: bridge.port)
        _ = try await helper.away { try last.greeting() }
        last.write(Listener.order(0x01, 7_100_000))
        try await helper.until("on the air") { bench.state.isOn }
        #expect(bench.state.center != 7_100_000)
        bench.pullOut()
        plug.yield()
        try await helper.until("noticed") { bridge.stage == .waitingForReceiver }
        #expect(bench.state.closed)
        await bridge.shutDown()
    }
}
