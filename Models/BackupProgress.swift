import Foundation

struct BackupProgress {
    var isRunning: Bool = false
    var isPaused: Bool = false
    var pauseAcknowledged = false
    var writtenFiles: Int? = nil
    var verifiedFiles: Int? = nil
    var publishedFiles: Int? = nil
    var isStopped: Bool = false
    var totalProjects: Int = 0
    var completedProjects: Int = 0
    var currentDestination: URL?
    var currentItemName: String = ""
    var currentFileProgress: Double = 0.0 // from 0.0 to 1.0
    var copiedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var speedMBps: Double = 0.0
    var work = BackupWork()
    var lastActivity = Date()
    var measuringPlan = false
    var planDetail = ""
    var itemNumber: Int?
    var itemCount: Int?
    var operationStatus: String = ""
    var currentFileName: String = ""
    var currentFileProcessedBytes: Int64 = 0
    var currentFileTotalBytes: Int64 = 0
    var logs: [LogEntry] = []
}

struct LogEntry: Identifiable, Hashable {
    let id = UUID()
    let timestamp = Date()
    let message: String
    let type: LogType
    
    enum LogType {
        case info
        case success
        case warning
        case error
    }
    
    var formattedTime: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: timestamp)
    }
}

enum CollisionPolicy: String, CaseIterable {
    case merge, ask, replace, skip
    var title: String {
        switch self {
        case .merge: "Compléter"
        case .ask: "Toujours demander"
        case .replace: "Remplacer"
        case .skip: "Ignorer"
        }
    }
    var explanation: String {
        switch self {
        case .merge: "Ajoute les fichiers manquants, actualise ceux qui ont changé et conserve les autres."
        case .ask: "Choisir une action pour chaque dossier déjà présent."
        case .replace: "Remplace la copie existante. Les fichiers présents uniquement dans cette copie seront retirés."
        case .skip: "Passe au transfert suivant et indique le dossier ignoré dans le bilan."
        }
    }
}

enum DockScope: String, CaseIterable {
    case session, project, hidden
    var title: String {
        switch self {
        case .session: "Toute la sauvegarde"
        case .project: "Montage en cours"
        case .hidden: "Masquer les indicateurs"
        }
    }
}

enum BackupTime {
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let total = Int(seconds.rounded(.up))
        if total == 0 { return "0 s" }
        return [(total / 3600, "h"), (total / 60 % 60, "min"), (total % 60, "s")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
    }
}
struct BackupWork {
    var sessionBytes: Double = 0
    var projectBytes: Double = 0
    var jobBytes: Double = 0
    var sessionSettled: Double = 0
    var projectSettled: Double = 0
    var measuredBytes: Double = 0
    var jobFraction: Double = 0
    var started: Date?
    var suspended: Date?
    var waiting: TimeInterval = 0

    var current: Double { jobBytes * jobFraction }
    var projectFraction: Double { fraction(projectSettled + current, of: projectBytes) }
    var sessionFraction: Double { fraction(sessionSettled + current, of: sessionBytes) }

    private func fraction(_ done: Double, of total: Double) -> Double {
        total > 0 ? min(1, max(0, done / total)) : 0
    }

    mutating func finishJob() {
        sessionSettled += jobBytes
        projectSettled += jobBytes
        measuredBytes += current
        jobBytes = 0
        jobFraction = 0
    }

    mutating func setWaiting(_ value: Bool, now: Date = Date()) {
        if value, suspended == nil { suspended = now }
        if !value, let suspended { waiting += now.timeIntervalSince(suspended); self.suspended = nil }
    }

    func remaining(project: Bool, now: Date) -> Double? {
        guard let started, suspended == nil else { return nil }
        let elapsed = now.timeIntervalSince(started) - waiting
        let measured = measuredBytes + current
        let left = project ? projectBytes - projectSettled - current : sessionBytes - sessionSettled - current
        guard elapsed >= 2, measured > 0, left > 0 else { return nil }
        return elapsed * left / measured
    }
}
