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
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()

    // Both providers receive only completed turns from the current conversation.
    func send(using responder: @escaping Responder) {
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
        draft = ""
        let history = turns
        let previous = job
        job = Task { [weak self] in
            // Wait for cancelled inference to release its session before allocating another.
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                let answer = try await responder(history, question)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let self, self.requestID == id else { return }
                guard !answer.isEmpty else { throw ChatError("Модель вернула пустой ответ.") }
                self.turns.append(Turn(question: question, answer: answer))
                self.pending = nil
                self.job = nil
            } catch {
                guard let self, self.requestID == id else { return }
                self.error = error.localizedDescription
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
        pending = nil
        draft = ""
        error = nil
    }
}
