import Foundation
import CryptoKit
import Darwin

struct BackupTransferMetrics: Sendable {
    var sourceReadBytes: Int64 = 0
    var destinationReadBytes: Int64 = 0
    var writtenBytes: Int64 = 0
    var copiedFiles = 0
    var reusedFiles = 0
    var verificationBatches = 0
    var inventorySeconds = 0.0
    var readSeconds = 0.0
    var writeSeconds = 0.0
    var syncSeconds = 0.0
    var writtenFiles = 0
    var final = false
    var published = false
    var elapsedSeconds: Double = 0
}

/// One transfer worker, bounded buffers and bounded batches. There is no size-only
/// success path and no parallel readers competing on the source volume.
final class BackupTransferEngine {
    private struct PendingFile: Sendable {
        let entry: BackupEntry
        let destination: URL
        let digest: SHA256.Digest
        let handle: FileHandle
    }

    private struct CompletedFile: Sendable {
        let target: URL
        let identity: BackupFileIdentity
        let receipt: ArchiveReceipt.Item
        let warning: String?
        let syncSeconds: Double
    }

    private let checkPause: @Sendable () async throws -> Void
    private let status: @Sendable (BackupTransferStatus) -> Void
    private let progress: @Sendable (Int64, Int64) -> Void
    private let warning: @Sendable (String) -> Void
    private let metricsCallback: @Sendable (BackupTransferMetrics) -> Void
    private let ioBytesPerSecond: Int64?
    private var nextIOTime: Double = ProcessInfo.processInfo.systemUptime
    private var metrics = BackupTransferMetrics()
    private let started = ProcessInfo.processInfo.systemUptime
    private var lastSample = 0.0
    private var lastUpdate = Date.distantPast
    private var lastPhase: BackupTransferStatus.Phase?
    private var metadataWarnings = 0
    private var linkWarnings = 0
    private var pending: [PendingFile] = []
    private var pendingBytes: Int64 = 0
    private var verifiedTargets: [(URL, BackupFileIdentity)] = []
    private var completed: Int64 = 0
    private var total: Int64 = 0
    private var rereadContent = true
    private var completionWidth = 1
    private var lastSpaceCheck = Date.distantPast
    private let bufferBytes = 4 * 1_024 * 1_024
    private let batchBytes: Int64 = 128 * 1_024 * 1_024
    private let batchFiles = 128

    init(checkPause: @escaping @Sendable () async throws -> Void,
         status: @escaping @Sendable (BackupTransferStatus) -> Void,
         progress: @escaping @Sendable (Int64, Int64) -> Void,
         warning: @escaping @Sendable (String) -> Void,
         metrics: @escaping @Sendable (BackupTransferMetrics) -> Void,
         ioBytesPerSecond: Int64? = nil) {
        self.checkPause = checkPause; self.status = status; self.progress = progress
        self.warning = warning; metricsCallback = metrics
        self.ioBytesPerSecond = ioBytesPerSecond
    }

    private var preparationRoot: URL?
    private var destinationAtStart: DestinationExpectation?

    func retryExpectation(afterFailureAt url: URL) -> DestinationExpectation? {
        guard let preparationRoot, url.pathComponents.starts(with: preparationRoot.pathComponents) else { return nil }
        return destinationAtStart
    }

    func transfer(from source: URL, to destination: URL, merge: Bool, exclusions: [String],
                  expected: DestinationExpectation? = nil, reserveInPlace: Bool = false, rereadContent: Bool = true) async throws -> Bool {
        self.rereadContent = rereadContent
        let fm = FileManager.default
        status(.init(phase: .preparing, fileName: source.lastPathComponent, processedBytes: 0, totalBytes: 0))
        defer {
            metrics.final = true
            metrics.elapsedSeconds = ProcessInfo.processInfo.systemUptime - started
            metricsCallback(metrics)
        }
        try await checkpoint()
        let initialGuard = try BackupDestinationGuard(source: source, destination: destination)
        let inventoryStarted = ProcessInfo.processInfo.systemUptime
        let inventory = try BackupInventory.read(at: source, excluding: exclusions, gentle: ioBytesPerSecond != nil) { count, path in
            status(.init(phase: .preparing, fileName: "\(count) éléments · \(path)", processedBytes: 0, totalBytes: 0))
        }
        try initialGuard.validateNames(inventory)
        try initialGuard.validate()
        let parent = initialGuard.root.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard (!reserveInPlace || inventory.identity.isDirectory), !merge || (!reserveInPlace && rereadContent) else {
            throw BackupEngineError.unsupported(initialGuard.root)
        }
        let transaction = try ArchiveTransaction(initialGuard.root, reserveInPlace: reserveInPlace)
        // Recovery may have restored the old root. Pin it after acquiring the cross-process lock.
        let guardrail = try BackupDestinationGuard(source: source, destination: destination)
        let originalID = try identityIfPresent(guardrail.root)
        try expected?.validate(originalID)
        if reserveInPlace && originalID != nil { throw BackupEngineError.nameCollision(guardrail.root.path) }
        allowMetadataReservations = try reserveInPlace || BackupVolume.usesPortablePublication(at: parent)
        if !rereadContent, ioBytesPerSecond == nil,
           (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false {
            completionWidth = 4
        }
        let remoteMerge = merge && (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false
        let old = try existingInventory(at: guardrail.root, merge: merge, refreshRegularFiles: remoteMerge)
        if let old, old.identity.isDirectory != inventory.identity.isDirectory { throw BackupEngineError.unsupported(destination) }
        metrics.inventorySeconds = ProcessInfo.processInfo.systemUptime - inventoryStarted
        let staging = transaction.staging
        total = inventory.bytes
        progress(0, total)
        if merge {
            preparationRoot = staging
            destinationAtStart = originalID.map(DestinationExpectation.present) ?? .absent
        }
        try transaction.begin()
        defer {
            for file in pending { try? file.handle.close() }
            transaction.abortPreparation()
        }
        if !merge { try checkSpace(at: parent, bytes: total, force: true) }
        if inventory.identity.isDirectory {
            try transaction.reserveDirectory()
            try transaction.recordStage()
        }
        var receipts: [ArchiveReceipt.Item] = []
        var changed = old == nil
        var inherited = Set<String>()
        let included = Set(inventory.entries.map(\.path))
        if inventory.identity.isDirectory {
            receipts.append(try directoryReceipt(path: "", source: inventory.root))
            if let old, try !metadataMatches(inventory.root, old.root) { changed = true }
        }
        for entry in inventory.entries {
            try await checkpoint()
            try guardrail.validate()
            let target = entry.path.isEmpty ? staging : staging.appendingPathComponent(entry.path)
            let previous = entry.path.isEmpty ? guardrail.root : guardrail.root.appendingPathComponent(entry.path)
            if old != nil { try guardrail.validateChild(previous, allowLeafLink: entry.identity.isLink) }
            let existing = old == nil ? nil : try identityIfPresent(previous)
            if entry.identity.isDirectory {
                if let existing, !existing.isDirectory { throw BackupEngineError.unsupported(previous) }
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
                receipts.append(try directoryReceipt(path: entry.path, source: entry.url))
                if existing == nil { changed = true }
                else if try !metadataMatches(entry.url, previous) { changed = true }
                continue
            }
            if entry.identity.isLink {
                if let existing, !existing.isLink { throw BackupEngineError.unsupported(previous) }
                let link = try ArchivedLink(entry: entry, root: inventory.root, included: included)
                if !link.independent {
                    linkWarnings += 1
                    if linkWarnings <= 3 { warning("Lien externe, exclu ou absent : \(entry.path). La cible reste hors archive.") }
                }
                try fm.createSymbolicLink(atPath: target.path, withDestinationPath: link.target)
                if existing == nil { changed = true }
                else if try fm.destinationOfSymbolicLink(atPath: previous.path) != link.target { changed = true }
                try copyMetadata(from: entry.url, to: target)
                if existing != nil, try !metadataMatches(entry.url, previous) { changed = true }
                verifiedTargets.append((target, try BackupFileIdentity.read(target)))
                receipts.append(.init(path: entry.path, kind: "link", bytes: 0, sha256: nil, link: link.target, metadata: try ArchiveMetadata.read(target, rate: ioBytesPerSecond), internalLink: link.independent))
                continue
            }
            if let existing {
                guard existing.isRegular else { throw BackupEngineError.unsupported(previous) }
                guard existing.device != entry.identity.device || existing.inode != entry.identity.inode else {
                    throw BackupEngineError.sourceAlias(previous)
                }
                if existing.size == entry.bytes, try metadataMatches(entry.url, previous),
                   let digest = try await identical(entry, previous) {
                    inherited.insert(entry.path)
                    metrics.reusedFiles += 1
                    completed += entry.bytes
                    receipts.append(.init(path: entry.path, kind: "file", bytes: entry.bytes, sha256: digest, link: nil, metadata: try ArchiveMetadata.read(previous, rate: ioBytesPerSecond)))
                    publish(.comparing, entry: entry, bytes: entry.bytes)
                    continue
                }
            }
            changed = true
            try checkSpace(at: parent, bytes: entry.bytes, force: entry.bytes >= batchBytes)
            try await write(entry, to: target, onOpen: { if entry.path.isEmpty { try transaction.recordStage() } })
            if pending.count >= batchFiles || pendingBytes >= batchBytes { try await verifyBatch(guardrail: guardrail) }
        }
        try await verifyBatch(guardrail: guardrail)
        receipts += fileReceipts
        if changed, let old {
            // Complete the new generation without modifying any item in the old one.
            let preserve = old.entries.filter { inherited.contains($0.path) || !included.contains($0.path) }
            let receiptIndices = Dictionary(uniqueKeysWithValues: receipts.indices.map { (receipts[$0].path, $0) })
            for entry in preserve {
                try await checkpoint()
                let target = entry.path.isEmpty ? staging : staging.appendingPathComponent(entry.path)
                if entry.identity.isDirectory { try fm.createDirectory(at: target, withIntermediateDirectories: false) }
                else if let link = entry.linkTarget {
                    try fm.createSymbolicLink(atPath: target.path, withDestinationPath: link)
                    try copyMetadata(from: entry.url, to: target, strict: true)
                }
                else {
                    let reused = inherited.contains(entry.path)
                    try await preserveFile(entry, to: target, parent: parent, strictMetadata: !reused, remote: remoteMerge)
                    if reused, let index = receiptIndices[entry.path] {
                        receipts[index].metadata = try ArchiveMetadata.read(target, rate: ioBytesPerSecond)
                    }
                    verifiedTargets.append((target, try BackupFileIdentity.read(target)))
                }
            }
            for entry in preserve.reversed() where entry.identity.isDirectory {
                try copyMetadata(from: entry.url, to: staging.appendingPathComponent(entry.path), strict: true)
            }
        }
        if changed {
            for entry in inventory.entries.reversed() where entry.identity.isDirectory {
                let target = staging.appendingPathComponent(entry.path)
                try copyMetadata(from: entry.url, to: target)
                try ArchiveTransaction.syncDirectory(target)
            }
            if inventory.identity.isDirectory {
                try copyMetadata(from: inventory.root, to: staging)
                try ArchiveTransaction.syncDirectory(staging)
            }
        }
        status(.init(phase: .finalizing, fileName: source.lastPathComponent, processedBytes: total, totalBytes: total))
        try inventory.validateUnchanged(excluding: exclusions, gentle: ioBytesPerSecond != nil) { count, path in
            status(.init(phase: .finalizing, fileName: "Contrôle de la source · \(count) éléments examinés · \(path)", processedBytes: 0, totalBytes: 0))
        }
        if let old {
            let current = try BackupInventory.read(at: old.root, excluding: [], gentle: ioBytesPerSecond != nil, refreshRegularFiles: remoteMerge) { count, path in
                status(.init(phase: .finalizing, fileName: "Contrôle de la destination · \(count) éléments examinés · \(path)", processedBytes: 0, totalBytes: 0))
            }
            guard old.identity == current.identity, old.entries.count == current.entries.count else { throw BackupEngineError.sourceChanged(old.root) }
            for (prior, now) in zip(old.entries, current.entries) where prior != now {
                guard remoteMerge, changed, prior.path == now.path, !included.contains(now.path),
                      prior.identity.sameRegularFile(as: now.identity) else { throw BackupEngineError.sourceChanged(now.url) }
                let target = staging.appendingPathComponent(now.path)
                guard try await identical(now, target, allowListingTimeDrift: true) != nil else { throw BackupEngineError.verificationFailed(target) }
                if try !metadataMatches(now.url, target) { try copyMetadata(from: now.url, to: target, strict: true) }
                if let index = verifiedTargets.firstIndex(where: { $0.0 == target }) {
                    verifiedTargets[index].1 = try BackupFileIdentity.read(target)
                }
            }
        }
        try guardrail.validate()
        if !reserveInPlace {
            guard try identityIfPresent(guardrail.root) == originalID else { throw BackupEngineError.verificationFailed(destination) }
        }
        if !rereadContent {
            let copied = try BackupInventory.read(at: staging, excluding: [], gentle: ioBytesPerSecond != nil)
            let expected = Dictionary(uniqueKeysWithValues: verifiedTargets)
            let targets = inventory.identity.isDirectory ? copied.entries.map { ($0.url, $0.identity) } : [(copied.root, copied.identity)]
            guard copied.bytes == inventory.bytes, copied.entries.count == inventory.entries.count,
                  targets.allSatisfy({ $0.1.isDirectory || expected[$0.0] == $0.1 }) else {
                throw BackupEngineError.verificationFailed(destination)
            }
            let folders = Set(receipts.filter { $0.kind == "directory" }.map(\.path))
            let actualFolders = Set(copied.entries.filter { $0.identity.isDirectory }.map(\.path))
            guard folders.subtracting([""]) == actualFolders else { throw BackupEngineError.verificationFailed(destination) }
        } else {
            var lastCheck = -Double.infinity
            for (index, verified) in verifiedTargets.enumerated() {
                let (url, identity) = verified
                let time = ProcessInfo.processInfo.systemUptime
                if time - lastCheck >= 0.25 || index == verifiedTargets.count - 1 {
                    status(.init(phase: .finalizing, fileName: url.lastPathComponent, processedBytes: 0, totalBytes: 0,
                                 itemNumber: index + 1, itemCount: verifiedTargets.count))
                    lastCheck = time
                }
                guard try BackupFileIdentity.read(url) == identity else { throw BackupEngineError.verificationFailed(url) }
            }
        }
        // Record the actual destination metadata when a filesystem has reduced fidelity.
        let finalRoot = changed ? staging : guardrail.root
        for i in receipts.indices where receipts[i].kind == "directory" {
            let item = receipts[i]
            let target = item.path.isEmpty ? finalRoot : finalRoot.appendingPathComponent(item.path)
            receipts[i] = try directoryReceipt(path: item.path, source: target)
        }
        // SMB derives UF_HIDDEN from the name of the temporary root. The
        // manifest describes the published name, including intentionally hidden sources.
        if changed, !reserveInPlace, (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == false,
           let root = receipts.firstIndex(where: { $0.path.isEmpty }) {
            var sourceStat = stat()
            guard lstat(inventory.root.path, &sourceStat) == 0 else { throw posix(inventory.root) }
            let hidden = UInt32(UF_HIDDEN)
            let finalHidden = destination.lastPathComponent.hasPrefix(".") ? hidden : sourceStat.st_flags & hidden
            receipts[root].metadata.flags = (receipts[root].metadata.flags & ~hidden) | finalHidden
        }
        if metadataWarnings > 3 { warning("\(metadataWarnings) éléments avec métadonnées partielles.") }
        if linkWarnings > 3 { warning("\(linkWarnings) liens dépendent de cibles externes, exclues ou absentes.") }
        try await checkpoint()
        let receipt = ArchiveReceipt(format: 1, generation: transaction.generation, date: Date(), archiveName: destination.lastPathComponent,
                                     exclusions: exclusions, reservations: metadataWarnings + linkWarnings, items: receipts,
                                     contentReread: rereadContent)
        preparationRoot = nil
        try transaction.publish(receipt, unchanged: !changed, expected: originalID) { index, count, path in
            status(.init(phase: .finalizing, fileName: "Mise en place · " + (path.isEmpty ? destination.lastPathComponent : path), processedBytes: 0, totalBytes: 0, itemNumber: index, itemCount: count))
        }
        metrics.published = true
        status(.init(phase: .published, fileName: destination.lastPathComponent, processedBytes: total, totalBytes: total,
                     writtenFiles: metrics.writtenFiles, verifiedFiles: metrics.copiedFiles + metrics.reusedFiles, publishedFiles: metrics.copiedFiles + metrics.reusedFiles))
        progress(total, total)
        return true
    }

    private var fileReceipts: [ArchiveReceipt.Item] = []

    private func timed<T>(_ field: WritableKeyPath<BackupTransferMetrics, Double>, _ body: () throws -> T) rethrows -> T {
        let start = ProcessInfo.processInfo.systemUptime
        defer { metrics[keyPath: field] += ProcessInfo.processInfo.systemUptime - start }
        return try body()
    }

    private func directoryReceipt(path: String, source: URL) throws -> ArchiveReceipt.Item {
        .init(path: path, kind: "directory", bytes: 0, sha256: nil, link: nil, metadata: try ArchiveMetadata.read(source, rate: ioBytesPerSecond))
    }

    private func identityIfPresent(_ url: URL) throws -> BackupFileIdentity? {
        do { return try BackupFileIdentity.read(url) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return nil }
    }

    private func existingInventory(at url: URL, merge: Bool, refreshRegularFiles: Bool) throws -> BackupInventory? {
        guard merge, try identityIfPresent(url) != nil else { return nil }
        return try BackupInventory.read(at: url, excluding: [], gentle: ioBytesPerSecond != nil, refreshRegularFiles: refreshRegularFiles)
    }

    private func metadataMatches(_ source: URL, _ destination: URL) throws -> Bool {
        try ArchiveMetadata.read(source, rate: ioBytesPerSecond).matchesCopy(ArchiveMetadata.read(destination, rate: ioBytesPerSecond))
    }

    private func preserveFile(_ entry: BackupEntry, to target: URL, parent: URL, strictMetadata: Bool, remote: Bool) async throws {
        if clonefile(entry.url.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 {
            // A clone can inherit the staging directory’s group. Restore and check
            // the promised metadata before accepting the preserved file.
            if try !metadataMatches(entry.url, target) {
                try copyMetadata(from: entry.url, to: target, strict: strictMetadata)
            }
            return
        }
        guard [ENOTSUP, EXDEV, EINVAL, EPERM, ENOSYS].contains(errno) else { throw posix(target) }
        try checkSpace(at: parent, bytes: entry.bytes, force: true)
        let input = try openSource(entry, allowListingTimeDrift: remote)
        defer { try? input.close() }
        let fd = open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posix(target) }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? output.close() }
        let reading = try descriptorIdentity(input, url: entry.url)
        var written: Int64 = 0, checked: Int64 = 0
        var expected = SHA256(), actual = SHA256()
        while let data = try timed(\.readSeconds, { try input.read(upToCount: bufferBytes) }), !data.isEmpty {
            try await checkpoint()
            try timed(\.writeSeconds) { try output.write(contentsOf: data) }
            written += Int64(data.count)
            publish(.copying, entry: entry, bytes: written)
            expected.update(data: data)
            metrics.destinationReadBytes += Int64(data.count)
            metrics.writtenBytes += Int64(data.count)
            try await paceIO(Int64(data.count) * 2)
        }
        try timed(\.syncSeconds) { try output.synchronize() }
        try output.close()
        let reader = try FileHandle(forReadingFrom: target)
        defer { try? reader.close() }
        while let data = try timed(\.readSeconds, { try reader.read(upToCount: bufferBytes) }), !data.isEmpty {
            try await checkpoint()
            checked += Int64(data.count)
            publish(.verifying, entry: entry, bytes: checked)
            actual.update(data: data)
            metrics.destinationReadBytes += Int64(data.count)
            try await paceIO(Int64(data.count))
        }
        guard try descriptorIdentity(input, url: entry.url) == reading else { throw BackupEngineError.sourceChanged(entry.url) }
        guard actual.finalize() == expected.finalize() else { throw BackupEngineError.verificationFailed(target) }
        try copyMetadata(from: entry.url, to: target, strict: strictMetadata)
        try timed(\.syncSeconds) { try reader.synchronize() }
    }


    private func checkpoint() async throws {
        try Task.checkCancellation()
        try await checkPause()
    }

    private func openSource(_ entry: BackupEntry, allowListingTimeDrift: Bool = false) throws -> FileHandle {
        let descriptor = open(entry.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw posix(entry.url) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            let opened = try descriptorIdentity(handle, url: entry.url)
            guard opened == entry.identity || (allowListingTimeDrift && opened.sameRegularFile(as: entry.identity)) else {
                throw BackupEngineError.sourceChanged(entry.url)
            }
        } catch { try? handle.close(); throw error }
        return handle
    }

    private func validate(_ handle: FileHandle, _ entry: BackupEntry) throws {
        guard try descriptorIdentity(handle, url: entry.url) == entry.identity else { throw BackupEngineError.sourceChanged(entry.url) }
    }

    private func descriptorIdentity(_ handle: FileHandle, url: URL) throws -> BackupFileIdentity {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw posix(url) }
        return BackupFileIdentity(info)
    }

    private func write(_ entry: BackupEntry, to destination: URL, onOpen: () throws -> Void) async throws {
        let temporary = destination
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posix(temporary) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var queued = false
        defer {
            if !queued { try? output.close(); try? FileManager.default.removeItem(at: temporary) }
        }
        try onOpen()
        var digest = SHA256()
        var bytes: Int64 = 0
        if entry.bytes > 0 {
            let input = try openSource(entry)
            defer { try? input.close() }
            while let data = try timed(\.readSeconds, { try input.read(upToCount: bufferBytes) }), !data.isEmpty {
                try await checkpoint()
                digest.update(data: data)
                try timed(\.writeSeconds) { try output.write(contentsOf: data) }
                bytes += Int64(data.count)
                metrics.sourceReadBytes += Int64(data.count)
                metrics.writtenBytes += Int64(data.count)
                try await paceIO(Int64(data.count) * 2)
                publish(.copying, entry: entry, bytes: bytes, provisional: bytes)
            }
            guard bytes == entry.bytes else { throw BackupEngineError.sourceChanged(entry.url) }
            try validate(input, entry)
        } else {
            guard try BackupFileIdentity.read(entry.url) == entry.identity else { throw BackupEngineError.sourceChanged(entry.url) }
        }
        pending.append(PendingFile(entry: entry, destination: destination,
                                   digest: digest.finalize(), handle: output))
        metrics.writtenFiles += 1
        pendingBytes += bytes
        queued = true
        // Count only validated bytes as complete; verification progress is separate.
    }

    private func verifyBatch(guardrail: BackupDestinationGuard) async throws {
        guard !pending.isEmpty else { return }
        try await checkpoint()
        try guardrail.validate()
        metrics.verificationBatches += 1
        if !rereadContent {
            try await finishSimpleBatch(guardrail)
            pending.removeAll(keepingCapacity: true)
            pendingBytes = 0
            if completed < total { progress(completed, total) }
            return
        }
        // All writes in the batch precede the durability checks and sequential reads.
        // Keep fsync: especially important for delayed SMB writes. No F_FULLFSYNC,
        // global sync or cache disabling on the user's working volume.
        for file in pending {
            try await checkpoint()
            try timed(\.syncSeconds) { try file.handle.synchronize() }
            try file.handle.close()
        }
        for file in pending {
            try await checkpoint()
            try guardrail.validate()
            try await rereadAndSynchronize(file)
            guard try BackupFileIdentity.read(file.entry.url) == file.entry.identity else {
                throw BackupEngineError.sourceChanged(file.entry.url)
            }
            fileReceipts.append(.init(path: file.entry.path, kind: "file", bytes: file.entry.bytes, sha256: file.digest.hexString, link: nil, metadata: try ArchiveMetadata.read(file.destination, rate: ioBytesPerSecond)))
            let result = try BackupFileIdentity.read(file.destination)
            guard result.isRegular, result.size == file.entry.bytes else {
                throw BackupEngineError.verificationFailed(file.destination)
            }
            verifiedTargets.append((file.destination, result))
            completed += file.entry.bytes
            metrics.copiedFiles += 1
        }
        pending.removeAll(keepingCapacity: true)
        pendingBytes = 0
        if completed < total { progress(completed, total) }
    }

    private func finishSimpleBatch(_ guardrail: BackupDestinationGuard) async throws {
        let rate = ioBytesPerSecond
        let portable = allowMetadataReservations
        try await withThrowingTaskGroup(of: CompletedFile.self) { group in
            var remaining = pending.makeIterator()
            func submit() {
                guard let file = remaining.next() else { return }
                group.addTask { [checkPause] in
                    try await checkPause()
                    try Task.checkCancellation()
                    let start = ProcessInfo.processInfo.systemUptime
                    try file.handle.synchronize()
                    try file.handle.close()
                    let syncSeconds = ProcessInfo.processInfo.systemUptime - start
                    try guardrail.validate()
                    let (metadata, warning) = try Self.applyMetadata(from: file.entry.url, to: file.destination,
                                                                       portable: portable, rate: rate)
                    let identity = try BackupFileIdentity.read(file.destination)
                    guard identity.isRegular, identity.size == file.entry.bytes else {
                        throw BackupEngineError.verificationFailed(file.destination)
                    }
                    let receipt = ArchiveReceipt.Item(path: file.entry.path, kind: "file", bytes: file.entry.bytes,
                        sha256: file.digest.hexString, link: nil, metadata: try metadata ?? ArchiveMetadata.read(file.destination, rate: rate))
                    return CompletedFile(target: file.destination, identity: identity, receipt: receipt,
                                         warning: warning, syncSeconds: syncSeconds)
                }
            }
            for _ in 0..<completionWidth { submit() }
            for try await file in group {
                recordMetadataWarning(file.warning)
                verifiedTargets.append((file.target, file.identity))
                fileReceipts.append(file.receipt)
                completed += file.identity.size
                metrics.copiedFiles += 1
                metrics.syncSeconds += file.syncSeconds
                submit()
            }
        }
    }

    private func rereadAndSynchronize(_ file: PendingFile) async throws {
        if allowMetadataReservations { try copyMetadata(from: file.entry.url, to: file.destination) }
        let descriptor = open(file.destination.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw posix(file.destination) }
        let input = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? input.close() }
        var digest = SHA256()
        var bytes: Int64 = 0
        while let data = try timed(\.readSeconds, { try input.read(upToCount: bufferBytes) }), !data.isEmpty {
            try await checkpoint()
            digest.update(data: data)
            bytes += Int64(data.count)
            metrics.destinationReadBytes += Int64(data.count)
            try await paceIO(Int64(data.count))
            publish(.verifying, entry: file.entry, bytes: bytes)
        }
        guard bytes == file.entry.bytes, digest.finalize() == file.digest else {
            throw BackupEngineError.verificationFailed(file.destination)
        }
        if !allowMetadataReservations { try copyMetadata(from: file.entry.url, to: file.destination) }
        try timed(\.syncSeconds) { try input.synchronize() }
        try input.close()
    }

    private func identical(_ entry: BackupEntry, _ destination: URL, allowListingTimeDrift: Bool = false) async throws -> String? {
        let input = try openSource(entry, allowListingTimeDrift: allowListingTimeDrift)
        defer { try? input.close() }
        let descriptor = open(destination.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw posix(destination) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? output.close() }
        var digest = SHA256()
        let sourceBefore = try descriptorIdentity(input, url: entry.url)
        let before = try descriptorIdentity(output, url: destination)
        var bytes: Int64 = 0
        while true {
            try await checkpoint()
            let a = try timed(\.readSeconds) { try input.read(upToCount: bufferBytes) } ?? Data()
            let b = try timed(\.readSeconds) { try output.read(upToCount: bufferBytes) } ?? Data()
            metrics.sourceReadBytes += Int64(a.count)
            metrics.destinationReadBytes += Int64(b.count)
            try await paceIO(Int64(a.count + b.count))
            if a != b { return nil }
            digest.update(data: a)
            if a.isEmpty { break }
            bytes += Int64(a.count)
            publish(.comparing, entry: entry, bytes: bytes)
        }
        guard try descriptorIdentity(input, url: entry.url) == sourceBefore else { throw BackupEngineError.sourceChanged(entry.url) }
        guard before == (try descriptorIdentity(output, url: destination)),
              before.sameRegularFile(as: try BackupFileIdentity.read(destination)), bytes == entry.bytes else {
            throw BackupEngineError.verificationFailed(destination)
        }
        return digest.finalize().hexString
    }

    private func paceIO(_ bytes: Int64) async throws {
        guard let rate = ioBytesPerSecond, rate > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        nextIOTime = max(now, nextIOTime) + Double(bytes) / Double(rate)
        while ProcessInfo.processInfo.systemUptime < nextIOTime {
            try await checkpoint()
            let remaining = min(0.05, nextIOTime - ProcessInfo.processInfo.systemUptime)
            if remaining > 0 { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
        }
    }

    private func publish(_ phase: BackupTransferStatus.Phase, entry: BackupEntry, bytes: Int64, provisional: Int64 = 0) {
        let now = Date()
        let importantPhaseChange = phase != lastPhase && (lastPhase == nil || phase == .verifying || entry.bytes >= 8 * 1_048_576)
        guard importantPhaseChange || now.timeIntervalSince(lastUpdate) >= 0.2 else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        if uptime - lastSample >= 5 {
            metrics.elapsedSeconds = uptime - started
            metricsCallback(metrics)
            lastSample = uptime
        }
        lastUpdate = now
        lastPhase = phase
        status(.init(phase: phase, fileName: entry.path.isEmpty ? entry.url.lastPathComponent : entry.path,
                     processedBytes: bytes, totalBytes: entry.bytes, writtenFiles: metrics.writtenFiles, verifiedFiles: metrics.copiedFiles + metrics.reusedFiles))
        // Pending files are written but not yet committed; progress must not regress.
        if phase != .verifying {
            if completed + pendingBytes + provisional < total { progress(completed + pendingBytes + provisional, total) }
        }
    }

    private func checkSpace(at url: URL, bytes: Int64, force: Bool) throws {
        guard force || Date().timeIntervalSince(lastSpaceCheck) >= 2 else { return }
        lastSpaceCheck = Date()
        guard let free = (try? FileManager.default.attributesOfFileSystem(forPath: url.path))?[.systemFreeSize] as? NSNumber else { throw BackupIssue("Capacité disponible inconnue sur " + url.path) }
        let margin: Int64 = min(1_073_741_824, max(1_048_576, bytes / 100))
        let needed = bytes.addingReportingOverflow(margin)
        guard !needed.overflow, free.int64Value >= needed.partialValue else {
            throw BackupEngineError.insufficientSpace(url, needed.overflow ? Int64.max : needed.partialValue, free.int64Value)
        }
    }

    private var allowMetadataReservations = false

    private func copyMetadata(from source: URL, to destination: URL, strict: Bool = false) throws {
        let (_, note) = try Self.applyMetadata(from: source, to: destination, strict: strict,
                                               portable: allowMetadataReservations, rate: ioBytesPerSecond)
        recordMetadataWarning(note)
    }

    private func recordMetadataWarning(_ note: String?) {
        guard let note else { return }
        metadataWarnings += 1
        if metadataWarnings <= 3 { warning(note) }
    }

    private static func applyMetadata(from source: URL, to destination: URL, strict: Bool = false,
                                      portable: Bool, rate: Int64?) throws -> (ArchiveMetadata?, String?) {
        if copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW_SRC | COPYFILE_NOFOLLOW_DST)) == 0 {
            let result = try ArchiveMetadata.read(destination, rate: rate)
            let fields = try ArchiveMetadata.read(source, rate: rate).differences(from: result)
            if fields.isEmpty { return (result, nil) }
            let detail = fields.joined(separator: ", ") + " — " + destination.path
            if strict { throw BackupIssue("Métadonnées non conservées pendant la fusion : " + detail) }
            return (result, "Métadonnées différentes : " + detail)
        }
        // Unsupported ACL/xattrs on exFAT/SMB must not be silently claimed preserved.
        let error = errno
        if strict || ![ENOTSUP, EOPNOTSUPP, EINVAL, EPERM].contains(error) &&
            !(portable && error == EACCES) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error), userInfo: [NSFilePathErrorKey: destination.path,
                NSLocalizedDescriptionKey: "\(String(cString: strerror(error))) : \(destination.path)"])
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        if attributes[.type] as? FileAttributeType != .typeSymbolicLink, let modified = attributes[.modificationDate] {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path)
        }
        return (nil, "Métadonnées partiellement prises en charge sur \(destination.path) (ACL et attributs étendus).")
    }

    private func posix(_ url: URL, code: Int32 = errno) -> Error {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path,
            NSLocalizedDescriptionKey: "\(String(cString: strerror(code))) : \(url.path)"])
    }
}
