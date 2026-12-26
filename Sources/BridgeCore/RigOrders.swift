// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Andrea Piani

import Foundation

/// What a program on the home network may say to rigctld.
///
/// rigctld reads its orders as one stream of words, line ends included, and an
/// order that is short of a word takes the next one: "\set_freq x T" and then
/// "1" keys the transmitter. So nothing is passed on as it came. Each order is
/// understood here, by the same table rigctld uses, and written again with
/// exactly the words it takes, one to a line.
struct RigOrders {
    enum Order: Equatable {
        case pass(String)
        /// Goes on as an order rigctld itself turns down, so that the answer
        /// comes in its place among the others.
        case refused(name: String, instead: String)
        case goodbye
    }

    enum Rule {
        case anyone
        /// It transmits, or decides how: only with the permission of the person at the Mac.
        case licensed
        /// Open to anyone for these first words, licensed for the others.
        case receiving(Set<String>)
        /// The rest of the line is a text.
        case licensedText
    }

    struct Entry {
        let short: Character?
        let name: String
        let words: Int
        let rule: Rule

        init(_ short: Character?, _ name: String, _ words: Int, _ rule: Rule = .anyone) {
            self.short = short
            self.name = name
            self.words = words
            self.rule = rule
        }
    }

    /// Hamlib 4.7.2, tests/rigctl_parse.c. What is not here is always turned
    /// down: raw commands, configuration, passwords, memories written whole,
    /// `halt`, and `set_vfo_opt`, which changes how many words orders have.
    static let table: [Entry] = [
        Entry("f", "get_freq", 0), Entry("F", "set_freq", 1), Entry("m", "get_mode", 0), Entry("M", "set_mode", 2),
        Entry("v", "get_vfo", 0), Entry("V", "set_vfo", 1), Entry("n", "get_ts", 0), Entry("N", "set_ts", 1),
        Entry("i", "get_split_freq", 0), Entry("I", "set_split_freq", 1), Entry("x", "get_split_mode", 0), Entry("X", "set_split_mode", 2),
        Entry("k", "get_split_freq_mode", 0), Entry("K", "set_split_freq_mode", 3), Entry("s", "get_split_vfo", 0), Entry("S", "set_split_vfo", 2),
        Entry("j", "get_rit", 0), Entry("J", "set_rit", 1), Entry("z", "get_xit", 0), Entry("Z", "set_xit", 1),
        Entry("l", "get_level", 1), Entry("L", "set_level", 2, .receiving(["AF", "RF", "SQL", "PREAMP", "ATT", "IF", "APF", "NR", "NB", "AGC", "BAL",
                                                                          "PBT_IN", "PBT_OUT", "CWPITCH", "NOTCHF", "NOTCHF_RAW", "SLOPE_LOW", "SLOPE_HIGH", "?"])),
        Entry("u", "get_func", 1), Entry("U", "set_func", 2, .receiving(["FAGC", "NB", "NB2", "NR", "ANF", "ANL", "APF", "MN", "RF", "AIP", "SQL", "TSQL", "CSQL",
                                                                        "DSQL", "ABM", "AFC", "AFLT", "BC", "BC2", "MBC", "MUTE", "RIT", "LOCK", "SCOPE", "?"])),
        Entry("p", "get_parm", 1), Entry("P", "set_parm", 2, .licensed),
        Entry("G", "vfo_op", 1, .receiving(["CPY", "XCHG", "TO_VFO", "UP", "DOWN", "BAND_UP", "BAND_DOWN", "LEFT", "RIGHT", "TOGGLE", "?"])),
        Entry("g", "scan", 2), Entry("a", "get_trn", 0), Entry("e", "get_mem", 0), Entry("E", "set_mem", 1), Entry("B", "set_bank", 1),
        Entry("r", "get_rptr_shift", 0), Entry("R", "set_rptr_shift", 1, .licensed), Entry("o", "get_rptr_offs", 0), Entry("O", "set_rptr_offs", 1, .licensed),
        Entry("c", "get_ctcss_tone", 0), Entry("C", "set_ctcss_tone", 1, .licensed), Entry("d", "get_dcs_code", 0), Entry("D", "set_dcs_code", 1, .licensed),
        Entry(nil, "get_ctcss_sql", 0), Entry(nil, "set_ctcss_sql", 1), Entry(nil, "get_dcs_sql", 0), Entry(nil, "set_dcs_sql", 1),
        Entry("y", "get_ant", 1), Entry("Y", "set_ant", 2),
        // Letting go of the key is never refused.
        Entry("t", "get_ptt", 0), Entry("T", "set_ptt", 1, .receiving(["0"])), Entry(nil, "get_dcd", 0),
        Entry("b", "send_morse", 1, .licensedText), Entry(nil, "stop_morse", 0), Entry(nil, "wait_morse", 0, .licensed),
        Entry(nil, "send_voice_mem", 1, .licensed), Entry(nil, "stop_voice_mem", 0), Entry(nil, "send_dtmf", 1, .licensed),
        Entry(nil, "get_powerstat", 0), Entry(nil, "set_powerstat", 1, .licensed),
        Entry("2", "power2mW", 3), Entry("4", "mW2power", 3), Entry("1", "dump_caps", 0), Entry("3", "dump_conf", 0), Entry(nil, "dump_state", 0),
        Entry("_", "get_info", 0), Entry(nil, "get_rig_info", 0), Entry(nil, "get_vfo_info", 1), Entry(nil, "get_vfo_list", 0), Entry(nil, "get_modes", 0),
        Entry(nil, "get_mode_bandwidths", 1), Entry(nil, "get_clock", 0), Entry(nil, "get_lock_mode", 0), Entry(nil, "chk_vfo", 0),
        Entry(nil, "client_version", 1), Entry(nil, "hamlib_version", 0),
    ]
    private static let byName = Dictionary(uniqueKeysWithValues: table.map { ($0.name, $0) })
    private static let byLetter = Dictionary(uniqueKeysWithValues: table.compactMap { entry in entry.short.map { ($0, entry) } })
    private static let letters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    private static let wordLetters = letters.union(CharacterSet(charactersIn: "_.,+-/:"))
    private static let longestLine = 200

    private var rest = Data()

    /// Nil when this is not a program that speaks to rigctld: a web page sent
    /// here by a browser, for one. There is no going on after that.
    mutating func read(_ data: Data, mayTransmit: Bool) -> [Order]? {
        rest.append(data)
        var orders: [Order] = []
        while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
            let line = rest[..<end]
            rest = Data(rest[(end + 1)...])
            guard line.count <= Self.longestLine, let understood = Self.orders(in: line, mayTransmit: mayTransmit) else { return nil }
            orders += understood
            if understood.last == .goodbye { return orders }
        }
        return rest.count <= Self.longestLine ? orders : nil
    }

    private static func orders(in line: Data, mayTransmit: Bool) -> [Order]? {
        guard line.allSatisfy({ (32 ... 126).contains($0) || $0 == 9 }) else { return nil }
        var words = String(decoding: line, as: UTF8.self).split { $0 == " " || $0 == "\t" }[...]
        var orders: [Order] = []
        while var word = words.popFirst() {
            if word.first == "#" { return orders }
            // Asks for the longer answers, with this character between their parts.
            var prefix = ""
            if let first = word.first, "+;|,".contains(first) {
                prefix = String(first)
                word = word.dropFirst()
            }
            if word == "q" || word == "Q" { return orders + [.goodbye] }
            let entry: Entry?
            if word.first == "\\" {
                let name = word.dropFirst()
                guard !name.isEmpty, name.unicodeScalars.allSatisfy({ letters.contains($0) || $0 == "_" }) else { return nil }
                entry = byName[String(name)]
            } else {
                guard word.count == 1 else { return nil }
                entry = byLetter[word.first!]
            }
            func refused(_ name: String) -> Order { .refused(name: name, instead: prefix + "\\set_func REFUSED 0\n") }
            // How many words belong to it is not known: the line ends here.
            guard let entry else { return orders + [refused(String(word.drop { $0 == "\\" }))] }

            if case .licensedText = entry.rule {
                let text = words.joined(separator: " ")
                return orders + [mayTransmit && !text.isEmpty ? .pass("\(prefix)\\\(entry.name) \(text)\n") : refused(entry.name)]
            }
            // A question mark asks what the choices are, and stands alone.
            let count = words.first == "?" ? min(1, entry.words) : entry.words
            let own = words.prefix(count)
            guard own.count == count, own.allSatisfy({ $0 == "?" || $0.unicodeScalars.allSatisfy(wordLetters.contains) }) else { return nil }
            words = words.dropFirst(count)
            let allowed = switch entry.rule {
            case .anyone: true
            case .licensed, .licensedText: mayTransmit
            case .receiving(let choices): mayTransmit || choices.contains(String(own.first ?? ""))
            }
            orders.append(allowed ? .pass(([prefix + "\\" + entry.name] + own.map(String.init)).joined(separator: " ") + "\n") : refused(entry.name))
        }
        return orders
    }
}
