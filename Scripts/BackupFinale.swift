import Foundation
import Darwin

struct FinalBackupRequest: Codable {
    let project: URL
    let client, title, version, rendersFolder, definitiveFolder, rushFolder: String
    let finalDestinations, archiveDestinations: [URL]
    let volumes: [String: String]
}

private struct NotionBackupJob: Decodable {
    let project: URL
    let client, title, version: String
}

private struct InstalledBackupSettings {
    let settings: ProjectSettings
    let sources: [URL]
    let pins: [String: String]
    let gentle: Bool

    init() throws {
        guard let defaults = UserDefaults(suiteName: "com.arnaudgct.BackupVideo") else {
            throw BackupIssue("Réglages BackupVideo indisponibles.")
        }
        func folders(_ key: String) throws -> [URL] {
            guard let paths = defaults.stringArray(forKey: key + "URLPaths.v1"), !paths.isEmpty,
                  paths.allSatisfy({ $0.hasPrefix("/") }) else {
                throw BackupIssue("Dossiers à configurer dans BackupVideo : " + key)
            }
            return paths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        }
        func enabled(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        guard defaults.bool(forKey: "useRenderSubfolder"),
              let render = defaults.string(forKey: "renderFolderName"),
              let definitive = defaults.string(forKey: "renderSubfolderName"),
              let rush = defaults.string(forKey: "rushFolderName"),
              enabled("showRendersBackup"), enabled("enableRendersBackup"), enabled("enableProjectsBackup") else {
            throw BackupIssue("Activez les copies du projet et des rendus, avec le dossier Def.")
        }
        try [render, definitive, rush].forEach(BackupInventory.validateRelativePath)
        let renderDestinations = try folders("rendersDestination")
        let archiveDestinations = try folders("projectsDestination")
        sources = try folders("source")
        pins = defaults.dictionary(forKey: "selectedVolumeIdentities.v1") as? [String: String] ?? [:]
        gentle = defaults.object(forKey: "gentleDiskMode") as? Bool ?? true
        let rules: [CustomBackupCategory]
        if let data = defaults.data(forKey: "customBackupCategories") {
            rules = try JSONDecoder().decode([CustomBackupCategory].self, from: data)
        } else { rules = [] }
        for folder in sources + renderDestinations + archiveDestinations {
            guard let identity = pins[folder.path],
                  (try? BackupFileIdentity.read(folder).isDirectory) == true,
                  (try? BackupVolume.identity(at: folder)) == identity else {
                throw BackupIssue("Volume manquant ou à confirmer dans BackupVideo : " + folder.path)
            }
        }
        settings = ProjectSettings(rendersDestinationURLs: renderDestinations, projectsDestinationURLs: archiveDestinations,
                                   customBackupCategories: rules, rushFolderName: rush, renderFolderName: render,
                                   renderSubfolderName: definitive, useRenderSubfolder: true)
    }

    func volumes(for project: URL) throws -> [String: String] {
        let exact = BackupPaths.canonicalURL(project)
        let roots = sources.filter { root in
            let parts = BackupPaths.canonicalURL(root).pathComponents
            return exact.pathComponents.count > parts.count && exact.pathComponents.starts(with: parts)
        }
        guard project.isFileURL, let root = roots.max(by: { $0.pathComponents.count < $1.pathComponents.count }),
              let pinnedVolume = pins[root.path], try BackupVolume.identity(at: exact) == pinnedVolume else {
            throw BackupIssue("Le dossier relié est hors d’une source configurée dans BackupVideo.")
        }
        var result = pins
        result[project.path] = pinnedVolume
        return result
    }
}

final class FinalBackupProgress: @unchecked Sendable {
    let file: URL
    private let lock = NSLock()
    private var last = Date.distantPast
    private let run = UUID()
    private var lastCommandCheck: Double = 0
    private var rateSample: (bytes: Int64, uptime: Double)?
    private var snapshot = FinalBackupSnapshot(date: .distantPast, state: "active", step: "",
                                                completedBytes: 0, totalBytes: 0)

    init(_ file: URL) {
        self.file = file
        snapshot.runID = run
    }

    func checkPause() async throws {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldPoll = lock.withLock {
            guard now - lastCommandCheck >= 0.25 else { return false }
            lastCommandCheck = now
            return true
        }
        guard shouldPoll else { return }
        while true {
            switch FinalBackupCommand.read(for: run, at: file) {
            case .stop:
                throw FinalBackupStopped()
            case .pause:
                setPaused(true)
                try await Task.sleep(nanoseconds: 250_000_000)
            case .resume, nil:
                setPaused(false)
                return
            }
        }
    }

    private func setPaused(_ paused: Bool) {
        lock.withLock {
            let state = paused ? "pause" : "active"
            guard snapshot.state != state else { return }
            snapshot.state = state
            snapshot.bytesPerSecond = nil
            rateSample = nil
            persist(force: true)
        }
    }

    func finish(_ state: String, _ message: String) {
        write(state, message, snapshot.completedBytes, snapshot.totalBytes)
        try? FileManager.default.removeItem(at: FinalBackupCommand.url(for: run, at: file))
    }

    func identify(project: String, version: String) {
        lock.withLock {
            snapshot.project = project
            snapshot.version = version
            persist(force: true)
        }
    }

    func write(_ state: String, _ stage: String, _ done: Int64 = 0, _ total: Int64 = 0) {
        lock.withLock {
            let changed = snapshot.step != stage || snapshot.state != state
            let newStage = state == "active" && snapshot.step != stage
            if newStage { rateSample = nil }
            let now = ProcessInfo.processInfo.systemUptime
            var rate = newStage ? nil : snapshot.bytesPerSecond
            if state == "active", total > 0 {
                if let sample = rateSample, now - sample.uptime >= 1 {
                    let measured = Double(max(0, done - sample.bytes)) / (now - sample.uptime)
                    rate = rate.map { ($0 + measured) / 2 } ?? measured
                    rateSample = (done, now)
                } else if rateSample == nil {
                    rateSample = (done, now)
                }
            }
            snapshot = FinalBackupSnapshot(date: Date(), state: state, step: stage, completedBytes: done,
                totalBytes: total, project: snapshot.project, version: snapshot.version,
                destination: newStage ? nil : snapshot.destination, position: newStage ? nil : snapshot.position,
                phase: newStage ? nil : snapshot.phase, fileName: newStage ? nil : snapshot.fileName,
                writtenFiles: newStage ? nil : snapshot.writtenFiles, runID: run, bytesPerSecond: rate)
            persist(force: changed)
        }
    }

    func update(_ stage: String, _ destination: URL, _ status: BackupTransferStatus) {
        lock.withLock {
            guard snapshot.state == "active", snapshot.step == stage else { return }
            let phase: String = switch status.phase {
            case .preparing: "Préparation"
            case .comparing: "Comparaison"
            case .copying: "Copie"
            case .verifying: "Vérification"
            case .finalizing: "Contrôle final"
            case .published: "Copie publiée"
            }
            let changed = snapshot.phase != phase || snapshot.destination != destination
            snapshot.destination = destination
            snapshot.position = stage
            snapshot.phase = phase
            snapshot.fileName = status.phase == .copying || status.phase == .verifying ? status.fileName : nil
            if let count = status.writtenFiles { snapshot.writtenFiles = count }
            persist(force: changed)
        }
    }

    private func persist(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(last) >= 0.5 else { return }
        last = now
        do {
            try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        } catch {
            fputs("État de progression indisponible.\n", stderr)
        }
    }
}

#if !VOLUME_PROBE
@main struct BackupFinale {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--bookmarks" {
            inspectBookmarks()
            return
        }
        if args.first == "--pin" {
            do { try pin(Array(args.dropFirst())) }
            catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            return
        }
        if args == ["--check-config"] {
            do {
                let config = try InstalledBackupSettings()
                for path in config.sources { print("Source : " + path.path) }
                for path in config.settings.rendersDestinationURLs { print("Rendus : " + path.path) }
                for path in config.settings.projectsDestinationURLs { print("Archive : " + path.path) }
            } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            return
        }
        let archiveOnly = args.first == "--reprendre-archive-notion"
        let notion = args.first == "--notion" || archiveOnly
        let files = notion ? Array(args.dropFirst()) : args
        guard (1...2).contains(files.count) else {
            fputs("Usage : backup-finale DEMANDE.json [SUIVI.json]\n", stderr)
            exit(64)
        }
        let stateURL = files.count == 2 ? URL(fileURLWithPath: files[1]) : FinalBackupSnapshot.pilotURL
        do {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
        let output = FinalBackupProgress(stateURL)
        let lock = open(stateURL.path + ".lock", O_CREAT | O_WRONLY, 0o600)
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { exit(75) }
        defer { close(lock) }
        output.write("active", "Vérification du projet et des destinations")
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: files[0]))
            if notion {
                let request = try JSONDecoder().decode(NotionBackupJob.self, from: data)
                output.identify(project: request.title, version: request.version)
                let config = try InstalledBackupSettings()
                let project = VideoProject(url: request.project, clientName: request.client, projectName: request.title)
                try await FinalVideoBackup().run(project: project, version: request.version, settings: config.settings,
                                                 expectedVolumes: config.volumes(for: request.project), gentle: config.gentle,
                                                 rereadContent: false, archiveOnly: archiveOnly,
                                                 checkPause: { try await output.checkPause() },
                                                 reportStatus: { output.update($0, $1, $2) }) {
                    output.write("active", $0, $1, $2)
                }
                output.finish("terminé", archiveOnly ? "Archive projet terminée, tailles contrôlées" : "Copies des rendus et du projet terminées, tailles contrôlées")
                return
            }
            let request = try JSONDecoder().decode(FinalBackupRequest.self, from: data)
            guard ([request.project] + request.finalDestinations + request.archiveDestinations).allSatisfy({ url in
                BackupPaths.canonicalURL(url).pathComponents.contains {
                    $0.hasPrefix(".BackupVideo-Recette-") || $0.hasPrefix("backupvideo-final.")
                }
            }) else { throw BackupIssue("Le pilote accepte uniquement des dossiers de recette identifiés.") }
            output.identify(project: request.title, version: request.version)
            let project = VideoProject(url: request.project, clientName: request.client, projectName: request.title)
            let settings = ProjectSettings(
                rendersDestinationURLs: request.finalDestinations,
                projectsDestinationURLs: request.archiveDestinations,
                rushFolderName: request.rushFolder, renderFolderName: request.rendersFolder,
                renderSubfolderName: request.definitiveFolder, useRenderSubfolder: true)
            try await FinalVideoBackup().run(
                project: project, version: request.version, settings: settings,
                expectedVolumes: request.volumes, gentle: true,
                checkPause: { try await output.checkPause() },
                reportStatus: { output.update($0, $1, $2) }
            ) { output.write("active", $0, $1, $2) }
            output.finish("terminé", "Copies des rendus et du projet vérifiées")
        } catch is FinalBackupStopped {
            output.finish("arrêté", "Sauvegarde arrêtée à votre demande")
            exit(80)
        } catch {
            output.finish("à vérifier", error.localizedDescription)
            fputs(error.localizedDescription + "\n", stderr)
            exit(1)
        }
    }

    private static func pin(_ args: [String]) throws {
        guard args.count >= 2 else { throw BackupIssue("Précisez le fichier de sortie et les dossiers à identifier.") }
        var volumes: [String: String] = [:]
        for path in args.dropFirst() {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            volumes[url.path] = try BackupVolume.identity(at: url)
        }
        try JSONEncoder().encode(volumes).write(to: URL(fileURLWithPath: args[0]), options: .atomic)
    }

    private static func inspectBookmarks() {
        let values = UserDefaults(suiteName: "com.arnaudgct.BackupVideo")?.dictionary(forKey: "BackupVideo_Bookmarks") ?? [:]
        let keys = ["rendersDestinationURLs", "projectsDestinationURLs",
                    "backupRule.4CBBEA12-42E9-4814-A356-78A5D5AB0001.destinations",
                    "backupRule.4CBBEA12-42E9-4814-A356-78A5D5AB0002.destinations"]
        for key in keys {
            for data in values[key] as? [Data] ?? [] {
                var stale = false
                let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                                   relativeTo: nil, bookmarkDataIsStale: &stale)
                print(key, url?.path ?? "[indisponible]", stale ? "(ancien)" : "")
            }
        }
    }
}
#endif
