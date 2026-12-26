// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import BridgeCore
import Foundation

/// A few lines to paste in a report. Always in English, whatever the app
/// speaks, because we are the ones who read them. No network addresses, no
/// serial numbers, no names of people or computers.
@MainActor
enum Diagnostics {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }
    static var system: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), \(architecture)"
    }

    /// Something to complain about, in a word or two.
    static func lastTrouble(_ bridge: Bridge, _ desk: RigDesk) -> String {
        if case .blocked(let trouble) = desk.stage { return "radio \(trouble)" }
        return bridge.mishaps.last.map { name($0.what) } ?? "none"
    }

    static func text(for bridge: Bridge, _ desk: RigDesk) -> String {
        let t = bridge.telemetry
        var lines = [
            "Etere Bridge \(version) beta (\(build))",
            system,
            "Receiver: \(receiver(of: bridge))",
            "State: \(name(bridge.stage))",
            "Sample rate: \(t.sampleRate)",
            "Samples sent: \(t.sentSamples), lost: \(t.lostSamples)",
        ]
        lines.append(bridge.mishaps.isEmpty ? "Errors: none" : "Errors:")
        lines += bridge.mishaps.suffix(10).map { "  \($0.when.formatted(.iso8601)) \(name($0.what))" }
        lines += radio(desk)
        return lines.joined(separator: "\n")
    }

    /// Not the name of the port: adapters carry their serial number in it.
    private static func radio(_ desk: RigDesk) -> [String] {
        guard let model = desk.model else { return ["Radio: none chosen"] }
        let speed = desk.setup.speed.map { "\($0) baud" } ?? "default speed"
        return [
            "Radio: \(model.maker) \(model.name) (\(model.id), \(model.status)), \(speed)",
            "Radio state: \(desk.stage), tuned: \(desk.dial.frequency == nil ? "not read" : "read"), programs: \(desk.traffic.clients.count)",
            "Open to home: \(desk.setup.openToHome), transmit: \(desk.mayTransmit), orders refused: \(desk.traffic.refusedOrders)",
        ]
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
