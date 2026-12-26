// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Accelerate

/// Brings wide samples down to the eight bits rtl_tcp carries.
///
/// Eight bits hold about 50 dB between the strongest and the weakest signal in
/// the stretch being sent, against the 80 and more of the receivers this is
/// for. The gain keeps that window as high as the strongest signal allows. It
/// stays put for as long as it can and moves in big, rare steps: a gain that
/// followed every peak would print the fading of one station on all the others.
struct DigitalGain {
    /// Peaks are put at half of full scale and may double before anything moves.
    private static let target: Float = 64
    private static let ceiling: Float = 120
    private static let floor: Float = 24
    /// With no antenna there is nothing worth raising: 100 dB.
    private static let most: Float = 128 * 100_000
    private static let patienceSeconds = 2.0

    private(set) var gain: Float = 128
    private var quietSeconds = 0.0
    private var scaled: [Float] = []

    mutating func process(_ samples: [Float], sampleRate: Int, into bytes: inout [UInt8]) {
        bytes.removeAll(keepingCapacity: true)
        guard !samples.isEmpty else { return }
        let peak = vDSP.maximumMagnitude(samples)
        let before = gain
        if peak * gain > Self.ceiling {
            gain = Self.target / peak
            quietSeconds = 0
        } else if peak * gain < Self.floor {
            quietSeconds += Double(samples.count / 2) / Double(sampleRate)
            if quietSeconds >= Self.patienceSeconds {
                gain = min(Self.most, Self.target / max(peak, .leastNormalMagnitude))
                quietSeconds = 0
            }
        } else {
            quietSeconds = 0
        }
        // Down at once, or the peak would be cut. Up along the whole chunk.
        if gain > before {
            let pairs = samples.count / 2
            scaled = samples
            let step = (gain - before) / Float(pairs)
            for i in 0 ..< pairs {
                let g = before + step * Float(i + 1)
                scaled[2 * i] *= g
                scaled[2 * i + 1] *= g
            }
        } else {
            scaled = vDSP.multiply(gain, samples)
        }
        // Zero sits between 127 and 128, as on an RTL2832.
        vDSP.add(127.5, scaled, result: &scaled)
        vDSP.clip(scaled, to: 0 ... 255, result: &scaled)
        bytes.append(contentsOf: repeatElement(0, count: scaled.count))
        vDSP.convertElements(of: scaled, to: &bytes, rounding: .towardNearestInteger)
    }
}
