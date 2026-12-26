// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import BridgeCore
import Foundation
import Observation

/// Reports of what went wrong, on their way to us. Nothing leaves without the
/// person at the Mac pressing Send, and what leaves is what the window shows.
@MainActor @Observable
public final class ReportDesk {
    public struct Letter: Equatable, Sendable {
        /// Nil when nothing crashed and it is only the diagnostics.
        let crash: CrashReport?
        let version, build, system, signature: String
        /// The whole of it: the other parts are in here too.
        let report: String
    }

    public enum Stage: Equatable, Sendable { case asking, sending, sent, failed }

    public private(set) var letter: Letter?
    public private(set) var stage = Stage.asking

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let endpoint: URL
    @ObservationIgnored private let memory: UserDefaults
    @ObservationIgnored private var waiting: [CrashReport] = []
    /// Reports up to here have been sent, or turned down.
    private static let answeredKey = "crashesAnswered"
    /// The server takes 64 KB, with the wrapping.
    static let mostBytes = 60_000

    public init(folder: URL = .libraryDirectory.appending(path: "Logs/DiagnosticReports"), endpoint: URL = URL(string: "https://etereai.com/api/crash/")!,
                memory: UserDefaults = .standard) {
        self.folder = folder
        self.endpoint = endpoint
        self.memory = memory
    }

    /// Looks for crashes not answered yet. The first time ever there is nothing
    /// to look for: older reports are not about this installation.
    public func look(_ bridge: Bridge, _ desk: RigDesk) async {
        guard let answered = memory.object(forKey: Self.answeredKey) as? Date else { return memory.set(Date.now, forKey: Self.answeredKey) }
        let secrets = Self.secrets(bridge, desk)
        let found = await Task.detached { [folder] in CrashReport.written(after: answered, in: folder, secrets: secrets) }.value
        guard letter == nil, !found.isEmpty else { return }
        waiting = found
        showNext(bridge, desk)
    }

    private func showNext(_ bridge: Bridge, _ desk: RigDesk) {
        stage = .asking
        letter = waiting.first.map { crash in
            Self.letter(crash, version: crash.version, build: crash.build, system: crash.system, signature: crash.signature,
                        text: Diagnostics.text(for: bridge, desk) + "\n\n" + crash.text)
        }
    }

    /// When something went wrong without a crash.
    func offerDiagnostics(_ bridge: Bridge, _ desk: RigDesk) {
        guard letter == nil || stage == .sent else { return }
        stage = .asking
        letter = Self.letter(nil, version: nil, build: nil, system: Diagnostics.system, signature: "diagnostics, " + Diagnostics.lastTrouble(bridge, desk),
                             text: Diagnostics.text(for: bridge, desk))
    }

    private static func letter(_ crash: CrashReport?, version: String?, build: String?, system: String, signature: String, text: String) -> Letter {
        var report = "Signature: \(signature)\n\(text)"
        // Quotes and line ends take two bytes on the way.
        while let size = try? JSONEncoder().encode(report).count, size > mostBytes { report.removeLast((size - mostBytes) / 6 + 1) }
        return Letter(crash: crash, version: version ?? Diagnostics.version, build: build ?? Diagnostics.build, system: system, signature: signature, report: report)
    }

    func send() async {
        guard let letter, stage == .asking || stage == .failed else { return }
        stage = .sending
        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        request.httpBody = try? encoder.encode(["program": "etere-bridge", "version": letter.version, "build": letter.build, "system": letter.system,
                                                "signature": letter.signature, "report": letter.report])
        // Leaves no cookies and no cache behind.
        let session = URLSession(configuration: .ephemeral)
        let answer = try? await session.data(for: request).1 as? HTTPURLResponse
        session.finishTasksAndInvalidate()
        guard answer?.statusCode == 200 else { return stage = .failed }
        if let crash = letter.crash { memory.set(crash.date, forKey: Self.answeredKey) }
        stage = .sent
    }

    /// After the thanks, on to the next one if there is another.
    func goOn(_ bridge: Bridge, _ desk: RigDesk) {
        if letter?.crash != nil { waiting.removeFirst() }
        showNext(bridge, desk)
    }

    /// No is for all those there are now.
    func turnDown() {
        if letter?.crash != nil, let last = waiting.last { memory.set(last.date, forKey: Self.answeredKey) }
        waiting = []
        letter = nil
    }

    /// Words that point to a person, a Mac or an apparatus.
    private static func secrets(_ bridge: Bridge, _ desk: RigDesk) -> [String] {
        let host = ProcessInfo.processInfo.hostName
        return [NSFullUserName(), NSUserName(), Host.current().localizedName ?? "", host, String(host.prefix { $0 != "." }), desk.setup.device]
            + bridge.receivers.compactMap(\.serial)
    }
}
