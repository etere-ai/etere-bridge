// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import BridgeCore
import Foundation
import SimulatedReceiver
import Testing
@testable import BridgeUI

@MainActor @Suite struct DiagnosticsTests {
    @Test func saysWhatHappenedAndNotWhoYouAre() async throws {
        let port = SimulatedPort()
        port.refuse(with: .busy)
        port.plug("RTLSDRBlog Blog V4", serial: "SERIAL77")
        let bridge = Bridge(sources: [.rtlSDR: port], changes: port.changes, port: BridgeTests.freePort(), advertised: false,
                            retry: .milliseconds(100))
        bridge.turn(on: true)
        while bridge.stage != .blocked(.receiverBusy) { try await Task.sleep(for: .milliseconds(20)) }
        port.refuse(with: nil)
        while bridge.stage != .ready { try await Task.sleep(for: .milliseconds(20)) }

        var setup = RigDesk.Setup()
        setup.model = 3073
        setup.device = "/dev/cu.usbserial-SERIAL88"
        let desk = RigDesk(engine: RigTests.engine, setup: setup)
        while desk.link == nil { try await Task.sleep(for: .milliseconds(20)) }
        let text = Diagnostics.text(for: bridge, desk)
        #expect(text.contains("RTLSDRBlog Blog V4, tuner R828D"))
        #expect(text.contains("macOS") && text.contains("lost: 0"))
        #expect(text.components(separatedBy: "receiverBusy").count == 2)
        #expect(text.contains("Radio: Icom IC-7300 (3073, Stable), default speed"))
        #expect(!text.contains("SERIAL77") && !text.contains("SERIAL88"))
        #expect(!text.contains(/\d+\.\d+\.\d+\.\d+/))
        #expect(!text.contains(NSUserName()) && !text.contains(ProcessInfo.processInfo.hostName))
        await bridge.shutDown()
    }
}
