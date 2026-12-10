import Foundation
import Darwin

enum BackupPaths {
    /// Foundation can abbreviate /private/tmp to /tmp while its enumerator returns
    /// the physical path. Use the filesystem's realpath for existing ancestors.
    static func canonicalURL(_ url: URL) -> URL {
        var current = url
        var suffix: [String] = []
        while true {
            if let resolved = realpath(current.path, nil) {
                defer { free(resolved) }
                var result = URL(fileURLWithPath: String(cString: resolved))
                for component in suffix.reversed() { result.appendPathComponent(component) }
                return result
            }
            let parent = current.deletingLastPathComponent()
            if parent == current { return url.standardizedFileURL }
            suffix.append(current.lastPathComponent)
            current = parent
        }
    }
}

enum BackupEngineError: LocalizedError {
    case invalidPath(String)
    case sourceChanged(URL)
    case metadataMismatch(URL)
    case verificationFailed(URL)
    case unavailable(URL)
    case unsupported(URL)
    case sourceAlias(URL)
    case overlappingPaths
    case nameCollision(String)
    case insufficientSpace(URL, Int64, Int64)
    case recoveryRequired(URL)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path): return "Chemin relatif non autorisé : \(path)"
        case .sourceChanged(let url): return "La source a été modifiée pendant la sauvegarde : \(url.path). Fermez les applications qui la modifient et relancez."
        case .metadataMismatch(let url): return "Les métadonnées diffèrent du reçu sur " + url.path
        case .verificationFailed(let url): return "La vérification du contenu a échoué : \(url.path)"
        case .unavailable(let url): return "Le disque ou le dossier est devenu inaccessible : \(url.path)"
        case .unsupported(let url): return "Type de fichier incompatible ou lien dans la destination : \(url.path)"
        case .sourceAlias(let url): return "La destination pointe vers le même fichier physique que la source : \(url.path). Choisissez Remplacer pour créer une copie indépendante."
        case .overlappingPaths: return "La source et la destination ne doivent être ni identiques ni imbriquées."
        case .nameCollision(let path): return "Deux noms de fichiers ne peuvent pas être distingués sur la destination : \(path)"
        case .insufficientSpace(let url, let required, let available): return "Espace insuffisant sur \(url.path) : \(required) octets nécessaires, \(available) disponibles."
        case .recoveryRequired(let url): return "L’ancienne sauvegarde est conservée ici : \(url.path). Aucun original n’a été supprimé."
        }
    }
}

enum DestinationExpectation: Sendable {
    case absent
    case present(BackupFileIdentity)

    static func capture(_ url: URL) throws -> Self {
        do { return .present(try BackupFileIdentity.read(url)) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return .absent }
    }

    func validate(_ actual: BackupFileIdentity?) throws {
        switch (self, actual) {
        case (.absent, nil): return
        case (.present(let approved), .some(let current)) where approved == current: return
        default: throw BackupIssue("La destination a changé depuis la sélection. Relancer pour examiner la version présente.")
        }
    }
}

/// lstat never follows a link. ctime catches changes even when mtime is restored.
struct BackupFileIdentity: Sendable, Hashable {
    let device: Int32
    let inode: UInt64
    let mode: UInt16
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanos: Int64
    let changedSeconds: Int64
    let changedNanos: Int64

    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
        mode = value.st_mode
        size = value.st_size
        modifiedSeconds = Int64(value.st_mtimespec.tv_sec)
        modifiedNanos = Int64(value.st_mtimespec.tv_nsec)
        changedSeconds = Int64(value.st_ctimespec.tv_sec)
        changedNanos = Int64(value.st_ctimespec.tv_nsec)
    }

    static func read(_ url: URL) throws -> Self {
        var value = stat()
        guard lstat(url.path, &value) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        return Self(value)
    }

    func sameRegularFile(as other: Self) -> Bool {
        isRegular && other.isRegular && device == other.device && inode == other.inode && size == other.size && mode == other.mode
    }

    /// On SMB a directory listing can still contain the timestamp from before
    /// close. Opening the existing file gets the server's current attributes.
    func refreshedRegularFile(at url: URL) throws -> Self {
        guard isRegular else { return self }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let latest = Self(st)
        guard latest.isRegular, latest.device == device, latest.inode == inode else { throw BackupEngineError.sourceChanged(url) }
        return latest
    }

    var isDirectory: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFDIR) }
    var isRegular: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFREG) }
    var isLink: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFLNK) }
}

struct BackupEntry: Sendable, Hashable {
    let url: URL
    let path: String
    let identity: BackupFileIdentity
    let linkTarget: String?
    var bytes: Int64 { identity.isRegular ? identity.size : 0 }
}

struct BackupInventory: Sendable {
    let root: URL
    let identity: BackupFileIdentity
    let entries: [BackupEntry]
    let bytes: Int64

    static func validateRelativePath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw BackupEngineError.invalidPath(path)
        }
    }

    static func read(at suppliedURL: URL, excluding exclusions: [String], gentle: Bool = false, refreshRegularFiles: Bool = false, onEntry: (Int, String) -> Void = { _, _ in }) throws -> Self {
        try exclusions.forEach(validateRelativePath)
        // Resolve the selected root only; links INSIDE it are inventoried, not traversed.
        let root = BackupPaths.canonicalURL(suppliedURL)
        var rootIdentity = try BackupFileIdentity.read(root)
        if refreshRegularFiles { rootIdentity = try rootIdentity.refreshedRegularFile(at: root) }
        guard rootIdentity.isDirectory || rootIdentity.isRegular else { throw BackupEngineError.unsupported(root) }
        if rootIdentity.isRegular {
            return Self(root: root, identity: rootIdentity,
                        entries: [BackupEntry(url: root, path: "", identity: rootIdentity, linkTarget: nil)], bytes: rootIdentity.size)
        }
        var traversalError: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                options: [], errorHandler: { _, error in traversalError = error; return false }) else {
            throw BackupEngineError.unavailable(root)
        }
        var entries: [BackupEntry] = []
        var bytes: Int64 = 0
        let rootComponents = root.pathComponents
        var visited = 0
        var lastNotification = Date.distantPast
        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let components = url.pathComponents
            guard components.starts(with: rootComponents) else { throw BackupEngineError.invalidPath("\(url.path) (racine : \(root.path))") }
            let path = components.dropFirst(rootComponents.count).joined(separator: "/")
            visited += 1
            if gentle && visited.isMultiple(of: 128) { Thread.sleep(forTimeInterval: 0.004) }
            if Date().timeIntervalSince(lastNotification) >= 0.2 {
                onEntry(visited, path)
                lastNotification = Date()
            }
            try validateRelativePath(path)
            var identity = try BackupFileIdentity.read(url)
            if exclusions.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                if identity.isDirectory { enumerator.skipDescendants() }
                continue
            }
            guard identity.isDirectory || identity.isRegular || identity.isLink else {
                throw BackupEngineError.unsupported(url)
            }
            if refreshRegularFiles { identity = try identity.refreshedRegularFile(at: url) }
            let target = identity.isLink ? try FileManager.default.destinationOfSymbolicLink(atPath: url.path) : nil
            if identity.isLink { enumerator.skipDescendants() }
            let entry = BackupEntry(url: url, path: path, identity: identity, linkTarget: target)
            entries.append(entry)
            let sum = bytes.addingReportingOverflow(entry.bytes)
            guard !sum.overflow else { throw BackupEngineError.unsupported(root) }
            bytes = sum.partialValue
        }
        if let traversalError { throw traversalError }
        entries.sort { $0.path < $1.path }
        return Self(root: root, identity: rootIdentity, entries: entries, bytes: bytes)
    }

    func validateUnchanged(excluding exclusions: [String], gentle: Bool = false, refreshRegularFiles: Bool = false, onEntry: (Int, String) -> Void = { _, _ in }) throws {
        let current = try Self.read(at: root, excluding: exclusions, gentle: gentle, refreshRegularFiles: refreshRegularFiles, onEntry: onEntry)
        guard identity == current.identity, entries == current.entries else { throw BackupEngineError.sourceChanged(root) }
    }
}

/// Pins an existing ancestor before creating anything, so an unplugged /Volumes
/// destination cannot silently become a directory on the startup disk.
struct BackupDestinationGuard: Sendable {
    let root: URL
    let anchor: URL
    let identity: BackupFileIdentity

    init(source: URL, destination: URL) throws {
        let supplied = destination.standardizedFileURL
        if let identity = try? BackupFileIdentity.read(supplied), identity.isLink {
            throw BackupEngineError.unsupported(supplied)
        }
        root = BackupPaths.canonicalURL(supplied)
        let source = BackupPaths.canonicalURL(source)
        let a = source.path.precomposedStringWithCanonicalMapping.lowercased()
        let b = root.path.precomposedStringWithCanonicalMapping.lowercased()
        guard a != "/", b != "/", a != b, !b.hasPrefix(a + "/"), !a.hasPrefix(b + "/") else {
            throw BackupEngineError.overlappingPaths
        }
        let parts = supplied.pathComponents
        if parts.count > 2, parts[1] == "Volumes" {
            let volume = URL(fileURLWithPath: "/Volumes/" + parts[2], isDirectory: true)
            let values = try volume.resourceValues(forKeys: [.isVolumeKey])
            guard values.isVolume == true else { throw BackupEngineError.unavailable(volume) }
        }
        var existing = root
        if let value = try? BackupFileIdentity.read(existing), !value.isDirectory {
            existing = existing.deletingLastPathComponent()
        }
        while (try? BackupFileIdentity.read(existing)) == nil {
            let parent = existing.deletingLastPathComponent()
            guard parent != existing else { throw BackupEngineError.unavailable(root) }
            existing = parent
        }
        anchor = existing
        identity = try BackupFileIdentity.read(existing)
    }

    func validate() throws {
        let current = try BackupFileIdentity.read(anchor)
        guard current.device == identity.device, current.inode == identity.inode else { throw BackupEngineError.unavailable(anchor) }
        // Also detect a disk re-mounted behind a formerly missing descendant.
        var path = root
        while path != anchor {
            if let value = try? BackupFileIdentity.read(path) {
                guard !value.isLink, value.device == identity.device else { throw BackupEngineError.unsupported(path) }
            }
            path = path.deletingLastPathComponent()
        }
    }

    func validateChild(_ url: URL, allowLeafLink: Bool = false) throws {
        try validate()
        guard url == root || url.path.hasPrefix(root.path + "/") else { throw BackupEngineError.invalidPath(url.path) }
        var path = url
        while path != root {
            if let value = try? BackupFileIdentity.read(path), value.isLink,
               !(allowLeafLink && path == url) { throw BackupEngineError.unsupported(path) }
            path = path.deletingLastPathComponent()
        }
    }

    func validateNames(_ inventory: BackupInventory) throws {
        let values = try anchor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let caseSensitive = values.volumeSupportsCaseSensitiveNames == true
        var names = Set<String>()
        for entry in inventory.entries {
            let normalized = entry.path.precomposedStringWithCanonicalMapping
            let key = caseSensitive ? normalized : normalized.lowercased()
            guard names.insert(key).inserted else { throw BackupEngineError.nameCollision(entry.path) }
        }
    }
}
