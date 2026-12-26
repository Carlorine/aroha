import Foundation

/// What the user filled in. The addresses and models are ordinary settings; the keys are only in `Credentials`.
public struct AISettings: Sendable, Equatable {
    public var address = ""
    public var key: String?
    public var chatModel = ""
    public var speechModel = ""
    /// Speech recognition has its own address and key.
    public var separateSpeech = false
    public var speechAddress = ""
    public var speechKey: String?

    public init() {}

    public static let defaultAddress = "https://api.openai.com/v1"
    /// The one model of OpenAI's that returns times.
    public static let defaultSpeechModel = "whisper-1"
    private static let keyName = "ai.key", speechKeyName = "ai.speechKey"

    public static func load() -> AISettings {
        var settings = AISettings()
        settings.address = Settings.string(.aiAddress, default: "")
        settings.chatModel = Settings.string(.aiChatModel, default: "")
        settings.speechModel = Settings.string(.aiSpeechModel, default: "")
        settings.separateSpeech = Settings.bool(.aiSeparateSpeech, default: false)
        settings.speechAddress = Settings.string(.aiSpeechAddress, default: "")
        settings.key = Credentials.secret(keyName)
        settings.speechKey = Credentials.secret(speechKeyName)
        return settings
    }

    public func save() {
        Settings.set(.aiAddress, Self.withoutAccount(address))
        Settings.set(.aiChatModel, chatModel)
        Settings.set(.aiSpeechModel, speechModel)
        Settings.set(.aiSeparateSpeech, separateSpeech)
        Settings.set(.aiSpeechAddress, Self.withoutAccount(speechAddress))
        for (name, key) in [(Self.keyName, key), (Self.speechKeyName, speechKey)] {
            let key = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if key != Credentials.secret(name) ?? "" { Credentials.setSecret(name, key.isEmpty ? nil : key) }
        }
    }

    /// Settings are exported as they are: a password or key typed into the address must not get there. What can't be told
    /// apart from one is not stored; "https://" takes its place, because nothing at all would mean `defaultAddress`.
    private static func withoutAccount(_ typed: String) -> String {
        guard typed.contains(/[@?#]/) else { return typed }
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines), scheme = "https://"
        let isWhole = text.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:\/\//) != nil
        guard var parts = URLComponents(string: isWhole ? text : scheme + text) else { return scheme }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        guard let clean = parts.string, !clean.contains("@"), base(clean) != nil else { return scheme }
        return isWhole ? clean : String(clean.dropFirst(scheme.count))
    }

    public func isFilledIn(_ use: AIService.Use) -> Bool { endpoint(use) != nil }

    private func service(_ use: AIService.Use) -> URL? {
        let typed = (use == .speech && separateSpeech ? speechAddress : address).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.base(typed.isEmpty ? Self.defaultAddress : typed)
    }

    /// The speech model that is used when none is typed in. nil: only the user knows what this service calls its own.
    public var knownSpeechModel: String? { service(.speech)?.host == "api.openai.com" ? Self.defaultSpeechModel : nil }

    /// Where a request goes, nil while something is missing.
    func endpoint(_ use: AIService.Use) -> AIEndpoint? {
        guard let base = service(use) else { return nil }
        let own = use == .speech && separateSpeech
        let isOpenAI = base.host == "api.openai.com"
        let key = (own ? speechKey : key).flatMap { $0.isEmpty ? nil : $0 }
        // A service at home often has none.
        if key == nil, isOpenAI { return nil }
        // It becomes a header.
        if let key, !key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) { return nil }
        var model = (use == .chat ? chatModel : speechModel).trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty, use == .speech { model = knownSpeechModel ?? "" }
        return model.isEmpty ? nil : AIEndpoint(base: base, key: key, model: model)
    }

    /// The address up to and including the version: "api.example.com" → "https://api.example.com/v1". Also takes the
    /// address of one of the calls, as documentation often prints it.
    static func base(_ typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            guard text.range(of: "^https?[:/]", options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
            text = (isNearby(text) ? "http://" : "https://") + text
        }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        func trim() { while parts.path.hasSuffix("/") { parts.path.removeLast() } }
        trim()
        for call in ["/chat/completions", "/audio/transcriptions", "/models"] where parts.path.hasSuffix(call) { parts.path.removeLast(call.count) }
        trim()
        if !parts.path.split(separator: "/").contains(where: { $0.contains(/^v\d/) }) { parts.path += "/v1" }
        return parts.url
    }

    /// On this Mac or in the local network, where nobody has a certificate.
    private static func isNearby(_ text: String) -> Bool {
        let host = text.prefix { $0 != "/" && $0 != ":" }.lowercased()
        return host == "localhost" || host.hasSuffix(".local") || !host.contains(".") || host.contains(/^\d+\.\d+\.\d+\.\d+$/)
    }
}

struct AIEndpoint: Hashable, Sendable {
    let base: URL
    let key: String?
    let model: String

    func request(_ path: String, timeout: Double) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(ArohaClientInfo.userAgent, forHTTPHeaderField: "User-Agent")
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }
}

/// 16-bit mono sound at 16 kHz, what speech models work with inside.
public enum WaveFile {
    public static let rate = 16_000

    public static func data(_ samples: [Int16]) -> Data {
        let bytes = UInt32(samples.count * 2)
        var data = Data(capacity: 44 + samples.count * 2)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data += Data("RIFF".utf8)
        add(36 + bytes)
        data += Data("WAVEfmt ".utf8)
        add(UInt32(16))
        add(UInt16(1)) // PCM
        add(UInt16(1)) // channels
        add(UInt32(rate))
        add(UInt32(rate * 2))
        add(UInt16(2))
        add(UInt16(16))
        data += Data("data".utf8)
        add(bytes)
        // Every Mac is little-endian.
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
