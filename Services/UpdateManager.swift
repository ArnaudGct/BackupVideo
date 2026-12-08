import AppKit
import SwiftUI

enum UpdateNotice: Equatable, Identifiable {
  case available(BackupRelease)
  case current, unavailable, noRelease, downloadFailed
  var id: String {
    switch self {
    case .available(let version): version.version
    case .current: "current"
    case .unavailable: "unavailable"
    case .noRelease: "noRelease"
    case .downloadFailed: "downloadFailed"
    }
  }
}

@MainActor
final class UpdateManager: ObservableObject {
  @Published var notice: UpdateNotice?
  @Published private(set) var checking = false
  let installed: String
  private let defaults: UserDefaults
  private let load: () async throws -> BackupRelease?
  private var nextCheck = Date.distantPast
  private var showResult = false

  init(
    installed: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String ?? "",
    defaults: UserDefaults = .standard,
    load: @escaping () async throws -> BackupRelease? = { try await BackupReleaseFeed().latest() }
  ) {
    self.installed = installed
    self.defaults = defaults
    self.load = load
  }

  nonisolated static func stableVersion(_ tag: String) -> String? {
    let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
      parts.allSatisfy({
        !$0.isEmpty && $0.count <= 9 && $0.utf8.allSatisfy { (48...57).contains($0) }
          && ($0.count == 1 || $0.first != "0")
      })
    else { return nil }
    return version
  }

  func check(manual: Bool = false) async {
    if checking {
      if manual { showResult = true }
      return
    }
    guard manual || (notice == nil && Date() >= nextCheck) else { return }
    showResult = manual
    checking = true
    defer { checking = false }
    do {
      guard let local = Self.stableVersion(installed) else { throw URLError(.cannotParseResponse) }
      let remote = try await load()
      nextCheck = Date().addingTimeInterval(6 * 3600)
      guard let remote else {
        notice = showResult ? .noRelease : nil
        return
      }
      if remote.version.compare(local, options: .numeric) == .orderedDescending {
        let until = defaults.object(forKey: "deferMacUpdateUntil") as? Date ?? .distantPast
        if showResult || defaults.string(forKey: "deferMacUpdateVersion") != remote.version
          || Date() >= until
        {
          notice = .available(remote)
        }
      } else if showResult {
        notice = .current
      }
    } catch {
      nextCheck = Date().addingTimeInterval(10 * 60)
      if showResult { notice = .unavailable }
    }
  }

  func downloadLatest(offered: BackupRelease, open: (URL) -> Bool) async {
    guard !checking else { return }
    checking = true
    defer { checking = false }
    do {
      guard let local = Self.stableVersion(installed) else { throw URLError(.cannotParseResponse) }
      guard let remote = try await load() else {
        notice = .noRelease
        return
      }
      guard remote.version.compare(local, options: .numeric) == .orderedDescending else {
        notice = .current
        return
      }
      // The authenticated download endpoint can deliver a newer release during the handoff.
      if remote.version.compare(offered.version, options: .numeric) != .orderedAscending,
        open(remote.download)
      {
        remindLater(remote)
      } else {
        notice = .downloadFailed
      }
    } catch {
      notice = .unavailable
    }
  }

  func remindLater(_ version: BackupRelease) {
    defaults.set(version.version, forKey: "deferMacUpdateVersion")
    defaults.set(Date().addingTimeInterval(86400), forKey: "deferMacUpdateUntil")
  }
}
