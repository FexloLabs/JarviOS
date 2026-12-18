import Foundation
import Observation

enum Engine: String, CaseIterable {
    case qwen, api
    var label: String { self == .qwen ? "Qwen3.5-4B" : "API" }
}

struct Turn: Identifiable, Equatable, Sendable {
    let id = UUID()
    let question: String
    let answer: String
    let evidence: Evidence?
}

struct ChatError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

@MainActor @Observable
final class Conversation {
    typealias Responder = @Sendable ([Turn], String) async throws -> String
    private(set) var turns = [Turn]()
    private(set) var pending: String?
    private(set) var error: String?
    var draft = ""
    var searchNext = false
    private(set) var searching = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()

    // Both providers receive only completed turns from the current conversation.
    func send(using responder: @escaping Responder) {
        send(search: WebSearch.search, using: responder)
    }

    func send(search: @escaping @Sendable (String) async throws -> Evidence,
              using responder: @escaping Responder) {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, pending == nil else { return }
        guard question.utf8.count <= 12000 else {
            error = "Сократите сообщение до 12 КБ."
            return
        }
        let id = UUID()
        requestID = id
        error = nil
        pending = question
        let useSearch = searchNext
        searching = useSearch
        searchNext = false
        draft = ""
        let history = turns
        let previous = job
        job = Task { [weak self] in
            // Wait for cancelled inference to release its session before allocating another.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                let evidence = useSearch ? try await search(question) : nil
                guard let self, self.requestID == id, !Task.isCancelled else { return }
                self.searching = false
                let answer = try await responder(history, evidence?.prompt(question) ?? question)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard self.requestID == id else { return }
                guard !answer.isEmpty else { throw ChatError("Модель вернула пустой ответ.") }
                self.turns.append(Turn(question: question, answer: answer, evidence: evidence))
                self.pending = nil
                self.job = nil
            } catch {
                guard let self, self.requestID == id else { return }
                self.error = error.localizedDescription
                self.searching = false
                self.searchNext = useSearch
                self.pending = nil
                self.draft = question
                self.job = nil
            }
        }
    }

    func reset() {
        requestID = UUID()
        job?.cancel()
        turns.removeAll()
        searching = false
        searchNext = false
        pending = nil
        draft = ""
        error = nil
    }
}
