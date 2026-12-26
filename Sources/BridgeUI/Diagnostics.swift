// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import BridgeCore
import Foundation

/// A few lines to paste in a report. Always in English, whatever the app
/// speaks, because we are the ones who read them. No network addresses, no
/// serial numbers, no names of people or computers.
@MainActor
enum Diagnostics {
    static func text(for bridge: Bridge) -> String {
        let app = Bundle.main.infoDictionary
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let t = bridge.telemetry
        var lines = [
            "Etere Bridge \(app?["CFBundleShortVersionString"] ?? "?") beta (\(app?["CFBundleVersion"] ?? "?"))",
            "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), \(architecture)",
            "Receiver: \(receiver(of: bridge))",
            "State: \(name(bridge.stage))",
            "Sample rate: \(t.sampleRate)",
            "Samples sent: \(t.sentSamples), lost: \(t.lostSamples)",
        ]
        lines.append(bridge.mishaps.isEmpty ? "Errors: none" : "Errors:")
        lines += bridge.mishaps.suffix(10).map { "  \($0.when.formatted(.iso8601)) \(name($0.what))" }
        return lines.joined(separator: "\n")
    }

    private static var architecture: String {
        #if arch(arm64)
        "Apple silicon"
        #else
        "Intel"
        #endif
    }

    private static func receiver(of bridge: Bridge) -> String {
        guard let info = bridge.active ?? bridge.receivers.first else { return "none" }
        // The tuner an HF+ goes by is only for the network.
        guard info.id.family == .rtlSDR, let tuner = bridge.tuner else { return info.name }
        return "\(info.name), tuner \(String(describing: tuner).uppercased())"
    }

    private static func name(_ stage: Bridge.Stage) -> String {
        switch stage {
        case .off: "off"
        case .waitingForReceiver: "waiting for a receiver"
        case .ready: "ready"
        case .blocked(let problem): "blocked, \(problem)"
        }
    }

    private static func name(_ mishap: Mishap.Kind) -> String {
        switch mishap {
        case .blocked(let problem): "\(problem)"
        case .receiverLost: "receiver unplugged or silent"
        case .listenerLost: "network listener stopped"
        }
    }
}
