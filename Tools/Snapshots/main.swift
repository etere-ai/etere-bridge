// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import SwiftUI
import SimulatedReceiver
@testable import BridgeUI

/// Draws the panel in its various states without ever showing a window, and
/// writes the pictures in the folder given as first argument.
@MainActor func snapshot(_ name: String, _ view: some View, dark: Bool = false) throws {
    let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: .now + 0.3)
    let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: picture)
    let folder = URL(filePath: CommandLine.arguments[1])
    try picture.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name + ".png"))
}

/// Calls in like a program would, and never reads: enough to fill the panel.
func call(port: UInt16, saying words: [UInt8]) -> Int32 {
    let line = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = connect(line, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    send(line, words, words.count, 0)
    return line
}

// See scripts/try-crash.sh.
if CommandLine.arguments[1] == "--crash" { fatalError("A crash made on purpose in \(CommandLine.arguments[2])") }
if CommandLine.arguments[1] == "--reports" {
    let since = Date(timeIntervalSince1970: Double(CommandLine.arguments[2])!)
    let logs = URL.libraryDirectory.appending(path: "Logs/DiagnosticReports")
    for report in CrashReport.written(after: since, in: logs, secrets: [NSUserName(), NSFullUserName()]) { print(report.signature, report.text, "", separator: "\n") }
    exit(0)
}

NSApplication.shared.setActivationPolicy(.prohibited)
/// Looks in a folder with nothing in it, and has nowhere to send to.
let nowhere = URL(string: "http://127.0.0.1:9/")!
let quiet = ReportDesk(folder: URL(filePath: "/var/empty"), endpoint: nowhere, memory: UserDefaults(suiteName: "nothing")!)
let login = LoginItem()
UserDefaults.standard.set("receiver", forKey: "showing")
let folder = URL(filePath: CommandLine.arguments[2])
var atTheRadio = RigDesk.Setup()
atTheRadio.model = 1
atTheRadio.port = 24_532
let desk = RigDesk(engine: RigEngine(folder: folder), setup: atTheRadio)
while desk.link == nil { try await Task.sleep(for: .milliseconds(50)) }

let empty = SimulatedPort()
let off = Bridge(sources: [.rtlSDR: empty], changes: empty.changes, port: 21_234, advertised: false)
try await Task.sleep(for: .milliseconds(200))
try snapshot("off", BridgePanel(bridge: off, desk: desk, reports: quiet, login: login))
off.turn(on: true)
try await Task.sleep(for: .milliseconds(300))
try snapshot("waiting", BridgePanel(bridge: off, desk: desk, reports: quiet, login: login))

empty.plug()
try await Task.sleep(for: .milliseconds(700))
let line = call(port: 21_234, saying: withUnsafeBytes(of: UInt32(100_100_000).bigEndian) { [1] + Array($0) })
off.setBiasTee(true)
try await Task.sleep(for: .milliseconds(2_500))
try snapshot("listening", BridgePanel(bridge: off, desk: desk, reports: quiet, login: login))
try snapshot("listening-dark", BridgePanel(bridge: off, desk: desk, reports: quiet, login: login), dark: true)
close(line)

let hf = SimulatedPort(.airspyHF)
hf.plug("Airspy HF+", serial: "3B52EB5DAC35398D")
let wide = Bridge(sources: [.airspyHF: hf], changes: hf.changes, port: 21_235, advertised: false)
wide.turn(on: true)
try await Task.sleep(for: .milliseconds(500))
try snapshot("hf-plus", BridgePanel(bridge: wide, desk: desk, reports: quiet, login: login))

let mini = SimulatedPort(.airspyMini)
mini.plug("Airspy Mini / R2", serial: "0123456789ABCDEF")
let vhf = Bridge(sources: [.airspyMini: mini], changes: mini.changes, port: 21_236, advertised: false)
vhf.turn(on: true)
try await Task.sleep(for: .milliseconds(500))
try snapshot("airspy-mini", BridgePanel(bridge: vhf, desk: desk, reports: quiet, login: login))

let clash = Bridge(sources: [.airspyHF: hf], changes: AsyncStream { _ in }, port: 21_235, advertised: false)
clash.turn(on: true)
try await Task.sleep(for: .milliseconds(500))
try snapshot("port-in-use", BridgePanel(bridge: clash, desk: desk, reports: quiet, login: login))
try snapshot("credits", Credits())

let asking = ReportDesk(folder: URL(filePath: "/var/empty"), endpoint: nowhere, memory: UserDefaults(suiteName: "nothing")!)
asking.offerDiagnostics(clash, desk)
try snapshot("report", BridgePanel(bridge: clash, desk: desk, reports: asking, login: login))
try snapshot("report-text", ReportText(text: asking.letter!.report))
await asking.send()
try snapshot("report-failed", BridgePanel(bridge: clash, desk: desk, reports: asking, login: login))
UserDefaults.standard.set("radio", forKey: "showing")
let icom = RigDesk(engine: RigEngine(folder: folder), setup: { var s = RigDesk.Setup(); s.model = 3073; return s }())
while icom.link == nil { try await Task.sleep(for: .milliseconds(50)) }
try snapshot("radio-off", BridgePanel(bridge: vhf, desk: icom, reports: quiet, login: login))
try snapshot("radio-models", ModelList(models: icom.models, search: "icom ic-7") { _ in })
desk.change { $0.openToHome = true }
desk.turn(on: true)
while desk.stage != .ready { try await Task.sleep(for: .milliseconds(100)) }
let program = call(port: 24_532, saying: Array("F 14074000\nM USB 2400\n".utf8))
try await Task.sleep(for: .seconds(3))
try snapshot("radio-on", BridgePanel(bridge: vhf, desk: desk, reports: quiet, login: login))
try snapshot("radio-on-dark", BridgePanel(bridge: vhf, desk: desk, reports: quiet, login: login), dark: true)
// Time to kill this program and see what becomes of rigctld.
if CommandLine.arguments.contains("--hold") { try await Task.sleep(for: .seconds(600)) }
close(program)
await desk.shutDown()
await vhf.shutDown()
await off.shutDown()
await wide.shutDown()
exit(0)
