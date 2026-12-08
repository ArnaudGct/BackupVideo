import Foundation

final class BookmarkManager {
    static let shared = BookmarkManager()
    private let defaults = UserDefaults.standard
    private let legacyKey = "BackupVideo_Bookmarks"
    private var bookmarks: [String: Any]
    private var volumes: [String: String]

    private init() {
        bookmarks = defaults.dictionary(forKey: legacyKey) ?? [:]
        volumes = defaults.dictionary(forKey: "selectedVolumeIdentities.v1") as? [String: String] ?? [:]
    }

    // Only explicit selections or successfully resolved bookmarks establish trust.
    func rememberSelection(_ url: URL) {
        let key = url.standardizedFileURL.path
        if let value = try? BackupVolume.identity(at: url) { volumes[key] = value }
        defaults.set(volumes, forKey: "selectedVolumeIdentities.v1")
    }

    func validateSelection(_ url: URL) throws {
        let key = url.standardizedFileURL.path
        guard (try? BackupFileIdentity.read(url).isDirectory) == true,
              let expected = volumes[key], (try? BackupVolume.identity(at: url)) == expected else {
            throw BackupIssue("Resélectionner le dossier pour confirmer son volume : \(url.path)")
        }
    }

    func saveBookmark(for url: URL, key: String) {
        if let data = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
            bookmarks[key] = data
            defaults.set(bookmarks, forKey: legacyKey)
        }
    }

    private func resolve(_ data: Data, oldPath: String?) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
              let actual = try? BackupVolume.identity(at: url) else { return nil }
        let expected = oldPath.flatMap { volumes[$0] } ?? volumes[url.standardizedFileURL.path]
        guard expected == nil || expected == actual else { return nil }
        rememberSelection(url)
        return url
    }

    func getURL(forKey key: String) -> URL? {
        guard let data = bookmarks[key] as? Data else { return nil }
        return resolve(data, oldPath: nil)
    }

    func saveBookmarks(for urls: [URL], key: String) {
        let previous = bookmarks[key + ".byPath"] as? [String: Data] ?? [:]
        var result: [String: Data] = [:]
        for url in urls {
            let path = url.standardizedFileURL.path
            if (try? validateSelection(url)) != nil,
               let data = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                result[path] = data
            } else { result[path] = previous[path] }
        }
        bookmarks[key + ".byPath"] = result
        defaults.set(bookmarks, forKey: legacyKey)
    }

    func restoredURLs(key: String, paths: [String]) -> [URL] {
        let map = bookmarks[key + ".byPath"] as? [String: Data]
        let legacy = bookmarks[key] as? [Data] ?? []
        var seen = Set<String>()
        var result: [URL] = []
        func add(_ url: URL?) {
            if let url, seen.insert(url.standardizedFileURL.path).inserted { result.append(url) }
        }
        if paths.isEmpty, map == nil {
            for data in legacy { add(resolve(data, oldPath: nil)) }
        }
        for (index, path) in paths.enumerated() {
            let data = map?[path] ?? (map == nil && paths.count == legacy.count ? legacy[index] : nil)
            add(data.flatMap { resolve($0, oldPath: path) } ?? URL(fileURLWithPath: path, isDirectory: true))
        }
        return result
    }

    func startAccessing(url: URL) -> Bool { true }
    func stopAccessing(url: URL) {}
}
