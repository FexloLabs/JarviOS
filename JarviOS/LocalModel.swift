import Foundation
import MLXLMCommon
import MLXVLM
import Tokenizers

private struct OfflineTokenizer: MLXLMCommon.Tokenizer {
    let tokenizer: any Tokenizers.Tokenizer
    var bosToken: String? { tokenizer.bosToken }
    var eosToken: String? { tokenizer.eosToken }
    var unknownToken: String? { tokenizer.unknownToken }
    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        tokenizer.encode(text: text, addSpecialTokens: addSpecialTokens)
    }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        tokenizer.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }
    func convertIdToToken(_ id: Int) -> String? { tokenizer.convertIdToToken(id) }
    func convertTokenToId(_ token: String) -> Int? { tokenizer.convertTokenToId(token) }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        try tokenizer.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
    }
}

private struct LocalLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        OfflineTokenizer(tokenizer: try await AutoTokenizer.from(modelFolder: directory))
    }
}

actor LocalModel {
    private var weights: ModelContainer?

    func unload() { weights = nil }

    func respond(history: [Turn], question: String) async throws -> String {
        guard QwenFiles.installed else { throw ChatError("Сначала скачайте Qwen в настройках.") }
        if weights == nil {
            let loaded = try await VLMModelFactory.shared.loadContainer(
                from: QwenFiles.folder, using: LocalLoader())
            try Task.checkCancellation()
            weights = loaded
        }
        guard let weights else { throw CancellationError() }
        try Task.checkCancellation()
        let messages: [Chat.Message] = history.flatMap {
            [Chat.Message.user($0.question), Chat.Message.assistant($0.answer)]
        }
        // Reuse only the weights. A new session gets a fresh KV cache on every turn.
        let session = ChatSession(weights, history: messages,
                                  generateParameters: .init(maxTokens: 1024, prefill: .init(stepSize: 128)),
                                  additionalContext: ["enable_thinking": false])
        let answer = try await session.respond(to: question)
        try Task.checkCancellation()
        return answer
    }
}
