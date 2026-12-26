// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

/// The rtl_tcp protocol: twelve bytes of greeting, then I/Q without end; the
/// other way, commands of five bytes, a code and a big-endian number.
enum Wire {
    static func greeting(tuner: Tuner, gainSteps: Int) -> Data {
        var bytes = Data("RTL0".utf8)
        for word in [tuner.rawValue, UInt32(gainSteps)] {
            withUnsafeBytes(of: word.bigEndian) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }

    struct Order: Equatable {
        var code: UInt8
        var value: UInt32
    }

    /// Puts orders back together: TCP cuts them wherever it likes.
    struct OrderReader {
        private var rest = Data()

        mutating func read(_ data: Data) -> [Order] {
            rest.append(data)
            var orders: [Order] = []
            var bytes = rest[...]
            while bytes.count >= 5 {
                orders.append(Order(code: bytes.first!, value: bytes.dropFirst().prefix(4).reduce(0) { $0 << 8 | UInt32($1) }))
                bytes = bytes.dropFirst(5)
            }
            rest = Data(bytes)
            return orders
        }
    }

    /// Keeps the last order of each kind. A dial being dragged sends hundreds,
    /// and each costs the stick several milliseconds.
    static func latest(_ orders: [Order]) -> [Order] {
        var seen = Set<UInt8>()
        return orders.reversed().filter { seen.insert($0.code).inserted }.reversed()
    }

    /// Nil for what the driver must never see: numbers out of range, unknown
    /// codes, and the orders below that are left out on purpose.
    ///
    /// - 0x07 test mode, 0x0B and 0x0C crystal frequencies: bench tools, which
    ///   would leave the stick off frequency for whoever comes next.
    /// - 0x0E bias tee: it puts 4.5 V on the antenna socket. There is no
    ///   password on this protocol, so only the person at the Mac decides that.
    /// - 0x0A offset tuning: on R820T and R828D this driver takes it as another
    ///   way to switch the bias tee.
    static func command(_ order: Order, gains: [Int32], coverage: [ClosedRange<UInt32>]) -> Command? {
        let signed = Int32(bitPattern: order.value)
        switch order.code {
        case 0x01:
            return coverage.contains { $0.contains(order.value) } ? .frequency(order.value) : nil
        case 0x02:
            // The two stretches the RTL2832 can resample to.
            let possible = (225_001 ... 300_000).contains(order.value) || (900_001 ... 3_200_000).contains(order.value)
            return possible ? .sampleRate(order.value) : nil
        case 0x03:
            return .manualGain(order.value != 0)
        case 0x04:
            guard (-500 ... 1_000).contains(signed) else { return nil }
            return gains.min { abs($0 - signed) < abs($1 - signed) }.map(Command.gain)
        case 0x05:
            return (-1_000 ... 1_000).contains(signed) ? .correction(signed) : nil
        case 0x06:
            let stage = Int32(order.value >> 16), tenths = Int32(Int16(truncatingIfNeeded: order.value))
            return (1 ... 6).contains(stage) && (-100 ... 500).contains(tenths) ? .intermediateGain(stage: stage, tenths: tenths) : nil
        case 0x08:
            return .digitalGainControl(order.value != 0)
        case 0x09:
            return order.value <= 2 ? .directSampling(signed) : nil
        case 0x0D:
            return order.value < gains.count ? .gain(gains[Int(order.value)]) : nil
        default:
            return nil
        }
    }
}
