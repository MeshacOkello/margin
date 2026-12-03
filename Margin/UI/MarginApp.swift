import SwiftUI
import UniformTypeIdentifiers

@main
struct MarginApp: App {
    @StateObject private var library = Library()
    @State private var open: NoteDocument?

    var body: some Scene {
        WindowGroup {
            ZStack {
                LibraryView(library: library) { open = NoteDocument(folder: $0.folder) }
                if let doc = open {
                    EditorView(document: doc) { doc.save(); library.reload(); open = nil }
                        .id(doc.id)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: open?.id)
            .onOpenURL { url in if let i = library.importPDF(url) { open?.save(); open = NoteDocument(folder: i.folder) } }
            .alert("Couldn't import", isPresented: .init(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
                Button("OK") {}
            } message: { Text(library.error ?? "") }
        }
    }
}

struct LibraryView: View {
    @ObservedObject var library: Library
    var open: (Library.Item) -> Void
    @State private var importing = false
    @State private var reviewing: [StudyStore]?
    @State private var due = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                if library.items.isEmpty {
                    ContentUnavailableView {
                        Label("No notebooks yet", systemImage: "doc.richtext")
                    } description: {
                        Text("Import a lecture PDF, write on it, then lasso anything you don't understand and ask.")
                    } actions: {
                        Button("Import PDF") { importing = true }.buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 120)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 28)], spacing: 28) {
                    ForEach(library.items) { i in
                        Button { open(i) } label: { Cover(item: i) }
                            .buttonStyle(.plain)
                            .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { library.delete(i) } }
                    }
                }
                .padding(32)
            }
            .background(Color(Theme.desk))
            .navigationTitle("Notebooks")
            .toolbar {
                if due > 0 {
                    Button { reviewing = library.stores() } label: { Text("Review \(due)").fontWeight(.semibold) }.accessibilityIdentifier("review-all")
                }
                Button { importing = true } label: { Label("Import PDF", systemImage: "plus") }
                    .accessibilityIdentifier("import")
            }
            .onReceive(library.$items) { items in due = items.reduce(0) { $0 + StudyStore(folder: $1.folder).due().count } }
            .sheet(isPresented: .init(get: { reviewing != nil }, set: { if !$0 { reviewing = nil; library.reload() } })) { ReviewView(stores: reviewing ?? []) }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { r in
                switch r {
                case .success(let u): if let i = library.importPDF(u) { open(i) }
                case .failure(let e): library.error = e.localizedDescription
                }
            }
        }
        .tint(Color(Theme.accent))
    }
}

private struct Cover: View {
    let item: Library.Item
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                } else { RoundedRectangle(cornerRadius: 4).fill(.background) }
            }
            .frame(height: 170)
            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
        }
        .task {
            let url = item.folder.appendingPathComponent("source.pdf")
            image = await Task.detached { () -> UIImage? in
                guard let r = PageRenderer(url: url) else { return nil }
                let s = r.pageSize(0)
                let cg = r.queue.sync { r.render(page: 0, layers: [], rect: CGRect(origin: .zero, size: s), scale: 480 / max(s.width, s.height)) }
                return cg.map { UIImage(cgImage: $0) }
            }.value
        }
    }
}
