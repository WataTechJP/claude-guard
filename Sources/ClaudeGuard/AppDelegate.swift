import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var menu: NSMenu?
    private var history: [CommandHistoryEntry] = []
    private let maxHistoryCount = 5
    private let ollamaService = OllamaService()
    private var httpServer: HTTPServer?

    /// 起動時に生成するランダムトークン。
    /// pre_tool_use.py は ~/.claude/.guard_token から読み取り、
    /// リクエストヘッダ X-Guard-Token に付与する。
    private(set) var guardToken: String = ""

    // 一時停止フラグ — true のときダイアログをスキップして自動承認
    var isPaused: Bool = false

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupGuardToken()
        setupStatusItem()
        startHTTPServer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        httpServer?.stop()
        removeGuardToken()
    }

    // MARK: - Guard Token

    private func setupGuardToken() {
        guardToken = UUID().uuidString
        let tokenPath = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/.guard_token")
        let tokenDir = (tokenPath as NSString).deletingLastPathComponent

        // ディレクトリ作成（存在しない場合）
        try? FileManager.default.createDirectory(
            atPath: tokenDir, withIntermediateDirectories: true, attributes: nil
        )

        // トークンをファイルに書き込み（パーミッション 0600 でオーナーのみ読み取り可）
        guard let data = (guardToken + "\n").data(using: .utf8) else { return }
        FileManager.default.createFile(
            atPath: tokenPath,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
    }

    private func removeGuardToken() {
        let tokenPath = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/.guard_token")
        try? FileManager.default.removeItem(atPath: tokenPath)
    }

    // MARK: - Status Item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(pending: false)
        buildMenu()
    }

    private func updateStatusIcon(pending: Bool) {
        if isPaused {
            statusItem?.button?.title = "🛡️⏸"
        } else if pending {
            statusItem?.button?.title = "🛡️⏳"
        } else {
            statusItem?.button?.title = "🛡️"
        }
    }

    private func buildMenu() {
        let menu = NSMenu()

        let state = isPaused ? "Claude Guard（一時停止中）" : "Claude Guard（監視中）"
        let titleItem = NSMenuItem(title: state, action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

        menu.addItem(NSMenuItem.separator())

        let pauseTitle = isPaused ? "監視を再開する" : "一時停止する（全コマンドを自動承認）"
        let pauseItem = NSMenuItem(title: pauseTitle, action: #selector(togglePause), keyEquivalent: "p")
        pauseItem.target = self
        menu.addItem(pauseItem)

        menu.addItem(NSMenuItem.separator())

        let historyHeader = NSMenuItem(title: "最近の承認履歴:", action: nil, keyEquivalent: "")
        historyHeader.isEnabled = false
        menu.addItem(historyHeader)

        if history.isEmpty {
            let emptyItem = NSMenuItem(title: "　（履歴なし）", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            formatter.dateStyle = .none

            for entry in history.reversed() {
                let icon = entry.outcome == .approved ? "✅" : "❌"
                let time = formatter.string(from: entry.timestamp)
                let short = entry.command.count > 40 ? String(entry.command.prefix(40)) + "…" : entry.command
                let item = NSMenuItem(title: "\(icon) [\(time)] \(short)", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "終了", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        self.menu = menu
    }

    @objc private func togglePause() {
        isPaused.toggle()
        updateStatusIcon(pending: false)
        buildMenu()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - HTTP Server

    private func startHTTPServer() {
        httpServer = HTTPServer(appDelegate: self)
        httpServer?.start()
    }

    // MARK: - Approval

    func handleApprovalRequest(_ request: ApprovalRequest) async -> ApprovalResponse {
        if isPaused {
            addHistory(CommandHistoryEntry(command: request.command, outcome: .approved, timestamp: Date()))
            buildMenu()
            return ApprovalResponse(approved: true)
        }

        updateStatusIcon(pending: true)
        defer { updateStatusIcon(pending: false) }

        let explanation = await ollamaService.explain(command: request.command, cwd: request.cwd)
        let approved = showApprovalDialog(request: request, explanation: explanation)

        let outcome: CommandOutcome = approved ? .approved : .denied
        addHistory(CommandHistoryEntry(command: request.command, outcome: outcome, timestamp: Date()))
        buildMenu()

        if approved {
            return ApprovalResponse(approved: true)
        } else {
            return ApprovalResponse(approved: false, message: "ユーザーによって拒否されました")
        }
    }

    private func showApprovalDialog(request: ApprovalRequest, explanation: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Bash コマンドの実行を許可しますか？"
        alert.informativeText = "コマンド: \(request.command)\n実行ディレクトリ: \(request.cwd)"
        alert.alertStyle = .warning

        // Ollama 解説をスクロール可能な NSTextView で表示
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 130))
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder

        let contentSize = scrollView.contentSize
        let textView = NSTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.string = "📖 解説:\n\(explanation)"
        textView.isEditable = false
        textView.isSelectable = true
        textView.backgroundColor = NSColor.textBackgroundColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

        scrollView.documentView = textView
        alert.accessoryView = scrollView

        alert.addButton(withTitle: "許可")
        alert.addButton(withTitle: "拒否")

        let response = alert.runModal()
        return response == .alertFirstButtonReturn
    }

    // MARK: - History

    private func addHistory(_ entry: CommandHistoryEntry) {
        history.append(entry)
        if history.count > maxHistoryCount {
            history.removeFirst(history.count - maxHistoryCount)
        }
    }
}
