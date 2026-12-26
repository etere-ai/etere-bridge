// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import CLibUSB
import Foundation
import Synchronization

/// Airspy Mini and R2, which look the same on the cable. No library behind
/// this one: since June 2025 the converter in libairspy comes with limits on
/// commercial use that the GPL does not allow. The samples are turned by our
/// own `RealToIQ`, and the requests are written here.
public struct AirspyMiniSource: ReceiverSource {
    public init() {}

    public func list() -> [ReceiverInfo] {
        USBCable.attached { found in
            found.enumerated().map { index, device in
                ReceiverInfo(id: .init(family: .airspyMini, index: index), name: "Airspy Mini / R2", serial: USBCable.serial(of: device))
            }
        }
    }

    public func open(_ info: ReceiverInfo) throws(ReceiverError) -> any Receiver {
        try AirspyMini(cable: USBCable(index: info.id.index))
    }
}

/// The way to one Airspy, so that the tests can put another end to it.
protocol AirspyCable: AnyObject, Sendable {
    /// Up to `length` bytes, nil if the receiver did not answer.
    func ask(_ request: AirspyMini.Request, index: UInt16, length: Int) -> [UInt8]?
    func tell(_ request: AirspyMini.Request, value: UInt16, _ data: [UInt8]) -> Bool
    /// Queues the reads, calls `ready`, then hands over blocks on this very
    /// thread until `stopped` answers true or the receiver goes away.
    func stream(ready: () -> Bool, stopped: () -> Bool, take: @escaping (UnsafeBufferPointer<UInt16>) -> Bool)
    func close()
}

/// The requests are those of libairspy 1.0.12 (airspy.c, BSD-3-Clause, see
/// App/airspyone-BSD-3-Clause.txt). Its memory, clock, tuner registers and GPIO
/// pins are never touched; the bias tee is one of those pins, so it stays as
/// it was found.
final class AirspyMini: Receiver, @unchecked Sendable {
    enum Request: UInt8 {
        case receiverMode = 1, firmware = 10
        case setSampleRate = 12, setFrequency, setLNAGain, setMixerGain, setVGAGain, setLNAAGC, setMixerAGC
        case sampleRates = 25, setPacking
    }

    /// 5 ms at 3 MS/s.
    static let blockSamples = 16_384

    /// Its tuner is an R820T2.
    let tuner = Tuner.r820t
    let gains = HFPlusGain.steps
    let coverage: [ClosedRange<UInt32>] = [24_000_000 ... 1_700_000_000]
    let biasTee = BiasTee.notDriven
    private let cable: any AirspyCable
    private let stream: EightBitStream
    private let interrupted = Atomic(false)
    /// Touched by commands only, which come one at a time.
    private var frequency: UInt32 = 100_000_000
    private var correction: Int32 = 0

    init(cable: any AirspyCable) throws(ReceiverError) {
        self.cable = cable
        guard let rates = Self.rates(cable), let rate = rates.min(), let index = rates.firstIndex(of: rate) else {
            cable.close()
            throw .failed
        }
        // Sixteen bits a sample. Firmware too old to know the request sends nothing else.
        _ = cable.ask(.setPacking, index: 0, length: 1)
        // The lowest rate, 3 MS/s on a Mini, is already more than rtl_tcp programs ask for.
        guard cable.ask(.setSampleRate, index: UInt16(index), length: 1) != nil else {
            cable.close()
            throw .failed
        }
        stream = EightBitStream(inputRate: Int(rate))
    }

    /// Pairs a second. The converter runs at twice as much and sends real samples.
    private static func rates(_ cable: any AirspyCable) -> [UInt32]? {
        func words(_ index: Int, _ count: Int) -> [UInt32]? {
            guard let bytes = cable.ask(.sampleRates, index: UInt16(index), length: count * 4), bytes.count == count * 4 else { return nil }
            return (0 ..< count).map { word in (0 ..< 4).reduce(0) { $0 | UInt32(bytes[word * 4 + $1]) << ($1 * 8) } }
        }
        guard let count = words(0, 1)?[0], (1 ... 32).contains(count), let rates = words(Int(count), Int(count)),
              rates.allSatisfy({ (1_000_000 ... 20_000_000).contains($0) }) else { return nil }
        return rates
    }

    var isPresent: Bool { cable.ask(.firmware, index: 0, length: 127) != nil }

    func apply(_ command: Command) -> Bool {
        switch command {
        case .frequency(let hz):
            frequency = hz
            return tune()
        case .correction(let ppm):
            correction = ppm
            return tune()
        case .sampleRate(let rate):
            stream.setOutputRate(Int(rate))
            return true
        case .manualGain(let on):
            // The last amplifier has no automatic gain: it waits in the middle.
            return on ? set(.setMixerAGC, 0) && set(.setLNAAGC, 0)
                : set(.setVGAGain, 10) && set(.setLNAAGC, 1) && set(.setMixerAGC, 1)
        case .gain(let tenths):
            let step = AirspyMiniGain.step(for: tenths)
            return set(.setVGAGain, step.vga) && set(.setMixerGain, step.mixer) && set(.setLNAGain, step.lna)
        // Parts it does not have.
        case .intermediateGain, .digitalGainControl, .directSampling: return true
        }
    }

    /// A crystal that runs fast by so many ppm lands as much too high.
    private func tune() -> Bool {
        let hz = UInt32((Double(frequency) / (1 + Double(correction) / 1_000_000)).rounded())
        return cable.tell(.setFrequency, value: 0, (0 ..< 4).map { UInt8(truncatingIfNeeded: hz >> ($0 * 8)) })
    }

    /// Settings travel in the index of a request that reads one byte back.
    private func set(_ request: Request, _ value: UInt16) -> Bool { cable.ask(request, index: value, length: 1)?.count == 1 }

    func setBiasTee(_ on: Bool) {}

    func read(_ take: @escaping (UnsafeRawBufferPointer) -> Bool) {
        interrupted.store(false, ordering: .relaxed)
        let folding = RealToIQ(scale: 1 / 2_048, capacity: Self.blockSamples)
        var pairs: [Float] = []
        _ = cable.tell(.receiverMode, value: 0, [])
        cable.stream(ready: { cable.tell(.receiverMode, value: 1, []) }, stopped: { interrupted.load(ordering: .relaxed) }, take: { [self] block in
            folding.process(block, into: &pairs)
            return pairs.withUnsafeBufferPointer { stream.convert($0, take) }
        })
        // On a receiver that was pulled out this fails, and there is nothing to stop.
        _ = cable.tell(.receiverMode, value: 0, [])
    }

    func interruptReading() { interrupted.store(true, ordering: .relaxed) }

    func close() { cable.close() }
}

/// The gain steps of an R820T laid over the three amplifiers of the Airspy.
enum AirspyMiniGain {
    struct Step: Equatable {
        let lna, mixer, vga: UInt16
    }

    /// libairspy's ladder that spares the front end from strong signals, least gain first.
    static let ladder = zip(zip(
        [0, 0, 0, 0, 0, 0, 0, 1, 3, 5, 6, 8, 9, 8, 9, 9, 10, 12, 13, 14, 14, 14],
        [0, 0, 1, 1, 1, 1, 2, 2, 0, 0, 1, 0, 0, 5, 6, 6, 7, 8, 9, 11, 12, 12]),
        [4, 5, 6, 7, 8, 9, 10, 10, 10, 10, 10, 10, 10, 10, 10, 11, 11, 11, 11, 11, 12, 13])
        .map { Step(lna: $0.0, mixer: $0.1, vga: $1) }

    static func step(for tenths: Int32) -> Step {
        let share = Double(tenths) / Double(HFPlusGain.steps.last!)
        return ladder[min(ladder.count - 1, max(0, Int((share * Double(ladder.count - 1)).rounded())))]
    }
}

/// The real cable, through libusb.
private final class USBCable: AirspyCable, @unchecked Sendable {
    private static let bulkInput: UInt8 = 0x81
    private static let timeout: UInt32 = 500
    private static let queuedReads = 16
    /// Set up once and kept: the list is asked for at every plug.
    nonisolated(unsafe) private static let context: OpaquePointer? = {
        var context: OpaquePointer?
        return libusb_init(&context) == 0 ? context : nil
    }()

    private let handle: OpaquePointer

    static func attached<T>(_ use: ([OpaquePointer]) -> T) -> T {
        var devices: UnsafeMutablePointer<OpaquePointer?>?
        guard let context, case let count = libusb_get_device_list(context, &devices), count >= 0, let devices else { return use([]) }
        defer { libusb_free_device_list(devices, 1) }
        return use((0 ..< count).compactMap { devices[$0] }.filter {
            var about = libusb_device_descriptor()
            return libusb_get_device_descriptor($0, &about) == 0 && about.idVendor == 0x1D50 && about.idProduct == 0x60A1
        })
    }

    static func serial(of device: OpaquePointer) -> String? {
        var about = libusb_device_descriptor(), handle: OpaquePointer?
        guard libusb_get_device_descriptor(device, &about) == 0, libusb_open(device, &handle) == 0 else { return nil }
        defer { libusb_close(handle) }
        var text = [UInt8](repeating: 0, count: 64)
        let count = libusb_get_string_descriptor_ascii(handle, about.iSerialNumber, &text, Int32(text.count))
        guard count > 0 else { return nil }
        // "AIRSPY SN:" and sixteen digits.
        return String(decoding: text.prefix(Int(count)), as: UTF8.self).split(separator: ":").last.map(String.init)
    }

    init(index: Int) throws(ReceiverError) {
        var handle: OpaquePointer?
        let status = Self.attached { found -> Int32 in
            guard found.indices.contains(index) else { return LIBUSB_ERROR_NO_DEVICE.rawValue }
            let status = libusb_open(found[index], &handle)
            guard status == 0 else { return status }
            let claimed = libusb_claim_interface(handle, 0)
            if claimed != 0 { libusb_close(handle) }
            return claimed
        }
        switch status {
        case 0: self.handle = handle!
        case LIBUSB_ERROR_ACCESS.rawValue, LIBUSB_ERROR_BUSY.rawValue: throw .busy
        case LIBUSB_ERROR_NO_DEVICE.rawValue, LIBUSB_ERROR_NOT_FOUND.rawValue: throw .gone
        default: throw .failed
        }
    }

    func ask(_ request: AirspyMini.Request, index: UInt16, length: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: length)
        let count = libusb_control_transfer(handle, 0xC0, request.rawValue, 0, index, &bytes, UInt16(length), Self.timeout)
        return count >= 0 ? Array(bytes.prefix(Int(count))) : nil
    }

    func tell(_ request: AirspyMini.Request, value: UInt16, _ data: [UInt8]) -> Bool {
        var data = data
        return libusb_control_transfer(handle, 0x40, request.rawValue, value, 0, &data, UInt16(data.count), Self.timeout) == data.count
    }

    /// Everything here happens on the thread that called `stream`.
    private final class Reads {
        let take: (UnsafeBufferPointer<UInt16>) -> Bool
        var queued = 0
        var isOver = false

        init(take: @escaping (UnsafeBufferPointer<UInt16>) -> Bool) { self.take = take }
    }

    func stream(ready: () -> Bool, stopped: () -> Bool, take: @escaping (UnsafeBufferPointer<UInt16>) -> Bool) {
        let reads = Reads(take: take)
        let bytes = AirspyMini.blockSamples * 4
        libusb_clear_halt(handle, Self.bulkInput)
        let transfers = (0 ..< Self.queuedReads).compactMap { _ in libusb_alloc_transfer(0) }
        let buffers = transfers.map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: bytes) }
        for (transfer, buffer) in zip(transfers, buffers) {
            libusb_fill_bulk_transfer(transfer, handle, Self.bulkInput, buffer, Int32(bytes), { transfer in
                guard let transfer, let context = transfer.pointee.user_data else { return }
                let reads = Unmanaged<Reads>.fromOpaque(context).takeUnretainedValue()
                reads.queued -= 1
                guard !reads.isOver, transfer.pointee.status == LIBUSB_TRANSFER_COMPLETED else { return reads.isOver = true }
                let count = Int(transfer.pointee.actual_length) / 2
                let more = transfer.pointee.buffer.withMemoryRebound(to: UInt16.self, capacity: count) {
                    reads.take(UnsafeBufferPointer(start: $0, count: count))
                }
                if more, libusb_submit_transfer(transfer) == 0 { reads.queued += 1 } else { reads.isOver = true }
            }, Unmanaged.passUnretained(reads).toOpaque(), 0)
            if libusb_submit_transfer(transfer) == 0 { reads.queued += 1 } else { reads.isOver = true }
        }
        // The reads wait for the samples, not the other way round.
        if !reads.isOver, !ready() { reads.isOver = true }
        var cancelled = false
        while reads.queued > 0 {
            if !cancelled, reads.isOver || stopped() {
                reads.isOver = true
                cancelled = true
                transfers.forEach { libusb_cancel_transfer($0) }
            }
            var patience = timeval(tv_sec: 0, tv_usec: 100_000)
            libusb_handle_events_timeout(Self.context, &patience)
        }
        transfers.forEach { libusb_free_transfer($0) }
        buffers.forEach { $0.deallocate() }
        withExtendedLifetime(reads) {}
    }

    func close() {
        libusb_release_interface(handle, 0)
        libusb_close(handle)
    }
}
