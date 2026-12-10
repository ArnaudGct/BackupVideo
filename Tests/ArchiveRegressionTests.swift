import Foundation
import Darwin
#if SWIFT_PACKAGE
@testable import BackupVideo
#endif

enum ArchiveRegressionTests {
    static func renderMerge(on destinationParent: URL, sourceParent: URL) async throws {
        let fm = FileManager.default
        let source = sourceParent.appendingPathComponent("BackupVideo-QA-source-" + UUID().uuidString)
        let root = destinationParent.appendingPathComponent("BackupVideo-QA-archive-" + UUID().uuidString)
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: source) }
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let target = root.appendingPathComponent("Shorts")
        let service = FileManagerService()
        let ignore: @Sendable (Int64, Int64) -> Void = { _, _ in }
        func video(_ n: Int) -> String { "Rendu-\(n).mp4" }
        for i in 1...8 {
            try Data(repeating: UInt8(i), count: 65536).write(to: source.appendingPathComponent(video(i)))
        }
        _ = try await service.copyItemAndVerify(from: source, to: target, expected: .absent,
            reserveInPlace: true, progressCallback: ignore)
        let extra = target.appendingPathComponent("ancien.mp4")
        try Data("ancien".utf8).write(to: extra)
        for i in 9...13 {
            try Data(repeating: UInt8(i), count: 65536).write(to: source.appendingPathComponent(video(i)))
        }
        try Data(repeating: 42, count: 65536).write(to: source.appendingPathComponent(video(1)))
        _ = try await service.mergeItemAndVerify(from: source, to: target, progressCallback: ignore)
        let receipt = try await service.verifyArchive(at: target, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        try require(receipt.items.filter { $0.kind == "file" }.count == 13, "Reçu incomplet")
        for i in 1...13 {
            try require(try Data(contentsOf: source.appendingPathComponent(video(i))) == Data(contentsOf: target.appendingPathComponent(video(i))), "Rendu manquant ou différent")
        }
        try require(try Data(contentsOf: extra) == Data("ancien".utf8), "Ancien rendu perdu")

        // Power loss after moving the old folder and reserving the final name.
        let id = UUID()
        let saved = root.appendingPathComponent(".backupvideo-previous-" + id.uuidString)
        let stage = root.appendingPathComponent(".backupvideo-staging-" + id.uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        let original = try BackupFileIdentity.read(target).inode
        let staged = try BackupFileIdentity.read(stage).inode
        guard rename(target.path, saved.path) == 0 else { throw Failure("Simulation de coupure impossible") }
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let intent: [String: Any] = ["generation": id.uuidString, "oldInode": original, "newInode": staged,
            "stagingInode": staged, "unchanged": false,
            "reservation": ["name": "Shorts", "directory": true, "inode": try BackupFileIdentity.read(target).inode]]
        let state = ArchiveTransaction.stateURL(for: target)
        try JSONSerialization.data(withJSONObject: intent).write(to: state.appendingPathComponent("transaction.json"))
        let recovered = try await service.prepareDestination(source: source, destination: target)
        try recovered.validate(BackupFileIdentity.read(target))
        try require(try BackupFileIdentity.read(target).inode == original, "Ancienne archive non restaurée")
        _ = try await service.verifyArchive(at: target, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        print("✅ 8 → 13 rendus, remplacement à taille égale, supplément conservé et reprise après coupure")
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("BackupVideo-Restore-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try await renderMerge(on: root, sourceParent: root)
        let source = root.appendingPathComponent("Client_Montage")
        let target = root.appendingPathComponent("archive")
        let photo = source.appendingPathComponent("image.exr")
        let archivedPhoto = target.appendingPathComponent("image.exr")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("contenu image".utf8).write(to: photo)
        let sample = root.appendingPathComponent("quarantaine")
        try Data().write(to: sample)
        func withQuarantine(_ value: String) throws -> ArchiveMetadata {
            let bytes = Data(value.utf8)
            let result = bytes.withUnsafeBytes { setxattr(sample.path, "com.apple.quarantine", $0.baseAddress, bytes.count, 0, 0) }
            try require(result == 0, "Attribut de test inaccessible")
            return try ArchiveMetadata.read(sample)
        }
        let event = UUID().uuidString
        let first = try withQuarantine("0081;65000001;Brave;" + event)
        let refreshed = try withQuarantine("0081;66000002;;" + event)
        try require(first.matchesCopy(refreshed), "Horodatage ou agent de quarantaine instable")
        try require(!first.matchesCopy(try withQuarantine("0083;66000002;;" + event)), "Indicateurs de quarantaine ignorés")
        try require(!first.matchesCopy(try withQuarantine("0081;66000002;;" + UUID().uuidString)), "Événement de quarantaine ignoré")
        let noEvent = try withQuarantine("0081;65000001;Brave;")
        try require(noEvent.matchesCopy(try withQuarantine("0081;66000002;;")), "Origine sans identifiant d’événement")
        try require(!noEvent.matchesCopy(first), "Identifiant d’événement perdu")
        try require(!first.matchesCopy(try withQuarantine("0081;66000002;;invalide")), "Format de quarantaine inconnu ignoré")
        var legacy = first
        legacy.quarantineIdentity = nil
        try require(legacy.matchesCopy(first) && !legacy.matchesCopy(refreshed), "Compatibilité des anciens reçus")
        var missing = refreshed
        missing.attributes.removeValue(forKey: "com.apple.quarantine")
        try require(!first.matchesCopy(missing), "Perte de la quarantaine ignorée")
        var changed = refreshed
        changed.attributes["com.apple.ResourceFork"] = "changed"
        try require(!first.matchesCopy(changed), "Fourche de ressources ignorée")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: photo.path)
        func fork(_ url: URL) -> URL { URL(fileURLWithPath: url.path + "/..namedfork/rsrc") }
        try Data("ancienne".utf8).write(to: fork(photo))
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("image-ref.exr").path, withDestinationPath: photo.path)
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("chaîne.exr").path, withDestinationPath: "image-ref.exr")
        let service = FileManagerService()
        let ignore: @Sendable (Int64, Int64) -> Void = { _, _ in }
        _ = try await service.copyItemAndVerify(from: source, to: target, progressCallback: ignore)
        let receipt = try await service.verifyArchive(at: target, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        try require(receipt.reservations == 0 && receipt.items.count == 4, "Réserves ou éléments manquants")
        let offline = root.appendingPathComponent("original-hors-ligne")
        try fm.moveItem(at: source, to: offline)
        _ = try await service.verifyArchive(at: target, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        try require(try Data(contentsOf: target.appendingPathComponent("chaîne.exr")) == Data("contenu image".utf8), "Lien non autonome")
        try fm.moveItem(at: offline, to: source)
        print("✅ Restauration de liens absolus et chaînés avec source indisponible")

        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: photo.path)
        try Data("nouvelle".utf8).write(to: fork(photo))
        _ = try await service.mergeItemAndVerify(from: source, to: target, progressCallback: ignore)
        try require(try ArchiveMetadata.read(photo) == ArchiveMetadata.read(archivedPhoto), "Métadonnées non restaurées")
        try require(try Data(contentsOf: fork(archivedPhoto)) == Data("nouvelle".utf8), "Fork périmé")
        let merged = try await service.verifyArchive(at: target, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        try require(merged.generation != receipt.generation, "Génération inchangée")
        try Data("altérée".utf8).write(to: fork(archivedPhoto))
        do {
            _ = try await service.verifyArchive(at: target, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
            throw Failure("Fork altéré accepté")
        } catch BackupEngineError.metadataMismatch { }
        print("✅ Métadonnées et fourche de ressources restaurées et contrôlées hors ligne")

        // A preserved extra file may belong to a different group than the staging
        // directory. The cloned generation must retain its metadata and bytes.
        let extra = target.appendingPathComponent("supplément.txt")
        try Data("supplément".utf8).write(to: extra)
        try fm.setAttributes([.posixPermissions: 0o640, .groupOwnerAccountID: NSNumber(value: getgid())], ofItemAtPath: extra.path)
        let extraMetadata = try ArchiveMetadata.read(extra)
        _ = try await service.mergeItemAndVerify(from: source, to: target, progressCallback: ignore)
        try require(try ArchiveMetadata.read(extra) == extraMetadata, "Métadonnées du supplément modifiées")
        try require(try Data(contentsOf: extra) == Data("supplément".utf8), "Supplément perdu en fusion")
        print("✅ Compléter préserve le supplément, ses droits et son groupe")

        let qualified = await service.qualifyForCleanup(source: source, destination: target)
        try require(!qualified, "Deux dossiers du même support admis au nettoyage")
        do {
            try await service.trashSourceIfFullyVerified(source, destinations: [target], restorationConfirmed: true)
            throw Failure("Source déplacée")
        } catch is BackupIssue { }
        try require(fm.fileExists(atPath: photo.path), "Original absent")
        print("✅ Refus de nettoyage sur le même support")

        let project = VideoProject(url: source, clientName: "Client", projectName: "Montage")
        let plan = try BackupProjectPlan(project: project, settings: ProjectSettings(rendersDestinationURLs: [root.appendingPathComponent("exports")], enableRushBackup: false))
        do { try await service.validatePlans([plan]); throw Failure("Archive sans destination acceptée") }
        catch let error as BackupIssue { try require(error.message.contains("archive"), "Motif inattendu") }
        let disabled = try BackupProjectPlan(project: project, settings: ProjectSettings(rendersDestinationURLs: [root.appendingPathComponent("exports")], enableProjectsBackup: false, enableRushBackup: false))
        do { try await service.validatePlans([disabled], protectedRoots: [root.appendingPathComponent("exports")]); throw Failure("Origine non cochée exposée") }
        catch BackupEngineError.overlappingPaths { }
        print("✅ Plan incomplet et recouvrement d’une origine non sélectionnée refusés")

        // Simulate process termination between the two renames of a portable filesystem.
        let current = try ArchiveTransaction(target).loadReceipt()
        let state = ArchiveTransaction.stateURL(for: target)
        let generation = UUID()
        let saved = root.appendingPathComponent(".backupvideo-previous-" + generation.uuidString)
        let stage = root.appendingPathComponent(".backupvideo-staging-" + generation.uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        let intent: [String: Any] = ["generation": generation.uuidString, "oldInode": try BackupFileIdentity.read(target).inode, "newInode": try BackupFileIdentity.read(stage).inode, "unchanged": false]
        try JSONSerialization.data(withJSONObject: intent).write(to: state.appendingPathComponent("transaction.json"))
        try fm.moveItem(at: target, to: saved)
        do { _ = try ArchiveTransaction(target, readOnly: true); throw Failure("Transaction incomplète admise") }
        catch is BackupIssue { }
        let recovered = try ArchiveTransaction(target).loadReceipt()
        try require(recovered.generation == current.generation && fm.fileExists(atPath: archivedPhoto.path), "Ancienne génération non restaurée")
        try require(!fm.fileExists(atPath: stage.path), "Staging non récupéré")
        print("✅ Reprise après interruption entre les deux renommages")

        let moved = root.appendingPathComponent("relocated")
        let portableManifest = root.appendingPathComponent("portable.json")
        _ = try await service.copyItemAndVerify(from: source, to: target, progressCallback: ignore)
        try fm.copyItem(at: state.appendingPathComponent("manifest.json"), to: portableManifest)
        try fm.moveItem(at: target, to: moved)
        try fm.moveItem(at: source, to: offline)
        _ = try await service.verifyArchive(at: moved, receiptURL: portableManifest, rate: nil, checkPause: {}, status: { _ in })
        try require(try Data(contentsOf: moved.appendingPathComponent("chaîne.exr")) == Data("contenu image".utf8), "Archive déplacée non autonome")
        try fm.moveItem(at: offline, to: source)
        print("✅ Archive déplacée et manifeste portable, origine indisponible")

        let staleTarget = root.appendingPathComponent("nouvelle-cible")
        let choice = try DestinationExpectation.capture(staleTarget)
        try Data("à conserver".utf8).write(to: staleTarget)
        do {
            _ = try await service.copyItemAndVerify(from: photo, to: staleTarget, expected: choice, progressCallback: ignore)
            throw Failure("Choix périmé accepté")
        } catch is BackupIssue {}
        try require(try Data(contentsOf: staleTarget) == Data("à conserver".utf8), "Destination tardive remplacée")
        print("✅ Destination apparue après le choix préservée")

        let fresh = try JSONDecoder().decode(ArchiveReceipt.self, from: Data(contentsOf: portableManifest))
        let live = root.appendingPathComponent("reprise")
        _ = try await service.copyItemAndVerify(from: source, to: live, progressCallback: ignore)
        let liveState = ArchiveTransaction.stateURL(for: live)
        let installedID = try BackupFileIdentity.read(live).inode
        let next = UUID()
        let pending = ArchiveReceipt(format: fresh.format, generation: next, date: Date(), archiveName: live.lastPathComponent,
                                     exclusions: [], reservations: 0, items: fresh.items)
        try JSONEncoder().encode(pending).write(to: liveState.appendingPathComponent("pending.json"))
        let after: [String: Any] = ["generation": next.uuidString, "newInode": installedID, "unchanged": false]
        try JSONSerialization.data(withJSONObject: after).write(to: liveState.appendingPathComponent("transaction.json"))
        try require(try ArchiveTransaction(live).loadReceipt().generation == next, "Manifeste non publié après reprise")
        _ = try await service.verifyArchive(at: live, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        print("✅ Reprise après publication des données avant installation du manifeste")

        let portable = root.appendingPathComponent("réservation-portable")
        _ = try await service.copyItemAndVerify(from: source, to: portable, expected: .absent,
                                               reserveInPlace: true, progressCallback: ignore)
        let published = try await service.verifyArchive(at: portable, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        do {
            _ = try await service.copyItemAndVerify(from: source, to: portable, expected: .absent,
                                                   reserveInPlace: true, progressCallback: ignore)
            throw Failure("Archive portable existante écrasée")
        } catch is BackupIssue { }
        let unchanged = try ArchiveTransaction(portable, readOnly: true).loadReceipt()
        try require(unchanged.generation == published.generation, "Génération portable remplacée")

        let interrupted = root.appendingPathComponent("réservation-interrompue")
        let partial = interrupted.appendingPathComponent("copie-partielle.txt")
        do {
            let transaction = try ArchiveTransaction(interrupted, reserveInPlace: true)
            try transaction.begin()
            try transaction.reserveDirectory()
            try transaction.recordStage()
            try Data("partiel".utf8).write(to: partial)
            transaction.abortPreparation()
        }
        do {
            _ = try ArchiveTransaction(interrupted, readOnly: true)
            throw Failure("Réservation interrompue reconnue comme archive")
        } catch is BackupIssue { }
        try ArchiveTransaction.recoverInterruptedPortableCopy(at: interrupted)
        let transactionState = ArchiveTransaction.stateURL(for: interrupted)
        let preserved = try fm.contentsOfDirectory(at: transactionState, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("interrompu-") }
        try require(!fm.fileExists(atPath: interrupted.path) && preserved.count == 1, "Réservation interrompue encore publiée")
        let preservedFile = preserved[0].appendingPathComponent("copie-partielle").appendingPathComponent(partial.lastPathComponent)
        try require(try Data(contentsOf: preservedFile) == Data("partiel".utf8), "La reprise a perdu la copie partielle")
        _ = try await service.copyItemAndVerify(from: source, to: interrupted, expected: .absent,
                                               reserveInPlace: true, progressCallback: ignore)
        _ = try await service.verifyArchive(at: interrupted, receiptURL: nil, rate: nil, checkPause: {}, status: { _ in })
        print("✅ Publication portable vérifiée et copie interrompue isolée avant nouvelle tentative")

        let foreign = root.appendingPathComponent("réservation-remplacée")
        do {
            let transaction = try ArchiveTransaction(foreign, reserveInPlace: true)
            try transaction.begin()
            try transaction.reserveDirectory()
            try transaction.recordStage()
        }
        try fm.moveItem(at: foreign, to: root.appendingPathComponent("ancienne-réservation"))
        try fm.createDirectory(at: foreign, withIntermediateDirectories: false)
        let otherFile = foreign.appendingPathComponent("fichier-tiers.txt")
        try Data("tiers".utf8).write(to: otherFile)
        do {
            try ArchiveTransaction.recoverInterruptedPortableCopy(at: foreign)
            throw Failure("La reprise a retiré un dossier d’une autre identité")
        } catch BackupEngineError.recoveryRequired { }
        try require(try Data(contentsOf: otherFile) == Data("tiers".utf8), "Dossier tiers modifié par la reprise")

        let logger = LoggerService(folder: root.appendingPathComponent("logs"))
        let exported = root.appendingPathComponent("support.jsonl")
        logger.startSession()
        logger.log("client confidentiel : " + photo.path)
        logger.record(BackupTransferMetrics())
        logger.recordFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSFilePathErrorKey: photo.path]))
        try logger.export(to: exported)
        let entries = try String(contentsOf: exported, encoding: .utf8)
        try require(!entries.contains("confidentiel") && !entries.contains(root.path) && entries.contains("source_octets_lus"), "Données privées présentes dans le diagnostic")
        try require(UpdateManager.stableVersion("v1.4.0") == "1.4.0" && UpdateManager.stableVersion("v1.4.0/liens") == nil, "Tag de mise à jour invalide admis")
        print("✅ Export diagnostic sans chemins et validation des versions de mise à jour")

        let scan = try await service.scanForProjects(at: root, format: .client_project)
        try require(scan.projects.contains(where: { $0.url.lastPathComponent == "Client_Montage" && $0.totalSize == nil }), "Découverte légère absente")
        print("✅ Détection des projets sans parcours des rushs")
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw Failure(message) }
    }

    private struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }
}
