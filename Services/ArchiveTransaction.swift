import Foundation
import CryptoKit
import Darwin

/// Metadata lives beside the archive, so files added by the application never
/// become media in a restored project. The lock serializes independent processes.
final class ArchiveTransaction {
    private struct Intent: Codable {
        let generation: UUID
        let oldInode: UInt64?
        let newInode: UInt64?
        var stagingInode: UInt64? = nil
        let unchanged: Bool
    }
    let destination: URL
    let state: URL
    let generation = UUID()
    private let parentHandle: FileHandle
    private let stateHandle: FileHandle
    private let lock: FileHandle
    private let fm = FileManager.default
    private var publishing = false
    private var ownsStage = false
    private var stageInode: UInt64?
    var staging: URL { sibling("staging", generation) }
    var manifest: URL { state.appendingPathComponent("manifest.json") }
    private var journal: URL { state.appendingPathComponent("transaction.json") }
    private var pending: URL { state.appendingPathComponent("pending.json") }

    static func stateURL(for destination: URL) -> URL {
        let key = destination.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        let digest = SHA256.hash(data: Data(key.utf8)).hexString
        return destination.deletingLastPathComponent().appendingPathComponent(".BackupVideo-" + String(digest.prefix(24)))
    }

    init(_ destination: URL, readOnly: Bool = false) throws {
        self.destination = destination
        state = Self.stateURL(for: destination)
        let parent = destination.deletingLastPathComponent()
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw BackupEngineError.unavailable(parent) }
        parentHandle = FileHandle(fileDescriptor: parentFD, closeOnDealloc: true)
        let created = !readOnly && mkdirat(parentFD, state.lastPathComponent, 0o700) == 0
        if !created && !readOnly && errno != EEXIST { throw BackupEngineError.unavailable(state) }
        let stateFD = openat(parentFD, state.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stateFD >= 0 else { throw BackupEngineError.unsupported(state) }
        stateHandle = FileHandle(fileDescriptor: stateFD, closeOnDealloc: true)
        let fd = openat(stateFD, "lock", (readOnly ? O_RDONLY : O_CREAT | O_RDWR) | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BackupEngineError.unavailable(state) }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, (readOnly ? LOCK_SH : LOCK_EX) | LOCK_NB) == 0 else { throw BackupIssue("Archive occupée ou verrou indisponible : \(destination.path)") }
        let owner = state.appendingPathComponent("owner.json")
        let name = destination.lastPathComponent.precomposedStringWithCanonicalMapping
        if created {
            try write(name, at: owner)
        } else {
            guard let identity = try? BackupFileIdentity.read(owner), identity.isRegular,
                  let saved = try? JSONDecoder().decode(String.self, from: Data(contentsOf: owner)), saved == name else {
                throw BackupIssue("Le dossier de suivi appartient à une autre archive ou reste incomplet : " + state.path)
            }
        }
        if readOnly {
            guard try inode(journal) == nil else { throw BackupIssue("Publication interrompue. Relancer la sauvegarde vers cette destination pour récupérer la dernière génération.") }
        } else { try recover() }
    }

    private func validateBindings() throws {
        for (url, handle) in [(destination.deletingLastPathComponent(), parentHandle), (state, stateHandle)] {
            var value = stat()
            let current = try BackupFileIdentity.read(url)
            guard fstat(handle.fileDescriptor, &value) == 0, current.isDirectory,
                  current.device == value.st_dev, current.inode == value.st_ino else { throw BackupEngineError.unavailable(url) }
        }
    }

    private func sibling(_ role: String, _ id: UUID) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".backupvideo-\(role)-\(id.uuidString)")
    }
    private func inode(_ url: URL) throws -> UInt64? {
        do { return try BackupFileIdentity.read(url).inode }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return nil }
    }
    private func write<T: Encodable>(_ value: T, at url: URL) throws {
        try validateBindings()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.synchronize()
        try Self.syncDirectory(state)
    }
    static func syncDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BackupEngineError.unavailable(url) }
        defer { close(fd) }
        if fsync(fd) != 0 && errno != EINVAL && errno != ENOTSUP { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
    func begin() throws {
        guard try inode(staging) == nil else { throw BackupEngineError.unsupported(staging) }
        try write(Intent(generation: generation, oldInode: try inode(destination), newInode: nil, unchanged: false), at: journal)
        ownsStage = true
    }
    func recordStage() throws {
        stageInode = try BackupFileIdentity.read(staging).inode
        try write(Intent(generation: generation, oldInode: try inode(destination), newInode: nil, stagingInode: stageInode, unchanged: false), at: journal)
    }
    private func discardOwned(_ url: URL, allowed: [UInt64?]) throws {
        try validateBindings()
        guard let current = try inode(url) else { return }
        guard allowed.compactMap({ $0 }).contains(current) else { throw BackupEngineError.recoveryRequired(url) }
        try fm.removeItem(at: url)
    }
    func abortPreparation() {
        guard ownsStage, !publishing else { return }
        do { try discardOwned(staging, allowed: [stageInode]); try discard(pending); try discard(journal) }
        catch { /* The journal remains for recovery. */ }
    }
    private func discard(_ url: URL) throws {
        try validateBindings()
        if try inode(url) != nil { try fm.removeItem(at: url) }
    }
    private func installReceipt() throws {
        if try inode(pending) != nil {
            guard renameat(stateHandle.fileDescriptor, pending.lastPathComponent, stateHandle.fileDescriptor, manifest.lastPathComponent) == 0 else { throw BackupEngineError.unavailable(manifest) }
        }
        try Self.syncDirectory(state)
    }

    func publish(_ receipt: ArchiveReceipt, unchanged: Bool, expected: BackupFileIdentity?) throws {
        let observed = try DestinationExpectation.capture(destination)
        try observed.validate(expected)
        let old = expected?.inode
        let staged = try inode(staging)
        guard unchanged ? old != nil : staged != nil else { throw BackupEngineError.unavailable(staging) }
        try write(receipt, at: pending)
        let intent = Intent(generation: generation, oldInode: old, newInode: unchanged ? old : staged, stagingInode: staged, unchanged: unchanged)
        try write(intent, at: journal)
        publishing = true
        if !unchanged {
            if old == nil {
                guard exclusiveMove(staging, destination) == 0 else { throw BackupEngineError.unavailable(destination) }
            } else if renameatx_np(parentHandle.fileDescriptor, staging.lastPathComponent, parentHandle.fileDescriptor, destination.lastPathComponent, UInt32(RENAME_SWAP)) != 0 {
                guard [ENOTSUP, EOPNOTSUPP, EINVAL, ENOSYS].contains(errno) else { throw BackupEngineError.unavailable(destination) }
                let previous = sibling("previous", generation)
                guard try inode(previous) == nil, exclusiveMove(destination, previous) == 0 else { throw BackupEngineError.unavailable(previous) }
                try Self.syncDirectory(destination.deletingLastPathComponent())
                if exclusiveMove(staging, destination) != 0 {
                    guard exclusiveMove(previous, destination) == 0 else { throw BackupEngineError.recoveryRequired(previous) }
                    throw BackupEngineError.unavailable(destination)
                }
            }
        }
        try finish(intent)
    }

    private func exclusiveMove(_ source: URL, _ target: URL) -> Int32 {
        renameatx_np(parentHandle.fileDescriptor, source.lastPathComponent, parentHandle.fileDescriptor, target.lastPathComponent, UInt32(RENAME_EXCL))
    }

    private func finish(_ intent: Intent) throws {
        try validateBindings()
        try Self.syncDirectory(destination.deletingLastPathComponent())
        try installReceipt()
        let installed = try JSONDecoder().decode(ArchiveReceipt.self, from: Data(contentsOf: manifest))
        guard installed.generation == intent.generation else { throw BackupEngineError.recoveryRequired(state) }
        try discardOwned(sibling("staging", intent.generation), allowed: [intent.oldInode, intent.stagingInode])
        try discardOwned(sibling("previous", intent.generation), allowed: [intent.oldInode])
        try discard(journal)
        try Self.syncDirectory(state)
        ownsStage = false
    }

    private func recover() throws {
        guard try inode(journal) != nil else { return }
        guard let intent = try? JSONDecoder().decode(Intent.self, from: Data(contentsOf: journal)) else { throw BackupEngineError.recoveryRequired(state) }
        let stage = sibling("staging", intent.generation)
        let previous = sibling("previous", intent.generation)
        let current = try inode(destination)
        if let new = intent.newInode, current == new {
            try finish(intent)
            return
        }
        if current == nil, let old = intent.oldInode, try inode(previous) == old {
            guard exclusiveMove(previous, destination) == 0 else { throw BackupEngineError.recoveryRequired(previous) }
            try Self.syncDirectory(destination.deletingLastPathComponent())
        } else if current != intent.oldInode {
            throw BackupEngineError.recoveryRequired(state)
        }
        // Only remove our uncommitted private staging after identifying the old generation.
        try discardOwned(stage, allowed: [intent.stagingInode, intent.newInode])
        try discard(pending)
        try discard(journal)
    }

    func loadReceipt() throws -> ArchiveReceipt {
        try validateBindings()
        guard try BackupFileIdentity.read(manifest).isRegular else { throw BackupEngineError.unsupported(manifest) }
        return try JSONDecoder().decode(ArchiveReceipt.self, from: Data(contentsOf: manifest))
    }
}
