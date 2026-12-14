import Foundation

enum PpseDiscoveryStage: String {
    case ppse = "PPSE", select = "SELECT", pdol = "PDOL", gpo = "GPO", record = "RECORD"
}

enum PpseDiscoveryReason: String {
    case ok = "OK", status = "STATUS", shortResponse = "SHORT_RESPONSE", oversizedResponse = "OVERSIZED_RESPONSE"
    case malformedTlv = "MALFORMED_TLV", timeBudget = "TIME_BUDGET", commandLimit = "COMMAND_LIMIT"
    case ioFailure = "IO_FAILURE", ambiguousDirectory = "AMBIGUOUS_DIRECTORY", unsupportedAid = "UNSUPPORTED_AID"
    case invalidPdol = "INVALID_PDOL", unsupportedPdol = "UNSUPPORTED_PDOL", countryUnavailable = "COUNTRY_UNAVAILABLE"
    case currencyUnavailable = "CURRENCY_UNAVAILABLE", dateUnavailable = "DATE_UNAVAILABLE"
    case noRecords = "NO_RECORDS", noPan = "NO_PAN"
}

struct PpseDiagnostic {
    let stage: PpseDiscoveryStage
    let reason: PpseDiscoveryReason
    let status: Int?
    let panObtained: Bool
}

struct PpseDiscoveryInputs {
    var date: () -> [UInt8]?
    var unpredictableNumber: () -> [UInt8]
    var countryCode: Int?
    var currencyCode: Int?

    init(date: @escaping () -> [UInt8]? = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let comps = calendar.dateComponents([.year, .month, .day], from: Date())
        guard let year = comps.year, let month = comps.month, let day = comps.day, (2020...2099).contains(year) else { return nil }
        func bcd(_ n: Int) -> UInt8 { UInt8(((n / 10) << 4) | (n % 10)) }
        return [bcd(year % 100), bcd(month), bcd(day)]
    }, unpredictableNumber: @escaping () -> [UInt8] = {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &bytes)
        return bytes
    }, countryCode: Int? = nil, currencyCode: Int? = nil) {
        self.date = date
        self.unpredictableNumber = unpredictableNumber
        self.countryCode = countryCode
        self.currencyCode = currencyCode
    }
}

struct PpseDiscovery {
    static let maxCommands = 8
    static let maxResponse = 4096
    static let budgetMs: Int64 = 1800
    static let commandTimeoutMs: Int64 = 500
    static let ppse: [UInt8] = [0x00, 0xa4, 0x04, 0x00, 0x0e, 0x32, 0x50, 0x41, 0x59, 0x2e, 0x53, 0x59, 0x53, 0x2e, 0x44, 0x44, 0x46, 0x30, 0x31, 0x00]

    private struct Node {
        let tag: Int
        let start: Int
        let end: Int
        let children: [Node]
    }

    static func discover(
        transceive: ([UInt8], Int) throws -> [UInt8],
        now: () -> Int64,
        inputs: PpseDiscoveryInputs = PpseDiscoveryInputs(),
        diagnostic: (PpseDiagnostic) -> Void = { _ in },
        selectedApplication: ([UInt8]) -> Void = { _ in }
    ) throws -> CardMetadata? {
        let deadline = now() + budgetMs
        var calls = 0
        var metadata: CardMetadata?

        func report(_ stage: PpseDiscoveryStage, _ reason: PpseDiscoveryReason, _ status: Int? = nil) {
            diagnostic(PpseDiagnostic(stage: stage, reason: reason, status: status, panObtained: metadata?.maskedPan != nil))
        }

        func exchange(_ stage: PpseDiscoveryStage, _ command: [UInt8], _ consume: ([UInt8], [Node]) -> Void) throws -> Bool {
            let remaining = deadline - now()
            if calls >= maxCommands || command.count > 261 { report(stage, .commandLimit); return false }
            if remaining <= 0 { report(stage, .timeBudget); return false }
            calls += 1
            let response: [UInt8]
            do {
                response = try transceive(command, Int(max(1, min(commandTimeoutMs, remaining))))
            } catch {
                report(stage, .ioFailure)
                throw error
            }
            let status: Int?
            if response.count >= 2 && response.count <= maxResponse {
                status = (Int(response[response.count - 2]) << 8) | Int(response.last!)
            } else {
                status = nil
            }
            if now() >= deadline { report(stage, .timeBudget, status); return false }
            if response.count > maxResponse { report(stage, .oversizedResponse); return false }
            if status == nil { report(stage, .shortResponse); return false }
            if !EmvMetadataParser.isSuccess(response) { report(stage, .status, status); return false }
            guard let tree = tlv(response, response.count - 2) else { report(stage, .malformedTlv, status); return false }
            let parsed = EmvMetadataParser.parse(command, response)
            if parsed != nil || EmvMetadataParser.isApplicationSelect(command) {
                metadata = CardMetadata(
                    maskedPan: parsed?.maskedPan ?? metadata?.maskedPan,
                    network: EmvMetadataParser.isApplicationSelect(command)
                        ? parsed?.network
                        : (metadata?.network ?? parsed?.network),
                    label: parsed?.label ?? metadata?.label
                )
            }
            consume(response, tree)
            report(stage, .ok, status)
            return true
        }

        var aid: [UInt8]?
        var directoryFailure = PpseDiscoveryReason.ambiguousDirectory
        guard try exchange(.ppse, ppse, { response, tree in
            let entries = all(tree, 0x61)
            if entries.count == 1 {
                let aids = all(entries[0].children, 0x4f)
                if aids.count == 1 && supportedAid(response, aids[0]) {
                    aid = Array(response[aids[0].start..<aids[0].end])
                } else if aids.count == 1 {
                    directoryFailure = .unsupportedAid
                }
            }
        }) else {
            return metadata
        }
        guard let selectedAid = aid else {
            report(.ppse, directoryFailure)
            return metadata
        }
        let select: [UInt8] = [0x00, 0xa4, 0x04, 0x00, UInt8(selectedAid.count)] + selectedAid + [0x00]
        var pdol: [UInt8]?
        var pdolFailure = PpseDiscoveryReason.invalidPdol
        guard try exchange(.select, select, { response, tree in
            let pdols = all(tree, 0x9f38)
            switch pdols.count {
            case 0: pdol = []
            case 1: pdol = pdolData(response, pdols[0].start, pdols[0].end, inputs) { pdolFailure = $0 }
            default: pdol = nil
            }
        }) else {
            return metadata
        }
        selectedApplication(selectedAid)
        if metadata?.maskedPan != nil { return metadata }
        guard let data = pdol else {
            report(.pdol, pdolFailure)
            return metadata
        }
        let gpo: [UInt8] = [0x80, 0xa8, 0x00, 0x00, UInt8(data.count + 2), 0x83, UInt8(data.count)] + data + [0x00]
        var reads: [[UInt8]]?
        guard try exchange(.gpo, gpo, { response, tree in
            if tree.count == 1 && tree[0].tag == 0x80 {
                let node = tree[0]
                if node.end - node.start >= 2 {
                    reads = records(response, node.start + 2, node.end)
                }
            } else if tree.count == 1 && tree[0].tag == 0x77 {
                let afls = all(tree[0].children, 0x94)
                let aips = all(tree[0].children, 0x82)
                if afls.count == 1 && aips.count == 1 && aips[0].end - aips[0].start == 2 {
                    reads = records(response, afls[0].start, afls[0].end)
                }
            }
        }) else {
            return metadata
        }
        if metadata?.maskedPan != nil { return metadata }
        guard let recordCommands = reads else {
            report(.gpo, .noRecords)
            return metadata
        }
        for command in recordCommands {
            guard try exchange(.record, command, { _, _ in }) else { return metadata }
            if metadata?.maskedPan != nil { return metadata }
        }
        report(.record, .noPan)
        return metadata
    }

    private static func tlv(_ bytes: [UInt8], _ end: Int) -> [Node]? {
        var nodes = 0
        func range(_ from: Int, _ to: Int, _ depth: Int) -> [Node]? {
            if depth > 8 { return nil }
            var p = from
            var result: [Node] = []
            while p < to {
                nodes += 1
                if nodes > 256 { return nil }
                let first = Int(bytes[p]); p += 1
                if first == 0 || first == 255 { continue }
                var tag = first
                if first & 31 == 31 {
                    var count = 0
                    var b = 0
                    repeat {
                        if p >= to || count > 2 { return nil }
                        count += 1
                        b = Int(bytes[p]); p += 1
                        if count == 1 && b & 127 == 0 { return nil }
                        tag = (tag << 8) | b
                    } while b & 128 != 0
                }
                if p >= to { return nil }
                let lb = Int(bytes[p]); p += 1
                let length: Int
                if lb & 128 == 0 {
                    length = lb
                } else {
                    let count = lb & 127
                    guard count >= 1, count <= 2, p + count <= to else { return nil }
                    var n = 0
                    for _ in 0..<count {
                        n = (n << 8) | Int(bytes[p]); p += 1
                    }
                    length = n
                }
                if length > to - p { return nil }
                let valueEnd = p + length
                let children: [Node]
                if first & 32 != 0 {
                    guard let parsed = range(p, valueEnd, depth + 1) else { return nil }
                    children = parsed
                } else {
                    children = []
                }
                result.append(Node(tag: tag, start: p, end: valueEnd, children: children))
                p = valueEnd
            }
            return result
        }
        return range(0, end, 0)
    }

    private static func all(_ nodes: [Node], _ tag: Int) -> [Node] {
        nodes.flatMap { node -> [Node] in
            (node.tag == tag ? [node] : []) + all(node.children, tag)
        }
    }

    private static func supportedAid(_ bytes: [UInt8], _ node: Node) -> Bool {
        guard node.end - node.start >= 5, node.end - node.start <= 16 else { return false }
        return Int(bytes[node.start]) == 0xa0 && bytes[node.start + 1] == 0 && bytes[node.start + 2] == 0 &&
            bytes[node.start + 3] == 0 && [3, 4].contains(Int(bytes[node.start + 4]))
    }

    private static func records(_ bytes: [UInt8], _ start: Int, _ end: Int) -> [[UInt8]]? {
        guard end > start, (end - start) % 4 == 0, end - start <= 32 else { return nil }
        var commands: [[UInt8]] = []
        var seen = Set<Int>()
        var p = start
        while p < end {
            let sfiByte = Int(bytes[p])
            let sfi = sfiByte >> 3
            let first = Int(bytes[p + 1])
            let last = Int(bytes[p + 2])
            let offline = Int(bytes[p + 3])
            if sfiByte & 7 != 0 || !(1...30).contains(sfi) || !(1...16).contains(first) ||
                !(first...16).contains(last) || !(last - first + 1 >= offline) || offline < 0 {
                return nil
            }
            for record in first...last {
                let key = (sfi << 8) | record
                if !seen.insert(key).inserted { return nil }
                if commands.count >= maxCommands - 3 { return nil }
                commands.append([0x00, 0xb2, UInt8(record), UInt8((sfi << 3) | 4), 0x00])
            }
            p += 4
        }
        return commands
    }

    private static func pdolData(_ bytes: [UInt8], _ start: Int, _ end: Int, _ inputs: PpseDiscoveryInputs, _ unavailable: (PpseDiscoveryReason) -> Void) -> [UInt8]? {
        func numericCode(_ value: Int?) -> [UInt8]? {
            guard let value, value >= 1, value <= 999 else { return nil }
            return [UInt8(value / 100), UInt8((((value / 10) % 10) << 4) | (value % 10))]
        }
        var p = start
        var values: [UInt8] = []
        var seen = Set<Int>()
        while p < end {
            let first = Int(bytes[p]); p += 1
            if first == 0 || first == 255 || first & 32 != 0 { return nil }
            var tag = first
            if first & 31 == 31 {
                var count = 0
                var b = 0
                repeat {
                    if p >= end || count > 2 { return nil }
                    count += 1
                    b = Int(bytes[p]); p += 1
                    if count == 1 && b & 127 == 0 { return nil }
                    tag = (tag << 8) | b
                } while b & 128 != 0
            }
            if p >= end || !seen.insert(tag).inserted { return nil }
            let length = Int(bytes[p]); p += 1
            let value: [UInt8]
            switch tag {
            case 0x9f02, 0x9f03: guard length == 6 else { return nil }; value = [UInt8](repeating: 0, count: 6)
            case 0x9f66: guard length == 4 else { return nil }; value = [UInt8](repeating: 0, count: 4)
            case 0x9f33: guard length == 3 else { return nil }; value = [UInt8](repeating: 0, count: 3)
            case 0x9f1a:
                guard length == 2, let code = numericCode(inputs.countryCode) else { unavailable(.countryUnavailable); return nil }
                value = code
            case 0x5f2a:
                guard length == 2, let code = numericCode(inputs.currencyCode) else { unavailable(.currencyUnavailable); return nil }
                value = code
            case 0x95: guard length == 5 else { return nil }; value = [UInt8](repeating: 0, count: 5)
            case 0x9c: guard length == 1 else { return nil }; value = [0x00]
            case 0x9a:
                guard length == 3, let date = inputs.date() else { unavailable(.dateUnavailable); return nil }
                value = date
            case 0x9f37: guard length == 4 else { return nil }; value = inputs.unpredictableNumber()
            default: unavailable(.unsupportedPdol); return nil
            }
            if value.count != length || values.count + length > 127 { return nil }
            values.append(contentsOf: value)
        }
        return values
    }
}
