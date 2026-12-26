// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import BridgeCore
import Foundation
import Synchronization

/// A USB port of one family, with nothing real in it: sticks come and go when told to.
public final class SimulatedPort: ReceiverSource {
    private struct State {
        var plugged: [ReceiverInfo] = []
        var opened: [SimulatedReceiver] = []
        var refusal: ReceiverError?
    }

    public let changes: AsyncStream<Void>
    private let sink: AsyncStream<Void>.Continuation
    private let state = Mutex(State())
    private let stations: [Double]
    /// Times faster than the clock.
    private let speed: Double

    private let family: ReceiverInfo.Family

    public init(_ family: ReceiverInfo.Family = .rtlSDR, stations: [Double] = [100_100_000], speed: Double = 1) {
        self.family = family
        self.stations = stations
        self.speed = speed
        (changes, sink) = AsyncStream.makeStream(of: Void.self)
    }

    public func plug(_ name: String = "RTLSDRBlog Blog V4", serial: String? = "00000001") {
        state.withLock { $0.plugged.append(ReceiverInfo(id: .init(family: family, index: $0.plugged.count), name: name, serial: serial)) }
        sink.yield()
    }

    public func unplugAll() {
        let opened = state.withLock { state in
            state.plugged = []
            return state.opened
        }
        opened.forEach { $0.pullOut() }
        sink.yield()
    }

    /// What `open` answers from now on, nil to let it through.
    public func refuse(with error: ReceiverError?) { state.withLock { $0.refusal = error } }

    public var lastOpened: SimulatedReceiver? { state.withLock { $0.opened.last } }

    public func list() -> [ReceiverInfo] { state.withLock { $0.plugged } }

    public func open(_ info: ReceiverInfo) throws(ReceiverError) -> any Receiver {
        let refusal = state.withLock { $0.plugged.contains(info) ? $0.refusal : .gone }
        if let refusal { throw refusal }
        let receiver = SimulatedReceiver(stations: stations, speed: speed, wide: family == .airspyHF)
        state.withLock { $0.opened.append(receiver) }
        return receiver
    }
}

/// Steady carriers at fixed places on the band, heard through whatever centre
/// and sample rate it has been given.
public final class SimulatedReceiver: Receiver {
    public struct State: Sendable {
        public var commands: [Command] = []
        public var center = 0.0
        public var rate = 2_048_000.0
        public var biasTee = false
        public var closed = false
        public var produced = 0
        var present = true
        var interrupted = false
    }

    public let tuner = Tuner.r828d
    public let gains: [Int32] = [0, 9, 14, 27, 37, 77, 87, 125, 144, 157, 166, 197, 207, 229, 254, 280, 297, 328, 338, 364,
                                 372, 386, 402, 421, 434, 439, 445, 480, 496]
    public let coverage: [ClosedRange<UInt32>] = [1 ... 1_766_000_000]
    public let biasTee = BiasTee.switchable
    private let stations: [Double]
    private let speed: Double
    private let shared = Mutex(State())

    static let pairs = 32_768

    /// The way an HF+ works: floats at a rate of its own, brought down to what
    /// the client asked for by the same code the real one goes through.
    private let narrowing: EightBitStream?
    static let wideRate = 768_000.0
    /// How strong the stations are, where 1 is full scale.
    static let wideLevel: Float = 0.001

    init(stations: [Double], speed: Double, wide: Bool) {
        narrowing = wide ? EightBitStream(inputRate: Int(Self.wideRate)) : nil
        self.stations = stations
        self.speed = speed
    }

    public var state: State { shared.withLock { $0 } }
    public var isPresent: Bool { state.present }

    func pullOut() { shared.withLock { $0.present = false } }

    public func apply(_ command: Command) -> Bool {
        shared.withLock {
            $0.commands.append(command)
            if case .frequency(let hz) = command { $0.center = Double(hz) }
            if case .sampleRate(let rate) = command { $0.rate = Double(rate) }
            return $0.present
        }
    }

    public func setBiasTee(_ on: Bool) { shared.withLock { $0.biasTee = on } }

    public func read(_ take: @escaping (UnsafeRawBufferPointer) -> Bool) {
        if let narrowing { return readWide(narrowing, take) }
        shared.withLock { $0.interrupted = false }
        var tuned = (center: -1.0, rate: 0.0)
        var chunk: [UInt8] = []
        var due = ContinuousClock.now
        while true {
            let now = state
            guard now.present, !now.interrupted else { return }
            if tuned != (now.center, now.rate) {
                tuned = (now.center, now.rate)
                chunk = carriers(center: now.center, rate: now.rate)
            }
            guard chunk.withUnsafeBytes(take) else { return }
            shared.withLock { $0.produced += Self.pairs }
            due += .seconds(Double(Self.pairs) / now.rate / speed)
            let early = ContinuousClock.now.duration(to: due)
            if early > .zero { Thread.sleep(forTimeInterval: early / .seconds(1)) }
        }
    }

    public func interruptReading() { shared.withLock { $0.interrupted = true } }

    public func close() { shared.withLock { $0.closed = true } }

    private func readWide(_ narrowing: EightBitStream, _ take: @escaping (UnsafeRawBufferPointer) -> Bool) {
        shared.withLock { $0.interrupted = false }
        var center = -1.0
        var chunk: [Float] = []
        var due = ContinuousClock.now
        while true {
            let now = state
            guard now.present, !now.interrupted else { return }
            narrowing.setOutputRate(Int(now.rate))
            if center != now.center {
                center = now.center
                chunk = carriers(center: center, rate: Self.wideRate).map { (Float($0) - 127.5) / 100 * Self.wideLevel }
            }
            guard chunk.withUnsafeBufferPointer({ narrowing.convert($0, take) }) else { return }
            shared.withLock { $0.produced += Self.pairs }
            due += .seconds(Double(Self.pairs) / Self.wideRate / speed)
            let early = ContinuousClock.now.duration(to: due)
            if early > .zero { Thread.sleep(forTimeInterval: early / .seconds(1)) }
        }
    }

    /// Rounded to a whole number of turns per chunk, so that the same chunk
    /// over and over is one unbroken carrier.
    private func carriers(center: Double, rate: Double) -> [UInt8] {
        let n = Self.pairs
        let turns = stations.map { ($0 - center) / rate }.filter { abs($0) < 0.5 }.map { ($0 * Double(n)).rounded() }
        var bytes = [UInt8](repeating: 128, count: n * 2)
        guard !turns.isEmpty else { return bytes }
        let level = 100 / Double(turns.count)
        for i in 0 ..< n {
            var re = 0.0, im = 0.0
            for turn in turns {
                let angle = 2 * Double.pi * (turn * Double(i) / Double(n)).truncatingRemainder(dividingBy: 1)
                re += cos(angle)
                im += sin(angle)
            }
            bytes[2 * i] = UInt8(127.5 + level * re)
            bytes[2 * i + 1] = UInt8(127.5 + level * im)
        }
        return bytes
    }
}
