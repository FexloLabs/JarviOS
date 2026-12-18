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
        let chat = Conversation()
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
}
