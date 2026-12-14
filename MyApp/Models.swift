import SwiftUI

enum NfcStatus: Equatable {
    case unsupported
    case disabled
    case scanning
    case cardConnected(tagId: String)
    case error(message: String)
}

enum WebSocketStatus: Equatable {
    case disconnected
    case connecting
    case connected
    case error(message: String)
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: String
    let message: String
    let isError: Bool

    init(message: String, isError: Bool = false) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        self.timestamp = formatter.string(from: Date())
        self.message = message
        self.isError = isError
    }
}

enum CardNetwork: Equatable {
    case visa
    case mastercard
    case maestro
}

struct CardMetadata: Equatable {
    var maskedPan: String?
    var network: CardNetwork?
    var label: String?

    init(maskedPan: String? = nil, network: CardNetwork? = nil, label: String? = nil) {
        self.maskedPan = maskedPan
        self.network = network
        self.label = label
    }
}

final class RelayMetadataSession {
    private(set) var metadata: CardMetadata
    private var aid: [UInt8]?

    init(initial: CardMetadata = CardMetadata(), selectedAid: [UInt8]? = nil) {
        metadata = initial
        aid = selectedAid
    }

    func observe(command: [UInt8], response: [UInt8], parsed: CardMetadata?) {
        if !EmvMetadataParser.isSuccess(response) { return }
        if EmvMetadataParser.isDirectorySelect(command) { return }
        let selection = EmvMetadataParser.selectedAid(command)
        let previous: CardMetadata
        if let selection {
            let same = aid?.elementsEqual(selection) == true
            aid = selection
            previous = same ? metadata : CardMetadata()
        } else {
            previous = metadata
        }
        if parsed != nil || selection != nil {
            metadata = CardMetadata(
                maskedPan: parsed?.maskedPan ?? previous.maskedPan,
                network: previous.network ?? parsed?.network,
                label: parsed?.label ?? previous.label
            )
        }
    }
}

enum Theme {
    static func background(_ dark: Bool) -> Color { dark ? Color(red: 0x12/255, green: 0x12/255, blue: 0x12/255) : .white }
    static func readerBackground(_ dark: Bool) -> Color { dark ? Color(red: 0x12/255, green: 0x12/255, blue: 0x12/255) : Color(red: 0xFA/255, green: 0xFA/255, blue: 0xFA/255) }
    static func foreground(_ dark: Bool) -> Color { dark ? .white : Color(red: 0x17/255, green: 0x17/255, blue: 0x17/255) }
    static func secondary(_ dark: Bool) -> Color { dark ? Color(red: 0xBD/255, green: 0xBD/255, blue: 0xBD/255) : Color(red: 0x62/255, green: 0x62/255, blue: 0x62/255) }
    static func keyColor(_ dark: Bool) -> Color { dark ? Color(red: 0x29/255, green: 0x29/255, blue: 0x29/255) : .white }
    static func disabledContainer(_ dark: Bool) -> Color { dark ? Color(red: 0x3B/255, green: 0x3B/255, blue: 0x3B/255) : Color(red: 0xE5/255, green: 0xE5/255, blue: 0xE5/255) }
    static func disabledContent(_ dark: Bool) -> Color { dark ? Color(red: 0xBD/255, green: 0xBD/255, blue: 0xBD/255) : Color(red: 0x66/255, green: 0x66/255, blue: 0x66/255) }
}
