import Foundation
import Darwin
#if SWIFT_PACKAGE
@testable import BackupVideo
#endif

enum ArchiveRegressionTests {
    static func run() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("BackupVideo-Restore-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("Client_Montage")
        let target = root.appendingPathComponent("archive")
        let photo = source.appendingPathComponent("image.exr")
        let archivedPhoto = target.appendingPathComponent("image.exr")
        try fm.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("contenu image".utf8).write(to: photo)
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
        } catch BackupEngineError.verificationFailed { }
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
