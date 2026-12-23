import SwiftUI
import WebKit
import RecorderCore

@MainActor
private final class StudyTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate {
    let id = UUID()
    let web = WKWebView()
    @Published var location = ""
    @Published var title = "Вкладка"
    @Published var loading = false
    @Published var problem: String?
    override init() {
        super.init()
        web.navigationDelegate = self
        web.allowsBackForwardNavigationGestures = true
    }
    func open(_ value: String) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.contains("://") ? text : "https://" + text),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            problem = "Введи HTTPS-адрес учебного материала."
            return
        }
        problem = nil
        web.load(URLRequest(url: url))
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.request.url?.scheme?.lowercased() == "https" else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame == nil {
            decisionHandler(.cancel)
            webView.load(navigationAction.request)
        } else { decisionHandler(.allow) }
    }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        problem = nil
        loading = true
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        location = web.url?.absoluteString ?? ""
        title = web.title ?? web.url?.host ?? "Вкладка"
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false
        if (error as NSError).code != NSURLErrorCancelled { problem = error.localizedDescription }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false
        problem = error.localizedDescription
    }
}

private struct WebHost: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct StudyBrowser: View {
    let store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var tabs = [StudyTab()]
    @State private var index = 0
    var body: some View {
        NavigationStack {
            StudyPage(tab: tabs[index], store: store).id(tabs[index].id)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } }
                    ToolbarItem(placement: .principal) {
                        Menu("Вкладки (\(tabs.count))") {
                            ForEach(tabs.indices, id: \.self) { i in Button(tabs[i].title) { index = i } }
                            Button("Новая вкладка", systemImage: "plus") {
                                tabs.append(StudyTab())
                                index = tabs.count - 1
                            }.disabled(tabs.count >= 6)
                            Button("Закрыть вкладку", role: .destructive) {
                                let old = index
                                index = max(0, index - 1)
                                tabs[old].web.stopLoading()
                                tabs.remove(at: old)
                            }.disabled(tabs.count == 1)
                        }
                    }
                }
        }
    }
}

private struct StudyPage: View {
    @ObservedObject var tab: StudyTab
    let store: WorkspaceStore
    @State private var reader = false
    @State private var readingText = ""
    @State private var notice: String?
    @AppStorage("webBookmarks") private var saved = Data()
    private var bookmarks: [String] { (try? JSONDecoder().decode([String].self, from: saved)) ?? [] }
    var body: some View {
        VStack(spacing: 8) {
            TextField("Адрес страницы", text: $tab.location)
                .textFieldStyle(.roundedBorder).keyboardType(.URL).textInputAutocapitalization(.never)
                .autocorrectionDisabled().submitLabel(.go).onSubmit { tab.open(tab.location) }.padding(.horizontal)
            if tab.loading { ProgressView() }
            if let problem = tab.problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
            if let notice { Text(notice).font(.footnote) }
            WebHost(web: tab.web)
            HStack {
                Button("Назад", systemImage: "chevron.left") { tab.web.goBack() }.disabled(!tab.web.canGoBack)
                Spacer()
                Button("Вперёд", systemImage: "chevron.right") { tab.web.goForward() }.disabled(!tab.web.canGoForward)
                Spacer()
                Button("Режим чтения", systemImage: "text.justify") { extract(false) }.disabled(tab.web.url == nil)
                Spacer()
                Button("Выделение в заметку", systemImage: "square.and.pencil") { extract(true) }.disabled(tab.web.url == nil)
                Spacer()
                Menu {
                    if let href = tab.web.url?.absoluteString {
                        Button(bookmarks.contains(href) ? "Убрать закладку" : "Добавить закладку") {
                            var links = bookmarks
                            if links.contains(href) { links.removeAll { $0 == href } } else { links.append(href) }
                            if let data = try? JSONEncoder().encode(links) { saved = data }
                        }
                    }
                    ForEach(bookmarks, id: \.self) { link in Button(link) { tab.open(link) } }
                } label: { Label("Закладки", systemImage: "book") }
            }.labelStyle(.iconOnly).padding(.horizontal, 22).padding(.bottom, 8)
        }
        .sheet(isPresented: $reader) {
            NavigationStack {
                ScrollView { Text(readingText).font(.system(.title3, design: .serif)).lineSpacing(6).textSelection(.enabled).padding() }
                    .navigationTitle(tab.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Готово") { reader = false } }
            }
        }
    }
    private func extract(_ selection: Bool) {
        notice = nil
        let script = selection ? "window.getSelection().toString()" : "(document.querySelector('article, main') || document.body).innerText"
        guard let origin = tab.web.url else { return }
        tab.web.evaluateJavaScript(script) { value, error in
            guard tab.web.url == origin else { return }
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                notice = error?.localizedDescription ?? (selection ? "Сначала выдели текст на странице." : "Нет доступного текста.")
                return
            }
            if selection {
                do {
                    _ = try store.create(kind: .note, title: tab.title, text: text + "\n\n" + origin.absoluteString)
                    notice = "Выделение и ссылка добавлены в конспекты."
                } catch { notice = error.localizedDescription }
            } else { readingText = text; reader = true }
        }
    }
}
