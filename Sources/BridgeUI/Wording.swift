// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import BridgeCore
import Foundation

extension Bridge.Stage {
    var headline: String {
        switch self {
        case .off: tr("Off")
        case .waitingForReceiver: tr("Plug in a receiver")
        case .ready: tr("On the network")
        case .blocked: tr("Something is in the way")
        }
    }
}

extension Problem {
    func explanation(port: UInt16) -> String {
        switch self {
        case .portInUse:
            tr("Another program is already using port %@. Close it, or choose another port here.", String(port))
        case .cannotListen:
            tr("The Mac did not let the app open port %@. Try another one.", String(port))
        case .receiverBusy:
            tr("Another program is using the receiver. Close it: this app will take over by itself.")
        case .receiverUnsupported:
            tr("This stick has a tuner the app does not know how to drive.")
        case .receiverFailed:
            tr("The receiver does not answer. Unplug it, wait a moment and plug it back in.")
        }
    }
}

enum Reading {
    /// Down to the hertz: a radio's dial is read that way.
    static func dial(_ hz: Double) -> String {
        tr("%@ MHz", (hz / 1_000_000).formatted(.number.precision(.fractionLength(6))))
    }

    static func frequency(_ hz: UInt32) -> String {
        tr("%@ MHz", (Double(hz) / 1_000_000).formatted(.number.precision(.fractionLength(3 ... 6))))
    }

    static func sampleRate(_ rate: UInt32) -> String {
        tr("%@ MS/s", (Double(rate) / 1_000_000).formatted(.number.precision(.fractionLength(3))))
    }

    static func lost(_ t: Telemetry) -> String {
        guard t.lostSamples > 0 else { return tr("none") }
        let share = Double(t.lostSamples) / Double(t.lostSamples + t.sentSamples)
        return share.formatted(.percent.precision(.significantDigits(2)))
    }
}

extension RigDesk.Stage {
    var headline: String {
        switch self {
        case .off: tr("Off")
        case .calling: tr("Calling the radio")
        case .silent: tr("No answer")
        case .ready: tr("The radio answers")
        case .blocked: tr("Something is in the way")
        }
    }
}

extension RigDesk.Trouble {
    func explanation(port: UInt16) -> String {
        switch self {
        case .portInUse:
            tr("Another program is already using port %@. Close it, or choose another port here.", String(port))
        case .cannotListen:
            tr("The Mac did not let the app open port %@. Try another one.", String(port))
        case .engineMissing:
            tr("A piece of the app is missing. Download it again.")
        case .engineStopped:
            tr("The program that speaks to the radio has stopped. Press Start to try again.")
        }
    }
}

extension RigModel {
    /// Hamlib's word for how far the driver has been tried.
    var verdict: String {
        switch status {
        case "Stable": tr("stable")
        case "Beta": tr("beta")
        case "Alpha": tr("alpha")
        case "Buggy": tr("has known defects")
        default: tr("untested")
        }
    }
}
