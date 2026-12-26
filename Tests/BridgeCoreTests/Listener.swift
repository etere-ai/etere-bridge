// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

/// The other side of the protocol, on plain sockets and written on its own:
/// had it shared code with the server, they could be wrong together.
final class Listener: @unchecked Sendable {
    struct Closed: Error {}

    private let socket: Int32

    init(port: UInt16) throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var quiet: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
        var patience = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var address = Self.loopback(port)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard status == 0 else {
            close(socket)
            throw Closed()
        }
    }

    deinit { close(socket) }

    static func loopback(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    /// Exactly this many bytes, or it throws: hung up, or nothing for five seconds.
    func read(_ count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = bytes.withUnsafeMutableBytes { recv(socket, $0.baseAddress! + got, count - got, 0) }
            guard n > 0 else { throw Closed() }
            got += n
        }
        return bytes
    }

    func greeting() throws -> (magic: String, tuner: Int, gains: Int) {
        let b = try read(12)
        func word(_ at: Int) -> Int { b[at ..< at + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (String(decoding: b[..<4], as: UTF8.self), word(4), word(8))
    }

    @discardableResult
    func write(_ bytes: [UInt8]) -> Bool { send(socket, bytes, bytes.count, 0) == bytes.count }

    static func order(_ code: UInt8, _ value: UInt32) -> [UInt8] {
        [code, UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    /// Strongest frequency of a stretch of samples, in Hz from the centre.
    func strongest(rate: Double) throws -> Double {
        let n = 2_048
        let bytes = try read(n * 2)
        var best = (power: 0.0, bin: 0)
        for bin in -n / 2 ..< n / 2 {
            var re = 0.0, im = 0.0
            let step = -2 * Double.pi * Double(bin) / Double(n)
            for i in 0 ..< n {
                let a = Double(bytes[2 * i]) - 127.5, b = Double(bytes[2 * i + 1]) - 127.5
                let c = cos(step * Double(i)), s = sin(step * Double(i))
                re += a * c - b * s
                im += a * s + b * c
            }
            if re * re + im * im > best.power { best = (re * re + im * im, bin) }
        }
        return Double(best.bin) * rate / Double(n)
    }
}
