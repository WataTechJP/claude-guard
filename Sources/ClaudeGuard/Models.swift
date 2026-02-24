import Foundation

struct ApprovalRequest: Codable, Sendable {
    let tool_name: String
    let command: String
    let cwd: String
}

struct ApprovalResponse: Codable, Sendable {
    let approved: Bool
    let message: String?

    init(approved: Bool, message: String? = nil) {
        self.approved = approved
        self.message = message
    }
}

enum CommandOutcome: Sendable {
    case approved
    case denied
}

struct CommandHistoryEntry: Sendable {
    let command: String
    let outcome: CommandOutcome
    let timestamp: Date
}
