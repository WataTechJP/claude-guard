import Foundation
import AppKit

final class HTTPServer: @unchecked Sendable {
    private let port: UInt16 = 7765
    private var serverSocket: Int32 = -1
    private let requestQueue = DispatchQueue(label: "com.claudeguard.requests")
    private weak var appDelegate: AppDelegate?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
    }

    func start() {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else {
            logError("socket() 失敗: errno=\(errno)")
            return
        }

        // SO_REUSEADDR で再起動時の TIME_WAIT を回避
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        // 127.0.0.1 のみにバインド — 外部からのアクセスを防ぐ
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            logError("bind() 失敗: errno=\(errno) (port \(port) は使用中の可能性)")
            close(sock)
            showPortError(errno)
            return
        }

        guard listen(sock, 10) == 0 else {
            logError("listen() 失敗: errno=\(errno)")
            close(sock)
            return
        }

        serverSocket = sock
        logInfo("HTTP サーバー起動: port \(port)")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        if serverSocket >= 0 {
            close(serverSocket)
            serverSocket = -1
        }
    }

    // MARK: - Accept loop

    private func acceptLoop() {
        while serverSocket >= 0 {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientSock = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    accept(serverSocket, $0, &len)
                }
            }
            guard clientSock >= 0 else {
                if serverSocket >= 0 { logError("accept() 失敗: errno=\(errno)") }
                continue
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(socket: clientSock)
            }
        }
    }

    // MARK: - Client handling

    private func handleClient(socket: Int32) {
        // recv でリクエスト全体を読む
        var buffer = [UInt8](repeating: 0, count: 65536)
        let bytesRead = recv(socket, &buffer, buffer.count, 0)
        defer { close(socket) }

        guard bytesRead > 0 else { return }

        let rawData = Data(buffer[0..<bytesRead])
        guard let rawString = String(data: rawData, encoding: .utf8),
              let body = extractHTTPBody(from: rawString),
              let bodyData = body.data(using: .utf8),
              let request = try? JSONDecoder().decode(ApprovalRequest.self, from: bodyData) else {
            sendErrorResponse(socket: socket, message: "JSON パース失敗")
            return
        }

        // requestQueue (serial) で逐次処理 — ダイアログが重ならないよう
        // タイムアウト: pre_tool_use.py の 120s より少し長い 130s
        let done = DispatchSemaphore(value: 0)
        var result = ApprovalResponse(approved: true)

        requestQueue.async { [weak self] in
            guard let self = self, let appDelegate = self.appDelegate else {
                done.signal()
                return
            }

            let taskDone = DispatchSemaphore(value: 0)
            Task { @MainActor in
                result = await appDelegate.handleApprovalRequest(request)
                taskDone.signal()
            }
            // タイムアウト付きで待機 — デッドロック防止
            if taskDone.wait(timeout: .now() + 130) == .timedOut {
                result = ApprovalResponse(approved: false, message: "タイムアウト: ユーザーの応答がありませんでした")
            }
            done.signal()
        }

        // クライアントスレッドもタイムアウト付きで待機
        if done.wait(timeout: .now() + 135) == .timedOut {
            result = ApprovalResponse(approved: false, message: "サーバータイムアウト")
        }
        sendJSONResponse(socket: socket, body: result)
    }

    // MARK: - HTTP helpers

    private func extractHTTPBody(from raw: String) -> String? {
        guard let range = raw.range(of: "\r\n\r\n") else { return nil }
        let body = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    private func sendJSONResponse(socket: Int32, body: ApprovalResponse) {
        guard let bodyData = try? JSONEncoder().encode(body),
              let bodyString = String(data: bodyData, encoding: .utf8) else { return }
        let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n\(bodyString)"
        sendRaw(socket: socket, text: response)
    }

    private func sendErrorResponse(socket: Int32, message: String) {
        // JSONEncoder で安全にエンコード（文字列補間によるインジェクション防止）
        let payload = ApprovalResponse(approved: false, message: message)
        sendJSONResponse(socket: socket, body: payload)
    }

    private func sendRaw(socket: Int32, text: String) {
        text.withCString { ptr in
            _ = send(socket, ptr, strlen(ptr), 0)
        }
    }

    // MARK: - Logging

    private func logInfo(_ message: String) {
        let line = "[ClaudeGuard] \(message)\n"
        fputs(line, stderr)
        appendToLog(line)
    }

    private func logError(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(timestamp)] ERROR: \(message)\n"
        fputs(line, stderr)
        appendToLog(line)
    }

    private func appendToLog(_ line: String) {
        let path = "/tmp/claudeguard.error.log"
        if let data = line.data(using: .utf8) {
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
    }

    private func showPortError(_ errNo: Int32) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Claude Guard: ポートエラー"
            alert.informativeText = "ポート \(self.port) が使用できません（errno=\(errNo)）\n詳細: /tmp/claudeguard.error.log"
            alert.alertStyle = .critical
            alert.runModal()
        }
    }
}
