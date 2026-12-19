import Foundation

struct PlaylistItem: Codable, Identifiable, Hashable {
    let seriesID: Int
    let name: String
    var id: Int { seriesID }
}

/// プレイリスト（1つ）。端末内に保存。
@MainActor
final class PlaylistStore: ObservableObject {
    static let shared = PlaylistStore()
    private let key = "playlist"

    @Published private(set) var items: [PlaylistItem] = []
    @Published var shuffle: Bool { didSet { UserDefaults.standard.set(shuffle, forKey: "playlist.shuffle") } }

    private init() {
        shuffle = UserDefaults.standard.bool(forKey: "playlist.shuffle")
        if let d = UserDefaults.standard.data(forKey: key),
           let v = try? JSONDecoder().decode([PlaylistItem].self, from: d) { items = v }
    }

    func contains(_ seriesID: Int) -> Bool { items.contains { $0.seriesID == seriesID } }

    func toggle(seriesID: Int, name: String) {
        if contains(seriesID) { items.removeAll { $0.seriesID == seriesID } }
        else { items.append(PlaylistItem(seriesID: seriesID, name: name)) }
        save()
    }

    func remove(_ item: PlaylistItem) { items.removeAll { $0 == item }; save() }

    func move(_ item: PlaylistItem, by delta: Int) {
        guard let i = items.firstIndex(of: item) else { return }
        let j = i + delta
        guard items.indices.contains(j) else { return }
        items.swapAt(i, j); save()
    }

    func clear() { items.removeAll(); save() }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: key) }
}
