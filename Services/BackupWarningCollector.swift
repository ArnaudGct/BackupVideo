import Foundation

final class BackupWarningCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var messages: [String] = []
    func append(_ message: String) { lock.withLock { messages.append(message) } }
    var values: [String] { lock.withLock { messages } }
}
