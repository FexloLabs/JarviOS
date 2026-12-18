import SwiftUI

@MainActor @Observable
final class Assistant {
    let chat = Conversation()
    let download = ModelDownload()
    let local = LocalModel()
    private(set) var api = APISettings.read()
    private(set) var engine = Engine(rawValue: UserDefaults.standard.string(forKey: "engine") ?? "") ?? .qwen

    var ready: Bool {
        engine == .qwen ? download.installed : api.endpoint != nil && !api.model.isEmpty
    }

    func select(_ mode: Engine) {
        guard mode != engine else { return }
        chat.reset()
        engine = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "engine")
        if mode == .api { Task { await local.unload() } }
    }

    func configure(_ value: APISettings, key: String) throws {
        try value.save(key: key)
        chat.reset()
        api = value
    }

    func send() {
        switch engine {
        case .qwen:
            chat.send { [local] history, question in
                try await local.respond(history: history, question: question)
            }
        case .api:
            chat.send { [api] history, question in
                try await api.respond(history: history, question: question)
            }
        }
    }
}

struct ModelSettings: View {
    let assistant: Assistant
    @Environment(\.dismiss) private var dismiss
    @State private var config = APISettings()
    @State private var key = ""
    @State private var searchKey = ""
    @State private var keyStatus = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Источник", selection: Binding(get: { assistant.engine }, set: assistant.select)) {
                        ForEach(Engine.allCases, id: \.self) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }.pickerStyle(.segmented)
                } footer: {
                    Text("При смене режима или сохранении API начнётся новый диалог.")
                }
                if assistant.engine == .qwen {
                    downloadSection
                } else {
                    Section {
                        TextField("HTTPS Base URL", text: $config.base)
                            .keyboardType(.URL)
                            .onChange(of: config.base) { _, _ in
                                key = config.base == assistant.api.base ? assistant.api.key() : ""
                            }
                        TextField("Идентификатор модели", text: $config.model)
                        SecureField("API-ключ", text: $key)
                        if let error { Text(error).foregroundStyle(.red) }
                        Button("Сохранить API") {
                            do {
                                try assistant.configure(config, key: key)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                        .disabled(config.endpoint == nil || config.model.isEmpty || key.isEmpty)
                    } header: {
                        Text("OpenAI-совместимый API")
                    } footer: {
                        Text("Укажите базовый адрес до /chat/completions. Ключ хранится в Keychain для этого адреса. Провайдер получит ваши сообщения и историю текущего чата. Возможна оплата по его тарифу.")
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                Section {
                    SecureField("Ключ Firecrawl (необязательно)", text: $searchKey)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("Сохранить настройки поиска") {
                        do {
                            try Vault.save(searchKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                           for: WebSearch.keyAccount)
                            keyStatus = "Сохранено"
                        } catch { keyStatus = error.localizedDescription }
                    }
                    if !keyStatus.isEmpty { Text(keyStatus).font(.caption) }
                } header: {
                    Text("Поиск в сети")
                } footer: {
                    Text("Без ключа Firecrawl может ограничить поиск. Тогда JARVIS попробует найти статьи в Википедии. Чтобы убрать ключ, сохраните пустое поле.")
                }
            }
            .navigationTitle("Модель")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрыть") { dismiss() } }
            .onAppear {
                config = assistant.api
                key = config.key()
                searchKey = Vault.read(WebSearch.keyAccount)
            }
        }
    }

    private var downloadSection: some View {
        let model = assistant.download
        return Section {
            Label("Qwen3.5-4B · 4 бит", systemImage: "iphone")
            if model.installed {
                Label("Скачана на iPhone", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if model.running {
                ProgressView(value: Double(model.bytes), total: Double(QwenFiles.total))
                Text(model.checking ? "Проверка файлов…" : "Загружено \(model.bytes.formatted(.byteCount(style: .file)))")
                    .font(.caption.monospacedDigit())
                Button("Отменить загрузку", role: .destructive) { model.cancel() }
            } else {
                Button {
                    model.start()
                } label: {
                    Label("Скачать модель · 3,1 ГБ", systemImage: "arrow.down.circle")
                }
                if let error = model.error { Text(error).foregroundStyle(.red) }
            }
        } footer: {
            Text("Файлы загружаются с Hugging Face только по кнопке. Оставьте приложение открытым до завершения. После загрузки чат работает без сети. На iPhone с небольшим объёмом оперативной памяти модель может не запуститься.")
        }
    }
}

struct ChatPanel: View {
    let assistant: Assistant
    let openSource: (URL) -> Void
    @State private var settings = false
    @State private var resetting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var chat = assistant.chat
        NavigationStack {
            VStack(spacing: 12) {
                Button { settings = true } label: {
                    Label(assistant.engine == .qwen ? "Qwen3.5-4B · На устройстве" : "API · \(assistant.api.model)",
                          systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.medium)).lineLimit(1)
                }
                if !assistant.ready {
                    Spacer()
                    ContentUnavailableView {
                        Label("Выберите модель", systemImage: "sparkles")
                    } description: {
                        Text("Скачайте Qwen на iPhone или подключите свой API.")
                    } actions: {
                        Button(assistant.download.running ? "Ход загрузки" : "Настроить") {
                            settings = true
                        }.buttonStyle(.borderedProminent)
                    }
                    Spacer()
                } else {
                    transcript
                    if chat.pending == nil {
                        Toggle(isOn: $chat.searchNext) {
                            Label("Искать в сети", systemImage: "globe")
                        }.font(.subheadline).padding(.horizontal)
                        if chat.searchNext {
                            Text("Только этот вопрос уйдёт в Firecrawl и, если нет результатов, в Википедию.")
                                .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                        }
                    }
                    HStack(alignment: .bottom) {
                        TextField("Спросить JARVIS", text: $chat.draft, axis: .vertical)
                            .lineLimit(1...5).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                            .disabled(chat.pending != nil)
                        Button { assistant.send() } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.largeTitle)
                        }
                        .accessibilityLabel("Отправить")
                        .disabled(chat.pending != nil || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.padding(.horizontal)
                }
                Button("Сбросить модель", systemImage: "arrow.counterclockwise") { resetting = true }
                    .font(.footnote).padding(.bottom, 6)
            }
            .navigationTitle("JARVIS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрыть") { dismiss() } }
            .sheet(isPresented: $settings) { ModelSettings(assistant: assistant) }
            .confirmationDialog("Сбросить модель?", isPresented: $resetting, titleVisibility: .visible) {
                Button("Очистить контекст", role: .destructive) { chat.reset() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Ответ остановится, история и черновик удалятся. Скачанная модель и настройки API останутся.")
            }
        }
    }

    private var transcript: some View {
        let chat = assistant.chat
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if chat.turns.isEmpty && chat.pending == nil && chat.error == nil {
                        Text("Новый диалог").font(.title2.bold())
                        Text("Для обсуждения страницы вставьте нужный фрагмент в сообщение.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(chat.turns) { turn in
                        question(turn.question)
                        Text(turn.answer).textSelection(.enabled)
                        if let evidence = turn.evidence {
                            references(evidence)
                        }
                    }
                    if let pending = chat.pending {
                        question(pending)
                        ProgressView(chat.searching ? "Ищу в сети…" : "Готовлю ответ…")
                    }
                    if let error = chat.error { Text(error).foregroundStyle(.red) }
                    Color.clear.frame(height: 1).id("end")
                }.padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.pending, initial: true) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private func references(_ evidence: Evidence) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(evidence.wikiOnly ? "Общий поиск недоступен · Только Википедия" : "Источники")
                .font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(Array(evidence.sources.enumerated()), id: \.offset) { index, source in
                Button { openSource(source.url) } label: {
                    VStack(alignment: .leading) {
                        Text("[\(index + 1)] \(source.title)").lineLimit(2)
                        Text(source.url.host ?? "").font(.caption).foregroundStyle(.secondary)
                    }.multilineTextAlignment(.leading)
                }
            }
        }.font(.subheadline)
    }

    private func question(_ text: String) -> some View {
        Text(text).textSelection(.enabled).padding(12)
            .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
