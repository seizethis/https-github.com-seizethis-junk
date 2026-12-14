import Foundation
import CoreNFC
import UIKit
import Combine

final class ReaderModel: NSObject, ObservableObject {
    static let webSocketURL = "ws://150.40.117.48:8080"
    static let appPassword = "mmxO3NyR2DS5rKmu"

    @Published var nfcStatus: NfcStatus = .scanning
    @Published var webSocketStatus: WebSocketStatus = .disconnected
    @Published var cardMetadata = CardMetadata()
    @Published var logs: [LogEntry] = []
    @Published var appCodePromptGeneration: Int?
    @Published var appCodeFailed = false
    @Published var deviceUid = ""

    private var nfcSession: NFCTagReaderSession?
    private var webSocket: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var connectionGeneration = 0
    private var handshakeTask: Task<Void, Never>?
    private var stableConnectionTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private let reconnectBackoff = ReconnectBackoff()
    private var destroyed = false
    private var isoDep: NFCISO7816Tag?
    private var pendingIsoDep: NFCISO7816Tag?
    private var activeTagId: [UInt8]?
    private var cardGeneration = 0
    private var readerActive = false
    private var presenceTask: Task<Void, Never>?
    private var relayMetadata = RelayMetadataSession()
    private let cardIoMutex = Semaphore()
    private let retryScheduler = RetryScheduler()
    private let appCodeSession: AppCodeSession
    private var isAuthenticated = false
    private var roomJoinQueued = false

    override init() {
        let preferences = AppCodePreferences()
        appCodeSession = AppCodeSession(
            initialCompleted: preferences.initialCompleted,
            markInitialCompleted: preferences.markInitialCompleted
        )
        super.init()
        deviceUid = Self.getDeviceUid()
        appCodePromptGeneration = appCodeSession.promptToken
    }

    static func getDeviceUid() -> String {
        let vendorId = UIDevice.current.identifierForVendor?.uuidString
            .replacingOccurrences(of: "-", with: "")
            .uppercased()
        let cleanId: String
        if let vendorId, !vendorId.isEmpty {
            cleanId = vendorId
        } else {
            cleanId = UIDevice.current.model.replacingOccurrences(of: " ", with: "").uppercased()
        }
        return "READER-" + String(cleanId.suffix(6))
    }

    func addLog(_ message: String, isError: Bool = false) {
        NSLog("[NFCReaderApp] %@", message)
        logs.insert(LogEntry(message: message, isError: isError), at: 0)
        if logs.count > 100 {
            logs.removeLast()
        }
    }

    // MARK: - WebSocket

    func connectWebSocket() {
        guard !destroyed else { return }
        retryScheduler.cancel()
        handshakeTask?.cancel()
        stableConnectionTask?.cancel()
        pingTask?.cancel()
        connectionGeneration += 1
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        isAuthenticated = false
        roomJoinQueued = false
        webSocketStatus = .connecting
        addLog("Connecting to WebSocket: \(Self.webSocketURL)")

        guard let url = URL(string: Self.webSocketURL) else {
            webSocketStatus = .error(message: "Invalid WebSocket URL")
            addLog("Invalid WebSocket URL", isError: true)
            return
        }
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 5
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        urlSession = session
        let task = session.webSocketTask(with: url)
        webSocket = task
        task.resume()
        startPingLoop(task)
    }

    private func startPingLoop(_ task: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task { [weak task] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if Task.isCancelled { break }
                task?.sendPing(pongReceiveHandler: { _ in })
            }
        }
    }

    private func sendSocketText(_ text: String) -> Bool {
        guard let webSocket else { return false }
        let box = SendResult()
        webSocket.send(.string(text)) { error in
            box.success = error == nil
            box.semaphore.signal()
        }
        box.semaphore.wait()
        return box.success
    }

    private func sendSocketData(_ data: Data) -> Bool {
        guard let webSocket else { return false }
        let box = SendResult()
        webSocket.send(.data(data)) { error in
            box.success = error == nil
            box.semaphore.signal()
        }
        box.semaphore.wait()
        return box.success
    }

    private func connectionConfigurationError(_ generation: Int) {
        guard !destroyed, generation == connectionGeneration else { return }
        connectionGeneration += 1
        retryScheduler.cancel()
        handshakeTask?.cancel()
        stableConnectionTask?.cancel()
        pingTask?.cancel()
        webSocket?.cancel()
        webSocket = nil
        isAuthenticated = false
        roomJoinQueued = false
        webSocketStatus = .error(message: "WebSocket configuration error")
        addLog("WebSocket configuration error", isError: true)
    }

    private func connectionLost(_ generation: Int, _ reason: String) {
        guard !destroyed, generation == connectionGeneration else { return }
        connectionGeneration += 1
        handshakeTask?.cancel()
        handshakeTask = nil
        stableConnectionTask?.cancel()
        stableConnectionTask = nil
        pingTask?.cancel()
        webSocket?.cancel()
        webSocket = nil
        isAuthenticated = false
        roomJoinQueued = false
        webSocketStatus = .disconnected
        addLog(reason, isError: true)
        let retryGeneration = connectionGeneration
        retryScheduler.schedule(reconnectBackoff.nextDelayMs()) { [weak self] in
            guard let self, !self.destroyed, retryGeneration == self.connectionGeneration else { return }
            self.connectWebSocket()
        }
    }

    private func sendCardStatusUpdate(connected: Bool, tagId: String) {
        guard let webSocket, case .connected = webSocketStatus, roomJoinQueued else { return }
        let queued = sendSocketText(jsonMessage([
            "action": "card_status",
            "connected": connected,
            "tagId": tagId
        ]))
        if !queued {
            connectionLost(connectionGeneration, "Card status send failed")
        }
    }

    private func handleSocketText(_ text: String, generation: Int) {
        guard generation == connectionGeneration, !destroyed else { return }
        guard let json = parseServerJson(text) else { return }
        if (json["action"] as? String) == "request_app_code" {
            var connected = false
            if case .connected = webSocketStatus { connected = true }
            if appCodeSession.requestPrompt(json, authenticated: connected, room: deviceUid) {
                syncAppCodePrompt()
            }
            return
        }
        let status = json["status"] as? String
        if status == "error" {
            if case .connected = webSocketStatus {
                addLog("Server reported an error", isError: true)
            } else {
                connectionLost(generation, "Authentication or room join rejected")
            }
            return
        }
        if status == "success" && !isAuthenticated {
            handshakeTask?.cancel()
            handshakeTask = nil
            isAuthenticated = true
            let join = jsonMessage(["action": "join", "room": deviceUid])
            if !sendSocketText(join) {
                connectionLost(generation, "Room join send failed")
                return
            }
            roomJoinQueued = true
            webSocketStatus = .connected
            addLog("Authenticated; room join queued")
            stableConnectionTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, generation == self.connectionGeneration else { return }
                self.reconnectBackoff.reset()
            }
            if case let .cardConnected(tagId) = nfcStatus {
                sendCardStatusUpdate(connected: true, tagId: tagId)
            } else {
                sendCardStatusUpdate(connected: false, tagId: "")
            }
            return
        }
        addLog("Server message received")
    }

    // MARK: - NFC

    func startReader() {
        readerActive = true
        checkNfcStatus()
        enableReaderMode()
    }

    func pauseReader() {
        readerActive = false
        nfcSession?.invalidate()
        nfcSession = nil
        disconnectCard("Reader paused")
    }

    func checkNfcStatus() {
        guard NFCNDEFReaderSession.readingAvailable else {
            nfcStatus = .unsupported
            addLog("Hardware does not support NFC.", isError: true)
            return
        }
        if case .cardConnected = nfcStatus { return }
        nfcStatus = .scanning
        addLog("NFC active. Scanning for card...")
    }

    func enableReaderMode() {
        guard NFCNDEFReaderSession.readingAvailable else { return }
        if case .cardConnected = nfcStatus, nfcSession != nil { return }
        guard nfcSession == nil else { return }
        nfcSession = NFCTagReaderSession(pollingOption: [.iso14443, .iso15693, .iso18092], delegate: self, queue: nil)
        nfcSession?.alertMessage = "Hold a card near your iPhone."
        nfcSession?.begin()
    }

    func retryNfc() {
        checkNfcStatus()
        enableReaderMode()
    }

    func openNfcSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url) { success in
            if !success {
                self.nfcStatus = .error(message: "Unable to open NFC settings")
                self.addLog("Unable to open NFC settings", isError: true)
            }
        }
    }

    func disconnectCard(_ reason: String, keepSession: Bool = false) {
        cardGeneration += 1
        appCodeSession.clearCard()
        syncAppCodePrompt()
        presenceTask?.cancel()
        presenceTask = nil
        isoDep = nil
        pendingIsoDep = nil
        activeTagId = nil
        relayMetadata = RelayMetadataSession()
        cardMetadata = CardMetadata()
        let wasConnected: Bool
        if case .cardConnected = nfcStatus { wasConnected = true } else { wasConnected = false }
        if wasConnected {
            addLog("Card disconnected: \(reason)")
            nfcStatus = .scanning
            sendCardStatusUpdate(connected: false, tagId: "")
        }
        if !keepSession {
            nfcSession?.invalidate()
            nfcSession = nil
            if readerActive {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.readerActive, self.isoDep == nil, self.pendingIsoDep == nil else { return }
                    self.enableReaderMode()
                }
            }
        }
    }

    private func handleTagDiscovered(_ tag: NFCTag, session: NFCTagReaderSession) {
        guard readerActive else { return }
        guard case .iso7816(let isoTag) = tag else {
            nfcStatus = .error(message: "This card does not support ISO-DEP.")
            addLog("Unsupported card: ISO-DEP is required.", isError: true)
            return
        }
        let tagId = [UInt8](isoTag.identifier)
        if (isoDep != nil || pendingIsoDep != nil) && activeTagId?.elementsEqual(tagId) == true {
            return
        }
        disconnectCard("New card detected", keepSession: true)
        let generation = cardGeneration
        pendingIsoDep = isoTag
        activeTagId = tagId
        session.connect(to: tag) { [weak self] error in
            guard let self else { return }
            DispatchQueue.main.async {
                guard generation == self.cardGeneration, self.readerActive, self.pendingIsoDep === isoTag else { return }
                 if error != nil {
                    self.pendingIsoDep = nil
                    self.activeTagId = nil
                    self.nfcStatus = .error(message: "Could not connect to the card. Try again.")
                    self.addLog("Error connecting to card", isError: true)
                    return
                }
                self.runDiscovery(isoTag: isoTag, generation: generation, tagId: tagId)
            }
        }
    }

    private func runDiscovery(isoTag: NFCISO7816Tag, generation: Int, tagId: [UInt8]) {
        guard generation == cardGeneration, readerActive, pendingIsoDep === isoTag else { return }
        var discoveryAid: [UInt8]?
        let inputs = discoveryInputs()
        var metadata: CardMetadata?
        do {
            metadata = try PpseDiscovery.discover(
                transceive: { [weak self] command, timeout in
                    guard let self else { throw CardError.disconnected }
                    guard generation == self.cardGeneration, self.readerActive, self.pendingIsoDep === isoTag else {
                        throw CardError.disconnected
                    }
                    let box = TransceiveResult()
                    self.cardIoMutex.lock {
                        guard generation == self.cardGeneration, self.readerActive, self.pendingIsoDep === isoTag else {
                            box.error = CardError.disconnected
                            box.semaphore.signal()
                            return
                        }
                        isoTag.sendCommand(apdu: NFCISO7816APDU(data: Data(command)) ?? NFCISO7816APDU(instructionClass: 0, instructionCode: 0, p1Parameter: 0, p2Parameter: 0, data: Data(), expectedResponseLength: -1)) { data, sw1, sw2, error in
                            if let error {
                                box.error = error
                            } else {
                                box.response = [UInt8](data) + [sw1, sw2]
                            }
                            box.semaphore.signal()
                        }
                        if box.semaphore.wait(timeout: .now() + .milliseconds(timeout)) == .timedOut {
                            box.error = CardError.disconnected
                        }
                    }
                    if let error = box.error { throw error }
                    guard let response = box.response else { throw CardError.disconnected }
                    return response
                },
                now: { Int64((Date().timeIntervalSince1970 * 1000).rounded()) },
                inputs: inputs,
                diagnostic: { event in
                    let status = event.status.map { String(format: " sw=%04X", $0) } ?? ""
                    self.addLog("Discovery stage=\(event.stage.rawValue) reason=\(event.reason.rawValue)\(status) panObtained=\(event.panObtained)")
                },
                selectedApplication: { discoveryAid = $0 }
            )
        } catch {
            addLog("Discovery failed reason=EXCEPTION panObtained=false", isError: true)
        }
        guard generation == cardGeneration, readerActive, pendingIsoDep === isoTag else { return }
        if metadata == nil {
            addLog("Card discovery produced no metadata", isError: false)
        }
        pendingIsoDep = nil
        isoDep = isoTag
        relayMetadata = RelayMetadataSession(initial: metadata ?? CardMetadata(), selectedAid: discoveryAid)
        cardMetadata = relayMetadata.metadata
        addLog("Discovery finished panObtained=\(cardMetadata.maskedPan != nil)")
        let tagHex = tagId.map { String(format: "%02X", $0) }.joined()
        nfcStatus = .cardConnected(tagId: tagHex)
        appCodeSession.cardConnected(generation)
        syncAppCodePrompt()
        addLog("NFC Card connected | UID: \(tagHex)")
        sendCardStatusUpdate(connected: true, tagId: tagHex)
        startCardPresenceCheck(isoTag: isoTag, generation: generation)
    }

    private func discoveryInputs() -> PpseDiscoveryInputs {
        let region = Locale.current.region?.identifier ?? ""
        guard region.count == 2, isoCountryNumericCode(region) != nil else {
            return PpseDiscoveryInputs()
        }
        var currencyCode: Int?
        if let currency = Locale.current.currency?.identifier {
            currencyCode = IsoCurrencyNumericCode[currency]
        }
        return PpseDiscoveryInputs(
            countryCode: isoCountryNumericCode(region),
            currencyCode: currencyCode
        )
    }

    private func startCardPresenceCheck(isoTag: NFCISO7816Tag, generation: Int) {
        presenceTask?.cancel()
        presenceTask = Task { [weak self, weak isoTag] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, let isoTag else { return }
                if generation != self.cardGeneration || self.isoDep !== isoTag { break }
                if !isoTag.isAvailable {
                    self.disconnectCard("Card connection lost")
                    break
                }
            }
        }
    }

    private func syncAppCodePrompt() {
        let token = appCodeSession.promptToken
        if token != appCodePromptGeneration {
            appCodePromptGeneration = token
            appCodeFailed = false
        }
    }

    func submitAppCode(_ generation: Int, _ code: String) {
        let result = appCodeSession.submit(generation, code) { [weak self] value in
            guard let self,
                  case .connected = self.webSocketStatus,
                  self.isAuthenticated, self.roomJoinQueued else { return false }
            let queued = self.sendSocketText(appCodeMessage(room: self.deviceUid, code: value))
            if !queued {
                self.connectionLost(self.connectionGeneration, "App code send failed")
            }
            return queued
        }
        switch result {
        case .queued:
            syncAppCodePrompt()
        case .notQueued:
            appCodeFailed = true
        case .invalid, .stale:
            break
        }
    }

    private func handleRelayCommand(_ command: [UInt8], socketTask: URLSessionWebSocketTask, socketGeneration: Int) {
        guard let iso = isoDep else {
            addLogOnMain("APDU routing failed: No active card connected.", isError: true)
            return
        }
        let generation = cardGeneration
        let lockBox = TransceiveResult()
        cardIoMutex.lock {
            guard generation == cardGeneration,
                  socketGeneration == connectionGeneration,
                  iso === isoDep,
                  webSocket === socketTask else {
                lockBox.error = CardError.disconnected
                lockBox.semaphore.signal()
                return
            }
            iso.sendCommand(apdu: NFCISO7816APDU(data: Data(command)) ?? NFCISO7816APDU(instructionClass: 0, instructionCode: 0, p1Parameter: 0, p2Parameter: 0, data: Data(), expectedResponseLength: -1)) { data, sw1, sw2, error in
                if let error {
                    lockBox.error = error
                } else {
                    lockBox.response = [UInt8](data) + [sw1, sw2]
                }
                lockBox.semaphore.signal()
            }
            _ = lockBox.semaphore.wait(timeout: .now() + .seconds(5))
        }
        guard lockBox.error == nil, let response = lockBox.response else {
            addLogOnMain("APDU transmission error (card likely removed)", isError: true)
            DispatchQueue.main.async {
                self.disconnectCard("Card removed during communication")
            }
            return
        }
        guard generation == cardGeneration,
              socketGeneration == connectionGeneration,
              iso === isoDep,
              webSocket === socketTask else { return }
        if !sendSocketData(Data(response)) {
            connectionLost(socketGeneration, "Relay response send failed")
            return
        }
        let metadata = try? EmvMetadataParser.parse(command, response)
        let stage: String?
        if EmvMetadataParser.isDirectorySelect(command) {
            stage = "PPSE"
        } else if EmvMetadataParser.isApplicationSelect(command) {
            stage = "SELECT"
        } else if command.count >= 2 && Int(command[1]) == 0xa8 {
            stage = "GPO"
        } else if command.count >= 2 && Int(command[1]) == 0xb2 {
            stage = "RECORD"
        } else {
            stage = nil
        }
        DispatchQueue.main.async {
            self.relayMetadata.observe(command: command, response: response, parsed: metadata)
            self.cardMetadata = self.relayMetadata.metadata
            if let stage {
                let status = response.count >= 2
                    ? String(format: " sw=%04X", (Int(response[response.count - 2]) << 8) | Int(response.last!))
                    : ""
                let reason = response.count < 2 ? "SHORT_RESPONSE" : (!EmvMetadataParser.isSuccess(response) ? "STATUS" : "OK")
                self.addLog("Relay stage=\(stage) reason=\(reason)\(status) panObtained=\(self.cardMetadata.maskedPan != nil)")
            }
        }
    }

    func addLogOnMain(_ message: String, isError: Bool = false) {
        DispatchQueue.main.async {
            self.addLog(message, isError: isError)
        }
    }
}

enum CardError: Error {
    case disconnected
}

final class Semaphore {
    private let dispatchSemaphore = DispatchSemaphore(value: 1)

    func lock(_ body: () -> Void) {
        _ = dispatchSemaphore.wait(timeout: .distantFuture)
        defer { dispatchSemaphore.signal() }
        body()
    }
}

final class SendResult {
    let semaphore = DispatchSemaphore(value: 0)
    var success = false
}

final class TransceiveResult {
    let semaphore = DispatchSemaphore(value: 0)
    var response: [UInt8]?
    var error: Error?
}

extension ReaderModel: NFCTagReaderSessionDelegate {
    nonisolated func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    nonisolated func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard let tag = tags.first else { return }
        DispatchQueue.main.async {
            self.handleTagDiscovered(tag, session: session)
        }
    }

    nonisolated func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        DispatchQueue.main.async {
            if self.nfcSession === session {
                self.nfcSession = nil
            }
            if let nfcError = error as? NFCReaderError,
               nfcError.code != .readerSessionInvalidationErrorUserCanceled {
                self.disconnectCard("Card connection lost", keepSession: false)
            }
        }
    }
}

extension ReaderModel: URLSessionWebSocketDelegate {
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        receiveNextMessage(task: webSocketTask)
        DispatchQueue.main.async {
            guard self.webSocket === webSocketTask else { return }
            let generation = self.connectionGeneration
            self.addLog("WebSocket open. Authenticating...")
            let auth = jsonMessage([
                "action": "auth",
                "role": "reader",
                "password": Self.appPassword
            ])
            if !self.sendSocketText(auth) {
                self.connectionLost(generation, "Authentication send failed")
                return
            }
            self.handshakeTask?.cancel()
            self.handshakeTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, generation == self.connectionGeneration, !self.isAuthenticated else { return }
                self.connectionLost(generation, "Authentication timed out")
            }
        }
    }

    nonisolated private func receiveNextMessage(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            DispatchQueue.main.async {
                let generation = self.connectionGeneration
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        if generation == self.connectionGeneration && !self.destroyed {
                            self.handleSocketText(text, generation: generation)
                        }
                    case .data(let data):
                        if generation == self.connectionGeneration && !self.destroyed,
                           case .connected = self.webSocketStatus {
                            let command = [UInt8](data)
                            DispatchQueue.global(qos: .userInitiated).async {
                                self.handleRelayCommand(command, socketTask: task, socketGeneration: generation)
                            }
                        }
                    @unknown default:
                        break
                    }
                    self.receiveNextMessage(task: task)
                case .failure:
                    if generation == self.connectionGeneration {
                        self.connectionLost(generation, "WebSocket error")
                    }
                }
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil, task is URLSessionWebSocketTask else { return }
        DispatchQueue.main.async {
            guard task === self.webSocket else { return }
            self.connectionLost(self.connectionGeneration, "WebSocket error")
        }
    }
}
