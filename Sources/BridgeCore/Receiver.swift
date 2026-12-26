// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

/// The chip that does the tuning, numbered as rtl_tcp announces it.
public enum Tuner: UInt32, Sendable {
    case e4000 = 1, fc0012, fc0013, fc2580, r820t, r828d
}

/// What a program on the network may ask of a receiver, already checked.
public enum Command: Equatable, Sendable {
    case frequency(UInt32)
    case sampleRate(UInt32)
    case manualGain(Bool)
    /// Tenths of a dB, one of the steps the tuner has.
    case gain(Int32)
    /// Parts per million the crystal is off by.
    case correction(Int32)
    case intermediateGain(stage: Int32, tenths: Int32)
    case digitalGainControl(Bool)
    /// 0 through the tuner, 1 and 2 straight to one of the converter's inputs.
    case directSampling(Int32)
}

public struct ReceiverInfo: Identifiable, Equatable, Sendable {
    public enum Family: Sendable { case rtlSDR, airspyHF, airspyMini }

    /// Position in the driver's list. Serial numbers do not tell two sticks
    /// apart: most leave the factory as 00000001.
    public struct ID: Hashable, Sendable {
        public let family: Family
        public let index: Int

        public init(family: Family, index: Int) {
            self.family = family
            self.index = index
        }
    }

    public let id: ID
    public let name: String
    public let serial: String?

    public init(id: ID, name: String, serial: String?) {
        self.id = id
        self.name = name
        self.serial = serial
    }
}

/// Power on the antenna socket, for amplifiers at the other end of the cable.
public enum BiasTee: Sendable {
    case none, switchable
    /// There is one, and this app leaves it alone.
    case notDriven
    /// Programmed to stay on whatever it is told.
    case alwaysOn
}

public enum ReceiverError: Error, Equatable, Sendable {
    case busy, gone, unsupportedTuner, failed
}

/// An open receiver that hands out unsigned 8-bit I/Q pairs. A receiver with
/// wider samples narrows them itself: rtl_tcp carries nothing else.
///
/// Commands come from one queue; `read` holds a thread of its own meanwhile.
public protocol Receiver: AnyObject, Sendable {
    var tuner: Tuner { get }
    /// Gain steps in tenths of a dB.
    var gains: [Int32] { get }
    /// The stretches of band it can be tuned to.
    var coverage: [ClosedRange<UInt32>] { get }
    var biasTee: BiasTee { get }
    /// False once it has been unplugged.
    var isPresent: Bool { get }

    /// False if the receiver did not take it.
    func apply(_ command: Command) -> Bool
    func setBiasTee(_ on: Bool)
    /// Blocks, handing over samples until `take` answers false, `interruptReading`
    /// is called or the receiver goes away.
    func read(_ take: @escaping (UnsafeRawBufferPointer) -> Bool)
    func interruptReading()
    /// Only once `read` has returned.
    func close()
}

/// Where receivers of one family come from.
public protocol ReceiverSource: Sendable {
    func list() -> [ReceiverInfo]
    func open(_ info: ReceiverInfo) throws(ReceiverError) -> any Receiver
}
