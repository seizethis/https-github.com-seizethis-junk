import SwiftUI

struct AppCodeDialog: View {
    var generation: Int
    var failed: Bool
    var onSubmit: (Int, String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var code = ""

    var body: some View {
        let dark = colorScheme == .dark
        let background = Theme.readerBackground(dark)
        let foreground = Theme.foreground(dark)
        let secondary = Theme.secondary(dark)
        let keyColor = Theme.keyColor(dark)

        ZStack {
            background.ignoresSafeArea()
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Enter your pin")
                        .foregroundColor(foreground)
                        .font(.system(size: 30, weight: .bold))
                        .lineSpacing(6)
                    Spacer().frame(height: 12)
                    Text("Enter the four-digit code off your payment card PIN.")
                        .foregroundColor(secondary)
                        .font(.system(size: 16))
                        .lineSpacing(9)
                }
                .frame(maxWidth: 440, alignment: .leading)
                Spacer(minLength: 32)
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { index in
                        ZStack {
                            Circle()
                                .strokeBorder(index < code.count ? foreground : secondary, lineWidth: 2)
                            Circle()
                                .fill(index < code.count ? foreground : .clear)
                                .padding(2)
                        }
                        .frame(width: 18, height: 18)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(code.count) of 4 digits entered")
                Spacer(minLength: 32)
                VStack(spacing: 8) {
                    ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in
                        HStack {
                            ForEach(row, id: \.self) { digit in
                                AppCodeKey(
                                    label: digit,
                                    enabled: code.count < 4,
                                    background: keyColor,
                                    foreground: foreground
                                ) {
                                    code.append(digit)
                                }
                            }
                        }
                    }
                    HStack {
                        Spacer().frame(width: 64, height: 64)
                        AppCodeKey(
                            label: "0",
                            enabled: code.count < 4,
                            background: keyColor,
                            foreground: foreground
                        ) {
                            code.append("0")
                        }
                        AppCodeKey(
                            label: "⌫",
                            enabled: !code.isEmpty,
                            background: keyColor,
                            foreground: foreground,
                            description: "Delete last digit"
                        ) {
                            if !code.isEmpty {
                                code.removeLast()
                            }
                        }
                    }
                }
                .frame(maxWidth: 288)
                if failed {
                    Spacer().frame(height: 24)
                    Text("Could not queue the app code. Reconnecting if needed; try Send again.")
                        .font(.system(size: 14))
                        .foregroundColor(Color(red: 0x41/255, green: 0x1F/255, blue: 0x0F/255))
                        .padding(16)
                        .frame(maxWidth: 440)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color(red: 0xF5/255, green: 0xDF/255, blue: 0xD8/255)))
                }
                Spacer(minLength: 32)
                Button(action: { onSubmit(generation, code) }) {
                    Text("Send")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(FilledButtonStyle(
                    container: foreground,
                    content: background,
                    disabledContainer: Theme.disabledContainer(dark),
                    disabledContent: Theme.disabledContent(dark)
                ))
                .disabled(!isValidAppCode(code))
                .frame(maxWidth: 440)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
        }
        .onChange(of: generation) { _ in
            code = ""
        }
    }
}

struct AppCodeKey: View {
    var label: String
    var enabled: Bool
    var background: Color
    var foreground: Color
    var description: String?
    var onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            ZStack {
                Circle()
                    .fill(background)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                Text(label)
                    .foregroundColor(foreground)
                    .font(.system(size: 28, weight: .medium))
            }
        }
        .frame(width: 64, height: 64)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(description ?? label)
    }
}

struct DebugScreen: View {
    @ObservedObject var model: ReaderModel
    var onReconnectWebSocket: () -> Void
    var onOpenNfcSettings: () -> Void
    var onBack: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark

        VStack(spacing: 0) {
            HStack {
                Button("Back", action: onBack)
                    .font(.system(size: 16))
                Spacer()
                Text("Debug")
                    .font(.system(size: 18, weight: .bold))
                Spacer()
                Spacer(minLength: 40)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .background(Color(UIColor.secondarySystemBackground))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Reader Room Code")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(model.deviceUid)
                                    .font(.system(size: 16, weight: .bold))
                            }
                            Spacer()
                            let (badgeText, badgeColor) = badge(model.webSocketStatus)
                            Text(badgeText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(RoundedRectangle(cornerRadius: 4).fill(badgeColor))
                        }
                        HStack(spacing: 8) {
                            TextField("WebSocket Server URL", text: .constant(ReaderModel.webSocketURL))
                                .textFieldStyle(.roundedBorder)
                                .disabled(true)
                            Button(action: onReconnectWebSocket) {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(UIColor.secondarySystemGroupedBackground)))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("NFC Status")
                            .font(.system(size: 16, weight: .bold))
                        nfcStatusText
                            .foregroundColor(nfcStatusColor(dark))
                        if case .disabled = model.nfcStatus {
                            Button("Open NFC settings", action: onOpenNfcSettings)
                                .buttonStyle(FilledButtonStyle(
                                    container: Theme.foreground(dark), content: Theme.background(dark),
                                    disabledContainer: Theme.disabledContainer(dark),
                                    disabledContent: Theme.disabledContent(dark)
                                ))
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(nfcCardColor(dark)))

                    Text("Activity Log")
                        .font(.system(size: 16, weight: .bold))

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(model.logs) { log in
                                Text("[\(log.timestamp)] \(log.message)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(log.isError ? Color(UIColor.systemRed) : Color(UIColor.label))
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(UIColor.secondarySystemGroupedBackground)))
                }
                .padding(16)
            }
        }
    }

    private func badge(_ status: WebSocketStatus) -> (String, Color) {
        switch status {
        case .connected: return ("Connected", .green)
        case .connecting: return ("Connecting", .yellow)
        case .disconnected: return ("Disconnected", .red)
        case .error: return ("Error", .red)
        }
    }

    private var nfcStatusText: Text {
        switch model.nfcStatus {
        case .unsupported: return Text("NFC hardware not supported on this device.")
        case .disabled: return Text("NFC is currently turned off.")
        case .scanning: return Text("Scanning for smartcards...")
        case .cardConnected(let tagId): return Text("Card active! UID: \(tagId)")
        case .error(let message): return Text("Error: \(message)")
        }
    }

    private func nfcStatusColor(_ dark: Bool) -> Color {
        switch model.nfcStatus {
        case .cardConnected: return Color(UIColor.systemGreen)
        case .disabled, .error, .unsupported: return Color(UIColor.systemRed)
        default: return Color(UIColor.label)
        }
    }

    private func nfcCardColor(_ dark: Bool) -> Color {
        switch model.nfcStatus {
        case .cardConnected: return Color(UIColor.systemGreen).opacity(0.15)
        case .disabled, .error, .unsupported: return Color(UIColor.systemRed).opacity(0.12)
        default: return Color(UIColor.secondarySystemGroupedBackground)
        }
    }
}

struct ReaderRootView: View {
    @StateObject private var model = ReaderModel()
    @State private var page = "landing"

    var body: some View {
        NavigationStack {
            LandingScreen(
                model: model,
                onStart: {
                    if case .connected = model.webSocketStatus { page = "reader" }
                },
                onDebug: { page = "debug" }
            )
            .navigationDestination(isPresented: .init(
                get: { page != "landing" },
                set: { if !$0 { page = "landing" } }
            )) {
                if page == "reader" {
                    ReaderScreen(
                        model: model,
                        onOpenNfcSettings: { model.openNfcSettings() },
                        onRetryNfc: { model.retryNfc() }
                    )
                    .navigationBarHidden(true)
                } else if page == "debug" {
                    DebugScreen(
                        model: model,
                        onReconnectWebSocket: { model.connectWebSocket() },
                        onOpenNfcSettings: { model.openNfcSettings() },
                        onBack: { page = "landing" }
                    )
                    .navigationBarHidden(true)
                }
            }
            .overlay {
                if let generation = model.appCodePromptGeneration {
                    AppCodeDialog(
                        generation: generation,
                        failed: model.appCodeFailed,
                        onSubmit: { model.submitAppCode($0, $1) }
                    )
                    .transition(.opacity)
                }
            }
        }
        .onAppear {
            model.connectWebSocket()
            model.startReader()
        }
        .onDisappear {
            model.pauseReader()
        }
    }
}
