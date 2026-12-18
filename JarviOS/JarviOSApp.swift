import SwiftUI
import WebKit

@main
struct JarviOSApp: App {
    var body: some Scene { WindowGroup { Browser() } }
}

struct Browser: View {
    @State private var assistant = Assistant()
    @State private var page = WebPage()
    @State private var address = ""
    @State private var showingChat = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if page.url == nil && !page.isLoading {
                Spacer()
                Image(systemName: "sparkles").font(.system(size: 44)).foregroundStyle(.tint)
                Text("JARVIS").font(.largeTitle.bold()).tracking(3).padding(.top)
                Text("Откройте сайт или задайте вопрос").foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding()
                Spacer()
            } else {
                WebView(page)
            }
            if page.isLoading { ProgressView(value: page.estimatedProgress) }
            HStack {
                TextField("Поиск или адрес сайта", text: $address)
                    .focused($editing).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().keyboardType(.webSearch)
                    .submitLabel(.go).onSubmit { open() }
                if page.url != nil {
                    Button { page.reload() } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Обновить")
                }
            }.padding(12).background(.quaternary, in: Capsule()).padding(.horizontal)
            HStack {
                Button {
                    if let item = page.backForwardList.backList.last { page.load(item) }
                } label: { Image(systemName: "chevron.left") }
                .disabled(page.backForwardList.backList.isEmpty).accessibilityLabel("Назад")
                Spacer()
                Button { showingChat = true } label: { Label("JARVIS", systemImage: "sparkles") }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                Spacer()
                Button {
                    if let item = page.backForwardList.forwardList.first { page.load(item) }
                } label: { Image(systemName: "chevron.right") }
                .disabled(page.backForwardList.forwardList.isEmpty).accessibilityLabel("Вперёд")
            }.padding(.horizontal, 30).padding(.vertical, 10)
        }
        .onChange(of: page.url) { _, url in if !editing { address = url?.absoluteString ?? "" } }
        .sheet(isPresented: $showingChat) {
            ChatPanel(assistant: assistant) { url in
                showingChat = false
                page.load(URLRequest(url: url))
            }
        }
    }

    private func open() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        editing = false
        let candidate = text.contains("://") ? text : "https://" + text
        if !text.contains(" "), let url = URL(string: candidate),
           url.scheme == "https", url.host?.contains(".") == true {
            page.load(URLRequest(url: url))
        } else {
            var search = URLComponents(string: "https://duckduckgo.com/")!
            search.queryItems = [URLQueryItem(name: "q", value: text)]
            if let url = search.url { page.load(URLRequest(url: url)) }
        }
    }
}
