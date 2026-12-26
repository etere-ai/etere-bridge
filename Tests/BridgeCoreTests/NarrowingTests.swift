// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import SimulatedReceiver
import Testing
@testable import BridgeCore

@Suite struct NarrowingTests {
    private func tone(_ hz: Double, rate: Double, seconds: Double, level: Float = 0.5) -> [Float] {
        (0 ..< Int(rate * seconds)).flatMap { i -> [Float] in
            let angle = 2 * Double.pi * hz * Double(i) / rate
            return [level * Float(cos(angle)), level * Float(sin(angle))]
        }
    }

    /// Amplitude of one frequency over the whole stretch, Hann window.
    private func level(of hz: Double, in samples: [Float], rate: Double) -> Double {
        let n = samples.count / 2
        var re = 0.0, im = 0.0, sum = 0.0
        for i in 0 ..< n {
            let w = 0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n))
            let angle = -2 * Double.pi * hz * Double(i) / rate
            let a = Double(samples[2 * i]), b = Double(samples[2 * i + 1])
            re += w * (a * cos(angle) - b * sin(angle))
            im += w * (a * sin(angle) + b * cos(angle))
            sum += w
        }
        return (re * re + im * im).squareRoot() / sum
    }

    private func resample(_ input: [Float], from: Int, to: Int, chunk: Int = 8_192) -> [Float] {
        var resampler = Resampler(from: from, to: to)
        var all: [Float] = [], piece: [Float] = []
        input.withUnsafeBufferPointer { input in
            for start in stride(from: 0, to: input.count, by: chunk) {
                resampler.process(UnsafeBufferPointer(rebasing: input[start ..< min(start + chunk, input.count)]), into: &piece)
                all += piece
            }
        }
        return all
    }

    @Test(arguments: [250_000, 1_024_000, 2_048_000, 2_400_000, 1_234_567])
    func tonesStayWhereTheyWere(_ rate: Int) {
        let out = resample(tone(70_000, rate: 768_000, seconds: 0.03), from: 768_000, to: rate)
        #expect(abs(out.count / 2 - Int(0.03 * Double(rate))) < rate / 1_000)
        let body = Array(out.dropFirst(2_000))
        #expect(abs(level(of: 70_000, in: body, rate: Double(rate)) - 0.5) < 0.005)
        // No mirror image on the other side.
        #expect(level(of: -70_000, in: body, rate: Double(rate)) < 0.5 / 3_000)
    }

    @Test func nothingFoldsBack() {
        // 200 kHz has no place in a 250 kHz stream: it would come back at -50.
        let out = resample(tone(200_000, rate: 768_000, seconds: 0.05), from: 768_000, to: 250_000)
        #expect(level(of: -50_000, in: Array(out.dropFirst(2_000)), rate: 250_000) < 0.5 / 3_000)
        // Going up, the copy of the band that appears around 768 kHz has to go.
        let up = resample(tone(300_000, rate: 768_000, seconds: 0.03), from: 768_000, to: 2_048_000)
        let body = Array(up.dropFirst(2_000))
        #expect(level(of: 300_000 - 768_000, in: body, rate: 2_048_000) < 0.5 / 3_000)
        #expect(level(of: 300_000, in: body, rate: 2_048_000) > 0.45)
    }

    @Test func piecesMakeTheSameStream() {
        let input = tone(12_345, rate: 768_000, seconds: 0.02)
        #expect(resample(input, from: 768_000, to: 1_024_000, chunk: 34) == resample(input, from: 768_000, to: 1_024_000))
    }

    private func swing(_ bytes: [UInt8]) -> Int { Int(bytes.max()!) - Int(bytes.min()!) }

    @Test func gainRaisesWeakSignalsAndStaysPut() {
        var gain = DigitalGain(), bytes: [UInt8] = []
        let weak = tone(1_000, rate: 100_000, seconds: 0.1, level: 0.000_5)
        for _ in 0 ..< 30 { gain.process(weak, sampleRate: 100_000, into: &bytes) }
        #expect((120 ... 135).contains(swing(bytes)))
        let settled = gain.gain
        // Fading by a third, and stronger by half: not worth a step.
        for level: Float in [0.000_35, 0.000_75, 0.000_5] {
            for _ in 0 ..< 30 { gain.process(tone(1_000, rate: 100_000, seconds: 0.1, level: level), sampleRate: 100_000, into: &bytes) }
            #expect(gain.gain == settled)
        }
    }

    @Test func suddenStrongSignalIsNotCut() {
        var gain = DigitalGain(), bytes: [UInt8] = []
        for _ in 0 ..< 30 { gain.process(tone(1_000, rate: 100_000, seconds: 0.1, level: 0.001), sampleRate: 100_000, into: &bytes) }
        gain.process(tone(1_000, rate: 100_000, seconds: 0.1, level: 0.9), sampleRate: 100_000, into: &bytes)
        #expect(bytes.max()! < 255 && bytes.min()! > 0)
    }

    @Test func silenceIsTheMiddle() {
        var gain = DigitalGain(), bytes: [UInt8] = []
        for _ in 0 ..< 40 { gain.process([Float](repeating: 0, count: 20_000), sampleRate: 100_000, into: &bytes) }
        #expect(bytes.allSatisfy { $0 == 127 || $0 == 128 })
        #expect(gain.gain.isFinite)
    }

    @Test func attenuatorFollowsTheGainAskedFor() {
        #expect(HFPlusGain.attenuatorStep(for: 496) == 0)
        #expect(HFPlusGain.attenuatorStep(for: 0) == 8)
        #expect(HFPlusGain.attenuatorStep(for: 254) == 4)
    }
}
