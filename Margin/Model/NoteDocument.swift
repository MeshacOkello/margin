import Combine
import Foundation
import PDFKit

/// One imported PDF plus its ink. The PDF file is never modified.
@MainActor
final class NoteDocument: ObservableObject {
    struct Saved: Codable {
        var title: String
        var layers: [InkLayer]
        var active: UUID
        var lastPage: Int
    }

    let id: String
    let folder: URL
    let renderer: PageRenderer
    let study: StudyStore
    @Published var title: String
    @Published private(set) var layers: [InkLayer]
    @Published var activeLayerID: UUID { didSet { scheduleSave() } }
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    var lastPage: Int { didSet { scheduleSave() } }

    /// Pages whose ink changed. nil = all of them.
    let inkChanged = PassthroughSubject<Set<Int>?, Never>()

    private var undoStack: [[InkLayer]] = []
    private var redoStack: [[InkLayer]] = []
    private var saveWork: DispatchWorkItem?

    init?(folder: URL) {
        guard let r = PageRenderer(url: folder.appendingPathComponent("source.pdf")) else { return nil }
        id = folder.lastPathComponent
        self.folder = folder
        renderer = r
        study = StudyStore(folder: folder)
        if let data = try? Data(contentsOf: folder.appendingPathComponent("notes.json")),
           let s = try? JSONDecoder().decode(Saved.self, from: data), !s.layers.isEmpty {
            title = s.title; layers = s.layers; lastPage = s.lastPage
            activeLayerID = s.layers.contains { $0.id == s.active } ? s.active : s.layers[0].id
        } else {
            // Never overwrite notes that exist but can't be read.
            let notes = folder.appendingPathComponent("notes.json")
            if FileManager.default.fileExists(atPath: notes.path) {
                try? FileManager.default.moveItem(at: notes, to: folder.appendingPathComponent("notes-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            }
            let l = InkLayer(name: "Layer 1")
            title = "Untitled"; layers = [l]; activeLayerID = l.id; lastPage = 0
        }
    }

    // MARK: Reading

    var activeIndex: Int { layers.firstIndex { $0.id == activeLayerID } ?? 0 }
    /// What is visible on a page, bottom to top. Used by both the screen and the AI capture.
    func visibleStrokes(page: Int, excluding ids: Set<UUID> = []) -> [[Stroke]] {
        layers.filter(\.visible).map { l in
            let s = l.pages[page] ?? []
            return ids.isEmpty ? s : s.filter { !ids.contains($0.id) }
        }
    }
    func activeStrokes(page: Int) -> [Stroke] { layers[activeIndex].pages[page] ?? [] }

    // MARK: Editing

    /// Every edit goes through here so it is undoable, saved and redrawn.
    func edit(pages: Set<Int>?, _ body: (inout [InkLayer]) -> Void) {
        checkpoint()
        body(&layers)
        touched(pages)
    }
    /// Continuous edits (eraser drags): one checkpoint, many amendments.
    func checkpoint() {
        undoStack.append(layers)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        flags()
    }
    func dropCheckpoint() { _ = undoStack.popLast(); flags() }
    func amend(pages: Set<Int>?, _ body: (inout [InkLayer]) -> Void) {
        body(&layers)
        touched(pages)
    }
    func undo() {
        guard let s = undoStack.popLast() else { return }
        redoStack.append(layers)
        restore(s)
    }
    func redo() {
        guard let s = redoStack.popLast() else { return }
        undoStack.append(layers)
        restore(s)
    }
    private func restore(_ s: [InkLayer]) {
        layers = s
        if !layers.contains(where: { $0.id == activeLayerID }) { activeLayerID = layers[0].id }
        touched(nil)
        flags()
    }
    private func flags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }
    private func touched(_ pages: Set<Int>?) { inkChanged.send(pages); scheduleSave() }

    func add(_ s: Stroke, page: Int) {
        let i = activeIndex
        edit(pages: [page]) { $0[i].pages[page, default: []].append(s) }
    }

    // MARK: Layers

    func addLayer() {
        let l = InkLayer(name: "Layer \(layers.count + 1)")
        edit(pages: []) { $0.append(l) }
        activeLayerID = l.id
    }
    func deleteLayer(_ id: UUID) {
        guard layers.count > 1 else { return }
        edit(pages: nil) { $0.removeAll { $0.id == id } }
        if activeLayerID == id { activeLayerID = layers.last!.id }
    }
    func toggleLayer(_ id: UUID) {
        edit(pages: nil) { ls in if let i = ls.firstIndex(where: { $0.id == id }) { ls[i].visible.toggle() } }
    }
    func renameLayer(_ id: UUID, _ name: String) {
        edit(pages: []) { ls in if let i = ls.firstIndex(where: { $0.id == id }) { ls[i].name = name } }
    }
    func moveLayers(from: IndexSet, to: Int) { edit(pages: nil) { $0.move(fromOffsets: from, toOffset: to) } }

    /// Writes a flattened, annotated copy to a temporary file and returns it.
    func exportAnnotated() throws -> URL {
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(safe) (annotated).pdf")
        try renderer.exportPDF(to: url, strokes: (0..<renderer.pageCount).map { visibleStrokes(page: $0) })
        return url
    }

    // MARK: Saving

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }
    func save() {
        saveWork?.cancel()
        let s = Saved(title: title, layers: layers, active: activeLayerID, lastPage: lastPage)
        if let d = try? JSONEncoder().encode(s) {
            try? d.write(to: folder.appendingPathComponent("notes.json"), options: .atomic)
        }
    }
}

@MainActor
final class Library: ObservableObject {
    struct Item: Identifiable, Hashable { var id: String; var title: String; var folder: URL; var date: Date }
    @Published var items: [Item] = []
    @Published var error: String?

    static var root: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Notebooks")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        items = dirs.compactMap { d in
            guard fm.fileExists(atPath: d.appendingPathComponent("source.pdf").path) else { return nil }
            let notes = d.appendingPathComponent("notes.json")
            let t = (try? Data(contentsOf: notes)).flatMap { try? JSONDecoder().decode(NoteDocument.Saved.self, from: $0).title }
            let date = (try? fm.attributesOfItem(atPath: notes.path))?[.modificationDate] as? Date
            return Item(id: d.lastPathComponent, title: t ?? "Untitled", folder: d, date: date ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }

    @discardableResult
    func importPDF(_ url: URL) -> Item? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let folder = Self.root.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent("source.pdf"))
            guard let doc = NoteDocument(folder: folder) else {
                throw NSError(domain: "Margin", code: 1, userInfo: [NSLocalizedDescriptionKey: "That file isn't a readable PDF, or it's password-protected."])
            }
            doc.title = url.deletingPathExtension().lastPathComponent
            doc.save()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            self.error = error.localizedDescription
            return nil
        }
        reload()
        return items.first { $0.folder.lastPathComponent == folder.lastPathComponent }
    }

    /// Every notebook's review cards.
    func stores() -> [StudyStore] { items.map { StudyStore(folder: $0.folder) } }

    func delete(_ i: Item) { try? FileManager.default.removeItem(at: i.folder); reload() }
}
