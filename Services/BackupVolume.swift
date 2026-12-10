import Foundation
import Darwin

enum BackupVolume {
    static func usesPortablePublication(at url: URL) throws -> Bool {
        let volume = try url.resourceValues(forKeys: [.volumeIsLocalKey])
        if volume.volumeIsLocal == false { return true }
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { throw BackupEngineError.unavailable(url) }
        let fileSystem = withUnsafeBytes(of: &info.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return ["exfat", "msdos", "msdosfs"].contains(fileSystem)
    }

    static func identity(at url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLForRemountingKey, .volumeIsLocalKey])
        if values.volumeIsLocal == false, let remote = values.volumeURLForRemounting,
           let scheme = remote.scheme, let host = remote.host {
            return "\(scheme.lowercased())://\(host.lowercased()):\(remote.port ?? 0)\(remote.path)"
        }
        guard let uuid = values.volumeUUIDString, !uuid.isEmpty else { throw BackupIssue("Identité du volume indisponible pour \(url.path)") }
        return uuid
    }

    /// Different volume UUIDs alone do not establish physical independence.
    /// Only whole physical disks reported by Disk Management qualify.
    static func independent(_ source: URL, _ destination: URL) -> Bool {
        guard let leftID = try? identity(at: source), let rightID = try? identity(at: destination), leftID != rightID,
              let left = physicalStores(source), let right = physicalStores(destination) else { return false }
        return !left.isEmpty && !right.isEmpty && left.isDisjoint(with: right)
    }

    private static func physicalStores(_ url: URL) -> Set<String>? {
        guard let volume = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeIsLocalKey]),
              volume.volumeIsLocal == true, let mount = volume.volume,
              let info = diskInfo(mount.path) else { return nil }
        let stores: [String]
        if let apfs = info["APFSPhysicalStores"] as? [[String: Any]], !apfs.isEmpty {
            stores = apfs.compactMap { $0["APFSPhysicalStore"] as? String ?? $0["DeviceIdentifier"] as? String }
            guard stores.count == apfs.count else { return nil }
        } else if (info["FilesystemType"] as? String)?.lowercased() != "apfs",
                  let leaf = info["DeviceIdentifier"] as? String { stores = [leaf] }
        else { return nil }
        var disks = Set<String>()
        for store in stores {
            guard let partition = diskInfo(store), let parent = partition["ParentWholeDisk"] as? String ?? (partition["Whole"] as? Bool == true ? store : nil),
                  let whole = diskInfo(parent), whole["VirtualOrPhysical"] as? String == "Physical" else { return nil }
            disks.insert(parent)
        }
        return disks
    }

    private static func diskInfo(_ argument: String) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["info", "-plist", argument]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        } catch { return nil }
    }
}
