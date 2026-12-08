import Foundation

#if SWIFT_PACKAGE
  @testable import BackupVideo
#endif

enum UpdateRoutingTests {
  struct Failure: Error { let message: String }

  @MainActor static func run() async throws {
    func expect(_ result: Bool, _ message: String) throws {
      if !result { throw Failure(message: message) }
    }
    let repo = "/repos/ArnaudGct/BackupVideo"
    let latest = repo + "/releases/latest"
    let manifest = "/backupvideo-macos.json"
    typealias Reply = (String, Int)
    func feed(_ responses: [String: Reply]) -> BackupReleaseFeed {
      BackupReleaseFeed { url in
        let host = url.path == manifest ? "tracker.arnaudgct.fr" : "api.github.com"
        guard url.scheme == "https", url.host == host, let (json, code) = responses[url.path]
        else { throw Failure(message: "URL inattendue : \(url)") }
        return (Data(json.utf8), code)
      }
    }
    func publicFeed(_ tag: String, _ filename: String) -> BackupReleaseFeed {
      let json =
        #"{"tag_name":"TAG","prerelease":false,"draft":false,"assets":[{"name":"FILE","size":12,"state":"uploaded"}]}"#
      return feed([
        latest: (
          json.replacingOccurrences(of: "TAG", with: tag).replacingOccurrences(
            of: "FILE", with: filename), 200
        )
      ])
    }
    let legacy = try await publicFeed("1.2.0", "BackupVideo-v1.2.0.dmg").latest()
    let current = try await publicFeed("v1.4.0", "BackupVideo-1.4.0-macOS.dmg").latest()
    try expect(
      legacy?.download.host == "github.com"
        && current?.download.lastPathComponent == "BackupVideo-1.4.0-macOS.dmg", "DMG public")
    try expect(
      try await feed([latest: ("", 404), repo: ("{}", 200)]).latest() == nil, "Dépôt public vide")
    func hidden(_ body: String, status: Int = 200) -> BackupReleaseFeed {
      feed([latest: ("", 404), repo: ("", 404), manifest: (body, status)])
    }
    let relay = try await hidden(#"{"version":"1.4.0"}"#).latest()
    try expect(
      relay?.download.absoluteString
        == "https://tracker.arnaudgct.fr/downloads/backupvideo?minimum_version=1.4.0",
      "Canal protégé")
    try expect(try await hidden(#"{"version":null}"#).latest() == nil, "Aucune version privée")
    for bad in [
      feed([latest: ("", 403)]), feed([latest: ("", 500)]), hidden("{}", status: 404), hidden("{}"),
      hidden(#"{"version":"1/chemin"}"#), publicFeed("v1.4.0", "Autre.dmg"),
    ] {
      do {
        _ = try await bad.latest()
        throw Failure(message: "Erreur attendue")
      } catch is URLError {}
    }
    let suite = "BackupVideo.UpdateTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var release = current
    func manager() -> UpdateManager {
      UpdateManager(installed: "1.2.0", defaults: defaults, load: { release })
    }
    let updates = manager()
    await updates.check()
    guard case .available(let offered) = updates.notice else {
      throw Failure(message: "Alerte absente")
    }
    updates.remindLater(offered)
    let reopened = manager()
    await reopened.check()
    try expect(reopened.notice == nil, "Report de version perdu")
    await reopened.check(manual: true)
    try expect(reopened.notice == .available(offered), "Recherche manuelle")
    release = relay
    var opened: URL?
    await reopened.downloadLatest(offered: offered) {
      opened = $0
      return true
    }
    try expect(opened == relay?.download, "Le clic a conservé l’ancienne visibilité")
    release = legacy
    opened = nil
    await reopened.downloadLatest(offered: offered) { opened = $0; return true }
    try expect(reopened.notice == .current && opened == nil, "Version retirée")
    print("✅ Fenêtre de mise à jour, report, versions publiques et privées, bascule au clic")
  }
}
