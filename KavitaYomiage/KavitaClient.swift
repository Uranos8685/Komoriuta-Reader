import Foundation

// MARK: - DTO（Kavita APIのJSONはcamelCase）

struct KLibrary: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let type: Int?   // 0 Manga, 1 Comic, 2 Book, 3 Image, 4 LightNovel, 5 ComicVine
}

struct KSeries: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let libraryId: Int?
    let pages: Int?
    let pagesRead: Int?
}

struct KChapter: Decodable, Identifiable, Hashable {
    let id: Int
    let range: String?
    let number: String?
    let title: String?
    let titleName: String?
    let pages: Int?
    let pagesRead: Int?
    let volumeId: Int?
    let isSpecial: Bool?

    var displayName: String {
        if let t = titleName, !t.isEmpty { return t }
        if let t = title, !t.isEmpty { return t }
        if let r = range, !r.isEmpty, r != "-100000" { return r }
        return "チャプター \(id)"
    }
}

struct KVolume: Decodable, Identifiable, Hashable {
    let id: Int
    let name: String?
    let minNumber: Double?
    let seriesId: Int?
    let chapters: [KChapter]?
}

struct KChapterInfo: Decodable {
    let volumeId: Int
    let seriesId: Int
    let libraryId: Int
    let libraryType: Int?
    let pages: Int
    let seriesName: String?
    let title: String?
    let chapterTitle: String?
}

struct KProgress: Codable {
    var volumeId: Int
    var chapterId: Int
    var pageNum: Int
    var seriesId: Int
    var libraryId: Int
    var bookScrollId: String?
}

private struct KUser: Decodable { let token: String }

enum KavitaError: LocalizedError {
    case badURL, http(Int, String), notConfigured
    var errorDescription: String? {
        switch self {
        case .badURL: return "サーバーURLが正しくありません"
        case .notConfigured: return "サーバーURLとAPIキーを設定してください"
        case .http(let code, let path):
            return code == 401 ? "認証に失敗しました（APIキーを確認してください）" : "サーバーエラー \(code)（\(path)）"
        }
    }
}

// MARK: - Client

actor KavitaClient {
    static let shared = KavitaClient()

    private var token: String?
    private var configKey = ""
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.requestCachePolicy = .useProtocolCachePolicy
        return URLSession(configuration: c)
    }()

    private func config() async throws -> (URL, String) {
        let (s, k) = await MainActor.run { (AppSettings.shared.serverURL, AppSettings.shared.apiKey) }
        guard !k.isEmpty else { throw KavitaError.notConfigured }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed), url.scheme != nil else { throw KavitaError.badURL }
        if configKey != trimmed + k { token = nil; configKey = trimmed + k }
        return (url, k)
    }

    private func url(_ base: URL, _ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { throw KavitaError.badURL }
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let u = c.url else { throw KavitaError.badURL }
        return u
    }

    private func authenticate() async throws -> String {
        if let token { return token }
        let (base, key) = try await config()
        var req = URLRequest(url: try url(base, "api/Plugin/authenticate", ["apiKey": key, "pluginName": "Komoriuta-Reader"]))
        req.httpMethod = "POST"
        let (data, resp) = try await session.data(for: req)
        try check(resp, "authenticate")
        let t = try JSONDecoder().decode(KUser.self, from: data).token
        token = t
        return t
    }

    private func check(_ resp: URLResponse, _ path: String) throws {
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) {
            throw KavitaError.http(h.statusCode, path)
        }
    }

    /// 認証付きリクエスト。401なら1回だけトークンを取り直す。
    private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil) async throws -> Data {
        for attempt in 0..<2 {
            let (base, _) = try await config()
            let t = try await authenticate()
            var req = URLRequest(url: try url(base, path, query))
            req.httpMethod = method
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let (data, resp) = try await session.data(for: req)
            if (resp as? HTTPURLResponse)?.statusCode == 401, attempt == 0 { token = nil; continue }
            try check(resp, path)
            return data
        }
        throw KavitaError.http(401, path)
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send("GET", path, query: query))
    }

    // MARK: API

    func testConnection() async throws { token = nil; _ = try await authenticate() }

    func libraries() async throws -> [KLibrary] { try await get("api/Library/libraries") }

    func series(libraryID: Int) async throws -> [KSeries] {
        let filter: [String: Any] = [
            "id": 0,
            "statements": [["comparison": 5, "field": 19, "value": "\(libraryID)"]],   // Libraries contains
            "combination": 1,
            "sortOptions": ["sortField": 1, "isAscending": true],                     // SortName
            "limitTo": 0,
        ]
        let body = try JSONSerialization.data(withJSONObject: filter)
        let data = try await send("POST", "api/Series/v2", query: ["PageNumber": "1", "PageSize": "1000"], body: body)
        return try JSONDecoder().decode([KSeries].self, from: data)
    }

    func volumes(seriesID: Int) async throws -> [KVolume] { try await get("api/Series/volumes", ["seriesId": "\(seriesID)"]) }

    func continuePoint(seriesID: Int) async throws -> KChapter { try await get("api/Reader/continue-point", ["seriesId": "\(seriesID)"]) }

    func chapterInfo(chapterID: Int) async throws -> KChapterInfo {
        try await get("api/Reader/chapter-info", ["chapterId": "\(chapterID)", "extractPdf": "true"])
    }

    /// ページ画像（PDFもKavita側で画像化させる）。pageは0始まり。
    func pageImage(chapterID: Int, page: Int) async throws -> Data {
        let (_, key) = try await config()
        return try await send("GET", "api/Reader/image", query: ["chapterId": "\(chapterID)", "page": "\(page)", "apiKey": key, "extractPdf": "true"])
    }

    func coverURL(seriesID: Int) async throws -> URL {
        let (base, key) = try await config()
        return try url(base, "api/Image/series-cover", ["seriesId": "\(seriesID)", "apiKey": key])
    }

    func progress(chapterID: Int) async throws -> KProgress? {
        let data = try await send("GET", "api/Reader/get-progress", query: ["chapterId": "\(chapterID)"])
        if data.isEmpty { return nil }
        return try? JSONDecoder().decode(KProgress.self, from: data)
    }

    func saveProgress(_ p: KProgress) async throws {
        _ = try await send("POST", "api/Reader/progress", body: try JSONEncoder().encode(p))
    }

    /// 次のチャプターID（なければnil）
    func nextChapter(seriesID: Int, volumeID: Int, chapterID: Int) async throws -> Int? {
        let data = try await send("GET", "api/Reader/next-chapter", query: ["seriesId": "\(seriesID)", "volumeId": "\(volumeID)", "currentChapterId": "\(chapterID)"])
        guard let s = String(data: data, encoding: .utf8), let id = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0 else { return nil }
        return id
    }
}
