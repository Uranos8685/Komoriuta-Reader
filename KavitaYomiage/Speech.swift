import Foundation
import AVFoundation

/// 1文を読み上げ、終わったら戻る。stop()で途中終了。
@MainActor
protocol SpeechEngine: AnyObject {
    func speak(_ text: String, volume: Float) async throws
    func prefetch(_ texts: [String])
    /// これ以外の、まだ終わっていない合成を取り消す
    func keepOnly(_ texts: [String])
    func stop()
}

/// 一度だけresumeできるcontinuationの入れ物
@MainActor
final class Waiter {
    private var cont: CheckedContinuation<Void, Error>?
    func wait() async throws { try await withCheckedThrowingContinuation { cont = $0 } }
    func finish(_ error: Error? = nil) {
        guard let c = cont else { return }
        cont = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}

// MARK: - Apple標準

@MainActor
final class AppleSpeechEngine: NSObject, SpeechEngine, @preconcurrency AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var waiter: Waiter?

    override init() {
        super.init()
        synth.delegate = self
    }

    static func japaneseVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("ja") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }

    func speak(_ text: String, volume: Float) async throws {
        let s = AppSettings.shared
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(identifier: s.appleVoiceID) ?? Self.japaneseVoices().first ?? AVSpeechSynthesisVoice(language: "ja-JP")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(s.speed)
        u.volume = volume
        u.postUtteranceDelay = s.pause
        let w = Waiter()
        waiter = w
        synth.speak(u)
        try await w.wait()
    }

    func prefetch(_ texts: [String]) {}
    func keepOnly(_ texts: [String]) {}

    func stop() {
        synth.stopSpeaking(at: .immediate)
        waiter?.finish(CancellationError())
        waiter = nil
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { waiter?.finish(); waiter = nil }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { waiter?.finish(CancellationError()); waiter = nil }
}

// MARK: - VOICEVOX（家庭内のVOICEVOXエンジンにHTTPで合成させる）

struct VoicevoxSpeaker: Decodable, Identifiable {
    struct Style: Decodable, Identifiable { let name: String; let id: Int }
    let name: String
    let styles: [Style]
    var id: String { name }
}

@MainActor
enum VoicevoxAPI {
    static func base() throws -> URL {
        let s = AppSettings.shared.voicevoxURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let u = URL(string: s), u.scheme != nil else { throw KavitaError.badURL }
        return u
    }

    static func speakers() async throws -> [VoicevoxSpeaker] {
        let (d, r) = try await URLSession.shared.data(from: try base().appendingPathComponent("speakers"))
        try ok(r)
        return try JSONDecoder().decode([VoicevoxSpeaker].self, from: d)
    }

    nonisolated static func synthesize(base b: URL, _ text: String, speaker: Int, speed: Double, intonation: Double, pause: Double, volume: Double) async throws -> Data {
        var q = URLComponents(url: b.appendingPathComponent("audio_query"), resolvingAgainstBaseURL: false)!
        q.queryItems = [.init(name: "text", value: text), .init(name: "speaker", value: "\(speaker)")]
        var r1 = URLRequest(url: q.url!); r1.httpMethod = "POST"; r1.timeoutInterval = 60
        let (qd, qr) = try await URLSession.shared.data(for: r1)
        try ok(qr)
        guard var query = try JSONSerialization.jsonObject(with: qd) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        query["speedScale"] = speed
        query["intonationScale"] = intonation
        query["postPhonemeLength"] = pause
        query["volumeScale"] = volume
        var s = URLComponents(url: b.appendingPathComponent("synthesis"), resolvingAgainstBaseURL: false)!
        s.queryItems = [.init(name: "speaker", value: "\(speaker)")]
        var r2 = URLRequest(url: s.url!); r2.httpMethod = "POST"; r2.timeoutInterval = 120
        r2.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r2.httpBody = try JSONSerialization.data(withJSONObject: query)
        let (wav, sr) = try await URLSession.shared.data(for: r2)
        try ok(sr)
        return wav
    }

    nonisolated private static func ok(_ r: URLResponse) throws {
        if let h = r as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw KavitaError.http(h.statusCode, "VOICEVOX") }
    }
}

@MainActor
final class VoicevoxSpeechEngine: NSObject, SpeechEngine, AVAudioPlayerDelegate {
    private var cache: [String: Task<Data, Error>] = [:]
    /// 合成が終わったもの（取り消さずに残す）
    private var ready: Set<String> = []
    private var order: [String] = []
    private var player: AVAudioPlayer?
    private var waiter: Waiter?

    /// 声や速さを変えたら別の音声になるよう、設定もキーに含める
    private func key(_ text: String) -> String {
        let s = AppSettings.shared
        return "\(s.voicevoxSpeaker)|\(s.speed)|\(s.intonation)|\(s.pause)|\(s.voicevoxVolume)|\(text)"
    }

    private func audio(for text: String) -> Task<Data, Error> {
        let k = key(text)
        if let t = cache[k] { return t }
        let s = AppSettings.shared
        let (sp, speed, inton, pause, vol) = (s.voicevoxSpeaker, s.speed, s.intonation, s.pause, s.voicevoxVolume)
        let base = try? VoicevoxAPI.base()
        let t = Task.detached {
            guard let base else { throw KavitaError.badURL }
            return try await VoicevoxAPI.synthesize(base: base, text, speaker: sp, speed: speed, intonation: inton, pause: pause, volume: vol)
        }
        cache[k] = t
        order.append(k)
        if order.count > 16 { let old = order.removeFirst(); cache[old] = nil; ready.remove(old) }
        Task { [weak self] in
            if (try? await t.value) != nil, self?.cache[k] != nil { self?.ready.insert(k) }
        }
        return t
    }

    func prefetch(_ texts: [String]) { for t in texts { _ = audio(for: t) } }

    func keepOnly(_ texts: [String]) {
        let keep = Set(texts.map(key))
        for (k, t) in cache where !keep.contains(k) && !ready.contains(k) {
            t.cancel()
            cache[k] = nil
            order.removeAll { $0 == k }
        }
    }

    func speak(_ text: String, volume: Float) async throws {
        let data = try await audio(for: text).value
        try Task.checkCancellation()
        let p = try AVAudioPlayer(data: data)
        p.delegate = self
        p.volume = volume
        player = p
        let w = Waiter()
        waiter = w
        p.play()
        try await w.wait()
    }

    func stop() {
        player?.stop()
        player = nil
        waiter?.finish(CancellationError())
        waiter = nil
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) { waiter?.finish(); waiter = nil }
    func audioPlayerDecodeErrorDidOccur(_ p: AVAudioPlayer, error: Error?) { waiter?.finish(error); waiter = nil }
}
