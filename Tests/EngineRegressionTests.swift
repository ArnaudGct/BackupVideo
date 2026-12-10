import Foundation
#if SWIFT_PACKAGE
@testable import BackupVideo
#endif
import Darwin

enum EngineRegressionTests {
    static func prepareUIFixture() throws {
        let fixture = try Fixture()
        try fixture.directory("Source/Client_Fixture/Rushs")
        try fixture.directory("Source/Client_Fixture/Rendus/Def")
        try fixture.directory("Source/Client_Fixture/Son/Musique")
        try fixture.directory("Source/Client_Fixture/Media Cache")
        try fixture.directory("Archives"); try fixture.directory("Rendus")
        try fixture.file("Source/Client_Fixture/Rushs/camera.mov", count: 32 * 1_048_576, byte: 3)
        try fixture.file("Source/Client_Fixture/Rendus/Def/final.mp4", count: 4 * 1_048_576, byte: 4)
        try fixture.file("Source/Client_Fixture/Son/Musique/cue.wav", count: 4096, byte: 5)
        try fixture.file("Source/Client_Fixture/montage.prproj", count: 4096, byte: 6)
        for i in 0..<256 { try fixture.file("Source/Client_Fixture/Media Cache/\(i).pek", count: 4096, byte: 7) }
        print("UI_FIXTURE=\(fixture.root.path)")
    }

    static func portableFilesystem() async throws {
        guard let supplied = ProcessInfo.processInfo.environment["BACKUPVIDEO_DESTINATION_VOLUME"], supplied.hasPrefix("/Volumes/BackupVideoQA-") else {
            throw Failure("volume virtuel de test requis")
        }
        let volume = URL(fileURLWithPath: supplied)
        guard try volume.resourceValues(forKeys: [.isVolumeKey]).isVolume == true else { throw Failure("volume non monté") }
        let source = try Fixture(); defer { source.cleanup() }
        let destination = volume.appendingPathComponent("BackupVideoPortable-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }
        try source.directory("project/Son/Musique")
        try source.directory("project/Rendus/Def")
        try source.file("project/Rendus/Def/final.mp4", count: 24 * 1_048_576, byte: 4)
        for i in 0..<512 { try source.file("project/Son/Musique/cache-\(i).pek", count: 4096, byte: UInt8(i % 256)) }
        let archive = destination.appendingPathComponent("Archive")
        _ = try await FileManagerService().copyItemAndVerify(from: source.url("project"), to: archive,
            warningCallback: { print("ℹ️ \($0)") }, progressCallback: { _, _ in })
        try expect(FileManagerService().itemsAreEquivalent(from: source.url("project"), to: archive), "contenu différent sur volume portable")
        let observation = Observation()
        _ = try await FileManagerService().mergeItemAndVerify(from: source.url("project"), to: archive,
            metricsCallback: { observation.record($0) }, progressCallback: { _, _ in })
        try expect(observation.metrics?.writtenBytes == 0, "fusion identique réécrit sur volume portable")
        try source.file("project/new.txt", count: 100, byte: 8)
        _ = try await FileManagerService().copyItemAndVerify(from: source.url("project"), to: archive,
            warningCallback: { print("ℹ️ \($0)") }, progressCallback: { _, _ in })
        try expect(FileManagerService().itemsAreEquivalent(from: source.url("project"), to: archive), "remplacement portable différent")
        let spaceURL = destination.appendingPathComponent("Space")
        try source.file("too-large", count: 0, byte: 0)
        let handle = try FileHandle(forWritingTo: source.url("too-large"))
        try handle.truncate(atOffset: 4 * 1_024 * 1_024 * 1_024); try handle.close()
        try await expectFailure { _ = try await FileManagerService().copyItemAndVerify(from: source.url("too-large"), to: spaceURL, progressCallback: { _, _ in }) }
        try expect(!FileManager.default.fileExists(atPath: spaceURL.path), "espace insuffisant n’empêche pas publication")
        print("✅ Volume portable \(supplied) : 513 fichiers, fusion sans réécriture, remplacement vérifié, espace insuffisant refusé")
    }

    static func run() async throws {
        try await batchedSmallFilesReadSourceOnlyOnce()
        try await fileCopyCanDeferContentAudit()
        try backgroundTransferUsesWorkerLock()
        try await mergeKeepsExtrasAndExclusions()
        try await corruptionNeverCommits()
        try await restoredModificationDateDoesNotHideSourceChange()
        try await linksArePreservedWithoutFollowingTargets()
        try await unsafePathsAreRejectedBeforeWriting()
        try await singleFilesAndEmptyDirectories()
        try await incompatibleTypesPreserveOldCopy()
        try await cancellationDuringVerificationPreservesOldCopy()
        try await gentleModeKeepsVerification()
        try await hardLinkedDestinationBecomesIndependent()
        try await finalDestinationChangeIsDetected()
        try await applicationWideExclusion()
        try planAndReportSafety()
        print("✅ 16 nouveaux groupes de régression validés")
    }

    private static func batchedSmallFilesReadSourceOnlyOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.directory("source/Cache")
        for i in 0..<2048 { try fixture.file("source/Cache/cache-\(i).pek", count: 4096, byte: UInt8(i % 256)) }
        try fixture.file("source/media.mov", count: 96 * 1_048_576, byte: 0xA9)
        try fixture.file("source/.hidden", count: 0, byte: 0)
        try fixture.directory("source/Son/Musique/Été")
        try fixture.file("source/Son/Musique/Été/cue.wav", count: 4096, byte: 0x4D)
        let observation = Observation()
        _ = try await FileManagerService().copyItemAndVerify(from: fixture.url("source"), to: fixture.url("destination"),
            statusCallback: { observation.status($0) }, metricsCallback: { observation.record($0) },
            progressCallback: { bytes, _ in observation.progress(bytes) })
        guard let metrics = observation.metrics else { throw Failure("métriques absentes") }
        let expected: Int64 = 104 * 1_048_576 + 4096
        try expect(metrics.sourceReadBytes == expected, "la source a été relue après copie")
        try expect(metrics.destinationReadBytes == expected, "la destination n’a pas été intégralement vérifiée")
        try expect(metrics.copiedFiles == 2051, "un petit fichier a été omis")
        try expect(metrics.verificationBatches >= 17 && metrics.verificationBatches <= 19, "lots non bornés")
        try expect(observation.statusCount < 150, "trop de notifications UI pour les petits fichiers")
        try expect(observation.monotonic, "progression non monotone")
        try expect(FileManagerService().itemsAreEquivalent(from: fixture.url("source"), to: fixture.url("destination")), "arborescence différente")
        print(String(format: "✅ 2 051 fichiers, source lue une fois : %.2f s, %d lots, %d notifications", metrics.elapsedSeconds, metrics.verificationBatches, observation.statusCount))
    }

    private static func fileCopyCanDeferContentAudit() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        try fixture.file("source/clip.bin", count: 100_000, byte: 0x7f)
        let archive = fixture.url("archive")
        let observation = Observation()
        let service = FileManagerService()
        _ = try await service.copyItemAndVerify(from: fixture.url("source"), to: archive,
            metricsCallback: { observation.record($0) }, expected: .absent, reserveInPlace: true,
            rereadContent: false, progressCallback: { _, _ in })
        let receipt = try ArchiveTransaction(archive, readOnly: true).loadReceipt()
        try expect(observation.metrics?.destinationReadBytes == 0 && receipt.contentReread == false,
                   "Relecture automatique ou manifeste ambigu")
        _ = try await service.verifyArchive(at: archive, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        try Data(repeating: 0x42, count: 100_000).write(to: archive.appendingPathComponent("clip.bin"))
        try await expectFailure {
            _ = try await service.verifyArchive(at: archive, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        }
        let unexpected = fixture.url("archive-modifiée")
        let mutation = Once()
        try await expectFailure {
            _ = try await service.copyItemAndVerify(from: fixture.url("source"), to: unexpected,
                statusCallback: { phase in
                    if phase.phase == .finalizing {
                        mutation.perform { try Data().write(to: unexpected.appendingPathComponent("intrus.bin")) }
                    }
                }, expected: .absent, reserveInPlace: true, rereadContent: false, progressCallback: { _, _ in })
        }
        print("✅ Copie sans relecture automatique, audit complet possible et corruption de même taille détectée")
    }

    private static func backgroundTransferUsesWorkerLock() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let status = fixture.url("transfert.json")
        let run = UUID()
        var saved = FinalBackupSnapshot(date: Date(), state: "active", step: "Archive du projet", completedBytes: 30,
            totalBytes: 100, project: "Recette macOS", version: "V4", phase: "Copie", fileName: "Mire.mp4",
            writtenFiles: 2, runID: run)
        try JSONEncoder().encode(saved).write(to: status)
        let fd = open(status.path + ".lock", O_CREAT | O_WRONLY, 0o600)
        try expect(fd >= 0, "Verrou de recette indisponible")
        defer { close(fd) }
        try expect(flock(fd, LOCK_EX) == 0, "Impossible de représenter un agent actif")
        let active = FinalBackupSnapshot.latest(at: status)
        try expect(active?.state == "active" && active?.fileName == "Mire.mp4", "Suivi actif ou fichier masqué")
        try FinalBackupCommand.pause.request(for: run, at: status)
        try expect(FinalBackupCommand.read(for: run, at: status) == .pause, "Pause non transmise")
        let rejectedOldRun: Bool
        do {
            try FinalBackupCommand.stop.request(for: UUID(), at: status)
            rejectedOldRun = false
        } catch is BackupIssue {
            rejectedOldRun = true
        }
        try expect(rejectedOldRun, "Une commande obsolète peut arrêter le transfert suivant")
        saved.state = "pause"
        try JSONEncoder().encode(saved).write(to: status, options: .atomic)
        try expect(FinalBackupSnapshot.latest(at: status)?.state == "pause", "Pause masquée")
        try FinalBackupCommand.resume.request(for: run, at: status)
        try expect(FinalBackupCommand.read(for: run, at: status) == .resume, "Reprise non transmise")
        try expect(flock(fd, LOCK_UN) == 0, "Verrou de recette encore actif")
        try expect(FinalBackupSnapshot.latest(at: status)?.state == "interrompu", "Ancien état actif après la sortie de l’agent")
        print("✅ Suivi de l’agent indépendant de la fenêtre, interruption détectée")
    }

    private static func mergeKeepsExtrasAndExclusions() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source/Son/Musique"); try f.directory("destination/Son/Musique")
        try f.file("source/Son/Musique/new.wav", count: 100, byte: 1)
        try f.file("source/edit.prproj", count: 200, byte: 2)
        try f.file("destination/Son/Musique/old.wav", count: 100, byte: 3)
        try f.file("destination/extra.txt", count: 20, byte: 4)
        _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"),
            excludedRootFolders: ["Son/Musique"], progressCallback: { _, _ in })
        try expect(f.exists("source/Son/Musique/new.wav"), "exclusion a supprimé la source")
        try expect(!f.exists("destination/Son/Musique/new.wav"), "exclusion ignorée")
        try expect(f.exists("destination/Son/Musique/old.wav") && f.exists("destination/extra.txt"), "fusion a supprimé un fichier supplémentaire")
        let metrics = Observation()
        _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"),
            excludedRootFolders: ["Son/Musique"], metricsCallback: { metrics.record($0) }, progressCallback: { _, _ in })
        try expect(metrics.metrics?.writtenBytes == 0 && metrics.metrics?.reusedFiles == 1, "fichier identique réécrit")
        print("✅ Fusion/exclusions imbriquées : fichiers supplémentaires conservés, aucune réécriture inutile")
    }

    private static func corruptionNeverCommits() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source"); try f.directory("destination")
        try f.file("source/a.mov", count: 24 * 1_048_576, byte: 1)
        try f.file("destination/a.mov", count: 1024, byte: 2)
        for persistent in [true, false] {
            let mutation = Once()
            let run = {
                try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"),
                    statusCallback: { status in
                        guard status.phase == .verifying else { return }
                        let corrupt = {
                            let siblings = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil)
                            guard let stage = siblings.first(where: { $0.lastPathComponent.hasPrefix(".backupvideo-staging-") }) else { throw Failure("Génération absente") }
                            let handle = try FileHandle(forWritingTo: stage.appendingPathComponent("a.mov"))
                            defer { try? handle.close() }
                            try handle.seek(toOffset: 12 * 1_048_576)
                            try handle.write(contentsOf: Data([0xFF]))
                            try handle.synchronize()
                        }
                        if persistent { do { try corrupt() } catch { fatalError("Injection impossible : \(error)") } }
                        else { mutation.perform(corrupt) }
                    }, progressCallback: { _, _ in })
            }
            if persistent {
                try await expectFailure { _ = try await run() }
                try expect(try Data(contentsOf: f.url("destination/a.mov")) == Data(repeating: 2, count: 1024), "Copie corrompue publiée")
            } else {
                _ = try await run()
                try expect(try Data(contentsOf: f.url("destination/a.mov")) == Data(contentsOf: f.url("source/a.mov")), "Nouvelle tentative incorrecte")
            }
            try expect(try !f.hasTemporaries(), "Génération temporaire conservée")
        }
        print("✅ Corruption ponctuelle réparée automatiquement, corruption persistante refusée")
    }

    private static func restoredModificationDateDoesNotHideSourceChange() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source"); try f.directory("destination")
        try f.file("source/a.mov", count: 24 * 1_048_576, byte: 1)
        try f.file("destination/old.txt", count: 100, byte: 2)
        let date = try FileManager.default.attributesOfItem(atPath: f.url("source/a.mov").path)[.modificationDate]!
        let once = Once()
        try await expectFailure {
            _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: f.url("destination"),
                statusCallback: { status in
                    if status.phase == .copying { once.perform {
                        let h = try FileHandle(forWritingTo: f.url("source/a.mov")); defer { try? h.close() }
                        try h.seek(toOffset: 20 * 1_048_576); try h.write(contentsOf: Data([0xFF])); try h.synchronize()
                        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: f.url("source/a.mov").path)
                    } }
                }, progressCallback: { _, _ in })
        }
        try expect(f.exists("destination/old.txt") && !f.exists("destination/a.mov"), "source instable publiée")
        print("✅ Changement de même taille détecté même avec date de modification restaurée")
    }

    private static func linksArePreservedWithoutFollowingTargets() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source"); try f.file("outside.txt", count: 100, byte: 5)
        try FileManager.default.createSymbolicLink(atPath: f.url("source/external").path, withDestinationPath: f.url("outside.txt").path)
        try FileManager.default.createSymbolicLink(atPath: f.url("source/broken").path, withDestinationPath: "missing.mov")
        _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: f.url("destination"), progressCallback: { _, _ in })
        _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"), progressCallback: { _, _ in })
        try expect(try FileManager.default.destinationOfSymbolicLink(atPath: f.url("destination/broken").path) == "missing.mov", "lien cassé perdu")
        try expect(try BackupFileIdentity.read(f.url("destination/external")).isLink, "cible du lien copiée au lieu du lien")
        try expect(try Data(contentsOf: f.url("outside.txt")) == Data(repeating: 5, count: 100), "cible extérieure altérée")
        print("✅ Liens internes/externes/cassés conservés sans copier ou modifier leurs cibles")
    }

    private static func unsafePathsAreRejectedBeforeWriting() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source/Folder"); try f.file("source/Folder/a.txt", count: 100, byte: 5)
        for destination in [f.url("source"), f.url("source/child"), f.root] {
            try await expectFailure { _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: destination, progressCallback: { _, _ in }) }
        }
        for path in ["../outside", "/absolute", "Folder/../outside", "Folder//outside"] {
            try await expectFailure { _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: f.url("destination"), excludedRootFolders: [path], progressCallback: { _, _ in }) }
        }
        try f.directory("destination"); try f.directory("outside")
        try FileManager.default.createSymbolicLink(atPath: f.url("destination/Folder").path, withDestinationPath: f.url("outside").path)
        try await expectFailure { _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"), progressCallback: { _, _ in }) }
        try expect(!f.exists("outside/a.txt"), "écriture à travers un lien de destination")
        let missing = URL(fileURLWithPath: "/Volumes/BackupVideoMissing-\(UUID().uuidString)/Archive")
        try await expectFailure { _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: missing, progressCallback: { _, _ in }) }
        try expect(!FileManager.default.fileExists(atPath: missing.path), "faux disque créé sur le disque système")
        print("✅ Sources/destinations imbriquées, chemins échappants, disque absent et liens de destination refusés")
    }

    private static func singleFilesAndEmptyDirectories() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.file("single", count: 0, byte: 0)
        _ = try await FileManagerService().copyItemAndVerify(from: f.url("single"), to: f.url("copy"), progressCallback: { _, _ in })
        try f.file("single", count: 100, byte: 7)
        _ = try await FileManagerService().mergeItemAndVerify(from: f.url("single"), to: f.url("copy"), progressCallback: { _, _ in })
        try expect(try Data(contentsOf: f.url("copy")) == Data(repeating: 7, count: 100), "fusion d’un fichier seul échouée")
        try f.directory("empty/nested")
        _ = try await FileManagerService().copyItemAndVerify(from: f.url("empty"), to: f.url("empty-copy"), progressCallback: { _, _ in })
        try expect(f.exists("empty-copy/nested"), "dossier vide omis")
        print("✅ Fichiers seuls, fichier vide et dossiers vides")
    }

    private static func incompatibleTypesPreserveOldCopy() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source"); try f.directory("destination/conflict")
        try f.file("source/conflict", count: 200, byte: 8)
        try await expectFailure { _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"), progressCallback: { _, _ in }) }
        try expect(try BackupFileIdentity.read(f.url("destination/conflict")).isDirectory, "dossier écrasé par un fichier")
        print("✅ Conflit fichier/dossier signalé sans écrasement")
    }

    private static func cancellationDuringVerificationPreservesOldCopy() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source"); try f.directory("destination")
        try f.file("source/a", count: 24 * 1_048_576, byte: 1)
        try f.file("destination/a", count: 100, byte: 2)
        let gate = VerificationCancellation()
        try await expectFailure {
            _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"),
                checkPause: { try gate.check() }, statusCallback: { gate.status($0) }, progressCallback: { _, _ in })
        }
        try expect(try Data(contentsOf: f.url("destination/a")) == Data(repeating: 2, count: 100), "annulation a remplacé la version précédente")
        print("✅ Annulation pendant vérification : ancienne copie intacte")
    }

    private static func planAndReportSafety() throws {
        let project = VideoProject(url: URL(fileURLWithPath: "/private/tmp/Client_Project"), clientName: "Client", projectName: "Project")
        let destination = URL(fileURLWithPath: "/private/tmp/Archives")
        let settings = ProjectSettings(rendersDestinationURLs: [destination], rushDestinationURLs: [destination])
        let plan = try BackupProjectPlan(project: project, settings: settings)
        do { try BackupProjectPlan.validateDestinations([plan]); throw Failure("deux dossiers ciblent la même destination") }
        catch is BackupEngineError { }
        var report = BackupReport()
        report.addResult(project: project, success: true, destinations: ["Rendus"])
        try expect(report.cleanupEligibleProjects.isEmpty, "sauvegarde partielle autorise suppression de source")
        report.addResult(project: project, success: false, destinations: ["Archive"], sourceCleanupEligible: true)
        try expect(report.cleanupEligibleProjects.isEmpty, "erreur autorise suppression")
        report.addResult(project: project, success: true, destinations: ["Archive"], sourceCleanupEligible: true, warnings: ["Métadonnées incomplètes"])
        try expect(report.cleanupEligibleProjects.isEmpty, "avertissement autorise nettoyage")
        print("✅ Plans conflictuels refusés ; succès partiel/erreur n’autorise jamais le nettoyage")
    }

    private static func gentleModeKeepsVerification() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.file("source", count: 1_048_576, byte: 4)
        let observation = Observation()
        let start = ProcessInfo.processInfo.systemUptime
        _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: f.url("destination"),
            metricsCallback: { observation.record($0) }, ioBytesPerSecond: 6 * 1_048_576, progressCallback: { _, _ in })
        try expect(ProcessInfo.processInfo.systemUptime - start >= 0.45, "limite d’activité ignorée")
        try expect(observation.metrics?.destinationReadBytes == 1_048_576, "mode doux désactive vérification")
        print("✅ Mode doux limite l’activité sans réduire la vérification")
    }

    private static func hardLinkedDestinationBecomesIndependent() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.file("source", count: 100, byte: 2)
        try FileManager.default.linkItem(at: f.url("source"), to: f.url("destination"))
        try await expectFailure {
            _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"), progressCallback: { _, _ in })
        }
        _ = try await FileManagerService().copyItemAndVerify(from: f.url("source"), to: f.url("destination"), progressCallback: { _, _ in })
        let a = try BackupFileIdentity.read(f.url("source")), b = try BackupFileIdentity.read(f.url("destination"))
        try expect(a.inode != b.inode || a.device != b.device, "sauvegarde reste un alias physique de la source")
        print("✅ Alias physique refusé en fusion ; remplacement crée une copie indépendante")
    }

    private static func finalDestinationChangeIsDetected() async throws {
        let f = try Fixture(); defer { f.cleanup() }
        try f.directory("source"); try f.directory("destination")
        try f.file("source/a", count: 100, byte: 3)
        let once = Once()
        try await expectFailure {
            _ = try await FileManagerService().mergeItemAndVerify(from: f.url("source"), to: f.url("destination"),
                statusCallback: { s in if s.phase == .finalizing { once.perform { try f.file("destination/a", count: 100, byte: 4) } } },
                progressCallback: { _, _ in })
        }
        try expect(f.exists("source/a"), "source supprimée après changement de destination")
        print("✅ Destination modifiée après vérification : succès final refusé")
    }

    private static func applicationWideExclusion() async throws {
        try await BackupTransferGate.shared.acquire()
        var rejected = false
        do { try await BackupTransferGate.shared.acquire() } catch { rejected = true }
        await BackupTransferGate.shared.release()
        try expect(rejected, "deux moteurs simultanés acceptés")
        try await BackupTransferGate.shared.acquire()
        await BackupTransferGate.shared.release()
        print("✅ Un seul transfert dans l’application, verrou libéré après arrêt")
    }

    private static func expectFailure(_ operation: () async throws -> Void) async throws {
        do { try await operation() } catch { return }
        throw Failure("opération dangereuse acceptée")
    }
    private static func expect(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw Failure(message) }
    }
    private struct Failure: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }
}

private struct Fixture: @unchecked Sendable {
    let root: URL
    init() throws {
        let base = ProcessInfo.processInfo.environment["BACKUPVIDEO_FIXTURE_ROOT"] ?? "/private/tmp"
        root = URL(fileURLWithPath: base).appendingPathComponent("BackupVideoEngine-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    func directory(_ path: String) throws { try FileManager.default.createDirectory(at: url(path), withIntermediateDirectories: true) }
    func file(_ path: String, count: Int, byte: UInt8) throws {
        try directory((path as NSString).deletingLastPathComponent)
        let target = url(path)
        if !FileManager.default.createFile(atPath: target.path, contents: nil) { throw NSError(domain: "Fixture", code: 1) }
        let h = try FileHandle(forWritingTo: target); defer { try? h.close() }
        try h.truncate(atOffset: 0)
        let chunk = Data(repeating: byte, count: min(count, 1_048_576))
        var remaining = count
        while remaining > 0 { let n = min(remaining, chunk.count); try h.write(contentsOf: chunk.prefix(n)); remaining -= n }
    }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: url(path).path) }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
    func hasTemporaries() throws -> Bool {
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
        while let u = e.nextObject() as? URL { if u.lastPathComponent.hasPrefix(".backupvideo-") { return true } }
        return false
    }
}

private final class Observation: @unchecked Sendable {
    private let lock = NSLock()
    private var saved: BackupTransferMetrics?
    private var statuses = 0
    private var previous: Int64 = 0
    private var ordered = true
    var metrics: BackupTransferMetrics? { lock.withLock { saved } }
    var statusCount: Int { lock.withLock { statuses } }
    var monotonic: Bool { lock.withLock { ordered } }
    func record(_ m: BackupTransferMetrics) { lock.withLock { saved = m } }
    func status(_ s: BackupTransferStatus) { lock.withLock { statuses += 1 } }
    func progress(_ b: Int64) { lock.withLock { ordered = ordered && b >= previous; previous = b } }
}
private final class Once: @unchecked Sendable {
    private let lock = NSLock(); private var done = false
    func perform(_ work: () throws -> Void) { lock.withLock { if !done { done = true; do { try work() } catch { fatalError("Injection impossible : \(error)") } } } }
}
private final class VerificationCancellation: @unchecked Sendable {
    private let lock = NSLock(); private var cancel = false
    func status(_ s: BackupTransferStatus) { lock.withLock { if s.phase == .verifying { cancel = true } } }
    func check() throws { try lock.withLock { if cancel { throw CancellationError() } } }
}
