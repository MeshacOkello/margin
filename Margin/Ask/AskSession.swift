import Foundation
import Security

/// A conversation about one or more circled regions.
/// Each image is captured once; every follow-up refers to the same bytes.
@MainActor
final class AskSession: ObservableObject, Identifiable {
    struct Turn: Identifiable { let id = UUID(); let question: String; var answer = ""; var note: String?
        /// The region this question was about: the one just circled, or else the one before it.
        var region: UUID?
    }

    let id: UUID
    let created: Date
    @Published private(set) var regions: [Region]
    /// Circled but not yet part of a completed exchange; sent with the next question.
    @Published private(set) var pending: [Region]
    /// Called after every completed exchange, so the thread can be kept.
    var onCommit: ((SavedThread) -> Void)?
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var streaming = false
    @Published private(set) var error: GeminiClient.Failure?
    @Published var needsKey = AskSettings.key == nil

    private var history: [[String: Any]] = []
    private var task: Task<Void, Never>?
    private var unanswered: String?
    var makeClient: () -> GeminiClient? = { AskSettings.client() }

    init(_ region: Region) {
        id = UUID()
        created = Date()
        regions = [region]
        pending = [region]
    }
    /// Reopens a saved conversation. Follow-ups continue from its full history.
    init(_ saved: SavedThread) {
        id = saved.id
        created = saved.created
        regions = saved.regions
        pending = []
        turns = saved.turns.map { Turn(question: $0.question, answer: $0.answer, note: $0.note, region: $0.region) }
        history = SavedThread.unpack(saved.history, regions: saved.regions)
    }

    var lassos: [Lasso] { regions.map(\.lasso) }

    /// Adds another circled region to this conversation.
    func attach(_ r: Region) {
        regions.append(r)
        pending.append(r)
    }
    func detach(_ r: Region) {
        guard regions.count > 1, pending.contains(where: { $0.id == r.id }) else { return }
        regions.removeAll { $0.id == r.id }
        pending.removeAll { $0.id == r.id }
    }
    private func snapshot() -> SavedThread {
        let waiting = Set(pending.map(\.id))
        let used = regions.filter { !waiting.contains($0.id) }
        return SavedThread(id: id, created: created, regions: used,
                           turns: turns.filter { !$0.answer.isEmpty }.map { .init(question: $0.question, answer: $0.answer, note: $0.note, region: $0.region) },
                           history: SavedThread.pack(history, regions: used))
    }

    func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !streaming else { return }
        error = nil
        guard let client = makeClient() else { unanswered = q; needsKey = true; return }
        unanswered = nil
        let sending = pending
        turns.append(Turn(question: q, region: sending.last?.id ?? turns.last?.region))
        let at = turns.count - 1
        let steps = history + [GeminiClient.userStep(pngs: sending.map(\.png), question: q)]
        streaming = true
        task = Task { [weak self] in
            do {
                for try await ev in client.stream(steps: steps) {
                    guard let self, !Task.isCancelled else { return }
                    switch ev {
                    case .text(let t): self.turns[at].answer += t
                    case .done(let reply, let truncated):
                        // Committed only when complete, so a failed turn never corrupts the next one.
                        self.history = steps + reply
                        self.pending.removeAll { p in sending.contains { $0.id == p.id } }
                        if truncated { self.turns[at].note = "The answer reached its length limit." }
                        self.streaming = false
                        self.onCommit?(self.snapshot())
                    }
                }
            } catch is CancellationError {
            } catch {
                guard let self else { return }
                self.streaming = false
                let f = error as? GeminiClient.Failure ?? .network(error.localizedDescription)
                var refused = false
                if case .refused = f { refused = true } // a declined answer's partial text is not kept
                if self.turns[at].answer.isEmpty || refused { self.turns.remove(at: at); self.unanswered = q }
                else { self.turns[at].note = "This answer is incomplete and won't be used for follow-ups." ; self.unanswered = q }
                self.error = f
                if case .badKey = f { self.needsKey = true }
            }
        }
    }

    func stop() {
        guard streaming else { return }
        task?.cancel()
        streaming = false
        if let i = turns.indices.last { turns[i].note = "Stopped. This answer won't be used for follow-ups." }
    }

    var canRetry: Bool { unanswered != nil && !streaming }
    func retry() { if let q = unanswered { send(q) } }

    func saveKey(_ k: String) {
        AskSettings.key = k
        needsKey = AskSettings.key == nil
        if !needsKey { error = nil; retry() }
    }
}

enum AskSettings {
    /// Where a key for the previous provider was kept. Never read; cleared when a key is saved or removed.
    private static let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.margin.notes.anthropic", kSecAttrAccount as String: "api-key"]
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.margin.notes.gemini", kSecAttrAccount as String: "api-key"]

    /// Stored in the device Keychain only.
    static var key: String? {
        get {
            #if DEBUG
            if let k = ProcessInfo.processInfo.environment["MARGIN_TEST_KEY"] { return k }
            #endif
            var q = query; q[kSecReturnData as String] = true
            var r: AnyObject?
            guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let d = r as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            SecItemDelete(old as CFDictionary)
            let k = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !k.isEmpty else { return }
            var q = query
            q[kSecValueData as String] = Data(k.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    static func client() -> GeminiClient? {
        guard let key else { return nil }
        var c = GeminiClient(apiKey: key)
        #if DEBUG
        // Lets verification point the app at a local stub that records exactly what was sent.
        if let u = ProcessInfo.processInfo.environment["MARGIN_TEST_BASE_URL"].flatMap(URL.init) { c.baseURL = u }
        #endif
        return c
    }
}
