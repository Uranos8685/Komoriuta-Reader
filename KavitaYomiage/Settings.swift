import Foundation
import Security

enum SpeechEngineKind: String, CaseIterable, Identifiable {
    case apple, voicevox
    var id: String { rawValue }
    var label: String { self == .apple ? "Apple標準の声" : "VOICEVOX" }
}

enum ReadingMode: String, CaseIterable, Identifiable, Codable {
    case auto, novel, manga
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "自動"
        case .novel: return "文章（小説など）"
        case .manga: return "漫画（吹き出し）"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var serverURL: String { didSet { d.set(serverURL, forKey: "serverURL") } }
    @Published var apiKey: String { didSet { Keychain.set(apiKey, for: "apiKey") } }
    @Published var engine: SpeechEngineKind { didSet { d.set(engine.rawValue, forKey: "engine") } }
    @Published var appleVoiceID: String { didSet { d.set(appleVoiceID, forKey: "appleVoiceID") } }
    @Published var voicevoxURL: String { didSet { d.set(voicevoxURL, forKey: "voicevoxURL") } }
    @Published var voicevoxSpeaker: Int { didSet { d.set(voicevoxSpeaker, forKey: "voicevoxSpeaker") } }
    /// 1.0 = 標準
    @Published var speed: Double { didSet { d.set(speed, forKey: "speed") } }
    /// VOICEVOXの抑揚（1.0 = 標準）
    @Published var intonation: Double { didSet { d.set(intonation, forKey: "intonation") } }
    /// 文と文の間の無音（秒）
    @Published var pause: Double { didSet { d.set(pause, forKey: "pause") } }
    /// VOICEVOXの音量（volumeScale、1.0 = エンジン標準）
    @Published var voicevoxVolume: Double { didSet { d.set(voicevoxVolume, forKey: "voicevoxVolume") } }
    /// 再生が始まって30秒たったら画面を真っ暗にする
    @Published var autoDim: Bool { didSet { d.set(autoDim, forKey: "autoDim") } }

    private init() {
        serverURL = d.string(forKey: "serverURL") ?? Self.buildDefault("KYDefaultServerURL")
        apiKey = Keychain.get("apiKey") ?? ""
        engine = SpeechEngineKind(rawValue: d.string(forKey: "engine") ?? "") ?? .voicevox
        appleVoiceID = d.string(forKey: "appleVoiceID") ?? ""
        voicevoxURL = d.string(forKey: "voicevoxURL") ?? Self.buildDefault("KYDefaultVoicevoxURL")
        voicevoxSpeaker = d.object(forKey: "voicevoxSpeaker") as? Int ?? 14   // 冥鳴ひまり
        speed = d.object(forKey: "speed") as? Double ?? 0.85
        intonation = d.object(forKey: "intonation") as? Double ?? 1.4
        pause = d.object(forKey: "pause") as? Double ?? 0.4
        voicevoxVolume = d.object(forKey: "voicevoxVolume") as? Double ?? 2.0
        autoDim = d.object(forKey: "autoDim") as? Bool ?? true
    }

    /// Support/Local.xcconfig で指定した初期値（未指定なら空）
    private static func buildDefault(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    var isConfigured: Bool { !apiKey.isEmpty && URL(string: serverURL) != nil }

    func readingMode(seriesID: Int) -> ReadingMode {
        ReadingMode(rawValue: d.string(forKey: "mode.\(seriesID)") ?? "") ?? .auto
    }
    func setReadingMode(_ m: ReadingMode, seriesID: Int) {
        d.set(m.rawValue, forKey: "mode.\(seriesID)")
        objectWillChange.send()
    }
}

enum Keychain {
    private static let service = "local.kavita.yomiage"
    static func set(_ value: String, for key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
