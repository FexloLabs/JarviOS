import Foundation
import Security

struct APISettings: Codable, Equatable, Sendable {
    var base = "https://api.openai.com/v1"
    var model = ""

    var endpoint: URL? {
        guard let parts = URLComponents(string: base),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil else { return nil }
        return parts.url?.appending(path: "chat/completions")
    }

    func save(key: String) throws {
        guard endpoint != nil, !model.isEmpty, !key.isEmpty else {
            throw ChatError("Укажите HTTPS Base URL, модель и ключ.")
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "JarviOS.API",
            kSecAttrAccount as String: base
        ]
        let data = Data(key.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ChatError("Не удалось сохранить ключ в Keychain.") }
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "apiSettings")
    }

    static func read() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "apiSettings"),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }

    func key() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "JarviOS.API",
            kSecAttrAccount as String: base,
            kSecReturnData as String: true
        ]
        var value: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &value) == errSecSuccess,
              let data = value as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private struct Response: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let message: Message
        }
        let choices: [Choice]
    }

    func respond(history: [Turn], question: String) async throws -> String {
        let token = key()
        guard let endpoint, !token.isEmpty, !model.isEmpty else {
            throw ChatError("Сначала настройте API.")
        }
        var messages = history.flatMap {
            [["role": "user", "content": $0.question], ["role": "assistant", "content": $0.answer]]
        }
        messages.append(["role": "user", "content": question])
        var request = URLRequest(url: endpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "messages": messages])
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200...299: break
        case 401, 403: throw ChatError("Проверьте ключ и доступ к модели.")
        case 429: throw ChatError("Провайдер ограничил запросы. Повторите позже.")
        default: throw ChatError("Ошибка API (HTTP \(code)). Проверьте адрес и модель.")
        }
        guard let result = try? JSONDecoder().decode(Response.self, from: data),
              let text = result.choices.first?.message.content else {
            throw ChatError("Нужен API с поддержкой OpenAI Chat Completions.")
        }
        return text
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
