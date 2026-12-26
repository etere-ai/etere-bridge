// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

/// The English text is the key; the translations live in App/*.lproj.
func tr(_ key: String, _ values: any CVarArg...) -> String {
    String(format: Bundle.main.localizedString(forKey: key, value: nil, table: nil), locale: .current, arguments: values)
}
