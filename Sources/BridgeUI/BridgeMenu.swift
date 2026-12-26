// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import SwiftUI

public struct BridgeMenu: View {
    private let bridge: Bridge
    private let desk: RigDesk
    private let openWindow: () -> Void

    public init(bridge: Bridge, desk: RigDesk, openWindow: @escaping () -> Void) {
        self.bridge = bridge
        self.desk = desk
        self.openWindow = openWindow
    }

    public var body: some View {
        Text(tr("USB receiver: %@", bridge.stage.headline))
        if let client = bridge.telemetry.client {
            Text(tr("Listening: %@", client))
        }
        Button(bridge.isOn ? tr("Stop") : tr("Start")) { bridge.turn(on: !bridge.isOn) }
        Divider()
        Text(tr("Your radio: %@", desk.stage.headline))
        Button(desk.isOn ? tr("Stop") : tr("Start")) { desk.turn(on: !desk.isOn) }.disabled(!desk.isOn && !desk.canStart)
        Divider()
        Button(tr("Open window"), action: openWindow)
        Divider()
        Button(tr("Quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
