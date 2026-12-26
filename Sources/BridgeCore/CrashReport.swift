// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

/// What is worth sending of a report macOS wrote when one of our programs
/// crashed. The rest of the file, a few hundred kilobytes about the Mac and
/// what was running on it, is not even looked at.
public struct CrashReport: Equatable, Sendable {
    public enum Program: String, Sendable {
        case app = "com.etereai.bridge", rigctld = "com.etereai.bridge.rigctld", keeper = "com.etereai.bridge.rigkeeper"
    }

    public let program: Program
    /// When macOS wrote it.
    public let date: Date
    /// Nil for the two helpers, which have no version of their own.
    public let version: String?
    public let build: String?
    /// System, its build and the model of the Mac.
    public let system: String
    /// The same for the same fault: kind of exception and first place of ours.
    public let signature: String
    public let text: String

    /// Names of our own images, whose identifiers tell which build this was.
    private static let ours: Set<String> = ["EtereBridge", "rigctld", "RigKeeper"]
    /// A runaway recursion fills the stack with thousands.
    private static let mostFrames = 128

    /// Nil for a report about anything else, a rigctld from Homebrew included.
    /// `secrets` are words to take out wherever they turn up.
    init?(ips: Data, date: Date, secrets: [String]) {
        // One line about the file, then the report.
        guard let end = ips.firstIndex(of: 10),
              let header = try? JSONDecoder().decode(Header.self, from: ips[..<end]), header.bug_type == "309",
              let body = try? JSONDecoder().decode(Body.self, from: ips[(end + 1)...]),
              let program = body.program else { return nil }
        self.program = program
        self.date = date
        version = program == .app ? body.bundleInfo?.CFBundleShortVersionString : nil
        build = program == .app ? body.bundleInfo?.CFBundleVersion : nil
        system = "\(body.osVersion?.train ?? "macOS ?") (\(body.osVersion?.build ?? "?")), \(body.modelCode ?? "?"), \(body.cpuType ?? "?")"

        let images = body.usedImages ?? []
        func image(_ frame: Frame) -> String {
            images.indices.contains(frame.imageIndex) ? images[frame.imageIndex].name ?? "?" : "?"
        }
        let frames = body.threads.first { $0.triggered == true }?.frames ?? body.faultingThread.flatMap { body.threads.indices.contains($0) ? body.threads[$0].frames : nil } ?? []
        let kind = body.exception?.type ?? "?"
        let first = frames.first { Self.ours.contains(image($0)) }
        signature = kind + (first.map { " \(image($0)) " + ($0.symbol ?? "0x" + String($0.imageOffset, radix: 16)) } ?? "")

        var reasons = [body.exception?.subtype, body.exception?.message, body.termination?.indicator].compactMap(\.self)
        reasons += (body.termination?.details ?? []) + (body.termination?.reasons ?? [])
        reasons += (body.asi ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value)
        var lines = [
            "Crashed: \(program.rawValue.split(separator: ".").last!) \(version ?? "") \(build.map { "(\($0))" } ?? "")".trimmingCharacters(in: .whitespaces),
            "System: \(system)",
            "Exception: \(kind) \(body.exception?.signal ?? "") \(body.exception?.codes ?? "")".trimmingCharacters(in: .whitespaces),
        ]
        lines += reasons.map { "Reason: " + Self.scrubbed(String($0.prefix(1_000)), of: secrets) }
        lines.append("Thread:")
        lines += frames.prefix(Self.mostFrames).enumerated().map { index, frame in
            let symbol = frame.symbol.map { " \($0) + \(frame.symbolLocation ?? 0)" } ?? ""
            return "\(index) \(image(frame)) 0x\(String(frame.imageOffset, radix: 16))\(symbol)"
        }
        if frames.count > Self.mostFrames { lines.append("and \(frames.count - Self.mostFrames) more") }
        lines.append("Images:")
        lines += images.filter { Self.ours.contains($0.name ?? "") }.map { "\($0.name!) \($0.arch ?? "?") \($0.uuid ?? "?")" }
        text = lines.joined(separator: "\n")
    }

    /// Those written after `date`, one for each fault, oldest first.
    public static func written(after date: Date, in folder: URL, secrets: [String]) -> [CrashReport] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var latest: [String: CrashReport] = [:]
        for file in files where file.pathExtension == "ips" && names.contains(where: file.lastPathComponent.hasPrefix) {
            guard let written = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, written > date,
                  let data = try? Data(contentsOf: file), let report = CrashReport(ips: data, date: written, secrets: secrets) else { continue }
            if latest[report.signature].map({ $0.date < written }) ?? true { latest[report.signature] = report }
        }
        return latest.values.sorted { $0.date < $1.date }
    }

    /// macOS names the file after the program.
    private static let names = ours.map { $0 + "-" }

    /// The messages of a crash are free text, and may quote anything.
    static func scrubbed(_ text: String, of secrets: [String]) -> String {
        var text = text.replacing(/\/Users\/[^\/\s"']+/, with: "~")
            .replacing(/\/dev\/(cu|tty)\.[^\s"']+/, with: "[port]")
            .replacing(/\b\d{1,3}(\.\d{1,3}){3}\b/, with: "[address]")
            .replacing(/\b[0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{0,4}){2,7}/, with: "[address]")
        for secret in secrets where secret.count > 2 {
            text = text.replacingOccurrences(of: secret, with: "[removed]", options: .caseInsensitive)
        }
        return text
    }

    // MARK: the file, as far as it is read

    private struct Header: Decodable { let bug_type: String }

    private struct Body: Decodable {
        struct Bundle: Decodable { let CFBundleShortVersionString, CFBundleVersion: String? }
        struct System: Decodable { let train, build: String? }
        struct Exception: Decodable { let type, signal, codes, subtype, message: String? }
        struct Termination: Decodable {
            let indicator: String?
            let details, reasons: [String]?
        }
        struct Thread: Decodable {
            let triggered: Bool?
            let frames: [Frame]?
        }
        struct Image: Decodable { let name, uuid, arch: String? }

        let procPath, codeSigningID, modelCode, cpuType: String?
        let bundleInfo: Bundle?
        let osVersion: System?
        let exception: Exception?
        let termination: Termination?
        let asi: [String: [String]]?
        let faultingThread: Int?
        let threads: [Thread]
        let usedImages: [Image]?

        /// By signature, or by its place inside the app if that is missing.
        var program: Program? {
            if let id = codeSigningID, let program = Program(rawValue: id) { return program }
            guard let path = procPath, let inside = path.range(of: "Etere Bridge.app/Contents/") else { return nil }
            return switch path[inside.upperBound...] {
            case "MacOS/EtereBridge": .app
            case "Helpers/rigctld": .rigctld
            case "Helpers/RigKeeper": .keeper
            default: nil
            }
        }
    }

    private struct Frame: Decodable {
        let imageOffset, imageIndex: Int
        let symbol: String?
        let symbolLocation: Int?
    }
}
