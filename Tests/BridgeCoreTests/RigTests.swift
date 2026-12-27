// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Network
import Testing
@testable import BridgeCore

/// Lines of text to a rigctld or to the gate in front of it, on plain sockets.
final class RigCaller: @unchecked Sendable {
    private let socket: Int32

    init(_ host: String = "127.0.0.1", port: UInt16) throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var quiet: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
        // Behind a firewall in stealth mode a closed port does not say no.
        var limit: Int32 = 2
        setsockopt(socket, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &limit, socklen_t(MemoryLayout<Int32>.size))
        var patience = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        var address = Listener.loopback(port)
        address.sin_addr.s_addr = inet_addr(host)
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard status == 0 else {
            close(socket)
            throw Listener.Closed()
        }
    }

    deinit { close(socket) }

    func say(_ text: String) { _ = send(socket, text, text.utf8.count, 0) }

    /// So many lines, or it throws: hung up, or nothing for five seconds.
    func hear(_ lines: Int = 1) throws -> [String] {
        var heard: [UInt8] = []
        while heard.count(where: { $0 == 10 }) < lines {
            var byte: UInt8 = 0
            guard recv(socket, &byte, 1, 0) == 1 else { throw Listener.Closed() }
            heard.append(byte)
        }
        return String(decoding: heard, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    func ask(_ text: String, lines: Int = 1) throws -> [String] {
        say(text + "\n")
        return try hear(lines)
    }
}

/// With the real rigctld and Hamlib's make-believe radio. scripts/build-hamlib.sh first.
@MainActor @Suite(.serialized) struct RigTests {
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The two programs side by side, as in the app.
    static let engine: RigEngine = {
        let folder = FileManager.default.temporaryDirectory.appending(path: "rig-tests-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // RigKeeper is built next to the tests.
        let products = Bundle(for: RigCaller.self).bundleURL.deletingLastPathComponent()
        for place in [root.appending(path: "build.noindex/hamlib/rigctld"), products.appending(path: "RigKeeper")] {
            try? FileManager.default.createSymbolicLink(at: folder.appending(path: place.lastPathComponent), withDestinationURL: place)
        }
        return RigEngine(folder: folder)
    }()

    func until(_ what: Comment, within limit: Duration = .seconds(15), _ met: () throws -> Bool) async throws {
        let end = ContinuousClock.now + limit
        while try !met() {
            try #require(ContinuousClock.now < end, what)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func away<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: work).value
    }

    func desk(_ model: Int = 1, device: String = "", openToHome: Bool = false) async throws -> RigDesk {
        var setup = RigDesk.Setup()
        setup.model = model
        setup.device = device
        setup.port = BridgeTests.freePort()
        setup.openToHome = openToHome
        let desk = RigDesk(engine: Self.engine, setup: setup, pace: .milliseconds(100))
        try await until("the list") { desk.link != nil }
        return desk
    }

    func started(_ model: Int = 1, device: String = "", openToHome: Bool = false) async throws -> RigDesk {
        let desk = try await desk(model, device: device, openToHome: openToHome)
        desk.turn(on: true)
        try await until("answers") { desk.stage == .ready }
        return desk
    }

    /// rigctld with the make-believe radio, and a gate that takes this Mac for another one.
    func gated(mayTransmit: Bool = false) async throws -> (gate: RigGate, port: UInt16, inside: UInt16, running: RigEngine.Running) {
        let inside = BridgeTests.freePort(), port = BridgeTests.freePort()
        let running = try Self.engine.run(RigEngine.arguments(model: 1, device: nil, speed: nil, port: inside), ended: {})
        try await until("up") { (try? RigCaller(port: inside)) != nil }
        let gate = RigGate(port: port, engine: inside, openToHome: false, isThisMac: { _ in false }, onDeath: {})
        try await gate.start()
        gate.letTransmit(mayTransmit)
        return (gate, port, inside, running)
    }

    private func pids(matching text: String) -> [Int32] {
        let ps = Process(), pipe = Pipe()
        ps.executableURL = URL(filePath: "/usr/bin/pgrep")
        ps.arguments = ["-f", "--", text]
        ps.standardOutput = pipe
        try? ps.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
    }

    // MARK: Hamlib's list

    @Test func everyModelIsRead() async throws {
        let desk = try await desk()
        #expect(desk.models.count > 290)
        #expect(Set(desk.models.map(\.id)).count == desk.models.count)
        #expect(desk.model?.name == "Dummy" && desk.model?.maker == "Hamlib")
        let icom = try #require(desk.models.first { $0.name == "IC-7300" })
        #expect(icom.maker == "Icom" && icom.id == 3073 && icom.status == "Stable")
        #expect(desk.models.filter { $0.matches("yaesu 991") }.map(\.name) == ["FT-991"])
        #expect(desk.models.allSatisfy { !$0.name.isEmpty && !$0.maker.isEmpty })
        #expect(await Self.engine.link(of: 1) == .nothing)
        #expect(await Self.engine.link(of: 2) == .network)
        #expect(await Self.engine.link(of: 1035).speeds == [4_800, 9_600, 19_200, 38_400])
    }

    // MARK: on this Mac

    @Test func aProgramOnThisMacTunesTheRadio() async throws {
        let desk = try await started()
        let caller = try RigCaller(port: desk.setup.port)
        #expect(try await away { try caller.ask("F 14074000") } == ["RPRT 0"])
        #expect(try await away { try caller.ask("f") } == ["14074000"])
        #expect(try await away { try caller.ask("\\set_mode USB 2400") } == ["RPRT 0"])
        #expect(try await away { try caller.ask("m", lines: 2) } == ["USB", "2400"])
        try await until("dial") { desk.dial == .init(frequency: 14_074_000, mode: "USB") }
        try await until("seen") { desk.traffic.clients == ["127.0.0.1"] }
        // Straight through, as with rigctld itself.
        #expect(try await away { try caller.ask("T 1") } == ["RPRT 0"])
        #expect(try await away { try caller.ask("t") } == ["1"])
        await desk.shutDown()
        #expect(desk.stage == .off && desk.dial == .init())
    }

    @Test func closedToTheNetworkUnlessAsked() async throws {
        let own = try #require(HomeNetwork.ownAddress(), "needs a network")
        let shut = try await started()
        let closed = shut.setup.port
        await #expect(throws: Listener.Closed.self) { try await self.away { try RigCaller(own, port: closed) } }
        shut.letTransmit(true)
        #expect(!shut.mayTransmit)
        await shut.shutDown()

        // No calling in from outside here: a firewall holds back what is not
        // signed, and the test program is not.
        let open = try await started(openToHome: true)
        open.letTransmit(true)
        #expect(open.mayTransmit)
        await open.shutDown()
        #expect(!open.mayTransmit)
        // By either address this Mac is this Mac.
        #expect(RigGate.isThisMac(IPv4Address(own)!) && RigGate.isThisMac(.loopback))
        #expect(!RigGate.isThisMac(IPv4Address("192.0.2.1")!))
    }

    @Test func aWebPageCannotKeyTheRadio() async throws {
        let desk = try await started()
        let port = desk.setup.port
        let page = try RigCaller(port: port)
        page.say("POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: text/plain\r\n\r\nT 1\nT 1\n")
        await #expect(throws: Listener.Closed.self) { try await self.away { try page.hear() } }
        let caller = try RigCaller(port: port)
        #expect(try await away { try caller.ask("t") } == ["0"])
        await desk.shutDown()
    }

    // MARK: from the network

    @Test func transmitCommandsStopAtTheGate() async throws {
        let (gate, port, inside, running) = try await gated()
        let direct = try RigCaller(port: inside)
        let caller = try RigCaller(port: port)
        #expect(try await away { try caller.ask("F  7074000") } == ["RPRT 0"])
        #expect(try await away { try caller.ask("M LSB 2400\r") } == ["RPRT 0"])
        #expect(try await away { try caller.ask("+f", lines: 3) } == ["get_freq:", "Frequency: 7074000", "RPRT 0"])
        #expect(try await away { try caller.ask("\\chk_vfo") } == ["0"])
        // Answers keep their order when a refusal is among them.
        #expect(try await away { try caller.ask("f\nT 1\nf", lines: 3) } == ["7074000", "RPRT -11", "7074000"])
        for order in ["\\set_ptt 1", "T 3", "+T 1", ";\\set_ptt 1", "b CQ", "\\send_morse CQ CQ", "\\send_voice_mem 1", "\\send_dtmf 1", "G TUNE", "U TUNER 1",
                      "U VOX 1", "U SEND_MORSE 1", "L RFPOWER 1", "\\set_powerstat 0", "w T1;", "W T1; 1", "\\send_raw ; T1;", "\\set_gpio 3 1", "* 1", "\\halt",
                      "\\set_conf rig_pathname /dev/null", "\\set_vfo_opt 1", "\\password x", "H 1", "A 1", "\\no_such_order 1 2"] {
            let answer = try await away { try caller.ask(order, lines: order.hasPrefix("+") ? 2 : 1) }
            #expect(answer.last?.contains("RPRT -11") == true, "\(order): \(answer)")
            #expect(try await away { try direct.ask("t") } == ["0"], "\(order)")
        }
        #expect(try await away { try caller.ask("T 0") } == ["RPRT 0"])
        #expect(gate.snapshot.refusedOrders == 27)
        await gate.stop()
        await running.stop()
    }

    /// Orders that lean on how rigctld takes missing words from the next line.
    @Test func nothingIsSmuggledPastTheGate() async throws {
        let (gate, port, inside, running) = try await gated()
        // The trick works on rigctld itself: this is what the gate is for.
        let direct = try RigCaller(port: inside)
        #expect(try await away { try direct.ask("\\set_freq x T\n1", lines: 2) } == ["RPRT -1", "RPRT 0"])
        #expect(try await away { try direct.ask("t") } == ["1"])
        #expect(try await away { try direct.ask("T 0") } == ["RPRT 0"])

        for trick in ["\\set_freq x T\n1\n", "F\nT 1\n", "M USB\nT 1\n", "FT 1\n", "f T 1\n", "L ? T 1\n", "L AF ?T 1\n", "#\rT 1\n", "\\set_ptt\n1\n",
                      "\\\n\\set_ptt 1\n", "+\n+T 1\n", "f\0\nT 1\n", "\u{e9}T 1\n", "*T 1\n", "\\set_ptt\t1\n", "G ?\nT 1\n", "\\set_mode \"USB T\" 1\n",
                      "GET / HTTP/1.1\r\n\r\nT 1\n", String(repeating: " ", count: 600) + "T 1\n", "F " + String(repeating: "1", count: 190) + "\nT 1\n"] {
            let caller = try RigCaller(port: port)
            caller.say(trick)
            try await Task.sleep(for: .milliseconds(60))
            #expect(try await away { try direct.ask("t") } == ["0"], "\(trick)")
        }
        await gate.stop()
        await running.stop()
    }

    /// Whatever comes out of the gate, the real rigctld must not be keyed by it.
    @Test func tenThousandRandomLinesNeverKeyIt() async throws {
        let (gate, _, inside, running) = try await gated()
        let pieces = ["T", "1", "0", "2", "F", "f", "M", "USB", "\\set_ptt", "\\set_freq", "\\set_mode", "\\set_split_freq_mode", "b", "\\send_morse", "?", "+", ";", "|", ",",
                      "#", "\\", "14074000", "L", "l", "G", "TUNE", "TOGGLE", "U", "TUNER", "V", "VFOA", "S", "\\set_vfo_opt", "K", "2", "4", "y", "Y", "-1", ".5", "\"", "x"]
        var random = SystemRandomNumberGenerator(), passed = 0
        for _ in 0 ..< 100 {
            var sent = ""
            for _ in 0 ..< 100 {
                var orders = RigOrders()
                let line = (0 ..< Int.random(in: 1 ... 6)).map { _ in pieces.randomElement(using: &random)! + ["", " ", " ", " ", "\n"].randomElement(using: &random)! }.joined()
                for case .pass(let order) in orders.read(Data((line + "\n").utf8), mayTransmit: false) ?? [] {
                    sent += order
                    passed += 1
                }
            }
            let caller = try RigCaller(port: inside), text = sent + "+\\get_ptt\n"
            // The last answer is the one asked for; the others are read on the way.
            let keyed = try await away {
                caller.say(text)
                while true {
                    let line = try caller.hear()[0]
                    if line.hasPrefix("PTT: ") { return line }
                }
            }
            #expect(keyed == "PTT: 0", "\(sent)")
        }
        #expect(passed > 300)
        await gate.stop()
        await running.stop()
    }

    @Test func theKeyIsLetGo() async throws {
        let (gate, port, inside, running) = try await gated(mayTransmit: true)
        let direct = try RigCaller(port: inside)
        func key() async throws -> RigCaller {
            let caller = try RigCaller(port: port)
            #expect(try await away { try caller.ask("T 1") } == ["RPRT 0"])
            #expect(try await away { try direct.ask("t") } == ["1"])
            return caller
        }
        // The program goes away, or its network does.
        var caller: RigCaller? = try await key()
        caller = nil
        try await until("let go") { try direct.ask("t") == ["0"] }
        // The permission is taken back.
        caller = try await key()
        gate.letTransmit(false)
        try await until("let go") { try direct.ask("t") == ["0"] }
        let held = caller!
        await #expect(throws: Listener.Closed.self) { try await self.away { try held.ask("f") } }
        let another = try RigCaller(port: port)
        #expect(try await away { try another.ask("T 1") } == ["RPRT -11"])
        // The app stops.
        gate.letTransmit(true)
        caller = try await key()
        await gate.stop()
        #expect(try await away { try direct.ask("t") } == ["0"])
        await running.stop()
        _ = caller
    }

    @Test func strangersAreTurnedAway() async throws {
        let port = BridgeTests.freePort()
        let gate = RigGate(port: port, engine: BridgeTests.freePort(), openToHome: true, admits: { _ in false }, onDeath: {})
        try await gate.start()
        let caller = try RigCaller(port: port)
        await #expect(throws: Listener.Closed.self) { try await self.away { try caller.ask("f") } }
        #expect(gate.snapshot.refusedStranger == "127.0.0.1" && gate.snapshot.clients.isEmpty)
        await gate.stop()
        for (address, inside) in [("192.168.1.9", true), ("10.0.0.1", true), ("172.31.0.1", true), ("169.254.3.4", true), ("172.32.0.1", false), ("100.64.0.1", false),
                                  ("8.8.8.8", false), ("192.169.0.1", false)] {
            #expect(HomeNetwork.contains(IPv4Address(address)!) == inside)
        }
    }

    // MARK: coming and going

    @Test func rigctldGoesWithTheApp() async throws {
        let desk = try await started()
        let mark = "^\(Self.engine.rigctld.path) -m 1 "
        #expect(pids(matching: mark).count == 1)
        await desk.shutDown()
        #expect(pids(matching: mark).isEmpty)
        // Same port again, at once.
        for _ in 0 ..< 3 {
            desk.turn(on: true)
            try await until("again") { desk.stage == .ready }
            await desk.shutDown()
        }

        // An owner killed on the spot: the shell stands for the app, and
        // `sleep` holds the pipe as the app does.
        let port = BridgeTests.freePort()
        let owner = Process()
        owner.executableURL = URL(filePath: "/bin/sh")
        owner.arguments = ["-c", "sleep 987 | \"$0\" \"$1\" -m 1 -T 127.0.0.1 -t \(port)", Self.engine.keeper.path, Self.engine.rigctld.path]
        try owner.run()
        try await until("up") { (try? RigCaller(port: port)) != nil }
        for pid in pids(matching: "^sleep 987$") { kill(pid, SIGKILL) }
        try await until("gone", within: .seconds(4)) { self.pids(matching: "-t \(port)$").isEmpty }
    }

    @Test func aKilledKeeperLeavesNothingBehind() async throws {
        let desk = try await started()
        for pid in pids(matching: "^\(Self.engine.keeper.path) ") { kill(pid, SIGKILL) }
        try await until("noticed") { desk.stage == .blocked(.engineStopped) }
        #expect(!desk.isOn)
        try await until("gone") { self.pids(matching: "^\(Self.engine.rigctld.path) -m 1 ").isEmpty }
        desk.turn(on: true)
        try await until("again") { desk.stage == .ready }
        // A program on this Mac may tell rigctld to stop.
        try RigCaller(port: desk.setup.port).say("\\halt\n")
        try await until("halted") { desk.stage == .blocked(.engineStopped) }
        await desk.shutDown()
    }

    @Test func portTakenBySomeoneElse() async throws {
        let first = try await started()
        let second = try await desk()
        second.change { $0.port = first.setup.port }
        second.turn(on: true)
        try await until("in use") { second.stage == .blocked(.portInUse) }
        #expect(!second.isOn)
        await first.shutDown()

        // Another rigctld lets others sit on its port without a word.
        let other = try Self.engine.run(RigEngine.arguments(model: 1, device: nil, speed: nil, port: second.setup.port), ended: {})
        try await until("up") { (try? RigCaller(port: second.setup.port)) != nil }
        second.turn(on: true)
        try await until("in use") { !second.isOn && second.stage == .blocked(.portInUse) }
        await other.stop()
        second.turn(on: true)
        try await until("free") { second.stage == .ready }
        await second.shutDown()
    }

    /// Two in a row: a NET rigctl radio is another rigctld somewhere else.
    @Test func aRadioOnTheNetwork() async throws {
        let far = try await started()
        let near = try await started(2, device: "127.0.0.1:\(far.setup.port)")
        let caller = try RigCaller(port: near.setup.port)
        #expect(try await away { try caller.ask("F 21074000") } == ["RPRT 0"])
        try await until("there") { far.dial.frequency == 21_074_000 }
        await near.shutDown()
        await far.shutDown()
    }

    @Test func aRadioThatIsNotThere() async throws {
        let desk = try await desk(2, device: "127.0.0.1:\(BridgeTests.freePort())")
        desk.turn(on: true)
        try await until("silent", within: .seconds(50)) { desk.stage == .silent }
        await desk.shutDown()
        #expect(desk.stage == .off)
    }

    // MARK: arguments

    @Test func argumentsNeverMeetAShell() async throws {
        let trace = FileManager.default.temporaryDirectory.appending(path: "etere-shell-\(getpid())").path
        let nasty = "$(touch \(trace)); touch \(trace) `touch \(trace)` & \"' -m 2"
        let port = BridgeTests.freePort()
        #expect(RigEngine.arguments(model: 1, device: nasty, speed: 9_600, port: port) ==
            ["-m", "1", "-T", "127.0.0.1", "-t", String(port), "-r", nasty, "-s", "9600"])
        let running = try Self.engine.run(RigEngine.arguments(model: 1, device: nasty, speed: nil, port: port), ended: {})
        try await until("up") { (try? RigCaller(port: port)) != nil }
        let caller = try RigCaller(port: port)
        #expect(try await away { try caller.ask("\\get_info") } == ["Nothing much (dummy)"])
        await running.stop()
        #expect(!FileManager.default.fileExists(atPath: trace))

        let desk = try await desk(2)
        for (device, good) in [("", true), ("192.168.1.20:4532", true), ("shack.local", true), (nasty, false), ("-L", false), ("a b", false), ("host:99999999", false)] {
            desk.change { $0.device = device }
            #expect(desk.canStart == good, "\(device)")
        }
        desk.choose(model: 3073)
        try await until("serial") { desk.link != nil }
        desk.change { $0.device = "/etc/passwd" }
        #expect(!desk.canStart)
    }
}
