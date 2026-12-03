import SwiftUI
import WebKit

struct AskPanel: View {
    @ObservedObject var session: AskSession
    var makeCard: (AskSession.Turn) -> Void = { _ in }
    var close: () -> Void
    @State private var question = ""
    @State private var key = ""
    @State private var zoomed = false
    @StateObject private var keyboard = KeyboardCover()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if session.turns.isEmpty { starter } else { AnswerView(turns: session.turns, streaming: session.streaming) }
            if let e = session.error, !session.needsKey { errorRow(e) }
            if session.needsKey { keyEntry }
            if !session.turns.isEmpty, !session.streaming { actions }
            attachments
            composer
        }
        .padding(.bottom, max(14, keyboard.height))
        .animation(.easeOut(duration: 0.22), value: keyboard.height)
        .background(Color(.systemBackground))
        .sheet(isPresented: $zoomed) { sentImage }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { zoomed = true } label: {
                if let img = UIImage(data: session.regions[0].png) {
                    Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: 120, maxHeight: 64)
                        .background(.white).clipShape(.rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(Theme.accent).opacity(0.5)))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Circled selection, tap to see exactly what is sent")
            .accessibilityIdentifier("sent-thumb")
            VStack(alignment: .leading, spacing: 2) {
                Text("Ask AI").font(.headline)
                Text(where_).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Change API key", systemImage: "key") { session.needsKey = true }
                Button("Remove API key", systemImage: "trash", role: .destructive) { AskSettings.key = nil; session.needsKey = true }
            } label: { Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(.secondary) }
                .accessibilityLabel("API key options")
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                .buttonStyle(.plain)
                .accessibilityLabel("Close answer")
        }
        .padding(14)
    }

    private var where_: String {
        let pages = Set(session.regions.map { $0.lasso.page + 1 }).sorted().map(String.init).joined(separator: ", ")
        return session.regions.count == 1 ? "Page \(pages)" : "\(session.regions.count) regions · p. \(pages)"
    }

    private var actions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let t = session.turns.last(where: { !$0.answer.isEmpty && $0.note == nil }) {
                    Button { makeCard(t) } label: { Label("Save as card", systemImage: "rectangle.stack.badge.plus") }
                        .accessibilityIdentifier("save-card")
                }
                ForEach(StudyAction.allCases.filter { $0 != .explain }) { a in
                    Button { session.send(a.prompt) } label: { Label(a.rawValue, systemImage: a.icon) }
                }
            }
            .font(.footnote.weight(.medium)).buttonStyle(.bordered).buttonBorderShape(.capsule)
            .padding(.horizontal, 14).padding(.vertical, 6)
        }
    }

    /// Regions circled since the last answer. They go out with the next question.
    @ViewBuilder private var attachments: some View {
        let extra = session.turns.isEmpty ? Array(session.pending.dropFirst()) : session.pending
        if !extra.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(extra) { r in
                        HStack(spacing: 6) {
                            if let i = UIImage(data: r.png) { Image(uiImage: i).resizable().scaledToFit().frame(maxWidth: 90, maxHeight: 40).background(.white).clipShape(.rect(cornerRadius: 4)) }
                            Text("p. \(r.lasso.page + 1)").font(.caption).foregroundStyle(.secondary)
                            Button { session.detach(r) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                                .accessibilityLabel("Remove region")
                        }
                        .padding(6).background(Color(Theme.accent).opacity(0.1), in: .rect(cornerRadius: 8))
                    }
                }
                .padding(.horizontal, 14)
            }
            .accessibilityIdentifier("attachments")
        }
    }

    private var starter: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Ask anything about what you circled.").font(.title3.weight(.semibold))
                Button { session.send(StudyAction.explain.prompt) } label: { Label("Explain this", systemImage: "lightbulb") }
                    .buttonStyle(.borderedProminent)
                ForEach(StudyAction.allCases.filter { $0 != .explain }) { a in
                    Button { session.send(a.prompt) } label: { Label(a.rawValue, systemImage: a.icon) }.buttonStyle(.bordered)
                }
                Text("Only the circled image and your question are sent to Google. The rest of the page isn't.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
    }

    private func errorRow(_ e: GeminiClient.Failure) -> some View {
        HStack(alignment: .top) {
            Text(e.localizedDescription).font(.footnote)
            Spacer()
            if session.canRetry { Button("Try again") { session.retry() }.font(.footnote.weight(.semibold)) }
        }
        .padding(12)
        .background(Color.orange.opacity(0.14))
    }

    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.error.map { $0.localizedDescription } ?? "Add your Gemini API key to get answers.").font(.footnote)
            HStack {
                SecureField("API key", text: $key).textFieldStyle(.roundedBorder).accessibilityIdentifier("api-key")
                if AskSettings.key != nil { Button("Cancel") { session.needsKey = false; key = "" } }
                Button("Save") { session.saveKey(key); key = "" }.buttonStyle(.borderedProminent).disabled(key.isEmpty)
            }
            Text("Create one at aistudio.google.com. It's kept in this iPad's Keychain. With an unpaid key, Google may use what you send to improve its products, and people may review it.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(Theme.accent).opacity(0.08))
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(session.turns.isEmpty ? "Ask about this…" : "Ask a follow-up…", text: $question)
                .onSubmit(submit)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                .accessibilityIdentifier("question")
            if session.streaming {
                Button { session.stop() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 32)) }
                    .accessibilityLabel("Stop")
            } else {
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)) }
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Send")
            }
        }
        .padding(12)
    }

    private func submit() {
        let q = question
        guard !session.streaming else { return }
        question = ""
        session.send(q)
    }

    private var sentImage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(session.regions) { r in
                        if let img = UIImage(data: r.png) { Image(uiImage: img).resizable().scaledToFit().frame(maxWidth: .infinity).padding() }
                    }
                }
            }
            .background(Color(.systemGray5))
            .navigationTitle("Exactly what Ask AI sees")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { zoomed = false } }
        }
    }
}

/// How far the on-screen keyboard reaches up from the bottom of the screen.
final class KeyboardCover: ObservableObject {
    @Published var height: CGFloat = 0
    private var token: NSObjectProtocol?
    init() {
        token = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] n in
            guard let end = n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let screen = n.object as? UIScreen ?? (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen else { return }
            // A floating keyboard doesn't reach the bottom edge and covers nothing we need to move.
            let docked = end.maxY >= screen.bounds.maxY - 1 && end.width > screen.bounds.width * 0.8
            self?.height = docked ? max(0, screen.bounds.maxY - end.minY) : 0
        }
    }
    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

/// Transcript. A local web view so equations render as real math (TeX to MathML, no network, no dependencies).
struct AnswerView: UIViewRepresentable {
    let turns: [AskSession.Turn]
    let streaming: Bool

    final class Coordinator: NSObject, WKNavigationDelegate {
        var ready = false
        var latest: String?
        var scheduled = false
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { ready = true; push(w) }
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            decisionHandler(a.navigationType == .other ? .allow : .cancel) // answers can't navigate anywhere
        }
        func schedule(_ w: WKWebView) {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self, weak w] in
                self?.scheduled = false
                if let w { self?.push(w) }
            }
        }
        private func push(_ w: WKWebView) {
            guard ready, let j = latest else { return }
            w.evaluateJavaScript("render(\(j))")
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.navigationDelegate = context.coordinator
        w.accessibilityIdentifier = "answer"
        if let u = Bundle.main.url(forResource: "answer", withExtension: "html"),
           let html = try? String(contentsOf: u, encoding: .utf8) { w.loadHTMLString(html, baseURL: nil) }
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        let list = turns.enumerated().map { i, t -> [String: Any] in
            ["q": t.question, "a": t.answer, "note": t.note ?? "", "busy": streaming && i == turns.count - 1]
        }
        guard let d = try? JSONSerialization.data(withJSONObject: list), let s = String(data: d, encoding: .utf8) else { return }
        context.coordinator.latest = s.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        context.coordinator.schedule(w)
    }
}
