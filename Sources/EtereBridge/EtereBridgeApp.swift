// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import AppKit
import BridgeCore
import BridgeUI
import SwiftUI

@main
struct EtereBridgeApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("Etere Bridge", systemImage: delegate.bridge.telemetry.client == nil
            ? "antenna.radiowaves.left.and.right.slash" : "antenna.radiowaves.left.and.right") {
            BridgeMenu(bridge: delegate.bridge, desk: delegate.desk) { delegate.showWindow() }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum Key {
        static let wasOn = "wasOn", port = "port", radio = "radio", radioWasOn = "radioWasOn"
    }

    let bridge: Bridge
    let desk: RigDesk
    private let reports = ReportDesk()
    private let login = LoginItem()
    private var window: NSWindow?
    /// Keeps the Mac awake, and this app at full speed, while somebody listens.
    private var activity: (any NSObjectProtocol)?
    /// The same for the radio, but the Mac may still go to sleep.
    private var radioActivity: (any NSObjectProtocol)?

    override init() {
        let port = UInt16(exactly: UserDefaults.standard.integer(forKey: Key.port)) ?? 0
        bridge = Bridge(sources: [.rtlSDR: RTLStickSource(), .airspyHF: HFPlusSource(), .airspyMini: AirspyMiniSource()],
                        changes: USBWatcher.changes(), port: port > 0 ? port : 1234)
        let radio = UserDefaults.standard.data(forKey: Key.radio).flatMap { try? JSONDecoder().decode(RigDesk.Setup.self, from: $0) }
        desk = RigDesk(setup: radio ?? .init(), changes: USBWatcher.changes())
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if UserDefaults.standard.bool(forKey: Key.wasOn) { bridge.turn(on: true) }
        if UserDefaults.standard.bool(forKey: Key.radioWasOn) { desk.turnOnWhenKnown() }
        remember()
        followClient()
        followRadio()
        Task {
            await reports.look(bridge, desk)
            // macOS takes a few seconds to write one, and people reopen at once.
            try? await Task.sleep(for: .seconds(20))
            await reports.look(bridge, desk)
        }
        // At login it goes straight to the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        if !atLogin { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    /// Waits for the receiver to be closed: quitting halfway would leave power
    /// on the antenna socket until the stick is unplugged.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let wasOn = bridge.isOn, radioWasOn = desk.isOn
        Task {
            async let radio: Void = desk.shutDown()
            await bridge.shutDown()
            await radio
            UserDefaults.standard.set(wasOn, forKey: Key.wasOn)
            UserDefaults.standard.set(radioWasOn, forKey: Key.radioWasOn)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func showWindow() {
        if window == nil {
            let content = NSHostingController(rootView: BridgePanel(bridge: bridge, desk: desk, reports: reports, login: login))
            content.sizingOptions = .preferredContentSize
            let window = NSWindow(contentViewController: content)
            window.title = "Etere Bridge"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func remember() {
        withObservationTracking {
            UserDefaults.standard.set(bridge.isOn, forKey: Key.wasOn)
            UserDefaults.standard.set(Int(bridge.port), forKey: Key.port)
            UserDefaults.standard.set(desk.isOn, forKey: Key.radioWasOn)
            UserDefaults.standard.set(try? JSONEncoder().encode(desk.setup), forKey: Key.radio)
        } onChange: { [weak self] in
            Task { @MainActor in self?.remember() }
        }
    }

    private func followRadio() {
        let someone = withObservationTracking { !desk.traffic.clients.isEmpty } onChange: { [weak self] in
            Task { @MainActor in self?.followRadio() }
        }
        if someone, radioActivity == nil {
            radioActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Passing orders to the radio")
        } else if !someone, let radioActivity {
            ProcessInfo.processInfo.endActivity(radioActivity)
            self.radioActivity = nil
        }
    }

    private func followClient() {
        let someone = withObservationTracking { bridge.telemetry.client != nil } onChange: { [weak self] in
            Task { @MainActor in self?.followClient() }
        }
        if someone, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Sending samples")
        } else if !someone, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}
