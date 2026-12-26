// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import SwiftUI

/// The radio side of the window.
struct RigPanel: View {
    let desk: RigDesk
    @State private var choosing = false
    @State private var askingAboutLicence = false
    @State private var copied = false
    @State private var portText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if case .blocked(let trouble) = desk.stage {
                Label(trouble.explanation(port: desk.setup.port), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.primary, .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choices.disabled(desk.isOn)
            Divider()
            address
            Divider()
            traffic
            Divider()
            doors
        }
        .onAppear { portText = String(desk.setup.port) }
        .alert(tr("Let other devices transmit?"), isPresented: $askingAboutLicence) {
            Button(tr("Cancel"), role: .cancel) {}
            Button(tr("I have a licence, allow it")) { desk.letTransmit(true) }
        } message: {
            Text(tr("Any device on your network will be able to key your transmitter, and there is no password. Allow it only with an amateur radio licence, an antenna or a dummy load connected, and yourself near the radio. It goes off again when you press Stop."))
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Circle().fill(light).frame(width: 9, height: 9)
                    Text(desk.stage.headline).font(.title3.weight(.semibold))
                    BetaBadge()
                }
                .accessibilityElement(children: .combine)
                Text(tr("Never tried with a real radio yet")).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(desk.isOn ? tr("Stop") : tr("Start")) { desk.turn(on: !desk.isOn) }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(desk.isOn ? .gray : .accentColor)
                .keyboardShortcut(.defaultAction)
                .disabled(!desk.isOn && !desk.canStart)
        }
    }

    private var light: Color {
        switch desk.stage {
        case .off: .secondary.opacity(0.5)
        case .calling: .yellow
        case .silent, .blocked: .orange
        case .ready: .green
        }
    }

    // MARK: which radio, and how to reach it

    private var choices: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text(tr("Model")).foregroundStyle(.secondary)
                Button { choosing = true } label: {
                    HStack {
                        Text(desk.model.map { "\($0.maker) \($0.name)" } ?? tr("Choose your radio")).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                }
                .popover(isPresented: $choosing, arrowEdge: .bottom) {
                    ModelList(models: desk.models) {
                        desk.choose(model: $0)
                        choosing = false
                    }
                }
            }
            if let model = desk.model {
                GridRow {
                    Text(tr("Driver")).foregroundStyle(.secondary)
                    Text(model.verdict).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            switch desk.link {
            case .serial: serial
            case .network:
                GridRow {
                    Text(tr("Where")).foregroundStyle(.secondary)
                    TextField(tr("address:port, empty for the usual one"), text: choice(\.device)).textFieldStyle(.roundedBorder)
                }
            case .unreachable:
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Note(tr("This model needs a kind of port a Mac does not have."))
                }
            case .nothing, nil: EmptyView()
            }
        }
    }

    @ViewBuilder private var serial: some View {
        GridRow {
            Text(tr("Port")).foregroundStyle(.secondary)
            Picker(tr("Port"), selection: choice(\.device)) {
                if !desk.ports.contains(desk.setup.device) {
                    Text(desk.setup.device.isEmpty ? (desk.ports.isEmpty ? tr("No serial port found") : tr("Choose")) : tr("%@, not connected", desk.setup.device.portName))
                        .tag(desk.setup.device)
                }
                ForEach(desk.ports, id: \.self) { Text($0.portName).tag($0) }
            }
            .labelsHidden()
        }
        GridRow {
            Text(tr("Speed")).foregroundStyle(.secondary)
            Picker(tr("Speed"), selection: choice(\.speed)) {
                Text(tr("The usual one for this model")).tag(Int?.none)
                ForEach(desk.link?.speeds ?? [], id: \.self) { Text(verbatim: "\($0) baud").tag(Optional($0)) }
            }
            .labelsHidden()
        }
    }

    private func choice<T>(_ path: WritableKeyPath<RigDesk.Setup, T>) -> Binding<T> {
        Binding(get: { desk.setup[keyPath: path] }, set: { new in desk.change { $0[keyPath: path] = new } })
    }

    // MARK: address

    private var host: String {
        desk.setup.openToHome ? HomeNetwork.ownAddress() ?? "127.0.0.1" : "127.0.0.1"
    }

    private var address: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Field(tr("Address"), host)
                if desk.isOn {
                    Field(tr("Port"), String(desk.setup.port))
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Port")).font(.caption).foregroundStyle(.secondary)
                        TextField(tr("Port"), text: $portText)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .font(.title3.monospacedDigit())
                            .frame(width: 74)
                            .onChange(of: portText) { _, typed in
                                if let port = UInt16(typed) { desk.change { $0.port = port } }
                            }
                            .onSubmit { portText = String(desk.setup.port) }
                    }
                }
                Spacer(minLength: 0)
                Button(copied ? tr("Copied") : tr("Copy"), systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
            }
            Note(tr("Type them in Etere.AI, WSJT-X, fldigi or any program that speaks to rigctld. In WSJT-X choose the rig called Hamlib NET rigctl."))
        }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(host):\(desk.setup.port)", forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    // MARK: traffic

    private var traffic: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                TableRow(tr("Frequency"), desk.dial.frequency.map(Reading.dial) ?? tr("n/a"))
                TableRow(tr("Mode"), desk.dial.mode ?? tr("n/a"))
                TableRow(tr("Programs"), desk.traffic.clients.isEmpty ? tr("nobody") : desk.traffic.clients.joined(separator: ", "))
            }
            if desk.stage == .silent {
                Note(tr("The radio does not answer. Check that it is on, that model, port and speed are right, and that no other program is using the port."))
            }
            if let order = desk.traffic.refusedOrder {
                Note(tr("Not passed on to the radio: %@, last one %@.", String(desk.traffic.refusedOrders), order))
            }
            if let stranger = desk.traffic.refusedStranger {
                Note(tr("Turned away %@: it is not on your network.", stranger))
            }
        }
    }

    // MARK: who may come in

    private var doors: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwitchRow(tr("Open to the devices at home"),
                      desk.setup.openToHome
                          ? tr("Anyone on your network can tune this radio: there is no password.")
                          : tr("Now only the programs on this Mac can use it."),
                      isOn: choice(\.openToHome))
                .disabled(desk.isOn)
            if desk.setup.openToHome {
                SwitchRow(tr("Let them transmit"),
                          tr("Only with a licence. Until then transmit commands from the network stop here."),
                          isOn: Binding(get: { desk.mayTransmit }, set: { $0 ? askingAboutLicence = true : desk.letTransmit(false) }))
                    .disabled(!desk.isOn)
            }
            Note(tr("Programs on this Mac can always transmit, as with any rigctld."))
        }
    }
}

/// Three hundred radios and a field to find one.
struct ModelList: View {
    let models: [RigModel]
    let choose: (Int) -> Void
    @State private var search = ""

    init(models: [RigModel], search: String = "", choose: @escaping (Int) -> Void) {
        self.models = models
        self.choose = choose
        _search = State(initialValue: search)
    }

    private var found: [RigModel] {
        models.filter { search.isEmpty || $0.matches(search) }
            .sorted { ($0.maker.lowercased(), $0.id) < ($1.maker.lowercased(), $1.id) }
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField(tr("Maker or model"), text: $search)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let first = found.first { choose(first.id) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found) { model in
                        Button { choose(model.id) } label: {
                            HStack {
                                Text("\(model.maker) \(model.name)")
                                Spacer()
                                Text(model.verdict).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    if found.isEmpty { Note(tr("No radio by that name in Hamlib.")) }
                }
                .padding(.trailing, 12)
            }
        }
        .padding(12)
        .frame(width: 340, height: 320)
    }
}

private extension String {
    /// Without the part every port has in common.
    var portName: String { replacingOccurrences(of: "/dev/cu.", with: "") }
}
