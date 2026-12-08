import Foundation

/// App-wide exclusion, including when macOS opens a second app window.
actor BackupTransferGate {
    static let shared = BackupTransferGate()
    private var active = false
    func acquire() throws {
        guard !active else {
            throw NSError(domain: "BackupVideo", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Une autre sauvegarde ou vérification est déjà en cours dans BackupVideo. Attendez sa fin."])
        }
        active = true
    }
    func release() { active = false }
}
