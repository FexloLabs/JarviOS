import Foundation

actor LateReply {
    private var reply: CheckedContinuation<String, Never>?
    var waiting: Bool { reply != nil }
    func wait() async -> String {
        await withCheckedContinuation { reply = $0 }
    }
    func finish() { reply?.resume(returning: "stale"); reply = nil }
}

@main struct ResetTests {
    @MainActor static func main() async throws {
        try verifyDownloads()
        checkSettings()
        let suite = UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let chat = Conversation(preferences: preferences)
        precondition(!chat.autoSearch)
        let web = try WebSearch.parseWeb(Data(#"{"data":{"web":[{"title":"Example","url":"https://example.org","description":"source snippet"},{"url":"javascript:x","description":"bad"}]}}"#.utf8))
        let wiki = try WebSearch.parseWiki(Data(#"{"pages":[{"id":1,"title":"Swift","excerpt":"<span>Swift</span>"}]}"#.utf8), language: "en")
        precondition(wiki.wikiOnly && wiki.sources.first?.snippet == "Swift")
        precondition(web.sources.count == 1 && !web.wikiOnly)
        chat.draft = "search"
        chat.autoSearch = true
        chat.send(search: { query in
            precondition(query == "search")
            return web
        }) { _, prompt in
            if prompt.contains("optional web search tool") { return "[[SEARCH_WEB]]" }
            precondition(prompt.contains("source snippet"))
            return "Answer [1]"
        }
        while chat.pending != nil { await Task.yield() }
        precondition(chat.turns.first?.question == "search" && chat.turns.first?.evidence == web)
        precondition(chat.autoSearch && !chat.searching)
        chat.draft = "hello"
        chat.send(search: { _ in fatalError("Unnecessary search") }) { history, _ in
            precondition(history.first?.question == "search")
            return "Hi"
        }
        while chat.pending != nil { await Task.yield() }
        precondition(chat.turns.last?.answer == "Hi" && chat.turns.last?.evidence == nil)
        chat.reset()
        precondition(chat.autoSearch && Conversation(preferences: preferences).autoSearch)
        chat.autoSearch = false
        chat.draft = "offline"
        chat.send(search: { _ in fatalError("No permission to search") }) { _, prompt in
            precondition(prompt == "offline")
            return "[[SEARCH_WEB]]"
        }
        while chat.pending != nil { await Task.yield() }
        precondition(chat.turns.first?.evidence == nil)
        chat.reset()
        print("Search filtering, routing, opt-out and persistence passed")
        chat.draft = "first"
        chat.send { history, question in
            precondition(history.isEmpty && question == "first")
            return "answer"
        }
        while chat.pending != nil { await Task.yield() }
        precondition(chat.turns.count == 1)
        let late = LateReply()
        chat.draft = "second"
        chat.send { history, _ in
            precondition(history.count == 1)
            return await late.wait()
        }
        while !(await late.waiting) { await Task.yield() }
        chat.draft = "unsent"
        chat.reset()
        precondition(chat.turns.isEmpty && chat.draft.isEmpty && chat.pending == nil)
        chat.draft = "fresh"
        chat.send { history, question in
            precondition(history.isEmpty && question == "fresh")
            return "new answer"
        }
        await late.finish()
        while chat.pending != nil { await Task.yield() }
        precondition(chat.turns.count == 1 && chat.turns.first?.answer == "new answer")
        chat.reset()
        chat.draft = "fail"
        chat.send { _, _ in throw ChatError("test") }
        while chat.pending != nil { await Task.yield() }
        precondition(chat.error != nil)
        chat.reset()
        precondition(chat.error == nil && chat.turns.isEmpty && chat.draft.isEmpty)
        print("Reset, stale response, clean history and error recovery passed")
    }

    static func checkSettings() {
        var settings = APISettings()
        for invalid in ["http://host/v1", "https://secret@host/", "https://host/?key=something"] {
            settings.base = invalid
            precondition(settings.endpoint == nil)
        }
        settings.base = "https://example.org/v1/"
        precondition(settings.endpoint?.absoluteString == "https://example.org/v1/chat/completions")
        print("HTTPS endpoint validation passed")
    }

    static func verifyDownloads() throws {
        precondition(QwenFiles.assets.contains { $0.name == "model.safetensors" })
        precondition(QwenFiles.total > 3_000_000_000)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let asset = QwenFiles.Asset(name: "sample", size: 3,
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data("abc".utf8).write(to: file)
        try QwenFiles.verify(file, asset: asset)
        for bad in ["abd", "ab"] {
            try Data(bad.utf8).write(to: file)
            do {
                try QwenFiles.verify(file, asset: asset)
                fatalError("Corrupt or incomplete file was accepted")
            } catch is ChatError {}
        }
        print("File size and SHA-256 verification passed")
    }
}
