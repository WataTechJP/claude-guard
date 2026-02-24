import Foundation
import AppKit

final class HTTPServer: @unchecked Sendable {
    private let port: UInt16 = 7765
    private var serverSocket: Int32 = -1
    private let requestQueue = DispatchQueue(label: "com.claudeguard.requests")
    private weak var appDelegate: AppDelegate?

    /// ログ保存先: ~/Library/Logs/ClaudeGuard/guard.log
    private let logPath: String = {
        let dir = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Logs/ClaudeGuard")
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true, attributes: nil
        )
        return (dir as NSString).appendingPathComponent("guard.log")
    }()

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
        var buffer = [UInt8](repeating: 0, count: 65536)
        let bytesRead = recv(socket, &buffer, buffer.count, 0)
        defer { close(socket) }

        guard bytesRead > 0 else { return }

        let rawData = Data(buffer[0..<bytesRead])
        guard let rawString = String(data: rawData, encoding: .utf8) else {
            sendErrorResponse(socket: socket, message: "不正なリクエスト")
            return
        }

        // トークン検証 — 同一ユーザーの正規プロセスのみ受け付ける
        guard validateToken(from: rawString) else {
            logError("トークン検証失敗: 不正なリクエストをブロックしました")
            sendUnauthorizedResponse(socket: socket)
            return
        }

        guard let body = extractHTTPBody(from: rawString),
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
            if taskDone.wait(timeout: .now() + 130) == .timedOut {
                result = ApprovalResponse(approved: false, message: "タイムアウト: ユーザーの応答がありませんでした")
            }
            done.signal()
        }

        if done.wait(timeout: .now() + 135) == .timedOut {
            result = ApprovalResponse(approved: false, message: "サーバータイムアウト")
        }
        sendJSONResponse(socket: socket, body: result)
    }

    // MARK: - Token validation

    /// HTTP ヘッダから X-Guard-Token を取り出し、ファイルのトークンと比較する。
    /// AppDelegate の @MainActor プロパティには触れず、ファイルから直接読む。
    private func validateToken(from rawRequest: String) -> Bool {
        let tokenPath = (NSHomeDirectory() as NSString)
            .appendingPathComponent(".claude/.guard_token")
        guard let storedToken = try? String(contentsOfFile: tokenPath, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !storedToken.isEmpty else {
            // トークンファイルがない = Claude Guard 起動直後か異常状態 → 拒否
            return false
        }

        let headerSection: String
        if let range = rawRequest.range(of: "\r\n\r\n") {
            headerSection = String(rawRequest[rawRequest.startIndex..<range.lowerBound])
        } else {
            headerSection = rawRequest
        }

        for line in headerSection.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("x-guard-token:") {
                let token = line.dropFirst("x-guard-token:".count)
                    .trimmingCharacters(in: .whitespaces)
                return constantTimeEqual(token, storedToken)
            }
        }
        return false
    }

    /// タイミング攻撃を防ぐための定数時間文字列比較
    private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = a.utf8
        let bb = b.utf8
        guard ab.count == bb.count else { return false }
        return zip(ab, bb).reduce(0 as UInt8) { $0 | ($1.0 ^ $1.1) } == 0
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
        let payload = ApprovalResponse(approved: false, message: message)
        sendJSONResponse(socket: socket, body: payload)
    }

    private func sendUnauthorizedResponse(socket: Int32) {
        let response = "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        sendRaw(socket: socket, text: response)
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
        guard let data = line.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? data.write(to: URL(fileURLWithPath: logPath))
        }
    }

    private func showPortError(_ errNo: Int32) {
        DispatchQueue.main.async {
            let logHint = (NSHomeDirectory() as NSString)
                .appendingPathComponent("Library/Logs/ClaudeGuard/guard.log")
            let alert = NSAlert()
            alert.messageText = "Claude Guard: ポートエラー"
            alert.informativeText = "ポート \(self.port) が使用できません（errno=\(errNo)）\n詳細: \(logHint)"
            alert.alertStyle = .critical
            alert.runModal()
        }
    }
}
