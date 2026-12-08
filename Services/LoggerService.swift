import AppKit
import Foundation

final class LoggerService {
    static let shared = LoggerService()
    private let folder: URL
    private let queue = DispatchQueue(label: "com.BackupVideo.logger")
    private var session = UUID()
    private let fm = FileManager.default
    private var logURL: URL { folder.appendingPathComponent("activité.log") }
    private var diagnosticURL: URL { folder.appendingPathComponent("diagnostic.jsonl") }

    init(folder: URL? = nil) {
        let name = Bundle.main.bundleIdentifier == "com.arnaudgct.BackupVideo.development" ? "BackupVideo-Dev" : "BackupVideo"
        self.folder = folder ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/" + name, isDirectory: true)
    }

    func log(_ message: String) {
        queue.async { self.append(Data(("[\(Date().ISO8601Format())] " + message + "\n").utf8), to: self.logURL) }
    }

    func startSession() {
        queue.async { self.session = UUID(); self.event("début", fields: [:]) }
    }

    func record(_ m: BackupTransferMetrics) {
        queue.async {
            self.event(m.final ? "bilan" : "mesure", fields: [
                "source_octets_lus": m.sourceReadBytes, "destination_octets_lus": m.destinationReadBytes,
                "octets_ecrits": m.writtenBytes, "fichiers_valides": m.copiedFiles + m.reusedFiles,
                "lots": m.verificationBatches, "duree_s": m.elapsedSeconds, "inventaire_s": m.inventorySeconds,
                "lecture_s": m.readSeconds, "ecriture_s": m.writeSeconds, "synchronisation_s": m.syncSeconds,
                "publication_terminee": m.published
            ])
        }
    }

    func recordFailure(_ error: Error) {
        let failure = error as NSError
        let kind = [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSURLErrorDomain].contains(failure.domain) ? failure.domain : "BackupVideo"
        queue.async { self.event("échec", fields: ["famille": kind, "code": failure.code]) }
    }

    private func event(_ name: String, fields: [String: Any]) {
        var entry = fields
        entry["phase"] = name
        entry["session"] = session.uuidString
        entry["date"] = Date().ISO8601Format()
        entry["version"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "développement"
        entry["révision"] = Bundle.main.object(forInfoDictionaryKey: "BackupVideoRevision") as? String ?? "locale"
        if var data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) {
            data.append(10)
            append(data, to: diagnosticURL)
        }
    }

    private func append(_ data: Data, to url: URL) {
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size >= 2 * 1_048_576 {
                let previous = url.appendingPathExtension("1")
                if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
                try fm.moveItem(at: url, to: previous)
            }
            let descriptor = open(url.path, O_APPEND | O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw POSIXError(.EACCES) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
        } catch { NSLog("BackupVideo : journal indisponible (%ld)", (error as NSError).code) }
    }

    func export(to url: URL) throws {
        try queue.sync {
            var data = Data()
            for log in [diagnosticURL.appendingPathExtension("1"), diagnosticURL] where fm.fileExists(atPath: log.path) {
                data.append(try Data(contentsOf: log))
            }
            guard !data.isEmpty else { throw BackupIssue("Aucune session enregistrée.") }
            try data.write(to: url, options: .atomic)
        }
    }

    @MainActor func exportDiagnostic() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "BackupVideo-diagnostic.jsonl"
        panel.message = "Horaires, version, compteurs et codes d’erreur. Les noms de projets et chemins restent dans le journal local."
        guard panel.runModal() == .OK, let target = panel.url else { return }
        do { try export(to: target) } catch { NSAlert(error: error).runModal() }
    }

    @MainActor func openLogFile() {
        if fm.fileExists(atPath: logURL.path) { NSWorkspace.shared.open(logURL) }
        else { let alert = NSAlert(); alert.messageText = "Aucune activité enregistrée."; alert.runModal() }
    }
}
