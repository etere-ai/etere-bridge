// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Synchronization

/// What a receiver with better samples than rtl_tcp can carry needs in front
/// of the network: the rate the client asked for, then eight bits.
public final class EightBitStream: Sendable {
    private struct State {
        var resampler: Resampler
        var gain = DigitalGain()
        var resampled: [Float] = []
        var bytes: [UInt8] = []
    }

    private let state: Mutex<State>

    /// `inputRate` is what the receiver sends, always the same: changing it
    /// would mean stopping the stream each time a client changes its mind.
    public init(inputRate: Int) {
        state = Mutex(State(resampler: Resampler(from: inputRate, to: 2_048_000)))
    }

    public func setOutputRate(_ rate: Int) {
        state.withLock {
            guard rate != $0.resampler.outputRate else { return }
            $0.resampler = Resampler(from: $0.resampler.inputRate, to: rate)
        }
    }

    /// Interleaved floats in. `take` is called while the stream is locked.
    public func convert(_ samples: UnsafeBufferPointer<Float>, _ take: (UnsafeRawBufferPointer) -> Bool) -> Bool {
        state.withLock { state in
            state.resampler.process(samples, into: &state.resampled)
            state.gain.process(state.resampled, sampleRate: state.resampler.outputRate, into: &state.bytes)
            return state.bytes.isEmpty || state.bytes.withUnsafeBytes(take)
        }
    }
}
