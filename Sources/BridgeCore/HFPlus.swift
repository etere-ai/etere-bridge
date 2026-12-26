// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import CAirspyHF
import Foundation
import Synchronization

public struct HFPlusSource: ReceiverSource {
    public init() {}

    public func list() -> [ReceiverInfo] {
        var serials = [UInt64](repeating: 0, count: 8)
        let found = airspyhf_list_devices(&serials, Int32(serials.count))
        return serials.prefix(max(0, Int(found))).enumerated().map { index, serial in
            ReceiverInfo(id: .init(family: .airspyHF, index: index), name: "Airspy HF+", serial: String(format: "%016llX", serial))
        }
    }

    public func open(_ info: ReceiverInfo) throws(ReceiverError) -> any Receiver {
        var device: OpaquePointer?
        guard let serial = info.serial.flatMap({ UInt64($0, radix: 16) }),
              airspyhf_open_sn(&device, serial) == 0, let device else {
            // The library has one answer for everything. If the receiver is
            // still in the list, somebody else is holding it.
            throw list().contains { $0.serial == info.serial } ? .busy : .gone
        }
        return HFPlus(device: device)
    }
}

final class HFPlus: Receiver, @unchecked Sendable {
    /// rtl_tcp knows six tuners and programs pick their gain table by them, so
    /// this one goes by the most common.
    let tuner = Tuner.r820t
    let gains = HFPlusGain.steps
    let coverage: [ClosedRange<UInt32>] = [500 ... 31_000_000, 60_000_000 ... 260_000_000]
    let biasTee: BiasTee
    private let device: OpaquePointer
    private let stream: EightBitStream
    /// Parts per billion, as measured in the factory. The client's correction goes on top.
    private let calibration: Int32
    private let interrupted = Atomic(false)

    /// Every HF+ has it, and it is wider than what most programs show.
    private static let preferredRate: UInt32 = 768_000

    init(device: OpaquePointer) {
        self.device = device
        var count: UInt32 = 0
        airspyhf_get_samplerates(device, &count, 0)
        var rates = [UInt32](repeating: 0, count: Int(count))
        airspyhf_get_samplerates(device, &rates, count)
        let rate = rates.contains(Self.preferredRate) ? Self.preferredRate : rates.max() ?? Self.preferredRate
        airspyhf_set_samplerate(device, rate)
        stream = EightBitStream(inputRate: Int(rate))
        var ppb: Int32 = 0
        airspyhf_get_calibration(device, &ppb)
        calibration = ppb
        // The first entry is "off".
        var outputs: Int32 = 0
        airspyhf_get_bias_tee_count(device, &outputs)
        biasTee = outputs > 1 ? .switchable : .none
    }

    var isPresent: Bool {
        var version = [CChar](repeating: 0, count: 64)
        return airspyhf_version_string_read(device, &version, 64) == 0
    }

    func apply(_ command: Command) -> Bool {
        switch command {
        case .frequency(let hz): return airspyhf_set_freq(device, hz) == 0
        case .sampleRate(let rate):
            stream.setOutputRate(Int(rate))
            return true
        case .manualGain(let on): return airspyhf_set_hf_agc(device, on ? 0 : 1) == 0
        case .gain(let tenths): return airspyhf_set_hf_att(device, HFPlusGain.attenuatorStep(for: tenths)) == 0
        // Opposite signs: an RTL-SDR is told how fast its crystal runs, an HF+
        // how much to add to the dial.
        case .correction(let ppm): return airspyhf_set_calibration(device, calibration - ppm * 1_000) == 0
        // Parts an HF+ does not have.
        case .intermediateGain, .digitalGainControl, .directSampling: return true
        }
    }

    func setBiasTee(_ on: Bool) {
        guard biasTee == .switchable else { return }
        airspyhf_set_bias_tee(device, on ? 1 : 0)
    }

    private final class Reading: Sendable {
        let stream: EightBitStream
        nonisolated(unsafe) let take: (UnsafeRawBufferPointer) -> Bool

        init(stream: EightBitStream, take: @escaping (UnsafeRawBufferPointer) -> Bool) {
            self.stream = stream
            self.take = take
        }
    }

    func read(_ take: @escaping (UnsafeRawBufferPointer) -> Bool) {
        interrupted.store(false, ordering: .relaxed)
        let reading = Reading(stream: stream, take: take)
        withExtendedLifetime(reading) {
            let status = airspyhf_start(device, { transfer in
                guard let transfer = transfer?.pointee, let samples = transfer.samples, let context = transfer.ctx else { return 1 }
                let reading = Unmanaged<Reading>.fromOpaque(context).takeUnretainedValue()
                let count = Int(transfer.sample_count)
                return samples.withMemoryRebound(to: Float.self, capacity: count * 2) {
                    reading.stream.convert(UnsafeBufferPointer(start: $0, count: count * 2), reading.take) ? 0 : 1
                }
            }, Unmanaged.passUnretained(reading).toOpaque())
            // The library reads on threads of its own and says nothing when the
            // receiver is pulled out: it only stops streaming.
            while status == 0, airspyhf_is_streaming(device) != 0, !interrupted.load(ordering: .relaxed) {
                Thread.sleep(forTimeInterval: 0.02)
            }
            airspyhf_stop(device)
        }
    }

    func interruptReading() { interrupted.store(true, ordering: .relaxed) }

    func close() { airspyhf_close(device) }
}

/// The gain steps of an R820T laid over the nine of the HF+ attenuator.
enum HFPlusGain {
    static let steps: [Int32] = [0, 9, 14, 27, 37, 77, 87, 125, 144, 157, 166, 197, 207, 229, 254, 280, 297, 328, 338, 364,
                                 372, 386, 402, 421, 434, 439, 445, 480, 496]

    /// 0 for no attenuation, then 6 dB each up to 8.
    static func attenuatorStep(for tenths: Int32) -> UInt8 {
        UInt8(min(8, max(0, (Double(steps.last! - tenths) / 60).rounded())))
    }
}
