import Foundation
import Darwin

struct FinalBackupSnapshot: Codable {
    let date: Date
    var state: String
    let step: String
    let completedBytes, totalBytes: Int64
    var project: String? = nil
    var version: String? = nil
    var destination: URL? = nil
    var position: String? = nil
    var phase: String? = nil
    var fileName: String? = nil
    var writtenFiles: Int? = nil
    var runID: UUID? = nil
    var bytesPerSecond: Double? = nil

    var isInProgress: Bool { state == "active" || state == "pause" }

    static var pilotURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BackupVideo/Pilote sauvegarde finale.json")
    }

    static func latest(at url: URL = pilotURL) -> Self? {
        guard let data = try? Data(contentsOf: url),
              var snapshot = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        if snapshot.isInProgress && !isRunning(at: url) { snapshot.state = "interrompu" }
        return snapshot
    }

    static func isRunning(at url: URL = pilotURL) -> Bool {
        let descriptor = open(url.path + ".lock", O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        if flock(descriptor, LOCK_SH | LOCK_NB) == 0 { return false }
        return errno == EWOULDBLOCK
    }
}

enum FinalBackupCommand: String {
    case pause, resume, stop

    static func url(for run: UUID, at state: URL) -> URL {
        URL(fileURLWithPath: state.path + "." + run.uuidString + ".commande")
    }

    static func read(for run: UUID, at state: URL = FinalBackupSnapshot.pilotURL) -> Self? {
        guard let value = try? String(contentsOf: url(for: run, at: state), encoding: .utf8) else { return nil }
        return Self(rawValue: value)
    }

    func request(for run: UUID, at state: URL = FinalBackupSnapshot.pilotURL) throws {
        guard let snapshot = FinalBackupSnapshot.latest(at: state), snapshot.isInProgress, snapshot.runID == run else {
            throw BackupIssue("Cette sauvegarde est déjà terminée ou le transfert affiché a changé.")
        }
        try Data(rawValue.utf8).write(to: Self.url(for: run, at: state), options: .atomic)
    }
}

struct FinalBackupStopped: Error {}

/// Uses the manual transfer engine with reservations for exFAT and SMB.
struct FinalVideoBackup {
    let service = FileManagerService()
    let fm = FileManager.default

    func run(
        project: VideoProject, version: String, settings: ProjectSettings,
        expectedVolumes: [String: String], gentle: Bool, rereadContent: Bool = true, archiveOnly: Bool = false,
        checkPause: @escaping @Sendable () async throws -> Void = {},
        reportStatus: @escaping @Sendable (String, URL, BackupTransferStatus) -> Void = { _, _, _ in },
        record: @escaping @Sendable (String, Int64, Int64) -> Void
    ) async throws {
        guard ["V1", "V2", "V3", "V4", "V5"].contains(version) else {
            throw BackupIssue("Choisissez la version finale V1 à V5.")
        }
        guard settings.showRendersBackup, settings.enableRendersBackup, settings.enableProjectsBackup,
              settings.useRenderSubfolder, !settings.renderSubfolderName.isEmpty,
              !settings.rendersDestinationURLs.isEmpty, !settings.projectsDestinationURLs.isEmpty else {
            throw BackupIssue("Confirmez le dossier Def et toutes les destinations dans BackupVideo.")
        }
        try BackupInventory.validateRelativePath(settings.renderFolderName)
        try BackupInventory.validateRelativePath(settings.renderSubfolderName)
        try BackupInventory.validateRelativePath(settings.rushFolderName)
        try await checkPause()
        try validateVolumes(expectedVolumes, project: project, settings: settings)

        let render = project.url.appendingPathComponent(settings.renderFolderName)
        let definitive = render.appendingPathComponent(settings.renderSubfolderName)
        try validateDirectory(render, in: project.url)
        try validateDirectory(definitive, in: render)
        let candidates = try renders(in: render, version: version) + renders(in: definitive, version: version)
        guard let final = candidates.first, candidates.count == 1 else {
            throw BackupIssue(candidates.isEmpty ? "Aucun rendu ne se termine par \(version)." : "Plusieurs rendus se terminent par \(version).")
        }
        let finalIdentity = try BackupFileIdentity.read(final)

        var archiveSettings = settings
        // The separate render copy uses Def. The project copy excludes its entire parent.
        archiveSettings.useRenderSubfolder = false
        archiveSettings.enableRendersBackup = false
        archiveSettings.deleteRendersInArchive = true
        archiveSettings.deleteRushsInArchive = true
        archiveSettings.showRushBackup = true
        archiveSettings.enableRushBackup = false
        archiveSettings.customBackupCategories = settings.customBackupCategories.filter(\.excludeFromArchive).map {
            var category = $0
            category.isEnabled = false
            return category
        }
        for folder in [settings.renderFolderName, settings.rushFolderName] where !folder.contains("/") {
            let companion = "._" + folder
            if fm.fileExists(atPath: project.url.appendingPathComponent(companion).path) {
                archiveSettings.customBackupCategories.append(
                    CustomBackupCategory(name: companion, pathComponents: [companion], excludeFromArchive: true))
            }
        }
        let archive = try BackupProjectPlan(project: project, settings: archiveSettings)
        var renderSettings = settings
        renderSettings.enableProjectsBackup = false
        renderSettings.enableRushBackup = false
        renderSettings.customBackupCategories = []
        let renders = try BackupProjectPlan(project: project, settings: renderSettings)
        try await service.validatePlans([renders, archive], protectedRoots: [project.url.deletingLastPathComponent()])
        let archiveJobs = archive.jobs.filter { $0.section == .archive }
        let jobs = archiveOnly ? archiveJobs : renders.jobs + archiveJobs
        if archiveOnly {
            guard final.deletingLastPathComponent().path == definitive.path else {
                throw BackupIssue("Le rendu doit déjà être classé dans Def pour reprendre l’archive seule.")
            }
            for job in renders.jobs {
                let receipt = try ArchiveTransaction(job.destination, readOnly: true).loadReceipt()
                let item = receipt.items.first { $0.path == final.lastPathComponent && $0.kind == "file" }
                let copy = try BackupFileIdentity.read(job.destination.appendingPathComponent(final.lastPathComponent))
                guard receipt.contentReread != false, item?.bytes == finalIdentity.size,
                      copy.isRegular, copy.size == finalIdentity.size else {
                    throw BackupIssue("Vérifiez les deux copies du rendu avant de reprendre l’archive seule.")
                }
            }
        }

        for job in jobs {
            try await checkPause()
            let portable = try usesPortablePublication(job)
            if portable { try ArchiveTransaction.recoverInterruptedPortableCopy(at: job.destination) }
            if try await service.destinationExists(job.destination) { try await verifyPreviousCopy(job, portable: portable, checkPause: checkPause) }
        }
        try validateVolumes(expectedVolumes, project: project, settings: settings)
        if final.deletingLastPathComponent().path != definitive.path {
            try await checkPause()
            try Task.checkCancellation()
            guard try BackupFileIdentity.read(final) == finalIdentity else { throw BackupEngineError.sourceChanged(final) }
            let target = definitive.appendingPathComponent(final.lastPathComponent)
            try placeFinal(final, at: target, identity: finalIdentity)
        }

        for (index, job) in jobs.enumerated() {
            try await checkPause()
            try Task.checkCancellation()
            try validateVolumes(expectedVolumes, project: project, settings: settings)
            let section = job.section == .archive ? "Archive du projet" : "Rendus définitifs"
            let title = "\(section) · Copie \(index + 1) sur \(jobs.count)"
            record(title, 0, 0)
            let portable = try usesPortablePublication(job)
            if try await service.destinationExists(job.destination) {
                try await verifyPreviousCopy(job, portable: portable, checkPause: checkPause)
            } else {
                guard try await service.copyItemAndVerify(
                    from: job.source, to: job.destination, excludedRootFolders: job.exclusions,
                    checkPause: checkPause,
                    statusCallback: { reportStatus(title, job.destination, $0) },
                    ioBytesPerSecond: gentle ? 80 * 1_048_576 : nil, expected: .absent, reserveInPlace: portable,
                    rereadContent: rereadContent,
                    progressCallback: { record(title, $0, $1) }
                ) else { throw BackupEngineError.verificationFailed(job.destination) }
            }
        }
        record(rereadContent ? "Sauvegardes vérifiées" : "Copies terminées, tailles contrôlées", 0, 0)
    }

    private func placeFinal(_ final: URL, at target: URL, identity: BackupFileIdentity) throws {
        if renameatx_np(AT_FDCWD, final.path, AT_FDCWD, target.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard [ENOTSUP, EOPNOTSUPP, ENOSYS].contains(errno) else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        let parent = target.deletingLastPathComponent()
        guard try BackupFileIdentity.read(parent).device == identity.device,
              try BackupFileIdentity.read(final) == identity else { throw BackupEngineError.sourceChanged(final) }
        let move = Process()
        move.executableURL = URL(fileURLWithPath: "/bin/mv")
        move.arguments = ["-n", "-h", final.path, target.path]
        try move.run()
        move.waitUntilExit()
        guard move.terminationStatus == 0, !fm.fileExists(atPath: final.path),
              let moved = try? BackupFileIdentity.read(target), moved.isRegular,
              moved.size == identity.size, moved.device == identity.device,
              moved.modifiedSeconds == identity.modifiedSeconds, moved.modifiedNanos == identity.modifiedNanos else {
            throw BackupEngineError.verificationFailed(target)
        }
        try ArchiveTransaction.syncDirectory(parent)
        try ArchiveTransaction.syncDirectory(final.deletingLastPathComponent())
    }

    private func usesPortablePublication(_ job: BackupJob) throws -> Bool {
        let root = job.destination.deletingLastPathComponent().deletingLastPathComponent()
        return try BackupVolume.usesPortablePublication(at: root)
    }

    private func verifyPreviousCopy(_ job: BackupJob, portable: Bool,
                                    checkPause: @escaping @Sendable () async throws -> Void) async throws {
        if !portable {
            guard service.itemsAreEquivalent(from: job.source, to: job.destination, excludedRootFolders: job.exclusions)
            else { throw BackupIssue("Une sauvegarde différente existe déjà : " + job.destination.path) }
            return
        }
        let receipt = try await service.verifyArchive(at: job.destination, receiptURL: nil, rate: nil,
                                                     checkPause: checkPause, status: { _ in })
        let inventory = try BackupInventory.read(at: job.source, excluding: job.exclusions)
        let entries = Dictionary(uniqueKeysWithValues: inventory.entries.map { ($0.path, $0) })
        let names = Set(receipt.items.filter { !$0.path.isEmpty }.map(\.path))
        guard Set(entries.keys) == names, Set(receipt.exclusions) == Set(job.exclusions) else {
            throw BackupEngineError.sourceChanged(job.source)
        }
        for item in receipt.items where !item.path.isEmpty {
            try await checkPause()
            try Task.checkCancellation()
            guard let source = entries[item.path] else { throw BackupEngineError.sourceChanged(job.source) }
            let target = job.destination.appendingPathComponent(item.path)
            let verified: Bool
            switch item.kind {
            case "directory": verified = source.identity.isDirectory
            case "file": verified = source.identity.isRegular && source.bytes == item.bytes &&
                fm.contentsEqual(atPath: source.url.path, andPath: target.path)
            case "link": verified = source.identity.isLink &&
                (try? ArchivedLink(entry: source, root: inventory.root, included: names).target) == item.link
            default: verified = false
            }
            guard verified else { throw BackupEngineError.verificationFailed(target) }
        }
        try inventory.validateUnchanged(excluding: job.exclusions)
    }

    private func validateDirectory(_ directory: URL, in parent: URL) throws {
        guard try BackupFileIdentity.read(directory).isDirectory,
              BackupPaths.canonicalURL(directory).pathComponents.starts(with: BackupPaths.canonicalURL(parent).pathComponents)
        else { throw BackupEngineError.invalidPath(directory.path) }
    }

    private func renders(in directory: URL, version: String) throws -> [URL] {
        let extensions: Set<String> = ["mov", "mp4", "mxf", "m4v", "mkv", "avi", "webm", "mpg", "mpeg"]
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { url in
                let stem = url.deletingPathExtension().lastPathComponent
                guard extensions.contains(url.pathExtension.lowercased()),
                      stem.range(of: "(?i)(?:^|[^\\p{L}\\p{N}])" + version + "$", options: .regularExpression) != nil
                else { return false }
                return try BackupFileIdentity.read(url).isRegular
            }
    }

    private func validateVolumes(_ expected: [String: String], project: VideoProject, settings: ProjectSettings) throws {
        for url in [project.url] + settings.rendersDestinationURLs + settings.projectsDestinationURLs {
            guard let identity = expected[url.path], try BackupFileIdentity.read(url).isDirectory,
                  try BackupVolume.identity(at: url) == identity else {
                throw BackupIssue("Attente du volume configuré : " + url.path)
            }
        }
    }
}
