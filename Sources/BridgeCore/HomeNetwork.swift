// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network

public enum HomeNetwork {
    /// Addresses the internet does not route: the Mac itself, the three private
    /// ranges and the ones devices give themselves when there is no router.
    /// Carrier-grade NAT (100.64/10) stays out, the neighbours there are strangers.
    static func contains(_ address: IPv4Address) -> Bool {
        let b = [UInt8](address.rawValue)
        switch b[0] {
        case 10, 127: return true
        case 172: return (16 ... 31).contains(b[1])
        case 192: return b[1] == 168
        case 169: return b[1] == 254
        default: return false
        }
    }

    /// The address to type in the other program. Real network ports come before
    /// the bridges virtual machines make, and en0, the Mac's own, before the rest.
    public static func ownAddress() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var found: [(interface: String, address: String)] = []
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, let socket = entry.ifa_addr, socket.pointee.sa_family == AF_INET,
                  entry.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            let raw = socket.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Data($0) } }
            guard let address = IPv4Address(raw), contains(address) else { continue }
            found.append((String(cString: entry.ifa_name), "\(address)"))
        }
        let ports = found.filter { $0.interface.hasPrefix("en") }
        return (ports.isEmpty ? found : ports)
            .min { $0.interface.compare($1.interface, options: .numeric) == .orderedAscending }?.address
    }
}
