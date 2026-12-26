// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import SimulatedReceiver
import Synchronization
import Testing
@testable import BridgeCore
@testable import BridgeUI

/// Stands for the server: one answer after another, and what came in.
private final class Counter: @unchecked Sendable {
    struct Request { let head: String, body: Data }

    private let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    private let requests = Mutex([Request]())
    let port: UInt16

    var received: [Request] { requests.withLock { $0 } }

    init(answering codes: [Int]) {
        var address = Listener.loopback(0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let socket = socket
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(socket, $0, size)
                _ = getsockname(socket, $0, &size)
            }
        }
        port = address.sin_port.bigEndian
        listen(socket, 8)
        Thread.detachNewThread { [self] in
            for code in codes {
                let line = accept(socket, nil, nil)
                guard line >= 0 else { return }
                var data = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
                while true {
                    if let split = data.range(of: Data("\r\n\r\n".utf8)) {
                        let head = String(decoding: data[..<split.lowerBound], as: UTF8.self)
                        let length = head.lowercased().firstMatch(of: /content-length: (\d+)/).flatMap { Int($0.1) } ?? 0
                        if data.count - split.upperBound >= length {
                            requests.withLock { $0.append(Request(head: head, body: Data(data[split.upperBound...]))) }
                            break
                        }
                    }
                    let count = recv(line, &chunk, chunk.count, 0)
                    guard count > 0 else { break }
                    data += chunk.prefix(count)
                }
                let answer = "HTTP/1.1 \(code) x\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}"
                _ = send(line, answer, answer.utf8.count, 0)
                close(line)
            }
        }
    }

    deinit { close(socket) }
}

@MainActor @Suite(.serialized) struct CrashTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "crashes-\(UUID().uuidString)")
    private let memory = UserDefaults(suiteName: "crash-tests-\(UUID().uuidString)")!
    private let bridge: Bridge
    private let desk: RigDesk

    init() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let port = SimulatedPort()
        port.plug("RTL-SDR", serial: "SERIAL77")
        bridge = Bridge(sources: [.rtlSDR: port], changes: port.changes, port: BridgeTests.freePort(), advertised: false)
        desk = RigDesk(engine: RigTests.engine)
        while bridge.receivers.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// As macOS 27 writes them, with the parts nobody should see.
    private func ips(id: String?, path: String, image: String, symbol: String?, offset: Int = 0x1234, message: String = "", type: String = "EXC_BREAKPOINT",
                     frames: Int = 1, version: String? = "0.2.0") throws -> Data {
        var own: [String: Any] = ["imageOffset": offset, "imageIndex": 1]
        if let symbol { own["symbol"] = symbol; own["symbolLocation"] = 12 }
        var body: [String: Any] = [
            "procPath": path, "procName": image, "modelCode": "Mac14,15", "cpuType": "ARM-64", "userID": 501,
            "crashReporterKey": "C0FFEE00-KEY", "parentProc": "launchd", "osVersion": ["train": "macOS 27.3", "build": "26C62"],
            "exception": ["type": type, "signal": "SIGTRAP", "codes": "0x1, 0x2"],
            "termination": ["indicator": "Trace/BPT trap: 5", "namespace": "SIGNAL"],
            "asi": ["libswiftCore.dylib": [message]], "faultingThread": 1,
            "threads": [["frames": [["imageOffset": 1, "imageIndex": 0, "symbol": "other_thread"]]],
                        ["triggered": true, "queue": "secret.queue", "threadState": ["pc": 1],
                         "frames": [["imageOffset": 99, "imageIndex": 0, "symbol": "_assertionFailure", "symbolLocation": 4]] + Array(repeating: own, count: frames)]],
            "usedImages": [["name": "libswiftCore.dylib", "uuid": "11111111-0000", "arch": "arm64e", "path": "/usr/lib/swift/libswiftCore.dylib"],
                           ["name": image, "uuid": "22222222-0000", "arch": "arm64", "path": path]],
        ]
        if let id { body["codeSigningID"] = id }
        if let version { body["bundleInfo"] = ["CFBundleShortVersionString": version, "CFBundleVersion": "2"] }
        return Data(#"{"app_name":"\#(image)","bug_type":"309","incident_id":"X"}"#.utf8) + [10] + (try JSONSerialization.data(withJSONObject: body, options: .prettyPrinted))
    }

    private func put(_ data: Data, _ name: String, age: TimeInterval = 0) throws {
        let file = folder.appending(path: name + ".ips")
        try data.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: file.path)
    }

    private func appCrash(_ symbol: String = "RigDesk.start()", message: String = "") throws -> Data {
        try ips(id: "com.etereai.bridge", path: "/Users/USER/*/Etere Bridge.app/Contents/MacOS/EtereBridge", image: "EtereBridge", symbol: symbol, message: message)
    }

    private func reports(_ counter: Counter? = nil) -> ReportDesk {
        ReportDesk(folder: folder, endpoint: URL(string: "http://127.0.0.1:\(counter?.port ?? 9)/api/crash/")!, memory: memory)
    }

    /// Installed an hour ago.
    private func installed() { memory.set(Date.now.addingTimeInterval(-3_600), forKey: "crashesAnswered") }

    // MARK: reading

    @Test func swiftAndCAndHelpers() throws {
        let app = try #require(CrashReport(ips: appCrash(), date: .now, secrets: []))
        #expect(app.program == .app && app.version == "0.2.0" && app.build == "2")
        #expect(app.signature == "EXC_BREAKPOINT EtereBridge RigDesk.start()")
        #expect(app.system == "macOS 27.3 (26C62), Mac14,15, ARM-64")
        for line in ["Crashed: bridge 0.2.0 (2)", "Exception: EXC_BREAKPOINT SIGTRAP 0x1, 0x2", "0 libswiftCore.dylib 0x63 _assertionFailure + 4",
                     "1 EtereBridge 0x1234 RigDesk.start() + 12", "EtereBridge arm64 22222222-0000", "Reason: Trace/BPT trap: 5"] {
            #expect(app.text.components(separatedBy: "\n").contains(line), "\(line)")
        }
        for hidden in ["C0FFEE00", "11111111", "other_thread", "secret.queue", "launchd", "501", "/Users"] { #expect(!app.text.contains(hidden), "\(hidden)") }

        let rig = try #require(CrashReport(ips: ips(id: "com.etereai.bridge.rigctld", path: "/x/rigctld", image: "rigctld", symbol: nil, type: "EXC_BAD_ACCESS", version: nil),
                                           date: .now, secrets: []))
        #expect(rig.program == .rigctld && rig.version == nil && rig.signature == "EXC_BAD_ACCESS rigctld 0x1234")
        let keeper = try CrashReport(ips: ips(id: nil, path: "/Applications/Etere Bridge.app/Contents/Helpers/RigKeeper", image: "RigKeeper", symbol: "main"), date: .now, secrets: [])
        #expect(keeper?.program == .keeper)
    }

    @Test func othersAreLeftAlone() throws {
        #expect(try CrashReport(ips: ips(id: "rigctld", path: "/opt/homebrew/Cellar/hamlib/4.7.2/bin/rigctld", image: "rigctld", symbol: "main"), date: .now, secrets: []) == nil)
        for broken in ["", "{}", "{\"bug_type\":\"309\"}\n", "{\"bug_type\":\"309\"}\n{\"threads\":1}", "{\"bug_type\":\"288\"}\n{}"] {
            #expect(CrashReport(ips: Data(broken.utf8), date: .now, secrets: []) == nil)
        }
        let hang = try String(decoding: appCrash(), as: UTF8.self).replacing("\"309\"", with: "\"298\"")
        #expect(CrashReport(ips: Data(hang.utf8), date: .now, secrets: []) == nil)
    }

    @Test func messagesAreScrubbed() {
        let text = CrashReport.scrubbed("""
            BridgeCore/RigDesk.swift:123: Fatal error at 12 in /Users/maria.rossi/Library/x, "/Users/maria.rossi" from 192.168.1.44:4532, \
            fe80::1c2b:3dff:fe4e:5f60 aa:bb:cc:dd:ee:ff on /dev/cu.usbserial-A50285BI for Maria Rossi at MacBook-di-Maria.local, serial SERIAL77
            """, of: ["Maria Rossi", "MacBook-di-Maria.local", "SERIAL77", "", "a"])
        #expect(text == """
            BridgeCore/RigDesk.swift:123: Fatal error at 12 in ~/Library/x, "~" from [address]:4532, \
            [address] [address] on [port] for [removed] at [removed], serial [removed]
            """)
    }

    // MARK: asking

    @Test func asksOnceAndSendsWhatItShows() async throws {
        let counter = Counter(answering: [200, 200, 200])
        installed()
        try put(appCrash(message: "at /Users/\(NSUserName())/x on \(ProcessInfo.processInfo.hostName) with SERIAL77"), "EtereBridge-1", age: 100)
        try put(appCrash(), "EtereBridge-0", age: 200)
        try put(ips(id: "com.etereai.bridge.rigctld", path: "x", image: "rigctld", symbol: "main", version: nil), "rigctld-1", age: 50)
        try put(appCrash("tooOld()"), "EtereBridge-old", age: 7_200)
        let first = reports(counter)
        await first.look(bridge, desk)
        let letter = try #require(first.letter)
        #expect(letter.signature == "EXC_BREAKPOINT EtereBridge RigDesk.start()" && first.stage == .asking)
        for hidden in ["/Users/", NSUserName(), ProcessInfo.processInfo.hostName, "SERIAL77"] { #expect(!letter.report.contains(hidden)) }
        #expect(letter.report.contains("\nReceiver: RTL-SDR"))
        // Nothing leaves while nobody has pressed Send.
        try await Task.sleep(for: .milliseconds(300))
        #expect(counter.received.isEmpty)

        await first.send()
        #expect(first.stage == .sent && counter.received.count == 1)
        let request = counter.received[0]
        #expect(request.head.hasPrefix("POST /api/crash/ HTTP/1.1"))
        #expect(try JSONDecoder().decode([String: String].self, from: request.body) ==
            ["program": "etere-bridge", "version": "0.2.0", "build": "2", "system": letter.system, "signature": letter.signature, "report": letter.report])
        await first.send()
        #expect(counter.received.count == 1)

        // Quit now, and only the other one is still to be asked about.
        let second = reports(counter)
        await second.look(bridge, desk)
        #expect(second.letter?.crash?.program == .rigctld)
        first.goOn(bridge, desk)
        #expect(first.letter?.crash?.program == .rigctld && first.stage == .asking)
        await first.send()
        first.goOn(bridge, desk)
        #expect(first.letter == nil)
        await first.look(bridge, desk)
        #expect(first.letter == nil && counter.received.count == 2)
    }

    @Test func noMeansNo() async throws {
        installed()
        try put(appCrash(), "EtereBridge-1", age: 100)
        try put(appCrash("other()"), "EtereBridge-2", age: 50)
        let reports = reports()
        await reports.look(bridge, desk)
        #expect(reports.letter != nil)
        reports.turnDown()
        await reports.look(bridge, desk)
        #expect(reports.letter == nil)
        try put(appCrash(), "EtereBridge-3")
        await reports.look(bridge, desk)
        #expect(reports.letter != nil)
    }

    @Test func firstLaunchLooksAtNothing() async throws {
        try put(appCrash(), "EtereBridge-1", age: 10)
        let reports = reports()
        await reports.look(bridge, desk)
        await reports.look(bridge, desk)
        #expect(reports.letter == nil)
    }

    @Test func aServerThatSaysNo() async throws {
        let counter = Counter(answering: [429, 502, 200])
        installed()
        try put(appCrash(), "EtereBridge-1", age: 100)
        let desk = reports(counter)
        await desk.look(bridge, self.desk)
        for _ in 0 ..< 2 {
            await desk.send()
            #expect(desk.stage == .failed && desk.letter != nil)
            // Not answered: asked again next time.
            let next = reports(counter)
            await next.look(bridge, self.desk)
            #expect(next.letter == desk.letter)
        }
        await desk.send()
        #expect(desk.stage == .sent && counter.received.count == 3)
        // And no server at all.
        try put(appCrash("again()"), "EtereBridge-2")
        let alone = reports()
        await alone.look(bridge, self.desk)
        await alone.send()
        #expect(alone.stage == .failed)
    }

    @Test func fitsTheServer() async throws {
        let counter = Counter(answering: [200])
        installed()
        let endless = String(repeating: "Array<Dictionary<String, \"x\">>.", count: 40)
        try put(ips(id: "com.etereai.bridge", path: "x", image: "EtereBridge", symbol: endless, message: String(repeating: "\"\n", count: 9_000), frames: 5_000), "EtereBridge-1", age: 9)
        let reports = reports(counter)
        await reports.look(bridge, desk)
        #expect(try #require(reports.letter).report.utf8.count <= 60_000)
        await reports.send()
        #expect(counter.received[0].body.count <= 64 * 1_024)
    }

    /// The whole way to our mail, once in a while and by hand:
    /// SEND_A_REAL_REPORT=1 swift test --filter allTheWay
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEND_A_REAL_REPORT"] == "1")) func allTheWay() async throws {
        installed()
        try put(ips(id: "com.etereai.bridge", path: "x", image: "EtereBridge", symbol: "nothingReallyCrashed()", type: "PROVA"), "EtereBridge-1", age: 9)
        let reports = ReportDesk(folder: folder, memory: memory)
        await reports.look(bridge, desk)
        #expect(try #require(reports.letter).signature.hasPrefix("PROVA"))
        await reports.send()
        #expect(reports.stage == .sent)
    }

    @Test func diagnosticsGoTheSameWay() async throws {
        let counter = Counter(answering: [200])
        let reports = reports(counter)
        reports.offerDiagnostics(bridge, desk)
        let letter = try #require(reports.letter)
        #expect(letter.crash == nil && letter.signature == "diagnostics, none" && letter.report.hasSuffix(Diagnostics.text(for: bridge, desk)))
        #expect(counter.received.isEmpty)
        await reports.send()
        #expect(reports.stage == .sent && counter.received.count == 1)
        reports.goOn(bridge, desk)
        #expect(reports.letter == nil)
    }
}
