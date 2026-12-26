// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

public struct RigModel: Identifiable, Hashable, Sendable {
    /// Hamlib's number, the same everywhere.
    public let id: Int
    public let maker: String
    public let name: String
    /// How far its driver has been tried, in Hamlib's own words: Stable, Beta,
    /// Alpha, Untested, Buggy.
    public let status: String

    /// One line of `rigctld -l`: number, maker, model, version, status, macro.
    init?(line: String) {
        guard let match = line.wholeMatch(of: /\s*(\d+)  (.{22}) (.*?)\s+\S+\s+(Stable|Beta|Alpha|Untested|Buggy)\s+RIG_MODEL_\w*\s*/),
              let id = Int(match.1) else { return nil }
        self.id = id
        maker = match.2.trimmingCharacters(in: .whitespaces)
        name = match.3.trimmingCharacters(in: .whitespaces)
        status = String(match.4)
    }

    /// Every word typed must be somewhere in the maker, the model or the number.
    public func matches(_ search: String) -> Bool {
        let whole = "\(maker) \(name) \(id)"
        return search.split(separator: " ").allSatisfy { whole.localizedCaseInsensitiveContains($0) }
    }
}

/// How a radio is reached.
public enum RigLink: Equatable, Sendable {
    /// Speeds it can be set to, slowest and fastest.
    case serial(ClosedRange<Int>)
    /// Another program or a radio with a network socket, by host and port.
    case network
    /// Hamlib's make-believe radios.
    case nothing
    /// Parallel ports and the like, which no Mac has.
    case unreachable

    /// From `rigctld -u`.
    init(caps: String) {
        let kind = caps.firstMatch(of: /Port type:\t(.*)/)?.1 ?? ""
        switch kind {
        case "RS-232":
            let speeds = caps.firstMatch(of: /Serial speed: (\d+)\.\.(\d+) baud/)
            let slowest = speeds.flatMap { Int($0.1) } ?? 0, fastest = speeds.flatMap { Int($0.2) } ?? 0
            self = .serial(slowest ... max(slowest, fastest))
        case "Network link", "UDP Network link": self = .network
        case "None": self = .nothing
        default: self = .unreachable
        }
    }

    public var speeds: [Int] {
        guard case .serial(let range) = self else { return [] }
        return [300, 600, 1_200, 2_400, 4_800, 9_600, 19_200, 38_400, 57_600, 115_200].filter(range.contains)
    }
}

/// The rigctld that comes with the app, and the program that keeps it on a leash.
public struct RigEngine: Sendable {
    let rigctld: URL
    let keeper: URL

    public init(folder: URL) {
        rigctld = folder.appending(path: "rigctld")
        keeper = folder.appending(path: "RigKeeper")
    }

    public static let bundled = RigEngine(folder: Bundle.main.bundleURL.appending(path: "Contents/Helpers"))

    /// Nothing here ever goes through a shell: each argument reaches rigctld as it is.
    static func arguments(model: Int, device: String?, speed: Int?, port: UInt16) -> [String] {
        ["-m", String(model), "-T", "127.0.0.1", "-t", String(port)]
            + (device.map { ["-r", $0] } ?? []) + (speed.map { ["-s", String($0)] } ?? [])
    }

    func models() async -> [RigModel] {
        await output(["-l"]).split(separator: "\n").compactMap { RigModel(line: String($0)) }
    }

    func link(of model: Int) async -> RigLink { RigLink(caps: await output(["-m", String(model), "-u"])) }

    private func output(_ arguments: [String]) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), pipe = Pipe()
                process.executableURL = rigctld
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: "") }
                let data = (try? pipe.fileHandleForReading.readToEnd()) ?? nil
                process.waitUntilExit()
                continuation.resume(returning: String(decoding: data ?? Data(), as: UTF8.self))
            }
        }
    }

    /// `ended` is called when it stops, whoever stopped it.
    func run(_ arguments: [String], ended: @escaping @Sendable () -> Void) throws -> Running {
        let process = Process(), leash = Pipe()
        process.executableURL = keeper
        process.arguments = [rigctld.path] + arguments
        process.standardInput = leash
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { keeper in
            // The keeper leads a group of two. Had it been killed, this is what
            // is left to reach the other one.
            if keeper.terminationReason == .uncaughtSignal { kill(-keeper.processIdentifier, SIGKILL) }
            ended()
            finished.leave()
        }
        try process.run()
        return Running(process: process, leash: leash.fileHandleForWriting, finished: finished)
    }

    final class Running: Sendable {
        let process: Process
        private let leash: FileHandle
        private let finished: DispatchGroup

        init(process: Process, leash: FileHandle, finished: DispatchGroup) {
            self.process = process
            self.leash = leash
            self.finished = finished
        }

        /// The same way out as when the app dies: the pipe closes.
        func stop() async {
            try? leash.close()
            await withCheckedContinuation { continuation in
                finished.notify(queue: .global()) { continuation.resume() }
            }
        }
    }
}

public enum SerialPorts {
    /// What the system itself puts there, never a radio.
    private static let others: Set<String> = ["cu.Bluetooth-Incoming-Port", "cu.debug-console", "cu.wlan-debug"]

    public static func all() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("cu.") && !others.contains($0) }
            .sorted().map { "/dev/" + $0 }
    }
}
