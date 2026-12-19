import Foundation
import Vision
import ImageIO
import CoreGraphics

/// ページ画像 → 読み上げる文のリスト
enum TextExtractor {
    struct Item {
        var text: String
        var rect: CGRect      // 正規化座標（原点は左下）
        var vertical: Bool
        var thick: CGFloat    // 文字の太さ方向の大きさ（ピクセル）：縦書きなら幅、横書きなら高さ
    }

    static func sentences(from data: Data, mode: ReadingMode) async throws -> [String] {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return [] }

        var req = RecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "en-US")]
        req.usesLanguageCorrection = true
        let observations = try await req.perform(on: image)

        var items: [Item] = observations.compactMap { o in
            guard let c = o.topCandidates(1).first, c.confidence >= 0.3 else { return nil }
            let t = clean(c.string)
            guard !t.isEmpty else { return nil }
            let b = o.boundingBox
            let r = CGRect(x: b.origin.x, y: b.origin.y, width: b.width, height: b.height)
            let aspect = r.height * CGFloat(image.height) / max(1, r.width * CGFloat(image.width))
            let vertical = aspect > 1.3 && t.count > 1
            let thick = vertical ? r.width * CGFloat(image.width) : r.height * CGFloat(image.height)
            return Item(text: t, rect: r, vertical: vertical, thick: thick)
        }
        items.removeAll { isNoise($0.text) }
        guard !items.isEmpty else { return [] }

        switch mode {
        case .manga: return mangaSentences(items, panels: PanelDetector.panels(in: image))
        case .novel, .auto: return novelSentences(items)
        }
    }

    // MARK: 文章モード（縦書き・横書きを自動判定）

    static func novelSentences(_ all: [Item]) -> [String] {
        var items = all
        // 柱・ノンブル（ページ上下の端にある短い文字列）を除く
        items.removeAll { ($0.rect.minY > 0.93 || $0.rect.maxY < 0.07) && $0.text.count <= 25 }

        let verticalChars = items.filter(\.vertical).reduce(0) { $0 + $1.text.count }
        let total = items.reduce(0) { $0 + $1.text.count }
        let vertical = verticalChars * 2 > total

        // ルビ（本文より細い列・行）を除く
        let body = items.filter { $0.text.count >= 4 }.map(\.thick).sorted()
        if let median = body.isEmpty ? nil : body[body.count / 2] {
            items.removeAll { $0.thick < median * 0.55 }
        }

        if vertical {
            // 右の列から左へ。同じ列（x中心がほぼ同じ）なら上から。
            items.sort { a, b in
                if abs(a.rect.midX - b.rect.midX) > min(a.rect.width, b.rect.width) * 0.5 { return a.rect.midX > b.rect.midX }
                return a.rect.maxY > b.rect.maxY
            }
        } else {
            items.sort { a, b in
                if abs(a.rect.midY - b.rect.midY) > min(a.rect.height, b.rect.height) * 0.5 { return a.rect.midY > b.rect.midY }
                return a.rect.minX < b.rect.minX
            }
        }
        // 列・行の区切りは文の途中なので空文字で連結
        return split(items.map(\.text).joined())
    }

    // MARK: 漫画モード（吹き出し単位）

    static func mangaSentences(_ all: [Item], panels: [CGRect] = []) -> [String] {
        // 極小の文字を除く
        var items = all.filter { $0.text.count >= 2 && max($0.rect.width, $0.rect.height) > 0.015 }
        // 擬音：セリフの文字より極端に大きい文字を除く
        let sizes = items.map(\.thick).sorted()
        if sizes.count >= 2 {
            let median = sizes[sizes.count / 2]
            items.removeAll { $0.thick > median * 1.8 }
        }
        guard !items.isEmpty else { return [] }

        // 近い文字列を同じ吹き出しとしてまとめる（Union-Find）
        var parent = Array(items.indices)
        func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for i in items.indices {
            for j in items.indices where j > i {
                let a = items[i].rect, b = items[j].rect
                let m = min(a.width, a.height, b.width, b.height) * 1.2
                if a.insetBy(dx: -m, dy: -m).intersects(b) { parent[find(i)] = find(j) }
            }
        }
        var groups: [Int: [Item]] = [:]
        for i in items.indices { groups[find(i), default: []].append(items[i]) }

        struct Bubble { var text: String; var rect: CGRect }
        let bubbles: [Bubble] = groups.values.map { g in
            let vertical = g.filter(\.vertical).count * 2 >= g.count
            let sorted = g.sorted { a, b in
                vertical ? (abs(a.rect.midX - b.rect.midX) > a.rect.width * 0.5 ? a.rect.midX > b.rect.midX : a.rect.maxY > b.rect.maxY)
                         : (abs(a.rect.midY - b.rect.midY) > a.rect.height * 0.5 ? a.rect.midY > b.rect.midY : a.rect.minX < b.rect.minX)
            }
            let rect = g.dropFirst().reduce(g[0].rect) { $0.union($1.rect) }
            return Bubble(text: sorted.map(\.text).joined(), rect: rect)
        }

        // コマ順 → コマ内は上から、同じ高さなら右から左
        func panelIndex(_ r: CGRect) -> Int {
            let c = CGPoint(x: r.midX, y: r.midY)
            return panels.firstIndex { $0.contains(c) } ?? Int.max
        }
        let ordered = bubbles.sorted { a, b in
            let pa = panelIndex(a.rect), pb = panelIndex(b.rect)
            if pa != pb { return pa < pb }
            let overlap = min(a.rect.maxY, b.rect.maxY) - max(a.rect.minY, b.rect.minY)
            if overlap > min(a.rect.height, b.rect.height) * 0.3 { return a.rect.midX > b.rect.midX }
            return a.rect.midY > b.rect.midY
        }
        return ordered.flatMap { split($0.text) }
    }

    // MARK: 文字列処理

    private static let cjk = "\\p{Han}\\p{Hiragana}\\p{Katakana}ー々〆、。「」『』（）！？…・"

    static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // 日本語の文字同士の間の空白を詰める
        t = t.replacingOccurrences(of: "(?<=[\(cjk)])\\s+(?=[\(cjk)])", with: "", options: .regularExpression)
        // 縦書きで認識されやすい記号のゆれ
        t = t.replacingOccurrences(of: "︙", with: "…").replacingOccurrences(of: "︱", with: "ー")
        return t
    }

    static func isNoise(_ s: String) -> Bool {
        // ページ番号や記号だけの断片
        s.range(of: "^[0-9０-９\\-‐ー・.。、\\s]+$", options: .regularExpression) != nil
    }

    /// 文末で区切る。長すぎる文は読点でも区切る。
    static func split(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let enders: Set<Character> = ["。", "！", "？", "!", "?"]
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            cur.append(ch)
            if enders.contains(ch) {
                // 直後の閉じ括弧は同じ文に含める
                while i + 1 < chars.count, "」』）)".contains(chars[i + 1]) { i += 1; cur.append(chars[i]) }
                out.append(cur); cur = ""
            } else if cur.count > 100, ch == "、" {
                out.append(cur); cur = ""
            }
            i += 1
        }
        chars.removeAll()
        if !cur.trimmingCharacters(in: .whitespaces).isEmpty { out.append(cur) }
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

/// コマ割りの検出（白い余白で段→コマと再帰的に分割する XY-cut）。
/// 返り値は日本の漫画の読み順に並んだ正規化矩形（原点は左下）。
enum PanelDetector {
    static func panels(in image: CGImage) -> [CGRect] {
        let w = 240, h = max(1, Int(Double(image.height) / Double(image.width) * 240))
        var px = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // px は上の行から（CGContextのメモリは上から並ぶ）
        func dark(_ x: Int, _ y: Int) -> Bool { px[y * w + x] < 160 }

        var result: [(x0: Int, y0: Int, x1: Int, y1: Int)] = []
        func cut(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, horizontal: Bool, depth: Int) {
            let spans = gaps(x0, y0, x1, y1, horizontal: horizontal)
            if spans.count <= 1 {
                if depth < 4, !(spans.isEmpty) { // 反対方向も試す
                    let other = gaps(x0, y0, x1, y1, horizontal: !horizontal)
                    if other.count > 1 { cut(x0, y0, x1, y1, horizontal: !horizontal, depth: depth + 1); return }
                }
                result.append((x0, y0, x1, y1)); return
            }
            // 横に切った段は上から、縦に切ったコマは右から
            let ordered = horizontal ? spans : spans.reversed()
            for (a, b) in ordered {
                if horizontal { cut(x0, a, x1, b, horizontal: false, depth: depth + 1) }
                else { cut(a, y0, b, y1, horizontal: true, depth: depth + 1) }
            }
        }
        /// 余白で区切られた中身のある区間
        func gaps(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, horizontal: Bool) -> [(Int, Int)] {
            let (lo, hi) = horizontal ? (y0, y1) : (x0, x1)
            var blank = [Bool](repeating: false, count: hi - lo)
            for i in lo..<hi {
                var n = 0, total = 0
                if horizontal { for x in x0..<x1 { total += 1; if dark(x, i) { n += 1 } } }
                else { for y in y0..<y1 { total += 1; if dark(i, y) { n += 1 } } }
                blank[i - lo] = Double(n) / Double(max(1, total)) < 0.01
            }
            var spans: [(Int, Int)] = []
            var start: Int?
            for i in 0...blank.count {
                let b = i == blank.count ? true : blank[i]
                if !b, start == nil { start = i }
                if b, let s = start { if i - s >= 6 { spans.append((lo + s, lo + i)) }; start = nil }
            }
            return spans
        }
        cut(0, 0, w, h, horizontal: true, depth: 0)
        return result.map { r in
            CGRect(x: Double(r.x0) / Double(w), y: 1 - Double(r.y1) / Double(h),
                   width: Double(r.x1 - r.x0) / Double(w), height: Double(r.y1 - r.y0) / Double(h))
        }
    }
}
