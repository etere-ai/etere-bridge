// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Observation

/// A radio of one's own, put within reach of other programs by Hamlib's rigctld.
@MainActor @Observable
public final class RigDesk {
    public enum Trouble: Equatable, Sendable {
        case portInUse, cannotListen
        case engineMissing, engineStopped
    }

    public enum Stage: Equatable, Sendable {
        case off
        /// rigctld is up, or nearly, and has not heard from the radio yet.
        case calling
        /// It has been asked and has not answered.
        case silent
        case ready
        case blocked(Trouble)
    }

    /// What the dial says.
    public struct Dial: Equatable, Sendable {
        public var frequency: Double?
        public var mode: String?
    }

    /// Everything needed to start, kept from one day to the next.
    public struct Setup: Codable, Equatable, Sendable {
        public var model: Int?
        /// A path in /dev, or host and port.
        public var device = ""
        /// Nil for the one Hamlib uses with that model.
        public var speed: Int?
        public var port: UInt16 = 4_532
        public var openToHome = false

        public init() {}
    }

    public private(set) var stage = Stage.off
    public private(set) var isOn = false
    public private(set) var models: [RigModel] = []
    /// Nil until rigctld has told, for the model chosen.
    public private(set) var link: RigLink?
    public private(set) var ports: [String] = []
    public private(set) var dial = Dial()
    public private(set) var traffic = RigTraffic()
    /// Off again every time it stops: a licence is not something to leave on.
    public private(set) var mayTransmit = false
    public private(set) var setup: Setup

    @ObservationIgnored private let engine: RigEngine
    @ObservationIgnored private let pace: Duration
    @ObservationIgnored private var gate: RigGate?
    @ObservationIgnored private var running: RigEngine.Running?
    @ObservationIgnored private var changing: Task<Void, Never>?
    @ObservationIgnored private var learning = Task<Void, Never> {}
    @ObservationIgnored private var watching: [Task<Void, Never>] = []

    /// `changes` speaks up when something is plugged in or pulled out.
    public init(engine: RigEngine = .bundled, setup: Setup = Setup(), changes: AsyncStream<Void> = AsyncStream { $0.finish() },
                pace: Duration = .seconds(2)) {
        self.engine = engine
        self.setup = setup
        self.pace = pace
        lookForPorts()
        watching.append(Task { [weak self] in
            for await _ in changes {
                // The port appears a little after the cable.
                try? await Task.sleep(for: .seconds(1))
                self?.lookForPorts()
            }
        })
        learning = Task { [weak self] in
            let models = await engine.models()
            self?.models = models
            await self?.learnLink()
        }
    }

    isolated deinit { watching.forEach { $0.cancel() } }

    public var model: RigModel? { models.first { $0.id == setup.model } }

    /// What rigctld is told with -r, nil when there is nothing to tell.
    private var device: String? {
        switch link {
        case .serial: setup.device
        case .network where !setup.device.isEmpty: setup.device
        default: nil
        }
    }

    public var canStart: Bool {
        guard setup.model != nil else { return false }
        switch link {
        case .serial: return setup.device.hasPrefix("/dev/cu.")
        // Empty is fine: each of these has an address of its own to begin with.
        case .network: return setup.device.isEmpty || setup.device.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9.\-]{0,99}(:\d{1,5})?/) != nil
        case .nothing: return true
        case .unreachable, nil: return false
        }
    }

    // MARK: choices, only while off

    public func choose(model: Int) {
        guard !isOn, model != setup.model else { return }
        setup.model = model
        setup.speed = nil
        link = nil
        Task { await learnLink() }
    }

    public func change(_ what: (inout Setup) -> Void) {
        guard !isOn else { return }
        var new = setup
        what(&new)
        new.model = setup.model
        if new.port == 0 { new.port = setup.port }
        setup = new
    }

    private func learnLink() async {
        guard let model = setup.model else { return }
        let link = await engine.link(of: model)
        guard model == setup.model else { return }
        self.link = link
        lookForPorts()
        if let speed = setup.speed, !link.speeds.contains(speed) { setup.speed = nil }
    }

    /// Picks the port by itself when there is only one.
    private func lookForPorts() {
        ports = SerialPorts.all()
        guard !isOn else { return }
        switch link {
        case .serial where !setup.device.hasPrefix("/dev/"): setup.device = ports.count == 1 ? ports[0] : ""
        case .network where setup.device.hasPrefix("/dev/"): setup.device = ""
        default: break
        }
    }

    // MARK: on and off

    /// For those on the home network. Programs on this Mac have always had it.
    public func letTransmit(_ on: Bool) {
        guard !on || (isOn && setup.openToHome) else { return }
        mayTransmit = on
        gate?.letTransmit(on)
    }

    /// At launch, when rigctld has not said yet how this radio is reached.
    public func turnOnWhenKnown() {
        Task {
            await learning.value
            turn(on: true)
        }
    }

    public func turn(on: Bool) {
        guard on != isOn, !on || canStart else { return }
        isOn = on
        let before = changing
        changing = Task {
            await before?.value
            if on { await start() } else { await stop(leaving: .off) }
        }
    }

    /// For the way out: the radio let go, the key up, rigctld gone.
    public func shutDown() async {
        turn(on: false)
        await changing?.value
    }

    private func start() async {
        guard isOn, let model = setup.model, let inside = LoopbackLine.freePort() else { return }
        stage = .calling
        let gate = RigGate(port: setup.port, engine: inside, openToHome: setup.openToHome) { [weak self] in
            Task { @MainActor in self?.fail(.cannotListen) }
        }
        do {
            try await gate.start()
        } catch {
            isOn = false
            return stage = .blocked(error == .portInUse ? .portInUse : .cannotListen)
        }
        self.gate = gate
        do {
            running = try engine.run(RigEngine.arguments(model: model, device: device, speed: setup.speed, port: inside)) { [weak self] in
                // Not when it is this app that stops it: the gate goes first.
                Task { @MainActor in if self?.gate === gate { self?.fail(.engineStopped) } }
            }
        } catch {
            return await stop(leaving: .blocked(.engineMissing))
        }
        follow(gate, at: inside)
    }

    private func fail(_ trouble: Trouble) {
        guard isOn else { return }
        isOn = false
        let before = changing
        changing = Task {
            await before?.value
            await stop(leaving: .blocked(trouble))
        }
    }

    private func stop(leaving stage: Stage) async {
        isOn = false
        mayTransmit = false
        // First the door, so that whoever holds the key down lets go of it
        // while there is still a rigctld to tell the radio.
        await gate?.stop()
        gate = nil
        await running?.stop()
        running = nil
        dial = Dial()
        traffic = RigTraffic()
        self.stage = stage
    }

    /// Asks the radio where it is, over and over: it is the only way to know
    /// that model, port and speed are the right ones.
    private func follow(_ gate: RigGate, at port: UInt16) {
        Task { [weak self] in
            while self?.gate === gate {
                let now = gate.snapshot
                if self?.traffic != now { self?.traffic = now }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        Task { [weak self, pace] in
            var line: LoopbackLine?
            while self?.gate === gate {
                if line == nil {
                    let new = LoopbackLine(port: .init(rawValue: port)!)
                    if await new.open() { line = new }
                }
                let frequency = await line?.ask("get_freq")
                let mode = frequency == nil ? nil : await line?.ask("get_mode")
                guard let self, self.gate === gate else { break }
                if let frequency, Self.heard(frequency) {
                    let new = Dial(frequency: Self.value("Frequency", in: frequency).flatMap(Double.init), mode: Self.value("Mode", in: mode ?? []))
                    if new != dial { dial = new }
                    if stage != .ready { stage = .ready }
                } else if line != nil || stage == .ready {
                    dial = Dial()
                    stage = .silent
                    if frequency == nil {
                        line?.close()
                        line = nil
                    }
                }
                try? await Task.sleep(for: line == nil ? .milliseconds(200) : pace)
            }
            line?.close()
        }
    }

    /// Some radios can be tuned but not asked: Hamlib's "not implemented" and
    /// "not available" say nothing against the cable.
    private static func heard(_ answer: [String]) -> Bool { ["RPRT 0", "RPRT -4", "RPRT -11"].contains(answer.last) }

    private static func value(_ name: String, in answer: [String]) -> String? {
        answer.first { $0.hasPrefix(name + ": ") }.map { String($0.dropFirst(name.count + 2)) }
    }
}
