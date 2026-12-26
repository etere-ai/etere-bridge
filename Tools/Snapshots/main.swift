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
func call(port: UInt16, frequency: UInt32) -> Int32 {
    let line = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = connect(line, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    let order = withUnsafeBytes(of: frequency.bigEndian) { [1] + Array($0) }
    send(line, order, order.count, 0)
    return line
}

NSApplication.shared.setActivationPolicy(.prohibited)
let login = LoginItem()

let empty = SimulatedPort()
let off = Bridge(sources: [.rtlSDR: empty], changes: empty.changes, port: 21_234, advertised: false)
try await Task.sleep(for: .milliseconds(200))
try snapshot("off", BridgePanel(bridge: off, login: login))
off.turn(on: true)
try await Task.sleep(for: .milliseconds(300))
try snapshot("waiting", BridgePanel(bridge: off, login: login))

empty.plug()
try await Task.sleep(for: .milliseconds(700))
let line = call(port: 21_234, frequency: 100_100_000)
off.setBiasTee(true)
try await Task.sleep(for: .milliseconds(2_500))
try snapshot("listening", BridgePanel(bridge: off, login: login))
try snapshot("listening-dark", BridgePanel(bridge: off, login: login), dark: true)
close(line)

let hf = SimulatedPort(.airspyHF)
hf.plug("Airspy HF+", serial: "3B52EB5DAC35398D")
let wide = Bridge(sources: [.airspyHF: hf], changes: hf.changes, port: 21_235, advertised: false)
wide.turn(on: true)
try await Task.sleep(for: .milliseconds(500))
try snapshot("hf-plus", BridgePanel(bridge: wide, login: login))

let clash = Bridge(sources: [.airspyHF: hf], changes: AsyncStream { _ in }, port: 21_235, advertised: false)
clash.turn(on: true)
try await Task.sleep(for: .milliseconds(500))
try snapshot("port-in-use", BridgePanel(bridge: clash, login: login))
try snapshot("credits", Credits())
await off.shutDown()
await wide.shutDown()
exit(0)
