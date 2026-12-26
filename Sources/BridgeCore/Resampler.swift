// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Accelerate

/// Turns I/Q at one sample rate into I/Q at any other: a low-pass filter read
/// at 256 positions between one input sample and the next, and in a straight
/// line between two positions.
struct Resampler {
    private static let positions = 256
    private static let taps = 64
    /// About 80 dB of rejection, thirty more than eight bits can show.
    private static let kaiserBeta: Float = 8

    let inputRate: Int
    let outputRate: Int
    private let length: Int
    private let bank: [Float]
    private var re: [Float]
    private var im: [Float]
    /// Where the next output falls after the first sample held, in input
    /// samples and `outputRate`ths of one. Whole numbers, so it never drifts.
    private var at = 0
    private var fraction = 0

    init(from inputRate: Int, to outputRate: Int) {
        self.inputRate = inputRate
        self.outputRate = outputRate
        let shrink = max(1, Double(inputRate) / Double(outputRate))
        length = Int((Double(Self.taps) * shrink).rounded(.up))
        // The stop band starts exactly where frequencies would fold back.
        let transition = 5.0 / Double(length)
        let cutoff = Float(0.5 / shrink - transition / 2)
        let middle = Float(length) / 2
        var bank = [Float](repeating: 0, count: (Self.positions + 1) * length)
        for position in 0 ... Self.positions {
            let row = position * length
            var sum: Float = 0
            for tap in 0 ..< length {
                let t = Float(tap) + 1 - middle - Float(position) / Float(Self.positions)
                let x = 2 * Float.pi * cutoff * t
                let window = Self.bessel(Self.kaiserBeta * max(0, 1 - (t / middle) * (t / middle)).squareRoot())
                bank[row + tap] = (abs(x) < 1e-6 ? 1 : sin(x) / x) * window
                sum += bank[row + tap]
            }
            for tap in 0 ..< length { bank[row + tap] /= sum }
        }
        self.bank = bank
        re = [Float](repeating: 0, count: length - 1)
        im = re
    }

    /// Modified Bessel function of order zero, by its series.
    private static func bessel(_ x: Float) -> Float {
        var term: Float = 1, sum: Float = 1
        for k in 1 ... 30 {
            term *= (x / 2 / Float(k)) * (x / 2 / Float(k))
            sum += term
        }
        return sum
    }

    /// Interleaved in, interleaved out, `output` replaced.
    mutating func process(_ input: UnsafeBufferPointer<Float>, into output: inout [Float]) {
        let pairs = input.count / 2
        let held = re.count
        re.append(contentsOf: repeatElement(0, count: pairs))
        im.append(contentsOf: repeatElement(0, count: pairs))
        guard pairs > 0, let samples = input.baseAddress else { return }
        re.withUnsafeMutableBufferPointer { re in
            im.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress! + held, imagp: im.baseAddress! + held)
                samples.withMemoryRebound(to: DSPComplex.self, capacity: pairs) {
                    vDSP_ctoz($0, 2, &split, 1, vDSP_Length(pairs))
                }
            }
        }

        output.removeAll(keepingCapacity: true)
        output.reserveCapacity((pairs * outputRate / inputRate + 2) * 2)
        let n = vDSP_Length(length)
        bank.withUnsafeBufferPointer { bank in
            re.withUnsafeBufferPointer { re in
                im.withUnsafeBufferPointer { im in
                    while at + length <= re.count {
                        let place = Float(fraction) / Float(outputRate) * Float(Self.positions)
                        let position = min(Int(place), Self.positions - 1)
                        let between = place - Float(position)
                        let near = bank.baseAddress! + position * length, far = near + length
                        var a: Float = 0, b: Float = 0
                        vDSP_dotpr(re.baseAddress! + at, 1, near, 1, &a, n)
                        vDSP_dotpr(re.baseAddress! + at, 1, far, 1, &b, n)
                        output.append(a + (b - a) * between)
                        vDSP_dotpr(im.baseAddress! + at, 1, near, 1, &a, n)
                        vDSP_dotpr(im.baseAddress! + at, 1, far, 1, &b, n)
                        output.append(a + (b - a) * between)
                        fraction += inputRate
                        at += fraction / outputRate
                        fraction %= outputRate
                    }
                }
            }
        }
        let done = min(at, re.count)
        re.removeFirst(done)
        im.removeFirst(done)
        at -= done
    }
}
