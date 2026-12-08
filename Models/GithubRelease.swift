import Foundation

struct GithubRelease: Decodable {
  let tag_name: String
  let draft: Bool
  let prerelease: Bool
  let assets: [Asset]

  struct Asset: Decodable {
    let name: String
    let state: String
    let size: Int
  }
}

struct BackupRelease: Equatable {
  let version: String
  let download: URL
}

struct BackupReleaseFeed {
  static let repository = "ArnaudGct/BackupVideo"
  var read: (URL) async throws -> (Data, Int) = { url in
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 12)
    request.httpShouldHandleCookies = false
    request.setValue("BackupVideo", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, http.url?.scheme == "https",
      http.url?.host == url.host
    else { throw URLError(.badServerResponse) }
    return (data, http.statusCode)
  }

  func latest() async throws -> BackupRelease? {
    let repo = URL(string: "https://api.github.com/repos/" + Self.repository)!
    let (data, status) = try await read(repo.appendingPathComponent("releases/latest"))
    if status == 200 {
      let item = try JSONDecoder().decode(GithubRelease.self, from: data)
      guard !item.draft, !item.prerelease, let version = UpdateManager.stableVersion(item.tag_name)
      else {
        throw URLError(.cannotParseResponse)
      }
      // Both the original and the current packaging scripts produce stable releases.
      let names = ["BackupVideo-\(version)-macOS.dmg", "BackupVideo-v\(version).dmg"]
      guard
        let name = names.first(where: { name in
          item.assets.contains { $0.name == name && $0.state == "uploaded" && $0.size > 0 }
        })
      else { throw URLError(.resourceUnavailable) }
      let url = URL(string: "https://github.com/" + Self.repository + "/releases/download/")!
      return BackupRelease(
        version: version,
        download: url.appendingPathComponent(item.tag_name).appendingPathComponent(name))
    }
    guard status == 404 else { throw URLError(.badServerResponse) }
    let (_, visibility) = try await read(repo)
    if visibility == 200 { return nil }  // Public repository without a stable release.
    guard visibility == 404 else { throw URLError(.badServerResponse) }
    // Anonymous GitHub also returns 404 for a private repo. Only our own manifest may supply a release.
    var manifest = URLComponents(string: "https://tracker.arnaudgct.fr/backupvideo-macos.json")!
    manifest.queryItems = [URLQueryItem(name: "check", value: UUID().uuidString)]
    let (bytes, code) = try await read(manifest.url!)
    guard code == 200 else { throw URLError(.badServerResponse) }
    let fields = try JSONDecoder().decode([String: String?].self, from: bytes)
    guard let field = fields["version"] else { throw URLError(.cannotParseResponse) }
    guard let text = field else { return nil }
    guard UpdateManager.stableVersion(text) == text else { throw URLError(.cannotParseResponse) }
    var url = URLComponents(string: "https://tracker.arnaudgct.fr/downloads/backupvideo")!
    url.queryItems = [URLQueryItem(name: "minimum_version", value: text)]
    return BackupRelease(version: text, download: url.url!)
  }
}
