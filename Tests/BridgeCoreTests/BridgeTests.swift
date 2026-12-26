// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import SimulatedReceiver
import Testing
@testable import BridgeCore

/// One at a time: each has its port, but some measure memory and time.
@MainActor @Suite(.serialized) struct BridgeTests {
    static func freePort() -> UInt16 {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(probe) }
        var address = Listener.loopback(0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(probe, $0, size)
                _ = getsockname(probe, $0, &size)
            }
        }
        return address.sin_port.bigEndian
    }

    func until(_ what: Comment, within limit: Duration = .seconds(5), _ met: () -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while !met() {
            try #require(ContinuousClock.now < end, what)
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Off the main actor: the socket blocks, and the bridge needs the main one.
    func away<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: work).value
    }

    func started(_ port: SimulatedPort, plugged: Bool = true) async throws -> Bridge {
        if plugged { port.plug() }
        let bridge = Bridge(sources: [.rtlSDR: port], changes: port.changes, port: Self.freePort(), advertised: false, retry: .milliseconds(200))
        bridge.turn(on: true)
        try await until("on") { bridge.stage == (plugged ? .ready : .waitingForReceiver) }
        return bridge
    }

    @Test func greetsAndTunes() async throws {
        let port = SimulatedPort()
        let bridge = try await started(port)
        let listener = try Listener(port: bridge.port)
        let hello = try await away { try listener.greeting() }
        #expect(hello == ("RTL0", 6, 29))
        let receiver = try #require(port.lastOpened)

        listener.write(Listener.order(0x02, 1_024_000) + Listener.order(0x01, 100_000_000))
        try await until("tuned") { receiver.state.commands.suffix(2) == [.sampleRate(1_024_000), .frequency(100_000_000)] }
        // Past what was on its way before the orders arrived.
        _ = try await away { try listener.read(4_000_000) }
        #expect(abs(try await away { try listener.strongest(rate: 1_024_000) } - 100_000) < 600)

        listener.write(Listener.order(0x01, 100_300_000))
        try await until("moved") { receiver.state.center == 100_300_000 }
        _ = try await away { try listener.read(4_000_000) }
        #expect(abs(try await away { try listener.strongest(rate: 1_024_000) } + 200_000) < 600)

        try await until("told") { bridge.telemetry.client == "127.0.0.1" && bridge.telemetry.frequency == 100_300_000 }
        #expect(bridge.telemetry.sampleRate == 1_024_000)
        #expect(bridge.telemetry.lostSamples == 0)
        await bridge.shutDown()
        #expect(receiver.state.closed && bridge.stage == .off)
    }

    /// From floats at 768 kS/s, through everything a real HF+ goes through but the USB.
    @Test func wideReceiverAnswersAtTheRateAskedFor() async throws {
        let port = SimulatedPort(.airspyHF, stations: [7_150_000])
        port.plug("Airspy HF+", serial: "3B52EB5DAC35398D")
        let bridge = Bridge(sources: [.airspyHF: port], changes: port.changes, port: Self.freePort(), advertised: false)
        bridge.turn(on: true)
        try await until("on") { bridge.stage == .ready }
        #expect(bridge.active?.id.family == .airspyHF)
        for rate: UInt32 in [1_024_000, 2_400_000, 250_000] {
            // A caller each: samples at the last rate would still be on their way.
            let listener = try Listener(port: bridge.port)
            _ = try await away { try listener.greeting() }
            listener.write(Listener.order(0x02, rate) + Listener.order(0x01, 7_100_000))
            try await until("rate") { port.lastOpened?.state.rate == Double(rate) }
            _ = try await away { try listener.read(4 * Int(rate)) }
            // Two seconds of it, on the clock.
            let began = ContinuousClock.now
            _ = try await away { try listener.read(4 * Int(rate)) }
            #expect(abs(began.duration(to: .now) / .seconds(1) - 2) < 0.3)
            #expect(abs(try await away { try listener.strongest(rate: Double(rate)) } - 50_000) < 1_200)
            // Raised from a thousandth of full scale to half of it.
            let bytes = try await away { try listener.read(20_000) }
            #expect((100 ... 250).contains(Int(bytes.max()!) - Int(bytes.min()!)))
            #expect(bridge.telemetry.lostSamples == 0)
        }
        await bridge.shutDown()
    }

    @Test func badOrdersDoNothing() async throws {
        let port = SimulatedPort()
        let bridge = try await started(port)
        let listener = try Listener(port: bridge.port)
        _ = try await away { try listener.greeting() }
        let receiver = try #require(port.lastOpened)
        try await until("fresh") { receiver.state.commands.count == 6 }

        listener.write(Listener.order(0x01, .max) + Listener.order(0x02, 7) + Listener.order(0x0E, 1) + Listener.order(0x0A, 1))
        // One good order in three pieces, at different times.
        let good = Listener.order(0x01, 7_100_000)
        for piece in [good[..<1], good[1 ..< 4], good[4...]] {
            listener.write(Array(piece))
            try await Task.sleep(for: .milliseconds(30))
        }
        try await until("the good one") { receiver.state.commands.last == .frequency(7_100_000) }
        #expect(receiver.state.commands.count == 7)
        #expect(!receiver.state.biasTee)

        var random = SystemRandomNumberGenerator()
        for _ in 0 ..< 200 { listener.write((0 ..< 5_000).map { _ in UInt8.random(in: 0 ... 255, using: &random) }) }
        _ = try await away { try listener.read(500_000) }
        #expect(!receiver.state.biasTee)
        #expect(bridge.stage == .ready)
        await bridge.shutDown()
    }

    @Test func oneClientAtATime() async throws {
        let port = SimulatedPort()
        let bridge = try await started(port)
        var first: Listener? = try Listener(port: bridge.port)
        _ = try await away { [first] in try first!.greeting() }
        let second = try Listener(port: bridge.port)
        await #expect(throws: Listener.Closed.self) { try await self.away { try second.greeting() } }

        first!.write(Listener.order(0x09, 2))
        try await until("direct") { port.lastOpened?.state.commands.last == .directSampling(2) }
        first = nil
        // At once: this is what programs do when they stop and start again.
        try await Task.sleep(for: .milliseconds(5))
        let third = try Listener(port: bridge.port)
        _ = try await away { try third.greeting() }
        try await until("reset") { port.lastOpened?.state.commands.suffix(6).contains(.directSampling(0)) == true }
        await bridge.shutDown()
    }

    @Test func slowClientLosesSamplesAndDeadOneIsDropped() async throws {
        let port = SimulatedPort(speed: 20)
        let bridge = try await started(port)
        let listener = try Listener(port: bridge.port)
        _ = try await away { try listener.greeting() }
        let before = footprint()
        // Reads a little now and then, far less than what is sent.
        for _ in 0 ..< 12 {
            _ = try await away { try listener.read(200_000) }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await until("losing") { bridge.telemetry.lostSamples > 0 }
        #expect(bridge.telemetry.client != nil)
        // Then stops for good.
        try await until("dropped", within: .seconds(12)) { bridge.telemetry.client == nil }
        #expect(footprint() - before < 30_000_000)
        let other = try Listener(port: bridge.port)
        #expect(try await away { try other.greeting() }.magic == "RTL0")
        await bridge.shutDown()
    }

    @Test func stickPulledOutAndPutBack() async throws {
        let port = SimulatedPort()
        let bridge = try await started(port)
        let listener = try Listener(port: bridge.port)
        _ = try await away { try listener.greeting() }
        bridge.setBiasTee(true)
        let first = try #require(port.lastOpened)
        try await until("bias tee") { first.state.biasTee }

        port.unplugAll()
        try await until("noticed") { bridge.stage == .waitingForReceiver }
        #expect(first.state.closed && !bridge.biasTeeIsOn)
        await #expect(throws: Listener.Closed.self) { try await self.away { _ = try listener.read(50_000_000) } }
        let early = try Listener(port: bridge.port)
        await #expect(throws: Listener.Closed.self) { try await self.away { try early.greeting() } }

        port.plug()
        try await until("back") { bridge.stage == .ready }
        #expect(port.lastOpened !== first)
        #expect(port.lastOpened?.state.biasTee == false)
        let again = try Listener(port: bridge.port)
        #expect(try await away { try again.greeting() }.magic == "RTL0")
        await bridge.shutDown()
    }

    @Test func pulledOutWithNobodyListening() async throws {
        let port = SimulatedPort()
        let bridge = try await started(port)
        port.unplugAll()
        try await until("noticed") { bridge.stage == .waitingForReceiver }
        await bridge.shutDown()
    }

    @Test func busyStickIsTriedAgain() async throws {
        let port = SimulatedPort()
        port.refuse(with: .busy)
        port.plug()
        let bridge = Bridge(sources: [.rtlSDR: port], changes: port.changes, port: Self.freePort(), advertised: false, retry: .milliseconds(100))
        bridge.turn(on: true)
        try await until("busy") { bridge.stage == .blocked(.receiverBusy) }
        port.refuse(with: nil)
        try await until("free") { bridge.stage == .ready }
        await bridge.shutDown()
    }

    @Test func portTakenBySomeoneElse() async throws {
        let taken = Self.freePort()
        let other = socket(AF_INET, SOCK_STREAM, 0)
        var address = Listener.loopback(taken)
        address.sin_addr.s_addr = INADDR_ANY
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(other, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        Darwin.listen(other, 1)
        let port = SimulatedPort()
        port.plug()
        let bridge = Bridge(sources: [.rtlSDR: port], changes: port.changes, port: taken, advertised: false)
        bridge.turn(on: true)
        try await until("in use") { bridge.stage == .blocked(.portInUse) }
        #expect(!bridge.isOn && port.lastOpened == nil)

        close(other)
        bridge.turn(on: true)
        try await until("free") { bridge.stage == .ready }
        await bridge.shutDown()
    }

    @Test func samePortAfterTurningOffAndOn() async throws {
        let bridge = try await started(SimulatedPort())
        for _ in 0 ..< 5 {
            let listener = try Listener(port: bridge.port)
            _ = try await away { try listener.greeting() }
            await bridge.shutDown()
            bridge.turn(on: true)
            try await until("on again") { bridge.stage == .ready }
        }
        await bridge.shutDown()
    }

    @Test func strangersAreTurnedAway() async throws {
        let number = Self.freePort()
        let port = SimulatedPort()
        port.plug()
        // The test can only call from this Mac, so it is the Mac that is made a stranger.
        let server = StreamServer(port: .init(rawValue: number)!, advertised: false, admits: { _ in false }, onTrouble: {})
        try await server.start()
        await server.attach(try port.open(port.list()[0]))
        let listener = try Listener(port: number)
        await #expect(throws: Listener.Closed.self) { try await self.away { try listener.greeting() } }
        #expect(server.snapshot.refusedStranger == "127.0.0.1")
        #expect(server.snapshot.client == nil)
        await server.stop()
    }

    /// An hour of samples at 1.024 MS/s, 7.4 GB, as fast as they go through.
    @Test func anHourLeavesMemoryWhereItWas() async throws {
        let port = SimulatedPort(speed: 200)
        let bridge = try await started(port)
        let listener = try Listener(port: bridge.port)
        _ = try await away { try listener.greeting() }
        listener.write(Listener.order(0x02, 1_024_000))
        let receiver = try #require(port.lastOpened)
        try await until("rate") { receiver.state.rate == 1_024_000 }
        let reading = Task.detached { while (try? listener.read(1_048_576)) != nil {} }
        try await until("warm") { receiver.state.produced > 60_000_000 }
        let before = footprint(), began = ContinuousClock.now
        let hour = 3_600 * 1_024_000
        var dial: UInt32 = 88_000_000, highest = before
        while receiver.state.produced < hour {
            dial += 1_000
            listener.write(Listener.order(0x01, dial))
            highest = max(highest, footprint())
            try await Task.sleep(for: .milliseconds(20))
            try #require(began.duration(to: .now) < .seconds(58), "slower than expected")
        }
        let growth = highest - before
        print("hour:", began.duration(to: .now), "growth:", growth, "lost:", bridge.telemetry.lostSamples, "sent:", bridge.telemetry.sentSamples)
        #expect(growth < 20_000_000)
        #expect(bridge.telemetry.sentSamples > hour / 2)
        await bridge.shutDown()
        await reading.value
    }

    /// What Activity Monitor calls Memory.
    func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Int(info.phys_footprint)
    }
}
