// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import SwiftUI

public struct BridgePanel: View {
    @Bindable private var bridge: Bridge
    private let desk: RigDesk
    private let reports: ReportDesk
    private let login: LoginItem
    @AppStorage("showing") private var showing = Side.receiver
    @State private var askingAboutPower = false
    @State private var showingCredits = false
    @State private var copied: Copied?
    @State private var portText = ""

    private enum Copied { case address, diagnostics }

    public enum Side: String { case receiver, radio }

    public init(bridge: Bridge, desk: RigDesk, reports: ReportDesk, login: LoginItem) {
        self.bridge = bridge
        self.desk = desk
        self.reports = reports
        self.login = login
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let letter = reports.letter { ReportRow(reports: reports, letter: letter, bridge: bridge, desk: desk) }
            Picker(tr("Which"), selection: $showing) {
                Text(tr("USB receiver")).tag(Side.receiver)
                Text(tr("Your radio")).tag(Side.radio)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            switch showing {
            case .receiver: receiverSide
            case .radio: RigPanel(desk: desk)
            }
            Divider()
            SwitchRow(tr("Open at login"), login.needsApproval ? tr("Allow it in System Settings, General, Login Items.") : nil,
                      isOn: Binding(get: { login.isOn }, set: { login.turn(on: $0) }))
            Divider()
            feedback
            footer
        }
        .padding(20)
        .frame(width: 380)
        .sheet(isPresented: $showingCredits) { Credits() }
    }

    private var receiverSide: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if case .blocked(let problem) = bridge.stage {
                Label(problem.explanation(port: bridge.port), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.primary, .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            address
            Divider()
            traffic
            Divider()
            switches
        }
        .alert(tr("Put power on the antenna cable?"), isPresented: $askingAboutPower) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("Turn on")) { bridge.setBiasTee(true) }
        } message: {
            Text(tr("The antenna socket will carry about 4.5 volts. Do it only if an amplifier or an active antenna needs it: plain antennas that short the cable, and other radios on the same cable, can be damaged. It goes off again when the receiver is closed."))
        }
        .onAppear { portText = String(bridge.port) }
    }

    // MARK: receiver

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Circle().fill(light).frame(width: 9, height: 9)
                    Text(bridge.stage.headline).font(.title3.weight(.semibold))
                    BetaBadge()
                }
                .accessibilityElement(children: .combine)
                receiver.font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(bridge.isOn ? tr("Stop") : tr("Start")) { bridge.turn(on: !bridge.isOn) }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(bridge.isOn ? .gray : .accentColor)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var light: Color {
        switch bridge.stage {
        case .off: .secondary.opacity(0.5)
        case .waitingForReceiver: .yellow
        case .ready: .green
        case .blocked: .orange
        }
    }

    @ViewBuilder private var receiver: some View {
        if let active = bridge.active {
            Text(Self.label(active))
        } else if bridge.receivers.count > 1 {
            Picker(tr("Receiver"), selection: $bridge.chosen) {
                ForEach(bridge.receivers) { Text(Self.label($0)).tag(Optional($0.id)) }
            }
            .labelsHidden()
            .fixedSize()
            .onAppear { if bridge.chosen == nil { bridge.chosen = bridge.receivers.first?.id } }
        } else if let only = bridge.receivers.first {
            Text(Self.label(only))
        } else {
            Text(tr("No receiver found on USB"))
        }
    }

    private static func label(_ info: ReceiverInfo) -> String {
        guard let serial = info.serial else { return info.name }
        // The HF+ has sixteen digits, and the first ones say nothing.
        return tr("%@, serial %@", info.name, String(serial.suffix(8)))
    }

    // MARK: address

    private var address: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Field(tr("Address"), bridge.address ?? tr("no network"))
                if bridge.isOn {
                    Field(tr("Port"), String(bridge.port))
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Port")).font(.caption).foregroundStyle(.secondary)
                        TextField(tr("Port"), text: $portText)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.title3.monospacedDigit())
                            .frame(width: 74)
                            .onChange(of: portText) { _, typed in
                                if let port = UInt16(typed) { bridge.use(port: port) }
                            }
                            .onSubmit { portText = String(bridge.port) }
                    }
                }
                Spacer(minLength: 0)
                Button(copied == .address ? tr("Copied") : tr("Copy"), systemImage: copied == .address ? "checkmark" : "doc.on.doc") {
                    copy("\(bridge.address ?? ""):\(bridge.port)", as: .address)
                }
                    .disabled(bridge.address == nil)
            }
            Text(tr("Type them in Etere.AI, or in any program that speaks rtl_tcp. There is no password: that is why only devices on your own network are let in, one at a time."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func copy(_ text: String, as what: Copied) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = what
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = nil
        }
    }

    // MARK: traffic

    private var traffic: some View {
        let t = bridge.telemetry
        let busy = t.client != nil
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                TableRow(tr("Listening"), t.client ?? tr("nobody"))
                TableRow(tr("Frequency"), busy ? Reading.frequency(t.frequency) : tr("n/a"))
                TableRow(tr("Sample rate"), busy ? Reading.sampleRate(t.sampleRate) : tr("n/a"))
                TableRow(tr("Lost samples"), busy ? Reading.lost(t) : tr("n/a"))
            }
            if busy, t.lostSamples > 0 {
                Note(tr("The network does not keep up. Move closer to the router, use a cable, or lower the sample rate in the program."))
            }
            if bridge.active?.id.family == .airspyHF {
                Note(tr("This receiver hears more than this protocol can carry: eight bits, about 50 dB between the strongest and the weakest signal. The level is adjusted by itself."))
            }
            if bridge.active?.id.family == .airspyMini {
                Note(tr("It covers 24 to 1700 MHz: no shortwave without a converter in front. Never tried with a real one: if the band is mirrored, tell us."))
            }
            if let stranger = t.refusedStranger {
                Note(tr("Turned away %@: it is not on your network.", stranger))
            }
        }
    }

    // MARK: switches

    private var switches: some View {
        SwitchRow(tr("Power the antenna (bias tee)"),
                  powerNote,
                  isOn: Binding(get: { bridge.biasTeeIsOn || bridge.biasTee == .alwaysOn },
                                set: { $0 ? askingAboutPower = true : bridge.setBiasTee(false) }))
            .disabled(bridge.biasTee != .switchable)
    }

    private var powerNote: String? {
        if bridge.biasTeeIsOn { return tr("There are about 4.5 volts on the antenna socket.") }
        guard bridge.active != nil else { return nil }
        switch bridge.biasTee {
        case .switchable: return nil
        case .none: return tr("This receiver does not have it.")
        case .notDriven: return tr("This app does not drive it on this receiver.")
        case .alwaysOn: return tr("This stick is programmed to keep it always on.")
        }
    }

    private var somethingWentWrong: Bool {
        if case .blocked = desk.stage { return true }
        return !bridge.mishaps.isEmpty
    }

    private var feedback: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Link(tr("Tell us how it went"), destination: Self.betaPage)
                Spacer()
                Button(copied == .diagnostics ? tr("Copied") : tr("Copy diagnostics"),
                       systemImage: copied == .diagnostics ? "checkmark" : "stethoscope") {
                    copy(Diagnostics.text(for: bridge, desk), as: .diagnostics)
                }
                .controlSize(.small)
            }
            if somethingWentWrong, reports.letter == nil {
                Button(tr("Send the diagnostics"), systemImage: "paperplane") { reports.offerDiagnostics(bridge, desk) }.controlSize(.small)
            }
            Note(tr("This is a beta and we are looking for testers. Diagnostics hold no addresses, names or serial numbers, and nothing leaves the Mac by itself."))
        }
    }

    private static var betaPage: URL {
        let italian = Bundle.main.preferredLocalizations.first == "it"
        return URL(string: italian ? "https://etereai.com/it/beta/" : "https://etereai.com/beta/")!
    }

    private var footer: some View {
        HStack {
            Link("etereai.com", destination: URL(string: "https://etereai.com")!)
            Spacer()
            Button(tr("Licences and source code")) { showingCredits = true }.buttonStyle(.link)
        }
        .font(.caption)
    }
}
