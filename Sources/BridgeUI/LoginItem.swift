// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Observation
import ServiceManagement

@MainActor @Observable
public final class LoginItem {
    public private(set) var isOn = false
    public private(set) var needsApproval = false

    public init() { refresh() }

    public func turn(on: Bool) {
        // A refusal shows in the status, read again right below.
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        refresh()
    }

    private func refresh() {
        let status = SMAppService.mainApp.status
        isOn = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }
}
