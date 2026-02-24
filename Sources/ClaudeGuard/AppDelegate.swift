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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        startHTTPServer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        httpServer?.stop()
    }

    // MARK: - Status Item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(pending: false)
        buildMenu()
    }

    private func updateStatusIcon(pending: Bool) {
        statusItem?.button?.title = pending ? "🛡️⏳" : "🛡️"
    }

    private func buildMenu() {
        let menu = NSMenu()

        let titleItem = NSMenuItem(title: "Claude Guard", action: nil, keyEquivalent: "")
        titleItem.isEnabled = false
        menu.addItem(titleItem)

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
            return ApprovalResponse(approved: false, message: "ユーザーによって拒否されました: \(request.command)")
        }
    }

    private func showApprovalDialog(request: ApprovalRequest, explanation: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Bash コマンドの実行を許可しますか？"
        alert.informativeText = """
        コマンド:
        \(request.command)

        実行ディレクトリ: \(request.cwd)

        解説:
        \(explanation)
        """
        alert.alertStyle = .warning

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
