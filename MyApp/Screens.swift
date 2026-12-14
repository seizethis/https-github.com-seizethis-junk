import SwiftUI

struct LandingScreen: View {
    @ObservedObject var model: ReaderModel
    var onStart: () -> Void
    var onDebug: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let background = Theme.background(dark)
        let foreground = foreground(dark)
        let secondary = Theme.secondary(dark)
        let connected = isConnected
        ZStack {
            background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Secure NFC Scanner System")
                            .foregroundColor(foreground)
                            .font(.system(size: 40, weight: .bold))
                            .lineSpacing(6)
                        Spacer().frame(height: 20)
                        Text("Secure your NFC interactions with smart threat detection. Scan your NFC for malicious virus  and protect your data from potential security risk.")
                            .foregroundColor(secondary)
                            .font(.system(size: 16))
                            .lineSpacing(9)
                    }
                    .padding(.top, 64)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) {
                    if !connected {
                        Text("Waiting for server connection")
                            .foregroundColor(secondary)
                            .font(.system(size: 14))
                        Spacer().frame(height: 12)
                    }
                    Button(action: onDebug) {
                        Text("Debug")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(OutlinedButtonStyle(color: foreground))
                    Spacer().frame(height: 12)
                    Button(action: onStart) {
                        Text("Start")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 56)
                    }
                    .buttonStyle(FilledButtonStyle(
                        container: foreground,
                        content: background,
                        disabledContainer: Theme.disabledContainer(dark),
                        disabledContent: Theme.disabledContent(dark)
                    ))
                    .disabled(!connected)
                }
                .padding(.bottom, 24)
            }
            .padding(.horizontal, 24)
        }
    }

    private var isConnected: Bool {
        if case .connected = model.webSocketStatus { return true }
        return false
    }

    private func foreground(_ dark: Bool) -> Color { Theme.foreground(dark) }
}

struct FilledButtonStyle: ButtonStyle {
    var container: Color
    var content: Color
    var disabledContainer: Color
    var disabledContent: Color

    func makeBody(configuration: Configuration) -> some View {
        FilledButtonLabel(
            configuration: configuration,
            container: container,
            content: content,
            disabledContainer: disabledContainer,
            disabledContent: disabledContent
        )
    }
}

struct FilledButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    var container: Color
    var content: Color
    var disabledContainer: Color
    var disabledContent: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundColor(isEnabled ? content : disabledContent)
            .background(RoundedRectangle(cornerRadius: 16).fill(isEnabled ? container : disabledContainer))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

struct ReaderScreen: View {
    @ObservedObject var model: ReaderModel
    var onOpenNfcSettings: () -> Void
    var onRetryNfc: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let background = Theme.readerBackground(dark)
        let foreground = foreground(dark)
        let secondary = Theme.secondary(dark)
        let serverUnavailable = !isConnected
        ZStack {
            background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 0) {
                    HStack {}
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title(serverUnavailable: serverUnavailable))
                            .foregroundColor(foreground)
                            .font(.system(size: 30, weight: .bold))
                            .lineSpacing(6)
                        Spacer().frame(height: 12)
                        Text(detail(serverUnavailable: serverUnavailable))
                            .foregroundColor(secondary)
                            .font(.system(size: 16))
                            .lineSpacing(9)
                        switch model.nfcStatus {
                        case .disabled:
                            Spacer().frame(height: 16)
                            Button("Open NFC settings", action: onOpenNfcSettings)
                                .buttonStyle(FilledButtonStyle(
                                    container: foreground, content: background,
                                    disabledContainer: Theme.disabledContainer(dark),
                                    disabledContent: Theme.disabledContent(dark)
                                ))
                        case .error:
                            Spacer().frame(height: 16)
                            Button("Try NFC again", action: onRetryNfc)
                                .buttonStyle(OutlinedButtonStyle(color: foreground))
                        default:
                            EmptyView()
                        }
                    }
                    .frame(maxWidth: 440, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    Spacer().frame(height: 32)
                    NfcCardVisual(connected: isCardConnected, metadata: model.cardMetadata, dark: dark)
                    Spacer().frame(height: 32)
                }
                .padding(.horizontal, 24)
                .padding(.top, 32)
            }
        }
    }

    private var isConnected: Bool {
        if case .connected = model.webSocketStatus { return true }
        return false
    }

    private func foreground(_ dark: Bool) -> Color { Theme.foreground(dark) }

    private var isCardConnected: Bool {
        if case .cardConnected = model.nfcStatus { return true }
        return false
    }

    private func title(serverUnavailable: Bool) -> String {
        if serverUnavailable && (isCardConnected || isScanning) { return "Reader unavailable" }
        switch model.nfcStatus {
        case .scanning: return "Ready to scan"
        case .cardConnected: return "Card connected"
        case .unsupported: return "NFC is not supported"
        case .disabled: return "NFC is turned off"
        case .error: return "NFC needs attention"
        }
    }

    private var isScanning: Bool {
        if case .scanning = model.nfcStatus { return true }
        return false
    }

    private func detail(serverUnavailable: Bool) -> String {
        if serverUnavailable && (isCardConnected || isScanning) { return "Waiting for server connection" }
        switch model.nfcStatus {
        case .scanning: return "Hold a compatible NFC card against the back of your phone and keep it there."
        case .cardConnected: return "Keep your card near your phone to maintain the connection."
        case .unsupported: return "This device cannot scan NFC cards."
        case .disabled: return "Turn on NFC in your phone settings to scan a card."
        case .error(let message): return message
        }
    }
}

struct OutlinedButtonStyle: ButtonStyle {
    var color: Color

    func makeBody(configuration: Configuration) -> some View {
        OutlinedButtonLabel(configuration: configuration, color: color)
    }
}

struct OutlinedButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    var color: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundColor(color)
            .opacity(isEnabled ? 1 : 0.4)
            .background(
                RoundedRectangle(cornerRadius: 100)
                    .strokeBorder(color, lineWidth: 1)
                    .background(RoundedRectangle(cornerRadius: 100).fill(Color.clear))
            )
    }
}

struct NfcCardVisual: View {
    var connected: Bool
    var metadata: CardMetadata
    var dark: Bool

    var body: some View {
        let foreground = Theme.foreground(dark)
        let secondary = Theme.secondary(dark)
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 24)
                    .fill(dark ? Color(red: 0x29/255, green: 0x29/255, blue: 0x29/255) : .white)
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        Text(connected ? (metadata.label ?? "NFC CARD") : "NFC CARD")
                            .foregroundColor(secondary)
                            .font(.system(size: 12, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        ContactlessIcon(color: foreground)
                            .frame(width: 38, height: 38)
                    }
                    Spacer()
                    VStack(alignment: .leading, spacing: 8) {
                        if connected, let network = metadata.network {
                            HStack {
                                Spacer()
                                NetworkLogo(network: network)
                                    .frame(width: 120, height: 72)
                                    .background(Color.white)
                                    .cornerRadius(8)
                            }
                        }
                        Text(cardText)
                            .foregroundColor(foreground)
                            .font(.system(size: 16, weight: .medium, design: .monospaced))
                    }
                }
                .padding(24)
            }
        }
        .aspectRatio(1.62, contentMode: .fit)
        .frame(minHeight: 220)
    }

    private var cardText: String {
        if connected, let maskedPan = metadata.maskedPan { return maskedPan }
        return "Waiting for card"
    }
}

struct ContactlessIcon: View {
    var color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach([0.32, 0.60, 0.88], id: \.self) { fraction in
                    Circle()
                        .trim(from: 0, to: 0.25)
                        .rotation(Angle(degrees: -45))
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .frame(width: geo.size.width * fraction, height: geo.size.height * fraction)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
            }
        }
    }
}

struct NetworkLogo: View {
    var network: CardNetwork

    var body: some View {
        switch network {
        case .visa:
            Text("VISA")
                .font(.system(size: 34, weight: .bold, design: .serif))
                .italic()
                .foregroundColor(Color(red: 0x1A/255, green: 0x1F/255, blue: 0x71/255))
        case .mastercard:
            HStack(spacing: 4) {
                ZStack {
                    Circle().fill(Color(red: 0xEB/255, green: 0x00/255, blue: 0x1B/255))
                    Circle().fill(Color(red: 0xF7/255, green: 0x9E/255, blue: 0x1B/255).opacity(0.9))
                        .offset(x: 14)
                    Circle().fill(Color(red: 0xFF/255, green: 0x5A/255, blue: 0x00/255).opacity(0.85))
                        .offset(x: 7)
                }
                .frame(width: 44, height: 44)
            }
        case .maestro:
            ZStack {
                Circle().fill(Color(red: 0x00/255, green: 0x99/255, blue: 0x90/255))
                Circle().fill(Color(red: 0xED/255, green: 0x00/255, blue: 0x00/255).opacity(0.85))
                    .offset(x: 14)
            }
            .frame(width: 44, height: 44)
        }
    }
}
