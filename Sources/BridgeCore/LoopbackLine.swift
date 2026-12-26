// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network

/// The app's own line to rigctld, to see whether the radio answers.
final class LoopbackLine: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "bridge.rig.line")
    /// Touched on `queue` only.
    private var heard = Data()

    init(port: NWEndpoint.Port) {
        connection = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    }

    deinit { connection.cancel() }

    static func answers(on port: NWEndpoint.Port) async -> Bool { await LoopbackLine(port: port).open() }

    func open() async -> Bool {
        await withCheckedContinuation { continuation in
            nonisolated(unsafe) var waiting: CheckedContinuation<Bool, Never>? = continuation
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: waiting?.resume(returning: true)
                case .waiting, .failed, .cancelled: waiting?.resume(returning: false)
                default: return
                }
                waiting = nil
            }
            connection.start(queue: queue)
        }
    }

    /// The lines of the longer answer, which always ends in "RPRT" and a
    /// number. Nil if the line went dead.
    func ask(_ order: String) async -> [String]? {
        await withCheckedContinuation { continuation in
            queue.async {
                self.connection.send(content: Data("+\\\(order)\n".utf8), completion: .contentProcessed { _ in })
                self.listen { continuation.resume(returning: $0) }
            }
        }
    }

    private func listen(_ done: @escaping @Sendable ([String]?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [self] data, _, finished, error in
            heard += data ?? Data()
            let lines = String(decoding: heard, as: UTF8.self).components(separatedBy: "\n")
            if let end = lines.dropLast().firstIndex(where: { $0.hasPrefix("RPRT ") }) {
                heard = Data(lines[(end + 1)...].joined(separator: "\n").utf8)
                done(Array(lines[...end]))
            } else if finished || error != nil {
                done(nil)
            } else {
                listen(done)
            }
        }
    }

    func close() { connection.cancel() }

    /// A port nobody is using now.
    static func freePort() -> UInt16? {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(probe) }
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(probe, $0, size) == 0 && getsockname(probe, $0, &size) == 0 }
        }
        return status ? UInt16(bigEndian: address.sin_port) : nil
    }
}
