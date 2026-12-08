import Foundation
import CryptoKit
import Darwin

struct BackupIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}

struct ArchivedLink {
    let target: String
    let independent: Bool

    init(entry: BackupEntry, root: URL, included: Set<String>) throws {
        guard let raw = entry.linkTarget else { throw BackupEngineError.unsupported(entry.url) }
        let pointed = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : entry.url.deletingLastPathComponent().appendingPathComponent(raw)
        guard let pointer = realpath(pointed.path, nil) else {
            target = raw
            independent = false
            return
        }
        defer { free(pointer) }
        let actual = URL(fileURLWithPath: String(cString: pointer)).pathComponents
        let base = root.pathComponents
        guard actual.starts(with: base) else {
            target = raw
            independent = false
            return
        }
        let relative = Array(actual.dropFirst(base.count))
        guard relative.isEmpty || included.contains(relative.joined(separator: "/")) else {
            target = raw
            independent = false
            return
        }
        // Resolve the entire chain on the source and express it inside the archive.
        let parent = entry.path.split(separator: "/").dropLast().map(String.init)
        let common = zip(parent, relative).prefix { $0.0 == $0.1 }.count
        let parts = Array(repeating: "..", count: parent.count - common) + relative.dropFirst(common)
        target = parts.isEmpty ? "." : parts.joined(separator: "/")
        independent = true
    }
}

/// Fingerprint the macOS metadata promised by the receipt. Read resource forks in
/// chunks. An unreadable or unrepresentable attribute never qualifies for cleanup.
struct ArchiveMetadata: Codable, Equatable, Sendable {
    let mode: UInt16
    let owner: UInt32
    let group: UInt32
    let modifiedSeconds: Int64?
    let modifiedNanos: Int64?
    let flags: UInt32
    let acl: String
    var attributes: [String: String]

    static func read(_ url: URL, rate: Int64? = nil) throws -> Self {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let options = XATTR_NOFOLLOW
        let length = listxattr(url.path, nil, 0, options)
        guard length >= 0 else { throw BackupIssue("Lecture des attributs impossible pour \(url.path)") }
        var names = [CChar](repeating: 0, count: length)
        if length > 0, listxattr(url.path, &names, length, options) != length { throw BackupEngineError.sourceChanged(url) }
        var values: [String: String] = [:]
        for bytes in names.split(separator: 0) {
            let name = String(decoding: bytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // The OS assigns provenance independently to the destination.
            if name == "com.apple.provenance" { continue }
            let size = getxattr(url.path, name, nil, 0, 0, options)
            guard size >= 0 else { throw BackupEngineError.sourceChanged(url) }
            var digest = SHA256()
            if name == "com.apple.ResourceFork", size > 0 {
                var offset = 0
                var chunk = Data(count: min(size, 1_048_576))
                while offset < size {
                    try Task.checkCancellation()
                    let amount = min(chunk.count, size - offset)
                    guard let position = UInt32(exactly: offset) else { throw BackupIssue("Fourche de ressources hors limite sur " + url.path) }
                    let read = chunk.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, amount, position, options) }
                    guard read == amount else { throw BackupEngineError.sourceChanged(url) }
                    digest.update(data: chunk.prefix(read))
                    if let rate, rate > 0 { Thread.sleep(forTimeInterval: Double(read) / Double(rate)) }
                    offset += read
                }
            } else if size > 0 {
                guard size <= 16 * 1_048_576 else { throw BackupIssue("Attribut trop grand à contrôler sur \(url.path)") }
                var data = Data(count: size)
                let count = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, options) }
                guard count == size else { throw BackupEngineError.sourceChanged(url) }
                digest.update(data: data)
            }
            values[name] = digest.finalize().hexString
        }
        var aclText = ""
        if let acl = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) {
            defer { acl_free(UnsafeMutableRawPointer(acl)) }
            var length = 0
            guard let text = acl_to_text(acl, &length) else { throw BackupIssue("ACL illisible sur \(url.path)") }
            defer { acl_free(text) }
            aclText = String(cString: text)
        } else if errno != ENOENT && errno != ENOTSUP {
            throw BackupIssue("ACL inaccessible sur \(url.path)")
        }
        return Self(mode: st.st_mode & 0o7777, owner: st.st_uid, group: st.st_gid,
                    modifiedSeconds: (st.st_mode & S_IFMT) == S_IFLNK ? nil : Int64(st.st_mtimespec.tv_sec),
                    modifiedNanos: (st.st_mode & S_IFMT) == S_IFLNK ? nil : Int64(st.st_mtimespec.tv_nsec),
                    flags: st.st_flags & ~UInt32(UF_COMPRESSED), acl: aclText, attributes: values)
    }
}

struct ArchiveReceipt: Codable {
    struct Item: Codable {
        let path: String
        let kind: String
        let bytes: Int64
        let sha256: String?
        let link: String?
        let metadata: ArchiveMetadata
        var internalLink: Bool? = nil
    }
    let format: Int
    let generation: UUID
    let date: Date
    let archiveName: String
    let exclusions: [String]
    var reservations: Int
    let items: [Item]
    // Audit-only observation. The portable manifest remains at format 1.
    var accessGrantObserved = false
    private enum CodingKeys: String, CodingKey {
        case format, generation, date, archiveName, exclusions, reservations, items
    }

    /// Audit from the destination alone, including zero-byte files and empty folders.
    @discardableResult
    func verify(at folder: URL, sourceInventory: BackupInventory? = nil, checkPause: @escaping @Sendable () async throws -> Void = {},
                reportAddedAccessGrants: Bool = false, rate: Int64? = nil, status: @escaping @Sendable (BackupTransferStatus) -> Void = { _ in }) async throws -> Int {
        guard format == 1, !items.isEmpty, Set(items.map(\.path)).count == items.count,
              items.contains(where: { $0.path.isEmpty }) else { throw BackupIssue("Manifeste invalide.") }
        let base = BackupPaths.canonicalURL(folder.deletingLastPathComponent()).appendingPathComponent(folder.lastPathComponent)
        let rootID = try BackupFileIdentity.read(base)
        guard !rootID.isLink else { throw BackupEngineError.unsupported(base) }
        let sourceEntries = Dictionary(uniqueKeysWithValues: (sourceInventory?.entries ?? []).map { ($0.path, $0) })
        let included = Set(sourceEntries.keys)
        if let sourceInventory {
            var paths = included
            if sourceInventory.identity.isDirectory { paths.insert("") }
            guard paths == Set(items.map(\.path)) else { throw BackupEngineError.sourceChanged(folder) }
        }
        var last = -Double.infinity
        var observed: [(URL, BackupFileIdentity)] = []
        var addedAccessGrants = 0
        for item in items {
            try Task.checkCancellation()
            try await checkPause()
            if !item.path.isEmpty { try BackupInventory.validateRelativePath(item.path) }
            let target = item.path.isEmpty ? base : base.appendingPathComponent(item.path)
            var parent = base
            for part in item.path.split(separator: "/").dropLast() {
                parent.appendPathComponent(String(part))
                guard try BackupFileIdentity.read(parent).isDirectory else { throw BackupEngineError.unsupported(parent) }
            }
            let id = try BackupFileIdentity.read(target)
            switch item.kind {
            case "directory":
                guard id.isDirectory else { throw BackupEngineError.verificationFailed(target) }
            case "link":
                let linkTarget: String
                if let sourceInventory, let entry = sourceEntries[item.path] {
                    let archived = try ArchivedLink(entry: entry, root: sourceInventory.root, included: included)
                    guard archived.independent else { throw BackupEngineError.verificationFailed(target) }
                    linkTarget = archived.target
                } else { linkTarget = try FileManager.default.destinationOfSymbolicLink(atPath: target.path) }
                guard id.isLink, linkTarget == item.link else {
                    throw BackupEngineError.verificationFailed(target)
                }
                if item.internalLink == true || reservations == 0 {
                    guard let resolved = realpath(target.path, nil) else { throw BackupEngineError.verificationFailed(target) }
                    defer { free(resolved) }
                    guard URL(fileURLWithPath: String(cString: resolved)).pathComponents.starts(with: base.pathComponents) else { throw BackupEngineError.verificationFailed(target) }
                }
            case "file":
                guard id.isRegular, id.size == item.bytes else { throw BackupEngineError.verificationFailed(target) }
                let fd = open(target.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw BackupEngineError.unavailable(target) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                var digest = SHA256()
                var count: Int64 = 0
                while let data = try handle.read(upToCount: 4 * 1_048_576), !data.isEmpty {
                    try Task.checkCancellation()
                    try await checkPause()
                    digest.update(data: data)
                    count += Int64(data.count)
                    if let rate, rate > 0 { try await Task.sleep(nanoseconds: UInt64(Double(data.count) / Double(rate) * 1e9)) }
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - last >= 0.25 {
                        status(.init(phase: .verifying, fileName: item.path, processedBytes: count, totalBytes: item.bytes))
                        last = now
                    }
                }
                guard count == item.bytes, digest.finalize().hexString == item.sha256 else { throw BackupEngineError.verificationFailed(target) }
            default: throw BackupIssue("Type inconnu dans le manifeste.")
            }
            var actualMetadata = try ArchiveMetadata.read(target, rate: rate)
            // An NSOpenPanel selection can add a local TCC grant to the selected root.
            // Report it during an independent audit. Cleanup always requires exact equality.
            if reportAddedAccessGrants, item.path.isEmpty, item.metadata.attributes["com.apple.macl"] == nil,
               actualMetadata.attributes.removeValue(forKey: "com.apple.macl") != nil {
                addedAccessGrants += 1
            }
            guard actualMetadata == item.metadata else { throw BackupEngineError.verificationFailed(target) }
            guard try BackupFileIdentity.read(target) == id else { throw BackupEngineError.verificationFailed(target) }
            observed.append((target, id))
        }
        for (target, id) in observed {
            try Task.checkCancellation()
            guard try BackupFileIdentity.read(target) == id else { throw BackupEngineError.verificationFailed(target) }
        }
        return addedAccessGrants
    }
}
