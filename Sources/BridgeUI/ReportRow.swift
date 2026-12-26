// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import SwiftUI

/// Asks, in the window and out of the way, whether a report may be sent.
struct ReportRow: View {
    let reports: ReportDesk
    let letter: ReportDesk.Letter
    let bridge: Bridge
    let desk: RigDesk
    @State private var showing = false

    static let issues = URL(string: "https://github.com/etere-ai/etere-bridge/issues/new?template=test.yml")!

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question).fixedSize(horizontal: false, vertical: true)
            HStack {
                switch reports.stage {
                case .asking, .sending, .failed:
                    Button(tr("Show")) { showing = true }
                        .popover(isPresented: $showing, arrowEdge: .bottom) { ReportText(text: letter.report) }
                    Spacer()
                    if reports.stage == .failed {
                        Button(tr("Copy")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(letter.report, forType: .string)
                        }
                        Link(tr("Write on GitHub"), destination: Self.issues)
                    }
                    Button(tr("No")) { reports.turnDown() }
                    Button(tr("Send")) { Task { await reports.send() } }.buttonStyle(.borderedProminent)
                case .sent:
                    Spacer()
                    Button(tr("Close")) { reports.goOn(bridge, desk) }
                }
            }
            .controlSize(.small)
            .disabled(reports.stage == .sending)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private var question: String {
        switch reports.stage {
        case .sent: tr("Sent, thank you.")
        case .failed: tr("The report did not go through. Try again, or copy it and write to us on GitHub.")
        case .asking, .sending:
            switch letter.crash?.program {
            case .app: tr("Last time Etere Bridge closed by itself. Will you send us the report?")
            case .rigctld, .keeper: tr("The part that speaks to the radio closed by itself. Will you send us the report?")
            case nil: tr("Will you send us the diagnostics?")
            }
        }
    }
}

/// The very text that leaves, to the last letter.
struct ReportText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Note(tr("This is all that is sent. No names, addresses or serial numbers."))
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 460, height: 360)
    }
}
