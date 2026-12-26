// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network

public enum ServerError: Error, Equatable, Sendable {
    case portInUse, failed
}

extension NWListener {
    /// A TCP listener that already has the port, IPv4 only. `died` is called on
    /// `queue` if it stops by itself later on.
    static func open(port: NWEndpoint.Port, onlyThisMac: Bool = false, service: String? = nil, queue: DispatchQueue,
                     welcome: @escaping @Sendable (NWConnection) -> Void,
                     died: @escaping @Sendable () -> Void) async throws(ServerError) -> NWListener {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.enableKeepalive = true
        options.keepaliveIdle = 10
        options.keepaliveInterval = 3
        options.keepaliveCount = 4
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.allowLocalEndpointReuse = true
        // IPv6 has no private range a home really uses: devices there talk with
        // public addresses. Leaving it closed sends them to IPv4 at once.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(onlyThisMac ? .loopback : .any), port: port)

        let listener: NWListener
        do { listener = try NWListener(using: parameters) } catch { throw .failed }
        if let service { listener.service = NWListener.Service(type: service) }
        listener.newConnectionHandler = welcome

        let outcome: ServerError? = await withCheckedContinuation { continuation in
            // Touched on `queue` only.
            nonisolated(unsafe) var waiting: CheckedContinuation<ServerError?, Never>? = continuation
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    waiting?.resume(returning: nil)
                case .waiting(let error), .failed(let error):
                    listener.cancel()
                    if waiting == nil { died() }
                    waiting?.resume(returning: error == .posix(.EADDRINUSE) ? .portInUse : .failed)
                default:
                    return
                }
                waiting = nil
            }
            listener.start(queue: queue)
        }
        if let outcome { throw outcome }
        return listener
    }

    /// Returns once the port is free again.
    func close(on queue: DispatchQueue) async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.stateUpdateHandler = { if case .cancelled = $0 { continuation.resume() } }
                self.cancel()
            }
        }
    }
}

extension NWEndpoint.Host {
    /// Without the interface Network.framework appends ("127.0.0.1%lo0").
    var plain: String { String("\(self)".prefix { $0 != "%" }) }
}
