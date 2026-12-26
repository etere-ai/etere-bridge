// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network
import Synchronization

/// What the window shows while the server runs.
public struct Telemetry: Equatable, Sendable {
    var isListening = false
    public var client: String?
    public var frequency: UInt32 = 0
    public var sampleRate: UInt32 = 0
    /// I/Q pairs since the client came in.
    public var sentSamples = 0
    public var lostSamples = 0
    /// The last address turned away for not being on the local network.
    public var refusedStranger: String?
}

public enum ServerError: Error, Equatable, Sendable {
    case portInUse, failed
}

/// An rtl_tcp server for one receiver and one client at a time.
///
/// Everything about connections happens on `net`. What goes to the receiver
/// happens on `control`, because a USB transfer can take its time and samples
/// must not wait for it.
final class StreamServer: @unchecked Sendable {
    typealias Admission = @Sendable (IPv4Address) -> Bool

    private let port: NWEndpoint.Port
    private let advertised: Bool
    private let admits: Admission
    private let stall: Duration
    /// The receiver went away by itself, or the listener did.
    private let onTrouble: @Sendable () -> Void
    private let net = DispatchQueue(label: "bridge.net", qos: .userInitiated)
    private let control = DispatchQueue(label: "bridge.control", qos: .userInitiated)
    private let telemetry = Mutex(Telemetry())

    private var listener: NWListener?
    private var receiver: (any Receiver)?
    private var session: Session?
    /// Whoever calls while the last client is still being seen off. Programs
    /// that stop and start again would otherwise find the line busy.
    private var next: NWConnection?
    private var whenIdle: [() -> Void] = []

    init(port: NWEndpoint.Port, advertised: Bool, stall: Duration = .seconds(5),
         admits: @escaping Admission = HomeNetwork.contains, onTrouble: @escaping @Sendable () -> Void) {
        self.port = port
        self.advertised = advertised
        self.stall = stall
        self.admits = admits
        self.onTrouble = onTrouble
    }

    var snapshot: Telemetry { telemetry.withLock { $0 } }

    // MARK: listening

    func start() async throws(ServerError) {
        if advertised, (try? await listen(advertised: true)) != nil { return }
        // The announcement is a courtesy: if the system denies it, or the port
        // is what is wrong, the plain attempt tells which.
        try await listen(advertised: false)
    }

    private func listen(advertised: Bool) async throws(ServerError) {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        options.keepaliveIdle = 10
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.allowLocalEndpointReuse = true
        // IPv6 has no private range a home really uses: devices there talk with
        // public addresses. Leaving it closed sends them to IPv4 at once.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4

        let listener: NWListener
        do { listener = try NWListener(using: parameters, on: port) } catch { throw .failed }
        if advertised { listener.service = NWListener.Service(type: "_rtl-tcp._tcp") }
        listener.newConnectionHandler = { [weak self] in self?.welcome($0) }

        let outcome: ServerError? = await withCheckedContinuation { continuation in
            // Touched on `net` only.
            nonisolated(unsafe) var waiting: CheckedContinuation<ServerError?, Never>? = continuation
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    self?.listener = listener
                    self?.telemetry.withLock { $0.isListening = true }
                    waiting?.resume(returning: nil)
                case .waiting(let error), .failed(let error):
                    listener.cancel()
                    if waiting == nil { self?.listenerDied() }
                    waiting?.resume(returning: error == .posix(.EADDRINUSE) ? .portInUse : .failed)
                default:
                    return
                }
                waiting = nil
            }
            listener.start(queue: net)
        }
        if let outcome { throw outcome }
    }

    private func listenerDied() {
        listener = nil
        telemetry.withLock { $0.isListening = false }
        onTrouble()
    }

    /// Frees the port and the receiver.
    func stop() async {
        await withCheckedContinuation { continuation in
            net.async {
                guard let listener = self.listener else { return continuation.resume() }
                self.listener = nil
                listener.stateUpdateHandler = { if case .cancelled = $0 { continuation.resume() } }
                listener.cancel()
            }
        }
        await detach()
    }

    // MARK: receiver

    func attach(_ receiver: any Receiver) async {
        await withCheckedContinuation { continuation in
            net.async {
                self.receiver = receiver
                continuation.resume()
            }
        }
        setBiasTee(false)
    }

    /// Ends the session and closes the receiver, antenna power off.
    func detach() async {
        await withCheckedContinuation { continuation in
            net.async {
                guard let receiver = self.receiver else { return continuation.resume() }
                self.receiver = nil
                self.next?.cancel()
                self.next = nil
                self.whenIdle.append {
                    self.control.async {
                        receiver.setBiasTee(false)
                        receiver.close()
                        continuation.resume()
                    }
                }
                if self.session == nil { self.lineIsFree() } else { self.endSession() }
            }
        }
    }

    func setBiasTee(_ on: Bool) {
        net.async {
            guard let receiver = self.receiver else { return }
            self.control.async { receiver.setBiasTee(on) }
        }
    }

    func receiverIsPresent() async -> Bool {
        await withCheckedContinuation { continuation in
            net.async {
                guard let receiver = self.receiver else { return continuation.resume(returning: false) }
                self.control.async { continuation.resume(returning: receiver.isPresent) }
            }
        }
    }

    // MARK: clients

    private func welcome(_ connection: NWConnection) {
        guard case .hostPort(.ipv4(let address), _) = connection.endpoint, admits(address) else {
            if case .hostPort(let host, _) = connection.endpoint {
                telemetry.withLock { $0.refusedStranger = Self.plain(host) }
            }
            return connection.cancel()
        }
        guard let receiver else { return connection.cancel() }
        if let session {
            guard session.isOver, next == nil else { return connection.cancel() }
            next = connection
            return
        }
        begin(connection, from: Self.plain(.ipv4(address)), receiver)
    }

    /// Without the interface Network.framework appends ("127.0.0.1%lo0").
    private static func plain(_ host: NWEndpoint.Host) -> String {
        String("\(host)".prefix { $0 != "%" })
    }

    private func begin(_ connection: NWConnection, from address: String, _ receiver: any Receiver) {
        let session = Session(connection: connection, receiver: receiver)
        self.session = session
        telemetry.withLock {
            $0.client = address
            $0.sentSamples = 0
            $0.lostSamples = 0
        }
        connection.stateUpdateHandler = { [weak self, weak session] state in
            guard let self, let session, self.session === session else { return }
            switch state {
            case .failed, .waiting, .cancelled: endSession()
            default: break
            }
        }
        connection.start(queue: net)
        connection.send(content: Wire.greeting(tuner: receiver.tuner, gainSteps: receiver.gains.count),
                        completion: .contentProcessed { _ in })
        control.async {
            // The last client's settings are not this one's: a stick left on
            // direct sampling would be deaf for a program that never mentions it.
            for command in Session.fresh { self.apply(command, for: session) }
            self.startReading(session)
        }
        listen(to: session)
        watch(session)
    }

    private func startReading(_ session: Session) {
        let thread = Thread { [weak self] in
            if !session.isOver {
                session.receiver.read { samples in
                    guard !session.isOver else { return false }
                    session.offer(samples)
                    return true
                }
            }
            self?.net.async { [weak self] in self?.readingEnded(session) }
        }
        thread.name = "bridge.samples"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func listen(to session: Session) {
        session.connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, finished, error in
            guard let self, self.session === session, !session.isOver else { return }
            guard let data, !finished, error == nil else { return endSession() }
            let receiver = session.receiver
            let commands = Wire.latest(session.orders.read(data))
                .compactMap { Wire.command($0, gains: receiver.gains, coverage: receiver.coverage) }
            control.async {
                for command in commands { self.apply(command, for: session) }
                // Reading on only now is what keeps a flood of orders in the
                // sender's own buffers instead of ours.
                self.net.async { self.listen(to: session) }
            }
        }
    }

    private func apply(_ command: Command, for session: Session) {
        guard !session.isOver, session.receiver.apply(command) else { return }
        switch command {
        case .frequency(let hz): telemetry.withLock { $0.frequency = hz }
        case .sampleRate(let rate):
            session.allowBacklog(samplesPerSecond: rate)
            telemetry.withLock { $0.sampleRate = rate }
        default: break
        }
    }

    /// Once a second: the counters, and whether the client still reads.
    private func watch(_ session: Session) {
        net.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.session === session, !session.isOver else { return }
            let count = session.count
            telemetry.withLock {
                $0.sentSamples = count.sent / 2
                $0.lostSamples = count.lost / 2
            }
            if count.pending > 0, count.lastTaken.duration(to: .now) > stall { endSession() } else { watch(session) }
        }
    }

    private func endSession() {
        guard let session, !session.isOver else { return }
        session.finish()
        // Not `cancel`: that would wait for a client that may never read again.
        session.connection.forceCancel()
        session.receiver.interruptReading()
    }

    private func readingEnded(_ session: Session) {
        let lost = !session.isOver
        endSession()
        self.session = nil
        telemetry.withLock { $0.client = nil }
        lineIsFree()
        if lost { onTrouble() }
    }

    /// First whoever wanted the receiver back, then the next client.
    private func lineIsFree() {
        whenIdle.forEach { $0() }
        whenIdle = []
        if let next {
            self.next = nil
            welcome(next)
        }
    }
}

/// One client, from the greeting to the goodbye.
private final class Session: @unchecked Sendable {
    static let fresh: [Command] = [.sampleRate(2_048_000), .frequency(100_000_000), .directSampling(0),
                                   .manualGain(false), .digitalGainControl(false), .correction(0)]

    struct Count {
        var over = false
        var backlog = 4_096_000
        var pending = 0
        var sent = 0
        var lost = 0
        var lastTaken = ContinuousClock.now
    }

    let connection: NWConnection
    let receiver: any Receiver
    /// Touched on `net` only.
    var orders = Wire.OrderReader()
    private let ledger = Mutex(Count())

    init(connection: NWConnection, receiver: any Receiver) {
        self.connection = connection
        self.receiver = receiver
    }

    var count: Count { ledger.withLock { $0 } }
    var isOver: Bool { ledger.withLock { $0.over } }
    func finish() { ledger.withLock { $0.over = true } }

    /// One second of samples may wait for the network. Beyond that they are
    /// late anyway, and memory would grow with every client that reads slowly.
    func allowBacklog(samplesPerSecond rate: UInt32) { ledger.withLock { $0.backlog = Int(rate) * 2 } }

    /// Whole chunks go or stay, so I and Q never swap places.
    func offer(_ samples: UnsafeRawBufferPointer) {
        let bytes = samples.count
        let fits = ledger.withLock { count in
            guard count.pending + bytes <= count.backlog else {
                count.lost += bytes
                return false
            }
            if count.pending == 0 { count.lastTaken = .now }
            count.pending += bytes
            return true
        }
        guard fits else { return }
        connection.send(content: Data(samples), completion: .contentProcessed { [weak self] error in
            guard error == nil else { return }
            self?.ledger.withLock {
                $0.pending -= bytes
                $0.sent += bytes
                $0.lastTaken = .now
            }
        })
    }
}
