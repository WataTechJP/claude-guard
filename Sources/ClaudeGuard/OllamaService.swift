import Foundation

actor OllamaService {
    private let endpoint = URL(string: "http://localhost:11434/api/generate")!
    private let model = "llama3.2"
    private let fallbackMessage = "（Ollama が利用できないため説明を取得できませんでした）"

    func explain(command: String, cwd: String) async -> String {
        let prompt = """
        以下のシェルコマンドを日本語で簡潔に説明してください（2〜3文程度）。
        コマンドの目的、主なオプション、潜在的なリスクがあれば言及してください。

        コマンド: \(command)
        実行ディレクトリ: \(cwd)
        """

        let body: [String: Any] = [
            "model": model,
            "prompt": prompt,
            "stream": false
        ]

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            return fallbackMessage
        }

        var request = URLRequest(url: endpoint, timeoutInterval: 5.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = bodyData

        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let response = json["response"] as? String {
                return response.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return fallbackMessage
        } catch {
            return fallbackMessage
        }
    }
}
