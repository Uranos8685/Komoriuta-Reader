import SwiftUI
import AVFoundation
import Combine

struct RootView: View {
    @EnvironmentObject var settings: AppSettings
    var body: some View {
        NavigationStack {
            if settings.isConfigured { LibraryListView() } else { SettingsView(firstRun: true) }
        }
        // APIキーが入った瞬間にライブラリへ切り替える
        .id(settings.isConfigured)
    }
}

// MARK: - ライブラリ

struct LibraryListView: View {
    @StateObject private var playlist = PlaylistStore.shared
    @State private var libraries: [KLibrary] = []
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            Section {
                NavigationLink { PlaylistView() } label: {
                    Label("プレイリスト（\(playlist.items.count)冊）", systemImage: "list.bullet")
                }
            }
            Section("ライブラリ") {
                ForEach(libraries) { lib in
                    NavigationLink(lib.name ?? "ライブラリ \(lib.id)") { SeriesGridView(library: lib) }
                }
            }
            Section { NavigationLink("設定") { SettingsView(firstRun: false) } }
        }
        .navigationTitle("Komoriuta-Reader")
        .task { await load() }
    }

    private func load() async {
        do { libraries = try await KavitaClient.shared.libraries(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct SeriesGridView: View {
    let library: KLibrary
    @StateObject private var playlist = PlaylistStore.shared
    @State private var series: [KSeries] = []
    @State private var error: String?
    @State private var loading = true

    var body: some View {
        ScrollView {
            if loading { ProgressView().padding() }
            if let error { Text(error).foregroundStyle(.red) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 48), count: 6), spacing: 60) {
                ForEach(series) { s in
                    NavigationLink { SeriesDetailView(series: s) } label: {
                        CoverImage(seriesID: s.id)
                            .frame(width: 220, height: 320)
                            .overlay(alignment: .topTrailing) {
                                if playlist.contains(s.id) {
                                    Image(systemName: "text.badge.checkmark").padding(8)
                                        .background(.black.opacity(0.6), in: Circle()).padding(6)
                                }
                            }
                    }
                    .buttonStyle(.card)   // フォーカス時に浮き上がる
                    .overlay(alignment: .bottom) {
                        Text(s.name ?? "").font(.caption).lineLimit(2).frame(width: 220)
                            .offset(y: 56)
                    }
                    .padding(.bottom, 56)
                }
            }
            .padding(48)
        }
        .navigationTitle(library.name ?? "")
        .task {
            do { series = try await KavitaClient.shared.series(libraryID: library.id) }
            catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

struct CoverImage: View {
    let seriesID: Int
    @State private var url: URL?
    var body: some View {
        AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
            .clipped()
            .task { url = try? await KavitaClient.shared.coverURL(seriesID: seriesID) }
    }
}

// MARK: - シリーズ詳細

struct SeriesDetailView: View {
    let series: KSeries
    @EnvironmentObject var settings: AppSettings
    @StateObject private var playlist = PlaylistStore.shared
    @State private var volumes: [KVolume] = []
    @State private var continueChapter: KChapter?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            Section {
                if let c = continueChapter {
                    NavigationLink { PlayerView(chapterID: c.id, seriesID: series.id) } label: {
                        Label("続きから読み上げ（\(c.displayName)）", systemImage: "play.fill")
                    }
                }
                if let first = firstChapter {
                    NavigationLink { PlayerView(chapterID: first.id, seriesID: series.id, fromStart: true) } label: {
                        Label("最初から読み上げ", systemImage: "backward.end.fill")
                    }
                }
                Button {
                    playlist.toggle(seriesID: series.id, name: series.name ?? "")
                } label: {
                    playlist.contains(series.id)
                        ? Label("プレイリストから外す", systemImage: "minus.circle")
                        : Label("プレイリストに追加", systemImage: "plus.circle")
                }
                Picker("読み取り方", selection: Binding(
                    get: { settings.readingMode(seriesID: series.id) },
                    set: { settings.setReadingMode($0, seriesID: series.id) })) {
                    ForEach(ReadingMode.allCases) { Text($0.label).tag($0) }
                }
            }
            ForEach(volumes) { v in
                Section(volumeTitle(v)) {
                    ForEach(v.chapters ?? []) { c in
                        NavigationLink { PlayerView(chapterID: c.id, seriesID: series.id) } label: {
                            HStack {
                                Text(c.displayName)
                                Spacer()
                                if let p = c.pages, p > 0 {
                                    Text("\(c.pagesRead ?? 0) / \(p) ページ").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(series.name ?? "")
        .task {
            do {
                async let v = KavitaClient.shared.volumes(seriesID: series.id)
                async let c = try? KavitaClient.shared.continuePoint(seriesID: series.id)
                volumes = try await v
                continueChapter = await c
            } catch { self.error = error.localizedDescription }
        }
    }

    /// シリーズの最初の章。巻のある本は一番小さい巻から、特別編（-100000）は後回し
    private var firstChapter: KChapter? {
        let sorted = volumes.sorted { a, b in
            func key(_ v: KVolume) -> Double {
                let n = v.minNumber ?? 0
                return n <= -100000 ? Double.greatestFiniteMagnitude : n
            }
            return key(a) < key(b)
        }
        return sorted.lazy.compactMap { v in
            (v.chapters ?? []).min { a, b in
                if (a.isSpecial ?? false) != (b.isSpecial ?? false) { return !(a.isSpecial ?? false) }
                return (Double(a.number ?? "") ?? .greatestFiniteMagnitude) < (Double(b.number ?? "") ?? .greatestFiniteMagnitude)
            }
        }.first
    }

    /// Kavitaの内部用の巻番号（100000 = 巻なし、-100000 = 特別編）は見出しにしない
    private func volumeTitle(_ v: KVolume) -> String {
        let n = v.name ?? ""
        if n == "100000" || n == "-100000" || (v.minNumber ?? 0) >= 100000 || (v.minNumber ?? 0) <= -100000 { return "" }
        if let num = Double(n) { return "\(num.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(num)) : n)巻" }
        return n
    }
}

// MARK: - プレイリスト

struct PlaylistView: View {
    @StateObject private var playlist = PlaylistStore.shared

    var body: some View {
        List {
            if playlist.items.isEmpty {
                Text("本の画面で「プレイリストに追加」を選ぶと、ここに並びます。").foregroundStyle(.secondary)
            } else {
                Section {
                    NavigationLink {
                        PlayerView(playlist: playlist.items, shuffle: playlist.shuffle)
                    } label: {
                        Label(playlist.shuffle ? "シャッフル再生" : "順番に再生",
                              systemImage: playlist.shuffle ? "shuffle" : "play.fill")
                    }
                    Toggle(isOn: $playlist.shuffle) { Label("シャッフル", systemImage: "shuffle") }
                }
                Section {
                    ForEach(Array(playlist.items.enumerated()), id: \.element.id) { i, item in
                        // 長押しで並べ替え・削除
                        Button { } label: {
                            HStack {
                                Text("\(i + 1)").foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                                Text(item.name)
                            }
                        }
                        .contextMenu {
                            Button("上へ") { playlist.move(item, by: -1) }
                            Button("下へ") { playlist.move(item, by: 1) }
                            Button("外す", role: .destructive) { playlist.remove(item) }
                        }
                    }
                } footer: {
                    Text("項目を長押しすると、並べ替えや削除ができます。各本は前回の続きから読み上げます。")
                }
            }
        }
        .navigationTitle("プレイリスト")
    }
}

// MARK: - 再生画面

struct PlayerView: View {
    @StateObject private var session: ReaderSession
    @State private var dim = false
    @State private var now = Date()
    /// 本文エリアにフォーカスがあるとき、リモコンの左右で前後の文へ
    @FocusState private var readingFocused: Bool
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(chapterID: Int, seriesID: Int, fromStart: Bool = false) {
        _session = StateObject(wrappedValue: ReaderSession(chapterID: chapterID, seriesID: seriesID, fromStart: fromStart))
    }

    init(playlist: [PlaylistItem], shuffle: Bool) {
        _session = StateObject(wrappedValue: ReaderSession(playlist: playlist, shuffle: shuffle))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if dim {
                // 真っ暗。どのボタンでも元に戻る
                Button { dim = false } label: { Color.black }.buttonStyle(.plain).ignoresSafeArea()
            } else {
                VStack(spacing: 28) {
                    header
                    readingArea
                    if !session.status.isEmpty { Text(session.status).foregroundStyle(.orange) }
                    controls
                }
                .padding(.horizontal, 80).padding(.vertical, 50)
            }
        }
        .onPlayPauseCommand { session.toggle() }
        .onReceive(tick) { now = $0 }
        .task {
            session.setupRemoteCommands()
            await session.load()
            session.play()
            // 設定がオンなら、少ししたら画面を暗くする
            guard AppSettings.shared.autoDim else { return }
            try? await Task.sleep(for: .seconds(30))
            if session.isPlaying && AppSettings.shared.autoDim { dim = true }
        }
        .onDisappear {
            session.pause()
            session.teardownRemoteCommands()
        }
    }

    private var header: some View {
        HStack {
            Text(session.title).font(.headline).lineLimit(1)
            Spacer()
            if readingFocused {
                Text("◀ ▶ 前後の文へ　▼ 操作ボタン　").font(.caption).foregroundStyle(Color(white: 0.3))
            }
            if let (i, n) = session.queuePosition { Text("\(i) / \(n)冊目　").foregroundStyle(.secondary) }
            Text("ページ \(session.page + 1) / \(max(session.pageCount, 1))")
        }
        .foregroundStyle(Color(white: 0.5))
    }

    /// 左にページ画像、右に文章。左右ボタンで前後の文、下ボタンで操作ボタンへ。
    private var readingArea: some View {
        HStack(alignment: .center, spacing: 48) {
            pageImageView
            pageText
        }
        .frame(maxHeight: .infinity)
        .focusable()
        .focused($readingFocused)
        .onMoveCommand { dir in
            switch dir {
            case .left: session.skip(-1)
            case .right: session.skip(1)
            default: break
            }
        }
        .defaultFocus($readingFocused, true)
    }

    private var pageImageView: some View {
        Group {
            if let img = session.pageImage {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .opacity(0.6)   // 白い紙面がまぶしくないよう控えめに
            } else {
                RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.08))
                    .aspectRatio(0.7, contentMode: .fit)
            }
        }
        .frame(maxWidth: 620, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.4), value: session.pageImage)
    }

    /// ページの文章。読み上げ中の文を明るくし、自動でスクロール。
    private var pageText: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(session.pageSentences.enumerated()), id: \.offset) { i, text in
                        Text(text)
                            .font(.system(size: 38))
                            .foregroundStyle(i == session.sentenceIndex ? Color(white: 0.85) : Color(white: 0.35))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                    if session.pageSentences.isEmpty {
                        Text(session.currentSentence.isEmpty ? " " : session.currentSentence)
                            .font(.system(size: 38)).foregroundStyle(Color(white: 0.6))
                    }
                }
                .padding(.vertical, 20)
            }
            .focusable(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: session.sentenceIndex) { _, i in
                withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo(i, anchor: .center) }
            }
            .onChange(of: session.pageSentences) { _, _ in proxy.scrollTo(session.sentenceIndex, anchor: .center) }
        }
    }

    private var controls: some View {
        HStack(spacing: 36) {
            if session.isPlaylist {
                Button { session.skipBook(-1) } label: { Image(systemName: "backward.end.fill") }
            }
            Button { session.skip(-1) } label: { Image(systemName: "backward.fill") }
            Button { session.toggle() } label: { Image(systemName: session.isPlaying ? "pause.fill" : "play.fill") }
            Button { session.skip(1) } label: { Image(systemName: "forward.fill") }
            if session.isPlaylist {
                Button { session.skipBook(1) } label: { Image(systemName: "forward.end.fill") }
            }
            Menu {
                ForEach(SleepTimerOption.all, id: \.self) { o in Button(o.label) { session.setSleep(o) } }
            } label: { Label(sleepLabel, systemImage: "moon.zzz") }
            Button { dim = true } label: { Label("画面を暗く", systemImage: "eye.slash") }
        }
    }

    private var sleepLabel: String {
        if let end = session.sleepEnd {
            let s = max(0, Int(end.timeIntervalSince(now)))
            return String(format: "あと%d:%02d", s / 60, s % 60)
        }
        return session.sleepOption == .off ? "スリープ" : session.sleepOption.label
    }
}


// MARK: - 設定

struct SettingsView: View {
    var firstRun: Bool
    @EnvironmentObject var s: AppSettings
    @State private var testResult = ""
    @State private var speakers: [VoicevoxSpeaker] = []
    private let preview = AppleSpeechEngine()

    var body: some View {
        Form {
            Section("Kavita") {
                TextField("サーバーURL", text: $s.serverURL)
                SecureField("APIキー（Kavitaのユーザー設定で発行）", text: $s.apiKey)
                Button("接続テスト") {
                    Task {
                        testResult = "確認中…"
                        do { try await KavitaClient.shared.testConnection(); testResult = "接続できました" }
                        catch { testResult = error.localizedDescription }
                    }
                }
                if !testResult.isEmpty { Text(testResult).foregroundStyle(.secondary) }
            }

            Section("声") {
                Picker("読み上げエンジン", selection: $s.engine) {
                    ForEach(SpeechEngineKind.allCases) { Text($0.label).tag($0) }
                }
                Picker("速さ", selection: $s.speed) {
                    ForEach([0.7, 0.75, 0.8, 0.85, 0.9, 1.0, 1.1, 1.2, 1.4], id: \.self) { Text(String(format: "%.2g倍", $0)).tag($0) }
                }
                Picker("文と文の間", selection: $s.pause) {
                    ForEach([0.0, 0.2, 0.4, 0.7, 1.0, 1.5], id: \.self) { Text(String(format: "%.1f秒", $0)).tag($0) }
                }
                Toggle("再生中に画面を自動で暗くする", isOn: $s.autoDim)
                if s.engine == .apple {
                    Picker("声", selection: $s.appleVoiceID) {
                        Text("おまかせ").tag("")
                        ForEach(AppleSpeechEngine.japaneseVoices(), id: \.identifier) { v in
                            Text("\(v.name)\(v.quality == .enhanced || v.quality == .premium ? "（高品質）" : "")").tag(v.identifier)
                        }
                    }
                } else {
                    TextField("VOICEVOXエンジンのURL", text: $s.voicevoxURL)
                    Picker("抑揚", selection: $s.intonation) {
                        ForEach([0.6, 0.8, 1.0, 1.2, 1.4, 1.6], id: \.self) { Text(String(format: "%.1f", $0)).tag($0) }
                    }
                    Picker("音量", selection: $s.voicevoxVolume) {
                        ForEach([1.0, 1.5, 2.0, 2.5, 3.0], id: \.self) { Text(String(format: "%.1f倍", $0)).tag($0) }
                    }
                    NavigationLink {
                        SpeakerPickerView()
                    } label: {
                        HStack {
                            Text("キャラ")
                            Spacer()
                            Text(currentSpeakerLabel).foregroundStyle(.secondary)
                        }
                    }
                }
                Button("試しに読み上げる") { Task { await sample() } }
            }

            if firstRun {
                Section { Text("APIキーを入力すると、ライブラリが表示されます。").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("設定")
        .task(id: s.engine) { if s.engine == .voicevox, speakers.isEmpty { await loadSpeakers() } }
    }

    private var currentSpeakerLabel: String {
        for sp in speakers {
            if let st = sp.styles.first(where: { $0.id == s.voicevoxSpeaker }) {
                return sp.styles.count > 1 ? "\(sp.name)（\(st.name)）" : sp.name
            }
        }
        return "ID \(s.voicevoxSpeaker)"
    }

    private func loadSpeakers() async {
        do { speakers = try await VoicevoxAPI.speakers() }
        catch { testResult = "VOICEVOX: \(error.localizedDescription)" }
    }

    private func sample() async {
        let text = "おやすみなさい。今日も一日お疲れさまでした。"
        if s.engine == .voicevox {
            let e = VoicevoxSpeechEngine()
            do { try await e.speak(text, volume: 1) } catch { testResult = "VOICEVOX: \(error.localizedDescription)" }
        } else {
            try? await preview.speak(text, volume: 1)
        }
    }
}

// MARK: - キャラ選択（VOICEVOX）

struct SpeakerPickerView: View {
    @EnvironmentObject var s: AppSettings
    @State private var speakers: [VoicevoxSpeaker] = []
    @State private var error: String?
    @State private var player = VoicevoxSpeechEngine()

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if speakers.isEmpty && error == nil { ProgressView() }
            ForEach(speakers) { sp in
                Section(sp.name) {
                    ForEach(sp.styles) { st in
                        Button {
                            s.voicevoxSpeaker = st.id
                            Task { await preview() }
                        } label: {
                            HStack {
                                Text(st.name)
                                Spacer()
                                if st.id == s.voicevoxSpeaker {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("キャラを選ぶ")
        .task {
            do { speakers = try await VoicevoxAPI.speakers() }
            catch { self.error = "VOICEVOXにつながりません: \(error.localizedDescription)" }
        }
        .onDisappear { player.stop() }
    }

    /// 選んだ声で一言読み上げる
    private func preview() async {
        player.stop()
        player = VoicevoxSpeechEngine()
        try? await player.speak("おやすみなさい。今夜も、ゆっくり読んでいきますね。", volume: 1)
    }
}
