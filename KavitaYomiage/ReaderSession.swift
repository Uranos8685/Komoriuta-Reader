import Foundation
import SwiftUI
import UIKit
import ImageIO
import MediaPlayer

/// どこまで読んだか（文単位）を端末内に保存
struct LocalPosition: Codable { var page: Int; var sentence: Int; var updated: Date }

enum ProgressStore {
    private static let d = UserDefaults.standard
    static func get(_ chapterID: Int) -> LocalPosition? {
        guard let data = d.data(forKey: "pos.\(chapterID)") else { return nil }
        return try? JSONDecoder().decode(LocalPosition.self, from: data)
    }
    static func set(_ chapterID: Int, page: Int, sentence: Int) {
        let p = LocalPosition(page: page, sentence: sentence, updated: Date())
        d.set(try? JSONEncoder().encode(p), forKey: "pos.\(chapterID)")
    }
}

enum SleepTimerOption: Hashable {
    case off, minutes(Int), endOfChapter
    var label: String {
        switch self {
        case .off: return "オフ"
        case .minutes(let m): return "\(m)分"
        case .endOfChapter: return "この章の終わり"
        }
    }
    static let all: [SleepTimerOption] = [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .minutes(90), .endOfChapter]
}

/// 1ページぶんの読み込み結果（画面表示用の画像と、OCRした文）
struct PageResult: @unchecked Sendable {
    let sentences: [String]
    let image: CGImage?

    /// 表示用に縮小した画像を作る（メインスレッド外で）
    static func thumbnail(_ data: Data, maxPixel: Int = 1800) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

@MainActor
final class ReaderSession: ObservableObject {
    // 表示用
    @Published var title = ""
    @Published var page = 0
    @Published var pageCount = 0
    @Published var sentenceIndex = 0
    @Published var currentSentence = ""
    /// いまのページの全文（画面表示用）
    @Published var pageSentences: [String] = []
    /// いまのページの画像（画面表示用）
    @Published var pageImage: UIImage?
    /// プレイリスト再生中なら「何冊目 / 全何冊」
    @Published var queuePosition: (Int, Int)?
    @Published var isPlaying = false
    @Published var status = ""
    @Published var sleepOption: SleepTimerOption = .off
    @Published var sleepEnd: Date?

    private(set) var chapterID: Int
    private var seriesID: Int
    /// プレイリスト再生のときの順番
    private var queue: [PlaylistItem] = []
    private var queueIndex = 0
    private var info: KChapterInfo?
    private var sentences: [Int: [String]] = [:]
    private var images: [Int: UIImage] = [:]
    private var ocrTasks: [Int: Task<PageResult, Error>] = [:]
    private var loop: Task<Void, Never>?
    /// スキップ連打のあと、少し待ってから読み上げを再開するためのタスク
    private var resumeTask: Task<Void, Never>?
    private var engine: SpeechEngine?
    private var lastSyncedPage = -1
    private let fadeSeconds: Double = 60

    /// true なら保存済みの位置を無視して1ページ目の最初から読む
    private var fromStart = false

    init(chapterID: Int, seriesID: Int, fromStart: Bool = false) {
        self.chapterID = chapterID
        self.seriesID = seriesID
        self.fromStart = fromStart
    }

    /// プレイリストから再生（各本は続きから）
    init(playlist: [PlaylistItem], shuffle: Bool) {
        queue = shuffle ? playlist.shuffled() : playlist
        seriesID = queue.first?.seriesID ?? 0
        chapterID = 0
        queuePosition = queue.isEmpty ? nil : (1, queue.count)
    }

    var isPlaylist: Bool { !queue.isEmpty }

    private var mode: ReadingMode {
        let m = AppSettings.shared.readingMode(seriesID: seriesID)
        if m != .auto { return m }
        // ライブラリ種別が Manga(0) / Comic(1) / ComicVine(5) なら漫画モード
        return [0, 1, 5].contains(info?.libraryType ?? 2) ? .manga : .novel
    }

    // MARK: 読み込み・再開位置

    func load() async {
        status = "読み込み中…"
        do {
            if chapterID == 0 {
                // 0 = シリーズの「続きから」の章を探す
                chapterID = try await KavitaClient.shared.continuePoint(seriesID: seriesID).id
            }
            let i = try await KavitaClient.shared.chapterInfo(chapterID: chapterID)
            info = i
            pageCount = i.pages
            // シリーズ名と章名が同じなら1回だけ表示
            var parts: [String] = []
            for t in [i.seriesName, i.title].compactMap({ $0 }) where !t.isEmpty && !parts.contains(t) { parts.append(t) }
            title = parts.joined(separator: " — ")
            let remote = fromStart ? nil : try? await KavitaClient.shared.progress(chapterID: chapterID)
            let local = fromStart ? nil : ProgressStore.get(chapterID)
            if fromStart {
                page = 0; sentenceIndex = 0
                fromStart = false
            } else if let local, remote == nil || remote!.pageNum == local.page {
                page = local.page; sentenceIndex = local.sentence
            } else if let remote {
                // 他の端末で読み進めた場合はそのページの頭から
                page = remote.pageNum >= i.pages ? 0 : remote.pageNum; sentenceIndex = 0
            }
            lastSyncedPage = page
            status = ""
            updateNowPlaying()
        } catch {
            status = error.localizedDescription
        }
    }

    // MARK: 再生制御

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard info != nil, loop == nil, resumeTask == nil else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        prepareEngine()
        isPlaying = true
        UIApplication.shared.isIdleTimerDisabled = true
        if case .minutes(let m) = sleepOption, sleepEnd == nil { sleepEnd = Date().addingTimeInterval(Double(m) * 60) }
        loop = Task { await runLoop() }
        updateNowPlaying()
    }

    /// 合成済み音声のキャッシュを生かすため、エンジンは種類が変わったときだけ作り直す
    private func prepareEngine() {
        let wantVoicevox = AppSettings.shared.engine == .voicevox
        if wantVoicevox, engine is VoicevoxSpeechEngine { return }
        if !wantVoicevox, engine is AppleSpeechEngine { return }
        engine = wantVoicevox ? VoicevoxSpeechEngine() : AppleSpeechEngine()
    }

    func pause() {
        resumeTask?.cancel(); resumeTask = nil
        loop?.cancel(); loop = nil
        engine?.stop()
        isPlaying = false
        UIApplication.shared.isIdleTimerDisabled = false
        saveProgress(force: true)
        updateNowPlaying()
    }

    /// 前後の文へ。読み上げ中なら、連打が止まってから0.3秒後に新しい位置から読み始める。
    func skip(_ delta: Int) {
        let wasPlaying = isPlaying
        loop?.cancel(); loop = nil
        engine?.stop()
        var s = sentenceIndex + delta
        if s < 0 {
            if page > 0 { page -= 1; s = max(0, (sentences[page]?.count ?? 1) - 1) } else { s = 0 }
        } else if let c = sentences[page]?.count, s >= c, page + 1 < pageCount {
            page += 1; s = 0
        }
        sentenceIndex = s
        currentSentence = sentences[page]?[safe: s] ?? ""
        pageSentences = sentences[page] ?? []
        pageImage = images[page]
        saveProgress(force: false)
        guard wasPlaying else { return }
        // 行き先の文の音声をすぐ作り始め、通り過ぎた文の合成は取り消す
        if let list = sentences[page] {
            let want = Array(list.dropFirst(s).prefix(4))
            engine?.keepOnly(want + list.dropFirst(max(0, s - 1)).prefix(1))
            engine?.prefetch(want)
        }
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.resumeTask = nil
            self.loop = Task { await self.runLoop() }
        }
    }

    func setSleep(_ option: SleepTimerOption) {
        sleepOption = option
        if case .minutes(let m) = option { sleepEnd = Date().addingTimeInterval(Double(m) * 60) } else { sleepEnd = nil }
    }

    private func runLoop() async {
        while !Task.isCancelled {
            // スリープタイマー
            if let end = sleepEnd, Date() >= end { finishBySleep(); return }

            guard let list = await sentencesFor(page) else { return }
            if pageSentences != list { pageSentences = list }
            if pageImage !== images[page] { pageImage = images[page] }
            prefetchAhead(list)

            if sentenceIndex >= list.count {
                if page + 1 < pageCount {
                    page += 1; sentenceIndex = 0
                    saveProgress(force: false)
                    continue
                }
                // 章の終わり → 既読にして次の章へ
                await completeChapter()
                if sleepOption == .endOfChapter { finishBySleep(); return }
                if let next = await nextChapter() {
                    switchTo(chapter: next)
                } else if queueIndex + 1 < queue.count {
                    moveQueue(to: queueIndex + 1)   // プレイリストの次の本へ
                } else {
                    status = "最後まで読みました"; pause(); return
                }
                await load()
                continue
            }

            currentSentence = list[sentenceIndex]
            do {
                try await engine?.speak(currentSentence, volume: currentVolume())
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }   // スキップで止めた場合
                status = "読み上げエラー: \(error.localizedDescription)"
                if AppSettings.shared.engine == .voicevox, !(engine is AppleSpeechEngine) {
                    status += "（Apple標準の声に切り替えます）"
                    engine = AppleSpeechEngine()
                    continue
                }
                pause(); return
            }
            if Task.isCancelled { return }
            sentenceIndex += 1
            ProgressStore.set(chapterID, page: page, sentence: sentenceIndex)
        }
    }

    private func switchTo(chapter: Int) {
        chapterID = chapter
        sentences.removeAll(); images.removeAll(); ocrTasks.values.forEach { $0.cancel() }; ocrTasks.removeAll()
        page = 0; sentenceIndex = 0; pageSentences = []; pageImage = nil; currentSentence = ""
    }

    private func moveQueue(to index: Int) {
        queueIndex = index
        seriesID = queue[index].seriesID
        queuePosition = (index + 1, queue.count)
        switchTo(chapter: 0)
    }

    /// プレイリストの前後の本へ
    func skipBook(_ delta: Int) {
        let target = queueIndex + delta
        guard queue.indices.contains(target) else { return }
        let wasPlaying = isPlaying
        if wasPlaying { pause() }
        moveQueue(to: target)
        Task {
            await load()
            if wasPlaying { play() }
        }
    }

    /// タイマー終了前の1分間で少しずつ小さく
    private func currentVolume() -> Float {
        guard let end = sleepEnd else { return 1 }
        let left = end.timeIntervalSinceNow
        return left >= fadeSeconds ? 1 : Float(max(0.15, left / fadeSeconds))
    }

    private func finishBySleep() {
        status = "スリープタイマーで停止しました"
        sleepEnd = nil
        sleepOption = .off
        pause()
    }

    // MARK: OCR（数ページ先まで先読み）

    private func ocrTask(_ p: Int) -> Task<PageResult, Error> {
        if let t = ocrTasks[p] { return t }
        let id = chapterID, m = mode
        let t = Task.detached(priority: .userInitiated) {
            let data = try await KavitaClient.shared.pageImage(chapterID: id, page: p)
            // 表示用は縮小しておく（メモリ節約）
            let image = PageResult.thumbnail(data)
            let list = try await TextExtractor.sentences(from: data, mode: m)
            return PageResult(sentences: list, image: image)
        }
        ocrTasks[p] = t
        return t
    }

    private func sentencesFor(_ p: Int) async -> [String]? {
        if let s = sentences[p] { return s }
        if sentences.isEmpty { status = "文字を読み取り中…" }
        do {
            let r = try await ocrTask(p).value
            let s = r.sentences
            sentences[p] = s
            images[p] = r.image.map { UIImage(cgImage: $0) }
            if status == "文字を読み取り中…" { status = "" }
            // 古いページは捨てる
            for k in sentences.keys where k < p - 2 { sentences[k] = nil; images[k] = nil; ocrTasks[k] = nil }
            return s
        } catch is CancellationError {
            return nil
        } catch {
            ocrTasks[p] = nil
            status = "ページ\(p + 1)の読み込みに失敗: \(error.localizedDescription)"
            sentences[p] = []   // 飛ばして続行
            return []
        }
    }

    private func prefetchAhead(_ list: [String]) {
        for p in (page + 1)..<min(pageCount, page + 4) { _ = ocrTask(p) }
        let ahead = Array(list.dropFirst(sentenceIndex + 1).prefix(3))
        engine?.prefetch(ahead)
    }

    // MARK: Kavitaへの進捗同期

    private func saveProgress(force: Bool) {
        ProgressStore.set(chapterID, page: page, sentence: sentenceIndex)
        guard let i = info, force || page != lastSyncedPage else { return }
        lastSyncedPage = page
        let p = KProgress(volumeId: i.volumeId, chapterId: chapterID, pageNum: page, seriesId: i.seriesId, libraryId: i.libraryId, bookScrollId: nil)
        Task { try? await KavitaClient.shared.saveProgress(p) }
        updateNowPlaying()
    }

    private func completeChapter() async {
        guard let i = info else { return }
        ProgressStore.set(chapterID, page: 0, sentence: 0)
        let p = KProgress(volumeId: i.volumeId, chapterId: chapterID, pageNum: i.pages, seriesId: i.seriesId, libraryId: i.libraryId, bookScrollId: nil)
        try? await KavitaClient.shared.saveProgress(p)
    }

    private func nextChapter() async -> Int? {
        guard let i = info else { return nil }
        return try? await KavitaClient.shared.nextChapter(seriesID: i.seriesId, volumeID: i.volumeId, chapterID: chapterID)
    }

    // MARK: Now Playing（Siriリモコン・コントロールセンター）

    func setupRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
    }

    func teardownRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        [c.playCommand, c.pauseCommand, c.togglePlayPauseCommand].forEach { $0.removeTarget(nil) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "ページ \(page + 1) / \(pageCount)",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
