import Foundation

enum EmvMetadataParser {
    static func selectedAid(_ command: [UInt8]) -> [UInt8]? {
        guard command.count >= 5, command[1] == 0xa4, command[2] == 0x04 else { return nil }
        let length = Int(command[4])
        guard length >= 5, length <= 16, command.count >= 5 + length else { return nil }
        return Array(command[5..<(5 + length)])
    }

    static func isDirectory(_ aid: [UInt8]) -> Bool {
        aid == [0x32, 0x50, 0x41, 0x59, 0x2e, 0x53, 0x59, 0x53, 0x2e, 0x44, 0x44, 0x46, 0x30, 0x31] ||
            aid == [0x31, 0x50, 0x41, 0x59, 0x2e, 0x53, 0x59, 0x53, 0x2e, 0x44, 0x44, 0x46, 0x30, 0x31]
    }

    static func isApplicationSelect(_ command: [UInt8]) -> Bool {
        if let aid = selectedAid(command) { return !isDirectory(aid) }
        return false
    }

    static func isDirectorySelect(_ command: [UInt8]) -> Bool {
        if let aid = selectedAid(command) { return isDirectory(aid) }
        return false
    }

    static func isSuccess(_ response: [UInt8]) -> Bool {
        response.count >= 2 && response[response.count - 2] == 0x90 && response.last == 0
    }

    static func parse(_ command: [UInt8], _ response: [UInt8]) -> CardMetadata? {
        guard command.count >= 2, [0xa4, 0xa8, 0xb2].contains(command[1]) else { return nil }
        guard response.count >= 2, response[response.count - 2] == 0x90, response.last == 0x00 else { return nil }
        let end = response.count - 2
        let selectAid = selectedAid(command)
        let isApplicationSelect = selectAid != nil && !isDirectory(selectAid!)
        let isDirectorySelect = selectAid != nil && isDirectory(selectAid!)
        if command[1] == 0xa4 && selectAid == nil { return nil }

        var networks = Set<CardNetwork>()
        var sharedMastercardRid = false
        func addAid(_ bytes: [UInt8], _ start: Int, _ end: Int) {
            if let network = networkFromAid(bytes, start, end) { networks.insert(network) }
            if hasMastercardRid(bytes, start, end) { sharedMastercardRid = true }
        }
        if isApplicationSelect, let selectAid { addAid(selectAid, 0, selectAid.count) }
        if end == 0 {
            if networks.count == 1 { return CardMetadata(network: networks.first!) }
            return nil
        }
        var maskedPan: String?
        var panNetwork: CardNetwork?
        var label: String?
        var preferredLabel: String?
        var nodes = 0
        var directoryEntries = 0
        var directoryNetwork: CardNetwork?
        var directoryLabel: String?

        final class DirectoryEntry {
            var networks = Set<CardNetwork>()
            var sharedMastercardRid = false
            var label: String?
        }

        func parseRange(_ start: Int, _ limit: Int, _ depth: Int, _ entry: DirectoryEntry?) -> Bool {
            if depth > 8 { return false }
            var pos = start
            while pos < limit {
                nodes += 1
                if nodes > 256 { return false }
                let first = Int(response[pos]); pos += 1
                if first == 0 || first == 0xff { continue }
                var tag = first
                if first & 0x1f == 0x1f {
                    var count = 0
                    var b = 0
                    repeat {
                        if pos >= limit || count > 2 { return false }
                        count += 1
                        b = Int(response[pos]); pos += 1
                        if count == 1 && b & 0x7f == 0 { return false }
                        tag = (tag << 8) | b
                    } while b & 0x80 != 0
                }
                if pos >= limit { return false }
                let lengthByte = Int(response[pos]); pos += 1
                let length: Int
                if lengthByte & 0x80 == 0 {
                    length = lengthByte
                } else {
                    let count = lengthByte & 0x7f
                    guard count >= 1, count <= 2, pos + count <= limit else { return false }
                    var n = 0
                    for _ in 0..<count {
                        n = (n << 8) | Int(response[pos]); pos += 1
                    }
                    length = n
                }
                if length > limit - pos { return false }
                let valueEnd = pos + length
                if first & 0x20 != 0 {
                    var directoryEntry: DirectoryEntry?
                    if isDirectorySelect && tag == 0x61 && entry == nil {
                        directoryEntries += 1
                        directoryEntry = DirectoryEntry()
                    }
                    if !parseRange(pos, valueEnd, depth + 1, directoryEntry ?? entry) { return false }
                    if let directoryEntry {
                        var candidates = directoryEntry.networks
                        if directoryEntry.sharedMastercardRid && isMaestroLabel(directoryEntry.label) {
                            candidates.insert(.maestro)
                        }
                        directoryNetwork = candidates.count == 1 ? candidates.first : nil
                        directoryLabel = directoryEntry.label
                    }
                } else {
                    switch tag {
                    case 0x5a, 0x57:
                        if !isDirectorySelect, let pan = readPan(response, pos, valueEnd, track: tag == 0x57), maskedPan == nil {
                            maskedPan = pan.0
                            panNetwork = pan.1
                        }
                    case 0x4f:
                        if isDirectorySelect, let entry {
                            if let network = networkFromAid(response, pos, valueEnd) { entry.networks.insert(network) }
                            if hasMastercardRid(response, pos, valueEnd) { entry.sharedMastercardRid = true }
                        } else if isApplicationSelect {
                            addAid(response, pos, valueEnd)
                        }
                    case 0x84:
                        if isApplicationSelect { addAid(response, pos, valueEnd) }
                    case 0x50:
                        if isDirectorySelect, let entry {
                            entry.label = readLabel(response, pos, valueEnd)
                        } else if isApplicationSelect {
                            label = readLabel(response, pos, valueEnd)
                        }
                    case 0x9f12:
                        if isApplicationSelect { preferredLabel = readLabel(response, pos, valueEnd) }
                    default:
                        break
                    }
                }
                pos = valueEnd
            }
            return true
        }
        if !parseRange(0, end, 0, nil) { return nil }
        if isDirectorySelect {
            if directoryEntries == 1, let directoryNetwork {
                return CardMetadata(network: directoryNetwork, label: directoryLabel)
            }
            return nil
        }
        if sharedMastercardRid && (isMaestroLabel(label) || isMaestroLabel(preferredLabel)) {
            networks.insert(.maestro)
        }
        let network: CardNetwork?
        if networks.count > 1 {
            network = nil
        } else if networks.count == 1 {
            network = networks.first
        } else if sharedMastercardRid {
            network = nil
        } else {
            network = panNetwork
        }
        let result = CardMetadata(maskedPan: maskedPan, network: network, label: preferredLabel ?? label)
        return result == CardMetadata() ? nil : result
    }

    private static func readPan(_ bytes: [UInt8], _ start: Int, _ end: Int, track: Bool) -> (String, CardNetwork?)? {
        let maxLength = track ? 19 : 10
        guard end - start >= 1, end - start <= maxLength else { return nil }
        var count = 0
        var prefix = 0
        var last = 0
        var separator = false
        var trailingDigits = 0
        for i in start..<end {
            let b = Int(bytes[i])
            for shift in [4, 0] {
                let nibble = (b >> shift) & 0xf
                if nibble == 0xf && i == end - 1 && shift == 0 { continue }
                if track && nibble == 0xd && !separator {
                    separator = true
                    continue
                }
                if nibble > 9 { return nil }
                if separator {
                    trailingDigits += 1
                } else {
                    if count >= 19 { return nil }
                    count += 1
                    if count <= 4 { prefix = prefix * 10 + nibble }
                    last = (last * 10 + nibble) % 10000
                }
            }
        }
        if count < 12 || count > 19 { return nil }
        if track && (!separator || trailingDigits < 7) { return nil }
        let network: CardNetwork? = prefix / 1000 == 4 ? .visa : nil
        return ("**** " + String(last).pad(4), network)
    }

    private static func readLabel(_ bytes: [UInt8], _ start: Int, _ end: Int) -> String? {
        guard end - start >= 1, end - start <= 16 else { return nil }
        var chars: [Character] = []
        for i in start..<end {
            guard let c = UnicodeScalar(Int(bytes[i])).map(Character.init) else { return nil }
            if !(("A"..."Z").contains(c) || ("a"..."z").contains(c) || c == " " || c == "-" || c == ".") { return nil }
            chars.append(c)
        }
        let trimmed = String(chars).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isMaestroLabel(_ label: String?) -> Bool {
        label?.uppercased() == "MAESTRO"
    }

    private static func hasMastercardRid(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Bool {
        guard end - start >= 5, end - start <= 16, Int(bytes[start]) == 0xa0,
              bytes[start + 1] == 0, bytes[start + 2] == 0, bytes[start + 3] == 0,
              bytes[start + 4] == 4 else { return false }
        return true
    }

    private static func networkFromAid(_ bytes: [UInt8], _ start: Int, _ end: Int) -> CardNetwork? {
        guard end - start >= 5, end - start <= 16, Int(bytes[start]) == 0xa0,
              bytes[start + 1] == 0, bytes[start + 2] == 0, bytes[start + 3] == 0 else { return nil }
        if bytes[start + 4] == 3 { return .visa }
        if !hasMastercardRid(bytes, start, end) || end - start != 7 { return nil }
        switch (Int(bytes[start + 5]) << 8) | Int(bytes[start + 6]) {
        case 0x1010: return .mastercard
        case 0x3060: return .maestro
        default: return nil
        }
    }
}

extension String {
    func pad(_ length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
