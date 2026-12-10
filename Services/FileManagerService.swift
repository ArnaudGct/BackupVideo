import Foundation

struct BackupTransferStatus: Sendable {
    enum Phase: Sendable { case preparing, comparing, copying, verifying, finalizing, published }
    let phase: Phase
    let fileName: String
    let processedBytes: Int64
    let totalBytes: Int64
    var writtenFiles: Int? = nil
    var verifiedFiles: Int? = nil
    var publishedFiles: Int? = nil
    var itemNumber: Int? = nil
    var itemCount: Int? = nil
}

/// Facade used by scanning and transfers. Content I/O never runs on SwiftUI's main actor.
actor FileManagerService {
    func plannedBytes(_ plans: [BackupProjectPlan], checkPause: @escaping @Sendable () async throws -> Void,
                      status: @escaping @Sendable (String) -> Void) async throws -> [[Double]] {
        struct Source: Hashable { let url: URL; let exclusions: [String] }
        var measured: [Source: Double] = [:]
        var result: [[Double]] = []
        for plan in plans {
            var sizes: [Double] = []
            for job in plan.jobs {
                try await checkPause()
                let source = Source(url: job.source, exclusions: job.exclusions.sorted())
                if measured[source] == nil {
                    status(plan.project.projectName)
                    // An unavailable size must not prevent the existing per-job error handling.
                    do {
                        let inventory = try BackupInventory.read(at: job.source, excluding: job.exclusions) { count, _ in
                            status("\(plan.project.projectName) · \(count) éléments examinés")
                        }
                        measured[source] = max(1, Double(inventory.bytes))
                    } catch is CancellationError { throw CancellationError() }
                    catch { measured[source] = 1 }
                }
                sizes.append(measured[source] ?? 1)
            }
            result.append(sizes)
        }
        return result
    }

    func validatePlans(_ plans: [BackupProjectPlan], protectedRoots: [URL] = []) throws {
        try BackupProjectPlan.validateDestinations(plans, protectedRoots: protectedRoots)
        let missing = plans.flatMap { plan in plan.incomplete.map { plan.project.projectName + " · " + $0 } }
        if !missing.isEmpty { throw BackupIssue(missing.joined(separator: "\n")) }
        for plan in plans {
            guard !plan.jobs.isEmpty else { throw BackupIssue("Aucune copie activée pour " + plan.project.projectName) }
            for job in plan.jobs {
                guard let source = try? BackupFileIdentity.read(job.source), source.isDirectory || source.isRegular else {
                    throw BackupIssue("Source activée absente ou incompatible : " + job.source.path)
                }
                _ = try BackupDestinationGuard(source: job.source, destination: job.destination)
            }
        }
    }

    func prepareDestination(source: URL, destination: URL) throws -> DestinationExpectation {
        let guardrail = try BackupDestinationGuard(source: source, destination: destination)
        try guardrail.validate()
        try ArchiveTransaction.recoverInterruptedPortableCopy(at: guardrail.root)
        return try DestinationExpectation.capture(guardrail.root)
    }

    func destinationExists(_ url: URL) throws -> Bool {
        do { _ = try BackupFileIdentity.read(url); return true }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == 2 { return false }
    }

    private struct Qualification {
        let generation: UUID
        let source: BackupFileIdentity
        let volume: String
    }
    private var qualified: [URL: Qualification] = [:]

    func qualifyForCleanup(source: URL, destination: URL) -> Bool {
        qualified.removeValue(forKey: destination)
        guard BackupVolume.independent(source, destination),
              let transaction = try? ArchiveTransaction(destination, readOnly: true),
              let receipt = try? transaction.loadReceipt(), receipt.exclusions.isEmpty, receipt.reservations == 0,
              let id = try? BackupFileIdentity.read(source), let volume = try? BackupVolume.identity(at: destination) else { return false }
        qualified[destination] = Qualification(generation: receipt.generation, source: id, volume: volume)
        return true
    }

    func trashSourceIfFullyVerified(_ source: URL, destinations: [URL], restorationConfirmed: Bool = false,
                                    rate: Int64? = nil, checkPause: @escaping @Sendable () async throws -> Void = {},
                                    status: @escaping @Sendable (BackupTransferStatus) -> Void = { _ in }) async throws {
        guard restorationConfirmed else { throw BackupIssue("Confirmer la restauration du montage avant la corbeille.") }
        try await BackupTransferGate.shared.acquire()
        do {
            try await verifyAndTrash(source, destinations: destinations, rate: rate, checkPause: checkPause, status: status)
            await BackupTransferGate.shared.release()
        } catch {
            await BackupTransferGate.shared.release()
            throw error
        }
    }

    private func verifyAndTrash(_ source: URL, destinations: [URL], rate: Int64?,
                                checkPause: @escaping @Sendable () async throws -> Void,
                                status: @escaping @Sendable (BackupTransferStatus) -> Void) async throws {
        let inventory = try BackupInventory.read(at: source, excluding: [], gentle: rate != nil)
        guard source.standardizedFileURL.pathComponents.count >= 4, inventory.identity.isDirectory,
              !destinations.isEmpty, try source.resourceValues(forKeys: [.isVolumeKey]).isVolume == false,
              try BackupFileIdentity.read(source) == inventory.identity else { throw BackupEngineError.invalidPath(source.path) }
        var leases: [ArchiveTransaction] = []
        defer { withExtendedLifetime(leases) {} }
        var guards: [BackupInventory] = []
        for destination in destinations {
            guard let expected = qualified[destination], expected.source == inventory.identity,
                  try BackupVolume.identity(at: destination) == expected.volume,
                  BackupVolume.independent(source, destination) else { throw BackupIssue("Support indépendant non confirmé. Original conservé.") }
            let lease = try ArchiveTransaction(destination, readOnly: true)
            leases.append(lease)
            let receipt = try lease.loadReceipt()
            guard receipt.generation == expected.generation, receipt.reservations == 0, receipt.exclusions.isEmpty else { throw BackupEngineError.verificationFailed(destination) }
            let archived = try BackupInventory.read(at: destination, excluding: [], gentle: rate != nil)
            try await receipt.verify(at: destination, checkPause: checkPause, rate: rate, status: status)
            try await receipt.verify(at: source, sourceInventory: inventory, checkPause: checkPause, rate: rate, status: status)
            guards.append(archived)
        }
        for archived in guards { try archived.validateUnchanged(excluding: [], gentle: rate != nil) }
        try inventory.validateUnchanged(excluding: [], gentle: rate != nil)
        try Task.checkCancellation()
        try FileManager.default.trashItem(at: source, resultingItemURL: nil)
        for destination in destinations { qualified.removeValue(forKey: destination) }
    }

    func verifyArchive(at destination: URL, receiptURL: URL?, rate: Int64?,
                       checkPause: @escaping @Sendable () async throws -> Void,
                       status: @escaping @Sendable (BackupTransferStatus) -> Void) async throws -> ArchiveReceipt {
        try await BackupTransferGate.shared.acquire()
        do {
            var receipt: ArchiveReceipt
            var lease: ArchiveTransaction?
            defer { withExtendedLifetime(lease) {} }
            let managed = FileManager.default.fileExists(atPath: ArchiveTransaction.stateURL(for: destination).path)
            if let receiptURL, !managed {
                receipt = try JSONDecoder().decode(ArchiveReceipt.self, from: Data(contentsOf: receiptURL))
            } else {
                lease = try ArchiveTransaction(destination, readOnly: true)
                receipt = try lease!.loadReceipt()
            }
            let added = try await receipt.verify(at: destination, checkPause: checkPause,
                reportAddedAccessGrants: true, rate: rate, status: status)
            receipt.reservations += added
            receipt.accessGrantObserved = added > 0
            await BackupTransferGate.shared.release()
            return receipt
        } catch {
            await BackupTransferGate.shared.release()
            throw error
        }
    }

    nonisolated func calculateSize(at url: URL, excludedRootFolders: [String] = []) -> Int64 {
        (try? BackupInventory.read(at: url, excluding: excludedRootFolders).bytes) ?? 0
    }

    nonisolated func copyItemAndVerify(
        from sourceURL: URL, to destinationURL: URL, excludedRootFolders: [String] = [],
        checkPause: @escaping @Sendable () async throws -> Void = {},
        statusCallback: @escaping @Sendable (BackupTransferStatus) -> Void = { _ in },
        warningCallback: @escaping @Sendable (String) -> Void = { _ in },
        metricsCallback: @escaping @Sendable (BackupTransferMetrics) -> Void = { _ in },
        ioBytesPerSecond: Int64? = nil, expected: DestinationExpectation? = nil, reserveInPlace: Bool = false,
        rereadContent: Bool = true,
        progressCallback: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> Bool {
        try await BackupTransferGate.shared.acquire()
        do {
            let result = try await BackupTransferEngine(checkPause: checkPause, status: statusCallback, progress: progressCallback,
                warning: warningCallback, metrics: metricsCallback, ioBytesPerSecond: ioBytesPerSecond)
                .transfer(from: sourceURL, to: destinationURL, merge: false, exclusions: excludedRootFolders,
                          expected: expected, reserveInPlace: reserveInPlace, rereadContent: rereadContent)
            await BackupTransferGate.shared.release()
            return result
        } catch {
            await BackupTransferGate.shared.release()
            throw error
        }
    }

    nonisolated func mergeItemAndVerify(
        from sourceURL: URL, to destinationURL: URL, excludedRootFolders: [String] = [],
        checkPause: @escaping @Sendable () async throws -> Void = {},
        statusCallback: @escaping @Sendable (BackupTransferStatus) -> Void = { _ in },
        warningCallback: @escaping @Sendable (String) -> Void = { _ in },
        metricsCallback: @escaping @Sendable (BackupTransferMetrics) -> Void = { _ in },
        ioBytesPerSecond: Int64? = nil, expected: DestinationExpectation? = nil,
        progressCallback: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> Bool {
        try await BackupTransferGate.shared.acquire()
        do {
            func engine() -> BackupTransferEngine {
                BackupTransferEngine(checkPause: checkPause, status: statusCallback, progress: progressCallback,
                    warning: warningCallback, metrics: metricsCallback, ioBytesPerSecond: ioBytesPerSecond)
            }
            let first = engine()
            let result: Bool
            do {
                result = try await first.transfer(from: sourceURL, to: destinationURL, merge: true,
                    exclusions: excludedRootFolders, expected: expected)
            } catch BackupEngineError.verificationFailed(let url) {
                guard let approved = first.retryExpectation(afterFailureAt: url) else { throw BackupEngineError.verificationFailed(url) }
                try Task.checkCancellation()
                statusCallback(.init(phase: .preparing, fileName: "Nouvelle tentative après vérification", processedBytes: 0, totalBytes: 0))
                result = try await engine().transfer(from: sourceURL, to: destinationURL, merge: true,
                    exclusions: excludedRootFolders, expected: approved)
            }
            await BackupTransferGate.shared.release()
            return result
        } catch {
            await BackupTransferGate.shared.release()
            throw error
        }
    }

    /// Explicit read-only audit, never used by collision detection or normal copy.
    nonisolated func destinationContainsVerifiedCopy(from sourceURL: URL, to destinationURL: URL,
                                                     excludedRootFolders: [String] = []) -> Bool {
        guard let inventory = try? BackupInventory.read(at: sourceURL, excluding: excludedRootFolders),
              let guardrail = try? BackupDestinationGuard(source: sourceURL, destination: destinationURL),
              (try? guardrail.validate()) != nil,
              let destinationIdentity = try? BackupFileIdentity.read(guardrail.root),
              destinationIdentity.isDirectory == inventory.identity.isDirectory else { return false }
        let fm = FileManager.default
        let included = Set(inventory.entries.map(\.path))
        for entry in inventory.entries {
            if Task.isCancelled { return false }
            let target = entry.path.isEmpty ? guardrail.root : guardrail.root.appendingPathComponent(entry.path)
            guard let identity = try? BackupFileIdentity.read(target) else { return false }
            if entry.identity.isDirectory {
                guard identity.isDirectory, let metadata = try? ArchiveMetadata.read(entry.url), let copied = try? ArchiveMetadata.read(target), metadata.matchesCopy(copied) else { return false }
            } else if entry.identity.isLink {
                guard let link = try? ArchivedLink(entry: entry, root: inventory.root, included: included), identity.isLink, (try? fm.destinationOfSymbolicLink(atPath: target.path)) == link.target else { return false }
            } else {
                guard identity.isRegular, identity.size == entry.bytes, let metadata = try? ArchiveMetadata.read(entry.url), let copied = try? ArchiveMetadata.read(target), metadata.matchesCopy(copied),
                      (try? guardrail.validateChild(target)) != nil,
                      fm.contentsEqual(atPath: entry.url.path, andPath: target.path) else { return false }
            }
        }
        return (try? inventory.validateUnchanged(excluding: excludedRootFolders)) != nil
    }

    nonisolated func itemsAreEquivalent(from sourceURL: URL, to destinationURL: URL,
                                       excludedRootFolders: [String] = []) -> Bool {
        guard let a = try? BackupInventory.read(at: sourceURL, excluding: excludedRootFolders),
              let b = try? BackupInventory.read(at: destinationURL, excluding: excludedRootFolders),
              Set(a.entries.map(\.path)) == Set(b.entries.map(\.path)) else { return false }
        return destinationContainsVerifiedCopy(from: sourceURL, to: destinationURL, excludedRootFolders: excludedRootFolders)
    }

    func measuredSize(at url: URL) async throws -> Int64 {
        try await BackupTransferGate.shared.acquire()
        do {
            let size = try BackupInventory.read(at: url, excluding: [], gentle: true).bytes
            await BackupTransferGate.shared.release()
            return size
        } catch {
            await BackupTransferGate.shared.release()
            throw error
        }
    }

    func scanForProjects(at sourceURL: URL, format: ProjectNamingFormat) throws -> (projects: [VideoProject], omitted: Int, issues: [String]) {
        let fm = FileManager.default
        let contents = try fm.contentsOfDirectory(at: sourceURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var projects: [VideoProject] = []
        var omitted = 0
        var issues: [String] = []
        for item in contents {
            try Task.checkCancellation()
            guard let id = try? BackupFileIdentity.read(item) else { issues.append("Inaccessible : " + item.lastPathComponent); continue }
            guard id.isDirectory else { continue }
            let components = item.lastPathComponent.components(separatedBy: format.separator)
            guard components.count >= 2 else { omitted += 1; continue }
            let client: String
            let name: String
            switch format {
            case .client_project, .clientDashProject:
                client = components[0].trimmingCharacters(in: .whitespaces)
                name = components.dropFirst().joined(separator: format.separator).trimmingCharacters(in: .whitespaces)
            case .project_client, .projectDashClient:
                client = components.last!.trimmingCharacters(in: .whitespaces)
                name = components.dropLast().joined(separator: format.separator).trimmingCharacters(in: .whitespaces)
            }
            guard !client.isEmpty, !name.isEmpty, client != ".", client != "..", name != ".", name != ".." else { omitted += 1; continue }
            projects.append(VideoProject(url: item, clientName: client, projectName: name, totalSize: nil, isSelected: true))
        }
        return (projects, omitted, issues)
    }
}
