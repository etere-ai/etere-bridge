// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import SwiftUI

public struct BridgeMenu: View {
    private let bridge: Bridge
    private let openWindow: () -> Void

    public init(bridge: Bridge, openWindow: @escaping () -> Void) {
        self.bridge = bridge
        self.openWindow = openWindow
    }

    public var body: some View {
        Text(bridge.stage.headline)
        if let client = bridge.telemetry.client {
            Text(tr("Listening: %@", client))
        }
        Divider()
        Button(bridge.isOn ? tr("Stop") : tr("Start")) { bridge.turn(on: !bridge.isOn) }
        Button(tr("Open window"), action: openWindow)
        Divider()
        Button(tr("Quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
