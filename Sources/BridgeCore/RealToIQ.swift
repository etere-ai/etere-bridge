// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Accelerate

/// Real samples of a low IF receiver into I and Q at half the rate. The band
/// sits upside down around a quarter of the sampling rate: a turn of a quarter
/// cycle per sample brings it to zero the right way up, and a half band filter
/// takes the mirror image away. Not thread safe.
///
/// After the turn the even samples are all I and the odd ones all Q, and the
/// filter's odd taps are all zero but the middle one: I goes through the other
/// thirty, Q is only delayed. The converter's own DC lands on the very edge of
/// the output, outside `usable`, so nothing here has to track it.
final class RealToIQ {
    /// How much of the output is flat and free of images.
    static let usable = 0.8

    private let taps: [Float]
    /// Q waits this long for I to come out of the filter.
    private let delay: Int
    /// One quarter turn a sample, scale included.
    private let turn: [Float]
    private var real: [Float]
    /// History first, then the new samples.
    private var evens: [Float]
    private var odds: [Float]
    private var filtered: [Float]

    /// `capacity` is the most output samples of one call.
    init(scale: Float, capacity: Int) {
        let whole = Self.lowPass(pass: Self.usable / 4, stop: 0.5 - Self.usable / 4)
        precondition(whole.count % 4 == 3, "the middle tap must be an odd one")
        let side = stride(from: 0, to: whole.count, by: 2).map { whole[$0] }
        // Twice the filter, because half of a real signal is in its mirror image.
        let sum = side.reduce(0, +)
        taps = side.map { $0 / sum }
        delay = side.count / 2
        let round = (capacity + 1) & ~1
        turn = (0 ..< round * 2).map { $0 & 2 == 0 ? scale : -scale }
        real = [Float](repeating: 0, count: round * 2)
        evens = [Float](repeating: 0, count: taps.count - 1 + round)
        odds = [Float](repeating: 0, count: delay + round)
        filtered = [Float](repeating: 0, count: round)
    }

    /// Offset binary samples in, twelve bits each; interleaved pairs out,
    /// `output` replaced. Whole turns of four only: what is left over is dropped.
    func process(_ raw: UnsafeBufferPointer<UInt16>, into output: inout [Float]) {
        let n = min(raw.count, real.count) & ~3
        output.removeAll(keepingCapacity: true)
        guard n > 0 else { return }
        let made = n / 2, past = taps.count - 1, pairs = vDSP_Length(made)
        output.append(contentsOf: repeatElement(0, count: n))
        // 2048 is silence.
        var middle: Float = -2048
        vDSP_vfltu16(raw.baseAddress!, 1, &real, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { real in
            let x = real.baseAddress!
            vDSP_vsadd(x, 1, &middle, x, 1, vDSP_Length(n))
            vDSP_vmul(x, 1, turn, 1, x, 1, vDSP_Length(n))
            evens.withUnsafeMutableBufferPointer { evens in
                odds.withUnsafeMutableBufferPointer { odds in
                    let i = evens.baseAddress!, q = odds.baseAddress!
                    var apart = DSPSplitComplex(realp: i + past, imagp: q + delay)
                    x.withMemoryRebound(to: DSPComplex.self, capacity: made) { vDSP_ctoz($0, 2, &apart, 1, pairs) }
                    vDSP_conv(i, 1, taps, 1, &filtered, 1, pairs, vDSP_Length(taps.count))
                    filtered.withUnsafeMutableBufferPointer { filtered in
                        var made = DSPSplitComplex(realp: filtered.baseAddress!, imagp: q)
                        output.withUnsafeMutableBytes { vDSP_ztoc(&made, 1, $0.baseAddress!.assumingMemoryBound(to: DSPComplex.self), 2, pairs) }
                    }
                    memmove(i, i + made, past * MemoryLayout<Float>.stride)
                    memmove(q, q + made, delay * MemoryLayout<Float>.stride)
                }
            }
        }
    }

    /// Kaiser windowed sinc, unity gain at DC. Edges in cycles per sample.
    private static func lowPass(pass: Double, stop: Double) -> [Float] {
        let stopbandDB = 90.0
        let beta = 0.1102 * (stopbandDB - 8.7)
        let count = Int(((stopbandDB - 7.95) / (2.285 * 2 * .pi * (stop - pass))).rounded(.up)) + 1
        let cutoff = (pass + stop) / 2
        let middle = Double(count - 1) / 2
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1 ... 30 {
                term *= (x / Double(2 * k)) * (x / Double(2 * k))
                sum += term
            }
            return sum
        }
        let h = (0 ..< count).map { i -> Double in
            let k = Double(i) - middle
            let sinc = k == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * k) / (.pi * k)
            let r = k / middle
            return sinc * bessel(beta * max(0, 1 - r * r).squareRoot()) / bessel(beta)
        }
        let sum = h.reduce(0, +)
        return h.map { Float($0 / sum) }
    }
}
