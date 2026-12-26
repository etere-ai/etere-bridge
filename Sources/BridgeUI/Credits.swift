// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import SwiftUI

struct Credits: View {
    private struct Part: Identifiable {
        let id: String
        let what: String
        let authors: String
        /// In Resources/Licenses.
        let licence: String
    }

    private static let parts = [
        Part(id: "Etere Bridge", what: "GPL-2.0-or-later", authors: "Andrea Piani", licence: "GPL-2.0"),
        Part(id: "librtlsdr, RTL-SDR Blog", what: "GPL-2.0-or-later",
             authors: "Steve Markgraf, Dimitri Stolnikov, Hoernchen, Kyle Keen", licence: "GPL-2.0"),
        Part(id: "libairspyhf", what: "BSD-3-Clause",
             authors: "Youssef Touil, Ian Gilmour, Benjamin Vernoux, Michael Ossmann, Jared Boone, Leif Asbrink", licence: "airspyhf-BSD-3-Clause"),
        Part(id: "libairspy, requests of the Airspy Mini", what: "BSD-3-Clause",
             authors: "Michael Ossmann, Jared Boone, Youssef Touil, Benjamin Vernoux, Ian Gilmour", licence: "airspyone-BSD-3-Clause"),
        Part(id: "Hamlib, rigctld 4.7.2", what: "GPL-2.0-or-later",
             authors: "Frank Singleton, Stephane Fillod, Mike Black, Nate Bargmann, The Hamlib Group", licence: "GPL-2.0"),
        Part(id: "Hamlib, library", what: "LGPL-2.1-or-later", authors: "The Hamlib Group", licence: "LGPL-2.1"),
        Part(id: "libusb", what: "LGPL-2.1-or-later", authors: "Johannes Erdfelt, Daniel Drake, Nathan Hjelm, Peter Stuge...",
             licence: "LGPL-2.1"),
    ]

    @Environment(\.dismiss) private var dismiss
    @State private var shown = Self.parts[0].licence

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Licences and source code")).font(.headline)
            Text(tr("Free software: you may use it, share it and change it. The complete source code is in the disk image the app came in, with the instructions to build it. Questions: %@", "info@etereai.com"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Self.parts) { part in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(part.id)
                        Text(part.authors).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(part.what) { shown = part.licence }.buttonStyle(.link).font(.caption)
                }
            }
            ScrollView {
                Text(Self.text(of: shown)).font(.caption2.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(height: 200)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            HStack {
                Spacer()
                Button(tr("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private static func text(of licence: String) -> String {
        Bundle.main.url(forResource: licence, withExtension: "txt", subdirectory: "Licenses")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}
