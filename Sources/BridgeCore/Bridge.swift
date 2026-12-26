// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network
import Observation

public enum Problem: Equatable, Sendable {
    case portInUse, cannotListen
    case receiverBusy, receiverUnsupported, receiverFailed
}

/// The state of the app: which receiver, whether it is on the network, what is wrong.
///
/// `settle` is the only place that opens and closes things. Every event just
/// asks for another look, so a receiver pulled out halfway through anything ends
/// up in the same few lines.
public struct Mishap: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case blocked(Problem)
        case receiverLost, listenerLost
    }

    public let when: Date
    public let what: Kind
}

@MainActor @Observable
public final class Bridge {
    public enum Stage: Equatable, Sendable {
        case off
        /// On, and nothing to serve until a receiver is plugged in.
        case waitingForReceiver
        case ready
        case blocked(Problem)
    }

    public private(set) var stage = Stage.off
    public private(set) var isOn = false
    public private(set) var receivers: [ReceiverInfo] = []
    /// The one being served.
    public private(set) var active: ReceiverInfo?
    public private(set) var telemetry = Telemetry()
    public private(set) var address = HomeNetwork.ownAddress()
    public private(set) var tuner: Tuner?
    /// What went wrong since the app was opened, newest last, for whoever sends
    /// us a report. Never an address or a serial number.
    public private(set) var mishaps: [Mishap] = []
    public private(set) var biasTeeIsOn = false
    public private(set) var biasTee = BiasTee.none
    public private(set) var port: UInt16
    /// The receiver to use when there is more than one.
    public var chosen: ReceiverInfo.ID?

    @ObservationIgnored private let sources: [ReceiverInfo.Family: any ReceiverSource]
    @ObservationIgnored private let advertised: Bool
    @ObservationIgnored private let retry: Duration
    @ObservationIgnored private var server: StreamServer?
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var lookAgain = false
    @ObservationIgnored private var watching: [Task<Void, Never>] = []
    /// The drivers' list and open are not to be called from two threads at once.
    @ObservationIgnored private let driver = DispatchQueue(label: "bridge.driver")

    /// `changes` speaks up when something is plugged in or pulled out.
    public init(sources: [ReceiverInfo.Family: any ReceiverSource], changes: AsyncStream<Void>, port: UInt16 = 1234, advertised: Bool = true, retry: Duration = .seconds(5)) {
        self.sources = sources
        self.port = port
        self.advertised = advertised
        self.retry = retry
        watching.append(Task { [weak self] in
            for await _ in changes {
                // A receiver shows up before it answers.
                try? await Task.sleep(for: .milliseconds(300))
                self?.look()
            }
        })
        look()
    }

    isolated deinit { watching.forEach { $0.cancel() } }

    public func turn(on: Bool) {
        guard on != isOn else { return }
        isOn = on
        look()
    }

    /// Only while off: programs already connected know the old one.
    public func use(port: UInt16) {
        guard !isOn, port > 0 else { return }
        self.port = port
    }

    /// Off again every time the receiver is opened: nobody should find power on an
    /// antenna socket because of something done last week.
    public func setBiasTee(_ on: Bool) {
        guard active != nil, biasTee == .switchable else { return }
        server?.setBiasTee(on)
        biasTeeIsOn = on
    }

    /// For the way out: leaves the receiver closed and the antenna without power.
    public func shutDown() async {
        turn(on: false)
        while let settling { await settling.value }
    }

    private func look() {
        lookAgain = true
        guard settling == nil else { return }
        settling = Task {
            while lookAgain {
                lookAgain = false
                await settle()
            }
            settling = nil
        }
    }

    private func settle() async {
        guard isOn else {
            await server?.stop()
            server = nil
            forgetReceiver()
            telemetry = Telemetry()
            receivers = await listReceivers()
            stage = .off
            return
        }
        if let server, !server.snapshot.isListening {
            note(.listenerLost)
            await server.stop()
            self.server = nil
            forgetReceiver()
        }
        guard await listen() else { return }
        guard let server else { return }
        if active != nil {
            if await server.receiverIsPresent() { return stage = .ready }
            note(.receiverLost)
            await server.detach()
            forgetReceiver()
        }
        receivers = await listReceivers()
        guard let info = receivers.first(where: { $0.id == chosen }) ?? receivers.first else {
            return stage = .waitingForReceiver
        }
        do {
            let receiver = try await open(info)
            await server.attach(receiver)
            active = info
            biasTee = receiver.biasTee
            tuner = receiver.tuner
            stage = .ready
        } catch .gone {
            stage = .waitingForReceiver
        } catch {
            block(error == .busy ? .receiverBusy : error == .unsupportedTuner ? .receiverUnsupported : .receiverFailed)
            // Nothing tells when another program lets go of the receiver.
            Task { [weak self, retry] in
                try? await Task.sleep(for: retry)
                if case .blocked = self?.stage { self?.look() }
            }
        }
    }

    /// True once the port is ours.
    private func listen() async -> Bool {
        guard server == nil else { return true }
        let server = StreamServer(port: NWEndpoint.Port(rawValue: port)!, advertised: advertised) { [weak self] in
            Task { @MainActor in self?.look() }
        }
        do {
            try await server.start()
        } catch {
            isOn = false
            block(error == .portInUse ? .portInUse : .cannotListen)
            receivers = await listReceivers()
            return false
        }
        self.server = server
        Task { [weak self] in
            while let self, self.server === server {
                let now = server.snapshot
                if now != telemetry { telemetry = now }
                let own = HomeNetwork.ownAddress()
                if own != address { address = own }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return true
    }

    private func block(_ problem: Problem) {
        // A busy receiver is tried again every few seconds: once is enough.
        if stage != .blocked(problem) { note(.blocked(problem)) }
        stage = .blocked(problem)
    }

    private func note(_ what: Mishap.Kind) {
        mishaps = mishaps.suffix(19) + [Mishap(when: .now, what: what)]
    }

    private func forgetReceiver() {
        tuner = nil
        active = nil
        biasTeeIsOn = false
        biasTee = .none
    }

    private func listReceivers() async -> [ReceiverInfo] {
        await withCheckedContinuation { continuation in
            driver.async { [sources] in continuation.resume(returning: sources.values.flatMap { $0.list() }) }
        }
    }

    private func open(_ info: ReceiverInfo) async throws(ReceiverError) -> any Receiver {
        guard let source = sources[info.id.family] else { throw .gone }
        let result: Result<any Receiver, ReceiverError> = await withCheckedContinuation { continuation in
            driver.async {
                do throws(ReceiverError) { continuation.resume(returning: .success(try source.open(info))) } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        return try result.get()
    }
}
