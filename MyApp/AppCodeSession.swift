import Foundation

enum AppCodeResult {
    case queued
    case notQueued
    case invalid
    case stale
}

struct AppCodePrompt: Equatable {
    let token: Int
    var cardGeneration: Int?
}

final class AppCodeSession {
    private var initialCompleted: Bool
    private let markInitialCompleted: () -> Void
    private var nextToken = 0
    private var submitting = false
    private var prompts: [AppCodePrompt] = []
    private var seenRequestIds = Set<String>()

    var promptToken: Int? {
        prompts.first?.token
    }

    init(initialCompleted: Bool = false, markInitialCompleted: @escaping () -> Void = {}) {
        self.initialCompleted = initialCompleted
        self.markInitialCompleted = markInitialCompleted
    }

    func cardConnected(_ generation: Int) {
        prompts.removeAll { $0.cardGeneration != nil }
        if !initialCompleted {
            nextToken += 1
            prompts.append(AppCodePrompt(token: nextToken, cardGeneration: generation))
        }
    }

    func clearCard() {
        prompts.removeAll { $0.cardGeneration != nil }
    }

    func requestPrompt(_ event: [String: Any], authenticated: Bool, room: String) -> Bool {
        if !authenticated || (event["action"] as? String) != "request_app_code" { return false }
        if event.keys.contains("room") {
            let roomValue = event["room"]
            if !(roomValue is String) || (roomValue as? String) != room { return false }
        }
        guard let requestId = event["request_id"] as? String else { return false }
        if requestId.isEmpty || requestId.count > 128 || !seenRequestIds.insert(requestId).inserted { return false }
        nextToken += 1
        prompts.append(AppCodePrompt(token: nextToken))
        return true
    }

    func submit(_ token: Int, _ code: String, _ enqueue: (String) -> Bool) -> AppCodeResult {
        guard let prompt = prompts.first, prompt.token == token, !submitting else { return .stale }
        if !isValidAppCode(code) { return .invalid }
        submitting = true
        let accepted: Bool
        do {
            accepted = try enqueue(code)
        } catch {
            accepted = false
        }
        submitting = false
        if prompts.first != prompt { return .stale }
        if !accepted { return .notQueued }
        prompts.removeFirst()
        if prompt.cardGeneration != nil && !initialCompleted {
            initialCompleted = true
            markInitialCompleted()
        }
        return .queued
    }
}

func parseServerJson(_ text: String) -> [String: Any]? {
    guard let data = text.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data),
          let dict = json as? [String: Any] else { return nil }
    return dict
}

func isValidAppCode(_ value: String) -> Bool {
    value.count == 4 && value.allSatisfy { ("0"..."9").contains($0) }
}

func appCodeMessage(room: String, code: String) -> String {
    jsonMessage(["action": "app_code", "room": room, "code": code])
}

func jsonMessage(_ dictionary: [String: Any]) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: dictionary),
          let text = String(data: data, encoding: .utf8) else { return "{}" }
    return text
}

final class AppCodePreferences {
    static let initialCompletedKey = "initial_app_code_queued"
    private let defaults: UserDefaults

    var initialCompleted: Bool {
        defaults.bool(forKey: Self.initialCompletedKey)
    }

    init(defaults: UserDefaults = .standard) {
        defaults.register(defaults: [Self.initialCompletedKey: false])
        self.defaults = defaults
    }

    func markInitialCompleted() {
        defaults.set(true, forKey: Self.initialCompletedKey)
    }
}
