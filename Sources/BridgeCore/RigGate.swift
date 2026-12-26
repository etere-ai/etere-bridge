// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network
import Synchronization

/// Who is talking to the radio, for the window.
public struct RigTraffic: Equatable, Sendable {
    /// Addresses, one for each program connected.
    public var clients: [String] = []
    /// The last address turned away for not being on the local network.
    public var refusedStranger: String?
    /// The last order from the network that was not passed on, and how many so far.
    public var refusedOrder: String?
    public var refusedOrders = 0
}

/// The door in front of rigctld, which has no password and listens to this Mac
/// only. Programs on this Mac go straight through, as they would to rigctld
/// itself. Those on the home network come in only if the door has been opened to
/// them, and their orders go through `RigOrders` first.
final class RigGate: @unchecked Sendable {
    typealias Admission = @Sendable (IPv4Address) -> Bool

    private static let mostClients = 8

    private let port: NWEndpoint.Port
    private let engine: NWEndpoint
    private let openToHome: Bool
    private let isThisMac: Admission
    private let admits: Admission
    private let onDeath: @Sendable () -> Void
    private let net = DispatchQueue(label: "bridge.rig", qos: .userInitiated)
    private let traffic = Mutex(RigTraffic())
    private let licensed = Atomic(false)
    private var listener: NWListener?
    private var visits: [Visit] = []
    private var whenEmpty: (() -> Void)?

    /// One program, and its own line to rigctld. Touched on `net` only, like the rest.
    private final class Visit: @unchecked Sendable {
        let client: NWConnection
        let engine: NWConnection
        let address: String
        let isLocal: Bool
        var orders = RigOrders()
        var isFirst = true
        var hasKeyed = false
        var isOver = false

        init(client: NWConnection, engine: NWConnection, address: String, isLocal: Bool) {
            self.client = client
            self.engine = engine
            self.address = address
            self.isLocal = isLocal
        }
    }

    init(port: UInt16, engine: UInt16, openToHome: Bool, isThisMac: @escaping Admission = RigGate.isThisMac,
         admits: @escaping Admission = HomeNetwork.contains, onDeath: @escaping @Sendable () -> Void) {
        self.port = NWEndpoint.Port(rawValue: port)!
        self.engine = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: engine)!)
        self.openToHome = openToHome
        self.isThisMac = isThisMac
        self.admits = admits
        self.onDeath = onDeath
    }

    /// By either address: once open, the window shows the one on the home network.
    static func isThisMac(_ address: IPv4Address) -> Bool {
        address.isLoopback || NWEndpoint.Host.ipv4(address).plain == HomeNetwork.ownAddress()
    }

    var snapshot: RigTraffic { traffic.withLock { $0 } }

    func start() async throws(ServerError) {
        // Two rigctld share a port without a word, and the system would let us
        // sit in front of one: whoever answers there now was there first.
        if await LoopbackLine.answers(on: port) { throw .portInUse }
        let listener = try await NWListener.open(port: port, onlyThisMac: !openToHome, queue: net,
                                                 welcome: { [weak self] in self?.welcome($0) }, died: { [weak self] in self?.onDeath() })
        await withCheckedContinuation { continuation in
            net.async {
                self.listener = listener
                continuation.resume()
            }
        }
    }

    /// Frees the port, sees everybody off, and lets go of the key for those who
    /// were transmitting.
    func stop() async {
        let listener = await withCheckedContinuation { continuation in
            net.async {
                continuation.resume(returning: self.listener)
                self.listener = nil
            }
        }
        await listener?.close(on: net)
        await withCheckedContinuation { continuation in
            net.async {
                self.whenEmpty = { continuation.resume() }
                self.visits.forEach { self.end($0) }
                self.checkEmpty()
            }
        }
    }

    /// Taken back, it also lets go of the key, and of whoever held it: the
    /// answer to an order they never gave would put all the next ones out of step.
    func letTransmit(_ on: Bool) {
        licensed.store(on, ordering: .sequentiallyConsistent)
        guard !on else { return }
        net.async { self.visits.filter(\.hasKeyed).forEach { self.end($0) } }
    }

    // MARK: programs

    private func welcome(_ client: NWConnection) {
        guard case .hostPort(.ipv4(let address), _) = client.endpoint, admits(address) else {
            if case .hostPort(let host, _) = client.endpoint { traffic.withLock { $0.refusedStranger = host.plain } }
            return client.cancel()
        }
        guard listener != nil, visits.count < Self.mostClients else { return client.cancel() }
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let visit = Visit(client: client, engine: NWConnection(to: engine, using: NWParameters(tls: nil, tcp: options)),
                          address: NWEndpoint.Host.ipv4(address).plain, isLocal: isThisMac(address))
        visits.append(visit)
        countVisits()
        for line in [visit.client, visit.engine] {
            line.stateUpdateHandler = { [weak self, weak visit] state in
                guard let self, let visit else { return }
                switch state {
                case .failed, .waiting: end(visit)
                default: break
                }
            }
            line.start(queue: net)
        }
        passOrders(of: visit)
        passAnswers(to: visit)
    }

    private func passOrders(of visit: Visit) {
        visit.client.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, finished, error in
            guard let self, !visit.isOver else { return }
            guard error == nil else { return end(visit) }
            var orders = data ?? Data()
            if visit.isLocal {
                // A web page can make the browser on this Mac send anything here,
                // but not without "POST" or "GET" in front.
                if visit.isFirst, orders.prefix(3).count == 3, orders.prefix(3).allSatisfy({ (65 ... 90).contains($0) }) { return end(visit) }
                visit.isFirst = false
            } else {
                guard let understood = visit.orders.read(orders, mayTransmit: licensed.load(ordering: .sequentiallyConsistent)) else { return end(visit) }
                orders = Data()
                for order in understood {
                    switch order {
                    case .pass(let line):
                        if line.contains("\\set_ptt ") { visit.hasKeyed = !line.hasSuffix(" 0\n") }
                        orders += Data(line.utf8)
                    case .refused(let name, let instead):
                        traffic.withLock {
                            $0.refusedOrder = name
                            $0.refusedOrders += 1
                        }
                        orders += Data(instead.utf8)
                    case .goodbye:
                        orders += Data("q\n".utf8)
                    }
                }
            }
            if finished { return goodbye(visit, orders) }
            // Reading on only once these are gone keeps a flood in the sender's own buffers.
            visit.engine.send(content: orders, completion: .contentProcessed { [weak self] error in
                guard let self, !visit.isOver else { return }
                if error == nil { passOrders(of: visit) } else { end(visit) }
            })
        }
    }

    /// The program has said all it had to: rigctld answers the last orders and hangs up.
    private func goodbye(_ visit: Visit, _ last: Data) {
        unkey(visit, after: last)
        visit.engine.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func passAnswers(to visit: Visit) {
        visit.engine.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, finished, error in
            guard let self else { return }
            if finished || error != nil {
                if !visit.isOver { visit.client.send(content: data, completion: .contentProcessed { _ in }) }
                end(visit)
                return forget(visit)
            }
            // Read to the end even with nobody left to tell: hanging up on
            // rigctld halfway would throw away the orders it has yet to read.
            guard !visit.isOver else { return passAnswers(to: visit) }
            visit.client.send(content: data, completion: .contentProcessed { [weak self] failure in
                guard let self else { return }
                if failure != nil { end(visit) }
                passAnswers(to: visit)
            })
        }
    }

    /// Whoever leaves with the key down, or loses the network, must not leave
    /// the radio transmitting.
    private func unkey(_ visit: Visit, after last: Data = Data()) {
        let release = visit.hasKeyed ? Data("\\set_ptt 0\n".utf8) : Data()
        visit.hasKeyed = false
        if !(last + release).isEmpty { visit.engine.send(content: last + release, completion: .contentProcessed { _ in }) }
    }

    private func end(_ visit: Visit) {
        guard !visit.isOver else { return }
        visit.isOver = true
        visit.client.cancel()
        unkey(visit)
        visit.engine.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        guard case .ready = visit.engine.state else { return forget(visit) }
        // A radio that does not answer can keep rigctld from hanging up.
        net.asyncAfter(deadline: .now() + 3) { [weak self] in self?.forget(visit) }
    }

    private func forget(_ visit: Visit) {
        visit.engine.cancel()
        visits.removeAll { $0 === visit }
        countVisits()
        checkEmpty()
    }

    private func countVisits() { traffic.withLock { $0.clients = visits.map(\.address) } }

    private func checkEmpty() {
        guard visits.isEmpty else { return }
        whenEmpty?()
        whenEmpty = nil
    }
}
