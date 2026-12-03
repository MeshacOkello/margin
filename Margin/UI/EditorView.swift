import SwiftUI

struct CanvasHost: UIViewRepresentable {
    let model: EditorModel
    let proxy: CanvasProxy
    func makeUIView(context: Context) -> CanvasView {
        let v = CanvasView(model: model)
        proxy.canvas = v
        return v
    }
    func updateUIView(_ v: CanvasView, context: Context) {}
}

final class CanvasProxy: ObservableObject { weak var canvas: CanvasView? }

struct EditorView: View {
    @ObservedObject var document: NoteDocument
    @StateObject private var model: EditorModel
    @StateObject private var proxy = CanvasProxy()
    @State private var showLayers = false
    @State private var showView = false
    @State private var ready = false
    @State private var showSearch = false
    @State private var showThreads = false
    @State private var reviewing = false
    @State private var exported: URL?
    @State private var exporting = false
    @State private var exportError: String?
    @ObservedObject private var study: StudyStore
    var close: () -> Void

    init(document: NoteDocument, close: @escaping () -> Void) {
        self.document = document
        study = document.study
        self.close = close
        _model = StateObject(wrappedValue: EditorModel(document: document))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            GeometryReader { g in
                HStack(spacing: 0) {
                    ToolRail(model: model, document: document)
                    Divider()
                    CanvasHost(model: model, proxy: proxy).accessibilityIdentifier("canvas")
                        .allowsHitTesting(ready) // a double tap on the cover must not leave a dot on the page
                    if let s = model.ask {
                        Divider()
                        AskPanel(session: s, makeCard: { model.draftCard(from: $0) }) { model.closeAsk() }
                            .id(s.id)
                            .frame(width: min(420, max(320, g.size.width * 0.36)))
                            .transition(.move(edge: .trailing))
                    }
                }
            }
            .ignoresSafeArea(edges: .bottom) // keyboard included: only the answer panel moves out of its way
        }
        .background(Color(Theme.rail))
        .tint(Color(Theme.accent))
        .sheet(item: $model.draft) { c in CardEditor(card: c) { study.save($0) } }
        .sheet(isPresented: $reviewing) {
            ReviewView(stores: [study]) { c in model.jump = .init(page: c.region.lasso.page, rects: [c.region.lasso.path.boundingBoxOfPath]) }
        }
        .sheet(isPresented: .init(get: { exported != nil }, set: { if !$0 { exported = nil } })) { if let u = exported { ShareSheet(url: u) } }
        .alert("Couldn't export", isPresented: .init(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) { Button("OK") {} } message: { Text(exportError ?? "") }
        .task { try? await Task.sleep(for: .milliseconds(500)); ready = true }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in document.save() }
    }

    private var topBar: some View {
        HStack(spacing: 18) {
            Button(action: close) { Image(systemName: "chevron.left") }.accessibilityLabel("Notebooks")
            Spacer()
            VStack(spacing: 1) {
                Text(document.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("Page \(model.currentPage + 1) of \(document.renderer.pageCount)").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            Button { showSearch = true } label: { Image(systemName: "magnifyingglass") }
                .accessibilityLabel("Search")
                .popover(isPresented: $showSearch) { SearchPanel(document: document, model: model) { showSearch = false } }
            Button { showThreads = true } label: { Image(systemName: "sparkles.rectangle.stack") }
                .accessibilityLabel("Saved answers")
                .popover(isPresented: $showThreads) { ThreadsPanel(store: study, model: model) { showThreads = false } }
            Button { reviewing = true } label: {
                Image(systemName: "rectangle.stack")
                    .overlay(alignment: .topTrailing) {
                        let n = study.due().count
                        if n > 0 { Text("\(n)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 4).background(Color.red, in: .capsule).offset(x: 9, y: -7) }
                    }
            }
            .accessibilityLabel("Review cards")
            Button(action: export) { if exporting { ProgressView() } else { Image(systemName: "square.and.arrow.up") } }
                .accessibilityLabel("Export annotated PDF")
                .disabled(exporting)
            Button { showView = true } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("View options")
                .popover(isPresented: $showView) { viewOptions }
            Button { showLayers = true } label: { Image(systemName: "square.3.layers.3d") }
                .accessibilityLabel("Layers")
                .popover(isPresented: $showLayers) { LayersPanel(document: document) }
        }
        .font(.system(size: 17, weight: .medium))
        .padding(.horizontal, 18)
        .frame(height: 44)
    }

    private func export() {
        exporting = true
        // Let the spinner show before the pages are written.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            do { exported = try document.exportAnnotated() } catch { exportError = error.localizedDescription }
            exporting = false
        }
    }

    private var viewOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("Draw with finger", isOn: $model.fingerDraws)
            HStack {
                Button { proxy.canvas?.zoom(by: 0.75) } label: { Image(systemName: "minus.magnifyingglass") }.accessibilityLabel("Zoom out")
                Button("Fit") { proxy.canvas?.zoomToFit() }
                Button { proxy.canvas?.zoom(by: 1.35) } label: { Image(systemName: "plus.magnifyingglass") }.accessibilityLabel("Zoom in")
            }
            .buttonStyle(.bordered)
            PageField(count: document.renderer.pageCount) {
                proxy.canvas?.go(toPage: $0, animated: false)
                showView = false
            }
        }
        .padding(20)
        .frame(width: 280)
    }
}

private struct PageField: View {
    let count: Int
    var go: (Int) -> Void
    @State private var text = ""
    var body: some View {
        HStack {
            TextField("Go to page (1–\(count))", text: $text)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            Button("Go", action: submit)
        }
    }
    private func submit() { if let n = Int(text), (1...count).contains(n) { go(n - 1) } }
}

struct ToolRail: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var document: NoteDocument
    @State private var settings: Tool?

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Tool.allCases, id: \.self) { t in
                Button {
                    // Tapping the tool you're already using opens its settings.
                    if model.tool == t { settings = t } else { model.tool = t }
                } label: {
                    Image(systemName: t.icon)
                        .font(.system(size: 19))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(model.tool == t ? Color.white : .primary)
                        .background(model.tool == t ? Color(Theme.accent) : .clear, in: .rect(cornerRadius: 11))
                }
                .accessibilityLabel(t.rawValue.capitalized)
                .accessibilityIdentifier("tool-\(t.rawValue)")
                .accessibilityAddTraits(model.tool == t ? .isSelected : [])
                .popover(isPresented: .init(get: { settings == t }, set: { if !$0 { settings = nil } }), arrowEdge: .leading) {
                    ToolSettings(tool: t, model: model)
                }
            }
            Divider().frame(width: 30).padding(.vertical, 4)
            if model.tool == .pen { swatches(EditorModel.penColors, $model.penColor) }
            if model.tool == .highlighter { swatches(EditorModel.markColors, $model.markColor) }
            Spacer()
            railButton("arrow.uturn.backward", "Undo", document.canUndo) { model.clearSelection(); document.undo() }
            railButton("arrow.uturn.forward", "Redo", document.canRedo) { model.clearSelection(); document.redo() }
        }
        .padding(.top, 10)
        .padding(.bottom, 24)
        .frame(width: 60)
        .background(Color(Theme.rail))
    }

    private func railButton(_ icon: String, _ label: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 18)).frame(width: 44, height: 44) }
            .foregroundStyle(on ? Color.primary : Color.secondary.opacity(0.5))
            .disabled(!on)
            .accessibilityLabel(label)
    }

    private func swatches(_ cs: [InkColor], _ sel: Binding<InkColor>) -> some View {
        ForEach(Array(cs.enumerated()), id: \.offset) { i, c in
            Button { sel.wrappedValue = c } label: {
                Circle().fill(Color(c.ui)).frame(width: 24, height: 24)
                    .padding(4)
                    .overlay(Circle().stroke(Color(Theme.accent), lineWidth: sel.wrappedValue == c ? 2 : 0))
                    .frame(width: 44, height: 38)
            }
            .accessibilityLabel("Color \(i + 1)")
        }
    }
}

struct ToolSettings: View {
    let tool: Tool
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tool.rawValue.capitalized).font(.headline)
            switch tool {
            case .pen: widths(EditorModel.penWidths, $model.penWidth, 3)
            case .highlighter: widths(EditorModel.markWidths, $model.markWidth, 0.7)
            case .eraser:
                Text("Erases whole strokes on the active layer.").font(.footnote).foregroundStyle(.secondary)
                Slider(value: $model.eraserWidth, in: 6...40) { Text("Size") }
            case .lasso:
                Picker("Shape", selection: $model.lassoRectangle) {
                    Text("Freeform").tag(false)
                    Text("Rectangle").tag(true)
                }
                .pickerStyle(.segmented)
                Toggle("Select handwriting", isOn: $model.lassoInk)
                Toggle("Select highlights", isOn: $model.lassoHighlights)
                Text("These choose what editing affects. Ask AI always sees everything visible inside the outline.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .hand:
                Text("Drag with one finger or Pencil to move around the page.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 300)
    }

    private func widths(_ ws: [CGFloat], _ sel: Binding<CGFloat>, _ k: CGFloat) -> some View {
        HStack {
            ForEach(ws, id: \.self) { w in
                Button { sel.wrappedValue = w } label: {
                    Circle().fill(.primary).frame(width: w * k, height: w * k)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(sel.wrappedValue == w ? Color(Theme.accent).opacity(0.18) : .clear, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Width \(w.formatted())")
            }
        }
    }
}

struct LayersPanel: View {
    @ObservedObject var document: NoteDocument

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                Button("Add") { document.addLayer() }
            }
            .padding(16)
            List {
                ForEach(document.layers.reversed()) { l in
                    HStack(spacing: 12) {
                        Button { document.activeLayerID = l.id } label: {
                            Image(systemName: l.id == document.activeLayerID ? "pencil.circle.fill" : "circle")
                                .foregroundStyle(l.id == document.activeLayerID ? Color(Theme.accent) : .secondary)
                        }
                        .accessibilityLabel("Write on \(l.name)")
                        TextField("Name", text: .init(get: { l.name }, set: { document.renameLayer(l.id, $0) }))
                        Button { document.toggleLayer(l.id) } label: {
                            Image(systemName: l.visible ? "eye" : "eye.slash").foregroundStyle(l.visible ? .primary : .secondary)
                        }
                        .accessibilityLabel(l.visible ? "Hide \(l.name)" : "Show \(l.name)")
                    }
                    .buttonStyle(.borderless)
                    .swipeActions {
                        if document.layers.count > 1 { Button("Delete", role: .destructive) { document.deleteLayer(l.id) } }
                    }
                }
                .onMove { from, to in
                    let n = document.layers.count
                    document.moveLayers(from: IndexSet(from.map { n - 1 - $0 }), to: n - to)
                }
                HStack { Image(systemName: "doc.richtext"); Text("PDF page"); Spacer(); Image(systemName: "lock") }
                    .foregroundStyle(.secondary)
            }
            .listStyle(.plain)
            Text("Hidden layers are left out of what Ask AI sees.").font(.footnote).foregroundStyle(.secondary).padding(12)
        }
        .frame(width: 320, height: 340)
    }
}
