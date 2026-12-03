import SwiftUI

// MARK: Saved answers

struct ThreadsPanel: View {
    @ObservedObject var store: StudyStore
    @ObservedObject var model: EditorModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Saved answers").font(.headline); Spacer(); Text("\(store.threads.count)").foregroundStyle(.secondary) }.padding(16)
            if store.threads.isEmpty {
                ContentUnavailableView("No answers yet", systemImage: "sparkles", description: Text("Lasso something and tap Ask AI. Answers are kept here and pinned to the page."))
            } else {
                List {
                    ForEach(store.threads.sorted { ($0.page, $0.created) < ($1.page, $1.created) }) { t in
                        Button { close(); model.openThread(t) } label: {
                            HStack(spacing: 12) {
                                if let i = UIImage(data: t.regions[0].png) {
                                    Image(uiImage: i).resizable().scaledToFit().frame(width: 64, height: 44).background(.white).clipShape(.rect(cornerRadius: 5))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.title).lineLimit(2).foregroundStyle(.primary)
                                    Text("Page \(t.page + 1) · \(t.turns.count) \(t.turns.count == 1 ? "answer" : "answers")").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("saved-thread")
                        .swipeActions { Button("Delete", role: .destructive) { model.deleteThread(t) } }
                    }
                }
                .listStyle(.plain)
            }
            Toggle("Show pins on pages", isOn: $model.showMarkers).padding(16)
        }
        .frame(width: 360, height: 440)
    }
}

// MARK: Search

struct SearchPanel: View {
    let document: NoteDocument
    @ObservedObject var model: EditorModel
    var close: () -> Void
    @State private var text = ""
    @State private var hits: [TextHit] = []
    @State private var searched = ""
    @FocusState private var focused: Bool

    private var threads: [SavedThread] {
        let q = searched.lowercased()
        guard q.count > 1 else { return [] }
        return document.study.threads.filter { t in t.turns.contains { $0.question.lowercased().contains(q) || $0.answer.lowercased().contains(q) } }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search this lecture and your answers", text: $text)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($focused)
                .onSubmit { run(text) }
                .accessibilityIdentifier("search-field")
                .padding(14)
            List {
                if !threads.isEmpty {
                    Section("Saved answers") {
                        ForEach(threads) { t in
                            Button { close(); model.openThread(t) } label: { row(t.page, Text(t.title)) }
                        }
                    }
                }
                if !hits.isEmpty {
                    Section("\(hits.count)\(hits.count == 200 ? "+" : "") in the lecture") {
                        ForEach(hits) { h in
                            Button { model.jump = .init(page: h.page, rects: h.rects); close() } label: {
                                row(h.page, Text(h.before) + Text(h.match).bold().foregroundColor(Color(Theme.accent)) + Text(h.after))
                            }
                        }
                    }
                }
                if searched.count > 1, hits.isEmpty, threads.isEmpty { Text("Nothing found. Handwriting and text inside scanned images aren't searchable.").foregroundStyle(.secondary) }
            }
            .listStyle(.plain)
        }
        .frame(width: 400).frame(minHeight: 120, idealHeight: 460, maxHeight: 460) // the keyboard makes the popover shorter
        .onAppear { focused = true }
        .task(id: text) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { run(text) }
        }
    }
    private func row(_ page: Int, _ t: Text) -> some View {
        HStack(alignment: .firstTextBaseline) {
            t.lineLimit(2).foregroundStyle(.primary)
            Spacer()
            Text("p. \(page + 1)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
    private func run(_ q: String) {
        let want = q.trimmingCharacters(in: .whitespacesAndNewlines)
        document.renderer.search(want) { found in
            guard want == text.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            hits = found
            searched = want
        }
    }
}

// MARK: Cards

struct CardEditor: View {
    @State var card: StudyCard
    var save: (StudyCard) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Front") {
                    if card.imageSide == .front { picture }
                    TextField("Question or prompt", text: $card.front, axis: .vertical).lineLimit(2...6).accessibilityIdentifier("card-front")
                }
                Section("Back") {
                    if card.imageSide == .back { picture }
                    TextField(card.imageSide == .back ? "Notes (optional)" : "Answer", text: $card.back, axis: .vertical).lineLimit(3...12).accessibilityIdentifier("card-back")
                }
                Section {
                    Picker("Show the circled picture on", selection: $card.imageSide) {
                        Text("Front").tag(StudyCard.Side.front)
                        Text("Back").tag(StudyCard.Side.back)
                    }
                }
            }
            .navigationTitle("Review card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(card); dismiss() }.disabled(!valid) }
            }
        }
        .tint(Color(Theme.accent))
        .interactiveDismissDisabled() // an outside tap shouldn't lose what was typed
    }
    private var valid: Bool {
        let f = !card.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, b = !card.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return card.imageSide == .front ? b : f
    }
    @ViewBuilder private var picture: some View {
        if let i = UIImage(data: card.region.png) { Image(uiImage: i).resizable().scaledToFit().background(.white).frame(maxWidth: 180 * i.size.width / max(1, i.size.height)) }
    }
}

/// One sitting: every due card across the given notebooks, then done.
struct ReviewView: View {
    let stores: [StudyStore]
    /// Jump back to where the card came from. nil when reviewing across notebooks.
    var show: ((StudyCard) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [(StudyStore, StudyCard)] = []
    @State private var total = 0
    @State private var revealed = false
    @State private var started = false

    var body: some View {
        NavigationStack {
            Group {
                if let (store, card) = queue.first { face(store, card) }
                else if started { finished }
            }
            .navigationTitle(queue.isEmpty ? "Review" : "\(total - queue.count + 1) of \(total)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .tint(Color(Theme.accent))
        .onAppear {
            guard !started else { return }
            queue = stores.flatMap { s in s.due().map { (s, $0) } }.sorted { $0.1.due < $1.1.due }
            total = queue.count
            started = true
        }
    }

    private var finished: some View {
        let next = stores.flatMap(\.cards).map(\.due).min()
        return ContentUnavailableView {
            Label(total == 0 ? "Nothing due" : "Done for now", systemImage: "checkmark.circle")
        } description: {
            if let next { Text("Next card \(next > Date() ? next.formatted(.relative(presentation: .named)) : "is ready now").") }
            else { Text("Save a card from an answer, or lasso something and tap Card.") }
        }
    }

    private func face(_ store: StudyStore, _ card: StudyCard) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                if card.imageSide == .front { picture(card) }
                if !card.front.isEmpty { Text(card.front).font(.title3.weight(.semibold)).multilineTextAlignment(.center) }
            }
            .padding(20)
            Divider()
            if revealed {
                if card.imageSide == .back { picture(card).padding(20) }
                if !card.back.isEmpty { AnswerView(turns: [.init(question: "", answer: card.back)], streaming: false).id(card.id) } else { Spacer() }
                HStack(spacing: 12) {
                    grade("Again", .again, .red, store, card)
                    grade("Hard", .hard, .orange, store, card)
                    grade("Good", .good, .green, store, card)
                }
                .padding(16)
            } else {
                Spacer()
                Button("Show answer") { revealed = true }.buttonStyle(.borderedProminent).controlSize(.large).padding(24)
                    .accessibilityIdentifier("show-answer")
            }
            HStack {
                if let show { Button("Show on page") { dismiss(); show(card) } }
                Spacer()
                Button("Delete card", role: .destructive) { store.delete(card); advance() }
            }
            .font(.footnote).padding(.horizontal, 20).padding(.bottom, 14)
        }
    }
    @ViewBuilder private func picture(_ c: StudyCard) -> some View {
        if let i = UIImage(data: c.region.png) {
            Image(uiImage: i).resizable().scaledToFit().background(.white).clipShape(.rect(cornerRadius: 8)).frame(maxWidth: 240 * i.size.width / max(1, i.size.height))
        }
    }
    private func grade(_ t: String, _ g: StudyCard.Grade, _ color: Color, _ store: StudyStore, _ card: StudyCard) -> some View {
        Button {
            var c = card
            c.grade(g)
            store.save(c)
            advance()
        } label: {
            VStack(spacing: 2) { Text(t).fontWeight(.semibold); Text(StudyCard.label(card.interval(g))).font(.caption) }.foregroundStyle(Color.primary).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered).tint(color).controlSize(.large)
        .accessibilityIdentifier("grade-\(t)")
    }
    private func advance() { queue.removeFirst(); revealed = false }
}

// MARK: Export

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}
