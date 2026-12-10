import Foundation
import Darwin

#if SWIFT_PACKAGE
@testable import BackupVideo
#endif
#if !SWIFT_PACKAGE
@main struct StandaloneReliabilityRunner {
    static func main() async throws { try await ReliabilityHarness.main() }
}
#endif
struct ReliabilityHarness {
    static func main() async throws {
        setbuf(stdout, nil)
        if CommandLine.arguments.contains("--prepare-restore") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("BackupVideo-Recette-" + UUID().uuidString)
            let source = root.appendingPathComponent("Client_Montage")
            let destination = root.appendingPathComponent("Archive")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            let file = source.appendingPathComponent("rush.bin")
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            let block = Data(repeating: 0x59, count: 1_048_576)
            for _ in 0..<384 { try handle.write(contentsOf: block) }
            try handle.close()
            for i in 0..<2048 { try Data("media-\(i)".utf8).write(to: source.appendingPathComponent("cache-\(i)")) }
            _ = try await FileManagerService().copyItemAndVerify(from: source, to: destination, metricsCallback: { m in
                if m.final { print("source=\(m.sourceReadBytes) destination=\(m.destinationReadBytes) écrits=\(m.writtenBytes) lots=\(m.verificationBatches)") }
            }, progressCallback: { _, _ in })
            try FileManager.default.moveItem(at: source, to: root.appendingPathComponent("hors-ligne"))
            print("RECETTE=" + root.path)
            return
        }
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--test-render-merge" {
            try await ArchiveRegressionTests.renderMerge(on: URL(fileURLWithPath: CommandLine.arguments[2]),
                sourceParent: URL(fileURLWithPath: CommandLine.arguments[3]))
            return
        }
        if CommandLine.arguments.contains("--engine-only") { try await EngineRegressionTests.run(); return }
        if CommandLine.arguments.contains("--portable-filesystem") {
            try await EngineRegressionTests.portableFilesystem()
            return
        }
        if CommandLine.arguments.contains("--prepare-ui") {
            try EngineRegressionTests.prepareUIFixture()
            return
        }
        try await mergeCompletesPartialBackupWithGranularMonotonicProgress()
        try await mergeReplacesSameSizeDifferentContentAndVerifiesIt()
        try await interruptedMergeKeepsExistingDestinationUntouched()
        try await replacementKeepsOldBackupUntilNewCopyIsVerified()
        try await sourceChangeDuringReplacementIsDetected()
        try await longFileNamesUseShortSafeTemporaryNames()
        try projectConfigurationSurvivesApplicationRestart()
        try unifiedFolderMigrationPreservesPreviousIntent()
        try await EngineRegressionTests.run()
        print("✅ 22 groupes de scénarios de fiabilité validés")
        try await UpdateRoutingTests.run()
        try await ArchiveRegressionTests.run()
    }

    private static func mergeCompletesPartialBackupWithGranularMonotonicProgress() async throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let source = temporaryDirectory.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let existingSource = source.appendingPathComponent("existing.mov")
        let existingDestination = destination.appendingPathComponent("existing.mov")
        let newSource = source.appendingPathComponent("new-rush.mov")
        try writePattern(to: existingSource, size: 4 * 1_024 * 1_024, byte: 0x2A)
        try FileManager.default.copyItem(at: existingSource, to: existingDestination)
        try writePattern(to: newSource, size: 24 * 1_024 * 1_024, byte: 0x5C)

        let recorder = TransferRecorder()
        let result = try await FileManagerService().mergeItemAndVerify(
            from: source,
            to: destination,
            statusCallback: { recorder.record(status: $0) },
            progressCallback: { recorder.record(copied: $0, total: $1) }
        )

        try require(result, "la complétion a signalé un échec")
        try require(
            FileManager.default.contentsEqual(atPath: newSource.path, andPath: destination.appendingPathComponent("new-rush.mov").path),
            "le nouveau rush diffère de la source"
        )

        let progress = recorder.progressValues
        try require(progress.first?.copied == 0, "la progression ne démarre pas à zéro")
        try require(progress.last?.copied == 28 * 1_024 * 1_024, "la progression finale est incorrecte")
        try require(zip(progress, progress.dropFirst()).allSatisfy { $0.copied <= $1.copied }, "la progression recule")
        try require(recorder.statuses.contains {
            $0.phase == .copying && $0.processedBytes > 0 && $0.processedBytes < $0.totalBytes
        }, "aucune progression intermédiaire n'a été publiée pour le gros fichier")
        try require(try !containsPartialFiles(in: destination), "un fichier temporaire subsiste")
        print("✅ Archive partielle complétée avec progression continue")
    }

    private static func mergeReplacesSameSizeDifferentContentAndVerifiesIt() async throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let source = temporaryDirectory.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let sourceFile = source.appendingPathComponent("version.mov")
        let destinationFile = destination.appendingPathComponent("version.mov")
        try writePattern(to: sourceFile, size: 12 * 1_024 * 1_024, byte: 0x11)
        try writePattern(to: destinationFile, size: 12 * 1_024 * 1_024, byte: 0xEE)

        let result = try await FileManagerService().mergeItemAndVerify(
            from: source,
            to: destination,
            progressCallback: { _, _ in }
        )

        try require(result, "le remplacement a signalé un échec")
        try require(FileManager.default.contentsEqual(atPath: sourceFile.path, andPath: destinationFile.path), "le fichier remplacé diffère de la source")
        try require(try !containsPartialFiles(in: destination), "un fichier temporaire subsiste")
        print("✅ Fichier différent de même taille remplacé et vérifié")
    }

    private static func interruptedMergeKeepsExistingDestinationUntouched() async throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let source = temporaryDirectory.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let sourceFile = source.appendingPathComponent("large.mov")
        let destinationFile = destination.appendingPathComponent("large.mov")
        try writePattern(to: sourceFile, size: 32 * 1_024 * 1_024, byte: 0x7F)
        try writePattern(to: destinationFile, size: 32 * 1_024 * 1_024, byte: 0x23)
        let originalDestinationData = try Data(contentsOf: destinationFile, options: .mappedIfSafe)
        let cancellationGate = CancellationGate(cancelAfterChecks: 4)
        var wasCancelled = false

        do {
            _ = try await FileManagerService().mergeItemAndVerify(
                from: source,
                to: destination,
                checkPause: { try cancellationGate.check() },
                progressCallback: { _, _ in }
            )
        } catch is CancellationError {
            wasCancelled = true
        }

        try require(wasCancelled, "la copie n'a pas été interrompue")
        try require(try Data(contentsOf: destinationFile, options: .mappedIfSafe) == originalDestinationData, "la destination existante a été altérée")
        try require(try !containsPartialFiles(in: destination), "un fichier temporaire subsiste après interruption")
        print("✅ Interruption sans altération de la sauvegarde existante")
    }

    private static func replacementKeepsOldBackupUntilNewCopyIsVerified() async throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let source = temporaryDirectory.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let sourceFile = source.appendingPathComponent("new-project.mov")
        let obsoleteFile = destination.appendingPathComponent("old-project.mov")
        try writePattern(to: sourceFile, size: 16 * 1_024 * 1_024, byte: 0xA4)
        try writePattern(to: obsoleteFile, size: 2 * 1_024 * 1_024, byte: 0x19)

        let result = try await FileManagerService().copyItemAndVerify(
            from: source,
            to: destination,
            progressCallback: { _, _ in }
        )

        try require(result, "le remplacement complet a signalé un échec")
        try require(!FileManager.default.fileExists(atPath: obsoleteFile.path), "l'ancien contenu n'a pas été remplacé")
        try require(
            FileManager.default.contentsEqual(atPath: sourceFile.path, andPath: destination.appendingPathComponent("new-project.mov").path),
            "la nouvelle sauvegarde diffère de la source"
        )
        try require(try !containsPartialFiles(in: temporaryDirectory), "un dossier temporaire subsiste après remplacement")
        print("✅ Remplacement complet vérifié avant basculement final")
    }

    private static func sourceChangeDuringReplacementIsDetected() async throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let source = temporaryDirectory.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        let sourceFile = source.appendingPathComponent("active-project.mov")
        let oldDestinationFile = destination.appendingPathComponent("safe-old-copy.mov")
        try writePattern(to: sourceFile, size: 24 * 1_024 * 1_024, byte: 0x61)
        try writePattern(to: oldDestinationFile, size: 2 * 1_024 * 1_024, byte: 0x37)
        let oldDestinationData = try Data(contentsOf: oldDestinationFile, options: .mappedIfSafe)
        let mutator = SourceMutator(sourceDirectory: source)
        var detectedChange = false

        do {
            _ = try await FileManagerService().copyItemAndVerify(
                from: source,
                to: destination,
                statusCallback: { status in mutator.mutateOnceWhenCopying(status) },
                progressCallback: { _, _ in }
            )
        } catch {
            detectedChange = error.localizedDescription.contains("modifiée pendant la sauvegarde")
        }

        try require(detectedChange, "la modification de la source n'a pas été détectée")
        try require(try Data(contentsOf: oldDestinationFile, options: .mappedIfSafe) == oldDestinationData, "l'ancienne sauvegarde a été remplacée malgré la modification de la source")
        try require(try !containsPartialFiles(in: temporaryDirectory), "un dossier temporaire subsiste après détection du changement")
        print("✅ Modification de la source détectée, ancienne sauvegarde conservée")
    }

    private static func longFileNamesUseShortSafeTemporaryNames() async throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let source = temporaryDirectory.appendingPathComponent("source", isDirectory: true)
        let destination = temporaryDirectory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)

        let longName = String(repeating: "a", count: 230) + ".pdf"
        let sourceFile = source.appendingPathComponent(longName)
        try writePattern(to: sourceFile, size: 1_024 * 1_024, byte: 0x4D)

        let result = try await FileManagerService().copyItemAndVerify(
            from: source,
            to: destination,
            progressCallback: { _, _ in }
        )

        let destinationFile = destination.appendingPathComponent(longName)
        try require(result, "la copie avec un nom long a signalé un échec")
        try require(
            FileManager.default.contentsEqual(atPath: sourceFile.path, andPath: destinationFile.path),
            "le fichier au nom long diffère de la source"
        )
        try require(try !containsPartialFiles(in: temporaryDirectory), "un fichier temporaire subsiste après la copie au nom long")
        print("✅ Noms de fichiers longs copiés avec des temporaires courts")
    }

    private static func projectConfigurationSurvivesApplicationRestart() throws {
        let suiteName = "BackupVideoPersistenceTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "BackupVideoReliabilityTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Impossible de créer les préférences de test"])
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let projectURL = URL(fileURLWithPath: "/Volumes/Travail/Client_Projet", isDirectory: true)
        let destinationURL = URL(fileURLWithPath: "/Volumes/Backup/Rushs", isDirectory: true)
        let category = CustomBackupCategory(
            name: "Musique",
            pathComponents: ["Son", "Musique"],
            destinationURLs: [destinationURL],
            isEnabled: true,
            isBackup: true,
            excludeFromArchive: true
        )
        let settings = ProjectSettings(
            rushDestinationURLs: [destinationURL],
            customBackupCategories: [category],
            enableRendersBackup: false,
            enableProjectsBackup: true,
            enableRushBackup: true,
            showRendersBackup: true,
            showRushBackup: true,
            deleteRushsInArchive: true,
            rushFolderName: "Médias/Rushs"
        )
        let project = VideoProject(
            url: projectURL,
            clientName: "Client",
            projectName: "Projet",
            isSelected: false,
            customSettings: settings
        )

        let initialStore = ProjectStateStore(userDefaults: defaults, storageKey: "test.states")
        initialStore.save(project)
        initialStore.save(project) // Crée aussi la copie de secours des préférences.
        let restored = ProjectStateStore(userDefaults: defaults, storageKey: "test.states").state(for: projectURL)

        try require(restored?.isSelected == false, "la case cochée n'a pas été restaurée")
        try require(restored?.customSettings == settings, "la configuration individuelle n'a pas été restaurée")
        defaults.set(Data([0x00, 0x01]), forKey: "test.states")
        let recovered = ProjectStateStore(userDefaults: defaults, storageKey: "test.states").state(for: projectURL)
        try require(recovered?.customSettings == settings, "la copie de secours des préférences n'a pas restauré la configuration")
        print("✅ Cases et configurations individuelles conservées après redémarrage")
    }

    private static func unifiedFolderMigrationPreservesPreviousIntent() throws {
        let legacyNormalFolder = CustomBackupCategory(
            name: "Rushs",
            pathComponents: ["Rushs"],
            isEnabled: true,
            isBackup: false,
            excludeFromArchive: true
        )
        let migratedFolder = try JSONDecoder().decode(
            CustomBackupCategory.self,
            from: JSONEncoder().encode(legacyNormalFolder)
        )
        try require(!migratedFolder.isEnabled, "un ancien dossier normal a été activé comme sauvegarde")
        try require(migratedFolder.excludeFromArchive, "l'exclusion indépendante du dossier a été perdue")

        let legacySettings = ProjectSettings(
            enableRendersBackup: true,
            enableRushBackup: true,
            rendersFolderIsBackup: true,
            rushFolderIsBackup: false
        )
        let migratedSettings = try JSONDecoder().decode(
            ProjectSettings.self,
            from: JSONEncoder().encode(legacySettings)
        )
        try require(!migratedSettings.enableRushBackup, "un ancien dossier Rushs normal a été activé comme sauvegarde")
        try require(migratedSettings.enableRendersBackup, "une ancienne sauvegarde Rendus active a été désactivée")
        print("✅ Migration vers les dossiers unifiés sans changement de comportement")
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BackupVideoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func writePattern(to url: URL, size: Int, byte: UInt8) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let chunk = Data(repeating: byte, count: 1_024 * 1_024)
        var remaining = size
        while remaining > 0 {
            let count = min(remaining, chunk.count)
            try handle.write(contentsOf: chunk.prefix(count))
            remaining -= count
        }
    }

    private static func containsPartialFiles(in root: URL) throws -> Bool {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent.hasPrefix(".backupvideo-") { return true }
        }
        return false
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() {
            throw NSError(domain: "BackupVideoReliabilityTests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}

private final class TransferRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedProgress: [(copied: Int64, total: Int64)] = []
    private var storedStatuses: [BackupTransferStatus] = []

    var progressValues: [(copied: Int64, total: Int64)] { lock.withLock { storedProgress } }
    var statuses: [BackupTransferStatus] { lock.withLock { storedStatuses } }

    func record(copied: Int64, total: Int64) {
        lock.withLock { storedProgress.append((copied, total)) }
    }

    func record(status: BackupTransferStatus) {
        lock.withLock { storedStatuses.append(status) }
    }
}

private final class CancellationGate: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelAfterChecks: Int
    private var checks = 0

    init(cancelAfterChecks: Int) { self.cancelAfterChecks = cancelAfterChecks }

    func check() throws {
        try lock.withLock {
            checks += 1
            if checks >= cancelAfterChecks { throw CancellationError() }
        }
    }
}

private final class SourceMutator: @unchecked Sendable {
    private let lock = NSLock()
    private let sourceDirectory: URL
    private var hasMutated = false

    init(sourceDirectory: URL) { self.sourceDirectory = sourceDirectory }

    func mutateOnceWhenCopying(_ status: BackupTransferStatus) {
        guard status.phase == .copying else { return }
        lock.withLock {
            guard !hasMutated else { return }
            hasMutated = true
            try? Data("ajout pendant la copie".utf8).write(to: sourceDirectory.appendingPathComponent("late-file.txt"))
        }
    }
}
