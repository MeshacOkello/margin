import Foundation
import UIKit

/// A circled region with the exact image that was (or will be) sent for it.
struct Region: Codable, Identifiable, Equatable {
    var id = UUID()
    var lasso: Lasso
    var png: Data
}

/// A finished conversation about one or more circled regions, pinned to the page it started on.
struct SavedThread: Codable, Identifiable {
    struct Turn: Codable, Equatable { var question: String; var answer: String; var note: String?; var region: UUID? = nil }
    var id: UUID
    var created: Date
    var regions: [Region]
    var turns: [Turn]
    /// The API steps as JSON, with image bytes replaced by an index into `regions`.
    var history: Data

    var page: Int { regions[0].lasso.page }
    var title: String { turns.first { !$0.answer.isEmpty }?.question ?? turns.first?.question ?? "Question" }

    // Images are stored once, in `regions`, not again inside the history.

    static func pack(_ history: [[String: Any]], regions: [Region]) -> Data {
        var index: [String: Int] = [:]
        for (i, r) in regions.enumerated() { index[r.png.base64EncodedString()] = i }
        let out = mapImages(history) { b in
            guard let d = b["data"] as? String, let i = index[d] else { return b }
            var b = b
            b["data"] = nil
            b["region"] = i
            return b
        }
        return (try? JSONSerialization.data(withJSONObject: out)) ?? Data("[]".utf8)
    }
    static func unpack(_ data: Data, regions: [Region]) -> [[String: Any]] {
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return mapImages(raw.compactMap(fromMessage)) { b in
            guard let i = b["region"] as? Int, regions.indices.contains(i) else { return b }
            var b = b
            b["region"] = nil
            b["data"] = regions[i].png.base64EncodedString()
            return b
        }
    }
    /// Threads saved before the app moved to Gemini hold role/content messages. Their questions, pictures and answers carry
    /// over; the other model's private thinking can't.
    private static func fromMessage(_ m: [String: Any]) -> [String: Any]? {
        guard let role = m["role"] as? String else { return m }
        let blocks = m["content"] as? [[String: Any]] ?? [["type": "text", "text": m["content"] as? String ?? ""]]
        let content: [[String: Any]] = blocks.compactMap { b in
            switch b["type"] as? String {
            case "text": return ["type": "text", "text": b["text"] as? String ?? ""]
            case "image":
                guard let i = (b["source"] as? [String: Any])?["region"] as? Int else { return nil }
                return ["type": "image", "mime_type": "image/png", "resolution": "ultra_high", "region": i]
            default: return nil
            }
        }
        return content.isEmpty ? nil : ["type": role == "user" ? "user_input" : "model_output", "content": content]
    }
    private static func mapImages(_ steps: [[String: Any]], _ f: ([String: Any]) -> [String: Any]) -> [[String: Any]] {
        steps.map { s in
            guard let blocks = s["content"] as? [[String: Any]] else { return s }
            var s = s
            s["content"] = blocks.map { $0["type"] as? String == "image" ? f($0) : $0 }
            return s
        }
    }
}

/// One review card. The image is the circled region; text can be Markdown and LaTeX.
struct StudyCard: Codable, Identifiable, Equatable {
    enum Side: String, Codable { case front, back }
    enum Grade: CaseIterable { case again, hard, good }

    var id = UUID()
    var created = Date()
    var front: String
    var back: String
    var region: Region
    var imageSide: Side
    /// How many times in a row it has been remembered.
    var step = 0
    var due = Date()

    /// Days until the next review after each consecutive success.
    static let days: [Double] = [0, 1, 3, 7, 16, 35, 70]
    static let soon: TimeInterval = 10 * 60

    func interval(_ g: Grade) -> TimeInterval {
        switch g {
        case .again: return Self.soon
        case .hard: return step == 0 ? Self.soon : max(86400, Self.days[min(step, Self.days.count - 1)] * 86400 * 0.6)
        case .good: return Self.days[min(step + 1, Self.days.count - 1)] * 86400
        }
    }
    mutating func grade(_ g: Grade, now: Date = Date()) {
        due = now.addingTimeInterval(interval(g))
        switch g {
        case .again: step = 0
        case .hard: break
        case .good: step = min(step + 1, Self.days.count - 1)
        }
    }
    static func label(_ t: TimeInterval) -> String {
        t < 3600 ? "\(Int(t / 60)) min" : "\(max(1, Int((t / 86400).rounded()))) d"
    }
}

/// Threads and cards for one notebook, one file each so nothing is rewritten wholesale.
@MainActor
final class StudyStore: ObservableObject {
    let folder: URL
    @Published private(set) var threads: [SavedThread] = []
    @Published private(set) var cards: [StudyCard] = []

    init(folder: URL) {
        self.folder = folder
        threads = Self.load(folder.appendingPathComponent("threads")).sorted { $0.created < $1.created }.filter { !$0.regions.isEmpty }
        cards = Self.load(folder.appendingPathComponent("cards")).sorted { $0.created < $1.created }
    }

    private static func load<T: Decodable>(_ dir: URL) -> [T] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { u in (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    }
    private func file(_ kind: String, _ id: UUID) -> URL { folder.appendingPathComponent(kind).appendingPathComponent("\(id.uuidString).json") }
    private func write<T: Encodable>(_ v: T, _ kind: String, _ id: UUID) {
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent(kind), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(v) { try? d.write(to: file(kind, id), options: .atomic) }
    }

    func save(_ t: SavedThread) {
        if let i = threads.firstIndex(where: { $0.id == t.id }) { threads[i] = t } else { threads.append(t) }
        write(t, "threads", t.id)
    }
    func delete(_ t: SavedThread) {
        threads.removeAll { $0.id == t.id }
        try? FileManager.default.removeItem(at: file("threads", t.id))
    }
    func save(_ c: StudyCard) {
        if let i = cards.firstIndex(where: { $0.id == c.id }) { cards[i] = c } else { cards.append(c) }
        write(c, "cards", c.id)
    }
    func delete(_ c: StudyCard) {
        cards.removeAll { $0.id == c.id }
        try? FileManager.default.removeItem(at: file("cards", c.id))
    }
    func due(_ now: Date = Date()) -> [StudyCard] { cards.filter { $0.due <= now }.sorted { $0.due < $1.due } }
}

/// One-tap questions. Plain text, so what is asked is exactly what the transcript shows.
enum StudyAction: String, CaseIterable, Identifiable {
    case explain = "Explain this", simpler = "Simpler", example = "Worked example", quiz = "Quiz me", check = "Check my work"
    var id: String { rawValue }
    var icon: String {
        switch self { case .explain: "lightbulb"; case .simpler: "text.magnifyingglass"; case .example: "function"; case .quiz: "questionmark.bubble"; case .check: "checkmark.seal" }
    }
    var prompt: String {
        switch self {
        case .explain: "Explain this."
        case .simpler: "Explain this more simply, with an everyday analogy."
        case .example: "Walk me through a small worked example with actual numbers."
        case .quiz: "Quiz me on this: ask one question that checks whether I understand it, and wait for my answer before revealing anything."
        case .check: "Check my handwritten work here. Point out the first mistake, if any, and why."
        }
    }
}
