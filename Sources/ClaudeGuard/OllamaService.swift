import Foundation

actor OllamaService {
    private let endpoint = URL(string: "http://localhost:11434/api/generate")!
    private let model = "llama3.2"
    private let fallbackMessage = "（Ollama の応答がありませんでした。`ollama serve` が起動しているか、`ollama pull llama3.2` でモデルを取得済みか確認してください）"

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

        // llama3.2 のローカル推論は 10〜20 秒かかるため余裕を持って 60 秒
        var request = URLRequest(url: endpoint, timeoutInterval: 60.0)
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
