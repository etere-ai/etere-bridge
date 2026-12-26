// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import CRTLSDR
import Foundation

public struct RTLStickSource: ReceiverSource {
    public init() {}

    public func list() -> [ReceiverInfo] {
        (0 ..< rtlsdr_get_device_count()).map { index in
            // They stay empty when another program holds the stick.
            let strings = USBStrings { rtlsdr_get_device_usb_strings(index, $0, $1, $2) }
            return ReceiverInfo(id: .init(family: .rtlSDR, index: Int(index)),
                                name: strings?.name ?? String(cString: rtlsdr_get_device_name(index)),
                                serial: strings?.serial)
        }
    }

    public func open(_ info: ReceiverInfo) throws(ReceiverError) -> any Receiver {
        var device: OpaquePointer?
        let status = rtlsdr_open(&device, UInt32(info.id.index))
        guard status == 0, let device else {
            switch status {
            // libusb: ACCESS and BUSY, which one depends on how the other program holds it.
            case -3, -6: throw .busy
            // NO_DEVICE, and librtlsdr's own answer for an index that is no longer there.
            case -4, -1: throw .gone
            default: throw .failed
            }
        }
        // FC2580: its driver has no licence notice and is left out of the build.
        guard let tuner = Tuner(rawValue: rtlsdr_get_tuner_type(device).rawValue), tuner != .fc2580 else {
            rtlsdr_close(device)
            throw .unsupportedTuner
        }
        return RTLStick(device: device, tuner: tuner)
    }
}

/// librtlsdr allows control calls from one thread while another sits in
/// rtlsdr_read_async: rtl_tcp itself works that way.
final class RTLStick: Receiver, @unchecked Sendable {
    let tuner: Tuner
    let gains: [Int32]
    let coverage: [ClosedRange<UInt32>]
    let biasTee: BiasTee
    private let device: OpaquePointer

    /// 32 ms at 1.024 MS/s: short enough for the ear, long enough not to wake
    /// the Mac hundreds of times a second at the highest rate.
    private static let chunk: UInt32 = 65_536
    private static let chunksInFlight: UInt32 = 15

    init(device: OpaquePointer, tuner: Tuner) {
        self.device = device
        self.tuner = tuner
        var steps = [Int32](repeating: 0, count: Int(max(0, rtlsdr_get_tuner_gains(device, nil))))
        rtlsdr_get_tuner_gains(device, &steps)
        gains = steps
        // The same bit librtlsdr looks at when it decides never to switch it off.
        var eeprom = [UInt8](repeating: 0xFF, count: 8)
        rtlsdr_read_eeprom(device, &eeprom, 0, 8)
        biasTee = eeprom[7] & 0x02 == 0 ? .alwaysOn : .switchable
        // There is no floor: below 24 MHz the antenna can reach the converter
        // without passing through the tuner.
        coverage = switch tuner {
        case .e4000: [1 ... 2_200_000_000]
        case .fc0012: [1 ... 948_600_000]
        case .fc0013: [1 ... 1_100_000_000]
        case .fc2580: [1 ... 924_000_000]
        case .r820t, .r828d: [1 ... 1_766_000_000]
        }
    }

    var isPresent: Bool { USBStrings { rtlsdr_get_usb_strings(device, $0, $1, $2) } != nil }

    func apply(_ command: Command) -> Bool {
        switch command {
        case .frequency(let hz): return rtlsdr_set_center_freq(device, hz) == 0
        case .sampleRate(let rate): return rtlsdr_set_sample_rate(device, rate) == 0
        case .manualGain(let on): return rtlsdr_set_tuner_gain_mode(device, on ? 1 : 0) == 0
        case .gain(let tenths): return rtlsdr_set_tuner_gain(device, tenths) == 0
        // -2 means it was already there.
        case .correction(let ppm): return [0, -2].contains(rtlsdr_set_freq_correction(device, ppm))
        case .intermediateGain(let stage, let tenths): return rtlsdr_set_tuner_if_gain(device, stage, tenths) == 0
        case .digitalGainControl(let on): return rtlsdr_set_agc_mode(device, on ? 1 : 0) == 0
        case .directSampling(let input): return rtlsdr_set_direct_sampling(device, input) == 0
        }
    }

    func setBiasTee(_ on: Bool) { rtlsdr_set_bias_tee(device, on ? 1 : 0) }

    private final class Reading {
        let device: OpaquePointer
        let take: (UnsafeRawBufferPointer) -> Bool

        init(device: OpaquePointer, take: @escaping (UnsafeRawBufferPointer) -> Bool) {
            self.device = device
            self.take = take
        }
    }

    func read(_ take: @escaping (UnsafeRawBufferPointer) -> Bool) {
        let reading = Reading(device: device, take: take)
        // Without this the stick sends nothing after it has been opened.
        rtlsdr_reset_buffer(device)
        withExtendedLifetime(reading) {
            _ = rtlsdr_read_async(device, { bytes, count, context in
                guard let bytes, let context else { return }
                let reading = Unmanaged<Reading>.fromOpaque(context).takeUnretainedValue()
                if !reading.take(UnsafeRawBufferPointer(start: bytes, count: Int(count))) {
                    rtlsdr_cancel_async(reading.device)
                }
            }, Unmanaged.passUnretained(reading).toOpaque(), Self.chunksInFlight, Self.chunk)
        }
    }

    func interruptReading() { rtlsdr_cancel_async(device) }

    func close() { rtlsdr_close(device) }
}

/// What the stick says about itself.
private struct USBStrings {
    let name: String?
    let serial: String?

    /// Nil when the stick does not answer.
    init?(_ ask: (UnsafeMutablePointer<CChar>, UnsafeMutablePointer<CChar>, UnsafeMutablePointer<CChar>) -> Int32) {
        // librtlsdr writes up to 256 bytes in each.
        var maker = [CChar](repeating: 0, count: 256), product = maker, number = maker
        guard ask(&maker, &product, &number) == 0 else { return nil }
        let words = [maker, product].map(Self.text).filter { !$0.isEmpty }
        name = words.isEmpty ? nil : words.joined(separator: " ")
        serial = Self.text(number).isEmpty ? nil : Self.text(number)
    }

    private static func text(_ characters: [CChar]) -> String {
        String(decoding: characters.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
    }
}
