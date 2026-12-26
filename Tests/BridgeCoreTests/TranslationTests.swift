// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation
import Testing

@Suite struct TranslationTests {
    private let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func everyPhraseIsInItalian() throws {
        let table = try #require(NSDictionary(contentsOf: root.appending(path: "App/it.lproj/Localizable.strings")) as? [String: String])
        let folder = root.appending(path: "Sources/BridgeUI")
        var used = Set<String>()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: /tr\("([^"]+)"/) { used.insert(String(match.1)) }
        }
        #expect(used.count > 30)
        #expect(used == Set(table.keys))
        for (english, italian) in table {
            #expect(english.components(separatedBy: "%@").count == italian.components(separatedBy: "%@").count, "\(english)")
            #expect(!italian.contains(/[\u{2013}\u{2014}]/) && !english.contains(/[\u{2013}\u{2014}]/))
        }
    }
}
